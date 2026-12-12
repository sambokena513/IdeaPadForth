
;  img_console.asm
;
;  Copyright (C) 2026 Samuel Peciar
;
;  This program is free software: you can redistribute it and/or modify
;  it under the terms of the GNU General Public License as published by
;  the Free Software Foundation, either version 3 of the License, or
;  any later version.



;@@impl

    ; initialize a console, returns -1 on failure, otherwise pointer to the console
    ; placeholder implementation, currently always returns a 50-line 40-column logical
    ; console mapped to the first VGA page
    IMPL_PRIM CONSOLE_INIT, 1, 0, 1
        PROLOGUE

        ; allocate memory
        DPUSH 8 + 8000 ; 2000 character cells
        FCALL KRESERVE
        DPOPR ebx
        cmp ebx, -1
        je .fail

        ; set up cell_buf, line_count, and line_length fields,
        ; and store the console pointer
        mov eax, [0x7c20]
        lea ecx, [ebx + 8]

        mov [ebx], ecx
        mov word [ebx + 4], 50 ; 50 lines
        mov word [ebx + 6], 40 ; 40 characters per line

        DPUSH ebx ; push console pointer for when we return

        ; map left half of screen to first 25 lines, and right half to next 25
        xor edx, edx
        xor ebx, ebx
        .map_row:
            .map_column:
                cmp ebx, 40
                jae .map_right

                .map_left:
                    DPUSH edx ; save row counter

                    ; get physical cell index (row * 80 + column)
                    ; and put into top half of eax, and into edx
                    mov eax, edx
                    xor edx, edx
                    mov edx, 80
                    mul edx
                    add eax, ebx
                    mov edx, eax

                    DPUSH edx ; save phys idx

                    ; calculate logical index
                    sub edx, ebx
                    shr edx, 1
                    add edx, ebx

                    ; construct top half of cell descriptor
                    shl eax, 16
                    or eax, 1 << 30 ; displayed
                    and eax, ~(1 << 31) ; dirty = false

                    ; bottom half
                    mov ax, 0x0720 ; space, light gray on black background

                    ; make the logical mapping
                    mov [ecx + edx*4], eax

                    DPOPR edx
                    ; flush it to VGA memory
                    mov word [0xb8000 + edx*2], ax
                    DPOPR edx
                    jmp .map_column_end

                .map_right:
                    ; very similar to map left, difference is that
                    ; logical index is not row * 40 + column,
                    ; but rather row * 40 + 1000 + column - 40

                    DPUSH edx ; save row counter

                    ; get physical cell index (row * 80 + column)
                    ; and put into top half of eax, and into edx
                    mov eax, edx
                    xor edx, edx
                    mov edx, 80
                    mul edx
                    add eax, ebx
                    mov edx, eax

                    DPUSH edx ; save phys idx

                    ; calculate logical index
                    sub edx, ebx
                    shr edx, 1
                    add edx, ebx
                    sub edx, 40

                    ; construct top half of cell descriptor
                    shl eax, 16
                    or eax, 1 << 30 ; displayed
                    and eax, ~(1 << 31) ; dirty = false

                    ; bottom half
                    mov ax, 0x0720 ; space, light gray on black background

                    ; make the logical mapping
                    mov [ecx + edx*4 + 1000*4], eax

                    DPOPR edx
                    ; flush it to VGA memory
                    mov word [0xb8000 + edx*2], ax
                    DPOPR edx

                .map_column_end:
                inc ebx
                cmp ebx, 80
                jne .map_column

            xor ebx, ebx
            inc edx
            cmp edx, 25
            jne .map_row

        .end:
            EPILOGUE
            ret

        .fail:
            DPUSH -1
            EPILOGUE
            ret
    END_IMPL

    ; render a glyph using a VGA text console,
    ; takes the console pointer, x_y coords (packed into one dword),
    ; and glyph + attributes (packed into one word)

    IMPL_PRIM RENDER_GLYPH, 1, 3, 2, 1, 0, 0
        PROLOGUE

        DPOPR ecx ; console
        DPOPR ebx ; x and y coords

        ; extract y position
        mov edx, ebx
        shr edx, 16

        ; validate y and x positions
        cmp dx, word [ecx + 4]
        jae .fail
        cmp bx, word [ecx + 6]
        jae .fail

        ; load logical cell idx into eax
        movzx eax, word [ecx + 6]
        mul edx
        movzx ebx, bx
        add eax, ebx

        ; load the mapping/flag word into ebx
        movzx ebx, word [ecx + 8 + eax*4 + 2]

        ; check the displayed flag
        test ebx, 1 << 14
        jnz .displayed

        .not_displayed:
            or word [ecx + 8 + eax*4 + 2], 1 << 15 ; set dirty flag

            ; render into shadow buffer
            mov word [ecx + 8 + eax*4], si

            xor esi, esi
            EPILOGUE
            ret

        .displayed:
            ; and out the flags so bx contains just the VGA index
            and ebx, ~(1 << 15 | 1 << 14)

            ; this part is just an optimization because of something I noticed,
            ; apps (like the terminal when scrolling) often try to logically move
            ; character cells even when both positions actually have the same content,
            ; thus skipping the rendering and display step for calls that would have no
            ; effect should make use of the console a lot faster (since VGA writes are slow)
            cmp word [ecx + 8 + eax*4], si
            je .end

            ; render and display
            mov word [ecx + 8 + eax*4], si
            mov word [0xb8000 + ebx*2], si

            .end:
            xor esi, esi
            EPILOGUE
            ret

        .fail:
            mov esi, 1
            EPILOGUE
            ret
    END_IMPL

    ; query the size of a console, returns line count and line length packed into dword,
    ; high word is y, and low word is x, note that this function is not really a "heavy config operation",
    ; it's best not to cache the result of this, but instead call it before every render_glyph() call to get
    ; the available size (which could in theory change at runtime)
    IMPL_PRIM QUERY_SIZE, 1, 1, 0, 1, 1
        PROLOGUE
        DPOPR eax
        DPUSH dword [eax + 4]
        rol esi, 16
        EPILOGUE
        ret
    END_IMPL

    ; given a console and x/y coordinates (packed in dword), return what is at that logical cell, or -1 on error
    IMPL_PRIM QUERY_CELL, 1, 2, 1, 0, 1, 3
        PROLOGUE
        DPOPR ecx ; console
        DPOPR ebx ; x and y coords

        ; extract y position
        mov edx, ebx
        shr edx, 16

        ; validate y and x positions
        cmp dx, word [ecx + 4]
        jae .fail
        cmp bx, word [ecx + 6]
        jae .fail

        ; load logical cell idx into eax
        movzx eax, word [ecx + 6]
        mul edx
        movzx ebx, bx
        add eax, ebx

        movzx edx, word [ecx + 8 + eax*4]

        .end:
            DPUSH edx
            EPILOGUE
            ret

        .fail:
            DPUSH -1
            EPILOGUE
            ret
    END_IMPL

    ; clear the screen of a logical console, takes console and the glyph-attribute
    ; pair to fill the console with
    IMPL_PRIM CLS, 1, 2, 1, 0, 0
        PROLOGUE
        DPOPR ebx

        ; put number of loop iterations into eax
        xor edx, edx
        movzx eax, word [ebx + 4]
        movzx ecx, word [ebx + 6]
        mul ecx

        ; eax = limit, ebx = cell array, ecx = idx, edx = glyph+attr
        mov ebx, [ebx]
        xor ecx, ecx
        DPOPR edx
        .loop:
            cmp ecx, eax
            je .end
            DPUSH eax

            mov eax, [ebx + ecx*4]
            mov ax, dx
            test eax, 1 << 30
            jz .not_displayed

            .displayed:
                mov [ebx + ecx*4], eax
                DPUSH edx

                mov edx, eax
                shr edx, 16
                and edx, ~(1 << 15 | 1 << 14)
                mov word [0xb8000 + edx*2], ax

                DPOPR edx
                jmp .end_iter

            .not_displayed:
                or eax, 1 << 31
                mov [ebx + ecx*4], eax

            .end_iter:
            DPOPR eax
            inc ecx
            jmp .loop
        .end:

        EPILOGUE
        ret
    END_IMPL

;@@wd
    WORD_DESC CONSOLE_INIT, 0
    WORD_DESC RENDER_GLYPH, 0
    WORD_DESC QUERY_SIZE, 0
    WORD_DESC QUERY_CELL, 0
    WORD_DESC CLS, 0

;@@dict
    DICT_ENTRY CONSOLE_INIT, "CONSOLE_INIT"
    DICT_ENTRY RENDER_GLYPH, "RENDER_GLYPH"
    DICT_ENTRY QUERY_SIZE, "QUERY_SIZE"
    DICT_ENTRY QUERY_CELL, "QUERY_CELL"
    DICT_ENTRY CLS, "CLS"
