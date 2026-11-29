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

#include "/lib/global.glsl"

layout(location = 0) out vec4 fragment_color;
layout(
    location = 1
) out vec4 gbuffer_data; // albedo, block ID, flat normal, light levels

/* RENDERTARGETS: 0,1 */

in vec2 light_levels;
in vec3 scene_pos;
in vec3 normal;
in vec4 tint;

flat in uint is_water;
flat in vec3 light_color;
flat in vec3 ambient_color;

#if defined PROGRAM_GBUFFERS_WATER
in vec2 atlas_tile_coord;
in vec3 tangent_pos;
flat in vec2 atlas_tile_offset;
flat in vec2 atlas_tile_scale;
#endif

#if defined WORLD_OVERWORLD
#include "/lib/atmos/overworld/parameters.glsl"
flat in OverworldFogParameters fog_params;
#endif

// ------------
//   Uniforms
// ------------

uniform sampler2D noisetex;

uniform sampler2D colortex4; // Sky map, lighting colors
uniform sampler2D colortex5; // Scene history
uniform sampler2D colortex7; // Volumetric fog scattering

#ifdef CLOUD_SHADOWS
uniform sampler2D colortex8; // Cloud shadow map
#endif

uniform sampler2D depthtex0;

#ifdef SHADOW
#ifdef WORLD_OVERWORLD
uniform sampler2D shadowtex0;
uniform sampler2DShadow shadowtex1;
#endif

#ifdef WORLD_END
uniform sampler2D shadowtex0;
uniform sampler2DShadow shadowtex1;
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

uniform float near;
uniform float far;

uniform float frameTimeCounter;
uniform float sunAngle;
uniform float rainStrength;
uniform float wetness;

uniform int worldTime;
uniform int moonPhase;
uniform int frameCounter;

uniform int isEyeInWater;
uniform float blindness;
uniform float nightVision;
uniform float darknessFactor;
uniform float eyeAltitude;

uniform vec3 light_dir;
uniform vec3 sun_dir;
uniform vec3 moon_dir;

uniform vec2 view_res;
uniform vec2 view_pixel_size;
uniform vec2 taa_offset;

uniform float eye_skylight;

uniform float biome_cave;
uniform float biome_may_rain;
uniform float biome_may_snow;

uniform float time_sunrise;
uniform float time_noon;
uniform float time_sunset;
uniform float time_midnight;

#if defined PROGRAM_GBUFFERS_ENTITIES_TRANSLUCENT
uniform vec4 entityColor;
#endif

// ------------
//   Includes
// ------------

#define TEMPORAL_REPROJECTION

#ifdef SHADOW_COLOR
#undef SHADOW_COLOR
#endif

#if defined PROGRAM_GBUFFERS_TEXTURED \
    || defined PROGRAM_GBUFFERS_PARTICLES_TRANSLUCENT
#define NO_NORMAL
#endif

#include "/lib/atmos/simpleFog.glsl"
#include "/lib/light/colors.glsl"
#include "/lib/brdf/material.glsl"
#include "/lib/brdf/hammon.glsl"
#include "/lib/util/sphericalHarmonics.glsl"
#if !defined INCLUDE_LIGHTING_HANDHELD
#define INCLUDE_LIGHTING_HANDHELD

#include "/lib/light/colors.glsl"
#include "/lib/util/math.glsl"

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

uniform sampler2D colortex30; // hardcoded emitter colors

float luminance(vec3 color) {
    return dot(color, vec3(0.2125, 0.7154, 0.0721));
}

vec3 emitter_palette(int index) {
    // Compact fallback colors matching the primary light-data rows
    if (index == 0) return vec3(12.0);                 // sea lantern, nether star
    if (index == 1) return vec3(6.0);                  // end rod
    if (index == 2) return vec3(1.0);                  // glow lichen
    if (index == 3) return vec3(14.0, 7.7, 3.8);       // strong golden
    if (index == 4) return vec3(8.0, 4.6, 2.4);        // lanterns
    if (index == 5) return vec3(6.0, 3.4, 1.8);        // weak golden
    if (index == 6) return vec3(5.0, 0.9, 0.5);        // redstone
    if (index == 7) return vec3(7.0, 2.7, 0.7);        // lava
    if (index == 11 || index == 12) return vec3(2.7, 4.4, 6.0); // soul, beacon
    if (index == 19) return vec3(6.9, 8.0, 3.5);       // verdant froglight
    if (index == 20) return vec3(6.0, 3.5, 8.0);       // pearlescent froglight
    if (index == 28) return vec3(3.3, 5.2, 3.9);       // copper
    return vec3(8.0, 4.6, 2.4);
}

vec3 get_handheld_light_color(int held_item_id, int held_item_light_value) {
    // Primary convention: emittable IDs 10032..10079 map 1:1 to the table
    int emitter_index = held_item_id - 10032;

    // Older block-ID convention: map the common emitter categories onto
    // matching entries of the same table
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

    bool is_emitter = emitter_index >= 0 && emitter_index < 48;

    vec3 emitter_color = vec3(0.0);
    if (is_emitter) {
        emitter_color = texelFetch(
            colortex30,
            ivec2(emitter_index, 0),
            0
        ).rgb;

        // Guarantee a color even if the compute table is unavailable
        if (max_of(emitter_color) <= eps) {
            emitter_color = emitter_palette(emitter_index);
        }
    }

    float light_value = float(held_item_light_value);

    // Some setups report no held light value for emitter items; use the
    // table magnitude so the light still exists
    if (light_value <= 0.0 && max_of(emitter_color) > eps) {
        light_value = clamp(max_of(emitter_color), 0.0, 15.0);
    }

    if (light_value <= 0.0) {
        return vec3(0.0);
    }

    vec3 vanilla_color = (blocklight_color * blocklight_scale * rcp(15.0))
        * light_value;

    // Empty/unavailable table entries fall back to the vanilla tint
    if (max_of(emitter_color) <= eps) {
        return vanilla_color;
    }

    // Table entries already carry their own magnitude and color; scale that
    // directly so emitter hues stay vivid
    // Table colors already carry their own brightness; applying a large
    // extra gain tone-maps bright emitters toward white and destroys the hue
    return emitter_color * (light_value * rcp(15.0));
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
    float shadow
) {
    // Transmittance-based SSS
    if (sss_amount < eps) {
        return vec3(0.0);
    }

    vec3 coeff = albedo * inversesqrt(dot(albedo, luminance_weights) + eps);
    coeff = 0.75 * clamp01(coeff);
    coeff = (1.0 - coeff) * sss_density / sss_amount;

    float phase
        = mix(isotropic_phase, henyey_greenstein_phase(-LoV, 0.7), 0.33);

    vec3 sss = sss_scale * phase * exp2(-coeff * sss_depth) * dampen(sss_amount)
        * pi;

#ifdef SSS_SHEEN
    vec3 sheen = (0.8 * SSS_INTENSITY * SSS_SHEEN_INTENSITY) * rcp(albedo + eps)
        * exp2(-1.0 * coeff * sss_depth) * henyey_greenstein_phase(-LoV, 0.5)
        * linear_step(-0.8, -0.2, -LoV);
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
    float shadow
) {
    // Blur-based SSS
    float sss = 0.06 * sss_scale * pi;
#ifdef SSS_SHEEN
    vec3 sheen = (0.8 * SSS_SHEEN_INTENSITY) * rcp(albedo + eps)
        * henyey_greenstein_phase(-LoV, 0.5)
        * linear_step(-0.8, -0.2, -LoV) * shadow;
    return sss + sheen * sheen_amount;
#else
    return vec3(sss);
#endif
}
#endif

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

    falloff *= sqr(ao);
    return falloff;
}

float get_skylight_falloff(float skylight) {
#if defined WORLD_OVERWORLD
    return sqr(skylight);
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

    float blocklight_falloff
        = get_blocklight_falloff(light_levels.x, light_levels.y, ao);

    vec3 mc_blocklight = blocklight_falloff
        * (blocklight_scale * blocklight_color);
    lighting += mc_blocklight;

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

    vec3 skylight = ambient_color * ao;
    vec3 skylight_up = skylight;

    // Hammon-style multiple-scattering fill keeps rough surfaces from going
    // flat under the directional SH skylight.
    skylight += 0.1159 * material.roughness * ambient_color;

    // Skylight SSS
    skylight = mix(skylight, 0.5 * skylight_up * ao, material.sss_amount);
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
#ifdef CLOUD_SHADOWS
    float cloud_shadows,
#endif
    float shadow_distance_fade,
    float NoL,
    float NoV,
    float NoH,
    float LoV,
    vec3 directional_visibility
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
        pi * diffuse_hammon(
            material.roughness,
            material.f0.x,
            NoL,
            NoV,
            NoH,
            LoV
        ) * (1.0 - 0.5 * material.sss_amount)
    );

    vec3 bounced = vec3(0.0);
#if SHADER_AO != SHADER_AO_NONE && !defined SSPT_ACTIVE
    bounced = 0.033 * (1.0 - shadows) * (1.0 - 0.1 * max0(normal.y))
        * pow1d5(ao + eps) * pow4(light_levels.y) * BOUNCED_LIGHT_I;
#endif

    vec3 sss = sss_approx(
                   material.albedo,
                   material.sss_amount,
                   material.sheen_amount,
                   mix(sss_depth, 0.0, shadow_distance_fade),
                   LoV,
                   shadows.x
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
            pi * diffuse_hammon(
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

    lighting += get_sky_lighting(
        material,
        bent_normal,
        light_levels,
        ao,
        ambient_sss,
        directional_lighting,
        directional_visibility
    );

    // Blocklight

    lighting += get_block_lighting(
        scene_pos,
        flat_normal,
        light_levels,
        ao,
        directional_lighting
    );

    lighting += material.emission * emission_scale;

#if defined WORLD_OVERWORLD
    // Cave lighting

    lighting += 0.15 * CAVE_LIGHTING_I * directional_lighting * ao
        * (1.0 - light_levels.y * light_levels.y)
        * (1.0 - 0.7 * darknessFactor);
    lighting += nightVision * night_vision_scale * directional_lighting * ao;
#endif

    return max0(lighting) * material.albedo * rcp_pi
        * mix(1.0, metal_diffuse_amount, float(material.is_metal));
}

#include "/lib/light/pcss.glsl"
#include "/lib/brdf/specular.glsl"
#include "/lib/util/lodMod.glsl"
#include "/lib/brdf/material.glsl"
#include "/lib/util/color.glsl"
#include "/lib/util/encode.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/spaceConversion.glsl"

#ifdef CLOUD_SHADOWS
#include "/lib/atmos/clouds/shadow.glsl"
#endif

void main() {
    // Clip to TAAU viewport

    vec2 coord = gl_FragCoord.xy * view_pixel_size * rcp(taau_render_scale);

#if defined TAA && defined TAAU
    if (clamp01(coord) != coord) {
        discard;
    }
#endif

    // Overdraw fade

    float dh_fade_start_distance
        = max0(far - DH_OVERDRAW_DISTANCE - DH_OVERDRAW_FADE_LENGTH);
    float dh_fade_end_distance = max0(far - DH_OVERDRAW_DISTANCE);
    float view_distance = length(scene_pos);

    float dither = interleaved_gradient_noise(gl_FragCoord.xy, frameCounter);
    float fade = smoothstep(
        dh_fade_start_distance,
        dh_fade_end_distance,
        view_distance
    );

    if (dither > fade) {
        discard;
        return;
    }

    // Encode gbuffer data

    gbuffer_data.x = pack_unorm_2x8(tint.rg);
    gbuffer_data.y
        = pack_unorm_2x8(tint.b, clamp01(((is_water == 1) ? rcp(255.0) : 0.0)));
    gbuffer_data.z = pack_unorm_2x8(encode_unit_vector(normal));
    gbuffer_data.w = pack_unorm_2x8(dither_8bit(light_levels, 0.5));

    if (is_water == 1.0) {
        fragment_color = vec4(0.0);
        return;
    }

    // Space conversions

    float back_depth_mc = texelFetch(depthtex0, ivec2(gl_FragCoord.xy), 0).x;
    float back_depth_dh = texelFetch(dhDepthTex1, ivec2(gl_FragCoord.xy), 0).x;
    bool back_is_dh_terrain = is_lod_terrain(back_depth_mc, back_depth_dh);

    // Prevent water behind terrain from rendering on top of it
    float dh_depth_linear
        = screen_to_view_space_depth(dhProjectionInverse, gl_FragCoord.z);
    float mc_depth_linear
        = screen_to_view_space_depth(gbufferProjectionInverse, back_depth_mc);

    if (mc_depth_linear < dh_depth_linear && back_depth_mc != 1.0) {
        discard;
        return;
    }

    vec3 world_pos = scene_pos + cameraPosition;
    vec3 world_dir = normalize(scene_pos - gbufferModelViewInverse[3].xyz);

    vec3 view_back_pos = back_is_dh_terrain
        ? screen_to_view_space(vec3(coord, back_depth_dh), true, true)
        : screen_to_view_space(vec3(coord, back_depth_mc), true, false);
    vec3 scene_back_pos = view_to_scene_space(view_back_pos);

    float layer_dist = length(
        scene_pos - scene_back_pos
    ); // distance to solid layer along view ray

    // Get material and normal

    Material material;
    fragment_color = tint;

    vec2 adjusted_light_levels = light_levels;
    material = material_from(
        fragment_color.rgb,
        0u,
        world_pos,
        normal,
        adjusted_light_levels
    );

    // Shadows

#ifndef NO_NORMAL
    float NoL = dot(normal, light_dir);
#else
    float NoL = 1.0;
#endif
    float NoV = clamp01(dot(normal, -world_dir));
    float LoV = dot(light_dir, -world_dir);
    float halfway_norm = inversesqrt(2.0 * LoV + 2.0);
    float NoH = (NoL + NoV) * halfway_norm;
    float LoH = LoV * halfway_norm + halfway_norm;

    vec3 shadows = vec3(pow8(light_levels.y));
#define sss_depth 0.0
#define shadow_distance_fade 0.0

#ifdef CLOUD_SHADOWS
    float cloud_shadows = get_cloud_shadows(colortex8, scene_pos);
    shadows *= cloud_shadows;
#endif

    fragment_color.rgb = get_diffuse_lighting(
        material,
        scene_pos,
        normal,
        normal,
        normal,
        shadows,
        light_levels,
        1.0,
        0.0,
        sss_depth,
#ifdef CLOUD_SHADOWS
        cloud_shadows,
#endif
        shadow_distance_fade,
        NoL,
        NoV,
        NoH,
        LoV,
        vec3(1.0) // No directional visibility available in gbuffers
    );

    // Apply fog

    vec4 fog = common_fog(length(scene_pos), false);
    fragment_color.rgb = fragment_color.rgb * fog.a + fog.rgb;

    fragment_color.a *= border_fog(scene_pos, world_dir);
}
