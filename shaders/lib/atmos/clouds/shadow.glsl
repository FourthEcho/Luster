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

#if !defined INCLUDE_CLOUDS_SHADOWS
#define INCLUDE_CLOUDS_SHADOWS

#include "/lib/atmos/clouds/core.glsl"
#include "/lib/util/bicubic.glsl"

const ivec2 cloud_shadow_res = ivec2(512);

const float cloud_shadow_extent = 256.0 / (CLOUDS_SCALE / 10.0);

vec2 shadow_view_to_cloud_shadow_space(vec3 shadow_view_pos) {
    vec2 cloud_shadow_pos = shadow_view_pos.xy / cloud_shadow_extent;
    cloud_shadow_pos /= 1.0 + length(cloud_shadow_pos);
    cloud_shadow_pos = cloud_shadow_pos * 0.5 + 0.5;

    return cloud_shadow_pos;
}

vec2 project_cloud_shadow_map(vec3 scene_pos) {
    return shadow_view_to_cloud_shadow_space(
        transform(shadowModelView, scene_pos)
    );
}

vec3 unproject_cloud_shadow_map(vec2 cloud_shadow_pos) {
    cloud_shadow_pos = cloud_shadow_pos * 2.0 - 1.0;
    cloud_shadow_pos /= sign(1.0 - length(cloud_shadow_pos))
        * max(abs(1.0 - length(cloud_shadow_pos)), 1e-4);

    vec3 shadow_view_pos = vec3(cloud_shadow_pos * cloud_shadow_extent, 1.0);

    return transform(shadowModelViewInverse, shadow_view_pos);
}

float get_cloud_shadows(sampler2D cloud_shadow_map, vec3 scene_pos) {
#ifndef CLOUD_SHADOWS
    return 1.0;
#else
    vec2 cloud_shadow_pos = project_cloud_shadow_map(scene_pos)
        * vec2(cloud_shadow_res) / vec2(textureSize(cloud_shadow_map, 0));

    if (clamp01(cloud_shadow_pos) != cloud_shadow_pos) {
        return 1.0;
    }

    // fade out cloud shadows when:
    //  - the fragment is above the cloud layer
    //  - the sun is near the horizon
    float r = planet_radius
        + (scene_pos.y + eyeAltitude - SEA_LEVEL) * CLOUDS_SCALE;
    float altitude_fraction
        = linear_step(clouds_cumulus_radius, clouds_cumulus_top_radius, r);
    float cloud_shadow_fade = smoothstep(0.05, 0.15, light_dir.y)
        * clamp01(1.0 - altitude_fraction);

    if (cloud_shadow_fade <= 0.0) {
        return 1.0;
    }

    float cloud_shadow = bicubic_filter(cloud_shadow_map, cloud_shadow_pos).x;
    cloud_shadow = cloud_shadow * cloud_shadow_fade + (1.0 - cloud_shadow_fade);
    const float cloud_shadows_intensity = 0.8;

    return cloud_shadow * cloud_shadows_intensity
        + (1.0 - cloud_shadows_intensity);
#endif
}

#if defined PROGRAM_PREPARE && defined CLOUD_SHADOWS

vec2 render_cloud_shadow_map(vec2 uv) {
    // Transform position from scene-space to clouds-space
    vec3 ray_origin = unproject_cloud_shadow_map(uv);
    ray_origin = vec3(ray_origin.xz, ray_origin.y + eyeAltitude - SEA_LEVEL).xzy
            * CLOUDS_SCALE
        + vec3(0.0, planet_radius, 0.0);

    vec3 pos;
    float t, density, extinction_coeff;
    float shadow = 1.0;
    float shadow_cumulus_only = 1.0;
    float distance_fade;
    float distance_fade_strength = 0.00000001 * pulse(light_dir.y, -0.01, 0.2);

#ifdef CLOUDS_CUMULUS
    extinction_coeff = 0.25 * clouds_params.l0_extinction_coeff;
    t = intersect_sphere(
            ray_origin,
            light_dir,
            clouds_cumulus_radius + 0.25 * clouds_cumulus_thickness
    )
            .y;
    pos = ray_origin + light_dir * t;
    distance_fade = exp2(-distance_fade_strength * length(pos.xz));
    density = clouds_cumulus_density(pos);
    shadow *= exp(
        -1.00 * distance_fade * extinction_coeff * clouds_cumulus_thickness
        * rcp(abs(light_dir.y) + eps) * density
    );
    shadow_cumulus_only = shadow;
#endif

#ifdef CLOUDS_ALTOCUMULUS
    extinction_coeff = mix(0.05, 0.1, day_factor) * CLOUDS_ALTOCUMULUS_DENSITY
        * (1.0 - 0.33 * rainStrength);
    t = intersect_sphere(
            ray_origin,
            light_dir,
            clouds_altocumulus_radius + 0.5 * clouds_altocumulus_thickness
    )
            .y;
    pos = ray_origin + light_dir * t;
    distance_fade = exp2(-distance_fade_strength * length(pos.xz));
    density = clouds_altocumulus_density(pos);
    shadow *= exp(
        -1.00 * distance_fade * extinction_coeff * clouds_altocumulus_thickness
        * rcp(abs(light_dir.y) + eps) * density
    );
#endif

#ifdef CLOUDS_CIRRUS
    t = intersect_sphere(ray_origin, light_dir, clouds_cirrus_radius).y;
    pos = ray_origin + light_dir * t;
    distance_fade = exp2(-distance_fade_strength * length(pos.xz));
    density = clouds_cirrus_density(pos.xz, 0.5);
    shadow *= exp(-1.00 * distance_fade * clouds_cirrus_extinction_coeff
                  * clouds_cirrus_thickness * rcp(abs(light_dir.y) + eps)
                  * density)
            * 0.5
        + 0.5;
#endif

    return vec2(shadow, shadow_cumulus_only);
}
#endif
#if (defined PROGRAM_DEFERRED0 || defined PROGRAM_DEFERRED1) && !defined INCLUDE_SKY_CREPUSCULAR_RAYS
#define INCLUDE_SKY_CREPUSCULAR_RAYS

#include "/lib/util/lodMod.glsl"


vec4 draw_crepuscular_rays(
    sampler2D cloud_shadow_map,
    vec3 ray_direction_world,
    bool is_terrain,
    float dither
) {
    const uint step_count_horizon = CREPUSCULAR_RAYS_STEPS_HORIZON;
    const uint step_count_zenith = CREPUSCULAR_RAYS_STEPS_ZENITH;
    const float max_ray_length = 4096.0 / (CLOUDS_SCALE / 10.0);
#if defined RENDER_BELOW_HORIZON || defined PLANET_SURFACE_PROXY
    // Stop the ray volume at the planet surface so below-horizon rays don't
    // accumulate crepuscular light through the ground.
    const float volume_inner_radius = planet_radius;
#else
    // Allow volume to extend indefinitely into planet
    const float volume_inner_radius = 1.0;
#endif
    const float volume_outer_radius
        = clouds_cumulus_radius + clouds_cumulus_thickness * 0.5;
    vec3 extinction_coeff = 2.0 * dampen(clouds_params.crepuscular_rays_amount)
        * (50.0 * air_rayleigh_coefficient + 400.0 * air_mie_coefficient)
        * (CLOUDS_SCALE / 10.0);

    const float underground_light_fade_distance = 100.0;

    uint step_count = uint(
        mix(step_count_horizon,
            step_count_zenith,
            dampen(abs(ray_direction_world.y)))
    );

    // Calculate ray start and ray end

    float r = planet_radius + (eyeAltitude - SEA_LEVEL) * CLOUDS_SCALE;
    vec2 dists = intersect_spherical_shell(
                     ray_direction_world.y,
                     r,
                     volume_inner_radius,
                     volume_outer_radius
                 )
        * rcp(CLOUDS_SCALE);
    if (dists.y < 0.0 || is_terrain) {
        return vec4(vec3(0.0), 1.0);
    }

    float ray_length = clamp(dists.y - dists.x, 0.0, max_ray_length);
    float step_length = ray_length * rcp(float(step_count));

    // Transform to shadow view space

    vec3 ray_direction_shadow = mat3(shadowModelView) * ray_direction_world;
    vec3 ray_origin_shadow
        = shadowModelView[3].xyz + ray_direction_shadow * dists.x;
    vec3 ray_step_shadow = ray_direction_shadow * step_length;

    vec3 ray_origin_world
        = vec3(0.0, planet_radius, 0.0) + ray_direction_world * dists.x;
    vec3 ray_step_planet = ray_direction_world * step_length;

    // Raymarching loop

    vec3 scattering_coeff = extinction_coeff;
    vec3 step_optical_depth = extinction_coeff * step_length;
    vec3 step_transmittance = exp2(-step_optical_depth * 1.44269504);

    vec3 scattering = vec3(0.0);
    vec3 transmittance = vec3(1.0);

    for (uint i = 0u; i < step_count; ++i) {
        vec3 ray_position_planet
            = ray_origin_world + ray_step_planet * (float(i) + dither);
        vec3 ray_position_shadow
            = ray_origin_shadow + ray_step_shadow * (float(i) + dither);

        float d = step_length * (float(i) + dither);

        float cloud_shadow = dot(
            texture(
                cloud_shadow_map,
                shadow_view_to_cloud_shadow_space(ray_position_shadow)

            )
                .xy,
            vec2(0.5)
        );
        float a = linear_step(
            sqr(planet_radius - underground_light_fade_distance),
            sqr(planet_radius),
            length_squared(ray_position_planet)
        );
        float b = 1.0 - exp2(-0.002 * d);

        scattering += cube(cloud_shadow) * transmittance * a * b;
        transmittance *= step_transmittance;
    }

    // Lighting

    vec3 light_color
        = sunlight_color * atmosphere_transmittance(light_dir.y, planet_radius);
    light_color = atmosphere_post_processing(light_color);
    light_color *= sunAngle > 0.5 ? moon_color : sun_color;

    vec3 step_transmitted_fraction
        = (1.0 - step_transmittance) / max(step_optical_depth, eps);

    float LoV = dot(ray_direction_world, light_dir);

    float forwards = henyey_greenstein_phase(LoV, 0.5);

    float phase = mix(0.5, 1.5, time_sunrise + time_sunset)
            * forwards // forwards lobe
        + 0.5 * henyey_greenstein_phase(LoV, -0.2); // backwards lobe

    // crepuscular_rays_amount already scales the extinction coefficient above;
    // multiplying it into the scattering again squares the effect and makes the
    // rays vanish in all but the most humid weather.
    scattering *= scattering_coeff * step_transmitted_fraction * light_color
        * step_length;
    scattering *= (6.0 * CREPUSCULAR_RAYS_INTENSITY) * phase;
    transmittance
        = mix(vec3(1.0), transmittance, clouds_params.crepuscular_rays_amount);

    return vec4(scattering, 1.0);
}

#endif // INCLUDE_SKY_CREPUSCULAR_RAYS

#endif // INCLUDE_CLOUDS_SHADOWS
