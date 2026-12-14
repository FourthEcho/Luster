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

vec2 get_dssao_sample_offset(int step_index, vec2 dither) {
    float a = (float(step_index) + dither.x) * rcp(float(DSSAO_STEPS));

    float r = sqr(r1(step_index, dither.y));
    float theta = a * tau;

    return r * vec2(cos(theta), sin(theta));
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

vec2 compute_dssao(
    vec3 position_screen,
    vec3 position_view,
    vec3 normal_view,
    vec2 dither,
    out vec3 directional_visibility,
    out vec3 bent_normal,
    mat3 view_to_world
) {
    mat3 tbn_matrix = get_tbn_matrix(normal_view);

    mat2 sample_matrix = DSSAO_RADIUS
        * mat2(clamp_length(
                   view_to_screen_space(
                       combined_projection_matrix,
                       position_view + tbn_matrix[0],
                       true
                   )
                           .xy
                       - position_screen.xy,
                   0.0,
                   DSSAO_MAX_RADIUS_SCREEN
               ),
               clamp_length(
                   view_to_screen_space(
                       combined_projection_matrix,
                       position_view + tbn_matrix[1],
                       true
                   )
                           .xy
                       - position_screen.xy,
                   0.0,
                   DSSAO_MAX_RADIUS_SCREEN
               ));

    float ao = 0.0;
    float ambient_sss = 0.0;
    vec3 directional_occlusion = vec3(0.0);
    vec3 directional_sample_count = vec3(0.0);
    vec3 bent_normal_sum = normal_view;
    ivec2 active_view_size = max(
        ivec2(ceil(view_res * taau_render_scale)),
        ivec2(1)
    );

    for (int i = 0; i < DSSAO_STEPS; ++i) {
        vec2 sample_offset = get_dssao_sample_offset(i, dither);
        vec2 sample_uv = clamp01(
            position_screen.xy + sample_matrix * sample_offset
        );
#if !defined SSPT_ACTIVE
        vec3 sample_direction_view = normalize_safe(
            tbn_matrix[0] * sample_offset.x
            + tbn_matrix[1] * sample_offset.y
            + normal_view * sqrt(max0(1.0 - dot(sample_offset, sample_offset)))
        );
        vec3 sample_direction_world = normalize_safe(
            view_to_world * sample_direction_view
        );
        vec3 direction_weight = dssao_direction_weights(sample_direction_world);
        directional_sample_count += direction_weight;
#endif

        ivec2 sample_texel = clamp(
            ivec2(sample_uv * vec2(active_view_size)),
            ivec2(0),
            active_view_size - 1
        );
        float depth = texelFetch(combined_depth_tex, sample_texel, 0).x;

        if (depth == 1.0 || depth < hand_depth || depth == position_screen.z) {
            continue;
        }

        vec3 offset_view
            = screen_to_view_space(
                  combined_projection_matrix_inverse,
                  vec3(sample_uv, depth),
                  true
              )
            - position_view;

        float rlen = rcp_length(offset_view);
        float raw_cos = dot(offset_view, normal_view) * rlen;
        float cos_theta = clamp01(raw_cos);
        float distance_falloff = rcp(1.0 + rcp(rlen) * rcp(float(DSSAO_RADIUS)));
        float sample_occlusion = cos_theta * distance_falloff;

        // Samples behind the surface plane approximate ambient light that
        // transmits through thin foliage, matching the ambient SSS channel.
        ambient_sss += max0(-raw_cos) * distance_falloff;

        ao += sample_occlusion;
#if !defined SSPT_ACTIVE
        bent_normal_sum -= offset_view * rlen * sample_occlusion;
        directional_occlusion += direction_weight * sample_occlusion;
#endif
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

    return vec2(
        cube(clamp01(1.0 - ao * rcp(float(DSSAO_STEPS)))),
        clamp01(ambient_sss * rcp(float(DSSAO_STEPS)))
    );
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
