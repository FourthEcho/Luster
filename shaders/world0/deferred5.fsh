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
#define PROGRAM_DEFERRED4
#define fsh
#include "/lib/global.glsl"
#include "/lib/util/math.glsl"
#include "/lib/light/emitter.glsl"

layout(location = 0) out vec3 fragment_color;
layout(location = 1) out vec4 colortex3_clear;
#ifdef SSPT_ACTIVE
layout(location = 2) out vec4 emissive_radiance;   // emitter radiance + material roughness (colortex19)
layout(location = 3) out vec4 material_color;      // albedo + diffuse weight for SSPT (colortex20)
layout(location = 4) out vec4 direct_light_buffer; // pre-albedo direct lighting + F0 (colortex27)

/* RENDERTARGETS: 0,3,19,20,27 */
#else
/* RENDERTARGETS: 0,3 */
#endif

in vec2 uv;

flat in vec3 ambient_color;
flat in vec3 light_color;


// ------------
//   Uniforms
// ------------

uniform sampler2D noisetex;

uniform sampler2D colortex0; // skytextured output
uniform sampler2D colortex1; // gbuffer 0
uniform sampler2D colortex2; // gbuffer 1
uniform sampler2D colortex3; // OF damage overlay, armor glint
uniform sampler2D colortex4; // sky map
uniform sampler2D colortex5; // previous frame color
uniform sampler2D colortex6; // ambient lighting data (AO, sss, bent normal)
uniform sampler2D colortex7; // previous frame fog scattering
uniform sampler2D colortex11; // clouds history
uniform sampler2D colortex12; // clouds data
uniform sampler2D colortex14; // AO history data (reversed depth, age)
uniform sampler2D colortex17; // directional visibility (upper, side, lower)

#ifdef CLOUD_SHADOWS
uniform sampler2D colortex8; // cloud shadow map
#endif

uniform sampler2D depthtex1;

#ifndef WORLD_NETHER
#ifdef SHADOW
uniform sampler2D shadowtex0;
uniform sampler2DShadow shadowtex1;

#ifdef SHADOW_COLOR
uniform sampler2D shadowcolor0;
#endif
#endif
#endif

uniform mat4 gbufferModelView;
uniform mat4 gbufferModelViewInverse;
uniform mat4 gbufferProjection;
uniform mat4 gbufferProjectionInverse;
uniform mat4 gbufferPreviousModelView;
uniform mat4 gbufferPreviousProjection;

uniform mat4 shadowModelView;
uniform mat4 shadowModelViewInverse;
uniform mat4 shadowProjection;
uniform mat4 shadowProjectionInverse;

uniform vec3 cameraPosition;
uniform vec3 previousCameraPosition;

uniform float eyeAltitude;
uniform float near;
uniform float far;

uniform int worldTime;
uniform int moonPhase;
uniform float sunAngle;
uniform float rainStrength;
uniform float wetness;

uniform int frameCounter;
uniform float frameTimeCounter;

uniform int isEyeInWater;
uniform float blindness;
uniform float nightVision;
uniform float darknessFactor;

uniform vec3 light_dir;
uniform vec3 sun_dir;
uniform vec3 moon_dir;
uniform vec3 view_light_dir;

uniform vec2 view_res;
uniform vec2 view_pixel_size;
uniform vec2 taa_offset;

uniform float biome_cave;
uniform float biome_may_rain;
uniform float biome_may_snow;

uniform float time_sunrise;
uniform float time_noon;
uniform float time_sunset;
uniform float time_midnight;

uniform float world_age;
uniform float eye_skylight;

#if defined WORLD_OVERWORLD
#define INCLUDE_CLOUDS_READBACK
#include "/lib/atmos/clouds/core.glsl"
flat in CloudsParameters clouds_params;
#include "/lib/atmos/overworld/parameters.glsl"
flat in vec3 sun_color;
flat in vec3 moon_color;
flat in OverworldFogParameters fog_params;
flat in float rainbow_amount;
#endif

/*
const bool colortex5MipmapEnabled = true;
const bool colortex11MipmapEnabled = true;
*/

// ------------
//   Includes
// ------------

#define TEMPORAL_REPROJECTION

#include "/lib/atmos/simpleFog.glsl"
#include "/lib/light/colors.glsl"
#include "/lib/util/math.glsl"
#include "/lib/light/emitter.glsl"
#include "/lib/brdf/material.glsl"
#include "/lib/brdf/hammon.glsl"
#if !defined INCLUDE_LIGHTING_HANDHELD
#define INCLUDE_LIGHTING_HANDHELD

#include "/lib/light/colors.glsl"
#include "/lib/light/emitter.glsl"
#include "/lib/util/math.glsl"
#ifdef CONTACT_SHADOWS
#include "/lib/util/dither.glsl"
float get_contact_shadow(vec3 view_pos, vec3 light_dir, float noise);
#endif

#ifdef HANDHELD_LIGHTING
#ifndef INCLUDE_LIGHTING_HANDHELD_LIGHTING
#define INCLUDE_LIGHTING_HANDHELD_LIGHTING

#ifdef IS_IRIS
uniform vec3 relativeEyePosition;
#endif

uniform int heldItemId;
uniform int heldItemId2;
uniform int heldBlockLightValue;
uniform int heldBlockLightValue2;


float luminance(vec3 color) {
    return dot(color, vec3(0.2125, 0.7154, 0.0721));
}

vec3 get_handheld_light_color(int held_item_id, int held_item_light_value) {
    int emitter_index = held_item_id - 10032;

    if (held_item_id < 10032) {
        emitter_index = -1;
        if (held_item_id == 1000 || held_item_id == 1) emitter_index = 0;
        if (held_item_id == 1001 || held_item_id == 10002
            || held_item_id == 2) emitter_index = 1;
        if (held_item_id == 1002 || held_item_id == 3) emitter_index = 2;
        if (held_item_id == 1003 || held_item_id == 4) emitter_index = 2;
        if (held_item_id == 1020 || held_item_id == 10) emitter_index = 4;
        if (held_item_id == 1021 || held_item_id == 11) emitter_index = 11;
        if (held_item_id == 1022 || held_item_id == 12) emitter_index = 6;
        if (held_item_id == 1023 || held_item_id == 13) emitter_index = 6;
        if (held_item_id == 1024 || held_item_id == 14) emitter_index = 28;
    }

    if (emitter_index < 0 || emitter_index >= 48) {
        return vec3(0.0);
    }

    vec3 emitter_color = get_emitter_color(emitter_index);
    float brightness = get_emitter_brightness(emitter_index + 32)
        * rcp(200.0);

    float light_value = float(held_item_light_value);
    if (light_value <= 0.0) {
        light_value = clamp(max_of(emitter_color), 0.0, 15.0);
    }

    if (light_value <= 0.0) {
        return vec3(0.0);
    }

    return emitter_color * brightness * EMISSION_STRENGTH
        * (light_value * rcp(15.0));
}

float get_handheld_light_falloff(vec3 scene_pos, float ao) {
    float falloff = lift(rcp(dot(scene_pos, scene_pos) + 1.0), 3.0);
    return falloff * mix(ao, 1.0, falloff * falloff)
        * HANDHELD_LIGHTING_INTENSITY;
}

vec3 get_handheld_lighting(vec3 scene_pos, float ao) {
#ifdef IS_IRIS
    // Center light on player rather than camera
    scene_pos += relativeEyePosition;
#endif

    vec3 light_color =
        get_handheld_light_color(heldItemId, heldBlockLightValue)
        + get_handheld_light_color(heldItemId2, heldBlockLightValue2);

    float falloff = get_handheld_light_falloff(scene_pos, ao);

    return light_color * falloff;
}

#endif // INCLUDE_LIGHTING_HANDHELD_LIGHTING

#endif // HANDHELD_LIGHTING

#endif // INCLUDE_LIGHTING_HANDHELD
#if !defined INCLUDE_LIGHTING_SSS
#define INCLUDE_LIGHTING_SSS

#include "/lib/util/math.glsl"
#include "/lib/util/phaseFunctions.glsl"
#include "/lib/util/color.glsl"

const float sss_density = 14.0;
const float sss_scale = 5.0 * SSS_INTENSITY;

#ifdef SHADOW_VPS
vec3 sss_approx(
    vec3 albedo,
    float sss_amount,
    float sheen_amount,
    float sss_depth,
    float LoV,
    float shadow,
    vec3 sss_tint
) {
    // Transmittance-based SSS
    if (sss_amount < eps) {
        return vec3(0.0);
    }

    vec3 coeff = albedo * inversesqrt(dot(albedo, luminance_weights) + eps);
    coeff = 0.75 * clamp01(coeff);
    coeff = (1.0 - coeff) * sss_density / sss_amount;

    float phase
        = mix(isotropic_phase, henyey_greenstein_phase(-LoV, 0.65), 0.6);

    vec3 sss = sss_scale * phase * exp2(-coeff * sss_depth) * dampen(sss_amount)
        * pi * sss_tint;

#ifdef SSS_SHEEN
    vec3 sheen = (0.8 * SSS_INTENSITY * SSS_SHEEN_INTENSITY) * rcp(albedo + eps)
        * exp2(-1.0 * coeff * sss_depth) * henyey_greenstein_phase(-LoV, 0.5)
        * linear_step(-0.8, -0.2, -LoV) * sss_tint;
    sss += sheen * sheen_amount;
#endif

    return sss;
}
#else
vec3 sss_approx(
    vec3 albedo,
    float sss_amount,
    float sheen_amount,
    float sss_depth,
    float LoV,
    float shadow,
    vec3 sss_tint
) {
    // Blur-based SSS
    vec3 sss = vec3(0.06 * sss_scale * pi) * sss_tint;
#ifdef SSS_SHEEN
    vec3 sheen = (0.8 * SSS_SHEEN_INTENSITY) * rcp(albedo + eps)
        * henyey_greenstein_phase(-LoV, 0.5)
        * linear_step(-0.8, -0.2, -LoV) * shadow * sss_tint;
    return sss + sheen * sheen_amount;
#else
    return sss;
#endif
}
#endif

vec3 sss_approx(
    vec3 albedo,
    float sss_amount,
    float sheen_amount,
    float sss_depth,
    float LoV,
    float shadow
) {
    return sss_approx(
        albedo,
        sss_amount,
        sheen_amount,
        sss_depth,
        LoV,
        shadow,
        vec3(1.0)
    );
}

#endif // INCLUDE_LIGHTING_SSS
#if !defined INCLUDE_LIGHTING_FALLOFF
#define INCLUDE_LIGHTING_FALLOFF

#include "/lib/util/math.glsl"

const float night_vision_scale = 1.5;
const float metal_diffuse_amount
    = 0.5; // Scales diffuse lighting on metals, ideally this would be zero but

float get_blocklight_falloff(float blocklight, float skylight, float ao) {
    float lightmap = pow5(blocklight);
    float secondary_fill = cube(linear_step(0.1, 0.61, lightmap));
    float falloff = 0.5 * lightmap + secondary_fill;

    falloff *= ao;
    return falloff;
}

float get_skylight_falloff(float skylight) {
#if defined WORLD_OVERWORLD
    // Lightmap Blending shapes how strongly the vanilla skylight map gates
    // the ambient: 0.0 disables the gating, 1.0 is the default falloff,
    // 2.0 gates twice as hard
    if (sspt_lightmap_blend <= 0.0) return 1.0;
    return pow(clamp01(skylight), 3.0 * sspt_lightmap_blend);
#else
    return 1.0;
#endif
}

#endif // INCLUDE_LIGHTING_FALLOFF

#if !defined WORLD_OVERWORLD
#undef CLOUD_SHADOWS
#endif

vec3 get_block_lighting(
    vec3 scene_pos,
    vec3 flat_normal,
    vec2 light_levels,
    float ao,
    float directional_lighting
) {
    vec3 lighting = vec3(0.0f);

#if !defined SSPT_ACTIVE
    float blocklight_falloff
        = get_blocklight_falloff(light_levels.x, light_levels.y, ao);

    vec3 mc_blocklight = blocklight_falloff
        * (blocklight_scale * blocklight_color);
    lighting += mc_blocklight;
#endif

#ifdef HANDHELD_LIGHTING
    lighting += get_handheld_lighting(scene_pos, ao);
#endif

    return lighting;
}

vec3 get_sky_lighting(
    Material material,
    vec3 bent_normal,
    vec2 light_levels,
    float ao,
    float ambient_sss,
    float directional_lighting,
    vec3 directional_visibility
) {
    vec3 lighting = vec3(0.0f);

    vec3 sky_normal = normalize_safe(bent_normal);
    float sky_vertical = clamp(sky_normal.y, -1.0, 1.0);
    vec3 sky_direction_weights = vec3(
        max(sky_vertical, 0.0),
        1.0 - abs(sky_vertical),
        max(-sky_vertical, 0.0)
    );
    float directional_sky_visibility = dot(
        clamp01(directional_visibility),
        sky_direction_weights
    ) / max(dot(sky_direction_weights, vec3(1.0)), eps);
    float average_directional_visibility
        = dot(clamp01(directional_visibility), vec3(1.0 / 3.0));
    float skylight_visibility = clamp01(
        ao + directional_sky_visibility - average_directional_visibility
    );

    vec3 skylight = ambient_color * skylight_visibility;
    vec3 skylight_up = skylight;

    // Fill keeps rough surfaces from going flat under the ambient skylight.
    skylight += 0.1159 * material.roughness * ambient_color;

    // Skylight SSS
    skylight = mix(skylight, 0.5 * skylight_up, material.sss_amount);
    skylight += ambient_sss * skylight_up * material.sss_amount * 2.0;

#if defined WORLD_NETHER
    // Brighten + desaturate nether ambient
    skylight = 16.0 * directional_lighting
        * mix(skylight, vec3(dot(skylight, luminance_weights_rec2020)), 0.5);
#endif

    lighting += skylight * get_skylight_falloff(light_levels.y) * skylight_color;

    return lighting;
}

vec3 get_diffuse_lighting(
    Material material,
    vec3 scene_pos,
    vec3 normal,
    vec3 flat_normal,
    vec3 bent_normal,
    vec3 shadows,
    vec2 light_levels,
    float ao,
    float ambient_sss,
    float sss_depth,
    vec3 sss_tint,
#ifdef CLOUD_SHADOWS
    float cloud_shadows,
#endif
    float shadow_distance_fade,
    float NoL,
    float NoV,
    float NoH,
    float LoV,
    vec3 directional_visibility,
    out vec3 sspt_direct_lighting
) {
#if defined PROGRAM_GBUFFERS_WATER
    // Small optimization, don't calculate diffuse lighting when albedo is 0 (eg
    // water)
    if (max_of(material.albedo) < eps) {
        return vec3(0.0);
    }
#endif

    vec3 lighting = vec3(0.0);

    // Arbitrary directional shading to make faces easier to distinguish
    float directional_lighting
        = (0.9 + 0.1 * normal.x) * (0.8 + 0.2 * abs(flat_normal.y))
        + 2.0 * ambient_sss * material.sss_amount;

    // Negative SSS depth => SSS blocked by occluder (SSRT SSS)
    bool sss_blocked = sss_depth < 0.0 || light_levels.y < 0.1;
    sss_depth = max0(sss_depth);

#if defined WORLD_OVERWORLD || defined WORLD_END

    // Sunlight/moonlight

#if defined SHADOW || defined SHADOW_SSRT
    vec3 diffuse = vec3(
        pi * max0(NoL) * diffuse_hammon(
            material.roughness,
            material.f0.x,
            NoL,
            NoV,
            NoH,
            LoV
        ) * (1.0 - 0.5 * material.sss_amount)
    );

#ifdef CONTACT_SHADOWS
    // Screen-space occlusion of the direct diffuse lobe only. SSS and the
    // shadow-map term stay untouched; jitter is resolved by the TAAU pass.
    if (NoL > 0.0 && shadows.x > eps) {
        vec3 cs_view_pos = mat3(gbufferModelView)
            * (scene_pos - cameraPosition);
        diffuse *= get_contact_shadow(
            cs_view_pos,
            view_light_dir,
            interleaved_gradient_noise(gl_FragCoord.xy, frameCounter)
        );
    }
#endif

    vec3 bounced = vec3(0.0);
#if !defined SSPT_ACTIVE
    bounced = 0.033 * (1.0 - shadows) * (1.0 - 0.1 * max0(normal.y))
        * pow1d5(ao + eps) * pow4(light_levels.y) * BOUNCED_LIGHT_I;
#endif

    vec3 sss = sss_approx(
                   material.albedo,
                   material.sss_amount,
                   material.sheen_amount,
                   mix(sss_depth, 0.0, shadow_distance_fade),
                   LoV,
                   shadows.x,
                   sss_tint
               )
        * float(!sss_blocked);

    // Adjust SSS outside of shadow distance
    sss *= mix(
        1.0,
        (ao + pi * ambient_sss) * (clamp01(NoL) * 0.8 + 0.2),
        clamp01(shadow_distance_fade)
    );

#ifdef SHADOW_VPS
    // Add SSS and diffuse
    lighting += diffuse * shadows + bounced + sss;
#else
    // Blend SSS and diffuse
    lighting += mix(diffuse, sss, material.sss_amount) * shadows + bounced;
#endif
#else
    // Simple shading for when shadows are disabled
    vec3 sss = 0.08 * sss_scale * pi
        + 0.5 * material.sheen_amount * rcp(material.albedo + eps)
            * henyey_greenstein_phase(-LoV, 0.5)
            * linear_step(-0.8, -0.2, -LoV);

    vec3 diffuse
        = vec3(
            pi * max0(NoL) * diffuse_hammon(
                material.roughness,
                material.f0.x,
                NoL,
                NoV,
                NoH,
                LoV
            )
        ) * (shadows * 0.8 + 0.2);
    diffuse = diffuse + max0(sss * lift(material.sss_amount, 5.0));
    diffuse *= 1.0 * (0.9 + 0.1 * normal.x) * (0.8 + 0.2 * abs(flat_normal.y));
    diffuse *= pow4(light_levels.y) * (dampen(light_dir.y) * 0.5 + 0.5);

    lighting += diffuse;
#endif

    lighting *= light_color;

#ifdef CLOUD_SHADOWS
    lighting *= cloud_shadows;
#endif
#endif

    // Skylight

#if !defined SSPT_ACTIVE
    lighting += get_sky_lighting(
        material,
        bent_normal,
        light_levels,
        ao,
        ambient_sss,
        directional_lighting,
        directional_visibility
    );
#endif

    // Blocklight

    lighting += get_block_lighting(
        scene_pos,
        flat_normal,
        light_levels,
        ao,
        directional_lighting
    );

    sspt_direct_lighting = max0(lighting);

#if defined WORLD_OVERWORLD
    // Cave lighting

    lighting += 0.15 * MIN_AMBIENT_I * directional_lighting * ao
        * (1.0 - light_levels.y * light_levels.y)
        * (1.0 - 0.7 * darknessFactor);

    lighting += nightVision * night_vision_scale * directional_lighting * ao;
#endif

    return max0(lighting);
}

#define PCSS_SHADOWS
#include "/lib/light/pcss.glsl"
#if !defined INCLUDE_LIGHTING_SHADOWS_SSRT_SHADOWS
#define INCLUDE_LIGHTING_SHADOWS_SSRT_SHADOWS

#include "/lib/light/pcss.glsl"
#include "/lib/offset/random.glsl"
#include "/lib/util/spaceConversion.glsl"

#include "/lib/light/ssrt.glsl"

#endif // INCLUDE_LIGHTING_SHADOWS_SSRT_SHADOWS

#include "/lib/brdf/specular.glsl"
#include "/lib/util/lodMod.glsl"

#include "/lib/atmos/sky.glsl"
#include "/lib/brdf/material.glsl"
#if !defined INCLUDE_MISC_RAIN_PUDDLES
#define INCLUDE_MISC_RAIN_PUDDLES

float get_ripple_height(vec2 coord) {
    const float ripple_frequency = 0.3;
    const float ripple_speed = 0.1;
    const vec2 ripple_dir_0 = vec2(3.0, 4.0) / 5.0;
    const vec2 ripple_dir_1 = vec2(-5.0, -12.0) / 13.0;

    float ripple_noise_1
        = texture(
              noisetex,
              coord * ripple_frequency
                  + frameTimeCounter * ripple_speed * RAIN_RIPPLE_SPEED
                    * ripple_dir_0
        )
              .y;
    float ripple_noise_2
        = texture(
              noisetex,
              coord * ripple_frequency
                  + frameTimeCounter * ripple_speed * RAIN_RIPPLE_SPEED
                    * ripple_dir_1
        )
              .y;

    return mix(ripple_noise_1, ripple_noise_2, 0.5);
}

float get_puddle_noise(vec3 world_pos, vec3 flat_normal, vec2 light_levels) {
    const float puddle_frequency = 0.025;
    const float rain_puddles_intensity = 1.0;

#if WETNESS_MODE == WETNESS_MODE_EVERYWHERE
    // Puddles form everywhere rain can reach
    float puddle = 1.0;
#else
    float puddle = texture(noisetex, world_pos.xz * puddle_frequency).w;
    puddle = linear_step(0.45, 0.55, puddle);
#endif
    puddle = puddle * wetness * biome_may_rain
        * step(0.99, flat_normal.y) * rain_puddles_intensity;

    // Prevent puddles from appearing indoors
    puddle *= (1.0 - cube(light_levels.x))
        * linear_step(14.0 / 15.0, 1.0, light_levels.y);

    return puddle;
}

void apply_surface_wetness(
    vec3 flat_normal,
    vec2 light_levels,
    float porosity,
    bool is_metal,
    inout vec3 albedo,
    inout vec3 f0,
    inout float roughness,
    inout float ssr_multiplier
) {
#if WETNESS_MODE == WETNESS_MODE_OFF
    return;
#endif

    if (wetness <= eps || biome_may_rain <= eps) {
        return;
    }

    float surface_wetness = wetness * biome_may_rain
        * linear_step(13.0 / 15.0, 15.0 / 15.0, light_levels.y)
        * smoothstep(-0.35, 0.15, flat_normal.y);

    if (surface_wetness <= eps) {
        return;
    }

    float clamped_porosity = clamp01(porosity);
    float porous_wetness = surface_wetness * clamped_porosity;
    if (porous_wetness > eps) {
        float darken_factor = 1.0 - 0.55 * porous_wetness;
        float luma = dot(albedo, luminance_weights_rec2020);
        albedo = mix(vec3(luma), albedo, 1.0 + 0.35 * porous_wetness)
            * darken_factor;
        albedo = max0(albedo);
    }

    float film = surface_wetness * (1.0 - 0.5 * clamped_porosity);
    if (!is_metal) {
        f0 = max(f0, mix(f0, vec3(0.02), film * 0.5));
    }
    roughness = mix(roughness, min(roughness, 0.18), film * 0.65);
    ssr_multiplier = max(ssr_multiplier, film * 0.5);
}

bool get_rain_puddles(
    vec3 world_pos,
    vec3 flat_normal,
    vec2 light_levels,
    float porosity,
    uint material_mask,
    inout vec3 normal,
    inout vec3 albedo,
    inout vec3 f0,
    inout float roughness,
    inout float ssr_multiplier
) {
#if WETNESS_MODE == WETNESS_MODE_OFF
    return false;
#endif

    const float puddle_f0 = 0.02;
    const float puddle_roughness = 0.002;
    const float puddle_darkening_factor = 0.33;
    const float puddle_darkening_factor_porous = 0.67;

    if (wetness < 0.0 || biome_may_rain < 0.0
        || material_mask == MATERIAL_LEAVES) {
        return false;
    }

    float puddle = get_puddle_noise(world_pos, flat_normal, light_levels);

    if (puddle < eps) {
        return false;
    }

    // Puddle darkening
    albedo *= 1.0 - puddle_darkening_factor_porous * porosity * puddle;
    puddle *= 1.0 - porosity;
    albedo *= 1.0 - puddle_darkening_factor * puddle;

    // Replace material with puddle material
    f0 = max(f0, mix(f0, vec3(puddle_f0), puddle));
    roughness = puddle_roughness;
    ssr_multiplier = max(ssr_multiplier, puddle);

    // Ripple animation
    const float h = 0.1;
    float ripple0 = get_ripple_height(world_pos.xz);
    float ripple1 = get_ripple_height(world_pos.xz + vec2(h, 0.0));
    float ripple2 = get_ripple_height(world_pos.xz + vec2(0.0, h));

    vec3 ripple_normal = vec3(ripple1 - ripple0, ripple2 - ripple0, h);
    ripple_normal.xy
        *= 0.05
        * smoothstep(
               0.0,
               0.1,
               abs(dot(flat_normal, normalize(world_pos - cameraPosition)))
        );
    ripple_normal = normalize(ripple_normal);
    ripple_normal = ripple_normal.xzy; // convert to world space

    normal = mix(normal, flat_normal, puddle);
    normal = mix(normal, ripple_normal, puddle * rainStrength);
    normal = normalize_safe(normal);

    return true;
}

#endif // INCLUDE_MISC_RAIN_PUDDLES

#include "/lib/util/bicubic.glsl"
#include "/lib/util/dither.glsl"
#include "/lib/util/color.glsl"
#include "/lib/util/encode.glsl"
#include "/lib/util/spaceConversion.glsl"

#if defined WORLD_OVERWORLD
#include "/lib/atmos/clouds/core.glsl"
#endif

#if defined CLOUD_SHADOWS
#include "/lib/atmos/clouds/shadow.glsl"
#endif

void main() {
    colortex3_clear = vec4(0.0);

    ivec2 texel = ivec2(gl_FragCoord.xy);

    // Sample textures

    float depth = texelFetch(combined_depth_tex, texel, 0).x;
    vec4 gbuffer_data_0 = texelFetch(colortex1, texel, 0);
#if defined NORMAL_MAPPING || defined SPECULAR_MAPPING || defined SPECULAR_MAP_REQUIRED
    vec4 gbuffer_data_1 = texelFetch(colortex2, texel, 0);
#endif
    vec4 overlays = texelFetch(colortex3, texel, 0);

    // Check for LoD terrain

#ifdef LOD_MOD_ACTIVE
    float depth_mc = texelFetch(depthtex1, texel, 0).x;
    float depth_lod = texelFetch(lod_depth_tex_shading, texel, 0).x;
    bool is_lod = is_lod_terrain(depth_mc, depth_lod);
#else
    const bool is_lod = false;
#define depth_mc depth
#endif

    // Space conversions

    bool is_hand;
    fix_hand_depth(depth_mc, is_hand);

    vec3 position_view = screen_to_view_space(
        combined_projection_matrix_inverse,
        vec3(uv, depth),
        true
    );
    vec3 position_scene = view_to_scene_space(position_view);
    vec3 position_world = position_scene + cameraPosition;
    vec3 direction_world
        = normalize(position_scene - gbufferModelViewInverse[3].xyz);

#if defined WORLD_OVERWORLD
    // Atmosphere

    vec3 atmosphere = atmosphere_scattering(
        direction_world,
        sun_color,
        sun_dir,
        moon_color,
        moon_dir,
        atmosphere_view_height(eyeAltitude)
    );

    // Read cloud scattering and crepuscular rays

    float clouds_apparent_distance;
    vec4 clouds_result
        = read_clouds(uv, clouds_apparent_distance);

#endif

    if (depth == 1.0) { // Sky
#if defined WORLD_OVERWORLD
        fragment_color = draw_sky(
            direction_world,
            atmosphere,
            clouds_result,
            clouds_apparent_distance
        );
#else
        fragment_color = draw_sky(direction_world);
#endif

        // Apply common fog
        vec4 fog = common_fog(far, true);
        fragment_color = mix(fog.rgb, fragment_color.rgb, fog.a);

        // Apply purkinje shift
        fragment_color = purkinje_shift(fragment_color, vec2(0.0, 1.0), sun_dir, eye_skylight);

#ifdef SSPT_ACTIVE
        emissive_radiance = vec4(0.0);
        direct_light_buffer = vec4(0.0);
        material_color = vec4(fragment_color, 0.0); // passthrough flag
#endif
    } else { // Terrain
#ifdef DSSAO_ENABLED
        // Sample ambient occlusion a while before using it (latency hiding)

        ivec2 ao_size = textureSize(colortex6, 0);
        vec2 half_res_pos = clamp(
            gl_FragCoord.xy * (vec2(ao_size) / (view_res * taau_render_scale)) - 0.5,
            vec2(0.0),
            vec2(ao_size - 1)
        );

        ivec2 i = ivec2(floor(half_res_pos));
        vec2 f = fract(half_res_pos);

        ivec2 p10 = min(i + ivec2(1, 0), ao_size - 1);
        ivec2 p01 = min(i + ivec2(0, 1), ao_size - 1);
        ivec2 p11 = min(i + ivec2(1, 1), ao_size - 1);

        vec4 ambient_00 = texelFetch(colortex6, i, 0);
        vec4 ambient_10 = texelFetch(colortex6, p10, 0);
        vec4 ambient_01 = texelFetch(colortex6, p01, 0);
        vec4 ambient_11 = texelFetch(colortex6, p11, 0);

#if !defined SSPT_ACTIVE
        // AO directional visibility shares the AO buffer's layout, so it is
        // upscaled with the same bilateral weights below.
        vec4 ao_00 = texelFetch(colortex17, i, 0);
        vec4 ao_10 = texelFetch(colortex17, p10, 0);
        vec4 ao_01 = texelFetch(colortex17, p01, 0);
        vec4 ao_11 = texelFetch(colortex17, p11, 0);
#endif

        vec4 ambient_depths = textureGather(
            colortex14,
            (vec2(i) + 1.0) / vec2(ao_size),
            0
        );
        float ambient_depth_00 = ambient_depths.w;
        float ambient_depth_10 = ambient_depths.z;
        float ambient_depth_01 = ambient_depths.x;
        float ambient_depth_11 = ambient_depths.y;
#endif

        // Unpack gbuffer data

        mat4x2 data = mat4x2(
            unpack_unorm_2x8(gbuffer_data_0.x),
            unpack_unorm_2x8(gbuffer_data_0.y),
            unpack_unorm_2x8(gbuffer_data_0.z),
            unpack_unorm_2x8(gbuffer_data_0.w)
        );

        vec3 albedo = vec3(data[0], data[1].x);
        uint material_mask = uint(255.0 * data[1].y);
        vec3 flat_normal = decode_unit_vector(data[2]);
        vec2 light_levels = data[3];

        uint overlay_id = uint(255.0 * overlays.a);
        albedo = overlay_id == 0u ? albedo + overlays.rgb
                                  : albedo; // enchantment glint
        albedo = overlay_id == 1u && !is_hand
            ? 2.0 * albedo * overlays.rgb
            : albedo; // damage overlay

        // Get material and normal

        Material material = material_from(
            albedo,
            material_mask,
            position_world,
            flat_normal,
            light_levels
        );

        vec3 normal = flat_normal;
        bool parallax_shadow = false;

#ifdef LOD_MOD_ACTIVE
        if (!is_lod) {
#endif

#ifdef NORMAL_MAPPING
            normal = decode_unit_vector(gbuffer_data_1.xy);
#endif

#if defined SPECULAR_MAPPING || defined SPECULAR_MAP_REQUIRED
            vec4 specular_map = vec4(
                unpack_unorm_2x8(gbuffer_data_1.z),
                unpack_unorm_2x8(gbuffer_data_1.w)
            );
#ifdef SPECULAR_MAPPING
            decode_specular_map(specular_map, material, parallax_shadow);
#else
            decode_emission_map(specular_map, material, parallax_shadow);
#endif
#elif defined NORMAL_MAPPING
            parallax_shadow = gbuffer_data_1.z >= 0.5;
#endif

#ifdef LOD_MOD_ACTIVE
        }
#endif

        // Surface wetness & rain puddles

#if defined WORLD_OVERWORLD && WETNESS_MODE != WETNESS_MODE_OFF
        if (wetness > eps && biome_may_rain > eps) {
            apply_surface_wetness(
                flat_normal,
                light_levels,
                material.porosity,
                material.is_metal,
                material.albedo,
                material.f0,
                material.roughness,
                material.ssr_multiplier
            );
            bool puddle = get_rain_puddles(
                position_world,
                flat_normal,
                light_levels,
                material.porosity,
                material_mask,
                normal,
                material.albedo,
                material.f0,
                material.roughness,
                material.ssr_multiplier
            );
        }
#endif

#ifdef DSSAO_ENABLED
        // Upscale ambient occlusion

        float lin_z = screen_to_view_space_depth(
            combined_projection_matrix_inverse,
            depth
        );

#define depth_weight(reversed_depth) \
    exp2( \
        -10.0 \
        * abs( \
            screen_to_view_space_depth( \
                combined_projection_matrix_inverse, \
                1.0 - reversed_depth \
            ) \
            - lin_z \
        ) \
    )
        float w00 = depth_weight(ambient_depth_00) * (1.0 - f.x) * (1.0 - f.y);
        float w10 = depth_weight(ambient_depth_10) * (f.x - f.x * f.y);
        float w01 = depth_weight(ambient_depth_01) * (f.y - f.x * f.y);
        float w11 = depth_weight(ambient_depth_11) * (f.x * f.y);
#undef depth_weight

        // Four-tap depth-aware AO upsampling. The directional visibility
        // payload uses the same weights so it stays registered to the scalar
        // AO and bent normal.
        vec2 ambient_upscaled;
#if !defined SSPT_ACTIVE
        vec4 ao_upscaled;
        vec3 bent_normal_view;
#endif
        float weight_sum = w00 + w10 + w01 + w11;

        if (weight_sum > eps) {
            float inv_weight_sum = rcp(weight_sum);
            ambient_upscaled = (ambient_00.xy * w00 + ambient_10.xy * w10
                + ambient_01.xy * w01 + ambient_11.xy * w11) * inv_weight_sum;
#if !defined SSPT_ACTIVE
            bent_normal_view = normalize_safe(
                decode_unit_vector(ambient_00.zw) * w00
                + decode_unit_vector(ambient_10.zw) * w10
                + decode_unit_vector(ambient_01.zw) * w01
                + decode_unit_vector(ambient_11.zw) * w11
            );
            ao_upscaled = (ao_00 * w00 + ao_10 * w10
                + ao_01 * w01 + ao_11 * w11) * inv_weight_sum;
#endif
        } else {
            // If all four depth weights underflow at a hard surface boundary,
            // select the closest-depth AO sample instead of blindly taking
            // the upper-left tap (which may belong to a different surface).
            float dz00 = abs(screen_to_view_space_depth(
                combined_projection_matrix_inverse,
                1.0 - ambient_depth_00
            ) - lin_z);
            float dz10 = abs(screen_to_view_space_depth(
                combined_projection_matrix_inverse,
                1.0 - ambient_depth_10
            ) - lin_z);
            float dz01 = abs(screen_to_view_space_depth(
                combined_projection_matrix_inverse,
                1.0 - ambient_depth_01
            ) - lin_z);
            float dz11 = abs(screen_to_view_space_depth(
                combined_projection_matrix_inverse,
                1.0 - ambient_depth_11
            ) - lin_z);

            ambient_upscaled = ambient_00.xy;
#if !defined SSPT_ACTIVE
            bent_normal_view = decode_unit_vector(ambient_00.zw);
            ao_upscaled = ao_00;
#endif
            float best_dz = dz00;
            if (dz10 < best_dz) {
                best_dz = dz10;
                ambient_upscaled = ambient_10.xy;
#if !defined SSPT_ACTIVE
                bent_normal_view = decode_unit_vector(ambient_10.zw);
                ao_upscaled = ao_10;
#endif
            }
            if (dz01 < best_dz) {
                best_dz = dz01;
                ambient_upscaled = ambient_01.xy;
#if !defined SSPT_ACTIVE
                bent_normal_view = decode_unit_vector(ambient_01.zw);
                ao_upscaled = ao_01;
#endif
            }
            if (dz11 < best_dz) {
                ambient_upscaled = ambient_11.xy;
#if !defined SSPT_ACTIVE
                bent_normal_view = decode_unit_vector(ambient_11.zw);
                ao_upscaled = ao_11;
#endif
            }
        }

        float ao = ambient_upscaled.x;
        float ambient_sss = ambient_upscaled.y;

#if !defined SSPT_ACTIVE
        vec3 directional_visibility = clamp01(ao_upscaled.xyz);
        vec3 bent_normal = normalize_safe(
            mat3(gbufferModelViewInverse) * bent_normal_view
        );

        // Sense check bent normal
        if (dot(bent_normal, normal) < eps) {
            bent_normal = normal;
        }
#else
        vec3 directional_visibility = vec3(1.0);
        vec3 bent_normal = normal;
#endif

        // No AO/bent normal on hand
        if (is_hand) {
            ao = 1.0;
            bent_normal = normal;
            directional_visibility = vec3(1.0);
        }
#else
        float ao = 1.0;
        float ambient_sss = 0.0;
        vec3 bent_normal = normal;
        vec3 directional_visibility = vec3(1.0);
#endif

        // Calculate lighting dot products

        float NoL = dot(normal, light_dir);
        float NoV = clamp01(dot(normal, -direction_world));
        float LoV = dot(light_dir, -direction_world);
        float halfway_norm = inversesqrt(max(2.0 * LoV + 2.0, eps));
        float NoH = (NoL + NoV) * halfway_norm;
        float LoH = LoV * halfway_norm + halfway_norm;

        // Cloud shadows

#if defined WORLD_OVERWORLD && defined CLOUD_SHADOWS
        float cloud_shadows = get_cloud_shadows(colortex8, position_scene);
#else
        const float cloud_shadows = 1.0;
#endif

        // Shadows

#if defined WORLD_OVERWORLD || defined WORLD_END
        vec3 shadows = vec3(0.0);
        float shadow_distance_fade = 1.0;
        float sss_depth = 0.0;
        vec3 sss_tint = vec3(1.0);

        if (NoL > 1e-3 || material.sss_amount > 1e-3) {
            // Calculate near shadows
            vec3 shadow_near = vec3(0.0);
            float shadow_distant = 0.0;
            float sss_depth_near = 0.0;
            float sss_depth_distant = 0.0;
            vec3 sss_tint_near = vec3(1.0);

#ifdef SHADOW
            shadow_near = get_filtered_shadows(
                position_scene,
                flat_normal,
                light_levels.y,
                cloud_shadows,
                material.sss_amount,
                shadow_distance_fade,
                sss_depth_near,
                sss_tint_near
            );
#endif

            // Calculate distant shadows
            if (shadow_distance_fade >= eps) {
#ifdef SHADOW_SSRT
                shadow_distant = get_screen_space_shadows(
                    uv,
                    position_view,
                    depth,
#ifdef LOD_MOD_ACTIVE
                    depth_lod,
#endif
                    light_levels.y,
                    material.sss_amount > eps,
                    sss_depth_distant
                );
#else
                shadow_distant = get_lightmap_shadows(light_levels.y);
#endif
            }

            shadows = mix(
                shadow_near,
                vec3(shadow_distant),
                clamp01(shadow_distance_fade)
            );

            sss_depth = mix(
                sss_depth_near,
                sss_depth_distant,
                clamp01(shadow_distance_fade)
            );

            sss_tint = mix(
                sss_tint_near,
                vec3(1.0),
                clamp01(shadow_distance_fade)
            );

            // Apply parallax shadow
#if defined POM && defined POM_SHADOW \
    && (defined SPECULAR_MAPPING || defined NORMAL_MAPPING)
            shadows *= float(!parallax_shadow);
#endif

        }
#else
        const vec3 shadows = vec3(1.0);
        const float shadow_distance_fade = 1.0;
        const float sss_depth = 0.0;
        const vec3 sss_tint = vec3(1.0);
#endif

        // Diffuse lighting

        vec3 sspt_direct_lighting;
        vec3 pre_albedo_lighting = get_diffuse_lighting(
            material,
            position_scene,
            normal,
            flat_normal,
            bent_normal,
            shadows,
            light_levels,
            ao,
            ambient_sss,
            sss_depth,
            sss_tint,
#ifdef CLOUD_SHADOWS
            cloud_shadows,
#endif
#ifdef SHADOW_SSRT
            0.0,
#else
            shadow_distance_fade,
#endif
            NoL,
            NoV,
            NoH,
            LoV,
            directional_visibility,
            sspt_direct_lighting
        );

        fragment_color = max0(pre_albedo_lighting) * material.albedo * rcp_pi
            * mix(1.0, metal_diffuse_amount, float(material.is_metal));

        // Specular highlight

#if defined WORLD_OVERWORLD || defined WORLD_END
        fragment_color
            += get_specular_highlight(material, NoL, NoV, LoV, LoH)
            * light_color * shadows * cloud_shadows;
#endif

        // Specular reflections

#if defined ENVIRONMENT_REFLECTIONS || defined SKY_REFLECTIONS
        if (material.ssr_multiplier > eps) {
            mat3 tbn = get_tbn_matrix(normal);

            fragment_color += get_specular_reflections(
                material,
                tbn,
                vec3(uv, depth),
                position_view,
                position_world,
                normal,
                flat_normal,
                direction_world,
                direction_world * tbn,
                light_levels.y,
                false
            );
        }
#endif

        // Apply fog

        float view_distance = length(position_view);
        float sspt_transmittance = 1.0;

#ifdef BORDER_FOG
#if defined WORLD_OVERWORLD
        vec3 horizon_dir = normalize(
            vec3(direction_world.xz, min(direction_world.y, -0.1)).xzy
        );
        vec3 horizon_color = texture(colortex4, project_sky(horizon_dir)).rgb;

        float horizon_factor
            = linear_step(0.1, 1.0, exp(-75.0 * sqr(sun_dir.y + 0.0496)));
        horizon_factor = clamp01(horizon_factor + step(0.01, rainStrength));
        horizon_factor = max(
            horizon_factor,
            dampen(linear_step(0.15, 0.05, direction_world.y))
        );

        vec3 border_fog_color
            = mix(atmosphere, horizon_color, sqr(horizon_factor))
            * (1.0 - biome_cave);
#else
        vec3 border_fog_color
            = texture(colortex4, project_sky(direction_world)).rgb;
#endif

        float border_fog = border_fog(position_scene, direction_world);
        fragment_color = mix(border_fog_color, fragment_color, border_fog);
        sspt_transmittance *= border_fog;
#endif

        vec4 fog = common_fog(view_distance, false);
        fragment_color = fragment_color * fog.a + fog.rgb;
        sspt_transmittance *= fog.a;

#if defined WORLD_OVERWORLD
        // Apply clouds in front of terrain

        if (sqr(clouds_apparent_distance) < length_squared(position_view)) {
            fragment_color
                = fragment_color * clouds_result.w + clouds_result.xyz;
            sspt_transmittance *= clouds_result.w;
        }

        // Apply rainbows in front of terrain

#ifdef RAINBOWS
        fragment_color = draw_rainbows(
            fragment_color,
            direction_world,
            min(view_distance,
                mix(clouds_apparent_distance,
                    1e6,
                    linear_step(1.0, 0.95, clouds_result.w)))
        );
#endif
#endif

#ifdef SSPT_ACTIVE
        direct_light_buffer = vec4(
            sspt_direct_lighting
                * mix(1.0, metal_diffuse_amount, float(material.is_metal)),
            material.f0.x
        );

        // Material emission; roughness is stored in alpha
        emissive_radiance = vec4(
            get_sspt_emission_radiance(
                int(material_mask),
                material.albedo,
                material.emission
            ) * rcp(tau) * EMISSION_STRENGTH,
            material.roughness
        );

        // Material color + diffuse weight for the traced indirect term;
        // attenuate by fog/cloud transmittance so SSPT stays behind fog.
        material_color = vec4(
            material.albedo * sspt_transmittance,
            mix(1.0, metal_diffuse_amount, float(material.is_metal))
        );
#else
        // The SSPT composite applies purkinje shift after adding indirect light;
        // when SSPT is disabled, apply it here.
        fragment_color = purkinje_shift(fragment_color, light_levels, sun_dir, eye_skylight);
#endif
    }
}
