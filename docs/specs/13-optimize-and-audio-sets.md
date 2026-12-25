# Spec 13: Optimize on import, and audio sets

2026-12-23 · @Adam Granby · Status: accepted 2026-12-23, with Adam's answers in §13; corrected the same day on his word from the media fixes (§5, where a sound ends), and on his answers to Area 33's plan (§5, the original dropped again after its converted item was deleted; §7, where Optimize puts the new file; §8, Go Live after Use the Original; §9, a mixed folder, `songStarts`, `of`, and a set with no songs; §12, beside Area 30), and 2026-12-24 for the product's name, Optic (§6, §8) · Builds on Spec 1 (§3 machine settings, §4 identity, §6 media writes, §7 the media index), Spec 2 (§2 to §4, §6, §8), Spec 3 (§2 and §4 media instances and transport), Spec 4 (§6 sources, seeking and end of media, §7 color, §11 audio, §12 failures), Spec 5 (§3, §4, §6 edits), Spec 8 (§2 to §7, import, the walk, replace), Spec 9 (§4 the last state, §6 restores), Spec 10 (§3, §6, §7, §11) and Spec 11 (§2, §4); written from Adam's answers of 2026-12-23 and the tests on his Mac that day (§3)

Area 33 builds it.

## 1. Purpose and scope

**Optimize on import.** A phone clip dropped on the pool today comes in as it is, and plays sideways or with flat, gray colors, because the engine reads neither a file's rotation nor its color. A file macOS can read but the engine doesn't take is refused. With this area the engine converts such a file as it comes in, so what reaches a cue plays right. A file that already plays right is copied in as today and is ready at once.

**Audio sets.** A folder of songs becomes one item in the pool. It plays them in order, each crossing into the next, for as long as the room needs music.

**In scope:** what is converted, and how it is checked, converted, kept and undone; converting an item already in the pool, by hand; the `optimizeOnImport` setting; audio sets, their crossfades, `skip` and `back`; what the pool, the strip, the Transport tab and Settings show of both; and the corrections this makes to Specs 1 to 12 (§11).

**Out of scope:** matching loudness, a v1.5 row of its own on Adam's answer; Hap; a set that follows timecode (Spec 12), that shuffles, or that is made of videos; WebM, MKV and WMV, which macOS can't open without a new dependency.

**Rules**

- A file that plays right is never converted unless someone asks.
- Nothing about converting reaches the render thread, and nothing it does may cost a frame. It gives way to the show (§6).
- A new file goes into the library only when it is complete and has passed its check (§5). Until then it is in the staging folder, outside both roots.
- A converted file has the original's frames at the original's times. In, Out, the thumbnail frame and an end action's offset mean the same in both.

## 2. What is converted

When the engine opens a file to find its kind (Spec 8 §3), it also reads its color, turn, size, bit rate and where its sound and picture end, and asks this Mac whether it has a hardware decoder for it. A video is converted for any of these reasons:

| Reason | A file has it when | What it does today |
| --- | --- | --- |
| `hdr` | Its transfer is HLG or PQ, as iPhone video's is | Plays flat and gray: a skin tone made as 171, 122, 97 shows as 151, 129, 105 (§3) |
| `wideColor` | It isn't HDR, and its primaries are BT.2020 or P3 (choice OP-4) | Plays with weaker colors |
| `rotated` | It says it is to be shown turned or mirrored, as portrait phone video does | Plays sideways |
| `fields` | It is interlaced (choice OP-4) | Combs on anything that moves |
| `pixels` | Its pixels aren't square (choice OP-4) | Plays squeezed |
| `size` | It is over 4096 pixels wide or tall | Past what the pipeline is sized for (Spec 4 §5) |
| `decoder` | It isn't ProRes, and this Mac has no hardware decoder for it | May not keep up |
| `codec` | It is a video Spec 8 §3 refuses that this Mac can read: AV1, Motion JPEG, DV, MPEG-2, or a container such as `.avi` | Refused |
| `heavy` | Its picture takes over one bit per pixel, it is over 100 MB, and it has no alpha (choices OP-1 and OP-2) | Plays right, and fills the disk and every campus's sync |

One bit per pixel is 249 Mb/s at 3840 × 2160 and 30 fps, and 62 at 1920 × 1080: ProRes LT and everything above it, and no ordinary phone or drone clip. ProRes is left out of `decoder` because Macs without a ProRes decoder play it in software, and a clip with alpha would only become ProRes again.

Far-apart keyframes are not a reason, on Adam's answer. Audio and stills are never converted.

**What isn't checked at all.** An import converts only what it copies in. A file already in the media root or in `machine/media/`, a file the walk finds, and one that arrives by sync are indexed as they are (Spec 8 §3, §4). The pool shows which of them wouldn't play right (§8), and Optimize converts one by hand (§7).

**`optimizeOnImport`**, a machine setting, true at first. While it is false nothing is converted on import: a file Spec 8 takes comes in as it is, and `codec` is refused as today.

## 3. What was tested

On Adam's Mac (M3 iMac, macOS 26.3), 2026-12-23, with clips made for the test. The code is scratch and isn't in the repository.

**The conversion holds.** Ten clips were converted and each copy checked frame by frame: HLG held upright with a phone's uneven frame times and dropped frames, HLG with reordered frames and 44.1 kHz sound, PQ, clips turned each way, 5120-wide HEVC, 5120-wide ProRes 4444 with alpha, Motion JPEG, and 4K ProRes 422 HQ. Every copy had every frame, each at exactly its original time, upright, with its alpha unchanged and its sound not one sample out of place. The engine's own decoder then played a converted thirty-second clip with no frame missed.

**macOS's own HDR conversion isn't good enough.** The four ways that were tried make an HLG clip dim, or change its midtones, or treat HLG and PQ differently for the same scene. Rec. 709 values, out of 255:

| Conversion | HLG white | HLG skin | PQ white | PQ skin |
| --- | --- | --- | --- | --- |
| What the scene was made with | 255 | 171, 122, 97 | 255 | 171, 122, 97 |
| VideoToolbox, AVFoundation and Core Image | 155 | 126, 94, 77 | 231 | 183, 142, 119 |
| Core Image's newer headroom filter | 191 | 143, 110, 93 | 192 | 141, 110, 92 |
| This spec's (§4) | 226 | 169, 122, 97 | 226 | 170, 123, 97 |

**Speed**, with a keyframe every half second:

| Clip | Speed | Size |
| --- | --- | --- |
| 4K HLG, upright | 1.9 times real time | 39 Mb/s |
| 1080p HLG | 6.9 | |
| 4K ProRes 422 HQ | 1.8 | 795 Mb/s to 40 |
| Adam's 4032 × 2352 clip | 1.5 to 2.8 | 43 Mb/s; as ProRes LT it would be 457 |

At background priority the speed was the same on a free Mac, and 0.8 times real time on a busy one, which is why §8's rows say how long is left. The pass that makes the color took 2.1 ms of GPU a frame at 4K. The process held 400 MB at its most. Converting flat out beside three playing clips, no decoded frame took over 33 ms, with or without it.

**Stopping it.** Paused twice in mid-file and let go, it finished with a good file. Killed in mid-file, it left one part-written file and nothing else. The same clip converted twice gives different bytes, so a different id each time, which §5 is built around. A process stopped from outside stays behind when the one that started it dies, which §6 is built around.

**Not tested yet**, and first in Area 33's second stage: a real iPhone clip, with its Dolby Vision data; P3 and BT.2020 clips that aren't HDR; mirrored, interlaced and non-square files; AV1, DV and MPEG-2 files; sound with more than two channels.

## 4. The new file

| | |
| --- | --- |
| Container, name | `.mov`, under the original's name: `Baptism.mp4` becomes `Baptism.mov`, numbered as any import is when the name is taken |
| Video | HEVC, 10-bit 4:2:0, quality 0.8, a keyframe every half second, no reordered frames. With alpha, ProRes 4444 instead |
| Color | Rec. 709, video range, tagged so |
| Picture | Upright, square pixels, whole frames. No side over 4096, an even number each way, never enlarged |
| Frames | Every frame the original shows, at its own time in the original's own time scale. The rate isn't changed, and an uneven one stays uneven |
| Sound | The track the engine would play, as 48 kHz 24-bit PCM in stereo, which is what the engine decodes any sound to (Spec 4 §11). Silence fills any gap before it, and from its end to the picture's. A sound longer than the picture is kept whole |

HEVC and not ProRes, because the file syncs to every campus: it was a tenth of ProRes LT's size for Adam's 4K clip, and a fifth to a third for two of his backgrounds.

**HDR to Rec. 709** is a pass of the helper's own, in one `.metal` file, by the published standards:

1. HLG is read as BT.2100 has it on a 1,000-nit display; PQ is read as the light it states, its peak from the file's own MaxCLL, or 1,000 nits without one.
2. White is 203 nits, as BT.2408 sets it for HDR and SDR side by side.
3. BT.2020 or P3 becomes Rec. 709. A color outside it is held at its edge.
4. BT.2390's curve rolls off the highlights, on the brightest of the three primaries, so hue holds. Everything under about 90 nits, skin and most of a picture, comes through as it was. White lands at 226 of 255, and the brightest highlight at 255 (choice OP-3).

`wideColor` takes step 3 alone. An interlaced file becomes whole frames at its own frame rate, each made from both its fields.

## 5. Importing a file that needs it

Spec 8 §3's steps, with converting in place of the copy:

1. **Staged and hashed** as today. When the file's id leads to an item that is present, through a `replaced` map or not, the import is `known` and nothing is converted. So dropping the same original again finds the converted item. Two other cases:
   - The id leads to a converted item that is **deleted or missing**. The file comes in again, and the item it makes takes the old one's place as a re-export's landing does (Spec 8 §4): the old id is mapped to the new one, the new one takes its defaults, and the undo steps that name the old one go. So the cues that had it have it again, whether it was converted this time or came in as it is (`original`, Use the Original, the setting off, or a conversion that failed), and then the mapping from its own id goes (corrected 2026-12-23).
   - The id is itself that of a deleted or missing item. The item comes back as it was, not converted, as today.

   A second import of a file that is being converted waits for the first and resolves to its item. If the first comes to nothing, the second takes its own turn.
2. **Opened and checked** (§2). With no reason to convert it, it is copied in as today.
3. **Converted**, from the staged file, or from PATH itself when the command came from elsewhere. The new file is written in the staging folder (Spec 8 §3), which is on the same volume, never syncs, and is emptied at every launch.
4. **Checked.** The new file is opened again. It must have as many frames as the original shows, each at the original's time; its first and last frames must decode; and its sound must start where the original's did and run to the end of the picture or of the original's sound, whichever is later. Anything else is a failure (below). The original must still have the size and date it had when it was hashed, or the import is refused with `changed`.
5. **Kept.** The new file is hashed, moved into the import folder under its name and indexed, with its poster and tile, as any import is. The original's id goes into the `replaced` map of the index that takes the entry, pointing at the new one. The staged original is removed.

The library keeps the converted file only, on Adam's answer. His original stays where he dragged it from.

**The entry** says what was done:

```json
{ "id": "sha256:9f2c…", "path": "imports/Baptism.mov", "kind": "video", "codec": "hvc1", "width": 1080, "height": 1920, …
  "optimized": { "by": 1, "for": ["hdr", "rotated"], "from": "sha256:0a41…", "silenceMs": 800 } }
```

`from` is the original's id. `for` holds §2's reasons, and is empty when a file was converted by hand with none. `silenceMs` is how much silence was added after the sound, left out when none was. `by` is the number of the conversion that made it, 1 in Area 33, so a later one can tell which files an earlier one made. The key is written only on a converted file, so no schema number changes (Spec 1 §8). A copy of the fixture library with this entry and §9's in it was loaded and saved by `main`'s code of 2026-12-23 and came back unchanged.

**What the check read** is about the file and this Mac, so it is kept with the file's record in `machine/media-cache.json`, on every Mac, and never in the library: the color, the turn, the fields, the shape of the pixels, the picture's bit rate, where the sound and the picture end, and whether this Mac has a hardware decoder for it. The walk reads it, once, for the videos already there. Where a sound ends is judged by the sound it decodes to, not by the length its track lists: four of Adam's clips list their sound 44 ms short of the picture and decode to 19 to 22 ms short (added 2026-12-23 on his word, from the media fixes).

**One at a time.** Files that need converting wait in line, in the order they came. Files that don't are copied past them. An import on its way doesn't stop when the station is locked, as it doesn't today.

**A machine whose masters are read-only** converts its own imports into `machine/media/`, with its machine index's `replaced` map, and writes nothing in the library, as today.

**Use the Original.** While a file waits or converts, `media original` drops the conversion and copies the original in as it is, when it is one Spec 8 takes. It is for the Sunday morning when a file is wanted now. The pool offers it (§8).

**Cancel**, in the pool, sends `media cancel`, which ends an import that is waiting or converting. Nothing comes in. Cancel on a cue or a strip cell does what it does today: it drops what was to be written there, and the file still finishes into the pool (Spec 10 §6).

**When it fails.** The helper stops, says it can't, makes no progress for thirty seconds while it isn't paused, or its file doesn't pass step 4: the part-written file is removed. If the original is one Spec 8 takes it comes in as it is, and the row says so: "Baptism.mov: couldn't be converted, brought in as it is". Otherwise the import is refused with `convertFailed` (choice OP-5). A disk that would be left with under 1 GB stops it with `diskFull`, and brings in nothing.

**If the engine ends**, the helper sees it go, paused or not, and ends too. The import is lost, as an import is today, and the next launch empties the staging folder.

**The original later.** Replace with… on a converted item, choosing the file it was made from, puts the original in its place (choice OP-6). The app imports the file as it does today. When that comes back `known` as the very item being replaced, it stages the file again and sends `media import "PATH" original`, which brings the file in as it is even when a `replaced` map names its id. Then it sends `media replace`, as for any file, which takes out the mapping that led the other way and whose Undo puts it back (Spec 8 §6).

## 6. Beside the show

**The helper.** The engine converts nothing itself, and ends the helper of a job that is canceled. It starts `oengine convert`, its own program again, at background priority, one process for each file. It writes progress as lines the engine reads. A codec that crashes ends the helper and never the engine.

**It gives way.** The engine tells the helper to pause at the first of these, and to go on after five seconds without one. The helper stops before its next frame; it isn't stopped from outside, so it can always see the engine go:

- a tick the render thread missed, or a tick that started with the GPU behind (Spec 4 §4);
- a late video frame, counted as a repeat (Spec 4 §6);
- an audio underrun;
- the system's memory warning, or serious heat.

The control thread reads these from the counters the engine already keeps. The render thread knows nothing of the helper. A paused row says so (§8).

At background priority macOS gives the helper what the show leaves. It uses the video encoder, which nothing else in Optic does, and shares the decoder and the GPU, which is what the pause is for.

## 7. Optimize, by hand

`media optimize HASH` converts an item already in the library, whether or not §2 finds a reason: Adam's motion backgrounds, whose keyframes are 8 to 10 seconds apart and make a start partway through take 0.6 s, or a clip that came by sync.

It is answered `ok` with a `job` once the item is a present video that was neither converted nor replaced already, `badValue` otherwise. It waits in the same line, and gives way as §6 says. When its file has passed the check, the engine puts it in the old one's folder, under a name numbered as any import's is, indexes it in the index that holds the old one (corrected 2026-12-23), and runs `media replace OLD NEW` with the source that asked, in one step. So every cue, preset and macro that named the old file names the new one, and the new one takes the old one's defaults.

- **Undo** puts all of it back (Spec 8 §6). It is a step like any edit's, made when the conversion ends, so ⌘Z just after undoes it and not the edit before, and nothing undone before it can be redone. The new item stays in the pool; Optimize on the old one again finds it and only replaces.
- **The lock.** A job accepted before the station was locked finishes, its replace with it: someone allowed to ask had asked.
- **On air** it is allowed. A channel that plays the old file keeps the file it opened, and the next write opens the new one.
- **The old file stays**, behind the pool's Replaced filter, until someone deletes it (choice OP-7). Undo needs it.
- **A clip with alpha** becomes ProRes 4444, so only a reason in §2 makes it worth doing.
- **If the item is deleted or replaced meanwhile**, or the replace is refused for any other reason, the job ends and keeps nothing, and its row says why.
- **A read-only library's item** is refused with `readOnlyLibrary`.

## 8. Commands, feedback and the app

**Commands**, beside Spec 8 §2's, refused under the operator lock as those are, and passing channel lock:

| Text | Object | Effect | Undo |
| --- | --- | --- | --- |
| `media import "PATH" [original \| set]` | `media.import` `{path, as}` | `original`: comes in as it is (§5). `set`: a folder's songs become a set (§9); `badValue` for a file | none |
| `media optimize HASH` | `media.optimize` `{id}` | §7 | none; the `media replace` it ends in, edit |
| `media original JOB ["FILE"]` | `media.original` `{job, file}` | Uses the original in a waiting or converting import (§5) | none |
| `media cancel JOB ["FILE"]` | `media.cancel` `{job, file}` | Ends a waiting or converting job | none |

JOB is a job's id as its command's result gave it, `j-` and eight hex digits. FILE is one file of a folder's job, as the topic names it; without it, every file of the job still waiting or converting. One that isn't is `unknownObject`; `original` for a file the engine can't play, and for `media optimize`, is `badValue`. Their OSC addresses follow Spec 2 §6's rule: `/o/media/optimize` `s:"sha256:…"`.

**The `media` topic** gains the states `waiting` and `converting`, both with `for`, and with `format` where the engine can't play the original (added 2026-12-24, G-279); the second also with `progress`, `secondsLeft` once it is known, and `paused`; the `op` `optimize` for §7's jobs; and on `done`, `for` and any `note`. The walk's `done` has `read`, how many videos' facts (§5) it read, when it read any, since those change what the `media` query says with no edit of the library (added 2026-12-24, G-287):

```json
{ "type": "event", "topic": "media", "job": "j-3c1d9a20", "op": "import", "file": "Baptism.mov", "state": "converting",
  "for": ["hdr", "rotated"], "progress": 0.42, "secondsLeft": 14, "paused": false, "seq": 5200 }
{ "type": "event", "topic": "media", "job": "j-3c1d9a20", "op": "import", "file": "Baptism.mov", "state": "done",
  "outcome": "imported", "id": "sha256:9f2c…", "for": ["hdr", "rotated"], "seq": 5207 }
```

`note` is `notConverted` on an import that fell back to its original. The reasons a job is refused for gain `convertFailed` and `canceled`. Progress is sent at most four times a second.

**The `media` query** gains, for each video, `needs`: the reasons in §2 this Mac finds for it, but for `heavy` and `codec`, which is what the pool marks; and `soundEndMs` and `pictureEndMs`. Its answer gains `jobs`, the events of the jobs under way, so an app that connects in the middle shows them.

**The pool** (drawn in `docs/mockups/optimize-and-sets.mockup.html`):

- **A job's row** in the header says "Baptism.mov: converting… 42%, about 14 s left", with a bar at its left and why at its end, "HDR, rotated"; "waiting to convert" in line; "converting… 42%, paused" while it gives way. It has Use the Original, disabled where the engine can't play it ("Optic can't play AV1"), and Cancel. Every job is shown, whoever asked for it.
- **A file dropped on a cue** waits for its conversion as it waits for an import now (Spec 10 §6), and the cell says the same words with the same two buttons.
- **A file dropped on a strip cell** does too, but never goes live by itself after a conversion, which may take minutes. The cell then says "Baptism.mov is ready" with Go Live, and Dismiss (choice OP-13). It is so for any file that waited or converted, one brought in with Use the Original among them (corrected 2026-12-23). Go Live sends the write the drop would have sent. The offer goes when anything else is written to the channel, or it is cleared. While the file waits or converts, the words take one line there, with Cancel, so what is live keeps its Play, Stop and Clear; Use the Original is in the pool's row and the cell's menu. Go Live and Dismiss take those buttons' place, but for Clear, which stands after them (added 2026-12-24, G-281).
- **A tile's tag**, amber, at the picture's top right, on an item that wouldn't play right here: "HDR", "Wide color", "Rotated", "Interlaced", "Stretched", "Over 4096" or "No decoder", the first of them when there are several, all of them in its tooltip and to VoiceOver.
- **The selected item's details** gain "converted from HDR, rotated"; and, for any item whose sound and picture end more than half a second apart, "sound ends 0.8 s before the picture" or "after the picture". On a converted item with over half a second of silence added: "sound ended 0.8 s before the picture, silence added".
- **Optimize** is in every video's menu, after Defaults…, disabled on a converted one, where it says Already Optimized, and on a library item while masters are read-only.

**Settings ▸ Media** gains a switch, Optimize on Import, with one line under it: "Converts files that wouldn't play right, and very large ones". It sends `edit machine optimizeOnImport true` or `false`.

**The engine's log** has a line when a conversion starts, with why; when it is paused and goes on; and when it ends, with its time and both sizes.

## 9. Audio sets

**What a set is.** An item of the media index with no file of its own: a name, a list of songs in order, and one crossfade.

```json
{ "id": "set:5c1e0000-0000-4000-8000-000000000001", "kind": "audioSet", "name": "Walk-in", "folder": "imports/Walk-in",
  "tracks": ["sha256:1b7e…", "sha256:44d0…", "sha256:c902…"], "crossfadeMs": 4000,
  "defaults": { "loop": true, "gain": null, … }, "path": "", "size": 0, "durationMs": null, … }
```

- **`id`** is `set:` and a UUID, since a set has no bytes to hash and its songs may change. It goes wherever a media id goes: `channel 3 write media set:5c1e0000-…`, in full.
- **`tracks`** names audio items, the same one twice if wanted. The songs stay items of their own, with their own tiles, trims and gain (choice OP-9). A set has at least one song: an empty list is `badValue` (corrected 2026-12-23).
- **`crossfadeMs`** is 0 to 15,000, 4,000 at first. 0 plays one song straight after another.
- **`defaults`** are the set's gain, end action and drop channel. Its trims, grade, sync offset, thumbnail frame and timecode can't be set: `badValue`, as `in`, `out`, `sync` and `timecode` are in a write of a set.
- **`durationMs`** is null on disk. The engine works it out, and the `media` query and the `channels` topic give it; with Loop, it runs to where the first song starts again.
- **It exists only in the index**, where the walk can't find it again. So a restore of a snapshot, which leaves the media indexes alone, puts back the snapshot's sets: one that was deleted or lost comes back, and one that changed is as it was (Spec 9 §6).

A new set goes into the library index on a machine that may write it, and into the machine index when any of its songs is only on this machine. A library set never names such a song, since other campuses don't have it: adding one is refused with `unknownReference`.

**Making one**

- **From a folder.** A folder dropped on the pool that holds two or more files, all of them sound, asks first: "Walk-in: 12 songs", with One Set, the default, and Separate Files (choice OP-8). One Set sends `media import "PATH" set`. The songs come in as any import does; then the set is made with the folder's name and the songs in the order the Finder lists them, looping. A file that is refused is left out. The set's own `done` event names its id. Any other folder comes in as files. The command takes a mixed folder too: the set is made from its songs, and its other files come in as files (corrected 2026-12-23).
- **From songs in the pool.** An audio tile's menu has Add to Set ▸, with each set and New Set…. File ▸ New Audio Set… opens the editor on an empty one, and nothing is made until it is saved.
- **As an edit**: `edit media create {"name": "Walk-in", "tracks": […]}`. The engine picks the UUID, the log keeps it, and the inverse removes the set.

**Editing one.** A set's menu has Edit Set… in place of Defaults…: its name; its songs, each with its place and length, dragged into order, taken out with −, added with the + row, which opens the media chooser on audio, or by dropping files on the list; the crossfade; At the end; gain; and the drop channel, with the set's length at the foot. Save waits for a name and a song (corrected 2026-12-23), and sends what changed as one group: `edit media set:… name "Walk-in"`, `edit media set:… tracks […]`, `edit media set:… crossfadeMs 4000` and its `defaults`. All are undone as one step. The panel stays open through a click elsewhere, so songs can be dragged to it, and while the main window has the keys they do there what they always do. When something else opens over it, or Escape is pressed in the main window, what wasn't saved is kept, and is there the next time it is opened (added 2026-12-24, G-282).

**Deleting one**, `media delete set:…`, moves no file. The entry keeps `deletedAt`, as any deleted item does, and undo brings it back. `media replace` and `media optimize` don't take a set (`badValue`). Deleting a song counts the sets that use it: `mediaUse` gains `sets`. `media replace` of a song rewrites the sets that name it.

**How it plays.** A write takes the set as it is then: its songs, their order, trims and gains, and the crossfade. Editing the set changes the next write, never what is playing. From there it is one long sound:

- **Its timeline.** Each song runs from its own In to its own Out, and starts one crossfade before the last one ends, or half of the shorter of the two when that is less. The first starts at 0. Each is cut or filled to the length the index gives it, to the sample, so the timeline and the sound never drift apart.
- **The crossfade** keeps the level even: each song's gain follows a quarter of a sine, both at −3 dB in the middle. Each song's gain, the set's and the channel's add, in dB.
- **At the end**, by its end action: Loop, which a new set has (choice OP-10), crosses the last song into the first and goes on, its position back to 0 as the first song starts; Hold ends in silence; Clear clears the channel as Spec 4 §6 has it. A change of the end action counts for the pass that plays, and a pass starts with its first song. So Loop changed to Hold while the first song is already coming in plays the whole set once more; and Hold changed to Loop when the last song is past the point where the crossfade would have begun brings the first song in as the last one ends.
- **Position, time left, seek, pause, stop and a relaunch** are Spec 4 §6's and Spec 9 §4's, over the whole set. A relaunch comes back in the same song at the same place, or, if the set was edited since, at the same time in the set as it now is.
- **A song that is missing**, or that a replace turned into something that isn't sound, is left out as the write lands, and the set's tile says "1 missing". A song that can't be read once it is playing is skipped as `skip` does, and the channel's `errors` badge names it. A set is present while any of its songs is.
- **On air** are all the songs the set had when it was written: none of them can be deleted until it is off, one since taken out of the set included. Each file is found by its id when its turn comes, so a song moved in the Finder meanwhile still plays.

**`channel N skip` and `back`** move between songs. They are in the vocabulary today and do nothing.

| | Playing | Paused or stopped |
| --- | --- | --- |
| `skip` | The next song starts from its beginning, over one second, while the one playing fades out from where it was (choice OP-12). On the last song, the first with Loop, otherwise nothing | The same place, paused |
| `back` | More than three seconds into a song, that song from its beginning; otherwise the one before (choice OP-11). On the first song, its beginning | The same place, paused |

A move never plays the end of the song before it, as a seek to the same moment would. On anything that isn't a set they are `noop`. They pass channel lock, as `play` and `pause` do, and `channel all skip` moves every set.

**The song playing** is the last to have come halfway through its crossfade; after a move, the song moved to, at once. So two quick presses of Next go two songs on.

**Feedback.** A `channels` event of a set gains `song`, on every change: `{"place": 3, "of": 12, "label": "Ocean", "ref": "sha256:c902…", "startMs": 412000, "endMs": 655000}`. `of` counts the songs that play, a missing one left out, and `place` is the song's place among them. The event also has `songStarts`, where each of them starts in the set, in milliseconds, for the scrubber's marks: `[0, 205000, 412000, …]` (corrected 2026-12-23). OSC: `/o/channel/N/song` `s:"Ocean"` `i:3` `i:12`.

**What the app shows**

- **The pool**: a set's tile has the ♪ glyph of a sound item with a stack behind it, its name, "12 songs", and its length. It is among audio in the kind filter.
- **The strip**: the line that names what is on the channel says "Ocean · 3 of 12 · Walk-in". Its buttons gain Next Song, after Play or Pause; its menu, Next Song and Previous Song.
- **The Transport tab**: at the right of its title, "Ocean · 3 of 12 · −1:52", the last the time left in the song, so the tab keeps its height; a mark on the scrubber where each song starts; and in the row of buttons Previous Song in place of Start, and Next Song after Ahead.
- **A cue** takes a set as it takes a song: from the pool, the content popover or the command browser. The popover shows At the end and gain, and no trims.
- **Plain names** (Spec 10 §15): "Next song on 3 Music", "Previous song on 3 Music".

## 10. When something fails

| Failure | What happens |
| --- | --- |
| The helper crashes, stops or can't | §5: the original comes in, or the import is refused. The engine and the outputs don't notice |
| The disk fills | The conversion stops, its file is removed, `diskFull` |
| The original goes away while it is read (a drive unplugged) | Refused with `changed`, as an import is today |
| A frame is late while converting | The helper is paused (§6). The late frame itself is a repeat, as any is |
| The Mac loses power | The import is lost; no part of it is in the library, and the next launch empties the staging folder |
| A song's file vanishes while its set plays | The next song starts; the badge names the file |
| Every song of a set is gone | The set is missing, silent, with the badge, as any missing item is |

## 11. Corrections to Specs 1–12 and other documents

Applied 2026-12-23, when this spec was accepted. Corrections given in words here are written out in the specs. It departs from the docs in four places:

- The UX spec converts to "the output frame rate, constant frame rate". Campuses share a library and not their outputs, and the engine picks frames by time, so changing the rate would only move frames. That page stays as written.
- Spec 1 §7 plans a `derived` map of other encodings under one id. The converted file is the item instead, with its own id, which every machine can check by its hash.
- Spec 4 §7 says BT.2020 clips are converted as they play. That was never wired up, and importing does it now.
- The UX spec and Spec 1 §7 have a set be a folder. Here it is a list of songs, which a folder can start (choice OP-9).

**Spec 1**

- §3, Machine settings. "`dropChannels` (a channel per media kind for drops from the pool, Spec 8 §8)," becomes "`dropChannels` (a channel per media kind for drops from the pool, Spec 8 §8), `optimizeOnImport` (whether an import converts files that wouldn't play right, true when left out; Spec 13 §2),"
- §4, Media. After "a path is never identity." add "An audio set has no file, and is named by `set:` and its UUID (Spec 13 §9)."
- §6, content kinds. A media write's `ref` may be a set's id.
- §7. "Both can be rebuilt from the files if lost." becomes "Both can be rebuilt from the files if lost, but for audio sets, which a snapshot keeps (Spec 13 §9)."
- §7, the entry table. `id`'s note gains "`set:<uuid>` for audio sets (Spec 13 §9)". After the `deletedAt` row come `optimized` (Spec 13 §5) and, for audio sets, `name`, `tracks` and `crossfadeMs` (Spec 13 §9).
- §7, Rebuild. "A rebuild never discards defaults it still has entries for." becomes "A rebuild never discards defaults it still has entries for, or an audio set, which exists only here."
- §7, Import. "Optimization (transcoding) is a later phase and will add a `derived` map to the entry for alternate encodings of the same id." becomes "A file that wouldn't play right is converted as it comes in, and the converted file is the item (Spec 13)."
- §7, Audio sets. "are folders treated as one item: the entry's `tracks` array lists the member ids in play order, with a crossfade in ms." becomes "are items with no file of their own: the entry's `tracks` array lists its songs' ids in play order, with a `name` and a `crossfadeMs` (Spec 13 §9)."

**Spec 2**

- §2, Tokens. The `ref` row gains `media set:<uuid>`, and the `hash` row `set:` and a set's UUID, never abbreviated. A `job` row: "`j-` and eight hex digits, a job as its command's result named it".
- §3. "| `channel N skip`, `back` | `channel.track` | Audio sets only (v1.5) | passes | runtime |" becomes "| `channel N skip`, `back` | `channel.track` | The next song of an audio set, or the one before (Spec 13 §9); `noop` on other content | passes | runtime |". The media rows gain Spec 13 §8's.
- §6. The feedback table gains `/o/channel/N/song`.
- §8, Validate. A write of a set has no `in`, `out` or `sync`, `badValue` otherwise.
- §9. "A `media import` result also carries the `job`" becomes "A `media import` or `media optimize` result also carries the `job`".

**Spec 3**

- §4, Media. A set's instance takes the set's end action and gain as any item's, and has no trims.
- §4, Transport. After the sentence on `seek`: "`skip` and `back` emit a `track` effect on an audio set, which the engine turns into a move to a song (Spec 13 §9), and leave a `stopped` instance `paused`; they are `noop` on anything else."
- §6. The effects gain `track`, and §9 rows 52 to 54: `skip` and `back` on a set, playing and stopped, and on anything else.

**Spec 4**

- §3. A row for the helper, a process of its own at background priority (Spec 13 §6), and what it hands over: progress, and a finished file.
- §6, Reserved sources. "*Audio sets* (v1.5): an audio-only source with a track list and crossfades; it contributes no texture." moves out of the reserved list, and "**Audio sets** are Spec 13 §9's: one instance and one ring fed from several files, the next song's reader opened ten seconds ahead." follows End of media.
- §7, Stage 1. "BT.2020 sources converted to 709 primaries" becomes "BT.2020 and HDR sources converted to Rec. 709 as they are imported, Spec 13 §4, and read as 709 when they weren't".
- §11, Decode. "Audio-only media and audio sets use the same path without a video track." gains "A set's songs share one ring, mixed where they cross."
- §12. Rows for a song that can't be read and for the helper (Spec 13 §10).
- §14. "| `ContentSource` | Video file, still, empty | Live inputs, Hap, designed slides, audio sets |" becomes "| `ContentSource` | Video file, sound, audio set, still, empty | Live inputs, Hap, designed slides |".
- §16, Forward hooks. "`ContentSource` for live inputs, Hap, slides and audio sets" loses the audio sets.

**Spec 5**

- §3, Media index entries. "Only their `defaults` can be edited; the rest is read from the file (Spec 1 §7)." becomes "Only their `defaults` can be edited, and an audio set's `name`, `tracks` and `crossfadeMs`; the rest is read from the file (Spec 1 §7)."
- §4, create. A set takes a body with its `name` and `tracks`, and the engine picks its UUID.
- §3. "**Media index entries** are named by id (`media sha256:…`)." becomes "**Media index entries** are named by id (`media sha256:…`, `media set:…`)."
- §7, Operator lock. A `media optimize` accepted before the lock still ends in its replace (Spec 13 §7).
- §6, step 5. A set names audio items, a library set only library ones. Step 7: a song of a set that is on air is on air.

**Spec 8**

- §1, Out of scope. "optimize-on-import, audio sets and Hap (v1.5)" becomes "converting what is imported, and audio sets (Spec 13); Hap (v1.5)".
- §2. The commands gain Spec 13 §8's, and the operator lock refuses them as it does the others. HASH may be a set's id for `media delete` and `media undelete`.
- §2, Present or missing. A set is present while any of its songs is.
- §3. Step 3, "or it's refused with `unsupported`, naming the format." becomes "or one Spec 13 converts, or it's refused with `unsupported`, naming the format." Step 4 begins "A file that needs converting is converted instead (Spec 13 §5)."
- §3, A dropped folder. "A folder as one audio set is v1.5." becomes "A folder of songs can come in as one audio set (Spec 13 §9)."
- §3, step 2. A hash that leads to a converted item that is deleted or missing comes in again and takes its place (Spec 13 §5).
- §4. The cache's records hold what Spec 13 §5's check read, and the walk reads it where it is missing. The walk never prunes a set.
- §6, Delete. A set moves no files. Replace rewrites sets' songs.
- §7. The topic, `mediaUse` and the reasons as Spec 13 §8 and §9 have them.

**Spec 9**

- §6, A snapshot. "and the media indexes, which the walk keeps true to the files (choice G-5):" becomes "and the media indexes, which the walk keeps true to the files (choice G-5), but for audio sets, which have no file and are put back (Spec 13 §9):", and the table's "Both media indexes (Spec 8 §4)" gains ", but for their audio sets".

**Spec 10**

- §1, Out of scope. "favorites in the pool and optimize-on-import (v1.5)" becomes "favorites in the pool (v1.5)".
- §3. The `channels` event's `song`; the `media` query's `needs`, `jobs` and a set's length.
- §6. The pool's rows, tags, details and menus, the folder's question, and Edit Set… (Spec 13 §8, §9).
- §7, Drops. A file that was converted offers Go Live in place of going live (Spec 13 §8).
- §7. The strip and the Transport tab for a set (Spec 13 §9).
- §11, Media. "and the drop channels for video, image and audio, each a channel or "Ask" (Spec 8 §8)." gains "Optimize on Import (Spec 13 §8)."
- §15. The plain names of Spec 13 §9.

**Spec 11**

- §4, What later versions bring. "`channel N freeze`, `channel N skip` and `back`, `history jump N`" becomes "`channel N freeze`, `history jump N`", and the browser gains forms for `skip`, `back`, the four media commands and the edits of a set.
- §4, the content popover. A set shows no trims.

**Spec 12**

- §5. "**Stills, text and missing files** don't follow." becomes "**Stills, text, audio sets and missing files** don't follow."

**ARCHITECTURE.md**

- Processes and modules gain the helper: "`oengine convert`, the engine's own program run again at background priority, converts a file that wouldn't play right as it is imported (Spec 13 §6)."
- The seams. "`ContentSource` (live inputs, Hap, designed slides, audio sets)" loses the audio sets.

**Other documents**

- `docs/decisions/` gains ADR 0010, "Files are converted as they come in, in a process of their own".
- `docs/specs/README.md` gains this page's row.
- `docs/build-order.md` gains Area 33 with its prompt, the v1.5 row "Optimize on import: transcode, sync check, audio sets" goes, and a row for matching loudness, off unless turned on, comes in.
- With Area 33's code: `formats/schemas/` (the media indexes, the machine settings, the media id's form).

## 12. What Area 33 builds, and its tests

In four stages, stopping for review after each. It starts once the media fixes of `fix/media-starts` are merged: a set's position is the sound-only source those fixes add. It runs side by side with Area 30 (corrected 2026-12-23, on Adam's word), each in its own session and on its own branch. They change some of the same files, so whichever he approves first merges, and the other takes `main` in, settles the overlaps, adds the one rule they share, that a set never follows timecode (Spec 12 §5), and runs every check again before it merges.

1. **`core/`**: §2's reasons from what a file says, the commands, a set and its timeline, `skip` and `back`.
2. **The engine, converting**: first the files §3 lists as not tested, with one of Adam's own iPhone clips; then the check, the helper, the pause, the import, the check of the new file, Optimize.
3. **The engine, audio sets.**
4. **The app**, from the approved drawing.

It builds on `MediaImport` and `MediaResolver` (`core/Media/`), `MediaWorker.importFile` and its seams, `AVMediaProbe` (`engine/OEngine/Media/`), `AudioFileDecoder`, `ControlLoop+Seek.swift`, and `MediaImports.swift` in the app, whose Replace with… already imports and then replaces.

**Tests this spec implies**, written before the code. The helper is behind a seam, so the import's tests run without a codec; those that convert for real are skipped on the hosted runner, as the decoder's are.

- **The reasons.** Each of §2's rows alone and several together, from made facts; one bit per pixel on both sides, at two sizes and two rates; 100 MB on both sides; alpha never `heavy`; a clip with no reason; the switch off.
- **The conversion**, on made clips that carry their frame number in the picture. For every row of §2 the engine can make: every frame, its number at its time, upright, the size, the tags, no reordering, keyframes half a second apart at most. An uneven rate, a dropped frame, an edit list. Color patches in HLG, PQ, BT.2020 and P3 within 3 of 255 of what they were made with, up to 90 nits, HLG and PQ within 3 of each other everywhere; a ramp to 1,000 nits that never turns back. Alpha exact. Sound to the sample: short, long, late, absent, mono, 44.1 kHz, more than two channels.
- **The check** refuses a file with a frame missing, a frame moved, a last frame that won't decode, sound short or late.
- **The import.** The same original again, during and after; each command on each state; a failure with an original the engine plays and one it doesn't; a full disk; the original gone; the engine ending, the helper paused among them; a launch with a part-written file; the original again after the converted item was deleted, or its file removed; a second import whose first is canceled; the original changed while it converts; two in line with a plain file passing them; a name taken; a read-only machine; a locked station. After each, the library's files and entries are exactly those meant.
- **Optimize.** The cues, the defaults, the undo and redo; on air; deleted or replaced meanwhile; locked meanwhile; again after an undo, converting nothing; on a replaced item, refused.
- **Giving way.** Each of §6's signs pauses the helper, five clear seconds let it go on, and a hung helper is ended. **On this Mac:** converting beside the heavy show, headless (`tests/soak/heavy.json`), costs no late frame.
- **The format.** Every example here round-trips; the walk reads each video's facts once, and nothing is written in a read-only library.
- **A set's timeline.** Crossfades, one longer than half a song, 0, one song, the same song twice, trims, missing songs; its length.
- **A set playing**, with tones as songs: each song's samples where the timeline has them, over an hour; the level through a crossfade; Loop over the seam; Hold; Clear on its frame; a seek into a song and into a crossfade; `skip` and `back` from every place, playing, paused and stopped, first and last, with nothing of the song before heard; two moves within half a second; the end action changed on both sides of the seam; a file gone, and one moved; an edit while it plays; a snapshot restored after the set was deleted; a relaunch in the third song.
- **The app.** Every row, tag and detail, in the long pseudolanguage too; a job begun before the app connected; Go Live, and what takes the offer away; the folder's question; the set editor's one group and its undo; the strip and Transport tab in each state; the browser's forms; VoiceOver's words.
- **With Adam**: one of his iPhone clips, portrait and HDR, in the try-out app; and a folder of walk-in songs.

## 13. Resolved choices

These are the places where Adam's answers and Specs 1–12 left room and the draft chose.

**Answered 2026-12-23.** Every choice takes the draft's answer ("Draft"). One independent review shaped the draft before he answered: it settled what happens to a converted item that was deleted, how a set survives a restore, what the operator lock and Undo do to Optimize, and that a file dropped on a live channel doesn't go to air by surprise once it is converted (OP-13).

| # | Choice | Draft said | Alternative | Answer |
| --- | --- | --- | --- | --- |
| OP-1 | A very large clip with alpha, like the one ProRes 4444 file in the library | Left as it is | Converted, once HEVC with alpha is proven in the engine | Draft |
| OP-2 | What counts as very large | Over one bit per pixel (249 Mb/s at 4K30, 62 at 1080p30), which is ProRes LT and up, and over 100 MB, so a short ProRes stinger stays as it is | A number of his | Draft |
| OP-3 | How HDR becomes Rec. 709 | By the standards, in a pass of our own: skin and midtones as they were shot, white at 226 of 255, highlights rolled off above it | macOS's conversion: dimmer (white at 155), and HLG and PQ clips don't match | Draft |
| OP-4 | Three kinds he wasn't asked about: interlaced files and files with pixels that aren't square, such as old camera tapes, and wide-color clips that aren't HDR | Converted too: they play combed, squeezed or with weaker colors today | Left as they are | Draft |
| OP-5 | When converting fails | The original comes in as it is if the engine can play it, and the row says so | Nothing comes in, and the row says why | Draft |
| OP-6 | Getting the original back later | Replace with… on the converted item, choosing the original file | A menu item of its own, Use Original… | Draft |
| OP-7 | The old file after Optimize by hand | Stays behind the Replaced filter until it is deleted, so Undo works | Goes to the Trash at once, and Undo brings it back while the Trash has it | Draft |
| OP-8 | A folder of songs dropped on the pool | Asks: One Set or Separate Files | Always a set | Draft |
| OP-9 | A set's songs | A list he edits | Whatever is in the folder: a song added in the Finder joins the set | Draft |
| OP-10 | When a new set ends | Starts again | Holds in silence, as a clip does | Draft |
| OP-11 | Back, more than three seconds into a song | Starts that song again | Always the song before | Draft |
| OP-12 | How `skip` sounds | A one-second fade, so it answers at once | The set's own crossfade | Draft |
| OP-13 | A file dropped on a strip cell, once a conversion of minutes is done | The cell offers Go Live | It goes live by itself, as a plain import does now | Draft |
