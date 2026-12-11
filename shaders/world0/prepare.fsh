#version 400 compatibility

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

#define PROGRAM_PREPARE
#define WORLD_OVERWORLD
#define fsh

#include "/lib/global.glsl"

/* RENDERTARGETS: 8,18 */
layout(location = 0) out vec2 fragment_color;
layout(location = 1) out vec4 vol_weathermap;

in vec2 uv;

#ifndef IS_IRIS
flat in vec3 sun_dir_fixed;
flat in vec3 moon_dir_fixed;
flat in vec3 light_dir_fixed;
#endif

// ------------
//   Uniforms
// ------------

uniform sampler2D noisetex;

uniform mat4 gbufferModelView;
uniform mat4 gbufferModelViewInverse;
uniform mat4 gbufferProjection;
uniform mat4 gbufferProjectionInverse;

uniform mat4 shadowModelView;
uniform mat4 shadowModelViewInverse;
uniform mat4 shadowProjection;
uniform mat4 shadowProjectionInverse;

uniform vec3 cameraPosition;
uniform vec3 previousCameraPosition;

uniform float near;
uniform float far;

uniform int worldTime;
uniform int moonPhase;
uniform float sunAngle;

uniform int frameCounter;
uniform float frameTimeCounter;

uniform int isEyeInWater;
uniform float eyeAltitude;
uniform float rainStrength;
uniform float blindness;

uniform vec3 light_dir;
uniform vec3 sun_dir;
uniform vec3 moon_dir;

uniform vec2 view_res;
uniform vec2 view_pixel_size;
uniform vec2 taa_offset;

uniform float world_age;
uniform float eye_skylight;

uniform float time_sunrise;
uniform float time_noon;
uniform float time_sunset;
uniform float time_midnight;

uniform float biome_cave;
uniform float biome_may_snow;

#include "/lib/atmos/clouds/core.glsl"
flat in CloudsParameters clouds_params;

const vec3 sun_color = vec3(0.0);
const vec3 moon_color = vec3(0.0);
const vec3 sky_color = vec3(0.0);

#ifndef IS_IRIS
#define sun_dir sun_dir_fixed
#define moon_dir moon_dir_fixed
#define light_dir light_dir_fixed
#endif

#include "/lib/atmos/clouds/common.glsl"
#include "/lib/atmos/clouds/shadow.glsl"
#include "/lib/util/lodMod.glsl"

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

void main() {
    // Cloud shadow map

#ifdef CLOUD_SHADOWS
    fragment_color = render_cloud_shadow_map(uv);
#endif

    // Cumulus weather map. The map is evaluated in this pass and read back
    // by the deferred cloud passes; the cloud shadow map above computes its
    // weather inline for the same positions because this buffer cannot be
    // sampled while it is being rendered.

    vol_weathermap = render_vol_weathermap(uv);
}
