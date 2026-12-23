/*
====================================================================================================

    Copyright (C) 2026 FourthEcho

    All Rights Reserved unless otherwise explicitly stated.

    By downloading this you have agreed to the license and terms of use.
    These can be found inside the included license-file.

    Violating these terms may be penalized with actions according to the Digital Millennium
    Copyright Act (DMCA), the Information Society Directive and/or similar laws
    depending on your country.

====================================================================================================
*/

#include "/lib/global.glsl"

layout(local_size_x = 16, local_size_y = 16) in;
const ivec3 workGroups = ivec3(2, 2, 1);

#ifdef LOCAL_EXPOSURE
layout(r16f) writeonly uniform image2D local_exposure_tiles;

uniform sampler2D colortex5; // TAA-resolved scene color

uniform vec2 view_res;

#include "/lib/util/color.glsl"
#endif

void main() {
#ifdef LOCAL_EXPOSURE
    ivec2 tile_pos = ivec2(gl_GlobalInvocationID.xy);
    ivec2 tile_res = clamp(ivec2(view_res / 256.0), ivec2(1), ivec2(32));

    // Include a 1-texel border so bicubic filtering at the screen edge clamps
    // cleanly instead of bleeding zeros.
    if (any(greaterThan(tile_pos, min(tile_res, ivec2(31))))) {
        return;
    }

    ivec2 clamped_pos = min(tile_pos, tile_res - 1);
    vec2 tile_uv = (vec2(clamped_pos) + 0.5) / vec2(tile_res);
    vec2 span = 1.0 / vec2(tile_res);

    float luminance = 0.0;
    for (int y = 0; y < 4; ++y) {
        for (int x = 0; x < 4; ++x) {
            vec2 offset = (vec2(float(x), float(y)) + 0.5) * 0.25 - 0.5;
            vec3 rgb = texture(colortex5, tile_uv + offset * span).rgb;
            luminance += dot(max0(rgb), luminance_weights_rec2020);
        }
    }

    imageStore(local_exposure_tiles, tile_pos, vec4(luminance * 0.0625, 0.0, 0.0, 0.0));
#endif
}
