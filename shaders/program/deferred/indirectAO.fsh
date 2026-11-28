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

layout(location = 0) out vec4 ambient;              // ao, ambient sss, bent normal xy
layout(location = 1) out vec2 ambient_history_data; // reversed depth, pixel age
layout(location = 2) out vec4 ao_data;              // upper, side, lower visibility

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
#include "/lib/util/math.glsl"

// Inlined from /lib/light/ssao.glsl
#if SHADER_AO == SHADER_AO_SSAO
#define SSAO_MAX_RADIUS_SCREEN 0.05

vec3 ao_direction_weights(vec3 world_direction) {
    float vertical = clamp(world_direction.y, -1.0, 1.0);
    return vec3(
        max(vertical, 0.0),
        1.0 - abs(vertical),
        max(-vertical, 0.0)
    );
}

vec2 get_ssao_sample_offset(int step_index, vec2 dither) {
    float a = (float(step_index) + dither.x) * rcp(float(SSAO_STEPS));

    float r = sqr(r1(step_index, dither.y));
    float theta = a * tau;

    return r * vec2(cos(theta), sin(theta));
}

float compute_ssao(
    vec3 position_screen,
    vec3 position_view,
    vec3 normal_view,
    vec2 dither,
    out vec3 directional_visibility,
    mat3 view_to_world
) {
    mat3 tbn_matrix = get_tbn_matrix(normal_view);

    mat2 sample_matrix = SSAO_RADIUS
        * mat2(clamp_length(
                   view_to_screen_space(
                       combined_projection_matrix,
                       position_view + tbn_matrix[0],
                       true
                   )
                           .xy
                       - position_screen.xy,
                   0.0,
                   SSAO_MAX_RADIUS_SCREEN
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
                   SSAO_MAX_RADIUS_SCREEN
               ));

    float ao = 0.0;
    vec3 directional_occlusion = vec3(0.0);
    vec3 directional_sample_count = vec3(0.0);

    for (int i = 0; i < SSAO_STEPS; ++i) {
        vec2 sample_uv = clamp01(
            position_screen.xy
            + sample_matrix * get_ssao_sample_offset(i, dither)
        );

        ivec2 texel = ivec2(sample_uv * view_res * taau_render_scale + 0.5);
        float depth = texelFetch(combined_depth_tex, texel, 0).x;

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
        float cos_theta = clamp01(dot(offset_view, normal_view) * rlen);
        float distance_falloff = rcp(1.0 + rcp(rlen) * rcp(float(SSAO_RADIUS)));

        ao += cos_theta * distance_falloff;

        // Extra Luster directional visibility metadata.
        vec3 world_direction = normalize_safe(view_to_world * (offset_view * rlen));
        vec3 direction_weight = ao_direction_weights(world_direction);
        directional_occlusion += direction_weight * cos_theta * distance_falloff;
        directional_sample_count += direction_weight;
    }

    directional_visibility = clamp01(vec3(
        directional_sample_count.x > eps
            ? 1.0 - directional_occlusion.x / directional_sample_count.x : 1.0,
        directional_sample_count.y > eps
            ? 1.0 - directional_occlusion.y / directional_sample_count.y : 1.0,
        directional_sample_count.z > eps
            ? 1.0 - directional_occlusion.z / directional_sample_count.z : 1.0
    ));

    return cube(clamp01(1.0 - ao * rcp(float(SSAO_STEPS))));
}
#elif SHADER_AO == SHADER_AO_GTAO
// Inlined from /lib/light/gtao.glsl
#define GTAO_FALLOFF_START 0.75

float integrate_arc(vec2 h, float n, float cos_n) {
    vec2 tmp = cos_n + 2.0 * h * sin(n) - cos(2.0 * h - n);
    return 0.25 * (tmp.x + tmp.y);
}

float compute_maximum_horizon_angle(
    vec3 view_slice_dir,
    vec3 viewer_dir,
    vec3 screen_pos,
    vec3 view_pos,
    float radius,
    float dither,
    bool is_lod
) {
    float step_size = (GTAO_RADIUS * rcp(float(GTAO_HORIZON_STEPS))) * radius;

    float max_cos_theta = -1.0;

    vec2 ray_step
        = (view_to_screen_space(
               view_pos + view_slice_dir * step_size,
               true,
               is_lod
           )
           - screen_pos)
              .xy;
    vec2 ray_pos = screen_pos.xy
        + ray_step * (dither + max_of(view_pixel_size) * rcp_length(ray_step));

    for (int i = 0; i < GTAO_HORIZON_STEPS; ++i, ray_pos += ray_step) {
        ivec2 texel
            = ivec2(clamp01(ray_pos) * view_res * taau_render_scale - 0.5);
        float depth = texelFetch(combined_depth_tex, texel, 0).x;

        if (depth == 1.0 || depth < hand_depth || depth == screen_pos.z) {
            continue;
        }

        vec3 offset = screen_to_view_space(
                          combined_projection_matrix_inverse,
                          vec3(ray_pos, depth),
                          true
                      )
            - view_pos;

        float len_sq = length_squared(offset);
        float norm = inversesqrt(len_sq);

        float distance_falloff = linear_step(
            GTAO_FALLOFF_START * GTAO_RADIUS,
            GTAO_RADIUS,
            len_sq * norm * rcp(radius)
        );

        float cos_theta = dot(viewer_dir, offset) * norm;
        cos_theta = mix(cos_theta, -1.0, distance_falloff);

        max_cos_theta = max(cos_theta, max_cos_theta);
    }

    return fast_acos(clamp(max_cos_theta, -1.0, 1.0));
}

vec3 gtao_direction_weights(vec3 world_direction) {
    float vertical = clamp(world_direction.y, -1.0, 1.0);
    return vec3(
        max(vertical, 0.0),
        1.0 - abs(vertical),
        max(-vertical, 0.0)
    );
}

vec2 compute_gtao(
    vec3 screen_pos,
    vec3 view_pos,
    vec3 view_normal,
    vec2 dither,
    bool is_lod,
    out vec3 bent_normal,
    out vec3 directional_visibility,
    mat3 view_to_world
) {
    float ao = 0.0;
    float ambient_sss = 0.0;
    bent_normal = vec3(0.0);
    vec3 directional_occlusion = vec3(0.0);
    vec3 directional_weight_sum = vec3(0.0);

    // Construct local working space
    vec3 viewer_dir = normalize(-view_pos);
    vec3 viewer_right = normalize(cross(vec3(0.0, 1.0, 0.0), viewer_dir));
    vec3 viewer_up = cross(viewer_dir, viewer_right);
    mat3 local_to_view = mat3(viewer_right, viewer_up, viewer_dir);

    // Reduce AO radius very close up, makes some screen-space artifacts less
    // obvious
    float ao_radius = max(
        0.25 + 0.75 * smoothstep(0.0, 81.0, length_squared(view_pos)),
        0.5
    );

    // Increase AO radius for LoD terrain (looks nice)
#ifdef LOD_MOD_ACTIVE
    if (is_lod) {
        ao_radius *= 3.0;
    }
#endif

    for (int i = 0; i < GTAO_SLICES; ++i) {
        float slice_angle = (i + dither.x) * (pi / float(GTAO_SLICES));

        vec3 slice_dir = vec3(cos(slice_angle), sin(slice_angle), 0.0);
        vec3 view_slice_dir = local_to_view * slice_dir;

        vec3 ortho_dir = slice_dir - dot(slice_dir, viewer_dir) * viewer_dir;
        vec3 axis = cross(slice_dir, viewer_dir);
        vec3 projected_normal = view_normal - axis * dot(view_normal, axis);

        float len_sq = dot(projected_normal, projected_normal);
        float norm = inversesqrt(len_sq);

        float sgn_gamma = sign(dot(ortho_dir, projected_normal));
        float cos_gamma = clamp01(dot(projected_normal, viewer_dir) * norm);
        float gamma = sgn_gamma * fast_acos(cos_gamma);

        vec2 max_horizon_angles;
        max_horizon_angles.x = compute_maximum_horizon_angle(
            -view_slice_dir,
            viewer_dir,
            screen_pos,
            view_pos,
            ao_radius,
            dither.y,
            is_lod
        );
        max_horizon_angles.y = compute_maximum_horizon_angle(
            view_slice_dir,
            viewer_dir,
            screen_pos,
            view_pos,
            ao_radius,
            dither.y,
            is_lod
        );

        ambient_sss += max0(max_horizon_angles.y - half_pi) * rcp_pi;

        // Extra Luster directional visibility metadata.
        vec3 world_dir_negative = normalize_safe(view_to_world * -view_slice_dir);
        vec3 world_dir_positive = normalize_safe(view_to_world * view_slice_dir);
        vec3 negative_weights = gtao_direction_weights(world_dir_negative);
        vec3 positive_weights = gtao_direction_weights(world_dir_positive);
        float negative_visibility = clamp01(
            (max_horizon_angles.x - half_pi) * rcp(half_pi)
        );
        float positive_visibility = clamp01(
            (max_horizon_angles.y - half_pi) * rcp(half_pi)
        );
        directional_occlusion += negative_weights * (1.0 - negative_visibility)
            + positive_weights * (1.0 - positive_visibility);
        directional_weight_sum += negative_weights + positive_weights;

        max_horizon_angles = gamma
            + clamp(vec2(-1.0, 1.0) * max_horizon_angles - gamma,
                    -half_pi,
                    half_pi);
        ao += integrate_arc(max_horizon_angles, gamma, cos_gamma) * len_sq
            * norm;

        float bent_angle = dot(max_horizon_angles, vec2(0.5));
        bent_normal
            += viewer_dir * cos(bent_angle) + ortho_dir * sin(bent_angle);
    }

    const float albedo = 0.2; // albedo of surroundings (for multibounce approx)

    ao *= rcp(float(GTAO_SLICES));
    ambient_sss *= rcp(float(GTAO_SLICES));
    ao /= albedo * ao + (1.0 - albedo);

    bent_normal = normalize(normalize(bent_normal) - 0.5 * viewer_dir);

    directional_visibility = clamp01(vec3(
        directional_weight_sum.x > eps
            ? 1.0 - directional_occlusion.x / directional_weight_sum.x : 1.0,
        directional_weight_sum.y > eps
            ? 1.0 - directional_occlusion.y / directional_weight_sum.y : 1.0,
        directional_weight_sum.z > eps
            ? 1.0 - directional_occlusion.z / directional_weight_sum.z : 1.0
    ));

    return clamp01(vec2(ao, ambient_sss));
}
#endif

void main() {
    ivec2 texel = ivec2(gl_FragCoord.xy);
    const float ao_render_scale = 0.5;

    // Map the half-resolution AO pixel into the TAAU render-target texel grid.
    ivec2 view_texel = ivec2(
        gl_FragCoord.xy * (taau_render_scale / ao_render_scale)
    );
    if (clamp(view_texel, ivec2(0), ivec2(view_res) - ivec2(1)) != view_texel) {
        return;
    }

    float depth = texelFetch(combined_depth_tex, view_texel, 0).x;

    if (depth >= 1.0) {
        ambient = vec4(1.0, 0.0, 0.0, 0.0);
        ambient_history_data = vec2(0.0);
        ao_data = vec4(1.0, 1.0, 1.0, 0.0);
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

    vec3 world_normal;
#ifdef NORMAL_MAPPING
    vec4 gbuffer_data = texelFetch(colortex2, view_texel, 0);
    world_normal = decode_unit_vector(gbuffer_data.xy);
#ifdef LOD_MOD_ACTIVE
    if (is_lod) {
        vec4 flat_gbuffer_data = texelFetch(colortex1, view_texel, 0);
        world_normal = decode_unit_vector(unpack_unorm_2x8(flat_gbuffer_data.z));
    }
#endif
#else
    vec4 gbuffer_data = texelFetch(colortex1, view_texel, 0);
    world_normal = decode_unit_vector(unpack_unorm_2x8(gbuffer_data.z));
#endif

    vec3 view_normal = normalize(mat3(gbufferModelView) * world_normal);
    vec3 position_screen = vec3(uv, depth);
    vec3 position_view = screen_to_view_space(
        combined_projection_matrix_inverse,
        position_screen,
        true
    );

    vec3 scene_pos = view_to_scene_space(position_view);
    vec3 previous_screen_pos = reproject_scene_space(scene_pos, false, is_lod);

    vec2 dither = vec2(
        texelFetch(noisetex, texel & 511, 0).b,
        texelFetch(noisetex, (texel + 249) & 511, 0).b
    );
    dither = r2(frameCounter, dither);

    vec2 current_ao;
    vec3 bent_normal = view_normal;
    vec3 directional_visibility = vec3(1.0);

#if SHADER_AO == SHADER_AO_NONE
    current_ao = vec2(1.0, 0.0);
#elif SHADER_AO == SHADER_AO_SSAO
    current_ao.x = compute_ssao(
        position_screen,
        position_view,
        view_normal,
        dither,
        directional_visibility,
        mat3(gbufferModelViewInverse)
    );
    current_ao.y = 0.0;
#elif SHADER_AO == SHADER_AO_GTAO
    current_ao = compute_gtao(
        position_screen,
        position_view,
        view_normal,
        dither,
        is_lod,
        bent_normal,
        directional_visibility,
        mat3(gbufferModelViewInverse)
    );
#endif

    // Temporal accumulation.
    const float max_accumulated_frames = 10.0;
    const float depth_rejection_strength = 16.0;
    const float offcenter_rejection_strength = 0.25;

    vec4 history = max0(
        catmull_rom_filter_fast(colortex6, previous_screen_pos.xy, 0.65)
    );
    vec2 history_data = max0(texture(colortex14, previous_screen_pos.xy).xy);
    vec4 directional_history = clamp01(
        catmull_rom_filter_fast(colortex17, previous_screen_pos.xy, 0.65)
    );

    if (clamp01(previous_screen_pos.xy) == previous_screen_pos.xy) {
        float history_depth = 1.0 - history_data.x;
        float pixel_age = min(history_data.y, max_accumulated_frames);

        vec3 history_bent_normal;
        history_bent_normal.xy = history.zw * 2.0 - 1.0;
        history_bent_normal.z = sqrt(
            clamp01(1.0 - dot(history_bent_normal.xy, history_bent_normal.xy))
        );
        history_bent_normal = history_bent_normal * mat3(gbufferPreviousModelView);
        history_bent_normal = mat3(gbufferModelView) * history_bent_normal;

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
        bent_normal = slerp(bent_normal, history_bent_normal, history_weight);
        directional_visibility = mix(
            directional_visibility,
            clamp01(directional_history.xyz),
            history_weight
        );

        ambient = vec4(current_ao, bent_normal.xy * 0.5 + 0.5);
        ambient_history_data = vec2(1.0 - depth, pixel_age + 1.0);
    } else {
        ambient = vec4(current_ao, bent_normal.xy * 0.5 + 0.5);
        ambient_history_data = vec2(0.0);
    }

    if (is_hand) ambient_history_data.x = 1.0;

#if SHADER_AO == SHADER_AO_NONE
    ao_data = vec4(1.0, 1.0, 1.0, 0.0);
#else
    ao_data = vec4(clamp01(directional_visibility), 1.0);
#endif
}
