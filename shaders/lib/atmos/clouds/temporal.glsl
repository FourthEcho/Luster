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

#if !defined INCLUDE_CLOUDS_TEMPORAL_LIB
#define INCLUDE_CLOUDS_TEMPORAL_LIB

float texture_min_4x4(sampler2D s, vec2 coord) {
    vec2 pixel_size = rcp(textureSize(s, 0).xy);

    vec4 samples_0 = textureGather(
        s,
        coord + vec2(2.0 * pixel_size.x, 2.0 * pixel_size.y)
    );
    vec4 samples_1 = textureGather(
        s,
        coord + vec2(-2.0 * pixel_size.x, 2.0 * pixel_size.y)
    );
    vec4 samples_2 = textureGather(
        s,
        coord + vec2(2.0 * pixel_size.x, -2.0 * pixel_size.y)
    );
    vec4 samples_3 = textureGather(
        s,
        coord + vec2(-2.0 * pixel_size.x, -2.0 * pixel_size.y)
    );

    return min(
        min(min_of(samples_0), min_of(samples_1)),
        min(min_of(samples_2), min_of(samples_3))
    );
}

#if defined(WORLD_OVERWORLD)
vec3 reproject_clouds(vec2 uv, float distance_to_cloud) {
    const float planet_radius = 6371e3;
    const float clouds_cumulus_radius = planet_radius + CLOUDS_CUMULUS_ALTITUDE;
    const float clouds_altocumulus_radius
        = planet_radius + CLOUDS_ALTOCUMULUS_ALTITUDE;
    const float clouds_cirrus_radius = planet_radius + CLOUDS_CIRRUS_ALTITUDE;
    const float clouds_cumulus_wind_angle = CLOUDS_CUMULUS_WIND_ANGLE * degree;
    const float clouds_altocumulus_wind_angle
        = CLOUDS_ALTOCUMULUS_WIND_ANGLE * degree;
    const float clouds_cirrus_wind_angle = CLOUDS_CIRRUS_WIND_ANGLE * degree;

    // The volume noise drifts by (t, 0.4·t) in a domain that is rotated by
    // -wind_angle and scaled by vol_cumulus_scale. Reprojection must undo that
    // exact motion, otherwise TAA smears the cloud history.
    const vec2 cumulus_wind = vec2(1.0, 0.4)
        * (0.003 * CLOUDS_CUMULUS_WIND_SPEED / 25.0)
        / (15e-5 * CLOUDS_CUMULUS_SIZE
           * (CLOUDS_CUMULUS_ALTITUDE / 800.0));
    const vec3 clouds_cumulus_velocity = vec3(
        cos(clouds_cumulus_wind_angle) * cumulus_wind.x
            - sin(clouds_cumulus_wind_angle) * cumulus_wind.y,
        0.0,
        sin(clouds_cumulus_wind_angle) * cumulus_wind.x
            + cos(clouds_cumulus_wind_angle) * cumulus_wind.y
    );
    const vec3 clouds_altocumulus_velocity = CLOUDS_ALTOCUMULUS_WIND_SPEED
        * vec3(cos(clouds_altocumulus_wind_angle),
               0.0,
               sin(clouds_altocumulus_wind_angle));
    const vec3 clouds_cirrus_velocity = CLOUDS_CIRRUS_WIND_SPEED
        * vec3(cos(clouds_cirrus_wind_angle),
               0.0,
               sin(clouds_cirrus_wind_angle));

    vec3 view_pos = screen_to_view_space(vec3(uv, 1.0), false, false);
    vec3 scene_pos = view_to_scene_space(view_pos);
    vec3 world_dir = normalize(scene_pos - gbufferModelViewInverse[3].xyz);

    vec3 cloud_pos
        = world_dir * distance_to_cloud + gbufferModelViewInverse[3].xyz;

    // Work out which layer this cloud belongs to
    vec3 velocity;
    vec3 air_cloud_pos
        = vec3(
              0.0,
              CLOUDS_SCALE * (eyeAltitude - SEA_LEVEL) + planet_radius,
              0.0
          )
        + CLOUDS_SCALE * cloud_pos;
    float r = length(air_cloud_pos);

    if (r < clouds_altocumulus_radius) {
        velocity = clouds_cumulus_velocity;
    } else if (r < clouds_cirrus_radius) {
        velocity = clouds_altocumulus_velocity;
    } else {
        velocity = clouds_cirrus_velocity;
    }

    cloud_pos += velocity * frameTime * rcp(CLOUDS_SCALE)
        * float(daylight_cycle_enabled);

    return reproject_scene_space(cloud_pos, false, false);
}
#else
vec3 reproject_clouds(vec2 uv, float distance_to_cloud) {
    const float planet_radius = 6371e3;
    const float clouds_cumulus_radius = planet_radius + CLOUDS_CUMULUS_ALTITUDE;
    const float clouds_altocumulus_radius
        = planet_radius + CLOUDS_ALTOCUMULUS_ALTITUDE;
    const float clouds_cirrus_radius = planet_radius + CLOUDS_CIRRUS_ALTITUDE;
    const float clouds_cumulus_wind_angle = CLOUDS_CUMULUS_WIND_ANGLE * degree;
    const float clouds_altocumulus_wind_angle
        = CLOUDS_ALTOCUMULUS_WIND_ANGLE * degree;
    const float clouds_cirrus_wind_angle = CLOUDS_CIRRUS_WIND_ANGLE * degree;
    const vec3 clouds_cumulus_velocity = CLOUDS_CUMULUS_WIND_SPEED
        * vec3(cos(clouds_cumulus_wind_angle),
               0.0,
               sin(clouds_cumulus_wind_angle));
    const vec3 clouds_altocumulus_velocity = CLOUDS_ALTOCUMULUS_WIND_SPEED
        * vec3(cos(clouds_altocumulus_wind_angle),
               0.0,
               sin(clouds_altocumulus_wind_angle));
    const vec3 clouds_cirrus_velocity = CLOUDS_CIRRUS_WIND_SPEED
        * vec3(cos(clouds_cirrus_wind_angle),
               0.0,
               sin(clouds_cirrus_wind_angle));

    vec3 view_pos = screen_to_view_space(vec3(uv, 1.0), false, false);
    vec3 scene_pos = view_to_scene_space(view_pos);
    vec3 world_dir = normalize(scene_pos - gbufferModelViewInverse[3].xyz);

    vec3 cloud_pos
        = world_dir * distance_to_cloud + gbufferModelViewInverse[3].xyz;

    // Work out which layer this cloud belongs to
    vec3 velocity;
    vec3 air_cloud_pos
        = vec3(
              0.0,
              CLOUDS_SCALE * (eyeAltitude - SEA_LEVEL) + planet_radius,
              0.0
          )
        + CLOUDS_SCALE * cloud_pos;
    float r = length(air_cloud_pos);

    if (r < clouds_altocumulus_radius) {
        velocity = clouds_cumulus_velocity;
    } else if (r < clouds_cirrus_radius) {
        velocity = clouds_altocumulus_velocity;
    } else {
        velocity = clouds_cirrus_velocity;
    }

    cloud_pos += velocity * frameTime * rcp(CLOUDS_SCALE)
        * float(daylight_cycle_enabled);

    return reproject_scene_space(cloud_pos, false, false);
}
#endif

#endif // INCLUDE_CLOUDS_TEMPORAL_LIB
