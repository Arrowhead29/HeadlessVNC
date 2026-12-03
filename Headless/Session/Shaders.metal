#include <metal_stdlib>
using namespace metal;

struct QuadVertex {
    float2 position;   // normalized device coordinates
    float2 uv;
};

struct RasterVertex {
    float4 position [[position]];
    float2 uv;
};

vertex RasterVertex quad_vertex(uint vid [[vertex_id]],
                                constant QuadVertex *vertices [[buffer(0)]]) {
    RasterVertex out;
    out.position = float4(vertices[vid].position, 0.0, 1.0);
    out.uv = vertices[vid].uv;
    return out;
}

// Remote screen: the 4th byte from the server is padding, so force opaque.
fragment float4 screen_fragment(RasterVertex in [[stage_in]],
                                texture2d<float> tex [[texture(0)]],
                                sampler s [[sampler(0)]]) {
    return float4(tex.sample(s, in.uv).rgb, 1.0);
}

// Cursor: premultiplied BGRA with real alpha.
fragment float4 cursor_fragment(RasterVertex in [[stage_in]],
                                texture2d<float> tex [[texture(0)]],
                                sampler s [[sampler(0)]]) {
    return tex.sample(s, in.uv);
}
