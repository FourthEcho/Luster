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

// Shared simple gbuffer fragment stage. Outputs are selected by the mode macro
// defined in each wrapper; RENDERTARGETS is declared there for Iris.
#if defined(PROGRAM_GBUFFERS_BASIC) || defined(PROGRAM_GBUFFERS_LINE)
layout(location = 0) out vec4 scene_color;
layout(
    location = 1
) out vec4 gbuffer_data_0; // albedo, block ID, flat normal, light levels
layout(
    location = 2
) out vec4 gbuffer_data_1; // detailed normal, specular map (optional)
flat in vec2 light_levels;
flat in vec4 tint;

// ------------
//   Uniforms
// ------------

uniform vec2 view_res;
uniform vec2 view_pixel_size;

uniform int renderStage;
uniform float frameTimeCounter;

#include "/lib/util/color.glsl"
#include "/lib/util/encode.glsl"

const vec3 normal = vec3(0.0, 1.0, 0.0);

// gbuffers_basic is abused by mods for rendering overlays and the like, for now
// we mostly just want to reduce the intensity of these translucent overlays.
// This shader and vanilla are still both affected by Z-fighting in some areas,
// we could attempt to fix this in the vertex shader but this would require mods
// to send correct normals for their geometry which unfortunately doesn't happen
// often.
float fixup_translucent(float alpha) {
    return mix(alpha * 0.25, alpha, step(0.9, alpha));
}

void basic_main() {
#if defined TAA && defined TAAU
    vec2 coord = gl_FragCoord.xy * view_pixel_size * rcp(taau_render_scale);
    if (clamp01(coord) != coord) {
        discard;
    }
#endif

    // I have yet to see anything render something transparent but we assume it
    // can happen.
    if (tint.a < 0.1) {
        discard;
    }

    vec4 base_color = tint;
    vec2 adjusted_light_levels = light_levels;

#if defined PROGRAM_GBUFFERS_LINE && BOX_MODE != BOX_MODE_NONE
    if (renderStage == MC_RENDER_STAGE_OUTLINE) {
#if BOX_MODE == BOX_MODE_COLOR
        base_color.rgb = vec3(BOX_COLOR_R, BOX_COLOR_G, BOX_COLOR_B);
#else // BOX_MODE_RAINBOW
        vec2 uv = gl_FragCoord.xy * view_pixel_size;
        base_color.rgb = hsl_to_rgb(
            vec3(fract(uv.y + uv.x * uv.y + frameTimeCounter * 0.1), 1.0, 1.0)
        );
#endif

        adjusted_light_levels.x
            = clamp01(adjusted_light_levels.x + BOX_EMISSION);
    }
#endif

    scene_color.rgb = srgb_eotf_inv(base_color.rgb) * rec709_to_working_color;
    // see note in function
    scene_color.a = fixup_translucent(tint.a);

    if (renderStage == MC_RENDER_STAGE_OUTLINE) {
        scene_color.rgb *= 1.0 + BOX_EMISSION;
    }

    vec2 encoded_normal = encode_unit_vector(normal);

    gbuffer_data_0.x = pack_unorm_2x8(base_color.rg);
    gbuffer_data_0.y = pack_unorm_2x8(base_color.b, 0.0);
    gbuffer_data_0.z = pack_unorm_2x8(encode_unit_vector(normal));
    gbuffer_data_0.w = pack_unorm_2x8(adjusted_light_levels);

#ifdef NORMAL_MAPPING
    gbuffer_data_1.xy = encoded_normal;
#endif

#if defined SPECULAR_MAPPING || defined SPECULAR_MAP_REQUIRED
    const vec4 specular_map = vec4(0.0);
    gbuffer_data_1.z = pack_unorm_2x8(specular_map.xy);
    gbuffer_data_1.w = pack_unorm_2x8(specular_map.zw);
#endif
}
#elif defined(PROGRAM_GBUFFERS_ARMOR_GLINT)
layout(location = 0) out vec4 frag_color;

#if MC_VERSION > 12111
#else
#endif

in vec2 uv;

// ------------
//   Uniforms
// ------------

uniform sampler2D gtexture;

uniform vec2 taa_offset;
uniform vec2 view_pixel_size;

const float lod_bias = log2(taau_render_scale);

#include "/lib/util/color.glsl"

void glint_main() {
#if defined TAA && defined TAAU
    vec2 coord = gl_FragCoord.xy * view_pixel_size * rcp(taau_render_scale);
    if (clamp01(coord) != coord) {
        discard;
    }
#endif

#if defined COLORWHEEL
	vec4 color = texture(gtexture, uv, lod_bias);
	vec2 lmcoord;
	float ao;
	vec4 overlayColor;

	clrwl_computeFragment(color, color, lmcoord, ao, overlayColor);
	color.rgb = mix(color.rgb, overlayColor.rgb, overlayColor.a);
    
	vec3 armor_glint = color.rgb;
#else
    vec3 armor_glint = texture(gtexture, uv, lod_bias).rgb;
#endif

#if defined IS_IRIS
    // New overlay handling
    frag_color.rgb = (srgb_eotf_inv(armor_glint) * rec709_to_working_color)
        * ENCHANTMENT_GLINT_BRIGHTNESS;
    frag_color.a = 0.0;
#else
    // Old overlay handling
    // alpha of 0 <=> enchantment glint
    frag_color.rgb = armor_glint;
    frag_color.a = 0.0 / 255.0;
#endif
}
#elif defined(PROGRAM_GBUFFERS_DAMAGEDBLOCK)
layout(location = 0) out vec4 damage_overlay;

#ifdef USE_SEPARATE_ENTITY_DRAWS
#if MC_VERSION >= 260300
#else
#endif
#else
#endif

in vec2 uv;

// ------------
//   Uniforms
// ------------

uniform sampler2D gtexture;

uniform vec2 taa_offset;
uniform vec2 view_pixel_size;

const float lod_bias = log2(taau_render_scale);

#include "/lib/util/color.glsl"

void damaged_main() {
#if defined TAA && defined TAAU
    vec2 coord = gl_FragCoord.xy * view_pixel_size * rcp(taau_render_scale);
    if (clamp01(coord) != coord) {
        discard;
    }
#endif

    damage_overlay = texture(gtexture, uv, lod_bias);

#if defined COLORWHEEL
	vec2 lmcoord;
	float ao;
	vec4 overlayColor;

	clrwl_computeFragment(damage_overlay, damage_overlay, lmcoord, ao, overlayColor);
	damage_overlay.rgb = mix(damage_overlay.rgb, overlayColor.rgb, overlayColor.a);
#endif

    if (damage_overlay.a < 0.1) {
        discard;
    }

#if ((defined USE_SEPARATE_ENTITY_DRAWS) && MC_VERSION < 260300)
    damage_overlay.rgb
        = 0.5 * srgb_eotf_inv(2.0 * damage_overlay.rgb) * rec709_to_rec2020;
    damage_overlay.a = 1.0;
#else
    // Old overlay handling
    // alpha of 1 <=> block breaking overlay
    damage_overlay.a = 1.0 / 255.0;
#endif
}
#else
#error "overlay.fsh requires a gbuffer mode macro"
#endif

void main() {
#if defined(PROGRAM_GBUFFERS_BASIC) || defined(PROGRAM_GBUFFERS_LINE)
    basic_main();
#elif defined(PROGRAM_GBUFFERS_ARMOR_GLINT)
    glint_main();
#elif defined(PROGRAM_GBUFFERS_DAMAGEDBLOCK)
    damaged_main();
#endif
}
