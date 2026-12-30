
;  img_arth.asm
;
;  Copyright (C) 2026 Samuel Peciar
;
;  This program is free software: you can redistribute it and/or modify
;  it under the terms of the GNU General Public License as published by
;  the Free Software Foundation, either version 3 of the License, or
;  any later version.



;@@impl
    ; ( v0 -- v0 v0 )
    IMPL_PRIM DUP, 1, 1, 0, 2, 0, 0
        PROLOGUE_NOEDX
        DDUP
        EPILOGUE_NOEDX
        ret
    END_IMPL

    ; ( v1 v0 -- v0 v1 )
    IMPL_PRIM SWAP, 1, 2, 1, 0, 2, 0, 1
        PROLOGUE_NOEDX
        DSWAP
        EPILOGUE_NOEDX
        ret
    END_IMPL

    ; ( v2 v1 v0 -- v1 v0 v2 )
    IMPL_PRIM ROT, 1, 3, 2, 1, 0, 3, 1, 0, 2
        PROLOGUE_NOEDX
        mov eax, esi
        mov ebx, [ebp - 4]
        mov ecx, [ebp - 8]

        mov esi, ecx
        mov [ebp - 4], eax
        mov [ebp - 8], ebx
        EPILOGUE_NOEDX
        ret
    END_IMPL

    ; ( v2 v1 v0 -- v0 v2 v1 )
    IMPL_PRIM MINUS_ROT, 1, 3, 2, 1, 0, 3, 0, 2, 1
        PROLOGUE_NOEDX
        mov eax, esi
        mov ebx, [ebp - 4]
        mov ecx, [ebp - 8]

        mov esi, ebx
        mov [ebp - 4], ecx
        mov [ebp - 8], eax
        EPILOGUE_NOEDX
        ret
    END_IMPL

    ; ( v1 v0 -- v1 v0 v1 )
    IMPL_PRIM OVER, 1, 2, 1, 0, 3, 1, 0, 1
        PROLOGUE_NOEDX
        DPUSH dword [ebp - 4]
        EPILOGUE_NOEDX
        ret
    END_IMPL

    ; ( v0 -- )
    IMPL_PRIM POP, 1, 1, 0, 0
        PROLOGUE_NOEDX
        DPOP
        EPILOGUE_NOEDX
        ret
    END_IMPL

    ; ( v1 v0 -- v0 )
    IMPL_PRIM NIP, 1, 1, 0, 0
        PROLOGUE_NOEDX
        sub ebp, 4
        EPILOGUE_NOEDX
        ret
    END_IMPL

    ; ( v1 v0 -- v0+v1 )
    IMPL_PRIM DADD, 1, 2, 1, 0, 1, 2
        PROLOGUE_NOEDX
        add esi, [ebp - 4]
        sub ebp, 4
        EPILOGUE_NOEDX
        ret
    END_IMPL

    ; ( v1 v0 -- v0-v1 )
    IMPL_PRIM DSUB, 1, 2, 1, 0, 1, 2
        PROLOGUE_NOEDX
        sub esi, [ebp - 4]
        sub ebp, 4
        EPILOGUE_NOEDX
        ret
    END_IMPL

    ; ( v1 v0 -- v0*v1 )
    IMPL_PRIM DMUL, 1, 2, 1, 0, 1, 2
        PROLOGUE_NOEDX
        imul esi, [ebp - 4]
        sub ebp, 4
        EPILOGUE_NOEDX
        ret
    END_IMPL

    ; ( v1 v0 -- v0/v1 )
    IMPL_PRIM DDIV, 1, 2, 1, 0, 1, 2
        PROLOGUE
        mov eax, esi
        cdq
        idiv dword [ebp - 4]
        mov esi, eax
        sub ebp, 4
        EPILOGUE
        ret
    END_IMPL

    ; ( v1 v0 -- v0%v1 )
    IMPL_PRIM DMOD, 1, 2, 1, 0, 1, 2
        PROLOGUE
        mov eax, esi
        cdq
        idiv dword [ebp - 4]
        mov esi, edx
        sub ebp, 4
        EPILOGUE
        ret
    END_IMPL

    ; ( v1 v0 -- v0/v1 : unsigned )
    IMPL_PRIM DDIVU, 1, 2, 1, 0, 1, 2
        PROLOGUE
        mov eax, esi
        xor edx, edx
        div dword [ebp - 4]
        mov esi, eax
        sub ebp, 4
        EPILOGUE
        ret
    END_IMPL

    ; ( v1 v0 -- v0%v1 : unsigned )
    IMPL_PRIM DMODU, 1, 2, 1, 0, 1, 2
        PROLOGUE
        mov eax, esi
        xor edx, edx
        div dword [ebp - 4]
        mov esi, edx
        sub ebp, 4
        EPILOGUE
        ret
    END_IMPL

    ; ( v0 -- v1 )
    IMPL_PRIM FETCHB, 1, 1, 0, 1, 1
        PROLOGUE_NOEDX
        movsxb esi, byte [esi]
        EPILOGUE_NOEDX
        ret
    END_IMPL

    ; ( v0 -- v1 )
    IMPL_PRIM FETCHW, 1, 1, 0, 1, 1
        PROLOGUE_NOEDX
        movsxw esi, word [esi]
        EPILOGUE_NOEDX
        ret
    END_IMPL

    ; ( v0 -- v1 )
    IMPL_PRIM FETCHD, 1, 1, 0, 1, 1
        PROLOGUE_NOEDX
        mov esi, dword [esi]
        EPILOGUE_NOEDX
        ret
    END_IMPL

    ; ( v1 v0 -- )
    IMPL_PRIM STOREB, 1, 2, 1, 0, 0
        PROLOGUE_NOEDX
        DPOPR eax
        DPOPR ebx
        mov byte [eax], bl
        EPILOGUE_NOEDX
        ret
    END_IMPL

    ; ( v1 v0 -- )
    IMPL_PRIM STOREW, 1, 2, 1, 0, 0
        PROLOGUE_NOEDX
        DPOPR eax
        DPOPR ebx
        mov word [eax], bx
        EPILOGUE_NOEDX
        ret
    END_IMPL

    ; ( v1 v0 -- )
    IMPL_PRIM STORED, 1, 2, 1, 0, 0
        PROLOGUE_NOEDX
        DPOPR eax
        DPOPR ebx
        mov dword [eax], ebx
        EPILOGUE_NOEDX
        ret
    END_IMPL

    ; todo: bitwise operations and more arithmetic

    ; technically not arithmetic, but there's no better file to put this in honestly

    ; ( io-addr -- result )
    IMPL_PRIM INB, 1, 1, 0, 1, 1
        PROLOGUE
        mov dx, si
        in al, dx
        movzx esi, al
        EPILOGUE
        ret
    END_IMPL

    ; ( io-addr -- result )
    IMPL_PRIM INW, 1, 1, 0, 1, 1
        PROLOGUE
        mov dx, si
        in ax, dx
        movzx esi, ax
        EPILOGUE
        ret
    END_IMPL

    ; ( io-addr -- result )
    IMPL_PRIM IND, 1, 1, 0, 1, 1
        PROLOGUE
        mov dx, si
        in eax, dx
        mov esi, eax
        EPILOGUE
        ret
    END_IMPL

    ; ( arg io-addr -- )
    IMPL_PRIM OUTB, 1, 2, 1, 0, 0
        PROLOGUE
        DPOPR edx
        DPOPR eax
        out dx, al
        EPILOGUE
        ret
    END_IMPL

    ; ( arg io-addr -- )
    IMPL_PRIM OUTW, 1, 2, 1, 0, 0
        PROLOGUE
        DPOPR edx
        DPOPR eax
        out dx, ax
        EPILOGUE
        ret
    END_IMPL

    ; ( arg io-addr -- )
    IMPL_PRIM OUTD, 1, 2, 1, 0, 0
        PROLOGUE
        DPOPR edx
        DPOPR eax
        out dx, eax
        EPILOGUE
        ret
    END_IMPL

;@@wd
    WORD_DESC DUP, STATIC | PURE
    WORD_DESC SWAP, STATIC | PURE
    WORD_DESC ROT, STATIC | PURE
    WORD_DESC MINUS_ROT, STATIC | PURE
    WORD_DESC OVER, STATIC | PURE
    WORD_DESC POP, STATIC | PURE
    WORD_DESC NIP, STATIC | PURE

    WORD_DESC DADD, STATIC | PURE
    WORD_DESC DSUB, STATIC | PURE
    WORD_DESC DMUL, STATIC | PURE
    WORD_DESC DDIV, STATIC | PURE
    WORD_DESC DMOD, STATIC | PURE
    WORD_DESC DDIVU, STATIC | PURE
    WORD_DESC DMODU, STATIC | PURE

    WORD_DESC FETCHB, STATIC | PURE
    WORD_DESC FETCHW, STATIC | PURE
    WORD_DESC FETCHD, STATIC | PURE
    WORD_DESC STOREB, STATIC | PURE
    WORD_DESC STOREW, STATIC | PURE
    WORD_DESC STORED, STATIC | PURE

    WORD_DESC INB, STATIC
    WORD_DESC INW, STATIC
    WORD_DESC IND, STATIC
    WORD_DESC OUTB, STATIC
    WORD_DESC OUTW, STATIC
    WORD_DESC OUTD, STATIC

;@@dict
    DICT_ENTRY DUP, "DUP"
    DICT_ENTRY SWAP, "SWAP"
    DICT_ENTRY ROT, "ROT"
    DICT_ENTRY MINUS_ROT, "-ROT"
    DICT_ENTRY OVER, "OVER"
    DICT_ENTRY POP, "POP"
    DICT_ENTRY NIP, "NIP"

    DICT_ENTRY DADD, "+"
    DICT_ENTRY DSUB, "-"
    DICT_ENTRY DMUL, "*"
    DICT_ENTRY DDIV, "/"
    DICT_ENTRY DMOD, "%"
    DICT_ENTRY DDIVU, "/u"
    DICT_ENTRY DMODU, "%u"

    DICT_ENTRY FETCHB, "@b"
    DICT_ENTRY FETCHW, "@w"
    DICT_ENTRY FETCHD, "@d"
    DICT_ENTRY STOREB, "!b"
    DICT_ENTRY STOREW, "!w"
    DICT_ENTRY STORED, "!d"

    DICT_ENTRY INB, "p@b"
    DICT_ENTRY INW, "p@w"
    DICT_ENTRY IND, "p@d"
    DICT_ENTRY OUTB, "p!b"
    DICT_ENTRY OUTW, "p!w"
    DICT_ENTRY OUTD, "p!d"
