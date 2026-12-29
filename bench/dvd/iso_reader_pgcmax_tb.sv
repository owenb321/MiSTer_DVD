`include "bench/dvd/reader_fw_mods.svh"   // the CPU box behind reader_fw.svh
// iso_reader_pgc_tb.sv - PGC / cell-timeline playback test for
// dvd/dvd_iso_reader.sv (roadmap Phase 7).
// iso_reader_pgcmax_tb -- phase 3 job 2 at the spec maximum (docs/firmware_model.md §4e).
//
// One VTS PGC at the reader's bounds: 255 cells (nr_of_cells is one byte), 511 commands
// (the walk's 16-bit sum guard; 170 pre + 170 post + 171 cell), a 99-entry program map,
// the full audio/subpicture control tables and palette. The PGC spans six sectors, so the
// walk crosses sector ends inside the command table and the cell table. Checks every
// output count and the derived values (title seconds with the frame round-up, the cell
// starts, the command counts), and reports each firmware job's open cycles: the number
// the jump-latency budget is judged on (27 MHz clk_sys).
module iso_reader_pgcmax_tb;
    localparam NSEC = 32;
    localparam IMG_BYTES = NSEC*2048;
    localparam NCELL = 255, NPRE = 170, NPOST = 170, NCC = 171, NPGM = 99;
    localparam PGC = 22*2048 + 16;                    // PGC byte address in the image
    localparam CMDT = 236, PMAP = CMDT + 8 + 8*(NPRE+NPOST+NCC), CPB = PMAP + 100;

    reg clk = 0, rst_n = 0, start = 0;
    reg [63:0] file_size = 0;
    wire [31:0] sd_lba; wire sd_rd;
    reg sd_ack = 0; reg [13:0] sd_buff_addr = 0; reg [7:0] sd_buff_dout = 0; reg sd_buff_wr = 0;
    wire [7:0] stream_data; wire stream_valid;
    reg [7:0] img [0:IMG_BYTES-1];

    wire pal_we; wire [3:0] pal_waddr; wire [31:0] pal_wdata;
    wire cmd_we; wire [11:0] cmd_waddr; wire [7:0] cmd_wdata;
    wire [7:0] cmd_nr_pre, cmd_nr_post, cmd_nr_cell, cell_count;
    wire pm_we; wire [6:0] pm_waddr; wire [7:0] pm_wdata;
    wire cellf_we, cellf_lwe; wire [7:0] cellf_idx; wire [31:0] cellf_rbn, cellf_last;
    wire [15:0] cellf_secs, title_secs; wire pgc_ctl_we;

    integer n_pal = 0, n_cmd = 0, n_pm = 0, n_cf = 0, n_cl = 0, n_ctl = 0, errors = 0;
    integer cmd_bad = 0, cf_bad = 0, pm_bad = 0;
    always @(posedge clk) begin
        if (pal_we) n_pal = n_pal + 1;
        if (pgc_ctl_we) n_ctl = n_ctl + 1;
        if (cmd_we) begin
            if (cmd_waddr !== n_cmd[11:0] || cmd_wdata !== img[PGC+CMDT+8+n_cmd]) cmd_bad = cmd_bad + 1;
            n_cmd = n_cmd + 1;
        end
        if (pm_we) begin
            if (pm_waddr !== n_pm[6:0] || pm_wdata !== n_pm[7:0] + 8'd1) pm_bad = pm_bad + 1;
            n_pm = n_pm + 1;
        end
        if (cellf_we) begin       // cell i starts at 6*i s (5 s + 24 f rounds up to 6)
            if (cellf_idx !== n_cf[7:0] || cellf_secs !== 6*n_cf) cf_bad = cf_bad + 1;
            n_cf = n_cf + 1;
        end
        if (cellf_lwe) n_cl = n_cl + 1;
    end

    `include "bench/dvd/reader_fw.svh"
    dvd_iso_reader dut (
        `READER_FW_PORTS
        .trick_en(1'b0), .trick_tier(2'd0), .trick_rev(1'b0), .trick_go(1'b0), .seg_cut(1'b0),
        .cc_btns(1'b0), .agl_vm(4'd0), .agl_vm_en(1'b0), .vm_pre_done(1'b0),
        .clk(clk), .rst_n(rst_n), .start(start), .file_size(file_size), .title_sel(4'd0),
        .aud_drained(1'b1), .vbuf_empty(1'b0), .jump_ttn(7'd0), .jump_pgn(8'd0),
        .still_off(1'b0), .vm_mode(1'b0), .vm_adv(1'b0), .vm_replay(1'b0),
        .vm_cell_cmd(), .vm_pgc_end(), .nav_ready_o(), .auto_vts(), .cell_count_o(cell_count),
        .cmd_we(cmd_we), .cmd_waddr(cmd_waddr), .cmd_wdata(cmd_wdata),
        .cmd_nr_pre(cmd_nr_pre), .cmd_nr_post(cmd_nr_post), .cmd_nr_cell(cmd_nr_cell),
        .pm_we(pm_we), .pm_waddr(pm_waddr), .pm_wdata(pm_wdata), .cmd_nr_pgm(),
        .cellf_we(cellf_we), .cellf_idx(cellf_idx), .cellf_rbn(cellf_rbn), .cellf_secs(cellf_secs),
        .cellf_lwe(cellf_lwe), .cellf_last(cellf_last), .title_secs_o(title_secs),
        .pgc_ctl_we(pgc_ctl_we),
        .sd_lba(sd_lba), .sd_rd(sd_rd), .sd_ack(sd_ack),
        .sd_buff_addr(sd_buff_addr), .sd_buff_dout(sd_buff_dout), .sd_buff_wr(sd_buff_wr),
        .stream_data(stream_data), .stream_valid(stream_valid), .busy(1'b0),
        .pal_we(pal_we), .pal_waddr(pal_waddr), .pal_wdata(pal_wdata),
        .debug_active(), .debug_iso_mode()
    );
    always #5 clk = ~clk;

    // job timing: clk_sys cycles each job is open
    integer jt0 = 0, cyc = 0, nj = 0, jmax = 0, jsum = 0; reg jwas = 0;
    always @(posedge clk) begin
        cyc = cyc + 1;
        jwas <= (rfw_open === 1'b1);
        if (rfw_open === 1'b1 && !jwas) jt0 = cyc;
        if (rfw_open !== 1'b1 && jwas) begin
            nj = nj + 1; jsum = jsum + (cyc - jt0);
            if (cyc - jt0 > jmax) jmax = cyc - jt0;
            $display("   job %0d: %0d cycles = %0d us at 27 MHz", nj,
                     cyc - jt0, (cyc - jt0) * 1000 / 27000);
        end
    end

    integer m = 0, bc = 0, lat = 0; reg [31:0] rlba = 0;
    always @(posedge clk) begin
        sd_buff_wr <= 1'b0;
        case (m)
        0: begin sd_ack <= 1'b0; if (sd_rd) begin rlba <= sd_lba; lat <= 3; m <= 1; end end
        1: if (lat != 0) lat <= lat - 1; else begin sd_ack <= 1'b1; bc <= 0; m <= 2; end
        2: begin
            sd_ack <= 1'b1; sd_buff_wr <= 1'b1; sd_buff_addr <= bc[13:0];
            sd_buff_dout <= (rlba < NSEC) ? img[rlba*2048 + bc] : 8'h00;
            bc <= bc + 1; if (bc == 2047) m <= 3;
        end
        3: begin sd_ack <= 1'b0; sd_buff_wr <= 1'b0; m <= 0; end
        endcase
    end

    integer i, j, cur, c;
    task fill_sec(input integer sec, input [7:0] v);
        integer j;
        begin
            for (j = 0; j < 2048; j = j + 1) img[sec*2048 + j] = v;
        end
    endtask

    task put_rec(input integer off, input [31:0] ext, input [31:0] dlen,
                 input [7:0] flags, input [127:0] nm, input integer nlen,
                 output integer next_off);
        integer j; integer rl;
        begin
            rl = 33 + nlen;
            if (rl[0]) rl = rl + 1;
            img[off+0] = rl[7:0];
            img[off+1] = 0;
            img[off+2] = ext[7:0];   img[off+3] = ext[15:8];
            img[off+4] = ext[23:16]; img[off+5] = ext[31:24];
            for (j = 6;  j < 10; j = j + 1) img[off+j] = 0;
            img[off+10] = dlen[7:0];   img[off+11] = dlen[15:8];
            img[off+12] = dlen[23:16]; img[off+13] = dlen[31:24];
            for (j = 14; j < 25; j = j + 1) img[off+j] = 0;
            img[off+25] = flags;
            img[off+26] = 0; img[off+27] = 0;
            for (j = 28; j < 32; j = j + 1) img[off+j] = 0;
            img[off+32] = nlen[7:0];
            for (j = 0; j < nlen; j = j + 1)
                img[off+33+j] = nm[8*(nlen-1-j) +: 8];
            if ((33+nlen) & 1) img[off+33+nlen] = 0;
            next_off = off + rl;
        end
    endtask

    // VMGI_MAT: tt_srpt sector pointer (BE u32 @196).
    task put_vmgi(input integer sec, input [31:0] tt_srpt_ptr);
        integer base;
        begin
            base = sec*2048;
            img[base+196] = tt_srpt_ptr[31:24]; img[base+197] = tt_srpt_ptr[23:16];
            img[base+198] = tt_srpt_ptr[15:8];  img[base+199] = tt_srpt_ptr[7:0];
        end
    endtask

    // VMGI TT_SRPT: single title 1 -> title_set_nr (BE u16 nr_of_srpts @0).
    task put_tt_srpt(input integer sec, input [15:0] nsrpts, input [7:0] title1_vtsn);
        integer base;
        begin
            base = sec*2048;
            img[base+0] = nsrpts[15:8]; img[base+1] = nsrpts[7:0];
            img[base+8]  = 8'h00; img[base+9] = 8'h01;
            img[base+10] = 8'h00; img[base+11] = 8'h01;
            img[base+12] = 8'h00; img[base+13] = 8'h00;
            img[base+14] = title1_vtsn;   // TT_SRP[0].title_set_nr @14
            img[base+15] = 8'h01;
        end
    endtask

    // VTSI_MAT: vts_pgcit sector pointer (BE u32 @204), rel. to VTSI start.
    task put_vtsi_mat(input integer sec, input [31:0] vts_pgcit_ptr);
        integer base;
        begin
            base = sec*2048;
            img[base+204] = vts_pgcit_ptr[31:24]; img[base+205] = vts_pgcit_ptr[23:16];
            img[base+206] = vts_pgcit_ptr[15:8];  img[base+207] = vts_pgcit_ptr[7:0];
        end
    endtask
    task be16(input integer a, input [15:0] v); begin img[a] = v[15:8]; img[a+1] = v[7:0]; end endtask
    task be32(input integer a, input [31:0] v);
        begin img[a] = v[31:24]; img[a+1] = v[23:16]; img[a+2] = v[15:8]; img[a+3] = v[7:0]; end
    endtask

    task build_iso;
        begin
            for (i = 0; i < IMG_BYTES; i = i + 1) img[i] = 8'h00;
            img[32768] = 8'd1;
            img[32769] = "C"; img[32770] = "D"; img[32771] = "0";
            img[32772] = "0"; img[32773] = "1"; img[32774] = 8'd1;
            put_rec(32768+156, 17, 2048, 8'h02, 128'd0, 1, cur);
            cur = 34816;
            put_rec(cur, 17, 2048, 8'h02, 128'h00, 1, cur);
            put_rec(cur, 17, 2048, 8'h02, 128'h01, 1, cur);
            put_rec(cur, 18, 2048, 8'h02, "VIDEO_TS", 8, cur);
            cur = 36864;
            put_rec(cur, 17, 2048, 8'h02, 128'h00, 1, cur);
            put_rec(cur, 17, 2048, 8'h02, 128'h01, 1, cur);
            put_rec(cur, 19, 4096,  8'h00, "VIDEO_TS.IFO;1", 14, cur);
            put_rec(cur, 21, 16384, 8'h00, "VTS_01_0.IFO;1", 14, cur);   // 21..28
            put_rec(cur, 30, 2048,  8'h00, "VTS_01_1.VOB;1", 14, cur);
            put_vmgi(19, 32'd1);
            put_tt_srpt(20, 16'd1, 8'd1);
            put_vtsi_mat(21, 32'd1);                    // VTS_PGCIT @22
            img[22*2048+1] = 8'h01;                     // nr_of_pgci_srp = 1
            be32(22*2048+12, 32'd16);                   // SRP[0] -> PGC @16
            img[PGC+2] = NPGM; img[PGC+3] = NCELL;
            img[PGC+6] = 8'h05;                         // playback 00:00:05
            for (i = 0; i < 8; i = i + 1)  be16(PGC+12+2*i, 16'h8000 | i);           // audio_control
            for (i = 0; i < 32; i = i + 1) be32(PGC+28+4*i, 32'h80000000 | (i << 16) | i);
            for (i = 0; i < 16; i = i + 1) be32(PGC+164+4*i, {8'h00, 8'h10+i[7:0], 8'h80+i[7:0], 8'h40+i[7:0]});
            be16(PGC+228, CMDT); be16(PGC+230, PMAP); be16(PGC+232, CPB);
            be16(PGC+CMDT+0, NPRE); be16(PGC+CMDT+2, NPOST); be16(PGC+CMDT+4, NCC);
            be16(PGC+CMDT+6, 8 + 8*(NPRE+NPOST+NCC) - 1);
            for (c = 0; c < NPRE+NPOST+NCC; c = c + 1) begin   // LinkPGCN / Nop / Goto mix
                j = PGC+CMDT+8+8*c;
                img[j+0] = (c % 3 == 0) ? 8'h20 : (c % 3 == 1) ? 8'h00 : 8'h00;
                img[j+1] = (c % 3 == 0) ? 8'h04 : (c % 3 == 1) ? 8'h00 : 8'h01;
                img[j+6] = 8'h00; img[j+7] = (c % 99) + 1;
                img[j+2] = c[15:8]; img[j+3] = c[7:0];
            end
            for (i = 0; i < NPGM; i = i + 1) img[PGC+PMAP+i] = i + 1;
            for (i = 0; i < NCELL; i = i + 1) begin
                j = PGC+CPB+24*i;
                img[j+3] = (i % NCC) + 1;               // cell_cmd_nr
                img[j+6] = 8'h05; img[j+7] = 8'h64;     // 00:00:05, 25 fps, 24 frames
                be32(j+16, 32'd1);                      // last_vobu != last: no heuristic still
            end
            for (i = 0; i < 2048; i = i + 1) img[30*2048+i] = 8'hB0;
        end
    endtask

    task fail(input [8*72-1:0] msg); begin $display("FAIL: %0s", msg); errors = errors + 1; end endtask

    integer t;
    initial begin
        build_iso;
        file_size = IMG_BYTES;
        #40 rst_n = 1; #40 start = 1; #20 start = 0;
        t = 0;
        while (!(n_cl == NCELL && rfw_open !== 1'b1) && t < 40000000) begin @(negedge clk); t = t + 1; end
        repeat (200) @(posedge clk);
        $display("   walked: ctl %0d pal %0d cmd %0d pm %0d cellf %0d/%0d  title_secs %0d  cells %0d",
                 n_ctl, n_pal, n_cmd, n_pm, n_cf, n_cl, title_secs, cell_count);
        if (n_ctl !== 40)                  fail("pgc_ctl writes != 8 audio + 32 subpicture");
        if (n_pal !== 16)                  fail("palette writes != 16");
        if (n_cmd !== 8*(NPRE+NPOST+NCC))  fail("command bytes != 511 x 8");
        if (cmd_bad !== 0)                 fail("a command byte or address differs from the image");
        if (cmd_nr_pre !== NPRE || cmd_nr_post !== NPOST || cmd_nr_cell !== NCC)
                                           fail("command counts");
        if (n_pm !== NPGM || pm_bad !== 0) fail("program map");
        if (n_cf !== NCELL || n_cl !== NCELL) fail("cell strobes != 255");
        if (cf_bad !== 0)                  fail("a cell start (cellf_idx/secs) is wrong");
        if (title_secs !== 16'd1530)       fail("title_secs != 255 x 6 s");
        if (cell_count !== NCELL)          fail("cell_count != 255");
        $display("   jobs %0d, longest %0d cycles (%0d us), total %0d cycles (%0d us)",
                 nj, jmax, jmax * 1000 / 27000, jsum, jsum * 1000 / 27000);
        if (errors == 0) $display("PASS: iso_reader_pgcmax_tb"); else $fatal(1, "iso_reader_pgcmax_tb: %0d failures", errors);
        $finish;
    end
endmodule
