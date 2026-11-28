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

layout(location = 0) out vec3 min_color;
layout(location = 1) out vec3 max_color;

/* RENDERTARGETS: 1,2 */

in vec2 uv;

uniform sampler2D colortex0;
uniform vec2 view_res;

#include "/lib/util/color.glsl"

vec3 min_of(vec3 a, vec3 b, vec3 c, vec3 d, vec3 f) {
    return min(a, min(b, min(c, min(d, f))));
}

vec3 max_of(vec3 a, vec3 b, vec3 c, vec3 d, vec3 f) {
    return max(a, max(b, max(c, max(d, f))));
}

// Invertible tonemapping operator (Reinhard) applied before blending the
// current and previous frames Improves the appearance of emissive objects
vec3 reinhard(vec3 rgb) { return rgb / (rgb + 1.0); }

void main() {
    ivec2 source_max = textureSize(colortex0, 0) - ivec2(1);
    vec2 active_size = view_res * taau_render_scale;
    ivec2 active_max = min(
        max(ivec2(floor(active_size - 0.5)), ivec2(0)),
        source_max
    );
    ivec2 texel = clamp(ivec2(gl_FragCoord.xy), ivec2(0), active_max);

    // Fetch the 3x3 neighbourhood inside the rendered TAAU viewport only.
    // The rest of the full-size texture is cleared, not part of this frame's
    // low-resolution scene, and must not enter the clipping bounds.
    ivec2 p_a = clamp(texel + ivec2(-1, 1), ivec2(0), active_max);
    ivec2 p_b = clamp(texel + ivec2(0, 1), ivec2(0), active_max);
    ivec2 p_c = clamp(texel + ivec2(1, 1), ivec2(0), active_max);
    ivec2 p_d = clamp(texel + ivec2(-1, 0), ivec2(0), active_max);
    ivec2 p_e = clamp(texel, ivec2(0), active_max);
    ivec2 p_f = clamp(texel + ivec2(1, 0), ivec2(0), active_max);
    ivec2 p_g = clamp(texel + ivec2(-1, -1), ivec2(0), active_max);
    ivec2 p_h = clamp(texel + ivec2(0, -1), ivec2(0), active_max);
    ivec2 p_i = clamp(texel + ivec2(1, -1), ivec2(0), active_max);

    vec3 a = texelFetch(colortex0, p_a, 0).rgb;
    vec3 b = texelFetch(colortex0, p_b, 0).rgb;
    vec3 c = texelFetch(colortex0, p_c, 0).rgb;
    vec3 d = texelFetch(colortex0, p_d, 0).rgb;
    vec3 e = texelFetch(colortex0, p_e, 0).rgb;
    vec3 f = texelFetch(colortex0, p_f, 0).rgb;
    vec3 g = texelFetch(colortex0, p_g, 0).rgb;
    vec3 h = texelFetch(colortex0, p_h, 0).rgb;
    vec3 i = texelFetch(colortex0, p_i, 0).rgb;

    // Convert to YCoCg
    a = rgb_to_ycocg(reinhard(a));
    b = rgb_to_ycocg(reinhard(b));
    c = rgb_to_ycocg(reinhard(c));
    d = rgb_to_ycocg(reinhard(d));
    e = rgb_to_ycocg(reinhard(e));
    f = rgb_to_ycocg(reinhard(f));
    g = rgb_to_ycocg(reinhard(g));
    h = rgb_to_ycocg(reinhard(h));
    i = rgb_to_ycocg(reinhard(i));

    // Soft minimum and maximum ("Hybrid Reconstruction Antialiasing")
    //        b         a b c
    // (min d e f + min d e f) / 2
    //        h         g h i
    min_color = min_of(b, d, e, f, h);
    min_color += min_of(min_color, a, c, g, i);
    min_color *= 0.5;

    max_color = max_of(b, d, e, f, h);
    max_color += max_of(max_color, a, c, g, i);
    max_color *= 0.5;

    min_color = min_color * 0.5 + 0.5;
    max_color = max_color * 0.5 + 0.5;
}

//----------------------------------------------------------------------------//
