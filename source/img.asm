
;  img.asm
;
;  Copyright (C) 2026 Samuel Peciar
;
;  This program is free software: you can redistribute it and/or modify
;  it under the terms of the GNU General Public License as published by
;  the Free Software Foundation, either version 3 of the License, or
;  any later version.


cpu 386 ; so that NASM warns us if we start doing anything weird, this is meant to be able to at least in theory run on an 80386 after all
bits 32 ; it's an IA32 system
org 0 ; not actually loaded at 0x00000000, but this gives us simple relative label offsets

;##source/img_macros.asm@@start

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

        ; initialize buddy allocator
        FCALL BUDDY_INIT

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
        and al, ~((1 << 0) | (1 << 1) | (1 << 2))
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

        DPUSH dword [eax + (karena_limit - GVCT_START)]
        DPUSH dword [eax + (karena_here - GVCT_START)]

        FCALL PUTI
        DPUSH '/'
        FCALL PUTC
        FCALL PUTI
        DPUSH 10
        FCALL PUTC

        ; print kernel init message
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

    IMPL_PRIM _CLI, 1, 0, 0
        PROLOGUE
        cli
        EPILOGUE
        ret
    END_IMPL

    IMPL_PRIM _STI, 1, 0, 0
        PROLOGUE
        sti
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

    %ifdef NEWYEAR
        IMPL_PRIM NEWYEAR, 1, 0, 0
            PROLOGUE_NOEDX
            mov eax, [0x7c20]
            mov ebx, [eax + (newyearmsg - GVCT_START)]
            lea eax, [eax + (newyearmsg - GVCT_START) + 4]
            DPUSH eax
            DPUSH ebx
            FCALL OOPS
            EPILOGUE_NOEDX
        END_IMPL
    %endif

    ;##source/img_pci.asm@@impl
    ;##source/img_mem.asm@@impl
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
    WORD_DESC _CLI, 0
    WORD_DESC _STI, 0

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

    ; memory subsystem
    ;##source/img_mem.asm@@wd

    ; pci device discovery and management
    ;##source/img_pci.asm@@wd

    ; misc
    %ifdef NEWYEAR
        WORD_DESC NEWYEAR, 0
    %endif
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
    DICT_ENTRY _CLI, "CLI"
    DICT_ENTRY _STI, "STI"
    DICT_ENTRY TIMER_INT, "TIMER_INT"
    DICT_ENTRY REBOOT, "REBOOT"
    %ifdef NEWYEAR
        DICT_ENTRY NEWYEAR, "NEWYEAR"
    %endif
    ;##source/img_pci.asm@@dict
    ;##source/img_mem.asm@@dict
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
    initmsg string `INIT - Done.\n`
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

    %ifdef NEWYEAR
        newyearmsg string `Happy New Year!\n`
    %endif

    ;##source/img_pci.asm@@gvct
    ;##source/img_mem.asm@@gvct
    ;##source/img_shell.asm@@gvct
    ;##source/img_fatal.asm@@gvct
    ;##source/img_kbd.asm@@gvct
    ;##source/img_term.asm@@gvct

    HERE_START:
END_SECTION

%warning Size of kernel image is %eval($ - $$) bytes
