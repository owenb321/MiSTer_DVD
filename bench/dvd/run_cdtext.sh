#!/usr/bin/env bash
# run_cdtext.sh -- an audio CD's names on screen (docs/cdda.md "Names on screen"): the text
# download in dvd/toc_store.sv, dvd/fw/cdtext.h and dvd/ov_draw.sv's name rows, against the
# format and the rows tools/cdtext_ref.py states.
#   [store] [rows] [vis] [scroll] [draw] [skip] [ioerr] [pass]   bench/dvd/fw_cdtext_tb.sv,
#             two parts at once, and a short Icarus run for the X checks (~30 s in all)
#   [font]    the status line's 64 glyphs are the same in both font images, and both are what
#             tools/hud_font.py makes
# Prints RESULT: PASS / FAIL. --red (ONLY="names" for some) runs mutations that must each fail
# EXACTLY their arms. Needs the firmware built: tools/fw_build.sh.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
. bench/dvd/fw_sim.sh
OUT="${CDTEXT_OUT:-$ROOT/.sim/cdtext}"
mkdir -p "$OUT"
ARMS="store rows vis scroll draw skip ioerr pass"
python3 tools/cdtext_ref.py "$OUT/ref" >/dev/null || exit 2

one() {   # dir fwdir part toc_store.sv ov_draw.sv [plusargs]
    local d=$1 fw=$2 part=$3 ts=$4 ov=$5; shift 5
    mkdir -p "$d"; rm -f "$d/sim.log"
    fw_sim_build "$d" fw_cdtext_tb "FW_HEX=\"$fw/player_ov.hex\" REF=\"$OUT/ref\" PART=$part" dvd/cpu/VexRiscv_Lite.v \
        dvd/fw_cpu_sys.sv dvd/fw_io.sv "$ts" "$ov" bench/dvd/fw_cdtext_tb.sv \
        && fw_sim_run "$d" 300 "$@"
}
arms_of() {
    local f="" a d
    for a in $ARMS; do for d in "$@"; do
        grep -q '^fw_cdtext_tb: PASS' "$d/sim.log" 2>/dev/null && continue
        grep -q "^\[$a\] PASS" "$d/sim.log" 2>/dev/null || { f="$f $a"; break; }
    done; done
    echo "${f# }"
}
both() { one "$1/p1" "$2" 1 "$3" "$4" & one "$1/p2" "$2" 2 "$3" "$4" & wait; }

if [ "${1:-}" != "--red" ]; then
    fw_par one "$OUT/p1" dvd/fw 1 dvd/toc_store.sv dvd/ov_draw.sv
    fw_par one "$OUT/p2" dvd/fw 2 dvd/toc_store.sv dvd/ov_draw.sv
    FW_SIM_FORCE=iverilog fw_par one "$OUT/px" dvd/fw 1 dvd/toc_store.sv dvd/ov_draw.sv +xrun
    fw_par_wait
    f=$(arms_of "$OUT/p1" "$OUT/p2" "$OUT/px")
    grep -h "^fw_cdtext_tb: [0-9[]\|^\[pass\]\|invalid" "$OUT"/p[12x]/sim.log | sed 's/^/  /'
    python3 - <<'P' || f="$f font"
import sys
sys.path.insert(0, 'tools')
import hud_font as h
rd = lambda p: [int(l, 16) for l in open(p) if not l.startswith('//')]
a, b = rd('dvd/hud_font.mem'), rd('dvd/hud_font2.mem')
sys.exit(0 if a == h.rom_words() and b == a + h.rom_words(h.GLYPH2_ORDER, h.F2) and len(b) == 2048 else 1)
P
    for a in $ARMS font; do case " $f " in *" $a "*) echo "[$a] FAIL";; *) echo "[$a] PASS";; esac; done
    [ -z "${f// }" ] && { echo "RESULT: PASS"; exit 0; } || { echo "RESULT: FAIL"; exit 1; }
fi

R="$OUT/red"; rm -rf "$R"; mkdir -p "$R"
judge() { local name=$1 got=$2 want=$3
    # a mutant's code sits elsewhere in the I-cache, worth ~300 cycles of the worst pass (xdata.h)
    [ "$want" = pass ] || got=$(echo "${got/pass/}" | xargs)
    if [ "$got" = "$want" ]; then echo "  red $name: fails [$got] as expected"
    else echo "  red $name: FAILS [$got], expected [$want]"; touch "$R/$name.bad"; fi; }
want_mut() { [ -z "${ONLY:-}" ] || case " $ONLY " in *" $1 "*) ;; *) false;; esac; }
mut_fw() { want_mut "$1" || return 0; local name=$1 file=$2 expr=$3 want=$4 m="$R/$1"
    mkdir -p "$m"; cp -r dvd/fw "$m/fw"; rm -f "$m/fw"/player_ov.{elf,bin,hex,xbin,xhex}
    sed -i "$expr" "$m/fw/$file"
    cmp -s "dvd/fw/$file" "$m/fw/$file" && { echo "  red $name: sed matched nothing"; touch "$R/$name.bad"; return; }
    FW_DIR="$m/fw" tools/fw_build.sh player_ov.hex >"$m/build.log" 2>&1 \
      || { echo "  red $name: firmware build failed (see $m/build.log)"; touch "$R/$name.bad"; return; }
    ( both "$m" "$m/fw" dvd/toc_store.sv dvd/ov_draw.sv )
    judge "$name" "$(arms_of "$m/p1" "$m/p2")" "$want"; }
mut_rtl() { want_mut "$1" || return 0; local name=$1 file=$2 expr=$3 want=$4 m="$R/$1"
    mkdir -p "$m"; cp dvd/toc_store.sv dvd/ov_draw.sv "$m/"; sed -i "$expr" "$m/$file"
    cmp -s "dvd/$file" "$m/$file" && { echo "  red $name: sed matched nothing"; touch "$R/$name.bad"; return; }
    ( both "$m" dvd/fw "$m/toc_store.sv" "$m/ov_draw.sv" )
    judge "$name" "$(arms_of "$m/p1" "$m/p2")" "$want"; }

FW_JOBS="${RED_JOBS:-4}"
# the store: the length not checked; a mount keeps the text; a long table keeps it
fw_par mut_rtl length  toc_store.sv "s/(last_addr + 27'd1) == {11'd0, txt_len}/1'b1/" "store"
fw_par mut_rtl mount   toc_store.sv 's/if (mount | over_txt) begin/if (over_txt) begin/' "store"
fw_par mut_rtl overtab toc_store.sv 's/if (mount | over_txt) begin/if (mount) begin/' "store"
# the copy loses the table's echo: the track table's numbers go blank
fw_par mut_fw  echo    cdtext.h 's/uint32_t tag = tc.echo << TOC_O_ECHO | tc.err << TOC_O_ERR,/uint32_t tag = 0,/' "skip"
# the rows never follow the track
fw_par mut_fw  track   cdtext.h 's/if (tr != ct.tr) ov_txts/if (ct.tr == ~0u) ov_txts/' "rows scroll draw"
# shown on anything that has text, a CD or not
fw_par mut_fw  notcd   cdtext.h 's/if (!(hdr \& TOC_H_TXT) || !(o->g \& OVG_CDDA))/if (!(hdr \& TOC_H_TXT))/' "vis"
# up without the status line
fw_par mut_fw  line    ov.h     's/(o->svis \&\& o->tvis ? 0u : OV_FR_TXT)/(o->tvis ? 0u : OV_FR_TXT)/' "rows vis"
# the scroll does not hold
fw_par mut_fw  hold    cdtext.h 's/? TXT_HOLD : TXT_STEP/? TXT_STEP : TXT_STEP/' "scroll"
# the scroll runs one past the end
fw_par mut_fw  past    cdtext.h 's/ct.max = m - 32u;/ct.max = m - 31u;/;s/ else if (at > l - 32u) at = l - 32u;//' "scroll"
# an absent track artist is not the album's
fw_par mut_fw  artist  cdtext.h 's/ct.off\[k + 1u\] - ct.off\[k\] == 1)) k = 1u;/0)) k = 1u;/' "rows draw"
# a big chunk of the copy in one pass
fw_par mut_fw  chunk   cdtext.h 's/#define TXT_CHUNK    5u/#define TXT_CHUNK    24u/' "pass"
# the drawing: bank 1 drawn as bank 0; a line too low
fw_par mut_rtl bank    ov_draw.sv "s/font_rom\[{tp_q\[7\], tp_q/font_rom[{1'b0, tp_q/" "draw"
fw_par mut_rtl top     ov_draw.sv "s/wire \[11:0\] yi   = v - y_inf;/wire [11:0] yi   = v - y_inf - 12'd1;/" "draw"
fw_par_wait
ls "$R"/*.bad >/dev/null 2>&1 && { echo "RESULT: FAIL (red)"; exit 1; }
echo "RESULT: PASS (red)"
