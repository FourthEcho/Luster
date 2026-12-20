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
#define PROGRAM_SETUP
#include "/lib/global.glsl"
#include "/lib/util/color.glsl"
#include "/lib/atmos/air/constants.glsl"
#include "/lib/util/math.glsl"

layout(local_size_x = 1, local_size_y = 1, local_size_z = 32) in;
const ivec3 workGroups = ivec3(32, 32, 1);

layout(rgba16f) writeonly uniform image2D atmosphere_multiple_scattering_lut;
uniform sampler2D atmosphere_transmittance_lut_sampler;

const ivec2 MULTI_SCATTER_LUT_RES = ATMOS_MULTI_SCATTER_LUT_RES;
const ivec2 MULTI_SCATTER_TRANSMITTANCE_RES = ATMOS_TRANSMITTANCE_LUT_RES;
const int MULTI_SCATTER_INTEGRATION_STEPS = MULTISCATTER_STEPS;
// The 32-lane workgroup reduces 25 active 5x5 sphere directions.
const int MULTI_SCATTER_DIRECTION_COUNT = 25;
const int MULTI_SCATTER_DIRECTION_SQRT_COUNT = 5;
// Extinction becomes tiny at the top of the atmosphere, so the global eps
// (1e-6) is far too coarse for the analytic step integral.
const float MULTI_SCATTER_EXTINCTION_EPS = 1e-15;
// Offset the LUT's ground row by 1% of the atmosphere thickness, matching
// Hillaire's reference. This avoids integrating the ground singularity.
const float MULTI_SCATTER_ALTITUDE_OFFSET = ATMOS_MULTI_SCATTER_ALTITUDE_OFFSET;
// World-space offset used to avoid self-shadowing at the planet surface.
const float MULTI_SCATTER_SURFACE_OFFSET = ATMOS_SURFACE_OFFSET;

const float MULTI_SCATTER_PLANET_RADIUS = ATMOS_PLANET_RADIUS;
const float MULTI_SCATTER_INNER_RADIUS = ATMOS_INNER_RADIUS;
const float MULTI_SCATTER_ATMOSPHERE_RADIUS = ATMOS_OUTER_RADIUS;
const float MULTI_SCATTER_RAYLEIGH_SCALE_HEIGHT = ATMOS_RAYLEIGH_SCALE_HEIGHT;
const float MULTI_SCATTER_MIE_SCALE_HEIGHT = ATMOS_MIE_SCALE_HEIGHT;
const float MULTI_SCATTER_MIE_ALBEDO = ATMOS_MIE_ALBEDO;
// Neutral average surface reflectance. This keeps rays below the geometric
// horizon from becoming mathematically black while avoiding a strong terrain
// color tint in the atmosphere LUT.
// Spectral land albedo (mean ~0.18), matching Bruneton's vec3 ground_albedo
// instead of a single grey scalar.
const vec3 MULTI_SCATTER_GROUND_ALBEDO = vec3(0.19, 0.18, 0.17);

const vec3 MULTI_SCATTER_RAYLEIGH_COEFFICIENT = ATMOS_RAYLEIGH_COEFFICIENT;
const vec3 MULTI_SCATTER_MIE_COEFFICIENT = ATMOS_MIE_COEFFICIENT;
const vec3 MULTI_SCATTER_OZONE_COEFFICIENT = ATMOS_OZONE_COEFFICIENT;

shared vec3 luminance_shared[32];
shared vec3 multi_scattering_shared[32];

float multi_scatter_ozone_density(float altitude_km) {
    return atmos_ozone_density(altitude_km);
}

vec3 multi_scatter_density(float radius) {
    float altitude = max(radius - MULTI_SCATTER_PLANET_RADIUS, 0.0);

    vec2 rayleigh_mie = exp(
        -altitude
        / vec2(
            MULTI_SCATTER_RAYLEIGH_SCALE_HEIGHT,
            MULTI_SCATTER_MIE_SCALE_HEIGHT
        )
    );

    float ozone = multi_scatter_ozone_density(altitude * 1e-3);

    return vec3(rayleigh_mie, ozone);
}

vec3 multi_scatter_scattering(vec3 density) {
    return MULTI_SCATTER_RAYLEIGH_COEFFICIENT * density.x
        + MULTI_SCATTER_MIE_ALBEDO * MULTI_SCATTER_MIE_COEFFICIENT * density.y;
}

vec3 multi_scatter_extinction(vec3 density) {
    return MULTI_SCATTER_RAYLEIGH_COEFFICIENT * density.x
        + MULTI_SCATTER_MIE_COEFFICIENT * density.y
        + MULTI_SCATTER_OZONE_COEFFICIENT * density.z;
}

vec3 multi_scatter_transmittance_to_sun(vec3 position, vec3 sun_dir) {
    return atmos_sample_transmittance(
        atmosphere_transmittance_lut_sampler,
        position,
        sun_dir
    );
}

float multi_scatter_earth_shadow(vec3 position, vec3 sun_dir) {
    vec3 up = normalize(position);
    vec2 roots = intersect_sphere(
        position + up * MULTI_SCATTER_SURFACE_OFFSET,
        sun_dir,
        MULTI_SCATTER_PLANET_RADIUS
    );

    return roots.x >= 0.0 ? 0.0 : 1.0;
}

float multi_scatter_nearest_positive_root(vec2 roots) {
    if (roots.x >= 0.0) {
        return roots.x;
    }
    if (roots.y >= 0.0) {
        return roots.y;
    }
    return -1.0;
}

vec3 multi_scatter_integrate(
    vec3 world_position,
    vec3 world_direction,
    vec3 sun_direction,
    out vec3 multi_scattering
) {
    multi_scattering = vec3(0.0);

    float t_bottom = multi_scatter_nearest_positive_root(
        intersect_sphere(
            world_position,
            world_direction,
            MULTI_SCATTER_PLANET_RADIUS
        )
    );
    float t_top = multi_scatter_nearest_positive_root(
        intersect_sphere(
            world_position,
            world_direction,
            MULTI_SCATTER_ATMOSPHERE_RADIUS
        )
    );

    if (t_top < 0.0) {
        return vec3(0.0);
    }

    float t_max = t_bottom >= 0.0 ? min(t_bottom, t_top) : t_top;
    bool ground = t_bottom >= 0.0 && t_bottom <= t_top;

    if (t_max <= 0.0) {
        return vec3(0.0);
    }

    const float uniform_phase = 1.0 / (4.0 * pi);

    vec3 luminance = vec3(0.0);
    vec3 throughput = vec3(1.0);
    float previous_distance = 0.0;

    for (int i = 0; i < MULTI_SCATTER_INTEGRATION_STEPS; ++i) {
        // Midpoint sample each equal-length integration segment.
        float distance_along_ray = t_max
            * (float(i) + 0.5) / float(MULTI_SCATTER_INTEGRATION_STEPS);
        float step_length = distance_along_ray - previous_distance;
        previous_distance = distance_along_ray;

        vec3 position
            = world_position + world_direction * distance_along_ray;

        vec3 density = multi_scatter_density(length(position));
        vec3 scattering = multi_scatter_scattering(density);
        vec3 extinction = multi_scatter_extinction(density);
        vec3 sample_transmittance = exp(-extinction * step_length);

        vec3 transmittance_to_sun
            = multi_scatter_transmittance_to_sun(position, sun_direction);
        float earth_shadow = multi_scatter_earth_shadow(position, sun_direction);

        vec3 single_scattering
            = earth_shadow * transmittance_to_sun * scattering * uniform_phase;

        vec3 integrated_single_scattering
            = (single_scattering - single_scattering * sample_transmittance)
                / max(extinction, vec3(MULTI_SCATTER_EXTINCTION_EPS));
        luminance += throughput * integrated_single_scattering;

        vec3 integrated_scattering
            = (scattering - scattering * sample_transmittance)
                / max(extinction, vec3(MULTI_SCATTER_EXTINCTION_EPS));
        multi_scattering += throughput * integrated_scattering;

        throughput *= sample_transmittance;
    }

#ifdef CALCULATE_BOUNCED_LIGHT
    if (ground && t_bottom > 0.0) {
        vec3 position = world_position + world_direction * t_bottom;
        vec3 transmittance_to_sun
            = multi_scatter_transmittance_to_sun(position, sun_direction);
        float n_dot_l = max(dot(normalize(position), sun_direction), 0.0);

        luminance += transmittance_to_sun * throughput * n_dot_l
            * MULTI_SCATTER_GROUND_ALBEDO / pi;
    }
#endif

    return luminance;
}

vec3 multi_scatter_sphere_direction(int index) {
    float i = 0.5 + float(index / MULTI_SCATTER_DIRECTION_SQRT_COUNT);
    float j = 0.5 + float(index % MULTI_SCATTER_DIRECTION_SQRT_COUNT);
    float sqrt_sample_count = float(MULTI_SCATTER_DIRECTION_SQRT_COUNT);

    float rand_a = i / sqrt_sample_count;
    float rand_b = j / sqrt_sample_count;

    float theta = 2.0 * pi * rand_a;
    float phi = acos(1.0 - 2.0 * rand_b);

    float cos_phi = cos(phi);
    float sin_phi = sin(phi);
    float cos_theta = cos(theta);
    float sin_theta = sin(theta);

    return vec3(cos_theta * sin_phi, sin_theta * sin_phi, cos_phi);
}

void main() {
    ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
    uint i = gl_LocalInvocationID.z;

    // LUT coordinates: mu_s in [-1, 1], altitude in [0, 1].
    // Texel-centre coordinates, as in Hillaire's NewMultiScattCS.
    vec2 uv = (vec2(pixel) + 0.5) / vec2(MULTI_SCATTER_LUT_RES);
    // Hillaire's fromSubUvsToUnit: bake on the same sub-texel domain that the
    // skyview lookup samples with fromUnitToSubUvs.
    uv = vec2(
        from_sub_uvs_to_unit(uv.x, float(MULTI_SCATTER_LUT_RES.x)),
        from_sub_uvs_to_unit(uv.y, float(MULTI_SCATTER_LUT_RES.y))
    );
    float mu_s = uv.x * 2.0 - 1.0;
    float altitude_normalized
        = clamp(uv.y + MULTI_SCATTER_ALTITUDE_OFFSET, 0.0, 1.0);
    float radius = MULTI_SCATTER_PLANET_RADIUS
        + altitude_normalized
            * (MULTI_SCATTER_ATMOSPHERE_RADIUS
                - MULTI_SCATTER_PLANET_RADIUS
                - MULTI_SCATTER_SURFACE_OFFSET);

    vec3 sun_direction
        = vec3(0.0, mu_s, sqrt(max(0.0, 1.0 - mu_s * mu_s)));
    vec3 world_position = vec3(0.0, radius, 0.0);

    vec3 multi_scattering = vec3(0.0);
    vec3 luminance = vec3(0.0);
    if (i < uint(MULTI_SCATTER_DIRECTION_COUNT)) {
        vec3 world_direction = multi_scatter_sphere_direction(int(i));
        luminance = multi_scatter_integrate(
            world_position,
            world_direction,
            sun_direction,
            multi_scattering
        );
    }

#ifdef GL_KHR_shader_subgroup_arithmetic
    vec3 subgroup_luminance = subgroupAdd(luminance);
    vec3 subgroup_multi_scattering = subgroupAdd(multi_scattering);
    if (subgroupElect()) {
        luminance_shared[gl_SubgroupID] = subgroup_luminance;
        multi_scattering_shared[gl_SubgroupID] = subgroup_multi_scattering;
    }
    barrier();

    if (i == 0u) {
        vec3 total_luminance = vec3(0.0);
        vec3 total_multi_scattering = vec3(0.0);
        for (uint s = 0u; s < gl_NumSubgroups; ++s) {
            total_luminance += luminance_shared[s];
            total_multi_scattering += multi_scattering_shared[s];
        }
        const float direction_count = float(MULTI_SCATTER_DIRECTION_COUNT);

        vec3 average_luminance = total_luminance / direction_count;
        vec3 average_multi_scattering
            = total_multi_scattering / direction_count;
#else
    luminance_shared[i] = luminance;
    multi_scattering_shared[i] = multi_scattering;

    barrier();

#define MULTI_SCATTER_REDUCE(STRIDE) \
    if (i < (STRIDE)) { \
        luminance_shared[i] += luminance_shared[i + (STRIDE)]; \
        multi_scattering_shared[i] += multi_scattering_shared[i + (STRIDE)]; \
    } \
    barrier();

    MULTI_SCATTER_REDUCE(16u)
    MULTI_SCATTER_REDUCE(8u)
    MULTI_SCATTER_REDUCE(4u)
    MULTI_SCATTER_REDUCE(2u)
    MULTI_SCATTER_REDUCE(1u)

#undef MULTI_SCATTER_REDUCE

    if (i == 0u) {
        const float direction_count = float(MULTI_SCATTER_DIRECTION_COUNT);

        vec3 average_luminance = luminance_shared[0] / direction_count;
        vec3 average_multi_scattering
            = multi_scattering_shared[0] / direction_count;
#endif

        // Sum all scattering orders as a geometric series.
        vec3 multiple_scattering = average_luminance
            / (vec3(1.0)
               - min(average_multi_scattering, vec3(0.999)));

        // The alpha channel stores the averaged multiple-scattering fraction
        // f_ms for diagnostics / future de-duplication. The skyview bake
        // currently consumes only .rgb; no shader subtracts this fraction.
        float multiple_scattering_fraction = clamp(
            dot(average_multi_scattering, vec3(1.0 / 3.0)),
            0.0,
            0.999
        );

        imageStore(
            atmosphere_multiple_scattering_lut,
            pixel,
            vec4(
                max(multiple_scattering, vec3(0.0)),
                multiple_scattering_fraction
            )
        );
    }
}
