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

layout(location = 0) out vec4 ambient;              // AO, ambient SSS, octahedral bent normal
layout(location = 1) out vec2 ambient_history_data; // reversed depth, pixel age
layout(location = 2) out vec4 dssao_data;           // upper, side, lower visibility

/* RENDERTARGETS: 6,14,17 */

in vec2 uv;

uniform sampler2D noisetex;
uniform sampler2D colortex1;
#ifdef NORMAL_MAPPING
uniform sampler2D colortex2;
#endif
uniform sampler2D colortex6;  // AO history
uniform sampler2D colortex14; // AO history data (reversed depth, age)
uniform sampler2D colortex17; // directional visibility history
uniform sampler2D depthtex1;

uniform vec3 cameraPosition;
uniform vec3 previousCameraPosition;
uniform float near;
uniform float far;
uniform vec2 view_res;
uniform vec2 view_pixel_size;
uniform mat4 gbufferModelView;
uniform mat4 gbufferModelViewInverse;
uniform mat4 gbufferProjection;
uniform mat4 gbufferProjectionInverse;
uniform mat4 gbufferPreviousModelView;
uniform mat4 gbufferPreviousProjection;
uniform vec2 taa_offset;
uniform int frameCounter;

#define TEMPORAL_REPROJECTION
#include "/lib/util/spaceConversion.glsl"
#include "/lib/util/bicubic.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/encode.glsl"
#include "/lib/offset/random.glsl"
#include "/lib/util/lodMod.glsl"

#ifdef DSSAO_ENABLED
#define DSSAO_MAX_RADIUS_SCREEN 0.05

vec3 dssao_direction_weights(vec3 world_direction) {
    float vertical = clamp(world_direction.y, -1.0, 1.0);
    return vec3(
        max(vertical, 0.0),
        1.0 - abs(vertical),
        max(-vertical, 0.0)
    );
}

vec3 sample_bent_normal_history(vec2 coord) {
    ivec2 history_size = textureSize(colortex6, 0);
    vec2 sample_position = clamp(
        coord * vec2(history_size) - 0.5,
        vec2(0.0),
        vec2(history_size - 1)
    );
    ivec2 texel_00 = ivec2(floor(sample_position));
    vec2 fraction = fract(sample_position);
    vec2 gather_uv = (vec2(texel_00) + 1.0) / vec2(history_size);

    vec4 zw_x = textureGather(colortex6, gather_uv, 2);
    vec4 zw_y = textureGather(colortex6, gather_uv, 3);

    vec3 normal_00 = decode_unit_vector(vec2(zw_x.w, zw_y.w));
    vec3 normal_10 = decode_unit_vector(vec2(zw_x.z, zw_y.z));
    vec3 normal_01 = decode_unit_vector(vec2(zw_x.x, zw_y.x));
    vec3 normal_11 = decode_unit_vector(vec2(zw_x.y, zw_y.y));

    return normalize_safe(mix(
        mix(normal_00, normal_10, fraction.x),
        mix(normal_01, normal_11, fraction.x),
        fraction.y
    ));
}

// 32-bit visibility bitmask horizon slice integration
// Based on Therrien, Levesque & Gilet (Vis. Comput. 2022 / arXiv:2301.11376)
uint visibility_sector_mask(float min_norm, float max_norm) {
    float lo = clamp01(min(min_norm, max_norm));
    float hi = clamp01(max(min_norm, max_norm));
    if (hi <= lo) return 0u;
    uint first = uint(clamp(floor(lo * 32.0), 0.0, 31.0));
    uint count = uint(clamp(ceil((hi - lo) * 32.0), 0.0, 32.0 - float(first)));
    return count >= 32u ? ~0u : (((1u << count) - 1u) << first);
}

vec2 compute_dssao(
    vec3 position_screen,
    vec3 position_view,
    vec3 normal_view,
    vec2 dither,
    out vec3 directional_visibility,
    out vec3 bent_normal,
    mat3 view_to_world
) {
    vec3 view_dir = normalize_safe(-position_view);
    ivec2 active_view_size = max(
        ivec2(ceil(view_res * taau_render_scale)),
        ivec2(1)
    );

    // Build screen-space radius scaled by perspective distance
    vec3 tangent_probe = abs(normal_view.z) < 0.99
        ? normalize_safe(cross(normal_view, vec3(0.0, 0.0, 1.0)))
        : normalize_safe(cross(normal_view, vec3(0.0, 1.0, 0.0)));
    float screen_radius = clamp(
        length(
            view_to_screen_space(
                combined_projection_matrix,
                position_view + tangent_probe * float(DSSAO_RADIUS),
                true
            ).xy - position_screen.xy
        ),
        0.002,
        DSSAO_MAX_RADIUS_SCREEN
    );

    const int slice_count = 2;
    int steps_per_side = max(int(DSSAO_STEPS) / (slice_count * 2), 2);
    float thickness = min(float(DSSAO_RADIUS) * 0.35, 0.5);

    float visibility_sum = 0.0;
    float ambient_sss = 0.0;
    float sss_samples = 0.0;
    vec3 directional_occlusion = vec3(0.0);
    vec3 directional_sample_count = vec3(0.0);
    vec3 bent_normal_sum = normal_view;

    for (int s = 0; s < slice_count; ++s) {
        float phi = (float(s) + dither.x) * (pi / float(slice_count));
        vec2 slice_dir_2d = vec2(cos(phi), sin(phi));
        vec3 slice_dir_view = normalize_safe(vec3(slice_dir_2d, 0.0));
        vec3 slice_ortho = normalize_safe(
            slice_dir_view - view_dir * dot(slice_dir_view, view_dir)
        );
        vec3 slice_plane_normal = normalize_safe(cross(slice_ortho, view_dir));
        vec3 proj_normal = normal_view
            - slice_plane_normal * dot(normal_view, slice_plane_normal);
        float proj_normal_len = length(proj_normal);
        if (proj_normal_len <= eps) {
            visibility_sum += 1.0;
            continue;
        }
        proj_normal /= proj_normal_len;

        // Angle of projected normal relative to view_dir in the slice plane
        float n_sign = dot(slice_ortho, proj_normal) < 0.0 ? -1.0 : 1.0;
        float n_angle = n_sign * acos(clamp(dot(view_dir, proj_normal), -1.0, 1.0));

        uint bitmask = 0u;

        for (int side = -1; side <= 1; side += 2) {
            vec2 step_dir = slice_dir_2d * float(side);

            for (int step_idx = 0; step_idx < steps_per_side; ++step_idx) {
                float step_t = (float(step_idx) + 0.35 + 0.65 * dither.y)
                    / float(steps_per_side);
                float radius_t = sqr(step_t) * screen_radius;
                vec2 sample_uv = position_screen.xy + step_dir * radius_t;
                if (clamp01(sample_uv) != sample_uv) break;

                ivec2 sample_texel = clamp(
                    ivec2(sample_uv * vec2(active_view_size)),
                    ivec2(0),
                    active_view_size - 1
                );
                float depth = texelFetch(combined_depth_tex, sample_texel, 0).x;
                if (depth >= 1.0 || depth < hand_depth || depth == position_screen.z) {
                    continue;
                }

                vec3 offset_view = screen_to_view_space(
                    combined_projection_matrix_inverse,
                    vec3(sample_uv, depth),
                    true
                ) - position_view;
                float dist = length(offset_view);
                if (dist <= eps) continue;

                vec3 dir_front = offset_view / dist;
                vec3 dir_back = normalize_safe(offset_view - view_dir * thickness);

                // Signed angles relative to view_dir projected into slice plane
                float angle_front = acos(clamp(dot(view_dir, dir_front), -1.0, 1.0));
                float angle_back = acos(clamp(dot(view_dir, dir_back), -1.0, 1.0));
                float side_sign = float(side);
                float norm_front = (side_sign * angle_front - n_angle + half_pi) * rcp_pi;
                float norm_back = (side_sign * angle_back - n_angle + half_pi) * rcp_pi;

                // Distance falloff keeps far unrelated geometry from over-occluding
                float falloff = clamp01(1.0 - dist / (float(DSSAO_RADIUS) * 2.5));
                if (falloff <= 0.0) continue;

                uint sample_mask = visibility_sector_mask(norm_front, norm_back);
                uint new_bits = sample_mask & ~bitmask;
                bitmask |= sample_mask;

                float newly_occluded = float(bitCount(new_bits)) * (1.0 / 32.0) * falloff;
                float raw_cos = dot(dir_front, normal_view);
                ambient_sss += max0(-raw_cos) * falloff;
                sss_samples += 1.0;

#if !defined SSPT_ACTIVE
                vec3 sample_dir_world = normalize_safe(view_to_world * dir_front);
                vec3 dir_weight = dssao_direction_weights(sample_dir_world);
                directional_sample_count += dir_weight;
                directional_occlusion += dir_weight * newly_occluded * 4.0;
                bent_normal_sum -= dir_front * newly_occluded * 2.0;
#endif
            }
        }

        float slice_visibility = 1.0 - float(bitCount(bitmask)) * (1.0 / 32.0);
        visibility_sum += clamp01(slice_visibility);
    }

#if !defined SSPT_ACTIVE
    bent_normal = normalize_safe(bent_normal_sum);
    if (dot(bent_normal, normal_view) <= eps) {
        bent_normal = normal_view;
    }

    directional_visibility = clamp01(vec3(
        directional_sample_count.x > eps
            ? 1.0 - directional_occlusion.x / directional_sample_count.x : 1.0,
        directional_sample_count.y > eps
            ? 1.0 - directional_occlusion.y / directional_sample_count.y : 1.0,
        directional_sample_count.z > eps
            ? 1.0 - directional_occlusion.z / directional_sample_count.z : 1.0
    ));
#else
    bent_normal = normal_view;
    directional_visibility = vec3(1.0);
#endif

    float final_ao = clamp01(visibility_sum * rcp(float(slice_count)));
    float final_sss = sss_samples > 0.0
        ? clamp01(ambient_sss / sss_samples)
        : 0.0;

    return vec2(final_ao, final_sss);
}
#endif

void main() {
    ivec2 texel = ivec2(gl_FragCoord.xy);
    const float ao_render_scale = 0.5;
    ivec2 active_view_size = clamp(
        ivec2(ceil(view_res * taau_render_scale)),
        ivec2(1),
        ivec2(view_res)
    );

    ambient = vec4(1.0, 0.0, 0.5, 0.5);
    ambient_history_data = vec2(0.0);
    dssao_data = vec4(1.0, 1.0, 1.0, 0.0);

    // Map the half-resolution AO pixel into the TAAU render-target texel grid.
    ivec2 view_texel = ivec2(
        gl_FragCoord.xy * (taau_render_scale / ao_render_scale)
    );
    if (clamp(view_texel, ivec2(0), active_view_size - ivec2(1)) != view_texel) {
        return;
    }

    float depth = texelFetch(combined_depth_tex, view_texel, 0).x;

#ifdef GL_KHR_shader_subgroup_vote
    if (subgroupAll(depth >= 1.0)) {
        return;
    }
#endif

    if (depth >= 1.0) {
        return;
    }

#ifdef LOD_MOD_ACTIVE
    float depth_mc = texelFetch(depthtex1, view_texel, 0).x;
    float depth_lod = texelFetch(lod_depth_tex_shading, view_texel, 0).x;
    bool is_lod = is_lod_terrain(depth_mc, depth_lod);
#else
#define depth_mc depth
    const bool is_lod = false;
#endif

    bool is_hand;
    fix_hand_depth(depth_mc, is_hand);

#ifdef NORMAL_MAPPING
    vec3 world_normal = decode_unit_vector(texelFetch(colortex2, view_texel, 0).xy);
#ifdef LOD_MOD_ACTIVE
    if (is_lod) {
        vec4 gbuffer_data = texelFetch(colortex1, view_texel, 0);
        world_normal = decode_unit_vector(unpack_unorm_2x8(gbuffer_data.z));
    }
#endif
#else
    vec4 gbuffer_data = texelFetch(colortex1, view_texel, 0);
    vec3 world_normal = decode_unit_vector(unpack_unorm_2x8(gbuffer_data.z));
#endif

    vec3 view_normal = normalize(mat3(gbufferModelView) * world_normal);
    vec3 position_screen = vec3(uv, depth);
    vec3 position_view = screen_to_view_space(
        combined_projection_matrix_inverse,
        position_screen,
        true
    );

    vec3 bent_normal = view_normal;
    vec3 directional_visibility = vec3(1.0);

#ifdef DSSAO_ENABLED
    vec3 scene_pos = view_to_scene_space(position_view);
    vec3 previous_screen_pos = reproject_scene_space(scene_pos, false, is_lod);

    vec2 dither = vec2(
        texelFetch(noisetex, texel & 511, 0).b,
        texelFetch(noisetex, (texel + 249) & 511, 0).b
    );
    dither = r2(frameCounter, dither);

    vec2 current_ao = vec2(1.0, 0.0);
    current_ao = compute_dssao(
        position_screen,
        position_view,
        view_normal,
        dither,
        directional_visibility,
        bent_normal,
        mat3(gbufferModelViewInverse)
    );

    // Temporal accumulation.
    const float max_accumulated_frames = 10.0;
    const float depth_rejection_strength = 16.0;
    const float offcenter_rejection_strength = 0.25;

    vec4 history = max0(
        catmull_rom_filter_fast(colortex6, previous_screen_pos.xy, 0.65)
    );
    vec2 history_data = max0(texture(colortex14, previous_screen_pos.xy).xy);
#if !defined SSPT_ACTIVE
    vec4 directional_history = clamp01(
        texture(colortex17, previous_screen_pos.xy)
    );
#endif

    if (clamp01(previous_screen_pos.xy) == previous_screen_pos.xy) {
        float history_depth = 1.0 - history_data.x;
        float pixel_age = min(history_data.y, max_accumulated_frames);

#if !defined SSPT_ACTIVE
        vec3 history_bent_normal = sample_bent_normal_history(
            previous_screen_pos.xy
        );
        history_bent_normal = history_bent_normal * mat3(gbufferPreviousModelView);
        history_bent_normal = mat3(gbufferModelView) * history_bent_normal;
#endif

        float view_norm = rcp_length(position_view);
        float NoV = abs(dot(view_normal, position_view)) * view_norm;
        float z0 = screen_to_view_space_depth(
            combined_projection_matrix_inverse,
            depth
        );
        float z1 = screen_to_view_space_depth(
            combined_projection_matrix_inverse,
            history_depth
        );
        float depth_weight = exp2(
            -abs(z0 - z1) * depth_rejection_strength * NoV * view_norm
        );

        vec2 pixel_offset = 1.0 - abs(
            2.0 * fract(view_res * 0.5 * previous_screen_pos.xy) - 1.0
        );
        float offcenter_rejection = sqrt(pixel_offset.x * pixel_offset.y)
                * offcenter_rejection_strength
            + (1.0 - offcenter_rejection_strength);

        pixel_age *= depth_weight * offcenter_rejection
            * float(history_depth != 1.0);
        float history_weight = pixel_age / (pixel_age + 1.0);

        current_ao = mix(current_ao, history.xy, history_weight);
#if !defined SSPT_ACTIVE
        bent_normal = slerp(bent_normal, history_bent_normal, history_weight);
        directional_visibility = mix(
            directional_visibility,
            clamp01(directional_history.xyz),
            history_weight
        );
#endif

        ambient = vec4(current_ao, encode_unit_vector(bent_normal));
        ambient_history_data = vec2(1.0 - depth, pixel_age + 1.0);
    } else {
        ambient = vec4(current_ao, encode_unit_vector(bent_normal));
        ambient_history_data = vec2(0.0);
    }

    if (is_hand) ambient_history_data.x = 1.0;
    dssao_data = vec4(clamp01(directional_visibility), 1.0);
#else
    ambient = vec4(1.0, 0.0, encode_unit_vector(view_normal));
    ambient_history_data = vec2(1.0 - depth, 1.0);
    if (is_hand) ambient_history_data.x = 1.0;
    dssao_data = vec4(1.0, 1.0, 1.0, 0.0);
#endif
}
