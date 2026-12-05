; =====================================================================
; XERO QUEST - a 16-bit side scrolling platform game for DOS
; ---------------------------------------------------------------------
; Assembler : NASM          Format : .COM (one segment, org 100h)
; Display   : VGA mode 13h  Runs in: DOSBox
; Build     : nasm -f bin quest.asm -o QUEST.COM -l quest.lst
;
; The coding style follows the CS401 lecture notes (Belal Hashmi):
;  - procedures take their inputs through the stack (push bp /
;    mov bp, sp, parameters at [bp+4], [bp+6] ...)
;  - every procedure saves and restores every register it changes,
;    except AX when AX carries the return value
;  - the callee removes its parameters with "ret n"
;  - immediates are pushed through a register, multi bit shifts use CL
; =====================================================================

[org 0x0100]
              jmp  start

; =====================================================================
; constants
; =====================================================================
SCREEN_W      equ  320
TILE          equ  16
MAP_W         equ  60                  ; level width in tiles
MAP_H         equ  12                  ; level height in tiles
MAP_SIZE      equ  MAP_W*MAP_H
LEVEL_PX      equ  MAP_W*TILE          ; 960 pixels
CAM_FOLLOW    equ  160                 ; camera follows past screen x 160
CAM_MAX       equ  LEVEL_PX-SCREEN_W   ; 640
HERO_MAXX     equ  LEVEL_PX-TILE       ; 944
PIT_Y         equ  192                 ; top of hero below this = pit
START_X       equ  32
START_Y       equ  144

TICKS_SEC     equ  30                  ; timer interrupts per second
PIT_DIV       equ  39773               ; 1193182 / 30
FLAT_TIME     equ  30                  ; flat walker shown for 1 s
KICK_GRACE    equ  8                   ; frames a kicked shell ignores hero
INVULN_TIME   equ  60                  ; 2 seconds of blinking
DEATH_TIME    equ  45                  ; 1.5 s death animation
LIFE_TIME     equ  60                  ; 2 s life lost screen
START_TIME    equ  300
START_LIVES   equ  3

; ----- 8.8 fixed point physics (about 30 frames per second) -----
ACCEL         equ  0x0020              ; 0.125 px/frame
FRICTION      equ  0x0010              ; 0.0625
BRAKE         equ  0x0030              ; pressing the opposite direction
WALK_MAX      equ  0x0180              ; 1.5
RUN_MAX       equ  0x0280              ; 2.5
GRAVITY       equ  0x0040              ; 0.25
JUMP_V        equ  0xfa80              ; -5.5
JUMP_CUT      equ  0xfe00              ; -2.0
FALL_MAX      equ  0x0400              ; 4.0
BOUNCE_V      equ  0xfd00              ; -3.0
BOUNCE_HI     equ  0xfb80              ; -4.5 when jump key is held
DEATH_V       equ  0xfb1a              ; about 48 pixels up
SHELL_SPD     equ  0x0300              ; 3.0
GEM_SPD       equ  0x0100              ; 1.0
JUMP_MIN      equ  6                   ; frames before a jump can be cut
JUMP_BUFFER   equ  6                   ; a press this early still counts
COYOTE_TIME   equ  4                   ; frames to jump after a ledge

; ----- tile codes -----
T_SKY         equ  0
T_GROUND      equ  1
T_BRICK       equ  2
T_QCOIN       equ  3
T_QPOWER      equ  4
T_EMPTY       equ  5
T_STAIR       equ  10
T_COIN        equ  11
T_POLE        equ  12

; ----- enemy records -----
ET_WALKER     equ  1
ET_BUG        equ  2
ES_WAIT       equ  0
ES_WALK       equ  1
ES_STILL      equ  2
ES_SLIDE      equ  3
E_TYPE        equ  0
E_STATE       equ  1
E_XF          equ  2
E_X           equ  3
E_YF          equ  5
E_Y           equ  6
E_DIR         equ  8
E_TIMER       equ  9
E_VY          equ  10
E_SPEED       equ  12
ENEMY_SIZE    equ  16
ENEMY_MAX     equ  8
ENEMY_BYTES   equ  ENEMY_SIZE*ENEMY_MAX

; ----- game states -----
ST_TITLE      equ  0
ST_PLAY       equ  1
ST_PAUSE      equ  2
ST_DYING      equ  3
ST_LIFELOST   equ  4
ST_WIN        equ  5
ST_DONE       equ  6
ST_GAMEOVER   equ  7
ST_EXIT       equ  8

; ----- scan codes -----
KEY_ESC       equ  0x01
KEY_P         equ  0x19
KEY_ENTER     equ  0x1c
KEY_LSHIFT    equ  0x2a
KEY_RSHIFT    equ  0x36
KEY_SPACE     equ  0x39
KEY_F1        equ  0x3b                ; debug: time = 5
KEY_F2        equ  0x3c                ; debug: coins = 99
KEY_UP        equ  0x48
KEY_LEFT      equ  0x4b
KEY_RIGHT     equ  0x4d
KEY_DOWN      equ  0x50

; ----- colours (palette indices set by SetPalette) -----
C_BLACK       equ  16
C_WHITE       equ  17
C_RED         equ  18
C_YELLOW      equ  23
C_ORANGE      equ  24
C_GREEN       equ  27
C_SKY         equ  30
C_GRAY        equ  31
C_CYAN        equ  37
C_HUD         equ  38
C_MENU        equ  39

; =====================================================================
; data
; =====================================================================
; ----- system -----
fbseg:        dw   0                   ; segment of the frame buffer
oldkb:        dd   0                   ; original INT 9 vector
oldtimer:     dd   0                   ; original INT 8 vector
tickcount:    dw   0                   ; incremented by the timer ISR
lasttick:     dw   0
elapsed:      dw   0                   ; ticks since the last frame
pitacc:       dw   0                   ; decides when to chain to BIOS
kb_e0:        db   0                   ; last byte was the E0h prefix
keys:         times 128 db 0           ; 1 while a key is held
hits:         times 128 db 0           ; 1 when a key was just pressed

; ----- game state -----
state:        db   0
menusel:      db   0
statetimer:   dw   0
frame:        dw   0
winphase:     db   0
flaghit:      db   0
flagcol:      dw   0
camera:       dw   0

; ----- hero (position = fraction byte followed by whole word) -----
hx_f:         db   0
hx:           dw   0
hy_f:         db   0
hy:           dw   0
hvx:          dw   0                   ; 8.8 signed
hvy:          dw   0                   ; 8.8 signed
onground:     db   0
facing:       db   0                   ; 0 right, 1 left
form:         db   1                   ; 1 small (HP 1), 2 big (HP 2)
invuln:       dw   0
chain:        dw   0                   ; stomps without landing
prevfeet:     dw   0                   ; feet y before this frame's move
jumpbuf:      db   0                   ; frames a jump press is remembered
coyote:       db   0                   ; frames a jump is still allowed
jumptime:     db   JUMP_MIN            ; frames since the jump started

; ----- score and counters -----
score:        dd   0                   ; 32 bit, added with add/adc
oldscore:     dd   0                   ; score before the time bonus
timebonus:    dw   0
coins:        dw   0
lives:        dw   0
time:         dw   0
secacc:       dw   0                   ; ticks towards the next second

; ----- power gem and coin pop -----
it_act:       db   0
it_dir:       db   0
it_xf:        db   0
it_x:         dw   0
it_yf:        db   0
it_y:         dw   0
it_vy:        dw   0
pop_t:        db   0
pop_x:        dw   0
pop_y:        dw   0

; ----- tables -----
chaintable:   dw   100, 200, 400, 500, 800, 1000, 2000, 4000, 5000, 8000
statetable:   dw   StateTitle, StatePlay, StatePause, StateDying
              dw   StateLifeLost, StateWin, StateDone, StateGameOver
tileart:      dw   0, art_ground, art_brick, art_bonus, art_bonus
              dw   art_empty, art_ptl, art_ptr, art_pbl, art_pbr
              dw   art_stair, art_coin, art_pole
clouds:       dw   40, 28, 170, 44, 300, 24, 420, 40, 530, 30, 620, 46
CLOUD_COUNT   equ  6

; ----- palette: index, red, green, blue (0..63) -----
palette:      db   16,  0,  0,  0,   17, 63, 63, 63,   18, 52, 10,  8
              db   19, 32,  4,  4,   20, 12, 24, 54,   21,  4, 10, 32
              db   22, 60, 46, 34,   23, 63, 54, 12,   24, 58, 34,  6
              db   25, 38, 22, 10,   26, 24, 12,  4,   27, 10, 44, 14
              db   28,  4, 26,  8,   29, 30, 60, 26,   30, 24, 42, 62
              db   31, 40, 40, 44,   32, 22, 22, 26,   33, 54, 54, 58
              db   34, 40, 16, 48,   35, 24,  6, 30,   36, 54, 42, 24
              db   37, 20, 56, 60,   38,  4,  6, 18,   39,  8, 14, 36
PAL_COUNT     equ  24

; ----- character to colour pairs used by InitArt -----
artpairs:     db   'K', 16, 'W', 17, 'R', 18, 'r', 19, 'B', 20, 'b', 21
              db   'S', 22, 'Y', 23, 'O', 24, 'N', 25, 'n', 26, 'G', 27
              db   'g', 28, 'L', 29, 'C', 30, 'A', 31, 'a', 32, 'w', 33
              db   'P', 34, 'p', 35, 'T', 36, 'c', 37, '.', 0, 0

; ----- character to tile code pairs used by InitLevel -----
tilepairs:    db   '.', 0, '#', 1, 'B', 2, '?', 3, 'M', 4, 'E', 5
              db   '[', 6, ']', 7, '{', 8, '}', 9, 'S', 10, 'o', 11
              db   '|', 12, 0

; ----- strings -----
s_title:      db   'XERO QUEST', 0
s_sub:        db   'A 16-BIT PLATFORM ADVENTURE', 0
s_start:      db   'START GAME', 0
s_exit:       db   'EXIT', 0
s_help:       db   'UP/DOWN: SELECT   ENTER: OK', 0
s_team1:      db   'Team: Arham, Muhammad, Uzair Latif', 0
s_team2:      db   'Section: BCS-3B  COAL PROJECT', 0
s_score:      db   'SCORE', 0
s_coins:      db   'COINS', 0
s_world:      db   'WORLD', 0
s_timel:      db   'TIME', 0
s_lives:      db   'LIVES', 0
s_hp:         db   'HP', 0
s_w11:        db   '1-1', 0
s_x:          db   'x', 0
s_world11:    db   'WORLD 1-1', 0
s_ready:      db   'GET READY!', 0
s_paused:     db   'PAUSED', 0
s_pausehelp:  db   'P: RESUME    ESC: TITLE', 0
s_gameover:   db   'GAME OVER', 0
s_final:      db   'FINAL SCORE', 0
s_enter:      db   'PRESS ENTER', 0
s_complete:   db   'LEVEL COMPLETE!', 0
s_tleft:      db   'TIME LEFT', 0
s_tbonus:     db   'TIME BONUS', 0
s_times50:    db   'X 50 =', 0
s_nomem:      db   'Not enough memory for the frame buffer.', 13, 10, '$'

numbuf:       times 12 db 0
hudkey:       times 6 dw 0xffff        ; HUD values last drawn
hudbuf:       times 16*SCREEN_W db 0   ; cached HUD strip (16 rows)
font:         times 1024 db 0          ; copy of the BIOS 8x8 font
charmap:      times 128 db 0           ; art character -> colour
workmap:      times MAP_SIZE db 0      ; level as it is being played
enemies:      times ENEMY_BYTES db 0   ; enemies as they are being played

; =====================================================================
; interrupt service routines
; =====================================================================

; ---------------------------------------------------------------------
; kbisr - keyboard interrupt (INT 9)
; purpose : read the scan code from port 60h and keep the key tables
;           keys[code] = 1 while held, hits[code] = 1 on a fresh press
; inputs  : none   outputs: keys, hits   registers changed: none
; ---------------------------------------------------------------------
kbisr:        push ax
              push bx
              in   al, 0x60            ; read scan code
              cmp  al, 0xe0            ; extended key prefix?
              jne  kb_code
              mov  byte [cs:kb_e0], 1  ; remember it and ignore the byte
              jmp  kb_eoi
kb_code:      mov  bl, al
              and  bl, 0x7f            ; key number without release bit
              xor  bh, bh
              cmp  byte [cs:kb_e0], 0
              je   kb_normal
              mov  byte [cs:kb_e0], 0
              cmp  bl, KEY_LSHIFT      ; fake shifts sent with arrow keys
              je   kb_eoi
              cmp  bl, KEY_RSHIFT
              je   kb_eoi
kb_normal:    test al, 0x80            ; bit 7 set means key released
              jnz  kb_release
              cmp  byte [cs:keys+bx], 0
              jne  kb_eoi              ; typematic repeat, not a new press
              mov  byte [cs:keys+bx], 1
              mov  byte [cs:hits+bx], 1
              jmp  kb_eoi
kb_release:   mov  byte [cs:keys+bx], 0
kb_eoi:       mov  al, 0x20
              out  0x20, al            ; send EOI to PIC
              pop  bx
              pop  ax
              iret

; ---------------------------------------------------------------------
; timerisr - timer interrupt (INT 8), runs 30 times per second
; purpose : count ticks; chain to the BIOS handler 18.2 times per
;           second so the DOS clock still keeps the right time
; inputs  : none   outputs: tickcount   registers changed: none
; ---------------------------------------------------------------------
timerisr:     push ax
              inc  word [cs:tickcount] ; one more game tick
              add  word [cs:pitacc], PIT_DIV
              jc   tm_chain            ; 65536 input counts have passed
              mov  al, 0x20
              out  0x20, al            ; send EOI to PIC
              pop  ax
              iret
tm_chain:     pop  ax
              jmp  far [cs:oldtimer]   ; BIOS handler sends the EOI

; =====================================================================
; system procedures
; =====================================================================

; ---------------------------------------------------------------------
; InitMemory - shrink the program to 64K and allocate the frame buffer
; inputs : none   outputs: AX = 1 success, 0 failure; fbseg
; registers changed: AX
; ---------------------------------------------------------------------
InitMemory:   push bx
              push es
              push cs
              pop  es                  ; es = our PSP segment
              mov  ah, 0x4a            ; resize memory block
              mov  bx, 0x1000          ; keep 64K for the .COM program
              int  0x21
              jc   im_fail
              mov  ah, 0x48            ; allocate memory
              mov  bx, 4000            ; 64000 bytes in paragraphs
              int  0x21
              jc   im_fail
              mov  [fbseg], ax
              mov  ax, 1
              jmp  im_done
im_fail:      xor  ax, ax
im_done:      pop  es
              pop  bx
              ret

; ---------------------------------------------------------------------
; HookInterrupts - save INT 8 / INT 9, install ours, speed up the PIT
; inputs : none   outputs: oldkb, oldtimer   registers changed: none
; ---------------------------------------------------------------------
HookInterrupts:
              push ax
              push bx
              push dx
              push es
              mov  ax, 0x3509          ; get vector of INT 9
              int  0x21
              mov  [oldkb], bx
              mov  [oldkb+2], es
              mov  ax, 0x3508          ; get vector of INT 8
              int  0x21
              mov  [oldtimer], bx
              mov  [oldtimer+2], es
              mov  ax, 0x2509          ; set vector of INT 9 (DS:DX)
              mov  dx, kbisr
              int  0x21
              mov  ax, 0x2508          ; set vector of INT 8
              mov  dx, timerisr
              int  0x21
              cli
              mov  al, 0x36            ; PIT channel 0, mode 3, lo/hi
              out  0x43, al
              mov  ax, PIT_DIV
              out  0x40, al            ; low byte of divisor
              mov  al, ah
              out  0x40, al            ; high byte of divisor
              sti
              pop  es
              pop  dx
              pop  bx
              pop  ax
              ret

; ---------------------------------------------------------------------
; UnhookInterrupts - restore the PIT rate and the original vectors
; inputs : none   outputs: none   registers changed: none
; ---------------------------------------------------------------------
UnhookInterrupts:
              push ax
              push dx
              push ds
              cli
              mov  al, 0x36
              out  0x43, al
              xor  al, al              ; divisor 0 means 65536
              out  0x40, al
              out  0x40, al
              sti
              lds  dx, [oldkb]         ; ds:dx = old keyboard handler
              mov  ax, 0x2509
              int  0x21
              pop  ds
              push ds
              lds  dx, [oldtimer]      ; ds:dx = old timer handler
              mov  ax, 0x2508
              int  0x21
              pop  ds
              pop  dx
              pop  ax
              ret

; ---------------------------------------------------------------------
; LoadFont - copy the BIOS 8x8 font (128 characters) into font
; inputs : none   outputs: font   registers changed: none
; ---------------------------------------------------------------------
LoadFont:     push ax
              push bx
              push cx
              push dx
              push si
              push di
              push bp
              push ds
              push es
              mov  ax, 0x1130          ; get font information
              mov  bh, 3               ; 8x8 font, characters 0-127
              int  0x10                ; es:bp -> font
              push es
              pop  ds
              mov  si, bp              ; ds:si -> BIOS font
              push cs
              pop  es
              mov  di, font            ; es:di -> our copy
              mov  cx, 1024
              cld
              rep  movsb
              pop  es
              pop  ds
              pop  bp
              pop  di
              pop  si
              pop  dx
              pop  cx
              pop  bx
              pop  ax
              ret

; ---------------------------------------------------------------------
; SetPalette - program our colours with INT 10h service 10h/10h
; inputs : none   outputs: none   registers changed: none
; ---------------------------------------------------------------------
SetPalette:   push ax
              push bx
              push cx
              push dx
              push si
              mov  si, palette
              mov  dx, PAL_COUNT
sp_next:      push dx
              xor  bh, bh
              mov  bl, [si]            ; colour index
              mov  dh, [si+1]          ; red
              mov  ch, [si+2]          ; green
              mov  cl, [si+3]          ; blue
              mov  ax, 0x1010          ; set one DAC register
              int  0x10
              pop  dx
              add  si, 4
              dec  dx
              jnz  sp_next
              pop  si
              pop  dx
              pop  cx
              pop  bx
              pop  ax
              ret

; ---------------------------------------------------------------------
; Translate - replace every byte of a block using a 128 byte table
; inputs : [bp+8] start of block, [bp+6] length, [bp+4] table
; outputs: block changed in place   registers changed: none
; ---------------------------------------------------------------------
Translate:    push bp
              mov  bp, sp
              push ax
              push bx
              push cx
              push si
              push di
              mov  si, [bp+8]
              mov  cx, [bp+6]
              mov  di, [bp+4]
tr_next:      mov  bl, [si]
              and  bx, 0x007f
              mov  al, [di+bx]
              mov  [si], al
              inc  si
              loop tr_next
              pop  di
              pop  si
              pop  cx
              pop  bx
              pop  ax
              pop  bp
              ret  6

; ---------------------------------------------------------------------
; BuildTable - fill charmap from a list of (character, value) pairs
; inputs : [bp+4] address of the pair list (ends with a 0 byte)
; outputs: charmap   registers changed: none
; ---------------------------------------------------------------------
BuildTable:   push bp
              mov  bp, sp
              push ax
              push bx
              push cx
              push si
              push di
              push es
              push ds
              pop  es
              mov  di, charmap         ; clear the old table
              xor  al, al
              mov  cx, 128
              cld
              rep  stosb
              mov  si, [bp+4]
bt_next:      mov  bl, [si]
              cmp  bl, 0
              je   bt_done
              and  bx, 0x007f
              mov  al, [si+1]
              mov  [charmap+bx], al
              add  si, 2
              jmp  bt_next
bt_done:      pop  es
              pop  di
              pop  si
              pop  cx
              pop  bx
              pop  ax
              pop  bp
              ret  2

; ---------------------------------------------------------------------
; InitArt - turn the art characters into colours, the map characters
;           into tile codes (done once at program start)
; inputs : none   outputs: art and origmap converted   registers: none
; ---------------------------------------------------------------------
InitArt:      push ax
              mov  ax, artpairs
              push ax
              call BuildTable
              mov  ax, art_begin
              push ax
              mov  ax, art_end-art_begin
              push ax
              mov  ax, charmap
              push ax
              call Translate
              mov  ax, tilepairs
              push ax
              call BuildTable
              mov  ax, origmap
              push ax
              mov  ax, MAP_SIZE
              push ax
              mov  ax, charmap
              push ax
              call Translate
              pop  ax
              ret

; ---------------------------------------------------------------------
; WaitTick - wait until the timer ISR counts a new tick
; inputs : none   outputs: elapsed = ticks since last frame
; registers changed: none
; ---------------------------------------------------------------------
WaitTick:     push ax
wt_loop:      mov  ax, [tickcount]
              cmp  ax, [lasttick]
              je   wt_loop
              push ax
              sub  ax, [lasttick]
              mov  [elapsed], ax
              pop  ax
              mov  [lasttick], ax
              pop  ax
              ret

; ---------------------------------------------------------------------
; TakeHit - read and clear the "just pressed" flag of one key
; inputs : [bp+4] scan code   outputs: AX = 1 if it was pressed
; registers changed: AX
; ---------------------------------------------------------------------
TakeHit:      push bp
              mov  bp, sp
              push bx
              mov  bx, [bp+4]
              cli
              mov  al, [hits+bx]
              mov  byte [hits+bx], 0
              sti
              xor  ah, ah
              pop  bx
              pop  bp
              ret  2

; ---------------------------------------------------------------------
; SetState - change the game state, clear the state timer and hits
; inputs : [bp+4] new state   outputs: state   registers changed: none
; ---------------------------------------------------------------------
SetState:     push bp
              mov  bp, sp
              push ax
              push cx
              push di
              push es
              mov  al, [bp+4]
              mov  [state], al
              mov  word [statetimer], 0
              push ds
              pop  es
              mov  di, hits
              xor  al, al
              mov  cx, 128
              cld
              rep  stosb
              pop  es
              pop  di
              pop  cx
              pop  ax
              pop  bp
              ret  2

; =====================================================================
; drawing procedures (everything is drawn into the frame buffer)
; =====================================================================

; ---------------------------------------------------------------------
; ScreenOffset - offset of pixel (x, y) = y*320 + x = y*256 + y*64 + x
; inputs : [bp+6] x, [bp+4] y   outputs: AX   registers changed: AX
; ---------------------------------------------------------------------
ScreenOffset: push bp
              mov  bp, sp
              push cx
              push dx
              mov  ax, [bp+4]          ; y
              mov  cl, 6
              shl  ax, cl              ; y*64
              mov  dx, ax
              mov  cl, 2
              shl  ax, cl              ; y*256
              add  ax, dx              ; y*320
              add  ax, [bp+6]          ; + x
              pop  dx
              pop  cx
              pop  bp
              ret  4

; ---------------------------------------------------------------------
; PutPixel - plot one pixel in the frame buffer
; inputs : [bp+8] x, [bp+6] y, [bp+4] colour   registers changed: none
; ---------------------------------------------------------------------
PutPixel:     push bp
              mov  bp, sp
              push ax
              push di
              push es
              mov  es, [fbseg]
              push word [bp+8]
              push word [bp+6]
              call ScreenOffset
              mov  di, ax
              mov  al, [bp+4]
              mov  [es:di], al
              pop  es
              pop  di
              pop  ax
              pop  bp
              ret  6

; ---------------------------------------------------------------------
; FillRect - fill a rectangle (must be inside the screen)
; inputs : [bp+12] x, [bp+10] y, [bp+8] width, [bp+6] height,
;          [bp+4] colour   registers changed: none
; ---------------------------------------------------------------------
FillRect:     push bp
              mov  bp, sp
              push ax
              push cx
              push dx
              push di
              push es
              mov  es, [fbseg]
              push word [bp+12]
              push word [bp+10]
              call ScreenOffset
              mov  di, ax
              mov  al, [bp+4]
              mov  dx, [bp+6]          ; rows left
              cmp  dx, 0
              je   fr_done
              cld
fr_row:       push di
              mov  cx, [bp+8]
              rep  stosb               ; one row of the rectangle
              pop  di
              add  di, SCREEN_W
              dec  dx
              jnz  fr_row
fr_done:      pop  es
              pop  di
              pop  dx
              pop  cx
              pop  ax
              pop  bp
              ret  10

; ---------------------------------------------------------------------
; DrawBorder - two pixel frame around a rectangle
; inputs : [bp+12] x, [bp+10] y, [bp+8] width, [bp+6] height,
;          [bp+4] colour   registers changed: none
; ---------------------------------------------------------------------
DrawBorder:   push bp
              mov  bp, sp
              push ax
              push word [bp+12]        ; top edge
              push word [bp+10]
              push word [bp+8]
              mov  ax, 2
              push ax
              push word [bp+4]
              call FillRect
              push word [bp+12]        ; bottom edge
              mov  ax, [bp+10]
              add  ax, [bp+6]
              sub  ax, 2
              push ax
              push word [bp+8]
              mov  ax, 2
              push ax
              push word [bp+4]
              call FillRect
              push word [bp+12]        ; left edge
              push word [bp+10]
              mov  ax, 2
              push ax
              push word [bp+6]
              push word [bp+4]
              call FillRect
              mov  ax, [bp+12]         ; right edge
              add  ax, [bp+8]
              sub  ax, 2
              push ax
              push word [bp+10]
              mov  ax, 2
              push ax
              push word [bp+6]
              push word [bp+4]
              call FillRect
              pop  ax
              pop  bp
              ret  10

; ---------------------------------------------------------------------
; FillScreen - fill the whole frame buffer with one colour
; inputs : [bp+4] colour   registers changed: none
; ---------------------------------------------------------------------
FillScreen:   push bp
              mov  bp, sp
              push ax
              push cx
              push di
              push es
              mov  es, [fbseg]
              xor  di, di
              mov  al, [bp+4]
              mov  ah, al              ; colour in both bytes
              mov  cx, 32000
              cld
              rep  stosw
              pop  es
              pop  di
              pop  cx
              pop  ax
              pop  bp
              ret  2

; ---------------------------------------------------------------------
; ClearFrame - sky for map rows 1..9 and a black bottom strip
;              (the HUD strip and the two ground rows are always drawn
;              over completely, so they are not cleared)
; inputs : none   registers changed: none
; ---------------------------------------------------------------------
ClearFrame:   push ax
              push cx
              push di
              push es
              mov  es, [fbseg]
              mov  di, 16*SCREEN_W     ; start of map row 1
              cld
              mov  ax, C_SKY*257       ; same colour in both bytes
              mov  cx, 144*160         ; rows 16..159, 160 words per row
              rep  stosw
              mov  di, 192*SCREEN_W
              mov  ax, C_BLACK*257
              mov  cx, 8*160           ; rows 192..199
              rep  stosw
              pop  es
              pop  di
              pop  cx
              pop  ax
              ret

; ---------------------------------------------------------------------
; Present - copy the frame buffer to video memory with one block move
; inputs : none   registers changed: none
; ---------------------------------------------------------------------
Present:      push ax
              push cx
              push si
              push di
              push ds
              push es
              mov  ax, 0xa000
              mov  es, ax              ; es:di -> video memory
              mov  ax, [fbseg]
              mov  ds, ax              ; ds:si -> frame buffer
              xor  si, si
              xor  di, di
              mov  cx, 32000
              cld
              rep  movsw
              pop  es
              pop  ds
              pop  di
              pop  si
              pop  cx
              pop  ax
              ret

; ---------------------------------------------------------------------
; DrawTile - draw an opaque 16x16 tile, clipped at the left and right
; inputs : [bp+8] x (-15..319), [bp+6] y (0..184), [bp+4] art address
; registers changed: none
; ---------------------------------------------------------------------
DrawTile:     push bp
              mov  bp, sp
              push ax
              push bx
              push cx
              push dx
              push si
              push di
              push es
              mov  es, [fbseg]
              mov  si, [bp+4]
              mov  ax, [bp+8]          ; x
              mov  bx, 16              ; bytes to copy per row
              cmp  ax, 0
              jge  dt_right
              add  bx, ax              ; width = 16 + x
              sub  si, ax              ; skip -x source pixels
              xor  ax, ax              ; start at screen x 0
dt_right:     mov  dx, ax
              add  dx, 16
              cmp  dx, SCREEN_W
              jle  dt_ok
              mov  bx, SCREEN_W
              sub  bx, ax              ; width = 320 - x
dt_ok:        cmp  bx, 0
              jle  dt_done
              push ax
              push word [bp+6]
              call ScreenOffset
              mov  di, ax
              mov  dx, 16              ; rows
              cld
dt_row:       push si
              push di
              mov  cx, bx
              shr  cx, 1               ; copy words, half the iterations
              rep  movsw
              jnc  dt_even
              movsb                    ; odd width: one byte left
dt_even:      pop  di
              pop  si
              add  si, 16
              add  di, SCREEN_W
              dec  dx
              jnz  dt_row
dt_done:      pop  es
              pop  di
              pop  si
              pop  dx
              pop  cx
              pop  bx
              pop  ax
              pop  bp
              ret  6

; ---------------------------------------------------------------------
; DrawSprite - draw a 16 pixel wide sprite, colour 0 is transparent,
;              clipped on all four sides of the screen
; inputs : [bp+12] x, [bp+10] y, [bp+8] art address, [bp+6] height,
;          [bp+4] flags (bit 0 = mirror, i.e. facing left)
; locals : [bp-2] first column, [bp-4] end column,
;          [bp-6] first row, [bp-8] end row
; registers changed: none
; ---------------------------------------------------------------------
DrawSprite:   push bp
              mov  bp, sp
              sub  sp, 8
              push ax
              push bx
              push cx
              push dx
              push si
              push di
              push es
              mov  es, [fbseg]
              mov  word [bp-2], 0      ; columns 0..16
              mov  word [bp-4], 16
              mov  ax, [bp+12]
              cmp  ax, 0
              jge  ds_cright
              neg  ax
              mov  [bp-2], ax          ; skip columns left of the screen
ds_cright:    mov  ax, [bp+12]
              add  ax, 16
              sub  ax, SCREEN_W        ; columns past the right edge
              jle  ds_rows
              mov  bx, 16
              sub  bx, ax
              mov  [bp-4], bx
ds_rows:      mov  word [bp-6], 0      ; rows 0..height
              mov  ax, [bp+6]
              mov  [bp-8], ax
              mov  ax, [bp+10]
              cmp  ax, 0
              jge  ds_rbottom
              neg  ax
              mov  [bp-6], ax          ; skip rows above the screen
ds_rbottom:   mov  ax, [bp+10]
              add  ax, [bp+6]
              sub  ax, 200             ; rows below the screen
              jle  ds_check
              mov  bx, [bp+6]
              sub  bx, ax
              mov  [bp-8], bx
ds_check:     mov  ax, [bp-2]
              cmp  ax, [bp-4]
              jge  ds_done             ; nothing visible
              mov  ax, [bp-6]
              cmp  ax, [bp-8]
              jge  ds_done
              mov  dx, [bp-6]          ; dx = current sprite row
              mov  ax, [bp+12]
              add  ax, [bp-2]
              push ax                  ; screen x of first column
              mov  ax, [bp+10]
              add  ax, dx
              push ax                  ; screen y of first row
              call ScreenOffset
              mov  di, ax              ; di = first pixel of this row
ds_rowloop:   push di
              mov  si, dx
              mov  cl, 4
              shl  si, cl              ; row * 16
              add  si, [bp+8]          ; start of this sprite row
              mov  cx, [bp-4]
              sub  cx, [bp-2]          ; pixels to draw in this row
              test word [bp+4], 1
              jnz  ds_mirror
              add  si, [bp-2]
              cld
ds_px:        lodsb                    ; al = [si], si + 1
              cmp  al, 0
              je   ds_skip             ; transparent pixel
              mov  [es:di], al
ds_skip:      inc  di
              loop ds_px
              jmp  ds_nextrow
ds_mirror:    add  si, 15
              sub  si, [bp-2]          ; read the row from right to left
ds_mpx:       mov  al, [si]
              dec  si
              cmp  al, 0
              je   ds_mskip
              mov  [es:di], al
ds_mskip:     inc  di
              loop ds_mpx
ds_nextrow:   pop  di
              add  di, SCREEN_W        ; same column, next screen row
              inc  dx
              cmp  dx, [bp-8]
              jl   ds_rowloop
ds_done:      pop  es
              pop  di
              pop  si
              pop  dx
              pop  cx
              pop  bx
              pop  ax
              mov  sp, bp
              pop  bp
              ret  10

; ---------------------------------------------------------------------
; DrawChar - draw one character of the 8x8 font, scaled
; inputs : [bp+12] x, [bp+10] y, [bp+8] character, [bp+6] colour,
;          [bp+4] scale (1, 2 or 3)   registers changed: none
; ---------------------------------------------------------------------
DrawChar:     push bp
              mov  bp, sp
              push ax
              push bx
              push cx
              push dx
              push si
              push di
              push es
              mov  es, [fbseg]
              push word [bp+12]
              push word [bp+10]
              call ScreenOffset
              mov  di, ax
              mov  si, [bp+8]
              and  si, 0x007f
              mov  cl, 3
              shl  si, cl              ; 8 bytes per character
              add  si, font
              mov  dh, 8               ; font rows
dc_row:       mov  dl, [bp+4]          ; draw each row "scale" times
dc_rep:       push di
              mov  ah, [si]            ; bit pattern of this row
              mov  bl, 8               ; bits per row
dc_bit:       mov  cx, [bp+4]
              shl  ah, 1               ; next bit into carry
              jnc  dc_off
              mov  al, [bp+6]
dc_on:        mov  [es:di], al
              inc  di
              loop dc_on
              jmp  dc_nextbit
dc_off:       add  di, cx
dc_nextbit:   dec  bl
              jnz  dc_bit
              pop  di
              add  di, SCREEN_W
              dec  dl
              jnz  dc_rep
              inc  si
              dec  dh
              jnz  dc_row
              pop  es
              pop  di
              pop  si
              pop  dx
              pop  cx
              pop  bx
              pop  ax
              pop  bp
              ret  10

; ---------------------------------------------------------------------
; DrawText - draw a null terminated string
; inputs : [bp+12] x, [bp+10] y, [bp+8] colour, [bp+6] scale,
;          [bp+4] string address   registers changed: none
; ---------------------------------------------------------------------
DrawText:     push bp
              mov  bp, sp
              push ax
              push bx
              push cx
              push si
              mov  si, [bp+4]
              mov  bx, [bp+12]         ; current x
dtx_next:     mov  al, [si]
              cmp  al, 0
              je   dtx_done
              push bx
              push word [bp+10]
              xor  ah, ah
              push ax
              push word [bp+8]
              push word [bp+6]
              call DrawChar
              mov  ax, [bp+6]
              mov  cl, 3
              shl  ax, cl              ; 8 * scale pixels per character
              add  bx, ax
              inc  si
              jmp  dtx_next
dtx_done:     pop  si
              pop  cx
              pop  bx
              pop  ax
              pop  bp
              ret  10

; ---------------------------------------------------------------------
; DrawTextShadow - DrawText with a black shadow one scale step away
; inputs : same as DrawText   registers changed: none
; ---------------------------------------------------------------------
DrawTextShadow:
              push bp
              mov  bp, sp
              push ax
              mov  ax, [bp+12]
              add  ax, [bp+6]
              push ax
              mov  ax, [bp+10]
              add  ax, [bp+6]
              push ax
              mov  ax, C_BLACK
              push ax
              push word [bp+6]
              push word [bp+4]
              call DrawText
              push word [bp+12]
              push word [bp+10]
              push word [bp+8]
              push word [bp+6]
              push word [bp+4]
              call DrawText
              pop  ax
              pop  bp
              ret  10

; ---------------------------------------------------------------------
; NumToStr - 32 bit number to zero padded decimal text in numbuf
;            repeated division by 10, remainders pushed on the stack
;            and popped back in reverse order
; inputs : [bp+8] low word, [bp+6] high word, [bp+4] digits
; outputs: numbuf (null terminated)   registers changed: none
; ---------------------------------------------------------------------
NumToStr:     push bp
              mov  bp, sp
              push ax
              push bx
              push cx
              push dx
              push si
              push di
              mov  si, [bp+8]          ; low word
              mov  bx, [bp+6]          ; high word
              mov  cx, [bp+4]
              mov  di, 10
nts_div:      mov  ax, bx
              xor  dx, dx
              div  di                  ; high word / 10
              mov  bx, ax
              mov  ax, si
              div  di                  ; (remainder:low word) / 10
              mov  si, ax
              add  dl, '0'             ; remainder as ascii digit
              push dx
              loop nts_div
              mov  di, numbuf
              mov  cx, [bp+4]
nts_pop:      pop  dx
              mov  [di], dl
              inc  di
              loop nts_pop
              mov  byte [di], 0
              pop  di
              pop  si
              pop  dx
              pop  cx
              pop  bx
              pop  ax
              pop  bp
              ret  6

; ---------------------------------------------------------------------
; DrawNumber - draw a 16 bit number with a fixed number of digits
; inputs : [bp+12] x, [bp+10] y, [bp+8] colour, [bp+6] value,
;          [bp+4] digits   registers changed: none
; ---------------------------------------------------------------------
DrawNumber:   push bp
              mov  bp, sp
              push ax
              push word [bp+6]
              xor  ax, ax
              push ax
              push word [bp+4]
              call NumToStr
              push word [bp+12]
              push word [bp+10]
              push word [bp+8]
              mov  ax, 1
              push ax
              mov  ax, numbuf
              push ax
              call DrawText
              pop  ax
              pop  bp
              ret  10

; =====================================================================
; map procedures
; =====================================================================

; ---------------------------------------------------------------------
; MapOffset - offset of tile (col, row) = row*60 + col
; inputs : [bp+6] column, [bp+4] row   outputs: AX
; registers changed: AX
; ---------------------------------------------------------------------
MapOffset:    push bp
              mov  bp, sp
              push cx
              push dx
              mov  ax, [bp+4]
              mov  cl, 2
              shl  ax, cl              ; row*4
              mov  dx, ax
              mov  cl, 4
              shl  ax, cl              ; row*64
              sub  ax, dx              ; row*60
              add  ax, [bp+6]
              pop  dx
              pop  cx
              pop  bp
              ret  4

; ---------------------------------------------------------------------
; GetTile - tile code at a world pixel position (working map)
;           left/right of the level counts as ground (a wall),
;           above or below the map counts as sky
; inputs : [bp+6] px, [bp+4] py (signed)   outputs: AX = tile code
; registers changed: AX
; ---------------------------------------------------------------------
GetTile:      push bp
              mov  bp, sp
              push bx
              push cx
              push dx
              mov  ax, [bp+6]
              cmp  ax, 0
              jl   gt_wall
              cmp  ax, LEVEL_PX
              jge  gt_wall
              mov  dx, [bp+4]
              cmp  dx, 0
              jl   gt_sky
              cmp  dx, MAP_H*TILE
              jge  gt_sky
              mov  cl, 4
              shr  ax, cl              ; column = px / 16
              shr  dx, cl              ; row = py / 16
              push ax
              push dx
              call MapOffset
              mov  bx, ax
              mov  al, [workmap+bx]
              xor  ah, ah
              jmp  gt_done
gt_wall:      mov  ax, T_GROUND
              jmp  gt_done
gt_sky:       xor  ax, ax
gt_done:      pop  dx
              pop  cx
              pop  bx
              pop  bp
              ret  4

; ---------------------------------------------------------------------
; SolidAt - is the tile at a world pixel position solid?
; inputs : [bp+6] px, [bp+4] py   outputs: AX = 1 solid, 0 not solid
; registers changed: AX
; ---------------------------------------------------------------------
SolidAt:      push bp
              mov  bp, sp
              push word [bp+6]
              push word [bp+4]
              call GetTile
              cmp  ax, T_GROUND        ; codes 1..10 are solid
              jb   sa_no
              cmp  ax, T_STAIR
              ja   sa_no
              mov  ax, 1
              jmp  sa_done
sa_no:        xor  ax, ax
sa_done:      pop  bp
              ret  4

; ---------------------------------------------------------------------
; SetTile - write a tile code into the working map
; inputs : [bp+8] column, [bp+6] row, [bp+4] code
; registers changed: none
; ---------------------------------------------------------------------
SetTile:      push bp
              mov  bp, sp
              push ax
              push bx
              push word [bp+8]
              push word [bp+6]
              call MapOffset
              mov  bx, ax
              mov  al, [bp+4]
              mov  [workmap+bx], al
              pop  bx
              pop  ax
              pop  bp
              ret  6

; ---------------------------------------------------------------------
; DrawMap - draw the visible 21 tile columns starting at camera/16,
;           shifted left by camera mod 16 for smooth scrolling
; inputs : none   locals: [bp-2] first column, [bp-4] first x,
;          [bp-6] current column   registers changed: none
; ---------------------------------------------------------------------
DrawMap:      push bp
              mov  bp, sp
              sub  sp, 6
              push ax
              push bx
              push cx
              push dx
              push si
              push di
              mov  ax, [camera]
              mov  bx, ax
              mov  cl, 4
              shr  ax, cl              ; first column = camera / 16
              mov  [bp-2], ax
              and  bx, 15              ; camera mod 16
              neg  bx
              mov  [bp-4], bx          ; first column starts at -(mod)
              xor  si, si              ; screen column 0..20
dm_col:       mov  ax, [bp-2]
              add  ax, si
              cmp  ax, MAP_W
              jae  dm_done
              mov  [bp-6], ax
              mov  dx, 1               ; row 0 is the HUD
              push ax
              push dx
              call MapOffset
              mov  bx, ax              ; bx = offset of (column, row 1)
dm_row:       mov  al, [workmap+bx]
              cmp  al, T_SKY
              jne  dm_tile
              cmp  dx, 10              ; ground rows are not cleared,
              jb   dm_next             ; so a pit needs a sky tile there
              mov  di, art_sky
              jmp  dm_draw
dm_tile:      xor  ah, ah
              mov  di, ax
              shl  di, 1
              mov  di, [tileart+di]
              cmp  al, T_GROUND
              jne  dm_pole
              cmp  byte [workmap+bx-MAP_W], T_GROUND
              je   dm_draw
              mov  di, art_grass       ; top layer of ground gets grass
              jmp  dm_draw
dm_pole:      cmp  al, T_POLE
              jne  dm_draw
              cmp  byte [workmap+bx-MAP_W], T_POLE
              je   dm_draw
              mov  di, art_poletop     ; top of the pole gets the flag
dm_draw:      mov  ax, si
              mov  cl, 4
              shl  ax, cl
              add  ax, [bp-4]
              push ax                  ; screen x
              mov  ax, dx
              shl  ax, cl
              push ax                  ; screen y
              push di
              call DrawTile
dm_next:      add  bx, MAP_W           ; same column, next row
              inc  dx
              cmp  dx, MAP_H
              jb   dm_row
              inc  si
              cmp  si, 21
              jb   dm_col
dm_done:      pop  di
              pop  si
              pop  dx
              pop  cx
              pop  bx
              pop  ax
              mov  sp, bp
              pop  bp
              ret

; ---------------------------------------------------------------------
; ResetLevel - restore map and enemies, put the hero at the start
; inputs : none   registers changed: none
; ---------------------------------------------------------------------
ResetLevel:   push cx
              push si
              push di
              push es
              push ds
              pop  es
              cld
              mov  si, origmap
              mov  di, workmap
              mov  cx, MAP_SIZE
              rep  movsb               ; original map -> working map
              mov  si, origenemies
              mov  di, enemies
              mov  cx, ENEMY_BYTES
              rep  movsb               ; enemy start table -> enemies
              mov  byte [it_act], 0
              mov  byte [pop_t], 0
              mov  byte [hx_f], 0
              mov  word [hx], START_X
              mov  byte [hy_f], 0
              mov  word [hy], START_Y
              mov  word [hvx], 0
              mov  word [hvy], 0
              mov  byte [onground], 1
              mov  byte [facing], 0
              mov  byte [form], 1
              mov  word [invuln], 0
              mov  word [chain], 0
              mov  byte [jumpbuf], 0
              mov  byte [coyote], COYOTE_TIME
              mov  byte [jumptime], JUMP_MIN
              mov  word [time], START_TIME
              mov  word [secacc], 0
              mov  word [camera], 0
              mov  byte [flaghit], 0
              mov  byte [winphase], 0
              pop  es
              pop  di
              pop  si
              pop  cx
              ret

; ---------------------------------------------------------------------
; NewGame - score, coins and lives to their start values, reset level
; inputs : none   registers changed: none
; ---------------------------------------------------------------------
NewGame:      mov  word [score], 0
              mov  word [score+2], 0
              mov  word [coins], 0
              mov  word [lives], START_LIVES
              call ResetLevel
              ret

; =====================================================================
; scoring procedures
; =====================================================================

; ---------------------------------------------------------------------
; AddScore - add points to the 32 bit score, clamp at 999999
; inputs : [bp+4] points   registers changed: none
; ---------------------------------------------------------------------
AddScore:     push bp
              mov  bp, sp
              push ax
              mov  ax, [bp+4]
              add  [score], ax
              adc  word [score+2], 0
              cmp  word [score+2], 0x000f   ; 999999 = 000F423Fh
              jb   as_done
              ja   as_clamp
              cmp  word [score], 0x423f
              jbe  as_done
as_clamp:     mov  word [score], 0x423f
              mov  word [score+2], 0x000f
as_done:      pop  ax
              pop  bp
              ret  2

; ---------------------------------------------------------------------
; AddLife - one more life, never more than 99
; inputs : none   registers changed: none
; ---------------------------------------------------------------------
AddLife:      cmp  word [lives], 99
              jae  al_done
              inc  word [lives]
al_done:      ret

; ---------------------------------------------------------------------
; AddCoin - one more coin; 100 coins give a life and reset to 0
; inputs : none   registers changed: none
; ---------------------------------------------------------------------
AddCoin:      inc  word [coins]
              cmp  word [coins], 100
              jb   ac_done
              mov  word [coins], 0
              call AddLife
ac_done:      ret

; ---------------------------------------------------------------------
; ChainScore - points for a stomp from the chain table, 11th+ = 1-UP
; inputs : none   registers changed: none
; ---------------------------------------------------------------------
ChainScore:   push ax
              push bx
              mov  bx, [chain]
              cmp  bx, 10
              jb   cs_points
              call AddLife
              jmp  cs_count
cs_points:    shl  bx, 1               ; word table
              mov  ax, [chaintable+bx]
              push ax
              call AddScore
cs_count:     cmp  word [chain], 10
              jae  cs_done
              inc  word [chain]
cs_done:      pop  bx
              pop  ax
              ret

; =====================================================================
; hero procedures
; =====================================================================

; ---------------------------------------------------------------------
; HeroHeight - 16 for the small form, 32 for the big form
; inputs : none   outputs: AX   registers changed: AX
; ---------------------------------------------------------------------
HeroHeight:   mov  ax, 16
              cmp  byte [form], 2
              jne  hh_done
              mov  ax, 32
hh_done:      ret

; ---------------------------------------------------------------------
; AddVel - add an 8.8 velocity to a position stored as a fraction byte
;          followed by a whole pixel word
; inputs : [bp+6] address of the position, [bp+4] velocity
; registers changed: none
; ---------------------------------------------------------------------
AddVel:       push bp
              mov  bp, sp
              push ax
              push bx
              mov  bx, [bp+6]
              mov  ax, [bp+4]
              add  [bx], al            ; fractions
              mov  al, ah
              cbw                      ; whole part with its sign
              adc  [bx+1], ax          ; whole pixels plus the carry
              pop  bx
              pop  ax
              pop  bp
              ret  4

; ---------------------------------------------------------------------
; Accelerate - speed up towards a limit (positive direction)
; inputs : [bp+6] velocity, [bp+4] limit   outputs: AX new velocity
; registers changed: AX
; ---------------------------------------------------------------------
Accelerate:   push bp
              mov  bp, sp
              mov  ax, [bp+6]
              cmp  ax, 0
              jge  acc_pos
              add  ax, BRAKE           ; moving the other way: brake
              jmp  acc_done
acc_pos:      cmp  ax, [bp+4]
              jge  acc_over
              add  ax, ACCEL
              cmp  ax, [bp+4]
              jle  acc_done
              mov  ax, [bp+4]
              jmp  acc_done
acc_over:     sub  ax, FRICTION        ; above the limit (run released)
              cmp  ax, [bp+4]
              jge  acc_done
              mov  ax, [bp+4]
acc_done:     pop  bp
              ret  4

; ---------------------------------------------------------------------
; Friction - slow a velocity down towards zero
; inputs : [bp+4] velocity   outputs: AX new velocity
; registers changed: AX
; ---------------------------------------------------------------------
Friction:     push bp
              mov  bp, sp
              mov  ax, [bp+4]
              cmp  ax, 0
              je   fr2_done
              jl   fr2_neg
              sub  ax, FRICTION
              jge  fr2_done
              xor  ax, ax
              jmp  fr2_done
fr2_neg:      add  ax, FRICTION
              jle  fr2_done
              xor  ax, ax
fr2_done:     pop  bp
              ret  2

; ---------------------------------------------------------------------
; HeroWallAt - is any tile solid in column px over the hero's height?
; inputs : [bp+4] px   outputs: AX = 1 solid   registers changed: AX
; ---------------------------------------------------------------------
HeroWallAt:   push bp
              mov  bp, sp
              push bx
              push cx
              call HeroHeight
              mov  cx, ax
              mov  bx, [hy]
              push word [bp+4]
              push bx                  ; top of the hero
              call SolidAt
              cmp  ax, 0
              jne  hw_yes
              push word [bp+4]
              mov  ax, bx
              add  ax, 15
              push ax                  ; 15 pixels lower
              call SolidAt
              cmp  ax, 0
              jne  hw_yes
              cmp  cx, 32
              jne  hw_no
              push word [bp+4]
              mov  ax, bx
              add  ax, 31
              push ax                  ; bottom of the big hero
              call SolidAt
              cmp  ax, 0
              jne  hw_yes
hw_no:        xor  ax, ax
              jmp  hw_done
hw_yes:       mov  ax, 1
hw_done:      pop  cx
              pop  bx
              pop  bp
              ret  2

; ---------------------------------------------------------------------
; Bounce - hero bounces up after a stomp (higher with jump held)
; inputs : none   registers changed: none
; ---------------------------------------------------------------------
Bounce:       push ax
              mov  word [hvy], BOUNCE_V
              call JumpHeld
              cmp  ax, 0
              je   bo_done
              mov  word [hvy], BOUNCE_HI
bo_done:      mov  byte [onground], 0
              mov  byte [coyote], 0
              mov  byte [jumptime], 0  ; bounce keeps its minimum height
              pop  ax
              ret

; ---------------------------------------------------------------------
; JumpHeld - is a jump key (Space or Up arrow) held down?
; inputs : none   outputs: AX = 1 held, 0 not held   registers: AX
; ---------------------------------------------------------------------
JumpHeld:     mov  al, [keys+KEY_SPACE]
              or   al, [keys+KEY_UP]
              xor  ah, ah
              ret

; ---------------------------------------------------------------------
; KillHero - start the death sequence
; inputs : [bp+4] 1 = fell in a pit (no hop), 0 = other death
; registers changed: none
; ---------------------------------------------------------------------
KillHero:     push bp
              mov  bp, sp
              push ax
              mov  ax, ST_DYING
              push ax
              call SetState
              mov  word [hvx], 0
              mov  word [invuln], 0
              cmp  word [bp+4], 0
              jne  kh_done
              mov  word [hvy], DEATH_V ; hop up, then fall
kh_done:      pop  ax
              pop  bp
              ret  2

; ---------------------------------------------------------------------
; HurtHero - enemy contact: big becomes small (2 s blink), small dies
; inputs : none   registers changed: none
; ---------------------------------------------------------------------
HurtHero:     push ax
              cmp  word [invuln], 0
              jne  hu_done
              cmp  byte [form], 2
              jne  hu_die
              mov  byte [form], 1
              add  word [hy], 16       ; keep the feet in place
              mov  word [invuln], INVULN_TIME
              jmp  hu_done
hu_die:       xor  ax, ax
              push ax
              call KillHero
hu_done:      pop  ax
              ret

; ---------------------------------------------------------------------
; HitBlock - the hero's head hit tile (col, row) from below
; inputs : [bp+6] column, [bp+4] row   registers changed: none
; ---------------------------------------------------------------------
HitBlock:     push bp
              mov  bp, sp
              push ax
              push bx
              push cx
              push word [bp+6]
              push word [bp+4]
              call MapOffset
              mov  bx, ax
              mov  al, [workmap+bx]
              mov  cl, 4
              cmp  al, T_BRICK
              je   hb_brick
              cmp  al, T_QCOIN
              je   hb_coin
              cmp  al, T_QPOWER
              je   hb_power
              jmp  hb_done
hb_brick:     cmp  byte [form], 2      ; only the big hero breaks bricks
              jne  hb_done
              mov  byte [workmap+bx], T_SKY
              mov  ax, 50
              push ax
              call AddScore
              jmp  hb_done
hb_coin:      mov  byte [workmap+bx], T_EMPTY
              mov  ax, 200
              push ax
              call AddScore
              call AddCoin
              mov  ax, [bp+6]
              shl  ax, cl
              mov  [pop_x], ax         ; coin pops out above the block
              mov  ax, [bp+4]
              shl  ax, cl
              sub  ax, 16
              mov  [pop_y], ax
              mov  byte [pop_t], 12
              jmp  hb_done
hb_power:     mov  byte [workmap+bx], T_EMPTY
              mov  ax, [bp+6]
              shl  ax, cl
              mov  [it_x], ax          ; gem appears on top of the block
              mov  byte [it_xf], 0
              mov  ax, [bp+4]
              shl  ax, cl
              sub  ax, 16
              mov  [it_y], ax
              mov  byte [it_yf], 0
              mov  word [it_vy], 0
              mov  byte [it_dir], 0
              mov  byte [it_act], 1
hb_done:      pop  cx
              pop  bx
              pop  ax
              pop  bp
              ret  4

; ---------------------------------------------------------------------
; UpdateHero - input, speed, jump, gravity and tile collision
;              (horizontal first, then vertical)
; inputs : none   registers changed: none
; ---------------------------------------------------------------------
UpdateHero:   push ax
              push bx
              push cx
              push dx
              mov  dx, WALK_MAX        ; speed limit
              cmp  byte [keys+KEY_LSHIFT], 0
              je   uh_keys
              mov  dx, RUN_MAX
uh_keys:      mov  al, [keys+KEY_LEFT]
              mov  ah, [keys+KEY_RIGHT]
              cmp  al, ah
              je   uh_friction         ; none or both held
              cmp  ah, 1
              je   uh_right
              mov  byte [facing], 1    ; left: accelerate the negated speed
              mov  ax, [hvx]
              neg  ax
              push ax
              push dx
              call Accelerate
              neg  ax
              mov  [hvx], ax
              jmp  uh_jump
uh_right:     mov  byte [facing], 0
              push word [hvx]
              push dx
              call Accelerate
              mov  [hvx], ax
              jmp  uh_jump
uh_friction:  push word [hvx]
              call Friction
              mov  [hvx], ax
uh_jump:      mov  al, [hits+KEY_SPACE] ; a new press of Space or Up
              or   al, [hits+KEY_UP]
              mov  byte [hits+KEY_SPACE], 0
              mov  byte [hits+KEY_UP], 0
              cmp  al, 0
              je   uh_buffer
              mov  byte [jumpbuf], JUMP_BUFFER ; remember it a few frames
uh_buffer:    cmp  byte [jumpbuf], 0
              je   uh_cut
              dec  byte [jumpbuf]
              cmp  byte [coyote], 0    ; on the ground (or just left it)?
              je   uh_cut
              mov  word [hvy], JUMP_V  ; start the jump
              mov  byte [onground], 0
              mov  byte [coyote], 0    ; no second jump in the air
              mov  byte [jumpbuf], 0
              mov  byte [jumptime], 0
uh_cut:       cmp  byte [jumptime], JUMP_MIN
              jae  uh_cutnow
              inc  byte [jumptime]     ; minimum hop not reached yet
              jmp  uh_gravity
uh_cutnow:    call JumpHeld
              cmp  ax, 0
              jne  uh_gravity          ; still held: full jump
              mov  ax, [hvy]
              cmp  ax, JUMP_CUT        ; rising faster than the cut-off?
              jge  uh_gravity
              mov  word [hvy], JUMP_CUT
uh_gravity:   mov  ax, [hvy]
              add  ax, GRAVITY
              cmp  ax, FALL_MAX
              jle  uh_gok
              mov  ax, FALL_MAX
uh_gok:       mov  [hvy], ax
              call HeroHeight
              mov  cx, ax              ; cx = hero height from here on
              mov  ax, [hy]
              add  ax, cx
              mov  [prevfeet], ax      ; for the stomp test
; ----- horizontal movement -----
              mov  ax, hx_f
              push ax
              push word [hvx]
              call AddVel
              cmp  word [hvx], 0
              je   uh_limit
              jl   uh_leftwall
              mov  ax, [hx]
              add  ax, 13              ; right side of the hitbox
              push ax
              call HeroWallAt
              cmp  ax, 0
              je   uh_limit
              mov  ax, [hx]
              add  ax, 13
              push cx
              mov  cl, 4
              shr  ax, cl
              shl  ax, cl              ; left edge of the wall tile
              pop  cx
              sub  ax, 14
              mov  [hx], ax
              mov  byte [hx_f], 0
              mov  word [hvx], 0
              jmp  uh_limit
uh_leftwall:  mov  ax, [hx]
              add  ax, 2               ; left side of the hitbox
              push ax
              call HeroWallAt
              cmp  ax, 0
              je   uh_limit
              mov  ax, [hx]
              add  ax, 2
              push cx
              mov  cl, 4
              shr  ax, cl
              inc  ax
              shl  ax, cl              ; right edge of the wall tile
              pop  cx
              sub  ax, 2
              mov  [hx], ax
              mov  byte [hx_f], 0
              mov  word [hvx], 0
uh_limit:     cmp  word [hx], HERO_MAXX
              jle  uh_vertical
              mov  word [hx], HERO_MAXX
              mov  byte [hx_f], 0
              mov  word [hvx], 0
; ----- vertical movement -----
uh_vertical:  mov  ax, hy_f
              push ax
              push word [hvy]
              call AddVel
              cmp  word [hvy], 0
              jl   uh_up
              mov  bx, [hy]
              add  bx, cx              ; one pixel below the feet
              mov  ax, [hx]
              add  ax, 2
              push ax
              push bx
              call SolidAt
              cmp  ax, 0
              jne  uh_land
              mov  ax, [hx]
              add  ax, 13
              push ax
              push bx
              call SolidAt
              cmp  ax, 0
              jne  uh_land
              mov  byte [onground], 0
              cmp  byte [coyote], 0    ; walked off a ledge: the jump is
              je   uh_air              ; still allowed for a few frames
              dec  byte [coyote]
uh_air:       jmp  uh_done
uh_land:      mov  byte [coyote], COYOTE_TIME
              mov  ax, bx
              push cx
              mov  cl, 4
              shr  ax, cl
              shl  ax, cl              ; top of the floor tile
              pop  cx
              sub  ax, cx
              mov  [hy], ax
              mov  byte [hy_f], 0
              mov  word [hvy], 0
              mov  byte [onground], 1
              mov  word [chain], 0     ; landing ends the stomp chain
              jmp  uh_done
uh_up:        mov  byte [onground], 0
              mov  bx, [hy]            ; head
              mov  ax, [hx]
              add  ax, 8               ; centre of the head first
              push ax
              push bx
              call SolidAt
              mov  dx, 8
              cmp  ax, 0
              jne  uh_head
              mov  ax, [hx]
              add  ax, 2
              push ax
              push bx
              call SolidAt
              mov  dx, 2
              cmp  ax, 0
              jne  uh_head
              mov  ax, [hx]
              add  ax, 13
              push ax
              push bx
              call SolidAt
              mov  dx, 13
              cmp  ax, 0
              je   uh_done
uh_head:      mov  ax, bx
              push cx
              mov  cl, 4
              shr  ax, cl
              inc  ax
              shl  ax, cl              ; bottom of the block above
              pop  cx
              mov  [hy], ax
              mov  byte [hy_f], 0
              mov  word [hvy], 0       ; start falling
              mov  ax, [hx]
              add  ax, dx
              push cx
              mov  cl, 4
              shr  ax, cl              ; column of the block
              mov  dx, bx
              shr  dx, cl              ; row of the block
              pop  cx
              push ax
              push dx
              call HitBlock
uh_done:      pop  dx
              pop  cx
              pop  bx
              pop  ax
              ret

; ---------------------------------------------------------------------
; TilePoint - collect a coin or note the flag pole at one hitbox point
; inputs : [bp+6] px, [bp+4] py   registers changed: none
; ---------------------------------------------------------------------
TilePoint:    push bp
              mov  bp, sp
              push ax
              push bx
              push cx
              push word [bp+6]
              push word [bp+4]
              call GetTile
              mov  cl, 4
              cmp  ax, T_COIN
              je   tp_coin
              cmp  ax, T_POLE
              jne  tp_done
              mov  byte [flaghit], 1
              mov  ax, [bp+6]
              shr  ax, cl
              mov  [flagcol], ax
              jmp  tp_done
tp_coin:      mov  ax, [bp+6]
              shr  ax, cl
              push ax                  ; column
              mov  ax, [bp+4]
              shr  ax, cl
              push ax                  ; row
              xor  ax, ax
              push ax                  ; becomes sky
              call SetTile
              mov  ax, 200
              push ax
              call AddScore
              call AddCoin
tp_done:      pop  cx
              pop  bx
              pop  ax
              pop  bp
              ret  4

; ---------------------------------------------------------------------
; CheckHeroTiles - coins and flag pole under the hero's hitbox
; inputs : none   registers changed: none
; ---------------------------------------------------------------------
CheckHeroTiles:
              push ax
              push bx
              push cx
              push dx
              call HeroHeight
              mov  cx, ax
              mov  bx, [hx]
              add  bx, 2               ; left x of the hitbox
              mov  dx, [hx]
              add  dx, 13              ; right x of the hitbox
              push bx
              push word [hy]
              call TilePoint
              push dx
              push word [hy]
              call TilePoint
              mov  ax, [hy]
              add  ax, cx
              dec  ax                  ; bottom row of the hero
              push bx
              push ax
              call TilePoint
              push dx
              push ax
              call TilePoint
              cmp  cx, 32
              jne  ct_done
              mov  ax, [hy]
              add  ax, 15              ; middle of the big hero
              push bx
              push ax
              call TilePoint
              push dx
              push ax
              call TilePoint
ct_done:      pop  dx
              pop  cx
              pop  bx
              pop  ax
              ret

; ---------------------------------------------------------------------
; UpdateCamera - follow the hero past screen x 160, never move back,
;                stop at the end of the level, wall at the left edge
; inputs : none   registers changed: none
; ---------------------------------------------------------------------
UpdateCamera: push ax
              mov  ax, [hx]
              sub  ax, [camera]        ; screen x of the hero
              cmp  ax, CAM_FOLLOW
              jle  ca_wall
              mov  ax, [hx]
              sub  ax, CAM_FOLLOW      ; new camera
              cmp  ax, CAM_MAX
              jle  ca_max
              mov  ax, CAM_MAX
ca_max:       cmp  ax, [camera]
              jle  ca_wall             ; never decrease the camera
              mov  [camera], ax
ca_wall:      mov  ax, [hx]
              cmp  ax, [camera]
              jge  ca_done
              mov  ax, [camera]        ; invisible wall at the left
              mov  [hx], ax
              mov  byte [hx_f], 0
              mov  word [hvx], 0
ca_done:      pop  ax
              ret

; ---------------------------------------------------------------------
; UpdateClock - count real seconds from the timer ticks
; inputs : none   registers changed: none
; ---------------------------------------------------------------------
UpdateClock:  push ax
              mov  ax, [elapsed]
              add  [secacc], ax
uk_loop:      cmp  word [secacc], TICKS_SEC
              jb   uk_done
              sub  word [secacc], TICKS_SEC
              cmp  word [time], 0
              je   uk_loop
              dec  word [time]
              jnz  uk_loop
              xor  ax, ax              ; time is up
              push ax
              call KillHero
uk_done:      pop  ax
              ret

; ---------------------------------------------------------------------
; StartWin - the hero touched the flag pole: points by height
; inputs : none   registers changed: none
; ---------------------------------------------------------------------
StartWin:     push ax
              push bx
              push cx
              call HeroHeight
              add  ax, [hy]
              dec  ax                  ; bottom pixel of the hero
              mov  cl, 4
              shr  ax, cl              ; map row of the feet
              mov  bx, 5000
              cmp  ax, 3
              jbe  sw_points
              mov  bx, 2000
              cmp  ax, 4
              je   sw_points
              mov  bx, 800
              cmp  ax, 5
              je   sw_points
              mov  bx, 400
              cmp  ax, 7
              jbe  sw_points
              mov  bx, 100
sw_points:    push bx
              call AddScore
              mov  ax, ST_WIN
              push ax
              call SetState
              mov  byte [winphase], 0
              mov  ax, [flagcol]
              shl  ax, cl
              sub  ax, 6               ; hug the pole
              mov  [hx], ax
              mov  word [hvx], 0
              mov  word [hvy], 0
              mov  byte [facing], 0
              pop  cx
              pop  bx
              pop  ax
              ret

; =====================================================================
; enemy and item procedures
; =====================================================================

; ---------------------------------------------------------------------
; EnemyFall - gravity and landing for one enemy record
; inputs : [bp+4] record address   registers changed: none
; ---------------------------------------------------------------------
EnemyFall:    push bp
              mov  bp, sp
              push ax
              push bx
              push cx
              push si
              mov  si, [bp+4]
              mov  ax, [si+E_VY]
              add  ax, GRAVITY
              cmp  ax, FALL_MAX
              jle  ef_vok
              mov  ax, FALL_MAX
ef_vok:       mov  [si+E_VY], ax
              mov  ax, si
              add  ax, E_YF
              push ax
              push word [si+E_VY]
              call AddVel
              cmp  word [si+E_Y], PIT_Y
              jl   ef_land
              mov  byte [si+E_TYPE], 0 ; fell out of the map
              jmp  ef_done
ef_land:      mov  bx, [si+E_Y]
              add  bx, 16              ; one pixel below the feet
              mov  ax, [si+E_X]
              add  ax, 2
              push ax
              push bx
              call SolidAt
              cmp  ax, 0
              jne  ef_floor
              mov  ax, [si+E_X]
              add  ax, 13
              push ax
              push bx
              call SolidAt
              cmp  ax, 0
              je   ef_done
ef_floor:     mov  ax, bx
              mov  cl, 4
              shr  ax, cl
              shl  ax, cl
              sub  ax, 16
              mov  [si+E_Y], ax
              mov  byte [si+E_YF], 0
              mov  word [si+E_VY], 0
ef_done:      pop  si
              pop  cx
              pop  bx
              pop  ax
              pop  bp
              ret  2

; ---------------------------------------------------------------------
; EnemyBlocked - is another enemy in front of this walking enemy?
; inputs : [bp+4] record address   outputs: AX = 1 blocked
; registers changed: AX
; ---------------------------------------------------------------------
EnemyBlocked: push bp
              mov  bp, sp
              push bx
              push si
              push di
              mov  si, [bp+4]
              mov  di, enemies
eb_loop:      cmp  di, si
              je   eb_next
              mov  bl, [di+E_TYPE]
              cmp  bl, 0
              je   eb_next
              mov  bh, [di+E_STATE]
              cmp  bh, ES_WALK
              je   eb_test
              cmp  bh, ES_STILL        ; a still shell blocks too
              jne  eb_next
              cmp  bl, ET_BUG
              jne  eb_next
eb_test:      push word [si+E_X]
              push word [si+E_Y]
              mov  ax, 16
              push ax
              push ax
              push word [di+E_X]
              push word [di+E_Y]
              push ax
              push ax
              call Overlap
              cmp  ax, 0
              je   eb_next
              mov  ax, [di+E_X]
              cmp  byte [si+E_DIR], 0
              jne  eb_left
              cmp  ax, [si+E_X]        ; moving right: other is ahead?
              jge  eb_yes
              jmp  eb_next
eb_left:      cmp  ax, [si+E_X]        ; moving left: other is ahead?
              jle  eb_yes
eb_next:      add  di, ENEMY_SIZE
              cmp  di, enemies+ENEMY_BYTES
              jb   eb_loop
              xor  ax, ax
              jmp  eb_done
eb_yes:       mov  ax, 1
eb_done:      pop  di
              pop  si
              pop  bx
              pop  bp
              ret  2

; ---------------------------------------------------------------------
; ShellHits - a sliding shell removes every enemy it touches (+500)
; inputs : [bp+4] record address of the shell   registers changed: none
; ---------------------------------------------------------------------
ShellHits:    push bp
              mov  bp, sp
              push ax
              push bx
              push si
              push di
              mov  si, [bp+4]
              mov  di, enemies
sh_loop:      cmp  di, si
              je   sh_next
              mov  bl, [di+E_TYPE]
              cmp  bl, 0
              je   sh_next
              mov  bh, [di+E_STATE]
              cmp  bh, ES_WAIT
              je   sh_next
              cmp  bh, ES_STILL
              jne  sh_test
              cmp  bl, ET_WALKER       ; flat walkers are already beaten
              je   sh_next
sh_test:      push word [si+E_X]
              push word [si+E_Y]
              mov  ax, 16
              push ax
              push ax
              push word [di+E_X]
              push word [di+E_Y]
              push ax
              push ax
              call Overlap
              cmp  ax, 0
              je   sh_next
              mov  byte [di+E_TYPE], 0 ; enemy removed
              mov  ax, 500
              push ax
              call AddScore
sh_next:      add  di, ENEMY_SIZE
              cmp  di, enemies+ENEMY_BYTES
              jb   sh_loop
              pop  di
              pop  si
              pop  bx
              pop  ax
              pop  bp
              ret  2

; ---------------------------------------------------------------------
; UpdateEnemy - activation, walking, turning, falling, removal
; inputs : [bp+4] record address   registers changed: none
; ---------------------------------------------------------------------
UpdateEnemy:  push bp
              mov  bp, sp
              push ax
              push bx
              push cx
              push dx
              push si
              mov  si, [bp+4]
              cmp  byte [si+E_TYPE], 0
              je   ue_exit
              mov  ax, [si+E_X]
              add  ax, 48
              cmp  ax, [camera]        ; more than 32 px left of screen?
              jb   ue_gone
              mov  al, [si+E_STATE]
              cmp  al, ES_WAIT
              jne  ue_active
              mov  ax, [camera]
              add  ax, SCREEN_W+16     ; within one tile of the screen
              cmp  [si+E_X], ax
              jae  ue_exit
              mov  byte [si+E_STATE], ES_WALK
ue_exit:      jmp  ue_done             ; conditional jumps are short only,
ue_gone:      jmp  ue_remove           ; so far targets go through here
ue_active:    cmp  al, ES_STILL
              jne  ue_moving
              cmp  byte [si+E_TYPE], ET_WALKER
              je   ue_flat
              jmp  ue_fall             ; still shell only falls
ue_flat:      dec  byte [si+E_TIMER]   ; flat walker disappears later
              jnz  ue_exit
              jmp  ue_remove
ue_moving:    cmp  byte [si+E_TIMER], 0
              je   ue_speed
              dec  byte [si+E_TIMER]   ; kick grace of a sliding shell
ue_speed:     mov  dx, [si+E_SPEED]
              cmp  byte [si+E_DIR], 0
              je   ue_move
              neg  dx                  ; moving left
ue_move:      push word [si+E_X]       ; remember the old position
              mov  bl, [si+E_XF]
              push bx
              mov  ax, si
              add  ax, E_XF
              push ax
              push dx
              call AddVel
              mov  bx, [si+E_X]
              add  bx, 14              ; front edge when moving right
              cmp  byte [si+E_DIR], 0
              je   ue_front
              mov  bx, [si+E_X]
              inc  bx                  ; front edge when moving left
ue_front:     push bx
              push word [si+E_Y]
              call SolidAt
              cmp  ax, 0
              jne  ue_turn
              mov  ax, [si+E_Y]
              add  ax, 15
              push bx
              push ax
              call SolidAt
              cmp  ax, 0
              jne  ue_turn
              cmp  byte [si+E_STATE], ES_WALK
              jne  ue_slide
              cmp  byte [si+E_TYPE], ET_BUG
              jne  ue_others           ; walkers walk off ledges
              mov  ax, [si+E_X]        ; shellbug turns at edges,
              add  ax, 8               ; but only while on the ground
              push ax
              mov  ax, [si+E_Y]
              add  ax, 16
              push ax
              call SolidAt
              cmp  ax, 0
              je   ue_others
              mov  ax, [si+E_Y]
              add  ax, 16
              push bx
              push ax
              call SolidAt
              cmp  ax, 0
              je   ue_turn             ; no floor in front
ue_others:    push si
              call EnemyBlocked
              cmp  ax, 0
              jne  ue_turn
              jmp  ue_keep
ue_slide:     push si
              call ShellHits
ue_keep:      pop  bx                  ; drop the saved position
              pop  ax
              jmp  ue_fall
ue_turn:      pop  bx                  ; go back to the old position
              mov  [si+E_XF], bl
              pop  ax
              mov  [si+E_X], ax
              xor  byte [si+E_DIR], 1  ; and turn around
ue_fall:      push si
              call EnemyFall
              jmp  ue_done
ue_remove:    mov  byte [si+E_TYPE], 0
ue_done:      pop  si
              pop  dx
              pop  cx
              pop  bx
              pop  ax
              pop  bp
              ret  2

; ---------------------------------------------------------------------
; UpdateEnemies - walk through the enemy table
; inputs : none   registers changed: none
; ---------------------------------------------------------------------
UpdateEnemies:
              push si
              mov  si, enemies
uen_loop:     push si
              call UpdateEnemy
              add  si, ENEMY_SIZE
              cmp  si, enemies+ENEMY_BYTES
              jb   uen_loop
              pop  si
              ret

; ---------------------------------------------------------------------
; Overlap - rectangle overlap test (signed coordinates)
; inputs : [bp+18] x1, [bp+16] y1, [bp+14] w1, [bp+12] h1,
;          [bp+10] x2, [bp+8] y2, [bp+6] w2, [bp+4] h2
; outputs: AX = 1 if the rectangles overlap   registers changed: AX
; ---------------------------------------------------------------------
Overlap:      push bp
              mov  bp, sp
              push bx
              mov  bx, [bp+10]
              add  bx, [bp+6]
              cmp  [bp+18], bx         ; x1 < x2 + w2 ?
              jge  ov_no
              mov  bx, [bp+18]
              add  bx, [bp+14]
              cmp  [bp+10], bx         ; x2 < x1 + w1 ?
              jge  ov_no
              mov  bx, [bp+8]
              add  bx, [bp+4]
              cmp  [bp+16], bx         ; y1 < y2 + h2 ?
              jge  ov_no
              mov  bx, [bp+16]
              add  bx, [bp+12]
              cmp  [bp+8], bx          ; y2 < y1 + h1 ?
              jge  ov_no
              mov  ax, 1
              jmp  ov_done
ov_no:        xor  ax, ax
ov_done:      pop  bx
              pop  bp
              ret  16

; ---------------------------------------------------------------------
; CheckHeroEnemies - stomp, kick or hurt for every touching enemy
; inputs : none   registers changed: none
; ---------------------------------------------------------------------
CheckHeroEnemies:
              push ax
              push cx
              push dx
              push si
              call HeroHeight
              mov  cx, ax
              mov  si, enemies
che_loop:     cmp  byte [state], ST_PLAY
              je   che_alive
              jmp  che_done            ; the hero has died
che_alive:    mov  al, [si+E_TYPE]
              cmp  al, 0
              je   che_skip
              mov  ah, [si+E_STATE]
              cmp  ah, ES_WAIT
              je   che_skip
              cmp  al, ET_WALKER
              jne  che_box
              cmp  ah, ES_STILL        ; flat walker: no contact
              jne  che_box
che_skip:     jmp  che_next
che_box:      mov  ax, [hx]
              add  ax, 2
              push ax                  ; hero hitbox 12 x height
              push word [hy]
              mov  ax, 12
              push ax
              push cx
              mov  ax, [si+E_X]
              add  ax, 2
              push ax                  ; enemy hitbox 12 x 14
              mov  ax, [si+E_Y]
              add  ax, 2
              push ax
              mov  ax, 12
              push ax
              mov  ax, 14
              push ax
              call Overlap
              cmp  ax, 0
              je   che_skip
              xor  dl, dl              ; dl = 1 for a stomp
              cmp  word [hvy], 0
              jle  che_cases           ; not moving down
              mov  ax, [si+E_Y]
              add  ax, 8
              cmp  [prevfeet], ax      ; feet were above the upper half?
              jg   che_cases
              mov  dl, 1
che_cases:    mov  ah, [si+E_STATE]
              cmp  ah, ES_WALK
              je   che_walk
              cmp  ah, ES_STILL
              je   che_kick
              cmp  byte [si+E_TIMER], 0 ; sliding shell
              jne  che_next            ; just kicked, ignore the hero
              cmp  dl, 1
              jne  che_hurt
              mov  byte [si+E_STATE], ES_STILL ; stomp stops the shell
              jmp  che_stomp
che_walk:     cmp  dl, 1
              jne  che_hurt
              mov  byte [si+E_STATE], ES_STILL ; flat walker / still shell
              mov  byte [si+E_TIMER], FLAT_TIME
              jmp  che_stomp
che_kick:     mov  byte [si+E_STATE], ES_SLIDE
              mov  byte [si+E_TIMER], KICK_GRACE
              mov  word [si+E_SPEED], SHELL_SPD
              mov  byte [si+E_DIR], 0  ; slide away from the hero
              mov  ax, [hx]
              cmp  ax, [si+E_X]
              jl   che_kpts
              mov  byte [si+E_DIR], 1
che_kpts:     mov  ax, 400
              push ax
              call AddScore
              cmp  dl, 1
              jne  che_next
              call Bounce
              mov  ax, [si+E_Y]
              sub  ax, cx
              mov  [hy], ax
              jmp  che_next
che_stomp:    call ChainScore
              call Bounce
              mov  ax, [si+E_Y]
              sub  ax, cx              ; stand on top of the enemy
              mov  [hy], ax
              mov  byte [hy_f], 0
              jmp  che_next
che_hurt:     call HurtHero
              call HeroHeight          ; the hero may be small now
              mov  cx, ax
che_next:     add  si, ENEMY_SIZE
              cmp  si, enemies+ENEMY_BYTES
              jae  che_done
              jmp  che_loop            ; loop body is longer than 128 bytes
che_done:     pop  si
              pop  dx
              pop  cx
              pop  ax
              ret

; ---------------------------------------------------------------------
; UpdateItems - power gem movement and the coin pop effect
; inputs : none   registers changed: none
; ---------------------------------------------------------------------
UpdateItems:  push ax
              push bx
              push cx
              push dx
              cmp  byte [pop_t], 0
              je   ui_gem
              sub  word [pop_y], 2     ; coin rises and vanishes
              dec  byte [pop_t]
ui_gem:       cmp  byte [it_act], 0
              jne  ui_active
              jmp  ui_done
ui_active:    mov  dx, GEM_SPD
              cmp  byte [it_dir], 0
              je   ui_move
              neg  dx
ui_move:      mov  ax, it_xf
              push ax
              push dx
              call AddVel
              mov  bx, [it_x]
              add  bx, 15
              cmp  byte [it_dir], 0
              je   ui_front
              mov  bx, [it_x]
ui_front:     push bx
              push word [it_y]
              call SolidAt
              cmp  ax, 0
              jne  ui_turn
              mov  ax, [it_y]
              add  ax, 15
              push bx
              push ax
              call SolidAt
              cmp  ax, 0
              je   ui_fall
ui_turn:      neg  dx                  ; undo the move and turn around
              mov  ax, it_xf
              push ax
              push dx
              call AddVel
              xor  byte [it_dir], 1
ui_fall:      mov  ax, [it_vy]
              add  ax, GRAVITY
              cmp  ax, FALL_MAX
              jle  ui_vok
              mov  ax, FALL_MAX
ui_vok:       mov  [it_vy], ax
              mov  ax, it_yf
              push ax
              push word [it_vy]
              call AddVel
              cmp  word [it_y], PIT_Y
              jge  ui_kill             ; fell into a pit
              mov  bx, [it_y]
              add  bx, 16
              mov  ax, [it_x]
              add  ax, 2
              push ax
              push bx
              call SolidAt
              cmp  ax, 0
              jne  ui_floor
              mov  ax, [it_x]
              add  ax, 13
              push ax
              push bx
              call SolidAt
              cmp  ax, 0
              je   ui_left
ui_floor:     mov  ax, bx
              mov  cl, 4
              shr  ax, cl
              shl  ax, cl
              sub  ax, 16
              mov  [it_y], ax
              mov  byte [it_yf], 0
              mov  word [it_vy], 0
ui_left:      mov  ax, [it_x]
              add  ax, 16
              cmp  ax, [camera]        ; left the screen on the left?
              jg   ui_done
ui_kill:      mov  byte [it_act], 0
ui_done:      pop  dx
              pop  cx
              pop  bx
              pop  ax
              ret

; ---------------------------------------------------------------------
; CheckHeroItems - the hero collects the power gem
; inputs : none   registers changed: none
; ---------------------------------------------------------------------
CheckHeroItems:
              push ax
              cmp  byte [it_act], 0
              je   ci_done
              mov  ax, [hx]
              add  ax, 2
              push ax
              push word [hy]
              mov  ax, 12
              push ax
              call HeroHeight
              push ax
              push word [it_x]
              push word [it_y]
              mov  ax, 16
              push ax
              push ax
              call Overlap
              cmp  ax, 0
              je   ci_done
              mov  byte [it_act], 0
              mov  ax, 1000
              push ax
              call AddScore
              cmp  byte [form], 1
              jne  ci_done             ; already big: points only
              mov  byte [form], 2
              sub  word [hy], 16       ; keep the feet in place
ci_done:      pop  ax
              ret

; =====================================================================
; scene drawing
; =====================================================================

; ---------------------------------------------------------------------
; DrawWorldSprite - draw a 16x16 sprite at a world position if it is
;                   on the screen (-16 < screen x < 320)
; inputs : [bp+10] world x, [bp+8] y, [bp+6] art, [bp+4] flags
; registers changed: none
; ---------------------------------------------------------------------
DrawWorldSprite:
              push bp
              mov  bp, sp
              push ax
              mov  ax, [bp+10]
              sub  ax, [camera]
              cmp  ax, -16
              jle  dw_done
              cmp  ax, SCREEN_W
              jge  dw_done
              push ax
              push word [bp+8]
              push word [bp+6]
              mov  ax, 16
              push ax
              push word [bp+4]
              call DrawSprite
dw_done:      pop  ax
              pop  bp
              ret  8

; ---------------------------------------------------------------------
; DrawClouds - background clouds, scrolled at half the camera speed
; inputs : none   registers changed: none
; ---------------------------------------------------------------------
DrawClouds:   push ax
              push bx
              push cx
              push dx
              push si
              mov  dx, [camera]
              shr  dx, 1               ; half speed layer
              mov  si, clouds
              mov  cx, CLOUD_COUNT
dcl_loop:     mov  ax, [si]
              sub  ax, dx              ; screen x
              cmp  ax, -32
              jle  dcl_next
              cmp  ax, SCREEN_W
              jge  dcl_next
              push ax
              push word [si+2]
              mov  bx, cloud_l
              push bx
              mov  bx, 16
              push bx
              xor  bx, bx
              push bx
              call DrawSprite
              add  ax, 16
              push ax
              push word [si+2]
              mov  bx, cloud_r
              push bx
              mov  bx, 16
              push bx
              xor  bx, bx
              push bx
              call DrawSprite
dcl_next:     add  si, 4
              loop dcl_loop
              pop  si
              pop  dx
              pop  cx
              pop  bx
              pop  ax
              ret

; ---------------------------------------------------------------------
; DrawEnemies - draw every enemy with its animation frame
; inputs : none   registers changed: none
; ---------------------------------------------------------------------
DrawEnemies:  push ax
              push bx
              push cx
              push si
              mov  si, enemies
den_loop:     mov  al, [si+E_TYPE]
              cmp  al, 0
              je   den_next
              mov  ah, [si+E_STATE]
              mov  cx, [frame]
              shr  cx, 1
              shr  cx, 1
              shr  cx, 1
              and  cx, 1               ; animation frame 0 or 1
              xor  bx, bx              ; flags
              cmp  al, ET_WALKER
              jne  den_bug
              mov  ax, walker_flat
              cmp  byte [si+E_STATE], ES_STILL
              je   den_draw
              mov  ax, walker_1
              cmp  cx, 0
              je   den_draw
              mov  ax, walker_2
              jmp  den_draw
den_bug:      mov  bl, [si+E_DIR]      ; art faces right, mirror for left
              cmp  ah, ES_STILL
              jae  den_shell
              mov  ax, bug_1
              cmp  cx, 0
              je   den_draw
              mov  ax, bug_2
              jmp  den_draw
den_shell:    mov  ax, shell
              xor  bx, bx
den_draw:     push word [si+E_X]
              push word [si+E_Y]
              push ax
              push bx
              call DrawWorldSprite
den_next:     add  si, ENEMY_SIZE
              cmp  si, enemies+ENEMY_BYTES
              jb   den_loop
              pop  si
              pop  cx
              pop  bx
              pop  ax
              ret

; ---------------------------------------------------------------------
; DrawItems - power gem and the coin popping out of a bonus block
; inputs : none   registers changed: none
; ---------------------------------------------------------------------
DrawItems:    push ax
              cmp  byte [it_act], 0
              je   di_pop
              push word [it_x]
              push word [it_y]
              mov  ax, gem
              push ax
              xor  ax, ax
              push ax
              call DrawWorldSprite
di_pop:       cmp  byte [pop_t], 0
              je   di_done
              push word [pop_x]
              push word [pop_y]
              mov  ax, coin
              push ax
              xor  ax, ax
              push ax
              call DrawWorldSprite
di_done:      pop  ax
              ret

; ---------------------------------------------------------------------
; DrawHero - pick the pose (stand, run, jump) and draw the hero,
;            blinking on alternate frames while invulnerable
; inputs : none   registers changed: none
; ---------------------------------------------------------------------
DrawHero:     push ax
              push bx
              push cx
              cmp  byte [state], ST_WIN
              jne  dh_blink
              cmp  byte [winphase], 2  ; gone into the castle
              je   dh_exit
dh_blink:     cmp  word [invuln], 0
              je   dh_pose
              test word [frame], 1     ; blink: skip every second frame
              jz   dh_pose
dh_exit:      jmp  dh_done
dh_pose:      mov  bx, 2               ; pose: 0 stand, 1 run, 2 jump
              cmp  byte [state], ST_DYING
              je   dh_art
              cmp  byte [state], ST_WIN
              jne  dh_normal
              cmp  byte [winphase], 0
              je   dh_art              ; sliding down the pole
              mov  bx, 1
              jmp  dh_art
dh_normal:    cmp  byte [onground], 0
              je   dh_art
              mov  bx, 0
              cmp  word [hvx], 0
              je   dh_art
              mov  bx, 1
dh_art:       mov  cx, [frame]
              shr  cx, 1
              shr  cx, 1
              and  cx, 1               ; run frame 0 or 1
              cmp  byte [form], 2
              je   dh_big
              mov  ax, hero_s_stand
              cmp  bx, 0
              je   dh_draw
              mov  ax, hero_s_jump
              cmp  bx, 2
              je   dh_draw
              mov  ax, hero_s_run1
              cmp  cx, 0
              je   dh_draw
              mov  ax, hero_s_run2
              jmp  dh_draw
dh_big:       mov  ax, hero_b_stand
              cmp  bx, 0
              je   dh_draw
              mov  ax, hero_b_jump
              cmp  bx, 2
              je   dh_draw
              mov  ax, hero_b_run1
              cmp  cx, 0
              je   dh_draw
              mov  ax, hero_b_run2
dh_draw:      mov  bx, [hx]
              sub  bx, [camera]
              push bx                  ; screen x
              push word [hy]
              push ax                  ; art
              call HeroHeight
              push ax                  ; height
              mov  al, [facing]
              xor  ah, ah
              push ax                  ; mirror when facing left
              call DrawSprite
dh_done:      pop  cx
              pop  bx
              pop  ax
              ret

; ---------------------------------------------------------------------
; DrawLabel - helper: DrawText with scale 1
; inputs : [bp+8] x, [bp+6] y, [bp+4] string   (colour in [txtcol])
; registers changed: none
; ---------------------------------------------------------------------
txtcol:       dw   C_WHITE
DrawLabel:    push bp
              mov  bp, sp
              push ax
              push word [bp+8]
              push word [bp+6]
              push word [txtcol]
              mov  ax, 1
              push ax
              push word [bp+4]
              call DrawText
              pop  ax
              pop  bp
              ret  6

; ---------------------------------------------------------------------
; DrawHUD - score, coins, world, time, lives and health hearts
;           The text is only drawn again when one of the values has
;           changed; otherwise the 16 rows are copied from hudbuf.
; inputs : none   registers changed: none
; ---------------------------------------------------------------------
DrawHUD:      push ax
              push bx
              push cx
              push si
              push di
              push ds
              push es
              mov  ax, [score]         ; compare with the values on screen
              cmp  ax, [hudkey]
              jne  hud_dirty
              mov  ax, [score+2]
              cmp  ax, [hudkey+2]
              jne  hud_dirty
              mov  ax, [coins]
              cmp  ax, [hudkey+4]
              jne  hud_dirty
              mov  ax, [time]
              cmp  ax, [hudkey+6]
              jne  hud_dirty
              mov  ax, [lives]
              cmp  ax, [hudkey+8]
              jne  hud_dirty
              mov  al, [form]
              xor  ah, ah
              cmp  ax, [hudkey+10]
              jne  hud_dirty
              mov  es, [fbseg]         ; nothing changed: copy the cache
              mov  si, hudbuf
              xor  di, di
              mov  cx, 16*160
              cld
              rep  movsw
              jmp  hud_done
hud_dirty:    mov  ax, [score]         ; remember the new values
              mov  [hudkey], ax
              mov  ax, [score+2]
              mov  [hudkey+2], ax
              mov  ax, [coins]
              mov  [hudkey+4], ax
              mov  ax, [time]
              mov  [hudkey+6], ax
              mov  ax, [lives]
              mov  [hudkey+8], ax
              mov  al, [form]
              xor  ah, ah
              mov  [hudkey+10], ax
              mov  es, [fbseg]         ; HUD background
              xor  di, di
              mov  ax, C_HUD*257
              mov  cx, 16*160
              cld
              rep  stosw
              call DrawHUDText
              push ds                  ; save the new strip in hudbuf
              pop  es
              mov  di, hudbuf
              mov  ds, [fbseg]
              xor  si, si
              mov  cx, 16*160
              rep  movsw
hud_done:     pop  es
              pop  ds
              pop  di
              pop  si
              pop  cx
              pop  bx
              pop  ax
              ret

; ---------------------------------------------------------------------
; DrawHUDText - draw the HUD labels, values and hearts
; inputs : none   registers changed: none
; ---------------------------------------------------------------------
DrawHUDText:  push ax
              push bx
              mov  word [txtcol], C_WHITE
              mov  ax, 8
              push ax
              xor  ax, ax
              push ax
              mov  ax, s_score
              push ax
              call DrawLabel
              mov  ax, 72
              push ax
              xor  ax, ax
              push ax
              mov  ax, s_coins
              push ax
              call DrawLabel
              mov  ax, 128
              push ax
              xor  ax, ax
              push ax
              mov  ax, s_world
              push ax
              call DrawLabel
              mov  ax, 184
              push ax
              xor  ax, ax
              push ax
              mov  ax, s_timel
              push ax
              call DrawLabel
              mov  ax, 232
              push ax
              xor  ax, ax
              push ax
              mov  ax, s_lives
              push ax
              call DrawLabel
              mov  ax, 280
              push ax
              xor  ax, ax
              push ax
              mov  ax, s_hp
              push ax
              call DrawLabel
              ; ----- values on the second line -----
              push word [score]
              push word [score+2]
              mov  ax, 6
              push ax
              call NumToStr
              mov  word [txtcol], C_YELLOW
              mov  ax, 8
              push ax
              mov  ax, 8
              push ax
              mov  ax, numbuf
              push ax
              call DrawLabel
              mov  ax, 72
              push ax
              mov  ax, 8
              push ax
              mov  ax, s_x
              push ax
              call DrawLabel
              mov  ax, 80
              push ax
              mov  ax, 8
              push ax
              mov  ax, C_YELLOW
              push ax
              push word [coins]
              mov  ax, 2
              push ax
              call DrawNumber
              mov  ax, 136
              push ax
              mov  ax, 8
              push ax
              mov  ax, s_w11
              push ax
              call DrawLabel
              mov  ax, 184
              push ax
              mov  ax, 8
              push ax
              mov  ax, C_YELLOW
              push ax
              push word [time]
              mov  ax, 3
              push ax
              call DrawNumber
              mov  ax, 232
              push ax
              mov  ax, 8
              push ax
              mov  ax, s_x
              push ax
              call DrawLabel
              mov  ax, 240
              push ax
              mov  ax, 8
              push ax
              mov  ax, C_YELLOW
              push ax
              push word [lives]
              mov  ax, 2
              push ax
              call DrawNumber
              ; ----- hearts: first always full, second full when big -----
              mov  ax, 280
              push ax
              mov  ax, 8
              push ax
              mov  ax, heart_full
              push ax
              mov  ax, 8
              push ax
              xor  ax, ax
              push ax
              call DrawSprite
              mov  bx, heart_empty
              cmp  byte [form], 2
              jne  hud_h2
              mov  bx, heart_full
hud_h2:       mov  ax, 290
              push ax
              mov  ax, 8
              push ax
              push bx
              mov  ax, 8
              push ax
              xor  ax, ax
              push ax
              call DrawSprite
              mov  word [txtcol], C_WHITE
              pop  bx
              pop  ax
              ret

; ---------------------------------------------------------------------
; DrawScene - the whole game picture for one frame
; inputs : none   registers changed: none
; ---------------------------------------------------------------------
DrawScene:    call ClearFrame
              call DrawClouds
              call DrawMap
              call DrawItems
              call DrawEnemies
              call DrawHero
              call DrawHUD
              ret

; ---------------------------------------------------------------------
; DrawPanel - dark panel with a border, used by several screens
; inputs : [bp+10] x, [bp+8] y, [bp+6] width, [bp+4] height
; registers changed: none
; ---------------------------------------------------------------------
DrawPanel:    push bp
              mov  bp, sp
              push ax
              push word [bp+10]
              push word [bp+8]
              push word [bp+6]
              push word [bp+4]
              mov  ax, C_BLACK
              push ax
              call FillRect
              push word [bp+10]
              push word [bp+8]
              push word [bp+6]
              push word [bp+4]
              mov  ax, C_YELLOW
              push ax
              call DrawBorder
              pop  ax
              pop  bp
              ret  8

; =====================================================================
; game states (one procedure per state, called through statetable)
; =====================================================================

; ---------------------------------------------------------------------
; StateTitle - title screen with START GAME / EXIT menu
; ---------------------------------------------------------------------
StateTitle:   push ax
              push bx
              mov  ax, KEY_UP
              push ax
              call TakeHit
              cmp  ax, 0
              je   st_down
              mov  byte [menusel], 0
st_down:      mov  ax, KEY_DOWN
              push ax
              call TakeHit
              cmp  ax, 0
              je   st_esc
              mov  byte [menusel], 1
st_esc:       mov  ax, KEY_ESC
              push ax
              call TakeHit
              cmp  ax, 0
              jne  st_quit
              mov  ax, KEY_ENTER
              push ax
              call TakeHit
              cmp  ax, 0
              je   st_draw
              cmp  byte [menusel], 0
              jne  st_quit
              call NewGame
              mov  ax, ST_PLAY
              push ax
              call SetState
              jmp  st_done
st_quit:      mov  ax, ST_EXIT
              push ax
              call SetState
              jmp  st_done
st_draw:      mov  ax, C_MENU
              push ax
              call FillScreen
              mov  ax, 4
              push ax
              push ax
              mov  ax, 312
              push ax
              mov  ax, 192
              push ax
              mov  ax, C_YELLOW
              push ax
              call DrawBorder
              mov  ax, 40              ; big title (10 chars x 24 px)
              push ax
              mov  ax, 16
              push ax
              mov  ax, C_YELLOW
              push ax
              mov  ax, 3
              push ax
              mov  ax, s_title
              push ax
              call DrawTextShadow
              mov  word [txtcol], C_CYAN
              mov  ax, 52
              push ax
              mov  ax, 48
              push ax
              mov  ax, s_sub
              push ax
              call DrawLabel
              ; ----- menu highlight bar -----
              mov  bx, 84
              cmp  byte [menusel], 0
              je   st_bar
              mov  bx, 102
st_bar:       mov  ax, 104
              push ax
              push bx
              mov  ax, 112
              push ax
              mov  ax, 14
              push ax
              mov  ax, C_RED
              push ax
              call FillRect
              mov  word [txtcol], C_WHITE
              mov  ax, 120
              push ax
              mov  ax, 87
              push ax
              mov  ax, s_start
              push ax
              call DrawLabel
              mov  ax, 144
              push ax
              mov  ax, 105
              push ax
              mov  ax, s_exit
              push ax
              call DrawLabel
              mov  word [txtcol], C_GRAY
              mov  ax, 52
              push ax
              mov  ax, 128
              push ax
              mov  ax, s_help
              push ax
              call DrawLabel
              mov  word [txtcol], C_WHITE
              mov  ax, 24
              push ax
              mov  ax, 146
              push ax
              mov  ax, s_team1
              push ax
              call DrawLabel
              mov  ax, 24
              push ax
              mov  ax, 158
              push ax
              mov  ax, s_team2
              push ax
              call DrawLabel
              ; ----- decoration: hero, walker and gem on grass -----
              xor  bx, bx              ; 19 grass tiles from x = 8
st_grass:     mov  ax, bx
              push cx
              mov  cl, 4
              shl  ax, cl
              pop  cx
              add  ax, 8
              push ax
              mov  ax, 176
              push ax
              mov  ax, art_grass
              push ax
              call DrawTile
              inc  bx
              cmp  bx, 19
              jb   st_grass
              mov  ax, 40
              push ax
              mov  ax, 160
              push ax
              mov  ax, hero_s_run1
              push ax
              mov  ax, 16
              push ax
              xor  ax, ax
              push ax
              call DrawSprite
              mov  ax, 288             ; right of the team text
              push ax
              mov  ax, 160
              push ax
              mov  ax, walker_1
              push ax
              mov  ax, 16
              push ax
              xor  ax, ax
              push ax
              call DrawSprite
              mov  ax, 64
              push ax
              mov  ax, 84
              push ax
              mov  ax, gem
              push ax
              mov  ax, 16
              push ax
              xor  ax, ax
              push ax
              call DrawSprite
              mov  ax, 240
              push ax
              mov  ax, 84
              push ax
              mov  ax, coin
              push ax
              mov  ax, 16
              push ax
              xor  ax, ax
              push ax
              call DrawSprite
              call Present
st_done:      pop  bx
              pop  ax
              ret

; ---------------------------------------------------------------------
; StatePlay - one frame of the game, in the order of the manual
; ---------------------------------------------------------------------
StatePlay:    push ax
              mov  ax, KEY_ESC
              push ax
              call TakeHit
              cmp  ax, 0
              je   sp_pause
              mov  ax, ST_TITLE
              push ax
              call SetState
              jmp  sp_done
sp_pause:     mov  ax, KEY_P
              push ax
              call TakeHit
              cmp  ax, 0
              je   sp_debug
              mov  ax, ST_PAUSE
              push ax
              call SetState
              jmp  sp_render
sp_debug:     mov  ax, KEY_F1          ; debug: 5 seconds left
              push ax
              call TakeHit
              cmp  ax, 0
              je   sp_debug2
              mov  word [time], 5
sp_debug2:    mov  ax, KEY_F2          ; debug: 99 coins
              push ax
              call TakeHit
              cmp  ax, 0
              je   sp_update
              mov  word [coins], 99
sp_update:    call UpdateHero          ; 3. hero movement and tiles
              call UpdateEnemies       ; 4. enemies, shells
              call UpdateItems         ;    gem, coin pop
              call CheckHeroEnemies    ; 5. stomp, kick, damage
              cmp  byte [state], ST_PLAY
              jne  sp_render
              call CheckHeroItems      ;    collect the gem
              mov  byte [flaghit], 0
              call CheckHeroTiles      ;    coins, flag pole
              call UpdateClock         ; 6. clock
              cmp  word [invuln], 0    ;    invulnerability timer
              je   sp_check
              dec  word [invuln]
sp_check:     cmp  byte [state], ST_PLAY
              jne  sp_render
              cmp  word [hy], PIT_Y    ; 7. fell into a pit?
              jl   sp_flag
              mov  ax, 1
              push ax
              call KillHero
              jmp  sp_render
sp_flag:      cmp  byte [flaghit], 0
              je   sp_camera
              call StartWin
sp_camera:    call UpdateCamera        ; 8. camera
sp_render:    call DrawScene           ; 9. draw everything
              call Present             ; 10. copy to video memory
sp_done:      pop  ax
              ret

; ---------------------------------------------------------------------
; StatePause - frozen picture with a PAUSED panel
; ---------------------------------------------------------------------
StatePause:   push ax
              mov  ax, KEY_P
              push ax
              call TakeHit
              cmp  ax, 0
              je   pa_esc
              mov  ax, ST_PLAY
              push ax
              call SetState
              jmp  pa_draw
pa_esc:       mov  ax, KEY_ESC
              push ax
              call TakeHit
              cmp  ax, 0
              je   pa_draw
              mov  ax, ST_TITLE
              push ax
              call SetState
              jmp  pa_done
pa_draw:      call DrawScene
              cmp  byte [state], ST_PAUSE
              jne  pa_show
              mov  ax, 56
              push ax
              mov  ax, 72
              push ax
              mov  ax, 208
              push ax
              mov  ax, 52
              push ax
              call DrawPanel
              mov  ax, 112
              push ax
              mov  ax, 80
              push ax
              mov  ax, C_YELLOW
              push ax
              mov  ax, 2
              push ax
              mov  ax, s_paused
              push ax
              call DrawTextShadow
              mov  word [txtcol], C_WHITE
              mov  ax, 68
              push ax
              mov  ax, 106
              push ax
              mov  ax, s_pausehelp
              push ax
              call DrawLabel
pa_show:      call Present
pa_done:      pop  ax
              ret

; ---------------------------------------------------------------------
; StateDying - hero hops up and falls off the screen, no collisions
; ---------------------------------------------------------------------
StateDying:   push ax
              inc  word [statetimer]
              mov  ax, [hvy]
              add  ax, GRAVITY
              cmp  ax, FALL_MAX
              jle  dy_vok
              mov  ax, FALL_MAX
dy_vok:       mov  [hvy], ax
              mov  ax, hy_f
              push ax
              push word [hvy]
              call AddVel
              cmp  word [statetimer], DEATH_TIME
              jb   dy_draw
              dec  word [lives]
              mov  ax, ST_LIFELOST
              cmp  word [lives], 0
              jne  dy_next
              mov  ax, ST_GAMEOVER
dy_next:      push ax
              call SetState
dy_draw:      call DrawScene
              call Present
              pop  ax
              ret

; ---------------------------------------------------------------------
; StateLifeLost - world name, hero icon and lives left for 2 seconds
; ---------------------------------------------------------------------
StateLifeLost:
              push ax
              inc  word [statetimer]
              cmp  word [statetimer], LIFE_TIME
              jb   ll_draw
              call ResetLevel
              mov  ax, ST_PLAY
              push ax
              call SetState
ll_draw:      mov  ax, C_BLACK
              push ax
              call FillScreen
              mov  ax, 88
              push ax
              mov  ax, 60
              push ax
              mov  ax, C_WHITE
              push ax
              mov  ax, 2
              push ax
              mov  ax, s_world11
              push ax
              call DrawText
              mov  ax, 128
              push ax
              mov  ax, 96
              push ax
              mov  ax, hero_s_stand
              push ax
              mov  ax, 16
              push ax
              xor  ax, ax
              push ax
              call DrawSprite
              mov  word [txtcol], C_WHITE
              mov  ax, 156
              push ax
              mov  ax, 100
              push ax
              mov  ax, s_x
              push ax
              call DrawLabel
              mov  ax, 168
              push ax
              mov  ax, 100
              push ax
              mov  ax, C_YELLOW
              push ax
              push word [lives]
              mov  ax, 2
              push ax
              call DrawNumber
              mov  word [txtcol], C_GRAY
              mov  ax, 120
              push ax
              mov  ax, 140
              push ax
              mov  ax, s_ready
              push ax
              call DrawLabel
              call Present
              pop  ax
              ret

; ---------------------------------------------------------------------
; StateWin - slide down the pole, walk to the castle, then results
; ---------------------------------------------------------------------
StateWin:     push ax
              push bx
              push cx
              inc  word [statetimer]
              cmp  byte [winphase], 0
              jne  sw_walk
              add  word [hy], 2        ; slide down the pole
              call HeroHeight
              mov  bx, ax
              add  ax, [hy]
              cmp  ax, 144             ; feet on the base block?
              jb   sw_draw
              mov  ax, 144
              sub  ax, bx
              mov  [hy], ax
              mov  byte [winphase], 1  ; step down to the right side
              mov  word [statetimer], 0
              mov  ax, [flagcol]
              inc  ax
              mov  cl, 4
              shl  ax, cl
              mov  [hx], ax
              mov  ax, 160
              sub  ax, bx
              mov  [hy], ax
              jmp  sw_draw
sw_walk:      cmp  byte [winphase], 1
              jne  sw_gone
              cmp  word [hx], HERO_MAXX
              jae  sw_wtime
              inc  word [hx]           ; walk to the castle door
sw_wtime:     cmp  word [statetimer], 30
              jb   sw_draw
              mov  byte [winphase], 2
              mov  word [statetimer], 0
              jmp  sw_draw
sw_gone:      cmp  word [statetimer], 15
              jb   sw_draw
              mov  ax, [score]         ; remember the score before bonus
              mov  [oldscore], ax
              mov  ax, [score+2]
              mov  [oldscore+2], ax
              mov  ax, [time]
              mov  bx, 50
              mul  bx                  ; time left x 50
              mov  [timebonus], ax
              push ax
              call AddScore
              mov  ax, ST_DONE
              push ax
              call SetState
sw_draw:      call DrawScene
              call Present
              pop  cx
              pop  bx
              pop  ax
              ret

; ---------------------------------------------------------------------
; StateDone - level complete screen with the time bonus
; ---------------------------------------------------------------------
StateDone:    push ax
              mov  ax, KEY_ENTER
              push ax
              call TakeHit
              cmp  ax, 0
              je   dn_draw
              mov  ax, ST_TITLE
              push ax
              call SetState
dn_draw:      mov  ax, C_MENU
              push ax
              call FillScreen
              mov  ax, 4
              push ax
              push ax
              mov  ax, 312
              push ax
              mov  ax, 192
              push ax
              mov  ax, C_YELLOW
              push ax
              call DrawBorder
              mov  ax, 40
              push ax
              mov  ax, 20
              push ax
              mov  ax, C_YELLOW
              push ax
              mov  ax, 2
              push ax
              mov  ax, s_complete
              push ax
              call DrawTextShadow
              mov  word [txtcol], C_WHITE
              mov  ax, 48
              push ax
              mov  ax, 60
              push ax
              mov  ax, s_score
              push ax
              call DrawLabel
              push word [oldscore]
              push word [oldscore+2]
              mov  ax, 6
              push ax
              call NumToStr
              mov  ax, 200
              push ax
              mov  ax, 60
              push ax
              mov  ax, numbuf
              push ax
              call DrawLabel
              mov  ax, 48
              push ax
              mov  ax, 76
              push ax
              mov  ax, s_coins
              push ax
              call DrawLabel
              mov  ax, 200
              push ax
              mov  ax, 76
              push ax
              mov  ax, C_WHITE
              push ax
              push word [coins]
              mov  ax, 2
              push ax
              call DrawNumber
              mov  ax, 48
              push ax
              mov  ax, 92
              push ax
              mov  ax, s_tleft
              push ax
              call DrawLabel
              mov  ax, 200
              push ax
              mov  ax, 92
              push ax
              mov  ax, C_WHITE
              push ax
              push word [time]
              mov  ax, 3
              push ax
              call DrawNumber
              ; TIME BONUS  ttt X 50 = bbbbb
              mov  word [txtcol], C_CYAN
              mov  ax, 48
              push ax
              mov  ax, 112
              push ax
              mov  ax, s_tbonus
              push ax
              call DrawLabel
              mov  ax, 140
              push ax
              mov  ax, 112
              push ax
              mov  ax, C_CYAN
              push ax
              push word [time]
              mov  ax, 3
              push ax
              call DrawNumber
              mov  ax, 172
              push ax
              mov  ax, 112
              push ax
              mov  ax, s_times50
              push ax
              call DrawLabel
              mov  ax, 228
              push ax
              mov  ax, 112
              push ax
              mov  ax, C_CYAN
              push ax
              push word [timebonus]
              mov  ax, 5
              push ax
              call DrawNumber
              mov  word [txtcol], C_YELLOW
              mov  ax, 48
              push ax
              mov  ax, 136
              push ax
              mov  ax, s_final
              push ax
              call DrawLabel
              push word [score]
              push word [score+2]
              mov  ax, 6
              push ax
              call NumToStr
              mov  ax, 200
              push ax
              mov  ax, 136
              push ax
              mov  ax, numbuf
              push ax
              call DrawLabel
              test word [frame], 16    ; blinking prompt
              jnz  dn_show
              mov  word [txtcol], C_WHITE
              mov  ax, 116
              push ax
              mov  ax, 168
              push ax
              mov  ax, s_enter
              push ax
              call DrawLabel
dn_show:      mov  word [txtcol], C_WHITE
              call Present
              pop  ax
              ret

; ---------------------------------------------------------------------
; StateGameOver - final score, Enter returns to the title
; ---------------------------------------------------------------------
StateGameOver:
              push ax
              mov  ax, KEY_ENTER
              push ax
              call TakeHit
              cmp  ax, 0
              je   go_draw
              mov  ax, ST_TITLE
              push ax
              call SetState
go_draw:      mov  ax, C_BLACK
              push ax
              call FillScreen
              mov  ax, 20
              push ax
              mov  ax, 40
              push ax
              mov  ax, 280
              push ax
              mov  ax, 120
              push ax
              mov  ax, C_RED
              push ax
              call DrawBorder
              mov  ax, 52
              push ax
              mov  ax, 60
              push ax
              mov  ax, C_RED
              push ax
              mov  ax, 3
              push ax
              mov  ax, s_gameover
              push ax
              call DrawTextShadow
              mov  word [txtcol], C_WHITE
              mov  ax, 76
              push ax
              mov  ax, 104
              push ax
              mov  ax, s_final
              push ax
              call DrawLabel
              push word [score]
              push word [score+2]
              mov  ax, 6
              push ax
              call NumToStr
              mov  word [txtcol], C_YELLOW
              mov  ax, 180
              push ax
              mov  ax, 104
              push ax
              mov  ax, numbuf
              push ax
              call DrawLabel
              test word [frame], 16
              jnz  go_show
              mov  word [txtcol], C_WHITE
              mov  ax, 116
              push ax
              mov  ax, 132
              push ax
              mov  ax, s_enter
              push ax
              call DrawLabel
go_show:      mov  word [txtcol], C_WHITE
              call Present
              pop  ax
              ret

; =====================================================================
; main program
; =====================================================================
start:        call InitMemory
              cmp  ax, 0
              jne  init_ok
              mov  ah, 0x09            ; print error and leave
              mov  dx, s_nomem
              int  0x21
              mov  ax, 0x4c01
              int  0x21
init_ok:      call InitArt
              call LoadFont
              mov  ax, 0x0013          ; VGA 320x200, 256 colours
              int  0x10
              call SetPalette
              call HookInterrupts
              mov  ax, ST_TITLE
              push ax
              call SetState

mainloop:     call WaitTick            ; 1. wait for the next timer tick
              mov  bl, [state]
              cmp  bl, ST_EXIT
              je   quit
              xor  bh, bh
              shl  bx, 1
              call word [statetable+bx] ; jump table indexed by state
              inc  word [frame]
              jmp  mainloop

quit:         call UnhookInterrupts    ; restore keyboard and timer
              mov  ax, 0x0003          ; back to text mode
              int  0x10
              mov  es, [fbseg]
              mov  ah, 0x49            ; free the frame buffer
              int  0x21
              mov  ax, 0x4c00          ; terminate program
              int  0x21

; =====================================================================
; level and artwork
; =====================================================================
%include "level.inc"
%include "art.inc"
