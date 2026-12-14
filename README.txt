Language design:

    Security:
        Similarly to systems like TempleOS, we don't worry about security, but
        rather about extensibility and dynamism. As such, everything runs in ring 0
        and users are allowed to arbitrarily modify CPU state.
        Do note though that this is less an OS and more a bare-metal Forth, so
        nothing stops a user from deciding to implement a kernel in said Forth,
        deciding on an executable and filesystem formats, making the image entry point
        non-interactive, and loading code that runs in ring 3.
        As such, while security is not implemented here or planned, it isn't impossible either.

    Dictionary:
        Rather than a traditional append-only linked list model, we have a
        multi-layer model, where the dictionary maps word names to word descriptors,
        and descriptors map word identities to implementations. A word descriptor
        contains a pointer to a code body, and generation number, as well as word
        flags.

        Word flags contain IMMEDIATE, STATIC, and PURE at the moment, more may
        come in the future.

        IMMEDIATE is in usual Forth fashion a flag that forces interpretation
        of a word even in compile mode in the outer interpreter.

        STATIC marks a descriptor-impl binding as never changing (in other
        words, it forbids calls to PATCH or DELETE on a word descriptor),
        allowing inlining.

        PURE marks a word as operating on no external state save for its own
        locals and the data stack, words that perform IO or use globals should
        not be marked as PURE.

        STATIC and PURE together are the main duo that enables aggressive
        optimizations, a word like DUP is both STATIC and PURE, meaning the
        compiler can choose to entirely eliminate a call to it based on its
        knowledge of the stack effect for instance.

        Note that STATIC only means the descriptor-impl association is static,
        not that the implementation will always be loaded at the same address,
        so any calls not inlined still need to go through the descriptor to
        get the correct address.

        Dictionary mappings have a lifetime of until a word is unbound with
        FORGET, and word descriptors until a DELETE operation, word implementations
        have a short header with a reference count denoting the number of word
        descriptors referencing an implementation, their lifetime is until this hits
        0, and whether an impl should be freed is checked on every DELETE operation
        and PATCH operation.

        Code referencing an "xt" or "word identity" means a combination of word
        descriptor slot and generation, this lets word descriptor memory be reused by
        incrementing a generation counter (though we keep a high-water mark of the
        most words that were ever defined at once due to this unfortunately), and gives
        us three composable operations with different semantics:

            define(codeptr) - get the first invalid word descriptor and increment its
                generation, or allocate and initialize a new one, and then set its
                implementation pointer to codeptr.

            delete(worddesc) - set the implementation pointer of worddesc to INVALID
                (a symbolic sentinel value, can be null or in a more complex environment a
                placeholder that throws an exception upon being called).

            patch(worddesc, codeptr) - set the implementation pointer of worddesc to
                codeptr without incrementing its generation, used to change word behaviour and
                make callers see the changes.

        Dictionary Entry Struct:

            typedef struct DictEntry {
                uint32 next; // may be NULL, in which case there is no next entry
                uint32 wd_idx; // where to find the associated word
                uint32 wd_gen; // if there's a mismatch between this and the
                               // generation field of the WordDesc at wd_idx
                               // then words like EXECUTE will throw exceptions
                uint32 name_len; // length-prefixed strings
                char[] name; // external name to FIND words by
            } DictEntry;

        Word Descriptor Struct:

            typedef struct WordDesc {
                *void impl; // this is a direct pointer to machine code,
                               subtracting 4 from this will give you the WordImpl
                uint32 generation;
                uint32 flags;
            } WordDesc;

        Word Implementation Struct:

            typedef struct StackEffect {
                // number of values popped,
                // then their logical ids (1-byte indices)
                // and the same for pushes

                // an example for encoding the effect of DUP would be:
                //     01 00 02 00 00
                // or in human readable format:
                //     ( v0 -- v0 v0 )
                // similarly, SWAP is:
                //     02 01 00 02 00 01
                // or ( v1 v0 -- v0 v1 )

                // edge cases:
                // - 255 in either *count* field marks the number of args as *unknown*
                // - 255 as an *identifier* marks that argument as being
                // variadic, and depending on the value of the next one
                // For instance, this describes a C-style printf(char* str, ...)
                //     03 ff 01 00 00
                // Or human-readable:
                //     ( va_arg v1 v0 -- )
                // Now, this does have limitations; unlike the more basic
                // stack effects this cannot be inferred, meaning you have to
                // specify manually during compilation, and it cannot
                // represent every possible kind of variadic function, for
                // instance the function "push N zeroes" with the effect ( n -- n... )
                // cannot exist, the closest'd be ( n -- ... n ),
                // and a function cannot have more than one variadic effect,
                // so you can't have a function that both does a variadic pop
                // and a variadic push, but it works well enough for most
                // functions, and accomplishes the goal of letting the
                // compiler understand things like printf() well enough to not
                // lose all optimization, we also keep the general-purpose
                // escape hatch of ff ff for a function with completely
                // unknown effects

                uint8 pop_count;
                uint8[pop_count] popped;
                uint8 push_count;
                uint8[push_count] pushed;
            } StackEffect;

            typedef struct WordImpl {
                uint32 code_len; // length of machine code in bytes
                char[] code; // note that the pointer a word descriptor has to
                             // a word impl is actually a pointer to this, not
                             // to the start of the WordImpl struct
                uint32 ir_len; // length of IR array in bytes
                IR[] ir; // used by optimizer and words like SEE for
                         // recovering semantics and source code of a word
                uint32 ref_count; // number of word descriptors referencing
                                  // this impl
                StackEffect stack_effect; // stack effect of this word,
                                          // must remain the same on
                                          // redefinition, but is put in this
                                          // struct instead of WordDesc
                                          // because WordDesc is not allowed
                                          // to be variable length
            } WordImpl;

    Execution/Compilation model:
        This Forth has no inner interpreter, but rather word implementations
        execute native code. Compiler words (including the initial compiler) emit
        symbolic IR into a scratch arena, and then that gets run through an optimizer
        and code generator to finally emit optimized machine code into a word
        implementation. The nice thing about this is that the initial "compiler" and
        "IR" can be incredibly simple, just emitting subroutine-threaded code for
        example, while not preventing later optimizations.

        The symbolic IR that serves as the interface between compiler words
        and the code-generator/optimizer is an array of simple instruction
        struct pointers, each instruction has a type and operands, the initial
        instructions that must be implemented by the IR format are LIT(imm32),
        0BRANCH(offset), BRANCH(offset), CALL(worddesc), Note that though x86 makes jumps utilize a
        32-bit *displacement* rather than absolute addresses, in our symbolic IR
        branches target offsets from the start of the word (indices into the IR array).

        Subroutine threading:
            The bootstrap compiler only recognizes the LIT, 0BRANCH, BRANCH,
            and CALL IR instructions, emitting this code for each:

                LIT:
                    mov dword ptr [ebp], esi
                    mov esi, imm32
                    add ebp, 4

                0BRANCH:
                    sub ebp, 4
                    cmp esi, 0
                    mov esi, [ebp]
                    je rel32

                BRANCH:
                    jmp rel32

                CALL:
                    call dword ptr [edi + WORD_DESC_SIZE*WORD_DESC]
                         (note that since this is a constant calculation,
                          the actual encoding is edi + disp32)

        Calling Convention:
            Function arguments and return values go through the data stack,
            where ebp always points to the first free memory address above the NOS,
            and esi contains the cached TOS. This model makes passing
            arguments simple as well as allows the initial compiler to not
            worry about register allocation at all, while not forcing too many
            unnecessary memory accesses.

            In other words:

            esi = TOS
            ebp = &NOS + 4

            Note that the stack pointer points to the first *free* cell, so in
            an empty stack that's the first cell, also the stack grows upward.

            Pushing a value to the stack is implemented as the following
            logical operation:

                mov [stack], tos
                mov tos, val
                add stack, cell_size

            And popping is:

                sub stack, cell_size
                mov tos, [stack]

            This means that a stack must be represented like:
                [invalid_memory, dummy_cell, cell1, cell2, ..., celln] in
                memory to guarantee correctness.
                In other words, caching the TOS costs us 4 bytes per stack.

                An empty stack is represented by ebp pointing to the dummy
                cell and esi being undefined, normal nonempty stacks of length
                N have ebp pointing to index N.

            Argument order:
                The top of the stack is always considered the first argument
                to a function, and subsequent args are given in lower stack
                postitions. A concrete example would be `1 2 -`, this will
                evaluate to +1, not -1.

            Caller/Callee-saved Registers and Reserved Registers:
                caller-saved - eax, ebx, ecx
                callee-saved - edx* (kind of, it needs to be saved in a
                specific way)

                reserved - esi (TOS), edi (WD_TABLE start), ebp (&NOS + 4), esp (return stack)

                EDX Explanation / Return Stack Frames:
                    edx is callee-saved but defined as having to be saved and
                    restored using a single `push edx` instruction at the
                    start of a function, and `pop edx` before every return.

                    This means the return stack is defined as always
                    consisting of 8-byte entries with the first 4 bytes being
                    the saved value of edx, and the next 4 being the eip to
                    return to.

                Rationale:
                    Function arguments go through the stack anyway so overhead
                    would be relatively high regardless of how we split up the
                    registers, and if we split them evenly we only get 2
                    registers for use in leaf functions.

                    By giving three to leaf node functions we can make
                    primitives noticeably faster (as well as some non-primitives
                    if we do inlining), and lose almost nothing.

                    Why not just make all four caller-saved then? Well, this
                    is less of a performance issue and more of a fundamental
                    property of our execution; notice the 4 reserved
                    registers. Not a single one of them is any kind of "base"
                    pointer for addressing local variables in a function.
                    And precisely this is the reason we need at least one
                    callee-saved register.

                    While a function without any locals (one that keeps
                    everything on the data stack, or only calls functions with
                    predictable stack effects and saves/restores registers
                    around them) doesn't *need* to use it for this, in
                    practice if a function wants local variables with
                    predictable offsets, it *must* use edx as the base pointer.

                    And why is this so weird? Because I had to change it 2
                    months into the implementation after realizing that
                    caller-saved edx would be a problem.

    Parallelism/Concurrency:
        Parallelism is not a planned feature, though it's possible it may
        later be done at the library level with a word like DELEGATE
        explicitly shunting a task onto a separate core.

        As for concurrency, the plan is a fair virtual-runtime-based scheduler
        using cooperative multitasking (since everything's in ring 0 anyway
        preemptive multitasking doesn't really confer any benefits, and would
        make concurrent programs a lot harder to code due to needing to deal with
        atomicity everywhere).

        As for the API, that's going to be very similar to <stdco.f> from
        my previous language, SmolForth, though the actual scheduler
        internals are quite different:

            SUSPEND - Suspend the current task until further notice. (Don't
                      call this unless you've scheduled anything else to wake
                      the task, otherwise it'll just be suspended forever.)

            YIELD - Yield, entering the scheduler and then another task, or if
                    this is the only runnable task, do nothing.

            CHECKPOINT - Yield if the task's quantum has expired, else do
                         nothing. (quantum is set as a scheduler constant in
                         milliseconds)

            END_TASK - Taking a task pointer, kill that task, and release all
                       resources associated with it.

            WAKE_TASK - Given a task, make it runnable.

            SPAWN_TASK - Given an xt and argument count, as well as arguments,
                         spawn a new task that will begin execution at said xt.

        Apart from this, tasks also raise the issue of resource management, my
        answer to that is a few mostly-opaque structs; tasks, environments,
        terminals, and resources:

            - A task simply holds its registers, and stacks, as well as a
              pointer to an environment.

            - An environment holds three standard terminals, and references to
              the tasks which execute under it, as well as an array of
              resource pointers and a reference count.

        A terminal is our abstraction for IO streams, with it providing
        functions like getc(), putc(), gets(), and puts(), this does not have
        to be interactive, it could be backed by a section of the disk, RAM
        buffer, or network connection.

        A "resource" is a more general abstraction for something an
        environment uses, that must be released eventually.

        You can think of the env/task split as being similar to the
        process/thread split in Unix-like OSes, and of terminals as being kind
        of like fds, while resources are extra-lightweight fds.

        When a task is killed, we decrement a reference count in its
        environment, and when that hits 0 we call release() on every
        resource the env owns (such as a virtual memory area), shell
        redirection can be implemented by swapping out the pointers for an
        env's three standard terminals.

        Note that concurrency also influences impl lifetime, a word
        implementation may not be reclaimed unless its reference count is 0, *and*
        no active or suspended tasks reference it ("reference" meaning that
        the saved eip is inside it, or one of the addresses on the return
        stack is). We can ensure this by simply looping through every single
        task in the system and walking all of their return stacks (see calling
        convention for stack frame format) to make sure none of their
        instruction pointers or return addresses refer back to the impl we
        want to free. If any do, we can defer the operation until they don't.
        (most likely by setting a timer and retrying every few seconds)

        This is pretty slow and inefficient, but for hot reload correctness
        matters a lot more than speed, we can still offer a less-checked
        version of DELETE/PATCH that only checks the normal reference count.

    Language semantics:
        See SmolForth at github.com/sambokena513/SmolForth, language semantics are
        the same as that save for the differences outlined in this document, as this
        is basically a spiritual successor to SmolForth; a Forth even smaller in the
        sense that it needs no OS to boot, it is the OS.

On-Disk Image Format - Revision 1:

    Persistent data structures:
        The image currently has 4 persistent data structures, though this list
        may be expanded in the future:
            - Dictionary: A word name to descriptor mapping.
            - Word descriptor table: Word entries that each correspond to a
              unique word identity.
            - Word implementation table: Implementation entries that each
              contain an header with a reference count and size, and
              then machine code for the word.
            - Global variable & constant table: ALLOTed memory. Used by words
              like VARIABLE to allocate persistent memory, without this we'd
              need to make every global be in an impl, and thus make variables
              always work as indirect call to a word that pushes an address,
              with this though we can make them address with SIB normally.

    The image starts at LBA 64, its first sector
    contains an image header starting halway through the sector,
    consisting of image entry point (word descriptor idx), number of persistent data
    structures, followed by disk block start:size pairs for each persistent data structure.
    Unless otherwise specified, assume fields are 32 bits.

    Note that because the image header contains LBA start fields and sector
    counts, in principle the logical image can actually be spread across the
    disk, only individual persistent data structures need to be contiguous,
    this is useful because if the image being loaded implements a filesystem
    of some sort, you can make each data structure be a file, and put the
    filesystem's root metadata at LBA 65 (right after the image header).

    To detect corrupted and/or unbootable images, the first half of the image
    header sector contains a small descriptor of the image header in this
    format which bootloaders may choose to ignore, but can be used to verify the
    image is correct:

        typedef struct IHeaderDesc {
            // note that the crc32sum here is calculated
            // from just the 256-byte image header, not the whole
            // 512-byte sector containing it and the IHeaderDesc
            char[8] magic = "FIF IMG ";
            uint32 revision;
            uint32 crc32sum; // more specifically CRC-32/ISO-HDLC
        }

    Persistent Data Structure format:

        // note, sectors here and lba assume 512-byte sectors,
        // on disks with larger logical blocks the bootloader
        // might need to do some left shifts on this to know
        // how many sectors to actually read
        typedef struct PData {
            uint32 start_lba;
            uint32 sector_count;
        } PData;

    Image Header format:

        typedef struct IHeader {
            uint32 image_entry; // the word descriptor the bootloader should call
            uint32 pdata_entry_count; // number of PData structs in this header
            PData[] data;
        } IHeaderDesc;

    Pointers between the dictionary, word descriptor table, and word
    implementation table are initially section-start-relative in bytes.

    Finally, the order of persistent data structures matters, a persistent
    data structure's index will be the same in the on-disk header and in memory
    once loaded, so for referencing data structure roots you need the index to be
    stable, apart from that indices 0, and 1 have special meanings.

    Index 0 - Word descriptor table, a pointer to the start of this data
    structure can be expected to be in edi when the image is entered.

    Index 1 - Word implementation table.

Image Loading:

    The expected in-memory layout of an image is:

        - 0x7c00..0x8000 - Image header, contains 32-bit runtime pointers to start
                           locations for dictionary, word descriptor table,
                           and word implementation table, as well as all the
                           information that the on-disk header had.

        - [0x7c00]..[0x7c04] - Memory map.
        - [0x7c08]..[0x7c0c] - Word descriptor table.
        - [0x7c10]..[0x7c14] - Word implementation table.
        - [0x7c18]..[0x7c1c] - Dictionary.
        - [0x7c20]..[0x7c24] - Global variable & constant table.
        - ... - other persistent data structures.

        Persistent data structure in-memory format:

            typedef struct PDataLoaded {
                *char start;
                *char end;
            }

    With this processor state:

        - edi = [0x7c08] (word desc table)
        - ebp = data stack pointer (&NOS + 4)
        - protected mode with flat segmentation and no paging
        - an initial main-context data and return stack, each being at least
          4KB large

    Additionally, references between the word descriptor table and word
    implementation table must be resolved into runtime pointers by the
    bootloader. Remaining persistent data structures will be initialized by
    the forth image. This is to make it easy to expand the image with new
    data structures, while still making sure a minimal execution environment
    exists once the entry point is reached, and to make sure the bootloader
    doesn't have to initialize *too* much.

    Therefore, an image loader must do at least these things:

        - Ensure the A20 line is enabled.
        - Get a memory map from BIOS.
        - Enter protected mode.
        - Read the sector at LBA 64 into 0x7c00, overwriting the MBR
          bootstrap code.
        - Put memory map start and size into the image header.
        - Parse the rest of the image header and based on that read different
          sector ranges into memory.
        - Allocate memory for, and put runtime pointers into image header for,
          all of the image's persistent data structures, and ensure edi gets
          the runtime pointer for the word descriptor table.
        - Fix section-start-relative pointers for word desc table and word impl
          table.
        - set up data and return stacks
        - Jump to image entry point.

OS Architecture (so far, this section is subject to change):

    Execution:

        The system is essentially an embedded-style superloop at the moment, there
        are hardcoded "tasks" in a bitmap which can have pending work or be suspended, tasks
        and ISRs can set these bits, and the superloop checks the bits to invoke the
        corresponding function. The bitmap is represented as a 32-bit machine
        integer, if the integer is 0 we know there is no work, and can halt the CPU.

    Subsystems:

        Interrupts - We currently use the 8259 PIC to handle interrupts, on
        top of the normal IDT to maintain our expected late-binding Forth
        semantics we have an "IDeT" or Interrupt Descriptor Extension Table,
        this maps interrupt vectors to word descriptors letting us invoke the
        right handler even if is is redefined.

        Memory management - At the moment you cannot free memory, we have a
        small kernel arena (64KB) initialized once at bootup that drivers can allocate
        from on initialization for their data structures, such as various ring
        buffers. The planned physical memory manager is a free stack of pages
        + a buddy allocator, and perhaps a slower specialized allocator for getting
        memory suitable for ISA device drivers.

        Drivers - Currently drivers are not dynamically loaded and neither are
        devices dynamically discovered, we simply have
        a few tasks in our bitmap for background stuff, we have a PS/2 keyboard, VGA
        text console and very basic terminal driver, these are in the process of being
        reworked to provide a cleaner interface that doesn't depend on the specific
        console implementation.

        Planned architecture for the input and display subsystem:

            Layer 0 - Drivers: the keyboard and mouse drivers generate input events
                and send them to a configured primary input receiver, also known as the "input
                router"

            Layer 1 - IO Router: the IO Router manages both window compositing, as
                well as which application is "focused", and which virtual screen is
                visible. It handles the alt+<number> shortcut for switching virtual
                terminals, and the super+<number> shortcut for switching viewports.

                Application-facing API:

                    display_viewport(uint8 viewport_id)
                        - display a viewport, clears `displayed` flag for all
                          returns 0 on success, 1 on failure due to invalid
                          viewport, and 2 on failure due to display backend

                    focus_terminal(uint8 term_id)
                        - display a terminal/console-backed application,
                          and make input events be redirected to it
                          returns 0 on success, 1 on failure due to invalid
                          terminal, 2 on failure due to internal display errors

                    flush_dirty(uint32 console)
                        - flush and display all the dirty logical cells that are currently
                          mapped and displayed for a particular console

                    map_cell(uint32 console, uint16 x, uint16 y, uint16 phys)
                        - map a console's logical cell to a specific physical
                          cell, returns 0 on success, or 1 if the logical cell
                          coordinates are invalid for that console, returns 2
                          if something else is already mapped to that physical
                          cell, and returns 3 if the physical cell is invalid
                          (such as for framebuffer display backends,
                          if the framebuffer does not exist)

                    unmap_cell(uint16 phys)
                        - remove a cell mapping, and make the
                          logical cell that was previously mapped now not be
                          displayed, and have an invalid phys_cell field,
                          returns 0 on success and 1 if the cell was already
                          unmapped

                    display_cell(uint16 phys)
                        - take a physical cell, and display the contents of
                          the logical cell mapped to it, returns 0 on success,
                          1 on no logical cell, and 2 for nonexistent physical
                          cell

                    Note on implementation, this interface is generally
                    designed around the fact that we already have a concept of
                    a "physical" character cell array, such as provided by VGA
                    text mode, *however* this does not mean it fully relies on
                    VGA text mode, a compliant implementation using a
                    framebuffer console or some other graphics backend is not
                    required to immediately make cells that are "displayed" or
                    "flushed" visible, just allow them to *become* visible
                    once the graphics driver finishes working on it, for
                    instance you could re-draw the screen 20, 30, or 60 times
                    per second, and batch display_cell() and flush_dirty()
                    calls that happen in the same display cycle.

            Layer 2 - Consoles: A virtual console presents a clean logical character-cell
                rendering interface for terminals or other applications to use for
                displaying things, consoles are implemented by keeping track of a few
                important pieces of state inside an array of x * y length, this array
                contains character cell descriptor structs of the format:

                    - bit 31 - dirty flag, aka "do this cell's buffer's
                      contents match the display memory?"
                    - bit 30 - is this cell displayed at the moment?
                    - bits 29..16 - a 14-bit index identifying the physical
                      character cell this logical one corresponds to
                    - bits 15..0  - current glyph and attribute byte of character cell

                Additionally, a console also needs to provide this struct for
                the compositor to be able to interact with it:

                    struct {
                        uint32 cell_buf;
                        uint16 line_count;
                        uint16 line_length
                    }

                When a rendering operation is performed, the console must
                check the compositor-managed `displayed` bit in the character
                cell descriptor, if it is set, it may write to VGA memory,
                else it must set the `dirty` flag for any cells it writes to,
                and keep all writes to the internal cache instead of touching
                the actual text buffer.

                Application-facing API:

                    console_render_glyph(uint32 console, uint32 x_y, uint16 glyph_attr)
                        - render a glyph + attributes at coordinates, the top
                          16 bits of <x_y> are the y coordinate, and the
                          bottom is the x coordinate

                          <glyph_attr>'s bottom 8 bits are the glyph, and top
                          8 bits are VGA attributes, even if the console is
                          not a VGA console, it must accept VGA-style attribute bytes
                          returns 0 on success, 1 on invalid coordinates, and
                          2 on display error

                    console_query_size(uint32 console)
                        - obtain the range of valid x and y coordinates for a given
                          console.

                    console_cls(uint32 console)
                        - clear the screen, equivalent to calling render_glyph() on
                          on every character cell with ASCII 32 as the glyph,
                          but can be more performant depending on
                          implementation. Same as render_glyph(), returns error code.


            Layer 3 - Terminals: virtual terminals are backed by consoles, and provide
                a familiar command-line-like interface for most applications, of
                course an application can also directly mark *itself* as being the "terminal"
                and then simply choose not to implement terminal functionality, but instead
                directly manage its console (such as graphical text-mode applications that
                want to make use of the mouse and widgets)

                Application-facing API:

                    term_putc(uint8 character)
                        - print a character to the screen, only ASCII
                          characters are required to be supported

                    term_puts(uint32 length, uint32 buf)
                        - print a string to the screen

                    term_getc()
                        - get a character from terminal input, returning a 32-bit
                          value, if no characters are available, this is -1,
                          otherwise only the bottom 8 bits are significant,
                          and correspond to a Code Page 437 character.

                    term_gets(uint32 length, uint32 buf)
                        - get a string from terminal input, returning a 32-bit
                          value, if this is -1, it means no input is currently available,
                          if it is 0, it means there is no more input (such as
                          reaching the end of a file), otherwise, it is the
                          count of characters read into the buffer, this may
                          never be higher than <length>.

                    term_scroll(uint8 direction)
                        - Scroll one line upwards or downwards, depending on terminal
                          implementation may or may not re-display text that
                          previously scrolled off the screen, direction should be 0
                          for scrolling upwards, or -1 for scrolling downwards.
                          If the terminal does not implement scrollback, or the user
                          scrolled too far and the text is no longer in memory, fill
                          the removed line with ASCII 32 characters.

                    term_reset()
                        - reset cursor position, attributes, clear the screen,
                          and clear buffers

                    term_get_attr()
                        - returns a 32-bit bitmap where each bit corresponds to
                          whether one setting is enabled or disabled.
                          current settings are bit 0 = XLATE, bit 1 = ECHO,
                          and bit 2 = RAW. Additionally, the latter 16 bit half of the
                          attributes is not a bitmap, but rather contains the colors
                          (represented as VGA attribute bytes) for normal and
                          highlighted text respectively.

                    term_set_attr(uint32 attr)
                        - write an attribute bitmap back to the terminal

                    term_set_term(uint32 terminal)
                        - set which terminal the above operations should operate on,
                          as all of them implicitly operate on the idea of a "current
                          terminal", this operation however is not itself part *of*
                          the terminal, but rather global (for a
                          single-tasking system) or per-task (for a
                          multitasking system) state.

                    XLATE - When this setting is enabled, nonprintable characters
                            in putc and puts will be translated into longer sequences
                            to provide expected behaviour. For instance, \b becomes
                            \b, space, \b. And \n becomes \r\n, this also affects
                            echoed characters from the keyboard.

                    ECHO - When this setting is enabled, characters received from the
                           keyboard are printed before making them available to the
                           application, when it is disabled, typing produces no
                           visible output automatically.

                    RAW - When this setting is enabled, all characters go directly to
                          the application immediately, and control characters coming
                          from the keyboard are not processed (such as DEL), when it
                          is *disabled*, then characters are buffered into a line sepa
                          rately from the application-visible input buffer, and
                          certain keys producing control characters (such as backspace
                          producing DEL) are interpreted by the terminal emulator for
                          line and screen editing instead of being sent to the
                          application.

                    Note that all of these functions are called indirectly through a
                    terminal struct, this struct must contain *at least* these fields
                    and in this order:

                        struct {
                            xt putc;
                            xt getc;
                            xt puts;
                            xt gets;
                            xt scroll;
                            xt reset;
                            xt get_attr;
                            xt set_attr;
                        }

                    However each implementation is free to add its own extra fields
                    for internal state.

        Planned driver architecture:

                The driver subsystem is split into three parts: devices,
                drivers, and interfaces.

                A driver is attached to N devices, providing N interfaces, and
                depending on N interfaces, an interface is a struct of
                execution tokens allowing you to communicate with a device
                (such as reading or writing blocks of a block device).

                A device is simply a 64-bit identifier unique to it formatted
                like:

                    // idx field exists for the case of multiple of the same
                    // device to differentiate between them, each field is 16 bits
                    // to keep the idx field relatively stable, we mandate
                    // breadth-first search as the way to enumerate devices on
                    // busses and sub-busses
                    [bus-id][idx][vendor-id][product-id]

                An interface is a struct of this format:

                    struct {
                        // type is an enum representing the overall category
                        // of interface, for instance IFACE_BLK, or IFACE_CONSOLE
                        uint16 type;

                        // id is simply a copy of the device id that was
                        // attached to a driver producing this interface
                        uint32 id_low;
                        uint32 id_high;

                        // the callbacks that let you communicate with the
                        // device this interface represents
                        uint32 callback_count;
                        xt[] callbacks;
                    }

                This is the driver struct:

                    struct {
                        // enum of the driver state, values are:
                        //  OFF -- initial value, as well as value after call to end()
                        //  WAITING_DEPENDENCY -- waiting for a dependency with a timeout (configurable in the driver command line)
                        //  MISSING_DEPENDENCY -- failed due to missing dependency
                        //  INIT -- initializing internal state, cannot attach devices yet
                        //  READY -- initialized, no devices are attached yet
                        //  RUNNING -- initialized, and devices are attached
                        //  FAILED -- failed during initialization
                        uint32 state;

                        // ask a driver if a device is recognized by it,
                        // does not require the driver to be running
                        xt probe ( device-id -- bool )

                        // start or kill the driver, this handles
                        // initialization and cleanup of global,
                        // device-independent state, optionally,
                        // for lower memory usage these functions can also
                        // load code from disk for instance to avoid unused
                        // drivers being in memory
                        xt start; ( -- )
                        xt end; ( -- )

                        // attach or detach a device from a driver,
                        // internally these functions will, based on the bus
                        // the device comes from, find it again on said bus,
                        // then find out relevant information from that, and
                        // start driving it
                        xt attach; ( device-id -- err )
                        xt detach; ( device-id -- err )

                        // driver command line, think of it as similar to
                        // Linux's kernel command line, this exists to solve
                        // the issue of how to pass arguments to something
                        // when the start function has to take no arguments,
                        // thus the driver's command line is effectively an
                        // implicit argument
                        uint32 cfg_len;
                        char[] cfg;
                    }

                Upon detecting a device, the system will go through a global
                driver table, and ask each driver if this device ID is
                recognized by it, if no driver claims it, then we move on to
                the next device and consider this one unsupported. If it is
                claimed, then the appropriate driver is started, and
                subsequently the device is *attached* to it, if the driver is
                already running, then the device is simply attached to it.

                This is a relatively simple framework that allows for
                concurrently starting drivers, and basic device management,
                while not overcomplicating anything with dependency resolution
                or a full service manager. To summarize, everything revolves
                around 2 tables, a global table of installed drivers, and a
                global table of interfaces.

                A lot of operations here for searching through these tables
                are O(N), but that doesn't matter since you don't exactly plug
                in new devices in a hot loop. Additionally, the simplicity of
                this gives drivers a lot of freedom in how they want to work
                internally, for instance a disk driver needs to always be
                loaded into memory, so it can be in the kernel image and its
                start() function only initialized the existing driver, but
                another driver might choose to instead depend on a disk
                driver, and thus only have its start() and end() functions
                permanently in memory, with the rest being loaded or unloaded
                dynamically.
