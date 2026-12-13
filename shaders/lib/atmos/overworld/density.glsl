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

#if !defined INCLUDE_FOG_OVERWORLD_DENSITY
#define INCLUDE_FOG_OVERWORLD_DENSITY

const float air_fog_volume_bottom = SEA_LEVEL - 24.0;
const float air_fog_volume_top = 320.0;
const vec2 air_fog_falloff_start
    = vec2(AIR_FOG_RAYLEIGH_FALLOFF_START, AIR_FOG_MIE_FALLOFF_START)
    + SEA_LEVEL;
const vec2 air_fog_falloff_half_life = max(
    vec2(AIR_FOG_RAYLEIGH_FALLOFF_HALF_LIFE, AIR_FOG_MIE_FALLOFF_HALF_LIFE),
    vec2(1.0)
);

float air_fog_mist_vertical_density(float world_height) {
    float height_above_sea = max(world_height - SEA_LEVEL, 0.0);
    float altitude = max(AIR_FOG_MIST_ALTITUDE, 1.0);
    float upper_fade = sqr(1.0 - linear_step(
        max(altitude - 15.0, 0.0), altitude, height_above_sea
    ));
    float vertical_falloff = exp(
        -0.01 * AIR_FOG_MIST_FALLOFF * height_above_sea
    );
    float lower_fade = linear_step(
        air_fog_volume_bottom, SEA_LEVEL, world_height
    );
    return vertical_falloff * upper_fade * lower_fade;
}

float air_fog_ozone_ground_density() {
#ifdef ALTERNATIVE_OZONE_CURVE
    float layer = max(0.0, 1.0 - abs(0.0 - 25.0) / 15.0);
    return OZONE_DENSITY * layer;
#else
    float o1 = 12.5;
    float o2 = 30.0 * exp(-sqr(18.0) / 80.0);
    float o3 = 75.0 * exp(-sqr(23.5) / 50.0);
    float o4 = 50.0 * exp(-sqr(30.0) / 150.0);
    return 7.428e-3 * OZONE_DENSITY * (o1 + o2 + o3 + o4);
#endif
}


float mist_value_noise_3d(vec3 position) {
    position = mod(position, 256.0);

    vec3 cell = floor(position);
    vec3 local = fract(position);
    local = local * local * (3.0 - 2.0 * local);

    vec2 atlas_position = (cell.xy + vec2(-97.0) * cell.z + local.xy) / 256.0;
    vec2 atlas_position_next
        = (cell.xy + vec2(-97.0) * (cell.z + 1.0) + local.xy) / 256.0;
    float slice = texture(noisetex, atlas_position).x;
    float slice_next = texture(noisetex, atlas_position_next).x;
    return mix(slice, slice_next, local.z);
}

float mist_volume_density(vec3 world_pos) {
    float height_above_sea = max(world_pos.y - SEA_LEVEL, 0.0);
    float altitude = max(AIR_FOG_MIST_ALTITUDE, 1.0);
    float upper_fade = sqr(1.0 - linear_step(
        max(altitude - 15.0, 0.0), altitude, height_above_sea
    ));
    float lower_fade = linear_step(
        air_fog_volume_bottom, SEA_LEVEL, world_pos.y
    );
    float vertical_falloff = exp(
        -0.01 * AIR_FOG_MIST_FALLOFF * height_above_sea
    );
    if (vertical_falloff * upper_fade * lower_fade <= 1e-3) {
        return 0.0;
    }

    vec3 wind = vec3(frameTimeCounter * 0.0216, 0.0, frameTimeCounter * 0.0108);
    vec3 p = world_pos * 0.03 + wind;
    float noise = mist_value_noise_3d(p)
        + 0.5 * mist_value_noise_3d(p * 2.0 + wind * pi);

    float bank = smoothstep(
        0.4, 0.7, noise * (1.0 / 1.5) - (1.0 - vertical_falloff) * 0.5
    );
    return bank * upper_fade * lower_fade;
}

vec4 air_fog_density(vec3 world_pos) {
    const vec2 mul = -rcp(air_fog_falloff_half_life);
    const vec2 add = -mul * air_fog_falloff_start;

    vec2 rayleigh_mie = exp2(min(world_pos.y * mul + add, vec2(0.0)));
    rayleigh_mie *= linear_step(
        air_fog_volume_bottom, SEA_LEVEL, world_pos.y
    );

    float mist = mist_volume_density(world_pos);

#ifdef AIR_FOG_CLOUDY_NOISE
    const vec3 wind = 0.0003 * vec3(1.0, 0.0, 0.7);

    float noise
        = texture(noisetex, 0.001 * world_pos.xz + wind.xz * frameTimeCounter)
              .w;

    rayleigh_mie.y *= 4.0 * sqr(noise);
#endif

    float ozone = air_fog_ozone_ground_density();

    return vec4(rayleigh_mie, mist, ozone) * (0.5 * OVERWORLD_FOG_INTENSITY);
}

#ifdef AIR_FOG_MIST_ADVANCED_SHADING
vec3 mist_light_transmittance(vec3 world_pos, vec3 mist_extinction_coeff) {
    const int steps = AIR_FOG_MIST_LIGHTING_STEPS;

    float light_elevation = light_dir.y;
    if (light_elevation <= 1e-3) return vec3(1.0);

    float height_above_sea = world_pos.y - SEA_LEVEL;
    float remaining_height = max(AIR_FOG_MIST_ALTITUDE - height_above_sea, 0.0);
    if (remaining_height <= 0.0) return vec3(1.0);

    float ray_length = min(
        remaining_height / max(light_elevation, 0.025),
        16.0 * AIR_FOG_MIST_ALTITUDE
    );
    float step_length = ray_length / float(steps);
    vec3 optical_depth = vec3(0.0);

    for (int i = 0; i < steps; ++i) {
        float distance_along_ray = (float(i) + 0.5) * step_length;
        vec3 sample_pos = world_pos + light_dir * distance_along_ray;
        float density = mist_volume_density(sample_pos)
            * (0.5 * OVERWORLD_FOG_INTENSITY);
        optical_depth += mist_extinction_coeff * (density * step_length);
    }

    return exp(-min(optical_depth, vec3(80.0)));
}
#endif

#endif // INCLUDE_FOG_OVERWORLD_DENSITY
