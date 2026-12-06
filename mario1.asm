; SUPER MARIO ENGINE - EL2003 COAL Project (Fall 2026)
; 16-bit x86 real mode | NASM .COM | VGA mode 13h | DOSBox
;
; Assemble : nasm -f bin mario.asm -o MARIO.COM   (or run build.bat)
; Run      : DOSBox -> MARIO.COM
;
; Stack convention:
;  - caller pushes args left-to-right
;  - callee cleans stack with RET n
;  - every proc saves/restores registers except AX when returning a value

        bits    16
        org     100h

        jmp     main

; Constants
SCREEN_W        equ 320
SCREEN_H        equ 200
TILE            equ 16
MAP_COLS        equ 60
MAP_ROWS        equ 12
MAP_SIZE        equ 720                 ; 60 x 12 map bytes
LEVEL_PIX       equ 960                 ; 60 * 16 px
MAX_CAM         equ 640                 ; 960 - 320
FB_PARAS        equ 4000                ; 64000 bytes / 16 = 4000 paragraphs
SKY_WORD        equ 2121h               ; two sky pixels (colour 33)
PAL_COUNT       equ 17
TILE_CHAR_COUNT equ 13

; tile IDs
TILE_SKY        equ 0
TILE_GROUND     equ 1
TILE_BRICK      equ 2
TILE_QCOIN      equ 3
TILE_QMUSH      equ 4
TILE_EMPTY      equ 5
TILE_STAIR      equ 10
TILE_COIN       equ 11
TILE_FLAG       equ 12

; sprite flags
FLAG_MIRROR     equ 1
FLAG_HALF       equ 2

; keyboard scan codes
KEY_ESC         equ 01h
KEY_P           equ 19h
KEY_ENTER       equ 1Ch
KEY_LSHIFT      equ 2Ah
KEY_SPACE       equ 39h
KEY_LEFT        equ 4Bh
KEY_RIGHT       equ 4Dh
KEY_UP          equ 48h
KEY_DOWN        equ 50h
KEY_F1          equ 3Bh                 ; debug: set time = 5
KEY_F2          equ 3Ch                 ; debug: set coins = 99
KEY_F3          equ 3Dh                 ; debug: make Mario super

; state IDs
ST_TITLE        equ 0
ST_PLAY         equ 1
ST_PAUSE        equ 2
ST_DYING        equ 3
ST_LIFELOST     equ 4
ST_WIN          equ 5
ST_COMPLETE     equ 6
ST_GAMEOVER     equ 7
ST_EXIT         equ 8

; movement & physics (8.8 fixed point)
ACCEL           equ 0020h
BRAKE           equ 0040h
FRICTION        equ 0010h
WALK_MAX        equ 0180h
RUN_MAX         equ 0280h
GRAVITY         equ 0040h
JUMP_START      equ 0FA80h              ; -5.5 in 8.8
JUMP_CUT        equ 0FE00h              ; -2.0 in 8.8
MAX_FALL        equ 0400h
STOMP_BOUNCE    equ 0FD00h              ; -3.0
STOMP_BOUNCE_HI equ 0FC00h              ; -4.0 if space still held
DEATH_HOP       equ 0FB20h
GOOMBA_SPEED    equ 0080h
KOOPA_SPEED     equ 00C0h
SHELL_SPEED     equ 0300h
MUSH_SPEED      equ 0100h

; frame timers (~27.3 fps)
INVULN_FRAMES   equ 54                  ; ~2 sec
FLAT_FRAMES     equ 27                  ; ~1 sec
DEATH_FRAMES    equ 40                  ; ~1.5 sec
LIFELOST_FRAMES equ 54                  ; ~2 sec
WIN_WALK_FRAMES equ 27                  ; ~1 sec
KICK_GRACE      equ 8
FLAG_BASE_Y     equ 144

; enemy struct offsets (16 bytes each)
E_TYPE          equ 0
E_STATE         equ 1
E_X             equ 2
E_Y             equ 4                   ; bottom y (feet)
E_ACC           equ 6                   ; subpixel accumulator
E_DIR           equ 7                   ; 1 = right, -1 (0FFh) = left
E_TIMER         equ 8
E_GRACE         equ 9
E_SIZE          equ 16
MAX_ENT         equ 12

T_NONE          equ 0
T_GOOMBA        equ 1
T_KOOPA         equ 2
T_MUSH          equ 3
S_WAIT          equ 0
S_WALK          equ 1
S_FLAT          equ 2
S_SHELL         equ 4
S_SLIDE         equ 5
MASK_WALKERS    equ 2                   ; bit 1 (S_WALK)
MASK_KILLABLE   equ 18                  ; bits 1 & 4 (S_WALK | S_SHELL)

; Helper macros for stack calls
%macro FILLRECT 5
        push    word %1
        push    word %2
        push    word %3
        push    word %4
        push    word %5
        call    FillRect
%endmacro
%macro PRINT 5
        push    word %1
        push    word %2
        push    word %3
        push    word %4
        push    word %5
        call    DrawText
%endmacro
%macro PRINTC 4
        push    word %1
        push    word %2
        push    word %3
        push    word %4
        call    DrawCentered
%endmacro
%macro NUMBER 4
        push    word %1
        push    word %2
        push    word %3
        push    word %4
        call    NumToText
%endmacro
%macro BOX 6
        push    word %1
        push    word %2
        push    word %3
        push    word %4
        push    word %5
        push    word %6
        call    DrawBox
%endmacro

; Entry Point & Main Loop

; Name: main
; Purpose: allocate frame buffer, hook keyboard/timer ISRs, set VGA
;          mode 13h, and run the main state loop until ST_EXIT
; Inputs: none
; Outputs: none (exits via Shutdown or no_memory)
; Registers changed: all (program entry)
main:
        mov     ax, cs
        mov     ds, ax
        mov     es, ax
        cld

        ; required: .COM gets all free RAM by default, shrink to 64KB first
        ; so DOS lets us allocate another segment for the back buffer
        mov     bx, 1000h
        mov     ah, 4Ah
        int     21h
        jnc     .memok
        jmp     no_memory
.memok:
        mov     bx, FB_PARAS
        mov     ah, 48h
        int     21h
        jc      no_memory
        mov     [fb_seg], ax

        call    ConvertGfx
        call    ConvertMap

        ; save old INT 09h and INT 08h vectors before replacing them
        mov     ax, 3509h
        int     21h
        mov     [old_int09], bx
        mov     [old_int09+2], es
        mov     ax, 3508h
        int     21h
        mov     [old_int08], bx
        mov     [old_int08+2], es

        mov     ax, cs
        mov     es, ax
        mov     dx, KeyboardISR
        mov     ax, 2509h
        int     21h
        mov     dx, TimerISR
        mov     ax, 2508h
        int     21h

        ; required: reprogram PIT channel 0 divisor to 43691 (~27.3 Hz)
        cli
        mov     al, 36h
        out     43h, al
        mov     ax, 43691
        out     40h, al
        mov     al, ah
        out     40h, al
        sti

        mov     ax, 13h                 ; 320x200 256-colour VGA
        int     10h
        call    SetPalette
        call    GetFont

        mov     word [game_state], ST_TITLE
        mov     ax, [tick_count]
        mov     [last_tick], ax

.frame:
        cmp     word [game_state], ST_EXIT
        je      .quit
        call    WaitForTick
        mov     bx, [game_state]
        shl     bx, 1
        call    word [state_table+bx]
        jmp     .frame
.quit:
        jmp     Shutdown

no_memory:
        mov     dx, s_nomem
        mov     ah, 09h
        int     21h
        mov     ax, 4C01h
        int     21h

; Name: Shutdown
; Purpose: restore original PIT frequency, INT 08h/09h vectors, text
;          mode, and return cleanly to DOS
; Inputs: old_int09, old_int08
; Outputs: none
; Registers changed: AX, DX, DS
Shutdown:
        cli
        mov     al, 36h                 ; required: reset timer back to 18.2 Hz
        out     43h, al
        xor     al, al
        out     40h, al
        out     40h, al

        push    ds
        lds     dx, [old_int09]
        mov     ax, 2509h
        int     21h
        pop     ds

        push    ds
        lds     dx, [old_int08]
        mov     ax, 2508h
        int     21h
        pop     ds
        sti

        mov     ax, 3                   ; back to 80x25 text mode
        int     10h
        mov     ax, 4C00h
        int     21h

; Graphics & Text Primitives

; Name: SetPalette
; Purpose: load custom RGB values from pal_table into VGA DAC registers
; Inputs: pal_table
; Outputs: updates VGA palette via INT 10h
; Registers changed: none
SetPalette:
        pusha
        mov     si, pal_table
.next:
        mov     bl, [si]
        cmp     bl, 0FFh
        je      .done
        xor     bh, bh
        mov     dh, [si+1]
        mov     ch, [si+2]
        mov     cl, [si+3]
        mov     ax, 1010h
        int     10h
        add     si, 4
        jmp     .next
.done:
        popa
        ret

; Name: GetFont
; Purpose: query BIOS for the segment:offset of its 8x8 bitmap font
; Inputs: none
; Outputs: sets font_off and font_seg
; Registers changed: none
GetFont:
        pusha
        push    es
        mov     ax, 1130h
        mov     bh, 3
        int     10h
        mov     [font_off], bp
        mov     [font_seg], es
        pop     es
        popa
        ret

; Name: PutPixel
; Purpose: plot one clipped pixel into the off-screen frame buffer
; Inputs: [bp+8] = x, [bp+6] = y, [bp+4] = colour
; Outputs: writes byte to [fb_seg]:(y*320+x)
; Registers changed: none
PutPixel:
        push    bp
        mov     bp, sp
        push    ax
        push    bx
        push    di
        push    es
        mov     ax, [bp+8]
        cmp     ax, 0
        jl      .done
        cmp     ax, SCREEN_W
        jge     .done
        mov     bx, [bp+6]
        cmp     bx, 0
        jl      .done
        cmp     bx, SCREEN_H
        jge     .done
        mov     di, bx
        shl     di, 8                   ; y * 256
        shl     bx, 6                   ; y * 64
        add     di, bx                  ; y * 320
        add     di, ax
        mov     es, [fb_seg]
        mov     al, [bp+4]
        mov     [es:di], al
.done:
        pop     es
        pop     di
        pop     bx
        pop     ax
        pop     bp
        ret     6

; Name: FillRect
; Purpose: draw a solid clipped rectangle into the frame buffer
; Inputs: [bp+12]=x, [bp+10]=y, [bp+8]=w, [bp+6]=h, [bp+4]=colour
; Outputs: updates frame buffer memory
; Registers changed: none
FillRect:
        push    bp
        mov     bp, sp
        pusha
        push    es
        mov     es, [fb_seg]
        mov     dx, [bp+6]
        mov     bx, [bp+10]
.row:
        cmp     dx, 0
        jle     .done
        cmp     bx, 0
        jl      .nextrow
        cmp     bx, SCREEN_H
        jge     .done
        mov     ax, [bp+12]
        mov     cx, ax
        add     cx, [bp+8]
        cmp     ax, 0
        jge     .leftok
        xor     ax, ax
.leftok:
        cmp     cx, SCREEN_W
        jle     .rightok
        mov     cx, SCREEN_W
.rightok:
        sub     cx, ax
        jle     .nextrow
        mov     di, bx
        shl     di, 8
        push    bx
        shl     bx, 6
        add     di, bx
        pop     bx
        add     di, ax
        mov     al, [bp+4]
        rep     stosb
.nextrow:
        inc     bx
        dec     dx
        jmp     .row
.done:
        pop     es
        popa
        pop     bp
        ret     10

; Name: DrawBox
; Purpose: draw a filled rectangle with a 3-pixel outer border
; Inputs: [bp+14]=x, [bp+12]=y, [bp+10]=w, [bp+8]=h,
;         [bp+6]=border colour, [bp+4]=fill colour
; Outputs: updates frame buffer
; Registers changed: none
DrawBox:
        push    bp
        mov     bp, sp
        push    ax
        push    word [bp+14]
        push    word [bp+12]
        push    word [bp+10]
        push    word [bp+8]
        push    word [bp+6]
        call    FillRect
        mov     ax, [bp+14]
        add     ax, 3
        push    ax
        mov     ax, [bp+12]
        add     ax, 3
        push    ax
        mov     ax, [bp+10]
        sub     ax, 6
        push    ax
        mov     ax, [bp+8]
        sub     ax, 6
        push    ax
        push    word [bp+4]
        call    FillRect
        pop     ax
        pop     bp
        ret     12

; Name: DrawChar
; Purpose: render one scaled 8x8 BIOS font character to frame buffer
; Inputs: [bp+12]=x, [bp+10]=y, [bp+8]=char, [bp+6]=colour, [bp+4]=scale
; Outputs: updates frame buffer
; Registers changed: none
DrawChar:
        push    bp
        mov     bp, sp
        pusha
        push    es
        push    ds
        mov     ax, [bp+8]
        and     ax, 7Fh
        shl     ax, 3
        mov     si, [font_off]
        add     si, ax
        mov     dx, [font_seg]
        mov     ax, ds
        mov     es, ax
        mov     di, glyph_buf
        mov     ds, dx                  ; copy 8 glyph bytes from BIOS ROM
        mov     cx, 4
        rep     movsw
        pop     ds

        mov     di, [bp+10]
        xor     bx, bx
.rowloop:
        mov     dl, [glyph_buf+bx]
        mov     si, [bp+12]
        mov     cx, 8
.colloop:
        test    dl, 80h
        jz      .blank
        push    si
        push    di
        push    word [bp+4]
        push    word [bp+4]
        push    word [bp+6]
        call    FillRect
.blank:
        shl     dl, 1
        add     si, [bp+4]
        dec     cx
        jnz     .colloop
        add     di, [bp+4]
        inc     bx
        cmp     bx, 8
        jb      .rowloop
        pop     es
        popa
        pop     bp
        ret     10

; Name: DrawText
; Purpose: draw a null-terminated ASCII string at (x, y)
; Inputs: [bp+12]=x, [bp+10]=y, [bp+8]=str ptr, [bp+6]=colour, [bp+4]=scale
; Outputs: updates frame buffer
; Registers changed: none
DrawText:
        push    bp
        mov     bp, sp
        pusha
        mov     si, [bp+8]
        mov     di, [bp+12]
.next:
        mov     al, [si]
        cmp     al, 0
        je      .done
        xor     ah, ah
        push    di
        push    word [bp+10]
        push    ax
        push    word [bp+6]
        push    word [bp+4]
        call    DrawChar
        mov     ax, [bp+4]
        shl     ax, 3
        add     di, ax
        inc     si
        jmp     .next
.done:
        popa
        pop     bp
        ret     10

; Name: DrawCentered
; Purpose: horizontally centre a null-terminated string on screen
; Inputs: [bp+10]=y, [bp+8]=str ptr, [bp+6]=colour, [bp+4]=scale
; Outputs: updates frame buffer
; Registers changed: none
DrawCentered:
        push    bp
        mov     bp, sp
        pusha
        mov     si, [bp+8]
        xor     cx, cx
.len:
        cmp     byte [si], 0
        je      .got
        inc     si
        inc     cx
        jmp     .len
.got:
        mov     ax, cx
        shl     ax, 3
        mul     word [bp+4]
        mov     bx, SCREEN_W
        sub     bx, ax
        shr     bx, 1
        push    bx
        push    word [bp+10]
        push    word [bp+8]
        push    word [bp+6]
        push    word [bp+4]
        call    DrawText
        popa
        pop     bp
        ret     8

; Name: NumToText
; Purpose: convert a 32-bit unsigned integer into zero-padded ASCII digits
; Inputs: [bp+10]=low word, [bp+8]=high word, [bp+6]=digit count,
;         [bp+4]=dest buffer ptr
; Outputs: writes null-terminated ASCII string to [bp+4]
; Registers changed: none
NumToText:
        push    bp
        mov     bp, sp
        pusha
        mov     si, [bp+8]
        mov     di, [bp+10]
        mov     cx, [bp+6]
        mov     bx, 10
.divide:
        mov     ax, si
        xor     dx, dx
        div     bx
        mov     si, ax
        mov     ax, di
        div     bx
        mov     di, ax
        push    dx                      ; push digits in reverse order
        dec     cx
        jnz     .divide
        mov     bx, [bp+4]
        mov     cx, [bp+6]
.store:
        pop     ax
        add     al, '0'
        mov     [bx], al
        inc     bx
        dec     cx
        jnz     .store
        mov     byte [bx], 0
        popa
        pop     bp
        ret     8

; Name: ConvertGfx
; Purpose: convert ASCII sprite grids into VGA palette indices at boot
; Inputs: gfx_start..gfx_end, pal_chars, pal_vals
; Outputs: overwrites gfx_start..gfx_end in-place with colour bytes
; Registers changed: none
ConvertGfx:
        pusha
        mov     si, gfx_start
        mov     bp, GFX_BYTES
.next:
        mov     al, [si]
        mov     di, pal_chars
        mov     cx, PAL_COUNT
        repne   scasb
        jne     .unknown
        mov     bx, PAL_COUNT-1
        sub     bx, cx
        mov     al, [pal_vals+bx]
        jmp     .store
.unknown:
        xor     al, al
.store:
        mov     [si], al
        inc     si
        dec     bp
        jnz     .next
        popa
        ret

; Name: ConvertMap
; Purpose: translate level_text ASCII characters into numeric tile IDs
; Inputs: level_text, tile_chars
; Outputs: fills map_orig[0..MAP_SIZE-1]
; Registers changed: none
ConvertMap:
        pusha
        mov     si, level_text
        mov     bx, map_orig
        mov     bp, MAP_SIZE
.next:
        mov     al, [si]
        mov     di, tile_chars
        mov     cx, TILE_CHAR_COUNT
        repne   scasb
        jne     .sky
        mov     ax, TILE_CHAR_COUNT-1
        sub     ax, cx
        jmp     .store
.sky:
        xor     ax, ax
.store:
        mov     [bx], al
        inc     si
        inc     bx
        dec     bp
        jnz     .next
        popa
        ret

; Name: ClearFrame
; Purpose: fill the entire 64,000-byte back buffer with sky colour
; Inputs: fb_seg
; Outputs: clears [fb_seg]:0000..F9FF
; Registers changed: none
ClearFrame:
        push    ax
        push    cx
        push    di
        push    es
        mov     es, [fb_seg]
        xor     di, di
        mov     cx, 32000
        mov     ax, SKY_WORD
        cld
        rep     stosw
        pop     es
        pop     di
        pop     cx
        pop     ax
        ret

; Name: FlipScreen
; Purpose: copy the off-screen frame buffer to VGA video RAM (0A000h)
; Inputs: fb_seg
; Outputs: updates VGA memory 0A000h:0000..F9FF
; Registers changed: none
FlipScreen:
        push    ax
        push    cx
        push    si
        push    di
        push    ds
        push    es
        mov     ax, [fb_seg]
        mov     ds, ax
        mov     ax, 0A000h
        mov     es, ax
        xor     si, si
        xor     di, di
        mov     cx, 32000
        cld
        rep     movsw
        pop     es
        pop     ds
        pop     di
        pop     si
        pop     cx
        pop     ax
        ret

; Name: DrawSprite
; Purpose: draw a 16x16 clipped sprite with transparency, optional H-flip,
;          and checkerboard half-transparency
; Inputs: [bp+10]=x, [bp+8]=y, [bp+6]=bitmap ptr, [bp+4]=flags
; Outputs: updates frame buffer
; Registers changed: none
DrawSprite:
        push    bp
        mov     bp, sp
        pusha
        push    es
        mov     es, [fb_seg]
        mov     si, [bp+6]
        mov     bx, [bp+8]
        mov     dx, 16
.row:
        cmp     bx, 0
        jl      .nextrow
        cmp     bx, SCREEN_H
        jge     .done
        xor     cx, cx
.col:
        mov     di, cx
        test    word [bp+4], FLAG_MIRROR
        jz      .normal
        mov     di, 15
        sub     di, cx
.normal:
        add     di, si
        mov     al, [di]
        cmp     al, 0                   ; colour 0 = transparent
        je      .nextcol
        mov     di, [bp+10]
        add     di, cx
        cmp     di, 0
        jl      .nextcol
        cmp     di, SCREEN_W
        jge     .nextcol
        test    word [bp+4], FLAG_HALF
        jz      .plot
        push    ax
        mov     ax, di
        add     ax, bx
        test    al, 1
        pop     ax
        jnz     .nextcol
.plot:
        push    bx
        push    ax
        mov     ax, bx
        shl     ax, 8
        shl     bx, 6
        add     ax, bx
        add     di, ax
        pop     ax
        pop     bx
        mov     [es:di], al
.nextcol:
        inc     cx
        cmp     cx, 16
        jb      .col
.nextrow:
        add     si, 16
        inc     bx
        dec     dx
        jnz     .row
.done:
        pop     es
        popa
        pop     bp
        ret     8
; Name: UpdateClock
; Purpose: decrement time_left once per real second (27.3 ticks) and
;          tick down invulnerability blink timer
; Inputs: tick_elapsed, clock_acc, time_left, invuln
; Outputs: updates clock_acc, time_left, invuln
; Registers changed: none
UpdateClock:
        push    ax
        push    dx
        mov     ax, [tick_elapsed]
        cmp     ax, 4
        jbe     .ok
        mov     ax, 4
.ok:
        mov     dx, 10
        mul     dx
        add     [clock_acc], ax
        cmp     word [clock_acc], 273
        jb      .inv
        sub     word [clock_acc], 273
        dec     word [time_left]
.inv:
        cmp     word [invuln], 0
        je      .out
        dec     word [invuln]
.out:
        pop     dx
        pop     ax
        ret

; Name: CheckEnd
; Purpose: check pit fall, clock expiration, or flag pole contact
; Inputs: mario_y, time_left, flag_hit
; Outputs: triggers StartDying or StartWin if condition met
; Registers changed: none
CheckEnd:
        pusha
        call    MarioHeight
        mov     bx, [mario_y]
        sub     bx, ax
        cmp     bx, 192
        jl      .time
        push    word 1
        call    StartDying
        jmp     .out
.time:
        cmp     word [time_left], 0
        jg      .flag
        push    word 0
        call    StartDying
        jmp     .out
.flag:
        cmp     byte [flag_hit], 0
        je      .out
        call    StartWin
.out:
        popa
        ret

; Name: StartWin
; Purpose: award flag pole height points, snap Mario to pole, and enter
;          ST_WIN sequence
; Inputs: mario_y, flag_col, time_left
; Outputs: updates score, game_state, mario_x, time_saved
; Registers changed: none
StartWin:
        pusha
        mov     word [game_state], ST_WIN
        mov     ax, [mario_y]
        dec     ax
        shr     ax, 4
        mov     bx, 5000
        cmp     ax, 3
        jbe     .award
        mov     bx, 2000
        cmp     ax, 4
        je      .award
        mov     bx, 800
        cmp     ax, 5
        je      .award
        mov     bx, 400
        cmp     ax, 7
        jbe     .award
        mov     bx, 100
.award:
        push    bx
        call    AddScore
        mov     ax, [flag_col]
        shl     ax, 4
        mov     [mario_x], ax
        mov     word [mario_vx], 0
        mov     word [mario_vy], 0
        mov     byte [on_ground], 0
        mov     word [win_timer], 0
        mov     byte [win_phase], 0
        mov     ax, [time_left]
        mov     [time_saved], ax
        call    FlushHits
        popa
        ret

; Name: UpdateCamera
; Purpose: scroll camera_x forward when Mario passes screen x=160, clamp
;          at MAX_CAM, and block Mario at the left screen edge
; Inputs: mario_x, camera_x
; Outputs: updates camera_x and clamps mario_x
; Registers changed: none
UpdateCamera:
        push    ax
        mov     ax, [mario_x]
        cmp     ax, 944
        jle     .rightok
        mov     ax, 944
        mov     [mario_x], ax
        mov     word [mario_vx], 0
.rightok:
        sub     ax, [camera_x]
        cmp     ax, 160
        jle     .leftwall
        mov     ax, [mario_x]
        sub     ax, 160
        cmp     ax, MAX_CAM
        jle     .limited
        mov     ax, MAX_CAM
.limited:
        cmp     ax, [camera_x]
        jle     .leftwall
        mov     [camera_x], ax
.leftwall:
        mov     ax, [mario_x]
        cmp     ax, [camera_x]
        jge     .out
        mov     ax, [camera_x]
        mov     [mario_x], ax
        mov     word [mario_vx], 0
        mov     byte [mario_xf], 0
.out:
        pop     ax
        ret

; Name: DebugKeys
; Purpose: check F1 (time=5), F2 (coins=99), and F3 (Super Mario) keys
; Inputs: keyhit[]
; Outputs: updates time_left, coins, or Mario HP
; Registers changed: none
DebugKeys:
        push    ax
        push    word KEY_F1
        call    ConsumeKey
        cmp     al, 0
        je      .f2
        mov     word [time_left], 5
.f2:
        push    word KEY_F2
        call    ConsumeKey
        cmp     al, 0
        je      .f3
        mov     word [coins], 99
.f3:
        push    word KEY_F3
        call    ConsumeKey
        cmp     al, 0
        je      .out
        push    word 2
        call    SetHealth
.out:
        pop     ax
        ret

; Level & Game Reset

; Name: ResetLevel
; Purpose: restore map_work, enemies, hero position/form, clock, and
;          camera while keeping score, coins, and lives
; Inputs: map_orig, enemy_init
; Outputs: resets level state variables
; Registers changed: none
ResetLevel:
        pusha
        push    es
        mov     ax, ds
        mov     es, ax
        cld
        mov     si, map_orig
        mov     di, map_work
        mov     cx, MAP_SIZE/2
        rep     movsw
        mov     si, enemy_init
        mov     di, enemies
        mov     cx, (MAX_ENT*E_SIZE)/2
        rep     movsw
        mov     word [mario_x], 32
        mov     byte [mario_xf], 0
        mov     word [mario_y], 160
        mov     byte [mario_yf], 0
        mov     word [mario_vx], 0
        mov     word [mario_vy], 0
        mov     word [mario_prev_y], 160
        mov     byte [on_ground], 1
        mov     byte [facing], 0
        mov     byte [jump_prev], 0
        mov     byte [jump_active], 0
        mov     byte [hp], 1
        mov     byte [form], 0
        mov     word [invuln], 0
        mov     word [stomp_chain], 0
        mov     byte [flag_hit], 0
        mov     byte [mario_hidden], 0
        mov     word [camera_x], 0
        mov     word [time_left], 300
        mov     word [clock_acc], 0
        mov     word [frame_cnt], 0
        pop     es
        popa
        ret

; Name: NewGame
; Purpose: reset score, coins, and lives to 3, initialize level, and
;          switch state to ST_PLAY
; Inputs: none
; Outputs: initializes new game session
; Registers changed: none
NewGame:
        mov     word [score_lo], 0
        mov     word [score_hi], 0
        mov     word [coins], 0
        mov     word [lives], 3
        call    ResetLevel
        mov     word [game_state], ST_PLAY
        call    FlushHits
        ret

; World & Screen Rendering

; Name: DrawEntities
; Purpose: draw all visible active Goombas, Koopas, shells, and mushrooms
; Inputs: enemies[], camera_x, frame_cnt
; Outputs: updates frame buffer
; Registers changed: none
DrawEntities:
        pusha
        mov     si, enemies
        mov     cx, MAX_ENT
.next:
        cmp     byte [si+E_TYPE], T_NONE
        je      .skip
        cmp     byte [si+E_STATE], S_WAIT
        je      .skip
        mov     di, [si+E_X]
        sub     di, [camera_x]
        cmp     di, -16
        jle     .skip
        cmp     di, SCREEN_W
        jge     .skip
        xor     dx, dx
        mov     al, [si+E_TYPE]
        cmp     al, T_GOOMBA
        je      .goomba
        cmp     al, T_MUSH
        je      .mush
        mov     bx, gfx_koopa
        cmp     byte [si+E_STATE], S_SHELL
        jb      .koopadir
        mov     bx, gfx_shell
        jmp     .draw
.koopadir:
        cmp     byte [si+E_DIR], 0
        jl      .draw
        mov     dx, FLAG_MIRROR
        jmp     .draw
.goomba:
        mov     bx, gfx_goomba_flat
        cmp     byte [si+E_STATE], S_FLAT
        je      .draw
        mov     bx, gfx_goomba
        test    word [frame_cnt], 4
        jz      .draw
        mov     dx, FLAG_MIRROR
        jmp     .draw
.mush:
        mov     bx, gfx_mushroom
.draw:
        mov     ax, [si+E_Y]
        sub     ax, 16
        push    di
        push    ax
        push    bx
        push    dx
        call    DrawSprite
.skip:
        add     si, E_SIZE
        dec     cx
        jnz     .next
        popa
        ret

; Name: DrawMario
; Purpose: draw Small or Super Mario sprite based on pose, facing, and
;          invulnerability blink state
; Inputs: mario_x, mario_y, camera_x, form, facing, invuln, on_ground
; Outputs: updates frame buffer
; Registers changed: none
DrawMario:
        pusha
        cmp     byte [mario_hidden], 0
        je      .shown
        jmp     .done
.shown:
        cmp     word [invuln], 0
        je      .visible
        test    word [invuln], 2
        jnz     .done
.visible:
        xor     dx, dx
        cmp     byte [facing], 0
        je      .noflip
        mov     dx, FLAG_MIRROR
.noflip:
        xor     bx, bx
        cmp     word [game_state], ST_DYING
        je      .jump
        cmp     byte [on_ground], 0
        je      .jump
        cmp     word [mario_vx], 0
        je      .pose
        test    word [frame_cnt], 4
        jz      .pose
        mov     bx, 2
        jmp     .pose
.jump:
        mov     bx, 4
.pose:
        mov     si, [mario_x]
        sub     si, [camera_x]
        mov     di, [mario_y]
        cmp     byte [form], 1
        je      .super
        sub     di, 16
        push    si
        push    di
        push    word [small_pose+bx]
        push    dx
        call    DrawSprite
        jmp     .done
.super:
        sub     di, 32
        push    si
        push    di
        push    word gfx_super_top
        push    dx
        call    DrawSprite
        add     di, 16
        push    si
        push    di
        push    word [super_pose+bx]
        push    dx
        call    DrawSprite
.done:
        popa
        ret

; Name: DrawHUD
; Purpose: draw top 16-pixel status bar with SCORE, COINS, WORLD, TIME,
;          LIVES, and HP hearts
; Inputs: score_lo/hi, coins, time_left, lives, hp, frame_cnt
; Outputs: updates top 16 rows of frame buffer
; Registers changed: none
DrawHUD:
        pusha
        FILLRECT 0, 0, SCREEN_W, 16, 0
        PRINT   4,   0, s_score,  14, 1
        PRINT   68,  0, s_coins,  14, 1
        PRINT   124, 0, s_world,  14, 1
        PRINT   180, 0, s_time,   14, 1
        PRINT   228, 0, s_lives,  14, 1
        PRINT   272, 0, s_health, 14, 1
        NUMBER  [score_lo], [score_hi], 6, numbuf
        PRINT   4, 8, numbuf, 15, 1
        mov     byte [numbuf], 'x'
        NUMBER  [coins], 0, 2, numbuf+1
        PRINT   68, 8, numbuf, 15, 1
        PRINT   124, 8, s_worldval, 15, 1
        NUMBER  [time_left], 0, 3, numbuf
        mov     ax, 15
        cmp     word [time_left], 100
        jae     .drawtime
        test    word [frame_cnt], 8     ; blink red when time < 100
        jz      .drawtime
        mov     ax, 12
.drawtime:
        PRINT   180, 8, numbuf, ax, 1
        mov     byte [numbuf], 'x'
        NUMBER  [lives], 0, 2, numbuf+1
        PRINT   228, 8, numbuf, 15, 1
        mov     ax, 8
        cmp     byte [hp], 1
        jb      .h1
        mov     ax, 12
.h1:
        push    word 276
        push    word 8
        push    word 3
        push    ax
        push    word 1
        call    DrawChar
        mov     ax, 8
        cmp     byte [hp], 2
        jb      .h2
        mov     ax, 12
.h2:
        push    word 290
        push    word 8
        push    word 3
        push    ax
        push    word 1
        call    DrawChar
        popa
        ret

; Name: DrawGameFrame
; Purpose: render a full gameplay frame into the off-screen buffer
; Inputs: game state, map_work, enemies[], Mario variables
; Outputs: updates frame buffer
; Registers changed: none
DrawGameFrame:
        pusha
        call    ClearFrame
        call    DrawMap
        call    DrawEntities
        call    DrawMario
        call    DrawHUD
        FILLRECT 0, 192, SCREEN_W, 8, 0
        popa
        ret

; Name: DrawTitle
; Purpose: render the bordered Title screen and START/EXIT menu
; Inputs: menu_sel
; Outputs: updates frame buffer
; Registers changed: none
DrawTitle:
        pusha
        call    ClearFrame
        xor     bx, bx
.hor:
        mov     ax, bx
        shl     ax, 4
        push    word TILE_STAIR
        push    ax
        push    word 0
        call    DrawTile
        push    word TILE_STAIR
        push    ax
        push    word 176
        call    DrawTile
        inc     bx
        cmp     bx, 20
        jb      .hor
        mov     bx, 1
.ver:
        mov     ax, bx
        shl     ax, 4
        push    word TILE_STAIR
        push    word 0
        push    ax
        call    DrawTile
        push    word TILE_STAIR
        push    word 304
        push    ax
        call    DrawTile
        inc     bx
        cmp     bx, 11
        jb      .ver
        mov     bx, 1
.ground:
        mov     ax, bx
        shl     ax, 4
        push    word TILE_GROUND
        push    ax
        push    word 160
        call    DrawTile
        inc     bx
        cmp     bx, 19
        jb      .ground
        push    word 24
        push    word 144
        push    word gfx_mario_stand
        push    word 0
        call    DrawSprite
        push    word 272
        push    word 144
        push    word gfx_koopa
        push    word 0
        call    DrawSprite
        PRINTC  28, s_title1, 12, 3
        PRINTC  62, s_title2, 15, 2
        BOX     104, 88, 112, 52, 15, 0
        mov     ax, 14
        mov     dx, 15
        mov     cx, 98
        cmp     byte [menu_sel], 0
        je      .colours
        mov     ax, 15
        mov     dx, 14
        mov     cx, 118
.colours:
        push    word 132
        push    word 98
        push    word s_start
        push    ax
        push    word 1
        call    DrawText
        push    word 132
        push    word 118
        push    word s_exit
        push    dx
        push    word 1
        call    DrawText
        push    word 116
        push    cx
        push    word '>'
        push    word 14
        push    word 1
        call    DrawChar
        PRINTC  164, s_team, 15, 1
        popa
        ret

; Name: DrawPauseOverlay
; Purpose: draw PAUSED message box over the frozen gameplay frame
; Inputs: none
; Outputs: updates frame buffer
; Registers changed: none
DrawPauseOverlay:
        pusha
        BOX     80, 60, 160, 56, 15, 0
        PRINTC  68, s_paused, 14, 2
        PRINTC  94, s_resume, 15, 1
        popa
        ret

; Name: DrawLifeLost
; Purpose: draw the WORLD 1-1 / lives remaining screen
; Inputs: lives
; Outputs: updates frame buffer
; Registers changed: none
DrawLifeLost:
        pusha
        FILLRECT 0, 0, SCREEN_W, SCREEN_H, 0
        PRINTC  36, s_worldbig, 15, 3
        push    word 96
        push    word 98
        push    word gfx_mario_stand
        push    word 0
        call    DrawSprite
        mov     byte [numbuf], 'x'
        mov     byte [numbuf+1], ' '
        NUMBER  [lives], 0, 1, numbuf+2
        PRINT   140, 96, numbuf, 15, 3
        PRINTC  150, s_liveslft, 14, 2
        popa
        ret

; Name: DrawGameOver
; Purpose: draw the Game Over screen with final score, coins, and time
; Inputs: score_lo/hi, coins, time_left
; Outputs: updates frame buffer
; Registers changed: none
DrawGameOver:
        pusha
        FILLRECT 0, 0, SCREEN_W, SCREEN_H, 0
        BOX     40, 30, 240, 140, 4, 0
        PRINTC  58, s_gameover, 12, 3
        PRINT   72, 104, s_final, 15, 1
        NUMBER  [score_lo], [score_hi], 6, numbuf
        PRINT   176, 104, numbuf, 15, 1
        PRINT   72, 124, s_coinslab, 14, 1
        NUMBER  [coins], 0, 2, numbuf
        PRINT   128, 124, numbuf, 14, 1
        PRINT   168, 124, s_timelab, 14, 1
        NUMBER  [time_left], 0, 3, numbuf
        PRINT   216, 124, numbuf, 14, 1
        PRINTC  148, s_entertitle, 10, 1
        popa
        ret

; Name: DrawComplete
; Purpose: draw Level Complete screen with score, coins, and time bonus
; Inputs: score_before_lo/hi, coins, time_saved, bonus_val, score_lo/hi
; Outputs: updates frame buffer
; Registers changed: none
DrawComplete:
        pusha
        FILLRECT 0, 0, SCREEN_W, SCREEN_H, 0
        BOX     30, 20, 260, 160, 14, 1
        PRINTC  34, s_lvlcomp, 14, 2
        PRINT   56, 72, s_score2, 15, 1
        NUMBER  [score_before_lo], [score_before_hi], 6, numbuf
        PRINT   176, 72, numbuf, 15, 1
        PRINT   56, 88, s_coins2, 15, 1
        mov     byte [numbuf], 'x'
        NUMBER  [coins], 0, 2, numbuf+1
        PRINT   176, 88, numbuf, 15, 1
        PRINT   56, 104, s_timeleft, 15, 1
        NUMBER  [time_saved], 0, 3, numbuf
        PRINT   176, 104, numbuf, 15, 1
        PRINT   212, 104, s_x50, 15, 1
        PRINT   56, 120, s_timebonus, 15, 1
        mov     byte [numbuf], '+'
        NUMBER  [bonus_val], 0, 5, numbuf+1
        PRINT   176, 120, numbuf, 15, 1
        PRINT   56, 136, s_finalscore, 14, 1
        NUMBER  [score_lo], [score_hi], 6, numbuf
        PRINT   176, 136, numbuf, 14, 1
        PRINTC  158, s_cont, 10, 1
        popa
        ret

; State Machine Handlers

; Name: StateNone
; Purpose: no-op handler for ST_EXIT table entry
; Inputs: none
; Outputs: none
; Registers changed: none
StateNone:
        ret

; Name: StateTitle
; Purpose: handle Up/Down selection, Enter, and Esc on the Title screen
; Inputs: keyhit[], menu_sel
; Outputs: updates menu_sel, game_state, or starts NewGame
; Registers changed: none
StateTitle:
        pusha
        push    word KEY_UP
        call    ConsumeKey
        cmp     al, 0
        je      .noup
        mov     byte [menu_sel], 0
.noup:
        push    word KEY_DOWN
        call    ConsumeKey
        cmp     al, 0
        je      .nodown
        mov     byte [menu_sel], 1
.nodown:
        push    word KEY_ESC
        call    ConsumeKey
        cmp     al, 0
        jne     .exit
        push    word KEY_ENTER
        call    ConsumeKey
        cmp     al, 0
        je      .draw
        cmp     byte [menu_sel], 0
        jne     .exit
        call    NewGame
        jmp     .out
.exit:
        mov     word [game_state], ST_EXIT
        jmp     .out
.draw:
        call    DrawTitle
        call    FlipScreen
.out:
        popa
        ret

; Name: StatePlaying
; Purpose: run one full gameplay frame (input, physics, AI, collisions,
;          clock, end checks, camera, and rendering)
; Inputs: keyhit[], game variables
; Outputs: updates all active game state and VGA screen
; Registers changed: none
StatePlaying:
        pusha
        push    word KEY_P
        call    ConsumeKey
        cmp     al, 0
        je      .noP
        mov     word [game_state], ST_PAUSE
        call    DrawPauseOverlay
        call    FlipScreen
        jmp     .out
.noP:
        push    word KEY_ESC
        call    ConsumeKey
        cmp     al, 0
        je      .play
        mov     word [game_state], ST_TITLE
        call    FlushHits
        jmp     .out
.play:
        call    DebugKeys
        inc     word [frame_cnt]
        call    UpdateMario
        call    UpdateEnemies
        call    MarioTouchTiles
        call    ResolveMario
        call    UpdateClock
        call    CheckEnd
        call    UpdateCamera
        call    DrawGameFrame
        call    FlipScreen
.out:
        popa
        ret

; Name: StatePaused
; Purpose: hold frozen frame until P resumes play or Esc exits to title
; Inputs: keyhit[]
; Outputs: updates game_state
; Registers changed: none
StatePaused:
        pusha
        push    word KEY_P
        call    ConsumeKey
        cmp     al, 0
        je      .noP
        mov     word [game_state], ST_PLAY
        jmp     .out
.noP:
        push    word KEY_ESC
        call    ConsumeKey
        cmp     al, 0
        je      .out
        mov     word [game_state], ST_TITLE
        call    FlushHits
.out:
        popa
        ret

; Name: StateDying
; Purpose: animate Mario falling off-screen, then decrement lives and
;          switch to ST_LIFELOST or ST_GAMEOVER
; Inputs: dying_timer, mario_vy, lives
; Outputs: updates mario_y, lives, game_state
; Registers changed: none
StateDying:
        pusha
        mov     ax, [mario_vy]
        add     ax, GRAVITY
        cmp     ax, MAX_FALL
        jle     .store
        mov     ax, MAX_FALL
.store:
        mov     [mario_vy], ax
        call    MarioStepY
        call    DrawGameFrame
        call    FlipScreen
        dec     word [dying_timer]
        jnz     .out
        dec     word [lives]
        cmp     word [lives], 0
        je      .gameover
        mov     word [game_state], ST_LIFELOST
        mov     word [lifelost_timer], LIFELOST_FRAMES
        jmp     .out
.gameover:
        mov     word [game_state], ST_GAMEOVER
        call    FlushHits
.out:
        popa
        ret

; Name: StateLifeLost
; Purpose: show Life Lost screen for ~2 seconds, then reset level
; Inputs: lifelost_timer
; Outputs: updates lifelost_timer, game_state, and resets level
; Registers changed: none
StateLifeLost:
        pusha
        call    DrawLifeLost
        call    FlipScreen
        dec     word [lifelost_timer]
        jnz     .out
        call    ResetLevel
        mov     word [game_state], ST_PLAY
        call    FlushHits
.out:
        popa
        ret

; Name: StateWin
; Purpose: slide Mario down flag pole, walk into castle, calculate time
;          bonus, and switch to ST_COMPLETE
; Inputs: win_phase, win_timer, mario_y, time_saved
; Outputs: updates score, mario_y, mario_hidden, game_state
; Registers changed: none
StateWin:
        pusha
        cmp     byte [win_phase], 0
        jne     .walk
        add     word [mario_y], 2
        cmp     word [mario_y], FLAG_BASE_Y
        jl      .draw
        mov     word [mario_y], FLAG_BASE_Y
        mov     byte [win_phase], 1
        mov     byte [mario_hidden], 1
        mov     word [win_timer], WIN_WALK_FRAMES
        jmp     .draw
.walk:
        dec     word [win_timer]
        jnz     .draw
        mov     ax, [score_lo]
        mov     [score_before_lo], ax
        mov     ax, [score_hi]
        mov     [score_before_hi], ax
        mov     ax, [time_saved]
        mov     dx, 50
        mul     dx
        mov     [bonus_val], ax
        push    ax
        call    AddScore
        mov     word [game_state], ST_COMPLETE
        call    FlushHits
.draw:
        call    DrawGameFrame
        call    FlipScreen
        popa
        ret

; Name: StateComplete
; Purpose: show Level Complete screen and return to Title on Enter
; Inputs: keyhit[]
; Outputs: updates game_state
; Registers changed: none
StateComplete:
        pusha
        call    DrawComplete
        call    FlipScreen
        push    word KEY_ENTER
        call    ConsumeKey
        cmp     al, 0
        je      .out
        mov     word [game_state], ST_TITLE
        call    FlushHits
.out:
        popa
        ret

; Name: StateGameOver
; Purpose: show Game Over screen and return to Title on Enter
; Inputs: keyhit[]
; Outputs: updates game_state
; Registers changed: none
StateGameOver:
        pusha
        call    DrawGameOver
        call    FlipScreen
        push    word KEY_ENTER
        call    ConsumeKey
        cmp     al, 0
        je      .out
        mov     word [game_state], ST_TITLE
        call    FlushHits
.out:
        popa
        ret

; Program Data
state_table     dw StateTitle, StatePlaying, StatePaused, StateDying
                dw StateLifeLost, StateWin, StateComplete, StateGameOver
                dw StateNone

old_int09       dd 0
old_int08       dd 0
tick_count      dw 0
last_tick       dw 0
tick_elapsed    dw 0
chain_phase     db 0
e0_flag         db 0
fb_seg          dw 0
font_off        dw 0
font_seg        dw 0
keys            times 128 db 0
keyhit          times 128 db 0

game_state      dw ST_TITLE
menu_sel        db 0
first_col       dw 0
camera_x        dw 0
score_lo        dw 0
score_hi        dw 0
coins           dw 0
lives           dw 3
time_left       dw 300
clock_acc       dw 0
frame_cnt       dw 0
dying_timer     dw 0
lifelost_timer  dw 0
win_timer       dw 0
win_phase       db 0
time_saved      dw 0
score_before_lo dw 0
score_before_hi dw 0
bonus_val       dw 0
flag_hit        db 0
flag_col        dw 0
mario_hidden    db 0

mario_x         dw 32
mario_xf        db 0
mario_y         dw 160
mario_yf        db 0
mario_vx        dw 0
mario_vy        dw 0
mario_prev_y    dw 160
on_ground       db 1
facing          db 0
jump_prev       db 0
jump_active     db 0
hp              db 1
form            db 0
invuln          dw 0
stomp_chain     dw 0

glyph_buf       times 8 db 0
numbuf          times 16 db 0

chain_pts       dw 100, 200, 400, 500, 800, 1000, 2000, 4000, 5000, 8000
small_pose      dw gfx_mario_stand, gfx_mario_run, gfx_mario_jump
super_pose      dw gfx_super_stand_bot, gfx_super_run_bot, gfx_super_jump_bot
tile_addr       dw gfx_ground, gfx_ground, gfx_brick, gfx_qblock, gfx_qblock
                dw gfx_empty, gfx_pipe_tl, gfx_pipe_tr, gfx_pipe_bl
                dw gfx_pipe_br, gfx_stair, gfx_coin, gfx_flag, gfx_dirt

pal_table       db 32, 63, 46, 30       ; skin
                db 33,  8, 12, 30       ; sky
                db 34, 52, 22, 10       ; brick
                db 35, 30, 14, 4        ; dark brown
                db 36, 10, 44, 4        ; grass
                db 37, 56, 44, 24       ; tan
                db 38, 63, 44, 8        ; orange
                db 0FFh, 0, 0, 0

pal_chars       db ".kwrRbnNsyogGptmB"
pal_vals        db 0,16,15,12,4,1,6,35,32,14,38,36,2,10,37,8,34
tile_chars      db ".GBQMEabcdSCF"

s_nomem         db "Not enough memory.", 13, 10, "$"
s_title1        db "SUPER MARIO", 0
s_title2        db "E N G I N E", 0
s_start         db "START GAME", 0
s_exit          db "EXIT", 0
s_team          db "Ashir | Istafa", 0
s_score         db "SCORE", 0
s_coins         db "COINS", 0
s_world         db "WORLD", 0
s_time          db "TIME", 0
s_lives         db "LIVES", 0
s_health        db "HEALTH", 0
s_worldval      db "1-1", 0
s_paused        db "P A U S E D", 0
s_resume        db "Press P to resume", 0
s_worldbig      db "WORLD 1-1", 0
s_liveslft      db "LIVES LEFT", 0
s_gameover      db "GAME OVER", 0
s_final         db "Final Score:", 0
s_coinslab      db "Coins:", 0
s_timelab       db "Time:", 0
s_entertitle    db "Press ENTER for the title", 0
s_lvlcomp       db "LEVEL COMPLETE!", 0
s_score2        db "SCORE", 0
s_coins2        db "COINS", 0
s_timeleft      db "TIME LEFT", 0
s_x50           db " x 50", 0
s_timebonus     db "TIME BONUS", 0
s_finalscore    db "FINAL SCORE", 0
s_cont          db "Press ENTER to continue", 0

%macro ENEMY 2
        db      %1, S_WAIT
        dw      %2*16, 160
        db      0, 0FFh, 0, 0
        times 6 db 0
%endmacro
%macro NOENEMY 0
        times 16 db 0
%endmacro
enemy_init:
        ENEMY   T_GOOMBA, 12
        ENEMY   T_GOOMBA, 16
        ENEMY   T_KOOPA, 25
        ENEMY   T_GOOMBA, 34
        ENEMY   T_GOOMBA, 38
        ENEMY   T_KOOPA, 46
        NOENEMY
        NOENEMY
        NOENEMY
        NOENEMY
        NOENEMY
        NOENEMY
enemies         times MAX_ENT*E_SIZE db 0

map_orig        times MAP_SIZE db 0
map_work        times MAP_SIZE db 0

; 60x12 level layout
level_text:
        db "............................................................"        ; row 0 (HUD)
        db "............................................................"        ; row 1
        db "........................................................F..."        ; row 2
        db "................Q.......................................F..."        ; row 3
        db "........................................................F..."        ; row 4
        db "....................CCCC................................F..."        ; row 5
        db ".......M.....BBBQB...............BMBBB.......Q......S...F..."        ; row 6
        db "............................ab..........CCC........SS...F..."        ; row 7
        db ".........CCC......ab........cd....................SSS...F..."        ; row 8
        db "..................cd........cd...................SSSS...S..."        ; row 9
        db "GGGGGGGGGGGGGGGGGGGGG..GGGGGGGGGGGGGGGGG...GGGGGGGGGGGGGGGGG"        ; row 10
        db "GGGGGGGGGGGGGGGGGGGGG..GGGGGGGGGGGGGGGGG...GGGGGGGGGGGGGGGGG"        ; row 11

gfx_start:
gfx_ground:
        db "pppppppppppppppp"
        db "gggggggggggggggg"
        db "gggggggggggggggg"
        db "GGGGGGGGGGGGGGGG"
        db "nnnnnnnnnnnnnnnn"
        db "nnnNnnnnnnnnNnnn"
        db "nnnnnnnnnnnnnnnn"
        db "nnnnnnNnnnnnnnnn"
        db "nnnnnnnnnnnnnnnn"
        db "nnNnnnnnnnnnnnNn"
        db "nnnnnnnnnnnnnnnn"
        db "nnnnnnnnnNnnnnnn"
        db "nnnnnnnnnnnnnnnn"
        db "nnnNnnnnnnnnnnnn"
        db "nnnnnnnnnnnnNnnn"
        db "nnnnnnnnnnnnnnnn"
gfx_brick:
        db "mmmmmmmmmmmmmmmm"
        db "BBBBBBBmBBBBBBBB"
        db "BBBBBBBmBBBBBBBB"
        db "BBBBBBBmBBBBBBBB"
        db "mmmmmmmmmmmmmmmm"
        db "BBBmBBBBBBBmBBBB"
        db "BBBmBBBBBBBmBBBB"
        db "BBBmBBBBBBBmBBBB"
        db "mmmmmmmmmmmmmmmm"
        db "BBBBBBBmBBBBBBBB"
        db "BBBBBBBmBBBBBBBB"
        db "BBBBBBBmBBBBBBBB"
        db "mmmmmmmmmmmmmmmm"
        db "BBBmBBBBBBBmBBBB"
        db "BBBmBBBBBBBmBBBB"
        db "BBBmBBBBBBBmBBBB"
gfx_qblock:
        db "NNNNNNNNNNNNNNNN"
        db "NNooooooooooooNN"
        db "NoooooyyyyyooooN"
        db "NooooyyoooyyoooN"
        db "NooooyyoooyyoooN"
        db "NoooooooooyyoooN"
        db "NooooooooyyooooN"
        db "NoooooooyyoooooN"
        db "NoooooooyyoooooN"
        db "NooooooooooooooN"
        db "NoooooooyyoooooN"
        db "NoooooooyyoooooN"
        db "NooooooooooooooN"
        db "NooooooooooooooN"
        db "NNooooooooooooNN"
        db "NNNNNNNNNNNNNNNN"
gfx_empty:
        db "NNNNNNNNNNNNNNNN"
        db "NnnnnnnnnnnnnnnN"
        db "NnNnnnnnnnnnnNnN"
        db "NnnnnnnnnnnnnnnN"
        db "NnnnnnnnnnnnnnnN"
        db "NnnnnnnnnnnnnnnN"
        db "NnnnnnnnnnnnnnnN"
        db "NnnnnnnnnnnnnnnN"
        db "NnnnnnnnnnnnnnnN"
        db "NnnnnnnnnnnnnnnN"
        db "NnnnnnnnnnnnnnnN"
        db "NnnnnnnnnnnnnnnN"
        db "NnnnnnnnnnnnnnnN"
        db "NnNnnnnnnnnnnNnN"
        db "NnnnnnnnnnnnnnnN"
        db "NNNNNNNNNNNNNNNN"
gfx_pipe_tl:
        db "kkkkkkkkkkkkkkkk"
        db "kppppppGGGGGGGGG"
        db "kpppppppGGGGGGGG"
        db "kppgggggGGGGGGGG"
        db "kppgggggGGGGGGGG"
        db "kppgggggGGGGGGGG"
        db "kppgggggGGGGGGGG"
        db "kkkkkkkkkkkkkkkk"
        db ".kppgggggGGGGGGG"
        db ".kppgggggGGGGGGG"
        db ".kppgggggGGGGGGG"
        db ".kppgggggGGGGGGG"
        db ".kppgggggGGGGGGG"
        db ".kppgggggGGGGGGG"
        db ".kppgggggGGGGGGG"
        db ".kppgggggGGGGGGG"
gfx_pipe_tr:
        db "kkkkkkkkkkkkkkkk"
        db "GGGGGGGGGGGGGGGk"
        db "GGGGGGGGGGGGGGGk"
        db "GGGGGGGGGGGGGGGk"
        db "GGGGGGGGGGGGGGGk"
        db "GGGGGGGGGGGGGGGk"
        db "GGGGGGGGGGGGGGGk"
        db "kkkkkkkkkkkkkkkk"
        db "GGGGGGGGGGGGGGk."
        db "GGGGGGGGGGGGGGk."
        db "GGGGGGGGGGGGGGk."
        db "GGGGGGGGGGGGGGk."
        db "GGGGGGGGGGGGGGk."
        db "GGGGGGGGGGGGGGk."
        db "GGGGGGGGGGGGGGk."
        db "GGGGGGGGGGGGGGk."
gfx_pipe_bl:
        db ".kppgggggGGGGGGG"
        db ".kppgggggGGGGGGG"
        db ".kppgggggGGGGGGG"
        db ".kppgggggGGGGGGG"
        db ".kppgggggGGGGGGG"
        db ".kppgggggGGGGGGG"
        db ".kppgggggGGGGGGG"
        db ".kppgggggGGGGGGG"
        db ".kppgggggGGGGGGG"
        db ".kppgggggGGGGGGG"
        db ".kppgggggGGGGGGG"
        db ".kppgggggGGGGGGG"
        db ".kppgggggGGGGGGG"
        db ".kppgggggGGGGGGG"
        db ".kppgggggGGGGGGG"
        db ".kppgggggGGGGGGG"
gfx_pipe_br:
        db "GGGGGGGGGGGGGGk."
        db "GGGGGGGGGGGGGGk."
        db "GGGGGGGGGGGGGGk."
        db "GGGGGGGGGGGGGGk."
        db "GGGGGGGGGGGGGGk."
        db "GGGGGGGGGGGGGGk."
        db "GGGGGGGGGGGGGGk."
        db "GGGGGGGGGGGGGGk."
        db "GGGGGGGGGGGGGGk."
        db "GGGGGGGGGGGGGGk."
        db "GGGGGGGGGGGGGGk."
        db "GGGGGGGGGGGGGGk."
        db "GGGGGGGGGGGGGGk."
        db "GGGGGGGGGGGGGGk."
        db "GGGGGGGGGGGGGGk."
        db "GGGGGGGGGGGGGGk."
gfx_stair:
        db "NNNNNNNNNNNNNNNN"
        db "NtttttttttttttnN"
        db "NtttttttttttttnN"
        db "NtttttttttttttnN"
        db "NtttttttttttttnN"
        db "NtttttttttttttnN"
        db "NtttttttttttttnN"
        db "NtttttttttttttnN"
        db "NtttttttttttttnN"
        db "NtttttttttttttnN"
        db "NtttttttttttttnN"
        db "NtttttttttttttnN"
        db "NtttttttttttttnN"
        db "NtttttttttttttnN"
        db "NnnnnnnnnnnnnnnN"
        db "NNNNNNNNNNNNNNNN"
gfx_coin:
        db "................"
        db "......yyyy......"
        db ".....yyyyyy....."
        db "....yywwoyyy...."
        db "....yywoyyyy...."
        db "....yywoyyyy...."
        db "....yywoyyyy...."
        db "....yywoyyyy...."
        db "....yywoyyyy...."
        db "....yywoyyyy...."
        db "....yyyooyyy...."
        db ".....yyyyyy....."
        db "......yyyy......"
        db "................"
        db "................"
        db "................"
gfx_flag:
        db "......GGGG......"
        db ".....GggggG....."
        db ".....GggggG....."
        db "......GGGG......"
        db "......kGGk......"
        db "......kGGk......"
        db "......kGGk......"
        db "......kGGk......"
        db "......kGGk......"
        db "......kGGk......"
        db "......kGGk......"
        db "......kGGk......"
        db "......kGGk......"
        db "......kGGk......"
        db "......kGGk......"
        db "......kGGk......"
gfx_mario_stand:
        db "....rrrrrr......"
        db "...rrrrrrrrr...."
        db "...NNNssNs......"
        db "..NsNsssNsss...."
        db "..NsNNsssNsss..."
        db "..NNsssssNNNN..."
        db "....sssssssss..."
        db "...rrbrrrrr....."
        db "..rrrbrrbrrr...."
        db ".rrrrbbbbrrrr..."
        db ".ssrbybbybrss..."
        db ".sssbbbbbbsss..."
        db "..sbbbbbbbbs...."
        db "...bbb..bbb....."
        db "..NNN....NNN...."
        db ".NNNN....NNNN..."
gfx_mario_run:
        db "....rrrrrr......"
        db "...rrrrrrrrr...."
        db "...NNNssNs......"
        db "..NsNsssNsss...."
        db "..NsNNsssNsss..."
        db "..NNsssssNNNN..."
        db "....sssssssss..."
        db "..rrrrbrrrr....."
        db ".rrrrrrbbrrr...."
        db ".ssrrbbbbbbr...."
        db ".sssbbbbbbbs...."
        db "..sbbbbbbbss...."
        db "...bbbbbbbb....."
        db "..NNNN..bbb....."
        db ".NNNN....NNN...."
        db ".NN.......NNN..."
gfx_mario_jump:
        db "....rrrrrr..ss.."
        db "...rrrrrrrrrsss."
        db "...NNNssNs.sss.."
        db "..NsNsssNsss...."
        db "..NsNNsssNsss..."
        db "..NNsssssNNNN..."
        db "....sssssssss..."
        db "..rrrrbrrrrrr..."
        db ".rrrrrbbrrrrrr.."
        db "ssrrrbbbbbrrr..."
        db "sssbbbbbbbbb...."
        db "ssbbbbbbbbbb...."
        db "..bbbbbbbbbb...."
        db "..NNN...bbbb...."
        db ".NNNN...NNNN...."
        db ".NNN....NNNN...."
gfx_super_top:
        db ".....rrrrrr....."
        db "....rrrrrrrrr..."
        db "....NNNssNs....."
        db "...NsNsssNsss..."
        db "...NsNNsssNsss.."
        db "...NNsssssNNNN.."
        db ".....sssssss...."
        db "....rrrrrrrr...."
        db "...rrrrbrrrrr..."
        db "..rrrrrbrrrrrr.."
        db "..rrrrbbbbrrrr.."
        db "..ssrbbbbbbrss.."
        db "..sssbbbbbbssss."
        db "..sssbybbybsss.."
        db "...sbbbbbbbbs..."
        db "....bbbbbbbb...."
gfx_super_stand_bot:
        db "....bbbbbbbb...."
        db "....bbbbbbbb...."
        db "....bbbbbbbb...."
        db "....bbbbbbbb...."
        db "....bbb..bbb...."
        db "....bbb..bbb...."
        db "....bbb..bbb...."
        db "....bbb..bbb...."
        db "....bbb..bbb...."
        db "....bbb..bbb...."
        db "....bbb..bbb...."
        db "....bbb..bbb...."
        db "...NNNN..NNNN..."
        db "..NNNNN..NNNNN.."
        db "..NNNNN..NNNNN.."
        db "..NNNN....NNNN.."
gfx_super_run_bot:
        db "....bbbbbbbb...."
        db "....bbbbbbbb...."
        db "....bbbbbbbb...."
        db "....bbbbbbbb...."
        db "....bbbbbbbb...."
        db "...bbbb..bbb...."
        db "...bbb....bbb..."
        db "..bbb......bbb.."
        db "..bbb......bbb.."
        db ".NNNN.......bbb."
        db ".NNNN.......bbb."
        db "............bbb."
        db "............bbb."
        db "...........NNNN."
        db "...........NNNN."
        db "...........NNNN."
gfx_super_jump_bot:
        db "....bbbbbbbb...."
        db "...bbbbbbbbb...."
        db "..bbbbbbbbbb...."
        db "..bbbb..bbbb...."
        db ".bbbb....bbb...."
        db ".bbb.....bbb...."
        db "NNNN.....bbb...."
        db "NNNN.....NNNN..."
        db "NNN......NNNN..."
        db "................"
        db "................"
        db "................"
        db "................"
        db "................"
        db "................"
        db "................"
gfx_goomba:
        db "................"
        db "......nnnn......"
        db "....nnnnnnnn...."
        db "...nnnnnnnnnn..."
        db "..nnwwnnnnwwnn.."
        db "..nnwkwnnwkwnn.."
        db ".nnnwkwnnwkwnnn."
        db ".nnnnnnnnnnnnnn."
        db ".nnnnnnnnnnnnnn."
        db "..nnnsssssnnn..."
        db "....ssssssss...."
        db "...ssssssssss..."
        db "..kkkssssskkk..."
        db "..kkkk...kkkk..."
        db "..kkk.....kkk..."
        db "................"
gfx_goomba_flat:
        db "................"
        db "................"
        db "................"
        db "................"
        db "................"
        db "................"
        db "................"
        db "................"
        db "................"
        db "....nnnnnnnn...."
        db "..nnnnnnnnnnnn.."
        db ".nnwknnnnwknnn.."
        db ".nnnnnnnnnnnnn.."
        db "..sssssssssss..."
        db "..kkk.....kkk..."
        db "................"
gfx_koopa:
        db "....gg.........."
        db "...gggg........."
        db "..ggyggg........"
        db "..gggggg........"
        db "...ggyyy........"
        db "....yyyy..GGGG.."
        db "...yyyyyyGggggG."
        db "...yyyyyyGgyygG."
        db "..yyyyyyyGggggG."
        db "..yyyyyyyyGGGGy."
        db "...yyyyyyyyyyy.."
        db "....yyyyyyyyy..."
        db "....yy....yyy..."
        db "...yyy....yyy..."
        db "..yyyy....yyyy.."
        db "................"
gfx_shell:
        db "................"
        db "................"
        db "................"
        db "................"
        db "................"
        db "......GGGG......"
        db "....GGggggGG...."
        db "...GgggGGgggG..."
        db "..GggGggggGggG.."
        db "..GgGGggggGGgG.."
        db "..GggggggggggG.."
        db "..wwGggggggGww.."
        db "..wwwwwwwwwwww.."
        db "...wwwwwwwwww..."
        db "................"
        db "................"
gfx_mushroom:
        db "................"
        db "......rrrr......"
        db "....rrwwwwrr...."
        db "...rwwwrrwwwr..."
        db "..rrwwwrrwwwrr.."
        db "..rrrrrrrrrrrr.."
        db "..rwwrrrrrrwwr.."
        db "..rwwrrrrrrwwr.."
        db "..rrrrrrrrrrrr.."
        db "....wwsssswww..."
        db "....wsskssskw..."
        db "....wsssssssw..."
        db ".....wwsssww...."
        db "......wwwww....."
        db "................"
        db "................"
gfx_dirt:
        db "nnnnnnnnnnnnnnnn"
        db "nnnNnnnnnnnnNnnn"
        db "nnnnnnnnnnnnnnnn"
        db "nnnnnnNnnnnnnnnn"
        db "nnnnnnnnnnnnnnnn"
        db "nnNnnnnnnnnnnnNn"
        db "nnnnnnnnnnnnnnnn"
        db "nnnnnnnnnNnnnnnn"
        db "nnnnnnnnnnnnnnnn"
        db "nnnNnnnnnnnnnnnn"
        db "nnnnnnnnnnnnNnnn"
        db "nnnnnnnnnnnnnnnn"
        db "nnNnnnnnnnnNnnnn"
        db "nnnnnnnnnnnnnnnn"
        db "nnnnnNnnnnnnnnNn"
        db "nnnnnnnnnnnnnnnn"
gfx_end:
GFX_BYTES       equ gfx_end - gfx_start