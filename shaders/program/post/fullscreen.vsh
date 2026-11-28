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

out vec2 uv;

#ifdef BLOOM_TILE_PASS
#define bloom_tile_scale(i) 0.5 * exp2(-(i))
#define bloom_tile_offset(i) \
    vec2(1.0 - exp2(-(i)), float((i) & 1) * (1.0 - 0.5 * exp2(-(i))))

const float tile_scale = bloom_tile_scale(BLOOM_TILE_INDEX);
const vec2 tile_offset = bloom_tile_offset(BLOOM_TILE_INDEX);
#endif

void main() {
    uv = gl_MultiTexCoord0.xy;

#ifdef BLOOM_TILE_PASS
    vec2 vertex_pos = gl_Vertex.xy * tile_scale + tile_offset;
#elif defined PRE_SCALED
    vec2 vertex_pos = gl_Vertex.xy * taau_render_scale;
#else
    vec2 vertex_pos = gl_Vertex.xy;
#endif

    gl_Position = vec4(vertex_pos * 2.0 - 1.0, 0.0, 1.0);
}
