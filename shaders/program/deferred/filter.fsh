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

// Render targets are declared in the deferred8-13 wrappers; Iris parses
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

uniform sampler2D colortex19; // emitter radiance + material roughness
uniform sampler2D colortex20; // material albedo + diffuse weight
uniform sampler2D colortex22; // sspt filter gbuffer (view normal, sqrt distance)
uniform sampler2D colortex23; // sspt radiance + variance (flip ping-pong)
uniform sampler2D colortex25; // sspt history (radiance, frames)

#if defined PROGRAM_SSPT_COMPOSITE
uniform sampler2D colortex0;  // deferred5 finished color
uniform sampler2D colortex1;  // gbuffer 0 (light levels for purkinje, fallback normal)
#ifdef NORMAL_MAPPING
uniform sampler2D colortex2;  // gbuffer 1 (normal-mapped normal)
#endif
#ifdef DSSAO_ENABLED
uniform sampler2D colortex6;  // ambient lighting data (AO, sss, bent normal)
uniform sampler2D colortex14; // AO history data (reversed depth, age)
#endif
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
#define sspt_filter_size 1
#endif

const float albedo_weight_exp = 8.0;

float luminance(vec3 color) {
    return dot(color, vec3(0.2125, 0.7154, 0.0721));
}

ivec2 buffer_size() {
    // SSPT passes draw a fullscreen quad across the whole half-res buffer even
    // when the scene itself occupies the TAAU-scaled bottom-left region.
    // Scaling by taau_render_scale here would shrink the sampling/clamping
    // domain and break reprojection history below 1.00 render scale.
    return max(textureSize(SSPT_COLOR_SAMPLER, 0), ivec2(1));
}

ivec2 clamp_texel(ivec2 texel) {
    return clamp(texel, ivec2(0), buffer_size() - 1);
}

// SSPT buffer texel -> full resolution material buffer texel
ivec2 material_texel(ivec2 texel) {
    ivec2 target_size = textureSize(colortex20, 0);
    ivec2 active_size = clamp(
        ivec2(ceil(vec2(target_size) * taau_render_scale)),
        ivec2(1),
        target_size
    );
    vec2 sspt_uv = (vec2(texel) + 0.5) / vec2(buffer_size());
    return clamp(ivec2(sspt_uv * vec2(active_size)), ivec2(0), active_size - 1);
}

// Filter gbuffer: view-space normal and linear view distance
vec4 fetch_gbuffer(ivec2 texel) {
    vec4 value = texelFetch(colortex22, clamp(texel, ivec2(0), buffer_size() - 1), 0);
    return vec4(value.rgb * 2.0 - 1.0, sqr(value.a) * far);
}

// 3x3 gaussian-weighted per-channel moments for variance-guided à-trous filtering
mat2x3 compute_variance_rgb(ivec2 texel, vec3 center) {
    const float gauss_kernel[4] = float[4](
        1.0 / 4.0, 1.0 / 8.0,
        1.0 / 8.0, 1.0 / 16.0
    );

    vec3 mean = center * 0.25;
    vec3 second = (center * center) * 0.25;

    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            if (x != 0 || y != 0) {
                ivec2 tap = clamp_texel(texel + ivec2(x, y));
                vec3 value = texelFetch(SSPT_COLOR_SAMPLER, tap, 0).rgb;
                float weight = gauss_kernel[abs(y) * 2 + abs(x)];
                mean += value * weight;
                second += (value * value) * weight;
            }
        }
    }

    mat2x3 result;
    result[0] = mean;
    result[1] = max(second - mean * mean, vec3(1e-8));
    return result;
}

vec4 atrous(ivec2 texel, const int size) {
    vec4 center_data = fetch_gbuffer(texel);

    vec4 center_color = texelFetch(SSPT_COLOR_SAMPLER, texel, 0);
    vec3 center_albedo = normalize(
        texelFetch(colortex20, material_texel(texel), 0).rgb + vec3(0.01)
    );
    float center_emission = luminance(
        max0(texelFetch(colortex19, material_texel(texel), 0).rgb)
    );

    // Pixel age drives how aggressively the filter converges
    float frames = texelFetch(colortex25, clamp(texel, ivec2(0), buffer_size() - 1), 0).a;

    float sigma_bias = (4.0 / max(frames, 1.0)) + 0.25;
    float max_delta = mix(half_pi, tau, clamp01(frames / 32.0));
    float sigma_mul = mix(2.718281828459045, 0.41, clamp01(frames / 16.0));

    float sigma_dist_mul = 2.0 - (1.0 / (1.0 + center_data.a / 64.0));

    mat2x3 variance = compute_variance_rgb(texel, center_color.rgb);
    ivec2 buf_size = buffer_size();
    vec2 inv_buf_size = 1.0 / vec2(buf_size);
    ivec2 mat_size = textureSize(colortex20, 0);
    ivec2 mat_active_size = clamp(
        ivec2(ceil(vec2(mat_size) * taau_render_scale)),
        ivec2(1),
        mat_size
    );

    vec3 variance_std = sqrt(variance[1]);
    vec3 sigma_l = 1.0 / (
        sigma_mul * sspt_filter_strictness * sigma_dist_mul
            * max(variance_std, vec3(1e-3))
        + sigma_bias * sigma_dist_mul
    );
    vec3 inv_color_std = 1.0 / clamp(variance_std, vec3(1e-2), vec3(2e2));
    float inv_sqrt_size = inversesqrt(float(size));

    // Precompute age-adaptive emitter guide scale outside the tap loop
    float local_mean_luma = luminance(variance[0]);
    float outlier_factor = clamp01(
        (luminance(center_color.rgb) / max(local_mean_luma, 0.02) - 1.0) * 0.5
    );
    float emitter_guide_scale = mix(
        mix(0.35, 1.5, clamp01(frames / 24.0)),
        0.15,
        outlier_factor
    );

    float normal_exp = mix(2.0, 8.0, clamp01(frames / 8.0)) * sspt_filter_normal_exp;

    // Fixed taps with emitter guides keep fine highlights from smearing
    ivec2 tap_offset = ivec2(0);

    const float atrous_kernel[7] = float[7](
        1.0 / 64.0,
        6.0 / 64.0,
        15.0 / 64.0,
        20.0 / 64.0,
        15.0 / 64.0,
        6.0 / 64.0,
        1.0 / 64.0
    );
    float center_weight = sqr(atrous_kernel[3]);

    vec3 color_min = center_color.rgb;
    vec3 color_max = center_color.rgb;

    vec3 total = center_color.rgb * center_weight;
    vec3 total_weight = vec3(center_weight);
    float total_variance = center_color.a * sqr(center_weight);
    float total_weight_sq = sqr(center_weight);

    const int r = int(sspt_filter_radius);
    for (int y = -r; y <= r; ++y) {
        for (int x = -r; x <= r; ++x) {
            ivec2 p = texel + ivec2(x, y) * size + tap_offset;

            if (x == 0 && y == 0) continue;

            if (any(lessThan(p, ivec2(0))) || any(greaterThanEqual(p, buf_size))) {
                continue;
            }

            vec4 raw_gb = texelFetch(colortex22, p, 0);
            vec4 current_data = vec4(raw_gb.rgb * 2.0 - 1.0, sqr(raw_gb.a) * far);

            // Reject taps that belong to a different surface. Without this,
            // bright emitter samples behind a foreground object leak onto it.
            float tap_depth_delta = abs(center_data.a - current_data.a);
            if (tap_depth_delta > 0.5) continue;

            vec4 current_color = texelFetch(SSPT_COLOR_SAMPLER, p, 0);
            ivec2 mat_p = clamp(
                ivec2(((vec2(p) + 0.5) * inv_buf_size) * vec2(mat_active_size)),
                ivec2(0),
                mat_active_size - 1
            );
            vec3 current_albedo = normalize(
                texelFetch(colortex20, mat_p, 0).rgb + vec3(0.01)
            );
            float current_emission = luminance(
                max0(texelFetch(colortex19, mat_p, 0).rgb)
            );
            color_min = min(color_min, current_color.rgb);
            color_max = max(color_max, current_color.rgb);

            vec3 color_delta = abs(center_color.rgb - current_color.rgb) * inv_color_std;

            float dist_depth = tap_depth_delta * 8.0;

            float kernel_weight = atrous_kernel[x + 3] * atrous_kernel[y + 3];
            float albedo_dot = max0(dot(center_albedo, current_albedo));
            float albedo_w = albedo_dot * albedo_dot;
            albedo_w *= albedo_w;
            albedo_w *= albedo_w;

            float spatial_base = kernel_weight
                * pow(max0(dot(center_data.xyz, current_data.xyz)), normal_exp)
                * albedo_w;

            // Relative, age-adaptive emitter guide. Early in the history the
            // guide is weak so fresh spikes can be smoothed; once stable it
            // strengthens to keep neighbouring emitters distinct. A centre
            // that is a local radiance outlier is a firefly, not an emitter
            // edge, so the guide is deliberately disabled for it.
            float emission_peak = max(center_emission, current_emission);
            float emission_delta = abs(center_emission - current_emission)
                / max(emission_peak, 0.05);

            vec3 w = spatial_base * exp2(
                (-dist_depth * inv_sqrt_size
                 - emission_delta * emitter_guide_scale
                 - min(color_delta * sigma_l, vec3(max_delta))) * 1.44269504
            );

            total += current_color.rgb * w;
            float avg_w = dot(w, vec3(1.0 / 3.0));
            total_variance += current_color.a * avg_w * avg_w;
            total_weight += w;
            total_weight_sq += avg_w * avg_w;
        }
    }

    vec3 filtered = clamp(
        total / max(total_weight, vec3(1e-8)),
        color_min,
        color_max
    );

    return vec4(
        filtered,
        total_variance / max(total_weight_sq, 1e-8)
    );
}

#if defined PROGRAM_SSPT_COMPOSITE

// -------------
//   Composite
// -------------

vec3 upsample_sspt(
    ivec2 center_texel,
    vec3 center_view_normal,
    float center_lin_z
) {
    ivec2 buf_size = buffer_size();
    vec3 total = vec3(0.0);
    float total_weight = 0.0;

    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            ivec2 p = center_texel + ivec2(x, y);
            if (any(lessThan(p, ivec2(0))) || any(greaterThanEqual(p, buf_size))) {
                continue;
            }

            vec4 tap_gb = fetch_gbuffer(p);
            float depth_delta = abs(center_lin_z - tap_gb.w) * 2.0;
            float normal_w = pow(max0(dot(center_view_normal, tap_gb.xyz)), 16.0);
            float weight = normal_w * exp2(-depth_delta * 1.44269504);

            total += texelFetch(SSPT_COLOR_SAMPLER, p, 0).rgb * weight;
            total_weight += weight;
        }
    }

    if (total_weight > 1e-5) {
        return total / total_weight;
    }
    return texelFetch(SSPT_COLOR_SAMPLER, center_texel, 0).rgb;
}

#ifdef DSSAO_ENABLED
float upsample_dssao(float center_lin_z) {
    ivec2 ao_size = textureSize(colortex6, 0);
    vec2 half_res_pos = clamp(
        gl_FragCoord.xy * (vec2(ao_size) / (view_res * taau_render_scale)) - 0.5,
        vec2(0.0),
        vec2(ao_size - 1)
    );

    ivec2 i = ivec2(floor(half_res_pos));
    vec2 f = fract(half_res_pos);

    ivec2 p10 = min(i + ivec2(1, 0), ao_size - 1);
    ivec2 p01 = min(i + ivec2(0, 1), ao_size - 1);
    ivec2 p11 = min(i + ivec2(1, 1), ao_size - 1);

    float ao00 = texelFetch(colortex6, i, 0).x;
    float ao10 = texelFetch(colortex6, p10, 0).x;
    float ao01 = texelFetch(colortex6, p01, 0).x;
    float ao11 = texelFetch(colortex6, p11, 0).x;

    vec4 ao_depths = textureGather(
        colortex14,
        (vec2(i) + 1.0) / vec2(ao_size),
        0
    );

    float dz00 = abs(screen_to_view_space_depth(
        combined_projection_matrix_inverse, 1.0 - ao_depths.w
    ) - center_lin_z);
    float dz10 = abs(screen_to_view_space_depth(
        combined_projection_matrix_inverse, 1.0 - ao_depths.z
    ) - center_lin_z);
    float dz01 = abs(screen_to_view_space_depth(
        combined_projection_matrix_inverse, 1.0 - ao_depths.x
    ) - center_lin_z);
    float dz11 = abs(screen_to_view_space_depth(
        combined_projection_matrix_inverse, 1.0 - ao_depths.y
    ) - center_lin_z);

    float w00 = exp2(-10.0 * dz00) * (1.0 - f.x) * (1.0 - f.y);
    float w10 = exp2(-10.0 * dz10) * (f.x - f.x * f.y);
    float w01 = exp2(-10.0 * dz01) * (f.y - f.x * f.y);
    float w11 = exp2(-10.0 * dz11) * (f.x * f.y);
    float weight_sum = w00 + w10 + w01 + w11;

    if (weight_sum > eps) {
        return clamp01((ao00 * w00 + ao10 * w10 + ao01 * w01 + ao11 * w11) / weight_sum);
    }

    float best_ao = ao00;
    float best_dz = dz00;
    if (dz10 < best_dz) { best_dz = dz10; best_ao = ao10; }
    if (dz01 < best_dz) { best_dz = dz01; best_ao = ao01; }
    if (dz11 < best_dz) { best_ao = ao11; }
    return clamp01(best_ao);
}
#endif

void main() {
    // Material color + diffuse weight, written at the TAAU-scaled resolution
    vec4 material = texelFetch(colortex20, ivec2(gl_FragCoord.xy), 0);
    // This composite renders into the bottom-left TAAU region: gl_FragCoord is
    // already in active-region texels, but uv spans the entire quad. colortex0
    // only holds valid scene color in the scaled bottom-left region, so the
    // lookup must be scaled to match (otherwise the base color is sampled past
    // the active image, producing ghosts and outlines below 1.00 render scale).

    vec2 sspt_uv = gl_FragCoord.xy / (view_res * taau_render_scale);
    ivec2 center_texel = min(
        ivec2(sspt_uv * vec2(buffer_size())),
        buffer_size() - 1
    );

    // Sky pixels pass through untouched from colortex0 (full HDR, not RGBA8 colortex20)
    if (material.a < 0.5) {
        fragment_color = texelFetch(colortex0, ivec2(gl_FragCoord.xy), 0).rgb;
        return;
    }

    // deferred5 already produced direct + SSS + specular + fog + clouds and
    // emission; only the traced indirect term still needs to be added
    vec3 base_color = texture(colortex0, uv * taau_render_scale).rgb;

    ivec2 gbuffer_texel = min(
        ivec2(gl_FragCoord.xy),
        ivec2(vec2(textureSize(colortex1, 0)) * taau_render_scale) - 1
    );
    vec4 gbuffer_0 = texelFetch(colortex1, gbuffer_texel, 0);
    vec2 light_levels = unpack_unorm_2x8(gbuffer_0.w);

    ivec2 depth_texel = min(
        ivec2(gl_FragCoord.xy),
        ivec2(vec2(textureSize(combined_depth_tex, 0)) * taau_render_scale) - 1
    );
    float depth = texelFetch(combined_depth_tex, depth_texel, 0).x;
    bool is_hand;
    float depth_mc = depth;
    fix_hand_depth(depth_mc, is_hand);
    float center_lin_z = screen_to_view_space_depth(
        combined_projection_matrix_inverse,
        depth_mc
    );

    vec3 center_scene_normal = decode_unit_vector(unpack_unorm_2x8(gbuffer_0.z));
#ifdef NORMAL_MAPPING
#ifdef LOD_MOD_ACTIVE
    bool is_lod = is_lod_terrain(
        texelFetch(depthtex1, gbuffer_texel, 0).x,
        texelFetch(lod_depth_tex_shading, gbuffer_texel, 0).x
    );
    if (!is_lod) {
        center_scene_normal = decode_unit_vector(
            texelFetch(colortex2, gbuffer_texel, 0).xy
        );
    }
#else
    center_scene_normal = decode_unit_vector(
        texelFetch(colortex2, gbuffer_texel, 0).xy
    );
#endif
#endif
    vec3 center_view_normal = normalize_safe(mat3(gbufferModelView) * center_scene_normal);

    vec3 indirect = upsample_sspt(center_texel, center_view_normal, center_lin_z);

#ifdef DSSAO_ENABLED
    if (!is_hand) {
        float contact_ao = upsample_dssao(center_lin_z);
        indirect *= sqrt(contact_ao);
    }
#endif

    // Emissive surfaces: albedo-derived hue times emission luma / pi,
    // matching the reference compositing step. The buffer is tau-normalised.
    vec3 emitter_radiance = max0(texelFetch(
        colortex19, ivec2(gl_FragCoord.xy), 0
    ).rgb);
    vec3 self_emission = emitter_radiance * (tau * rcp(pi));

    vec3 final_color = base_color
        + material.rgb * (indirect + self_emission);

    fragment_color = purkinje_shift(
        final_color, light_levels, sun_dir, eye_skylight
    );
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
