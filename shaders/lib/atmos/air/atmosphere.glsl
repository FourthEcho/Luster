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

#include "/lib/academy/matrices.glsl"
#include "/lib/brdf/hammon.glsl"
#include "/lib/util/color.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/phaseFunctions.glsl"
#include "/lib/atmos/air/constants.glsl"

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

const ivec2 transmittance_res = ivec2(/* mu */ 512, /* r */ 128);
const ivec2 skyview_res = ivec2(192, 108);

uniform sampler2D atmosphere_skyview_lut_sun_sampler;
uniform sampler2D atmosphere_skyview_lut_moon_sampler;
uniform sampler3D atmosphere_aerial_perspective_lut_sampler;

// Atmosphere boundaries

const float planet_radius = 6371e3; // m

const float atmosphere_inner_radius = planet_radius - 1e3; // m
const float atmosphere_outer_radius = planet_radius + 110e3; // m

const float atmosphere_inner_radius_sq
    = atmosphere_inner_radius * atmosphere_inner_radius;
const float atmosphere_outer_radius_sq
    = atmosphere_outer_radius * atmosphere_outer_radius;

// Atmosphere coefficients

// Coefficients for Rec. 709 primaries transformed to Rec. 2020
const vec3 air_rayleigh_coefficient
    = vec3(6.800000000e-06, 1.671209429e-05, 4.080133294e-05)
    * rec709_to_rec2020;
const vec3 air_mie_coefficient
    = vec3(1.666442358e-06, 1.812685127e-06, 1.958927896e-06)
    * rec709_to_rec2020;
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
#if defined(PLANET_SURFACE_PROXY) || defined(RENDER_BELOW_HORIZON)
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

#if !defined RENDER_BELOW_HORIZON && !defined PLANET_SURFACE_PROXY
    // Fold downward views into the sky half's horizon row. There is no
    // separate below-horizon field to stitch, so no seam line can appear.
    const float horizon_mu = 0.0;
    float below_horizon = smoothstep(
        0.0, 0.04, horizon_mu - view_zenith_cos
    );
    view_zenith_cos = mix(view_zenith_cos, horizon_mu, below_horizon);
#endif

    float vhorizon = sqrt(
        max(view_height * view_height - planet_radius * planet_radius, 0.0)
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

    // Blur to soften the LUT's quantization bands. 0 = off, 1 = 2-tap, 2 = 4-tap.
    vec2 texel = 1.0 / vec2(skyview_res);
#if SKYVIEW_BLUR == 0
    vec3 result = texture(lut, uv).rgb;
#elif SKYVIEW_BLUR == 1
    vec3 result = 0.5 * (
        texture(lut, uv + vec2(texel.x, 0.0)).rgb
        + texture(lut, uv - vec2(texel.x, 0.0)).rgb
    );
#else
    vec2 o = texel * 0.5;
    vec3 result = texture(lut, uv + vec2( o.x,  o.y)).rgb
                + texture(lut, uv + vec2(-o.x,  o.y)).rgb
                + texture(lut, uv + vec2( o.x, -o.y)).rgb
                + texture(lut, uv + vec2(-o.x, -o.y)).rgb;
    result *= 0.25;
#endif

    return result;
}

uniform sampler2D atmosphere_transmittance_lut_sampler;

vec2 atmosphere_transmittance_uv(float mu, float r) {
    // Horizon-aware mapping shared with the compute precomputation.
    const float H = sqrt(
        max(atmosphere_outer_radius_sq - atmosphere_inner_radius_sq, 0.0)
    );
    float rho = sqrt(max(r * r - atmosphere_inner_radius_sq, 0.0));
    float d = intersect_sphere(mu, r, atmosphere_outer_radius).y;
    float d_min = atmosphere_outer_radius - r;
    float d_max = rho + H;

    float u_mu = get_uv_from_unit_range(
        clamp((d - d_min) / max(d_max - d_min, eps), 0.0, 1.0),
        transmittance_res.x
    );
    float u_r = get_uv_from_unit_range(
        clamp(rho / max(H, eps), 0.0, 1.0),
        transmittance_res.y
    );
    return vec2(u_mu, u_r);
}

vec3 atmosphere_transmittance(float mu, float r) {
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

#ifdef PLANET_SURFACE_PROXY
vec3 planet_surface_brdf(
    vec3 N,
    vec3 V,
    vec3 L,
    vec3 albedo,
    float roughness,
    float f0
) {
    float NoL = clamp01(dot(N, L));
    if (NoL <= 0.0) {
        return vec3(0.0);
    }

    float NoV = max(dot(N, V), 1e-4);
    vec3 H = normalize_safe(V + L);
    float NoH = clamp01(dot(N, H));
    float LoV = clamp(dot(L, V), -1.0, 1.0);
    float VoH = clamp01(dot(V, H));

    float diffuse = diffuse_hammon(roughness, f0, NoL, NoV, NoH, LoV);

    float alpha = max(roughness * roughness, 1e-3);
    float alpha_sq = alpha * alpha;
    float d_denom = NoH * NoH * (alpha_sq - 1.0) + 1.0;
    float D = alpha_sq / max(pi * d_denom * d_denom, eps);

    float g2_l = NoV * sqrt(alpha_sq + (1.0 - alpha_sq) * NoL * NoL);
    float g2_v = NoL * sqrt(alpha_sq + (1.0 - alpha_sq) * NoV * NoV);
    float Vis = 0.5 / max(g2_l + g2_v, eps);

    float F = fresnel_dielectric(VoH, f0).x;
    float specular = D * Vis * F;

    return (albedo * diffuse + specular) * NoL;
}

vec3 atmosphere_planet_surface(
    vec3 ray_dir,
    vec3 sun_color,
    vec3 sun_dir,
    vec3 moon_color,
    vec3 moon_dir,
    float view_height,
    out vec3 cam_to_surface_transmittance
) {
    cam_to_surface_transmittance = vec3(1.0);

    float mu = clamp(ray_dir.y, -1.0, 1.0);
    if (mu >= 0.0) {
        return vec3(0.0);
    }

    vec2 roots = intersect_sphere(mu, view_height, planet_radius);
    if (roots.x < 0.0) {
        return vec3(0.0);
    }

    float t_surface = max(roots.x, 0.0);
    vec3 surface_pos = vec3(0.0, view_height, 0.0) + ray_dir * t_surface;
    vec3 surface_normal = normalize_safe(surface_pos);

    if (t_surface > 0.0) {
        // Direct optical-depth integration along the camera-to-surface segment
        // avoids LUT division artifacts near the horizon.
        const int steps = 4;
        float dt = t_surface / float(steps);
        vec3 optical_depth = vec3(0.0);
        vec3 cam_pos = vec3(0.0, view_height, 0.0);
        for (int i = 0; i < steps; ++i) {
            float t = dt * (float(i) + 0.5);
            float h = max(length(cam_pos + ray_dir * t) - planet_radius, 0.0);
            vec2 density = exp2(-h * (1.44269504 / vec2(8.4e3, 1.25e3)));
            optical_depth += (
                air_rayleigh_coefficient * density.x
                + air_mie_coefficient * density.y
            ) * dt;
        }
        cam_to_surface_transmittance = exp2(-optical_depth * 1.44269504);
    }

    const vec3 planet_albedo = vec3(0.22, 0.24, 0.25);
    const float planet_roughness = 0.70;
    const float planet_f0 = 0.04;

    vec3 light_origin = surface_pos + surface_normal * 10.0;
    vec3 view_vec = -ray_dir;

    vec3 sun_transmittance = atmosphere_transmittance(light_origin, sun_dir);
    vec3 direct_sun = sunlight_color * sun_transmittance * sun_color
        * planet_surface_brdf(
              surface_normal,
              view_vec,
              sun_dir,
              planet_albedo,
              planet_roughness,
              planet_f0
          );

    float moon_transmittance = dot(
        atmosphere_transmittance(light_origin, moon_dir),
        luminance_weights_rec2020
    );
    vec3 direct_moon = moon_transmittance * moon_color
        * planet_surface_brdf(
              surface_normal,
              view_vec,
              moon_dir,
              planet_albedo,
              planet_roughness,
              planet_f0
          );

    vec3 sky_zenith
        = atmosphere_skyview(
              atmosphere_skyview_lut_sun_sampler,
              surface_normal,
              sun_dir,
              planet_radius
          ) * sun_color
        + atmosphere_skyview(
              atmosphere_skyview_lut_moon_sampler,
              surface_normal,
              moon_dir,
              planet_radius
          ) * moon_color;
    vec3 ambient = sky_zenith * pi * planet_albedo;

    return (direct_sun + direct_moon) * (1.0 - 0.75 * rainStrength) + ambient;
}
#endif

vec3 atmosphere_scattering(
    vec3 ray_dir,
    vec3 sun_color,
    vec3 sun_dir,
    vec3 moon_color,
    vec3 moon_dir,
    float view_height
) {
    vec3 atmosphere
        = atmosphere_skyview(
              atmosphere_skyview_lut_sun_sampler,
              ray_dir,
              sun_dir,
              view_height
          ) * sun_color
        + atmosphere_skyview(
              atmosphere_skyview_lut_moon_sampler,
              ray_dir,
              moon_dir,
              view_height
          ) * moon_color;

#ifdef PLANET_SURFACE_PROXY
    vec3 cam_to_surface_transmittance;
    vec3 surface_radiance = atmosphere_planet_surface(
        ray_dir,
        sun_color,
        sun_dir,
        moon_color,
        moon_dir,
        view_height,
        cam_to_surface_transmittance
    );
    // Kappa scales the proxy surface radiance by 0.8 so it doesn't overpower
    // the atmospheric scattering it is composited into.
    atmosphere += surface_radiance * cam_to_surface_transmittance * 0.8;
#endif

    return atmosphere_post_processing(atmosphere);
}

mat2x3 atmosphere_aerial_perspective(vec2 screen_uv, float depth) {
#if defined AERIAL_PERSPECTIVE
    float slice = clamp(depth / AERIAL_PERSPECTIVE_MAX_DISTANCE, 0.0, 1.0);
    float w = sqrt(slice);

    // Smoothstep-remap XY texel coordinates so hardware filtering is C2-smooth
    // across froxel rows and avoids Mach banding at the horizon.
    vec2 res = vec2(float(AERIAL_PERSPECTIVE_RES));
    vec2 coord = screen_uv * res + 0.5;
    vec2 i, f = modf(coord, i);
    f = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    vec2 smooth_uv = (i + f - 0.5) / res;

    vec4 ap = texture(
        atmosphere_aerial_perspective_lut_sampler,
        vec3(smooth_uv, w)
    );

    // Fade to zero near the camera to hide the coarse first slice.
    float fade = clamp(slice * float(AERIAL_PERSPECTIVE_SLICES) * 2.0, 0.0, 1.0);
    return mat2x3(ap.rgb * fade, vec3(1.0 - ap.a * fade));
#else
    return mat2x3(vec3(0.0), vec3(1.0));
#endif
}

// Callers with the fog-volume distance along the view ray clamp the lookup
// depth to match the bake's ground/top-clamped froxels.
mat2x3 atmosphere_aerial_perspective(
    vec2 screen_uv,
    float depth,
    float volume_distance
) {
    return atmosphere_aerial_perspective(
        screen_uv,
        volume_distance < 0.0 ? depth : min(depth, volume_distance)
    );
}

#endif // INCLUDE_ATMOS_AIR_ATMOSPHERE
