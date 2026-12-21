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

#if !defined INCLUDE_LIGHTING_COLORS
#define INCLUDE_LIGHTING_COLORS

#include "/lib/util/color.glsl"

const vec3 blocklight_lambda  = vec3(660.0, 550.0, 440.0);
const vec3 blocklight_lambda2 = blocklight_lambda * blocklight_lambda;
const vec3 blocklight_lambda5 = blocklight_lambda2 * blocklight_lambda2 * blocklight_lambda;
const vec3 blocklight_a = blocklight_lambda5 / (2.0 * 6.63e-16 * 3.0e17 * 3.0e17);
const vec3 blocklight_b = (6.63e-16 * 3.0e17) / (1.38e-5 * blocklight_lambda);
const vec3 blocklight_bb = blocklight_a * (exp(blocklight_b / BLOCKLIGHT_TEMPERATURE) - 1.0);

const vec3 blocklight_color
    = (min(blocklight_bb.r, min(blocklight_bb.g, blocklight_bb.b)) / blocklight_bb) * BLOCKLIGHT_I;
const float blocklight_scale = 9.42477796;
const float emission_scale = 40.0 * EMISSION_STRENGTH;

#endif // INCLUDE_LIGHTING_COLORS

#if !defined INCLUDE_LIGHTING_COLORS_CELESTIAL
#define INCLUDE_LIGHTING_COLORS_CELESTIAL

#include "/lib/util/color.glsl"

uniform float moon_phase_brightness;

float get_sun_exposure() {
    const float base_scale = 7.0 * SUN_I;
    float blue_hour
        = linear_step(0.05, 1.0, exp(-190.0 * sqr(sun_dir.y + 0.09604)));
    float daytime_mul
        = 1.0 + 0.5 * (time_sunset + time_sunrise) + 40.0 * blue_hour;
    return base_scale * daytime_mul;
}

vec3 get_sun_tint() {
    float blue_hour
        = linear_step(0.05, 1.0, exp(-190.0 * sqr(sun_dir.y + 0.09604)));
    vec3 morning_evening_tint = vec3(1.05, 0.84, 0.93) * 1.2;
    morning_evening_tint = mix(
        vec3(1.0), morning_evening_tint, sqr(pulse(sun_dir.y, 0.17, 0.40))
    );
    vec3 blue_hour_tint = vec3(0.95, 0.80, 1.0);
    blue_hour_tint = mix(vec3(1.0), blue_hour_tint, blue_hour);
    const vec3 tint_morning = from_srgb(vec3(SUN_MR, SUN_MG, SUN_MB));
    const vec3 tint_noon = from_srgb(vec3(SUN_NR, SUN_NG, SUN_NB));
    const vec3 tint_evening = from_srgb(vec3(SUN_ER, SUN_EG, SUN_EB));
    vec3 user_tint = mix(tint_noon, tint_morning, time_sunrise);
    user_tint = mix(user_tint, tint_evening, time_sunset);
    return morning_evening_tint * blue_hour_tint * user_tint;
}

float get_moon_exposure() {
    const float base_scale = 0.66 * MOON_I;
    float time_boost = 1.0 + 0.33 * rcp(clamp01(1.25 * max(-sun_dir.y, 0.1)));
    return base_scale * moon_phase_brightness * time_boost;
}

vec3 get_moon_tint() {
    return from_srgb(vec3(MOON_R, MOON_G, MOON_B));
}

vec3 get_sun_light_color() { return get_sun_exposure() * get_sun_tint(); }
vec3 get_moon_light_color() { return get_moon_exposure() * get_moon_tint(); }

#endif // INCLUDE_LIGHTING_COLORS_CELESTIAL

#if !defined PROGRAM_PREPARE && !defined INCLUDE_LIGHTING_COLORS_LIGHT_COLOR
#define INCLUDE_LIGHTING_COLORS_LIGHT_COLOR

#include "/lib/atmos/air/atmosphere.glsl"
#include "/lib/util/color.glsl"

vec3 get_light_color() {
    vec3 transmittance = atmosphere_transmittance(light_dir.y, planet_radius);

    vec3 sun_light = atmosphere_post_processing(sunlight_color * transmittance)
        * get_sun_light_color();

    vec3 moon_light = transmittance * get_moon_light_color();

    // Horizon falloff is handled by the transmittance LUT itself.
    return mix(sun_light, moon_light, step(0.5, sunAngle));
}

#endif // INCLUDE_LIGHTING_COLORS_LIGHT_COLOR

#if !defined INCLUDE_LIGHTING_COLORS_SKYLIGHT_COLOR
#define INCLUDE_LIGHTING_COLORS_SKYLIGHT_COLOR

#include "/lib/util/color.glsl"

const vec3 skylight_color
    = from_srgb(vec3(SKYLIGHT_R, SKYLIGHT_G, SKYLIGHT_B)) * SKYLIGHT_I;

#endif // INCLUDE_LIGHTING_COLORS_SKYLIGHT_COLOR

#if !defined PROGRAM_PREPARE && !defined INCLUDE_LIGHTING_COLORS_WEATHER_COLOR
#define INCLUDE_LIGHTING_COLORS_WEATHER_COLOR

#include "/lib/atmos/air/atmosphere.glsl"

uniform float biome_may_sandstorm;

vec3 get_rain_color() {
    return mix(0.033, 0.66, smoothstep(-0.1, 0.5, sun_dir.y)) * sunlight_color
        * vec3(0.49, 0.65, 1.00);
}

vec3 get_snow_color() {
#if defined PROGRAM_WEATHER
    return mix(0.5, 1.60, smoothstep(-0.1, 0.5, sun_dir.y)) * sunlight_color
        * vec3(0.49, 0.65, 1.00);
#else
    return mix(0.060, 1.60, smoothstep(-0.1, 0.5, sun_dir.y)) * sunlight_color
        * vec3(0.49, 0.65, 1.00);
#endif
}

vec3 get_sandstorm_color() {
    return mix(0.033, 0.66, smoothstep(-0.1, 0.5, sun_dir.y)) * sunlight_color
        * vec3(1.00, 0.83, 0.60); // dust keeps its warm tint
}

vec3 get_weather_color() {
    vec3 weather_color
        = mix(get_rain_color(), get_snow_color(), biome_may_snow);
#ifdef USE_DESERT_SANDSTORM
    weather_color
        = mix(weather_color, get_sandstorm_color(), biome_may_sandstorm);
#endif

    return weather_color;
}

#endif // INCLUDE_LIGHTING_COLORS_WEATHER_COLOR
