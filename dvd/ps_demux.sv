// ps_demux.sv — MPEG-2 / MPEG-1 Program (System) Stream Demuxer
// Part of MiSTer DVD Player Core
//
// Parses MPEG-2 Program Stream pack/PES headers from VOB data and routes:
//   - Video PES (stream_id 0xE0) → MPEG-2 decoder input
//   - Audio PES (stream_id 0xBD) → audio ring buffer (AC-3/DTS/LPCM substreams)
//   - MPEG audio PES (stream_id 0xC0-0xC7) → audio ring buffer as MP2 (type 3).
//     No substream_id / sub-header: payload starts after the PES optional
//     header. Track select = stream_id low 3 bits (== aud_track).
//
// MPEG-2 Program Stream packet structure:
//   Pack header:   start code 0x000001BA (14 bytes)
//   PES packets:   start code 0x000001xx
//     stream_id 0xE0 = video
//     stream_id 0xBD = private stream 1 (audio — check substream_id)
//     stream_id 0xBE = padding (skip by length)
//     stream_id 0xBF = private stream 2 / DVD nav packs (skip by length)
//     stream_id 0xB9 = end code
//
// System / nav / padding / un-routed PES streams (any stream_id >= 0xBB that
// isn't pack/video/audio) are skipped *by their declared PES length* rather than
// hunted past. DVD VOBs interleave private_stream_2 (0xBF) NV_PCK navigation
// packs whose PCI/DSI payload can contain 00 00 01 byte patterns; hunting would
// false-trigger a start code and desync the demux, so we consume the whole
// packet explicitly.
//
//   For stream_id 0xBD, substream_id = first byte of PES data:
//     0x80-0x87 = AC-3, 0x88-0x8F = DTS, 0xA0-0xA7 = LPCM
//
// Raw elementary streams (no pack/PES wrapper — a bare .m2v / .mpv that begins
// with a video start code such as 0x000001B3) are auto-detected and passed
// straight through to the video output. If the FIRST start code is a
// video-layer code (<= 0xB8) rather than a 0xBA pack, the demuxer reconstructs
// the 00 00 01 <code> preamble and forwards every subsequent byte unchanged.
// This is what lets bare elementary streams (and ffmpeg `-c copy` .m2v extracts
// of DVD video) play, not just program streams / VOBs.
//
// MPEG-1 SYSTEM STREAMS (VCD): auto-detected per pack from the byte after
// 0xBA — marker nibble 0010 = MPEG-1 (ISO 11172-1), marker bits 01 = MPEG-2.
// An MPEG-1 pack is 12 bytes flat (no stuffing-length byte), and the PES
// optional header is a different shape: 0xFF stuffing* -> optional 2-byte STD
// buffer field (top bits 01) -> 0x2X + PTS(5) | 0x3X + PTS(5)+DTS(5) | one
// no-timestamp byte (spec 0x0F). The `mpeg1_ps` latch (re-set at every pack)
// routes S_PES_LEN_LO into the S_M1_HDR/S_M1_STD group instead of the MPEG-2
// flags/hdr_len triple; the 5-byte PTS bit-packing is IDENTICAL to MPEG-2's,
// so S_PTS is reused as-is (entered with pts_buf[0] preloaded). pes_scrambled
// (a DVD/CSS concept) is never touched on the MPEG-1 path. Golden model:
// tools/mpeg1_ps_ref.py; TB: bench/dvd/ps_demux_m1_tb.sv (real VCD packs).

`default_nettype none

module ps_demux (
    input  wire         clk,
    input  wire         rst_n,

    // Input: byte stream from mpg_streamer.sv
    input  wire  [7:0]  in_byte,
    input  wire         in_valid,
    output logic        in_ready,

    // Audio substream/track select (low 3 bits of substream_id). A DVD can carry
    // SEVERAL audio substreams of the same type (e.g. Matrix: AC-3 0x80 5.1, 0x81
    // & 0x82 stereo). Only the substream whose track number == aud_track is
    // forwarded; the rest are discarded. Without this, all substreams interleave
    // into the one in-fabric decoder and the audio is garbage. Default 0 = 0x80.
    input  wire  [2:0]  aud_track,
    // Trick play (docs/trick_play.md): discard EVERY audio PES, MP2 and private_stream_1
    // alike, on the same path a non-selected track takes, so nothing reaches the audio
    // ring (whose backpressure would stall the demux) while video is spliced.
    input  wire         aud_drop,
    // Pulse: the audio track just changed and the audio chain is being reset
    // (emu: flush_ctl's aud_resync on an aud_switch). From here the demux
    // (a) drops the rest of the OLD track's in-flight PES -- it would land in the
    // ring AFTER the reset -- and (b) forwards the new AC-3/DTS track starting at
    // a REAL frame: the first PES carrying an access unit is skipped to its
    // first_access_unit_pointer. Without this the new track began mid-frame and
    // ac3_reframer (still locked to the OLD track's frame length) handed the
    // decoder merged or false-sync frames: a pop, silence, a blip, silence.
    // Measured by bench/dvd/aud_switch_chain_tb.sv: 8 bad frames in 38 switches.
    // ⚠ TIE IT OFF where unused: a floating (z) port reads as x in the sub-header
    // exit's `rlgn_pend || aud_realign` and sends every PES down the realign
    // branch. Every bench instantiating ps_demux ties it to 1'b0.
    input  wire         aud_realign,

    // Subpicture (DVD subtitle) substream select. Subpicture rides in the same
    // private_stream_1 (0xBD) as audio but with substream_id 0x20-0x3F (up to 32
    // streams). Only the substream whose 5-bit index == sp_track is forwarded,
    // and only when sp_enable is high; otherwise the PES is discarded (mirrors
    // the aud_track filter). See dvd/spu_decode.sv for the SPU decoder.
    // ⚠ FIVE bits, not three (DVD-FORK FIX, issues #60/#61): the branch below is
    // already guarded by in_byte[7:5]==001, so in_byte[4:0] IS the subpicture
    // index and the compare is exact. A 3-bit compare aliased mod 8, so stream 8
    // would have been served stream 0's art -- routine on a multilingual R2
    // title, and reachable now that menus resolve to non-zero physical ids.
    input  wire  [4:0]  sp_track,
    input  wire         sp_enable,
    // A VCD/SVCD (docs/vcd_svcd.md 3e): its subtitles are other substreams, and they go to the
    // firmware, a byte at a time, so the demux waits for sp_ready. sp_track[4] picks the kind: 1 the
    // SVCD's, 0x70 with the stream in the next byte (all of them; the firmware keeps one), 0 a CVD's,
    // 0x00 plus sp_track[1:0]. sp_cd 0 and sp_ready 1 are the DVD path, unchanged.
    input  wire         sp_cd,
    input  wire         sp_ready,

    // Output: video elementary stream → MPEG-2 decoder
    output logic [7:0]  vid_byte,
    output logic        vid_valid,
    input  wire         vid_ready,
    // PTS association (docs/av_sync.md "THE STC IS A CLOCK"): asserted with the
    // FIRST payload byte of a video PES that carried a PTS. The MPEG rule is
    // positional (the PTS belongs to the first picture start code at or after
    // this byte), so the byte's position in the VBUF is what gets stamped.
    output logic        vid_mark,

    // Output: audio frames → audio_ring.sv
    // aud_type: 0=AC3, 1=DTS, 2=LPCM, 3=MP2 (MPEG-1 Layer II)
    output logic [7:0]  aud_byte,
    output logic        aud_valid,
    output logic [1:0]  aud_type,
    output logic        aud_frame_start,   // pulsed on first byte of a new audio frame
    input  wire         aud_ready,

    // PTS timestamps for A/V sync (33-bit, in 90kHz ticks)
    output logic [32:0] vid_pts,
    output logic        vid_pts_valid,
    output logic [32:0] aud_pts,
    output logic        aud_pts_valid,

    // Per-frame audio PTS for the A/V-sync loop: held value valid coincident with
    // aud_frame_start, so audio_ring can stamp each frame descriptor with the PTS
    // of the PES it came from. aud_frame_pts_valid reflects whether THIS PES
    // actually carried a PTS (some PES packets don't); when low the held PTS is
    // stale and the consumer should treat the frame as PTS-less.
    output logic [32:0] aud_frame_pts,
    output logic        aud_frame_pts_valid,

    // Output: subpicture (subtitle) SPU payload → spu_decode.sv. Raw SPU bytes with
    // NO private_stream_1 sub-header stripped (subpicture has none — the SPU begins
    // at the byte right after the substream_id). sp_frame_start pulses on the first
    // payload byte of each subpicture PES; sp_pts carries that PES's PTS (spu_decode
    // owns SPU-unit boundaries via the SPDSZ length, since one SPU spans several PES
    // and only the first carries a meaningful PTS).
    output logic [7:0]  sp_byte,
    output logic        sp_valid,
    output logic        sp_frame_start,
    output logic [32:0] sp_pts,
    output logic        sp_pts_valid,
    output logic        sp_last,        // this PES's last byte

    // PCI (NAV pack) output -> dvd/nav_pci.sv (Phase-3 disc-menu buttons).
    // private_stream_2 (0xBF) uses SYSTEM-stream syntax: NO PES optional
    // header - the byte after the 2-byte length is the substream id
    // (0x00 = PCI, 0x01 = DSI). PCI payload bytes (after the substream id)
    // are forwarded accept-always when pci_enable (O[1] Disc Menus) is set;
    // DSI stays discarded. Routed off S_SYS_LEN_LO, never S_PES_HDR_*.
    input  wire         pci_enable,
    output logic [7:0]  pci_byte,
    output logic        pci_valid,
    output logic        pci_frame_start,

    // DSI (NAV pack) output -> dvd/nav_dsi.sv (Phase-7 nav foundation:
    // seek/time/angle). The SECOND private_stream_2 PES (substream 0x01) that
    // shares the nav pack with PCI. Forwarded accept-always when dsi_enable is
    // set (tied on in emu - DSI is needed for the time readout even with menus
    // off, and the nav pack is skip-by-length either way so it's harmless).
    input  wire         dsi_enable,
    output logic [7:0]  dsi_byte,
    output logic        dsi_valid,
    output logic        dsi_frame_start,

    // LPCM format: quantization word-length from the private_stream_1 LPCM
    // sub-header byte +5 (bits[7:6]: 0=16-bit, 1=20-bit, 2=24-bit). Latched each
    // time an LPCM sub-header is parsed; stable per track (a DVD audio track has a
    // single fixed word length). lpcm_unpack uses it to depack 20/24-bit groups
    // (top-16-bit truncation for the 16-bit HDMI path). Held (not a strobe).
    output logic [1:0]  aud_lpcm_quant,
    // The same byte's other fields (docs/lpcm_full.md): bits[2:0] channels - 1,
    // bits[5:4] = 1 a 96 kHz track, and `bad` when a field holds a value DVD-Video
    // reserves (bits[5:4] = 2/3, 44.1/32 kHz; bits[7:6] = 3). Held like quant.
    output logic [2:0]  aud_lpcm_nch_m1,
    output logic        aud_lpcm_fs96,
    output logic        aud_lpcm_bad,

    // CSS detection: one-cycle pulse when a video/audio PES header carries
    // PES_scrambling_control != 0 (bits [5:4] of the first PES-flags byte) — the
    // payload is CSS-scrambled and will decode as garbage (green macroblocks /
    // audio static). dvd/css_detect.sv accumulates these into a sticky per-mount
    // latch (ps_demux itself resets on every jump via pipe_rst_n, so the latch
    // can't live here) that drives the HUD "CSS ENCRYPTED" popup + the audio mute.
    //
    // ⚠ ONLY THE FIRST CHECKABLE PES AFTER A PACK HEADER CAN SCORE (`pack_fresh`,
    // issue #59). A DVD pack is 2048 bytes and carries exactly ONE checkable PES —
    // a NAV pack's 0xBB/0xBF and a short PES's 0xBE padding never reach here — so
    // this loses no genuine marker, while a header the hunt found after LOSING
    // FRAMING is by construction not preceded by a pack header. Without it, one
    // desync inside a payload manufactures markers at ~3/16 per false header
    // (a random byte passes the '10' marker 1 time in 4, and 3 of those 4 have a
    // non-zero scrambling field), which is how discs that play perfectly came to
    // show CSS ENCRYPTED and lose all their audio.
    output logic        pes_scrambled,

    // The DENOMINATOR: one-cycle pulse, in the same cycle pes_scrambled would
    // pulse, for every checkable PES header carrying a valid '10' marker in the
    // position where a genuine CSS marker can appear — scrambled or not.
    // css_detect divides one by the other, because a threshold on the numerator
    // alone cannot tell 4 strays in a session from 4 packs in a row.
    output logic        pes_hdr_ok,

    // ---- Audio-substream observation (2026-08-27, menu-link/audio-map fix) ----
    // A PASSIVE tap beside the FSM (which is untouched): which audio-class
    // substreams the stream actually carries, and whether the selected track is
    // getting any PES at all. "Silent because the selected substream does not
    // exist" was invisible before this — the filter discards everything with no
    // diagnostic. Consumers: bench/dvd/ps_demux_substream_tb.sv, and a future
    // never-silently-silent watchdog (designed, deliberately deferred — see
    // docs/track_selection.md). emu leaves them unconnected; the retired debug
    // overlay's per-codec seen masks used to read them.
    output logic        aud_ss_seen,   // pulse: an audio-class substream/stream id parsed
    output logic [2:0]  aud_ss_id,     // its low 3 bits (the track number)
    output logic        aud_pes_hit,   // pulse: that PES matched aud_track
    // Streams met since the reset, for a VCD/SVCD's track lists (dvd/fw/pbc.h): [0] audio 0xC1,
    // [4:1] SVCD subtitle streams 0-3 (0xBD substream 0x70, the stream in its next byte), [8:5]
    // CVD ones (0xBD substream 0x00-0x03). The disc's own tables are not trusted with it.
    output logic  [8:0] strm_seen,

    // Held: a 0xBA pack has been seen — this stream is a program/system stream
    // (not a raw ES). Gates the flat-file transport seek in emu: only a stream
    // with packs can be re-synced by the reader's post-seek pack hunt. Clears
    // on every pipe reset (per-jump), re-latching within ms of playback.
    output logic        saw_pack,

    // LINEAR-STREAM JUNCTION (issue #188). A program end code (0xB9) followed by a
    // pack whose SCR steps BACKWARD starts a new stream with its own time base (a
    // CD-i Digital Video disc's intro, then its movie; a .cue serving several VCD
    // tracks as one span). With jn_en (emu: a linear source, never DVD cell mode)
    // the demux then emits the still-frame filler so the decoder finishes the last
    // picture, and PARKS (in_ready low, jn_wait high) holding the new stream's bytes
    // until jn_go. emu waits for the old stream to finish playing, resets the
    // timeline, and releases it, so the new stream starts like a cold load.
    // ⚠ A 0xB9 ALONE IS NOT A JUNCTION. A CD-i Digital Video stream ends each
    // CHANNEL with one: the intro's video (one still picture) ends at sector 4255
    // and its audio plays on, on the same clock, to the 0xB9 at 5015. Parking on
    // the first flushed the intro's sound 0.5 s in (rig, first build). The SCR is
    // what says the time base changed; backward only, because a continuing time
    // base also steps FORWARD across the sectors the deblocker drops.
    input  wire         jn_en,
    input  wire         jn_go,
    output logic        jn_wait,

    // A PLAY ITEM's end (docs/firmware_model.md 4s). it_end (the reader's level): the item's
    // last byte has been handed out. Once the input has run dry the demux gives the decoder a
    // sequence end code and the still-frame filler, so its last picture comes out, once.
    input  wire         it_end,
    // The video stream_id's low two bits. 0 on every DVD and movie; White Book stills are 0xE1
    // (352 wide) and 0xE2 (704 wide), interleaved in one segment.
    input  wire  [1:0]  vid_sid
);

// ============================================================================
// State machine
// ============================================================================
typedef enum logic [4:0] {
    S_HUNT,           // searching for 0x000001 start code
    S_STREAM_ID,      // (unused; stream_id dispatch is folded into S_HUNT)
    S_PACK_SKIP,      // skip pack header bytes (after 0xBA), incl. stuffing
    S_PES_LEN_HI,     // PES packet length high byte
    S_PES_LEN_LO,     // PES packet length low byte
    S_PES_HDR_FLAGS1, // PES header flags byte 1
    S_PES_HDR_FLAGS2, // PES header flags byte 2 (contains PTS_DTS_flags)
    S_PES_HDR_LEN,    // PES header data length
    S_PES_HDR_SKIP,   // skip optional PES header fields
    S_PTS,            // read 5-byte PTS field
    S_SUBSTREAM_ID,   // read substream_id (first byte of private stream payload)
    S_AUD_SUBHDR,     // skip private_stream_1 sub-header (after substream_id)
    S_SYS_LEN_HI,     // system/nav/padding PES length high byte (skip-by-length)
    S_SYS_LEN_LO,     // system/nav/padding PES length low byte
    S_VIDEO_DATA,     // forward bytes to video output
    S_AUDIO_DATA,     // forward bytes to audio output
    S_AUD_SKIP,       // after an audio realign: skip to the PES's first access unit
    S_SP_DATA,        // forward bytes to subpicture output (no sub-header)
    S_PS2_SUB,        // private_stream_2 substream id (0x00 PCI / 0x01 DSI)
    S_PCI_DATA,       // forward PCI payload bytes to nav_pci (accept-always)
    S_DSI_DATA,       // forward DSI payload bytes to nav_dsi (accept-always)
    S_DISCARD,        // discard bytes_remaining bytes, then S_HUNT
    S_M1_HDR,         // MPEG-1 PES optional header: stuffing/STD/timestamp dispatch
    S_M1_STD,         // MPEG-1 STD buffer field second byte
    S_ES_EMIT,        // raw ES: emit reconstructed 00 00 01 <code> preamble
    S_ES_PASS,        // raw ES: forward every input byte to video (no demux);
                      //   leaves on a 00 00 01 BA pack (issue #48)
    S_VID_FLUSH,      // after a sequence_end_code: emit trailing filler so the
                      //   VLD can flush the still's last slice (see below)
    S_JN_WAIT         // parked after a 0xB9 on a linear stream, until jn_go (see the port)
} state_t;

state_t state;

// STILL-FRAME FLUSH: a DVD menu/ad still is an I-frame that ends with a
// sequence_end_code (00 00 01 B7), immediately followed by nav/padding packs
// that this demuxer DROPS. The decoder's VLD then has no bytes past the B7 to
// shift the last slice's start-code terminator through, so the final slice-rows
// never decode (black / gray-box bottom on the ad). When a video PES ends on a
// sequence_end_code, emit a short run of 0x00 filler on the video output so the
// VLD flushes the completed picture. Zeros after B7 form no start code -> benign.
logic [31:0] vid_hist;                    // last 4 forwarded video bytes
localparam [7:0] VID_FLUSH_LEN = 8'd24;   // filler bytes to emit
logic [7:0]  flush_cnt;
wire         seqend_at_pes_end = ({vid_hist[23:0], in_byte} == 32'h000001B7);

// Start code detector — shift register for 0x000001
logic [23:0] start_shift;
logic        start_code_detected;
assign start_code_detected = (start_shift == 24'h000001) && in_valid;

// Byte counters / captured header fields
logic [15:0] pes_length;       // bytes left in current PES packet (after length field)
logic  [7:0] pes_len_hi;       // captured PES length high byte
logic [15:0] bytes_remaining;  // generic countdown (pack/header/sub-header skip)
logic  [7:0] stream_id_r;      // captured stream_id
logic         mark_pending;   // a video PTS was parsed; its PES payload has not started yet
logic  [7:0] pts_buf [4:0];    // 5-byte PTS buffer (bytes 0..3; byte 4 used directly)
logic  [2:0] pts_byte_count;
logic        pts_present;
logic  [7:0] pes_hdr_len;      // PES header data length (optional-field byte count)
logic [1:0]  aud_type_r;       // 0=AC3, 1=DTS, 2=LPCM, 3=MP2 (MPEG-1 Layer II; was
                               // the never-forwarded "unknown" sentinel — code 3 only
                               // ever reaches the ring with payload for MP2)
logic [1:0]  lpcm_quant_r;     // LPCM word-length (sub-header byte +5 bits[7:6])
logic [2:0]  lpcm_nch_r;       //   channels - 1 (bits[2:0])
logic        lpcm_fs96_r;      //   bits[5:4] == 1
logic        lpcm_bad_r;       //   a reserved rate or word length
logic        first_aud_byte;   // marks first forwarded byte of an audio frame
logic        jn_pend;          // a junction was found: filler, then park (S_JN_WAIT)
logic        jn_fill;          // ...and this filler run is its own
logic        jn_arm;           // a 0xB9 was seen: judge the next pack's SCR
logic [32:0] jn_last_scr;      // the last pack's SCR
logic        jn_scr_ok;        // ...is valid (a pack seen since reset)
logic  [2:0] scr_n;            // SCR bytes captured of this pack (0 = none in flight)
logic [31:0] scr_b;            // SCR bytes 0..3 (byte 4 is in_byte)
logic        jn_hit;           // one clk: the junction verdict (SCR stepped back)
logic        it_done;          // this item end has had its filler
logic  [4:0] it_idle;          // cycles the input has been dry at an item's end
wire         it_go = it_end && !it_done && (&it_idle);
logic        rlgn_pend;        // aud_realign seen; next forwarded audio must start on a real frame
logic  [2:0] aud_ssid_r;       // low 3 bits of the current PES's audio substream id
logic  [7:0] fap_hi_r;         // AC-3/DTS sub-header first_access_unit_pointer, high byte
logic        first_sp_byte;    // marks first forwarded byte of a subpicture PES
logic        first_pci_byte;   // marks first forwarded byte of a PCI packet
logic        first_dsi_byte;   // marks first forwarded byte of a DSI packet
logic        aud_pes_has_pts;  // current PES carried a PTS (set at PES_HDR_FLAGS2)

// Raw elementary-stream passthrough (no PS pack/PES wrapper)
logic  [7:0] es_code;          // saved video start-code byte (e.g. 0xB3 seq header)
logic  [1:0] es_emit_idx;      // index into reconstructed 00 00 01 <code> preamble
logic        ever_seen_pack;   // a 0xBA pack was seen -> stream is PS, lock out ES mode
logic        pack_fresh;       // a pack header has been dispatched and its one
                               // checkable PES has not been parsed yet -> only that
                               // PES may score a CSS marker (see pes_scrambled)
logic        mpeg1_ps;         // stream flavour, re-latched at every pack marker:
                               // 1 = MPEG-1 system stream (VCD), 0 = MPEG-2 PS (DVD)
assign saw_pack = ever_seen_pack;
assign jn_wait  = (state == S_JN_WAIT);

// ============================================================================
// Output handshake (1:1 passthrough, no buffering)
//   - in_ready follows the active output's ready in data-forwarding states
//   - a byte is "consumed" only when in_valid && in_ready
// ============================================================================
always_comb begin
    in_ready  = 1'b1;
    vid_valid = 1'b0;
    vid_byte  = in_byte;
    vid_mark  = (state == S_VIDEO_DATA) && mark_pending;
    case (state)
        // Forward input bytes to the decoder (PS video payload or raw ES)
        S_VIDEO_DATA,
        S_ES_PASS:    begin in_ready = vid_ready; vid_valid = in_valid; end
        // Emit the reconstructed 00 00 01 <code> preamble that detection consumed.
        // Hold input (in_ready=0); the byte comes from es_emit_idx, not in_byte.
        S_ES_EMIT: begin
            in_ready  = 1'b0;
            vid_valid = 1'b1;
            case (es_emit_idx)
                2'd0:    vid_byte = 8'h00;
                2'd1:    vid_byte = 8'h00;
                2'd2:    vid_byte = 8'h01;
                default: vid_byte = es_code;
            endcase
        end
        // Still-frame flush: emit 0x00 filler to the video decoder (input held).
        S_VID_FLUSH: begin
            in_ready  = 1'b0;
            vid_valid = 1'b1;
            // an item's end: 00 00 01 B7 first, unless this is the filler after the stream's own
            vid_byte  = (flush_cnt == VID_FLUSH_LEN + 8'd2) ? 8'h01 :
                        (flush_cnt == VID_FLUSH_LEN + 8'd1) ? 8'hB7 : 8'h00;
        end
        S_AUDIO_DATA: in_ready = aud_ready;
        // Subpicture: spu_decode writes to a BRAM with no backpressure, so accept
        // always (in_ready=1) — never stall the shared stream on subtitle data.
        // A VCD's go to the firmware (sp_ready).
        S_SP_DATA:    in_ready = sp_ready;
        S_JN_WAIT:    in_ready = 1'b0;
        // the cycle a found junction diverts into its filler takes no byte
        S_HUNT:       in_ready = !(jn_pend && !jn_fill);
        default:      in_ready = 1'b1;
    endcase
end

wire consume = in_valid && in_ready;

// ---- a play item's end: the input dry for 31 cycles (the FIFO's last bytes are through) ----
always_ff @(posedge clk) begin
    if (!rst_n || !it_end) begin it_done <= 1'b0; it_idle <= 5'd0; end
    else begin
        if (in_valid || state != S_HUNT) it_idle <= 5'd0;
        else if (!(&it_idle))            it_idle <= it_idle + 5'd1;
        if (it_go && state == S_HUNT)    it_done <= 1'b1;
    end
end

// ---- LINEAR-STREAM JUNCTION: the SCR judge (see the jn_en port) ----
// A 0xB9 arms it; the next pack's SCR decides. Bytes 0..4 after 0xBA carry the SCR
// in both layouts: MPEG-1 0010 s[32:30] 1 | s[29:22] | s[21:15] 1 | s[14:7] | s[6:0] 1,
// MPEG-2 01 s[32:30] 1 s[29:28] | s[27:20] | s[19:15] 1 s[14:13] | s[12:5] | s[4:0] 1 ..
// Byte 0 is the byte S_PACK_SKIP takes with bytes_remaining == 9 (both entries to it,
// S_HUNT and S_ES_PASS, load 9); the next four are consumed back to back.
localparam signed [32:0] JN_BACK = -33'sd9000;   // stepped back by more than 0.1 s
wire [32:0] scr_now = (scr_b[31:28] == 4'b0010)
    ? {scr_b[27:25], scr_b[23:16], scr_b[15:9], scr_b[7:0], in_byte[7:1]}
    : {scr_b[29:27], scr_b[25:24], scr_b[23:16], scr_b[15:11], scr_b[9:8], scr_b[7:0], in_byte[7:3]};
wire [32:0] scr_step = scr_now - jn_last_scr;    // modulo 2^33: a wrap is a small step
always_ff @(posedge clk) begin
    jn_hit <= 1'b0;
    if (!rst_n) begin
        scr_n     <= 3'd0;
        jn_arm    <= 1'b0;
        jn_scr_ok <= 1'b0;
    end else if (consume) begin
        if (state == S_HUNT && start_code_detected && in_byte == 8'hB9 && jn_en)
            jn_arm <= 1'b1;
        if (state == S_PACK_SKIP && bytes_remaining == 16'd9) begin
            scr_b <= {in_byte, 24'd0};
            scr_n <= 3'd1;
        end else if (scr_n != 3'd0 && scr_n != 3'd4) begin
            scr_b <= {scr_b[31:24], scr_b[23:0] | ({16'd0, in_byte} << (8 * (3 - scr_n)))};
            scr_n <= scr_n + 3'd1;
        end else if (scr_n == 3'd4) begin
            scr_n       <= 3'd0;
            jn_last_scr <= scr_now;
            jn_scr_ok   <= 1'b1;
            if (jn_arm) begin
                jn_arm <= 1'b0;
                jn_hit <= jn_scr_ok && ($signed(scr_step) < JN_BACK);
            end
        end
    end
end
// the audio sub-header's last byte is being consumed and a payload follows
wire sub_exit = consume && (state == S_AUD_SUBHDR) && (pes_length != 16'd1) &&
                (bytes_remaining <= 16'd1);

// ---- audio-substream observation tap (no FSM interaction) -------------------
// 0xBD path: the substream id byte is consumed in S_SUBSTREAM_ID (skip the
// pes_length==1 degenerate, which the FSM also ignores); audio classes are
// AC-3 0x80-87 / DTS 0x88-8F / LPCM 0xA0-A7 (subpicture 0x20-3F excluded).
// MP2 path: stream_id 0xC0-C7 consumed at the S_HUNT start-code dispatch.
wire obs_bd_aud = (state == S_SUBSTREAM_ID) && (pes_length != 16'd1) &&
                  ((in_byte[7:3] == 5'b10000) ||     // AC-3
                   (in_byte[7:3] == 5'b10001) ||     // DTS
                   (in_byte[7:3] == 5'b10100));      // LPCM
wire obs_mp2    = (state == S_HUNT) && start_code_detected &&
                  (in_byte[7:3] == 5'b11000);        // MPEG audio 0xC0-C7
always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        aud_ss_seen <= 1'b0;
        aud_ss_id   <= 3'd0;
        aud_pes_hit <= 1'b0;
    end else begin
        aud_ss_seen <= consume && (obs_bd_aud || obs_mp2);
        if (consume && (obs_bd_aud || obs_mp2))
            aud_ss_id <= in_byte[2:0];       // holds the LAST seen id
        aud_pes_hit <= consume && (obs_bd_aud || obs_mp2) &&
                       (in_byte[2:0] == aud_track);
    end
end

logic ogt_id;                              // the byte after a 0x70 comes next
always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        strm_seen <= 9'd0;
        ogt_id    <= 1'b0;
    end else if (consume) begin
        ogt_id <= (state == S_SUBSTREAM_ID) && (in_byte == 8'h70) && (pes_length != 16'd1);
        if ((state == S_HUNT) && start_code_detected && (in_byte == 8'hC1)) strm_seen[0] <= 1'b1;
        if (ogt_id && (in_byte[7:2] == 6'd0))                               strm_seen[4'd1 + {2'b00, in_byte[1:0]}] <= 1'b1;
        if ((state == S_SUBSTREAM_ID) && (in_byte[7:2] == 6'd0))            strm_seen[4'd5 + {2'b00, in_byte[1:0]}] <= 1'b1;
    end
end

// MPEG audio stream_id 0xC0-0xC7 (DVD MP2): payload starts straight after the
// PES optional header (no substream byte / sub-header), so the three header-exit
// branches route it directly to S_AUDIO_DATA instead of S_SUBSTREAM_ID.
wire is_mp2_sid = (stream_id_r[7:3] == 5'b11000);
wire is_vid_sid = (stream_id_r[7:4] == 4'hE);      // only the selected one gets a PES header parsed

assign aud_byte        = in_byte;
assign aud_valid       = (state == S_AUDIO_DATA) && in_valid;
assign aud_type        = aud_type_r;
assign aud_lpcm_quant  = lpcm_quant_r;
assign aud_lpcm_nch_m1 = lpcm_nch_r;
assign aud_lpcm_fs96   = lpcm_fs96_r;
assign aud_lpcm_bad    = lpcm_bad_r;
assign aud_frame_start = (state == S_AUDIO_DATA) && in_valid && first_aud_byte;

// Per-frame PTS: aud_pts is a held register carrying the current PES's audio PTS
// (assembled back in S_PTS, which always precedes this PES's audio payload), so it
// is already correct at aud_frame_start. aud_pes_has_pts says whether this PES had
// one. The FSM is serial per-PES, so these stay valid from PES_HDR_FLAGS2 through
// this PES's frame_start with no other PES intervening.
assign aud_frame_pts       = aud_pts;
assign aud_frame_pts_valid = aud_pes_has_pts;

// Subpicture outputs. sp_pts reuses the aud_pts register: S_PTS assembles the PTS
// into aud_pts for ANY 0xBD PES (it only special-cases stream_id 0xE0 vs "else"),
// so aud_pts is already the correct PTS for a subpicture PES. No second assembler.
assign sp_byte        = in_byte;
assign sp_valid       = (state == S_SP_DATA) && in_valid;
assign sp_frame_start = (state == S_SP_DATA) && in_valid && first_sp_byte;
assign sp_pts         = aud_pts;
assign sp_pts_valid   = aud_pes_has_pts;
assign sp_last        = (pes_length == 16'd1);

// PCI outputs (accept-always sink like the subpicture: nav_pci writes a BRAM
// with no backpressure - never stall the shared stream on nav data).
assign pci_byte        = in_byte;
assign pci_valid       = (state == S_PCI_DATA) && in_valid;
assign pci_frame_start = (state == S_PCI_DATA) && in_valid && first_pci_byte;

// DSI outputs (same accept-always sink -> nav_dsi)
assign dsi_byte        = in_byte;
assign dsi_valid       = (state == S_DSI_DATA) && in_valid;
assign dsi_frame_start = (state == S_DSI_DATA) && in_valid && first_dsi_byte;

// ============================================================================
// Start code shift register (advances only on actual consumption)
// ============================================================================
always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n)
        start_shift <= 24'h0;
    else if (consume)
        start_shift <= {start_shift[15:0], in_byte};
end

// ============================================================================
// Main demux FSM
//
// PTS extraction (5 bytes, MPEG-2 PES header):
//   pts[32]    = byte0[3]
//   pts[31:30] = byte0[2:1]
//   pts[29:22] = byte1[7:0]
//   pts[21:15] = byte2[7:1]
//   pts[14:7]  = byte3[7:0]
//   pts[6:0]   = byte4[7:1]
// ============================================================================
always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        state          <= S_HUNT;
        pes_length     <= 16'd0;
        pes_len_hi     <= 8'd0;
        bytes_remaining<= 16'd0;
        stream_id_r    <= 8'd0;
        pts_byte_count <= 3'd0;
        pts_present    <= 1'b0;
        pes_hdr_len    <= 8'd0;
        aud_type_r     <= 2'd0;
        lpcm_quant_r   <= 2'd0;    // default 16-bit
        lpcm_nch_r     <= 3'd1;    // stereo, 48 kHz
        lpcm_fs96_r    <= 1'b0;
        lpcm_bad_r     <= 1'b0;
        first_aud_byte <= 1'b0;
        rlgn_pend      <= 1'b0;
        aud_ssid_r     <= 3'd0;
        fap_hi_r       <= 8'd0;
        first_sp_byte  <= 1'b0;
        first_pci_byte <= 1'b0;
        first_dsi_byte <= 1'b0;
        aud_pes_has_pts<= 1'b0;
        es_code        <= 8'd0;
        es_emit_idx    <= 2'd0;
        ever_seen_pack <= 1'b0;
        mpeg1_ps       <= 1'b0;
        vid_hist       <= 32'd0;
        flush_cnt      <= 8'd0;
        jn_pend        <= 1'b0;
        jn_fill        <= 1'b0;
        vid_pts        <= 33'd0;
        vid_pts_valid  <= 1'b0;
        mark_pending   <= 1'b0;
        aud_pts        <= 33'd0;
        aud_pts_valid  <= 1'b0;
        pes_scrambled  <= 1'b0;
        pes_hdr_ok     <= 1'b0;
        pack_fresh     <= 1'b0;
    end else begin
        // PTS-valid strobes are one-cycle pulses
        if (jn_hit) jn_pend <= 1'b1;   // the SCR judge found a junction (below)
        vid_pts_valid <= 1'b0;
        aud_pts_valid <= 1'b0;
        pes_scrambled <= 1'b0;
        pes_hdr_ok    <= 1'b0;

        // ES preamble emit advances on the OUTPUT handshake (input is held).
        if (state == S_ES_EMIT) begin
            if (vid_ready) begin
                if (es_emit_idx == 2'd3) state       <= S_ES_PASS;
                else                     es_emit_idx <= es_emit_idx + 2'd1;
            end
        // Still-frame flush: emit VID_FLUSH_LEN filler bytes on the output
        // handshake (input held), then resume hunting.
        end else if (state == S_VID_FLUSH) begin
            if (vid_ready) begin
                if (flush_cnt == 8'd1) begin
                    if (jn_fill) state <= S_JN_WAIT;
                    else         state <= S_HUNT;
                end else         flush_cnt <= flush_cnt - 8'd1;
            end
        // Junction: hold the next stream's bytes until emu releases them.
        end else if (state == S_JN_WAIT) begin
            if (jn_go) begin
                jn_pend <= 1'b0;
                jn_fill <= 1'b0;
                state   <= S_HUNT;
            end
        // A junction found inside the new stream's pack header: once the header is
        // done, run the still-frame filler, then park (input held this cycle).
        end else if (state == S_HUNT && jn_pend && !jn_fill) begin
            jn_fill   <= 1'b1;
            flush_cnt <= VID_FLUSH_LEN;
            state     <= S_VID_FLUSH;
        end else if (state == S_HUNT && it_go) begin
            flush_cnt <= VID_FLUSH_LEN + 8'd4;
            state     <= S_VID_FLUSH;
        end else if (consume) begin
            case (state)

            // ---- Hunt for 0x000001 start code, then dispatch on stream_id ----
            S_HUNT: begin
                if (start_code_detected) begin
                    stream_id_r <= in_byte;
                    casez (in_byte)
                        8'hBA:   begin ever_seen_pack <= 1'b1; pack_fresh <= 1'b1; bytes_remaining <= 16'd9; state <= S_PACK_SKIP; end
                        8'b1110_00??:                     // video: the selected stream, or skip it
                                 if (in_byte[1:0] == vid_sid) state <= S_PES_LEN_HI;
                                 else                         state <= S_SYS_LEN_HI;
                        8'hBD:   state <= S_PES_LEN_HI;   // private stream 1 (audio)
                        // MPEG audio 0xC0-0xC7 (DVD-spec MP2, MPEG-1 Layer II).
                        // Unlike private_stream_1 there is NO substream_id byte and
                        // NO sub-header: the elementary stream starts right after the
                        // PES optional header. Track select = stream_id low 3 bits
                        // (the 0xBD path compares substream_id low 3 bits instead).
                        // A conforming DVD authors audio stream n as EITHER 0xBD
                        // substream 0x80+n/0xA0+n OR stream_id 0xC0+n, never both,
                        // so no cross-codec ambiguity on the shared track number.
                        // Non-selected MP2 tracks fall to the skip-by-length path.
                        8'b1100_0???: begin
                            if (in_byte[2:0] == aud_track && !aud_drop) begin
                                aud_type_r <= 2'd3;          // T_MP2 (was the dead "unknown" sentinel)
                                state      <= S_PES_LEN_HI;
                            end else state <= S_SYS_LEN_HI;
                        end
                        default: begin
                            // A video-layer start code (<= 0xB8: picture 0x00,
                            // slices 0x01-0xAF, user 0xB2, seq-hdr 0xB3, ext 0xB5,
                            // seq-end 0xB7, GOP 0xB8) as the FIRST start code means
                            // this is a raw elementary stream, not a program stream.
                            // Reconstruct 00 00 01 <code> and pass everything to the
                            // decoder. Locked out once a PS pack (0xBA) has appeared.
                            if (!ever_seen_pack && (in_byte <= 8'hB8)) begin
                                es_code     <= in_byte;
                                es_emit_idx <= 2'd0;
                                state       <= S_ES_EMIT;
                            end else if (in_byte >= 8'hBB) begin
                                // System / nav / padding / un-routed PES streams that
                                // carry a 2-byte length field (system_header 0xBB,
                                // program_stream_map 0xBC, padding 0xBE,
                                // private_stream_2 / NV_PCK nav packs 0xBF, MPEG audio
                                // 0xC8-0xDF, extra video 0xE1-0xEF, etc). Skip the WHOLE
                                // packet by its declared length so a 00 00 01 pattern
                                // embedded in the payload (common in DVD nav packs) can
                                // never false-trigger a start code and desync the stream.
                                state <= S_SYS_LEN_HI;
                            end else state <= S_HUNT;  // 0xB9 end code & low codes: keep hunting
                        end
                    endcase
                end
            end

            // ---- Pack header: MPEG-2 = 9 fixed bytes then a stuffing-length
            //      byte; MPEG-1 = 8 flat bytes (SCR + mux_rate), no stuffing.
            //      Discriminated on the marker in the first byte after 0xBA
            //      (bytes_remaining==9): 0010xxxx = MPEG-1, 01xxxxxx = MPEG-2.
            //      The markers are disjoint, and every pack re-latches
            //      mpeg1_ps, so a conforming stream can never mis-latch. ----
            S_PACK_SKIP: begin
                if (bytes_remaining == 16'd9 && in_byte[7:4] == 4'b0010) begin
                    mpeg1_ps        <= 1'b1;
                    bytes_remaining <= 16'd7;    // marker byte consumed; 7 more
                    state           <= S_DISCARD;
                end else if (bytes_remaining != 16'd0) begin
                    if (bytes_remaining == 16'd9) mpeg1_ps <= 1'b0;
                    bytes_remaining <= bytes_remaining - 16'd1;
                end else begin
                    // this byte = pack_stuffing_length (low 3 bits)
                    if (in_byte[2:0] == 3'd0)
                        state <= S_HUNT;
                    else begin
                        bytes_remaining <= {13'd0, in_byte[2:0]};
                        state <= S_DISCARD;
                    end
                end
            end

            // ---- Generic skip of bytes_remaining bytes, then hunt ----
            S_DISCARD: begin
                if (bytes_remaining <= 16'd1) state <= S_HUNT;
                else bytes_remaining <= bytes_remaining - 16'd1;
            end

            // ---- PES packet length ----
            // NOTE: PES_packet_length == 0 ("unbounded", run to the next start
            // code) is NOT handled, and would not fail gracefully: pes_length is
            // a 16-bit down-counter compared against 1, so loading 0 wraps to
            // 0xFFFF on the first decrement and ~64 KB of following stream --
            // pack headers, NAV packs, audio -- gets consumed as video payload
            // before S_HUNT resyncs.
            //
            // This is deliberate, not an oversight. ISO 13818-1 §2.4.3.7 permits
            // length 0 ONLY for video PES carried in TRANSPORT streams; DVD is a
            // Program Stream, where the field must always be set. Measured 0 of
            // 3,395 video PES headers across 13 library discs. The roadmap item
            // for it was closed 2026-09-01 on those two grounds; if a
            // non-compliant muxer ever produces one, this comment is the reason
            // the picture breaks, and the fix is a start-code-hunt fallback.
            S_PES_LEN_HI: begin pes_len_hi <= in_byte; state <= S_PES_LEN_LO; end
            S_PES_LEN_LO: begin
                pes_length <= {pes_len_hi, in_byte};
                if (mpeg1_ps) state <= S_M1_HDR;
                else          state <= S_PES_HDR_FLAGS1;
            end

            // ---- MPEG-2 PES optional header ----
            S_PES_HDR_FLAGS1: begin
                // '10' marker bits + PES_scrambling_control[1:0] in bits [5:4]:
                // nonzero = this PES payload is CSS-scrambled (undecryptable here).
                // pack_fresh: and this is the pack's own PES, not something the
                // hunt found after losing framing — see the pes_scrambled port.
                if (in_byte[7:6] == 2'b10 && pack_fresh) begin
                    pes_hdr_ok <= 1'b1;
                    if (in_byte[5:4] != 2'b00) pes_scrambled <= 1'b1;
                end
                // ⚠ SPEND THE ARM HERE, not at the S_HUNT dispatch: the dispatch is
                // two states earlier, so clearing there would clear it before this
                // byte is ever examined and nothing could ever score. This state is
                // reached ONLY by 0xE0 / 0xBD / a selected MP2 track, so 0xBB, 0xBE,
                // 0xBF and an unselected MP2 cannot disarm a pack they share a
                // sector with. Spent even on a bad marker: the pack's PES has been
                // seen either way, and the next 0xBA re-arms.
                pack_fresh <= 1'b0;
                pes_length <= pes_length - 16'd1;
                state <= S_PES_HDR_FLAGS2;
            end
            S_PES_HDR_FLAGS2: begin
                pts_present     <= in_byte[7];   // PTS_DTS_flags MSB
                aud_pes_has_pts <= in_byte[7];   // remember per-PES (sampled at frame_start)
                pes_length      <= pes_length - 16'd1;
                state <= S_PES_HDR_LEN;
            end
            S_PES_HDR_LEN: begin
                pes_hdr_len     <= in_byte;
                bytes_remaining <= {8'd0, in_byte};
                pts_byte_count  <= 3'd0;
                pes_length      <= pes_length - 16'd1;
                if (in_byte == 8'd0) begin
                    // no optional header -> straight to payload
                    if (pes_length == 16'd1) state <= S_HUNT;        // no payload
                    else if (is_vid_sid) state <= S_VIDEO_DATA;
                    else if (is_mp2_sid) begin first_aud_byte <= 1'b1; state <= S_AUDIO_DATA; end
                    else begin state <= S_SUBSTREAM_ID; end
                end else if (pts_present) begin
                    state <= S_PTS;
                end else begin
                    state <= S_PES_HDR_SKIP;
                end
            end

            // ---- 5-byte PTS ----
            S_PTS: begin
                pts_buf[pts_byte_count] <= in_byte;
                pes_length      <= pes_length - 16'd1;
                bytes_remaining <= bytes_remaining - 16'd1;
                if (pts_byte_count == 3'd4) begin
                    // assemble 33-bit PTS (byte4 = in_byte)
                    if (is_vid_sid) begin
                        vid_pts <= {pts_buf[0][3], pts_buf[0][2:1], pts_buf[1],
                                    pts_buf[2][7:1], pts_buf[3], in_byte[7:1]};
                        vid_pts_valid <= 1'b1;
                        mark_pending  <= (pes_length != 16'd1);   // a PES that ends at its PTS marks nothing
                    end else begin
                        aud_pts <= {pts_buf[0][3], pts_buf[0][2:1], pts_buf[1],
                                    pts_buf[2][7:1], pts_buf[3], in_byte[7:1]};
                        aud_pts_valid <= 1'b1;
                    end
                    // decide what follows the header
                    if (pes_length == 16'd1) state <= S_HUNT;       // packet ends at PTS
                    else if (bytes_remaining == 16'd1) begin        // header done
                        if (is_vid_sid) state <= S_VIDEO_DATA;
                        else if (is_mp2_sid) begin first_aud_byte <= 1'b1; state <= S_AUDIO_DATA; end
                        else state <= S_SUBSTREAM_ID;
                    end else state <= S_PES_HDR_SKIP;
                end else begin
                    pts_byte_count <= pts_byte_count + 3'd1;
                end
            end

            // ---- MPEG-1 PES optional header (ISO 11172-1): 0xFF stuffing* ->
            //      optional 2-byte STD buffer field ('01......') -> 0x2X+PTS /
            //      0x3X+PTS+DTS / one no-timestamp byte (spec 0x0F; any other
            //      value is treated the same — graceful on junk). The 5-byte
            //      timestamp packing matches MPEG-2, so S_PTS is entered with
            //      pts_buf[0] preloaded and pts_byte_count=1: PTS-only lands on
            //      the existing bytes_remaining==1 header-done dispatch, and
            //      PTS+DTS falls into S_PES_HDR_SKIP with exactly the 5 DTS
            //      bytes left to consume. ----
            S_M1_HDR: begin
                pes_length <= pes_length - 16'd1;
                if (in_byte == 8'hFF) begin                    // stuffing
                    if (pes_length == 16'd1) state <= S_HUNT;
                end else if (in_byte[7:6] == 2'b01) begin      // STD buffer field
                    if (pes_length == 16'd1) state <= S_HUNT;
                    else                     state <= S_M1_STD;
                end else if (in_byte[7:5] == 3'b001) begin     // 0x2X PTS / 0x3X PTS+DTS
                    aud_pes_has_pts <= 1'b1;
                    pts_buf[0]      <= in_byte;
                    pts_byte_count  <= 3'd1;
                    bytes_remaining <= in_byte[4] ? 16'd9 : 16'd4;
                    if (pes_length == 16'd1) state <= S_HUNT;  // truncated packet
                    else                     state <= S_PTS;
                end else begin                                 // 0x0F: no timestamp
                    aud_pes_has_pts <= 1'b0;
                    if (pes_length == 16'd1) state <= S_HUNT;  // no payload
                    else if (is_vid_sid) state <= S_VIDEO_DATA;
                    else if (is_mp2_sid) begin first_aud_byte <= 1'b1; state <= S_AUDIO_DATA; end
                    else state <= S_SUBSTREAM_ID;
                end
            end
            S_M1_STD: begin                                    // STD field 2nd byte
                pes_length <= pes_length - 16'd1;
                if (pes_length == 16'd1) state <= S_HUNT;
                else                     state <= S_M1_HDR;
            end

            // ---- Skip remaining optional-header bytes ----
            S_PES_HDR_SKIP: begin
                pes_length <= pes_length - 16'd1;
                if (pes_length == 16'd1) state <= S_HUNT;
                else if (bytes_remaining <= 16'd1) begin
                    if (is_vid_sid) state <= S_VIDEO_DATA;
                    else if (is_mp2_sid) begin first_aud_byte <= 1'b1; state <= S_AUDIO_DATA; end
                    else state <= S_SUBSTREAM_ID;
                end else bytes_remaining <= bytes_remaining - 16'd1;
            end

            // ---- private_stream_1 substream_id: classify audio + start sub-header skip ----
            S_SUBSTREAM_ID: begin
                pes_length <= pes_length - 16'd1;
                if (pes_length == 16'd1) begin
                    state <= S_HUNT;   // substream_id was the only payload byte
                end else if (in_byte[7:5] == 3'b001) begin
                    // Subpicture (subtitle) substream 0x20-0x3F. Intercepted BEFORE
                    // the audio-track filter below. Subpicture has NO sub-header, so
                    // the SPU payload begins with the NEXT byte -> S_SP_DATA directly.
                    if (sp_enable && (in_byte[4:0] == sp_track)) begin
                        first_sp_byte <= 1'b1;
                        state         <= S_SP_DATA;
                    end else begin
                        bytes_remaining <= pes_length - 16'd1;
                        state           <= S_DISCARD;
                    end
                end else if (sp_cd && sp_enable && (sp_track[4] ? (in_byte == 8'h70)
                                                                : (in_byte == {6'd0, sp_track[1:0]}))) begin
                    first_sp_byte <= 1'b1;
                    state         <= S_SP_DATA;
                end else if (aud_drop || in_byte[2:0] != aud_track) begin
                    // Not the selected audio track. A DVD interleaves several audio
                    // substreams (e.g. Matrix AC-3 0x80/0x81/0x82); forwarding all of
                    // them garbles the one in-fabric decoder. Discard this PES.
                    bytes_remaining <= pes_length - 16'd1;
                    state           <= S_DISCARD;
                end else begin
                    aud_ssid_r <= in_byte[2:0];
                    casez (in_byte)
                        8'b1000_0???: begin aud_type_r <= 2'd0; bytes_remaining <= 16'd3; state <= S_AUD_SUBHDR; end // AC-3
                        8'b1000_1???: begin aud_type_r <= 2'd1; bytes_remaining <= 16'd3; state <= S_AUD_SUBHDR; end // DTS
                        8'b1010_0???: begin aud_type_r <= 2'd2; bytes_remaining <= 16'd6; state <= S_AUD_SUBHDR; end // LPCM
                        default:      begin aud_type_r <= 2'd3; bytes_remaining <= pes_length - 16'd1; state <= S_DISCARD; end
                    endcase
                end
            end

            // ---- Skip AC-3/DTS (3) or LPCM (6) sub-header bytes ----
            S_AUD_SUBHDR: begin
                pes_length <= pes_length - 16'd1;
                // Capture the LPCM word-length before the sub-header is discarded.
                // LPCM header = 6 bytes (bytes_remaining 6->1); byte +5 (quant/freq/
                // channels) is in in_byte when bytes_remaining == 2. bits[7:6] =
                // 0=16, 1=20, 2=24-bit. (aud_type_r==2 gates out AC-3/DTS, which
                // also pass through bytes_remaining==2 but carry no such field.)
                if (aud_type_r == 2'd2 && bytes_remaining == 16'd2) begin
                    lpcm_quant_r <= in_byte[7:6];
                    lpcm_nch_r   <= in_byte[2:0];
                    lpcm_fs96_r  <= (in_byte[5:4] == 2'b01);
                    lpcm_bad_r   <= (in_byte[5]) || (in_byte[7:6] == 2'b11);
                end
                // AC-3/DTS sub-header = num_frames, first_access_unit_pointer (2B).
                // The pointer counts from the byte AFTER it (1 = the first payload
                // byte); 0 = no frame starts in this PES. (tools/acmod_scan.py uses
                // the same convention, validated on real discs.)
                if (aud_type_r[1] == 1'b0 && bytes_remaining == 16'd2)
                    fap_hi_r <= in_byte;
                if (pes_length == 16'd1) state <= S_HUNT;       // no audio payload
                else if (bytes_remaining <= 16'd1) begin
                    // rlgn_pend || aud_realign: a realign landing on this very cycle
                    // must still stop an old-track PES (the realign block below
                    // leaves rlgn_pend to this branch when sub_exit is true).
                    if (!(rlgn_pend || aud_realign)) begin
                        first_aud_byte <= 1'b1;
                        state <= S_AUDIO_DATA;
                    end else if (aud_ssid_r != aud_track) begin
                        // an OLD-track PES whose substream matched before the
                        // switch: its payload must not reach the reset ring
                        rlgn_pend       <= 1'b1;
                        bytes_remaining <= pes_length - 16'd1;
                        state           <= S_DISCARD;
                    end else if (aud_type_r[1] != 1'b0) begin
                        // LPCM: payload starts on a sample boundary -- forward as is
                        rlgn_pend      <= 1'b0;
                        first_aud_byte <= 1'b1;
                        state          <= S_AUDIO_DATA;
                    end else if ({fap_hi_r, in_byte} == 16'd0 ||
                                 {fap_hi_r, in_byte} > pes_length - 16'd1) begin
                        // no access unit starts here (or a nonsensical pointer):
                        // drop this PES's payload and wait for the next one
                        rlgn_pend       <= 1'b1;
                        bytes_remaining <= pes_length - 16'd1;
                        state           <= S_DISCARD;
                    end else if ({fap_hi_r, in_byte} == 16'd1) begin
                        rlgn_pend      <= 1'b0;             // frame starts right here
                        first_aud_byte <= 1'b1;
                        state          <= S_AUDIO_DATA;
                    end else begin
                        rlgn_pend       <= 1'b0;             // skip the partial frame
                        bytes_remaining <= {fap_hi_r, in_byte} - 16'd1;
                        state           <= S_AUD_SKIP;
                    end
                end else bytes_remaining <= bytes_remaining - 16'd1;
            end

            // ---- After a realign: skip to the first access unit, then forward ----
            // (the pointer check above guarantees at least one byte remains after)
            S_AUD_SKIP: begin
                pes_length <= pes_length - 16'd1;
                if (bytes_remaining <= 16'd1) begin
                    first_aud_byte <= 1'b1;
                    state          <= S_AUDIO_DATA;
                end else bytes_remaining <= bytes_remaining - 16'd1;
            end

            // ---- System/nav/padding PES: capture 2-byte length, skip payload ----
            S_SYS_LEN_HI: begin pes_len_hi <= in_byte; state <= S_SYS_LEN_LO; end
            S_SYS_LEN_LO: begin
                bytes_remaining <= {pes_len_hi, in_byte};
                if ({pes_len_hi, in_byte} == 16'd0) state <= S_HUNT;  // empty packet
                // private_stream_2 (NAV pack): peek the substream id (PS2 has NO
                // PES optional header - the id is the first payload byte) when
                // either sink is enabled. Everything else: skip by length.
                else if (stream_id_r == 8'hBF && (pci_enable || dsi_enable))
                    state <= S_PS2_SUB;
                else state <= S_DISCARD;
            end

            // ---- private_stream_2 substream id: 0x00 = PCI (nav_pci),
            //      0x01 = DSI (nav_dsi); each routed only if its sink is
            //      enabled, else discarded by length ----
            S_PS2_SUB: begin
                if (bytes_remaining <= 16'd1) state <= S_HUNT;  // id was the last byte
                else begin
                    bytes_remaining <= bytes_remaining - 16'd1;
                    if (in_byte == 8'h00 && pci_enable) begin
                        first_pci_byte <= 1'b1;
                        state <= S_PCI_DATA;
                    end else if (in_byte == 8'h01 && dsi_enable) begin
                        first_dsi_byte <= 1'b1;
                        state <= S_DSI_DATA;
                    end else
                        state <= S_DISCARD;
                end
            end

            // ---- Forward the PCI payload to nav_pci ----
            S_PCI_DATA: begin
                first_pci_byte <= 1'b0;
                if (bytes_remaining <= 16'd1) state <= S_HUNT;
                else bytes_remaining <= bytes_remaining - 16'd1;
            end

            // ---- Forward the DSI payload to nav_dsi ----
            S_DSI_DATA: begin
                first_dsi_byte <= 1'b0;
                if (bytes_remaining <= 16'd1) state <= S_HUNT;
                else bytes_remaining <= bytes_remaining - 16'd1;
            end

            // ---- Forward elementary stream payloads ----
            S_VIDEO_DATA: begin
                mark_pending <= 1'b0;                      // the first payload byte carried the mark
                vid_hist   <= {vid_hist[23:0], in_byte};   // track forwarded bytes
                pes_length <= pes_length - 16'd1;
                if (pes_length == 16'd1) begin
                    // End of this video PES. If it ended on a sequence_end_code,
                    // flush the decoder's last slice with trailing filler.
                    if (seqend_at_pes_end) begin
                        flush_cnt <= VID_FLUSH_LEN;
                        state     <= S_VID_FLUSH;
                    end else
                        state <= S_HUNT;
                end
            end
            S_AUDIO_DATA: begin
                first_aud_byte <= 1'b0;
                pes_length <= pes_length - 16'd1;
                if (pes_length == 16'd1) state <= S_HUNT;
            end
            S_SP_DATA: begin
                first_sp_byte <= 1'b0;
                pes_length <= pes_length - 16'd1;
                if (pes_length == 16'd1) state <= S_HUNT;
            end

            // ---- Raw elementary stream: forward every byte ----
            // Forwarding is handled in the output comb block. Keep watching for
            // a PS pack anyway.
            //
            // DVD-FORK FIX (issue #48): this used to be a TERMINAL state -- once
            // entered there was no way out for the life of the pipe reset. The
            // verdict is taken on the FIRST start code after every load_flush
            // (ever_seen_pack is cleared by pipe_rst_n), so any flush that lands
            // mid-PES on a byte <= 0xB8 latched "this is a raw ES" and from then
            // on shoved PES headers, audio, subpicture and NAV packs at the video
            // decoder: a permanently mis-framed picture with no self-recovery.
            // The in-place mode_switch fallback is exactly such a flush.
            //
            // A genuine bare .m2v cannot contain 00 00 01 BA -- start codes
            // 0xB9-0xFF are system codes and are illegal inside a video
            // elementary stream, and MPEG-2 forbids start-code emulation in the
            // payload -- so this cannot mis-fire on the case the state exists
            // for. The four bytes of the pack code already forwarded are an
            // unknown start code to the decoder, which skips them.
            S_ES_PASS: begin
                if (start_code_detected && (in_byte == 8'hBA)) begin
                    ever_seen_pack  <= 1'b1;      // and lock the ES verdict out
                    stream_id_r     <= in_byte;
                    bytes_remaining <= 16'd9;
                    state           <= S_PACK_SKIP;
                end
            end

            default: state <= S_HUNT;
            endcase
        end

        // Audio realign (see the port). Placed AFTER the FSM step so it wins this
        // cycle's assignments. An old-track payload in flight is dropped: the rest
        // of it would otherwise be the first thing committed to the reset ring.
        if (aud_realign) begin
            if (!sub_exit) rlgn_pend <= 1'b1;   // on sub_exit the FSM branch owns it
            if (state == S_AUDIO_DATA) begin
                if (consume && pes_length == 16'd1) begin
                    state <= S_HUNT;                          // that was its last byte
                end else begin
                    bytes_remaining <= consume ? pes_length - 16'd1 : pes_length;
                    state           <= S_DISCARD;
                end
            end else if (state == S_AUD_SKIP) begin
                // mid-skip of a PES for the previous realign's track: drop it all
                bytes_remaining <= consume ? pes_length - 16'd1 : pes_length;
                state           <= S_DISCARD;
            end
        end
    end
end

endmodule

`default_nettype wire
