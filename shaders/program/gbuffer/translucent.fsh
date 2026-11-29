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

#ifdef DIRECTIONAL_LIGHTMAPS
#define INCLUDE_LIGHT_DIRECTIONAL_LIGHTMAPS

vec2 get_directional_lightmaps(
    vec2 light_levels,
    vec3 normal,
    vec2 blocklight_gradient,
    vec2 skylight_gradient,
    mat2x3 position_gradient
) {
    vec2 lightmap_mul = vec2(1.0);

    // Blocklight
    vec3 blocklight_dir = position_gradient * blocklight_gradient;
    float blocklight_dir_len_sq = length_squared(blocklight_dir);

    if (max(light_levels.x, 0.0) > 1e-3
        && length_squared(blocklight_gradient) > 1e-12
        && blocklight_dir_len_sq > 1e-12) {
        blocklight_dir *= inversesqrt(blocklight_dir_len_sq);

        float directional_blocklight = clamp01(
            dot(blocklight_dir, normal) + 0.8
        ) * DIRECTIONAL_LIGHTMAPS_INTENSITY
          + (1.0 - DIRECTIONAL_LIGHTMAPS_INTENSITY);

        lightmap_mul.x = directional_blocklight
            * inversesqrt(sqrt(max(light_levels.x, 0.0)) + eps);
    }

    // Skylight
    vec3 skylight_dir = position_gradient * skylight_gradient;
    float skylight_dir_len_sq = length_squared(skylight_dir);

    if (max(light_levels.y, 0.0) > 1e-3
        && length_squared(skylight_gradient) > 1e-12
        && skylight_dir_len_sq > 1e-12) {
        skylight_dir *= inversesqrt(skylight_dir_len_sq);

        float directional_skylight = clamp01(
            dot(skylight_dir, normal) + 0.8
        ) * DIRECTIONAL_LIGHTMAPS_INTENSITY
          + (1.0 - DIRECTIONAL_LIGHTMAPS_INTENSITY);

        lightmap_mul.y = directional_skylight
            * inversesqrt(sqrt(max(light_levels.y, 0.0)) + eps);
    }

    return lightmap_mul;
}
#endif

#ifdef PROGRAM_GBUFFERS_WATER
layout(location = 0) out vec4 refraction_data;
layout(location = 1) out vec4 fragment_color;

/* RENDERTARGETS: 3,13 */
#else
layout(location = 0) out vec4 fragment_color;

/* RENDERTARGETS: 13 */
#endif

in vec2 uv;
in vec3 position_view;
in vec3 position_scene;
in vec4 tint;

#if defined COLORWHEEL
vec2 light_levels;
#else
in vec2 light_levels;
#endif

flat in uint material_mask;
flat in mat3 tbn;

#if defined PROGRAM_GBUFFERS_WATER
in vec2 atlas_tile_coord;
in vec3 position_tangent;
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

uniform sampler2D gtexture;
uniform sampler2D normals;
uniform sampler2D specular;

uniform sampler2D colortex4; // Sky map, lighting colors
uniform sampler2D colortex5; // Previous frame image (for reflections)
uniform sampler2D colortex7; // Previous frame fog scattering (for reflections)

#ifdef CLOUD_SHADOWS
uniform sampler2D colortex8; // Cloud shadow map
#endif

uniform sampler2D depthtex1;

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

#if defined PROGRAM_GBUFFERS_ENTITIES_TRANSLUCENT \
    || defined PROGRAM_GBUFFERS_LIGHTNING
uniform int entityId;
uniform vec4 entityColor;
#endif

vec3 light_color, ambient_color;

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
#include "/lib/light/emitter.glsl"
#include "/lib/brdf/material.glsl"
#include "/lib/brdf/hammon.glsl"
#include "/lib/util/sphericalHarmonics.glsl"
#if !defined INCLUDE_LIGHTING_HANDHELD
#define INCLUDE_LIGHTING_HANDHELD

#include "/lib/light/colors.glsl"
#include "/lib/light/emitter.glsl"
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

    lighting += get_emitter_lum_color(material.albedo)
        * get_emitter_brightness(int(material_mask))
        * emission_scale * rcp_pi;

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

#define PCSS_SHADOWS
#include "/lib/light/pcss.glsl"
#include "/lib/brdf/specular.glsl"
#include "/lib/util/lodMod.glsl"
#include "/lib/util/color.glsl"

#include "/lib/brdf/material.glsl"
#include "/lib/vertex/displacement.glsl"
#include "/lib/util/color.glsl"
#include "/lib/util/encode.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/spaceConversion.glsl"

#ifdef CLOUD_SHADOWS
#include "/lib/atmos/clouds/shadow.glsl"
#endif

const float lod_bias = log2(taau_render_scale);

#if TEXTURE_FORMAT == TEXTURE_FORMAT_LAB
void decode_normal_map(vec3 normal_map, out vec3 normal, out float ao) {
    normal.xy = normal_map.xy * 2.0 - 1.0;
    normal.z = sqrt(clamp01(1.0 - dot(normal.xy, normal.xy)));
    ao = normal_map.z;
}
#elif TEXTURE_FORMAT == TEXTURE_FORMAT_OLD
void decode_normal_map(vec3 normal_map, out vec3 normal, out float ao) {
    normal = normal_map * 2.0 - 1.0;
    ao = length(normal);
    normal *= rcp(ao);
}
#endif

#if defined PROGRAM_GBUFFERS_WATER
Material get_water_material(
    vec3 direction_world,
    vec3 normal,
    float layer_dist,
    out float alpha
) {
    Material material = water_material;
    alpha = 0.01;

    // Water texture

#if WATER_TEXTURE == WATER_TEXTURE_HIGHLIGHT \
    || WATER_TEXTURE == WATER_TEXTURE_HIGHLIGHT_UNDERGROUND
    vec4 base_color = texture(gtexture, uv, lod_bias);
    float texture_highlight = clamp01(WATER_TEXTURE_INTENSITY * dampen(
        0.5 * sqr(linear_step(0.63, 1.0, base_color.r)) + 0.03 * base_color.r
    ));
#if WATER_TEXTURE == WATER_TEXTURE_HIGHLIGHT_UNDERGROUND
    texture_highlight *= 1.0 - cube(linear_step(0.0, 0.5, light_levels.y));
#endif

    material.albedo
        = clamp01(0.5 * exp(-2.0 * water_absorption_coeff) * texture_highlight);
    material.roughness += 0.3 * texture_highlight;
    alpha += texture_highlight;
#elif WATER_TEXTURE == WATER_TEXTURE_VANILLA
    vec4 base_color = texture(gtexture, uv, lod_bias) * tint;
    material.albedo = srgb_eotf_inv(base_color.rgb * base_color.a)
        * rec709_to_working_color;
    alpha = base_color.a;
#endif

    // Water edge highlight

#ifdef WATER_EDGE_HIGHLIGHT
    float dist = layer_dist * max(abs(direction_world.y), eps);

#if WATER_TEXTURE == WATER_TEXTURE_HIGHLIGHT \
    || WATER_TEXTURE == WATER_TEXTURE_HIGHLIGHT_UNDERGROUND
    float edge_highlight
        = cube(max0(1.0 - 2.0 * dist)) * (1.0 + 8.0 * texture_highlight);
#else
    float edge_highlight = cube(max0(1.0 - 2.0 * dist));
#endif
    edge_highlight *= WATER_EDGE_HIGHLIGHT_INTENSITY * max0(normal.y)
        * (1.0 - 0.5 * sqr(light_levels.y));
    ;

    vec3 edge_color = vec3(1.0);
#ifdef BIOME_WATER_COLOR
    // Tint the edge highlight with the biome water color
    edge_color = srgb_eotf_inv(tint.rgb) * rec709_to_working_color;
    edge_color *= rcp(max(dot(edge_color, luminance_weights_rec2020), eps));
#endif

    material.albedo += 0.1 * edge_highlight * edge_color
        / mix(1.0,
              max(dot(ambient_color, luminance_weights_rec2020), 0.5),
              light_levels.y);
    material.albedo = clamp01(material.albedo);
    alpha += edge_highlight;
#endif

    return material;
}

vec4 water_absorption_approx(
    vec4 color,
    float sss_depth,
    float layer_dist,
    float LoV,
    float NoV,
    float cloud_shadows
) {
    vec3 biome_water_color = srgb_eotf_inv(tint.rgb) * rec709_to_working_color;
    vec3 absorption_coeff = biome_water_coeff(biome_water_color);
    float dist = layer_dist * float(isEyeInWater != 1 || NoV >= 0.0);

    mat2x3 water_fog = water_fog_simple(
        light_color * cloud_shadows,
        ambient_color,
        absorption_coeff,
        light_levels,
        dist,
        -LoV,
        sss_depth
    );

    float brightness_control = 1.0 - exp(-0.33 * layer_dist);
    brightness_control *= max(light_levels.x, light_levels.y);

    return vec4(
        color.rgb
            + water_fog[0] * (1.0 + 6.0 * sqr(water_fog[1]))
                * brightness_control,
        1.0 - water_fog[1].x
    );
}

// Parallax nether portal effect inspired by Complementary Reimagined Shaders by
// EminGT Thanks to Emin for letting me use his idea!

vec2 get_uv_from_local_coord(vec2 local_coord) {
    return atlas_tile_offset + atlas_tile_scale * fract(local_coord);
}

vec2 get_local_coord_from_uv(vec2 uv) {
    return (uv - atlas_tile_offset) * rcp(atlas_tile_scale);
}

vec4 draw_nether_portal(vec3 direction_world, float layer_dist) {
    const int step_count = 20;
    const float parallax_depth = 0.2;
    const float portal_brightness = 4.0;
    const float density_threshold = 0.6;
    const float depth_step = rcp(float(step_count));

    float dither = interleaved_gradient_noise(gl_FragCoord.xy, frameCounter);

    vec3 direction_tangent = -normalize(position_tangent);
    mat2 uv_gradient = mat2(dFdx(uv), dFdy(uv));

    vec3 ray_step
        = vec3(
              direction_tangent.xy * rcp(-direction_tangent.z) * parallax_depth,
              1.0
          )
        * depth_step;
    vec3 pos = vec3(atlas_tile_coord + ray_step.xy * dither, 0.0);

    vec4 result = vec4(0.0);

    for (uint i = 0; i < step_count; ++i) {
        vec4 col = textureGrad(
            gtexture,
            get_uv_from_local_coord(pos.xy),
            uv_gradient[0],
            uv_gradient[1]
        );

        float density = dot(col.rgb, luminance_weights_rec709);
        density = linear_step(0.0, density_threshold, density);
        density = max(density, 0.23);
        density *= 1.0 - depth_step * (i + dither);

        result += col * density;

        pos += ray_step;
    }

    // Edge highlight
    float dist = layer_dist * max_of(abs(direction_world));
    float edge_highlight = cube(max0(1.0 - 2.0 * dist));
    result *= 1.0 + 2.0 * edge_highlight;

    return clamp01(result * portal_brightness * depth_step);
}

#else
vec4 draw_nether_portal(vec3 direction_world, float layer_dist) {
    return vec4(0.0);
}
#endif

void main() {
#if defined DIRECTIONAL_LIGHTMAPS && defined NORMAL_MAPPING \
    && !defined NO_NORMAL && !defined COLORWHEEL
    // Capture screen-space derivatives before any non-uniform control flow.
    vec2 directional_blocklight_gradient = vec2(
        dFdx(light_levels.x), dFdy(light_levels.x)
    );
    vec2 directional_skylight_gradient = vec2(
        dFdx(light_levels.y), dFdy(light_levels.y)
    );
    mat2x3 directional_position_gradient = mat2x3(
        dFdx(position_scene), dFdy(position_scene)
    );
#endif

    vec2 coord = gl_FragCoord.xy * view_pixel_size * rcp(taau_render_scale);

    // Clip to TAAU viewport

#if defined TAA && defined TAAU
    if (clamp01(coord) != coord) {
        discard;
    }
#endif

    // Get light colors

    light_color = texelFetch(colortex4, ivec2(191, 0), 0).rgb;
#if defined WORLD_OVERWORLD && defined DIRECTIONAL_SKYLIGHT
    ambient_color = texelFetch(colortex4, ivec2(191, 11), 0).rgb;
#else
    ambient_color = texelFetch(colortex4, ivec2(191, 1), 0).rgb;
#endif

    // Space conversions

    float depth0 = gl_FragCoord.z;
    float depth1 = texelFetch(depthtex1, ivec2(gl_FragCoord.xy), 0).x;

    vec3 world_pos = position_scene + cameraPosition;
    vec3 direction_world
        = normalize(position_scene - gbufferModelViewInverse[3].xyz);

    vec3 view_back_pos = screen_to_view_space(vec3(coord, depth1), true);

#ifdef LOD_MOD_ACTIVE
    float depth1_lod
        = texelFetch(lod_depth_tex_solid, ivec2(gl_FragCoord.xy), 0).x;

    if (is_lod_terrain(depth1, depth1_lod)) {
        view_back_pos
            = screen_to_view_space(vec3(coord, depth1_lod), true, true);
    }
#endif

    vec3 scene_back_pos = view_to_scene_space(view_back_pos);

    float layer_dist = distance(
        position_scene,
        scene_back_pos
    ); // distance to solid layer along view ray

    // Get material and normal

    Material material;
    vec3 normal = tbn[2];
    vec3 normal_tangent = vec3(0.0, 0.0, 1.0);

    bool is_water = material_mask == MATERIAL_WATER;
    bool is_nether_portal = material_mask == MATERIAL_NETHER_PORTAL;

    vec2 adjusted_light_levels = light_levels;

#ifdef NO_NORMAL
    // No normal vector => make one from screen-space partial derivatives
    // NB: It is important to do this before the alpha discard, otherwise it
    // creates issues on the outline of things
    normal = normalize(cross(dFdx(position_scene), dFdy(position_scene)));
#endif

    //------------------------------------------------------------------------//
    if (is_water) {
#ifdef PROGRAM_GBUFFERS_WATER
        material = get_water_material(
            direction_world,
            normal,
            layer_dist,
            fragment_color.a
        );

#ifdef WATER_WAVES
        if (true) {
            vec3 flat_normal = tbn[2];

#ifdef LOD_MOD_ACTIVE
            mat3 tbn_fixed = tbn;
            if (normal.y > 0.99) {
                // Top surface: Use hardcoded TBN matrix pointing upwards that
                // is the same for LoD water and regular water
                tbn_fixed = mat3(
                    vec3(1.0, 0.0, 0.0),
                    vec3(0.0, 0.0, 1.0),
                    vec3(0.0, 1.0, 0.0)
                );
            }
#else
#define tbn_fixed tbn
#endif

            vec3 world_pos = position_scene + cameraPosition;

            vec2 coord = -(world_pos * tbn_fixed).xy;

            bool vertical_side = abs(flat_normal.y) < eps;
            bool flowing_water = abs(flat_normal.y) < 0.99 || vertical_side;

            vec2 flow_dir = vec2(0.0);
            if (vertical_side) {
                // Calculate downward direction in tangent space.
                flow_dir = (vec3(0.0, 1.0, 0.0) * tbn_fixed).xy;
            } else {
                flow_dir
                    = flowing_water ? normalize(flat_normal.xz) : vec2(0.0);
            }

#ifdef WATER_PARALLAX
            vec3 direction_tangent = direction_world * tbn_fixed;
            coord = get_water_parallax_coord(
                direction_tangent,
                coord,
                flow_dir,
                flowing_water
            );
#endif

            normal_tangent = get_water_normal(
                world_pos,
                flat_normal,
                coord,
                flow_dir,
                light_levels.y,
                flowing_water
            );
            normal = tbn_fixed * normal_tangent;
        }
#endif
#endif
        //------------------------------------------------------------------------//
    } else {
        // Sample textures

#if defined COLORWHEEL
        fragment_color = texture(gtexture, uv, lod_bias);

        float ao;
        vec4 overlayColor;

        clrwl_computeFragment(fragment_color, fragment_color, light_levels, ao, overlayColor);
        light_levels = clamp((light_levels - 1.0 / 32.0) * 32.0 / 30.0, 0.0, 1.0);

        adjusted_light_levels = light_levels;
#else
        fragment_color = texture(gtexture, uv, lod_bias) * tint;
#endif

#ifdef NORMAL_MAPPING
        vec3 normal_map = texture(normals, uv, lod_bias).xyz;
#endif
#if defined SPECULAR_MAPPING || defined SPECULAR_MAP_REQUIRED
        vec4 specular_map = texture(specular, uv, lod_bias);
#endif

#ifdef FANCY_NETHER_PORTAL
        if (is_nether_portal) {
            fragment_color = draw_nether_portal(direction_world, layer_dist);
        }
#endif

#if defined COLORWHEEL
        fragment_color.rgb =
            mix(fragment_color.rgb, overlayColor.rgb, overlayColor.a);
#elif defined PROGRAM_GBUFFERS_ENTITIES_TRANSLUCENT
        // Lightning (old versions)
        if (material_mask == MATERIAL_LIGHTNING_BOLT) {
            fragment_color = vec4(1.0);
        }

        // Hit mob tint
        fragment_color.rgb
            = mix(fragment_color.rgb, entityColor.rgb, entityColor.a);
#endif

        if (fragment_color.a < 0.1) {
            discard;
            return;
        }

#if defined IRIS_INLINE_GLINT
        if (mc_hasGlint()) {
            fragment_color.rgb += sqr(mc_sampleGlint());
        }
#endif

        material = material_from(
            fragment_color.rgb,
            material_mask,
            world_pos,
            tbn[2],
            adjusted_light_levels
        );

#if defined PROGRAM_GBUFFERS_LIGHTNING
        if (material_mask == MATERIAL_DRAGON_BEAM) {
            material.albedo *= tint.a;
        } else {
            material.albedo = vec3(1.0);
            material.emission = vec3(1.0);
        }
#endif

        //--//

#if defined NORMAL_MAPPING && !defined NO_NORMAL
        float material_ao;
        decode_normal_map(normal_map, normal_tangent, material_ao);

        normal = tbn * normal_tangent;

#ifdef TEXTURE_AO
        adjusted_light_levels *= mix(0.7, 1.0, material_ao);
#endif

#if defined DIRECTIONAL_LIGHTMAPS && !defined NO_NORMAL && !defined COLORWHEEL
        adjusted_light_levels *= get_directional_lightmaps(
            light_levels,
            normal,
            directional_blocklight_gradient,
            directional_skylight_gradient,
            directional_position_gradient
        );
#endif
#endif

#if defined SPECULAR_MAPPING || defined SPECULAR_MAP_REQUIRED
#ifdef SPECULAR_MAPPING
        decode_specular_map(specular_map, material);
#else
        decode_emission_map(specular_map, material);
#endif
#endif
    }

    // Shadows

#ifndef NO_NORMAL
    float NoL = dot(normal, light_dir);
#else
    float NoL = 1.0;
#endif
    float NoV = clamp01(dot(normal, -direction_world));
    float LoV = dot(light_dir, -direction_world);
    float halfway_norm = inversesqrt(2.0 * LoV + 2.0);
    float NoH = (NoL + NoV) * halfway_norm;
    float LoH = LoV * halfway_norm + halfway_norm;

#if defined WORLD_OVERWORLD && defined CLOUD_SHADOWS
    float cloud_shadows = get_cloud_shadows(colortex8, position_scene);
#else
#define cloud_shadows 1.0
#endif

#if defined SHADOW && (defined WORLD_OVERWORLD || defined WORLD_END)
    float sss_depth = 0.0;
    float shadow_distance_fade = 0.0;
    vec3 shadows = get_filtered_shadows(
        position_scene,
        tbn[2],
        adjusted_light_levels.y,
        cloud_shadows,
        material.sss_amount,
        shadow_distance_fade,
        sss_depth
    );
#else
#define sss_depth 0.0
#define shadow_distance_fade 0.0
    vec3 shadows = vec3(pow8(adjusted_light_levels.y));
#endif

    // Diffuse lighting

    fragment_color.rgb
        = get_diffuse_lighting(
              material,
              position_scene,
              normal,
              tbn[2],
              tbn[2],
              shadows,
              adjusted_light_levels,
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
          )
        * fragment_color.a;

    // Specular highlight

#if (defined WORLD_OVERWORLD || defined WORLD_END) && !defined NO_NORMAL
    fragment_color.rgb
        += get_specular_highlight(material, NoL, NoV, LoV, LoH)
        * light_color * shadows * cloud_shadows;
#endif

    // Specular reflections

#if defined ENVIRONMENT_REFLECTIONS || defined SKY_REFLECTIONS
    if (material.ssr_multiplier > eps) {
        vec3 position_screen = vec3(
            gl_FragCoord.xy * rcp(taau_render_scale) * view_pixel_size,
            gl_FragCoord.z
        );

        mat3 new_tbn = get_tbn_matrix(normal);

        fragment_color.rgb += get_specular_reflections(
            material,
            new_tbn,
            position_screen,
            position_view,
            world_pos,
            normal,
            tbn[2],
            direction_world,
            direction_world * new_tbn,
            light_levels.y,
            is_water
        );
    }
#endif

    // Blending

#if defined PROGRAM_GBUFFERS_WATER
    if (is_water) {
        fragment_color = water_absorption_approx(
            fragment_color,
            sss_depth,
            layer_dist,
            LoV,
            dot(tbn[2], direction_world),
            cloud_shadows
        );

#ifdef SNELLS_WINDOW
        if (isEyeInWater == 1) {
            fragment_color.a = mix(
                fragment_color.a,
                1.0,
                fresnel_dielectric_n(NoV, air_n / water_n).x
            );
        }
#endif
    }
#endif

    // Fog

    vec4 fog = common_fog(length(position_scene), false);
    fragment_color.rgb = fragment_color.rgb * fog.a + fog.rgb;

    // Purkinje shift

    fragment_color.rgb
        = purkinje_shift(fragment_color.rgb, adjusted_light_levels, sun_dir, eye_skylight);

    // Refraction data

#if defined PROGRAM_GBUFFERS_WATER
    refraction_data.xy = split_2x8(normal_tangent.x * 0.5 + 0.5);
    refraction_data.zw = split_2x8(normal_tangent.y * 0.5 + 0.5);
#endif
}
