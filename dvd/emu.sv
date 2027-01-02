module emu (
	input         CLK_50M,
	input         RESET,
	inout  [48:0] HPS_BUS,

	input  [11:0] HDMI_WIDTH,
	input  [11:0] HDMI_HEIGHT,
	output        HDMI_FREEZE,
	output        HDMI_BLACKOUT,
	output        HDMI_BOB_DEINT,
	output        VGA_DISABLE,
	output        CLK_VIDEO2X,    // DVD-FORK: 54 MHz, 2x CLK_VIDEO (sys/ dv_clkfwd)
	output        DV_2X,          // DVD-FORK: Direct Video sends each pixel twice
	output        VGA_DITHER,     // DVD-FORK: sys_top's dac_dither enable (OSD Analog Dither)

	output        CLK_SYS,
	output        CLK_MEM,

	output [12:0] VIDEO_ARX,
	output [12:0] VIDEO_ARY,

	output  [7:0] VGA_R,
	output  [7:0] VGA_G,
	output  [7:0] VGA_B,
	output        VGA_HS,
	output        VGA_VS,
	output        VGA_DE,
	output        VGA_F1,
	output  [1:0] VGA_SL,
	output        VGA_SCALER,

	// DVD-FORK (SMPTE 170M / BT.470 analog composite sync, 2026-09-05):
	// composite sync generated from the core's OWN raster by dvd/csync_smpte.sv,
	// carrying the equalizing pulses and 2H serrations the framework's `csync`
	// module structurally cannot produce (it derives sync post-hoc from a finished
	// hsync/vsync pair, so it has no lookahead). sys_top delays this by CS_PIPE to
	// match the framework's own hsync latency and uses it in place of the stock
	// composite sync whenever VGA_CS_EN is high. Non-standard emu ports, like
	// SPDIF_PASS/SPDIF_PASS_EN above. Emitted in the SAME clock as VGA_HS.
	output        VGA_CS,
	output        VGA_CS_EN,

	// DVD-FORK FIX: canonical MiSTer direction is OUTPUT (core -> HPS virtual
	// buttons; b[0] = OSD button). This fork inherited it as an input, leaving
	// sys_top's btn wire undriven -- which is why the core could never pop the
	// OSD open at load like console cores do. See the osd_btn block.
	output  [1:0]  BUTTONS,

	output        LED_USER,
	output  [1:0] LED_POWER,
	output  [1:0] LED_DISK,

	output [15:0] AUDIO_L,
	output [15:0] AUDIO_R,
	output        AUDIO_S,
	// DVD-FORK: 2 bits, matching sys_top's `wire [1:0] audio_mix`.  This was declared
	// 1-bit since the fork began, leaving audio_mix[1] undriven; Quartus tied it low,
	// which happened to be the wanted value (no crossfeed), so it never bit - but it
	// reads as x in simulation.
	output  [1:0] AUDIO_MIX,

	// DVD-FORK: the HDMI audio link runs at 96 kHz (MiSTer.ini hdmi_audio_96k=1: sys_top's
	// cfg[6], the bit audio_out clocks from). Read only by the LPCM path: a 96 kHz track
	// then plays at its own rate, else lpcm_unpack decimates it (docs/lpcm_full.md §6).
	// sys_top's clock domain, not ours: synchronised below (aud_link96).
	input         AUDIO_96K,

	// DVD-FORK: IEC 61937 S/PDIF bitstream passthrough (docs/audio.md Path B).
	// SPDIF_PASS is a biphase-encoded (IEC 60958, non-PCM) bitstream that
	// sys_top muxes onto the S/PDIF pin(s) in place of the framework's PCM
	// spdif whenever SPDIF_PASS_EN is high. These are non-standard emu ports;
	// see the matching mux in sys/sys_top.v.
	output        SPDIF_PASS,
	output        SPDIF_PASS_EN,

	// DVD-FORK: the same IEC 61937 bitstream over HDMI. These are IEC 60958
	// subframes in the ADV7513's "IEC958 direct" format, NOT PCM samples;
	// sys_top substitutes them for the framework's PCM I2S on HDMI_SCLK/LRCLK/
	// I2S while HDMI_BS_EN. Gated on the HPS ack, so a Main that has not put the
	// chip in non-PCM mode never sees them. See docs/hdmi_bitstream.md.
	output        HDMI_BS_SCK,
	output        HDMI_BS_WS,
	output        HDMI_BS_SD,
	output        HDMI_BS_EN,

	inout   [3:0] ADC_BUS,

	output        SD_SCK,
	output        SD_MOSI,
	input         SD_MISO,
	output        SD_CS,
	input         SD_CD,


	output        DDRAM_CLK,
	input         DDRAM_BUSY,
	output  [7:0] DDRAM_BURSTCNT,
	output [28:0] DDRAM_ADDR,
	input  [63:0] DDRAM_DOUT,
	input         DDRAM_DOUT_READY,
	output        DDRAM_RD,
	output [63:0] DDRAM_DIN,
	output  [7:0] DDRAM_BE,
	output        DDRAM_WE,

	// DVD-FORK: the second DDR3 master (sys_top's ram2, idle in this fork): the DTS
	// codebooks, copied there once and fetched by the audio engine (dvd/dts/dts_cb_mem.sv,
	// docs/dts_decoder.md D4). 64-bit words, on clk_sys.
	output        DDRAM2_CLK,
	input         DDRAM2_BUSY,
	output  [7:0] DDRAM2_BURSTCNT,
	output [28:0] DDRAM2_ADDR,
	input  [63:0] DDRAM2_DOUT,
	input         DDRAM2_DOUT_READY,
	output        DDRAM2_RD,
	output [63:0] DDRAM2_DIN,
	output  [7:0] DDRAM2_BE,
	output        DDRAM2_WE,

	input         UART_CTS,
	output        UART_RTS,
	input         UART_RXD,
	output        UART_TXD,
	output        UART_DTR,
	input         UART_DSR,

	output [6:0]  USER_OUT,
	input  [6:0]  USER_IN,

	input         OSD_STATUS,

	output        CLK_VIDEO,
	output        CE_PIXEL,

	input         CLK_AUDIO,
	output        LOCKED
);

// =========================================================================
// Default assignments for unused interfaces
// =========================================================================
// DVD-FORK FIX (aspect ratio): Auto/4:3/16:9 (O[20:19]). ar_wide_eff is a plain wire
// resolved near the decoder instance (Auto follows the stream's aspect_ratio_information,
// 4:3/16:9 force it) — declared early so these assigns can forward-reference it, mirroring
// pal_eff. Selects the MiSTer scaler output aspect; the raster resolution is unchanged.
wire ar_wide_eff;
wire        zoom_on, zoom_cut;             // Aspect Ratio = Zoom in force; this line is cut (dvd/zoom_ctl.sv)
wire [11:0] zoom_top, zoom_hpic, zoom_bot; // the rows it shows
// DVD-FORK (dual-raster analog output): while Analog Aspect Letterbox/Crop is
// active the RASTER ITSELF is made 4:3-true upstream (disp_vscale/disp_hstretch),
// and HDMI sees that one raster too — so force the scaler aspect to 4:3 or ascal
// would stretch the already-letterboxed image back to 16:9. On Progressive that only
// happens under an EXPLICIT Letterbox/Crop (aa_live): a user change there re-inits the
// scaler once, and nothing flips it unprompted (B15 does not cycle Analog Aspect on
// Progressive, and the menu permitted_df swap moves only between two 4:3 modes).
// DVD-FORK (idle screen, PR #9 follow-up): while NO media has been mounted the
// Auto aspect path has no stream DAR to follow and idled at 4:3 -- on a 16:9
// display ascal pillarboxed the raster, confining the bouncing logo to the
// centre 4:3 window (HW report, 2026-08-26). The scaler output mode is already
// an emu input (HDMI_WIDTH/HEIGHT, previously unused), so idle now presents
// 16:9 whenever the DISPLAY is widescreen (W/H >= 1.5, shift+add only:
// 1920x1080 wide, 640x480 / 1280x1024 not) and the raster fills the screen --
// the logo bounces edge-to-edge. Registered + gated on the quasi-static
// media_seen so VIDEO_ARX/ARY stays STABLE (the one flip at first mount
// coincides with the load's own scaler re-init). The mild anamorphic stretch
// of the logo (720x480 -> 16:9) is accepted -- same geometry as anamorphic
// DVD content. Independent of O[20:19]: that option describes CONTENT aspect;
// idle has none, so display-fit wins. HDMI_WIDTH==0 (no scaler) -> 4:3 path.
reg disp_wide_q = 1'b0;
always @(posedge clk_sys)
    disp_wide_q <= ({1'b0, HDMI_WIDTH, 1'b0} >=                       // 14-bit W*2
                    {1'b0, HDMI_HEIGHT, 1'b0} + {2'b00, HDMI_HEIGHT}) // 14-bit H*3
                   && (HDMI_WIDTH != 12'd0);       // W*2 >= H*3  <=>  W/H >= 1.5
wire idle_wide = ~media_seen & disp_wide_q;

assign VIDEO_ARX    = (analog_letterbox | analog_crop) ? 13'd4 : (ar_wide_eff | idle_wide) ? 13'd16 : 13'd4;
assign VIDEO_ARY    = (analog_letterbox | analog_crop) ? 13'd3 : (ar_wide_eff | idle_wide) ? 13'd9  : 13'd3;

// DVD-FORK FIX (interlaced cadence): interlaced field indicator. In interlaced
// mode the syncgen encodes the field in v_pos[0] (rtl/mpeg2/syncgen.v:
// v_pos = {v_cntr, ~odd_field}), so v_pos[0] == ~odd_field and is constant for a
// whole field: v_pos EVEN is the TOP field. core_v_pos is in the dot_clk(=clk_sys)
// domain, same as VGA_F1, so no CDC is needed. Progressive mode forces F1=0
// (v_pos[0] toggles every line there).
//
// ★ POLARITY (2026-09-03, HW round 1 of issue #41 — the comment here used to say
// "may need flipping on HW"; it did, and this is the flip). F1 = v_pos[0], i.e.
// 0 on the TOP field, because that is what ascal wants:
//   sys/ascal.vhd samples the flag into `i_flm` at every DE rising edge, and the
//   write-placement decision that uses it runs in the SAME clocked process on the
//   field's first active pixel — so it reads the value latched at the PREVIOUS DE
//   rise, which is the last active line of the PREVIOUS field. `i_flm='0'` then
//   offsets the CURRENT field's base address by one line. Net convention: the field
//   FOLLOWING an F1=0 field is written to rows 1,3,5..., so F1=1 marks the BOTTOM
//   field and F1=0 the TOP one - the standard "F1 = second field" reading.
// Emitting the inverse made ascal store the top field in the odd rows: a pairwise
// line swap, i.e. Weave combed on a STILL. It was invisible until the field-parity
// corrector was repaired, because until then the content<->raster phase was a coin
// flip and HDMI was right half the time. MEASURED on HW: with the corrector fixed
// the CRT is consistently right and HDMI Weave consistently combed - the two
// outputs disagreeing by exactly one field is what pins this to the flag, not to
// the corrector (the analog pins never look at VGA_F1; the raster half-line carries
// the CRT's interleave).
// pal_eff: resolved PAL/50Hz flag (Auto-detected or forced via O[17:16]); assigned
// near the decoder instance once core_vertical_size / pal_det_s2 exist.
wire pal_eff;
// DVD-FORK (native 240p, 2026-09-14): p240_eff = "the 15 kHz raster is the PROGRESSIVE
// 262/312-line one" — SIF-height content (<=288 lines) on a raster that would otherwise
// line-double it into 480i/576i. Assigned near the decoder instance beside pal_eff,
// because it comes from the same debounced dvd/pal_detect.sv verdict. See docs/mpeg1.md
// §B.3a for why this became buildable (PR #63 took the STC off the raster).
wire p240_eff;
// DVD-FORK (Video Output consolidation, 2026-09-02 — replaces the O[10:9]
// "Interlaced Out" + O[27:26] "Analog Out" pair):
// ONE output-mode choice, O[10:9] "Video Output" = Auto / Interlaced / Progressive.
//   Interlaced  = the old "Analog Out = Native Fields", renamed: the decoder runs in
//                 native-fields mode (il_eff — the MAIN raster is the pixrep 480i/576i
//                 fields raster WITH the N64-model half-line, i.e. a standard 15 kHz
//                 interlaced signal). SINGLE RASTER (2026-09-03): that one raster goes
//                 to ascal (HDMI 480i, OB Bob/Weave) AND straight to the analog pins
//                 through the stock chain, like every other 480i core — the second
//                 raster (dvd/re_interlace.sv / VGA2_*) is deleted, see
//                 docs/single_raster_analog.md. Structurally immune to the derive
//                 path's field-pairing defect (a governor late re-scans a field PAIR
//                 = even), and the field-parity corrector (docs/field_parity.md) keeps
//                 content-field <-> raster-field alignment through seeks/restarts.
//   Progressive = the progressive main raster: full HDMI quality, Film 24p available,
//                 and the analog pins carry the progressive raster through the stock
//                 path (480p/576p-capable analog displays).
//   Auto        = ini-driven, boot-static: an analog TV configured in MiSTer.ini
//                 (vga_scaler=0 plus composite_sync / ypbpr / vga_sog, or direct_video;
//                 forced_scandoubler vetoes = a 31 kHz VGA rig) resolves to Interlaced,
//                 else Progressive — the same ini workflow as every other core.
// The 2026-07 dual-raster DERIVE (weave) modes — CRT 480i built from the progressive
// raster, HDMI simultaneously progressive — are DELETED (field-reported "extremely
// wobbly": the pairing parity flips on every governor late, ~4/s; the simultaneity was
// deliberately traded away — pick-your-output). A mid-title change WORKS (HW-observed
// 2026-09-02): it toggles il_eff and fires the full seek-equivalent il_switch flush —
// a brief chapter-seek-style interruption — and the parity corrector lands the field
// phase clean (pre-corrector this restart was one of the coin-flip perturbations,
// which is where the old "set it before loading" advice came from). Setting the mode
// before loading merely avoids the interruption.
// See docs/analog_dual_raster.md (history + fieldpass design),
// docs/interlaced_auto.md (superseded), docs/field_parity.md.
wire direct_video;                        // hps_io cfg[10] (declared early for the gating here)
wire forced_scandoubler;                  // hps_io cfg[4]
wire ini_vga_scaler, ini_csync, ini_ypbpr, ini_sog;  // hps_io MiSTer.ini exports (DVD-FORK)
wire cfg_seen, cfg_wr;                               // hps_io cfg-word bookkeeping (DVD-FORK)
wire hdmi_bs_ack;                                    // cfg[14] HPS ack (DVD-FORK, HDMI bitstream)
wire hdmi_no_dts;                                    // cfg[15] HDMI sink lists AC-3, not DTS (issue #201)
wire bs_stb_w;                                       // 48 kHz pair strobe from iec61937_wrap
wire [1:0] video_out_mode = status[10:9]; // 0=Auto 1=Interlaced 2=Progressive (O[27:26] left dead — old Analog Out)
wire [1:0] deint_mode     = status[51:50]; // Deinterlace: 0=Weave 1=Bob 2=Blend (3 unused = Weave). OB/bit 11 + O[49] retired
// Debug "Title VTS" override (P1, two BCD digits -> VTS 1..99; 0 = Auto).
// See the CONF_STR note at the retired O[31:28] slot.
wire [3:0] dbg_tv_tens  = status[35:32];
wire [3:0] dbg_tv_units = status[39:36];
wire [6:0] dbg_title_vts = {3'd0, dbg_tv_tens} * 7'd10 + {3'd0, dbg_tv_units};
// Player Language (O[43:40]) -> ISO-639 2-char code. Drives the reader's
// menu-LU match AND dvd_vm's SPRM0/16/18 with the SAME value so the disc's
// nav commands and the LU pick can never disagree.
reg [15:0] player_lang;
always @(*) case (status[43:40])
    4'd1:  player_lang = "fr";
    4'd2:  player_lang = "de";
    4'd3:  player_lang = "es";
    4'd4:  player_lang = "it";
    4'd5:  player_lang = "ja";
    4'd6:  player_lang = "zh";
    4'd7:  player_lang = "ko";
    4'd8:  player_lang = "pt";
    4'd9:  player_lang = "ru";
    4'd10: player_lang = "nl";
    4'd11: player_lang = "sv";
    4'd12: player_lang = "da";
    4'd13: player_lang = "no";
    4'd14: player_lang = "fi";
    4'd15: player_lang = "pl";
    default: player_lang = "en";
endcase
wire       analog_want_raw = ((ini_csync | ini_ypbpr | ini_sog) & ~ini_vga_scaler & ~forced_scandoubler)
                           | direct_video;
// DVD-FORK FIX (single-raster analog, 2026-09-03): analog_want is LATCHED. The old
// wire was combinational off Main's live cfg word while the comment next to it
// claimed a boot-time latch that never existed: Main re-sends cfg on every
// video_mode_adjust (each resolution report), on leaving the OSD, and after an ini
// `[video=...]` section re-parse - and a changed analog bit mid-play was a full
// il_switch (flush trio + modeline walk) with nothing the user did. The latch
// (assigned after img_mounted exists, below the file loader) FOLLOWS cfg while no
// media is mounted (so a boot-time video-section re-parse is honoured) and FREEZES
// while a disc plays. Auto is now genuinely boot/idle-static; interlaced_eff changes
// only on an OSD edit (il_switch) or a change made with nothing mounted.
wire       analog_want;
// The ONE resolved output mode. Session flag: drives the decoder fields mode (il_eff)
// = the pixrep 480i/576i half-line MAIN raster that both ascal and the analog pins
// consume, and every analog-only nicety (SIF fill, line-21 CC, and Analog Aspect --
// which on Progressive also applies an EXPLICIT Letterbox/Crop: aa_live, below).
wire       interlaced_eff = (video_out_mode == 2'd1)
                          | ((video_out_mode == 2'd0) & analog_want);
// Analog Aspect resolves near the decoder (needs ar_wide_auto_eff); forward-declared
// like ar_wide_eff/pal_eff so VIDEO_ARX/ARY above can reference them.
wire analog_letterbox, analog_crop;
// DVD-FORK (Film 24p Out, issue #124): emit a PROGRESSIVE-FILM raster (one decoded
// film frame per refresh, NO in-core 3:2) so the framework scaler (ascal) does the
// pulldown to the 59.94/50 Hz HDMI output. This cuts the core's framebuffer re-reads
// (NTSC 60/s->24/s, PAL 50/s->25/s), handing motion-comp a big contiguous DDR3 window
// each vblank so it stops missing deadlines (the issue #124 cadence pulse) — a
// throughput win, NOT arbiter scheduling. NTSC => 23.976 Hz (2:5 to 59.94; ascal 3:2);
// PAL => 25.000 Hz (exact 1:2 to 50; ascal frame-doubles). Three-way P1O[25:24]:
//   Off (00) never; On (01) force (hard-telecine discs carry no rff so Auto can't see
//   them); Auto (10) the in-fabric cadence detector drives it. film_det_*_sync are the
//   governor's per-frame cadence verdicts 2-FF synced clk_dec->clk_sys (assigned by the
//   decoder instance); pick the verdict for the resolved standard (NTSC = 3:2 soft-
//   telecine, PAL = sustained progressive = native 25p). CRT can't do 24/25 Hz on the
//   analog pins, so forced off there. See docs/film_24p_plan.md §9.
wire        film_det_ntsc_sync, film_det_pal_sync;   // driven near the decoder instance
// Enum ORDER makes AUTO the power-on default: MiSTer status bits reset to 0, and
// index 0 = "Auto" in the CONF_STR below, so an unconfigured core film-detects.
wire [1:0]  film_mode  = status[25:24];              // 0=Auto 1=Off 2=On
wire        film_det   = pal_eff ? film_det_pal_sync : film_det_ntsc_sync;
wire        film_want  = (film_mode == 2'b10) | ((film_mode == 2'b00) & film_det);
// The 23.976/25 Hz film raster is a PROGRESSIVE-mode feature: it cannot carry fields
// (and cannot feed the analog re-timer — no frame store for the rate conversion), so
// Interlaced mode suppresses it. Film on the CRT then plays with its normal 3:2 field
// cadence — exactly what an NTSC set-top player output.
// DVD-FORK FIX (single-raster analog, 2026-09-03): on a rig whose ini asks for native
// analog (analog_want) but whose user picked Progressive, an AUTO film verdict is
// suppressed - the analog pins carry the main raster through the stock path there, and
// the 23.976/25 Hz film modeline (875x1287 @ 30.9 kHz) is a signal no analog display
// holds: HW report "Progressive is stable in the menus, loses signal when the feature
// starts". ⚠ Only the AUTO verdict: `Film 24p Out = On` is an explicit user choice and
// is honoured, which is how an analog-configured rig watches 24p on HDMI with the CRT
// switched off (HW round 6 - the blunt ~analog_want gate took that away, and Auto
// already resolves such a rig to Interlaced, where filmp_eff is 0 anyway, so the gate
// only ever bit the deliberate case). An HDMI-only rig (analog_want=0) is unaffected.
wire        film_forced = (film_mode == 2'b10);      // O[25:24] = On (not Auto)
// DVD-FORK (Standard Convert, docs/standard_convert.md): converting holds the film raster
// for the whole disc, whatever Film 24p Out says. Resolved beside pal_eff, near the decoder.
wire        std_conv_active;     // either flavour: the STC and NCO run at the converted rate
wire        std_conv_film;       // scaler path: film cross-mode raster, ascal scales (Phase 2)
wire        std_conv_an;         // analog path: plain NTSC raster, disp_vscale 5/6 or 5/8 (Phase 3)
wire        ov_pal;              // the RASTER's standard for overlays drawn after the scaler
wire  [1:0] disp_vscale_ratio;   // disp_vscale: 0 = 3/4, 1 = 5/6, 2 = 5/8; assigned beside disp_vscale_en
// Overscan (docs/overscan.md): dvd/ovs_geom.sv's committed outputs (instanced beside the
// Analog Aspect resolve), declared here because the decoder instance reads them first.
wire        ovs_gen, ovs_ok, ovs_ok_h, ovs_ok_v, ovs_bad;
wire        fw_io_err;        // the player firmware's sticky IO_ERR (fw_io_inst), word 26 [5]
wire        fw_fault;         // ... OR the XMEM image failed its sum OR ram2_arb overflowed (fw_xmem block)
                              // OR the reader saw a firmware job protocol violation (rd_fw_bad)
                              // OR nav_pci overwrote an HLI commit the firmware had not taken (hli_ovr)
// The reader window (docs/firmware_model.md 4d): fw_io_inst's 0x2000_0000 range, passed to
// dvd_iso_reader_inst's rw_* port, where the reader's parse jobs run.
wire        fw_rw_stb, fw_rw_we, fw_rw_ack;
wire [13:2] fw_rw_addr;
wire [31:0] fw_rw_wdata, fw_rw_rdata;
// The VM window (4m), 0x2000_4000: dvd_vm_inst's vw_* port, sharing we / addr / wdata
wire        fw_vw_stb, fw_vw_ack;
wire [31:0] fw_vw_rdata;
// The HLI window (4n), 0x2000_8000: nav_pci_inst's hw_* port, sharing the same three
wire        fw_hw_stb, fw_hw_ack;
wire        fw_ov_we;                 // the overlay window (dvd/ov_draw.sv): address and data shared
wire [31:0] fw_hw_rdata;
wire        hli_ovr;          // sticky: an HLI commit the firmware had not taken was overwritten
wire        rd_toc_w;         // a DVD-VR image's track table, one word a strobe (its data: fw_rw_wdata)
wire [2:0]  rd_toc_wk;        // which word (dvd/toc_store.sv; 4 = recordings left out, prot_n)
wire [1:0]  rd_lin_asp;       // its recording's aspect, in step with the stream (dvd/seq_aspect.sv)
wire        rd_fw_bad;        // the reader's sticky job protocol violation (word 26 [5])
wire        smap_ovr;         // seek_map: a program-map write lost (sticky), word 26 [6]
wire        toc_err;          // the track table (dvd/fw/toc.h): a skip dropped or a table
                              // refused (sticky, the firmware's), word 26 [7]
wire [11:0] ovs_hcon, ovs_hpad_tot, ovs_padl, ovs_top, ovs_hpic, ovs_dlines, ovs_voff, ovs_nlines;
wire signed [11:0] ovs_raw_dx;
wire [15:0] ovs_rcp_pic, ovs_rcp_con;
wire  [1:0] vs_flags_dec;        // disp_vscale's sticky {f_late, q_ovf} (clk_dec)
reg   [1:0] vs_flags_s1, vs_flags_sys;   // ... 2-FF into clk_sys for telemetry word 26
wire        filmp_eff  = (film_want & ~interlaced_eff & (film_forced | ~analog_want)) | std_conv_film;
wire        film24_eff = filmp_eff & ~pal_eff;       // NTSC 23.976 Hz path
wire        film25_eff = filmp_eff &  pal_eff;        // PAL  25.000 Hz path
// il_eff: the decoder/main-raster fields mode — now simply the resolved Video Output
// verdict (kept as its own name because ~15 consumers ride it: VGA_F1, HDMI_BOB_DEINT,
// the modeline walk, il_switch, the pixrep overlay inverses, the CC inserter). Interlaced
// mode owns the session outright: film_want does NOT override it (Film 24p is a
// Progressive-mode feature, see filmp_eff above). The old derivation
// (analog_fields | (il_want & ~filmp_eff & ~analog_eff)) died with the Interlaced Out
// option and the derive modes — Video Output consolidation, 2026-09-02.
wire il_eff = interlaced_eff;
// DVD-FORK (native 240p, 2026-09-14) — ★ il_eff CARRIES THREE MEANINGS AND ONLY ONE OF
// THEM CHANGES AT 240p. Read as "the 15 kHz analog raster is up" it stays true (240p is a
// sub-mode of it); read as "pixel repetition is on" it stays true (240p KEEPS pixrep — that
// is what holds the line at 1716 dots / 15.734 kHz, and dropping it would give 31 kHz,
// which is not 240p and no 15 kHz display will take); read as "the decoder emits interlaced
// FIELDS" it becomes false. So only that third reading moves, and it moves here:
//
//   fields_eff  -> VGA_F1, HDMI_BOB_DEINT, sif_v2x_eff, crt_ov_map/spu_decode .interlaced,
//                  and the modeline walk's interlaced/halfline/VERT_RES/deinterlace.
//   il_eff      -> CE_PIXEL, ov_h_gen, sp_qx (the pixrep inverses) and every analog-only
//                  nicety (SIF h-fill, Analog Aspect, csync_smpte.en) — all still correct.
//                  (Analog Aspect has since widened to aa_live: interlaced_eff, or an
//                  explicit Letterbox/Crop on Progressive -- docs/crt_anamorphic.md §13.)
//
// Splitting it this way is what keeps the change small: the two unchanged readings are the
// majority of the ~15 consumers, and re-pointing them would be churn with a regression risk.
wire fields_eff = interlaced_eff & ~p240_eff;
// DVD-FORK (native 240p): the raster's ACTIVE HEIGHT, for everything that bottom-anchors
// to it. transport_hud / seek_bar / idle_logo each used to derive `pal_mode ? 576 : 480`
// privately; on the 240p raster that is 2x too tall and puts the status line, the seek bar
// and the logo's bounce box off the bottom of the screen.
// ⚠ idle_logo is NOT an idle-only consumer any more: logo_base is
// `saver_on_w || stopped_w || (!media_seen && ...)`, so the SCREENSAVER and STOP both show
// the logo over a mounted, playing title -- i.e. over a SIF disc in 240p. Two ordinary,
// reachable states, not just the boot screen.
// ★★ AND THE SAME ASYMMETRY ON THE OTHER AXIS (2026-09-14): the DE window is not a
// property of the RASTER, it is min(decoded size, raster resolution) -- rtl/mpeg2/syncgen.v
// blanks on `h_cntr >= horizontal_resolution || h_cntr >= h_size`, and h_size/v_size are the
// SEQUENCE HEADER's sizes. The fills that widen a sub-720 picture back out (sif_hfill_eff,
// sif_v2x_eff, and this raster) are all gated on interlaced_eff, so on the PROGRESSIVE
// (HDMI) path a VCD really does present a 352x240 window and an SVCD a 480x480 one --
// ascal then scales that window full-screen. The overlays were authored against a fixed
// 720x480 frame, so the HUD fell off the bottom of a VCD entirely and off the right of an
// SVCD. Both values are therefore the WINDOW, not the raster; see the assigns beside the
// SIF detect below, where the terms they need are in scope.
wire [11:0] act_h_eff;
wire [11:0] act_w_eff;
assign VGA_F1       = fields_eff ? core_v_pos[0] : 1'b0;   // 0 = TOP field (see above); 240p has no field
assign VGA_SL       = 0;
// DVD-FORK (dual-raster analog output): VGA_SCALER is never forced any more —
// sys_top ORs this into the ini bit (vga_scaler = cfg[2] | vga_force_scaler), so
// driving it 1 made MiSTer.ini `vga_scaler=0` unobservable (the pre-rework state:
// analog CRT needed the O[14] OSD step). Standard MiSTer behavior: the core
// drives 0 and the ini alone decides scaler-vs-native on the analog pins.
assign VGA_SCALER   = 1'b0;
assign VGA_DISABLE  = 0;
// DVD-FORK (Analog Dither, 2026-10-06): the ordered dither ahead of the I/O board's
// 6-bit VGA DAC lives in sys_top (dvd/dac_dither.sv, docs/single_raster_analog.md §8);
// the core only hands it the OSD bit. status is on clk_sys, which IS CLK_VIDEO here.
assign VGA_DITHER   = status[8];
assign HDMI_FREEZE      = 0;
assign HDMI_BLACKOUT    = 0;
// DVD-FORK FIX (interlaced cadence): 480i deinterlace mode for the MiSTer scaler
// (ascal, sys/sys_top.v:1769 -> .bob_deint). Only meaningful when O9 (480i) is on.
//   OB=0 (Bob, default): line-double each field to full height -> smooth 60-phase
//        motion, but HALF vertical resolution and a 1px vertical shimmer on static
//        content (the TOP/BOTTOM field offset).
//   OB=1 (Weave): interleave the two fields -> FULL vertical resolution and no
//        shimmer on static/film content, but combing on fast inter-field motion.
//        Best for film (3:2-pulldown) DVDs; Bob is better for true-video DVDs.
// Progressive mode (O9 off) emits no field flag, so this is forced 0 (don't-care).
// DVD-FORK (deinterlace merge, docs/field_blend.md "One option"): the choice is now the
// shared O[51:50] Deinterlace (0 Weave, 1 Bob, 2 Blend). Only Bob asks ascal to bob;
// Blend (which the Interlaced row does not list, so the OSD shows it as index 0 =
// Weave) and the unused 3 weave, which is what the OSD then shows. The old OB bit 11
// is retired and read by nothing.
assign HDMI_BOB_DEINT   = fields_eff & (deint_mode == 2'd1);   // 240p is progressive: nothing to deinterlace

// DVD-FORK (interlaced overlay alignment, 2026-08-22): the interlaced raster uses
// PIXEL REPETITION (rtl/mpeg2/syncgen_intf.v doubles every horizontal timing value,
// mixer.v duplicates each pixel), so core_h_pos counts 0..1715 with ~1440 active —
// but every overlay layer (subpicture bitmap query, HLI button rects, transport HUD,
// seek bar, debug overlay) authors its geometry in 720-wide SOURCE space, so the
// whole overlay collapsed into the LEFT HALF of the picture. The repetition is a
// uniform x2, so one shift inverts it; no Bresenham inverse needed (contrast
// dvd/crt_ov_map.sv, which does need one for the anamorphic scalers). Progressive
// mode is bit-identical (il_eff low => pure pass-through).
// NOTE: the per-module lead compensations (HUD_QX_ADJ/BAR_QX_ADJ) are expressed in
// raster DOTS and stay uncorrected here, so they read ~2x large in source pixels —
// a <=3 px error on a 720-wide picture, invisible and confined to interlaced output.
// The subpicture path below does it exactly (subtract the lead in dot space, THEN
// halve) because that query drives the menu-highlight hit test.
wire [11:0] ov_h_gen = il_eff ? {1'b0, core_h_pos[11:1]} : core_h_pos;

// LED and status assignments consolidated at the end of module

// In-fabric decoded audio (AC-3 + LPCM) drives the framework audio out directly.
// AUDIO_S=1 -> samples are signed s16. See dvd/dvd_audio_decode.sv.
//
// O6 "Audio Out": 0 = Decode (HDMI PCM, default), 1 = Passthrough (IEC 61937
// bitstream on S/PDIF; the receiver decodes AC-3/DTS). In passthrough the HDMI
// PCM is muted (the receiver plays the S/PDIF stream). O7 flips the S/PDIF
// payload byte order live (the classic "passthrough plays static" gotcha).
wire signed [15:0] dec_raw_l, dec_raw_r;           // the decoder's two channels
// A VCD's Audio button also picks one channel for both sides (firmware: OUT_VCD, dvd/fw/pbc.h):
// a disc with a language a side, or karaoke. Everything downstream takes the PCM from here.
wire  [1:0] vcd_ch;                                // 0 both, 1 the left, 2 the right; 0 off a VCD
wire signed [15:0] dec_audio_l = vcd_ch[1] ? dec_raw_r : dec_raw_l;
wire signed [15:0] dec_audio_r = vcd_ch[0] ? dec_raw_l : dec_raw_r;
// CD-DA/WAV mode taps (dvd_iso_reader, feature/wav-audio). Declared up here
// because pass_mode just below is forced off for the whole session.
//
// ⚠ THIS IS NOT THE OLD "Passthru means bitstream only" RULE. Since PR #79 a
// PCM track in Passthru is DECODED and sent as PCM, and CD-DA/WAV is exactly
// that -- a PCM source -- so the user-visible outcome here is the same one that
// change delivers for an LPCM or MP2 track. Forcing the bit off is simply how a
// source that never enters audio_ring reaches it:
//
//   * aud_route decides PCM-vs-bitstream per RING FRAME, and this path bypasses
//     ps_demux and the ring entirely, so no frame ever arrives to classify.
//     rt_pcm_session would sit at its reset value 0 for the whole session, and
//     pcm_mute = (pass_mode & ~rt_pcm_session) would MUTE a .wav outright.
//   * af_passthru follows this wire, so Main is told PCM and puts the ADV7513
//     in PCM mode -- which is what the sink needs for CD audio.
//   * SPDIF_PASS_EN and HDMI_BS_EN fall out too, so the optical and HDMI legs
//     carry ordinary PCM instead of an IEC 61937 carrier with nothing in it.
wire        cdda_mode_w;
wire [1:0]  cdda_fs_w;
wire        wav_bad_w;
wire        cdda_afull_w;
// ~std_conv_active: compressed frames are locked to a real 48 kHz, so a speed change can only
// be decoded here. Clearing this takes the normal PCM teardown (docs/hdmi_bitstream.md §5a).
// ~std_conv_wait: conversion is selected but this file has no verdict yet. A mount drops the
// verdict, and without this term passthrough rises in that gap and is torn down just as audio
// starts: HW measured audio up to 210 ms late, intermittently (docs/standard_convert.md).
wire        std_conv_wait;
// O5 "Audio" On/Off (issue #197). Declared here because pass_mode needs it; the
// decoder's enable (aud_dec_en, further down) is this same wire.
wire        aud_on     = ~status[5];
// pass_sel: the user's Passthru selection as the session can honour it. ONLY
// player_regs reads it (SPRM15, the player's audio capability): turning Audio
// Off must not change which stream a disc program picks.
wire        pass_sel   = status[6] & ~cdda_mode_w & ~std_conv_active & ~std_conv_wait;   // O6: 1 = IEC 61937 passthrough
// pass_mode: a bitstream may actually go out. Audio Off folds in here (issue
// #197): before, Off only parked the decoder, and in Passthru the AC-3/DTS
// frames bypass it, so Off did nothing. With pass_mode low the session is
// exactly Decode with the decoder parked -- the path Off has always taken in
// Decode: both bitstream legs fall back to the framework's PCM encoder carrying
// zeros, the wrapper is idle, aud_route hands every frame to the parked decoder,
// and af_bs_session (below) tells Main to put the ADV7513 back in PCM mode.
// An Off/On edge mid-play is the same transition as switching Audio Out between
// Decode and Passthru mid-play. Gate: tools/check_audio_off_wiring.py.
wire        pass_mode  = pass_sel & aud_on;
wire        pass_bswap = status[7];   // O7: 1 = swap payload byte order
assign AUDIO_S      = 1;
assign AUDIO_MIX    = 2'd0;
// css_scrambled: CSS-encrypted source detected (dvd/css_detect.sv, fed by the demux
// instance below) — mute the PCM out (scrambled AC-3 decodes to loud static).
// probe taps (declared unconditionally — the instantiation below always
// connects them; the tone logic itself is behind the define)
wire [1:0] dbg_cur_codec_w;
wire       dbg_mp2_avalid_w;
wire       dbg_mp2_s_nz_w, dbg_mp2_pcm_nz_w;
`ifdef MP2_TONE_PROBE
// ============ TEMPORARY HW DIAGNOSTIC v2 (MP2 silent-audio bisect) ===========
// Round-1 result: dispatch + decode-FSM + FIFO pops all run (both v1 tones),
// so the decoder emits perfectly-timed ZERO samples. v2 probes DATA liveness:
//   LEFT  = 1 kHz tone if any NONZERO dequantized subband sample was written
//           in the last ~39 ms (parse + dequant produce real data)
//   RIGHT = 1 kHz tone if any NONZERO PCM pair was pushed in the last ~39 ms
//           (synthesis produces real data)
// Interpretation: both silent -> the parse yields empty allocations / zero
// samples (bit-reader/alloc path in silicon); LEFT only -> synthesis zeros
// the data (N/D ROM or V-ring/MAC path); both tones -> real PCM is pushed and
// the fault is in the FIFO-pop/output-latch path. Remove after the bisect.
reg [14:0] probe_div;  reg probe_sq;
always @(posedge clk_sys) begin
    probe_div <= (probe_div == 15'd13499) ? 15'd0 : probe_div + 15'd1;  // 1 kHz square
    if (probe_div == 15'd13499) probe_sq <= ~probe_sq;
end
reg [19:0] probe_act_s, probe_act_p;        // ~39 ms activity windows
always @(posedge clk_sys) begin
    if (dbg_mp2_s_nz_w)        probe_act_s <= 20'hFFFFF;
    else if (probe_act_s != 0) probe_act_s <= probe_act_s - 20'd1;
    if (dbg_mp2_pcm_nz_w)      probe_act_p <= 20'hFFFFF;
    else if (probe_act_p != 0) probe_act_p <= probe_act_p - 20'd1;
end
wire signed [15:0] probe_tone = probe_sq ? 16'sd8000 : -16'sd8000;
assign AUDIO_L = (probe_act_s != 0) ? probe_tone : (pcm_mute ? 16'sd0 : dec_audio_l);
assign AUDIO_R = (probe_act_p != 0) ? probe_tone : (pcm_mute ? 16'sd0 : dec_audio_r);
// =============================================================================
`else
assign AUDIO_L      = pcm_mute ? 16'sd0 : dec_audio_l;
assign AUDIO_R      = pcm_mute ? 16'sd0 : dec_audio_r;
`endif
// SPDIF_PASS_EN is assigned beside HDMI_BS_EN below: both legs share bs_hold.

// -----------------------------------------------------------------------------
// DVD-FORK: HDMI IEC 61937 bitstream (docs/hdmi_bitstream.md)
// -----------------------------------------------------------------------------
// hdmi_bs_ack is cfg[14] from MiSTer_DVDcss: "the ADV7513 is in IEC958-direct /
// non-PCM mode". Stock Main never sets it, so everything below stays inert and
// the core behaves exactly as it does today.
//
// ⚠ INVARIANT - the ACK owns the HDMI audio format, not pass_mode. While the ack
// is set the sink has been told to expect non-PCM, so the core must never put PCM
// on HDMI: a receiver would decode it as a data burst. Leaving Passthru is
// instant in fabric but the chip stays in non-PCM mode until Main's next poll, so
// that window has to be digital silence rather than decoded audio. Hence
// hdmi_bs_ack joins the mute term above instead of pass_mode alone.
// aud_route's grants + content class (driven by the instance further down; declared
// here because pcm_mute and HDMI_BS_EN both need the class).
wire rt_dec_owns, rt_wrap_owns, rt_pcm_session;
// rt_bs_session: "a bitstream is what is playing right now". This, NOT
// ~rt_pcm_session, is what Main engages the ADV7513's non-PCM mode on -- see the
// port comment in dvd/aud_route.sv and docs/hdmi_bitstream.md.
wire rt_bs_session;

// ⚠ pass_mode alone no longer mutes: in Passthru with LPCM/MP2 content the sink
// is in PCM mode and AUDIO_L/R is how HDMI carries it. hdmi_bs_ack stays in the
// term unconditionally, so the core still cannot present PCM while the ADV7513
// has been told to expect a bitstream -- the ack, not pass_mode, owns the format.
wire pcm_mute = (pass_mode & ~rt_pcm_session) | css_scrambled | hdmi_bs_ack;

// Post-reset hold-off. rst_audio_n pulses on every audio-track switch and
// aud_flush, and it re-phases the subframe pacing (MEASURED: the first interval
// after a reset is 509 clk_audio, not 512 - see bench/dvd/iec61937_wrap_tb.sv
// TEST 9). Mute BOTH bitstream legs for ~100 ms across that so a receiver sees
// clean silence and one switch, never a torn subframe.
//
// The optical S/PDIF leg shared the defect and not the fix until 2026-09-23: its
// enable was pass_mode alone, so a track switch put the cold-reset wrapper's
// re-phased bursts straight onto the fibre (docs/iec61937.md finding 3). With the
// enable low the pin falls back to the framework's PCM encoder (sys_top.v
// spdif_out), which carries AUDIO_L/R -- held at zero by pcm_mute, since
// aud_route's pcm_session resets on the same aud_rst_n. So optical sees PCM
// silence, then one PCM->bitstream switch: the fj#110 shape receivers lock to.
// ⛔ Do NOT add hdmi_bs_ack to the S/PDIF term. That ack reports the ADV7513's
// I2C-set non-PCM register, which optical has no equivalent of -- S/PDIF carries
// its non-PCM flag in-band, per block -- so coupling them would silence optical
// whenever HDMI has not acked (every stock-Main rig, every non-AC-3 sink).
// Gate: tools/check_spdif_bs_hold_wiring.py.
reg [12:0] bs_hold;
always @(posedge CLK_AUDIO or negedge rst_audio_n)
    if (!rst_audio_n)                 bs_hold <= 13'd4800;   // ~100 ms at 48 kHz
    else if (bs_stb_w && |bs_hold)    bs_hold <= bs_hold - 13'd1;

assign HDMI_BS_EN = pass_mode & hdmi_bs_ack & ~|bs_hold;
assign SPDIF_PASS_EN = pass_mode & ~|bs_hold;

assign SD_SCK       = 0;
assign SD_MOSI      = 0;
assign SD_CS        = 1;

// The SDRAM add-on board controller (dvd/sdram.sv) and its self-test were REMOVED:
// the core's memory runs entirely on the HPS f2sdram (DDRAM) burst bridge
// (dvd/mem_shim_burst.sv), which returns clean burst data at 90 MHz. The SDRAM_*
// pins are no longer driven by this core. See docs/history.md.

assign UART_RTS     = 1;
assign UART_DTR     = 1;
assign UART_TXD     = 1;   // UART debug removed; drive TX to idle (high)


// =========================================================================
// Clocks and Reset
// =========================================================================
wire clk_sys, clk_mem, clk_vid, clk_dec, locked;

sys_pll sys_pll (
    .refclk   (CLK_50M),
    .rst      (1'b0),
    .outclk_0 (clk_sys),  // 27 MHz
    .outclk_1 (clk_mem),  // 90 MHz (clk_mem — DDRAM burst bridge + decoder mem_clk)
    .outclk_2 (clk_vid),  // 54 MHz -> CLK_VIDEO2X (Direct Video 480p)
    .outclk_3 (clk_dec),  // 81 MHz (VCO 810/10) — decoder COMPUTE clock. The decode domain's
                          // raw Fmax is ~80 MHz, so 81 over-clocked it -> intermittent green
                          // chroma fringe. FIXED via Quartus physical synthesis (DVD.qsf),
                          // which lifts clk_dec Fmax to ~92 MHz => 81 is fringe-free at full
                          // compute. HW-CONFIRMED 2026-07-01. See dvd/sys_pll.sv + docs.
    .locked   (locked)
);

// HPS f2sdram (DDRAM) is the CORE'S MEMORY DATAPATH via the burst bridge
// dvd/mem_shim_burst.sv (instantiated below). f2sdram streams burst reads cleanly
// at clk_mem (90 MHz) — unlike single reads (which never returned) and unlike the
// SDRAM module's burst (which corrupted chroma). The burst bridge amortizes the HPS
// round-trip latency with burst line-fills to beat the SD scan-out shear. See
// docs/history.md.

// burst-bridge DDRAM outputs (driven by mem_shim_burst_inst, below) — these are
// the DECODER master into ddr_arb (not the DDRAM port directly anymore).
wire [28:0] burst_ddr_addr;
wire  [7:0] burst_ddr_burstcnt;
wire        burst_ddr_read, burst_ddr_write;
wire [63:0] burst_ddr_writedata;
wire  [7:0] burst_ddr_byteenable;

// ddr_arb slave-side outputs (the arbitrated stream that drives DDRAM) + the
// decoder read/waitrequest feedback.
wire [28:0] arb_ddr_addr;
wire  [7:0] arb_ddr_burstcnt;
wire        arb_ddr_read, arb_ddr_write;
wire [63:0] arb_ddr_writedata;
wire  [7:0] arb_ddr_byteenable;
wire        arb_dec_waitrequest;
wire [63:0] arb_dec_readdata;
wire        arb_dec_readdatavalid;

// mem_shim_burst (via ddr_arb) owns the HPS f2sdram DDRAM port directly.
assign DDRAM_CLK      = clk_mem;
assign DDRAM_ADDR     = arb_ddr_addr;
assign DDRAM_BURSTCNT = arb_ddr_burstcnt;
assign DDRAM_RD       = arb_ddr_read;
assign DDRAM_WE       = arb_ddr_write;
assign DDRAM_DIN      = arb_ddr_writedata;
assign DDRAM_BE       = arb_ddr_byteenable;

// Active-low reset for the mpeg2video core
// The core's internal reset module handles watchdog_rst independently,
// so we must NOT feed watchdog_rst back into rst to avoid a latch-up:
// watchdog fires -> reset_n LOW -> async_rst LOW -> hard_rst LOW -> watchdog stuck
wire watchdog_rst;
// DVD-FORK (launch feedback): the OSD "R0,Reset" row actually resets the
// core now. status[0] was previously consumed by NOTHING (most cores OR it
// into their reset; this fork never did, so the Reset row was a no-op). A
// full reset_n pulse gives exactly the wanted semantics for free: media_seen
// clears (playback stops; the bouncing logo + widescreen idle presentation
// return), the reader/demux/decoder pipelines and the DVD-VM (GPRMs
// included) restart -- while the two deliberately reset-less blocks survive:
// the user boot.rom logo (power-up-init-only regs) and the startup-OSD
// one-shot (Reset does NOT re-pop the file picker; R-type options close the
// OSD as they fire, dropping straight to the logo). user_rst_qn is declared
// here and driven next to the hps_io instance (status is declared later --
// the ar_wide_eff early-declare pattern); it is a registered copy because
// reset_n is consumed as an ASYNC clear all over the core.
wire user_rst_qn;
wire reset_n = locked & ~RESET & user_rst_qn;

// 108 MHz / 4 = 27 MHz pixel clock enable for internal modules
reg [1:0] ce_cnt;
always @(posedge clk_mem) ce_cnt <= ce_cnt + 1'b1;
wire ce_pixel = (ce_cnt == 2'b00);

// The MiSTer HDMI/VGA PHY natively clocks at CLK_VIDEO frequency.
// For NTSC 480i/p video, this must be exactly 27.0 MHz.
assign CLK_VIDEO = clk_sys;  // 27 MHz
// DVD-FORK (Direct Video 480p, docs/direct_video.md): on the 31 kHz rasters Direct Video sends
// each pixel twice at 54 MHz. hps_io doubles the DV1 metadata's clock-counted fields with it.
assign CLK_VIDEO2X = clk_vid;
wire   dv_2x       = direct_video & ~interlaced_eff;
assign DV_2X       = dv_2x;

// DVD-FORK (single-raster analog, 2026-09-03): the dot-clock pipeline always runs at
// the full 27 MHz (dot_ce=1; the pixel_queue CE-stretch shim stays in-tree, inert at
// CE==1). What the FRAMEWORK sees as the pixel enable is decided at the registered
// output stage near the end of this file (ce_pix_q): constant 1 on the progressive
// raster, and in Interlaced mode ONE clock of each pixel-repetition pair - so hps_io
// counts 720 active dots (Main reports 720x480i, not 1440x480i), ascal samples 720
// real pixels, and the analog chain (which never used the enable for data) is
// bit-identical. The old ce_13m5 that paced the second raster is gone with it.
assign CE_PIXEL = interlaced_eff ? ce_pix_q : 1'b1;

// =========================================================================
// HPS IO — OSD menu and file loading
// =========================================================================
// DVD-FORK (alpha release): the OSD version line. `build_id.v` is regenerated on
// every compile by sys/build_id.tcl (wired as PRE_FLOW_SCRIPT_FILE in DVD.qsf) and
// defines BUILD_DATE as "yymmdd" — the mechanism was already present but unused,
// with the version line hardcoded to a meaningless "v1.0". Showing the real build
// date matters for a public release: it is the only way a bug report can identify
// WHICH build the reporter is running.
`include "build_id.v"
// VERSIONING (revised 2026-09-04). THE INVARIANT:
//
//     A bare semver lives in EXACTLY ONE COMMIT per release - the release
//     commit. Any build whose OSD shows "v0.4.0" came from that commit and no
//     other.
//
//   feature branch       "dev-<slug>"   -> OSD "DVD dev-seekrealign 260903"
//   main between rels    "dev-main"     -> OSD "DVD dev-main 260903"
//   the release commit   "v0.4.0"       -> OSD "DVD v0.4.0 260903"
//
// This REPLACES the old rule ("bump to the speculated next semver at the start
// of a feature branch"). That rule made every pre-release test build advertise
// a version that did not exist yet: testers - and the sessions reading their
// reports - quoted a build as "0.4.0" when the real 0.4.0 would ship far ahead
// of it. Its stated payoff, that the release build then needs no CONF_STR
// change, was illusory: a release is cut from main after N branches merge, so
// the release build is a fresh netlist and a fresh seed decision regardless.
// build_release.sh gates the shape and refuses the wrong one for the build type.
//
// TWO HARD LIMITS on the string, both measured against stock Main:
//   * <= 18 chars. menu.cpp's About screen (MENU_ABOUT2) truncates the whole
//     "DVD <ver> <date>" line at 30, and "DVD " + " " + "260903" already eats 12.
//   * no ','  ';'  '"'. CONF_STR delimits entries on ';', and user_io.cpp's
//     p[0]=='V' arm calls substrcpy(...,1), which splits on commas - a comma
//     silently truncates the version rather than failing.
//
// ⚠ CORE_VERSION and BUILD_DATE are both inside CONF_STR = inside the netlist,
// so either one changing re-rolls DVD.qsf's pinned fitter SEED (measured:
// DVD.qsf's ledger records "0.1a"->"0.1b" alone dropping SEED 8 below the hot-
// corner gate). CORE_VERSION may therefore change ONCE PER BRANCH - free, since
// the branch changes the netlist anyway - and NEVER PER COMMIT. Do not derive
// either from a git SHA or a timestamp: every compile would become a new
// netlist. Same-day rebuilds on one branch append a digit ("dev-seekrealign2").
`define CORE_VERSION "dev-widezoom"

parameter CONF_STR = {
    "DVD;;",
    // MiSTer CONF_STR file extensions are a CONCATENATED list of 3-char exts
    // with NO separator (MPGM2VVOBISO... = MPG + M2V + VOB + ISO + ...). A
    // space-separated list is wrong: the OSD chunks every 3 chars, so
    // "MPG M2V VOB" -> MPG/_M2/... ISO selects a decrypted DVD-Video image;
    // dvd_iso_reader navigates VIDEO_TS in fabric (largest VTS = main feature).
    // BIN/IMG/DAT select a raw MODE2/2352 CD image (a VCD/SVCD data track
    // picked directly). WAV plays PCM audio files (16-bit stereo 44.1/48 kHz)
    // through the CD-DA path. CUE is a cue sheet: the MAIN parses it and
    // serves either an audio CD (as the same virtual WAV a physical CD is,
    // plus its track table) or a VCD's raw Mode 2 data span -- the fabric
    // never sees the text (main/support/dvd/dvd_cue.h). Detection is
    // content-based (sector-sync/RIFF probe at byte 0), the extension list is
    // only the OSD picker filter. Other files stream as before.
    // ⚠ Main's picker copies this list into a buffer that was 13 bytes in
    // stock Main; our Main widens it (integration step 50). A longer list is
    // fine with our Main, but keep that step in mind before adding more.
    "S0,MPGM2VVOBISOBINIMGDATWAVCUECHD,Load Video;",
    // Disc Menus: On (DEFAULT) = the disc boots its authored First Play PGC and
    // the full DVD virtual machine runs — menus, button highlights, and nav
    // commands all execute, like a set-top player. The Menu/Title gamepad keys
    // jump to the authored menus and resume the title at the saved cell.
    // Off = skip the disc's nav entirely and auto-play the main feature (the
    // largest-VTS heuristic); use it if a disc's menus misbehave.
    // ⚠ DEFAULT FLIPPED 2026-08-23 (end-user defaults pass): the value list was
    // REORDERED, so status[1]=0 now means On (it meant Off before) and menus_on
    // inverts the bit. MiSTer persists the whole status word per core, so a
    // stale /media/fat/config/DVD.cfg from an older build decodes the saved bit
    // with the OLD meaning and comes up Off — delete the .cfg after updating.
    // status[1]. See docs/dvd_nav.md, docs/dvd_vm.md.
    "O[1],Disc Menus,On,Off;",
    // Phase-10: audio- and subtitle-TRACK selection moved OFF the OSD onto the
    // gamepad Audio (B7) / Subtitle (B8) cycle buttons (see the J1 line below).
    // Rationale: MiSTer CONF_STR value labels are compile-time static, so a
    // per-disc track/language list can't be shown in the OSD. The track counts
    // are bounded by the title IFO; the on-screen indicator is Phase 11.
    // DVD Title override: MOVED to the Debug page (P7 "Title VTS" tens/units,
    // status[39:32]) and widened to VTS 1..99 -- user decision 2026-08-19: it is
    // a debug aid, not a user feature (Disc Menus is the real selector), and the
    // old 4-bit O[31:28] couldn't reach VTS_16+ on ~9% of the library (Atmosfear
    // has 75 VTS). Bits [31:28] are left DEAD one release so stale per-core
    // saved status can't re-arm a title override (the O[14] retirement pattern).
    // Subtitle: DVD subpicture overlay (dvd/spu_decode.sv + dvd/subpic_blend.sv),
    // authored IFO palette (dvd/fw/pal.h). Phase-10: on/off + track are now
    // the gamepad Subtitle (B8) cycle button (off -> track 0..N-1 -> off), bounded
    // by the IFO subpicture-stream count. Bits O[15] and O[26:24] are freed.
    // Player Language: one setting drives the DVD player's three language
    // registers, like a set-top player's setup menu - SPRM0 (menu language,
    // picks the PGCI_UT language unit: spec-hardening Phase 4) and SPRM16/18
    // (audio/subtitle preference, read by disc nav commands to auto-select
    // streams). Takes effect at the next menu jump / disc mount. status[43:40].
    "O[43:40],Player Language,English,French,German,Spanish,Italian,Japanese,Chinese,Korean,Portuguese,Russian,Dutch,Swedish,Danish,Norwegian,Finnish,Polish;",

    // ======== OSD PAGES (2026-10-30, by topic; maintainer's choice) ==============
    // Rows grouped into pages by topic. A row keeps its O[] bits wherever it sits, so
    // moving one between pages changes nobody's saved settings (no "v,N" bump). Page
    // numbers are one digit (menu.cpp); a mask prefix goes BEFORE the P (H0P1O...).
    // tools/docs_check.py requires each row documented under its page's heading in
    // site/content/playback/settings.md.

    // ---- Video (page 1) ----
    "P1,Video;",
    // Aspect Ratio: Auto (default) reads the display AR from the MPEG-2 sequence header
    // (aspect_ratio_information, par. 6.3.3: 2=4:3, 3=16:9); 4:3/16:9 force it. Drives the
    // MiSTer scaler output aspect (VIDEO_ARX/ARY) — the 720x480/576 raster is unchanged,
    // ascal letterboxes/pillarboxes it. status[20:19]: 0=Auto, 1=4:3, 2=16:9, 3=Zoom (a 4:3
    // picture's middle three quarters, as 16:9: dvd/zoom_ctl.sv; Auto on anything else).
    "P1O[20:19],Aspect Ratio,Auto,4:3,16:9,Zoom;",
    // Video Output (DVD-FORK consolidation 2026-09-02, replaces "Interlaced Out"
    // O[10:9] + "Analog Out" O[27:26] — bits [27:26] are left DEAD/reserved one
    // release so stale saved status can't re-arm the old enum; that relayout is what
    // took the config version below to "v,2" -- it has since moved on to "v,3").
    // ONE output-mode choice:
    //   Auto (default) = ini-driven: an analog TV configured in MiSTer.ini
    //                    (vga_scaler=0 AND composite_sync/ypbpr/vga_sog, or
    //                    direct_video=1) => Interlaced, else Progressive — the same
    //                    ini workflow as every other core, nothing to set here.
    //   Interlaced     = the disc's AUTHORED fields (decoder in native-fields mode;
    //                    the main raster IS the 15 kHz half-line 480i/576i signal,
    //                    fed to the analog pins directly; HDMI shows 480i via ascal, OB
    //                    Bob/Weave below). Switchable mid-title — fires the
    //                    seek-equivalent il_switch flush (brief chapter-seek-style
    //                    cut), field phase lands clean via the parity corrector.
    //   Progressive    = the progressive raster: full HDMI quality, Film 24p
    //                    available, analog pins carry 480p/576p through the stock
    //                    path (component/VGA displays; also the dev A/B switch).
    // status[10:9]. See docs/analog_dual_raster.md, docs/field_parity.md.
    "P1O[10:9],Video Output,Auto,Interlaced,Progressive;",
    // Deinterlace (DVD-FORK deinterlace merge, 2026-09-25, docs/field_blend.md "One
    // option"): ONE choice for both rasters, O[51:50] = 0 Weave (default), 1 Bob,
    // 2 Blend. Replaces "480i Deint" (OB, bit 11) and "Progressive Deint" (O[49]);
    // both bits are left DEAD/reserved so a stale saved value can't re-arm them, and
    // [51:50] were never allocated, so no "v,N" bump (their old choices reset).
    //   Weave  = the two fields interleaved: full vertical resolution, combs on motion.
    //   Bob    = one field at a time, the other's lines rebuilt: smooth motion, half
    //            the vertical resolution. Progressive: dvd/field_blend.sv's bob kernel,
    //            true-interlaced pictures only (film is untouched), not on the Film 24p
    //            raster. Interlaced: ascal's bob, HDMI only (the CRT gets real fields).
    //   Blend  = PROGRESSIVE ONLY: every line (a + 2b + d) / 4, see below.
    // ★ TWO ROWS, ONE BIT FIELD, chosen by the menu mask (status_menumask bit 0 =
    // interlaced_eff): H0 hides a row while the Interlaced raster is up, h0 while it is
    // not. The Interlaced row lists no Blend: a saved 2 shows there as index 0 (Main's
    // menu.cpp renders an out-of-range value as index 0) and weaves, matching the label.
    // ⚠ Weave is index 0 BY DESIGN (user decision): the Progressive default stays the
    // measured one (Blend over-selects, see below), at the cost of HDMI-on-Interlaced
    // moving from Bob to Weave by default.
    "H0P1O[51:50],Deinterlace,Weave,Bob,Blend;",
    "h0P1O[51:50],Deinterlace,Weave,Bob;",
    // (Line-21 CC is on the Subtitles & CC page, P4O[14] below; on the Debug page until
    // 2026-10-30. The data is invisible in the VBI and correct behavior is On.)
    // Video Standard: NTSC (720x480p @ 59.94 Hz, 27 MHz dot clock) or PAL (720x576p
    // @ 50 Hz, same 27 MHz clock — 864x625 total = 50.0 Hz). Switches the runtime
    // modeline-write walk AND av_sync's STC tick rate. Auto (default) picks from the
    // stream's vertical_size (480=NTSC, 576=PAL); NTSC/PAL force it (handy for HW
    // bring-up without a matching disc). status[17:16]: 0=Auto, 1=NTSC, 2=PAL. PAL
    // supports native 576i fields (Video Output = Interlaced) for true-interlaced
    // video; PAL film stays 25p. PAL 576i on the analog pins rides the fieldpass
    // re-timer (docs/analog_dual_raster.md).
    // The governor's SHOW_N=2 gives 25 fps from a 50 Hz display. See
    // docs/frame_rate_governor.md / docs/av_sync.md / docs/interlaced_auto.md.
    "P1O[17:16],Video Standard,Auto,NTSC,PAL;",
    "P1O[53],Standard Convert,Off,To NTSC;",
    // Flap probe: release a passthrough frame up to N ms EARLY so a marginally
    // not-yet-due frame doesn't cost a whole silence burst on the wire (the STC
    // advances in ~16.7 ms refresh quanta, so an on-the-margin equilibrium
    // chatters hold/release at burst granularity). Bounded (the hold engages
    // past the bias) and below lip-sync perception. status[52:51].
    // Film 24p/25p Out: emit a progressive-film raster (one film frame per refresh, no
    // in-core 3:2) and let the framework scaler (ascal) do the pulldown to the HDMI
    // output — NTSC 23.976 Hz (2:5 -> 59.94) / PAL 25.000 Hz (1:2 -> 50). Fixes the
    // issue #124 progressive-film cadence pulse (and eases the PAL high-motion stutter)
    // by cutting the core's framebuffer re-reads, so motion-comp stops missing
    // deadlines. Off/On/Auto: On forces it (hard-telecine discs); Auto engages only on
    // a confident sustained film cadence (an in-fabric detector). HDMI-only (forced off
    // under Video Output = Interlaced — fields and a 23.976 Hz raster are mutually
    // exclusive). status[25:24]. See docs/film_24p_plan.md.
    // Auto is FIRST so it's the power-on default (status bits reset to 0).
    "P1O[25:24],Film 24p Out,Auto,Off,On;",

    // ---- Analog / CRT (page 2) ----
    "P2,Analog / CRT;",
    // (retired) "OB,480i Deint,Bob,Weave;" -- bit 11 reserved.
    // (retired, now Deinterlace = Blend above; bit 49 reserved)
    // Progressive Deint (docs/field_blend.md): on the PROGRESSIVE raster a
    // true-interlaced picture (progressive_frame = 0: video-sourced 29.97i/25i,
    // field-coded laserdisc FMV) is woven, and combs on motion. Blend =
    // dvd/field_blend.sv filters EVERY line of such a picture (a + 2b + d) / 4 --
    // no detector and no alternating anchor, so it cannot shimmer (the shelved Stage A
    // deinterlacer's failure); the cost is vertical softness, and motion shows a soft
    // ghost instead of comb. Inert on film/progressive pictures, on Video Output =
    // Interlaced (real fields, ascal deinterlaces), 240p and SIF. Under an explicit
    // Letterbox on Progressive (feature/progressive-aspect) it runs AHEAD of
    // disp_vscale: the filtered frame is then letterboxed (field_blend_chain_tb
    // +vscale). It used to say "and Letterbox" only because the two gates excluded each
    // other (Letterbox needed interlaced_eff, Blend/Bob need ~interlaced_eff). Only the
    // decoded picture is filtered -- subpictures, highlights, the HUD are composited
    // downstream.
    //   ⚠ Index 0 = the default = OFF (user decision 2026-09-24): progressive_frame = 0
    // also selects progressive content carrying interlaced flags (measured: 3 of 5 PAL
    // pf=0 discs and ~half a sample of NTSC ones never comb), which a blend only
    // softens. (That is also why Deinterlace defaults to Weave.)
    // (retired) "O[49],Progressive Deint,Off,Blend;" -- bit 49 reserved.
    // Analog Aspect: how anamorphic content is fitted to a 4:3 TV. On the interlaced
    // raster every value applies; on Progressive only an EXPLICIT Letterbox/Crop does
    // (Auto/Fit leave it to the scaler) -- aa_live, docs/crt_anamorphic.md §13.
    // Auto = Fit for 4:3 streams,
    // Letterbox for 16:9 (from the sequence header aspect code). Fit = raster
    // passthrough (16:9 shows squished/tall — also the correct 4:3 no-op).
    // Letterbox = vertical downscale 3/4 + black bars (correct 16:9 geometry),
    // vertically anti-aliased (2-tap blend). Crop = horizontal pan-scan: full
    // vertical resolution, sides cropped to fill 4:3 (no bars). NOTE (one raster):
    // the rescale happens upstream in the shared raster, so HDMI shows it too —
    // VIDEO_ARX/ARY switch to 4:3 while active so HDMI geometry stays correct.
    // status[4:3]: 0=Auto, 1=Fit, 2=Letterbox, 3=Crop. See docs/crt_anamorphic.md.
    "P2O[4:3],Analog Aspect,Auto,Fit,Letterbox,Crop;",
    // Analog Dither (2026-10-06): the DE10-Nano's classic analog I/O board drives its
    // VGA DAC from the top 6 bits of each channel, so dark film gradients band in 64
    // steps on a CRT. On = a 4x4 ordered dither, inverted every field, ahead of that
    // truncation (sys_top's dac_dither): the DAC's output averages back to the 8-bit
    // value. Analog pins only — HDMI is bit-exact either way. Off by default because a
    // 24-bit analog DAC (e.g. a SuperStation) has nothing to fix. status[8]: never
    // allocated before, so every saved config reads Off and no "v,N" bump is needed.
    // See docs/single_raster_analog.md §8.
    "P2O[8],Analog Dither,Off,On;",
    // DVD-FORK (SMPTE 170M / BT.470 analog composite sync, 2026-09-05).
    // The framework `csync` module emits NO equalizing pulses and serrates the
    // vertical sync at LINE rate, so the two fields of the 2:1 raster present first
    // broad pulses of ~50 us and ~18 us — their vsyncs start half a line apart while
    // the serration grid does not move with them (MEASURED, bench/dvd/csync_field_tb.sv).
    // 18 us is at or below a width-based sync separator's trigger threshold, so a
    // television can read the two fields differently and pair or swap them:
    // line-pairing jitter, "sawtooth" edges, half the vertical resolution.
    // dvd/csync_smpte.sv builds the standards-specified block instead.
    //   SMPTE (index 0, the default) — 6/6/6 half-lines NTSC, 5/5/5 PAL.
    //   2H                           — serrations only, no equalizing pulses. This is
    //                                  the shape built as a2b72fb and reverted in
    //                                  48c00cb; that verdict was taken while the
    //                                  field-parity corrector was defective and
    //                                  repeating fields several times a second, so it
    //                                  was never a controlled A/B. It is here to be
    //                                  re-measured, not because it is expected to win.
    // ⛔ A third arm, `Stock` (the framework module unchanged), was carried through
    // bring-up and REMOVED before release: it leaves the two fields 0.857 line apart
    // instead of 0.500 and makes a television mis-identify which field is first, so it
    // is a measurably broken signal rather than a fallback. It was only ever usable as a
    // comparison point, and it kept its value for that ONLY while the field order was
    // also wrong — the two errors cancelled (docs/single_raster_analog.md §3.12).
    // Interlaced + analog only. A PROGRESSIVE raster still takes the framework module,
    // gated by cs_en in RTL rather than by user discipline: a nine-line vertical block
    // is meaningless there, and that is also the path csync_field_tb's stock arm now
    // exercises.
    // ⚠ A rig running vga_scaler=1 or a framebuffer takes sync from hdmi_cs_osd and
    // never sees this at all — expect "the setting does nothing" reports from those.
    // status[46]. See docs/single_raster_analog.md §3.10.
    "P2O[46],Analog CSync,SMPTE,2H;",
    // Overscan (2026-11-28, docs/overscan.md): shrink the picture uniformly inside a black
    // border so a CRT's overscan stops hiding its edges; the positions move the shrunk picture
    // INSIDE its border in fixed steps (4 px; one field line), stopping at the raster edge (no
    // sync change). Analog rigs only (analog_want): an HDMI-only rig is bit-identical; on an
    // analog rig the HDMI mirror shows the border too, as it shows Letterbox. Off + 1..15 % in 1 %
    // steps (user decision 2026-11-28, after 7.5 % proved too little on the maintainer's set;
    // 15 % is inside every mode's 2:1 scaler limit, Standard Convert + Letterbox included).
    // ★ The first status bits >= 64 this core uses: never allocated (the 2-bit layout before
    // this never shipped), so every saved config reads Off / Center and no "v,N" bump. H3 hides
    // the positions at Off (menumask bit 3). Position code 15 is unlisted and decodes as Center.
    // H/V separately (user decision 2026-11-28: a set whose height is set in its service menu
    // but whose width is not needs only the width shrunk). Equal values keep the aspect exactly.
    "P2O[67:64],H Overscan,Off,1%,2%,3%,4%,5%,6%,7%,8%,9%,10%,11%,12%,13%,14%,15%;",
    "P2O[79:76],V Overscan,Off,1%,2%,3%,4%,5%,6%,7%,8%,9%,10%,11%,12%,13%,14%,15%;",
    // ⛔ H Position (O[71:68], in-border, 4 px steps) was RETIRED 2026-12-22 by user decision
    // (2026-11-30): H Offset below does the same centring job on a CRT, works at Overscan Off,
    // and loses nothing. O[71:68] stay unused (a stale saved value is ignored; ovs_geom's
    // hpos_c is tied to 0). No "v,N" bump: removing a row leaves every other bit in place.
    "H3P2O[75:72],V Position,Center,Down 1,Down 2,Down 3,Down 4,Down 5,Down 6,Down 7,Up 7,Up 6,Up 5,Up 4,Up 3,Up 2,Up 1;",
    // Analog H Offset (2026-12-22, docs/overscan.md §16): moves HSYNC against the active window,
    // 2 source px (~148 ns) per step, so a CRT shows the whole picture shifted, with no crop and
    // no resampling. Works with Overscan Off, so NOT H3-hidden. Analog rigs only (analog_want):
    // HDMI never reads hsync (ascal frames on DE/VS), and an HDMI-only rig is bit-identical.
    // Fresh bits O[83:80] (never allocated: saved configs read Center). Code 15 decodes as Center.
    "P2O[83:80],H Offset,Center,Right 1,Right 2,Right 3,Right 4,Right 5,Right 6,Right 7,Left 7,Left 6,Left 5,Left 4,Left 3,Left 2,Left 1;",

    // ---- Audio (page 3) ----
    "P3,Audio;",
    "P3O5,Audio,On,Off;",
    // Audio Out: Decode = AC-3/DTS/LPCM/MP2 decoded in fabric to HDMI PCM (default;
    // DTS core decode since PRs #148/#149). Passthru = the UNDECODED AC-3/DTS frames
    // are wrapped in IEC 61937 and sent as a bitstream for an AV receiver to decode
    // (Path B; full multichannel DTS). Always out optical S/PDIF, and ALSO over
    // HDMI when MiSTer_DVDcss has put the ADV7513 in IEC958-direct mode and the
    // sink advertises AC-3/DTS; otherwise HDMI stays muted as before.
    // status[6]. See docs/iec61937.md and docs/hdmi_bitstream.md.
    //
    // ★ OX (not O) marks it "also handled by the HPS": the bit still reaches the
    // core exactly as before, but Main sees the declaration in parse_config and
    // learns this build HAS the HDMI bitstream path. A core without it never
    // declares OX6, so Main never reconfigures the chip for a core that cannot
    // drive it. Bit layout is unchanged, so no CONF_STR "v,N" bump is needed.
    "P3OX6,Audio Out,Decode PCM,Passthru (SPDIF+HDMI);",
    // Dynamic Range (issue #189): the AC-3 decode's DRC gain, i.e. how much of each
    // block's dynrng word is applied. Normal = the authored gain at full strength (the
    // behaviour before this row, so index 0 and bit-identical); Full = no compression
    // (unity gain); Night = the gain squared (twice the dB, as ffmpeg's drc_scale 2),
    // capped at the format's own maximum boost. AC-3 in Decode PCM only: DTS, LPCM and
    // MP2 carry no dynrng, and Passthru leaves DRC to the receiver. status[62:61],
    // never allocated before, so no "v,N" bump. docs/status_log.md "Dynamic Range".
    "P3O[62:61],Dynamic Range,Normal,Full,Night;",
    // SPDIF Byte Order: flips the 61937 payload byte packing. If the receiver
    // recognises the format (e.g. "Dolby D"/"DTS") but plays static, toggle
    // this. status[7]. Only meaningful in Passthru.
    "P3O7,SPDIF Byte Order,Normal,Swap;",
    // A/V Offset: signed playback-start trim for the PTS-scheduled audio drain
    // (dvd_audio_decode): audio sample with PTS X leaves the speaker when
    // STC = X + offset. 0 = nominal lip-sync (STC is display-referenced);
    // positive = audio LATER, negative = audio EARLIER. Dial on HW: audio heard
    // EARLY -> go positive; heard LATE -> negative. APPLIES AT THE NEXT (RE)START
    // (clip load / underrun re-entry) — mid-play phase is locked by sample
    // continuity, and a mid-play re-arm deadlocks on full FIFOs (v5.2 reverted).
    // ★ DEFAULT 0 ms (index 0) as of 2026-09-07 — CHANGED, and the reason the old
    // default existed is gone. +100 ms was the null of the PARSE-FRONT residual:
    // the STC used to be anchored on the demux front and advanced by counting
    // refreshes, so audio sat ~100 ms early and +100 cancelled it. THE STC IS A
    // CLOCK (docs/stc_freerun.md) removes that residual at its source -- the clock
    // is anchored on the DISPLAYED picture's own PTS -- so the correction now
    // over-corrects by exactly the amount it used to fix.
    // MEASURED on APOLLO_13, 2026-09-07: play_err (clock minus audio playback
    // position, i.e. the lip-sync error itself) reads -0.0 ms at 0 ms and +99.9 ms
    // at +100 ms. HW-confirmed by ear the same day.
    // The old deep-negative entries (-300/-400/-500) chased the stale-flag RAMP
    // fixed in PR #62; the range stays balanced at +/-200 ms.
    // ⚠ Re-ordering an option's value list REMAPS every saved setting, so the
    // "v,N" config version below is bumped with it. See docs/av_sync.md.
    "P3O[23:21],A/V Offset,0ms,-200ms,-100ms,-50ms,+50ms,+100ms,+150ms,+200ms;",

    // ---- Subtitles & CC (page 4) ----
    "P4,Subtitles & CC;",
    // DVD-FORK (line-21 CC diagnostic): paint the caption waveform on a VISIBLE
    // line instead of line 21. The bits are otherwise invisible — they live in the
    // blanking interval — so without this there is no way to tell "the TV is not
    // decoding" from "no captions are reaching the output". See docs/closed_captions.md §6.
    // DVD-FORK (line-21 closed captions): re-inject the disc's EIA-608 caption
    // bytes onto line 21 of the analog raster so the TELEVISION's own decoder
    // renders them, like a real player (dvd/cc_line21.sv, docs/closed_captions.md;
    // ✅ HW-CONFIRMED 2026-08-26). NTSC + analog only; lives in the VBI so it is
    // invisible to anything not looking for it — hence default On, and buried
    // here (user decision, post-HW-confirm): the Off exists only as an escape
    // hatch for capture devices / upscalers that display VBI lines or the rare
    // TV whose caption decoder misbehaves on caption data — the same "CC output
    // on/off" setting real DVD players kept in their setup menus. Reuses bit 14,
    // freed when O[14] "CRT 480i Out" was retired.
    "P4O[14],Line-21 CC,On,Off;",
    // Force 4:3 Subpics: present as a 4:3/LETTERBOX display so a disc that authors
    // mode-specific subpicture streams serves its 4:3-mode art instead of the 16:9
    // stream. Motivating case: the MiB "visual commentary" - subpicture logical
    // stream 3 maps 16:9-wide -> physical 0x23 (a persistent "set your DVD player to
    // 4x3 display mode" warning) but LETTERBOX -> 0x24 (the actual commentator
    // silhouettes + annotations). On = force the letterbox mapping (selects 0x24) AND
    // apply the pgc->subp_control mapping to the gamepad-selected subtitle stream.
    // Default Off (subpicture path byte-identical when off). Combine with a letterbox
    // OUTPUT mode (CRT O[4:3]=Letterbox) for correct silhouette geometry. status[15].
    // See memory mib-visual-commentary-letterbox-substream / docs/dvd_nav.md.
    "P4O[15],Force 4:3 Subpics,Off,On;",

    // ---- Playback (page 5) ----
    "P5,Playback;",
    // D-Pad Seek: OFF by default. On = the D-pad does VLC-style FIXED-TIME
    // seeking while a title plays -- Left/Right jump -/+10 s, Down/Up -/+60 s --
    // with targets read from the disc's OWN authored DSI seek tables
    // (dvd/dpad_seek.sv). Presses inside ~0.4 s add up into ONE jump.
    // ⚠ Default Off ON PURPOSE: the hold-to-seek scrub was deliberately moved
    // OFF the D-pad in 2026-07-28 because interactive/game DVDs have seekable
    // title video yet expect directional input, and the in_title_menu heuristic
    // cannot always tell the two apart. Off keeps the D-pad pure navigation for
    // everyone who does not ask for this. When On it is still suppressed
    // wherever the nav layer claims the D-pad (menus, in-title game menus).
    // See docs/dvd_nav.md 2b.
    "P5O[45],D-Pad Seek,Off,On;",
    // Trick Play: ON by default (index 0, so status[30] = 0 = On; bit 30 was never
    // allocated in either CONF_STR syntax, so no saved config can carry a stale 1 and
    // no "v,N" bump is needed). Off = a held Fast Fwd / Rewind in a DVD film scrubs
    // as before (seek bar, one seek on release) instead of playing at speed: a
    // physical drive then seeks once, not four times a second (maintainer,
    // 2026-11-24). Gates trick_allowed below; docs/trick_play.md.
    "P5O[30],Trick Play,On,Off;",
    // Screensaver: after this long PAUSED or STOPPED, the bouncing idle logo
    // takes over and any button/key dismisses it (burn-in protection -- this
    // core drives real CRTs). dvd/stop_ctl.sv owns the timer; the verdict is a
    // DISPLAY-layer override only (it never touches media_seen, which would
    // flip VIDEO_ARX/ARY and re-init the scaler mid-film).
    // ⚠ VALUE ORDER IS LOAD-BEARING: status[] powers up at zero, so index 0 is
    // the DEFAULT. "5min" sits first deliberately -- a natural-reading
    // Off,2min,5min,10min list would ship the feature disabled and protect
    // nobody. Re-ordering these later REMAPS saved values and forces a "v,N"
    // bump (that is exactly why v3 exists -- see the A/V Offset note below).
    // Bits 47/48 were never allocated, so adding this row needs no bump.
    "P5O[48:47],Screensaver,5min,Off,2min,10min;",
    // CD Lookup: the Main's alone (main/support/dvd/dvd_cdinfo.cpp reads it; nothing in the
    // core does). Off by default, and it must stay so: On sends an unnamed audio CD's table of
    // contents to musicbrainz.org. Bit 86 was never allocated, so no saved config carries it.
    "P5O[86],CD Lookup,Off,On;",


    // ---- Save State (page 6; save states step 4, docs/nav_engine.md §11) ----------
    // Eight slots per DISC (four until 2026-10-30). A save state is the VM's whole
    // navigation state plus the displayed picture's time (dvd/vm_snap.sv); the custom
    // Main writes it to savestates/DVD/ and pushes it back on a load. With stock Main nothing answers
    // and the rows do nothing (no core can write a file).
    // ★ `R` is the framework's momentary row (Main's menu.cpp: "'R' covers every
    // momentary option ... the PSX core also uses it for Save state, Restore state"),
    // and it closes the OSD after the press. vm_snap counts the presses and latches
    // the Slot row AT each one, so moving the row afterwards cannot redirect it.
    // ⚠ Bits 53-56 were never allocated: no "v,N" bump, nobody's settings reset. It
    // IS a CONF_STR edit, so it re-rolls the pinned fitter SEED.
    // Autosave (2026-10-31): the Slot row's ninth value, 8 in O[60:57] = bit 60 set over a
    // zero slot. Bit 60 was never allocated, so a saved config reads slots 1-8 as before
    // and no "v,N" bump is needed. "Load Slot" with it loads the file the Main wrote at
    // the last disc change or core exit (docs/nav_engine.md §11i).
    // 8 slots (2026-10-30): the Slot row moved to fresh bits 57-59 rather than
    // widening onto bit 52, so an older saved config reads slot 1, not a shifted
    // number; 53-54 are retired (still never released, still no "v,N" bump).
    // H1: hidden while no DVD-Video disc is mounted (status_menumask bit 1 =
    // ~dvd_video: nothing to save on a VCD, a .mpg, a WAV or an empty drive).
    // D2: greyed with Disc Menus off (bit 2 = ~menus_on: the VM a save state is
    // made of is not running). check_vm_snap_wiring.py pins both. Page 6.
    "H1D2P6,Save State;",
    "P6O[60:57],Slot,1,2,3,4,5,6,7,8,Autosave;",
    "P6R[55],Save to Slot;",
    "P6R[56],Load Slot;",
    // (DVD-FORK dual raster: the bogus "O[10],Direct Video,Off,On;" entry that used
    // to sit here is DELETED — it collided with the O[10:9] enum (setting it
    // silently forced native fields), and the real direct_video signal comes from
    // the HPS cfg word, not status.)
    // -------------------------------------------------------------------------
    // Debug submenu (P7; P1 until 2026-10-30): diagnostics + tuning levers.
    // NOTE: O[14] Critical-Word Serve, O[15] Dual Outstanding, and O[18] Ref Prefetch
    // were BAKED IN to their HW-confirmed winners (all On) and removed from this menu to
    // free routing (the enables are now 1'b1 constants so Quartus prunes the loser
    // datapaths). See docs/roadmap.md "FPGA congestion / resource cleanup".
    // -------------------------------------------------------------------------
    "P7,Debug;",
    "P7O2,Debug Overlay,Off,On;",
    // DVD-FORK (frame-drop governor O[12]): when the decoder falls behind the display
    // cadence on compute-bound (high-motion / PAL) content, drop the next B-frame in the
    // VLD to catch up instead of the governor irregularly repeating late frames. B is
    // never a reference so this cannot corrupt the picture; worst case is a rare dropped
    // frame for a steadier cadence. Default On. The drop request is also how the PTS
    // scheduler asks the display to catch up (mpeg2video ORs sched_catchup_late into
    // frame_late), so Frame Drop Off leaves a behind-schedule timeline to recover by
    // repeating late frames alone. O[12] (freed when the AC-3 File Test was removed);
    // O[19] is now Aspect Ratio. See docs/motcomp_throughput.md.
    // ⚠ The pre-2026-09-07 note here credited "the PR #158 film cadence-slip corrector"
    // to this path; PR #63 deleted that corrector (cad_acc) along with the refresh-counted
    // STC — see resample_addrgen.v's removal note.
    "P7O[12],Frame Drop,On,Off;",
    // A/V Sync: On (default) = everything that presents to the viewer is scheduled
    // against the free-running 90 kHz STC at its PTS (docs/stc_freerun.md). Off is a
    // DIAGNOSTIC that disables that scheduling wholesale, in three places at once:
    //   * disp_sched.sched_en  — every picture is due immediately, so the display
    //     free-runs at raster rate with no PTS pacing (VIDEO, not just audio);
    //   * dvd_audio_decode.sched_en — bypasses the PTS-scheduled drain start, plus
    //     the stale-skip / mid-play catch-up / pre-anchor hold;
    //   * iec61937_wrap.sync_armed — passthrough free-runs, no A/V hold.
    // It is the only on-hardware way to take the whole scheduler out of the picture,
    // which is what makes it worth a menu row: "set A/V Sync Off and tell me if it
    // plays" separates a scheduler fault from a source/decode one in one message.
    // Off is strictly worse for playback (no lip sync at all) — it is not a fallback.
    // ⚠ RENAMED from "Audio Genlock" 2026-09-07 (PR #66). The original meaning — slew the
    // 48 kHz NCO via av_sync's nco_trim — has been dead since the 2026-07-02 trim
    // retirement (dec_nco_trim is hardwired 0 below, independent of this bit), and the
    // old name hid the fact that Off also stops pacing the VIDEO. Bit span unchanged.
    // See docs/stc_freerun.md, docs/av_sync.md, docs/fabric_audio.md.
    "P7O[13],A/V Sync,On,Off;",
    // Debug title-VTS override (moved off the main page + widened, see the
    // O[31:28] retirement note above). Two BCD digits compose VTS 1..99
    // (CONF_STR value lists are compile-time static, so a single 99-entry list
    // is unusable); 0/0 = Auto (largest VTS). Match tools/iso_nav_check.py's
    // "VTS_0N". status[35:32] = tens, status[39:36] = units.
    "P7O[35:32],Title VTS Tens,0,1,2,3,4,5,6,7,8,9;",
    "P7O[39:36],Title VTS Units,Auto/0,1,2,3,4,5,6,7,8,9;",
    "P7O[44],CC Test Line,Off,On;",
    "R0,Reset;",
    // Saved-settings version (lowercase v = user_io.cpp config_ver, DISTINCT
    // from the display-only uppercase V line below): the framework persists
    // the raw 128-bit status word to config/DVD_v<N>.CFG, so any INCOMPATIBLE
    // O[..] relayout must bump N (1..99) or every existing user's file gets
    // silently reinterpreted with mismatched bit meanings (the O[1] Disc
    // Menus polarity flip did exactly that pre-versioning). Bumping orphans
    // the old file and falls everyone back to defaults -- there is no per-bit
    // migration, so audit the index-0 label of every option when bumping.
    "v,3;",   // v3: 2026-09-07 A/V Offset value list re-ordered so 0 ms is index 0 (the
              //     parse-front residual it used to null is gone). A re-order REMAPS every
              //     saved value, so the version bumps and all settings reset once.
              // v2: 2026-09-02 Video Output consolidation relayout (O[10:9] re-enumerated, O[27:26] retired)
    // Gamepad transport (dvd/dvd_iso_reader seek + presentation-clock pause) +
    // disc-menu nav (Phase 2). The J1 list names buttons B1..B21 for the MiSTer
    // "Define buttons" menu (bits 4..24 of joystick_0; D-pad = bits 3:0). The
    // HOLD-to-seek time scrub (accelerating 10->30->60->120 s via
    // dvd/scrub_ctrl.sv) rides its OWN buttons B10 "Fast Fwd" / B11 "Rewind"
    // while a TITLE plays, so the D-pad is ALWAYS free for directional
    // navigation (menu/game button walk) and never conflicts with a game that
    // wants left/right input over seekable video. See docs/dvd_nav.md.
    // ⚠ These names are ALSO the "Define buttons" prompt list (Main walks this
    // string, capped at 28 names), so the order is user-visible -- and MiSTer
    // will NOT bind Enter or Esc to any of them (issue #35). dvd/kbd_map.sv
    // gives every one of them a built-in key that bypasses that mapper.
    "J1,Pause,Prev Chapter,Next Chapter,Select,Menu,Angle,Audio,Subtitle,Display,Fast Fwd,Rewind,Title,Return,Stop,Aspect,Chapter Menu,A-B Repeat,Frame Step,Eject,Vol Up,Vol Down;",
    "V,",`CORE_VERSION," ",`BUILD_DATE,";"
};

wire [26:0] ioctl_addr;
wire  [7:0] ioctl_dout;
wire        ioctl_wr;
wire        ioctl_download;
wire [15:0] ioctl_index;
wire        ioctl_wait = 1'b0;
// (direct_video / forced_scandoubler / ini_* are declared early, next to the
// dual-raster analog gating logic that consumes them.)

wire  [1:0] buttons;
// 128-bit to match hps_io's status port (was [31:0], which truncated it and
// hid bits 32+ — needed since the Debug "Title VTS" picker at status[39:32]).
wire [127:0] status;
wire         rdr_dvd_video_w;     // dvd_iso_reader: this mount is DVD-Video (OSD menu mask bit 1)

// OSD R0 Reset -> core reset (see the reset_n comment near the top)
// ... and so does the player CPU's watchdog (dvd/fw_guard.sv, instance by fw_cpu_inst), which
// then mounts the image again: fwg_remount is one more start_streaming.
wire       fwg_rst, fwg_remount, fwg_bitten;
reg user_rst_q = 1'b0;
always @(posedge clk_sys) user_rst_q <= status[0] | fwg_rst;
assign user_rst_qn = ~user_rst_q;
wire [31:0] joystick_0;
wire [10:0] ps2_key;    // {toggle, pressed, extended, scancode[7:0]} (numpad menu input)

// SD sector interface signals
wire [31:0] sd_lba;
wire        sd_rd;
wire        sd_ack;
wire [13:0] sd_buff_addr;
wire  [7:0] sd_buff_dout;
wire        sd_buff_wr;
wire  [0:0] img_mounted;
wire        img_readonly;
wire [63:0] img_size;

// Telemetry word 5 (was vid_err, retired by PR #63): the audio decoder's
// DISCARD counters, {skip[7:0], catch-up[3:0], underrun re-arms[3:0]}, all
// reset with the audio chain (every seek/jump). skip counts every discarded
// frame; catch-up is the subset the MID-PLAY catch-up decided, so
// skip - catch-up = the load-window stale-skip. Added 2026-09-18 to measure
// the Scooby-Doo 2 "good job" -> "job" clip-head loss (docs/dvd_nav.md).
// Declared here, ahead of the telem instance: the source wires are declared
// ~3000 lines down and emu.sv has no `default_nettype none`.
wire [15:0] telem_aud_disc;
// Field blend instrument (clk_dec level from mpeg2video, word 7 flags[5]) --
// declared ahead of the telem instance for the same reason.
wire        core_blend_act;
wire        core_bob_act;        // progressive bob instrument (clk_dec level, word 14 [8])

// BLKSZ=4: 2048-byte sd blocks (= one DVD/ISO sector per request). One HPS
// round-trip per sector instead of four 512-byte ones — the per-request
// latency was the delivery ceiling that starved audio on discs muxed near
// the 10.08 Mbps DVD maximum (Thayer's Quest). sd_lba is in 2048-byte units.
hps_io #(.CONF_STR(CONF_STR), .BLKSZ(4)) hps_io_inst (
    .clk_sys        (clk_sys),
    // DVD-FORK (deinterlace merge): menu-mask bit 0 = the Interlaced raster is up;
    // the two Deinterlace rows (H0/h0) swap on it. Main reads it per menu draw.
    // bit 1 = no DVD-Video mounted (Save State page hidden: H1), bit 2 = Disc Menus off
    // (Save State page greyed: D2); check_vm_snap_wiring.py pins both
    .status_menumask({12'd0, (status[67:64] == 4'd0) & (status[79:76] == 4'd0), status[1], ~rdr_dvd_video_w, interlaced_eff}),   // status[1] = Disc Menus Off
    .HPS_BUS        (HPS_BUS),
    .dv_2x          (dv_2x),        // DVD-FORK: docs/direct_video.md
    .EXT_BUS        (ext_bus),      // DVD-FORK (telemetry bridge): see dvd_telem below

    .ioctl_download (ioctl_download),
    .ioctl_wr       (ioctl_wr),
    .ioctl_addr     (ioctl_addr),
    .ioctl_dout     (ioctl_dout),
    .ioctl_index    (ioctl_index),
    .ioctl_wait     (ioctl_wait),

    .buttons        (buttons),
    .status         (status),
    .joystick_0     (joystick_0),
    .ps2_key        (ps2_key),

    .forced_scandoubler(forced_scandoubler),
    .gamma_bus(),
    .direct_video   (direct_video),
    // DVD-FORK (dual-raster analog output): MiSTer.ini video bits
    .ini_vga_scaler (ini_vga_scaler),
    .ini_csync      (ini_csync),
    .ini_ypbpr      (ini_ypbpr),
    .ini_sog        (ini_sog),
    .ini_hdmi_bs_ok (hdmi_bs_ack),
    .ini_hdmi_no_dts(hdmi_no_dts),
    .cfg_seen       (cfg_seen),
    .cfg_wr         (cfg_wr),

    // SD sector-level access (virtual disk for MPG streaming)
    .sd_lba         ('{sd_lba}),
    .sd_blk_cnt     ('{6'd0}),
    .sd_rd          (sd_rd),
    .sd_wr          (1'b0),
    .sd_ack         (sd_ack),
    .sd_buff_addr   (sd_buff_addr),
    .sd_buff_dout   (sd_buff_dout),
    .sd_buff_din    ('{8'd0}),
    .sd_buff_wr     (sd_buff_wr),

    // Image mount detection
    .img_mounted    (img_mounted),
    .img_readonly   (img_readonly),
    .img_size       (img_size),

    // Wall clock (seconds since the epoch), sent by Main once at core load.
    // The DVD-game entropy seed - see the entropy source below.
    .TIMESTAMP      (hps_timestamp)
);

// THE 10 ms TICK. Everything in this file that waits a tenth of a second or more counts this,
// not clk_sys: a dozen 24..30-bit counters did (docs/firmware_model.md 7d "The slow timers").
// A wait of N ticks lasts N-1..N of them; a shift of the phase between two timers means nothing
// at these lengths. Free-running, power-up init only.
reg [18:0] tick_div = 19'd0;
reg        tick10   = 1'b0;
always @(posedge clk_sys) begin
    tick10   <= (tick_div == 19'd269_999);
    tick_div <= (tick_div == 19'd269_999) ? 19'd0 : tick_div + 19'd1;
end

// =========================================================================
// TELEMETRY BRIDGE (core -> HPS, dvd/dvd_telem.sv)
// -------------------------------------------------------------------------
// Exposes the decoder's pacing counters to the host over the hps_io EXT_BUS
// extension, so tools/mister.py can read them directly instead of decoding a
// photographed debug overlay. Answers, in particular, whether the governor
// really shows each content frame for exactly show_next refreshes: the
// refreshes/pickups ratio must be 2.000 for 29.97 content on a 59.94 raster,
// and a measured ~450 ppm video-fast A/V drift says it may not be.
//
// This is NOT behind `ifdef DEBUG_OVERLAY on purpose: gating it would mean a
// rebuild and a fitter-seed re-roll every time telemetry is wanted, which is
// the cost the bridge exists to remove.
//
// hps_io drives EXT_BUS[35:33] (fp_enable, io_enable, io_strobe) and
// EXT_BUS[31:16] (io_din); the core drives EXT_BUS[32] to take the reply bus
// and EXT_BUS[15:0] with the data (sys/hps_io.sv:203-220).
// =========================================================================
wire [35:0] ext_bus;
wire        telem_drive;
wire [15:0] telem_dout;
// The nav event FIFO (dvd/nav_trace.sv, command 0x7C) and the VM state snapshot
// (dvd/vm_snap.sv, command 0x7D) answer on the same bus. No two ever drive at once:
// dvd_telem takes the bus only for 0x7A/0x7B, nav_trace only for 0x7C and vm_snap
// only for 0x7D, each decided on the transaction's first strobe.
wire        trc_drive;
wire [15:0] trc_dout;
wire        snap_drive;
wire [15:0] snap_dout;
assign ext_bus[32]   = telem_drive | trc_drive | snap_drive;
assign ext_bus[15:0] = trc_drive ? trc_dout : snap_drive ? snap_dout : telem_dout;

// State the custom Main pushes IN (dvd/host_flags.sv, command 0x7E; it never takes the
// reply bus). drive_busy: the optical drive holds a disc but is too busy to answer --
// on a CD-i disc put in while the core runs, udev's blkid fails reads on it for
// ~60-90 s (docs/vcd_svcd.md §3b). It shows "DRIVE BUSY" (transport_hud) and pauses
// the UNSUPPORTED IMAGE watchdog below. Decays to 0 ~12 s after the Main's last
// refresh, and stock Main never sends it.
wire drive_busy_w;
host_flags host_flags_inst (
    .clk        (clk_sys),
    .tick       (tick10),
    .rst_n      (reset_n),
    .io_enable  (ext_bus[34]),
    .io_strobe  (ext_bus[33]),
    .io_din     (ext_bus[31:16]),
    .drive_busy (drive_busy_w)
);

// the audio engine's words (25..30): declared here, above their users below
// (Verilog declaration order). cb_* is the DTS codebook copy (dts_cb_mem, further down).
wire        cb_busy, cb_tables_ok;
wire [31:0] cb_sum_seen;
wire [15:0] eng_frames_w, eng_refused_w;
wire  [4:0] eng_last_err_w;
wire        dts_active_w;
wire        dts_dynf_w, drc_capped_w;       // sticky (issue #189): dts_flags [3], [4]
// telemetry word 31 (docs/field_parity.md "Strict first field"): the field-parity
// corrector's feedback heals (clk_dec) and the mixer's strict first-field waits (dot clk),
// both hard-reset-only wrapping counts out of mpeg2video. Declared ahead of the telem.
wire  [7:0] core_fb_heals, core_strict_waits;

// player_regs' "the disc prohibits EVERY region" flag (SPRM20 then falls back to region
// 1): telemetry word 14 bit 9, so the fallback is never silent. Declared ahead of the
// telem instance; driven by player_regs_inst beside dvd_vm.
wire        pr_rmask_allp;
// Overscan: disp_vscale's sticky flags into clk_sys (quasi-static, telemetry only).
always @(posedge clk_sys) begin vs_flags_s1 <= vs_flags_dec; vs_flags_sys <= vs_flags_s1; end

dvd_telem dvd_telem_inst (
    .clk        (clk_sys),
    .io_enable  (ext_bus[34]),
    .io_strobe  (ext_bus[33]),
    .io_din     (ext_bus[31:16]),
    .drive      (telem_drive),
    .dout       (telem_dout),
    .refreshes  (core_frame_cnt),        // clk_mem: raster vsyncs
    .pickups    (core_pickups),          // clk_dec: content frames displayed
    .lates      (core_frames_late),      // clk_dec
    .drops      (core_frames_dropped),   // clk_dec
    .vid_err    (telem_aud_disc),        // word 5: audio discard counters (was vid_err, retired)
    .drop_costs (core_drop_costs),       // clk_dec: {debt, drop_req, probe}
    .vbuf_fill  (core_vbuf_fill),
    .aud_frames (aud_frames_avail),
    // [7] the last TIME seek fell back to its sector estimate, [6] it landed through
    // the disc's time map (issue #127), [5] field blend active (clk_dec level)
    .flags      ({tmap_fell_w, tmap_used_w, core_blend_act, menu_active, still_active, video_live_s2, pause_q, media_seen}),
    .aud_play   (aud_play_cnt),          // clk_sys: play ticks/16 reaching the DAC
    .aud_gate   (aud_gate_cnt),          // clk_sys: drain-gate closures
    .disp_lag   (av_disp_lag[19:4]),     // clk_sys: displayed PTS - STC (word 11)
    .play_err   (dbg_aud_play_err),      // clk_sys: audio position vs anchor (word 12)
    .av_drift   (av_drift[19:4]),        // clk_sys: dispatched audio PTS - STC (word 13)
    .sched_flags({fwg_bitten, vmgm_title_ok_w, vmgm_probed_w, ifo_nogood_w, ifo_bup_vts_w, ifo_bup_vmg_w, pr_rmask_allp, core_bob_act, core_sched_flags}),   // [15] = the player CPU's watchdog has reset the core (sticky until the next configuration), [14] = the VMGM has a Title menu / [13] = the mount's Title-entry probe ran (audit 10b, sticky per mount), [12] = an IFO header was bad with no good .BUP, [11] = a VTSI / [10] = the VMGI is read from its .BUP (audit 8, sticky per mount), [9] = disc prohibits every region (SPRM20 fell back), [8] = progressive bob active   // clk_dec: what the scheduler saw (word 14)
    .sched_dur  (core_sched_dur),             // clk_dec: the duration it applied (word 15)
    // words 16..19, clk_dec: dec_duty's cycle counts /4096 (docs/decode_pacing.md)
    .dec_disp   (core_duty_disp),
    .dec_starve (core_duty_starve),
    .dec_back   (core_duty_back),
    .dec_ref    (core_duty_ref),
    // words 21..24, clk_dec: dec_duty per picture (docs/decode_pacing.md §7 "Instrument")
    .dec_pic_max  (core_pic_max),
    .dec_pic_n    (core_pic_n),
    .dec_pic_over (core_pic_over),
    // words 25..30: the audio engine (docs/dts_decoder.md): the codebook copy's verdict
    // and checksum (D4 rule 2: never silent), the engine's frames and refusals
    // [15:13] overscan (docs/overscan.md): ovs_geom refused the geometry, disp_vscale's
    // sticky f_late (a line start found its weight divider busy) and q_ovf (a third scan
    // pair pending). All three "cannot happen"; visible rather than silent.
    .dts_flags    ({ovs_bad, vs_flags_sys, eng_last_err_w, toc_err, smap_ovr, fw_fault, drc_capped_w, dts_dynf_w, dts_active_w,
                    cb_tables_ok, ~cb_busy}),
    .cb_sum       (cb_sum_seen),
    .eng_frames   (eng_frames_w),
    .eng_refused  (eng_refused_w),
    // word 31: bit 15 is a FORMAT bit (a core without the word answers 0), then the two
    // counts. fb_heals keeps its low 7 bits: a delta is all the host takes.
    .field_par    ({1'b1, core_fb_heals[6:0], core_strict_waits}),
    // CMD_AF: what the audio wire is really carrying, so Main can put the ADV7513
    // into PCM mode for an LPCM/MP2 track in Passthru.
    .af_passthru    (pass_mode),
    .af_pcm_session (rt_pcm_session),
    // "A bitstream is on the wire right now", which Main engages the ADV7513 on.
    // rt_bs_session is aud_route's last verdict and is only updated under
    // split_en, so it goes stale when pass_mode falls (Audio Off, issue #197;
    // Standard Convert engaging mid-play). Ungated, Main would keep the chip in
    // non-PCM mode and raise "Sink does not list AC-3/DTS" with nothing playing.
    .af_bs_session  (rt_bs_session & pass_mode),
    // Issue #201: this core honours cfg[15] (word bit 13), and whether it is set.
    .af_no_dts      (hdmi_no_dts),
    .rq_eject_tgl   (rq_eject_tgl),
    .rq_volup_seq   (rq_volup_seq),
    .rq_voldn_seq   (rq_voldn_seq)
);


// =========================================================================
// MPG Sector Streamer: sd_* interface -> stream_data for mpeg2video
// =========================================================================
wire [7:0] stream_data;    // mpg_streamer -> ps_stream_fifo
wire       stream_valid;
wire       core_busy;      // mpeg2video almost-full backpressure

// ps_demux pipeline nets
wire       fifo_almost_full;  // ps_stream_fifo -> mpg_streamer.busy
wire [7:0] demux_in_byte;     // ps_stream_fifo -> ps_demux
wire       demux_in_valid;
wire       demux_in_ready;
wire [7:0] ps_vid_byte;       // ps_demux -> mpeg2video
wire       ps_vid_mark;       // DVD-FORK (PTS association): first payload byte of a PTS-bearing video PES
wire       ps_vid_valid;
wire       ps_vid_ready;      // <- es_stuff (the demux is held while a zero run is emitted)
wire [8:0] vidfeed_wr_data;   // es_stuff -> vidfeed_cdc: {PTS mark, byte}
wire       vidfeed_wr_valid;
wire       es_stuffing;       // level: a junction zero run is on the wire (docs/quant_matrix.md 13q)

wire       ps_demux_in_ready;   // ps_demux's own ready (input handshake)

// O[13] A/V Sync (named "Audio Genlock" before 2026-09-07): index 1 = "Off" = free-run
// EVERYTHING that the STC schedules — disp_sched (video pictures become due on arrival),
// dvd_audio_decode's drain gate, and iec61937_wrap's passthrough hold. See the CONF_STR
// entry above for why the row survives and what it is for.
// ⚠ The signal keeps its "free-run" name because that is still exactly what it does; it
// has NOT driven the audio NCO since the trim was retired (dec_nco_trim just below).
wire       av_freerun = status[13];
// NCO TRIM RETIRED (2026-07-02, lip-sync v3): the 48 kHz audio NCO and the display
// raster both derive from the same 27 MHz clk_sys crystal and the governor plays
// exact cadence ratios, so the audio RATE matches the display by construction —
// there is no drift for a PI slew to correct. Phase is set by the PTS-scheduled
// drain start in dvd_audio_decode. Leaving the trim active would be harmful: its
// entry-side set-point disagrees with the drain-set phase by the (variable) buffer
// occupancy, so the integrator would slowly grind the correct phase away at ±0.5%.
// av_sync stays for the STC + re-anchor + drift telemetry; its trim goes unused.
// ★ Standard Convert is not that slew: it is a CONSTANT ratio matching the STC's (dvd/std_rate.sv,
// instanced beside the tick), and it is exactly 0 with conversion off.
wire signed [21:0] dec_nco_trim;
wire         [1:0] dec_nco_fs;

// O[23:21] A/V Offset: signed playback-start trim in 90 kHz ticks (1 ms = 90).
// >0 = audio later. Index 0 = 0 ms (nominal) power-on default as of 2026-09-07:
// the +100 ms that used to sit here nulled the PARSE-FRONT residual, which the
// free-running display-anchored STC removes at source (measured: play_err -0.0 ms
// at 0, +99.9 ms at +100). 18-bit SIGNED (the earlier 16-bit width wrapped
// -400/-500 positive, but those entries are retired — PR #62).
reg signed [17:0] av_ofs;
always @(*) begin
    case (status[23:21])
        3'd0:    av_ofs = 18'sd0;        //    0 ms (DEFAULT; the STC is display-anchored)
        3'd1:    av_ofs = -18'sd18000;   // -200 ms
        3'd2:    av_ofs = -18'sd9000;    // -100 ms
        3'd3:    av_ofs = -18'sd4500;    //  -50 ms
        3'd4:    av_ofs = 18'sd4500;     //  +50 ms
        3'd5:    av_ofs = 18'sd9000;     // +100 ms (the old default; the parse-front null)
        3'd6:    av_ofs = 18'sd13500;    // +150 ms
        default: av_ofs = 18'sd18000;    // +200 ms
    endcase
end

// ps_demux audio output -> audio_ring (all clk_sys)
wire [7:0] ps_aud_byte;
wire       ps_aud_valid;
wire [1:0] ps_aud_type;
wire [1:0] ps_aud_lpcm_quant;    // LPCM word length (0=16,1=20,2=24) -> dvd_audio_decode
wire [2:0] ps_aud_lpcm_nch_m1;   // LPCM channels - 1                -> dvd_audio_decode
wire       ps_aud_lpcm_fs96;     // LPCM 96 kHz track                -> dvd_audio_decode
wire       ps_aud_lpcm_bad;      // LPCM reserved rate / word length -> dvd_audio_decode
wire       aud_lpcm_unsup;       // dvd_audio_decode: the playing LPCM track is reserved-format
// AUDIO_96K comes from sys_top's clock domain: two flops into clk_sys. Static (the ini
// is read once at boot), so this is insurance, not a protocol.
reg  [1:0] aud_link96_s = 2'b00;
always @(posedge clk_sys) aud_link96_s <= {aud_link96_s[0], AUDIO_96K};
wire       aud_link96 = aud_link96_s[1];
wire       ps_aud_frame_start;
wire [7:0] ps_pci_byte;         // NAV PCI payload -> nav_pci (Phase 3)
wire       ps_pci_valid;
wire       ps_pci_frame_start;
wire [7:0] ps_dsi_byte;         // NAV DSI payload -> nav_dsi (Phase 7)
wire       ps_dsi_valid;
wire       ps_dsi_frame_start;
wire       ps_aud_ready;        // demux audio flow control: ~(ring almost_full && drain
                                // watchdog armed) — stalls the stream instead of dropping
                                // audio frames; see FLOW CONTROL note at audio_ring below
wire [32:0] ps_aud_frame_pts;       // per-frame audio PTS -> audio_ring
wire        ps_aud_frame_pts_valid;
// Subpicture (subtitle) SPU payload from ps_demux -> spu_decode (all clk_sys)
wire [7:0]  ps_sp_byte;
wire        ps_sp_valid;
wire        ps_sp_frame_start;
wire [32:0] ps_sp_pts;
wire        ps_sp_pts_valid;
wire        ps_sp_last, ps_sp_ready;
wire        vcd_sub_on;                  // OUT_VCD [6]: a VCD/SVCD's subtitles are on
wire  [2:0] vcd_skind;                   //         [9:7]: their stream (dvd/fw/pbsub.h)
wire [31:0] cd_sub_in;                   // cd_sub_inst's byte for the firmware
// audio_ring status (aud_frames_avail feeds telemetry)
wire [15:0] aud_frames_avail;
// dvd/aud_drain.sv -> dvd_iso_reader.aud_drained. Declared here, ahead of the
// reader instance: emu.sv has no `default_nettype none`, so a forward
// reference would silently become a 1-bit implicit net.
wire        aud_drained_w;

// A/V sync (dvd/av_sync.sv), all clk_sys
wire [32:0] ps_vid_pts;
wire        ps_vid_pts_valid;
wire [32:0] aud_frame_pts_w;        // audio_ring read-side frame PTS
wire        aud_frame_pts_valid_w;
wire        aud_frame_seamless_w;       // audio_ring read-side seamless stamp (-> dvd_audio_decode)
wire [32:0] aud_dispatch_pts;       // dvd_audio_decode -> av_sync
wire        aud_dispatch_pts_valid;
wire        av_stc_anchored;        // av_sync STC locked -> dispatch schedule gate
wire        av_disp_anchored;       // ... and on the DISPLAY timeline -> audio PLAYBACK release
wire [32:0] av_stc;
wire signed [31:0] av_drift;

// Detect image mount event (start streaming).
//
// DVD-FORK FIX (issue #48): a mount notification with img_size == 0 is NOT a
// mount. Main sends UIO_SET_SDSTAT unconditionally -- on a failed FileOpenEx it
// zeroes sd_image[].size and still notifies -- and hps_io forces img_mounted[0]
// high even for an all-zero status word, which is how an EJECT arrives too. So
// the pulse alone says "the slot changed", not "there is media".
//
// Left ungated this cost the reported blank screen: media_seen latched, which
// kills the idle logo and the file picker with it, and the reader started on a
// zero-length image. disc_ever below has ALWAYS guarded on img_size (it is the
// one consumer that got this right); the other two now agree with it, so the
// three cannot disagree about whether a disc arrived.
reg        img_mounted_prev;
wire       img_evt        = img_mounted[0] && !img_mounted_prev;   // slot changed
wire       start_streaming = (img_evt && (img_size != 64'd0)) || fwg_remount;   // ...with media
wire       img_ejected     = img_evt && !(img_size != 64'd0);      // ...without
// DVD-FORK FIX (single-raster analog): the analog_want latch (see its declaration
// near the top). Follows the cfg-derived request while nothing is mounted and once
// Main has actually written cfg (cfg_seen - before that the ini bits read 0), holds
// while media is mounted. Level-based on purpose: an OSD Reset (status[0]) pulls
// reset_n with cfg_seen already high and no new cfg write coming, so an edge-armed
// latch would come back empty.
//
// ⚠ DVD-FORK FIX (issue #48): the hold gated on img_mounted[0], which is a PULSE
// lasting one hps_io transaction (it is cleared on ~io_enable), not a level -- so
// the latch tracked cfg forever, mid-title included, and the freeze this comment
// describes was never actually implemented. Main re-sends cfg on every
// video_mode_adjust, INCLUDING the one the mount's own VIDEO_ARX flip provokes, so
// a changed ini bit could fire a live il_switch under playing content: the exact
// failure class of issue #42. media_seen is the level that was meant here.
reg        analog_want_l;
always @(posedge clk_sys or negedge reset_n) begin
    if (!reset_n)                       analog_want_l <= 1'b0;
    else if (cfg_seen && !media_seen)   analog_want_l <= analog_want_raw;
end
assign analog_want = analog_want_l;
reg [63:0] current_file_size;

always @(posedge clk_sys or negedge reset_n) begin
    if (!reset_n) begin
        img_mounted_prev  <= 1'b0;
        current_file_size <= 64'd0;
    end else begin
        img_mounted_prev <= img_mounted[0];
        if (img_mounted[0] || fwg_remount)                // hps_io keeps img_size
            current_file_size <= img_size;
    end
end

// =========================================================================
// STARTUP OSD POPUP (launch-feedback, 2026-08-26): pop the framework OSD
// ~0.9 s after core load when no disc was auto-mounted, so a bare launch
// lands in the file picker instead of a black screen -- the console-core
// convention (NES/SNES/Genesis all raise the virtual OSD button).
//
// Mechanics: BUTTONS[0] is the core->HPS virtual OSD button (sys_top.v ORs
// it into gp_in; menu.cpp synthesises KEY_F12|UPSTROKE on its RELEASE edge).
// ⚠ Because the RELEASE is what fires, the console-core "hold ~did-load for
// the whole window" idiom would pop the OSD even for an auto-mounted disc
// whose mount lands mid-window (an MGL <file> mount arrives seconds after
// load, unlike boot.rom/SC mounts which complete before status[0] falls).
// So this is a WAIT-THEN-PULSE instead: arm on the falling edge of
// status[0] (the framework's core-load reset, released at the END of
// user_io_init -- after every init-time auto-load), wait ~0.9 s watching
// for a mount, and only then emit a 100 ms pulse.
// Must stay well under 3 s: a >=3 s hold means "enter Bluetooth pairing".
//
// ⚠ "Any mount cancels it" was too strong, and it mattered for issue #48:
// only a mount BEFORE the window can, because disc_ever is sampled with
// the counter. An MGL <file> mount arrives `delay` seconds after load, so
// the pulse always goes out on an MGL launch. Main swallows it there --
// during an MGL, HandleUI never calls menu_key_get(), which is where the
// press is turned into KEY_F12 -- so this is benign, but it is benign by
// someone else's accident, not by design. See docs/mgl_launch.md.
//
// One-shot per FPGA configuration (the counter saturates and nothing resets
// it, so OSD-menu Reset can't re-fire it), and disc_ever has no reset term
// (power-up init only) so a played-then-reset session never pops it either.
localparam [6:0] OSD_T_FIRE = 7'd90;             // 0.90 s, in tick10s
localparam [6:0] OSD_T_END  = 7'd100;            // 1.00 s (100 ms pulse)

reg        osd_btn      = 1'b0;
reg        hps_rst_seen = 1'b0;   // status[0] observed high since power-up
reg        disc_ever    = 1'b0;   // any nonzero-size mount since power-up
reg [6:0]  osd_wait     = 7'd0;

// ⚠ DVD-FORK FIX (issue #48): osd_btn must also be gated on ~status[0]. The
// counter advances only while status[0] is low, but the button was a pure decode
// of the counter -- so a reset asserted inside the [FIRE, END) window froze the
// count with the button HELD, indefinitely. Main reads a >=3 s hold as "enter
// Bluetooth pairing" (menu.cpp), which is an unresponsive state of its own. With
// this term the button is high exactly while it is counting, so its high time is
// the 100 ms window and nothing else; a reset merely splits the pulse.
always @(posedge clk_sys) begin
    if (img_mounted[0] && img_size != 64'd0) disc_ever <= 1'b1;
    if (status[0])                           hps_rst_seen <= 1'b1;
    if (tick10 && hps_rst_seen && !status[0] && osd_wait != OSD_T_END)
        osd_wait <= osd_wait + 7'd1;
    osd_btn <= (osd_wait >= OSD_T_FIRE) && (osd_wait != OSD_T_END)
               && !disc_ever && !status[0];
end

assign BUTTONS = {1'b0, osd_btn};

// =========================================================================
// GAMEPAD TRANSPORT (2026-07-06): pause + cell-granular seek, driven by the
// gamepad (joystick_0 was wired to hps_io but previously unused). joystick_0 is
// a HELD level, so each control is rising-edge detected. Buttons match the J1
// CONF_STR list (B1=Pause[4], B2=Prev Chapter[5], B3=Next Chapter[6]); the D-pad
// Left[1]/Right[0] also seek prev/next:
//   B1 Pause [4]         -> pause toggle
//   B3 [6] / Right [0]   -> next cell (seek_cell = cur_cell + 1)
//   B2 [5] / Left  [1]   -> prev cell (seek_cell = cur_cell - 1)
// The reader ignores a seek unless it is in cell-mode (cell_ready) and the
// target cell is in range, and pulses seek_ack when it actually jumps -- that
// ack is what fires the pipeline flush below (so an out-of-range press, e.g.
// "next" at the last cell, causes no glitch). See docs/dvd_nav.md "Transport".
wire [7:0] cur_cell;         // from dvd_iso_reader
wire       cell_ready;       // from dvd_iso_reader (cell-mode active)
wire       cell_seamless;    // from dvd_iso_reader: this cell is authored seamless_play
// Linear transport (VCD/SVCD raw .bin, flat .mpg/.VOB): the reader seeks the
// whole file by RBN — raw mode snaps to a CD sector (= MPEG pack) boundary,
// flat mode is qualified by ps_demux having seen a pack (ps_saw_pack) and
// re-syncs via the reader's post-seek pack hunt. Raw ES (.m2v) stays
// linear-only. These open the same scrub/seek-bar/pause UI as a DVD title.
wire        raw_mode_w;      // from dvd_iso_reader (raw MODE2/2352 image)
wire        lin_seek_ok_w;   // from dvd_iso_reader (linear seek available)
wire [31:0] lin_blk_w;       // from dvd_iso_reader (linear playhead block)
wire       seek_ack;         // from dvd_iso_reader (seek accepted this cycle)

// DVD-remote Stop / screensaver (dvd/stop_ctl.sv, instanced further down).
// Declared HERE because pause_q's block reads stopped_w well before the
// instance: emu.sv has no `default_nettype none`, so a forward reference would
// otherwise become a silent 1-bit implicit net and the later explicit
// declaration a redeclaration.
wire       stopped_w;        // Stop is asserted (hold + blank the picture)
wire       stop_restart;     // pulse: stage-2 PLAY -> restart reader + VM at FP
wire       saver_on_w;       // screensaver owns the screen
// Held FF/REW time-scrub freeze (dvd/scrub_ctrl.sv, instanced further down).
// Declared HERE for the same reason as stopped_w above: the transport block's
// frame-step guard reads it ~250 lines before the instance.
wire       hold_freeze;      // a held seek gesture owns the freeze, not pause_q
// core -> Main requests (B19..B21). Declared here because the dvd_telem
// instance reads them ~500 lines before the block that drives them, and
// emu.sv has no `default_nettype none`.
reg        rq_eject_tgl;     // flips once per Eject press
reg  [3:0] rq_volup_seq;     // +1 per Vol Up press (wraps)
reg  [3:0] rq_voldn_seq;     // +1 per Vol Down press (wraps)
// Aspect button (B15) effective values -- declared here because the
// subpicture display-mode wire reads aa_osd_sel ~2200 lines before the
// aspect_ctl instance, and emu.sv has no `default_nettype none`.
wire [1:0] ar_osd_sel;       // effective Aspect Ratio   (button override of status[20:19])
wire [1:0] aa_osd_sel;       // effective Analog Aspect  (button override of status[4:3])
// "Analog Aspect is in force" (feature/progressive-aspect, docs/crt_anamorphic.md §13):
// always on the interlaced raster, and on Progressive ONLY for an EXPLICIT Letterbox (2)
// or Crop (3). Auto and Fit on Progressive leave the aspect to the scaler (ascal, via
// VIDEO_ARX/ARY), exactly as before -- user decision 2026-10-05, Auto must not change.
// ONE net, read by BOTH analog_letterbox/analog_crop AND player_regs .aa_live, so the
// picture correction and the TV shape a disc reads (SPRM14) cannot disagree.
// tools/check_prog_aspect_wiring.py evaluates it. Declared here because player_regs_inst
// reads it ~1,100 lines before the Analog Aspect resolve.
wire       aa_live = interlaced_eff | (aa_osd_sel == 2'd2) | (aa_osd_sel == 2'd3);
wire       aspct_evt_w;      // pulse: the aspect target moved (HUD)
wire       aspct_evt_analog_w;
wire [1:0] aspct_evt_val_w;
wire       stop_kept_w;      // stage 1 (position kept) vs stage 2 (forgotten)

// Disc-menu proto-nav read-backs / request lines (Phase 2)
wire       jump_ack;         // from dvd_iso_reader (jump executing this cycle)
wire       jump_cross;       // level (valid at jump_ack): the jump crosses menu<->title
wire       keep_vbuf;        // level (valid at seek_ack/jump_ack): menu->menu
                             // transition -> hold the decoder VBUF (no vbuf_flush)
wire       pgc_loaded;       // pulse: jump target parsed + streaming
wire       pgc_error;        // pulse: a MENU jump failed -> run the fallback chain
wire       menu_active;      // level: a menu-domain PGC is loaded
wire       still_active;     // level: reader holds a menu still (watchdog-suppress)
wire       it_end_w;         // level: a VCD play item (or the stream) has ended, all of it handed out
wire       it_start_w;       // one clk, with seek_ack: a VCD play item starts
wire       vcd_menu;         // level: a VCD's selection list is up (firmware: OUT_VCD); the D-pad is its
wire       seg_ack_w;        // one clk: a trick-play segment of a raw CD image starts (docs/firmware_model.md 4s)
wire       seg_cut_w;        // one clk: its picture is through the ES filter
wire       rd_trig_w;        // one clk: a sector with the auto pause bit leaves the reader
wire [16:0] trig_mark;       // cd_trig: {count, that picture's time}
wire       vcd_pause_w;      // level: the disc has paused itself (firmware: OUT_VCD)
wire       vcd_trick_w;      // level: a film of a raw CD image plays; trick play may take it (OUT_VCD)
wire [8:0] ps_strm_seen;     // streams the demux has met (ps_demux.sv)
wire [1:0] vcd_vid_sid;      // the item's video stream: 0xE0 + this
wire [7:0] cur_vts;          // VTS of the playing title (resume target)
wire [7:0] best_menu_vts;    // VTS with the largest menu VOB (fallback root menu)
wire [15:0] cur_pgcn_rd;     // PGCN of the loaded PGC (16-bit: 15-bit DVD field)

reg [31:0] joy_prev;
reg        pause_q;
reg        vcd_pause_q = 1'b0;
// DVD-FORK (frame step B18): clk_sys toggle, edge-detected in clk_dec. Declared
// here rather than at the CDC below because it is WRITTEN in the transport block
// a couple of thousand lines earlier, and emu.sv has no `default_nettype none`.
// Initialised so the clk_dec shift register agrees at power-up and cannot emit a
// phantom step on the first frames.
reg        step_tgl = 1'b0;
reg        seek_pulse;
reg  [7:0] seek_cell;
// Phase 8 transport: chapter skip is resolved IN THE READER (its program_map
// BRAM + cell table, full 99-chapter, no self-correcting lag), so emu just
// pulses chap_pulse/chap_dir. Time scrub reads the DSI fwda/bwda table
// (nav_dsi) and issues a raw-RBN seek.
reg        chap_pulse;               // pulse: chapter skip -> reader
reg        chap_dir;                 // 1 = next chapter, 0 = previous
reg  [4:0] chap_mag;                 // # chapters to skip this burst (>=1) -> reader
// TITLE-EDGE chapter skip (audit item 7): the reader resolves a burst that has
// nowhere left to go in the title (Next from the last chapter, Prev at chapter
// 1's start with an authored prev_pgcn) to this pulse instead of a seek, and
// the VM acts on it - Next runs the PGC's POST, Prev follows prev_pgcn to its
// last program. reader -> VM only; gated by menus_on in the reader (vm_mode).
// Gated by tools/check_chap_edge_wiring.py (emu has no bench).
wire       chap_edge_w;              // pulse: the burst hit the title's edge
wire       chap_edge_dir_w;          // 1 = Next, 0 = Prev
// Chapter-skip DEBOUNCE: repeated B2/B3 presses inside a short window accumulate
// into a signed net count instead of each firing an immediate seek (which made the
// video visibly scrub through every intermediate scene). When the window elapses
// with no further press, ONE chap_pulse fires carrying the net direction/magnitude,
// so a rapid multi-press jumps straight to the destination chapter.
reg  signed [5:0] chap_net;          // pending net chapters (+next / -prev), saturating
reg  [5:0]  chap_timer;              // debounce countdown (tick10s; 0 = idle)
localparam [5:0] CHAP_DEBOUNCE = 6'd50;           // ~500 ms, in tick10s
// |chap_net| as an unsigned magnitude (part-select of an expression isn't legal).
wire [5:0] chap_net_abs = chap_net[5] ? (6'd0 - chap_net) : chap_net;
wire       chap_at_start;            // 1 = <~5 s into the current chapter (from DSI
                                     // c_eltm) -> prev steps back; else prev restarts
                                     // the current chapter. Assigned near nav_dsi below.
// Audio-CD track table (dvd/toc_store.sv + the player firmware's dvd/fw/toc.h, which
// replaced dvd/cdda_toc.sv; the store is instanced further down). Declared HERE
// because the chapter burst and its HUD projection read it, and they sit above
// the instance -- a CD's track skip IS this burst.
wire        cdda_toc_valid_w;
wire        toc_main_w;                // the Main sent it (a VCD's own tables make one too)
wire [7:0]  cdda_ntracks_w, cdda_curtrk_w;
wire        cdda_past_start_w;       // >~3 s into the track (cdda_toc's own rule)
// the store's side of the firmware window, and the firmware's words back (fw_io below)
wire [10:0] toc_n_ent_w;
wire [31:0] toc_total_w;
wire [3:0]  toc_gen_w;
wire        toc_txt_v;                 // an audio CD's names are in the table RAM's top
wire [2:0]  toc_txt_gen;
wire [48:0] toc_rdata_w;             // {flag, blk10, start}, one cycle after toc_raddr
wire [9:0]  toc_raddr;               // OUT_TOC_ADDR [9:0]
wire [3:0]  toc_echo;                // OUT_TOC_ADDR [15:12]
wire [31:0] toc_fw_start, toc_fw_end, toc_fw_trk;   // OUT_TOC_START / END / TRK
wire        toc_fw_fire, toc_fw_fire_end;           // PULSE_TOC_FIRE / _END
// ★ THE TABLE IS NOT CD-ONLY ANY MORE (format v2, docs/dvd_vr.md §8): the Main
// also sends one for a DVD-VR disc (recordings + chapter marks), a multi-track
// VCD span, and a flat file (rate only). toc_nav_on is the GENERIC gate -- skips,
// the per-recording span and clock, the burst projection. It replaced the old
// cdda_tracks_on (= cdda_mode && valid); what only an audio CD does (the logo,
// the persistent HUD, no picture) still keys on cdda_mode_w itself.
// A flat file's table (kind 3) carries only its rate, so nav_on is low for it.
wire [1:0]  toc_kind_w;              // 0 CD-DA, 1 DVD-VR, 2 VCD, 3 flat
wire        toc_nav_w;               // valid && kind != flat
wire [15:0] toc_blk10_w;             // the current recording's rate (0 = none)
wire        toc_nav_on = toc_nav_w;
// The reader has ONE raw-RBN seek port and two producers now: the user's hold-to-seek
// scrub and dvd/mode_realign.sv's re-align on a raster-mode change. mode_realign owns the
// arbitration (the scrub always wins) -- see its header. scrub_seek_* are the scrub's own
// outputs; seek_rbn_pulse/seek_rbn are what reaches dvd_iso_reader.
wire       scrub_seek_pulse;         // pulse: time scrub (from scrub_ctrl)
wire [31:0] scrub_seek_rbn;          // its target RBN (2048-sector, VTSTT_VOBS-rel)
// A restore's exact landing (dvd/vm_snap.sv, docs/nav_engine.md §10): ONE time seek
// after the restored PGC has loaded and shows a picture. It rides the scrub's seek --
// the same arbitration (mode_realign) and the same time-map path as a D-pad gesture --
// but not the HUD's user-event (a restore is not a user transport press).
wire        rst_seek_pulse;
wire [16:0] rst_seek_secs;
wire [31:0] rst_seek_rbn;
// TRICK PLAY (player firmware dvd/fw/trick.h, was dvd/trick_ctrl.sv; docs/trick_play.md):
// hold FF/REW in a DVD title. Its entry and exit seeks ride the same raw-RBN port, through
// mode_realign's arbitration. The levels below are driven beside the fw_io instance.
wire        trick_active;            // trick play on (clk_sys)
wire        trick_owns;              // ...or exited and waiting for FF/REW to be released
wire        trick_need_rel;          // fw OUT_TRICK: exited, FF/REW not yet both released
wire        trick_allowed;           // a playing DVD title trick play may enter (assigned below)
wire        trick_claim;             // FF/REW belong to trick play, not scrub_ctrl
wire [1:0]  trick_tier;
wire        trick_rev, trick_go;
wire        trick_seek_pulse;
wire [31:0] trick_seek_rbn;
wire        trick_vobu_w, trick_edge_w;
wire [31:0] trick_nav_w, trick_eltm_w;
wire [15:0] trick_xcell_w, trick_entries_w;
// THE EXIT (2026-11-27, docs/trick_play.md "The release"): trick_tail holds from the exit
// seek to its flush, and trick_hold = active | tail is what keeps the ES filter, audio
// drop, cadence and field still up through it. The exit seeks to dsi_nv_pck_lbn, the NAV
// pack whose time the HUD shows (docs/trick_play.md "The exit follows the HUD clock").
wire        trick_tail;
wire        trick_hold = trick_active | trick_tail;
wire        seek_any_pulse = scrub_seek_pulse | rst_seek_pulse | trick_seek_pulse;
wire [31:0] seek_any_rbn   = rst_seek_pulse   ? rst_seek_rbn :
                             trick_seek_pulse ? trick_seek_rbn : scrub_seek_rbn;
wire       seek_rbn_pulse;           // pulse: arbitrated raw-RBN seek -> reader
wire [31:0] seek_rbn;                // its target RBN (2048-sector, VTSTT_VOBS-rel)
reg        angle_pulse;              // pulse: cycle camera angle (Phase 9) -> reader
wire [3:0] cur_angle;                // from reader: current camera angle (1-based)
wire [3:0] angle_count;              // from reader: angles in the current block (0=none)

// Phase-4: navigation (jumps, resume, fallback, button commands) moved into
// dvd_vm.sv - the Phase-2/3 proto-nav / micro-bridge glue that lived here is
// GONE. emu keeps only the gamepad decode (transport + key pulses) and muxes
// the VM's seek requests with the title transport's.
wire        vm_jump_pulse;
wire [1:0]  vm_jump_domain;
wire [7:0]  vm_jump_vts, vm_jump_cell, vm_jump_pgn;
wire [15:0] vm_jump_pgcn;    // 15-bit DVD PGCN field
wire [3:0]  vm_jump_entry;
wire [6:0]  vm_jump_ttn;
wire        vm_jump_ttn_hint;   // a restore's jump: the ttn is a hint (reader jhint_l)
wire [9:0]  vm_jump_ptt;      // Phase 6: exact chapter/PTT part (JumpVTS_PTT)
wire        vm_seek_pulse;
wire [7:0]  vm_seek_cell;
wire        vm_replay_w, vm_adv_w;
wire        vm_cell_cmd_w, vm_pgc_end_w;
// Tail-drain Phase B: natural-jump provenance (VM -> reader) and the gated-
// wait level (reader -> VM). vm_from_wait_w is 1 while the VM's executing
// block is CELL/POST, so a jump/seek pulsed on that cycle came from a natural
// transition and the reader gates it on vbuf_empty; nat_wait_w freezes the
// VM's V_WAIT give-up timer across that gate window.
wire        vm_from_wait_w;
wire        nat_wait_w;
wire        nav_ready_w;
wire [7:0]  auto_vts_w, cell_count_w;
wire [6:0]  res_ttn_w;
wire [15:0] rd_next_pgcn, rd_prev_pgcn, rd_goup_pgcn;
wire [7:0]  cur_cell_cmdnr_w;
wire        menu_ar_wide_w;      // 1 = loaded menu is 16:9 (IFO V_ATR, not seq hdr)
wire [1:0]  menu_ar_df_w;        // loaded menu's permitted_df: bit0 no-letterbox, bit1 no-pan&scan
wire        title_ar_wide_w;     // 1 = loaded TITLE's VTS is 16:9 (IFO VTS_V_ATTR@0x200)
wire [7:0]  vmg_rmask_w;         // disc's PROHIBITED-region mask (VMGI byte 0x23) -> player_regs SPRM20
wire        vm_cmd_we;
wire [11:0] vm_cmd_waddr;
wire [7:0]  vm_cmd_wdata;
wire [7:0]  vm_nr_pre, vm_nr_post, vm_nr_cell, vm_nr_pgm;
wire [7:0]  cur_pgm_w;                // Phase 11 HUD: current chapter (1-based, 0=unresolved)
// SPRM7 (PTTN) for the VM: the reader's GLOBAL part of the playing cell, pulsed per
// resolve (0 = no PTT entry names it). Unclamped, unlike cur_pgm_w. Gated by
// tools/check_sprm67_wiring.py.
wire        ptt_upd_w;
wire [10:0] ptt_cur_w;
wire [10:0] nr_ptt_w;                 // Phase 6: exact chapter total (nr_of_ptts, 0 = none)
// HUD "CH n/N" total: prefer the exact PTT count; fall back to nr_of_programs
// when there is no PTT table (on single-PGC movie titles the two are equal).
// The HUD renders it through bin2bcd99, so a >99 (game-disc) count clamps.
// (HUD display field is 8-bit: a >255-chapter game title shows CH n/255 --
//  cosmetic display clamp only; the reader's table now holds 1024, Phase 5)
// Cross-PGC (Phase-5 follow-up): cur_pgm_w is the GLOBAL PTT index whenever a
// PTT table is resident (reader CH_G reverse map), so "CH n" and this total
// agree on multi-PGC titles; it too display-clamps at 255 in the reader.
wire [7:0]  hud_nr_ch = (nr_ptt_w != 11'd0)
                        ? (nr_ptt_w > 11'd255 ? 8'd255 : nr_ptt_w[7:0])
                        : vm_nr_pgm;
// PROJECTED chapter target for the OSD during a debounced multi-press. The seek
// doesn't fire until the ~500 ms window closes, so cur_pgm_w (the current chapter)
// wouldn't move while the user is still tapping -- they can't see which chapter
// they're selecting. This mirrors the reader's CH_R resolve in 1-based chapter
// space so the HUD "CH n/N" field counts up/down LIVE on each press:
//   next:  cur + |net|                    (clamped to N)
//   prev:  cur - dec, dec = past_start ? |net|-1 : |net|   (clamped to 1)
// past_start ~ !chap_at_start (>~5 s into the chapter -> first prev restarts it,
// matching the reader; the reader's extra cell_i>best_cell test can't be seen from
// emu, but the c_eltm gate dominates on real discs -> the preview tracks the seek).
// On an audio CD the burst counts TRACKS: the current track, the track total and
// cdda_toc's own restart verdict replace the DVD chapter terms, so the HUD counts
// through tracks as you press (user report 2026-09-11) and the projection cannot
// disagree with where cdda_toc resolves the burst. DVD: unchanged.
// ⚠ On a DVD-VR disc the HUD counts RECORDINGS ("TT n/N") while a skip steps
// recordings AND chapter marks, so a press-count projection would show the wrong
// number: the live preview is off there (toc_vr below) and the landing speaks
// for itself ("TITLE n/N" when it crosses into another recording). CD/VCD: every
// stop is a recording, so the projection is exact and stays.
wire        toc_vr          = toc_nav_on && (toc_kind_w == 2'd1);
wire [7:0]  burst_cur       = toc_nav_on ? cdda_curtrk_w     : cur_pgm_w;
wire [7:0]  burst_nr        = toc_nav_on ? cdda_ntracks_w    : hud_nr_ch;
wire        chap_past_start = toc_nav_on ? cdda_past_start_w : ~chap_at_start;
wire [5:0]  chap_prev_dec   = (chap_past_start && chap_net_abs != 6'd0)
                              ? (chap_net_abs - 6'd1) : chap_net_abs;
wire signed [9:0] chap_proj_raw = (chap_net > 6'sd0)
        ?  ($signed({2'b0, burst_cur}) + $signed({4'b0, chap_net_abs}))
        :  ($signed({2'b0, burst_cur}) - $signed({4'b0, chap_prev_dec}));
wire [7:0]  chap_proj_clamp = (chap_proj_raw < 10'sd1)                       ? 8'd1
                            : (chap_proj_raw > $signed({2'b0, burst_nr}))  ? burst_nr
                            : chap_proj_raw[7:0];
// Registered display value: track the projection LIVE while a burst debounces, then
// HOLD the final target through the seek settle (until cur_pgm_w catches up, or a
// ~1 s safety timeout) so the number never flickers back to the old chapter between
// the burst firing and the reader resolving cur_pgm. Idle -> the real chapter.
reg  [7:0]  chap_disp_hold;
reg         chap_disp_act;
reg  [6:0]  chap_disp_tmr;
always @(posedge clk_sys or negedge reset_n) begin
    if (!reset_n) begin
        chap_disp_hold <= 8'd0;
        chap_disp_act  <= 1'b0;
        chap_disp_tmr  <= 7'd0;
    end else if (start_streaming) begin
        chap_disp_act  <= 1'b0;                       // fresh load clears the hold
    end else if (chap_timer != 6'd0 && chap_net != 6'sd0 && burst_cur != 8'd0 && !toc_vr) begin
        chap_disp_hold <= chap_proj_clamp;            // live preview during debounce
        chap_disp_act  <= 1'b1;
        chap_disp_tmr  <= 7'd100;                     // ~1 s settle timeout, in tick10s
    end else if (chap_disp_act) begin
        // burst fired (or cancelled): hold the target until the reader lands on it
        if (burst_cur == chap_disp_hold || chap_disp_tmr == 7'd0) chap_disp_act <= 1'b0;
        else if (tick10) chap_disp_tmr <= chap_disp_tmr - 7'd1;
    end
end
wire [7:0]  hud_cur_ch = chap_disp_act ? chap_disp_hold : burst_cur;
wire [31:0] cur_cell_start_w;         // Phase 11 HUD: BCD start time of the playing cell
wire        cellf_we_w;               // Phase 11 bar: cell first_sector stream tap
wire [7:0]  cellf_idx_w;
wire [31:0] cellf_rbn_w;
wire [15:0] cellf_secs_w;             // ...and the same cell's start, in seconds
wire        cellf_lwe_w;              // ...and its LAST sector, on a later strobe
wire [31:0] cellf_last_w;
wire [15:0] title_secs_w;             // title total in seconds (dvd/seek_time.sv)
wire        vm_pm_we;
wire [6:0]  vm_pm_waddr;
wire [7:0]  vm_pm_wdata;
wire        vm_btn_force;
wire [5:0]  vm_btn_force_val;
wire [5:0]  vm_hl_btnn;                 // the VM's SPRM8 button: nav_pci re-seeds
                                        // its selection from it after every pipe
                                        // reset (link button fields survive the
                                        // flush the link itself fires)
wire [7:0]  vm_astn, vm_spstn;
wire [7:0]  vm_agln;                 // SPRM3 (camera angle) from the DVD-VM
wire        vm_pre_done;             // VM finished this PGC's PRE block
wire        vm_link_fail;      // pulse: menu link failed -> re-entered menu (HUD popup)
wire [7:0]  vm_link_fail_pgcn; // the PGCN that failed to resolve (HUD digits)
wire        trc_gprm_we;       // dvd_vm GPRM write snoop -> nav_trace
wire [3:0]  trc_gprm_a;
wire [15:0] trc_gprm_d;
wire [7:0]  rdr_play_vtsn;
reg         key_menu_p, key_title_p, key_return_p, key_cmenu_p;
// The reader's mount-time Title-entry probe (audit 10b, dvd_iso_reader S_FINALIZE):
// probed = the probe ran to its end, title_ok = the VMGM has an entry-2 (Title) PGC.
// Sticky per mount, telemetry word 14 bits 13-14. title_ok gates the Title key below.
wire        vmgm_probed_w, vmgm_title_ok_w;

wire menus_on  = ~status[1];                       // O[1] Disc Menus (index 0 = On, default)
wire hud_dbg   = status[2];                         // O[2]: HUD shows reader PGCN/VTS (nav diagnostic)
wire dpad_seek_en = status[45];                     // O[45]: D-pad fixed-time seek
// effective subpicture routing/decode enable: subtitles OR a menu is up
wire sp_route_en;                                  // (assigned at the SPU block)
wire sp_en = raw_mode_w ? vcd_sub_on : sp_route_en; // a VCD/SVCD: the firmware's OUT_VCD [6]
// =========================================================================
// KEYBOARD / TV-REMOTE TRANSPORT (2026-09-03, issue #35)
// =========================================================================
// dvd/kbd_map.sv turns the framework's ps2_key stream into a VIRTUAL JOYSTICK
// VECTOR in joystick_0's own bit order, and joy_eff below is what every button
// wire, edge detector and consumer in this file reads from here on. So a key
// and a gamepad button are the same signal by the time anything acts on them --
// no parallel pulse plumbing, and no consumer had to change.
//
// ★ OR-ing CANNOT DOUBLE-FIRE. Main hands a key to the joystick mapper OR to
// the PS/2 stream, never both: input.cpp:3807-3821 matches the user's Define-
// buttons map and RETURNS, so the scancode is never sent. A user's own mapping
// therefore shadows our built-in one, which can only ever fire on keys that
// would otherwise have done nothing. (Enter and Esc are the exception that
// motivated the feature -- Main refuses to bind those two at all, so our
// bindings for them always apply. See dvd/kbd_map.sv's header, and issue #35.)
//
// ★ kbd_joy[14:13] (Fast Fwd / Rewind) ARE MASKED OUT HERE. They are the only
// LEVEL consumers in the design (scrub_ctrl's held_right/held_left) and a
// keyboard-like device cannot drive a level safely -- a tap-repeating IR remote
// turns a held button into ~9 complete seek gestures a second, and a swallowed
// release freezes the picture. They go to dvd/dpad_seek.sv instead (+/-10 s per
// press, coalescing into ONE seek), wired at the dpad_seek instance below. The
// gamepad's hold-to-scrub is untouched. Full reasoning: dvd/kbd_map.sv header.
wire [24:0] kbd_joy;

wire [1:0] kbd_rel;             // kbd_map: Fast Fwd / Rewind release pulses
kbd_map kbd_map_inst (
    .clk     (clk_sys),
    .rst_n   (reset_n),
    .ps2_key (ps2_key),
    .joy     (kbd_joy),
    .rel     (kbd_rel)          // Fast Fwd / Rewind releases, for kbd_hold below
);

// KEYBOARD / REMOTE FAST FWD AND REWIND: a TAP or a HOLD (dvd/kbd_hold.sv). A tap stays
// the 10 s jump (dpad_seek below); a hold, or a remote's ~9 taps a second, drives trick
// play like the gamepad's held B10/B11 (maintainer, 2026-11-24). Where trick play does
// NOT claim FF/REW (a .mpg, a VCD, a menu) the raw press pulse still jumps at once, as
// before; there kbd_*_held reaches trick play too, which ignores it (`allowed` low).
wire       kbd_ff_tap, kbd_ff_held, kbd_rew_tap, kbd_rew_held;
kbd_hold kbd_hold_ff  (.clk(clk_sys), .rst_n(reset_n), .tick(tick10), .press(kbd_joy[13]), .release_(kbd_rel[0]),
                       .tap(kbd_ff_tap),  .held(kbd_ff_held));
kbd_hold kbd_hold_rew (.clk(clk_sys), .rst_n(reset_n), .tick(tick10), .press(kbd_joy[14]), .release_(kbd_rel[1]),
                       .tap(kbd_rew_tap), .held(kbd_rew_held));
wire kbd_ff_jump  = trick_claim ? kbd_ff_tap  : kbd_joy[13];
wire kbd_rew_jump = trick_claim ? kbd_rew_tap : kbd_joy[14];

wire [31:0] joy_eff = joystick_0 | {7'd0, (kbd_joy & ~25'h000_6000)};

wire joy_pause = joy_eff[4];                       // B1 "Pause"
wire joy_next  = joy_eff[6];                       // B3 "Next Chapter"
wire joy_prevc = joy_eff[5];                       // B2 "Prev Chapter"
wire joy_sel   = joy_eff[7];                       // B4 "Select"
wire joy_menu  = joy_eff[8];                       // B5 "Menu"
wire joy_angle = joy_eff[9];                       // B6 "Angle"
wire joy_audio = joy_eff[10];                      // B7 "Audio"     (Phase 10)
wire joy_sub   = joy_eff[11];                      // B8 "Subtitle"  (Phase 10)
wire joy_disp  = joy_eff[12];                      // B9 "Display"   (Phase 11 HUD)
// Dedicated seek buttons: the HOLD-to-seek time scrub lives on its OWN buttons
// (B10 Fast Fwd = seek forward, B11 Rewind = seek backward) so the D-pad is
// never claimed by the scrub. This keeps left/right free for directional menu /
// game navigation even when the underlying video is seekable (the conflict this
// split resolves). scrub_ctrl reads the HELD levels; ff_edge/rew_edge below only
// clear pause when a scrub begins.
// ⚠ GAMEPAD-ONLY BY CONSTRUCTION: joy_eff masks kbd_joy[14:13] out, so a
// keyboard/remote can never assert these two LEVELS -- its Fast Fwd/Rewind keys
// go to dpad_seek instead (see the joy_eff comment above).
wire joy_ff    = joy_eff[13];                      // B10 "Fast Fwd" (held scrub fwd)
wire joy_rew   = joy_eff[14];                      // B11 "Rewind"   (held scrub bwd)
// GAMEPAD FAST FWD AND REWIND in trick play: a TAP or a HOLD (dvd/pad_hold.sv). A tap
// jumps 10 s through dpad_seek, like the keyboard and remote; a hold of 400 ms enters
// trick play (maintainer, 2026-11-24: "quick tap should nudge 10s like the other
// modes"). Where trick play does not claim the buttons the raw levels still drive
// scrub_ctrl, as before.
wire pad_ff_tap, pad_rew_tap, pad_ff_held, pad_rew_held;
pad_hold pad_hold_inst (.clk(clk_sys), .rst_n(reset_n), .ff(joy_ff), .rew(joy_rew),
                        .tap_ff(pad_ff_tap), .tap_rew(pad_rew_tap),
                        .held_ff(pad_ff_held), .held_rew(pad_rew_held));
wire pad_ff_jump  = trick_claim & pad_ff_tap;
wire pad_rew_jump = trick_claim & pad_rew_tap;
wire joy_title = joy_eff[15];                      // B12 "Title"    (VMGM Top Menu)
wire joy_ret   = joy_eff[16];                      // B13 "Return"   (GoUp)
// DVD-remote additions. All PRESS edges (never levels): kbd_map emits one-cycle
// pulses and a tap-repeating IR remote sends ~9 discrete taps a second, so a
// level here would be the scrub_ctrl failure mode in a new hat.
wire joy_stop  = joy_eff[17];                      // B14 "Stop"
wire joy_aspct = joy_eff[18];                      // B15 "Aspect"
wire joy_cmenu = joy_eff[19];                      // B16 "Chapter Menu"
wire joy_ab    = joy_eff[20];                      // B17 "A-B Repeat"
wire joy_step  = joy_eff[21];                      // B18 "Frame Step"
// B19..B21 ask MAIN to act -- the HPS owns the mount slot, the optical drive
// and sys_top's vol_att. They reach it over the CMD_AF telemetry word.
wire joy_eject = joy_eff[22];                      // B19 "Eject"
wire joy_volup = joy_eff[23];                      // B20 "Vol Up"
wire joy_voldn = joy_eff[24];                      // B21 "Vol Down"
wire pause_edge = joy_pause & ~joy_prev[4];
// Phase 8: B2/B3 = CHAPTER prev/next (program_map); B10/B11 (Fast Fwd/Rewind) =
// HOLD-to-seek TIME SCRUB (dvd/scrub_ctrl.sv, accelerating 10->30->60->120 s the
// longer held). B2/B3 previously aliased the D-pad and did cell+/-1; the scrub
// previously rode the D-pad L/R but moved to its own buttons so the D-pad stays
// directional nav (no conflict with game left/right input over seekable video).
wire chnext_edge = joy_next  & ~joy_prev[6];
wire chprev_edge = joy_prevc & ~joy_prev[5];
wire sel_edge   = joy_sel   & ~joy_prev[7];

// HUD status-line auto-show trigger: USER transport interactions ONLY (pause,
// chapter skip, time scrub). Deliberately EXCLUDES the reader's seek_ack, which
// also pulses on VM-driven jumps/resumes (a menu Play, a CallSS/RSM featurette
// enter/return, a menu next_pgcn advance) - those are "clip starts", not user
// actions, and should not pop the HUD. (Audio/subtitle/angle cycles drive the
// popup line separately.) scrub_seek_pulse is the scrub-release seek (user); note it is
// the SCRUB's pulse and not the arbitrated seek_rbn_pulse -- a mode-switch re-align rides
// that same port and must not pop the HUD (issue #42).
// dpad_pend_evt pops the HUD on the FIRST D-pad press rather than ~0.4 s later
// when the coalesced jump actually fires, so the seconds readout tracks the taps.
// ⚠ step_edge is deliberately NOT here, and now for TWO reasons. It always re-armed
// the ~2.5 s timer on every press of a stepping burst; and since 2026-09-17 a
// frame-step pause must not raise the line AT ALL (see `step_paused`). B9 is the only
// way to bring it up there, which is what the user asked for.
// A NEW RECORDING ANNOUNCES ITSELF (docs/dvd_vr.md §8, the maintainer's
// 2026-12-22 choice over notches and a second counter). When the recording
// number changes on a multi-title VR disc or a multi-movie VCD -- by a skip, FF,
// a seek or simply playing through -- the status line and bar come up as for a
// transport press, so "TT 3/6" (TR on a VCD) and the clock back at 0:00 are seen;
// a VR disc also gets "TITLE 3/6" on the popup row. The number comes from the
// fetch front (lin_blk), so this fires ~1-2 s before the join is on screen,
// the same lead the clock has. The 0 -> n resolution after a mount counts too:
// a multi-title disc says "TITLE 1/6" as it starts.
reg  [7:0] toc_rec_q;
reg        toc_rec_chg;
always @(posedge clk_sys or negedge reset_n) begin
    if (!reset_n) begin
        toc_rec_q   <= 8'd0;
        toc_rec_chg <= 1'b0;
    end else begin
        toc_rec_q   <= toc_nav_on ? cdda_curtrk_w : 8'd0;
        toc_rec_chg <= toc_nav_on && (toc_kind_w != 2'd0) && (cdda_ntracks_w >= 8'd2) &&
                       (cdda_curtrk_w != 8'd0) && (cdda_curtrk_w != toc_rec_q);
    end
end
wire hud_user_evt = pause_edge
                  | toc_rec_chg
                  | ((chnext_edge | chprev_edge) && (cell_ready || toc_nav_on) && !menu_active)
                  | scrub_seek_pulse
                  | trick_seek_pulse
                  | dpad_pend_evt;
wire menu_edge  = joy_menu  & ~joy_prev[8];
wire angle_edge = joy_angle & ~joy_prev[9];
wire audio_edge = joy_audio & ~joy_prev[10];       // Phase 10: Audio press (show-first, see aud_step_w)
wire sub_edge   = joy_sub   & ~joy_prev[11];       // Phase 10: Subtitle press (show-first)
wire display_edge = joy_disp & ~joy_prev[12];      // Phase 11: toggle status line
wire ff_edge    = joy_ff  & ~joy_prev[13];         // Fast Fwd press (scrub start)
wire rew_edge   = joy_rew & ~joy_prev[14];         // Rewind press  (scrub start)
wire title_edge = joy_title & ~joy_prev[15];       // Title press   (Top Menu)
wire ret_edge   = joy_ret   & ~joy_prev[16];       // Return press  (GoUp)
wire stop_edge  = joy_stop  & ~joy_prev[17];       // Stop press    (two-stage)
wire aspct_edge = joy_aspct & ~joy_prev[18];       // Aspect press  (cycle)
wire cmenu_edge = joy_cmenu & ~joy_prev[19];       // Chapter Menu press
wire ab_edge    = joy_ab    & ~joy_prev[20];       // A-B Repeat press
wire step_edge  = joy_step  & ~joy_prev[21];       // Frame Step press
wire eject_edge = joy_eject & ~joy_prev[22];       // Eject press   -> Main
wire volup_edge = joy_volup & ~joy_prev[23];       // Vol Up press  -> Main
wire voldn_edge = joy_voldn & ~joy_prev[24];       // Vol Down press-> Main

// ---------------------------------------------------------------------------
// core -> Main REQUESTS (Eject, Volume) on the CMD_AF telemetry word
// ---------------------------------------------------------------------------
// These three buttons ask the HPS to do something the core cannot: Main owns
// the mount slot, the optical drive, and sys_top's vol_att (one attenuator for
// I2S, the analog DAC and S/PDIF together -- which is why volume is NOT a
// second gain stage in fabric; see docs/dvd_nav.md).
//
// ⚠ Main POLLS this word, so a level would be re-read as a fresh request every
// poll. Eject is a toggle Main edge-detects; the volume requests are wrapping
// counters so Main applies the DIFFERENCE since its last poll -- a burst of
// presses between polls still yields the right number of steps.
// ⚠ reset_n, not pipe_rst_n: a request must survive the flush its own action
// causes. Main compares against the value it last saw, and its own state is
// re-initialised when the core reloads, so a reset here is not a lost press.
always @(posedge clk_sys or negedge reset_n) begin
    if (!reset_n) begin
        rq_eject_tgl <= 1'b0;
        rq_volup_seq <= 4'd0;
        rq_voldn_seq <= 4'd0;
    end else begin
        if (eject_edge && media_seen) rq_eject_tgl <= ~rq_eject_tgl;
        if (volup_edge)               rq_volup_seq <= rq_volup_seq + 4'd1;
        if (voldn_edge)               rq_voldn_seq <= rq_voldn_seq + 4'd1;
    end
end
// D-pad edges (bits 3:0 = up/down/left/right): BUTTON NAV in a menu / in-title
// HLI with armed buttons (Phase 3). The HOLD-to-seek scrub is on the dedicated
// Fast Fwd/Rewind buttons, so the D-pad never fights game direction input.
// With O[45] "D-Pad Seek" On (default Off), the same edges ALSO feed
// dvd/dpad_seek.sv for VLC-style fixed-time jumps -- but only where the nav
// layer has NOT claimed them (see the menu_nav / in_title_menu gates below),
// so the no-conflict property above is preserved by construction.
wire up_edge    = joy_eff[3] & ~joy_prev[3];
wire dn_edge    = joy_eff[2] & ~joy_prev[2];
wire lf_edge    = joy_eff[1] & ~joy_prev[1];
wire rt_edge    = joy_eff[0] & ~joy_prev[0];

// nav_pci interface (Phase 3)
wire        hl_btns_armed;
wire        hl_btns_pend;           // an HLI with buttons parsed, not yet promoted
// STC display-coherence latch for nav_pci's scheduled promotion path: 1 when the
// most recent load/seek/jump FLUSHED the decoder (keep_vbuf=0 — STC anchor and
// display reset together). A keep_vbuf menu->menu hop clears it (the re-anchored
// STC leads the still-playing display); nav_pci then requires a still park before
// trusting scheduled crossings. keep_vbuf is registered by the reader in the same
// cycle as the ack (the seek_flush_now precedent).
reg hl_stc_fresh = 1'b1;
always @(posedge clk_sys) begin
    // ⚠⚠ RESTORED 2026-09-07. Tying this to 1 made nav_pci's `stc_trusted` always
    // true, and the RTL's own comment in dvd/nav_pci.sv had already recorded what
    // that costs: a stale per-VOBU ss=0 DISARM is then perpetually "due", and
    // because off_due OUTRANKS nxt_due in the apply block it clears arms and
    // starves pending promotions. That is the reported "no highlight, and no
    // highlight targets present". The clock being display-coherent is necessary
    // for trusting it, not sufficient: an HLI's s_ptm belongs to the timeline the
    // NAV pack was parsed on, and a keep_vbuf hop crosses timelines without a
    // flush, so a comparison against it carries no timing information either way.
    if (seek_ack || jump_ack) hl_stc_fresh <= ~keep_vbuf;
end
wire [63:0] hl_btn_cmd;
wire        hl_btn_cmd_valid;
wire [5:0]  hl_btn_sel;
wire [5:0]  hl_btn_ns;              // # buttons in the committed HLI (nav_pci)
wire        hl_menu_seen;           // EARLY: a multi-button in-title menu HLI parsed (pre-promote)
reg         nav_up_p, nav_dn_p, nav_lf_p, nav_rt_p, nav_act_p;
wire        menu_nav = menus_on && menu_active && hl_btns_armed;

// IN-TITLE PCI/HLI BUTTON (e.g. Matrix "Follow the White Rabbit" icon): nav_pci
// arms an HLI while a TITLE plays (not a disc menu). The button-graphic
// subpicture must then be routed + decoded + highlight-recoloured just like a
// menu button. ⚠ It is NOT a display-ON routing term (issue #178): a button
// graphic is a FORCED (FSTA_DSP) unit, so with subtitles off the forced route
// (fs_route) carries it, and the user's stream is never shown in full just
// because a button is armed. menus_on is required (the nav layer
// / PCI forwarding is O[1]-gated) and menu_active must be OFF (this is the title,
// not a menu). hl_btns_armed only asserts on VOBUs that actually carry HLI, so
// normal titles (no in-title button) are unaffected.
wire        in_title_hli = menus_on && !menu_active && hl_btns_armed && !raw_mode_w;   // a VCD list's box and an SVCD subtitle's highlight are no buttons

// IN-TITLE MULTI-BUTTON MENU (DVD-game discs, e.g. Scene It). Unlike the white
// rabbit (a lone auto-selected button riding a movie), these are full menus
// authored in the TITLE domain: the main game menu (VTS3 Title6/PGCN18, 6 btns),
// ring-select / timer / yes-no / submenus - all in-title HLI with MULTIPLE
// buttons + a u/d/l/r link graph, dispatched by SetGPRM+LinkTailPGC in POST.
// (Decoded with tools/bin/trace_nav; see the scene-it-in-title-hli-menus note.)
// btn_ns > 1 distinguishes a game MENU (walk the buttons with the D-pad, Select
// activates) from the single-button white rabbit (D-pad stays seek-scrub). This
// gates: (a) feeding the D-pad into nav_pci below, and (b) suppressing the
// scrub/chapter/pause transport so left/right walks buttons instead of seeking.
wire        in_title_menu = in_title_hli && (hl_btn_ns > 6'd1);

// EARLY gate for the in-title menu's highlight SUBPICTURE. The subpicture (on
// substream 0x20) arrives a few sectors AFTER the NAV pack in the SAME VOBU, but
// `in_title_menu` above only asserts once nav_pci PROMOTES the HLI (STC / ~1 s
// video-live fallback) — long after that subpicture has already streamed past
// ps_demux, so it would be discarded and the highlight never renders. `hl_menu_seen`
// asserts the moment the PCI is parsed (pre-promote), so the subpicture gate opens
// in time. Menu-domain menus don't need this (their gate follows menu_active); the
// white rabbit doesn't either (its SetSTN opens the gate in the PGC pre-command).
wire        sp_menu_early = menus_on && !menu_active && hl_menu_seen;

// ---- FRAME STEP (B18) domain ---------------------------------------------
// ONE predicate, read by BOTH halves of the gesture. The press that PAUSES and
// the press that STEPS must agree about where frame step is legal: if they could
// disagree, the button would pause a title it can never step -- a dead-end pause
// the user has to undo with B1.
//   cell_ready   : a DVD title cell is streaming. This is the step arm's shipped
//                  scope; widening frame step to a flat .mpg/VCD (lin_seek_ok_w)
//                  is a separate change and must widen BOTH halves at once, or a
//                  flat file pauses and never steps.
//   !menu_active : a menu-domain PGC is not a thing to step.
//   !hold_freeze : ⚠ a HELD FF/REW scrub already owns the freeze, and
//                  resample_addrgen.v:451,458 gate ofv_paced AND ofv_pickup on
//                  ~hold_freeze UNCONDITIONALLY (step_arm does NOT bypass it), so
//                  a step press during a scrub can advance nothing. Without this
//                  term it would instead SET pause_q, and a scrub's release is a
//                  seek_ack, not a jump_ack -- nothing in the chain below clears
//                  it. The disc would land on the scrub target PAUSED: a stuck
//                  pause the user never asked for.
// ⚠ !in_title_menu is deliberately NOT here. B1 already pauses inside an
// in-title game menu (pause_edge carries no such guard), so excluding it would
// make frame step stricter than the pause button for no measured reason, and
// would narrow a step arm that was HW-confirmed on 2026-09-13.
wire step_ok = cell_ready && !menu_active && !hold_freeze;

// THIS PRESS STARTS A FRAME-STEP PAUSE. Factored out because TWO things must agree on
// it: the pause_q arm below and the `step_paused` latch that tells the overlays this
// pause was not asked for by B1. An inline copy in each would be free to drift.
wire step_pause_go = step_edge && !pause_q && !stopped_w && step_ok;

// USER STILL OFF (UOP18, the mandatory user operation; docs/dvd_nav.md "Still off").
// Play/Pause or Select on a still that offers NO buttons ends it: the reader runs
// what its timer would have run (next cell, cell command, or PGC end + POST).
// Keys chosen by the user, 2026-10-05, after VLC 2026 (play and activate both skip a
// button-less still) and Kodi (Select/Next skip a still with no buttons).
//   * still_active: the reader is PARKED in S_STILL. A menu transition is a playing
//     cell, never S_STILL, so this is not the window check_select_noop.py guards.
//   * !hl_btns_armed && !hl_btns_pend: no button on screen AND none on the way. At a
//     still's entry the menu's HLI is usually still pending until menu_settled
//     promotes it; a press in that window must not skip the menu it belongs to.
//   * menus_on: the reader's own gate (still_act) needs the VM anyway.
//   * !stopped_w: while STOPPED, Pause means Play and belongs to stop_ctl.
// The reader ignores the pulse on a hold with no continuation (still_act = 0).
// ⚠ It PREEMPTS the pause toggle below (and clears a pause): the press is Play.
// Left to toggle as well, a STILL_NEXT exit (which raises no jump_ack) would land the
// next cell PAUSED -- the stuck-pause class the chain's own comments warn about.
// Gated by tools/check_still_off_wiring.py.
wire still_off_ok = menus_on && still_active && !hl_btns_armed && !hl_btns_pend &&
                    !stopped_w;
wire still_off_go = still_off_ok && (pause_edge || sel_edge);
reg  still_off_p  = 1'b0;

// ---- gamepad decode (Phase 4: keys go to the DVD-VM; only the title
// transport and the Phase-3 button-nav pulses stay here) -------------------
always @(posedge clk_sys or negedge reset_n) begin
    if (!reset_n) begin
        joy_prev     <= 32'd0;
        pause_q      <= 1'b0;
        seek_pulse   <= 1'b0;
        seek_cell    <= 8'd0;
        chap_pulse   <= 1'b0;
        chap_dir     <= 1'b0;
        chap_mag     <= 5'd1;
        chap_net     <= 6'sd0;
        chap_timer   <= 6'd0;
        angle_pulse  <= 1'b0;
        nav_up_p     <= 1'b0;
        nav_dn_p     <= 1'b0;
        nav_lf_p     <= 1'b0;
        nav_rt_p     <= 1'b0;
        nav_act_p    <= 1'b0;
        key_menu_p   <= 1'b0;
        key_title_p  <= 1'b0;
        key_return_p <= 1'b0;
        still_off_p  <= 1'b0;
    end else begin
        joy_prev     <= joy_eff;
        still_off_p  <= still_off_go;     // one-cycle: the edges it reads are pulses
        seek_pulse   <= 1'b0;             // default: one-cycle pulses
        chap_pulse   <= 1'b0;
        angle_pulse  <= 1'b0;
        nav_up_p     <= 1'b0;
        nav_dn_p     <= 1'b0;
        nav_lf_p     <= 1'b0;
        nav_rt_p     <= 1'b0;
        nav_act_p    <= 1'b0;
        key_menu_p   <= 1'b0;
        key_title_p  <= 1'b0;
        key_return_p <= 1'b0;
        key_cmenu_p  <= 1'b0;

        // FRAME STEP (B18): only meaningful while the picture is held, and it
        // must NOT clear pause -- the whole point is to land stopped on the next
        // frame. Placed before the pause_q chain so it cannot be mistaken for
        // one of the resume conditions below.
        // ⚠ The FIRST press on a PLAYING title never gets here: it PAUSES (the
        // last arm of the chain below). pause_q still reads 0 on that cycle --
        // that arm's assignment is non-blocking -- so this guard is correctly
        // false and one press can never both pause and arm a step. That split is
        // the design, not a limitation: while the title is live an ordinary
        // pickup happens every frame, and pause_dec is 2 CDC flops deep where
        // step_dec needs 3, so an arm raised on the pausing press would be eaten
        // by a pickup that was going to happen anyway -- one press would advance
        // one frame or two depending only on raster phase.
        if (step_edge && (pause_q || stopped_w) && step_ok)
            step_tgl <= ~step_tgl;

        if (start_streaming)      pause_q <= 1'b0;   // fresh load clears pause
        // USER STILL OFF owns this press (see still_off_go): end the still AND
        // resume, never toggle -- the press means Play here.
        else if (still_off_go)    pause_q <= 1'b0;
        // ⚠ gated on ~stopped_w: while STOPPED the Pause button means PLAY and
        // belongs to stop_ctl, which clears `stopped`. Toggling pause_q here as
        // well would leave the disc paused the instant the stop is released.
        else if (pause_edge && !stopped_w) pause_q <= ~pause_q;
        // a title-mode Fast Fwd/Rewind time scrub resumes playback (the scrub FSM
        // below issues the actual seek_rbn)
        // A KEYBOARD Fast Fwd/Rewind press must resume too, and it needs its own
        // term: kbd_joy[14:13] are masked out of joy_eff (so ff_edge/rew_edge
        // never see them) and the D-pad clause below is gated on O[45], which a
        // dedicated seek key is deliberately NOT.
        else if ((cell_ready || lin_seek_ok_w) && !menu_active && !in_title_menu &&
                 (ff_edge || rew_edge || kbd_ff_jump || kbd_rew_jump ||
                  trick_seek_pulse)) pause_q <= 1'b0;   // trick play's entry/exit too
        // a D-pad fixed-time seek likewise resumes playback (dvd/dpad_seek.sv
        // issues the jump when the coalesce window closes)
        else if (dpad_seek_en && (cell_ready || lin_seek_ok_w) && !menu_active &&
                 !in_title_menu && !menu_nav &&
                 (up_edge || dn_edge || lf_edge || rt_edge)) pause_q <= 1'b0;
        // FRAME STEP AS A PAUSE ROUTE. A step press while the picture is LIVE
        // pauses; the next press steps (the arm above). That is what a set-top
        // player and VLC do, and before this the button was simply DEAD during
        // playback -- the guard above swallowed it unless you already knew to
        // press B1 first.
        // ⚠ LAST in the chain, deliberately. This arm can only ever SET pause, so
        // at the bottom it cannot mask a RESUME. Coincident edges are real (an IR
        // remote sends ~9 taps a second; gamepad, keyboard and CEC are all live at
        // once) and the two failure costs are not symmetric: a swallowed step
        // press costs one more press, a swallowed resume is a stuck pause. Note
        // that step_ok's ~hold_freeze does NOT cover the FF/REW arm above -- on
        // the ff_edge cycle hold_freeze has not risen yet -- so the PRIORITY is
        // what covers it. start_streaming and jump_ack still win too.
        // ⚠ !stopped_w is load-bearing, not tidiness: while STOPPED the step arm
        // above owns the press, and a pause_q left set under a stop survives the
        // PLAY that clears the stop (`pause_edge && !stopped_w` cannot fire on
        // that cycle) -- the disc would resume PAUSED. Same trap the pause
        // toggle's own ~stopped_w gate documents.
        else if (step_pause_go) pause_q <= 1'b1;
        // any VM jump / menu key resumes playback (a paused governor would
        // freeze the menu the VM is jumping to)
        if (jump_ack || it_start_w) pause_q <= 1'b0;   // and a VCD's next play item
        // A VCD pauses itself (Auto Pause): the firmware's level, by its edges, so that the
        // viewer's own Play in between ends it like any pause.
        else if (vcd_pause_w ^ vcd_pause_q) pause_q <= vcd_pause_w;
        vcd_pause_q <= vcd_pause_w;

        // BUTTON NAV (Phase 3): with a menu up and an armed HLI, the D-pad
        // walks the disc's button link graph and Select activates (the
        // activated command now EXECUTES in dvd_vm - no micro-bridge). This
        // covers both a menu-domain menu (menu_nav) and an IN-TITLE multi-button
        // game menu (in_title_menu, e.g. Scene It's Title6/ring-select screens),
        // which are identical from the nav layer's view - the only difference is
        // the domain the walk happens in.
        if (menu_nav || in_title_menu) begin
            nav_up_p  <= up_edge;
            nav_dn_p  <= dn_edge;
            nav_lf_p  <= lf_edge;
            nav_rt_p  <= rt_edge;
            nav_act_p <= sel_edge;
        end

        // IN-TITLE SINGLE BUTTON activation (white rabbit): while a TITLE plays
        // with a LONE armed in-title HLI, Select activates the (forced-selected,
        // fosl=1) button. The D-pad is NOT hijacked here - it stays chapter-skip /
        // time-scrub in a title; the rabbit is a single auto-selected button, so
        // only activation is needed. (Multi-button in-title menus take the D-pad
        // walk above instead.) nav_pci -> hl_btn_cmd -> dvd_vm runs the commands.
        else if (in_title_hli && sel_edge)
            nav_act_p <= 1'b1;

        // Menu key -> the VM (CallSS VTSM Root from a title / LinkRSM from a
        // menu).
        //
        // ★ SELECT WITH NO BUTTONS ARMED IS A STRICT NO-OP, and the absence of a
        // `key_resume_p` driver here is the whole fix - do not re-add one. Until
        // 2026-09-17 this block ALSO read
        //     if (menus_on && menu_active && sel_edge && !hl_btns_armed)
        //         key_resume_p <= 1'b1;
        // i.e. it RE-INTERPRETED the press as Resume. A menu TRANSITION is exactly
        // that window (every cell seek / VM jump pulses load_flush -> pipe_rst_n ->
        // nav_pci disarms, and a transition cell's NAV packs carry hli_ss=0 so
        // nothing re-arms for the length of the clip), and dvd_vm's ev_resume was
        // the one user event NOT invalidated by a PGC load - so the press outlived
        // the transition and LinkRSM'd out of the menu that had just arrived.
        // Reported as "hit Select during a transition and it kicks me back to the
        // boot chain" (T2 Mission Profiles, Scooby-Doo 2 menus), and it did: the
        // Menu key used to skip the boot logos latches rsm_* at the FP title.
        //
        // Deleting it lost NOTHING: ev_resume's condition and all 14 of its body
        // assignments were character-for-character identical to ev_menu case (a),
        // so B5 (Menu) already does everything B4 could do here - and a real
        // player's Enter with nothing highlighted is a no-op, which is what the
        // manual has always documented. Gated by tools/check_select_noop.py.
        if (menus_on && menu_edge)
            key_menu_p <= 1'b1;
        // B12 Title = the real-remote "Top Menu" key -> VMGM Title menu.
        // ★ A STRICT NO-OP ON A DISC WITH NO TITLE MENU (audit 10b): the key is
        // dropped here, before the VM sees it, unless the reader's mount probe found
        // a VMGM entry-2 PGC. libdvdnav's vm_jump_menu returns without jumping when
        // set_MENU finds no entry (and the book, 3rd ed. p. 9-26: the transition "is
        // not actually executed"). It cannot be left to the jump: the reader's scan
        // used to miss and fall back to VMGM PGC 1, the boot chain on 84 of the 88
        // library discs with no entry 2, so Title replayed the opening logos -- and
        // any jump flushes the stream before its IFO walk can see the miss. Dropping
        // it here also skips TITLE_RSM, so no resume point or Menu toggle is armed.
        // Gated by tools/check_title_key_wiring.py.
        if (menus_on && title_edge && vmgm_title_ok_w)
            key_title_p <= 1'b1;
        // B13 Return = GoUp (the loaded PGC's authored goup_pgcn; no-op
        // without one - the VM does the check).
        if (menus_on && ret_edge)
            key_return_p <= 1'b1;

        // CHAPTER MENU (B16): the disc's own scene-selection page. Gated on
        // menus_on like every other menu key -- with Disc Menus off the core
        // never enters the menu domain at all. 58% of discs author no chapter
        // menu, so the VM's fallback chain (ending in a no-op) is the ordinary
        // outcome here, not a failure.
        if (menus_on && cmenu_edge)
            key_cmenu_p <= 1'b1;

        // CHAPTER skip (TITLE only, B2/B3 - in a menu the D-pad walks buttons):
        // the reader resolves program_map -> entry cell -> cell-seek in fabric and
        // no-ops at the ends. Presses are DEBOUNCED: each B2/B3 edge adjusts a signed
        // net accumulator (+next / -prev, saturating) and (re)arms a ~500 ms timer;
        // only when the window elapses with no further press does emu fire ONE
        // chap_pulse carrying the net direction + magnitude. This lets a rapid
        // multi-press seek straight to the destination chapter instead of scrubbing
        // through each one. (D-pad L/R = time scrub, handled by the scrub FSM below.)
        if (start_streaming) begin
            chap_net   <= 6'sd0;
            chap_timer <= 6'd0;
        end else if ((cell_ready || toc_nav_on) && !menu_active && !in_title_menu &&
                     (chnext_edge || chprev_edge)) begin
            // register the press (next wins if both edges land the same cycle) and
            // (re)start the debounce window.
            if (chnext_edge) begin
                if (chap_net < 6'sd31) chap_net <= chap_net + 6'sd1;
            end else begin
                if (chap_net > -6'sd31) chap_net <= chap_net - 6'sd1;
            end
            chap_timer <= CHAP_DEBOUNCE;
            pause_q    <= 1'b0;                       // chapter skip resumes playback
        end else if (tick10 && chap_timer != 6'd0) begin
            chap_timer <= chap_timer - 6'd1;
            if (chap_timer == 6'd1 && chap_net != 6'sd0) begin
                // window closed with a pending move -> fire the burst.
                chap_pulse <= 1'b1;
                chap_dir   <= (chap_net > 6'sd0);
                chap_mag   <= chap_net_abs[4:0];
                chap_net   <= 6'sd0;
                pause_q    <= 1'b0;
            end else if (chap_timer == 6'd1) begin
                chap_net   <= 6'sd0;                  // net cancelled out (equal +/-)
            end
        end

        // ANGLE cycle (Phase 9, TITLE only - B6): the reader advances cur_angle
        // 1..angle_count and switches at the next ILVU boundary (seamless, no
        // flush). A no-op outside a multi-angle block (angle_count < 2).
        if (cell_ready && !menu_active && !in_title_menu && angle_edge)
            angle_pulse <= 1'b1;
    end
end

// -------------------------------------------------------------------------
// SPRM3 (AGLN) WRITE-BACK. A B6 press changes what plays; the VM register must
// follow, because the disc READS IT BACK -- CASTLE_IN_THE_SKY's VTSM PGCs
// 19/20/21/24 all execute "g[14] = AGLN" and its feature PGC re-applies g[14]
// on every entry, so a stale SPRM3 would quietly undo the user's choice at the
// next title start. libdvdnav keeps AGL_REG the single source of truth for
// exactly this reason.
// The reader owns cur_angle (it alone knows angle_count and the wrap), so the
// write-back is taken from the reader's OUTPUT one cycle after the pulse,
// never from a value predicted here -- predicting it would need a second copy
// of the wrap rule, which is the "bench that agrees with a copy of the thing"
// failure in register form.
reg        angle_pulse_q;
reg        ast_wb, spst_wb;                  // Audio / Subtitle write-back (below sub_on_eff)
reg  [7:0] ast_wb_val, spst_wb_val;
reg        angle_wb;
reg  [3:0] angle_wb_val;
always @(posedge clk_sys or negedge reset_n) begin
    if (!reset_n) begin
        angle_pulse_q <= 1'b0; angle_wb <= 1'b0; angle_wb_val <= 4'd1;
    end else begin
        angle_pulse_q <= angle_pulse;
        angle_wb      <= 1'b0;
        // one cycle after the reader consumed the pulse, cur_angle has settled
        if (angle_pulse_q && !angle_pulse) begin
            angle_wb     <= 1'b1;
            angle_wb_val <= cur_angle;
        end
    end
end

// =========================================================================
// NUMPAD MENU INPUT (2026-07-27): keyboard number keys select+activate a menu
// button by number - the DVD-remote "digit" shortcut. ps2_key = {toggle, pressed,
// extended, scancode[7:0]} (MiSTer framework, clk_sys domain; bit 10 toggles on
// every new key event). With a menu HLI armed, a digit PRESS forces nav_pci's
// selection to that button AND activates it (num_sel/num_btn -> auto_pend), so
// chapter menus and hidden auto-action easter-egg buttons (e.g. T2 82997) work
// with one keypress each. Both the numeric keypad and the top-row digits are
// accepted (PS/2 set 2, non-extended). 0 -> button 10 (DVD remote convention).
// See docs/dvd_nav.md "Numpad input" and roadmap "numeric button entry".
// =========================================================================
reg        num_sel_p;
reg  [5:0] num_btn_r;
reg        ps2_tgl_p;

// scancode -> digit 0..9 (ps2_dv=valid). Non-extended keys only (ps2_key[8]==0):
// numpad Enter / '/' are E0-extended and won't false-match here.
reg  [3:0] ps2_digit;
reg        ps2_dv;
always @(*) begin
    ps2_digit = 4'd0;
    ps2_dv    = 1'b0;
    if (!ps2_key[8]) begin
        case (ps2_key[7:0])
        // top-row number keys
        8'h45: begin ps2_digit = 4'd0; ps2_dv = 1'b1; end
        8'h16: begin ps2_digit = 4'd1; ps2_dv = 1'b1; end
        8'h1E: begin ps2_digit = 4'd2; ps2_dv = 1'b1; end
        8'h26: begin ps2_digit = 4'd3; ps2_dv = 1'b1; end
        8'h25: begin ps2_digit = 4'd4; ps2_dv = 1'b1; end
        8'h2E: begin ps2_digit = 4'd5; ps2_dv = 1'b1; end
        8'h36: begin ps2_digit = 4'd6; ps2_dv = 1'b1; end
        8'h3D: begin ps2_digit = 4'd7; ps2_dv = 1'b1; end
        8'h3E: begin ps2_digit = 4'd8; ps2_dv = 1'b1; end
        8'h46: begin ps2_digit = 4'd9; ps2_dv = 1'b1; end
        // numeric keypad
        8'h70: begin ps2_digit = 4'd0; ps2_dv = 1'b1; end
        8'h69: begin ps2_digit = 4'd1; ps2_dv = 1'b1; end
        8'h72: begin ps2_digit = 4'd2; ps2_dv = 1'b1; end
        8'h7A: begin ps2_digit = 4'd3; ps2_dv = 1'b1; end
        8'h6B: begin ps2_digit = 4'd4; ps2_dv = 1'b1; end
        8'h73: begin ps2_digit = 4'd5; ps2_dv = 1'b1; end
        8'h74: begin ps2_digit = 4'd6; ps2_dv = 1'b1; end
        8'h6C: begin ps2_digit = 4'd7; ps2_dv = 1'b1; end
        8'h75: begin ps2_digit = 4'd8; ps2_dv = 1'b1; end
        8'h7D: begin ps2_digit = 4'd9; ps2_dv = 1'b1; end
        default: ;
        endcase
    end
end

// Numpad entry is live only when a menu HLI is armed (menu-domain menu OR in-title
// HLI menu - both set hl_btns_armed). Out-of-range button numbers are dropped by
// nav_pci, so no menu-side range gate is needed here.
wire num_input_en = menus_on && hl_btns_armed && !raw_mode_w;

always @(posedge clk_sys or negedge reset_n) begin
    if (!reset_n) begin
        ps2_tgl_p <= 1'b0;
        num_sel_p <= 1'b0;
        num_btn_r <= 6'd0;
    end else begin
        num_sel_p <= 1'b0;                    // default: one-cycle pulse
        ps2_tgl_p <= ps2_key[10];
        // new key event (toggle flipped) + key PRESSED + a digit + a menu armed
        if ((ps2_key[10] ^ ps2_tgl_p) && ps2_key[9] && ps2_dv && num_input_en) begin
            num_sel_p <= 1'b1;
            num_btn_r <= (ps2_digit == 4'd0) ? 6'd10 : {2'd0, ps2_digit};
        end
    end
end

// VCD / SVCD MENU KEYS (docs/vcd_svcd.md): a White Book disc's menus run in the firmware
// (dvd/fw/pbc.h), which reads the last key as a mailbox, IN_VCD: a code and a press count. The
// codes are pbc.h's K_*. Next and Prev are not here: they reach it as EV_TOC_SKIP, debounced.
reg  [4:0] vcd_key;
reg  [3:0] vcd_seq;
wire       vcd_digit = (ps2_key[10] ^ ps2_tgl_p) && ps2_key[9] && ps2_dv;
always @(posedge clk_sys or negedge reset_n) begin
    if (!reset_n) begin
        vcd_key <= 5'd0;
        vcd_seq <= 4'd0;
    end else if (vcd_digit | up_edge | dn_edge | lf_edge | rt_edge | sel_edge | ret_edge | menu_edge | title_edge) begin
        vcd_seq <= vcd_seq + 4'd1;
        vcd_key <= vcd_digit ? {1'b0, ps2_digit} : sel_edge ? 5'd14 : ret_edge ? 5'd17 : menu_edge ? 5'd18 :
                   title_edge ? 5'd19 : up_edge ? 5'd10 : dn_edge ? 5'd11 : lf_edge ? 5'd12 : 5'd13;
    end
end

// =========================================================================
// Phase 8a - HOLD-to-seek, SEEK-ON-RELEASE with a position indicator (scrub_ctrl)
// =========================================================================
// Fast Fwd/Rewind (dedicated buttons B10/B11) in a playing title = HOLD to choose
// a seek target, release to jump. Seeking is deliberately OFF the D-pad so left/
// right stay pure navigation and never fight a game expecting directional input.
// While held the video simply PAUSES (a plain, proven freeze via hold_freeze
// -> pause_gov/pause_aud) and an internal target offset ACCELERATES the longer
// it's held (sector step grows by tier). On release, scrub_ctrl issues ONE raw-RBN
// seek (the known-good single-seek path).
// ★ Why not a live still-scan: HW rounds 1-2 proved the decoder (built for
// continuous playback, ~1-2 MB VBUF + watchdog) can't cleanly flush+re-lock+show
// a still fast enough -- it went mostly black, played in the gaps, and the
// un-frozen re-lock window tripped the watchdog (720x179 resync). Seek-on-release
// does exactly ONE flush/re-lock, on release, so it's robust.
// The `bar_*` outputs (playhead + target position) feed a Phase-11 on-screen
// position bar (deferred, not built yet) so the user can see where they're going;
// the seek action itself needs no overlay. Chapter B2/B3 and menu D-pad nav are
// handled elsewhere; scrub_ctrl only runs while `in_title`.
// nav_dsi fwda/bwda seek-table read port. Driven by dvd/dpad_seek.sv (O[45]).
// ⚠ This port was tied to 0 until 2026-08-27, which let Quartus dead-strip the
// whole dsi_tbl RAM and its byte-walker write branches (the fit report showed
// nav_dsi at 16 ALMs / 0 memory bits). Wiring it up RESURRECTS that logic --
// expect nav_dsi to grow by ~1 M10K and ~100 ALMs, and check the map report.
wire [5:0]  dsi_tbl_raddr;
wire [31:0] dsi_tbl_rdata;

// Seek-on-release: holding D-pad L/R pauses the video and accumulates an
// accelerating target offset; releasing issues ONE raw-RBN seek. hold_freeze
// pauses while held. Title RBN span comes from the reader. The bar_* outputs
// (playhead + target position) are computed for the Phase-11 on-screen position
// bar and left UNWIRED for now (the seek action itself needs no overlay).
// hold_freeze is declared with stopped_w far above -- the transport block's
// frame-step guard reads it ~250 lines before this instance.
wire        dpad_pend, dpad_pend_dir, dpad_pend_evt, dpad_pend_fail;
wire        dpad_jump_fire, dpad_jump_dir;
wire [31:0] dpad_jump_base, dpad_jump_off;
// TIME seek (Phase 8b reopened, issue #127): a fired D-pad gesture carries its
// exact target time -- seek_time's live +/- request -- to the reader, which
// resolves it through the disc's VTS time map (dvd_iso_reader S_TMAP) and keeps
// dpad_seek's DSI-table sector as the fallback. Declared here, ahead of the reader
// instance: emu.sv has no `default_nettype none` (a forward reference would become
// a 1-bit implicit net). Driven beside the HUD preview mux below.
reg         dpad_tm_v;              // the next scrub_ctrl seek is this gesture's
reg  [16:0] dpad_tm_s;              // ...target, PGC-relative seconds
reg         dpad_hold;              // show the fired gesture's own answer (linger)
reg         dpad_bar_seen;
wire        tmap_used_w, tmap_fell_w;   // the reader: the last time seek used / skipped the map
// the reader's IFO header gate (audit 8): sticky per mount, clk_sys levels -> word 14
wire        ifo_bup_vmg_w, ifo_bup_vts_w, ifo_nogood_w;
// ...and a HELD scrub's time (dvd/scrub_ctrl.sv): the preview, and on release in
// a DVD title the time the reader seeks to (seek_rbn stays its fallback).
wire        scrub_tm_req;           // pulses WITH scrub_seek_pulse
wire [15:0] fw_pulse;               // fw_io_inst PULSE (NPULSE wide): {sub step, aud step, ab evt, ab fire, trick tailend, go, exit, enter,
                                    //  toc fire_end, toc fire, dpad fail, evt, fire, jump ack, tm_req, seek}
wire        fw_jump_ack = fw_pulse[2];
wire [16:0] scrub_tgt_secs;
// A-B repeat shares scrub_ctrl's ONE jump port with the D-pad fixed-time seek.
// Both are the player firmware now (dvd/fw/ab.h, dvd/fw/dpad.h) and share ONE set
// of jump words (OUT_DPAD_BASE/OFF, OUT_DPAD [14] = direction): the firmware writes
// A-B's loop-back when both fire in a pass, as this mux's A-B priority did (its jump
// is AUTOMATIC, the D-pad's a press the user can repeat), and its direction 0.
wire        ab_jump_fire;                // fw_pulse[12], PULSE_AB_FIRE
wire        ab_evt_w;                    // fw_pulse[13], PULSE_AB_EVT
// Audio-CD track skip is the THIRD producer on this port (declared here so the
// mux can see it; DRIVEN by toc_store's output stage, instantiated further down,
// from the firmware's resolver, dvd/fw/toc.h -- emu has no bench and "where does a
// track skip land" is exactly what a testbench answers best). It takes priority,
// but only defensively: on a CD the other two cannot fire at all -- A-B is
// gated on cell_ready, which a CD never asserts, and dpad_seek needs either a
// DSI or a measured linear rate.
// ⚠ jump_dir is 1 = FORWARD (dvd/scrub_ctrl.sv:174, applied as base +/- off).
// With off = 0 the direction cannot move the landing, so 1 is a safe constant --
// but it is written as the consumer's convention, not guessed, because getting
// that bit backwards is exactly what shipped broken in A-B repeat.
wire        cdda_jump_fire;
wire [31:0] cdda_jump_base;
wire        jmp_fire = cdda_jump_fire | ab_jump_fire | dpad_jump_fire;
wire        jmp_dir  = cdda_jump_fire ? 1'b1           : dpad_jump_dir;
wire [31:0] jmp_base = cdda_jump_fire ? cdda_jump_base : dpad_jump_base;
wire [31:0] jmp_off  = cdda_jump_fire ? 32'd0          : dpad_jump_off;
wire        bar_active_w;                          // Phase 11: seek-bar visible
wire [31:0] bar_base_rbn_w, bar_tgt_rbn_w;         // Phase 11: bar fill + cursor
wire [31:0] title_first_rbn_w, title_last_rbn_w;
wire [31:0] title_start_rbn_w, title_end_rbn_w;   // PROGRAM ends (2f)
// LINEAR playback (raw VCD/SVCD .bin, flat .mpg/.VOB) -- i.e. everything the
// DVD cell layer does not own. dvd/mode_realign.sv wants the same predicate, so
// it is named once here rather than spelled out at each use.
wire        lin_mode_w = lin_seek_ok_w && !cell_ready;
wire [23:0] lin_blk10_w;                           // blocks per 10 s of file
wire        lin_blk10_ok_w;
wire [16:0] lin_total_secs_w;                      // (cur/prev secs: inside the firmware)
// =========================================================================
// AUDIO-CD TRACKS — dvd/toc_store.sv + dvd/fw/toc.h (was dvd/cdda_toc.sv)
// =========================================================================
// A physical CD arrives as one giant WAV, which is what makes it play at all
// (the reader needs no CD mode) and is also why the core cannot see where one
// track ends. The Main sends the boundaries over the ioctl-download channel and
// this turns lin_blk back into "track 7 of 12".
// ★ The walk and the skip resolver are the player firmware's now (dvd/fw/toc.h,
// docs/firmware_model.md 4b "Sixth module"); dvd/cdda_toc.sv is the bench oracle
// (bench/dvd/run_fw_toc.sh). What stays here is the store: the ioctl capture, the
// 1024-entry RAM and its commit checks, read by the firmware through a window. The
// firmware's words come back THROUGH the store's output stage, which masks them until
// the firmware has published for the current table (the echoed generation) and takes a
// skip's target from the RAM: the ports below are cdda_toc's, with cdda_toc's meaning.
// cur_start/cur_end are the CURRENT RECORDING's bounds (a CD track; a DVD-VR
// recording, whose chapter marks are skip stops INSIDE it).
wire [31:0] cdda_cur_start_w, cdda_cur_end_w;
// cdda_jump_fire / cdda_jump_base are declared UP with the jump mux (the mux
// reads them before this point), so they are not re-declared here.

toc_store toc_store_inst (
    .clk            (clk_sys),
    .rst_n          (reset_n),
    .ioctl_download (ioctl_download),
    .ioctl_wr       (ioctl_wr),
    .ioctl_addr     (ioctl_addr),
    .ioctl_dout     (ioctl_dout),
    .ioctl_index    (ioctl_index),
    .fw_w           (rd_toc_w && !rd_toc_wk[2]),   // the firmware's table: a DVD-VR image
    .fw_wk          (rd_toc_wk[1:0]),              // (docs/firmware_model.md 4q)
    .fw_wdata       (fw_rw_wdata),
    .mount          (start_streaming),   // a table belongs to ONE disc
    .toc_valid      (cdda_toc_valid_w),
    .from_main      (toc_main_w),
    .kind           (toc_kind_w),
    .nav_on         (toc_nav_w),
    .n_ent          (toc_n_ent_w),
    .total_blk      (toc_total_w),
    .gen            (toc_gen_w),
    .txt_valid      (toc_txt_v),
    .txt_gen        (toc_txt_gen),
    .raddr          (toc_raddr),
    .rdata          (toc_rdata_w),
    .fw_start       (toc_fw_start),
    .fw_end         (toc_fw_end),
    .fw_trk         (toc_fw_trk),
    .fw_echo        (toc_echo),
    .fw_fire        (toc_fw_fire),
    .fw_fire_end    (toc_fw_fire_end),
    .fresh          (),
    .n_tracks       (cdda_ntracks_w),
    .cur_track      (cdda_curtrk_w),
    .cur_start      (cdda_cur_start_w),
    .cur_end        (cdda_cur_end_w),
    .cur_blk10      (toc_blk10_w),
    .past_start     (cdda_past_start_w),
    .skip_fire      (cdda_jump_fire),
    .skip_tgt       (cdda_jump_base)
);
// The skip request is a firmware event (EV_TOC_SKIP); chap_dir / chap_mag are held from
// one chap_pulse to the next, so the firmware reads them in IN_TOC_HDR a pass later.
wire        toc_skip_ev = chap_pulse & toc_nav_on;

// Tracks behave as chapters: the SAME debounced burst the chapter FSM already
// produces (chap_pulse/chap_dir) resolves to a track start in the firmware, and
// the jump rides scrub_ctrl's existing pre-resolved port -- so the clamp, the
// seek bar and the preview clock all come for free.
//
// ★ base = the target and off = 0. scrub_ctrl computes `base +/- off` and clamps
// it into the title span, so handing it the absolute target reuses every one of
// those behaviours without a second code path.
// (toc_nav_on is declared with the track-table wires by the chapter burst.)

// ★ AUDIO CD: FF/REW (and a D-pad time jump) are clamped to the CURRENT TRACK
// (user decision 2026-09-10) -- and that one substitution gives both rules the
// user asked for with no new logic in scrub_ctrl:
//   - REW stops at the track's start: the clamp's lower bound IS cur_start.
//   - FF that reaches the end lands on the NEXT track: the upper bound is
//     cur_end, which is the first block of the following track. On the last
//     track it is clipped to the disc's own end, so playback simply finishes.
// ⚠ A TRACK SKIP must NOT see the narrowed span -- "previous track" targets a
// block BEFORE cur_start and the clamp would pin it to this track's start. The
// skip rides the same jump port, so the disc span is held from the fire until the
// player firmware has resolved the jump: it acknowledges every jump event it handles
// (fw_pulse[2], PULSE_JUMP_ACK), after reading the envelope. (The RTL scrub resolved
// it the cycle after the fire, so this was a fixed 3-cycle window; a firmware pass is
// thousands of cycles and not a constant, so the window is a handshake now.)
// cdda_trk_last is shared with the seek bar below.
reg         cdda_skip_hold;
always @(posedge clk_sys or negedge reset_n) begin
    if (!reset_n)            cdda_skip_hold <= 1'b0;
    else if (cdda_jump_fire) cdda_skip_hold <= 1'b1;
    else if (fw_jump_ack)    cdda_skip_hold <= 1'b0;
end
wire        cdda_trk_span = toc_nav_on && !cdda_jump_fire && !cdda_skip_hold;
wire [31:0] cdda_trk_last = (cdda_cur_end_w > title_last_rbn_w) ? title_last_rbn_w
                                                                : cdda_cur_end_w;

// What an audio CD / WAV puts on screen is now just the bouncing logo (the
// audio visualizers were DROPPED 2026-09-22, by user decision), so there is no
// screen STATE left to own -- and with it goes the reason Display was routed
// away from transport_hud. It owns its own persistence again, exactly as on a
// DVD, which is what makes Display work during a PAUSE on a CD: that pause is
// governed by transport_hud's pause_show latch, and a masked display_edge could
// never toggle it (docs/cdda.md "Display does not hide the HUD while a CD is
// PAUSED"). All that is left is a one-shot: a picture-less source starts with
// the status line SHOWN, so the rise of the raw-PCM mode seeds persist_q.
reg  cdda_mode_q;
always @(posedge clk_sys or negedge reset_n)
    if (!reset_n) cdda_mode_q <= 1'b0;
    else          cdda_mode_q <= cdda_mode_w;
wire cdda_rise = cdda_mode_w & ~cdda_mode_q;
// (The CD seek preview's track-relative floor, cdda_prev_rel, is in the firmware now:
// player.c read_lin_in floors IN_PREV_RBN at the track start, or a previous-track
// skip's target would preview ~2^32 blocks.)

// HOLD-TO-SEEK is player firmware (dvd/fw/scrub.h, docs/firmware_model.md §4b): it
// replaced dvd/scrub_ctrl.sv, whose header still explains every rule and which stays as
// the bench oracle (bench/dvd/run_fw_scrub.sh). These wires are the module's old input
// ports, one per name, feeding fw_io_inst's IN slots (dvd/fw/io.h); the outputs come
// back from its OUT slots and PULSE bits next to the instance.
// tools/check_fw_io_wiring.py checks each scrub_<port> reaches its slot.
// B10/B11 go to trick play (dvd/fw/trick.h, wired below) whenever it may take the
// gesture or still holds it; the scrub keeps .mpg/VCD and the DVD states trick play
// refuses (a still, armed buttons...).
wire        scrub_held_right = joy_ff  & ~trick_claim;   // B10 Fast Fwd = seek forward
wire        scrub_held_left  = joy_rew & ~trick_claim;   // B11 Rewind   = seek backward
// title OR linear (VCD/SVCD/.mpg) playback
wire        scrub_in_title   = (cell_ready || lin_seek_ok_w) && !menu_active && !in_title_menu && !vcd_menu;
// The want vector, here and not in the firmware: hold_freeze pauses at once, and fw_io
// stamps each edge of it (CAP_STAMP) so the firmware counts ticks and tiers from the
// cycle the hold began, exactly as the RTL did.
wire        scrub_want_fwd   = scrub_in_title & scrub_held_right & ~scrub_held_left;
wire        scrub_want_bwd   = scrub_in_title & scrub_held_left  & ~scrub_held_right;
assign      hold_freeze      = scrub_want_fwd | scrub_want_bwd;   // pause while held
wire [31:0] scrub_cur_rbn    = cell_ready ? dsi_nv_pck_lbn : lin_blk_w;
// On an audio CD the bar and the clamp span the CURRENT TRACK, not the
// disc: that one substitution also implements both edge rules -- REW stops
// at the track start because that is the clamp's lower bound, and FF run to
// the end lands on cur_end, which IS the next track's first block.
wire [31:0] scrub_title_first_rbn = cdda_trk_span ? cdda_cur_start_w : title_first_rbn_w;
wire [31:0] scrub_title_last_rbn  = cdda_trk_span ? cdda_trk_last    : title_last_rbn_w;
wire [31:0] scrub_title_start_rbn = title_start_rbn_w;
wire [31:0] scrub_title_end_rbn   = title_end_rbn_w;
// ---- what the span is WORTH, so the ramp is an absolute content rate ----
// A DVD title's duration BUCKET biases the shift; a linear file has an exact rate.
// A linear file's rate (lin_blk10, gated on en && blk10_ok, the way dvd/dpad_seek.sv's
// .lin_mode is: never let a zero through) is lin_rate's, inside the firmware.
wire [15:0] scrub_title_secs  = title_secs_w;
// TIME (issue #127): the scrub counts seconds from the clock on screen. A
// linear file previews them but keeps its sector seek; a DVD title seeks to
// them through the disc's time map (the sector is the fallback). The firmware
// uses lin_rate's own clock while time_ok, else the DVD playhead (whole_eltm_w,
// IN_LIVE_BCD, decoded in the firmware), and live_ok is time_ok || cell_ready
// (= scrub_tm_title).
wire        scrub_tm_title    = cell_ready;
// ---- JUMP MODE: D-pad, A-B and audio-CD jumps, pre-resolved ----
// ★ Latched at the fire: jmp_dir/base/off are a mux keyed on the one-cycle fire flags,
// so by the time the firmware reads them (a loop pass later) the mux has switched back
// to another source. The RTL read them in the fire cycle.
reg         scrub_jump_dir;
reg  [31:0] scrub_jump_base, scrub_jump_off;
always @(posedge clk_sys)
    if (jmp_fire) begin
        scrub_jump_dir <= jmp_dir; scrub_jump_base <= jmp_base; scrub_jump_off <= jmp_off;
    end

// =========================================================================
// TRICK PLAY - player firmware dvd/fw/trick.h, was dvd/trick_ctrl.sv (docs/trick_play.md)
// =========================================================================
// Allowed in a playing DVD title: cell mode, not a menu or an in-title menu, no
// buttons armed, not a still, not stopped. Nothing here is a state trick play itself
// changes: the reader never parks on a still in trick play, and PCI is gated off
// (ps_demux .pci_enable below) so no buttons arm over trick frames. On a VCD/SVCD the
// firmware knows what plays and says so (vcd_trick_w).
assign trick_allowed = ((cell_ready && !menu_active && !in_title_menu && !menu_nav &&
                         !hl_btns_armed && !still_active) || vcd_trick_w) && !stopped_w &&
                       !status[30];             // O[30] Trick Play = Off: FF/REW scrub
assign trick_claim   = trick_allowed || trick_owns;
// The controller is player firmware (dvd/fw/trick.h, docs/firmware_model.md 4b "Seventh
// module"); dvd/trick_ctrl.sv, whose header still explains every rule, is the bench oracle
// (bench/dvd/run_fw_trick.sh). Its inputs are these wires, into fw_io's IN_TRICK /
// IN_TRK_NAV / IN_TRK_CUR (dvd/fw/io.h); its outputs come back beside the fw_io instance.
wire        trick_held_ff  = pad_ff_held  | kbd_ff_held;    // a gamepad or keyboard / remote HOLD
wire        trick_held_rew = pad_rew_held | kbd_rew_held;
// ★ A BREAK IS AN EVENT, not only a level. trick_ctrl exited in ANY cycle the held
// direction stopped being a clean allowed hold (released, the other button, `allowed`
// falling); the firmware samples the levels once a pass, so a dip shorter than a pass
// would be lost. trick_brk_ev latches it (EV_TRK_BRK). Gated by trick_active, so a
// pending one always belongs to the session the firmware is running.
wire        trick_ok_ff  = trick_allowed & trick_held_ff  & ~trick_held_rew;
wire        trick_ok_rew = trick_allowed & trick_held_rew & ~trick_held_ff;
reg   [1:0] trick_ok_q;
always @(posedge clk_sys) trick_ok_q <= {trick_ok_rew, trick_ok_ff};
wire        trick_brk_ev = trick_active & ((trick_ok_q[0] & ~trick_ok_ff) | (trick_ok_q[1] & ~trick_ok_rew));

// =========================================================================
// A-B REPEAT (B17) - the player firmware, dvd/fw/ab.h (dvd/ab_repeat.sv retired,
// kept as bench/dvd/run_fw_ab.sh's oracle)
// =========================================================================
// Press to mark A, again for B, again to clear; the playhead reaching B loops
// back to A through scrub_ctrl's jump port above. Its inputs are fw_io events:
// the press (EV_AB), the cancel (EV_AB_CXL = chap_pulse | stop_restart, and
// EV_MOUNT = start_streaming), and the DSI commit/flush pair the D-pad already
// takes (the stale-DSI window, ab.h's header). in_title is IN_SCR_FLAGS.
wire        ab_cxl_ev = chap_pulse | stop_restart;

// =========================================================================
// D-PAD FIXED-TIME SEEK (O[45], default Off) - the player firmware, dvd/fw/dpad.h
// =========================================================================
// Left/Right = -/+10 s, Down/Up = -/+60 s, resolved from the disc's authored
// DSI fwda/bwda tables (or the step of a linear file) and handed to the
// scrub's jump port (the jmp mux), which clamps and issues the ONE proven
// raw-RBN seek. The D-pad is taken ONLY where the nav layer has not claimed it:
// menu_nav and in_title_menu both suppress it, exactly like the transport above,
// so a disc menu or an in-title game menu always keeps its button walk.
// The cancel guarantees no late surprise jump survives a context change. Its
// event and flag wires are beside the fw_io instance below (was dvd/dpad_seek.sv).
// While a seek gesture is held the video simply PAUSES (a plain, proven freeze --
// no repeated flushing) and audio holds; releasing does one seek. ORed into the
// manual-pause paths below (governor/STC + audio).
// DVD-remote Stop (B14) + the pause/stop screensaver -- dvd/stop_ctl.sv.
// `stopped` is a hold exactly like pause_q: it rides the SAME four coordinated
// holds (governor freeze, watchdog repeat_frame=31, STC stall, audio hold), so
// an indefinite stop is already the HW-proven indefinite-pause case.
stop_ctl stop_ctl_inst (
    .clk             (clk_sys),
    .rst_n           (reset_n),
    .stop_edge       (stop_edge),
    .play_edge       (pause_edge),        // B1 doubles as PLAY while stopped
    .any_input       (vm_entropy_stir),   // any button/key edge dismisses the saver
    .start_streaming (start_streaming),
    .media_seen      (media_seen),
    .paused          (pause_q),
    // A chapter skip or VM jump is also a resume, and it names its own
    // destination -- so it must clear a stage-2 stop WITHOUT the First-Play
    // restart that a bare PLAY would take.
    .resume_evt      (jump_ack | chap_pulse),
    .saver_sel       (status[48:47]),
    .stopped         (stopped_w),
    .kept_o          (stop_kept_w),
    .restart         (stop_restart),
    .saver_on        (saver_on_w)
);

wire pause_gov = pause_q | hold_freeze | stopped_w;
wire pause_aud = pause_q | hold_freeze | stopped_w;

// =========================================================================
// DVD-VM (Phase 4): executes the disc's navigation commands. Owns all jumps
// (boot FP, menu keys, button commands, PGC pre/post/cell blocks, RSM,
// fallback chain) - see dvd/dvd_vm.sv + docs/dvd_vm.md. Reset by reset_n:
// GPRM/RSM state must SURVIVE seeks and jumps (the pgc-palette lesson);
// a fresh mount (start_streaming) runs vm_reset.
// =========================================================================
// ------------------------------------------------------------------------
// DVD-game entropy source. The only entropy on a real DVD player is wall-clock
// time (libdvdnav does srand(usec) + wall-clock GPRM counters). Scene It and
// other game discs harvest it to randomize question order; without it every
// playthrough is identical. A free-running clk_sys counter (session-lifetime,
// NOT reset by mount/seek/reset_n = a wall clock) provides: (1) rnd_seed - the
// counter latched by dvd_vm at mount; (2) sec_tick - a 1 Hz pulse that ticks
// counter-mode GPRMs; (3) entropy_stir - user-input timing folded into the rnd
// LFSR (so rnd varies per play even when the mount instant is similar).
// ★ FIRST-BOOT ENTROPY (2026-08-25). The counter below is sampled at the MOUNT
// instant, which is only entropy if that instant is user-timed. On the FIRST
// mount after a core load it need not be: MiSTer can mount an image from the
// core-launch path (and the whole boot chain to the disc's first `rnd` is
// machine-timed), so the sample - and every `rnd` derived from it - came out
// IDENTICAL on every first play. HW symptom (Weakest Link, user report): the
// same question every time from a cold core load, correctly randomised from the
// second disc load on (that mount IS user-timed). A real player has no such
// hole because it seeds from a WALL CLOCK - libdvdnav literally does
// srand(time.tv_usec) at init - so take the same source: hps_io hands us
// TIMESTAMP (seconds since the epoch), sent by Main at core load, before any
// mount. XORed into the seed it varies every core load even when the mount
// instant does not. Falls back to the counter alone if the framework never
// sends it (TIMESTAMP stays 0). See docs/dvd_vm.md "DVD-game entropy".
wire [32:0] hps_timestamp;
reg  [31:0] entropy_ctr = 32'd0;
reg  [6:0]  sec_div     = 7'd0;            // tick10s
reg         sec_tick    = 1'b0;
always @(posedge clk_sys) begin
    entropy_ctr <= entropy_ctr + 32'd1;
    sec_tick    <= tick10 && (sec_div == 7'd99);          // 1 Hz
    if (tick10) sec_div <= (sec_div == 7'd99) ? 7'd0 : sec_div + 7'd1;
end
wire vm_entropy_stir = |(joy_eff ^ joy_prev);      // any gamepad/key edge = user timing
// Seed = mount-instant counter XOR the wall clock (both halves of it, so a
// 16-bit seed still moves with the high word). srand(time()) parity.
wire [15:0] vm_rnd_seed = entropy_ctr[15:0] ^
                          hps_timestamp[15:0] ^ hps_timestamp[31:16];

// Player parameters a disc can READ (feature/player-regs, docs/dvd_vm.md "Player
// parameters"): SPRM20 = the first region the disc allows (the old constant 0x0001 was
// region 1, and on a region-2-only disc the region check took its dead-end path);
// SPRM14 = the TV shape the output settings describe (16:9 unless Analog Aspect is in
// force, then its choice); SPRM15 = AC-3 + MPEG, plus DTS whenever it
// can be played (Passthru, or the DTS codebooks loaded). ⚠ aa_sel reads aa_osd_sel,
// NOT status[4:3]: the B15 Aspect button overrides the OSD value. aa_live is the SAME
// net that gates analog_letterbox/analog_crop (declared beside aa_osd_sel): the
// interlaced raster, or an explicit Letterbox/Crop on Progressive. So Progressive reads
// 16:9 TV under Auto/Fit (unchanged), 4:3 letterbox under Letterbox, 4:3 pan&scan under Crop.
wire [15:0] pr_sprm14, pr_sprm15, pr_sprm20;
// pass_dts: Passthru can carry DTS. Not when the HDMI sink lists AC-3 but not DTS
// (issue #201): aud_route then decodes DTS, so SPRM15's DTS bit rests on dts_ok
// alone, and a disc whose codebook copy failed picks its AC-3 track instead.
wire pass_dts = pass_sel & ~hdmi_no_dts;
player_regs player_regs_inst (
    .rmask                (vmg_rmask_w),
    .aa_live              (aa_live),
    .aa_sel               (aa_osd_sel),
    .pass_mode            (pass_dts),   // the selection, not Audio On/Off (issue #197),
                                        // and not when the sink cannot take DTS (#201)
    .dts_ok               (cb_tables_ok),
    .sprm14               (pr_sprm14),
    .sprm15               (pr_sprm15),
    .sprm20               (pr_sprm20),
    .rmask_all_prohibited (pr_rmask_allp)
);

// the VM state snapshot's seam (dvd/vm_snap.sv, below nav_dsi): declared ahead of
// dvd_vm, which reads the request. Gated by tools/check_vm_snap_wiring.py.
wire        vm_snap_req, vm_snap_we, vm_snap_done;
wire [15:0] vm_snap_d, vm_snap_fmt;
// ...and the restore's (save states step 3, docs/nav_engine.md §9)
wire        vm_rst_req, vm_rst_done;
wire        nav_user_move;                // nav_pci: the player moved the selection
wire [6:0]  vm_rst_ra;
wire [15:0] vm_rst_q;

dvd_vm dvd_vm_inst (
    .clk           (clk_sys),
    .rst_n         (reset_n),
    .rnd_seed      (vm_rnd_seed),
    .sec_tick      (sec_tick),
    .entropy_stir  (vm_entropy_stir),
    .entropy_val   (entropy_ctr[15:0]),
    .enable        (menus_on),
    .start         (start_streaming | stop_restart),
    .cfg_lang      (player_lang),        // OSD Player Language -> SPRM0/16/18
    .cfg_sprm14    (pr_sprm14),          // player_regs: video preference
    .cfg_sprm15    (pr_sprm15),          // player_regs: audio capabilities
    .cfg_sprm20    (pr_sprm20),          // player_regs: region the disc allows
    .nav_ready     (nav_ready_w),
    .auto_vts      (auto_vts_w),
    .best_menu_vts (best_menu_vts),
    .res_ttn       (res_ttn_w),

    .cmd_we        (vm_cmd_we),
    .cmd_waddr     (vm_cmd_waddr),
    .cmd_wdata     (vm_cmd_wdata),
    .nr_pre        (vm_nr_pre),
    .nr_post       (vm_nr_post),
    .nr_cell       (vm_nr_cell),
    .pm_we         (vm_pm_we),
    .pm_waddr      (vm_pm_waddr),
    .pm_wdata      (vm_pm_wdata),
    .nr_pgms       (vm_nr_pgm),

    .pgc_loaded    (pgc_loaded),
    .pgc_error     (pgc_error),
    .vm_cell_cmd   (vm_cell_cmd_w),
    .cell_cmd_nr   (cur_cell_cmdnr_w),
    .vm_pgc_end    (vm_pgc_end_w),
    .menu_active   (menu_active),
    .cur_vts       (cur_vts),
    .cur_pgcn      (cur_pgcn_rd),
    .cur_cell      (cur_cell),
    .cell_count    (cell_count_w),
    .next_pgcn     (rd_next_pgcn),
    .prev_pgcn     (rd_prev_pgcn),
    .goup_pgcn     (rd_goup_pgcn),

    .key_menu      (key_menu_p),
    .key_title     (key_title_p),
    .key_return    (key_return_p),
    .key_cmenu     (key_cmenu_p),
    .key_chedge    (chap_edge_w),      // reader: chapter skip at the title's edge
    .key_chedge_dir(chap_edge_dir_w),

    .btn_cmd       (hl_btn_cmd),
    .btn_cmd_valid (hl_btn_cmd_valid),
    .btn_sel       (hl_btn_sel),
    .btns_armed    (hl_btns_armed),
    .sel_moved     (nav_user_move),     // a move ends an activation's SPRM8 freeze
    .btn_force     (vm_btn_force),
    .btn_force_val (vm_btn_force_val),
    .hl_btnn       (vm_hl_btnn),

    .jump_pulse    (vm_jump_pulse),
    .jump_domain   (vm_jump_domain),
    .jump_vts      (vm_jump_vts),
    .jump_pgcn     (vm_jump_pgcn),
    .jump_entry    (vm_jump_entry),
    .jump_ttn      (vm_jump_ttn),
    .jump_pgn      (vm_jump_pgn),
    .jump_ptt      (vm_jump_ptt),
    .jump_cell     (vm_jump_cell),
    .seek_pulse    (vm_seek_pulse),
    .seek_cell     (vm_seek_cell),
    .vm_replay     (vm_replay_w),
    .vm_adv        (vm_adv_w),
    .vm_from_wait  (vm_from_wait_w),      // Phase B: natural-jump provenance
    .wait_hold     (nat_wait_w),          // Phase B: freeze V_WAIT while gated

    .sprm_astn     (vm_astn),
    .sprm_spstn    (vm_spstn),
    .sprm_agln     (vm_agln),             // SPRM3: the disc's camera angle
    .pre_done      (vm_pre_done),         // PRE resolved -> the angle is settled
    .agl_set       (angle_wb),            // B6 press: write the user's angle back
    .agl_set_val   (angle_wb_val),
    .ast_set       (ast_wb),              // Audio step: SPRM1 = the stream now playing
    .ast_set_val   (ast_wb_val),
    .spst_set      (spst_wb),             // Subtitle step: SPRM2 = {display, stream}
    .spst_set_val  (spst_wb_val),
    .ptt_upd       (ptt_upd_w),           // SPRM7 follows playback (the reader's part)
    .ptt_val       (ptt_cur_w),
    .dbg_state     (),
    .link_fail     (vm_link_fail),       // failed menu link -> HUD "LINK FAIL nn"
    .link_fail_pgcn(vm_link_fail_pgcn),
    // every GPRM write, for the nav event log (dvd/nav_trace.sv)
    .trc_gprm_we   (trc_gprm_we),
    .trc_gprm_a    (trc_gprm_a),
    .trc_gprm_d    (trc_gprm_d),
    // the state snapshot (docs/nav_engine.md "State snapshot")
    .snap_req      (vm_snap_req),
    .snap_we       (vm_snap_we),
    .snap_d        (vm_snap_d),
    .snap_done     (vm_snap_done),
    .snap_fmt      (vm_snap_fmt),
    .restore_req   (vm_rst_req),
    .rst_ra        (vm_rst_ra),
    .rst_q         (vm_rst_q),
    .rst_done      (vm_rst_done),
    .jump_ttn_hint (vm_jump_ttn_hint),
    // the program is firmware (dvd/fw/vm.h): fw_io_inst's second window (4m)
    .vw_stb        (fw_vw_stb),
    .vw_we         (fw_rw_we),
    .vw_addr       (fw_rw_addr),
    .vw_wdata      (fw_rw_wdata),
    .vw_ack        (fw_vw_ack),
    .vw_rdata      (fw_vw_rdata),
    .vw_want       ()
);

// Transport / VM seek mux (the VM's LinkCN/LinkPGN cell seeks share the
// reader's one seek port with the gamepad transport; collisions are
// impossible in practice - the VM only seeks from menu/command contexts).
wire       seek_pulse_mux = seek_pulse | vm_seek_pulse;
wire [7:0] seek_cell_mux  = vm_seek_pulse ? vm_seek_cell : seek_cell;
// Phase B: only a VM-issued seek can carry natural provenance - AND with
// vm_seek_pulse so a coincident gamepad seek is never tagged natural.
wire       seek_natural_mux = vm_seek_pulse & vm_from_wait_w;

// ========================================================================
// Phase-10 track selection — gamepad Audio (B7) / Subtitle (B8) cycle buttons.
// Replaces the old OSD O[8:6]/O[15]/O[26:24] selectors: MiSTer CONF_STR value
// labels are compile-time static, so a per-disc track/language list can't live
// in the OSD; a DVD-remote-style cycle button is the authentic surface and the
// visual "AUD 2/4 fr" indicator is deferred to Phase 11 (uses the attr_*
// readout this exposes). aud_cur cycles 0..audio_ntracks-1; the Subtitle button
// cycles off -> 0..subp_ntracks-1 -> off. The counts (audio_ntracks_w /
// subp_ntracks_w) come from the title IFO (default 8 = unconstrained until a
// real IFO parses, so linear playback is unchanged), so a cycle can never land
// on a stream the disc lacks (-> silence / garbage).
//
// SHOW-FIRST (a set-top player's contract, docs/track_selection.md "Show-first
// Audio/Subtitle"): a press only SHOWS the current track; it CHANGES it only
// while that button's own popup is on screen. Users pressed Audio to ask "which
// track is this?" and had to cycle all the way round to get back. The change
// pulses aud_step_w / sub_step_w come from transport_hud (which owns the popup
// slot), masked here by the two things that hide the HUD outside its view: the
// screensaver and a stage-2 Stop. The raw audio_edge / sub_edge still drive the
// popup itself (.aud_evt/.sub_evt), so every press shows or refreshes it.
// tools/check_track_step_wiring.py gates this seam.
//
// A step starts from the EFFECTIVE track (aud_log / sub_on_eff+sp_sel), not from
// aud_cur/sub_idx: when a menu's SetSTN owns the selection those differ, and the
// show press displayed the effective one -- stepping from aud_cur would make the
// "AUD 2" the user just saw become "AUD 1".
wire [3:0] audio_ntracks_w;
wire [5:0] subp_ntracks_w;                   // 1..32 (spec max); a CLAIM, see below
wire [2:0] attr_a_fmt_w;
wire [15:0] attr_a_lang_w, attr_s_lang_w;
wire       hud_aud_step_w, hud_sub_step_w;   // from the firmware (hud.h)
wire       hud_hidden_w;                     // saver / stage-2 Stop (assigned below)
wire       aud_step_w = hud_aud_step_w & ~hud_hidden_w;
wire       sub_step_w = hud_sub_step_w & ~hud_hidden_w;
wire [2:0] aud_log;                          // effective logical audio track (below)
wire [4:0] sp_sel;                           // effective logical subpicture track 0..31 (below)
wire       sub_on_eff;                       // effective subtitle display (below)
// ---- THE LOADED PGC'S SUBTITLE TABLE: which of the 32 streams it DECLARES ----
// (2026-10-04, PR #152; docs/track_selection.md "32 subtitle tracks".)
// DVD-Video allows 32 subpicture streams. The 32 subp_control words live in a
// block RAM (subp_ctl_ram, below); only their "declared" bit [31] is kept here as
// flops, because three things need all 32 at once:
//   * the Subtitle button steps over DECLARED streams only. The IFO's stream count
//     (subp_ntracks) is an authoring-tool claim -- 140/1,431 library discs say 32
//     while their PGCs declare a handful, and Universal's copy-protection decoy
//     title sets declare 32 streams of ONE unit each -- so stepping by that count
//     would walk the user through dozens of empty tracks. The count is used only
//     when there is no table (a linear file).
//   * the forced-subtitle fallback (first declared stream, libdvdnav);
//   * "does the PGC declare anything" (subp_any_present).
// The bookkeeping lives in dvd/subp_decl.sv so it has a bench (bench/dvd/
// subp_decl_tb.sv); tools/check_subp32_wiring.py gates this instance.
wire [31:0] subp_declared;
wire        subp_any_decl, subp_next_ok;
wire [4:0]  subp_first_decl, subp_last_decl, subp_next_decl;
subp_decl u_subp_decl (
    .clk        (clk_sys),
    .ctl_we     (pgc_ctl_we),
    .ctl_waddr  (pgc_ctl_waddr),
    .ctl_wbit31 (pgc_ctl_wdata[31]),
    .cur        (sp_sel),                 // the EFFECTIVE track the popup shows
    .declared   (subp_declared),
    .any        (subp_any_decl),
    .first      (subp_first_decl),
    .last       (subp_last_decl),
    .next_ok    (subp_next_ok),
    .next       (subp_next_decl)
);
// a usable table for the user cycle: parsed, title domain, declares something
wire        sp_tbl_ok = pgc_ctl_valid & pgc_dom_tt & subp_any_decl;

reg  [2:0] aud_cur;
reg        sub_on;
reg  [4:0] sub_idx;                          // 0..31
always @(posedge clk_sys or negedge reset_n) begin
    if (!reset_n) begin
        aud_cur <= 3'd0; sub_on <= 1'b0; sub_idx <= 5'd0;
    end else if (start_streaming) begin
        aud_cur <= 3'd0; sub_on <= 1'b0; sub_idx <= 5'd0;  // default: track 0, subs off
    end else if (vm_rst_done) begin
        // A save state's restore wrote SPRM1/SPRM2 (E_RST, before RSTDONE): the user's
        // side follows them, so the saved track plays whether or not the write moved
        // the VM's value (an unchanged SPRM claims nothing: vm_owns_* below).
        // 62/63 (bit 5) are "none"/"forced", not streams: subtitles off.
        aud_cur <= (vm_astn < 8'd8) ? vm_astn[2:0] : 3'd0;
        sub_on  <= vm_spstn[6] & ~vm_spstn[5];
        sub_idx <= vm_spstn[5] ? 5'd0 : vm_spstn[4:0];
    end else begin
        if (aud_step_w)
            aud_cur <= (({1'b0,aud_log} + 4'd1) >= audio_ntracks_w) ? 3'd0 : aud_log + 3'd1;
        if (sub_step_w) begin
            if (sp_tbl_ok) begin
                // a PGC table: OFF -> first declared -> next declared ... -> OFF
                if (!sub_on_eff)                                begin sub_on <= 1'b1; sub_idx <= subp_first_decl; end
                else if (!subp_next_ok)                         begin sub_on <= 1'b0; sub_idx <= 5'd0; end
                else                                            begin sub_on <= 1'b1; sub_idx <= subp_next_decl; end
            end else begin
                // no table (linear file): the stream count, as before
                if (!sub_on_eff)                                begin sub_on <= 1'b1; sub_idx <= 5'd0; end
                else if (({1'b0,sp_sel} + 6'd1) >= subp_ntracks_w) begin sub_on <= 1'b0; sub_idx <= 5'd0; end
                else                                            begin sub_on <= 1'b1; sub_idx <= sp_sel + 5'd1; end
            end
        end
    end
end

// Menu SetSTN (SPRM1/2) vs. the gamepad pick: whichever was touched most
// recently wins, so a menu selection doesn't permanently lock out the buttons
// and vice-versa (HW round 1: once a menu set a track the user control stopped
// working). `vm_owns_*` latches on a SetSTN change and clears the moment the
// matching gamepad button is pressed. Cleared on a fresh mount. SPRM1 default
// 15 (none) never claims audio.
// ANGLE (SPRM3/AGLN) joins the same arbitration, for the same reason and with
// the same shape. MEASURED on CASTLE_IN_THE_SKY: the boot chain sets g[14]=2
// and the feature PGC's PRE runs "SetSTN ... AGLN = g[14]", so the disc asks
// for angle 2 (English title cards); its own Audio menu re-issues SetSTN with
// the angle that matches each language. Before this, sprm3 was written by the
// VM and read by nobody, and the reader always played angle 1.
// ⚠ The claim guard is "a real angle" (>= 1). SPRM3 resets to 1, so a disc that
// never issues SetSTN AGLN would otherwise claim ownership of the default and
// make the B6 button look dead until the first press releases it.
// ⚠ The Subtitle write-back (spst_wb, below) moves vm_spstn too, and it must NOT
// claim: vm_owns_sp is not only "which stream" (the same one) but also feeds
// vm_owns_route, which puts the overlay in the MAPPED context. Since v0.10.0 every
// Subtitle press re-claimed one cycle after releasing, so a button-chosen subtitle
// was drawn mapped: 3/4 tall and nearest-line under Letterbox (the "rough" report,
// 2026-11-11), 1.36x wide under Crop. spst_wb_mask marks the write in flight; the
// change it lands as (vm_spstn == spst_wb_val) is ours, any other change is the
// disc's. A disc SetSTN of exactly the value the user chose is also not claimed --
// the same stream either way, and it stays the user's (raw) one.
// Audio's write-back still re-claims, harmlessly: vm_owns_aud picks the track only.
reg  vm_owns_aud, vm_owns_sp, vm_owns_angle;
reg  [7:0] vm_astn_p, vm_spstn_p, vm_agln_p;
reg  spst_wb_mask;
wire spst_wb_landing = (spst_wb | spst_wb_mask) && (vm_spstn == spst_wb_val);
always @(posedge clk_sys or negedge reset_n) begin
    if (!reset_n) begin
        vm_owns_aud <= 1'b0; vm_owns_sp <= 1'b0; vm_owns_angle <= 1'b0;
        vm_astn_p <= 8'd15;  vm_spstn_p <= 8'd0; vm_agln_p <= 8'd1;
        spst_wb_mask <= 1'b0;
    end else begin
        vm_astn_p  <= vm_astn;   vm_spstn_p <= vm_spstn;
        vm_agln_p  <= vm_agln;
        if (spst_wb)                      spst_wb_mask <= 1'b1;
        else if (vm_spstn != vm_spstn_p || start_streaming) spst_wb_mask <= 1'b0;
        if (start_streaming) begin
            vm_owns_aud <= 1'b0; vm_owns_sp <= 1'b0; vm_owns_angle <= 1'b0;
        end else begin
            // angle: a SetSTN naming a real angle claims; the Angle button releases
            if (menus_on && vm_agln != vm_agln_p && vm_agln >= 8'd1)
                vm_owns_angle <= 1'b1;
            if (angle_edge)
                vm_owns_angle <= 1'b0;
            // audio: a SetSTN that names a real track claims; an Audio STEP releases.
            // ⚠ The step, not the press: a show-only press must leave the menu's
            // choice in force, or it would silently swap the track to aud_cur.
            if (menus_on && vm_astn != vm_astn_p && vm_astn < 8'd8)
                vm_owns_aud <= 1'b1;
            if (aud_step_w)
                vm_owns_aud <= 1'b0;
            // subpicture: SetSTN display-on claims; a Subtitle STEP releases
            // (bit 5 clear: 62/63 = "none"/"forced" are not streams and never claim)
            // (and never our own write-back landing: spst_wb_landing, above)
            if (menus_on && vm_spstn != vm_spstn_p && vm_spstn[6] && !vm_spstn[5]
                && !spst_wb_landing)
                vm_owns_sp <= 1'b1;
            if (sub_step_w)
                vm_owns_sp <= 1'b0;
        end
    end
end
// Selected audio track, clamped to the parsed count (belt-and-suspenders — a VM
// SetSTN could name a track the title lacks; the button path is already bounded).
wire [2:0] aud_sel = (menus_on && vm_owns_aud && vm_astn < 8'd8) ? vm_astn[2:0] : aud_cur;
assign     aud_log = (({1'b0,aud_sel} >= audio_ntracks_w)
                     ? (audio_ntracks_w[2:0] - 3'd1) : aud_sel);
// ---- DVD audio logical->physical stream mapping (libdvdnav vm_get_audio_stream) ----
// aud_log is a LOGICAL stream number (that's what SPRM1/SetSTN and the DVD spec
// mean by "audio stream"); the substream id ps_demux filters on is the PHYSICAL
// number from the PGC's audio_control[8] table. Assuming identity here was the
// "language menu -> movie plays SILENT" bug (a disc may map every logical to
// e.g. 0x83 — GET_SMART VTS2; 31/431 library discs author non-identity maps).
// The map store is deliberately NARROW: only avail (bit15) + phys (bits[10:8])
// are kept — 32 FFs, not eight u16 words (a second 32-bit mux failed to route
// on this design once already; see the subp_ctl_ram note below).
reg [7:0]  actl_avail;
reg [23:0] actl_phys;                       // {phys7,...,phys0}, 3 bits each
always @(posedge clk_sys) begin
    if (pgc_ctl_we && pgc_ctl_waddr[5]) begin       // 32..39 = audio_control
        actl_avail[pgc_ctl_waddr[2:0]] <= pgc_ctl_wdata[15];
        case (pgc_ctl_waddr[2:0])       // explicit mux — no variable part-select
        3'd0: actl_phys[ 2: 0] <= pgc_ctl_wdata[10:8];
        3'd1: actl_phys[ 5: 3] <= pgc_ctl_wdata[10:8];
        3'd2: actl_phys[ 8: 6] <= pgc_ctl_wdata[10:8];
        3'd3: actl_phys[11: 9] <= pgc_ctl_wdata[10:8];
        3'd4: actl_phys[14:12] <= pgc_ctl_wdata[10:8];
        3'd5: actl_phys[17:15] <= pgc_ctl_wdata[10:8];
        3'd6: actl_phys[20:18] <= pgc_ctl_wdata[10:8];
        3'd7: actl_phys[23:21] <= pgc_ctl_wdata[10:8];
        endcase
    end
end
wire [2:0] aud_track_map;
aud_stream_map aud_stream_map_inst (
    .map_valid    (pgc_ctl_valid),          // 0 = no PGC parsed / linear -> identity
    .dom_tt       (pgc_dom_tt),             // menus/FP force logical 0 (vmget.c)
    .logical      (aud_log),
    .avail        (actl_avail),
    .phys_flat    (actl_phys),
    .phys_streamN (aud_track_map)
);
// a VCD/SVCD has no IFO: the firmware picks 0xC0 or 0xC1 from what the demux has met
wire       vcd_aud1;                             // OUT_VCD [3]
wire [2:0] aud_track_eff = raw_mode_w ? {2'b00, vcd_aud1} : aud_track_map;
// Phase-10 HW follow-up (round 2): an audio-track switch changes which substream
// ps_demux forwards, so the audio pipeline restarts at a new fill level while the
// video STC keeps running — the audio playback phase (set at the PCM-FIFO exit) is
// established for the OLD track and no longer matches, so A/V drifts until the next
// (re)start event. A transport seek fixes it because seek_ack pulses load_flush
// (drain the audio pipeline + re-anchor av_sync's STC).
//   ROUND-1 MISTAKE (reverted): pulsing load_flush on the switch ALSO reset
//   ps_demux — but ps_demux carries VIDEO on the same byte stream, and a
//   mid-PES reset corrupts the video bitstream (green frame) with no vbuf re-lock
//   to recover (unlike a seek/menu-jump, which restart the demux at a CLEAN pack
//   boundary). So the audio switch must re-sync the audio chain WITHOUT touching
//   the shared demux -> the dedicated `aud_resync` reset below.
// Detect a real change of the EFFECTIVE track (covers the gamepad button AND a VM
// SetSTN), one-cycle pulse.
//   ★ Jump-window guard (audio-mapping follow-up): with the logical->physical map
//   in the path, aud_track_eff now ALSO changes whenever a PGC load re-parses
//   audio_control (streaming intermediate words included). Those changes must NOT
//   pulse aud_resync: a ~keep_vbuf jump already did the full aud_flush, and a
//   keep_vbuf menu->menu hop deliberately keeps audio continuous (§5d) — a resync
//   there re-introduces the menu-junction audio drop. Every PGC parse is bracketed
//   by {start_streaming|seek_ack|jump_ack} .. pgc_loaded, so suppress the pulse in
//   that window (0.62 s timeout covers pgc_error / linear seeks, where pgc_loaded
//   never comes). aud_track_eff_q keeps tracking INSIDE the window so its close
//   can't manufacture a stale-vs-new edge. User/SetSTN switches outside a load are
//   untouched — including on linear .VOB/.mpg (map_valid=0 = identity map there).
reg        aud_jw;
reg [5:0]  aud_jw_tmr;                       // tick10s: all ones = 0.63 s
always @(posedge clk_sys or negedge reset_n) begin
    if (!reset_n) begin
        aud_jw <= 1'b0; aud_jw_tmr <= 6'd0;
    end else if (start_streaming | seek_ack | jump_ack) begin
        aud_jw <= 1'b1; aud_jw_tmr <= 6'd0;
    end else if (pgc_loaded | (&aud_jw_tmr)) begin
        aud_jw <= 1'b0;
    end else if (aud_jw) begin
        if (tick10) aud_jw_tmr <= aud_jw_tmr + 6'd1;
    end
end
reg [2:0] aud_track_eff_q;
always @(posedge clk_sys or negedge reset_n) begin
    if (!reset_n) aud_track_eff_q <= 3'd0;
    else          aud_track_eff_q <= aud_track_eff;
end
wire aud_switch = (aud_track_eff != aud_track_eff_q) && !aud_jw;
// A track switch restarts the audio stream mid-frame. ps_demux's aud_realign (on
// aud_switch) drops the old track's in-flight PES and starts the new one at its
// first_access_unit_pointer; the reframers must forget the OLD track's frame lock
// at the same moment, or ac3_reframer keeps cutting at the old frame length (a 5.1
// frame is 2-3x a 2.0 one) and merges the new track's frames. Registered, because
// it drives async resets and aud_switch is combinational.
reg aud_realign_q;
always @(posedge clk_sys or negedge reset_n)
    if (!reset_n) aud_realign_q <= 1'b0;
    else          aud_realign_q <= aud_switch;
// rf_rst_n (the reframers' reset) is built below flush_ctl, which declares aud_flush.
// MENU subpicture is ALWAYS on subpicture stream 0 (substream 0x20 — the button/
// highlight graphic; verified on T2: every menu carries 0x20 + 0x21). ps_demux
// filters to ONE substream, so a SetSTN on the way into a submenu (SPRM2) or a
// non-zero subtitle track would make it drop the menu's own 0x20 stream ->
// no menu graphic + nothing for the highlight to recolour (HW: deep menus blank).
// Force stream 0 while a menu is up; SPRM2/gamepad selection is for the TITLE only.
assign     sp_sel = (menus_on && vm_owns_sp && vm_spstn[6]) ? vm_spstn[4:0] : sub_idx;
// Effective subtitle display, for the popup and the Subtitle step: the gamepad's
// sub_on OR a menu SetSTN display-on that still owns the selection (the same two
// terms sp_route_en carries for the title).
assign     sub_on_eff = sub_on | (menus_on && vm_owns_sp && vm_spstn[6]);

// ---- the user's Audio / Subtitle choice written back to SPRM1 / SPRM2 ----------
// As angle_wb does for SPRM3: a set-top player's stream change IS a write of SPRM1/2,
// and both a disc command reading it and a save state (docs/nav_engine.md §11) need
// the stream playing, not the one the disc last set. Taken one cycle after the step,
// from the EFFECTIVE selection (aud_log / sp_sel, after the step released the VM's
// claim), never a predicted value. The write moves vm_astn/vm_spstn. For AUDIO that
// re-claims the selection for the VM with the same value, so nothing audible changes.
// For the SUBTITLE it must not (spst_wb_landing, at vm_owns_sp): the claim also picks
// the overlay context, and re-claiming drew the user's subtitle mapped (v0.10.0).
// Subtitles OFF keep SPRM2's stream number and clear bit 6, as libdvdnav does: the
// forced-subtitle fallback reads that stream (docs/subpicture.md).
reg aud_step_q, sub_step_q;
always @(posedge clk_sys or negedge reset_n) begin
    if (!reset_n) begin
        aud_step_q <= 1'b0; sub_step_q <= 1'b0;
        ast_wb <= 1'b0; spst_wb <= 1'b0; ast_wb_val <= 8'd0; spst_wb_val <= 8'd62;
    end else begin
        aud_step_q <= aud_step_w; sub_step_q <= sub_step_w;
        ast_wb <= 1'b0; spst_wb <= 1'b0;
        if (aud_step_q) begin ast_wb <= 1'b1; ast_wb_val <= {5'd0, aud_log}; end
        if (sub_step_q) begin
            spst_wb     <= 1'b1;
            spst_wb_val <= sub_on_eff ? {2'b01, 1'b0, sp_sel} : {2'b00, vm_spstn[5:0]};
        end
    end
end

// ---- DVD subpicture display-mode substream mapping (in-title HLI buttons) ----
// A VM SetSTN (SPRM2) selects a LOGICAL subpicture stream; the PHYSICAL substream
// id (0x20+N) depends on the video display mode via pgc->subp_control[logical]
// (streamed from the reader). This is how the Matrix "Follow the White Rabbit"
// icon (SetSTN logical stream 1) reaches substream 0x22 (16:9 wide) / 0x23
// (letterbox) instead of 0x21. Applied ONLY to the VM-selected stream so the
// user subtitle path is byte-identical. Ref: libdvdnav vmget.c vm_get_subp_stream.
// (The 32 subp_control words are in subp_ctl_ram, next to the one read that uses
//  them -- see sp_sel_log below. Their declared bits are subp_declared, above.)
// Force 4:3 Subpics (P1O[15]) debug override: advertise a 4:3/LETTERBOX display so a
// disc that authors mode-specific subpicture streams serves its 4:3-mode art. MiB
// "visual commentary" is the motivating case (logical subp 3: wide->0x23 warning,
// letterbox->0x24 = the real silhouettes/annotations). See memory
// mib-visual-commentary-letterbox-substream. Off = byte-identical to before.
wire        force_43_subp = status[15];
// The VM (in-title HLI / SetSTN) path and the user (gamepad B8) path both resolve a
// LOGICAL subpicture stream -> PHYSICAL substream via pgc->subp_control by display mode.
// SHARE one subp_ctl_ram read between them (routing is tight at ~90% ALM — a second
// mux failed to fit): pick the logical index first, then one lookup + one mapping.
wire        vm_owns_route = menus_on && vm_owns_sp && vm_spstn[6];
// clamped user index: by the stream count only when there is no PGC table (with
// one, the Subtitle button only ever lands on declared streams)
wire [4:0]  sp_user_log   = (!sp_tbl_ok && ({1'b0,sp_sel} >= subp_ntracks_w))
                            ? (subp_ntracks_w[4:0] - 5'd1) : sp_sel;
// "A MENU-DOMAIN PGC is loaded" -- the DOMAIN fact, named once so it cannot
// diverge from the map's domain gate below (issue #81: the context and the domain
// were two readings of one idea, and only one of them was about the domain).
wire        menu_dom_live = menus_on && menu_active;
// "This subpicture resolution is for a MENU" -- the CONTEXT, which is WIDER: a
// title-domain game/motion menu (sp_menu_early) is a menu context in the TITLE
// domain, so this is deliberately NOT menu_dom_live.
wire        menu_sp_ctx   = menu_dom_live || sp_menu_early;
// A MENU context (menu-domain menu, or an in-title multi-button game menu like
// Scene It) resolves LOGICAL stream 0 -- but through the map, not as a constant.
// DVD-FORK FIX (issues #60/#61): this used to short-circuit to physical 0.
// ---- FORCED SUBTITLES (2026-10-03, PR #151; docs/subpicture.md) ----
// A set-top player with subtitles OFF still decodes the title's subpicture stream
// and shows the units marked FORCED (0x00 FSTA_DSP) -- typically one translated line
// of foreign-language dialogue. Which stream: SPRM2's number with its display bit
// ignored, else the FIRST stream the PGC declares -- exactly libdvdnav's
// vm_get_subp_active_stream (it returns that stream with bit 7 = "only let Forced
// display show", DVD_DOMAIN_VTSTitle only). SPRM2 defaults to 62 ("none") and most
// films never SetSTN it, so the FALLBACK is the common path, not the exception --
// it is also what makes this work with Disc Menus off (no VM, SPRM2 = 62).
//
// fs_route is the third way the title's subpicture stream gets routed. It is
// defined as "none of the display-ON terms of sp_route_en", so it can never
// change what a display-on path shows: a SetSTN display-on (vm_owns_route), the
// Scene It menus (sp_menu_early) and menu domains are all excluded by
// construction. spu_decode.forced_only = fs_route.
//
// DVD-FORK FIX (issue #178): an armed in-title HLI (in_title_hli) is NOT a
// display-on term. It used to be, for The Matrix's white rabbit, and it then
// routed the USER's stream with the decoder showing every unit: on Dinosaur,
// whose feature carries a single-button HLI almost throughout, subtitles off
// (no SetSTN, or the Subtitle button stepped to OFF) showed the full English
// SDH track. libdvdnav has no such term -- with SPRM2's display bit clear in the
// title domain it returns the stream with bit 7, forced-only, button or not --
// and the button graphics are FSTA_DSP units (The Matrix: 146/146 in its HLI
// VOBUs), so the forced route still shows them. Multi-button in-title menus keep
// sp_menu_early, a display-on path.
//
// All 32 streams since PR #152 (subp_declared / subp_first_decl are the
// table state declared ahead of the Subtitle-button logic).
// SPRM2's stream, when it names a declared stream 0..31 (62/63 = none/forced are
// not streams: bit 5 set); the VM only drives it with Disc Menus on.
wire        fs_vm_ok  = menus_on && !vm_spstn[5] && subp_declared[vm_spstn[4:0]];
wire [4:0]  fs_log    = fs_vm_ok ? vm_spstn[4:0] : subp_first_decl;
// Every display-ON term of sp_route_en below, named once so the forced route is
// derived from what selects the display path rather than restating it.
wire        sp_disp_on = sub_on | (menus_on && menu_active)
                       | (menus_on && vm_owns_sp && vm_spstn[6])
                       | sp_menu_early;
wire        fs_route  = ~sp_disp_on & pgc_ctl_valid & pgc_dom_tt & subp_any_decl;

wire [4:0]  sp_sel_log    = menu_sp_ctx  ? 5'd0 :
                            vm_owns_route ? vm_spstn[4:0] :
                            fs_route      ? fs_log        : sp_user_log;
// THE 32 subp_control WORDS, in a block RAM (PR #152). Two 32-word tables
// in flops plus a 32:1 x 32-bit read would cost ~1,000 registers and a wide mux at
// ~3 % ALM headroom; the routing note below already records one 16:1 mux that
// failed to fit. Written by the reader's pgc_ctl walk, read ONCE per cycle at the
// shared logical index with a registered address, so subp_ctl_sel is one cycle
// behind sp_sel_log -- the logical stream changes on a key press or a SetSTN,
// never in a cycle-critical way. (The table load itself: pgc_ctl_valid rises the
// cycle the last word lands, so for one cycle the read of THAT word can be the
// previous PGC's; the substream filter is off-by-one-cycle at worst.)
// Kept out of every reset block so altsyncram infers -- grep DVD.map.rpt for
// "subp_ctl_ram" after a build.
(* ramstyle = "M10K" *) reg [31:0] subp_ctl_ram [0:31];
reg  [31:0] subp_ctl_sel_q;
always @(posedge clk_sys) begin
    if (pgc_ctl_we && !pgc_ctl_waddr[5]) subp_ctl_ram[pgc_ctl_waddr[4:0]] <= pgc_ctl_wdata;
    subp_ctl_sel_q <= subp_ctl_ram[sp_sel_log];
end
wire [31:0] subp_ctl_sel  = subp_ctl_sel_q;
// Does the loaded PGC declare ANY subpicture stream? This is what separates "the
// table does not offer this stream" from "there is no table".
wire subp_any_present = subp_any_decl;
// 16:9 display mode: override -> letterbox; else Crop=pan&scan, Letterbox=letterbox,
// else wide (Fit/HDMI anamorphic — the common case; O[4:3] refines it, HW-tunable).
// ⚠ reads aa_osd_sel, NOT status[4:3]: the B15 Aspect button overrides that
// value, and if the subpicture variant kept following the raw OSD bits the
// subtitles would be laid out for an aspect the picture is no longer in.
wire [1:0]  sp_disp_mode = force_43_subp         ? 2'd1 :
                           (aa_osd_sel == 2'd3) ? 2'd2 :
                           (aa_osd_sel == 2'd2) ? 2'd1 : 2'd0;
// ONE shared display-mode wire for the subpicture VARIANT and nav_pci's BUTTON
// GROUP. A menu forces wide for both: this core composites in source space and
// scales the composite, so the disc's pre-letterboxed variant would letterbox
// TWICE -- and driving both consumers from one wire makes it structurally
// impossible for the art and the rects to come from different presentations
// (the HW round-1 lesson recorded at nav_pci's .disp_mode below).
wire [1:0]  sp_disp_mode_eff = menu_sp_ctx ? 2'd0 : sp_disp_mode;

// Which aspect the subpicture variant is resolved against. Menu-domain menu:
// the menu's VTSM/VMGM V_ATR (as before, via ar_wide_auto_eff). In-title menu:
// the TITLE VTS's own IFO attribute, which is what libdvdnav reads in
// DVD_DOMAIN_VTSTitle. Everything else: unchanged.
wire        sp_map_wide = sp_menu_early && !menu_dom_live ? title_ar_wide_w
                                                          : ar_wide_auto_eff;

wire [4:0]  sp_phys_streamN;
wire        sp_stream_absent;
subp_stream_map u_subp_map (
    .map_valid    (pgc_ctl_valid),
    .dom_tt       (pgc_dom_tt),
    // DVD-FORK FIX (issue #81): this was `menu_sp_ctx` -- the menu CONTEXT -- and
    // the module read it as "the table must be the MENU domain's". An in-title
    // game/motion menu is a menu context whose table is the TITLE's, so the gate
    // rejected a perfectly good table and fell back to the logical index. What the
    // gate actually needs is the domain the player is IN.
    .menu_dom     (menu_dom_live),
    .logical      (sp_sel_log),
    .ctl_sel      (subp_ctl_sel),
    // A menu's aspect is the MENU's own IFO V_ATR, not the decoded stream's -- and
    // that is true of a TITLE-domain menu too (issue #81). libdvdnav's
    // vm_get_video_attr() returns vtsi_mat->vts_video_attr in DVD_DOMAIN_VTSTitle,
    // so a conforming player resolves an in-title PGC's subpicture variant against
    // VTS_V_ATTR@0x200; we used the MPEG sequence header there, and DVD menus are
    // routinely authored 16:9 anamorphic with a 4:3 sequence-header code -- which
    // would take the [28:24] field (usually 0) and leave the highlight with
    // nothing again. Scoped to the MENU context only: every other path, the
    // white-rabbit SetSTN included, keeps the HW-proven ar_wide_auto_eff.
    .wide         (sp_map_wide),
    .disp_mode    (sp_disp_mode_eff),
    .any_present  (subp_any_present),
    .phys_streamN (sp_phys_streamN),
    .stream_absent(sp_stream_absent)
);

// ---- USER-SELECTED STREAM THE PGC DOES NOT DECLARE (2026-09-08) --------------
// Only the USER path, mirroring sp_track_eff's own condition below: the menu and VM
// paths resolve a stream the disc itself selected, so an absent entry there is a
// different question (and menu PGCs were NOT in the sweep that bounded this).
//
// The reported case: The Matrix's white-rabbit PGC declares logical 1 only. Pressing
// the Subtitle button releases the VM's claim (vm_owns_sp above), the user path
// resolves logical 0 by RAW INDEX to 0x20 -- the real subtitle stream -- and it is
// then drawn with that PGC's palette, whose three opaque subtitle classes are all
// Y=128. The text renders as one flat grey with no outline. Showing nothing is what
// a conforming player does; showing it illegibly is our own invention.
// Bound: 3 title PGCs in a 221-disc/22,733-PGC sweep (see subp_stream_map.sv).
wire sp_user_absent = sp_stream_absent & ~(menu_sp_ctx | vm_owns_route | force_43_subp | fs_route);
// The USER's stream is the one displayed: the complement of sp_track_eff's select
// below. Read by the overlay context (sp_ctx_mapped_w). The same four terms as that
// mux -- tools/check_subp_ctx_wiring.py proves the two sets equal.
wire sp_user_path   = ~(menu_sp_ctx | vm_owns_route | force_43_subp | fs_route);

// VM streams ALWAYS map (in-title HLI). The user path maps only under Force 4:3 Subpics
// (a user-selected commentary track -> its letterbox physical substream, MiB logical 3 ->
// 0x24, instead of the raw index -> 0x23 warning); the 3-bit ps_demux substream_id[2:0]
// match stays unambiguous here (active substreams 0x20/21/22/23/24 -> 0/1/2/3/4). Off =
// user path byte-identical (raw clamped logical index).
// An in-title multi-button game menu (Scene It, and the motion menus of
// Aniki mon Frere / BROTHER) is a MENU: its highlight rides LOGICAL subpicture
// stream 0 like a menu-domain menu (sp_sel_log above), and resolves through the
// same map (it is a title-domain PGC, so subp_ctl_ram is already populated for it
// and ar_wide_auto_eff == ar_wide_auto there).
// ⚠ THAT LAST CLAUSE WAS FALSE FROM THE DAY IT WAS WRITTEN UNTIL issue #81: the
// map's domain gate was handed the menu CONTEXT and required a menu-DOMAIN table,
// so this path always fell back to the logical index. It resolves through the map
// now because the gate tests the domain the player is in (subp_stream_map.menu_dom).
// DVD-FORK FIX (issues #60/#61): menus were pinned to PHYSICAL 0 here. On a disc
// whose menu PGC maps logical 0 to a non-zero physical id for the presented
// display mode, that filtered the wrong substream, decoded no subpicture, and
// left the button highlight with nothing to recolour. The map falls back to the
// logical index whenever the table is absent, mid-parse or from the other
// domain, so every disc that worked before is byte-identical.
// fs_route resolves through the map like the VM path: a forced stream is a logical
// number, and libdvdnav maps it by display mode exactly as it maps SPRM2.
wire [4:0] sp_track_eff  = (menu_sp_ctx | vm_owns_route | force_43_subp | fs_route)
                           ? sp_phys_streamN : sp_user_log;

// =========================================================================
// DVD-FORK (live output-mode switch — built for Interlaced Out Auto, now serving the
// Video Output OSD toggle): a LIVE interlaced<->progressive mode change must
// re-init the pipeline the same way loading an ISO does. Flipping the modeline mid-title
// re-kicks the register walk (emu ~2240) but the decoder/ascal keep running in the old
// raster (observed on HW: toggling the fields mode mid-playback stayed progressive; setting
// it BEFORE load worked because the pipeline cold-starts into the mode).
//   il_switch therefore drives the FULL seek-equivalent flush, NOT just the VBUF flush:
//   - seek_flush -> vbuf_flush_dec : the decoder discards its buffered bitstream and
//     re-locks on the next sequence header, picking up the new interlaced/deinterlace regs
//     (the raster actually changes).
//   - load_flush -> pipe_rst_n : resets ps_demux/ac3_reframer AND av_sync (a FRESH STC
//     anchor) + re-arms the STD mux-lead hold so the first post-switch frame is deferred
//     until audio catches up.
//   - aud_flush  -> aud_rst_n : resets audio_ring + dvd_audio_decode so the queued audio
//     backlog is discarded and re-phases to the new video position.
//   VBUF-flush-ONLY (the first version) jumped video ~1 s FORWARD (discarded buffer) while
//   audio kept its backlog and av_sync kept its old anchor (av_sync only re-anchors on a
//   DEMUX vid_pts jump, and the demux front is continuous through a vbuf flush) => audio ran
//   ~1 s LATE under Auto (On/Off never flush mid-stream, so they stayed synced). The full
//   flush is exactly what a chapter seek does (HW-confirmed synced); the only difference is
//   the reader doesn't jump, so ps_demux re-hunts to the next pack boundary within the vbuf
//   re-lock glitch. Since the 2026-09-02 consolidation il_eff changes ONLY on an OSD edit
//   of Video Output (the det_video Auto detector is gone; Auto is ini-static), so this
//   fires at user rate. il_switch is a one-clk_sys-cycle pulse. See docs/interlaced_auto.md.
// Declared here (above CLIP-LOAD FLUSH) so it precedes its use in load_flush/aud_flush.
reg       il_eff_q = 1'b0;
wire      il_switch = il_eff ^ il_eff_q;
// DVD-FORK (native 240p): the same edge, for the raster's other shape. It rides
// mode_realign alongside il_switch (see the instantiation) rather than flush_ctl.
// ⚠ p240_eff is DEBOUNCED upstream in dvd/pal_detect.sv -- a ~0.5 s sustained
// disagreement is required to change an established verdict -- which is what makes an
// edge here safe to act on at all. Do not re-derive this from a raw size compare.
reg       p240_eff_q = 1'b0;
wire      p240_switch = p240_eff ^ p240_eff_q;
// ⛔ FILM-RASTER SWITCH — ATTEMPTED AND REVERTED (2026-08-28). A filmp_eff XOR edge
// briefly drove mode_switch here (full flush trio on a live film engage/disengage, to
// fix the menu->film constant skew). ON HW IT BROKE T2's menu->Play logo chain: the
// Dolby/THX logos flap the cadence detector, and each flap fired the trio at an
// ARBITRARY mid-stream byte position (no reader jump = no VOBU re-alignment, unlike a
// chapter seek). Repeated mid-parse flushes yielded garbage sequence headers (186-wide
// resolution popups), a garbage 576-line parse flipped pal_eff (25 Hz), and pal_eff
// feeds back into film_want -> another filmp_eff edge -> another flush = a self-
// feeding corruption/strobe loop. il_switch is only safe because il_eff changes
// ~once/title. Do NOT re-add a bare filmp edge here. The proper fix is the early-
// film-detect feature (parse-front sniffer seeds the detector during the load hold so
// the raster is right BEFORE display; a mid-title film_switch then needs hold-
// suppression + a post-discontinuity holdoff, TB'd in flush_ctl_tb) — see
// docs/film_24p_plan.md §13.
// ★ AMENDED 2026-09-03 (issue #42). The paragraph above is still the right account of
// WHAT the trio does; what it got wrong is WHEN. "The full flush is exactly what a chapter
// seek does; the only difference is the reader doesn't jump" turned out not to be a
// harmless difference: with a disc playing, a mid-title Video Output change could freeze
// the decoder on a malformed frame with no self-recovery, on EITHER standard, and a
// chapter seek cleared it. The reader not jumping IS the bug -- the decoder resumed
// mid-VOBU with no GOP boundary to re-lock on, the same failure the film edge below hit.
// So il_switch no longer drives flush_ctl directly: dvd/mode_realign.sv turns it into a
// reader seek at the current VOBU and lets the resulting seek_ack drive the trio, which
// makes a mode switch byte-identical to a chapter jump. mode_switch below is now only the
// FALLBACK (menus, a raw .m2v, no trustworthy playhead, or an unacknowledged seek), where
// it behaves exactly as it always did.
always @(posedge clk_sys) begin
    if (~reset_n) begin il_eff_q <= 1'b0; p240_eff_q <= 1'b0; end
    else          begin il_eff_q <= il_eff; p240_eff_q <= p240_eff; end
end

// =========================================================================
// MODE-SWITCH READER RE-ALIGN — dvd/mode_realign.sv (issue #42). Design, the
// coalescing rule, the stale-playhead trap and the deferral window: its header.
wire       mode_switch;                 // the in-place FALLBACK trio (see above)
wire       sw_blank;                    // hold the picture black across a mode switch
// realign_pend is deliberately UNCONNECTED today. It exists for the round-2 lever
// docs/single_raster_analog.md §6.5 describes: if hardware still freezes, gate il_out on
// ~realign_pend so the modeline walk and the flush land together on the VOBU boundary.
// Keeping it out of the netlist now is the point -- one behavioural delta per HW round.
wire       item_win;                    // a play item's first picture is still to come
wire       realign_pend;                // an arm is open (see above)
wire load_flush, aud_flush, aud_resync, seek_flush, mount_flush, soft_flush;
reg  aud_disc_rephase;   // content PTS jump -> audio-only re-phase (driven below, beside the anchor CDC)
wire aud_resync_req;     // dvd_audio_decode: its latched re-time head is stale -> audio-only re-phase
wire aud_anchor_disc;    // = rephase_req below: a display CONTENT jump -> dvd_audio_decode step 8
wire pipe_rst_n, aud_rst_n;
// LINEAR-STREAM JUNCTION (issue #188): the controller is beside vbuf_empty, below.
wire dmx_jn_wait;        // ps_demux: parked after a 0xB9 on a linear stream
wire dmx_jn_go;          // one clk: release it (the next stream starts)
wire lin_junction;       // one clk: the drained junction's flush -> flush_ctl
mode_realign mode_realign_i (
    .clk             (clk_sys),
    .tick             (tick10),
    .rst_n           (reset_n),         // NOT pipe_rst_n: the arm must survive its
                                        // own load_flush
    // DVD-FORK (native 240p): a p240 engage/disengage changes the raster under live
    // content exactly as an il_eff change does, so it takes the SAME route -- a reader
    // seek to the playhead's own VOBU, whose seek_ack drives the flush trio, making the
    // switch byte-identical to a chapter jump. ⛔ NEVER straight into flush_ctl: an
    // in-place flush lands mid-VOBU with no GOP boundary to re-lock on (issue #42), and
    // a content-derived edge doing that repeatedly is the reverted film-switch loop.
    // Edges COALESCE here (mode_edge is an edge on a level), so even a pathological
    // flap costs one re-align, not one per toggle.
    .mode_edge       (il_switch | p240_switch),
    // in_title deliberately does NOT exclude in_title_menu (unlike scrub_ctrl): that
    // gate exists because the D-pad is contested there, and an OSD edit contests
    // nothing. Title content is streaming, so a re-align is both valid and wanted.
    .in_title        ((cell_ready || lin_seek_ok_w) && !menu_active),
    .dvd_mode        (cell_ready),
    .lin_mode        (lin_mode_w),
    .still_active    (still_active),    // parked on a still: nothing to re-align
    .parked          (it_end_w),        // a VCD play item's end: nothing to re-align, and nothing to flush
    .hold_freeze     (hold_freeze),
    .nav_flush       (load_flush),      // clears nav_dsi => the playhead goes stale
    .dsi_commit      (dsi_commit),
    .dsi_stream      (ps_dsi_valid),
    .dsi_nv_pck_lbn  (dsi_nv_pck_lbn),
    .lin_blk         (lin_blk_w),
    .seek_ack        (seek_ack),
    .jump_ack        (jump_ack),
    .keep_vbuf       (keep_vbuf),       // a menu hop's ack is not a full trio
    .start_streaming (start_streaming),
    .item_start      (it_start_w),      // a VCD play item: its first picture may change the raster
    .video_live      (video_live_s2),   // clears the blank on the first new-mode frame
    .blank_en        (media_seen),      // never blank the boot idle screen
    .scrub_pulse     (seek_any_pulse),  // the scrub's seek, or a restore's landing (§10)
    .scrub_rbn       (seek_any_rbn),
    .seek_rbn_pulse  (seek_rbn_pulse),  // -> dvd_iso_reader (arbitrated)
    .seek_rbn        (seek_rbn),
    .mode_switch     (mode_switch),
    .item_win        (item_win),        // -> pal_detect, so a still's raster is right before it shows
    .realign_pend    (realign_pend),
    .sw_blank        (sw_blank)
);

// =========================================================================
// FLUSH / RESET TRIGGER MATRIX — dvd/flush_ctl.sv (extracted 2026-08-28 so the
// trigger matrix is testbenchable: bench/dvd/flush_ctl_tb.sv). The full design
// rationale moved with the code: CLIP-LOAD FLUSH scope (what pipe_rst_n does and
// deliberately does NOT reset), AUDIO-ONLY RE-SYNC (aud_resync), keep_vbuf
// audio-continuity (aud_flush gating), the SEEK VBUF FLUSH + the 2026-08-28
// mount/mode_switch flush-trio rule. Events in, ~64-cycle flush levels out.
// ⚠ Its mode_switch input is now the FALLBACK leg only (issue #42): the normal path for
// a raster-mode change arrives as seek_ack, from the re-align above. flush_ctl itself is
// unchanged -- rows [7]-[9] of bench/dvd/flush_ctl_tb.sv still describe this input.
flush_ctl flush_ctl_i (
    .clk             (clk_sys),
    .rst_n           (reset_n),
    .start_streaming (start_streaming),
    .seek_ack        (seek_ack),
    .jump_ack        (jump_ack),
    .mode_switch     (mode_switch),
    .aud_switch      (aud_switch),
    .keep_vbuf       (keep_vbuf),
    .jump_cross      (jump_cross),        // menu<->title crossing: gates soft_flush
    .load_flush      (load_flush),
    .aud_rephase_req (aud_resync_req),     // the audio decoder's stale-latch verdict -> audio-only re-phase (docs/nonseamless_audio.md 4a step 6)
    .cell_seamless   (cell_seamless),      // ...unless the author says this cell continues the last one
    .lin_junction    (lin_junction),       // a drained linear-stream junction: aud + seek flush, no load flush (issue #188)
    .aud_flush       (aud_flush),
    .aud_resync      (aud_resync),
    .seek_flush      (seek_flush),
    .mount_flush     (mount_flush),
    .soft_flush      (soft_flush),        // mount OR menu<->title CROSSING jump -> decoder soft reset (docs/quant_matrix.md §11)
    .pipe_rst_n      (pipe_rst_n),
    .aud_rst_n       (aud_rst_n)
);
// On a keep_vbuf menu transition the audio ring is NOT reset (audio-continuity), so tell it
// to DROP the splice frames (truncated old + ps_demux/reframer re-sync garbage) that would
// otherwise decode as a pop/blip (MiB/Matrix root-menu transitions). §5d.
wire aud_drop_pulse = (jump_ack | seek_ack) & keep_vbuf;
// DVD-FORK (menu-hop zero stuffing, docs/quant_matrix.md 13q/13r): EVERY jump
// or seek ack is a junction where the outgoing stream is cut at an arbitrary
// byte and the landing's 00 00 01 B3 follows -- a keep_vbuf hop (no VBUF
// flush) and a flushing jump/seek alike (11: the flush leaves the parser frozen
// mid-picture). Both can eat the landing's sequence header; both get the zero
// run. ⚠ NOT gated on keep_vbuf: Harry Potter Interactive's Player Mode screen
// (13r) is a title->title jump = a flush with no soft reset, and it fried
// (blocky) at 7 of 12 swept flush positions until the run covered it too.
wire es_stuff_arm  = jump_ack | seek_ack | seg_ack_w;
// The AC-3/DTS/MP2 REFRAMERS' reset (rf_rst_n): the core reset, an audio-track switch
// (aud_realign_q, above), and a HARD AUDIO FLUSH (rf_flush_q) -- never pipe_rst_n, and
// never a keep_vbuf hop.
// - NOT on a keep_vbuf hop: the audio ring rides through it (audio-continuity), and
//   resetting the reframer while KEEPING the ring pushed one MIS-ALIGNED AC-3 frame into
//   the preserved ring = the "static pop" leaving a root menu (MiB/Matrix). aud_flush is
//   gated ~keep_vbuf in flush_ctl, so rf_flush_q never fires there.
// - ON a hard flush (seek, flushing jump, mount, mode switch -- aud_flush, which also
//   resets the ring and decoder via aud_rst_n). ⛔ The old rule here was "reset_n ONLY:
//   on a real flush the ring is reset and only commits on the reframer's frame_start, so
//   the pre-lock bytes never become a committed frame". True of BYTES, false of a frame
//   START: ac3_reframer emits a start (stamped with the pending PES PTS) on the 0x77 of
//   its sync, and dts_reframer then holds that start in its 4-byte pipeline until four
//   more audio bytes arrive. A flush that lands with a start in there -- MiB's title
//   authors 12.5 % of its AC-3 packs to end exactly 3 bytes after a sync -- keeps it
//   across the flush; the landing's first bytes push it out, and the fresh ring commits
//   it as its FIRST frame, carrying the OLD position's PTS. dvd_audio_decode latches that
//   as play_pts; after a backward seek it is ~20 s in the future, so audio waits for the
//   ~2.5 s arm_timer fallback, the full ring backpressures the demux, and the picture
//   starves (~1.2 s held, then ~1 s behind until the next seek). docs/dvd_nav.md §2h
//   "The stale audio PTS"; gate bench/dvd/run_seek_rf_pts.sh, tools/check_rf_flush_wiring.py.
// - NOT on aud_resync (a track switch's gentle half, #141's in-band re-time): the byte
//   stream is continuous there, so a start held in the pipeline belongs to the timeline
//   that keeps playing; resetting mid-frame would only drop bytes into a live ring.
// Registered: it drives async resets and aud_flush is a counter compare. It re-uses the
// existing rf_rst_n net (one more LUT input), not pipe_rst_n's congested fanout.
reg rf_flush_q;
always @(posedge clk_sys or negedge reset_n)
    if (!reset_n) rf_flush_q <= 1'b0;
    else          rf_flush_q <= aud_flush;
wire rf_rst_n = reset_n & ~aud_realign_q & ~rf_flush_q;
// ...and the landing's audio must START ON A REAL FRAME. With the reframers reset,
// ac3_reframer is unlocked and takes the first 0B77 it sees; the landing's first audio
// PES begins with the TAIL of a frame that started before it, and a stray in-payload
// 0B77 there (5 of 817 AC-3 PES in a MiB slice, docs/fabric_audio.md) became a garbage
// first frame -- a click after the seek. ps_demux already knows how to start on a real
// frame (aud_realign -> rlgn_pend -> skip to the PES's first_access_unit_pointer, the
// track-switch path), but a flush holds it in reset (pipe_rst_n) and rlgn_pend resets
// to 0. So: latch that a HARD audio flush happened, and hand the demux ONE aud_realign
// cycle on the first clock it runs after pipe_rst_n releases. aud_flush always lies
// inside load_flush (same triggers, same 64 cycles; a keep_vbuf hop can only extend
// load_flush), so the latch is set before the release and the pulse cannot be eaten by
// the reset. A keep_vbuf hop raises no aud_flush: that path is unchanged.
// docs/dvd_nav.md §2h "The stale audio PTS"; gate bench/dvd/run_seek_rf_pts.sh.
reg dmx_rlgn_arm;
always @(posedge clk_sys or negedge reset_n)
    if (!reset_n)        dmx_rlgn_arm <= 1'b0;
    else if (aud_flush)  dmx_rlgn_arm <= 1'b1;
    else if (pipe_rst_n) dmx_rlgn_arm <= 1'b0;
wire dmx_rlgn_go = dmx_rlgn_arm & pipe_rst_n;   // one cycle: the demux's first after the flush

// MENU VBUF CAP (docs/dvd_menu_refinements.md §5d): the "leaving a video menu lags"
// symptom is the display trailing the parse by the KEPT video-buffer depth (keep_vbuf).
// Rather than FLUSH that backlog (Snappy - cuts T2 transition animations), simply stop
// the reader from running so far ahead WHILE A MENU IS ACTIVE: throttle it whenever the
// decoder's compressed buffer is over ~384 KB. The buffer stays shallow, so a menu->menu
// transition has only a short backlog to play out (small lag) yet is NOT flushed (the
// authored transition still decodes continuously). Menus are low-bitrate so a shallow
// buffer doesn't starve video. `menu_vbuf_over` is
// assigned from the framestore tap further down (declared here for the reader_busy gate);
// hysteresis 0x30 on / 0x18 off ~= 384/192 KB. Now UNIVERSAL (the Snappy/Smooth toggle was
// removed once HW confirmed this keep+cap behaviour works on every disc) - always throttle
// while a menu is active.
//
// ★ MENU-AUDIO STALL GRAIN (Thayer's Quest ~3 Hz menu-audio skipping, 2026-08-04).
// The original assumption above — "audio rides the throttle's brief oscillations via
// its ring" — is FALSE on a just-in-time mux: Thayer authors its audio only ~33 ms
// ahead of its delivery schedule (normal discs: 470-667 ms), so the ring cushion at
// the cap is small and the ORIGINAL release point (drain 0x30 -> 0x18 = a ~250 ms
// full-stream stall per cycle) outlasted it. HW-measured (osd_read on the
// DEBUG_OVERLAY build): stream feed halted one 100 ms sample in three (VBUF sawtooth
// in the hysteresis band), audio ring pinned at 0, zero drops/decoder resets = pure
// supply starvation at a metronomic ~3.3 Hz.
//
// FIX v3 = keep the cap + a RING-FLOOR ESCAPE VALVE. Quantitatively (byte-level
// interleave scan, per-cell monotonic): Thayer's audio sits up to ~+122 KB (p90
// +42 KB) BEHIND its concurrent video in the stream, and the intro's bitrate is
// high, so the 0x30 cap ≈ only ~0.3 s of demux-front lead — minus the interleave
// lag and the audio decode pipeline's hold, the equilibrium ring cushion lands at
// ~ZERO: the cap sits exactly at this disc's viability threshold (v2's finer stall
// grain alone couldn't save it — solid audio only until the VBUF first reached the
// cap, ~3 s). MiB/T2 menus are low-bitrate with generous interleave margin, which
// is why the cap never hurt them.
//
// So: when menu audio is LIVE (retriggerable ~0.7 s window on rf_aud_valid) AND the
// ring is LOW (< 6 committed frames, hysteresis to 12), the cap releases until the
// ring recovers. Self-adjusting: discs with margin never trip the floor (full §5d
// polish, cap-only); a tight-mux/high-rate menu holds its VBUF slightly above the
// cap — exactly as much extra lead as its interleave needs, bounded (~6 frames of
// audio ≈ a few hundred KB of stream per release burst), and VBUF-full (the v1
// failure) remains impossible.
//
// ⛔ REJECTED (HW 2026-08-04): v1 = menu_aud_live alone DISABLING the cap while
// audio flows. Most menus have music, so the cap died everywhere (~1 s sluggish
// transitions + highlight-before-image regressions), and the free-running VBUF hit
// TRUE FULL in ~10 s — in that regime the shared stream is video-paced at the
// vbuf-write stall and the ring has no restoring force (drained once, parked at 0,
// permanent skipping). The cap must stay engaged; only a BOUNDED, ring-closed
// release is safe.
reg [6:0]  menu_aud_tmr;                       // ~0.7 s, in tick10s
wire       menu_aud_live = (menu_aud_tmr != 7'd0);
always @(posedge clk_sys) begin
    if (!reset_n)                   menu_aud_tmr <= 7'd0;
    else if (rf_aud_valid)          menu_aud_tmr <= 7'd70;
    else if (tick10 && menu_aud_live) menu_aud_tmr <= menu_aud_tmr - 7'd1;
end
reg  aud_ring_low;                             // hysteresis: <6 frames low, >=12 ok
always @(posedge clk_sys) begin
    if (!reset_n)                          aud_ring_low <= 1'b0;
    else if (aud_frames_avail <  16'd6)    aud_ring_low <= 1'b1;
    else if (aud_frames_avail >= 16'd12)   aud_ring_low <= 1'b0;
end
reg  menu_vbuf_over;
wire menu_vbuf_throttle = menus_on & menu_active & menu_vbuf_over &
                          ~(menu_aud_live & aud_ring_low);
// ★ GLOBAL VBUF SOFT CEILING (v4, 2026-08-05 — the row-27 verdict). The one regime
// that must NEVER be reached is VBUF hard-full: the demux jams mid-PES on its video
// output (row 27: FIFO stall, sticky, permanent), the ring backpressure never gets
// to engage, and the audio ring bleeds to 0 with no restoring force — measured on
// BOTH Thayer menus (v3 floor released the cap, VBUF crept 110->241->255 in ~16 s,
// then the jam killed audio permanently) and Thayer titles (steady state = vbuf 255
// FIFO for most of gameplay). A reader-side stall at 0xE0 (release 0xD8: an ~8-unit
// ~60-100 ms drain, short enough for the ring to ride through) keeps the front
// regulated at sector granularity instead of the jam's uncontrolled granularity.
// Normal discs never get here (the ring backpressure regulates at ~0x50-0x9B);
// Thayer-class menus park at the ceiling: transitions on THOSE menus are slower
// (~1.5-2.5 s backlog) but the audio is correct — the accepted trade. See
// docs/dvd_menu_refinements.md §5d.
localparam [7:0] VBUF_HARD_ON  = 8'hE0;
localparam [7:0] VBUF_HARD_OFF = 8'hD8;
reg  vbuf_hard_over;
always @(posedge clk_sys) begin
    if (!reset_n)                              vbuf_hard_over <= 1'b0;
    else if (vbuf_fill_s1 >= VBUF_HARD_ON)     vbuf_hard_over <= 1'b1;
    else if (vbuf_fill_s1 <  VBUF_HARD_OFF)    vbuf_hard_over <= 1'b0;
end
// CD-DA/WAV mode: the ONLY consumer is the PCM pair FIFO, so its almost-full
// tap is the whole backpressure story — the video-side terms would reference
// a pipeline this mode never feeds.
wire reader_busy = cdda_mode_w ? cdda_afull_w
                 : (fifo_almost_full | menu_vbuf_throttle | vbuf_hard_over);

// SEEK VBUF FLUSH — now generated inside flush_ctl (see the trigger-matrix
// instantiation above): a title transport seek / menu->title jump (~keep_vbuf),
// a raster-regime switch (mode_switch), or a file mount (2026-08-28) discards
// the decoder's ~1 s compressed cushion so the picture jumps with the audio.
// Full rationale (incl. the mount flush-trio post-mortem and the keep_vbuf
// menu-transition suppression) lives in dvd/flush_ctl.sv. Here we only 2-FF the
// clk_sys level into clk_dec to drive mpeg2video.vbuf_flush.
reg vbuf_flush_s1, vbuf_flush_dec;
always @(posedge clk_dec) begin
    vbuf_flush_s1  <= seek_flush;
    vbuf_flush_dec <= vbuf_flush_s1;
end

// DISC-MENU STILL (Phase 2): while the reader parks on an authored menu still
// (still_active, clk_sys), suppress the decoder WATCHDOG only - the decoder
// must keep decoding its buffered tail (which ends on the authored still
// frame), then starve gracefully with the last frame on screen. Deliberately
// NOT the full 4-hold pause set: freezing the governor here would hold a frame
// ~1 s of buffered video too early (the transport-seek lesson in reverse), and
// the drop-debt controller already ignores starvation lates (bitstream_ok
// gate). Audio drains to natural silence; av_sync re-anchors on the exit jump.
reg still_s1, still_dec;
always @(posedge clk_dec) begin
    still_s1  <= still_active | it_end_w;    // and a VCD menu's still, held at its item's end
    still_dec <= still_s1;
end

wire streamer_active;

// DVD-FORK: dvd_iso_reader replaces mpg_streamer. Same output contract and sd_*
// bus; adds in-fabric DVD-Video ISO9660 navigation (finds VIDEO_TS, plays the
// largest VTS = main feature). A non-ISO image (no CD001) auto-falls back to the
// old linear whole-file streaming, so .VOB/.mpg/.m2v playback is unchanged.
// No HPS daemon: the sd_* block interface is random-access, so the reader drives
// sd_lba to any sector of the mounted image itself. See docs/dvd_nav.md.
wire        iso_mode_w;

dvd_iso_reader dvd_iso_reader_inst (
    .clk            (clk_sys),
    .rst_n          (reset_n),
    // the firmware's parse jobs (docs/firmware_model.md 4d), through fw_io_inst's window
    .rw_stb         (fw_rw_stb),
    .rw_we          (fw_rw_we),
    .rw_addr        (fw_rw_addr),
    .rw_wdata       (fw_rw_wdata),
    .rw_ack         (fw_rw_ack),
    .rw_rdata       (fw_rw_rdata),
    .fw_open        (),
    .fw_bad         (rd_fw_bad),
    .toc_w          (rd_toc_w),
    .toc_wk         (rd_toc_wk),
    .lin_asp        (rd_lin_asp),

    .start          (start_streaming | stop_restart),
    .file_size      (current_file_size),
    .lu_lang_pref   (player_lang),        // OSD Player Language -> menu-LU match
    .title_sel      (dbg_title_vts),      // Debug "Title VTS" picker: 0=Auto, else VTS #
    .vbuf_empty     (vbuf_empty),         // one term of the natural-transition drain gate
    .aud_drained    (aud_drained_w),      // ...and the audio half of it (dvd/aud_drain.sv)
    // Authored cell duration: display-referenced cell clock. Same tick av_sync
    // advances the STC with (one pulse per displayed image); disp_fps resolves
    // the active raster rate incl. the Film 24p/25p modes.
    .disp_tick      (av_refresh_tick),
    // Standard Convert's analog path: a PAL source on the 59.94 Hz raster is 62.5 refreshes per
    // authored second at the slowed STC. 62 overcounts, so cell_secs can only under-hold.
    .disp_fps       (std_conv_an ? 6'd62 :
                     film24_eff ? 6'd24 : film25_eff ? 6'd25 :
                     pal_eff    ? 6'd50 : 6'd60),

    .seek_pulse     (seek_pulse_mux),     // gamepad chapter seek | VM cell links
    .seek_cell      (seek_cell_mux),
    .seek_natural   (seek_natural_mux),   // Phase B: VM CELL/POST-verdict seek
    .seek_rbn_pulse (seek_rbn_pulse),     // gamepad time scrub (DSI fwda/bwda)
    .seek_rbn       (seek_rbn),
    // ...qualified as a TIME seek when it is a fired D-pad gesture's (issue #127).
    // scrub_seek_pulse, NOT seek_rbn_pulse: mode_realign's own re-align seeks share
    // that output and are sector seeks.
    .seek_tm_req    ((scrub_seek_pulse & (dpad_tm_v | scrub_tm_req)) | rst_seek_pulse),
    .seek_tm_secs   (rst_seek_pulse ? rst_seek_secs : dpad_tm_v ? dpad_tm_s : scrub_tgt_secs),
    .tmap_used      (tmap_used_w),
    .tmap_fell      (tmap_fell_w),
    .ifo_bup_vmg    (ifo_bup_vmg_w),
    .ifo_bup_vts    (ifo_bup_vts_w),
    .ifo_nogood     (ifo_nogood_w),
    .vmgm_probed    (vmgm_probed_w),      // audit 10b: the Title-entry probe ran
    .vmgm_title_ok  (vmgm_title_ok_w),    // ...and found a VMGM Title menu
    .dvd_video      (rdr_dvd_video_w),    // VIDEO_TS.IFO found: the OSD shows Save State
    .chap_pulse     (chap_pulse),         // gamepad chapter skip (B2/B3)
    .chap_dir       (chap_dir),
    .chap_mag       (chap_mag),           // debounced burst magnitude (# chapters)
    .chap_at_start  (chap_at_start),      // prev: restart current chapter unless <5 s in
    .chap_edge      (chap_edge_w),        // -> dvd_vm.key_chedge (title edge, audit item 7)
    .chap_edge_dir  (chap_edge_dir_w),
    .still_off      (still_off_p),        // user Still off (UOP18): Play/Select, no buttons
    .angle_pulse    (angle_pulse),        // Phase 9: B6 = cycle camera angle
    .cur_angle      (cur_angle),
    .angle_count    (angle_count),
    .agl_vm         (vm_agln[3:0]),       // the disc's SetSTN AGLN choice
    .agl_vm_en      (vm_owns_angle),
    .vm_pre_done    (vm_pre_done),        // PRE has run -> the angle is settled
    .seek_ack       (seek_ack),
    .cur_cell       (cur_cell),
    .cell_ready     (cell_ready),
    .cell_seamless  (cell_seamless),

    .jump_pulse     (vm_jump_pulse),      // Phase 4: the DVD-VM owns all jumps
    .jump_domain    (vm_jump_domain),
    .jump_vts       (vm_jump_vts),
    .jump_pgcn      (vm_jump_pgcn),
    .jump_entry     (vm_jump_entry),
    .jump_cell      (vm_jump_cell),
    .jump_ttn       (vm_jump_ttn),
    .jump_pgn       (vm_jump_pgn),
    .jump_ptt       (vm_jump_ptt),
    .jump_natural   (vm_from_wait_w),     // Phase B: VM CELL/POST-verdict jump
    .jump_ttn_hint  (vm_jump_ttn_hint),   // a restore: keep the PGCN, take the title's map
    .jump_ack       (jump_ack),
    .keep_vbuf      (keep_vbuf),
    .jump_cross     (jump_cross),      // menu<->title crossing -> flush_ctl.soft_flush
    .pgc_loaded     (pgc_loaded),
    .pgc_error      (pgc_error),
    .menu_active    (menu_active),
    .still_active   (still_active),
    .cur_vts        (cur_vts),
    .cur_pgcn_o     (cur_pgcn_rd),
    .best_menu_vts  (best_menu_vts),
    .menu_btns_armed(hl_btns_armed),      // Phase 3: cell-loop heuristic (vm off)
    // Issue #176: buttons on screen OR on the way. Pending matters: the reader
    // reaches a cell's end ~a VBUF ahead of the display, where a window opening in
    // the cell's last second is still parsed-but-not-promoted.
    // Trick play (docs/trick_play.md): the walk, driven by the firmware's dvd/fw/trick.h.
    .trick_en       (trick_active),
    .trick_tier     (trick_tier),
    .trick_rev      (trick_rev),
    .trick_go       (trick_go),
    .trick_vobu     (trick_vobu_w),
    .trick_nav      (trick_nav_w),
    .trick_eltm     (trick_eltm_w),
    .trick_edge     (trick_edge_w),
    .trick_xcell_n  (trick_xcell_w),
    .cc_btns        (hl_btns_armed | hl_btns_pend),

    .vm_mode        (menus_on),           // Phase 4: the VM drives navigation
    .vm_adv         (vm_adv_w),
    .vm_replay      (vm_replay_w),
    .vm_cell_cmd    (vm_cell_cmd_w),
    .vm_pgc_end     (vm_pgc_end_w),
    .nat_wait_o     (nat_wait_w),         // Phase B: natural jump/seek gated
    .nav_ready_o    (nav_ready_w),
    .auto_vts       (auto_vts_w),
    .cell_count_o   (cell_count_w),
    .res_ttn        (res_ttn_w),

    // Phase-10 track enumeration (title VTS audio/subpicture stream attrs)
    .audio_ntracks  (audio_ntracks_w),
    .subp_ntracks   (subp_ntracks_w),
    .attr_a_sel     (aud_log),            // read out the EFFECTIVE audio track (popup + format notice)
    .attr_a_fmt     (attr_a_fmt_w),
    .attr_a_lang    (attr_a_lang_w),
    .attr_s_sel     (sp_sel),             // read out the EFFECTIVE subtitle track
    .attr_s_lang    (attr_s_lang_w),

    .cmd_we         (vm_cmd_we),          // PGC command table -> VM BRAM
    .cmd_waddr      (vm_cmd_waddr),
    .cmd_wdata      (vm_cmd_wdata),
    .cmd_nr_pre     (vm_nr_pre),
    .cmd_nr_post    (vm_nr_post),
    .cmd_nr_cell    (vm_nr_cell),
    .pm_we          (vm_pm_we),           // program map -> VM BRAM
    .pm_waddr       (vm_pm_waddr),
    .pm_wdata       (vm_pm_wdata),
    .cmd_nr_pgm     (vm_nr_pgm),
    .cur_pgm        (cur_pgm_w),          // Phase 11 HUD: current chapter (1-based)
    .ptt_upd        (ptt_upd_w),          // -> dvd_vm SPRM7 (global part, unclamped)
    .ptt_cur        (ptt_cur_w),
    .nr_ptt_o       (nr_ptt_w),           // Phase 6: exact chapter total (nr_of_ptts)
    .pgc_playback_time (pgc_playback_time_w),
    .next_pgcn      (rd_next_pgcn),
    .prev_pgcn      (rd_prev_pgcn),
    .goup_pgcn      (rd_goup_pgcn),
    .cur_cell_start (cur_cell_start_w),   // Phase 11: whole-title time prefix sum
    .cellf_we       (cellf_we_w),         // Phase 11: seek-bar chapter-tick feed
    .cellf_idx      (cellf_idx_w),
    .cellf_rbn      (cellf_rbn_w),
    .cellf_secs     (cellf_secs_w),       // + dvd/seek_time.sv's preview clock
    .cellf_lwe      (cellf_lwe_w),
    .cellf_last     (cellf_last_w),
    .title_secs_o   (title_secs_w),
    .cur_cell_cmdnr (cur_cell_cmdnr_w),
    .title_first_rbn (title_first_rbn_w),         // seek-bar: title RBN span
    .title_last_rbn  (title_last_rbn_w),
    // The PROGRAM's own ends, so a gesture that runs off either one lands where
    // the viewer meant rather than at the far side of the disc (docs 2f).
    .title_start_rbn (title_start_rbn_w),
    .title_end_rbn   (title_end_rbn_w),
    .menu_ar_wide   (menu_ar_wide_w),
    .menu_ar_df     (menu_ar_df_w),
    .title_ar_wide  (title_ar_wide_w),
    .vmg_rmask      (vmg_rmask_w),       // VMGI region mask -> player_regs (SPRM20)

    .sd_lba         (sd_lba),
    .sd_rd          (sd_rd),
    .sd_ack         (sd_ack),
    .sd_buff_addr   (sd_buff_addr),
    .sd_buff_dout   (sd_buff_dout),
    .sd_buff_wr     (sd_buff_wr),

    .stream_data    (stream_data),
    .stream_valid   (stream_valid),
    .busy           (reader_busy),        // FIFO backpressure + menu VBUF cap (below)

    .pal_we         (pgc_pal_we),         // the raw palette stream: the benches' (the core's is OV_PAL)
    .pal_waddr      (pgc_pal_waddr),
    .pal_wdata      (pgc_pal_wdata),
    .pgc_ctl_we     (pgc_ctl_we),         // PGC subp/audio control stream (shared bus)
    .pgc_ctl_waddr  (pgc_ctl_waddr),
    .pgc_ctl_wdata  (pgc_ctl_wdata),
    .pgc_ctl_valid  (pgc_ctl_valid),
    .pgc_dom_tt     (pgc_dom_tt),

    // Linear transport (VCD/SVCD raw .bin + flat .mpg/.VOB): see the
    // lin_transport_ok gating below.
    .raw_mode_o           (raw_mode_w),
    .cdda_mode_o          (cdda_mode_w),      // WAV/CD-DA PCM image (bypasses ps_demux)
    .cdda_fs_o            (cdda_fs_w),
    .wav_bad_o            (wav_bad_w),
    .flat_seek_en         (ps_saw_pack),
    .lin_seek_ok_o        (lin_seek_ok_w),
    .lin_blk_o            (lin_blk_w),
    .it_end_o             (it_end_w),         // a VCD play item is parked at its end (§4s)
    .it_start_o           (it_start_w),
    .seg_cut              (seg_cut_w),        // trick play there
    .seg_ack              (seg_ack_w),
    .trig_o               (rd_trig_w),

    .debug_active         (streamer_active),
    .debug_iso_mode       (iso_mode_w),
    .debug_play_vtsn      (rdr_play_vtsn)
);

// =========================================================================
// Program Stream demux: mpg_streamer -> ps_stream_fifo -> ps_demux -> mpeg2video
//
// The FIFO converts mpg_streamer's one-cycle pulse interface into the held
// valid/ready handshake ps_demux expects (and never drops the in-flight byte).
// ps_demux strips PS pack/PES headers, forwarding only the video elementary
// stream to the decoder. PTS outputs now feed dvd/av_sync.sv (vid_pts anchors the
// STC; aud_frame_pts tags each audio_ring frame). aud_ready is tied high so audio
// PES never stalls the shared in_ready.
// =========================================================================
// A trick-play segment on a raw CD image (seg_ack, docs/firmware_model.md 4s) empties what is in front of
// the decoder and nothing behind it: this FIFO, the demux, the ES filter. Everything else keeps playing.
wire front_rst_n = pipe_rst_n & ~seg_ack_w;
ps_stream_fifo ps_stream_fifo_inst (
    .clk          (clk_sys),
    .rst_n        (front_rst_n),

    // CD-DA/WAV mode routes the reader's bytes STRAIGHT to the PCM path (the
    // dvd_audio_decode cdda_wr_* port below) — nothing enters the demux, so
    // the whole PS/codec chain is bypassed by simply never seeing a byte.
    .wr_data      (stream_data),
    .wr_en        (stream_valid & ~cdda_mode_w),
    .almost_full  (fifo_almost_full),

    .out_byte     (demux_in_byte),
    .out_valid    (demux_in_valid),
    .out_ready    (demux_in_ready)
);

// FIFO read side is consumed by ps_demux.
// (nav_pci holds the byte that would commit an HLI over one the firmware has not taken)
wire       hli_pci_hold;
assign demux_in_ready = ps_demux_in_ready & ~hli_pci_hold;

ps_demux ps_demux_inst (
    .clk          (clk_sys),
    .rst_n        (front_rst_n),

    // Input side <- ps_stream_fifo
    .in_byte      (demux_in_byte),
    .in_valid     (demux_in_valid & ~hli_pci_hold),
    .in_ready     (ps_demux_in_ready),

    // O[8:6]: which audio substream/track to forward (default 0 = substream 0x80).
    .aud_drop     (trick_hold),      // trick play: every audio PES discarded (the ring would stall the demux)
    .aud_track    (aud_track_eff),   // Phase 4: SetSTN (SPRM1) wins when set
    .aud_realign  (aud_switch | dmx_rlgn_go),   // new track, or the landing after a hard flush, starts on a real frame (see dmx_rlgn_go)

    // Subpicture (subtitle) substream select: O[15] enable, O[26:24] track (0x20+trk).
    // Routes the selected 0x20-0x3F substream out to spu_decode (dvd/subpicture.md).
    .sp_track     (raw_mode_w ? {vcd_skind[0], 2'd0, vcd_skind[2:1]} : sp_track_eff),    // Phase 4: SetSTN (SPRM2) wins when set
    // HW round 1: this DEMUX-level gate also had to learn the menu force-
    // enable - with subtitles Off it discarded the button subpicture PES
    // before spu_decode ever saw it (highlight only appeared if subs were on
    // at menu load). sp_en = O[15] | menu-up, defined at the transport block.
    .sp_enable    (sp_en & ~trick_hold),     // no subtitle units over trick frames

    // Video ES -> decoder-clock CDC FIFO (vidfeed_dc below). The decoder now runs
    // on clk_dec (81 MHz) while ps_demux is on clk_sys (27 MHz), so the ES byte
    // stream crosses domains through a dual-clock FIFO. vid_ready = FIFO not full.
    .vid_byte     (ps_vid_byte),
    .vid_valid    (ps_vid_valid),
    .vid_mark     (ps_vid_mark),        // DVD-FORK (PTS association)
    .vid_ready    (ps_vid_ready),       // via es_stuff (menu-hop zero stuffing), not the CDC directly

    // Audio path -> audio_ring (clk_sys). aud_ready stays high (audio_ring
    // accepts always and drops-on-full) so audio can never stall the shared
    // in_ready / video path.
    .aud_byte         (ps_aud_byte),
    .aud_valid        (ps_aud_valid),
    .aud_type         (ps_aud_type),
    .aud_frame_start  (ps_aud_frame_start),
    .aud_ready        (ps_aud_ready),

    // PTS for A/V sync (dvd/av_sync.sv). vid_pts anchors the STC; aud_frame_pts
    // stamps each audio_ring frame so the genlock loop can compare them.
    .vid_pts          (ps_vid_pts),
    .vid_pts_valid    (ps_vid_pts_valid),
    .aud_pts          (),                 // per-pulse aud PTS unused; frame-tagged below
    .aud_pts_valid    (),
    .aud_frame_pts       (ps_aud_frame_pts),
    .aud_frame_pts_valid (ps_aud_frame_pts_valid),

    // NAV-pack PCI payload -> nav_pci (Phase-3 disc-menu buttons)
    .pci_enable       (menus_on & ~trick_hold),     // no buttons arm over trick frames
    .pci_byte         (ps_pci_byte),
    .pci_valid        (ps_pci_valid),
    .pci_frame_start  (ps_pci_frame_start),

    // NAV-pack DSI payload -> nav_dsi (Phase-7 nav foundation: seek/time/angle).
    // Always enabled (independent of menus): the DSI carries the current-time
    // readout even during plain title playback.
    .dsi_enable       (1'b1),
    .dsi_byte         (ps_dsi_byte),
    .dsi_valid        (ps_dsi_valid),
    .dsi_frame_start  (ps_dsi_frame_start),

    // Subpicture (subtitle) SPU payload -> spu_decode (clk_sys)
    .sp_byte          (ps_sp_byte),
    .sp_valid         (ps_sp_valid),
    .sp_frame_start   (ps_sp_frame_start),
    .sp_pts           (ps_sp_pts),
    .sp_pts_valid     (ps_sp_pts_valid),
    .sp_last          (ps_sp_last),
    .sp_cd            (raw_mode_w),       // a VCD/SVCD's subtitles: to the firmware (cd_sub_inst)
    .sp_ready         (ps_sp_ready),

    // LPCM word length (sub-header byte +5) -> dvd_audio_decode/lpcm_unpack.
    // Track-stable, so wired live (not threaded through the ring): settles well
    // before samples drain, and track switches reset audio_ring+dvd_audio_decode.
    .aud_lpcm_quant   (ps_aud_lpcm_quant),
    .aud_lpcm_nch_m1  (ps_aud_lpcm_nch_m1),
    .aud_lpcm_fs96    (ps_aud_lpcm_fs96),
    .aud_lpcm_bad     (ps_aud_lpcm_bad),

    // CSS detection: marker + denominator -> the css_detect density verdict below
    .pes_scrambled    (ps_pes_scrambled),
    .pes_hdr_ok       (ps_pes_hdr_ok),
    .saw_pack         (ps_saw_pack),

    // A program end code on a LINEAR stream parks the demux until the old stream has
    // played out (the junction controller beside vbuf_empty). Never in DVD cell mode:
    // there the navigation owns every cell junction.
    .jn_en            (lin_mode_w & ~trick_hold),
    .jn_go            (dmx_jn_go),
    .jn_wait          (dmx_jn_wait),
    .it_end           (it_end_w),         // a VCD play item ended: bring its last picture out
    .strm_seen        (ps_strm_seen),     // for the firmware's audio and subtitle lists
    .vid_sid          (vcd_vid_sid)       // White Book stills are 0xE1 / 0xE2 (firmware: OUT_VCD)
);

// =========================================================================
// CSS-SCRAMBLED SOURCE DETECTION. A CSS-encrypted rip (raw disc copy without
// decryption — VLC plays it because libdvdcss decrypts on the fly; this core
// never sees keys BY DESIGN, decryption is a PC-side rip step or the
// MiSTer_DVDcss Main's job) decodes as green macroblock garbage + loud audio
// static, so the verdict drives the HUD popup ("CSS ENCRYPTED", persistent,
// visible in menus too) and MUTES both audio paths. Video keeps playing so
// the disc stays identifiable.
//
// The verdict lives in dvd/css_detect.sv, NOT here and NOT in ps_demux:
//  - not in ps_demux, which resets on every jump via pipe_rst_n, so a
//    demux-local latch would flap and leak static pops across menu jumps;
//  - not inline here, because emu.sv has no testbench and the rule that used
//    to sit at this spot — four scrambled PES headers per session, however
//    far apart — could not be gated. It false-positived on discs that play
//    perfectly and cost their owners all audio (issue #59).
// The rule, its density knee and the measured numbers are in that file's
// header and in docs/fabric_audio.md "CSS mute". Gate: bench/dvd/run_css.sh.
// =========================================================================
wire ps_pes_scrambled;
wire ps_pes_hdr_ok;
wire ps_saw_pack;
wire css_scrambled;
// Saturating census of what the verdict was decided on. ⚠ CURRENTLY UNCONSUMED,
// so Quartus dead-strips both counters -- they exist so that surfacing them (a
// dvd_telem word, or the delivered-vs-medium census sketched in
// docs/bug_reports.md) is a one-line change rather than an RTL round trip.
wire [15:0] css_hdr_census, css_scram_census;
css_detect #(.LATCH_HITS(16), .LEAK_CLEAN(64)) css_det (
    .clk           (clk_sys),
    .rst_n         (reset_n),
    .mount         (start_streaming),   // fresh media: re-evaluate
    .eject         (img_ejected),       // slot emptied: drop the verdict
    .hdr_ok        (ps_pes_hdr_ok),
    .scrambled     (ps_pes_scrambled),
    .css_scrambled (css_scrambled),
    .hdr_census    (css_hdr_census),
    .scram_census  (css_scram_census)
);

// =========================================================================
// Phase-2 failure messaging (docs/roadmap.md "Public alpha release prep").
// Three failure modes used to produce NO explanation on screen, each an
// undiagnosable bug report. All three reuse the CSS popup path (PR #160).
// =========================================================================

// (A) Unplayable image. dvd_iso_reader falls back to whole-file LINEAR
// streaming for anything that is not ISO9660 — which is the INTENDED path for
// a bare .VOB/.mpg/.m2v, and those decode within a second. An image the reader
// cannot navigate (UDF-only — 0/34 in the library census but real in the wild —
// or a truncated/garbage file) takes the SAME path and never produces a
// picture. So the discriminator is deliberately NOT the file extension
// (hps_io's ioctl_file_ext packing is unverified here, and guessing it risks
// firing on every .VOB) but BEHAVIOUR: flat-file path AND still no video after
// IMG_WD. Sticky until the next load. A valid ISO holds the counter cleared via
// iso_mode_w, so this can only fire on the fallback path.
// ⚠ media_seen (HW round 1, 2026-08-23): the watchdog must NOT run before the
// user has actually mounted something. Without this gate a freshly-loaded core
// sitting at the file browser with NO image selected satisfies "flat-file path
// AND no video" trivially, so it latched UNSUPPORTED IMAGE after 5 s every time
// — the failure message as a boot screen. Sticky from the first mount; the
// re-arm on each subsequent mount is what actually clears the latch.
// ⚠ STREAMING TIME, NOT WALL TIME (HW round 2, 2026-08-25): the window used to
// run on wall time from the mount, so an image served off a slow share (user
// report: a NAS whose drives spin up on first access) burned the entire 5 s
// before the FIRST BYTE ever arrived — UNSUPPORTED IMAGE latched, the image then
// loaded fine, and the sticky popup sat over correct playback. Two changes fix
// that class of false positive for good:
//   (1) the window only advances while sector data is ACTUALLY BEING DELIVERED
//       (a sd_buff_wr write within IMG_IDLE). Any delivery stall — spin-up, a
//       slow share, a re-seek — freezes the count instead of spending it, so the
//       watchdog measures "streamed this long without a picture", which is the
//       thing it was always trying to say.
//   (2) the window is widened 5 s -> ~20 s of that active streaming. An
//       unplayable image is not urgent to report; a wrong report is expensive.
// And the latch now SELF-RETRACTS on video_live: the message asserts "this image
// never produces a picture", so a decoded frame disproves it by construction and
// it must not outlive that. Belt-and-braces against any future timing surprise.
localparam [10:0] IMG_WD   = 11'd2000;             // ~20 s of ACTIVE streaming, in tick10s
localparam [5:0]  IMG_IDLE = 6'd50;                // ~0.5 s with no delivered data = stalled
reg [10:0] img_wd_cnt;
reg [5:0]  img_idle_cnt;                           // saturating "time since last sector byte"
reg        img_unplayable;
reg        media_seen;
// The slot has been emptied and no new media has arrived. LATCHED, not acted on
// at the instant it happens: an eject arrives while the last frames are still on
// screen, so the "is anything still playing" test below would say yes and the
// clear would be lost for ever (img_ejected is a one-cycle pulse). Held until the
// picture actually runs out, which is what makes the return to the idle screen
// depend on nothing but the core itself -- notably not on the HPS reset, which is
// how the eject path used to get there.
reg        slot_empty;
wire       img_streaming = (img_idle_cnt != IMG_IDLE);
always @(posedge clk_sys or negedge reset_n) begin
    if (!reset_n) begin
        img_wd_cnt <= 11'd0; img_idle_cnt <= IMG_IDLE;
        img_unplayable <= 1'b0; media_seen <= 1'b0; slot_empty <= 1'b0;
    end else begin
        // Delivery-activity detector (free-running, mount-independent): every
        // sector-buffer write re-arms it; it saturates at IMG_IDLE = "nothing has
        // arrived for ~0.5 s" = the stream is stalled, not slow.
        if (sd_buff_wr)                     img_idle_cnt <= 6'd0;
        else if (tick10 && img_streaming)   img_idle_cnt <= img_idle_cnt + 6'd1;

        if (img_ejected) slot_empty <= 1'b1;        // remembered until it can act

        if (start_streaming) begin                    // fresh mount: re-arm
            img_wd_cnt <= 11'd0; img_unplayable <= 1'b0; media_seen <= 1'b1;
            slot_empty <= 1'b0;
        end else if (slot_empty && !img_streaming && !video_live_s2) begin
            // DVD-FORK FIX (issue #48): the slot has been emptied -- a disc
            // ejected, or a mount whose file never opened, which Main reports the
            // same way (SDSTAT with size 0). Once the picture has actually run
            // out, go back to "nothing is loaded" so the idle logo and its file
            // picker return, instead of leaving media_seen latched and a dead
            // framestore on screen with no message.
            //
            // ⚠ Waiting for the picture to stop is the point, not politeness.
            // img_ejected is a one-cycle pulse and an eject lands while frames are
            // still being displayed, so testing these signals AT the pulse threw
            // the clear away every time -- which is how "eject leaves the core
            // stuck" survived the first fix. Latching it also keeps the guard
            // honest for a FAILED mount over live content: the old image keeps
            // playing, video_live stays high, and media_seen is not disturbed
            // (clearing it would flip VIDEO_ARX/ARY mid-title and make Main
            // re-init the scaler). "The new file did not load, the old one plays
            // on" is still the outcome there.
            img_wd_cnt <= 11'd0; img_unplayable <= 1'b0; media_seen <= 1'b0;
            slot_empty <= 1'b0;
        end else if (wav_bad_w) begin
            // RIFF/WAVE image of an unsupported shape (mono/24-bit/float/96k/
            // late data chunk): the reader's probe verdict is definitive, so
            // show UNSUPPORTED IMAGE immediately -- never garbage noise, and
            // without spending the 20 s patience window a silent source can
            // never advance anyway (img_streaming gates it).
            img_unplayable <= 1'b1;
        end else if (!media_seen || video_live_s2 || iso_mode_w || cdda_mode_w) begin
            img_wd_cnt <= 11'd0;   // idle, playing, a real ISO, or audio-only
            if (video_live_s2) img_unplayable <= 1'b0;   // a picture disproves the verdict
        end else if (!img_streaming || drive_busy_w) begin
            // Delivery stalled: hold the window rather than spend it. This is the
            // NAS spin-up case and it must not count against the image.
            // ⚠ drive_busy_w (the Main says the optical drive is busy) holds it too:
            // under udev's blkid storm on a CD-i disc the drive still TRICKLES data,
            // never idle for IMG_IDLE, so the window ran out ~70 s in and UNSUPPORTED
            // IMAGE sat over a disc that then played (rig, 2026-12-12).
        end else if (img_wd_cnt == IMG_WD) begin
            img_unplayable <= 1'b1;
        end else if (tick10) begin
            img_wd_cnt <= img_wd_cnt + 11'd1;
        end
    end
end

// (B) Unsupported audio format. The IFO's per-track audio_format (VTSI_MAT
// @515+, already parsed for track enumeration in PR #100) is authoritative and
// known at mount, so this needs no PES sniffing. Format 2 (MPEG-1 Layer II)
// NOW DECODES in fabric (feature/mpeg1-codecs: ps_demux routes 0xC0-0xC7 ->
// mp2_reframer -> dvd/mp2/mp2_decode.sv), so the notice is narrowed to
// format 3 only (MPEG-2 multichannel extension, stream_id 0xC8-0xDF — still
// skipped; its backwards-compatible CORE stream would be 0xC0 MP2, but a
// format-3 track's core is on the SAME 0xC0+n id only for 7.1 authoring
// variants we can't verify without a disc, so keep the honest notice).
// Suppressed when the user has muted audio anyway (O5 Off) or is in S/PDIF
// passthrough, where the receiver reports the format itself.
// ⚠ ~css_scrambled (HW round 1, 2026-08-23): on a CSS-scrambled rip the audio
// is muted by the CSS path anyway, so an audio-FORMAT notice is both redundant
// and actively misleading about the cause. CSS is the root cause; suppress this
// under it. (The IFO itself is never scrambled, so attr_a_fmt stays truthful —
// it just isn't the user's problem on such a disc.)
// DTS (format 6) decodes in fabric since P3 (docs/dts_decoder.md), from codebooks copied
// to DDR3 at configuration; if that copy's checksum failed (cb_tables_ok low, telemetry
// word 26) the decoder discards DTS, and a DTS track in Decode PCM says so here rather
// than playing silent (D4 rule 2). In Passthru the receiver decodes DTS: no notice,
// unless the HDMI sink cannot take DTS (issue #201), when the decoder plays it here.
// LPCM whose header holds a value DVD-Video reserves (44.1/32 kHz, quant 3) is muted
// by dvd_audio_decode, which says so while that track is the one playing
// (docs/lpcm_full.md). Read from the stream, so it holds for .VOB/.mpg files too: not
// gated on iso_mode_w/nav_ready_w, nor on pass_mode (LPCM is decoded here either way).
wire aud_unsupported = (iso_mode_w & nav_ready_w & aud_dec_en & ~css_scrambled &
                        ((attr_a_fmt_w == 3'd3) |
                         ((attr_a_fmt_w == 3'd6) & ~cb_tables_ok & ~(pass_mode & ~hdmi_no_dts)))) |
                       (aud_lpcm_unsup & aud_dec_en & ~css_scrambled);

// (C) Title-VTS notice — largest-VTS heuristic path ONLY. With Disc Menus On
// (the default since PR #179) the disc's own VM picks the title, so the
// heuristic that is documented to pick the wrong main title on some discs only
// runs with menus Off. Announce the pick THERE, so a wrong title is
// self-evident and the P1 "Title VTS" override becomes discoverable. Gating it
// this way keeps the notice off the default path, where it would just be noise
// over the disc's own menu. One pulse per mount.
// (D) A DVD recorder disc's copy-protected recordings (CPRM), which the firmware leaves out
// (dvd/fw/rd_vr.h). With nothing else to play it ends the mount as an ISO image with an error
// (iso_mode), so the message stays up; a disc that plays is a linear stream and shows it once.
reg [6:0] prot_n;
reg       prot_evt_r;
always @(posedge clk_sys or negedge reset_n)
    if (!reset_n) begin
        prot_n <= 7'd0; prot_evt_r <= 1'b0;
    end else begin
        prot_evt_r <= 1'b0;
        if (start_streaming) prot_n <= 7'd0;
        else if (rd_toc_w && rd_toc_wk == 3'd4) begin
            prot_n     <= (fw_rw_wdata > 32'd99) ? 7'd99 : fw_rw_wdata[6:0];
            prot_evt_r <= (fw_rw_wdata != 32'd0);
        end
    end

reg  nav_ready_q, vts_evt_r;
always @(posedge clk_sys or negedge reset_n) begin
    if (!reset_n) begin
        nav_ready_q <= 1'b0; vts_evt_r <= 1'b0;
    end else begin
        nav_ready_q <= nav_ready_w;
        vts_evt_r   <= nav_ready_w & ~nav_ready_q & ~menus_on & iso_mode_w;
    end
end

// =========================================================================
// AC-3 reframer (dvd/ac3_reframer.sv): re-frame the demuxed AC-3 byte stream on
// AC-3 FRAME (0x0B77) boundaries before audio_ring, so audio_ring's drop unit is a
// whole AC-3 frame instead of a PES chunk. An overflow drop then becomes a clean,
// silent gap (ac3_front resyncs on the next sync) instead of a non-aligned hole
// that desyncs ac3_front -> self-heal reset -> audible POP (the static-pops root
// cause). Transparent 1-byte passthrough; LPCM/DTS frame_start passes through
// unchanged. See dvd/ac3_reframer.sv + docs/fabric_audio.md §"AC-3 reframer".
// =========================================================================
// ac3_reframer -> dts_reframer -> audio_ring. Each reframer regenerates
// frame_start only for its own codec and passes the other codec through
// unchanged, so chaining them makes audio_ring see whole AC-3 AND whole DTS
// frames (the DTS frame boundary is what the IEC 61937 passthrough burst needs).
wire [7:0]  ar_aud_byte;            // ac3_reframer output (into dts_reframer)
wire        ar_aud_valid;
wire [1:0]  ar_aud_type;
wire        ar_aud_frame_start;
wire [32:0] ar_aud_frame_pts;
wire        ar_aud_frame_pts_valid;

wire [7:0]  dr_aud_byte;            // dts_reframer output (into mp2_reframer)
wire        dr_aud_valid;
wire [1:0]  dr_aud_type;
wire        dr_aud_frame_start;
wire [32:0] dr_aud_frame_pts;
wire        dr_aud_frame_pts_valid;

wire [7:0]  rf_aud_byte;            // mp2_reframer output (into audio_ring)
wire        rf_aud_valid;
wire [1:0]  rf_aud_type;
wire        rf_aud_frame_start;
wire [32:0] rf_aud_frame_pts;
wire        rf_aud_frame_pts_valid;

// ⚠️ HANDSHAKE FIX (2026-07-02): ps_demux's aud_valid is a HELD level (high the whole
// time a byte is offered; ps_demux.sv line "aud_valid = (state==S_AUDIO_DATA) && in_valid"),
// while the reframer/ring have NO ready input and treat every valid cycle as a NEW byte.
// That was safe when aud_ready was tied high (a held byte lasted exactly one cycle), but
// with the demux backpressure a stall made ONE held byte duplicate at 27 MHz — flooding
// the reframer with garbage, blowing its frame-length lock, and starving the ring (the
// constant split-second audio dropouts). Qualify with aud_ready so downstream sees each
// byte exactly once: a transfer happens precisely when ps_demux itself advances
// (in_valid && in_ready, where in_ready = aud_ready during S_AUDIO_DATA).
wire ps_aud_xfer = ps_aud_valid && ps_aud_ready;

ac3_reframer ac3_reframer_inst (
    .clk                (clk_sys),
    .rst_n              (rf_rst_n),       // core reset + an audio-track switch + a hard audio flush (rf_flush_q); never a keep_vbuf hop -- see rf_rst_n
    .in_byte            (ps_aud_byte),
    .in_valid           (ps_aud_xfer),
    .in_type            (ps_aud_type),
    .in_frame_start     (ps_aud_frame_start),
    .in_frame_pts       (ps_aud_frame_pts),
    .in_frame_pts_valid (ps_aud_frame_pts_valid),
    .out_byte            (ar_aud_byte),
    .out_valid           (ar_aud_valid),
    .out_type            (ar_aud_type),
    .out_frame_start     (ar_aud_frame_start),
    .out_frame_pts       (ar_aud_frame_pts),
    .out_frame_pts_valid (ar_aud_frame_pts_valid)
);

// DTS reframer (dvd/dts_reframer.sv): re-frame DTS on 0x7FFE8001 core-sync
// boundaries so audio_ring / iec61937_wrap see whole DTS frames (AC-3 passes
// through untouched). See docs/iec61937.md.
dts_reframer dts_reframer_inst (
    .clk                (clk_sys),
    .rst_n              (rf_rst_n),       // core reset + track switch + hard audio flush (see ac3_reframer)
    .in_byte            (ar_aud_byte),
    .in_valid           (ar_aud_valid),
    .in_type            (ar_aud_type),
    .in_frame_start     (ar_aud_frame_start),
    .in_frame_pts       (ar_aud_frame_pts),
    .in_frame_pts_valid (ar_aud_frame_pts_valid),
    .out_byte            (dr_aud_byte),
    .out_valid           (dr_aud_valid),
    .out_type            (dr_aud_type),
    .out_frame_start     (dr_aud_frame_start),
    .out_frame_pts       (dr_aud_frame_pts),
    .out_frame_pts_valid (dr_aud_frame_pts_valid)
);

// MP2 reframer (dvd/mp2_reframer.sv): re-frame MPEG-1 Layer II (T_MP2, DVD
// stream_id 0xC0+n) on real frame boundaries — 15-bit qualified sync +
// frame-length lock — so audio_ring's overflow drop unit is a whole MP2 frame.
// AC-3/DTS/LPCM pass through untouched. See docs/mpeg1.md A.3.
mp2_reframer mp2_reframer_inst (
    .clk                (clk_sys),
    .rst_n              (rf_rst_n),       // core reset + track switch + hard audio flush (see ac3_reframer)
    .in_byte            (dr_aud_byte),
    .in_valid           (dr_aud_valid),
    .in_type            (dr_aud_type),
    .in_frame_start     (dr_aud_frame_start),
    .in_frame_pts       (dr_aud_frame_pts),
    .in_frame_pts_valid (dr_aud_frame_pts_valid),
    .out_byte            (rf_aud_byte),
    .out_valid           (rf_aud_valid),
    .out_type            (rf_aud_type),
    .out_frame_start     (rf_aud_frame_start),
    .out_frame_pts       (rf_aud_frame_pts),
    .out_frame_pts_valid (rf_aud_frame_pts_valid)
);

// =========================================================================
// Audio frame ring buffer (dvd/audio_ring.sv). Captures complete audio frames
// from the AC-3 reframer (AC-3-frame-granular). Single clk_sys domain.
//
// Its READ SIDE is now drained by the in-fabric audio decoder (dvd/dvd_audio_decode
// .sv) which decodes AC-3 + LPCM and drives AUDIO_L/R directly. See
// docs/fabric_audio.md. (The old DDR3-ring + HPS-daemon path it used to feed is
// retired — see docs/audio_ddr_path.md.)
//
// FLOW CONTROL (2026-07-02, revises the old "aud_ready always high" invariant):
// when the ring is almost full, ps_demux's aud_ready is deasserted, stalling the
// shared demux STREAM until the audio decoder drains — the DVD STD model. An
// overflow drop is a whole AC-3 frame = an audible 32 ms gap (the low-fps
// "stutter"); backpressure loses nothing, and the VIDEO PICTURE is unaffected
// because the video decoder rides its multi-MB VBUF bitstream backlog through
// the stall. Guard: a ~1.2 s drain watchdog — if the audio side stops popping
// frames (O5 muted, DTS-only stream, wedged decoder), backpressure is released
// and the ring reverts to drop-on-full, so the stream can never wedge video.
// The audio NCO itself stays UNTOUCHED at 48 kHz (same crystal as the raster,
// and the governor plays content at exact rate ratios, so no drift to correct).
// =========================================================================
// audio_ring read side -> dvd_audio_decode
wire  [7:0] aud_ring_byte;
wire        aud_ring_valid, aud_ring_ready;
wire        aud_frame_valid, aud_frame_pop;
wire [15:0] aud_frame_len;
wire  [1:0] aud_frame_type;

// Ring read-side arbitration. In Decode mode the in-fabric decoder drains the
// ring. In Passthru the CODEC decides per frame: AC-3/DTS to the IEC 61937
// formatter, LPCM/MP2 to the decoder so they leave as ordinary PCM instead of the
// silence they used to be. dvd/aud_route.sv grants one consumer per frame and
// holds the grant until the payload has actually left the ring; each consumer's
// frame_valid is gated by its grant so neither can see a frame it does not own.
// (aud_frame_pop still re-arms the demux backpressure watchdog either way — the
// STD model holds in both modes.)
wire        dec_ring_ready, dec_frame_pop;   // dvd_audio_decode's ring handshake
wire        pass_ring_ready, pass_frame_pop; // iec61937_wrap's ring handshake
wire        pass_hold_active;                // wrapper A/V-sync hold level (watchdog feed)

aud_route aud_route_i (
    .clk         (clk_sys),
    .rst_n       (aud_rst_n),
    // bs_session's own domain: it must survive every seek / track switch /
    // aud_flush, and forget the verdict only when the slot is empty.
    .hard_rst_n  (reset_n),
    .sess_clr    (~media_seen),
    .split_en    (pass_mode),
    // Issue #201: the HDMI sink lists AC-3 but not DTS, so DTS is decoded here
    // and leaves as PCM (both legs; docs/hdmi_bitstream.md §8). Stock Main never
    // sets cfg[15]: unchanged there.
    .dts_dec     (hdmi_no_dts),
    .frame_valid (aud_frame_valid),
    .frame_type  (aud_frame_type),
    .frame_len   (aud_frame_len),
    .ring_ready  (aud_ring_ready),
    .dec_owns    (rt_dec_owns),
    .wrap_owns   (rt_wrap_owns),
    .pcm_session (rt_pcm_session),
    .bs_session  (rt_bs_session)
);

wire dec_frame_valid  = aud_frame_valid & rt_dec_owns;
wire pass_frame_valid = aud_frame_valid & rt_wrap_owns;

assign aud_ring_ready = rt_wrap_owns ? pass_ring_ready : dec_ring_ready;
assign aud_frame_pop  = rt_wrap_owns ? pass_frame_pop  : dec_frame_pop;

// BYTE_DEPTH raised 8192->32768 (FRAME_DEPTH 64->128) for more elastic buffering
// of compressed frames ahead of the in-fabric decoder (rides out bursty demux
// delivery from the frame-rate governor; near-empty in steady state so it adds no
// latency, just a higher overflow ceiling).
// BYTE_DEPTH 32 KB. (An earlier 64 KB bump chased a WRONG theory - that the deep
// video buffer backpressured the shared demux and starved this ring; HW disproved it.
// The real T2-menu audio dropout is the audio pipeline being RESET at every keep_vbuf
// menu->menu transition while the video buffer is kept - fixed by aud_rst_n excluding
// keep_vbuf jumps below, not by ring size. See docs/dvd_menu_refinements.md §5d.)
// ---- The DTS codebooks (docs/dts_decoder.md D4, P2). They ship as the power-up contents
// of three FIFOs -- this ring's byte memory (the VQ codebook) and dvd_audio_decode's LPCM
// and MP2 PCM FIFOs (the ADPCM codebook's halves) -- which dts_cb_mem copies, ONCE per
// configuration, through each FIFO's own read path into DDR3 (ram2, byte 0x30800000).
// While it copies (cb_busy, ~8 ms after configuration) the audio path is held idle: no
// ring writes, the decoder parked. From then on the FIFOs are ordinary FIFOs, and the
// audio engine fetches codebook rows from DDR3. cb_tables_ok low (the copy's checksum
// failed) makes the decoder discard DTS, as before P2.
wire        cb_host_rst, cb_ring_step, cb_lpcm_step, cb_mp2_step;   // (cb_busy, cb_tables_ok,
wire [31:0] cb_lpcm_q, cb_mp2_q;                                     //  cb_sum_seen: by dvd_telem)
wire        dts_cb_req, dts_cb_sel, dts_cb_valid;
wire [11:0] dts_cb_addr;
wire [63:0] dts_cb_data;

dts_cb_mem dts_cb_mem_inst (
    .clk          (clk_sys),
    .rst_n        (reset_n),
    .hosts_ready  (aud_rst_n),
    .cp_lpcm_step (cb_lpcm_step),
    .cp_lpcm_q    (cb_lpcm_q),
    .cp_mp2_step  (cb_mp2_step),
    .cp_mp2_q     (cb_mp2_q),
    .cp_ring_step (cb_ring_step),
    .cp_ring_q    (aud_ring_byte),
    .busy         (cb_busy),
    .host_rst     (cb_host_rst),
    .tables_ok    (cb_tables_ok),
    .sum_seen     (cb_sum_seen),
    .cb_req       (dts_cb_req),
    .cb_sel       (dts_cb_sel),
    .cb_addr      (dts_cb_addr),
    .cb_valid     (dts_cb_valid),
    .cb_data      (dts_cb_data),
    .ddr_addr     (cb_ddr_addr),          // ram2 master A (ram2_arb below)
    .ddr_burstcnt (cb_ddr_burstcnt),
    .ddr_read     (cb_ddr_read),
    .ddr_write    (cb_ddr_write),
    .ddr_wdata    (cb_ddr_wdata),
    .ddr_be       (cb_ddr_be),
    .ddr_busy     (cb_ddr_busy),
    .ddr_rdata    (cb_ddr_rdata),
    .ddr_rvalid   (cb_ddr_rvalid)
);

// ---- The player firmware's cold code in DDR3 (docs/firmware_model.md 4c). The image
// (dvd/fw/xmem.mif, xmem2.mif) is the power-up contents of spu_decode's spubuf and of the
// start of its bitmap; fw_xmem copies it
// ONCE per configuration through spubuf's own read port to ram2 byte 0x30810000 (after the
// codebooks' 64 KB: the retired HPS audio ring's region), checks its sum, zeroes both,
// then serves the CPU's XMEM window from a line buffer. The CPU is held in reset until
// the copy is done (~19 ms), spu_decode until the scrub is. ram2 now has two masters:
// ram2_arb, round robin, responses routed in order. Never silent: a failed sum (xm_xok
// low) or an owner-FIFO overflow joins fw_io_err in telemetry word 26 [5] (fw_fault), and
// the firmware reads xm_xok (IN_SYS) before it calls into the window.
wire [28:0] cb_ddr_addr, xm_ddr_addr;
wire  [7:0] cb_ddr_burstcnt, cb_ddr_be, xm_ddr_burstcnt, xm_ddr_be;
wire        cb_ddr_read, cb_ddr_write, cb_ddr_busy, cb_ddr_rvalid;
wire        xm_ddr_read, xm_ddr_write, xm_ddr_busy, xm_ddr_rvalid;
wire [63:0] cb_ddr_wdata, cb_ddr_rdata, xm_ddr_wdata, xm_ddr_rdata;
wire        ram2_own_ovr;
ram2_arb ram2_arb_inst (
    .clk          (clk_sys),
    .rst_n        (reset_n),
    .a_addr       (cb_ddr_addr),     .a_burstcnt (cb_ddr_burstcnt), .a_read (cb_ddr_read),
    .a_write      (cb_ddr_write),    .a_wdata    (cb_ddr_wdata),    .a_be   (cb_ddr_be),
    .a_busy       (cb_ddr_busy),     .a_rdata    (cb_ddr_rdata),    .a_rvalid (cb_ddr_rvalid),
    .b_addr       (xm_ddr_addr),     .b_burstcnt (xm_ddr_burstcnt), .b_read (xm_ddr_read),
    .b_write      (xm_ddr_write),    .b_wdata    (xm_ddr_wdata),    .b_be   (xm_ddr_be),
    .b_busy       (xm_ddr_busy),     .b_rdata    (xm_ddr_rdata),    .b_rvalid (xm_ddr_rvalid),
    .ddr_addr     (DDRAM2_ADDR),
    .ddr_burstcnt (DDRAM2_BURSTCNT),
    .ddr_read     (DDRAM2_RD),
    .ddr_write    (DDRAM2_WE),
    .ddr_wdata    (DDRAM2_DIN),
    .ddr_be       (DDRAM2_BE),
    .ddr_busy     (DDRAM2_BUSY),
    .ddr_rdata    (DDRAM2_DOUT),
    .ddr_rvalid   (DDRAM2_DOUT_READY),
    .own_ovr      (ram2_own_ovr)
);
assign DDRAM2_CLK = clk_sys;

wire        xm_h_own, xm_h_we, xm_h_we2, xm_cpu_hold, xm_xok;
wire [16:0] xm_h_raddr, xm_h_waddr;
wire        fw_ro_err;                    // a store into the firmware's code (fw_cpu_inst)
wire  [7:0] xm_h_q;
wire  [1:0] xm_h_q2;
wire [31:0] xm_sum;                       // what the copy summed (not in telemetry: full)
wire        xm_stb, xm_we, xm_ack;
wire [19:2] xm_addr;
wire [31:0] xm_data, xm_wdata;
wire  [3:0] xm_sel;
fw_xmem #(.DDR_BASE(29'h0610_2000), .XBYTES(81920), .HBYTES(53248)) fw_xmem_inst (
    .clk          (clk_sys),
    .rst_n        (reset_n),
    .h_own        (xm_h_own),
    .h_raddr      (xm_h_raddr),
    .h_q          (xm_h_q),
    .h_q2         (xm_h_q2),
    .h_we         (xm_h_we),
    .h_we2        (xm_h_we2),
    .h_waddr      (xm_h_waddr),
    .cpu_hold     (xm_cpu_hold),
    .xok          (xm_xok),
    .sum          (xm_sum),
    .c_stb        (xm_stb),
    .c_we         (xm_we),                // XDATA: the firmware's tables, after the image
    .c_wdata      (xm_wdata),
    .c_sel        (xm_sel),
    .c_addr       (xm_addr),
    .c_ack        (xm_ack),
    .c_data       (xm_data),
    .ddr_addr     (xm_ddr_addr),
    .ddr_burstcnt (xm_ddr_burstcnt),
    .ddr_read     (xm_ddr_read),
    .ddr_write    (xm_ddr_write),
    .ddr_wdata    (xm_ddr_wdata),
    .ddr_be       (xm_ddr_be),
    .ddr_busy     (xm_ddr_busy),
    .ddr_rdata    (xm_ddr_rdata),
    .ddr_rvalid   (xm_ddr_rvalid)
);
// (xok is meaningful once the copy is done: cpu_hold low)
assign      fw_fault = fw_io_err | (~xm_cpu_hold & ~xm_xok) | ram2_own_ovr | rd_fw_bad | hli_ovr | fw_ro_err;

audio_ring #(.BYTE_DEPTH(32768), .FRAME_DEPTH(128),
             .CB_INIT("dvd/dts/cb_host_ring.mem")) audio_ring_inst (   // D4: the VQ codebook
    .clk              (clk_sys),
    .rst_n            (aud_rst_n & ~cb_host_rst),   // + once after the codebook copy
    .cp_step          (cb_ring_step),    // D4: the codebook copy reads the power-up contents

    .aud_byte         (rf_aud_byte),
    .aud_valid        (rf_aud_valid & ~cb_busy),   // nothing written while the copy runs
    .aud_type         (rf_aud_type),
    .aud_frame_start  (rf_aud_frame_start),
    .drop_pulse       (aud_drop_pulse),      // §5d: drop menu-transition splice frames
    .aud_frame_pts       (rf_aud_frame_pts),
    .aud_frame_pts_valid (rf_aud_frame_pts_valid),
    .aud_frame_seamless  (cell_seamless),        // stamped per frame at the write side (docs/nonseamless_audio.md 4a step 7)
    .aud_ready        (),                    // ring-internal accept (always high); demux
                                             // flow control uses almost_full below

    .almost_full      (aud_ring_almost_full),

    // Read side -> dvd_audio_decode (in-fabric AC-3 + LPCM).
    .out_byte         (aud_ring_byte),
    .out_valid        (aud_ring_valid),
    .out_ready        (aud_ring_ready),
    .frame_valid      (aud_frame_valid),
    .frame_len        (aud_frame_len),
    .frame_type       (aud_frame_type),
    .frame_pts        (aud_frame_pts_w),
    .frame_pts_valid  (aud_frame_pts_valid_w),
    .frame_seamless   (aud_frame_seamless_w),
    .frame_pop        (aud_frame_pop),

    .frames_available (aud_frames_avail),
    .bytes_available  (),
    .overflow_count   ()
);

// Demux backpressure (see FLOW CONTROL note above): stall ps_demux's audio path —
// and with it the shared stream — while the ring is almost full AND the audio
// decoder has popped a frame recently (drain watchdog armed). At startup the
// watchdog is unarmed (bypassed: drop-on-full, exactly the old behaviour) until
// the first frame_pop proves the decode side is alive.
wire        aud_ring_almost_full;
reg  [6:0]  aud_bp_wd = 7'd0;                  // ~1.25 s, in tick10s
wire        aud_bp_armed = (aud_bp_wd != 7'd0);
always @(posedge clk_sys) begin
    if (~reset_n)            aud_bp_wd <= 7'd0;
    // (Re)arm on a pop (consumer draining) — or while the PASSTHROUGH wrapper is
    // deliberately HOLDING the front frame (A/V sync hold). A hold produces no
    // pop, so before this term the watchdog read every passthrough startup hold
    // as a wedged consumer, left backpressure disengaged (it arms only on the
    // first pop), and the ring dropped whole frames at the free-running demux
    // rate — MEASURED at ~25 frames/s for the first ~46 s of a title (overlay
    // row 13 → 1130 drops), each dropped span a forward PTS hole whose far side
    // is a multi-second silence gap on the wire = the receiver lock flap
    // (docs/iec61937.md "FLAP ROOT CAUSE"). The hold is bounded by the STC
    // reaching the front frame's PTS, so this cannot wedge the stream on any
    // stream whose video plays; the decode path is unaffected (its stale-skip
    // pops keep the watchdog fed the same way it always was).
    // ⚠ AND the same is true of the DECODE path (issue: Harry Potter Hogwarts
    // Challenge, 2026-09-08). The comment above claimed "the decode path is
    // unaffected (its stale-skip pops keep the watchdog fed the same way it
    // always was)". That was true while the drain gate opened at the PARSE front.
    // PR #63 moved the playback release to disp_anchored -- the DISPLAY's first
    // tagged pickup -- which is later, so on a screen whose display anchors
    // slowly the gate stays shut longer. A shut gate withholds the 48 kHz tick,
    // the codec's PCM FIFO fills, sink_ready drops, the dispatcher stalls in
    // S_ROUTE and NEVER reaches S_POP -- so frame_pop stops, and after ~1.24 s
    // this watchdog reads a deliberate hold as a wedged consumer, exactly the
    // failure the passthrough term above was added to fix.
    // MEASURED consequence (user, HW): backpressure disengages, the shared demux
    // races through the cell at disc speed, the ring drops whole frames
    // (truncated speech) and the parse front runs away -- visible as the HUD
    // timecode SPEEDING UP and jumping to the cell's end (00:01:19) before
    // stopping. Both symptoms, one cause.
    // ⚠⚠ The predicate is NOT a bare `~draining`. `draining` is 0 both when the
    // gate is deliberately shut AND before the decode side has ever produced
    // anything -- including when it is DEAD. Re-arming on that would pin
    // backpressure on, stall the shared demux and with it VIDEO, which is
    // exactly the wedge the "unarmed until the first pop proves the decode side
    // is alive" rule above exists to prevent. `play_pts_valid` is the proof of
    // life: it is latched when a PTS-tagged frame has DISPATCHED, so
    // `play_pts_valid && ~draining` reads "audio arrived and the gate is holding
    // it back" -- a deliberate hold, the decode-path twin of pass_hold_active.
    // Bounded the same way: the gate opens on the release compare or the ~2.5 s
    // arm_timer fallback. ⚠ aud_dec_en is load-bearing too -- with audio OFF the
    // decode path never drains and never pops.
    else if (aud_frame_pop || (pass_mode && pass_hold_active)
                           || (aud_dec_en && dbg_aud_play_pts_valid && ~dbg_aud_draining))
    // ⚠ the decode-side term above no longer excludes Passthru, because in
    // Passthru the decoder is a real consumer for LPCM/MP2 and its deliberate
    // holds must feed this watchdog exactly as the wrapper's do.
                             aud_bp_wd <= 7'd125;
    // Freeze the drain watchdog while paused: the audio decoder is held (no
    // frame_pop), so without this the watchdog would expire after ~1.24 s,
    // release backpressure, and let the ring drop frames -> an audible gap /
    // A/V drift on resume from a long pause. Holding it armed keeps the demux
    // backpressured (everything is frozen anyway), so no audio is lost.
    else if (tick10 && aud_bp_armed && ~pause_aud) aud_bp_wd <= aud_bp_wd - 7'd1;
end

// ---- FRAME-STEP SESSION: the display advances while paused ----------------
// ⚠⚠ The freeze above rests on "everything is frozen anyway", which was TRUE when
// it was written and has been FALSE since frame step shipped (2026-09-13). Frame
// step is the first thing that advances the DISPLAY while paused, and `pause`
// never reaches the vld -- so each press lets the decoder consume one more picture
// OUT OF THE VBUF, while the frozen watchdog holds `ps_aud_ready` low and the
// shared demux byte stream cannot refill it. The VBUF becomes a fixed larder.
//
// MEASURED on the rig (2026-09-16, HOT_TUB_TIME_MACHINE, telemetry per press):
//   Audio=On   17 steps, vbuf_fill 84 -> 0, then `pickups` FROZEN for 18 more
//              presses -- the field report's "about 20 frames".
//   Audio=Off  35 presses -> 35 steps, vbuf_fill flat at 221..224 throughout.
// That A/B is the proof: with the audio path out of the way the same GOP structure
// steps indefinitely. ⛔ It is NOT "it stops at the next I-frame" -- the VBUF
// reaches zero, and the count moves with buffer depth, not with GOP length.
//
// A step session therefore releases the audio backpressure for the rest of the
// pause: the ring reverts to drop-on-full (its documented fallback, and
// ac3_reframer keeps every drop whole-frame-aligned, so it is clean silence and
// not a pop), and video keeps flowing so stepping is unbounded.
// ★ Audio for the stepped-past frames is DISCARDED, which is what a real player
// does -- it mutes through a frame step.
// ⚠ RESUME USED TO COST A TRANSIENT AND NO LONGER DOES -- see dvd/disp_sched.sv's
// "FRAME STEP CARRIES THE CLOCK". Releasing the backpressure here is what made
// stepping unbounded, and unbounded stepping then exposed a SECOND defect: the
// presentation clock was frozen by `pause` while the display advanced, so it fell
// one picture behind PER PRESS. MEASURED before that fix (~300 steps, resume):
// disp_lag 5057 ms held ~15 s, av_drift swinging -5478..+3174 ms; after it,
// disp_lag -23 ms immediately and av_drift 57 ms at t+3 s, on the same disc and
// script. Both fixes are needed: this one for the buffer, that one for the clock.
// ⚠ Keyed on a `step_tgl` TRANSITION, not on step_edge: step_tgl only toggles for
// a press the transport block actually ACCEPTED as a step, so a press in a menu or
// during a held scrub cannot start a session.
// ⚠ Cleared by ~pause_aud, which covers every resume (unpause, scrub release, stop
// release, a chapter skip or jump clearing pause_q) in one term. It deliberately
// SURVIVES a stop, because stepping while stopped consumes the VBUF the same way.
// ---- WHO STARTED THIS PAUSE ----------------------------------------------
// The overlays hold themselves up for the whole of a pause the user asked for with
// B1. A pause the FRAME STEP button started is not that: stepping through a scene
// should not sit behind a status line and a progress bar (2026-09-17, by user
// decision -- this reverses the earlier "the pause_q level already handles it for
// free" reading, which was true of the mechanism and wrong about what is wanted).
// ⚠ This is a VISIBILITY fact only. The disc is paused either way, so
// transport_hud keeps reading the real pause_q for its ❚❚ icon; only the "keep the
// line up" term follows this latch.
// ⚠ Cleared by ~pause_q, NOT ~pause_aud: a Stop (stopped_w) or a held scrub
// (hold_freeze) is not a frame-step pause and must keep the overlays' own rules.
// ★ B9 (Display) is unaffected and that is the point -- transport_hud toggles
// persist_q on display_edge with no pause condition at all, so Display brings the
// line up in a frame-step pause exactly as it does in a B1 pause or in playback.
reg step_paused   = 1'b0;
reg step_tgl_q    = 1'b0;
reg step_session  = 1'b0;
always @(posedge clk_sys) begin
    if (~reset_n) begin
        step_tgl_q   <= 1'b0;
        step_session <= 1'b0;
        step_paused  <= 1'b0;
    end else begin
        step_tgl_q <= step_tgl;
        if (~pause_aud)                      step_session <= 1'b0;
        else if (step_tgl ^ step_tgl_q)       step_session <= 1'b1;

        // ⚠⚠ THE SET MUST WIN, AND THIS ORDER IS THE WHOLE OF IT. `pause_q` is assigned
        // NON-BLOCKING in the transport block, so on the very cycle step_pause_go fires
        // pause_q still reads 0 -- put the `~pause_q` clear first and it wins every
        // time, the set arm is UNREACHABLE, and step_paused never leaves 0. That
        // shipped: sim stayed green (transport_hud_tb drives pause_vis directly, and
        // emu has no bench) and the HARDWARE showed the status line during a
        // frame-step pause on the first try.
        // After the set, pause_q is high for the rest of the pause, so the clear arm
        // only fires when the pause actually ends -- which is what it is for.
        // ⚠ A B1 press that STARTS a pause does not set this: step_pause_go requires
        // step_edge, so a B1 pause comes up with the overlays visible, as before.
        if (step_pause_go)                   step_paused  <= 1'b1;
        else if (~pause_q)                   step_paused  <= 1'b0;
    end
end

assign ps_aud_ready = ~(aud_ring_almost_full && aud_bp_armed && ~step_session);

// =========================================================================
// In-fabric audio decode: audio_ring read side -> dvd_audio_decode -> AUDIO_L/R.
// Decodes AC-3 (ac3_front + pcm_out, 5.1->stereo downmix) and LPCM (lpcm_unpack)
// entirely in fabric, replacing the old DDR3-ring + HPS-daemon path. DTS frames
// are dropped (no fabric DTS decoder yet; future: IEC 61937 bitstream to the
// Digital I/O board). Gated by "O5,Audio" (default On). See docs/fabric_audio.md.
// =========================================================================
// O5 On (default). The ~pass_mode term is GONE: in Passthru the decoder handles
// the LPCM/MP2 frames aud_route routes to it. Costs no fabric -- the module was
// always instantiated and never reset by the mode; `enable` only parked its FSM.
wire        aud_dec_en = aud_on;   // O5; also folded into pass_mode (issue #197)
wire  [1:0] aud_drc = status[62:61];        // O[62:61] Dynamic Range
wire        ac3_synced_dbg, ac3_err_dbg;

dvd_audio_decode #(.CLK_HZ(27000000), .AUD_HZ(48000),
                   .LPCM_INIT("dvd/dts/cb_host_lpcm.mem"),   // D4: the ADPCM codebook's halves
                   .MP2_INIT("dvd/dts/cb_host_mp2.mem")) dvd_audio_decode_inst (
    .clk         (clk_sys),
    .rst_n       (aud_rst_n & ~cb_host_rst),   // + once after the codebook copy
    .enable      (aud_dec_en & ~cb_busy),   // parked while the codebook copy runs
    .drc_mode    (aud_drc),
    // D4 / P3: the codebook copy, the engine's codebook port, and DTS on or off
    .cb_cp_mode  (cb_busy),
    .cb_lpcm_step(cb_lpcm_step),
    .cb_mp2_step (cb_mp2_step),
    .cb_lpcm_q   (cb_lpcm_q),
    .cb_mp2_q    (cb_mp2_q),
    .cb_req      (dts_cb_req),
    .cb_sel      (dts_cb_sel),
    .cb_addr     (dts_cb_addr),
    .cb_valid    (dts_cb_valid),
    .cb_data     (dts_cb_data),
    .dts_tables_ok(cb_tables_ok),
    .dbg_eng_frames  (eng_frames_w),
    .dbg_eng_refused (eng_refused_w),
    .dbg_eng_last_err(eng_last_err_w),
    .dbg_dts_active  (dts_active_w),
    .dbg_dts_dynf    (dts_dynf_w),
    .dbg_drc_capped  (drc_capped_w),
    .pause       (pause_aud),    // freeze/silence audio while paused OR a seek gesture is held
    // This aud_rst_n pulse is the GENTLE, audio-only class (flush_ctl's
    // aud_resync: a track switch, or a non-seamless display re-anchor) and NOT
    // a hard one (aud_flush: seek/mount/jump) -- selects a de-click ramp instead
    // of an instant step in the output mux. ~aud_flush because the two levels
    // can overlap (a seek inside a switch's 64 cycles) and the hard cause wins.
    .aud_soft_switch (aud_resync & ~aud_flush),
    .ring_byte   (aud_ring_byte),
    .ring_valid  (aud_ring_valid),
    .ring_ready  (dec_ring_ready),
    .frame_valid (dec_frame_valid),   // gated by the aud_route grant
    .frame_len   (aud_frame_len),
    .frame_type  (aud_frame_type),
    .lpcm_quant  (ps_aud_lpcm_quant),   // LPCM word length -> lpcm_unpack (20/24-bit depack)
    .lpcm_nch_m1 (ps_aud_lpcm_nch_m1),  // channels - 1 -> lpcm_unpack's downmix
    .lpcm_fs96   (ps_aud_lpcm_fs96),    // 96 kHz track -> half-band, or the 96 kHz NCO
    .lpcm_bad    (ps_aud_lpcm_bad),     // reserved header value -> muted
    .link96      (aud_link96),          // the HDMI link rate (AUDIO_96K, synchronised)
    .lpcm_unsup  (aud_lpcm_unsup),      // -> aud_unsupported (the popup)
    .frame_pts       (aud_frame_pts_w),
    .frame_pts_valid (aud_frame_pts_valid_w),
    .frame_seamless  (aud_frame_seamless_w),   // this frame's cell is authored seamless: no re-time
    .frame_pop   (dec_frame_pop),
    // CD-DA/WAV: raw LE PCM bytes straight from the reader (see the
    // ps_stream_fifo wr_en gate -- the two sinks are exclusive on cdda_mode).
    // The seek/mount aud_flush level doubles as the unpacker flush; the full
    // aud_rst_n reset covers it too, and the reader can't deliver a post-seek
    // byte inside the ~64-cycle flush window (a fresh sd block fetch takes
    // far longer), so no byte is ever dropped mid-pair.
    .cdda_mode   (cdda_mode_w),
    .cdda_fs     (cdda_fs_w),
    .cdda_wr_en  (stream_valid & cdda_mode_w),
    .cdda_wr_data(stream_data),
    .cdda_flush  (aud_flush),
    .cdda_full   (cdda_afull_w),
    // NCO trim: 0 unless converting (the slew retired 2026-07-02 stays gone) — NOT a
    // function of O[13]. See dec_nco_trim above.
    .nco_trim           (dec_nco_trim),
    .nco_fs_out         (dec_nco_fs),
    .dbg_play_cnt       (aud_play_cnt),          // DVD-FORK (telemetry)
    .dbg_gate_cnt       (aud_gate_cnt),          // DVD-FORK (telemetry)
    .dispatch_pts       (aud_dispatch_pts),
    .dispatch_pts_valid (aud_dispatch_pts_valid),
    // PTS-scheduled playback START (lip-sync v3): the 48 kHz drain is held until
    // STC >= first_buffered_pts + av_ofs, setting phase at the PCM-FIFO EXIT (the
    // only place it's settable); underruns re-arm so audio re-enters at phase.
    // Off together with the rest of the scheduler (O[13] A/V Sync Off) so free-run
    // stays a clean diagnostic.
    // ALSO free-run while a DISC MENU is active: menu audio is background music (no
    // lip-sync), and in Smooth mode (keep_vbuf) the video buffer runs deep during a
    // transition so the STC lags - STC-gating the menu audio to that lagging clock
    // starves the drain = the "audio dropout during T2 transitions". Free-running the
    // menu audio decouples it (harmless in Snappy, where the video is already current).
    // docs/dvd_menu_refinements.md §5c.
    // ...and free-run in CD-DA/WAV mode: raw PCM has no PTS to schedule
    // against (the drain gate would only ever release via the fallback timer).
    .sched_en           (~av_freerun & ~cdda_mode_w),   // THE STC IS A CLOCK: menus follow the same rule (docs/stc_freerun.md)
    .stc_anchored       (av_stc_anchored),
    .disp_anchored      (av_disp_anchored),  // THE STC IS A CLOCK: playback releases only once the clock is on the DISPLAY timeline
    // Arrival front for the mid-play catch-up (Shea-Stadium ratchet fix): the
    // newest PARSE-time audio PTS — audio may skip forward only when current
    // audio has actually arrived. See head_catchup in dvd_audio_decode.sv.
    .arr_pts            (ps_aud_frame_pts),
    .arr_pts_valid      (ps_aud_frame_pts_valid),
    .video_live         (video_live_s2),   // start audio together with the (STD-held) video start;
                                           // also confines the stale-skip to the load window
                                           // (treadmill fix — see head_stale in dvd_audio_decode.sv)
    .stc                (av_stc),
    .anchor_pulse       (av_anchor_pulse),   // THE STC IS A CLOCK: re-base play_err across a display re-anchor
    .anchor_delta       (av_anchor_delta),
    .anchor_disc        (aud_anchor_disc),   // display CONTENT jump (not the first anchor) -> re-time step 8
    .av_ofs             (av_ofs),
    .audio_l     (dec_raw_l),
    .audio_r     (dec_raw_r),
    .ac3_synced  (ac3_synced_dbg),
    .ac3_err     (ac3_err_dbg),
    .dbg_ac3_resets    (),
    .dbg_ac3_err_resets (),
    .dbg_draining       (dbg_aud_draining),
    .dbg_play_pts_valid (dbg_aud_play_pts_valid),
    .dbg_armed_data     (dbg_aud_armed_data),
    .dbg_skip_run       (dbg_aud_skip_run),
    .dbg_play_pts       (dbg_aud_play_pts),
    // drift-instrument round (overlay rows 13/16/17/18; see the overlay comment)
    .dbg_rearm_cnt      (dbg_aud_rearm_cnt),
    .dbg_fbrel_cnt      (dbg_aud_fbrel_cnt),
    .dbg_skip_cnt       (dbg_aud_skip_cnt),
    .dbg_catch_cnt      (dbg_aud_catch_cnt),
    .resync_req         (aud_resync_req),    // stale re-time latch -> flush_ctl.aud_rephase_req
    .dbg_play_err       (dbg_aud_play_err),
    .dbg_cur_codec      (dbg_cur_codec_w),
    .dbg_mp2_avalid     (dbg_mp2_avalid_w),
    .dbg_mp2_s_nz       (dbg_mp2_s_nz_w),
    .dbg_mp2_pcm_nz     (dbg_mp2_pcm_nz_w)
);
wire [32:0] dbg_aud_play_pts;
wire [3:0]  dbg_aud_rearm_cnt, dbg_aud_fbrel_cnt;
wire [7:0]  dbg_aud_skip_cnt;
wire [3:0]  dbg_aud_catch_cnt;
assign telem_aud_disc = {dbg_aud_skip_cnt, dbg_aud_catch_cnt, dbg_aud_rearm_cnt};
wire [15:0] dbg_aud_play_err;

// =========================================================================
// IEC 61937 S/PDIF passthrough (dvd/iec61937_wrap.sv, Path B). In Passthru
// mode (O6) this is the ring's reader: it wraps the UNDECODED AC-3/DTS frames
// in IEC 61937 data-bursts and biphase-encodes them onto SPDIF_PASS (clk_audio
// domain). sys_top muxes SPDIF_PASS onto the S/PDIF pin while SPDIF_PASS_EN.
// frame_samples=0 -> the formatter uses the codec default burst period (AC-3
// 1536; DTS 512 until the DTS reframer supplies the real sample count).
// =========================================================================
// clk_audio (24.576 MHz) reset synchronizer: async assert, sync deassert.
reg [1:0] aud_rsync = 2'b00;
always @(posedge CLK_AUDIO or negedge aud_rst_n)
    if (!aud_rst_n) aud_rsync <= 2'b00;
    else            aud_rsync <= {aud_rsync[0], 1'b1};
wire rst_audio_n = aud_rsync[1];

iec61937_wrap #(.FIFO_AW(8)) iec61937_wrap_inst (
    .clk_sys      (clk_sys),
    .rst_sys_n    (aud_rst_n),
    .enable       (pass_mode),
    // LPCM/MP2 in Passthru: the decoder's stereo output, re-sampled inside the
    // wrapper at its own 48 kHz frame rate and sent with the non-PCM flag clear.
    .pcm_mode     (pass_mode & rt_pcm_session),
    .pcm_l_i      (dec_audio_l),
    .pcm_r_i      (dec_audio_r),
    .byte_swap    (pass_bswap),
    .mute_i       (css_scrambled),   // CSS source: drain frames, emit PCM silence
    .ring_byte    (aud_ring_byte),
    .ring_valid   (aud_ring_valid),
    .ring_ready   (pass_ring_ready),
    .frame_valid  (pass_frame_valid),  // gated by the aud_route grant
    .frame_len    (aud_frame_len),
    .frame_type   (aud_frame_type),
    .frame_samples(16'd0),
    .frame_pts    (aud_frame_pts_w),
    .frame_pts_valid(aud_frame_pts_valid_w),
    .frame_pop    (pass_frame_pop),
    // A/V sync: slave passthrough audio to the video STC (same as the decode
    // path) so it tracks the display timeline instead of the parse front.
    // MENU DOMAIN FREE-RUNS (2026-08-31): menus aren't lip-synced (the same
    // rule that forces av_vid_hold off for menu_active), and the §5d keep_vbuf
    // audio-continuity design preserves a near-full ring of OLD-loop-timeline
    // audio across menu->menu transitions — holding those frames against a
    // fresh post-transition anchor is a CIRCULAR STALL (hold -> ring full ->
    // backpressure -> demux jammed -> new menu's video can't parse -> no
    // vid_pts/STC -> hold persists), MEASURED wedged ~20 s on a T2 menu hop
    // until the next user jump reset it (docs/iec61937.md "menu freeze").
    // Free-running menus plays the continuity audio immediately (decode-path
    // parity) and cannot wedge; title entry pulses aud_flush, so title sync
    // re-arms cleanly.
    .sync_armed   (~av_freerun),        // THE STC IS A CLOCK: menus follow the same rule (docs/stc_freerun.md)
    // ★ disp_anchored, NOT stc_anchored. Releasing on the provisional parse-front
    // anchor emits real bursts and then holds ~1.6 s when the display's first tagged
    // picture pulls the clock back -- a real->hold->real flap, which is exactly the
    // receiver-acquisition failure this module's own sync_en comment describes.
    // (The wrapper is otherwise SELF-CORRECTING, unlike the decode path: it paces
    // every frame against the clock instead of latching a phase once, which is why
    // the permanent 1.6 s lead was a decoded-audio defect only.)
    .stc_anchored (av_disp_anchored),
    .stc          (av_stc),
    .av_ofs       (av_ofs),
    .clk_audio    (CLK_AUDIO),
    .rst_audio_n  (rst_audio_n),
    .spdif_o      (SPDIF_PASS),
    .hdmi_sck_o   (HDMI_BS_SCK),
    .hdmi_ws_o    (HDMI_BS_WS),
    .hdmi_sd_o    (HDMI_BS_SD),
    .bs_l_o       (),
    .bs_r_o       (),
    .bs_nonpcm_o  (),
    .bs_stb_o     (bs_stb_w),
    .dbg_word     (),
    .dbg_word_stb (),
    .dbg_burst_stb (),
    .dbg_burst_real(),
    .dbg_burst_held(),
    .hold_active_o (pass_hold_active)
);

// =========================================================================
// STD MUX-LEAD HOLD (2026-07-02): DVD interleaves audio ~0.5 s BEHIND the video
// for the same presentation time (video needs VBV lead), so a real player's
// System Target Decoder displays video ~0.5 s behind the demux position.
// Displaying the first decoded frame immediately put our video that far AHEAD
// of the audio's arrival timeline — audio trailed by the per-disc mux depth
// (Matrix +470 ms measured by bench/dvd/aud_pts_chain_tb on the real VOB) and
// no output-side scheduling could fix it. Hold the governor's FIRST pickup
// until the audio side has latched a dispatchable frame at/past the STC anchor
// (play_pts caught up = the audio for the first displayable frame has ARRIVED;
// the stale-skip has already discarded the pre-anchor backlog by then). The
// VBUF flood cushion buffers the deferred video. Fallback ~1.24 s so an
// audio-less / PTS-less clip (raw ES bring-up files) can't hold video forever.
// Asserted from the clip-load flush; the rising edge also re-arms video_live
// inside the governor, so a reload behaves exactly like a cold start.
// =========================================================================
reg         av_vid_hold;
reg  [6:0]  av_vid_hold_tmr;                    // tick10s; all ones ~ 1.27 s fallback
wire signed [34:0] play_vs_anchor =
    $signed({2'b0, dbg_aud_play_pts}) - $signed({2'b0, av_stc});
// ⚠ STAYS on av_stc_anchored, deliberately. This is the video pickup-hold's release,
// and audio's playback release now waits for the FIRST PICKUP (disp_anchored). Making
// this wait for disp_anchored too would close the loop: no pickup without audio, no
// audio without a pickup, broken only by the 1.24 s fallback on every single load.
// It is not circular as written -- this reads the play_pts LATCH, taken at DISPATCH,
// which runs freely while the drain gate is shut.
wire aud_caught = av_stc_anchored && dbg_aud_play_pts_valid &&
                  (play_vs_anchor >= -35'sd4500);   // within ~50 ms of the anchor
// THE STC IS A CLOCK (docs/stc_freerun.md): the hold is UNIVERSAL — menus follow
// the same rule as titles (a menu clip with speech is lip-synced the same way).
// What made the old menu exemption necessary was the fallback: a menu with no
// audio ate the full ~1.24 s every keep_vbuf hop. Now a load whose ring has
// received NO audio frame within ~155 ms of the anchor releases at once (a
// still, a silent title, a bare ES); a load with audio waits for it as before.
reg aud_seen;
always @(posedge clk_sys)
    if (!aud_rst_n)          aud_seen <= 1'b0;
    else if (aud_frame_valid) aud_seen <= 1'b1;
always @(posedge clk_sys) begin
    // ⚠⚠ RESTORED 2026-09-07 after a HW report. Stage 1 deleted this arm on the
    // theory that "menus follow the same rule", and replaced it with the
    // !aud_seen escape below. That escape only fires when NO audio has arrived at
    // all -- and menus with an intro, a logo chain or background music have
    // audio, so for exactly those the full ~1.24 s hold came back PER keep_vbuf
    // hop. The comment deleted with this block had already named both reported
    // symptoms: "freezing deep menus (numbers never picked up) and keeping
    // video_live=0 (which blocks the highlight render gate + nav_pci fallback)".
    // MEASURED as: Thayer's Quest and Tomb Raider freeze before reaching a menu
    // with the VBUF full; Harry Potter Interactive and Scene It lose their
    // highlights entirely (Scene It reports no highlight TARGETS at all, which is
    // the nav_pci fallback being starved, not a render problem).
    //
    // The STD hold exists to defer the first FEATURE frame ~0.5 s so lip-synced
    // audio muxed behind the video can catch up. A menu hop is not that, and the
    // hold re-arms on EVERY load flush -- so on a menu it is pure latency with a
    // video_live=0 side effect that other subsystems read as "no picture yet".
    // A file MOUNT cannot be swallowed here even if a menu was up on the old
    // disc: the reader's `start` clears menu_dom (-> menu_active) on the first
    // cycle of the mount while pipe_rst_n stays low for ~64 cycles, so the
    // !pipe_rst_n arm below always latches the hold (verified 2026-08-28).
    // ⚠ The !aud_seen escape is KEPT -- it is a real improvement for a silent
    // TITLE, which used to eat the whole 1.24 s fallback for nothing.
    if (menu_active) begin
        av_vid_hold     <= 1'b0;
        av_vid_hold_tmr <= '0;
    end else if (!pipe_rst_n || lin_junction) begin
        av_vid_hold     <= 1'b1;                // held from every load/reset (and a linear junction: it is one)
        av_vid_hold_tmr <= '0;
    end else if (av_vid_hold) begin
        if (tick10) av_vid_hold_tmr <= av_vid_hold_tmr + 7'd1;
        if (aud_caught || (&av_vid_hold_tmr) ||
            (!aud_seen && av_vid_hold_tmr[4]))         // ~155 ms and no audio has arrived at all
            av_vid_hold <= 1'b0;                        // sticky-off until next load
    end
end
// 2-FF into the decoder clock for the governor
reg vid_hold_s1, vid_hold_s2;
always @(posedge clk_dec) begin
    vid_hold_s1 <= av_vid_hold;
    vid_hold_s2 <= vid_hold_s1;
end

// 2-FF the gamepad pause (clk_sys origin) into the decoder clock for the governor
// (resample_addrgen freezes the frame while paused; av_sync freezes the STC in
// clk_sys). pause changes at human speed, so a plain 2-FF sync is sufficient.
reg pause_s1, pause_dec;
// DVD-FORK (frame step B18): a clk_sys press crossed into clk_dec as a ONE-CYCLE
// pulse. ⚠ A level would be wrong twice over -- clk_dec is faster than the press,
// so a level would permit many pickups, and the arm in resample_addrgen is what
// makes "one press = one frame" structural. Toggle-crossed so no press is lost to
// the clock ratio: the clk_sys side flips a bit, the clk_dec side edge-detects it.
reg  step_t1 = 1'b0, step_t2 = 1'b0, step_t3 = 1'b0;  // clk_dec (step_tgl is declared with the
                                      // transport regs -- it is written up there)
wire step_dec = step_t2 ^ step_t3;    // one clk_dec cycle per press
always @(posedge clk_dec) begin
    pause_s1  <= pause_gov;   // manual pause OR a held seek gesture (freeze the governor frame)
    pause_dec <= pause_s1;
    step_t1   <= step_tgl;
    step_t2   <= step_t1;
    step_t3   <= step_t2;
end

// 2-FF the resolved Film 24p/25p mode (clk_sys origin) into the decoder clock for the
// governor. In this mode the core raster IS the film rate (23.976/25 Hz), so
// resample_addrgen forces cur_show=1 (one decoded frame per refresh; ascal does the
// pulldown to HDMI). SHOW_N=1 is rate-agnostic, so the single filmp flag serves both
// NTSC 24p and PAL 25p. Slow-changing (human toggle or the hysteretic detector) + the
// modeline walk re-arms the raster on the same edge, so a plain 2-FF sync suffices.
// See docs/film_24p_plan.md §9.
reg filmp_s1_dec, filmp_dec;
always @(posedge clk_dec) begin
    filmp_s1_dec <= filmp_eff;
    filmp_dec    <= filmp_s1_dec;
end

// DVD-FORK (field blend, docs/field_blend.md): Deinterlace = Blend (O[51:50] == 2;
// was O[49] Progressive Deint). Gated on ~interlaced_eff -- NOT fields_eff: 240p
// (p240_eff) is a sub-mode of the interlaced 15 kHz raster whose decoder emits FRAMES,
// and this feature is for the progressive 480p/576p raster only. A human toggle plus a
// boot-static verdict, so a plain 2-FF into clk_dec suffices (the filmp_dec shape
// above); the addrgen only acts on it at a scan start.
wire blend_en = (deint_mode == 2'd2) & ~interlaced_eff;
reg  blend_s1_dec, blend_en_dec;
always @(posedge clk_dec) begin
    blend_s1_dec <= blend_en;
    blend_en_dec <= blend_s1_dec;
end
// DVD-FORK (progressive bob, docs/field_blend.md "Bob"): Deinterlace = Bob on the
// progressive raster -- field_blend's other kernel. Same ~interlaced_eff gate (on the
// Interlaced raster Bob is ascal's, HDMI_BOB_DEINT). ~filmp_eff: the Film 24p/25p
// raster scans a picture about once, so a bob there would show one field and drop the
// other; a true-interlaced picture on that raster stays woven (Blend still engages).
wire bob_en = (deint_mode == 2'd1) & ~interlaced_eff & ~filmp_eff;
reg  bob_s1_dec, bob_en_dec;
always @(posedge clk_dec) begin
    bob_s1_dec <= bob_en;
    bob_en_dec <= bob_s1_dec;
end

// Drain-gate live-state debug taps from dvd_audio_decode. dbg_aud_play_pts /
// dbg_aud_play_pts_valid feed the STD mux-lead hold above (aud_caught); the
// draining/armed/skip taps stay wired for future diagnosis. The lip-sync drift
// saga is CLOSED (PR #62, flags_commit, round-12 HW-confirmed), so the
// drift-instrument overlay view that once displaced the AC-3 reset counters on
// rows 14/15 is retired — those rows are back to the AC-3 self-heal reset
// counters (see the overlay instantiation below).
wire dbg_aud_draining, dbg_aud_play_pts_valid, dbg_aud_armed_data, dbg_aud_skip_run;

// NATURAL-TRANSITION AUDIO DRAIN (2026-09-18, Scooby-Doo 2 "commentary cut off").
// A cell command / POST jump used to wait for the VIDEO path only, then fire
// aud_flush over a ring still holding up to ~1.3 s of the cell's audio. This is
// the audio half of the reader's gate: nothing committed left in the ring, the
// decoder not holding a due frame back, settled for ~128 ms. consumer_alive is
// the ring-drain watchdog, so with audio Off / no stream / a wedged decoder it
// reads drained at once and navigation never waits on a consumer that isn't
// consuming. Design + measurement: dvd/aud_drain.sv, docs/dvd_nav.md.
aud_drain aud_drain_inst (
    .clk            (clk_sys),
    .rst_n          (reset_n),
    .frames_avail   (aud_frames_avail),
    .consumer_alive (aud_bp_armed),
    .dec_holding    (aud_dec_en && dbg_aud_play_pts_valid && ~dbg_aud_draining),
    .drained        (aud_drained_w)
);

// =========================================================================
// The presentation clock in clk_sys (dvd/av_sync.sv): a MIRROR of the
// free-running STC dvd/disp_sched.sv keeps in clk_dec, plus the A/V phase
// telemetry. Nothing here anchors, counts or slews anything any more — see
// docs/stc_freerun.md. av_refresh_tick stays: the VM's cell clock, the idle
// logo and the subpicture walk still count raster frames.
// =========================================================================
reg  core_vs_prev_sys;
wire av_refresh_tick = ~core_vs_prev_sys & core_v_sync;   // one pulse per displayed image
always @(posedge clk_sys or negedge reset_n) begin
    if (!reset_n) core_vs_prev_sys <= 1'b0;
    else          core_vs_prev_sys <= core_v_sync;
end

wire        av_anchor_pulse;
wire signed [33:0] av_anchor_delta;
av_sync av_sync_inst (
    .clk                (clk_sys),
    .rst_n              (reset_n),       // the core reset ONLY: a keep_vbuf menu hop must not blank the clock the ring drains against
    .mirror_data        (stc_mirror_sys),
    .mirror_valid       (stc_mirror_valid),
    .delta_data         (av_anchor_delta_w[33:0]),
    .delta_valid        (av_anchor_delta_valid),
    .vid_pts            (ps_vid_pts),
    .vid_pts_valid      (ps_vid_pts_valid),
    .dispatch_pts       (aud_dispatch_pts),
    .dispatch_pts_valid (aud_dispatch_pts_valid),
    .stc                (av_stc),
    .stc_anchored       (av_stc_anchored),
    .disp_anchored      (av_disp_anchored),
    .anchor_pulse       (av_anchor_pulse),
    .anchor_delta       (av_anchor_delta),
    .drift              (av_drift),
    .buf_lag            (),
    .reanchor_count     ()
);

// Priority arbiter on the DDRAM port: decoder (mem_shim_burst) is the only master
// now (audio no longer writes to DDR3). The audio master inputs are tied off; the
// arbiter is retained so the proven decoder DDR path is untouched.
ddr_arb ddr_arb_inst (
    .clk               (clk_mem),
    .rst_n             (reset_n),
    // decoder master (from mem_shim_burst)
    .dec_address       (burst_ddr_addr),
    .dec_burstcount    (burst_ddr_burstcnt),
    .dec_read          (burst_ddr_read),
    .dec_write         (burst_ddr_write),
    .dec_writedata     (burst_ddr_writedata),
    .dec_byteenable    (burst_ddr_byteenable),
    .dec_waitrequest   (arb_dec_waitrequest),
    .dec_readdata      (arb_dec_readdata),
    .dec_readdatavalid (arb_dec_readdatavalid),
    // audio master tied off (in-fabric decode no longer writes DDR3)
    .aud_address       (29'd0),
    .aud_burstcount    (8'd1),
    .aud_write         (1'b0),
    .aud_writedata     (64'd0),
    .aud_byteenable    (8'h00),
    .aud_waitrequest   (),
    // slave side -> DDRAM
    .ddr_address       (arb_ddr_addr),
    .ddr_burstcount    (arb_ddr_burstcnt),
    .ddr_read          (arb_ddr_read),
    .ddr_write         (arb_ddr_write),
    .ddr_writedata     (arb_ddr_writedata),
    .ddr_byteenable    (arb_ddr_byteenable),
    .ddr_waitrequest   (DDRAM_BUSY),
    .ddr_readdata      (DDRAM_DOUT),
    .ddr_readdatavalid (DDRAM_DOUT_READY)
);

// =========================================================================
// Video ES clock-domain crossing: ps_demux (clk_sys 27 MHz) -> decoder (clk_dec
// 81 MHz, 3x27). The decoder was COMPUTE-bound at 27 MHz (bridge idle ~100%, core_busy
// high) — raising mpeg2video.clk (27->54->81) raises decode throughput, but its stream
// input now lives in the clk_dec domain, so the ES bytes must cross domains here.
// A dual-clock fifo_dc carries the byte; a 1-deep "head" register on the read side
// converts the FIFO's pull (rd_en -> data next cycle) into the held valid/consume
// handshake the decoder wants. The ES byte rate (a few Mbit/s) is tiny vs 81 MHz,
// so the adapter's <=1-byte-per-2-cycles ceiling is never a limit.
// =========================================================================
// dvd/vidfeed_cdc.sv: dual-clock FIFO + a one-byte-at-a-time pull adapter that is
// byte-exact (no drop/dup) under backpressure on both sides — verified by
// bench/dvd/vidfeed_cdc_tb.sv. (An earlier inline adapter dropped a byte when
// core_busy toggled mid-pop, garbling EVERY clip incl. susi.)
wire       vidfeed_wr_ready;
wire [7:0] dec_stream_data;
wire       dec_stream_mark;    // DVD-FORK (PTS association): rides with its byte through the CDC
wire       dec_stream_valid;   // 1 = byte consumed by decoder this cycle

// DVD-FORK (PTS association, docs/av_sync.md "THE STC IS A CLOCK"): the video
// PTS crosses into the decoder clock beside its marked byte (mpeg2video pairs
// them), and the tag of every picture the display picks up crosses back so
// telemetry word 11 can report disp_lag = displayed PTS - STC: the picture on
// SCREEN against the clock the audio is scheduled by. Stage 0 measures it;
// Stage 1 (the display scheduler) is what drives it to ~0.
wire [32:0] dec_pts_in;     wire dec_pts_in_valid;       // clk_dec
// ⚠⚠ THIS CDC WAS MISSING FOR THE WHOLE OF STAGE 0 AND STAGE 1 (fixed 2026-09-07).
// The wires were declared here and consumed by mpeg2video, and mpeg2video's own
// comment even said the PTS was "already crossed into clk (emu pts_cdc)" -- but no
// such instance existed, so Quartus tied both low and the decoder NEVER RECEIVED A
// VIDEO PTS. The scheduler therefore anchored its clock to 0 at the first (untagged)
// pickup and ran open-loop on extrapolation alone for every disc.
// ★ It hid because every A/V instrument referenced the clock to itself: with no tags,
// disp_lag compares the clock against the scheduler's own extrapolation, so it reads
// ~0 no matter how wrong the clock is, and that "~0" was read as the scheduler
// working. It was found by adding word 15 -- the clock's own HISTORY (prov_seen=0,
// first_tagged=0, reanchors=1) -- which is the first instrument here that could
// disagree with the clock instead of being derived from it.
// ⚠ No bench could have caught it: pts_assoc_tb and pts_chain_tb drive pts_in
// directly, and there is no emu-level bench. A missing INSTANCE also raises no
// implicit-net warning, because the wire is properly declared (cf. the
// implicit-net-silent-kill lesson, which the 10236 gate does cover).
// Video PTS arrive about once per VOBU (~0.5 s), orders of magnitude slower than the
// toggle handshake, so nothing is dropped.
pts_cdc #(.W(33)) pts_cdc_vid (
    .src_clk(clk_sys), .src_rst_n(reset_n), .src_data(ps_vid_pts), .src_valid(ps_vid_pts_valid),
    .dst_clk(clk_dec), .dst_rst_n(reset_n), .dst_data(dec_pts_in), .dst_valid(dec_pts_in_valid));

// ---- THE STC IS A CLOCK (docs/stc_freerun.md) -------------------------------
// The 90 kHz tick: clk_sys/300 exactly, the same crystal the raster and the
// audio NCO run from, so the clock's RATE is theirs by construction. It is
// crossed into clk_dec by a toggle (ticks are ~1000 clk_dec apart; none is ever
// lost) and counted by dvd/disp_sched.sv inside mpeg2video, which owns the
// clock's phase. Everything in clk_sys reads a MIRROR that the scheduler sends
// across on every tick.
// ★ Standard Convert scales this tick (dvd/std_rate.sv), and at unity it lands on the same
// cycles as stc_div == 299. stc_div itself stays a TRUE clk_sys/300: nav_trace's `free`
// counter maps entries onto the HPS's clock and must not scale with the STC.
reg  [8:0] stc_div;
reg        stc_tog;
wire       stc_rate_tick;
std_rate std_rate_i (
    .clk      (clk_sys),
    .rst_n    (reset_n),
    .slow     (std_conv_active),       // conversion is PAL->NTSC only: a PAL disc slows by 960/1001
    .nco_fs   (dec_nco_fs),
    .tick     (stc_rate_tick),
    .nco_trim (dec_nco_trim)
);
always @(posedge clk_sys or negedge reset_n)
    if (!reset_n) begin stc_div <= 9'd0; stc_tog <= 1'b0; end
    else begin
        stc_div <= (stc_div == 9'd299) ? 9'd0 : stc_div + 9'd1;
        if (stc_rate_tick) stc_tog <= ~stc_tog;
    end
reg  stc_t1, stc_t2, stc_t3;
always @(posedge clk_dec or negedge reset_n)
    if (!reset_n) begin stc_t1 <= 1'b0; stc_t2 <= 1'b0; stc_t3 <= 1'b0; end
    else begin stc_t1 <= stc_tog; stc_t2 <= stc_t1; stc_t3 <= stc_t2; end
wire stc_tick_dec = stc_t2 ^ stc_t3;

// half the raster's image-scan period in ticks: 1501.5/2 at 480p and per 480i
// field, 900 PAL, 1876.9 film24, 1800 film25 -- the pickup-opportunity grid.
// Keyed on pal_eff = the SOURCE: while converting, the STC is scaled so one refresh of the
// film raster is still one source picture period in ticks (3600 PAL, 3753.75 NTSC).
// Mode flags are levels that change at human speed; a 2-FF sync suffices.
reg  pal_s1_dec, pal_dec_l;
always @(posedge clk_dec) begin pal_s1_dec <= pal_eff; pal_dec_l <= pal_s1_dec; end
// DVD-FORK (native 240p): 262 lines x 63.556 us = 1498.6 ticks, half 749; PAL 312 lines
// x 64 us = 1797.8, half 899. One off the interlaced values they sit beside, because the
// progressive frame scan and the interlaced FIELD scan are very nearly the same duration.
reg  p240_s1_dec, p240_dec_l;
always @(posedge clk_dec) begin p240_s1_dec <= p240_eff; p240_dec_l <= p240_s1_dec; end
// Standard Convert's analog path: one 59.94 Hz field or frame is 1440 ticks of the slowed STC.
reg  conv_an_s1_dec, conv_an_dec;
always @(posedge clk_dec) begin conv_an_s1_dec <= std_conv_an; conv_an_dec <= conv_an_s1_dec; end
wire [15:0] half_scan_dec = conv_an_dec ? 16'd720
                          : filmp_dec  ? (pal_dec_l ? 16'd1800 : 16'd1877)
                          : p240_dec_l ? (pal_dec_l ? 16'd899  : 16'd749)
                                       : (pal_dec_l ? 16'd900  : 16'd750);
reg  sched_en_s1, sched_en_dec;
always @(posedge clk_dec) begin sched_en_s1 <= ~av_freerun; sched_en_dec <= sched_en_s1; end
// trick play's display cadence (disp_sched cad_en): a level, two flops into clk_dec
reg  trick_cad_s1, trick_cad_dec;
always @(posedge clk_dec) begin trick_cad_s1 <= trick_hold; trick_cad_dec <= trick_cad_s1; end

wire [32:0] core_stc;            wire core_stc_anchored;                 // clk_dec
wire        core_disp_anchored;   // clk_dec: the clock is on the DISPLAY timeline, not the parse front
wire        core_anchor_req;     wire signed [33:0] core_anchor_delta;   // clk_dec
wire        core_anchor_disc;    // clk_dec: that re-anchor was a CONTENT PTS jump
wire        core_cc_credit_valid; wire [2:0] core_cc_credit;   // clk_dec: captions owed to the picture just picked up
wire signed [33:0] core_disp_lag; wire core_disp_lag_valid;              // clk_dec
wire  [7:0] core_sched_flags; wire [15:0] core_sched_dur;               // clk_dec instrument
wire [34:0] stc_mirror_sys;      wire stc_mirror_valid;                  // clk_sys
wire [34:0] av_anchor_delta_w; wire av_anchor_delta_valid;
wire signed [33:0] disp_lag_sys;  wire disp_lag_sys_valid;
pts_cdc #(.W(35)) pts_cdc_stc (          // the clock, every tick
    .src_clk(clk_dec), .src_rst_n(reset_n), .src_data({core_disp_anchored, core_stc_anchored, core_stc}), .src_valid(stc_tick_dec),
    .dst_clk(clk_sys), .dst_rst_n(reset_n), .dst_data(stc_mirror_sys), .dst_valid(stc_mirror_valid));
pts_cdc #(.W(35)) pts_cdc_delta (        // each re-anchor's delta + whether it was a content jump
    .src_clk(clk_dec), .src_rst_n(reset_n), .src_data({core_anchor_disc, core_anchor_delta}), .src_valid(core_anchor_req),
    .dst_clk(clk_sys), .dst_rst_n(reset_n), .dst_data(av_anchor_delta_w), .dst_valid(av_anchor_delta_valid));

// ---- CONTENT-DISCONTINUITY AUDIO RE-PHASE (2026-09-07) ---------------------
// ⛔ RETIRED AS AN AUDIO RESET 2026-09-29: flush_ctl ignores disc_rephase now, and
// the re-phase happens IN BAND in dvd/dvd_audio_decode.sv (IN-BAND TIMELINE
// RE-TIME), at the audio frame whose PTS steps off the timeline. A reset here --
// when the PICTURE crosses -- discarded the ring's ~1.1-1.4 s of the new content's
// opening at every non-seamless join (docs/nonseamless_audio.md 4a). The pulse
// and its cooldown below drive NOTHING now (flush_ctl's re-phase input is the
// audio decoder's resync_req instead); the history that follows is why a
// re-phase is needed at all.
// The display re-anchored because a tagged picture's PTS jumped off the current
// timeline -- a cell change, a menu hop, a PGC boundary. Re-phase the audio chain
// so it lands on the NEW timeline instead of continuing on the old one.
//
// ★ This is what VLC does at the same points, and reading it is what settled the
// design: modules/access/dvdnav.c raises ES_OUT_RESET_PCR on every
// DVDNAV_CELL_CHANGE and DVDNAV_HOP_CHANNEL, and es_out.c's EsOutChangePosition
// flushes EVERY es (audio included), resets the clock and re-enters buffering.
// VLC keeps one clock for menus and titles alike -- there is no menu exemption --
// but it never carries buffered audio across a discontinuity. We did, and each
// re-anchor left a lip-sync step nothing could heal (4-6 a minute in menus).
//
// ⚠ A SEAMLESS-BRANCH junction must NOT flush audio: the qualifier lives in
// dvd/flush_ctl.sv (cell_seamless), which is where every flush decision is made
// and the only one of the two with a bench. The full reasoning and the disc
// measurements behind it are at that site.
// ⚠ A suppressed pulse still burns the cooldown below. That is deliberate and
// conservative -- the alternative is the same test written in two places.
// ⚠ RATE LIMITED to one re-phase per ~0.5 s. A re-phase costs a short audio gap
// (the drain gate re-fills), and disc_w can fire twice around one junction as the
// new timeline settles; without the cooldown a burst of re-anchors would machine-gun
// the audio.
// ⛔ THIS USED TO READ "Titles are unaffected either way -- they re-anchor about once per
// playback (MEASURED: reanchors=1 over 80 s on APOLLO_13)". APOLLO_13 is ONE CONTINUOUS
// TITLE. A seamless-branch title re-anchors at every branch point -- The Matrix has nine,
// in the plain movie as well as the rabbit branch -- and each one cost about a second of
// audio. That is the measurement the cell_seamless gate above exists for; do not read the
// old sentence as evidence that a title cannot re-anchor often.
reg  [5:0]  rephase_cool;                       // tick10s; ~0.62 s
wire        rephase_req = av_anchor_delta_valid && av_anchor_delta_w[34];
assign aud_anchor_disc = rephase_req;           // the decoder's orphaned-latch trigger (IN-BAND RE-TIME step 8)
always @(posedge clk_sys or negedge reset_n)
    if (!reset_n) begin
        rephase_cool <= 6'd0; aud_disc_rephase <= 1'b0;
    end else begin
        aud_disc_rephase <= 1'b0;
        if (rephase_cool != 6'd0) begin
            if (tick10) rephase_cool <= rephase_cool - 6'd1;
        end else if (rephase_req) begin
            aud_disc_rephase <= 1'b1;
            rephase_cool     <= 6'd63;
        end
    end
pts_cdc #(.W(34)) pts_cdc_disp (         // telemetry word 11
    .src_clk(clk_dec), .src_rst_n(reset_n), .src_data(core_disp_lag), .src_valid(core_disp_lag_valid),
    .dst_clk(clk_sys), .dst_rst_n(reset_n), .dst_data(disp_lag_sys), .dst_valid(disp_lag_sys_valid));
reg signed [33:0] av_disp_lag;
always @(posedge clk_sys)
    if (!reset_n)                av_disp_lag <= 34'sd0;
    else if (disp_lag_sys_valid) av_disp_lag <= disp_lag_sys;

// DVD-FORK (menu-hop zero stuffing, docs/quant_matrix.md 13q): at a keep_vbuf
// menu->menu hop the OUTGOING cell is cut at an arbitrary byte and the landing's
// 00 00 01 B3 follows it directly; the vld, left mid-VLC by the cut, can swallow
// that header and dequantise the landing still with the previous menu's matrix
// (the "deep fried" still). es_stuff puts 128 bytes of MPEG-2 zero_byte stuffing
// in front of the FIRST byte ps_demux emits after the hop's pipe reset, so the
// parser is guaranteed to hit its natural error/start-code hunt before the
// header arrives. Armed on EVERY jump/seek ack (es_stuff_arm): the keep_vbuf hop
// AND the flushing jump (13r). The zeros ride the ordinary byte path, so the
// PTS-association coordinate (vbuf_pos) stays exact and the mark stays on the
// landing's real byte. Gate: bench/dvd/run_es_stuff.sh, run_menu_junction.sh
// [J3]/[J4]; wiring: tools/check_es_stuff_wiring.py (emu has no bench).
// TRICK PLAY ES FILTER (dvd/trick_es_filter.sv): in trick play each read ends with the
// start of the picture after the reference frame; the filter keeps exactly the
// reference frame. A wire when trick play is off. Reset by the pipe reset: the entry
// seek restarts its hunt for a sequence header.
wire [7:0] tf_byte;
wire       tf_mark, tf_valid, tf_ready;
wire [15:0] tf_skip_n, tf_pair_n;
wire [7:0] sa_byte;
seq_aspect seq_aspect_inst (
    .clk       (clk_sys),
    .rst_n     (pipe_rst_n),
    .force_asp (rd_lin_asp),
    .in_byte   (ps_vid_byte),
    .take      (ps_vid_valid & ps_vid_ready),
    .out_byte  (sa_byte)
);
trick_es_filter trick_es_filter_inst (
    .clk       (clk_sys),
    .rst_n     (front_rst_n),
    .en        (trick_hold),
    .once      (raw_mode_w),          // a segment is one picture, then nothing
    .cut_o     (seg_cut_w),
    .in_byte   (sa_byte),
    .in_mark   (ps_vid_mark),
    .in_valid  (ps_vid_valid),
    .in_ready  (ps_vid_ready),
    .out_byte  (tf_byte),
    .out_mark  (tf_mark),
    .out_valid (tf_valid),
    .out_ready (tf_ready),
    .skip_n    (tf_skip_n),
    .pair_n    (tf_pair_n)
);

es_stuff #(.N(128)) es_stuff_inst (
    .clk        (clk_sys),
    .rst_n      (reset_n),            // NOT pipe_rst_n: it must survive the reset it keys on
    .arm        (es_stuff_arm),       // every jump/seek ack (13r: flushes too)
    .pipe_rst_n (front_rst_n),
    .in_byte    (tf_byte),            // via the trick-play ES filter (a wire outside trick play)
    .in_mark    (tf_mark),
    .in_valid   (tf_valid),
    .in_ready   (tf_ready),
    .out_data   (vidfeed_wr_data),
    .out_valid  (vidfeed_wr_valid),
    .out_ready  (vidfeed_wr_ready),
    .stuffing   (es_stuffing)
);

vidfeed_cdc vidfeed_cdc_inst (
    .rst_n    (reset_n),
    .wr_clk   (clk_sys),
    .wr_data  (vidfeed_wr_data),      // DVD-FORK (PTS association): 9 bits, the mark rides with its byte -- via es_stuff
    .wr_valid (vidfeed_wr_valid),
    .wr_ready (vidfeed_wr_ready),
    .rd_clk   (clk_dec),
    .rd_data  ({dec_stream_mark, dec_stream_data}),
    .rd_valid (dec_stream_valid),
    .rd_ready (~core_busy)
);

// =========================================================================
// MPEG2 Video Decoder Core
// =========================================================================
wire [1:0]  core_mem_cmd;
wire [21:0] core_mem_addr;
wire [63:0] core_mem_dta_out;
wire        core_mem_en;
wire        core_mem_valid;
wire [63:0] shim_mem_dta;
wire        shim_mem_en;
wire        shim_mem_almost_full;

wire [7:0] core_r, core_g, core_b;
wire       core_h_sync, core_v_sync;
wire [11:0] core_h_pos, core_v_pos;
// Analog H Offset (2026-12-22, docs/overscan.md §16; OSD O[83:80]): dvd/hoff_ctl.sv owns
// the decode (signed hsync shift in source dots for syncgen_intf), the line-21 caption's
// h_pos compensation and the sync/DE overlap blank. Zero unless analog_want, so an
// HDMI-only rig is bit-identical. Instanced here because mpeg2video below needs hs_adj;
// core_h_sync is a forward reference to the decoder's output (declared above).
wire [11:0] hs_adj_q, cc_hpos;
wire        hoff_nz, hs_blank;
hoff_ctl hoff_ctl_inst (
    .clk         (clk_sys),
    .analog_want (analog_want),
    .code        (status[83:80]),
    .h_pos       (core_h_pos),
    .h_sync      (core_h_sync),
    .hs_adj      (hs_adj_q),
    .nz          (hoff_nz),
    .cc_hpos     (cc_hpos),
    .blank       (hs_blank)
);
wire [8:0]  core_init_cnt;
wire        core_sync_rst;
wire       core_pixel_en;

// =========================================================================
// DVD-FORK FIX (interlaced cadence): the native 480i/576i fields modeline
// (built as O9 "Interlaced Out", now driven by Video Output = Interlaced via il_eff)
// =========================================================================
// Interlaced DVD content (480i60) played JUDDERY at ~half temporal rate because
// the decoder defaults (reg_wr_en=0 => deinterlace=1, interlaced=0) WEAVE both
// fields into one progressive frame and show only 30 distinct frames/s — the
// 60-field motion is thrown away. Fix: when il_eff is on, switch the modeline to
// native 480i and force deinterlace OFF, so the resample emits TWO fields per
// decoded frame (TOP then BOTTOM), filling the 60 Hz output with 60 distinct
// motion phases. VGA_F1 tags the field; MiSTer's ascal scaler deinterlaces it
// for HDMI. Progressive 480p (O9=off) is the unchanged default/fallback.
//
// Mechanics on the 27 MHz dot clock: the decoder's pixel_repetition VID_MODE bit
// makes syncgen_intf.v (rtl/mpeg2/syncgen_intf.v:229-259) AUTO-DOUBLE every
// horizontal timing value. So we write the PROGRESSIVE NTSC horizontal values
// (matching rtl/mpeg2/modeline.v MODELINE_NTSC) and let pixel_repetition double
// them: line = (857+1)*2 = 1716 dots @27 MHz = 15.7 kHz (480i line rate).
// Vertical: with interlaced=1 syncgen halves only the *display* size
// (syncgen.v:137) to 240 visible lines/field; vertical_length and the vsync
// window are used raw, so we write per-FIELD values (262 lines/field => ~60
// fields/s). The progressive-mode writes reproduce MODELINE_NTSC EXACTLY
// (incl. VERT_RES=480, the strobe-fix value) so O9=off is identical to baseline.
//
// The decoder reg interface is in clk_dec; regfile.clk_en is tied 1, so we hold
// reg_wr_en across consecutive cycles with a changing reg_addr and each cycle
// latches a distinct register. A 6-step walk re-writes the whole modeline on any
// O9 change (and once after reset).
localparam [3:0] REG_WR_HOR      = 4'h1;
localparam [3:0] REG_WR_HOR_SYNC = 4'h2;
localparam [3:0] REG_WR_VER      = 4'h3;
localparam [3:0] REG_WR_VER_SYNC = 4'h4;
localparam [3:0] REG_WR_VID_MODE = 4'h5;
localparam [3:0] REG_WR_TRICK    = 4'hb;

wire il_out  = il_eff;       // native 480i (NTSC) / 576i (PAL) HDMI fields raster (see il_eff)
// The RASTER's standard. pal_eff is the source's, and converting means they differ.
wire pal_out = pal_eff ^ std_conv_active;      // resolved PAL flag: 720x576p @ 50 Hz (else NTSC 720x480p @ 59.94)
// DVD-FORK (single-raster analog, 2026-09-03): there is no separate CRT branch — the
// il_prev branch below IS the 15 kHz raster (pixrep + half-line), for HDMI and the
// analog pins alike (docs/single_raster_analog.md).
wire filmp_out = filmp_eff;  // Film 24p/25p: progressive-film raster (NTSC 875x1287 @ 23.976024, PAL 864x1250 @ 25.000; pal_prev picks the rate)
// DVD-FORK (native 240p): the 262/312-line PROGRESSIVE 15 kHz raster for SIF content.
// It is the il_prev branch with interlaced=0 -- same 858/864-dot line, same hsync, same
// 244..247 / 292..295 vsync window, same per-field vertical_length -- so the only values
// that differ are VERT_RES (syncgen no longer halves it for us), the half-line, the
// interlaced bit and deinterlace. p240_prev is checked BEFORE il_prev at every step.
wire p240_out = p240_eff;

// CDC: 2-FF sync the (slow, static) toggles from clk_sys into clk_dec. The walk is
// re-kicked whenever ANY of the interlace / PAL / film modes change (or once at boot).
reg        il_s1, il_s2, il_prev, il_init;
reg        pal_s1, pal_s2, pal_prev;
reg        filmp_s1, filmp_s2, filmp_prev;
reg        p240_s1, p240_s2, p240_prev;
reg        conv_s1, conv_s2, conv_prev;
reg  [2:0] seq_step;       // 0..5 register-write walk
reg        seq_run;        // sequencer active (reg_wr_en held high while running)

// REG_WR_TRICK payload: [10]deinterlace [9:5]repeat_frame [4]persistence
//                       [3:1]source_select(0) [0]flush_vbuf(0).
// Interlaced mode forces deinterlace=0 (resample must emit raw fields); both
// modes keep persistence=1, repeat=0 — the regfile defaults.
// ⚠ 240p wants deinterlace=1 (the decoder emits FRAMES, like every other progressive
// branch) even though il_prev is set -- p240 is a sub-mode of the 15 kHz raster, so
// il_prev alone no longer answers "are we emitting fields". fields_prev does.
wire        fields_prev = il_prev & ~p240_prev;
wire [10:0] trick_w = { fields_prev ? 1'b0 : 1'b1, // [10] deinterlace
                        5'b00000,             // [9:5] repeat_frame = 0
                        1'b1,                 // [4]  persistence = on
                        3'b000,               // [3:1] source_select
                        1'b0 };               // [0]  flush_vbuf

// Per-step register address + 32-bit payload. Uses il_prev (latched at walk
// start) not il_s2, so all 6 steps of a walk apply ONE consistent mode.
//   REG_WR_HOR     : [27:16]=horizontal_resolution [11:0]=horizontal_length
//   REG_WR_HOR_SYNC: [27:16]=horizontal_sync_start [11:0]=horizontal_sync_end
//   REG_WR_VER     : [27:16]=vertical_resolution   [11:0]=vertical_length
//   REG_WR_VER_SYNC: [27:16]=vertical_sync_start   [11:0]=vertical_sync_end
//   REG_WR_VID_MODE: [27:16]=horizontal_halfline   [2:0]={clip,pixrep,interlaced}
//   REG_WR_TRICK   : [10:0] trick_w
// The walk has these states (il = the 480i/576i half-line raster for HDMI AND analog):
//   pal_prev & filmp_prev   -> PAL  720x576p @ 25.000 (576 active, vtotal 1250 = 27 MHz
//                              / (864 x 1250) = 25.000 Hz exactly; ONLY VER differs from
//                              PAL 50p — hsync/VER_SYNC/VID_MODE reuse the PAL progressive
//                              values. Extra ~625 lines = back porch. ascal frame-doubles
//                              1:2 to 50 Hz HDMI.)
//   pal_prev=1              -> PAL  720x576p @ 50 Hz  (864x625 total @ 27 MHz = 50.0 Hz)
//   pal=0, il_prev=1        -> NTSC 720x480i @ 59.94  (HDMI: per-field, pixel_repetition
//                              doubled, halfline 0 so the receiver locks)
//   pal=0, il_prev=0        -> NTSC 720x480p @ 59.94  (the strobe-fix baseline)
//   filmp_prev=1 (NTSC)     -> NTSC 720x480p @ 23.976024 EXACT (480 active, htotal 875,
//                              vtotal 1287 = 27 MHz / (875 x 1287) = 24000/1001 Hz).
//                              VER_SYNC/VID_MODE reuse the progressive 480p values;
//                              extra ~762 lines + 17 dots/line = blanking.
//     ** DVD-FORK FIX (2026-08-02, A/V drift in 24p) — WHY 875 AND NOT 858: **
//     ⚠⚠ AMENDED 2026-09-07: THE SENTENCE BELOW WAS TRUE PRE-#63 AND IS NOT NOW.
//     It described an architecture in which the STC advanced one TICKS_PER_REFRESH per
//     displayed image — i.e. the clock was DERIVED FROM THE RASTER, so a raster that was
//     not the content rate walked the audio. dvd/disp_sched.sv replaced that with a
//     free-running 90 kHz clock off the same crystal as the 48 kHz NCO: the two cannot
//     drift from each other, and the raster now supplies pickup OPPORTUNITIES rather than
//     the clock. A raster off by 0.19 % therefore costs an occasional HELD FRAME, not a
//     drift. The 875-dot film line is still the right choice (an exact raster is free and
//     costs nothing), but "the raster MUST equal the content rate" is no longer a
//     constraint on new modes — which is what unblocks native 240p, see docs/mpeg1.md
//     §B.3a. ⚠ That reading is from disp_sched's design note, not a traced audio path.
//     The audio NCO is a fixed 48 kHz off the same crystal (nco_trim is RETIRED —
//     see docs/av_sync.md), so the ONLY thing holding A/V together over a long title
//     is that the core raster period equals the true content rate. Every other mode
//     hits its rate exactly (480p 858x525 = 59.94006, PAL 864x625 = 50.000, PAL 25p
//     864x1250 = 25.000). NTSC film needs 27e6 x 1001/24000 = 1,126,125 dots/frame,
//     and 1,126,125 / 858 = 1312.5 — a HALF-LINE, not representable in a progressive
//     modeline. The original v1 rounded to vtotal 1313 (858 x 1313 = 1,126,554), i.e.
//     23.96689 Hz: video ran 0.0381% SLOW, so audio walked ahead ~1.37 s per hour
//     (linear, reset by any seek/chapter re-anchor — the reported symptom; interlaced
//     / analog were clean because they use the exact 59.94 raster).
//     1,126,125 = 3^2 x 5^3 x 7 x 11 x 13 is ODD, so htotal must be odd too — 858 can
//     never work. 875 x 1287 is the factorization closest to the standard 858-dot line
//     that lands EXACTLY on 24000/1001; hsync (735..797) still sits inside the line, so
//     only the back porch changes. Proven by bench/dvd/crt_syncgen_tb.sv PHASE 4.
// Steps 0-3 are IDENTICAL for 480i and 480p (720/857 horizontal — pixrep doubles it
// for HDMI-480i — and the same per-field vertical 479/261 + vsync 244/247); only
// step 4 (VID_MODE) and the trick write differ. NTSC film overrides step 0 as well.
// HORZ_RES/VERT_RES are written as the ACTIVE COUNT (720/480/576), matching the
// off-by-one fix in modeline.v (syncgen blanks at `cntr >= resolution`).
reg  [3:0]  wr_addr;
reg  [31:0] wr_data;
always @(*) begin
    case (seq_step)
        3'd0: begin wr_addr = REG_WR_HOR;
                    // DVD-FORK FIX (Film 24p exact rate): NTSC film uses 875 dots/line,
                    // NOT the 858 of every other NTSC mode — see the REG_WR_VER comment
                    // below for why (858 cannot produce an exact 24000/1001 frame period
                    // at 27 MHz; 875 x 1287 can). Active scan (720) and hsync (735..797)
                    // are unchanged — only the back porch grows 60 -> 77 dots.
                    wr_data = pal_prev              ? {4'b0, 12'd720, 4'b0, 12'd863}   // 864 dots/line total
                            : (filmp_prev & ~pal_prev) ? {4'b0, 12'd720, 4'b0, 12'd874}   // NTSC 24p: 875 dots/line total
                                                    : {4'b0, 12'd720, 4'b0, 12'd857}; end // 858 dots/line total
        3'd1: begin wr_addr = REG_WR_HOR_SYNC;
                    wr_data = pal_prev ? {4'b0, 12'd732, 4'b0, 12'd795}   // PAL hsync 732..795
                                       : {4'b0, 12'd735, 4'b0, 12'd797}; end // NTSC hsync 735..797
        3'd2: begin wr_addr = REG_WR_VER;
                    // PAL 576i (pal & il): per-FIELD values, mirroring NTSC 480i one row
                    // down. vertical_resolution 576 -> syncgen halves to 288 active
                    // lines/field (NTSC 480 -> 240). DVD-FORK FIX (single-raster analog,
                    // 2026-09-03): these were 575/479 (-> 287/239 per field = 574/478
                    // lines), the same active-region off-by-one the progressive walk
                    // fixed on 2026-06-24. A decoded stream masked it (the syncgen clamps
                    // the window to the sequence-header size), so it only showed with no
                    // header - the idle logo, or right after a decoder reset - as the
                    // "1441x478i" MiSTer report (1441 = the pixrep 2x+1 doubling, fixed in
                    // syncgen_intf). Per-field total 312 (vertical_length 311): 27 MHz /
                    // (1728 pixrep-dots x 312) = 50.06 fields/s (312.5 would be exact —
                    // 312 is the closer int; PAL analog is still unverified on HW).
                    // ⚠⚠ DVD-FORK (native 240p): the p240 arms MUST be tested BEFORE the
                    // il arms. p240_eff = interlaced_eff & sif, so p240_prev IMPLIES
                    // il_prev -- put them after and the 576i/480i arm swallows them and
                    // the raster silently stays line-doubled. VERT_RES is the ACTIVE
                    // COUNT and syncgen only halves it when `interlaced`, so a
                    // progressive raster must be told 240/288 directly; vertical_length
                    // is UNCHANGED from the interlaced branch (261/311 = 262/312 lines),
                    // which is exactly what makes this 60.055 / 50.06 Hz.
                    // Standard Convert: the NTSC film raster's TOTALS with the PAL source's 576
                    // active lines. The rate stays exact (1287 x 875 = 24000/1001 Hz) and ascal
                    // scales the active window. (To PAL's 480-on-1250 arm was removed 2026-11-10.)
                    wr_data = conv_prev ? {4'b0, 12'd576, 4'b0, 12'd1286}
                            : (pal_prev && filmp_prev) ? {4'b0, 12'd576, 4'b0, 12'd1249}  // PAL 25p: vtotal 1250 => 25.000 Hz
                            : (pal_prev && p240_prev)   ? {4'b0, 12'd288, 4'b0, 12'd311}   // PAL 288p: 312 lines => ~50.06 Hz
                            : (pal_prev && il_prev)     ? {4'b0, 12'd576, 4'b0, 12'd311}   // PAL 576i: 312 lines/field => ~50.06 Hz
                            : pal_prev    ? {4'b0, 12'd576, 4'b0, 12'd624}   // 625 lines/frame (576p @ 50 Hz)
                            : p240_prev   ? {4'b0, 12'd240, 4'b0, 12'd261}   // NTSC 240p: 262 lines => 60.055 Hz
                            : il_prev     ? {4'b0, 12'd480, 4'b0, 12'd261}   // 262 lines/field
                            : filmp_prev  ? {4'b0, 12'd480, 4'b0, 12'd1286}  // NTSC 24p: 1287 lines/frame @ 875 dots => 23.976024 Hz EXACT
                                          : {4'b0, 12'd480, 4'b0, 12'd524}; end // 525 lines/frame (480p, strobe-fix VERT_RES=480)
        3'd3: begin wr_addr = REG_WR_VER_SYNC;
                    // Per-FIELD vsync for the interlaced rasters. These are the values the
                    // retired re_interlace raster used and the composite CRT has always been
                    // happy with; line 21 (closed captions, v_cntr == vertical_length) is
                    // their 15th line after vsync end, which is where a TV's caption decoder
                    // looks (docs/closed_captions.md). ⚠ HW round 2 reverted a one-line-earlier
                    // variant (243..246 / 291..294) that came with the hsync-anchored vsync
                    // reference — see rtl/mpeg2/syncgen.v vs_ref_dot.
                    // DVD-FORK (native 240p): reuses the interlaced per-field window
                    // unchanged (244..247 / 292..295). csync_smpte's VSS_N/VSS_P are
                    // written against exactly these lines, so the nine-line block lands
                    // in blanking on the 262/312-line raster with no new constants.
                    // Standard Convert: below 576 active lines on both rasters. NTSC's 488..494
                    // would land INSIDE the picture on the 576-line cross mode.
                    wr_data = conv_prev ? {4'b0, 12'd581, 4'b0, 12'd586}
                            : (pal_prev && (il_prev || p240_prev)) ? {4'b0, 12'd292, 4'b0, 12'd295}   // PAL per-field vsync
                            : pal_prev ? {4'b0, 12'd581, 4'b0, 12'd586}   // PAL per-frame vsync 581..586
                            : (il_prev || p240_prev) ? {4'b0, 12'd244, 4'b0, 12'd247}   // NTSC per-field vsync
                                       : {4'b0, 12'd488, 4'b0, 12'd494}; end // per-frame vsync
        3'd4: begin wr_addr = REG_WR_VID_MODE;
                    // The N64 half-line on the MAIN raster: 429 NTSC / 432 PAL, doubled
                    // by syncgen_intf under pixrep to 858 / 864 = exactly half the line.
                    // With the alternating 262/263 field totals this puts vsync edges
                    // exactly 262.5 lines apart every field, which is what makes the two
                    // fields interleave on a CRT — and it is what the N64 and PSX cores
                    // put on their single raster, feeding ascal and the analog pins from
                    // it. Main then reports a steady 59.94 Hz instead of alternating
                    // 59.83/60.05, and a vsync_adjust PLL lands on the true rate.
                    // ⚠ HW rounds 3-5 briefly wrote 0 here on the theory that a half-line
                    // combs ascal's weave (the ff01ac8 note). That was a MISREADING: the
                    // round-4 build had halfline 0 and still combed, and the comb only
                    // cleared when the field-parity corrector was disabled
                    // (dvd/resample_addrgen.v par_ins). Every combed capture had the
                    // corrector on; every clean one had it off, halfline 0 or 429.
                    // docs/single_raster_analog.md §3.9.
                    // ⚠⚠ DVD-FORK (native 240p): PIXEL REPETITION STAYS ON (VID_MODE
                    // 3'b010 = {clip 0, pixrep 1, interlaced 0}). That is what holds the
                    // line at 1716 dots = 15.734 kHz, the SAME line rate a CRT is already
                    // locked to. Dropping pixrep here would give 858 dots = 31.5 kHz,
                    // which is not 240p at all and no 15 kHz display will take it -- the
                    // single most tempting wrong "simplification" in this branch.
                    // halfline 0: console 240p is the 480i raster WITHOUT the half-line,
                    // so both frames are line-aligned and syncgen's 262/263 alternation
                    // (armed on `interlaced`) stops, giving a constant 262 = 60.055 Hz.
                    // p240 is checked first for the same reason as step 2: it implies il.
                    wr_data = p240_prev ? {4'b0, 12'd0,   13'b0, 3'b010}   // 240p/288p: pixrep, progressive, no half-line
                            : il_prev   ? {4'b0, (pal_prev ? 12'd432 : 12'd429), 13'b0, 3'b011}
                                        : {4'b0, 12'd0,   13'b0, 3'b000}; end // progressive
        default: begin wr_addr = REG_WR_TRICK;                          // 3'd5
                    wr_data = {21'b0, trick_w}; end
    endcase
end

// DVD-FORK FIX (boot-time walk reset race, 2026-09-02 — HW round 1 of the Video
// Output consolidation): this block keys on RAW reset_n, but the decoder
// synchronizes its resets INTERNALLY (rtl/mpeg2/reset.v: cascaded 5-FF
// sync_reset stages), so hard_rst — which gates every modeline register in
// regfile.v — deasserts ~5-10 clk_dec cycles AFTER reset_n rises. A walk kicked
// in that window has its writes silently discarded while the registers
// re-default to the PROGRESSIVE modeline, and il_prev latches anyway, so
// nothing retries: the core then runs a progressive raster (31.47 kHz) with
// VGA_F1 toggling — the HW report's "719x...i @ 31.48kHz", dead CRT. The race
// was here since the walk was built but INVISIBLE: il_eff was always 0 at boot
// (a swallowed init walk wrote the reset defaults anyway) and every change came
// later via OSD with the decoder long alive. `Video Output = Auto` driving
// il_eff from the MiSTer.ini bits is the first boot-time walk that matters.
// FIX: gate every kick on the decoder's own synchronized reset (core_sync_rst =
// mpeg2video.sync_rst_out, clk_dec domain, the LAST reset to deassert) having
// been observed high for 8 consecutive cycles. Pending changes are simply
// applied by the first post-ready walk — il_s2/pal_s2/filmp_s2 keep tracking.
// Proven RED (swallowed walk, both partial and total) / GREEN by
// bench/dvd/modeline_boot_tb.sv over the REAL reset.v + regfile.v.
reg [2:0] dec_rdy_cnt = 3'd0;
always @(posedge clk_dec)
    if (!reset_n || !core_sync_rst) dec_rdy_cnt <= 3'd0;
    else if (dec_rdy_cnt != 3'd7)   dec_rdy_cnt <= dec_rdy_cnt + 3'd1;
wire dec_ready = (dec_rdy_cnt == 3'd7);   // decoder regfile writable (with margin)

always @(posedge clk_dec) begin
    if (!reset_n) begin
        il_s1 <= 1'b0; il_s2 <= 1'b0; il_prev <= 1'b0;
        pal_s1 <= 1'b0; pal_s2 <= 1'b0; pal_prev <= 1'b0;
        filmp_s1 <= 1'b0; filmp_s2 <= 1'b0; filmp_prev <= 1'b0;
        p240_s1 <= 1'b0; p240_s2 <= 1'b0; p240_prev <= 1'b0;
        conv_s1 <= 1'b0; conv_s2 <= 1'b0; conv_prev <= 1'b0;
        il_init <= 1'b0; seq_run <= 1'b0; seq_step <= 3'd0;
    end else begin
        il_s1  <= il_out;
        il_s2  <= il_s1;                         // 2-FF sync
        pal_s1 <= pal_out;
        pal_s2 <= pal_s1;                        // 2-FF sync
        filmp_s1 <= filmp_out;
        filmp_s2 <= filmp_s1;                    // 2-FF sync
        p240_s1 <= p240_out;
        p240_s2 <= p240_s1;                      // 2-FF sync
        conv_s1 <= std_conv_film;                // cross modes: the scaler path only
        conv_s2 <= conv_s1;                      // 2-FF sync
        if (seq_run) begin
            if (seq_step == 3'd5) seq_run <= 1'b0;
            seq_step <= seq_step + 3'd1;
        end else if (dec_ready &&
                     (!il_init || (il_s2 != il_prev) || (pal_s2 != pal_prev) || (filmp_s2 != filmp_prev)
                                || (p240_s2 != p240_prev) || (conv_s2 != conv_prev))) begin
            il_prev  <= il_s2;                   // latch the values being applied
            pal_prev <= pal_s2;
            filmp_prev <= filmp_s2;
            p240_prev <= p240_s2;
            conv_prev <= conv_s2;
            il_init  <= 1'b1;
            seq_run  <= 1'b1;                    // kick a 6-register write walk
            seq_step <= 3'd0;
        end
    end
end

// DVD-FORK (line-21 CC): caption byte pairs out of the VLD's user_data snoop.
// clk_dec domain — do NOT sample these in clk_sys directly.
wire        core_cc_valid;
wire [15:0] core_cc_pair;
wire        core_cc_field;

mpeg2video mpeg2video_inst (
    .clk        (clk_dec),   // 81 MHz — decoder COMPUTE clock (3×27). Was 27 (compute-
                             // bound on D1: bridge idle ~100%, core_busy high). The
                             // core supports clk≠dot_clk≠mem_clk via internal CDC; clk
                             // "should be a multiple of 27 MHz" (rtl/mpeg2/mpeg2video.v).
    .mem_clk    (clk_mem),   // 90 MHz — req FIFO wr=54MHz rd=90MHz, still read-faster CDC
    .dot_clk    (clk_sys),   // 27MHz native dot clock (cleanly drives MiSTer HDMI PHY)
    .dot_ce     (1'b1),      // always full 27 MHz; the framework-facing pixel enable
                             // (CE_PIXEL) is derived at the output stage instead — see
                             // ce_pix_q (single-raster analog, 2026-09-03)
    .rst        (reset_n),

    .stream_data  (dec_stream_data),   // <- vidfeed_dc CDC (clk_sys -> clk_dec)
    .stream_valid (dec_stream_valid),  // byte actually consumed this cycle (1:1)
    .stream_mark  (dec_stream_mark),   // DVD-FORK (PTS association): first payload byte of a PTS-bearing PES
    .pts_in       (dec_pts_in),        // DVD-FORK (PTS association): that PES's PTS, crossed into clk_dec
    .pts_in_valid (dec_pts_in_valid),
    .stc_tick     (stc_tick_dec),      // DVD-FORK (PTS scheduling): the 90 kHz tick, clk_sys/300 crossed into clk_dec
    .sched_en     (sched_en_dec),      // DVD-FORK (PTS scheduling): 0 = free-run (O[13] A/V Sync Off diagnostic)
    .trick_cad    (trick_cad_dec),     // trick play: one picture per 250 ms, PTS ignored
    .half_scan    (half_scan_dec),     // DVD-FORK (PTS scheduling): half the raster's image-scan period, ticks
    .stc          (core_stc),          // DVD-FORK (PTS scheduling): the clock (clk_dec)
    .stc_anchored (core_stc_anchored),
    .disp_anchored (core_disp_anchored),
    .anchor_req   (core_anchor_req),
    .anchor_disc  (core_anchor_disc),
    .cc_credit_valid (core_cc_credit_valid),
    .cc_credit       (core_cc_credit),
    .anchor_delta (core_anchor_delta),
    .disp_lag     (core_disp_lag),     // DVD-FORK (PTS scheduling): displayed PTS - STC at each pickup
    .disp_lag_valid (core_disp_lag_valid),
    .sched_dbg_flags (core_sched_flags),
    .sched_dbg_dur   (core_sched_dur),

    .reg_addr   (seq_run ? wr_addr : 4'b0),    // DVD-FORK FIX (interlaced cadence): modeline writes
    .reg_wr_en  (seq_run),
    .reg_dta_in (wr_data),
    .reg_rd_en  (1'b0),

    .busy       (core_busy),
    .error      (),
    .interrupt  (),
    .watchdog_rst (watchdog_rst),

    .r          (core_r),
    .g          (core_g),
    .b          (core_b),
    .y          (),
    .u          (),
    .v          (),
    .pixel_en   (core_pixel_en),
    .h_sync     (core_h_sync),
    .v_sync     (core_v_sync),
    .c_sync     (),
    .h_pos      (core_h_pos),
    .v_pos      (core_v_pos),

    .mem_req_rd_cmd   (core_mem_cmd),
    .mem_req_rd_addr  (core_mem_addr),
    .mem_req_rd_dta   (core_mem_dta_out),
    .mem_req_rd_en    (core_mem_en),
    .mem_req_rd_valid (core_mem_valid),

    .mem_res_wr_dta          (shim_mem_dta),
    .mem_res_wr_en           (shim_mem_en),
    .mem_res_wr_almost_full  (shim_mem_almost_full),

    .testpoint_dip    (4'b0),
    .testpoint_dip_en (1'b0),
    .init_cnt_out     (core_init_cnt),
    .sync_rst_out     (core_sync_rst),
    .vbw_almost_full_out (),
    .dbg_lines_displayed (core_dbg_lines_displayed),   // DVD-FORK DEBUG (256-line strobe)
    .dbg_first_vpos  (core_dbg_first_vpos),
    .dbg_last_vpos  (core_dbg_last_vpos),
    // dec_duty (docs/decode_pacing.md): free-running clk_dec cycle counts /4096 of where
    // the decoder's time goes -> telemetry words 16..19. (These ports carried the
    // retired stage profiler, which the overlay read.)
    .dbg_prof0       (core_duty_disp),   // VLD parked on the display
    .dbg_prof1       (core_duty_starve), // no bitstream
    .dbg_prof2       (core_duty_back),   // parse stalled by the decode pipeline
    .dbg_prof3       (core_duty_ref),    // recon waiting on reference pixels
    .dbg_pic_max     (core_pic_max),     // longest picture decode, last window (telemetry word 22)
    .dbg_pic_n       (core_pic_n),       // pictures decoded (word 23)
    .dbg_pic_over    (core_pic_over),    // ... over one frame period (word 24)
    .dbg_fb_heals    (core_fb_heals),    // field-parity feedback heals (word 31)
    .dbg_strict_waits(core_strict_waits),// strict first-field waits (word 31)
    // DVD-FORK (line-21 CC): EIA-608 pairs sniffed from user_data, in clk_dec.
    // They cross to clk_sys inside dvd/cc_line21.sv's own fifo_dc.
    .cc_pair_valid     (core_cc_valid),
    .cc_pair           (core_cc_pair),
    .cc_pair_field     (core_cc_field),
    .vertical_size_out (core_vertical_size),           // DVD-FORK FIX (PAL auto-detect): seq-header frame height (clk_dec)
    .horizontal_size_out (core_horizontal_size),       // DVD-FORK (CRT anamorphic overlay align): seq-header frame width (clk_dec)
    .aspect_ratio_out  (core_aspect_ratio),            // DVD-FORK FIX (aspect ratio): seq-header display-AR code (clk_dec)
    // DVD-FORK: O[18] Ref Prefetch BAKED IN (1'b1) to its HW-confirmed winner (deep
    // reference run-ahead, depth 512). Tying the constant lets Quartus prune the baseline
    // fill path in ref_dta_gate, freeing routing. See docs/roadmap.md cleanup section.
    .ref_prefetch_en   (1'b1),                         // O[18] baked: deep ref run-ahead always on
    .frame_drop_en     (frame_drop_s2),                // DVD-FORK (frame-drop O[12]): clk_dec-synced enable
    .dbg_frames_late   (core_frames_late),             // DVD-FORK (frame-drop O[12]): governor deadline-miss count (clk_dec)
    .dbg_pickups       (core_pickups),                 // DVD-FORK (telemetry): content frames picked up for display (clk_dec)
    .dbg_frames_dropped(core_frames_dropped),          // DVD-FORK (frame-drop O[12]): B-frames dropped count (clk_dec)
    .dbg_drop_costs    (core_drop_costs),              // DVD-FORK (round 9): drop acks split by debit {cost3, cost2}
    .dbg_vbuf_fill     (core_vbuf_fill),               // DVD-FORK DEBUG: VBUF bitstream-cushion occupancy (0xFF = full)
    .geom_stale        (core_geom_stale),              // DVD-FORK FIX (2026-12-29): the held picture's width is not the stream's (clk_dec)
    .video_live        (core_video_live),              // DVD-FORK (av_sync STC): "first frame displayed" (clk_dec; re-armed per load)
    .pickup_hold       (vid_hold_s2),                  // DVD-FORK (STD mux-lead hold): defer first display until audio caught up
    .pause             (pause_dec),                    // DVD-FORK (gamepad transport): freeze frame while paused (clk_dec-synced)
    .step_req          (step_dec),                     // DVD-FORK (frame step B18): one picture while paused
    .freeze_wd         (still_dec),                    // DVD-FORK (disc-menu still): watchdog-suppress only (clk_dec-synced)
    .vbuf_flush        (vbuf_flush_dec),               // DVD-FORK (gamepad transport): discard VBUF on a seek (clk_dec-synced)
    .soft_flush        (soft_flush),                   // DVD-FORK: watchdog-equivalent decode reset on a file mount AND on a ~keep_vbuf VM jump (menu entry/exit) -- docs/quant_matrix.md §11 (async, synchronizers inside)
    .disp_vscale_mode  (disp_vscale_mode),             // DVD-FORK (CRT anamorphic vscale): 0 Fit / 2 SIF 2x line repeat
    .disp_vscale_en    (disp_vscale_en),               // DVD-FORK (CRT anamorphic letterbox AA): downstream 2-tap blend enable
    .disp_vscale_ratio (disp_vscale_ratio),            // DVD-FORK (Standard Convert): 0 3/4, 1 5/6, 2 5/8
    .disp_hcrop_en     (disp_hcrop_en),                // DVD-FORK (CRT anamorphic horizontal crop / pan-scan)
    .disp_hfill_en     (disp_hfill_en),                // DVD-FORK FIX (SIF analog fill): 352->720 stretch + 720 DE window
    // Overscan (docs/overscan.md): ovs_geom's bus, captured in clk_dec on ovs_gen's edge
    .disp_ovs_gen      (ovs_gen),
    .disp_ovs_okh      (ovs_ok_h),
    .disp_ovs_okv      (ovs_ok_v),
    .disp_ovs_num      (ovs_nlines[10:0]),
    .disp_ovs_den      (ovs_dlines[10:0]),
    .disp_ovs_voff     (ovs_voff),
    .disp_ovs_hcon     (ovs_hcon),
    .disp_ovs_padl     (ovs_padl),
    .hs_adj            (hs_adj_q),                     // Analog H Offset: signed hsync shift, source dots (clk_sys = dot_clk)
    .disp_vs_flags     (vs_flags_dec),
    .film24            (filmp_dec),                    // DVD-FORK (Film 24p/25p Out): 1 frame/refresh in the governor; ascal does the pulldown
    .film_det_ntsc     (core_film_det_ntsc),           // DVD-FORK (Film 24p auto-detect): 3:2 telecine verdict (clk_dec)
    .film_det_pal      (core_film_det_pal),            // DVD-FORK (Film 24p auto-detect): sustained-progressive verdict (clk_dec)
    .blend_en          (blend_en_dec),                 // DVD-FORK (field blend): Deinterlace = Blend (progressive)
    .blend_act         (core_blend_act),               // DVD-FORK (field blend): instrument -> telemetry word 7 flags[5]
    .bob_en            (bob_en_dec),
    .std_cad           (conv_an_dec),                  // DVD-FORK (Standard Convert): synthetic 3:2 on the analog path                   // DVD-FORK (progressive bob): Deinterlace = Bob (progressive)
    .bob_act           (core_bob_act)                  // DVD-FORK (progressive bob): instrument -> telemetry word 14 [8]
);
// DVD-FORK (Film 24p auto-detect): 2-FF sync the governor's clk_dec cadence verdicts
// into clk_sys, where film_want / filmp_eff resolve the Off/On/Auto mode (the reverse
// of the film24_eff -> filmp_dec feed above). The verdicts are hysteretic (change at
// most ~1/s), so a plain 2-FF sync is sufficient. See docs/film_24p_plan.md §9a.
wire core_film_det_ntsc, core_film_det_pal;
reg  film_det_ntsc_s1, film_det_ntsc_s2, film_det_pal_s1, film_det_pal_s2;
always @(posedge clk_sys) begin
    film_det_ntsc_s1 <= core_film_det_ntsc; film_det_ntsc_s2 <= film_det_ntsc_s1;
    film_det_pal_s1  <= core_film_det_pal;  film_det_pal_s2  <= film_det_pal_s1;
end
assign film_det_ntsc_sync = film_det_ntsc_s2;
assign film_det_pal_sync  = film_det_pal_s2;
// DVD-FORK (frame-drop governor O[12]): 2-FF sync the static toggle into clk_dec.
// "On,Off" (default ON, 2026-07-02): with the cadence-correct governor both NTSC
// film and PAL stutter withOUT frame drop (real lates hold the display), and the
// starvation guard makes dropping safe (never fires while bitstream-starved).
// index 0 (On, default) => status[12]=0 => drop enabled; status[12]=1 => Off.
// core_frames_late/dropped are running counters from frame_drop_ctl, read out by
// dvd_telem (tools/mister.py telem). See docs/motcomp_throughput.md.
wire [15:0] core_frames_late, core_frames_dropped;
wire [15:0] core_pickups;   // DVD-FORK (telemetry): content frames picked up for display (clk_dec, free-running)
wire [15:0] core_pic_max, core_pic_n, core_pic_over;   // DVD-FORK DEBUG (dec_duty per picture): telemetry words 22..24
wire [15:0] core_duty_disp, core_duty_starve, core_duty_back, core_duty_ref;   // DVD-FORK DEBUG (dec_duty): clk_dec cycles/4096, telemetry words 16..19
wire [15:0] aud_play_cnt;   // DVD-FORK (telemetry): audio play ticks/16 (clk_sys, free-running)
wire [15:0] aud_gate_cnt;   // DVD-FORK (telemetry): audio drain-gate closures (clk_sys)
wire [15:0] core_drop_costs; // round-9 debit discriminator: {acks debited 3 [15:8], debited 2 [7:0]}, saturating
wire  [7:0] core_vbuf_fill;   // VBUF occupancy tap (framestore_request), eyeball-grade CDC
// =========================================================================
// MENU VBUF occupancy taps (docs/dvd_menu_refinements.md §5). core_vbuf_fill:
// 1 unit = 8 KB, 0xFF = full ~2 MB. Registered off the eyeball-grade CDC tap.
//   vbuf_deep  : >= 0x40 with hysteresis - now shown on the O[2] diagnostic (blk5) only
//                (the §5c deep-menu-flush that gated on it was removed with the toggle).
//   vbuf_empty : the decoder has drained its compressed buffer to its LOW-WATER MARK
//                (fill <= 1 unit, NOT zero - see the assignment below). One of the terms in
//                the reader's NATURAL-TRANSITION DRAIN gate (docs/dvd_nav.md "Phase B",
//                docs/dvd_menu_refinements.md §9): a cell-command / POST verdict that jumps
//                or seeks waits until the stream it is cutting has actually been delivered.
//                ⚠ It is only one term. A decoder that is merely STARVING reads "drained"
//                while the reader's own 16 KB cache is still full - exactly a throttled menu
//                transition - so the reader's nat_drained also requires its cache empty, no
//                block in flight and its output pipeline quiet.
//                ⛔ It used to drive the MENU STILL COLD RE-DECODE (§5), which was REMOVED
//                in v0.5.0 (b900478, issue #65 - it replayed the still cell's audio).
localparam [7:0] VBUF_FF_ON  = 8'h40;
localparam [7:0] VBUF_FF_OFF = 8'h18;
// MENU CAP SHRUNK 0x30->0x18 (2026-08-05, post-field-drop): the cap depth IS the
// highlight-early gap — nav_pci arms off the PARSE front while the display trails
// it by the kept VBUF, so at 0x30 the highlight landed ~0.4-0.9 s before the
// buffered transition finished on every menu disc. Halving to ~192 KB tightens
// highlight-vs-image coherence; it is safe NOW because (1) frame+FIELD-pair drops
// keep video at realtime (a shallow buffer no longer accrues lateness), (2) the
// ring floor auto-escapes the cap on tight-mux audio menus (Thayer class), and
// (3) the global 0xE0 ceiling backstops the jam regime. Still comfortably above
// the decoder's 64 KB (0x08) bitstream-health threshold. Stall grain kept at 4
// units (~40-50 ms, rides the audio cushion).
localparam [7:0] MENU_CAP_ON  = 8'h18;   // ~192 KB: throttle the reader in menus above this
localparam [7:0] MENU_CAP_OFF = 8'h14;   // release after ~4 units (~40-50 ms stall)
reg  [7:0] vbuf_fill_s1;
reg        vbuf_empty;
reg        vbuf_deep;      // O[2] diagnostic (blk5) only now (the deep-menu-flush that used it was removed)
// menu_vbuf_over is DECLARED earlier (near the reader-busy gate that reads it); here is its
// assignment, alongside vbuf_deep/vbuf_empty, from the framestore occupancy tap.
always @(posedge clk_sys) begin
    vbuf_fill_s1 <= core_vbuf_fill;
    if      (vbuf_fill_s1 >= VBUF_FF_ON)  vbuf_deep <= 1'b1;
    else if (vbuf_fill_s1 <  VBUF_FF_OFF) vbuf_deep <= 1'b0;
    if      (vbuf_fill_s1 >= MENU_CAP_ON)  menu_vbuf_over <= 1'b1;
    else if (vbuf_fill_s1 <  MENU_CAP_OFF) menu_vbuf_over <= 1'b0;
    vbuf_empty <= (vbuf_fill_s1 <= 8'h01);   // low-water mark: a natural verdict may execute
end

// =========================================================================
// LINEAR-STREAM JUNCTION (issue #188, docs/vcd_svcd.md "CD-i Digital Video").
// A 0xB9 on a linear stream parks ps_demux; this waits for the old stream to finish
// playing (audio drained AND the VBUF empty), fires lin_junction -- aud_flush +
// seek_flush, NOT load_flush (flush_ctl row [12]), plus the STD video hold above --
// then releases the demux, so the next stream starts like a cold load. The why, the
// rig measurement and the traps are in dvd/lin_junction.sv's header.
// =========================================================================
wire [7:0] jn_timeouts;     // junctions flushed by the ~5 s watchdog, not a drain
lin_junction lin_junction_i (
    .clk         (clk_sys),
    .rst_n       (pipe_rst_n),     // a seek/load mid-wait resets the demux too
    .jn_wait     (dmx_jn_wait),
    .aud_drained (aud_drained_w),
    .vbuf_empty  (vbuf_empty),
    .junction    (lin_junction),
    .go          (dmx_jn_go),
    .timeouts    (jn_timeouts)
);
// DVD-FORK (av_sync STC reference): sticky decoder-domain "a decoded frame has been
// picked up for display" level, 2-FF synced into clk_sys. av_sync freezes the STC at
// its anchor PTS until this asserts, so the presentation clock references the SCREEN,
// not the demux parse position. Same CDC pattern as pal_det_s2.
wire core_video_live;         // clk_dec
reg  video_live_s1, video_live_s2;
always @(posedge clk_sys) begin
    if (!reset_n) begin video_live_s1 <= 1'b0; video_live_s2 <= 1'b0; end
    else          begin video_live_s1 <= core_video_live; video_live_s2 <= video_live_s1; end
end
// DVD-FORK FIX (2026-12-29): black while the picture on screen cannot be read (its width is not the
// stream's any more: a VCD/SVCD film and its menu, dvd/resample_addrgen.v geom_stale). It ends at a
// vsync, not at the pickup: the new picture is picked up while the old one's last lines still go out.
wire core_geom_stale;         // clk_dec
reg  geom_s1, geom_s2, geom_blank;
always @(posedge clk_sys) begin
    if (!reset_n) begin geom_s1 <= 1'b0; geom_s2 <= 1'b0; geom_blank <= 1'b0; end
    else begin
        geom_s1 <= core_geom_stale; geom_s2 <= geom_s1;
        if (geom_s2)                       geom_blank <= 1'b1;
        else if (av_refresh_tick)          geom_blank <= 1'b0;
    end
end
reg frame_drop_s1, frame_drop_s2;
always @(posedge clk_dec or negedge reset_n) begin
    if (!reset_n) begin frame_drop_s1 <= 1'b0; frame_drop_s2 <= 1'b0; end
    else          begin frame_drop_s1 <= ~status[12]; frame_drop_s2 <= frame_drop_s1; end
end
// DVD-FORK FIX (PAL auto-detect): decoded frame height from the sequence header
// (clk_dec domain). 480 => NTSC, 576 => PAL. We derive a 1-bit "tall" flag and 2-FF
// sync it into clk_sys, where pal_eff (below) resolves the Auto/NTSC/PAL override.
wire [13:0] core_vertical_size;
// DVD-FORK FIX (issue #42 leg 2, 2026-09-03): the verdict rule moved to
// dvd/pal_detect.sv so it is testbenchable (bench/dvd/pal_detect_tb.sv) and so the
// two guards it now carries have somewhere to be explained. It replaces:
//     wire pal_detect_raw = (vsize > 480) || (vsize == 288);
//     always @(posedge clk_dec or negedge reset_n)
//       if (!reset_n) pal_detect_dec <= 0; else if (vsize != 0) pal_detect_dec <= raw;
// The `!= 0` hold (added 2026-09-03 for the watchdog/soft-reset gap) is SUBSUMED, not
// dropped. What it did not cover: any NON-ZERO garbage height still flipped the verdict
// from a single header, and a pal_eff change RESTARTS THE RASTER WITH NO FLUSH (the
// modeline walk keys on il_eff | pal_eff | filmp_eff, but only il_eff carries the flush
// trio) and feeds back through film_det -> filmp_eff -> the walk again. That amplifier
// is how issue #42's mid-VOBU flush reached a freeze, and it is NOT PAL-only: film_det
// flips on either standard. Now a height must be plausible AND, to CHANGE an already
// established verdict, must still be in force half a second later. See the module
// header for why that is a timer and not a count of sequence headers.
// A mount is the ONE event that may legitimately change the standard, so it re-arms the
// immediate latch. mount_flush is MOUNT-ONLY by design (dvd/flush_ctl.sv) - deliberately
// not load_flush, which also fires on a mode switch, i.e. exactly when the parse is
// least trustworthy. 2-FF into clk_dec, same pattern as vbuf_flush_dec above; the
// 64-cycle clk_sys level is ~192 clk_dec cycles, far wider than the synchronizer.
reg         mnt_arm_s1, mnt_arm_dec;
always @(posedge clk_dec) begin
    mnt_arm_s1  <= mount_flush;
    mnt_arm_dec <= mnt_arm_s1;
end
reg         item_win_s1, item_win_dec;      // a level, thousands of cycles long
always @(posedge clk_dec) begin item_win_s1 <= item_win; item_win_dec <= item_win_s1; end
wire        pal_detect_dec;
// DVD-FORK (native 240p): the SIF-height verdict rides the SAME debounce, deliberately.
// ⛔ Do NOT drive the raster from the raw sif_v_dec tap below. That tap is behind only a
// `!= 0` guard, and a content-derived raster edge with no plausibility bound and no hold is
// exactly the self-feeding loop the reverted film-switch attempt died of (see the
// mode_switch comment above and docs/film_24p_plan.md §13): one garbage sequence header
// flips the raster, the flush perturbs the parse the detector feeds on, and it flips again.
// pal_detect already owns the bound, the sustained-disagreement hold and the mount re-arm.
wire        sif_detect_dec;
wire        pal_valid_dec;
pal_detect pal_detect_i (
    .clk       (clk_dec),               // the domain vertical_size is parsed in
    .rst_n     (reset_n),
    .mount_arm (mnt_arm_dec),
    .fresh     (item_win_dec),
    .vsize     (core_vertical_size),
    .pal       (pal_detect_dec),
    .sif       (sif_detect_dec),
    .valid     (pal_valid_dec)
);
reg         pal_det_s1, pal_det_s2;
reg         sif_det_s1, sif_det_s2;
reg         pal_val_s1, pal_val_s2;
always @(posedge clk_sys or negedge reset_n) begin
    if (!reset_n) begin pal_det_s1 <= 1'b0; pal_det_s2 <= 1'b0;
                        sif_det_s1 <= 1'b0; sif_det_s2 <= 1'b0;
                        pal_val_s1 <= 1'b0; pal_val_s2 <= 1'b0; end
    else          begin pal_det_s1 <= pal_detect_dec; pal_det_s2 <= pal_det_s1;
                        sif_det_s1 <= sif_detect_dec; sif_det_s2 <= sif_det_s1;
                        pal_val_s1 <= pal_valid_dec;  pal_val_s2 <= pal_val_s1; end
end
// ★ The engage condition is the debounced verdict AND the 15 kHz raster. It is deliberately
// NOT user-selectable: a CONF_STR row would re-roll the pinned fitter SEED, and there is no
// setting to make — 240-line content on a 240-line raster is 1:1, which is strictly better
// than line-doubling it. On an HDMI-only rig interlaced_eff is 0, the fill never ran, and
// ascal already receives the native 352x240 DE window, so nothing there changes either.
// ⚠ mount_arm latches the first plausible header of a file IMMEDIATELY, so for a VCD the
// verdict lands inside the mount flush window, before video_live — i.e. in practice there
// is no mid-title raster switch at all. The mode_realign path below covers the case where
// one happens anyway.
assign p240_eff = interlaced_eff & sif_det_s2;
// pal_eff: resolved PAL flag (clk_sys). O[17:16] = 0 Auto / 1 NTSC / 2 PAL.
// Auto follows the detected frame height; NTSC/PAL force the choice.
// ★ pal_eff IS THE SOURCE'S STANDARD WHILE CONVERTING, which is what every consumer but the
// modeline wants: active lines, overlay geometry, half_scan, disp_fps (so cell_secs stays in
// authored seconds) and the film verdict all follow the picture. Only pal_out inverts it.
// Standard Convert (O[53]: 0 Off, 1 To NTSC; PAL->NTSC only since 2026-11-10, when To PAL was
// removed: HDMI follows a disc's own rate, and the CRT path cost ~296 ALM) reads the detection
// directly, past the force row. It acts only when:
//   pal_val_s2       this file has a verdict: not the idle screen, not the last disc's
//   pal_det_s2       the disc is PAL (an NTSC disc is already the target)
//   ~sif_det_s2      full-height video; SIF has its own raster and stays at true speed
//   ~cdda_mode_w     CD-DA/WAV has no picture, and its audio must keep its true rate
// interlaced_eff / analog_want then pick the flavour: the film raster only where no analog
// display holds it (as Film 24p's Auto), else the analog path.
// Every input is debounced or human-speed; none depends on this, so it cannot self-feed.
wire       std_conv_on = status[53];
assign std_conv_wait = std_conv_on & ~pal_val_s2;
// Two flavours (docs/standard_convert.md): the scaler path (film raster, ascal scales) and the
// analog path (plain NTSC raster, disp_vscale 5/6 or 5/8). Both act on a PAL disc only.
wire   std_conv_req  = pal_val_s2 & pal_det_s2 & ~sif_det_s2 & ~cdda_mode_w & std_conv_on;
assign std_conv_film = std_conv_req & ~interlaced_eff & ~analog_want;
assign std_conv_an   = std_conv_req & (interlaced_eff | analog_want);
assign std_conv_active = std_conv_film | std_conv_an;
// Overlays drawn on the raster after the scaler (HUD, seek bar, idle logo, the active window,
// line-21 captions, composite sync) follow the raster. On the scaler path the raster's active
// lines ARE the source's, so only the analog path differs.
assign ov_pal = pal_eff & ~std_conv_an;
assign pal_eff = std_conv_active ? pal_det_s2 :
                 (status[17:16] == 2'b10) ? 1'b1 :        // force PAL
                 (status[17:16] == 2'b01) ? 1'b0 :        // force NTSC
                                            pal_det_s2;   // Auto: detected
// DVD-FORK (CRT anamorphic overlay align): frame width from the sequence header
// (clk_dec, quasi-static — settles at a seq-header parse, long before display). 2-FF
// registered into clk_sys like the flags above (a mid-transition glitch is harmless:
// the value is stable whenever a frame is actually displaying). The Crop-window
// geometry below replicates resample_addrgen/disp_hstretch exactly:
//   mb_width = ceil(width/16); hcrop_mb = round(mb_width/8) = (mb_width+4)>>3;
//   window = [hcrop_mb*16, width - hcrop_mb*16); stretch surplus = 2*hcrop_mb*16.
wire [13:0] core_horizontal_size;
reg  [13:0] hsz_s1, hsz_s2;
always @(posedge clk_sys or negedge reset_n) begin
    if (!reset_n) begin hsz_s1 <= 14'd720; hsz_s2 <= 14'd720; end
    else          begin hsz_s1 <= core_horizontal_size; hsz_s2 <= hsz_s1; end
end
// DVD-FORK FIX (SIF analog fill, 2026-08-24): sub-D1 detect for the in-core 2x fill.
// MPEG-1 SIF (352x240/352x288) used to display in the upper-left quarter of the ANALOG
// output — the syncgen DE window tracks the decoded size while the re-interlacer is
// hardcoded 720-wide (garbage right/below). Two INDEPENDENT 1-bit flags (so 352x480
// half-D1 gets horizontal-only fill, correctly), clk_dec compares 2-FF synced into
// clk_sys (the pal_det pattern). Threshold: ANY sub-720 width fills (the stretcher is
// a true fractional resampler — SVCD 480 = exact 2:3, DVD sub-D1 704/544 included by
// user decision 2026-08-24, reversing the earlier SIF-only <=360 scope). 720-wide
// content stays un-stretched (hsrc<hdst contract).
wire sif_h_dec = (core_horizontal_size != 14'd0) && (core_horizontal_size < 14'd720);
wire sif_v_dec = (core_vertical_size  != 14'd0) && (core_vertical_size  <= 14'd288);
reg  sif_h_s1, sif_h_s2, sif_v_s1, sif_v_s2;
always @(posedge clk_sys or negedge reset_n) begin
    if (!reset_n) begin sif_h_s1 <= 1'b0; sif_h_s2 <= 1'b0; sif_v_s1 <= 1'b0; sif_v_s2 <= 1'b0; end
    else begin
        sif_h_s1 <= sif_h_dec; sif_h_s2 <= sif_h_s1;
        sif_v_s1 <= sif_v_dec; sif_v_s2 <= sif_v_s1;
    end
end
// Gated on interlaced_eff (the Letterbox/Crop pattern): HDMI-only rigs keep the narrow DE
// window + ascal's polyphase scale (HW-proven for MPEG-1); the fill exists because the
// analog chain (direct video off the main raster) needs a true 720-wide raster line.
wire sif_hfill_eff = interlaced_eff & sif_h_s2;   // horizontal 352->720 stretch
// ★ THE 240p CHANGE, IN ONE TERM. The horizontal fill STAYS (disp_hstretch is a true 2-tap
// linear resampler, and a CRT needs the full line width regardless of how tall the raster
// is); the vertical line repeat GOES, because on a 240-line raster the decoded 240 lines
// map 1:1 and there is nothing to double. That nearest-neighbour doubling is the whole of
// the reported chunkiness. With it off, crt_ov_map's v2x inverse is gated off by the same
// signal and returns to pass-through, which is correct for a 1:1 raster.
wire sif_v2x_eff   = interlaced_eff & sif_v_s2 & ~p240_eff;
// DVD-FORK FIX (SIF analog fill): decoded height, 2-FF synced (hsz_s2 pattern) — feeds
// crt_ov_map's v2x inverse clamp (v_src_max = vertical_size-1).
reg  [13:0] vsz_s1, vsz_s2;
always @(posedge clk_sys or negedge reset_n) begin
    if (!reset_n) begin vsz_s1 <= 14'd480; vsz_s2 <= 14'd480; end
    else          begin vsz_s1 <= core_vertical_size; vsz_s2 <= vsz_s1; end
end
// DVD-FORK FIX (overlay geometry on a narrow DE window, 2026-09-14): the ACTIVE WINDOW
// the overlays must anchor to, declared far above (near fields_eff) and assigned here
// because every term it needs is in scope only now. This REPLICATES syncgen's own rule --
// `(size != 0) ? size : resolution`, then blanked at whichever of the two comes first --
// so it is min(decoded size, raster resolution), with a size of 0 (idle, or straight after
// a flush) meaning the full raster.
//  - act_vres is the modeline's ACTIVE COUNT, matching the VERT_RES the walk writes.
//  - vsz_eff / the hfill term are the SAME forward transforms mpeg2video applies
//    (eff_vertical_size / eff_horizontal_size, rtl/mpeg2/mpeg2video.v) -- when a fill is on,
//    the window is the filled size, not the decoded one.
//  - act_w_eff is in OVERLAY coordinates, which is ov_h_gen's space: pixel repetition is on
//    for both 15 kHz rasters and ov_h_gen halves it, so a filled (or >=720) picture is 720
//    there whether or not pixrep doubled the dots. Every pre-existing case reduces to the
//    old constants -- DVD 480/576, 240p 240/288, idle = the full raster -- so only sub-720
//    PROGRESSIVE content moves, which is exactly the reported set.
wire [11:0] act_vres  = p240_eff ? (ov_pal ? 12'd288 : 12'd240)
                                 : (ov_pal ? 12'd576 : 12'd480);
wire [13:0] vsz_eff   = sif_v2x_eff ? {vsz_s2[12:0], 1'b0} : vsz_s2;
assign      act_h_eff = (vsz_eff == 14'd0 || vsz_eff >= {2'b0, act_vres}) ? act_vres
                                                                         : vsz_eff[11:0];
assign      act_w_eff = (sif_hfill_eff || hsz_s2 == 14'd0 || hsz_s2 >= 14'd720) ? 12'd720
                                                                                : hsz_s2[11:0];
// DVD-FORK FIX (SIF analog fill): the overlay-inverse geometry now describes whichever
// horizontal remap is active. Crop off => hcrop_mb = 0 (window origin 0, full width);
// the stretch target (ov_hdst_w) is 720 whenever the SIF fill is on. crt_ov_map's
// crop_en is analog_crop | sif_hfill_eff, so SIF-only gives the pure 352->720 inverse
// (x0=0, hsrc=352, hextra=368) and Crop+SIF composes (x0=48, hsrc=256, hextra=464) —
// exactly matching mpeg2video's disp_hsrc_w/disp_hdst_w forward geometry.
wire [9:0]  ov_mb_width = (hsz_s2 + 14'd15) >> 4;
// ★ A VCD/SVCD's overlays are 704 WIDE whatever its picture is (docs/vcd_svcd.md 3e): an SVCD's
// subtitle plane is 704x480 or 704x576 exactly over the 480-wide picture. So on a raw disc the
// inverse map's SOURCE is 704 columns and only its target is the picture's (or the fill's 720). On
// a filled raster the text keeps its own resolution; on the 480-wide window of Progressive a third
// of the columns goes, as the window has no more.
wire [7:0]  ov_src_mb   = raw_mode_w ? 8'd44 : ov_mb_width[7:0];
wire [7:0]  ov_hcrop_mb = analog_crop ? ((ov_src_mb + 8'd4) >> 3) : 8'd0;
wire [11:0] ov_hcrop_x0 = {ov_hcrop_mb[7:0], 4'b0000};              // crop window origin (96; 0 unless Crop)
wire [11:0] ov_hsrc_w   = {ov_src_mb, 4'b0000} - {ov_hcrop_mb[6:0], 5'b00000}; // source width (528 crop / 352 SIF)
wire [11:0] ov_hdst_w   = sif_hfill_eff ? 12'd720 : {ov_mb_width[7:0], 4'b0000};      // stretch target
// DVD-FORK FIX (aspect ratio): sequence-header display aspect (clk_dec), 2-FF synced
// into clk_sys (same CDC pattern as core_vertical_size -> pal_det_s2 above). DVD MPEG-2
// emits code 2 (4:3) or 3 (16:9). CRITICAL: VIDEO_ARX/ARY must be STABLE — every change
// makes the framework re-init the scaler (resolution popup), and if the auto flag flaps
// (aspect_ratio_information is garbage/0 while nothing is locked) the scaler re-inits
// continuously and no video ever stabilizes. So we LATCH the "wide" flag: only a VALID
// code updates it (2 => 4:3, 3 => 16:9); anything else (0/1/garbage, e.g. idle/no-signal)
// HOLDS the last value, default 4:3. This keeps ARX/ARY constant when idle (identical to
// the old hardcoded 4:3) and flips at most once per clip when its real aspect is decoded.
wire [3:0] core_aspect_ratio;
reg  [3:0] ar_code_s1, ar_code_s2;   // 2-FF sync of the 4-bit code, clk_dec -> clk_sys
reg        ar_wide_auto;             // latched: 1 = 16:9, 0 = 4:3 (held on invalid codes)
always @(posedge clk_sys or negedge reset_n) begin
    if (!reset_n) begin
        ar_code_s1 <= 4'd0; ar_code_s2 <= 4'd0; ar_wide_auto <= 1'b0;
    end else begin
        ar_code_s1 <= core_aspect_ratio;
        ar_code_s2 <= ar_code_s1;
        if      (ar_code_s2 == 4'd3) ar_wide_auto <= 1'b1;   // 16:9
        else if (ar_code_s2 == 4'd2) ar_wide_auto <= 1'b0;   // 4:3
        // else: hold (ignore reserved/square/garbage codes)
    end
end
// Auto source: while a disc MENU is active, take the aspect from the IFO video
// attribute (menu_ar_wide_w, from dvd_iso_reader's VTSM/VMGM V_ATR@0x100), NOT
// the MPEG sequence header. DVD menus are routinely authored 16:9 ANAMORPHIC
// with a 4:3 sequence-header code (e.g. Matrix VTS_02 menu), so the seq-header
// path shows them squished; a spec-correct player follows the IFO (as VLC does).
// Titles keep the proven seq-header path (title seq headers carry the true code).
// menu_ar_wide_w is captured during the menu load, before menu_active asserts,
// so VIDEO_ARX/ARY stays stable across the title->menu transition (no scaler
// re-init) whenever the movie and its menu share an aspect (the common case).
wire ar_wide_auto_eff = (menus_on && menu_active) ? menu_ar_wide_w : ar_wide_auto;

// DVD-remote Aspect button (B15) -- dvd/aspect_ctl.sv. It cycles whichever
// aspect control is LIVE (Analog Aspect while the analog raster is engaged,
// Aspect Ratio otherwise). On Progressive Analog Aspect does act since
// feature/progressive-aspect, but only for an EXPLICIT Letterbox/Crop chosen in the
// OSD; the button stays on Aspect Ratio there BY DECISION (user, 2026-10-04), so it
// remains useful on an HDMI-only rig, where Aspect Ratio is the control that
// matters. Hence .analog_live stays interlaced_eff, NOT aa_live (aa_live depends on
// the very value the button would be cycling). The core cannot write status[]
// (dvd_telem.sv:11-16 -- stock Main polls UIO_GET_STATUS every frame and would
// overwrite the user's settings), so the module publishes an OVERRIDE that is
// surrendered the moment the OSD value changes, and both reads below go through
// it instead of through status[] directly.
aspect_ctl aspect_ctl_inst (
    .clk         (clk_sys),
    .tick         (tick10),
    .rst_n       (reset_n),
    .aspct_edge  (aspct_edge),
    .analog_live (interlaced_eff),   // B15 cycles Analog Aspect on the interlaced raster only (see above)
    .osd_ar      (status[20:19]),
    .osd_aa      (status[4:3]),
    .ar_sel      (ar_osd_sel),
    .aa_sel      (aa_osd_sel),
    .evt         (aspct_evt_w),
    .evt_analog  (aspct_evt_analog_w),
    .evt_val     (aspct_evt_val_w)
);

assign ar_wide_eff = (ar_osd_sel == 2'b01) ? 1'b0 :   // force 4:3
                     (ar_osd_sel == 2'b10) ? 1'b1 :   // force 16:9
                                 zoom_on ? 1'b1 :   // Zoom: what is left of the 4:3 picture is 16:9
                                                ar_wide_auto_eff; // Auto (and Zoom while it does not apply):
                                                                  // IFO for menus, stream for titles

// ASPECT RATIO = ZOOM (dvd/zoom_ctl.sv, docs/wide_zoom.md): a 4:3 picture with a letterboxed
// film fills a 16:9 display. It is the scaler's picture that is cut, so it needs the Progressive
// raster (the 15 kHz one feeds the CRT the same signal) and is off under Direct Video, whose
// display would lose lines of its mode. Overscan and an explicit Letterbox/Crop already own the
// picture's rows. Menus keep their edges: a disc's, a VCD's list, and buttons over a film.
wire zoom_ok = media_seen & ~interlaced_eff & ~direct_video & ~ar_wide_auto_eff &
               ~(menus_on & menu_active) & ~vcd_menu &
               ~analog_letterbox & ~analog_crop & ~ovs_ok;
zoom_ctl zoom_ctl_inst (
    .clk   (clk_sys),
    .rst_n (reset_n),
    .tick  (tick10),
    .frame (av_refresh_tick),
    .sel   (ar_osd_sel == 2'd3),
    .ok    (zoom_ok),
    .btns  (in_title_hli | sp_menu_early),
    .h     (act_h_eff),
    .v_pos (core_v_pos),
    .on    (zoom_on),
    .top   (zoom_top),
    .hpic  (zoom_hpic),
    .bot   (zoom_bot),
    .cut   (zoom_cut)
);

// DVD-FORK (Analog anamorphic): resolve the Analog Aspect menu (O[4:3]) into two
// independent display controls, because Letterbox and Crop act on DIFFERENT axes:
//   - disp_vscale_en (VERTICAL, downstream dvd/disp_vscale.sv): Letterbox = anti-aliased
//     3/4 vertical downscale (480->360, true 2-tap blend) + bars. The
//     addrgen emits FIT vertically so the blender has both straddling source lines.
//   - disp_hcrop_en (HORIZONTAL, dvd/disp_hstretch.sv): Crop = horizontal pan-scan — the
//     addrgen reads only the centre columns and the stretcher fills the raster width
//     (full vertical resolution, no bars). 0 for Fit/Letterbox.
// Active while aa_live: the interlaced raster (any setting), or Progressive under an
// EXPLICIT Letterbox/Crop (feature/progressive-aspect, docs/crt_anamorphic.md §13 -- a
// 31 kHz analog display or a 4:3 HDMI set). The rescale is in the ONE raster, so HDMI
// shows it too — VIDEO_ARX/ARY switch to 4:3 while active (see the assign at the top) so
// HDMI geometry stays correct instead of re-stretching the letterboxed image.
// Auto = Letterbox for 16:9 streams / Fit for 4:3 on the interlaced raster (Crop is
// manual only). On Progressive, Auto and Fit apply NO correction (aa_live is 0 there):
// ascal follows VIDEO_ARX/ARY, exactly as before this branch -- user decision 2026-10-05.
// Quasi-static (menu-rate) into the clk_dec core.
//
// disp_vscale_mode (the OLD addrgen nearest-neighbour vertical decimation) is RETIRED —
// Letterbox is now the downstream 2-tap blender. It is driven to 0 always (addrgen = FIT
// vertically); the addrgen NN path is left dormant and prunes under the constant.
wire [1:0] analog_aspect_sel = aa_osd_sel;   // 0 Auto, 1 Fit, 2 Letterbox, 3 Crop (B15 override of status[4:3])
// DVD-FORK (analog anamorphic overlay align): Auto follows ar_wide_auto_eff (the
// menu-aware aspect — IFO V_ATR while a menu is up, PR #86) instead of the raw
// stream aspect, matching what HDMI's ascal path does: an anamorphic menu now
// letterboxes on the CRT under Auto exactly like it corrects on HDMI.
// ⚠ DVD-FORK (native 240p): SUPPRESSED for SIF-height content (sif_det_s2, <= 288 lines),
// and this is a real gap rather than tidiness. crt_ov_map's bar geometry is handed
// LITERALS authored for a 480/576-line frame (`v_bar` = vertical_size/8 = 60/72, `v_band`
// = 3/4 = 360/432, see the instantiation below), so on a 240-line picture the bars would
// be twice their proper depth and the overlay inverse would map subtitles and menu
// highlights into the wrong rows. That holds on BOTH rasters: the 240p/288p one, and the
// Progressive raster since feature/progressive-aspect, where a VCD is a 352x240 window
// that ascal scales. Making that geometry content-aware (from vsz_eff) is real work for a
// case that does not exist: SIF content is 4:3 by construction, so there is nothing to
// letterbox or crop. Auto was already safe here (it follows ar_wide_auto_eff, and MPEG-1
// pixel-aspect codes never resolve 16:9 — docs/vcd_svcd.md §2d); what this gates is a
// MANUAL Letterbox/Crop selection while a VCD plays. On the interlaced raster
// ~sif_det_s2 IS the old ~p240_eff (p240_eff = interlaced_eff & sif_det_s2), so
// Interlaced is bit-identical. SVCD (480 lines) is not SIF-height and keeps Letterbox/
// Crop on both rasters. ⚠ SPRM14 still follows aa_live there (a disc reading it on a
// VCD is not a case that exists; recorded in docs/status_log.md).
// DVD-FORK (menu pan&scan, 2026-10-01): a 16:9 MENU's permitted display mode overrides the
// user's Letterbox/Crop choice, the way a 4:3 set-top player treats the IFO V_ATR
// permitted_df field (libdvdread video_attr_t; dvdnav.h "bit0 set = deny letterboxing,
// bit1 set = deny pan&scan"). A menu that denies letterbox is CROPPED even under
// Letterbox/Auto -- its art and buttons are authored inside the centre 4:3 (the menu
// stream declares a 540-px pan window, centre offset 0) -- and a menu that denies
// pan&scan is LETTERBOXED even under Crop, so edge buttons are not cut off. Fit is the
// wide display, always permitted, and is never touched; df 0 (both) and df 3 (neither,
// unspecified) leave the user's choice alone. MENUS ONLY, by user decision: 935 of 940
// main features deny pan&scan, so honouring the title flag would just turn a deliberate
// Crop into Letterbox on nearly every film. The menu gate is ar_wide_auto_eff's own
// (menus_on && menu_active), and the flag is captured with menu_ar_wide_w during the
// menu load. Both modes drive ARX/ARY 4:3, so a title<->menu flip between them never
// re-inits the scaler; crt_ov_map follows analog_letterbox/analog_crop, so the menu
// highlight tracks the swapped geometry. docs/crt_anamorphic.md §12.
// On Progressive the swap applies under the same aa_live gate, i.e. only once the user has
// picked Letterbox or Crop there (user decision 2026-10-04); Auto/Fit menus are untouched.
wire analog_menu169  = menus_on & menu_active & menu_ar_wide_w;
wire analog_want_lb  = (analog_aspect_sel == 2'd2) |
                       ((analog_aspect_sel == 2'd0) & ar_wide_auto_eff);   // Letterbox or Auto-16:9
wire analog_want_crop = (analog_aspect_sel == 2'd3);                       // Crop (manual)
wire menu_lb_to_crop = analog_menu169 & (menu_ar_df_w == 2'd1);            // menu: pan&scan only
wire menu_crop_to_lb = analog_menu169 & (menu_ar_df_w == 2'd2);            // menu: letterbox only
assign analog_letterbox = aa_live & ~sif_det_s2 &
                          ((analog_want_lb   & ~menu_lb_to_crop) | (analog_want_crop & menu_crop_to_lb));
assign analog_crop      = aa_live & ~sif_det_s2 &
                          ((analog_want_crop & ~menu_crop_to_lb) | (analog_want_lb   & menu_lb_to_crop));
wire       disp_vscale_en   = analog_letterbox | std_conv_an;               // downstream 2-tap scale: Letterbox, or Standard Convert
// Standard Convert's analog path scales 576 -> 480 (5/6, Fit and Crop) or 576 -> 360 in one
// pass (5/8, Letterbox). Otherwise the 3/4 Letterbox it always was.
assign disp_vscale_ratio = ~std_conv_an ? 2'd0 : analog_letterbox ? 2'd2 : 2'd1;
// DVD-FORK FIX (SIF analog fill): mode 2 = the re-armed addrgen 2x line repeat (v_step
// 128) for sub-D1 heights on the analog output; bit 0 stays tied (mode 1 letterbox-NN
// remains dormant and prunes). Quasi-static into clk_dec like the neighbours.
wire [1:0] disp_vscale_mode = {sif_v2x_eff, 1'b0};                          // 0 Fit / 2 SIF 2x line repeat
wire       disp_hcrop_en    = analog_crop;
wire       disp_hfill_en    = sif_hfill_eff;                                // SIF 352->720 stretch (disp_hstretch)
// Overscan (2026-11-28, docs/overscan.md): the shrunk picture's geometry, computed once per
// change and committed atomically. Requested only on an analog rig (analog_want); off, or an
// HDMI-only rig, keeps ovs_ok = 0 and every consumer below on its *_leg / legacy expression.
//   h = the picture's raster height, n = the source lines per frame scan into disp_vscale
//   (576 under Standard Convert), c = the content band the base mode would show (3/4 under
//   Letterbox, 480/360 under Standard Convert), w = the line width disp_hstretch emits.
wire  [3:0] ovs_lvl_h = analog_want ? status[67:64] : 4'd0;   // H Overscan
wire  [3:0] ovs_lvl_v = analog_want ? status[79:76] : 4'd0;   // V Overscan
wire [11:0] ovs_n   = std_conv_an ? vsz_s2[11:0] : act_h_eff;
wire [11:0] ovs_c   = std_conv_an ? (analog_letterbox ? 12'd360 : 12'd480)
                    : analog_letterbox ? ({1'b0, act_h_eff[11:1]} + {2'b00, act_h_eff[11:2]})
                    : act_h_eff;
ovs_geom ovs_geom_inst (
    .clk      (clk_sys),
    .rst_n    (reset_n),
    .lvl      (ovs_lvl_v),
    .lvl_h    (ovs_lvl_h),
    .hpos_c   (4'd0),             // H Position retired 2026-12-22 (H Offset replaces it; docs/overscan.md §16)
    .vpos_c   (status[75:72]),
    .il       (fields_eff),
    .w        (ov_hdst_w),
    .h        (act_h_eff),
    .c_band   (ovs_c),
    .n_src    (ovs_n),
    .gen      (ovs_gen),
    .ok       (ovs_ok),
    .ok_h     (ovs_ok_h),
    .ok_v     (ovs_ok_v),
    .bad      (ovs_bad),
    .hcon     (ovs_hcon),
    .hpad_tot (ovs_hpad_tot),
    .hpad_l   (ovs_padl),
    .top      (ovs_top),
    .hpic     (ovs_hpic),
    .dlines   (ovs_dlines),
    .voff     (ovs_voff),
    .nlines   (ovs_nlines),
    .raw_dx   (ovs_raw_dx),
    .rcp_pic  (ovs_rcp_pic),
    .rcp_con  (ovs_rcp_con),
    .busy     ()
);
// DVD-FORK DEBUG (256-line strobe probe): per-output-frame mixer telemetry from
// the decoder core. No longer surfaced on the overlay (the 256-line strobe is
// resolved); kept as debug taps for future re-wiring if needed.
wire [11:0] core_dbg_lines_displayed;
wire [11:0] core_dbg_first_vpos;
wire [11:0] core_dbg_last_vpos;

// =========================================================================
// Core 64-bit FIFO  <->  HPS f2sdram (DDRAM) burst bridge
// =========================================================================
// dvd/mem_shim_burst.sv: SET-ASSOCIATIVE read cache (ao486 L2-style: 4-way, 128
// sets, 8-word lines = 32 KB, LRU) with burst line-fill (LINEW=8, BIST-proven) +
// single-beat write-through + write-hit cache-update. The associativity is what
// stops the interleaved decoder streams (display scan-out + motion-comp refs +
// recon writes) from thrashing a direct-mapped cache; a high hit rate is what
// gives DDR3 its bandwidth (the lever, per ao486 — not clock or burst size).
// Drives DDRAM via the burst_ddr_* wires (through ddr_arb up top).
// 4-way / 128 sets / 8-word = 32 KB (ao486-exact). This is the proven baseline:
// susi (352x240) is pixel-perfect with it. HARDWARE-MEASURED that neither more sets
// (256x4=64KB) NOR more ways (128x8) helps matrix -> matrix is NOT cache-hit-rate-
// bound (capacity+associativity are the only two hit-rate levers; both null). The
// cache's job here is burst amortization (1 miss -> 8-word fill -> 7 sequential
// hits), which works; the wall is bridge THROUGHPUT (~1 word / 4 clk_mem cycles).
// Bigger caches only cost ALM/timing for no gain, so we keep the 32 KB baseline.
// NSETS=64 (4-way, 8-word = 16 KB, was 128/32 KB): the decoder@54 clock domain
// pushed this congestion-marginal design past the fitter's routing limit, and the
// cache sits in the dense HPS-bridge region. Halving it frees routing/M10K there.
// Safe: memory is NOT the 720×480 bottleneck (decoder-compute is), and 256 cache
// lines keep the 4-way associativity that fixed susi (16× the 16-line direct-mapped
// cache that originally sheared it). Correctness re-verified in mem_shim_burst_tb.
mem_shim_burst #(.NSETS(64)) mem_shim_burst_inst (
    .clk              (clk_mem),
    .rst_n            (reset_n),
    .hard_rst_n       (reset_n),
    // DVD-FORK: O[14]/O[15] BAKED IN to their HW-confirmed winners (1'b1 constants) to
    // free routing (Quartus constant-propagates and prunes the loser datapaths). O[14]
    // Critical-Word Serve and O[15] Dual Outstanding are both settled On. See
    // docs/roadmap.md "FPGA congestion / resource cleanup".
    .cwf_en           (1'b1),          // O[14] baked: critical-word early-serve always on
    .dual_en          (1'b1),          // O[15] baked: paired dual-outstanding miss fills always on

    .mem_req_rd_cmd   (core_mem_cmd),
    .mem_req_rd_addr  (core_mem_addr),
    .mem_req_rd_dta   (core_mem_dta_out),
    .mem_req_rd_en    (core_mem_en),
    .mem_req_rd_valid (core_mem_valid),

    .mem_res_wr_dta          (shim_mem_dta),
    .mem_res_wr_en           (shim_mem_en),
    .mem_res_wr_almost_full  (shim_mem_almost_full),

    // Decoder master -> ddr_arb (audio writer shares this port). The arbiter
    // gates waitrequest; read responses pass straight back from DDRAM.
    .ddr3_addr        (burst_ddr_addr),
    .ddr3_burstcnt    (burst_ddr_burstcnt),
    .ddr3_read        (burst_ddr_read),
    .ddr3_write       (burst_ddr_write),
    .ddr3_writedata   (burst_ddr_writedata),
    .ddr3_byteenable  (burst_ddr_byteenable),
    .ddr3_readdata    (arb_dec_readdata),
    .ddr3_readdatavalid (arb_dec_readdatavalid),
    .ddr3_waitrequest (arb_dec_waitrequest),

    .debug_state      (),
    .debug_saved_cmd  (),
    .debug_sdram_busy (),
    .debug_sdram_ack  (),
    .debug_rd_count   (),
    .debug_wr_count   (),
    .debug_rsp_count  (),
    .debug_read_pend_cycles (),
    .debug_cache_missrate   ()
);

// =========================================================================
// Core Video Active Detection (for debug / uart_debug only)
// =========================================================================
// Tracks vsync edges to know when the core's syncgen is running.
// No longer used for a video mux — VGA is wired directly from the core.

reg [2:0]  core_vs_edge_cnt = 0;
reg        core_vs_prev = 0;
wire       core_video_active = (core_vs_edge_cnt >= 3'd3);
reg [15:0] core_frame_cnt = 0;  // free-running frame counter (all vsync rising edges)

// ⚠ CORRECTED 2026-09-05: dot_clk is clk_sys (27 MHz), NOT clk_mem -- see the
// mpeg2video instantiation, .dot_clk(clk_sys) with .dot_ce(1'b1). core_v_sync
// therefore originates in clk_sys and is sampled here on clk_mem (90 MHz),
// which is a CDC. It is safe as written -- vsync is ~60 Hz against a 90 MHz
// sampler, and the edge detector needs only that each edge be seen once -- but
// the old comment claimed the two were the same domain, and reading it that way
// sends you looking for a clock split between audio and video that does not
// exist (they share clk_sys). Do not re-derive that.

always @(posedge clk_mem or negedge reset_n) begin
    if (!reset_n) begin
        core_vs_edge_cnt <= 0;
        core_vs_prev     <= 0;
        core_frame_cnt   <= 0;
    end else begin
        core_vs_prev <= core_v_sync;
        // Count rising edges of core vsync
        if (~core_vs_prev & core_v_sync & ~core_video_active)
            core_vs_edge_cnt <= core_vs_edge_cnt + 1'd1;
        // Free-running frame counter (all vsync edges, wraps at 65535)
        if (~core_vs_prev & core_v_sync)
            core_frame_cnt <= core_frame_cnt + 1'd1;
    end
end

// =========================================================================
// Video Output — direct from MPEG2 core (no fallback mux)
// =========================================================================
// The fallback VGA generator ran on clk_vid (then 25.175 MHz) but CLK_VIDEO =
// clk_mem (108 MHz). Sampling clk_vid signals on clk_mem caused metastable
// sync signals that the MiSTer scaler could never lock to → permanent black.
// The MPEG2 core's outputs are already on clk_mem (dot_clk=clk_mem), so
// wiring them directly is clean. Before a stream is decoded, the core
// outputs black (Y=16, Cb=Cr=128), which is fine — "no signal" until play.

// The numeric DEBUG_OVERLAY lattice (dvd/debug_overlay.sv) was retired on
// feature/reader-slim: compiled out of every release since 2026-07-09 and
// superseded by dvd_telem (core->Main telemetry). See docs/logic_reclaim.md §8.

// =========================================================================
// DVD subpicture (subtitle) overlay — decode (spu_decode) + reusable alpha
// blend (subpic_blend). The blend is the load-bearing layer transport UI /
// disc menus reuse later. It taps the same clk_sys RGB display path as the
// debug overlay, with the debug overlay kept on TOP. See docs/subpicture.md.
// DVD-FORK (single-raster analog, 2026-09-03): the analog pins take the main raster
// (vga_*_q) directly, so this blend composes once for HDMI and the CRT alike.
// DVD-FORK FIX (2026-08-22, interlaced overlay alignment): when the main raster IS
// interlaced (Video Output = Interlaced; historically Interlaced Out / Native Fields), the
// old `1'b0` ties on spu_decode/crt_ov_map .interlaced were WRONG in both axes:
//   - vertically, v_pos is the ABSOLUTE frame line stepping by 2 per field line, which
//     broke the +1 row-base accumulator (both modules already implement the correct
//     +2 walk behind .interlaced) -> now driven by il_eff;
//   - horizontally, the interlaced modeline uses pixel repetition, so the raster is
//     ~1440 active while overlay geometry is authored 720-wide -> the entire overlay
//     (subtitles, menu button art, HLI highlights, HUD, seek bar) rendered into the
//     LEFT HALF. Fixed by the uniform x2 inverse `ov_h_gen` / `sp_qx` above.
// This was a long-standing open follow-up for HDMI-480i (docs/interlaced_auto.md) and
// is a hard requirement for the analog fields mode, where menus are the point.
// =========================================================================
// Subtitles ON (gamepad Subtitle button cycle, `sub_on`), or a MENU is up
// (button graphics live in the subpicture stream; the subtitle toggle must not
// hide the menu - Phase 3). Drives BOTH spu_decode.enable and ps_demux.sp_enable
// (the demux gate was missed in round 1 -> no button graphics unless subtitles
// were already on).
// sp_disp_on (declared with the forced-subtitle block above) is the display-ON
// terms this used to list inline: sub_on, a menu domain, a SetSTN display-on and
// sp_menu_early (Scene It). in_title_hli (the white rabbit) was the fifth until
// issue #178: an armed in-title button now rides fs_route when subtitles are off.
// fs_route adds the FORCED-ONLY route for the title with subtitles off -- the
// decoder then shows only FSTA_DSP units (.forced_only below).
assign sp_route_en = ~sp_user_absent & ( sp_disp_on | fs_route );
wire [1:0] sp_q_idx;
wire       sp_q_inside;
wire [3:0] sp_a0, sp_a1, sp_a2, sp_a3;
wire [3:0] sp_col0, sp_col1, sp_col2, sp_col3;   // SET_COLOR palette indices

// HW round 1 (Phase 3): the raster counter LEADS the RGB datapath at this
// tap, so the subpicture (queried by core_h_pos, +2 output regs) lands a few
// px LEFT of the video it overlays - invisible on subtitles, obvious once
// the button highlight sits next to menu art. Compensate the query column;
// the highlight hit-test shares the same adjusted x so subpic and highlight
// stay pixel-locked. LEAD-2 = 6 estimated from the HW round-1 screenshot -
// CALIBRATE ON HW (too small = still left, too big = right).
localparam [11:0] SP_QX_ADJ = 12'd13;  // HW-calibrated: 6 (r2) -> 9 (r3) -> +4 (r4)
wire [11:0] sp_qx_dot = core_h_pos - SP_QX_ADJ;   // lead comp in raster DOTS
// Interlaced (pixrep) raster: map the lead-compensated dot back to source space.
wire [11:0] sp_qx = il_eff ? {1'b0, sp_qx_dot[11:1]} : sp_qx_dot;

// DVD-FORK (CRT anamorphic overlay align, dvd/crt_ov_map.sv): under the CRT
// Letterbox/Crop modes the VIDEO is rescaled upstream (disp_vscale / disp_hstretch)
// but this overlay tap queries raster space — so the subpicture and the HLI menu
// highlight landed offset from the picture. The mapper inverts the scalers'
// exact Bresenham walks, turning the raster position back into the SOURCE pixel
// being displayed there; the subpicture query, the highlight rect compare, and
// the O[2] rect border all use the mapped coordinates so the whole overlay layer
// stays glued to the video in all three CRT aspect modes. Pure pass-through
// (bit-identical) when neither mode is active (HDMI / CRT Fit).
//
// DVD-FORK FIX (subtitle sawtooth, 2026-09-02): the inverse map is NEAREST-tap —
// under Letterbox it drops every 4th subtitle line with no blending, so subtitle
// edges stair-step (and shimmer between fields) while the 2-tap-scaled picture
// underneath stays smooth (a CRT field report). The mapped coordinates only ever
// MATTER when the HLI rect can draw or the SPU is picture-composed art; plain
// dialogue subtitles don't need to track the rescaled picture (a set-top player
// doesn't scale them either). So the query is CONTEXT-SPLIT: menu/highlight
// contexts keep the mapped space (highlight ⟷ art stay pixel-locked — hl_use
// reads the queried pixel's class, so rect and query MUST share one space), and
// the pure-subtitle context bypasses the Letterbox/Crop inverses = raw raster
// coordinates, 1:1 bitmap, zero resampling. Consequences, all intended:
//   - raw subtitles lose the 0xFFF bar sentinel and may render INTO the
//     letterbox bars (standalone-player behaviour, user-accepted);
//   - the SIF fill stays FULLY mapped in every context (sub-720 SPU bitmaps are
//     authored in SIF source space — raw coords would draw them quarter-screen);
//   - a disc whose VM SetSTN-forces a real dialogue-subtitle stream rides
//     vm_owns_route and keeps the mapped path.
// hl_btns_armed (not hl_on_w) so the mapped space covers the arm→fetch window
// AND the O[2] dbg_rectb gate: whenever any rect can draw over disc-chosen art, the
// space is mapped, by construction. in_title_hli is subsumed by hl_btns_armed (its
// definition).
// DVD-FORK FIX (the Matrix, 2026-11-11): EXCEPT over the USER's own stream
// (sp_user_path). The Matrix arms its white-rabbit HLI in 146 VOBUs of the feature,
// and since issue #178 (PR #192) the rabbit no longer takes over a stream the user
// switched on -- so English via the Subtitle button flipped raw 1:1 -> mapped
// nearest-tap at every rabbit window: stair-stepped, 3/4 the size and moved up, then
// back. The rabbit art (FSTA_DSP on its own stream) is not even displayed then. Art
// and rect stay one space (both raw), as §9a requires; dialogue has no imagery to
// line up with. The forced route (subtitles off), where the rabbit IS drawn, keeps
// the mapped space. This is the §9a "theoretical residue" refinement.
wire sp_ctx_mapped_w = (hl_btns_armed & ~sp_user_path) // an armed HLI over disc-chosen art
                     | (menus_on && menu_active)  // menu-domain button art
                     | sp_menu_early              // Scene It: in-title menu art pre-arm
                     | vm_owns_route              // SetSTN-forced SP (art shows via this pre-arm)
                     | force_43_subp;             // MiB flipbook art = picture content
// Committed at frame top: spu_decode's q_row_base walker tolerates only
// {reset,+1,+2}/{reset<=1,+2,+4} q_y steps — a mid-frame raw<->mapped flip would
// leave it stale for the rest of the field. A context change therefore lands at
// the next vsync (<1 frame of raw-vs-mapped rect mismatch on an arming edge,
// masked by video_live_s2). crt_ov_map's own walkers run UNCONDITIONALLY (the
// enables sit only in its output mux), so enable-gating is glitch-free and the
// mapped walk is exact the instant it is re-selected.
reg sp_ctx_mapped_q;
always @(posedge clk_sys or negedge reset_n) begin
    if (!reset_n)             sp_ctx_mapped_q <= 1'b1;   // reset = mapped (pre-fix behaviour)
    else if (av_refresh_tick) sp_ctx_mapped_q <= sp_ctx_mapped_w;
end
wire sp_map_en = sp_ctx_mapped_q | sif_hfill_eff | sif_v2x_eff;   // SIF ⇒ always mapped
wire [11:0] ov_qx, ov_qy;
// DVD-FORK overscan (docs/overscan.md): disp_vscale and crt_ov_map take an exact (N, D) pair.
// The legacy ratio as that pair: 3/4 (4,3), Standard Convert's 5/6 (6,5) and 5/8 (8,5), the
// latter two with a bottom-field phase. mpeg2video maps the same index for disp_vscale.
wire [10:0] ovm_num_leg = (disp_vscale_ratio == 2'd1) ? 11'd6 : (disp_vscale_ratio == 2'd2) ? 11'd8 : 11'd4;
wire [10:0] ovm_den_leg = ((disp_vscale_ratio == 2'd1) || (disp_vscale_ratio == 2'd2)) ? 11'd5 : 11'd3;
wire        ovm_bot_leg = (disp_vscale_ratio == 2'd1) || (disp_vscale_ratio == 2'd2);
// mixer disp_v_offset and the scaled content band: 3/4 = vertical_size/8 and 3/4 of it;
// Standard Convert's 5/6 fills the 480-line raster, 5/8 sits between 60-line bars.
wire [11:0] ovm_bar_leg  = (disp_vscale_ratio == 2'd1) ? 12'd0   : (disp_vscale_ratio == 2'd2) ? 12'd60  : pal_eff ? 12'd72  : 12'd60;
wire [11:0] ovm_band_leg = (disp_vscale_ratio == 2'd1) ? 12'd480 : (disp_vscale_ratio == 2'd2) ? 12'd360 : pal_eff ? 12'd432 : 12'd360;
crt_ov_map crt_ov_map_inst (
    .clk          (clk_sys),
    .rst_n        (reset_n),
    .letterbox_en ((disp_vscale_en | ovs_ok_v) & sp_map_en),   // DVD-FORK FIX (subtitle sawtooth): raw in pure-subtitle context; any vertical scale (Letterbox or Standard Convert)
    .crop_en      (((analog_crop | ovs_ok_h) & sp_map_en) | sif_hfill_eff | raw_mode_w), // DVD-FORK FIX (SIF analog fill): SIF drives the same inverse (x0=0)
    .vs_num       (ovs_ok_v ? ovs_nlines[10:0] : ovm_num_leg),   // disp_vscale's (N, D, bottom phase)
    .vs_den       (ovs_ok_v ? ovs_dlines[10:0] : ovm_den_leg),
    .vs_bot       (ovs_ok_v | ovm_bot_leg),
    .interlaced   (fields_eff),            // interlaced raster: v_pos = absolute frame line, +2/field-line (240p: progressive, +1)
    .v2x_en       (sif_v2x_eff),           // DVD-FORK FIX (SIF analog fill): invert the addrgen 2x line repeat
    .v_src_max    ((vsz_s2 == 14'd0) ? 12'hfff : (vsz_s2[11:0] - 12'd1)), // decoded height - 1 (239/287)
    .v_bar        (ovs_ok_v ? ovs_voff : ovm_bar_leg),
    .v_band       (ovs_ok_v ? ovs_dlines : ovm_band_leg),
    .hcrop_x0     (ov_hcrop_x0),
    .hsrc_w       (ov_hsrc_w),
    .hcon_w       (ovs_ok_h ? ovs_hcon : ov_hdst_w),   // overscan: the content inside its border
    .h_org        (ovs_ok_h ? ovs_padl : 12'd0),
    .hdst_w_in    (ov_hdst_w),
    .raw_dx       (ovs_raw_dx),                      // 0 unless overscan: raw subtitles follow H Position
    .h_pos_in     (sp_qx),
    .v_pos_in     (core_v_pos),
    .q_x_out      (ov_qx),
    .q_y_out      (ov_qy)
);

// A new cell entered the DELIVERED stream (derived below, after nav_dsi). Declared
// here, ahead of its first use -- emu.sv has no `default_nettype none`.
wire sp_new_cell;
wire sp_newcell_load;                     // spu_decode: that new cell's first unit is loading
// Standard Convert: where a 1:1 dialogue subtitle sits under the analog path's scale. Only in the
// raw (pure-subtitle) context; a mapped context already follows the scale through crt_ov_map.
wire [11:0]        sp_area_sy, sp_area_ey;
wire signed [11:0] sp_y_off;
wire        ovs_lb_plain = analog_letterbox & ~std_conv_an;
wire [15:0] sub_rcp_leg  = (disp_vscale_ratio == 2'd2) ? 16'd40960 : 16'd54615;
wire [11:0] sub_top_leg  = (disp_vscale_ratio == 2'd2) ? 12'd60    : 12'd0;
wire sub_move = ((std_conv_an | ovs_ok_v) & ~sp_map_en) | zoom_on;   // Zoom: mapped or not, the map is 1:1 there
sub_anchor sub_anchor_i (
    .clk   (clk_sys),
    .rst_n (reset_n),
    // Standard Convert's anchor: 576 source rows onto 480 (5/6) or onto 360 from row 60 (5/8),
    // main's exact Q0.16 constants. Overscan: the picture box (plain Letterbox, whose raw
    // subtitles may sit in its bars) or the content band (otherwise), from ovs_geom.
    // Zoom: the picture is not scaled (65535 places every row on itself); only a line below the
    // cut is moved, just far enough to end 16 rows above the edge.
    .en      (sub_move),
    .rcp     (zoom_on ? 16'd65535 : ovs_ok_v ? (ovs_lb_plain ? ovs_rcp_pic : ovs_rcp_con) : sub_rcp_leg),
    .a_top   (zoom_on ? 12'd0 : ovs_ok_v ? (ovs_lb_plain ? ovs_top : ovs_voff) : sub_top_leg),
    .pic_bot (zoom_on ? (zoom_bot - 12'd16) : ovs_ok_v ? (ovs_top + ovs_hpic - 12'd1) : 12'd479),
    .sy    (sp_area_sy),
    .ey    (sp_area_ey),
    .off   (sp_y_off)
);
// A VCD/SVCD's subtitles pass through the firmware, which makes DVD units of them; a DVD's go straight in
wire  [7:0] sd_sp_byte;
wire        sd_sp_valid, sd_sp_first, sd_sp_pts_valid;
wire [32:0] sd_sp_pts;
cd_sub cd_sub_inst (
    .clk         (clk_sys),
    .rst_n       (pipe_rst_n),
    .cd          (raw_mode_w),
    .d_byte      (ps_sp_byte),
    .d_valid     (ps_sp_valid),
    .d_first     (ps_sp_frame_start),
    .d_last      (ps_sp_last),
    .d_pts       (ps_sp_pts),
    .d_pts_valid (ps_sp_pts_valid),
    .d_ready     (ps_sp_ready),
    .in_sub      (cd_sub_in),
    .out_sub     (fw_out_flat[747:736]),          // OUT_SUB
    .out_pts     (fw_out_flat[799:768]),          // OUT_SUB_PTS
    .s_byte      (sd_sp_byte),
    .s_valid     (sd_sp_valid),
    .s_first     (sd_sp_first),
    .s_pts       (sd_sp_pts),
    .s_pts_valid (sd_sp_pts_valid)
);
spu_decode spu_decode_inst (
    .clk        (clk_sys),
    .h_own      (xm_h_own),               // spubuf hosts the firmware's XMEM image (fw_xmem)
    .h_raddr    (xm_h_raddr),
    .h_q        (xm_h_q),
    .h_q2       (xm_h_q2),                // the image's last 12 KB: the bitmap's power-up contents
    .h_we       (xm_h_we),
    .h_we2      (xm_h_we2),
    .h_waddr    (xm_h_waddr),
    .new_cell   (sp_new_cell),            // opens the menu re-send guard across a PTS restart
    .newcell_load (sp_newcell_load),
    .rst_n      (pipe_rst_n),
    .enable     (sp_en),
    .forced_only(fs_route),               // subtitles off: show only FSTA_DSP (forced) units
    // "menu_mode" = windowless display: show the committed SPU whenever valid, ignoring
    // the STC show/hide window (the window is on the demux parse-front PTS, which leads the
    // displayed frame by the VBUF depth). Menus need this (keep_vbuf lead); Force 4:3 Subpics
    // needs it too because MiB's visual-commentary art on substream 0x24 is a ~15 fps FLIPBOOK
    // with STA_DSP-only frames (NO STP_DSP) — each frame's parse-front show-PTS is overwritten
    // ~15x before the STC reaches it, so the windowed gate never fires and nothing animates.
    // Windowless = each committed frame shows until the next replaces it (true flipbook).
    // in_title_menu (Scene It's in-title game menus) needs windowless display too:
    // the highlight subpicture leads the displayed frame by the VBUF depth, same as
    // a menu-domain menu, so the STC window would gate it out.
    .menu_mode  ((menus_on && menu_active) || sp_menu_early || force_43_subp),
    // In-title menu only (sp_menu_early already excludes the menu domain): an expired
    // unit stays hidden and an early decode shows nothing (spu_decode title_menu; Mad
    // Dog's purple blip). A menu-domain menu and Force 4:3 Subpics stay windowless.
    .title_menu (sp_menu_early && !force_43_subp),
    .interlaced (fields_eff),              // interlaced raster: v_pos = absolute frame line, +2/field-line (240p: progressive, +1)
    .sp_byte        (sd_sp_byte),
    .sp_valid       (sd_sp_valid),
    .sp_frame_start (sd_sp_first),
    .sp_pts         (sd_sp_pts),
    .sp_pts_valid   (sd_sp_pts_valid),
    .stc        (av_stc),                 // video-referenced STC for show/hide timing
    .q_x        (ov_qx),                  // per-pixel query (lead-compensated + CRT-aspect inverse-mapped)
    .q_y        (ov_qy),
    .q_y_off    (sp_y_off),               // Standard Convert: 1:1 dialogue subtitles moved under the scale (dvd/sub_anchor.sv)
    .area_sy    (sp_area_sy),
    .area_ey    (sp_area_ey),
    .q_idx      (sp_q_idx),               // registered: 1 clk_sys after q_x/q_y
    .q_inside   (sp_q_inside),
    .alpha0     (sp_a0),
    .alpha1     (sp_a1),
    .alpha2     (sp_a2),
    .alpha3     (sp_a3),
    .col0       (sp_col0),
    .col1       (sp_col1),
    .col2       (sp_col2),
    .col3       (sp_col3),
    .sp_active  ()
);

// PGC palette (IFO @164) -> RGB. Fed by dvd_iso_reader at PGC load; looked up by the
// SET_COLOR index for this pixel. Registered one clk_sys stage below to keep the
// display-path (blend) LUT depth flat in the X33_Y11..X44_Y22 hotspot.
wire        pgc_pal_we;
wire [3:0]  pgc_pal_waddr;
wire [31:0] pgc_pal_wdata;
// PGC stream-control bus (dvd_iso_reader): waddr 0..31 = subp_control words
// (-> subp_ctl_ram + subp_declared, the subpicture display-mode substream mapping above),
// waddr 32..39 = audio_control words (-> the audio logical->physical map).
wire        pgc_ctl_we;
wire [5:0]  pgc_ctl_waddr;                 // 0..31 subp_control, 32..39 audio_control
wire [31:0] pgc_ctl_wdata;
wire        pgc_ctl_valid;
wire        pgc_dom_tt;
// Phase 3: inside the highlighted button rect the HLI's palette index + contrast win.
// Resolved by dvd/hl_compose.sv (instanced below, next to hl_hit_q); its outputs are
// declared here, ahead of their first use -- emu.sv has no `default_nettype none`.
// ★ 2026-09-18: a LIVE coli replaces EVERY class, contrast 0 = transparent (the spec;
// Scooby-Doo 2's museum flashlight). An all-zero coli is a hotspot (T2). See the module.
wire [3:0] sp_spu_col, sp_spu_alpha;   // hl_compose: the subpicture's own index + contrast
wire [3:0] hl_ci, hl_a;                 // hl_compose: the highlight's, for this class
wire       hl_use;                      // hl_compose: the highlight owns this pixel
wire [3:0] sp_sel_col = hl_use ? hl_ci : sp_spu_col;
wire [7:0] pal_r, pal_g, pal_b;
// The 16 entries live in dvd/ov_draw.sv, written in RGB by the firmware as it walks the PGC
// (dvd/fw/pal.h; dvd/pgc_palette.sv converted them here and is the bench oracle). ★ They are
// title-level state that must SURVIVE a cell seek: nothing but a mount (the grey ramp) or a
// PGC load writes them. They were once reset by load_flush, and post-seek subtitles went
// white (the MiB white-subtitle bug): the palette only comes with a PGC.


// =========================================================================
// DVD menu BUTTON HIGHLIGHT (Phase 3, dvd/nav_pci.sv). The HLI supplies a
// rect + a colour word ([Ci3..Ci0 A3..A0] nibbles, indices into the SAME PGC
// palette). Inside the selected button's rect the subpicture pixel class
// (sp_q_idx) takes the HLI's palette index + alpha instead of the SPU's
// SET_COLOR/SET_CONTR - which is how authored button graphics (default
// alpha 0 = invisible) light up. All nav_pci outputs are registers; the hit
// test is 4 comparators vs registers, registered one stage (hl_hit_q) to the
// same alignment as sp_q_idx. Hotspot rule kept: register-fed compare+mux only.
// =========================================================================
wire        hl_on_w;
wire [9:0]  hl_x1, hl_x2, hl_y1, hl_y2;
wire [31:0] hl_coli;

wire hli_arm_w;                           // nav_pci: an HLI with buttons was promoted
wire ss_keep_sel;                         // vm_snap: a restore's landing keeps its button
wire [31:0] hl_sptm_w;                    // nav_pci: that HLI's start PTS (nav_trace)
wire        hl_rj_w, hl_rj_ok_w;          // nav_pci: re-judge at a re-anchor, and its verdict (nav_trace X0)
wire        hl_fb_promo_w;                // nav_pci: a fallback promotion (nav_trace X1)
wire [31:0] hl_nxt_sptm_w;                // nav_pci: the parked HLI's start PTS (X1 payload)
wire [31:0] hl_vobu_sptm_w;               // nav_pci: the front VOBU's start PTS (vm_snap)
wire [31:0] whole_eltm_w;                 // the HUD clock (declared ahead of vm_snap; driven
                                          // by hud_time_add, Phase 11 below)
nav_pci nav_pci_inst (
    .hli_arm    (hli_arm_w),
    .clk        (clk_sys),
    .rst_n      (pipe_rst_n),            // a load/seek/jump clears nav state
    .pci_byte   (ps_pci_byte),
    .pci_valid  (ps_pci_valid),
    .pci_frame_start (ps_pci_frame_start),
    .stc        (av_stc),
    .disp_wide  (ar_wide_auto_eff),      // Phase-3 spec-hardening button groups: content
                                         // 16:9 verdict (menu V_ATR while a menu is up,
                                         // stream aspect in titles — the PR #115 signal)
    // ★ HW ROUND 1 (2026-08-18): the button group must pair with the RENDERED
    // SUBPICTURE VARIANT, NOT the raw display mode. Display-mode groups are
    // authored for players that composite the highlight at DISPLAY resolution
    // (after the letterbox/crop); this core composites subpicture+highlight in
    // SOURCE space and scales the composite, so the aspect transform already
    // lands on the highlight — display-space rects on top shift it (T2
    // Letterbox split its group-2 rects across two options; MiB Crop split via
    // its pan&scan group; every breakage was exactly a non-group-1 pick, and
    // group-1-always had been HW-correct for the same reason software players
    // get away with libdvdnav's btnit[button-1]). Menus force subpicture
    // stream 0 = source-space art -> force the wide verdict (group 1 /
    // fallback). In-title highlights render the PR #115 mode-mapped substream
    // VARIANT, so the matching group stays self-consistent there (rabbit +
    // Force 4:3: letterbox art + letterbox rects). Same menu term as
    // sp_track_eff's stream-0 force, WITHOUT force_43_subp (menus outrank it
    // there too).
    .disp_mode  (sp_disp_mode_eff),
    .video_live (video_live_s2),         // fallback promotion trigger (keep_vbuf STC skew)
    .menu_settled (still_active && (vbuf_fill_s1 <= 8'h03)),
                                         // SETTLED = reader parked AND the decoder's tail
                                         // essentially displayed. still_active alone fired
                                         // at reader-park with ~0.5-1.5 s of transition
                                         // still buffered (sd-2048 fetches the cell fast) —
                                         // the T2/MiB residual earliness (row-26: settle at
                                         // vbuf 69-76). Threshold <=0x03 (~24 KB, tens of
                                         // ms of tail) instead of strict vbuf_empty (<=1):
                                         // MiB stills read slightly LATE on HW waiting for
                                         // the last few KB + the cold re-decode round trip.
    .stc_fresh  (hl_stc_fresh),          // last load flushed => STC display-coherent
    // ⚠ rephase_req, NOT aud_disc_rephase. The latter is RATE LIMITED to one per
    // ~0.62 s so a burst of re-anchors cannot machine-gun the audio; coherence is a
    // fact about the clock, not a thing to throttle, and a suppressed second
    // re-anchor would leave nav_pci trusting a timeline the clock had already left.
    .stc_reanchor (rephase_req),           // THE STC IS A CLOCK: it just moved to another timeline
                                         // (keep_vbuf hop => scheduled path blocked
                                         //  until a still park proves catch-up)
    .sel_force  (vm_btn_force),          // Phase 4: SetHL_BTNN / link buttons
    .sel_force_btn (vm_btn_force_val),
    .hl_btnn    (vm_hl_btnn),            // SPRM8 button: re-seed after the pipe reset
    .keep_sel   (ss_keep_sel),           // ...and a restore's landing keeps it over fosl
                                         // (a link's button field must survive the
                                         //  flush that link fires; checked by
                                         //  tools/check_hl_btnn_wiring.py)
    .num_sel    (num_sel_p),             // numpad menu input: digit = select+activate
    .num_btn    (num_btn_r),
    .nav_up     (nav_up_p),
    .nav_dn     (nav_dn_p),
    .nav_lf     (nav_lf_p),
    .nav_rt     (nav_rt_p),
    .nav_act    (nav_act_p),
    .hl_on      (hl_on_w),
    .hl_x1      (hl_x1), .hl_x2 (hl_x2),
    .hl_y1      (hl_y1), .hl_y2 (hl_y2),
    .hl_coli    (hl_coli),
    .btn_cmd    (hl_btn_cmd),
    .btn_cmd_valid (hl_btn_cmd_valid),
    .btns_armed (hl_btns_armed),
    .btns_pend  (hl_btns_pend),
    .btn_sel    (hl_btn_sel),
    .user_move  (nav_user_move),         // -> dvd_vm: SPRM8 follows the player again
    .dbg_btn_ns (hl_btn_ns),         // gate in-title multi-button menu nav (Scene It)
    .hli_seen   (hl_menu_seen),      // early menu-HLI detect -> open the subpicture gate in time
    .dbg_h_sptm (hl_sptm_w),         // -> nav_trace HLI_ARM payload
    .dbg_rj        (hl_rj_w),        // -> nav_trace X0 (issue #176): re-judge at a re-anchor
    .dbg_rj_ok     (hl_rj_ok_w),
    .dbg_fb_promo  (hl_fb_promo_w),  // -> nav_trace X1: a FALLBACK promotion
    .dbg_nxt_sptm  (hl_nxt_sptm_w),
    .vobu_sptm     (hl_vobu_sptm_w),     // -> vm_snap: the front VOBU's start PTS
    // the button decisions are firmware (dvd/fw/hli.h): fw_io_inst's third window (4n)
    .hw_stb        (fw_hw_stb),
    .hw_we         (fw_rw_we),
    .hw_addr       (fw_rw_addr),
    .hw_wdata      (fw_rw_wdata),
    .hw_ack        (fw_hw_ack),
    .hw_rdata      (fw_hw_rdata),
    .hw_want       (),
    .pci_hold      (hli_pci_hold),       // -> the demux's input handshake
    .hli_ovr       (hli_ovr)             // -> fw_fault, telemetry word 26 [5]
);

// =========================================================================
// NAV EVENT FIFO (dvd/nav_trace.sv; docs/hil_play_harness.md "Nav event FIFO
// (fabric)"). Every navigation event the HIL harness needs to TIME -- buttons
// going live, a button activated, a cell command, a GPRM write, a key reaching
// the fabric, a flush, an STC jump, the audio-low edge, pause/still/menu -- is
// logged with the STC and a free-running 90 kHz tick, and drained by the HPS
// over EXT_BUS command 0x7C (dvd_ctl.cpp, only while the harness's fast-telemetry
// arm file exists). Placed here, below every source it reads (Verilog declaration
// order). Wiring gated by tools/check_nav_trace_wiring.py.
// #176 HOOKS: x_ev/x_pl carry nav_pci's re-judge and fallback promotions as X0..X1
// (codes 14..15); X2 (16) is the firmware-model bench's events. See trc_x_ev below.
// =========================================================================
// Issue #176 events, X0..X1 (codes 14..15), and the bench's X2 (16):
//   X0 re-judge  : nav_pci re-judged its pending window at a content re-anchor (pulse);
//                  payload {nxt_sptm[24:0], taken onto the new timeline}
//   X1 fallback  : nav_pci promoted a pending through the ~1 s FALLBACK (pulse);
//                  payload {nxt_sptm[24:0], 1}
//   X2 fw bench  : the firmware-model latency bench (docs/firmware_model.md §6,
//                  dvd/fw_bench_ev.sv): the selected button changed, or the first
//                  picture after a flush was picked up; payload {sel_chg, pic1, 18'd0, sel}
// Wiring gated by tools/check_fw_bench_wiring.py.
wire        fwb_ev;
wire [25:0] fwb_pl;
fw_bench_ev fw_bench_ev_inst (
    .clk       (clk_sys),
    .rst_n     (reset_n),
    .btn_sel   (hl_btn_sel),
    .pickup_b0 (core_pickups[0]),
    .flush_any (load_flush | seek_flush | mount_flush | soft_flush),
    .ev        (fwb_ev),
    .pl        (fwb_pl)
);
wire [2:0]  trc_x_ev = {fwb_ev, hl_fb_promo_w, hl_rj_w};
wire [77:0] trc_x_pl = {fwb_pl,
                        {hl_nxt_sptm_w[24:0], 1'b1},
                        {hl_nxt_sptm_w[24:0], hl_rj_ok_w}};
nav_trace nav_trace_inst (
    .clk         (clk_sys),
    .rst_n       (reset_n),
    .io_enable   (ext_bus[34]),
    .io_strobe   (ext_bus[33]),
    .io_din      (ext_bus[31:16]),
    .drive       (trc_drive),
    .dout        (trc_dout),
    .tick        (stc_div == 9'd299),    // the STC's own 90 kHz tick (clk_sys/300)
    .stc         (av_stc),
    .gprm_we     (trc_gprm_we),
    .gprm_a      (trc_gprm_a),
    .gprm_d      (trc_gprm_d),
    .joy_rise    (joy_eff[24:0] & ~joy_prev[24:0]),
    .kbd_joy     (kbd_joy),
    .ps2_key     (ps2_key),
    .btn_act     (hl_btn_cmd_valid),
    .btn_sel     (hl_btn_sel),
    .btn_ns      (hl_btn_ns),
    .cell_cmd    (vm_cell_cmd_w),
    .cell_cmdnr  (cur_cell_cmdnr_w),
    .hli_arm     (hli_arm_w),
    .h_sptm      (hl_sptm_w),
    .btns_armed  (hl_btns_armed),
    .cur_cell    (cur_cell),
    .cur_vts     (cur_vts),
    .cur_pgcn    (cur_pgcn_rd),
    .menu_active (menu_active),
    .flush       ({soft_flush, mount_flush, seek_flush, aud_resync, aud_flush, load_flush}),
    .aud_low     (aud_ring_low),
    .aud_frames  (aud_frames_avail),
    .pause       (pause_q),
    .still       (still_active),
    .video_live  (video_live_s2),
    .x_ev        (trc_x_ev),
    .x_pl        (trc_x_pl)
);

// =========================================================================
// NAV-pack DSI capture (Phase-7 nav foundation, dvd/nav_dsi.sv). Parses each
// VOBU's presentation<->sector data (cell-elapsed time, VOBU sector, seek
// tables, angle offsets) that seeking (Phase 8) and multi-angle (Phase 9)
// will consume. This phase surfaces the CELL-ELAPSED time on the overlay
// (staged: whole-title running time = prefix-sum, a follow-up). Control-path
// only - not the congested display hotspot.
// =========================================================================
wire [31:0] dsi_c_eltm;         // BCD dvd_time: {hh, mm, ss, ff|rate}
wire [7:0]  dsi_c_idn;
wire [15:0] dsi_vob_idn;
// "near chapter start" for prev-chapter: cell-elapsed <= 4 s (hh=mm=00, ss BCD<=04).
// {hh,mm,ss} = dsi_c_eltm[31:8]; BCD 0..4 s = 24'h000000..24'h000004.
assign chap_at_start = (dsi_c_eltm[31:8] <= 24'h000004);
wire [31:0] dsi_nv_pck_lbn, dsi_vobu_ea, dsi_next_vobu, dsi_prev_vobu;
wire [31:0] dsi_1stref_ea, dsi_prev_video;   // the VM snapshot's position (vm_snap)
wire        dsi_commit;

nav_dsi nav_dsi_inst (
    .clk        (clk_sys),
    .rst_n      (pipe_rst_n),            // a load/seek/jump clears nav state
    .dsi_byte   (ps_dsi_byte),
    .dsi_valid  (ps_dsi_valid),
    .dsi_frame_start (ps_dsi_frame_start),
    .dsi_nv_pck_lbn (dsi_nv_pck_lbn),
    .dsi_vobu_ea    (dsi_vobu_ea),
    .dsi_1stref_ea  (dsi_1stref_ea),
    .dsi_vob_idn    (dsi_vob_idn),
    .dsi_c_idn      (dsi_c_idn),
    .dsi_c_eltm     (dsi_c_eltm),
    .dsi_next_vobu  (dsi_next_vobu),
    .dsi_prev_vobu  (dsi_prev_vobu),
    .dsi_next_video (),
    .dsi_prev_video (dsi_prev_video),
    .dsi_commit     (dsi_commit),
    // seek/angle table read port -> Phase-8 time scrub (fwda/bwda[9] = +/-10 s)
    .tbl_raddr  (dsi_tbl_raddr),
    .tbl_rdata  (dsi_tbl_rdata)
);

// =========================================================================
// VM STATE SNAPSHOT (dvd/vm_snap.sv; docs/nav_engine.md "State snapshot"). The HPS
// asks over EXT_BUS 0x7D; dvd_vm's microcode streams the VM's whole state here the
// next time it is at rest, and the playhead's position is latched with it. Save
// states step 2: read-only, it changes nothing the VM does (run_vm_ab.sh). Placed
// below nav_dsi, whose fields it latches. Gated by tools/check_vm_snap_wiring.py.
// =========================================================================
// The OSD's Save State rows -> one-cycle edges. Main holds an `R` bit for many
// clk_sys cycles, so an edge is what turns a press into ONE request.
reg ss_save_q, ss_load_q;
always @(posedge clk_sys or negedge reset_n) begin
    if (!reset_n) begin ss_save_q <= 1'b0; ss_load_q <= 1'b0; end
    else begin ss_save_q <= status[55]; ss_load_q <= status[56]; end
end
wire ss_save_edge = status[55] & ~ss_save_q;
wire ss_load_edge = status[56] & ~ss_load_q;

vm_snap vm_snap_inst (
    .clk          (clk_sys),
    .rst_n        (reset_n),
    .tick         (tick10),
    .io_enable    (ext_bus[34]),
    .io_strobe    (ext_bus[33]),
    .io_din       (ext_bus[31:16]),
    .drive        (snap_drive),
    .dout         (snap_dout),
    .snap_req     (vm_snap_req),
    .snap_we      (vm_snap_we),
    .snap_d       (vm_snap_d),
    .snap_done    (vm_snap_done),
    .snap_fmt     (vm_snap_fmt),
    .restore_req  (vm_rst_req),
    .rst_ra       (vm_rst_ra),
    .rst_q        (vm_rst_q),
    .rst_done     (vm_rst_done),
    .pos_clr      (load_flush),
    .pos_commit   (dsi_commit),
    .nv_pck_lbn   (dsi_nv_pck_lbn),
    .first_ref_ea (dsi_1stref_ea),
    .prev_video   (dsi_prev_video),
    .c_eltm       (dsi_c_eltm),
    .vob_idn      (dsi_vob_idn),
    .c_idn        (dsi_c_idn),
    .eltm         (whole_eltm_w),       // the HUD clock, at the demux front
    .vobu_sptm    (hl_vobu_sptm_w),     // ...that VOBU's start PTS
    .stc          (av_stc),             // ...and the displayed picture's PTS
    .ui_save      (ss_save_edge),       // the OSD's "Save to Slot"
    .ui_load      (ss_load_edge),       // the OSD's "Load Slot"
    .ui_slot      (status[59:57]),      // the Slot row (8 slots)
    .ui_auto      (status[60]),         // ...and its ninth value, Autosave (bit 60: never allocated)
    .vm_en        (menus_on),           // = dvd_vm's enable
    .pgc_loaded   (pgc_loaded),
    .video_live   (video_live_s2),
    .menu_active  (menu_active),
    .hl_armed_in  (hl_btns_armed),      // buttons armed at the snapshot: a load lands at the cell start
    .mount        (start_streaming),
    .rst_seek_pulse (rst_seek_pulse),
    .rst_seek_secs  (rst_seek_secs),
    .rst_seek_rbn   (rst_seek_rbn),
    .hli_arm        (hli_arm_w),        // the landing's HLI ends keep_sel
    .keep_sel       (ss_keep_sel)       // -> nav_pci: the restored button beats fosl
);

// ★ NEW CELL for spu_decode's menu re-send guard (2026-09-18, Harry Potter
// Interactive's Player Mode highlight). The guard orders units by PTS; a disc whose
// cells each RESTART their PTS (every Player Mode cell starts at 0.333 s) had the
// graphic-carrying cell's unit skipped as a "re-send" of the previous cell's empty
// one. The NAV pack leads its VOBU, so its DSI commits before that VOBU's subpicture
// bytes reach spu_decode -- the pulse is in DELIVERY order, which a reader-side cell
// pulse (up to 16 KB of cache ahead) would not be. A replayed cell keeps its ids, so a
// looping menu (Matrix's dummy/overlay pair) is untouched. docs/subpicture.md.
reg [23:0] dsi_cell_id_q;
reg        sp_new_cell_r;
always @(posedge clk_sys) begin
    sp_new_cell_r <= 1'b0;
    if (!pipe_rst_n)
        dsi_cell_id_q <= 24'd0;
    else if (dsi_commit) begin
        if ({dsi_vob_idn, dsi_c_idn} != dsi_cell_id_q) sp_new_cell_r <= 1'b1;
        dsi_cell_id_q <= {dsi_vob_idn, dsi_c_idn};
    end
end
assign sp_new_cell = sp_new_cell_r;

wire [31:0] pgc_playback_time_w;    // PGC total time from dvd_iso_reader (BCD, HUD total)

// rect hit vs the live raster position, registered to align with sp_q_idx
// (both then lag core_h/v_pos by one clk_sys = the same 1-px shift the
// subtitle already tolerates). core_v_pos is the absolute frame line in
// CRT-480i too, so the same compare serves both modes.
// ★ The previous cell's highlight must not recolour the NEW cell's subpicture: that
// unit loads at the parse front, a VBUF depth before the display reaches its cell,
// while the old HLI is still armed. Harry Potter Player Mode's intro HLI is one
// full-screen button, so it lit BOTH wands until the new HLI arrived.
// dvd/hl_mask.sv; gate bench/dvd/run_spu_newcell.sh.
wire hl_mask_w;
hl_mask hl_mask_inst (
    .clk            (clk_sys),
    .rst_n          (pipe_rst_n),
    .new_cell       (sp_new_cell),
    .newcell_load (sp_newcell_load),
    .hli_arm        (hli_arm_w),
    .mask           (hl_mask_w)
);
reg hl_hit_q;
always @(posedge clk_sys)
    // video_live gate: after a jump the highlight must not float over the
    // black/stale frame while the new menu video is still decoding (it
    // re-arms on every load_flush and sets on the first displayed frame).
    hl_hit_q <= hl_on_w && video_live_s2 && ~hl_mask_w &&
                (ov_qx >= {2'b00, hl_x1}) && (ov_qx <= {2'b00, hl_x2}) &&
                (ov_qy >= {2'b00, hl_y1}) && (ov_qy <= {2'b00, hl_y2});

// Which colour + contrast each subpicture pixel is drawn with (sp_q_idx-aligned,
// combinational). A LIVE coli replaces every class inside the rect -- contrast 0 makes
// the class transparent there, which is how the Scooby-Doo 2 museum cuts the lit
// exhibit out of its full-screen dimming. An ALL-ZERO coli is a pure hotspot and keeps
// the subpicture pixel (T2's root menu, HW-confirmed PR fj#83). When the highlight owns
// a pixel it drives subpic_blend.ov_force so a background-class (idx 0) highlight can
// blend. Gate: bench/dvd/run_flashlight.sh.
wire        hl2_hit_q;
wire [31:0] hl_coli_w;
cd_trig cd_trig_inst (                    // a VCD's Auto Pause: which picture has the bit
    .clk       (clk_sys),
    .rst_n     (pipe_rst_n),
    .trig      (rd_trig_w & ~trick_hold),
    .pts       (ps_vid_pts[23:11]),
    .pts_valid (ps_vid_pts_valid),
    .mark      (trig_mark)
);
cd_hl2 cd_hl2_inst (                      // an SVCD subtitle's second highlighted area
    .clk (clk_sys), .en (hl_on_w && video_live_s2 && raw_mode_w && !vcd_menu),
    .w_x (fw_out_flat[831:800]), .w_y (fw_out_flat[863:832]), .w_coli (fw_out_flat[895:864]),
    .qx (ov_qx), .qy (ov_qy), .coli1 (hl_coli), .hit (hl2_hit_q), .coli (hl_coli_w)
);
hl_compose hl_compose_inst (
    .idx      (sp_q_idx),
    .col0(sp_col0), .col1(sp_col1), .col2(sp_col2), .col3(sp_col3),
    .a0(sp_a0),     .a1(sp_a1),     .a2(sp_a2),     .a3(sp_a3),
    .hl_hit   (hl_hit_q | hl2_hit_q),
    .coli     (hl_coli_w),
    .spu_col  (sp_spu_col),
    .spu_alpha(sp_spu_alpha),
    .hl_col   (hl_ci),
    .hl_alpha (hl_a),
    .recolour (hl_use)
);

// =========================================================================
// Phase 11 — TRANSPORT HUD (dvd/ov_draw.sv, dvd/fw/hud.h): release-visible playback
// status (transport icon, timecode, CH n/N) rendered as a text plane + glyph
// ROM, composited through the SAME subpic_blend instance below (priority mux
// in the register stage — no second blend, no new DSP). The HUD pixel output
// is already registered inside the module (a 3-stage pipeline that is a pure
// function of core_h_pos/core_v_pos — interlace-safe; see hud_frame_tb).
// HUD_QX_ADJ=5 pre-compensates the pipeline + the sp_*_q register below
// (progressive raster; CRT-480i's 13.5 MHz pacing halves the effective px
// lead — a ~2 px HUD shift, imperceptible; HW-calibrate like SP_QX_ADJ).
// Suppressed while a menu is up (the HLI highlight layer owns the screen).
wire        hud_on_w;
wire [7:0]  hud_r_w, hud_g_w, hud_b_w;
wire [3:0]  hud_alpha_w;
// Whole-title elapsed = the reader's per-cell start-time prefix sum (BCD,
// step 6) + nav_dsi's cell-relative c_eltm — one combinational BCD dvd_time
// add (rate-aware frame carry). Falls back to the bare cell-relative time
// when no cell list is loaded (linear .VOB fallback). Known Phase-7
// characteristic: c_eltm is parse-front-timed, so the readout leads the
// picture by the VBUF depth (~1 s). (whole_eltm_w is declared beside nav_pci.)
// ★ ONE VOBU'S PAIR (2026-11-24, trick play on a physical drive): cur_cell_start is
// READER-timed (the cell it streams now) and dsi_c_eltm DEMUX-timed (the last NAV
// pack parsed). At a cell crossing the reader moves first, so for the time it takes
// the new cell's first NAV pack to reach the demux the clock read new-start + old-
// elapsed: about a whole cell AHEAD, then back. Trick play made it visible (one
// VOBU per 250 ms, a drive seek before each new cell: +94 s for ~0.2 s on TFA).
// So the pair is latched together at dsi_commit (scalars and table complete, see
// nav_dsi's staleness contract). Before the first NAV pack after a flush there is
// no pair: the start follows the reader live and c_eltm is nav_dsi's reset 0, as
// before. gated by tools/check_trick_wiring.py.
// ★ TRICK PLAY'S EXIT KEEPS THE LAST PAIR (2026-11-27, HDMI capture: 8:48 -> 7:48 ->
// 9:18). The exit seek's flush drops the pair, and until the landing's first NAV pack the
// reader-live fallback read the landing cell's start + 0. hud_keep, set by trick play's
// tail and cleared by the next NAV pack, holds the last pair through that gap (the
// landing is the VOBU on screen, so its time is the one already shown). The pair's data
// registers therefore carry no pipe reset; only hud_pair_v does.
reg [31:0] hud_cs_l, hud_eltm_l;
reg        hud_pair_v, hud_keep;
always @(posedge clk_sys or negedge pipe_rst_n) begin
    if (!pipe_rst_n)     hud_pair_v <= 1'b0;
    else if (dsi_commit) hud_pair_v <= 1'b1;
end
always @(posedge clk_sys) begin
    if (dsi_commit) begin hud_cs_l <= cur_cell_start_w; hud_eltm_l <= dsi_c_eltm; end
end
always @(posedge clk_sys or negedge reset_n) begin
    if (!reset_n)        hud_keep <= 1'b0;
    else if (dsi_commit) hud_keep <= 1'b0;
    else if (trick_tail) hud_keep <= 1'b1;
end
wire hud_use_l = hud_pair_v | hud_keep;
bcd_time_add hud_time_add (
    .a   (hud_use_l ? hud_cs_l   : cur_cell_start_w),
    .b   (hud_use_l ? hud_eltm_l : dsi_c_eltm),
    .sum (whole_eltm_w)
);
// SEEK-PREVIEW CLOCK -- dvd/seek_time.sv. The HUD clock used to sit frozen at
// the position you left while the seek bar's cursor travelled: a held FF/REW
// stops the governor (so dsi_c_eltm coasts then stops and cell_i cannot move),
// and a chapter burst does not seek at all until its debounce closes. seek_bar
// already gives the CURSOR a preview; this gives the number one, from the same
// maps, so the two can never disagree.
// Ported to the player firmware (dvd/fw/seek.h, docs/firmware_model.md 4b "Fifth
// module"); dvd/seek_time.sv stays as the bench oracle. What is left in logic is
// the chapter arm's tables: the reader's program-map and cell-start streams arrive
// at parse speed, so they land in dvd/seek_map.sv and the firmware reads them
// through a window (OUT_SMAP_ADDR -> IN_SMAP), as it reads nav_dsi's table. The
// answers come back on OUT_SEEK_PREV, written after the D-pad strobe so the
// time-seek latch below still takes a fired gesture's preview.
wire [16:0] seek_prev_secs_w;
wire        seek_prev_ok_w;
wire [23:0] smap_rdata;
wire  [7:0] smap_pm_n, smap_cell_n, smap_raddr;
seek_map seek_map_inst (
    .clk        (clk_sys),
    .rst_n      (reset_n),
    .pm_we      (vm_pm_we),
    .pm_waddr   (vm_pm_waddr),
    .pm_wdata   (vm_pm_wdata),
    .cellf_we   (cellf_we_w),
    .cellf_idx  (cellf_idx_w),
    .cellf_secs (cellf_secs_w),
    .raddr      (smap_raddr),
    .rdata      (smap_rdata),
    .pm_n       (smap_pm_n),
    .cell_n     (smap_cell_n),
    .ovr        (smap_ovr)
);

// THE PLAYER FIRMWARE (docs/firmware_model.md): a soft CPU (dvd/fw_cpu_sys.sv,
// VexRiscv RV32IM, the image in a 16 KiB TCM's power-up contents = dvd/fw/tcm.mif)
// behind a register block (dvd/fw_io.sv). Phase 2 moves the transport layer into it:
//   * the seconds->BCD converter every transport clock shares (was dvd/secs_bcd.sv);
//     slot 2 shows the held scrub's time target while it is valid, chosen inside the
//     firmware, else lin_rate's preview;
//   * the linear-stream rate and clock (was dvd/lin_rate.sv): the video PTS is an
//     event that latches the reader position in its own cycle (ev_dat), and mount,
//     flush and the 1 Hz tick are stamped events, so the firmware takes them in the
//     order they happened (dvd/fw/linrate.h);
//   * hold-to-seek (was dvd/scrub_ctrl.sv): its inputs are the scrub_* wires by the
//     old instance site, its edges are stamped by fw_io (cap_in), and jmp_fire is an
//     event latched by fw_io (ev_pulse).
// The retired modules stay in the tree as bench oracles (run_fw_xform.sh,
// run_fw_scrub.sh, run_fw_linrate.sh). Every OUT word is one full-word store and the PULSE strobes are
// written last, so the seek path sees scrub_seek_rbn and scrub_tgt_secs already
// updated when scrub_seek_pulse fires. Outputs lag their inputs by up to one main-loop
// pass (~100 us), against consumers that work in frames.
// The slot map is dvd/fw/io.h. ⚠ Keep the two in step: tools/check_fw_io_wiring.py
// reads this block against io.h.
// ★ Never silent: an access outside fw_io's map sets fw_io_err (sticky until the
// reset), which telemetry word 26 [5] carries.
reg  [1:0] fw_rst_q = 2'b11;                    // reset_n is not clk_sys-synchronous
always @(posedge clk_sys) fw_rst_q <= {fw_rst_q[0], ~reset_n};
wire       fw_rst = fw_rst_q[1];
wire [31:0] fw_io_addr, fw_io_wdata, fw_io_rdata;
wire  [3:0] fw_io_sel;
wire        fw_io_we, fw_io_stb, fw_io_ack;   // fw_io_err: declared by ovs_bad (telemetry)
wire [895:0] fw_out_flat;                 // NOUT * 32 (tools/check_fw_io_wiring.py [map])
// lin_rate's position inputs. ★ On an audio CD the CLOCK is TRACK-relative -- a CD
// player counts within the track -- and so is the seek bar (per-track since
// 2026-09-10): lin_rate's MEASUREMENT is bypassed in cdda mode (the fixed-rate arm),
// so shifting its position inputs cannot corrupt the rate estimate. The seek preview
// converts the bar's own cursor target, so the clock and the cursor can never
// disagree about where a gesture is heading.
//   The firmware forms these itself (player.c read_lin_in) from IN_TOC_LIN, IN_T_LAST,
// IN_PREV_RBN (bar_tgt_rbn_w, raw) and the track bounds it publishes, gated by
// TOC_H_NAV and its echoed generation exactly as toc_store gates cur_start/cur_end.
// Only EV_DAT 2 still needs the relative position IN HARDWARE: it is latched in the
// PTS's own cycle, with the bounds live in that cycle (fw_io's stamped-event rule).
wire [31:0] lin_pos_blk  = toc_nav_on ? (lin_blk_w - cdda_cur_start_w) : lin_blk_w;

// D-PAD FIXED-TIME SEEK: was dvd/dpad_seek.sv, now the player firmware's dvd/fw/dpad.h
// (the module is the bench oracle, bench/dvd/run_fw_dpad.sh). Its inputs are these
// wires, unchanged: the press edges, the cancel and the DSI commit are fw_io events,
// the levels are IN_SCR_FLAGS bits, the DSI scalars and the table's one read port are
// IN slots and OUT_DSI_ADDR. Its outputs come back as the same dpad_* wires (OUT_DPAD*,
// PULSE_DPAD_*), so the jmp mux, the HUD, seek_time and the time-seek latch are as
// they were.
// ★ `en` was read in exactly ONE place inside dpad_seek (seek_ok), so the O[45] gate is
// applied to the D-PAD EDGES instead. That is what lets the keyboard's Fast Fwd/Rewind
// keys in unconditionally: O[45] exists solely to stop the D-PAD fighting a game disc
// that wants directional input, and a dedicated Fast Fwd key has no such conflict.
// Keyboard/remote Fast Fwd + Rewind ride the COALESCING fixed-time path rather than the
// hold-to-scrub: a tap-repeating IR remote turns a held button into ~9 complete seek
// gestures a second, and a swallowed release freezes the picture. Here the same burst
// builds ONE jump. (dvd/kbd_map.sv header carries the measurements.)
wire dpad_rt_ev  = (dpad_seek_en & rt_edge) | kbd_ff_jump  | pad_ff_jump;   // Fast Fwd = +10 s (a TAP)
wire dpad_lf_ev  = (dpad_seek_en & lf_edge) | kbd_rew_jump | pad_rew_jump;  // Rewind   = -10 s (a TAP)
wire dpad_up_ev  = dpad_seek_en & up_edge;
wire dpad_dn_ev  = dpad_seek_en & dn_edge;
// No late surprise jumps: a VM/reader jump or a chapter skip drops the gesture (a mount
// is EV_MOUNT, a held scrub the firmware's own want, both inside the firmware).
wire dpad_cancel_ev = jump_ack | chap_pulse;
// The gesture is offered in a title (or a linear file with a rate) with no menu
// buttons armed: scrub_in_title && !menu_nav (IN_SCR_FLAGS [0] and [1]).
// ★ dsi_busy: a DSI packet is being parsed, from its first byte to its commit (or a
// flush, which resets nav_dsi). nav_dsi rewrites dsi_nv_pck_lbn at byte 7 and the
// table at 0xEE..0x18D, so inside that span a base and a table entry can belong to
// different VOBUs; the firmware trusts a resolve only if this is low once it is done.
reg  dsi_busy;
always @(posedge clk_sys or negedge reset_n)
    if (!reset_n)                      dsi_busy <= 1'b0;
    else if (load_flush || dsi_commit) dsi_busy <= 1'b0;
    else if (ps_dsi_valid && ps_dsi_frame_start) dsi_busy <= 1'b1;

// The popup's LEVELS, in hud.h's hud_lvt order (IN_HUD_LV [5:0]): unsupported audio, unplayable
// image, CSS, a disc of nothing but protected recordings, drive busy, stage-1 stop. |hud_lv is
// OVG_WARN, which wakes the overlays.
wire [5:0] hud_lv      = {aud_unsupported, img_unplayable, css_scrambled,
                          prot_n != 7'd0 && iso_mode_w, drive_busy_w, stopped_w & stop_kept_w};
wire       hud_chap_ev = (chnext_edge | chprev_edge) && (cell_ready || toc_nav_on) && !menu_active;
wire [5:0] hud_sub_cnt = sp_tbl_ok ? ({1'b0, subp_last_decl} + 6'd1) : subp_ntracks_w;

wire        logo_base;                        // the idle logo may show (its section, below)
reg         logo_tt = 1'b0;                   // flips at each refresh while it may
wire [31:0] logo_hdr, logo_hdr_col;           // boot.rom's header as received (dvd/logo_draw.sv)

fw_cpu_sys #(.FW_HEX("dvd/fw/player.hex")) fw_cpu_inst (
    .clk      (clk_sys),
    .reset    (fw_rst | xm_cpu_hold),     // held until the XMEM image is in DDR3
    .io_addr  (fw_io_addr),
    .io_wdata (fw_io_wdata),
    .io_sel   (fw_io_sel),
    .io_we    (fw_io_we),
    .io_stb   (fw_io_stb),
    .io_ack   (fw_io_ack),
    .io_rdata (fw_io_rdata),
    .irq      (32'd0),
    .ro_err   (fw_ro_err),                // -> fw_fault
    .x_stb    (xm_stb),
    .x_we     (xm_we),
    .x_addr   (xm_addr),
    .x_wdata  (xm_wdata),
    .x_sel    (xm_sel),
    .x_ack    (xm_ack),
    .x_data   (xm_data)
);

// The CPU's watchdog: OUT_SEC0's store, once a main-loop pass, is the kick (docs/firmware_model.md 4r).
fw_guard fw_guard_inst (
    .clk         (clk_sys),
    .tick        (tick10),
    .hold        (xm_cpu_hold),
    .rst         (fw_rst),
    .kick        (fw_io_stb & fw_io_we & fw_io_ack & (fw_io_addr == 32'h3000_0100)),
    .mounted     (start_streaming),
    .ejected     (img_ejected),
    .no_remount  (cdda_toc_valid_w & toc_main_w & ~toc_kind_w[0]),   // CD-DA, a VCD without tables: the Main's
    .core_rst    (fwg_rst),
    .remount     (fwg_remount),
    .bitten      (fwg_bitten)
);

fw_io #(.NIN(39), .NOUT(28), .NEV(32), .NPULSE(16), .NCAP(2), .NEVS(4), .NDAT(3), .RW_EN(1)) fw_io_inst (
    .clk      (clk_sys),
    .rst      (fw_rst),
    .io_addr  (fw_io_addr),
    .io_wdata (fw_io_wdata),
    .io_sel   (fw_io_sel),
    .io_we    (fw_io_we),
    .io_stb   (fw_io_stb),
    .io_ack   (fw_io_ack),
    .io_rdata (fw_io_rdata),
    // IN[38..0] (io.h, highest slot first)
    .in_flat  ({ps_sp_pts[31:0],                                 // 38 IN_SUB_PTS
                cd_sub_in,                                                // 37 IN_SUB
                av_stc[23:11], ps_strm_seen, menus_on, vcd_seq, vcd_key, // 36 IN_VCD
                logo_hdr_col,                                    // 35 IN_LOGO_COL
                logo_hdr,                                        // 34 IN_LOGO
                5'd0, hud_sub_cnt, sp_sel, attr_s_lang_w,        // 33 IN_HUD_SUB
                1'b0, angle_count, cur_angle,                    // 32 IN_HUD_AUD
                audio_ntracks_w, aud_log, attr_a_lang_w,
                4'd0, pgc_playback_time_w[27:8],                 // 31 IN_HUD_TOT
                vm_link_fail_pgcn,
                8'd0, rdr_play_vtsn,                             // 30 IN_HUD_NUM
                hud_dbg ? cur_vts : burst_nr,
                hud_dbg ? cur_pgcn_rd[7:0] : hud_cur_ch,
                9'd0, prot_n, 2'd0, dpad_hold, lin_mode_w,       // 29 IN_HUD_LV
                toc_vr, toc_nav_on && (toc_kind_w != 2'd1),
                sub_on_eff, aspct_evt_analog_w, aspct_evt_val_w,
                hud_lv,
                dsi_nv_pck_lbn,                                  // 28 IN_TRK_CUR
                trick_nav_w,                                     // 27 IN_TRK_NAV
                11'd0, trig_mark,                                // 26 IN_TRICK (and the auto pause marks)
                trick_edge_w, trick_allowed,
                trick_held_rew, trick_held_ff,
                24'd0, hud_nr_ch,                                // 25 IN_OV
                lin_blk_w,                                       // 24 IN_TOC_LIN
                15'd0, toc_rdata_w[48:32],                       // 23 IN_TOC_HI
                toc_rdata_w[31:0],                               // 22 IN_TOC_LO
                toc_total_w,                                     // 21 IN_TOC_TOT
                5'd0, toc_txt_gen, toc_txt_v, toc_nav_w, chap_mag, chap_dir, toc_gen_w,  // 20 IN_TOC_HDR
                cdda_toc_valid_w, toc_n_ent_w,
                8'd0, smap_rdata,                                // 19 IN_SMAP
                dsi_tbl_rdata,                                   // 18 IN_DSI_TBL
                dsi_prev_vobu,                                   // 17 IN_DSI_PREV
                dsi_next_vobu,                                   // 16 IN_DSI_NEXT
                dsi_vobu_ea,                                     // 15 IN_DSI_EA
                scrub_jump_off,                                  // 14 IN_JUMP_OFF
                scrub_jump_base,                                 // 13 IN_JUMP_BASE
                10'd0, bar_active_w, cdda_fs_w, cdda_mode_w,     // 12 IN_LIN_CTL
                raw_mode_w, lin_mode_w, toc_blk10_w,
                16'd0, scrub_title_secs,                         // 11 IN_T_SECS
                cell_ready ? whole_eltm_w : dsi_c_eltm,          // 10 IN_LIVE_BCD
                scrub_title_end_rbn,                             //  9 IN_T_END
                scrub_title_start_rbn,                           //  8 IN_T_START
                scrub_title_last_rbn,                            //  7 IN_T_LAST
                scrub_title_first_rbn,                           //  6 IN_T_FIRST
                scrub_cur_rbn,                                   //  5 IN_CUR_RBN
                24'd0, vbuf_empty, aud_drained_w,                //  4 IN_SCR_FLAGS
                dsi_busy, scrub_jump_dir, lin_seek_ok_w,
                scrub_tm_title, menu_nav, scrub_in_title,
                smap_cell_n, smap_pm_n, 7'd0,                    //  3 IN_CHAP
                chap_disp_act & ~toc_nav_on, hud_cur_ch,
                bar_tgt_rbn_w,                                   //  2 IN_PREV_RBN (raw)
                cdda_mode_w, !step_paused, hud_dbg, |hud_lv,     //  1 IN_OV_GEO: OVG_CDDA, SEED, DBG, WARN,
                cdda_mode_w | toc_nav_on, trick_active,          //    OVG_NOTICK, OVG_TRICK,
                pause_q, (menus_on && menu_active) | vcd_menu,                //    OVG_PAUSE, OVG_MENU,
                logo_tt, ov_ah[10:0],                            //    OVG_TICK, the box's height,
                logo_base, ov_aw[10:0],                          //    OVG_LOGO, its width
                31'd0, xm_xok}),                                 //  0 IN_SYS: [0] the XMEM image verified
    .out_flat (fw_out_flat),
    // EV_NUDGE, EV_LOAD, EV_PERSIST, EV_DISP, EV_ABPOP, EV_ASP, EV_SKPOP, EV_VTS, EV_TTL, EV_PROT, EV_CHAP, EV_ANG, EV_SUB,
    // EV_AUD, EV_LINK, EV_PGC, EV_SHOW, EV_TRK_BRK, EV_AB_CXL, EV_AB, EV_TOC_SKIP, EV_DN, EV_UP, EV_LF, EV_RT, EV_CANCEL, EV_DSI,
    // EV_JUMP, EV_SEC, EV_FLUSH, EV_MOUNT, EV_PTS (the last four stamped). ⚠ rst is
    // reset_n's, and a flush restarts only lin_rate's measurement WINDOW: on pipe_rst_n the
    // estimate would be wiped by the very seek it enabled.
    .ev_pulse ({angle_edge && !media_seen,
                start_streaming, cdda_rise, display_edge, ab_evt_w, aspct_evt_w, dpad_pend_evt, vts_evt_r,
                toc_rec_chg && toc_vr, prot_evt_r, hud_chap_ev, angle_edge && (angle_count != 4'd0),
                sub_edge, audio_edge, vm_link_fail,
                pgc_loaded, hud_user_evt, trick_brk_ev, ab_cxl_ev, ab_edge, toc_skip_ev, dpad_dn_ev, dpad_up_ev, dpad_lf_ev, dpad_rt_ev, dpad_cancel_ev, dsi_commit,
                jmp_fire, sec_tick, load_flush, start_streaming, ps_vid_pts_valid}),
    .ev_dat   ({lin_pos_blk, 31'd0, ps_vid_pts}),                // EV_DAT 2, 1, 0
    .pulse_out(fw_pulse),                                        // PULSE_*
    .cap_in   ({scrub_want_bwd, scrub_want_fwd}),                // CAP_BWD, CAP_FWD
    .io_err   (fw_io_err),
    // the reader window (0x2000_0000..0x2000_3FFF) -> dvd_iso_reader_inst's parse jobs
    .rw_stb   (fw_rw_stb),
    .rw_we    (fw_rw_we),
    .rw_addr  (fw_rw_addr),
    .rw_wdata (fw_rw_wdata),
    .rw_ack   (fw_rw_ack),
    .rw_rdata (fw_rw_rdata),
    // the VM window (0x2000_4000..0x2000_7FFF) -> dvd_vm_inst; address and data shared
    .vw_stb   (fw_vw_stb),
    .vw_ack   (fw_vw_ack),
    .vw_rdata (fw_vw_rdata),
    // the HLI window (0x2000_8000..0x2000_BFFF) -> nav_pci_inst; shared likewise
    .hw_stb   (fw_hw_stb),
    .hw_ack   (fw_hw_ack),
    .hw_rdata (fw_hw_rdata),
    // the overlay window (0x2000_C000..0x2000_C1FF, write only) -> ov_draw_inst
    .ov_we    (fw_ov_we)
);
// OUT[3..0] (io.h OUT_SEC3..0), the four clocks, have no reader in the core: the status line
// that showed them is the firmware's own. The benches read them; synthesis drops the words.
// OUT[7..4] and PULSE: the scrub
assign scrub_seek_rbn   = fw_out_flat[159:128];                  // OUT_SEEK_RBN
assign bar_base_rbn_w   = fw_out_flat[191:160];                  // OUT_BAR_BASE
assign bar_tgt_rbn_w    = fw_out_flat[223:192];                  // OUT_BAR_TGT
assign scrub_tgt_secs   = fw_out_flat[240:224];                  // OUT_SCRUB [16:0]
assign bar_active_w     = fw_out_flat[242];                      //           [18]
assign scrub_seek_pulse = fw_pulse[0];                           // PULSE_SEEK
assign scrub_tm_req     = fw_pulse[1];                           // PULSE_SEEK_TM
// OUT[9..8]: lin_rate. blk10 is the blocks-per-10 s step dpad_seek needs to seek a
// flat .mpg/.VOB by time (issue #39); the clock is the one the HUD shows in every
// linear mode. Raw VCD/SVCD and CD-DA use their fixed geometry, a DVD-VR recording
// or flat file the Main's exact rate (toc_blk10_w), else the PTS measurement.
assign lin_blk10_w      = fw_out_flat[279:256];                  // OUT_LIN [23:0]
assign lin_blk10_ok_w   = fw_out_flat[280];                      //         [24]
assign lin_total_secs_w = fw_out_flat[304:288];                  // OUT_LIN_TOT [16:0]
// OUT[13..10] and PULSE[5:3]: the D-pad seek, as the wires dpad_seek drove
assign dpad_pend        = fw_out_flat[320];                      // OUT_DPAD [0]
assign dpad_pend_dir    = fw_out_flat[321];                      //          [1]
assign dpad_jump_dir    = fw_out_flat[334];                      //          [14]
assign dpad_jump_base   = fw_out_flat[383:352];                  // OUT_DPAD_BASE
assign dpad_jump_off    = fw_out_flat[415:384];                  // OUT_DPAD_OFF
assign dsi_tbl_raddr    = fw_out_flat[421:416];                  // OUT_DSI_ADDR [5:0]
// OUT[15..14]: the seek preview (seek_time's prev_secs/prev_ok) and seek_map's window
assign seek_prev_secs_w = fw_out_flat[464:448];                  // OUT_SEEK_PREV [16:0]
assign seek_prev_ok_w   = fw_out_flat[465];                      //               [17]
assign smap_raddr       = fw_out_flat[487:480];                  // OUT_SMAP_ADDR [7:0]
assign dpad_jump_fire   = fw_pulse[3];                           // PULSE_DPAD_FIRE
assign dpad_pend_evt    = fw_pulse[4];                           // PULSE_DPAD_EVT
assign dpad_pend_fail   = fw_pulse[5];                           // PULSE_DPAD_FAIL
// OUT[19..16] and PULSE[7:6]: the track table's walk (dvd/fw/toc.h), into toc_store's
// output stage (its window address, the generation echo, the sticky error)
assign toc_fw_start     = fw_out_flat[543:512];                  // OUT_TOC_START
assign toc_fw_end       = fw_out_flat[575:544];                  // OUT_TOC_END
assign toc_fw_trk       = fw_out_flat[607:576];                  // OUT_TOC_TRK
assign toc_raddr        = fw_out_flat[617:608];                  // OUT_TOC_ADDR [9:0]
assign toc_echo         = fw_out_flat[623:620];                  //              [15:12]
assign toc_err          = fw_out_flat[624];                      //              [16]
assign toc_fw_fire      = fw_pulse[6];                           // PULSE_TOC_FIRE
assign toc_fw_fire_end  = fw_pulse[7];                           // PULSE_TOC_FIRE_END
// OUT[21..20] and PULSE[11:8]: trick play (dvd/fw/trick.h).
assign trick_tier       = fw_out_flat[641:640];                  // OUT_TRICK [1:0]
assign trick_rev        = fw_out_flat[642];                      //           [2]
assign trick_need_rel   = fw_out_flat[643];                      //           [3]
assign trick_entries_w  = fw_out_flat[671:656];                  //           [31:16]
assign trick_seek_rbn   = fw_out_flat[703:672];                  // OUT_TRK_RBN
assign vcd_vid_sid      = fw_out_flat[705:704];                  // OUT_VCD [1:0]
assign vcd_aud1         = fw_out_flat[707] & raw_mode_w;         //         [3]
assign vcd_sub_on       = fw_out_flat[710] & raw_mode_w;         //         [6]
assign vcd_skind        = fw_out_flat[713:711];                  //         [9:7]
assign vcd_ch           = fw_out_flat[709:708] & {2{raw_mode_w}}; //         [5:4]
assign vcd_menu         = fw_out_flat[706] & raw_mode_w;         //         [2] (a level: it must not outlive the disc)
assign vcd_pause_w      = fw_out_flat[714] & raw_mode_w;         //         [10]
assign vcd_trick_w      = fw_out_flat[715] & raw_mode_w;         //         [11]
wire   trick_enter_p    = fw_pulse[8];                           // PULSE_TRK_ENTER
wire   trick_exit_p     = fw_pulse[9];                           // PULSE_TRK_EXIT
assign trick_go         = fw_pulse[10];                          // PULSE_TRK_GO
wire   trick_tail_end   = fw_pulse[11];                          // PULSE_TRK_TAILEND
assign ab_jump_fire     = fw_pulse[12];                          // PULSE_AB_FIRE
assign ab_evt_w         = fw_pulse[13];                          // PULSE_AB_EVT
assign hud_aud_step_w   = fw_pulse[14];                          // PULSE_AUD_STEP
assign hud_sub_step_w   = fw_pulse[15];                          // PULSE_SUB_STEP
// ★ trick_active and trick_tail are flops the firmware's strobes set and clear, so they
// change in the cycle of the seek strobe, as trick_ctrl's registers did (an OUT bit would
// change a few cycles before it): the reader sees trick_en and the seek together, and
// trick_hold = active | tail never dips at the exit. The tail ends at the reader's
// seek_ack in the cycle trick_ctrl ended it (a pass later would run the ES filter, the
// audio drop and the cadence over the landing); TAIL_MAX, two seconds, is the firmware's.
// tools/check_trick_wiring.py reads these lines.
reg    trick_act_q, trick_tail_q;
assign trick_active     = (trick_act_q | trick_enter_p) & ~trick_exit_p;
assign trick_tail       = trick_exit_p | (trick_tail_q & ~trick_enter_p);
always @(posedge clk_sys or negedge reset_n)
    if (!reset_n) begin
        trick_act_q  <= 1'b0;
        trick_tail_q <= 1'b0;
    end else begin
        trick_act_q  <= trick_active;
        trick_tail_q <= trick_tail & ~seek_ack & ~trick_tail_end;
    end
assign trick_seek_pulse = trick_enter_p | trick_exit_p;
// The gesture is trick play's: active, or exited and waiting for the release. need_rel
// goes out before the exit strobe, so owns does not dip between them (fw_trick_tb [seam]).
assign trick_owns       = trick_active | trick_need_rel;

// LINEAR-MODE RATE + CLOCK: was dvd/lin_rate.sv, now the player firmware's
// dvd/fw/linrate.h (the fw_io instance above; the module is the bench oracle).

// A D-pad gesture is answered by seek_time in EITHER mode (its delta arm needs
// no map, and nothing else can answer before the gesture resolves to a target);
// everything else comes from whichever module owns the position->time map.
// ★ Issue #127: a fired D-pad gesture seeks to a TIME (the reader resolves it
// through the disc's time map), so its preview must stay that time -- through the
// bar's linger -- rather than become an interpolation of the sector scrub_ctrl
// resolved. dpad_tm_* pairs the time with the ONE seek pulse the gesture causes. The
// firmware takes the jump a pass after dpad_jump_fire (it is an event) and answers it
// with PULSE_JUMP_ACK, in the same store as the seek pulse it causes, if any; the
// window closes on that ack, so a jump the firmware refuses cannot lend its time to a
// later, unrelated seek. ⚠ It used to close two clocks after the fire, which was
// scrub_ctrl's latency: with the scrub in the firmware that window had always expired
// by the seek, and every D-pad gesture took its sector fallback (found while porting
// dpad_seek; tools/check_tmap_seek_wiring.py now requires the ack).
// Only a DVD title in the title domain: a linear file keeps its sector seek.
always @(posedge clk_sys or negedge reset_n) begin
    if (!reset_n) begin
        dpad_tm_v <= 1'b0; dpad_tm_s <= 17'd0;
        dpad_hold <= 1'b0; dpad_bar_seen <= 1'b0;
    end else begin
        if (dpad_jump_fire && !cdda_jump_fire && !ab_jump_fire) begin
            dpad_tm_v     <= cell_ready && !menu_active && seek_prev_ok_w;
            dpad_tm_s     <= seek_prev_secs_w;
            dpad_hold     <= seek_prev_ok_w;
            dpad_bar_seen <= 1'b0;
        end else begin
            if (fw_jump_ack || scrub_seek_pulse) dpad_tm_v <= 1'b0;
            if (dpad_hold) begin
                if (bar_active_w)       dpad_bar_seen <= 1'b1;
                else if (dpad_bar_seen) dpad_hold     <= 1'b0;   // the linger is over
                if (hold_freeze || chap_disp_act || dpad_pend) dpad_hold <= 1'b0;
            end
        end
    end
end
// Overscan (docs/overscan.md): the HUD, seek bar and idle logo are boxed into the shrunk
// picture by translating their coordinates (they compare positions only; a negative one
// wraps past every box). With Overscan off these are exactly the old nets.
wire [11:0] ov_hx = ovs_ok_h ? (ov_h_gen - ovs_padl) : ov_h_gen;
wire [11:0] ov_vy = ovs_ok_v ? (core_v_pos - ovs_top) : zoom_on ? (core_v_pos - zoom_top) : core_v_pos;   // Zoom: into the rows it shows
wire [11:0] ov_aw = ovs_ok_h ? ovs_hcon : act_w_eff;
wire [11:0] ov_ah = ovs_ok_v ? ovs_hpic : zoom_on ? zoom_hpic : act_h_eff;
// Phase 11 — STATUS LINE + POPUPS: dvd/ov_draw.sv draws them (below), the player firmware
// (dvd/fw/hud.h, docs/firmware_model.md 7d) decides them. dvd/transport_hud.sv did both and is
// the bench oracle (bench/dvd/run_fw_hud.sh); its header and hud.h's carry the rules. What the
// firmware does not already own reaches it as IN_HUD_*, the OVG_* bits and the popup events:
//   - the clock (hud_clock): a gesture's preview outranks the linear clock, which outranks
//     IN_LIVE_BCD. The previews and the linear clock are the firmware's own; dpad_hold (above)
//     is HLV_HOLD;
//   - the popups show the EFFECTIVE selection (aud_log / sp_sel / sub_on_eff, the selectors that
//     drive the reader's attr_* languages): the first press is a query and must answer truthfully
//     even when a menu's SetSTN owns the track. Raw presses in; the "change" half comes back as
//     PULSE_AUD_STEP / PULSE_SUB_STEP (show-first);
//   - the subtitle count is the highest DECLARED stream + 1 when there is a PGC table (the IFO
//     count is a claim, see subp_declared), else the stream count;
//   - n/N under hud_dbg (O[2]) is the reader's {PGCN, VTS}, so the boot path is readable on
//     screen; on an audio CD or a VCD span it is the track (TR), on a DVD-VR disc the recording
//     (TT), with TITLE n/N popping up as each begins;
//   - stop: stage 1 only (stage 2 is the bare logo).

// Phase 11 — SEEK BAR: dvd/ov_draw.sv draws it, the player firmware (dvd/fw/ov.h,
// docs/firmware_model.md 7c) decides it: the columns of the fill and the cursor, the chapter
// notches, when it is up. dvd/seek_bar.sv did both and is the bench oracle
// (bench/dvd/run_fw_ov.sh). What it shows, with the inputs it takes:
//   - a held scrub (OUT_BAR_*, the firmware's own): the fill is the playhead at the hold's
//     start, the amber cursor the accumulating target;
//   - the live playhead (IN_CUR_RBN) with the chapter notches, on a pause and for 2.5 s after
//     hud_user_evt (EV_SHOW); the pause's latch is the SAME one the status line follows
//     (hud.h pshow), so the two cannot disagree about one pause;
//   - for the whole session of a WAV / CD-DA (no picture: the bar is the playback screen, shown
//     and hidden WITH the status line) and of a trick-play gesture (maintainer, 2026-11-24:
//     "why is there no progress bar when scrubbing?");
//   - on a track table the CURRENT TRACK's span (user decision 2026-09-10), and never the
//     notches or the chapter cursor (OVG_NOTICK): a DVD played earlier would otherwise leave
//     ITS notches on this bar (docs/cdda.md "No notches");
//   - a chapter burst's projected chapter as the cursor (IN_CHAP), while "CH n/N" counts.
// Its box follows the overscan picture (ov_aw / ov_ah), as the HUD's does.
wire        bar_on_w;
wire [7:0]  bar_r_w, bar_g_w, bar_b_w;
wire [3:0]  bar_alpha_w;
ov_draw #(.BAR_QX_ADJ(4), .HUD_QX_ADJ(5)) ov_draw_inst (
    .clk        (clk_sys),
    .rst_n      (reset_n),
    .h_pos      (ov_hx),
    .v_pos      (ov_vy),
    .short_h    (act_h_eff <= 12'd288 ? ov_ah : 12'd0),   // a VCD: half the lines, the same shape
    .we         (fw_ov_we),
    .waddr      (fw_rw_addr[9:2]),
    .wdata      (fw_rw_wdata),
    .pal_idx    (sp_sel_col),
    .pal_rgb    ({pal_r, pal_g, pal_b}),
    .bar_on     (bar_on_w),
    .bar_rgb    ({bar_r_w, bar_g_w, bar_b_w}),
    .bar_alpha  (bar_alpha_w),
    .hud_on     (hud_on_w),
    .hud_rgb    ({hud_r_w, hud_g_w, hud_b_w}),
    .hud_alpha  (hud_alpha_w)
);

// ---------------------------------------------------------------------------
// IDLE LOGO (launch-feedback, 2026-08-26): bouncing logo while no disc is
// mounted -- see dvd/logo_draw.sv (the bitmap and the pixels), dvd/fw/logo.h (the motion and
// the colours) + docs/idle_screen.md. Priority-muxed into
// the SAME register stage below (no new blend); alpha is a constant 15 there
// (opaque passthrough). User bitmap = /media/fat/games/DVD/boot.rom (ioctl
// index 0, the framework's zero-CONF_STR boot.rom convention -- the ioctl_*
// wires were previously entirely unused).
//
// Visibility: every term is belt-and-braces on top of !media_seen (nothing
// can be on screen before a mount), but each covers a real path --
// video_live_s2/img_streaming catch the OSD-Reset-while-mounted case
// (reset_n clears media_seen but the HPS does not re-pulse img_mounted);
// img_unplayable yields to the UNSUPPORTED IMAGE popup; a download to
// index 0 hides a half-rewritten bank (only that one: an audio CD's names arrive on 249
// mid-play, and the logo must not blink for them); the firmware's LG_DLY (~1.2 s from the reset, dvd/fw/logo.h)
// kills the flash of the DEFAULT logo between core load and Main's boot.rom push. ⚠ HW round 3: do NOT gate on OSD_STATUS -- the
// framework OSD covers only part of the screen and the logo bouncing
// BEHIND the file browser is the intended (and README-promised) look; the
// original OSD gate made the logo vanish the moment the startup popup
// opened.

// DVD-remote screensaver AND Stop: both sit OUTSIDE the !media_seen group on
// purpose. A paused or stopped title still has live video and a mounted image,
// so a term ANDed inside that group could never assert. The remaining guards
// still apply (an unplayable image, a download in flight and the boot delay all
// outrank it).
// ★ STOP SHOWS THE IDLE LOGO, which is what a set-top player does when it stops
// -- it spins down and puts its own screen up.
// ★ CD-DA/WAV playback has no video either, so its screen is the bouncing idle
// logo, unconditionally. (Audio visualizers were built and then DROPPED
// 2026-09-22, by user decision -- the logo is the only visual now, and Angle
// does nothing at all on a CD.)
// ⚠ THE CD ARM IS GATED ON media_seen, and that is a FIX, not a tidy-up
// (2026-09-12, user report "ejecting the disc does not soft reset the core"):
// cdda_mode was cleared only by `start`, which issue #48 gates on a non-zero
// img_size, and an EJECT arrives as a ZERO-SIZE mount -- so the bit survived the
// removal, this expression kept taking its CD branch, and the screen stayed up
// while Main's eject reset looked inert.
// The reader now clears the bit on rst_n as well; this gate is the SECOND lock,
// so a stale mode can never strand the display on its own.
wire cd_screen = cdda_mode_w && media_seen;
wire logo_hold = saver_on_w || stopped_w;
assign logo_base = (logo_hold || cd_screen ||
                 (!media_seen && !video_live_s2 && !img_streaming)) &&
                !img_unplayable && !(ioctl_download && ioctl_index == 16'd0);
// The firmware's refresh tick (IN_OV_GEO's OVG_TICK): it flips at each refresh, but only while
// the logo may show, so a hidden logo costs the CPU nothing.
always @(posedge clk_sys)
    if (!reset_n) logo_tt <= 1'b0;             // as the firmware starts from
    else if (av_refresh_tick && logo_base) logo_tt <= ~logo_tt;


wire       logo_on_w;
wire [7:0] logo_r_w, logo_g_w, logo_b_w;
logo_draw #(.LOGO_QX_LEAD(12'd12)) logo_draw_inst (
    .clk            (clk_sys),
    .rst_n          (reset_n),
    .h_pos          (ov_hx),
    .v_pos          (ov_vy),
    .vis            (logo_base),
    .we             (fw_ov_we),
    .waddr          (fw_rw_addr[8:2]),
    .wdata          (fw_rw_wdata),
    .ioctl_download (ioctl_download),
    .ioctl_wr       (ioctl_wr),
    .ioctl_addr     (ioctl_addr),
    .ioctl_dout     (ioctl_dout),
    .ioctl_index    (ioctl_index),
    .hdr            (logo_hdr),
    .hdr_col        (logo_hdr_col),
    .logo_on        (logo_on_w),
    .logo_rgb       ({logo_r_w, logo_g_w, logo_b_w})
);


// Pipeline the palette RGB + alpha + on/idx one clk_sys stage before the combinational
// blend, so the blend stays a flat mux (no colour-space math) in the output hotspot.
// The subtitle already tolerates a 1-px right shift (see below); this adds one more px,
// imperceptible, and keeps VIDEO/sync/DE timing byte-identical.
// Phase 11: the HUD priority-muxes over the subtitle/HLI INTO this existing
// register (fill/outline/backing are pre-resolved RGB+alpha; force bypasses
// the idx0 transparency key) — the only display-hotspot change.
reg  [7:0] sp_r_q, sp_g_q, sp_b_q;
reg  [3:0] sp_alpha_q;
reg  [1:0] sp_idx_q;
reg        sp_on_q;
reg        sp_force_q;
// The idle logo joins as a fourth layer below the bar (it is mutually
// exclusive with all of them by its !media_seen gate -- the ordering is
// belt-and-braces so any future gate leak keeps warnings on top). Its
// alpha is a constant 15 (weight 16 = exact passthrough in subpic_blend)
// and it MUST assert force: sp_idx_q carries the subpicture's index, which
// is 0 when idle, and without force the idx-0 transparency key would erase
// the logo.
// DVD-remote screensaver: while it owns the screen the HUD and the seek bar are
// suppressed. A static status line burning into a phosphor is precisely what the
// screensaver exists to prevent, and logo_on_w sits BELOW both in this chain --
// so without these gates the logo would bounce around underneath a pinned HUD.
//
// ★ A FULL STOP (the second press) suppresses them too. The two stages have to
// be told apart on screen, and the distinction the user asked for is not two
// different captions: stage 1 says "STOP" because a resume is waiting, and
// stage 2 shows the bare logo "as if you had done a soft reset" -- no messages
// at all. So the readout is the presence or absence of any overlay, which is
// also why transport_hud no longer has a "STOP FROM START" string.
wire stop_full = stopped_w & ~stop_kept_w;      // stage 2: position forgotten
wire hud_on_e  = hud_on_w & ~saver_on_w & ~stop_full;
// Show-first Audio/Subtitle: a popup under these masks is not on screen, so a
// press there must not step the track (it would change it blind).
assign hud_hidden_w = saver_on_w | stop_full;
wire bar_on_e  = bar_on_w & ~saver_on_w & ~stop_full;
// THE PICTURE IS BLACK while Stop or the screensaver owns the screen. Consumed
// TWICE: as the subpic_blend INPUT further down (see the comment there for why the
// blend input and not the vga_*_q mux), and as the gate on the two terms below.
// Declared HERE because the register stage reads it well before the instance.
wire pic_blank = stopped_w | saver_on_w;
// ★★ ...AND EVERYTHING DERIVED FROM THE PICTURE GOES WITH IT. A gate on the picture
// is not a gate on what is drawn OVER the picture, and that is exactly how this
// shipped: the subpicture layer -- a subtitle, or a disc-menu button highlight, which
// is a RECOLOUR of subpicture pixels -- is picture CONTENT, not player chrome, and
// ungated it composited over the blanked black frame and simply stayed there.
// ⚠ A MENU HIGHLIGHT NEVER EXPIRES ON ITS OWN. spu_decode's `visible` is
// `enable && c_valid && (menu_mode || window)` (spu_decode.sv:287) -- menu_mode
// BYPASSES the STC show/hide window -- so q_inside holds for as long as the menu is
// up. Pause on a menu, let the saver arm, and the highlight burns in for the whole
// screensaver, which is the one thing the screensaver exists to prevent. On Stop it
// is worse: a stop is indefinite, and with Screensaver=Off it never ends.
// ⚠ The gate is pic_blank, NOT saver_on_w -- the two are not the same coverage and
// Stop leaks identically. hud_on_e/bar_on_e use ~stop_full (stage 2 only) because
// stage 1 deliberately KEEPS the "STOP" caption: the presence of a caption IS the
// stage readout. The subpicture has no stage-readout job, so that reasoning does not
// transfer to it. An ordinary pause is untouched -- pause_q is not in pic_blank, so a
// paused title keeps its picture and its subtitle.
// ⚠⚠ GATED AT THE REGISTER STAGE ONLY, and the base sp_q_inside / hl_use wires are
// left alone ON PURPOSE: the release-visible O[2] diagnostics read them directly
// (sp_seen -> dbg_blk3, hl_use_q -> hlvis_seen -> dbg_blk8, below). Those answer
// "did the subpicture/recolour FIRE?", not "was it DISPLAYED?" -- gating them would
// make a screensaving board read RED and send the next debugger after a phantom.
// That is the same mistake blk8 was already fixed for once (2026-08-17, see below).
// ⚠ sp_sel_col (the pgc_palette ADDRESS) stays ungated too: with sp_on_e low the
// palette colour cannot reach the pins, so a gate there changes no pixel while adding
// a term to a BRAM address path in the display hotspot -- and creating a second,
// subtly different definition of "the highlight is active" for the next reader to
// pick the wrong one of. Likewise sp_r/g/b_q: unobservable with ov_on low.
// ⛔ logo_on_w is NOT gated. It IS the screensaver.
// Gates: tools/check_saver_overlay_wiring.py, bench/dvd/run_screensaver.sh --red.
// Detail: docs/screensaver.md (the layer table).
wire sp_on_e   = sp_q_inside & ~pic_blank;
wire hl_use_e  = hl_use      & ~pic_blank;
always @(posedge clk_sys) begin
    sp_r_q     <= hud_on_e ? hud_r_w     : bar_on_e ? bar_r_w     : logo_on_w ? logo_r_w : pal_r;
    sp_g_q     <= hud_on_e ? hud_g_w     : bar_on_e ? bar_g_w     : logo_on_w ? logo_g_w : pal_g;
    sp_b_q     <= hud_on_e ? hud_b_w     : bar_on_e ? bar_b_w     : logo_on_w ? logo_b_w : pal_b;
    sp_alpha_q <= hud_on_e ? hud_alpha_w : bar_on_e ? bar_alpha_w : logo_on_w ? 4'd15
                           : (hl_use_e ? hl_a : sp_spu_alpha); // HLI contrast for a recoloured pixel
    sp_idx_q   <= sp_q_idx;
    sp_on_q    <= hud_on_e | bar_on_e | logo_on_w | sp_on_e | (hl_use_e & vcd_menu);   // a VCD's box has no subpicture under it
    sp_force_q <= hud_on_e | bar_on_e | logo_on_w | hl_use_e; // + logo: bypass the idx0 key
end

// Alpha-composite the subtitle over the decoded video, COMBINATIONALLY, right before
// the existing registered output stage (no added pipeline stage). spu_decode's q_idx /
// q_inside are registered (1 clk_sys after q_x=core_h_pos), so blending them against the
// live core_r shifts the subtitle 1 pixel right vs the video — imperceptible, and it lets
// the VIDEO/sync/DE output timing stay byte-identical to the proven pre-subpicture core
// (only the RGB value now passes through this small blend before the SAME output reg; the
// reg->pin hop that the 2026-06-28 column-dots fix shortened is unchanged).
wire [7:0] sub_r, sub_g, sub_b;
// DVD-remote: Stop and the screensaver blank the PICTURE, not the composited
// output. Blanking here (the blend INPUT) rather than at the vga_*_q mux -- where
// sw_blank lives -- is deliberate: sw_blank sits before sub_r and so takes out the
// HUD and idle logo too, but Stop must still show "STOP" and the screensaver IS
// the idle logo. So the picture goes black underneath and the CHROME survives.
// ⚠ The SUBPICTURE does not: it is picture content, and pic_blank gates it at the
// register stage above (sp_on_e / hl_use_e) so a menu highlight cannot burn in.
// pic_blank is declared up there because the register stage reads it first.
subpic_blend subpic_blend_inst (
    .in_r(pic_blank ? 8'd0 : core_r),
    .in_g(pic_blank ? 8'd0 : core_g),
    .in_b(pic_blank ? 8'd0 : core_b),
    .ov_on(sp_on_q), .ov_idx(sp_idx_q),
    .ov_r(sp_r_q), .ov_g(sp_g_q), .ov_b(sp_b_q),
    .ov_alpha(sp_alpha_q),
    .ov_force(sp_force_q),
    .out_r(sub_r), .out_g(sub_g), .out_b(sub_b)
);

// =========================================================================
// MENU HIGHLIGHT DIAGNOSTIC (toggle O[2] "Debug Overlay" — inert in the release
// build otherwise). After several rounds where T2's deep-menu highlights never
// appear, this separates a nav_pci PROMOTION failure from a RENDER failure.
// With O[2] On and menus active it draws, on top of the picture:
//   - top-left block #1 (x 8..23):  GREEN = nav_pci armed (hl_btns_armed), RED = not.
//   - top-left block #2 (x 28..43): GREEN = video_live_s2, RED = not.
//   - top-left block #3 (x 48..63): GREEN = a subpicture was decoded+shown this
//     frame (sp_q_inside seen), RED = none. The highlight recolours the subpicture
//     (subpic_blend.ov_on = sp_q_inside), so RED here = nothing to recolour.
//   - top-left block #4 (x 68..83): GREEN = SPU bytes reached spu_decode since the
//     last load/flush (STICKY — a menu SPU is one-shot). block4 GREEN + block3 RED =
//     SPU arrives but spu_decode won't commit/show; block4 RED = ps_demux filtered it.
//   - MAGENTA 1-px border around the selected button rect (bypasses video_live +
//     coli + subpicture): its PRESENCE = armed, its POSITION = the rect coords.
// Registered => hotspot-safe; zero effect with O[2] Off.
wire        dbg_hl_en = status[2] && menus_on;
wire        dbg_blk1  = (ov_h_gen >= 12'd8)  && (ov_h_gen < 12'd24) &&
                        (core_v_pos >= 12'd8)  && (core_v_pos < 12'd24);
wire        dbg_blk2  = (ov_h_gen >= 12'd28) && (ov_h_gen < 12'd44) &&
                        (core_v_pos >= 12'd8)  && (core_v_pos < 12'd24);
wire        dbg_blk3  = (ov_h_gen >= 12'd48) && (ov_h_gen < 12'd64) &&
                        (core_v_pos >= 12'd8)  && (core_v_pos < 12'd24);
// block 4: SPU bytes reached spu_decode this frame (ps_demux routed the substream).
// GREEN + block3 RED = SPU arrives but spu_decode won't commit/show (decode/PTS);
// RED = ps_demux filtered it out (sp_track) or it isn't in the stream.
wire        dbg_blk4  = (ov_h_gen >= 12'd68) && (ov_h_gen < 12'd84) &&
                        (core_v_pos >= 12'd8)  && (core_v_pos < 12'd24);
// VBUF-LAG DIAGNOSIS (docs/dvd_menu_refinements.md §5) — second row + a bar.
//   blk5 (v30..46, x8..24)  = vbuf_deep: GREEN = the fast-drain threshold tripped
//                             (menu_ff engaged), RED = VBUF below 0x40 (menu_ff never
//                             fired -> that's why fast-drain did nothing; lower the thr).
//   blk6 (v30..46, x28..44) = still_active: GREEN = reader parked on a menu still,
//                             RED = not parked (still streaming / stuck upstream).
//   VBUF BAR (v50..58, x8..8+fill): width == core_vbuf_fill (0xFF = full ~2 MB). Past
//     ~x72 (0x40) vbuf_deep should be set. HIGH bar at the blank frame => cell 0 IS
//     buffered but not displayed (pickup/decode issue); LOW => cell 0 never reached the
//     VBUF (keep_vbuf LinkPGCN junction dropped it).
wire        dbg_blk5  = (ov_h_gen >= 12'd8)  && (ov_h_gen < 12'd24) &&
                        (core_v_pos >= 12'd30) && (core_v_pos < 12'd46);
wire        dbg_blk6  = (ov_h_gen >= 12'd28) && (ov_h_gen < 12'd44) &&
                        (core_v_pos >= 12'd30) && (core_v_pos < 12'd46);
// §7 return-highlight probes (2nd row): blk7 = hl_on_w (nav_pci armed AND fetched -
// the render gate needs BOTH; block1 green + blk7 RED => the FETCH isn't completing).
// blk8 = a highlight RECOLOUR pixel fired this frame (hl_use = inside the rect, class
// 1/2, coli alpha != 0 — NOT sp_force_q, which the HUD/seek bar also drive):
// blk7 GREEN + blk8 RED => armed+fetched but no
// class-1/2 subpicture pixel is landing in the button rect on the displayed frame
// (the keep_vbuf display/parse skew), NOT a promotion/fetch fault.
wire        dbg_blk7  = (ov_h_gen >= 12'd48) && (ov_h_gen < 12'd64) &&
                        (core_v_pos >= 12'd30) && (core_v_pos < 12'd46);
wire        dbg_blk8  = (ov_h_gen >= 12'd68) && (ov_h_gen < 12'd84) &&
                        (core_v_pos >= 12'd30) && (core_v_pos < 12'd46);
wire        dbg_vbar  = (core_v_pos >= 12'd50) && (core_v_pos < 12'd58) &&
                        (ov_h_gen >= 12'd8)  && (ov_h_gen < (12'd8 + {4'd0, vbuf_fill_s1}));
// RASTER-TRIGGER ROW (single-raster analog, 2026-09-03; the RGBS/YPbPr "shake every
// second" field reports). Third row, v 62..78, shown whenever O[2] is On AND the
// fields raster is up (Interlaced) — menus or not — so a reporter on a CRT can read
// it. GREEN = the event has FIRED since the diagnostic was switched on (or since the
// last load/seek flush); RED = quiet. Every one of these is a raster-restart trigger
// found in the code (none of them should fire during steady playback):
//   blk9  (x  8.. 24) decoder WATCHDOG expiry (re-phased the raster pre-fix)
//   blk10 (x 28.. 44) il_switch (Video Output mode change / analog_want edge)
//   blk11 (x 48.. 64) pal_eff changed (modeline walk re-fired)
//   blk12 (x 68.. 84) vertical_size read 0 = a decoder soft reset / lost header
//   blk13 (x 88..104) Main re-wrote the cfg word AFTER its first write (OSD leave,
//                     video_mode_adjust, [video=] section re-parse — informational)
wire        dbg_r3_en = status[2] && interlaced_eff;
wire        dbg_blk9  = (ov_h_gen >= 12'd8)  && (ov_h_gen < 12'd24) &&
                        (core_v_pos >= 12'd62) && (core_v_pos < 12'd78);
wire        dbg_blk10 = (ov_h_gen >= 12'd28) && (ov_h_gen < 12'd44) &&
                        (core_v_pos >= 12'd62) && (core_v_pos < 12'd78);
wire        dbg_blk11 = (ov_h_gen >= 12'd48) && (ov_h_gen < 12'd64) &&
                        (core_v_pos >= 12'd62) && (core_v_pos < 12'd78);
wire        dbg_blk12 = (ov_h_gen >= 12'd68) && (ov_h_gen < 12'd84) &&
                        (core_v_pos >= 12'd62) && (core_v_pos < 12'd78);
wire        dbg_blk13 = (ov_h_gen >= 12'd88) && (ov_h_gen < 12'd104) &&
                        (core_v_pos >= 12'd62) && (core_v_pos < 12'd78);
// clk_dec events -> toggles (one flip per event), 2-FF synced, edge-detected in clk_sys
reg         wd_rst_q, wd_tgl, vs0_q, vs0_tgl;
always @(posedge clk_dec) begin
    wd_rst_q <= watchdog_rst;
    if (wd_rst_q && !watchdog_rst) wd_tgl <= ~wd_tgl;            // active-LOW pulse = expiry
    vs0_q    <= (core_vertical_size == 14'd0);
    if (!vs0_q && (core_vertical_size == 14'd0)) vs0_tgl <= ~vs0_tgl;
end
reg  [2:0]  wd_tgl_s, vs0_tgl_s;
reg         pal_eff_q, cfg_seen_q;
reg         dbg_r3_en_q;
reg         wd_seen_l, ils_seen_l, pal_seen_l, vs0_seen_l, cfg_seen_l;
always @(posedge clk_sys) begin
    wd_tgl_s    <= {wd_tgl_s[1:0],  wd_tgl};
    vs0_tgl_s   <= {vs0_tgl_s[1:0], vs0_tgl};
    pal_eff_q   <= pal_eff;
    cfg_seen_q  <= cfg_seen;
    dbg_r3_en_q <= dbg_r3_en;
    if (!pipe_rst_n || (dbg_r3_en && !dbg_r3_en_q)) begin       // clear: flush, or O[2] turned on
        wd_seen_l <= 1'b0; ils_seen_l <= 1'b0; pal_seen_l <= 1'b0; vs0_seen_l <= 1'b0; cfg_seen_l <= 1'b0;
    end else begin
        if (wd_tgl_s[2] ^ wd_tgl_s[1])   wd_seen_l  <= 1'b1;
        if (il_switch)                   ils_seen_l <= 1'b1;
        if (pal_eff ^ pal_eff_q)         pal_seen_l <= 1'b1;
        if (vs0_tgl_s[2] ^ vs0_tgl_s[1]) vs0_seen_l <= 1'b1;
        if (cfg_wr && cfg_seen_q)        cfg_seen_l <= 1'b1;    // a RE-write, not the first
    end
end
// STICKY since the last flush (a menu SPU is sent ONCE then the reader parks, so a
// per-frame latch reads red in steady state even if the SPU was routed — that was
// misleading last round). Cleared on pipe_rst_n (load/seek/jump), set on any SPU byte.
reg         spb_seen_l;
always @(posedge clk_sys) begin
    if (!pipe_rst_n)      spb_seen_l <= 1'b0;
    else if (ps_sp_valid) spb_seen_l <= 1'b1;
end
wire        dbg_rectb =
    ((ov_qx == {2'b00,hl_x1} || ov_qx == {2'b00,hl_x2}) &&
      ov_qy >= {2'b00,hl_y1} && ov_qy <= {2'b00,hl_y2}) ||
    ((ov_qy == {2'b00,hl_y1} || ov_qy == {2'b00,hl_y2}) &&
      ov_qx >= {2'b00,hl_x1} && ov_qx <= {2'b00,hl_x2});
// sticky "a subpicture pixel was inside this frame" (reset at each vsync)
reg         sp_seen, sp_seen_l;
always @(posedge clk_sys) begin
    if (~core_vs_prev_sys & core_v_sync) begin sp_seen_l <= sp_seen; sp_seen <= 1'b0; end
    else if (sp_q_inside)                sp_seen <= 1'b1;
end
// §7 blk8 sticky: a highlight RECOLOUR pixel fired this frame (hl_use = inside the
// button rect AND coli alpha != 0). GREEN = the recolour ran. NOTE: watches hl_use
// ONLY — NOT sp_force_q, which also carries the HUD and seek-bar terms (see below).
// DVD-FORK FIX (2026-08-17, sweep Pass 2): this probe used to watch sp_force_q,
// which is `hud_on_w | bar_on_w | hl_use` — so it read GREEN whenever the transport
// HUD or the seek bar drew ANY pixel, regardless of the highlight. That made blk8
// useless for the question it exists to answer ("did the highlight recolour fire?"):
// a HUD auto-popup alone turned it green. Watch the registered hl_use term ONLY.
reg         hlvis_seen, hlvis_seen_l, hl_use_q;
always @(posedge clk_sys) hl_use_q <= hl_use;
always @(posedge clk_sys) begin
    if (~core_vs_prev_sys & core_v_sync) begin hlvis_seen_l <= hlvis_seen; hlvis_seen <= 1'b0; end
    else if (hl_use_q)                   hlvis_seen <= 1'b1;
end
reg  [7:0]  dbg_r_q, dbg_g_q, dbg_b_q;
reg         dbg_px_q;
always @(posedge clk_sys) begin
    dbg_px_q <= (dbg_hl_en && (dbg_blk1 || dbg_blk2 || dbg_blk3 || dbg_blk4 ||
                               dbg_blk5 || dbg_blk6 || dbg_blk7 || dbg_blk8 || dbg_vbar ||
                               (hl_btns_armed && dbg_rectb)))
             || (dbg_r3_en && (dbg_blk9 || dbg_blk10 || dbg_blk11 || dbg_blk12 || dbg_blk13));
    if (dbg_blk1) begin
        dbg_r_q <= hl_btns_armed ? 8'h00 : 8'hFF;
        dbg_g_q <= hl_btns_armed ? 8'hFF : 8'h00; dbg_b_q <= 8'h00;
    end else if (dbg_blk2) begin
        dbg_r_q <= video_live_s2 ? 8'h00 : 8'hFF;
        dbg_g_q <= video_live_s2 ? 8'hFF : 8'h00; dbg_b_q <= 8'h00;
    end else if (dbg_blk3) begin
        dbg_r_q <= sp_seen_l ? 8'h00 : 8'hFF;
        dbg_g_q <= sp_seen_l ? 8'hFF : 8'h00; dbg_b_q <= 8'h00;
    end else if (dbg_blk4) begin
        dbg_r_q <= spb_seen_l ? 8'h00 : 8'hFF;
        dbg_g_q <= spb_seen_l ? 8'hFF : 8'h00; dbg_b_q <= 8'h00;
    end else if (dbg_blk5) begin                                 // vbuf_deep (menu_ff engaged)
        dbg_r_q <= vbuf_deep ? 8'h00 : 8'hFF;
        dbg_g_q <= vbuf_deep ? 8'hFF : 8'h00; dbg_b_q <= 8'h00;
    end else if (dbg_blk6) begin                                 // still_active (reader parked)
        dbg_r_q <= still_active ? 8'h00 : 8'hFF;
        dbg_g_q <= still_active ? 8'hFF : 8'h00; dbg_b_q <= 8'h00;
    end else if (dbg_blk7) begin                                 // hl_on_w = armed AND fetched
        dbg_r_q <= hl_on_w ? 8'h00 : 8'hFF;
        dbg_g_q <= hl_on_w ? 8'hFF : 8'h00; dbg_b_q <= 8'h00;
    end else if (dbg_blk8) begin                                 // recolour fired this frame
        dbg_r_q <= hlvis_seen_l ? 8'h00 : 8'hFF;
        dbg_g_q <= hlvis_seen_l ? 8'hFF : 8'h00; dbg_b_q <= 8'h00;
    end else if (dbg_blk9) begin                                 // raster row: watchdog expired
        dbg_r_q <= wd_seen_l ? 8'h00 : 8'hFF;
        dbg_g_q <= wd_seen_l ? 8'hFF : 8'h00; dbg_b_q <= 8'h00;
    end else if (dbg_blk10) begin                                // raster row: il_switch fired
        dbg_r_q <= ils_seen_l ? 8'h00 : 8'hFF;
        dbg_g_q <= ils_seen_l ? 8'hFF : 8'h00; dbg_b_q <= 8'h00;
    end else if (dbg_blk11) begin                                // raster row: pal_eff changed
        dbg_r_q <= pal_seen_l ? 8'h00 : 8'hFF;
        dbg_g_q <= pal_seen_l ? 8'hFF : 8'h00; dbg_b_q <= 8'h00;
    end else if (dbg_blk12) begin                                // raster row: vertical_size hit 0
        dbg_r_q <= vs0_seen_l ? 8'h00 : 8'hFF;
        dbg_g_q <= vs0_seen_l ? 8'hFF : 8'h00; dbg_b_q <= 8'h00;
    end else if (dbg_blk13) begin                                // raster row: cfg re-written
        dbg_r_q <= cfg_seen_l ? 8'h00 : 8'hFF;
        dbg_g_q <= cfg_seen_l ? 8'hFF : 8'h00; dbg_b_q <= 8'h00;
    end else if (dbg_vbar) begin                                 // VBUF occupancy bar (cyan)
        dbg_r_q <= 8'h00; dbg_g_q <= 8'hFF; dbg_b_q <= 8'hFF;
    end else begin
        dbg_r_q <= 8'hFF; dbg_g_q <= 8'h00; dbg_b_q <= 8'hFF;   // magenta rect border
    end
end

// =========================================================================
// DVD-FORK (line-21 closed captions, single-raster analog 2026-09-03): the EIA-608
// inserter rides the MAIN raster's vertical blanking interval (it used to live
// inside the deleted dvd/re_interlace.sv second raster). The coordinate glue is
// dvd/cc_vbi.sv (line 21 / field derivations documented there) so that
// bench/dvd/cc_e2e_tb.sv drives exactly this wiring. Gated on the fields raster
// being up (interlaced_eff), P1O[14] Line-21 CC, and NTSC. load_flush is the same
// event that resets ps_demux and re-anchors av_sync on a load / seek / menu jump,
// so the caption backlog is dropped with everything else. P1O[44] CC Test Line
// paints the waveform on visible line 20 (the diagnostic that cracked the field
// mapping on HW).
// ⚠ sys_top's VGA scanlines stage must NOT zero the data outside DE (it did, stock:
//   `de_emu ? data : 0`) — that gate silently killed this waveform once already on
//   the VGA2 path. The output stage below blanks everything outside DE itself
//   except the caption level, so dropping the framework gate changes nothing else.
// =========================================================================
wire [7:0]  cc_level;
wire        cc_on;
cc_vbi cc_vbi_inst (
    .clk            (clk_sys),
    .rst_n          (reset_n),
    .dec_clk        (clk_dec),
    .dec_pair_valid (core_cc_valid),
    .dec_pair       (core_cc_pair),
    .dec_pair_field (core_cc_field),
    // THE STC IS A CLOCK: captions drain on display pickups, not raster fields
    .dec_credit_valid (core_cc_credit_valid),
    .dec_credit       (core_cc_credit),
    // DVD-FORK (native 240p): OFF on the progressive raster. cc_vbi is hardcoded against
    // the interlaced v_pos packing (line 261 via v_pos[11:1], field via v_pos[0]) and
    // line 21 is a FIELD-1 service; SIF/VCD content carries no line-21 captions anyway.
    // It is naturally inert there (v_pos[11:1]==261 needs v_pos>=522, unreachable on a
    // 262-line raster) -- gated explicitly so that is a decision, not an accident.
    .enable         (fields_eff & ~status[14]),
    .test           (status[44]),
    .flush          (load_flush),
    .pal            (ov_pal),
    // Analog H Offset (docs/overscan.md §16): the caption is timed from the previous line's
    // hsync, so it moves WITH the sync. hoff_ctl subtracts the shift (equals core_h_pos at Center).
    .h_pos          (cc_hpos),
    .v_pos          (core_v_pos),
    .pixel_en       (core_pixel_en),
    .level          (cc_level),
    .on             (cc_on),
    .active         ()
);

// =========================================================================
// SMPTE 170M / BT.470 composite sync for the analog pins (dvd/csync_smpte.sv,
// P1O[46] Analog CSync; docs/single_raster_analog.md §3.10)
// =========================================================================
// Same coordinate tap as cc_vbi above, and for the same reason: this is glue
// between the raster and an output stage, so it is a module the bench can drive
// end to end rather than inline logic no bench ever sees.
// The block is anchored on core_h_sync, so `cs` is the emitted hsync delayed one
// clock everywhere outside the vertical interval — the same relationship the stock
// module has to VGA_HS — which is what lets sys_top mux the two behind one fixed
// CS_PIPE delay and lets bench/dvd/csync_field_tb.sv gate the stock arm as a
// clock-by-clock equality rather than a hand-tuned constant.
// ⚠ core_h_sync / core_v_pos are the UNREGISTERED raster outputs (cc_vbi reads the
// same ones); the module registers internally, so VGA_CS lands in the same clock as
// vga_hs_q below. Do NOT re-register it in the output stage.
wire csync_smpte_cs, csync_smpte_en;
csync_smpte csync_smpte_inst (
    .clk    (clk_sys),
    .rst_n  (reset_n),
    .mode   (status[46]),
    // DVD-FORK (native 240p): `en` is the 15 kHz RASTER, which is now either shape; the
    // 480p/film progressive rasters still take the framework module (a nine-line block is
    // meaningless at 31 kHz). `prog` tells the generator to read v_pos as a plain line
    // index and to stop offsetting the block by half a line.
    .en     (interlaced_eff),
    .prog   (p240_eff),
    .pal    (ov_pal),
    .h_sync (core_h_sync),
    .v_pos  (core_v_pos),
    .cs     (csync_smpte_cs),
    .cs_en  (csync_smpte_en)
);
assign VGA_CS    = csync_smpte_cs;
assign VGA_CS_EN = csync_smpte_en;

// Registered video output stage (DVD-FORK FIX, 2026-06-28): registering the final mux at
// the boundary cuts the route to the VGA_* pins to a short reg->pin hop (cured the faint
// vertical-column dots). The subtitle blend feeds this mux; the debug overlay stays on top.
// DVD-FORK (single-raster analog, 2026-09-03): this ONE stream now feeds ascal/HDMI AND
// the analog pins (the dual-raster VGA2_* path is gone). Outside DE the stage emits
// black except the line-21 caption level (equal on R/G/B = luma only, no chroma), and
// ce_pix_q is the framework-facing pixel enable (see CE_PIXEL near the top).
// DVD-FORK (switch blank, 2026-09-03 — issue #42 follow-up): sw_blank holds the PICTURE
// black from a Video Output change until the first frame of the new mode is on screen
// (dvd/mode_realign.sv owns the window). Its position in this priority chain is the whole
// design:
//   - AFTER cc_on, so the line-21 caption waveform still goes out. It lives in the VBI,
//     i.e. outside DE, and blanking it would kill captions for a second every switch.
//   - AFTER dbg_px_q, so the release-visible O[2] diagnostic blocks stay readable.
//     blk10 of the O[2] third row IS the "il_switch fired" readout — hiding it
//     exactly when a switch happens would blind the one instrument pointed at it.
//   - BEFORE sub_r, so it takes out the picture, subtitles, HUD and idle logo together.
//     That is the intent: everything content-derived goes dark as one.
// geom_blank (beside video_live's sync, above) shares its place and its reasons.
// ⚠ RGB ONLY — vga_hs_q/vga_vs_q/vga_de_q below are UNTOUCHED. Dropping sync across a
// raster change is the re_interlace S_HUNT defect (docs/single_raster_analog.md §3.2):
// it lengthens the display's lock-up instead of hiding it.
// ★ The MiSTer OSD is composited DOWNSTREAM of these pins (sys_top: emu -> scanlines ->
// osd), so the menu the user is standing in when they flip the setting stays fully
// visible over the black.
// Analog H Offset: hs_blank (dvd/hoff_ctl.sv) forces black where a moved hsync overlaps DE
// (PAL Right 7 only: the last 2 of 720 px). 0 at Center, so Center is bit-identical. HDMI's
// mirror on an analog rig sees the same 2 black px.
reg [7:0] vga_r_q, vga_g_q, vga_b_q;
reg       vga_hs_q, vga_vs_q, vga_de_q, ce_pix_q;
always @(posedge clk_sys) begin
    vga_r_q  <= cc_on ? cc_level : (~core_pixel_en | hs_blank) ? 8'd0 : dbg_px_q ? dbg_r_q : (sw_blank | geom_blank) ? 8'd0 : sub_r;
    vga_g_q  <= cc_on ? cc_level : (~core_pixel_en | hs_blank) ? 8'd0 : dbg_px_q ? dbg_g_q : (sw_blank | geom_blank) ? 8'd0 : sub_g;
    vga_b_q  <= cc_on ? cc_level : (~core_pixel_en | hs_blank) ? 8'd0 : dbg_px_q ? dbg_b_q : (sw_blank | geom_blank) ? 8'd0 : sub_b;
    vga_hs_q <= core_h_sync;
    vga_vs_q <= core_v_sync;
    vga_de_q <= core_pixel_en & ~zoom_cut;           // Zoom: the scaler never sees the cut lines
    ce_pix_q <= ~core_h_pos[0];                      // first clock of each pixrep pair
end
assign VGA_R  = vga_r_q;
assign VGA_G  = vga_g_q;
assign VGA_B  = vga_b_q;
assign VGA_HS = vga_hs_q;
assign VGA_VS = vga_vs_q;
assign VGA_DE = vga_de_q;


// DVD-FORK: the UART debug transmitter (uart_debug + uart_tx) is REMOVED to free
// routing for the frame-drop reland (the design is congestion-marginal). Diagnostics
// moved to the on-screen debug_overlay long ago (itself retired since, in favour of
// dvd_telem), so the UART was dead weight; removing
// it also prunes its exclusive deep debug taps (streamer_*, shim_debug_*, core_*_cnt).
// See docs/roadmap.md "FPGA congestion / resource cleanup".

assign CLK_SYS = clk_sys;
assign CLK_MEM = clk_mem;

// =========================================================================
// LEDs and Debug
// =========================================================================
assign LED_POWER    = 2'b00; // Let system control
assign LED_DISK     = {streamer_active, stream_valid}; // LED indicates: streaming active, data flowing
assign LOCKED       = locked;

reg [24:0] heartbeat;
always @(posedge clk_sys) heartbeat <= heartbeat + 1'b1;
assign LED_USER     = heartbeat[24]; // Toggle ~1Hz @ 27MHz

// UART debug removed (see above) — User IO tied off.
assign USER_OUT = 7'b0;

endmodule

