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

// Render targets are declared in the deferred8/9/10 wrappers; Iris parses
// RENDERTARGETS before preprocessing and cannot live inside #if branches
#if defined PROGRAM_SSPT_COMPOSITE
layout(location = 0) out vec3 fragment_color;
#else
layout(location = 0) out vec4 filter_result; // filtered radiance, variance
#endif

in vec2 uv;

// ------------
//   Uniforms
// ------------

uniform float near;
uniform float far;

uniform vec2 view_res;
uniform vec2 taa_offset;

uniform sampler2D depthtex1;

uniform sampler2D colortex19; // emitter color + brightness
uniform sampler2D colortex20; // material albedo for edge stopping
uniform sampler2D colortex22; // sspt filter gbuffer (view normal, sqrt distance)
uniform sampler2D colortex23; // sspt radiance + variance (flip ping-pong)
uniform sampler2D colortex25; // sspt history (radiance, frames)

#if defined PROGRAM_SSPT_COMPOSITE
uniform sampler2D colortex0;  // deferred5 finished color
uniform sampler2D colortex1;  // gbuffer 0 (light levels for purkinje)
uniform sampler2D colortex6;  // ambient occlusion
uniform vec3 sun_dir;
uniform float eye_skylight;
#endif

uniform mat4 gbufferModelView;
uniform mat4 gbufferModelViewInverse;
uniform mat4 gbufferProjection;
uniform mat4 gbufferProjectionInverse;

// ------------
//   Includes
// ------------

#include "/lib/util/lodMod.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/spaceConversion.glsl"
#include "/lib/util/encode.glsl"
#include "/lib/util/color.glsl"

// relies on the buffer flip for the swap
#define SSPT_COLOR_SAMPLER colortex23

#ifndef sspt_filter_size
#define sspt_filter_size 32
#endif

const float albedo_weight_exp = 8.0;

float luminance(vec3 color) {
    return dot(color, vec3(0.2125, 0.7154, 0.0721));
}

ivec2 buffer_size() {
    return textureSize(SSPT_COLOR_SAMPLER, 0);
}

ivec2 clamp_texel(ivec2 texel) {
    return clamp(texel, ivec2(0), buffer_size() - 1);
}

// SSPT buffer texel -> full resolution material buffer texel
ivec2 material_texel(ivec2 texel) {
    ivec2 target_size = textureSize(colortex20, 0);
    vec2 sspt_uv = (vec2(texel) + 0.5) / vec2(buffer_size());
    return min(ivec2(sspt_uv * vec2(target_size)), target_size - 1);
}

// Filter gbuffer: view-space normal and linear view distance
vec4 fetch_gbuffer(ivec2 texel) {
    vec4 value = texelFetch(colortex22, clamp(texel, ivec2(0), buffer_size() - 1), 0);
    return vec4(value.rgb * 2.0 - 1.0, sqr(value.a) * far);
}

// 3x3 gaussian-weighted sigma estimate over the variance channel
float compute_sigma_l(ivec2 texel, float center) {
    const float gauss_kernel[4] = float[4](
        1.0 / 4.0, 1.0 / 8.0,
        1.0 / 8.0, 1.0 / 16.0
    );

    float sum = center * 0.25;

    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            if (x != 0 || y != 0) {
                ivec2 tap = clamp_texel(texel + ivec2(x, y));
                float variance = texelFetch(SSPT_COLOR_SAMPLER, tap, 0).a;
                sum += variance * gauss_kernel[abs(y) * 2 + abs(x)];
            }
        }
    }

    return sqrt(max(sum, 1e-8));
}

vec4 atrous(ivec2 texel, const int size) {
    vec4 center_data = fetch_gbuffer(texel);

    vec4 center_color = texelFetch(SSPT_COLOR_SAMPLER, texel, 0);
    float center_luma = luminance(center_color.rgb);
    vec3 center_albedo = normalize(
        texelFetch(colortex20, material_texel(texel), 0).rgb + vec3(0.01)
    );

    // Pixel age drives how aggressively the filter converges
    float frames = texelFetch(colortex25, clamp(texel, ivec2(0), buffer_size() - 1), 0).a;

    float sigma_bias = (4.0 / max(frames, 1.0)) + 0.25;
    float max_delta = mix(half_pi, tau, clamp01(frames / 32.0));
    float offset = mix(0.04 / (0.5 * sspt_filter_radius), 0.03, clamp01(frames / 32.0));
    float sigma_mul = mix(2.718281828459045, 0.41, clamp01(frames / 16.0));

    float sigma_dist_mul = 2.0 - (1.0 / (1.0 + center_data.a / 64.0));

    float sigma_l = 1.0 / (
        sigma_mul * sspt_filter_strictness * sigma_dist_mul
            * compute_sigma_l(texel, center_color.a)
        + sigma_bias * sigma_dist_mul
    );

    float normal_exp = mix(2.0, 8.0, clamp01(frames / 8.0)) * sspt_filter_normal_exp;

    vec4 total = center_color;
    float total_weight = 1.0;
    float total_variance = center_color.a;
    float total_weight_sq = 1.0;

    const int r = int(sspt_filter_radius);
    for (int y = -r; y <= r; ++y) {
        for (int x = -r; x <= r; ++x) {
            ivec2 p = texel + ivec2(x, y) * size;

            if (x == 0 && y == 0) continue;

            if (any(lessThan(p, ivec2(0))) || any(greaterThanEqual(p, buffer_size()))) {
                continue;
            }

            vec4 current_data = fetch_gbuffer(p);

            vec4 current_color = texelFetch(SSPT_COLOR_SAMPLER, p, 0);
            float current_luma = luminance(current_color.rgb);
            vec3 current_albedo = normalize(
                texelFetch(colortex20, material_texel(p), 0).rgb + vec3(0.01)
            );

            float w = 1.0;

            float dist_lum = abs(center_luma - current_luma);
                dist_lum = sqr(dist_lum) / max(center_luma, offset);
                dist_lum = clamp(dist_lum, 0.0, max_delta);

            float dist_depth = abs(center_data.a - current_data.a) * 4.0;

                w *= pow(max0(dot(center_data.xyz, current_data.xyz)), normal_exp);
                w *= pow(
                    max0(dot(center_albedo, current_albedo)),
                    albedo_weight_exp
                );
                w *= exp(-dist_depth / sqrt(float(size)) - sqrt(dist_lum * sigma_l));

            total += current_color * w * vec4(1.0, 1.0, 1.0, 0.0);
            total_variance += current_color.a * w * w;
            total_weight += w;
            total_weight_sq += w * w;
        }
    }

    return vec4(
        total.rgb / total_weight,
        total_variance / max(total_weight_sq, 1e-8)
    );
}

#if defined PROGRAM_SSPT_COMPOSITE

// ------------
//   Composite
// ------------

void main() {
    // Material color + lit flag, written at the TAAU-scaled resolution
    vec4 material = texelFetch(colortex20, ivec2(gl_FragCoord.xy), 0);

    vec2 sspt_uv = gl_FragCoord.xy / (view_res * taau_render_scale);
    ivec2 center_texel = min(
        ivec2(sspt_uv * vec2(buffer_size())),
        buffer_size() - 1
    );

    // Sky pixels pass through untouched; they carry no material to light
    if (material.a < 0.5) {
        fragment_color = material.rgb;
        return;
    }

    // deferred5 already produced direct + SSS + specular + fog + clouds and
    // emission; only the traced indirect term still needs to be added
    vec3 base_color = texture(colortex0, uv).rgb;

#ifdef sspt_filter
    vec4 sspt = atrous(center_texel, sspt_filter_size);
#else
    // Filtering disabled: d8/d9 do not run, use the accumulated result
    vec4 sspt = texelFetch(colortex23, center_texel, 0);
#endif

    // The variance channel is relative luminance noise; where the result is
    // softened too much the GTAO scalar partially takes over the shadowing.
    // Relative noise reads meaningless in dark pixels, so the hand-off
    // fades out there instead of permanently darkening shadow GI
    float softness = min(clamp01((sspt.a - 0.5) * 0.25), 0.5);
        softness *= smoothstep(0.0, 0.1, luminance(sspt.rgb));

    float ao = texture(colortex6, uv).x;

    vec3 indirect = sspt.rgb * mix(1.0, ao, softness);
    vec3 emission = texelFetch(
        colortex19,
        ivec2(gl_FragCoord.xy),
        0
    ).rgb;

    vec3 final_color = base_color + material.rgb * (indirect + emission);

    vec2 light_levels = unpack_unorm_2x8(texelFetch(
        colortex1,
        min(
            ivec2(gl_FragCoord.xy),
            ivec2(vec2(textureSize(colortex1, 0)) * taau_render_scale) - 1
        ),
        0
    ).w);

    fragment_color = purkinje_shift(final_color, light_levels, sun_dir, eye_skylight);
}

#else

void main() {
    ivec2 texel = ivec2(gl_FragCoord.xy);

    float depth = texelFetch(
        combined_depth_tex,
        min(
            ivec2(uv * vec2(textureSize(combined_depth_tex, 0)) * taau_render_scale),
            ivec2(textureSize(combined_depth_tex, 0)) - 1
        ),
        0
    ).x;

    filter_result = depth < 1.0
        ? atrous(texel, sspt_filter_size)
        : texelFetch(SSPT_COLOR_SAMPLER, texel, 0);
}

#endif
