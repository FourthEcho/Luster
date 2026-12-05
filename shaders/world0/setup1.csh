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

layout(local_size_x = 8, local_size_y = 8) in;
const ivec3 workGroups = ivec3(64, 16, 1);

layout(rgba32f) writeonly uniform image2D atmosphere_transmittance_lut;
uniform int frameCounter;

const ivec2 TRANSMITTANCE_LUT_RES = ivec2(512, 128);
const int TRANSMITTANCE_INTEGRATION_STEPS = TRANSMITTANCE_STEPS;
const int TRANSMITTANCE_HALF_STEPS = TRANSMITTANCE_INTEGRATION_STEPS / 2;

const float TRANSMITTANCE_PLANET_RADIUS = 6371e3;
const float TRANSMITTANCE_INNER_RADIUS = TRANSMITTANCE_PLANET_RADIUS - 1e3;
const float TRANSMITTANCE_ATMOSPHERE_RADIUS = TRANSMITTANCE_PLANET_RADIUS + 110e3;
const float TRANSMITTANCE_RAYLEIGH_SCALE_HEIGHT = 8.4e3;
const float TRANSMITTANCE_MIE_SCALE_HEIGHT = 1.25e3;

const vec3 TRANSMITTANCE_RAYLEIGH_COEFFICIENT
    = vec3(8.059375432e-06, 1.671209429e-05, 4.080133294e-05)
        * rec709_to_rec2020;
const vec3 TRANSMITTANCE_MIE_COEFFICIENT
    = vec3(1.666442358e-06, 1.812685127e-06, 1.958927896e-06)
        * rec709_to_rec2020;
const vec3 TRANSMITTANCE_OZONE_COEFFICIENT
    = vec3(8.304280072e-07, 1.314911970e-06, 5.440679729e-08)
        * rec709_to_rec2020
        * vec3(OZONE_COLOR_R, OZONE_COLOR_G, OZONE_COLOR_B);

float transmittance_ozone_density(float altitude_km) {
    return atmos_ozone_density(altitude_km);
}

vec3 transmittance_extinction(float radius) {
    float altitude = max(radius - TRANSMITTANCE_PLANET_RADIUS, 0.0);
    float altitude_km = altitude * 1e-3;

    float rayleigh_density = exp(-altitude / TRANSMITTANCE_RAYLEIGH_SCALE_HEIGHT);
    float mie_density = exp(-altitude / TRANSMITTANCE_MIE_SCALE_HEIGHT);
    float ozone_density = transmittance_ozone_density(altitude_km);

    return TRANSMITTANCE_RAYLEIGH_COEFFICIENT * rayleigh_density
        + TRANSMITTANCE_MIE_COEFFICIENT * mie_density
        + TRANSMITTANCE_OZONE_COEFFICIENT * ozone_density;
}

void integrate_transmittance_segment(
    float r,
    float mu,
    float segment_start,
    float segment_length,
    int sample_count,
    bool cluster_both_ends,
    inout vec3 optical_depth
) {
    float inv_steps = 1.0 / float(sample_count);

    for (int i = 0; i < sample_count; ++i) {
        float t = (float(i) + 0.5) * inv_steps;
        float distance_along_ray;
        float ds;

        if (cluster_both_ends) {
            float t2 = t * t;
            float warped_t = t2 * (3.0 - 2.0 * t);
            float jacobian = 6.0 * t * (1.0 - t);
            distance_along_ray = segment_start + segment_length * warped_t;
            ds = segment_length * jacobian * inv_steps;
        } else {
            // For outward rays, density is highest at the camera. A quadratic
            // parameterization concentrates samples at that endpoint.
            distance_along_ray = segment_start + segment_length * t * t;
            ds = segment_length * 2.0 * t * inv_steps;
        }

        float radius = sqrt(max(
            TRANSMITTANCE_INNER_RADIUS * TRANSMITTANCE_INNER_RADIUS,
            r * r + distance_along_ray * distance_along_ray
                + 2.0 * r * mu * distance_along_ray
        ));
        optical_depth += transmittance_extinction(radius) * ds;
    }
}

void main() {
    if (frameCounter > 0) return;
    ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
    if (any(greaterThanEqual(pixel, TRANSMITTANCE_LUT_RES))) return;

    // Sample texel centres. This matches get_uv_from_unit_range() at runtime.
    vec2 uv = vec2(pixel) / vec2(TRANSMITTANCE_LUT_RES - ivec2(1));

    const float Rg = TRANSMITTANCE_INNER_RADIUS;
    const float Rt = TRANSMITTANCE_ATMOSPHERE_RADIUS;
    const float H = sqrt(Rt * Rt - Rg * Rg);

    // Horizon-aware Hillaire/Bruneton-style transmittance parameterization.
    float rho = H * uv.y;
    float r = sqrt(rho * rho + Rg * Rg);
    float d_min = Rt - r;
    float d_max = rho + H;
    float d = mix(d_min, d_max, uv.x);

    if (d <= 1e-3) {
        imageStore(atmosphere_transmittance_lut, pixel, vec4(1.0, 1.0, 1.0, 0.0));
        return;
    }

    float mu = clamp(
        (H * H - rho * rho - d * d) / (2.0 * r * d),
        -1.0,
        1.0
    );

    // Planet occlusion: do not integrate through the solid planet.
    float impact_parameter = r * sqrt(max(0.0, 1.0 - mu * mu));
    if (mu < 0.0 && impact_parameter < TRANSMITTANCE_PLANET_RADIUS) {
        imageStore(atmosphere_transmittance_lut, pixel, vec4(0.0, 0.0, 0.0, 80.0));
        return;
    }

    vec3 optical_depth = vec3(0.0);
    float tangent_distance = -r * mu;

    if (mu < 0.0 && tangent_distance > 0.0 && tangent_distance < d) {
        // For unoccluded horizon rays, concentrate integration around the
        // closest-approach point, where atmospheric density is highest.
        integrate_transmittance_segment(
            r, mu, 0.0, tangent_distance, TRANSMITTANCE_HALF_STEPS, true, optical_depth
        );
        integrate_transmittance_segment(
            r, mu, tangent_distance, d - tangent_distance, TRANSMITTANCE_HALF_STEPS, true, optical_depth
        );
    } else {
        integrate_transmittance_segment(
            r, mu, 0.0, d, TRANSMITTANCE_INTEGRATION_STEPS, false, optical_depth
        );
    }

    vec3 transmittance = exp(-max(optical_depth, vec3(0.0)));
    float luminance_optical_depth = dot(
        optical_depth,
        vec3(0.2627, 0.6780, 0.0593)
    );

    imageStore(
        atmosphere_transmittance_lut,
        pixel,
        vec4(clamp(transmittance, 0.0, 1.0), luminance_optical_depth)
    );
}
