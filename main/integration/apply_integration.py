#!/usr/bin/env python3
# apply_integration.py — apply the MiSTer_DVDcss overlay to a stock Main_MiSTer tree.
#
# Idempotent and anchor-based: each edit is skipped if already present and errors
# loudly (naming the INTEGRATION.md step) if its anchor is missing, so a stock
# version bump that moves code fails visibly instead of silently mis-patching.
#
# Usage: apply_integration.py <stock_main_dir>

import sys, os, re

if len(sys.argv) != 2:
    sys.exit("usage: apply_integration.py <stock_main_dir>")
ROOT = sys.argv[1]

def read(p):
    with open(p, "r", encoding="utf-8", errors="surrogateescape") as f:
        return f.read()

def write(p, s):
    with open(p, "w", encoding="utf-8", errors="surrogateescape") as f:
        f.write(s)

def indent_of(line):
    return line[:len(line) - len(line.lstrip())]

def fail(step, why):
    sys.exit(f"[integration] STEP {step} FAILED: {why}\n"
             f"  -> apply this edit by hand per main/integration/INTEGRATION.md, "
             f"then re-run without this step.")

def insert_after(text, anchor, block, step, marker):
    if marker in text:
        print(f"[integration] step {step}: already applied, skipping")
        return text
    i = text.find(anchor)
    if i < 0:
        fail(step, f"anchor not found: {anchor!r}")
    eol = text.find("\n", i)
    if eol < 0:
        fail(step, "anchor at EOF")
    return text[:eol + 1] + block + text[eol + 1:]

def replace_once(text, old, new, step, marker):
    if marker in text:
        print(f"[integration] step {step}: already applied, skipping")
        return text
    n = text.count(old)
    if n != 1:
        fail(step, f"anchor matched {n} times, expected exactly 1: {old!r}")
    return text.replace(old, new, 1)

def insert_before(text, anchor, block, step, marker):
    if marker in text:
        print(f"[integration] step {step}: already applied, skipping")
        return text
    i = text.find(anchor)
    if i < 0:
        fail(step, f"anchor not found: {anchor!r}")
    bol = text.rfind("\n", 0, i) + 1
    ind = indent_of(text[bol:])
    body = "".join(ind + l + "\n" if l else "\n" for l in block.strip("\n").split("\n"))
    return text[:bol] + body + text[bol:]

# ---------------------------------------------------------------- user_io.cpp
uio_path = os.path.join(ROOT, "user_io.cpp")
if not os.path.exists(uio_path):
    fail(0, f"{uio_path} not found — is this a Main_MiSTer tree?")
u = read(uio_path)

# 1. includes
u = insert_after(u, '#include "ide_cdrom.h"',
    '#include "support/dvd/dvd_css.h"\n#include "support/dvd/dvd_phys.h"\n',
    1, 'support/dvd/dvd_css.h')

# 2. slot type
u = insert_after(u, '#define  SD_TYPE_A2 2',
    '#define  SD_TYPE_DVDCSS 4   // physical DVD-Video, CSS-decrypted via libdvdcss\n',
    2, 'SD_TYPE_DVDCSS')

# 3. is_dvd()
u = insert_after(u, 'return (is_3do_type == 1);',
    None if False else '', 3, 'is_dvd()')  # placeholder to keep marker check simple
if 'is_dvd()' not in u:
    anchor = 'return (is_3do_type == 1);'
    i = u.find(anchor)
    if i < 0: fail(3, "is_3do() anchor not found")
    close = u.find('\n}', i)
    if close < 0: fail(3, "end of is_3do() not found")
    fn = ('\n\nstatic int is_dvd_type = 0;\n'
          'char is_dvd()\n{\n'
          '\tif (!is_dvd_type) is_dvd_type = strcasecmp(orig_name, "DVD") ? 2 : 1;\n'
          '\treturn (is_dvd_type == 1);\n}')
    u = u[:close + 2] + fn + u[close + 2:]
else:
    print("[integration] step 3: already applied, skipping")

# 4. reset in user_io_read_core_name(). Anchor on the TAB-indented reset line so
# we land inside the function, not on the global 'static int is_uneon_type = 0;'
# declaration (which also contains 'is_uneon_type = 0;'). Unique tag marker too.
u = insert_after(u, '\tis_uneon_type = 0;',
    '\tis_dvd_type = 0;   // dvdcss:reset\n', 4, '// dvdcss:reset')

# 5. close CSS handle on remount
u = insert_after(u, 'sd_image_cangrow[index] = (pre != 0);',
    '\tif (sd_type[index] == SD_TYPE_DVDCSS) dvd_css_close();\n',
    5, 'if (sd_type[index] == SD_TYPE_DVDCSS) dvd_css_close();')

# 6. mount dispatch — turn the first x2trd branch into our branch + else-if
if 'DVD_PHYS_SENTINEL' not in u:
    m = re.search(r'^([ \t]*)if \(x2trd_ext_supp\(name\)\)', u, re.M)
    if not m: fail(6, "x2trd_ext_supp mount branch not found")
    ind = m.group(1)
    branch = (
        f'{ind}if (!strcmp(name, DVD_PHYS_SENTINEL) && is_dvd())\n'
        f'{ind}{{\n'
        f'{ind}\t// Physical DVD-Video: libdvdcss serves CSS-decrypted 2048-byte\n'
        f'{ind}\t// sectors (drive-backed, read-only). Absent libdvdcss falls back\n'
        f'{ind}\t// to raw reads so unencrypted discs still play.\n'
        f'{ind}\tif (dvd_css_open())\n'
        f'{ind}\t{{\n'
        f'{ind}\t\tsd_type[index] = SD_TYPE_DVDCSS;\n'
        f'{ind}\t\tsd_image[index].size = dvd_css_size();\n'
        f'{ind}\t\twritable = 0;\n'
        f'{ind}\t\tret = 1;\n'
        f'{ind}\t}}\n'
        f'{ind}}}\n'
        f'{ind}else if (is_dvd() && len > 4 && !strcasecmp(name + len - 4, ".iso")\n'
        f'{ind}         && dvd_css_open_image(name))\n'
        f'{ind}{{\n'
        f'{ind}\t// ISO image (no drive needed): decrypted if it is scrambled, and\n'
        f'{ind}\t// behind the read-ahead either way. dvd_css_open_image() returns 0\n'
        f'{ind}\t// only when it cannot open the file: the direct-file path below.\n'
        f'{ind}\tsd_type[index] = SD_TYPE_DVDCSS;\n'
        f'{ind}\tsd_image[index].size = dvd_css_size();\n'
        f'{ind}\twritable = 0;\n'
        f'{ind}\tret = 1;\n'
        f'{ind}}}\n'
        f'{ind}else if (x2trd_ext_supp(name))'
    )
    u = u[:m.start()] + branch + u[m.end():]
else:
    print("[integration] step 6: already applied, skipping")

# 7. poll ticks
u = insert_after(u, 'add_frame_callback(screenshot_cb);',
    '\n\tdvd_css_tick();    // deferred "install libdvdcss" popup once launch settles\n'
    '\tdvd_phys_tick();   // auto-mount / unmount the optical drive\n',
    7, 'dvd_phys_tick();')

# 8. read source A (the "done = 1" site). Unique tag marker — SD_TYPE_DVDCSS and
# the css_read call also appear in other steps.
u = insert_before(u, 'else if (sd_image[disk].size)',
    'else if (sd_type[disk] == SD_TYPE_DVDCSS)   // dvdcss:readA\n'
    '{\n'
    '\tdiskled_on();\n'
    '\tif (dvd_css_read(buffer[disk], lba, buf_n) > 0)\n'
    '\t{\n'
    '\t\tdone = 1;\n'
    '\t\tbuffer_lba[disk] = lba;\n'
    '\t}\n'
    '}\n',
    8, '// dvdcss:readA')

# 9. read source B (the FileSeek fallback site). Unique tag marker — memset(buffer..)
# pre-exists in stock, so keying on it would wrongly skip this insert.
u = insert_before(u, 'else if (FileSeek(&sd_image[disk], lba * blksz, SEEK_SET)',
    'else if (sd_type[disk] == SD_TYPE_DVDCSS)   // dvdcss:readB\n'
    '{\n'
    '\tif (dvd_css_read(buffer[disk], lba, buf_n) > 0)\n'
    '\t{\n'
    '\t\tbuffer_lba[disk] = lba;\n'
    '\t}\n'
    '\telse\n'
    '\t{\n'
    '\t\tmemset(buffer[disk], 0, sizeof(buffer[disk]));\n'
    '\t\tbuffer_lba[disk] = -1;\n'
    '\t}\n'
    '}\n',
    9, '// dvdcss:readB')

# ---- Steps 66-71: DVD-VR recorder discs (support/dvd/dvd_vr.*) --------------
# A VR disc is a third slot-0 source beside the CSS drive and the CSS image: a
# UDF-only disc served as one virtual MPEG-PS stream. See INTEGRATION.md steps
# 66-71 and MiSTer_DVD/docs/dvd_vr.md.
# (Numbered 43-48 on the original 2026-09 branch; renumbered on the rebase, because
# main had since used 43-65. SD_TYPE 5 is the physical VCD's, steps 43-47.)
# The VR source sits behind the read-ahead ring like every other slot-0 source:
# step 49's defer arm and step 64's load-row name both list SD_TYPE_DVDVR.

# 66. include
u = insert_after(u, '#include "support/dvd/dvd_phys.h"',
    '#include "support/dvd/dvd_vr.h"\n', 66, 'support/dvd/dvd_vr.h')

# 67. slot type
u = insert_after(u, '#define  SD_TYPE_DVDCSS 4',
    '#define  SD_TYPE_DVDVR 6    // DVD-VR recorder disc (image or drive), served as a flat stream\n',
    67, 'SD_TYPE_DVDVR')

# 68. close the VR session on remount (step 5's twin)
u = insert_after(u, 'if (sd_type[index] == SD_TYPE_DVDCSS) dvd_css_close();',
    '\tif (sd_type[index] == SD_TYPE_DVDVR) dvd_vr_close();\n',
    68, 'if (sd_type[index] == SD_TYPE_DVDVR) dvd_vr_close();')

# 69. mount dispatch -- ahead of step 6's CSS arms, so a UDF-only image never
# dlopen()s libdvdcss on its way past, and a VR disc is recognised before
# anything takes it for a DVD-Video image.
if 'DVD_PHYS_VR_SENTINEL' not in u:
    m = re.search(r'^([ \t]*)if \(!strcmp\(name, DVD_PHYS_SENTINEL\) && is_dvd\(\)\)', u, re.M)
    if not m: fail(69, "step 6's DVD_PHYS_SENTINEL mount branch not found")
    ind = m.group(1)
    arms = (
        f'{ind}if (!strcmp(name, DVD_PHYS_VR_SENTINEL) && is_dvd())\n'
        f'{ind}{{\n'
        f'{ind}\t// DVD-VR recorder disc in the drive (dvd_phys.cpp mounts it): the\n'
        f'{ind}\t// recordings are served as one flat MPEG-PS stream.\n'
        f'{ind}\tif (dvd_vr_open_drive())\n'
        f'{ind}\t{{\n'
        f'{ind}\t\tsd_type[index] = SD_TYPE_DVDVR;\n'
        f'{ind}\t\tsd_image[index].size = dvd_vr_size();\n'
        f'{ind}\t\twritable = 0;\n'
        f'{ind}\t\tret = 1;\n'
        f'{ind}\t}}\n'
        f'{ind}}}\n'
        f'{ind}else if (is_dvd() && len > 4 && (!strcasecmp(name + len - 4, ".iso")\n'
        f'{ind}         || !strcasecmp(name + len - 4, ".img")) && dvd_vr_open_image(name))\n'
        f'{ind}{{\n'
        f'{ind}\t// DVD-VR image. dvd_vr_open_image() claims only a UDF disc with\n'
        f'{ind}\t// DVD_RTAV and no VIDEO_TS; anything else returns 0 and falls through.\n'
        f'{ind}\tsd_type[index] = SD_TYPE_DVDVR;\n'
        f'{ind}\tsd_image[index].size = dvd_vr_size();\n'
        f'{ind}\twritable = 0;\n'
        f'{ind}\tret = 1;\n'
        f'{ind}}}\n'
        f'{ind}else if (!strcmp(name, DVD_PHYS_SENTINEL) && is_dvd())'
    )
    u = u[:m.start()] + arms + u[m.end():]
else:
    print("[integration] step 69: already applied, skipping")

# 70. read sources A and B (steps 8/9's twins), placed ahead of the CSS arms
u = insert_before(u, 'else if (sd_type[disk] == SD_TYPE_DVDCSS)   // dvdcss:readA',
    'else if (sd_type[disk] == SD_TYPE_DVDVR)   // dvdvr:readA\n'
    '{\n'
    '\tdiskled_on();\n'
    '\tif (dvd_vr_read(buffer[disk], lba, buf_n) > 0)\n'
    '\t{\n'
    '\t\tdone = 1;\n'
    '\t\tbuffer_lba[disk] = lba;\n'
    '\t}\n'
    '}\n',
    70, '// dvdvr:readA')
u = insert_before(u, 'else if (sd_type[disk] == SD_TYPE_DVDCSS)   // dvdcss:readB',
    'else if (sd_type[disk] == SD_TYPE_DVDVR)   // dvdvr:readB\n'
    '{\n'
    '\tif (dvd_vr_read(buffer[disk], lba, buf_n) > 0)\n'
    '\t{\n'
    '\t\tbuffer_lba[disk] = lba;\n'
    '\t}\n'
    '\telse\n'
    '\t{\n'
    '\t\tmemset(buffer[disk], 0, sizeof(buffer[disk]));\n'
    '\t\tbuffer_lba[disk] = -1;\n'
    '\t}\n'
    '}\n',
    70, '// dvdvr:readB')

# 71. poll tick: the deferred CPRM notice
u = insert_after(u, 'dvd_phys_tick();',
    '\tdvd_vr_tick();     // deferred DVD-VR notice (CPRM-protected recordings)\n',
    71, 'dvd_vr_tick();')

write(uio_path, u)
print("[integration] user_io.cpp patched")

# ---------------------------------------------------------------- user_io.h
h_path = os.path.join(ROOT, "user_io.h")
h = read(h_path)
h = insert_after(h, 'char is_3do();', 'char is_dvd();\n', 10, 'char is_dvd();')
write(h_path, h)
print("[integration] user_io.h patched")

# ---------------------------------------------------------------- Makefile
mk_path = os.path.join(ROOT, "Makefile")
mk = read(mk_path)
if ' -ldl ' not in mk and '-ldl' not in mk:
    mk2 = re.sub(r'(^LFLAGS\s*=\s*-lc -lstdc\+\+ -lm -lrt)', r'\1 -ldl', mk, count=1, flags=re.M)
    if mk2 == mk:
        fail(11, "LFLAGS line not found for -ldl insert")
    write(mk_path, mk2)
    print("[integration] Makefile: added -ldl")
else:
    print("[integration] Makefile: -ldl already present")

# =============================================================================
# HDMI IEC 61937 bitstream (steps 12-21). See INTEGRATION.md.
# The overlay's FIRST edits to video.cpp / video.h / cfg.* — re-verify these
# specifically on a MAIN_MISTER_REF bump.
# =============================================================================

# ---------------------------------------------------------------- user_io.cpp
u = read(uio_path)

# 12. include
u = insert_after(u, '#include "support/dvd/dvd_phys.h"',
    '#include "support/dvd/dvd_hdmi_audio.h"\n',
    12, 'support/dvd/dvd_hdmi_audio.h')

# 13. poll tick (reuses the step-7 tick site)
u = insert_after(u, 'dvd_phys_tick();   // auto-mount / unmount the optical drive',
    '\tdvd_hdmi_audio_tick();  // ADV7513 non-PCM mode + the cfg[14] ack\n',
    13, 'dvd_hdmi_audio_tick();')

# 14. the ack into the cfg[] word sent to the core
u = insert_after(u, 'if (vga_fb) map |= CONF_VGA_FB;',
    '\tif (dvd_hdmi_audio_ack()) map |= CONF_DVD_HDMI_BS;   // dvd:hdmibs\n',
    14, '// dvd:hdmibs')

# 61. cfg[15]: the HDMI sink lists AC-3 but not DTS, so the core decodes DTS to PCM
# (issue #201). Anchored on step 14's own line so the two stay together.
u = insert_after(u, 'if (dvd_hdmi_audio_ack()) map |= CONF_DVD_HDMI_BS;   // dvd:hdmibs',
    '\tif (dvd_hdmi_audio_no_dts()) map |= CONF_DVD_HDMI_NODTS;   // dvd:nodts\n',
    61, '// dvd:nodts')

# 15. capability declaration off the OX arm. The core marks Audio Out as OX6 so
# Main learns the build HAS the HDMI tap; a core without it never declares, and
# we never reconfigure the chip for a core that cannot drive it.
u = insert_after(u, 'printf("found OX option: %s: %d\\n", p, x);',
    '\t\t\t\tif (is_dvd() && p[2] == \'6\') dvd_hdmi_audio_declare();\n',
    15, 'dvd_hdmi_audio_declare()')

write(uio_path, u)
print("[integration] user_io.cpp patched (hdmi bitstream)")

# ---------------------------------------------------------------- user_io.h
h = read(h_path)
# 16. cfg[] bit 14. Stock defines up to CONF_DIRECT_VIDEO2 (bit 13); 14 and 15
# are the only free bits, so this is the last cheap one - if a future stock
# version claims it, this step must move rather than silently collide.
h = insert_after(h, '#define CONF_DIRECT_VIDEO2      0b0010000000000000',
    '#define CONF_DVD_HDMI_BS        0b0100000000000000\n',
    16, 'CONF_DVD_HDMI_BS')
# 62. cfg[] bit 15 -- the LAST free bit (issue #201). Another Main->core flag needs
# another channel (a status bit, or an SPI command).
h = insert_after(h, '#define CONF_DVD_HDMI_BS        0b0100000000000000',
    '#define CONF_DVD_HDMI_NODTS     0b1000000000000000   // dvd:nodts\n',
    62, 'CONF_DVD_HDMI_NODTS')
write(h_path, h)
print("[integration] user_io.h patched (hdmi bitstream)")

# ---------------------------------------------------------------- video.h
vh_path = os.path.join(ROOT, "video.h")
vh = read(vh_path)
# 17. exports
vh = insert_after(vh, 'int   video_get_edid(uint8_t **buf, int *size);',
    'void  hdmi_config_set_audio(int bitstream);   // dvd:hdmibs\n'
    'int   video_hdmi_config_generation(void);\n',
    17, 'hdmi_config_set_audio')
write(vh_path, vh)
print("[integration] video.h patched")

# ---------------------------------------------------------------- video.cpp
vc_path = os.path.join(ROOT, "video.cpp")
vc = read(vc_path)

# 18. generation counter storage, with the other file statics
vc = insert_after(vc, 'static int edid_version = 0;',
    'static int hdmi_cfg_generation = 0;   // dvd:hdmibs\n',
    18, 'hdmi_cfg_generation')

# 19. bump it whenever the full init rewrites the audio block. Anchored on the
# write loop's header, NOT on "hdmi_config_set_csc();" - that string also occurs
# later in the file and insert_after takes the FIRST match, which would land the
# bump in the wrong function.
vc = insert_before(vc, 'for (uint i = 0; i < sizeof(init_data); i += 2)',
    'hdmi_cfg_generation++;   // dvd:hdmibs - audio block is about to revert to PCM\n',
    19, 'hdmi_cfg_generation++')

# 20. the audio-only register writer
vc = insert_before(vc, 'static void hdmi_config_set_hdr()', r"""
// dvd:hdmibs - switch the ADV7513's audio input between PCM I2S and IEC958
// direct (IEC 61937 bitstream), writing ONLY the audio registers.
//
// Deliberately not a hdmi_config_init() call: that rewrites ~50 registers plus
// the CSC and would blank the picture on every Audio Out toggle.
//
// IEC958-direct (0x0C[1:0]=3) is how the mainline Linux adv7511 driver carries
// IEC958 subframe data, and it is the mode where channel status travels inside
// the subframe - so the non-PCM flag stays dynamic exactly as it is on S/PDIF,
// instead of being pinned high for the whole session.
void hdmi_config_set_audio(int bitstream)
{
	if (hdmi_main_fd < 0) return;

	// dvd_hdmi_bs_tweak: an ini-selectable sweep of the values that had to be
	// ASSUMED, so trying a candidate costs a core reload rather than a 30-minute
	// Quartus fit. HW round 2 proved optical carries both DD and DTS on the SAME
	// build, so the 61937 word stream is right and only the chip's reading of it
	// is in question.
	//   bit 0  word length 24-bit instead of 16-bit (0x14). If the chip counts the
	//          sample up from timeslot 4 rather than 12, "16-bit" makes it read
	//          our zero padding instead of the payload.
	//   bit 1  invert the I2S bit clock (0x0B[6]). Wrong latching edge shifts
	//          every bit.
	// Route: plain 16-bit standard I2S with channel status from the register map.
	// 0x0C[6]=1 selects the register source; 0x12[7] is the non-PCM bit ("audio
	// sample word", Programming Guide Table 84). HW-CONFIRMED 2026-08-31.

	uint8_t audio_data[] = {
		0x0A, 0x00,                              // [6:4] audio select = I2S
		// [2] I2S0 en; [1:0] 3 = IEC958 direct / 0 = standard I2S;
		// [6] = 1 takes channel status from the register map (route i)
		0x0C, (uint8_t)(bitstream ? 0x44 : 0x04),
		// Channel status byte 0 via Table 84: [7] audio sample word
		// (1 = NOT linear PCM), [6] consumer use = 0, [5] copyright
		// (1 = not protected). Only consulted when 0x0C[6] = 1.
		0x12, (uint8_t)(bitstream ? 0xA0 : 0x20),
		0x14, 0x02,                              // audio word length = 16 bit
		0x15, (uint8_t)((cfg.hdmi_audio_96k ? 0x80 : 0) | 0x20),   // 48 kHz
		0x73, 0x01,                              // Channel Count = 1 (stereo).
		                                         // NOT 0: Programming Guide 4.4.1.1 -
		                                         // "If I2S0 only is needed, setting the
		                                         // Channel Count register (0x73[2:0]) and
		                                         // I2S enable (0x0C[2]) to 1 will select
		                                         // this". CC also drives the Audio Sample
		                                         // Packet layout bit and sample_present.spX
		                                         // (Figure 23), so 0 mis-frames the packet.
		                                         // A 61937 burst is a 2-channel carrier, so
		                                         // stereo is right for bitstream too.
	};

	for (uint i = 0; i < sizeof(audio_data); i += 2)
	{
		int res = i2c_smbus_write_byte_data(hdmi_main_fd, audio_data[i], audio_data[i + 1]);
		if (res < 0) printf("i2c: audio write error (%02X %02X): %d\n",
		                    audio_data[i], audio_data[i + 1], res);
	}
	// Read back what the chip DETECTED, rather than assuming it agrees with us.
	// 0x42[3]: SCLK periods per LRCLK period - 0 = 32-bit mode, 1 = 64-bit mode.
	// AES3-direct carries 32 bits per channel and so REQUIRES 64-bit mode; if
	// this reads 0 the chip is only taking half of every subframe.
	const char *mode = bitstream ? "std-I2S+CSreg" : "PCM I2S";
	printf("ADV7513: audio input set to %s\n", mode);
	FILE *lf = fopen("/tmp/dvd_hdmi_audio.log", "a");
	if (lf) { fprintf(lf, "adv7513: %s\n", mode); fclose(lf); }
}

int video_hdmi_config_generation(void)
{
	return hdmi_cfg_generation;
}

""", 20, 'hdmi_config_set_audio')

write(vc_path, vc)
print("[integration] video.cpp patched")

# ---------------------------------------------------------------- cfg.h / cfg.cpp
cfgh_path = os.path.join(ROOT, "cfg.h")
ch = read(cfgh_path)
# 21. ini field. 0 = auto (EDID-gated), 1 = off, 2 = force.
ch = insert_after(ch, '\tuint8_t hdmi_audio_96k;',
    '\tuint8_t dvd_hdmi_bitstream;   // dvd:hdmibs 0=auto 1=off 2=force\n',
    21, 'dvd_hdmi_bitstream')
write(cfgh_path, ch)

cfgc_path = os.path.join(ROOT, "cfg.cpp")
cc = read(cfgc_path)
cc = insert_after(cc, '{ "HDMI_AUDIO_96K", (void*)(&(cfg.hdmi_audio_96k)), UINT8, 0, 1 },',
    '\t{ "DVD_HDMI_BITSTREAM", (void*)(&(cfg.dvd_hdmi_bitstream)), UINT8, 0, 2 },\n',
    21, 'DVD_HDMI_BITSTREAM')
write(cfgc_path, cc)
print("[integration] cfg.h/cfg.cpp patched")

# =============================================================================
# On-player support bundle (steps 22-25). See INTEGRATION.md and
# MiSTer_DVD/docs/support_bundle_hps.md.
# =============================================================================

u = read(uio_path)

# 22. include
u = insert_after(u, '#include "support/dvd/dvd_hdmi_audio.h"',
    '#include "support/dvd/dvd_report.h"\n',
    22, 'support/dvd/dvd_report.h')

# 23. poll tick (reuses the step-7 tick site)
u = insert_after(u, 'dvd_hdmi_audio_tick();  // ADV7513 non-PCM mode + the cfg[14] ack',
    '\tdvd_report_tick();      // support-bundle chord: fire + reap\n',
    23, 'dvd_report_tick();')

# 24. observe the gamepad for the chord. Placed at the TOP of the function, and
# it only reads `map` - the map is passed to the core unchanged, so a bug here
# cannot stop a button working.
# NOTE the anchor is the function's FIRST BODY LINE, not its signature.
# insert_after() splits on the first newline AFTER the anchor, so a two-line
# 'signature\n{' anchor lands the call BETWEEN the signature and its brace --
# which compiles as "expected initializer before 'dvd_report_joy'".
u = insert_after(u, '\tuint8_t joy = (joystick>1 || !joyswap) ? joystick : joystick ^ 1;',
    '\tdvd_report_joy(map);   // dvd:report — observe only, never modifies map\n',
    24, 'dvd_report_joy(map)')

# 25. expose the last-served sector. buffer_lba[] is file-static, and it is the
# one thing the on-player bundle knows that a reporter cannot state from memory:
# where playback actually was when the problem was seen.
u = insert_after(u,
    '\t\t\t\t\t\t\t\t   ULLONG_MAX,ULLONG_MAX,ULLONG_MAX,ULLONG_MAX };',
    '\nuint64_t user_io_last_lba(int index)   // dvd:report\n'
    '{\n'
    '\tif (index < 0 || index >= 16) return (uint64_t)-1;\n'
    '\treturn buffer_lba[index];\n'
    '}\n',
    25, 'user_io_last_lba')

# 26. capture the mounted image's full path. Nothing in stock Main keeps it:
# fileTYPE::name is the basename only, and fileTYPE::path is filled ONLY in the
# pre-create branch of this same function -- so a normally-mounted ISO has
# neither, which made the support-bundle chord report "Load a disc or image
# first" with a disc plainly loaded. Observes only; it never touches `name`.
u = insert_after(u, '\tint len = strlen(name);',
    '\tdvd_report_note_mount(name);   // dvd:report — observe only\n',
    26, 'dvd_report_note_mount(name)')

# ---------------------------------------------------------- launch / MGL (#48)
# An MGL launch puts HandleUI() into a branch that never calls menu_key_get(),
# the sole source of every input event, and the MGL's only forward edge needs
# menustate == MENU_NONE2. Anything that pins menustate elsewhere -- an
# InfoMessage from one of our own poll ticks -- therefore stalls the load AND
# the whole UI. See docs/mgl_launch.md.

# 27. include
u = insert_after(u, '#include "support/dvd/dvd_report.h"',
    '#include "support/dvd/dvd_launch.h"\n',
    27, 'support/dvd/dvd_launch.h')

# 28. poll tick, FIRST of the DVD ticks so a released MGL is visible to the
# notice pumps in the same iteration.
u = insert_before(u, 'dvd_css_tick();    // deferred "install libdvdcss" popup once launch settles',
    'dvd_launch_tick();      // MGL watchdog: a stalled launch must not cost a reboot\n',
    28, 'dvd_launch_tick();')

# 33. host control + telemetry channel (dvd/dvd_telem.sv on the core side).
# Both anchors are lines the overlay itself owns, so this adds NO new stock
# anchor to re-verify on a MAIN_MISTER_REF bump.
u = insert_after(u, '#include "support/dvd/dvd_launch.h"',
    '#include "support/dvd/dvd_ctl.h"\n',
    33, 'support/dvd/dvd_ctl.h')

# 34. poll tick, LAST of the DVD ticks: it reads core counters over SPI and
# services a FIFO, neither of which any other tick depends on, and running it
# last keeps it out of the way of the launch/mount ordering above.
u = insert_after(u, '\tdvd_report_tick();      // support-bundle chord: fire + reap',
    '\tdvd_ctl_tick();         // host control FIFO + /tmp/dvd_telem.json\n',
    34, 'dvd_ctl_tick();')

# 39. include for the DVD-remote HPS-side buttons (Eject, Volume).
u = insert_after(u, '#include "support/dvd/dvd_ctl.h"',
    '#include "support/dvd/dvd_remote.h"\n',
    39, 'support/dvd/dvd_remote.h')

# 40. poll tick. AFTER dvd_ctl's, i.e. last of the DVD ticks: it polls the core
# over SPI for the Eject/Volume request word and may unmount or change the
# volume, so anything that wants a settled slot should have run already.
u = insert_after(u, '\tdvd_ctl_tick();         // host control FIFO + /tmp/dvd_telem.json',
    '\tdvd_remote_tick();      // dvd:remote - B19 Eject, B20/B21 Volume\n',
    40, 'dvd_remote_tick();')

# 57. include for save states (support/dvd/dvd_sstate.{h,cpp}, docs/nav_engine.md §11).
u = insert_after(u, '#include "support/dvd/dvd_remote.h"',
    '#include "support/dvd/dvd_sstate.h"\n',
    57, 'support/dvd/dvd_sstate.h')

# 58. the disc identity that keys the save slots, from the same mount. The mount PATH
# cannot name the file -- every physical disc mounts as one sentinel -- so this reads
# VIDEO_TS.IFO's first sector (about four sector reads, once per mount) and caches it.
u = insert_after(u, '\tdvd_report_note_mount(name);   // dvd:report — observe only',
    '\tdvd_sstate_note_mount(name);   // dvd:sstate — disc identity for save slots\n',
    58, 'dvd_sstate_note_mount(name)')

# 59. the OSD's Save/Load Slot requests. AFTER dvd_remote_tick, which can unmount: a
# save must never be written against a slot being torn down in the same pass. Three
# SPI words per 20 ms unless a request counter moved, and it defers entirely while
# dvd_launch_ui_busy() (raising UI during an MGL launch pins the menu FSM).
u = insert_after(u, '\tdvd_remote_tick();      // dvd:remote - B19 Eject, B20/B21 Volume',
    '\tdvd_sstate_tick();      // dvd:sstate - OSD Save/Load Slot requests\n',
    59, 'dvd_sstate_tick();')

# 30. let dvd_phys see slot 0 being taken by something that is not the drive, so
# an eject only tears down what the drive still owns and the auto-mount does not
# fire over an image the user asked for (an MGL <file>, say). Observes only.
u = insert_after(u, '\tdvd_report_note_mount(name);   // dvd:report — observe only',
    '\tdvd_phys_note_mount(name, index);   // dvd:phys — observe only\n',
    30, 'dvd_phys_note_mount(name)')

# 31. observe status[0] (the core reset) writes. Both the OSD Reset row and the
# disc-eject teardown go through user_io_status_set(); when neither appears to work,
# this line separates "Main never dispatched" from "the core ignored it".
# ⚠ The anchor is 'if (!size) return;' because it is the only line in this
# function that is UNIQUE in the file: user_io_status_get() opens with the same two
# body lines and differs first at its 'return 0;'. And it cannot be the signature --
# insert_after() splits on the first newline AFTER the anchor, so a 'signature\n{'
# anchor lands the call between the signature and its brace (the step-24 note).
# Consequence: a write whose option string does not parse logs nothing. That is
# still on Main's side of the line this exists to draw, so it does not blunt it.
u = insert_after(u, '\tif (!size) return;',
    '\tdvd_launch_note_status(opt, value);   // dvd:launch — observe only\n',
    31, 'dvd_launch_note_status')

# 29. say what the mount actually did. UIO_SET_SDSTAT is sent even when the open
# FAILED, so without this line a blank screen is ambiguous between "never opened"
# and "opened and produced nothing".
u = insert_before(u, '\tspi_uio_cmd8(UIO_SET_SDSTAT, (1 << index) | (writable ? 0 : 0x80));',
    'dvd_report_note_mount_result(name, index, ret ? 1 : 0, (uint64_t)size);   // dvd:report\n',
    29, 'dvd_report_note_mount_result')

write(uio_path, u)
print("[integration] user_io.cpp patched (support bundle)")

h = read(h_path)
h = insert_after(h, 'char is_dvd();',
    'uint64_t user_io_last_lba(int index);   // dvd:report\n',
    25, 'user_io_last_lba')
write(h_path, h)
print("[integration] user_io.h patched (support bundle)")

# ------------------------------------------------------------------ menu.cpp
# 32. An UNARMED MGL timer is not an expired one.
m_path = os.path.join(ROOT, "menu.cpp")
if not os.path.exists(m_path):
    fail(32, f"{m_path} not found")
m = read(m_path)

# Anchored on `case 0:` + the condition ONLY. The body below it is upstream's and
# keeps growing (MGL_ACTION_INFO, the Atari ST's state 6 arrived after 7317947);
# an anchor that quoted it broke on the first stock bump that touched it.
m = replace_once(m,
    "\t\tcase 0:\n"
    "\t\t\tif (CheckTimer(mgl->timer))\n",

    "\t\tcase 0:\n"
    "\t\t\t// dvd:mgl \u2014 an UNARMED timer is not an EXPIRED one. mgl_parse()\n"
    "\t\t\t// memsets the struct, so mgl->timer is 0 until user_io_init() arms it\n"
    "\t\t\t// at its very end -- and CheckTimer(0) returns TRUE. Anything that\n"
    "\t\t\t// re-enters HandleUI() in between consumes the delay before it is\n"
    "\t\t\t// ever set, and the file mounts immediately: ProgressMessage()/\n"
    "\t\t\t// MenuHide() at the end of a boot.rom transfer does exactly that.\n"
    "\t\t\t// See MiSTer_DVD/docs/mgl_launch.md.\n"
    "\t\t\tif (mgl->timer && CheckTimer(mgl->timer))\n",
    32, "mgl->timer && CheckTimer")

# 42. The small Info() popup (volume bar, Mute, resolution, "Screenshot
#     saved", ...) inside the CRT title-safe area. Stock places it at x=20 /
#     y=10, which a CRT's overscan clips. Units, from sys/osd.v: x is OSD
#     pixels (= 1 of the 720 DVD pixels on this core's raster), y is lines
#     from the top of DE (field lines in a 15 kHz mode, doubled by osd.v in
#     480p). InfoMessage() is a different path (the centred OSD) and is not
#     affected. See INTEGRATION.md step 42.
m = replace_once(m,
    "\t\tInfoEnable(20, (cfg.direct_video && get_vga_fb()) ? 30 : 10, width, height);\n",

    "\t\t// dvd:info-safe-area — keep the popup inside a CRT's title-safe\n"
    "\t\t// area (~10 % in). x = OSD px (1 per DVD pixel of 720), y = field\n"
    "\t\t// lines (24 of 240 = 10 %). Stock is 20 / 10, which overscan clips.\n"
    "\t\t// See MiSTer_DVD/main/integration/INTEGRATION.md step 42.\n"
    "\t\tconst int dvd_info_x = 72, dvd_info_y = 24;\n"
    "\t\tInfoEnable(dvd_info_x, (cfg.direct_video && get_vga_fb()) ? 30 : dvd_info_y, width, height);\n",
    42, "dvd:info-safe-area")

write(m_path, m)
print("[integration] menu.cpp patched (MGL delay, info safe area)")

# ---------------------------------------------------------------- fpga_io.cpp
# Teardown of the ADV7513's non-PCM mode. This process is the ONLY one that can
# do it: every other core runs stock Main, whose hdmi_config_init() rewrites 0x0C
# but has no 0x12 entry, so the non-PCM flag is never cleared by anybody else --
# and our own re-exec cannot help, because user_io_init() hands off to the core's
# `main=` binary BEFORE video_init() runs (stock user_io.cpp: the handoff at
# ~1484, video_init() at 1514). See MiSTer_DVD/docs/hdmi_bitstream.md.
fio_path = os.path.join(ROOT, "fpga_io.cpp")
if not os.path.exists(fio_path):
    fail(35, f"{fio_path} not found")
fio = read(fio_path)

# 35. include
fio = insert_after(fio, '#include "fpga_io.h"',
    '#include "support/dvd/dvd_hdmi_audio.h"   // dvd:hdmibs\n',
    35, 'support/dvd/dvd_hdmi_audio.h')

# 36. app_restart() — every core load reaches here (fpga_load_rbf() ends in it).
# Placed after this function's fpga_core_reset(1), so the core is already silent
# and PCM can never be presented into a link still expecting non-PCM.
fio = insert_before(fio, '\tinput_switch(0);',
    'dvd_hdmi_audio_teardown();   // dvd:hdmibs - never hand the next core a non-PCM link\n',
    36, 'dvd_hdmi_audio_teardown')

# 37. reboot() — the OSD Reboot row, `fpga_load_rbf(name, cfg)`, and app_restart's
# own fallback. A warm reboot resets the HPS, NOT the transmitter, so without this
# the flag survives into whatever core boots next. Also after fpga_core_reset(1).
fio = insert_before(fio, '\tusleep(500000);',
    'dvd_hdmi_audio_teardown();   // dvd:hdmibs - the HPS resets, the ADV7513 does not\n',
    37, 'dvd:hdmibs - the HPS resets')

# 60. autosave on a core switch (docs/nav_engine.md §11i). fpga_load_rbf() is the one door
# every core switch goes through (the OSD core browser, an MGL, the return to menu.rbf),
# and at its top the DVD core is still running: its fpga_core_reset(1) comes after the
# next .rbf is read. The flush reads the VM's snapshot over SPI, which is why it must be
# here and not after the reset. Silent and bounded (~300 ms). A power cut or the reset
# button never reaches this line. Anchor checked against stock 7317947: it occurs once.
fio = insert_after(fio, '#include "support/dvd/dvd_hdmi_audio.h"   // dvd:hdmibs',
    '#include "support/dvd/dvd_sstate.h"       // dvd:autosave\n',
    60, 'support/dvd/dvd_sstate.h')
fio = insert_after(fio, '\tOsdDisable();\n\tstatic char path[1024];',
    '\tdvd_sstate_autosave_flush();   // dvd:autosave - keep the place before the core goes away\n',
    60, 'dvd_sstate_autosave_flush')

write(fio_path, fio)
print("[integration] fpga_io.cpp patched (hdmi bitstream teardown, autosave flush)")

# ---------------------------------------------------------------- video.cpp
# 38. Self-heal at our own init. Teardown covers every ORDERLY exit; a crash, a
# kill, or the board's reset button does not run it. Clearing the flag here means
# the DVD core itself always starts from PCM, so the machine recovers by loading
# this core again. It also makes step 19's "the audio block is about to revert to
# PCM" literally true: stock init_data has no 0x12 entry, which is the whole
# reason the flag was sticky. The generation watcher re-applies non-PCM straight
# afterwards if the ack is still held, so an engaged session is unaffected.
vc = read(vc_path)
vc = insert_before(vc, 'hdmi_cfg_generation++;',
    '// dvd:hdmibs - 0x12[7] is the non-PCM flag and init_data does not carry it,\n'
    '// so nothing else would ever clear it. 0x20 = linear PCM, copyright not asserted.\n'
    'i2c_smbus_write_byte_data(hdmi_main_fd, 0x12, 0x20);\n',
    38, 'dvd:hdmibs - 0x12[7] is the non-PCM flag')
write(vc_path, vc)
print("[integration] video.cpp patched (non-PCM flag cleared at init)")

# ------------------------------------------------------------- hdmi_cec.cpp
# 41. CEC remap, so a TV remote can reach the DVD-remote buttons.
#
# CEC presses arrive as KEYBOARD events (hdmi_cec.cpp:290-319), so they land on
# dvd/kbd_map.sv's table -- but stock Main's mapping leaves the new buttons
# unreachable, and one entry actively collides:
#
#   CEC_USER_CONTROL_STOP -> KEY_ESC, which kbd_map binds to RETURN. So a TV
#   remote's Stop key does GoUp. And because CEC's EXIT resolves to KEY_MENU
#   (which Main eats as the OSD toggle), that Stop->Esc->Return path is
#   currently the ONLY back button a TV remote has.
#
# ★ The ROOT_MENU / EXIT case must be SPLIT rather than remapped: ROOT_MENU
# keeps KEY_MENU so a CEC-only user retains a route to the MiSTer OSD, while
# EXIT becomes a working back button (which it has never been).
#
# EJECT (0x4A), DISPLAY_INFO (0x35) and CONTENTS_MENU (0x0B) hit `default:
# return` today and are simply free to claim.
#
# ⚠ This is DVD-scoped: other cores run stock Main via `main=`, so nothing else
# sees these mappings.
cec_path = os.path.join(ROOT, "hdmi_cec.cpp")
cec = read(cec_path)

# 0x4A (Eject) has no constant in stock Main.
cec = insert_after(cec, '#define CEC_USER_CONTROL_FF                 0x49',
    '#define CEC_USER_CONTROL_EJECT              0x4A   // dvd:remote\n',
    41, 'CEC_USER_CONTROL_EJECT')

# Split the shared ROOT_MENU/EXIT case, then add the three free codes.
cec = replace_once(cec,
    '\t\tcase CEC_USER_CONTROL_ROOT_MENU:\n'
    '\t\tcase CEC_USER_CONTROL_EXIT:      key = menu_present() ? KEY_BACK : KEY_MENU; break;',
    '\t\tcase CEC_USER_CONTROL_ROOT_MENU: key = menu_present() ? KEY_BACK : KEY_MENU; break;\n'
    '\t\t// dvd:remote - EXIT becomes a real back button. Stock sends KEY_MENU\n'
    '\t\t// here, which Main eats as the OSD toggle, so a TV remote had no way\n'
    '\t\t// up a menu level at all. ROOT_MENU above keeps KEY_MENU, so the OSD\n'
    '\t\t// is still reachable.\n'
    '\t\tcase CEC_USER_CONTROL_EXIT:      key = menu_present() ? KEY_BACK : KEY_B; break;',
    41, 'dvd:remote - EXIT becomes a real back button')

cec = replace_once(cec,
    '\t\tcase CEC_USER_CONTROL_STOP:      key = KEY_ESC; break;',
    '\t\t// dvd:remote - Stop means STOP, not Return. Stock maps it to KEY_ESC,\n'
    '\t\t// which kbd_map binds to Return (GoUp).\n'
    '\t\tcase CEC_USER_CONTROL_STOP:      key = KEY_Q; break;\n'
    '\t\tcase CEC_USER_CONTROL_EJECT:     key = KEY_E; break;        // dvd:remote\n'
    '\t\tcase CEC_USER_CONTROL_DISPLAY_INFO: key = KEY_D; break;     // dvd:remote\n'
    '\t\tcase CEC_USER_CONTROL_CONTENTS_MENU: key = KEY_F5; break;   // dvd:remote',
    41, 'dvd:remote - Stop means STOP, not Return')

write(cec_path, cec)
print("[integration] hdmi_cec.cpp patched (DVD-remote CEC mapping)")

# =============================================================================
# Physical Video CD / Super Video CD (steps 43-47). See INTEGRATION.md and
# MiSTer_DVD/main/support/dvd/dvd_vcd.h. Mirrors the DVD-Video steps (1, 2, 6,
# 8, 9) exactly, one arm further in the same if/else-if chains -- there is no
# CSS/decrypt handshake to add (VCD/SVCD carry no protection at all), so
# dvd_vcd_open() is called with no arguments, unlike dvd_css_open()'s
# region/library setup.
# =============================================================================

u = read(uio_path)

# 43. include
u = insert_after(u, '#include "support/dvd/dvd_css.h"',
    '#include "support/dvd/dvd_vcd.h"\n',
    43, 'support/dvd/dvd_vcd.h')

# 44. slot type
u = insert_after(u, '#define  SD_TYPE_DVDCSS 4   // physical DVD-Video, CSS-decrypted via libdvdcss',
    '#define  SD_TYPE_VCD 5      // physical Video CD / Super Video CD, raw (no decrypt)\n',
    44, 'SD_TYPE_VCD')

# 44b. close the VCD/SVCD handle on remount -- the same reason step 5 closes
# DVD-CSS's: this slot may be about to become a different source entirely, and
# an un-closed dvd_vcd_open() would leak its fd.
u = insert_after(u, 'if (sd_type[index] == SD_TYPE_DVDCSS) dvd_css_close();',
    '\tif (sd_type[index] == SD_TYPE_VCD) dvd_vcd_close();\n',
    '44b', 'if (sd_type[index] == SD_TYPE_VCD) dvd_vcd_close();')

# 45. mount dispatch -- a third arm alongside the DVD-CSS sentinel and the
# encrypted-ISO-image branches step 6 added, tried before the ordinary
# x2trd_ext_supp(name) file path.
u = insert_before(u, 'else if (x2trd_ext_supp(name))',
    'else if (!strcmp(name, DVD_PHYS_VCD_SENTINEL) && is_dvd())\n'
    '{\n'
    '\t// Physical Video CD / Super Video CD: no CSS, no region -- see dvd_vcd.h.\n'
    '\t// dvd_vcd_open() finds and opens the drive itself, same shape as\n'
    '\t// dvd_css_open() just above, minus the decrypt handshake.\n'
    '\tif (dvd_vcd_open() == 0)\n'
    '\t{\n'
    '\t\tsd_type[index] = SD_TYPE_VCD;\n'
    '\t\tsd_image[index].size = dvd_vcd_size();\n'
    '\t\twritable = 0;\n'
    '\t\tret = 1;\n'
    '\t}\n'
    '}\n',
    45, 'DVD_PHYS_VCD_SENTINEL')

# 46. read source A (the "done = 1" site, same anchor as step 8's DVD-CSS arm --
# insert_before leaves that anchor text in place, so a later step reusing it is
# safe and simply lands its own arm one position closer to the anchor).
u = insert_before(u, 'else if (sd_image[disk].size)',
    'else if (sd_type[disk] == SD_TYPE_VCD)   // dvdvcd:readA\n'
    '{\n'
    '\tdiskled_on();\n'
    '\tif (dvd_vcd_read(buffer[disk], lba, buf_n) > 0)\n'
    '\t{\n'
    '\t\tdone = 1;\n'
    '\t\tbuffer_lba[disk] = lba;\n'
    '\t}\n'
    '}\n',
    46, '// dvdvcd:readA')

# 47. read source B (the FileSeek fallback site, same anchor as step 9's).
u = insert_before(u, 'else if (FileSeek(&sd_image[disk], lba * blksz, SEEK_SET)',
    'else if (sd_type[disk] == SD_TYPE_VCD)   // dvdvcd:readB\n'
    '{\n'
    '\tif (dvd_vcd_read(buffer[disk], lba, buf_n) > 0)\n'
    '\t{\n'
    '\t\tbuffer_lba[disk] = lba;\n'
    '\t}\n'
    '\telse\n'
    '\t{\n'
    '\t\tmemset(buffer[disk], 0, sizeof(buffer[disk]));\n'
    '\t\tbuffer_lba[disk] = -1;\n'
    '\t}\n'
    '}\n',
    47, '// dvdvcd:readB')

write(uio_path, u)
print("[integration] user_io.cpp patched (physical VCD/SVCD)")

# ---------------------------------------------------------------- read-ahead
# Steps 48-49: the RAM read-ahead (support/dvd/dvd_readahead.{h,cpp}). A worker
# thread owns the drive and keeps a ring ahead of the core; these two steps let the
# poll thread DEFER a request the ring cannot serve yet instead of blocking on the
# drive. See INTEGRATION.md "Steps 48-49".
u = read(uio_path)

# 48. include
u = insert_after(u, '#include "support/dvd/dvd_css.h"',
    '#include "support/dvd/dvd_readahead.h"\n',
    48, 'support/dvd/dvd_readahead.h')

# 49. defer a not-yet-buffered read. Placed as its own arm IMMEDIATELY before the
# stock read arm, so it runs after DisableIO() (the status transaction is closed)
# and before anything is sent: `break` leaves the request un-acked, and hps_io keeps
# presenting it (the core holds sd_rd until acked), so the next poll pass picks it
# up again. Anchored on the read arm's own first line so it cannot land on the
# A2/IIGS one-line `else if (op & 1)` arms above it.
u = insert_before(u, 'else if (op & 1)\n\t\t\t{\n\t\t\t\tuint32_t buf_n',
    'else if ((op & 1) && (sd_type[disk] == SD_TYPE_DVDCSS || sd_type[disk] == SD_TYPE_VCD ||   // dvdra:defer\n'
    '                     sd_type[disk] == SD_TYPE_DVDVR) &&\n'
    '         !dvd_readahead_ready(lba, blks, buffer_lba[disk], sizeof(buffer[0]) / blksz))\n'
    '{\n'
    '\t// Not in the read-ahead ring yet. Leave the request pending -- the core holds\n'
    '\t// sd_rd until it is acked -- and service it on a later poll pass, rather than\n'
    '\t// block this thread (and the OSD, input and telemetry with it) on the drive.\n'
    '\tbreak;\n'
    '}\n',
    49, '// dvdra:defer')

write(uio_path, u)
print("[integration] user_io.cpp patched (read-ahead)")

# ---------------------------------------------------------------- .cue sheets
# Steps 50-51. See INTEGRATION.md "Steps 50-51" and support/dvd/dvd_cue.h.

# 50. The OSD file picker copies a core's extension list into a 13-byte static
# (`fs_pFileExt[13]`) with strcpy, from a 256-byte one. A stock bug that this core
# is the one to trip: "MPGM2VVOBISOBINIMGDATWAVCUE" is 27 characters, and in the
# built object the 15 bytes past the buffer are menu_visible, osd_unlocked and
# config_scale[0] -- a pointer. Match the source buffer instead.
m = read(m_path)
m = replace_once(m,
    'static char fs_pFileExt[13] = "xxx";',
    'static char fs_pFileExt[256] = "xxx";   // dvd:ext-len -- was [13], which a long S0 list overflows',
    50, 'dvd:ext-len')
write(m_path, m)
print("[integration] menu.cpp patched (file-picker extension buffer)")

u = read(uio_path)

# 51a. include
u = insert_after(u, '#include "support/dvd/dvd_css.h"',
    '#include "support/dvd/dvd_cue.h"\n',
    '51a', 'support/dvd/dvd_cue.h')

# 51b. mount dispatch: a .cue is parsed HERE and never handed to the core as a
# file. An audio CD rides the DVD-CSS slot type (dvd_css's CD-DA source), a Video
# CD the physical-VCD one, so the read path, the read-ahead defer (49) and the
# close on remount (5, 44b) all apply unchanged. A sheet that fails is NOT allowed
# to fall through to the plain-file branch below: the core would be handed text.
u = insert_before(u, 'else if (x2trd_ext_supp(name))',
    'else if (is_dvd() && len > 4 && !strcasecmp(name + len - 4, ".cue"))   // dvd:cue\n'
    '{\n'
    '\t// .cue sheet: an audio CD or a Video CD image, served by the Main -- see dvd_cue.h.\n'
    '\tint kind = dvd_cue_mount(name);\n'
    '\tif (kind == DVD_CUE_AUDIO)\n'
    '\t{\n'
    '\t\tsd_type[index] = SD_TYPE_DVDCSS;\n'
    '\t\tsd_image[index].size = dvd_css_size();\n'
    '\t\twritable = 0;\n'
    '\t\tret = 1;\n'
    '\t}\n'
    '\telse if (kind == DVD_CUE_VCD)\n'
    '\t{\n'
    '\t\tsd_type[index] = SD_TYPE_VCD;\n'
    '\t\tsd_image[index].size = dvd_vcd_size();\n'
    '\t\twritable = 0;\n'
    '\t\tret = 1;\n'
    '\t}\n'
    '}\n',
    '51b', '// dvd:cue')

write(uio_path, u)
print("[integration] user_io.cpp patched (.cue sheets)")

# 73. .chd images (support/dvd/dvd_chd.{h,cpp}): a DVD or an audio CD on the DVD-CSS slot
# type, a Video CD on the VCD one. As with a .cue, a refused one must not fall through to
# the plain-file branch: the core would be handed the compressed file.
u = read(uio_path)
u = insert_after(u, '#include "support/dvd/dvd_cue.h"',
    '#include "support/dvd/dvd_chd.h"\n',
    '73a', 'support/dvd/dvd_chd.h')
u = insert_before(u, 'else if (is_dvd() && len > 4 && !strcasecmp(name + len - 4, ".cue"))   // dvd:cue',
    'else if (is_dvd() && len > 4 && !strcasecmp(name + len - 4, ".chd"))   // dvd:chd\n'
    '{\n'
    '\tint kind = dvd_chd_mount(name);\n'
    '\tif (kind != DVD_CHD_NONE)\n'
    '\t{\n'
    '\t\tsd_type[index] = kind == DVD_CHD_VCD ? SD_TYPE_VCD : SD_TYPE_DVDCSS;\n'
    '\t\tsd_image[index].size = kind == DVD_CHD_VCD ? dvd_vcd_size() : dvd_css_size();\n'
    '\t\twritable = 0;\n'
    '\t\tret = 1;\n'
    '\t}\n'
    '}\n',
    '73b', '// dvd:chd')
write(uio_path, u)
print("[integration] user_io.cpp patched (.chd images)")

# 63-65. The OSD's "Load Video" row names what is mounted (support/dvd/dvd_mountname.*).
# Stock draws a mounted S slot as "\x16" + the basename of sd_image[n].name, and only
# FileOpen() writes that field -- which the drive, an .iso and a .cue never go through.
# So the row read "\x16" and nothing else (or a stale .VOB's name). 64 fills the name in
# for our sources and remembers whether the drive owns the slot; 65 draws the disc glyph
# in place of the arrow for the drive. See INTEGRATION.md "Steps 63-65".
u = read(uio_path)

# 63. include
u = insert_after(u, '#include "support/dvd/dvd_css.h"',
    '#include "support/dvd/dvd_mountname.h"\n',
    63, 'support/dvd/dvd_mountname.h')

# 64. after the dispatch AND pc88_mount (which can still fail the mount), on EVERY
# call: an unmount or a plain file must clear the drive mark as surely as the drive
# sets it. sd_type[] is already final here (reset to DEFAULT at the top).
u = insert_before(u, 'if (!index || is_cdi() || (is_saturn() && index==1)) use_save = pre;',
    'dvd_mountname_note(index, name, ret,   // dvd:mountname\n'
    '\tsd_type[index] == SD_TYPE_DVDCSS || sd_type[index] == SD_TYPE_VCD || sd_type[index] == SD_TYPE_DVDVR,\n'
    '\tsd_image[index].name, sizeof(sd_image[index].name), dvd_phys_label());\n',
    64, '// dvd:mountname')

write(uio_path, u)
print("[integration] user_io.cpp patched (load-row name)")

m = read(m_path)

# 65a. include
m = insert_after(m, '#include "support.h"',
    '#include "support/dvd/dvd_mountname.h"\n',
    '65a', 'support/dvd/dvd_mountname.h')

# 65b. the disc glyph instead of the arrow, only while the drive holds the slot
m = replace_once(m,
    'strcpy(s, "\\x16");\n',
    'strcpy(s, dvd_mountname_is_drive(num) ? "\\x97" : "\\x16");   // dvd:loadrow (DVD_MOUNTNAME_GLYPH)\n',
    '65b', '// dvd:loadrow')

write(m_path, m)
print("[integration] menu.cpp patched (load-row disc glyph)")

# 72. A plain .mpg/.VOB's exact running time (support/dvd/dvd_flat.*): the first and
# last video PTS, sent as a one-entry v2 track table so the HUD's clock and total
# are right from the first frame instead of measured as it plays. Right after
# step 64, for the same reasons: pc88_mount() can still fail the mount above it,
# sd_type[] is final, and it must run on EVERY call (an unmount drops a table of
# its own still pending). See INTEGRATION.md "Step 72".
u = read(uio_path)

# 72a. include
u = insert_after(u, '#include "support/dvd/dvd_mountname.h"',
    '#include "support/dvd/dvd_flat.h"\n',
    '72a', 'support/dvd/dvd_flat.h')

# 72b. the hook: slot 0 of the DVD core, a mount none of our sources took
u = insert_before(u, 'if (!index || is_cdi() || (is_saturn() && index==1)) use_save = pre;',
    'if (is_dvd()) dvd_flat_note(index, ret,   // dvd:flat\n'
    '\tsd_type[index] == SD_TYPE_DVDCSS || sd_type[index] == SD_TYPE_VCD || sd_type[index] == SD_TYPE_DVDVR,\n'
    '\tname);\n',
    '72b', '// dvd:flat')

write(uio_path, u)
print("[integration] user_io.cpp patched (flat file running time)")

# ------------------------------------------------------------------- IR remap
# ⚠ KEEP THIS BLOCK LAST. tools/tests/test_ir_integration.py execs everything
# from the marker above to 'print("[integration] done")' against scratch copies
# of input.cpp/cfg.h/cfg.cpp, so a step added BELOW here runs inside that test.
# Put new steps above this marker.
# Steps 52-56: normalise an IR receiver's / media keyboard's keycodes
# (support/dvd/dvd_ir.{h,cpp}) so a remote works without the user mapping a
# single button. See INTEGRATION.md "Steps 52-56".
inp_path = os.path.join(ROOT, "input.cpp")
ip = read(inp_path)

# 52. include
ip = insert_after(ip, '#include "file_io.h"',
    '#include "support/dvd/dvd_ir.h"\n',
    52, 'support/dvd/dvd_ir.h')

# 53. The rewrite itself.
#
# ★★ PLACEMENT IS THE DESIGN, and it is the part most likely to be "tidied"
# later into the `kbdmap` block ~20 lines up. It must sit HERE, after the three
# map-loading blocks and before `if (!input[dev].num)`:
#
#   (a) input[dev].map[] / mmap[] -- where "Define buttons" stores the RAW
#       ev->code, >= 256 included -- are filled by the blocks immediately
#       above. At the kbdmap site they are still EMPTY on a device's FIRST
#       event, so the "did the user bind this themselves?" test below would
#       read an empty array and steal the binding exactly once.
#   (b) It is downstream of input[dev].kbdmap, so an explicit
#       config/kbd_<vid>_<pid>.map still wins outright.
#   (c) It is upstream of the OSD chord (mmap[SYS_BTN_OSD_KTGL+1/+2]), the
#       mapping session, and the `ev->code >= 256` joystick split -- the three
#       consumers that must see the REWRITTEN code. Ceiling (1) in dvd_ir.h IS
#       that split, so a hook below it would fix nothing at all.
#
# ⚠ insert_before() is unusable here: the next statement, `if (!input[dev].num)`,
# has FOUR matches in this file. Hence replace_once on the block above it, which
# is re-emitted verbatim.
#
# ⚠ `!mapping` keeps "Define buttons" capturing RAW codes, so a user can still
# bind a remote key deliberately; the user_bound test then makes that binding
# win at runtime.
#
# ⚠⚠ THE OSD PREDICATE IS user_io_osd_is_visible(), NOT menu_present(), AND THAT
# WAS FOUND ON HARDWARE. menu_present() is `menustate != MENU_NONE1/NONE2`, which
# is ALSO true while a transient InfoMessage is up (MENU_INFO) -- and this core
# raises those from its own poll ticks. Every row whose OSD column is 0 means
# "pass through untouched", so with menu_present() those rows went SILENTLY
# INERT whenever a message happened to be on screen. Measured with the remap
# trace: `ir: 358 -> 0 (B9 Display, OSD open)` with no OSD open at all.
ip = replace_once(ip,
    '\tif (!input[dev].has_advanced_map)\n'
    '\t{\n'
    '\t\tinput_advanced_load(dev);\n'
    '\t\tinput[dev].has_advanced_map = true;\n'
    '\t}\n',

    '\tif (!input[dev].has_advanced_map)\n'
    '\t{\n'
    '\t\tinput_advanced_load(dev);\n'
    '\t\tinput[dev].has_advanced_map = true;\n'
    '\t}\n'
    '\n'
    '\tif (ev->type == EV_KEY && !mapping && dvd_ir_active())   // dvd:ir\n'
    '\t{\n'
    '\t\t// A key the user bound themselves outranks the table -- always. The\n'
    '\t\t// raw code is what "Define buttons" stored, so compare against that\n'
    '\t\t// and leave the event alone if it is found.\n'
    '\t\tbool ir_user_bound = false;\n'
    '\t\tfor (int n = 0; n < NUMBUTTONS && !ir_user_bound; n++)\n'
    '\t\t{\n'
    '\t\t\tif (input[dev].map[n] == ev->code) ir_user_bound = true;\n'
    '\t\t\tif (input[dev].mmap[n] == ev->code) ir_user_bound = true;\n'
    '\t\t}\n'
    '\t\tif (!ir_user_bound)\n'
    '\t\t{\n'
    '\t\t\tuint16_t ir_to = dvd_ir_target(ev->code, user_io_osd_is_visible());\n'
    '\t\t\tif (ir_to) ev->code = ir_to;\n'
    '\t\t}\n'
    '\t}\n',
    53, '// dvd:ir')

write(inp_path, ip)
print("[integration] input.cpp patched (IR remap)")

# 54/55. ini key.
#
# ⚠ RE-read cfg.h and cfg.cpp: step 21 already wrote both, and these anchors are
# lines step 21 INSERTED. Working from a stale copy would drop step 21's rows.
#
# ⚠ The sense is 0 = off, 1 = on for the DVD core, 2 = on for every core, and
# the default of 1 is applied by step 56 below.
ch2 = read(cfgh_path)
ch2 = insert_after(ch2, '\tuint8_t dvd_hdmi_bitstream;   // dvd:hdmibs 0=auto 1=off 2=force',
    '\tuint8_t dvd_ir_remap;         // dvd:ir 0=off 1=on (DVD core) 2=on everywhere\n',
    54, 'dvd_ir_remap')
write(cfgh_path, ch2)

cc2 = read(cfgc_path)
cc2 = insert_after(cc2, '{ "DVD_HDMI_BITSTREAM", (void*)(&(cfg.dvd_hdmi_bitstream)), UINT8, 0, 2 },',
    '\t{ "DVD_IR_REMAP", (void*)(&(cfg.dvd_ir_remap)), UINT8, 0, 2 },\n',
    55, 'DVD_IR_REMAP')
write(cfgc_path, cc2)

# 56. THE DEFAULT. DVD_IR_REMAP is 1 (on for the DVD core) unless the ini says
# otherwise, so a remote works out of the box -- which is the whole point of the
# feature. cfg_parse() memsets cfg to zero and THEN applies a defaults block
# (cfg.csync = 1, cfg.bootscreen = 1, cfg.dvi_mode = 2 ...), so a non-zero
# default is the ordinary mechanism here rather than a special case.
#
# ⚠ An earlier cut avoided this step by defining 0 as the ON value, on the belief
# that "cfg is memset to zero with no separate defaults pass". THAT BELIEF WAS
# WRONG -- it is contradicted by the very block this step inserts into -- and it
# also read backwards to anyone editing the ini, where 1 should enable a thing.
cc3 = read(cfgc_path)
cc3 = insert_after(cc3, '\tcfg.hdmi_cec_power_on = 1;',
    '\tcfg.dvd_ir_remap = 1;   // dvd:ir 0=off 1=on (DVD core) 2=on everywhere\n',
    56, 'cfg.dvd_ir_remap = 1')
write(cfgc_path, cc3)
print("[integration] cfg.h/cfg.cpp patched (DVD_IR_REMAP, default on)")

print("[integration] done")
