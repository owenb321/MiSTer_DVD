# Direct Video at 480p (`feature/dv-480p`)

**Status: ✅ HW-confirmed on a capture card (2026-12-30); ⏳ a RetroTINK-4K owner.** Not merged. Rebase onto `main` once `feature/fw-spike` lands.

## The report and what was measured (2026-12-29, v0.12.0)

RetroTINK-4K users report no picture from this core in Direct Video at 480p; 480i works.
A second sink, a USB HDMI capture card, behaves the same way:

| Output | Picture | Sound |
|---|---|---|
| Scaler, Interlaced / Progressive | yes | yes |
| Direct Video, 480i | yes | yes |
| Direct Video, 480p (two runs) | **no** | **no** |
| Direct Video, 480p, `dvi_mode=1` | no | no |
| C64 core, Direct Video, scandoubled (517 lines) | yes | not checked |

The disc kept playing in every row (telemetry). When repeating this, override
`vga_mode=rgb` and `composite_sync=0` under `[DVD]`: `subcarrier` and csync both change what
Direct Video sends.

## The suspect

The framework's Direct Video DE is low only for hsync plus 4 pixel enables. At 480p with a
27 MHz dot clock and CE = 1 that is **66 clocks**; 480i gets 134 and CTA-861 480p has 138.
**Not proven.** "The data islands do not fit" was the first theory, and `dvi_mode=1` (no data
islands) failing too means it is not the whole story.

## The change

- `sys_pll` outclk_2 (an unused 25.175 MHz) becomes 54 MHz, 2x `clk_sys`, same VCO.
- In Direct Video, `hdmi_tx_clk` is that clock, so only the last HDMI output registers run at
  54 MHz. `CLK_VIDEO`, the analog pins, the OSD and ascal stay on 27 MHz.
- `dvd/dv_clkfwd.sv` forwards 54 MHz on the progressive rasters (each pixel sent twice, so
  the gap is 132 clocks), and a 27 MHz clock on the 15 kHz ones, which are unchanged.
- `hps_io`'s `video_calc` doubles pixrep and de_h with it: the DV1 metadata counts HDMI clocks.

**Rejected:** switching `CLK_VIDEO` itself to 54 MHz. It needs a global clock mux in front of
every framework video path, and moves the analog and scaler outputs that already work. A third
input on the HDMI clock mux is not possible: two PLL inputs are all it takes, and both are used.

Gate: `bench/dvd/run_dv_clkfwd.sh --red`.

## Result (2026-12-30)

Same disc, settings and capture card; the control is `feature/fw-spike` unmodified.

| Build, Direct Video on | Picture | Sound | ADV7513 detected VIC | CTS |
|---|---|---|---|---|
| Control, 480p | **no** | **no** | 3 (720x480p) | 27000 |
| This branch, 480p | yes | yes | 15 (1440x480p) | 54000 |
| This branch, 480i | yes | yes | 7 (1440x480i) | 27000 |

Switching Video Output live between 480i and 480p, twice each way, came back with picture and
sound each time. Normal HDMI (scaler), Progressive, is unchanged. Zero lates in every run.
Fit: SEED 7, 34,260 ALMs, clock_check PASS.

**What this does and does not prove.** Sending the pixels twice fixes the sink we have. It
changes the gap (66 -> 132 clocks) and the pixel clock together, so it does not separate the
two; 480i working at 27 MHz points at the gap.

**Not tested:** a RetroTINK-4K; 576p, film 24p, HDMI passthrough and the DV1 metadata's effect
on a scaler that reads it (the capture card ignores it); analog output on this build.

**Next step (decided 2026-12-30):** ships in the next release, without waiting for an RT4K
report. After `feature/fw-spike` lands: rebase onto `main`, re-fit, repeat the 480p / 480i rows
plus 576p, film 24p and the analog output, then PR. The release notes should ask RT4K owners to
report back.
