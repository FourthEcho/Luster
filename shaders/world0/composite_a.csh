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

#include "/lib/global.glsl"
#include "/lib/util/color.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/phaseFunctions.glsl"
#include "/lib/util/spaceConversion.glsl"
#include "/lib/atmos/air/constants.glsl"

layout(local_size_x = 8, local_size_y = 8, local_size_z = 4) in;
// Iris parses workGroups as literal integers. Keep in sync with FOG_VOL_RES (250, 128, 61).
const ivec3 workGroups = ivec3(32, 16, 16);

const ivec3 FOG_VOL_RES = ivec3(250, 128, 61);

layout(rgba16f) writeonly uniform image3D fog_volume_light_a;
layout(rgba16f) writeonly uniform image3D fog_volume_light_b;
layout(rgba16f) writeonly uniform image3D fog_volume_extinction_a;
layout(rgba16f) writeonly uniform image3D fog_volume_extinction_b;

uniform sampler3D fog_volume_light_a_sampler;
uniform sampler3D fog_volume_light_b_sampler;
uniform sampler3D fog_volume_extinction_a_sampler;
uniform sampler3D fog_volume_extinction_b_sampler;

uniform sampler2D noisetex;
uniform sampler2D colortex4; // sky map: ambient colour
uniform sampler2DShadow shadowtex1;
uniform sampler2D shadowtex0;
uniform sampler2D shadowcolor0;
#ifdef CLOUD_SHADOWS
uniform sampler2D colortex8; // 512x512 cloud shadow map
#endif

uniform mat4 gbufferModelView;
uniform mat4 gbufferModelViewInverse;
uniform mat4 gbufferProjection;
uniform mat4 gbufferProjectionInverse;
uniform mat4 gbufferPreviousModelView;
uniform mat4 gbufferPreviousProjection;

uniform mat4 shadowModelView;
uniform mat4 shadowProjection;

uniform vec3 cameraPosition;
uniform vec3 previousCameraPosition;
uniform vec3 fog_celestial_dir;
uniform vec3 light_dir;
uniform vec3 sun_dir;

uniform float near;
uniform float far;
uniform float eyeAltitude;
uniform float sunAngle;
uniform float frameTimeCounter;
uniform float world_age;
uniform int worldDay;
uniform int frameCounter;
uniform int isEyeInWater;

uniform float rainStrength;
uniform float wetness;
uniform float eye_skylight;
uniform float blindness;
uniform float darknessFactor;

uniform float time_sunrise;
uniform float time_noon;
uniform float time_sunset;
uniform float time_midnight;

uniform float biome_temperate;
uniform float biome_arid;
uniform float biome_snowy;
uniform float biome_taiga;
uniform float biome_jungle;
uniform float biome_swamp;
uniform float biome_may_rain;
uniform float biome_may_snow;
uniform float biome_temperature;
uniform float biome_humidity;
uniform vec3 biome_water_color;
uniform float fog_green_shift;

#include "/lib/atmos/overworld/density.glsl"
#define INCLUDE_WEATHER_CLOUDS
#define INCLUDE_WEATHER_RAINBOW
#include "/lib/atmos/overworld/weather.glsl"
#include "/lib/light/pcss.glsl"

float froxel_z_to_dist(float z, float max_dist) {
    float z2 = z * z;
    float z4 = z2 * z2;
    return z4 * z4 * max_dist;
}

bool finite_vec3(vec3 value) {
    return !any(isnan(value)) && !any(isinf(value));
}

bool finite_vec4(vec4 value) {
    return !any(isnan(value)) && !any(isinf(value));
}

float froxel_dist_to_z(float dist, float max_dist) {
    return sqrt(sqrt(sqrt(clamp01(dist / max(max_dist, 1e-4)))));
}

// Plastic R3 low-discrepancy jitter inside each froxel.
vec3 r3_jitter(int frame) {
    return fract(0.5 + float(frame) * vec3(0.8191725133961644, 0.6710436067037893, 0.5497004779019703));
}

void main() {
    ivec3 froxel = ivec3(gl_GlobalInvocationID.xyz);
    if (any(greaterThanEqual(froxel, FOG_VOL_RES))) {
        return;
    }

    vec3 inv_res = 1.0 / vec3(FOG_VOL_RES);
    bool underwater = isEyeInWater == 1;
    float history_mode_tag = underwater ? 0.75 : 0.25;
    float volume_far = underwater ? min(far, 50.0) : far;

    // Sample position: jittered inside froxel cell for temporal supersampling.
    vec3 jitter = r3_jitter(frameCounter);
    vec3 sample_ncoord = (vec3(froxel) + jitter) * inv_res;
    vec2 sample_ndc = sample_ncoord.xy * 2.0 - 1.0;
    vec4 sample_view_h = gbufferProjectionInverse * vec4(sample_ndc, 1.0, 1.0);
    vec3 ray_view = normalize(sample_view_h.xyz / sample_view_h.w);
    float view_dist = froxel_z_to_dist(sample_ncoord.z, volume_far);
    vec3 view_pos = ray_view * view_dist;
    vec3 scene_pos = view_to_scene_space(view_pos);
    vec3 world_pos = scene_pos + cameraPosition;
    vec3 world_dir = normalize(mat3(gbufferModelViewInverse) * ray_view);

    // One hardware-filtered comparison against the active celestial shadow map.
    // Outside the shadow-map projection, the froxel is treated as sunlit.
    float shadow_vis = 1.0;
    vec3 shadow_tint = vec3(1.0);
    vec3 shadow_view_pos = transform(shadowModelView, scene_pos);
    vec3 shadow_clip_pos = project_ortho(shadowProjection, shadow_view_pos);
    vec3 shadow_uv = distort_shadow_space(shadow_clip_pos) * 0.5 + 0.5;
    if (clamp01(shadow_uv) == shadow_uv) {
        float shadow_depth_t = texture(shadowtex0, shadow_uv.xy).x;
        if (shadow_depth_t < shadow_uv.z) {
            shadow_vis = texture(shadowtex1, shadow_uv);
            if (shadow_vis > 0.0) {
                shadow_tint = clamp01(
                    texture(shadowcolor0, shadow_uv.xy).rgb * 4.0
                );
            }
        }
    }

    float cloud_shadow = 1.0;
#ifdef CLOUD_SHADOWS
    float cloud_alt = (scene_pos.y + eyeAltitude - SEA_LEVEL) * CLOUDS_SCALE;
    float altitude_fraction = linear_step(
        CLOUDS_CUMULUS_ALTITUDE,
        CLOUDS_CUMULUS_ALTITUDE + CLOUDS_CUMULUS_DEPTH,
        cloud_alt
    );
    float cloud_shadow_fade = smoothstep(0.05, 0.15, light_dir.y)
        * clamp01(1.0 - altitude_fraction);
    if (cloud_shadow_fade > 0.0) {
        const float cloud_shadow_extent = 256.0 / (CLOUDS_SCALE / 10.0);
        vec2 cloud_shadow_pos = shadow_view_pos.xy / cloud_shadow_extent;
        cloud_shadow_pos /= 1.0 + length(cloud_shadow_pos);
        cloud_shadow_pos = cloud_shadow_pos * 0.5 + 0.5;
        if (clamp01(cloud_shadow_pos) == cloud_shadow_pos) {
            float cloud_shadow_sample = texture(colortex8, cloud_shadow_pos).x;
            cloud_shadow_sample = cloud_shadow_sample * cloud_shadow_fade
                + (1.0 - cloud_shadow_fade);
            const float cloud_shadows_intensity = 0.8;
            cloud_shadow = cloud_shadow_sample * cloud_shadows_intensity
                + (1.0 - cloud_shadows_intensity);
        }
    }
#endif

    vec3 scattering;
    vec3 extinction;

    if (underwater) {
        // Homogeneous underwater medium. The old per-pixel water raymarch is
        // represented by the same froxel volume and front-to-back integrator.
        // Match Luster's surface-water biome absorption model, using Iris's
        // current-biome water tint as the volumetric medium's base color.
        const float water_density_scale = 0.15;
        const float biome_color_contribution = 0.33;
        vec3 biome_water_color_linear
            = srgb_eotf_inv(biome_water_color) * rec709_to_working_color;
        vec3 base_absorption_coeff = vec3(
            WATER_ABSORPTION_R_UNDERWATER,
            WATER_ABSORPTION_G_UNDERWATER,
            WATER_ABSORPTION_B_UNDERWATER
        ) * rec709_to_working_color;
        vec3 forest_absorption_coeff
            = -water_density_scale * log(vec3(0.1245, 0.1797, 0.7108));
        vec3 biome_absorption_coeff
            = -water_density_scale * log(biome_water_color_linear + eps)
            - forest_absorption_coeff;
        vec3 absorption_coeff = max0(
            base_absorption_coeff
            + biome_absorption_coeff * biome_color_contribution
        );
        vec3 scattering_coeff = vec3(WATER_SCATTERING_UNDERWATER);
        vec3 water_extinction = absorption_coeff + scattering_coeff;

        // Preserve the old underwater fog's 0.75 transmittance shaping.
        extinction = max(water_extinction * 0.75, vec3(0.0));

        float caustics = 1.0;
#ifdef WATER_CAUSTICS
        vec2 caustics_pos = (mat3(shadowModelView) * mod(world_pos, 512.0)).xy;
        const vec2 caustics_dir_0 = vec2(cos(0.5), sin(0.5));
        const vec2 caustics_dir_1 = vec2(cos(3.0), sin(3.0));
        float caustics_time = frameTimeCounter * 0.25;
        caustics = 0.67 * texture(
            noisetex,
            (caustics_pos + caustics_dir_0 * caustics_time) * 0.02
        ).y;
        caustics += 0.33 * texture(
            noisetex,
            (caustics_pos + caustics_dir_1 * caustics_time) * 0.04
        ).y;
        caustics = mix(
            1.0,
            linear_step(0.4, 0.5, caustics) + 0.15,
            WATER_CAUSTICS_INTENSITY
        );
#endif

        vec3 water_light_color = max0(texelFetch(colortex4, ivec2(191, 0), 0).rgb);
        vec3 water_ambient_color = max0(texelFetch(colortex4, ivec2(191, 1), 0).rgb);

        float sky_distance = max(
            0.0,
            15.0 - 15.0 * eye_skylight + max0(eyeAltitude - world_pos.y)
        );
        vec3 sky_transmittance = exp2(
            -water_extinction * (sky_distance * 1.44269504)
        );

        float view_to_light = dot(world_dir, fog_celestial_dir);
        vec3 water_illumination = vec3(0.0);
        vec3 light_transmittance = shadow_vis * shadow_tint * cloud_shadow;
        float anisotropy = 1.0;
        float scattering_amount = 1.0;
        for (int i = 0; i < 4; ++i) {
            float mie_phase = 0.7
                * henyey_greenstein_phase(view_to_light, 0.5 * anisotropy)
                + 0.3 * isotropic_phase;

            water_illumination += water_light_color * caustics * mie_phase
                * light_transmittance * scattering_amount;
            water_illumination += water_ambient_color * isotropic_phase
                * sky_transmittance * scattering_amount;

            anisotropy *= 0.5;
            scattering_amount *= 0.5;
            light_transmittance = sqrt(max(light_transmittance, vec3(0.0)));
            sky_transmittance = sqrt(max(sky_transmittance, vec3(0.0)));
        }

        scattering = max(scattering_coeff * 0.75 * water_illumination, vec3(0.0));
    } else {
        // Air-only work is skipped while underwater; density and weather are
        // evaluated only for the atmospheric froxel path.
        OverworldFogParameters fog_params = get_fog_parameters(get_weather());
        vec4 d = air_fog_density(world_pos, fog_params.mist_activity);
        vec3 fog_rlh = fog_params.rayleigh_scattering_coeff * d.x;
        vec3 fog_mie = fog_params.mie_scattering_coeff * d.y;
        vec3 fog_mist = fog_params.mist_scattering_coeff * d.z;
        extinction = fog_rlh
            + fog_params.mie_extinction_coeff * d.y
            + fog_params.mist_extinction_coeff * d.z
            + fog_params.ozone_extinction_coeff * d.w;

        float sun_visibility = smoothstep(-0.05, 0.15, sun_dir.y);
        bool is_day = sunAngle < 0.5;
        vec3 light_color = max0(texelFetch(colortex4, ivec2(191, 0), 0).rgb);
        light_color *= mix(
            vec3(1.0),
            vec3(0.9, 1.25, 1.0),
            clamp01(fog_green_shift - 1.0)
        );
#ifdef USE_DESERT_SANDSTORM
        light_color *= mix(
            vec3(1.0),
            vec3(1.35, 1.40, 1.20) * 1.3,
            clamp01(desert_sandstorm)
        );
#endif
        float light_visibility = is_day ? sun_visibility : (1.0 - sun_visibility);
#ifdef USE_DESERT_SANDSTORM
        float rain_attenuation
            = mix(1.0 - 0.9 * rainStrength, 1.0, clamp01(desert_sandstorm));
#else
        float rain_attenuation = 1.0 - 0.9 * rainStrength;
#endif
        float blindness_attenuation = clamp01(1.0 - blindness - darknessFactor);

        // 4-octave analytic multiscatter phase loop.
        // fog_celestial_dir and the shadow matrices track the active celestial source:
        // sun by day, moon by night (selected together in shaders.properties).
        float nu = dot(world_dir, fog_celestial_dir);
        float angular_radius = is_day
            ? (SUN_ANGULAR_RADIUS * degree)
            : max(MOON_ANGULAR_RADIUS * degree * 4.0, 0.10);

        const float phase_norm = rcp(1.0 + 0.5 + 0.25 + 0.125);
        vec3 rayleigh_ph = rayleigh_phase(nu);
        float mie_ph = 0.0;
        float mist_ph = 0.0;
        float weight = 1.0;
        float mie_aniso = 1.0;
        float mist_aniso = 1.0;
        for (int i = 0; i < 4; ++i) {
            mie_ph += weight * nvidia_phase_area(
                nu,
                AIR_FOG_MIE_ANISOTROPY * mie_aniso,
                1.0,
                angular_radius
            );
#ifndef AIR_FOG_MIST_ADVANCED_SHADING
            float g_mist = (0.76 * AIR_FOG_MIST_ANISOTROPY) * mist_aniso;
            float mist_order = mix(
                cornette_shanks_phase(nu, g_mist),
                henyey_greenstein_phase(nu, -g_mist * rcp_pi),
                AIR_FOG_MIST_ANISOTROPY * 0.25
            );
            mist_ph += weight * mist_order;
#endif
            weight *= 0.5;
            mie_aniso *= 0.7;
            mist_aniso *= 0.5;
        }
        mie_ph *= phase_norm;
#ifndef AIR_FOG_MIST_ADVANCED_SHADING
        mist_ph *= phase_norm;
#else
        if (d.z > eps) {
            float g_base = 0.76 * AIR_FOG_MIST_ANISOTROPY;
            float mist_od = mist_light_od(world_pos, fog_params.mist_activity);
            float g_fwd = g_base > 1e-5 ? pow(g_base, 1.0 + mist_od) : 0.0;
            mist_ph = mix(
                cornette_shanks_phase(nu, g_fwd),
                henyey_greenstein_phase(nu, -g_base * rcp_pi),
                AIR_FOG_MIST_ANISOTROPY * 0.25
            );
        }
#endif

        vec3 direct_coeff = fog_rlh * rayleigh_ph
            + fog_mie * mie_ph
            + fog_mist * mist_ph;
        vec3 direct_light = direct_coeff * light_color * shadow_vis
            * shadow_tint * cloud_shadow * light_visibility
            * rain_attenuation * blindness_attenuation;

        // The froxel ambient term uses only the sky-map irradiance. SSPT is a
        // screen-space surface-lighting result, not a world-space volume field.
        vec3 sky_ambient = max0(texelFetch(colortex4, ivec2(191, 1), 0).rgb);
        float sky_ambient_max = max(sky_ambient.r, max(sky_ambient.g, sky_ambient.b));
        sky_ambient = mix(
            sky_ambient,
            sky_ambient * 0.5 + sky_ambient_max * pow(
                vec3(0.6, 1.0, 0.45),
                vec3(max(1.0, fog_green_shift))
            ),
            clamp01(fog_green_shift)
        );
        // Compensate for deferred.vsh's (tau * 1.13) sky ambient scale vs pi.
        const float ambient_phase = 0.271 * (pi / (tau * 1.13));
        vec3 ambient_light = (fog_rlh + fog_mie + fog_mist)
            * ambient_phase * eye_skylight * sky_ambient;

        scattering = max(direct_light + ambient_light, vec3(0.0));
        extinction = max(extinction, vec3(0.0));
    }

    // Keep invalid current samples from entering either history buffer.
    if (!finite_vec3(scattering)) scattering = vec3(0.0);
    if (!finite_vec3(extinction)) extinction = vec3(0.0);

    // Temporal reprojection using unjittered froxel center.
    vec3 center_ncoord = (vec3(froxel) + 0.5) * inv_res;
    vec2 center_ndc = center_ncoord.xy * 2.0 - 1.0;
    vec4 center_view_h = gbufferProjectionInverse * vec4(center_ndc, 1.0, 1.0);
    vec3 center_ray_view = normalize(center_view_h.xyz / center_view_h.w);
    float center_dist = froxel_z_to_dist(center_ncoord.z, volume_far);
    vec3 center_scene_pos = view_to_scene_space(center_ray_view * center_dist);

    vec3 prev_scene_pos = center_scene_pos + (cameraPosition - previousCameraPosition);
    vec3 prev_view_pos = transform(gbufferPreviousModelView, prev_scene_pos);
    vec4 prev_clip = gbufferPreviousProjection * vec4(prev_view_pos, 1.0);

    bool write_a = (frameCounter & 1) == 0;
    // The age is intentionally not capped; the temporal weight itself saturates
    // at 0.95 after enough valid samples.
    float pixel_age = 0.0;

    if (frameCounter > 0 && prev_clip.w > 0.0) {
        vec2 prev_uv = (prev_clip.xy / prev_clip.w) * 0.5 + 0.5;
        float prev_z = froxel_dist_to_z(length(prev_view_pos), volume_far);
        vec3 prev_ncoord = vec3(prev_uv, prev_z);

        if (clamp01(prev_ncoord) == prev_ncoord) {
            vec4 prev_light_history = write_a
                ? texture(fog_volume_light_b_sampler, prev_ncoord)
                : texture(fog_volume_light_a_sampler, prev_ncoord);
            vec4 prev_extinction_mode = write_a
                ? texture(fog_volume_extinction_b_sampler, prev_ncoord)
                : texture(fog_volume_extinction_a_sampler, prev_ncoord);

            bool history_is_finite = finite_vec4(prev_light_history)
                && finite_vec4(prev_extinction_mode);
            bool history_age_valid = prev_light_history.a >= 0.0;
            bool history_mode_matches
                = abs(prev_extinction_mode.a - history_mode_tag) < 0.1;

            if (history_is_finite && history_age_valid && history_mode_matches) {
                pixel_age = prev_light_history.a + 1.0;
                float history_weight = min(
                    pixel_age / (pixel_age + 1.0),
                    0.95
                );
                scattering = mix(
                    scattering,
                    max(prev_light_history.rgb, vec3(0.0)),
                    history_weight
                );
                extinction = mix(
                    extinction,
                    max(prev_extinction_mode.rgb, vec3(0.0)),
                    history_weight
                );
            }
        }
    }

    if (write_a) {
        imageStore(fog_volume_light_a, froxel, vec4(scattering, pixel_age));
        // The tag is necessary because air and water use different depth ranges and media.
        imageStore(fog_volume_extinction_a, froxel, vec4(extinction, history_mode_tag));
    } else {
        imageStore(fog_volume_light_b, froxel, vec4(scattering, pixel_age));
        imageStore(fog_volume_extinction_b, froxel, vec4(extinction, history_mode_tag));
    }
}
