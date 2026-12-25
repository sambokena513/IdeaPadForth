
;  img_pci.asm
;
;  Copyright (C) 2026 Samuel Peciar
;
;  This program is free software: you can redistribute it and/or modify
;  it under the terms of the GNU General Public License as published by
;  the Free Software Foundation, either version 3 of the License, or
;  any later version.



;@@impl

    ; ( register function device bus -- dword )
    IMPL_PRIM PCI_READ, 1, 4, 3, 2, 1, 0, 1, 4
        PROLOGUE

        ; grab args
        DPOPR eax
        DPOPR ebx
        DPOPR ecx
        DPOPR edx

        ; construct addr
        shl eax, 16
        shl ebx, 11
        shl ecx, 8
        or eax, ebx
        or eax, ecx
        and edx, 0xFC
        or eax, edx
        or eax, 0x80000000

        ; actually do the read
        mov dx, 0xCF8
        out dx, eax
        mov dx, 0xCFC
        in eax, dx

        ; return result
        DPUSH eax

        EPILOGUE
        ret
    END_IMPL

    ; ( -- )
    ; print out list of pci devices
    IMPL_PRIM PCI_LIST, 1, 0, 0
        PROLOGUE_LOCALS 1

        mov byte [edx], 0
        mov byte [edx + 1], 0
        mov byte [edx + 2], 0

        ; brute force scan, later I might change this to scan only found busses
        .bus_loop:
            .device_loop:
                cmp byte [edx + 1], 32
                je .end_device_loop
                    .function_loop:
                        cmp byte [edx + 2], 8
                        je .end_function_loop

                        DPUSH 0
                        movzx eax, byte [edx + 2]
                        DPUSH eax
                        movzx eax, byte [edx + 1]
                        DPUSH eax
                        movzx eax, byte [edx]
                        DPUSH eax

                        FCALL PCI_READ
                        
                        DPOPR eax
                        cmp ax, 0xffff
                        je .skip

                        DPUSH eax
                        shr esi, 16
                        and esi, 0xffff
                        DPUSH eax
                        and esi, 0xffff
                        
                        FCALL PUTH
                        DPUSH ':'
                        FCALL PUTC
                        FCALL PUTH
                        DPUSH 10
                        FCALL PUTC

                        .skip:
                        inc byte [edx + 2]
                        jmp .function_loop
                        .end_function_loop:
                        mov byte [edx + 2], 0

                inc byte [edx + 1]
                jmp .device_loop
                .end_device_loop:
                mov byte [edx + 1], 0

            add byte [edx], 1
            jc .end_bus_loop
            jmp .bus_loop
        .end_bus_loop:

        EPILOGUE
        ret
    END_IMPL

;@@wd
    WORD_DESC PCI_READ, 0
    WORD_DESC PCI_LIST, 0

;@@dict
    DICT_ENTRY PCI_READ, "PCI_READ"
    DICT_ENTRY PCI_LIST, "PCI_LIST"

;@@gvct

