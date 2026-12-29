#!/usr/bin/env python3
"""check_vcd_wiring.py -- dvd/emu.sv's seams for the VCD/SVCD player (docs/vcd_svcd.md).

emu.sv has no bench, and bench/dvd/vcd_player_tb.sv is handed these values:
  [key]    the key mailbox: every menu key and digit bumps the sequence, each has pbc.h's code
  [menu]   a selection list up: it owns the D-pad (no scrub, no D-pad seek) and hides the HUD
  [box]    its number's box draws without a subpicture, and is no DVD button
  [item]   a play item's end and start reach the demux, the raster logic and the pause
  [dry]    the firmware's two "played out" flags are the audio's and the decoder's own
  [sid]    the item's video stream reaches the demux
  [aud]    on a raw disc the firmware picks the audio stream; the streams met go back to it
  [ch]     one channel for both sides: nothing but the select itself reads the decoder's own pair
  [plane]  a raw disc's overlays are 704 wide whatever its picture is, on every output
  [hl2]    a subtitle's second highlighted area reaches the compositor, and only off a menu
  [pause]  the disc's own pause: the triggered sector's mark to the firmware, its level's edges to pause_q
  [trick]  a raw disc's trick play: who may, the segment's reset, the filter's cut, no junction, no filler
  [sub]    a raw disc's subtitles: demux -> cd_sub -> firmware -> spu_decode, and its choice of stream
--red: one mutation a check, each failing exactly its own."""
import re, sys

EMU, PBC = 'dvd/emu.sv', 'dvd/fw/pbc.h'


def strip(s):
    return re.sub(r'\s+', ' ', re.sub(r'/\*.*?\*/', '', re.sub(r'//[^\n]*', '', s), flags=re.S))


def run(emu, pbc):
    e, p, bad = strip(emu), strip(pbc), []
    enum = re.search(r'enum \{ (K_UP[^}]*)\}', p)
    code, n = {}, 0
    for t in (enum.group(1) if enum else '').split(','):
        k, _, v = t.partition('=')
        n = int(v) if v.strip() else n
        code[k.strip()] = n
        n += 1
    m = re.search(r'else if \(vcd_digit((?: \| \w+_edge)+)\) begin vcd_seq <= vcd_seq \+ 4\'d1; vcd_key <= vcd_digit \? \{1\'b0, ps2_digit\} : (.*?);', e)
    want = dict(up='K_UP', dn='K_DN', lf='K_LF', rt='K_RT', sel='K_SEL', ret='K_RET', menu='K_MENU', title='K_TITLE')
    if not m:
        bad.append('[key] the mailbox is not one press, one step')
    else:
        got = dict(re.findall(r"(\w+)_edge \? 5'd(\d+)", m.group(2)))
        last = re.search(r": 5'd(\d+)$", m.group(2))
        for k, name in want.items():
            if f'{k}_edge' not in m.group(1):
                bad.append(f'[key] {k}_edge does not raise the mailbox')
            v = got.get(k, last and last.group(1))
            if int(v or -1) != code.get(name):
                bad.append(f'[key] {k}_edge sends {v}, pbc.h has {name} = {code.get(name)}')
    if not re.search(r'scrub_in_title = [^;]*&& !vcd_menu;', e):
        bad.append('[menu] a selection list does not own the D-pad')
    if '(menus_on && menu_active) | vcd_menu' not in e:
        bad.append('[menu] OVG_MENU does not know a selection list')
    for need, what in (('hl_btns_armed && !raw_mode_w; wire', 'a press on its box is a DVD button too'),
                       ('num_input_en = menus_on && hl_btns_armed && !raw_mode_w;', 'a digit is a DVD button too'),
                       ('sp_on_e | (hl_use_e & vcd_menu);', 'its box needs a subpicture under it')):
        if need not in e:
            bad.append('[box] ' + what)
    for need, what in ((r'\.vid_sid \(vcd_vid_sid\)', '[sid] the demux is not given the item\'s stream'),
                       (r'pause_q <= 1\'b0;', None),
                       (r'jump_ack \|\| it_start_w|jump_ack \| it_start_w', '[item] an item does not end a pause'),
                       (r'\.parked +\(it_end_w\)', '[item] a raster change flushes a held still away'),
                       (r'\.fresh +\(item_win_dec\)', '[item] a still after a film changes the raster only once it shows'),
                       (r'vbuf_empty, aud_drained_w,', '[dry] IN_SCR_FLAGS is not {vbuf_empty, aud_drained_w, ...}')):
        if what and not re.search(need, e):
            bad.append(what)
    if "aud_track_eff = raw_mode_w ? {2'b00, vcd_aud1} : aud_track_map;" not in e:
        bad.append('[aud] the stream is not the firmware\'s on a raw disc and the VM\'s elsewhere')
    if not re.search(r'\.strm_seen \(ps_strm_seen\)', e):
        bad.append('[aud] the streams met are not wired')
    if 'dec_audio_l = vcd_ch[1] ? dec_raw_r : dec_raw_l;' not in e or 'dec_audio_r = vcd_ch[0] ? dec_raw_l : dec_raw_r;' not in e:
        bad.append('[ch] the select')
    if len(re.findall(r'\bdec_raw_[lr]\b', e)) != 8:
        bad.append('[ch] something reads the decoder\'s channels past the select')
    for port in ('it_end', 'it_start'):
        if not re.search(r'\.%s\w* \(%s_w\)' % (port, port), e):
            bad.append(f'[item] {port}_w is not wired')
    for need, what in (("wire sp_en = raw_mode_w ? vcd_sub_on : sp_route_en;", 'the enable'),
                       ('.sp_enable (sp_en &', 'the demux\'s enable'), ('.enable (sp_en)', 'spu_decode\'s enable'),
                       ('.sp_cd (raw_mode_w)', 'the demux\'s kind'), ('.sp_ready (ps_sp_ready)', 'the demux does not wait'),
                       ('.cd (raw_mode_w)', 'cd_sub\'s kind'), ('.in_sub (cd_sub_in)', 'the byte to the firmware'),
                       ('.out_sub (fw_out_flat[747:736])', 'OUT_SUB'), ('.out_pts (fw_out_flat[799:768])', 'OUT_SUB_PTS'),
                       ('.sp_byte (sd_sp_byte)', 'spu_decode\'s bytes'), ('.sp_pts (sd_sp_pts)', 'spu_decode\'s time')):
        if need not in e:
            bad.append('[sub] ' + what)
    for need, what in (("ov_src_mb = raw_mode_w ? 8'd44 : ov_mb_width[7:0];", 'the source is not 704'),
                       ("ov_hcrop_mb = analog_crop ? ((ov_src_mb", 'Crop cuts another plane'),
                       ("ov_hsrc_w = {ov_src_mb, 4'b0000}", 'the walk\'s source'),
                       ('| sif_hfill_eff | raw_mode_w)', 'the walk is off on Progressive')):
        if need not in e:
            bad.append('[plane] ' + what)
    m = re.search(r'cd_hl2 cd_hl2_inst \((.*?)\); ', e)
    ports = dict(re.findall(r'\.(\w+) \(([^()]*)\)', m.group(1))) if m else {}
    for k, v in dict(en='hl_on_w && video_live_s2 && raw_mode_w && !vcd_menu', w_x='fw_out_flat[831:800]', w_y='fw_out_flat[863:832]',
                     w_coli='fw_out_flat[895:864]', qx='ov_qx', qy='ov_qy', coli1='hl_coli').items():
        if ports.get(k) != v:
            bad.append(f'[hl2] {k} is {ports.get(k)}')
    if '.hl_hit (hl_hit_q | hl2_hit_q), .coli (hl_coli_w)' not in e:
        bad.append('[hl2] the compositor')
    m = re.search(r'cd_trig cd_trig_inst \((.*?)\); ', e)
    ports = dict(re.findall(r'\.(\w+) \(([^()]*)\)', m.group(1))) if m else {}
    for k, v in dict(rst_n='pipe_rst_n', trig='rd_trig_w & ~trick_hold', pts='ps_vid_pts[23:11]', pts_valid='ps_vid_pts_valid',
                     mark='trig_mark').items():
        if ports.get(k) != v:
            bad.append(f'[pause] cd_trig {k} is {ports.get(k)}')
    for need, what in (('.trig_o (rd_trig_w)', 'the reader\'s bit'), ('vcd_pause_w = fw_out_flat[714] & raw_mode_w;', 'the level'),
                       ('else if (vcd_pause_w ^ vcd_pause_q) pause_q <= vcd_pause_w; vcd_pause_q <= vcd_pause_w;', 'its edges')):
        if need not in e:
            bad.append('[pause] ' + what)
    for need, what in (('vcd_trick_w = fw_out_flat[715] & raw_mode_w;', 'the level'),
                       ('|| vcd_trick_w) && !stopped_w && !status[30];', 'trick_allowed'),
                       ('wire front_rst_n = pipe_rst_n & ~seg_ack_w;', 'the reset'), ('.seg_ack (seg_ack_w)', 'the segment\'s start'),
                       ('.seg_cut (seg_cut_w)', 'the cut to the reader'), ('.cut_o (seg_cut_w)', 'the cut from the filter'),
                       ('.once (raw_mode_w)', 'one picture a segment'), ('.jn_en (lin_mode_w & ~trick_hold)', 'a junction in trick play')):
        if need not in e:
            bad.append('[trick] ' + what)
    if e.count('.rst_n (front_rst_n)') != 3:
        bad.append('[trick] the FIFO, the demux and the filter are not what a segment empties')
    return bad


RED = [('pause', EMU, r'rd_trig_w & ~trick_hold', 'rd_trig_w'),
       ('pause', EMU, r'fw_out_flat\[714\]', 'fw_out_flat[715]'),
       ('pause', EMU, r'vcd_pause_w \^ vcd_pause_q', 'vcd_pause_w'),
       ('trick', EMU, r'\|\| vcd_trick_w\)', ')'),
       ('trick', EMU, r'\.once( +)\(raw_mode_w\)', r".once\1(1'b0)"),
       ('trick', EMU, r"\.rst_n( +)\(front_rst_n\),(\s+)// Input side", r".rst_n\1(pipe_rst_n),\2// Input side"),
       ('trick', EMU, r'= pipe_rst_n & ~seg_ack_w', '= pipe_rst_n'),
       ('plane', EMU, r"raw_mode_w \? 8'd44 :", "1'b0 ? 8'd44 :"),
       ('plane', EMU, r'sif_hfill_eff \| raw_mode_w\)', 'sif_hfill_eff)'),
       ('hl2', EMU, r'\(hl_hit_q \| hl2_hit_q\)', '(hl_hit_q)'),
       ('hl2', EMU, r'raw_mode_w && !vcd_menu\)', 'raw_mode_w)'),
       ('box', EMU, r'sp_on_e \| \(hl_use_e & vcd_menu\)', 'sp_on_e'),
       ('box', EMU, r'hl_btns_armed && !raw_mode_w;( +//)', r'hl_btns_armed;\1'),
       ('box', EMU, r'num_input_en = menus_on && hl_btns_armed && !raw_mode_w', 'num_input_en = menus_on && hl_btns_armed'),
       ('key', EMU, r"ret_edge \? 5'd17", "ret_edge ? 5'd18"),
       ('key', EMU, r'\(vcd_digit \| up_edge', '(vcd_digit'),
       ('key', PBC, r'K_RET = 17', 'K_RET = 16'),
       ('menu', EMU, r'&& !in_title_menu && !vcd_menu;', '&& !in_title_menu;'),
       ('menu', EMU, r'\(menus_on && menu_active\) \| vcd_menu', '(menus_on && menu_active)'),
       ('sid', EMU, r'\.vid_sid( +)\(vcd_vid_sid\)', r".vid_sid\1(2'd0)"),
       ('aud', EMU, r"2'b00, vcd_aud1\}", "3'd0}"),
       ('aud', EMU, r'\.strm_seen( +)\(ps_strm_seen\)', r'.strm_seen\1()'),
       ('ch', EMU, r'vcd_ch\[1\] \? dec_raw_r', 'vcd_ch[0] ? dec_raw_r'),
       ('sub', EMU, r'raw_mode_w \? vcd_sub_on : sp_route_en', 'sp_route_en'),
       ('sub', EMU, r'\.sp_ready( +)\(ps_sp_ready\)', r".sp_ready\1(1'b1)"),
       ('sub', EMU, r'\.sp_byte( +)\(sd_sp_byte\)', r'.sp_byte\1(ps_sp_byte)'),
       ('item', EMU, r'jump_ack \|\|? it_start_w', 'jump_ack'),
       ('item', EMU, r'\.parked( +)\(it_end_w\)', r".parked\1(1'b0)"),
       ('item', EMU, r'\.fresh( +)\(item_win_dec\)', r".fresh\1(1'b0)"),
       ('dry', EMU, r'vbuf_empty, aud_drained_w,', "vbuf_empty, 1'b1,")]

if __name__ == '__main__':
    src = {EMU: open(EMU).read(), PBC: open(PBC).read()}
    bad = run(src[EMU], src[PBC])
    print('\n'.join(bad))
    ok = not bad
    if ok and '--red' in sys.argv:
        for tag, f, a, b in RED:
            s, n = re.subn(a, b, src[f])
            got = {x.split(']')[0][1:] for x in run(s if f == EMU else src[EMU], s if f == PBC else src[PBC])}
            good = n > 0 and got == {tag}
            print(f"  red {a[:40]!r}: {'fails [' + tag + '] as expected' if good else 'FAILED: ' + (str(got) if n else 'matched nothing')}")
            ok &= good
    print('RESULT: PASS' if ok else 'RESULT: FAIL')
    sys.exit(not ok)
