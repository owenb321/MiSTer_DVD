#!/usr/bin/env bash
# run_bup.sh — the IFO header gate and .BUP fallback (audit item 8).
#
# An IFO whose sector 0 lacks "DVDVIDEO-VMG"/"DVDVIDEO-VTS" is re-read from its
# .BUP (libdvdnav's ifoOpenVMGI/ifoOpenVTSI rule); a bad BUP, or none, leaves the
# IFO parsed exactly as before. See docs/dvd_nav.md "IFO header gate and .BUP
# fallback".
#
# GREEN: iso_reader_bup_tb (arms A-I) + the reader benches that share the gated
#        reads: iso_reader_tmap_tb, iso_reader_vmgm_tb, iso_reader_ifo_tb,
#        iso_reader_vm_tb
#        + tools/check_bup_wiring.py --red (the emu.sv / Main telemetry seam)
# RED  : mutants of the firmware (dvd/fw/rd_sel.h and rd_mount.h; the gate was RTL until
#        phase 3 job 8, docs/firmware_model.md §4k). Each must fail exactly its own arms.
#   R1  no-compare     : the magic compare never fires          -> B C D E F G H I
#   R2  bup0           : the "a BUP exists" guard is dropped    -> E (reads LBA 0)
#   R3  pend-any       : a pending BUP joins any VTS's group    -> E
#   R4  row-field      : the table's .BUP from the wrong field  -> D I
#   R5  retry-ifo      : the retry re-reads the IFO, not the BUP-> B C D F G H I
#   R6a no-commit-vmg  : the VMGI base stays on the IFO         -> C
#   R6b no-commit-best : the Auto title base stays on the IFO   -> B G H I
#                        (I: a title jump's pick is the same register since job 8)
#   R6c no-commit-mnu  : the VTSM base stays on the IFO         -> D
#   R7  no-revert      : a bad BUP is parsed instead of the IFO -> F
#   R8  ten-bytes      : only magic bytes 0-9 compared          -> F G H
#   R9  any-kind       : a VTS IFO may carry the VMG letters    -> H
#   (R10 chk-stuck, a gate left armed after its read, went with the RTL gate: the C asks
#    for a gated open one read at a time and has no armed state to leave behind)
#   R11a no-flag-vmg   : ifo_bup_vmg never set                  -> C
#   R11b no-flag-vts   : ifo_bup_vts never set                  -> B D G H I
#   R11c no-flag-nobup : ifo_nogood not set when there is no BUP-> E
#   R11d no-flag-rev   : ifo_nogood not set on a revert         -> F
#
# Usage: bench/dvd/run_bup.sh [--red]
set -u
cd "$(dirname "$0")/../.."
RED=0; [ "${1:-}" = "--red" ] && RED=1
RD="dvd/dvd_iso_reader.sv"
TB="bench/dvd/iso_reader_bup_tb.sv"
OUT=".sim/bup"; mkdir -p "$OUT"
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
par run bup   "ISO_READER_BUP_TB: ALL TESTS PASSED"  $TB $RD
par run tmap  "ISO_READER_TMAP_TB: ALL TESTS PASSED" bench/dvd/iso_reader_tmap_tb.sv $RD
par run vmgm  "ISO_READER_VMGM_TB: ALL TESTS PASSED" bench/dvd/iso_reader_vmgm_tb.sv $RD
par run ifo   "ISO_READER_IFO_TB: ALL TESTS PASSED"  bench/dvd/iso_reader_ifo_tb.sv $RD
par run vm    "ISO_READER_VM_TB: ALL TESTS PASSED"   bench/dvd/iso_reader_vm_tb.sv $RD
join
grep -E 'PASS$' "$OUT/bup.log" | sed 's/^/    /'
# (iso_reader_atmos_tb, a real VMGI/VTSI with BUPs, is NOT run here: it fails on
#  main too -- "PGC13 not loaded" -- so it cannot gate this. run_reader_regress.sh
#  proves this branch leaves its trace bit-identical.)
# emu.sv has no bench: the reader -> telemetry -> Main seam is read out of the files
if python3 tools/check_bup_wiring.py --red > "$OUT/wiring.log" 2>&1; then
    echo "  PASS check_bup_wiring (+ its red self-test)"
else
    echo "  FAIL check_bup_wiring"; sed 's/^/      /' "$OUT/wiring.log"; fail=1
fi

if [ $RED -eq 1 ]; then
    echo "== RED (each mutation must fail exactly its arms) =="
    # mutatefw <name> <expected arms> <a dvd/fw file> <sed expression> (bench/dvd/fw_mut.sh)
    mutatefw() {
        local name=$1 want=$2 file=$3 expr=$4 out defs got
        if ! out=$(bench/dvd/fw_mut.sh "$OUT/$name.fw" "$file" "$expr"); then
            echo "  FAIL $name: firmware mutant not built (stale anchor or build error)"; fail=1; return
        fi
        mapfile -t defs <<< "$out"
        if ! iverilog -g2012 "${defs[@]}" -y dvd -Y .sv -o "$OUT/$name" "$RD" "$TB" 2>"$OUT/$name.build"; then
            echo "  FAIL $name (build)"; sed 's/^/      /' "$OUT/$name.build" | head; fail=1; return
        fi
        timeout 900 vvp -n "$OUT/$name" > "$OUT/$name.log" 2>&1
        got=$(grep -oE "^FAIL [A-I]:" "$OUT/$name.log" | awk '{print $2}' | sed 's/:$//' \
              | sort -u | tr '\n' ' ' | sed 's/ $//')
        if [ "$got" = "$want" ]; then
            echo "  ok   $name -> fails [$got]"
        else
            echo "  FAIL $name: failed [$got], expected [$want]"; fail=1
        fi
    }
    par mutatefw R1_no_compare "B C D E F G H I" rd_sel.h \
        's/int ok = sl_magic(s->kind);/int ok = 1 | sl_magic(s->kind);/'
    par mutatefw R2_bup0 "E" rd_sel.h 's/bup != 0 \&\& bup != \*own/bup != *own/'
    par mutatefw R3_pend_any "E" rd_mount.h \
        's/o_bup_vts == vts ? o_bup : 0;/o_bup_vts != 0xFFFFu ? o_bup : 0;/'
    par mutatefw R4_row_field "D I" rd_mount.h \
        's/row\[m->grp_vts\].bup  = m->grp_bup;/row[m->grp_vts].bup  = m->grp_mblk;/'
    par mutatefw R5_retry_ifo "B C D F G H I" rd_sel.h 's/RD_READ = bup;/RD_READ = *own;/'
    par mutatefw R6a_no_commit_vmg "C" rd_sel.h 's/\*own = bup;/if (s->kind != IFO_VMG) *own = bup;/'
    par mutatefw R6b_no_commit_best "B G H I" rd_sel.h 's/\*own = bup;/if (s->kind != IFO_TT) *own = bup;/'
    par mutatefw R6c_no_commit_mnu "D" rd_sel.h 's/\*own = bup;/if (s->kind != IFO_MNU) *own = bup;/'
    par mutatefw R7_no_revert "F" rd_sel.h 's/if (!ok) {  *\/\* no better/if (0) { \/* no better/'
    par mutatefw R8_ten_bytes "F G H" rd_sel.h \
        's/RD_PBU(8) == (kind.*$/(RD_PBU(8) \& (kind ? 0xFFFFu : 0xFFFFu)) == C4(45, 86, 0, 0);/'
    par mutatefw R9_any_kind "H" rd_sel.h \
        's/RD_PBU(8) == (kind/(RD_PBU(8) == C4(45, 86, 77, 71) || RD_PBU(8) == (kind/; /RD_PBU(8)/s/;$/);/'
    par mutatefw R11a_no_flag_vmg "C" rd_sel.h 's/#define BUPF_VMG   1u/#define BUPF_VMG   0u/'
    par mutatefw R11b_no_flag_vts "B D G H I" rd_sel.h 's/#define BUPF_VTS   2u/#define BUPF_VTS   0u/'
    par mutatefw R11c_no_flag_nobup "E" rd_sel.h 's/if (!ok) RD_W(W_BUPF) = BUPF_BAD;/if (!ok) RD_W(W_BUPF) = 0u;/'
    par mutatefw R11d_no_flag_rev "F" rd_sel.h '/no better/,/RD_READ/s/BUPF_BAD/0u/'
    join
fi

if [ $fail -eq 0 ]; then
    echo "RUN_BUP: ALL PASS"
else
    echo "RUN_BUP: FAILURES"; exit 1
fi
