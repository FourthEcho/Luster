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

#define WORLD_OVERWORLD
#define PROGRAM_DEFERRED0
#define vsh
#include "/lib/global.glsl"

out vec2 uv;

flat out vec3 ambient_color;
flat out vec3 light_color;

#if defined WORLD_OVERWORLD
flat out vec3 sun_color;
flat out vec3 moon_color;
flat out vec3 sky_color;

flat out float rainbow_amount;
#endif

/* ------ uniforms ------ */

uniform float blindness;
uniform float eyeAltitude;
uniform float rainStrength;
uniform float wetness;

uniform int worldTime;
uniform int worldDay;
uniform int moonPhase;
uniform float sunAngle;

uniform int frameCounter;
uniform float frameTimeCounter;

uniform int isEyeInWater;

uniform vec3 fogColor;

uniform vec3 light_dir;
uniform vec3 sun_dir;
uniform vec3 moon_dir;

uniform float world_age;
uniform float eye_skylight;

uniform float time_sunrise;
uniform float time_noon;
uniform float time_sunset;
uniform float time_midnight;

uniform float biome_cave;
uniform float biome_temperate;
uniform float biome_arid;
uniform float biome_snowy;
uniform float biome_taiga;
uniform float biome_jungle;
uniform float biome_swamp;
uniform float biome_may_rain;
uniform float biome_may_snow;
uniform float biome_temperature;
uniform float biome_humidity;


/* ------ includes ------ */

#if defined WORLD_OVERWORLD
#include "/lib/atmos/clouds/core.glsl"
flat out CloudsParameters clouds_params;

#include "/lib/atmos/overworld/parameters.glsl"
flat out OverworldFogParameters fog_params;

#include "/lib/light/colors.glsl"
#include "/lib/atmos/overworld/weather.glsl"
#endif
#include "/lib/util/color.glsl"

vec3 get_ambient_color() {
    sun_color = get_sun_exposure() * get_sun_tint();
    moon_color = get_moon_exposure() * get_moon_tint();

    const vec3 sky_dir = normalize(
        vec3(0.0, 1.0, -0.8)
    );
    sky_color = atmosphere_scattering(
        sky_dir,
        sun_color,
        sun_dir,
        moon_color,
        moon_dir,
        atmosphere_view_height(eyeAltitude)
    );
    sky_color = tau * sky_color * 1.13;
#ifdef USE_DESERT_SANDSTORM
    float weather_mix = max(rainStrength, clamp01(desert_sandstorm));
#else
    float weather_mix = rainStrength;
#endif
    sky_color = mix(sky_color, tau * get_weather_color(), weather_mix);

    return sky_color;
}

void main() {
    uv = gl_MultiTexCoord0.xy;

    light_color = get_light_color();
#ifdef USE_DESERT_SANDSTORM
    light_color *= mix(
        vec3(1.0),
        vec3(0.82, 0.80, 0.60),
        clamp01(desert_sandstorm)
    );
#endif
    ambient_color = get_ambient_color();

#if defined WORLD_OVERWORLD
    Weather weather = get_weather();
    rainbow_amount = get_rainbow_amount(weather);
    clouds_params = get_clouds_parameters(weather);
    fog_params = get_fog_parameters(weather);

#endif

    gl_Position = vec4(gl_Vertex.xy * 2.0 - 1.0, 0.0, 1.0);
}
