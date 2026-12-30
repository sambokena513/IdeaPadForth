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
                // No special case for variadic functions; reasoning: any
                // variadic function can be rewritten as a function either
                // taking, or returning (or both) an array / linked list.
                // And trying to make "true" variadic functions possible
                // in our ABI would make the calling convention we have
                // regarding local variables nearly impossible to uphold.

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

            Also note that all function calls are treated as possibly
            modifying all global variables, but not modifying local variables.

            Argument order:
                The top of the stack is always considered the first argument
                to a function, and subsequent args are given in lower stack
                postitions. A concrete example would be `1 2 -`, this will
                evaluate to +1, not -1.

            Caller/Callee-saved Registers and Reserved Registers:
                caller-saved - eax, ebx, ecx
                callee-saved - edx

                reserved - esi (TOS), edi (WD_TABLE start), ebp (&NOS + 4), esp (return stack)

                Return Stack Frames:
                    The top of the return stack should always contain the
                    saved esp as it was upon the function being called, and
                    naturally the bottom of the stack frame (the saved esp
                    value) contains the saved eip to return to.

                    Beyond that, the return stack format is not standardized,
                    you may allocate anything you want to there provided that
                    its lifetime does not outlive the function call (that'd be
                    a use-after-free due to it being implcitly freed upon return).

                    If we want to allocate say... 3 locals for a function, the
                    prologue can be:

                        mov eax, esp
                        sub esp, 3*4
                        push eax

                    Now pushing a local without any register clobbering is:

                        xchg edx, [esp]
                        DPUSH dword [edx + local_index*4]
                        xchg edx, [esp]

                    Or if edx already contains the address (this is the
                    version emitted by the optimizing compiler):

                        DPUSH dword [edx + local_index*4]

                Rationale:
                    Function arguments go through the stack anyway so overhead
                    would be relatively high regardless of how we split up the
                    registers, and if we split them evenly we only get 2
                    registers for use in leaf functions.

                    By giving three to leaf node functions we can make
                    primitives noticeably faster (as well as some non-primitives
                    if we do inlining), and lose almost nothing.

                    Why not just make all four caller-saved then? Well, this
                    is mostly a performance issue, if didn't have any then all
                    function calls would mean reloading everything, and more
                    importantly, they'd mean reloading any values such as a
                    stack frame base pointer. This is pretty expensive, having
                    at least one callee-saved register lets functions that use
                    a lot of locals be much, much faster due to performing one
                    less memory access on every use of a local.

                    Another thing is the return stack format, why make it in
                    this way? We already forgo any kind of metadata for
                    exception unwinding for instance, so might as well forgo a
                    standardized return stack alltogether, right?

                    Well, no. The reason for this partially-standard layout is
                    to:

                        a) avoid an extra register being necessary for locals;
                           a function using a local only once or twice might
                           be faster if edx can be used by a different value
                           and not serve as the local frame base the whole time

                        b) allow words like BACKTRACE to exist and work
                           reliably; we need to tell where functions begin and
                           end

                    And why is this so weird? Because I had to change it 2
                    months into the implementation after realizing that
                    caller-saved edx would be a problem. And then had to
                    change it again a month later.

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
        } IHeaderDesc;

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
        } IHeader;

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
