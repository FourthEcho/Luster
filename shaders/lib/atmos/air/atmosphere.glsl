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

#if !defined INCLUDE_ATMOS_AIR_ATMOSPHERE
#define INCLUDE_ATMOS_AIR_ATMOSPHERE

#include "/lib/util/color.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/phaseFunctions.glsl"
#include "/lib/atmos/air/constants.glsl"
#include "/lib/util/bicubic.glsl"

// These have to be macros so that they can be used by constant expressions
#define cone_angle_to_solid_angle(theta) (tau * (1.0 - cos(theta)))

const vec3 sunlight_color = vec3(
    1.051,
    0.985,
    0.940
); // Color of sunlight in space, obtained from AM0 solar irradiance spectrum
   // from https://www.nrel.gov/grid/solar-resource/spectra-astm-e490.html using
   // the CIE (2006) 2-deg LMS cone fundamentals

const float sun_angular_radius = SUN_ANGULAR_RADIUS * degree;
const float moon_angular_radius = MOON_ANGULAR_RADIUS * degree;

const ivec2 transmittance_res = ATMOS_TRANSMITTANCE_LUT_RES;
// Keep lookup-coordinate mapping in sync with the 256x128 sun/moon SkyView LUTs.
const ivec2 skyview_res = ivec2(256, 128);

uniform sampler2D atmosphere_skyview_lut_sampler;
uniform sampler3D atmosphere_aerial_perspective_lut_sampler;

// Atmosphere boundaries

const float planet_radius = ATMOS_PLANET_RADIUS; // m

const float atmosphere_inner_radius = ATMOS_INNER_RADIUS; // m
const float atmosphere_outer_radius = ATMOS_OUTER_RADIUS; // m

const float atmosphere_inner_radius_sq
    = atmosphere_inner_radius * atmosphere_inner_radius;
const float atmosphere_outer_radius_sq
    = atmosphere_outer_radius * atmosphere_outer_radius;

// Atmosphere coefficients

// Coefficients for Rec. 709 primaries transformed to Rec. 2020
const vec3 air_rayleigh_coefficient = ATMOS_RAYLEIGH_COEFFICIENT;
const vec3 air_mie_coefficient = ATMOS_MIE_COEFFICIENT;
uniform float atmosphere_saturation_boost_amount;

// Post-processing applied to the atmosphere color
vec3 atmosphere_post_processing(vec3 atmosphere) {
    // Atmosphere saturation boost and rain saturation influence
    atmosphere = mix(
        vec3(dot(atmosphere, luminance_weights_rec2020)),
        atmosphere,
        (1 + ATMOSPHERE_SATURATION_BOOST_INTENSITY * atmosphere_saturation_boost_amount)
            * (1 - rainStrength * ATMOSPHERE_RAIN_DESATURATION_INTENSITY)
    );

    return atmosphere;
}

// Camera radius used by the skyview LUTs.
float atmosphere_view_height(float eye_altitude) {
#if defined(RENDER_BELOW_HORIZON) || defined(PLANET_SURFACE_PROXY)
    // Keep the camera just above the surface for below-horizon rays, using
    // Hillaire's 1 cm offset instead of a 1 m floor.
    return planet_radius + max(eye_altitude - SEA_LEVEL, ATMOS_SURFACE_OFFSET);
#else
    return planet_radius + max(eye_altitude - SEA_LEVEL, 0.0);
#endif
}

// Symmetric 0-degree altitude, full 360-degree azimuth skyview LUT mapping.
vec2 atmosphere_skyview_uv(vec3 ray_dir) {
#if !defined(RENDER_BELOW_HORIZON) && !defined(PLANET_SURFACE_PROXY)
    ray_dir.y = max(ray_dir.y, 0.0);
#endif
    vec2 projected_dir = length(ray_dir.xz) > 1e-6
        ? normalize(ray_dir.xz)
        : vec2(0.0, -1.0);

    float azimuth_angle = pi + atan(projected_dir.x, -projected_dir.y);
    float altitude_angle = half_pi - fast_acos(clamp(ray_dir.y, -1.0, 1.0));

    vec2 coord = vec2(
        azimuth_angle * rcp(tau),
        0.5 + 0.5 * sign(altitude_angle) * sqrt((2.0 / pi) * abs(altitude_angle))
    );

    return vec2(
        from_unit_to_sub_uvs(coord.x, float(skyview_res.x)),
        from_unit_to_sub_uvs(coord.y, float(skyview_res.y))
    );
}

vec3 atmosphere_skyview(vec3 ray_dir) {
    vec2 uv = atmosphere_skyview_uv(ray_dir);
    return max(textureLod(atmosphere_skyview_lut_sampler, uv, 0.0).rgb, vec3(0.0));
}

uniform sampler2D atmosphere_transmittance_lut_sampler;

vec2 atmosphere_transmittance_uv(float mu, float r) {
    return atmos_transmittance_uv(mu, r);
}

// Analytic Chapman approximation (http://www.thetenthplanet.de/archives/4519).
float chapman_function_approx(float x, float cos_theta) {
    float c = sqrt(half_pi * x);

    if (cos_theta >= 0.0) {
        return c / ((c - 1.0) * cos_theta + 1.0);
    } else {
        float sin_theta = sqrt(clamp(1.0 - sqr(cos_theta), 0.0, 1.0));
        return c / ((c - 1.0) * cos_theta - 1.0)
            + 2.0 * c * exp(x - x * sin_theta) * sqrt(sin_theta);
    }
}

vec3 atmosphere_transmittance(float mu, float r) {
    if (intersect_sphere(mu, max(r, planet_radius + 10.0), planet_radius).x >= 0.0) {
        return vec3(0.0);
    }

    float altitude = max(r - planet_radius, 0.0);
    vec2 scale_heights = vec2(ATMOS_RAYLEIGH_SCALE_HEIGHT, ATMOS_MIE_SCALE_HEIGHT);
    vec2 density = exp(-altitude / scale_heights);

    vec2 airmass = scale_heights * density;
    float chapman_r = chapman_function_approx(r / scale_heights.x, mu);
    float chapman_m = chapman_function_approx(r / scale_heights.y, mu);
    airmass.x *= chapman_r;
    airmass.y *= chapman_m;

    // The analytic Chapman approximation covers Rayleigh and Mie only.
    // Ozone remains included in the baked transmittance LUT.
    return clamp(
        exp(-(
            air_rayleigh_coefficient * airmass.x
            + air_mie_coefficient * airmass.y
        )),
        vec3(0.0),
        vec3(1.0)
    );
}

vec3 atmosphere_transmittance(vec3 ray_origin, vec3 ray_dir) {
    float r_sq = dot(ray_origin, ray_origin);
    float rcp_r = inversesqrt(r_sq);
    float mu = dot(ray_origin, ray_dir) * rcp_r;
    float r = r_sq * rcp_r;

    return atmosphere_transmittance(mu, r);
}

vec3 atmosphere_scattering(
    vec3 ray_dir,
    vec3 sun_color,
    vec3 sun_dir,
    vec3 moon_color,
    vec3 moon_dir,
    float view_height
) {
    return atmosphere_post_processing(atmosphere_skyview(ray_dir));
}

vec3 atmosphere_transmittance_between_points(vec3 a, vec3 b) {
    if (dot(b - a, b - a) <= 1e-8) {
        return vec3(1.0);
    }

    // Ratio the transmittance-to-space values from the nearer and farther points.
    vec3 p1;
    vec3 p2;
    if (dot(b, b) > dot(a, a)) {
        p1 = a;
        p2 = b;
    } else {
        p1 = b;
        p2 = a;
    }

    vec3 direction = normalize(p2 - p1);
    vec3 transmittance_p1 = atmos_sample_transmittance(
        atmosphere_transmittance_lut_sampler,
        p1,
        direction
    );
    vec3 transmittance_p2 = atmos_sample_transmittance(
        atmosphere_transmittance_lut_sampler,
        p2,
        direction
    );
    return transmittance_p1 / transmittance_p2;
}

mat2x3 atmosphere_aerial_perspective(
    vec2 screen_uv,
    float depth,
    vec3 world_ray_direction,
    float eye_altitude
) {
    float distance_along_ray = max(depth, 0.0);
    float slice = clamp(
        distance_along_ray / AERIAL_PERSPECTIVE_MAX_DISTANCE,
        0.0,
        1.0
    );
    float w = get_uv_from_unit_range(
        sqrt(sqrt(slice)),
        AERIAL_PERSPECTIVE_SLICES
    );

    // Use the sampler's standard hardware linear filtering in XY.
    vec3 scattering = texture(
        atmosphere_aerial_perspective_lut_sampler,
        vec3(screen_uv, w)
    ).rgb;

    vec3 camera_position = vec3(
        0.0,
        atmosphere_view_height(eye_altitude),
        0.0
    );
    vec3 endpoint = camera_position
        + normalize(world_ray_direction) * distance_along_ray;
    vec3 transmittance = atmosphere_transmittance_between_points(
        camera_position,
        endpoint
    );

    return mat2x3(max(scattering, vec3(0.0)), transmittance);
}

#endif // INCLUDE_ATMOS_AIR_ATMOSPHERE
