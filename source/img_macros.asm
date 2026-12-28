
;  img_macros.asm
;
;  Copyright (C) 2026 Samuel Peciar
;
;  This program is free software: you can redistribute it and/or modify
;  it under the terms of the GNU General Public License as published by
;  the Free Software Foundation, either version 3 of the License, or
;  any later version.



; NULL is usually defined as 0, but in our case that'd be a bad idea
; since it'd make a lot of section-relative pointers look invalid despite being valid
; for instance a dictionary entry's link pointer being 0 shouldn't mean "invalid",
; but rather simply "the first entry" (ie. offset of 0), on the other hand 0xffffffff
; is actually always an invalid address on a 32-bit machine.
%define NULL 0xffffffff

; align to logical block
%define ALIGN_LBLK align 512, db 0

; the start of the image header
%define IMG_START_LBA 64

; bootloader gives us our boot information here
%define RUNTIME_HEADER 0x7c00

; size of a word descriptor struct
%define WDDESC_SIZE 12

; generate image header from sections
%macro HEADER 1-*
    ALIGN_LBLK

    ; IHeaderDesc
    dq 0x20474d4920464946 ; "FIF IMG "
    dd 1 ; revision 1
    dd 0 ; crc32sum, this gets added by a postprocessing script
         ; since NASM's preprocessor can't really do that

    times 240 db 0 ; IHeaderDesc is 16 bytes

    ; IHeader

    dd %1 ; entry point word descriptor index
    dd %0 - 1 ; number of section descriptors

    %rotate 1 ; discard wd idx arg

    ; loop through sections and emit the descriptors
    %rep %0 -1
        SECTION_DESC %1
        %rotate 1
    %endrep
%endmacro

; generate the PData struct from a section
%macro SECTION_DESC 1
    %define section_start ((%1 %+ _START) - $$)
    %define section_end ((%1 %+ _END) - $$)
    dd IMG_START_LBA + (section_start / 512)
    dd (section_end - section_start) / 512
%endmacro

; start an image section
%macro START_SECTION 1
    ALIGN_LBLK
    %define section_name %1 ; not context-local since DICT_ENTRY needs to reference it
    section_name %+ _START:
%endmacro

; end an image section
%macro END_SECTION 0
    ALIGN_LBLK
    section_name %+ _END:
%endmacro

; emit a WordImpl struct for a primitive word,
; args are the name of the word's code label, and initial refcount
%macro IMPL_PRIM 3+
    %push impl_ctx
    %define %$refcount %2
    %define %$stack_effect %3

    dd (%$impl_end - $$) - (%$impl_start - $$)

    %$impl_start:
    %1 %+ _IMPL: ; make this word's impl available to other macros
%endmacro

%macro END_IMPL 0
    %$impl_end:
    dd 0 ; no IR for primitive words
    dd %$refcount
    db %$stack_effect
    %pop
%endmacro

; emit a WordDesc struct for a chosen impl
%macro WORD_DESC 2
    %1 %+ _WD:
    dd (%1 %+ _IMPL) - IMPL_TABLE_START ; target
    dd 0 ; new words start with generation 0
    dd %2 ; flags
%endmacro

; latest dict entry in assembler, NOT A RUNTIME VARIABLE!
%push dict_ctx
%define %$LATEST NULL

; emit a dictionary entry,
; args are word label and external name
%macro DICT_ENTRY 2
    %define %%wd_offset ((%1 %+ _WD - $$) - (WD_TABLE_START - $$))
    %ifdef DEBUG
        %warning Index of %1 %+ _WD is: %eval(%%wd_offset / WDDESC_SIZE)
    %endif
    %strlen len %2

    %%entry:

    %ifdef DEBUG
        %warning LATEST is %eval(%$LATEST)
    %endif

    dd %$LATEST
    dd %%wd_offset / WDDESC_SIZE ; wd_idx field
    dd 0
    dd len
    db %2

    %define %$LATEST (%%entry - DICT_START)
    %ifdef DEBUG
        %warning Setting LATEST to %eval(%$LATEST)
    %endif
%endmacro

; call a word descriptor
%macro FCALL 1
    %define %%wd_offset ((%1 %+ _WD - $$) - (WD_TABLE_START - $$))
    call dword [edi + %%wd_offset]
%endmacro

; get the word descriptor index of a label
%define WDIDX(x) (((x %+ _WD - $$) - (WD_TABLE_START - $$)) / 12)

%macro string 1+
    dd %strlen(%1)
    db %1
%endmacro

%define TRUE -1
%define FALSE 0

; function prologues and epilogues, these first ones are the general-purpose ones
; for a function that does not use locals but does modify edx
; after that we have variants for local storage

; general-purpose function prologue and epilogue for if you modify edx but do not use any locals
%macro PROLOGUE 0
    push edx
    push esp
    add dword [esp], 4
%endmacro

%macro EPILOGUE 0
    pop esp
    mov edx, [esp - 4]
%endmacro

; prologue and epilogue for if you do not touch edx
%macro PROLOGUE_NOEDX 0
    push esp
%endmacro

%macro EPILOGUE_NOEDX 0
    pop esp
%endmacro

; prologue for if you use have locals, sets edx to the start of the local frame,
; for accessing locals use [edx + 4*local_idx], for instance to get the first local local,
; use [edx], or for the second one, [edx + 4]

; this should be paired with the regular EPILOGUE macro, not the EPILOGUE_NOEDX variant
%macro PROLOGUE_LOCALS 1
    push edx
    sub esp, 4*%1
    mov edx, esp
    push esp
    add dword [esp], 4 + 4*%1

    ;sub esp, 4*%1
    ;push edx
    ;lea edx, [esp + 4]
    ;push esp
    ;add dword [esp], 4 + 4*%1
%endmacro

; push a value to the data stack
%macro DPUSH 1
    mov dword [ebp], esi
    mov esi, %1
    add ebp, 4
%endmacro

; pop a value from the data stack
%macro DPOP 0
    sub ebp, 4
    mov esi, dword [ebp]
%endmacro

; swap TOS and NOS
%macro DSWAP 0
    xchg esi, [ebp - 4]
%endmacro

; duplicate the TOS
%macro DDUP 0
    mov dword [ebp], esi
    add ebp, 4
%endmacro

; pop a value from the data stack into a specific register
%macro DPOPR 1
    mov %1, esi
    sub ebp, 4
    mov esi, dword [ebp]
%endmacro

; wait for approximately 1 microsecond by writing 0 to port 0x80
%macro IO_WAIT 0
    DPUSH eax
    xor al, al
    out 0x80, al
    DPOPR eax
%endmacro

; pic io ports
%define mPICc 0x20
%define mPICd 0x21

%define sPICc 0xa0
%define sPICd 0xa1

; where we'll map the PICs
%define mPIC_offset 0x20
%define sPIC_offset 0x28

; shamelessly copied from osdev.org, i have no idea what an ICW is
%define ICW1_ICW4 0x01 ; Indicates that ICW4 will be present
%define ICW1_SINGLE	0x02 ; Single (cascade) mode
%define ICW1_INTERVAL4 0x04 ; Call address interval 4 (8)
%define ICW1_LEVEL 0x08 ; Level triggered (edge) mode
%define ICW1_INIT 0x10 ; Initialization - required!

%define ICW4_8086 0x01 ; 8086/88 (MCS-80/85) mode
%define ICW4_AUTO 0x02 ; Auto (normal) EOI
%define ICW4_BUF_SLAVE 0x08 ; Buffered mode/slave
%define ICW4_BUF_MASTER 0x0C ; Buffered mode/master
%define ICW4_SFNM 0x10 ; Special fully nested (not)

%define CASCADE_IRQ 2

; note, remember to always send EOI to master PIC when handling slave PIC interrupt,
; even if it's a spurious IRQ
%define PIC_EOI 0x20

; ps/2 controller stuff

; ports
%define PS2_DATA 0x60
%define PS2_STATUS 0x64
%define PS2_COMMAND 0x64

; responses
%define PS2_SELFTEST_PASSED 0x55
%define PS2_KBD_SELFTEST_PASSED 0xaa
%define PS2_KBD_ECHO 0xee
%define PS2_KBD_ACK 0xfa
%define PS2_KBD_RESEND 0xfe
%define PS2_KBD_SET 0xf0

; commands
%define PS2_TEST 0xaa
%define PS2_KBD_RESET 0xff
%define PS2_KBD_SCANOFF 0xf5
%define PS2_KBD_SCANON 0xf4

%define PS2_READ_CFG 0x20
%define PS2_WRITE_CFG 0x60

%define PS2_TEST_A 0xab
%define PS2_ENABLE_A 0xae
%define PS2_DISABLE_A 0xad

%define PS2_TEST_B 0xa9
%define PS2_ENABLE_B 0xa8
%define PS2_DISABLE_B 0xa7

; maximum amount of allowed 0xfe (RESEND) responses
; before we assume a command is unsupported/failed
%define PS2_KBD_MAX_RETRIES 10

; maximum amount of times we perform a port read while waiting for a response
; before concluding the ps/2 controller is bricked
%define PS2_TIMEOUT 1000

%macro PS2_WAIT_IBF 0 ; wait until a command is processed
    %%wait:
        in al, PS2_STATUS
        test al, 1 << 1
        jnz %%wait
%endmacro

%macro PS2_WAIT_OBF 0 ; wait until a response byte is available
    %%wait:
        in al, PS2_STATUS
        test al, 1 << 0
        jz %%wait
%endmacro

; send a byte to ps/2 keyboard and wait for ACK, resending if it is not received
%macro PS2_KBD_COMMAND 1
    mov edx, PS2_KBD_MAX_RETRIES
    %%reset:
    cmp edx, 0
    je .fail
    PS2_WAIT_IBF
    mov al, %1
    out PS2_DATA, al
    %%response:
    PS2_WAIT_OBF
    in al, PS2_DATA
    cmp al, PS2_KBD_ACK
    je %%done
    cmp al, PS2_KBD_RESEND
    je %%resend
        jmp %%response
    %%resend:
        dec edx
        jmp %%reset
    %%done:
%endmacro

; flush the output buffer
%macro PS2_FLUSH_BUF 0
    %%flush:
        in al, PS2_STATUS
        test al, 1 << 0
        jz %%flushed

        in al, PS2_DATA ; read and discard
        jmp %%flush
    %%flushed:
%endmacro

; macros for making sparse constant arrays, used for mapping scancodes to keycodes
; start mapping indices in a sparse array to values
%macro START_MAPPING 1
    %push map_ctx
    %$map:
    %assign %$map_len %1
%endmacro

; stop mapping indices to values
%macro STOP_MAPPING 0
    times ((%$map + %$map_len) - $) db 0
    %pop
%endmacro

; map a specific index in the current map to a value
%macro MAP_IDX 2
    times (%1 - ($ - %$map)) db 0
    db %2
%endmacro

%macro ISR_STACK_PIVOT 0
    xchg eax, [0x7c20]
    xchg esp, [eax + (isr_return_stack - GVCT_START)]
    xchg ebp, [eax + (isr_data_stack - GVCT_START)]
    xchg eax, [0x7c20]
%endmacro

%macro INTERPRET_STACK_PIVOT 0
    mov eax, [0x7c20]
    xchg esp, [eax + (shell_rstck - GVCT_START)]
    xchg ebp, [eax + (shell_dstck - GVCT_START)]
    xchg esi, [eax + (shell_tos - GVCT_START)]
%endmacro

; keyboard driver states
%define KBD_DRVR_NEUTRAL 0x00 ; default state, can move to EXT, BRK, or PAUSE1 from here depending on input
%define KBD_DRVR_EXT 0x01 ; after receiving 0xe0 in NEUTRAL state, can move to EXT_BRK or back to NEUTRAL, emitting a key event
%define KBD_DRVR_BRK 0x02 ; after receiving 0xf0 in NEUTRAL state, moves back to NEUTRAL and emits a key event
%define KBD_DRVR_EXT_BRK 0x03 ; after receiving 0xf0 in EXT state, moves back to NEUTRAL and emits a key event
                              ; note, if the received scancode is 0x12 or 0x59 we don't emit
                              ; a key event

; after receiving 0xe1, each of these states is another byte to skip,
%define KBD_DRVR_PAUSE1 0x04
%define KBD_DRVR_PAUSE2 0x05
%define KBD_DRVR_PAUSE3 0x06
%define KBD_DRVR_PAUSE4 0x07
%define KBD_DRVR_PAUSE5 0x08
%define KBD_DRVR_PAUSE6 0x09
%define KBD_DRVR_PAUSE7 0x0a ; skip one last byte and emit the pause keycode

%define KBD_DRVR_ERR 0x0b ; error state, we get here if either:
                          ; a) a keycode is about to be emitted for key 0 (unmapped key)
                          ; b) an unexpected byte is received during one of the PAUSE states
                          ; in this state all received bytes are discarded, key event consumers
                          ; should check the driver state whenever the ring buffer is empty to decide
                          ; whether to crash or to wait for more input, alternatively you can clear
                          ; the scancode buffer and set this variable back to NEUTRAL to try to restart
                          ; the driver

; word flags
%define IMMEDIATE 1
%define HIDDEN 2
%define STATIC 4
%define PURE 8
