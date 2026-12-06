; ===========================================================================
;  TCPSER LINK ANALYZER  (C64 side)  v0.3
;  Interactive RS232 adapter / cable diagnostic that pairs with tcpser.
;
;  - Probes for a 6551 ACIA (SwiftLink / Turbo232 / GLINK232) at $DE00, then
;    $DF00 (the alternate jumper setting). The probe itself restores the
;    control register; the program then resets the chip to 8N1.
;  - LIVE readout of the 6551 STATUS and COMMAND registers, decoded to the
;    state of the RS232 CABLE lines. Two things the old version got wrong:
;    (1) the 6551 status bits are active-LOW (a 0 bit means the line is
;    asserted), and (2) SwiftLink-class cartridges (SwiftLink, Turbo232,
;    GLINK232) feed the RS232 DCD pin into the 6551's DSR input and RS232 DSR
;    into the DCD input, so the chip's receiver is never gated by carrier.
;    So: cable DCD (carrier, driven by tcpser) = status bit 6 == 0, and cable
;    DSR = status bit 5 == 0. Verified against VICE's SwiftLink emulation
;    talking ip232 to tcpser (bit 6 flips when tcpser raises DCD).
;    Parity / framing / overrun errors are latched and shown (framing errors
;    = wrong baud rate).
;  - 256-byte receive ring: the MONITOR page shows the last 8 bytes, the LOG
;    page a 48-byte hex dump and a 144-character text view - so a whole
;    RING / CONNECT / OK exchange from tcpser is readable on the C64.
;  - Four pages (F1/F3/F5/F7 or 1-4): MONITOR, LOG, WIRING, HELP.
;  - Keys: D toggle DTR, R toggle RTS, B cycle baud, I init ACIA (8N1,
;    DTR+RTS on), T send 16 x 'U' (auto-baud pattern), A send "AT"+CR,
;    C clear log/counters, S baud sweep (finds the rate at which tcpser
;    answers AT with OK), Q quit back to BASIC.
;  - Receive is interrupt driven (NMI or IRQ, whichever the cartridge jumper
;    selects) with polling as a fallback, so 19200 and 38400 do not drop
;    bytes.
;
;  Assemble WITHOUT -t c64 (keep raw ASCII in string literals):
;     ca65 tcpser-link.s -o tcpser-link.o
;     ld65 -C c64prg.cfg -o tcpser-link.prg tcpser-link.o
;
;  6551 register map (base = $DE00 or $DF00):
;     +0  DATA     read = receive data, write = transmit data
;     +1  STATUS   read; write = programmed reset
;                  b0 parity err  b1 framing err  b2 overrun  b3 RDRF
;                  b4 TDRE  b5 /DCD pin  b6 /DSR pin  b7 IRQ
;                  (on SwiftLink-class carts the CABLE's DCD arrives on b6
;                   and the cable's DSR on b5 - see above)
;     +2  COMMAND  b0 DTR (1=on, enables rx/tx)  b1 rx IRQ disable
;                  b3-2 transmitter control (00 = RTS off, 10 = RTS on, no IRQ)
;                  b4 echo  b7-5 parity mode
;     +3  CONTROL  b3-0 baud  b4 1=baud generator  b6-5 word length (00=8)
;                  b7 stop bits (0=1)
;  SwiftLink / Turbo232 / GLINK232 run the 6551 from a doubled crystal, so
;  every nominal 6551 rate comes out twice as fast; the BAUD line shows the
;  real (doubled) rate.
;
;  Screen layout (40 x 25, character set 1 = uppercase + graphics):
;     0  +--------------------------------------+
;     1  |  title bar (reverse cyan)            |
;     2  +--------------------------------------+
;     3  |  ADAPTER ...                         |
;     4  |  BAUD ...                            |
;     5  +--------------------------------------+
;     6  |  F1 MONITOR  F3 LOG  F5 WIRING  F7 HELP   (tab bar)
;     7  +--------------------------------------+
;     8  |  page area, 12 rows (8..19)          |
;    19  |                                      |
;    20  +--------------------------------------+
;    21  |  status message (yellow)             |
;    22  |  key hint line                       |
;    23  +--------------------------------------+
;    24     footer (no frame: printing col 39 on the last row would scroll)
; ===========================================================================

; ---- KERNAL -----
CHROUT  = $FFD2
GETIN   = $FFE4
PLOT    = $FFF0        ; carry clear: set cursor row=X col=Y
JIFFY   = $A2          ; low byte of the 1/60 s jiffy clock

; ---- VIC colors -----
VBORDER = $D020
VBG     = $D021

; ---- zero page scratch -----
str     = $FB          ; string pointer (2)
acia    = $FD          ; ACIA base pointer (2)
tmp     = $02          ; scratch (officially unused byte)

; ---- 6551 register offsets (use with (acia),y) -----
R_DATA  = 0
R_STAT  = 1
R_CMD   = 2
R_CTRL  = 3

CMD_INIT  = $09        ; DTR on, rx IRQ ENABLED, RTS on (no tx IRQ), no parity
CMD_QUIET = $0B        ; the same with the receiver interrupt off (used on quit)
NMIVEC    = $0318      ; KERNAL RAM vectors
IRQVEC    = $0314
IRQ_EXIT  = $EA81      ; KERNAL: pull Y, X, A and RTI
CTRL_BASE = $10        ; baud generator, 8 data bits, 1 stop bit (+ baud nibble)
NBAUD     = 7
DEF_BAUD  = 2          ; index into baud tables: 2400

; ---- pages -----
PG_MON  = 0
PG_LOG  = 1
PG_WIRE = 2
PG_HELP = 3
NPAGES  = 4

; ---- screen rows -----
ROW_ADAPTER = 3
ROW_BAUD    = 4
ROW_TABS    = 6
PAGE_TOP    = 8
PAGE_ROWS   = 12
ROW_MSG     = 21
ROW_HINT    = 22
ROW_FOOT    = 24
; monitor page
SEC_LAMPS   = 8
ROW_LAMP    = 9         ; seven lamps (solid blocks)
ROW_LLBL    = 10        ; their names
ROW_VERDICT = 11        ; ONLINE / STANDBY in one line
SEC_REGS    = 12
ROW_REGS    = 13
SEC_LINK    = 14
ROW_HEX     = 15
ROW_TEXT    = 16
ROW_COUNT   = 17
ROW_KEYS1   = 18
ROW_KEYS2   = 19
NLAMPS      = 7
; log page
SEC_DUMP    = 8
ROW_DUMP    = 9         ; 6 rows: 9..14
SEC_TXT     = 15
ROW_TXT     = 16        ; 4 rows: 16..19
; help page
SEC_HKEYS   = 8
ROW_HKEYS   = 9         ; 4 rows
SEC_HOWTO   = 13
ROW_HOWTO   = 14        ; 6 rows

; ---- PETSCII codes -----
RVON    = $12
RVOFF   = $92
WHITE   = $05
CYAN    = $9F
YELLOW  = $9E
LGREEN  = $99
RED     = $1C
GREY    = $98          ; grey 2 (medium) - "off" states, inactive tabs
DGREY   = $97          ; grey 1 (dark)   - a lamp that is off
LGREY   = $9B          ; grey 3 (light)  - hints
LBLUE   = $9A
CLS     = $93
K_F1    = $85
K_F3    = $86
K_F5    = $87
K_F7    = $88

; PETSCII box-drawing glyphs (character set 1)
G_HOR   = $C0          ; horizontal line   (SHIFT-*)
G_VER   = $DD          ; vertical line     (SHIFT--)
G_TL    = $B0          ; top-left corner   (C=-A)
G_TR    = $AE          ; top-right corner  (C=-S)
G_BL    = $AD          ; bottom-left       (C=-Z)
G_BR    = $BD          ; bottom-right      (C=-X)
G_LT    = $AB          ; left tee  |-      (C=-E)
G_RT    = $B3          ; right tee -|      (C=-W)
G_SHADE = $A6          ; checkerboard shading (C=-+)

; Take one STATUS value (in A): latch the error bits and, if a byte is
; waiting, move it into the 256-byte ring. The framing counter counts BYTES
; that arrived with a framing error (it used to count polls while the flag
; stayed set). Instantiated twice, with separate scratch, because the
; interrupt handler can run in the middle of the polled copy.
.macro RXTAKE st
        .local noerr, nofrm, done
        sta st
        and #$07
        beq noerr
        ora err_latched
        sta err_latched
noerr:  lda st
        and #$08               ; RDRF
        beq done
        lda st
        and #$02               ; this byte had a framing error
        beq nofrm
        inc frm_count
        bne nofrm
        inc frm_count+1
nofrm:  ldy #R_DATA
        lda (acia),y
        ldx rxhead
        sta rxbuf,x
        inc rxhead             ; 8-bit index wraps the 256-byte ring for free
        inc rx_count
        bne done
        inc rx_count+1
done:
.endmacro

.segment "HEADER"
        .word $0801
.segment "CODE"
        .word bstub_end, 10
        .byte $9e, "2061", $00
bstub_end:
        .word 0

; =========================== entry ========================================
start:
        lda #0
        sta VBORDER            ; black border
        sta VBG                ; black background
        lda #CLS
        jsr CHROUT
        ; stay in character set 1 (uppercase + graphics): the raw ASCII in
        ; our strings prints as uppercase there, and the box glyphs exist.
        ; Select it and lock SHIFT + C= so the screen cannot be flipped.
        lda #$8e
        jsr CHROUT
        lda #$08
        jsr CHROUT

        lda #DEF_BAUD
        sta baud_idx
        lda #PG_MON
        sta page
        jsr reset_counters
        jsr detect_acia        ; sets have_acia, acia ptr
        jsr hook_vectors       ; receive by interrupt (NMI or IRQ jumper)
        jsr init_acia          ; 8N1 at the default baud, DTR+RTS on
        jsr draw_frame         ; static chrome
        jsr draw_page          ; current page's static part
        jsr refresh
        lda #<m_hello
        ldy #>m_hello
        jsr msg
        lda JIFFY
        sta last_tick

mainloop:
        jsr poll_rx            ; fallback for carts whose interrupt line is not wired
        jsr handle_key
        ; refresh the display ~10x per second (6 jiffies)
        lda JIFFY
        sec
        sbc last_tick
        cmp #6
        bcc mainloop
        lda JIFFY
        sta last_tick
        jsr refresh
        jmp mainloop

; ===================== adapter detection ==================================
; Try $DE00 then $DF00. probe_here: write two patterns to the control
; register and read them back; a real 6551 latches them, open bus does not.
; The original control value is restored afterwards (the old probe left the
; chip reprogrammed to 19200 baud).
detect_acia:
        lda #0
        sta have_acia
        sta acia
        lda #$de
        sta acia+1
        jsr probe_here
        bne @found
        lda #$df
        sta acia+1
        jsr probe_here
        bne @found
        lda #$de               ; nothing: point at $DE00 for the display
        sta acia+1
        rts
@found: lda #1
        sta have_acia
        rts

; Z=0 (A=1) if a 6551 answers at (acia)
probe_here:
        ldy #R_CTRL
        lda (acia),y
        sta tmp                ; remember original control register
        lda #$16
        sta (acia),y
        lda (acia),y
        cmp #$16
        bne @no
        lda #$1e
        sta (acia),y
        lda (acia),y
        cmp #$1e
        bne @no
        lda tmp
        sta (acia),y           ; restore
        lda #1
        rts
@no:    lda tmp
        sta (acia),y           ; restore even on failure (harmless on open bus)
        lda #0
        rts

; ===================== ACIA setup =========================================
; Programmed reset, then 8N1 at baud_idx, DTR + RTS asserted, IRQs off.
init_acia:
        lda have_acia
        beq @done
        ldy #R_STAT
        sta (acia),y           ; any write to STATUS = programmed reset
        jsr apply_baud
        ldy #R_CMD
        lda #CMD_INIT
        sta (acia),y
@done:  rts

apply_baud:
        lda have_acia
        beq @done
        ldx baud_idx
        lda baud_nib,x
        ora #CTRL_BASE
        ldy #R_CTRL
        sta (acia),y
@done:  rts

; ===================== receive polling ====================================
; Read STATUS; latch error bits; if RDRF, pull the byte into the 256-byte
; ring. Clobbers A, X, Y (putc saves them around the call).
; Who takes the byte depends on how the cartridge is jumpered (isr_mode):
;   0  no interrupt seen yet / line not wired: polled here.
;   1  NMI: the handler takes every byte. This routine only refreshes
;      last_status. (Reading STATUS clears the 6551's interrupt flag, but an
;      NMI edge is already latched by then and the handler goes by RDRF.)
;   2  IRQ: reading STATUS here would swallow a pending IRQ, so the read and
;      the take are done together with IRQs masked.
poll_rx:
        lda have_acia
        beq pr_done
        lda isr_mode
        cmp #1
        beq pr_nmi
        sei
        ldy #R_STAT
        lda (acia),y
        RXTAKE last_status     ; (the handler leaves a byte we have seen to us)
        cli
pr_done:  rts
pr_nmi: ldy #R_STAT
        lda (acia),y
        sta last_status
        rts

; ===================== receive by interrupt ===============================
; Polling alone cannot keep up above 9600: the 6551 holds ONE byte, and one
; CHROUT plus the KERNAL's 60 Hz keyboard scan is longer than a byte time at
; 19200 (0.5 ms) and 38400 (0.26 ms), so bytes were lost and the tool then
; showed OVR as if the link were bad. The receiver interrupt is therefore
; enabled and served here. SwiftLink-class carts have a jumper for NMI
; (the usual setting) or IRQ, so both vectors are hooked.
;
; isr_acia: X = 1 (NMI) or 2 (IRQ). C=1 if the 6551 raised this interrupt:
; STATUS bit 7, or a byte waiting whose flag the main loop's STATUS read has
; just cleared. Reading STATUS acknowledges it. Uses A, X, Y (saved by the
; callers).
isr_acia:
        lda have_acia
        beq isr_no
        ldy #R_STAT
        lda (acia),y
        bmi isr_take
        pha
        and #$08
        beq isr_nop
        ; A byte is waiting but its interrupt flag is gone: the main loop
        ; read STATUS a moment ago. In NMI mode the main loop never takes
        ; data, so it is ours. Before that (mode 0) the main loop is about to
        ; take this very byte: leave it, and only note that NMI works.
        lda isr_mode
        cmp #1
        beq isr_mine
        pla
        sec
        rts
isr_mine:
        pla
isr_take:
        stx isr_mode
        RXTAKE isr_status
        sec
        rts
isr_nop:pla
isr_no: clc
        rts

; NMI: the KERNAL stub ($FE43: SEI, JMP ($0318)) saves nothing.
nmi_hook:
        pha
        txa
        pha
        tya
        pha
        ldx #1
        jsr isr_acia
        pla
        tay
        pla
        tax
        pla
        bcc @chain
        rti
@chain: jmp (old_nmi)          ; RESTORE key, CIA 2: the KERNAL's business

; IRQ: the KERNAL has already saved A, X, Y.
irq_hook:
        lda isr_mode           ; NMI cartridge: keep out. Two handlers reading
        cmp #1                 ; the chip around the same byte took it twice.
        beq @chain
        ldx #2
        jsr isr_acia
        bcc @chain
        jmp IRQ_EXIT           ; ours. A pending CIA IRQ fires again at once.
@chain: jmp (old_irq)

hook_vectors:
        lda have_acia
        beq @done
        lda hooked
        bne @done
        sei
        lda IRQVEC
        sta old_irq
        lda IRQVEC+1
        sta old_irq+1
        lda NMIVEC
        sta old_nmi
        lda NMIVEC+1
        sta old_nmi+1
        lda #<irq_hook
        sta IRQVEC
        lda #>irq_hook
        sta IRQVEC+1
        lda #<nmi_hook
        sta NMIVEC
        lda #>nmi_hook
        sta NMIVEC+1
        lda #1
        sta hooked
        cli
@done:  rts

; Silence the chip's interrupt first, then give the vectors back.
unhook_vectors:
        lda hooked
        beq @done
        ldy #R_CMD
        lda (acia),y
        ora #$02               ; receiver interrupt off
        sta (acia),y
        ldy #R_STAT
        lda (acia),y           ; acknowledge anything pending
        sei
        lda old_irq
        sta IRQVEC
        lda old_irq+1
        sta IRQVEC+1
        lda old_nmi
        sta NMIVEC
        lda old_nmi+1
        sta NMIVEC+1
        lda #0
        sta hooked
        cli
@done:  rts

; ===================== transmit ===========================================
; Send byte in A. Waits for TDRE with a timeout so a wedged chip cannot hang
; the program. Sets tx_timeout=1 if the byte could not be sent.
send_byte:
        sta sb_byte
        lda #0
        sta sb_try
@wait:  jsr poll_rx            ; fresh STATUS, and nothing received is lost
        lda last_status
        and #$10               ; TDRE
        bne @go
        ldy #0
@d:     dey
        bne @d
        dec sb_try
        bne @wait
        lda #1
        sta tx_timeout
        rts
@go:    lda sb_byte
        ldy #R_DATA
        sta (acia),y
        inc tx_count
        bne @ok
        inc tx_count+1
@ok:    rts

; Z=0 (A<>0) when DTR is on. With DTR off a 6551 keeps its transmitter
; disabled yet still reports "transmit register empty", so a send would
; look fine and put nothing on the wire.
dtr_is_on:
        ldy #R_CMD
        lda (acia),y
        and #$01
        rts

; ===================== static chrome ======================================
draw_frame:
        lda #CYAN
        jsr putc
        ldx #0
        jsr row_top
        ldx #2
        jsr row_sep
        ldx #5
        jsr row_sep
        ldx #7
        jsr row_sep
        ldx #20
        jsr row_sep
        ldx #23
        jsr row_bottom
        ; vertical bars on every content row 1..22
        ldx #1
@bars:  stx tmp
        ldy #0
        jsr gotoxy
        lda #G_VER
        jsr putc
        ldx tmp
        ldy #39
        jsr gotoxy
        lda #G_VER
        jsr putc
        ldx tmp
        inx
        cpx #23
        bne @bars

        ; --- title bar: reverse cyan across the 38 inner columns ---
        ldx #1
        ldy #1
        jsr gotoxy
        lda #RVON
        jsr putc
        lda #CYAN
        jsr putc
        lda #<t_title
        ldy #>t_title
        jsr prstr
        lda #RVOFF
        jsr putc

        ; --- adapter line ---
        ldx #ROW_ADAPTER
        ldy #2
        jsr gotoxy
        lda #WHITE
        jsr putc
        lda #<t_adapter
        ldy #>t_adapter
        jsr prstr
        lda have_acia
        bne @yes
        lda #RED
        jsr putc
        lda #<t_none
        ldy #>t_none
        jsr prstr
        jmp @baud
@yes:   lda #LGREEN
        jsr putc
        lda #<t_found
        ldy #>t_found
        jsr prstr
        jsr prbase             ; " $DE00"

@baud:  ldx #ROW_BAUD
        ldy #2
        jsr gotoxy
        lda #WHITE
        jsr putc
        lda #<t_baud
        ldy #>t_baud
        jsr prstr              ; "BAUD    " (value drawn by refresh)
        ldx #ROW_BAUD
        ldy #16
        jsr gotoxy
        lda #LGREY
        jsr putc
        lda #<t_rate
        ldy #>t_rate
        jsr prstr

        ; --- key hint line (row 22) ---
        ldx #ROW_HINT
        ldy #2
        jsr gotoxy
        lda #LGREY
        jsr putc
        lda #<t_hintline
        ldy #>t_hintline
        jsr prstr

        ; --- footer (row 24, never touch column 39) ---
        ldx #ROW_FOOT
        ldy #1
        jsr gotoxy
        lda #LBLUE
        jsr putc
        lda #<t_footer
        ldy #>t_footer
        jsr prstr
        jmp draw_tabs

; tab bar (row 6): active page in reverse cyan, others grey
draw_tabs:
        ldx #ROW_TABS
        ldy #1
        jsr gotoxy
        ldx #0
@t:     stx tmp
        cpx page
        bne @inact
        lda #RVON
        jsr putc
        lda #CYAN
        jsr putc
        jmp @name
@inact: lda #GREY
        jsr putc
@name:  ldx tmp
        lda tab_lo,x
        ldy tab_hi,x
        jsr prstr
        lda #RVOFF
        jsr putc
        ldx tmp
        inx
        cpx #NPAGES
        bne @t
        rts

; ---- frame primitives (current colour is used; callers set CYAN) --------
row_top:
        ldy #0
        jsr gotoxy
        lda #G_TL
        jsr putc
        jsr hor38
        lda #G_TR
        jmp putc
row_bottom:
        ldy #0
        jsr gotoxy
        lda #G_BL
        jsr putc
        jsr hor38
        lda #G_BR
        jmp putc
row_sep:
        ldy #0
        jsr gotoxy
        lda #G_LT
        jsr putc
        jsr hor38
        lda #G_RT
        jmp putc
; X = row, A/Y = title string. Separator with " TITLE " inlaid in yellow:
;   |-- TITLE -----...-----|
row_section:
        sta str
        sty str+1
        ldy #0
        jsr gotoxy
        lda #CYAN
        jsr putc
        lda #G_LT
        jsr putc
        lda #G_HOR
        jsr putc
        lda #YELLOW
        jsr putc
        lda str
        ldy str+1
        jsr prstr              ; Y = title length on return
        tya
        sta tmp
        lda #CYAN
        jsr putc
        lda #37                ; 38 inner - 1 leading line
        sec
        sbc tmp
        tax
@fill:  lda #G_HOR
        jsr putc
        dex
        bne @fill
        lda #G_RT
        jmp putc
hor38:  ldx #38
@l:     lda #G_HOR
        jsr putc
        dex
        bne @l
        rts

; ===================== pages ==============================================
; Blank the page area (rows 8..19) including the side bars, then draw the
; static part of the current page.
draw_page:
        jsr draw_tabs
        lda #CYAN
        jsr putc
        ldx #PAGE_TOP
@row:   stx tmp
        ldy #0
        jsr gotoxy
        lda #G_VER
        jsr putc
        ldx #38
        lda #' '
@sp:    jsr putc
        dex
        bne @sp
        lda #G_VER
        jsr putc
        ldx tmp
        inx
        cpx #PAGE_TOP+PAGE_ROWS
        bne @row
        lda page
        asl a
        tax
        lda page_draw+1,x
        pha
        lda page_draw,x
        pha
        rts
page_draw: .word page_mon_draw-1, page_log_draw-1, page_wire_draw-1, page_help_draw-1

; ---- MONITOR page: static labels ------------------------------------------
page_mon_draw:
        ldx #SEC_LAMPS
        lda #<t_lamps
        ldy #>t_lamps
        jsr row_section
        ldx #SEC_REGS
        lda #<t_regs
        ldy #>t_regs
        jsr row_section
        ldx #SEC_LINK
        lda #<t_link
        ldy #>t_link
        jsr row_section

        ; forget what the lamps showed: the page was just wiped
        lda #$ff
        sta verdict_prev
        ldx #NLAMPS-1
@inv:   sta lamp_prev,x
        dex
        bpl @inv

        lda have_acia
        bne @labels
        ; no adapter: every lamp dark, and say so
        ldx #NLAMPS-1
@dark:  stx tmp2
        lda #DGREY
        jsr set_lamp
        ldx tmp2
        dex
        bpl @dark
        lda #2
        jsr set_verdict
        jmp @link

@labels:
        ; "STATUS $xx01=" col 2, "COMMAND $xx02=" col 19
        ldx #ROW_REGS
        ldy #2
        jsr gotoxy
        lda #WHITE
        jsr putc
        lda #<t_status
        ldy #>t_status
        jsr prstr
        lda acia+1
        jsr prhex
        lda #<t_01
        ldy #>t_01
        jsr prstr
        ldx #ROW_REGS
        ldy #19
        jsr gotoxy
        lda #<t_cmd
        ldy #>t_cmd
        jsr prstr
        lda acia+1
        jsr prhex
        lda #<t_02
        ldy #>t_02
        jsr prstr

@link:  ldx #ROW_HEX
        ldy #2
        jsr gotoxy
        lda #WHITE
        jsr putc
        lda #<t_lastrx
        ldy #>t_lastrx
        jsr prstr
        ldx #ROW_TEXT
        ldy #2
        jsr gotoxy
        lda #<t_astext
        ldy #>t_astext
        jsr prstr

        ldx #ROW_KEYS1
        ldy #2
        jsr gotoxy
        lda #<t_menu1
        ldy #>t_menu1
        jsr prmenu
        ldx #ROW_KEYS2
        ldy #2
        jsr gotoxy
        lda #<t_menu2
        ldy #>t_menu2
        jmp prmenu

; ---- LOG page: static labels ---------------------------------------------
page_log_draw:
        ldx #SEC_DUMP
        lda #<t_dump
        ldy #>t_dump
        jsr row_section
        ldx #SEC_TXT
        lda #<t_txt
        ldy #>t_txt
        jmp row_section

; ---- WIRING page: all static -------------------------------------------------
page_wire_draw:
        ldx #PAGE_TOP
        lda #<t_wire0
        ldy #>t_wire0
        jsr row_section
        ldx #PAGE_TOP+1
        ldy #2
        jsr gotoxy
        lda #WHITE
        jsr putc
        lda #<w_head
        ldy #>w_head
        jsr prstr
        ; seven cable lines: "   TXD " + 10 line glyphs + " RXD" (+ note)
        ldx #0
@w:     stx tmp2
        txa
        clc
        adc #PAGE_TOP+2
        tax
        ldy #2
        jsr gotoxy
        lda #LGREEN
        jsr putc
        ldx tmp2
        lda wire_lo,x
        ldy wire_hi,x
        jsr prstr
        lda #CYAN
        jsr putc
        ldx #10
@ln:    lda #G_HOR
        jsr putc
        dex
        bne @ln
        lda #LGREEN
        jsr putc
        ldx tmp2
        lda wire2_lo,x
        ldy wire2_hi,x
        jsr prstr
        ldx tmp2
        inx
        cpx #7
        bne @w
        ldx #PAGE_TOP+9
        lda #<t_swap
        ldy #>t_swap
        jsr row_section
        ldx #PAGE_TOP+10
        ldy #2
        jsr gotoxy
        lda #LGREY
        jsr putc
        lda #<w_swap1
        ldy #>w_swap1
        jsr prstr
        ldx #PAGE_TOP+11
        ldy #2
        jsr gotoxy
        lda #<w_swap2
        ldy #>w_swap2
        jmp prstr

; ---- HELP page: all static --------------------------------------------------
page_help_draw:
        ldx #SEC_HKEYS
        lda #<t_keys
        ldy #>t_keys
        jsr row_section
        ldx #0
@k:     stx tmp2
        txa
        clc
        adc #ROW_HKEYS
        tax
        ldy #2
        jsr gotoxy
        lda #WHITE
        jsr putc
        ldx tmp2
        lda hk_lo,x
        ldy hk_hi,x
        jsr prmenu
        ldx tmp2
        inx
        cpx #4
        bne @k
        ldx #SEC_HOWTO
        lda #<t_howto
        ldy #>t_howto
        jsr row_section
        ldx #0
@h:     stx tmp2
        txa
        clc
        adc #ROW_HOWTO
        tax
        ldy #2
        jsr gotoxy
        lda #LGREY
        jsr putc
        ldx tmp2
        lda hh_lo,x
        ldy hh_hi,x
        jsr prstr
        ldx tmp2
        inx
        cpx #6
        bne @h
        rts

; print a key menu string: '[' switches to reverse cyan, ']' back to white.
prmenu:
        sta str
        sty str+1
        ldy #0
@l:     lda (str),y
        beq @e
        cmp #'['
        beq @on
        cmp #']'
        beq @off
        jsr putc
@n:     iny
        bne @l
@e:     rts
@on:    lda #RVON
        jsr putc
        lda #CYAN
        jsr putc
        jmp @n
@off:   lda #RVOFF
        jsr putc
        lda #WHITE
        jsr putc
        jmp @n

; print " $" + base_hi + "00"
prbase: lda #' '
        jsr putc
        lda #'$'
        jsr putc
        lda acia+1
        jsr prhex
        lda #'0'
        jsr putc
        lda #'0'
        jmp putc

; ===================== live refresh =======================================
refresh:
        ; BAUD value (row 4, col 10, 5 chars right-aligned) - always
        ldx #ROW_BAUD
        ldy #10
        jsr gotoxy
        lda #CYAN
        jsr putc
        ldx baud_idx
        lda baud_lo,x
        ldy baud_hi,x
        jsr prstr
        lda page
        beq refresh_mon
        cmp #PG_LOG
        bne :+
        jmp refresh_log        ; too far for a branch
:       rts

; ---- MONITOR page dynamic part --------------------------------------------
refresh_mon:
        lda have_acia
        bne @live
        rts

@live:  ; STATUS hex (col 15) and COMMAND hex (col 33)
        ldx #ROW_REGS
        ldy #15
        jsr gotoxy
        lda #CYAN
        jsr putc
        lda #'$'
        jsr putc
        lda last_status
        jsr prhex
        ldx #ROW_REGS
        ldy #33
        jsr gotoxy
        lda #CYAN
        jsr putc
        lda #'$'
        jsr putc
        ldy #R_CMD
        lda (acia),y
        sta last_cmd
        jsr prhex

        ; ---- lamps: DCD DSR DTR RTS RX TX ERR ----
        lda last_status
        and #$40               ; cable DCD = 6551 "DSR" pin on SwiftLink; 0 = carrier
        jsr col_low
        ldx #0
        jsr set_lamp
        lda last_status
        and #$20               ; cable DSR = 6551 "DCD" pin on SwiftLink; 0 = ready
        jsr col_low
        ldx #1
        jsr set_lamp
        lda last_cmd
        and #$01
        jsr col_high
        ldx #2
        jsr set_lamp
        lda last_cmd
        and #$0c               ; 00 = RTS off, anything else = RTS asserted
        jsr col_high
        ldx #3
        jsr set_lamp
        lda rx_count           ; RX / TX flash when bytes moved since the last refresh
        cmp prev_rx
        sta prev_rx
        jsr col_act
        ldx #4
        jsr set_lamp
        lda tx_count
        cmp prev_tx
        sta prev_tx
        jsr col_act
        ldx #5
        jsr set_lamp
        lda err_latched
        and #$07
        beq @noerr
        lda #RED
        bne @errl
@noerr: lda #DGREY
@errl:  ldx #6
        jsr set_lamp

        ; ---- one-line verdict ----
        lda last_status
        and #$40
        beq @online
        lda #0
        beq @verd
@online:lda #1
@verd:  jsr set_verdict

        ; last 8 received bytes as hex (oldest first), col 11
        ldx #ROW_HEX
        ldy #11
        jsr gotoxy
        lda #CYAN
        jsr putc
        lda rxhead
        sec
        sbc #8
        sta ridx
        ldx #8
        jsr dump_hex           ; 8 bytes "xx "
        ; same bytes as text, col 11
        ldx #ROW_TEXT
        ldy #11
        jsr gotoxy
        lda #LGREEN
        jsr putc
        lda rxhead
        sec
        sbc #8
        sta ridx
        ldx #8
        jsr dump_txt

        ; counters
        ldx #ROW_COUNT
        ldy #2
        jsr gotoxy
        lda #WHITE
        jsr putc
        lda #<l_txc
        ldy #>l_txc
        jsr prstr
        lda #CYAN
        jsr putc
        lda tx_count
        ldx tx_count+1
        jsr prdec16
        lda #WHITE
        jsr putc
        lda #<l_rxc
        ldy #>l_rxc
        jsr prstr
        lda #CYAN
        jsr putc
        lda rx_count
        ldx rx_count+1
        jsr prdec16
        lda #WHITE
        jsr putc
        lda #<l_frc
        ldy #>l_frc
        jsr prstr
        lda frm_count
        ora frm_count+1
        beq @frok
        lda #RED
        jsr putc
        jmp @frp
@frok:  lda #CYAN
        jsr putc
@frp:   lda frm_count
        ldx frm_count+1
        jsr prdec16
        lda err_latched
        and #$01
        ldx #<s_par
        ldy #>s_par
        jsr pr_flag
        lda err_latched
        and #$04
        ldx #<s_ovr
        ldy #>s_ovr
        jmp pr_flag

; ---- lamp helpers -----------------------------------------------------------
; colour for an active-low bit (flags from the AND): 0 = lit
col_low:
        beq col_lit
col_dark:
        lda #DGREY
        rts
col_lit:lda #LGREEN
        rts
; colour for an active-high bit: non-zero = lit
col_high:
        bne col_lit
        beq col_dark
; colour for an activity lamp (flags from the CMP): changed = flash yellow
col_act:
        beq col_dark
        lda #YELLOW
        rts

; set_lamp: X = lamp number, A = colour code. Draws a solid block on ROW_LAMP
; and the name below it (white when lit, grey when dark). Only redraws when
; the colour changed, so an idle screen costs nothing.
set_lamp:
        cmp lamp_prev,x
        beq @same
        sta lamp_prev,x
        sta lamp_c
        stx lamp_i
        ldy lamp_xpos,x
        ldx #ROW_LAMP
        jsr gotoxy
        lda lamp_c
        jsr putc
        lda #RVON
        jsr putc
        lda #' '
        jsr putc
        jsr putc
        jsr putc
        lda #RVOFF
        jsr putc
        ldx lamp_i
        ldy lamp_xpos,x
        ldx #ROW_LLBL
        jsr gotoxy
        lda lamp_c
        cmp #DGREY
        beq @dim
        lda #WHITE
        bne @name
@dim:   lda #GREY
@name:  jsr putc
        lda lamp_i
        asl a
        asl a
        tax
        lda lamp_lbl,x
        jsr putc
        lda lamp_lbl+1,x
        jsr putc
        lda lamp_lbl+2,x
        jsr putc
@same:  rts

; set_verdict: A = 0 standby, 1 online, 2 no adapter
set_verdict:
        cmp verdict_prev
        beq @same
        sta verdict_prev
        ldx #ROW_VERDICT
        ldy #2
        jsr gotoxy
        ldx verdict_prev
        lda verd_col,x
        jsr putc
        lda verd_lo,x
        ldy verd_hi,x
        jmp prstr
@same:  rts

; ---- LOG page dynamic part -------------------------------------------------
; 6 rows x 8 bytes hex + text (last 48 bytes), then 4 rows x 36 chars text
; (last 144 bytes). Oldest first, newest bottom-right.
refresh_log:
        lda have_acia
        bne :+
        rts
:       lda rxhead
        sec
        sbc #48
        sta ridx
        ldx #0
@row:   stx tmp2
        txa
        clc
        adc #ROW_DUMP
        tax
        ldy #2
        jsr gotoxy
        lda #CYAN
        jsr putc
        lda ridx
        pha                    ; remember row start for the text column
        ldx #8
        jsr dump_hex           ; advances ridx by 8
        lda #' '
        jsr putc
        lda #LGREEN
        jsr putc
        pla
        pha
        sta ridx
        ldx #8
        jsr dump_txt           ; advances ridx by 8 again
        pla
        clc
        adc #8
        sta ridx
        ldx tmp2
        inx
        cpx #6
        bne @row

        lda rxhead
        sec
        sbc #144
        sta ridx
        ldx #0
@trow:  stx tmp2
        txa
        clc
        adc #ROW_TXT
        tax
        ldy #2
        jsr gotoxy
        lda #LGREEN
        jsr putc
        ldx #36
        jsr dump_txt
        ldx tmp2
        inx
        cpx #4
        bne @trow
        rts

; print X bytes from rxbuf[ridx] as "xx " each; advances ridx
dump_hex:
        stx dcount
@l:     ldx ridx
        lda rxbuf,x
        inc ridx
        jsr prhex
        lda #' '
        jsr putc
        dec dcount
        bne @l
        rts
; print X bytes from rxbuf[ridx] as text; advances ridx
dump_txt:
        stx dcount
@l:     ldx ridx
        lda rxbuf,x
        inc ridx
        jsr prchar
        dec dcount
        bne @l
        rts

; A = flag (0/non-0), X/Y = string: red if set, grey if clear
pr_flag:
        cmp #0
        beq @clr
        lda #RED
        jsr putc
        jmp @p
@clr:   lda #GREY
        jsr putc
@p:     txa
        jmp prstr

; ===================== keyboard ===========================================
handle_key:
        jsr GETIN
        beq @done
        ; function keys select pages (before the $7f mask)
        cmp #K_F1
        bcc @letter
        cmp #K_F7+1
        bcs @letter
        sec
        sbc #K_F1
        jmp set_page
@letter:
        and #$7f               ; accept shifted letters too
        cmp #'1'
        bcc @scan0
        cmp #'4'+1
        bcs @scan0
        sec
        sbc #'1'               ; '1'..'4' also select pages
        jmp set_page
@scan0: ldx #0
@scan:  cmp key_tab,x
        beq @hit
        inx
        cpx #NKEYS
        bne @scan
@done:  rts
@hit:   txa
        asl a
        tax
        lda key_jmp+1,x
        pha
        lda key_jmp,x
        pha
        rts                    ; "jump" to the handler via the stack

NKEYS = 9
key_tab: .byte "DRBICTAQS"
; addresses minus 1, because RTS adds 1
key_jmp: .word key_dtr-1, key_rts-1, key_baud-1, key_init-1
         .word key_clear-1, key_test-1, key_at-1, key_quit-1
         .word key_sweep-1

; A = page number
set_page:
        cmp page
        beq @same
        sta page
        jsr draw_page
        jmp refresh
@same:  rts

key_dtr:
        lda have_acia
        bne :+
        jmp noacia
:       ldy #R_CMD
        lda (acia),y
        eor #$01               ; flip DTR
        sta (acia),y
        and #$01
        beq @off
        lda #<m_dtr_on
        ldy #>m_dtr_on
        jmp msg
@off:   lda #<m_dtr_off
        ldy #>m_dtr_off
        jmp msg

key_rts:
        lda have_acia
        bne :+
        jmp noacia
:       ldy #R_CMD
        lda (acia),y
        and #$0c
        beq @assert
        lda (acia),y
        and #$f3               ; transmitter control 00: RTS off
        sta (acia),y
        lda #<m_rts_off
        ldy #>m_rts_off
        jmp msg
@assert:lda (acia),y
        and #$f3
        ora #$08               ; 10: RTS on, no tx IRQ (never 11 = BREAK)
        sta (acia),y
        lda #<m_rts_on
        ldy #>m_rts_on
        jmp msg

key_baud:
        lda have_acia
        bne :+
        jmp noacia
:       ldx baud_idx
        inx
        cpx #NBAUD
        bne @ok
        ldx #0
@ok:    stx baud_idx
        jsr apply_baud
        lda #<m_baud
        ldy #>m_baud
        jmp msg

key_init:
        lda have_acia
        bne :+
        jmp noacia
:       jsr init_acia
        lda #<m_init
        ldy #>m_init
        jmp msg

key_clear:
        jsr reset_counters
        jsr draw_page          ; wipes stale hex/text instantly
        jsr refresh
        lda #<m_clear
        ldy #>m_clear
        jmp msg

key_test:
        lda have_acia
        bne :+
        jmp noacia
:       jsr dtr_is_on
        bne :+
        jmp dtroff
:       lda #0
        sta tx_timeout
        ldx #16
@l:     txa
        pha
        lda #$55               ; 'U' = 01010101, the auto-baud pattern
        jsr send_byte
        pla
        tax
        lda tx_timeout         ; one timeout is enough: do not freeze 16 times
        bne @end
        dex
        bne @l
@end:   lda tx_timeout
        beq :+
        jmp txfail
:       lda #<m_test
        ldy #>m_test
        jmp msg

key_at:
        lda have_acia
        bne :+
        jmp noacia
:       jsr dtr_is_on
        bne :+
        jmp dtroff
:       lda #0
        sta tx_timeout
        jsr send_at
        lda tx_timeout
        beq :+
        jmp txfail
:       lda #<m_at
        ldy #>m_at
        jmp msg

; "AT" + CR; stops at the first timeout
send_at:
        lda #'A'
        jsr send_byte
        lda tx_timeout
        bne @x
        lda #'T'
        jsr send_byte
        lda tx_timeout
        bne @x
        lda #$0d
        jsr send_byte
@x:     rts

; ===================== baud sweep =========================================
; Try every rate: send CR (ends whatever garbage the last rate left in
; tcpser's command buffer), then AT + CR, and look for "OK" in what comes
; back. Stops at the first rate that answers and leaves the chip there.
key_sweep:
        lda have_acia
        bne :+
        jmp noacia
:       jsr dtr_is_on
        bne :+
        jmp dtroff
:       lda baud_idx
        sta sw_orig
        lda #<m_sweep
        ldy #>m_sweep
        jsr msg
        lda #0
        sta baud_idx
@rate:  jsr apply_baud
        jsr refresh            ; shows the rate being tried
        lda #0
        sta tx_timeout
        lda #$0d
        jsr send_byte
        lda tx_timeout
        bne @fail
        lda #12                ; 0.2 s: let an ERROR for the garbage pass
        jsr wait_jiffies
        lda rxhead
        sta sw_mark
        jsr send_at
        lda tx_timeout
        bne @fail
        lda #45                ; 0.75 s for the answer
        jsr wait_ok
        bcs @found
        inc baud_idx
        lda baud_idx
        cmp #NBAUD
        bne @rate
        lda sw_orig            ; nobody answered: back to where we were
        sta baud_idx
        jsr apply_baud
        jsr refresh
        lda #<m_swnone
        ldy #>m_swnone
        jmp msg
@found: jsr refresh
        lda #<m_swok
        ldy #>m_swok
        jmp msg
@fail:  lda sw_orig
        sta baud_idx
        jsr apply_baud
        jmp txfail

; wait A jiffies, keeping the receiver served
wait_jiffies:
        sta sw_wait
        lda JIFFY
        sta sw_t0
@l:     jsr poll_rx
        lda JIFFY
        sec
        sbc sw_t0
        cmp sw_wait
        bcc @l
        rts

; wait up to A jiffies for "OK" among the bytes received since sw_mark.
; C=1 when found.
wait_ok:
        sta sw_wait
        lda JIFFY
        sta sw_t0
@l:     jsr poll_rx
        ldx sw_mark
@s:     cpx rxhead
        beq @none
        lda rxbuf,x
        and #$7f
        inx
        cmp #'O'
        bne @s
        cpx rxhead
        beq @none
        lda rxbuf,x
        and #$7f
        cmp #'K'
        bne @s                 ; this byte may itself be an 'O': look again
        sec
        rts
@none:  lda JIFFY
        sec
        sbc sw_t0
        cmp sw_wait
        bcc @l
        clc
        rts

dtroff: lda #<m_dtroff
        ldy #>m_dtroff
        jmp msg

txfail: lda #<m_txfail
        ldy #>m_txfail
        jmp msg

noacia: lda #<m_noacia
        ldy #>m_noacia
        jmp msg

key_quit:
        jsr unhook_vectors     ; receiver interrupt off, KERNAL vectors back
        lda #$09
        jsr CHROUT             ; SHIFT + C= works again
        lda #14                ; restore the default C64 look
        sta VBORDER
        lda #6
        sta VBG
        lda #CLS
        jsr CHROUT
        lda #LBLUE
        jsr CHROUT
        lda #<m_bye
        ldy #>m_bye
        jsr prstr
        ; We arrived here through handle_key's RTS-dispatch, so the stack now
        ; holds only mainloop's return address. Drop it and return to the
        ; BASIC stub instead.
        pla
        pla
        rts

; ===================== status line ========================================
; msg: print a message on ROW_MSG (yellow), cols 2..37. A=lo, Y=hi.
msg:
        sta msgptr
        sty msgptr+1
        ldx #ROW_MSG
        ldy #1
        jsr gotoxy
        ldx #38                ; blank the inner width
        lda #' '
@clr:   jsr putc
        dex
        bne @clr
        ldx #ROW_MSG
        ldy #2
        jsr gotoxy
        lda #YELLOW
        jsr putc
        lda msgptr
        ldy msgptr+1
        jmp prstr

reset_counters:
        lda #0
        sta tx_count
        sta tx_count+1
        sta rx_count
        sta rx_count+1
        sta frm_count
        sta frm_count+1
        sta err_latched
        sta rxhead
        sta tx_timeout
        ldx #0
@z:     sta rxbuf,x
        inx
        bne @z
        rts

; ===================== helpers ============================================
; putc: CHROUT that keeps the receiver serviced. CHROUT takes ~100 us and a
; full refresh prints ~250 characters; at 2400 baud a byte lands every 4 ms,
; so polling only once per main-loop pass lost bytes (RX 6 of 9 in testing).
; Preserves A, X, Y.
putc:
        sta pc_a
        stx pc_x
        sty pc_y
        jsr CHROUT
        jsr poll_rx
        ldy pc_y
        ldx pc_x
        lda pc_a
        rts

; print null-terminated string: A=lo, Y=hi. Returns Y = length.
prstr:
        sta str
        sty str+1
        ldy #0
@l:     lda (str),y
        beq @e
        jsr putc
        iny
        bne @l
@e:     rts

; cursor to row=X, col=Y
gotoxy:
        clc
        jsr PLOT
        rts

; print A as two hex digits
prhex:
        pha
        lsr a
        lsr a
        lsr a
        lsr a
        jsr prnyb
        pla
        and #$0f
        jsr prnyb
        rts
prnyb:
        and #$0f
        ora #$30
        cmp #$3a
        bcc @o
        adc #$06
@o:     jmp putc

; print 16-bit value A (lo) / X (hi) as five decimal digits
prdec16:
        sta d16
        stx d16+1
        ldx #0                 ; index into the power-of-ten table
@digit: lda #0
        sta digit
@sub:   lda d16
        sec
        sbc pow10_lo,x
        tay
        lda d16+1
        sbc pow10_hi,x
        bcc @out               ; went negative: digit done
        sta d16+1
        sty d16
        inc digit
        jmp @sub
@out:   lda digit
        ora #$30
        jsr putc
        inx
        cpx #4
        bne @digit
        lda d16                ; what is left is the units digit
        ora #$30
        jmp putc
pow10_lo: .byte <10000, <1000, <100, <10
pow10_hi: .byte >10000, >1000, >100, >10

; print a received byte as text: 7-bit ASCII, lowercase folded to uppercase,
; anything unprintable as '.'
prchar:
        and #$7f
        cmp #$20
        bcc @dot
        cmp #$22               ; a quote would put the KERNAL editor in quote
        bne :+                 ; mode: colour codes then print as glyphs
        lda #$27
:
        cmp #$7f
        beq @dot
        cmp #$61
        bcc @ok
        cmp #$7b
        bcs @ok
        and #$5f               ; a-z -> A-Z (PETSCII set 1 shows uppercase)
@ok:    jmp putc
@dot:   lda #'.'
        jmp putc

; ===================== data ===============================================
have_acia:   .byte 0
page:        .byte PG_MON
baud_idx:    .byte DEF_BAUD
last_status: .byte 0
lamp_prev:   .res NLAMPS, $ff
lamp_c:      .byte 0
lamp_i:      .byte 0
verdict_prev:.byte $ff
prev_rx:     .byte 0
prev_tx:     .byte 0
isr_status:  .byte 0
hooked:      .byte 0
isr_mode:    .byte 0          ; 0 polled, 1 NMI, 2 IRQ (set by the handlers)
old_irq:     .word 0
old_nmi:     .word 0
sb_byte:     .byte 0
sb_try:      .byte 0
sw_orig:     .byte 0
sw_mark:     .byte 0
sw_wait:     .byte 0
sw_t0:       .byte 0
last_cmd:    .byte 0
last_tick:   .byte 0
err_latched: .byte 0
tx_count:    .word 0
rx_count:    .word 0
frm_count:   .word 0
tx_timeout:  .byte 0
rxhead:      .byte 0
ridx:        .byte 0
dcount:      .byte 0
digit:       .byte 0
tmp2:        .byte 0
d16:         .word 0
msgptr:      .word 0
pc_a:        .byte 0
pc_x:        .byte 0
pc_y:        .byte 0
rxbuf:       .res 256, 0

; 6551 control-register baud nibbles and the REAL (doubled) rate they give
; on SwiftLink / Turbo232 / GLINK232 hardware.
baud_nib:    .byte $05, $07, $08, $0a, $0c, $0e, $0f
baud_lo:     .byte <b300, <b1200, <b2400, <b4800, <b9600, <b19200, <b38400
baud_hi:     .byte >b300, >b1200, >b2400, >b4800, >b9600, >b19200, >b38400
b300:        .byte "  300", 0
b1200:       .byte " 1200", 0
b2400:       .byte " 2400", 0
b4800:       .byte " 4800", 0
b9600:       .byte " 9600", 0
b19200:      .byte "19200", 0
b38400:      .byte "38400", 0

; tab names carry their own padding and are printed back to back from
; column 1: 12 + 8 + 9 + 9 = 38 = exactly the inner width.
tab_lo:   .byte <tb_mon, <tb_log, <tb_wire, <tb_help
tab_hi:   .byte >tb_mon, >tb_log, >tb_wire, >tb_help
tb_mon:   .byte " F1 MONITOR ", 0      ; 12
tb_log:   .byte " F3 LOG ", 0          ;  8
tb_wire:  .byte " F5 WIRE ", 0         ;  9
tb_help:  .byte " F7 HELP ", 0         ;  9

; title bar: exactly 38 characters (inner width), symmetric shading
t_title:  .byte G_SHADE, G_SHADE, G_SHADE, G_SHADE, G_SHADE, " "
          .byte "TCPSER LINK ANALYZER  V0.3"
          .byte " ", G_SHADE, G_SHADE, G_SHADE, G_SHADE, G_SHADE, 0
; section titles (inlaid in the separators)
t_regs:   .byte " 6551 REGISTERS ", 0
t_link:   .byte " LAST RECEIVED ", 0
t_lamps:  .byte " LINE ", 0
; lamp columns (3 wide, 5 apart) and names, 4 bytes each
lamp_xpos:.byte 3, 8, 13, 18, 23, 28, 33
lamp_lbl: .byte "DCD", 0, "DSR", 0, "DTR", 0, "RTS", 0, " RX", 0, " TX", 0, "ERR", 0
verd_col: .byte LGREY, LGREEN, RED
verd_lo:  .byte <v_stby, <v_online, <v_none
verd_hi:  .byte >v_stby, >v_online, >v_none
v_stby:   .byte "    --- STANDBY: NO CARRIER ---     ", 0
v_online: .byte RVON, "   >>> ONLINE: CARRIER DETECT <<<   ", RVOFF, 0
v_none:   .byte "NO 6551 FOUND: CHECK CART + JUMPERS ", 0
t_keys:   .byte " KEYS ", 0
t_howto:  .byte " HOW TO ", 0
t_dump:   .byte " RX HEX DUMP - LAST 48 BYTES ", 0
t_txt:    .byte " RX AS TEXT - LAST 144 BYTES ", 0
t_wire0:  .byte " CABLE: PC USB-SERIAL TO C64 CART ", 0
t_swap:   .byte " SWIFTLINK PIN SWAP ", 0

;                     123456789012345678901234567890123456  (36 usable)
t_adapter:.byte "ADAPTER ", 0
t_found:  .byte "6551 ACIA AT", 0
t_none:   .byte "NONE AT $DE00 OR $DF00", 0
t_baud:   .byte "BAUD    ", 0
t_rate:   .byte "8N1  (SWIFTLINK RATE)", 0
t_status: .byte "STATUS $", 0
t_01:     .byte "01=", 0
t_cmd:    .byte "COMMAND $", 0
t_02:     .byte "02=", 0
t_lastrx: .byte "LAST RX  ", 0
t_astext: .byte "AS TEXT  ", 0
t_menu1:  .byte "[D] DTR [R] RTS [B] BAUD [S] SWEEP [I] INIT", 0
t_menu2:  .byte "[T] SEND U  [A] SEND AT  [C] CLR  [Q] QUIT", 0
t_hintline:.byte "F1-F7 OR 1-4 PAGES   Q QUIT TO BASIC", 0
t_footer: .byte "DCD/DSR = CABLE STATE (6551 BITS 6/5)", 0

; wiring page: left signal, 14 line glyphs drawn by code, right signal + note
wire_lo:  .byte <w1a, <w2a, <w3a, <w4a, <w5a, <w6a, <w7a
wire_hi:  .byte >w1a, >w2a, >w3a, >w4a, >w5a, >w6a, >w7a
wire2_lo: .byte <w1b, <w2b, <w3b, <w4b, <w5b, <w6b, <w7b
wire2_hi: .byte >w1b, >w2b, >w3b, >w4b, >w5b, >w6b, >w7b
w_head:   .byte "PC (USB-SERIAL)   C64 CARTRIDGE", 0
w1a:      .byte "   TXD ", 0
w1b:      .byte " RXD", 0
w2a:      .byte "   RXD ", 0
w2b:      .byte " TXD", 0
w3a:      .byte "   RTS ", 0
w3b:      .byte " CTS", 0
w4a:      .byte "   CTS ", 0
w4b:      .byte " RTS", 0
w5a:      .byte "   DTR ", 0
w5b:      .byte " DCD  <- CARRIER", 0
w6a:      .byte "   DSR ", 0
w6b:      .byte " DTR  <- HANG-UP", 0
w7a:      .byte "   GND ", 0
w7b:      .byte " GND", 0
w_swap1:  .byte "CABLE DCD -> 6551 DSR PIN (BIT 6)", 0
w_swap2:  .byte "CABLE DSR -> 6551 DCD PIN (BIT 5)", 0

; help page: 4 key rows (prmenu syntax) + 6 how-to rows
hk_lo:    .byte <hk1, <hk2, <hk3, <hk4
hk_hi:    .byte >hk1, >hk2, >hk3, >hk4
hk1:      .byte "[D] [R] DTR, RTS   [I] RESET ACIA 8N1", 0
hk2:      .byte "[B] NEXT BAUD      [S] FIND THE BAUD", 0
hk3:      .byte "[T] SEND 16 X $55  [A] SEND AT + CR", 0
hk4:      .byte "[C] CLEAR LOG      [Q] QUIT TO BASIC", 0
hh_lo:    .byte <hh1, <hh2, <hh3, <hh4, <hh5, <hh6
hh_hi:    .byte >hh1, >hh2, >hh3, >hh4, >hh5, >hh6
hh1:      .byte "1 PC: TCPSER -D /DEV/TTYUSB0 -S 2400", 0
hh2:      .byte "2 PRESS S: TRIES EVERY RATE UNTIL", 0
hh3:      .byte "  TCPSER ANSWERS OK. OR B, THEN A.", 0
hh4:      .byte "  FRAMING > 0 = THE BAUD IS WRONG.", 0
hh5:      .byte "3 TOGGLE D/R: WATCH TCPSER'S CONTROL", 0
hh6:      .byte "  LINE LOG TO MAP THE CABLE. F3=LOG", 0

l_txc:    .byte "TX ", 0
l_rxc:    .byte " RX ", 0
l_frc:    .byte " FRM ", 0

; NOTE: character set 1 renders lowercase ASCII as graphics, so every state
; word is uppercase; "off" states are distinguished by colour (grey).
s_par:    .byte " PAR", 0
s_ovr:    .byte " OVR", 0

m_hello:  .byte "READY. PRESS A TO SEND AT TO TCPSER.", 0
m_dtr_on: .byte "DTR ASSERTED", 0
m_dtr_off:.byte "DTR DROPPED", 0
m_rts_on: .byte "RTS ASSERTED", 0
m_rts_off:.byte "RTS DROPPED", 0
m_baud:   .byte "BAUD CHANGED, CHIP REPROGRAMMED", 0
m_init:   .byte "ACIA RESET: 8N1, DTR+RTS ON", 0
m_clear:  .byte "LOG AND COUNTERS CLEARED", 0
m_test:   .byte "SENT 16 X $55 (U) AUTO-BAUD PATTERN", 0
m_at:     .byte "SENT AT+CR. WATCH LAST RX FOR OK.", 0
m_txfail: .byte "TX TIMEOUT: TRANSMITTER NOT READY", 0
m_noacia: .byte "NO 6551 DETECTED", 0
m_dtroff: .byte "DTR IS OFF: CANNOT SEND. PRESS D", 0
m_sweep:  .byte "SWEEP: SENDING AT AT EVERY RATE ...", 0
m_swok:   .byte "SWEEP: TCPSER ANSWERS AT THIS BAUD", 0
m_swnone: .byte "SWEEP: NO ANSWER AT ANY RATE", 0
m_bye:    .byte "73! LINK ANALYZER DONE.", $0d, 0
