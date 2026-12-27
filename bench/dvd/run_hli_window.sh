#!/usr/bin/env bash
# Gate for "a sequence of authored HLI time windows must arm on the display
# schedule" (Scooby-Doo 2 whack-a-mole, 2026-09-14; docs/dvd_nav.md "A sequence
# of HLI windows is not a looping menu").
#
# nav_pci's promotion machinery was written for a LOOPING MENU that re-sends one
# HLI for ever. A disc that authors a SEQUENCE of windows -- each making ONE
# direction a hit and the other three a miss -- breaks it four ways, so the
# armed button set trailed (or ran ahead of) the picture and a correct press
# fired the wrong window's command.
#
# Every arm presses a direction at a display time and checks WHICH COMMAND
# FIRED -- the thing the player experiences -- never a signal the fix names:
#   [A]  the reported case: the monster's direction +300 ms must HIT, three leads
#   [B]  latency: the earliest press that hits, per monster window (<= 100 ms)
#   [C]  a wrong direction must fire ITS OWN command
#   [D]  a press BEFORE a window must serve the window still on screen, swept
#        over the lead -- the long one is what catches an early promotion
#   [E]  a seek landing mid-window has only continuations to arm from
#   [E2] a LOST ss=1 while a DIFFERENT window is armed
#   [F]  hli_ss=3 ("same buttons, CHANGED commands") must take effect
#   [J]  a pending window must not be displaced by a later schedulable one
#        (the 2026-08-05 Matrix rule, which the fix must not undo)
#   [I]  CONTROL, not a gate: the same round entered with a low entry clock
#        answers a press from the start -- what makes [G]'s number readable
#   [G]  measures the known residual: a round's FIRST window is fallback-timed
#
# nav_pci_tb runs too: this change touches the promotion timer, which every disc
# MENU depends on, so the menu suite is part of the gate rather than a separate
# chore. It is also the arm that owns the future-pending HORIZON (its T7 parks a
# pending 28.7 s ahead and requires the timer to rescue it).
#
# --red requires each mutation to fail EXACTLY the arms it should. A mutation
# caught by everything says nothing about which arm is load-bearing:
# The names are the RTL's (bench/dvd/ref/nav_pci_hw.sv); hli.h says the same in C.
#   M1  arm_is_cont disabled (the continuation re-park is back)   -> F
#   M2  arm_is_cont ignores WHICH window is on screen             -> E2
#   M3  hli_ss=3 suppressed as well                               -> F
#   M4  sched_outranks disabled (and the re-judge off)            -> A B F
#   M5  sched_outranks without its !nxt_pre guard                 -> J
#   M6  the second pending stage never filled                     -> A
#   M7  the future-pending guard disabled (early promotion)       -> D
#   M8  a window may sit in both the head and the queue (and the  -> F
#       re-judge off)
#   M9  the future guard unbounded (waits for ever)               -> nav_pci_tb
# ⚠ Several mutations land on [F]. That is measured, not tuned: [F] presses late
# in a long window, which is where a lost or duplicated commit shows up, and the
# three routes to it are genuinely different (re-park churn, outright
# suppression, a duplicate shifting back in).
#
#   bench/dvd/run_hli_window.sh          # GREEN arms   (~40 s)
#   bench/dvd/run_hli_window.sh --red    # GREEN + the mutations (~7 min)
set -u
cd "$(dirname "$0")/../.."
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
rc=0

pass()   { echo "  ok   $1"; }
failed() { echo "  FAIL $1"; rc=1; }

# The button decisions are firmware (dvd/fw/hli.h, docs/firmware_model.md 4n): the suites run
# dvd/nav_pci.sv with that C beside it (hli_sim.sh), and the mutations are made in the C.
source bench/dvd/hli_sim.sh
OUT=$TMP; source bench/dvd/par_arms.sh

# $1 = hli.h to use, $2 = label. Output lands in $TMP/$2.out.
run_tb() {
    hli_tb "$TMP/w_$2" hli_window_tb dvd/nav_pci.sv "$1" \
        || { echo "  compile failed ($2)"; tail "$TMP/w_$2/build.log"; return 2; }
    cp "$TMP/w_$2/sim.log" "$TMP/$2.out"
    grep -q "HLI_WINDOW_TB: ALL TESTS PASSED" "$TMP/$2.out"
}

# the menu regression suite, against the same hli.h
run_menu() {
    hli_tb "$TMP/m_$2" nav_pci_tb dvd/nav_pci.sv "$1" \
        || { echo "  compile failed ($2, nav_pci_tb)"; tail "$TMP/m_$2/build.log"; return 2; }
    cp "$TMP/m_$2/sim.log" "$TMP/$2.mout"
    grep -q "NAV_PCI_TB: ALL TESTS PASSED" "$TMP/$2.mout"
}

# the set of arm tags that reported an error, space-separated and sorted
arms_failed() {
    grep -o 'ERR \[[A-Z0-9]*' "$TMP/$1.out" 2>/dev/null \
        | sed 's/ERR \[//' | sort -u | tr '\n' ' ' | sed 's/ $//'
}

echo "== GREEN"
if run_tb dvd/fw/hli.h green; then
    pass "hli_window_tb over the real Scooby-Doo 2 whack-a-mole NAV packs"
    grep -E "^\[B\]|^\[G\]" "$TMP/green.out" | sed 's/^/       /'
else
    failed "hli_window_tb"
    grep -E "ERR|FAIL" "$TMP/green.out" | head
fi

if run_menu dvd/fw/hli.h green; then
    pass "nav_pci_tb (the menu suite: this change touches the promotion timer)"
else
    failed "nav_pci_tb"
    grep -E "ERR" "$TMP/green.mout" | head
fi

# The bench must be looking at real disc data, not a silently-absent fixture.
if grep -q "MONSTER btn" "$TMP/green.out"; then
    pass "fixture present: $(grep -c 'MONSTER btn' "$TMP/green.out") monster window(s) parsed out of it"
else
    failed "fixture missing or unparsed -- the bench skipped (regen it, see the tb header)"
fi

if [ "${1:-}" = "--red" ]; then
    echo "== RED (each mutation must fail EXACTLY its own arms)"
    # $1 label, $2 perl expression, $3 expected failing set ("menu" = nav_pci_tb)
    red() {
        local h="$TMP/h_$1/hli.h" got
        hli_mut "$TMP/h_$1" "$2" || { failed "$1 mutation did not apply (hli.h moved under it): $2"; return; }
        if [ "$3" = "menu" ]; then
            run_menu "$h" "$1"
            case $? in
              2) failed "$1 did not compile" ;;
              1) pass "$1 -> nav_pci_tb red" ;;
              *) failed "$1 expected nav_pci_tb to go red, it passed" ;;
            esac
            return
        fi
        run_tb "$h" "$1"
        if [ $? -eq 2 ]; then failed "$1 did not compile"; return; fi
        got=$(arms_failed "$1")
        if [ "$got" = "$3" ]; then pass "$1 -> [$got]"
        else failed "$1 expected [$3], got [$got]"; fi
    }

    # the re-judge at a re-anchor (issue #176), off: since dev-cellcmdhold7 it also takes a
    # round start's pending onto the new timeline, so either mechanism alone keeps M4's and
    # M8's arms green.
    NORJ='s/uint32_t ok = h->nxt\.ns &&/uint32_t ok = 0 \&\& h->nxt.ns \&\&/; s/if \(h->nx2\.v && h->nx2\.ns &&/if (0 \&\& h->nx2.v \&\&/'
    CONT='if \(h->armed && f\.ss == 2u && f\.sptm == h->h_sptm\) return;'
    par red M1 "s/$CONT//" "F"
    par red M2 "s/$CONT/if (h->armed \&\& f.ss == 2u) return;/" "E2"
    par red M3 "s/$CONT/if (h->armed \&\& f.ss != 1u \&\& f.sptm == h->h_sptm) return;/" "F"
    par red M4 "s/\(!h->nxt\.pre && f\.pre\) \|\| //; $NORJ" "A B F"
    par red M5 "s/\(!h->nxt\.pre && f\.pre\)/f.pre/" "J"
    par red M6 "s/else if \(d > 0 && /else if (0 \&\& /" "A"
    par red M7 "s/return hl_trusted\(h, st\) && h->nxt\.pre && \(int32_t\)\(stc - h->nxt\.sptm\) < 0/return 0/" "D"
    par red M8 "s/if \(h->nx2\.v && f\.sptm == h->nx2\.sptm\) h->nx2\.v = 0;//; $NORJ" "F"
    par red M9 "s/h->nxt\.sptm - stc < HLI_HORIZON/1/" "menu"
    join
fi

if [ $rc -eq 0 ]; then echo "run_hli_window: ALL GREEN"; else echo "run_hli_window: FAILED"; fi
exit $rc
