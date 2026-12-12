
;  img_ringbuf.asm
;
;  Copyright (C) 2026 Samuel Peciar
;
;  This program is free software: you can redistribute it and/or modify
;  it under the terms of the GNU General Public License as published by
;  the Free Software Foundation, either version 3 of the License, or
;  any later version.



;@@impl
    ; ring buffer helper functions,
    ; note that these do not manipulate IF,
    ; if you're using these on a ring buffer that can
    ; be modified by ISRs then it's your job to make sure
    ; interrupts are disabled before calling them

    ; our standardized ring buffer is basically:

    ; typedef ring_buffer_t struct {
    ;    uint32 capacity; //  must be a power of two, size of ring buffer in bytes
    ;    uint16 el_size; // 1, 2, or 4
    ;    uint16 error; // 0 = good, 1 = overflow, 2 = underflow, others are reserved but unused
    ;    uint32 head;
    ;    uint32 tail;
    ;    char[capacity]
    ; }

    ; initialize a ring buffer, takes the pointer to the ring buffer struct (must have at least 16 + capacity bytes of space)
    ; the requested size in bytes, and the requested element size (1, 2, or 4) in bytes
    IMPL_PRIM RING_INIT, 1, 3, 2, 1, 0, 0
        PROLOGUE
        DPOPR eax
        DPOPR ebx
        DPOPR ecx

        mov [eax], ebx ; capacity
        mov word [eax + 4], cx ; el_size
        mov word [eax + 6], 0 ; err
        mov [eax + 8], 0 ; head
        mov [eax + 12], 0 ; tail
        EPILOGUE
        ret
    END_IMPL

    ; reinitialize a ring buffer with its existing operand size and capacity, takes the ring buffer
    IMPL_PRIM RING_REINIT, 1, 1, 0, 0
        PROLOGUE
        DPOPR eax

        mov word [eax + 6], 0
        mov [eax + 8], 0 ; head
        mov [eax + 12], 0 ; tail
        EPILOGUE
        ret
    END_IMPL

    ; check if a ring buffer is empty (returns zero for not empty and nonzero for empty), takes the pointer to the ring buffer struct
    IMPL_PRIM RING_ISEMPTY, 1, 1, 0, 1, 1
        PROLOGUE
        DPOPR eax
        mov ebx, [eax + 8]
        cmp ebx, [eax + 12]
        sete al
        movzx eax, al
        DPUSH eax
        EPILOGUE
        ret
    END_IMPL

    ; check if a ring buffer is full (returns zero for not full and nonzero for full), takes the pointer to the ring buffer struct
    IMPL_PRIM RING_ISFULL, 1, 1, 0, 1, 1
        PROLOGUE
        DPOPR eax
        mov ebx, [eax]
        mov ecx, [eax + 8]
        sub ecx, [eax + 12]
        cmp ecx, ebx
        sete al
        movzx eax, al
        DPUSH eax
        EPILOGUE
        ret
    END_IMPL

    ; enqueue an item into a ring buffer (use only if you know the buffer has space and didn't error!)
    ; takes the ring buffer and item
    IMPL_PRIM RING_ENQUEUE, 1, 2, 1, 0, 0
        PROLOGUE
        DPOPR eax
        DPOPR ebx

        ; load and mask idx
        mov ecx, [eax + 8]
        mov edx, [eax]
        dec edx
        and ecx, edx

        ; select operand size
        mov dx, word [eax + 4]
        cmp dx, 1
        je .byte
        cmp dx, 2
        je .word

        ; enqueue
        .dword:
            mov dword [eax + 16 + ecx*4], ebx
            inc dword [eax + 8]
            EPILOGUE
            ret

        .word:
            mov word [eax + 16 + ecx*2], bx
            inc dword [eax + 8]
            EPILOGUE
            ret

        .byte:
            mov byte [eax + 16 + ecx], bl
            inc dword [eax + 8]
            EPILOGUE
            ret
    END_IMPL

    ; dequeue an item from a ring buffer (use only if you know the buffer is nonempty and didn't error!)
    ; takes the ring buffer
    IMPL_PRIM RING_DEQUEUE, 1, 1, 0, 1, 1
        PROLOGUE
        DPOPR eax

        ; load and mask idx
        mov ecx, [eax + 12]
        mov edx, [eax]
        dec edx
        and ecx, edx

        ; select operand size
        mov dx, word [eax + 4]
        cmp dx, 1
        je .byte
        cmp dx, 2
        je .word

        ; enqueue
        .dword:
            mov edx, dword [eax + 16 + ecx*4]
            DPUSH edx
            inc dword [eax + 12]
            EPILOGUE
            ret

        .word:
            movzx edx, word [eax + 16 + ecx*2]
            DPUSH edx
            inc dword [eax + 12]
            EPILOGUE
            ret

        .byte:
            movzx edx, byte [eax + 16 + ecx]
            DPUSH edx
            inc dword [eax + 12]
            EPILOGUE
            ret
    END_IMPL

    ; safe versions of RING_ENQUEUE and RING_DEQUEUE,
    ; note that while these functions may *report* errors,
    ; they do not *set* the error field in a buffer struct,
    ; this is on purpose so that failing to enqueue something doesn't
    ; make other tasks think the buffer overflowed or smth

    ; attempt to enqueue an item into a ring buffer, takes the ring buffer and item,
    ; and returns an error code (0 = good, 1 = overflow, other values are buffer-specific errors)
    IMPL_PRIM RING_TRY_ENQUEUE, 1, 2, 1, 0, 1, 2
        PROLOGUE
        ; check for prior errors
        movzx eax, word [esi + 6]
        test eax, eax
        jnz .err

        ; check if it's full
        DDUP
        FCALL RING_ISFULL
        DPOPR eax
        test eax, eax
        jnz .full
        ; if not full and no prior errors, enqueue
        FCALL RING_ENQUEUE
        DPUSH 0
        EPILOGUE
        ret

        .full:
            DPOP
            DPOP
            DPUSH 1
            EPILOGUE
            ret
        .err:
            FCALL PANIC

            DPOP
            DPOP
            DPUSH eax
            EPILOGUE
            ret
    END_IMPL

    ; attempt to dequeue an item from a ring buffer, takes the ring buffer,
    ; returns an error code (0 = good, 2 = underflow, other values are buffer-specific errors)
    ; and the item, the "item" is -1 if there was an error
    IMPL_PRIM RING_TRY_DEQUEUE, 1, 1, 0, 2, 2, 1
        PROLOGUE
        ; check for prior errors
        movzx eax, word [esi + 6]
        test eax, eax
        jnz .err

        ; check if it's full
        DDUP
        FCALL RING_ISEMPTY
        DPOPR eax
        test eax, eax
        jnz .empty
        ; if not empty and no prior errors, dequeue
        FCALL RING_DEQUEUE
        DPUSH 0
        EPILOGUE
        ret

        .empty:
            DPOP
            DPUSH -1
            DPUSH 2
            EPILOGUE
            ret
        .err:
            DPOP
            DPUSH -1
            DPUSH eax
            EPILOGUE
            ret
    END_IMPL

;@@wd
    WORD_DESC RING_INIT, 0
    WORD_DESC RING_REINIT, 0
    WORD_DESC RING_ISEMPTY, 0
    WORD_DESC RING_ISFULL, 0
    WORD_DESC RING_ENQUEUE, 0
    WORD_DESC RING_DEQUEUE, 0
    WORD_DESC RING_TRY_ENQUEUE, 0
    WORD_DESC RING_TRY_DEQUEUE, 0

;@@dict
    DICT_ENTRY RING_INIT, "RING_INIT"
    DICT_ENTRY RING_REINIT, "RING_REINIT"
    DICT_ENTRY RING_ISEMPTY, "RING_ISEMPTY"
    DICT_ENTRY RING_ISFULL, "RING_ISFULL"
    DICT_ENTRY RING_ENQUEUE, "RING_ENQUEUE"
    DICT_ENTRY RING_DEQUEUE, "RING_DEQUEUE"
    DICT_ENTRY RING_TRY_ENQUEUE, "RING_TRY_ENQUEUE"
    DICT_ENTRY RING_TRY_DEQUEUE, "RING_TRY_DEQUEUE"
