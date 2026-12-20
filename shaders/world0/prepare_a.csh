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

#include "/lib/global.glsl"
#include "/lib/util/color.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/phaseFunctions.glsl"
#include "/lib/atmos/air/constants.glsl"
#include "/lib/light/colors.glsl"

layout(local_size_x = 4, local_size_y = 4, local_size_z = 4) in;
// 32x32x32 AP LUT: ceil(32 / 4) dispatch groups on every axis.
const ivec3 workGroups = ivec3(8, 8, 8);

layout(r11f_g11f_b10f) writeonly uniform image3D atmosphere_aerial_perspective_lut;

uniform sampler2D atmosphere_transmittance_lut_sampler;
uniform sampler2D atmosphere_multiple_scattering_lut_sampler;
uniform float eyeAltitude;
uniform int moonPhase;
uniform float rainStrength;

uniform mat4 gbufferProjectionInverse;
uniform mat4 gbufferModelViewInverse;

const int AP_RES = AERIAL_PERSPECTIVE_RES;
const int AP_SLICES = AERIAL_PERSPECTIVE_SLICES;
const float AP_MAX_DEPTH = AERIAL_PERSPECTIVE_MAX_DISTANCE;
const int AP_INTEGRATION_STEPS = 20;

const ivec2 AP_TRANSMITTANCE_RES = ATMOS_TRANSMITTANCE_LUT_RES;
const ivec2 AP_MULTISCATTER_RES = ATMOS_MULTI_SCATTER_LUT_RES;

const float AP_EXTINCTION_EPS = 1e-6;
const float AP_SURFACE_OFFSET = ATMOS_SURFACE_OFFSET;
const float AP_MULTISCATTER_ALTITUDE_OFFSET = ATMOS_MULTI_SCATTER_ALTITUDE_OFFSET;

const float AP_PLANET_RADIUS = ATMOS_PLANET_RADIUS;
const float AP_INNER_RADIUS = ATMOS_INNER_RADIUS;
const float AP_OUTER_RADIUS = ATMOS_OUTER_RADIUS;
const float AP_RAYLEIGH_SCALE_HEIGHT = ATMOS_RAYLEIGH_SCALE_HEIGHT;
const float AP_MIE_SCALE_HEIGHT = ATMOS_MIE_SCALE_HEIGHT;
const float AP_MIE_ALBEDO = ATMOS_MIE_ALBEDO;
const float AP_SUN_ANGULAR_RADIUS = SUN_ANGULAR_RADIUS * degree;
const float AP_MOON_ANGULAR_RADIUS = MOON_ANGULAR_RADIUS * degree;

const vec3 AP_RAYLEIGH_COEFFICIENT = ATMOS_RAYLEIGH_COEFFICIENT;
const vec3 AP_MIE_COEFFICIENT = ATMOS_MIE_COEFFICIENT;
const vec3 AP_OZONE_COEFFICIENT = ATMOS_OZONE_COEFFICIENT;

vec3 ap_density(float radius) {
    // Clamp altitude to sea level to match setup1.csh and setup2.csh.
    float altitude = max(radius - AP_PLANET_RADIUS, 0.0);
    vec2 rayleigh_mie = exp(
        -altitude / vec2(AP_RAYLEIGH_SCALE_HEIGHT, AP_MIE_SCALE_HEIGHT)
    );
    return vec3(
        rayleigh_mie,
        atmos_ozone_density(altitude * 1e-3)
    );
}

vec3 ap_extinction(vec3 density) {
    return AP_RAYLEIGH_COEFFICIENT * density.x
        + AP_MIE_COEFFICIENT * density.y
        + AP_OZONE_COEFFICIENT * density.z;
}

vec3 ap_transmittance_to_light(vec3 position, vec3 light_dir) {
    return atmos_sample_transmittance(
        atmosphere_transmittance_lut_sampler,
        position,
        light_dir
    );
}

vec3 ap_multiple_scattering_energy(vec3 position, vec3 light_dir) {
    return atmos_sample_multiscatter(
        atmosphere_multiple_scattering_lut_sampler,
        position,
        light_dir
    ).rgb * MULTISCATTER_STRENGTH;
}

float ap_earth_shadow(vec3 position, vec3 light_dir) {
    vec3 up = normalize(position);
    vec2 roots = intersect_sphere(
        position + up * AP_SURFACE_OFFSET,
        light_dir,
        AP_PLANET_RADIUS
    );
    return roots.x >= 0.0 ? 0.0 : 1.0;
}

float ap_mie_phase_sun(float nu) {
    return atmos_mie_phase_sun(nu);
}

float ap_mie_phase_moon(float nu) {
    return atmos_mie_phase_moon(nu, moonPhase);
}

vec3 ap_integrate_scattering(
    vec3 world_position,
    vec3 world_direction,
    float max_distance,
    vec3 sun_color,
    vec3 moon_color
) {
    vec2 dists = intersect_spherical_shell(
        world_position,
        world_direction,
        AP_INNER_RADIUS,
        AP_OUTER_RADIUS
    );
    if (dists.y < 0.0 || dists.y <= dists.x) {
        return vec3(0.0);
    }

    float ray_length = min(dists.y - dists.x, max_distance);
    if (ray_length <= 0.0) {
        return vec3(0.0);
    }

    float sun_visibility = smoothstep(-0.05, 0.15, sun_dir.y);
    float moon_visibility = 1.0 - sun_visibility;
    bool sun_active = sun_visibility > eps;
    bool moon_active = moon_visibility > eps;

    float nu_sun = dot(world_direction, sun_dir);
    float nu_moon = dot(world_direction, moon_dir);
    vec3 rayleigh_phase_sun = rayleigh_phase(nu_sun);
    vec3 rayleigh_phase_moon = rayleigh_phase(nu_moon);
    float mie_phase_sun = ap_mie_phase_sun(nu_sun);
    float mie_phase_moon = ap_mie_phase_moon(nu_moon);

    float step_length = ray_length / float(AP_INTEGRATION_STEPS);
    vec3 ray_step = world_direction * step_length;
    vec3 ray_position = world_position + world_direction * dists.x + ray_step * 0.5;
    vec3 throughput = vec3(1.0);
    vec3 sun_rayleigh = vec3(0.0);
    vec3 sun_mie = vec3(0.0);
    vec3 moon_rayleigh = vec3(0.0);
    vec3 moon_mie = vec3(0.0);

    for (int i = 0; i < AP_INTEGRATION_STEPS; ++i) {
        vec3 density = ap_density(length(ray_position));
        vec3 airmass = density * step_length;
        vec3 extinction = ap_extinction(density);
        vec3 step_optical_depth = extinction * step_length;
        vec3 step_transmittance = exp(-step_optical_depth);
        vec3 visible_scattering = throughput * (1.0 - step_transmittance)
            / max(step_optical_depth, vec3(AP_EXTINCTION_EPS));

        if (sun_active) {
            float earth_shadow = ap_earth_shadow(ray_position, sun_dir);
            vec3 light_transmittance = ap_transmittance_to_light(ray_position, sun_dir);
            vec3 multiscatter = ap_multiple_scattering_energy(ray_position, sun_dir);
            vec3 light_visibility = light_transmittance * earth_shadow;

            sun_rayleigh += airmass.x * visible_scattering
                * (rayleigh_phase_sun * light_visibility + multiscatter);
            sun_mie += airmass.y * visible_scattering
                * (mie_phase_sun * light_visibility + multiscatter);
        }

        if (moon_active) {
            float earth_shadow = ap_earth_shadow(ray_position, moon_dir);
            vec3 light_transmittance
                = ap_transmittance_to_light(ray_position, moon_dir);
            vec3 multiscatter = ap_multiple_scattering_energy(ray_position, moon_dir);
            vec3 light_visibility = light_transmittance * earth_shadow;

            moon_rayleigh += airmass.x * visible_scattering
                * (rayleigh_phase_moon * light_visibility + multiscatter);
            moon_mie += airmass.y * visible_scattering
                * (mie_phase_moon * light_visibility + multiscatter);
        }

        throughput *= step_transmittance;
        ray_position += ray_step;
    }

    vec3 sun_scattering = sun_rayleigh * AP_RAYLEIGH_COEFFICIENT
        + sun_mie * (AP_MIE_ALBEDO * AP_MIE_COEFFICIENT);
    vec3 moon_scattering = moon_rayleigh * AP_RAYLEIGH_COEFFICIENT
        + moon_mie * (AP_MIE_ALBEDO * AP_MIE_COEFFICIENT);

    float rain_attenuation = 1.0 - 0.9 * rainStrength;
    return max(
        (sun_scattering * sun_color * sun_visibility
            + moon_scattering * moon_color * moon_visibility)
            * rain_attenuation,
        vec3(0.0)
    );
}

void main() {
    ivec3 pixel = ivec3(gl_GlobalInvocationID);
    if (any(greaterThanEqual(pixel, ivec3(AP_RES, AP_RES, AP_SLICES)))) {
        return;
    }

    vec2 uv = (vec2(pixel.xy) + 0.5) / float(AP_RES);
    vec2 ndc = uv * 2.0 - 1.0;
    vec4 view = gbufferProjectionInverse * vec4(ndc, 1.0, 1.0);
    vec3 view_direction = normalize(view.xyz / view.w);
    vec3 world_direction = normalize(mat3(gbufferModelViewInverse) * view_direction);

#if defined(RENDER_BELOW_HORIZON)
    float view_height = AP_PLANET_RADIUS
        + max(eyeAltitude - SEA_LEVEL, ATMOS_SURFACE_OFFSET);
#else
    float view_height = AP_PLANET_RADIUS
        + max(eyeAltitude - SEA_LEVEL, 0.0);
#endif
    vec3 world_position = vec3(0.0, view_height, 0.0);

    float depth_uv = from_sub_uvs_to_unit(
        (float(pixel.z) + 0.5) / float(AP_SLICES),
        float(AP_SLICES)
    );
    float target_distance = sqr(sqr(clamp(depth_uv, 0.0, 1.0))) * AP_MAX_DEPTH;

    vec3 scattering = ap_integrate_scattering(
        world_position,
        world_direction,
        target_distance,
        get_sun_light_color(),
        get_moon_light_color()
    );

    // AP stores RGB in-scattered radiance only. Runtime transmittance is reconstructed
    // independently from the RGB transmittance LUT.
    imageStore(
        atmosphere_aerial_perspective_lut,
        pixel,
        vec4(scattering, 1.0)
    );
}
