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
