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
#define PROGRAM_COMPOSITE0
#define fsh
#include "/lib/global.glsl"

layout(location = 0) out vec4 fog_transmittance;
layout(location = 1) out vec3 fog_scattering;

/* RENDERTARGETS: 6,7 */

in vec2 uv;

flat in vec3 ambient_color;
flat in vec3 light_color;

#if defined WORLD_OVERWORLD
#include "/lib/atmos/overworld/parameters.glsl"
flat in OverworldFogParameters fog_params;
#endif

// ------------
//   Uniforms
// ------------

uniform sampler2D noisetex;

uniform sampler3D worley_swirley_sampler; // 3D worley noise
uniform sampler2D colortex1; // gbuffer data
uniform sampler2D colortex3; // translucent color
uniform sampler2D colortex4; // sky map
uniform sampler2D colortex8; // cloud shadow map

uniform sampler2D depthtex0;
uniform sampler2D depthtex1;

#ifndef WORLD_NETHER
#ifdef SHADOW
uniform sampler2D shadowtex0;
uniform sampler2D shadowtex1;
#ifdef SHADOW_COLOR
uniform sampler2D shadowcolor0;
#endif
#endif
#endif

uniform mat4 gbufferModelView;
uniform mat4 gbufferModelViewInverse;
uniform mat4 gbufferProjection;
uniform mat4 gbufferProjectionInverse;

uniform mat4 shadowModelView;
uniform mat4 shadowModelViewInverse;
uniform mat4 shadowProjection;
uniform mat4 shadowProjectionInverse;

uniform vec3 cameraPosition;

uniform float near;
uniform float far;

uniform float blindness;
uniform float darknessFactor;
uniform float eyeAltitude;
uniform float rainStrength;

uniform float sunAngle;
uniform float frameTimeCounter;

uniform int isEyeInWater;
uniform int frameCounter;

uniform vec3 light_dir;
uniform vec3 sun_dir;
uniform vec3 moon_dir;

uniform vec2 view_res;
uniform vec2 view_pixel_size;
uniform vec2 taa_offset;

uniform float eye_skylight;

// ------------
//   Includes
// ------------

#if defined WORLD_OVERWORLD
#include "/lib/atmos/overworld/density.glsl"
#include "/lib/atmos/air/atmosphere.glsl"

// Distance to the fog volume boundary. The froxel bake clamps segments to the
// same ground/top limits, so the lookup must match.
float ap_lookup_fog_distance(vec2 screen_uv) {
    vec2 ndc = screen_uv * 2.0 - 1.0;
    vec4 view_pos = gbufferProjectionInverse * vec4(ndc, 1.0, 1.0);
    vec3 world_dir = normalize(
        mat3(gbufferModelViewInverse) * normalize(view_pos.xyz / view_pos.w)
    );

    float camera_radius = planet_radius + max(eyeAltitude - SEA_LEVEL, 0.0);

    if (dot(vec3(0.0, camera_radius, 0.0), world_dir) < 0.0) {
        return intersect_sphere(
            dot(vec3(0.0, 1.0, 0.0), world_dir),
            camera_radius,
            planet_radius
        ).x;
    }

    if (world_dir.y > 1e-4) {
        return (planet_radius + air_fog_volume_top - camera_radius)
            / world_dir.y;
    }

    return -1.0;
}

mat2x3 resolve_fog(vec2 screen_uv, float depth) {
#if defined AERIAL_PERSPECTIVE
    return atmosphere_aerial_perspective(
        screen_uv, depth, ap_lookup_fog_distance(screen_uv)
    );
#else
    return mat2x3(vec3(0.0), vec3(1.0));
#endif
}

#if defined AERIAL_PERSPECTIVE
#include "/lib/light/pcss.glsl"
vec4 fog_light_shaft(vec3 world_end_pos, float dither) {
#if defined SHADOW
    vec3 ray_start = gbufferModelViewInverse[3].xyz + cameraPosition;
    vec3 ray = world_end_pos - ray_start;
    float ray_length = length(ray);
    if (ray_length <= eps) {
        return vec4(1.0);
    }
    vec3 ray_dir = ray * rcp(ray_length);

    // Concentrate all steps inside the shadow map's effective range.
    float shadow_range = min(ray_length, shadowDistance * 1.414);
    const int step_count = 16;
    float step_length = shadow_range * rcp(float(step_count));
    vec3 world_step = ray_dir * step_length;
    vec3 sample_pos = ray_start + world_step * dither;

    vec3 shadow_pos = transform(shadowModelView, sample_pos - cameraPosition);
    shadow_pos = project_ortho(shadowProjection, shadow_pos);
    vec3 shadow_step = diagonal(shadowProjection).xyz * (mat3(shadowModelView) * world_step);

    vec3 weighted_light = vec3(0.0);
    float weighted_vis = 0.0;
    float total_weight = 0.0;

    for (int i = 0; i < step_count; ++i, sample_pos += world_step, shadow_pos += shadow_step) {
        vec4 d = air_fog_density(sample_pos);
        float weight = max(dot(d.xyz, vec3(0.25, 1.0, 1.0)), 1e-4);

        vec3 shadow_uv = distort_shadow_space(shadow_pos) * 0.5 + 0.5;

        if (clamp01(shadow_uv) != shadow_uv) {
            weighted_light += weight;
            weighted_vis += weight;
            total_weight += weight;
            continue;
        }

        ivec2 shadow_texel = ivec2(
            shadow_uv.xy * float(shadowMapResolution) * MC_SHADOW_QUALITY
        );
        float depth1 = texelFetch(shadowtex1, shadow_texel, 0).x;
        float vis = step(shadow_uv.z, depth1);

#ifdef SHADOW_COLOR
        float depth0 = texelFetch(shadowtex0, shadow_texel, 0).x;
        vec3 color = clamp01(texelFetch(shadowcolor0, shadow_texel, 0).rgb * 4.0);
        float color_weight = step(depth0, shadow_uv.z) * step(eps, max_of(color));
        vec3 shaft_tint = mix(vec3(1.0), color, color_weight);
        weighted_light += shaft_tint * (vis * weight);
#else
        weighted_light += vec3(vis * weight);
#endif
        weighted_vis += vis * weight;
        total_weight += weight;
    }

    float inv_weight = rcp(max(total_weight, eps));
    vec3 shadow_color = weighted_light * inv_weight;
    float shadow_vis = weighted_vis * inv_weight;

    // Blend unshadowed tail beyond shadowDistance smoothly.
    float shadow_fraction = shadow_range * rcp(ray_length);
    return vec4(
        mix(vec3(1.0), shadow_color, shadow_fraction),
        mix(1.0, shadow_vis, shadow_fraction)
    );
#else
    return vec4(1.0);
#endif
}
#endif
#endif

#if defined WORLD_END
#if !defined INCLUDE_FOG_END_FOG_VL
#define INCLUDE_FOG_END_FOG_VL

#include "/lib/light/pcss.glsl"
#include "/lib/util/color.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/phaseFunctions.glsl"

float end_fog_density(vec3 world_pos) {
    const float falloff_start = 64.0;
    const float falloff_half_life = 7.0;

    const float mul = -rcp(falloff_half_life);
    const float add = -mul * falloff_start;

    float density = exp2(min(world_pos.y * mul + add, 0.0));

    // fade away below the island
    density *= linear_step(0.0, 64.0, world_pos.y);

    return density;
}

vec3 end_fog_emission(vec3 world_pos) {
    const vec3 main_col
        = from_srgb(vec3(END_AMBIENT_R, END_AMBIENT_G, END_AMBIENT_B))
        * END_AMBIENT_I;
    const vec3 alt_col = 0.5 * vec3(0.25, 1.0, 0.5);
    const vec3 wind0 = vec3(1.0, 0.1, 0.5) * 0.01;
    const vec3 wind1 = vec3(-0.7, -0.1, -0.1) * 0.05;

    float base_noise
        = texture(worley_swirley_sampler, 0.02 * world_pos + wind0 * frameTimeCounter).x;
    float detail_nose
        = texture(worley_swirley_sampler, 0.04 * world_pos + wind1 * frameTimeCounter).x
            * 0.8
        - 0.4;
    float color_noise = texture(worley_swirley_sampler, 0.02 * world_pos + 0.2).x;

    float density = max0(linear_step(0.6, 0.9, base_noise) + detail_nose);
    float color_mix = linear_step(0.5, 0.7, color_noise);

    float view_dist = distance(world_pos, cameraPosition);
    float fade_near = 1.0 - exp2(-0.1 * view_dist);
    float fade_far = exp2(-0.05 * view_dist);
    float fade_height = exp2(-0.05 * (max0(cameraPosition.y - 120.0)))
        * linear_step(0.0, 64.0, world_pos.y);

    return mix(main_col, alt_col, color_mix)
        * (density * fade_near * fade_far * fade_height);
}

mat2x3 raymarch_end_fog(
    vec3 world_start_pos,
    vec3 world_end_pos,
    bool sky,
    float dither
) {
    const uint min_step_count = 16;
    const uint max_step_count = 25;
    const float volume_top = 256.0;
    const float volume_bottom = 0.0;
    const float step_count_growth = 0.5;

    const vec3 end_color
        = from_srgb(vec3(END_AMBIENT_R, END_AMBIENT_G, END_AMBIENT_B));
    const float density_scale = 0.01;
    const vec3 absorption_coeff = exp2(-end_color) * density_scale;
    const vec3 scattering_coeff = vec3(1.0) * density_scale;
    const vec3 extinction_coeff = absorption_coeff + scattering_coeff;

    const uint multiple_scattering_iterations = 4;

    vec3 world_dir = world_end_pos - world_start_pos;
    float ray_length;
    length_normalize(world_dir, world_dir, ray_length);

    float distance_to_lower_plane = (volume_bottom - eyeAltitude) / world_dir.y;
    float distance_to_upper_plane = (volume_top - eyeAltitude) / world_dir.y;
    float distance_to_volume_start, distance_to_volume_end;

    if (eyeAltitude < volume_bottom) {
        // Below volume
        distance_to_volume_start = distance_to_lower_plane;
        distance_to_volume_end
            = world_dir.y < 0.0 ? -1.0 : distance_to_upper_plane;
    } else if (eyeAltitude < volume_top) {
        // Inside volume
        distance_to_volume_start = 0.0;
        distance_to_volume_end = world_dir.y < 0.0
            ? distance_to_lower_plane
            : distance_to_upper_plane;
    } else {
        // Above volume
        distance_to_volume_start = distance_to_upper_plane;
        distance_to_volume_end
            = world_dir.y < 0.0 ? distance_to_upper_plane : -1.0;
    }

    if (distance_to_volume_end < 0.0) {
        return mat2x3(vec3(0.0), vec3(1.0));
    }

    ray_length = sky ? distance_to_volume_end : ray_length;
    ray_length = clamp(ray_length - distance_to_volume_start, 0.0, far);

    // Adjust step count based on ray length
    uint step_count
        = uint(float(min_step_count) + step_count_growth * ray_length);
    step_count = min(step_count, max_step_count);

    float step_length = ray_length * rcp(float(step_count));
    vec3 world_step = world_dir * step_length;

    // Jitter ray origin
    vec3 world_pos = world_start_pos
        + world_dir * (distance_to_volume_start + step_length * dither);

    // Space conversions

    vec3 shadow_pos = transform(shadowModelView, world_pos - cameraPosition);
    shadow_pos = project_ortho(shadowProjection, shadow_pos);

    vec3 shadow_step = mat3(shadowModelView) * world_step;
    shadow_step = diagonal(shadowProjection).xyz * shadow_step;

    // Calculations moved out of the loop

    float LoV = dot(world_dir, light_dir);

    vec3 scattering = vec3(0.0);
    vec3 transmittance = vec3(1.0);

    for (int i = 0; i < step_count;
         ++i, world_pos += world_step, shadow_pos += shadow_step) {
        vec3 shadow_screen_pos = distort_shadow_space(shadow_pos) * 0.5 + 0.5;

#ifdef SHADOW
        ivec2 shadow_texel = ivec2(
            shadow_screen_pos.xy * shadowMapResolution * MC_SHADOW_QUALITY
        );
        float depth0 = texelFetch(shadowtex0, shadow_texel, 0).x;
        float depth1 = texelFetch(shadowtex1, shadow_texel, 0).x;
        float shadow = step(
            float(clamp01(shadow_screen_pos) == shadow_screen_pos)
                * shadow_screen_pos.z,
            depth1
        );
#else
#define shadow 1.0
#endif

        float density = end_fog_density(world_pos) * END_FOG_INTENSITY * step_length;

        vec3 step_optical_depth = extinction_coeff * density;
        vec3 step_transmittance = exp2(-step_optical_depth * 1.44269504);
        vec3 step_transmitted_fraction
            = (1.0 - step_transmittance) / max(step_optical_depth, eps);

        vec3 visible_scattering = step_transmitted_fraction * transmittance;

        float anisotropy = 1.0;
        float scattering_amount = 1.0;
        for (uint i = 0u; i < multiple_scattering_iterations; ++i) {
            float mie_phase
                = 0.7 * henyey_greenstein_phase(LoV, 0.5 * anisotropy)
                + 0.3 * isotropic_phase;

            // Sunlight
            scattering += density * light_color * mie_phase * shadow
                * visible_scattering * scattering_amount;

            // Ambient light
            scattering += density * ambient_color * isotropic_phase
                * visible_scattering * scattering_amount;

            anisotropy *= 0.5;
            scattering_amount *= 0.5;
        }

#ifdef END_GLOW
        // Emission
        scattering
            += 4.0 * end_fog_emission(world_pos) * step_length * transmittance;
#endif

        transmittance *= step_transmittance;
    }

    scattering *= scattering_coeff;
    transmittance = pow(transmittance, vec3(0.75));

    return mat2x3(scattering, transmittance);
}

#endif // INCLUDE_FOG_END_FOG_VL

#endif

#if !defined INCLUDE_FOG_WATER_FOG_VL
#define INCLUDE_FOG_WATER_FOG_VL

#include "/lib/light/pcss.glsl"
#include "/lib/util/color.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/phaseFunctions.glsl"

const float max_ray_length = 50.0;

mat2x3 raymarch_water_fog(
    vec3 world_start_pos,
    vec3 world_end_pos,
    bool sky,
    float dither
) {
    const uint min_step_count = 16;
    const uint max_step_count = 25;
    const float step_count_growth = 0.5;

    const vec2 caustics_dir_0 = vec2(cos(0.5), sin(0.5));
    const vec2 caustics_dir_1 = vec2(cos(3.0), sin(3.0));

    const vec3 absorption_coeff
        = vec3(
              WATER_ABSORPTION_R_UNDERWATER,
              WATER_ABSORPTION_G_UNDERWATER,
              WATER_ABSORPTION_B_UNDERWATER
          )
        * rec709_to_working_color;
    const vec3 scattering_coeff = vec3(WATER_SCATTERING_UNDERWATER);
    const vec3 extinction_coeff = absorption_coeff + scattering_coeff;

    const uint multiple_scattering_iterations = 4;

    vec3 world_dir = world_end_pos - world_start_pos;
    float ray_length;
    length_normalize(world_dir, world_dir, ray_length);
    if (sky || ray_length > max_ray_length) {
        ray_length = max_ray_length;
    }

    // Adjust step count based on ray length
    uint step_count
        = uint(float(min_step_count) + step_count_growth * ray_length);
    step_count = min(step_count, max_step_count);

    float step_length = ray_length * rcp(float(step_count));
    vec3 world_step = world_dir * step_length;

    // Jitter ray origin
    vec3 world_pos = world_start_pos + world_dir * step_length * dither;

    // Space conversions

    vec3 shadow_pos = transform(shadowModelView, world_pos - cameraPosition);
    shadow_pos = project_ortho(shadowProjection, shadow_pos);

    vec3 shadow_step = mat3(shadowModelView) * world_step;
    shadow_step = diagonal(shadowProjection).xyz * shadow_step;

    vec2 caustics_pos = (mat3(shadowModelView) * mod(world_pos, 512.0)).xy;
    vec2 caustics_step = (mat3(shadowModelView) * world_step).xy;

    // Calculations moved out of the loop

    float t = frameTimeCounter * 0.25;
    float skylight = eye_skylight;

    float LoV = dot(world_dir, light_dir);

    vec3 step_transmittance = exp2(-extinction_coeff * (step_length * 1.44269504));

    vec3 scattering = vec3(0.0);
    vec3 transmittance = vec3(1.0);

    for (int i = 0; i < step_count; ++i,
             world_pos += world_step,
             shadow_pos += shadow_step,
             caustics_pos += caustics_step) {
        vec3 shadow_screen_pos = distort_shadow_space(shadow_pos) * 0.5 + 0.5;

#if defined SHADOW && (defined WORLD_OVERWORLD || defined WORLD_END)
        ivec2 shadow_texel = ivec2(
            shadow_screen_pos.xy * shadowMapResolution * MC_SHADOW_QUALITY
        );
        float depth0 = texelFetch(shadowtex0, shadow_texel, 0).x;
        float depth1 = texelFetch(shadowtex1, shadow_texel, 0).x;
        float shadow = step(
            float(clamp01(shadow_screen_pos) == shadow_screen_pos)
                * shadow_screen_pos.z,
            depth1
        );

        // Calculate sunlight transmittance through the volume
        float distance_traveled = abs(depth0 - shadow_screen_pos.z)
            * -shadowProjectionInverse[2].z * rcp(SHADOW_DEPTH_SCALE);

        // Guess the transmittance to sky using trigonometry
        float distance_traveled_sky = distance_traveled * light_dir.y;
        distance_traveled_sky = min(
            distance_traveled_sky,
            15.0 - 15.0 * eye_skylight + max0(eyeAltitude - world_pos.y)
        );
#else
#define shadow 1.0
#define distance_traveled 0.0
        float distance_traveled_sky
            = 15.0 - 15.0 * eye_skylight + max0(eyeAltitude - world_pos.y);
#endif

        vec3 light_transmittance
            = exp2(-extinction_coeff * (distance_traveled * 1.44269504)) * shadow;
        vec3 sky_transmittance = exp2(-extinction_coeff * (distance_traveled_sky * 1.44269504));

        // Caustics pattern to create underwater light shafts
        float caustics = 0.67
            * texture(noisetex, (caustics_pos + caustics_dir_0 * t) * 0.02).y;
        caustics += 0.33
            * texture(noisetex, (caustics_pos + caustics_dir_1 * t) * 0.04).y;
        caustics = linear_step(0.4, 0.5, caustics) + 0.15;

        float anisotropy = 1.0;
        float scattering_amount = 1.0;
        for (uint i = 0u; i < multiple_scattering_iterations; ++i) {
            float mie_phase
                = 0.7 * henyey_greenstein_phase(LoV, 0.5 * anisotropy)
                + 0.3 * isotropic_phase;

            // Sunlight/moonlight
            scattering += light_color * caustics * mie_phase
                * light_transmittance * transmittance * scattering_amount;

            // Skylight
            scattering += ambient_color * isotropic_phase * transmittance
                * scattering_amount * sky_transmittance;

            anisotropy *= 0.5;
            scattering_amount *= 0.5;
            light_transmittance = sqrt(light_transmittance);
            sky_transmittance = sqrt(sky_transmittance);
        }

        transmittance *= step_transmittance;
    }

    scattering
        *= (1.0 - step_transmittance) * scattering_coeff / extinction_coeff;
    transmittance = pow(transmittance, vec3(0.75));

    return mat2x3(scattering, transmittance);
}

#endif // INCLUDE_FOG_WATER_FOG_VL

#include "/lib/util/lodMod.glsl"
#include "/lib/util/encode.glsl"
#include "/lib/offset/random.glsl"
#include "/lib/util/spaceConversion.glsl"

void main() {
    const float volumetric_light_render_scale = 0.5;
    ivec2 fog_texel = ivec2(gl_FragCoord.xy);
    ivec2 view_texel
        = ivec2(gl_FragCoord.xy * taau_render_scale * rcp(volumetric_light_render_scale));

    float depth0 = texelFetch(depthtex0, view_texel, 0).x;
    vec4 gbuffer_data_0 = texelFetch(colortex1, view_texel, 0);

#ifdef LOD_MOD_ACTIVE
    mat4 projection_matrix, projection_matrix_inverse;
    bool is_lod;
    float depth_lod = texelFetch(lod_depth_tex, view_texel, 0).x;

    if (depth0 == 1.0) {
        is_lod = true;
        depth0 = depth_lod;
        projection_matrix = lod_projection_matrix;
        projection_matrix_inverse = lod_projection_matrix_inverse;
    } else {
        is_lod = false;
        projection_matrix = gbufferProjection;
        projection_matrix_inverse = gbufferProjectionInverse;
    }
#else
#define is_lod false
#define projection_matrix gbufferProjection
#define projection_matrix_inverse gbufferProjectionInverse
#endif

    vec3 view_pos = screen_to_view_space(
        projection_matrix_inverse,
        vec3(uv, depth0),
        true
    );
    vec3 scene_pos = view_to_scene_space(view_pos);
    vec3 world_pos = scene_pos + cameraPosition;

    float dither = texelFetch(noisetex, fog_texel & 511, 0).b;
    dither = r1(frameCounter, dither);

    vec3 world_start_pos = gbufferModelViewInverse[3].xyz + cameraPosition;
    vec3 world_end_pos = world_pos;

    // Volumetric lighting

#if defined VL
    switch (isEyeInWater) {
        case 0:
#if defined WORLD_OVERWORLD
#if defined AERIAL_PERSPECTIVE
            mat2x3 fog = depth0 >= 1.0
                ? resolve_fog(uv, length(view_pos))
                : mat2x3(vec3(0.0), vec3(1.0));
            vec4 shaft = depth0 < 1.0
                ? fog_light_shaft(world_end_pos, dither)
                : vec4(1.0);
#else
            mat2x3 fog = resolve_fog(uv, length(view_pos));
            vec4 shaft = vec4(1.0);
#endif
#elif defined WORLD_NETHER
            mat2x3 fog = mat2x3(vec3(0.0), vec3(1.0));
            vec4 shaft = vec4(1.0);
#elif defined WORLD_END
            mat2x3 fog = raymarch_end_fog(
                world_start_pos,
                world_end_pos,
                depth0 == 1.0,
                dither
            );
            vec4 shaft = vec4(1.0);
#endif

            fog_scattering = fog[0];
#if defined WORLD_OVERWORLD && defined AERIAL_PERSPECTIVE
            fog_transmittance = shaft;
#else
            fog_transmittance = vec4(fog[1], shaft.a);
#endif

            break;

        case 1:
            mat2x3 water_fog = raymarch_water_fog(
                world_start_pos,
                world_end_pos,
                depth0 == 1.0,
                dither
            );

            fog_scattering = water_fog[0];
            fog_transmittance = vec4(water_fog[1], 1.0);

            break;

        default:
            fog_scattering = vec3(0.0);
            fog_transmittance = vec4(1.0);

            break;

        // Prevent potential game crash due to empty switch statement
        case -1:
            break;
    }
#else
    fog_scattering = vec3(0.0);
    fog_transmittance = vec4(1.0);
#endif

}
