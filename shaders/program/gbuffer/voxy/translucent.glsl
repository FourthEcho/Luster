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

#include "/lib/atmos/overworld/parameters.glsl"
#include "/lib/global.glsl"

#ifdef SHADOW
#undef SHADOW
#endif

#ifdef HANDHELD_LIGHTING
#undef HANDHELD_LIGHTING
#endif

#ifdef SHADOW_SSRT
#undef SHADOW_SSRT
#endif

vec3 ambient_color;
vec3 light_color;

#ifdef WORLD_OVERWORLD
// Unused
OverworldFogParameters fog_params;
#endif

#define TEMPORAL_REPROJECTION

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
    vec3 directional_visibility,
    uint material_id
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
        * get_emitter_brightness(int(material_id))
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

layout(location = 0) out vec4 fragment_color;
layout(
    location = 1
) out vec4 gbuffer_data; // albedo, block ID, flat normal, light levels

/*
struct VoxyFragmentParameters {
    vec4 sampledColour;
    vec2 tile;
    vec2 uv;
    uint face;
    uint modelId;
    vec2 lightMap;
    vec4 tinting;
    uint customId; // Same as iris's modelId
};
*/

Material get_water_material(
    vec4 sampled_color,
    vec4 tint,
    vec3 dir_world,
    vec3 normal,
    vec2 light_levels,
    float layer_dist,
    out float alpha
) {
    Material material = water_material;
    alpha = 0.01;

    // Water texture

#if WATER_TEXTURE == WATER_TEXTURE_HIGHLIGHT \
    || WATER_TEXTURE == WATER_TEXTURE_HIGHLIGHT_UNDERGROUND
    float texture_highlight = clamp01(WATER_TEXTURE_INTENSITY * dampen(
        0.5 * sqr(linear_step(0.63, 1.0, sampled_color.r))
        + 0.03 * sampled_color.r
    ));
#if WATER_TEXTURE == WATER_TEXTURE_HIGHLIGHT_UNDERGROUND
    texture_highlight *= 1.0 - cube(linear_step(0.0, 0.5, light_levels.y));
#endif

    sampled_color *= tint;
    material.albedo
        = clamp01(0.5 * exp(-2.0 * water_absorption_coeff) * texture_highlight);
    material.roughness += 0.3 * texture_highlight;
    alpha += texture_highlight;
#elif WATER_TEXTURE == WATER_TEXTURE_VANILLA
    sampled_color *= tint;
    material.albedo = srgb_eotf_inv(sampled_color.rgb * sampled_color.a)
        * rec709_to_working_color;
    alpha = sampled_color.a;
#endif

    // Water edge highlight

#ifdef WATER_EDGE_HIGHLIGHT
    float dist = layer_dist * max(abs(dir_world.y), eps);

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

void voxy_emitFragment(VoxyFragmentParameters parameters) {
    vec2 coord = gl_FragCoord.xy * view_pixel_size * rcp(taau_render_scale);

    // Discard if vanilla opaque geometry is in front of this fragment, so
    // Voxy translucent doesn't paint over vanilla entities/glints in
    // colortex13.
    if (texelFetch(depthtex1, ivec2(gl_FragCoord.xy), 0).x < 1.0) {
        discard;
    }

    // Get the depth of the solid layer behind this fragment (used for edge
    // highlight effect)

    float lod_depth_behind
        = texelFetch(vxDepthTexOpaque, ivec2(gl_FragCoord.xy), 0).x;

    // Get light colors

    light_color = texelFetch(colortex4, ivec2(191, 0), 0).rgb;
#if defined WORLD_OVERWORLD && defined DIRECTIONAL_SKYLIGHT
    ambient_color = texelFetch(colortex4, ivec2(191, 11), 0).rgb;
#else
    ambient_color = texelFetch(colortex4, ivec2(191, 1), 0).rgb;
#endif

    // Get base properties

    vec4 base_color = parameters.sampledColour * parameters.tinting;

    // from Cortex
    vec3 normal = vec3(
                      uint((parameters.face >> 1) == 2),
                      uint((parameters.face >> 1) == 0),
                      uint((parameters.face >> 1) == 1)
                  )
        * (float(int(parameters.face) & 1) * 2.0 - 1.0);

    uint material_mask = max(parameters.customId - 10000u, 0u);

    // Get position

    vec3 pos_screen = vec3(coord, gl_FragCoord.z);
    vec3 pos_view = screen_to_view_space(vxProjInv, pos_screen, true);
    vec3 pos_scene = view_to_scene_space(pos_view);

    vec3 dir_world = normalize(pos_scene - gbufferModelViewInverse[3].xyz);

    // Get distance to the solid layer behind this fragment

    vec3 back_pos_view
        = screen_to_view_space(vxProjInv, vec3(coord, lod_depth_behind), true);
    float layer_dist = distance(pos_view, back_pos_view);

    // Get material

    Material material;
    float alpha = 0.0;

    if (material_mask == MATERIAL_WATER) {
        material = get_water_material(
            parameters.sampledColour,
            parameters.tinting,
            dir_world,
            normal,
            parameters.lightMap,
            layer_dist,
            alpha
        );
    } else {
        vec2 unused = parameters.lightMap;
        material = material_from(
            base_color.rgb,
            material_mask,
            pos_scene + cameraPosition,
            normal,
            unused
        );
        alpha = base_color.a;
    }

    // Encode water data

    if (material_mask == MATERIAL_WATER) {
        gbuffer_data.x = pack_unorm_2x8(parameters.tinting.rg);
        gbuffer_data.y = pack_unorm_2x8(parameters.tinting.b, alpha);
        gbuffer_data.z = pack_unorm_2x8(encode_unit_vector(normal));
        gbuffer_data.w = pack_unorm_2x8(parameters.lightMap);
    } else {
        gbuffer_data = vec4(0.0);
    }

    // Early exit if albedo is zero

    if (max_of(material.albedo * alpha) < eps) {
        fragment_color = vec4(0.0);
        return;
    }

    // Forward shading

    float NoL = dot(normal, light_dir);
    float NoV = clamp01(dot(normal, -dir_world));
    float LoV = dot(light_dir, -dir_world);
    float halfway_norm = inversesqrt(2.0 * LoV + 2.0);
    float NoH = (NoL + NoV) * halfway_norm;
    float LoH = LoV * halfway_norm + halfway_norm;

    vec3 shadows = vec3(pow8(parameters.lightMap.y)); // Fake shadow
#define sss_depth 0.0
#define shadow_distance_fade 0.0

#ifdef CLOUD_SHADOWS
    float cloud_shadows = get_cloud_shadows(colortex8, pos_scene);
    shadows *= cloud_shadows;
#endif

    fragment_color.rgb = get_diffuse_lighting(
        material,
        pos_scene,
        normal,
        normal,
        normal,
        shadows,
        parameters.lightMap,
        1.0, // AO
        0.0, // Ambient SSS
        sss_depth,
#ifdef CLOUD_SHADOWS
        cloud_shadows,
#endif
        shadow_distance_fade,
        NoL,
        NoV,
        NoH,
        LoV,
        vec3(1.0), // No directional visibility available in gbuffers
        material_mask
    );
    fragment_color.a = alpha;

    // Apply fog

    vec4 fog = common_fog(length(pos_scene), false);
    fragment_color.rgb = fragment_color.rgb * fog.a + fog.rgb;
}
