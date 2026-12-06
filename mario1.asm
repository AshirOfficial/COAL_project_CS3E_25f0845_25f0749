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