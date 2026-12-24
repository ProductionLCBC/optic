// OEngine — Spec 13 §4, the two passes `oengine convert` makes over a frame: an interlaced one's two fields made one whole
// frame, and a picture's color brought to Rec. 709. They run in the converting process alone, never in a show's frame.
//
// "HDR to Rec. 709 is a pass of the helper's own, in one .metal file, by the published standards": HLG read as BT.2100 has
// it on a 1,000-nit display and PQ as the light it states; white at 203 nits, as BT.2408 sets it; BT.2020 or P3 brought to
// Rec. 709's primaries, a color outside them held at their edge; and BT.2390's curve rolling off the highlights, on the
// brightest of the three primaries, so hue holds.

#include <metal_stdlib>
using namespace metal;

// How the source's codes become light: 0 Rec. 709's curve, 1 sRGB's, 2 HLG, 3 PQ.
constant int kTransfer [[function_constant(20)]];
// The source's primaries: 0 Rec. 709's, 1 BT.2020's, 2 P3's.
constant int kPrimaries [[function_constant(21)]];
// The YCbCr matrix of the source and of the copy: 0 Rec. 709, 1 BT.601, 2 BT.2020.
constant int kMatrixIn [[function_constant(22)]];
constant int kMatrixOut [[function_constant(23)]];

constant bool kHDR = kTransfer >= 2;

struct ConvertUniforms {
    float peak;   // the brightest light the source holds, as PQ's code for it
    float unused0, unused1, unused2;
};

// MARK: - Codes to light and back

// kr and kb of each matrix.
static float2 weights(int matrix) {
    return matrix == 0 ? float2(0.2126, 0.0722) : (matrix == 1 ? float2(0.299, 0.114) : float2(0.2627, 0.0593));
}

/// Y'CbCr, Y' 0 to 1 and chroma about 0, to R'G'B'.
static float3 rgbFrom(float3 ycc, int matrix) {
    float2 k = weights(matrix);
    float r = ycc.x + 2 * (1 - k.x) * ycc.z, b = ycc.x + 2 * (1 - k.y) * ycc.y;
    return float3(r, (ycc.x - k.x * r - k.y * b) / (1 - k.x - k.y), b);
}

static float3 yccFrom(float3 e, int matrix) {
    float2 k = weights(matrix);
    float y = k.x * e.r + (1 - k.x - k.y) * e.g + k.y * e.b;
    return float3(y, (e.b - y) / (2 * (1 - k.y)), (e.r - y) / (2 * (1 - k.x)));
}

/// SMPTE ST 2084, light over 10,000 nits to its code and back.
static float pqCode(float l) {
    float p = pow(max(l, 0.0f), 0.1593017578125f);
    return pow((0.8359375f + 18.8515625f * p) / (1 + 18.6875f * p), 78.84375f);
}
static float pqLight(float e) {
    float p = pow(max(e, 0.0f), 1 / 78.84375f);
    return pow(max(p - 0.8359375f, 0.0f) / (18.8515625f - 18.6875f * p), 1 / 0.1593017578125f);
}

/// HDR codes to display light over 10,000 nits (BT.2100): HLG's scene light through the system gamma of a 1,000-nit
/// display, PQ's as it states it.
static float3 displayLight(float3 e) {
    if (kTransfer == 3) return float3(pqLight(e.x), pqLight(e.y), pqLight(e.z));
    const float a = 0.17883277, b = 1 - 4 * a, c = 0.5 - a * log(4 * a);
    float3 scene = select((exp((e - c) / a) + b) / 12, e * e / 3, e <= 0.5);
    float y = dot(scene, float3(0.2627, 0.6780, 0.0593));
    return scene * pow(max(y, 1e-6f), 0.2f) * 0.1f;
}

/// Light in the source's primaries to Rec. 709's. Each row sums to 1, so white stays white.
static float3 toRec709(float3 l) {
    if (kPrimaries == 1) {
        return float3(dot(l, float3(1.6604910, -0.5876411, -0.0728499)), dot(l, float3(-0.1245505, 1.1328999, -0.0083494)),
                      dot(l, float3(-0.0181508, -0.1005789, 1.1187297)));
    }
    if (kPrimaries == 2) {
        return float3(dot(l, float3(1.2249402, -0.2249402, 0)), dot(l, float3(-0.0420570, 1.0420570, 0)),
                      dot(l, float3(-0.0196376, -0.0786360, 1.0982736)));
    }
    return l;
}

/// BT.2390's roll-off of one level, light over 10,000 nits, from the source's peak to white at 203 nits. Under its knee,
/// about 90 nits, a level comes through as it was.
static float rolledOff(float l, float peak) {
    float white = pqCode(0.0203) / peak;
    if (white >= 1) return l;
    float e = min(pqCode(l) / peak, 1.0f), knee = 1.5 * white - 0.5;
    if (e <= knee) return l;
    float t = (e - knee) / (1 - knee), t2 = t * t, t3 = t2 * t;
    return pqLight(((2 * t3 - 3 * t2 + 1) * knee + (t3 - 2 * t2 + t) * (1 - knee) + (3 * t2 - 2 * t3) * white) * peak);
}

static float3 decoded(float3 e) {
    e = saturate(e);
    if (kTransfer == 1) return select(pow((e + 0.055) / 1.055, 2.4), e / 12.92, e <= 0.04045);
    return select(pow((e + 0.099) / 1.099, 1 / 0.45), e / 4.5, e < 0.081);
}
static float3 encoded(float3 l) {
    if (kTransfer == 1) return select(1.055 * pow(l, 1 / 2.4) - 0.055, l * 12.92, l <= 0.0031308);
    return select(1.099 * pow(l, 0.45) - 0.099, 4.5 * l, l < 0.018);
}

/// One pixel of the source, R'G'B', as Rec. 709 has it. A picture that isn't HDR keeps its own curve, so its grays keep
/// their codes and only its colors move ("`wideColor` takes step 3 alone").
static float3 rec709(float3 e, constant ConvertUniforms &u) {
    if (kHDR) {
        float3 l = max(toRec709(displayLight(saturate(e))), 0);
        float brightest = max3(l.r, l.g, l.b);
        if (brightest > 0) l *= rolledOff(brightest, u.peak) / brightest;
        return encoded(saturate(l / 0.0203));
    }
    if (kPrimaries == 0) return e;
    return encoded(saturate(toRec709(decoded(e))));
}

// MARK: - The color pass

// 10-bit codes sit in the top of 16, so a full 16 bits reads as 1023.984.
constant float kCodes = 1023.984375;

static float3 yccFromCodes(float3 c) {
    return float3((c.x * kCodes - 64) / 876, (c.yz * kCodes - 512) / 896);
}

/// 10-bit 4:2:0, two planes. One thread makes the four luma samples and the one chroma sample of a 2 by 2 block; the
/// source's chroma is read where it is sited, left of its block's middle.
kernel void convertColor(texture2d<float, access::read> y [[texture(0)]],
                         texture2d<float, access::sample> c [[texture(1)]],
                         texture2d<float, access::write> outY [[texture(2)]],
                         texture2d<float, access::write> outC [[texture(3)]],
                         constant ConvertUniforms &u [[buffer(0)]],
                         uint2 at [[thread_position_in_grid]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge, coord::normalized);
    uint2 size = uint2(y.get_width(), y.get_height());
    float2 sum = 0;
    for (uint i = 0; i < 4; i++) {
        uint2 q = at * 2 + uint2(i & 1, i >> 1), from = min(q, size - 1);
        float2 uv = (float2(from) + float2(1.0, 0.5)) / float2(size);
        float3 out = yccFrom(rec709(rgbFrom(yccFromCodes(float3(y.read(from).r, c.sample(s, uv).rg)), kMatrixIn), u), kMatrixOut);
        if (all(q < size)) outY.write(float4((64 + 876 * out.x) / kCodes), q);
        sum += out.yz;
    }
    outC.write(float4((512 + 896 * sum / 4) / kCodes, 0, 0), at);
}

/// 16-bit 4:4:4 with alpha, one plane: alpha, Y', Cb, Cr. The alpha comes through as it was.
kernel void convertColorAlpha(texture2d<float, access::read> in [[texture(0)]],
                              texture2d<float, access::write> out [[texture(1)]],
                              constant ConvertUniforms &u [[buffer(0)]],
                              uint2 at [[thread_position_in_grid]]) {
    float4 p = in.read(at);
    float3 ycc = float3((p.g * 65535 / 256 - 16) / 219, (p.ba * 65535 / 256 - 128) / 224);
    float3 o = yccFrom(rec709(rgbFrom(ycc, kMatrixIn), u), kMatrixOut);
    out.write(float4(p.r, (16 + 219 * o.x) * 256 / 65535, (128 + 224 * o.yz) * 256 / 65535), at);
}

// MARK: - Two fields to one frame

/// Spec 13 §4 — "An interlaced file becomes whole frames at its own frame rate, each made from both its fields." One plane.
/// The lines above and below a pixel are the other field's. Where the two agree, as in anything still, the picture keeps
/// every line; where a line stands out from both its neighbors, which is what a moving edge does when two moments share a
/// frame, it is blended with them a quarter, a half and a quarter, which leaves no comb.
kernel void convertFields(texture2d<float, access::read> in [[texture(0)]],
                          texture2d<float, access::write> out [[texture(1)]],
                          uint2 at [[thread_position_in_grid]]) {
    uint last = in.get_height() - 1;
    float4 here = in.read(at);
    float4 above = in.read(uint2(at.x, at.y == 0 ? min(1u, last) : at.y - 1));
    float4 below = in.read(uint2(at.x, at.y == last ? (last == 0 ? 0 : last - 1) : at.y + 1));
    float4 stands = max((here - above) * (here - below), 0);
    float4 comb = smoothstep(float4(0.0002), float4(0.0016), stands);
    out.write(mix(here, 0.25 * above + 0.5 * here + 0.25 * below, comb), at);
}
