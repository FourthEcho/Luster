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
#define PROGRAM_WEATHER
#define fsh
#include "/lib/global.glsl"

layout(location = 0) out vec4 frag_color;

/* RENDERTARGETS: 13 */

in vec2 uv;

flat in vec4 tint;

// ------------
//   Uniforms
// ------------

uniform sampler2D gtexture;

uniform int moonPhase;
uniform float rainStrength;
uniform int frameCounter;

uniform vec3 sun_dir;
uniform float time_sunrise;
uniform float time_sunset;

uniform vec2 taa_offset;
uniform vec2 view_pixel_size;

uniform float biome_may_snow;

#include "/lib/light/colors.glsl"
#include "/lib/util/encode.glsl"

const uint rain_flag = 253u;
const uint snow_flag = 254u;

void main() {
#if defined TAA && defined TAAU
    vec2 coord = gl_FragCoord.xy * view_pixel_size * rcp(taau_render_scale);
    if (clamp01(coord) != coord) {
        discard;
    }
#endif

    vec4 base_color = texture(gtexture, uv);
    if (base_color.a < 0.1) {
        discard;
    }

    bool is_rain = (abs(base_color.r - base_color.b) > eps);

    const float snow_opacity = 0.75;
    frag_color = is_rain
        ? vec4(get_rain_color(), RAIN_OPACITY * base_color.a) * tint
        : vec4(get_snow_color(), snow_opacity * base_color.a) * tint;
    frag_color.rgb *= frag_color.a;
}
