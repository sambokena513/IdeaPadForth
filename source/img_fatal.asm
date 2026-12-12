
;  img_fatal.asm
;
;  Copyright (C) 2026 Samuel Peciar
;
;  This program is free software: you can redistribute it and/or modify
;  it under the terms of the GNU General Public License as published by
;  the Free Software Foundation, either version 3 of the License, or
;  any later version.



;@@impl

    ; the panic functions, organized by severity:
        ; OOPS - A fatal error where the runtime still mostly works,
        ; can use the normal terminal and drivers to output a configurable crash message
        ; and maybe write logs to disk or serial output, etc.

        ; STRESS - A fatal error where drivers can no longer be trusted,
        ; initializes a minimal emergency console, prints a message, and reboots

        ; PANIC - A fatal error where nothing can be trusted, tries to write a recognizable
        ; repeating pattern to VGA memory in the hopes of informing the user that there was
        ; a problem, and then reboots

    ; failures in these functions can escalate to the next level, but never deescalate
    ; currently only the highest-level PANIC is implemented

    ; takes string to print
    IMPL_PRIM OOPS, 1, 0, 0
        ; no ret here, but intermediate calls still need it
        ; to be ABI-compliant up to that point, so we need this
        PROLOGUE
        cli

        ; print error message
        mov eax, [0x7c20]
        lea ebx, [eax + (oopsmsg - GVCT_START) + 4]
        DPUSH ebx
        DPUSH dword [eax + (oopsmsg - GVCT_START)]
        FCALL TERM_RESET
        FCALL PUTS
        FCALL PUTS

        mov eax, [0x7c20]
        mov ecx, [eax + (tkc_low - GVCT_START)]
        mov edx, [eax + (tkc_high - GVCT_START)]

        ; wait for 10 seconds
        .wait:
            cli
            ; watchdog kick
            mov esi, [eax + (tkc_low - GVCT_START)]
            mov ebx, [eax + (tkc_high - GVCT_START)]
            mov [eax + (tkc_low_prev - GVCT_START)], esi
            mov [eax + (tkc_high_prev - GVCT_START)], ebx

            mov esi, [eax + (tkc_low - GVCT_START)]
            mov ebx, [eax + (tkc_high - GVCT_START)]

            sub esi, ecx
            sbb ebx, edx

            test ebx, ebx
            jnz .reboot
            cmp esi, 200
            jae .reboot

            sti
            hlt
            jmp .wait

        ; reboot by inducing a triple-fault
        .reboot:
            mov dword [0], 0
            mov dword [4], 0
            lidt [0]
            int 0xff

        .hang:
            hlt
            jmp .hang
    END_IMPL

    IMPL_PRIM STRESS, 1, 0, 0
        ; TODO: when I implement this,
        ; there shouldn't be a prologue or epilogue since STRESS is not allowed to make function calls
        ret
    END_IMPL

    IMPL_PRIM PANIC, 1, 0, 0
        ; no prologue or epilogue because PANIC does not perform function calls
        cli

        ; make it *very* noticeable that the kernel crashed
        xor ecx, ecx
        .loop:
            cmp ecx, 2000
            je .end_loop

            mov word [0xb8000 + ecx*2 + 0*2], 'P' | (0x47 << 8)
            mov word [0xb8000 + ecx*2 + 1*2], 'A' | (0x17 << 8)
            mov word [0xb8000 + ecx*2 + 2*2], 'N' | (0x47 << 8)
            mov word [0xb8000 + ecx*2 + 3*2], 'I' | (0x17 << 8)
            mov word [0xb8000 + ecx*2 + 4*2], 'C' | (0x47 << 8)

            mov word [0xb8000 + ecx*2 + 5*2], '!' | (0x17 << 8)
            mov word [0xb8000 + ecx*2 + 6*2], '!' | (0x47 << 8)
            mov word [0xb8000 + ecx*2 + 7*2], '!' | (0x17 << 8)
            mov word [0xb8000 + ecx*2 + 8*2], '!' | (0x47 << 8)
            mov word [0xb8000 + ecx*2 + 9*2], '!' | (0x17 << 8)

            add ecx, 10
            jmp .loop
        .end_loop:

        ; hang for a short time
        mov ecx, 0xfffff
        .hang:
            IO_WAIT
            loop .hang

        ; triple-fault
        mov dword [0], 0
        mov dword [4], 0
        lidt [0]
        int 0xff

        ; in case somehow we didn't triple-fault
        .hang_but_for_real:
            hlt
            jmp .hang_but_for_real
    END_IMPL

;@@wd
    WORD_DESC OOPS, 0
    WORD_DESC STRESS, 0
    WORD_DESC PANIC, 0

;@@dict
    DICT_ENTRY OOPS, "OOPS"
    DICT_ENTRY STRESS, "STRESS"
    DICT_ENTRY PANIC, "PANIC"

;@@gvct
    oopsmsg string `OOPS - An unrecoverable runtime error occurred, rebooting in a few seconds.\nError description: `
