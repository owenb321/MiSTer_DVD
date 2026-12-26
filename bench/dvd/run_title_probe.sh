#!/usr/bin/env bash
# run_title_probe.sh — the Title key on a disc with no Title menu (audit 10b).
#
# With Disc Menus on, the mount probes the VMGM for an entry-2 (Title) PGC before
# nav_ready rises; emu.sv drops the Title key without one (libdvdnav vm_jump_menu,
# DVD Demystified 3rd ed. p. 9-26). See docs/dvd_vm.md "Title key on a disc with no
# Title menu".
#
# GREEN: iso_reader_titleprobe_tb (arms A-H) + the reader benches that mount with a
#        VMGI and Disc Menus on (iso_reader_bup_tb, iso_reader_vm_tb,
#        iso_reader_fpnone_tb, iso_reader_vmgm_tb, iso_reader_lu_tb)
#        + tools/check_title_key_wiring.py --red (the emu.sv / Main seam)
# RED  : mutated copies of the firmware (dvd/fw/rd_sel.h, rd_look.h, rd_jump.h) or the reader. Each must fail exactly its own arms.
#   T1  no-ok-latch     : a found entry never sets title_ok     -> A D2 F H
#   T2  miss-is-ok      : an exhausted scan sets title_ok       -> B D
#   T3a err-noput       : no PGCI_UT raises pgc_error            -> C
#   T3b err-badut       : a bad PGCI_UT raises pgc_error         -> C2
#   T3c err-nr0         : an empty PGCIT raises pgc_error        -> C3
#   T3d nr0-final2      : an empty PGCIT takes the linear-title
#                         fallback (dom is TT during the probe)  -> C3
#   T4  vatr-in-probe   : the probe writes the menu aspect       -> A B C2 C3 D D2 F H
#   T5  nav-early       : nav_ready rises before the probe        -> A B C C2 C3 D D2 F H
#                         (not G: a jump that lands mid-probe waits for it, §4k)
#   T6  no-lu-walk      : the probe takes LU[0], not the en unit -> D D2
#   T7  probe-always    : the probe runs with Disc Menus off     -> E
#   T8  malformed-not-ok: a malformed start hides the entry      -> H
#   T9  dom-vmgm        : the probe sets dom = VMGM              -> A B C C2 C3 D D2 F H
#   T10 bup-skip        : the probe's VMGI read is not gated     -> F
#   T11 no-finish       : the probe's end leaves nav_ready low   -> A B C C2 C3 D D2 F G H I
#   T12 probed-never    : vmgm_probed never set                  -> A B C C2 C3 D D2 F H
#   T13 jump-fallback   : a command jump's miss takes SRP[1]     -> G
#   T14 dvdvideo-menus  : dvd_video only with Disc Menus on      -> E
#   T15 dvdvideo-stuck  : dvd_video never clears at a mount      -> I
#
# Usage: bench/dvd/run_title_probe.sh [--red]
set -u
cd "$(dirname "$0")/../.."
RED=0; [ "${1:-}" = "--red" ] && RED=1
RD="dvd/dvd_iso_reader.sv"
TB="bench/dvd/iso_reader_titleprobe_tb.sv"
OUT=".sim/title_probe"; mkdir -p "$OUT"
fail=0
source bench/dvd/par_arms.sh

# run <name> <pass-string> <tb> <rtl...>
run() {
    local name=$1 pass=$2 tb=$3; shift 3
    if iverilog -g2012 -y dvd -Y .sv -o "$OUT/$name" "$@" "$tb" 2>"$OUT/$name.build"; then
        if timeout 900 vvp -n "$OUT/$name" > "$OUT/$name.log" 2>&1 && grep -q "$pass" "$OUT/$name.log"; then
            echo "  PASS $name"
        else
            echo "  FAIL $name"; grep -E "FAIL|TIMEOUT|FATAL" "$OUT/$name.log" | head -20; fail=1
        fi
    else
        echo "  FAIL $name (build)"; sed 's/^/      /' "$OUT/$name.build" | head -20; fail=1
    fi
}

echo "== GREEN =="
par run probe  "ISO_READER_TITLEPROBE_TB: ALL TESTS PASSED" $TB $RD
par run bup    "ISO_READER_BUP_TB: ALL TESTS PASSED"    bench/dvd/iso_reader_bup_tb.sv $RD
par run vm     "ISO_READER_VM_TB: ALL TESTS PASSED"     bench/dvd/iso_reader_vm_tb.sv $RD
par run fpnone "ISO_READER_FPNONE_TB: ALL TESTS PASSED" bench/dvd/iso_reader_fpnone_tb.sv $RD
par run vmgm   "ISO_READER_VMGM_TB: ALL TESTS PASSED"   bench/dvd/iso_reader_vmgm_tb.sv $RD
par run lu     "ISO_READER_LU_TB: ALL TESTS PASSED"     bench/dvd/iso_reader_lu_tb.sv $RD
join
grep -E 'PASS$' "$OUT/probe.log" | sed 's/^/    /'
# emu.sv has no bench: the reader -> key gate -> telemetry -> Main seam is read out
# of the files
if python3 tools/check_title_key_wiring.py --red > "$OUT/wiring.log" 2>&1; then
    echo "  PASS check_title_key_wiring (+ its red self-test)"
else
    echo "  FAIL check_title_key_wiring"; sed 's/^/      /' "$OUT/wiring.log"; fail=1
fi

if [ $RED -eq 1 ]; then
    echo "== RED (each mutation must fail exactly its arms) =="
    # mutate <name> <expected arms> <perl -0 substitution>
    mutate() {
        local name=$1 want=$2 expr=$3
        local src="$OUT/$name.sv"
        perl -0pe "$expr" "$RD" > "$src"
        if cmp -s "$RD" "$src"; then
            echo "  FAIL $name: the substitution matched nothing (mutation is stale)"; fail=1; return
        fi
        if ! iverilog -g2012 -y dvd -Y .sv -o "$OUT/$name" "$src" "$TB" 2>"$OUT/$name.build"; then
            echo "  FAIL $name (build)"; sed 's/^/      /' "$OUT/$name.build" | head; fail=1; return
        fi
        timeout 900 vvp -n "$OUT/$name" > "$OUT/$name.log" 2>&1
        local got
        got=$(grep -oE "^FAIL [A-I][23]?[: ]" "$OUT/$name.log" | awk '{print $2}' | sed 's/:$//' \
              | sort -u | tr '\n' ' ' | sed 's/ $//')
        if [ "$got" = "$want" ]; then
            echo "  ok   $name -> fails [$got]"
        else
            echo "  FAIL $name: failed [$got], expected [$want]"; fail=1
        fi
    }
    # mutatefw <name> <expected arms> <a dvd/fw file> <sed expression>: a decision that
    # moved to the firmware (phase 3 job 3, dvd/fw/rd_look.h), built by bench/dvd/fw_mut.sh
    mutatefw() {
        local name=$1 want=$2 file=$3 expr=$4 out defs
        if ! out=$(bench/dvd/fw_mut.sh "$OUT/$name.fw" "$file" "$expr"); then
            echo "  FAIL $name: firmware mutant not built (stale anchor or build error)"; fail=1; return
        fi
        mapfile -t defs <<< "$out"
        if ! iverilog -g2012 "${defs[@]}" -y dvd -Y .sv -o "$OUT/$name" "$RD" "$TB" 2>"$OUT/$name.build"; then
            echo "  FAIL $name (build)"; sed 's/^/      /' "$OUT/$name.build" | head; fail=1; return
        fi
        timeout 900 vvp -n "$OUT/$name" > "$OUT/$name.log" 2>&1
        local got
        got=$(grep -oE "^FAIL [A-I][23]?[: ]" "$OUT/$name.log" | awk '{print $2}' | sed 's/:$//' \
              | sort -u | tr '\n' ' ' | sed 's/ $//')
        if [ "$got" = "$want" ]; then
            echo "  ok   $name -> fails [$got]"
        else
            echo "  FAIL $name: failed [$got], expected [$want]"; fail=1
        fi
    }
    ALLVM="A B C C2 C3 D D2 F H"
    # an "error" from the probe: it still finishes (nav_ready rises), with pgc_error
    ERR='{ r->s.probe = 0; RD_W(0x15u) = 3u; lk_go(r, GO_DONE_ERR); }'
    par mutatefw T1_no_ok_latch "A D2 F H" rd_sel.h \
        's/if (title) RD_W(W_NAV) = NAV_TITLE;//; s/= title | NAV_PROBED/= (title \& 0u) | NAV_PROBED/'
    par mutatefw T2_miss_is_ok "B D" rd_look.h \
        's/sl_probed(r, 0);                       \/\* no Title entry \*\//sl_probed(r, NAV_TITLE);/'
    par mutatefw T3a_err_noput "C" rd_jump.h \
        "s/p > PTR_MAX) lk_miss(r);/p > PTR_MAX) $ERR/"
    par mutatefw T3b_err_badut "C2" rd_look.h \
        "/if (nlu == 0 ||/,/return;/s/lk_miss(r);/$ERR/"
    par mutatefw T3c_err_nr0 "C3" rd_look.h \
        "/if (l->dom != DOM_TT || LK_PROBE(l))/,/else/s/lk_miss(r);/$ERR/"
    par mutatefw T3d_nr0_final2 "C3" rd_look.h \
        's/if (l->dom != DOM_TT || LK_PROBE(l))/if (l->dom != DOM_TT)/'
    par mutatefw T4_vatr_in_probe "A B C2 C3 D D2 F H" rd_jump.h \
        's/if (!r->s.probe) {/if (1) {/'
    par mutatefw T5_nav_early "A B C C2 C3 D D2 F H" rd_sel.h \
        's/{ s->probe = 1; sl_open/{ s->probe = 1; RD_W(W_NAV) = NAV_READY; sl_open/'
    par mutatefw T6_no_lu_walk "D D2" rd_look.h \
        's/if (nlu == 1u) { lk_pit_at(r, lu0); return; }/if (nlu == 1u || LK_PROBE(\&r->l)) { lk_pit_at(r, lu0); return; }/'
    par mutatefw T7_probe_always "E" rd_sel.h \
        's/if (vm \&\& s->vmgi != 0) {/if (s->vmgi != 0) {/'
    par mutatefw T8_malformed_not_ok "H" rd_look.h \
        's/if ((e \& 0x80u) \&\& (e \& 15u) == LK_ENTRY(l)) { sl_probed/if ((e \& 0x80u) \&\& (e \& 15u) == LK_ENTRY(l) \&\& (st >> 21) == 0) { sl_probed/'
    par mutatefw T9_dom_vmgm "$ALLVM" rd_sel.h \
        's/{ s->probe = 1; sl_open/{ s->probe = 1; RD_W(W_FPNONE) = 0; sl_open/'
    par mutatefw T10_bup_skip "F" rd_sel.h \
        's/int ok = sl_magic(s->kind);/int ok = s->probe || sl_magic(s->kind);/'
    par mutatefw T11_no_finish "A B C C2 C3 D D2 F G H I" rd_sel.h \
        's/title | NAV_PROBED | NAV_READY/title | NAV_PROBED/'
    par mutatefw T12_probed_never "$ALLVM" rd_sel.h \
        's/title | NAV_PROBED | NAV_READY/title | NAV_READY/'
    # the OSD's Save State page (2026-10-30): dvd_video is VIDEO_TS.IFO, per mount
    par mutate T14_dvdvideo_menus "E" \
        's/assign dvd_video = vmgi_found;/assign dvd_video = vmgi_found \&\& vm_mode;/'
    par mutate T15_dvdvideo_stuck "I" \
        's/assign dvd_video = vmgi_found;/assign dvd_video = 1\x27b1;/'
    par mutatefw T13_jump_fallback "G" rd_look.h \
        's/else { l->scan = 0; l->scan_title = 0; l->srp_i = 0; }/else { l->scan = 0; l->scan_title = 0; l->srp_i = 1; }/'
    join
fi

if [ $fail -eq 0 ]; then
    echo "RUN_TITLE_PROBE: ALL PASS"
else
    echo "RUN_TITLE_PROBE: FAILURES"; exit 1
fi
