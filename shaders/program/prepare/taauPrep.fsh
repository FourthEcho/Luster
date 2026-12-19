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

#include "/lib/util/color.glsl"

vec3 min_of(vec3 a, vec3 b, vec3 c, vec3 d, vec3 f) {
    return min(a, min(b, min(c, min(d, f))));
}

vec3 max_of(vec3 a, vec3 b, vec3 c, vec3 d, vec3 f) {
    return max(a, max(b, max(c, max(d, f))));
}

vec3 reinhard(vec3 rgb) { return rgb / (rgb + 1.0); }

void main() {
    ivec2 texel = ivec2(gl_FragCoord.xy);
    ivec2 source_size = textureSize(colortex0, 0);
    ivec2 active_size = clamp(
        ivec2(ceil(vec2(source_size) * taau_render_scale - 0.5)),
        ivec2(1),
        source_size
    );
    ivec2 max_texel = active_size - ivec2(1);

    // Fetch 3x3 neighborhood
    // a b c
    // d e f
    // g h i
    ivec2 p_a = clamp(texel + ivec2(-1, 1), ivec2(0), max_texel);
    ivec2 p_b = clamp(texel + ivec2(0, 1), ivec2(0), max_texel);
    ivec2 p_c = clamp(texel + ivec2(1, 1), ivec2(0), max_texel);
    ivec2 p_d = clamp(texel + ivec2(-1, 0), ivec2(0), max_texel);
    ivec2 p_f = clamp(texel + ivec2(1, 0), ivec2(0), max_texel);
    ivec2 p_g = clamp(texel + ivec2(-1, -1), ivec2(0), max_texel);
    ivec2 p_h = clamp(texel + ivec2(0, -1), ivec2(0), max_texel);
    ivec2 p_i = clamp(texel + ivec2(1, -1), ivec2(0), max_texel);

    vec3 a = texelFetch(colortex0, p_a, 0).rgb;
    vec3 b = texelFetch(colortex0, p_b, 0).rgb;
    vec3 c = texelFetch(colortex0, p_c, 0).rgb;
    vec3 d = texelFetch(colortex0, p_d, 0).rgb;
    vec3 e = texelFetch(colortex0, texel, 0).rgb;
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

    // Soft minimum and maximum
    //        b         a b c
    // (min d e f + min d e f) / 2
    //        h         g h i
    min_color = min_of(b, d, e, f, h);
    min_color += min_of(min_color, a, c, g, i);
    min_color *= 0.5;

    max_color = max_of(b, d, e, f, h);
    max_color += max_of(max_color, a, c, g, i);
    max_color *= 0.5;

    // Variance clipping bounds tightened against soft min/max in YCoCg space
    vec3 mean = (a + b + c + d + e + f + g + h + i) * (1.0 / 9.0);
    vec3 moment2 = (
        a * a + b * b + c * c +
        d * d + e * e + f * f +
        g * g + h * h + i * i
    ) * (1.0 / 9.0);
    vec3 stddev = sqrt(max(moment2 - mean * mean, vec3(0.0)));
    const float gamma = 1.25;

    min_color = max(min_color, mean - gamma * stddev);
    max_color = min(max_color, mean + gamma * stddev);

    min_color = min_color * 0.5 + 0.5;
    max_color = max_color * 0.5 + 0.5;
}
