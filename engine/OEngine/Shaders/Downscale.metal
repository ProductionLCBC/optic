// OEngine — Spec 4 §10, the preview and multiviewer aux pass: "Aux passes
// downscale the stack textures into small BGRA8 sRGB textures at most 30 times
// a second, backed by IOSurfaces." Spec 4 §10 again for thumbnails, which pass
// through here at 1:1 to land in the same texture kind. A box filter: every
// target pixel is the mean of the block of source pixels it covers, in linear
// light; the sRGB-typed target encodes on write. Spec 4 §16, Area 21's fixes
// (added 2026-12-21): "Previews and channel pictures read their source pixels
// in pairs and come out each block's mean within one code value": one linear
// read at the edge two neighbors share weighs each a half, so a block of 4 by 4
// takes four reads, not sixteen.

#include <metal_stdlib>
using namespace metal;

struct DownscaleUniforms {
    float4 taps;   // taps across, taps down, source texel width, source texel height
};

struct VertexOut {
    float4 position [[position]];
    float2 uv;
};

vertex VertexOut downscaleVertex(uint id [[vertex_id]]) {
    float2 positions[3] = { float2(-1, -1), float2(3, -1), float2(-1, 3) };
    VertexOut out;
    out.position = float4(positions[id], 0, 1);
    out.uv = float2((positions[id].x + 1) * 0.5, 1 - (positions[id].y + 1) * 0.5);
    return out;
}

fragment float4 downscaleFragment(VertexOut in [[stage_in]],
                                  texture2d<float> source [[texture(0)]],
                                  constant DownscaleUniforms &u [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge, coord::normalized);
    int across = max(1, int(u.taps.x));
    int down = max(1, int(u.taps.y));
    float2 texel = u.taps.zw;
    // The target pixel's center maps to the center of its source block; step back to the block's first texel center,
    // and from there to the first texel itself, counted in whole texels.
    float2 origin = in.uv - float2(across - 1, down - 1) * 0.5 * texel;
    float2 first = floor(origin / texel);
    // Two neighbors are read at the edge they share, where the linear filter weighs each a half, and count twice; an
    // odd last one is read at its own center and counts once. The edge clamps as a read of each would.
    float4 sum = float4(0);
    float total = 0;
    for (int y = 0; y < down; y += 2) {
        bool pairY = y + 1 < down;
        float weightY = pairY ? 2.0 : 1.0;
        float v = (first.y + float(y) + (pairY ? 1.0 : 0.5)) * texel.y;
        for (int x = 0; x < across; x += 2) {
            bool pairX = x + 1 < across;
            float weightX = pairX ? 2.0 : 1.0;
            float h = (first.x + float(x) + (pairX ? 1.0 : 0.5)) * texel.x;
            sum += weightX * weightY * source.sample(s, float2(h, v));
            total += weightX * weightY;
        }
    }
    return sum / total;
}
