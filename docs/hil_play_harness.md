# Real-time play-and-measure harness

**Status:** 🔧 host side working end to end on the rig with the capture card (2026-10-23).
The nav event FIFO (fabric) is merged, fitted and ✅ drains on the board (2026-10-23): "Nav event FIFO (fabric)" below.
**Tools:** `tools/disc_timing.py`, `tools/hil_play.py`, `tools/hil_timeline.py`.
**Built for:** issue #176 (Mad Dog McCree). Every fix there needed another round of the
maintainer play-testing by hand, and each round found a timing problem that the bench
sims and the NAV-packet replays had not predicted.

The harness plays an interactive disc on the real board in real time. It fires inputs at
chosen moments and records the capture card. Then it puts the captured pictures, the
captured audio, the core's telemetry, the presses and the disc's authored timing on one
clock and scores the outcome. Operating notes are in `.claude/skills/hil-testing/SKILL.md`
and the rig mechanics in `docs/hil_harness.md`.

## Decisions and why

| Decision | Why | Rejected |
|---|---|---|
| Timed presses are decided **on the board** by a Python agent. The host only deploys, records and analyses. | An ssh round trip is 1–2 s and the capture is ~0.13 s behind, so a press that must land within ±30 ms of a picture cannot be steered from the host. The agent fires within 15–30 ms of plan. | Host-side vision loop for timed shots. It is kept for slow navigation and checks only. |
| **The capture is the judge.** Scoring (which branch, pictures shown, audio present) comes from the recording. | It is the only thing that sees what a player sees, and it needs nothing inside the core. So it scores every build alike, including v0.9.1 and the earlier dev builds that predate any instrument. An A/B is only fair if both arms are measured the same way. | Scoring from new telemetry. That cannot measure the controls. |
| **Telemetry and the nav FIFO are the explanation** (why a branch was taken, when buttons went live). | One-cycle events (cell-command dispatch, button activation) are invisible to 20 ms snapshots, and only an STC-stamped FIFO keeps their order. | Eight more snapshot words. They are fine for navigation but lose pulses. |
| **Reference = the authored windows** (`hli_s_ptm`/`e_ptm`, the cell command). | They are the contract. Mad Dog was authored against set-top players that honour them, and the maintainer hits every window on one. | A libdvdnav capture. It only adds one implementation's choices about what the spec leaves open: answering buttons on NAV read (where `EARLY_LEAD` came from) and the command at the read end. Those are exactly what is suspected wrong, and its timing depends on host buffering. A short set-top recording is the tie-break if a scene contradicts its authored window. |
| **Navigate by playing the disc's own flow**, closed on telemetry predicates. | GPRM state (lives, branch history) is part of the scene. A direct VM jump would reach a different scene from the one a player reaches. | Debug "goto VTS/PGC" commands. Blind timed key sequences, which were fragile. |

## The three clocks and how they are tied

| Stream | Clock | How it reaches host wall time |
|---|---|---|
| Capture frames and samples | host wall time | `ffmpeg -f v4l2 -ts mono2abs … -copyts` (and Pulse's own wall stamps). The container PTS **is** host time, at 1 ms resolution. ⚠ `-t` must be given per input: an output `-t` with `-copyts` writes an empty file. |
| Telemetry rows, presses, agent events | board `CLOCK_MONOTONIC` | 15 ping-pongs over the agent's ssh stdin/stdout before the scenario. The lowest-RTT one sets the offset, with an uncertainty of RTT/2. Measured RTT is 0.9–1.1 ms on the LAN, so ±0.5 ms. |
| Disc PTS | MPEG PTS of the picture on screen | `hil_timeline.py align` identifies every captured frame's (cell, PTS) by matching it against thumbnails decoded from the cell's own sectors. |

**Capture latency** (`report`, per run): for picture k after the agent's `base`, the board
time its pickup counter reached k is set against the capture time that picture first
appeared. The first run measured a median of **0.129 s** (IQR 0.115–0.145 s over 299
pictures). That figure spans the core's pickup→pins delay *and* the card, so removing it
gives the picture the core had picked up at a press. That is the core's own "now", which
is what button timing is judged against, not what a viewer's eye saw at that moment.

## Picture identification (`hil_timeline.py align`)

- **Reference:** each cell's sector range (`disc_timing.py`) is cut out of the image and
  decoded by ffmpeg into 48×32 grey thumbnails stamped with their MPEG PTS (`-copyts`).
  Cells are kept apart because the PTS restarts at most Mad Dog joins.
- **Capture:** the active picture is found by `cropdetect` majority vote. The core
  pillarboxes 4:3 inside the raster: two captures measured 532×480 at x=94 and 528×480
  at x=98, so the area is detected rather than hard-coded. A central band of it is compared, clear of overscan, the HUD blocks in the
  top-left and the transport bar.
- **Match:** normalised correlation of every capture frame against every reference
  picture. Among matches within 0.01 of the best, the one that continues the previous
  frame wins. That tie-break exists because hit and miss branches share footage; without
  it, two identical cells flicker.
- **Saying "nothing":** below `--min-score` (0.80) a frame is `cell: null`, never the
  nearest guess. A uniform frame is `flat`. `margin` (best minus the best match at least
  3 pictures away) marks static shots whose PTS is uncertain. Pace measurements use only
  frames with margin > 0.02.

## What `report` measures

- **Junctions:** the last picture shown of the old cell against its last decoded
  reference picture ("unshown" = authored but never displayed), the gap, and the first
  picture of the new cell.
- **Pace steps:** within a cell, a step of more than 0.1 s in `t − pts` between
  consecutive confident matches. Up is a stall (a picture held), down is a skip (pictures
  never shown).
- **Audio:**
  - The A/V offset comes from envelope correlation against the reference audio, placed
    by the video mapping. It includes the capture chain's own skew; `lipsync_measure.py`
    calibrates that separately.
  - Every stretch where the reference cell is loud (> −35 dB) and the capture is silent
    (< −60 dB) is listed, flagged **EXACT ZERO** when the capture holds digital zero.
    That is the saloon's "gunshot missing" signature.
  - Self-test: one muted second in a real capture is reported as EXACT ZERO, and only
    there.
- **Presses:** each tap placed on the picture the core had picked up.

## Scenario format (`hil_play.py`)

See the docstring. Steps are `wait` (a Python predicate over the newest telemetry
sample: `live`, `menu`, `pause`, `still`, `pictures`, `aud_frames`, and `nav` once the
FIFO exists), `sleep`, `key`, `key` + `at_pts` (the picture-count fit inherited from
`hil_shot_sweep.py`), `base`, and `mark`.
- `"$NAME"` values are filled in by `sweep --vary NAME=a,b,c`.
- `--rbf` is repeated to A/B builds.
- Keep scenarios with a board image path out of the repo: the path names a share layout,
  and it differs between rigs.

Runs go to `tools/streams/hil_runs/<time>/` unless `--out` says otherwise. That directory is
gitignored and on disk. ⚠ Don't point runs at a RAM-backed `/tmp`: the capture is
~3 MB/s, so an autoplayed game is several GB. Twelve trials filled 8.7 GB of a 16 GB
tmpfs before this default existed.

Taps go through the key daemon's FIFO as single `key <code> 30` writes; the queued `keys`
command costs 170 ms per key. Launch aborts if this launch's `mount result` line says
FAILED. A failed mount still tells the core a disc arrived, which otherwise shows up as a
confusing timeout.

## Rigs

- The capture card is on one rig only, the maintainer's (marked `"capture": true` in
  `tools/.mister_rigs.json`, gitignored). Use it only when the maintainer says so; the
  other rig has no capture path.
- After a reboot, the rig's CIFS share must be remounted with its own
  `Scripts/cifs_mount.sh`.
- The share layout differs between rigs (`cifs/DVD/...` vs `cifs/games/DVD/...`).
- Check `mister.py state` first, announce to peer sessions, and `mister.py restore` after.

## Findings so far

- **v0.9.1, first shootout, Select at 36.1:** HIT (cell 2 → 3 → 6), matching the hand
  table in `docs/dvd_nav.md`.
- **v0.9.1 cuts command-driven cell ends.** At cell 2→3 and 3→6, the last 0.167 s
  (5 pictures) of the cell never reaches the screen; cell 2's last decoded picture is
  37.518 and the last shown is 37.351. The seamless 1→2 junction is complete. This is
  consistent with the pre-#176 cell command running at the reader's cell end.

- **Overlay ladder, first shootout, no shot.** Debug Overlay block #1 was read from the
  capture; authored window 35.549–37.518:

  | Build | Buttons live at (PTS on screen) | vs `hli_s_ptm` | Dead at |
  |---|---|---|---|
  | v0.9.1 | 35.483 | −0.067 s | 37.351 |
  | hold1 | 35.483 | −0.067 s | 37.351 |
  | hold2 / hold3 / hold4 / hold5 | 34.448 / 34.415 / 34.448 / 34.415 | ≈ −1.1 s | 37.351 |

  `EARLY_LEAD` is visible on screen. **Block #1 means "drawn", not "scored":** v0.9.1
  shows the buttons live up to 37.351 yet misses a shot at 37.3, because its cell command
  took its verdict earlier. Only the FIFO's `CELL_CMD` gives the verdict time.
- **Every PTS-restart junction loses 5+1 pictures, on every build.** The outgoing cell's
  last 0.167 s and the incoming cell's first picture are never displayed, and the gap on
  screen is one frame, so they are skipped, not delayed. The continuous-PTS junction loses
  nothing. It is pre-existing (v0.9.1 has it) and is a separate defect from #176. It cuts
  the tail of every window that runs to its cell's end: about 18 % of VTS 15 cell 2's
  0.93 s window.
- **The FIFO on the board, against the capture** (first shootout, `main`'s navigation):
  - `HLI_ARM` and `ARMED` land at STC 35.549, exactly the authored `hli_s_ptm`.
  - The picture on screen at that moment is 35.483: **the display trails the STC by
    ~0.067 s (2 pictures).** That is why the overlay looks as if it arms 2 pictures early.
  - `CELL_CMD` lands at STC 36.347. That is the verdict, and it matches the
    hand-measured "v0.9.1 window closes ~36.3", 1.17 s before the authored end.
  - 171 events in one run, 0 overflow; 1 merge, reported as a `LOST` line.
  - ⚠ `CELL` / `CELL_CMD` carry the **reader's 0-based** cell index, and the reader runs
    ~1.2 s ahead of the display (its "cell 2" arrives at STC 32.08; cell 2 shows at
    33.28).
- **Key latency, measured:** the agent's FIFO write to the key's arrival in the fabric (the
  `PS2` make event) is 1–4 ms, with one outlier of 13.8 ms in 6 presses.

- **The continue-screen duel (VTS 4 PGC 1 cells 4/6/8).**
  - On builds with `EARLY_LEAD` the duel is winnable before the draw. Continue's jump
    flushes the STC to 0, so `s_ptm − 1 s` is already behind it and the window arms at
    commit. hold6 trace: `HLI_ARM` at STC 0.000 with `late_ticks` −77594. A Select at STC
    0.445 scored, 0.417 s before `s_ptm`, and the capture shows the hit branch.
  - Without the lead (`main` + FIFO), the window arms exactly at `s_ptm` (`late_ticks` 0,
    cells 4 and 8). hold7 (lead removed): a pre-draw Select misses and a Select after the
    arm hits.
  - ⚠ An instrument lesson: the duel opens on a static standoff, so the matcher's margin
    is ~0 and the PTS it reports there is not a measurement. An early "arms 0.4–0.7 s
    early on v0.9.1" claim came from exactly that and was retracted. The report now flags
    static-shot PTS and also gives every armed edge as **elapsed time since the cut**.
- **VTS 15 cells 1–2 (issue #176's "unhittable" guy), autoplayed via the route menu (VTS 12
  PGC 1, b1 → VTS 15):**
  - On `main`, cell 2's `CELL_CMD` fires at STC 0.520 and its `HLI_ARM` only at 1.032
    (`late_ticks` 83167, the fallback). The verdict is taken before the buttons arm, so
    the window cannot be hit: the maintainer's report, reproduced.
  - On hold7, cell 2 is re-judged at the re-anchor and arms at its first picture (STC
    0.108); one Right + Select hits. The verdict is taken by `cc_aud_low` at STC 0.812, not
    at the window end (1.009).
- **A ~0.95 s freeze + silence at VTS 15's cell 1 → 2 junction, pre-existing (`main` and
  hold7 alike).**
  - The reader's authored-duration hold (`dur_hold`) parks it in a timed still of exactly
    2.000 s from when it finishes reading cell 1: C_PBTM 3.87 s rounds up to 4, minus
    `cell_secs` = 2, counted from the reader's load rather than the display.
  - The display runs dry ~0.85 s before the still ends. Pickups stop and the audio ring
    sits at 0.
  - Capture: `freezedetect` 0.95 s plus `silencedetect` 0.94 s at that moment.
  - This is the shape of the saloon's missing gunshot, and is handed to the #176 owner for
    a reader fix.

- **The saloon's missing gunshot (VTS 3 cells 4–7) is a #176 regression with the same
  cause.** The saloon was autoplayed via route 2 and every shot hit.
  - hold7: cells 4 and 5 stay on screen ~0.9–1 s longer than authored, and the first
    ~1.1 s of cells 5 and 6 (the gunshot) comes out silent. The FIFO shows a `dur_hold`
    timed still of exactly 2.000 s at each short-cell join, and the audio ring empty at
    the next cell's start.
  - `main`: no still at any join (the reader runs each command at its own end), cell
    lengths as authored, sound intact.
  - Under the #176 hold the reader reaches each short cell's end later, so `cell_secs`
    falls short and the whole-second residual parks it. The fix (drain first, then serve
    only unspent authored time) belongs to the #176 owner.

- **A one-picture purple blip in the first shootout (VTS 1 cell 2, overlay clock
  0:00:34), present in the HDMI capture.** It's pre-existing and separate from #176.
  - The whole frame takes a purple-blue wash and all 35 reticles of the 7×5 grid are
    drawn at once.
  - It falls at STC ≈ 34.0, ~0.72 s after cell 1's button disarms and ~1.5 s before
    cell 2's window arms, with nothing armed at the time.
  - Found by scanning every capture for frames whose (R+B)/2 − G jumps (a score of +26
    against a median of −7). It is in 7 of 13 runs across hold1/6/7/8 and `main`'s
    navigation, and in none of 3 v0.9.1 runs (too few to clear it).
  - Cell 2's subpicture unit is authored fully transparent. The working theory (#176
    owner) is that the unit is shown for one picture at commit, with a stale
    palette/contrast.
  - A FIFO code for "SPU unit committed / display started" would pin it.
  - The scan script and frame grabs live in `tools/streams/hil_runs/purple_blip/`
    (gitignored).

- **Verification of the #176 fix chain, run by the harness on hold7–hold12.** One
  change per build.
  - hold7: `EARLY_LEAD` removed and the re-judge added.
  - hold8: `dur_hold` drains first. The saloon and VTS 15 junctions are clean.
  - hold9: `cc_aud_low` release off. Silence does not come back, and 37.3 now hits.
    The run exposed a re-judge race: X0 sampled the STC mirror before the re-anchor.
  - hold10: the re-judge waits 4095 cycles. 9/9 re-judges ok over 3 VTS 15 runs.
  - hold11: the first purple-blip fix. Refuted, 4/9.
  - hold12: an in-title menu's expired or early SPU unit stays hidden. 0/9 blips, the
    reticle highlight still drawn, and Scene It's 6-button title-domain menu identical to
    hold10 (art + highlight).

Harness lessons from the same day:
- **The Main's fast-telemetry log fills the board's `/tmp`.** It appends every 20 ms row
  to `/tmp/dvd_telem_fast.jsonl` on a 246 MB tmpfs. A day of runs filled it, after which
  nav events stopped and an autoplayed run went blind. The agent now empties both logs at
  start and end, which also stops an earlier run's nav events replaying.
- **Mad Dog's route menu** (VTS 12 PGC 1, an indefinite still with link buttons) must be
  answered. `also_select` takes `"VTS:PGCN"` or `"VTS:PGCN=right,..."`.
- **`freezedetect` / `silencedetect` on the raw capture** answer "did it freeze / go
  silent" without the picture matcher. Use them where the matcher's margin is ~0.
- **Put the agreed build back after an A/B, and read the rig before saying what is on
  it.** A Scene It A/B flashed hold10 as its last run; the rig was then handed to the
  maintainer as "hold12", and they tested hold10. `mister.py state` names the deployed
  `.rbf`. Check it at every handover.
- **Exploring a menu-driven disc:** `select_unknown_after_s` (on in drafted `explore`
  scenarios) presses Select on any screen the autoplayer cannot place, so the disc walks
  its default path. `hil_disc.py explored` lists menu-domain PGCs as `M<vts>:<pgcn>`. A
  default path can loop (Scene It's "start timer"); that is the profile's next route to
  write.
- **`capture_s` is a ceiling.** The capture stops when the agent finishes.
- **Reaching the duel:** a jump that keeps the VBUF does not reset the picture counters,
  so `base` locks on the first `video_live` 0→1 edge after the intro's still
  (`live_edges`, `after_still`).

## Disc profiles: repeatable tests after context is lost

A test that lives in a scratch file and one session's memory is lost when the session
ends. Each interactive disc therefore gets a committed **profile**,
`tools/hil_discs/<disc>.json`, holding what is known about the disc and the named tests
run on it. Nothing in a profile is about a rig or a workstation.

| Field | Holds | Why it is there |
|---|---|---|
| `image` | `fingerprint` (sha1 of `VIDEO_TS.IFO`) and `name_hints` relative to the library root | The image is found by content. The two rigs file the same library under different paths (`cifs/DVD` vs `cifs/games/DVD`), which cost a failed launch. |
| `policy` | `also_select` (named non-shot screens to answer: continue, skips) and `routes` (named route-menu choices) | The autoplayer only knows shots; every other screen that waits for input must be named, or a run stalls (Mad Dog's route menu did). |
| `macros` | reusable step lists (`{"macro": "start_game"}`) | Every Mad Dog scenario starts the same way. |
| `notes` | `{text, why}` lessons | Most of the Mad Dog notes each cost a hardware round or a retracted claim. |
| `scenarios` | `{description, vars, opts, capture_s, measure, steps, expect}` | The test, and what passing means. |

**Expectations** (`tools/hil_expect.py`) turn a run into PASS / FAIL / NODATA per
assertion:
- `reaches` / `reaches_any` and `screen_sequence` (which branch was taken: FIFO, else
  capture);
- `arms_on_time` (every `HLI_ARM` within ±x s of its `hli_s_ptm`; catches an early lead
  and a late fallback alike);
- `shots_scored` (each autoplayer shot activated its target before the cell's command);
- `no_reader_still`, `no_silence` and `no_freeze` over named cells. `twins` names cells whose pictures
  look the same (Mad Dog VTS 15: 1 and 22), so the aligner may file the frames under either; they count only when the FIFO
  shows the reader never entered them. Without it these two checks read NODATA on about half the runs, on any build;
- `no_purple`.

NODATA means the instrument was absent (no FIFO, no capture, scene never reached) and
never counts as a pass. Expectations encode the **authored** behaviour, not any build's:
a build is judged against the disc. Re-judging the 2026-10-23 runs with the Mad Dog
profile reproduces every hand verdict, from the hold7 saloon FAIL to the hold12 blip
PASS.

**The rig file**, `tools/.mister_rigs.json`, is gitignored. Per rig it holds `host`,
`share_root` (where the library is mounted on the board), `library_root` (the same
library on this host; else `$DVD_ISO_DIR`) and `capture`. `--rig` selects one;
`"default"` names the usual.

**Workflow:**
```bash
tools/hil_play.py list                                    # profiles + scenarios
tools/hil_play.py run --disc mad_dog --scenario saloon --rbf releases/<core>.rbf
tools/hil_play.py sweep --disc mad_dog --scenario first_shootout --vary SEL=36.6,37.3 \
    --rbf <A>.rbf --rbf <B>.rbf                           # A/B, one verdict per run
tools/hil_expect.py <run dir> --disc mad_dog --scenario saloon   # re-judge an old run
```

**A new disc:**
1. `tools/hil_disc.py draft <iso> -o tools/hil_discs/<name>.json` lists its scoring
   windows (and how many the autoplayer can aim at), the windows it cannot classify,
   title-domain menus and indefinite stills with buttons. On Mad Dog it found all 15
   route-menu stills (VTS 12 PGC 1–15) unaided.
2. Write the `start` macro (disc menu to play).
3. Run the drafted `explore` scenario on the rig.
4. `tools/hil_disc.py explored <run dir>` names every window the autoplayer could not
   place and the still it ended in. On the failed hold6 VTS 15 run it reports exactly
   the intro skip and "still in a still at the end: 12:1", the two things found by hand
   that day.
5. Add policy entries; repeat until a run plays through.
6. Write scenarios with expectations.

Known gaps:
- `shots_scored` and the autoplayer assume Set-only shots read by `if (g[R] !=/== K)`.
  Other games (Dragon's Lair's direction moves, Scene It's answers) need their own shot
  model in `disc_timing.scoring_targets`.
- Mad Dog's VTS 5/6/8 have 35-button title cells that are not Set-only; `draft` lists
  them under `title_menus_not_shots`.

## Choice graphs: adventures (Thayer's Quest)

Not every interactive disc is a shooter. In Thayer's Quest every input point is a held
still with 2–7 CHOICE buttons:
- a choice sets `g[0]` to a scene code and runs `LinkTailPGC`;
- the region PGC's POST either leaves the region or calls the VMGM dispatcher, whose PRE
  sends `g[0]` to the scene.

There is nothing to aim at a window; the question is which button leads where. So the
disc is mapped as a **choice graph** (`tools/choice_graph.py`), offline:
- it plays the disc in the core's own VM, `tools/nav_offline.py`'s `Player`, the same
  microcode the core runs;
- it presses every button at every input point and records where each press lands.

| Decision | Why |
|---|---|
| Park at any cell with live buttons (`Player.run(park_on_buttons=True)`, opt-in) | Thayer's power-on is an attract loop that alternates VMGM 9 ↔ 10. trace_nav's park rule (a still, or the same cell twice) never confirms it, so the model ran to its block cap without one input point. Off by default: the libdvdnav diff keeps trace_nav's rule. |
| A node is location + the registers that are game state (`--state-regs`) | Inventory and progress live in GPRMs. Keying on all 16 split one scene into as many nodes as paths, through scratch registers (`g0` the consumed choice code, `g14` a compare temporary, `g4`/`g11`/`g15` dispatcher loop counters). For Thayer's the state registers are 1, 2, 3, 5, 6, 7, 13. |
| Novelty-first search with `--per-loc N` | Plain breadth-first spent 8000 states on VMGM inventory/option screens (each toggle flips a state bit) and got 15 presses deep. Expanding the least-visited location first, at most 12 states per location, completes: 214 locations, 2142 states, every region VTS 1–9/11, deepest 43 presses. |
| Routes are stored as button scripts, planned at run time | `choice_graph.py route --to "vts=8"` gives the script, and `--steps` the per-step plan: the input point's VTS/PGCN/`hli_s_ptm` low bits, its forced select, and aim paths over the authored links. A profile keeps only the script, readable and stable; the plan is derived from the image when a run starts. |
| Replay against `HLI_ARM`, resynchronising | The model pressed on the attract loop's first pass. On the rig the loop had already run once, setting `g[2]` bit 0x800, so the next screen skipped a step. An arm matching any LATER step jumps the plan there. An arm matching no step is logged and never pressed. |

Results (dev-cellcmdhold12, 2026-10-23):
- `thayers_quest/into_vts2`: all 6 steps taken at the input points the model predicted,
  VTS 2 reached (after the resync fix; the first attempt diverged at the attract loop).
- `thayers_quest/to_vts8`: **PASS**, all 30 steps taken where the model said.
  - The route: power-on → VTS 2 → 3 → 5 → 6 → 7 → 8, with two VMGM excursions and 14
    aimed choices.
  - VTS 2 highlights arm exactly at `hli_s_ptm`.
  - Two fixes on the way:
    1. In the VMGM domain the core keeps reporting the calling VTS (the model says 0), so
       VMGM steps match on menu flag / PGCN / start time.
    2. The stop condition must wait for the reader to reach the target cell (VTS 8 cell 1
       plays 15.5 s).

Model limits carry over from `nav_offline`:
- no clock, so a choice that only TIMES OUT is not an edge;
- no rnd;
- the reader is a model.

A route is a hypothesis until the rig follows it, and `route_followed` is the check.

## Game types and primitives: the library sweep

`tools/disc_classify.py <dir>` counts, per disc and from the disc alone, the primitives a
play harness needs. Run over the 24 interactive images (2026-10-23), the number of discs
needing each:

| Primitive | Discs | Notes |
|---|---|---|
| Random draws (`rnd`) | 18 | Policy + invariants, not routes. |
| Buttons live over video | 17 | Answers or choices while a clip or timer runs; timing to be shown per disc. |
| Choice stills | 16 | The Thayer model. |
| Clock (counter-mode register) | 7 | Quizzes and game shows; rig-only expectations. |
| Item hotspots | 6 | Sherlock Holmes 561, TP_SW 50, Thayer's 19. |
| Loops | 5 | Fairytopia 631, Weakest Link 390. |
| Set-only shots | 4 | Mad Dog 1/2, Speed Racer, HP Hogwarts: the Mad Dog machinery is the niche. |
| Multi-window | 2 | Speed Racer, HP. |
| Hidden input | 2 | Fairytopia 637, Speed Racer 4. |

Conclusions:
- Choice + random + buttons-over-video covers about 20 of the 24 discs, so build those
  next:
  1. responses + invariants for random discs, with answer keys derived from the
     right/wrong feedback screens;
  2. window-aware choices (a Mad Dog window with link buttons);
  3. the `screens`/`options` annotation format, labelled from scene cards.
- The clock comes after those.

Limits:
- Only title-domain input points are counted: Scourge of Worlds, whose game sits in VTSM
  menus, reads "menus only".
- "Buttons over video" cannot tell a timed answer from a menu shown over playback.
- Game-show "choices" (Family Feud ~1400) are mostly small answer-board stills.

Per-disc output: `tools/streams/hil_runs/interactive_classes.jsonl` (gitignored).

## Answering: quiz discs (The Weakest Link)

A quiz draws its questions at random, so a route cannot be replayed. The harness answers
from a **key table** instead: every question screen, mapped to its right button. The agent
matches each arm (VTS, PGCN, `hli_s_ptm` low bits) against that table, steers, and selects.

**Deriving the key (`tools/quiz_key.py`).** Comparing the button commands does not work on
Weakest Link. Every answer runs the same `g[13]=0, LinkTailPGC`, and the POST reads SPRM8
(HL_BTNN) to decide right from wrong; the command compare picked PASS. `--vm` instead
presses each button in the core's own VM (`nav_offline.Player`). A screen is reached by
x-tokens: setup, then `JumpTT k`, then `LinkPGCN n`. The method then:
- compares each button's path after it leaves the question PGC, setting aside buttons that
  come back to the same screen (bank, replay);
- takes the right answer to be the **first step where exactly one button goes somewhere
  and all the others agree on a real step**. Wrong answers may differ at first and rejoin
  later: in VTS 24, b1/b2 go via PGC 24 and b4 via PGC 25, then all go to PGC 75.

Two rules in that method cost a mistake each:
- "Agree" excludes paths that have all ended. Without that, the player-count menu
  (TT/21/30/1) was keyed as a question.
- The disc's clock `g[8]` is counter mode, and it never counts offline. So the setup sets
  it first (`x7100000875300000`, g[8] = 30000), or else every answer reads as a timeout.

Keys are kept by image fingerprint in `tools/hil_discs/keys/<fp>.jsonl` (committed; see
"Regression suite").
A full scan takes hours. `--rejudge KEYS` re-applies a changed rule to the stored paths in
seconds. Weakest Link: 1,126 keys (50 per bank in VTS 3–19 and 24–28, 13 in VTS 20 and
29).

**The verdict on the rig is a register, not a path.** The offline paths start from a cold
`JumpTT`, but the rig is mid-game, with players, a round and questions left. After a right
answer the rig went VTS 14 PGC 4 → 5 → VTS 2 PGC 1380, a PGC the key never names. So a
path compare read "no data" for all 18 answers. A **control arm** (`pick: "wrong"`: the
same run aiming at a wrong button) found the discriminator:

| | right arm (18 answers) | wrong arm (20 answers) |
|---|---|---|
| g[7], the money chain | rises by 2 (0, 2, 4, …) | reset to 0 every time |
| g[14] | +2 | unchanged |
| feedback | cell 3, then PGC 4 → 5 | cell 5 or 7, then PGC 5 |

`answers_right` takes `{"verdict": {"g": 7, "right": "up"}}`: a right answer is followed
by a g[7] write that raises it. `"want": "wrong"` scores the control arm. Each arm PASSes
its own expectation and FAILs the other's, so the register can tell the two apart.
Confirmed on the rig with the full re-judged cache (`wl_answer3`): 18 of 18 answers raised
g[7], over 19 distinct questions. The 19th was still pending when the run ended.

Generalising to another quiz disc:
1. key the disc with `--vm`, adding a setup for any clock register;
2. run `answer` and `answer_wrong`;
3. diff the GPRM writes after the presses (the nav FIFO logs every one) to find the score
   register;
4. put that register in the profile's `verdict`.

Never accept a verdict that the wrong arm cannot fail. Scene It is out of scope: it is a
board game on the honour system, and the disc never judges an answer.

## Buttons over video: reaction games (Dragon's Lair)

Some discs have link or set buttons live while a clip plays. `disc_classify` lumped all of
those together as "timed". `tools/timed_inputs.py` tells them apart by what doing
**nothing** leads to (the cell command, else the next cell, else the POST), compared with
what each button does:

| Kind | Meaning |
|---|---|
| `loop-wait` | Doing nothing comes back to this cell: a menu over a looping clip (most of Tomb Raider's "press to go on"). |
| `skip` | Every button goes where doing nothing goes. |
| `menu-call` | Every press only calls a menu (pause, inventory). |
| `reaction` | Doing nothing goes on to somewhere a press does not: a moment to act in. |

How windows are counted:
- A window that runs on through the next cells with the same buttons is one input point.
- **Set** buttons count as input: the cell command judges them later, as with Mad Dog's
  shot and Dragon's Lair's sword. Dropping them had hidden most of Dragon's Lair.

**The target is Dragon's Lair 20th Anniversary (Digital Leisure, `dvdi/`).** It has five
auto-action buttons per move: b1 is the centre (a no-op, and the forced select), b2 up, b3
right, b4 down and b5 left.
- A move is **one arrow tap**, so there is no Select (`no_select`).
- Windows last about 1 s.
- The title PRE sets g[1] = 10000.
- Each move's right button stores a value **unique to that window** in g[0], alternately
  above and below g[1]. The next cell's command tests it: `if (g[0] < g[1])` or
  `if (g[0] > g[1])` → `LinkPTT <death clip>`.
- So doing nothing is wrong at every window: the previous window's value is still there.

**Keying (`tools/move_key.py`).** For each reaction window the VM plays doing nothing and
every button. Five things had to be learned, each from a wrong key:
1. **Doing nothing is followed past every later window** (`w` = window + 12 cells).
   Windows chain: one action can be three windows, each with its own right button. A plain
   "no press" only reached the next window, not its outcome.
2. **The death is a command, not a place.** Pass 1 judges each window on its own. Its death
   is the place most options pass through. From those, the disc's death **command** is
   learned (`CallSS VMGM (pgc 2)`), and every cell running it (160) is a death cell.
   - "Reaches title 2 cell 72" was a cold-start artefact. From a cold start the death
     handler restarts that scene; mid-game it resumes, and the game moves on to another
     room. This is the same trap as Weakest Link's cold-start paths.
3. **Windows are judged in context.** Pass 2 walks each PGC in cell order. Each window is
   entered through the right press of the window that leads into it.
   - Judged cold (g[0] = 0), cell 61 read "no press needed".
   - The rig died there after a right press at cell 60.
4. **Presses carry no waits.** Whether a press stays in its window is the disc's business:
   a sword's cell command can link out at the end of the window's first cell. A wait
   counted for the whole window skipped the **next** scene's first window, whose death then
   read as this press's.
   - Instead, `nav_offline.Player.no_park` keeps the window's later cells from stopping
     play.
   - `no_park` is empty by default, so the libdvdnav diff is unchanged.
5. **Entry tries the disc's own route** (`entry_for`): `JumpTT` + `LinkPGCN` + `LinkCN`,
   else `JumpVTS_PTT t:<chapter>`.

Two more discs (2026-10-24) each added rules, and none changed a key already proven on the
rig:
6. **The death is learned per title set, and applied disc-wide.**
   - Time Traveler has a handler per set (pgc 5, pgc 9, …).
   - The handlers live in the VMGM, so a set whose windows teach nothing on their own
     inherits the other sets' commands. Dragon's Lair II VTS 7/8 have only "do nothing"
     plus one press per window.
   - Two filters:
     - only an **unconditional** command is a handler: Time Traveler VTS 15 learned a
       window's own `if (g[0] > g[1]) LinkPTT 2`;
     - a command that right moves also pass through is not a death: Dragon's Lair 20th
       VTS 9 learned the scene-complete call, `pgc 3`.
7. **An immediate retry is wrong.** The option's first cell after the window is in this PGC,
   at or before the window: the cell command replayed the scene without calling any handler
   (Time Traveler VTS 7, `LinkPTT 1`).
8. **Play that stops is a dead end.**
   - `nav_offline.Player.ended` reports it.
   - Time Traveler's death dispatcher PGC jumps to a death clip by a code in g[3]. With no
     code it falls through to a cell that ends play.
9. **Coming back into the window is a detour, not progress.**
   - Dragon's Lair II's treasures play a pickup clip and `LinkPTT` back to the same window.
   - The key had picked the treasure, and the rig took it 98 times running.
   - A re-entry is marked `BACK`, and the key prefers a right option without it.
   - `moves_right` now FAILs a window answered 4+ times running, and reads NODATA when
     unrecognised landings outnumber the right ones.

10. **A tutorial breaks the premise.**
    - Time Traveler opens on an in-game PLAY/LEARN signpost. Doing nothing plays practice
      moves whose wrong answers play a clip and carry on, and every path ends at the call
      that starts the game (`VMGM pgc 4`).
    - Learning took that call for VTS 1's death and keyed LEARN, and the rig looped on the
      sign.
    - The profile routes past it (PLAY) and lists the tutorial's PGC under the play step's
      `skip_keys`, which the agent then never answers.
    - Expect any disc whose wrong moves do not kill to need the same treatment.

11. **Windows can share `hli_s_ptm` low bits.** Cells that restart their PTS give
    different windows of one PGC the same arm signature: Dragon's Lair II has 21 such
    groups, 18 of them with different answers. The agent pressed cell 22's answer at cell
    27 and died every other pass.
    - `resp_pick` takes the candidate whose read time fits best: a window arms
      `lag + open_s` after the reader entered its cell (CELL events).
    - The lag is learned from unambiguous matches during the run: about 0.1 s here.
    - Replayed offline over the failing run, it chose correctly every time. On the rig it
      resolved 21 collisions with no death.

The agent also needed one fix: **an auto-action button that is already highlighted needs
Select.** Moving onto an auto-action button fires it; being on it does not. Dragon's Lair
II's sword is the centre button, which is also the forced select, so the agent had pressed
nothing.

**Rig results (`dev-cellcmdhold12`):**

| Disc | Right arm | Control arm |
|---|---|---|
| Dragon's Lair 20th | 110/110 moves right | 18/18 read wrong |
| Dragon's Lair II ("Regular Moves") | 206/206 right, 206 distinct windows | 5/5 read wrong |
| Time Traveler | 0/5: **a core finding**, below | 5/5 read wrong |

**Follow-up (2026-10-24): fixed in `dev-cellcmdhold13` (#176 branch).**
- The #176 owner found the cause: Time Traveler's VTS 2 windows sit in **angle blocks**,
  which the hold excluded.
- Fixing that exposed a second bug: a CONTINUE verdict inside an angle block advanced into
  the sibling angle's copy of the segment.
- On hold13 the cell command runs +0.65 to +0.91 s after the arm, and a hit lands on the
  cell after the block (3 → 5, 25 → 27, 29 → 31, 31 → 33).
- Time Traveler's VTS 2 now passes (5/5 moves right) and plays on into the next level.
- Controls stay green: Mad Dog first shootout and VTS 15; Dragon's Lair II 206/206; Castle
  in the Sky's angle-block joins (below).

The harness had three faults of its own on the way:
1. `nav_offline` played every cell of an angle block (the same CONTINUE bug), so keys
   expected the sibling cell.
   - It now plays the SPRM3 angle's cell and continues past the block.
   - The libdvdnav diff gives the same verdicts on Time Traveler and Castle.
   - `moves_right` FAILs a landing in the window's sibling angle cell (`angle_siblings`).
2. `moves_right` read a VMGM handler's CELL event (menu = 1, cell 0, the calling VTS) as
   title cell 1. Menu-domain cells are now ignored.
3. Time Traveler calls a different death handler per scene. A title set whose deaths are
   known but whose window's is not gets an **inferred** key (`move~`): the press that does
   not go where doing nothing goes.

**Angle-block films: `junction_clean`.**
- For each FIFO entry into the listed cells, freeze and silence are measured in
  [−1, +6] s of capture, located through `clock.json`. Picture matching is not used: on a
  long film it scattered, and a span-based check read PASS over 0.0 s spans. Span checks
  now read NODATA below 1 s.
- A capture freeze or silence counts only if it is longer than the disc's own across the
  same join, plus 0.4 s.
- Castle in the Sky (`castle_in_the_sky.json`, angle 2, joins 2 → 3 and 5 → 6) passes on
  hold12 and on hold13. Its 2.35 s and 0.82 s freezes are the film's title card and a still
  shot (2.50 s and 0.65 s in the source).
- With the tolerance negated, the same run FAILs.

**Core finding: Time Traveler's cell commands run before their windows open.**
- In VTS 2, every window opens late in a 3–5 s cell (TT/2/1/3: 3.34–4.30 s of 4.33 s).
- The cell's death test (`if (g[0] < g[1]) LinkPTT 1`) runs **0.18 s before the window
  arms**: 5/5 windows on `dev-cellcmdhold12`, identical on `main`+FIFO
  (`DVD_playharness`).
- So the test judges g[0] before any press is possible, and the right press is too late
  (FIFO: `CELL_CMD` at arm−0.21, `BTN_ACT 1` + g[0] = 1001 at +0.20, death link at +1.0).
- Dragon's Lair II runs it at arm+0.9 s, at the window's close, which is correct.
- Reading: the command runs at the READER's cell end. Time Traveler's low-bitrate VTS 2
  reads about 1.2 s ahead of the display (Dragon's Lair about 0.1 s). No window has armed
  by then, so nothing holds it.
- A set-top player runs it after the cell's last displayed picture. Pre-existing, not a #176
  regression. Reported to the #176 owner.

| Disc | Windows | Keyed | Notes |
|---|---|---|---|
| Dragon's Lair 20th | 400 | 238 | 143 unjudged (watch-only titles, scene ends), 18 behind a dispatcher |
| Dragon's Lair II: Time Warp | 820 | 820 | its own "Regular Moves" (< 2 s apart) mode is the one played |
| Time Traveler | 668 | 281 | 278 unjudged, mostly "press to skip" over scene intros; 98 in VTS 8 unreached |

Result: 233 keyed moves. The rest:
- 148 unjudged, mostly the watch-only titles (13, 14, 16, 22), whose single button exits,
  plus scene ends;
- 1 where every option dies;
- 18 unreached (VTS 6): see the limits below.

Keys are kept as `tools/hil_discs/keys/<fp>.moves.jsonl` (committed). `--rejudge` re-applies the
rules to the stored paths.

**Rig check (`moves_right`).** A move is **wrong** if the rig plays a death cell of its PGC
(or a wrong option's first cell that no right option visits) before the next move. It is
**right** if the rig plays a right option's first cell and no death. The check is local by
design, for the same reason as above: what the handler does next depends on lives and scene
order.

The control arm (`play_wrong`, `pick: "wrong"`) presses the lowest wrong button, or holds
still where doing nothing is the only wrong option, and must read wrong at every move.

| Run | Moves | Result |
|---|---|---|
| `play` (right) | 110 in 400 s, first at 16 s | 110 landed right, 109 distinct windows: PASS |
| `play_wrong` (control) | 18 in 220 s (8 by holding still) | 18 read wrong: PASS |

An earlier key (before fixes 3 and 4) passed 66 rig moves but held two false "no press
needed" windows; the rig died at the first of them, which is how fix 3 was found.

**Start-up.** The title menu arms about 3 s after launch, before the agent is up. The agent
used to empty the nav log on start, which threw that arm away, and the route then waited
about 100 s for the menu to come round again. Now the host empties the logs just before the
launch (`_nav_fresh`). The play step keeps the last queued arm whose screen is still up (no
PGC change since). The route `[1, 9, 1]` (Play, Play, skip the 58 s intro) starts the game
with the default options: Arcade, Original, Easy, Unlimited lives. The first move came at
161 s before these fixes and comes at 16 s after them.

**Limits:**
- VTS 6 is reached only through a dispatcher PGC (title 12, PGC 2) that `JumpVTS_PTT`s into
  PGC 1 according to a scene code in g[0]. Cold, no code matches and play stops, so its 18
  windows are unkeyed. Reaching them needs a probe of the dispatcher's codes.
- The check attributes a death to the last move before it. A death at an **unkeyed** window
  just after a keyed move reads as that move's.
- A window whose right move is "hold still" (`wait`) is logged with no press. Only one was
  found.

## Regression suite (`tools/hil_suite.py`)

One command that answers "did this build break an interactive disc?":
1. it flashes the control build and runs every profile scenario marked for the suite;
2. it does the same for the build under test;
3. it prints one table of every expectation side by side, marking **REGRESSION** (control
   PASS, build not) and **fixed**.

What it records and runs:
- **Build identity:** each build's rbf, sha256, branch/commit/dirty/seed (from the
  `.rbf.json` sidecar) and the `core_version` read back from the rig.
- **Membership lives in the profiles:** `"suite": {"tier", "timeout", "capture_s",
  "align"}`.
- **Quick tier (~23 min per build):**
  - Mad Dog first shootout and VTS 15;
  - Thayer's route into VTS 2;
  - Weakest Link answers;
  - Dragon's Lair 20th, Dragon's Lair II and Time Traveler moves.
- **Full tier** adds Mad Dog's blip and Castle in the Sky's angle joins (13 min, with no
  alignment: `junction_clean` uses the FIFO).

Design decisions:
- **Runs are never wrapped in an outer timeout.** `hil_play`'s step timeouts bound them,
  and an outer `timeout` killed the alignment twice on 2026-10-24, leaving runs with no
  verdict.
- **The control build must carry the nav FIFO.** `main` has since PR #179 (which merged
  `dvd/nav_trace.sv`); before it the control was a `main` + FIFO build
  (`DVD_playharness_*`). Without it most checks read NODATA, and NODATA is never counted
  as a pass.
- **The keys are committed** (`tools/hil_discs/keys/`, 2.3 MB of JSON lines): 4 of the 7
  quick-tier scenarios answer from them, and rebuilding takes ~30 min per reaction disc and
  hours for Weakest Link, so a cold checkout could not otherwise run the gate. They hold
  navigation only (cells, buttons, timings, VM paths: the same kind of data as a nav
  bundle), no video or audio. When a key rule changes, re-key the affected discs
  (`tools/move_key.py <iso> --json tools/hil_discs/keys/<fp>.moves.jsonl`, or `quiz_key.py
  --vm --setup <profile quiz.setup>`) and commit them with the rule, so the diff shows
  which answers moved. `hil_play` falls back to the gitignored `tools/streams/hil_keys/`
  for keys still being worked on.
- **The wrong-move/wrong-answer arms are not in the suite.** They test the instrument,
  not the build. Re-run them when a check or a key changes.

First run (2026-10-24, quick tier, 47 min): `dev-cellcmdhold13` (#176) against `main` +
FIFO (`dev-playharness`). **14 checks: 0 FAIL, 0 regressions, 10 fixed.**
- On `main`, every #176 symptom shows: Mad Dog's first shootout missed; VTS 15 cell 2
  unwinnable (armed +0.90 s), a 2.000 s still and ~0.94 s freeze/silence at the join;
  Time Traveler 0/5; Dragon's Lair 20th 1 right / 11 wrong; Dragon's Lair II dying at
  TT/1/6/5.
- On hold13 all of them pass: Dragon's Lair II 72/72, Dragon's Lair 20th 37/37, Time
  Traveler 7/7.
- Thayer's route and Weakest Link's answers pass on both.

## Known limits / next

- `at_pts` maps PTS through picture count since `base`, so it is valid only on one
  continuous timeline. After a PTS restart (most later Mad Dog cells) it needs the nav
  FIFO's STC stamps, or a `base` re-armed per cell.
- Navigating deep into a game needs nav state (VTS/PGC/cell). On builds without the FIFO,
  routes are time- and flag-based.
- Thumbnail matching assumes the capture shows the whole picture. A zoom or crop setting
  needs `--box`.

## Nav event FIFO (fabric)

**Status:** 🔧 sim-proven (`bench/dvd/run_nav_trace.sh --red`, `main/tests/run_tests.sh
--red`), wired into `dvd/emu.sv`, **fitted, and ✅ drains on the board** (2026-10-23, the second
rig: `DVD_playharness_20261023_1139.rbf` + Main `MiSTer_DVDcss_hil_d0374658`).

**Fit (2026-10-23, `DVD_playharness_20261023_1139.rbf`, SEED 17, unchanged pin):**
- `nav_trace` takes **296 ALM** by entity (the pre-fit estimate was 200–250) and **2 M10K**,
  inferred as one 256 × 80 simple-dual-port `altsyncram`. Whole design: 530 / 553 RAM
  blocks; 39,080 / 41,910 ALM "needed" (that headline swings ~1.5k between fits).
- Timing PASS: clk_dec 89.29 MHz at the worst corner (gate 86), clk_mem 92.77 MHz (gate
  90). `clock_check` reports 0 fail, 0 warn; clk_hdmi's −2.4 ns is the known stock `ascal`.

### Why

Interactive-disc timing bugs (issue #176, Mad Dog McCree) are questions about *when*: when a
menu's buttons went live relative to the picture, when the cell command ran, when the
audio-low hold released, what `g[0]` was set to, and when a key press reached the fabric. The
0x7A telemetry snapshot cannot answer them. It is a level sampled every 10–250 ms, and these
are events a few frames apart. So the fabric logs each event, stamped on the core's own
clocks, into a FIFO that the HPS drains.

### Pieces

| Piece | File |
|---|---|
| The FIFO, 256 × 80 bit, clk_sys | `dvd/nav_trace.sv` (its header is the contract) |
| Instance, EXT_BUS share with dvd_telem | `dvd/emu.sv`, "NAV EVENT FIFO" beside `nav_pci_inst` |
| GPRM write tap (no new RAM port) | `dvd/dvd_vm.sv` `trc_gprm_*`, off the sequencer's data-RAM write snoop |
| Promoted HLI start PTS | `dvd/nav_pci.sv` `dbg_h_sptm` (= `h_sptm`) |
| HPS drain to JSON lines | `main/support/dvd/dvd_ctl.cpp` `navtrace_drain()` |
| Bench, 8 arms, 13 mutations | `bench/dvd/nav_trace_tb.sv`, `bench/dvd/run_nav_trace.sh` |
| Wiring gate, 10 mutations | `tools/check_nav_trace_wiring.py` |
| Drain unit test, 4 RED cases | `main/tests/dvd_ctl_test.cpp` |

### Entry format (80 bits = five 16-bit words, MSB first)

| Bits | Field | Meaning |
|---|---|---|
| [79:75] | `code` | event code 1..16. 0 is never written, so a 0 read back is a protocol error |
| [74:49] | `payload` | 26 bits, per code (table below) |
| [48:16] | `stc` | `av_stc` (the clk_sys mirror of the 90 kHz STC) at the write cycle |
| [15:0] | `fts` | free-running 90 kHz count, bits [20:5]: 1 LSB = 32 ticks = 0.356 ms, wraps every 23.3 s |

**Why two timestamps (a deviation from the original 64-bit design).** The brief preferred the
STC alone, because displayed PTS = STC + `disp_lag` (telemetry word 11), so the STC is the
clock a "relative to the picture" question needs. Reading `dvd/disp_sched.sv` showed it is not
free-running, though. It holds while paused and before video is live, it is zeroed by a flush,
and it jumps on every re-anchor. An event pair either side of a flush, or a key latency
measured across a pause, cannot be ordered or differenced on it. The free tick can, and it is
also what maps an entry onto the HPS's CLOCK_MONOTONIC. Storing both made the entry 80 bits.
That costs no extra M10K, because 256 × 80 is exactly two 256×40 blocks, the same two that
256 × 64 would occupy. It costs one extra SPI word per entry. The free tick is stored at 1/32
resolution in 16 bits and unwrapped by the host against the full 32-bit `free_now` in the
drain header.

The design brief also proposed a 4-bit code. There are 16 codes plus 0 = invalid, so the code
is 5 bits and the payload 26.

### Event codes

Code = priority index + 1. Lower codes are drained first when events coincide.

| Code | Name | Payload [25:0] | Source (emu.sv) |
|---|---|---|---|
| 1 | GPRM | `{6'd0, idx[3:0], value[15:0]}`: every VM write to GPRM 0..15, including the 1 Hz counter-mode increments and the mount clear | `dvd_vm.trc_gprm_*` |
| 2 | STC_JUMP | `delta[25:0]` = new − previous STC, two's complement mod 2^26 (±372 s). Any change that is not +0/+1: a re-anchor, a flush reset, a pause re-sync. The entry's `stc` is the new value. | `av_stc` |
| 3 | JOY | `{kbd, rise[24:0]}`: `joy_eff` press edges in joystick_0's bit order (D-pad [3:0], B1..B21 [24:4]). `kbd` = at least one came from `kbd_map` | `joy_eff & ~joy_prev`, `kbd_joy` |
| 4 | PS2 | `{16'd0, pressed, extended, scancode[7:0]}`: every `ps2_key` toggle, make and break. Digits never reach `joy_eff`, so they are visible only here | `ps2_key` |
| 5 | BTN_ACT | `{14'd0, btn_ns[5:0], btn_sel[5:0]}`: nav_pci activated a button | `hl_btn_cmd_valid` |
| 6 | CELL_CMD | `{10'd0, cur_cell[7:0], cmdnr[7:0]}`: the reader handed the VM a cell command | `vm_cell_cmd_w`, `cur_cell_cmdnr_w` |
| 7 | HLI_ARM | `{btn_ns[5:0], h_sptm[19:0]}`: an HLI with buttons was promoted onto the screen. `h_sptm` is its authored start PTS, so `stc − h_sptm` (low 20 bits) is how late the buttons went live | `hli_arm_w`, `hl_sptm_w` |
| 8 | ARMED | `{19'd0, btns_armed, btn_ns[5:0]}`: `btns_armed` changed (either edge) | `hl_btns_armed` |
| 9 | CELL | `{9'd0, menu, cur_vts[7:0], cur_cell[7:0]}`: cell or VTS changed | `cur_cell`, `cur_vts` |
| 10 | PGC | `{1'b0, menu, cur_vts[7:0], cur_pgcn[15:0]}`: PGC, VTS or domain changed | `cur_pgcn_rd` |
| 11 | FLUSH | `{20'd0, rise[5:0]}`: [0] load_flush [1] aud_flush [2] aud_resync [3] seek_flush [4] mount_flush [5] soft_flush (rising edges) | `flush_ctl` outputs |
| 12 | AUD_LOW | `{9'd0, low, frames[15:0]}`: emu's `aud_ring_low` hysteresis flag (<6 frames low, ≥12 ok) changed | `aud_ring_low`, `aud_frames_avail` |
| 13 | STATE | `{18'd0, chg[3:0], now[3:0]}`: [0] pause [1] still [2] video_live [3] menu_active | `pause_q`, `still_active`, `video_live_s2`, `menu_active` |
| 14–15 | X0–X1 | `x_pl[k*26 +: 26]` | the issue #176 hooks (below) |
| 16 | X2 | `{sel_chg, pic1, 18'd0, btn_sel[5:0]}`: the firmware-model bench's events (`dvd/fw_bench_ev.sv`, from `dev-fwbaseline`): the selected button changed, or the first picture after a load/seek/mount/soft flush was picked up | `fw_bench_ev` (`docs/firmware_model.md` §6) |

**Issue #176 hooks.** The issue #176 branch (`fix/cell-cmd-display`) wires three signals
that exist only there as X0..X2 (codes 14..16): nav_pci's re-judge and fallback
promotions (pulses), and `cc_aud_low` (an event on EITHER edge, the new level in payload
bit 0). Until `dev-cellcmdhold7` X0/X1 carried `h_so` / `nxt_early` edges of the retired
scoring lead:

| Code | Name | Payload | Meaning |
|---|---|---|---|
| 14 | X0 | `{nxt_sptm[24:0], ok}` | nav_pci re-judged its pending window at a content re-anchor (a pulse); `ok` = taken onto the new timeline; its `hli_s_ptm` |
| 15 | X1 | `{nxt_sptm[24:0], 1}` | nav_pci promoted a pending through the ~1 s FALLBACK (a pulse); its `hli_s_ptm` |
| 16 | X2 | — | tied off from `dev-cellcmdhold10` (it logged the cell-command hold's `cc_aud_low` release, removed there; AUD_LOW, code 12, still logs the ring's low flag) until `dev-fwbaseline` gave it to the firmware-model bench (table above) |

`tools/check_cmd_hold_wiring.py --red` gates that wiring. Main's `dvd_ctl.cpp` logs them
as `"raw"`, and the host decodes them. On main they are tied off; main has no
`cc_aud_low`, and its nearest equivalent, `aud_ring_low`, is logged as AUD_LOW.

After a reset the edge detectors start at 0, so the state at reset release is logged once
(CELL, PGC, ARMED, STATE...). That is deliberate: it is the log's baseline.

### Simultaneous events, overflow, ordering

- **One RAM write per cycle.** Each source has a pending bit, and the highest-priority pending
  source is written each cycle. Sixteen events at once take 16 cycles, which is under 1 µs and
  well under one 11 µs STC tick.
- **Merge.** A source that fires again while still pending, and is not being written that
  cycle, has its two events merged into one entry. `merges` counts that. It counts cycles in
  which at least one merge happened, so two sources merging in the same cycle count once.
- GPRM is top priority and its pending bit is set-wins-over-clear, so a write every cycle (the
  mount clear) is logged with no merge (`[simul]`).
- **Latched and live payloads.** Payloads are latched for the sources whose data is transient:
  GPRM, STC_JUMP, JOY, X0–X2, and the FLUSH and STATE change masks, which OR-accumulate while
  pending. They are read live at the write for state that holds: cell, PGC, button counts,
  `ps2_key`, `aud_frames`. That is ~110 flops instead of 16 × 26. A live payload shows the
  value at the write, up to 15 cycles after the event.
- **Full.** When the FIFO is full the event is dropped and `ovf` counts it. Holding the event
  would only mis-time it. Both counters are 16 bits, wrap, are reset only by the core reset,
  and ride every drain header.
- **Order.** Entries are in write order. Events in one cycle are written in priority order. An
  event delayed behind higher-priority ones is at most 15 cycles late, which neither timestamp
  can resolve.

### Readout protocol (UIO command 0x7C)

This is the dvd_telem protocol over hps_io's EXT_BUS: `io_enable` frames a transaction,
`io_strobe` clocks one word, the first strobe carries the command, and the word answered at
strobe k is word k. 0x7C is free: Main uses 0x00–0x44, 0x61–63 and 0xF0–F9, and 0x7A/0x7B are
dvd_telem; 0x7D has since gone to the VM state snapshot (`dvd/vm_snap.sv`,
`docs/nav_engine.md` §8). dvd_telem takes the bus only for 0x7A/0x7B, nav_trace only for
0x7C and vm_snap only for 0x7D. Each decides on the transaction's first strobe, so the emu
OR/mux (`ext_bus[32] = telem_drive | trc_drive | snap_drive`, `ext_bus[15:0] = trc_drive ?
trc_dout : snap_drive ? snap_dout : telem_dout`) never sees two drive.

| Word | Content |
|---|---|
| 0 | MAGIC `0x5E01`, with bit 15 clear |
| 1 | N, the entries in this reply: min(fill, 64), latched at the command |
| 2 | fill, the entries in the FIFO at the command (0..256). fill > N means more are waiting |
| 3 | ovf: events dropped because the FIFO was full (wrapping) |
| 4 | merges (wrapping) |
| 5, 6 | `free_now[31:16]`, `free_now[15:0]`: the free tick at the command |
| 7, 8, 9 | `{15'd0, stc_now[32]}`, `stc_now[31:16]`, `stc_now[15:0]` |
| 10 .. 10+5N−1 | N entries, five words each, oldest first |
| beyond | 0 |

- **Absent.** A core without the module never drives the bus for 0x7C, and hps_io zeroes
  `io_dout` on every strobe of a command it does not know (`sys/hps_io.sv`, the
  `io_dout <= 0` at the top of the strobe branch), so word 0 reads 0. Main writes
  `{"absent":true}` once and stops draining until the arm file is re-created.
- **Atomic header.** `free_now` and `stc_now` are snapshotted on the command strobe, so a carry
  between two words cannot tear them.
- **Pop on the last word.** An entry is popped when its fifth word is strobed out. A
  transaction cut short loses nothing, and the partly read entry is read again next time
  (`[proto]`, mutation R9).
- **M10K read-ahead.** The RAM read port is free-running on the read pointer, so the head entry
  is always waiting in `q`, and after a pop the next entry is there one cycle later. Strobes
  must be ≥ 2 clk_sys cycles apart. The HPS's are microseconds apart, and `[proto]` runs a
  drain at exactly 2.

### HPS side (`dvd_ctl.cpp`)

- **When.** Only while `/tmp/dvd_telem_fast` exists (which itself needs `/media/fat/dvd_hil`).
  It drains once per telemetry sample, right after the 0x7A snapshot. It never loops: a backlog
  over 64 entries drains over the following samples.
- **Output.** One JSON line per event, appended to `/tmp/dvd_navtrace.jsonl`:

  ```json
  {"t":12.345678,"t_ev":12.301234,"stc":1234567,"free":987654,"ev":"HLI_ARM",
   "btn_ns":4,"sptm_lo":284280,"late_ticks":300,"ovf":0}
  ```

  - `t` is CLOCK_MONOTONIC at the drain.
  - `t_ev` is the event's own monotonic time: `t − (free_now − free)/90000`, exact to 32
    ticks plus the SPI latency.
  - `stc` and `free` are the raw stamps. `ovf` is the cumulative counter.
  - Payload field names per code are in `navtrace_fields()`. HLI_ARM's `late_ticks` is the
    signed low-20-bit `stc − sptm`, so a positive value means the buttons went live late.
- **Other lines.**
  - The first drain after an arm writes a `DRAIN_START` line (`free_now`, `stc`, fill and the
    counter baselines) and tags its entries `"backlog":true`. They may predate the arm, and an
    entry older than 23.3 s has an aliased `fts`.
  - An `ovf` or `merges` increase writes a `LOST` line (`dropped`, `merged`), so a gap is never
    silent.
- **Cost (estimated, not measured).** A full drain is 10 + 5 × 64 = 330 SPI words on the poll
  thread that also services the core's SD reads. At a few hundred ns per word through the
  HPS–FPGA bridge, that is ~0.1–0.3 ms, and it only happens when 64 events are waiting. An
  empty drain is 10 words. ⏳ Measure on the rig (time `navtrace_drain` with a full FIFO).

### Fabric cost (estimated; no compile was run)

- **M10K:** 2 (256 × 80, inferred via the `dram` idiom: `ramstyle "M10K, no_rw_check"`, write
  and registered read in one `always`). Confirm the "Inferred altsyncram" line for
  `nav_trace|mem` in `DVD.map.rpt` at the first fit.
- **Registers:** ~375:
  - edge-detect copies: 114
  - pending bits and latched payloads: 98. X0–X2's 78 latch bits are constant while tied off,
    and are pruned.
  - pointers and counters: 50
  - readout, including the 65-bit header snapshot: 112
- **ALM:** ~200–250, against the ~200 target. The largest pieces are the 16:1 payload mux,
  the 33-bit STC subtract and the header/entry readout mux.
- **If the fit is tight,** in order of value lost per ALM:
  1. drop the header snapshot and read `free`/`stc` live (−65 FF; a tick between words 5/6 or
     7–9 then tears the value)
  2. drop the PGC source
  3. narrow `ovf`/`merges` to 8 bits
- **Timing.** Everything is clk_sys (27 MHz). Nothing touches clk_dec or clk_mem.

### Limits (never silent)

- `fts` aliases for an entry older than 23.3 s at its drain. The first drain's entries are
  tagged `backlog`.
- STC_JUMP deltas beyond ±372 s alias mod 2^26. The entry's new `stc` is exact.
- Only GPRMs are logged (data RAM 0x00..0x0F). SPRM writes are not.
- HLI_ARM carries `h_sptm[19:0]`. Its lateness wraps at ±5.8 s.
- One code per source. A source firing twice within its drain latency is one entry plus a
  `merges` count.

### Next steps

1. Fit: confirm the 2 M10K and the ALM delta, and re-sweep the seed if needed (CORE_VERSION is
   already per-branch).
2. HIL: arm `/tmp/dvd_telem_fast`, play a menu disc, and check that `/tmp/dvd_navtrace.jsonl`
   shows HLI_ARM / ARMED / BTN_ACT / CELL_CMD / GPRM in the expected order. Measure a uinput
   key's `t_ev − send time`.
3. ✅ On the #176 branch: X0..X2 wired (`dev-cellcmdhold6`: `h_so` / `nxt_early` / `cc_aud_low`; from `dev-cellcmdhold7`: re-judge / fallback / `cc_aud_low`).
