
;  img.asm
;
;  Copyright (C) 2026 Samuel Peciar
;
;  This program is free software: you can redistribute it and/or modify
;  it under the terms of the GNU General Public License as published by
;  the Free Software Foundation, either version 3 of the License, or
;  any later version.



; ------
; MACROS
; ------

bits 32
org 0 ; not actually loaded at 0x00000000, but this gives us simple relative label offsets

; NULL is usually defined as 0, but in our case that'd be a bad idea
; since it'd make a lot of section-relative pointers look invalid despite being valid
; for instance a dictionary entry's link pointer being 0 shouldn't mean "invalid",
; but rather simply "the first entry" (ie. offset of 0), on the other hand 0xffffffff
; is actually always an invalid address on a 32-bit machine.
%define NULL 0xffffffff

; align to logical block
%define ALIGN_LBLK align 512, db 0

; the start of the image header
%define IMG_START_LBA 64

; bootloader gives us our boot information here
%define RUNTIME_HEADER 0x7c00

; size of a word descriptor struct
%define WDDESC_SIZE 12

; generate image header from sections
%macro HEADER 1-*
    ALIGN_LBLK

    ; IHeaderDesc
    dq 0x20474d4920464946 ; "FIF IMG "
    dd 1 ; revision 1
    dd 0 ; crc32sum, this gets added by a postprocessing script
         ; since NASM's preprocessor can't really do that

    times 240 db 0 ; IHeaderDesc is 16 bytes

    ; IHeader

    dd %1 ; entry point word descriptor index
    dd %0 - 1 ; number of section descriptors

    %rotate 1 ; discard wd idx arg

    ; loop through sections and emit the descriptors
    %rep %0 -1
        SECTION_DESC %1
        %rotate 1
    %endrep
%endmacro

; generate the PData struct from a section
%macro SECTION_DESC 1
    %define section_start ((%1 %+ _START) - $$)
    %define section_end ((%1 %+ _END) - $$)
    dd IMG_START_LBA + (section_start / 512)
    dd (section_end - section_start) / 512
%endmacro

; start an image section
%macro START_SECTION 1
    ALIGN_LBLK
    %define section_name %1 ; not context-local since DICT_ENTRY needs to reference it
    section_name %+ _START:
%endmacro

; end an image section
%macro END_SECTION 0
    ALIGN_LBLK
    section_name %+ _END:
%endmacro

; emit a WordImpl struct for a primitive word,
; args are the name of the word's code label, and initial refcount
%macro IMPL_PRIM 3+
    %push impl_ctx
    %define %$refcount %2
    %define %$stack_effect %3

    dd (%$impl_end - $$) - (%$impl_start - $$)

    %$impl_start:
    %1 %+ _IMPL: ; make this word's impl available to other macros
%endmacro

%macro END_IMPL 0
    %$impl_end:
    dd 0 ; no IR for primitive words
    dd %$refcount
    db %$stack_effect
    %pop
%endmacro

; emit a WordDesc struct for a chosen impl
%macro WORD_DESC 2
    %1 %+ _WD:
    dd (%1 %+ _IMPL) - IMPL_TABLE_START ; target
    dd 0 ; new words start with generation 0
    dd %2 ; flags
%endmacro

; latest dict entry in assembler, NOT A RUNTIME VARIABLE!
%push dict_ctx
%define %$LATEST NULL

; emit a dictionary entry,
; args are word label and external name
%macro DICT_ENTRY 2
    %define %%wd_offset ((%1 %+ _WD - $$) - (WD_TABLE_START - $$))
    %ifdef DEBUG
        %warning Index of %1 %+ _WD is: %eval(%%wd_offset / WDDESC_SIZE)
    %endif
    %strlen len %2

    %%entry:

    %ifdef DEBUG
        %warning LATEST is %eval(%$LATEST)
    %endif

    dd %$LATEST
    dd %%wd_offset / WDDESC_SIZE ; wd_idx field
    dd 0
    dd len
    db %2

    %define %$LATEST (%%entry - DICT_START)
    %ifdef DEBUG
        %warning Setting LATEST to %eval(%$LATEST)
    %endif
%endmacro

; call a word descriptor
%macro FCALL 1
    %define %%wd_offset ((%1 %+ _WD - $$) - (WD_TABLE_START - $$))
    call dword [edi + %%wd_offset]
%endmacro

; get the word descriptor index of a label
%define WDIDX(x) (((x %+ _WD - $$) - (WD_TABLE_START - $$)) / 12)

%macro string 1+
    dd %strlen(%1)
    db %1
%endmacro

%define TRUE -1
%define FALSE 0

; function prologues and epilogues, remember that esp is not allowed to be used
; for preserving arbitrary values, only PROLOGUE and FCALL can write to it, and
; only EPILOGUE and ret can read from it!

%macro PROLOGUE 0
    push edx
%endmacro

%macro EPILOGUE 0
    pop edx
%endmacro

; push a value to the data stack
%macro DPUSH 1
    mov dword [ebp], esi
    mov esi, %1
    add ebp, 4
%endmacro

; pop a value from the data stack
%macro DPOP 0
    sub ebp, 4
    mov esi, dword [ebp]
%endmacro

; swap TOS and NOS
%macro DSWAP 0
    xchg esi, [ebp - 4]
%endmacro

; duplicate the TOS
%macro DDUP 0
    mov dword [ebp], esi
    add ebp, 4
%endmacro

; pop a value from the data stack into a specific register
%macro DPOPR 1
    mov %1, esi
    sub ebp, 4
    mov esi, dword [ebp]
%endmacro

; wait for approximately 1 microsecond by writing 0 to port 0x80
%macro IO_WAIT 0
    DPUSH eax
    xor al, al
    out 0x80, al
    DPOPR eax
%endmacro

; pic io ports
%define mPICc 0x20
%define mPICd 0x21

%define sPICc 0xa0
%define sPICd 0xa1

; where we'll map the PICs
%define mPIC_offset 0x20
%define sPIC_offset 0x28

; shamelessly copied from osdev.org, i have no idea what an ICW is
%define ICW1_ICW4 0x01 ; Indicates that ICW4 will be present
%define ICW1_SINGLE	0x02 ; Single (cascade) mode
%define ICW1_INTERVAL4 0x04 ; Call address interval 4 (8)
%define ICW1_LEVEL 0x08 ; Level triggered (edge) mode
%define ICW1_INIT 0x10 ; Initialization - required!

%define ICW4_8086 0x01 ; 8086/88 (MCS-80/85) mode
%define ICW4_AUTO 0x02 ; Auto (normal) EOI
%define ICW4_BUF_SLAVE 0x08 ; Buffered mode/slave
%define ICW4_BUF_MASTER 0x0C ; Buffered mode/master
%define ICW4_SFNM 0x10 ; Special fully nested (not)

%define CASCADE_IRQ 2

; note, remember to always send EOI to master PIC when handling slave PIC interrupt,
; even if it's a spurious IRQ
%define PIC_EOI 0x20

; ps/2 controller stuff

; ports
%define PS2_DATA 0x60
%define PS2_STATUS 0x64
%define PS2_COMMAND 0x64

; responses
%define PS2_SELFTEST_PASSED 0x55
%define PS2_KBD_SELFTEST_PASSED 0xaa
%define PS2_KBD_ECHO 0xee
%define PS2_KBD_ACK 0xfa
%define PS2_KBD_RESEND 0xfe
%define PS2_KBD_SET 0xf0

; commands
%define PS2_TEST 0xaa
%define PS2_KBD_RESET 0xff
%define PS2_KBD_SCANOFF 0xf5
%define PS2_KBD_SCANON 0xf4

%define PS2_READ_CFG 0x20
%define PS2_WRITE_CFG 0x60

%define PS2_TEST_A 0xab
%define PS2_ENABLE_A 0xae
%define PS2_DISABLE_A 0xad

%define PS2_TEST_B 0xa9
%define PS2_ENABLE_B 0xa8
%define PS2_DISABLE_B 0xa7

; maximum amount of allowed 0xfe (RESEND) responses
; before we assume a command is unsupported/failed
%define PS2_KBD_MAX_RETRIES 10

; maximum amount of times we perform a port read while waiting for a response
; before concluding the ps/2 controller is bricked
%define PS2_TIMEOUT 1000

%macro PS2_WAIT_IBF 0 ; wait until a command is processed
    %%wait:
        in al, PS2_STATUS
        test al, 1 << 1
        jnz %%wait
%endmacro

%macro PS2_WAIT_OBF 0 ; wait until a response byte is available
    %%wait:
        in al, PS2_STATUS
        test al, 1 << 0
        jz %%wait
%endmacro

; send a byte to ps/2 keyboard and wait for ACK, resending if it is not received
%macro PS2_KBD_COMMAND 1
    mov edx, PS2_KBD_MAX_RETRIES
    %%reset:
    cmp edx, 0
    je .fail
    PS2_WAIT_IBF
    mov al, %1
    out PS2_DATA, al
    %%response:
    PS2_WAIT_OBF
    in al, PS2_DATA
    cmp al, PS2_KBD_ACK
    je %%done
    cmp al, PS2_KBD_RESEND
    je %%resend
        jmp %%response
    %%resend:
        dec edx
        jmp %%reset
    %%done:
%endmacro

; flush the output buffer
%macro PS2_FLUSH_BUF 0
    %%flush:
        in al, PS2_STATUS
        test al, 1 << 0
        jz %%flushed

        in al, PS2_DATA ; read and discard
        jmp %%flush
    %%flushed:
%endmacro

; macros for making sparse constant arrays, used for mapping scancodes to keycodes
; start mapping indices in a sparse array to values
%macro START_MAPPING 1
    %push map_ctx
    %$map:
    %assign %$map_len %1
%endmacro

; stop mapping indices to values
%macro STOP_MAPPING 0
    times ((%$map + %$map_len) - $) db 0
    %pop
%endmacro

; map a specific index in the current map to a value
%macro MAP_IDX 2
    times (%1 - ($ - %$map)) db 0
    db %2
%endmacro

%macro ISR_STACK_PIVOT 0
    xchg eax, [0x7c20]
    xchg esp, [eax + (isr_return_stack - GVCT_START)]
    xchg ebp, [eax + (isr_data_stack - GVCT_START)]
    xchg eax, [0x7c20]
%endmacro

%macro INTERPRET_STACK_PIVOT 0
    mov eax, [0x7c20]
    xchg esp, [eax + (shell_rstck - GVCT_START)]
    xchg ebp, [eax + (shell_dstck - GVCT_START)]
    xchg esi, [eax + (shell_tos - GVCT_START)]
%endmacro

; keyboard driver states
%define KBD_DRVR_NEUTRAL 0x00 ; default state, can move to EXT, BRK, or PAUSE1 from here depending on input
%define KBD_DRVR_EXT 0x01 ; after receiving 0xe0 in NEUTRAL state, can move to EXT_BRK or back to NEUTRAL, emitting a key event
%define KBD_DRVR_BRK 0x02 ; after receiving 0xf0 in NEUTRAL state, moves back to NEUTRAL and emits a key event
%define KBD_DRVR_EXT_BRK 0x03 ; after receiving 0xf0 in EXT state, moves back to NEUTRAL and emits a key event
                              ; note, if the received scancode is 0x12 or 0x59 we don't emit
                              ; a key event

; after receiving 0xe1, each of these states is another byte to skip,
%define KBD_DRVR_PAUSE1 0x04
%define KBD_DRVR_PAUSE2 0x05
%define KBD_DRVR_PAUSE3 0x06
%define KBD_DRVR_PAUSE4 0x07
%define KBD_DRVR_PAUSE5 0x08
%define KBD_DRVR_PAUSE6 0x09
%define KBD_DRVR_PAUSE7 0x0a ; skip one last byte and emit the pause keycode

%define KBD_DRVR_ERR 0x0b ; error state, we get here if either:
                          ; a) a keycode is about to be emitted for key 0 (unmapped key)
                          ; b) an unexpected byte is received during one of the PAUSE states
                          ; in this state all received bytes are discarded, key event consumers
                          ; should check the driver state whenever the ring buffer is empty to decide
                          ; whether to crash or to wait for more input, alternatively you can clear
                          ; the scancode buffer and set this variable back to NEUTRAL to try to restart
                          ; the driver

; word flags
%define IMMEDIATE 1
%define HIDDEN 2
%define STATIC 4
%define PURE 8

; ----
; CODE
; ----

HEADER 0, WD_TABLE, IMPL_TABLE, DICT, GVCT

; word implementation table
START_SECTION IMPL_TABLE
    IMPL_PRIM INIT, 1, 0, 0
        mov eax, [0x7c20]

        ; set tick counter to 0 since we just booted
        mov dword [eax + (tkc_low - GVCT_START)], 0
        mov dword [eax + (tkc_high - GVCT_START)], 0
        mov dword [eax + (tkc_low_prev - GVCT_START)], 0
        mov dword [eax + (tkc_high_prev - GVCT_START)], 0

        ; load GDT (technically we know the bootloader gives us a valid one since we are
        ; executing in protected mode, but we don't want to rely on the bootloader environment)
        add dword [eax + (gdtr - GVCT_START) + 2], eax
        lgdt [eax + (gdtr - GVCT_START)]
        sub dword [eax + (gdtr - GVCT_START) + 2], eax

        ; reload CS
        mov ebx, [0x7c10] ; impl table start
        add [eax + (init_jmpptr - GVCT_START)], ebx
        jmp far [eax + (init_jmpptr - GVCT_START)]
        init_reload_cs:
        sub [eax + (init_jmpptr - GVCT_START)], ebx

        ; and the other segment registers
        mov ax, 0x10
        mov ds, ax
        mov es, ax
        mov ss, ax
        mov fs, ax
        mov gs, ax

        ; attempt to initialize kernel arena
        DPUSH 64 * 1024
        FCALL KARENA_INIT
        DPOPR ebx
        mov eax, [0x7c20]
        test ebx, ebx
        jnz .fail

        ; initialize the core runtime stacks
        DPUSH 32 * 1024
        FCALL KRESERVE
        DPOPR ebx
        cmp ebx, -1
        je .fail

        ; core runtime's data and return stacks
        mov eax, [0x7c20]

        mov ebp, ebx
        mov [eax + (data_stack_base - GVCT_START)], ebx
        add ebx, 16 * 1024
        mov [eax + (return_stack_base - GVCT_START)], ebx
        mov esp, ebx

        ; interrupt execution context's stacks
        mov [eax + (isr_data_stack - GVCT_START)], ebx
        add ebx, 16 * 1024
        mov [eax + (isr_return_stack - GVCT_START)], ebx

        ; turn off VGA text hardware cursor
        mov dx, 0x3d4
        mov al, 0xa
        out dx, al
        inc dx
        mov al, 0x20
        out dx, al

        ; initialize console
        FCALL CONSOLE_INIT
        DPOPR ebx
        cmp ebx, -1
        je .fail
        mov eax, [0x7c20]
        mov [eax + (console - GVCT_START)], ebx

        ; initialize terminal
        DPUSH 0x77 ; cursor attr
        DPUSH 0x07 ; attribute byte
        DPUSH dword [eax + (console - GVCT_START)]
        FCALL TERMINAL_INIT
        DPOPR ebx
        cmp ebx, -1
        je .fail

        ; print greeting message
        mov eax, [0x7c20]
        mov ebx, [eax + (greetingmsg - GVCT_START)]
        lea eax, [eax + (greetingmsg - GVCT_START) + 4]
        DPUSH eax
        DPUSH ebx
        FCALL PUTS

        ; initialize keyboard controller and driver
        FCALL KEYBOARD_INIT
        DPOPR ebx
        cmp ebx, -1
        je .fail

        ; initialize interrupt subsystem so we can bind service routines
        FCALL INT_INIT

        ; start binding ISRs

        ; panic on double faults and NMIs since those are generally unrecoverable
        ; (NMIs usually get sent for RAM errors and double faults when we made a fuckup somewhere and didn't handle it)
        DPUSH WDIDX(PANIC)
        DPUSH 0
        DPUSH 0x02 ; #NMI
        FCALL SET_INT

        DPUSH WDIDX(PANIC)
        DPUSH 0
        DPUSH 0x08 ; #DF
        FCALL SET_INT

        ; bind timer handler
        DPUSH WDIDX(TIMER_INT)
        DPUSH 0
        DPUSH 0x20 ; IRQ 0
        FCALL SET_INT

        ; bind keyboard handler
        DPUSH WDIDX(KEYBOARD_INT)
        DPUSH 0
        DPUSH 0x21 ; IRQ 1
        FCALL SET_INT

        ; unmask IRQ 0 and 1 in the PIC since those are the only ones we handle
        in al, mPICd
        and al, ~((1 << 0) | (1 << 1))
        out mPICd, al

        in al, sPICd
        and al, ~(1 << (12 - 8))
        out sPICd, al

        ; initialize command interpreter
        FCALL INTERPRET_INIT
        DPOPR ebx
        cmp ebx, -1
        je .fail

        ; print out kernel arena memory
        mov eax, [0x7c20]
        mov ebx, [eax + (karena_entry - GVCT_START)]

        mov ecx, [ebx]
        mov edx, [ebx + 4]
        add ecx, [eax + (karena_here - GVCT_START)]
        adc edx, 0

        DPUSH 10
        DPUSH 13
        DPUSH [ebx + 8]
        add esi, [ebx]
        DPUSH [ebx + 12]
        add esi, [ebx + 4]

        DPUSH '-'
        DPUSH ecx
        DPUSH edx
        DPUSH '-'

        DPUSH [ebx]
        DPUSH [ebx + 4]
        DPUSH 'x'
        DPUSH '0'

        FCALL PUTC
        FCALL PUTC
        FCALL PUTH
        FCALL PUTH

        FCALL PUTC
        FCALL PUTH
        FCALL PUTH
        FCALL PUTC

        FCALL PUTH
        FCALL PUTH
        FCALL PUTC
        FCALL PUTC

        mov eax, [0x7c20]
        mov ebx, [eax + (initmsg - GVCT_START)]
        lea eax, [eax + (initmsg - GVCT_START) + 4]
        DPUSH eax
        DPUSH ebx
        FCALL PUTS

        ; finally, enter the main loop
        sti
        FCALL KMAIN

        ; go here if any of the initial driver init routines
        ; or core runtime allocations fail
        .fail:
            FCALL PANIC
    END_IMPL

    ; main loop
    IMPL_PRIM KMAIN, 1, 0, 0
        PROLOGUE

        ; a simple superloop that calls all of the work handlers which have pending work
        mov eax, [0x7c20]
        .main_loop:
            test dword [eax + (pending_work - GVCT_START)], 1 << 0
            jz .skip_0

            DPUSH eax
            DPUSH ebx
            DPUSH ecx
            DPUSH edx
            FCALL TIMER_HOOK
            DPOPR edx
            DPOPR ecx
            DPOPR ebx
            DPOPR eax
            .skip_0:

            test dword [eax + (pending_work - GVCT_START)], 1 << 1
            jz .skip_1

            DPUSH eax
            DPUSH ebx
            DPUSH ecx
            DPUSH edx
            FCALL KEYBOARD_DRIVER
            DPOPR edx
            DPOPR ecx
            DPOPR ebx
            DPOPR eax
            .skip_1:

            test dword [eax + (pending_work - GVCT_START)], 1 << 2
            jz .skip_2

            DPUSH eax
            DPUSH ebx
            DPUSH ecx
            DPUSH edx
            FCALL TERMINAL_DRIVER
            DPOPR edx
            DPOPR ecx
            DPOPR ebx
            DPOPR eax
            .skip_2:

            test dword [eax + (pending_work - GVCT_START)], 1 << 3
            jz .skip_3

            DPUSH eax
            DPUSH ebx
            DPUSH ecx
            DPUSH edx
            FCALL INTERPRET
            DPOPR edx
            DPOPR ecx
            DPOPR ebx
            DPOPR eax
            .skip_3:

            .end:
            cli
            cmp dword [eax + (pending_work - GVCT_START)], 0
            jne .work

            .no_work:
            sti
            hlt
            jmp .main_loop

            .work:
            sti
            jmp .main_loop

        ; unreachable, but we have to be ABI compliant
        EPILOGUE
        ret
    END_IMPL

    ; timer hook, this function really just exists to reserve the wd idx,
    ; so that users can replace it interactively to temporarily make something happen
    ; on every timer tick, this implementation just increments the top-right of the screen,
    ; serving as a kind of OS "heartbeat" so you know if it actually stalled or is just waiting
    IMPL_PRIM TIMER_HOOK, 1, 0, 0
        PROLOGUE
        mov eax, [0x7c20]

        ; load tick counter
        cli
            mov ebx, [eax + (tkc_high_prev - GVCT_START)]
            mov ecx, [eax + (tkc_low_prev - GVCT_START)]
        sti

        ; loop until our tick counter matches the real one
        .loop:
            cli
                cmp ebx, [eax + (tkc_high - GVCT_START)]
                jne .work
                cmp ecx, [eax + (tkc_low - GVCT_START)]
                je .end

                .work:
            sti

            add ecx, 1
            adc ebx, 0

            inc word [0xb8000 + 79*2]

            jmp .loop
        .end:

        ; writeback new timestamp, and return
        mov [eax + (tkc_high_prev - GVCT_START)], ebx
        mov [eax + (tkc_low_prev - GVCT_START)], ecx

        and dword [eax + (pending_work - GVCT_START)], ~(1 << 0)
        sti
        EPILOGUE
        ret
    END_IMPL

    ; initialize IDT, IDeT, PICs, and switch floating point errors to native mode,
    ; essentially handles everything except for binding the final ISRs, note that this
    ; does not enable interrupts, since you still need to bind your ISRs to the important
    ; IRQs and exceptions first for safety. Also, you will still need to unmask the IRQs
    ; that you want to receive.
    IMPL_PRIM INT_INIT, 1, 0, 0
        PROLOGUE
        ; load IDT
        mov eax, [0x7c20]
        add dword [eax + (idtr - GVCT_START) + 2], eax
        lidt [eax + (idtr - GVCT_START)]
        sub dword [eax + (idtr - GVCT_START) + 2], eax

        ; initialize IDT to point to IDeT entries
        xor edx, edx
        mov ecx, 256
        .loop:
            mov ebx, eax
            add ebx, idet_start - GVCT_START
            add ebx, edx

            ; offset 0..15
            mov word [eax + (idt_start - GVCT_START) + edx], bx
            shr ebx, 16
            ; offset 16..31
            mov word [eax + (idt_start - GVCT_START) + edx + 6], bx

            ; segment selector
            mov word [eax + (idt_start - GVCT_START) + edx + 2], 0x08

            ; zero field
            mov byte [eax + (idt_start - GVCT_START) + edx + 4], 0

            ; leave gate type, DPL, and P unset

            add edx, 8
            dec ecx
            jnz .loop

        ; initialize master and slave 8259 PICs
        mov al, ICW1_INIT | ICW1_ICW4
        out mPICc, al
        IO_WAIT
        out sPICc, al
        IO_WAIT

        ; vector offsets
        mov al, mPIC_offset
        out mPICd, al
        IO_WAIT
        mov al, sPIC_offset
        out sPICd, al
        IO_WAIT

        ; tell the PICs how to cascade IRQs
        mov al, 1 << CASCADE_IRQ
        out mPICd, al
        IO_WAIT
        mov al, CASCADE_IRQ
        out sPICd, al
        IO_WAIT

        ; make them use the 8086 mode (and not 8080)
        mov al, ICW4_8086
        out mPICd, al
        IO_WAIT
        out sPICd, al

        ; mask PICs
        or al, 0xff
        out mPICd, al
        out sPICd, al

        ; make the fpu deliver errors on interrupt vector 16
        mov eax, cr0
        or eax, 0x20
        mov cr0, eax
        EPILOGUE
        ret
    END_IMPL

    ; given an interrupt vector, gate type, and word descriptor index
    ; set that word idx as the interrupt handler, and set the type of the
    ; IDT entry at <interrupt_vector> to <gate_type> (0 = interrupt, -1 = trap)

    ; like calling words with FCALL, ISRs set by SET_INT can have their impl change,
    ; but mismatched generation counters are not checked (only EXECUTE checks that)
    IMPL_PRIM SET_INT, 1, 3, 2, 1, 0, 0
        PROLOGUE
        ; set eax to the GVCT base
        mov eax, [0x7c20]

        ; ebx gets the idx into the IDT and IDeT
        DPOPR ebx

        DSWAP ; swap idx and gate type

        ; set ecx to the offset of the word in the word descriptor table
        DPOPR ecx
        mov edx, ecx
        shl ecx, 3
        shl edx, 2
        add ecx, edx

        ; get gate type
        DPOPR edx
        test edx, edx
        jnz .trap
        .int:
            mov dl, 0x8e
            jmp .gate_type_known
        .trap:
            mov dl, 0x8f
        .gate_type_known:

        ; set the gate type and DPL/P of the IDT entry
        mov byte [eax + (idt_start - GVCT_START) + ebx * 8 + 5], dl
        ; set the disp32 field of the IDeT entry
        mov dword [eax + (idet_start - GVCT_START) + ebx * 8 + 2], ecx

        EPILOGUE
        ret
    END_IMPL

    ; note on interrupt handlers, they do not have traditional prologues or epilogues,
    ; and they execute in a separate shared ISR stack, they are allowed to make function calls,
    ; but not to non-reentrant functions

    ; irq 0 handler, increments a tick counter,
    ; also acts as a basic watchdog
    IMPL_PRIM TIMER_INT, 1, 0, 0
        ; switch to interrupt execution context
        ISR_STACK_PIVOT
        pushad

        mov eax, [0x7c20]

        ; increment 64-bit tick counter
        or dword [eax + (pending_work - GVCT_START)], 1 << 0 ; set IRQ 0 pending work

        add dword [eax + (tkc_low - GVCT_START)], 1
        adc dword [eax + (tkc_high - GVCT_START)], 0

        ; check for kernel lockup and panic if it happens
        mov ecx, [eax + (tkc_low - GVCT_START)]
        mov ebx, [eax + (tkc_high - GVCT_START)]
        sub ecx, [eax + (tkc_low_prev - GVCT_START)]
        sbb ebx, [eax + (tkc_high_prev - GVCT_START)]

        ; if difference between OS and real tick counter is 200 or more ticks (10 seconds)
        ; then panic
        test ebx, ebx
        jnz .lockup
        cmp ecx, 200
        jae .lockup

        .good:
        ; end of interrupt
        mov al, PIC_EOI
        out mPICc, al

        popad
        ISR_STACK_PIVOT
        iret

        .lockup:
            popad
            ISR_STACK_PIVOT

            ; arrange for execution to continue in OOPS instead
            mov eax, [0x7c20]
            mov ebx, [edi + WDIDX(OOPS) * 12]
            mov [esp], ebx

            lea ebx, [eax + (watchdogmsg - GVCT_START) + 4]
            DPUSH ebx
            DPUSH dword [eax + (watchdogmsg - GVCT_START)]

            ; send EOI
            mov al, PIC_EOI
            out mPICc, al
            iret
    END_IMPL

    ; allocate from kernel arena, note that allocations made with this can never be freed
    ; we return -1 for allocation failure, otherwise a pointer to the allocated memory
    IMPL_PRIM KRESERVE, 1, 1, 0, 1, 1
        PROLOGUE
        DPOPR ebx ; amount to alloc

        mov eax, [0x7c20]
        mov edx, [eax + (karena_entry - GVCT_START)] ; e820 entry
        mov ecx, [eax + (karena_here - GVCT_START)] ; arena allocation index

        ; if the new index'd be out of bounds, fail
        add ebx, ecx
        jc .fail
        cmp ebx, dword [edx + 8]
        ja .fail

        ; save updated idx, and return the previous idx + base,
        ; if the address overflows, abort and fail
        .success:
        add ecx, [edx]
        jc .fail
        mov [eax + (karena_here - GVCT_START)], ebx

        DPUSH ecx
        EPILOGUE
        ret

        .fail:
        DPUSH -1
        EPILOGUE
        ret
    END_IMPL

    ; initialize kernel arena, takes requested minimum size
    ; finds the smallest e820 entry of type 1 in the memory map of at least that size,
    ; and overwrites its type with 129 (KARENA) as well as captures a pointer
    ; to it, returns 0 on success and -1 on failure
    IMPL_PRIM KARENA_INIT, 1, 1, 0, 1, 1
        PROLOGUE
        DPOPR ecx ; length
        mov eax, [0x7c20]

        mov ebx, [0x7c00] ; start of smap
        .loop:
            cmp ebx, [0x7c04] ; end of smap
            je .end

            ; must be usable ram
            cmp dword [ebx + 16], 1
            jne .skip

            ; must be in 4GB address space
            cmp [ebx + 4], 0
            jne .skip
            cmp [ebx + 12], 0
            jne .skip
            mov edx, [ebx]
            add edx, [ebx + 8]
            jc .skip

            ; must be of at least the requested length
            cmp dword [ebx + 8], ecx
            jb .skip

            .success:
                mov [ebx + 16], 129
                mov dword [eax + (karena_entry - GVCT_START)], ebx
                mov dword [eax + (karena_here - GVCT_START)], 0
                DPUSH 0
                EPILOGUE
                ret

            .skip:
            add ebx, 20
            jmp .loop

        .end:
            DPUSH -1
            EPILOGUE
            ret
    END_IMPL

    ; reset kernel arena, takes no arguments and has no return value,
    ; after the call to this function all memory previously allocated
    ; with KRESERVE is rendered *invalid*, and the arena allocation pointer
    ; is reset to 0, making KRESERVE calls once more capable of succeeding
    IMPL_PRIM KARENA_REINIT, 1, 0, 0
        PROLOGUE
        ; tiny impl, but it's worth it to make this a function
        ; just because it makes the intent clearer
        mov eax, [0x7c20]
        mov [eax + (karena_here - GVCT_START)], 0
        EPILOGUE
        ret
    END_IMPL

    IMPL_PRIM REBOOT, 1, 0, 0
        cli
        ; triple-fault
        mov dword [0], 0
        mov dword [4], 0
        lidt [0]
        int 0xff

        ; in case we fail to triple-fault
        .hang:
            hlt
            jmp .hang
    END_IMPL

    ;##source/img_arth.asm@@impl
    ;##source/img_shell.asm@@impl
    ;##source/img_fatal.asm@@impl
    ;##source/img_console.asm@@impl
    ;##source/img_term.asm@@impl
    ;##source/img_kbd.asm@@impl
    ;##source/img_ringbuf.asm@@impl
END_SECTION

; word descriptor table
START_SECTION WD_TABLE
    ; main
    WORD_DESC INIT, 0
    WORD_DESC KMAIN, 0

    ; error handling
    ;##source/img_fatal.asm@@wd

    ; interrupts
    WORD_DESC INT_INIT, 0
    WORD_DESC SET_INT, 0

    ; console
    ;##source/img_console.asm@@wd

    ; terminal
    ;##source/img_term.asm@@wd

    ; command line
    ;##source/img_shell.asm@@wd

    ; keyboard
    ;##source/img_kbd.asm@@wd

    ; ring buffers
    ;##source/img_ringbuf.asm@@wd

    ; arithmetic, logic, and stack operations
    ;##source/img_arth.asm@@wd

    ; kernel arena
    WORD_DESC KRESERVE, 0
    WORD_DESC KARENA_INIT, 0
    WORD_DESC KARENA_REINIT, 0

    ; misc
    WORD_DESC REBOOT, 0
    WORD_DESC TIMER_INT, 0
    WORD_DESC TIMER_HOOK, 0
END_SECTION

; dictionary
START_SECTION DICT
    DICT_ENTRY INIT, "INIT"
    DICT_ENTRY KMAIN, "KMAIN"
    DICT_ENTRY TIMER_HOOK, "TIMER_HOOK"
    DICT_ENTRY INT_INIT, "INT_INIT"
    DICT_ENTRY SET_INT, "SET_INT"
    DICT_ENTRY TIMER_INT, "TIMER_INT"
    DICT_ENTRY KRESERVE, "KRESERVE"
    DICT_ENTRY KARENA_INIT, "KARENA_INIT"
    DICT_ENTRY KARENA_REINIT, "KARENA_REINIT"
    DICT_ENTRY REBOOT, "REBOOT"
    ;##source/img_arth.asm@@dict
    ;##source/img_shell.asm@@dict
    ;##source/img_fatal.asm@@dict
    ;##source/img_console.asm@@dict
    ;##source/img_term.asm@@dict
    ;##source/img_kbd.asm@@dict
    ;##source/img_ringbuf.asm@@dict
END_SECTION

; global-variable & constant table
START_SECTION GVCT
    karena_entry dd 0 ; address of memory-map entry containing kernel arena
    karena_here dd 0 ; offset from start of arena that new allocations start at

    ; main runtime stacks
    return_stack_base dd 0
    data_stack_base dd 0
    ; ISR stacks
    isr_return_stack dd 0
    isr_data_stack dd 0

    ; tick counter, tells us the number of times IRQ 0 fired,
    tkc_low dd 0
    tkc_high dd 0

    ; saved by TIMER_HOOK, used to decide how many iterations of TIMER_HOOK to run,
    ; also used to detect soft lockups (we have no way currently of detecting hard lockups)
    ; if this is more than 200 *lower* than the real tick counter, we can assume the OS locked up,
    ; since 200 ticks at 20Hz is 10 seconds this timer should never be an issue unless a real lockup happens.
    ; and if a task needs extra time it can manually give this a kick occasionally
    tkc_low_prev dd 0
    tkc_high_prev dd 0

    here dd HERE_START - GVCT_START ; cursor in the constant table
    latest dd %$LATEST ; latest defined dictionary entry

    ; bitmap that represents runnable tasks,
    ; the superloop in KMAIN invokes the respective handlers
    pending_work dd 0

    ; main console
    console dd 0

    ; kernel messages
    greetingmsg string `FIF IMG REVISION 1\n`
    initmsg string `Initialization complete. Entering main loop.\n`
    watchdogmsg string `Kernel soft lockup detected.\n`

    ; struct used by the jmp far in INIT to reload CS
    init_jmpptr:
        dd init_reload_cs - IMPL_TABLE_START
        dw 0x8 ; flat code segment

    align 8, db 0
    gdt_start:
        dq 0 ; must be null

        ; code, base = 0, limit = 4GB
        dw 0xffff ; limit 15:0
        dw 0 ; base 15:0
        db 0 ; base 23:16
        db 0b10011010 ; readable code segment, nonconforming
        db 0b11001111 ; last 4 bits in the limit, 4KB granularity and 32-bit size
        db 0 ; base 31:24

        ; data, base = 0, limit = 4GB
        dw 0xffff
        dw 0
        db 0
        db 0b10010010
        db 0b11001111
        db 0

    gdt_end:

    gdtr:
    dw gdt_end - gdt_start - 1 ; limit
    dd gdt_start - GVCT_START ; base

    align 8, db 0
    idt_start:
        times 256 dq 0 ; fake entries, we'll set these at runtime
    idt_end:
    idtr:
        dw idt_end - idt_start - 1
        dd idt_start - GVCT_START

    ; interrupt descriptor extension table, this lets us make ISRs respect late binding
    align 8, db 0
    idet_start:
    %rep 256
        ; jmp [edi + disp32]
        db 0xff, 0xa7
        dd 0 ; disp32, set this to WD_IDX * 12 whenever you want to set a new interrupt handler
        dw 0 ; padding so that each entry becomes 8 bytes
    %endrep
    idet_end:

    ;##source/img_shell.asm@@gvct
    ;##source/img_fatal.asm@@gvct
    ;##source/img_kbd.asm@@gvct
    ;##source/img_term.asm@@gvct

    HERE_START:
END_SECTION
