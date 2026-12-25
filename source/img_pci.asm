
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
    IMPL_PRIM LSPCI, 1, 0, 0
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

                        movzx eax, byte [edx + 2]
                        DPUSH eax
                        movzx eax, byte [edx + 1]
                        DPUSH eax
                        movzx eax, byte [edx]
                        DPUSH eax

                        DPUSH 2
                        FCALL PUTHV
                        DPUSH ':'
                        FCALL PUTC
                        DPUSH 1
                        FCALL PUTHV
                        DPUSH '.'
                        FCALL PUTC
                        DPUSH 1
                        FCALL PUTHV
                        DPUSH 32
                        FCALL PUTC

                        ; get class
                        DPUSH 8
                        movzx eax, byte [edx + 2]
                        DPUSH eax
                        movzx eax, byte [edx + 1]
                        DPUSH eax
                        movzx eax, byte [edx]
                        DPUSH eax

                        FCALL PCI_READ
                        DPOPR eax
                        shr eax, 24

                        mov ebx, [0x7c20]
                        cmp eax, 0x40
                        je .coprocessor
                        ja .unknown
                        cmp eax, 0x13
                        ja .unknown

                        .normal:
                            movzx ecx, word [ebx + (pci_class_map - GVCT_START) + eax*2]
                            mov eax, [ebx + (pci_classes - GVCT_START) + ecx]
                            lea ecx, [ebx + (pci_classes - GVCT_START) + ecx + 4]
                            jmp .after_class

                        .coprocessor:
                            mov eax, [ebx + (pci_class_40 - GVCT_START)]
                            lea ecx, [ebx + (pci_class_40 - GVCT_START) + 4]
                            jmp .after_class

                        .unknown:
                            mov eax, [ebx + (pci_class_unknown - GVCT_START)]
                            lea ecx, [ebx + (pci_class_unknown - GVCT_START) + 4]

                        .after_class:
                        DPUSH ecx
                        DPUSH eax
                        FCALL PUTS

                        DPUSH 32
                        FCALL PUTC
                        DPUSH 4
                        FCALL PUTHV
                        DPUSH ':'
                        FCALL PUTC
                        DPUSH 4
                        FCALL PUTHV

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
    WORD_DESC LSPCI, 0

;@@dict
    DICT_ENTRY PCI_READ, "PCI_READ"
    DICT_ENTRY LSPCI, "LSPCI"

;@@gvct
    pci_classes:
    pci_class_0 string "Unclassified"
    pci_class_1 string "Mass Storage Controller"
    pci_class_2 string "Network Controller"
    pci_class_3 string "Display Controller"
    pci_class_4 string "Multimedia Controller"
    pci_class_5 string "Memory Controller"
    pci_class_6 string "Bridge"
    pci_class_7 string "Simple Communication Controller"
    pci_class_8 string "Base System Peripheral"
    pci_class_9 string "Input Device Controller"
    pci_class_A string "Docking Station"
    pci_class_B string "Processor"
    pci_class_C string "Serial Bus Controller"
    pci_class_D string "Wireless Controller"
    pci_class_E string "Intelligent Controller"
    pci_class_F string "Satellite Communications Controller"
    pci_class_10 string "Encryption Controller"
    pci_class_11 string "Signal Processing Controller"
    pci_class_12 string "Processing Accelerator"
    pci_class_13 string "Non-Essential Instrumentation"
    pci_class_40 string "Co-Processor"
    pci_class_unknown string "Unknown"

    pci_class_map: ; only maps the low classes (up to 0x13)
    dw pci_class_0 - pci_classes
    dw pci_class_1 - pci_classes
    dw pci_class_2 - pci_classes
    dw pci_class_3 - pci_classes
    dw pci_class_4 - pci_classes
    dw pci_class_5 - pci_classes
    dw pci_class_6 - pci_classes
    dw pci_class_7 - pci_classes
    dw pci_class_8 - pci_classes
    dw pci_class_9 - pci_classes
    dw pci_class_A - pci_classes
    dw pci_class_B - pci_classes
    dw pci_class_C - pci_classes
    dw pci_class_D - pci_classes
    dw pci_class_E - pci_classes
    dw pci_class_F - pci_classes
    dw pci_class_10 - pci_classes
    dw pci_class_11 - pci_classes
    dw pci_class_12 - pci_classes
    dw pci_class_13 - pci_classes
