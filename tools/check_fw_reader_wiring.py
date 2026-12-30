#!/usr/bin/env python3
"""check_fw_reader_wiring.py -- the firmware's reader window is wired as its benches assume.

WHY THIS IS A SCRIPT AND NOT A BENCH
------------------------------------
The reader benches run the player CPU beside dvd_iso_reader.sv through
bench/dvd/reader_fwbox.sv, which wires fw_io's window to the reader's rw_* port itself.
Whether emu.sv makes the same connections, turns the window on, and routes the reader's
fw_bad to telemetry is a set of connections in a file with no bench. And the window's map
lives twice: in the reader's case labels and in dvd/fw/rd.h's (and rd_walk.h's) addresses
and codes, which the RTL never sees. Docs: docs/firmware_model.md 4d-4h.

What is checked:
  [win]   fw_io_inst has RW_EN(1); its rw_stb/rw_we/rw_addr/rw_wdata/rw_ack/rw_rdata and
          dvd_iso_reader_inst's same-named ports are the same nets; fw_io decodes the window
          at 0x2000_0000 (io_addr[31:14]), where rd.h puts RD_PBU and its registers
  [fault] dvd_iso_reader_inst's fw_bad drives a net that fw_fault ORs in
  [map]   rd.h's register addresses land on the reader's case labels that do what rd.h
          says (JOB, CLAIM, READ, GO, PBSEC, and each W_* write onto its register); JOB's
          bit layout; JOB_MOUNT and the GO codes equal the reader's localparams. Job 2
          (rd_walk.h): each W_* onto its register, each R_* input read from its register,
          the three walk job codes, and each walk's GO landing where the walker handed over.
          Job 3 (rd_look.h, the PGC lookup): each W_*/R_*, the three job codes and six GO
          codes, each GO landing where the RTL's lookup exited, and GO_DONE_ERR's pgc_error
          pulse decoded into the cycle the reader enters S_DONE. Job 4 (rd_vtsi.h, the title
          chain): each W_*/R_*. Job 5 (rd_jump.h, a jump's IFO hops): the same.
          Job 9 (rd_mount.h, the byte-0 probe): each W_*/R_*, and S_INIT opens JOB_MOUNT.
          Job 8 (rd_sel.h, the title sets and the header gate): the same, that jump_go
          opens JOB_JUMP in every domain, and that no two GO codes share a number
  [vm]    the second window (the DVD VM, 4m): fw_io's vw_stb/vw_ack/vw_rdata and the shared
          rw_we/rw_addr/rw_wdata are dvd_vm_inst's vw_* nets, and vm.h's EV / PARK / CLAIM /
          GPRM-copy addresses land where vm_fw_port decodes them
  [hli]   the third window (the button decisions, 4n): fw_io's hw_* and the shared
          rw_we/rw_addr/rw_wdata are nav_pci_inst's hw_* nets; nav_pci's hli_ovr is a term
          of fw_fault; hli.h's registers, STAT bits, STATE bits and pulses are nav_pci's
Exit 0 = wired; 1 = named failures. --red mutates copies and requires each to fail
exactly its arm.
"""
import argparse, os, re, sys, tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, 'tools'))
from check_hl_btnn_wiring import strip_comments  # noqa: E402
from check_fw_io_wiring import instances, conn  # noqa: E402

RW = ['rw_stb', 'rw_we', 'rw_addr', 'rw_wdata', 'rw_ack', 'rw_rdata']
# rd.h W_* -> the register its reader case label must write
W_TARGET = {
    # phase 6: the mapped stream (rd_udf.h; its table words are a strobe, checked below)
    'W_MAP_END': 'map_end<=rw_wdata;', 'W_MAP_ASP': 'map_asp<=rw_wdata[1:0];',
    # a play item, between jobs (rd_vcd.h, 4s)
    'W_IT_POS': 'it_pos<=rw_wdata[11:0];', 'W_IT_GO': 'seek_rbn_l<=rw_wdata;', 'W_IT_END': 'map_end<=rw_wdata;',
    'W_MAP_OK': "if(map_go)map_ok<=1'b1;", 'W_MAP_ON': "map_on<=1'b1;",
    'W_ISO': 'iso_mode<=', 'W_VMGI': "vmgi_found<=1'b1",
    'W_EXT_HI': 'ext_w_data[63:32]<=', 'W_EXT_LO': 'ext_w_data[31:0]<=', 'W_EXT_ADDR': 'ext_w_addr<=rw_wdata[3:0]', 'W_FAULT': "fw_bad<=1'b1;",
    'W_BEST': 'best_vtsn<=rw_wdata[7:0]', 'W_BEST_MVTS': 'best_mnu_vts<=rw_wdata[7:0]',
    # job 8 (rd_sel.h)
    'W_MENU_LBA': 'menu_base_blk<=rw_wdata;', 'W_MENU_BLK': 'menu_blocks<=rw_wdata;',
    'W_TITLE': '{play_vtsn,eff_cnt}<={rw_wdata[23:16],rw_wdata[3:0]};',
    'W_NAV': '{vmgm_title_ok,vmgm_probed,nav_ready}<=rw_wdata[2:0];',
    'W_BUPF': "if(rw_wdata[0])ifo_bup_vmg<=1'b1;if(rw_wdata[1])ifo_bup_vts<=1'b1;"
              "if(rw_wdata[2])ifo_nogood<=1'b1;",
    # job 9 (rd_mount.h, the byte-0 probe)
    'W_RAW': "raw_mode<=1'b1;raw_pos<=rw_wdata[11:0];", 'W_WAV_END': 'wav_dend<=rw_wdata;',
    'W_WAV': "cdda_mode<=1'b1;cdda_fs<=rw_wdata[17:16];wav_doff<=rw_wdata[11:0];"
             "cdda_astart<={20'd0,rw_wdata[11:0]};",
    'W_WAVBAD': "wav_bad<=1'b1;",
    # job 2 (rd_walk.h)
    'W_CTL_D': 'pgc_ctl_wdata<=rw_wdata', 'W_CTL_A': "pgc_ctl_we<=1'b1", 'W_NAVB': 'next_pgcn[15:8]<=',
    'W_STILL': 'pgc_still_time<=', 'W_PAL_D': 'pal_wdata<=',
    'W_PAL_A': "pal_we<=1'b1", 'W_CMDNR': '{cmd_nr_cell,cmd_nr_post,cmd_nr_pre}<=',
    'W_CMD': "cmd_we<=1'b1", 'W_FX': "fx_we<=1'b1", 'W_PM': "pm_we<=1'b1",
    'W_JCELL': 'jcell_l<=', 'W_CF_RBN': 'cellf_rbn<=', 'W_CF_ST': 'fw_cstart<=',
    'W_CF_SECS': 'cellf_secs<=', 'W_RUNSECS': 'run_secs<=', 'W_TFIRST': 'title_first_rbn<=',
    'W_TSTART': 'title_start_rbn<=', 'W_CF_GO': "cellf_we<=1'b1", 'W_CL_LAST': 'cellf_last<=',
    'W_TLAST': 'title_last_rbn<=', 'W_TEND': 'title_end_rbn<=', 'W_CL_LV': 'fw_clv<=',
    'W_CL_META': 'fw_cmeta<=', 'W_CL_GO': "cellf_lwe<=1'b1", 'W_PTT_A': 'ptt_waddr<=',
    'W_PTT_D': "ptt_we<=1'b1",
    # job 3 (rd_look.h)
    'W_CURPGCN': 'cur_pgcn<=', 'W_NRSRP': 'nr_srp_l<=', 'W_WANT': 'want_pgcn<=',
    'W_PICKS0': "ttn_pick<=1'b0;",
    # job 4 (rd_vtsi.h)
    'W_VATR': 'title_ar_wide<=rw_wdata[0]',
    'W_NTRK': 'if(rw_wdata[8])subp_ntracks<=rw_wdata[5:0];elseaudio_ntracks<=rw_wdata[3:0];',
    'W_AATTR': "2'd0:a_fmt_mem[rw_wdata[10:8]]<=rw_wdata[2:0];2'd1:a_lang_mem[rw_wdata[10:8]][15:8]<=",
    'W_SLANG': "s_lang_waddr<=rw_wdata[20:16];s_lang_wdata<=rw_wdata[15:0];s_lang_we<=1'b1;",
    'W_TTN': "{ptt_res_tt,cur_ttn}<={rw_wdata[8],rw_wdata[6:0]};nr_ptt<=11'd0;",
    'W_NRPTT': 'nr_ptt<=rw_wdata[10:0]', 'W_PTTRES': "want_ttn<=7'd0;jptt_l<=11'd0;",
    'W_JPGN': 'jpgn_l<=rw_wdata[7:0]',
    # job 5 (rd_jump.h)
    'W_RMASK': 'vmg_rmask<=rw_wdata[7:0]',
    'W_FPNONE': "beginfp_none<=1'b1;dom<=DOM_VMGM;want_pgcn<=(jpgcn_l!=16'd0)?jpgcn_l:16'd1;"
                "want_entry<=4'd0;use_jcell<=(jcell_l!=8'd0);end",
    'W_MENUAR': '{menu_ar_wide,menu_ar_df}<=rw_wdata[2:0]',
    'W_JTT': "want_ttn<=rw_wdata[14:8];play_vtsn<=rw_wdata[7:0];"
             "want_pgcn<=16'd0;",
    # job 6 (rd_pgc.h)
    'W_PBT': 'pgc_playback_time<=rw_wdata;',
    'W_HDR': "cmd_nr_pgm<=rw_wdata[7:0];pgc_still_time<=8'd0;next_pgcn<=16'd0;prev_pgcn<=16'd0;"
             "goup_pgcn<=16'd0;pgc_ctl_valid<=1'b0;",
    # job 7 (rd_tmap.h)
    'W_TMRBN': 'if(!seek_pending)seek_rbn_l<=rw_wdata;',
}
# rd_walk.h R_* (a label k: RD_R(k) reads the reader's 11'h000 + k) -> what it must return
R_TARGET = {'R_MAPBLK': 'strm_blk',   # phase 6 (rd_vr.h)
            'R_JPTT': "{jhint_l,8'd0,jttn_l,5'd0,jptt_l}",   # job 4 (rd_vtsi.h)
            'R_JVTS': "{9'd0,title_sel,8'd0,jvts_l}",   # job 8 (rd_sel.h)
            'R_SIZE_LO': 'file_size[31:0]', 'R_SIZE_HI': 'file_size[63:32]',   # job 9 (rd_mount.h)
            'R_TMS': "{15'd0,seek_tm_s}", 'R_CPGCN': "{16'd0,cur_pgcn}",   # job 7 (rd_tmap.h)
            'R_WANT': 'want_pgcn', 'R_MISC': "{dom,5'd0,use_jcell,jpgn_l,16'd0}",
            # job 3 (rd_look.h)
            'R_LKF': "{1'b0,vm_mode,menu_dom,ptt_res_tt,1'b0,ttn_pick,6'd0,"
                     "want_entry,1'b0,want_ttn,1'b0,cur_ttn}",
            'R_LANG': "{16'd0,lu_lang_pref}"}
# each GO code, inside GO's case: the state the RTL handed over to
GO_LAND = {'GO_TM': 'GO_TM,GO_TMFAIL:begintmap_used<=(rw_wdata[7:0]==GO_TM);'
                    'tmap_fell<=(rw_wdata[7:0]==GO_TMFAIL);nav_cand<=seek_rbn_l;',
           'GO_PLAY': 'GO_PLAY:state<=S_PGC_DONE;',
           'GO_STUB': "GO_STUB:begincell_count<=8'd0;cell_mode<=1'b0;state<=S_DONE;end",
           'GO_FP': "GO_FP:begincell_count<=8'd0;state<=S_DONE;end",
           'GO_DONE': 'GO_DONE:state<=S_DONE;', 'GO_DONE_ERR': 'GO_DONE_ERR:state<=S_DONE;',
           'GO_FINAL2': 'GO_FINAL2:state<=S_FINAL2;', 'GO_FLAT': 'GO_FLAT:state<=S_FLAT_INIT;',
           'GO_ERROR': 'GO_ERROR:state<=S_ERROR;'}
# rd.h register -> (reader label, what that label's arm must contain)
REG_TARGET = {'RD_JOB': (0x000, 'fw_seq'), 'RD_CLAIM': (0x001, 'fw_wseq<='),
              'RD_READ': (0x002, 'state<=S_SECREAD'), 'RD_GO': (0x003, "fw_on<=1'b0"),
              'RD_PBSEC': (0x004, 'pb_sec')}


def cdefs(src):
    """#define NAME value (numbers, and (*(volatile ...)0x...u) addresses) -> int"""
    out = {}
    for m in re.finditer(r'(?m)^#define\s+(\w+)(?:\([^)]*\))?\s+(.*)$', src):
        v = re.sub(r'/\*.*?\*/', '', m.group(2))
        n = re.search(r'0x([0-9a-fA-F]+)u?|\b(\d+)u\b', v)
        if n:
            out[m.group(1)] = int(n.group(1), 16) if n.group(1) else int(n.group(2))
    return out


def case_arms(src):
    """the reader window's `case (rw_addr[12:2])` labels -> arm text (whitespace removed),
    over every such case statement (the read and the write one)"""
    arms = {}
    for m in re.finditer(r'case\s*\(\s*rw_addr\[12:2\]\s*\)', src):
        body = src[m.end():src.index('endcase', m.end())]
        # nested case blocks (GO's) end before ours: take the outer text up to its endcase
        depth, i = 1, m.end()
        while depth:
            k = re.search(r'\bcase\s*\(|\bendcase\b', src[i:])
            depth += 1 if k.group(0).startswith('case') else -1
            i += k.end()
        body = src[m.end():i]
        parts = re.split(r"\n\s*11'h([0-9A-Fa-f]{3})\s*:", body)
        for lab, arm in zip(parts[1::2], parts[2::2]):
            arms.setdefault(int(lab, 16), '')
            arms[int(lab, 16)] += re.sub(r'\s+', '', arm)
    return arms


def check_vm(emu, fio, fb, d, vm, vmh):
    """[vm]: the VM window (docs/firmware_model.md 4m)."""
    fails = []
    vms = instances(emu, 'dvd_vm')
    if len(vms) != 1:
        return [f'[vm] expected one dvd_vm in emu.sv ({len(vms)})']
    vb = vms[0][1]
    # we / addr / wdata are shared with the reader's window; stb / ack / rdata are its own
    for a_port, b_port in (('vw_stb', 'vw_stb'), ('rw_we', 'vw_we'), ('rw_addr', 'vw_addr'),
                           ('rw_wdata', 'vw_wdata'), ('vw_ack', 'vw_ack'), ('vw_rdata', 'vw_rdata')):
        a, b = conn(fb, a_port), conn(vb, b_port)
        if not a or a != b or not re.fullmatch(r'\w+', a):
            fails.append(f'[vm] fw_io_inst.{a_port} ({a}) and dvd_vm_inst.{b_port} ({b}) are not one net')
    # vm.h's addresses against vm_fw_port's decode (vw_addr = the byte address [13:2])
    want = {'VI': 0x4000, 'VEV': 0x4100, 'VPM': 0x4200, 'VO': 0x5000, 'VPARK': 0x5080,
            'VCLAIM': 0x5084, 'VGPRM': 0x50C0, 'VCMD': 0x6000}
    v = {m.group(1): int(m.group(2), 16) for m in
         re.finditer(r'(?m)^#define\s+(V\w+)(?:\([^)]*\))?\s+\(\*\(volatile[^)]*\)\s*\(?0x([0-9A-Fa-f]+)u', vmh)}
    for n, off in want.items():
        if v.get(n) != 0x20000000 + off:
            fails.append(f'[vm] vm.h {n} at {hex(v[n]) if n in v else None}, not {hex(0x20000000 + off)}')
    for text, what in ((r"a_ev\s*=\s*vw_addr\[13:8\]\s*==\s*6'd1\s*;", 'EV at +0x100'),
                       (r"a_pm\s*=\s*vw_addr\[13:9\]\s*==\s*5'd1\s*;", 'the program map at +0x200'),
                       (r"w_park\s*=\s*a_wo\s*&&\s*\(vw_addr\[7:2\]\s*==\s*6'h20\)", 'PARK at 0x5080, owned'),
                       (r"w_claim\s*=\s*a_wr\s*&&\s*\(vw_addr\[7:2\]\s*==\s*6'h21\)", 'CLAIM at 0x5084, unowned'),
                       (r"out_stb\s*=\s*a_wo\s*&&\s*!vw_addr\[7\]\s*;", 'the output ports at 0x5000, owned')):
        if not re.search(text, vm):
            fails.append(f'[vm] vm_fw_port does not decode {what}')
    return fails


def check_hli(emu, fb, terms, nav, hh):
    """[hli]: the HLI window (docs/firmware_model.md 4n)."""
    fails = []
    navs = instances(emu, 'nav_pci')
    if len(navs) != 1:
        return [f'[hli] expected one nav_pci in emu.sv ({len(navs)})']
    nb = navs[0][1]
    for a_port, b_port in (('hw_stb', 'hw_stb'), ('rw_we', 'hw_we'), ('rw_addr', 'hw_addr'),
                           ('rw_wdata', 'hw_wdata'), ('hw_ack', 'hw_ack'), ('hw_rdata', 'hw_rdata')):
        a, b = conn(fb, a_port), conn(nb, b_port)
        if not a or a != b or not re.fullmatch(r'\w+', a):
            fails.append(f'[hli] fw_io_inst.{a_port} ({a}) and nav_pci_inst.{b_port} ({b}) are not one net')
    ovr = conn(nb, 'hli_ovr')
    if not ovr or ovr not in terms:
        fails.append(f'[hli] nav_pci\'s hli_ovr ({ovr}) is not a term of fw_fault ({terms})')
    # the overrun hold: BOTH halves of the demux's input handshake, or a held byte is lost or seen twice
    hold = conn(nb, 'pci_hold')
    dm = instances(emu, 'ps_demux')
    dv = re.sub(r'\s+', '', conn(dm[0][1], 'in_valid') or '') if dm else ''
    rdy = re.search(r'assign\s+demux_in_ready\s*=\s*([^;]+);', emu)
    if not hold or f'&~{hold}' not in dv or not rdy or f'&~{hold}' not in re.sub(r'\s+', '', rdy.group(1)):
        fails.append(f'[hli] nav_pci\'s pci_hold ({hold}) does not gate both the demux\'s in_valid ({dv}) and its ready')
    if not re.search(r'HL_R\(a\)\s+\(\*\(volatile uint32_t \*\)\(0x20008000u', hh) or \
       not re.search(r'HL_W\(a, v\)\s+\(\*\(volatile uint32_t \*\)\(0x20008000u', hh):
        fails.append('[hli] hli.h HL_R / HL_W are not at 0x2000_8000')
    d = {m.group(1): int(m.group(2), 0) for m in
         re.finditer(r'(?m)^#define\s+(H[RWSP]_\w+)\s+(0x[0-9A-Fa-f]+|\d+)u', hh)}
    w = re.sub(r'\s+', '', nav)

    def reg(name, i, text):
        if d.get(name) != 0x2000 + 4 * i or text not in w:
            fails.append(f'[hli] hli.h {name} ({d.get(name) and hex(d[name])}) is not nav_pci register {i}: {text}')
    if "[3:0]ra=hw_addr[5:2];" not in w or "w_reg=act&&hw_we&&hw_addr[13];" not in w:
        fails.append('[hli] nav_pci does not decode hw_addr[13] and [5:2]')
    reg('HR_STAT', 0, "(ra==4'd0)?stat:")
    reg('HR_STC', 1, "(ra==4'd1)?stc[31:0]:")
    reg('HR_CM_STC', 2, "(ra==4'd2)?cm_stc:{14'd0,hl_btnn,num_q,force_q};")
    reg('HR_VALS', 3, "(ra==4'd2)?cm_stc:{14'd0,hl_btnn,num_q,force_q};")
    reg('HW_ACK', 0, "(w_own&&ra==4'd0)?hw_wdata[8:0]")
    reg('HW_TAKE', 1, "take=w_own&&(ra==4'd1);")
    for name, i, text in (('HW_X', 2, '{hl_x1,hl_x2}<={hw_wdata[29:20],hw_wdata[17:8]};'), ('HW_Y', 3, '{hl_y1,hl_y2}<={hw_wdata[21:12],hw_wdata[9:0]};'),
                          ('HW_COLI', 4, 'hl_coli<=hw_wdata;'), ('HW_CMD_HI', 5, 'btn_cmd[63:32]<=hw_wdata;'),
                          ('HW_CMD_LO', 6, 'btn_cmd[31:0]<=hw_wdata;'), ('HW_TRC', 7, 'trc_sptm<=hw_wdata;'),
                          ('HW_STATE', 8, 'begin'), ('HW_VPTM', 10, 'vobu_sptm<=hw_wdata;')):
        reg(name, i, f"4'd{i}:{text}")
    reg('HW_CLAIM', 9, "if(w_reg&&ra==4'd9)own<=1'b1;")
    # STAT, from bit 0 up
    for i, n in enumerate(('UP', 'DN', 'LF', 'RT', 'ACT', 'NUM', 'FORCE', 'RA', 'SETTLED', None, 'CM')):
        if n and d.get('HS_' + n) != 1 << i:
            fails.append(f'[hli] hli.h HS_{n} is not STAT bit {i}')
    if ("lat_set={park_set,ra_set,sel_force&&(sel_force_btn!=6'd0),"
            "num_sel,nav_act,nav_rt,nav_lf,nav_dn,nav_up};") not in w:
        fails.append('[hli] nav_pci lat_set is not {settled, re-anchor, force, num, act, rt, lf, dn, up}')
    if ("stat={own,5'd0,fill,cm_bank,disp_mode,disp_wide,1'b0,keep_sel,stc_fresh,video_live,"
            "1'b0,1'b0,cm_v,1'b0,lat};") not in w or (d.get('HS_LIVE'), d.get('HS_FRESH'), d.get('HS_KEEP'),
                                                 d.get('HS_OWN')) != (1 << 13, 1 << 14, 1 << 15, 1 << 31) or \
       not re.search(r'HS_DISP\(s\)\s+\(\(s\) >> 17 & 7u\)', hh) or \
       not re.search(r'HS_BANK\(s\)\s+\(\(s\) >> 20 & 7u\)', hh) or \
       not re.search(r'HS_FILL\(s\)\s+\(\(s\) >> 23 & 7u\)', hh):
        fails.append('[hli] STAT and hli.h HS_* disagree')
    # STATE: the levels as hl_state writes them, and the pulses
    if ('HL_W(HW_STATE,h->sel|(uint32_t)h->ns<<6|(uint32_t)h->armed<<12|pend<<13|seen<<14|pulses);'
            not in re.sub(r'\s+', '', hh) or
            'btn_sel<=hw_wdata[5:0];dbg_btn_ns<=hw_wdata[11:6];btns_armed<=hw_wdata[12];hl_on<=hw_wdata[12];'
            'fw_pend<=hw_wdata[13];fw_seen<=hw_wdata[14];' not in w):
        fails.append('[hli] STATE: hl_state and nav_pci disagree on a level')
    if ("{dbg_fb_promo,dbg_rj_ok,dbg_rj,user_move,hli_arm,btn_cmd_valid}<=(w_own&&ra==4'd8)?hw_wdata[21:16]"
            not in w or [d.get('HP_' + n) for n in ('ACT', 'ARM', 'MOVE', 'RJ', 'RJ_OK', 'FB')] !=
            [1 << i for i in range(16, 22)]):
        fails.append('[hli] STATE: the pulses are not {fb, rj_ok, rj, move, arm, act} at [21:16]')
    return fails


def check(p):
    fails = []
    emu = strip_comments(open(p['emu']).read())
    rd = strip_comments(open(p['rd']).read())
    fio = strip_comments(open(p['fwio']).read())
    rdh = open(p['rdh']).read() + open(p['wkh']).read() + open(p['lkh']).read() + open(p['vth']).read() + open(p['jph']).read() + open(p['pch']).read() + open(p['tmh']).read() + open(p['slh']).read() + open(p['mth']).read() + open(p['udh']).read() + open(p['vrh']).read() + open(p['vch']).read()
    d = cdefs(rdh)

    fios, rds = instances(emu, 'fw_io'), instances(emu, 'dvd_iso_reader')
    if len(fios) != 1 or len(rds) != 1:
        return [f'[win] expected one fw_io and one dvd_iso_reader in emu.sv ({len(fios)}, {len(rds)})']
    (fp, fb), (_, rb) = fios[0], rds[0]
    if conn(fp, 'RW_EN') != '1':
        fails.append(f"[win] fw_io_inst RW_EN is {conn(fp, 'RW_EN')}, not 1: the window reads 0 + IO_ERR")
    for port in RW:
        a, b = conn(fb, port), conn(rb, port)
        if not a or not b or a != b or not re.fullmatch(r'\w+', a):
            fails.append(f'[win] .{port}: fw_io_inst ({a}) and dvd_iso_reader_inst ({b}) are not one net')
    m = re.search(r"io_addr\[31:16\]\s*==\s*16'h([0-9a-fA-F_]+)\s*&&\s*io_addr\[15:14\]\s*!=\s*2'd3", fio)
    base = int(m.group(1).replace('_', ''), 16) << 16 if m else None
    if base != 0x20000000:
        fails.append(f'[win] fw_io decodes the windows at {base and hex(base)}, not 0x2000_0000')
    for n, bit in (('a_rw', "2'd0"), ('a_vw', "2'd1"), ('a_hw', "2'd2")):
        if not re.search(r'\b%s\s*=\s*a_win\s*&&\s*io_addr\[15:14\]\s*==\s*%s\s*;' % (n, bit), fio):
            fails.append(f'[win] fw_io: {n} is not a_win && io_addr[15:14] == {bit}')
    fails += check_vm(emu, fio, fb, d, strip_comments(open(p['vm']).read()), open(p['vmh']).read())
    if d.get('RD_PBU') != 0x20000000:
        fails.append(f"[win] rd.h RD_PBU at {d.get('RD_PBU') and hex(d.get('RD_PBU'))}, not the window base")

    bad = conn(rb, 'fw_bad')
    fm = re.search(r'assign\s+fw_fault\s*=\s*([^;]+);', emu)
    terms = [t.strip() for t in fm.group(1).split('|')] if fm else []
    if not bad or not re.fullmatch(r'\w+', bad) or bad not in terms:
        fails.append(f'[fault] the reader\'s fw_bad ({bad}) is not a term of fw_fault ({terms})')
    fails += check_hli(emu, fb, terms, strip_comments(open(p['nav']).read()), open(p['hlih']).read())

    arms = case_arms(rd)
    # CLAIM is decoded by an `if` ahead of the owned writes' case (it must work unowned)
    mc = re.search(r"rw_addr\[12:2\]\s*==\s*11'h([0-9A-Fa-f]{3})\s*\)\s*fw_wseq\s*<=", rd)
    if mc:
        arms.setdefault(int(mc.group(1), 16), '')
        arms[int(mc.group(1), 16)] += 'fw_wseq<='
    for name, (lab, want) in REG_TARGET.items():
        a = d.get(name)
        if a is None or (a - 0x20002000) // 4 != lab or a & 3:
            fails.append(f'[map] rd.h {name} = {a and hex(a)} is not the reader label {lab:#05x}')
        elif want not in arms.get(lab, ''):
            fails.append(f"[map] the reader's label {lab:#05x} ({name}) does not do {want}")
    wbase = d.get('RD_W')
    if wbase != 0x20003000:
        fails.append(f'[map] rd.h RD_W base {wbase and hex(wbase)} is not 0x2000_3000 (label 0x400)')
    for name, want in W_TARGET.items():
        k = d.get(name)
        if k is None:
            fails.append(f'[map] rd.h has no {name}')
        elif want not in arms.get(0x400 + k, ''):
            fails.append(f"[map] rd.h {name} = {k:#x}: the reader's label {0x400 + k:#05x} does not write {want}")
    if "{fw_on,fw_on&&(state!=S_FW),map_need,it_park,seg_done,11'd0,fw_seq,fw_job}" not in arms.get(0x000, ''):
        fails.append('[map] JOB is not {on, busy, map_need, it_end, seg_done, 11\'d0, seq, job}')
    if d.get('JOB_MAP') != 1 << 29 or d.get('JOB_ITEM') != 1 << 28:
        fails.append('[map] rd.h JOB_MAP / JOB_ITEM are not bits 29 / 28')
    # the table's words: one strobe for labels 11'h418..41C, its low bits the kind
    if [d.get(n) for n in ('W_TOC_START', 'W_TOC_ENT', 'W_TOC_TOT', 'W_TOC_GO', 'W_CPRM')] != [0x18, 0x19, 0x1A, 0x1B, 0x1C] \
       or "rw_addr[12:5]==8'h83&&rw_addr[4:2]<=3'd4;" not in re.sub(r'\s+', '', rd):
        fails.append("[map] rd_udf.h W_TOC_* / W_CPRM are not the reader's toc_w labels 11'h418..41C")
    if d.get('JOB_ON') != 1 << 31 or d.get('JOB_BUSY') != 1 << 30:
        fails.append('[map] rd.h JOB_ON / JOB_BUSY are not bits 31 / 30')
    if d.get('RD_R') != 0x20002000:
        fails.append(f"[map] rd_walk.h RD_R base {d.get('RD_R') and hex(d.get('RD_R'))} is not 0x2000_2000")
    for name, want in R_TARGET.items():
        k = d.get(name)
        if k is None:
            fails.append(f'[map] rd_walk.h has no {name}')
        elif want not in arms.get(k, ''):
            fails.append(f"[map] rd_walk.h {name} = {k:#x}: the reader's label {k:#05x} does not return {want}")
    if 'if(rw_wdata[17])cell_count<=rw_wdata[7:0]+8\'d1' not in arms.get(0x400 + d.get('W_CL_GO', 0), ''):
        fails.append("[map] the last cell's strobe (W_CL_GO [17]) does not set cell_count")
    for job, want in GO_LAND.items():
        if want not in arms.get(0x003, ''):
            fails.append(f'[map] GO does not land {job} where the walker handed over ({want})')
    # GO_DONE_ERR's pgc_error: a one-cycle pulse whose default follows the window block,
    # so it is decoded from the GO write and assigned with the default (same cycle as S_DONE)
    rdw = re.sub(r'\s+', '', rd)
    if ('pgc_error<=fw_go_err;' not in rdw or
            'wirefw_go_err=fw_go_w&&rw_wdata[7:0]==GO_DONE_ERR;' not in rdw or
            not re.search(r'wirefw_go_w=[^;]*rw_addr\[12:2\]==11\'h003[^;]*;', rdw)):
        fails.append('[map] GO_DONE_ERR does not pulse pgc_error with the GO (fw_go_err)')
    if ('pgc_loaded<=fw_go_ld;' not in rdw or
            'wirefw_go_ld=fw_go_w&&(rw_wdata[7:0]==GO_STUB||rw_wdata[7:0]==GO_FP);' not in rdw):
        fails.append('[map] GO_STUB / GO_FP do not pulse pgc_loaded with the GO (fw_go_ld)')
    if "S_SRP_FETCH:beginfw_job<=JOB_SRP;fw_on<=1'b1;fw_seq<=fw_seq+8'd1;state<=S_FW;end" not in rdw:
        fails.append('[map] S_SRP_FETCH does not open JOB_SRP')
    # every mount opens its job (4l): the firmware decides what kind of image it is
    if "if(total_blocks==32'd0)beginstate<=S_DONE;endelsebeginfw_job<=JOB_MOUNT;fw_on<=1'b1;" \
       "fw_seq<=fw_seq+8'd1;state<=S_FW;end" not in rdw:
        fails.append('[map] S_INIT does not open JOB_MOUNT')
    # every domain of a jump opens the one job (4k): it is the last thing jump_go does
    if ("endcasefw_job<=JOB_JUMP;fw_on<=1'b1;fw_seq<=fw_seq+8'd1;state<=S_FW;endelseif(seek_jump)begin"
            not in rdw):
        fails.append('[map] jump_go does not open JOB_JUMP')
    if ("elseif(seek_tm)beginfw_job<=JOB_TMAP;fw_on<=1'b1;fw_seq<=fw_seq+8'd1;state<=S_FW;end" not in
            re.sub(r'\s+', '', rdw)):
        fails.append('[map] a time seek does not open JOB_TMAP')
    # a seek that runs while a job is open (JOB_TMAP: cell mode) closes it
    sj = rdw[rdw.index('elseif(seek_jump)begin'):]
    if "fw_on<=1'b0;" not in sj[:sj.index('if(!cell_mode)begin')]:
        fails.append('[map] seek_jump does not abort an open job')
    for n in ['JOB_MOUNT', 'GO_FLAT', 'GO_ERROR',
              'JOB_JUMP', 'JOB_SRP', 'GO_DONE', 'GO_DONE_ERR',
              'GO_FINAL2', 'GO_PLAY', 'GO_STUB', 'GO_FP',
              'JOB_TMAP', 'GO_TM', 'GO_TMFAIL']:
        m = re.search(n + r"\s*=\s*8'd(\d+)", rd)
        if not m or int(m.group(1)) != d.get(n):
            fails.append(f'[map] {n}: reader {m and m.group(1)}, rd.h {d.get(n)}')
    codes = [d[n] for n in GO_LAND] + [d.get('GO_TMFAIL')]
    if len(set(codes)) != len(codes):
        fails.append(f'[map] two GO codes share a number: {codes}')
    return fails


RED = [  # (name, file key, regex, replacement, arm that must fail)
    ('rw_en',    'emu',  r'\.NDAT\(3\), \.RW_EN\(1\)\) fw_io_inst', '.NDAT(3), .RW_EN(0)) fw_io_inst', '[win]'),
    ('rw_ack',   'emu',  r'\.rw_ack         \(fw_rw_ack\)', '.rw_ack         (fw_rw_stb)', '[win]'),
    ('decode',   'fwio', r"io_addr\[31:16\] == 16'h2000", "io_addr[31:16] == 16'h2001", '[win]'),
    ('vw_swap',  'fwio', r"a_vw   = a_win && io_addr\[15:14\] == 2'd1", "a_vw   = a_win && io_addr[15:14] == 2'd2", '[win]'),
    ('hl_ack',   'emu',  r'\.hw_ack        \(fw_hw_ack\)', '.hw_ack        ()', '[hli]'),
    ('hl_data',  'emu',  r'\.hw_wdata      \(fw_rw_wdata\)', '.hw_wdata      (fw_vw_rdata)', '[hli]'),
    ('hl_ovr',   'emu',  r' \| hli_ovr;', ';', '[hli]'),
    ('hl_hold_v', 'emu', r'\(demux_in_valid & ~hli_pci_hold\)', '(demux_in_valid)', '[hli]'),
    ('hl_hold_r', 'emu', r'ps_demux_in_ready & ~hli_pci_hold;', 'ps_demux_in_ready;', '[hli]'),
    ('hl_reg',   'hlih', r'#define HW_COLI      0x2010u', '#define HW_COLI      0x2014u', '[hli]'),
    ('hl_stat',  'nav',  r'nav_rt, nav_lf, nav_dn, nav_up\}', 'nav_lf, nav_rt, nav_dn, nav_up}', '[hli]'),
    ('hl_pulse', 'nav',  r'dbg_rj, user_move, hli_arm, btn_cmd_valid\} <=', 'dbg_rj, hli_arm, user_move, btn_cmd_valid} <=', '[hli]'),
    ('hl_level', 'hlih', r'pend << 13 \| seen << 14', 'seen << 13 | pend << 14', '[hli]'),
    ('hl_bank',  'hlih', r'\(s\) >> 20 & 7u', '(s) >> 23 & 7u', '[hli]'),
    ('vm_ack',   'emu',  r'\.vw_ack        \(fw_vw_ack\)', '.vw_ack        (fw_rw_ack)', '[vm]'),
    ('vm_addr',  'emu',  r'\.vw_addr       \(fw_rw_addr\)', ".vw_addr       (12'd0)", '[vm]'),
    ('vm_park',  'vmh',  r'0x20005080u', '0x20005088u', '[vm]'),
    ('vm_owned', 'vm',   r'w_park   = a_wo &&', 'w_park   = a_wr &&', '[vm]'),
    ('f_term',   'emu',  r' \| rd_fw_bad \|', ' |', '[fault]'),
    ('f_drv',    'emu',  r'\.fw_bad         \(rd_fw_bad\)', '.fw_bad         ()', '[fault]'),
    ('w_swap',   'rdh',  r'#define W_BEST       0x11u', '#define W_BEST       0x14u', '[map]'),
    ('go_code',  'rdh',  r'#define GO_FLAT      5u', '#define GO_FLAT      6u', '[map]'),
    ('reg_addr', 'rdh',  r'RD_READ      \(\*\(volatile uint32_t \*\)0x20002008u\)',
                         'RD_READ      (*(volatile uint32_t *)0x2000200Cu)', '[map]'),
    ('job_bits', 'rd',   r'\{fw_on, fw_on && \(state != S_FW\), map_need,',
                         "{fw_on && (state != S_FW), fw_on, map_need,", '[map]'),
    ('map_bit',  'rd',   r'\(state != S_FW\), map_need, it_park,', "(state != S_FW), it_park, map_need,", '[map]'),
    ('it_go',    'vch',  r'#define W_IT_GO    0x04u', '#define W_IT_GO    0x05u', '[map]'),
    ('it_pos',   'vch',  r'#define W_IT_POS   0x0Fu', '#define W_IT_POS   0x10u', '[map]'),
    ('map_label', 'udh', r'#define W_MAP_END   0x0Cu', '#define W_MAP_END   0x0Eu', '[map]'),
    ('map_blk',  'rd',   r"11'h00E: rw_rdata <= strm_blk;", "11'h00E: rw_rdata <= seek_rbn_l;", '[map]'),
    ('toc_word', 'udh',  r'#define W_TOC_TOT   0x1Au', '#define W_TOC_TOT   0x1Bu', '[map]'),
    ('claim',    'rd',   r"rw_addr\[12:2\] == 11'h001\)", "rw_addr[12:2] == 11'h005)", '[map]'),
    ('mt_open',  'rd',   r'fw_job <= JOB_MOUNT;', 'fw_job <= JOB_JUMP;', '[map]'),
    ('mt_label', 'mth',  r'#define W_RAW     0x08u', '#define W_RAW     0x09u', '[map]'),
    ('mt_size',  'rd',   r'11\'h00C: rw_rdata <= file_size\[63:32\]', "11'h00C: rw_rdata <= file_size[31:0]", '[map]'),
    ('mt_wav',   'rd',   r"wav_doff <= rw_wdata\[11:0\];", '', '[map]'),
    ('sl_label', 'slh',  r'#define W_MENU_BLK 0x03u', '#define W_MENU_BLK 0x02u', '[map]'),
    ('sl_menu',  'rd',   r"11'h402: menu_base_blk <= rw_wdata;", "11'h402: menu_blocks <= rw_wdata;", '[map]'),
    ('sl_title', 'rd',   r"\{play_vtsn, eff_cnt\} <=", "{best_vtsn, eff_cnt} <=", '[map]'),
    ('sl_nav',   'rd',   r"\{vmgm_title_ok, vmgm_probed, nav_ready\}", "{vmgm_probed, vmgm_title_ok, nav_ready}", '[map]'),
    ('sl_bupf',  'rd',   r"if \(rw_wdata\[2\]\) ifo_nogood", "if (rw_wdata[1]) ifo_nogood", '[map]'),
    ('sl_jvts',  'rd',   r"\{9'd0, title_sel, 8'd0, jvts_l\}", "{9'd0, title_sel, 8'd0, play_vtsn}", '[map]'),
    ('wk_label', 'wkh',  r'#define W_CMD     0x28u', '#define W_CMD     0x2Bu', '[map]'),
    ('wk_cell',  'rd',   r"11'h437: cellf_last      <= rw_wdata;", "11'h437: cellf_rbn       <= rw_wdata;", '[map]'),
    ('wk_rreg',  'wkh',  r'#define R_WANT    0x08u', '#define R_WANT    0x07u', '[map]'),
    ('wk_misc',  'rd',   r"\{dom, 5'd0, use_jcell, jpgn_l, 16'd0\}", "{dom, 5'd0, use_jcell, 16'd0, jpgn_l}", '[map]'),
    ('wk_ccnt',  'rd',   r"11'h43C: if \(rw_wdata\[17\]\) cell_count", "11'h43C: if (rw_wdata[16]) cell_count", '[map]'),
    ('pc_label', 'pch',  r'#define W_HDR     0x81u', '#define W_HDR     0x80u', '[map]'),
    ('pc_clear', 'rd',   r"goup_pgcn      <= 16'd0;\n(?= {33}pgc_ctl_valid)", "", '[map]'),
    ('pc_play',  'rd',   r"GO_PLAY: state <= S_PGC_DONE;", "GO_PLAY: state <= S_DONE;", '[map]'),
    ('pc_stub',  'rd',   r"rw_wdata\[7:0\] == GO_STUB", "rw_wdata[7:0] == GO_DONE", '[map]'),
    ('pc_code',  'pch',  r'#define GO_FP     10u', '#define GO_FP     9u', '[map]'),
    ('tm_label', 'tmh',  r'#define W_TMRBN   0x90u', '#define W_TMRBN   0x91u', '[map]'),
    ('tm_guard', 'rd',   r"11'h490: if \(!seek_pending\) ", "11'h490: ", '[map]'),
    ('tm_abort', 'rd',   r"fw_on        <= 1'b0;          // a newer seek", "// a newer seek", '[map]'),
    ('tm_open',  'rd',   r'fw_job <= JOB_TMAP;', 'fw_job <= JOB_SRP;', '[map]'),
    ('lk_label', 'lkh',  r'#define W_NRSRP   0x54u', '#define W_NRSRP   0x55u', '[map]'),
    ('lk_rreg',  'lkh',  r'#define R_LANG    0x13u', '#define R_LANG    0x0Du', '[map]'),
    ('lk_inputs','rd',   r"ttn_pick, 6'd0, want_entry,", "ttn_pick, 6'd0, want_ttn[3:0],", '[map]'),
    ('lk_err',   'rd',   r'pgc_error  <= fw_go_err;', "pgc_error  <= 1'b0;", '[map]'),
    ('lk_job',   'rdh',  r'#define JOB_SRP      7u', '#define JOB_SRP      6u', '[map]'),
    ('vt_label', 'vth',  r'#define W_NRPTT   0x65u', '#define W_NRPTT   0x64u', '[map]'),
    ('vt_ttn',   'rd',   r'nr_ptt <= 11\'d0; end', 'end', '[map]'),
    ('vt_hint',  'rd',   r"\{jhint_l, 8'd0, jttn_l, 5'd0, jptt_l\}", "{9'd0, jttn_l, 5'd0, jptt_l}", '[map]'),
    ('jp_label', 'jph',  r'#define W_MENUAR  0x73u', '#define W_MENUAR  0x72u', '[map]'),
    ('jp_fpnone','rd',   r"dom           <= DOM_VMGM;\n(?= {33}want_pgcn)", "", '[map]'),
    ('jp_open',  'rd',   r'fw_job <= JOB_JUMP;', 'fw_job <= JOB_SRP;', '[map]'),
]


def main():
    ap = argparse.ArgumentParser()
    j = lambda *a: os.path.join(ROOT, *a)
    paths = {'emu': j('dvd', 'emu.sv'), 'rd': j('dvd', 'dvd_iso_reader.sv'),
             'fwio': j('dvd', 'fw_io.sv'), 'rdh': j('dvd', 'fw', 'rd.h'),
             'wkh': j('dvd', 'fw', 'rd_walk.h'), 'lkh': j('dvd', 'fw', 'rd_look.h'),
             'vth': j('dvd', 'fw', 'rd_vtsi.h'), 'jph': j('dvd', 'fw', 'rd_jump.h'),
             'pch': j('dvd', 'fw', 'rd_pgc.h'), 'tmh': j('dvd', 'fw', 'rd_tmap.h'),
             'slh': j('dvd', 'fw', 'rd_sel.h'), 'mth': j('dvd', 'fw', 'rd_mount.h'), 'udh': j('dvd', 'fw', 'rd_udf.h'), 'vrh': j('dvd', 'fw', 'rd_vr.h'), 'vch': j('dvd', 'fw', 'rd_vcd.h'),
             'vm': j('dvd', 'dvd_vm.sv'), 'vmh': j('dvd', 'fw', 'vm.h'),
             'nav': j('dvd', 'nav_pci.sv'), 'hlih': j('dvd', 'fw', 'hli.h')}
    for k in paths:
        ap.add_argument('--' + k, default=paths[k])
    ap.add_argument('--red', action='store_true')
    a = ap.parse_args()
    paths = {k: getattr(a, k) for k in paths}
    if not a.red:
        fails = check(paths)
        for f in fails:
            print('  ' + f)
        print('RESULT: PASS' if not fails else f'RESULT: FAIL ({len(fails)})')
        return 1 if fails else 0
    bad = 0
    if check(paths):
        print('  red: the unmutated tree fails; fix that first')
        return 1
    with tempfile.TemporaryDirectory() as td:
        for name, key, rx, rep, arm in RED:
            src = open(paths[key]).read()
            new, n = re.subn(rx, lambda _m: rep, src, count=1)
            if n != 1:
                print(f'  red {name}: mutation matched nothing')
                bad = 1
                continue
            mp = dict(paths)
            mp[key] = os.path.join(td, name + os.path.basename(paths[key]))
            open(mp[key], 'w').write(new)
            fails = check(mp)
            arms = sorted({f.split(']')[0] + ']' for f in fails})
            if arms == [arm]:
                print(f'  red {name}: fails {arm} as expected')
            else:
                print(f'  red {name}: fails {arms}, expected [{arm}]')
                for f in fails[:3]:
                    print('      ' + f)
                bad = 1
    print('RESULT: PASS (red)' if not bad else 'RESULT: FAIL (red)')
    return bad


if __name__ == '__main__':
    sys.exit(main())
