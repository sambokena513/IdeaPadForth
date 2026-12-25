
;  img_term.asm
;
;  Copyright (C) 2026 Samuel Peciar
;
;  This program is free software: you can redistribute it and/or modify
;  it under the terms of the GNU General Public License as published by
;  the Free Software Foundation, either version 3 of the License, or
;  any later version.



;@@impl

    ; consume keycodes from the keyboard driver,
    ; decode into ascii characters, and buffer them into a line,
    ; which may be submitted to an application by pressing any character
    ; that maps to a newline
    IMPL_PRIM TERMINAL_DRIVER, 1, 0, 0
        PROLOGUE
        .loop:
            mov eax, [0x7c20]

            DPUSH dword [eax + (kbd_driver_key_buf - GVCT_START)]

            ; the only error for this is overflow, and we're fine with dropping
            ; characters if we get called too infrequently, so we'll just clear
            ; the error field and continue
            mov word [esi + 6], 0

            FCALL RING_TRY_DEQUEUE
            mov eax, [0x7c20] ; restore eax after function call
            DPOPR ecx
            DPOPR ebx

            test ecx, ecx
            jz .dequeued

            ; if the buffer is empty, check if the driver is running
            .buf_empty:
            cmp byte [eax + (kbd_driver_state - GVCT_START)], KBD_DRVR_ERR
            jne .end
                ; reset driver state on error
                mov byte [eax + (kbd_driver_state - GVCT_START)], KBD_DRVR_NEUTRAL

                ; clear scancode buf
                cli
                    DPUSH eax
                    DPUSH ebx

                    DPUSH dword [eax + (kbd_driver_scan_buf - GVCT_START)]
                    FCALL RING_REINIT

                    DPOPR ebx
                    DPOPR eax
                sti

                ; reset keyboard state
                mov ebx, [eax + (kbd_driver_kbd_state - GVCT_START)]
                mov dword [ebx], 0
                mov dword [ebx + 4], 0
                mov dword [ebx + 8], 0
                mov dword [ebx + 12], 0
                jmp .end

            .dequeued:

            ; ignore key release events
            test ebx, (1 << 7)
            jnz .loop

            mov edx, [eax + (kbd_driver_kbd_state - GVCT_START)]

            ; if sysrq is pressed, perform its special semantics rather than a normal keypress
            ; TODO: eventually make sysrq handling a separate driver *between* the keyboard and terminal layer
            test dword [edx + (0x7f / 32 * 4)], 1 << (0x7f % 32)
            jnz .sysrq

            ; check if shift and/or altgr are pressed
            test dword [edx + (0x0e / 32 * 4)], 1 << (0x0e % 32) ; left shift
            setnz cl
            test dword [edx + (0x57 / 32 * 4)], 1 << (0x57 % 32) ; right alt
            setnz ch

            cmp cx, (1 << 0 | 1 << 8)
            je .shift_alt
            cmp cx, (1 << 8)
            je .alt
            cmp cx, (1 << 0)
            je .shift

            ; depending on modifier keys, index table differently
            .normal:
                movzx ebx, byte [eax + (char_map - GVCT_START) + ebx*4]
                jmp .handle_key

            .shift_alt:
                movzx ebx, byte [eax + (char_map - GVCT_START) + ebx*4 + 3]
                jmp .handle_key

            .alt:
                movzx ebx, byte [eax + (char_map - GVCT_START) + ebx*4 + 2]
                jmp .handle_key

            .shift:
                movzx ebx, byte [eax + (char_map - GVCT_START) + ebx*4 + 1]
                jmp .handle_key

            .sysrq:
                cmp ebx, 0x17 ; C keycode
                je .sysrq_crash
                cmp ebx,  0x21 ; R keycode
                je .sysrq_reset

                jmp .loop

            ; clear the screen
            .sysrq_reset:
                FCALL TERM_RESET
                jmp .loop

            ; crash the OS by causing the watchdog timer to run out
            .sysrq_crash:
                sti
                hlt
                jmp .sysrq_crash

            .handle_key:
                test ebx, ebx
                jz .unmapped
                cmp ebx, 1 ; keycodes mapped to SOH are deliberately meant to be ignored
                je .loop

                cmp ebx, 8 ; keycodes mapped to backspace produce "\b \b" instead
                je .backspace
                cmp ebx, 10 ; keycodes mapped to newline produce crlf instead
                je .newline

                ; add character to buffer and print
                call near .emit_char

                jmp .loop

            ; handle unmapped key, these we treat as equivalent to '^?'
            .unmapped:
                mov ebx, '^'
                call near .emit_char
                mov ebx, '?'
                call near .emit_char

                jmp .loop

            .newline:
                ; wake whatever is waiting on the terminal
                movzx ebx, byte [eax + (terminal_cbuf_consumer - GVCT_START)]
                bts dword [eax + (pending_work - GVCT_START)], ebx

                ; add newline to buffer
                DPUSH 10
                DPUSH dword [eax + (terminal_cbuf - GVCT_START)]
                FCALL RING_TRY_ENQUEUE
                DPOPR ecx

                mov eax, [0x7c20]

                test ecx, ecx
                jnz .loop

                ; submit line by making it visible to applications
                mov ebx, [eax + (terminal_cbuf - GVCT_START)]
                mov ecx, [ebx + 8]
                mov [eax + (terminal_cbuf_rlimit - GVCT_START)], ecx

                ; display the new line
                FCALL TERM_CR
                FCALL TERM_LN
                jmp .loop

            .backspace:
                ; if we are already at the start of the line, do nothing
                mov ebx, [eax + (terminal_cbuf - GVCT_START)]
                mov ecx, [ebx + 8]
                cmp ecx, [eax + (terminal_cbuf_rlimit - GVCT_START)]
                je .loop

                ; decrement the write index
                dec dword [ebx + 8]

                FCALL TERM_BACKSPACE
                DPUSH 32
                FCALL PUTC
                FCALL TERM_BACKSPACE
                jmp .loop

        .end:
            and dword [eax + (pending_work - GVCT_START)], ~(1 << 2) ; clear pending work for terminal
            EPILOGUE
            ret

        ; helper for attempting to enqueue and print a character, assumes character is in ebx
        .emit_char:
            PROLOGUE
            ; in case a line was just submitted with no space left
            DPUSH ebx
            DPUSH dword [eax + (terminal_cbuf - GVCT_START)]
            FCALL RING_ISFULL
            DPOPR ecx
            DPOPR ebx
            mov eax, [0x7c20]
            test ecx, ecx
            jz .emit_char_try
                ; wake whatever is waiting on the terminal since it *clearly*
                ; has some issues if the whole line buffer filled up *with*
                ; available data to read
                movzx ebx, byte [eax + (terminal_cbuf_consumer - GVCT_START)]
                bts dword [eax + (pending_work - GVCT_START)], ebx
                EPILOGUE
                ret

            .emit_char_try:
            mov edx, [eax + (terminal_cbuf - GVCT_START)]
            dec dword [edx + 12] ; so we keep one extra char of space

            ; try to enqueue
            DPUSH ebx
            DDUP
            DPUSH edx
            FCALL RING_TRY_ENQUEUE
            DPOPR ecx
            DPOPR ebx

            test ecx, ecx
            jnz .emit_char_nospace

            .emit_char_good:
                DPUSH ebx
                FCALL PUTC

            .emit_char_nospace:
                ; undo the decrement
                mov eax, [0x7c20]
                mov edx, [eax + (terminal_cbuf - GVCT_START)]
                inc dword [edx + 12]
                EPILOGUE
                ret
    END_IMPL

    ; initialize terminal, args are the console to display on
    ; and attribute bytes to use for normal text and for the cursor
    ; returns 0 on success, or -1 on failure
    IMPL_PRIM TERMINAL_INIT, 1, 3, 2, 1, 0, 1, 3
        PROLOGUE
        mov eax, [0x7c20]

        DPOPR ebx
        DPOPR ecx
        DPOPR edx

        ; set up variables
        mov [eax + (terminal_console - GVCT_START)], ebx
        mov byte [eax + (terminal_attr - GVCT_START)], cl
        mov byte [eax + (terminal_cursorattr - GVCT_START)], dl
        mov ch, cl
        mov cl, 0x20
        mov word [eax + (terminal_cursorbuf - GVCT_START)], cx

        FCALL TERM_RESET

        ; mark the terminal as the keycode consumer and initialize key buf
        DPUSH 1
        DPUSH 256
        DPUSH 256 + 16
        FCALL KRESERVE
        cmp esi, -1
        je .fail

        mov eax, [0x7c20]
        mov dword [eax + (kbd_driver_key_buf - GVCT_START)], esi
        mov byte [eax + (kbd_driver_consumer_task - GVCT_START)], 2

        FCALL RING_INIT

        ; initialize character buffer
        DPUSH 1
        DPUSH 256
        DPUSH 256 + 16
        FCALL KRESERVE
        cmp esi, -1
        je .fail

        mov eax, [0x7c20]
        mov dword [eax + (terminal_cbuf - GVCT_START)], esi
        mov dword [eax + (terminal_cbuf_rlimit - GVCT_START)], 0

        FCALL RING_INIT

        DPUSH 0
        EPILOGUE
        ret

        .fail:
            DPOP
            DPOP
            DPOP

            DPUSH -1
            EPILOGUE
            ret
    END_IMPL

    ; scroll the terminal back one line
    IMPL_PRIM SCROLL, 1, 0, 0
        PROLOGUE
        ; stop displaying cursor by swapping it back with what's under it
        mov eax, [0x7c20]
        movzx ebx, word [eax + (terminal_cursorbuf - GVCT_START)]
        DPUSH ebx
        DPUSH dword [eax + (terminal_cursor - GVCT_START)]
        DPUSH dword [eax + (terminal_console - GVCT_START)]
        FCALL RENDER_GLYPH
        DPOP

        ; get console size, this decides where to put the cursor,
        ; and how to copy backwards
        mov eax, [0x7c20]
        DPUSH dword [eax + (terminal_console - GVCT_START)]
        FCALL QUERY_SIZE

        ; shift cursor back one line
        mov eax, [0x7c20]
        sub word [eax + (terminal_cursor - GVCT_START) + 2], 1
        adc word [eax + (terminal_cursor - GVCT_START) + 2], 0

        ; copy lines backwards
        DPOPR ebx

        mov ecx, ebx
        movzx ebx, bx ; column count

        ; line count - 1
        shr ecx, 16
        dec ecx

        xor edx, edx ; line idx
        .copy_line:
            cmp edx, ecx
            je .endcpy

            xor eax, eax ; column idx
            .copy_column:
                DPUSH eax
                DPUSH ebx
                DPUSH ecx
                DPUSH edx

                ; move data from one line ahead to this one
                DDUP
                inc edx
                shl edx, 16
                or edx, eax
                DPUSH edx
                DSWAP
                DPOPR edx
                shl edx, 16
                or edx, eax
                DPUSH edx
                DSWAP

                mov eax, [0x7c20]
                DPUSH dword [eax + (terminal_console - GVCT_START)]
                FCALL QUERY_CELL
                DSWAP

                mov eax, [0x7c20]
                DPUSH dword [eax + (terminal_console - GVCT_START)]
                FCALL RENDER_GLYPH
                DPOP

                DPOPR edx
                DPOPR ecx
                DPOPR ebx
                DPOPR eax

                inc eax
                cmp eax, ebx
                jne .copy_column

            inc edx
            jmp .copy_line
        .endcpy:

        ; empty the bottom line to get it ready for new text
        xor eax, eax
        .fill:
            DPUSH eax
            DPUSH ebx
            DPUSH ecx
            DPUSH edx

            DPUSH ecx
            shl esi, 16
            or esi, eax

            mov eax, [0x7c20]
            movzx ebx, byte [eax + (terminal_attr - GVCT_START)]
            shl ebx, 8
            or ebx, 0x20
            DPUSH ebx
            DSWAP

            DPUSH dword [eax + (terminal_console - GVCT_START)]
            FCALL RENDER_GLYPH
            DPOP

            DPOPR edx
            DPOPR ecx
            DPOPR ebx
            DPOPR eax

            inc eax
            cmp eax, ebx
            jne .fill

        ; re-render cursor now that scrolling's done
        mov eax, [0x7c20]
        mov bh, byte [eax + (terminal_cursorattr - GVCT_START)]
        mov bl, 0x20
        movzx ebx, bx
        DPUSH ebx
        DPUSH dword [eax + (terminal_cursor - GVCT_START)]
        DPUSH dword [eax + (terminal_console - GVCT_START)]
        FCALL RENDER_GLYPH
        DPOP
        EPILOGUE
        ret
    END_IMPL

    ; reset the cursor position of the terminal, and clear the screen
    ; with the current attribute bytes, then display the cursor
    IMPL_PRIM TERM_RESET, 1, 0, 0
        PROLOGUE
        mov eax, [0x7c20]
        mov dword [eax + (terminal_cursor - GVCT_START)], 0
        mov ch, byte [eax + (terminal_attr - GVCT_START)]
        mov cl, 0x20
        movzx ecx, cx

        mov word [eax + (terminal_cursorbuf - GVCT_START)], cx

        DPUSH ecx
        DPUSH dword [eax + (terminal_console - GVCT_START)]
        FCALL CLS

        mov eax, [0x7c20]
        mov bh, byte [eax + (terminal_cursorattr - GVCT_START)]
        mov bl, 0x20
        movzx ebx, bx
        DPUSH ebx
        DPUSH dword [eax + (terminal_cursor - GVCT_START)]
        DPUSH dword [eax + (terminal_console - GVCT_START)]
        FCALL RENDER_GLYPH
        DPOP
        EPILOGUE
        ret
    END_IMPL

    ; move the cursor back one position
    IMPL_PRIM TERM_BACKSPACE, 1, 0, 0
        PROLOGUE
        mov eax, [0x7c20]

        ; make sure that we can go backwards
        cmp dword [eax + (terminal_cursor - GVCT_START)], 0
        jnz .good
        EPILOGUE
        ret

        .good:
            ; undisplay old cursor position
            movzx ebx, word [eax + (terminal_cursorbuf - GVCT_START)]
            DPUSH ebx
            DPUSH dword [eax + (terminal_cursor - GVCT_START)]
            DPUSH dword [eax + (terminal_console - GVCT_START)]
            FCALL RENDER_GLYPH
            DPOP

            ; dec either x or y position
            mov eax, [0x7c20]
            cmp word [eax + (terminal_cursor - GVCT_START)], 0
            je .line_dec

            .char_dec:
                dec word [eax + (terminal_cursor - GVCT_START)]
                jmp .after_dec
            .line_dec:
                dec word [eax + (terminal_cursor - GVCT_START) + 2]

                ; since we moved back a line, we need to go to the end
                ; of the last line, this means we need to get the line length
                ; first
                DPUSH dword [eax + (terminal_console - GVCT_START)]
                FCALL QUERY_SIZE
                DPOPR ebx

                ; x = line_len - 1
                dec ebx
                mov eax, [0x7c20]
                mov [eax + (terminal_cursor - GVCT_START)], bx
            .after_dec:

            ; get contents of cell that we're about to overwrite
            DPUSH dword [eax + (terminal_cursor - GVCT_START)]
            DPUSH dword [eax + (terminal_console - GVCT_START)]
            FCALL QUERY_CELL
            mov eax, [0x7c20]
            mov word [eax + (terminal_cursorbuf - GVCT_START)], si ; save it
            DPOP

            ; overwrite with new cursor pos
            mov bh, byte [eax + (terminal_cursorattr - GVCT_START)]
            mov bl, 0x20
            movzx ebx, bx
            DPUSH ebx
            DPUSH dword [eax + (terminal_cursor - GVCT_START)]
            DPUSH dword [eax + (terminal_console - GVCT_START)]
            FCALL RENDER_GLYPH
            DPOP
            EPILOGUE
            ret
    END_IMPL

    ; move the cursor back to the start of the line
    IMPL_PRIM TERM_CR, 1, 0, 0
        PROLOGUE
        ; undisplay old cursor position
        mov eax, [0x7c20]
        movzx ebx, word [eax + (terminal_cursorbuf - GVCT_START)]
        DPUSH ebx
        DPUSH dword [eax + (terminal_cursor - GVCT_START)]
        DPUSH dword [eax + (terminal_console - GVCT_START)]
        FCALL RENDER_GLYPH
        DPOP

        ; move to start of line
        mov eax, [0x7c20]
        mov word [eax + (terminal_cursor - GVCT_START)], 0

        ; get contents of cell that we're about to overwrite
        DPUSH dword [eax + (terminal_cursor - GVCT_START)]
        DPUSH dword [eax + (terminal_console - GVCT_START)]
        FCALL QUERY_CELL
        mov eax, [0x7c20]
        mov word [eax + (terminal_cursorbuf - GVCT_START)], si ; save it
        DPOP

        ; overwrite with new cursor pos
        mov bh, byte [eax + (terminal_cursorattr - GVCT_START)]
        mov bl, 0x20
        movzx ebx, bx
        DPUSH ebx
        DPUSH dword [eax + (terminal_cursor - GVCT_START)]
        DPUSH dword [eax + (terminal_console - GVCT_START)]
        FCALL RENDER_GLYPH
        DPOP
        EPILOGUE
        ret
    END_IMPL

    ; move the cursor down one line
    IMPL_PRIM TERM_LN, 1, 0, 0
        PROLOGUE
        mov eax, [0x7c20]

        ; make sure that we can go forwards, if not, scroll first
        DPUSH dword [eax + (terminal_console - GVCT_START)]
        FCALL QUERY_SIZE
        mov eax, [0x7c20]
        DPOPR ebx
        shr ebx, 16
        dec ebx
        cmp word [eax + (terminal_cursor - GVCT_START) + 2], bx
        jb .good
            FCALL SCROLL
        .good:
            ; undisplay old cursor position
            mov eax, [0x7c20]
            movzx ebx, word [eax + (terminal_cursorbuf - GVCT_START)]
            DPUSH ebx
            DPUSH dword [eax + (terminal_cursor - GVCT_START)]
            DPUSH dword [eax + (terminal_console - GVCT_START)]
            FCALL RENDER_GLYPH
            DPOP

            ; inc y position
            mov eax, [0x7c20]
            inc word [eax + (terminal_cursor - GVCT_START) + 2]

            ; get contents of cell that we're about to overwrite
            DPUSH dword [eax + (terminal_cursor - GVCT_START)]
            DPUSH dword [eax + (terminal_console - GVCT_START)]
            FCALL QUERY_CELL
            mov eax, [0x7c20]
            mov word [eax + (terminal_cursorbuf - GVCT_START)], si ; save it
            DPOP

            ; overwrite with new cursor pos
            mov bh, byte [eax + (terminal_cursorattr - GVCT_START)]
            mov bl, 0x20
            movzx ebx, bx
            DPUSH ebx
            DPUSH dword [eax + (terminal_cursor - GVCT_START)]
            DPUSH dword [eax + (terminal_console - GVCT_START)]
            FCALL RENDER_GLYPH
            DPOP
            EPILOGUE
            ret
    END_IMPL

    ; print a character to the console
    IMPL_PRIM PUTC, 1, 1, 0, 0
        PROLOGUE
        cmp esi, 8 ; \b
        je .backspace
        cmp esi, 13 ; \r
        je .cr
        cmp esi, 10 ; \n
        je .ln

        ; print char
        .char:
            ; move character *under* the cursor so that moving the cursor later will reveal it
            mov eax, [0x7c20]
            DPOPR ebx
            mov bh, byte [eax + (terminal_attr - GVCT_START)]
            mov word [eax + (terminal_cursorbuf - GVCT_START)],bx

            ; check if there's space for us to be able to
            ; inc the x coordinate
            DPUSH dword [eax + (terminal_console - GVCT_START)]
            FCALL QUERY_SIZE
            DPOPR ebx
            mov eax, [0x7c20]
            dec ebx
            cmp word [eax + (terminal_cursor - GVCT_START)], bx
            jb .char_normal
                ; if no space, make space
                FCALL TERM_CR
                FCALL TERM_LN
                EPILOGUE
                ret

            .char_normal:
            ; undisplay old cursor position
            mov eax, [0x7c20]
            movzx ebx, word [eax + (terminal_cursorbuf - GVCT_START)]
            DPUSH ebx
            DPUSH dword [eax + (terminal_cursor - GVCT_START)]
            DPUSH dword [eax + (terminal_console - GVCT_START)]
            FCALL RENDER_GLYPH
            DPOP

            ; inc x position
            mov eax, [0x7c20]
            inc word [eax + (terminal_cursor - GVCT_START)]

            ; get contents of cell that we're about to overwrite
            DPUSH dword [eax + (terminal_cursor - GVCT_START)]
            DPUSH dword [eax + (terminal_console - GVCT_START)]
            FCALL QUERY_CELL
            mov eax, [0x7c20]
            mov word [eax + (terminal_cursorbuf - GVCT_START)], si ; save it
            DPOP

            ; overwrite with new cursor pos
            mov bh, byte [eax + (terminal_cursorattr - GVCT_START)]
            mov bl, 0x20
            movzx ebx, bx
            DPUSH ebx
            DPUSH dword [eax + (terminal_cursor - GVCT_START)]
            DPUSH dword [eax + (terminal_console - GVCT_START)]
            FCALL RENDER_GLYPH
            DPOP
            EPILOGUE
            ret

        ; escape sequences
        .ln:
            FCALL TERM_CR
            FCALL TERM_LN
            DPOP
            EPILOGUE
            ret

        .cr:
            FCALL TERM_CR
            DPOP
            EPILOGUE
            ret

        .backspace:
            FCALL TERM_BACKSPACE
            DPOP
            EPILOGUE
            ret
    END_IMPL

    ; print a string to the console, arguments are length and strptr
    IMPL_PRIM PUTS, 1, 2, 1, 0, 0
        PROLOGUE
        .loop:
            cmp esi, 0
            je .end

            ; push and print char
            mov eax, [ebp - 4]
            movzx eax, byte [eax]
            DPUSH eax
            FCALL PUTC

            ; move cursors
            inc dword [ebp - 4]
            dec esi
            jmp .loop
        .end:
        DPOP
        DPOP
        EPILOGUE
        ret
    END_IMPL

    ; print a 32-bit unsigned hex integer, does not print the leading '0x' or a trailing '\n'
    IMPL_PRIM PUTH, 1, 1, 0, 0
        PROLOGUE
        mov ecx, 8
        .loop:
            rol esi, 4
            mov eax, esi
            and eax, 0xf

            cmp eax, 10
            jb .decimal

            .hex:
                lea eax, [eax + 'a' - 10]
                jmp .tail

            .decimal:
                lea eax, [eax + '0']

            .tail:
            DPUSH ecx
            DPUSH eax
            FCALL PUTC
            DPOPR ecx

            dec ecx
            jnz .loop
        DPOP
        EPILOGUE
        ret
    END_IMPL

    ; 4-nibble version of PUTH
    IMPL_PRIM PUTH16, 1, 1, 0, 0
        PROLOGUE
        shl esi, 16
        mov ecx, 4
        .loop:
            rol esi, 4
            mov eax, esi
            and eax, 0xf

            cmp eax, 10
            jb .decimal

            .hex:
                lea eax, [eax + 'a' - 10]
                jmp .tail

            .decimal:
                lea eax, [eax + '0']

            .tail:
            DPUSH ecx
            DPUSH eax
            FCALL PUTC
            DPOPR ecx

            dec ecx
            jnz .loop
        DPOP
        EPILOGUE
        ret
    END_IMPL

    ; 2-nibble version of PUTH
    IMPL_PRIM PUTH8, 1, 1, 0, 0
        PROLOGUE
        shl esi, 24
        mov ecx, 2
        .loop:
            rol esi, 4
            mov eax, esi
            and eax, 0xf

            cmp eax, 10
            jb .decimal

            .hex:
                lea eax, [eax + 'a' - 10]
                jmp .tail

            .decimal:
                lea eax, [eax + '0']

            .tail:
            DPUSH ecx
            DPUSH eax
            FCALL PUTC
            DPOPR ecx

            dec ecx
            jnz .loop
        DPOP
        EPILOGUE
        ret
    END_IMPL

    ; print a 32-bit signed decimal integer
    IMPL_PRIM PUTI, 1, 1, 0, 0
        PROLOGUE
        test esi, esi
        jns .positive

        DPUSH '-'
        FCALL PUTC
        neg esi

        .positive:
            mov ebx, 1

        ; we could accumulate a string somewhere, but it'd be a bit
        ; annoying to find where to accumulate it, so instead we
        ; first find a suitable divisor, and then print the digits
        ; immediately
        .find_top:
            cmp ebx, 1000000000
            jae .print

            mov ecx, ebx
            imul ecx, ecx, 10

            cmp esi, ecx
            jb .print

            mov ebx, ecx

            jmp .find_top

        ; pull one digit into eax each iteration
        ; once our divisor hits zero, stop looping
        .print:
            ; eax = esi % ebx
            mov eax, esi
            xor edx, edx
            div ebx

            add eax, '0'

            ; print eax
            DPUSH ebx
            DPUSH eax
            FCALL PUTC
            DPOPR ebx

            mov esi, edx

            ; ebx /= 10
            mov eax, ebx
            xor edx, edx
            mov ebx, 10
            div ebx
            mov ebx, eax

            test ebx, ebx
            jnz .print

        DPOP
        EPILOGUE
        ret
    END_IMPL

    IMPL_PRIM DOT, 1, 1, 0, 0
        PROLOGUE
        FCALL PUTI
        FCALL TERM_CR
        FCALL TERM_LN
        EPILOGUE
        ret
    END_IMPL

    ; get a character from the terminal, returns either the character, or 0 for no character
    IMPL_PRIM GETC, 1, 0, 1, 0
        PROLOGUE
        mov eax, [0x7c20]

        ; temporarily swap write idx with the read limit to avoid reading lines that haven't
        ; been submitted, save the original write idx on the stack
        mov ebx, [eax + (terminal_cbuf - GVCT_START)]
        DPUSH dword [ebx + 8]
        mov ecx, [eax + (terminal_cbuf_rlimit - GVCT_START)]
        mov [ebx + 8], ecx

        DPUSH ebx
        DPUSH ebx
        FCALL RING_TRY_DEQUEUE
        DPOPR ecx ; err
        DPOPR edx ; val
        DPOPR ebx ; ring buf
        DPOPR eax ; original write idx
        mov [ebx + 8], eax ; writeback original write idx

        ; check if we got input
        test ecx, ecx
        jnz .no_input

        DPUSH edx
        EPILOGUE
        ret

        .no_input:
            DPUSH -1
            EPILOGUE
            ret
    END_IMPL

;@@wd
    WORD_DESC TERMINAL_DRIVER, 0
    WORD_DESC TERMINAL_INIT, 0
    WORD_DESC SCROLL, 0
    WORD_DESC TERM_RESET, 0
    WORD_DESC TERM_BACKSPACE, 0
    WORD_DESC TERM_CR, 0
    WORD_DESC TERM_LN, 0

    WORD_DESC PUTC, 0
    WORD_DESC PUTS, 0
    WORD_DESC PUTH, 0
    WORD_DESC PUTH16, 0
    WORD_DESC PUTH8, 0
    WORD_DESC PUTI, 0
    WORD_DESC DOT, 0

    WORD_DESC GETC, 0

;@@dict
    DICT_ENTRY TERMINAL_DRIVER, "TERMINAL_DRIVER"
    DICT_ENTRY TERMINAL_INIT, "TERMINAL_INIT"
    DICT_ENTRY SCROLL, "SCROLL"
    DICT_ENTRY TERM_RESET, "TERM_RESET"
    DICT_ENTRY TERM_BACKSPACE, "TERM_BACKSPACE"
    DICT_ENTRY TERM_CR, "TERM_CR"
    DICT_ENTRY TERM_LN, "TERM_LN"
    DICT_ENTRY PUTC, "PUTC"
    DICT_ENTRY PUTS, "PUTS"
    DICT_ENTRY PUTH, "PUTH"
    DICT_ENTRY PUTH16, "PUTH16"
    DICT_ENTRY PUTH8, "PUTH8"
    DICT_ENTRY PUTI, "PUTI"
    DICT_ENTRY DOT, "."
    DICT_ENTRY GETC, "GETC"

;@@gvct
    ; terminal variables
    ; can read this as dword to get the combined x_y value
    ; taken as argument by functions like render_glyph(),
    ; or you can manipulate individual fields
    terminal_cursor:
    dw 0
    dw 0

    terminal_attr db 0 ; attribute byte to use for characters
    terminal_cursorattr db 0 ; attribute byte to use for the cell the cursor is on
    terminal_cursorbuf dw 0 ; holds what the cell "under" the cursor should display

    terminal_cbuf dd 0 ; input buffer for characters
    terminal_console dd 0 ; console used by the terminal
    terminal_cbuf_rlimit dd 0 ; terminal_cbuf ring buffer's head as visible to applications
    terminal_cbuf_consumer db 0 ; bit index to set when terminal data becomes available

    ; character map for terminal, maps keycodes to ascii codes, structure partially auto-generated
    ; with GNU AWK, the format here is 4-byte entries representing the different ASCII characters generated
    ; by a keycode for normal, shift, altgr, and shift+altgr modifiers respectively. There are two notable
    ; exceptions, NUL and SOH, keycodes mapped to NUL are treated as *unmapped*, and display as '\0'
    ; (this is also put into the line buffer as the two characters to avoid confusion about the screen/what was actually read),
    ; keycodes mapped to SOH are treated as *nonprinting*, and thus are ignored entirely
    ; (example, pressing modifier keys shouldn't mess up the screen)

    ; finally, for the general philosophy of how this is filled out, I consider any character that isn't useful *in*
    ; the terminal as better left unmapped than mapped to SOH, this means that while left shift and altgr are mapped to SOH,
    ; pretty much anything else that doesn't generate a character is unmapped, I believe this to be better than silently dropping
    ; all non-printing characters, though if you find yourself fat-fingering keys often you can change the TERMINAL_DRIVER function

    align 4, db 0
    char_map:
        db `\0\0\0\0` ; no character, reserved
        db `\0\0\0\0` ; 0x01: F9
        db `\0\0\0\0` ; 0x02: F5
        db `\0\0\0\0` ; 0x03: F3
        db `\0\0\0\0` ; 0x04: F1
        db `\0\0\0\0` ; 0x05: F2
        db `\0\0\0\0` ; 0x06: F12
        db `\0\0\0\0` ; 0x07: F10
        db `\0\0\0\0` ; 0x08: F8
        db `\0\0\0\0` ; 0x09: F6
        db `\0\0\0\0` ; 0x0a: F4
        db `\0\0\0\0` ; 0x0b: tab
        db `\`~\0\0` ; 0x0c: ` (back tick)
        db `\0\0\0\0` ; 0x0d: left alt
        db `\1\1\1\1` ; 0x0e: left shift
        db `\0\0\0\0` ; 0x0f: left control
        db `qQ\0\0` ; 0x10: Q
        db `1!\0\0` ; 0x11: 1
        db `zZ\0\0` ; 0x12: Z
        db `sS\0\0` ; 0x13: S
        db `aA\0\0` ; 0x14: A
        db `wW\0\0` ; 0x15: W
        db `2@\0\0` ; 0x16: 2
        db `cC\0\0` ; 0x17: C
        db `xX\0\0` ; 0x18: X
        db `dD\0\0` ; 0x19: D
        db `eE\0\0` ; 0x1a: E
        db `4$\0\0` ; 0x1b: 4
        db `3#\0\0` ; 0x1c: 3
        db ` \0\0\0` ; 0x1d: space
        db `vV\0\0` ; 0x1e: V
        db `fF\0\0` ; 0x1f: F
        db `tT\0\0` ; 0x20: T
        db `rR\0\0` ; 0x21: R
        db `5%\0\0` ; 0x22: 5
        db `nN\0\0` ; 0x23: N
        db `bB\0\0` ; 0x24: B
        db `hH\0\0` ; 0x25: H
        db `gG\0\0` ; 0x26: G
        db `yY\0\0` ; 0x27: Y
        db `6^\0\0` ; 0x28: 6
        db `mM\0\0` ; 0x29: M
        db `jJ\0\0` ; 0x2a: J
        db `uU\0\0` ; 0x2b: U
        db `7&\0\0` ; 0x2c: 7
        db `8*\0\0` ; 0x2d: 8
        db `,<\0\0` ; 0x2e: ,
        db `kK\0\0` ; 0x2f: K
        db `iI\0\0` ; 0x30: I
        db `oO\0\0` ; 0x31: O
        db `0)\0\0` ; 0x32: 0 (zero)
        db `9(\0\0` ; 0x33: 9
        db `.>\0\0` ; 0x34: .
        db `/?\0\0` ; 0x35: /
        db `lL\0\0` ; 0x36: L
        db `;:\0\0` ; 0x37: ;
        db `pP\0\0` ; 0x38: P
        db `-_\0\0` ; 0x39: -
        db `'"\0\0` ; 0x3a: '
        db `[{\0\0` ; 0x3b: [
        db `=+\0\0` ; 0x3c: =
        db `\0\0\0\0` ; 0x3d: CapsLock
        db `\0\0\0\0` ; 0x3e: right shift
        db `\n\0\0\0` ; 0x3f: enter
        db `]}\0\0` ; 0x40: ]
        db `\\|\0\0` ; 0x41: backslash
        db `\b\0\0\0` ; 0x42: backspace
        db `\0\0\0\0` ; 0x43: (keypad) 1
        db `\0\0\0\0` ; 0x44: (keypad) 4
        db `\0\0\0\0` ; 0x45: (keypad) 7
        db `\0\0\0\0` ; 0x46: (keypad) 0
        db `\0\0\0\0` ; 0x47: (keypad) .
        db `\0\0\0\0` ; 0x48: (keypad) 2
        db `\0\0\0\0` ; 0x49: (keypad) 5
        db `\0\0\0\0` ; 0x4a: (keypad) 6
        db `\0\0\0\0` ; 0x4b: (keypad) 8
        db `\0\0\0\0` ; 0x4c: escape
        db `\0\0\0\0` ; 0x4d: NumberLock
        db `\0\0\0\0` ; 0x4e: F11
        db `\0\0\0\0` ; 0x4f: (keypad) +
        db `\0\0\0\0` ; 0x50: (keypad) 3
        db `\0\0\0\0` ; 0x51: (keypad) -
        db `\0\0\0\0` ; 0x52: (keypad) *
        db `\0\0\0\0` ; 0x53: (keypad) 9
        db `\0\0\0\0` ; 0x54: ScrollLock
        db `\0\0\0\0` ; 0x55: F7
        db `\0\0\0\0` ; 0x56: (multimedia) WWW search
        db `\1\1\1\1` ; 0x57: right alt
        db `\0\0\0\0` ; 0x58: right control
        db `\0\0\0\0` ; 0x59: (multimedia) previous track
        db `\0\0\0\0` ; 0x5a: (multimedia) WWW favourites
        db `\0\0\0\0` ; 0x5b: left GUI
        db `\0\0\0\0` ; 0x5c: (multimedia) WWW refresh
        db `\0\0\0\0` ; 0x5d: (multimedia) volume down
        db `\0\0\0\0` ; 0x5e: (multimedia) mute
        db `\0\0\0\0` ; 0x5f: right GUI
        db `\0\0\0\0` ; 0x60: (multimedia) WWW stop
        db `\0\0\0\0` ; 0x61: (multimedia) calculator
        db `\0\0\0\0` ; 0x62: apps
        db `\0\0\0\0` ; 0x63: (multimedia) WWW forward
        db `\0\0\0\0` ; 0x64: (multimedia) volume up
        db `\0\0\0\0` ; 0x65: (multimedia) play/pause
        db `\0\0\0\0` ; 0x66: (ACPI) power
        db `\0\0\0\0` ; 0x67: (multimedia) WWW back
        db `\0\0\0\0` ; 0x68: (multimedia) WWW home
        db `\0\0\0\0` ; 0x69: (multimedia) stop
        db `\0\0\0\0` ; 0x6a: (ACPI) sleep
        db `\0\0\0\0` ; 0x6b: (multimedia) my computer
        db `\0\0\0\0` ; 0x6c: (multimedia) email
        db `\0\0\0\0` ; 0x6d: (keypad) /
        db `\0\0\0\0` ; 0x6e: (multimedia) next track
        db `\0\0\0\0` ; 0x6f: (multimedia) media select
        db `\0\0\0\0` ; 0x70: (keypad) enter
        db `\0\0\0\0` ; 0x71: (ACPI) wake
        db `\0\0\0\0` ; 0x72: end
        db `\0\0\0\0` ; 0x73: cursor left
        db `\0\0\0\0` ; 0x74: home
        db `\0\0\0\0` ; 0x75: insert
        db `\0\0\0\0` ; 0x76: delete
        db `\0\0\0\0` ; 0x77: cursor down
        db `\0\0\0\0` ; 0x78: cursor right
        db `\0\0\0\0` ; 0x79: cursor up
        db `\0\0\0\0` ; 0x7a: page down
        db `\0\0\0\0` ; 0x7b: page up
        db `\0\0\0\0` ; 0x7c: print-screen (special)
        db `\0\0\0\0` ; 0x7d: pause (special)
        db `\0\0\0\0` ; 0x7e: break (special)
        db `\0\0\0\0` ; 0x7f: sysrq (special)
