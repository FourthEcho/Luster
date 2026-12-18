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

uniform sampler3D cloud_curl_sampler; // .w = 3D worley noise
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
uniform sampler2D shadowcolor0;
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

float shaft_shadow_bilinear(sampler2D depth_tex, vec2 shadow_uv_xy, float ref_z, float shadow_res) {
    vec2 tex_coord = shadow_uv_xy * shadow_res - 0.5;
    ivec2 base = ivec2(floor(tex_coord));
    vec2 f = fract(tex_coord);
    int max_idx = int(shadow_res) - 1;

    ivec2 p00 = clamp(base, ivec2(0), ivec2(max_idx));
    ivec2 p10 = clamp(base + ivec2(1, 0), ivec2(0), ivec2(max_idx));
    ivec2 p01 = clamp(base + ivec2(0, 1), ivec2(0), ivec2(max_idx));
    ivec2 p11 = clamp(base + ivec2(1, 1), ivec2(0), ivec2(max_idx));

    float v00 = step(ref_z, texelFetch(depth_tex, p00, 0).x);
    float v10 = step(ref_z, texelFetch(depth_tex, p10, 0).x);
    float v01 = step(ref_z, texelFetch(depth_tex, p01, 0).x);
    float v11 = step(ref_z, texelFetch(depth_tex, p11, 0).x);

    return mix(mix(v00, v10, f.x), mix(v01, v11, f.x), f.y);
}

vec2 shaft_shadow_view_to_cloud_uv(vec3 shadow_view_pos) {
    const float cloud_shadow_extent = 256.0 / (CLOUDS_SCALE / 10.0);
    vec2 p = shadow_view_pos.xy / cloud_shadow_extent;
    p /= 1.0 + length(p);
    return p * 0.5 + 0.5;
}

vec3 fog_light_shaft(vec3 ray_start, vec3 ray_dir, float ray_length, float dither) {
#if defined SHADOW
    if (ray_length <= eps) {
        return vec3(0.0);
    }

    // Integrate shadowed direct sun/moon fog scattering only inside the
    // shadow map's effective range; prepare_a.csh smoothly fades unshadowed
    // direct fog scattering back in across the same boundary.
    const float shadow_end = shadowDistance * 1.414;
    const float shadow_fade_len = shadowDistance * 0.25;
    float shadow_range = min(ray_length, shadow_end);
    int step_count = clamp(int(16.0 + 0.25 * shadow_range), 16, 32);

    vec3 shadow_view_start = transform(shadowModelView, ray_start - cameraPosition);
    vec3 shadow_view_dir = mat3(shadowModelView) * ray_dir;
    vec3 shadow_clip_start = project_ortho(shadowProjection, shadow_view_start);
    vec3 shadow_clip_dir = diagonal(shadowProjection).xyz * shadow_view_dir;

    float shadow_res = float(shadowMapResolution) * MC_SHADOW_QUALITY;
    vec2 cloud_shadow_scale = vec2(512.0) / vec2(textureSize(colortex8, 0));

    // Match the 4-order phase function used in world0/prepare_a.csh.
    float nu = dot(ray_dir, light_dir);
    vec3 rayleigh_ph = rayleigh_phase(nu) * (1.0 + 0.5 + 0.25 + 0.125);
    float mie_ph = 0.0;
    float mist_ph = 0.0;
    float amount = 1.0;
    float mie_anisotropy = 1.0;
    float mist_anisotropy = 1.0;
    float angular_radius
        = (sunAngle < 0.5 ? SUN_ANGULAR_RADIUS : MOON_ANGULAR_RADIUS) * degree;
    for (int i = 0; i < 4; ++i) {
        mie_ph += amount * nvidia_phase_area(
            nu,
            AIR_FOG_MIE_ANISOTROPY * mie_anisotropy,
            1.0,
            angular_radius
        );
        float g_mist = AIR_FOG_MIST_ANISOTROPY * mist_anisotropy;
        float mist_order = mix(
            cornette_shanks_phase(nu, g_mist),
            henyey_greenstein_phase(nu, -g_mist * rcp_pi),
            AIR_FOG_MIST_ANISOTROPY * 0.25
        );
        mist_ph += amount * mist_order;
        amount *= 0.5;
        mie_anisotropy *= 0.7;
        mist_anisotropy *= 0.5;
    }

    vec3 throughput = vec3(1.0);
    vec3 scattering = vec3(0.0);
    float t_prev = 0.0;

    float cloud_sun_fade = smoothstep(0.05, 0.15, light_dir.y);

    for (int i = 0; i < step_count; ++i) {
        // Near-biased quadratic spacing concentrates samples close to the camera
        // and matches prepare_a.csh's squared slice distribution.
        float u_next = float(i + 1) * rcp(float(step_count));
        float t_next = shadow_range * (u_next * u_next);
        float dt = t_next - t_prev;
        float t = mix(t_prev, t_next, dither);
        t_prev = t_next;

        vec3 sample_pos = ray_start + ray_dir * t;
        vec3 shadow_view_pos = shadow_view_start + shadow_view_dir * t;
        vec3 shadow_pos = shadow_clip_start + shadow_clip_dir * t;

        vec4 d = air_fog_density(sample_pos);
        vec3 fog_rlh = fog_params.rayleigh_scattering_coeff * d.x;
        vec3 fog_mie = fog_params.mie_scattering_coeff * d.y;
        vec3 fog_mist = fog_params.mist_scattering_coeff * d.z;
        vec3 extinction = fog_rlh
            + fog_params.mie_extinction_coeff * d.y
            + fog_params.mist_extinction_coeff * d.z
            + fog_params.ozone_extinction_coeff * d.w;

        vec3 step_transmittance = exp2(-extinction * (dt * 1.44269504));
        vec3 step_transmitted_fraction
            = (1.0 - step_transmittance) / max(extinction, vec3(1e-15));
        vec3 visible_scattering = step_transmitted_fraction * throughput;

        vec3 shadow_vis = vec3(1.0);
        vec3 shadow_uv = distort_shadow_space(shadow_pos) * 0.5 + 0.5;
        if (clamp01(shadow_uv) == shadow_uv) {
            float vis = shaft_shadow_bilinear(shadowtex1, shadow_uv.xy, shadow_uv.z, shadow_res);
            float vis0 = shaft_shadow_bilinear(shadowtex0, shadow_uv.xy, shadow_uv.z, shadow_res);
            vec3 color = clamp01(texture(shadowcolor0, shadow_uv.xy).rgb * 4.0);
            float color_weight = clamp01(vis - vis0) * step(eps, max_of(color));
            vec3 shaft_tint = mix(vec3(1.0), color, color_weight);
            shadow_vis = shaft_tint * vis;
        }

#ifdef CLOUD_SHADOWS
        if (cloud_sun_fade > 0.0) {
            vec2 cloud_uv = shaft_shadow_view_to_cloud_uv(shadow_view_pos) * cloud_shadow_scale;
            if (clamp01(cloud_uv) == cloud_uv) {
                float altitude_fraction = linear_step(
                    SEA_LEVEL + CLOUDS_CUMULUS_ALTITUDE,
                    SEA_LEVEL + CLOUDS_CUMULUS_ALTITUDE + CLOUDS_CUMULUS_DEPTH,
                    sample_pos.y
                );
                float cloud_fade = cloud_sun_fade * clamp01(1.0 - altitude_fraction);
                float cloud_shadow = texture(colortex8, cloud_uv).x;
                cloud_shadow = mix(1.0, cloud_shadow, cloud_fade);
                const float cloud_shadows_intensity = 0.8;
                shadow_vis *= mix(1.0, cloud_shadow, cloud_shadows_intensity);
            }
        }
#endif

        float shaft_weight = 1.0 - smoothstep(
            shadow_end - shadow_fade_len,
            shadow_end,
            t
        );
        vec3 direct_coeff = fog_rlh * rayleigh_ph
            + fog_mie * mie_ph
            + fog_mist * mist_ph;
        scattering += visible_scattering * direct_coeff * shadow_vis * shaft_weight;
        throughput *= step_transmittance;
    }

    // Match prepare_a.csh attenuation terms.
    float sun_visibility = smoothstep(-0.05, 0.15, sun_dir.y);
    float light_visibility = sunAngle < 0.5 ? sun_visibility : (1.0 - sun_visibility);
    float evening_glow = sunAngle < 0.5
        ? 0.75 * linear_step(0.05, 1.0, exp(-300.0 * sqr(sun_dir.y + 0.02)))
        : 0.0;
    float rain_attenuation = 1.0 - 0.9 * rainStrength;
    float blindness_attenuation = clamp01(1.0 - blindness - darknessFactor);

    return max(
        scattering * light_color * light_visibility
            * (1.0 + evening_glow) * rain_attenuation * blindness_attenuation,
        vec3(0.0)
    );
#else
    return vec3(0.0);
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
        = texture(cloud_curl_sampler, 0.02 * world_pos + wind0 * frameTimeCounter).w;
    float detail_nose
        = texture(cloud_curl_sampler, 0.04 * world_pos + wind1 * frameTimeCounter).w
            * 0.8
        - 0.4;
    float color_noise = texture(cloud_curl_sampler, 0.02 * world_pos + 0.2).w;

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
            mat2x3 fog = mat2x3(vec3(0.0), vec3(1.0));
            vec3 shaft_ray = world_end_pos - world_start_pos;
            float shaft_ray_len = length(shaft_ray);
            vec3 shaft_ray_dir = shaft_ray_len > eps ? shaft_ray * rcp(shaft_ray_len) : vec3(0.0, 1.0, 0.0);
            if (depth0 == 1.0) {
                float vol_dist = ap_lookup_fog_distance(uv);
                shaft_ray_len = vol_dist > 0.0
                    ? min(vol_dist, shadowDistance * 1.414)
                    : (shadowDistance * 1.414);
            }
            fog[0] = fog_light_shaft(world_start_pos, shaft_ray_dir, shaft_ray_len, dither);
#else
            mat2x3 fog = resolve_fog(uv, length(view_pos));
#endif
#elif defined WORLD_NETHER
            mat2x3 fog = mat2x3(vec3(0.0), vec3(1.0));
#elif defined WORLD_END
            mat2x3 fog = raymarch_end_fog(
                world_start_pos,
                world_end_pos,
                depth0 == 1.0,
                dither
            );
#endif

            fog_scattering = fog[0];
#if defined WORLD_OVERWORLD && defined AERIAL_PERSPECTIVE
            fog_transmittance = vec4(1.0);
#else
            fog_transmittance = vec4(fog[1], 1.0);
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
