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

// Warm blocklight tint for the lightmap-gated SSPT bounce (Rec.2020)
vec3 gate_blackbody(float temperature) {
    const mat3 xyz_to_rec2020 = mat3(
         1.7166084, -0.3556621, -0.2533601,
        -0.6666829,  1.6164776,  0.0157685,
         0.0176422, -0.0427763,  0.94222867
    );
    vec4 vx = vec4(-0.2661239e9, -0.2343580e6, 0.8776956e3, 0.179910);
    vec4 vy = vec4(-1.1063814, -1.34811020, 2.18555832, -0.20219683);
    float it = rcp(temperature);
    float it2 = sqr(it);
    float x = dot(vx, vec4(it * it2, it2, it, 1.0));
    float x2 = sqr(x);
    float y = dot(vy, vec4(x * x2, x2, x, 1.0));
    float z = 1.0 - x - y;
    vec3 rec2020 = vec3(x * rcp(y), 1.0, z * rcp(y)) * xyz_to_rec2020;
    return max(rec2020, 0.0);
}

layout(location = 0) out vec4 sspt_accumulated; // radiance, relative variance
layout(location = 1) out vec4 sspt_gdata;       // variance moments, lightmap, sqrt distance
layout(location = 2) out vec4 sspt_history;     // radiance, frame count
layout(location = 3) out vec4 sspt_prev_state;  // octahedral scene normal, skylight, direct luma

/* RENDERTARGETS: 23,24,25,28 */

in vec2 uv;

/* ------ uniforms ------ */

uniform sampler2D colortex1;  // gbuffer 0
uniform sampler2D colortex21; // sspt raw radiance
uniform sampler2D colortex22; // sspt filter gbuffer (view normal, sqrt distance)
uniform sampler2D colortex24; // sspt gdata history (moments, lightmap, distance)
uniform sampler2D colortex25; // sspt history (radiance, frames)
uniform sampler2D colortex27; // pre-albedo direct lighting + F0
uniform sampler2D colortex28; // sspt history scene normal, skylight, direct luma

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
uniform bool world_age_changed;
uniform float isLightningSmooth;

#define TEMPORAL_REPROJECTION
#include "/lib/util/lodMod.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/spaceConversion.glsl"
#include "/lib/util/encode.glsl"

const float max_frames = float(sspt_max_frames);
const float adapt_strength = 1.0;

float luminance(vec3 color) {
    return dot(color, vec3(0.2627, 0.6780, 0.0593));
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

/* ------ main ------ */

void main() {
    ivec2 texel = ivec2(gl_FragCoord.xy);
    ivec2 gbuffer_texel = full_res_texel(uv, colortex1);

    sspt_gdata = vec4(1.0);
    sspt_history = vec4(0.0);
    sspt_prev_state = vec4(0.5, 0.5, 0.0, 0.0);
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
        || world_age_changed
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

    // Current scene-space normal and direct-lighting luma for A-SVGF-style
    // normal rejection and temporal gradient detection (Schied et al. 2018)
    vec3 current_view_normal = normalize_safe(fetch_gbuffer(texel).xyz);
    vec3 current_scene_normal = normalize_safe(mat3(gbufferModelViewInverse) * current_view_normal);
    float direct_luma_curr = luminance(max0(texelFetch(colortex27, gbuffer_texel, 0).rgb));
    float direct_luma_packed = direct_luma_curr / (1.0 + direct_luma_curr);

    if (offscreen) {
        // Offscreen path: spatial estimate only
        rt_light = spatial_color_7x7(texel, variance_data);
        variance = relative_variance(variance_data) * 4.0;
    } else {
        vec4 previous_light = vec4(0.0); // rgb + frames
        vec4 previous_aux = vec4(0.0);   // variance moments + lightmap
        vec2 previous_sky_direct = vec2(0.0);

        float sum_weight = 0.0;
        float matched_frames = 0.0;

        for (int i = 0; i < 4; ++i) {
            ivec2 history_texel = rep_texel + offsets[i];

            if (clamp_texel(history_texel) != history_texel) continue;

            vec4 history_g = texelFetch(colortex24, history_texel, 0);
            vec4 history_state = texelFetch(colortex28, history_texel, 0);

            float history_view_depth = sqr(history_g.w);
            float depth_delta = abs(history_view_depth - previous_view_depth);
            float depth_tolerance = max(1.0 / far, previous_view_depth * 0.1);
            bool depth_match = history_g.w < 1.0
                && depth_delta <= depth_tolerance;

            vec3 history_scene_normal = decode_unit_vector(history_state.xy);
            float normal_dot = dot(current_scene_normal, history_scene_normal);
            bool normal_match = normal_dot > 0.8;

            if (depth_match && normal_match) {
                float tap_weight = weights[i] * sqr(sqr(max0(normal_dot)));
                vec4 history_color = max0(texelFetch(colortex25, history_texel, 0));
                previous_light += history_color * tap_weight;
                matched_frames += history_color.a * tap_weight;
                previous_aux += history_g * tap_weight;
                previous_sky_direct += history_state.zw * tap_weight;
                sum_weight += tap_weight;
            }
        }

        if (sum_weight > 1e-3) {
            previous_light /= sum_weight;
            previous_aux /= sum_weight;
            matched_frames /= sum_weight;
            previous_sky_direct /= sum_weight;

            float frames = min(matched_frames + 1.0, max_frames);
                history_frames = frames;
            float alpha_color = max(1.0 / max_frames, 1.0 / frames);
            float alpha_variance = max(0.01, 1.0 / frames);

            // Respond to blocklight, skylight, direct-shadow/piston gradients,
            // and lightning while keeping steady-state history intact.
            float bl_curr = pow(blocklight, 5.0);
            float bl_prev = pow(previous_aux.z, 5.0);
            float adapt_delta = sqr(
                max0(abs(bl_curr - bl_prev) - (1.0 / 1024.0))
                    / (avg_of(vec2(bl_curr, bl_prev)) + 5e-3)
            );
            float rejection = clamp01(1.0 - (1.0 / (1.0 + adapt_delta)));
            rejection = clamp01(0.71 * rejection * adapt_strength);

            float sky_delta = abs(lightmap - previous_sky_direct.x);
            float sky_rejection = smoothstep(0.04, 0.25, sky_delta) * 0.85;

            float direct_luma_prev = previous_sky_direct.y / max(1.0 - previous_sky_direct.y, 1e-4);
            float direct_gradient = abs(direct_luma_curr - direct_luma_prev)
                / (max(direct_luma_curr, direct_luma_prev) + 0.05);
            float direct_rejection = smoothstep(0.25, 0.85, direct_gradient) * 0.75;

            rejection = max(rejection, max(sky_rejection, direct_rejection));
            rejection = max(
                rejection,
                clamp01(
                    isLightningSmooth
                        * cube(linear_step(0.1, 0.95, lightmap))
                        * 2.0
                ) * 0.9 * (1.0 - lightmap)
            );

            // 3x3 edge-aware downward firefly clamp (hue-preserving) before blending
            vec3 clamped_raw = raw_sspt.rgb;
            float raw_luma = luminance(clamped_raw);
            if (raw_luma > 0.0) {
                vec4 center_gb = fetch_gbuffer(texel);
                ivec2 max_t = buffer_size() - 1;
                float neighbor_max_luma = 0.0;
                int valid_neighbors = 0;
                for (int fy = -1; fy <= 1; ++fy) {
                    for (int fx = -1; fx <= 1; ++fx) {
                        if (fx == 0 && fy == 0) continue;
                        ivec2 ftap = clamp(texel + ivec2(fx, fy), ivec2(0), max_t);
                        vec4 fgb = fetch_gbuffer(ftap);
                        if (abs(fgb.w - center_gb.w) < 2.0 && dot(fgb.xyz, center_gb.xyz) > 0.7) {
                            neighbor_max_luma = max(
                                neighbor_max_luma,
                                luminance(max0(texelFetch(colortex21, ftap, 0).rgb))
                            );
                            valid_neighbors++;
                        }
                    }
                }
                float prev_luma = luminance(previous_light.rgb);
                float clamp_ceil = max(neighbor_max_luma * 1.15, prev_luma * 2.0 + 0.05);
                if (valid_neighbors > 0 && raw_luma > clamp_ceil) {
                    clamped_raw *= clamp_ceil / max(raw_luma, 1e-6);
                    raw_luma = clamp_ceil;
                }
            }

            // SVGF raw 1-SPP moments before spatial filtering (Schied et al. 2017)
            // Avoids biasing temporal variance downward or softening contact edges.
            vec3 current_light = clamped_raw;
            vec2 current_variance = vec2(raw_luma, sqr(raw_luma));

            frames = mix(frames, 1.0, smoothstep(0.2, 0.75, rejection));
            history_frames = frames;
            alpha_color = max(rejection, max(1.0 / max_frames, 1.0 / frames));
            alpha_variance = max(rejection, max(0.01, 1.0 / frames));

            variance_data = mix(previous_aux.xy, current_variance, alpha_variance);
            rt_light = mix(previous_light.rgb, current_light, alpha_color);

            if (frames < 4.0) {
                vec2 spatial_moments;
                spatial_color(texel, spatial_moments);
                float spatial_var = relative_variance(spatial_moments);
                variance = max(relative_variance(variance_data), spatial_var);
            } else {
                variance = relative_variance(variance_data);
            }
            variance *= max(1.0 + rejection * sqrt(2.0), 4.0 / frames);

            blocklight = mix(previous_aux.z, blocklight, max(rejection, max(0.2, 1.0 / frames)));
        } else {
            rt_light = spatial_color_7x7(texel, variance_data);
            variance = relative_variance(variance_data) * 4.0;
        }
    }

    // Lightmap-gated blocklight GI, tinted in Luster's Rec.2020 scale
    vec3 gate_blocklight_color = gate_blackbody(float(BLOCKLIGHT_TEMPERATURE))
        * (BLOCKLIGHT_I * rcp(tau));
    sspt_accumulated = vec4(
        rt_light + raw_sspt.a * gate_blocklight_color,
        variance
    );
    sspt_history = vec4(rt_light, history_frames);
    sspt_gdata = vec4(
        variance_data,
        blocklight,
        sqrt(current_view_depth)
    );
    sspt_prev_state = vec4(
        encode_unit_vector(current_scene_normal),
        lightmap,
        direct_luma_packed
    );
}
