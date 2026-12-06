; ======================================================================
;  SUPER MARIO ENGINE - Istafa Modules (25F-0749)
;  Modules: Interrupts/Timing, Tile Map & Score, Player Physics,
;           Blocks/Coins/Power-Ups, and Enemy AI/Collisions
; ======================================================================
; Interrupt Handlers & Timing

; Name: KeyboardISR
; Purpose: read scan codes from port 60h and update keys[] and keyhit[]
; Inputs: hardware port 60h
; Outputs: updates keys[], keyhit[], e0_flag
; Registers changed: none (all saved/restored, ends with IRET)
KeyboardISR:
        push    ax
        push    bx
        in      al, 60h                 ; read raw scan code from keyboard controller
        cmp     al, 0E0h                ; arrow keys send E0h prefix byte first
        jne     .code
        mov     byte [cs:e0_flag], 1    ; remember prefix for next IRQ
        jmp     .eoi
.code:
        mov     bl, al
        and     bl, 7Fh                 ; strip release bit (bit 7) to get index
        xor     bh, bh
        cmp     byte [cs:e0_flag], 0
        je      .normal
        mov     byte [cs:e0_flag], 0    ; clear prefix flag
        cmp     bl, 2Ah                 ; ignore fake LShift/RShift sent with arrows
        je      .eoi
        cmp     bl, 36h
        je      .eoi
.normal:
        test    al, 80h                 ; bit 7 = 1 means key released
        jnz     .release
        cmp     byte [cs:keys+bx], 0
        jne     .eoi                    ; ignore BIOS/hardware auto-repeat while held
        mov     byte [cs:keys+bx], 1    ; mark key currently held
        mov     byte [cs:keyhit+bx], 1  ; record single new-press edge event
        jmp     .eoi
.release:
        mov     byte [cs:keys+bx], 0    ; key released
.eoi:
        mov     al, 20h                 ; send End-Of-Interrupt to master PIC
        out     20h, al
        pop     bx
        pop     ax
        iret

; Name: TimerISR
; Purpose: increment game tick counter at ~27.3 Hz and chain 2 of every
;          3 ticks to the BIOS handler so system time stays accurate
; Inputs: none
; Outputs: increments tick_count and chain_phase
; Registers changed: none (all saved/restored)
TimerISR:
        push    ax
        inc     word [cs:tick_count]    ; advance frame tick (~27.3 Hz)
        inc     byte [cs:chain_phase]
        cmp     byte [cs:chain_phase], 3
        jb      .chain                  ; chain ticks 1 & 2 to BIOS (2/3 * 27.3 = 18.2 Hz)
        mov     byte [cs:chain_phase], 0
        mov     al, 20h                 ; skip BIOS on 3rd tick, issue EOI directly
        out     20h, al
        pop     ax
        iret
.chain:
        pop     ax
        push    word [cs:old_int08+2]   ; far jump via RETF preserves caller FLAGS
        push    word [cs:old_int08]
        retf

; Name: WaitForTick
; Purpose: halt CPU until tick_count advances, record elapsed ticks
; Inputs: tick_count, last_tick
; Outputs: updates tick_elapsed and last_tick
; Registers changed: none
WaitForTick:
        push    ax
.again:
        mov     ax, [tick_count]
        cmp     ax, [last_tick]
        jne     .go
        hlt                             ; sleep until next hardware IRQ
        jmp     .again
.go:
        sub     ax, [last_tick]         ; ticks elapsed since previous frame
        mov     [tick_elapsed], ax
        mov     ax, [tick_count]
        mov     [last_tick], ax
        pop     ax
        ret

; Name: ConsumeKey
; Purpose: check if a key was newly pressed and clear its edge flag
; Inputs: [bp+4] = scan code
; Outputs: AX = 1 if pressed since last check, else 0
; Registers changed: AX
ConsumeKey:
        push    bp
        mov     bp, sp
        push    bx
        mov     bx, [bp+4]
        mov     al, [keyhit+bx]
        mov     byte [keyhit+bx], 0     ; clear so press is handled once
        xor     ah, ah
        pop     bx
        pop     bp
        ret     2

; Name: FlushHits
; Purpose: clear all pending keyhit[] flags when switching game screens
; Inputs: none
; Outputs: zeroes keyhit[0..127]
; Registers changed: none
FlushHits:
        push    ax
        push    cx
        push    di
        push    es
        mov     ax, ds
        mov     es, ax
        mov     di, keyhit
        mov     cx, 64                  ; 64 words = 128 bytes
        xor     ax, ax
        rep     stosw
        pop     es
        pop     di
        pop     cx
        pop     ax
        ret
