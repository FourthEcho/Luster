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

uniform sampler2D atmosphere_skyview_lut_sun_sampler;
uniform sampler2D atmosphere_skyview_lut_moon_sampler;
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
#if defined(RENDER_BELOW_HORIZON)
    // Keep the camera just above the surface for below-horizon rays, using
    // Hillaire's 1 cm offset instead of a 1 m floor.
    return planet_radius + max(eye_altitude - SEA_LEVEL, ATMOS_SURFACE_OFFSET);
#else
    return planet_radius + max(eye_altitude - SEA_LEVEL, 0.0);
#endif
}

// Inverse of the skyview LUT parameterisation (Hillaire 2020).
vec2 atmosphere_skyview_uv(vec3 ray_dir, vec3 light_dir, float view_height) {
    float view_zenith_cos = clamp(dot(ray_dir, vec3(0.0, 1.0, 0.0)), -1.0, 1.0);

#if !defined RENDER_BELOW_HORIZON
    // Fold downward views into the sky half's horizon row. There is no
    // separate below-horizon field to stitch, so no seam line can appear.
    const float horizon_mu = 0.0;
    float below_horizon = smoothstep(
        0.0, 0.04, horizon_mu - view_zenith_cos
    );
    view_zenith_cos = mix(view_zenith_cos, horizon_mu, below_horizon);
#endif

    float vhorizon = sqrt(
        max((view_height - planet_radius) * (view_height + planet_radius), 0.0)
    );
    float cos_beta = clamp(vhorizon / view_height, -1.0, 1.0);
    float beta = acos(cos_beta);
    float zenith_horizon_angle = pi - beta;

    float coord;
    if (view_zenith_cos < -cos_beta) { // Ray intersects the ground
        coord = (acos(view_zenith_cos) - zenith_horizon_angle) / max(beta, eps);
        coord = sqrt(clamp(coord, 0.0, 1.0));
        coord = coord * 0.5 + 0.5;
    } else {
        coord = acos(view_zenith_cos) / zenith_horizon_angle;
        coord = 1.0 - coord;
        coord = sqrt(clamp(coord, 0.0, 1.0));
        coord = 1.0 - coord;
        coord *= 0.5;
    }

    vec3 up = vec3(0.0, 1.0, 0.0);
    vec3 side = cross(up, ray_dir);
    float side_length_sq = dot(side, side);
    // At the zenith/nadir the cross product is zero. Use a stable fallback
    // axis instead of normalizing a zero vector and feeding NaNs to the LUT.
    side = side_length_sq > 1e-8
        ? side * inversesqrt(side_length_sq)
        : vec3(0.0, 0.0, 1.0);
    vec3 forward = normalize(cross(side, up));
    vec2 light_on_plane = vec2(dot(light_dir, forward), dot(light_dir, side));
    float light_view_cos = length(light_on_plane) > 1e-5
        ? normalize(light_on_plane).x
        : 1.0;
    float u = sqrt(clamp(-light_view_cos * 0.5 + 0.5, 0.0, 1.0));

    // Constrain to valid sub-texel coordinates, matching Hillaire's
    // SkyViewLutParamsToUv, so the zenith/horizon edge cannot show a seam.
    return vec2(
        from_unit_to_sub_uvs(u, float(skyview_res.x)),
        from_unit_to_sub_uvs(coord, float(skyview_res.y))
    );
}

// Samples the Hillaire skyview LUT for one light. The LUT stores the
// single + multiple scattering radiance for unit light illuminance.
vec3 atmosphere_skyview(
    sampler2D lut,
    vec3 ray_dir,
    vec3 light_dir,
    float view_height
) {
    vec2 uv = atmosphere_skyview_uv(ray_dir, light_dir, view_height);

#if defined(RENDER_BELOW_HORIZON)
    vec2 res = vec2(skyview_res);
    vec2 texel = 1.0 / res;

    vec2 position = res * uv;
    vec2 center_position = floor(position - 0.5) + 0.5;
    vec2 f = position - center_position;
    vec2 f2 = f * f;
    vec2 f3 = f * f2;

    const float sharpness = 0.5;
    vec2 w0 = -sharpness * f3 + 2.0 * sharpness * f2 - sharpness * f;
    vec2 w1 = (2.0 - sharpness) * f3 - (3.0 - sharpness) * f2 + 1.0;
    vec2 w2 = -(2.0 - sharpness) * f3 + (3.0 - 2.0 * sharpness) * f2 + sharpness * f;
    vec2 w3 = sharpness * f3 - sharpness * f2;

    vec2 w12 = w1 + w2;
    vec2 tc12 = texel * (center_position + w2 / w12);
    vec2 tc0 = texel * (center_position - 1.0);
    vec2 tc3 = texel * (center_position + 2.0);

    float y_min = uv.y < 0.5 ? 0.5 * texel.y : 0.5 + 0.5 * texel.y;
    float y_max = uv.y < 0.5 ? 0.5 - 0.5 * texel.y : 1.0 - 0.5 * texel.y;
    tc0.y = clamp(tc0.y, y_min, y_max);
    tc12.y = clamp(tc12.y, y_min, y_max);
    tc3.y = clamp(tc3.y, y_min, y_max);

    vec4 color
        = vec4(texture(lut, vec2(tc12.x, tc0.y)).rgb, 1.0) * (w12.x * w0.y)
        + vec4(texture(lut, vec2(tc0.x, tc12.y)).rgb, 1.0) * (w0.x * w12.y)
        + vec4(texture(lut, vec2(tc12.x, tc12.y)).rgb, 1.0) * (w12.x * w12.y)
        + vec4(texture(lut, vec2(tc3.x, tc12.y)).rgb, 1.0) * (w3.x * w12.y)
        + vec4(texture(lut, vec2(tc12.x, tc3.y)).rgb, 1.0) * (w12.x * w3.y);

    vec3 result = max(color.rgb / color.a, vec3(0.0));
#else
    vec3 result = max(catmull_rom_filter_fast_rgb(lut, uv, 0.5), vec3(0.0));
#endif

    return result;
}

uniform sampler2D atmosphere_transmittance_lut_sampler;

vec2 atmosphere_transmittance_uv(float mu, float r) {
    return atmos_transmittance_uv(mu, r);
}

vec3 atmosphere_transmittance(float mu, float r) {
    if (r > atmosphere_outer_radius) {
        // Outside the atmosphere, a ray that does not re-enter the shell is clear.
        return intersect_sphere(mu, r, atmosphere_outer_radius).x < 0.0
            ? vec3(1.0)
            : vec3(0.0);
    }
    if (mu < 0.0 && r <= planet_radius) {
        return vec3(0.0);
    }
    if (intersect_sphere(mu, r, planet_radius).x >= 0.0) {
        return vec3(0.0);
    }

    vec2 uv = atmosphere_transmittance_uv(mu, r);
    return texture(atmosphere_transmittance_lut_sampler, uv).rgb;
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
    vec3 sun_atmosphere = atmosphere_post_processing(
        atmosphere_skyview(
            atmosphere_skyview_lut_sun_sampler,
            ray_dir,
            sun_dir,
            view_height
        )
    ) * sun_color;
    vec3 moon_atmosphere = atmosphere_skyview(
        atmosphere_skyview_lut_moon_sampler,
        ray_dir,
        moon_dir,
        view_height
    ) * moon_color;

    return sun_atmosphere + moon_atmosphere;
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
    vec3 transmittance_p1 = atmosphere_transmittance(p1, direction);
    vec3 transmittance_p2 = atmosphere_transmittance(p2, direction);
    return clamp(
        transmittance_p1 / max(transmittance_p2, vec3(1e-6)),
        vec3(0.0),
        vec3(1.0)
    );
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
