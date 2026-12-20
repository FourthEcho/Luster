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

#if !defined INCLUDE_FOG_OVERWORLD_ANALYTIC
#define INCLUDE_FOG_OVERWORLD_ANALYTIC

#include "/lib/atmos/overworld/density.glsl"

#include "/lib/util/lodMod.glsl"
#include "/lib/atmos/air/atmosphere.glsl"
#include "/lib/util/phaseFunctions.glsl"

vec3 air_fog_analytic_airmass(
    vec3 ray_origin_world,
    vec3 ray_direction_world,
    float ray_length
) {
    // Integral of each independently height-falling density channel.
    // The horizontal-ray branch avoids a zero denominator at dir.y = 0.

    const vec2 mul = -rcp(air_fog_falloff_half_life);
    const vec2 add = -mul * air_fog_falloff_start;

    vec2 a = min(ray_origin_world.y * mul + add, vec2(0.0));
    vec2 p1 = exp2(min(ray_length * ray_direction_world.y * mul + a, vec2(0.0)));
    vec2 p2 = exp2(a);
    vec2 denominator = log(2.0) * mul * ray_direction_world.y;
    vec2 integrated_rayleigh_mie;
    for (int i = 0; i < 2; ++i) {
        integrated_rayleigh_mie[i] = abs(denominator[i]) > 1e-5
            ? (p1[i] - p2[i]) / denominator[i]
            : p2[i] * ray_length;
    }

    const int mist_integration_steps = 16;
    float mist_step_length = ray_length / float(mist_integration_steps);
    float integrated_mist = 0.0;
    for (int i = 0; i < mist_integration_steps; ++i) {
        float t = (float(i) + 0.5) / float(mist_integration_steps);
        float sample_height = ray_origin_world.y
            + ray_direction_world.y * (ray_length * t);
        integrated_mist += air_fog_mist_vertical_density(sample_height);
    }
    integrated_mist *= mist_step_length;

    return vec3(
        clamp(integrated_rayleigh_mie, vec2(0.0), vec2(ray_length)),
        clamp(integrated_mist, 0.0, ray_length)
    ) * (0.5 * OVERWORLD_FOG_INTENSITY);
}

mat2x3 air_fog_analytic(
    vec3 ray_origin_world,
    vec3 ray_end_world,
    bool sky,
    float skylight,
    float shadow
) {
#ifdef LOD_MOD_ACTIVE
    float fog_end = float(lod_render_distance);
#else
    float fog_end = far;
#endif

    vec3 ray_direction_world;
    float ray_length;
    length_normalize(
        ray_end_world - ray_origin_world,
        ray_direction_world,
        ray_length
    );
    ray_length = sky ? fog_end : ray_length;

    vec3 airmass = air_fog_analytic_airmass(
        ray_origin_world,
        ray_direction_world,
        ray_length
    );
    // Ozone near the ground is effectively constant over the fog volume, so
    // its airmass is simply the ground density times the ray length.
    float ozone_airmass = air_fog_ozone_ground_density() * ray_length
        * (0.5 * OVERWORLD_FOG_INTENSITY);

    vec3 optical_depth = fog_params.rayleigh_scattering_coeff * airmass.x
        + fog_params.mie_extinction_coeff * airmass.y
        + fog_params.mist_extinction_coeff * airmass.z
        + fog_params.ozone_extinction_coeff * ozone_airmass;
    vec3 transmittance = exp(-optical_depth);
    vec3 scattering_integral = (1.0 - transmittance) / max(optical_depth, eps);

    vec3 rayleigh_scattering = scattering_integral * airmass.x
        * fog_params.rayleigh_scattering_coeff;
    vec3 mie_scattering
        = scattering_integral * airmass.y * fog_params.mie_scattering_coeff;
    vec3 mist_scattering
        = scattering_integral * airmass.z * fog_params.mist_scattering_coeff;

    float LoV = dot(ray_direction_world, light_dir);

    // Multiple scattering (normalized 4-octave phase sum)
    const float phase_norm = rcp(1.0 + 0.5 + 0.25 + 0.125);
    vec3 ambient_scattering
        = (rayleigh_scattering + mie_scattering + mist_scattering)
        * isotropic_phase * ambient_color;

    vec3 direct_scattering = vec3(0.0);
    float scatter_amount = 1.0;
    float mie_anisotropy = 1.0;
    float mist_anisotropy = 1.0;

    float angular_radius
        = (sunAngle < 0.5) ? sun_angular_radius : moon_angular_radius;

    for (int i = 0; i < 4; ++i) {
        float mie_phase = nvidia_phase_area(
            LoV,
            AIR_FOG_MIE_ANISOTROPY * mie_anisotropy,
            1.0,
            angular_radius
        );
        float g_mist = AIR_FOG_MIST_ANISOTROPY * mist_anisotropy;
        float mist_phase = mix(
            cornette_shanks_phase(LoV, g_mist),
            henyey_greenstein_phase(LoV, -g_mist * rcp_pi),
            AIR_FOG_MIST_ANISOTROPY * 0.25
        );

        direct_scattering += scatter_amount
            * (rayleigh_scattering * rayleigh_phase(LoV)
               + mie_scattering * mie_phase
               + mist_scattering * mist_phase)
            * light_color * (1.0 - 0.9 * rainStrength) * shadow;

        scatter_amount *= 0.5;
        mie_anisotropy *= 0.7;
        mist_anisotropy *= 0.5;
    }
    direct_scattering *= phase_norm;

    float evening_glow = atmos_evening_glow(sun_dir.y);
    vec3 scattering = ambient_scattering + direct_scattering * (1.0 + evening_glow);

    scattering *= max(skylight, eye_skylight);
    scattering *= clamp01(1.0 - blindness - darknessFactor);

    return mat2x3(max0(scattering), max0(transmittance));
}

#endif // INCLUDE_FOG_OVERWORLD_ANALYTIC
