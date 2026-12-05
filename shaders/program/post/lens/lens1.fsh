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

layout(location = 0) out vec4 lens_flare;

/* RENDERTARGETS: 28 */

in vec2 uv;

uniform sampler2D colortex29;

uniform float aspectRatio;

#include "/lib/util/bicubic.glsl"

// Half-float clamp for the flare output.
vec3 clamp_flare_color(vec3 color) {
    return clamp(color, 0.0, 65504.0);
}

vec3 lens_flare_ghosts(vec2 uv) {
    uv = 1.0 - uv;

    vec3 result = vec3(0.0);

    vec2 ghost_dir = (0.5 - uv) * LENS_FLARE_GHOST_SPACE;

    for (int i = 0; i < LENS_FLARE_GHOST_COUNT; ++i) {
        vec2 offset = ghost_dir * vec2(float(i));

        vec2 pos = fract(uv + offset);

        float weight = sqr(1.0 - smoothstep(0.0, 0.75, distance(pos, vec2(0.5))));

        float r = bicubic_filter(colortex29, fract(uv + offset * 1.01) / float(LENS_FLARE_BOKEH_LOD)).r;
        float g = bicubic_filter(colortex29, fract(uv + offset * 1.00) / float(LENS_FLARE_BOKEH_LOD)).g;
        float b = bicubic_filter(colortex29, fract(uv + offset * 0.99) / float(LENS_FLARE_BOKEH_LOD)).b;

        result += vec3(r, g, b) * weight;
    }

#ifdef LENS_FLARE_HALO_TOGGLE
    vec2 halo_uv = uv - 0.5;
    halo_uv.x *= aspectRatio;
    halo_uv.y *= DOF_ANAMORPHIC_STRETCH;
    halo_uv += 0.5;

    vec2 halo_vec = normalize(0.5 - halo_uv) * LENS_FLARE_HALO_RAD;

    float dist = length(0.5 - fract(halo_uv + halo_vec)) / length(vec2(0.5));
    float halo_weight = smoothstep(1.0 - LENS_FLARE_HALO_DEPTH, 1.0, 1.0 - dist);
    halo_weight = sqr(halo_weight);

    if (halo_weight > 0.0) {
        float r = bicubic_filter(colortex29, (halo_uv + halo_vec * 1.01) / float(LENS_FLARE_BOKEH_LOD)).r;
        float g = bicubic_filter(colortex29, (halo_uv + halo_vec * 1.00) / float(LENS_FLARE_BOKEH_LOD)).g;
        float b = bicubic_filter(colortex29, (halo_uv + halo_vec * 0.99) / float(LENS_FLARE_BOKEH_LOD)).b;

        result += vec3(r, g, b) * halo_weight;
    }
#endif

    return result * 1e-3 * LENS_FLARE_INTENSITY;
}

void main() {
    lens_flare = vec4(0.0);

#ifdef LENS_FLARE_TOGGLE
    vec2 lens_coord = uv * 2.0;

    if (clamp(lens_coord, -3e-3, 1.0 + 3e-3) == lens_coord) {
        lens_flare.rgb = clamp_flare_color(lens_flare_ghosts(lens_coord));
    }
#endif
}
