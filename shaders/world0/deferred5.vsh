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
#define PROGRAM_DEFERRED4
#define vsh
#include "/lib/global.glsl"

out vec2 uv;

flat out vec3 ambient_color;
flat out vec3 light_color;


// ------------
//   Uniforms
// ------------


uniform sampler2D colortex4; // Sky map, lighting colors, sky SH

uniform int worldTime;
uniform int worldDay;
uniform int moonPhase;
uniform float sunAngle;
uniform float rainStrength;
uniform float wetness;

uniform int frameCounter;
uniform float frameTimeCounter;

uniform int isEyeInWater;
uniform float blindness;
uniform float nightVision;
uniform float darknessFactor;

uniform vec3 light_dir;
uniform vec3 sun_dir;
uniform vec3 moon_dir;

uniform float biome_cave;
uniform float biome_may_rain;
uniform float biome_may_snow;
uniform float biome_snowy;
uniform float biome_temperate;
uniform float biome_arid;
uniform float biome_taiga;
uniform float biome_jungle;
uniform float biome_swamp;
uniform float biome_temperature;
uniform float biome_humidity;
uniform float desert_sandstorm;

uniform float world_age;
uniform float time_sunrise;
uniform float time_noon;
uniform float time_sunset;
uniform float time_midnight;

#if defined WORLD_OVERWORLD
#include "/lib/atmos/clouds/core.glsl"
flat out CloudsParameters clouds_params;
#include "/lib/atmos/overworld/parameters.glsl"
flat out vec3 sun_color;
flat out vec3 moon_color;
flat out OverworldFogParameters fog_params;
#if defined DIRECTIONAL_SKYLIGHT
flat out mat3 sky_sh_0;
flat out mat3 sky_sh_1;
flat out mat3 sky_sh_2;
flat out vec3 skylight_up;
#endif
flat out float rainbow_amount;
#endif

// ------------
//   Includes
// ------------


#if defined WORLD_OVERWORLD
#include "/lib/light/colors.glsl"
#include "/lib/atmos/air/atmosphere.glsl"
#include "/lib/atmos/projection.glsl"
#include "/lib/atmos/overworld/weather.glsl"
#endif

#include "/lib/offset/random.glsl"
#include "/lib/util/sphericalHarmonics.glsl"

void main() {
    uv = gl_MultiTexCoord0.xy;

    light_color = texelFetch(colortex4, ivec2(191, 0), 0).rgb;
    ambient_color = texelFetch(colortex4, ivec2(191, 1), 0).rgb;

#if defined WORLD_OVERWORLD
    Weather weather = get_weather();
    clouds_params = get_clouds_parameters(weather);

    sun_color = get_sun_exposure() * get_sun_tint();
    moon_color = get_moon_exposure() * get_moon_tint();
    fog_params = get_fog_parameters(weather);

#ifdef DIRECTIONAL_SKYLIGHT
    // Sample sky SH
    sky_sh_0 = mat3(
        texelFetch(colortex4, ivec2(191, 2), 0).rgb,
        texelFetch(colortex4, ivec2(191, 3), 0).rgb,
        texelFetch(colortex4, ivec2(191, 4), 0).rgb
    );
    sky_sh_1 = mat3(
        texelFetch(colortex4, ivec2(191, 5), 0).rgb,
        texelFetch(colortex4, ivec2(191, 6), 0).rgb,
        texelFetch(colortex4, ivec2(191, 7), 0).rgb
    );
    sky_sh_2 = mat3(
        texelFetch(colortex4, ivec2(191, 8), 0).rgb,
        texelFetch(colortex4, ivec2(191, 9), 0).rgb,
        texelFetch(colortex4, ivec2(191, 10), 0).rgb
    );
    skylight_up = texelFetch(colortex4, ivec2(191, 11), 0).rgb;
#endif

    rainbow_amount = get_rainbow_amount(weather);
#endif

    vec2 vertex_pos = gl_Vertex.xy * taau_render_scale;
    gl_Position = vec4(vertex_pos * 2.0 - 1.0, 0.0, 1.0);
}
