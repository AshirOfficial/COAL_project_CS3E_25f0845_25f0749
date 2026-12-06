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

; Player Physics & Movement

; Name: UpdateMario
; Purpose: save previous Y, apply horizontal/vertical velocities, and
;          resolve world tile collisions
; Inputs: mario_x, mario_y, mario_vx, mario_vy, keys[]
; Outputs: updates Mario position, velocity, and ground state
; Registers changed: none
UpdateMario:
        pusha
        mov     ax, [mario_y]
        mov     [mario_prev_y], ax      ; saved for stomp upper-half test
        call    MarioHorizontal
        call    MarioJumpGravity
        call    MarioMoveX              ; resolve X before Y to avoid corner snags
        call    MarioMoveY
        popa
        ret

; Name: MarioHorizontal
; Purpose: update horizontal velocity from Left/Right/Shift keys and
;          apply braking or ground friction
; Inputs: keys[], mario_vx
; Outputs: updates mario_vx and facing
; Registers changed: none
MarioHorizontal:
        push    ax
        push    bx
        mov     bx, WALK_MAX            ; default speed cap
        cmp     byte [keys+KEY_LSHIFT], 0
        je      .limit
        mov     bx, RUN_MAX             ; Shift raises cap to run speed
.limit:
        mov     al, [keys+KEY_RIGHT]
        mov     ah, [keys+KEY_LEFT]
        cmp     al, ah                  ; both pressed or neither -> apply friction
        je      .friction
        cmp     al, 0
        je      .goleft
        mov     byte [facing], 0        ; face right
        mov     ax, [mario_vx]
        cmp     ax, 0
        jl      .brakeR                 ; moving left while pressing right -> brake faster
        add     ax, ACCEL
        cmp     ax, bx
        jle     .saveR
        mov     ax, bx
        jmp     .saveR
.brakeR:
        add     ax, BRAKE
.saveR:
        mov     [mario_vx], ax
        jmp     .out
.goleft:
        mov     byte [facing], 1        ; face left (mirror sprite)
        mov     ax, [mario_vx]
        cmp     ax, 0
        jg      .brakeL                 ; moving right while pressing left -> brake faster
        sub     ax, ACCEL
        neg     bx
        cmp     ax, bx
        jge     .saveL
        mov     ax, bx
        jmp     .saveL
.brakeL:
        sub     ax, BRAKE
.saveL:
        mov     [mario_vx], ax
        jmp     .out
.friction:
        mov     ax, [mario_vx]          ; decelerate smoothly toward zero
        cmp     ax, 0
        jg      .fricpos
        jl      .fricneg
        jmp     .out
.fricpos:
        sub     ax, FRICTION
        jge     .saveF
        xor     ax, ax
        jmp     .saveF
.fricneg:
        add     ax, FRICTION
        jle     .saveF
        xor     ax, ax
.saveF:
        mov     [mario_vx], ax
.out:
        pop     bx
        pop     ax
        ret

; Name: MarioJumpGravity
; Purpose: handle ground jump initiation, variable jump cut-off on key
;          release, and downward gravity acceleration
; Inputs: keys[KEY_SPACE], on_ground, jump_prev, jump_active, mario_vy
; Outputs: updates mario_vy, on_ground, jump_prev, jump_active
; Registers changed: none
MarioJumpGravity:
        push    ax
        cmp     byte [keys+KEY_SPACE], 0
        je      .released
        cmp     byte [jump_prev], 0     ; require fresh press (no hold auto-jump)
        jne     .gravity
        cmp     byte [on_ground], 0     ; jump allowed only from solid ground
        je      .gravity
        mov     word [mario_vy], JUMP_START
        mov     byte [on_ground], 0
        mov     byte [jump_active], 1
        jmp     .gravity
.released:
        cmp     byte [jump_active], 0   ; short hop: clamp upward speed if Space released
        je      .gravity
        cmp     word [mario_vy], 0
        jge     .gravity
        cmp     word [mario_vy], JUMP_CUT
        jge     .gravity
        mov     word [mario_vy], JUMP_CUT
.gravity:
        mov     al, [keys+KEY_SPACE]
        mov     [jump_prev], al
        mov     ax, [mario_vy]
        add     ax, GRAVITY
        cmp     ax, MAX_FALL            ; cap terminal fall speed
        jle     .store
        mov     ax, MAX_FALL
.store:
        mov     [mario_vy], ax
        pop     ax
        ret

; Name: MarioProbeColumn
; Purpose: check feet, waist, and head at world X for solid tiles
; Inputs: [bp+4]=world X
; Outputs: AX = 1 if any probe point hits a solid tile, else 0
; Registers changed: AX
MarioProbeColumn:
        push    bp
        mov     bp, sp
        push    bx
        push    cx
        call    MarioHeight
        mov     cx, ax
        push    word [bp+4]
        mov     ax, [mario_y]
        dec     ax                      ; probe 1px above feet
        push    ax
        call    IsSolid
        cmp     ax, 0
        jne     .yes
        push    word [bp+4]
        mov     ax, [mario_y]
        mov     bx, cx
        shr     bx, 1
        sub     ax, bx                  ; probe waist (handles 32px Super Mario)
        push    ax
        call    IsSolid
        cmp     ax, 0
        jne     .yes
        push    word [bp+4]
        mov     ax, [mario_y]
        sub     ax, cx                  ; probe head
        push    ax
        call    IsSolid
        jmp     .out
.yes:
        mov     ax, 1
.out:
        pop     cx
        pop     bx
        pop     bp
        ret     2

; Name: MarioMoveX
; Purpose: integrate 8.8 horizontal velocity and push Mario out of walls
; Inputs: mario_x, mario_xf, mario_vx
; Outputs: updates mario_x, mario_xf, mario_vx
; Registers changed: none
MarioMoveX:
        pusha
        mov     ax, [mario_vx]          ; 8.8 fixed-point step: AL=frac, AH=signed int
        mov     bl, al
        mov     al, ah
        cbw
        add     [mario_xf], bl
        adc     [mario_x], ax
        cmp     word [mario_vx], 0
        jl      .left
        jg      .right
        jmp     .done
.right:
        mov     ax, [mario_x]
        add     ax, 13                  ; right edge of 12px centered hitbox
        push    ax
        call    MarioProbeColumn
        cmp     ax, 0
        je      .done
        mov     ax, [mario_x]
        add     ax, 13
        and     ax, 0FFF0h              ; snap flush against tile left edge
        sub     ax, 14
        mov     [mario_x], ax
        mov     word [mario_vx], 0
        mov     byte [mario_xf], 0
        jmp     .done
.left:
        mov     ax, [mario_x]
        add     ax, 2                   ; left edge of 12px centered hitbox
        push    ax
        call    MarioProbeColumn
        cmp     ax, 0
        je      .done
        mov     ax, [mario_x]
        add     ax, 2
        and     ax, 0FFF0h              ; snap flush against tile right edge
        add     ax, 16
        sub     ax, 2
        mov     [mario_x], ax
        mov     word [mario_vx], 0
        mov     byte [mario_xf], 0
.done:
        popa
        ret

; Name: MarioStepY
; Purpose: add 8.8 vertical velocity to Mario's Y coordinate
; Inputs: mario_vy, mario_yf, mario_y
; Outputs: updates mario_yf and mario_y
; Registers changed: none
MarioStepY:
        push    ax
        push    bx
        mov     ax, [mario_vy]          ; 8.8 fixed-point vertical integration
        mov     bl, al
        mov     al, ah
        cbw
        add     [mario_yf], bl
        adc     [mario_y], ax
        pop     bx
        pop     ax
        ret

; Name: MarioMoveY
; Purpose: move vertically, snap onto floors, or trigger ceiling blocks
; Inputs: mario_x, mario_y, mario_vy
; Outputs: updates mario_y, mario_vy, on_ground, stomp_chain, jump_active
; Registers changed: none
MarioMoveY:
        pusha
        mov     byte [on_ground], 0
        call    MarioStepY
        cmp     word [mario_vy], 0
        jl      .rising
        mov     dx, [mario_y]           ; test left & right foot corners on floor
        mov     bx, [mario_x]
        add     bx, 2
        push    bx
        push    dx
        call    IsSolid
        mov     cx, ax
        mov     bx, [mario_x]
        add     bx, 13
        push    bx
        push    dx
        call    IsSolid
        or      cx, ax
        jnz     .landed
        jmp     .done
.landed:
        mov     ax, [mario_y]
        and     ax, 0FFF0h              ; align feet cleanly to tile top
        mov     [mario_y], ax
        mov     byte [mario_yf], 0
        mov     word [mario_vy], 0
        mov     byte [on_ground], 1
        mov     word [stomp_chain], 0   ; landing ends active stomp chain
        mov     byte [jump_active], 0
        jmp     .done
.rising:
        call    MarioHeight
        mov     si, ax
        mov     dx, [mario_y]
        sub     dx, si                  ; head y = feet_y - height
        mov     bx, [mario_x]
        add     bx, 2                   ; test left, right, and center of head
        push    bx
        push    dx
        call    IsSolid
        mov     cx, ax
        mov     bx, [mario_x]
        add     bx, 13
        push    bx
        push    dx
        call    IsSolid
        or      cx, ax
        mov     bx, [mario_x]
        add     bx, 8
        push    bx
        push    dx
        call    IsSolid
        or      cx, ax
        jz      .done
        mov     bx, [mario_x]
        add     bx, 8                   ; trigger the block above horizontal head center
        push    bx
        push    dx
        call    HitBlock
        mov     ax, dx
        and     ax, 0FFF0h
        add     ax, TILE
        add     ax, si                  ; place head flush below ceiling tile
        mov     [mario_y], ax
        mov     byte [mario_yf], 0
        mov     word [mario_vy], 0
        mov     byte [jump_active], 0
.done:
        popa
        ret

; Blocks, Coins & Power-Ups

; Name: HitBlock
; Purpose: process block interaction when Mario's head hits (px, py)
; Inputs: [bp+6]=px, [bp+4]=py
; Outputs: modifies map_work, awards score/coins, or spawns a mushroom
; Registers changed: none
HitBlock:
        push    bp
        mov     bp, sp
        pusha
        push    word [bp+6]
        push    word [bp+4]
        call    TileOffset
        mov     si, ax
        mov     al, [map_work+si]
        cmp     al, TILE_BRICK
        jne     .qcoin
        cmp     byte [form], 1          ; only Super Mario breaks bricks
        jne     .done
        mov     byte [map_work+si], TILE_SKY
        push    word 50
        call    AddScore
        jmp     .done
.qcoin:
        cmp     al, TILE_QCOIN
        jne     .qmush
        mov     byte [map_work+si], TILE_EMPTY
        call    CollectCoin             ; +200 pts and +1 coin
        jmp     .done
.qmush:
        cmp     al, TILE_QMUSH
        jne     .done
        mov     byte [map_work+si], TILE_EMPTY
        mov     ax, [bp+6]
        and     ax, 0FFF0h              ; align mushroom X to block left edge
        mov     bx, [bp+4]
        and     bx, 0FFF0h              ; mushroom feet rest on top of block
        push    ax
        push    bx
        call    SpawnMushroom
.done:
        popa
        pop     bp
        ret     4

; Name: SpawnMushroom
; Purpose: allocate a free slot in enemies[] for a power-up mushroom
; Inputs: [bp+6]=world X, [bp+4]=feet world Y
; Outputs: writes T_MUSH record into enemies[]
; Registers changed: none
SpawnMushroom:
        push    bp
        mov     bp, sp
        pusha
        mov     si, enemies
        mov     cx, MAX_ENT
.find:
        cmp     byte [si+E_TYPE], T_NONE
        je      .use                    ; reuse first empty slot
        add     si, E_SIZE
        dec     cx
        jnz     .find
        jmp     .done
.use:
        mov     byte [si+E_TYPE], T_MUSH
        mov     byte [si+E_STATE], S_WALK
        mov     ax, [bp+6]
        mov     [si+E_X], ax
        mov     ax, [bp+4]
        mov     [si+E_Y], ax
        mov     byte [si+E_ACC], 0
        mov     byte [si+E_DIR], 1      ; mushrooms always start moving right
        mov     byte [si+E_TIMER], 0
        mov     byte [si+E_GRACE], 0
.done:
        popa
        pop     bp
        ret     4

; Name: TouchTile
; Purpose: collect coin tiles or trigger flag pole win at (px, py)
; Inputs: [bp+6]=px, [bp+4]=py
; Outputs: updates map_work, coins/score, or sets flag_hit and flag_col
; Registers changed: none
TouchTile:
        push    bp
        mov     bp, sp
        pusha
        mov     ax, [bp+6]
        cmp     ax, 0
        jl      .done
        cmp     ax, LEVEL_PIX
        jge     .done
        mov     ax, [bp+4]
        cmp     ax, 0
        jl      .done
        cmp     ax, 192
        jge     .done
        push    word [bp+6]
        push    word [bp+4]
        call    GetTile
        cmp     al, TILE_COIN
        jne     .flag
        push    word [bp+6]
        push    word [bp+4]
        call    TileOffset
        mov     si, ax
        mov     byte [map_work+si], TILE_SKY
        call    CollectCoin             ; remove coin from working map and award +200
        jmp     .done
.flag:
        cmp     al, TILE_FLAG
        jne     .done
        mov     byte [flag_hit], 1      ; signal win sequence for CheckEnd
        mov     ax, [bp+6]
        shr     ax, 4
        mov     [flag_col], ax          ; record pole column for snapping Mario X
.done:
        popa
        pop     bp
        ret     4

; Name: TouchRow
; Purpose: check left and right edges of Mario's hitbox at height py
; Inputs: [bp+4]=world Y
; Outputs: calls TouchTile on left and right probe points
; Registers changed: none
TouchRow:
        push    bp
        mov     bp, sp
        push    ax
        mov     ax, [mario_x]
        add     ax, 2                   ; left side of 12px hitbox
        push    ax
        push    word [bp+4]
        call    TouchTile
        mov     ax, [mario_x]
        add     ax, 13                  ; right side of 12px hitbox
        push    ax
        push    word [bp+4]
        call    TouchTile
        pop     ax
        pop     bp
        ret     2

; Name: MarioTouchTiles
; Purpose: scan feet, waist, and head rows for coins or the flag pole
; Inputs: mario_x, mario_y
; Outputs: updates coins/flag state via TouchRow
; Registers changed: none
MarioTouchTiles:
        pusha
        call    MarioHeight
        mov     si, ax
        mov     ax, [mario_y]
        dec     ax                      ; feet row
        push    ax
        call    TouchRow
        mov     ax, [mario_y]
        mov     bx, si
        shr     bx, 1
        sub     ax, bx                  ; waist row
        push    ax
        call    TouchRow
        mov     ax, [mario_y]
        sub     ax, si                  ; head row
        push    ax
        call    TouchRow
        popa
        ret

; Entity Collision & Enemy AI

; Name: RectOverlap
; Purpose: axis-aligned bounding box overlap test between two rectangles
; Inputs: [bp+18]=ax, [bp+16]=ay, [bp+14]=aw, [bp+12]=ah,
;         [bp+10]=bx, [bp+8]=by, [bp+6]=bw, [bp+4]=bh
; Outputs: AX = 1 if boxes intersect, else 0
; Registers changed: AX
RectOverlap:
        push    bp
        mov     bp, sp
        mov     ax, [bp+10]
        add     ax, [bp+6]
        cmp     [bp+18], ax             ; ax >= bx + bw -> separated on right
        jge     .no
        mov     ax, [bp+18]
        add     ax, [bp+14]
        cmp     [bp+10], ax             ; bx >= ax + aw -> separated on left
        jge     .no
        mov     ax, [bp+8]
        add     ax, [bp+4]
        cmp     [bp+16], ax             ; ay >= by + bh -> separated below
        jge     .no
        mov     ax, [bp+16]
        add     ax, [bp+12]
        cmp     [bp+8], ax              ; by >= ay + ah -> separated above
        jge     .no
        mov     ax, 1
        jmp     .out
.no:
        xor     ax, ax
.out:
        pop     bp
        ret     16

; Name: UpdateEnemies
; Purpose: iterate through all MAX_ENT records in enemies[] and update
; Inputs: enemies[]
; Outputs: updates all active entities
; Registers changed: none
UpdateEnemies:
        pusha
        mov     si, enemies
        mov     cx, MAX_ENT
.next:
        push    si
        call    UpdateOneEnemy
        add     si, E_SIZE
        dec     cx
        jnz     .next
        popa
        ret

; Name: UpdateOneEnemy
; Purpose: activate, despawn, apply gravity, and move one enemy/item
; Inputs: [bp+4]=pointer to 16-byte entity record
; Outputs: updates entity fields in memory
; Registers changed: none
UpdateOneEnemy:
        push    bp
        mov     bp, sp
        pusha
        mov     bx, [bp+4]
        cmp     byte [bx+E_TYPE], T_NONE
        je      .done
        mov     ax, [bx+E_X]
        sub     ax, [camera_x]
        cmp     ax, -32                 ; despawn if > 32px left of screen
        jl      .remove
        cmp     word [bx+E_Y], 224      ; despawn if fallen below level pit
        jge     .remove
        cmp     byte [bx+E_STATE], S_WAIT
        jne     .active
        mov     ax, [camera_x]
        add     ax, SCREEN_W+16         ; activate within 1 tile (16px) of screen
        cmp     [bx+E_X], ax
        jge     .done
        mov     byte [bx+E_STATE], S_WALK
        jmp     .done
.active:
        cmp     byte [bx+E_GRACE], 0
        je      .nograce
        dec     byte [bx+E_GRACE]       ; tick down post-kick/stomp shell grace
.nograce:
        cmp     byte [bx+E_STATE], S_FLAT
        jne     .moving
        dec     byte [bx+E_TIMER]       ; flat Goomba vanishes when timer reaches 0
        jnz     .done
        jmp     .remove
.moving:
        push    bx
        call    EnemyFall
        cmp     ax, 0
        jne     .done                   ; fall straight down while unsupported
        cmp     byte [bx+E_STATE], S_SHELL
        je      .done                   ; stationary shell stays put
        push    bx
        call    EnemyWalk
        cmp     byte [bx+E_STATE], S_SLIDE
        jne     .done
        push    bx
        call    ShellKills              ; sliding shells defeat enemies in path
        jmp     .done
.remove:
        mov     byte [bx+E_TYPE], T_NONE
.done:
        popa
        pop     bp
        ret     2

; Name: EnemyFall
; Purpose: drop entity by 2 pixels if there is no solid floor below it
; Inputs: [bp+4]=entity record ptr
; Outputs: AX = 1 if falling, else 0
; Registers changed: AX
EnemyFall:
        push    bp
        mov     bp, sp
        push    bx
        mov     bx, [bp+4]
        mov     ax, [bx+E_X]
        add     ax, 8                   ; probe floor under entity horizontal center
        push    ax
        push    word [bx+E_Y]
        call    IsSolid
        cmp     ax, 0
        jne     .ground
        add     word [bx+E_Y], 2
        mov     ax, 1
        jmp     .out
.ground:
        xor     ax, ax
.out:
        pop     bx
        pop     bp
        ret     2

; Name: EnemyWalk
; Purpose: step entity horizontally using 8.8 speed, reversing at walls,
;          other enemies, and platform edges (Koopa only)
; Inputs: [bp+4]=entity record ptr
; Outputs: updates E_X, E_ACC, E_DIR
; Registers changed: none
EnemyWalk:
        push    bp
        mov     bp, sp
        pusha
        mov     bx, [bp+4]
        mov     ax, GOOMBA_SPEED        ; select 8.8 speed by type and state
        cmp     byte [bx+E_TYPE], T_KOOPA
        jne     .notkoopa
        mov     ax, KOOPA_SPEED
        cmp     byte [bx+E_STATE], S_SLIDE
        jne     .speedok
        mov     ax, SHELL_SPEED
        jmp     .speedok
.notkoopa:
        cmp     byte [bx+E_TYPE], T_MUSH
        jne     .speedok
        mov     ax, MUSH_SPEED
.speedok:
        add     [bx+E_ACC], al          ; accumulate fractional pixels -> CX whole steps
        mov     al, ah
        mov     ah, 0
        adc     al, 0
        mov     cx, ax
.step:
        cmp     cx, 0
        je      .done
        mov     dx, [bx+E_X]
        cmp     byte [bx+E_DIR], 0
        jl      .goingleft
        inc     dx
        mov     si, dx
        add     si, 15                  ; leading right edge
        jmp     .probe
.goingleft:
        dec     dx
        mov     si, dx                  ; leading left edge
.probe:
        mov     ax, [bx+E_Y]
        sub     ax, 8                   ; check wall at mid-height
        push    si
        push    ax
        call    IsSolid
        cmp     ax, 0
        jne     .turn
        cmp     byte [bx+E_TYPE], T_KOOPA
        jne     .move
        cmp     byte [bx+E_STATE], S_WALK
        jne     .move
        push    si
        push    word [bx+E_Y]           ; walking Koopa turns back at platform edges
        call    IsSolid
        cmp     ax, 0
        je      .turn
.move:
        mov     [bx+E_X], dx
        cmp     byte [bx+E_TYPE], T_MUSH
        je      .next                   ; mushrooms pass through enemies
        cmp     byte [bx+E_STATE], S_WALK
        jne     .next
        push    bx
        push    word MASK_WALKERS
        call    FindOverlap
        cmp     ax, 0
        je      .next
        neg     byte [bx+E_DIR]         ; bounce off other walking enemy
        mov     al, [bx+E_DIR]
        cbw
        add     [bx+E_X], ax
        jmp     .done
.next:
        dec     cx
        jmp     .step
.turn:
        neg     byte [bx+E_DIR]
.done:
        popa
        pop     bp
        ret     2

; Name: FindOverlap
; Purpose: find another Goomba or Koopa matching state_mask within 12px
; Inputs: [bp+6]=source entity ptr, [bp+4]=state bitmask
; Outputs: AX = matching entity pointer, or 0 if none found
; Registers changed: AX
FindOverlap:
        push    bp
        mov     bp, sp
        push    bx
        push    cx
        push    dx
        push    si
        push    di
        mov     si, enemies
        mov     di, MAX_ENT
.loop:
        cmp     si, [bp+6]              ; skip self
        je      .skip
        mov     al, [si+E_TYPE]
        cmp     al, T_GOOMBA
        je      .typeok
        cmp     al, T_KOOPA
        jne     .skip
.typeok:
        mov     cl, [si+E_STATE]
        mov     dx, 1
        shl     dx, cl                  ; test (1 << state) against state_mask
        test    dx, [bp+4]
        jz      .skip
        mov     bx, [bp+6]
        mov     ax, [si+E_X]
        sub     ax, [bx+E_X]
        jge     .xpos
        neg     ax
.xpos:
        cmp     ax, 12
        jge     .skip
        mov     ax, [si+E_Y]
        sub     ax, [bx+E_Y]
        jge     .ypos
        neg     ax
.ypos:
        cmp     ax, 12
        jge     .skip
        mov     ax, si
        jmp     .out
.skip:
        add     si, E_SIZE
        dec     di
        jnz     .loop
        xor     ax, ax
.out:
        pop     di
        pop     si
        pop     dx
        pop     cx
        pop     bx
        pop     bp
        ret     4

; Name: ShellKills
; Purpose: remove any walking enemy or stationary shell hit by a sliding
;          shell and award +500 points per kill
; Inputs: [bp+4]=sliding shell record ptr
; Outputs: removes hit entities and updates score
; Registers changed: none
ShellKills:
        push    bp
        mov     bp, sp
        push    ax
        push    bx
.again:
        push    word [bp+4]
        push    word MASK_KILLABLE
        call    FindOverlap
        cmp     ax, 0
        je      .out
        mov     bx, ax
        mov     byte [bx+E_TYPE], T_NONE
        push    word 500
        call    AddScore
        jmp     .again
.out:
        pop     bx
        pop     ax
        pop     bp
        ret     2

; Name: ResolveMario
; Purpose: test Mario against every active entity in enemies[]
; Inputs: enemies[], mario_x, mario_y
; Outputs: triggers stomps, kicks, power-ups, or damage via ResolveOne
; Registers changed: none
ResolveMario:
        pusha
        mov     si, enemies
        mov     cx, MAX_ENT
.next:
        cmp     byte [si+E_TYPE], T_NONE
        je      .skip
        cmp     byte [si+E_STATE], S_WAIT
        je      .skip
        cmp     byte [si+E_STATE], S_FLAT
        je      .skip
        push    si
        call    ResolveOne
.skip:
        add     si, E_SIZE
        dec     cx
        jnz     .next
        popa
        ret

; Name: ResolveOne
; Purpose: resolve overlap between Mario and a single entity record
; Inputs: [bp+4]=entity record ptr
; Outputs: updates Mario/entity states, score, and health
; Registers changed: none
ResolveOne:
        push    bp
        mov     bp, sp
        pusha
        mov     bx, [bp+4]
        cmp     word [game_state], ST_PLAY
        je      .playing
        jmp     .done
.playing:
        call    MarioHeight
        mov     si, ax
        mov     dx, [mario_y]
        sub     dx, si
        mov     ax, [mario_x]
        add     ax, 2
        push    ax                      ; Mario 12px-wide centered hitbox
        push    dx
        push    word 12
        push    si
        mov     ax, [bx+E_X]
        add     ax, 2
        push    ax                      ; Entity 12x16 centered hitbox
        mov     ax, [bx+E_Y]
        sub     ax, 16
        push    ax
        push    word 12
        push    word 16
        call    RectOverlap
        cmp     ax, 0
        je      .done
        cmp     byte [bx+E_TYPE], T_MUSH
        je      .mushroom
        cmp     byte [bx+E_STATE], S_SHELL
        je      .shell
        cmp     byte [bx+E_STATE], S_SLIDE
        jne     .walker
        cmp     byte [bx+E_GRACE], 0    ; ignore sliding shell right after kick
        jne     .done
.walker:
        cmp     word [mario_vy], 0      ; must be falling downward to stomp
        jle     .hurt
        mov     ax, [bx+E_Y]
        sub     ax, 8
        cmp     [mario_prev_y], ax      ; previous feet must be above enemy midpoint
        jg      .hurt
        push    bx
        call    StompEnemy
        jmp     .done
.hurt:
        call    HurtMario
        jmp     .done
.shell:
        cmp     byte [bx+E_GRACE], 0
        jne     .done
        push    word 400
        call    AddScore
        mov     byte [bx+E_STATE], S_SLIDE
        mov     byte [bx+E_GRACE], KICK_GRACE
        mov     byte [bx+E_DIR], 1      ; kick shell away from Mario
        mov     ax, [mario_x]
        mov     dx, [bx+E_X]
        cmp     ax, dx
        jl      .done
        mov     byte [bx+E_DIR], 0FFh
        jmp     .done
.mushroom:
        push    word 1000
        call    AddScore
        cmp     byte [hp], 2            ; cap HP at 2 (Super Mario)
        jae     .gone
        push    word 2
        call    SetHealth
.gone:
        mov     byte [bx+E_TYPE], T_NONE
.done:
        popa
        pop     bp
        ret     2

; Name: StompEnemy
; Purpose: bounce Mario upward, award chain points, and flatten Goomba
;          or turn Koopa/sliding shell into a stationary shell
; Inputs: [bp+4]=entity record ptr
; Outputs: updates entity state, mario_vy, and score
; Registers changed: none
StompEnemy:
        push    bp
        mov     bp, sp
        pusha
        mov     bx, [bp+4]
        call    AddChainPoints
        mov     word [mario_vy], STOMP_BOUNCE
        cmp     byte [keys+KEY_SPACE], 0
        je      .bounce
        mov     word [mario_vy], STOMP_BOUNCE_HI
.bounce:
        mov     byte [jump_active], 0
        mov     byte [on_ground], 0
        cmp     byte [bx+E_TYPE], T_GOOMBA
        jne     .koopa
        mov     byte [bx+E_STATE], S_FLAT
        mov     byte [bx+E_TIMER], FLAT_FRAMES
        jmp     .done
.koopa:
        mov     byte [bx+E_STATE], S_SHELL
        mov     byte [bx+E_GRACE], KICK_GRACE
.done:
        popa
        pop     bp
        ret     2

; Name: AddChainPoints
; Purpose: award consecutive stomp points from chain_pts or 1-UP at 11+
; Inputs: stomp_chain
; Outputs: updates score or lives, increments stomp_chain
; Registers changed: none
AddChainPoints:
        push    ax
        push    bx
        mov     bx, [stomp_chain]
        cmp     bx, 10                  ; 11th+ consecutive stomp grants 1-UP
        jae     .oneup
        shl     bx, 1
        push    word [chain_pts+bx]
        call    AddScore
        inc     word [stomp_chain]
        jmp     .out
.oneup:
        call    GiveLife
.out:
        pop     bx
        pop     ax
        ret

; Name: HurtMario
; Purpose: shrink Super Mario to Small with 2s blink, or kill Small Mario
; Inputs: invuln, hp
; Outputs: updates hp/form/invuln or switches to ST_DYING
; Registers changed: none
HurtMario:
        push    ax
        cmp     word [invuln], 0        ; ignore side contact while blinking
        jne     .out
        cmp     byte [hp], 2
        jb      .die
        push    word 1                  ; Super -> Small + 2-second invulnerability
        call    SetHealth
        mov     word [invuln], INVULN_FRAMES
        jmp     .out
.die:
        push    word 0                  ; enemy death triggers upward hop
        call    StartDying
.out:
        pop     ax
        ret

; Name: StartDying
; Purpose: transition game into ST_DYING with optional upward death hop
; Inputs: [bp+4]=0 for enemy/timeout hop, 1 for pit fall (no hop)
; Outputs: updates game_state, dying_timer, mario_vx, mario_vy, invuln
; Registers changed: none
StartDying:
        push    bp
        mov     bp, sp
        push    ax
        mov     word [game_state], ST_DYING
        mov     word [dying_timer], DEATH_FRAMES
        mov     word [mario_vx], 0
        mov     word [mario_vy], 0
        cmp     word [bp+4], 0          ; pit deaths skip upward hop
        jne     .pit
        mov     word [mario_vy], DEATH_HOP
.pit:
        mov     word [invuln], 0
        pop     ax
        pop     bp
        ret     2
