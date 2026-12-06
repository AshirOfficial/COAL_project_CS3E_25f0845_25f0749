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

; Tile Map Helpers

; Name: TileOffset
; Purpose: convert world pixel (px, py) into a map array byte index
; Inputs: [bp+6]=px, [bp+4]=py
; Outputs: AX = (py/16)*60 + (px/16)
; Registers changed: AX
TileOffset:
        push    bp
        mov     bp, sp
        push    bx
        mov     bx, [bp+4]
        shr     bx, 4                   ; row = py / 16
        mov     ax, bx
        shl     ax, 6                   ; row * 64
        shl     bx, 2                   ; row * 4
        sub     ax, bx                  ; row * 60 (MAP_COLS)
        mov     bx, [bp+6]
        shr     bx, 4                   ; col = px / 16
        add     ax, bx
        pop     bx
        pop     bp
        ret     4

; Name: GetTile
; Purpose: return the tile code in map_work at world coordinates (px, py)
; Inputs: [bp+6]=px, [bp+4]=py
; Outputs: AX = tile ID (1 if outside left/right edge, 0 if above/below)
; Registers changed: AX
GetTile:
        push    bp
        mov     bp, sp
        push    bx
        push    si
        mov     ax, [bp+6]
        cmp     ax, 0
        jl      .wall                   ; left boundary acts as solid wall
        cmp     ax, LEVEL_PIX
        jge     .wall                   ; right boundary acts as solid wall
        mov     bx, [bp+4]
        cmp     bx, 0
        jl      .air                    ; above map is open sky
        cmp     bx, 192
        jge     .air                    ; below row 11 is pit/open space
        shr     ax, 4
        mov     si, ax                  ; column index
        shr     bx, 4
        mov     ax, bx
        shl     ax, 6
        shl     bx, 2
        sub     ax, bx                  ; row * 60
        mov     bx, ax
        mov     al, [map_work+bx+si]
        xor     ah, ah
        jmp     .out
.wall:
        mov     ax, 1
        jmp     .out
.air:
        xor     ax, ax
.out:
        pop     si
        pop     bx
        pop     bp
        ret     4

; Name: IsSolid
; Purpose: check whether the tile at world (px, py) blocks movement
; Inputs: [bp+6]=px, [bp+4]=py
; Outputs: AX = 1 if solid (codes 1..10), else 0
; Registers changed: AX
IsSolid:
        push    bp
        mov     bp, sp
        push    word [bp+6]
        push    word [bp+4]
        call    GetTile
        cmp     al, 1                   ; tile 0 (sky), 11 (coin), 12 (flag) are non-solid
        jb      .no
        cmp     al, 10
        ja      .no
        mov     ax, 1
        jmp     .out
.no:
        xor     ax, ax
.out:
        pop     bp
        ret     4

; Name: DrawTile
; Purpose: draw one 16x16 map tile at screen (x, y)
; Inputs: [bp+8]=tile code, [bp+6]=screen x, [bp+4]=screen y
; Outputs: updates frame buffer
; Registers changed: none
DrawTile:
        push    bp
        mov     bp, sp
        push    ax
        push    bx
        mov     bx, [bp+8]
        shl     bx, 1                   ; word table index = tile * 2
        mov     ax, [tile_addr+bx]
        push    word [bp+6]
        push    word [bp+4]
        push    ax
        push    word 0                  ; no mirror/half flags
        call    DrawSprite
        pop     bx
        pop     ax
        pop     bp
        ret     6

; Name: DrawMap
; Purpose: render the 21 visible tile columns shifted by camera_x mod 16
; Inputs: camera_x, map_work
; Outputs: updates frame buffer
; Registers changed: none
DrawMap:
        pusha
        mov     ax, [camera_x]
        mov     dx, ax
        and     dx, 15                  ; sub-tile pixel scroll offset (0..15)
        shr     ax, 4                   ; first visible column index
        mov     [first_col], ax
        xor     bx, bx
.col:
        mov     ax, [first_col]
        add     ax, bx
        cmp     ax, MAP_COLS
        jae     .done
        mov     si, ax                  ; map offset starting at row 0 of this column
        xor     di, di                  ; screen y = 0
        mov     cx, MAP_ROWS
.row:
        mov     al, [map_work+si]
        cmp     al, TILE_SKY
        je      .nexttile               ; sky already cleared by ClearFrame
        xor     ah, ah
        cmp     cx, 1                   ; bottom row (row 11) uses dirt instead of grass top
        jne     .usecode
        cmp     al, TILE_GROUND
        jne     .usecode
        mov     al, 13
.usecode:
        push    ax
        mov     ax, bx
        shl     ax, 4
        sub     ax, dx                  ; screen_x = col*16 - (camera_x mod 16)
        push    ax
        push    di
        call    DrawTile
.nexttile:
        add     si, MAP_COLS            ; step down one row in map_work
        add     di, TILE
        dec     cx
        jnz     .row
        inc     bx
        cmp     bx, 21                  ; 20 full columns + 1 partial edge column
        jb      .col
.done:
        popa
        ret

; Score, Lives & Health Helpers

; Name: AddScore
; Purpose: add points to the 32-bit score and clamp at 999,999
; Inputs: [bp+4]=points to add
; Outputs: updates score_lo and score_hi
; Registers changed: none
AddScore:
        push    bp
        mov     bp, sp
        push    ax
        mov     ax, [bp+4]
        add     [score_lo], ax
        adc     word [score_hi], 0      ; 32-bit carry into high word
        cmp     word [score_hi], 0Fh    ; 999,999 = 0F423Fh
        jb      .ok
        ja      .clamp
        cmp     word [score_lo], 423Fh
        jbe     .ok
.clamp:
        mov     word [score_hi], 0Fh
        mov     word [score_lo], 423Fh
.ok:
        pop     ax
        pop     bp
        ret     2

; Name: GiveLife
; Purpose: increment lives counter up to a maximum of 99
; Inputs: lives
; Outputs: updates lives
; Registers changed: none
GiveLife:
        cmp     word [lives], 99
        jae     .no
        inc     word [lives]
.no:
        ret

; Name: CollectCoin
; Purpose: award 200 points, increment coins, and grant 1-UP at 100 coins
; Inputs: coins
; Outputs: updates score, coins, and possibly lives
; Registers changed: none
CollectCoin:
        push    word 200
        call    AddScore
        inc     word [coins]
        cmp     word [coins], 100
        jb      .ok
        mov     word [coins], 0         ; reset coin counter after 1-UP
        call    GiveLife
.ok:
        ret

; Name: SetHealth
; Purpose: set Mario's HP (1 or 2) and sync his Small/Super form flag
; Inputs: [bp+4]=new HP (1 or 2)
; Outputs: updates hp and form
; Registers changed: none
SetHealth:
        push    bp
        mov     bp, sp
        push    ax
        mov     al, [bp+4]
        mov     [hp], al
        dec     al                      ; form = 0 (Small) or 1 (Super)
        mov     [form], al
        pop     ax
        pop     bp
        ret     2

; Name: MarioHeight
; Purpose: return Mario's current hitbox height in pixels
; Inputs: form
; Outputs: AX = 16 (Small) or 32 (Super)
; Registers changed: AX
MarioHeight:
        mov     ax, 16
        cmp     byte [form], 0
        je      .small
        mov     ax, 32
.small:
        ret
