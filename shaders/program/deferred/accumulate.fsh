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

// Warm blocklight tint for the lightmap-gated SSPT bounce
const vec3 gate_lambda  = vec3(660.0, 550.0, 440.0);
const vec3 gate_lambda2 = gate_lambda * gate_lambda;
const vec3 gate_lambda5 = gate_lambda2 * gate_lambda2 * gate_lambda;
const vec3 gate_a = gate_lambda5 / (2.0 * 6.63e-16 * 3.0e17 * 3.0e17);
const vec3 gate_b = (6.63e-16 * 3.0e17) / (1.38e-5 * gate_lambda);
const vec3 gate_bb = gate_a * (exp(gate_b / BLOCKLIGHT_TEMPERATURE) - 1.0);
const vec3 gate_blocklight_color
    = (min(gate_bb.r, min(gate_bb.g, gate_bb.b)) / gate_bb) * BLOCKLIGHT_I;

layout(location = 0) out vec4 sspt_accumulated; // radiance, relative variance
layout(location = 1) out vec4 sspt_gdata;       // variance moments, lightmap, sqrt distance
layout(location = 2) out vec4 sspt_history;     // radiance, frame count
layout(location = 3) out vec4 sspt_normal_history; // scene-space normal, valid flag

/* RENDERTARGETS: 23,24,25,30 */

in vec2 uv;

// ------------
//   Uniforms
// ------------

uniform sampler2D colortex1;  // gbuffer 0
uniform sampler2D colortex21; // sspt raw radiance
uniform sampler2D colortex22; // sspt filter gbuffer (view normal, sqrt distance)
uniform sampler2D colortex24; // sspt gdata history (moments, lightmap, distance)
uniform sampler2D colortex25; // sspt history (radiance, frames)
uniform sampler2D colortex30; // previous-frame scene-space normal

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

const float max_frames = float(sspt_max_frames);
const float adapt_strength = 1.4;

float luminance(vec3 color) {
    return dot(color, vec3(0.2125, 0.7154, 0.0721));
}

float avg_of(vec2 v) {
    return (v.x + v.y) * 0.5;
}

ivec2 full_res_texel(vec2 coord, sampler2D sampler) {
    ivec2 size = textureSize(sampler, 0);
    ivec2 active_size = clamp(
        ivec2(ceil(vec2(size) * taau_render_scale)),
        ivec2(1),
        size
    );
    return clamp(ivec2(coord * vec2(size) * taau_render_scale), ivec2(0), active_size - 1);
}

ivec2 buffer_size() {
    // The SSPT buffers are written across their full extent by fullscreen
    // passes, independent of the TAAU scene scale. Do not shrink the domain
    // by taau_render_scale or reprojection history will be misaligned.
    return max(textureSize(colortex21, 0), ivec2(1));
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
vec3 spatial_color(ivec2 texel, out vec2 moments) {
    vec3 total_color = texelFetch(colortex21, texel, 0).rgb;
    float sum_weight = 1.0;
    float luma_center = luminance(total_color);
    moments = vec2(luma_center, sqr(luma_center));

    ivec2 max_texel = buffer_size() - 1;
    float inv_luma_center = rcp(max(luma_center, 0.027));

    vec4 gbuffer = fetch_gbuffer(texel);
    for (int y = -2; y <= 2; ++y) {
        for (int x = -2; x <= 2; ++x) {
            if (x == 0 && y == 0) continue;

            ivec2 tap = clamp(texel + ivec2(x, y), ivec2(0), max_texel);

            vec4 gb = fetch_gbuffer(tap);

            float depth_delta = abs(gb.w - gbuffer.w);
            if (depth_delta < 2.0) {
                vec3 current_color = texelFetch(colortex21, tap, 0).rgb;

                float lum = luminance(current_color);

                float dist_lum = abs(luma_center - lum);
                dist_lum = min(sqr(dist_lum) * inv_luma_center, pi);

                float ndot = max0(dot(gbuffer.xyz, gb.xyz));
                float ndot2 = ndot * ndot;
                float ndot4 = ndot2 * ndot2;
                float ndot8 = ndot4 * ndot4;

                float weight = ndot8 * exp2(
                    (-0.25 * float(x * x + y * y) - depth_delta - sqrt(dist_lum) * rcp_pi)
                    * 1.44269504
                );

                total_color += current_color * weight;
                moments += vec2(lum, sqr(lum)) * weight;
                sum_weight += weight;
            }
        }
    }

    moments /= sum_weight;
    return total_color / sum_weight;
}

// 7x7 normal + depth weighted fallback; also builds variance moments
vec3 spatial_color_7x7(ivec2 texel, inout vec2 variance) {
    vec3 total_color = texelFetch(colortex21, texel, 0).rgb;
    float sum_weight = 1.0;
    float center_luma = luminance(total_color);
    variance = vec2(center_luma, sqr(center_luma));

    ivec2 max_texel = buffer_size() - 1;

    vec4 gbuffer = fetch_gbuffer(texel);
    for (int y = -3; y <= 3; ++y) {
        for (int x = -3; x <= 3; ++x) {
            if (x == 0 && y == 0) continue;

            ivec2 tap = clamp(texel + ivec2(x, y), ivec2(0), max_texel);

            vec4 gb = fetch_gbuffer(tap);

            float depth_delta = abs(gb.w - gbuffer.w);
            if (depth_delta < 2.0) {
                vec3 current_color = texelFetch(colortex21, tap, 0).rgb;

                float spatial_weight = exp2((-0.12 * 1.44269504) * float(x * x + y * y));
                float weight = spatial_weight * sqr(max0(dot(gbuffer.xyz, gb.xyz)));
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

    sspt_gdata = vec4(1.0);
    sspt_history = vec4(0.0);
    sspt_normal_history = vec4(0.0);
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

    float current_view_depth = clamp01(-view_pos.z / far);
    vec3 camera_offset = is_hand
        ? vec3(0.0)
        : cameraPosition - previousCameraPosition;
    vec3 previous_view_pos = transform(
        gbufferPreviousModelView,
        scene_pos + camera_offset
    );
    float previous_view_depth = clamp01(-previous_view_pos.z / far);

    vec3 current_normal_view = fetch_gbuffer(texel).xyz;
    vec3 current_normal_scene = normalize_safe(
        mat3(gbufferModelViewInverse) * current_normal_view
    );
    sspt_normal_history = vec4(current_normal_scene, 1.0);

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

    vec2 history_border = vec2(0.5) / vec2(buffer_size());
    bool reprojection_in_bounds = all(greaterThan(reprojection.xy, history_border))
        && all(lessThan(reprojection.xy, vec2(1.0) - history_border));
    bool previous_depth_valid = reprojection.z > 0.0
        && reprojection.z < 1.0
        && previous_view_pos.z < -near
        && previous_view_pos.z > -far;
    bool offscreen = !reprojection_in_bounds
        || !previous_depth_valid
        || is_hand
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
    // Blocklight is the signal that changes when an emitter is removed;
    // skylight is used only for the lightning guard below.
    float blocklight = lightmap_source.x;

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

        for (int i = 0; i < 4; ++i) {
            ivec2 history_texel = rep_texel + offsets[i];

            if (clamp_texel(history_texel) != history_texel) continue;

            vec4 history_g = texelFetch(colortex24, history_texel, 0);

            float history_view_depth = sqr(history_g.w);
            float depth_delta = abs(history_view_depth - previous_view_depth);
            float depth_tolerance = max(1.0 / far, previous_view_depth * 0.015);

            vec4 history_normal_data = texelFetch(colortex30, history_texel, 0);
            vec3 history_normal_scene = normalize_safe(history_normal_data.xyz);
            bool depth_match = history_g.w < 1.0
                && depth_delta <= depth_tolerance;
            bool normal_match = history_normal_data.a > 0.5
                && dot(current_normal_scene, history_normal_scene) > 0.86;

            if (depth_match && normal_match) {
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
            matched_frames /= sum_weight;

            float frames = min(matched_frames + 1.0, max_frames);
                history_frames = frames;
            float alpha_color = max(1.0 / max_frames, 1.0 / frames);
            float alpha_variance = max(0.01, 1.0 / frames);

            // A lightmap change is a real scene change and deserves a fast
            // response; radiance changes must beat the measured noise floor
            // before they are allowed to touch the long history.
            float adapt_delta = sqr(
                max0(abs(blocklight - previous_aux.z) - (1.0 / 1024.0))
                    / (avg_of(vec2(blocklight, previous_aux.z)) + 5e-3)
            );

            float lightmap_rejection = 1.0 / (1.0 + adapt_delta);
                lightmap_rejection = clamp01(1.0 - lightmap_rejection);
                lightmap_rejection = clamp01(0.71 * lightmap_rejection * adapt_strength);
                lightmap_rejection = max(
                    lightmap_rejection,
                    clamp01(
                        isLightningSmooth
                            * cube(linear_step(0.1, 0.95, lightmap))
                            * 2.0
                    ) * 0.9 * (1.0 - lightmap)
                );

            vec2 current_variance;
            vec3 current_light = spatial_color(texel, current_variance);
            // Reject stale radiance when shadows or emitters change
            float current_luma = luminance(current_light);
            float previous_luma = luminance(previous_light.rgb);
            float relative_luma_delta = abs(current_luma - previous_luma)
                / max(max(current_luma, previous_luma), 0.025);
            float relative_color_delta = length(current_light - previous_light.rgb)
                / max(length(current_light) + length(previous_light.rgb), 0.05);
            float current_sigma = sqrt(max0(
                current_variance.y - sqr(current_variance.x)
            ));
            float history_sigma = sqrt(max0(
                previous_aux.y - sqr(previous_aux.x)
            ));
            float relative_noise = (current_sigma + history_sigma)
                / max(max(current_luma, previous_luma), 0.025);

            // Several sigma of headroom: a lone firefly cannot reset history.
            float noise_floor = max(relative_noise, 0.02);
            float luma_rejection_start = max(0.9, noise_floor * 3.5);
            float color_rejection_start = max(1.2, noise_floor * 4.0);
            float radiance_rejection = max(
                smoothstep(luma_rejection_start, luma_rejection_start + 0.8, relative_luma_delta),
                0.35 * smoothstep(
                    color_rejection_start,
                    color_rejection_start + 0.9,
                    relative_color_delta
                )
            );
            // Never discard the whole history because of a noisy frame.
            radiance_rejection *= 0.45;

            float rejection = max(lightmap_rejection, radiance_rejection);

            frames = mix(frames, 1.0, smoothstep(0.15, 0.65, lightmap_rejection));
            frames = mix(frames, max(frames * 0.5, 8.0), smoothstep(0.2, 0.8, radiance_rejection));
            history_frames = frames;
            alpha_color = max(rejection, max(1.0 / max_frames, 1.0 / frames));
            alpha_variance = max(rejection, max(0.01, 1.0 / frames));

            variance_data = mix(previous_aux.xy, current_variance, alpha_variance);

            rt_light = mix(previous_light.rgb, current_light, alpha_color);
            variance = relative_variance(variance_data);
                variance *= max(1.0 + rejection * sqrt(2.0), 4.0 / frames);

            blocklight = mix(previous_aux.z, blocklight, max(rejection, max(0.2, 1.0 / frames)));
        } else {
            rt_light = spatial_color_7x7(texel, variance_data);
            variance = relative_variance(variance_data) * 4.0;
        }
    }

    // Lightmap-gated blocklight GI, tinted by the warm blocklight colour
    sspt_accumulated = vec4(
        rt_light + raw_sspt.a * gate_blocklight_color * rcp(tau),
        variance
    );
    sspt_history = vec4(rt_light, history_frames);
    sspt_gdata = vec4(
        variance_data,
        blocklight,
        sqrt(current_view_depth)
    );
}
