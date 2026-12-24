# Spec 12: Timecode

2026-12-23 · @Adam Granby · Status: accepted 2026-12-23, corrected the same day with Spec 13 (§5, audio sets) and from building Area 30 (§4, when `clocks.json` holds `timecode`; §5, the lead; §6, the rate in the `channels` event), and 2026-12-24 for the product's name, Optic (§1, §3), with Adam's answers in §13 · Builds on Spec 1 (§2 lists, §3 machine objects, §5 `clocks.json`, §6 media writes, §7 an item's defaults), Spec 2 (§2 to §6, §8), Spec 3 (§2 media instances, §4 media and transport, §5 firing), Spec 4 (§2 media time, §3 threads, §6 trims, seeking and end of media, §12 failures, §14 seams), Spec 5 (§3 addressing, §6 checks), Spec 7 (§3 playlist items), Spec 8 (§5 defaults), Spec 9 (§4 the last state), Spec 10 (§3, §5, §7, §8, §11) and Spec 11 (§4 the media inspector); written from Adam's answers of 2026-12-23 and the tests on his Mac that day (§3)

Area 30 builds it, all but reading LTC. That is Area 34, on Adam's answer of 2026-12-24: macOS's orange dot showed on both his screens (§8), and following and MTC needn't wait for it. Until Area 34 is built, MTC is the only input Settings offers. Areas 31 and 32, the timecode timeline and sending timecode, get their own pages before their own sessions; §12 keeps what Adam has already said about them.

## 1. Purpose and scope

A band plays to a track, and the track's timecode comes to Optic. A video or a sound file set to follow it is always at the spot that goes with the music: it starts with the song, comes up in the right place when its cue is fired late, moves when the band's track jumps, and does what the operator chose when the timecode stops. "For now I'd just like to have this per video tracking working" (Adam).

**In scope:** reading LTC from an audio input (Area 34) and MTC from a MIDI input; following timecode, set per file and changeable by a cue; where a song starts in timecode; the on and off switch, its command, OSC and topic; the readout, the strip, the inspector's rows and the Timecode page in Settings; what happens when any of it fails.

**Out of scope:** cues that fire at a time, the timeline, recording times and the internal clock (Area 31); sending timecode and `[Timecode]` (Area 32); Art-Net and SDI timecode; timecode running backward or off speed.

**Rules**

- Timecode never paces the screens. The engine reads it and never waits for it, so losing it can't cost an output a frame.
- A song never says LTC or MTC, or which input. Each Mac's settings do, so a song works at every campus.
- On a Mac with no timecode input, a file set to follow timecode plays as any other file does.

## 2. What timecode is to the engine

Spec 4 §14 had timecode arriving as a `MasterClock`, the thing that paces every frame of every output. A dropout would then stall the screens. It comes in through a seam of its own instead, `TimecodeSource`, which the engine only reads.

**A reading** is a label (`01:02:11:08`), its rate, whether it counts drop-frame, and the moment on this Mac's clock at which that label began. A source hands each reading over through a lock-free mailbox (Spec 4 §3). At each frame it builds, the control thread takes the newest one and works out **timecode now**: the reading, plus the time since it, plus the Mac's offset (§4). Because a reading carries its own moment, how long it took to arrive changes nothing.

**Labels and time.** A label is a count of frames, by the drop-frame rule where that is on. The distance between two labels is their difference in frames times the real length of a frame at the rate being read, so 29.97 timecode runs a file at its true speed. A distance is taken the short way round midnight.

**The rate is read, never set.** Seven kinds are told apart by how long a frame lasts and by the drop-frame flag: 23.976, 24, 25, 29.97 and 30 frames a second, the last two with or without drop-frame.

## 3. Reading it

### What the tests found

LTC is sound, so macOS treats reading it as using the microphone. Three small throwaway apps, signed as Optic is (ADR 0007) and starting their helper as the app starts `oengine`, ran on Adam's Mac (macOS 26.3) on 2026-12-23, with BlackHole 2ch as the cable.

| Asked | Found |
| --- | --- |
| Whose name does macOS ask under? | The app's, for a helper it starts |
| What asks? | Listening, and also **playing sound to any device that has inputs too**, by each of the four ways tried. Only a device without inputs doesn't ask |
| While the question waits | The call that asked waits, and so does every other app opening that device: a second app's sound output took 19.7 s, ending with the click, and 15 ms once it was answered |
| An app that doesn't declare microphone use, as Optic doesn't today | Is refused without a question. Its sound output works; its input gives silence and no error |
| After an update | macOS asks again: a rebuilt app counts as never asked |
| A reader app **inside** the app's bundle | Counts as the app outside it, whose declaration is the one read, so it can't ask for itself |
| A reader app **outside** the bundle | Asks under its own name. Rebuilt from the same source with the same Xcode it was the same build to macOS, and a fresh copy of it kept the permission. Once allowed, the running reader heard sound at once, though its own check still said "not asked" |
| How soon the engine hears the reader is open | After 30 s for a reader that never runs an app's event loop, though it was at work within the first |
| LTC through BlackHole | All seven kinds (§2) in 36 passages, forward over a minute, after a jump in mid-frame, and after dropouts of 0.3 and 1.5 s: 2,417 frames read, none wrong. The first or second frame of a passage was the first read |
| How late a frame is known | 5.6 ms after its sound in the middle case and 10.8 at most, at the device's usual 512 samples; 1.4 and 2.7 at 128. Its moment, from the device's own stamps, was right within 0.001 ms |
| The reader alone, on made signals | Right at −40 dBFS, upside down, with noise 12 dB under it, with its edges rounded, and at 44.1, 48 and 96 kHz. A tone and plain noise read as nothing |

**Tried in Area 30's first stage**, the same day, with a reader that asks before it opens the input:

| Question | What happened |
| --- | --- |
| Does another app's sound wait while the question stands? | No. Three questions stood for 12.2 s in all; an output opened on the same device each second took 14 ms at most |
| Does sound already playing on that device go on? | Yes. 3,704 buffers of 512 samples without a break, through the question, a yes and a no |
| After a no | The reader opened again is refused with no question. `tccutil reset Microphone` and its bundle id, which needs no password, brings the question back; it fails for an app macOS has never opened |
| How soon it reads | The input opened 74 to 82 ms after the yes, and the first frame was read about 60 ms later |
| The orange dot (§8) | It showed over the engine's windows on both screens |

Not tried: a real console's signal.

### The reader

**LTC is read by a small app of its own, `Timecode Reader.app`** (choice TC-1). It alone declares microphone use. If Optic declared it, macOS would ask on every Mac that plays through an audio interface with inputs, timecode or not, after every update, and that interface would stay silent until someone clicked.

- **Where it is.** Optic carries it in its bundle's `Resources`. The engine puts a copy at `~/Library/Application Support/Optic/Timecode Reader.app` when none is there or the one there has an older version number of its own, and opens that one. That number goes up only when the reader's own code changes, so an update of Optic that doesn't touch it leaves the copy, and its permission, alone.
- **When it runs.** While this Mac's input is LTC and timecode is on. At launch the engine opens it after its own audio outputs have opened (Spec 4 §12), so its question never holds up the room's sound. It has no window and no Dock icon, and runs an app's event loop, so macOS tells the engine at once that it is open.
- **How it reports.** It connects to the engine's local socket (Spec 10 §2) and sends each reading as a `timecode` request (§6), with the input's level and what macOS has allowed. It ends when that connection closes. If it ends by itself with its permission given, the engine opens it again after a second, then every five seconds.
- **What it opens.** The device the settings name, by its Core Audio UID, one channel of it, at the device's own sample rate and buffer size. It changes nothing on the device and never touches the system's default input.

**macOS's answer.** The reader asks with macOS's own request, waits for the answer, and opens the input only on a yes. In the first tests the wait came from opening the device while the question stood; asked in this order, nothing waited. On a no the reader ends, and the engine opens it again when the operator picks an input, presses Ask Again in Settings, or starts Optic. Until there is a yes the state is `notAllowed`, never a missing signal.

### LTC, and when it counts

- **Running.** Two frames in a row whose labels follow each other, at a standard rate within a fifth of a percent. 24 and 23.976, and 30 and 29.97, which differ by a thousandth, are told apart as soon as a few whole frames are in: on made signals, with noise too, the first was enough.
- **A jump.** A frame that doesn't follow the last one counts only when the next follows it, so one damaged frame moves nothing.
- **A dropout** of less than half a second is ridden through: timecode now goes on from the last reading.
- **Stopped.** Half a second with no good frame, the same label over and over, labels running backward, or a speed that isn't standard.

### MTC

The engine reads MTC itself, through CoreMIDI: the MIDI source the settings name, by its unique id. macOS doesn't ask before an app reads MIDI (Adam's Mac, macOS 26.3, 2026-12-24). The engine lists the MIDI sources of every Mac for Settings, and makes each call to CoreMIDI on a thread of its own, so one that doesn't answer holds up nothing else. A position takes eight quarter-frame messages, two frames of time, to arrive, and its label is the one that was current at the first of them; the reading says so. A position missing one of its eight, or with them out of order, as when a source winds back, says nothing. MIDI's messages come some milliseconds early or late, so a reading's moment is worked out from all eight, not from the first alone.

Each position is a reading two frames on from the last, so what LTC knows in two frames MTC knows in two positions, four frames; the rules above for running, jumps, dropouts and stopping are the same. A full-frame message says where timecode will start; the readout shows it, stopped, and nothing moves until it runs.

MTC's messages name four rates, 24, 25, 29.97 drop-frame and 30. A source at 23.976 names 24, and one at 29.97 without drop-frame names 30, so the length of its frames has to tell them apart, as in LTC. The two differ by a thousandth, and by less than MIDI's messages stray, so it takes as long as they stray: well under a second from a source that times its messages exactly, some seconds from others. Until then the rate is the one timecode last ran at, if its messages name that one too, or else the one they name (corrected 2026-12-24, building Area 30's last stage).

## 4. What is stored

Every field here is optional and written only when set, so no schema number changes (Spec 1 §8). A copy of the fixture library holding all of them was loaded and saved by `main`'s code of 2026-12-22, and came back unchanged. A station still on that build keeps the fields and plays the files as ordinary ones.

**On the file**, in its index entry's `defaults`, and **on a cue's write**, in its `content`, the same object:

```json
"timecode": { "follow": "song", "offsetMs": 12000, "stop": "runOn", "runOnMs": 5000 }
"timecode": { "follow": "at", "tc": "01:02:10:00", "stop": "freeze" }
"timecode": { "follow": "off" }
```

| Key | Means |
| --- | --- |
| `follow` | `song`: the file's In is at the song's start, plus `offsetMs` (0 or more, 0 when left out). `at`: its In is at `tc`. `off`: it doesn't follow |
| `stop` | When timecode stops: `freeze`; `runOn`, for `runOnMs` (500 to 3,600,000) and then freeze; or `play`, to its own end |

A write falls back to the item in two parts, each whole: what it follows (`follow` with its `offsetMs` or `tc`), and what it does on a stop (`stop` with `runOnMs`). With neither, a file doesn't follow; one that follows and names no `stop` plays on (choice TC-4). `follow` with `loop` in one write is refused. An item may hold both, and while it follows its Loop counts as Hold (choice TC-5).

**A song's start** is the first of these that is set:

1. The playlist item's `timecodeStart`: `{ "tc": "03:00:00:00" }`.
2. The list's own, `timeline.start`, in the key Spec 1 §2 reserved: `"timeline": { "start": { "tc": "01:00:00:00" } }`.
3. **Its slot**: the first song that uses timecode starts at this Mac's first hour, 1 unless its settings say another, the second at the hour after, and so on, hour 0 after 23 (choices TC-6 and TC-7). A song uses timecode when any of its cues writes a file that follows the song, whether or not its start is typed, so typing one start never moves the others.

A list fired from the library has no slot, and starts at the first hour unless it has a start of its own. A write that isn't a cue's, such as a drop from the pool, takes the live song's start, or the first hour with none.

Each start, and a file's `tc`, may hold the `rate` (`{num, den}`) and `drop` (true for drop-frame) that were being read when it was typed. When what comes in is another rate, the label still counts as typed, and the readout says so (§7). A label with a frame number the incoming rate doesn't have means that second's last frame.

**This Mac's input**, in `machine/clocks.json` beside its reserved `clocks`:

```json
{ "app": "0.1.0", "clocks": [], "kind": "clocks", "schema": 1,
  "timecode": { "input": { "kind": "ltc", "device": "BlackHole2ch_UID", "channel": 1 }, "offsetMs": 0, "firstHour": 1 } }
```

`input` is null for none, or `{"kind": "mtc", "device": "<the MIDI source's unique id>"}`. `channel` counts from 1, as an interface labels its inputs; an audio output's `channels` in `audio-outputs.json` count from 0 (Spec 1 §3). `timecode` is written once any of the three is set to something else than none, 0 and 1, and then with all three. `offsetMs`, −1000 to 1000, moves every following file ahead when positive: it is where an LED processor's delay goes, and the engine's own, a display showing each frame 50 ms after its tick (Spec 4 §10). `firstHour`, 0 to 23 and 1 when left out, is the hour of the first slot. It is this Mac's, so a campus whose tracks start at another hour sets it once.

`chase`, the tracked attribute Spec 3 §2 reserves, stays reserved: following belongs to the file, as its trim and end action do.

## 5. Following

**Set to follow** is settled when the write lands: its setting, or the item's, says what to follow, and this Mac has a timecode input. Its start is worked out then too, from the item and list of the cue being fired, or the live ones for a write no cue makes, so no edit moves what is live.

**The spot** is timecode now less the start, from the file's In. A spot at or past the file's Out, or past the point where its Clear starts (Spec 4 §6), counts as past the end.

**A file set to follow is in one of these states**, which the strip shows:

| State | What it means | On air |
| --- | --- | --- |
| Waiting | The spot is before In, or there has been no reading since its cue was fired | Its first frame, silent (choice TC-2) |
| Following | Timecode runs and the spot is inside the file | The file at its spot |
| At its end | The spot is past the end, and the file holds | Its last frame, silent |
| Running on | It was following and timecode stopped, and it is set to run on or keep playing; or Play was pressed with no timecode running | The file, playing by itself |
| Frozen | It was following and timecode stopped, and it is set to freeze, or its time to run on is over | The picture it had, silent |
| Let go | The operator paused, stopped or moved it | What they asked for |
| Off | Timecode is switched off | The file, playing by itself or held as it was |

**When its cue fires**

- *The spot is inside the file.* A reader opens a little ahead of the spot, and the write's transition starts on the frame timecode gets there. Until then the channel keeps what it showed, for a cut as for any transition: never the file's poster, which is the wrong picture. The lead is 500 ms; a reader that misses it is opened again with twice the lead, up to two seconds. After a miss at two seconds, or if timecode stops, jumps out of the file or is switched off first, the transition starts on the first frame decoded, and the file takes the state that then fits. Area 30 set these two numbers by how long readers take (2026-12-23): of 228 opened all through Adam's own clips while each played, picture and sound, his HEVC, ProRes and 4K H.264 were ready within 183 ms, and the 1080p H.264 that most of them are, whose keyframes stand far apart, within 509.
- *The spot is before In, or timecode isn't running.* The write goes with its transition to the first frame, and waits.
- *The spot is past the end.* With Hold, the write goes with its transition to the last frame. With Clear, the channel goes from what it showed to clear, with the clear's transition.

**When the first reading comes, or timecode reaches the start,** a waiting file starts. LTC counts from its second frame, so a track that begins right on the song's start is already a few frames in. Up to half a second in, the file starts at once, its clock at the spot, and its reader, already at In, catches up. Further in, it keeps its first frame until a reader at the spot is ready, then cuts to it.

**While it follows** it plays on its own clock, with its sound as Spec 4 §11 has it, and is compared with its spot at each frame. When it is more than two frames of the timecode off for three readings running, it is moved: a second reader opens ahead of the spot, the file plays on, and the cut comes on the frame timecode gets there, the sound ramped as a seek's is. That one rule covers a jump, slow drift, and a return after a stop. A jump to before In puts the file back to waiting. One to past the end puts it at its end, or starts its Clear.

**When timecode stops** (§3, after the half second), a file that was following does what it is set to do; no other changes. A waiting one waits. Freeze holds the picture where it is and doesn't step back to the last label. Run On counts from the last reading. **When it runs again**, a file that is frozen or running on follows again, and is moved only if it is off by the rule above.

**The end.** A file at its end stays there when timecode stops, and goes back to its spot if timecode does. Once a Clear has started, the channel is empty, and a jump back doesn't bring the file back; its cue does.

**Pause, Stop and seek** let the file go (choice TC-3), from any state. It pauses, stops, or goes where it was sent and plays on from there unless it was paused or stopped. Timecode no longer moves it.

**Play** takes the file back. With timecode running, it goes to its spot and follows, or waits. With none running, it plays by itself from where it is, from In if it was stopped, until timecode runs: the way to go on when the band's timecode has died. On a file running on for a set time, it drops the limit.

**The switch.** Timecode is on at launch when this Mac has an input, so a Sunday needs no click for it. Switched off, files that play go on by themselves, those waiting or frozen stay as they are until Play (choice TC-8), and a cue fired meanwhile plays its file from In at once. Switched on again, each goes on as it is until a reading comes, however long that takes, and then goes to its spot; those let go by hand stay let go.

**The input changed.** A file already on air isn't set to follow by an input picked later. Removing the input acts as switching off. Picking another counts as a stop until it reads.

**A relaunch.** Beside each channel's playhead the last state keeps the file's state here and the time it had left to run on (Spec 9 §4). A file that was following or running on plays from its kept playhead; one that was following has ten seconds, not half of one, before the missing reading counts as a stop. Every other comes back as it was, silent and held if it was. The switch comes back as it was too.

**Firing with `state`** (Spec 3 §5) leaves a file that is already playing in its state, let go included.

**Stills, text, audio sets and missing files** don't follow. A sound file does, as a video does. A channel's lock doesn't stop a file on it from following: moving isn't a write. An outgoing file, under a transition, is no longer moved. Thumbnails and offset boxes draw the file as they do any other.

## 6. Commands, feedback and the log

**The switch** is a command, so a key, OSC, a macro or a cue can send it:

| Text | Object | Effect | Lock | Undo |
| --- | --- | --- | --- | --- |
| `timecode follow on`, `off`, `toggle` | `timecode.follow` `{state}` | Files that follow timecode follow it, or play by themselves (Spec 12 §5); `noop` on a Mac with no timecode input | passes | none |

**A media write** gains a clause after its end action, printed there:

```
timecode song [offset DURATION] | timecode at TIMECODE [rate RATE] | timecode off
onstop freeze | onstop runon DURATION | onstop play
```

`channel 1 write media sha256:9f2c... end hold timecode song offset 0:12 onstop runon 0:05`. The two parts stand alone, as they fall back alone (§4). RATE is one of `23.976`, `24`, `25`, `29.97`, `29.97df`, `30` and `30df`, and stands for the object's `rate` and `drop`.

**Edits** (Spec 5): `edit media sha256:… defaults.timecode {…}`, `edit list 42 timeline.start {…}`, `edit playlist P item I timecodeStart {…}`, `edit clocks timecode.input {…}` `edit clocks timecode.offsetMs 50` and `edit clocks timecode.firstHour 2`. `null` clears each but the last two.

**OSC.** `/o/timecode/follow` `s:"on"`. Feedback: `/o/timecode/state` `s` on change, and `/o/timecode/position` `s:"01:02:11:08"` once a second while it runs, to clients that subscribe to it. A file waiting, frozen or at its end reports `held` at `/o/channel/N/state`.

**The `timecode` topic**, on subscribe, on change, and once a second while timecode runs; the app counts between:

```json
{ "type": "event", "topic": "timecode", "on": true, "state": "running",
  "input": { "kind": "ltc", "device": "BlackHole2ch_UID", "channel": 1 }, "offsetMs": 0,
  "tc": "01:02:11:08", "rate": { "num": 30000, "den": 1001 }, "drop": true, "levelDb": -12.5, "seq": 4822 }
```

`tc`, the readout and `/o/timecode/position` give the label as read; the offset moves files only. `state` is `noInput`, `absent` (the device isn't there), `notAllowed`, `silent` (nothing that reads as timecode since the input opened), `stopped` or `running`. A stopped one keeps its last `tc`.

**The `channels` event** of a file that follows gains `timecode`: `state` (`waiting`, `following`, `ended`, `runningOn`, `frozen`, `letGo` or `off`), `startTc`, with the `rate` and `drop` it was typed at when it holds them, so the readout can say they aren't the ones coming in (§7), and `leftMs` while it runs on for a set time. A file fired late is in the event at once, but its `transition` goes out when it comes up (§5), so the strip's bar runs with the picture.

**The `timecode` request** carries the reader's readings, on the local socket only: `tc`, `rate`, `drop`, `hostNs`, `levelDb` and `access`. It carries readings, not a command, and is answered only when refused: `localOnly` on the LAN, and `badValue` from any connection but the reader's, which the engine knows by its process id.

**The log.** The switch is logged as any command is. A file moved by timecode isn't a command and isn't in the command log; the engine log has a line when timecode starts, stops, jumps or changes rate, and when a file is moved, with how far.

## 7. The app

Drawn as mockups at Area 30's look stop and approved there (2026-12-24, `docs/mockups/timecode.mockup.html`); corrected the same day where drawing them showed a better place. Indicators say what is so, and nothing more.

- **The top bar** has the readout while this Mac has an input, in its center; in edit mode, where the page picker is there, to the picker's right. It is one control, as edit mode's Live is: a dot, lit while timecode runs, and words, and a click sends `timecode follow toggle` (but for "Microphone not allowed"). It reads `01:02:11:08` in tabular digits while it runs, the last label dim with "Stopped", "No timecode", "Timecode off", "Timecode input lost", or "Microphone not allowed", which opens the Settings page. It is red when a live file wants timecode that isn't running, and amber when a live song's start was typed at another rate, whose tooltip names both.
- **The media inspector** (Spec 11 §4) gets two rows after At the end, in Defaults… and in the content popover. **Timecode** (which VoiceOver calls Follow Timecode): Off, With the Song and the offset, or At a Timecode and the label. **When it stops**: Freeze, Run On and how long, or Keep Playing, disabled while the file doesn't follow. In the popover each starts with Item's Default. While it follows, At the end's Loop is disabled, saying "A file that follows timecode doesn't loop".
- **A song's start** is set in Timecode Start…, in a playlist item's menu and in a list's menu in the Library: a field whose placeholder is what it would be otherwise ("Hour 2, by its place", or "05:00:00:00, the song's own"), and Clear. A playlist item whose song uses timecode shows its start, dim, at its row's right.
- **The strip's cell** says "Following", "Waiting", "At its end", "Running on", with the time it has left when it has one, "No timecode" for a frozen one, "Let go", or "Timecode off", where the time left stands. It shows Play while a file waits, is frozen, is at its end or is let go, else Pause. On the Transport tab the scrubber, Start, Back and Ahead are disabled while a file is waiting or following, and work in every other state. A file running on for a set time has Keep Playing there, words at the title's right beside its state, which sends `play`; a long file name gives way to them.
- **Settings ▸ Timecode**, after Audio outputs: the input (None, LTC with a device and a channel, or MTC with a MIDI source); the signal as it is now, with its rate and, for LTC, its level; the offset; the first song's hour; and macOS's permission, with Ask Again and a button to its page in System Settings. The rows keep their places: with MTC there is no level, and Microphone says "Not needed for MTC"; with None all but the first song's hour are disabled. Changing the input while a file follows asks first. Until Area 34 is built, LTC is disabled, saying "LTC comes in a later version", None shows the MIDI source's row, and the row for macOS's permission isn't there; an input of LTC that a command or a file has set says the same words under it, and counts as one whose device isn't there.
- **The command browser** (Spec 11 §4) gets the switch, the write's two clauses and the edits, each with its form.

## 8. When something fails

| What | What happens |
| --- | --- |
| Timecode stops, or its cable is pulled | Each file that was following does what it is set to do on a stop. No output misses a frame |
| The input's device goes away | As a stop, with `absent` and "Timecode input lost". The reader opens it again when it returns |
| macOS hasn't allowed listening | `notAllowed`: files wait on their first frame, and Play plays one by hand |
| The reader ends or can't start | As a stop until it is back; the `errors` badge if it isn't within ten seconds (Spec 10 §3), but not for a question unanswered or a no |
| Sound that isn't timecode | `silent`, however loud |
| A damaged frame, a click, a burst of noise | Ridden through, as a dropout is |
| Timecode jumps over and over | Each jump that lasts three readings is one move; a new one replaces the one under way |
| The disk is slow when a file must move | The file plays on until the new spot is ready, and the lead grows (§5) |
| A start is typed in a rate that isn't the one read | The label counts as typed; the readout turns amber |

**The orange dot.** While any app listens to an audio input, macOS shows an orange dot, on other screens as well as the main one. Apple's page gives a setting, allowed once from macOS Recovery, that hides it "on a secondary external display while you're viewing an app in full screen", never on the main display ([Apple, 118449](https://support.apple.com/en-us/118449)). It says nothing about windows such as the engine's, which cover a screen without being in macOS's full screen. So a Mac that reads LTC and feeds a projector or a wall by HDMI or DisplayPort may show the room a dot. On 2026-12-23, with the setting off, it showed at the top right of both Adam's screens, over the engine's windows. SDI outputs aren't macOS screens, so nothing of macOS's is drawn on them, and a Mac that reads MTC listens to no audio input. Area 34 starts by looking with the setting on, which needs a restart into Recovery, and on an SDI output. If the dot can't be hidden over the engine's windows, it stops and says so.

## 9. What Areas 30 and 34 build

Area 30, in four stages, stopping for review after the second and the third:

1. **The ground.** Labels, rates and distances; the seam with a scripted source; the rule for what counts; the topic, the switch, the settings edits. First, on Adam's word: the reader asking before it opens the input, a sound output on the same device meanwhile, and the orange dot on both screens.
2. **Files that follow**, in `core/` and the engine: the fields, the start, §5.
3. **The app**, from approved mockups.
4. **MTC.**

**Area 34, LTC in:** the orange dot first (§8), then the LTC decoder, the reader, its copy and its restarts (§3), the `timecode` request (§6), what answers `askTimecode` (Spec 10 §3), and Settings' LTC and permission rows, already drawn and built, switched on.

New on `main` with Area 30: the `TimecodeSource` seam and the engine's use of CoreMIDI. With Area 34: the `Timecode Reader` target, with the LTC decoder as plain Swift that imports no Apple framework, so its tests run anywhere, and a step that puts the reader in the bundle, signed as the engine is. No dependency is added.

It builds on `EndAction` and `MediaDefaults` for a setting a cue can override, `ControlLoop`'s own groups for something landing on an exact frame, its seek for a second reader beside the one playing, and `HALOutputDevice` as the model for the input.

## 10. Corrections to Specs 1–11 and other documents

Applied 2026-12-23, when this spec was accepted. The UX spec stays as written; this page departs from it where it has the list name LTC, MTC or Art-Net, following as an attribute of the channel, and the clock owning a channel's transport. Corrections given in words here are written out in the specs.

**Spec 1**

- §2, List. "`cues` (ordered array), `timeline` (*reserved*)." becomes "`cues` (ordered array), `timeline` (null, or `{start}`, the song's own start in timecode, Spec 12 §4; its other keys *reserved*)."
- §3, Playlist. After "pointing at a local copy in the machine root (Spec 7 §3)." add "A linked or local item may carry `timecodeStart`, where its song starts in timecode here (Spec 12 §4)."
- §3. After the Input paragraph, a new one: "**Timecode input**, in `clocks.json`: `timecode` `{input, offsetMs, firstHour}`, the audio channel or MIDI source this Mac reads timecode from, its offset and the hour of the first slot (Spec 12 §4). `clocks` stays *reserved*."
- §5, JSON rules. "are written only when set (Spec 7 §2), so a list" becomes "are written only when set (Spec 7 §2), as Spec 12 §4's timecode fields are, so a list"
- §6, content kinds. "`syncOffsetMs` override; `end` is an end action" becomes "`syncOffsetMs` override, `timecode`; `timecode` is how it follows timecode, Spec 12 §4; `end` is an end action"
- §7, `defaults`. "`loop` wins over it; Spec 8 §5; added 2026-12-08 for Area 27)" becomes "`loop` wins over it; Spec 8 §5; added 2026-12-08 for Area 27), `timecode` (how the file follows timecode, the same object a media write's is; Spec 12 §4)"

**Spec 2**

- §1, Out of scope. "timeline and timecode commands (v2)" becomes "timeline commands and sending timecode (Spec 12 §12)"
- §2, the grammar. "| history | playlist | list | item | system | edit | media" becomes "| history | playlist | list | item | system | edit | media | timecode"
- §2, Content expressions. "[offset DURATION]] [gain DECIBELS] [sync MS]`" becomes "[offset DURATION]] [timecode song [offset DURATION] | timecode at TIMECODE [rate RATE] | timecode off] [onstop freeze | onstop runon DURATION | onstop play] [gain DECIBELS] [sync MS]` (the timecode clauses Spec 12 §6)"
- §3, Macros, history and system. After the `system preflight` row, Spec 12 §6's row for `timecode follow`.
- §5, `timeline`. "| `timeline` | v2; same rules as `cue` |" becomes "| `timeline` | Area 31 (Spec 12 §12); same rules as `cue` |"
- §6. The addresses gain `timecode follow on`, and the feedback table Spec 12 §6's two addresses.
- §8, Validate. "each refused `badValue` otherwise (added 2026-12-08 for Area 27);" becomes "each refused `badValue` otherwise (added 2026-12-08 for Area 27); a media write that follows timecode doesn't say `loop`, and its timecode is as Spec 12 §4 has it, `badValue` otherwise;"

**Spec 3**

- §2, ShowState. "and `popups` (slot text, because popup writes change rendered text)." becomes "`popups` (slot text, because popup writes change rendered text), and `timecode` (`{on}`, whether files follow it, Spec 12 §5; an older state without it reads as on)."
- §2, Content instances. The `media` row gains `timecode`: none, or the start worked out as the write landed (a label, its rate and `drop`), an offset, the stop setting, and `released`, true while the operator has let it go. Optional, so an older state reads.
- §4, Media. A paragraph after it: "**Timecode** (Spec 12 §4 and §5). On a machine with a timecode input the instance takes the expression's `timecode`, each of its two parts falling back to the item's, and its start is worked out as the write lands: from the item and list of the cue being fired, which the pointer doesn't name until the cue's commands have run (§5), or from the pointer's for a write no cue makes. An instance set to follow never has `endBehavior` `loop`: a Loop is Hold."
- §4, Transport. "These are `noop` on non-media content;" becomes "On an instance set to follow timecode, `pause`, `stop` and `seek` also set `released`; `play` clears it and is `applied` even when the instance was playing; and `end loop` is a `noop` (Spec 12 §5). These are `noop` on non-media content;"
- §4, Transport. "`play` after `pause` resumes from the engine's playhead;" becomes "`play` after `pause` resumes from the engine's playhead, or, on an instance set to follow timecode while it runs, goes to its spot (Spec 12 §5);"
- §5, Triggers. "| Timecode | nothing in v1 | v2 |" becomes "| Timecode | nothing yet | Area 31 (Spec 12 §12) |"
- §5, Triggers. "ignores Time and advance-after aimed at it (v2)." becomes "ignores Time and advance-after aimed at it."
- §5, Firing with `state`. "keeps playing it and takes the end action and settings that state has for it" becomes "keeps playing it and takes the end action and settings, and the timecode setting, that state has for it"
- §6, Commands. "`section`, `playlist`) and `disarm`, and `macro`" becomes "`section`, `playlist`), `disarm` and `timecode follow`, and `macro`"
- §7. "**Timecode seek** (v2)." becomes "**Timecode seek** (Area 31, Spec 12 §12)."
- §9. The rows Spec 12 §11 lists.

**Spec 4**

- §1, Out of scope. "timeline and chase (v2)." becomes "timelines (Spec 12 §12)."
- §2, Media time. "Instances without audio run a media clock derived from the tick so they stay deterministic." becomes "Instances without audio run a media clock derived from the tick so they stay deterministic. A file that follows timecode keeps these clocks and is moved when it is off its spot (Spec 12 §5); timecode is never the tick."
- §3. The table gains a row for MTC: CoreMIDI's own thread, reading MIDI timecode, handing readings over through a mailbox the control thread reads. LTC is read outside the process.
- §6, Trims and the first frame. "Until then a cut shows the item's poster frame from the tick it lands;" becomes "Until then a cut shows the item's poster frame from the tick it lands, unless the file comes up at timecode's spot, when it holds what the channel showed (Spec 12 §5);"
- §6, Seeking. "`play` after `stop` is a seek to the in-point: the reader" becomes "`play` after `stop` is a seek to the in-point, or to timecode's spot for a file set to follow it while it runs (Spec 12 §5): the reader"
- §6. After Seeking: "**Following timecode** is Spec 12 §5's: a move opens its reader as a seek does, a little ahead of the spot, and the instance plays on until the cut."
- §12. Spec 12 §8's rows for a stop, the input's device and the reader.
- §14. "| `MasterClock` | DeckLink hardware clock, CADisplayLink | LTC, MTC and Art-Net timecode as clocks (v2) |" becomes "| `MasterClock` | DeckLink hardware clock, CADisplayLink | Another hardware clock |", and after it a row for `TimecodeSource`: LTC through the reader and MTC now, Art-Net, SDI timecode and the internal clock later.
- §16, Forward hooks. "`MasterClock` for timecode;" becomes "`TimecodeSource` for other timecode;"

**Spec 5**

- §3, Single documents. "`keys` for the key bindings, and `library` for `library.json`" becomes "`keys` for the key bindings, `clocks` for this Mac's timecode input, offset and first hour (Spec 12 §4), and `library` for `library.json`"
- §6, step 4. The timecode settings, starts, input, offset and first hour are checked as Spec 12 §4 has them. The input's device needn't be there: it may come back. The rest of a list's `timeline` stays `notInV1`.

**Spec 6**

- §1, Out of scope. "`[Timecode]` (v2);" becomes "`[Timecode]` (Area 32, Spec 12 §12);"
- §5. "`[Timecode]` is v2." becomes "`[Timecode]` is Area 32's (Spec 12 §12)."

**Spec 7**

- §1, Out of scope. "Timecode triggers and timelines (v2);" becomes "Timecode triggers and timelines (Area 31, Spec 12 §12);"
- §2, List edits, Metadata. "`title`, `author`, `copyright`, `ccli` and `trackThrough` are set like any field." becomes "`title`, `author`, `copyright`, `ccli`, `trackThrough` and `timeline.start` (Spec 12 §4) are set like any field."
- §3, Playlist edits. The table gains `edit playlist P item I timecodeStart {"tc": "03:00:00:00"}`, where the song starts in timecode here, `null` clearing it (Spec 12 §4). `duplicate` and `archive` copy it, as they do every field of an item.

**Spec 8**

- §5, Defaults. `defaults.timecode` is checked as Spec 12 §4 has it, `badValue` otherwise. It is written only when set; on a still it is kept and does nothing; and an item that has one counts as set up when `media replace` decides whose defaults the new item keeps (§6).

**Spec 9**

- §2, Engine log lines. The `log` lines include timecode's (Spec 12 §6).
- §4, Written. "`playheads` gives, by channel, where its timed media stood" becomes "`timecode` gives, by channel, the state Spec 12 §5 has a file set to follow in and any time it has left to run on; `playheads` gives, by channel, where its timed media stood"
- §4, What comes back. "and the transport is as it was." becomes "and the transport is as it was. A file set to follow timecode comes back as Spec 12 §5's A relaunch says."

**Spec 10**

- §1, Out of scope. "the Timeline tab (v2);" becomes "the Timeline tab (Area 31, Spec 12 §12);"
- §2, Where the roots are. "Everything else lives in the roots." becomes "Everything else lives in the roots, but the copy of the timecode reader the engine opens (Spec 12 §3)."
- §2, The engine as a process. The timecode reader is the engine's to open and end; the app does neither.
- §3. The topics gain `timecode`; the `channels` event its `timecode`; the `state` query the `timecode` event; the `catalog` the `clocks` document; the `devices` query audio input devices (UID, name, channel count) and MIDI sources (unique id, name); and the requests `timecode` (Spec 12 §6).
- §3, Requests. "and only the app can send them, the one exception to ADR 0002's rule" becomes "and only the app can send them, but for `timecode`, the reader's readings (Spec 12 §6), the one exception to ADR 0002's rule"
- §5. A linked item's menu and a list's menu gain Timecode Start… (Spec 12 §7).
- §6. "The Timeline tab is v2, so in v1 the panel has no tabs" becomes "The Timeline tab is Area 31's (Spec 12 §12), so for now the panel has no tabs"
- §6. "Timecode triggers are v2." becomes "Timecode triggers are Area 31's (Spec 12 §12)."
- §7. The strip's words and buttons, and the Transport tab, for a file set to follow (Spec 12 §7).
- §8. "The timecode readout is v2." becomes "The center also holds the timecode readout and its switch while this Mac has a timecode input (Spec 12 §7)."
- §11. "There is no Inputs page until live inputs (v1.5) and no Clock sources page until timecode (v2)." becomes "There is no Inputs page until live inputs (v1.5)." The table gains the Timecode page (Spec 12 §7).
- §15. "and the timeline (v2) get their words with them." becomes "and the timeline (Area 31) get their words with them."
- §11, Tracking. "Chase waits for timecode (v2)" becomes "Chase is reserved (Spec 12 §4)", and in what v1 doesn't edit "`tracking.chase` (timecode, v2)" becomes "`tracking.chase` (reserved, Spec 12 §4)"

**Spec 11**

- §1, Out of scope. "timelines, Timecode triggers and chase (v2)" becomes "timelines and Timecode triggers (Spec 12 §12), chase (reserved)"
- §4, the media inspector. After At the end, Follow Timecode and When it stops (Spec 12 §7).
- §4, the Trigger column. "Timecode shows, disabled, as v2." becomes "Timecode shows, disabled, until Area 31 (Spec 12 §12)."

**ARCHITECTURE.md**

- The seams. "`MasterClock` (LTC, MTC, Art-Net), `Encoder` (NDI formats)." becomes "`MasterClock` (another hardware clock), `TimecodeSource` (Art-Net, SDI timecode), `Encoder` (NDI formats)."
- Processes and modules gain the reader: an app of its own that listens for LTC, so that only it asks macOS for the microphone (Spec 12 §3).

**Other documents**

- `docs/decisions/` gains ADR 0009, "Timecode is read by an app of its own".
- `docs/specs/README.md` gains this page's row, and "slide designer, timelines) wait until the pilot is scheduled" loses the timelines.
- `docs/build-order.md` gains Areas 30 to 32 ahead of v1.5, and v2's "timelines and clocks (LTC, MTC, Art-Net, chase, playlist timeline)" becomes "Art-Net timecode and the playlist timeline". `README.md`'s "timelines and timecode (LTC, MTC, Art-Net)" follows it.
- With Area 30's code: `formats/schemas/`, and the editor's words for `timeline` and `chase`.

Everything else the docs say of timecode stands: a label's text form (Spec 1 §5, Spec 2 §2 and §4), the `timecode` trigger and `timeline` source as reserved (Spec 1 §2, Spec 3 §8), and how J and L cuts are timed (Spec 2 §8).

## 11. Tests this spec implies

Written before the code. No test opens an audio or MIDI device but those marked; the rest use made signals and a scripted `TimecodeSource`.

- **Reading LTC.** Every rate, with and without drop-frame, at 44.1, 48 and 96 kHz: each frame's label and moment, over a minute's and an hour's edge and midnight; upside down; at −40 dBFS; with noise, rounded edges and a constant offset. A jump in mid-frame, a damaged frame, dropouts on each side of half a second, the same label repeated, labels running backward, a speed 1% off. A tone, speech and noise read as nothing. The decoder allocates nothing once running.
- **Reading MTC.** Each rate through a virtual MIDI source, the two frames made up, a full-frame message, a jump, a stop.
- **Labels.** Distances between labels at every rate, drop-frame ones against a table, the short way round midnight, and a frame number the rate doesn't have.
- **The format.** §4's objects round-trip; none is written when unset; each part of a write falls back by itself; text and object forms, `parse(print(x)) == x`; each bad value refused with its code; `loop` with `follow` refused.
- **The projection**, as new rows in Spec 3 §9: a start from the item, the list and the slot; the first cue of a second song, and of the first, taking its own song's; slots from another first hour, past 23, over headers, a missing list, a song that uses no timecode and one whose start is typed; a list fired from the library; an edit after the fire moving nothing; no timecode input on the machine; an item's Loop as Hold; `pause`, `stop` and `seek` letting go and `play` taking back; the switch; `state`.
- **Following**, in the headless engine with sources that take ticks to be ready. Each state of §5's table under each event: a cue fired, timecode starting, stopping, jumping forward, back, before the start and past the end, Pause, Stop, Play, a seek, the switch each way, the input removed, the end with Hold and with Clear. A file waits and starts on the right frame, from a track that begins on its start and from one already well in; comes up mid-song on the right frame, with a cut and with a dissolve, never through its poster; is moved after slow drift and not by two frames' difference; stays waiting when timecode stops before the song. A reader late once, and late every time. Two channels at once. A clip with sound against the audio clock. A timecode of each rate against files of each rate stays within two frames for an hour.
- **Never a frame.** Over each of those, and with the source stopped, gone, or sending junk, every output presents every tick.
- **The reader process.** The copy made, kept and replaced by version; opened after the outputs; ended with the engine; opened again when it dies; a question unanswered or refused reported as `notAllowed`, and the reader not opened over and over; a `timecode` request from the LAN or another client refused.
- **A relaunch** from each state, a waiting and a paused file among them, which come back silent; the ten seconds.
- **The app.** Each readout, strip and inspector state, in the long pseudolanguage too; the slot's placeholder; the browser's forms against the engine's editor; VoiceOver's words.
- **On this Mac, on Adam's word** (marked): LTC through BlackHole into the reader, and a real video with sound followed through a jump, a stop and a return, beside a file that doesn't follow.

## 12. Areas 31 and 32, kept for their own pages

What Adam said on 2026-12-23. He had also ticked the internal clock, sending and `[Timecode]` for the first version, then narrowed it to following per video; he confirmed they wait for these (choice TC-9).

**31, the timecode timeline.** A timeline in edit mode with cue triggers spaced along it: cues that fire when timecode reaches their time. Pressing Next while it runs carries on from the next timed cue. Times are typed, grabbed from the timecode running now, or recorded in a run, then moved on the timeline. A cue landed on after a jump keeps its own transition, and only the live list listens. The internal clock, for rehearsing with no timecode, comes with it. The list's `timeline`, the cue's `timecode` trigger and the `timeline` source are reserved for it (Spec 1 §2, Spec 2 §5).

**32, timecode out.** Sending LTC and MTC, and `[Timecode]` on a stage screen.

## 13. Resolved choices

These are the places where Adam's answers and Specs 1–11 left room and the draft chose.

**Answered 2026-12-23.** Every choice takes the draft's answer ("Draft") but TC-7, where he took the alternative, and the page above reads accordingly. TC-1 comes from the tests (§3): he had asked only for LTC over an audio input. One independent review shaped the draft before he answered: it settled which song's start a song's first cue takes, and what every state does under every event (§5).

| # | Choice | Draft said | Alternative | Answer |
| --- | --- | --- | --- | --- |
| TC-1 | Where LTC is read, after what the tests found (§3) | In a small reader app of its own, so only a Mac that reads LTC is ever asked, and an update rarely asks again | In the engine. One process fewer; but every Mac that plays through an interface with inputs is asked after every update, and that interface is silent until someone clicks Allow | Draft |
| TC-2 | What shows while a file waits | Its first frame, held | What the channel had before, until the file starts | Draft |
| TC-3 | Pause or Stop on a file that follows | Lets go of timecode; Play takes it back | Disabled while it follows | Draft |
| TC-4 | A newly set file, when timecode stops. Adam kept "when timecode stops the picture stays" | Keep Playing: the video goes on to its own end | Freeze: the picture stays where it is. Or Run On, for ten seconds, then freeze | Draft |
| TC-5 | A file that loops | Loop isn't offered while it follows | It wraps around: past its Out, the spot counts on from In | Draft |
| TC-6 | What counts as a slot | Only songs that use timecode, so adding an announcement moves nothing | Every list in the playlist, so a song's hour is its place in the set | Draft |
| TC-7 | The first slot | Hour 1 | Set for each Mac | Set for each Mac |
| TC-8 | Switching timecode off while a file waits or is frozen | It stays as it is until Play | It starts, or goes on, at once | Draft |
| TC-9 | What waits for later areas | The internal clock (Area 31), sending timecode and `[Timecode]` (Area 32) | Any of them in Area 30 | Draft |
