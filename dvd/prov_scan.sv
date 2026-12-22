//============================================================================
//  prov_scan.sv — the PROVISIONAL clock anchor after a flush: the PTS of the
//  picture the vld will actually accept first, read off the byte stream.
//
//  DVD-FORK FIX (2026-12-21, docs/dvd_vr.md "A/V after a seek").
//
//  THE DEFECT. disp_sched anchors the STC provisionally on a parse-front PTS
//  after every flush; audio is primed, stale-skipped and latched against that
//  clock until the first TAGGED pickup re-anchors it to the picture on screen.
//  It used the FIRST video PTS after the flush. On a DVD that is the VOBU's
//  I-frame, so it was right. On a stream that carries a PTS on (almost) every
//  picture -- a DVD-VR recorder disc, an ffmpeg .mpg -- a flat-file seek lands
//  mid-GOP, the first PTS belongs to a P or B that the vld's post-flush realign
//  DROPS (rtl/mpeg2/vld.v: nothing until the first I), and it is up to a GOP
//  EARLIER than the I that is actually shown first. The first tagged pickup then
//  moved the clock FORWARD by that much, after audio had already latched against
//  the early clock: audio played late by the difference, and nothing pulled it
//  back until the next discontinuity. MEASURED on a DVD-VR disc: +190..+440 ms
//  after every seek, and after every 480<->240 raster switch (whose re-align IS
//  a seek); a DVD VOB seeked the same way: +33 ms.
//
//  THE RULE. Mirror the vld's realign rule on the byte stream: the first
//  picture it accepts after a flush is the first I. Find that picture's start
//  code (00 00 01 00, picture_coding_type in the 6th byte) and take the PTS the
//  MPEG rule gives it -- the latest mark at or before its start code that no
//  earlier picture claimed (dvd/pts_assoc.sv, tools/pts_map.py). Marks travel
//  through mpeg2video's pairing queues and can land a little after their byte,
//  so the decision waits until no mark at or before the I is still waiting for
//  its PTS (mrk_*), or a stamp past the I arrives.
//
//  ★ WHY THE BYTE STREAM AND NOT THE DECODER. The tag the vld/picbuf attach to
//  the first accepted picture would be the obvious source, but it closes a loop:
//  emu's display pickup-hold opens on aud_caught, which needs the STC anchored,
//  and a picbuf still holding a pre-flush picture cannot reach the new I's
//  update until a pickup. The old anchor never had that dependency and this one
//  must not either: it reads only the bytes entering the VBUF.
//
//  FALLBACKS (each lands LATE, never early: a late provisional clock only makes
//  the audio wait for its PTS, an early one makes it play late).
//    - the I carries no mark of its own -> the next stamp after it.
//    - no I within RA_CAP picture headers (the vld's own give-up) -> next stamp.
//  A stream with no PTS at all never anchors here, exactly as before.
//
//  gap_bypass is high until the anchor is decided: pts_assoc's stamp rate limit
//  (one stamp per 64 KB) would otherwise refuse the I's own stamp after the
//  first stamp went to a dropped picture, and the first picture shown would
//  reach the display untagged -- the release would then wait for a later tagged
//  pickup with the clock already past the latched audio.
//
//  Positions are modular (PW bits, the MSB-of-difference compare pts_assoc
//  uses). No `function`, no N'(expr) cast: Quartus 17 miscompiles both silently.
//============================================================================
`default_nettype none
module prov_scan #(
    parameter int       PW     = 29,
    parameter [5:0]     RA_CAP = 6'd48     // = vld.v RA_CAP: the realign give-up
) (
    input  wire          clk,
    input  wire          rst_n,            // vbuf_rst: active LOW, every VBUF flush
    // the byte stream entering the VBUF, and each byte's own position
    input  wire  [7:0]   data,
    input  wire          valid,
    input  wire [PW-1:0] pos,
    // mpeg2video's paired stamps (every mark, BEFORE pts_assoc's rate limit)
    input  wire          stamp_valid,
    input  wire [32:0]   stamp_pts,
    input  wire [PW-1:0] stamp_pos,
    // a mark that has not been paired with its PTS yet: the oldest one's position
    input  wire          mrk_pending,
    input  wire [PW-1:0] mrk_head_pos,
    // to disp_sched (prov_*) and pts_assoc
    output logic         prov_valid,       // one clk
    output logic [32:0]  prov_pts,
    output wire          gap_bypass,
    output logic [1:0]   dbg_route         // 0 none yet, 1 the I's own tag, 2 a fallback
);
    // a <= b, modular
    localparam [1:0] S_SEEK = 2'd0, S_WAIT = 2'd1, S_FALL = 2'd2, S_DONE = 2'd3;
    logic [1:0]    state;
    logic [7:0]    sr0, sr1, sr2, sr3, sr4;    // the five bytes before this one
    logic [5:0]    n_hdr;
    logic          prev_v;                     // a picture start code seen since the flush
    logic [PW-1:0] prev_pos;                   // ... the latest one before the I
    logic [PW-1:0] i_pos;
    logic          cand_v;
    logic [32:0]   cand_pts;

    assign gap_bypass = (state != S_DONE);

    // the picture header whose 6th byte is arriving now
    wire           pic_hdr = valid && (sr4 == 8'h00) && (sr3 == 8'h00) &&
                             (sr2 == 8'h01) && (sr1 == 8'h00);
    wire [2:0]     pic_type = data[5:3];       // temporal_reference[1:0], picture_coding_type
    wire [PW-1:0]  hdr_pos  = pos - 5;

    wire [PW-1:0]  d_prev  = prev_pos - stamp_pos;     // stamp <= prev  <=> MSB clear
    wire [PW-1:0]  d_i     = i_pos    - stamp_pos;     // stamp <= I
    wire [PW-1:0]  d_mrk   = i_pos    - mrk_head_pos;  // pending mark <= I
    wire           st_old  = prev_v && !d_prev[PW-1]; // claimed by an earlier picture
    wire           st_le_i = !d_i[PW-1];
    wire           mrk_le_i = mrk_pending && !d_mrk[PW-1];

    always_ff @(posedge clk) begin
        prov_valid <= 1'b0;
        if (!rst_n) begin
            state     <= S_SEEK;
            {sr0, sr1, sr2, sr3, sr4} <= {5{8'hFF}};
            n_hdr     <= 6'd0;
            prev_v    <= 1'b0;
            prev_pos  <= '0;
            i_pos     <= '0;
            cand_v    <= 1'b0;
            cand_pts  <= 33'd0;
            prov_pts  <= 33'd0;
            dbg_route <= 2'd0;
        end else begin
            if (valid) {sr4, sr3, sr2, sr1, sr0} <= {sr3, sr2, sr1, sr0, data};
            case (state)
            S_SEEK: begin
                // the latest unclaimed mark (a late-paired mark behind an earlier
                // picture's start code belongs to that picture, not to the I)
                if (stamp_valid && !st_old) begin
                    cand_v   <= 1'b1;
                    cand_pts <= stamp_pts;
                end
                if (pic_hdr) begin
                    n_hdr <= n_hdr + 6'd1;
                    if (pic_type == 3'd1) begin                  // I_TYPE
                        i_pos <= hdr_pos;
                        state <= S_WAIT;
                    end else begin
                        prev_v   <= 1'b1;
                        prev_pos <= hdr_pos;
                        cand_v   <= 1'b0;                        // claimed by this picture
                        if (n_hdr >= RA_CAP) begin               // the vld gave up too: it
                            i_pos <= hdr_pos;                    // accepts the NEXT picture,
                            state <= S_FALL;                     // so take a stamp past this one
                        end
                    end
                end
            end
            S_WAIT: begin
                if (stamp_valid && st_le_i && !st_old) begin
                    // still at or before the I: it supersedes the candidate (and
                    // may complete the wait below, in the same cycle)
                    cand_v   <= 1'b1;
                    cand_pts <= stamp_pts;
                end
                if ((stamp_valid && !st_le_i) || !mrk_le_i) begin
                    // every mark at or before the I is paired: decide
                    if (stamp_valid && st_le_i && !st_old) begin
                        prov_valid <= 1'b1;  prov_pts <= stamp_pts;
                        dbg_route  <= 2'd1;  state    <= S_DONE;
                    end else if (cand_v) begin
                        prov_valid <= 1'b1;  prov_pts <= cand_pts;
                        dbg_route  <= 2'd1;  state    <= S_DONE;
                    end else if (stamp_valid && !st_le_i) begin  // the next one, past the I
                        // (!st_le_i matters: the wait can end in the cycle an EARLIER
                        // picture's late stamp is paired -- that one is never taken)
                        prov_valid <= 1'b1;  prov_pts <= stamp_pts;
                        dbg_route  <= 2'd2;  state    <= S_DONE;
                    end else
                        state <= S_FALL;                         // the I is untagged
                end
            end
            S_FALL: begin
                // only a stamp PAST i_pos (the untagged I, or the give-up header):
                // a late-paired stamp from before it would land the clock early
                if (stamp_valid && !st_le_i) begin
                    prov_valid <= 1'b1;  prov_pts <= stamp_pts;
                    dbg_route  <= 2'd2;  state    <= S_DONE;
                end
            end
            default: ;                                           // S_DONE until the next flush
            endcase
        end
    end
endmodule
`default_nettype wire
