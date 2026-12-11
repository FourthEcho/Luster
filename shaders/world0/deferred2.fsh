#version 400 compatibility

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

#define WORLD_OVERWORLD
#define PROGRAM_DEFERRED2
#define fsh
#include "/lib/global.glsl"

layout(location = 0) out vec4 clouds_history;
layout(location = 1) out vec3 clouds_data;

/* RENDERTARGETS: 11,12 */

#ifdef LOD_MOD_ACTIVE
layout(location = 2) out float combined_depth;

/* RENDERTARGETS: 11,12,15 */
#endif

in vec2 uv;

// ------------
//   Uniforms
// ------------

uniform sampler2D noisetex;

uniform sampler2D colortex14; // previous frame depth
uniform sampler2D colortex9; // low-res clouds
uniform sampler2D colortex10; // low-res clouds apparent distance
uniform sampler2D colortex11; // clouds history
uniform sampler2D colortex12; // clouds data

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
uniform float eyeAltitude;

uniform int moonPhase;
uniform int frameCounter;
uniform float frameTime;

uniform vec3 light_dir;

uniform vec2 view_res;
uniform vec2 view_pixel_size;
uniform vec2 taa_offset;
uniform vec2 clouds_offset;

uniform bool daylight_cycle_enabled;
uniform bool world_age_changed;

// ------------
//   Includes
// ------------

#define TEMPORAL_REPROJECTION

#include "/lib/util/lodMod.glsl"
#include "/lib/util/bicubic.glsl"

const ivec2[4] checkerboard_offsets_2x2
    = ivec2[4](ivec2(0, 0), ivec2(1, 1), ivec2(1, 0), ivec2(0, 1));

const ivec2[9] checkerboard_offsets_3x3 = ivec2[9](
    ivec2(0, 0),
    ivec2(2, 0),
    ivec2(0, 2),
    ivec2(2, 2),
    ivec2(1, 1),
    ivec2(1, 0),
    ivec2(1, 2),
    ivec2(0, 1),
    ivec2(2, 1)
);

const ivec2[16] checkerboard_offsets_4x4 = ivec2[16](
    ivec2(0, 0),
    ivec2(2, 0),
    ivec2(0, 2),
    ivec2(2, 2),
    ivec2(1, 1),
    ivec2(3, 1),
    ivec2(1, 3),
    ivec2(3, 3),
    ivec2(1, 0),
    ivec2(3, 0),
    ivec2(1, 2),
    ivec2(3, 2),
    ivec2(0, 1),
    ivec2(2, 1),
    ivec2(0, 3),
    ivec2(2, 3)
);

#if CLOUDS_TEMPORAL_UPSCALING == 1
#define clouds_checkerboard_offsets ivec2[1](ivec2(0))
#elif CLOUDS_TEMPORAL_UPSCALING == 2
#define clouds_checkerboard_offsets checkerboard_offsets_2x2
#elif CLOUDS_TEMPORAL_UPSCALING == 3
#define clouds_checkerboard_offsets checkerboard_offsets_3x3
#elif CLOUDS_TEMPORAL_UPSCALING == 4
#define clouds_checkerboard_offsets checkerboard_offsets_4x4
#endif
#include "/lib/util/encode.glsl"
#include "/lib/util/math.glsl"
#include "/lib/offset/random.glsl"
#include "/lib/util/spaceConversion.glsl"

vec4 min_of(vec4 a, vec4 b, vec4 c, vec4 d, vec4 e) {
    return min(a, min(b, min(c, min(d, e))));
}

vec4 max_of(vec4 a, vec4 b, vec4 c, vec4 d, vec4 e) {
    return max(a, max(b, max(c, max(d, e))));
}

// Cloud temporal reprojection helpers
float texture_min_4x4(sampler2D s, vec2 coord) {
    vec2 pixel_size = rcp(textureSize(s, 0).xy);

    vec4 samples_0 = textureGather(
        s,
        coord + vec2(2.0 * pixel_size.x, 2.0 * pixel_size.y)
    );
    vec4 samples_1 = textureGather(
        s,
        coord + vec2(-2.0 * pixel_size.x, 2.0 * pixel_size.y)
    );
    vec4 samples_2 = textureGather(
        s,
        coord + vec2(2.0 * pixel_size.x, -2.0 * pixel_size.y)
    );
    vec4 samples_3 = textureGather(
        s,
        coord + vec2(-2.0 * pixel_size.x, -2.0 * pixel_size.y)
    );

    return min(
        min(min_of(samples_0), min_of(samples_1)),
        min(min_of(samples_2), min_of(samples_3))
    );
}

#if defined(WORLD_OVERWORLD)
vec3 reproject_clouds(vec2 uv, float distance_to_cloud) {
    const float planet_radius = 6371e3;
    const float clouds_cumulus_radius = planet_radius + CLOUDS_CUMULUS_ALTITUDE;
    const float clouds_altocumulus_radius
        = planet_radius + CLOUDS_ALTOCUMULUS_ALTITUDE;
    const float clouds_cirrus_radius = planet_radius + CLOUDS_CIRRUS_ALTITUDE;
    const float clouds_cumulus_wind_angle = CLOUDS_CUMULUS_WIND_ANGLE * degree;
    const float clouds_altocumulus_wind_angle
        = CLOUDS_ALTOCUMULUS_WIND_ANGLE * degree;
    const float clouds_cirrus_wind_angle = CLOUDS_CIRRUS_WIND_ANGLE * degree;

    // The volume noise drifts by (t, 0.4·t) in a domain that is rotated by
    // -wind_angle and scaled by vol_cumulus_scale. Reprojection must undo that
    // exact motion, otherwise TAA smears the cloud history.
    const vec2 cumulus_wind = vec2(1.0, 0.4)
        * (0.003 * CLOUDS_CUMULUS_WIND_SPEED / 25.0)
        / (15e-5 * CLOUDS_CUMULUS_SIZE
           * (CLOUDS_CUMULUS_ALTITUDE / 800.0));
    const vec3 clouds_cumulus_velocity = vec3(
        cos(clouds_cumulus_wind_angle) * cumulus_wind.x
            - sin(clouds_cumulus_wind_angle) * cumulus_wind.y,
        0.0,
        sin(clouds_cumulus_wind_angle) * cumulus_wind.x
            + cos(clouds_cumulus_wind_angle) * cumulus_wind.y
    );
    const vec3 clouds_altocumulus_velocity = CLOUDS_ALTOCUMULUS_WIND_SPEED
        * vec3(cos(clouds_altocumulus_wind_angle),
               0.0,
               sin(clouds_altocumulus_wind_angle));
    const vec3 clouds_cirrus_velocity = CLOUDS_CIRRUS_WIND_SPEED
        * vec3(cos(clouds_cirrus_wind_angle),
               0.0,
               sin(clouds_cirrus_wind_angle));

    vec3 view_pos = screen_to_view_space(vec3(uv, 1.0), false, false);
    vec3 scene_pos = view_to_scene_space(view_pos);
    vec3 world_dir = normalize(scene_pos - gbufferModelViewInverse[3].xyz);

    vec3 cloud_pos
        = world_dir * distance_to_cloud + gbufferModelViewInverse[3].xyz;

    // Work out which layer this cloud belongs to
    vec3 velocity;
    vec3 air_cloud_pos
        = vec3(
              0.0,
              CLOUDS_SCALE * (eyeAltitude - SEA_LEVEL) + planet_radius,
              0.0
          )
        + CLOUDS_SCALE * cloud_pos;
    float r = length(air_cloud_pos);

    if (r < clouds_altocumulus_radius) {
        velocity = clouds_cumulus_velocity;
    } else if (r < clouds_cirrus_radius) {
        velocity = clouds_altocumulus_velocity;
    } else {
        velocity = clouds_cirrus_velocity;
    }

    cloud_pos += velocity * frameTime * rcp(CLOUDS_SCALE)
        * float(daylight_cycle_enabled);

    return reproject_scene_space(cloud_pos, false, false);
}
#else
vec3 reproject_clouds(vec2 uv, float distance_to_cloud) {
    const float planet_radius = 6371e3;
    const float clouds_cumulus_radius = planet_radius + CLOUDS_CUMULUS_ALTITUDE;
    const float clouds_altocumulus_radius
        = planet_radius + CLOUDS_ALTOCUMULUS_ALTITUDE;
    const float clouds_cirrus_radius = planet_radius + CLOUDS_CIRRUS_ALTITUDE;
    const float clouds_cumulus_wind_angle = CLOUDS_CUMULUS_WIND_ANGLE * degree;
    const float clouds_altocumulus_wind_angle
        = CLOUDS_ALTOCUMULUS_WIND_ANGLE * degree;
    const float clouds_cirrus_wind_angle = CLOUDS_CIRRUS_WIND_ANGLE * degree;
    const vec3 clouds_cumulus_velocity = CLOUDS_CUMULUS_WIND_SPEED
        * vec3(cos(clouds_cumulus_wind_angle),
               0.0,
               sin(clouds_cumulus_wind_angle));
    const vec3 clouds_altocumulus_velocity = CLOUDS_ALTOCUMULUS_WIND_SPEED
        * vec3(cos(clouds_altocumulus_wind_angle),
               0.0,
               sin(clouds_altocumulus_wind_angle));
    const vec3 clouds_cirrus_velocity = CLOUDS_CIRRUS_WIND_SPEED
        * vec3(cos(clouds_cirrus_wind_angle),
               0.0,
               sin(clouds_cirrus_wind_angle));

    vec3 view_pos = screen_to_view_space(vec3(uv, 1.0), false, false);
    vec3 scene_pos = view_to_scene_space(view_pos);
    vec3 world_dir = normalize(scene_pos - gbufferModelViewInverse[3].xyz);

    vec3 cloud_pos
        = world_dir * distance_to_cloud + gbufferModelViewInverse[3].xyz;

    // Work out which layer this cloud belongs to
    vec3 velocity;
    vec3 air_cloud_pos
        = vec3(
              0.0,
              CLOUDS_SCALE * (eyeAltitude - SEA_LEVEL) + planet_radius,
              0.0
          )
        + CLOUDS_SCALE * cloud_pos;
    float r = length(air_cloud_pos);

    if (r < clouds_altocumulus_radius) {
        velocity = clouds_cumulus_velocity;
    } else if (r < clouds_cirrus_radius) {
        velocity = clouds_altocumulus_velocity;
    } else {
        velocity = clouds_cirrus_velocity;
    }

    cloud_pos += velocity * frameTime * rcp(CLOUDS_SCALE)
        * float(daylight_cycle_enabled);

    return reproject_scene_space(cloud_pos, false, false);
}
#endif


void main() {
    const int checkerboard_area
        = CLOUDS_TEMPORAL_UPSCALING * CLOUDS_TEMPORAL_UPSCALING;

    ivec2 dst_texel = ivec2(gl_FragCoord.xy);
    ivec2 src_texel = clamp(
        dst_texel / CLOUDS_TEMPORAL_UPSCALING,
        ivec2(0),
        ivec2(vec2(textureSize(colortex9, 0).xy) * taau_render_scale - 1.0)
    );

    vec4 current = texelFetch(colortex9, src_texel, 0);
    vec2 current_data = texelFetch(colortex10, src_texel, 0).xy;
    float depth = texelFetch(depthtex1, dst_texel, 0).x;

    bool is_hand;
    fix_hand_depth(depth, is_hand);

    // -----------------------------------------
    //   Combined depth buffer for LoD terrain
    // -----------------------------------------

#ifdef LOD_MOD_ACTIVE
    // Check for LoD terrain
    float depth_lod = texelFetch(lod_depth_tex_shading, dst_texel, 0).x;
    bool is_lod = is_lod_terrain(depth, depth_lod);

    float depth_linear
        = screen_to_view_space_depth(gbufferProjectionInverse, depth);
    float depth_linear_dh
        = screen_to_view_space_depth(lod_projection_matrix_inverse, depth_lod);

    combined_depth = is_lod
        ? view_to_screen_space_depth(
              combined_projection_matrix,
              depth_linear_dh
          )
        : view_to_screen_space_depth(combined_projection_matrix, depth_linear);

    if (depth >= 1.0 && !is_lod) {
        // Sky
        combined_depth = 1.0;
    } else if (is_hand) {
        // 0 signals hand
        combined_depth = 0.0;
    }
#else
    const bool is_lod = false;
#endif

    // --------------------
    //   Clouds upscaling
    // --------------------

#if !defined WORLD_OVERWORLD
    return;
#endif

    // Only needed when upscaling; at native scale keep the original UV.
    vec2 uv_clamped = taau_render_scale < 1.0
        ? clamp(uv, 0.0, 0.95)
        : uv;

    float apparent_distance = current_data.x;
    float ambient_scattering = current_data.y;

    // Find the closest cloud distance between the current frame and a 4x4 area
    // of the previous frame
    float closest_distance = min(
        apparent_distance,
        texture_min_4x4(colortex12, uv_clamped * taau_render_scale)
    );

    // Early exit if clouds covered by terrain
    if (depth != 1.0) {
        float view_distance_squared
            = length_squared(screen_to_view_space(vec3(uv, depth), true));
        if (view_distance_squared < sqr(closest_distance) || is_hand) {
            clouds_history = current;
            clouds_data.x = 1e6; // apparent distance
            clouds_data.y = 0.0; // pixel age
            clouds_data.z = 0.0; // ambient scattering
            return;
        }
    }

    // Reproject clouds
    vec2 previous_uv = reproject_clouds(uv, closest_distance).xy;

    vec2 previous_uv_clamped = taau_render_scale < 1.0
        ? clamp(previous_uv, vec2(0.0),
                1.0 - 2.0 * view_pixel_size / taau_render_scale)
        : previous_uv;

    vec4 history = max0(catmull_rom_filter_fast(
        colortex11,
        previous_uv_clamped * taau_render_scale,
        0.5
    ));
    vec3 history_data
        = texture(colortex12, previous_uv_clamped * taau_render_scale).xyz;

    // Depth at the previous position
#ifdef DSSAO_ENABLED
    float history_depth
        = 1.0 - max_of(textureGather(colortex14, previous_uv_clamped, 0));
#else
    float history_depth = texture(combined_depth_tex, previous_uv_clamped * taau_render_scale).x;
#endif

    // Get distance to terrain in the previous frame
    float distance_to_terrain_squared = length_squared(screen_to_view_space(
        combined_projection_matrix_inverse,
        vec3(previous_uv, history_depth),
        true
    ));

    // Work out whether the history should be invalidated
    bool disocclusion = clamp01(previous_uv) != previous_uv;
    disocclusion = disocclusion
        || (history_depth < 1.0
            && distance_to_terrain_squared < sqr(closest_distance));
    disocclusion = disocclusion || history_depth == 0.0; // Signals hand
    disocclusion = disocclusion || any(isnan(history));
    disocclusion = disocclusion || world_age_changed;

    // Replace history if a disocclusion was detected
    if (disocclusion) {
        history = current;
    }

    // Perform neighbourhood clamping when moving quickly relative to the clouds
    float velocity = rcp(sqr(frameTime))
        * length_squared(cameraPosition - previousCameraPosition);
    float velocity_factor = 75.0 * velocity / max(sqr(closest_distance), eps);
    velocity_factor = velocity_factor / (velocity_factor + 1.0);

    if (velocity_factor > 0.1) {
        // Fetch 3x3 neighborhood
        vec4 a = texelFetch(colortex9, src_texel + ivec2(-1, -1), 0);
        vec4 b = texelFetch(colortex9, src_texel + ivec2(0, -1), 0);
        vec4 c = texelFetch(colortex9, src_texel + ivec2(1, -1), 0);
        vec4 d = texelFetch(colortex9, src_texel + ivec2(-1, 0), 0);
        vec4 f = texelFetch(colortex9, src_texel + ivec2(1, 0), 0);
        vec4 g = texelFetch(colortex9, src_texel + ivec2(-1, 1), 0);
        vec4 h = texelFetch(colortex9, src_texel + ivec2(0, 1), 0);
        vec4 i = texelFetch(colortex9, src_texel + ivec2(1, 1), 0);
        vec4 e = current;

        // Soft minimum and maximum ("Hybrid Reconstruction Antialiasing")
        //        b         a b c
        // (min d e f + min d e f) / 2
        //        h         g h i
        vec4 aabb_min = min_of(b, d, e, f, h);
        aabb_min += min_of(aabb_min, a, c, g, i);
        aabb_min *= 0.5;
        aabb_min = max0(aabb_min);

        vec4 aabb_max = max_of(b, d, e, f, h);
        aabb_max += max_of(aabb_max, a, c, g, i);
        aabb_max *= 0.5;
        aabb_max = max0(aabb_max);

        history
            = mix(history, clamp(history, aabb_min, aabb_max), velocity_factor);
    }

    // Get previous pixel age and apparent distance
    float apparent_distance_history = history_data.x;
    apparent_distance_history
        = disocclusion ? apparent_distance : apparent_distance_history;

    // Checkerboard upscaling
    ivec2 offset_0 = dst_texel % CLOUDS_TEMPORAL_UPSCALING;
    ivec2 offset_1
        = clouds_checkerboard_offsets[frameCounter % checkerboard_area];
    if (offset_0 != offset_1 && !disocclusion) {
        current = history;
        apparent_distance = min(apparent_distance, apparent_distance_history);
        ambient_scattering = history_data.z;
    }

    float pixel_age = max0(history_data.y) * float(!disocclusion);
    float history_weight = 1.0 - rcp(max(pixel_age - checkerboard_area, 1.0));

    if (taau_render_scale >= 1.0) {
        // Offcenter rejection (native TAA path)
        vec2 pixel_center_offset
            = 1.0 - abs(fract(previous_uv * view_res) * 2.0 - 1.0);
        float offcenter_rejection
            = sqrt(pixel_center_offset.x * pixel_center_offset.y);
        offcenter_rejection = mix(1.0, offcenter_rejection, history_weight);

        history_weight *= offcenter_rejection;
    }

    clouds_history = max0(mix(current, history, history_weight));
    clouds_data.x
        = mix(apparent_distance, apparent_distance_history, history_weight);
    clouds_data.y = min(++pixel_age, CLOUDS_ACCUMULATION_LIMIT);
    clouds_data.z = mix(ambient_scattering, history_data.z, history_weight);
}
