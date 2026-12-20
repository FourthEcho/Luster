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
#define PROGRAM_COMPOSITE0
#define fsh
#include "/lib/global.glsl"
#include "/lib/util/spaceConversion.glsl"

layout(location = 0) out vec4 fog_transmittance;
layout(location = 1) out vec3 fog_scattering;

/* RENDERTARGETS: 6,7 */

in vec2 uv;

uniform sampler2D depthtex0;
uniform sampler3D fog_volume_integrated_light_sampler;
uniform sampler3D fog_volume_integrated_transmittance_sampler;
uniform mat4 gbufferProjectionInverse;
uniform vec2 taa_offset;
uniform float far;
uniform int isEyeInWater;

float froxel_dist_to_z(float dist, float max_dist) {
    return sqrt(sqrt(sqrt(clamp01(dist / max(max_dist, 1e-4)))));
}

void main() {
    // The visible Overworld fog is applied directly in blend.fsh. These
    // half-resolution targets preserve the integrated result for SSR fog-history
    // correction through colortex6/colortex7.
    fog_transmittance = vec4(1.0);
    fog_scattering = vec3(0.0);

#ifdef VL
    float volume_far = isEyeInWater == 1 ? min(far, 50.0) : far;
    float depth = texture(depthtex0, uv).x;
    float view_distance = volume_far;

    if (depth < 1.0) {
        vec3 view_pos = screen_to_view_space(
            gbufferProjectionInverse,
            vec3(uv, depth),
            true
        );
        view_distance = min(length(view_pos), volume_far);
    }

    vec3 froxel_coord = vec3(
        uv,
        froxel_dist_to_z(view_distance, volume_far)
    );

    fog_transmittance = vec4(
        texture(fog_volume_integrated_transmittance_sampler, froxel_coord).rgb,
        1.0
    );
    fog_scattering = texture(fog_volume_integrated_light_sampler, froxel_coord).rgb;
#endif
}
