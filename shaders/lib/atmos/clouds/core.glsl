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

#if !defined INCLUDE_SKY_CLOUDS_BASE
#define INCLUDE_SKY_CLOUDS_BASE

#include "/lib/atmos/air/atmosphere.glsl"

// Shared lightning-flash interface is needed by cloud readback helpers, even
// in programs that do not include the sky renderer.
#if !defined INCLUDE_MISC_LIGHTNING_FLASH
#define INCLUDE_MISC_LIGHTNING_FLASH

#ifdef LIGHTNING_FLASH
#if defined IS_IRIS
uniform float lightning_flash_iris;
#define LIGHTNING_FLASH_UNIFORM lightning_flash_iris
#else
uniform float lightning_flash_of;
#define LIGHTNING_FLASH_UNIFORM lightning_flash_of
#endif
#else
#define LIGHTNING_FLASH_UNIFORM 0.0
#endif

const float lightning_flash_intensity = LIGHTNING_FLASH_INTENSITY;

#endif // INCLUDE_MISC_LIGHTNING_FLASH

const float clouds_cumulus_radius = planet_radius + CLOUDS_CUMULUS_ALTITUDE;
// Absolute layer thickness in metres
const float clouds_cumulus_thickness = CLOUDS_CUMULUS_DEPTH;
const float clouds_cumulus_top_radius
    = clouds_cumulus_radius + clouds_cumulus_thickness;

const float clouds_altocumulus_radius
    = planet_radius + CLOUDS_ALTOCUMULUS_ALTITUDE;
const float clouds_altocumulus_thickness
    = CLOUDS_ALTOCUMULUS_ALTITUDE * CLOUDS_ALTOCUMULUS_THICKNESS;
const float clouds_altocumulus_top_radius
    = clouds_altocumulus_radius + clouds_altocumulus_thickness;

const float clouds_cirrus_radius = planet_radius + CLOUDS_CIRRUS_ALTITUDE;
const float clouds_cirrus_thickness
    = CLOUDS_CIRRUS_ALTITUDE * CLOUDS_ALTOCUMULUS_THICKNESS;
const float clouds_cirrus_top_radius
    = clouds_cirrus_radius + clouds_cirrus_thickness;
const float clouds_cirrus_extinction_coeff = 0.15;
const float clouds_cirrus_scattering_coeff = clouds_cirrus_extinction_coeff;

const float clouds_noctilucent_altitude = 80000.0;
const float clouds_noctilucent_radius
    = planet_radius + clouds_noctilucent_altitude;

#endif // INCLUDE_SKY_CLOUDS_BASE

#if !defined INCLUDE_SKY_CLOUDS_PARAMETERS
#define INCLUDE_SKY_CLOUDS_PARAMETERS

struct CloudsParameters {
    // Cumulus congestus
    float cumulus_congestus_blend; // replaces layer 0
    // Volumetric layer 0
    vec2 l0_coverage;
    float l0_cumulus_stratus_blend;
    float l0_extinction_coeff; // also applies for Cu Con
    float l0_scattering_coeff; // also applies for Cu Con
    float l0_shadow;
    // Volumetric layer 1
    vec2 l1_coverage;
    float l1_cumulus_stratus_blend;
    float l1_shadow;
    // Volumetric cumulus weather (see lib/atmos/clouds/common.glsl)
    vec3 vol_weather; // humidity, temperature, turbulence
    float vol_wetness; // rain wetness driving cloud shaping
    float vol_sandstorm; // desert sandstorm intensity
    float vol_density; // cumulus density multiplier
    float vol_silver_lining; // backward-lobe (silver lining) multiplier
    // Planar clouds
    float cirrus_amount;
    float cirrocumulus_amount;
    float noctilucent_amount;
    // Other
    float crepuscular_rays_amount;
};

#endif // INCLUDE_SKY_CLOUDS_PARAMETERS

#if !defined INCLUDE_SKY_CLOUDS_SAMPLING
#define INCLUDE_SKY_CLOUDS_SAMPLING

// Sample filtered clouds. This helper reads fragment-stage render targets,
// so do not expose its body to vertex or compute shader compilation.
#ifdef INCLUDE_CLOUDS_READBACK
vec4 read_clouds(vec2 uv, out float apparent_distance) {
#if defined WORLD_OVERWORLD
    // Soften clouds for new pixels
    float pixel_age
        = texelFetch(colortex12, ivec2(uv * view_res * taau_render_scale), 0).y;
    float ld = 2.0 * dampen(max0(1.0 - 0.1 * pixel_age));

    apparent_distance
        = min_of(textureGather(colortex12, uv * taau_render_scale, 0));
    vec4 result = textureLod(colortex11, uv * taau_render_scale, ld);

    if (LIGHTNING_FLASH_UNIFORM > 0.01) {
        float ambient_scattering
            = texture(colortex12, uv * taau_render_scale).z;
        result.xyz += LIGHTNING_FLASH_UNIFORM * lightning_flash_intensity
            * ambient_scattering;
    }

    result.xyz *= clamp01(1.0 - blindness - darknessFactor);

    return result;
#else
    return vec4(0.0, 0.0, 0.0, 1.0);
#endif
}
#endif // INCLUDE_CLOUDS_READBACK

#endif // INCLUDE_SKY_CLOUDS_SAMPLING


#if !defined INCLUDE_SKY_CLOUDS_COMMON
#define INCLUDE_SKY_CLOUDS_COMMON

#include "/lib/atmos/air/atmosphere.glsl"
#include "/lib/util/color.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/phaseFunctions.glsl"
#include "/lib/offset/random.glsl"

uniform float day_factor;

// ----

struct CloudsResult {
    vec4 scattering; // w = ambient scattering, for lightning flashes
    float transmittance;
    float apparent_distance;
};

const CloudsResult clouds_not_hit = CloudsResult(vec4(0.0), 1.0, 1e5);

// ----

// from https://iquilezles.org/articles/gradientnoise/
vec2 perlin_gradient(vec2 coord) {
    vec2 i = floor(coord);
    vec2 f = fract(coord);

    vec2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    vec2 du = 30.0 * f * f * (f * (f - 2.0) + 1.0);

    vec2 g0 = hash2(i + vec2(0.0, 0.0));
    vec2 g1 = hash2(i + vec2(1.0, 0.0));
    vec2 g2 = hash2(i + vec2(0.0, 1.0));
    vec2 g3 = hash2(i + vec2(1.0, 1.0));

    float v0 = dot(g0, f - vec2(0.0, 0.0));
    float v1 = dot(g1, f - vec2(1.0, 0.0));
    float v2 = dot(g2, f - vec2(0.0, 1.0));
    float v3 = dot(g3, f - vec2(1.0, 1.0));

    return vec2(
        g0 + u.x * (g1 - g0) + u.y * (g2 - g0) + u.x * u.y * (g0 - g1 - g2 + g3)
        + // d/dx
        du * (u.yx * (v0 - v1 - v2 + v3) + vec2(v1, v2) - v0) // d/dy
    );
}

vec2 curl2D(vec2 coord) {
    vec2 gradient = perlin_gradient(coord);
    return vec2(gradient.y, -gradient.x);
}

float clouds_phase_single(float cos_theta) { // Single scattering phase function
    // Forward lobe uses the same physical NVIDIA phase as the sky LUTs, so the
    // sun's glow matches between clouds and the atmosphere.
    float forwards = nvidia_phase_area(
        cos_theta,
        0.85,
        1.0,
        sun_angular_radius
    );

    return 0.8 * forwards
        + 0.2 * henyey_greenstein_phase(cos_theta, -0.2); // backwards lobe
}

float clouds_phase_multi(
    float cos_theta,
    vec3 g
) { // Multiple scattering phase function
    return 0.65 * henyey_greenstein_phase(cos_theta, g.x) // forwards lobe
        + 0.10 * henyey_greenstein_phase(cos_theta, g.y) // forwards peak
        + 0.25 * henyey_greenstein_phase(cos_theta, -g.z); // backwards lobe
}

float clouds_powder_effect(float density, float cos_theta) {
    float powder = pi * density / (density + 0.15);
    powder = mix(powder, 1.0, 0.8 * sqr(cos_theta * 0.5 + 0.5));

    return powder;
}

vec3 clouds_aerial_perspective(
    vec3 clouds_scattering,
    float clouds_transmittance,
    vec3 ray_origin,
    vec3 ray_end,
    vec3 ray_dir,
    vec3 clear_sky
) {
    vec3 air_transmittance;

#if CLOUDS_AERIAL_PERSPECTIVE_BOOST != 0
    ray_end
        = mix(ray_origin, ray_end, float(1 << CLOUDS_AERIAL_PERSPECTIVE_BOOST));
#endif

    if (length_squared(ray_origin) < length_squared(ray_end)) {
        vec3 trans_0 = atmosphere_transmittance(ray_origin, ray_dir);
        vec3 trans_1 = atmosphere_transmittance(ray_end, ray_dir);

        air_transmittance = clamp01(trans_0 / trans_1);
    } else {
        vec3 trans_0 = atmosphere_transmittance(ray_origin, -ray_dir);
        vec3 trans_1 = atmosphere_transmittance(ray_end, -ray_dir);

        air_transmittance = clamp01(trans_1 / trans_0);
    }

#if defined CLOUDS_RAIN_TINT
    // Blend to rain color during rain
    clear_sky = mix(
        clear_sky,
        sky_color * rcp(tau),
        rainStrength * mix(1.0, 0.9, time_sunrise + time_sunset)
    );
#endif

    air_transmittance
        = mix(air_transmittance, vec3(air_transmittance.x), 0.8 * rainStrength);

    // Front-to-back: cloud scattering plus the skyview-lit air behind the
    // cloud, attenuated by how much atmosphere sits between camera and cloud.
    vec3 air_color = clear_sky * (1.0 - air_transmittance);

    return clouds_scattering
        + (1.0 - clouds_transmittance) * air_color;
}

CloudsResult blend_layers(CloudsResult old, CloudsResult new) {
    bool new_in_front = new.apparent_distance < old.apparent_distance;

    vec4 scattering_behind = new_in_front ? old.scattering : new.scattering;
    vec4 scattering_in_front = new_in_front ? new.scattering : old.scattering;
    float transmittance_in_front
        = new_in_front ? new.transmittance : old.transmittance;

    return CloudsResult(
        scattering_in_front + transmittance_in_front * scattering_behind,
        old.transmittance * new.transmittance,
        min(old.apparent_distance, new.apparent_distance)
    );
}

#endif // INCLUDE_SKY_CLOUDS_COMMON
