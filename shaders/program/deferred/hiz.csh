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
const ivec3 workGroups = ivec3(16, 8, 1);

#ifdef sspt_enabled
layout(rg32f) writeonly uniform image2D hiz_depth_pyramid;

uniform sampler2D depthtex1;

uniform float near;
uniform float far;
uniform mat4 gbufferProjection;
uniform mat4 gbufferProjectionInverse;

#include "/lib/util/lodMod.glsl"
#include "/lib/util/math.glsl"

// Packed min/max-depth Hi-Z atlas (384 x 128), based on Uludag (2014) "Hi-Z Screen-Space Cone-Traced Reflections" (GPU Pro 5):
// Level 0: 256 x 128 at (0,   0)
// Level 1: 128 x  64 at (256, 0)
// Level 2:  64 x  32 at (256, 64)
// Level 3:  32 x  16 at (256, 96)
// Level 4:  16 x   8 at (256, 112)
shared float s_depth_min[16][16];
shared float s_depth_max[16][16];
#endif

void main() {
#ifdef sspt_enabled
    ivec2 cell = ivec2(gl_GlobalInvocationID.xy);
    ivec2 local = ivec2(gl_LocalInvocationID.xy);
    ivec2 group = ivec2(gl_WorkGroupID.xy);

    ivec2 full_size = textureSize(combined_depth_tex, 0);
    ivec2 active_size = clamp(
        ivec2(ceil(vec2(full_size) * taau_render_scale)),
        ivec2(1),
        full_size
    );

    vec2 uv_min = vec2(cell) / vec2(256.0, 128.0);
    vec2 uv_max = vec2(cell + 1) / vec2(256.0, 128.0);
    vec2 px_min = uv_min * vec2(active_size);
    vec2 px_max = max(uv_max * vec2(active_size) - 1.0, px_min);

    // Conservative 4x4 stratified min/max-depth reduction for level 0
    float min_depth = 1.0;
    float max_depth = 0.0;
    for (int y = 0; y < 4; ++y) {
        float ty = (float(y) + 0.5) * 0.25;
        int py = clamp(int(mix(px_min.y, px_max.y, ty)), 0, active_size.y - 1);
        for (int x = 0; x < 4; ++x) {
            float tx = (float(x) + 0.5) * 0.25;
            int px = clamp(int(mix(px_min.x, px_max.x, tx)), 0, active_size.x - 1);
            float d = texelFetch(combined_depth_tex, ivec2(px, py), 0).x;
            min_depth = min(min_depth, d);
            max_depth = max(max_depth, d);
        }
    }

    s_depth_min[local.y][local.x] = min_depth;
    s_depth_max[local.y][local.x] = max_depth;
    imageStore(hiz_depth_pyramid, cell, vec4(min_depth, max_depth, 0.0, 0.0));
    barrier();

    // Level 1: 128 x 64 at (256, 0)
    if (local.x < 8 && local.y < 8) {
        int sx = local.x * 2;
        int sy = local.y * 2;
        float dmin = min(
            min(s_depth_min[sy][sx], s_depth_min[sy][sx + 1]),
            min(s_depth_min[sy + 1][sx], s_depth_min[sy + 1][sx + 1])
        );
        float dmax = max(
            max(s_depth_max[sy][sx], s_depth_max[sy][sx + 1]),
            max(s_depth_max[sy + 1][sx], s_depth_max[sy + 1][sx + 1])
        );
        s_depth_min[local.y][local.x] = dmin;
        s_depth_max[local.y][local.x] = dmax;
        imageStore(hiz_depth_pyramid, ivec2(256, 0) + group * 8 + local, vec4(dmin, dmax, 0.0, 0.0));
    }
    barrier();

    // Level 2: 64 x 32 at (256, 64)
    if (local.x < 4 && local.y < 4) {
        int sx = local.x * 2;
        int sy = local.y * 2;
        float dmin = min(
            min(s_depth_min[sy][sx], s_depth_min[sy][sx + 1]),
            min(s_depth_min[sy + 1][sx], s_depth_min[sy + 1][sx + 1])
        );
        float dmax = max(
            max(s_depth_max[sy][sx], s_depth_max[sy][sx + 1]),
            max(s_depth_max[sy + 1][sx], s_depth_max[sy + 1][sx + 1])
        );
        s_depth_min[local.y][local.x] = dmin;
        s_depth_max[local.y][local.x] = dmax;
        imageStore(hiz_depth_pyramid, ivec2(256, 64) + group * 4 + local, vec4(dmin, dmax, 0.0, 0.0));
    }
    barrier();

    // Level 3: 32 x 16 at (256, 96)
    if (local.x < 2 && local.y < 2) {
        int sx = local.x * 2;
        int sy = local.y * 2;
        float dmin = min(
            min(s_depth_min[sy][sx], s_depth_min[sy][sx + 1]),
            min(s_depth_min[sy + 1][sx], s_depth_min[sy + 1][sx + 1])
        );
        float dmax = max(
            max(s_depth_max[sy][sx], s_depth_max[sy][sx + 1]),
            max(s_depth_max[sy + 1][sx], s_depth_max[sy + 1][sx + 1])
        );
        s_depth_min[local.y][local.x] = dmin;
        s_depth_max[local.y][local.x] = dmax;
        imageStore(hiz_depth_pyramid, ivec2(256, 96) + group * 2 + local, vec4(dmin, dmax, 0.0, 0.0));
    }
    barrier();

    // Level 4: 16 x 8 at (256, 112)
    if (local.x == 0 && local.y == 0) {
        float dmin = min(
            min(s_depth_min[0][0], s_depth_min[0][1]),
            min(s_depth_min[1][0], s_depth_min[1][1])
        );
        float dmax = max(
            max(s_depth_max[0][0], s_depth_max[0][1]),
            max(s_depth_max[1][0], s_depth_max[1][1])
        );
        imageStore(hiz_depth_pyramid, ivec2(256, 112) + group, vec4(dmin, dmax, 0.0, 0.0));
    }
#endif
}
