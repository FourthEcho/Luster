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
#include "/lib/global.glsl"
#include "/lib/util/color.glsl"
#include "/lib/atmos/air/constants.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/phaseFunctions.glsl"
#if defined(RENDER_BELOW_HORIZON) && defined(PLANET_SURFACE_PROXY)
#include "/lib/brdf/hammon.glsl"
#endif

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;
const ivec3 workGroups = ivec3(24, 14, 1);

layout(rgba16f) writeonly uniform image2D atmosphere_skyview_lut_sun;
layout(rgba16f) writeonly uniform image2D atmosphere_skyview_lut_moon;

uniform sampler2D atmosphere_transmittance_lut_sampler;
uniform sampler2D atmosphere_multiple_scattering_lut_sampler;

uniform vec3 sun_dir;
uniform vec3 moon_dir;
uniform float eyeAltitude;
uniform int moonPhase;

const ivec2 SKYVIEW_LUT_RES = ivec2(192, 108);
// Must match the transmittance LUT in shaders.properties.
const ivec2 SKYVIEW_TRANSMITTANCE_RES = ivec2(512, 128);
// Must match MULTI_SCATTER_LUT_RES in world0/setup2.csh.
const ivec2 SKYVIEW_MULTI_SCATTER_RES = ivec2(32, 32);

const int SKYVIEW_MARCH_STEPS = SKYVIEW_STEPS;
const float SKYVIEW_EXTINCTION_EPS = 1e-15;
const float SKYVIEW_SURFACE_OFFSET = ATMOS_SURFACE_OFFSET;
const float SKYVIEW_ALTITUDE_OFFSET = 0.01;

const float SKYVIEW_PLANET_RADIUS = 6371e3;
const float SKYVIEW_INNER_RADIUS = SKYVIEW_PLANET_RADIUS - 1e3;
const float SKYVIEW_OUTER_RADIUS = SKYVIEW_PLANET_RADIUS + 110e3;
const float SKYVIEW_RAYLEIGH_SCALE_HEIGHT = 8.4e3;
const float SKYVIEW_MIE_SCALE_HEIGHT = 1.25e3;
const float SKYVIEW_MIE_ALBEDO = 0.9;
const float SKYVIEW_OBSTRUCTION_RADIUS = SKYVIEW_PLANET_RADIUS;
const vec3 SKYVIEW_GROUND_ALBEDO = vec3(0.19, 0.18, 0.17);
const float SKYVIEW_SUN_ANGULAR_RADIUS = SUN_ANGULAR_RADIUS * degree;
const float SKYVIEW_MOON_ANGULAR_RADIUS = MOON_ANGULAR_RADIUS * degree;

const vec3 SKYVIEW_RAYLEIGH_COEFFICIENT
    = vec3(6.800000000e-06, 1.671209429e-05, 4.080133294e-05)
        * rec709_to_rec2020;
const vec3 SKYVIEW_MIE_COEFFICIENT
    = vec3(1.666442358e-06, 1.812685127e-06, 1.958927896e-06)
        * rec709_to_rec2020;
const vec3 SKYVIEW_OZONE_COEFFICIENT
    = vec3(8.304280072e-07, 1.314911970e-06, 5.440679729e-08)
        * rec709_to_rec2020
        * vec3(OZONE_COLOR_R, OZONE_COLOR_G, OZONE_COLOR_B);

float skyview_ozone_density(float altitude_km) {
    return atmos_ozone_density(altitude_km);
}

vec3 skyview_density(float radius) {
    float altitude = max(radius - SKYVIEW_PLANET_RADIUS, 0.0);

    vec2 rayleigh_mie = exp2(
        -altitude
        * (1.44269504 / vec2(
            SKYVIEW_RAYLEIGH_SCALE_HEIGHT,
            SKYVIEW_MIE_SCALE_HEIGHT
        ))
    );

    return vec3(rayleigh_mie, skyview_ozone_density(altitude * 1e-3));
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

vec3 skyview_mie_phase_sun(float nu) {
    float mie = nvidia_phase_area(nu, 0.86, 1.0, SKYVIEW_SUN_ANGULAR_RADIUS);
    return vec3(mie) * 0.2; // artistic scale, must match world0/prepare_a.csh
}

vec3 skyview_mie_phase_moon(float nu) {
    float moon_intensity = 1.02;

    float t = float(moonPhase) / 4.0;
    t = t > 1.0 ? 2.0 - t : t;
    t = sqr(1.0 - t) * 0.04 + 0.96; // small phase difference

    float radius = 2.0 * SKYVIEW_MOON_ANGULAR_RADIUS;
    float mie = nvidia_phase_area(nu, 0.90 * t, 1.0, radius);
    return vec3(mie) * moon_intensity;
}

vec3 skyview_transmittance_to_light(vec3 position, vec3 light_dir) {
    float r = length(position);
    float mu = dot(position / r, light_dir);

    // Planet occlusion: rays through the solid planet carry no light.
    if (intersect_sphere(mu, r, SKYVIEW_PLANET_RADIUS).x >= 0.0) {
        return vec3(0.0);
    }

    const float H = sqrt(
        max(
            SKYVIEW_OUTER_RADIUS * SKYVIEW_OUTER_RADIUS
                - SKYVIEW_INNER_RADIUS * SKYVIEW_INNER_RADIUS,
            0.0
        )
    );
    float rho = sqrt(
        max(r * r - SKYVIEW_INNER_RADIUS * SKYVIEW_INNER_RADIUS, 0.0)
    );

    float d = intersect_sphere(mu, r, SKYVIEW_OUTER_RADIUS).y;
    float d_min = SKYVIEW_OUTER_RADIUS - r;
    float d_max = rho + H;

    float u_mu = get_uv_from_unit_range(
        clamp((d - d_min) / max(d_max - d_min, eps), 0.0, 1.0),
        SKYVIEW_TRANSMITTANCE_RES.x
    );
    float u_r = get_uv_from_unit_range(
        clamp(rho / max(H, eps), 0.0, 1.0),
        SKYVIEW_TRANSMITTANCE_RES.y
    );

    return textureLod(
        atmosphere_transmittance_lut_sampler,
        vec2(u_mu, u_r),
        0.0
    ).rgb;
}

vec4 skyview_multiple_scattering(vec3 position, vec3 light_dir) {
    float r = length(position);
    float mu_s = dot(position / r, light_dir);

    float altitude = clamp(
        (r - SKYVIEW_PLANET_RADIUS)
            / (SKYVIEW_OUTER_RADIUS - SKYVIEW_PLANET_RADIUS
                - SKYVIEW_SURFACE_OFFSET)
            - SKYVIEW_ALTITUDE_OFFSET,
        0.0,
        1.0
    );

    vec2 uv = vec2(mu_s * 0.5 + 0.5, altitude);
    uv = vec2(
        from_unit_to_sub_uvs(uv.x, float(SKYVIEW_MULTI_SCATTER_RES.x)),
        from_unit_to_sub_uvs(uv.y, float(SKYVIEW_MULTI_SCATTER_RES.y))
    );
    return textureLod(atmosphere_multiple_scattering_lut_sampler, uv, 0.0);
}

float skyview_earth_shadow(vec3 position, vec3 light_dir) {
    vec3 up = normalize(position);
    vec2 roots = intersect_sphere(
        position + up * SKYVIEW_SURFACE_OFFSET,
        light_dir,
        SKYVIEW_PLANET_RADIUS
    );
    return roots.x >= 0.0 ? 0.0 : 1.0;
}

float skyview_nearest_positive_root(vec2 roots) {
    if (roots.x >= 0.0) {
        return roots.x;
    }
    if (roots.y >= 0.0) {
        return roots.y;
    }
    return -1.0;
}

#if defined(RENDER_BELOW_HORIZON) && defined(PLANET_SURFACE_PROXY)
float skyview_distribution_ggx(float NoH_sq, float alpha_sq) {
    alpha_sq = max(alpha_sq, 1e-6);
    return alpha_sq / (pi * sqr(1.0 - NoH_sq + NoH_sq * alpha_sq));
}

float skyview_v2_smith_ggx(float NoL, float NoV, float alpha_sq) {
    float ggx_l = NoV * sqrt((-NoL * alpha_sq + NoL) * NoL + alpha_sq);
    float ggx_v = NoL * sqrt((-NoV * alpha_sq + NoV) * NoV + alpha_sq);
    return 0.5 / max(ggx_l + ggx_v, 1e-6);
}

// Karis 2013 spherical area-light GGX specular for sun/moon angular discs.
float skyview_planet_specular(
    float NoL,
    float NoV,
    float NoH,
    float LoH,
    float roughness,
    float f0,
    float light_radius
) {
    if (NoL <= 0.0 || NoV <= 0.0) {
        return 0.0;
    }

    float alpha = roughness * roughness;
    float alpha_prime = clamp(alpha + 0.5 * light_radius, 0.0, 1.0);
    float alpha_sq = alpha * alpha;
    float alpha_prime_sq = alpha_prime * alpha_prime;

    // Energy-preserving normalization for the broadened NDF.
    float norm = alpha_sq / max(alpha_prime_sq, 1e-6);
    float d = skyview_distribution_ggx(NoH * NoH, alpha_prime_sq) * norm;
    float v = skyview_v2_smith_ggx(max(NoL, 1e-3), max(NoV, 1e-3), alpha_sq);
    float f = fresnel_dielectric(LoH, f0).x;

    // Single-pass GGX multi-scattering energy compensation (Turquin 2019).
    float ess = clamp(
        1.0 - 0.5 * roughness * (1.0 - 0.3 * NoV),
        0.25,
        1.0
    );
    float multi_scatter = 1.0 + f0 * (1.0 / ess - 1.0);

    return NoL * d * v * f * multi_scatter;
}

vec3 skyview_reflected_sky(
    vec3 origin,
    vec3 dir,
    vec3 light_dir,
    bool is_sun
) {
    float t_top = skyview_nearest_positive_root(
        intersect_sphere(origin, dir, SKYVIEW_OUTER_RADIUS)
    );
    if (t_top <= 0.0) {
        return vec3(0.0);
    }

    const int REFL_STEPS = 8;
    float dt = t_top / float(REFL_STEPS);
    float nu = dot(dir, light_dir);
    vec3 rayleigh_ph = rayleigh_phase(nu);
    vec3 mie_ph = is_sun
        ? skyview_mie_phase_sun(nu)
        : skyview_mie_phase_moon(nu);

    vec3 luminance = vec3(0.0);
    vec3 throughput = vec3(1.0);

    for (int i = 0; i < REFL_STEPS; ++i) {
        float t = t_top * (float(i) + 0.5) / float(REFL_STEPS);
        vec3 position = origin + dir * t;

        vec3 density = skyview_density(length(position));
        vec3 scattering = skyview_scattering(density);
        vec3 extinction = skyview_extinction(density);
        vec3 step_transmittance = exp2(-extinction * (dt * 1.44269504));

        vec3 transmittance_to_light
            = skyview_transmittance_to_light(position, light_dir);
        float shadow = skyview_earth_shadow(position, light_dir);

        vec3 phase_times_scattering
            = SKYVIEW_RAYLEIGH_COEFFICIENT * density.x * rayleigh_ph
            + SKYVIEW_MIE_ALBEDO * SKYVIEW_MIE_COEFFICIENT * density.y
                * mie_ph;

        vec3 multiple_scattering
            = skyview_multiple_scattering(position, light_dir).rgb;

        vec3 source = shadow * transmittance_to_light
                * phase_times_scattering
            + multiple_scattering * scattering * MULTISCATTER_STRENGTH;

        vec3 integrated_source
            = (source - source * step_transmittance)
                / max(extinction, vec3(SKYVIEW_EXTINCTION_EPS));

        luminance += throughput * integrated_source;
        throughput *= step_transmittance;
    }

    return luminance;
}
#endif

vec3 skyview_integrate(
    vec3 world_position,
    vec3 world_direction,
    vec3 light_dir,
    bool is_sun
) {
    // Only treat the planet as an obstruction when the view ray points
    // toward its surface. At the exact surface, the sphere intersection has
    // a zero-distance root for BOTH upward and downward rays; accepting that
    // root unconditionally truncates the entire sky to zero length.
    bool ray_points_into_ground = dot(world_position, world_direction) < 0.0;
    float t_bottom = ray_points_into_ground
        ? skyview_nearest_positive_root(
              intersect_sphere(
                  world_position,
                  world_direction,
                  SKYVIEW_OBSTRUCTION_RADIUS
              )
          )
        : -1.0;

    float t_top = skyview_nearest_positive_root(
        intersect_sphere(
            world_position,
            world_direction,
            SKYVIEW_OUTER_RADIUS
        )
    );

    if (t_top < 0.0) {
        return vec3(0.0);
    }

    float t_max = t_bottom >= 0.0 && t_bottom <= t_top
        ? min(t_bottom, t_top)
        : t_top;
    if (t_max < 0.0) {
        return vec3(0.0);
    }

    float dt = t_max / float(SKYVIEW_MARCH_STEPS);
    float nu = dot(world_direction, light_dir);

    vec3 rayleigh_ph = rayleigh_phase(nu);
    vec3 mie_ph = is_sun
        ? skyview_mie_phase_sun(nu)
        : skyview_mie_phase_moon(nu);

    vec3 luminance = vec3(0.0);
    vec3 throughput = vec3(1.0);

    // A zero-length segment is valid when the camera is exactly on the
    // surface, in which case there is no atmosphere to integrate.
    if (t_max > 0.0) {
        for (int i = 0; i < SKYVIEW_MARCH_STEPS; ++i) {
            float t = t_max * (float(i) + 0.5)
                / float(SKYVIEW_MARCH_STEPS);
            vec3 position = world_position + world_direction * t;

            vec3 density = skyview_density(length(position));
            vec3 scattering = skyview_scattering(density);
            vec3 extinction = skyview_extinction(density);
            vec3 step_transmittance = exp2(-extinction * (dt * 1.44269504));

            vec3 transmittance_to_light
                = skyview_transmittance_to_light(position, light_dir);
            float shadow = skyview_earth_shadow(position, light_dir);

            vec3 phase_times_scattering
                = SKYVIEW_RAYLEIGH_COEFFICIENT * density.x * rayleigh_ph
                + SKYVIEW_MIE_ALBEDO * SKYVIEW_MIE_COEFFICIENT * density.y
                    * mie_ph;

            vec3 multiple_scattering
                = skyview_multiple_scattering(position, light_dir).rgb;

            vec3 source = shadow * transmittance_to_light
                    * phase_times_scattering
                + multiple_scattering * scattering * MULTISCATTER_STRENGTH;

            vec3 integrated_source
                = (source - source * step_transmittance)
                    / max(extinction, vec3(SKYVIEW_EXTINCTION_EPS));

            luminance += throughput * integrated_source;
            throughput *= step_transmittance;
        }
    }

#if defined(RENDER_BELOW_HORIZON) && defined(PLANET_SURFACE_PROXY)
    if (t_bottom >= 0.0 && t_bottom <= t_top) {
        vec3 ground_pos = world_position + world_direction * t_bottom;
        vec3 ground_normal = normalize(ground_pos);
        vec3 lit_pos = ground_pos + ground_normal * SKYVIEW_SURFACE_OFFSET;

        const float PLANET_ROUGHNESS = 0.62;
        const float PLANET_F0 = 0.04;

        vec3 view_vec = -world_direction;
        vec3 half_sum = view_vec + light_dir;
        float half_len_sq = dot(half_sum, half_sum);
        vec3 half_vec = half_len_sq > 1e-6
            ? half_sum * inversesqrt(half_len_sq)
            : ground_normal;
        float n_dot_l = max(dot(ground_normal, light_dir), 0.0);
        float n_dot_v = max(dot(ground_normal, view_vec), 1e-3);
        float n_dot_h = max(dot(ground_normal, half_vec), 0.0);
        float l_dot_v = dot(light_dir, view_vec);
        float l_dot_h = max(dot(light_dir, half_vec), 0.0);

        vec3 transmittance_to_light
            = skyview_transmittance_to_light(lit_pos, light_dir);
        float shadow = skyview_earth_shadow(lit_pos, light_dir);
        vec3 ms_ambient
            = skyview_multiple_scattering(lit_pos, light_dir).rgb
            * MULTISCATTER_STRENGTH;

        // Energy-conserving Hammon GGX diffuse + spherical area-light Smith-GGX
        // specular for both sun and moon.
        float diffuse_brdf = diffuse_hammon(
            PLANET_ROUGHNESS,
            PLANET_F0,
            n_dot_l,
            n_dot_v,
            n_dot_h,
            l_dot_v
        );
        float light_radius = is_sun
            ? SKYVIEW_SUN_ANGULAR_RADIUS
            : SKYVIEW_MOON_ANGULAR_RADIUS;
        float specular_brdf = skyview_planet_specular(
            n_dot_l,
            n_dot_v,
            n_dot_h,
            l_dot_h,
            PLANET_ROUGHNESS,
            PLANET_F0,
            light_radius
        );

        // Diffuse sky-dome irradiance so the planet surface receives natural
        // skylight during day, twilight, and night rather than collapsing to
        // black when direct n_dot_l is small or shadowed.
        vec3 tau_vertical
            = SKYVIEW_RAYLEIGH_COEFFICIENT * SKYVIEW_RAYLEIGH_SCALE_HEIGHT
            + SKYVIEW_MIE_ALBEDO * SKYVIEW_MIE_COEFFICIENT
                * SKYVIEW_MIE_SCALE_HEIGHT;
        vec3 sky_scatter_albedo = 1.0 - exp(-2.0 * tau_vertical);
        vec3 upper_pos
            = ground_pos + ground_normal * SKYVIEW_RAYLEIGH_SCALE_HEIGHT;
        vec3 upper_transmittance
            = skyview_transmittance_to_light(upper_pos, light_dir);
        float upper_shadow = skyview_earth_shadow(upper_pos, light_dir);
        float twilight_vis
            = smoothstep(-0.18, 0.25, dot(ground_normal, light_dir));
        vec3 sky_irradiance = sky_scatter_albedo * (
            upper_shadow * upper_transmittance * 0.5
            + vec3(0.08, 0.14, 0.26) * twilight_vis * 0.15
        );

        vec3 direct_light = shadow * transmittance_to_light;
        vec3 ground_diffuse = (
            direct_light * diffuse_brdf * n_dot_l
            + sky_irradiance * rcp_pi
            + ms_ambient
        ) * SKYVIEW_GROUND_ALBEDO;
        vec3 ground_specular = direct_light * specular_brdf;

        // Exact dielectric Fresnel with roughness attenuation at steeper angles
        // while preserving full horizon reflection as n_dot_v -> 0.
        float grazing = pow5(1.0 - n_dot_v);
        float fresnel = fresnel_dielectric(n_dot_v, PLANET_F0).x
            * mix(1.0 - 0.6 * sqr(PLANET_ROUGHNESS), 1.0, grazing);
        vec3 reflected_dir = reflect(world_direction, ground_normal);
        vec3 reflected_sky = skyview_reflected_sky(
            lit_pos,
            reflected_dir,
            light_dir,
            is_sun
        );

        vec3 ground_radiance
            = mix(ground_diffuse, reflected_sky, fresnel) + ground_specular;
        luminance += throughput * ground_radiance;
    }
#endif

    return luminance;
}

void skyview_uv_to_params(
    vec2 uv,
    float view_height,
    out float view_zenith_cos,
    out float light_view_cos
) {
    // Match Hillaire's fromSubUvsToUnit so the bake and sample use the same
    // sub-texel constrained domain.
    uv = vec2(
        from_sub_uvs_to_unit(uv.x, float(SKYVIEW_LUT_RES.x)),
        from_sub_uvs_to_unit(uv.y, float(SKYVIEW_LUT_RES.y))
    );

    float vhorizon = sqrt(
        max(
            (view_height - SKYVIEW_PLANET_RADIUS)
                * (view_height + SKYVIEW_PLANET_RADIUS),
            0.0
        )
    );
    float cos_beta = clamp(vhorizon / view_height, -1.0, 1.0);
    float beta = acos(cos_beta);
    float zenith_horizon_angle = pi - beta;

    if (uv.y < 0.5) {
        float coord = 2.0 * uv.y;
        coord = 1.0 - coord;
        coord *= coord;
        coord = 1.0 - coord;
        view_zenith_cos = cos(zenith_horizon_angle * coord);
    } else {
        float coord = uv.y * 2.0 - 1.0;
        coord *= coord;
        view_zenith_cos = cos(zenith_horizon_angle + beta * coord);
    }

    float coord = uv.x;
    coord *= coord;
    light_view_cos = -(coord * 2.0 - 1.0);
}

void main() {
    ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
    if (pixel.x >= SKYVIEW_LUT_RES.x || pixel.y >= SKYVIEW_LUT_RES.y) {
        return;
    }

    vec2 uv = (vec2(pixel) + 0.5) / vec2(SKYVIEW_LUT_RES);
#if defined(RENDER_BELOW_HORIZON)
    // Keep the bake in sync with atmosphere_view_height(), which lifts the
    // camera by Hillaire's 1 cm surface offset for either horizon option.
    float view_height = SKYVIEW_PLANET_RADIUS
        + max(eyeAltitude - SEA_LEVEL, ATMOS_SURFACE_OFFSET);
#else
    float view_height = SKYVIEW_PLANET_RADIUS
        + max(eyeAltitude - SEA_LEVEL, 0.0);
#endif

    float view_zenith_cos, light_view_cos;
    skyview_uv_to_params(uv, view_height, view_zenith_cos, light_view_cos);

    float view_zenith_sin = sqrt(
        max(1.0 - view_zenith_cos * view_zenith_cos, 0.0)
    );
    vec3 view_dir = vec3(
        view_zenith_sin * light_view_cos,
        view_zenith_cos,
        view_zenith_sin * sqrt(max(1.0 - light_view_cos * light_view_cos, 0.0))
    );

#if !defined(RENDER_BELOW_HORIZON)
    // The LUT's lower half is for downward views. Mirror them upward so that
    // half stores real sky radiance instead of a short ground-terminated ray.
    // This keeps the moon's glow circular and gives below-horizon directions
    // the same sky color at their own azimuth (no clamp, no column).
    if (view_dir.y < 0.0) {
        view_dir.y = -view_dir.y;
    }
#endif

    vec3 world_position = vec3(0.0, view_height, 0.0);

    // The LUT's light is placed in the x/y plane; the view direction's x
    // component encodes the cosine of the view/light azimuth.
    float sun_zenith_cos = clamp(sun_dir.y, -1.0, 1.0);
    vec3 sun_light_dir = vec3(
        sqrt(max(1.0 - sun_zenith_cos * sun_zenith_cos, 0.0)),
        sun_zenith_cos,
        0.0
    );

    float moon_zenith_cos = clamp(moon_dir.y, -1.0, 1.0);
    vec3 moon_light_dir = vec3(
        sqrt(max(1.0 - moon_zenith_cos * moon_zenith_cos, 0.0)),
        moon_zenith_cos,
        0.0
    );

    vec3 sun_sky = skyview_integrate(
        world_position,
        view_dir,
        sun_light_dir,
        true
    );
    vec3 moon_sky = skyview_integrate(
        world_position,
        view_dir,
        moon_light_dir,
        false
    );

    imageStore(
        atmosphere_skyview_lut_sun,
        pixel,
        vec4(max(sun_sky, vec3(0.0)), 1.0)
    );
    imageStore(
        atmosphere_skyview_lut_moon,
        pixel,
        vec4(max(moon_sky, vec3(0.0)), 1.0)
    );
}
