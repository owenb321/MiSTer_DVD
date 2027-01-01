---
name: release
description: Cut and publish a GitHub release of the MiSTer DVD core — gather release notes from every PR merged since the previous release, land the one release commit that sets CORE_VERSION and reconciles the manual, build the timing-clean .rbf, create the draft that CI packages (Main + install zip), and smoke-test it. Use when the user asks to cut, make, or publish a release.
---

# Cutting a DVD core release

Publishes a GitHub release for `owenb321/MiSTer_DVD`. Two build outputs (FPGA `.rbf` via
Quartus, `MiSTer_DVDcss` Main via the ARM toolchain) plus a packaged zip, with notes drawn
from the PRs merged since the last release.

## Versioning — the one-commit invariant

> A bare semver lives in **exactly one commit per release** — the release commit. Any
> build whose OSD shows `v0.4.0` came from that commit and no other.

- **`CORE_VERSION` in `dvd/emu.sv`** carries `dev-<slug>` on a feature branch. On `main` it
  carries **whatever the last merged feature left** — there is no post-merge reset (retired
  2026-09-08, by user decision; see `CLAUDE.md` "Merging a PR"). Step 0 below sets it to
  `v<semver>` for the release, and it STAYS there — nothing resets it afterwards. The next
  feature branch sets its own `dev-<slug>` in its first commit. Shown in the OSD as
  `` `CORE_VERSION` `BUILD_DATE` ``.
  `build_release.sh` refuses a `dev-` string on a publishable `--release` build and refuses
  a bare semver on a dev build, so the invariant is mechanical rather than remembered.
- **Release tag = `v<semver>`** (e.g. `v0.4.0`); title = `v<semver>` and nothing
  else (by user decision, 2026-11-22: no headline in the title).
  (This replaces the older `v<version>-<yyyymmdd>` tag format — pure semver now.)
- **Zip = `MiSTer_DVD_v<semver>.zip`** (produced by `tools/package_release.sh`).
- **★ The `.rbf` filename stays `DVD_YYYYMMDD.rbf` — date only, NEVER a version.** This is
  required, not stylistic: MiSTer's core browser and update scripts parse the `YYYYMMDD`
  out of the filename to decide which build is newest. A semver there breaks update
  detection. `build_release.sh --release` already produces this name. Date and semver never
  collide: date lives in the filename (for MiSTer), semver lives in the tag/zip/OSD (for
  humans).
- `BUILD_DATE` (`yymmdd`) is regenerated per compile; do not extend it. Both it and
  `CORE_VERSION` are part of `CONF_STR` = part of the netlist, so either changing re-rolls
  the fitter seed lottery — which is why the version edit rides in ONE commit with the docs
  sweep, so the release needs exactly one compile.

## Preconditions

- On `main`, clean tree, and every feature branch intended for this release is already
  merged (use the `merge` command for any that aren't).
- **The manual matches what is shipping.** `python3 tools/docs_check.py` and
  `mkdocs build --strict` both pass. If a release note would claim something the manual
  does not say, fix the manual first — it is the published contract.
- `CORE_VERSION` currently reads whatever the last merged feature left (a `dev-<slug>`);
  it is set to the semver by step 0, not before. Decide the number against the **whole** unreleased delta on `main`, not the last
  branch merged — several patch-looking merges can add up to a minor release. The
  patch/minor/major rules are in `CLAUDE.md` "Versioning and publishing releases".

## gh auth

`gh` is not authenticated by default here — pull the token from git credential (see the
`gh-cli-not-authenticated` memory):

```bash
export GH_TOKEN=$(printf "host=github.com\nprotocol=https\n\n" | git credential fill | sed -n 's/^password=//p')
```

## Steps

In execution order. Steps 1-2 come before any build because the version number depends on
what the notes say, and because `CORE_VERSION` is part of the netlist — deciding it late
would cost a second compile.

1. **Gather the notes.** Every PR merged since the last release (recipe in "Release notes"
   below), in the format codified there. Then run the `docs-sweep` skill over
   `<prev_tag>..HEAD`: you have just read every PR, so asking of each one "does this change
   controls, an OSD option, an on-screen message, install steps, or compatibility?" is
   nearly free. Fix the owning page in `site/content/` for anything stale.
   What the notes contain decides the version (patch / minor / major — see `CLAUDE.md`).

2. **Land ONE release commit** on `main`, containing the docs-sweep edits **and**:
   - `CORE_VERSION` in `dvd/emu.sv` → `"v<semver>"` (from whatever `dev-<slug>` main carries).
   - `extra.released_version` in `mkdocs.yml` → `<semver>` (no `v`). The release workflow
     **refuses to package** if this disagrees with the tag: it drives the "latest release is
     vX.Y.Z" banner on every manual page.
   - the "Current as of **vX.Y.Z**" line in `site/content/reference/compatibility.md`.
   - sweep out any leftover `!!! info "Unreleased"` admonitions (the convention was
     retired 2026-09-09 now that the site deploys only on a release publish, but old ones
     may still be lying around).

   **One commit, one netlist, one compile.** `CORE_VERSION` lives in `CONF_STR`, so
   splitting the bump from the docs commit buys a second netlist and a second seed decision
   for nothing. Commit everything: the workflow checks out this exact commit, so anything
   uncommitted would silently not be in the released Main, Scripts or `DVD_INSTALL.txt`.

   ⛔ **Do NOT push it yet.** This repository is public, so a pushed release commit announces
   the release, and "cut a release" is not permission to push. It stays local through the
   build and the smoke test, and goes out at step 5, on the maintainer's word (2026-11-01,
   by user decision, after one was pushed hours before anyone was ready).
   Verify locally first: `python3 tools/docs_check.py && mkdocs build --strict`.

3. **Build the core (timing-clean).** Quartus, in the pinned container:
   ```bash
   USE_DOCKER=1 ./build_release.sh --release --compile   # -> releases/DVD_YYYYMMDD.rbf + .rbf.json
   ```
   `--release` refuses to pack a timing-marginal netlist, and now also refuses to build at
   all unless `CORE_VERSION` is the release semver. **Never ship a `_MARGINAL_` .rbf** — if
   it comes back marginal, re-roll with `tools/seed_sweep.sh` until clean. (Long compile —
   run it in the background and report the result.) It writes a provenance manifest beside
   the `.rbf`; the workflow needs both files.

4. **Record the fit in `DVD.qsf`'s seed ledger.** `jq . releases/DVD_YYYYMMDD.rbf.json` has
   every number the entry quotes (seed, both clk_dec corners, ALM/RAM/DSP), and the workflow
   reprints them as a table in its run summary.
   **Both `fmax_check` lines are gates** (`clk_dec` ≥ 86, `clk_mem` ≥ 90, since
   2026-10-09). The sweep ranks seeds on the worst corner over both clocks, but writes the
   LAST seed it fitted into `DVD.qsf`, not the best — set it by hand.
   **Then run `USE_DOCKER=1 tools/clock_check.sh` on the fit that ships** (about 30 s;
   it needs the fit on disk, so run it before anything else compiles) and quote its
   verdict line in the ledger. It covers every clock's own setup/hold/recovery/removal at
   all four corners, which `fmax_check` cannot (`docs/timing.md`). A FAIL blocks the release;
   a WARN is a judgement to record.

5. **Smoke-test locally, then push and create the draft.** Run the `release-smoke` skill on a
   zip packaged locally (`tools/package_release.sh`, with a Main from `USE_DOCKER=1
   ./main/build_main.sh`): same script as CI, nothing public yet. Show the maintainer the
   report and the notes. Only when they approve: `git push origin main`, then:
   ```bash
   ./tools/publish_draft.sh v<semver> --notes /tmp/relnotes.md --title "v<semver>"
   ```
   It pre-flights locally (version matches the tag, tree clean and pushed, core
   non-marginal, manifest matches the `.rbf`), creates the **draft** with the `.rbf` +
   manifest attached, and dispatches `.github/workflows/package.yml`. CI validates the core,
   builds `MiSTer_DVDcss`, re-runs `docs_check.py` + `mkdocs --strict`, packages the zip and
   attaches the four assets it owns.

   ⚠ **A draft cannot trigger a workflow** (GitHub does not fire `release:created` for
   drafts) and **has no git tag** — hence the explicit dispatch, and hence the workflow
   checking out the SHA from the manifest rather than `refs/tags/`. Do not "simplify" it to
   `on: release`.

6. **Check what CI packaged, then publish.** The full test ran in step 5, so keep the public
   window short: run `release-smoke`'s step 1 on the draft's own assets, which catches what CI
   packaged differently (a Main from the wrong commit, a missing file), plus a boot and a disc
   playing from them. The full run ends with a GO / NO-GO report plus a short list of
   maintainer items (the OSD About line reading `DVD v<semver> <yymmdd>` is one, since a
   screenshot cannot see the OSD). Publish only on GO and the maintainer's word.
   ```bash
   gh release view v<semver> --web        # confirm all five assets are attached
   gh release edit v<semver> --draft=false
   ```
   Publishing creates the tag. The `/releases/latest` URL the README links to updates
   automatically — no README edit per release.

   ★ **Publishing is also what deploys the manual.** `.github/workflows/docs.yml` runs on
   `release: published` and builds the site from this release's tagged commit
   (`site/content/` was last deployed at the PREVIOUS release, so every doc change merged
   since goes live here). Check it landed:
   ```bash
   gh run list --workflow=docs.yml --limit 3
   ```
   If the manual then needs a correction before the next release, merge it to `main` as
   usual, then deploy from a branch cut off THIS tag with only that fix cherry-picked onto
   it — never from `main`, which would publish features nobody can download yet, and never
   by force-moving the tag, which the release assets and theypsilon's downloader db pin:
   ```bash
   git switch -c docs-v<semver> v<semver> && git cherry-pick <fix-sha> && git push -u origin docs-v<semver>
   gh workflow run docs.yml --ref docs-v<semver>
   ```

⛔ **There is NO version-reset step after publishing** (retired 2026-09-08, by user
decision). `main` keeps the release semver until the next feature branch sets its own
`dev-<slug>`, which is that branch's FIRST commit — see `CLAUDE.md` "Versioning and
publishing releases". The invariant still holds mechanically: `build_release.sh` **refuses**
a bare semver on a dev build, so the first build on the next branch fails fast with a
message naming the fix, rather than shipping a build that advertises a released version.

## Release assets (attach all four)

| Asset | For |
|---|---|
| `MiSTer_DVD_v<semver>.zip` | Complete install — extracts to SD root, drops the installer into the Scripts menu |
| `DVD_YYYYMMDD.rbf` | Core only — ISO-only users (physical disc is opt-in); most people want just this |
| `MiSTer_DVDcss` | The custom Main on its own — for updating an existing install (also in the zip, at its root) |
| `dvd_report.py` | Repro-bundle collector (also inside the zip's `Scripts/`) |

**The rule for what ships loose: an asset is attached separately when a user can need that
exact file on its own, without redoing a whole install.** Three qualify — the `.rbf`
(MiSTer's core browser and update scripts parse `DVD_YYYYMMDD.rbf` out of the filename),
`MiSTer_DVDcss` (the core and the Main are flashed separately and move at different rates,
so an existing install often needs only one of them), and `dvd_report.py` (the Main shells
out to it and puts *"Support bundle needs dvd_report.py in /media/fat/Scripts/"* on screen
when it is absent; a third-party updater may install the core and Main without any
`Scripts/`).

`install_dvdcss.sh` and `set_dvd_region.sh` stay zip-only: nothing outside the zip names
them, and they are only meaningful as part of an install.

⚠ **`MiSTer_DVDcss` used to be zip-only and the workflow's own `published-check` required
it anyway** — so every release failed that check, or had the binary attached by hand
afterwards. Corrected 2026-09-16 by decision: the upload step and the check now name the
same set. If you change what ships, change BOTH, in `.github/workflows/package.yml`.
The old argument for withholding it — that shipping parts a la carte lets someone assemble
a combination nobody tested — is still worth respecting: **the zip is the supported
install**, and the loose binary is for updating one.

★ **Nothing downstream consumes a loose asset.** theypsilon's `MultiDatabases/mister-dvd`
downloader database — which `Anime0t4ku/mister-companion` installs through — pins the ZIP
by URL, hash and size and does a `"selective"` extract of `MiSTer_DVDcss` and
`_Other/DVD_YYYYMMDD.rbf` from it. It fetches `libdvdcss.so.2` from its own repo, not
ours. ⚠ It also pins a specific version and the `.rbf` filename carries the build date, so
**that db needs regenerating for every release** — it is not automatic, and it installs no
`Scripts/` at all.

## Release notes from every PR since the previous release

Gather them mechanically so nothing is missed, then organize into human notes:

```bash
# publish time of the current latest release
PREV=$(gh release view --json publishedAt -q .publishedAt)
# every PR merged into main since then, oldest first
gh pr list --state merged --base main --limit 300 \
  --json number,title,mergedAt,author \
  --jq "[.[] | select(.mergedAt > \"$PREV\")] | sort_by(.mergedAt) | .[] | \"- #\(.number) \(.title)\""
```

If a PR spans branches or the boundary is fuzzy, cross-check against merge commits:
`git log <prev_tag>..HEAD --merges --format='%h %s'`.

Turn that list into notes. Write to `/tmp/relnotes.md` for `--notes-file`.

### ★ The notes format (codified 2026-11-22 from v0.9.0, v0.9.1 and v0.10.0)

Read the previous release's body (`gh release view <prev_tag> --json body -q .body`) and
match it. The shape, in order:

1. **No top heading.** Open with a plain paragraph of 2–4 sentences: what this release is
   about, in user terms (*"This release is about DVD games…"*).
2. **Which parts changed**, as one short paragraph: *"Both the core (`.rbf`) and the custom
   Main (`MiSTer_DVDcss`) changed. … so update both."* Or: *"Every fix is in the core … so
   updating the core alone is enough. The zip updates both as usual."* Say which features
   live in which part.
3. **`###` sections by area**, user-facing names: Audio, Video, Subtitles, Navigation,
   Interactive discs, Save states, Network shares, Physical discs. Only the sections this
   release needs, most important first.
4. **Each item is a paragraph, not a bullet**: `**Bold user-facing name** (#PR, fixes
   #issue).` then prose. Say what the user saw before, why (one plain sentence, no signal
   names), what happens now, and any caveat, such as what was tested or what needs
   `MiSTer_DVDcss`. A new OSD option says its page and default: *"a new setting on the
   Video page, **Off** by default"*. Use `"Since v0.X.Y, …"` for a regression. Use plain
   words, not RTL terms (`ascal`, `SPRM`, `HLI` and `EDID` never appear). An internal
   change folded into a user item gets one sentence at the end of its section, not its own
   item.
5. **`### Under the hood`**, always last before Thanks: internal rework in one paragraph,
   ending with *"None of this should change anything you can see or hear. If something
   that worked in v<prev> doesn't now, please report it."*
6. **`### Thanks`** (see below): the lead-in *"Thanks to everyone who reported bugs, asked
   for features or helped with this release:"*, bullets `- **name**, for <what> (#PR)`,
   closing with *"Reports like these are how most of these fixes happened, so keep them
   coming."*
7. `---`, then the **fixed install boilerplate**, copied verbatim from the last release
   with only the version changed: `**Installing or updating**`, the "Download
   `MiSTer_DVD_v<semver>.zip` and extract it … delete them if you don't want them around."
   paragraph, then `Manual: <https://owenb321.github.io/MiSTer_DVD/>`.

**One line per paragraph and per list item: never hard-wrap the notes.** A GitHub release
body renders every single newline as a line break, so text wrapped at a fixed width shows as
ragged short lines (v0.12.0 shipped like that and was unwrapped after publishing). Blank
lines separate paragraphs; headings, images and `---` stay on their own lines.

No "Generated with Claude Code" footer and no `@` mentions. Manual pages are linked by their
absolute `https://owenb321.github.io/MiSTer_DVD/…` URL. The **title** is the bare `v<semver>`, always
(by user decision, 2026-11-22). v0.9.0 and earlier carried a `— <headline>`; that is
retired. The opening paragraph does the headline's job.

### ★ Thanks section (mandatory, by user decision 2026-11-22)

Every release's notes carry a generic **Thanks** section for the users who reported bugs
or tested builds, through GitHub issues **or** Discord. Most reports arrive on Discord.

- **GitHub reporters** can be gathered: take each issue the release's PRs closed
  (`Fixes #NN` / `Closes #NN` in the PR bodies) and its `author.login`. Skip issues the
  maintainer filed themselves: those are usually Discord reports transcribed by the
  `field-report` skill.
- **Discord reporters cannot be gathered.** `field-report` deliberately strips Discord
  handles from issues (public repo), so the issue says only `_Reported via Discord_`. The
  names come from the maintainer: ask for them.
- Until the maintainer supplies them, the section holds a `TODO-THANKS` line.
  ⛔ **Never create the draft or publish while `grep -q TODO-THANKS` matches the notes
  file.** Check it right before `publish_draft.sh` and again before `--draft=false`.
- Write names in plain text, without `@`: an `@login` in release notes notifies that
  person, and that is the maintainer's call, not a default.

## Notes

- Physical-disc/encrypted-ISO support ships as part of the release now (the `MiSTer_DVDcss`
  Main + the installer), but stays **opt-in** — the bare `.rbf` alone plays decrypted ISOs.
- Historical `fj#NN` PR references are Forgejo numbers with no GitHub equivalent — leave
  them; new PRs use plain `#NN`.
- Link the manual in the release notes footer:
  <https://owenb321.github.io/MiSTer_DVD/>. It is the place to send anyone whose report
  turns out to be a setup question.
