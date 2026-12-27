# hli_sim.sh -- sourced by the gates that bench nav_pci: build and run a testbench of
# dvd/nav_pci.sv with its firmware half (dvd/fw/hli.h, native: tools/hli_host.c) on its window.
#   hli_tb <dir> <tb name> [nav_pci.sv] [hli.h]   -> <dir>/sim.log; rc 0 = ran, 2 = no build
#     The fallback timer is scaled to each bench's compressed clock (HLI_FB=<cycles> overrides).
#   hli_mut <dir> <perl expr>                     -> <dir>/hli.h, rc 1 if nothing changed
# Verilator only: the coroutine is DPI, and these suites drive no X on purpose.
hli_tb() {
    local d=$1 tb=$2 rtl=${3:-dvd/nav_pci.sv} h=${4:-dvd/fw/hli.h} root cf
    root=$(pwd); mkdir -p "$d"
    case $h in /*) ;; *) h="$root/$h";; esac
    cf="-DHLI_H='\"$h\"'"
    local fb=${HLI_FB:-}
    [ -z "$fb" ] && case $tb in nav_pci_tb) fb=300;; hli_window_tb) fb=90000;; esac
    [ -n "$fb" ] && cf="$cf -DHLI_FALLBACK=${fb}u"
    verilator --binary --timing -j 2 -Wno-fatal -Wno-lint -Wno-style --x-initial unique --x-assign unique \
        -CFLAGS "$cf" --top-module "$tb" -Mdir "$d/obj" "$rtl" "bench/dvd/$tb.sv" "$root/tools/hli_host.c" \
        >"$d/build.log" 2>&1 || return 2
    timeout 1200 "$d/obj/V$tb" +verilator+rand+reset+2 ${HLI_ARGS:-} >"$d/sim.log" 2>&1
    return 0
}
hli_mut() { mkdir -p "$1"; perl -0pe "$2" dvd/fw/hli.h >"$1/hli.h"; ! cmp -s dvd/fw/hli.h "$1/hli.h"; }
