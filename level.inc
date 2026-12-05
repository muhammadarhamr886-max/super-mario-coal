; =====================================================================
; level.inc - level map and enemy start table for XERO QUEST
; ---------------------------------------------------------------------
; The map is 60 columns x 12 rows, one byte per tile.  It is written
; with readable characters and turned into tile codes once at program
; start (InitLevel).  After that origmap is never changed again; the
; game plays on workmap, which ResetLevel restores with rep movsb.
;
;   .  sky              #  ground           B  brick
;   ?  bonus (coin)     M  bonus (power)    E  empty block
;   [  pillar top-left  ]  pillar top-right
;   {  pillar body-left }  pillar body-right
;   S  stair block      o  coin             |  flag pole
;
; Row 0 is the HUD strip, ground is rows 10 and 11, the hero stands
; on row 9.  Columns:    0         1         2         3         4         5
;                        012345678901234567890123456789012345678901234567890123456789
; =====================================================================

origmap:
              db   '............................................................' ; row 0
              db   '............................................................' ; row 1
              db   '........................................................|...' ; row 2
              db   '........................................................|...' ; row 3
              db   '................................oooo....................|...' ; row 4
              db   '................................BBMB....................|...' ; row 5
              db   '.....M.....BB?BB..........?...................?......S..|...' ; row 6
              db   '........oo............oo.....[]...........ooo.......SS..|...' ; row 7
              db   '..................[].........{}....................SSS..|...' ; row 8
              db   '..................{}.........{}...................SSSS..S...' ; row 9
              db   '######################..##################...###############' ; row 10
              db   '######################..##################...###############' ; row 11

; ---------------------------------------------------------------------
; enemy record layout (16 bytes per enemy)
; ---------------------------------------------------------------------
; offset 0  type   (0 none, 1 walker, 2 shellbug)
; offset 1  state  (0 waiting, 1 walking, 2 flat/shell still, 3 shell sliding)
; offset 2  x fraction (byte)   offset 3  x whole pixels (word)
; offset 5  y fraction (byte)   offset 6  y whole pixels (word)
; offset 8  direction (0 right, 1 left)
; offset 9  timer (flat time or shell kick grace)
; offset 10 vertical speed (8.8 word)
; offset 12 horizontal speed (8.8 word, always positive)
; offset 14 spare, offset 15 spare

%macro ENEMY 3                         ; type, start column, speed
              db   %1, 0, 0
              dw   %2*16
              db   0
              dw   144
              db   1, 0
              dw   0
              dw   %3
              db   0, 0
%endmacro

origenemies:
              ENEMY 1, 16, 0x0080      ; walker before the first pillar
              ENEMY 1, 25, 0x0080      ; walker after the first pit
              ENEMY 2, 34, 0x00c0      ; shellbug under the high bricks
              ENEMY 1, 38, 0x0080      ; two walkers side by side
              ENEMY 1, 39, 0x0080      ;   (for a stomp chain)
              ENEMY 2, 47, 0x00c0      ; shellbug before the stairs
              times 32 db 0            ; two free records (8 in total)
