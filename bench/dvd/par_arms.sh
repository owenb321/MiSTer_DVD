# par_arms.sh -- source it: run a gate's independent arms side by side, report in order.
#
#   source bench/dvd/par_arms.sh          (needs $OUT, a directory)
#   par <function or command> <args...>   start one arm (at most $JOBS at a time)
#   join                                  wait, print every arm's output in start order,
#                                         set fail=1 and rc=1 if any arm set either
#
# An arm runs in a subshell, so it must write only its own files under $OUT. JOBS defaults to
# 6: enough to cut a --red run to its longest arm or two, few enough that no arm reaches its
# runner's `timeout` on a loaded machine (CLAUDE.md: a cut-off mutant drops its last FAILs).
JOBS=${JOBS:-6}; parn=0
par() {
    while [ "$(jobs -rp | wc -l)" -ge "$JOBS" ]; do wait -n; done
    parn=$((parn+1)); rm -f "$OUT/res.$parn.ok"
    ( fail=0; rc=0; "$@"; [ "$fail$rc" = 00 ] && : > "$OUT/res.$parn.ok" ) > "$OUT/res.$parn" 2>&1 &
}
join() {
    local k
    wait
    for ((k=1; k<=parn; k++)); do
        cat "$OUT/res.$k"; [ -f "$OUT/res.$k.ok" ] || { fail=1; rc=1; }
    done
    parn=0
}
