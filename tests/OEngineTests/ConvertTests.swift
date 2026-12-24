@preconcurrency import AVFoundation
import CoreMedia
import Foundation
import OCore
import VideoToolbox
import XCTest
@testable import OEngine

/// Spec 13 §12, The conversion — "on made clips that carry their frame number
/// in the picture. For every row of §2 the engine can make: every frame, its
/// number at its time, upright, the size, the tags, no reordering, keyframes
/// half a second apart at most. An uneven rate, a dropped frame, an edit list.
/// Color patches in HLG, PQ, BT.2020 and P3 within 3 of 255 of what they were
/// made with, up to 90 nits, HLG and PQ within 3 of each other everywhere; a
/// ramp to 1,000 nits that never turns back. Alpha exact. Sound to the sample:
/// short, long, late, absent, mono, 44.1 kHz, more than two channels." They
/// convert for real, so the hosted runner skips them.
final class ConvertTests: XCTestCase {
    private var folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("o-convert-\(UUID().uuidString)")

    override func setUpWithError() throws {
        try MetalHarness.skipOnHostedRunner("conversions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    private func made(_ clip: ConvertClip) throws -> (original: URL, copy: URL, result: ConversionResult) {
        let original = folder.appendingPathComponent("original.mov"), copy = folder.appendingPathComponent("copy.mov")
        try clip.write(to: original)
        return (original, copy, try FileConverter(source: original, destination: copy).run())
    }

    /// Rec. 709's code for a light, out of 255: what a patch was made with.
    static func meant(_ light: SIMD3<Float>) -> SIMD3<Float> {
        func code(_ l: Float) -> Float { 255 * (l < 0.018 ? 4.5 * l : 1.099 * pow(l, 0.45) - 0.099) }
        return SIMD3(code(light.x), code(light.y), code(light.z))
    }

    /// The whole of what a copy must be, but for its sound.
    @discardableResult
    private func check(_ clip: ConvertClip, size: (Int, Int), white: Float = 255, patchesWithin: Float = 3, line: UInt = #line) throws -> ReadClip {
        let (_, copy, result) = try made(clip)
        let read = try ReadClip(copy)
        XCTAssertEqual(result.frames, clip.times.count, line: line)
        XCTAssertEqual(read.frames.map(\.number), Array(0..<clip.times.count), "every frame, in order", line: line)
        XCTAssertEqual(read.frames.map(\.time.seconds), clip.times.map(\.seconds), "each at its own time", line: line)
        XCTAssertEqual(read.end.seconds, clip.end.seconds, accuracy: 0.0021, "the last lasts as long as it did", line: line)
        XCTAssertTrue(read.frames.allSatisfy(\.upright), "upright, and not mirrored", line: line)
        XCTAssertEqual([read.width, read.height], [size.0, size.1], line: line)
        XCTAssertTrue(read.transform.isIdentity, line: line)
        XCTAssertEqual(read.primaries, AVVideoColorPrimaries_ITU_R_709_2, line: line)
        XCTAssertEqual(read.transfer, AVVideoTransferFunction_ITU_R_709_2, line: line)
        XCTAssertEqual(read.matrix, AVVideoYCbCrMatrix_ITU_R_709_2, line: line)
        XCTAssertFalse(read.reordered, "no reordered frames", line: line)
        if clip.alpha {
            XCTAssertEqual(read.codec, "ap4h", line: line)
        } else {
            XCTAssertEqual(read.codec, "hvc1", line: line)
            XCTAssertEqual(read.bits, 10, line: line)
            XCTAssertLessThanOrEqual(read.keyframeGap, 0.56, "a keyframe every half second", line: line)
        }
        // Spec 13 §2 — the copy has no reason to be converted again.
        let found = try XCTUnwrap(AVMediaProbe().read(copy)?.metadata, line: line)
        XCTAssertEqual(try XCTUnwrap(found.facts, line: line).reasons(for: found, size: 1000), [], line: line)
        XCTAssertEqual([found.width, found.height], [size.0, size.1], line: line)
        guard !clip.interlaced, let middle = read.frames.dropFirst(read.frames.count / 2).first else { return read }
        for (i, patch) in ConvertClip.patches.enumerated() {
            let want = i == 0 ? SIMD3<Float>(repeating: white) : Self.meant(patch.light), off = abs(middle.patches[i] - want).max()
            XCTAssertLessThanOrEqual(off, patchesWithin, "\(patch.name): \(middle.patches[i]), meant \(want)", line: line)
        }
        return read
    }

    // MARK: - Each of §2's rows

    /// `hdr` and `rotated`, as a phone held upright shoots: uneven frame times and two frames it dropped.
    func test_aPhonesClipIsUprightWithItsColorsAndItsOwnTimes() throws {
        try check(ConvertClip(times: ConvertClip.phone(30)) { $0.color = .hlg; $0.turn = 90 }, size: (540, 960), white: 226)
    }

    func test_pqIsReadAsTheLightItStates() throws {
        try check(ConvertClip { $0.color = .pq }, size: (960, 540), white: 226)
    }

    /// `wideColor` — "BT.2020 or P3 becomes Rec. 709", and grays keep their codes.
    func test_wideColorWithoutHDR() throws {
        try check(ConvertClip { $0.color = .bt2020 }, size: (960, 540))
        try check(ConvertClip { $0.color = .p3 }, size: (960, 540))
    }

    /// `rotated` — every way a file can ask to be turned, and mirrored as a phone's front camera does.
    func test_everyTurnAndEveryMirrorComesOutUpright() throws {
        for (turn, mirrored) in [(180, false), (270, false), (0, true), (90, true), (180, true), (270, true)] {
            try check(ConvertClip(times: ConvertClip.steady(8)) { $0.turn = turn; $0.mirrored = mirrored; $0.codec = .h264; $0.reordering = true },
                      size: turn % 180 == 90 ? (540, 960) : (960, 540))
        }
    }

    /// `size` — "No side over 4096, an even number each way, never enlarged".
    func test_aPictureOver4096IsBroughtDown() throws {
        try check(ConvertClip(times: ConvertClip.steady(8)) { $0.width = 5120; $0.height = 1080; $0.bitRate = 40_000_000 }, size: (4096, 864))
    }

    /// `pixels` — 1440 by 1080 with pixels a third wider than tall, as HDV has them, is 1920 by 1080.
    func test_pixelsBecomeSquare() throws {
        try check(ConvertClip(times: ConvertClip.steady(8)) { $0.width = 1440; $0.height = 1080; $0.pixelShape = (4, 3); $0.codec = .h264 }, size: (1920, 1080))
    }

    /// `codec` — Motion JPEG, which v1 refuses.
    func test_aCodecTheEngineDoesntTake() throws {
        // The JPEG encoder itself is this far off: ImageIO reads the same codes from its frames as the copy has.
        try check(ConvertClip { $0.codec = .jpeg; $0.width = 1280; $0.height = 720 }, size: (1280, 720), patchesWithin: 6)
    }

    /// `fields` — "whole frames at its own frame rate, each made from both its fields": still parts keep every line, and what
    /// moves between the fields leaves no comb.
    func test_twoFieldsBecomeOneWholeFrame() throws {
        let clip = ConvertClip(times: ConvertClip.steady(12)) { $0.interlaced = true; $0.width = 1280; $0.height = 720 }
        /// The luma of the lines through the moving bar's left edge, which only one of the fields has there.
        func lines(_ url: URL) throws -> [[Float]] {
            var out: [[Float]] = []
            var n = 0
            _ = try ReadClip(url) { buffer in
                CVPixelBufferLockBaseAddress(buffer, .readOnly)
                defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
                guard let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt16.self) else { return }
                let left: Float = 0.12 + 0.02 * Float(n % 20)
                let x = Int(left * 1280), stride = CVPixelBufferGetBytesPerRow(buffer) / 2
                var column: [Float] = []
                for row in 560..<580 { column.append(Float(base[row * stride + x * 4 + 1]) / 257) }
                out.append(column)
                n += 1
            }
            return out
        }
        func comb(_ rows: [Float]) -> Float { zip(rows, rows.dropFirst()).map { abs($0 - $1) }.max() ?? 0 }
        let read = try check(clip, size: (1280, 720))
        XCTAssertEqual(read.frames.count, 12, "its own frame rate, not one frame a field")
        let before = try lines(folder.appendingPathComponent("original.mov")), after = try lines(folder.appendingPathComponent("copy.mov"))
        XCTAssertGreaterThan(before.map(comb).min() ?? 0, 60, "the original combs")
        XCTAssertLessThan(after.map(comb).max() ?? 255, 8, "the copy doesn't")
    }

    /// "With alpha, ProRes 4444 instead ... its alpha unchanged", turned and brought down too.
    func test_alphaIsExact() throws {
        let read = try check(ConvertClip(times: ConvertClip.steady(6, 24_000, 1001)) {
            $0.codec = .proRes4444; $0.alpha = true; $0.turn = 90; $0.width = 1280; $0.height = 720
        }, size: (720, 1280))
        XCTAssertTrue(read.frames.allSatisfy { abs($0.alpha - 0.5) < 0.0005 }, "\(read.frames.map(\.alpha))")
        let toned = try check(ConvertClip(times: ConvertClip.steady(4)) { $0.codec = .proRes4444; $0.alpha = true; $0.color = .hlg }, size: (960, 540), white: 226)
        XCTAssertTrue(toned.frames.allSatisfy { abs($0.alpha - 0.5) < 0.0005 })
    }

    /// HEVC can carry alpha too, which its own encoder is only near to: the copy has what macOS decodes of it.
    func test_hevcWithAlphaKeepsIt() throws {
        let read = try check(ConvertClip(times: ConvertClip.steady(6)) { $0.codec = .hevcWithAlpha; $0.alpha = true }, size: (960, 540))
        let original = try ReadClip(folder.appendingPathComponent("original.mov"))
        XCTAssertEqual(original.frames[3].alpha, 0.5, accuracy: 0.02)
        for (was, now) in zip(original.frames, read.frames) { XCTAssertEqual(now.alpha, was.alpha, accuracy: 0.0005) }
    }

    /// An SD-sized picture is written with the matrix the engine reads one that small with (Spec 4 §7), and tagged so: 720 by
    /// 480 DV-shaped pixels are 640 by 480 square ones, but for the edge a file may leave out.
    func test_anSDCopyIsReadRightByTheEngine() throws {
        let (_, copy, _) = try made(ConvertClip(times: ConvertClip.steady(6)) { $0.width = 720; $0.height = 480; $0.pixelShape = (10, 11); $0.codec = .h264; $0.bitRate = 6_000_000 })
        let read = try ReadClip(copy)
        XCTAssertEqual([read.width, read.height], [654, 480])
        XCTAssertEqual(read.matrix, AVVideoYCbCrMatrix_ITU_R_601_4)
        XCTAssertEqual(VideoDescription.enginesMatrix(width: read.width, height: read.height), .bt601)
        for (i, patch) in ConvertClip.patches.enumerated() {
            XCTAssertLessThanOrEqual(abs(read.frames[3].patches[i] - Self.meant(patch.light)).max(), 3, patch.name)
        }
    }

    // MARK: - Color

    /// "HLG and PQ within 3 of each other everywhere": two cameras on one scene match.
    func test_hlgAndPQOfOneSceneMatch() throws {
        let hlg = try check(ConvertClip(times: ConvertClip.steady(4)) { $0.color = .hlg }, size: (960, 540), white: 226)
        let pq = try check(ConvertClip(times: ConvertClip.steady(4)) { $0.color = .pq }, size: (960, 540), white: 226)
        for (i, patch) in ConvertClip.patches.enumerated() {
            XCTAssertLessThanOrEqual(abs(hlg.frames[2].patches[i] - pq.frames[2].patches[i]).max(), 3, patch.name)
        }
    }

    /// "a ramp to 1,000 nits that never turns back", white at 226 and the brightest at 255: through the pass alone, with no
    /// encoder between.
    func test_aRampToAThousandNitsNeverTurnsBack() throws {
        for color in [ConvertClip.Color.hlg, .pq] {
            let clip = ConvertClip(times: ConvertClip.steady(1)) { $0.color = color; $0.width = 1024; $0.height = 16 }
            var made: CVPixelBuffer?
            CVPixelBufferCreate(nil, 1024, 16, clip.pixelFormat, [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &made)
            let buffer = try XCTUnwrap(made)
            CVPixelBufferLockBaseAddress(buffer, [])
            for x in 0..<512 { clip.fill(buffer, Float(x) / 512, 0, 1.0 / 512, 1, clip.code(SIMD3(repeating: Float(x) / 511 * 1000 / 203)), 1) }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            var format: CMFormatDescription?
            CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_HEVC, width: 1024, height: 16, extensions: [
                kCMFormatDescriptionExtension_ColorPrimaries: clip.tags.primaries, kCMFormatDescriptionExtension_TransferFunction: clip.tags.transfer,
                kCMFormatDescriptionExtension_YCbCrMatrix: clip.tags.matrix,
            ] as [CFString: Any] as CFDictionary, formatDescriptionOut: &format)
            let out = try FrameConverter(video: VideoDescription(format: try XCTUnwrap(format))).convert(buffer)
            CVPixelBufferLockBaseAddress(out, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(out, .readOnly) }
            let luma = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(out, 0)).assumingMemoryBound(to: UInt16.self)
            let codes = (0..<512).map { (Float(luma[$0 * 2 + 1024 * 0] >> 6) - 64) / 876 * 255 }
            XCTAssertTrue(zip(codes, codes.dropFirst()).allSatisfy { $0 <= $1 + 0.3 }, "\(color) turns back")
            XCTAssertEqual(codes.last ?? 0, 255, accuracy: 1.5, "\(color): the brightest highlight")
            XCTAssertEqual(codes[Int(511 * 203 / 1000)], 226, accuracy: 3, "\(color): white")
        }
    }

    func test_aFilesOwnPeakIsRead() throws {
        func peak(_ nits: UInt16?, color: ConvertClip.Color = .pq) throws -> Float {
            var extensions: [CFString: Any] = [kCMFormatDescriptionExtension_TransferFunction: ConvertClip { $0.color = color }.tags.transfer]
            if let nits { extensions[kCMFormatDescriptionExtension_ContentLightLevelInfo] = Data([UInt8(nits >> 8), UInt8(nits & 255), 0, 100]) }
            var format: CMFormatDescription?
            CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_HEVC, width: 64, height: 64, extensions: extensions as CFDictionary, formatDescriptionOut: &format)
            return FrameConverter.peakCode(of: VideoDescription(format: try XCTUnwrap(format)), frame: nil)
        }
        XCTAssertEqual(try peak(nil), 0.7518, accuracy: 0.0005, "1,000 nits without one")
        XCTAssertEqual(try peak(0), 0.7518, accuracy: 0.0005, "and where it says it doesn't know")
        XCTAssertEqual(try peak(4000), 0.9026, accuracy: 0.0005)
        XCTAssertEqual(try peak(65_535), 1, accuracy: 0.0001, "past what PQ can say")
        XCTAssertEqual(try peak(50), 0.5806, accuracy: 0.0005, "never under white")
        XCTAssertEqual(try peak(4000, color: .hlg), 0.7518, accuracy: 0.0005, "HLG is on a 1,000-nit display whatever it says")
    }

    // MARK: - Edits

    /// A movie whose edit list starts partway into its media and leaves the end out: the frames it shows, at the times it
    /// shows them.
    func test_anEditListIsKept() throws {
        let original = folder.appendingPathComponent("whole.mov"), edited = folder.appendingPathComponent("edited.mov"), copy = folder.appendingPathComponent("copy.mov")
        try ConvertClip(times: ConvertClip.steady(30, 30, 1)) { $0.color = .hlg; $0.reordering = true }.write(to: original)
        let movie = AVMutableMovie()
        movie.defaultMediaDataStorage = AVMediaDataStorage(url: edited)
        let source = try AssetLoading.loaded(original)
        let track = try XCTUnwrap(movie.addMutableTrack(withMediaType: .video, copySettingsFrom: source.tracks(withMediaType: .video)[0]))
        try track.insertTimeRange(CMTimeRange(start: CMTime(value: 7, timescale: 30), duration: CMTime(value: 12, timescale: 30)),
                                  of: source.tracks(withMediaType: .video)[0], at: .zero, copySampleData: true)
        try movie.writeHeader(to: edited, fileType: .mov, options: .addMovieHeaderToDestination)

        let result = try FileConverter(source: edited, destination: copy).run()
        let read = try ReadClip(copy)
        XCTAssertEqual(result.frames, 12)
        XCTAssertEqual(read.frames.map(\.number), Array(7..<19))
        for (i, frame) in read.frames.enumerated() { XCTAssertEqual(frame.time.seconds, Double(i) / 30, accuracy: 0.0005) }
    }

    /// A picture that starts after its movie does: its frames are where they were.
    func test_aPictureThatStartsLate() throws {
        let steady = ConvertClip.steady(12, 30, 1)
        let clip = ConvertClip(times: (steady.0.map { CMTimeAdd($0, CMTime(value: 3, timescale: 30)) }, CMTime(value: 15, timescale: 30))) { $0.color = .hlg }
        let (_, copy, result) = try made(clip)
        XCTAssertEqual(result.frames, 12)
        XCTAssertEqual(try ConvertCheck.shownTimes(of: AssetLoading.loaded(copy, precise: true)).map(\.seconds), clip.times.map(\.seconds))
    }

    /// macOS's MPEG-2 decoder answers a picture coded a field at a time with a buffer of zeros, which is solid green: that is
    /// a failure, not a copy.
    func test_aDecodersEmptyFrameIsNoPicture() throws {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, 960, 540, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]] as CFDictionary, &made)
        let buffer = try XCTUnwrap(made)
        CVPixelBufferLockBaseAddress(buffer, [])
        for plane in 0..<2 {
            memset(try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(buffer, plane)), 0, CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * CVPixelBufferGetHeightOfPlane(buffer, plane))
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        XCTAssertTrue(FrameConverter.isEmpty(buffer))
        CVPixelBufferLockBaseAddress(buffer, [])
        ConvertClip().fill(buffer, 0, 0, 1, 1, .zero, 1)
        CVPixelBufferUnlockBaseAddress(buffer, [])
        XCTAssertFalse(FrameConverter.isEmpty(buffer), "black isn't nothing")
    }

    // MARK: - Sound

    /// Where the click train sits in a copy against where it was made, in samples: every click on its own sample.
    private func clicks(_ samples: [Float], from start: Int, count: Int) -> [Int] {
        (0..<count).map { k in
            let near = start + k * 24_000
            let from = max(0, near - 400), to = min(samples.count, near + 400)
            return (from..<max(from, to)).first { samples[$0] > 0.45 }.map { $0 - near } ?? 9999
        }
    }

    private func soundOf(_ clip: ConvertClip, line: UInt = #line) throws -> (samples: [Float], result: ConversionResult) {
        let (_, copy, result) = try made(clip)
        let sound = try XCTUnwrap(try ReadClip.sound(copy), "it has sound", line: line)
        XCTAssertEqual(sound.start, 0, "from the start of the picture", line: line)
        let asset = try AssetLoading.loaded(copy)
        let format = asset.tracks(withMediaType: .audio)[0].formatDescriptions[0] as! CMAudioFormatDescription
        let stream = try XCTUnwrap(CMAudioFormatDescriptionGetStreamBasicDescription(format)).pointee
        XCTAssertEqual(stream.mFormatID, kAudioFormatLinearPCM, line: line)
        XCTAssertEqual([Int(stream.mSampleRate), Int(stream.mBitsPerChannel), Int(stream.mChannelsPerFrame)], [48_000, 24, 2], line: line)
        return (sound.samples, result)
    }

    private let second = ConvertClip.steady(30, 30, 1)

    func test_aSoundThatEndsEarlyIsFilledToThePicturesEnd() throws {
        let (samples, result) = try soundOf(ConvertClip(times: second) { $0.color = .hlg; $0.sound = .init(seconds: 0.6) })
        XCTAssertEqual(clicks(samples, from: 0, count: 2), [0, 0], "to the sample")
        XCTAssertEqual(samples.count, 48_000, "to the picture's end")
        XCTAssertTrue(samples[28_800...].allSatisfy { $0 == 0 }, "silence")
        XCTAssertEqual(result.silenceMs, 400)
    }

    func test_aSoundLongerThanThePictureIsKeptWhole() throws {
        let clip = ConvertClip(times: second) { $0.color = .hlg; $0.sound = .init(seconds: 1.4) }
        let (samples, result) = try soundOf(clip)
        XCTAssertEqual(samples.count, 67_200)
        XCTAssertEqual(clicks(samples, from: 0, count: 3), [0, 0, 0])
        XCTAssertEqual(result.silenceMs, 0)
        // One that ends between two frames, in a file that counts only frames, isn't cut to a frame.
        XCTAssertEqual(try soundOf(ConvertClip(times: second) { $0.color = .hlg; $0.sound = .init(seconds: 1.4137) }).samples.count, 67_858, accuracy: 1)
    }

    func test_aSoundThatStartsLateStartsWhereItDid() throws {
        let (samples, _) = try soundOf(ConvertClip(times: second) { $0.color = .hlg; $0.sound = .init(start: 0.25, seconds: 0.75) })
        XCTAssertEqual(clicks(samples, from: 12_000, count: 2), [0, 0])
        XCTAssertTrue(samples[..<12_000].allSatisfy { $0 == 0 })
        XCTAssertEqual(samples.count, 48_000)
    }

    func test_noSoundIsNoSound() throws {
        let (_, copy, result) = try made(ConvertClip(times: second) { $0.color = .hlg })
        XCTAssertNil(try ReadClip.sound(copy))
        XCTAssertEqual(result.silenceMs, 0)
    }

    /// Spec 13 §5, step 4 — a sound macOS can't decode is a failure, never a silent copy.
    func test_aSoundThatCantBeDecodedIsAFailure() throws {
        let original = folder.appendingPathComponent("original.mov"), copy = folder.appendingPathComponent("copy.mov")
        try ConvertClip(times: second) { $0.color = .hlg; $0.sound = .init(seconds: 1, format: kAudioFormatMPEG4AAC) }.write(to: original)
        var bytes = try Data(contentsOf: original)
        // The name of its codec, everywhere the table that describes the track has it.
        XCTAssertNotNil(bytes.range(of: Data("mp4a".utf8)))
        while let place = bytes.range(of: Data("mp4a".utf8), options: .backwards) { bytes.replaceSubrange(place, with: Data("zz9z".utf8)) }
        try bytes.write(to: original)
        XCTAssertThrowsError(try FileConverter(source: original, destination: copy).run()) { XCTAssertTrue("\($0)".contains("sound"), "\($0)") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
    }

    /// Mono, 44.1 kHz, AAC and 5.1: each comes out as the stereo the engine decodes from the original, sample for sample.
    func test_everySoundIsTheOneTheEngineWouldPlay() throws {
        let sounds: [(String, ConvertClip.Sound)] = [
            ("mono", .init(seconds: 1, channels: 1)), ("44.1 kHz", .init(seconds: 1, rate: 44_100)),
            ("AAC", .init(seconds: 1, format: kAudioFormatMPEG4AAC)), ("5.1", .init(seconds: 1, channels: 6, format: kAudioFormatMPEG4AAC)),
        ]
        for (name, sound) in sounds {
            let (samples, _) = try soundOf(ConvertClip(times: second) { $0.color = .hlg; $0.sound = sound })
            let original = try XCTUnwrap(try ReadClip.sound(folder.appendingPathComponent("original.mov")))
            XCTAssertGreaterThan(original.samples.count, 40_000, name)
            XCTAssertGreaterThan(samples.map(abs).max() ?? 0, 0.3, "\(name): it is heard")
            let off = original.samples.indices.map { i -> Float in
                let j = i + original.start
                return j < samples.count ? abs(original.samples[i] - samples[j]) : 0
            }.max() ?? 1
            XCTAssertLessThan(off, 0.0001, "\(name): 24 bits of the same sound in the same place")
        }
    }

    // MARK: - The check (Spec 13 §5, step 4)

    func test_theCheckRefusesACopyThatIsntRight() throws {
        let clip = ConvertClip(times: second) { $0.color = .hlg; $0.sound = .init(seconds: 1) }
        let (original, copy, _) = try made(clip)
        let right = FileConverter.Made(times: clip.times, end: clip.end, soundSamples: 48_000, silenceMs: 0, size: PixelSize(width: 960, height: 540))
        XCTAssertNoThrow(try ConvertCheck.check(right, original: original, converted: copy))
        func refused(_ why: String, _ change: (inout FileConverter.Made) -> Void = { _ in }, copy other: URL? = nil, line: UInt = #line) {
            var made = right
            change(&made)
            XCTAssertThrowsError(try ConvertCheck.check(made, original: original, converted: other ?? copy), why, line: line) { error in
                guard case ConvertError.check = error else { return XCTFail("\(why): \(error)", line: line) }
            }
        }
        refused("a frame the decoder let go") { $0.times.removeLast() }
        refused("a sound that is short") { $0.soundSamples = 49_000 }
        // Copies made from other clips: a frame missing, a frame moved, no sound.
        func other(_ change: (inout ConvertClip) -> Void) throws -> URL {
            var changed = clip
            change(&changed)
            let url = folder.appendingPathComponent("other-\(UUID().uuidString).mov")
            try changed.write(to: url)
            return url
        }
        refused("a frame missing", copy: try other { $0.times.remove(at: 11) })
        refused("a frame moved", copy: try other { $0.times[11] = CMTimeAdd($0.times[11], CMTime(value: 1, timescale: 60)) })
        refused("a sound that is late", copy: try other { $0.sound = .init(start: 0.05, seconds: 0.95) })
        refused("no sound", copy: try other { $0.sound = nil })
        // The last frame's bytes spoiled.
        let spoiled = folder.appendingPathComponent("spoiled.mov")
        try FileManager.default.copyItem(at: copy, to: spoiled)
        let track = try AssetLoading.loaded(spoiled).tracks(withMediaType: .video)[0]
        let cursor = try XCTUnwrap(track.makeSampleCursorAtLastSampleInDecodeOrder())
        let place = cursor.currentSampleStorageRange
        let handle = try FileHandle(forWritingTo: spoiled)
        try handle.seek(toOffset: UInt64(place.offset))
        try handle.write(contentsOf: Data(repeating: 0xFF, count: Int(place.length)))
        try handle.close()
        refused("a last frame that won't decode", copy: spoiled)
    }

    /// A conversion that can't finish leaves nothing.
    func test_aFileThatCantBeConvertedLeavesNothing() throws {
        let junk = folder.appendingPathComponent("junk.mov"), copy = folder.appendingPathComponent("copy.mov")
        try Data("not a movie".utf8).write(to: junk)
        XCTAssertThrowsError(try FileConverter(source: junk, destination: copy).run())
        let whole = folder.appendingPathComponent("whole.mov"), cut = folder.appendingPathComponent("cut.mov")
        try ConvertClip(times: second) { $0.codec = .jpeg }.write(to: whole)
        let gate = ConversionGate()
        gate.end()
        XCTAssertThrowsError(try FileConverter(source: whole, destination: cut, gate: gate).run()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cut.path))
    }

    // MARK: - Real files

    /// Files macOS can read that nobody can make here, by path: `O_CONVERT_FILES`, one a line. Each is converted, checked as
    /// the import checks it, and played by the engine's own decoder. Skipped without it; licensed media stays out of the
    /// repository.
    func test_realFilesConvert() throws {
        guard let list = ProcessInfo.processInfo.environment["O_CONVERT_FILES"] else { throw XCTSkip("O_CONVERT_FILES names no files") }
        for path in list.split(separator: "\n").map(String.init) {
            let source = URL(fileURLWithPath: path), copy = folder.appendingPathComponent("copy.mov")
            let start = Date()
            let result = try FileConverter(source: source, destination: copy).run()
            let read = try ReadClip(copy)
            XCTAssertGreaterThanOrEqual(read.frames.count, result.frames)
            print("\(source.lastPathComponent): \(result.frames) frames, \(read.width)x\(read.height), silence \(result.silenceMs) ms, "
                + String(format: "%.1f s of video in %.1f s", read.end.seconds, Date().timeIntervalSince(start)))
            if let keep = ProcessInfo.processInfo.environment["O_CONVERT_KEEP"] {
                let kept = URL(fileURLWithPath: keep).appendingPathComponent(source.deletingPathExtension().lastPathComponent + ".converted.mov")
                try? FileManager.default.removeItem(at: kept)
                try FileManager.default.copyItem(at: copy, to: kept)
            }
        }
    }
}
