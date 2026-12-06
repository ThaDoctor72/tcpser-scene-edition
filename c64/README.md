# TCPSER LINK ANALYZER — C64 side (v0.3)

An interactive Commodore 64 program that pairs with **tcpser** to diagnose an
RS232 cartridge and its cabling. It runs on a real C64 (or in VICE) and reads
the 6551 ACIA registers directly, something the PC side of tcpser cannot see,
so you can watch the actual DCD / DSR / DTR / RTS handshake bits, send test
bytes, and read tcpser's replies on the C64 screen.

<p align="center">
  <img src="shot.png" alt="MONITOR page: line lamps, ONLINE bar, 6551 registers and the last bytes received" width="384">
  <img src="shot-log.png" alt="LOG page: hex dump and text view of everything tcpser sent" width="384">
</p>

> Status: **v0.3** (2026-12). Tested in VICE's SwiftLink emulation, with the
> cartridge interrupt on NMI, on IRQ and not connected: against a live tcpser
> over ip232 (`AT` → `OK`, `RING` / `CONNECT`, carrier lamp) and with 2000-byte
> bursts at 38400. **Not yet run on a real cartridge.**

## What it does

- Probes for a 6551 ACIA (SwiftLink, Turbo232, GLINK232) at `$DE00`, then
  `$DF00` (the alternate jumper setting). The probe saves and restores the
  control register, so it leaves the chip exactly as it found it.
- Initialises the chip to **8N1, DTR + RTS asserted** at a selectable baud
  rate (300 … 38400, shown as the real SwiftLink-doubled rate).
- **Receives by interrupt.** The receiver interrupt is on and both the NMI
  and the IRQ vector are hooked, so it works with either jumper setting;
  polling remains as a fallback when the interrupt line is not connected.
  With the jumper on NMI nothing is lost at 38400. On IRQ the KERNAL's own
  60 Hz handler still costs a few bytes at 38400 (19200 is fine); polled
  only, stay at 9600 or below.
- **Line lamps** on the MONITOR page: DCD, DSR, DTR, RTS, RX, TX, ERR, with a
  one-line verdict (`ONLINE: CARRIER DETECT` / `STANDBY: NO CARRIER`). RX and
  TX flash when bytes move.
- **Baud sweep** (`S`): tries every rate, sends `AT`, and stops at the one
  where tcpser answers `OK`.
- **Live register readout** (STATUS and COMMAND in hex), decoded to the state
  of the RS232 *cable* lines (see "Pin swap" below), plus latched parity /
  overrun flags and a framing-error counter (bytes that arrived with a
  framing error: the baud rate is wrong).
- **Receive log**: a 256-byte ring. The MONITOR page shows the last 8 bytes
  as hex and text; the LOG page shows a 48-byte hex dump and a 144-character
  text view, so a whole `RING` / `CONNECT 38400` exchange is readable.
- **Link tests**: send `AT` + CR and watch for tcpser's `OK` (this is the
  baud-rate test), or send 16 × `$55` ('U', the alternating-bit auto-baud
  pattern). TX / RX / framing counters are 16-bit.
- Four pages: **F1 MONITOR**, **F3 LOG**, **F5 WIRE** (cable diagram and the
  pin-swap explanation), **F7 HELP**. The keys 1–4 select pages too.

### Keys

| Key | Action |
|-----|--------|
| `D` | toggle DTR (command register bit 0) |
| `R` | toggle RTS (transmitter control bits; never selects "transmit BREAK") |
| `B` | next baud rate: 300, 1200, 2400, 4800, 9600, 19200, 38400 |
| `S` | baud sweep: find the rate at which tcpser answers `AT` with `OK` |
| `I` | reset the ACIA: 8N1, DTR + RTS on |
| `T` | send 16 × `$55` |
| `A` | send `AT` + CR |
| `C` | clear the log and counters |
| `Q` | quit back to BASIC (restores colours, the KERNAL vectors, and turns the receiver interrupt off) |
| `F1` `F3` `F5` `F7` or `1`–`4` | pages |

### How to use it with tcpser

1. On the PC: `tcpser -d /dev/ttyUSB0 -s 2400 -p 6400` (or `-Z` for the
   analyzer). Start the C64 program.
2. Press `S`. The sweep stops at the rate where tcpser answers `OK`. By
   hand: press `A`; if `LAST RX` shows `..OK..` the rate matches, otherwise
   press `B` and `A` again.
3. Press `D` and `R` while watching tcpser's log at `-l 4`: it prints
   "DTR has gone low/high" as the control lines change, which tells you how
   the cable is wired. The F5 page shows the expected cable. tcpser reads
   the C64's DTR on the PC's **DSR** input (a standard null-modem cable
   joins DSR and DCD, so it works as it is).
   `T` and `A` refuse to send while DTR is off: a 6551 then keeps its
   transmitter disabled but still reports "ready".
4. Press `F3` to read everything tcpser sent (banner, RING, CONNECT …).

## Pin swap: why DCD is status bit 6

The 6551's status register has `/DCD` on bit 5 and `/DSR` on bit 6, both
active low (a **0** bit means the line is asserted). SwiftLink-class
cartridges wire the RS232 **DCD** pin to the chip's **DSR** input and RS232
DSR to the chip's DCD input, so that the 6551 receiver (which is gated by its
own DCD input) keeps working without carrier. The analyzer therefore reads
the cable's DCD from bit 6 and DSR from bit 5, and the footer says so. This
was verified in VICE's SwiftLink mode: when tcpser raises DCD, status goes
from `$50` to `$10` (bit 6 clears).

The v0.1 version showed `DCD: ON` whenever bit 5 was set, which is the
*inactive* state of the wrong line; it also reprogrammed the chip to 19200
baud as a side effect of the detection probe, toggled a command-register bit
that could select "transmit BREAK", had no receive display at all, and hung
on quit. All fixed in v0.2.

## Build

Requires **cc65** (`ca65`/`ld65`) and, for VICE targets, **VICE** (`x64sc`,
`c1541`).

```sh
make            # -> tcpser-link.prg and tcpser-link.d64
make run        # launch in VICE as it is configured (no ACIA unless your vicerc enables one)
make shot       # headless render without a 6551 to shot-none.png
make shot-live  # headless render of a LIVE session against ../tcpser over ip232
make run-live   # interactive VICE session against ../tcpser over ip232
```

The source is assembled **without** `-t c64` on purpose, so string literals
stay raw ASCII (`$41-$5A`), which character set 1 prints as uppercase. For the
same reason every state word on screen is uppercase: lowercase ASCII would
render as graphics glyphs.

### Testing in VICE against tcpser

`make run-live` wires it all up: `../tcpser -v 25232 -p 16901 -i S0=1`
(ip232 on loopback, auto-answer), and VICE with
`-acia1 -acia1base 0xDE00 -acia1mode 1 -acia1irq 1 -myaciadev 0 -rsdev1
127.0.0.1:25232 -rsdev1ip232` (`-acia1irq 1` = NMI, the usual SwiftLink
jumper; 2 = IRQ, 0 = not connected). Press `A` on the C64 and `OK` appears; connect
a telnet client to port 16901 and `RING`, `CONNECT` and the carrier light
appear. The screenshots above come from such a session.

## Run on hardware

- **Real C64**: copy `tcpser-link.d64` to an SD2IEC / 1541 Ultimate / real
  disk and `LOAD"*",8,1` then `RUN`, or transfer `tcpser-link.prg`.
- **VICE** without tcpser: `x64sc -autostart tcpser-link.prg` shows
  `ADAPTER NONE` unless ACIA emulation is enabled.

Detection caveat: the probe cannot tell a 6551 from other read/write
registers in the I/O area. A GeoRAM is reported at `$DE00` and a REU at
`$DF00`, and the tool then writes to those registers as if they were a 6551.
Remove other I/O-area cartridges before you run it.

RUN/STOP + RESTORE while the tool runs gives the vectors back to the KERNAL
but leaves the receiver interrupt on; quit with `Q` instead.

## Files

| File | Purpose |
|------|---------|
| `tcpser-link.s` | 6502 source (ca65), ~1 900 lines, commented |
| `c64prg.cfg`    | ld65 config (emits a `$0801` .prg with a BASIC stub) |
| `Makefile`      | build / run / live-test / screenshot targets |
| `tcpser-link.prg` / `.d64` | built program (shippable) |
| `shot.png`, `shot-log.png` | VICE renders of the MONITOR and LOG pages |

## Roadmap

- Terminal mode: type to tcpser, see the answer (arbitrary AT commands, and a
  loopback test with a TX-RX jumper).
- Pattern test with separate overrun / framing / parity counters and bytes
  per second, for checking RTS/CTS under load.
- A stricter probe and a manual I/O base (`$DE00` / `$DF00` / `$D700`).
- Turbo232 enhanced-speed register (`base+7`) for 57600 / 115200 / 230400.
- User-port (software UART) adapters: no 6551 to read, so out of scope for
  the register view; a KERNAL RS-232 mode would be a separate tool.
