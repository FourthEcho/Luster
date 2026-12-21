#version 430 compatibility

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

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;
// Iris parses workGroups as literal integers. Keep in sync with FOG_VOL_RES (250, 128, 61).
const ivec3 workGroups = ivec3(32, 16, 1);

const ivec3 FOG_VOL_RES = ivec3(250, 128, 61);

uniform sampler3D fog_volume_light_a_sampler;
uniform sampler3D fog_volume_light_b_sampler;
uniform sampler3D fog_volume_extinction_a_sampler;
uniform sampler3D fog_volume_extinction_b_sampler;

layout(r11f_g11f_b10f) writeonly uniform image3D fog_volume_integrated_light;
layout(r11f_g11f_b10f) writeonly uniform image3D fog_volume_integrated_transmittance;

uniform float far;
uniform int isEyeInWater;
uniform int frameCounter;

float froxel_z_to_dist(float z, float max_dist) {
    float z2 = z * z;
    float z4 = z2 * z2;
    return z4 * z4 * max_dist;
}

void main() {
    ivec2 xy = ivec2(gl_GlobalInvocationID.xy);
    if (xy.x >= FOG_VOL_RES.x || xy.y >= FOG_VOL_RES.y) {
        return;
    }

    bool read_a = (frameCounter & 1) == 0;
    float inv_z = 1.0 / float(FOG_VOL_RES.z);
    float volume_far = isEyeInWater == 1 ? min(far, 50.0) : far;

    vec3 acc_light = vec3(0.0);
    vec3 acc_trans = vec3(1.0);
    float z_prev = 0.0;

    for (int z = 0; z < FOG_VOL_RES.z; ++z) {
        float z_next = froxel_z_to_dist(float(z + 1) * inv_z, volume_far);
        float ray_length = max(z_next - z_prev, 1e-4);
        z_prev = z_next;

        ivec3 froxel = ivec3(xy, z);
        vec3 scatter = read_a
            ? texelFetch(fog_volume_light_a_sampler, froxel, 0).rgb
            : texelFetch(fog_volume_light_b_sampler, froxel, 0).rgb;
        vec3 ext = read_a
            ? texelFetch(fog_volume_extinction_a_sampler, froxel, 0).rgb
            : texelFetch(fog_volume_extinction_b_sampler, froxel, 0).rgb;

        vec3 slice_ext = max(ext * ray_length, vec3(0.0));
        vec3 slice_trans = exp2(-slice_ext * 1.44269504);

        // Stable (1 - exp(-x)) / x evaluation, including the x -> 0 limit.
        vec3 slice_integral;
        for (int channel = 0; channel < 3; ++channel) {
            float optical_depth = slice_ext[channel];
            slice_integral[channel] = optical_depth < 1e-3
                ? 1.0 - 0.5 * optical_depth + optical_depth * optical_depth / 6.0
                : (1.0 - slice_trans[channel]) / optical_depth;
        }
        vec3 slice_scatter = scatter * ray_length * slice_integral;

        acc_light += acc_trans * acc_trans * slice_scatter;
        acc_trans *= slice_trans;

        imageStore(
            fog_volume_integrated_light,
            froxel,
            vec4(max(acc_light, vec3(0.0)), 1.0)
        );
        imageStore(
            fog_volume_integrated_transmittance,
            froxel,
            vec4(clamp(acc_trans, 0.0, 1.0), 1.0)
        );
    }
}
