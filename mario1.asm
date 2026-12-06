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


%include "istafa.asm"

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