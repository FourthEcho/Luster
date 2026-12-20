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

#if !defined INCLUDE_ATMOS_AIR_CONSTANTS
#define INCLUDE_ATMOS_AIR_CONSTANTS

#include "/lib/util/color.glsl"
#include "/lib/util/math.glsl"

const ivec2 ATMOS_TRANSMITTANCE_LUT_RES = ivec2(256, 64);
const ivec2 ATMOS_MULTI_SCATTER_LUT_RES = ivec2(32, 32);
const float ATMOS_MULTI_SCATTER_ALTITUDE_OFFSET = 0.01;

const float ATMOS_PLANET_RADIUS = 6371e3;
const float ATMOS_INNER_RADIUS = ATMOS_PLANET_RADIUS - 5e3;
const float ATMOS_OUTER_RADIUS = ATMOS_PLANET_RADIUS + 110e3;
const float ATMOS_RAYLEIGH_SCALE_HEIGHT = 8.4e3;
const float ATMOS_MIE_SCALE_HEIGHT = 1.25e3;
const float ATMOS_MIE_ALBEDO = 0.9;
// Ray origins are lifted 1 m off the surface to avoid self-intersection
// artefacts at the horizon (at planet_radius = 6371e3 m, 1 float32 ULP is 0.5 m,
// so smaller offsets like 0.01 m round back to the surface).
const float ATMOS_SURFACE_OFFSET = 1.0;

const vec3 ATMOS_RAYLEIGH_COEFFICIENT
    = vec3(6.800000000e-06, 1.671209429e-05, 4.080133294e-05)
        * rec709_to_rec2020;
const vec3 ATMOS_MIE_COEFFICIENT
    = vec3(1.666442358e-06, 1.812685127e-06, 1.958927896e-06)
        * rec709_to_rec2020;
const vec3 ATMOS_OZONE_COEFFICIENT
    = vec3(8.304280072e-07, 1.314911970e-06, 5.440679729e-08)
        * rec709_to_rec2020
        * vec3(OZONE_COLOR_R, OZONE_COLOR_G, OZONE_COLOR_B);

// Ozone density profile (km altitude -> density scale). Shared by all LUT bakers.
float atmos_ozone_density(float altitude_km) {
#ifdef ALTERNATIVE_OZONE_CURVE
    float layer = max(0.0, 1.0 - abs(altitude_km - 25.0) / 15.0);
    return OZONE_DENSITY * layer;
#else
    float o1 = 12.5 * exp(-altitude_km / 8.0);
    float o2 = 30.0 * exp(-sqr(altitude_km - 18.0) / 80.0);
    float o3 = 75.0 * exp(-sqr(altitude_km - 23.5) / 50.0);
    float o4 = 50.0 * exp(-sqr(altitude_km - 30.0) / 150.0);
    return 7.428e-3 * OZONE_DENSITY * (o1 + o2 + o3 + o4);
#endif
}

// Horizon-warped (Bruneton/Hillaire) transmittance LUT UV parameterization.
vec2 atmos_transmittance_uv(float mu, float r) {
    const float H = sqrt(
        max(
            ATMOS_OUTER_RADIUS * ATMOS_OUTER_RADIUS
                - ATMOS_INNER_RADIUS * ATMOS_INNER_RADIUS,
            0.0
        )
    );
    float rho = sqrt(max(r * r - ATMOS_INNER_RADIUS * ATMOS_INNER_RADIUS, 0.0));
    float d = intersect_sphere(mu, r, ATMOS_OUTER_RADIUS).y;
    float d_min = ATMOS_OUTER_RADIUS - r;
    float d_max = rho + H;
    return vec2(
        get_uv_from_unit_range(
            clamp((d - d_min) / max(d_max - d_min, eps), 0.0, 1.0),
            ATMOS_TRANSMITTANCE_LUT_RES.x
        ),
        get_uv_from_unit_range(
            clamp(rho / max(H, eps), 0.0, 1.0),
            ATMOS_TRANSMITTANCE_LUT_RES.y
        )
    );
}

vec3 atmos_sample_transmittance(sampler2D lut, vec3 position, vec3 light_dir) {
    float r = length(position);
    float mu = dot(position / r, light_dir);

    // Planet occlusion: rays through the solid planet carry no light.
    if (intersect_sphere(mu, r, ATMOS_PLANET_RADIUS).x >= 0.0) {
        return vec3(0.0);
    }

    return textureLod(lut, atmos_transmittance_uv(mu, r), 0.0).rgb;
}

vec4 atmos_sample_multiscatter(sampler2D lut, vec3 position, vec3 light_dir) {
    float r = length(position);
    float mu_s = dot(position / r, light_dir);

    float altitude = clamp(
        (r - ATMOS_PLANET_RADIUS)
            / (ATMOS_OUTER_RADIUS - ATMOS_PLANET_RADIUS - ATMOS_SURFACE_OFFSET)
            - ATMOS_MULTI_SCATTER_ALTITUDE_OFFSET,
        0.0,
        1.0
    );

    vec2 uv = vec2(mu_s * 0.5 + 0.5, altitude);
    uv = vec2(
        from_unit_to_sub_uvs(uv.x, float(ATMOS_MULTI_SCATTER_LUT_RES.x)),
        from_unit_to_sub_uvs(uv.y, float(ATMOS_MULTI_SCATTER_LUT_RES.y))
    );
    return textureLod(lut, uv, 0.0);
}

// Artistic boost for direct fog during early morning and evening twilight.
float atmos_evening_glow(float sun_dir_y) {
    return 0.75 * linear_step(0.05, 1.0, exp(-300.0 * sqr(sun_dir_y + 0.02)));
}

#if defined INCLUDE_UTILITY_PHASE_FUNCTIONS
float atmos_mie_phase_sun(float nu) {
    return nvidia_phase_area(nu, 0.86, 1.0, SUN_ANGULAR_RADIUS * degree) * 0.2;
}

float atmos_mie_phase_moon(float nu, int moon_phase) {
    float t = float(moon_phase) / 4.0;
    t = t > 1.0 ? 2.0 - t : t;
    t = sqr(1.0 - t) * 0.04 + 0.96; // small phase difference
    return nvidia_phase_area(
        nu,
        0.90 * t,
        1.0,
        2.0 * MOON_ANGULAR_RADIUS * degree
    ) * 1.02;
}
#endif

#endif // INCLUDE_ATMOS_AIR_CONSTANTS
