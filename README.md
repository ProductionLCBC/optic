# Project O

Project O is a presentation app for live church services, built for macOS. It handles lyrics, video and graphics and sends them to displays and DeckLink SDI outputs. A service runs from a playlist of cues.

We're building it at LCBC Church to run services at our campuses. Project O is a working name for now.

It's still in development. It hasn't been used in a service yet and there's no download. The first real test will be a Sunday at one of our campuses.

![The show window](docs/images/show-window.png)

The show window with the test library. The preview and thumbnails are black here because no engine was attached when this was rendered.

## How it works

The app is split in two. The playback engine runs as its own process and drives the outputs, and the operator app connects to it. If the app crashes, the outputs keep running and the engine reopens the app.

Everything goes through one set of commands. Keyboard shortcuts, cues, macros, OSC, the network API and the buttons in the app all send the same commands, and each one is logged along with where it came from. Most operators will never need to see them, but they're there for anyone who wants to type them.

Cues track the way they do on a lighting console. A cue only changes what it's told to change and everything else stays as it was, so a background video keeps playing while the lyrics change over it.

Content goes to numbered channels, like background, lyrics or a clock. Each output has its own stack that decides which channels it shows and in what order, so the same cue can look different in the room, on the stage display and on the broadcast feed. Each channel is rendered once on the GPU and then composited for each output.

Every output gets a frame on every refresh. If a new frame is late, the previous one is shown again, so an output never drops to black.

## What works today

- Output to displays and Blackmagic DeckLink SDI cards in 10-bit, including interlaced formats, with a preview and multiviewer in the app.
- Hardware video decoding, with audio routed to numbered outputs with gain control.
- Steady playback with several layers of video running at once. A 4K clip on an HD output is scaled down cleanly, so fine detail doesn't shimmer.
- Go and timed cues, Next and Last, and song sections with their own colors.
- A shared song library. Playlists can link to a song or keep their own local copy of it.
- Presets that control how text looks on each output, and a lyric editor where each break in the text becomes a cue.
- Live text for the time, date, countdown timers and popups. Captions can be sent in over OSC.
- Imported media is copied into the app's media pool and identified by a hash of its contents. You can set in and out points, pick a thumbnail frame, and choose what happens when a clip ends. It can loop, hold the last frame, or clear with a fade that's timed to finish as the clip does.
- Clips that wouldn't play right, like sideways or HDR phone video, are converted in the background as they're imported. A folder of songs can play as one item, with each song crossfading into the next.
- Videos and sound files can follow MIDI timecode, so they stay with a band that plays to a track. Each song has its own start time, and a file whose cue is fired late comes up at the right spot.
- Missing media is flagged in the app instead of breaking the show.
- Show mode has the cue grid, the live channels, the preview and keyboard control. Edit mode adds tracking lanes, an inspector, and editors for stacks, channels, presets, color grades, transitions and macros.
- A settings window, and an operator lock with its passcode stored in the Keychain.
- A command log that shows every command as it runs, and a command browser that builds any command from a form for use in macros and key bindings.
- There's no save button. Changes are saved as they happen, with snapshots at launch and every ten minutes, and edits can be undone. After a crash the engine picks up where it left off.
- OSC control, and a WebSocket API on the local network that requires a token.

## What's next

Everything planned for the first Sunday is built. What's left before then is more testing by hand, and fixing what it turns up.

More timecode comes next: following LTC, which arrives as an audio signal, then a timeline for firing cues at set times, and then sending timecode out.

After the first Sunday, the plan is to add NDI output, live camera and capture inputs, sharing the library between campuses, undo for live actions, a pre-flight check before each service, a scheduler, and export and import.

Further out are a slide designer, custom transitions and CCLI reporting.

## Building it

You'll need a Mac running macOS 15 or later with Xcode 16 or later. The Metal shaders need the full Xcode, not just the command-line tools.

```sh
scripts/bootstrap.sh    # checks the toolchain, builds, runs the tests
swift build
swift test
```

To build the app with the engine bundled inside it:

```sh
xcodebuild -project app/ProjectO.xcodeproj -scheme "Project O" -configuration Release -derivedDataPath .build/xcode build
```

Builds are signed ad hoc for now. SDI output needs Blackmagic's DeckLink SDK, which isn't included in the repo (see `vendor/README.md` for how to get it). Everything else builds and runs without it.

## Repository layout

```
app/        the operator app
engine/     the playback engine (Metal, VideoToolbox, Core Audio, DeckLink)
core/       the show model and commands, in plain Swift with no Apple frameworks
formats/    the file formats for the library and machine settings, with JSON Schemas
tools/      Python tools that will talk to the engine through its API
scripts/    setup, local CI and long-running test scripts
docs/       design specs, decisions, mockups and project status
tests/      tests, reference images, test media and public-domain hymns
vendor/     where the DeckLink SDK goes
```

CI also builds and tests the core on Linux to make sure no Apple frameworks creep into it.

`ARCHITECTURE.md` gives an overview of the design, and `docs/specs/` goes into detail on each part. `docs/STATUS.md` tracks where things are, and `CLAUDE.md` has the working rules for the project.

## Contributing

We're not taking contributions yet. Issues and pull requests are limited to collaborators for now.

## License

Copyright (c) 2026 LCBC Church. All rights reserved. The source is public to read; no license to use, copy, modify or distribute it is granted yet, beyond viewing and forking on GitHub under GitHub's Terms of Service. An open-source license will be chosen before contributions open.

The DeckLink SDK isn't part of this repository and is covered by Blackmagic Design's own terms.
