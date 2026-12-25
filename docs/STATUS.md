# Status

The one-page view. Every session starts by reading this page and ends by rewriting it
(`CLAUDE.md`, "Session contract"; `/wrap-up` does the rewrite). It lives on `main` and is
current on `main` after every session, even while an area's code waits on its branch. The
detail is elsewhere: the areas and their prompts in `docs/build-order.md`, mirrored by the
Build tracker in Nimbalyst; each area's brief as the final message of its session (Area 1's
predates that and is a file, `docs/reviews/area-1-projection.md`, which records Adam's
answers at the top); one line per session in `CHANGELOG.md`; the scope of the areas that
waited on a spec, as Adam settled it on 2026-11-04, in the "Project O scope gaps" doc
(https://claude.ai/artifact/2wd3EJdEYcY1uf3zpvFtW6). The product was called Project O until
2026-12-24, and is Optic since: older commits, changelog entries and mockups keep the old name.

## Areas

State is one of `not started`, `in progress`, `brief waiting for approval`, `merged`.

| # | Area | Spec | State | Last session, or what is left |
| --- | --- | --- | --- | --- |
| 1 | Channel state and projection (`core/`) | `specs/3-channel-state-and-projection.md` | merged | Adam's `approved` on 2026-10-27; spec corrections applied (e57728f), `area/projection` merged into `main` with `--no-ff` (d7465b8), `swift test` and CI green on `main`, branch and worktree removed, task `shipped`. |
| 2 | Object model and library format (`core/`, `formats/`) | `specs/1-objects-and-format.md` | merged | Adam's `approved` on 2026-10-28 with one reversal (a missing transition degrades to the channel default, then to a zero-second cut; 78902ef on the branch); spec corrections applied (cc404c0), `area/format` merged into `main` with `--no-ff` (70bf958), `swift test` and CI green on `main`, branch and worktree removed, task `shipped`. |
| 3 | Command vocabulary: grammar, parser and printer, validation, OSC mapping (`core/`) | `specs/2-commands.md` | merged | Adam's `approved` on 2026-10-28 with the recommended answers; spec corrections applied (fd2f4d2), `area/commands` merged into `main` with `--no-ff` (06a3ef1), `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. |
| 4 | Engine spike (`engine/`): headless OEngine over OSC, two channels, two stacks, three hours clean | `specs/4-render-pipeline.md` §15 | merged | Adam's `approved` on 2026-10-31; `area/spike` merged (e735052); the soak fixes (2074bd6) and the §13 memory breakdown (87011b2) merged on his `approved`. Every display-side criterion of §15 held at the soak of 2026-11-02; the DeckLink criteria wait for the bench run with a card, which Adam has deferred to a window he sets aside. The display-only soak of 2026-11-16, the first of everything merged since, holds the display, GPU, audio and watchdog lines and fails late text and the two memory lines, both fixed on `main` since Area 14. |
| 5 | Render pipeline, the rest: 1080i weave, text cache, thumbnails, multiviewer, measurement | `specs/4-render-pipeline.md` | merged | Adam's `approved` on 2026-11-03 with every recommendation taken; Spec 4 §2, §10, §13, Spec 2 §6 and Spec 1 §5 corrected (e8e1e3f); `area/render` merged into `main` with `--no-ff` (5b3f6ed), branch and worktree removed, task `shipped`. The weave's capture-rig check (§16) joins the bench run. |
| 6 | Stacks and presets: slots, boxes, text styles, resolution order, blackout and mute, offset +1 | `specs/6-presets-and-text.md` | merged | Adam's `approved` on 2026-11-11 as built, with every reading in the brief and its recommended answers; the Spec 3 §6 correction and ADR 0008's acceptance on the branch (85b4e88), `area/presets` merged into `main` with `--no-ff` (af3c948), `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. Spec 1 §2's `weight` went into Area 11's block. |
| 7 | Output sinks: display per screen, DeckLink with weave, output transitions | `specs/4-render-pipeline.md` §10 | merged | Adam's `approved` on 2026-12-01 ("approved for everything"), after the stop for review and a one-hour run with capture in place of three hours on his word, his second screen's repeats beside the card fixed on the branch first, as he had chosen on 2026-11-30; Spec 4 §15 corrected on the branch for the bench's 6G card; `area/sinks` merged into `main` with `--no-ff` (f799f96), `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. Built as bench verification and fixes (his answer of 2026-11-04) on a DeckLink SDI 4K whose SDI output is cabled to its own input. The display re-presents at the card's drift (about one per three minutes) accepted as they are; 2160p30 over the GPU budget on this iMac, as on `main` before. |
| 8 | Media pool: hash IDs, index, import by copy, poster frames, missing state | `specs/8-media-pool.md` | merged | Adam's `approved` on 2026-11-14 as built, with every reading in the brief and its recommended answers, and no spec correction proposed; `area/media` merged into `main` with `--no-ff` (2c1b3d6), `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. |
| 9 | Cues, lists and playlists: write/clear/hold, Go and Time triggers, sections, linked items, live pointer, next | `specs/7-cues-lists-and-playlists.md` | merged | Adam's `approved` on 2026-11-10 as built, with every reading in the brief and its recommended answers; `area/playlists` merged into `main` with `--no-ff` (af2209e), with its Spec 1 §4, §5 and Spec 5 §2, §4 corrections (e538f2b); `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. The gaps it named are accepted: a folder operation that fails on disk is only logged, and Area 12 takes the kept copies when it restores the last state. |
| 10 | Text editor: whole-list text document with cue breaks | `specs/11-edit-mode.md` | merged | Adam's `approved` on 2026-11-28, given once pasted cues were named by their text (G-53), with the brief's recommended answers (its readings as built, Find in the text editor waiting for v1.5, G-54); every spec correction (G-46 to G-54, with Spec 10 §4 and §8) went on the branch before its code; `area/text` merged into `main` with `--no-ff` (6a47cc8), `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. |
| 11 | Variables: Time, Date, Timer and Popup slots, captions over OSC | `specs/6-presets-and-text.md` | merged | Adam's `approved` on 2026-11-11 as built, with every reading in the brief and its recommended answers, and no spec correction proposed; `area/variables` merged into `main` with `--no-ff` (d4333fa), `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. Labeled slots came with Area 17 (Spec 1 §3, Spec 6 §6–§7, as corrected 2026-11-29). |
| 12 | Log and saving: command log with sources, continuous save, launch snapshots | `specs/9-log-and-saving.md` | merged | Adam's `approved` on 2026-11-15 as built, with every reading in the brief and its recommended answers; the Spec 9 §6 and §10 correction applied on the branch (7dbdf7d), `area/saving` merged into `main` with `--no-ff` (327454f), `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. |
| 13 | Show-mode UI (`app/`): three columns, grid, strip, preview and multiviewer, tabs, top bar, keyboard | `specs/10-show-mode-ui.md` | merged | Adam's `approved` on 2026-11-18 as built, with every reading in the brief and its recommended answers; the Spec 10 §14, §15 and §18 corrections applied on the branch (51abfca), `area/show` merged into `main` with `--no-ff` (02bff6f), `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. He went over the app himself that day and found it generally ok, with problems pausing and seeking to track down later (Needs Adam, Decisions). The last stage's checks on a screen and the system's accessibility audit are still owed; Adam lifted his pause on display tests on 2026-11-18, in the Area 14 session, and neither has been run yet. Settings… and Bind a Key… came with Area 17, Lock Station and the lock tag with Area 18. |
| 14 | Edit mode, minimal: the Cues page with the inspector and palette, stack editor, channel sheet, preset editor with text styles, small editors for grades, transitions, audio transitions and macros; the render and uses queries | `specs/11-edit-mode.md` | merged | Adam's `approved` on 2026-11-28, with a twenty-minute soak of ef279ac accepted in place of a green three-hour run; every spec correction (G-8 to G-45, Specs 3, 4 and 9, American spelling) went on the branch before its code; `area/edit` merged into `main` with `--no-ff` (a08c5d2), `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. |
| 15 | Macros, basic: command lists without guards, the clears tab | `specs/2-commands.md` | merged | Adam's `approved` on 2026-11-10 as built, with every reading in the brief; `area/macros` merged into `main` with `--no-ff` (8ae03ef), with its Spec 2 §3, §5, §6, §9 and Spec 1 §2 corrections (1894f17); `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. |
| 16 | Audio, basic: routing to numbered outputs, gain | `specs/4-render-pipeline.md` §11 | merged | Adam's `approved` on 2026-11-04 with every reading as built; `area/audio` merged into `main` with `--no-ff` (89641e9), branch and worktree removed, task `shipped`. The hardware path (a real device unplugged, a card) waits for the bench. |
| 17 | Settings: outputs, audio outputs, key bindings, media, startup and backup, the lock page, variables, tracking, thumbnails and engine, network, command bar | `specs/10-show-mode-ui.md` | merged | Adam's `approved` on 2026-11-29, after his answers to the brief took every recommendation and what they asked for was built on the branch: labeled timer and popup slots, the windows moving only on Keep, Spec 4 §2's clock chosen at launch; with the fixes from his tries (fields that keep the caret, checked by a sweep of every field in the app; a binding's command picked in the command browser). Every spec correction went on the branch before its code (0a4456d, f9b264d, 795f591); `area/settings` merged into `main` with `--no-ff` (94a3ffe), `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. The soak it owed ran with Area 21 (2026-12-21). The black box's launch-only sinks came with Area 7; its edit checks run in the engine since Area 18 filled them. |
| 18 | Operator lock: passcode in the Keychain, edit mode blocked | `specs/10-show-mode-ui.md` | merged | Adam's `approved` on 2026-11-29, given after he tried the lock by hand in the try-out app built from the branch, with the brief's readings as built; Spec 10 §3, §11 and §12 corrected on the branch before the code (9db1ec4), the bench-run gate lifted on `main` (2081a74); `area/lock` merged into `main` with `--no-ff` (f83da7b), `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. |
| 19 | Engine API and first run: the local socket and the LAN API, topics and queries, the preview channel, first run | `specs/10-show-mode-ui.md` §2, §3 and §13 | merged | Adam's `approved` on 2026-11-16 as built, with every reading in the brief and its recommended answers; the Spec 4 §12 and Spec 10 §13 corrections applied on the branch (6554d0c), `area/api` merged into `main` with `--no-ff` (73ab889), `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. Its leftovers for Area 17 (a new campus name or API port reaching Bonjour and the listener only at the next launch; a screen's mode change moving only the output's window) came with Area 17. |
| 20 | UI performance (`app/`): measured first, then the grid, the strip, the tabs and edit mode updated in place | `specs/10-show-mode-ui.md`, `specs/11-edit-mode.md` | merged | Adam's `approved` on 2026-12-05 with the brief's recommended answers (the two missed targets accepted, the divider's left to Area 22, whose block now says so), after his try of the Release build; the fix from that try first (f8588d7: the strip moves at once when a taller tab comes in); Spec 10 §6, §18 and Spec 11 §13 corrected on the branch before the code (8845a02); `area/ui-performance` merged into `main` with `--no-ff` (622e5a0), `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. |
| 21 | Output performance and quality (`engine/`): what Adam sees on the outputs, measured, then fixed | `specs/4-render-pipeline.md` | merged | Adam's `approved` on 2026-12-22 ("Approved."), as built, with the brief's recommended answers to its readings (G-221 to G-240); a two-hour soak of its heavier show on both screens, which he took in place of three, stands on his answer; every spec correction on the branch before its code (acca44e, 7060e8b, c297e5c, 10f6482, e8e0c11, e3eb86a, 82f7cb6); `area/output-performance` merged into `main` with `--no-ff` (9d2ba3f), `scripts/ci-local.sh` green on the merged tree, pushed, branch and worktree removed, task `shipped`. |
| 22 | Look and consistency (`app/`): a written design reference, every view moved onto it, the playhead area | `specs/10-show-mode-ui.md` §4 | merged | Adam's `approved` on 2026-12-06 with every recommended answer ("Rec all, approved"), after his look at the brief found the spacing sloppy and the spacing round answered it on the branch; Spec 10 §4 (the design reference, the spacing rule, the radio button, switch and overlay rows), §7, §15, §18 and Spec 11 §2, §9, §10, §13 corrected on the branch before the code (b1a0709, 73d8ecf, fec848a); `area/look` merged into `main` with `--no-ff` (4ee68d5), `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. |
| 23 | Tracking lanes per channel (edit mode): a toggle on each channel, every tracked attribute with its default, values set from the lane | `specs/11-edit-mode.md` §4 | merged | Adam's `approved` on 2026-12-06 ("consider this overall approved"), given with one last change built first (G-72: the default's words alone, with no line), after his tries of the Release build at each round: the brief's (G-55 to G-61), round two (G-62 to G-66) and round three (G-67 to G-71); every Spec 11 correction went on the branch before its code (35aa591, 02aa1dd, 688b5ea, 1f3b5a3); `area/lanes` merged into `main` with `--no-ff` (cdbb662), `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. |
| 24 | Cue tiles (show mode): chips for what a cue changes, a tile size, changes-only thumbnails | `specs/10-show-mode-ui.md` §6, `specs/4-render-pipeline.md` §10 | merged | Adam's `approved` on 2026-12-06 ("Looks good, approved."), after his try of the branch with `main` (Area 23) merged into it on his word, with the brief's recommended answers: ⌘= beside ⌘+ for Larger Cues and Spec 10 §6's "+N" example quoting the app, on the branch first (8f8c036, ff6b958), the slider's 19.6 ms step accepted for now, the readings as built; every spec correction on the branch before its code (5c46eee, 1aecad5, 82f50b7, 8f8c036); `area/cue-tiles` merged into `main` with `--no-ff` (59c981a), `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. |
| 25 | Sections: a start of their own, distinct copies, the start marked, changeable colors | `specs/7-cues-lists-and-playlists.md` | merged | Adam's `approved` on 2026-12-07, after his try of the branch's Release build ("Ok looks good"), given once one change was made, View ▸ Section Names (G-86, built on the branch first: 51fafed, 58c143d), with the brief's recommended answers; every spec correction on the branch before its code (f0baf4a, 810f767, 51fafed); `area/sections` merged into `main` with `--no-ff` (67fd3c4), `scripts/ci-local.sh` green on the merged tree, pushed, branch and worktree removed, task `shipped`. |
| 26 | Seek step and the in/out inspector | `specs/10-show-mode-ui.md` §7, `specs/11-edit-mode.md` §4 | merged | Adam's `approved` on 2026-12-08, after his try of the revised brief's build, given once the cue thumbnails that went stale after a thumbnail frame or a grade were fixed, with the brief's recommended answers; every spec correction on the branch before its code (2bcaf3e, 2c3ec7c, 962f681, 8316283, 8b0ac2e; Spec 11 §14's G-87 to G-114); `area/in-out` merged into `main` with `--no-ff` (9df2984), `scripts/ci-local.sh` green on the merged tree, pushed, branch and worktree removed, task `shipped`. |
| 27 | End actions with an offset: a transition at the end, started before the out-point | `specs/4-render-pipeline.md` §6 | merged | Adam's `approved` on 2026-12-08 ("This looks good to me, approved."), as built, with the brief's recommended answers to its six readings; no soak, on his word at stop 2; every spec correction on the branch before its code (1c93719; Spec 11 §14's G-120 to G-131 and G-168); `area/end-actions` merged into `main` with `--no-ff` (6904de4), `scripts/ci-local.sh` green on the merged tree, pushed, branch and worktree removed, task `shipped`. |
| 28 | The command log: every command the engine runs, from every source, in a log beside the command bar | `specs/10-show-mode-ui.md` §9 | merged | Merged 2026-12-08 (230b2fa) on Adam's `approved` after his third try of its build, as built, with the recommended answers to its twelve readings (G-171 to G-180, G-183, G-184); the four faults his tries found fixed first (G-170, G-181, G-182). |
| 29 | Every command in the command browser: each command and each edit with a form, for macros and key bindings | `specs/11-edit-mode.md` §4 | shipped | Merged 4e09d6a on Adam's `approved` ("Ok approved.", 2026-12-13) after his try of round 2, as built, with the recommended answers to its five readings (G-209 to G-212, G-214). Built after his answers to its plan (G-185 to G-190) and at stop 1 (G-191 to G-208), the corrections on the branch before the code (90bd786), OCore's edit tables public (8e51aaa); round 2 after his first try made the forms' look consistent and built his answer, one edge (c8bba93, G-213 in 026fe19). |
| 30 | Timecode in, and files that follow it: following per file, song starts, the readout and Settings, and MTC | `specs/12-timecode.md` | merged | Adam's `approved` on 2026-12-24 as built, with every reading in the brief and its recommended answers, and no soak before the merge; `area/timecode` merged into `main` with `--no-ff` (5859282), its code the same as 6d3ca37's, which `scripts/ci-local.sh` and the branch's full hosted run had passed, pushed, task `shipped`. Built in four stages from 2026-12-23, beside Area 33. Reading LTC became Area 34 on his answer. Still to be tried: MTC from a real console or interface. |
| 31 | The timecode timeline (edit mode): cues that fire at a time, times typed, grabbed or recorded, the internal clock | `specs/12-timecode.md` §12 | not started | Spec needed first: a page of its own. Area 30, which it builds on, is on `main`. |
| 32 | Timecode out: sending LTC and MTC, and `[Timecode]` on a stage screen | `specs/12-timecode.md` §12 | not started | Spec needed first: a page of its own. Area 30, which it builds on, is on `main`. |
| 33 | Optimize on import, and audio sets: files that wouldn't play right converted as they come in, a folder of songs as one item | `specs/13-optimize-and-audio-sets.md` | merged | Adam's `approved` on 2026-12-24 as built, with every reading in the brief and its recommended answers, and no soak before the merge; `area/optimize` merged into `main` with `--no-ff` (b96d986), its code the same as 499ab94's, which `scripts/ci-local.sh` and the branch's full hosted run had passed, pushed, task `shipped`. Built in four stages from 2026-12-23, beside Area 30. Still to be tried: a real iPhone clip, when he has one, and a set on a real sound device. |
| 34 | LTC in: the timecode reader, an app of its own that listens to an audio input | `specs/12-timecode.md` §3, §8 and §9 | not started | Can start now that Area 30 is on `main`. It opens with Adam's restart into Recovery, for macOS's orange dot, which showed on both his screens. Settings shows LTC disabled until then. |
| v1.5 | After the pilot: runtime undo, library mode and local copies, NDI, live inputs, audio transitions, pre-flight report, matching loudness, macro guards and the scheduler, lookahead polish, distribution (Syncthing run by Optic, pausing a location's updates), export and import | `docs/build-order.md` | not started | Specs wait until the pilot is scheduled. Each row has its own task in the Build tracker; Distribution widened and Export and import added on 2026-12-02; Optimize on import became Area 33, and matching loudness a row, on 2026-12-23. |
| v2 | Slide designer, Art-Net timecode and the playlist timeline, custom transitions, CCLI reporting | `docs/build-order.md` | not started | Deferred. |

## Now

**No area is live.** Next is the logo, in a session with no area number, then Area 34, LTC in,
whenever Adam can restart his Mac into Recovery, or Area 31's spec if that has to wait (Next). Only
one session at a time runs `scripts/ci-local.sh`, a timing test, or anything on his screens or
sound devices.

**The new name, Optic, merged** (3c488ae, 2026-12-24) on Adam's `approved` ("Looks good, you should
rename the repo as well yes. Approved."), after his try of the branch's Release build, as built,
with the brief's recommended answers (Spec interpretations, G-350 and G-351). He had decided on
2026-12-23 that Project O is called Optic. `main` now has: the app as `Optic.app`,
`org.lcbc.optic` to macOS, built from `app/Optic.xcodeproj`; the LAN API advertised as
`_optic._tcp`; the Keychain items under the service "Optic"; a new install's roots in `~/Optic`, and
dropped files staged under `~/Library/Application Support/Optic/`; the app, the specs and the README
saying Optic everywhere; and three tests for names that are kept in two places and must agree
(85790a7). The names built on the letter O stay (`OCore`, `oengine`, the `/o/` OSC addresses), and
so do the checkout folder and the records. In `engine/` only names changed, and nothing on the
render thread, the decoders, the outputs or the audio, so no soak. The GitHub repository is
`ProductionLCBC/optic` since, on his word, and the old address redirects. In his try Optic came up
on his library with its settings copied across, both bundled fonts registered, a new API token made
and the LAN API open; a file dropped from the Finder wasn't among it, which a test covers. Its code
is the same as 850b107's, which `scripts/ci-local.sh` and the branch's full hosted run had passed;
`scripts/ci-local.sh` on the merge is green too, and `main`'s hosted run is started. The branch and
its worktree are removed, and `main`'s Release build is rebuilt. The session's scripts and probes are
in the main checkout's untracked `.build/optic-name-scratch/`.

**A tooling session, 2026-12-24: no session waits for GitHub's Macs any more**, on Adam's
answers to a form, after he asked whether CI could run on our own runner or locally, for our
commits alone. The waits and the timeouts are GitHub's, which is short of Macs (Housekeeping). A
branch's full hosted run is still started before its brief, but nothing waits for it, nor for
`main`'s after a merge; the check that counts is `scripts/ci-local.sh`, which nothing on GitHub
can start. The rules say so in CLAUDE.md (the loop, step 4), the common preamble in
`docs/build-order.md`, `/wrap-up` step 1 and Area 34's task. No runner is registered, and only
collaborators, which is Adam alone, can open a pull request, now by a setting with no end date.
Next for it: the local run's two new checks (Decisions). No spec or code changed.

**Area 30, timecode in and files that follow it, merged** (5859282, 2026-12-24) on Adam's
`approved` ("Approved."), as built, with the brief's recommended answers: its last readings as
they are (Spec interpretations, G-300 to G-349) and no soak before the merge; the next one run
for any reason covers it. `main` now has: a video or a sound file set to follow timecode, which
waits on its first frame, starts with its song, comes up on the right frame when its cue is fired
late, moves when timecode jumps, and freezes, runs on or plays on when it stops; each song's
start at its hour by its place, or where Timecode Start… puts it; and the app's side, in the top
bar, the strip, the Transport tab, the media inspector, the playlist, Settings and the command
browser. The engine reads MTC, which he tried with a small player on the build before Area 33 was
taken in: it followed well, and macOS asked for nothing. Reading LTC is Area 34 on his answer of
2026-12-24, with what the tests at the Mac found written into Spec 12 §3 and §8. The rule it
shares with Area 33 is in: a set never follows timecode (Spec 12 §5). Its code is the same as
6d3ca37's, which `scripts/ci-local.sh` and the branch's full hosted run had passed;
`scripts/ci-local.sh` on the merge and `main`'s hosted run are green too. The branch and its
worktree are removed, and `main`'s Release build is rebuilt. Not tried yet: MTC from a real
console or interface, the merged build on his screens, and a soak.

**Area 33, optimize on import and audio sets, merged** (b96d986, 2026-12-24) on Adam's
`approved`, as built, with the brief's recommended answers: its last readings as they are (Spec
interpretations, G-279 to G-292) and no soak before the merge. `main` now has: a file that
wouldn't play right, or a very large one, converted as it is imported, by a program of its own at
background priority that is paused at the first sign the show needs the Mac; the result held
against the original before it counts, and only it kept; Use the Original, Cancel and Optimize;
audio sets, a list of songs as one item, each crossing into the next, with Next and Previous
Song, made from a folder or in Edit Set…; and the app's side of both, in the pool, on cues and
strip cells, on the Transport tab, in the command browser and in Settings ▸ Media. In the
tests every frame came through at its own time, upright, in Rec. 709, with its sound to the picture's end; MPEG-2
coded a field at a time, and DV and HDV in `.avi`, are refused, since macOS can't read them.
Converting beside the heavier show for 140 seconds, headless, cost no late frame and no missed
sound. An independent review of each stage found faults, all fixed but for the one kept
as reading G-270. Its code is the same as 499ab94's,
which `scripts/ci-local.sh` and the branch's full hosted run had passed. Not tried yet: a real iPhone
clip, a set on a real sound device, anything on his screens, and a soak, which the next one he
sets aside takes in.

**The media fixes, merged** (cc95d37, 2026-12-23) on Adam's `approved` ("Approved."), as
built, with the brief's recommended answers: the six readings as they are (Spec
interpretations, G-241 to G-246), and no soak of their own, the next one he sets aside taking
them in. They were Part 1 of the plan he had built that day. `main` now has: the next cue's
video open and decoded to its in-point before the cue fires, so its first frame shows on the fire's
own frame; a start partway through a clip, by an in-point or a seek, decodes from the keyframe
before it, where it had decoded three seconds more; every pass of a clip's sound lasts as long
as its picture, silence filling what is short, so a loop no longer drifts; and a sound with no
picture plays as any timed media does, its position moving, a seek landing, its loop and its
end action working. Each began as a failing test, on the real decoder where a fake would have
hidden it. One spec sentence changed, before its code (9fdb6c0, Spec 4 §11). On his
clips, started ten and twenty seconds in, before and after by turns under the same load: 4K
H.264 from about 330 to 440 ms down to 53 to 95; ProRes 4444 from 125 to about 15; 59.94 HEVC
from 145 to 28; 1080 H.264 whose keyframes are 8 to 10 seconds apart up to 0.6 s, as before,
where the start falls late between two. The engine benchmark reads the same before and after,
with no late frame; and cues dissolving between two of his 4K clips every four seconds each
fired on their own frame, with no late frame, two decoders open each time it was read.
`scripts/ci-local.sh` was green on the merged tree, and so were the branch's full hosted run and
`main`'s on the merge, its app build once GitHub's Mac queue gave it a machine. No soak and no run on the screens. The branch and its worktree are removed, the session's probes, timings and logs kept, uncommitted, in the main checkout's
`.build/media-starts-scratch/`, and `main`'s Release build is rebuilt with the merge.

**A docs session, 2026-12-23: Spec 13, optimize on import and audio sets, accepted**
(b0d0e87). Adam asked for a plan for the v1.5 row, answered a form, and then the draft's
thirteen choices (Spec 13 §13), every one as drafted. A file that wouldn't play right, such as
an HDR or a sideways phone clip, or that is very large, is converted as it is imported, by a
background process that gives way to the show, and the library keeps only the converted file.
A folder of songs can come in as one set that plays them in order, each crossing into the
next. Its corrections to Specs 1 to 12 and `ARCHITECTURE.md` are applied, with ADR 0010
(06223b2), and Area 33 is in `docs/build-order.md` with its prompt and its task. The
conversion was tried first on ten made-up clips: every frame came through at its own time,
upright, with its sound in place, and the engine's own decoder played a result whole. macOS's
own HDR conversion came out too dim, so the spec has one of its own, by the published
standards. Still untried, and first in Area 33's second stage: a real iPhone clip, wide color
without HDR, interlaced and non-square files, and AV1, DV and MPEG-2. No code changed on
`main`. The tests are in the main checkout's untracked `.build/optimize-scratch/`.

**A docs session, 2026-12-23: Spec 12, timecode, accepted** (7a9317f). Adam asked for
timecode next and answered two forms, then the draft's choices (Spec 12 §13): every
recommendation, but the first slot's hour set for each Mac. A video or a sound file can be
set to follow LTC or MTC: it starts with the song, comes up at the right spot when fired
late, moves when timecode jumps, and freezes, runs on or keeps playing when it stops. Its
corrections to Specs 1 to 11 and `ARCHITECTURE.md` are applied, with ADR 0009 (167d769), and
Areas 30 to 32 are in `docs/build-order.md` before v1.5, each with its task. Before the spec
was written, throwaway apps on his Mac tried its one real risk, whether macOS lets the engine
listen to audio at all. It does, but it asks for the microphone whenever an app that declares
it opens a device with inputs, even to play, holds that device up until someone answers, and
asks again after every update; so LTC gets a small reader app of its own. LTC through
BlackHole read back right at every rate, through jumps and dropouts. Still open, for Area
30's first stage: macOS's orange dot, which may show on outputs that are screens. No code
changed on `main`. The probes are in the main checkout's untracked `.build/timecode-scratch/`.

**Area 21, output performance and quality, merged** (9d2ba3f, 2026-12-22) on Adam's
`approved` ("Approved."), as built, with the brief's recommended answers: its readings as
they are (Spec interpretations, G-221 to G-240), the last-good copies nothing reads left for
a later engine session (Spec corrections proposed), and ScreenConnect quit on the show Mac
during services (Housekeeping). Every spec correction went on the branch before its code.
`main` now has: the engine recording every frame a display holds or loses and why, only a
late video frame counted as a repeat, and the channels that showed a new video frame each
tick; the display's and the master clock's threads real-time; a display taking its drawables
from a `CAMetalDisplayLink`, never waiting for one, each frame on the glass 50 ms after its
tick at 60 Hz; a video drawn at less than two-thirds of its size averaged over a grid of
samples; a channel whose picture is unchanged not drawn again; previews and channel pictures
reading their pixels in pairs; the GPU judged by whether each tick's work is done in time,
never by its busy time, in what the engine sheds and in what the soak fails; the soak's
heavier show, five layers on the main stack and three on the confidence
(`tests/soak/heavy.json`, `tests/fixtures/heavy/`); a still loaded without leaving a decoded
copy behind; and an output's last-good copy keeping its memory through a stack switch.
`scripts/ci-local.sh` was green on the merged tree, and `main`'s full hosted run on the
merge, once GitHub's Mac queue, which cancelled two of its jobs again and again before they
ran a step, gave them machines that evening. The branch and its worktree are removed, its
records kept in the main folder's `.build/area-output-scratch/`, and `main`'s Release build
is rebuilt with the merge.

Its soak ran the heavier show on both screens on 2026-12-21, from 12:18 to 14:22, when the
Mac was needed and restarted; Adam took the two hours as enough. The GPU was never two ticks
behind, and there was no audio underrun, no late text after the first minute and no watchdog
event. Two lines failed, and the run stands on his answer. Output 1 lost 68 frames and
output 2 lost 96 against 24 allowed: 43 and 65 in the last minute as the Mac was taken back,
16 and 14 as ScreenConnect's ten-second screen captures started and stopped (four of the six
confirmed in the system log, the first two by the same pattern), 9 and 8 as the windows
opened, and none and 9 otherwise. The memory it judges rose from 977 to 1515 MB after minute
ten and was flat from minute 50, for two causes since fixed with tests: decoded copies of
stills (47e4c1b) and the last-good copy remade at a stack switch (a3d0163). The heavier
show, headless, now holds 511 to 525 MB over four passes where it had climbed from 522 to
622; the fixes have not been soaked on the screens.

**A docs session, 2026-12-19: the GitHub page cleaned up** (3cca765, pushed on Adam's
word). He asked for the page to read as someone landing on it would want, with no internal
spec language, in his own style and with none of the label-and-fragment writing. The README
is rewritten in plain sentences: what the app is and who builds it, where it stands, how it
works (the engine and the app apart, one set of commands, tracking cues, channels and
stacks, never black), what works today, what's next without area numbers, how to build it,
the layout, and the license as it was. It shows the show window, an offscreen render of the
test library (`docs/images/show-window.png`), until he sends a real screenshot. On GitHub
the About line is rewritten plainly, the nine topics he chose on 2026-12-07 are back (they
had gone from the repository since), and the empty Projects tab is off. `/wrap-up` step 7
now keeps the README in plain words. No spec or code changed.

**The show grid's cue size in whole numbers a row, merged** (4587eb2, 2026-12-13) on
Adam's `approved` ("Looks good, approved.") after his try of the branch's Release build, as
built, with the recommended answers to its five readings (Spec interpretations, G-216 to
G-220) and no change to the divider's drag. It was a small ask of his after Area 29: "can we
make the zoom on the show page snap to only show widths of x number of thumnails, I.e. 2
wide, 3 wide, etc. No inbetween. Ideally with markers on the slider". He answered in a form
that the number stays when the window or a divider changes the grid's width (G-215). Spec 10
§4, §6 and §18 and Spec 11 §14 were corrected on the branch before the code (10cca41).
`main` now has: the cells filling the row edge to edge, chosen as a number a row from two to
as many as fit at 180 points, four at first; a resize keeping the number, fewer showing where
180 won't fit and the number coming back as the grid widens; the size slider stepping from
one number to the next with a mark under the head at each, its arrow keys, ⌘+, ⌘= and ⌘−
stepping one and a pinch one for each quarter; `view.json` keeping `cueColumns`, the old
width ignored. The benchmark, Release: a step of the right column's divider 13.4 ms before,
34.8 ms after (Area 20's target 16), the cells re-laid and redrawn at nearly every step,
accepted with his approval after his try; the size slider 25.2 ms a step.
`scripts/ci-local.sh` and the branch's full hosted run went green on bad0d1c and
`scripts/ci-local.sh` on the merged tree, and `main`'s hosted run is green on the merge. The
branch and its worktree are removed, and the Release try-out app is rebuilt from `main`
(`.build/xcode` in the main folder). The session's scratch (benchmarks, renders, logs) is
kept, uncommitted, in the main checkout's `.build/cue-columns-scratch/`. Next is still
Area 21.

**Area 29, every command in the command browser, merged** (4e09d6a, 2026-12-13) on Adam's
`approved` ("Ok approved.") after his try of round 2, as built, with the recommended
answers to its five readings (Spec interpretations, G-209 to G-212 and G-214). Every spec
correction went on the branch before its code: his answers to the plan and at stop 1
(90bd786: Spec 11 §4, §9, §13 and §14, Spec 10 §11, §15 and §18, G-185 to G-208) and after
his first try (026fe19: Spec 11 §4 and §14, G-213). `main` now has: the command browser at
760 by 560, a searchable tree of every Spec 2 §3 command and every edit, each with a small
form of pickers beside the tree and its canonical text under the form, and a typed line at
the foot for anything; the edits by object under Library Edits and Machine Edits, each
picking which one, the action and the field, its value control set to the field's current
value; the later commands dimmed with their version; a cue's palette without Channels, the
edits and what changes the library, a cue's command that changes the library warned of;
Edit… on a cue's and a macro's command rows, and Change in Settings ▸ Key Bindings, opening
the browser filled in, the old one-line editor gone; every prompt on Spec 10 §4's rule
(G-204); OCore's edit field tables public and read-only, the area's one change under
`core/` (8e51aaa). Round 2, after his first try ("Functionality looks good overall but the
UI leaves something to be desired at points, especially in consistency and how the multi
select fields are laid out, with some having significant blank spaces"), made the forms'
look consistent (c8bba93): one edge on his answer (G-213), every picker, field and
segmented control spanning the form's column, segments sharing it evenly, numbers and times
72 points with their unit; "Nothing to pick" in an empty picker; a field's path shown once;
the menu chevron drawn beside a section's or a map key's field; no number read twice; a
lone note at the edge; the canonical text wrapping at words. Tests build every command and
every edit from its form, print and parse it, send each edit to the engine's editor on the
fixture, and lay out every form and action against the one edge. `scripts/ci-local.sh` was
green on the branch (c8bba93, 3215 tests) and on the merged tree (4e09d6a), main's
hosted run green on the merge, and the branch's full hosted run green on its second try (the first failed once in Area 22's
TransportLookTests `test_theTimesAreWrittenOnceASecondNotEveryFrame`, its thirty head steps
crossing a second of the wall clock on the slow runner; worth a look if it fails again, as
is Area 13's ScriptedEngineTests socket test, which failed once in ci-local on 2026-12-09).
The branch and its worktree are removed, the task is `shipped` in `docs/build-order.md`
and the Build tracker, and the Release try-out app is rebuilt from `main` (`.build/xcode`
in the main folder). Next is Area 21.

**Area 28, the command log, merged** (230b2fa, 2026-12-08) on Adam's `approved` ("Tested,
worked well. Approved.") after his third try of its build, as built, with the recommended
answers to its twelve readings (Spec interpretations, G-171 to G-180, G-183 and G-184).
Every spec correction went on the branch before its code: at stop 1 (f493bd9, and 286c40a
for the crash commands he added, with CLAUDE.md's one exception for them; Spec 11 §14's
G-132 to G-167) and after each of his tries (d234e39, G-170; 014c899, G-181 and G-182).
`main` now has, in the engine: the fire record's `by`, `cue` and `label`; the `commands`
topic sending each log line once, as written, with notes and every source's refusals; the
`commands` query, open to the LAN; the crash commands (`system crash engine`, `system crash
app`, `system hang engine`); the engine opening the app again when its connection closes
with neither `bye` nor `stop`, as soon as macOS has let the ended app go and trying again
every half second for ten seconds while macOS refuses; and `last.json` keeping each
channel's playhead, so a relaunch picks media up at most a second before the engine
stopped. In the app: the command log over the bar at the top of the center, with Sources,
the search and the count in its header, collapsing to its header, its height set by a
divider, View ▸ Command Log; a cue's and a macro's lines under the line that fired them; a
fader's burst folded into one line with a count; a click putting a line's command in the
bar; the bar on the spacing rule at 76 points; one table of source words for the log, the
strip and the announcements; the app naming itself with `app`, saying `bye` before it quits
on its own, and ending a crash of its own quietly, with no macOS dialog and no crash report.
His tries found four faults, all fixed before the merge: `system crash app` took the engine
down too (a Swift check on the system's answer, ff36f5d); a relaunch started media from the
top (bcb322b); the engine asked macOS to open the app five milliseconds after the crash,
while macOS still held it, and gave up when refused; and macOS's own "quit unexpectedly"
dialog was the only way back (ff4d09f). The burst benchmark, Release, ms of the app's main
thread per second of a fader's OSC: bar off 27.9 before and 29.7 after, the log collapsed
29.5 (the bar on, 29.3 before), the log open 44.5, the longest stall 2.03 ms against 4, idle
as before. `scripts/ci-local.sh` went green on the merged tree (3,178 tests) and the branch's full hosted run on ff4d09f (its app build rerun after a queue cancel), and `main`'s hosted run is green on the merge. No soak: nothing on the render thread changed. The area's scratch
(corrections, mockup parts, benches, logs) is kept in the main checkout's
`.build/area-command-log-scratch/`; branch and worktree removed, task `shipped`, `main`'s
Release build rebuilt.

**Area 27, end actions with an offset, merged** (6904de4, 2026-12-08) on Adam's
`approved` ("This looks good to me, approved."), as built, with the brief's recommended
answers to its six readings (Spec interpretations: Channel's Transition disabled on a cue
whose item's Clear names a transition, G-169; the strip's Clear keeping the clear's
settings; the form's refusal of an offset past the media's length; a field keeping what is
typed across another control's change; the Transport tab's times measured; the clear
line's words to VoiceOver). No soak, on his word at stop 2. Every spec correction went on
the branch before its code (1c93719, the corrections of Specs 1, 2, 3, 4, 8, 10 and 11 and
the drawing; Spec 11 §14's G-120 to G-131 and G-168). `scripts/ci-local.sh` and the
branch's full hosted run went green on fdefac0, and `scripts/ci-local.sh` and `main`'s
hosted run (its app build rerun after a queue cancel) on the merged tree. `main` now has: a media item's end action,
Loop, Hold or Clear, on a cue's write (falling back part by part to the item's), in the
item's defaults (`defaults.end`), or live (`channel N end clear transition R DURATION
offset DURATION`); a Clear with a transition of its own, the channel's or a chosen one, and
an offset before the out-point that defaults to that transition's length; the engine
starting the clear at the out-point less the offset on the picture's own clock (the
sound's when the media has sound), the media playing out under it, a `play` past the start
clearing on its own frame, a live end change reaching media already playing, and the
`channels` topic carrying `endTransition`, `endOffsetMs` and `endStartMs`; two faults on the
real decoder fixed (a Loop changed to Hold near the loop point let the sound play the next
pass; the picture held the next pass's first frame). In the app: the media inspector's At
the end pop-up, with its Clear with and Starts rows and the clear's ramp on the scrubber,
in a cue's content popover and in Defaults…; the Transport tab's clear line ("Dissolve 5.0 s
· from 1:25") and its form; the strip's End Behavior ▸ checking the one in force; plain
names for the new commands. The approved mockup is `docs/mockups/end-actions.mockup.html`.
`main`'s Release build is rebuilt with the merge, and the Desktop's chooser lists it. The
area's scratch (corrections, mockup parts, renders) is kept, uncommitted, in the main
checkout's `.build/area-end-actions-scratch/`.

**Area 26, seek step and the in/out inspector, merged** (9df2984, 2026-12-08) on Adam's
`approved`, given after his try of the revised brief's build: "Looks good menu wise,
although some of the cue thumbnails fail to update when changing media thumbnail in the
edit view or applying a grade. If that can be fixed consider this approved." He chose the
fix's plan in a question, and it was built on the branch first, the spec before the code:
Spec 4 §10 corrected (8b0ac2e), then the engine with its tests (c6f9f37). A cue's
thumbnail, and `render`'s picture of a cue, now draw a pixel box's media through its
channel's grade, as on air (they never had, since Area 5), every thumbnail cached before
being drawn once more; and a thumbnail frame's picture counts the moment the media worker
writes it, the engine then drawing again the lists the app has asked for, each cue with
its `thumbnails` event, so the app needn't ask. `scripts/ci-local.sh` and the branch's full
hosted run went green on c6f9f37, and `scripts/ci-local.sh` on the merged tree. The
brief's recommended answers stand (its readings as built; the finding about a write's in
and out left for a session that may touch `core/`). `main` now has: Back and Ahead
stepping by the station's seek step, 5, 10, 15, 30 or 60 seconds, ten at first, chosen
from a menu by a right-click on either button (a ⌃-click, ⌃Return or VoiceOver's menu
action too), each button drawing the step in its symbol, kept in `view.json`; one media
inspector, in the content popover for a cue's media write and in Defaults… for an item,
the frame at the head from the engine's `render` query, a scrubber with In and Out
handles, the In and Out fields with Set In and Set Out, I, O, ⌥I, ⌥O and the arrow keys,
frame-exact on any file; `render`'s answer naming the frame it drew and its reader
starting a quarter of a second before the time (two frames on a slow video); Defaults…
sending `trimOutMs` first when both points move later; and an item's thumbnail frame
(`defaults.thumbnailMs`, any frame of a video), set by the Thumbnail row, Set Thumbnail,
T and ⌥T in Defaults… and in a cue's content popover, drawing the item's pool tile, cue
thumbnails and `render`'s pictures, never what goes on air. The approved mockup is
`docs/mockups/in-out-inspector.mockup.html`. `main`'s Release build is rebuilt with the
merge, and the Desktop's chooser lists it. The area's renders, timings and logs are kept,
uncommitted, in the main checkout's `.build/area-in-out-scratch/`.

**Area 25, sections, merged** (67fd3c4, 2026-12-07) on Adam's `approved`, given after his
try of the branch's Release build: "Ok looks good, would be nice if the section text in the
showtime view was an optional toggle under view. Otherwise when that's done approved." The
toggle was built on the branch first, its spec correction before its code (G-86: 51fafed,
58c143d), and `scripts/ci-local.sh` and the branch's full hosted run went green on it; the
brief's recommended answers stand (its readings as built, "Undo Change" for Color for Every
"NAME", the cue size's step accepted with Area 24's). `main` now has: each section an
identity of its own on its cues, so Duplicate Section, a pasted repeat and Start Section
Here make distinct sections and two neighbors of one name stay two, while older lists read
as they are; a section's own color and colors by name across the library (`library.json`),
else the automatic hue, each written only when set; `section start`, `join` and `hue` and
`edit library`, each one undo step named by its verb; a jump firing the nearest section of
its name; a section's start marked by its name in a tag of its color in the show grid
(beside a wider edge; View ▸ Section Names, on at first, hides the name), at the start of
the cue grid's band and in the text editor's margin, with Section ▸ menus and a color
button in the inspector and on the Text page. Every measure of the mark is in one place,
`SectionMark`, should the look change after more use. `main`'s Release build is rebuilt
with the merge, and the Desktop's chooser lists it. The area's renders, benchmark
records and logs are kept, uncommitted, in the main checkout's
`.build/area-sections-scratch/`. Area 26, merging second, renumbered its Spec 11 §14
choices after G-86 (efe94b6) and took `main` into its branch (0ba945e), so the
overlaps in the specs were resolved there.


**A tooling session, 2026-12-07: the Desktop's test build became a chooser**, on Adam's
ask ("let me choose which of the current test builds to use"). The test build on the
Desktop is now a small app, not a Finder alias to repoint after every merge: it lists
every build of the app in the main checkout and each worktree, with its branch, when
it was built and the commits to the code since, and opens the one he picks (Housekeeping,
"Adam's try-out of the app"). Its source is in the main checkout's untracked
`.build/desktop-icon/`. On his answer of 2026-12-08, `/wrap-up` step 9 now ends a session
that isn't an area with a few lines (the commit, what changed, what waits for him) instead
of printing this whole page; area sessions print it as before.

**A docs session, 2026-12-07: the README and the GitHub page brought up to date**
(e532b2e, pushed on Adam's word). The README had stood since 2026-11-08 ("no UI yet", Area
15 next); it now gives the status as of that day, what works today, where it is going by
area number, the app's `xcodebuild` line and the layout as it stands. `ARCHITECTURE.md` lost
its ".pro importer" mention, left over from the README's cleanup of 2026-11-08 (4c28960), and spells
"color" the American way. `/wrap-up` step 7 now brings the README level with
`docs/build-order.md` whenever an area's status changes, and CLAUDE.md names the README's
progress among the status documents. On GitHub, the repository's description and topics are
the ones Adam chose in his form. No spec or code changed.

**A docs session, 2026-12-07: Areas 28 and 29 added.** Adam asked whether every setting is changed through a command, and it is: each
control of the Settings window sends an `edit …` command, logged with its source and
inverse and refused under the lock. The exceptions are the ones Spec 10 makes on purpose:
the passcode, unlock and token requests (§3, §12), the app's own preferences and
`view.json` (§2, §4), and actions that change no setting. He then asked for two areas,
answered their scope in one form, and they are in `docs/build-order.md` under "v1, from
Adam's tries — before the pilot", each with its Build tracker task. Area 28, the command
log, shows every command the engine runs, from every source, beside the command bar while
it is on (the engine already streams them on the `commands` topic, which the app takes
and doesn't show). Area 29 puts every Spec 2 §3 command and every edit in the command
browser as a form, for macros and key bindings. No spec or code changed; `main` has the
two blocks and nothing else new.

**CI speed, a tooling session, merged** (ecc388d, 2026-12-07) on Adam's approval ("approved
all with rec"). `main` now has: docs-only pushes starting no run; the macOS CI as three
jobs side by side (the app view tests, the other tests, the app's build) with the build
folder cached across runs, 12.9 minutes before against about five on a warm full run; on
a branch the hosted macOS jobs running only on a run started by hand (`gh workflow run
ci.yml --ref <branch>`, the full run before a brief) or a `[hosted ci]` commit, the Linux
job on every push; `scripts/ci-local.sh`, which checks a branch's commits on the dev Mac
from a clean checkout. CLAUDE.md's loop, Commands, CI paragraph and Definition of done, the
common preamble in `docs/build-order.md` and the unstarted areas' tracker tasks say so
since. `EmbeddedAudioFeedTests`' unavailable-sink test, stale since 377c5b1, expects the
engine's lead (a0f2fcc).

**Area 24, cue tiles, merged** (59c981a, 2026-12-06) on Adam's `approved` ("Looks good,
approved."), after his try of the branch with `main` (Area 23) merged into it on his word,
with the brief's recommended answers. Two were built on the branch first: plain ⌘= for
Larger Cues beside ⌘+, as Zoom In takes it in Apple's apps, and Spec 10 §6's "+N" example
quoting what VoiceOver hears (8f8c036, ff6b958). The size slider's step, 19.6 ms in
Release against Area 20's 16 ms, is accepted for now, the cells' text lines drawn from
kept pictures left to a later session; the thumbnails stay at 480 pixels wide, sharper
ones for the largest cells left to a later engine session. `main` now has: chips only for
what a cue changes (new content, clears, redundant writes, attribute writes), on one line
fitted to the cell with "+N" inside it; one cell size for every list, from 180 points to
two cells a row of the grid, by the header's slider, a pinch and View ▸ Larger and Smaller
Cues, a narrower grid showing two a row and the size chosen coming back as it widens, the
picture 16:9; Changes Only in both View menus with the header's tag, the cells showing the
engine's changes-only thumbnails, drawn when the app asks and kept in
`thumbnails/<stack>-changes/`; and `render`'s `hide` muting a hidden channel's slot, so a
hidden clock draws nothing. `main`'s Release build was rebuilt with the merge, and the
Desktop shortcut of the time opened it again. The area's renders, benchmark logs and thumbnails sheet
are kept, uncommitted, in the main checkout's `.build/area-cue-tiles-scratch/`.

Area 23, tracking lanes per channel, merged (cdbb662, 2026-12-06) on Adam's `approved`.
Its renders and logs are kept, uncommitted, in the main checkout's
`.build/area-lanes-scratch/`. Area 22, look and consistency, merged (4ee68d5, 2026-12-06);
its renders, mockups and benchmark tables are in `.build/area-look-scratch/` and
`nimbalyst-local/mockups/`.

## Needs Adam

### Briefs waiting for approval

None waits.

The new name's brief (the final message of its session, 2026-12-24) was answered "Looks good, you
should rename the repo as well yes. Approved.": approved as built, with the recommended answer to
each of its two readings, which are the first rows under Spec interpretations, and the GitHub
repository renamed; merged (3c488ae).

Area 30's brief (the final message of its session, 2026-12-24) was answered "Approved.":
approved as built, with the recommended answer to each of its readings, which are the first rows
under Spec interpretations, and no soak before the merge; merged (5859282). The ones he was asked
about, at its plan and its stops, were answered as built before it. Still owed: his restart into
Recovery, for the orange dot, which opens Area 34 and is his to choose a time for, and MTC from a
real console or interface when there is one.

Area 33's brief (the final message of its session, 2026-12-24) was answered "approved.":
approved as built, with the recommended answer to each of its readings, which follow under Spec
interpretations, and no soak before the merge; merged (b96d986). Its readings at its first three
stops were each answered the same day, as built. Still owed when he has one: a real iPhone clip,
portrait and HDR, converted and looked at, read where it is and never copied into the repository.
The media fixes' brief (the final message of their session, 2026-12-23) was answered
"Approved.": approved as built, with the recommended answer to each of the six readings,
which follow under Spec interpretations, and no soak before the merge; merged (cc95d37).

Area 21's brief (the final message of its session, 2026-12-22) was answered
"Approved.": approved as built, with the recommended answer to each of its readings, which
follow under Spec interpretations, and to its two other points; Area 21 merged (9d2ba3f).

The cue size session's brief (the final message of its session, 2026-12-13) was
answered "Looks good, approved." after Adam's try of its Release build: approved as built,
with the recommended answer to each of its five readings, which follow under Spec
interpretations, and the divider's slower drag (34.8 ms a step against 13.4) accepted as it
is, the fix it offered not wanted; merged (4587eb2). Area 29's revised brief (the final message of its session, 2026-12-13) was answered
"Ok approved." after Adam's try of round 2: approved as built, with the recommended
answer to each of its five readings, which follow under Spec interpretations; Area 29
merged (4e09d6a). Area 28's brief was answered "Tested, worked well. Approved." after Adam's third try
of its build: approved as built, with the recommended answer to each of its twelve readings,
which follow under Spec interpretations; Area 28 merged (230b2fa). Area 27's brief (the
final message of its session, 2026-12-08) was answered "This looks
good to me, approved.": approved as built, with the recommended answer to each of its six
readings, which follow under Spec interpretations; Area 27 merged (6904de4). Area 26's revised brief (the final message of its session, 2026-12-08) was answered after
his try of its build, approved once the cue thumbnails that went stale after a thumbnail
frame or a grade were fixed (8b0ac2e, c6f9f37), with every recommended answer; Area 26
merged (9df2984). The fix made readings of its own after that approval, which he hasn't seen:
they wait for his word in the table below, and the drawing revision
among them, which departs from Spec 4 §10's letter, is under Spec corrections proposed.
Area 25's brief (the final message of its session, 2026-12-07) was answered after his
try of the branch's Release build, approved once View ▸ Section Names was built (G-86),
with every recommended answer; Area 25 merged (67fd3c4). The CI speed report (the final message of the tooling session of 2026-12-06) was
answered on 2026-12-07 ("approved all with rec"): `ci/speed` merged (ecc388d), the rules'
words for the new flow changed in CLAUDE.md, `docs/build-order.md` and the unstarted
areas' tracker tasks, and the stale test it found made to expect the engine's lead
(a0f2fcc), the engine left as it is. Area 24's revised brief (the final message of its
session, 2026-12-06) was answered after his try of round two ("It looks fine, merge into main I'll test it then we can
approve") and his try of the branch with `main` merged into it ("Looks good, approved."),
with every recommended answer; Area 24 merged (59c981a). Area 23's revised brief (the final message of its session, 2026-12-06) was answered after
his tries of round two and round three, and approved with one last change, built before
the merge (G-72); Area 23 merged (cdbb662). Area 22's brief (2026-12-06) was answered with
"Rec all, approved" after the spacing round, and Area 22 merged (4ee68d5) with the two §4
corrections it recommended (fec848a). Area 20's was answered on 2026-12-05 (622e5a0), Area
7's on 2026-12-01 (f799f96); the A/V clock fix's, the transport rework's and the decoder
fix's on 2026-11-30.

### Decisions

- **The local run's two new checks**, decided and not built yet (Adam, 2026-12-24): the app's
  view tests again on a pretend small screen, and again on the slow cores, in
  `scripts/ci-local.sh`, in a tooling session. He left out the third, Xcode 26.6 beside 16.2.
  They are what the hosted run has caught alone since 2026-12-07, beside two timing tests
  that passed when run again: view tests that took a bigger screen than the runner's for
  granted, and one fault in the app, a popover that came back a turn late and showed only on a
  slow Mac (af6cf71). The other thing it caught alone was code the newer Xcode wouldn't compile
  (499ab94), which only `main`'s hosted run will catch once branches stop using it.
  - *Tried by hand that day*, on the commits before those fixes, with a small library loaded
    into the test process: on 7238d86 (a short screen) and b3fca87 (a narrow grid), every
    `NSScreen` reading 1024 by 768; on 7c6bca2, the process on the efficiency cores. Each
    failed the tests the runner had failed, with the same messages and values, every time, and
    passed without it. The slow cores took up to six times as long.
  - *Still to find out*: how long the whole view-test target takes on the slow cores, and
    whether it can run beside the rest without upsetting the timing tests; and whether the
    engine's tests, one after another today, can be split into parts side by side.
  - *Once they are in*, a branch needs no hosted run, and `main`'s stays as a backstop nobody
    waits for. Proposed then: its three macOS jobs folded into one, since each waits for a
    machine of its own.
  - The library, the script and GitHub's records of every run since 2026-12-07 are in the main
    checkout's untracked `.build/ci-runner-scratch/`.

- **Where the mockups of Areas 22 to 26 are kept.** Their blocks put each mockup in the
  main checkout's `nimbalyst-local/mockups/`, which git doesn't track, while Spec 11 §14
  keeps the drawing it was rewritten from committed, as
  `docs/mockups/edit-mode-cue-grid.mockup.html`; a correction drawn from a mockup (Area
  22's design reference above all) would point at a file only this Mac holds. Adam's
  answer of 2026-12-02: the blocks stay as written, and each area asks at its look stop
  whether the approved mockup is committed to `docs/mockups/` with its correction. A
  worktree session can't write into the main checkout until it leaves its worktree, so it
  draws in its own worktree and copies the file across, or leaves the worktree to write it.

- **Pausing and seeking in the app** (Adam's try of 2026-11-18, on `/tmp/o-try`). He had
  problems with both and said they can be tracked down later.
  - *Seeking* is on `main` since the transport rework (7c4a7c5), choice U-5 answered with
    its alternative on 2026-11-30.
  - *Pausing*: the engine's command log of that try has his pause, play and stop presses on
    channel 1, each answered `ok`, so what he saw went wrong after them. The transport
    rework fixed two faults that would show that way (play after stop held the frame it
    stopped on; a looping clip froze after its first pass), and the A/V clock fix a third:
    a clip with sound, played again after a pause, read ahead by the length of the pause
    until the device's next buffer. He found both good on 2026-11-30; a pause problem seen
    again is a new report.

- **What Area 13 still owes on a screen.** Display tests were paused when it shipped and
  Adam lifted the pause later on 2026-11-18; neither has run yet. Each wants a session of
  its own.
  - *The last stage by hand:* a real drag onto a cue, a strip cell and the pool; the list
    of channels, the small panels and the sheets; Import… and Replace with… with their
    file dialog; Reveal in Finder; the tags' lists and the banner; Tab, ⌥ with the arrows,
    ⌥Return and ⌃Return; VoiceOver listened to.
  - *The system's accessibility audit* (Spec 10 §18): a UI test under `xcodebuild`, not
    built. It takes the keyboard, the mouse and the screen, and this Mac needs his two
    commands once (Housekeeping). Area 17's confirmation panel and key recorder are
    tested through their logic, not yet by hand on a screen, and join that session. Adam
    tried Area 18's lock by hand on 2026-11-29 and found it good; whether that try took
    Forgot Passcode… through macOS's administrator dialog wasn't said, so that path, and
    the lock's sheets under VoiceOver, join it too.

- **Where the media root may live, later.** Spec 8 keeps v1's media root on the startup
  volume, outside Desktop, Documents and Downloads (§2, M-8), because macOS asks an
  ad-hoc-signed engine again after every update before it reads an external drive, a
  share or those folders (ADR 0007). Adam asked on 2026-11-07 to look into the
  alternative later: a media root anywhere, with access granted again after each update,
  or kept once builds are signed. It belongs with ADR 0007's revisit when the pilot is
  scheduled. Area 8 built the check (`MediaPlaces`, on `main`); Area 17's
  `edit machine mediaRoot` refuses such a root with it, in the running engine since Area
  18 filled the checks.

- **The bench run with the card** happened with Area 7 (2026-11-30 to 2026-12-01), on the
  bench machine root `scripts/bench-machine.py` makes from the spike fixtures (stack 1 on
  the card at 1080p60 in place of the wall, Spec 4 §15 as corrected), with capture: an
  hour on Adam's word in place of three. Still never run here: §15's wall at the LED
  wall's own format (this card is 6G; at 2160p30 this iMac is over the GPU budget, as on
  `main` before) and a genlocked card (nothing on Ref In). A three-hour run with capture
  is `scripts/soak.sh tests/soak/spike.json --machine <bench root> --capture --no-lan`,
  with the remote-control session closed: its screen capture spoils the GPU line. The
  spike fixtures have no B-frames, so it does not exercise the decoder fix; the
  real-file check does (Housekeeping).

### The attended run

- A second attended memory run is wanted only if the bench record shows the purgeable zone
  not capping: about ten minutes of the engine under Instruments' Allocations (`xctrace`,
  the purgeable category by call stack), in a window Adam sets aside. The display-only soak
  of 2026-11-16 showed it capping on this Mac: it grew from 23 MB to 57 MB over the first
  hour and a half and stood at 57 MB for the rest. So no attended run is wanted unless the
  bench record differs. The heavier show's soak of 2026-12-21 did differ, growing to 764 MB
  before it capped, and the cause was found without one: decoded copies of stills, fixed with
  Area 21 (47e4c1b). The quick external check stays on `main`:
  `scripts/soak-memory-sample.sh`, with `--minutes 1 --at "0.25 0.75"` for a smoke run.

### Housekeeping

- **Commands with `rm -rf`** may run in this repository since 2026-12-24, on Adam's choice
  (b895229). The deny list in `.claude/settings.json` had refused any command containing one
  since the first commit, whatever Nimbalyst's permission setting, so a whole script was refused
  for the scratch folder it cleaned up. Force push and `git reset --hard` are still refused.
  In the main checkout `.build/` holds the Desktop's test builds and every area's scratch, so
  nothing there is to be cleared wholesale, `swift package clean` included. The other refusals in the sessions' logs, worktree commands "too
  complex to verify", have not come back since Nimbalyst moved to a newer Claude Code on
  2026-12-22.
- **macOS and the microphone** (tests of 2026-12-23, Spec 12 §3). Playing sound to a device
  that also has inputs asks for the microphone, on macOS 26.3. Optic declares no
  microphone use, so today it is refused without a question and plays as it should; adding
  that declaration to `Optic.app` would make every Mac with an audio interface ask after
  each update. While any app's question waits, others opening that device wait too, which is
  probably why BlackHole once took fourteen seconds to open.
- **BlackHole on the dev Mac is muted**, at volume 0, so sound played into it reads back as
  silence. Adam allowed it opened for the tests of 2026-12-23, and it was put back.
  `.build/timecode-scratch/dev/level` in the main checkout saves, opens and restores it; ask
  him first.
- **The engine writes to the roots it runs on.** Since Area 9 it writes edits; since Area 8
  every launch also walks the media and writes the hash cache (`machine/media-cache.json`),
  pool tiles (`machine/thumbnails/pool/`) and, on a writable machine, posters (`.posters/`)
  and index changes. With Area 12 a launched engine also writes `machine/logs/`,
  `machine/blackbox/`, `machine/snapshots/` and `machine/state/last.json`, removes the
  snapshots and logs retention no longer keeps, and a list restore writes a kept version
  under `library/versions/`. With Area 19 it also keeps `machine/.engine.lock` and
  `machine/engine.sock`, and a launch on a root without `library.json` or `machine.json`
  writes the first-run documents there. With Area 17 an edit of the audio
  outputs writes `machine/audio-outputs.json`. Since Area 18 it watches `machine.json` and
  writes its own back over a hand edit that changes the lock. Running `oengine` against
  `tests/fixtures/library-v1` therefore changes the fixture in the repository; the tests
  run on temporary copies (the harness refuses a media worker on `tests/fixtures/`), and
  the spike runs through `soak.sh` on clones.
- **`oengine run` reaches the Keychain and the network** (since Area 19). Unless
  `--no-lan` is given it reads its token from the login keychain, making an "Optic"
  item for the machine at the first launch, opens a WebSocket listener on the machine's
  `apiPort` and advertises `_optic._tcp`. Since Area 18 it reads the passcode's item
  too (`passcode.<machine uuid>`), from the same thread, and with `--no-lan` keeps both in
  memory for the run and touches the Keychain not at all, so a hands-on run can try the
  lock. macOS may ask about the keychain items after an update, about the local network,
  or about incoming connections. Hands-on runs on the dev Mac pass `--no-lan`. The login
  keychain on the dev Mac holds Optic's token for Adam's machine, made in his try of
  2026-12-24, and "Project O" items nothing reads any more: tokens from earlier runs, the fixture
  machine's (`api-token.7a7a…`, written 2026-11-17) and Adam's own machine's
  (2026-11-24), and any passcode item his try of the lock made; the bench test of
  2026-11-29 left nothing behind.
- **Runs that open outputs** were paused on Adam's word on 2026-11-16 and allowed again by
  him later that day; paused again on 2026-11-18 as Area 13 shipped, and allowed again by
  him the same day in the Area 14 session. On 2026-11-28 he gave his go for Area 17's
  hands-on check on the external screen and the DeckLink loop, which ran that day. A soak,
  or any further run on the screens, still runs only on his word.
- **One run's watchdog events, not seen again.** After the engine began opening its audio
  devices beside its first frames (609b609, on `main` since Area 19's merge), one hands-on
  run with sound into BlackHole counted watchdog events, with no recovery and its outputs
  and meters as they should be, and that run's log wasn't kept. Every run since has counted
  none: the next one that day, then, once the pause was lifted, the same check repeated on
  the external screen, the relaunch and `--released` runs, a minute of the soak command,
  and Area 17's hands-on check. The three-hour soak logged a few one-off events of another
  kind, the external screen presenting nothing for just under fifty milliseconds, with no
  recovery, as the soak of 2026-11-02 did. The first run's stays one unexplained
  occurrence. The hand-check scripts of the Area 19 session are kept, uncommitted, in the
  main checkout's `.build/area-api-scratch/` (`onscreen-audio.sh`, `onscreen-relaunch.sh`,
  `onscreen-released.sh`, `onscreen-soak-smoke.sh`); Area 17's are in the main
  checkout's `.build/area-settings-scratch/`, and Area 18's renders in its
  `.build/area-lock-scratch/renders/`. Adam's try of 2026-11-30 logged watchdog events of
  that kind on both outputs (an output presenting nothing for 42 to 48 ms, no recovery),
  with the card at 2160p30 over the GPU budget.
- **GPU time on the dev Mac while it is in use.** On the evening of 2026-11-16 every
  on-screen run read a GPU time several times that morning's on the same scenario, near a
  whole tick at its worst, and so did runs with no window on a screen (`--released`). The
  frame path had not changed in between. The Mac was busy at the time, with a
  remote-control session capturing its screens and the window server working hard while no
  engine ran; that is the likely cause. Under it the engine did what Spec 4 §12 asks: every
  output frame was presented, none dropped or late, no watchdog event, no audio underrun,
  and the previews and channel pictures gave way. The three-hour soak that started minutes
  later, a release build with both screens covered, read a GPU time well inside its budget
  in every half hour. On 2026-11-21 that was separated out: a soak's stack pass read
  12.8 ms on every tick for the twenty-two minutes a ScreenConnect session captured the
  screens, starting and ending within a second of it (`log show` with the predicate
  `process == "ScreenConnect" OR process == "replayd"`), and under 1.2 ms before and after.
  The same day a passing memory warning from the system made the engine shrink its text
  cache, as Spec 4 §12 says, and a jump back to an old cue then counted late text; the
  run's `pressure:` and `text cache:` lines say when that happened. On 2026-11-27
  ScreenConnect was seen taking a ten-second capture every twenty minutes with nobody
  connected; one began nineteen minutes of slow stack passes and about 12 MB more
  footprint, with no frame dropped or late. Adam can't quit it and wants the engine to cope
  (2026-11-28), so a soak's GPU and footprint lines are read against `log show`'s capture
  times (`replayd`, `hasStarted=1`).
- **How the display-only soak was run** (2026-11-16): `scripts/soak.sh` unchanged, with
  `--no-lan`, `--screens` naming both screens and `--machine` a copy of the spike machine
  root whose audio output names BlackHole, so the audio path ran and the room stayed
  silent; both outputs at the fixture's 1920 by 1080, not the LED wall's format. The script
  removes its clone of the roots at the end, and the engine's own logs with it, so a copy
  of `machine/logs` was taken every two minutes while it ran.
- **How the heavier show's soak was run** (2026-12-21): `scripts/soak.sh
  tests/soak/heavy.json` with the same three options, output 2 at the iMac's native size,
  started detached. The script finds the roots named for the scenario and writes any of
  their media that is missing. A run that is cut has no verdict of its own: `oengine
  evaluate --blackbox <folder> --display 1,2` judges its black box by the soak's rules.
- **The show Mac during services** (Adam, 2026-12-22, for the pilot's setup): ScreenConnect
  quit. It captures the screen for ten seconds about every twenty minutes, day and night,
  and in Area 21's soak of 2026-12-21 each capture's start and stop cost a screen up to four
  frames.
- **An app test that failed now and then, its cause found.** `ScriptedEngineTests`' test that
  sends events to every client and sees one leave failed on 2026-11-17, on 2026-12-09 and on
  2026-12-24. macOS can lose the end of a Unix socket's connection for a thread that is just
  going into `read()` as the other side calls `shutdown()`: 32 times in 80,000 rounds of the
  test. The tests' scripted engine now waits in `poll()` first and missed none in 120,000
  (850b107). The app and the engine read their socket the same way, but a
  crash is a `close`, which is always heard, and so was every deliberate hang-up in 400,000
  built as theirs are. In nine of those the side that hung up kept its own reader thread, idle:
  `poll()` before `read()` in `SocketTransport` and `UnixEngineSocket` would end that, for an
  engine session that touches them.
- **Adam's try-out of the app.** He launches it himself: the Xcode-built app, a Release
  build since his answer of 2026-12-05 (`Build/Products/Release/Optic.app`, built with
  `xcodebuild -project app/Optic.xcodeproj -scheme "Optic" -configuration Release -derivedDataPath .build/xcode build`),
  on his roots in `~/Project O`, with his own motion backgrounds, which are licensed and
  never in the repository. It is built from `main` in the main checkout's `.build/xcode`,
  rebuilt after each merge (the new name's on 2026-12-24); its engine reads and writes the real
  login keychain. The app carries the release engine either way, and no performance
  reading is taken from a debug one. A branch's own build, for a try before its merge, is
  in its worktree's `.build/xcode`, which goes with the worktree when its branch merges.
  He opens one from "Optic (test build)" on the Desktop, a small chooser app (since
  2026-12-07; until 2026-12-24 it was "Project O (test build)", with a red ring for its icon).
  It lists every `Optic.app` built in the main checkout's and each worktree's `.build/xcode`,
  and every `Project O.app` from before the name changed, marked as one, Release and Debug,
  newest first, each with its branch, when it was built and the commits to the code (`app`,
  `core`, `engine`, `formats`, `vendor`, `Package.swift`) its branch has had since; it marks
  the one that is open or whose engine still runs, starts on his last pick, and opens the
  one he picks. A copy open from another build, under either name, is asked to quit first,
  and asks its own Quit question; an engine left running from another build (Keep outputs
  running) is stopped, with SIGTERM, only when he clicks Stop It and Open, so the app he
  opens starts its own engine and doesn't connect to the other build's. Only engines inside
  an app count, never a test's or a soak's. The first time Optic is opened on a Mac that ran
  Project O, it offers to copy Project O's settings across first: where the library and the
  machine folder are, and the campus name. Project O keeps its own. It runs
  `defaults export org.lcbc.projecto - | defaults import org.lcbc.optic -`, which does the same
  by hand on a Mac without the chooser. Its source, icon and `make` (which builds, signs and
  installs it) are in the main checkout's untracked `.build/desktop-icon/`, and
  `.build/desktop-icon/resolve` prints what it lists. Its list, its window and the copy of
  settings, between two made-up apps, were checked on 2026-12-24; its Open button wasn't
  pressed, since that starts an engine on his roots and screens.
- **UI tests on this Mac** need two commands only Adam can give, once:
  `sudo DevToolsSecurity -enable` and
  `sudo automationmodetool enable-automationmode-without-authentication`. They take the
  keyboard, the mouse and the screen, so they run only on his go.
- **A contract test that failed once on the hosted runner.** `EngineContractTests`'
  queries test failed on Area 20's merge push (622e5a0, 2026-12-05): channel 1's
  `startedAtFrame` read 4 where `tests/fixtures/api-v1/state.json` records 3, the tick a
  command landed on in a slow runner. The same code had passed it on the branch and in the
  full local run, and the rerun of the job passed. If it comes back, `startedAtFrame` joins
  the fields the recording blanks (`RecordedAPI.volatile`), in a tooling session.
- **A socket test that hung once on the hosted runner.** `ApiSocketTests`' test that only
  the owner can open the socket hung on Area 22's merge push (4ee68d5, 2026-12-06) until
  the macOS job's twelve-minute limit; the same code had passed on the branch and in the
  full local run, and the rerun of the job passed. Nothing was changed for it. A likely cause,
  seen on 2026-12-24 with the scripted engine, once in some 300,000 stops: `close()` on a
  listening socket hangs when another thread is just going into `accept()` on it. If it comes
  back, `LocalSocket`'s accept loop wants `poll()` first, in a tooling session.
- **A timer test that failed once on the hosted runner.** `TickSchedulerTests`' test that
  the timer clock ticks at the rate counted 24 ticks where it wants more than 24, on Area
  26's branch run (47984843494, 2026-12-07); the same code passed in the full local run,
  and the rerun of the job passed. Nothing was changed for it; if it comes back, its count
  wants the runner's slack, in a tooling session.
- **A thumbnail test that timed out once.** `ThumbnailTests`' warm-the-live-list test waits
  for the thumbnail job on a real GPU; in one full local run during Area 12 it gave up
  before the job finished, and it passed on the next full run and alone. It didn't recur
  since. Worth watching on the bench; nothing was changed for it.
- **The real-Trash check.** `O_REAL_TRASH=1 swift test --filter MediaTrashTests` moves a
  few-byte file into the Trash and back; it passed on the dev Mac on 2026-11-14 from a
  process without Full Disk Access, and ordinary runs skip it. Worth rerunning by hand after
  a macOS update.
- **The real-Keychain check** (since Area 18). `O_REAL_KEYCHAIN=1 swift test --filter
  KeychainTests` writes, reads and removes "Optic" items under made-up accounts in the
  login keychain, through the engine's store and its keeper; it passed on the dev Mac on
  2026-11-29 at Adam's go, leaving nothing behind, and ordinary runs skip it. Worth
  rerunning by hand after a macOS update.
- **The real-file playback check** (since the decoder fix).
  `O_PLAYBACK_FILE=<path> swift test --filter VideoSourceTests/test_aRealFilePlaysEveryFrame`
  plays a file through the decoder for twenty seconds of a 60 Hz tick and fails a repeat
  the file's rate doesn't explain, a frame out of order, a skipped frame or a decode error;
  licensed media stays out of the repository. It passed on 2026-11-30 for Adam's message
  video and two of his backgrounds, read from `~/Project O`. Worth running on a new kind of
  file before a service. The session's tools for reading a file's sample order, decode
  times and lead are kept, uncommitted, in the main checkout's
  `.build/decode-order-scratch/`.
- **The real-file start check** (since the media fixes).
  `O_START_FILES=<paths, one a line> swift test --filter VideoSourceTests/test_realFilesStartPartway`
  times how long each file takes to its first frame, from the start and partway in, and how
  many frames it decodes first, naming a file by its codec and size alone. Read from a release
  build of the tests, as the media fixes' numbers were.
- **A file's sound, by hand** (since the A/V clock fix). The probes that found why Adam's
  baptism clip's sound wouldn't open read a file's sound description and try the reader's
  settings on it, read-only: `audioopen` in the main checkout's `.build/jitter-scratch/`,
  and `variants`, `boxes.py` and `mono` in its `.build/fix-av-clock-scratch/layout-scratch/`,
  with the fix's test logs and its render of the two tags. A file
  whose sound plays silent in the app is worth a run of them before a service. Only stereo
  and mono files were tried; a 5.1 file, which the decoder now asks to fold down to stereo,
  has not been.
- **A bug outside Area 9:** `OEngineCommandLine.drive` passes `--library` where the machine
  root goes. To fix in a tooling session, as Adam's answer to the Area 9 brief took.
- **DM Sans on the dev and bench Mac.** It is installed there, as a variable font and as
  LCBC's static faces, so the engine uses the installed copy and logs the clash once at
  launch (T-7); the bundled copy draws where DM Sans isn't installed. The font tests inject
  the installed set, so they run alike everywhere.
- **The Build tracker mirrors `docs/build-order.md`** (5291cef, 2026-11-08): every task
  whose area has a block holds the common preamble and that block verbatim, with its
  dependencies from the block's "Starts after" line. Areas 14 and 10 are `shipped` since
  2026-11-28, Areas 17 and 18 since 2026-11-29, Area 7 since 2026-12-01, Area 20 since
  2026-12-05, Areas 22, 23 and 24 since 2026-12-06, Area 25 since 2026-12-07 and Areas 26 and 27 since 2026-12-08, each with its merge commit linked. The decoder fix, the transport rework and the A/V clock fix
  are not areas and have no task. Areas 20 to 27 have tasks since 2026-12-02 (`not
  started`, release v1), their prompts proved verbatim by the read-only script in the main
  checkout's `.build/tracker-check/` (`python3 -I check.py <build-order.md> <the Nimbalyst
  database> [area …]`); the v1.5 Distribution task carries the widened row, and Export and
  import has its own (v1.5, `spec needed`). Areas 28 and 29 have tasks since 2026-12-07
  (release v1, each depending on Area 22), proved verbatim by the same script, `shipped`
  since 2026-12-08 and 2026-12-13; Area 21's is `shipped` since 2026-12-22. Areas 30 to 32
  have tasks since 2026-12-23 (release v1; 30 proved verbatim and `shipped` since 2026-12-24, 31
  and 32 `spec needed`, both depending on it), and Area 34 since 2026-12-24 (`not started`). The v1.5 Audio
  transitions task still has its
  title of 2026-10-27 (crossfade, fade through silence, J and L offsets, sync offset), where
  the row reads "the sync-offset UI and the strip's split transition bar"; to align in a
  docs session. The tracker's Plan items aren't tasks: Nimbalyst reads them from the header
  (`planStatus` or `trackerStatus`) of the files in the main checkout's untracked
  `nimbalyst-local/plans/`, so deleting one in the tracker doesn't last: it goes when its
  file loses the header, and the list runs one edit behind the file. Areas 28's and 29's
  headers were taken off on 2026-12-23, and `/wrap-up` step 7 now does the same when an area
  ships.
- **Interaction limit expires 2027-04-30** (16:00 UTC). Until then only collaborators can
  open issues or comment on the public repository. Renew it before that date (Settings,
  Moderation options, Interaction limits: collaborators only, six months), or anyone with a
  GitHub account can. Pull requests no longer depend on it: since 2026-12-24, on Adam's
  answer, only collaborators can open one, by a repository setting with no end date
  (`pull_request_creation_policy`, `collaborators_only`, which `gh api` reads back).
- **The README and the repository page** (since 2026-12-07, rewritten 2026-12-19,
  3cca765). The README is written for people landing on the page, in Adam's plain style:
  no area numbers, spec sections or process words. Where it stands, "What works today" and
  "What's next" follow `docs/build-order.md`, brought level by `/wrap-up` step 7 whenever an
  area's status changes; the rest of it changes only in a docs session. Its picture is an
  offscreen render with a black preview, to be swapped for his screenshot when he sends one
  (public-domain or his own content only). The description, topics and Projects tab are set
  with `gh repo edit`; the topics went missing once between 2026-12-07 and 2026-12-19, so
  check them with `gh api repos/ProductionLCBC/optic --jq .topics`. The repository was
  `project-o` until 2026-12-24; GitHub redirects the old address, and the checkout folder keeps
  its name, `~/Developer/project-o`. Only the web
  settings can hide the sidebar's empty Releases, Packages and Deployments (the gear beside
  About) or upload a social preview, the picture shown when the link is shared; it is
  GitHub's generated card for now.
- **Licence:** LCBC to choose before contributions open; set up a contributor agreement
  first.
- **The DeckLink loop on the bench Mac** (since 2026-11-22): a DeckLink SDI 4K
  (`decklink:154e100e`) in the Sonnet chassis, its SDI output cabled to its own input.
  `python3 -I scripts/bench-machine.py make <dest>` makes a bench machine root (output 1
  on the card, `--format` 1920x1080p60 by default, its audio embedded); `scripts/soak.sh
  <scenario> --machine <dest> --capture` runs the engine with `--stamp-sdi` beside
  `oengine capture`, whose failures fail the run (`--capture-bars` with
  `tests/soak/bars.json`; `tests/soak/clapper.json` claps every four seconds). Keep the
  remote-control session closed for a run: ScreenConnect's screen capture put GPU p99 at
  20 ms at 1080p60 and spoiled the frame line. Area 7's records and run scripts are in
  the main checkout's `.build/area-sinks-scratch/`.
- **The bench Mac is the only place the hardware tests run.** Since 962dd4b the hosted test
  step sets `O_HOSTED_RUNNER`, which makes the Metal and codec tests skip there with a
  visible message, because the runner's virtual GPU or VideoToolbox stalled some runs in a
  kernel call nothing could kill. Area 8's real-frame poster tests skip there too, and so
  do the decoder fix's playback tests; its frame-order tests need no decoder and run
  there. Area 19's Mach, socket and loopback WebSocket tests do run there; the runner is
  slower than the dev Mac, and tests of Area 19 that leaned on timing failed there until
  they were made to wait on what they were waiting for. `scripts/ci-local.sh`, which runs
  the hardware tests from a clean checkout, is their proof, and a soak runs by hand on his
  word.
- **No runner of our own** (weighed on 2026-12-06 and again, on Adam's question, on
  2026-12-24). None is registered, and none should be while the repository is public. A pull
  request can bring its own workflow onto a runner; GitHub says self-hosted runners "should
  almost never be used for public repositories"; and its way of tying a runner to certain
  workflows is for organizations, where this repository belongs to a personal account. On
  this Mac a runner would only run what `scripts/ci-local.sh` runs, at the same speed, and
  take the GPU unannounced beside soaks, benchmarks and his tries. If the local runs crowd
  this Mac, the next step is a second Mac running the same script; a runner, if one is ever
  wanted, belongs on a private copy of the repository that only he can push to.
- **GitHub's Macs are short** (since November 2026). A hosted macOS job that gets no machine
  in fifteen minutes is cancelled with no step run and the note "The job was not acquired by
  Runner of type hosted". It says nothing about the code, and `gh run rerun <id> --failed`
  asks again. GitHub's product manager for Actions wrote on 2026-12-13 that more Macs come in
  January and that public repositories should be roughly back to normal over January and
  February (https://github.com/orgs/community/discussions/211885). Nothing here waits for
  them since 2026-12-24 (CLAUDE.md, the loop, step 4).
- **GitHub Actions billing** no longer blocks CI: on the public repository standard hosted
  runners are free. The ProductionLCBC account's payment problem (Settings, Billing and
  plans) matters again only if the repository goes private or a paid feature is wanted.
- **Tests that skip.** `EmbeddedAudioFeedTests`' unavailable-sink test skips wherever
  `vendor/DeckLinkSDK` is present ("a card may be present"), as in the main checkout and in
  a worktree with the SDK linked in; `MediaTrashTests`' real-Trash test skips everywhere
  unless `O_REAL_TRASH=1`, `KeychainTests`' bench test unless `O_REAL_KEYCHAIN=1`, and
  `VideoSourceTests`' real-file check unless `O_PLAYBACK_FILE` names a file.
- **A test that had stopped running** (found 2026-12-06 by the first clean local CI run,
  fixed 2026-12-07 in a0f2fcc). `EmbeddedAudioFeedTests`' unavailable-sink test runs only
  without the DeckLink SDK on a Mac with a GPU: the hosted runner skips it with the Metal
  tests, and every checkout here had the SDK. Run so, it failed: since 377c5b1 the sink's
  lead before any measurement is three frames on the stream's frame grid, exactly
  50,000,000 ns at 60 Hz, where the test expected three frames rounded down to the
  nanosecond, 49,999,998. The test now expects the grid's; the engine is unchanged. A
  worktree without the SDK linked in runs it.
- **Local CI on the dev Mac** (`scripts/ci-local.sh`, on `main` since ecc388d). It
  checks a commit out into its own checkout under `~/Library/Caches/Optic/ci-local/`,
  outside every worktree, and runs the hosted macOS job there: every test by default,
  the Metal and codec tests too, with the SDK linked in from the main checkout
  (`checkout-full`); `--hosted` builds as the runner does, without the SDK, skipping what
  it skips (`checkout-hosted`). Measured on c5f084f: a full run about ten minutes, its
  build seconds after a small change; `--hosted` about five minutes cold. By 2026-12-24 a
  full run took about sixteen minutes, nearly all of it the engine's tests, one after
  another. It can't show yet what the runner's newer Xcode, small screen and slower Mac
  catch (Decisions, "The local run's two new checks"), so a branch's full hosted run is
  still started before its brief. `/wrap-up` runs it too since ff573af.

### Spec interpretations made so far

The new name's (2026-12-24, `tweak/optic-name`) are the first two rows below, numbered G-350 and
G-351 here only; they were answered with its `approved`, as built. Area 30's (2026-12-23 and 24, `area/timecode`)
follow, numbered G-300 to G-349 here only. The ones he was asked about, at its plan and its stops,
he took as built; the smaller ones, marked "approved 2026-12-24", were answered with its
`approved`, as built.
Area 33's stage 4 (2026-12-24, `area/optimize`) made the first rows below, numbered G-279 to G-292;
they were answered with its `approved` the same day, as built, with the brief's recommended
answers. Its stage 3 made eight, answered as built the same day: the
rows after them, numbered G-271 to G-278 here only. Its stage 2 made eleven, answered as built on
2026-12-23: the rows after them, numbered G-260 to G-270 here only. Its stage 1 made thirteen, answered as built the
same day: the rows after them, numbered G-247 to G-259 here only.
The media fixes' (2026-12-23, `fix/media-starts`) were answered with their `approved` the same
day, as built, with the brief's recommended answers: the rows after them, numbered G-241 to
G-246 here only.
The docs session of 2026-12-23 left none: Spec 12's choices were answered before it was
committed and are in its §13. Area 21's were answered with its `approved` on 2026-12-22, as built, with the brief's
recommended answers; they are the first rows below, numbered G-221 to G-240 here only. His
answers at its stops are in the specs' text as merged.
The cue size session's (2026-12-13, `tweak/cue-columns`) were answered with its `approved`
the same day, as built, with the brief's recommended answers; they follow,
numbered G-216 to G-220 here only, beside Spec 11 §14's G-215, which holds his answer.
Area 29's, made while building after its stop 1 and in its round 2 after Adam's try, were
answered with its `approved` on 2026-12-13, as built, with the brief's recommended answers;
they are the first rows below, numbered G-209 to G-212 and G-214 here only, beside Spec 11
§14's G-185 to G-208 and G-213, which hold his answers to its plan, at stop 1 and after his
first try.
Area 28's, made while building after its stop 1 and after Adam's tries, were answered with
its `approved` on 2026-12-08, as built, with the brief's recommended answers; they are the
first rows below, numbered G-171 to G-180, G-183 and G-184 (Spec 11 §14 holds his answers
to its plan and stops, G-132 to G-167, and his answers after the tries, G-170, G-181 and
G-182). Area 27's, made
while building the app after its stop 2, were answered with its `approved` on 2026-12-08,
as built, with the brief's recommended answers; they follow, G-169 holding that number. Its earlier ones were answered at its stops and are in the specs as merged
(Spec 11 §14's G-120 to G-131 and G-168). Those made by Area 26's fix
of the stale thumbnails, after Adam's `approved` of 2026-12-08, also wait for his word;
they follow. Area 26's others, made while
building after his answers to its plan, at stop 1, at the thumbnail stop and after his try
of 2026-12-08, were answered with that `approved`, as built, with the brief's recommended
answers; they follow. His answers are in the specs as merged (Spec 11 §14's G-87 to
G-114). Area 25's were answered with its `approved` on 2026-12-07, as built, with the brief's
recommended answers; they follow. His answers to its plan, at its two
stops and at its approval are in the specs as merged (f0baf4a, 810f767, 51fafed): Spec 7
§11's Q-13 to Q-17 and Spec 11 §14's G-73 to G-86. Area 24's
were answered with its `approved` on 2026-12-06 ("Looks good, approved."), as
built; they follow. His answers to its plan and at its look stop are in
Spec 10, Spec 4, Spec 11 and Spec 1 as corrected on its branch (5c46eee), his answer on
the least size in Spec 10 §6 and §18 (1aecad5), his answers after his try, the top at two
cells a row, in the same two (82f50b7), and the brief's recommended ⌘= and "+N" example
in Spec 10 §4, §6, §9 and §18 (8f8c036). Area 23's were answered with its `approved` on 2026-12-06 ("consider this
overall approved"); they follow, the last rounds' first. His answers to its plan, its
mockup, its review, his try of round two and his approval are in Spec 11 §14 as corrected
on its branch (G-55 to G-72: 35aa591, 02aa1dd, 688b5ea, 1f3b5a3). Area 22's were answered with its `approved` on 2026-12-06 ("Rec
all, approved"); they follow. Its stops' answers and the spacing round are in Spec 10 §4 and §7 and
Spec 11 §9 as corrected on its branch (b1a0709, 73d8ecf, fec848a). Area 20's were answered
with its `approved` on 2026-12-05; they follow. Its stops' answers (the order of fixes, the targets, the
narrowed thumbnails re-ask, drawn cue cells) are in Spec 10 §6 and §18 and Spec 11 §13 as
corrected on its branch (8845a02) and in the brief. The docs session of 2026-12-02 made
none, nor did the CI tooling session of 2026-12-06, nor the docs session of 2026-12-07
that added Areas 28 and 29 (their open points are plan questions in their blocks), nor the
tooling session of 2026-12-07 that made the Desktop's chooser. Area 7's were answered with its `approved` on 2026-12-01; they follow.
Then the A/V clock fix's, the transport rework's and the decoder fix's, answered with their
`approved` on 2026-11-30, then Area 18's, answered with its `approved` on 2026-11-29. Area
18's plan's readings
and decisions, answered in his form of 2026-11-29, are in Spec 10's text (9db1ec4); his
answers at its first stop (an administrator's authorization good for one reset; a
`machine.json` that doesn't read or goes while the station is locked written back; a
garbled or later version's passcode item read as unreadable) are built. Area 17's,
approved on 2026-11-29, are on this page as it stood at f7c087a, and its answers in the
specs' text (0a4456d, f9b264d, 795f591). Area 10's, approved on 2026-11-28, are on this
page as it stood at 0576844, and its answers in Spec 11 §14 (G-46 to G-54); Area 14's at
2f926fb, and Area 13's at 6fb5205. Earlier areas' readings were approved with their briefs
and are in the specs' text, the briefs, or this page as it stood before: Area 19's at
8a82ec6, Area 12's at f60a952, Area 8's at a8e741b, Area 11's at 4096ede, Area 6's at
a77bf69, Area 9's at f4b43ac, Area 15's on 2026-11-10, Area 16's on 2026-11-04, Area 5's
on 2026-11-03, and Area 4's in 7032182.

| Spec | Left open | Chosen | Alternative |
| --- | --- | --- | --- |
| Spec 10 §2 and §12 | What a Mac that ran Project O brings to Optic (G-350) | Nothing by itself: the app has no code for it, as his document asks. Its settings come across by one command, which the Desktop's test builds offer; the API token is new, and the passcode is set again (the new name, approved 2026-12-24) | The app copies Project O's settings and Keychain items at its first launch, code that only test Macs would ever run |
| Spec 12 §3 | What the engine calls itself to CoreMIDI (G-351) | Optic, as everywhere else macOS shows a name; it came with Area 30, after his document was checked (the new name, approved 2026-12-24) | A name of the engine's own |
| Spec 12 §3 | Which frames the reader sends (G-300) | Every frame it decodes; what counts is decided in the engine, in one place (Area 30, taken as built) | The reader deciding, and the engine trusting it |
| Spec 12 §2 | A label drop-frame skips (G-301) | A start of 01:01:00:00 means the next label there is, 01:01:00:02 (Area 30, taken as built) | Refusing it as no timecode |
| Spec 12 §4 | Which items take a start (G-302) | A local item as a linked one does; a header refuses it (Area 30, taken as built) | Linked items alone |
| Spec 12 §4 | This Mac's offset changed while files follow (G-303) | Every following file moves at once, however small the change (Area 30, taken as built) | The two-frame rule, which would hide the small steps it is set by |
| Spec 12 §5 | The switch turned off while a file runs on (G-304) | Its time limit is dropped and it plays to its end (Area 30, taken as built) | Keeping the limit |
| Spec 12 §5 | Play on a paused file, and timecode back to a frozen one off its spot (G-305) | The picture holds until the cut (Area 30, taken as built) | Playing on from where it was until then |
| Spec 12 §5 | Pause, Stop or a seek while a late file is on its way (G-306) | It comes up on its first decoded frame, then does what was asked (Area 30, taken as built) | Dropping the write |
| Spec 12 §5 | How long a longer lead lasts (G-307, G-308, G-309) | While the file is on the channel; a miss at two seconds cuts on the first frame decoded, its clock on the spot; a move's reader isn't counted against the decoder cap (Area 30, taken as built) | Starting at the first lead each time |
| Spec 12 §5 | The next cue's clip while timecode is inside it (G-310) | Not opened ahead: its In is the wrong place (Area 30, taken as built) | Opened at In as any other |
| Spec 12 §3 | "half a second with no good frame" (G-312) | Counted from the last good frame's end and a frame more, since a frame is known only once it is whole (Area 30, taken as built) | From the frame's start |
| Spec 12 §6 | What the topic says while timecode is off (G-313, G-314, G-315) | `stopped` with the last label, or `silent`; LTC's level once a second even when nothing reads; the state holds `timecode` only while it is off (Area 30, approved 2026-12-24) | A state of its own for off |
| Spec 12 §4 and §6 | Inputs nothing here reads (G-316, G-317, G-318) | A kind only a later version knows is kept and counts as none; one nothing can read is `absent`; a device that came back is `silent` until it reads (Area 30, approved 2026-12-24) | Refusing the file |
| Spec 12 §4 | A start garbled by hand on disk (G-321, G-322) | It reads as no start, and an edit refuses it; a missing file keeps its setting and follows once it is back (Area 30, approved 2026-12-24) | Refusing the document |
| Spec 12 §5 | A late file whose timecode leaves it meanwhile (G-323, G-325) | It comes up on its first or last frame, from a reader opened there; with less than a lead left, nothing is opened (Area 30, taken as built) | On the first frame decoded, mid-song |
| Spec 12 §5 | A reader ready just past its moment (G-324) | Up to two frames late it still lands, its clock on the spot; later is a miss (Area 30, approved 2026-12-24) | Any lateness is a miss |
| Spec 12 §5 | What a state is called (G-326, G-327) | A file playing by itself that reaches its end and holds is "At its end"; one let go stays "Let go" while timecode is off (Area 30, taken as built) | "Timecode off" for every file |
| Spec 12 §5 | What a late file's channel says (G-328, G-343) | The app, OSC and the log have the write at once; the screens keep what was there until it comes up, and its transition is said then (Area 30, taken as built) | Everything waiting for the picture |
| Spec 12 §5 | Stop then Play, and a file whose timecode dies early (G-329, G-330, G-332) | Back to its first frame, then its spot; one still on its first frame goes on waiting; Run On after a relaunch counts from the relaunch (Area 30, approved 2026-12-24) | When it stops applied from the cue |
| Spec 12 §5 | A `state` fire that changes what a playing file follows (G-331) | It plays on until timecode runs, or by itself once it follows nothing (Area 30, approved 2026-12-24) | Back to its first frame |
| Spec 12 §7 | When the readout is red (G-333) | A live file waits, is frozen or runs on, and timecode isn't running (Area 30, taken as built) | Only for a frozen one |
| Spec 12 §7 | What the inspector starts at (G-334, G-335) | Run On at 5 s; At a Timecode needs one before Save; a cue's own Loop becomes Hold, an item's is kept and shows as Hold (Area 30, taken as built) | Choices left empty |
| Spec 12 §7 | A file let go (G-336) | It shows Play even while it plays on: Play puts it back on timecode (Area 30, taken as built) | Pause |
| Spec 12 §7 | Telling a fault without color (G-337) | Its dot is a hollow square (Area 30, taken as built) | The words alone |
| Spec 12 §7 | Timecode Start… (G-338, G-339, G-340) | In every song's menu, disabled where the list is missing; Set on an unchanged start sends it again only when another rate is coming in; an emptied field clears it (Area 30, taken as built) | Only where the song uses timecode |
| Spec 12 §7 | The command browser (G-341, G-342) | A timecode is typed as the command has it, `03:00:00:00 rate 25`; a playlist item offers only its kind's field (Area 30, taken as built) | The rate coming in, added by itself |
| Spec 10 §18 | The inspector's two rows in a longer language (G-344) | The words after the fields give way; the fields' labels say them (Area 30, taken as built) | Narrower menus, cut short |
| Spec 12 §3 | When MTC counts (G-345, G-347) | After two positions in a row, four frames; a reading's moment is the mean of its eight messages, and positions up to 15 ms out still follow (Area 30, approved 2026-12-24) | One position, which a damaged one could move files by |
| Spec 12 §3 | 23.976 and 29.97 by MTC, which it names 24 and 30 (G-346) | Told by the length of their frames, in under a second or up to a dozen; until then the rate last run at, or the one named. A file joined mid-song may be moved once when it settles (Area 30, taken as built) | A setting for the rate |
| Spec 12 §3 | A full-frame message (G-348) | Its label shows, stopped, once timecode isn't running; it isn't sent on `/o/timecode/position` (Area 30, taken as built) | Shown at once |
| Spec 10 §3 | The MIDI sources listed (G-349) | On every Mac, once its outputs are open, whether or not it uses timecode (Area 30, taken as built) | Only once Settings asks |
| Spec 13 §8, the `media` topic (G-279) | When the app learns why a file is converted, and that the engine can't play the original | `waiting` and `converting` both say why, and name the format the engine can't play, so a row has its reasons and its Use the Original right from the start; the spec's text says so on the branch (Area 33, stage 4, as built, 2026-12-24) | Only once it converts, so a file in line says nothing of itself |
| Spec 13 §8, a job's row (G-280) | How long an ended row stays | One that couldn't be converted and came in as it is stays until dismissed, since that isn't what was asked for; one that was canceled leaves by itself (Area 33, stage 4, as built, 2026-12-24) | Both leave after five seconds, or both stay |
| Spec 13 §8, a strip cell (G-281) | Where Use the Original and Cancel go on a strip cell, which has no room for them beside its buttons | While a file converts, one line with Cancel, so what is live keeps its Play, Stop and Clear; Use the Original is in the pool's row and the cell's menu. Go Live and Dismiss then take the buttons' place, as drawn, but Clear stays after them (Area 33, stage 4, as built, 2026-12-24) | Both buttons in place of Play, Stop and Clear for the minutes a conversion takes |
| Spec 13 §9, Editing one (G-282) | Whether Edit Set… closes on a click elsewhere, as the smaller panels do | It stays, since songs are dragged to it from the pool; the main window's keys work as ever beside it, and Escape there closes it. When something else opens over it, what wasn't saved is kept, said beside the pool, and is there the next time (Area 33, stage 4, as built, 2026-12-24) | It closes, and an order just made is lost to a stray click |
| Spec 10 §4, nothing moves under the pointer (G-283) | A button that changes under the pointer: Stop coming back where Go Live was, a row moving up | Where a cell's or a row's buttons have just changed, a click does nothing for a double-click's time (Area 33, stage 4, as built, 2026-12-24) | The second click of a double-click on Go Live stops the clip it put on air |
| Spec 13 §9, The strip (G-284) | A strip cell too narrow for a set's Next Song beside Clear and the stacks' dots | The dots stand closer, then Clear has less room around its word, then Next Song goes: the cell's menu and the Transport tab have it (Area 33, stage 4, as built, 2026-12-24) | They overlap, and a click on Clear mutes the channel in a stack |
| Spec 10 §6, Importing (G-285) | Which jobs the pool shows when there are more than it has room for | Those under way first, one refusal always among them, then the rest, counted as "2 more" (Area 33, stage 4, as built, 2026-12-24) | Refusals first, which hid a running conversion's Cancel |
| Spec 10 §6 and §7, Drops (G-286) | A second file dropped on a channel or a cue while the first is still coming in | The newer one has the place, and the first goes into the pool alone. One already waiting for Go Live stays offered until the newer one is in (Area 33, stage 4, as built, 2026-12-24) | Both are written, the slower one last |
| Spec 13 §8, the walk (G-287) | How an open app learns what the walk found out about videos already in the pool | The walk's `done` says how many it read, and the app asks for the pool again; the spec's text says so on the branch (Area 33, stage 4, as built, 2026-12-24) | Their tags wait for the next change to the library |
| Spec 13 §9, Editing one (G-288) | How many songs the + row's chooser picks | As many as are clicked, in that order; a double-click takes the one (Area 33, stage 4, as built, 2026-12-24) | One at a time |
| Spec 13 §5, the original later (G-289) | Which items Replace with… brings the original back for | Any item the chosen file leads to, converted here or replaced since (Area 33, stage 4, as built, 2026-12-24) | Converted ones only |
| Spec 13 §8, Optimize (G-290) | Whether a cue may hold Optimize | No: it changes the library, so a cue's palette leaves it out and a macro's marks it, as with every such command (Area 33, stage 4, as built, 2026-12-24) | It is offered everywhere |
| Spec 13 §9, From a folder (G-291) | What tells the app a folder holds only songs | Its files' names. A folder with a cover picture among its songs comes in as files without asking; `media import … set` still makes a set of it (Area 33, stage 4, as built, 2026-12-24) | The app opens each file, or asks for any folder with a song in it |
| Spec 13 §9, Editing one (G-292) | Songs still on their way in when Save is pressed, and a folder dropped on the list | Save says how many it would leave out, and a second Save leaves them out. A folder's songs join in the Finder's order, and nothing else in it comes in (Area 33, stage 4, as built, 2026-12-24) | Save waits, or leaves them out without a word |
| Spec 13 §9, At the end (G-271) | The last song of a set that doesn't loop can't be read | The song before it goes out as it always does, and the set has ended: Hold holds and Clear clears from there (Area 33, stage 3, as built, 2026-12-24) | Silence for as long as that song would have lasted |
| Spec 13 §9, How it plays (G-272) | How often a song that can't be read is tried, and what is said | Once each time round, given up in time for the song after it to be open, its name in the errors badge once for each write; when none of them can be read, each is tried once and the set goes on in silence with the badge (Area 33, stage 3, as built, 2026-12-24) | Never again until the next write; or the channel cleared |
| Spec 13 §9, `back` (G-273) | `back` onto a song that can't be read | It goes on to the one before that (Area 33, stage 3, as built, 2026-12-24) | It is skipped forward, back to the song that was playing, so `back` never gets past it |
| Spec 13 §9, `skip` and `back` (G-274) | The song moved to is slow to open | The strip and the topic show it at once, and what plays goes on until it can be heard (Area 33, stage 3, as built, 2026-12-24) | Silence, or the old song shown, until it opens |
| Spec 13 §9, `skip` (G-275) | Next pressed in the first half of a crossfade, with the next song already coming in | That song starts again from its beginning over a second, as the table of moves has it (Area 33, stage 3, as built, 2026-12-24) | It goes on coming in from where it was |
| Spec 13 §9, `skip` and `back` (G-276) | `stop` and then `skip` | It goes on from the beginning, where a stopped set stands: the second song, paused (Area 33, stage 3, as built, 2026-12-24) | From the song that was playing when it was stopped |
| Spec 13 §9, From a folder (G-277) | The same folder imported as a set again | It finds the set it made (`known`) while that has the same name and the same songs (Area 33, stage 3, as built, 2026-12-24) | A second set of the same name |
| Spec 13 §9, From a folder (G-278) | What the set waits for, and a folder with no songs | For its songs; not for a video that is being converted, and ten seconds at most for a file in the library that doesn't open. A folder with no songs makes no set and its row is refused with `unsupported` (Area 33, stage 3, as built, 2026-12-24) | For every file in the folder |
| Spec 13 §4, Color (G-260) | The color matrix of a converted file no larger than 720 by 576 | BT.601's, and tagged so, since the engine reads a picture that small with it whatever its tags say (Spec 4 §7) (Area 33, stage 2, as built, 2026-12-23) | BT.709's as §4 has it, with the engine changed to read each file's own tag |
| Spec 13 §4, Picture (G-261) | How a whole frame is made from two fields | Lines the two fields agree on are kept as they are; only where something moved between them are they blended, so still parts keep every line (Area 33, stage 2, as built, 2026-12-23) | Every line blended, which halves the sharpness of the whole picture |
| Spec 13 §5, step 4 (G-262) | A file whose sound macOS can't decode | The conversion fails: the original comes in as it is where the engine plays it, and is refused where it doesn't (Area 33, stage 2, as built, 2026-12-23) | It is converted without its sound, with a note |
| Spec 13 §2, `codec` (G-263) | MPEG-2 coded a field at a time, which macOS says it can read and decodes to nothing | Refused with `convertFailed`, never kept as a green picture (Area 33, stage 2, as built, 2026-12-23) | A decoder of our own, which is a new dependency |
| Spec 13 §2, `decoder` (G-264) | A Mac that can't say just then whether it has a hardware decoder for a file | No reason to convert it; asked again at the next launch (Area 33, stage 2, as built, 2026-12-23) | Counted as having none |
| Spec 13 §5, Use the Original (G-265) | `media original` on a whole folder's job | The files the engine can play come in and the rest go on converting; `badValue` only when it can play none of them (Area 33, stage 2, as built, 2026-12-23) | Refused unless it can play every one |
| Spec 13 §7 (G-266) | Optimize asked for again while the item waits or converts, and an item whose file is moved meanwhile | The second is refused with `badValue`; a moved file is followed, and converted from where it is (Area 33, stage 2, as built, 2026-12-23) | The second joins the line and only replaces; a move ends the job |
| Spec 13 §7 and §8 (G-267) | How an Optimize that converts nothing, the item an earlier one made being there, says it is done | `known`, with that item's id (Area 33, stage 2, as built, 2026-12-23) | `imported`, as one that converted |
| Spec 13 §8, the `done` event (G-268) | When it has `for` | Only on a file that was converted; one that fell back or came in with Use the Original has none, so `for` always says what was done (Area 33, stage 2, as built, 2026-12-23) | On every file that had a reason |
| Spec 13 §5, If the engine ends (G-269) | The Mac loses power in the second between a converted file reaching the library and the index being written | The file, whole and checked, is found at the next launch as an ordinary item, and the original dropped again is converted again; a quit never leaves one (Area 33, stage 2, as built, 2026-12-23) | A mark inside each converted file that says what it was made from |
| Spec 13 §6 (G-270) | A tick that starts with the GPU behind, read from what the engine already keeps | The control thread looks once a tick, so one such tick can be missed when the control thread is itself late; the next one, or any other sign, pauses the converter (Area 33, stage 2, as built, 2026-12-23) | A count kept by the render thread, one more thing it does |
| Spec 13 §5, step 1 (G-247) | What a read-only campus does with an original whose converted item is a library item that was deleted or is missing | Refused with `readOnlyLibrary`, as the file of any deleted or missing library item is (Spec 8 §3) (Area 33, stage 1, as built, 2026-12-23) | Convert it again into the machine's own folder, for that campus alone |
| Spec 13 §5, step 1 (G-248) | The old file Optimize kept is dropped again after its converted item was deleted | The old item, still in the library, takes its place back in the cues; nothing is copied or converted (Area 33, stage 1, as built, 2026-12-23) | Convert it again, as a file that had left the library is |
| Spec 13 §5 (G-249) | A second import asks for the original while the first is converting it | It doesn't wait. The conversion then ends `known` on that item and keeps nothing (Area 33, stage 1, as built, 2026-12-23) | Both stay, and the original's id leads to the converted one |
| Spec 13 §7 (G-250) | The reason an Optimize ends with when its item was deleted or replaced meanwhile | `changed`, with the log saying which (Area 33, stage 1, as built, 2026-12-23) | A reason of its own |
| Spec 13 §9, As an edit (G-251) | What `edit media create` takes beside a name and songs, and where a new set sits in the pool's folders | Its crossfade, folder and defaults too, so a new set saves as one edit; with no folder named, the import folder (Area 33, stage 1, as built, 2026-12-23) | A name and songs alone, the rest in edits after it; or the folder its songs are in |
| Spec 13 §9, Editing one (G-252) | A list that holds a song since gone from the library, or replaced by something that isn't sound | It may stay in the list, so the rest can be put in another order; only a song being added is checked (Area 33, stage 1, as built, 2026-12-23) | Save refused until the song is taken out |
| Spec 13 §9, Deleting one (G-253) | `media replace` puts an item only this machine has in place of a song in a library set | The set keeps naming the old song, which leads to the new one here; other campuses go on as they were (Area 33, stage 1, as built, 2026-12-23) | The set rewritten to name a song the other campuses don't have |
| Spec 13 §9, As an edit (G-254) | Undoing the making of a set that is on a channel | Refused with `onAir`, as deleting anything on air is (Spec 5 §6) (Area 33, stage 1, as built, 2026-12-23) | The set goes, and the channel shows it missing |
| Spec 13 §9, `skip` and `back` (G-255) | What they do on a set that is missing | Nothing (`noop`) (Area 33, stage 1, as built, 2026-12-23) | A stopped one left paused, with nothing to play |
| Spec 13 §9, How it plays (G-256) | A song whose length isn't known, or whose In is at or past its end | Left out as a missing song is, and counted with them (Area 33, stage 1, as built, 2026-12-23) | Kept in the list as a song of no length |
| Spec 13 §8, the `media` query (G-257) | What `needs`, `soundEndMs` and `pictureEndMs` say of a video this Mac hasn't read yet, and what `uses` counts | Null until the walk has read it; `uses` counts the sets that name a song, a deleted set not among them (Area 33, stage 1, as built, 2026-12-23) | An empty list, which would say it plays right |
| Spec 9 §6, a snapshot's sets (G-258) | Undoing a snapshot restore that brought back a set the library no longer had | The set stays, as "one made since stays" has it; delete it if it isn't wanted (Area 33, stage 1, as built, 2026-12-23) | The undo takes it away again |
| Spec 13 §2, `heavy` (G-259) | How 100 MB is counted | 100,000,000 bytes, as the Finder counts (Area 33, stage 1, as built, 2026-12-23) | 104,857,600 bytes |
| Spec 4 §6, Decoder count (G-241) | Whether the next cue's clip, open and waiting, counts against its channel's decoder cap | It counts and gives way first: at a cap of two none waits while two clips dissolve, and it opens as the dissolve ends; a cue fired before then opens its clip as it fires, as before. A seek's reader isn't counted, as approved 2026-11-30, so the clip stays through one (the media fixes, approved as built 2026-12-23) | Outside the cap: open during a dissolve too, a third decoder and about 115 MB more on a 4K channel, twice that at 10 bits |
| Spec 4 §12, memory pressure (G-242) | Whether a waiting clip is let go when macOS runs short of memory | Kept: §12 has pressure shrink the text and thumbnail caches and never touch decoder pools, and the cue needs the clip moments later (the media fixes, approved as built 2026-12-23) | Let go at a warning and opened again after, a cue fired meanwhile starting late |
| Spec 4 §6, "the media of the next cue" (G-243) | Which media are opened ahead | Videos, as the plan he approved has it; a still and a sound open as the cue fires, a sound in 4 to 8 ms on his files (the media fixes, approved as built 2026-12-23) | Stills too, about 71 MB for each 4K still waiting |
| Spec 4 §6, a next cue that writes the clip already playing (G-244) | Whether it is opened ahead | A second reader waits at the in-point beside the one playing, so the restart shows on its own frame (the media fixes, approved as built 2026-12-23) | Not opened ahead, the restart a few ticks late as before |
| Spec 4 §11 as corrected 2026-12-23, the silence (G-245) | Which passes are filled, and what becomes of a sound a frame or two over | Every pass, looping or not, so Hold changed to Loop goes on where the picture does; what runs past the pass's length is left out (the media fixes, approved as built 2026-12-23) | A loop's passes alone |
| Spec 4 §6 and §7, a sound with no picture (G-246) | What its channel shows | Nothing, as a cleared channel: a picture it replaces goes out under the transition, and a fade through a color shows no color on an empty channel (the media fixes, approved as built 2026-12-23) | The picture before it held until another write, as the fault had it |
| Spec 4 §13 as corrected 2026-12-15, a display's record (G-221) | What a display's record carries beside the sink's own refresh | macOS's report of when each drawable reached the screen too: one later than the one before counts shown late, one that never arrived never shown, kept as they happen and judged in the display line (Area 21, approved as built 2026-12-22) | The sink's refresh record alone, blind to a frame lost after it left the engine |
| Spec 4 §13 and §15, a window's first frames (G-222) | Whether what macOS reports as a window opens counts | Counted like any others: the frames a new window's first second costs, 9 and 8 in the soak of 2026-12-21, count toward its allowance (Area 21, approved as built 2026-12-22) | Leave out the first second after a sink starts or resumes |
| Spec 4 §10 as corrected 2026-12-19, the frames ring (G-223) | Whether a display reading frames ticks behind needs a deeper ring | Three frames as before, each slot marked before it is rewritten, so a read that overlaps a rewrite takes the frame as gone, a repeat; the sink's encode must finish within about a tick before its slot comes round (Area 21, approved as built 2026-12-22) | A ring of four: one more stack texture per output (about 16 MB at 1080) for a tick more margin |
| Spec 4 §10 as corrected 2026-12-19, no reference time (G-224) | Where the master stands when a frame carries no reference | The newest frame stands for the master's place, as a display-link master's does; every clock gives a reference, so only frames made by hand in tests take it (Area 21, approved as built 2026-12-22) | The old latch, one behind, until a reference arrives |
| Spec 4 §7 as corrected 2026-12-19, the grid of taps (G-225) | How many taps, from what, and under pressure | Per axis from that axis's own ratio, rounded up, at most eight; exactly two-thirds one tap; from the bound texture's own size, so a blurred source's half-size scratch takes one; kept under GPU pressure, §12 dropping only blur and mips (Area 21, approved as built 2026-12-22) | One count for both axes, or the taps dropped under pressure |
| Spec 4 §7, the color plane (G-226) | Whether a video's color plane takes the taps | The same taps as its brightness plane, each tap converted to linear light whole (Area 21, approved as built 2026-12-22) | Color at one tap, about half the cost, kept in reserve as a §7 correction |
| Spec 4 §2 as corrected 2026-12-19, an unchanged picture (G-227) | What makes a channel's picture the same as last drawn | The same decoded frame of the same video, into the same texture, under the same grade, size, mips and pressure, no transition running, the last draw finished without an error; anything else draws, a still included (Area 21, approved as built 2026-12-22) | A hash of the channel's whole plan entry, broader and costlier every tick |
| Spec 4 §13 as corrected 2026-12-19, `videoNew` (G-228) | What `videoNew` marks | Per channel, only on a tick that picked a newly decoded frame, never for a still; a channel mid-dissolve reads new when either clip does (Area 21, approved as built 2026-12-22) | Per decoder, a wider record |
| Spec 4 §3 as corrected 2026-12-19, the real-time numbers (G-229) | The time-constraint policy's period for the clock and display threads | The screen's refresh as the period, a quarter of it to compute and half as the constraint, as the render thread has with the tick (Area 21, approved as built 2026-12-22) | The tick's period for them too, wrong on a screen faster than the tick |
| Spec 4 §10 as corrected 2026-12-20, the link's rate (G-230) | The rate a display's link runs at | The screen's current mode's rate (59.94 when it runs at 59.94), else the fastest macOS reports for it (the iMac's own screen reports no mode rate), else 60 (Area 21, approved as built 2026-12-22) | The link's own default range, which macOS may lower on a screen that varies its rate |
| Spec 4 §10 and §13 as corrected 2026-12-21, one call's vsync (G-231) | When a link call is for a vsync already presented, and how missed vsyncs are counted | A drawable shown within half a refresh of the previous call's is for the same vsync and does nothing; the vsyncs with no call come from the gap between two calls' shown vsyncs; a call with no deadline takes the vsync a refresh before the shown one (Area 21, approved as built 2026-12-22) | Count the link's calls against a clock of the engine's own, which drifts from the screen's |
| Spec 4 §13 as corrected 2026-12-21, behind and done (G-232) | How "how far behind the GPU was" and "when it had done the tick before" are read | At the tick's start, without waiting: the previous tick's buffers not yet reported complete is one behind, the tick before that too two or more; by the completion report, which comes a moment after the GPU's end, so a tick that ended just before counts behind; done is that tick's last buffer's end from its start, recorded only when it was done (Area 21, approved as built 2026-12-22) | End times compared with tick starts after the fact, exact but too late to shed work for the tick |
| Spec 4 §4 step 5 as corrected 2026-12-21, the pressure other threads read (G-233) | How long the thumbnail job, the media worker and the API's previews wait or skip | While the last tick started with the GPU behind and the GPU still runs that tick's work; once it has done it they go on with no tick since, as the next tick would decide (Area 21, approved as built 2026-12-22) | Until the next tick, which never comes when the ticks stop (a harness, an engine stopping), or a timeout |
| Spec 4 §16 as corrected 2026-12-21, what reads in pairs (G-234) | Which passes read their source pixels in pairs | Previews and channel pictures, which read finished pictures in linear light; a video's taps still read one sample each, each converted to linear light on its own (Area 21, approved as built 2026-12-22) | Pairs for the video's taps too, half their cost, averaging encoded values first (darker at high contrast) |
| Spec 4 §13 as corrected 2026-12-21, the lower third (G-235) | How the heavier show's lower third, text on a bar, is drawn | One still of words on a bar (`stills/lower-third.png`), written up and cleared by cue with a half-second dissolve: a preset's boxes have no fill behind live text, and a bar on its own layer would make six (Area 21, approved as built 2026-12-22) | A bar still and a text box on two channels |
| Spec 4 §13 as corrected 2026-12-21, the clips' bit rates (G-236) | How the heavier show's synthetic clips stand for real media | Grain over the bars, 10 Mb/s for 1080 HEVC and 40 for 2160, ProRes 422 at its own rate; without grain the 4K clip compressed to about 1 Mb/s and the decoders idled (Area 21, approved as built 2026-12-22) | Flat bars at the encoder's defaults, as the spike's clips are |
| Spec 4 §13 as corrected 2026-12-21, the notes (G-237) | How the confidence stack shows the cue's notes | A channel of their own whose preset draws a static `[Cue Note]` box; every cue has a note (Area 21, approved as built 2026-12-22) | The notes in the lyrics' preset, one layer fewer |
| Spec 4 §15, the soak script's roots (G-238) | Which roots `scripts/soak.sh` runs a scenario on, and where it writes media | The fixture roots named for the scenario (`heavy.json` on `tests/fixtures/heavy/`, others on the spike's), writing fixture media only into the repository's own fixture libraries (Area 21, approved as built 2026-12-22) | Always the spike's roots unless told |
| Spec 4 §6, a still's memory (G-239) | How a still becomes the channel's pixels, and what is left behind | Converted by vImage at its own size, nothing kept, the picture as it was: colors outside sRGB held at its edge, within one step of a half float for Adobe RGB. A still over the channel's size is still drawn smaller by CoreGraphics, which keeps the last 32 of those (Area 21, approved as built 2026-12-22) | Every still drawn as before, up to half a gigabyte kept for each size, or every still through vImage with its own scaler, a slightly different picture when scaled |
| Spec 4 §12, a last-good copy's memory (G-240) | What an output's CPU copy does when a stack switch changes its size | It takes the new size in the memory it has, so it holds as much as the largest stack the output has shown (258 MB for a 5K stack) (Area 21, approved as built 2026-12-22) | Let go at each switch, which macOS stopped taking back after the fourth, or copied at the output's own size, a scaling step more |
| Spec 10 §6 as corrected 2026-12-13, the number at first (G-216) | How many a row at first, now that the size is a number | Four a row: 184 points at 1440 by 900, the width nearest the old 212 (the cue size session, approved as built 2026-12-13) | Three a row, as many as 212 points showed at 1440 by 900, at 249 |
| Spec 10 §4 as corrected 2026-12-13, the slider's marks (G-217) | How the marks look and where they stand | 2 points wide and 4 high, 2 under the track, in the faint text color, each under the head's middle at its number, a half head in from the slider's sides (the cue size session, approved as built 2026-12-13) | AppKit's own tick marks, in the system's gray at the bar's ends, a half head off where the head stops |
| Spec 10 §6 as corrected 2026-12-13, a pinch (G-218) | How far a pinch moves the number | One number for each quarter it opens or closes, its travel counted from the gesture's start (the cue size session, approved as built 2026-12-13) | A fifth, nearer the old Smaller Cues step |
| Spec 10 §4 and §6 as corrected 2026-12-13, the width kept before (G-219) | What becomes of the width `view.json` kept until now | Ignored, as unknown keys are: the first launch of this build shows four a row (the cue size session, approved as built 2026-12-13) | Turned into the nearest number a row at the grid's first layout |
| Spec 10 §6 as corrected 2026-12-13, one a row (G-220) | How one a row looks in a grid too narrow for two at 180 | The one cell fills the row, never under 180, as every number does; the slider, with only two to offer, disabled (Spec 10 §4: disable, don't hide) (the cue size session, approved as built 2026-12-13) | One cell at 180 and the rest of the row empty, as before |
| Spec 11 §4 as corrected for Area 29, Set a Field (G-209) | What the value control holds when a field is picked | The field's current value, as the library or the machine holds it, so a change starts from what is there; a field left out, or null, opens empty (Area 29, approved as built 2026-12-13) | Empty, or the type's default, the value typed from nothing |
| Spec 5 §6 and Spec 11 §4, what the pickers offer (G-210) | Whether the browser offers what the engine always refuses | Left out or dimmed: with preset 1 or transitions 1–3 picked, Delete, Renumber and Swap dimmed (disabled, not hidden) and one already chosen saying "This one is built in and stays."; Swap's With without the object itself or the built-ins; Replace's With without the item replaced, the pool's media by hash only (Spec 2 §3); a preset's `*` layout without Not Set (Spec 1 §2). What depends on the whole library, as a renumber that would leave references dangling (check 5), is left to the engine's refusal (Area 29, approved as built 2026-12-13) | Everything offered, the engine's refusal logged when the macro runs |
| Spec 10 §4, an action with nothing to act on (G-211) | Swap on a library with one grade, Move on a channel with one audio output | The action stays in the menu, its picker saying "Nothing to pick", dim and disabled, and Add disabled (Area 29, approved as built 2026-12-13; the words added in round 2 after his try) | The action hidden until there is something to act on |
| Spec 10 §4, the form's label column (G-212) | A label longer than the drawing's 128 points, as in a longer language | The column widens to the form's longest label, up to half the form's width, the controls moving right with it (Area 29, approved as built 2026-12-13) | The drawing's 128, a longer label cut short |
| Spec 11 §4 as corrected after Adam's try, one edge (G-214) | What keeps its own width in a row that spans the column | Words only: a unit, a version tag, a button (Variables, Choose…, Add Field), a rider's This Cue Only or From Here On picker beside its value, and a lone On before its note; the row's value pickers and fields take the rest, so the row still ends at the right edge (Area 29, round 2, approved as built 2026-12-13) | Every picker spanning, a rider's value picker and its scope sharing the row evenly |
| Spec 10 §2 as corrected 2026-12-08, the engine opening the app again (G-171) | Whether a connection the engine itself drops, for falling too far behind, counts as the app ending | It doesn't: only a close by the app with neither `bye` nor `stop` opens it again; a dropped app connects again on its own (Area 28, approved as built) | Any close without `bye` opening the app, which would open a second copy beside the one still running |
| Spec 10 §2 and §3 as corrected 2026-12-08, the reopen's note (G-172) | When "Opened the app again" is noted in the command log | Once the system says the app opened; an open that fails is an engine log line naming the path and the reason (Area 28, approved as built) | Noted when the open is asked for, whether or not it worked |
| Spec 10 §3 as corrected 2026-12-08, `app` (G-173) | Which app names itself | Only Optic running from its `.app` bundle, with the bundle's path; a test host or a bare executable never does, so nothing reopens it (Area 28, approved as built) | Any client of the local socket with its executable's path |
| Spec 10 §15, what the announcements count (G-174) | Whether refusals, now on the `commands` topic, count as commands that ran | The announcer counts only the lines that ran (`ok`); refusals show in the log, not in "N commands from …" (Area 28, approved as built) | Every line on the topic counted |
| Spec 10 §9, the divider while the log is collapsed (G-175) | Whether it stays | Hidden while collapsed, back at the height it had when opened again (Area 28, approved as built) | Shown and disabled, a line with nothing to move |
| Spec 10 §9, a log with few lines (G-176) | Where they sit | At the top of the list, as the mockup draws them, the newest at the foot once the list fills (Area 28, approved as built) | Pinned to the foot, by the bar, with empty rows above |
| Spec 10 §9, the header in a narrow window (G-177) | What gives way first | The search shrinks to 100 points, then the count's words are cut (Area 28, approved as built) | The count's words cut first, the search kept at its width |
| Spec 10 §9, Sources (G-178) | Its control and how it closes | A pull-down at body size, its menu closing after each pick, as every menu in the app does (Area 28, approved as built) | A menu that stays open for several picks, which AppKit menus don't do without a view of their own |
| Spec 10 §4 and §9, G-150, the grid's least height (G-179) | What a row of cells needs above it | Its header, the list's top margin, a section's name, the list header and the gap, then one row and the inset, so the first row shows whole; the pool divider reaches 22 points less than before (Area 28, approved as built) | The old allowance, which cut the first row by about 10 points |
| Spec 9 §4 as corrected 2026-12-08, playheads of untimed media (G-180) | Media whose length isn't known, with no out-point and no duration in the index | No playhead kept, as the `channels` topic gives it no position: it starts again from its in-point (Area 28, approved as built) | Its raw media time kept, which the topic's count doesn't define |
| Spec 10 §2 as corrected 2026-12-08 after Adam's try, G-181 (G-183) | Where the ten seconds start, and an app macOS still counts as running when they end | From the first look at macOS, the wait for it to let go among them (some fifteen milliseconds in his try); an app still running at their end hasn't ended (its connection closed and it lives on), so it is left as it is, with a line in the engine log and no note (Area 28, approved as built) | Ten seconds of tries after macOS lets go, however long that takes; an open at the end anyway, which would only bring the running app forward and note an opening that didn't happen |
| Spec 10 §2 as corrected 2026-12-08 after Adam's try, G-182 (G-184) | Which crashes end quietly | Every signal a crash raises (an abort, a Swift trap, a bad memory access or instruction, an arithmetic fault, a bad system call), the main thread's stack overflow among them on a stack of the handler's own; an overflow on another thread still ends by its signal, with macOS's report and dialog, and an end macOS forces, as for memory, is macOS's own (Area 28, approved as built) | A stack for the handler on every thread the app starts, which AppKit's and Dispatch's own threads don't allow |
| Spec 11 §4 as corrected 2026-12-08, Clear with on a cue whose item's own Clear names a transition (G-169) | Whether "Channel's Transition" can be chosen there, when Spec 1 §2's write `end` with no transition falls back to the item's, so the format can't say "the channel's" over the item's | Shown and disabled, saying "The item's clear names a transition: a cue can choose another, not the channel's"; any other transition can be chosen (Area 27, approved as built) | A value in the write's `end` meaning the channel's transition (a Spec 1 §2 and Spec 3 §4 correction and a core change), so a cue can choose it |
| Spec 10 §7 as corrected 2026-12-08, the strip's End Behavior ▸ Clear | Whether it sends the clear's settings, as the Transport tab's Clear does, or a bare `end clear` | The same as the Transport tab's: `channel N end clear` with the transition and offset the `channels` topic reports, so Hold then Clear from either place brings back the write's fade (Area 27, approved as built) | A bare `end clear`, which would drop the clear's own transition and offset |
| Spec 10 §7 and Spec 11 §4, the clear's form, "An offset longer than Out less In is refused in place" | What the form measures and says, the tab's clock starting at 0:00 at In | An offset past the media's length as the topic reports it is refused under the form's rows as "It would start before In (0:00.00)", the inspector's words; nothing is sent (Area 27, approved as built) | Words naming the length ("It is longer than the media (2:00)") |
| Spec 11 §4, the end action applying at once | What a redraw from another control does to a time typed in a field and not yet applied | Each field keeps what is typed unless its own value changes (Set In, a drag of In), so Save or Return applies it; Escape still puts the field back (Area 27, approved as built) | Every field redrawn from the value at each change, losing what was typed, as Set Out and the scrubber did before |
| Spec 10 §7 and §18, the Transport tab's times, "the same rows at the same places" | Their width, 52 points fixed, which clipped "−1:01:40" in English and the time left under the long pseudolanguage | Measured from the media's length in the language shown, never under 52, kept with several channels and with nothing to play so the rows stand still; measured again only when the length changes (Area 27, approved as built) | A width fixed for the longest time in every language, wider than most media need |
| Spec 10 §7 and §15, the clear's line to VoiceOver | What it hears, the line having no label on the screen | "The clear's transition and start:" then the line's words whole, even when the name is cut short on the screen (Area 27, approved as built) | The line's words alone, as its title |
| Spec 4 §10, a cue's library version, once thumbnails draw grades (8b0ac2e) | What makes the thumbnails drawn before the fix go, since the documents they hash are unchanged | A drawing revision fed first into every version (`LibraryVersion.drawingRevision`, now 2), so every cached thumbnail is drawn once more, at the job's pace, the first time it is asked for after the update (Area 26's fix, waits for Adam) | A mark only in the versions from a graded cue on, so only those are drawn again; or nothing, a graded cue keeping its ungraded picture until something it hashes changes |
| Spec 4 §10 as corrected 2026-12-08, "every list the app has asked for" | Which form of a list is drawn again: the one asked for, or the library's now | The library's list of that uuid as it stands when the job runs, a local copy's likewise, one gone passed over; remembered while the engine runs (Area 26's fix, waits for Adam) | The list as it was when asked, which could write an old version's picture and remove the current one's |
| Spec 4 §10 as corrected 2026-12-08, a grade's blur in a thumbnail | Its radius, given in pixels of the channel | Scaled to the width the picture takes in its channel, so it looks as on air at the thumbnail's size; the grade drawn at the picture's size, no larger than the thumbnail (Area 26's fix, waits for Adam) | The channel's pixels unscaled, several times blurrier at 480 wide |
| Spec 11 §3 as corrected 2026-12-07, `render`'s reader | A quarter of a second before the time, on a video whose frames are longer than that | Two of the video's frames where they are longer, since the reader stamps the first frame it decodes with the time it started at (2c3ec7c, the spec first) (Area 26, approved 2026-12-08) | A quarter of a second always, which on a video under eight frames a second could name the wrong frame |
| Spec 8 §5 as corrected 2026-12-07, an item's last thumbnail picture | Kept or removed when another thumbnail frame is set | Removed once the new one is written, the poster's own file always kept, so `.posters/` holds one thumbnail picture per item beside its poster (Area 26, approved 2026-12-08) | Kept until a cleanup, each one synced to every campus |
| Spec 11 §4 as corrected 2026-12-08 (G-114), the content popover's Save when the item's defaults can't be edited (a library item while masters are read-only) and its Thumbnail row changed | Send the write alone, or refuse | Refused before anything is sent, the popover saying why as its other refusals do, so the write never goes without the frame asked with it (Area 26, approved 2026-12-08) | The write sent and the thumbnail frame's refusal said at the Browser's foot |
| Spec 11 §4 as corrected 2026-12-08 (G-114), a thumbnail frame set in the content popover and not yet saved when the popover is drawn again (its kind switched to Text and back, or the media chooser closed) | Kept or lost | Kept while the item is the same, dropped when another item is picked (Area 26, approved 2026-12-08) | Lost at every redraw, as nothing else in the row is kept |
| Spec 11 §4 as corrected 2026-12-07, Defaults…'s Thumbnail row on a still or an audio item | Shown or not | Shown disabled, its tooltip and VoiceOver saying "Only a video has a thumbnail frame", as the inspector's other disabled controls do (Area 26, approved 2026-12-08) | Hidden |
| Spec 11 §4 as corrected 2026-12-07, the section field's carry forward | A name given to a cue in no section | It runs on to the cues after it that are in no section, as before identities, so naming a new list's first cue names the rest; in a section, to the section's end (Area 25) | That cue alone |
| Spec 11 §5 as corrected 2026-12-07, a repeat mark inside a section | Where the lines after the mark go | On in the repeat's last copy (Area 25) | A section of their own after the copies |
| Spec 5 §4 as corrected 2026-12-07, the section verbs at the edges | `start` at a section's first cue; `start`, `join` and `hue` on a cue in no section; `duplicate`, `move` and `remove` on one | `start` at a first cue changes nothing (a `noop`; the app disables Start Section Here there, "starts a section"); `start`, `join` and `hue` on a cue in no section refused `badValue`; `duplicate`, `move` and `remove` take that cue alone, as before, a duplicate given no identity (Area 25) | `start` at a first cue refused; a lone cue's duplicate given an identity |
| Spec 10 §6 and Spec 11 §4 as corrected 2026-12-07, Color for Every "NAME" for a cue in no section | Shown or not | Shown disabled, as "Color for Every Section of This Name" (Area 25) | Hidden |
| Spec 11 §4 as corrected 2026-12-07, Section ▸ with several cues selected | What each item does | Duplicate Section, Start Section Here and Join with Section Before disabled; a color applies to every section the selection touches, one group (Area 25) | Each acting on the cue clicked |
| Spec 11 §4 as corrected 2026-12-07, a right-click on a section's band | The selection | The section's cues selected first, then the menu over them (Area 25) | The menu over the selection as it was |
| Spec 10 §10 as corrected 2026-12-07, the Undo menu after Color for Every "NAME" | Its name | "Undo Change", by the rule of the first command's verb (`edit library … set`) (Area 25) | "Undo Section Color" |
| Spec 10 §6 as corrected 2026-12-07, the start tag in a Compact cell | How wide it may grow | Up to the line less room for two chips, then cut short with "…" (Area 25) | Its whole name, pushing the chips into "+N" |
| Spec 10 §18 (Area 20's targets), the start tags | What a step of the cue size may cost | The tag measured once when a cell is shown and drawn from a kept picture: 22.4 ms at the median in Release against Area 24's 20.8 (measured afresh in every cell it was 35.4) (Area 25) | Text drawn afresh in every cell |
| Spec 10 §4 as corrected 2026-12-06, `view.json`'s cell size "outside the range" | What it is clamped to, now the top moves with the grid | 180 at the bottom and 2000 points at the top, a guard against a garbled value, so a large size chosen survives a launch on a smaller screen (Area 24, after his try) | The top of the moment, losing the size chosen on a smaller screen |
| Spec 10 §6 as corrected 2026-12-06, a grid narrowed below the size chosen | What the slider shows, and where a step starts | The width shown, at the slider's top; the slider, a pinch or Larger and Smaller Cues starts from the width shown and sets the size chosen; Larger Cues disabled there (Area 24, after his try) | The size chosen, beyond the slider's top, a step starting from it |
| Spec 10 §6 as corrected 2026-12-06, "+N" | How "+N" draws | As the dim words it was, inside the cell; a button to VoiceOver, its list on hover (Area 24) | A quiet tag |
| Spec 10 §4 as corrected 2026-12-06, the View menu | Where the new items stand | The four items of the cells together between separators: Compact Grid, Changes-Only Thumbnails, Larger Cues, Smaller Cues; on the grid's View button, Compact and Changes Only after a separator (Area 24) | One list without separators |
| Spec 10 §6 and §9 as corrected 2026-12-06, Larger and Smaller Cues | When they work | Disabled at the range's ends; in either mode, edit mode's hidden show grid taking the size when it shows again (Area 24) | Disabled in edit mode, or stepping edit mode's zoom there |
| Spec 10 §6 as corrected 2026-12-06, the size slider | What its tooltip and VoiceOver say | "Cue size", its value "212 points wide" (Area 24) | "Zoom", as edit mode's slider says |
| Spec 11 §4 as corrected 2026-12-06, "Independent View" (G-67) | Where the toggle sits and what it says | A checkbox left of the zoom slider, as the Text page's Sheet is, its tooltip "This list keeps its own folds, hidden rows and attribute lanes" (Area 23, round three, approved 2026-12-06) | A switch |
| Spec 11 §4, the default in the lane (G-69, G-70, G-72) | Where its words sit, at a narrow zoom and when pinned | At a written block's words' edge; below 96 points, where blocks drop their words, nothing; pinned, the lane cleared under its words only while its own words still show beside the channel column (Area 23, round three and the last change, approved 2026-12-06) | The words clipped at the channel column; a short tick below 96 points |
| Spec 11 §10, VoiceOver once the default is in the lane | What the lane headers and empty cells say | As before: a header "Grade, default None", an empty cell "the channel's default" (Area 23, round three, approved 2026-12-06) | The default's value read in each empty cell |
| Spec 11 §14, the committed mockup | Whether `docs/mockups/area-23-lanes.mockup.html` follows rounds two and three | Left as the record of what he approved at the look stop (the defaults as tags, the 204-point column) (Area 23, approved 2026-12-06) | Redrawn to the shipped look |
| Spec 11 §4 as corrected 2026-12-06, the toggle's menu | Its items | One per attribute, named as the chips name them, checked or not; no All or None (Area 23, round two, approved 2026-12-06) | All and None items above the four |
| Spec 11 §4, the same menu while the toggle is off | Unchecking an item then | Leaves the toggle off, the choice changed for its next opening; only checking turns it on (Area 23, round two, approved 2026-12-06) | Any change of the menu turning the toggle on |
| Spec 11 §4, "View" (G-64) | Where the View menu sits and what its items say | A pop-up left of the zoom slider, "Shared View" and "This List's View", VoiceOver's "View", a tooltip saying whose view shows (Area 23, round two; superseded by round three's Independent View toggle, G-67) | A segmented control; the menu right of the zoom |
| Spec 11 §4, "View", whose lists may have their own | A read-only list, a local copy, a list deleted elsewhere | Any list, by its own uuid: a read-only list too (the view is the app's, not the library's), a local copy apart from its master; a deleted list's view stays in `view.json`, unused (Area 23, round two, approved 2026-12-06) | Read-only lists left on the shared view; a deleted list's view removed with it |
| Spec 11 §4, the pinned block (G-65) | How it draws | The setting block's own look, whole at the lanes' left edge once its column's left edge passes under the channel column, over the lane's well so the line under it doesn't show; one a lane; dimmed with a hidden row; the selected column's wash not drawn under it (Area 23, round two, approved 2026-12-06) | Clipped by the channel column as it scrolls; a "from cue 3" tag (G-65's alternative) |
| Spec 11 §4 as corrected 2026-12-06, the Attributes toggle | Its size and place in the channel column | Spec 10 §4's 24-point small icon button, centered in a 28-point slot just left of the eye, so it stands 8 points from the eye's symbol (the mockup drew 22 in 26) (Area 23, approved 2026-12-06) | The mockup's 22 points |
| Spec 11 §4, a lane's header | Where its name and the default's tag sit | The name at the label's edge, dim; the tag ending under the eye's symbol, at least 8 from the name; a tag too long for its room ends in "…", its tooltip giving it whole (Area 23; superseded when the defaults moved into the lanes, G-69, G-71) | The tags in one aligned column; the names under the channel number |
| Spec 11 §4, the channel column beside a row's lanes | What a click there does | Selects the row; the fold, the toggle and the eye take clicks only beside the row's cells (Area 23, approved 2026-12-06) | The fold and the eye answering over the whole row's height, lanes included |
| Spec 11 §10 as corrected 2026-12-06, the lane cells | Which of them VoiceOver reads | Every one: a block's value, a line's "from cue 3", an empty one "the channel's default"; a press on any opens its popover, as a click does (Area 23, approved 2026-12-06) | Only the cells that show a block or a line, as before |
| Spec 11 §4, the lane cell a popover hangs from | Whether it is marked while the popover is open | Tinted blue, as the mockup draws it, until the popover closes (Area 23, approved 2026-12-06) | No mark, as for the content popover's cell |
| Spec 11 §4 and §2's Live, a click on a lane's cell | What it does with Live on | Fires its cue, as a click on the cell does (G-24), and opens the popover (Area 23, approved 2026-12-06) | Only selects |
| Spec 11 §4, the content popover with a row's lanes open | Where it hangs | From the selected cell itself, above its lanes (Area 23, approved 2026-12-06; it hung from under the lanes, the cell's rectangle having grown with them) | Under the row's lanes |
| Spec 11 §2 as corrected 2026-12-06, `view.json` | The Tracking switch's old setting | Ignored, as unknown keys are: every toggle starts off (Area 23, approved 2026-12-06) | Migrated: every channel's toggle on where the switch was on |
| Spec 10 §7 as corrected 2026-12-06, the next row | Where the go-to field goes once Next fills the row | Under Last, one width with it, with the line that says why beside it under Next: two rows, 12 from every edge (Area 22, approved 2026-12-06) | The go-to field kept at the row's end, Next between it and Last, the line under them as before |
| Spec 10 §7 as corrected 2026-12-06, Hold | How Hold splits Next's room | Into equal halves, Next on the left, Hold on the right (Area 22, approved 2026-12-06) | Next keeping the larger share |
| Spec 10 §7 as corrected 2026-12-06, the Transport tab with several channels or none | What its disabled rows show | The scrubber's track with no head, its times as "–:––" in the faint color, the end behavior with none chosen; with nothing to play, one channel's five buttons, disabled, under "No transport" (Area 22, approved 2026-12-06) | Several channels' four buttons with nothing to play |
| Spec 10 §4 as corrected 2026-12-06, the Transport tab's buttons | Play's emphasis once every button is 40 high | Play and Pause 56 wide with the strong fill, the secondary buttons 40 square (Area 22, approved 2026-12-06) | Play taller than the row |
| Spec 10 §4 as corrected 2026-12-06, a list's rows | Where a list's selection runs | 4 points in from the panel's sides, the 2-point blue edge at its left, the row's words at the panel's 12; the media panel's folder rail too, its first row level with the first tiles (Area 22, approved 2026-12-06) | Rows to the panel's very edge |
| Spec 10 §4 as corrected 2026-12-06, the grid | Its margins | 12 from the panel's sides, as every panel (they were 20), the cells 12 apart; its header's row 12 from the top (Area 22, approved 2026-12-06) | The grid's 20, apart from the rule |
| Spec 10 §4, "How each piece draws" | No row for the radio button or the switch | Drawn as the Checkbox row's kin: a round mark with a 6-point dot, and a 30 by 18 capsule with a 14-point knob; the well and a strong hairline, chosen or on blue with white, after Adam's drawing of the inspector (Area 22, approved 2026-12-06) | The trigger's radio buttons as a segmented control and the switch as a checkbox |
| Spec 10 §4, "Type" | The face of command text (the command bar, commands as text, canonical text) | SF Mono at the scale's sizes (Area 22, approved 2026-12-06) | SF Pro with tabular digits |
| Spec 10 §4, "Colors" | The cue grid's own overlays in Adam's drawing | Named in the palette as drawn: a held channel's bar white at 17%, a text tile's edge and a tracked value's line white at 30%, a hidden row's dim the panel at 60%, selected words blue at 45%, the check's white (Area 22, approved 2026-12-06) | Folded into the hairlines, which changes his drawing |
| Spec 10 §4, "Controls" | Edit mode's form rows and fields, at 24 and 26 points | Fields and their rows at the regular 28, small buttons at 24, a popover's heading at title size; forms grow and scroll sooner (Area 22, approved 2026-12-06) | Left at 24 |
| Spec 10 §4 and §7, "Nothing moves under the pointer" | The tabbed panel's first height and its divider's limits | The Transport tab's one-channel height to start; from the bar and two rows of tiles to leaving the strip its header and one row of cells (Area 22, approved 2026-12-06) | The tallest tab's height to start |
| Spec 10 §7, the kept places | How wide Hold's and Clear Popups' places are | 72 and 112 points, so each fits under either pseudolanguage (Area 22, approved 2026-12-06) | The mockup's 64 for Hold |
| Spec 10 §4, "Segmented control" | A row too narrow for every segment's words | Each segment its words' width and an equal share of what is left; too narrow, 2 points either side, then a size smaller, body down to small (Area 22, approved 2026-12-06) | Equal widths, clipping |
| Spec 10 §4, under Area 20's divider target | Where panels draw by their layers | In the running app and the benchmark; offscreen renders and tests paint as before (Area 22, approved 2026-12-06) | Layers everywhere, which offscreen capture doesn't read |
| Spec 11 §9 and §10, the stage's scrubbers | Their arrow keys' step | A tenth of a second over a transition's curve and the lanes, a second along a grade's video (Area 22, approved 2026-12-06) | The Transport tab's five seconds, too coarse for half a second |
| Spec 11 §9, the stage's times | Which times stand either side | The time played at the left and the whole at the right, as the playheads mockup draws them: seconds for transitions, a clock for a grade's video (Area 22, approved 2026-12-06) | The Transport tab's time left at the right |
| Spec 11 §9, the stage's scrubber | One or three, and where it ends | One, for whichever object shows; over a transition or the lanes it reaches the very end, where the Transport tab's stops a millisecond short of a media's last frame (Area 22, approved 2026-12-06) | Three scrubbers |
| Spec 11 §9, "The lanes are drawn neutral" | The two gains and the marks | The outgoing gain dim, the incoming in the text color; the trigger and the picture's change dashed and dim, as the curve's trigger (they were amber) (Area 22, approved 2026-12-06) | Both gains in the text color |
| Spec 10 §18, the audits over the Settings window | How to audit what SwiftUI draws | The rule test over its source, the SwiftUI pieces tested against the AppKit ones, and renders; the view audit reads AppKit's views only (Area 22, approved 2026-12-06) | Auditing rendered pixels |
| Spec 10 §18, the rule test | OCore's document `Color` read as SwiftUI's | `DocumentColor`, a name for a document's color in the edit forms (Area 22, approved 2026-12-06) | An exception in the scanner |
| Spec 10 §4, "each kind of thing is drawn one way" | What stays the system's | The Settings window's menu pickers (tinted blue), the first-run sheet's radio buttons, the output confirmation panel's Revert and Keep (Revert answers Return) (Area 22, approved 2026-12-06) | Every one moved now |
| Spec 10 §3, under Adam's order "one pass per burst" (2026-12-05) | What arrives together, and how long a pass runs | The messages that come while a hop waits for the main thread, handed over in that hop in order; what comes during the pass goes in the next hop (Area 20) | Draining until nothing waits, which a flood of messages could keep from drawing |
| Spec 10 §15, "Every change of the live cue is announced" | Several `live` reports in one burst | Each announced as it came, with the source of the command just before it; the `state` answer's live report is where things stand (Area 20) | One announcement for the burst's last live state |
| Spec 10 §15, "an output that stops presenting" | An output that stops and starts again within one burst | Not announced: the outputs are read once a burst (Area 20) | A check on every outputs report |
| Spec 10 §18 as corrected 2026-12-05, "a `thumbnails` event updates its one cell" | A thumbnail in a burst with other reports | Its one cell still, unless the burst also changes what the grid is built from (Area 20) | The grid built again for any mixed burst |
| Spec 11 §2, under Adam's order "edit mode refreshes only the regions a change touches" | Which of the store's parts edit mode shows | The library, what is live, thumbnails, media, the lock, outputs and stacks, devices and the history; a channel only when its content's kind or label changes; not the metrics, audio, popups, timers or saving (Area 20) | Every store change, as before |
| Spec 11 §2, the same order | When a region hidden at a change catches up | When it next shows (Area 20) | Refreshed while hidden |
| Spec 11 §4, "Add inserts the command after the selected one" | Whether a redraw keeps the chosen command row | Kept until it is clicked again or its line changes (Area 20) | Let go at every redraw, as the rows remade before did |
| Spec 10 §7, the meters | When a meter is drawn again | When its bar moves a whole point, its color zone changes or its sound comes or goes (Area 20) | At every refresh of the display |
| Spec 10 §6, the chips | How chips are drawn and worded | Each kind drawn once into a picture at the screen's scale and reused; a chip's words made when its tooltip or VoiceOver asks (Area 20) | Drawn and worded afresh in every cell |
| Spec 10 §8, the mirrored screens' note | When the screens are asked whether they mirror | Only while the machine has no outputs, the one case the note speaks of (Area 20) | At every redraw of the top bar |
| Spec 4 §10, "scheduled two to three ahead ... the sink re-schedules the previous frame so the card never starves" | When the last frame is sent again | Only once the next empty slot is under a frame away on the card's stream clock; until then the sink waits for the next frame, each frame going out once, in tick order (Area 7, approved 2026-12-01) | Counting frames queued, which sent a frame again while the next was a few milliseconds from done, and showed every run's first frame twice |
| Spec 4 §10, a slot the stream has passed | What the sink does when its next slot is under half a frame away | Moves on to the slot two frames ahead, so the card never gets a frame for the past (Area 7, approved 2026-12-01) | Scheduling it anyway, which the card drops or shows late |
| Spec 4 §2, "All engine time is monotonic", with a card as the master | What a tick's reference is | The Mac time of the card's frame boundary; the card's own time only for the card (Area 7, approved 2026-12-01) | The card's time, which the watchdog and the display read as the Mac's |
| Spec 4 §10, a display's tick "stepped by the master time between refreshes" | How the master time is read | From the published frames' ticks and their Mac-time references, so a display beside a card slips once as the clocks cross (Area 7, approved 2026-12-01) | The screen's own vsync time at the master's nominal rate, which drifted into minutes of repeats |
| Spec 4 §10, "If the due frame is still on the GPU" | Which of the tick's GPU work a display waits for | Its channel and stack passes, which draw what it shows; not the tick's sink buffer, a card's encode and the previews (Area 7, approved 2026-12-01) | All of the tick's work, which made a display beside a 4K card repeat one refresh in four |
| Spec 4 §10 and §11, SDI embedded audio "scheduled against the same stream time as the video" | Its clock and how far ahead | The card's stream clock; ahead by the picture's measured tick-to-slot delay, one tick, and one field at 1080i (three frames until measured), each block stamped with the stream time of the frame it sounds with (Area 7, approved 2026-12-01) | The card's hardware clock and a fixed three frames |
| Spec 4 §15, "frame-accurate against the capture" | What the capture counts | Every tick once, in order, at the output's step; both fields from one pair at 1080i; nothing unstamped between the first stamp and the run's highest tick; what the card holds after the engine stops not judged; the stamp in the first sixteen pixels of each field's first line, only under `--stamp-sdi` (Area 7, approved 2026-12-01) | A comparison of whole pictures, which can't tell a repeated still from a stall |
| Spec 4 §15, "A/V sync within one frame on a clapper fixture" | How many claps | 45 a run with the clapper scenario (a clap every four seconds), the click against the start of its flash frame (Area 7, approved 2026-12-01) | The spike's four claps in ten minutes, too few to see the spread |
| Spec 4 §16, Colour, on the capture | The bars and the tolerance | Eight 100% bars over black, 18% and 50% grey and white, twelve points within two codes of the CPU reference (every run read 0) (Area 7, approved 2026-12-01) | SMPTE bars, which need more than a still |
| Spec 4 §13, display re-presents "about one per five minutes" | Beside a card master, whose rate differs from the screen's by more | Accepted at the card's drift, about one per three minutes, with §13 left as it is: the displays are to become outputs on the card's clock later (Adam, 2026-12-01) | §13 judged against the drift measured in the run |
| Spec 4 §15, "Three hours on the test bench" | The length of the green run with the card | One hour with capture, on Adam's word of 2026-12-01 | Three hours |
| Spec 4 §11 as corrected 2026-11-30, "advanced one tick per frame" | Which tick: the master's nominal period, or the time each tick's clock stamps | The master rate's nominal period, held per sounding instance; half a tick of drift from the device's clock reads it again, so a master a hair off its nominal rate shows as one uneven step now and then, as any rate mismatch does (A/V clock fix, approved 2026-11-30) | The master clock's own tick stamps, which share no timebase with a device on the card's stream clock or a software device |
| Spec 4 §11 as corrected 2026-11-30, "read again ... after a pause" | Whether a resumed sound's clock goes on from the last delivery or from the resume | From the resume: the device's host time is stamped as the sound plays again, so its media time stands where it paused (it had read ahead by the pause until the next buffer, a fault found on the way) (A/V clock fix, approved 2026-11-30) | Left as it was, the first frames after `play` running ahead for a buffer |
| Spec 4 §12 as corrected 2026-11-30, "A file's sound can't be read" | Where the tick's clock takes over, and whether the sound is tried again | At the time the picture was read at, so it goes on without a jump; the sound stays off for the rest of the write, a seek, a play after stop or an output edit not opening it again, so it is logged once; the reader's technical line is a warning and the control loop's sentence the one error (A/V clock fix, approved 2026-11-30) | Each seek trying the sound again, and logging again |
| Spec 4 §12 as corrected 2026-11-30, the same row | Which instances it covers | The live instance and the outgoing one of a transition; a sound tail already without its picture runs out its fade (A/V clock fix, approved 2026-11-30) | The live instance alone |
| Spec 4 §11, the decoder's output | The layout to name for the two channels it reads | Stereo for two, mono for one, the channels in order for more; a mono file reads the same both sides as before; a 5.1 file is folded down by AVFoundation, not tried (A/V clock fix, approved 2026-11-30) | Passthrough of the file's own format, with a conversion of the engine's own on the decode thread |
| Spec 10 §3 as corrected 2026-11-30, the `errors` badge | Which lines, in what order, on what clock, kept how long | Error and severe lines; `recent` newest first, as the app lists them; `at` in UTC to the second; the window read on the wall clock the lines are stamped by; the last thousand error lines kept for the count, apart from the log's other lines (A/V clock fix, approved 2026-11-30) | Warnings counted too; `recent` oldest first |
| Spec 10 §8 and §14 as corrected 2026-11-30, the Errors tag | Its list and Show Log, and edit mode | Each line "19:02  the engine's words", newest first, then "and N earlier errors, in the log" when there are more than the twenty sent, then Show Log, which reveals the machine root's `logs` folder (the root while there is none); shown in edit mode too, where it turns the engine pill amber (A/V clock fix, approved 2026-11-30) | A submenu under the engine pill in edit mode; Show Log opening the newest log file |
| Spec 10 §7 as corrected 2026-11-30, the "No sound" tag | Where on the cell | After "missing", before "reset", in red, while `soundFailed` stands (A/V clock fix, approved 2026-11-30) | Over the picture |
| Spec 10 §19, choice U-5 | Whether "the transport ... lack[s] a seeker head" (Adam, 2026-11-30) asks for seeking now | U-5's alternative: `channel N seek DURATION` with its projection and engine work, the specs corrected on the branch first (transport rework, approved 2026-11-30) | The bar redrawn as position only, seeking left for v1.5 |
| Spec 2 §3, `channel N seek DURATION` | Absolute or relative; its lock and undo classes | Absolute, from the in-point; Back 10 and Ahead 10 are the app's own sums from its position; passes lock and is runtime undo, as `play`, `pause` and `stop` (transport rework, approved 2026-11-30) | A relative form (`seek +10`) in the vocabulary |
| Spec 3 §4, a seek's state | What a seek changes in the state, and on what it does nothing | Nothing but a stopped clip's transport, which becomes paused so the frame sought shows; `noop` on text, empty, missing media and stills (transport rework, approved 2026-11-30) | A stopped clip left stopped on its poster, the position kept for Play, which needs a new state field |
| Spec 4 §6, Seeking | What shows while the new reader pre-rolls; where past the end goes | The picture held at its media time (a stopped clip's poster), its sound paused, then a cut to the frame showing at the position; past the end held a millisecond short of the out-point, so a seek never ends the item or fires its `clear` (transport rework, approved 2026-11-30) | Black or the poster at once; a seek to the end running the end behavior |
| Spec 4 §6, the decoder count | Whether a seek's second reader counts against the channel's decoder cap | Not counted: it lives only until its first frame, as a transition's incoming beside its outgoing (transport rework, approved 2026-11-30) | Counted, a seek refused or stepping on another instance at the cap |
| Spec 10 §7, the scrubber | Seek while dragging, or once | One seek where the head is let go, the time under it shown meanwhile, so the output takes one pre-roll; a click seeks at once (transport rework, approved 2026-11-30) | Seeks sent as the head moves, scrubbing on air |
| Spec 10 §7, the steps | How far Back, Ahead and the arrow keys move | Ten seconds for the buttons; five for VoiceOver's and the arrow keys' steps on the focused scrubber (transport rework, approved 2026-11-30) | Other steps, or a setting |
| Spec 10 §7, the head after a seek | Where the head stands until the engine reports the new position | At the position sought, counting on while the media plays, until the engine's next `channels` event for that channel (transport rework, approved 2026-11-30) | The app's estimate from the last report, which jumps back for up to a second |
| Spec 10 §7, "a press is never lost to a redraw" | How the strip and the other tabs, which draw themselves anew on every `channels` event, keep a press | While one of their buttons is held the region keeps its views, and draws anew on the window's next quarter-second tick after it is let go (transport rework, approved 2026-11-30) | Every cell and tile updated in place, a larger rewrite of the strip |
| Spec 4 §6, the frame queue: "takes the newest frame at or before the instance's media time" | The decoder hands frames on in the order the file stores them, which with B-frames isn't presentation order; where they are put back in order | On the decode thread, before the queue, so the queue and its pick stay as they were: the newest by presentation time is then the newest pushed (decoder fix, approved 2026-11-30) | A queue whose pick searches every frame by time, which breaks the ring's release of older frames |
| Spec 4 §6, the frame queue, with B-frames | When a decoded frame may go on to the queue | Once nothing still to be read can be shown before it: the samples' decode times less the file's lead (the most a sample is shown before its decode time), read from the file's sample table when the reader opens, the largest seen so far where the table can't be read; no more than sixteen held; a frame earlier than one already sent is dropped, counted and logged once (Spec 4 §12) (decoder fix, approved 2026-11-30) | A fixed reorder depth read from the codec's parameter sets, which needs a bitstream parser; VideoToolbox's own temporal processing, which didn't reorder on this Mac |
| Spec 4 §6, Trims, Loops and End of media | In and out points on which times, for a file with an edit list | The file's timeline after its edit list, as the decoder stamps its frames and as the asset's duration counts; the reader's empty edit marker skipped, not decoded (decoder fix, approved 2026-11-30) | The media's own times, as the demuxer gave them, which ended each pass early by the edit's offset |
| Spec 4 §6, Loops: "switches readers on the exact frame" | Where the reader stops when a frame shown after the out point is stored before B-frames shown before it | Once nothing still to be read is shown before the out point; a sample shown after it but stored earlier is decoded, as the B-frames need it, and its own frame dropped (decoder fix, approved 2026-11-30) | At the first sample shown at or after the out point, which loses the B-frames before it |
| Spec 4 §5, the decoder pool of eight | Where the frames held for reordering come from | The decoder's pool, inside its headroom: at most three held for Adam's files and the test clips, and the pool figure the metrics report left as it was (decoder fix, approved 2026-11-30) | A larger pool figure for files that need reordering |
| Spec 10 §12, "a salted hash (PBKDF2)" | The hash's parameters and the item's form | PBKDF2 with HMAC-SHA256 through the system's CommonCrypto (no package, no ADR, as CryptoKit needed none); a 16-byte random salt; 600,000 iterations for a new hash, the count kept in the item so any count checks; the passcode in its NFC form, so the same letters typed two ways match; the item JSON with sorted keys under `passcode.<machine uuid>` (Area 18, approved 2026-11-29) | Another count or function; a binary item |
| Spec 10 §2 and §12, reading the two items | In what order, and on what thread | One serial Keychain thread for both items, the passcode first, then the token; every write after on the same thread, in order; the LAN listener takes its token from there (Area 18, approved 2026-11-29) | Each item read on a thread of its own, as Area 19 read the token |
| Spec 10 §12, "Each request but `token` writes a note" | An `unlock` with the right passcode while the station isn't locked | Answered `ok`, with no note and no event, since nothing changed (Area 18, approved 2026-11-29) | An `unlocked` note anyway |
| Spec 10 §12, `resetPasscode` | A reset while the station isn't locked | The passcode forgotten and its item removed, noted `passcodeReset` with `unlocked` false (Area 18, approved 2026-11-29) | Refused, with nothing to unlock |
| Spec 10 §12 and §3, the unlock's answer | Whether `ok` comes before or after what the unlock changed | After that build's `library` event (cause `lock`) and `engine` event, so the app sees the station unlocked first (Area 18, approved 2026-11-29) | At once, from the request's own thread |
| Spec 10 §12 as corrected 2026-11-29, on disk | A hand change to `machine.json` that leaves the lock alone, while the engine runs | Not read, as before Area 18, and written over when the engine next writes `machine.json` for an edit of its own; it takes effect at the next launch only if nothing wrote over it (Area 18, approved 2026-11-29) | Read while the engine runs, which is a reload of the machine settings the engine has never done |
| Spec 10 §11 and Spec 5 §6, the checks Area 17 built | Where each fact comes from, and before it is read | The devices as the `devices` topic last read them; the fonts read at launch and at each `fonts` query; the media places and the machine root from the launch; the time zones Foundation knows; a check whose fact isn't read yet is left out, as the harness leaves them (Area 18, approved 2026-11-29) | Refusing the edit until every fact is read |
| Spec 10 §12, "after five, it says when to try again" | How, and what the controls do meanwhile | "Too many wrong passcodes. Try again in 0:42.", counting down each second on the app's clock; Unlock sends nothing until then; the line goes when the time is up (Area 18, approved 2026-11-29) | The time of day it opens again |
| Spec 10 §11, the token's row | What Show, Copy and New Token… show | Show until Hide or the page closes; Copy puts it on the pasteboard without showing it; New Token… shows the new one, to hand to the remotes (Area 18, approved 2026-11-29) | New Token… leaving it hidden |
| Spec 10 §4 and §12, when the lock's controls are disabled | Each one's rule | Lock Station: disabled while unlocked and the passcode can't be read; locked, it always opens the unlock sheet, which holds Forgot Passcode…, the way out. Set or Change Passcode… works under the lock (one of the lock's own controls); Forgot Passcode… is disabled only while unlocked with no passcode set (Area 18, approved 2026-11-29) | Lock Station disabled whenever the passcode can't be read |
| Spec 10 §11 as corrected 2026-11-29, Settings under the lock | Which of a page's actions that aren't edits keep working | Those §12 lists: Take a Snapshot Now, Reveal Snapshots in Finder, the token's Show and Copy; Login Items in System Settings… and Restore a Snapshot… stay disabled (Area 18, approved 2026-11-29) | Login Items enabled too, since it changes nothing of the show |
| Spec 10 §4, where the lock's sheets show | The window each opens on | From Lock Station, the menu and the tag, sheets on the main window; from Roles and lock, Set or Change Passcode… and the reset's message on the Settings window, and Unlock in its field on the page (Area 18, approved 2026-11-29) | Every lock sheet on the main window |
| Spec 10 §8, the lock tag | Its look and place | "Locked" as a red tag after the live position and Back to Live, on the left as §8 places it; hidden in edit mode, which the lock closes (Area 18, approved 2026-11-29) | Among the tags at the right |
| Spec 10 §12, the passcode sheet and the reset's message | The second field, the checks, the message's form | The second field reads "Type it again"; four characters and the two agreeing are checked before anything is sent; after a reset, a small sheet "Passcode removed" with the sentence and OK (Area 18, approved 2026-11-29) | An alert for the reset |

### Spec corrections proposed

The new name's corrections went on its branch before its code (ab0b325): Specs 1, 2, 4, 8, 10, 12
and 13, ADR 0009, the UX spec and `ARCHITECTURE.md` say Optic, and Spec 2's resolved questions no
longer call the Bonjour name a placeholder. ADR 0007 keeps the old name, as a record. They are on
`main` with its merge (3c488ae).

Area 30's corrections went on its branch before their code: Spec 12 §3 (how MTC is read, and what the
tests at the Mac found), §4 to §9, with Spec 10 §3, §5, §7, §8 and §11 and Spec 11 §4; they are
on `main` with its merge (5859282).

Spec 12's corrections (its §10) were applied on Adam's acceptance, on `main` (167d769). The
media fixes' one correction was made on their branch before its code, on the plan Adam approved
(9fdb6c0), and is on `main` with their merge (cc95d37): Spec 4 §11, a pass whose sound ends
before its picture filled with silence to the picture's length.

Area 21's corrections were made on its branch before the code they govern, on Adam's
answers: Spec 4 §6, §10, §12, §13, §15 and §16 with Spec 9 §2 (acca44e); §2, §3, §7, §10,
§13 and §16 for the five fixes he picked first (7060e8b) and §13's GPU time counted once
(c297e5c); §10, §13 and §16 for a display that never waits (10f6482), then its frame read at
the link's deadline (e8e0c11), with §2 and §16 brought level (e3eb86a); and §2, §4, §12,
§13, §15 and §16 with Spec 10 §18 for the GPU judged by work done in time and the heavier
show (82f7cb6). The two memory fixes left the spec's words standing. They are on `main` with
its merge (9d2ba3f).

Found by Area 21, left for a later engine session on Adam's `approved` (2026-12-22):

- Spec 4 §12 has a GPU failure hold every sink's last frame "from CPU copies kept for this
  purpose". The engine keeps the copies, and nothing reads them: a failed command buffer
  leaves the GPU's textures whole, so the sinks hold their last frame from those. The fix:
  say so in §12 and drop the copies (47 MB for a 1080 output, 258 MB once it has shown a 5K
  stack), or put them on the screens when the GPU itself is lost.

Area 7's correction was made on its branch before the code, on Adam's answer to its plan
(2026-11-22) and is on `main` with its merge: Spec 4 §15, the bench's 6G card with stack 1
on the DeckLink at 1080p60 in place of the wall's display. Its other readings left the
spec's words standing (the table above). The A/V clock fix's corrections were made on `fix/av-clock` before the code, on Adam's word
of 2026-11-30 (f9b7494), and are on `main` with its merge: Spec 4 §11, the audio clock read at
the frame's time and a sound that can't be read playing silent on the tick's clock; Spec 4
§12's row for it; Spec 10 §3's `soundFailed` and `errors` badge, §7's "No sound" tag, §8's
and §14's Errors tag. The transport rework's corrections were made on its branch before the
code, on Adam's word of 2026-11-30 (d504c0a), and are on `main` with its merge: Spec 10 §7's Transport tab
rewritten with the seek head and §19's U-5 answered with its alternative; Spec 2 §3's
`channel N seek DURATION` row and §6's OSC example; Spec 3 §4's seek semantics, §6's `seek`
effect and §9's rows 25 and 26; Spec 4 §6's Seeking paragraph, and its Loops paragraph
saying the queue is read at a time that keeps rising (the code had wrapped it).
The decoder fix follows Spec 4 §6 as written: "the newest frame at or before the
instance's media time" is what the old code broke. Area 18's corrections were each made
before the code they govern, on Adam's word: Spec 4 §15 and Spec 10 §16, the gate lifted
(2081a74); Spec 10 §3, §11 and §12, on its answers to the plan (9db1ec4).

Area 20's corrections were made on its branch before stage 2's code, on Adam's answers at
stop 1 (8845a02): Spec 10 §6, the thumbnails asked again
for only the list a cue or list edit names; Spec 10 §18, the grid in place; Spec 11 §13,
the hidden show grid left alone in edit mode, and the Area 14 row's zoom range made 72 to
480, as §4, G-9 and the code have it (found by the docs session of 2026-12-02). They are
on `main` with its merge (622e5a0). Stage 3 proposed none.

Area 22's corrections were made on its branch before stage 2's code, on Adam's answers at
stop 1 (b1a0709): Spec 10 §4 rewritten as the design reference, with §7, §15 and §18;
Spec 11 §2, §9, §10 and §13; on his word of 2026-12-06 after his look at the brief,
Spec 10 §4's spacing rule and §7's next row and Transport tab (73d8ecf); and, with his
approval, §4's Radio button and Switch rows and its rows for the cue grid's overlays
(fec848a). They are on `main` with its merge (4ee68d5).

Area 23's corrections were made on its branch before its code, on Adam's answers to its
plan and his look at its mockup (35aa591): Spec 11 §4's Attributes paragraph in place of
Tracking, with the channel rows naming the toggle and a hidden row's lanes dimming; §2's
`view.json` sentence; §10's words for the toggle, the lane headers and the lane cells, and
the toggle's keyboard path; §13's Area 23 bullet, the Area 14 bullet's Tracking clause
pointing to it; §14's G-55 to G-61, G-45 marked revised; and the approved mockup committed
beside them. §10's VoiceOver examples were then made to quote what the code says (1f16651).
On his answers at its review, the same day, before round two's code (02aa1dd): §4's toggle
menu of single attributes, each channel's own, the View menu with a list's own view, the
pinned block, and a cell's menu gaining Attributes ▸; §2's `view.json` sentence; §10's
menu action and keyboard path; §13's Area 23 bullet extended; §14's G-62 to G-66. After his
try of round two (688b5ea): the Independent View toggle in place of the View menu, the
defaults in the lanes and out of the headers, the column at 188 points (G-67 to G-71); and at
his approval, the default without a line (1f3b5a3, G-72). They are on `main` with its merge
(cdbb662).

Area 24's corrections were made on its branch before its code, on Adam's answers to its
plan and at its look stop (5c46eee): Spec 10 §3 (`changes` in the `thumbnails` query and
topic), §4 (the View menu's items, `view.json`'s cell size and Changes Only, the zooms'
sliders without a typed field), §6 (chips for what a cue changes, the cells' size, Changes
Only), §9 (⌘+ and ⌘−) and §18; Spec 4 §10 (a cue's changes-only thumbnail); Spec 11 §1, §3
(`hide` mutes a hidden channel's slot) and §13; Spec 1 §5; with the approved mockup in
`docs/mockups/cue-tiles.mockup.html`. On his answer during the app's stage, the least size
180 in place of 160 (1aecad5), the mockup redrawn to it (8e2d036). On his answers after his
try, the top two cells a row of the grid as it stands in place of 480, a narrower grid
showing two a row and the size chosen coming back (Spec 10 §6 and §18, 82f50b7), the
mockup redrawn to it (3d1f4b5); the thumbnails stay at 480 pixels wide, for a later engine
session if the largest cells want sharper pictures. At his approval, ⌘= beside ⌘+ for
Larger Cues and §6's "+N" example quoting the app (Spec 10 §4, §6, §9 and §18, 8f8c036).
They are on `main` with its merge (59c981a).

Area 25's corrections were made on its branch before its code, on Adam's answers to its
plan and at stop 1 (f0baf4a): Spec 7 §2 (a section's identity, start and color), §9, §10
and §11 (Q-13 to Q-17); Spec 1 §2 and §5 (a cue's `sectionUuid` and `sectionHue`,
`library.json`'s `sectionHues`); Spec 2 §3; Spec 3 §5 (the nearest section); Spec 4 §10
(a thumbnail's version without a section's identity and color); Spec 5 §3 to §7 (`section
start`, `join`, `hue`, `edit library`); Spec 9 §5 (an undo step named by its section verb);
Spec 10 §4, §6, §15 and §18; Spec 11 §4, §5, §10, §13 and §14 (G-73 to G-83); with the
approved mockup as `docs/mockups/sections.mockup.html`. On his answers at stop 2 (810f767):
Spec 7 §2, `remove` keeping two sections of one name apart as `move` does; Spec 10 §10, the
section verbs' names in the Undo menu; Spec 11 §14's G-84 and G-85. At his approval
(51fafed): Spec 10 §4, §6 and §18, View ▸ Section Names; Spec 11 §14's G-86. The app's
stage proposed none. They are on `main` with its merge (67fd3c4).

Area 26's corrections were made on its branch before its code, on Adam's answers to its
plan and at stop 1 (2bcaf3e): Spec 10 §4, §6, §7, §9, §15 and §18; Spec 11 §2, §3, §4,
§10, §13 and §14; Spec 4 §6; with the approved mockup as
`docs/mockups/in-out-inspector.mockup.html`. Writing its test found the reader's two frames
on a slow video (2c3ec7c, Spec 11 §3). On his answers after his try, the thumbnail frame
(962f681): Spec 1 §7, Spec 8 §5 and §11, Spec 4 §10, Spec 10 §6, §9 and §18, Spec 11 §2
to §4, §13 and §14. Its Spec 11 §14 choices were renumbered G-87 to G-113 after Area 25's
(efe94b6). On his answer after his try of 2026-12-08, the thumbnail frame set from the
content popover too (8316283): Spec 8 §5, Spec 10 §9, Spec 11 §2, §4, §13 and §14's G-114.
At his approval, the fix's (8b0ac2e): Spec 4 §10, a thumbnail's pixel box at offset 0
drawn through its channel's grade, and a picture written after thumbnails drawing again
the lists the app asked for. They are on `main` with its merge (9df2984).

Found while fixing Area 26's thumbnails, for Adam's word (the table above):

- Spec 4 §10 lists what a cue's library version hashes; the code also feeds it a drawing
  revision (`LibraryVersion.drawingRevision`, 2 since c6f9f37), raised when a change to
  how the job draws makes the thumbnails on disk wrong under the same documents. The fix:
  "and the revision of the job's drawing, raised when the drawing changes" added to that
  list, if he keeps the reading.

Found while building Area 26, not fixed there:

- Spec 2 §3 and Spec 3 §4: a media write's `in` and `out` are checked only for being 0 or
  more (core's `CommandValidation`), so a write whose `out` is at or before its `in`, sent
  by OSC, the API or a macro, passes; the inspector refuses one in the app, and an item's
  defaults are checked in full (Spec 8 §5). The fix: refuse `out` at or before `in` in a
  write with `badValue` in core's validation, in a session that may touch `core/`. An
  `out` past the item's end can't be checked there, without the media index.

Found by the docs session of 2026-12-02, for the next session that corrects that spec:

- Spec 9 §7 and Spec 10 §1 name v1.5's "distribution conventions"; the row is now
  "Distribution" (2026-12-02). The fix: the new name, when the Distribution spec is
  written.

Found while planning Area 24 (2026-12-06), not fixed there:

- Spec 4 §10 and Spec 10 §6: a macro's own commands aren't in a cue's library version
  (only the media they name, `LibraryVersion`), and a macro edit doesn't make the app ask
  again for thumbnails, so a cue that runs a changed macro keeps its old picture, of
  either kind. The fix: the commands of the macros a cue runs fed into its version, as
  their media are, and a macro edit named among the changes §6 asks again for.

Found while planning Area 30 (2026-12-23), not fixed there:

- Spec 10 §11: Settings ▸ Variables never asks before the timer or popup count is lowered
  below a timer that runs or a popup that is set. The question is built and tested, but the
  facts it reads (`SettingsFacts`' `runningTimers` and `setPopups`) are filled in only by its
  tests. The fix: the Settings window filling them from the `state` it already holds, with a
  test through the window's own facts.

## Next

**The logo** (branch `tweak/optic-logo`, from `main`), in a session of its own with no area number,
now that the new name is merged: the app's icon, the README's picture and the logo on the window
while the engine starts. What to build, and what to ask first, is Part 2 of Adam's
`optic-rename.md`; its files are the `optic-logo` folder he keeps with it. Copies of both are in the
main checkout's untracked `.build/optic-name-scratch/`. Neither goes in the repository as it is. It
opens with one thing seen on his Mac on 2026-12-24: macOS 26.3 draws the icon as made from 64 pixels
up, and puts it on a gray plate at 32 and under, in the Finder's lists, as it does with VS Code's and
OBS's. Part 2 says to stop and tell him, and he may not mind.

**Area 34, LTC in** (branch `area/ltc`), in its own Nimbalyst worktree session: the next area in
`docs/build-order.md` that can start, now that Area 30 is merged. It opens with macOS's orange
dot: Apple's setting that hides it has to be allowed once from Recovery, and the restart ends
every running session, so the area starts when Adam can spare the Mac for that. Nothing in
`core/` or `engine/` runs unattended. Its prompt, verbatim from `docs/build-order.md`:

```
Area: 34, LTC in: the timecode reader. Spec: docs/specs/12-timecode.md §3 (The reader,
macOS's answer, LTC and when it counts), §6 (the timecode request), §7 (Settings ▸
Timecode), §8 (the orange dot, and when something fails) and §9, with
docs/decisions/0009-timecode-reader-app.md and Spec 10 §3 (askTimecode). Starts after Area
30 is merged, when Adam has time to restart his Mac into Recovery: the restart ends every
running session. On main: following, song starts, the app and MTC; the TimecodeSource seam
(engine/OEngine/Seams/TimecodeSource.swift), its lock-free mailbox and TimecodeTracker, the
one rule for what counts, tested at LTC's pace; EngineProcess's timecodeSources, which
answers nil for LTC; ApiHub.askTimecode, which answers conflict until something sets it;
and Settings' LTC and Microphone rows, built and drawn, switched off by
TimecodeSettingsPage.readsLTC. First, on Adam's word and with his restart, the orange dot:
Apple's setting (support.apple.com/en-us/118449) allowed from Recovery and turned on, then
dot.sh again on both screens, and on an SDI output with the card connected. Results go into
Spec 12 §8 before any code. If the dot can't be hidden over the engine's windows, stop and
say so. Then: the LTC decoder as plain Swift with no import at all, its own target, so its
tests run on Linux too; Timecode Reader.app, which depends on nothing else in the
repository, asks first, opens one channel of the named input, sends each frame to the
engine's socket and ends when the connection closes; the timecode request, taken only from
the reader's own process id; a keeper on AppReopener's pattern that copies the reader out
of the bundle by its version, opens it once the audio outputs are open and again when it
ends; askTimecode wired to tccutil and the keeper; scripts/embed-engine.sh and both CIs
building, signing and checking it; readsLTC on. One test fails when the reader's code
changes and its version doesn't go up, another if Optic.app ever declares microphone
use. Stop for review with a Release build and an LTC player. Tests first (§11). Tests open
no audio device; anything that does runs only on his word, with BlackHole (muted on his
Mac: ask before unmuting it, and put it back). The first tests' code is in the main
checkout's untracked .build/timecode-scratch/: src/ltc.swift writes and reads LTC, e/ has
the reader that asks first, dot.sh and results.md. Nothing in engine/ or core/ runs
unattended.
```

If the restart has to wait, **Area 31, the timecode timeline**, then **Area 32, timecode out**,
can go first, each with a page of its own to be written before any code: ask for the spec in a
docs session, with Spec 12 §12, which keeps what Adam has said about both. Beside them, on his
word:

- **The local run's two new checks** (Decisions), a tooling session, already decided: a
  pretend small screen and a slow pass in `scripts/ci-local.sh`.
- **The screen sessions Areas 13, 17 and 18 owe** (Decisions): the last stage by hand and
  the system's accessibility audit, with Area 17's panels and Area 18's Forgot Passcode….
- **The real-file check** of the decoder fix (Housekeeping), with his own files.
- **The heavier show's soak again**, if he wants every line green: the two memory fixes have
  not run on the screens, and ScreenConnect should be off for it.
- **v1.5** waits for the pilot to be scheduled: each of its rows needs a spec first.
- **Spec 5 has no area of its own.** Its engine side landed with Area 9 (the edit path, the
  writer and changes on disk), Area 8 (the media edits and the defaults edits), Area 12
  (edit undo and redo, and the restores), Area 14 (the edits of the library's and the
  machine's objects), Area 17 (outputs, audio outputs, key bindings and the machine
  settings) and Area 18 (the lock's edit); Area 29 put every edit in the command browser.
