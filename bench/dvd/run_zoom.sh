#!/usr/bin/env bash
# run_zoom.sh -- Aspect Ratio = Zoom (docs/wide_zoom.md): dvd/zoom_ctl.sv with the subtitle
# mover (zoom_ctl_tb), the Aspect button's four values (aspect_ctl_tb) and emu.sv's wiring
# (tools/check_zoom_wiring.py). --red: each mutation must fail exactly its own arms.
set -u
cd "$(dirname "$0")/../.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
sim() {  # zoom_ctl source -> $T/log, rc
    iverilog -g2012 -o "$T/sim" "$1" dvd/sub_anchor.sv bench/dvd/zoom_ctl_tb.sv > "$T/log" 2>&1 \
        && vvp -n "$T/sim" > "$T/log" 2>&1 && grep -q '^PASS zoom_ctl_tb' "$T/log"
}
asp() {  # aspect_ctl source
    iverilog -g2012 -o "$T/asp" "$1" bench/dvd/aspect_ctl_tb.sv > "$T/log" 2>&1 \
        && vvp -n "$T/asp" > "$T/log" 2>&1 && grep -q 'ALL TESTS PASSED' "$T/log"
}
wire() { python3 tools/check_zoom_wiring.py "$1" > "$T/log" 2>&1; }
ok()  { echo "  PASS $1"; }
bad() { echo "  FAIL $1"; tail -8 "$T/log" | sed 's/^/      /'; fail=1; }
echo "== GREEN"
sim dvd/zoom_ctl.sv && ok zoom_ctl_tb || bad zoom_ctl_tb
asp dvd/aspect_ctl.sv && ok aspect_ctl_tb || bad aspect_ctl_tb
wire dvd/emu.sv && ok check_zoom_wiring || bad check_zoom_wiring
red() {  # name checker file sed arms...
    local name=$1 chk=$2 src=$3 prog=$4; shift 4
    sed "$prog" "$src" > "$T/mut.sv"
    if cmp -s "$src" "$T/mut.sv"; then echo "  FAIL $name: mutation did not apply"; fail=1; return; fi
    if $chk "$T/mut.sv"; then echo "  FAIL $name: passed"; fail=1; return; fi
    local seen; seen=$(grep -oE 'FAIL \[[a-z]+\]|FAIL A[0-9]' "$T/log" | sed -E 's/FAIL \[?([a-zA-Z0-9]+)\]?/\1/' | sort -u | tr '\n' ' ')
    if [ "$seen" = "$* " ]; then echo "  PASS $name (failed as it must: $seen)"
    else echo "  FAIL $name: wanted [$*], saw [$seen]"; head -3 "$T/log"; fail=1; fi
}
if [ "${1:-}" = "--red" ]; then
    echo "== RED"
    Z=dvd/zoom_ctl.sv; E=dvd/emu.sv
    red "R1 a quarter cut"            sim $Z "s/h\[11:3\]}/h[11:2]}/;s/{3'd0/{2'd0/" frame rows        # the subtitles follow its own cut
    red "R2 the last row cut"         sim $Z "s/(v_pos > bot)/(v_pos >= bot)/" frame rows
    red "R3 applies at once"          sim $Z "s/if (frame) begin/if (1'b1) begin/" frame
    red "R4 ok ignored"               sim $Z "s/sel & ok & /sel \& /" off
    red "R5 sel ignored"              sim $Z "s/<= sel & ok/<= ok/" frame off
    red "R6 no hold after buttons"    sim $Z "s/held <= HOLD;/held <= 12'd0;/" btns menu
    red "R7 the hold survives deselecting" sim $Z "s/if (!sel)  /if (1'b0)  /" btns
    red "R8 the hold never ends"      sim $Z "s/held <= held - 12'd1;/held <= held;/" btns menu
    red "R10 a menu's buttons start the hold" sim $Z "s/if (!ok)  /if (1'b0)  /" menu
    red "R11 they never become the film's" sim $Z "s/stale <= stale - 8'd1;/stale <= stale;/" menu
    red "R9 the button has three values" asp dvd/aspect_ctl.sv "s/wire \[1:0\] ar_next = .*/wire [1:0] ar_next = (ar_t == 2'd2) ? 2'd0 : ar_t + 2'd1;/" A1 A2 A3   # A2, A3 start from the wrapped value
    red "W1 option dropped"           wire $E 's/,16:9,Zoom;"/,16:9;"/' osd
    red "W2 16:9 content zoomed"      wire $E "s/ & ~ar_wide_auto_eff &\$/ \&/" gate
    red "W3 menus zoomed"             wire $E "s/~(menus_on & menu_active) & ~vcd_menu/~vcd_menu/" gate
    red "W4 480i zoomed"              wire $E "s/media_seen & ~interlaced_eff/media_seen/" gate
    red "W5 buttons ignored"          wire $E "s/\.btns  (in_title_hli | sp_menu_early)/.btns  (1'b0)/" btns
    red "W6 scaler told 4:3"          wire $E "s/zoom_on ? 1'b1 :/zoom_on ? 1'b0 :/" aspect
    red "W7 DE not cut"               wire $E "s/core_pixel_en & ~zoom_cut;/core_pixel_en;/" de
    red "W8 HUD on the full picture"  wire $E "s/zoom_on ? zoom_hpic : //" hud
    red "W9 subtitles not moved"      wire $E "s/ & ~sp_map_en) | zoom_on;/ \& ~sp_map_en);/" sub
fi
if [ $fail = 0 ]; then echo "PASS run_zoom"; else echo "FAIL run_zoom"; exit 1; fi
