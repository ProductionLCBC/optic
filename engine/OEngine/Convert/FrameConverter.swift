// OEngine — Spec 13 §4, one frame made right: its fields, its size, its color and its turn.

import CoreVideo
import Foundation
import Metal
import OCore
import VideoToolbox

/// What went wrong with a conversion, in words for the engine's log. The
/// engine only needs to know that it failed (Spec 13 §5, When it fails).
public enum ConvertError: Error, CustomStringConvertible {
    case noPicture
    case reading(String)
    case writing(String)
    case picture(String)
    case check(String)

    public var description: String {
        switch self {
        case .noPicture: return "it has no video that can be read"
        case .reading(let why): return "reading it: \(why)"
        case .writing(let why): return "writing the new file: \(why)"
        case .picture(let why): return "making a frame: \(why)"
        case .check(let why): return "the new file isn't right: \(why)"
        }
    }
}

/// Spec 13 §4 — what each frame goes through, in this order and only where it
/// needs it: two fields made one whole frame; the size, with square pixels and
/// without the edges the file leaves out; the color brought to Rec. 709; and
/// the turn. In `oengine convert` alone, on its own GPU queue.
final class FrameConverter {
    let video: VideoDescription
    /// What the reader is asked for: 10-bit 4:2:0; 4:2:2 where two fields are
    /// to be told apart, since a line of 4:2:0 color belongs to both; and
    /// 16-bit 4:4:4 where there is alpha.
    let readFormat: OSType
    /// What the encoder is given.
    let writeFormat: OSType
    /// Spec 13 §4 — "Rec. 709 ... tagged so". The engine reads a picture of
    /// 720 by 576 or less with BT.601's matrix whatever its tags say (Spec 4
    /// §7), so one that small is written with it, and tagged so.
    let matrix: ColorMatrix

    private struct Uniforms {
        var peak: Float
        var unused: SIMD3<Float> = .zero
    }

    private let queue: MTLCommandQueue
    private let textures: CVMetalTextureCache
    private var fieldsPipeline: MTLComputePipelineState?
    private var colorPipeline: MTLComputePipelineState?
    private var uniforms: Uniforms?
    private var scaler: VTPixelTransferSession?
    private var turner: VTPixelRotationSession?
    private var pools: [String: CVPixelBufferPool] = [:]

    init(video: VideoDescription, device: MTLDevice? = MTLCreateSystemDefaultDevice()) throws {
        guard let device, let queue = device.makeCommandQueue() else { throw ConvertError.picture("this Mac has no GPU to make the color with") }
        self.video = video
        self.queue = queue
        queue.label = "o.convert"
        writeFormat = video.hasAlpha ? kCVPixelFormatType_4444AYpCbCr16 : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        readFormat = video.interlaced && !video.hasAlpha ? kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange : writeFormat
        let target = video.target
        matrix = VideoDescription.enginesMatrix(width: target.width, height: target.height)
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
        guard let cache else { throw ConvertError.picture("no texture cache") }
        textures = cache

        let library = try MetalBackend.shaderLibrary(device: device)
        if video.interlaced { fieldsPipeline = try Self.pipeline(library, "convertFields") }
        let color = Self.color(of: video, matrix: matrix)
        if let color {
            let constants = MTLFunctionConstantValues()
            for (index, value) in [(20, color.transfer), (21, color.primaries), (22, Self.code(color.matrix)), (23, Self.code(matrix))] {
                var value = Int32(value)
                constants.setConstantValue(&value, type: .int, index: index)
            }
            colorPipeline = try Self.pipeline(library, video.hasAlpha ? "convertColorAlpha" : "convertColor", constants)
        }
        if video.turn != 0 || video.mirrored { turner = try Self.rotation(turn: video.turn, mirrored: video.mirrored) }
        if readFormat != writeFormat { scaler = try Self.scaling() }
    }

    // MARK: - What the color pass has to do

    /// How the picture's color is stored, by the shader's numbers, or nil
    /// when it is Rec. 709 already and only its tags are written.
    static func color(of video: VideoDescription, matrix: ColorMatrix) -> (transfer: Int, primaries: Int, matrix: ColorMatrix)? {
        let hdr = video.transfer?.isHDR == true
        let transfer = video.transfer == .hlg ? 2 : video.transfer == .pq ? 3 : video.isSRGB ? 1 : 0
        // An HDR file that doesn't say its primaries has BT.2020's, as BT.2100 has it.
        let primaries = video.primaries == .p3 ? 2 : video.primaries == .bt2020 || (hdr && video.primaries == nil) ? 1 : 0
        // One that doesn't say its matrix is read as the engine would read it.
        let stored = video.matrix ?? (hdr ? .bt2020 : VideoDescription.enginesMatrix(width: video.width, height: video.height))
        guard hdr || primaries != 0 || stored != matrix else { return nil }
        return (transfer, primaries, stored)
    }

    private static func code(_ matrix: ColorMatrix) -> Int {
        switch matrix {
        case .bt709: return 0
        case .bt601: return 1
        case .bt2020: return 2
        }
    }

    /// Spec 13 §4 — "HLG is read as BT.2100 has it on a 1,000-nit display; PQ
    /// is read as the light it states, its peak from the file's own MaxCLL, or
    /// 1,000 nits without one", as PQ's code for it. A MaxCLL past what PQ can
    /// say, or under white, is held to those.
    static func peakCode(of video: VideoDescription, frame: CVPixelBuffer?) -> Float {
        var nits = 1000.0
        if video.transfer == .pq {
            let own = frame.flatMap { CVBufferCopyAttachment($0, kCVImageBufferContentLightLevelInfoKey, nil) as? Data }
            nits = video.maxCLL ?? own.flatMap(VideoDescription.maxCLL) ?? 1000
        }
        let p = pow(min(10_000, max(203, nits)) / 10_000, 0.1593017578125)
        return Float(pow((0.8359375 + 18.8515625 * p) / (1 + 18.6875 * p), 78.84375))
    }

    // MARK: - One frame

    /// Whether a decoder said it had a frame and gave a buffer of nothing but
    /// zeros, as macOS's MPEG-2 decoder does with pictures coded a field at a
    /// time. No picture has them, in video range: black is 64 and no color is
    /// 512. It would come out solid green.
    static func isEmpty(_ picture: CVPixelBuffer) -> Bool {
        guard CVPixelBufferGetPlaneCount(picture) == 2, CVPixelBufferLockBaseAddress(picture, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        for plane in 0..<2 {
            guard let base = CVPixelBufferGetBaseAddressOfPlane(picture, plane) else { return false }
            let height = CVPixelBufferGetHeightOfPlane(picture, plane), row = CVPixelBufferGetBytesPerRowOfPlane(picture, plane)
            let width = CVPixelBufferGetWidthOfPlane(picture, plane) * (plane == 0 ? 2 : 4)
            for y in stride(from: 0, to: height, by: max(1, height / 16)) {
                let line = base + y * row
                for x in stride(from: 0, to: width - 1, by: max(2, width / 32 * 2)) where line.load(fromByteOffset: x & ~1, as: UInt16.self) != 0 { return false }
            }
        }
        return true
    }

    func convert(_ image: CVPixelBuffer) throws -> CVPixelBuffer {
        var picture = image
        if let fieldsPipeline {
            let out = try buffer(readFormat, CVPixelBufferGetWidth(picture), CVPixelBufferGetHeight(picture))
            for plane in 0..<max(1, CVPixelBufferGetPlaneCount(picture)) {
                try run(fieldsPipeline, [texture(picture, plane), texture(out, plane)], over: picture, plane: plane)
            }
            CVBufferPropagateAttachments(picture, out)
            picture = out
        }
        let (width, height) = video.unturnedTarget
        // A file may change its picture's size partway: each frame is made the size of the new one.
        if scaler == nil, CVPixelBufferGetWidth(picture) != width || CVPixelBufferGetHeight(picture) != height { scaler = try Self.scaling() }
        if let scaler {
            let out = try buffer(writeFormat, width, height)
            let status = VTPixelTransferSessionTransferImage(scaler, from: picture, to: out)
            guard status == noErr else { throw ConvertError.picture("scaling, \(status)") }
            picture = out
        }
        if let colorPipeline {
            if uniforms == nil { uniforms = Uniforms(peak: Self.peakCode(of: video, frame: image)) }
            let out = try buffer(writeFormat, CVPixelBufferGetWidth(picture), CVPixelBufferGetHeight(picture))
            if video.hasAlpha {
                try run(colorPipeline, [texture(picture, 0), texture(out, 0)], over: picture, plane: 0)
            } else {
                // One thread for each 2 by 2 block: over the color's plane.
                try run(colorPipeline, [texture(picture, 0), texture(picture, 1), texture(out, 0), texture(out, 1)], over: picture, plane: 1)
            }
            picture = out
        }
        if let turner {
            let out = try buffer(writeFormat, video.target.width, video.target.height)
            let status = VTPixelRotationSessionRotateImage(turner, picture, out)
            guard status == noErr else { throw ConvertError.picture("turning, \(status)") }
            picture = out
        }
        tag(picture)
        return picture
    }

    /// Spec 13 §4, Color — "Rec. 709, video range, tagged so".
    private func tag(_ picture: CVPixelBuffer) {
        CVBufferSetAttachment(picture, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(picture, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(picture, kCVImageBufferYCbCrMatrixKey, matrix == .bt601 ? kCVImageBufferYCbCrMatrix_ITU_R_601_4 : kCVImageBufferYCbCrMatrix_ITU_R_709_2,
                              .shouldPropagate)
        for key in [kCVImageBufferMasteringDisplayColorVolumeKey, kCVImageBufferContentLightLevelInfoKey, kCVImageBufferPixelAspectRatioKey,
                    kCVImageBufferCleanApertureKey, kCVImageBufferFieldCountKey, kCVImageBufferFieldDetailKey] {
            CVBufferRemoveAttachment(picture, key)
        }
    }

    // MARK: - The GPU

    private static func pipeline(_ library: MTLLibrary, _ name: String, _ constants: MTLFunctionConstantValues = MTLFunctionConstantValues()) throws
        -> MTLComputePipelineState {
        do {
            return try library.device.makeComputePipelineState(function: try library.makeFunction(name: name, constantValues: constants))
        } catch {
            throw ConvertError.picture("\(name): \(error)")
        }
    }

    /// A plane of a buffer as a texture, held until the GPU is done with it.
    private func texture(_ buffer: CVPixelBuffer, _ plane: Int) throws -> CVMetalTexture {
        let planar = CVPixelBufferIsPlanar(buffer)
        let format: MTLPixelFormat = !planar ? .rgba16Unorm : plane == 0 ? .r16Unorm : .rg16Unorm
        var made: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, textures, buffer, [kCVMetalTextureUsage: MTLTextureUsage([.shaderRead, .shaderWrite]).rawValue] as CFDictionary,
                                                  format, planar ? CVPixelBufferGetWidthOfPlane(buffer, plane) : CVPixelBufferGetWidth(buffer),
                                                  planar ? CVPixelBufferGetHeightOfPlane(buffer, plane) : CVPixelBufferGetHeight(buffer), plane, &made)
        guard let made, CVMetalTextureGetTexture(made) != nil else { throw ConvertError.picture("no texture for a \(CVPixelBufferGetWidth(buffer)) by \(CVPixelBufferGetHeight(buffer)) frame") }
        return made
    }

    private func run(_ pipeline: MTLComputePipelineState, _ held: [CVMetalTexture], over buffer: CVPixelBuffer, plane: Int) throws {
        guard let commands = queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else { throw ConvertError.picture("the GPU gave no work") }
        encoder.setComputePipelineState(pipeline)
        for (index, texture) in held.enumerated() { encoder.setTexture(CVMetalTextureGetTexture(texture), index: index) }
        var uniforms = uniforms ?? Uniforms(peak: 1)
        encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        let planar = CVPixelBufferIsPlanar(buffer)
        let grid = MTLSize(width: planar ? CVPixelBufferGetWidthOfPlane(buffer, plane) : CVPixelBufferGetWidth(buffer),
                           height: planar ? CVPixelBufferGetHeightOfPlane(buffer, plane) : CVPixelBufferGetHeight(buffer), depth: 1)
        encoder.dispatchThreads(grid, threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { throw ConvertError.picture("the GPU: \(error)") }
    }

    // MARK: - Buffers and sessions

    private func buffer(_ format: OSType, _ width: Int, _ height: Int) throws -> CVPixelBuffer {
        let key = "\(format) \(width) \(height)"
        if pools[key] == nil {
            var pool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, [
                kCVPixelBufferPixelFormatTypeKey: format, kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
                kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any],
            ] as [CFString: Any] as CFDictionary, &pool)
            pools[key] = pool
        }
        var made: CVPixelBuffer?
        if let pool = pools[key] { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) }
        guard let made else { throw ConvertError.picture("no memory for a \(width) by \(height) frame") }
        return made
    }

    /// Spec 13 §4 — square pixels, "whole frames", no side over 4096: the
    /// file's own picture area, scaled to fill the new one, averaged where it
    /// shrinks. Its color is left as it is; the color pass has that.
    private static func scaling() throws -> VTPixelTransferSession {
        var made: VTPixelTransferSession?
        VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &made)
        guard let made else { throw ConvertError.picture("nothing to scale with") }
        VTSessionSetProperty(made, key: kVTPixelTransferPropertyKey_ScalingMode, value: kVTScalingMode_CropSourceToCleanAperture)
        VTSessionSetProperty(made, key: kVTPixelTransferPropertyKey_DownsamplingMode, value: kVTDownsamplingMode_Average)
        return made
    }

    private static func rotation(turn: Int, mirrored: Bool) throws -> VTPixelRotationSession {
        var made: VTPixelRotationSession?
        VTPixelRotationSessionCreate(nil, &made)
        guard let made else { throw ConvertError.picture("nothing to turn with") }
        let turns: [Int: CFString] = [0: kVTRotation_0, 90: kVTRotation_CW90, 180: kVTRotation_180, 270: kVTRotation_CCW90]
        VTSessionSetProperty(made, key: kVTPixelRotationPropertyKey_Rotation, value: turns[turn] ?? kVTRotation_0)
        // "true will apply a horizontal flip after the rotation", as `VideoDescription.turn` reads it.
        if mirrored { VTSessionSetProperty(made, key: kVTPixelRotationPropertyKey_FlipHorizontalOrientation, value: kCFBooleanTrue) }
        return made
    }
}
