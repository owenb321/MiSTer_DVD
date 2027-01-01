#!/usr/bin/env bash
#
# run_tests.sh — host-side tests for the MiSTer_DVDcss overlay modules.
#
# These are ordinary native builds: no ARM toolchain, no MiSTer, no Docker. Each
# test #includes the module under test and stubs the rest of Main at link time,
# so it exercises the real logic rather than a paraphrase of it.
#
#   ./run_tests.sh          GREEN only
#   ./run_tests.sh --red    + mutations, each caught by the test written for it
#
set -e
cd "$(dirname "$0")"

RED=0
[ "${1:-}" = "--red" ] && RED=1

CXX="${CXX:-g++}"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

# Stage the overlay where its own relative includes resolve. dvd_phys.cpp reaches
# for "../../user_io.h"; an EMPTY file there is deliberate -- the test defines the
# handful of Main functions it needs before including the module, so they are
# already in scope and there is no second copy of Main's API to drift out of date.
TREE="$OUT/tree"
mkdir -p "$TREE/support/dvd"
cp ../support/dvd/*.cpp ../support/dvd/*.h "$TREE/support/dvd/"
: > "$TREE/user_io.h"
: > "$TREE/menu.h"
: > "$TREE/video.h"
: > "$TREE/cfg.h"
: > "$TREE/hardware.h"
: > "$TREE/osd.h"
: > "$TREE/file_io.h"
# dvd_remote.cpp reaches for these two as well (spi_uio_cmd_cont/spi_w, and
# set_volume -- the framework's ONE attenuator).
: > "$TREE/spi.h"
: > "$TREE/audio.h"
# dvd_mountname.cpp writes the disc glyph into Main's OSD font (charfont[][]).
: > "$TREE/charrom.h"

# DVD-VR fixtures (dvd_udf_test / dvd_vr_test): synthetic UDF images from
# tools/vr_fixture.py, which tools/check_vr_oracles.py proves against libudfread
# and pixelbeat dvd-vr. Generated, not committed: they are ~700 KB each.
export VR_FIXTURES="$OUT/vr"
for v in basic longad efe aed anchor_end deleted videots sparable spared vat allcprm; do
    python3 ../../tools/vr_fixture.py "$VR_FIXTURES/$v" --variant "$v"
done

# ...and, where the tool exists, one image built by a UDF writer that is NOT ours:
# genisoimage laying out the same two files. Everything else here reads images our
# own generator wrote, so this is the arm that says the reader handles a real ISO
# rather than our idea of one. Skipped silently when genisoimage is absent.
if command -v genisoimage >/dev/null 2>&1; then
    G="$VR_FIXTURES/genisoimage"
    mkdir -p "$G/files/DVD_RTAV"
    cp "$VR_FIXTURES/basic/VR_MANGR.IFO" "$VR_FIXTURES/basic/VR_MOVIE.VRO" "$G/files/DVD_RTAV/"
    cp "$VR_FIXTURES/basic/expected.bin" "$VR_FIXTURES/basic/manifest.txt" "$G/"
    genisoimage -udf -quiet -o "$G/disc.img" "$G/files"
fi

# The audio CD text blob as its format states it, for dvd_cdinfo_test.
export CDTEXT_REF="$OUT/cdtext"
python3 ../../tools/cdtext_ref.py "$CDTEXT_REF" >/dev/null

# dvd_chd_test runs against the real libchdr, which lives in stock Main's tree: the one
# main/build_main.sh fetches, or MAIN_MISTER_SRC. Without it the test is skipped, loudly.
STOCK="${MAIN_MISTER_SRC:-../.build/Main_MiSTer}"
CHD_FLAGS=()
if [ -d "$STOCK/lib/libchdr" ]; then
    STOCK="$(cd "$STOCK" && pwd)"
    mkdir -p "$OUT/chdr"
    ( cd "$OUT/chdr" && ls "$STOCK"/lib/{miniz,lzma,zstd/lib/common,zstd/lib/decompress,libchdr}/*.c |
        xargs -P 8 -n 4 "${CC:-gcc}" -c -O1 -w -Wno-incompatible-pointer-types -I"$STOCK/lib/libchdr/include" -I"$STOCK/lib/miniz" \
            -I"$STOCK/lib/lzma" -I"$STOCK/lib" -I"$STOCK/lib/zstd/lib" -D_7ZIP_ST -DHAVE_STDINT_H -DHAVE_STDLIB_H \
            -DZSTD_DISABLE_ASM -D_FILE_OFFSET_BITS=64 && ar rcs libchdr.a *.o )
    CHD_FLAGS=(-D_FILE_OFFSET_BITS=64 -I "$STOCK/lib/libchdr/include" "$OUT/chdr/libchdr.a" -lm)
fi
export CHDMAN="${CHDMAN:-$(command -v chdman || true)}"

# Extra compiler arguments one test needs; they go last, for the library.
extra_flags() { case "$1" in dvd_chd_test*) echo "${CHD_FLAGS[@]}";; esac; }

fail=0
python3 ../../tools/test_cd_lookup.py | grep -v "  ok " || true
[ "${PIPESTATUS[0]}" = 0 ] || fail=1
for t in *_test.cpp; do
    n="${t%.cpp}"
    echo "### $n"
    if [ "$n" = dvd_chd_test ] && [ ${#CHD_FLAGS[@]} = 0 ]; then
        echo "  !! SKIPPED: no stock Main tree for libchdr (run main/build_main.sh, or set MAIN_MISTER_SRC)"; echo; continue
    fi
    "$CXX" -std=c++11 -Wall -Wno-unused-function -O0 -g -pthread \
        -I "$TREE/support/dvd" -o "$OUT/$n" "$t" $(extra_flags "$n")
    "$OUT/$n" || fail=1
    echo
done

# ---------------------------------------------------------------------------
# RED arm. A decision table is exactly the shape that passes without proving
# anything, so each mutation must be caught BY ITS OWN test -- one caught only by
# some unrelated assertion leaves the intended arm vacuous. A mutation that fails
# to COMPILE is a harness failure, not a pass: it proves nothing about the test.
red_case() {
    local mod="$1" test="$2" expect="$3" sedexpr="$4" name="$5"
    local dir="$OUT/red_$name"
    if [ "$test" = dvd_chd_test.cpp ] && [ ${#CHD_FLAGS[@]} = 0 ]; then echo "  RED $name SKIPPED (no libchdr)"; return; fi
    cp -r "$TREE" "$dir"
    sed "$sedexpr" "$TREE/support/dvd/$mod" > "$dir/support/dvd/$mod"
    if cmp -s "$TREE/support/dvd/$mod" "$dir/support/dvd/$mod"; then
        echo "  !! RED $name: mutation matched nothing (the anchor moved)"; fail=1; return
    fi
    if ! "$CXX" -std=c++11 -Wall -Wno-unused-function -O0 -g -pthread \
            -I "$dir/support/dvd" -o "$dir/bin" "$test" $(extra_flags "$test") 2>"$dir/build.log"; then
        echo "  !! RED $name: mutant did not compile"; sed -n '1,4p' "$dir/build.log"
        fail=1; return
    fi
    local log="$dir/log"
    "$dir/bin" > "$log" 2>&1 && { echo "  !! RED $name: test PASSED against broken code"; fail=1; return; }
    # -e: an expect string may legitimately START with "--" (a CLI flag being
    # asserted present or absent), which grep would otherwise read as an option.
    if ! grep -q -e "$expect" "$log"; then
        echo "  !! RED $name: caught, but not by \"$expect\""
        grep -e "FAIL" "$log" | head -3; fail=1
    else
        echo "  RED $name -> caught by \"$expect\""
    fi
}

if [ "$RED" -eq 1 ]; then
    echo "### RED arm"

    # ---- dvd_chd: each of these still opens the image and plays something --
    red_case dvd_chd.cpp dvd_chd_test.cpp "track 2 (past the padding)" \
        "s/^\t\tframe += .*CHD_TRACK_PAD;$/\t\tframe += fr;/" chd-no-track-padding
    red_case dvd_chd.cpp dvd_chd_test.cpp "track 1 (byte order, subcode)" \
        "s/? DVD_CUE_FT_MOTOROLA : DVD_CUE_FT_BINARY/? DVD_CUE_FT_BINARY : DVD_CUE_FT_BINARY/" chd-audio-endian
    red_case dvd_chd.cpp dvd_chd_test.cpp "track 2 starts after its pregap" \
        "s/const int stored = .*/const int stored = 0;/" chd-pregap-not-stored
    red_case dvd_chd.cpp dvd_chd_test.cpp "track 3, its silent pregap counted" \
        "s/= stored ? 0 : pregap;/= 0;/" chd-silent-pregap-lost
    red_case dvd_chd.cpp dvd_chd_test.cpp "400 random reads, wrong" \
        "s/if (!g_hunk_ok || g_hunkno != h)/if (!g_hunk_ok)/" chd-stale-hunk
    red_case dvd_chd.cpp dvd_chd_test.cpp "bytes that differ" \
        "s/uint32_t h = (uint32_t)(off \/ g_hunkbytes)/uint32_t h = (uint32_t)((uint32_t)off \/ g_hunkbytes)/" chd-32-bit-offset
    red_case dvd_chd.cpp dvd_chd_test.cpp "wrong bytes, track 1 (byte order, subcode)" \
        "s/^#define CHD_FRAME .*/#define CHD_FRAME 2352/" chd-no-subcode
    red_case dvd_chd.cpp dvd_chd_test.cpp "a GD-ROM" \
        "s/if (has_meta(GDROM_OLD_METADATA_TAG) .*/if (0)/" chd-gdrom-accepted
    red_case dvd_cue.cpp dvd_chd_test.cpp "closing lets go of the image" \
        "s/if (cue_payload_close) cue_payload_close();/;/" chd-never-closed

    # ---- dvd_phys: the eject button, both reported symptoms --------------
    # "eject does not eject the disc, instead it reloads it... we see the key
    # cracking message again and the disc starts over."
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "does NOT re-mount the disc still in the tray" \
        "s/^\tforeign = 1;$/\tforeign = 0;/" \
        phys-eject-remounts

    # The tray asked to open while the CSS session still holds /dev/srN, which
    # the kernel refuses -- so nothing ejects.
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "tray opened AFTER the unmount" \
        "s/^\tteardown_to_idle(now);$/\t;/" \
        phys-eject-order

    # The kernel's tray lock left on: a drive that obeys PREVENT MEDIUM REMOVAL
    # ignores its own button for as long as the core holds the disc.
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "kernel lock cleared before the mount" \
        "s/^\tdrive_never_lock(fd);$/\t;/" \
        phys-lock-left-on

    # The unlock sent only once per insertion: udev's cdrom_id --lock-media
    # re-locks after the edge, and a drive that cannot report eject requests
    # keeps a dead button for the whole session (the second rig, 2026-10-14).
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "udev's lock released on every scan" \
        "s/^\tioctl(fd, CDROM_LOCKDOOR, 0);$/\tif (!prev_ready) ioctl(fd, CDROM_LOCKDOOR, 0);/" \
        phys-unlock-once

    # A refused CDROMEJECT is the end of it: ENOSYS (a drive that misreports its
    # mechanism) and EBUSY (another handle) never reach the drive.
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "direct SCSI eject sent" \
        "s/^\t\t\t\teject_scsi(fd, dev);$/\t\t\t\t;/" \
        phys-eject-no-fallback

    # The fallback sends START instead of LoEj: the drive spins up and nothing opens.
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "last command is START STOP UNIT LoEj" \
        "s/0x1B, 0x02, why/0x1B, 0x01, why/" \
        phys-eject-not-loej

    # ---- dvd_cdda: the drive fd's lifecycle ------------------------------
    # The fd handed to dvd_cdda_open() is OURS from then on. Dropping it without
    # closing leaks one descriptor on /dev/srN per mount, and the kernel then
    # refuses CDROMEJECT with EBUSY: on the rig this read as "eject unmounts the
    # disc and returns to the idle logo, but the tray never opens". Nothing
    # exercised the fd lifecycle before 2026-09-22, which is why it shipped.
    red_case dvd_cdda.cpp dvd_cdda_test.cpp \
        "the fd was closed exactly once" \
        "s/^\tif (g_fd >= 0) close(g_fd);$/\t;/" \
        cdda-fd-leak

    # ---- dvd_remote: the Eject/Volume request protocol -------------------
    # Every one of these is a way the polled protocol degrades into "acts on a
    # level", which is what makes one press eject repeatedly.
    red_case dvd_remote.cpp dvd_remote_test.cpp \
        "first word: no eject" \
        "s/\t\thave_ref = 1; ref_eject = e; ref_volup = u; ref_voldn = d;/\t\thave_ref = 1;/" \
        remote-no-baseline

    red_case dvd_remote.cpp dvd_remote_test.cpp \
        "the other flip ejects too" \
        "s/\tif (e != ref_eject)/\tif (e \&\& !ref_eject)/" \
        remote-eject-level

    red_case dvd_remote.cpp dvd_remote_test.cpp \
        "three presses between polls -> three steps" \
        "s/\twhile (nu--) set_volume(VOL_CMD_UP);/\tif (nu) set_volume(VOL_CMD_UP);/" \
        remote-vol-one-step

    red_case dvd_remote.cpp dvd_remote_test.cpp \
        "and it is -1 (quieter)" \
        "s/#define VOL_CMD_DOWN  (-1)/#define VOL_CMD_DOWN  (+1)/" \
        remote-vol-both-up

    red_case dvd_remote.cpp dvd_remote_test.cpp \
        "a huge gap is capped" \
        "s/\tif (nu > VOL_MAX_PER_POLL) nu = VOL_MAX_PER_POLL;//" \
        remote-no-cap

    red_case dvd_remote.cpp dvd_remote_test.cpp \
        "no v3 bit: no eject" \
        "s/if (magic != DVD_TELEM_MAGIC || !AF_V3(w))/if (magic != DVD_TELEM_MAGIC)/" \
        remote-ignores-version

    # ⚠ single-line anchor: sed works line by line, so a pattern containing \n
    # matches NOTHING and red_case reports "the anchor moved". The two tabs pin
    # this to the EJECT gate rather than the volume one a line earlier.
    red_case dvd_remote.cpp dvd_remote_test.cpp \
        "launch busy: no eject" \
        "s/^\t\tif (!dvd_launch_ui_busy())$/\t\tif (1)/" \
        remote-launch-gate

    # The reported bug itself: nothing restores the transmitter, so the next core
    # inherits a non-PCM link and plays silently.
    red_case dvd_hdmi_audio.cpp dvd_hdmi_audio_test.cpp \
        "teardown did not write the PCM registers" \
        "s/\tif (!chip_nonpcm) return;/\treturn;/" teardown-noop

    # Teardown keyed on the ack instead of the chip. Correct everywhere EXCEPT the
    # 50 ms release window, where the ack is already down and the chip is not --
    # which is the whole reason chip_nonpcm exists as a separate flag.
    red_case dvd_hdmi_audio.cpp dvd_hdmi_audio_test.cpp \
        "chip after teardown in the window" \
        "s/\tif (!chip_nonpcm) return;/\tif (!acked) return;/" teardown-keyed-on-ack

    # Ignore the version flag: an idle v2 core reads as "not PCM" and the link is
    # claimed with nothing playing -- the shipped behaviour this fixes.
    red_case dvd_hdmi_audio.cpp dvd_hdmi_audio_test.cpp \
        "chip left in PCM" \
        "s/return core_fmt_v2 ? core_bs_session : !core_pcm_session;/return !core_pcm_session;/" \
        ignores-fmt-version

    # ...and the other way: assume every core reports bs_session, and a core built
    # before it can never engage at all.
    red_case dvd_hdmi_audio.cpp dvd_hdmi_audio_test.cpp \
        "acked (old core still engages)" \
        "s/core_fmt_v2      = (fmt >> 15) \& 1;/core_fmt_v2      = 1;/" assumes-fmt-version

    # Issue #201: the pre-fix rule -- one sink_ok for both codecs, never cfg[15].
    red_case dvd_hdmi_audio.cpp dvd_hdmi_audio_test.cpp \
        "no_dts: AC-3 only, auto" \
        "s/want = (f \& SINK_AC3) \&\& !(f \& SINK_DTS);/want = 0;/" nodts-never-set

    # cfg[15] on AC-3 alone: a sink that lists DTS too would lose its DTS bitstream.
    red_case dvd_hdmi_audio.cpp dvd_hdmi_audio_test.cpp \
        "no_dts: AC-3 + DTS, auto" \
        "s/want = (f \& SINK_AC3) \&\& !(f \& SINK_DTS);/want = (f \& SINK_AC3);/" nodts-ignores-dts-sad

    # Force mode must keep forcing both codecs (dvd_hdmi_bitstream=2).
    red_case dvd_hdmi_audio.cpp dvd_hdmi_audio_test.cpp \
        "no_dts: AC-3 only, force" \
        "s/if (declared \&\& is_dvd() \&\& mode == 0)/if (declared \&\& is_dvd())/" nodts-in-force-mode

    # Set but never pushed: the core keeps the old cfg word.
    red_case dvd_hdmi_audio.cpp dvd_hdmi_audio_test.cpp \
        "...and pushed to the core" \
        "s/\tuser_io_send_buttons(1);        \/\/ pushes cfg\[\], incl. bit 15, to the core//" nodts-not-pushed

    # ---- dvd_css: a plain .iso behind the read-ahead ---------------------------
    # The behaviour before this feature: no libdvdcss means the direct path, no ring.
    red_case dvd_css.cpp dvd_css_test.cpp \
        "\[30\] claimed" \
        "s/if (!load_library()) return open_plain_image(path, full, (uint64_t)st.st_size);/if (!load_library()) return 0;/" \
        iso-nolib-direct
    # ...and a decrypted rip with libdvdcss installed, the common case.
    red_case dvd_css.cpp dvd_css_test.cpp \
        "\[32\] claimed" \
        "/Plaintext image (decrypted rip/,/open_plain_image/ s/return open_plain_image(path, full, (uint64_t)st.st_size);/return 0;/" \
        iso-plaintext-direct
    # Claimed but unbuffered: it would play and buy nothing.
    red_case dvd_css.cpp dvd_css_test.cpp \
        "\[30\] ring running" \
        "/css_log(\"plain image/,/return 1;/ s/css_ra_start();//" \
        iso-plain-no-ring
    # The byte offset in 32 bits: every sector past 4 GiB reads from the wrong place.
    red_case dvd_css.cpp dvd_css_test.cpp \
        "\[31\] the right sector" \
        "s/const off64_t at = (off64_t)lba \* 2048;/const off64_t at = (off64_t)(lba * 2048u);/" \
        iso-plain-lba32
    # A partial last sector dropped instead of padded.
    red_case dvd_css.cpp dvd_css_test.cpp \
        "\[31\] a window past 4 GiB" \
        "s/if (eof \&\& (got % 2048))/if (0)/" \
        iso-plain-tail
    # The kernel's read-ahead left on: every jump on a share waits out a transfer it no
    # longer wants (rig: Dragon's Lair lates 252-368 -> 445-533 per run).
    red_case dvd_css.cpp dvd_css_test.cpp \
        "\[30\] kernel read-ahead off" \
        "/posix_fadvise(raw_fd, 0, 0, POSIX_FADV_RANDOM);/d" \
        iso-plain-kernel-ra
    # The file reader left behind: the next physical disc would pread its block device
    # instead of READ(10), which a drive refusing plain reads turns into a black screen.
    red_case dvd_css.cpp dvd_css_test.cpp \
        "\[31\] raw_rd is the drive's again" \
        "/^\traw_rd = raw_read10;   \/\/ a plain image/d" \
        iso-plain-rd-stale
    # A plain read error reported as success.
    red_case dvd_css.cpp dvd_css_test.cpp \
        "\[36\] pread error is -1" \
        "s/return got >= 2048 ? (int)(got \/ 2048) : -1;/return (int)(got \/ 2048);/" \
        iso-plain-err-zero

    # ---- dvd_css: where a title key is asked for -------------------------------
    # The shipped-until-now behaviour, restored exactly: re-key on ANY
    # discontinuity, at the read LBA. libdvdcss caches title keys by EXACT block,
    # so every chapter start misses and re-acquires -- a full crack on a drive with
    # no region, which is the reported multi-minute freeze.
    red_case dvd_css.cpp dvd_css_test.cpp \
        "title keys acquired over 17 chapter skips" \
        "s/^\t\tif ((int)g_vobs\[vi\]\.key != cur_key)$/\t\tif ((int)g_vobs[vi].key != cur_key || (int)lba != css_pos)/; s/key_ok  = (p_seek(css, (int)g_vobs\[vi\]\.key, DVDCSS_SEEK_KEY)/key_ok  = (p_seek(css, (int)lba, DVDCSS_SEEK_KEY)/" \
        css-rekey-every-seek

    # Key at the read position but only on a VOB change. Subtler, and it survives
    # the chapter-skip arm untouched -- the cost moves to every VOB crossing, where
    # the landing block is no more cached than a chapter start was.
    red_case dvd_css.cpp dvd_css_test.cpp \
        "title keys acquired crossing VOBs" \
        "s/key_ok  = (p_seek(css, (int)g_vobs\[vi\]\.key, DVDCSS_SEEK_KEY)/key_ok  = (p_seek(css, (int)lba, DVDCSS_SEEK_KEY)/" \
        css-key-at-read-lba

    # Stop latching the verdict. The failing read still falls back to a raw read,
    # but cur_vob advanced anyway, so the NEXT sequential read skips the block and
    # decrypts with a key that was never obtained -- garbage, not raw data.
    red_case dvd_css.cpp dvd_css_test.cpp \
        "decrypted reads after the key seek failed" \
        "/if (!key_ok) decrypt = 0;/d" \
        css-key-verdict-not-latched

    # CONTROL, and the one that matters most: every bug above is trivially "fixed"
    # by never asking for a key at all, which silently stops decrypting.
    red_case dvd_css.cpp dvd_css_test.cpp \
        "SEEK_KEY calls over three VOB crossings" \
        "s/key_ok  = (p_seek(css, (int)g_vobs\[vi\]\.key, DVDCSS_SEEK_KEY) >= 0);/key_ok  = 1;/" \
        css-never-keys

    # ---- dvd_css: the VOB table (issue #112) -----------------------------------
    # Expect strings start with "FAIL " so a passing "ok" line of the same check
    # cannot satisfy them.
    #
    # The shipped behaviour, restored: 64 entries, no alias collapsing. OZ's 91
    # entries overflow, VTS_20 is never registered, and its sectors are read raw --
    # the green garbage + CSS ENCRYPTED the maintainer reproduced on the rig.
    red_case dvd_css.cpp dvd_css_test.cpp \
        "FAIL VTS_20 sneak peeks resolve to a VOB" \
        "s/^#define MAX_VOBS 1024$/#define MAX_VOBS 64/; s/return;   \/\/ alias/;   \/\/ alias/" \
        css-vob-table-shipped

    # Aliases no longer collapsed. OZ still fits a 1024 table, so it plays -- but
    # all 91 entries take table slots. (The mount does not re-key each alias any
    # more: aliases share a key block, and crack_title_keys primes each block once.)
    red_case dvd_css.cpp dvd_css_test.cpp \
        "got 91, want 21" \
        "s/return;   \/\/ alias/;   \/\/ alias/" \
        css-no-alias-collapse

    # Collapsing kept, old cap: OZ fits (21), a spec-maximum disc does not.
    red_case dvd_css.cpp dvd_css_test.cpp \
        "got 64, want 991" \
        "s/^#define MAX_VOBS 1024$/#define MAX_VOBS 64/" \
        css-cap-64

    # The drop goes uncounted -- the silence that let #112 ship.
    red_case dvd_css.cpp dvd_css_test.cpp \
        "FAIL distinct extents counted as dropped" \
        "s/^\t\tg_vobs_dropped++;$//" \
        css-drop-silent

    # ---- dvd_css: a title set has ONE key; a zero key is seen in the data -------
    # Issue #122. The shipped behaviour: each VOB part keyed at its OWN start. On
    # "Hitch" with no drive region the crack there sees 2000 clean sectors and caches
    # a ZERO key. (The heal would paper over it, so the arm scores the SEEK_KEYs.)
    red_case dvd_css.cpp dvd_css_test.cpp \
        "FAIL \[15\] SEEK_KEY calls at a VTS_01_2..5 start" \
        "s/g_vobs\[i\]\.key = g_vobs\[p1\]\.start;/g_vobs[i].key = g_vobs[i].start;/" \
        css-key-per-part

    # Prime every extent rather than every distinct key block: more cracks at mount.
    red_case dvd_css.cpp dvd_css_test.cpp \
        "FAIL \[15\] SEEK_KEY calls priming Hitch" \
        "/if (!first_with_key(i)) continue;/d" \
        css-prime-every-extent

    # No heal: a zero key cached at part 1 itself plays scrambled for good.
    red_case dvd_css.cpp dvd_css_test.cpp \
        "FAIL \[16\] sectors reaching the core scrambled" \
        "s/if (!g_vobs\[vi\]\.heal_tried \&\& heal_key(/if (0 \&\& heal_key(/" \
        css-no-heal

    # No sibling candidate: Panda's uncrackable 169-sector VOB stays scrambled.
    red_case dvd_css.cpp dvd_css_test.cpp \
        "FAIL \[18\] sectors reaching the core scrambled" \
        "/if (sib >= 0) cand\[nc++\] = (uint32_t)sib;/d" \
        css-no-sibling-key

    # The heal is not remembered: a disc no key can decrypt re-cracks on EVERY
    # read, on the thread that feeds the core.
    red_case dvd_css.cpp dvd_css_test.cpp \
        "FAIL \[17\] heal attempts over 20 reads" \
        "/for (int i = 0; i < g_nvobs; i++) if (g_vobs\[i\].key == old) g_vobs\[i\].heal_tried = 1;/d" \
        css-heal-every-read

    # Look for still-scrambled sectors only on the DECRYPT path: a failed crack
    # (key_ok = 0, Panda) reads raw and is never noticed.
    red_case dvd_css.cpp dvd_css_test.cpp \
        "FAIL \[18\] sectors reaching the core scrambled" \
        "s/int j = first_scrambled((const uint8_t \*)buf, n);/int j = decrypt ? first_scrambled((const uint8_t *)buf, n) : -1;/" \
        css-scan-decrypt-only

    # Take a candidate key on trust: a menu VOB whose key differs decrypts to
    # noise with the scrambling bits CLEARED -- unmuted garbage.
    red_case dvd_css.cpp dvd_css_test.cpp \
        "FAIL \[18b\] sectors decrypted with a wrong key" \
        "s/return scr > 0 \&\& sc >= HEAL_MIN_SC;/return 1;/" \
        css-heal-unverified

    # ---- dvd_css: a raw read stops at the next VOB (issue #147) -----------------
    # The shipped behaviour: a read that starts in an IFO is read whole and raw, so
    # the read-ahead's burst carries the VOB's first packs to the core scrambled.
    # Expect string names [20b], the ring arm, so the field path itself must catch it
    # ([20] fails as well; a mutant caught only by the direct arm would leave [20b]
    # decorative).
    red_case dvd_css.cpp dvd_css_test.cpp \
        "FAIL \[20b\] sectors reaching the core scrambled" \
        "/if (lba + count > next_vob) count = next_vob - lba;/d" \
        css-raw-read-into-vob

    # ---- dvd_css: every window comes back full --------------------------------
    # The shipped behaviour: stop at the VOB clamp and return short. Main then caches
    # the whole window, so its tail serves the PREVIOUS window's sectors -- up to 7
    # stale sectors at every linear crossing of a 1 GB VOB part boundary.
    red_case dvd_css.cpp dvd_css_test.cpp \
        "FAIL stale sectors left in the window" \
        "s/^\t\tdone += (uint32_t)n;$/\t\tdone += (uint32_t)n; break;/" \
        css-short-window

    # An unreadable tail left as-is is the same stale-sector hole by another route.
    red_case dvd_css.cpp dvd_css_test.cpp \
        "FAIL unreadable tail is zero-filled" \
        "/memset(p + (size_t)done \* 2048, 0/d" \
        css-tail-not-zeroed

    # A failed FIRST sector reported as success: Main would cache a window of zeros
    # and never retry it.
    red_case dvd_css.cpp dvd_css_test.cpp \
        "FAIL window whose first sector is unreadable fails" \
        "/if (done == 0) return -1;/d" \
        css-head-failure-hidden

    # libdvdcss's plain O_RDONLY handle left inheritable: every core switch carries
    # one more into the next Main, and Eject then fails with EBUSY.
    red_case dvd_css.cpp dvd_css_test.cpp \
        "FAIL the library's fd is close-on-exec" \
        "s/fcntl(fd, F_SETFD, fl | FD_CLOEXEC) == 0) n++;/1) n++;/" \
        css-lib-fd-inherited

    # ---- dvd_css: an unreadable IFO sector is served from its .BUP (audit 8) ----
    # No mirror at all: the shipped behaviour, the window fails / zero-fills.
    red_case dvd_css.cpp dvd_css_test.cpp \
        "FAIL \[21\] window returned" \
        "s/if (n <= 0 \&\& pair_overlap(at, want))/if (0)/" \
        css-no-bup-mirror
    # The twin at the extent's START, not the same offset: [21] (offset 0) cannot
    # tell, [22] must.
    red_case dvd_css.cpp dvd_css_test.cpp \
        "FAIL \[22\] slot 3 served from BUP+3" \
        "s/{ \*twin = g_ifo\[i\].bup + (lba - g_ifo\[i\].ifo); \*in_bup = 0; return i; }/{ *twin = g_ifo[i].bup; *in_bup = 0; return i; }/" \
        css-mirror-offset
    # Not remembered: every window sends the drive back to the bad sector.
    red_case dvd_css.cpp dvd_css_test.cpp \
        "FAIL \[23\] drive commands that reached the bad sector" \
        "s/\t\t\tmir_add(lba, 0);/\t\t\t;/" \
        css-mirror-not-sticky
    # IFO -> BUP only: a bad BUP sector (after the fabric switched to the BUP) is a hole.
    red_case dvd_css.cpp dvd_css_test.cpp \
        "FAIL \[24\] slot 5 served from IFO+5" \
        "s/if (lba >= g_ifo\[i\].bup \&\& lba < g_ifo\[i\].bup + g_ifo\[i\].bup_nsec)/if (0)/" \
        css-mirror-ifo-only
    # A sector dead on both sides not remembered: the fabric's IFO -> BUP -> IFO
    # header-gate sequence would put the drive through each bad copy again.
    red_case dvd_css.cpp dvd_css_test.cpp \
        "FAIL \[25b\] drive commands that reached a bad sector" \
        "s/mir_add(lba, 1);/;/g; s/mir_add(twin, 1);/;/" \
        css-dead-not-remembered
    # The both-unreadable case left silent.
    red_case dvd_css.cpp dvd_css_test.cpp \
        "FAIL \[25\] the both-unreadable line logged" \
        "/g_ifo\[slot\].logged |= 2;/d" \
        css-dead-not-logged
    # A pair whose lengths differ trusted anyway: the offset arithmetic is wrong.
    red_case dvd_css.cpp dvd_css_test.cpp \
        "FAIL \[26\] VTS_01 pair rejected" \
        "s/if (g_ifo\[i\].ifo_nsec != g_ifo\[i\].bup_nsec || !g_ifo\[i\].ifo_nsec)/if (!g_ifo[i].ifo_nsec)/" \
        css-mirror-len-unchecked
    # Every failed window walked sector by sector, VOBs included.
    red_case dvd_css.cpp dvd_css_test.cpp \
        "FAIL \[27\] window over a bad VOB sector fails" \
        "s/if (n <= 0 \&\& pair_overlap(at, want))/if (n <= 0)/" \
        css-mirror-walks-vobs
    # The table sized to what is common, not to the spec's 99 title sets.
    red_case dvd_css.cpp dvd_css_test.cpp \
        "FAIL \[28\] pairs registered" \
        "s/#define MAX_IFO_SETS 100/#define MAX_IFO_SETS 64/" \
        css-ifo-pairs-64
    # The raw drive's read sent through libdvdcss, which is not there.
    red_case dvd_css.cpp dvd_css_test.cpp \
        "FAIL \[29\] window returned" \
        "/if (raw_fd >= 0) return raw_rd(raw_fd, lba, buf, (int)count);/d" \
        css-raw-via-dvdcss

    # ---- dvd_readahead: the RAM ring between the disc and the core ---------------
    # The drive probe issued while the worker is mid-read: it queues behind that
    # read in the drive and blocks the poll thread, i.e. the ring's own consumer.
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "FAIL \[13\] drive probes while a read is in flight" \
        "/if (mounted \&\& dvd_ra_source_busy()) return;/d" \
        phys-probes-busy-drive

    # The skip spends the scan slot: a failing drive's short idle gaps are never
    # caught, and a drive-button eject goes unnoticed while the ring plays on.
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "FAIL \[14\] probes in the second the worker went idle" \
        "s/^\tif (now - last_scan < period) return;$/\tif (now - last_scan < period) return;\n\tlast_scan = now;/" \
        phys-skip-spends-slot

    # A burst in flight when the core seeks completes for the OLD position; kept, it
    # is stored and counted under the new one -- the landing is someone else's data.
    red_case dvd_readahead.cpp dvd_readahead_test.cpp \
        "FAIL landing sectors that are not what they claim" \
        "s/if (stop_req || g != gen) continue;   \/\/ retargeted/if (stop_req) continue;   \/\/ retargeted/" \
        ra-keeps-stale-burst

    # A window whose head is in the ring but whose tail is not, served as whole:
    # the stale-sector defect dvd_css_read was just fixed for, one layer up.
    red_case dvd_readahead.cpp dvd_readahead_test.cpp \
        "FAIL a window reaching past the fill" \
        "s/if (lba >= base \&\& end <= base + fill) return 1;/if (lba >= base \&\& lba < base + fill) return 1;/" \
        ra-serves-partial

    # The consumer never frees room: the worker parks once the ring is full and
    # playback waits at every ring-length (a request past a full ring frees room, so
    # since the deadlock fix it is a stall each time around, not a dead stop).
    red_case dvd_readahead.cpp dvd_readahead_test.cpp \
        "FAIL windows the core had to wait for" \
        "/^\tadvance(end);$/d" \
        ra-no-advance

    # An unreadable sector left holding whatever the burst buffer held before.
    red_case dvd_readahead.cpp dvd_readahead_test.cpp \
        "FAIL the unreadable sector is zeros" \
        "/memset(tmp, 0, 2048);/d" \
        ra-hole-not-zeroed

    # A failed burst retried a sector at a time but stored at the burst's LENGTH:
    # the good sectors around a bad one come back as leftovers.
    red_case dvd_readahead.cpp dvd_readahead_test.cpp \
        "FAIL its neighbours are intact" \
        "/^\t\t\tn = 1;$/d" \
        ra-retry-keeps-burst-len

    # Every wait reported, warm-up included: the mount's own reads fill the log
    # with "ring ran dry" lines that are not stalls.
    red_case dvd_readahead.cpp dvd_readahead_test.cpp \
        "FAIL cold-start waits logged as a dry ring" \
        "s/if (!wait_seek \&\& served >= RA_STEADY \&\& ms/if (!wait_seek \&\& ms/" \
        ra-logs-warmup

    # Failed reads retried back to back: an open tray keeps the drive busy and the
    # probe that notices the eject never gets in.
    red_case dvd_readahead.cpp dvd_readahead_test.cpp \
        "FAIL drive idle within 300 ms of the tray opening" \
        "/usleep(RA_FAIL_PAUSE_MS \* 1000);/d" \
        ra-retry-without-gap

    # Main's own window ignored: every buffer hit would wait on the ring.
    red_case dvd_readahead.cpp dvd_readahead_test.cpp \
        "FAIL Main's own window is a hit" \
        "/return 1;                          \/\/ Main's own window has it/d" \
        ra-ignores-main-window

    # The worker left on the poll thread's core: it waits for a turn after every read.
    red_case dvd_readahead.cpp dvd_readahead_test.cpp \
        "FAIL the worker's reads are on CPU 0 only" \
        "s/^\tCPU_SET(0, \&set);/\tCPU_SET(1, \&set);/" \
        ra-worker-on-poll-core
    # A jump to just past a full ring's head: nothing frees room, so it never finishes.
    red_case dvd_readahead.cpp dvd_readahead_test.cpp \
        "FAIL a window starting past the head" \
        "s/^\t\tadvance(lba);$/\t\t;/" \
        ra-full-ring-deadlock

    # ---- the support bundle's argv (issue #81) ---------------------------------
    # The shipped-until-#81 behaviour: no NAV-pack capture at all, so a highlight
    # bug's bundle carried no button data and nothing said so.
    red_case dvd_report.cpp dvd_report_test.cpp \
        "--nav-window is missing" \
        "/argv\[i++\] = \"--nav-window\"/d" no-nav-window

    # Pass the window unconditionally: with no playhead the tool gets a base of 0
    # and captures the NAV packs at the START of the disc -- confidently wrong data
    # instead of none, which is worse than the bug being fixed.
    red_case dvd_report.cpp dvd_report_test.cpp \
        "--nav-window must NOT be passed" \
        "s/if (lba \&\& want_window){/if (want_window)       {/" window-without-playhead

    # Reach for the expensive capture instead. Correct data, wrong cost: minutes of
    # seeking on the optical disc the core is streaming from -- and it still cannot
    # see an in-title menu's buttons, which is the whole point of the window.
    red_case dvd_report.cpp dvd_report_test.cpp \
        "--nav-packs must NOT be passed" \
        "s/argv\[i++\] = \"--nav-window\";   argv\[i++\] = nav_window_for(src);/argv[i++] = \"--nav-packs\";/" \
        expensive-capture

    # Forget the terminator. execvp reads past the end of the array.
    red_case dvd_report.cpp dvd_report_test.cpp \
        "not NUL-terminated" \
        "s/^\targv\[i\] = 0;$/\t\/\* argv[i] = 0; \*\//" no-terminator

    # Ignore what the installed script actually accepts. MEASURED on the rig: an
    # older dvd_report.py exits on the unknown flag and writes NO bundle at all.
    red_case dvd_report.cpp dvd_report_test.cpp \
        "--nav-window must NOT be passed" \
        "s/if (lba \&\& want_window){/if (lba)                {/" ignores-script-version

    # Drop the chunk overlap: the probe then misses a token that straddles an 8 KB
    # read boundary and silently reports "this script is too old", losing the
    # capture on a tool that supports it perfectly well.
    red_case dvd_report.cpp dvd_report_test.cpp \
        "straddling a read boundary" \
        "s/keep = (tlen > 1) ? (tlen - 1) : 0;/keep = 0;/" probe-no-overlap

    # One cap for both media. MEASURED on the rig: 2048 sectors of a real DVD, read
    # while the core streamed it, took 15.7-29.1 s -- the wait this cap exists to
    # bound. An image pays ~0.5 s for the same thing.
    red_case dvd_report.cpp dvd_report_test.cpp \
        "--nav-window = \"2048\" (want \"512\")" \
        "s/if (src \&\& !stat(src, \&st) \&\& S_ISBLK(st.st_mode)) return NAV_WINDOW_OPTICAL;//" \
        one-cap-both-media

    # ...and the inverse: treat an IMAGE as optical and every PC-route bundle loses
    # three quarters of its window for no reason.
    red_case dvd_report.cpp dvd_report_test.cpp \
        "--nav-window = \"512\" (want \"2048\")" \
        "s/return NAV_WINDOW_IMAGE;/return NAV_WINDOW_OPTICAL;/" everything-optical

    # ---- physical VCD/SVCD: probe, track selection, byte assembly ------------
    # Loosen the marker match to "any directory" -- a plain DVD-Video disc
    # (whose root holds VIDEO_TS, a directory too) would then read as VCD/SVCD.
    red_case dvd_vcd_detect.cpp dvd_vcd_test.cpp \
        "DVD-Video root has neither marker" \
        "s/name_is(sec + off + 33, nlen, \"MPEG2\")/1/" \
        vcd-marker-too-loose

    # Stop checking the CDROM_DATA_TRACK bit -- an audio (CD-DA) track would
    # be picked over the real data track whenever it happens to come first.
    red_case dvd_vcd.cpp dvd_vcd_test.cpp \
        "finds a non-first data track" \
        "s/if (e.cdte_ctrl & CDROM_DATA_TRACK)/if (1)/" \
        vcd-any-track-is-data

    # Stop the span at the very NEXT track regardless of its type -- the
    # bug a real burned test disc found: a VCD/SVCD conventionally splits
    # its ISO9660 filesystem into a short first data track and puts the
    # actual MPEG payload in the data track(s) that follow, so stopping at
    # "the next track" unconditionally mounts only the filesystem stub as
    # "the movie" and nothing ever decodes.
    red_case dvd_vcd.cpp dvd_vcd_test.cpp \
        "not track 2's start" \
        "s/if (!(e.cdte_ctrl & CDROM_DATA_TRACK)) { have_end = 1; break; }/{ have_end = 1; break; }/" \
        vcd-span-stops-at-next-track

    # The inverse defect: never stop the span at all, running straight
    # through a trailing CD-DA track into the leadout on a hybrid disc.
    red_case dvd_vcd.cpp dvd_vcd_test.cpp \
        "stops at the CD-DA track" \
        "s/if (!(e.cdte_ctrl & CDROM_DATA_TRACK)) { have_end = 1; break; }//" \
        vcd-span-ignores-cdda-track

    # Drop the burst cap: a large sd_* request would ask READ CD for more
    # frames than g_scratch (sized to VCD_BURST_MAX) can hold.
    red_case dvd_vcd.cpp dvd_vcd_test.cpp \
        "bursts never exceed the cap" \
        "s/if (frames > VCD_BURST_MAX) frames = VCD_BURST_MAX;//" \
        vcd-burst-uncapped

    # Clamp the past-EOF tail but stop zero-filling it -- the core would read
    # whatever was already in the HPS transfer buffer as if it were disc data.
    red_case dvd_vcd.cpp dvd_vcd_test.cpp \
        "the byte just past EOF is zero-filled" \
        "s/memset(out, 0, (size_t)(b1 - b0)); //" \
        vcd-eof-not-zeroed

    # Blank frames (VCD_BLANK_*, docs/vcd_svcd.md §3b "A drive that reads zeros"):
    # the drive's GOOD-status all-zero payloads, served as read, starved the decoder.
    red_case dvd_vcd.cpp dvd_vcd_test.cpp \
        "FAIL \[14b\] a frame blank once" \
        's/^\t\t\theal_blank_frames(g_trk.lba + frame, frames, g_scratch, \&h);$//' \
        vcd-blank-unhealed
    # re-read the blank frame itself: the drive's "a read STARTING here is blank" mode
    # never heals (LBA 16 on the rig)
    red_case dvd_vcd.cpp dvd_vcd_test.cpp \
        "FAIL \[14d\] blank when a read STARTS" \
        's/int at = lba + i > 0 ? lba + i - 1 : 0;/int at = lba + i;/' \
        vcd-blank-no-lead
    # no per-call budget: a really blank stretch costs 4 paused re-reads per frame
    red_case dvd_vcd.cpp dvd_vcd_test.cpp \
        "FAIL \[14f\] ...within the per-call budget" \
        's/ \&\& h->budget > 0)/)/' \
        vcd-blank-unbounded
    # give up after the first re-read: the rig's blank stretches outlast one
    red_case dvd_vcd.cpp dvd_vcd_test.cpp \
        "FAIL \[14c\] blank three times" \
        's/^#define VCD_BLANK_TRIES     3 /#define VCD_BLANK_TRIES     1 /' \
        vcd-blank-one-try
    # never respin: the rig's stuck drive stays blank however often it is re-read
    red_case dvd_vcd.cpp dvd_vcd_test.cpp \
        "FAIL \[14i\] a stuck drive" \
        's/^\t\t\tif (t == 1) respun = may_respin(h);$//' \
        vcd-blank-no-respin
    # a respin that did not help repeated every call: ~3 s per window on a disc
    # that really is blank somewhere
    red_case dvd_vcd.cpp dvd_vcd_test.cpp \
        "FAIL \[14j\] a respin that did not help" \
        's/^\t\tif (respun \&\& !healed \&\& !own) g_respin_off = VCD_RESPIN_OFF;$//' \
        vcd-respin-repeated
    # blank on the disc itself (VCD_WITNESS): a White Book VCD's empty first sectors.
    # Never ask the witness: every healthy VCD is respun and waited on
    red_case dvd_vcd.cpp dvd_vcd_test.cpp \
        "FAIL \[19d\] never a respin" \
        's/^\t\t\tif (t \&\& (own = healthy(h))) break;$//' \
        vcd-own-blank-respun
    red_case dvd_vcd.cpp dvd_vcd_test.cpp \
        "FAIL \[19a\] ...after one re-read" \
        's/^\t\tif (frame_blank(p) \&\& healthy(h)) break;  .*$//' \
        vcd-own-blank-first-waits
    # a run that ends with its call: the whole check again every window
    red_case dvd_vcd.cpp dvd_vcd_test.cpp \
        "FAIL \[19b\] ...with no re-read" \
        's/(h->well || vcd_ms() - g_run_ms < VCD_RUN_MS)/h->well/' \
        vcd-own-blank-run-per-call
    # the frame two windows share judged afresh by the second
    red_case dvd_vcd.cpp dvd_vcd_test.cpp \
        "FAIL \[19b\] ...with no re-read" \
        's/ || lba + i == g_run_next - 1)/)/' \
        vcd-own-blank-run-shared
    # a run that never ends: the drive may have stuck meanwhile
    red_case dvd_vcd.cpp dvd_vcd_test.cpp \
        "FAIL \[19c\] ...is asked again" \
        's/^\t\t    (h->well || vcd_ms() - g_run_ms < VCD_RUN_MS))$/\t\t    1)/' \
        vcd-own-blank-run-for-ever
    # a blank witness taken for a healthy drive: the stuck drive is served as it is
    red_case dvd_vcd.cpp dvd_vcd_test.cpp \
        "FAIL \[14i\] a stuck drive" \
        's/h->well = frame_synced(p) \&\& !frame_blank(p);/h->well = frame_synced(p);/' \
        vcd-witness-blank-ok
    red_case dvd_vcd.cpp dvd_vcd_test.cpp \
        "FAIL \[19e\] ...which counts as help" \
        's/ \&\& !own) g_respin_off/) g_respin_off/' \
        vcd-own-blank-respin-off
    # the probe's stuck-drive cure, label and first frame
    red_case dvd_vcd_detect.cpp dvd_cdi_test.cpp \
        "FAIL \[12\] stuck from the start" \
        's/^\t\/\/ Still blank: the drive.s stuck mode (see cdi_respin), cured by a respin.$/\treturn -1;/' \
        cdi-label-no-respin
    red_case dvd_vcd_detect.cpp dvd_cdi_test.cpp \
        "FAIL \[12b\] stuck by the samples" \
        's/^\t\tcdi_respin(fd);$/\t\t;/' \
        cdi-first-no-respin
    # "blank" judged on the whole frame: the sync is never zero, nothing is re-read
    red_case dvd_vcd.cpp dvd_vcd_test.cpp \
        "FAIL \[14b\] a frame blank once" \
        's/for (int i = 16; i < DVD_VCD_RAW; i++)/for (int i = 0; i < DVD_VCD_RAW; i++)/' \
        vcd-blank-whole-frame
    # a REFUSED (zero-filled, no sync) frame taken for blank: each refusal draws 4
    # more refused re-reads (HW 2026-12-13: a 28 s wait in udev's storm)
    red_case dvd_vcd.cpp dvd_vcd_test.cpp \
        "FAIL \[14g\] ...and not re-read" \
        's/^\tif (!frame_synced(p)) return 0;$//' \
        vcd-blank-refused-reread
    # keep re-reading after the drive starts refusing
    red_case dvd_vcd.cpp dvd_vcd_test.cpp \
        "FAIL \[14h\] ...one re-read, then no more" \
        's/^\t\t\tif (!frame_synced(q)) { h->budget = 0; break; }$//' \
        vcd-blank-refused-continues
    # the span's first frame served refused: the core takes the disc for a flat
    # file and never plays it
    red_case dvd_vcd.cpp dvd_vcd_test.cpp \
        "FAIL \[15a\] first frame refused 3 times" \
        's/^\t\t\tif (frame == 0) first_frame_guard(g_scratch, \&h);$//' \
        vcd-first-unguarded
    red_case dvd_vcd.cpp dvd_vcd_test.cpp \
        "FAIL \[15b\] ...after exactly 10 re-reads" \
        's/^#define VCD_FIRST_TRIES    10$/#define VCD_FIRST_TRIES    3/' \
        vcd-first-tries

    # dvd_phys.cpp's dispatch: mount every recognized disc via the DVD-Video
    # sentinel. A VCD/SVCD would then take the CSS-decrypt path (which
    # dvd_css_open() would fail on a disc with no VIDEO_TS) instead of the
    # raw VCD/SVCD source.
    # ⚠ The anchor is the THREE-WAY pick (`is_vcd ? VCD : DVD`), not the old
    # two-way `is_dvd_video ? DVD : VCD`: an audio CD shares the DVD-Video
    # sentinel, so the expression had to be rewritten around is_vcd when the
    # CD-DA probe landed. The harness caught the stale anchor as "mutation
    # matched nothing", which is exactly what that guard is for.
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "want the VCD sentinel" \
        "s/is_vcd ? DVD_PHYS_VCD_SENTINEL : DVD_PHYS_SENTINEL/DVD_PHYS_SENTINEL/" \
        phys-vcd-wrong-sentinel

    # ---- dvd_cue: .cue sheets (audio CD + Video CD images) ----------------
    # Each expect is anchored on "FAIL" so it matches the arm that FAILED, not
    # the same label printed on an "ok" line.
    red_case dvd_cue.cpp dvd_cue_test.cpp \
        "FAIL .*track 2 starts at ITS INDEX 01" \
        "s/if (!p->pregap \&\& p->owner != last_owner)/if (p->owner != last_owner)/" \
        cue-index00-is-the-start
    red_case dvd_cue.cpp dvd_cue_test.cpp \
        "FAIL .*INDEX 00 = 00:26:50" \
        "s/(m \* 60 + sec) \* 75 + f/(m * 60 + sec) * 60 + f/" \
        cue-msf-60-frames
    # Sector sizes differ between the tracks of one file (MODE1/2048 then AUDIO);
    # byte positions must be carried forward, not computed as sector*size.
    red_case dvd_cue.cpp dvd_cue_test.cpp \
        "FAIL .*audio byte offset carries" \
        "s/uint64_t byte = w->cur_byte\[f\] + (uint64_t)(a - w->cur_sec\[f\]) \* t->ssize;/uint64_t byte = (uint64_t)a * t->ssize;/" \
        cue-byte-carry-lost
    red_case dvd_cue.cpp dvd_cue_test.cpp \
        "FAIL .*span = both data tracks" \
        "s/serve = p->owner < span_end \&\& /serve = /" \
        cue-vcd-span-takes-audio
    red_case dvd_cue.cpp dvd_cue_test.cpp \
        "FAIL .*served sectors = 5000 - track 1 pregap" \
        "s/ \&\& !(p->owner == first_audio \&\& p->pregap)//" \
        cue-first-pregap-served
    red_case dvd_cue.cpp dvd_cue_test.cpp \
        "FAIL .*MOTOROLA audio is byte-swapped" \
        "s/if (cue_swap\[e->file\] \&\& cue_lay.kind == DVD_CUE_AUDIO)/if (0)/" \
        cue-motorola-not-swapped
    red_case dvd_cue.cpp dvd_cue_test.cpp \
        "FAIL .*starts with the CD sync pattern" \
        "s/dvd_cue_raw_prefix(dst + (size_t)i \* 2352, vlba + i);/;/" \
        cue-2336-no-prefix
    red_case dvd_cue.cpp dvd_cue_test.cpp \
        "FAIL .*CDI/2352 mounts as a Video CD" \
        's|{ "CDI/2352",   DVD_CUE_TT_MODE2, 2352 },|{ "CDI/2352",   DVD_CUE_TT_OTHER, 2352 },|' \
        cue-cdi-not-served
    red_case dvd_cue.cpp dvd_cue_test.cpp \
        "FAIL .*chunk.*padded LIST" \
        "s/pos += 8 + (uint64_t)sz + (sz \& 1);/pos += 8 + (uint64_t)sz;/" \
        cue-wave-chunk-unpadded
    red_case dvd_cue.cpp dvd_cue_test.cpp \
        "FAIL .6a. mounts" \
        "s/if (!strcasecmp(de->d_name, base))/if (!strcmp(de->d_name, base))/" \
        cue-case-sensitive-names
    # issue #48: a notice raised during an MGL launch freezes the launch.
    red_case dvd_cue.cpp dvd_cue_test.cpp \
        "FAIL .*raises NO notice" \
        "s/if (!dvd_launch_ui_busy())/if (1)/" \
        cue-notice-during-mgl
    # The core wipes the track table on every mount, so an image mount's table
    # must go out on the poll AFTER it -- once.
    red_case dvd_cdda.cpp dvd_cue_test.cpp \
        "FAIL .*table uploaded after the mount" \
        "s/if (g_toc_pending \&\& g_open) dvd_cdda_toc_upload();/;/" \
        cdda-image-table-never-sent
    red_case dvd_cdda.cpp dvd_cue_test.cpp \
        "FAIL .*not again on the next poll" \
        "/user_io_set_download(0);/{n;s/g_toc_pending = 0;//}" \
        cdda-image-table-every-poll

    # ---- IR / media-key remap ------------------------------------------------
    # Every failure here is SILENT: a wrong target still produces a keypress that
    # still does something, so the only thing that catches it is an assertion
    # naming the button the key must reach.

    # The marquee fix, removed. ev2ps2[KEY_PAUSE] is 0xE1 -- the multi-byte PS/2
    # Pause sequence kbd_map.sv never binds -- so without this row the most
    # obvious button on the remote is inert.
    red_case dvd_ir.cpp dvd_ir_test.cpp \
        "KEY_PAUSE -> KEY_SPACE (B1)" \
        "/^[[:space:]]*{ KEY_PAUSE,/d" ir-pause-dropped

    # Cover only the two spellings a Media Center handset sends and drop the HID
    # consumer-page ones -- which is what a Flirc and every RF media remote use.
    red_case dvd_ir.cpp dvd_ir_test.cpp \
        "KEY_PLAYCD -> B1" \
        "/^[[:space:]]*{ KEY_PLAYCD,/d" ir-playcd-dropped

    # Stop goes up a menu level instead of stopping. This is the shape the CEC
    # mapping actually shipped with (hdmi_cec.cpp sent STOP to KEY_ESC), so it is
    # a mistake with precedent rather than an invented one.
    red_case dvd_ir.cpp dvd_ir_test.cpp \
        "KEY_STOP -> KEY_Q (B14)" \
        "s/{ KEY_STOP, *KEY_Q,/{ KEY_STOP, KEY_ESC,/" ir-stop-is-return

    # Fast-forward rewinds.
    red_case dvd_ir.cpp dvd_ir_test.cpp \
        "KEY_FASTFORWARD -> KEY_TAB (B10)" \
        "s/{ KEY_FASTFORWARD, *KEY_TAB,/{ KEY_FASTFORWARD, KEY_BACKSPACE,/" ir-ff-is-rew

    # Use the OSD meaning in both contexts: Back then CANCELS during playback
    # instead of going up a disc level.
    red_case dvd_ir.cpp dvd_ir_test.cpp \
        "KEY_EXIT -> KEY_B (B13)" \
        "s/{ KEY_EXIT, *KEY_B,/{ KEY_EXIT, KEY_ESC,/" ir-exit-always-esc

    # Ignore the OSD column entirely. ★ Only ONE arm can see this: every other
    # two-column row has the same key in both (OK, Start, the digits), so the
    # Back-in-OSD assertion is the whole gate for the feature.
    red_case dvd_ir.cpp dvd_ir_test.cpp \
        "KEY_EXIT -> KEY_ESC in OSD" \
        "s/uint16_t to = osd_open ? ir_tbl\[i\].to_osd : ir_tbl\[i\].to_play;/uint16_t to = ir_tbl[i].to_play;/" \
        ir-no-osd-column

    # Shift the numeric pad by one. KEY_0 is 11 and KEY_1..9 are 2..10, so the
    # digits are NOT contiguous -- exactly the shape a careless edit survives,
    # and it silently picks the wrong disc-menu button for the rest of time.
    red_case dvd_ir.cpp dvd_ir_test.cpp \
        "KEY_NUMERIC_0 -> digit 0" \
        "s/{ KEY_NUMERIC_0, *KEY_0, *KEY_0,/{ KEY_NUMERIC_0, KEY_1, KEY_1,/" ir-digits-off-by-one

    # Claim the volume keys. Main already drives the framework's ONE attenuator
    # (sys_top vol_att: I2S, the analog DAC and S/PDIF together), so a second
    # route desyncs from the OSD bar and cannot touch passthrough at all.
    red_case dvd_ir.cpp dvd_ir_test.cpp \
        "KEY_VOLUMEUP untouched" \
        "s/{ KEY_PLAY, *KEY_SPACE, *0, *\"B1 Pause\" },/&\n\t{ KEY_VOLUMEUP, KEY_EQUAL, 0, \"B20 Vol Up\" },/" \
        ir-steals-volume

    # Claim the OSD toggle -- on many remotes the only route into the MiSTer menu.
    red_case dvd_ir.cpp dvd_ir_test.cpp \
        "KEY_MENU untouched" \
        "s/{ KEY_DVD, *KEY_M, *0, *\"B5 Menu\" },/&\n\t{ KEY_MENU, KEY_M, 0, \"B5 Menu\" },/" \
        ir-steals-osd

    # Claim Delete, which input.cpp folds into the ctrl-alt-del reset combo.
    red_case dvd_ir.cpp dvd_ir_test.cpp \
        "KEY_DELETE untouched" \
        "s/{ KEY_INFO, *KEY_D, *0, *\"B9 Display\" },/&\n\t{ KEY_DELETE, KEY_D, 0, \"B9 Display\" },/" \
        ir-steals-delete

    # Point a row at a key that is itself a source. Nothing chains at runtime (the
    # lookup is one pass), but the table now depends on row ORDER for its meaning,
    # which is the property the sweep exists to forbid.
    red_case dvd_ir.cpp dvd_ir_test.cpp \
        "rows whose target is also a source" \
        "s/{ KEY_MEDIA_TOP_MENU, *KEY_T,/{ KEY_MEDIA_TOP_MENU, KEY_TITLE,/" ir-chains

    # A second row for a key that already has one. First match wins, so the new
    # row is dead code that LOOKS live -- no behaviour arm can see it.
    red_case dvd_ir.cpp dvd_ir_test.cpp \
        "duplicate source rows" \
        "s/{ KEY_STOPCD, *KEY_Q, *0, *\"B14 Stop\" },/&\n\t{ KEY_STOP, KEY_ESC, 0, \"B13 Return\" },/" \
        ir-duplicate-source

    # Blank a why string. Behaviour is unchanged, so only the emptiness sweep can
    # catch it -- and tools/check_ir_remap.py goes vacuous for that row without it.
    red_case dvd_ir.cpp dvd_ir_test.cpp \
        "rows with no why string" \
        "s/{ KEY_ANGLE, *KEY_G, *0, *\"B6 Angle\" },/{ KEY_ANGLE, KEY_G, 0, \"\" },/" ir-blank-why

    # Ignore the ini kill switch, so a user who hit a conflict cannot turn it off.
    red_case dvd_ir.cpp dvd_ir_test.cpp \
        "DVD_IR_REMAP=0 -> inactive" \
        "s/if (cfg.dvd_ir_remap == 0) return 0;/if (0) return 0;/" ir-ignores-ini

    # Remap on every core rather than only this one.
    red_case dvd_ir.cpp dvd_ir_test.cpp \
        "non-DVD core, mode 1 -> inactive" \
        "s/return is_dvd() ? 1 : 0;/return 1;/" ir-ignores-core

    # Drop one of decision D3's four homeless functions. Chapter Menu is then
    # unreachable from the remote, on a handset that has no colour keys to fall
    # back to.
    red_case dvd_ir.cpp dvd_ir_test.cpp \
        "KEY_EPG -> KEY_F5 (B16 Chapter Menu)" \
        "/^[[:space:]]*{ KEY_EPG,/d" ir-guide-lost

    # Shuffle the colour keys off the CEC convention the manual already documents.
    red_case dvd_ir.cpp dvd_ir_test.cpp \
        "KEY_RED -> KEY_F2 (B12 Title)" \
        "s/{ KEY_RED, *KEY_F2,/{ KEY_RED, KEY_F1,/" ir-colour-wrong

    # ---- dvd_ctl: the nav event FIFO drain (0x7C, dvd/nav_trace.sv) -------
    # An absent core re-probed on every sample: dead SPI traffic on the poll
    # thread for the life of the arm, and a fresh "absent" line each time.
    red_case dvd_ctl.cpp dvd_ctl_test.cpp \
        "absent probed once, then never again" \
        "s/^\t\tnt_state = -1;$/\t\tnt_state = 0;/" ctl-nt-absent-reprobed

    # Losses folded away: an overflow leaves a gap nobody can see.
    red_case dvd_ctl.cpp dvd_ctl_test.cpp \
        "ovf 5 -> 8: 3 dropped" \
        "s/^\tif (d_ovf || d_mrg)$/\tif (0)/" ctl-nt-loss-silent

    # The 16-bit free stamp taken without its wrap: 23 s into a run every event
    # lands an hour away.
    red_case dvd_ctl.cpp dvd_ctl_test.cpp \
        "free = 0x2FFF0 << 5, not a wrap away" \
        "s/unsigned ago32 = (uint16_t)(now32 - x\[4\]);/unsigned ago32 = now32 - x[4];/" ctl-nt-no-unwrap

    # The per-drain cap off by one: the 64th entry of a full reply is never read
    # and its 5 words are left on the bus.
    red_case dvd_ctl.cpp dvd_ctl_test.cpp \
        "reads exactly 64 entries" \
        "s/? DVD_NAVTRACE_MAXN : h\[1\];/? DVD_NAVTRACE_MAXN - 1 : h[1];/" ctl-nt-cap-short

    # ---- dvd_ctl + dvd_vmsnap: the VM state snapshot (0x7D, dvd/vm_snap.sv) ----
    # The request without its control word: the core is asked nothing, and every
    # vmsnap ends in a timeout.
    red_case dvd_vmsnap.cpp dvd_ctl_test.cpp \
        "FAIL control word 1" \
        "s/uint16_t cur = spi_w(1);/uint16_t cur = spi_w(0);/" ctl-vs-no-request
    # A busy buffer read: words the core is still writing, handed out as a snapshot.
    red_case dvd_vmsnap.cpp dvd_ctl_test.cpp \
        "FAIL busy: only the 19 header words" \
        "s/int ready = h\[0\] == DVD_VMSNAP_MAGIC \&\& !busy \&\&/int ready = h[0] == DVD_VMSNAP_MAGIC \&\&/" ctl-vs-busy-read
    # (ctl-vs-cap-short retired 2026-10-30: word 2's len is 7 bits since the 8-slot
    # layout, so no reply can claim more than 127 words and the 128-word cap cannot
    # trigger; capping at 127 is an equivalent mutation no test can tell apart. The
    # cap stays in dvd_vmsnap.cpp as a guard; [10] checks the largest claim reads whole.)
    # No timeout: a VM that never comes to rest leaves the host waiting forever.
    red_case dvd_ctl.cpp dvd_ctl_test.cpp \
        "FAIL times out at 3 s" \
        "s/if (now - vs_t0 > DVD_VMSNAP_TIMEOUT)/if (0)/" ctl-vs-no-timeout
    # vmload without its checksum: every load refused by the core.
    red_case dvd_vmsnap.cpp dvd_ctl_test.cpp \
        "FAIL the checksum is the 16-bit sum" \
        "s/^\tspi_w(sum);$/\tspi_w(0);/" ctl-vl-no-sum
    # a pending verdict taken as the result: the host reports before the VM has restored.
    red_case dvd_ctl.cpp dvd_ctl_test.cpp \
        "FAIL pending: still waiting" \
        "s/if (verdict == 1 || verdict == 0)/if (verdict == 0)/" ctl-vl-pending-final
    # the lead added instead of taken off: a resume lands seconds AFTER the picture
    red_case dvd_vmsnap.cpp dvd_ctl_test.cpp \
        "FAIL front time minus the lead" \
        "s/(int64_t)ff \* 90000 \/ fps - lead;/(int64_t)ff * 90000 \/ fps + lead;/" ctl-vl-lead-added
    # no bound on the lead: a PTS restart between the demux and the screen lands anywhere
    red_case dvd_vmsnap.cpp dvd_ctl_test.cpp \
        "FAIL a lead below -1.5 s" \
        "s/if (lead < -135000 || lead > 30 \* 90000) return -1;/if (lead > 30 * 90000) return -1;/" ctl-vl-lead-unbounded
    # the old rule: any negative lead refused -- a snapshot just after a seek loses its time
    red_case dvd_vmsnap.cpp dvd_ctl_test.cpp \
        "FAIL a small negative lead" \
        "s/if (lead < -135000 || lead > 30 \* 90000) return -1;/if (lead < 0 || lead > 30 * 90000) return -1;/" ctl-vl-lead-positive-only
    # rounded down again: every landing biased early by up to a second
    red_case dvd_vmsnap.cpp dvd_ctl_test.cpp \
        "FAIL 770.83 s rounds up" \
        "s/(int)((ticks + 45000) \/ 90000)/(int)(ticks \/ 90000)/" ctl-vl-floor
    # a no-picture VOBU given a time: the step-1 freeze, by seek instead of by restore
    red_case dvd_vmsnap.cpp dvd_ctl_test.cpp \
        "FAIL a VOBU without a picture" \
        "s/if (!fresh || !video || !sptm) return -1;/if (!fresh || !sptm) return -1;/" ctl-vl-no-video-timed

    # ---- dvd_sstate: the OSD's save states (docs/nav_engine.md §11) ----------
    # no baseline: a core loaded with its counters already moved saves or loads at once
    red_case dvd_sstate.cpp dvd_sstate_test.cpp \
        "FAIL counters already set do nothing" \
        "s/have_ref = 1; ref_save = sv; ref_load = ld;/have_ref = 1;/" ss-no-baseline
    # a .chd's identity never read: no save states (the rig, 2027-01-01)
    red_case dvd_sstate.cpp dvd_sstate_test.cpp \
        "FAIL a .chd has its disc's identity" \
        "s/if (!phys_pending) return;/return;/" ss-chd-no-id
    red_case dvd_css.cpp dvd_css_test.cpp \
        "FAIL.*told once\|\[37\] told once.*want" \
        "s/if (dvd_css_opened \&\& !src_cdda)/if (0)/" css-opened-untold
    # another disc's file accepted: its GPRMs jump into PGCs that mean something else
    red_case dvd_sstate.cpp dvd_sstate_test.cpp \
        "FAIL refused, nothing sent" \
        "s/if (buf\[12 + i\] != (uint8_t)(dh >> (8 \* i))) return -1;/(void)0;/" ss-other-disc
    # the file's own checksum unchecked: a flipped word goes to the core
    red_case dvd_sstate.cpp dvd_sstate_test.cpp \
        "FAIL a flipped word: refused" \
        "s/if (sum != get16(buf + 10)) return 0;/(void)sum;/" ss-no-file-sum
    # Disc Menus off not checked: a save state of a VM that is not running
    red_case dvd_sstate.cpp dvd_sstate_test.cpp \
        "FAIL a save is not attempted" \
        "s/if (!VMSNAP_VM_EN(w2))/if (0)/" ss-menus-off
    # the landing time dropped: every load lands at the cell start
    red_case dvd_sstate.cpp dvd_sstate_test.cpp \
        "FAIL the landing time and RBN" \
        "s/uint16_t tm = (disp >= 0 \&\& disp < 0xFFFF) ? (uint16_t)disp : 0xFFFF;/uint16_t tm = 0xFFFF;/" ss-no-landing
    # a pending verdict taken as the result: "Loaded" before the VM has restored
    red_case dvd_sstate.cpp dvd_sstate_test.cpp \
        "FAIL pending: nothing said yet" \
        "s/if (v == VL_PENDING || v <= VL_NONE)/if (v <= VL_NONE)/; s/case VL_APPLIED: /case VL_PENDING: case VL_APPLIED: /" ss-pending-final
    # the FNV offset basis one digit short again (the shelved branch's first version)
    red_case dvd_sstate.cpp dvd_sstate_test.cpp \
        "FAIL offset basis" \
        "s/14695981039346656037ULL/1469598103934665603ULL/" ss-fnv-basis
    # slot numbering off by one: the OSD says slot 3 and the file is _2
    red_case dvd_sstate.cpp dvd_sstate_test.cpp \
        "FAIL says Saved to slot 3\\|FAIL the file is" \
        "s/disc_id, slot + 1);/disc_id, slot);/" ss-slot-off-by-one
    # no timeout: a VM that never rests leaves the save waiting forever, every later press ignored
    red_case dvd_sstate.cpp dvd_sstate_test.cpp \
        "FAIL gives up at 3 s" \
        "s/if (n < 0 || now - op_t0 > SS_TIMEOUT_MS)/if (n < 0)/" ss-no-timeout
    # UI raised during an MGL launch: pins the menu FSM (docs/mgl_launch.md)
    red_case dvd_sstate.cpp dvd_sstate_test.cpp \
        "FAIL nothing while the launch runs" \
        "s/if (dvd_launch_ui_busy()) return;/(void)0;/" ss-ui-during-launch
    # buttons armed at the save (2026-10-31): the landing keeps an exact time a shootout's
    # reticle cannot survive (its bitmap arrives with the window's first frames)
    red_case dvd_vmsnap.cpp dvd_sstate_test.cpp \
        "FAIL armed: the file carries no time" \
        "s/if ((h\[4\] >> 2) \& 1) return -1;/(void)0;/" ss-armed-exact-time
    # eight slots (2026-10-30): the path builder kept the old four-slot bound
    red_case dvd_sstate.cpp dvd_sstate_test.cpp \
        "FAIL says Saved to slot 8" \
        "s/slot > DVD_SSTATE_AUTO/slot > 3/" ss-four-slots
    # ---- autosave (docs/nav_engine.md §11i): each guard has an arm that fails alone ----
    # no grace: a core's own remount, then a core switch, replaces the place the user left with a boot
    red_case dvd_sstate.cpp dvd_sstate_test.cpp \
        "FAIL inside the grace after a mount" \
        "s/if (!mounted || ss_now_ms() - mount_t < AUTO_GRACE_MS) return;/if (!mounted) return;/" ss-auto-no-grace
    # Disc Menus off: the VM is not running, its snapshot is a blank
    red_case dvd_sstate.cpp dvd_sstate_test.cpp \
        "FAIL Disc Menus off: skipped" \
        "s/ || !VMSNAP_VM_EN(w2)) return;/) return;/" ss-auto-menus-off
    # nothing played: a snapshot of the boot replaces a good autosave
    red_case dvd_sstate.cpp dvd_sstate_test.cpp \
        "FAIL nothing played" \
        "s/if (!VMSNAP_FRESH(h\[4\]) \&\& !VMSNAP_ARMED(h\[4\]))/if (0)/" ss-auto-no-fresh-guard
    # an unbounded wait would hang the poll thread (and the core switch) on a VM that never rests
    red_case dvd_sstate.cpp dvd_sstate_test.cpp \
        "FAIL a VM that never rests" \
        "s/#define AUTO_WAIT_MS   300 /#define AUTO_WAIT_MS   3000 /" ss-auto-long-wait
    # another core ran: the next DVD session's first mount would count as a place worth keeping
    red_case dvd_sstate.cpp dvd_sstate_test.cpp \
        "FAIL after another core ran" \
        "s/if (!is_dvd()) { mounted = 0; return; }/if (!is_dvd()) return;/" ss-auto-session
    # a mount must flush the disc it is leaving
    red_case dvd_sstate.cpp dvd_sstate_test.cpp \
        "FAIL a mount (no explicit flush)" \
        "s/^\tdvd_sstate_autosave_flush();\$/\t(void)0;/" ss-auto-mount-hook
    # the Autosave value is not a save target
    red_case dvd_sstate.cpp dvd_sstate_test.cpp \
        "FAIL Save to Slot on Autosave is refused" \
        "s/if (slot == DVD_SSTATE_AUTO) { say(\"Autosave is written for you\", slot); return; }/(void)0;/" ss-auto-save-target
    # the Autosave value must reach the file name
    red_case dvd_sstate.cpp dvd_sstate_test.cpp \
        "FAIL Load Slot on Autosave" \
        "s/int slot = VMSNAP_AUTO(w4) ? DVD_SSTATE_AUTO : VMSNAP_SLOT(w2);/int slot = VMSNAP_SLOT(w2);/" ss-auto-slot-decode
    # written in place, not beside and renamed: a power cut leaves half a file
    red_case dvd_sstate.cpp dvd_sstate_test.cpp \
        "FAIL no .tmp is left behind" \
        "s/if (wrote != (int)len || rename(a_tmp, a_dst))/if (wrote != (int)len)/" ss-auto-no-rename
    # dvd_phys records the drive AFTER the mount: the identity hook sees no device
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "\[17\] mounts whose hooks saw no device" \
        "s/^\tsnprintf(mounted_dev, sizeof(mounted_dev), \"%s\", dev);$/\t(void)0;/" phys-dev-after-mount
    # ---- dvd_mountname: the OSD load row's name (2026-11-25) ----------------
    # a generic label let through: the row would read "CDROM" for most rips
    red_case dvd_mountname.cpp dvd_mountname_test.cpp \
        "\"CDROM\" is refused" \
        's/{ "CDROM", "DVDVOLUME"/{ "DVDVOLUME"/' mn-generic-label
    # the drive mark only ever set: a file mounted after a disc would keep the disc icon
    red_case dvd_mountname.cpp dvd_mountname_test.cpp \
        "the drive mark is cleared" \
        's/^\tdrive_slot\[index\] = ok \&\& dvd_src \&\& is_drive;$/\tif (ok \&\& dvd_src \&\& is_drive) drive_slot[index] = 1;/' mn-mark-sticky
    # an .iso left unnamed: the field report itself (arrow, no text)
    red_case dvd_mountname.cpp dvd_mountname_test.cpp \
        "\[3\] .iso: the path" \
        's/^\t\tif (img_name != m) snprintf(img_name, img_name_sz, "%s", m);/\t\t;/' mn-iso-unnamed
    # a DVD-VR disc in the drive drawn as a file: its row loses the disc glyph
    red_case dvd_mountname.cpp dvd_mountname_test.cpp \
        "FAIL .*DVD-VR: the drive owns slot 0" \
        's/!strcmp(m, DVD_PHYS_VR_SENTINEL)/0/' mn-vr-not-drive
    # dvd_phys never asks the disc: every disc would read "DVD in drive"
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "label usable: named at the mount" \
        's/^\telse if (!(is_dvd_video || is_vcd) || !dvd_volume_label(fd, drive_label, sizeof(drive_label)))$/\telse if (1)/' phys-label-unread
    # an audio CD read for a label it cannot have (a READ(10) the drive must fail)
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "CD-DA: label reads" \
        's/^\telse if (!(is_dvd_video || is_vcd) || !dvd_volume_label(/\telse if (!dvd_volume_label(/' phys-label-cdda-read

    # ---- dvd_vr: DVD-VR recorder discs (docs/dvd_vr.md) ----------------------
    # Let a read run on past the end of its recording into whatever follows it in
    # the VRO -- the deleted recording's space, or another recording. The core
    # would play content the recorder erased.
    red_case dvd_vr.cpp dvd_vr_test.cpp \
        "stream mismatch" \
        "s/uint32_t n   = g->count - off;/uint32_t n   = left;/" vr-read-past-join

    # Serve CPRM-scrambled recordings: the core's CSS detector would name the
    # wrong scheme and mute the audio of the disc.
    red_case dvd_vr.cpp dvd_vr_test.cpp \
        "virtual size" \
        "s/if (s != 0)$/if (0)/" vr-serves-cprm

    # Drop the aspect correction: a camcorder's 16:9 recording plays squeezed 4:3.
    red_case dvd_vr.cpp dvd_vr_test.cpp \
        "16:9 recording's sequence header says 16:9" \
        "s/if (g->aspect)$/if (0)/" vr-no-aspect-fix

    # Scan the whole sector for a sequence header, PES headers included: a header
    # ending 00 00 before a payload opening 01 B3 reads as one, and a byte of slice
    # data is rewritten (8 times on a real recorder disc's 448 MB, 2026-12-20).
    red_case dvd_vr.cpp dvd_vr_test.cpp \
        "stream mismatch" \
        "s/for (int i = p + 9 + b\[p + 8\]; i + 8 <= end; i++)/for (int i = 0; i + 8 <= VR_BS; i++)/" \
        vr-aspect-scans-headers

    # dvd-vr's own behaviour: apply the IFO aspect to MPEG-1 too, where those four
    # bits are a PIXEL aspect ratio.
    red_case dvd_vr.cpp dvd_vr_test.cpp \
        "MPEG-1 aspect left alone" \
        "s/if (compression == 1 \&\& aspect <= 1)/if (aspect <= 1)/" vr-mpeg1-aspect

    # A request straddling the end of the stream must still fill the whole
    # buffer: the caller serves all 8 sectors, and stale bytes would replay.
    red_case dvd_vr.cpp dvd_vr_test.cpp \
        "FAIL source: past the end reads as zeros" \
        "s/if (!g) { memset(out, 0, (size_t)left \* VR_BS); break; }/if (!g) { break; }/" vr-stale-tail

    # dvd-vr masks the VOBU size to 10 bits; the bits above it are not size.
    red_case dvd_vr.cpp dvd_vr_test.cpp \
        "virtual size" \
        "s/\& 0x03FF;/\& 0xFFFF;/" vr-vobu-mask

    # Forget the "adjacent VOB" block that bit 0x80 announces: the VOBU map is
    # then read 12 bytes early.
    red_case dvd_vr.cpp dvd_vr_test.cpp \
        "virtual size" \
        "s/((vob_attr \& 0x80) ? 12 : 0)/0/" vr-adjacent-vob

    # A disc carrying VIDEO_TS as well is DVD-Video: its menus live there.
    red_case dvd_vr.cpp dvd_vr_test.cpp \
        "videots not claimed" \
        "s/if (udf_lookup(\&g_vol, \"VIDEO_TS\", \&f) == 1)/if (0)/" vr-ignores-videots

    # Serve the disc synchronously on the poll thread: a share's stall or a drive's
    # re-spin freezes the core's data and the OSD again (docs/dvd_vr.md §5).
    red_case dvd_vr.cpp dvd_vr_test.cpp \
        "FAIL ring started at the open" \
        "s/g_ra = dvd_ra_start(vr_src_read, g_total) == 0;/g_ra = 0;/" vr-no-ring

    # Stop the ring on every close, ours or not: each DVD-Video .iso passes a failed
    # VR claim on its way in, which would kill the ring the .iso is about to start.
    red_case dvd_vr.cpp dvd_vr_test.cpp \
        "FAIL a refused claim leaves another source's ring" \
        "s/if (g_ra) { dvd_ra_stop(); g_ra = 0; }/dvd_ra_stop(); g_ra = 0;/" vr-stops-foreign-ring

    # ---- dvd_vr: the track table (docs/dvd_vr.md §8) --------------------------
    # A mark's VOBU found by its SIZE bits instead of its field count.
    red_case dvd_vr.cpp dvd_vr_test.cpp \
        "basic: table = recordings + chapter marks" \
        "s/cum += w >> 10;/cum += w \& 0x03FF;/" vr-mark-by-size
    # The recorder's 0:00.2 mark kept: it duplicates the recording start.
    red_case dvd_vr.cpp dvd_vr_test.cpp \
        "basic: a v2 track table goes out" \
        "s/if (at == 0) return;                                \/\/ the recording start itself/if (0) return;/" vr-mark-keeps-start
    # A cell matched to a recording by its POSITION, not its VOB number.
    red_case dvd_vr.cpp dvd_vr_test.cpp \
        "basic: table = recordings + chapter marks" \
        "s/vr_prog \*g = \&p\[vob - 1\];/vr_prog *g = \&p[c < nprog ? c : 0];/" vr-mark-by-cell-index
    # The last cell (no next pointer bounds it) read at 8 bytes, not the 7 measured:
    # its second entry (a playable mark, fixture cell A) lands misaligned.
    red_case dvd_vr.cpp dvd_vr_test.cpp \
        "basic: table = recordings + chapter marks" \
        "s/int st = stride;/int st = 8;/" vr-ep-stride-8
    # The rate from the end PTM alone, not the recording's duration.
    red_case dvd_vr.cpp dvd_vr_test.cpp \
        "basic: table = recordings + chapter marks" \
        "s/dvd_lin_toc_blk10(sectors, (uint32_t)(p\[i\].e_ptm - p\[i\].s_ptm))/dvd_lin_toc_blk10(sectors, p[i].e_ptm)/" vr-rate-from-end-ptm
    # Closing a failed claim drops ANOTHER source's pending table.
    red_case dvd_vr.cpp dvd_vr_test.cpp \
        "a refused claim leaves another source's table pending" \
        "s/if (g_toc) { dvd_lin_toc_clear(); g_toc = 0; }/dvd_lin_toc_clear(); g_toc = 0;/" vr-clears-foreign-table
    # ---- dvd_lin_toc: the encoder ---------------------------------------------
    red_case dvd_lin_toc.cpp dvd_vr_test.cpp \
        "1100 entries queue as 1024" \
        "s/		n = DVD_LIN_TOC_MAX;//" lt-no-truncate
    red_case dvd_lin_toc.cpp dvd_vr_test.cpp \
        "an unsorted table is refused" \
        "s/if (e\[i\].start <= e\[i - 1\].start) return 0;/(void)0;/" lt-unsorted-accepted
    red_case dvd_lin_toc.cpp dvd_vr_test.cpp \
        "rounds to nearest" \
        "s/(blocks \* 900000ull + ticks \/ 2) \/ ticks/(blocks * 900000ull) \/ ticks/" lt-rate-truncates

    # ---- VCD track stops (dvd_vcd.cpp, dvd_cue.cpp; docs/vcd_svcd.md) -----
    # Track 1 (the filesystem) given its own stop instead of merging into movie 1.
    red_case dvd_vcd.cpp dvd_vcd_test.cpp "\[16\] four tracks: three stops" \
        "s/for (int i = 2; i < n; i++)/for (int i = 1; i < n; i++)/" vcd-toc-no-merge
    # A track's start sent in SECTORS, not the raw image's 2048-byte blocks.
    red_case dvd_vcd.cpp dvd_vcd_test.cpp "\[16b\] track 3 at" \
        "s/(uint64_t)start\[i\] \* DVD_VCD_RAW \/ 2048)/(uint64_t)start[i])/" vcd-toc-sector-blocks
    # Filesystem + one movie sends a one-stop table (TR 1/1, and a clamped bar).
    red_case dvd_vcd.cpp dvd_vcd_test.cpp "\[16e\] filesystem + one movie" \
        "s/n < 3 || start/n < 2 || start/" vcd-toc-one-movie
    # Out-of-order starts accepted (the encoder would refuse the blob, but the
    # rule belongs here, where the log line says why).
    red_case dvd_vcd.cpp dvd_vcd_test.cpp "\[16f\] out of order" \
        "s/start\[i\] <= start\[i - 1\] ||//" vcd-toc-unsorted
    # The drive's TOC walk keeps no track starts: a multi-track disc sends nothing.
    red_case dvd_vcd.cpp dvd_vcd_test.cpp "\[17a\] ...two stops go out" \
        "s/if (ntrk < VCD_MAX_TRACKS) tstart\[ntrk++\] = e.cdte_addr.lba - g_trk.lba;/;/" vcd-phys-no-tracks
    # Absolute disc LBAs, not span-relative (wrong whenever track 1 is not at LBA 0).
    red_case dvd_vcd.cpp dvd_vcd_test.cpp "\[17b\] ...at the span-relative" \
        "s/tstart\[ntrk++\] = e.cdte_addr.lba - g_trk.lba;/tstart[ntrk++] = e.cdte_addr.lba;/" vcd-phys-absolute-lba
    # A CD-i film start keeps the stops: the served image no longer begins at them.
    red_case dvd_vcd.cpp dvd_vcd_test.cpp "\[17f\] ...no table" \
        "s/ntrk = 0;   \/\/ a CD-i/;   \/\/ a CD-i/" vcd-cdi-keeps-tracks
    # A disc closed before the poll leaves its table to go out for the next mount.
    red_case dvd_vcd.cpp dvd_vcd_test.cpp "\[17e\] closed first" \
        "s/if (g_toc) { dvd_lin_toc_clear(); g_toc = 0; }/;/" vcd-close-keeps-table
    # A .cue's track starts reused by the next source.
    red_case dvd_vcd.cpp dvd_vcd_test.cpp "\[18d\] ...the next source sends none" \
        "s/g_src_n = 0;         \/\/ once/; \/\/ once/" vcd-src-tracks-sticky
    # The cue layout lists a Video CD's tracks no more (audio only, as before).
    red_case dvd_cue.cpp dvd_cue_test.cpp "\[4d2\] both data tracks listed" \
        "s/if (!p->pregap \&\& p->owner != last_owner)/if (out->kind == DVD_CUE_AUDIO \&\& !p->pregap \&\& p->owner != last_owner)/" cue-vcd-no-tracks
    # A track's pregap taken as its start (INDEX 00, not INDEX 01).
    red_case dvd_cue.cpp dvd_cue_test.cpp "\[4d4\] track 2 at its INDEX 01" \
        "s/if (!p->pregap \&\& p->owner != last_owner)/if (p->owner != last_owner)/" cue-vcd-pregap-start
    # The mount never hands the starts to the VCD source.
    red_case dvd_cue.cpp dvd_cue_test.cpp "\[8b2\] ...and the span's track starts" \
        "s/dvd_vcd_set_tracks(cue_lay.track_vsec, cue_lay.ntracks);/;/" cue-vcd-unwired

    # ---- flat .mpg/.VOB running time (dvd_flat.cpp) ---------------------
    red_case dvd_flat.cpp dvd_flat_test.cpp "FAIL \[1b\] frame period" \
        "s/if (f \&\& frame_ticks) \*frame_ticks = f;/;/" flat-no-seqhdr
    red_case dvd_flat.cpp dvd_flat_test.cpp "FAIL \[2\] MPEG-1 PES" \
        "s/if ((buf\[h\] \& 0xC0) == 0x40) h += 2;/;/" flat-mpeg1-no-std
    red_case dvd_flat.cpp dvd_flat_test.cpp "FAIL \[3\] a second video stream" \
        "s/if (sid >= 0 \&\& c != sid) continue;/;/" flat-any-stream
    red_case dvd_flat.cpp dvd_flat_test.cpp "FAIL \[4\] PTS without its marker bits" \
        "s/if (!(p\[0\] \& 1) || !(p\[2\] \& 1) || !(p\[4\] \& 1)) return 0;/;/" flat-no-markers
    # The first head PTS taken as the start: a B-picture's comes after the I's.
    red_case dvd_flat.cpp dvd_flat_test.cpp "FAIL \[5\] earliest head" \
        "s/if (((p\[i\] - start) \& PTS_MASK) >= PTS_WRAP \/ 2) start = p\[i\];/;/" flat-first-not-earliest
    red_case dvd_flat.cpp dvd_flat_test.cpp "FAIL \[5\] earliest head" \
        "s/return last + (frame_ticks ? frame_ticks : 3003);/return last;/" flat-no-last-frame
    red_case dvd_flat.cpp dvd_flat_test.cpp "FAIL \[5a\] across the 2^33 wrap" \
        "s/uint64_t d = (tail\[i\] - start) \& PTS_MASK;/uint64_t d = tail[i] - start;/" flat-no-wrap
    # Head + tail trusted alone: a concatenation's restart gives a wrong total.
    red_case dvd_flat.cpp dvd_flat_test.cpp "FAIL \[7\] a restarting clock" \
        "s/if (err > dur \/ 4)/if (0)/" flat-no-samples
    red_case dvd_flat.cpp dvd_flat_test.cpp "FAIL \[8a\] a rate outside the band" \
        "s/\tif (!r)$/\tif (0)/" flat-no-band
    red_case dvd_flat.cpp dvd_flat_test.cpp "FAIL \[9e\] taken by one of our sources" \
        "s/if (!ret || ours || !path/if (!ret || !path/" flat-ours-timed
    red_case dvd_flat.cpp dvd_flat_test.cpp "FAIL \[9f\] another slot" \
        "s/\tif (index != 0) return;/\t;/" flat-any-slot
    red_case dvd_flat.cpp dvd_flat_test.cpp "FAIL \[9g\] not .mpg\/.vob" \
        "s/if (!dot) return 0;/return 1;/" flat-any-ext
    red_case dvd_flat.cpp dvd_flat_test.cpp "FAIL \[9i\] unmounted before the poll" \
        "s/if (g_toc) { dvd_lin_toc_clear(); g_toc = 0; }/;/" flat-keeps-pending

    # ---- dvd_udf: the UDF reader under it ----------------------------------
    # libudfread's own behaviour: ignore the deleted bit, and a re-recorded file's
    # leftover entry is found first.
    red_case dvd_udf.cpp dvd_udf_test.cpp \
        "deleted: VRO bytes" \
        "s/if (!(ch \& 0x0C)/if (!(ch \& 0x08)/" udf-deleted-entry

    # ...and libudfread's other gap: a continuation extent read as file data.
    red_case dvd_udf.cpp dvd_udf_test.cpp \
        "aed: VRO" \
        "s/if (type == 3)$/if (type == 99)/" udf-no-continuation

    # Mount a VAT (-R VR) disc through its type-1 map alone: every file on it
    # would be read from the wrong blocks.
    red_case dvd_udf.cpp dvd_udf_test.cpp \
        "vat: refused" \
        "s/if (type == 2 \&\& !spar) { set_err(v, \"%s\", type2_reason(map)); return -1; }/if (type == 2 \&\& !spar) { map += len; continue; }/" \
        udf-accepts-vat

    # ---- dvd_udf: Sparable (DVD-RW), docs/dvd_vr.md §3 -------------------------
    # The old refusal: every disc from a set-top -RW recorder is left unplayed.
    red_case dvd_udf.cpp dvd_udf_test.cpp \
        "FAIL sparable: mounts" \
        "s/int spar = type == 2 \&\& len >= 64 \&\& is_sparable(map);/int spar = 0;/" \
        udf-refuses-sparable
    # Read a Sparable volume as Type-1: a spared packet is read in place (stale).
    red_case dvd_udf.cpp dvd_udf_test.cpp \
        "FAIL spared: mounts" \
        "s/if (!v->n_spare) return v->part_start + lb;/if (1) return v->part_start + lb;/" \
        udf-ignores-remaps
    # Map only an extent's first block: the rest of a run that crosses a spared
    # packet is read from the wrong place.
    red_case dvd_udf.cpp dvd_udf_test.cpp \
        "FAIL spared: VRO bytes" \
        "s/uint32_t n = count < run ? count : run;/uint32_t n = count;/" \
        udf-no-extent-split
    # Take the first readable table copy: a stale one misses the newer remap.
    red_case dvd_udf.cpp dvd_udf_test.cpp \
        "FAIL spared: the newer table copy wins" \
        "s/if (best >= 0 \&\& seq <= best_seq) continue;/if (best >= 0) continue;/" \
        udf-first-table-wins
    # Trust the table's order: the binary search misses an unsorted remap.
    red_case dvd_udf.cpp dvd_udf_test.cpp \
        "FAIL spared: remaps sorted" \
        "s/qsort(sp, nsp, sizeof(udf_spare), spare_cmp);//" \
        udf-unsorted-remaps
    # No readable table: carry on as if nothing were remapped.
    red_case dvd_udf.cpp dvd_udf_test.cpp \
        "FAIL sparable: no valid sparing table" \
        "s/if (best < 0) { set_err(v, \"no readable sparing table\"); return -1; }/if (best < 0) { v->spare_plen = plen; return 0; }/" \
        udf-sparable-without-table

    # Stop checking descriptor tags: damage reads as structure.
    red_case dvd_udf.cpp dvd_udf_test.cpp \
        "bad tag checksum: refused" \
        "s/if (sum != p\[4\]) return -1;//" udf-no-tag-checksum

    # ---- dvd_phys: the drive path -------------------------------------------
    # Never ask the VR probe: a recorder disc is left in the drive, unplayed.
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "FAIL .*\[V1\] mounts" \
        "s/int is_dvd_vr = !is_dvd_video \&\& dvd_vr_probe(fd);/int is_dvd_vr = 0;/" \
        phys-no-vr-probe
    # Recognise it, but mount it through the DVD-Video sentinel: dvd_css_open()
    # would look for a VIDEO_TS the disc does not have.
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "want the DVD-VR sentinel" \
        "s/is_dvd_vr ? DVD_PHYS_VR_SENTINEL : //" \
        phys-vr-wrong-sentinel
    # Eject without releasing the VR source: its fd (and the ring's worker) leak.
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "FAIL .*releases the VR source" \
        "s/^\tdvd_vr_close();$/\t(void)0;/" \
        phys-vr-not-closed
    # ---- physical CD-i Digital Video (issue #205) ---------------------------
    # the label alone: every CD-i GAME would auto-mount and play black
    red_case dvd_vcd_detect.cpp dvd_cdi_test.cpp \
        "FAIL \[2\] CD-i game: not a movie" \
        's/^\tif (!found) return answered ? 0 : -1;$/\t(void)found;/' cdi-no-mpeg
    # any sector opening 00 00 01 BA: a Form 1 file that happens to would pass
    red_case dvd_vcd_detect.cpp dvd_cdi_test.cpp \
        "FAIL \[4\] Form 1" \
        's/^\tif (!(raw\[18\] \& 0x20)) return 0;$/\t;/' cdi-no-form2
    # record type 1 without the identifier: an ISO9660 PVD would read as CD-i
    red_case dvd_vcd_detect.cpp dvd_cdi_test.cpp \
        "FAIL \[5\] CD001 at sector 16" \
        's/if (lab\[0\] != 1 || memcmp(lab + 1, "CD-I ", 5)) return 0;/if (lab[0] != 1) return 0;/' cdi-no-label-id
    # sampled to the leadout, not the span dvd_vcd_open() serves
    red_case dvd_vcd_detect.cpp dvd_cdi_test.cpp \
        "FAIL \[7\] MPEG only in the CD-DA" \
        's/if (!(e.cdte_ctrl \& CDROM_DATA_TRACK)) { end = e.cdte_addr.lba; break; }/;/' cdi-span-to-leadout
    # one scratched sector ends its whole sample run
    red_case dvd_vcd_detect.cpp dvd_cdi_test.cpp \
        "FAIL \[8\] first sector of the run unreadable" \
        's/if (r < 0) continue;   \/\/ a scratch/if (r < 0) break;   \/\/ a scratch/' cdi-scratch-ends-run
    # ---- a probe that could not READ is not a verdict (rig, 2026-12-12) -----
    # a busy drive's failed label read taken as "not CD-i": refused until eject
    red_case dvd_vcd_detect.cpp dvd_cdi_test.cpp \
        "FAIL \[6b\] NOT READY" \
        's/^\tif (r) return r > 0 ? 0 : -1;$/\tif (r) return 0;/' cdi-unread-is-no
    # every sample unread taken as "no MPEG"
    red_case dvd_vcd_detect.cpp dvd_cdi_test.cpp \
        "FAIL \[6c\] every sample NOT READY" \
        's/^\tif (!found) return answered ? 0 : -1;$/\tif (!found) return 0;/' cdi-samples-unread-is-no
    # ILLEGAL REQUEST not told apart: a drive that refuses READ CD is asked forever
    red_case dvd_vcd_detect.cpp dvd_cdi_test.cpp \
        "FAIL \[6\] READ CD refused" \
        's/^\t\tif (key == 0x05) return 1;  .*$/\t\t;/' cdi-refusal-is-unread
    # a GOOD read of zeros taken as the answer: the rig's cold-start refusal
    red_case dvd_vcd_detect.cpp dvd_cdi_test.cpp \
        "FAIL \[10\] a read starting at 16 is zeros" \
        's/^\tif (r || !cdi_payload_zero(raw)) return r;$/\treturn r;/' cdi-stale16-trusted
    # zeros every way still a verdict: the disc is refused until it is ejected
    red_case dvd_vcd_detect.cpp dvd_cdi_test.cpp \
        "FAIL \[10b\] sector 16 zeros every way" \
        's/^\treturn cdi_payload_zero(raw) ? -1 : 0;$/\treturn 0;/' cdi-stale16-verdict
    # the phys scan latches a -1 like a refusal
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "FAIL \[19\] unreadable 5 times" \
        's/^\tif (!is_dvd_video \&\& !is_dvd_vr \&\& !is_vcd \&\& !is_audio_cd \&\& cdi < 0 \&\&$/\tif (!is_dvd_video \&\& !is_dvd_vr \&\& !is_vcd \&\& !is_audio_cd \&\& 0 \&\&/' phys-unread-latched
    # ...or retries it for ever
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "FAIL \[19b\] asked exactly" \
        's/^\t    unread_retries < DVD_PHYS_UNREAD_RETRIES)$/\t    1)/' phys-unread-unbounded
    # a busy spell with nothing mounted reads as a fresh insertion: latches re-armed
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "FAIL \[19c\] still not asked again" \
        's/^\tif (fd < 0 \&\& busy \&\& !mounted) return;$/\tif (fd < 0 \&\& !mounted) busy = 0;/' phys-busy-reinserts
    # NOT READY mid-play is a removal: torn down and remounted (the rig's report)
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "FAIL \[20\] busy for a while" \
        's/^\tif (fd < 0 \&\& busy)$/\tif (0)/' phys-busy-is-removal
    # ...or held for ever
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "FAIL \[20b\] stuck busy" \
        's/^\t\tif (now - busy_since < DVD_PHYS_BUSY_HOLD_S) return;$/\t\treturn;/' phys-busy-forever
    # ---- DRIVE BUSY: the flag to the core (asked for after the same session) --
    # never raised: the 60-90 s wait stays unexplained, UNSUPPORTED IMAGE comes up
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "FAIL \[21\] the core is told: busy" \
        's/^\t\tbusy_msg_until = now + DVD_PHYS_BUSY_SHOW_S;$/\t\t;/' phys-busy-msg-never
    # sent once, not refreshed: the core lets it decay after ~3 s
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "FAIL \[21\] ...refreshed" \
        's/^\tif (now != last || !busy_flag_sent)   \/\/ ~1 Hz; the core holds it 12 s$/\tif (!busy_flag_sent)/' phys-busy-msg-once
    # on the first slow scan: every spin-up from idle flashes it
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "FAIL \[21b\] a single slow scan" \
        's/ ++slow_since_insert >= 2)$/ ++slow_since_insert >= 1)/' phys-busy-msg-spinup
    # any slow scan at all, however long after the disc went in
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "FAIL \[21d\] slow scans past the window" \
        's/now - inserted_at < DVD_PHYS_INSERT_WINDOW_S \&\& ++slow/1 \&\& ++slow/' phys-busy-msg-anytime
    # kept up for ever once raised
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "FAIL \[21\] mounted, the core not waiting" \
        's/^\tif (busy_msg_until \&\& now >= busy_msg_until) busy_msg_until = 0;$/\t;/' phys-busy-msg-sticky
    # never cleared: left to the core's decay
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "FAIL \[21\] mounted, the core not waiting" \
        's/^\t\tif (busy_flag_sent) { send_host_flags(0); busy_flag_sent = 0; }$/\t\tbusy_flag_sent = 0;/' phys-busy-no-clear
    # ---- DRIVE BUSY once mounted follows the core's waits (HW 2026-12-13, 2026-12-19) --
    # a raise before the mount runs its full 18 s over the first picture
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "FAIL \[21\] mounted, the core not waiting" \
        's/^\t\telse if (busy_msg_until > now + DVD_PHYS_RING_HOLD_S)$/\t\telse if (0)/' \
        phys-busy-premount-lingers
    # slow scans raise it while mounted: DRIVE BUSY over a playing film (the HW bug)
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "FAIL \[21g\] slow scans while mounted" \
        's/if (present \&\& !mounted \&\& !foreign \&\& took/if (present \&\& !foreign \&\& took/' \
        phys-busy-scan-mounted
    # ...or while the user's own file plays
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "FAIL \[21i\] slow scans over the user's file" \
        's/if (present \&\& !mounted \&\& !foreign \&\& took/if (present \&\& !mounted \&\& took/' \
        phys-busy-scan-foreign
    # a ring wait only extends (the old rule): the black start says nothing
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "FAIL \[21c\] raised by the core's wait" \
        's/^\t\tif (dvd_ra_wait_ms() >= DVD_PHYS_BUSY_MSG_MS \&\& now - inserted_at < DVD_PHYS_INSERT_WINDOW_S)$/\t\tif (busy_msg_until \&\& dvd_ra_wait_ms() >= DVD_PHYS_BUSY_MSG_MS \&\& now - inserted_at < DVD_PHYS_INSERT_WINDOW_S)/' \
        phys-busy-ring-extends-only
    # not refreshed while the wait goes on: it blinks every ring hold
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "FAIL \[21c\] held through the wait" \
        's/^\t\t\tbusy_msg_until = now + DVD_PHYS_RING_HOLD_S;$/\t\t\tif (!busy_msg_until) busy_msg_until = now + DVD_PHYS_RING_HOLD_S;/' \
        phys-busy-ring-unheld
    # (No mutation of the raise's own hold value: the cap on the next line of
    # dvd_phys_tick brings any hold back to DVD_PHYS_RING_HOLD_S the moment the wait
    # ends, so it is equivalent. The cap itself is phys-busy-premount-lingers.)
    # any wait at all: the drive's normal 140 ms pace keeps it up for good
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "FAIL \[21f\] 200 ms waits" \
        's/^\t\tif (dvd_ra_wait_ms() >= DVD_PHYS_BUSY_MSG_MS \&\& now/\t\tif (dvd_ra_wait_ms() > 0 \&\& now/' \
        phys-busy-ring-any-wait
    # a ring wait at any time: every mid-film scratch says DRIVE BUSY
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "FAIL \[21d\] a ring wait past the window" \
        's/MSG_MS \&\& now - inserted_at < DVD_PHYS_INSERT_WINDOW_S)$/MSG_MS)/' \
        phys-busy-ring-anytime
    # the ring never reports a wait
    red_case dvd_readahead.cpp dvd_readahead_test.cpp \
        "FAIL dvd_ra_wait_ms saw the stall" \
        's/^\tlong ms = waiting ? ra_ms_since(\&wait_t0) : 0;$/\tlong ms = 0;/' \
        ra-wait-unreported
    # ...or one that is over
    red_case dvd_readahead.cpp dvd_readahead_test.cpp \
        "FAIL dvd_ra_wait_ms is 0 once served" \
        's/^\tlong ms = waiting ? ra_ms_since(\&wait_t0) : 0;$/\tlong ms = ra_ms_since(\&wait_t0);/' \
        ra-wait-stale
    # ---- a disc swapped unseen (HW 2026-12-12: CD-i film -> audio CD) ---------
    # no swap verdict: the ring plays the old film off the new disc
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "FAIL \[22\] swapped: torn down" \
        's/^\t\tif (fp \&\& disc_fp \&\& fp != disc_fp)$/\t\tif (0)/' phys-swap-unseen
    # the flag trusted alone: the HW teardown/remount loop on an audio CD
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "FAIL \[22c\] flag set, same disc: never torn down" \
        's/^\t\tif (fp \&\& disc_fp \&\& fp != disc_fp)$/\t\tif (1)/' phys-swap-flag-trusted
    # no fingerprint at the insertion: the first swap adopts the new disc as ours
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "FAIL \[22\] swapped: torn down" \
        's/^\t\tdisc_fp = toc_fingerprint(fd);$/\t\tdisc_fp = 0;/' phys-swap-no-fp
    # an unreadable TOC forgets the suspicion: the swap is never decided
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "FAIL \[22d\] ...readable, a different disc: torn down" \
        's/^\t\tswap_suspect = !fp;$/\t\tswap_suspect = 0;/' phys-swap-suspect-dropped
    # probed but not mounted: the field report itself
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "FAIL \[11b\] CD-i: mounts" \
        's/^\tif (is_cdi) is_vcd = 1;$/\t;/' phys-cdi-unwired
    # mount a CD-i disc whose first frame the drive does not serve yet
    red_case dvd_vcd_detect.cpp dvd_cdi_test.cpp \
        "FAIL \[11\] first frame refused" \
        's/^\tif (cdi_read_raw(fd, first, raw) || !cdi_synced(raw))$/\tif (0)/' \
        cdi-first-frame-unchecked
    red_case dvd_vcd_detect.cpp dvd_cdi_test.cpp \
        "FAIL \[11b\] first frame blank" \
        's/ || cdi_payload_zero(raw))$/)/' \
        cdi-first-frame-blank-ok
    # ---- where a CD-i film starts (the CD-i directory, 2026-12-13) ---------------
    # never used: the core reads through the player program (~18 s on HFRO)
    red_case dvd_vcd_detect.cpp dvd_cdi_test.cpp \
        "FAIL \[13\] ...starts at the intro" \
        's/^\tif (first < 0) first = span_lba;$/\tfirst = span_lba;/' cdi-start-unused
    # walked in directory order, not disc order: the film found before the intro
    red_case dvd_vcd_detect.cpp dvd_cdi_test.cpp \
        "FAIL \[13b\] the film's directory walked first" \
        's/^\tqsort(files, nf, sizeof(files\[0\]), cdi_cmp_int);$/\t;/' cdi-start-unsorted
    # a blank read believed at once: the stuck drive's zeros parsed as the directory
    red_case dvd_vcd_detect.cpp dvd_cdi_test.cpp \
        "FAIL \[13e\] ...the walk respun once" \
        's/^\tif (!cdi_payload_zero(raw) || g_cdi_respun) return 0;$/\treturn 0;/' cdi-start-no-respin
    # a respin per blank sector: ~3 s each
    red_case dvd_vcd_detect.cpp dvd_cdi_test.cpp \
        "FAIL \[13m\] ...one respin" \
        's/^\tif (!cdi_payload_zero(raw) || g_cdi_respun) return 0;$/\tif (!cdi_payload_zero(raw)) return 0;/' \
        cdi-start-respin-each
    # the first-frame check on the span's start, not the film's
    red_case dvd_vcd_detect.cpp dvd_cdi_test.cpp \
        "FAIL \[13f\] the film's first frame refused" \
        's/^\tif (cdi_read_raw(fd, first, raw) || !cdi_synced(raw))$/\tif (cdi_read_raw(fd, span_lba, raw) || !cdi_synced(raw))/' \
        cdi-start-frame-unchecked
    # each bound truncated silently instead of giving up
    red_case dvd_vcd_detect.cpp dvd_cdi_test.cpp \
        "FAIL \[13h\]" \
        's/^\tif (pt_size > DVD_CDI_FS_PT_MAX) { \*why = "path table over one sector"; return -1; }$/\tif (pt_size > DVD_CDI_FS_PT_MAX) pt_size = DVD_CDI_FS_PT_MAX;/' \
        cdi-start-pt-truncated
    red_case dvd_vcd_detect.cpp dvd_cdi_test.cpp \
        "FAIL \[13i\] a directory over" \
        's/if (nsec > DVD_CDI_FS_DIR_SECS) { \*why = "a directory over the walk.s size"; return -1; }/if (nsec > DVD_CDI_FS_DIR_SECS) nsec = DVD_CDI_FS_DIR_SECS;/' \
        cdi-start-dir-truncated
    red_case dvd_vcd_detect.cpp dvd_cdi_test.cpp \
        "FAIL \[13j\] more files" \
        's/if (nf == DVD_CDI_FS_FILES) { \*why = "more files than the walk holds"; return -1; }/if (nf == DVD_CDI_FS_FILES) continue;/' \
        cdi-start-files-truncated
    red_case dvd_vcd_detect.cpp dvd_cdi_test.cpp \
        "FAIL \[13l\] more directories" \
        's/if (nd == DVD_CDI_FS_DIRS) { \*why = "more directories than the walk holds"; return -1; }/if (nd == DVD_CDI_FS_DIRS) break;/' \
        cdi-start-dirs-truncated
    # an unreadable file in front of the film skipped, not a reason to give up
    red_case dvd_vcd_detect.cpp dvd_cdi_test.cpp \
        "FAIL \[13d3\] a file in front" \
        's/if (cdi_read_known(fd, files\[f\], raw)) { \*why = "a file.s first sector unreadable"; return -1; }/if (cdi_read_known(fd, files[f], raw)) continue;/' \
        cdi-start-unread-file-skipped
    # the mount never hands the start over / a VCD mounted later inherits it
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "FAIL \[11b\] CD-i: the source starts at the film" \
        's/^\t\tdvd_vcd_set_start(is_cdi ? cdi_start : -1);$/\t\t;/' phys-cdi-start-unwired
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "FAIL \[11b\] a VCD after it" \
        's/^\t\tdvd_vcd_set_start(is_cdi ? cdi_start : -1);$/\t\tif (is_cdi) dvd_vcd_set_start(cdi_start);/' \
        phys-cdi-start-inherited
    # the source ignores it, keeps it for the next disc, or takes one past the span
    red_case dvd_vcd.cpp dvd_vcd_test.cpp \
        "FAIL \[7g\] starts at the hint" \
        's/^\tif (hint > g_trk.lba \&\& hint < g_trk.lba + g_trk.len)$/\tif (0)/' vcd-start-ignored
    red_case dvd_vcd.cpp dvd_vcd_test.cpp \
        "FAIL \[7h\] the hint is used once" \
        's/^\tg_start_hint = -1;   \/\/ once.*$/\t;/' vcd-start-kept
    red_case dvd_vcd.cpp dvd_vcd_test.cpp \
        "FAIL \[7i\] a hint past the span" \
        's/^\tif (hint > g_trk.lba \&\& hint < g_trk.lba + g_trk.len)$/\tif (hint > g_trk.lba)/' vcd-start-unbounded
    # mounted but named generically although the label was read
    red_case dvd_phys.cpp dvd_phys_test.cpp \
        "FAIL \[11b\] CD-i: named by its own probe" \
        's/"%s", cdi_label\[0\] ? cdi_label : "Video CD in drive");/"%s", "Video CD in drive");/' phys-cdi-label-dropped
    # ---- the audio CD text (dvd_cdinfo.cpp) --------------------------------------
    red_case dvd_cdinfo.cpp dvd_cdinfo_test.cpp "FAIL tab repeats the album artist" \
        's/if (!strcmp(cur, "\\t") \&\& track > 0)/if (0)/' cdinfo-tab
    red_case dvd_cdinfo.cpp dvd_cdinfo_test.cpp "FAIL ...the broken title is left out" \
        's/if (p\[k\] \&\& lost) continue;/if (p[k] \&\& lost) lost = 0;/' cdinfo-lost-pack
    red_case dvd_cdinfo.cpp dvd_cdinfo_test.cpp "FAIL a Japanese block is passed over" \
        's/if (charset\[b\] > 1) {/if (0) {/' cdinfo-charset
    red_case dvd_cdinfo.cpp dvd_cdinfo_test.cpp "FAIL English is preferred" \
        's/lang\[b\] == 0x09 \&\& lang\[blk\] != 0x09/0/' cdinfo-lang
    red_case dvd_cdinfo.cpp dvd_cdinfo_test.cpp "FAIL CRCs zeroed by the drive" \
        's/return !got || got ==/return got ==/' cdinfo-crc0
    red_case dvd_cdinfo.cpp dvd_cdinfo_test.cpp "FAIL an enhanced CD" \
        's/11400/0/' cdinfo-session-gap
    red_case dvd_cdinfo.cpp dvd_cdinfo_test.cpp "FAIL equals tools/cdtext_ref.py" \
        's/out\[6\] = .*/out[6] = 0;/' cdinfo-length
    red_case dvd_cdinfo.cpp dvd_cdinfo_test.cpp "FAIL Off: nobody is asked" \
        's/else if (g_want \&\& user_io_status_get(LOOKUP_OPT))/else if (g_want)/' cdinfo-not-opt-in
    red_case dvd_cdinfo.cpp dvd_cdinfo_test.cpp "FAIL not known: asked once" \
        's/^\tg_want = 0;$/\t;/' cdinfo-asks-again
    red_case dvd_cdinfo.cpp dvd_cdinfo_test.cpp "FAIL an eject ends it" \
        's/^\tif (g_child > 0)$/\tif (0)/' cdinfo-child-left
    red_case dvd_cdinfo.cpp dvd_cdinfo_test.cpp "FAIL one that names its tracks is not" \
        's/g_want = !named \&\& g_id\[0\];/g_want = g_id[0] != 0;/' cdinfo-asks-for-named
    red_case dvd_cdinfo.cpp dvd_cdinfo_test.cpp "FAIL the poll thread sends the drive nothing" \
        's/dvd_ra_job(cdtext_job, CDTEXT_AHEAD);/cdtext_job();/' cdinfo-on-the-poll-thread
    red_case dvd_cdinfo.cpp dvd_cdinfo_test.cpp "FAIL no lookup before the disc has answered" \
        's/else if (fd >= 0) { g_cdt_fd = fd; return; }/else if (fd >= 0) g_cdt_fd = fd;/' cdinfo-lookup-too-soon
    red_case dvd_cdinfo.cpp dvd_cdinfo_test.cpp "FAIL the next disc is asked afresh" \
        's/^\tg_cdt_done = g_cdt_asked = 0;.*/\t;/' cdinfo-stale-answer
    red_case dvd_readahead.cpp dvd_readahead_test.cpp "FAIL it waits for the sectors asked for" \
        's/(fill >= job_ahead || head >= total)/(1)/' ra-job-at-once
    red_case dvd_readahead.cpp dvd_readahead_test.cpp "FAIL a stop drops it" \
        's/^\tjob = 0;$/\t;/' ra-job-outlives-its-disc
    red_case dvd_cue.cpp dvd_cue_test.cpp "FAIL \[6t9\]" \
        's/gaps += t->pregap;/;/' cue-pregap
    red_case dvd_cue.cpp dvd_cue_test.cpp "FAIL \[6t10\]" \
        's/gaps += 11400;/;/' cue-session-gap
    red_case dvd_cue.cpp dvd_cue_test.cpp "FAIL \[6t15\]" \
        's/if (!dvd_cdinfo_any(&sheet->text))/if (0)/' cue-no-name
    # the OSD name refuses a CD-i disc label
    red_case dvd_mountname.cpp dvd_mountname_test.cpp \
        "FAIL \[1\] a CD-i disc label is usable" \
        's/ \&\& memcmp(pvd + 1, "CD-I ", 5)//' mn-cdi-label
    echo
fi

if [ "$fail" != 0 ]; then echo "main/tests: FAILURES"; exit 1; fi
echo "main/tests: ALL GREEN"
