#version 430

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
#define PROGRAM_PREPARE

uniform vec3 sun_dir;
uniform vec3 moon_dir;
uniform float time_sunrise;
uniform float time_sunset;
uniform float eyeAltitude;
uniform int moonPhase;

#include "/lib/global.glsl"
#include "/lib/util/color.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/phaseFunctions.glsl"
#include "/lib/atmos/air/constants.glsl"
#include "/lib/light/colors.glsl"

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;
const ivec3 workGroups = ivec3(32, 16, 1);

layout(r11f_g11f_b10f) writeonly uniform image2D atmosphere_skyview_lut;

uniform sampler2D atmosphere_transmittance_lut_sampler;
uniform sampler2D atmosphere_multiple_scattering_lut_sampler;

const ivec2 SKYVIEW_LUT_RES = ivec2(256, 128);
const int SKYVIEW_MARCH_STEPS = SKYVIEW_STEPS;
const float SKYVIEW_EXTINCTION_EPS = 1e-15;

const float SKYVIEW_PLANET_RADIUS = ATMOS_PLANET_RADIUS;
const float SKYVIEW_INNER_RADIUS = ATMOS_INNER_RADIUS;
const float SKYVIEW_OUTER_RADIUS = ATMOS_OUTER_RADIUS;
const float SKYVIEW_RAYLEIGH_SCALE_HEIGHT = ATMOS_RAYLEIGH_SCALE_HEIGHT;
const float SKYVIEW_MIE_SCALE_HEIGHT = ATMOS_MIE_SCALE_HEIGHT;
const float SKYVIEW_MIE_ALBEDO = ATMOS_MIE_ALBEDO;
const vec3 SKYVIEW_GROUND_ALBEDO = vec3(0.015, 0.02, 0.05);

const vec3 SKYVIEW_RAYLEIGH_COEFFICIENT = ATMOS_RAYLEIGH_COEFFICIENT;
const vec3 SKYVIEW_MIE_COEFFICIENT = ATMOS_MIE_COEFFICIENT;
const vec3 SKYVIEW_OZONE_COEFFICIENT = ATMOS_OZONE_COEFFICIENT;

vec3 skyview_density(float radius) {
    float altitude = radius - SKYVIEW_PLANET_RADIUS;

    vec2 rayleigh_mie = exp2(
        -altitude
        * (1.44269504 / vec2(
            SKYVIEW_RAYLEIGH_SCALE_HEIGHT,
            SKYVIEW_MIE_SCALE_HEIGHT
        ))
    );

    return vec3(rayleigh_mie, atmos_ozone_density(max(altitude, 0.0) * 1e-3));
}

vec3 skyview_scattering(vec3 density) {
    return SKYVIEW_RAYLEIGH_COEFFICIENT * density.x
        + SKYVIEW_MIE_ALBEDO * SKYVIEW_MIE_COEFFICIENT * density.y;
}

vec3 skyview_extinction(vec3 density) {
    return SKYVIEW_RAYLEIGH_COEFFICIENT * density.x
        + SKYVIEW_MIE_COEFFICIENT * density.y
        + SKYVIEW_OZONE_COEFFICIENT * density.z;
}

vec3 skyview_transmittance_to_light(vec3 position, vec3 light_dir) {
    return atmos_sample_transmittance(
        atmosphere_transmittance_lut_sampler,
        position,
        light_dir
    );
}

vec3 skyview_multiple_scattering(vec3 position, vec3 light_dir) {
    return atmos_sample_multiscatter(
        atmosphere_multiple_scattering_lut_sampler,
        position,
        light_dir
    ).rgb * MULTISCATTER_STRENGTH;
}

vec3 skyview_integrate(
    vec3 world_position,
    vec3 world_direction,
    vec3 sun_color,
    vec3 moon_color
) {
    vec2 dists = intersect_spherical_shell(
        world_position,
        world_direction,
        SKYVIEW_INNER_RADIUS,
        SKYVIEW_OUTER_RADIUS
    );

    float ray_length = dists.y - dists.x;
    if (dists.y < 0.0 || ray_length <= 0.0) {
        return vec3(0.0);
    }

    float dt = ray_length / float(SKYVIEW_MARCH_STEPS);
    vec3 ray_step = world_direction * dt;
    vec3 position = world_position + world_direction * dists.x + ray_step * 0.5;

    float nu_sun = dot(world_direction, sun_dir);
    float nu_moon = dot(world_direction, moon_dir);

    vec3 rayleigh_ph_sun = rayleigh_phase(nu_sun);
    vec3 rayleigh_ph_moon = rayleigh_phase(nu_moon);
    float mie_ph_sun = atmos_mie_phase_sun(nu_sun);
    float mie_ph_moon = atmos_mie_phase_moon(nu_moon, moonPhase);

    vec3 sun_rayleigh = vec3(0.0);
    vec3 sun_mie = vec3(0.0);
    vec3 moon_rayleigh = vec3(0.0);
    vec3 moon_mie = vec3(0.0);
    vec3 throughput = vec3(1.0);

    for (int i = 0; i < SKYVIEW_MARCH_STEPS; ++i) {
        vec3 density = skyview_density(length(position));
        vec3 airmass = density * dt;
        vec3 extinction = skyview_extinction(density);
        vec3 step_optical_depth = extinction * dt;
        vec3 step_transmittance = exp2(-step_optical_depth * 1.44269504);

        vec3 visible_scattering = throughput
            * (1.0 - step_transmittance)
            / max(step_optical_depth, vec3(SKYVIEW_EXTINCTION_EPS));

        vec3 sun_transmittance = skyview_transmittance_to_light(position, sun_dir);
        vec3 sun_ms = skyview_multiple_scattering(position, sun_dir);
        sun_rayleigh += airmass.x * visible_scattering
            * (rayleigh_ph_sun * sun_transmittance + sun_ms);
        sun_mie += airmass.y * visible_scattering
            * (mie_ph_sun * sun_transmittance + sun_ms);

        vec3 moon_transmittance = skyview_transmittance_to_light(position, moon_dir);
        vec3 moon_ms = skyview_multiple_scattering(position, moon_dir);
        moon_rayleigh += airmass.x * visible_scattering
            * (rayleigh_ph_moon * moon_transmittance + moon_ms);
        moon_mie += airmass.y * visible_scattering
            * (mie_ph_moon * moon_transmittance + moon_ms);

        position += ray_step;
        throughput *= step_transmittance;
    }

    vec3 luminance = sun_color * (
        sun_rayleigh * SKYVIEW_RAYLEIGH_COEFFICIENT
        + sun_mie * (SKYVIEW_MIE_ALBEDO * SKYVIEW_MIE_COEFFICIENT)
    ) + moon_color * (
        moon_rayleigh * SKYVIEW_RAYLEIGH_COEFFICIENT
        + moon_mie * (SKYVIEW_MIE_ALBEDO * SKYVIEW_MIE_COEFFICIENT)
    );

#if defined(PLANET_SURFACE_PROXY)
    float t_surface = intersect_sphere(
        world_position,
        world_direction,
        SKYVIEW_PLANET_RADIUS * (1.0 - 1e-6)
    ).x;
    if (t_surface >= 0.0) {
        vec3 ground_pos = world_position + world_direction * t_surface;
        vec3 ground_normal = normalize(ground_pos);
        vec3 irradiance = sun_color * max(dot(ground_normal, sun_dir), 0.0)
            + moon_color * max(dot(ground_normal, moon_dir), 0.0);
        luminance += throughput * irradiance * SKYVIEW_GROUND_ALBEDO * rcp_pi;
    }
#endif

    return luminance;
}

vec3 skyview_unproject(vec2 unit_uv) {
    float signed_y = unit_uv.y < 0.5
        ? -sqr(1.0 - 2.0 * unit_uv.y)
        : sqr(2.0 * unit_uv.y - 1.0);

    float azimuth_angle = unit_uv.x * tau - pi;
    float altitude_angle = signed_y * half_pi;

    float altitude_sin = sin(altitude_angle);
    float altitude_cos = cos(altitude_angle);

    return vec3(
        altitude_cos * sin(azimuth_angle),
        altitude_sin,
        -altitude_cos * cos(azimuth_angle)
    );
}

void main() {
    ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
    if (pixel.x >= SKYVIEW_LUT_RES.x || pixel.y >= SKYVIEW_LUT_RES.y) {
        return;
    }

    vec2 uv = (vec2(pixel) + 0.5) / vec2(SKYVIEW_LUT_RES);
    vec2 unit_uv = vec2(
        from_sub_uvs_to_unit(uv.x, float(SKYVIEW_LUT_RES.x)),
        from_sub_uvs_to_unit(uv.y, float(SKYVIEW_LUT_RES.y))
    );

#if defined(RENDER_BELOW_HORIZON) || defined(PLANET_SURFACE_PROXY)
    float view_height = SKYVIEW_PLANET_RADIUS
        + max(eyeAltitude - SEA_LEVEL, ATMOS_SURFACE_OFFSET);
#else
    float view_height = SKYVIEW_PLANET_RADIUS
        + max(eyeAltitude - SEA_LEVEL, 0.0);
#endif

    vec3 view_dir = skyview_unproject(unit_uv);

#if !defined(RENDER_BELOW_HORIZON) && !defined(PLANET_SURFACE_PROXY)
    if (view_dir.y < 0.0) {
        view_dir.y = -view_dir.y;
    }
#endif

    vec3 world_position = vec3(0.0, view_height, 0.0);
    vec3 sky_radiance = skyview_integrate(
        world_position,
        view_dir,
        get_sun_light_color(),
        get_moon_light_color()
    );

    imageStore(
        atmosphere_skyview_lut,
        pixel,
        vec4(max(sky_radiance, vec3(0.0)), 1.0)
    );
}
