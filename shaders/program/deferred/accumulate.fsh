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

layout(location = 0) out vec4 sspt_accumulated; // radiance, relative variance
layout(location = 1) out vec4 sspt_gdata;       // variance moments, lightmap, sqrt distance
layout(location = 2) out vec4 sspt_history;     // radiance, frame count

/* RENDERTARGETS: 23,24,25 */

in vec2 uv;

// ------------
//   Uniforms
// ------------

uniform sampler2D colortex1;  // gbuffer 0
uniform sampler2D colortex19; // emissive radiance
uniform sampler2D colortex21; // sspt raw radiance + lightmap gate
uniform sampler2D colortex22; // sspt filter gbuffer (view normal, sqrt distance)
uniform sampler2D colortex24; // sspt gdata history (moments, lightmap, distance)
uniform sampler2D colortex25; // sspt history (radiance, frames)

uniform sampler2D depthtex1;

uniform mat4 gbufferModelView;
uniform mat4 gbufferModelViewInverse;
uniform mat4 gbufferProjection;
uniform mat4 gbufferProjectionInverse;
uniform mat4 gbufferPreviousModelView;
uniform mat4 gbufferPreviousProjection;

uniform vec3 cameraPosition;
uniform vec3 previousCameraPosition;

uniform float near;
uniform float far;

uniform vec2 view_res;
uniform vec2 taa_offset;

uniform int frameCounter;
uniform float isLightningSmooth;

#define TEMPORAL_REPROJECTION
#include "/lib/util/lodMod.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/spaceConversion.glsl"
#include "/lib/util/encode.glsl"

// Blocklight tint for the lightmap-gated bounce; kept local so this pass
// does not need the full lighting color uniforms
const vec3 gate_lambda  = vec3(660.0, 550.0, 440.0);
const vec3 gate_lambda2 = gate_lambda * gate_lambda;
const vec3 gate_lambda5 = gate_lambda2 * gate_lambda2 * gate_lambda;
const vec3 gate_a = gate_lambda5 / (2.0 * 6.63e-16 * 3.0e17 * 3.0e17);
const vec3 gate_b = (6.63e-16 * 3.0e17) / (1.38e-5 * gate_lambda);
const vec3 gate_bb = gate_a * (exp(gate_b / BLOCKLIGHT_TEMPERATURE) - 1.0);
const vec3 gate_blocklight_color
    = (min(gate_bb.r, min(gate_bb.g, gate_bb.b)) / gate_bb) * BLOCKLIGHT_I;

const float max_frames = 128.0;
const float adapt_strength = 1.4;

float luminance(vec3 color) {
    return dot(color, vec3(0.2125, 0.7154, 0.0721));
}

float avg_of(vec2 v) {
    return (v.x + v.y) * 0.5;
}

ivec2 full_res_texel(vec2 coord, sampler2D sampler) {
    // Clamped so edge coordinates cannot fetch out of bounds
    return min(
        ivec2(coord * vec2(textureSize(sampler, 0)) * taau_render_scale),
        ivec2(textureSize(sampler, 0)) - 1
    );
}

ivec2 buffer_size() {
    return textureSize(colortex21, 0);
}

ivec2 clamp_texel(ivec2 texel) {
    return clamp(texel, ivec2(0), buffer_size() - 1);
}

// Filter gbuffer: view-space normal and linear view distance
vec4 fetch_gbuffer(ivec2 texel) {
    vec4 value = texelFetch(colortex22, texel, 0);
    return vec4(value.rgb * 2.0 - 1.0, sqr(value.a) * far);
}

// 5x5 normal + depth + luma weighted pre-filter of the current frame
vec3 spatial_color(ivec2 texel) {
    vec3 total_color = texelFetch(colortex21, texel, 0).rgb;
    float sum_weight = 1.0;
    float luma_center = luminance(total_color);

    vec4 gbuffer = fetch_gbuffer(texel);

    for (int y = -2; y <= 2; ++y) {
        for (int x = -2; x <= 2; ++x) {
            if (x == 0 && y == 0) continue;

            ivec2 tap = clamp_texel(texel + ivec2(x, y));

            vec4 gb = fetch_gbuffer(tap);

            float depth_delta = abs(gb.w - gbuffer.w);

            if (depth_delta < 2.0) {
                vec3 current_color = texelFetch(colortex21, tap, 0).rgb;

                float lum = luminance(current_color);

                float dist_lum = abs(luma_center - lum);
                    dist_lum = sqr(dist_lum) / max(luma_center, 0.027);
                    dist_lum = clamp(dist_lum, 0.0, pi);

                float weight = pow(max0(dot(gbuffer.xyz, gb.xyz)), 8.0)
                    * exp(-depth_delta - sqrt(dist_lum) * rcp_pi);

                total_color += current_color * weight;
                sum_weight += weight;
            }
        }
    }

    return total_color / sum_weight;
}

// 7x7 normal + depth weighted fallback; also builds variance moments
vec3 spatial_color_7x7(ivec2 texel, inout vec2 variance) {
    vec3 total_color = texelFetch(colortex21, texel, 0).rgb;
    float sum_weight = 1.0;
    float center_luma = luminance(total_color);
    variance = vec2(center_luma, sqr(center_luma));

    vec4 gbuffer = fetch_gbuffer(texel);

    for (int y = -3; y <= 3; ++y) {
        for (int x = -3; x <= 3; ++x) {
            if (x == 0 && y == 0) continue;

            ivec2 tap = clamp_texel(texel + ivec2(x, y));

            vec4 gb = fetch_gbuffer(tap);

            float depth_delta = abs(gb.w - gbuffer.w);

            if (depth_delta < 2.0) {
                vec3 current_color = texelFetch(colortex21, tap, 0).rgb;

                float weight = pow(max0(dot(gbuffer.xyz, gb.xyz)), 2.0);
                float current_luma = luminance(current_color);

                total_color += current_color * weight;
                variance += vec2(current_luma * weight, sqr(current_luma) * weight);
                sum_weight += weight;
            }
        }
    }

    total_color /= sum_weight;
    variance /= vec2(sum_weight, sum_weight);

    return total_color;
}

float relative_variance(vec2 moments) {
    return sqrt(max0(moments.y - sqr(moments.x))) / max(moments.x, 1e-8);
}

// ------------
//   Main
// ------------

void main() {
    ivec2 texel = ivec2(gl_FragCoord.xy);
    ivec2 gbuffer_texel = full_res_texel(uv, colortex1);

    sspt_gdata = vec4(1.0); // sqrt(1) distance never matches the current frame
    sspt_history = vec4(0.0);
    vec4 raw_sspt = texelFetch(colortex21, texel, 0);
    sspt_accumulated = vec4(raw_sspt.rgb, 0.0);

    float depth = texelFetch(
        combined_depth_tex,
        full_res_texel(uv, combined_depth_tex),
        0
    ).x;

    if (depth >= 1.0) {
        return;
    }

    bool is_hand;
    float depth_mc = depth;
    fix_hand_depth(depth_mc, is_hand);

    vec3 view_pos = screen_to_view_space(
        combined_projection_matrix_inverse,
        vec3(uv, depth_mc),
        true
    );
    vec3 scene_pos = view_to_scene_space(view_pos);

    float current_distance = clamp01(length(scene_pos) / far);

#ifdef LOD_MOD_ACTIVE
    float lod_mc_depth = texelFetch(depthtex1, gbuffer_texel, 0).x;
    float lod_depth = texelFetch(
        lod_depth_tex_shading,
        full_res_texel(uv, lod_depth_tex_shading),
        0
    ).x;
    bool is_lod = is_lod_terrain(lod_mc_depth, lod_depth);
#else
    bool is_lod = false;
#endif

    vec3 reprojection = reproject_scene_space(scene_pos, is_hand, is_lod);

    bool offscreen = clamp01(reprojection.xy) != reprojection.xy
        || frameCounter == 0;

    // History texel + subpixel weights, 4-tap bilinear
    ivec2 rep_texel = ivec2(floor(reprojection.xy * vec2(buffer_size()) - 0.5));
    vec2 subpix = fract(reprojection.xy * vec2(buffer_size()) - 0.5 - vec2(rep_texel));

    const ivec2 offsets[4] = ivec2[4](
        ivec2(0, 0), ivec2(1, 0), ivec2(0, 1), ivec2(1, 1)
    );

    float weights[4] = float[4](
        (1.0 - subpix.x) * (1.0 - subpix.y),
        subpix.x * (1.0 - subpix.y),
        (1.0 - subpix.x) * subpix.y,
        subpix.x * subpix.y
    );

    vec2 lightmap_source = unpack_unorm_2x8(
        texelFetch(colortex1, gbuffer_texel, 0).w
    );

    float lightmap = lightmap_source.y;

    vec3 rt_light = vec3(0.0);
    float variance = 0.0;
    vec2 variance_data = vec2(0.0);
    float history_frames = 1.0;

    if (offscreen) {
        // Offscreen path: spatial estimate only
        rt_light = spatial_color_7x7(texel, variance_data);
        variance = relative_variance(variance_data) * 4.0;
    } else {
        vec4 previous_light = vec4(0.0); // rgb + frames
        vec4 previous_aux = vec4(0.0);   // variance moments + lightmap

        float sum_weight = 0.0;
        float matched_frames = 0.0;

        // Camera-motion depth rejection tolerance
        vec3 camera_movement
            = mat3(gbufferModelView) * (cameraPosition - previousCameraPosition);

        for (int i = 0; i < 4; ++i) {
            ivec2 history_texel = rep_texel + offsets[i];

            if (clamp_texel(history_texel) != history_texel) continue;

            vec4 history_g = texelFetch(colortex24, history_texel, 0);

            float history_distance = sqr(history_g.w) * far;
            float depth_delta = max(
                0.0,
                history_distance - length(scene_pos)
                    - abs(camera_movement.z)
            );
            bool depth_match
                = depth_delta / max(length(scene_pos), 1e-6) < 0.1;

            if (depth_match) {
                vec4 history_color = max0(texelFetch(colortex25, history_texel, 0));
                previous_light += history_color * weights[i];
                matched_frames += history_color.a * weights[i];
                previous_aux += history_g * weights[i];
                sum_weight += weights[i];
            }
        }

        if (sum_weight > 1e-3) {
            previous_light /= sum_weight;
            previous_aux /= sum_weight;

            // Accumulation alpha schedule
            float frames = min(matched_frames + 1.0, max_frames);
                history_frames = frames;
            float alpha_color = max(0.01, 1.0 / frames);
            float alpha_variance = max(0.02, 1.0 / frames);

            // Adaptive rejection from the lightmap delta
            float adapt_delta = sqr(
                max0(abs(lightmap - previous_aux.z) - (1.0 / 1024.0))
                    / (avg_of(vec2(lightmap, previous_aux.z)) + 5e-3)
            );

            float rejection = 1.0 / (1.0 + adapt_delta);
                rejection = clamp01(1.0 - rejection);
                rejection = clamp01(0.71 * rejection * adapt_strength);
                rejection = max(
                    rejection,
                    clamp01(
                        isLightningSmooth
                            * cube(linear_step(0.1, 0.95, lightmap))
                            * 2.0
                    ) * 0.9 * (1.0 - lightmap)
                );

            alpha_color = max(rejection, alpha_color);
            alpha_variance = max(rejection, alpha_variance);

            vec3 current_light = spatial_color(texel);

            float current_luma = luminance(current_light);
            vec2 current_variance = vec2(current_luma, sqr(current_luma));
                variance_data = mix(previous_aux.xy, current_variance, alpha_variance);

            rt_light = mix(previous_light.rgb, current_light, alpha_color);
            variance = relative_variance(variance_data);
                variance *= max(1.0 + rejection * sqrt(2.0), 4.0 / frames);

            lightmap = mix(previous_aux.z, lightmap, max(0.2, 1.0 / frames));
        } else {
            rt_light = spatial_color_7x7(texel, variance_data);
            variance = relative_variance(variance_data) * 4.0;
        }
    }

    // Lightmap-gated blocklight bounce, tinted by the local emitter color
    vec3 emitter_rgb = texelFetch(
        colortex19,
        full_res_texel(uv, colortex19),
        0
    ).rgb;
    vec3 gate_tint = max_of(emitter_rgb) > eps
        ? emitter_rgb / max(dot(emitter_rgb, vec3(0.2126, 0.7152, 0.0722)), eps)
        : vec3(1.0);

    // Lightmap-gated blocklight GI, tinted by the local emitter
    sspt_accumulated = vec4(
        rt_light + raw_sspt.a * gate_blocklight_color * gate_tint
            * (4.0 * rcp_pi),
        variance
    );
    sspt_history = vec4(rt_light, history_frames);
    sspt_gdata = vec4(
        variance_data,
        lightmap,
        sqrt(current_distance)
    );
}
