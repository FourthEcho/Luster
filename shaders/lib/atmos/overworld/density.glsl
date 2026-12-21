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

#include "/lib/offset/random.glsl"

uniform float mist_sea_level_bias;

const float air_fog_volume_bottom = SEA_LEVEL - 24.0;
const float air_fog_volume_top = 320.0;
const vec2 air_fog_falloff_start
    = vec2(AIR_FOG_RAYLEIGH_FALLOFF_START, AIR_FOG_MIE_FALLOFF_START)
    + SEA_LEVEL;
const vec2 air_fog_falloff_half_life = max(
    vec2(AIR_FOG_RAYLEIGH_FALLOFF_HALF_LIFE, AIR_FOG_MIE_FALLOFF_HALF_LIFE),
    vec2(1.0)
);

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
    vec3 cell = floor(position);
    vec3 local = fract(position);
    vec3 u = local * local * (3.0 - 2.0 * local);

    float n000 = hash1(cell + vec3(0.0, 0.0, 0.0));
    float n100 = hash1(cell + vec3(1.0, 0.0, 0.0));
    float n010 = hash1(cell + vec3(0.0, 1.0, 0.0));
    float n110 = hash1(cell + vec3(1.0, 1.0, 0.0));
    float n001 = hash1(cell + vec3(0.0, 0.0, 1.0));
    float n101 = hash1(cell + vec3(1.0, 0.0, 1.0));
    float n011 = hash1(cell + vec3(0.0, 1.0, 1.0));
    float n111 = hash1(cell + vec3(1.0, 1.0, 1.0));

    float nx00 = mix(n000, n100, u.x);
    float nx10 = mix(n010, n110, u.x);
    float nx01 = mix(n001, n101, u.x);
    float nx11 = mix(n011, n111, u.x);

    float nxy0 = mix(nx00, nx10, u.y);
    float nxy1 = mix(nx01, nx11, u.y);

    return mix(nxy0, nxy1, u.z);
}

float mist_volume_density(vec3 world_pos, float mist_activity) {
#ifdef USE_DESERT_SANDSTORM
    float density_activity = max(mist_activity, desert_sandstorm * 12.0);
#else
    float density_activity = mist_activity;
#endif
    if (density_activity <= 1e-5) {
        return 0.0;
    }

    float sea_level = SEA_LEVEL + mist_sea_level_bias;
    float height_above_sea = max(world_pos.y - sea_level, 0.0);
    float altitude = max(AIR_FOG_MIST_ALTITUDE, 1.0);
    float upper_fade = sqr(1.0 - linear_step(
        max(altitude - 15.0, 0.0) + mist_sea_level_bias,
        altitude + mist_sea_level_bias,
        world_pos.y
    ));
    float vertical_falloff = exp(
        -0.01 * AIR_FOG_MIST_FALLOFF * height_above_sea
    );

    vec3 wind = vec3(frameTimeCounter * 0.0216, 0.0, frameTimeCounter * 0.0108);
    float noise = mist_value_noise_3d(world_pos * 0.03 + wind)
        + 0.5 * mist_value_noise_3d(world_pos * 0.06 + wind * pi);

#ifdef USE_DESERT_SANDSTORM
    if (desert_sandstorm > 0.1) {
        // Dust bodies: extra high-frequency octave.
        noise += cubic_smooth(
                     mist_value_noise_3d(
                         world_pos * 0.08 + wind * sqr(pi)
                     )
                 ) * 0.3 * desert_sandstorm;
    }
#endif

    float bank = smoothstep(
        0.4, 0.7, noise * (1.0 / 1.5) - (1.0 - vertical_falloff) * 0.5
    );
    return bank * upper_fade * density_activity;
}

vec4 air_fog_density(vec3 world_pos, float mist_activity) {
    const vec2 mul = -rcp(air_fog_falloff_half_life);
    vec2 add = -mul * (air_fog_falloff_start + mist_sea_level_bias);

    vec2 rayleigh_mie = exp2(min(world_pos.y * mul + add, vec2(0.0)));
    rayleigh_mie *= linear_step(
        air_fog_volume_bottom, SEA_LEVEL, world_pos.y
    );

    float mist = mist_volume_density(world_pos, mist_activity);

    float ozone = air_fog_ozone_ground_density();

    return vec4(
        rayleigh_mie * (0.5 * OVERWORLD_FOG_INTENSITY),
        mist,
        ozone * (0.5 * OVERWORLD_FOG_INTENSITY)
    );
}

#ifdef AIR_FOG_MIST_ADVANCED_SHADING
float mist_light_od(vec3 world_pos, float mist_activity) {
    const float step_size = 12.0;
    const int steps = AIR_FOG_MIST_LIGHTING_STEPS;
    float od = 0.0;

    for (int i = 0; i < steps; ++i, world_pos += light_dir * step_size) {
        if (world_pos.y > max(AIR_FOG_MIST_ALTITUDE, 1.0) + mist_sea_level_bias || world_pos.y < -64.0) {
            continue;
        }
        float density = mist_volume_density(world_pos, mist_activity);
        if (density <= 0.0) {
            continue;
        }
        od += density * step_size;
    }

    return od;
}
#endif

#endif // INCLUDE_FOG_OVERWORLD_DENSITY
