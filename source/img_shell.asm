
;  img_shell.asm
;
;  Copyright (C) 2026 Samuel Peciar
;
;  This program is free software: you can redistribute it and/or modify
;  it under the terms of the GNU General Public License as published by
;  the Free Software Foundation, either version 3 of the License, or
;  any later version.



;@@impl

    ; process commands
    IMPL_PRIM INTERPRET, 1, 255, 255
        PROLOGUE
        mov eax, [0x7c20]
        cmp byte [eax + (shell_state - GVCT_START)], 0
        je .prompt
        cmp byte [eax + (shell_state - GVCT_START)], 1
        je .loop

        ; prompt the user for input while signalling that the last input
        ; was rejected partway through
        .err:
            and dword [eax + (pending_work - GVCT_START)], ~(1 << 3)
            mov byte [eax + (shell_state - GVCT_START)], 1

            lea ebx, [eax + (shell_err - GVCT_START) + 4]
            DPUSH ebx
            DPUSH dword [eax + (shell_err - GVCT_START)]
            FCALL PUTS

            mov eax, [0x7c20]
            DPUSH '$'
            DPUSH ']'
            mov ebx, [eax + (shell_dstck - GVCT_START)]
            sub ebx, [eax + (shell_dstck_base - GVCT_START)]
            sar ebx, 2
            DPUSH ebx
            DPUSH '['
            FCALL PUTC
            FCALL PUTI
            FCALL PUTC
            FCALL PUTC

            mov eax, [0x7c20]
            jmp .end

        ; prompt the user for input
        .prompt:
            and dword [eax + (pending_work - GVCT_START)], ~(1 << 3)
            mov byte [eax + (shell_state - GVCT_START)], 1

            lea ebx, [eax + (shell_ok - GVCT_START) + 4]
            DPUSH ebx
            DPUSH dword [eax + (shell_ok - GVCT_START)]
            FCALL PUTS

            mov eax, [0x7c20]
            DPUSH '$'
            DPUSH ']'
            mov ebx, [eax + (shell_dstck - GVCT_START)]
            sub ebx, [eax + (shell_dstck_base - GVCT_START)]
            sar ebx, 2
            DPUSH ebx
            DPUSH '['
            FCALL PUTC
            FCALL PUTI
            FCALL PUTC
            FCALL PUTC

            mov eax, [0x7c20]
            jmp .end

        ; get and process input
        .loop:
            FCALL WORD
            test esi, esi
            jz .end_loop
            cmp esi, -1
            jne .process_word

            DPOP
            DPOP

            mov eax, [0x7c20]
            lea ebx, [eax + (shell_toolong - GVCT_START) + 4]
            DPUSH ebx
            DPUSH dword [eax + (shell_toolong - GVCT_START)]
            FCALL PUTS

        ; fall-through, after a single word is too long, ignore the rest of the current input,
        ; also jumped to if the sheller gives an error
        .bad:
            FCALL WORD
            test esi, esi
            jz .bad_end
            DPOP
            DPOP
            jmp .bad

            .bad_end:
            DPOP
            DPOP
            mov eax, [0x7c20]
            mov byte [eax + (shell_state - GVCT_START)], 2
            jmp .end

        ; process a word of input, for now just prints it + a newline,
        ; in the future should call INTERPRET_WORD on it (but that's not implemented yet)
        .process_word:
            DPOPR ebx
            DPOPR ecx

            INTERPRET_STACK_PIVOT
            DPUSH ecx
            DPUSH ebx
            FCALL INTERPRET_WORD
            INTERPRET_STACK_PIVOT

            mov eax, [0x7c20]
            cmp byte [eax + (interpret_state - GVCT_START)], 0
            je .loop

            ; word not found
            lea ebx, [eax + (shell_nf - GVCT_START) + 4]
            DPUSH ebx
            DPUSH dword [eax + (shell_nf - GVCT_START)]
            FCALL PUTS

            jmp .bad

        ; suspend after draining terminal input
        .end_loop:
            DPOP
            DPOP

            mov eax, [0x7c20]
            mov byte [eax + (shell_state - GVCT_START)], 0
            jmp .end

        .end:
        EPILOGUE
        ret
    END_IMPL

    IMPL_PRIM INTERPRET_INIT, 1, 0, 0
        PROLOGUE
        mov eax, [0x7c20]
        mov byte [eax + (terminal_cbuf_consumer - GVCT_START)], 3 ; we are task 3
        or dword [eax + (pending_work - GVCT_START)], 1 << 3
        mov byte [eax + (shell_state - GVCT_START)], 0 ; start in the PROMPT state

        DPUSH 8192 + 64
        FCALL KRESERVE
        DPOPR ebx
        cmp ebx, -1
        je .fail

        mov eax, [0x7c20]
        mov [eax + (interpret_buflen - GVCT_START)], 0
        mov [eax + (interpret_buf - GVCT_START)], ebx
        add ebx, 64
        mov [eax + (shell_dstck - GVCT_START)], ebx
        mov [eax + (shell_dstck_base - GVCT_START)], ebx
        add ebx, 8192
        mov [eax + (shell_rstck - GVCT_START)], ebx
        mov [eax + (shell_rstck_base - GVCT_START)], ebx

        .end:
        DPUSH 0
        EPILOGUE
        ret

        .fail:
        DPUSH -1
        EPILOGUE
        ret
    END_IMPL

    ; list all words in the dictionary by printing their names separated by spaces to the
    ; terminal
    IMPL_PRIM WORDS, 1, 0, 0
        PROLOGUE

        mov eax, [0x7c20]
        mov eax, [eax + (latest - GVCT_START)]

        .loop:
            cmp eax, -1
            je .end
            add eax, [0x7c18]

            DPUSH eax

            DDUP
            add esi, 16
            DPUSH [eax + 12]
            FCALL PUTS

            DPUSH 32
            FCALL PUTC

            DPOPR eax

            mov eax, [eax]
            jmp .loop
        .end:

        DPUSH 8
        FCALL PUTC
        DPUSH 10
        FCALL PUTC

        EPILOGUE
        ret
    END_IMPL

    ; attempt to parse one word from the terminal, returning its length and a pointer,
    ; if it runs out of input, then the length is set to 0, if the word was too long
    ; then the length is set to -1 and the state of the input stream is undefined.
    ; In this case you should probably read until you receive length 0 again to put
    ; the buffer back into a known state.
    IMPL_PRIM WORD, 1, 0, 2, 1, 0
        PROLOGUE
        .loop:
            FCALL GETC
            mov eax, [0x7c20]
            DPOPR edx
            cmp edx, -1
            je .no_input
            cmp edx, 32
            je .delimiter
            cmp edx, 10
            je .delimiter

            mov ebx, [eax + (interpret_buflen - GVCT_START)]
            mov ecx, [eax + (interpret_buf - GVCT_START)]

            mov byte [ecx + ebx], dl
            inc dword [eax + (interpret_buflen - GVCT_START)]
            cmp ebx, 63 ; 63 + 1 == 64, our buffer length
            je .too_long

            jmp .loop

        .too_long:
            DPUSH dword [eax + (interpret_buf - GVCT_START)]
            DPUSH -1
            jmp .end

        .no_input:
            DPUSH dword [eax + (interpret_buf - GVCT_START)]
            DPUSH 0
            jmp .end

        .delimiter:
            cmp dword [eax + (interpret_buflen - GVCT_START)], 0
            je .loop

        .success:
            DPUSH dword [eax + (interpret_buf - GVCT_START)]
            DPUSH dword [eax + (interpret_buflen - GVCT_START)]
            ; reset parsing state for next invocation
            mov dword [eax + (interpret_buflen - GVCT_START)], 0

        .end:
            EPILOGUE
            ret
    END_IMPL

    ; attempt to resolve a string to an xt (index and generation), returns -1 and -1 if
    ; the word is not found
    IMPL_PRIM FIND, 1, 2, 1, 0, 2, 3, 2
        ; set up stack frame, locals are just the args
        PROLOGUE_LOCALS 2
        DPOPR dword [edx]
        DPOPR dword [edx + 4]

        ; loop over dictionary
        mov eax, [0x7c20]
        mov eax, [eax + (latest - GVCT_START)]

        .loop:
            cmp eax, -1
            je .fail
            add eax, [0x7c18]

            DPUSH eax

            lea ebx, [eax + 16]
            DPUSH ebx
            DPUSH dword [eax + 12]

            cmp esi, [edx]
            jne .end_inner

            xor ebx, ebx ; idx
            .inner:
                test esi, esi
                jz .success

                mov ecx, [edx + 4]
                mov eax, [ebp - 4]
                movzx ecx, byte [ecx + ebx]
                movzx eax, byte [eax + ebx]
                cmp eax, ecx
                jne .end_inner

                dec esi
                inc ebx
                jmp .inner
            .end_inner:

            DPOP
            DPOP

            DPOPR eax

            mov eax, [eax]
            jmp .loop

        ; word not found
        .fail:
        DPUSH -1
        DPUSH -1
        EPILOGUE
        ret

        ; word found
        .success:
        DPOP
        DPOP
        DPOPR eax

        DPUSH [eax + 8]
        DPUSH [eax + 4]
        EPILOGUE
        ret
    END_IMPL

    ; dynamically call an xt, an xt being a word descriptor index, and generation
    ; currently a generation mismatch triggers a kernel OOPS, rebooting after a few
    ; seconds, once we have a scheduler it should instead only kill the task where
    ; EXECUTE was called, and once we have exceptions it should throw an exception
    ; (which will kill the task if it is not caught)
    IMPL_PRIM EXECUTE, 1, 255, 255
        PROLOGUE
        DPOPR eax
        DPOPR ebx

        xor edx, edx
        mov ecx, 12
        mul ecx

        ; check that generation matches
        cmp ebx, [edi + eax + 4]
        jne .fail

        ; restore registers here so that the
        ; PROLOGUE of the tail-called function
        ; won't unbalance the stack
        EPILOGUE
        jmp [edi + eax]

        .fail:
            mov eax, [0x7c20]
            lea ebx, [eax + (executemsg - GVCT_START) + 4]
            DPUSH ebx
            DPUSH dword [eax + (executemsg - GVCT_START)]
            FCALL OOPS
    END_IMPL

    ; interpret a word, takes the count:pointer pair as an argument,
    ; stack effect is that of the word when interpreted
    IMPL_PRIM INTERPRET_WORD, 1, 255, 255
        PROLOGUE
        mov eax, [0x7c20]
        mov byte [eax + (interpret_state - GVCT_START)], 0

        ; 2DUP
        DPUSH [ebp - 4]
        DPUSH [ebp - 4]

        FCALL NUMBER
        DPOPR eax
        cmp eax, -1
        jne .number
        DPOP

        ; currently tiny, but will grow into a proper function
        ; as we add immediate words and numbers

        FCALL FIND
        cmp esi, -1
        je .not_found

        FCALL EXECUTE
        jmp .end

        .not_found:
            DPOP
            DPOP
            mov eax, [0x7c20]
            mov byte [eax + (interpret_state - GVCT_START)], 3 ; word not found
            jmp .end

        .number:
            DPOPR eax
            DPOP
            DPOP
            DPUSH eax
            jmp .end

        .end:
            EPILOGUE
            ret
    END_IMPL

    ; given a length and strptr, attempt to parse the string as a supported numeric
    ; literal, returns an error code (0 for success, -1 for failure), and its value (undefined on error)
    IMPL_PRIM NUMBER, 1, 2, 1, 0, 2, 3, 2
        PROLOGUE_NOEDX

        FCALL OVER
        FCALL OVER
        FCALL NUMBERH
        test esi, esi
        jz .hex
        DPOP
        DPOP

        FCALL NUMBERI
        jmp .end

        .hex:
            ; effectively 2SWAP 2POP
            mov eax, [ebp - 4]
            mov ebx, [ebp - 8]
            mov [ebp - 12], eax
            mov [ebp - 16], ebx
            sub ebp, 8

        .end:
        EPILOGUE_NOEDX
        ret
    END_IMPL

    ; NUMBER? for hexadecimal integers
    IMPL_PRIM NUMBERH, 1, 2, 1, 0, 2, 3, 2
        PROLOGUE

        cmp esi, 3
        jb .fail
        mov eax, [ebp - 4]
        cmp byte [eax], '0'
        jne .fail
        cmp byte [eax + 1], 'x'
        jne .fail

        ; setup registers
        mov eax, [ebp - 4]
        mov dword [ebp - 4], 0
        mov ebx, esi
        mov esi, 0

        ; adjust for the 2 characters we already consumed
        add eax, 2
        sub ebx, 2

        ; parse hex literal
        .loop:
            test ebx, ebx
            jz .end_loop

            movzx edx, byte [eax]

            .maybe_decimal:
                cmp dl, '0'
                jb .fail
                cmp dl, '9'
                jbe .decimal

            .maybe_uppercase:
                cmp dl, 'A'
                jb .fail
                cmp dl, 'F'
                jbe .uppercase

            .maybe_lowercase:
                cmp dl, 'a'
                jb .fail
                cmp dl, 'f'
                jbe .lowercase
                jmp .fail

            .decimal:
                sub dl, '0'
                jmp .add

            .uppercase:
                sub dl, ('A' - 10)
                jmp .add

            .lowercase:
                sub dl, ('a' - 10)
                jmp .add

            .add:
                mov ecx, ebx
                dec ecx
                shl ecx, 2
                shl edx, cl
                add dword [ebp - 4], edx

            .end_iter:
            inc eax
            dec ebx
            jmp .loop

        .fail:
        mov esi, -1
        .end_loop:
        EPILOGUE
        ret
    END_IMPL

    ; NUMBER? for signed integers
    IMPL_PRIM NUMBERI, 1, 2, 1, 0, 2, 3, 2
        PROLOGUE

        DPOPR ebx ; length
        DPOPR ecx ; buf

        ; need at least one character
        test ebx, ebx
        jz .fail

        ; if only one character, then it cannot be a negative number
        ; (-1 is the shortest representable one, '-' alone is not a numeric literal)
        cmp ebx, 1
        je .positive

        cmp byte [ecx], '-'
        jne .positive

        mov eax, 0x80000000
        mov edx, 1
        inc ecx
        dec ebx
        jmp .loop

        .positive:
            xor eax, eax
            xor edx, edx

        ; work on negative numbers here to automatically handle INT32_MIN
        .loop:
            test ebx, ebx
            jz .end_loop

            cmp byte [ecx], '0'
            jb .fail
            cmp byte [ecx], '9'
            ja .fail

            DPUSH edx
            imul eax, eax, 10
            movzx edx, byte [ecx]
            sub edx, '0'
            sub eax, edx
            DPOPR edx

            inc ecx
            dec ebx
            jmp .loop
        .end_loop:

        test edx, edx
        jnz .no_flip
        neg eax
        .no_flip:

        DPUSH eax
        DPUSH 0

        .end:
            EPILOGUE
            ret

        .fail:
            DPUSH -1
            DPUSH -1
            jmp .end
    END_IMPL

;@@wd
    WORD_DESC INTERPRET, 0
    WORD_DESC INTERPRET_INIT, 0

    WORD_DESC WORDS, 0
    WORD_DESC WORD, 0
    WORD_DESC FIND, 0
    WORD_DESC EXECUTE, 0
    WORD_DESC INTERPRET_WORD, 0
    WORD_DESC NUMBER, 0
    WORD_DESC NUMBERI, 0
    WORD_DESC NUMBERH, 0

;@@dict
    DICT_ENTRY INTERPRET, "INTERPRET"
    DICT_ENTRY INTERPRET_INIT, "INTERPRET_INIT"
    DICT_ENTRY WORDS, "WORDS"
    DICT_ENTRY WORD, "WORD"
    DICT_ENTRY FIND, "FIND"
    DICT_ENTRY EXECUTE, "EXECUTE"
    DICT_ENTRY INTERPRET_WORD, "INTERPRET_WORD"
    DICT_ENTRY NUMBER, "NUMBER?"
    DICT_ENTRY NUMBERI, "NUMBER?I"
    DICT_ENTRY NUMBERH, "NUMBER?H"

;@@gvct
    executemsg string `Word descriptor generation mismatch.`

    ; shell / forth interpreter
    shell_state db 0
    interpret_state db 0
    interpret_buflen dd 0 ; current amount of characters in word buffer
    interpret_buf dd 0 ; pointer to word buffer

    ; we use separate stacks for the shell to avoid
    ; kernel stack corruption in interactive code
    shell_rstck dd 0
    shell_rstck_base dd 0
    shell_dstck dd 0
    shell_dstck_base dd 0
    shell_tos dd 0

    shell_ok string `ok`
    shell_err string `err`
    shell_nf string `(Word not found):`
    shell_toolong string `(Token too long):`
