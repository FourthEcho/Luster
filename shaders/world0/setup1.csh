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

layout(local_size_x = 8, local_size_y = 8) in;
const ivec3 workGroups = ivec3(32, 8, 1);

layout(r11f_g11f_b10f) writeonly uniform image2D atmosphere_transmittance_lut;
const ivec2 TRANSMITTANCE_LUT_RES = ATMOS_TRANSMITTANCE_LUT_RES;
const int TRANSMITTANCE_INTEGRATION_STEPS = TRANSMITTANCE_STEPS;

const float TRANSMITTANCE_PLANET_RADIUS = ATMOS_PLANET_RADIUS;
const float TRANSMITTANCE_INNER_RADIUS = ATMOS_INNER_RADIUS;
const float TRANSMITTANCE_ATMOSPHERE_RADIUS = ATMOS_OUTER_RADIUS;
const float TRANSMITTANCE_RAYLEIGH_SCALE_HEIGHT = ATMOS_RAYLEIGH_SCALE_HEIGHT;
const float TRANSMITTANCE_MIE_SCALE_HEIGHT = ATMOS_MIE_SCALE_HEIGHT;

const vec3 TRANSMITTANCE_RAYLEIGH_COEFFICIENT = ATMOS_RAYLEIGH_COEFFICIENT;
const vec3 TRANSMITTANCE_MIE_COEFFICIENT = ATMOS_MIE_COEFFICIENT;
const vec3 TRANSMITTANCE_OZONE_COEFFICIENT = ATMOS_OZONE_COEFFICIENT;

vec3 transmittance_extinction(float radius) {
    float altitude = max(radius - TRANSMITTANCE_PLANET_RADIUS, 0.0);
    float altitude_km = altitude * 1e-3;

    float rayleigh_density = exp(-altitude / TRANSMITTANCE_RAYLEIGH_SCALE_HEIGHT);
    float mie_density = exp(-altitude / TRANSMITTANCE_MIE_SCALE_HEIGHT);
    float ozone_density = atmos_ozone_density(altitude_km);

    return TRANSMITTANCE_RAYLEIGH_COEFFICIENT * rayleigh_density
        + TRANSMITTANCE_MIE_COEFFICIENT * mie_density
        + TRANSMITTANCE_OZONE_COEFFICIENT * ozone_density;
}

void main() {
    ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
    if (any(greaterThanEqual(pixel, TRANSMITTANCE_LUT_RES))) return;

    // Bruneton/Hillaire horizon-warped parameterization: concentrates texels
    // near the horizon and avoids interpolating across planet occlusion.
    vec2 uv = (vec2(pixel) + 0.5) / vec2(TRANSMITTANCE_LUT_RES);
    float x_mu = clamp(
        (uv.x - 0.5 / float(TRANSMITTANCE_LUT_RES.x))
            / (1.0 - 1.0 / float(TRANSMITTANCE_LUT_RES.x)),
        0.0,
        1.0
    );
    float x_r = clamp(
        (uv.y - 0.5 / float(TRANSMITTANCE_LUT_RES.y))
            / (1.0 - 1.0 / float(TRANSMITTANCE_LUT_RES.y)),
        0.0,
        1.0
    );
    const float H = sqrt(
        max(
            TRANSMITTANCE_ATMOSPHERE_RADIUS * TRANSMITTANCE_ATMOSPHERE_RADIUS
                - TRANSMITTANCE_INNER_RADIUS * TRANSMITTANCE_INNER_RADIUS,
            0.0
        )
    );
    float rho = H * x_r;
    float radius = sqrt(rho * rho + TRANSMITTANCE_INNER_RADIUS * TRANSMITTANCE_INNER_RADIUS);
    float d_min = TRANSMITTANCE_ATMOSPHERE_RADIUS - radius;
    float d_max = rho + H;
    float d = d_min + x_mu * (d_max - d_min);
    float mu = (d == 0.0)
        ? 1.0
        : clamp(
            (H * H - rho * rho - d * d) / (2.0 * radius * d),
            -1.0,
            1.0
        );

    vec3 ray_origin = vec3(0.0, radius, 0.0);
    vec3 ray_direction = vec3(
        0.0,
        mu,
        sqrt(max(1.0 - mu * mu, 0.0))
    );

    // Planet occlusion: rays that cross the solid planet have no transmittance.
    if (intersect_sphere(
        ray_origin,
        ray_direction,
        TRANSMITTANCE_PLANET_RADIUS * (1.0 - eps)
    ).x >= 0.0) {
        imageStore(
            atmosphere_transmittance_lut,
            pixel,
            vec4(0.0, 0.0, 0.0, 1.0)
        );
        return;
    }

    float ray_length = intersect_sphere(
        ray_origin,
        ray_direction,
        TRANSMITTANCE_ATMOSPHERE_RADIUS
    ).y;
    if (ray_length <= 0.0) {
        imageStore(
            atmosphere_transmittance_lut,
            pixel,
            vec4(1.0, 1.0, 1.0, 1.0)
        );
        return;
    }

    float step_length = ray_length / float(TRANSMITTANCE_INTEGRATION_STEPS - 1);
    vec3 ray_step = ray_direction * step_length;
    vec3 ray_position = ray_origin;
    vec3 optical_depth = vec3(0.0);

    for (int i = 0; i < TRANSMITTANCE_INTEGRATION_STEPS; ++i) {
        float weight = (i == 0 || i == TRANSMITTANCE_INTEGRATION_STEPS - 1)
            ? 0.5
            : 1.0;
        optical_depth += transmittance_extinction(length(ray_position)) * weight;
        ray_position += ray_step;
    }

    optical_depth *= step_length;
    vec3 transmittance = exp(-max(optical_depth, vec3(0.0)));
    imageStore(
        atmosphere_transmittance_lut,
        pixel,
        vec4(clamp(transmittance, 0.0, 1.0), 1.0)
    );
}
