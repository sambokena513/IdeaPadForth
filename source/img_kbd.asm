
;  img_kbd.asm
;
;  Copyright (C) 2026 Samuel Peciar
;
;  This program is free software: you can redistribute it and/or modify
;  it under the terms of the GNU General Public License as published by
;  the Free Software Foundation, either version 3 of the License, or
;  any later version.



;@@impl

    ; initialize the ps/2 controller and make sure the keyboard is using scan code set 2,
    ; note that this assumes the second ps/2 device does not exist, and ignores it,

    ; TODO: should slightly rework this so it executes with IF = 1 and IRQ 0 unmasked, and
    ; actually has timeouts (based on that 18.2Hz timer) so it won't hang forever,
    ; also should push a success or error code instead of calling PANIC

    ; TODO: should also split this into a separate keyboard and PS/2 driver
    IMPL_PRIM KEYBOARD_INIT, 1, 0, 0
        PROLOGUE
        ; disable scanning on keyboard first just in case, because
        ; in testing sometimes disabling the port itself is not enough,
        ; and we still get scan codes interfering with the controller self-test
        ; we don't check for an ACK/RESEND since we don't even know if the keyboard
        ; is enabled right now, the output buffer flushing should catch anything that arrives later
        PS2_WAIT_IBF
        mov al, PS2_KBD_SCANOFF
        out PS2_DATA, al

        ; disable devices so they don't interfere with initialization
        PS2_WAIT_IBF
        mov al, PS2_DISABLE_B
        out PS2_COMMAND, al

        PS2_WAIT_IBF
        mov al, PS2_DISABLE_A
        out PS2_COMMAND, al

        PS2_FLUSH_BUF

        ; configure ps/2 controller without translation

        ; get config byte
        PS2_WAIT_IBF
        mov al, PS2_READ_CFG
        out PS2_COMMAND, al
        PS2_WAIT_OBF
        in al, PS2_DATA

        ; disable translation for port 1,
        ; and disable the clock (keeping it enabled causes a race condition in the self-test)
        and al, ~(1 << 6)
        or al, 1 << 4
        mov bl, al

        ; set config byte
        PS2_WAIT_IBF
        mov al, PS2_WRITE_CFG
        out PS2_COMMAND, al
        PS2_WAIT_IBF
        mov al, bl
        out PS2_DATA, al

        ; perform controller self-test
        PS2_WAIT_IBF
        mov al, PS2_TEST
        out PS2_COMMAND, al
        PS2_WAIT_OBF
        in al, PS2_DATA
        cmp al, PS2_SELFTEST_PASSED
        jne .fail

        ; restore config since the self-test may reset it
        ; this time enable the clock so that devices work
        and bl, ~(1 << 4)

        PS2_WAIT_IBF
        mov al, PS2_WRITE_CFG
        out PS2_COMMAND, al
        PS2_WAIT_IBF
        mov al, bl ; we didn't touch bl so it still holds the saved config byte
        out PS2_DATA, al

        PS2_WAIT_IBF
        mov al, PS2_TEST_A
        out PS2_COMMAND, al
        PS2_WAIT_OBF
        in al, PS2_DATA
        test al, al
        jnz .fail

        ; enable IRQs now that we're finishing up initialization
        ; (you may think, but you never disabled them, surely they'd still be enabled?
        ; but the issue there is we don't know if they were ever enabled in the first place)

        ; get config byte
        PS2_WAIT_IBF
        mov al, PS2_READ_CFG
        out PS2_COMMAND, al
        PS2_WAIT_OBF
        in al, PS2_DATA

        or al, 1 << 0 ; enable IRQs for device A
        mov bl, al

        ; set config byte
        PS2_WAIT_IBF
        mov al, PS2_WRITE_CFG
        out PS2_COMMAND, al
        PS2_WAIT_IBF
        mov al, bl
        out PS2_DATA, al

        ; enable keyboard
        PS2_WAIT_IBF
        mov al, PS2_ENABLE_A
        out PS2_COMMAND, al

        ; reset the keyboard
        PS2_KBD_COMMAND PS2_KBD_RESET
        PS2_WAIT_OBF
        in al, PS2_DATA
        cmp al, PS2_KBD_SELFTEST_PASSED
        jne .fail

        ; why do we not explicitly set scancode set 2?
        ; because doing so would actually *decrease*
        ; hardware compatibility for more modern 32-bit
        ; computers as most of the time the keyboards
        ; don't even implement this command
        ; since almost every keyboard starts with scancode set 2
        ; there's no issue with just assuming it already has the correct one

        ; since we disabled scanning all the way at the start,
        ; we need to reenable it here
        PS2_KBD_COMMAND PS2_KBD_SCANON

        PS2_WAIT_IBF ; don't return before the final command has been processed

        ; initialize the actual keyboard driver

        ; ring buffer init
        DPUSH 1
        DPUSH 256
        DPUSH 256 + 16
        FCALL KRESERVE
        cmp esi, -1
        jne .success_ring_alloc
            DPOP
            DPOP
            DPOP
            jmp .fail
        .success_ring_alloc:
        mov eax, [0x7c20]
        mov [eax + (kbd_driver_scan_buf - GVCT_START)], esi
        FCALL RING_INIT

        ; keyboard state init
        DPUSH (128 / 32) * 4
        FCALL KRESERVE
        DPOPR ebx
        cmp ebx, -1
        je .fail

        mov eax, [0x7c20]
        mov [eax + (kbd_driver_kbd_state - GVCT_START)], ebx

        mov dword [ebx], 0
        mov dword [ebx + 4], 0
        mov dword [ebx + 8], 0
        mov dword [ebx + 12], 0

        DPUSH 0
        EPILOGUE
        ret

        .fail:
            DPUSH -1
            EPILOGUE
            ret
    END_IMPL

    ; irq 1 handler
    IMPL_PRIM KEYBOARD_INT, 1, 0, 0
        ISR_STACK_PIVOT
        pushad

        ; read scan code into ebx
        in al, 0x60
        movzx ebx, al

        ; set pending work bit for keyboard driver
        mov eax, [0x7c20]
        or dword [eax + (pending_work - GVCT_START)], 1 << 1

        ; try to enqueue the scancode
        mov ecx, [eax + (kbd_driver_scan_buf - GVCT_START)]
        DPUSH ecx
        DPUSH ebx
        DPUSH ecx
        FCALL RING_TRY_ENQUEUE
        DPOPR eax
        cmp eax, 1
        jne .end

        ; mark overflow
        .overflow:
            mov word [esi + 6], 1

        ; send EOI and return
        .end:
            DPOP
            mov al, PIC_EOI
            out mPICc, al

            popad
            ISR_STACK_PIVOT
            iret
    END_IMPL

    ; process scan code into key events and put them into the main keyboard consumer's ring buffer,
    ; a key event in this system is an 8-bit integer consisting of a 7-bit keycode from 1 to 127 (0 is reserved),
    ; and a top flag bit that is clear for key *presses* and set for key *releases*.
    IMPL_PRIM KEYBOARD_DRIVER, 1, 0, 0
        PROLOGUE
        .dequeue:
            mov eax, [0x7c20]

            ; try dequeueing a scancode into edx,
            ; if it fails then we re-initialize the buffer in the hopes the problem fixes itself
            ; (i mean what am i supposed to do, stop the driver? i need the driver.)
            cli
                DPUSH [eax + (kbd_driver_scan_buf - GVCT_START)]
                DDUP

                FCALL RING_TRY_DEQUEUE

                DPOPR ebx
                mov eax, [0x7c20]
                test ebx, ebx
                jz .buf_good
                cmp ebx, 2
                je .buf_empty

                .buf_error:
                    DPOP
                    FCALL RING_REINIT
                    jmp .end_dequeue

                .buf_empty:
                    DPOP
                    DPOP
                    jmp .end_dequeue

                .buf_good:
                    DPOPR edx
                    DPOP
            sti

            ; dispatch to one of the cases based on the state
            movzx ebx, byte [eax + (kbd_driver_state - GVCT_START)]

            ; if invalid state, treat it as the error state
            cmp ebx, 0x0b
            ja .case_err

            ; do a lil' switch statement here
            call .get_eip
            .get_eip:
            pop ecx

            add ecx, [ecx + (.jmp_table - .get_eip) + ebx*4] ; finally, add the offset of the case we branch to
            jmp ecx

            align 4
            .jmp_table:
                dd .case_neutral - .get_eip
                dd .case_ext - .get_eip
                dd .case_brk - .get_eip
                dd .case_extbrk - .get_eip
                dd .case_pause1 - .get_eip
                dd .case_pause2 - .get_eip
                dd .case_pause3 - .get_eip
                dd .case_pause4 - .get_eip
                dd .case_pause5 - .get_eip
                dd .case_pause6 - .get_eip
                dd .case_pause7 - .get_eip
                dd .case_err  - .get_eip

            .case_neutral:
                cmp edx, 0x00
                je .dequeue
                cmp edx, 0xe1
                je .case_neutral_pause
                cmp edx, 0xe0
                je .case_neutral_ext
                cmp edx, 0xf0
                je .case_neutral_brk

                .case_neutral_emit:
                    movzx edx, byte [eax + (keycode_map - GVCT_START) + edx]
                    test edx, edx
                    jz .case_err

                    ; alter keyboard state
                    mov ebx, [eax + (kbd_driver_kbd_state - GVCT_START)]
                    bts dword [ebx], edx

                    call near .emit_keycode
                    jmp .dequeue

                .case_neutral_ext:
                    mov byte [eax + (kbd_driver_state - GVCT_START)], KBD_DRVR_EXT
                    jmp .dequeue

                .case_neutral_brk:
                    mov byte [eax + (kbd_driver_state - GVCT_START)], KBD_DRVR_BRK
                    jmp .dequeue

                .case_neutral_pause:
                    mov byte [eax + (kbd_driver_state - GVCT_START)], KBD_DRVR_PAUSE1
                    jmp .dequeue
            .case_ext:
                cmp edx, 0xf0
                je .case_ext_brk
                cmp edx, 0x12 ; fake left-shift
                je .case_ext_discard
                cmp edx, 0x59 ; fake right-shift
                je .case_ext_discard

                .case_ext_emit:
                    ; edx = keycode, if we get 0 (meaning the key is unmapped) then we error
                    movzx edx, byte [eax + (keycode_map - GVCT_START) + edx + 256]
                    test edx, edx
                    jz .case_err

                    ; alter keyboard state
                    mov ebx, [eax + (kbd_driver_kbd_state - GVCT_START)]
                    bts dword [ebx], edx

                    call near .emit_keycode
                    mov byte [eax + (kbd_driver_state - GVCT_START)], KBD_DRVR_NEUTRAL
                    jmp .dequeue

                ; discard key
                .case_ext_discard:
                    mov byte [eax + (kbd_driver_state - GVCT_START)], KBD_DRVR_NEUTRAL
                    jmp .dequeue

                .case_ext_brk:
                    mov byte [eax + (kbd_driver_state - GVCT_START)], KBD_DRVR_EXT_BRK
                    jmp .dequeue
            .case_brk:
                ; edx = keycode, if we get 0 (meaning the key is unmapped) then we error
                movzx edx, byte [eax + (keycode_map - GVCT_START) + edx]
                test edx, edx
                jz .case_err

                ; alter keyboard state
                mov ebx, [eax + (kbd_driver_kbd_state - GVCT_START)]
                btr dword [ebx], edx

                or edx, 1 << 7 ; mark as key release
                call near .emit_keycode
                mov byte [eax + (kbd_driver_state - GVCT_START)], KBD_DRVR_NEUTRAL
                jmp .dequeue
            .case_extbrk:
                cmp edx, 0x12 ; fake left shift
                je .case_extbrk_discard
                cmp edx, 0x59 ; fake right shift
                je .case_extbrk_discard

                .case_extbrk_emit:
                    ; edx = keycode, if we get 0 (meaning the key is unmapped) then we error
                    movzx edx, byte [eax + (keycode_map - GVCT_START) + edx + 256]
                    test edx, edx
                    jz .case_err

                    ; alter keyboard state
                    mov ebx, [eax + (kbd_driver_kbd_state - GVCT_START)]
                    btr dword [ebx], edx

                    or edx, 1 << 7 ; mark as key release
                    call near .emit_keycode
                    mov byte [eax + (kbd_driver_state - GVCT_START)], KBD_DRVR_NEUTRAL
                    jmp .dequeue

                .case_extbrk_discard:
                    mov byte [eax + (kbd_driver_state - GVCT_START)], KBD_DRVR_NEUTRAL
                    jmp .dequeue
            .case_pause1:
                cmp edx, 0x14
                jne .case_err

                .case_pause1_good:
                    mov byte [eax + (kbd_driver_state - GVCT_START)], KBD_DRVR_PAUSE2
                    jmp .dequeue
            .case_pause2:
                cmp edx, 0x77
                jne .case_err

                .case_pause2_good:
                    mov byte [eax + (kbd_driver_state - GVCT_START)], KBD_DRVR_PAUSE3
                    jmp .dequeue
            .case_pause3:
                cmp edx, 0xe1
                jne .case_err

                .case_pause3_good:
                    mov byte [eax + (kbd_driver_state - GVCT_START)], KBD_DRVR_PAUSE4
                    jmp .dequeue
            .case_pause4:
                cmp edx, 0xf0
                jne .case_err

                .case_pause4_good:
                    mov byte [eax + (kbd_driver_state - GVCT_START)], KBD_DRVR_PAUSE5
                    jmp .dequeue
            .case_pause5:
                cmp edx, 0x14
                jne .case_err

                .case_pause5_good:
                    mov byte [eax + (kbd_driver_state - GVCT_START)], KBD_DRVR_PAUSE6
                    jmp .dequeue
            .case_pause6:
                cmp edx, 0xf0
                jne .case_err

                .case_pause6_good:
                    mov byte [eax + (kbd_driver_state - GVCT_START)], KBD_DRVR_PAUSE7
                    jmp .dequeue
            .case_pause7:
                cmp edx, 0x77
                jne .case_err

                .case_pause7_good:
                    ; emit pause press and release event
                    mov edx, 0x7d
                    call near .emit_keycode
                    mov edx, 0x7d | (1 << 7)
                    call near .emit_keycode

                    mov byte [eax + (kbd_driver_state - GVCT_START)], KBD_DRVR_NEUTRAL
                    jmp .dequeue
            .case_err:
                ; we set the state here since this branch doubles as both the error state,
                ; and as the way of *entering* the error state
                mov byte [eax + (kbd_driver_state - GVCT_START)], KBD_DRVR_ERR

                inc word [0xb8000]

                ; the keyboard consumer should be aware that the driver has crashed,
                ; so we make it runnable
                movzx ebx, byte [eax + (kbd_driver_consumer_task - GVCT_START)]
                bts dword [eax + (pending_work - GVCT_START)], ebx
                jmp .dequeue

        .end_dequeue:
        and dword [eax + (pending_work - GVCT_START)], ~(1 << 1) ; clear pending work bit for IRQ 1
        sti
        EPILOGUE
        ret

        ; small helper for emitting a keycode, assumes edx = keycode and eax = GVCT_START
        .emit_keycode:
            PROLOGUE
            ; set pending work for keycode consumer
            movzx ebx, byte [eax + (kbd_driver_consumer_task - GVCT_START)]
            bts dword [eax + (pending_work - GVCT_START)], ebx

            ; try to enqueue the scancode
            DPUSH edx
            DPUSH dword [eax + (kbd_driver_key_buf - GVCT_START)]
            FCALL RING_TRY_ENQUEUE
            DPOPR ecx
            ; restore eax since we made a function call
            mov eax, [0x7c20]

            test ecx, ecx
            jz .emit_keycode_end
            cmp ecx, 1
            jne .emit_keycode_err

            .emit_keycode_overflow:
                mov edx, [eax + (kbd_driver_key_buf - GVCT_START)]
                mov word [edx + 6], 1

            .emit_keycode_err:
                mov byte [eax + (kbd_driver_state - GVCT_START)], KBD_DRVR_ERR

            .emit_keycode_end:
                EPILOGUE
                ret
    END_IMPL

;@@wd
    WORD_DESC KEYBOARD_INIT, 0
    WORD_DESC KEYBOARD_INT, 0
    WORD_DESC KEYBOARD_DRIVER, 0

;@@dict
    DICT_ENTRY KEYBOARD_INIT, "KEYBOARD_INIT"
    DICT_ENTRY KEYBOARD_INT, "KEYBOARD_INT"
    DICT_ENTRY KEYBOARD_DRIVER, "KEYBOARD_DRIVER"

;@@gvct
    kbd_driver_scan_buf dd 0 ; addr of ring buf to get scancodes from
    kbd_driver_key_buf dd 0 ; addr of ring buf to send keycodes to
    kbd_driver_kbd_state dd 0 ; addr of bitmap containing keyboard state
    kbd_driver_consumer_task db 0 ; bit index in pending_work of the task to make runnable
    kbd_driver_state db 0

    ; maps scancode set 2 values to our internal 7-bit keycodes, mostly auto-generated with GNU AWK (by taking an existing key table,
    ; extracting the scancodes out of it, sorting them, and mapping them to consecutive keycode indices starting at 1 and ending at 127)
    keycode_map:
    START_MAPPING 256
        MAP_IDX 0x01, 0x01 ; F9
        MAP_IDX 0x02, 0x55 ; alias for F7 since some dipshit at intel decided to make their scancodes 7-bit only meaning I can't get 0x83
        MAP_IDX 0x03, 0x02 ; F5
        MAP_IDX 0x04, 0x03 ; F3
        MAP_IDX 0x05, 0x04 ; F1
        MAP_IDX 0x06, 0x05 ; F2
        MAP_IDX 0x07, 0x06 ; F12
        MAP_IDX 0x09, 0x07 ; F10
        MAP_IDX 0x0A, 0x08 ; F8
        MAP_IDX 0x0B, 0x09 ; F6
        MAP_IDX 0x0C, 0x0a ; F4
        MAP_IDX 0x0D, 0x0b ; tab
        MAP_IDX 0x0E, 0x0c ; ` (back tick)
        MAP_IDX 0x11, 0x0d ; left alt
        MAP_IDX 0x12, 0x0e ; left shift
        MAP_IDX 0x14, 0x0f ; left control
        MAP_IDX 0x15, 0x10 ; Q
        MAP_IDX 0x16, 0x11 ; 1
        MAP_IDX 0x1A, 0x12 ; Z
        MAP_IDX 0x1B, 0x13 ; S
        MAP_IDX 0x1C, 0x14 ; A
        MAP_IDX 0x1D, 0x15 ; W
        MAP_IDX 0x1E, 0x16 ; 2
        MAP_IDX 0x21, 0x17 ; C
        MAP_IDX 0x22, 0x18 ; X
        MAP_IDX 0x23, 0x19 ; D
        MAP_IDX 0x24, 0x1a ; E
        MAP_IDX 0x25, 0x1b ; 4
        MAP_IDX 0x26, 0x1c ; 3
        MAP_IDX 0x29, 0x1d ; space
        MAP_IDX 0x2A, 0x1e ; V
        MAP_IDX 0x2B, 0x1f ; F
        MAP_IDX 0x2C, 0x20 ; T
        MAP_IDX 0x2D, 0x21 ; R
        MAP_IDX 0x2E, 0x22 ; 5
        MAP_IDX 0x31, 0x23 ; N
        MAP_IDX 0x32, 0x24 ; B
        MAP_IDX 0x33, 0x25 ; H
        MAP_IDX 0x34, 0x26 ; G
        MAP_IDX 0x35, 0x27 ; Y
        MAP_IDX 0x36, 0x28 ; 6
        MAP_IDX 0x3A, 0x29 ; M
        MAP_IDX 0x3B, 0x2a ; J
        MAP_IDX 0x3C, 0x2b ; U
        MAP_IDX 0x3D, 0x2c ; 7
        MAP_IDX 0x3E, 0x2d ; 8
        MAP_IDX 0x41, 0x2e ; ,
        MAP_IDX 0x42, 0x2f ; K
        MAP_IDX 0x43, 0x30 ; I
        MAP_IDX 0x44, 0x31 ; O
        MAP_IDX 0x45, 0x32 ; 0 (zero)
        MAP_IDX 0x46, 0x33 ; 9
        MAP_IDX 0x49, 0x34 ; .
        MAP_IDX 0x4A, 0x35 ; /
        MAP_IDX 0x4B, 0x36 ; L
        MAP_IDX 0x4C, 0x37 ; ;
        MAP_IDX 0x4D, 0x38 ; P
        MAP_IDX 0x4E, 0x39 ; -
        MAP_IDX 0x52, 0x3a ; '
        MAP_IDX 0x54, 0x3b ; [
        MAP_IDX 0x55, 0x3c ; =
        MAP_IDX 0x58, 0x3d ; CapsLock
        MAP_IDX 0x59, 0x3e ; right shift
        MAP_IDX 0x5A, 0x3f ; enter
        MAP_IDX 0x5B, 0x40 ; ]
        MAP_IDX 0x5D, 0x41 ; backslash
        MAP_IDX 0x61, 0x41 ; ISO 102nd key gets mapped to backslash too (they do the basically the same thing anyway)
        MAP_IDX 0x66, 0x42 ; backspace
        MAP_IDX 0x69, 0x43 ; (keypad) 1
        MAP_IDX 0x6B, 0x44 ; (keypad) 4
        MAP_IDX 0x6C, 0x45 ; (keypad) 7
        MAP_IDX 0x70, 0x46 ; (keypad) 0
        MAP_IDX 0x71, 0x47 ; (keypad) .
        MAP_IDX 0x72, 0x48 ; (keypad) 2
        MAP_IDX 0x73, 0x49 ; (keypad) 5
        MAP_IDX 0x74, 0x4a ; (keypad) 6
        MAP_IDX 0x75, 0x4b ; (keypad) 8
        MAP_IDX 0x76, 0x4c ; escape
        MAP_IDX 0x77, 0x4d ; NumberLock
        MAP_IDX 0x78, 0x4e ; F11
        MAP_IDX 0x79, 0x4f ; (keypad) +
        MAP_IDX 0x7A, 0x50 ; (keypad) 3
        MAP_IDX 0x7B, 0x51 ; (keypad) -
        MAP_IDX 0x7C, 0x52 ; (keypad) *
        MAP_IDX 0x7D, 0x53 ; (keypad) 9
        MAP_IDX 0x7E, 0x54 ; ScrollLock
        MAP_IDX 0x7f, 0x7f ; alias for sysrq
        MAP_IDX 0x83, 0x55 ; F7
        MAP_IDX 0x84, 0x7f ; sysrq (special)
    STOP_MAPPING
    START_MAPPING 256
        MAP_IDX 0x10, 0x56 ; (multimedia) WWW search
        MAP_IDX 0x11, 0x57 ; right alt
        MAP_IDX 0x14, 0x58 ; right control
        MAP_IDX 0x15, 0x59 ; (multimedia) previous track
        MAP_IDX 0x18, 0x5a ; (multimedia) WWW favourites
        MAP_IDX 0x1F, 0x5b ; left GUI
        MAP_IDX 0x20, 0x5c ; (multimedia) WWW refresh
        MAP_IDX 0x21, 0x5d ; (multimedia) volume down
        MAP_IDX 0x23, 0x5e ; (multimedia) mute
        MAP_IDX 0x27, 0x5f ; right GUI
        MAP_IDX 0x28, 0x60 ; (multimedia) WWW stop
        MAP_IDX 0x2B, 0x61 ; (multimedia) calculator
        MAP_IDX 0x2F, 0x62 ; apps
        MAP_IDX 0x30, 0x63 ; (multimedia) WWW forward
        MAP_IDX 0x32, 0x64 ; (multimedia) volume up
        MAP_IDX 0x34, 0x65 ; (multimedia) play/pause
        MAP_IDX 0x37, 0x66 ; (ACPI) power
        MAP_IDX 0x38, 0x67 ; (multimedia) WWW back
        MAP_IDX 0x3A, 0x68 ; (multimedia) WWW home
        MAP_IDX 0x3B, 0x69 ; (multimedia) stop
        MAP_IDX 0x3F, 0x6a ; (ACPI) sleep
        MAP_IDX 0x40, 0x6b ; (multimedia) my computer
        MAP_IDX 0x48, 0x6c ; (multimedia) email
        MAP_IDX 0x4A, 0x6d ; (keypad) /
        MAP_IDX 0x4D, 0x6e ; (multimedia) next track
        MAP_IDX 0x50, 0x6f ; (multimedia) media select
        MAP_IDX 0x5A, 0x70 ; (keypad) enter
        MAP_IDX 0x5E, 0x71 ; (ACPI) wake
        MAP_IDX 0x69, 0x72 ; end
        MAP_IDX 0x6B, 0x73 ; cursor left
        MAP_IDX 0x6C, 0x74 ; home
        MAP_IDX 0x70, 0x75 ; insert
        MAP_IDX 0x71, 0x76 ; delete
        MAP_IDX 0x72, 0x77 ; cursor down
        MAP_IDX 0x74, 0x78 ; cursor right
        MAP_IDX 0x75, 0x79 ; cursor up
        MAP_IDX 0x7A, 0x7a ; page down
        MAP_IDX 0x7C, 0x7c ; print-screen (special)
        MAP_IDX 0x7D, 0x7b ; page up
        MAP_IDX 0x7E, 0x7e ; break (special)
        ; special key values:
            ; - print screen = 0x7c
            ; - pause = 0x7d
            ; - break = 0x7e
            ; - sysrq = 0x7f

        ; note, pause isn't in this array because it isn't produced through a normal array lookup,
        ; but rather has special edge-case logic directly in the driver
    STOP_MAPPING
