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

#if !defined INCLUDE_VERTEX_DISPLACEMENT
#define INCLUDE_VERTEX_DISPLACEMENT

#if !defined PROGRAM_GBUFFERS_TERRAIN \
    && !( \
        defined PROGRAM_SHADOW_FALLBACK || defined PROGRAM_SHADOW_SOLID \
        || defined PROGRAM_SHADOW_CUTOUT \
    )
#undef WIND_EFFECTS
#endif

#if !defined PROGRAM_GBUFFERS_WATER \
    && !(defined PROGRAM_SHADOW_FALLBACK || defined PROGRAM_SHADOW_WATER)
#undef WATER_DISPLACEMENT
#endif


#ifdef WIND_EFFECTS
#include "/lib/atmos/overworld/weather.glsl"
#endif

#include "/lib/util/spaceConversion.glsl"

#ifdef IS_IRIS
uniform vec3 eyePosition;
#else
#define eyePosition cameraPosition
#endif



float gerstner_wave(
    vec2 coord,
    vec2 wave_dir,
    float t,
    float noise,
    float wavelength
) {
    // Gerstner wave function from Belmu in #snippets, modified
    const float g = 9.8;

    float k = tau / wavelength;
    float w = sqrt(g * k);

    float x = w * t - k * (dot(wave_dir, coord) + noise);

    return sqr(sin(x) * 0.5 + 0.5);
}

void water_waves_setup(
    bool flowing_water,
    vec2 flow_dir,
    out vec2 wave_dir,
    out mat2 wave_rot,
    out float t
) {
    const float wave_speed_still = 0.5 * WATER_WAVE_SPEED_STILL;
    const float wave_speed_flowing = 0.7 * WATER_WAVE_SPEED_FLOWING;
    const float wave_angle = 30.0 * degree;

    t = (flowing_water ? wave_speed_flowing : wave_speed_still)
        * frameTimeCounter;

    wave_dir
        = flowing_water ? flow_dir : vec2(cos(wave_angle), sin(wave_angle));
    wave_rot = flowing_water
        ? mat2(1.0)
        : mat2(
              cos(golden_angle),
              sin(golden_angle),
              -sin(golden_angle),
              cos(golden_angle)
          );
}

float get_water_height(vec2 coord, vec2 wave_dir, mat2 wave_rot, float t) {
    // Parameters

    // Gerstner waves
    const float wave_frequency = 0.7 * WATER_WAVE_FREQUENCY;
    const float persistence = 0.5 * WATER_WAVE_PERSISTENCE;
    const float lacunarity = 1.7 * WATER_WAVE_LACUNARITY;

    // Noise
    const float noise_frequency = 0.007;
    const float noise_strength = 2.0;

    // Height variation
    const float height_variation_frequency = 0.001;
    const float min_height = 0.4;
    const float height_variation_scale = 2.0;
    const float height_variation_offset = -0.5;
    const float height_variation_scroll_speed = 0.1;

    // Reciprical of sum of amplitudes of all waves
    // This is a geometric series with initial value of 1 and common ratio of
    // `persistence`
    const float amplitude_normalization_factor = (1.0 - persistence)
        / (1.0 - pow(persistence, float(WATER_WAVE_ITERATIONS)));

    // Sample noise textures first (latency hiding)

    float[WATER_WAVE_ITERATIONS] wave_noise;
    vec2 noise_coord = (coord + vec2(0.0, 0.25 * t)) * noise_frequency;
    for (uint i = 0u; i < WATER_WAVE_ITERATIONS; ++i) {
        wave_noise[i] = texture(noisetex, noise_coord).y;
        noise_coord *= 2.5;
    }

#ifdef WATER_WAVES_HEIGHT_VARIATION
    float height_variation_noise
        = texture(
              noisetex,
              (coord + vec2(0.0, height_variation_scroll_speed * t))
                  * height_variation_frequency
        )
              .y;
#endif

    // Calculate wave height

    float height = 0.0;
    float amplitude_sum = 0.0;

    float wave_length = 1.0;
    float amplitude = 1.0;
    float frequency = wave_frequency;

    for (uint i = 0u; i < WATER_WAVE_ITERATIONS; ++i) {
        height += gerstner_wave(
                      coord * frequency,
                      wave_dir,
                      t,
                      wave_noise[i] * noise_strength,
                      wave_length
                  )
            * amplitude;

        amplitude *= persistence;
        frequency *= lacunarity;
        wave_length *= 1.5;

        wave_dir *= wave_rot;
    }

#ifdef WATER_WAVES_HEIGHT_VARIATION
    height *= max(
        min_height,
        height_variation_noise * height_variation_scale
            + height_variation_offset
    );
#endif

    return height * amplitude_normalization_factor;
}

vec3 get_water_normal(
    vec3 world_pos,
    vec3 flat_normal,
    vec2 coord,
    vec2 flow_dir,
    float skylight,
    bool flowing_water
) {
    vec2 wave_dir;
    mat2 wave_rot;
    float t;
    water_waves_setup(flowing_water, flow_dir, wave_dir, wave_rot, t);

    const float h = 0.1;
    float wave0 = get_water_height(coord, wave_dir, wave_rot, t);
    float wave1 = get_water_height(coord + vec2(h, 0.0), wave_dir, wave_rot, t);
    float wave2 = get_water_height(coord + vec2(0.0, h), wave_dir, wave_rot, t);

#if defined WORLD_OVERWORLD
    float normal_influence = flowing_water
        ? 0.1
        : mix(0.01, 0.04 + 0.15 * rainStrength, dampen(skylight));
#else
    float normal_influence = 0.04;
#endif
    normal_influence *= smoothstep(
        0.0,
        0.15,
        abs(dot(flat_normal, normalize(world_pos - cameraPosition)))
    ); // prevent noise when looking horizontally
    normal_influence *= WATER_WAVE_STRENGTH;

    vec3 normal = vec3(wave1 - wave0, wave2 - wave0, h);
    normal.xy *= normal_influence;

    return normalize(normal);
}

vec2 get_water_parallax_coord(
    vec3 tangent_dir,
    vec2 coord,
    vec2 flow_dir,
    bool flowing_water
) {
    const int step_count = 4;
    const float parallax_depth = 0.2;

    vec2 wave_dir;
    mat2 wave_rot;
    float t;
    water_waves_setup(flowing_water, flow_dir, wave_dir, wave_rot, t);

    vec2 ray_step = tangent_dir.xy * rcp(-tangent_dir.z) * parallax_depth
        * rcp(float(step_count));

    float depth_value = get_water_height(coord, wave_dir, wave_rot, t);
    float depth_march = 0.0;
    float depth_previous;

    while (depth_march < depth_value) {
        coord += ray_step;
        depth_previous = depth_value;
        depth_value = get_water_height(coord, wave_dir, wave_rot, t);
        depth_march += rcp(float(step_count));
    }

    // Interpolation step

    float depth_before = depth_previous - depth_march + rcp(float(step_count));
    float depth_after = depth_value - depth_march;

    return mix(
        coord,
        coord - ray_step,
        depth_after / (depth_after - depth_before)
    );
}


#ifdef WATER_DISPLACEMENT

float get_water_displacement(vec3 world_pos, float skylight) {
    const float wave_frequency = 0.3 * WATER_WAVE_FREQUENCY;
    const float wave_speed = 0.37 * WATER_WAVE_SPEED_STILL;
    const float wave_angle = 30.0 * degree;
    const float wavelength = 1.0;
    const vec2 wave_dir = vec2(cos(wave_angle), sin(wave_angle));

    float wave = gerstner_wave(
        world_pos.xy * wave_frequency,
        wave_dir,
        frameTimeCounter * wave_speed,
        0.0,
        wavelength
    );
    wave = (wave * 0.05 - 0.025) * (skylight * 0.9 + 0.1);

#ifdef LOD_MOD_ACTIVE
    // Attenuate displacement towards the edge of the render distance, to
    // prevent seam between vanilla and LoD terrain
    float fade = cubic_length(world_pos.xz - cameraPosition.xz) / far;

    wave *= exp2(-8.0 * cube(fade));
    ;
#endif

    return wave;
}
#endif

#ifdef WIND_EFFECTS
vec3 get_wind_displacement(
    vec3 world_pos,
    float wind_speed,
    float wind_strength,
    bool is_tall_plant_top_vertex
) {
    const float wind_angle = 30.0 * degree;
    const vec2 wind_dir = vec2(cos(wind_angle), sin(wind_angle));

#if defined WORLD_OVERWORLD
    // Adjust wind strength based on weather windiness
    float windiness = weather_wind();
    wind_strength *= 0.5 + windiness;
#endif

    float t = wind_speed * frameTimeCounter;

    float gust_amount
        = texture(noisetex, 0.05 * (world_pos.xz + wind_dir * t)).y;
    gust_amount *= gust_amount;

    vec3 gust = vec3(wind_dir * gust_amount, 0.1 * gust_amount).xzy;

    world_pos = 32.0 * world_pos + 3.0 * t
        + vec3(0.0, golden_angle, 2.0 * golden_angle);
    vec3 wobble = sin(world_pos) + 0.5 * sin(2.0 * world_pos)
        + 0.25 * sin(4.0 * world_pos);

    if (is_tall_plant_top_vertex) {
        gust *= 2.0;
        wobble *= 0.5;
    }

    return wind_strength * (gust + 0.1 * wobble);
}
#endif

vec3 animate_vertex(
    vec3 world_pos,
    bool is_top_vertex,
    float skylight,
    uint material_mask
) {
    float wind_speed = 0.3;
    float wind_strength = sqr(skylight) * (0.25 + 0.66 * rainStrength);

    // Displace plants close to the player
    vec3 to_player = eyePosition - world_pos;
    vec3 player_displacement
        = vec3(
              -6.0 * to_player.xz
                  * exp2(-length(to_player * vec3(6.0, 2.0, 6.0))),
              0.0
        )
              .xzy;

    switch (material_mask) {
#ifdef WATER_DISPLACEMENT
        case MATERIAL_WATER:
            world_pos.y += get_water_displacement(world_pos, skylight);
            return world_pos;
#endif

#ifdef WIND_EFFECTS
        case MATERIAL_SMALL_PLANTS:
        case MATERIAL_OPEN_EYEBLOSSOM:
            return world_pos
                + (get_wind_displacement(
                       world_pos,
                       wind_speed,
                       wind_strength,
                       false
                   )
                   + player_displacement)
                * float(is_top_vertex);

        case MATERIAL_TALL_PLANTS_LOWER:
            return world_pos
                + (get_wind_displacement(
                       world_pos,
                       wind_speed,
                       wind_strength,
                       false
                   )
                   + player_displacement)
                * float(is_top_vertex);

        case MATERIAL_TALL_PLANTS_UPPER:
            return world_pos
                + (get_wind_displacement(
                       world_pos,
                       wind_speed,
                       wind_strength,
                       is_top_vertex
                   )
                   + player_displacement);
#endif

#ifdef WIND_EFFECTS
        case MATERIAL_LEAVES:
            return world_pos
                + get_wind_displacement(
                       world_pos,
                       wind_speed,
                       wind_strength * 0.5,
                       false
                );
#endif

        default:
            return world_pos;
    }
}

#endif // INCLUDE_VERTEX_DISPLACEMENT
