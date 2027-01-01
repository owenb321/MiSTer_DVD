//============================================================================
//  dvd/toc_store.sv -- the linear-stream track table's STORE: what stays in logic
//  when dvd/cdda_toc.sv moved into the player firmware (dvd/fw/toc.h,
//  docs/firmware_model.md 4b "Sixth module").
//
//  What is here, and why it stayed in logic:
//    - the ioctl capture writer and the 1024 x 49-bit entry RAM: the download
//      arrives at hps_io's byte rate, far faster than a firmware pass;
//    - the commit checks (magic, version, n, exact length, total != 0) that gate
//      toc_valid / kind / n_ent / total_blk -- the never-garbage rule, byte for
//      byte the code cdda_toc.sv had (it is the bench oracle now);
//    - ONE synchronous read port, now addressed by the firmware (OUT_TOC_ADDR ->
//      IN_TOC_LO/HI one cycle later: the nav_dsi / seek_map window pattern);
//    - a 4-bit commit generation (gen), and the thin output stage below.
//  What moved: the sweep (current entry, recording bounds, rate, recording count
//  and number, past_start) and the skip resolver. They now run in C.
//
//  THE OUTPUT STAGE. The firmware's words reach the consumers through here so the
//  timing contract is checked in one benched place, not in emu.sv:
//    - FRESH = toc_valid && the firmware's echoed generation == gen. Until the
//      firmware has published for THIS table, cur_start/cur_end/cur_blk10/
//      cur_track/n_tracks read 0, exactly what cdda_toc showed between a commit
//      and the end of its first sweep (it reset them while !toc_valid). Without it
//      a short download committed inside one firmware pass would show the OLD
//      table's recording for that pass.
//    - past_start is NOT masked: cdda_toc's s_lo survived an invalidation too, and
//      every consumer reads it under toc_nav_on only.
//    - THE SKIP TARGET IS READ FROM THE RAM, not sent by the firmware: a resolved
//      skip is always an entry's start (or the image end), so the firmware points
//      the window at the entry and strobes TOC_FIRE; skip_tgt is that entry's start
//      (TOC_FIRE_END: total_blk). It saves an OUT word, and the target cannot be a
//      value the firmware computed against a table that has since changed: the
//      fire is gated by toc_valid here (a new table drops toc_valid at its
//      download START, long before its commit).
//============================================================================

//
//  THE AUDIO CD's TEXT (docs/cdda.md "Names on screen"). Names come by a second download,
//  TXT_INDEX, and live in entries 128..1023 of the same RAM: an audio CD's table uses 99 at
//  most, so they cost no block RAM. Six bytes an entry (bytes 0-3 in start_blk, 4-5 in
//  blk10), the whole blob, header included; the firmware reads them through the same window
//  (dvd/fw/cdtext.h). tools/cdtext_ref.py states the format.
//    - committed (txt_valid, txt_gen + 1) only if the magic, the version, n >= 1 and the
//      exact length, a multiple of 6, all check out; anything else leaves no text;
//    - a mount clears it, and so does any table that reaches entry 128 (a DVD-VR disc's);
//    - it never touches toc_valid, gen or an entry below 128: a CD plays the same with it.
//============================================================================

`timescale 1ns/1ps
`default_nettype none

module toc_store #(
    parameter [15:0] TOC_INDEX = 16'd250,  // clear of PSX's 251
    parameter [15:0] TXT_INDEX = 16'd249   // an audio CD's names (the header's last section)
)(
    input  wire        clk,
    input  wire        rst_n,

    // generic ioctl download (hps_io)
    input  wire        ioctl_download,
    input  wire        ioctl_wr,
    input  wire [26:0] ioctl_addr,
    input  wire  [7:0] ioctl_dout,
    input  wire [15:0] ioctl_index,

    // the player firmware's own table (a DVD-VR image, dvd/fw/rd_vr.h; docs/firmware_model.md
    // 4q): one strobe a word, in this order: 0 an entry's start; 1 {start flag [26], blk10
    // [25:10], index [9:0]}, which writes the entry; 2 the total; 3 {kind [13:12], n [10:0]},
    // which commits. The firmware built it, so there is nothing to check but the order. Ignored
    // while a download is ours, and once a downloaded table is good (dl_own): the Main's wins,
    // whichever arrives first. Except where word 0 has bit 31 up: a VCD's own tables know its
    // chapters, and the Main's (from the CD's track list) does not (rd_vcd.h).
    input  wire        fw_w,
    input  wire [1:0]  fw_wk,
    input  wire [31:0] fw_wdata,

    // cleared whenever a new image is mounted: a table belongs to ONE disc.
    input  wire        mount,

    output reg         toc_valid,
    output wire        from_main,      // the table came by download: only the Main can send it again (fw_guard)
    output reg  [1:0]  kind,           // 0 CD-DA, 1 DVD-VR, 2 VCD, 3 flat
    output wire        nav_on,         // valid && kind != flat: skips, span, label
    output reg  [10:0] n_ent,          // 1..1024 while valid
    output reg  [31:0] total_blk,
    output reg  [3:0]  gen,            // +1 at every commit
    output reg         txt_valid,      // entries 128.. hold this disc's text
    output reg  [2:0]  txt_gen,        // +1 at every text commit

    // the firmware's window: rdata = {start flag, blk10, start_blk} one cycle later
    input  wire [9:0]  raddr,
    output reg  [48:0] rdata,

    // the firmware's words (io.h OUT_TOC_*, PULSE_TOC_*)
    input  wire [31:0] fw_start,       // OUT_TOC_START: the current recording's first block
    input  wire [31:0] fw_end,         // OUT_TOC_END:   the block after it
    input  wire [31:0] fw_trk,         // OUT_TOC_TRK:   [15:0] blk10 [22:16] cur_track
                                       //   [29:23] n_tracks [30] past_start
    input  wire [3:0]  fw_echo,        // OUT_TOC_ADDR [15:12]: the gen it published for
    input  wire        fw_fire,        // PULSE_TOC_FIRE: skip to the entry at raddr
    input  wire        fw_fire_end,    // PULSE_TOC_FIRE_END: skip to the image end

    // the consumers' view: cdda_toc's output ports, same names and meaning
    output wire        fresh,
    output wire [7:0]  n_tracks,
    output wire [7:0]  cur_track,
    output wire [31:0] cur_start,
    output wire [31:0] cur_end,
    output wire [15:0] cur_blk10,
    output wire        past_start,
    output wire        skip_fire,
    output wire [31:0] skip_tgt
);

    // ★ 1024 = the user's bound (2026-12-22; dvd/cdda_toc.sv has the reasoning).
    localparam integer MAXT = 1024;

    // {start flag, blk10, start_blk}
    reg [48:0] ent_ram [0:MAXT-1];

    // ---- download capture (verbatim from dvd/cdda_toc.sv) ----------------------
    reg        dl_prev, idx_q, mg_ok, ver_ok, ver2;
    reg        dl_own;                 // the table came by download, and is this disc's
    reg [7:0]  b5, b6, b7;
    reg [31:0] tot_raw;
    reg [31:0] word;
    reg [15:0] bk;
    reg [26:0] last_addr;
    reg        ram_we;
    reg [9:0]  ram_wa;
    reg [48:0] ram_wd;

    // the text download: its index, still good, the byte within an entry, the entry, the
    // declared length
    reg        txt_q, txt_ok;
    reg [2:0]  tb;
    reg [9:0]  te;
    reg [15:0] txt_len;
    wire       txt_here = ioctl_download & txt_q;
    // ram_we one cycle on: whatever wrote, a table entry up there is not text
    reg        ram_txt;
    wire       over_txt = ram_we & ~ram_txt & |ram_wa[9:7];

    wire dl_here = ioctl_download & idx_q;
    wire fw_take = (fw_wk == 2'd0) && fw_wdata[31];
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

    // ONE synchronous read port: the M10K rule (cdda_toc.sv's header has the
    // 3,733-ALUT story of the async-read version that failed to fit).
    always @(posedge clk) begin
        if (ram_we) ent_ram[ram_wa] <= ram_wd;
        rdata <= ent_ram[raddr];
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            dl_prev <= 1'b0; idx_q <= 1'b0; mg_ok <= 1'b0; ver_ok <= 1'b0; ver2 <= 1'b0;
            b5 <= 8'd0; b6 <= 8'd0; b7 <= 8'd0;
            tot_raw <= 32'd0; word <= 32'd0; bk <= 16'd0; last_addr <= 27'd0;
            ram_we <= 1'b0; ram_wa <= 10'd0; ram_wd <= 49'd0;
            toc_valid <= 1'b0; kind <= 2'd0; n_ent <= 11'd0; total_blk <= 32'd0;
            gen <= 4'd0; dl_own <= 1'b0;
            txt_q <= 1'b0; txt_ok <= 1'b0; tb <= 3'd0; te <= 10'd0; txt_len <= 16'd0;
            txt_valid <= 1'b0; txt_gen <= 3'd0; ram_txt <= 1'b0;
        end else begin
            dl_prev <= ioctl_download;
            ram_we  <= 1'b0;
            ram_txt <= 1'b0;

            // A new disc invalidates the old disc's tracks immediately.
            if (mount) begin toc_valid <= 1'b0; n_ent <= 11'd0; dl_own <= 1'b0; end
            if (mount | over_txt) begin txt_valid <= 1'b0; txt_ok <= 1'b0; end

            if (ioctl_download & ~dl_prev) begin
                // hps_io latches ioctl_index BEFORE raising download
                idx_q     <= (ioctl_index == TOC_INDEX);
                mg_ok     <= 1'b0; ver_ok <= 1'b0; ver2 <= 1'b0;
                b5 <= 8'd0; b6 <= 8'd0; b7 <= 8'd0; tot_raw <= 32'd0;
                last_addr <= 27'd0;
                txt_q     <= (ioctl_index == TXT_INDEX);
                if (ioctl_index == TXT_INDEX) begin
                    txt_valid <= 1'b0; txt_ok <= 1'b1; tb <= 3'd0; te <= 10'd128; txt_len <= 16'd0;
                end
                // ⚠ Invalidate up front: the entry RAM is about to be written
                // byte by byte, so from here until a clean commit the table is
                // NOT trustworthy (cdda_toc.sv's never-garbage note).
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

            // ---- the text, six bytes an entry --------------------------------
            if (ioctl_wr & txt_here) begin
                last_addr <= ioctl_addr;
                case (ioctl_addr)
                    27'd0: if (ioctl_dout != "C") txt_ok <= 1'b0;
                    27'd1: if (ioctl_dout != "D") txt_ok <= 1'b0;
                    27'd2: if (ioctl_dout != "T") txt_ok <= 1'b0;
                    27'd3: if (ioctl_dout != "X") txt_ok <= 1'b0;
                    27'd4: if (ioctl_dout != 8'd1) txt_ok <= 1'b0;
                    27'd5: if (ioctl_dout == 8'd0) txt_ok <= 1'b0;
                    27'd6: txt_len[7:0]  <= ioctl_dout;
                    27'd7: txt_len[15:8] <= ioctl_dout;
                    default: ;
                endcase
                tb <= (tb == 3'd5) ? 3'd0 : tb + 3'd1;
                case (tb)
                    3'd0: word[7:0]   <= ioctl_dout;
                    3'd1: word[15:8]  <= ioctl_dout;
                    3'd2: word[23:16] <= ioctl_dout;
                    3'd3: word[31:24] <= ioctl_dout;
                    3'd4: bk[7:0]     <= ioctl_dout;
                    default: begin
                        // te is 0 past entry 1023: too long, and nothing below 128 is touched
                        if (te[9:7] == 3'd0) txt_ok <= 1'b0;
                        else begin
                            ram_we <= 1'b1; ram_wa <= te; ram_txt <= 1'b1;
                            ram_wd <= {1'b0, ioctl_dout, bk[7:0], word};
                            te <= te + 10'd1;
                        end
                    end
                endcase
            end
            if (fw_w & txt_here) txt_ok <= 1'b0;       // word was shared: the text is not whole
            if (~ioctl_download & dl_prev & txt_q) begin
                txt_q <= 1'b0;
                if (txt_ok && tb == 3'd0 && (last_addr + 27'd1) == {11'd0, txt_len} && !mount) begin
                    txt_valid <= 1'b1;
                    txt_gen   <= txt_gen + 3'd1;
                end
            end

            // ---- the firmware's writes ---------------------------------------
            if (fw_w && (!dl_own || fw_take) && !dl_here && !(dl_prev && idx_q)) begin
                case (fw_wk)
                    2'd0: begin
                              word   <= {1'b0, fw_wdata[30:0]};
                              dl_own <= 1'b0;      // already, or taken
                          end
                    2'd1: begin
                              ram_we <= 1'b1; ram_wa <= fw_wdata[9:0];
                              ram_wd <= {fw_wdata[26:10], word};
                          end
                    2'd2: tot_raw <= fw_wdata;
                    2'd3: begin
                              n_ent     <= fw_wdata[10:0];
                              total_blk <= tot_raw;
                              kind      <= fw_wdata[13:12];
                              toc_valid <= 1'b1;
                              gen       <= gen + 4'd1;
                          end
                endcase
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
                    dl_own    <= 1'b1;
                    gen       <= gen + 4'd1;
                end
                // else: keep whatever was there. A bad upload changes nothing.
            end
        end
    end

    assign from_main = dl_own;
    assign nav_on = toc_valid && (kind != 2'd3);

    // ---- the output stage ------------------------------------------------------
    assign fresh      = toc_valid && (fw_echo == gen);
    assign cur_start  = fresh ? fw_start : 32'd0;
    assign cur_end    = fresh ? fw_end   : 32'd0;
    assign cur_blk10  = fresh ? fw_trk[15:0] : 16'd0;
    assign cur_track  = fresh ? {1'b0, fw_trk[22:16]} : 8'd0;   // <= 99: seven bits
    assign n_tracks   = fresh ? {1'b0, fw_trk[29:23]} : 8'd0;
    assign past_start = fw_trk[30];
    assign skip_fire  = (fw_fire | fw_fire_end) & toc_valid;
    assign skip_tgt   = fw_fire_end ? total_blk : rdata[31:0];

endmodule

`default_nettype wire
