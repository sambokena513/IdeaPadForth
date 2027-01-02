
;  img_mem.asm
;
;  Copyright (C) 2026 Samuel Peciar
;
;  This program is free software: you can redistribute it and/or modify
;  it under the terms of the GNU General Public License as published by
;  the Free Software Foundation, either version 3 of the License, or
;  any later version.



;@@impl

    ; allocate from kernel arena, note that allocations made with this can never be freed
    ; we return -1 for allocation failure, otherwise a pointer to the allocated memory
    IMPL_PRIM KRESERVE, 1, 1, 0, 1, 1
        PROLOGUE
        DPOPR ebx ; amount to alloc

        mov eax, [0x7c20]
        mov ecx, [eax + (karena_here - GVCT_START)] ; arena allocation index

        ; if length + index overflows; fail,
        ; else if length + index > limit, also fail
        add ebx, ecx
        jc .fail
        cmp ebx, dword [eax + (karena_limit - GVCT_START)]
        ja .fail

        ; save updated idx, and return the previous idx + base,
        ; if the address overflows, abort and fail
        .success:
        add ecx, [eax + (karena_start - GVCT_START)]
        jc .fail
        mov [eax + (karena_here - GVCT_START)], ebx

        DPUSH ecx
        EPILOGUE
        ret

        .fail:
        DPUSH -1
        EPILOGUE
        ret
    END_IMPL

    ; initialize kernel arena, takes requested minimum size
    ; finds the first e820 entry of type 1 in the memory map of at least that size,
    ; and captures a pointer to it, returns 0 on success and -1 on failure

    ; note that since the bootloader normalizes and sorts the memory map, this "first"
    ; entry is likely to be the low memory starting at 0x26600, and since the EBDA as
    ; well as on some computers the ISA memory hole is somewhere above that, it should
    ; be impossible for this function to claim *all* of the memory on the computer
    ; unless there really is no extended memory
    IMPL_PRIM KARENA_INIT, 1, 1, 0, 1, 1
        PROLOGUE
        DPOPR ecx ; length
        mov eax, [0x7c20]

        mov ebx, [0x7c00] ; start of smap
        .loop:
            cmp ebx, [0x7c04] ; end of smap
            je .end

            ; must be usable ram
            cmp dword [ebx + 16], 1
            jne .skip

            ; must be in 4GB address space
            cmp [ebx + 4], 0
            jne .skip
            cmp [ebx + 12], 0
            jne .skip
            mov edx, [ebx]
            add edx, [ebx + 8]
            jc .skip

            ; must be of at least the requested length
            cmp dword [ebx + 8], ecx
            jb .skip

            .success:
                ; set up entry pointer, and mark kernel arena as being the first
                ; <size> bytes of that
                mov [eax + (karena_limit - GVCT_START)], ecx
                mov ecx, [ebx]
                mov [eax + (karena_start - GVCT_START)], ecx
                mov [eax + (karena_entry - GVCT_START)], ebx
                mov dword [eax + (karena_here - GVCT_START)], 0

                DPUSH 0
                EPILOGUE
                ret

            .skip:
            add ebx, 20
            jmp .loop

        .end:
            ; in case of failure, make sure that all calls to KRESERVE
            ; will fail
            mov dword [eax + (karena_limit - GVCT_START)], 0
            DPUSH -1
            EPILOGUE
            ret
    END_IMPL

    ; reset kernel arena, takes no arguments and has no return value,
    ; after the call to this function all memory previously allocated
    ; with KRESERVE is rendered *invalid*, and the arena allocation pointer
    ; is reset to 0, making KRESERVE calls once more capable of succeeding
    IMPL_PRIM KARENA_REINIT, 1, 0, 0
        PROLOGUE
        ; tiny impl, but it's worth it to make this a function
        ; just because it makes the intent clearer
        mov eax, [0x7c20]
        mov [eax + (karena_here - GVCT_START)], 0
        EPILOGUE
        ret
    END_IMPL

    ; ( -- )
    ; initialize the buddy allocator, takes no arguments and has no return value
    IMPL_PRIM BUDDY_INIT, 1, 0, 0
        PROLOGUE_NOEDX
        FCALL __BUDDY_INIT_REGIONS ; initialize region array
        FCALL __BUDDY_INIT_PAGES ; initialize free lists and page descriptors
        EPILOGUE_NOEDX
        ret
    END_IMPL

    ; initialize buddy region array from e820 memory map
    IMPL_PRIM __BUDDY_INIT_REGIONS, 1, 0, 0
        PROLOGUE_LOCALS 4

        ; initialize region count to 0
        mov eax, [0x7c20]
        mov dword [eax + (buddy_region_count - GVCT_START)], 0
        mov [edx + 4], eax

        ; loop over e820 map
        mov eax, [0x7c00] ; start of smap
        .loop:
            cmp eax, [0x7c04] ; end of smap
            je .end

            ; must be usable ram
            cmp dword [eax + 16], 1
            jne .skip

            ; must be in 4GB address space
            cmp [eax + 4], 0
            jne .skip
            cmp [eax + 12], 0
            jne .skip
            mov ebx, [eax]
            add ebx, [eax + 8]
            jc .skip

            ; put entry into locals
            mov ebx, [eax]
            mov [edx + 8], ebx
            mov ebx, [eax + 8]
            mov [edx + 12], ebx

            mov ebx, [0x7c20]
            cmp eax, [ebx + (karena_entry - GVCT_START)]
            jne .round

            ; raise start by karena_limit, and drop length by karena_limit,
            ; no over/underflow checks here since KARENA_INIT already ensures
            ; the claimed entry is actually long enough
            mov ebx, [ebx + (karena_limit - GVCT_START)]
            add [edx + 8], ebx
            sub [edx + 12], ebx

            ; round start up to 4KB boundary, and round end down to 4KB boundary
            .round:
            mov ebx, [edx + 8]
            add ebx, 4095
            jc .skip
            and ebx, -4096
            mov ecx, ebx
            sub ecx, [edx + 8] ; length change from aligning
            sub [edx + 12], ecx
            jc .skip
            mov [edx + 8], ebx
            and dword [edx + 12], -4096

            ; skip if rounding dropped it to 0
            cmp dword [edx + 12], 0
            je .skip

            ; make buddy region
            .success:
            mov [edx], eax
            mov eax, [edx + 4]
            mov ebx, [eax + (buddy_region_count - GVCT_START)]
            test ebx, ebx
            jnz .not_first
            ; set region_arr
            mov ecx, [eax + (karena_here - GVCT_START)]
            add ecx, [eax + (karena_start - GVCT_START)]
            mov [eax + (buddy_region_arr - GVCT_START)], ecx
            .not_first:
            ; start_pfn = start_addr/4096
            ; page_count = length/4096
            ; descriptors = NULL

            ; if we don't get the memory, abort
            DPUSH 12
            FCALL KRESERVE
            DPOPR eax
            cmp eax, -1
            je .end
            mov ebx, [edx + 4]
            inc dword [ebx + (buddy_region_count - GVCT_START)]
            mov ebx, [edx + 8]
            shr ebx, 12
            mov [eax], ebx
            mov ecx, [edx + 12]
            shr ecx, 12
            mov [eax + 4], ecx
            mov dword [eax + 8], NULL

            mov eax, [edx]

            .skip:
            add eax, 20
            jmp .loop

        .end:
        EPILOGUE
        ret
    END_IMPL

    ; initialize free lists and page descriptors
    IMPL_PRIM __BUDDY_INIT_PAGES, 1, 0, 0
        PROLOGUE_LOCALS 4
        mov dword [edx], 0

        ; clear all freelists first
        mov eax, [0x7c20]
        lea eax, [eax + (buddy_freelists - GVCT_START)]
        mov ecx, 20
        .freelist_clear:
            mov dword [eax], NULL
            add eax, 4
            loop .freelist_clear

        ; outer loop, here we get memory for the page descriptors and go over the regions
        mov eax, [0x7c20]
        mov ebx, [eax + (buddy_region_count - GVCT_START)]
        mov ecx, [eax + (buddy_region_arr - GVCT_START)]
        .loop_region:
            test ebx, ebx
            jz .end_region

            DPUSH ebx
            DPUSH ecx

            mov eax, [ecx + 4]
            cmp eax, 513 ; just a simple heuristic, a region that takes more than
                         ; one metadata page to describe should pay for itself,
                         ; smaller ones get the kernel arena where possible
                         ; this is mainly to avoid the case of a single region that takes *exactly*
                         ; 8192 bytes to describe taking the kernel arena memory away from smaller regions
                         ; that need it more, just because it happened to come first
            ja .no

            ; avoid using more than 8KB for page descriptors in the kernel arena
            shl eax, 3
            mov ebx, eax
            add eax, [edx]
            cmp eax, 8192
            ja .no

            ; attempt to allocate from kernel arena
            .yes:
                DPUSH eax
                DPUSH ecx
                DPUSH ebx
                FCALL KRESERVE
                DPOPR ebx
                DPOPR ecx
                DPOPR eax
                cmp ebx, -1
                je .no

                ; mark memory reservation
                mov [edx], eax
                mov [ecx + 8], ebx
                jmp .after_alloc

            ; allocate by carving out the start of the managed region
            .no:
                ; a single-page region would require the minimum of 1 metadata page,
                ; and thus be completely useless (100% wasted memory), thus we skip them
                cmp dword [ecx + 4], 1
                je .skip_region

                DPUSH edx

                ; amount of metadata pages = (page_count + 512) / 513
                xor edx, edx
                mov eax, [ecx + 4]

                add eax, 512
                mov ebx, 513
                div ebx

                ; set metadata pointer to start of region
                mov ebx, [ecx]
                shl ebx, 12
                mov [ecx + 8], ebx

                ; adjust length and start by metadata page count
                add [ecx], eax
                sub [ecx + 4], eax

                DPOPR edx

            .after_alloc:

            ; set up inner loop variables,
            ; inner loop is where we initialize each individual buddy
            ; and insert them into the free lists
            mov eax, [ecx + 8]
            mov ebx, [ecx + 4]
            mov [edx + 4], eax ; metadata cursor
            mov [edx + 8], ebx ; remaining pages

            ; put region idx into [edx + 12]
            DPUSH edx
            xor edx, edx
            mov ebx, [0x7c20]
            mov ebx, [ebx + (buddy_region_arr - GVCT_START)]
            mov eax, ecx
            sub eax, ebx
            mov ebx, 12
            div ebx
            DPOPR edx
            mov [edx + 12], eax

            ; first do a quick pass over all the page descriptors (not just buddy heads)
            ; to make sure their flags are clear, link PFNs are clear, and region index is correct
            mov eax, [ecx + 8]
            mov ebx, [ecx + 4]
            shl ebx, 3
            add ebx, eax
            DPUSH dword [edx + 12]
            .desc_init:
                cmp eax, ebx
                je .desc_initialized
                mov dword [eax], 0
                mov dword [eax + 4], esi
                add eax, 8
                jmp .desc_init
            .desc_initialized:
            DPOP

            .inner_loop:
                cmp dword [edx + 8], 0
                je .end_inner

                ; get order of our new buddy into ecx,
                ; and page count into eax
                bsr ecx, dword [edx + 8]
                mov eax, 1
                shl eax, ecx

                ; initialize buddy head
                DPUSH eax

                ; set LONELY to 1, ALLOC to 0, HEAD to 1, TAIL to 1 (these two will be reset by INSERTFREE if necessary),
                ; OEXL to 0, and OEX to 0 (we'll set these next)
                mov ebx, [edx + 4]
                mov dword [ebx], 1 | 1 << 2 | 1 << 3

                cmp ecx, 15
                jbe .normal_order
                .extended_order:
                or byte [ebx], 1 << 5 | 1 << 4 ; OEXL = 1, OEX = 1
                .normal_order:
                and cl, 0xf

                ; now set order and order_lonely fields, leave prev and next as 0 since INSERTFREE will set those
                mov byte [ebx + 1], cl
                mov byte [ebx + 5], cl

                ; insert into freelist
                DPUSH dword [edx + 4]
                FCALL BUDDY_INSERTFREE

                DPOPR eax

                ; move cursors, remaining_pages gets the page count of the current buddy deducted,
                ; and metadata cursor gets 8x the page count added
                sub dword [edx + 8], eax
                shl eax, 3
                add dword [edx + 4], eax

                jmp .inner_loop
            .end_inner:

            .skip_region:
            DPOPR ecx
            DPOPR ebx

            dec ebx
            add ecx, 12
            jmp .loop_region
        .end_region:

        EPILOGUE
        ret
    END_IMPL

    ; ( pfn -- region | -1 )
    ; convert a pfn to region index
    ; if no region contains the pfn, then we return -1
    IMPL_PRIM BUDDY_PFNTOR, 1, 1, 0, 1, 1
        PROLOGUE_LOCALS 2

        ; set up loop variables, array pointer = eax,
        ; low = ebx, high = [edx], mid = ecx, esi = pfn
        mov eax, [0x7c20]
        mov ebx, 0
        mov ecx, [eax + (buddy_region_count - GVCT_START)]
        dec ecx
        mov [edx], ecx
        mov eax, [eax + (buddy_region_arr - GVCT_START)]

        ; perform binary search
        .loop:
            cmp ebx, [edx]
            ja .end

            ; mid = low + (high - low) // 2
            mov ecx, [edx]
            sub ecx, ebx
            shr ecx, 1
            add ecx, ebx

            ; multiply index by region struct size
            lea ecx, [ecx + ecx * 2]
            shl ecx, 2

            cmp dword [eax + ecx], esi
            ja .too_low

            mov [edx + 4], ebx
            mov ebx, [eax + ecx]
            add ebx, [eax + ecx + 4]
            cmp ebx, esi
            mov ebx, [edx + 4]
            jbe .too_high

            .success:
                xor edx, edx
                mov eax, ecx
                mov ecx, 12
                div ecx
                mov esi, eax
                EPILOGUE
                ret

            ; high = mid + -1, and low = mid + 1 respectively,
            ; in both cases we need to turn ecx back into the index first though
            .too_low:
                DPUSH eax
                DPUSH 12
                DPUSH ecx
                FCALL DDIVU
                DPOPR ecx
                DPOPR eax

                mov [edx], ecx
                sub dword [edx], 1
                jmp .loop

            .too_high:
                DPUSH eax
                DPUSH ebx
                DPUSH 12
                DPUSH ecx
                FCALL DDIVU
                DPOPR ecx
                DPOPR ebx
                DPOPR eax

                lea ebx, [ecx + 1]
                jc .end
                jmp .loop
        .end:
        mov esi, -1
        EPILOGUE
        ret
    END_IMPL

    ; ( pfn region_idx -- addr )
    ; given a pfn and region, return the address of the page descriptor for that pfn
    IMPL_PRIM BUDDY_GETM, 1, 2, 1, 0, 1, 2
        PROLOGUE_NOEDX

        DPOPR eax
        mov ebx, [0x7c20]
        mov ebx, [ebx + (buddy_region_arr - GVCT_START)]
        lea eax, [eax + eax*2]
        shl eax, 2
        add eax, ebx
        sub esi, [eax]
        mov eax, [eax + 8]
        lea esi, [eax + esi*8]

        EPILOGUE_NOEDX
        ret
    END_IMPL

    ; ( addr -- )
    ; insert a buddy at <addr> into the freelist for its order
    IMPL_PRIM BUDDY_INSERTFREE, 1, 1, 0, 0
        PROLOGUE
        mov eax, [0x7c20]
        DPOPR ebx

        ; ecx = address of region that buddy at <addr> is in
        ; ebx = <addr>
        movzx ecx, byte [ebx + 4]

        lea ecx, [ecx + ecx*2]
        shl ecx, 2
        mov eax, [eax + (buddy_region_arr - GVCT_START)]
        lea ecx, [eax + ecx]

        ; eax = pfn
        mov eax, ebx
        sub eax, [ecx + 8]
        shr eax, 3
        add eax, [ecx]

        ; ecx = address of freelist at <order>
        mov dh, [ebx + 1]
        and dh, 0xf
        mov dl, [ebx]
        and dl, (1 << 4)
        or dl, dh
        movzx edx, dl
        mov ecx, [0x7c20]
        lea ecx, [ecx + (buddy_freelists - GVCT_START) + edx*4]

        ; insert into freelist
        cmp dword [ecx], NULL
        je .empty
        .nonempty:
            ; set next for buddy at <addr> to the pfn of the buddy previously
            ; the head of the freelist, and clear TAIL flag of our buddy
            mov edx, [ecx]
            shl edx, 12
            or [ebx + 4], edx
            shr edx, 12
            and byte [ebx], ~(1 << 3)

            ; set prev for previous buddy to the pfn of buddy at <addr>,
            ; and clear HEAD flag of it
            DPUSH eax
            DPUSH ebx
            DPUSH ecx
            DPUSH edx
            FCALL BUDDY_PFNTOR
            lea esi, [esi + esi*2]
            shl esi, 2
            mov eax, [0x7c20]
            mov eax, [eax + (buddy_region_arr - GVCT_START)]
            sub edx, [eax + esi]
            shl edx, 3
            add edx, [eax + esi + 8]
            DPOP
            DPOPR ecx
            DPOPR ebx
            DPOPR eax

            and byte [edx], ~(1 << 2)
            shl eax, 12
            or [edx], eax
            shr eax, 12
        .empty:
            ; finally, make the freelist head point
            ; to our buddy
            mov [ecx], eax

        EPILOGUE
        ret
    END_IMPL

    ; ( addr -- addr )
    ; given a free buddy's metadata address,
    ; split it, inserting the high half into the appropriate freelist,
    ; and returning the same address

    ; preconditions: <addr> is the address of the page descriptor representing a valid buddy head,
    ;   the order of <addr> is 1 or higher, the ALLOC flag of <addr> is clear, the PFN of <addr> is
    ;   in the freelist for its order
    IMPL_PRIM BUDDY_SPLIT, 1, 1, 0, 1, 0
        PROLOGUE
        EPILOGUE
        ret
    END_IMPL

    ; ( order -- addr | -1 )
    ; given an order, attempt to pop from the corresponding freelist,
    ; returning the metadata address of the buddy that was previosly the head of the freelist,
    ; and making the <next> link of the previous head now the new head, if the freelist was empty, return -1
    IMPL_PRIM BUDDY_POP, 1, 1, 0, 1, 1
        PROLOGUE
        mov edx, esi

        ; get addr into TOS, and set freelist head to NULL
        mov eax, [0x7c20]
        mov esi, [eax + (buddy_freelists - GVCT_START) + edx*4]
        mov dword [eax + (buddy_freelists - GVCT_START) + edx*4], -1
        cmp esi, -1
        je .end
        DDUP
        FCALL BUDDY_PFNTOR
        FCALL BUDDY_GETM

        ; if TAIL is set, then we need not do anything,
        ; if it's not set we need to set HEAD for next
        ; and replace the freelist head
        test byte [esi], 1 << 3
        jnz .end

            ; get next
            mov ebx, [esi + 4]
            shr ebx, 12
            and ebx, (1 << 20) - 1

            ; set the freelist head to next
            mov eax, [0x7c20]
            mov [eax + (buddy_freelists - GVCT_START) + edx*4], ebx

            ; set HEAD flag for next
            DPUSH ebx
            DDUP
            FCALL BUDDY_PFNTOR
            FCALL BUDDY_GETM
            DPOPR ebx
            or byte [ebx], 1 << 2

        .end:
        EPILOGUE
        ret
    END_IMPL

    ; ( addr -- addr-low | -1 )
    ; given a free buddy's metadata address, attempt to merge it with its XOR-buddy,
    ; returning the metadata address of the lower of the two buddies, or if it was not mergeable
    ; (due to there not being a valid XOR-buddy, or it existing but not being free), return -1,
    ; note that this function does not change free lists
    IMPL_PRIM BUDDY_MERGE, 1, 1, 0, 1, 1
        PROLOGUE
        EPILOGUE
        ret
    END_IMPL

    ; ( order -- addr | -1 )
    ; allocate memory from the buddy allocator,
    ; returns *physical* address
    IMPL_PRIM BUDDY_ALLOC, 1, 1, 0, 1, 1
        PROLOGUE
        ; todo

        mov eax, [0x7c20]

        ; todo: add loop here for splitting buddies to handle non-exact matches

        mov ecx, [eax + (buddy_freelists - GVCT_START) + esi*4]
        cmp ecx, -1
        je .fail

        ; todo: remove from free list,
        ; also set ALLOC flag

        mov esi, 0x00100000
        EPILOGUE
        ret

        .fail:
            mov esi, -1
            EPILOGUE
            ret
    END_IMPL

    ; ( addr -- )
    ; release memory at physical address <addr> from the buddy allocator
    IMPL_PRIM BUDDY_FREE, 1, 1, 0, 0
        PROLOGUE
        ; todo

        ; first, search buddy region tree for one containing <addr>'s descriptor

        ; next, if the descriptor's buddy is free, merge them together into a larger free buddy
        ; and remove the buddy from free list, then perform the same check on that one,
        ; stop once the descriptor's buddy is either not free,
        ; or the descriptor's lonely bit is set and the order_lonely field is equal to order

        ; finally, add the descriptor into the free list of its order
        EPILOGUE
        ret
    END_IMPL

    ; ( -- )
    ; print out the region descriptors of the buddy allocator
    IMPL_PRIM BUDDY_RDUMP, 1, 0, 0
        PROLOGUE

        mov edx, [0x7c20]
        mov ecx, [edx + (buddy_region_count - GVCT_START)]
        mov edx, [edx + (buddy_region_arr - GVCT_START)]
        .loop_region:
            test ecx, ecx
            jz .end_region

            DPUSH ecx
            mov ecx, [0x7c20]

            DPUSH 10
            DPUSH dword [edx + 8]
            DPUSH 'x'
            DPUSH '0'
            DPUSH 10
            DPUSH dword [edx + 4]
            DPUSH 'x'
            DPUSH '0'
            DPUSH 10
            DPUSH dword [edx]
            DPUSH 'x'
            DPUSH '0'
            lea ebx, [ecx + (region_header - GVCT_START) + 4]
            DPUSH ebx
            DPUSH dword [ecx + (region_header - GVCT_START)]

            FCALL PUTS
            FCALL PUTC
            FCALL PUTC
            FCALL PUTH
            FCALL PUTC
            FCALL PUTC
            FCALL PUTC
            FCALL PUTH
            FCALL PUTC
            FCALL PUTC
            FCALL PUTC
            FCALL PUTH
            FCALL PUTC

            DPOPR ecx

            dec ecx
            add edx, 12
            jmp .loop_region
        .end_region:
        EPILOGUE
        ret
    END_IMPL

    ; ( -- )
    ; print the free list heads of the budy allocator
    IMPL_PRIM BUDDY_FDUMP, 1, 0, 0
        PROLOGUE

        mov edx, [0x7c20]

        lea eax, [edx + (freelist_header - GVCT_START) + 4]
        DPUSH eax
        DPUSH dword [edx + (freelist_header - GVCT_START)]
        FCALL PUTS

        lea edx, [edx + (buddy_freelists - GVCT_START)]
        mov ecx, 20
        .loop_freelist:
            test ecx, ecx
            jz .end_freelist

            DPUSH ecx
            DPUSH 10
            DPUSH [edx]
            DPUSH 'x'
            DPUSH '0'
            FCALL PUTC
            FCALL PUTC
            FCALL PUTH
            FCALL PUTC
            DPOPR ecx

            dec ecx
            add edx, 4
            jmp .loop_freelist
        .end_freelist:

        EPILOGUE
        ret
    END_IMPL

    ; ( pfn -- )
    ; print out the page descriptor for a specified page frame number
    IMPL_PRIM BUDDY_PPAGE, 1, 1, 0, 0
        PROLOGUE_NOEDX

        DDUP
        FCALL BUDDY_PFNTOR
        FCALL BUDDY_GETM
        DDUP
        mov esi, [esi + 4]
        DSWAP
        mov esi, [esi]
        FCALL PUTH
        DPUSH 32
        FCALL PUTC
        FCALL PUTH
        DPUSH 10
        FCALL PUTC

        EPILOGUE_NOEDX
        ret
    END_IMPL

;@@wd
    ; kernel arena
    WORD_DESC KRESERVE, 0
    WORD_DESC KARENA_INIT, 0
    WORD_DESC KARENA_REINIT, 0

    ; buddy allocator
    WORD_DESC BUDDY_INIT, 0
    WORD_DESC __BUDDY_INIT_REGIONS, 0
    WORD_DESC __BUDDY_INIT_PAGES, 0

    WORD_DESC BUDDY_PFNTOR, 0
    WORD_DESC BUDDY_GETM, 0
    WORD_DESC BUDDY_INSERTFREE, 0
    WORD_DESC BUDDY_SPLIT, 0
    WORD_DESC BUDDY_POP, 0
    WORD_DESC BUDDY_MERGE, 0

    WORD_DESC BUDDY_ALLOC, 0
    WORD_DESC BUDDY_FREE, 0

    WORD_DESC BUDDY_RDUMP, 0
    WORD_DESC BUDDY_FDUMP, 0
    WORD_DESC BUDDY_PPAGE, 0

;@@dict
    DICT_ENTRY KRESERVE, "KRESERVE"
    DICT_ENTRY KARENA_INIT, "KARENA_INIT"
    DICT_ENTRY KARENA_REINIT, "KARENA_REINIT"
    DICT_ENTRY BUDDY_INIT, "BUDDY_INIT"
    DICT_ENTRY __BUDDY_INIT_REGIONS, "__BUDDY_INIT_REGIONS"
    DICT_ENTRY __BUDDY_INIT_PAGES, "__BUDDY_INIT_PAGES"
    DICT_ENTRY BUDDY_PFNTOR, "BUDDY_PFNTOR"
    DICT_ENTRY BUDDY_GETM, "BUDDY_GETM"
    DICT_ENTRY BUDDY_INSERTFREE, "BUDDY_INSERTFREE"
    DICT_ENTRY BUDDY_SPLIT, "BUDDY_SPLIT"
    DICT_ENTRY BUDDY_POP, "BUDDY_POP"
    DICT_ENTRY BUDDY_MERGE, "BUDDY_MERGE"
    DICT_ENTRY BUDDY_ALLOC, "BUDDY_ALLOC"
    DICT_ENTRY BUDDY_FREE, "BUDDY_FREE"
    DICT_ENTRY BUDDY_RDUMP, "BUDDY_RDUMP"
    DICT_ENTRY BUDDY_FDUMP, "BUDDY_FDUMP"
    DICT_ENTRY BUDDY_PPAGE, "BUDDY_PPAGE"

;@@gvct
    ; kernel arena
    karena_entry dd NULL ; address of memory-map entry containing kernel arena
    karena_here dd 0 ; allocation cursor relative to karena_start
    karena_start dd 0 ; address of start of kernel arena
    karena_limit dd 0 ; length of kernel arena, if an allocation'd move the cursor past this, then it fails

    ; buddy allocator
    region_header string `---REGION---\n`
    freelist_header string `--FREELIST--\n`

    buddy_region_arr dd NULL ; array of buddy allocator regions
    buddy_region_count dd 0 ; length of buddy_region_arr

    buddy_freelists times 20 dd NULL ; freelist set
