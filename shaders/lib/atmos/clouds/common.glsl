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

#if !defined INCLUDE_SKY_CLOUDS_VOLUME
#define INCLUDE_SKY_CLOUDS_VOLUME

#include "/lib/atmos/clouds/core.glsl"

// ---- Noise textures (bound in shaders.properties) ---------------------------

uniform sampler2D cloud_noise_sampler; // 2D noise, .z = Perlin-Worley (noise.png)
uniform sampler3D cloud_shape_sampler; // 3D shape noise (noiseShape.dat, 128^3)
uniform sampler3D cloud_erosion_sampler; // 3D erosion noise (noiseErosion.dat, 32^3)
uniform sampler3D cloud_curl_sampler; // 3D curl noise (curl3D.dat, 64^3)
uniform sampler3D worley_swirley_sampler; // 3D swirley worley noise (worleySwirley.dat, 64^3)

#if !defined PROGRAM_PREPARE
uniform sampler2D colortex18; // baked weather map
#endif

// ---- Geometry (driven by the cumulus settings) ----------------------------

// Distance covered by the weather map on each axis
#define CLOUDMAP0_DISTANCE 10e4

const float vol_cumulus_alt = CLOUDS_CUMULUS_ALTITUDE;
const float vol_cumulus_depth = CLOUDS_CUMULUS_DEPTH;
const float vol_cumulus_max = vol_cumulus_alt + vol_cumulus_depth;
const float vol_cumulus_mid = vol_cumulus_alt + vol_cumulus_depth * 0.5;

const float vol_raymarch_min = vol_cumulus_alt;
const float vol_raymarch_max = vol_cumulus_max;
const float vol_raymarch_mid = vol_cumulus_mid;

const float vol_anvil_depth = vol_raymarch_max - vol_cumulus_alt;

// Cloud extinction coefficient (sigma_t)
const float vol_sigma = 0.1;

const float vol_cumulus_scale
    = 15e-5 * CLOUDS_CUMULUS_SIZE * (vol_cumulus_alt * rcp(800.0));

// Wind direction used by the congestus shaping
const vec3 vol_wind_dir = vec3(1.0, 0.3, 0.4);

// ---- Small helpers -----------------------------------------------------------

float vol_curve_by_center(float x) {
    x = x - 0.5;
    return clamp01((sqrt(clamp01(abs(x) * 2.0)) * 0.5) * sign(x) + 0.5);
}

float vol_estimate_energy(float ratio) {
    return ratio * rcp(1.0 - ratio);
}

// ---- Time and wind ---------------------------------------------------------

// Cloud animation time; anchored to world time and scaled by the wind
// speed setting (25 m/s reproduces the base 0.003 rate)
float vol_cloud_time() {
    return world_age * 0.003 * CLOUDS_CUMULUS_WIND_SPEED * rcp(25.0);
}

// Wind offset in noise-domain units: (t, t * 0.4) for the cloud shape and
// (t, t * 0.45) for most weather map channels
vec2 vol_wind_offset(float z_rate) {
    float time = vol_cloud_time();
    return vec2(time, time * z_rate);
}

vec3 vol_wind_offset_3d(float z_rate) {
    vec2 wind = vol_wind_offset(z_rate);
    return vec3(wind.x, 0.0, wind.y);
}

// Rotates the noise domain so the fixed (1, 0, 0.4) wind can blow from the
// direction chosen in the settings
vec2 vol_rotate_wind(vec2 xz, float wind_angle_deg) {
    float angle = wind_angle_deg * degree;
    vec2 dir = vec2(cos(angle), sin(angle));
    return vec2(dot(dir, xz), dot(vec2(-dir.y, dir.x), xz));
}

// ---- Weather map ----------------------------------------------------------------

// Filtered sample of the noise texture's .z (Perlin-Worley) channel
float vol_noise_pw_cubic(vec2 pos) {
    pos *= 256.0;
    ivec2 location = ivec2(floor(pos));

    float samples[4] = float[4](
        texelFetch(cloud_noise_sampler, location & 255, 0).z,
        texelFetch(cloud_noise_sampler, (location + ivec2(1, 0)) & 255, 0).z,
        texelFetch(cloud_noise_sampler, (location + ivec2(0, 1)) & 255, 0).z,
        texelFetch(cloud_noise_sampler, (location + ivec2(1, 1)) & 255, 0).z
    );

    vec2 weights = cubic_smooth(fract(pos));

    return mix(
        mix(samples[0], samples[1], weights.x),
        mix(samples[2], samples[3], weights.x),
        weights.y
    );
}

// Cumulus coverage channel; Position is camera-relative, in cloud-space metres
float vol_cloudmap_layer0(vec2 position) {
    vec2 wind = vol_wind_offset(0.4);

    position += cameraPosition.xz * CLOUDS_SCALE;
    position = vol_rotate_wind(position, CLOUDS_CUMULUS_WIND_ANGLE);
    position = position * vol_cumulus_scale + wind;

    float local_coverage = vol_noise_pw_cubic(
        position * 0.046 + wind * 0.03 + vec2(0.13, 0.34)
    );
    local_coverage = linear_step(
        0.35,
        0.66,
        local_coverage - clouds_params.vol_wetness * 0.15
    );

    float weather_drive = 1.0
        - sqr(clouds_params.vol_weather.x * clouds_params.vol_weather.y);

    return sqr(local_coverage) * weather_drive;
}

// Altocumulus coverage channel
float vol_cloudmap_layer1(vec2 position, float lower_layer) {
    vec2 wind = vol_wind_offset(0.45);

    position += cameraPosition.xz * CLOUDS_SCALE;
    position = vol_rotate_wind(position, CLOUDS_ALTOCUMULUS_WIND_ANGLE);
    position = position * (vol_cumulus_scale * rcp(10.0)) + wind;

    lower_layer *= 1.0
        - max0(
              clouds_params.vol_weather.z - 0.5
              + (1.0 - clouds_params.vol_weather.y) * 0.5
        );

    float local_coverage = vol_noise_pw_cubic(
        position * 0.035 + wind * 0.02 + vec2(-0.03, 0.09)
    );
    local_coverage = mix(
        local_coverage,
        vol_noise_pw_cubic(position * 0.06 + wind * 0.01 + vec2(0.33, 0.84)),
        0.4
    );
    local_coverage = linear_step(
        0.35,
        0.65,
        local_coverage + (0.5 - lower_layer) * 0.1
            - clouds_params.vol_wetness * 0.1
    );

    float weather_drive = 1.0
        - sqr(clouds_params.vol_weather.x * (1.0 - clouds_params.vol_weather.y));

    return local_coverage * weather_drive;
}

// Cumulus congestus / anvil channel
float vol_cloudmap_anvil(vec2 position) {
    float distance_factor
        = 1.0 - smoothstep(1e3, 6e3, length(position));

    vec2 wind = vol_wind_offset(0.45);

    position += cameraPosition.xz * CLOUDS_SCALE;
    position = vol_rotate_wind(position, CLOUDS_CUMULUS_WIND_ANGLE);
    position = position * vol_cumulus_scale + wind;

    float local_coverage = vol_noise_pw_cubic(
        position * 0.035 + wind * 0.05 + vec2(0.71, 0.34)
    );
    local_coverage = mix(
        local_coverage,
        vol_noise_pw_cubic(position * 0.1 + wind * 0.002 + vec2(0.17, 0.64)),
        0.35
    );
    local_coverage = linear_step(
                           0.3,
                           0.6,
                           local_coverage - distance_factor * 0.1
                       )
        * clouds_params.vol_wetness
        * (1.0 - clouds_params.vol_sandstorm);

    return local_coverage;
}

// Cauliflower channel
float vol_cloudmap_cauliflower(vec2 position) {
    float distance_factor = 1.0
        - smoothstep(
              5e2,
              2e4 * (1.0 - clouds_params.vol_wetness * 0.5),
              length(position)
        );

    vec2 wind = vol_wind_offset(0.45);

    position += cameraPosition.xz * CLOUDS_SCALE;
    position = vol_rotate_wind(position, CLOUDS_CUMULUS_WIND_ANGLE);
    position = position * vol_cumulus_scale + wind;

    float local_coverage = vol_noise_pw_cubic(
        position * 0.05 + wind * 0.07 + vec2(0.71, 0.34)
    );
    local_coverage *= mix(
        1.0,
        vol_noise_pw_cubic(position * 0.01 + wind * 0.005 + vec2(0.17, 0.64)),
        0.8
    );
    local_coverage = linear_step(
        0.58,
        0.63,
        sqrt(local_coverage) - sqr(distance_factor) * 0.1
            + clouds_params.vol_wetness * 0.15
    );

    return cubic_smooth(sqrt(local_coverage))
        * cubic_smooth(clamp01(clouds_params.vol_weather.z * -2.0 + 1.0));
}

// Computes all four weather channels for a camera-relative cloud-space
// position (the weather map render pass)
vec4 vol_weather_at(vec2 position) {
    vec4 weather = vec4(0.0);

    weather.x = vol_cloudmap_layer0(position);
    weather.y = vol_cloudmap_layer1(position, weather.x);
    weather.z = vol_cloudmap_anvil(position);
    weather.w = vol_cloudmap_cauliflower(position);

    weather.y *= clamp01(1.0 - weather.w);

    return weather;
}

// Renders the weather map for world0/prepare (fragment uv in [0, 1])
vec4 render_vol_weathermap(vec2 uv) {
    vec2 position = uv * 2.0 - 1.0;
    position *= CLOUDMAP0_DISTANCE;

    return vol_weather_at(position);
}

#if !defined PROGRAM_PREPARE
vec4 vol_read_weathermap(vec2 position) {
    position *= rcp(CLOUDMAP0_DISTANCE);
    position = position * 0.5 + 0.5;
    position = clamp01(position);

    return texture(colortex18, position);
}
#endif

// ---- Cloud shape -----------------------------------------------------------------

// Erosion profiles
vec4 vol_erosion_layer0(float elevation) {
    float erode_low = 1.0 - smoothstep(0.0, 0.22, elevation);
    float erode_high = smoothstep(0.19, 1.0, elevation);
    float fade_low = smoothstep(0.0, 0.2, elevation);
    float fade_high = 1.0 - smoothstep(0.6, 1.0, elevation);

    return vec4(erode_low * 0.26, erode_high * 0.65, fade_low, fade_high);
}

vec4 vol_erosion_anvil(float elevation) {
    float erode_low = 1.0 - smoothstep(0.0, 0.13, elevation);
    float erode_high = smoothstep(0.85, 1.0, elevation);
    float fade_low = smoothstep(0.0, 0.1, elevation);
    float fade_high = 1.0 - smoothstep(0.94, 1.0, elevation);

    float anvil_erosion = abs(elevation - 0.6) / (elevation > 0.6 ? 0.4 : 0.6);

    float erode_mid = 1.0
        - linear_step(0.0, elevation > 0.6 ? 0.97 : 0.8, anvil_erosion);
    if (elevation < 0.6) {
        erode_mid = 1.0 - sqr(1.0 - erode_mid);
    } else {
        erode_mid = 1.0 - cube(1.0 - erode_mid);
    }

    return vec4(
        erode_low * 0.26,
        erode_high * 0.66 + erode_mid * 0.7,
        fade_low,
        fade_high
    );
}

vec4 vol_erosion_cauliflower(float elevation) {
    float erode_low = 1.0 - smoothstep(0.0, 0.1, elevation);
    float erode_high = mix(
        smoothstep(0.2, 1.0, elevation),
        smoothstep(0.7, 1.0, elevation),
        0.5
    );
    float fade_low = smoothstep(0.0, 0.04, elevation);
    float fade_high = 1.0 - smoothstep(0.6, 1.0, elevation);

    float erode_mid = smoothstep(0.07, 0.25, elevation);

    return vec4(
        erode_low * 0.18,
        erode_high * 0.85 + sqrt(erode_mid) * 0.35,
        fade_low,
        fade_high
    );
}

// Layer parameters: x = single-scattering albedo, y = multiple-scattering
// extinction scale (GetLayerParams)
vec2 vol_layer_params(float elevation, vec2 type_parameters) {
    return mix(
        mix(vec2(0.83, 20.0), vec2(0.80, 33.0), type_parameters.x),
        vec2(0.85, 12.0),
        type_parameters.y
    );
}

vec3 vol_cloud_pos(vec3 pos) {
    float altitude = pos.y - planet_radius;

    vec2 xz = pos.xz + cameraPosition.xz * CLOUDS_SCALE;
    xz = vol_rotate_wind(xz, CLOUDS_CUMULUS_WIND_ANGLE);

    float scale = vol_cumulus_scale;

    vec3 vol_pos = vec3(xz.x * scale, altitude * scale, xz.y * scale);
    vol_pos += vol_wind_offset_3d(0.4);

    return vol_pos;
}

// 2D noise sample (bilinear on the packed 2D noise texture); .z is
// the Perlin-Worley channel and .x a plain value-noise channel
vec3 vol_noise2d(vec2 pos) {
    return texture(cloud_noise_sampler, pos).xyz;
}

vec3 vol_curl3d(vec3 pos) {
    return texture(cloud_curl_sampler, fract(pos)).xyz * 2.0 - 1.0;
}

float vol_erosion3d(vec3 pos) {
    return texture(cloud_erosion_sampler, fract(pos)).x;
}

float vol_shape3d(vec3 pos) {
    return texture(cloud_shape_sampler, fract(pos)).x;
}

// The cloud density. pos is a Luster cloud-space position; type_parameters
// returns (0, max(cauliflower, anvil)) for the phase function.
float vol_cloud_shape(vec3 pos, out vec2 type_parameters) {
    float altitude = pos.y - planet_radius;

    vec2 weathermap_uv = pos.xz;

    pos = vol_cloud_pos(pos);

#if defined PROGRAM_PREPARE
    // The weather map is being rendered by this pass, so it cannot be sampled;
    // evaluate it inline instead
    vec4 weathermap = vol_weather_at(weathermap_uv);
#else
    vec4 weathermap = vol_read_weathermap(weathermap_uv);
#endif

    type_parameters = vec2(0);

    // vol_anvil_depth is vol_cumulus_depth, so both elevations share a value.
    float base_alt = clamp01((altitude - vol_cumulus_alt) * rcp(vol_cumulus_depth));
    float alt_remapped = base_alt;
    float anvil_elevation = base_alt;

    if (altitude < vol_cumulus_max) {
        float alpha_mix = mix(
            vol_curve_by_center(clouds_params.vol_weather.z),
            cubic_smooth(weathermap.x),
            clamp01(abs(clouds_params.vol_weather.z * 2.0 - 1.0))
        );
        vec2 hardness_params = mix(vec2(1.0, 0.0), vec2(1.4, 0.3), clamp01(alpha_mix));
        alt_remapped = alt_remapped * hardness_params.x - hardness_params.y;
    }

    vec4 coverage_erosion = vol_erosion_layer0(alt_remapped);

    float cauliflower_alpha = weathermap.w;
    coverage_erosion = mix(
        coverage_erosion,
        vol_erosion_cauliflower(anvil_elevation),
        sqrt(smoothstep(0.0, 0.5, cauliflower_alpha))
    );

    coverage_erosion = mix(coverage_erosion, vol_erosion_anvil(anvil_elevation), weathermap.z);

    alt_remapped = mix(alt_remapped, clamp01(anvil_elevation * 2.2), smoothstep(0.0, 0.25, cauliflower_alpha));

    alt_remapped = mix(alt_remapped, base_alt, weathermap.z);

    float local_coverage = mix(0.47, 0.66, weathermap.x);
    local_coverage = mix(local_coverage, 0.1, sqrt(cauliflower_alpha));
    local_coverage *= mix(1.0, 1.2, smoothstep(1.2, 1.8, (1.0 - clouds_params.vol_weather.x) + clouds_params.vol_weather.y));
    local_coverage = mix(local_coverage, mix(0.3, 0.65 * (1.0 - sqr(anvil_elevation) * 0.7), weathermap.z), weathermap.z);

    float dynamic_bias = mix(-0.1 * clouds_params.vol_wetness, 0.1, sqrt(weathermap.z));

    float coverage_bias = local_coverage + CLOUDS_CUMULUS_COVERAGE_BIAS + dynamic_bias - (weathermap.z * 0.2 * anvil_elevation);

    float coverage = vol_noise2d(pos.xz * 0.24).z;
    coverage = mix(coverage, sqrt(weathermap.z), weathermap.z * (0.8 + anvil_elevation * 0.2));
    coverage = max0(coverage - coverage_bias) * rcp(1.0 - clamp01(coverage_bias) * 0.999);

    coverage = (coverage * coverage_erosion.z * coverage_erosion.w) - coverage_erosion.x - coverage_erosion.y;

    coverage = clamp01(coverage * 1.05 * COVERAGE);

    if (coverage <= 1e-8) return 0.0;

    float wf1 = smoothstep(0.0, 0.33, alt_remapped);
    float wfade = 1.0 - wf1 * 0.93 * mix(1.0, 0.9, cauliflower_alpha);

    float dfade = 0.001 + smoothstep(0.0, 0.2, alt_remapped) * 0.1;
    dfade += smoothstep(0.1, 0.45, alt_remapped) * 0.4;
    dfade += smoothstep(0.2, 0.60, alt_remapped) * 0.8;
    dfade += smoothstep(0.3, 0.85, alt_remapped) * 0.9;
    dfade /= 0.001 + 0.1 + 0.4 + 0.8 + 0.9;

    dfade *= mix(1.0, sqrt(1.0 - cubic_smooth(anvil_elevation)), weathermap.z);

    float shape = coverage;

    float hardness = sqrt(smoothstep(0.26, 0.64, alt_remapped));

    float detail_scale = max0(1.0 - cauliflower_alpha * 0.85);

    vec3 curl = vol_curl3d(pos * tau) * (2.0 - cauliflower_alpha * 0.5);
    pos += vol_wind_offset_3d(0.4) * 0.3;

    vec3 pos_curl = pos + (curl * 0.15 * wfade);

    shape -= (1.0 - vol_shape3d(pos * 3.0 + shape * vol_wind_dir * 0.2 * cauliflower_alpha))
        * mix(0.66, 0.45, cauliflower_alpha);

    pos_curl += shape * vol_wind_dir * 0.1;

    if (shape <= 0.0) return 0.0;

    shape -= (1.0 - vol_erosion3d(pos_curl * 20.0)) * 0.17 * detail_scale * (1.0 - wf1 * 0.21);

    shape -= (1.0 - vol_erosion3d((pos + curl * 0.05) * 6.0)) * 0.1 * sqr(1.0 - hardness) * detail_scale;

    shape = clamp01(shape);
    shape = clamp01(1.0 - 2.0 * shape);
    shape = 1.0 - cube(shape);

    float density_mult = clouds_params.vol_density;
    density_mult = mix(density_mult, 1.0, sqrt(weathermap.z));

    type_parameters = vec2(0.0, max(cauliflower_alpha, weathermap.z));

    return max(shape * dfade * density_mult, 0.0);
}

float vol_light_optical_depth(
    vec3 ray_origin,
    vec3 ray_dir,
    float noise,
    const uint steps
) {
    const float basestep = 22.2;
    const float exponent = 2.0;

    float stepsize = basestep;
    float prev_step = stepsize;

    float od = 0.0;

    vec3 pos = ray_origin;

    pos += ray_dir * noise * stepsize;

    vec2 type_params;

    for (uint i = 0u; i < steps; ++i, pos += ray_dir * stepsize) {
        pos += ray_dir * noise * (stepsize - prev_step);

        if (pos.y - planet_radius > vol_raymarch_max
            || pos.y - planet_radius < vol_raymarch_min) {
            continue;
        }

        prev_step = stepsize;
        stepsize *= exponent;

        float density = vol_cloud_shape(pos, type_params);
        if (density <= 0.0) continue;

        od += density * prev_step;
    }

    return od;
}

// Optical depth towards the sky, marching straight up with a dither offset
float vol_sky_optical_depth(
    vec3 ray_origin,
    float noise,
    const uint steps
) {
    const vec3 dir = vec3(0.0, 1.0, 0.0);

    float stepsize = vol_cumulus_depth / float(steps);
    stepsize *= 1.0
        - linear_step(
              vol_raymarch_min,
              vol_raymarch_max,
              ray_origin.y - planet_radius
          )
            * 0.9;

    vec3 pos = ray_origin + dir * stepsize * noise;

    float od = 0.0;

    vec2 type_params;

    for (uint i = 0u; i < steps; ++i, pos += dir * stepsize) {
        if (pos.y - planet_radius > vol_raymarch_max
            || pos.y - planet_radius < vol_raymarch_min) {
            continue;
        }

        float density = vol_cloud_shape(pos, type_params);
        if (density <= 0.0) continue;

        od += density * stepsize;
    }

    return od;
}

// ---- Phase functions ------------------------------------------------------------

float vol_mie_hg(float cos_theta, float g) {
    float mie = 1.0 + sqr(g) - 2.0 * g * cos_theta;
    mie = (1.0 - sqr(g)) / ((4.0 * pi) * mie * (mie * 0.5 + 0.5));
    return mie;
}

float vol_mie_cs(float cos_theta, float g) {
    float gg = sqr(g);
    float p1 = 3.0 * (1.0 - gg) * rcp(pi * (2.0 + gg));
    float p2 = (1.0 + sqr(cos_theta))
        * rcp(pow1d5(1.0 + gg - 2.0 * g * cos_theta));
    float phase = p1 * p2;
    phase /= 8.0;
    return max(phase, 0.0);
}

float vol_klein_nishina_e(float cos_theta, float e) {
    return e * rcp(tau * (e * (1.0 - cos_theta) + 1.0) * log(2.0 * e + 1.0));
}

// First scattering event, boosted silver lining included
float vol_phase_first(float cos_theta, vec2 asymmetry) {
    float x = vol_klein_nishina_e(cos_theta, asymmetry.x);
    float y = vol_mie_cs(cos_theta, -asymmetry.y) * clouds_params.vol_silver_lining;

    return 0.8 * x + 0.2 * y;
}

// Multiple scattering phase
float vol_phase_multi(float cos_theta, vec3 asymmetry) {
    float x = vol_mie_hg(cos_theta, asymmetry.x);
    float y = vol_mie_hg(cos_theta, -asymmetry.y) * clouds_params.vol_silver_lining;
    float z = vol_mie_cs(cos_theta, asymmetry.z);

    return 0.7 * x + 0.2 * y + 0.1 * z;
}

// Multiple scattering phase for the sky lobe
float vol_phase_sky(float cos_theta, vec3 asymmetry) {
    float x = vol_mie_hg(cos_theta, asymmetry.x);
    float y = vol_mie_hg(cos_theta, -asymmetry.y) * clouds_params.vol_silver_lining;

    return 0.75 * x + 0.25 * y;
}

// ---- Per-sample lighting (8-octave multiscatter) ---------------------------

// Returns the raw scattering weights: x = direct light, y = skylight,
// z = bounced light. The caller applies the light colors.
vec3 vol_cloud_scattering(
    float density,
    float light_optical_depth,
    float sky_optical_depth,
    float bounce_optical_depth,
    float step_length,
    float step_transmittance,
    float cos_theta,
    float v_dot_up,
    vec2 type_parameters
) {
    vec2 layer_params = vol_layer_params(0.0, type_parameters);

    float albedo = layer_params.x;

    const mat2x3 phase_asymmetry = mat2x3(
        vec3(0.5, 0.35, 0.9),
        vec3(0.5, 0.35, 0.9)
    );

    float first_event_phase
        = vol_phase_first(cos_theta, vec2(2800.0, 0.35));

    vec3 step_scatter = vec3(0.0);

    float p = 1.0;
    for (uint j = 0u; j < 8u; ++j) {
        float td = vol_sigma * p;

        float avg_transmittance = exp(-layer_params.y * density * p);
        float energy_estimate
            = 1.0 + vol_estimate_energy(albedo * (1.0 - avg_transmittance));

        vec3 scattering = rcp(
            vec3(1.0)
            + vec3(
                light_optical_depth,
                sky_optical_depth,
                bounce_optical_depth
            ) * td
        ) * energy_estimate;
        vec3 asymmetry = pow(
            phase_asymmetry[0],
            vec3(1.0 + (light_optical_depth + density * step_length) * td)
        );
        vec3 asymmetry_sky = pow(
            phase_asymmetry[1],
            vec3(1.0 + (sky_optical_depth + density * step_length) * td)
        );

        step_scatter += scattering
            * vec3(
                j == 0u ? first_event_phase
                        : vol_phase_multi(cos_theta, asymmetry),
                vol_phase_sky(v_dot_up, asymmetry_sky),
                vol_phase_sky(-v_dot_up, asymmetry)
            )
            * p;

        p *= 0.5;
    }

    return step_scatter * (albedo * (1.0 - step_transmittance));
}

CloudsResult vol_draw_volume_clouds(
    float shell_inner_radius,
    float shell_outer_radius,
    vec2 layer_coverage,
    uint primary_steps_horizon,
    uint primary_steps_zenith,
    uint lighting_steps,
    uint ambient_steps,
    vec3 air_viewer_pos,
    vec3 ray_dir,
    vec3 clear_sky,
    float distance_to_terrain,
    float dither
) {
    const float max_ray_length = 2e4;
    const float min_transmittance = 0.075;
    const vec3 sky_dir = vec3(0.0, 1.0, 0.0);

    // Early exit if coverage is 0
    if (layer_coverage.y < eps) {
        return clouds_not_hit;
    }

    uint primary_steps = 0u; // computed after the ray length is known

    float r = length(air_viewer_pos);

    vec2 dists = intersect_spherical_shell(
        air_viewer_pos,
        ray_dir,
        shell_inner_radius,
        shell_outer_radius
    );
    bool planet_intersected
        = intersect_sphere(
              air_viewer_pos,
              ray_dir,
              min(r - 10.0, planet_radius)
          )
              .y
        >= 0.0;
    bool terrain_intersected = distance_to_terrain >= 0.0
        && r < shell_inner_radius && distance_to_terrain < dists.x;

    if (
        dists.y < 0.0 // volume not intersected
        || planet_intersected
            && r < shell_inner_radius // planet blocking clouds
        || terrain_intersected // terrain blocking clouds
    ) {
        return clouds_not_hit;
    }

    float ray_length
        = (distance_to_terrain >= 0.0) ? distance_to_terrain : dists.y;
    ray_length = clamp(ray_length - dists.x, 0.0, max_ray_length);

    float base_steps = mix(
        float(primary_steps_horizon),
        float(primary_steps_zenith),
        abs(ray_dir.y)
    );
    float base_step_length
        = vol_cumulus_depth * rcp(float(primary_steps_horizon));
    float step_coeff
        = 0.45 + clamp(
              ray_length * rcp(base_steps) * rcp(base_step_length) - 1.1,
              0.0,
              5.0
          ) * 0.5;
    primary_steps = max(uint(base_steps * step_coeff), 1u);

    float step_length = ray_length * rcp(float(primary_steps));

    vec3 ray_step = ray_dir * step_length;
    vec3 ray_origin
        = air_viewer_pos + ray_dir * (dists.x + step_length * dither);

    vec3 scattering = vec3(0.0);
    float ambient_scattering = 0.0; // skylight part, for lightning flashes
    float transmittance = 1.0;

    float distance_sum = 0.0;
    float distance_weight_sum = 0.0;

    // ------------------
    //   Lighting Setup
    // ------------------

    bool moonlit = sun_dir.y < 0.0;
    vec3 light_dir = moonlit ? moon_dir : sun_dir;
    float cos_theta = dot(ray_dir, light_dir);
    float v_dot_up = ray_dir.y;

    // Sunlight gradient: the light color is pre-evaluated at four fixed
    // altitudes and mixed per sample by elevation
    vec4 altitude_steps = vec4(
        mix(vec3(vol_raymarch_min), vec3(vol_raymarch_max), vec3(0.05, 0.5, 0.95)),
        7000.0
    ) + vec4(planet_radius);

    vec3 gradient_0 = atmosphere_post_processing(
        sunlight_color * atmosphere_transmittance(vec3(0.0, altitude_steps.x, 0.0), light_dir)
        * (moonlit ? moon_color : sun_color)
    );
    vec3 gradient_1 = atmosphere_post_processing(
        sunlight_color * atmosphere_transmittance(vec3(0.0, altitude_steps.y, 0.0), light_dir)
        * (moonlit ? moon_color : sun_color)
    );
    vec3 gradient_2 = atmosphere_post_processing(
        sunlight_color * atmosphere_transmittance(vec3(0.0, altitude_steps.z, 0.0), light_dir)
        * (moonlit ? moon_color : sun_color)
    );
    vec3 gradient_3 = atmosphere_post_processing(
        sunlight_color * atmosphere_transmittance(vec3(0.0, altitude_steps.w, 0.0), light_dir)
        * (moonlit ? moon_color : sun_color)
    );

    const float vol_sun_scale = 1.0;
    const float vol_sky_scale = 0.75;

    // Ground bounce: vec3(0.6, 1.0, 0.8) * sunlight / (14 pi sqrt2)
    // * max(light_dir.y), with the sunlight taken at the cloud base
    vec3 bounce_light = vec3(0.6, 1.0, 0.8)
        * (gradient_0 * rcp(pi * 14.0 * 1.41421356))
        * max0(light_dir.y)
        * vol_sun_scale;

    // The skylight input is sky radiance; sky_color is radiance * tau * 1.13
    const float vol_sky_scale_radiance = vol_sky_scale * pi * rcp(tau * 1.13);

    // --------------------
    //   Raymarching Loop
    // --------------------

    vec2 type_parameters;

    for (uint i = 0u; i < primary_steps; ++i) {
        if (transmittance < min_transmittance) {
            break;
        }

        vec3 ray_pos = ray_origin + ray_step * float(i);

        float density = vol_cloud_shape(ray_pos, type_parameters);

        if (density < eps) {
            continue;
        }

        // Fade away in the distance to hide the max ray length cutoff
        float distance_to_sample = step_length * float(i);
        density
            *= 1.0 - smoothstep(0.95, 1.0, distance_to_sample * rcp(max_ray_length));

        float step_optical_depth = density * vol_sigma * step_length;
        float step_transmittance = exp2(-step_optical_depth * 1.44269504);

#if defined PROGRAM_DEFERRED0
        const vec2 hash = vec2(0.5);
#else
        vec2 hash = hash2(fract(ray_pos.xz * 0.001)); // used to dither the light rays
#endif

        float light_optical_depth = vol_light_optical_depth(
            ray_pos,
            light_dir,
            hash.x,
            lighting_steps
        );
        float sky_optical_depth = vol_sky_optical_depth(
            ray_pos,
            hash.y,
            ambient_steps
        );
        // Guess of the optical depth towards the ground
        float bounce_optical_depth
            = cube(linear_step(
                  vol_raymarch_min,
                  vol_raymarch_min + vol_cumulus_depth * 0.3,
                  ray_pos.y - planet_radius
              ))
            * max0(ray_pos.y - planet_radius - vol_raymarch_min);

        vec3 step_scatter = vol_cloud_scattering(
            density,
            light_optical_depth,
            sky_optical_depth,
            bounce_optical_depth,
            step_length,
            step_transmittance,
            cos_theta,
            v_dot_up,
            type_parameters
        );

        // Sunlight color for this sample from the elevation gradient
        // (ReadSunlightGradient)
        float elevation = (ray_pos.y - planet_radius)
            * (1.0
               + (light_dir.y / max(1e-8, abs(ray_dir.y))) * cos_theta
                   * (1.0 - max0(light_dir.y)));
        vec3 sunlight = mix(
            gradient_0,
            gradient_1,
            linear_step(vol_raymarch_min, vol_raymarch_mid, elevation)
        );
        sunlight = mix(
            sunlight,
            gradient_2,
            linear_step(vol_raymarch_mid, vol_raymarch_max, elevation)
        );
        sunlight = mix(
            sunlight,
            gradient_3,
            linear_step(vol_raymarch_max, 12000.0, elevation)
        );

        scattering += (sunlight * (vol_sun_scale * step_scatter.x)
                       + sky_color * (vol_sky_scale_radiance * step_scatter.y)
                       + bounce_light * step_scatter.z)
            * transmittance;
        ambient_scattering
            += (sky_color.y * vol_sky_scale_radiance) * step_scatter.y
            * transmittance;

        transmittance *= step_transmittance;

        // Update distance to cloud
        distance_sum += distance_to_sample * density;
        distance_weight_sum += density;
    }

    // Remap the transmittance so that min_transmittance is 0
    float clouds_transmittance
        = linear_step(min_transmittance, 1.0, transmittance);

    vec3 clouds_scattering = scattering;

    // Nudge the cumulus scattering toward neutral so the cloud base reads a
    // little whiter instead of grey or warm.
    clouds_scattering = mix(
        clouds_scattering,
        vec3(dot(clouds_scattering, luminance_weights_rec2020)),
        0.12
    );

    clouds_scattering = clouds_aerial_perspective(
        clouds_scattering,
        clouds_transmittance,
        air_viewer_pos,
        ray_origin,
        ray_dir,
        clear_sky
    );

    float apparent_distance = (distance_weight_sum == 0.0)
        ? 1e6
        : (distance_sum / distance_weight_sum)
            + distance(air_viewer_pos, ray_origin);

    return CloudsResult(
        vec4(clouds_scattering, ambient_scattering),
        clouds_transmittance,
        apparent_distance
    );
}

#endif // INCLUDE_SKY_CLOUDS_VOLUME
#if !defined INCLUDE_SKY_CLOUDS_ALTOCUMULUS
#define INCLUDE_SKY_CLOUDS_ALTOCUMULUS

// 2nd layer: volumetric altocumulus clouds


// altitude_fraction := 0 at the bottom of the cloud layer and 1 at the top
float clouds_altocumulus_altitude_shaping(
    float density,
    float altitude_fraction
) {
    // Carve egg shape
    density -= smoothstep(0.2, 1.0, altitude_fraction) * 0.6;

    // Reduce density at the bottom of the cloud
    density *= smoothstep(0.0, 0.2, altitude_fraction);

    return density;
}

float clouds_altocumulus_density(vec3 pos) {
    const float wind_angle = CLOUDS_ALTOCUMULUS_WIND_ANGLE * degree;
    const vec2 wind_velocity = CLOUDS_ALTOCUMULUS_WIND_SPEED
        * vec2(cos(wind_angle), sin(wind_angle));

    float r = length(pos);
    if (r < clouds_altocumulus_radius || r > clouds_altocumulus_top_radius) {
        return 0.0;
    }

    float dynamic_thickness
        = mix(0.5, 1.0, smoothstep(0.4, 0.6, clouds_params.l1_coverage.y));
    float altitude_fraction = 0.8 * (r - clouds_altocumulus_radius)
        * rcp(clouds_altocumulus_thickness * dynamic_thickness);

    pos.xz += cameraPosition.xz * CLOUDS_SCALE + wind_velocity * world_age;

    vec4 noise = vec4(
        // 2D noise for base shape and coverage
        texture(noisetex, (0.000005 / CLOUDS_ALTOCUMULUS_SIZE) * pos.xz + 0.01)
            .x, // cloud coverage
        texture(noisetex, (0.000047 / CLOUDS_ALTOCUMULUS_SIZE) * pos.xz + 0.3)
            .wx, // cloud shape
        texture(noisetex, (0.0001 / CLOUDS_ALTOCUMULUS_SIZE) * pos.xz + 0.6)
            .w // cloud detail
    );

    // altocumulus
    float density_ac = mix(
        clouds_params.l1_coverage.x,
        clouds_params.l1_coverage.y,
        dampen(noise.x)
    );
    density_ac = linear_step(sqr(1.0 - density_ac), 1.0, noise.y);
    density_ac -= 1.9 * sqr(1.0 - noise.w) * dampen(clamp01(1.0 - density_ac));
    density_ac
        = clouds_altocumulus_altitude_shaping(density_ac, altitude_fraction);

    // altostratus

    float density_as = cubic_smooth(linear_step(
        0.9 - clouds_params.l1_coverage.x,
        1.0,
        2.0 * noise.x * clouds_params.l1_coverage.y
    ));
    density_as
        = 0.5 * density_as + 1.0 * density_as * linear_step(0.3, 0.6, noise.y);
    density_as = 0.5 * density_as + density_as * linear_step(0.3, 0.7, noise.z);
    density_as = density_as / (density_as + 1.0);
    density_as *= dampen(
        clamp01(2.0 * altitude_fraction)
        * linear_step(0.0, 0.1, altitude_fraction)
        * linear_step(0.0, 0.6, 1.0 - altitude_fraction)
    );
    density_as = clamp01(density_as);

    float density
        = mix(density_ac, density_as, clouds_params.l1_cumulus_stratus_blend);

    if (density < eps) {
        return 0.0;
    }

#ifndef PROGRAM_PREPARE
    vec3 wind = vec3(wind_velocity * world_age, 0.0).xzy;

    // 3D worley noise for detail
    float worley
        = texture(worley_swirley_sampler, (pos + 0.2 * wind) * 0.003).x;
#else
    const float worley = 0.5;
#endif

    density -= (0.2 * CLOUDS_ALTOCUMULUS_DETAIL_STRENGTH) * sqr(worley)
        * dampen(clamp01(1.0 - density))
        * (1.0 - 0.85 * clouds_params.l1_cumulus_stratus_blend);

    // Adjust density so that the clouds are wispy at the bottom and hard at the
    // top
    vec2 edge_sharpening = mix(
        vec2(3.0, 14.0),
        vec2(2.0, 7.0),
        clouds_params.l1_cumulus_stratus_blend
    );
    density = max0(density);
    density = lift(
        density,
        mix(edge_sharpening.x, edge_sharpening.y, altitude_fraction)
    );
    density *= 0.1 + 0.9 * smoothstep(0.2, 0.7, altitude_fraction);

    return density;
}

float clouds_altocumulus_optical_depth(
    vec3 ray_origin,
    vec3 ray_dir,
    float dither,
    const uint step_count
) {
    const float step_growth = 2.0;

    float step_length = (0.25 + 0.25 * (time_sunrise + time_sunset))
        * clouds_altocumulus_thickness / float(step_count); // m

    vec3 ray_pos = ray_origin;
    vec4 ray_step = vec4(ray_dir, 1.0) * step_length;

    float optical_depth = 0.0;

    for (uint i = 0u; i < step_count; ++i, ray_pos += ray_step.xyz) {
        ray_step *= step_growth;
        optical_depth
            += clouds_altocumulus_density(ray_pos + ray_step.xyz * dither)
            * ray_step.w;
    }

    return optical_depth;
}

vec2 clouds_altocumulus_scattering(
    float density,
    float light_optical_depth,
    float sky_optical_depth,
    float ground_optical_depth,
    float extinction_coeff,
    float scattering_coeff,
    float step_transmittance,
    float cos_theta,
    float bounced_light
) {
    vec2 scattering = vec2(0.0);

    float scatter_amount = scattering_coeff;
    float extinct_amount = extinction_coeff;

    float scattering_integral_times_density
        = (1.0 - step_transmittance) / extinction_coeff;

    float powder_effect = clouds_powder_effect(
        density * (1.5 + 3.5 * clouds_params.l1_cumulus_stratus_blend),
        cos_theta
    );

    float phase = clouds_phase_single(cos_theta);
    vec3 phase_g = pow(vec3(0.6, 0.9, 0.3), vec3(1.0 + light_optical_depth));

    for (uint i = 0u; i < 8u; ++i) {
        scattering.x += scatter_amount
            * exp(-extinct_amount * light_optical_depth) * phase;
        scattering.x += scatter_amount
            * exp(-extinct_amount * ground_optical_depth) * isotropic_phase
            * bounced_light;
        scattering.y += scatter_amount
            * exp(-extinct_amount * sky_optical_depth) * isotropic_phase;

        scatter_amount *= 0.5
            * mix(lift(clamp01(scattering_coeff / 0.05), 0.33),
                  1.0,
                  cos_theta * 0.5 + 0.5)
            * powder_effect;
        extinct_amount *= 0.45;
        phase_g *= 0.7;

        powder_effect = mix(powder_effect, sqrt(powder_effect), 0.5);

        phase = clouds_phase_multi(cos_theta, phase_g);
    }

    return scattering * scattering_integral_times_density;
}

CloudsResult draw_altocumulus_clouds(
    vec3 air_viewer_pos,
    vec3 ray_dir,
    vec3 clear_sky,
    float distance_to_terrain,
    float dither
) {
    // ---------------------
    //   Raymarching Setup
    // ---------------------

#if defined PROGRAM_DEFERRED0
    const uint primary_steps_horizon = CLOUDS_ALTOCUMULUS_PRIMARY_STEPS_H / 2;
    const uint primary_steps_zenith = CLOUDS_ALTOCUMULUS_PRIMARY_STEPS_Z / 2;
#else
    const uint primary_steps_horizon = CLOUDS_ALTOCUMULUS_PRIMARY_STEPS_H;
    const uint primary_steps_zenith = CLOUDS_ALTOCUMULUS_PRIMARY_STEPS_Z;
#endif
    const uint lighting_steps = CLOUDS_ALTOCUMULUS_LIGHTING_STEPS;
    const uint ambient_steps = CLOUDS_ALTOCUMULUS_AMBIENT_STEPS;
    const float max_ray_length = 2e4;
    const float min_transmittance = 0.075;
    const float planet_albedo = 0.4;
    const vec3 sky_dir = vec3(0.0, 1.0, 0.0);

    // Early exit if coverage is 0
    if (clouds_params.l1_coverage.y < eps) {
        return clouds_not_hit;
    }

    uint primary_steps = uint(
        mix(primary_steps_horizon, primary_steps_zenith, abs(ray_dir.y))
    );

    float r = length(air_viewer_pos);

    vec2 dists = intersect_spherical_shell(
        air_viewer_pos,
        ray_dir,
        clouds_altocumulus_radius,
        clouds_altocumulus_top_radius
    );
    bool planet_intersected
        = intersect_sphere(
              air_viewer_pos,
              ray_dir,
              min(r - 10.0, planet_radius)
          )
              .y
        >= 0.0;
    bool terrain_intersected = distance_to_terrain >= 0.0
        && r < clouds_altocumulus_radius && distance_to_terrain < dists.x;

    if (
        dists.y < 0.0 // volume not intersected
        || planet_intersected
            && r < clouds_altocumulus_radius // planet blocking clouds
        || terrain_intersected // terrain blocking clouds
    ) {
        return clouds_not_hit;
    }

    float ray_length
        = (distance_to_terrain >= 0.0) ? distance_to_terrain : dists.y;
    ray_length = clamp(ray_length - dists.x, 0.0, max_ray_length);
    float step_length = ray_length * rcp(float(primary_steps));

    vec3 ray_step = ray_dir * step_length;
    vec3 ray_origin
        = air_viewer_pos + ray_dir * (dists.x + step_length * dither);

    vec2 scattering = vec2(0.0); // x: direct light, y: skylight
    float transmittance = 1.0;

    float distance_sum = 0.0;
    float distance_weight_sum = 0.0;

    // ------------------
    //   Lighting Setup
    // ------------------

    float high_coverage = linear_step(0.5, 0.6, clouds_params.l1_coverage.x);

    float extinction_coeff = mix(0.08, 0.16, day_factor)
        * CLOUDS_ALTOCUMULUS_DENSITY
        * (2.0 - 1.0 * clouds_params.l1_cumulus_stratus_blend);
    float scattering_coeff = extinction_coeff * mix(1.00, 0.75, rainStrength);

    bool moonlit = sun_dir.y < -0.045;
    vec3 light_dir = moonlit ? moon_dir : sun_dir;
    float cos_theta = dot(ray_dir, light_dir);
    float bounced_light = planet_albedo * light_dir.y * rcp_pi;

    // --------------------
    //   Raymarching Loop
    // --------------------

    for (uint i = 0u; i < primary_steps; ++i) {
        if (transmittance < min_transmittance) {
            break;
        }

        vec3 ray_pos = ray_origin + ray_step * i;

        float altitude_fraction = (length(ray_pos) - clouds_altocumulus_radius)
            * rcp(clouds_altocumulus_thickness);

        float density = clouds_altocumulus_density(ray_pos);

        if (density < eps) {
            continue;
        }

        // fade away in the distance to hide the cutoff
        float distance_to_sample = step_length * float(i);
        float distance_fade
            = smoothstep(0.95, 1.0, distance_to_sample * rcp(max_ray_length));

        density *= 1.0 - distance_fade;

        float step_optical_depth = density * extinction_coeff * step_length;
        float step_transmittance = exp2(-step_optical_depth * 1.44269504);

#if defined PROGRAM_DEFERRED0
        vec2 hash = vec2(0.0);
#else
        vec2 hash = hash2(fract(ray_pos)); // used to dither the light rays
#endif

        float light_optical_depth = clouds_altocumulus_optical_depth(
            ray_pos,
            light_dir,
            hash.x,
            lighting_steps
        );
        float sky_optical_depth = clouds_altocumulus_optical_depth(
            ray_pos,
            sky_dir,
            hash.y,
            ambient_steps
        );
        float ground_optical_depth
            = mix(density, 1.0, clamp01(altitude_fraction * 2.0 - 1.0))
            * altitude_fraction
            * clouds_altocumulus_thickness; // guess optical depth to the ground
                                            // using altitude fraction and
                                            // density from this sample

        scattering
            += clouds_altocumulus_scattering(
                   density,
                   light_optical_depth,
                   sky_optical_depth,
                   ground_optical_depth,
                   extinction_coeff,
                   scattering_coeff,
                   step_transmittance,
                   cos_theta,
                   bounced_light
               )
            * transmittance;

        transmittance *= step_transmittance;

        // Update distance to cloud
        distance_sum += distance_to_sample * density;
        distance_weight_sum += density;
    }

    // Get main light color for this layer
    vec3 light_color
        = sunlight_color * atmosphere_transmittance(ray_origin, light_dir);
    light_color = atmosphere_post_processing(light_color);
    light_color *= moonlit ? moon_color : sun_color;
    light_color *= 1.0 + 0.4 * high_coverage * dampen(time_noon);

    // Remap the transmittance so that min_transmittance is 0
    float clouds_transmittance
        = linear_step(min_transmittance, 1.0, transmittance);

    vec3 clouds_scattering
        = scattering.x * light_color + scattering.y * sky_color;
    clouds_scattering = clouds_aerial_perspective(
        clouds_scattering,
        clouds_transmittance,
        air_viewer_pos,
        ray_origin,
        ray_dir,
        clear_sky
    );

    float apparent_distance = (distance_weight_sum == 0.0)
        ? 1e6
        : (distance_sum / distance_weight_sum)
            + distance(air_viewer_pos, ray_origin);

    return CloudsResult(
        vec4(clouds_scattering, scattering.y),
        clouds_transmittance,
        apparent_distance
    );
}

#endif // INCLUDE_SKY_CLOUDS_ALTOCUMULUS

#if !defined INCLUDE_SKY_CLOUDS_CIRRUS
#define INCLUDE_SKY_CLOUDS_CIRRUS

// 3rd layer: planar cirrus/cirrocumulus clouds


float clouds_cirrus_density(vec2 coord, float altitude_fraction) {
    const float wind_angle = CLOUDS_CIRRUS_WIND_ANGLE * degree;
    const vec2 wind_velocity
        = CLOUDS_CIRRUS_WIND_SPEED * vec2(cos(wind_angle), sin(wind_angle));

    coord = coord + cameraPosition.xz * CLOUDS_SCALE;
    coord = coord + wind_velocity * world_age;

    vec2 curl = curl2D(0.00002 * coord) * 0.5 + curl2D(0.00004 * coord) * 0.25
        + curl2D(0.00008 * coord) * 0.125;

    float height_shaping = 1.0 - abs(1.0 - 2.0 * altitude_fraction);

    // Cirrus

    float density_cirrus = 0.7
            * texture(
                  noisetex,
                  (0.000001 / CLOUDS_CIRRUS_SIZE) * coord
                      + (0.004 * CLOUDS_CIRRUS_CURL_STRENGTH) * curl
            )
                  .x
        + 0.3
            * texture(
                  noisetex,
                  (0.000008 / CLOUDS_CIRRUS_SIZE) * coord
                      + (0.008 * CLOUDS_CIRRUS_CURL_STRENGTH) * curl
            )
                  .x;
    density_cirrus
        = linear_step(0.7 - clouds_params.cirrus_amount, 1.0, density_cirrus);

    vec2 detail_coord = coord;

    float detail_amplitude = 0.2;
    float detail_frequency = 0.00002;
    float curl_strength = 0.1 * CLOUDS_CIRRUS_CURL_STRENGTH;

    for (int i = 0; i < 4; ++i) {
        float detail
            = texture(
                  noisetex,
                  detail_coord * detail_frequency + curl * curl_strength
            )
                  .x;

        density_cirrus -= detail * detail_amplitude;

        detail_amplitude *= 0.6;
        detail_frequency *= 2.0;
        curl_strength *= 4.0;

        detail_coord += 0.3 * wind_velocity * world_age;
    }

    density_cirrus = mix(1.0, 0.75, day_factor) * cube(max0(density_cirrus))
        * sqr(height_shaping) * CLOUDS_CIRRUS_DENSITY;

    // Cirrocumulus

    float coverage = texture(
                         noisetex,
                         (0.0000026 / CLOUDS_CIRROCUMULUS_SIZE) * coord + 0.25
    )
                         .w;
    coverage = 5.0
        * linear_step(0.25, 0.9, clouds_params.cirrocumulus_amount * coverage);

    float density_cirrocumulus
        = dampen(texture(
                     noisetex,
                     (0.000025 * rcp(CLOUDS_CIRROCUMULUS_SIZE)) * coord
                         + (0.033 * CLOUDS_CIRROCUMULUS_CURL_STRENGTH) * curl
        )
                     .w);
    density_cirrocumulus
        = linear_step(1.0 - coverage, 1.0, density_cirrocumulus);

    vec2 curl_cc = curl2D(0.001 * coord);

    density_cirrocumulus
        -= sqr(texture(
                   noisetex,
                   coord * 0.00005
                       + (0.003 * CLOUDS_CIRROCUMULUS_CURL_STRENGTH) * curl_cc
           )
                   .y)
        * (CLOUDS_CIRROCUMULUS_DETAIL_STRENGTH * 1.0);
    density_cirrocumulus
        -= sqr(texture(
                   noisetex,
                   coord * 0.0002
                       + (0.007 * CLOUDS_CIRROCUMULUS_CURL_STRENGTH) * curl_cc
           )
                   .y)
        * (CLOUDS_CIRROCUMULUS_DETAIL_STRENGTH * 0.5);
    density_cirrocumulus
        -= sqr(texture(
                   noisetex,
                   coord * 0.0008
                       + (0.03 * CLOUDS_CIRROCUMULUS_CURL_STRENGTH) * curl_cc
           )
                   .y)
        * (CLOUDS_CIRROCUMULUS_DETAIL_STRENGTH * 0.1);

    density_cirrocumulus = max0(density_cirrocumulus);

    density_cirrocumulus = 0.25 * pow4(max0(density_cirrocumulus))
        * height_shaping * CLOUDS_CIRROCUMULUS_DENSITY;

    return density_cirrus + density_cirrocumulus;
}

float clouds_cirrus_optical_depth(vec3 ray_origin, vec3 ray_dir, float dither) {
    const uint step_count = CLOUDS_CIRRUS_LIGHTING_STEPS;
    const float max_ray_length = 1e3;
    const float step_growth = 1.5;

    // Assuming ray_origin is between inner and outer boundary, find distance to
    // closest layer boundary
    vec2 inner_sphere = intersect_sphere(
        ray_origin,
        ray_dir,
        clouds_cirrus_radius - 0.5 * CLOUDS_CIRRUS_THICKNESS
    );
    vec2 outer_sphere = intersect_sphere(
        ray_origin,
        ray_dir,
        clouds_cirrus_radius + 0.5 * CLOUDS_CIRRUS_THICKNESS
    );

    float ray_length
        = (inner_sphere.y >= 0.0) ? inner_sphere.x : outer_sphere.y;
    ray_length = min(ray_length, max_ray_length);

    // Find initial step length a so that Σ(ar^i) = rayLength
    float step_coeff = (step_growth - 1.0)
        / (pow(step_growth, float(step_count)) - 1.0) / step_growth;
    float step_length = ray_length * step_coeff;

    vec3 ray_pos = ray_origin;
    vec4 ray_step = vec4(ray_dir, 1.0) * step_length;

    float optical_depth = 0.0;

    for (uint i = 0u; i < step_count; ++i, ray_pos += ray_step.xyz) {
        ray_step *= step_growth;

        vec3 dithered_pos = ray_pos + ray_step.xyz * dither;

        float r = length(dithered_pos);
        float altitude_fraction
            = (r - clouds_cirrus_radius) * rcp(CLOUDS_CIRRUS_THICKNESS) + 0.5;
        if (clamp01(altitude_fraction) != altitude_fraction) {
            continue;
        }

        vec3 sphere_pos = dithered_pos * (clouds_cirrus_radius / r);

        optical_depth += clouds_cirrus_density(sphere_pos.xz, altitude_fraction)
            * ray_step.w;
    }

    return optical_depth;
}

vec2 clouds_cirrus_scattering(
    float density,
    float view_transmittance,
    float light_optical_depth,
    float cos_theta
) {
    vec2 scattering = vec2(0.0);

    float phase = clouds_phase_single(cos_theta);
    vec3 phase_g = vec3(0.6, 0.9, 0.3);

    float powder_effect = 8.0 * (1.0 - exp(-40.0 * density));
    powder_effect = mix(powder_effect, 1.0, pow1d5(cos_theta * 0.5 + 0.5));

    float scatter_amount = clouds_cirrus_scattering_coeff;
    float extinct_amount = clouds_cirrus_extinction_coeff
        * (1.0
           + 0.5
               * max0(
                   smoothstep(0.0, 0.15, abs(sun_dir.y))
                   - smoothstep(0.5, 0.7, clouds_params.cirrus_amount)
               ));

    for (uint i = 0u; i < 4u; ++i) {
        scattering.x += scatter_amount
            * exp(-extinct_amount * light_optical_depth) * phase
            * powder_effect; // direct light
        scattering.y += scatter_amount
            * exp(-0.33 * CLOUDS_CIRRUS_THICKNESS * extinct_amount * density)
            * isotropic_phase; // sky light

        scatter_amount *= 0.5;
        extinct_amount *= 0.25;
        phase_g *= 0.5;

        powder_effect = mix(powder_effect, sqrt(powder_effect), 0.5);

        phase = clouds_phase_multi(cos_theta, phase_g);
    }

    float scattering_integral
        = (1.0 - view_transmittance) / clouds_cirrus_extinction_coeff;
    return scattering * scattering_integral;
}

CloudsResult draw_cirrus_clouds(
    vec3 air_viewer_pos,
    vec3 ray_dir,
    vec3 clear_sky,
    float distance_to_terrain,
    float dither
) {
    // Early exit if coverage is 0
    if (clouds_params.cirrus_amount < eps
        && clouds_params.cirrocumulus_amount < eps) {
        return clouds_not_hit;
    }

    // ---------------
    //   Ray Casting
    // ---------------

    float r = length(air_viewer_pos);

    vec2 dists
        = intersect_sphere(air_viewer_pos, ray_dir, clouds_cirrus_radius);
    bool planet_intersected
        = intersect_sphere(
              air_viewer_pos,
              ray_dir,
              min(r - 10.0, planet_radius)
          )
              .y
        >= 0.0;
    bool terrain_intersected = distance_to_terrain >= 0.0
        && r < clouds_cirrus_radius && distance_to_terrain < dists.y;

    if (dists.y < 0.0 // sphere not intersected
        || planet_intersected
            && r < clouds_cirrus_radius // planet blocking clouds
        || terrain_intersected) {
        return clouds_not_hit;
    }

    float distance_to_sphere = (r < clouds_cirrus_radius) ? dists.y : dists.x;
    vec3 sphere_pos = air_viewer_pos + ray_dir * distance_to_sphere;

    // ------------------
    //   Cloud Lighting
    // ------------------

    bool moonlit = sun_dir.y < -0.049;
    vec3 light_dir = moonlit ? moon_dir : sun_dir;
    float cos_theta = dot(ray_dir, light_dir);

    float density = clouds_cirrus_density(sphere_pos.xz, 0.5);
    if (density < eps) {
        return clouds_not_hit;
    }

    float light_optical_depth
        = clouds_cirrus_optical_depth(sphere_pos, light_dir, dither);
    float view_optical_depth = 0.5 * density * clouds_cirrus_extinction_coeff
        * CLOUDS_CIRRUS_THICKNESS * rcp(abs(ray_dir.y) + eps);
    float view_transmittance = exp(-view_optical_depth);

    vec2 scattering = clouds_cirrus_scattering(
        density,
        view_transmittance,
        light_optical_depth,
        cos_theta
    );

    // Get main light color for this layer
    float r_sq = dot(sphere_pos, sphere_pos);
    float rcp_r = inversesqrt(r_sq);
    float mu = dot(sphere_pos, light_dir) * rcp_r;

    vec3 light_color
        = sunlight_color * atmosphere_transmittance(sphere_pos, light_dir);
    light_color = atmosphere_post_processing(light_color);
    light_color *= moonlit ? moon_color : sun_color;

    // Remap the transmittance so that min_transmittance is 0
    vec3 clouds_scattering
        = scattering.x * light_color + scattering.y * sky_color * 1.41;
    clouds_scattering = clouds_aerial_perspective(
        clouds_scattering,
        view_transmittance,
        air_viewer_pos,
        sphere_pos,
        ray_dir,
        clear_sky
    );

    return CloudsResult(
        vec4(clouds_scattering, scattering.y),
        view_transmittance,
        distance_to_sphere
    );
}

#endif // INCLUDE_SKY_CLOUDS_CIRRUS

#if !defined INCLUDE_SKY_CLOUDS_CUMULUS
#define INCLUDE_SKY_CLOUDS_CUMULUS

// 1st layer: volumetric cumulus and cumulus congestus clouds

float clouds_cumulus_density(vec3 pos) {
    float r = length(pos);

    if (r < clouds_cumulus_radius || r > clouds_cumulus_top_radius) {
        return 0.0;
    }

    vec2 type_parameters;

    return vol_cloud_shape(pos, type_parameters);
}

CloudsResult draw_cumulus_clouds(
    vec3 air_viewer_pos,
    vec3 ray_dir,
    vec3 clear_sky,
    float distance_to_terrain,
    float dither
) {
#if defined PROGRAM_DEFERRED0
    return vol_draw_volume_clouds(
        clouds_cumulus_radius,
        clouds_cumulus_top_radius,
        clouds_params.l0_coverage,
        CLOUDS_CUMULUS_PRIMARY_STEPS_H / 2u,
        CLOUDS_CUMULUS_PRIMARY_STEPS_Z / 2u,
        CLOUDS_CUMULUS_LIGHTING_STEPS,
        CLOUDS_CUMULUS_AMBIENT_STEPS,
        air_viewer_pos,
        ray_dir,
        clear_sky,
        distance_to_terrain,
        dither
    );
#else
    return vol_draw_volume_clouds(
        clouds_cumulus_radius,
        clouds_cumulus_top_radius,
        clouds_params.l0_coverage,
        CLOUDS_CUMULUS_PRIMARY_STEPS_H,
        CLOUDS_CUMULUS_PRIMARY_STEPS_Z,
        CLOUDS_CUMULUS_LIGHTING_STEPS,
        CLOUDS_CUMULUS_AMBIENT_STEPS,
        air_viewer_pos,
        ray_dir,
        clear_sky,
        distance_to_terrain,
        dither
    );
#endif
}

#endif // INCLUDE_SKY_CLOUDS_CUMULUS

#if !defined INCLUDE_SKY_CLOUDS_CUMULUS_CONGESTUS
#define INCLUDE_SKY_CLOUDS_CUMULUS_CONGESTUS

// Alternative 1st layer: distant cumulus congestus clouds


const float clouds_cumulus_congestus_radius
    = planet_radius + CLOUDS_CUMULUS_CONGESTUS_ALTITUDE;
const float clouds_cumulus_congestus_thickness
    = CLOUDS_CUMULUS_CONGESTUS_ALTITUDE * CLOUDS_CUMULUS_CONGESTUS_THICKNESS;
const float clouds_cumulus_congestus_top_radius
    = clouds_cumulus_congestus_radius + clouds_cumulus_congestus_thickness;
const float clouds_cumulus_congestus_distance = 30000.0;
const float clouds_cumulus_congestus_end_distance = 50000.0;
float clouds_cumulus_congestus_extinction_coeff = 0.08;
float clouds_cumulus_congestus_scattering_coeff
    = clouds_cumulus_congestus_extinction_coeff * (1.0 - 0.2 * rainStrength);

// altitude_fraction := 0 at the bottom of the cloud layer and 1 at the top
float clouds_cumulus_congestus_altitude_shaping(
    float density,
    float altitude_fraction
) {
    // Carve egg shape
    density -= sqr(linear_step(0.3, 1.0, altitude_fraction))
        * clamp01(1.0 - 0.2 * clouds_params.cumulus_congestus_blend);

    // Reduce density at the top and bottom of the cloud
    density *= smoothstep(0.0, 0.1, altitude_fraction);
    density *= smoothstep(0.0, 0.1, 1.0 - altitude_fraction);

    return density;
}

float clouds_cumulus_congestus_density(vec3 pos) {
    const float wind_angle = CLOUDS_CUMULUS_CONGESTUS_WIND_ANGLE * degree;
    const vec2 wind_velocity
        = CLOUDS_CUMULUS_CONGESTUS_WIND_SPEED
            * vec2(cos(wind_angle), sin(wind_angle));

    float r = length(pos);
    if (r < clouds_cumulus_congestus_radius
        || r > clouds_cumulus_congestus_top_radius) {
        return 0.0;
    }

    float altitude_fraction = (r - clouds_cumulus_congestus_radius)
        * rcp(clouds_cumulus_congestus_thickness);
    float distance_fraction = linear_step(
        clouds_cumulus_congestus_distance,
        clouds_cumulus_congestus_end_distance,
        length(pos.xz)
    );

    pos.xz += cameraPosition.xz * CLOUDS_SCALE;

    // 2D noise for base shape and coverage
    float noise
        = texture(
              noisetex,
              (0.000003 / CLOUDS_CUMULUS_CONGESTUS_SIZE)
                  * (pos.xz
                     + wind_velocity
                         * (world_age + 50.0 * sqr(altitude_fraction)))
        )
              .w;

    float density = 1.5
        * sqr(linear_step(
            0.75
                - 0.15
                    * clamp01(
                        clouds_params.cumulus_congestus_blend
                        * CLOUDS_CUMULUS_CONGESTUS_COVERAGE
                    ),
            1.0,
            sqrt(noise)
        ));
    density
        = clouds_cumulus_congestus_altitude_shaping(density, altitude_fraction);
    density *= 4.0 * distance_fraction * (1.0 - distance_fraction);
    density *= linear_step(0.0, 0.3, clouds_params.cumulus_congestus_blend);

    if (density < eps) {
        return 0.0;
    }

#ifndef PROGRAM_PREPARE
    // Curl noise used to warp the 3D noise into swirling shapes
    vec3 wind = vec3(wind_velocity * world_age, 0.0).xzy;

    // 3D worley noise for detail
    float worley_0
        = texture(worley_swirley_sampler, (pos + 0.2 * wind) * 0.00005).x;
    float worley_1
        = texture(worley_swirley_sampler, (pos + 0.4 * wind) * 0.00023).x;
#else
    const float worley_0 = 0.5;

    const float worley_1 = 0.5;
#endif

    float detail_fade = 0.20 * smoothstep(0.85, 1.0, 1.0 - altitude_fraction)
        - 0.35 * smoothstep(0.05, 0.5, altitude_fraction) + 0.8;

    density -= (7.0 * CLOUDS_CUMULUS_CONGESTUS_DETAIL_STRENGTH)
        * sqr(clamp01(1.0 - density)) * cube(worley_0) * sqr(altitude_fraction);
    density -= (0.2 * CLOUDS_CUMULUS_CONGESTUS_DETAIL_STRENGTH) * sqr(worley_1)
        * dampen(clamp01(1.0 - density))
        * dampen(dampen(clamp01(detail_fade + 0.5 * sqr(altitude_fraction))));

    // Adjust density so that the clouds are wispy at the bottom and hard at the
    // top
    density = max0(density);
    density = lift(clamp01(density), mix(2.0, 10.0, altitude_fraction));
    density *= sqr(linear_step(0.0, 0.5, altitude_fraction));

    return density * CLOUDS_CUMULUS_CONGESTUS_DENSITY;
}

float clouds_cumulus_congestus_optical_depth(
    vec3 ray_origin,
    vec3 ray_dir,
    float dither,
    const uint step_count
) {
    const float step_growth = 2.0;

    float step_length
        = 0.1 * clouds_cumulus_congestus_thickness / float(step_count); // m

    vec3 ray_pos = ray_origin;
    vec4 ray_step = vec4(ray_dir, 1.0) * step_length;

    float optical_depth = 0.0;

    for (uint i = 0u; i < step_count; ++i, ray_pos += ray_step.xyz) {
        ray_step *= step_growth;
        optical_depth
            += clouds_cumulus_congestus_density(ray_pos + ray_step.xyz * dither)
            * ray_step.w;
    }

    return optical_depth;
}

vec2 clouds_cumulus_congestus_scattering(
    float density,
    float light_optical_depth,
    float sky_optical_depth,
    float ground_optical_depth,
    float step_transmittance,
    float cos_theta,
    float bounced_light
) {
    vec2 scattering = vec2(0.0);

    float scatter_amount = clouds_cumulus_congestus_scattering_coeff;
    float extinct_amount = clouds_cumulus_congestus_extinction_coeff;

    float scattering_integral_times_density = (1.0 - step_transmittance)
        / clouds_cumulus_congestus_extinction_coeff;

    float powder_effect = clouds_powder_effect(2.0 * density, cos_theta);

    float phase = clouds_phase_single(cos_theta);
    vec3 phase_g = pow(vec3(0.6, 0.9, 0.3), vec3(1.0 + light_optical_depth));

    for (uint i = 0u; i < 8u; ++i) {
        scattering.x += scatter_amount
            * exp(-extinct_amount * light_optical_depth * 0.33) * phase;
        scattering.x += scatter_amount
            * exp(-extinct_amount * ground_optical_depth * 0.33)
            * isotropic_phase * bounced_light;
        scattering.y += scatter_amount
            * exp(-extinct_amount * sky_optical_depth * 0.33) * isotropic_phase;

        scatter_amount *= 0.55
            * mix(lift(
                      clamp01(clouds_cumulus_congestus_scattering_coeff / 0.1),
                      0.33
                  ),
                  1.0,
                  cos_theta * 0.5 + 0.5)
            * powder_effect;
        extinct_amount *= 0.4;
        phase_g *= 0.5;

        powder_effect = mix(powder_effect, sqrt(powder_effect), 0.5);

        phase = clouds_phase_multi(cos_theta, phase_g);
    }

    return scattering * scattering_integral_times_density;
}

CloudsResult draw_cumulus_congestus_clouds(
    vec3 air_viewer_pos,
    vec3 ray_dir,
    vec3 clear_sky,
    float distance_to_terrain,
    float dither
) {
    // ---------------------
    //   Raymarching Setup
    // ---------------------

    uint primary_steps = uint(
        mix(float(CLOUDS_CUMULUS_CONGESTUS_PRIMARY_STEPS_H), float(CLOUDS_CUMULUS_CONGESTUS_PRIMARY_STEPS_Z), abs(ray_dir.y))
    );
    const uint lighting_steps = CLOUDS_CUMULUS_CONGESTUS_LIGHTING_STEPS;
    const uint ambient_steps = CLOUDS_CUMULUS_CONGESTUS_AMBIENT_STEPS;

    const float min_transmittance = 0.075;

    const float planet_albedo = 0.4;
    const vec3 sky_dir = vec3(0.0, 1.0, 0.0);

    vec2 sphere_dists = intersect_spherical_shell(
        air_viewer_pos,
        ray_dir,
        clouds_cumulus_congestus_radius,
        clouds_cumulus_congestus_top_radius
    );
    vec2 cylinder_dists = intersect_cylindrical_shell(
        air_viewer_pos,
        ray_dir,
        clouds_cumulus_congestus_distance,
        clouds_cumulus_congestus_end_distance
    );
    vec2 dists = vec2(
        max(sphere_dists.x, cylinder_dists.x),
        min(sphere_dists.y, cylinder_dists.y)
    );

    bool planet_intersected
        = intersect_sphere(
              air_viewer_pos,
              ray_dir,
              min(length(air_viewer_pos) - 10.0, planet_radius)
          )
              .y
        >= 0.0;

    if (dists.y < 0.0
        || planet_intersected
            && length(air_viewer_pos) < clouds_cumulus_congestus_radius
        || distance_to_terrain > 0.0) {
        return clouds_not_hit;
    }

    float ray_length = dists.y - dists.x;
    float step_length = ray_length * rcp(float(primary_steps));

    vec3 ray_step = ray_dir * step_length;

    vec3 ray_origin
        = air_viewer_pos + ray_dir * (dists.x + step_length * dither);

    vec2 scattering = vec2(0.0); // x: direct light, y: skylight
    float transmittance = 1.0;

    float distance_sum = 0.0;
    float distance_weight_sum = 0.0;

    // ------------------
    //   Lighting Setup
    // ------------------

    bool moonlit = sun_dir.y < -0.04;
    vec3 light_dir = moonlit ? moon_dir : sun_dir;
    float cos_theta = dot(ray_dir, light_dir);
    float bounced_light = planet_albedo * light_dir.y * rcp_pi;

    // --------------------
    //   Raymarching Loop
    // --------------------

    for (uint i = 0u; i < primary_steps; ++i) {
        if (transmittance < min_transmittance) {
            break;
        }

        vec3 ray_pos = ray_origin + ray_step * i;

        float altitude_fraction
            = (length(ray_pos) - clouds_cumulus_congestus_radius)
            * rcp(clouds_cumulus_congestus_thickness);

        float density = clouds_cumulus_congestus_density(ray_pos);

        if (density < eps) {
            continue;
        }

        float distance_to_sample = step_length * float(i);

        float step_optical_depth
            = density * clouds_cumulus_congestus_extinction_coeff * step_length;
        float step_transmittance = exp2(-step_optical_depth * 1.44269504);

#if defined PROGRAM_DEFERRED0
        vec2 hash = vec2(0.0);
#else
        vec2 hash = hash2(fract(ray_pos)); // used to dither the light rays
#endif

        float light_optical_depth = clouds_cumulus_congestus_optical_depth(
            ray_pos,
            light_dir,
            hash.x,
            lighting_steps
        );
        float sky_optical_depth = clouds_cumulus_congestus_optical_depth(
            ray_pos,
            sky_dir,
            hash.y,
            ambient_steps
        );
        float ground_optical_depth
            = mix(density, 1.0, clamp01(altitude_fraction * 2.0 - 1.0))
            * altitude_fraction
            * clouds_cumulus_congestus_thickness; // guess optical depth to the
                                                  // ground using altitude
                                                  // fraction and density from
                                                  // this sample

        scattering
            += clouds_cumulus_congestus_scattering(
                   density,
                   light_optical_depth,
                   sky_optical_depth,
                   ground_optical_depth,
                   step_transmittance,
                   cos_theta,
                   bounced_light
               )
            * transmittance;

        transmittance *= step_transmittance;

        // Update distance to cloud
        distance_sum += distance_to_sample * density;
        distance_weight_sum += density;
    }

    // Get main light color for this layer
    vec3 light_color
        = sunlight_color * atmosphere_transmittance(ray_origin, light_dir);
    light_color = atmosphere_post_processing(light_color);
    light_color *= moonlit ? moon_color : sun_color;

    // Remap the transmittance so that min_transmittance is 0
    float clouds_transmittance
        = linear_step(min_transmittance, 1.0, transmittance);

    // Aerial perspective
    vec3 clouds_scattering
        = scattering.x * light_color + scattering.y * sky_color;
    clouds_scattering = clouds_aerial_perspective(
        clouds_scattering,
        clouds_transmittance,
        air_viewer_pos,
        ray_origin,
        ray_dir,
        clear_sky
    );

    // Fade away at the horizon
    float horizon_fade = mix(
        dampen(linear_step(0.0, 0.08, ray_dir.y)),
        1.0,
        smoothstep(
            sqr(clouds_cumulus_congestus_radius),
            sqr(clouds_cumulus_congestus_radius
                + 0.1 * clouds_cumulus_congestus_thickness),
            length_squared(air_viewer_pos)
        )
    );
    clouds_scattering = mix(
        clear_sky * (1.0 - clouds_transmittance),
        clouds_scattering,
        horizon_fade
    );

    float apparent_distance = (distance_weight_sum == 0.0)
        ? 1e6
        : (distance_sum / distance_weight_sum)
            + distance(air_viewer_pos, ray_origin);

    return CloudsResult(
        vec4(clouds_scattering, scattering.y),
        clouds_transmittance,
        apparent_distance
    );
}

#endif // INCLUDE_SKY_CLOUDS_CUMULUS_CONGESTUS

#if !defined INCLUDE_SKY_CLOUDS
#define INCLUDE_SKY_CLOUDS

#if !defined INCLUDE_SKY_CLOUDS_NOCTILUCENT
#define INCLUDE_SKY_CLOUDS_NOCTILUCENT

// 4th layer: Noctilucent clouds


float clouds_noctilucent_density(vec2 coord, vec3 ray_dir) {
    coord *= 0.25;

    vec2 curl = curl2D(0.00002 * coord) * 0.5 + curl2D(0.00004 * coord) * 0.25
        + curl2D(0.00008 * coord) * 0.125;

    float density = dampen(texture(noisetex, 0.000001 * coord + 0.02 * curl).y);

    float detail_amplitude = 0.3;
    float detail_frequency = 0.00001;
    float curl_strength = 0.05;

    for (int i = 0; i < 4; ++i) {
        float detail
            = texture(noisetex, coord * detail_frequency + curl * curl_strength)
                  .y;

        density += detail * detail_amplitude;

        detail_amplitude *= 0.5;
        detail_frequency *= 1.5;
        curl_strength *= 4.0;
    }

    float highlight
        = dampen(texture(noisetex, 0.000004 * coord + 0.02 * curl).y);
    highlight
        -= (1.0 - texture(noisetex, 0.000014 * coord + 0.05 * curl).y) * 0.15;

    density += 2.0 * pow8(max0(highlight));

    return sqr(max0(density)) * clouds_params.noctilucent_amount;
}

vec4 draw_noctilucent_clouds(
    vec3 air_viewer_pos,
    vec3 ray_dir,
    vec3 clear_sky
) {
    const vec3 color = 0.35 * vec3(1.5, 2.0, 9.0);
    const float phase_g = 0.8;
    const float extinction_coeff = 0.001;

    float visibility = pulse(sun_dir.y, -0.10, 0.1);

    if (visibility < eps || clouds_params.noctilucent_amount < eps) {
        return vec4(0.0, 0.0, 0.0, 1.0);
    }

    // ---------------
    //   Ray Casting
    // ---------------

    float r = length(air_viewer_pos);

    vec2 dists
        = intersect_sphere(air_viewer_pos, ray_dir, clouds_noctilucent_radius);
    bool planet_intersected
        = intersect_sphere(
              air_viewer_pos,
              ray_dir,
              min(r - 10.0, planet_radius)
          )
              .y
        >= 0.0;

    if (
        dists.y < 0.0 // sphere not intersected
        || planet_intersected
            && r < clouds_noctilucent_radius // planet blocking clouds
    ) {
        return vec4(0.0, 0.0, 0.0, 1.0);
    }

    float distance_to_sphere = (r < clouds_cirrus_radius) ? dists.y : dists.x;
    vec3 sphere_pos = air_viewer_pos + ray_dir * distance_to_sphere;

    // ------------------
    //   Cloud Lighting
    // ------------------

    float density = clouds_noctilucent_density(sphere_pos.xz, ray_dir);
    float transmittance = exp(-extinction_coeff * density);

    float phase = henyey_greenstein_phase(dot(ray_dir, sun_dir), phase_g);
    vec3 scattering = visibility * color * density * phase;
    scattering = clouds_aerial_perspective(
        scattering,
        transmittance,
        air_viewer_pos,
        sphere_pos,
        ray_dir,
        clear_sky
    );

    return vec4(scattering, transmittance);
}

#endif // INCLUDE_SKY_CLOUDS_NOCTILUCENT


bool clouds_early_exit(CloudsResult result, float r, float layer_radius) {
    bool has_congestus = clouds_params.cumulus_congestus_blend > eps;

    return result.transmittance < 1e-3 && r < layer_radius
        && (result.apparent_distance < clouds_cumulus_congestus_distance
            || !has_congestus);
}

CloudsResult draw_clouds(
    vec3 air_viewer_pos,
    vec3 ray_dir,
    vec3 clear_sky,
    float distance_to_terrain,
    float dither
) {
    CloudsResult result = clouds_not_hit;
    float r = length(air_viewer_pos);

#ifdef CLOUDS_CUMULUS
    result = draw_cumulus_clouds(
        air_viewer_pos,
        ray_dir,
        clear_sky,
        distance_to_terrain,
        dither
    );
    if (clouds_early_exit(result, r, clouds_cumulus_radius)) {
        return result;
    }
#endif

#ifdef CLOUDS_ALTOCUMULUS
    CloudsResult result_ac = draw_altocumulus_clouds(
        air_viewer_pos,
        ray_dir,
        clear_sky,
        distance_to_terrain,
        dither
    );
    result = blend_layers(result, result_ac);
    if (clouds_early_exit(result, r, clouds_altocumulus_radius)) {
        return result;
    }
#endif

#ifdef CLOUDS_CUMULUS_CONGESTUS
    if (clouds_params.cumulus_congestus_blend > eps) {
        CloudsResult result_cu_con = draw_cumulus_congestus_clouds(
            air_viewer_pos,
            ray_dir,
            clear_sky,
            distance_to_terrain,
            dither
        );

        // fade existing clouds into congestus
        float distance_fade = mix(
            1.0,
            result_cu_con.transmittance,
            linear_step(
                0.75,
                1.0,
                result.apparent_distance
                    * rcp(clouds_cumulus_congestus_distance)
            )
        );
        result.scattering *= distance_fade;
        result.transmittance
            += (1.0 - result.transmittance) * (1.0 - distance_fade);
        result.apparent_distance = mix(
            result_cu_con.apparent_distance,
            result.apparent_distance,
            distance_fade
        );

        result = blend_layers(result, result_cu_con);
        if (result.transmittance < 1e-3) {
            return result;
        }
    }
#endif

#ifdef CLOUDS_CIRRUS
    CloudsResult result_ci = draw_cirrus_clouds(
        air_viewer_pos,
        ray_dir,
        clear_sky,
        distance_to_terrain,
        dither
    );
    result = blend_layers(result, result_ci);
    if (result.transmittance < 1e-3) {
        return result;
    }
#endif

#ifdef CLOUDS_NOCTILUCENT
    vec4 result_nlc
        = draw_noctilucent_clouds(air_viewer_pos, ray_dir, clear_sky);
    result.scattering.rgb += result_nlc.xyz * result.transmittance;
    result.transmittance *= result_nlc.w;
#endif

    return result;
}

#endif // INCLUDE_SKY_CLOUDS
