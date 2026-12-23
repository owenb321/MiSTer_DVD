//============================================================================
//  dvd/cdda_toc.sv — the linear-stream track table (audio CD, DVD-VR, VCD, flat
//  file), and where the playhead is in it.
//
//  ★ GENERALISED 2026-12-22 (feature/vr-timeline, docs/dvd_vr.md §8). The module
//  keeps its CD name (18 emu.sv sites, benches, checkers), but it now serves any
//  source the Main lays out as one flat stream: a DVD-VR disc's recordings and
//  their chapter marks, a multi-track VCD span, a flat .mpg's exact rate. Format
//  v2 below adds a per-entry RATE (blocks per 10 s) and a recording-start flag;
//  v1 is still accepted, as every entry a recording start with no rate.
//
//  TWO LEVELS, ONE WALK. Skips step ENTRIES (recordings AND marks), so the skip
//  resolver and its burst stacking are the CD's, unchanged. The progress bar, the
//  FF/REW clamp, the clock AND the HUD's n/N span the current RECORDING
//  (cur_start/cur_end, the nearest start-flag entries around the playhead;
//  cur_track/n_tracks count recordings), found by the same sweep with a second
//  register set -- no second read port (see the fit note below).
//
//  WIRE FORMAT v2 (little-endian, the same ioctl index and magic):
//     0..3   magic "CDTC"     4 version (2)     5 kind (0 CD-DA, 1 DVD-VR, 2 VCD, 3 flat)
//     6..7   n_entries (1..1024)                8..11 total_blocks    12..15 reserved
//     16..   entry[n], 8 bytes: start_blk u32 | blk10 u16 (0 = no rate) |
//            flags u8 (bit 0 = recording/track start) | reserved u8
//  Entries ascend; entry 0 is a recording start. kind 3 (flat) uses only the
//  rate: nav_on is low, so emu leaves skips, span and label as they were.
//  Independent statement of the format: tools/lin_toc_ref.py.
//
//  The original v1 notes follow; "track" there means an entry.
//
//  A physical audio CD reaches the core as ONE GIANT WAV (see docs/cdda.md): the
//  Main concatenates the disc's audio sectors behind a synthetic 44-byte RIFF
//  header, so the reader plays it with no CD-specific mode at all. That is what
//  makes playback simple — and it is also why the core has no idea where one
//  track ends and the next begins. This module is the missing half: the Main
//  sends the track boundaries over the generic ioctl-download channel, and this
//  turns the linear playhead back into "track 7 of 12".
//
//  WIRE FORMAT (little-endian, ioctl index CDDA_TOC_INDEX):
//     0..3   magic "CDTC"
//     4      version (1)
//     5      ntracks (1..99)
//     6..7   reserved
//     8..11  total_blocks   — the whole image, so the last track has an end
//     12..   track_start[ntracks], 4 bytes each — 2048-byte block of each
//            track's first audio byte
//
//  ★ NEVER-GARBAGE, the idle_logo rule: the table commits only at download END
//  and only if the magic, the version and the LENGTH all check out. A
//  partially-written track table would send a track skip to a random position,
//  which is worse than having no tracks at all.
//
//  ⚠ AND THE ENTRY RAM IS PART OF THAT, which the first version of this module
//  got wrong. Gating only the header fields at commit is not enough: the entry
//  writes land as the bytes ARRIVE, so a malformed upload still overwrote the
//  starts and left a table that passed every header check while pointing at the
//  wrong blocks. The download START therefore invalidates: a failed upload loses
//  the tracks (HUD hides them, skip is disabled) rather than silently giving
//  wrong ones. Nothing is lost by that — a mount already invalidates, so the
//  "previous table" a double buffer would preserve is never one we would use.
//
//  ★ Block granularity is deliberate. One 2048-byte block is ~12 ms of CD audio,
//  far below anything a listener can notice on a track skip, and it lets every
//  comparison here happen in the reader's own linear-block units with no
//  conversion.
//
//  ⚠⚠ THE TABLE IS READ THROUGH ONE SYNCHRONOUS PORT, AND THAT IS NOT A STYLE
//  CHOICE. The first version read start_ram combinationally at five sites (the
//  scan bounds, prev/next, the notch replay). Quartus cannot map an async-read
//  array to an M10K, so it built all 100x32 bits out of FLOPS plus the address
//  muxes: 3733 ALUTs and 3463 registers, 0 block memory bits, and the design --
//  already at 98% ALM -- FAILED TO FIT (4558 LABs needed, 4191 on the device).
//  This is the same LUT-RAM explosion that once put dvd_iso_reader's parse_buf
//  at 226% ALM. One registered read port, walked one entry per cycle, is what
//  makes it an M10K.
//
//  The walk is free: the playhead moves ~86 blocks/second and there are at most
//  99 tracks, so a full pass settles thousands of times faster than the answer
//  can go stale. Reading entries k, k-1 and k-2 as the address advances gives
//  the current track's bounds AND its neighbours' starts from that single port.
//============================================================================

`timescale 1ns/1ps
`default_nettype none

module cdda_toc #(
    parameter [15:0] TOC_INDEX = 16'd250   // clear of PSX's 251
)(
    input  wire        clk,
    input  wire        rst_n,

    // generic ioctl download (hps_io)
    input  wire        ioctl_download,
    input  wire        ioctl_wr,
    input  wire [26:0] ioctl_addr,
    input  wire  [7:0] ioctl_dout,
    input  wire [15:0] ioctl_index,

    // cleared whenever a new image is mounted: a table belongs to ONE disc.
    input  wire        mount,

    // the reader's linear playhead, in 2048-byte blocks
    input  wire [31:0] lin_blk,

    output reg         toc_valid,
    output reg  [1:0]  kind,           // 0 CD-DA, 1 DVD-VR, 2 VCD, 3 flat
    output wire        nav_on,         // valid && kind != flat: skips, span, label
    // HUD-facing RECORDING numbers ("TT 2/6" on a VR disc; on a CD or VCD every
    // entry is a recording, so these are the track numbers as before). Chapter
    // marks are skip stops but are NOT counted here (the maintainer, 2026-12-22:
    // number titles, not stops). The HUD prints two digits (bin2bcd99), so these
    // SATURATE at 99; skips work on the full 10-bit entry index regardless.
    output wire [7:0]  n_tracks,       // recordings in the table
    output wire [7:0]  cur_track,      // 1-based recording; 0 while unresolved
    // The CURRENT RECORDING's bounds (on a CD every entry is one, so this is the
    // track): the span the bar, the clamp and the clock use.
    output wire [31:0] cur_start,      // first block of the current recording
    output wire [31:0] cur_end,        // first block AFTER it (next start, or the end)
    output wire [15:0] cur_blk10,      // its rate, blocks per 10 s; 0 = none sent

    // ---- track skip -------------------------------------------------------
    // The resolver lives HERE, not in emu.sv, for the reason flush_ctl.sv,
    // css_detect.sv and dpad_seek.sv were each extracted: emu has no bench, and
    // "where does a track skip land" is exactly the question a hardware round is
    // worst at answering and a testbench is best at.
    input  wire        skip_req,       // 1-cyc: the debounced chapter burst
    input  wire        skip_fwd,       // 1 = next, 0 = previous
    input  wire [4:0]  skip_mag,       // presses in the debounced burst (0 = 1)
    output wire        past_start,     // >~3 s in: Previous restarts this entry first
    output reg         skip_fire,      // 1-cyc: skip_tgt is valid
    output reg  [31:0] skip_tgt        // absolute block to seek to
);

    // ★ 1024 = the user's bound (2026-12-22). The DVD-VR spec is not public and
    // nr_of_programs is a 16-bit field, so no format maximum could be confirmed;
    // 1024 covers the commonly cited 999 programs. The MAIN truncates past it and
    // logs it (dvd_lin_toc.cpp); this module refuses an n above it outright.
    localparam integer MAXT = 1024;
    // ~3 s at 86.13 blocks/s (CD): the window in which "previous" means the
    // previous entry rather than the start of this one. With a rate it scales.
    localparam [31:0] RESTART_BLK = 32'd258;

    // {start flag, blk10, start_blk}
    reg [48:0] ent_ram [0:MAXT-1];
    reg [31:0] total_blk;
    reg [10:0] n_ent;                  // 1..1024

    // ---- download capture --------------------------------------------------
    reg        dl_prev, idx_q, mg_ok, ver_ok, ver2;
    reg [7:0]  b5, b6, b7;
    reg [31:0] tot_raw;
    reg [31:0] word;
    reg [15:0] bk;
    reg [26:0] last_addr;
    reg        ram_we;
    reg [9:0]  ram_wa;
    reg [48:0] ram_wd;

    wire dl_here = ioctl_download & idx_q;
    // v1: 12-byte header, 4-byte entries; v2: 16 and 8. The version byte (4)
    // always arrives before the first entry byte, so ver2 is settled by then.
    wire [26:0] hdr_len  = ver2 ? 27'd16 : 27'd12;
    wire        in_body  = (ioctl_addr >= hdr_len);
    wire [26:0] body_off = ioctl_addr - hdr_len;
    wire [9:0]  ent_i    = ver2 ? body_off[12:3] : body_off[11:2];
    wire [2:0]  ent_b    = ver2 ? body_off[2:0]  : {1'b0, body_off[1:0]};
    wire        ent_in   = ver2 ? (body_off[26:13] == 14'd0) : (body_off[26:12] == 15'd0);

    // The entry count and kind each version declares, and the exact byte count
    // that implies. A download of any other length is refused wholesale.
    wire [15:0] n_raw    = ver2 ? {b7, b6} : {8'd0, b5};
    wire [26:0] want_len = ver2 ? (27'd16 + ({11'd0, n_raw} << 3))
                                : (27'd12 + ({11'd0, n_raw} << 2));

    always @(posedge clk) if (ram_we) ent_ram[ram_wa] <= ram_wd;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            dl_prev <= 1'b0; idx_q <= 1'b0; mg_ok <= 1'b0; ver_ok <= 1'b0; ver2 <= 1'b0;
            b5 <= 8'd0; b6 <= 8'd0; b7 <= 8'd0;
            tot_raw <= 32'd0; word <= 32'd0; bk <= 16'd0; last_addr <= 27'd0;
            ram_we <= 1'b0; ram_wa <= 10'd0; ram_wd <= 49'd0;
            toc_valid <= 1'b0; kind <= 2'd0; n_ent <= 11'd0; total_blk <= 32'd0;
        end else begin
            dl_prev <= ioctl_download;
            ram_we  <= 1'b0;

            // A new disc invalidates the old disc's tracks immediately.
            if (mount) begin toc_valid <= 1'b0; n_ent <= 11'd0; end

            if (ioctl_download & ~dl_prev) begin
                // hps_io latches ioctl_index BEFORE raising download
                idx_q     <= (ioctl_index == TOC_INDEX);
                mg_ok     <= 1'b0; ver_ok <= 1'b0; ver2 <= 1'b0;
                b5 <= 8'd0; b6 <= 8'd0; b7 <= 8'd0; tot_raw <= 32'd0;
                last_addr <= 27'd0;
                // ⚠ Invalidate up front: the entry RAM is about to be written
                // byte by byte, so from here until a clean commit the table is
                // NOT trustworthy. See the never-garbage note in the header.
                if (ioctl_index == TOC_INDEX) begin
                    toc_valid <= 1'b0;
                    n_ent     <= 11'd0;
                end
            end

            if (ioctl_wr & dl_here) begin
                last_addr <= ioctl_addr;
                case (ioctl_addr)
                    27'd0: mg_ok  <= (ioctl_dout == "C");
                    27'd1: mg_ok  <= mg_ok & (ioctl_dout == "D");
                    27'd2: mg_ok  <= mg_ok & (ioctl_dout == "T");
                    27'd3: mg_ok  <= mg_ok & (ioctl_dout == "C");
                    27'd4: begin
                               ver_ok <= (ioctl_dout == 8'd1) || (ioctl_dout == 8'd2);
                               ver2   <= (ioctl_dout == 8'd2);
                           end
                    27'd5: b5 <= ioctl_dout;
                    27'd6: b6 <= ioctl_dout;
                    27'd7: b7 <= ioctl_dout;
                    27'd8:  tot_raw[7:0]   <= ioctl_dout;
                    27'd9:  tot_raw[15:8]  <= ioctl_dout;
                    27'd10: tot_raw[23:16] <= ioctl_dout;
                    27'd11: tot_raw[31:24] <= ioctl_dout;
                    default: ;
                endcase

                // Entries: assemble little-endian, write on the last used byte.
                if (in_body && ent_in) begin
                    case (ent_b)
                        3'd0: word[7:0]   <= ioctl_dout;
                        3'd1: word[15:8]  <= ioctl_dout;
                        3'd2: word[23:16] <= ioctl_dout;
                        3'd3: if (ver2) word[31:24] <= ioctl_dout;
                              else begin                   // v1: a start, no rate
                                  ram_we <= 1'b1; ram_wa <= ent_i;
                                  ram_wd <= {1'b1, 16'd0, ioctl_dout, word[23:0]};
                              end
                        3'd4: bk[7:0]  <= ioctl_dout;
                        3'd5: bk[15:8] <= ioctl_dout;
                        3'd6: begin
                                  ram_we <= 1'b1; ram_wa <= ent_i;
                                  ram_wd <= {ioctl_dout[0], bk, word};
                              end
                        default: ;                         // byte 7 reserved
                    endcase
                end
            end

            // ---- commit, only if EVERYTHING checks out ----------------------
            if (~ioctl_download & dl_prev & idx_q) begin
                if (mg_ok && ver_ok && n_raw != 16'd0 && n_raw <= MAXT[15:0] &&
                    (last_addr + 27'd1) == want_len && tot_raw != 32'd0)
                begin
                    n_ent     <= n_raw[10:0];
                    total_blk <= tot_raw;
                    kind      <= ver2 ? b5[1:0] : 2'd0;
                    toc_valid <= 1'b1;
                end
                // else: keep whatever was there. A bad upload changes nothing.
            end
        end
    end

    assign nav_on = toc_valid && (kind != 2'd3);

    // ---- the walk: one sync read port serves both levels --------------------
    // ra sweeps 0..n_ent. `rd` is ent_ram[ra_q] one cycle later, with rd_p
    // trailing it, so at ra_q == k we hold entry k (its successor's start) and
    // entry k-1 -- everything entry k-1 needs, from ONE port.
    reg [10:0] ra, ra_q;
    reg [48:0] rd, rd_p;

    always @(posedge clk) begin
        rd   <= ent_ram[ra[9:0]];
        ra_q <= ra;
        rd_p <= rd;
    end

    // Entry index under evaluation this cycle, and its bounds. The LAST entry's
    // upper bound is the image end -- there is no entry[n] to read.
    wire [9:0]  ev_i    = ra_q[9:0] - 10'd1;
    wire        ev_ok   = toc_valid && (ra_q >= 11'd1) && (ra_q <= n_ent);
    wire        ev_last = (ra_q == n_ent);
    wire [31:0] ev_lo   = rd_p[31:0];
    wire [31:0] ev_hi   = ev_last ? total_blk : rd[31:0];
    wire        ev_rec  = rd_p[48];
    wire [15:0] ev_b10  = rd_p[47:32];

    reg [10:0] cur_ent;                // 1-based entry; 0 = unresolved
    reg [31:0] s_lo;                   // current ENTRY's start (Previous's restart)
    // Recording level, committed once per sweep from the w_* accumulators.
    reg [31:0] r_lo, r_hi, w_lo, w_hi;
    reg [15:0] r_b10, w_b10;
    reg        w_hi_ok;
    // Recording NUMBERS, from the same sweep: starts seen so far (w_cnt) and the
    // count at the last start at or before the playhead (w_cur).
    reg [10:0] r_cnt, r_cur, w_cnt, w_cur;

    // This entry's contribution to the recording-level sweep. A start at or
    // before the playhead is the best candidate so far (entries ascend); the
    // first start past it closes the recording.
    wire        rec_le  = ev_rec && (ev_lo <= lin_blk);
    wire        rec_gt  = ev_rec && (ev_lo >  lin_blk) && !w_hi_ok;
    wire [31:0] n_lo    = rec_le ? ev_lo  : w_lo;
    wire [15:0] n_b10   = rec_le ? ev_b10 : w_b10;
    wire [31:0] n_hi    = rec_gt ? ev_lo  : w_hi;
    wire        n_hi_ok = w_hi_ok | rec_gt;
    wire [10:0] n_cnt   = w_cnt + {10'd0, ev_rec};
    wire [10:0] n_cur   = rec_le ? n_cnt : w_cur;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ra <= 11'd0; cur_ent <= 11'd0; s_lo <= 32'd0;
            r_lo <= 32'd0; r_hi <= 32'd0; r_b10 <= 16'd0;
            w_lo <= 32'd0; w_hi <= 32'd0; w_b10 <= 16'd0; w_hi_ok <= 1'b0;
            r_cnt <= 11'd0; r_cur <= 11'd0; w_cnt <= 11'd0; w_cur <= 11'd0;
        end else begin
            if (!toc_valid) begin
                ra <= 11'd0; cur_ent <= 11'd0;
                r_lo <= 32'd0; r_hi <= 32'd0; r_b10 <= 16'd0;
                w_lo <= 32'd0; w_hi <= 32'd0; w_b10 <= 16'd0; w_hi_ok <= 1'b0;
                r_cnt <= 11'd0; r_cur <= 11'd0; w_cnt <= 11'd0; w_cur <= 11'd0;
            end else begin
                ra <= (ra >= n_ent) ? 11'd0 : (ra + 11'd1);
                if (ev_ok) begin
                    if (lin_blk >= ev_lo && lin_blk < ev_hi) begin
                        cur_ent <= {1'b0, ev_i} + 11'd1;
                        s_lo    <= ev_lo;
                    end
                    if (ev_last) begin
                        // end of a sweep: publish, and start the next one clean
                        r_lo  <= n_lo;
                        r_hi  <= n_hi_ok ? n_hi : total_blk;
                        r_b10 <= n_b10;
                        r_cnt <= n_cnt; r_cur <= n_cur;
                        w_lo <= 32'd0; w_hi <= 32'd0; w_b10 <= 16'd0; w_hi_ok <= 1'b0;
                        w_cnt <= 11'd0; w_cur <= 11'd0;
                    end else begin
                        w_lo <= n_lo; w_hi <= n_hi; w_b10 <= n_b10; w_hi_ok <= n_hi_ok;
                        w_cnt <= n_cnt; w_cur <= n_cur;
                    end
                end
            end
        end
    end

    // ⚠ "Previous" restarts the CURRENT entry unless you are near its start --
    // what every CD player does, and what makes a double-press mean "the one
    // before". Exported so emu's HUD burst projection counts with the SAME rule.
    // ~3 s: 258 blocks is 3 s only at the CD rate; with a rate the window is
    // blk10 x 5/16 blocks = 3.1 s (a shift-add, no multiplier). On a 1.5 Mbps
    // recording 258 blocks would be ~2.8 s, on a 10 Mbps one ~0.4 s.
    wire [31:0] restart_blk = (r_b10 != 16'd0)
                            ? ({16'd0, r_b10} >> 2) + ({16'd0, r_b10} >> 4)
                            : RESTART_BLK;
    assign past_start = ((lin_blk - s_lo) > restart_blk);

    // ★ A BURST STACKS, like DVD chapter skips (user report 2026-09-11). emu's
    // debounce counts the presses into chap_mag; this resolves "N entries" to an
    // entry INDEX, and the walk above delivers that entry's start. The table has
    // ONE read port, so an arbitrary entry is captured when the sweep reaches it:
    // at most two passes (~2,050 clocks at 1024 entries, 76 us), which nothing
    // can see after a 500 ms debounce.
    //   next  x N : cur + N; past the last entry = the disc's end (as for one press)
    //   prev  x N : the restart of the current entry counts as the first step when
    //               past_start, then one entry per press; clamps at entry 1
    wire [9:0]  cur_i   = (cur_ent != 11'd0) ? (cur_ent[9:0] - 10'd1) : 10'd0;
    wire [9:0]  last_i  = n_ent[9:0] - 10'd1;        // n_ent=1024 wraps to 1023: right
    wire [5:0]  mag1    = (skip_mag == 5'd0) ? 6'd1 : {1'b0, skip_mag};
    wire [10:0] fwd_sum = {1'b0, cur_i} + {5'd0, mag1};
    wire        fwd_end = (fwd_sum > {1'b0, last_i});
    wire [5:0]  back    = past_start ? (mag1 - 6'd1) : mag1;
    wire [9:0]  prev_i  = ({4'd0, back} >= cur_i) ? 10'd0 : (cur_i - {4'd0, back});

    reg         pend;                  // a resolved index is waiting for the walk
    reg  [9:0]  pend_i;
    reg  [11:0] pend_age;              // give up after ~two full sweeps

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            skip_fire <= 1'b0;
            skip_tgt  <= 32'd0;
            pend      <= 1'b0;
            pend_i    <= 10'd0;
            pend_age  <= 12'd0;
        end else begin
            skip_fire <= 1'b0;
            if (!toc_valid) begin
                pend <= 1'b0;
            end else if (skip_req) begin
                if (skip_fwd && fwd_end) begin
                    skip_fire <= 1'b1;
                    skip_tgt  <= total_blk;
                    pend      <= 1'b0;
                end else begin
                    pend     <= 1'b1;
                    pend_i   <= skip_fwd ? fwd_sum[9:0] : prev_i;
                    pend_age <= 12'd0;
                end
            end else if (pend) begin
                if (ev_ok && (ev_i == pend_i)) begin
                    skip_fire <= 1'b1;
                    skip_tgt  <= ev_lo;
                    pend      <= 1'b0;
                end else if (pend_age == 12'd4095)
                    pend <= 1'b0;
                else
                    pend_age <= pend_age + 12'd1;
            end
        end
    end

    assign cur_start = r_lo;
    assign cur_end   = r_hi;
    assign cur_blk10 = r_b10;
    assign n_tracks  = (r_cnt > 11'd99) ? 8'd99 : r_cnt[7:0];
    assign cur_track = (r_cur > 11'd99) ? 8'd99 : r_cur[7:0];

endmodule

`default_nettype wire
