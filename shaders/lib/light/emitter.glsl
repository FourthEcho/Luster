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

#if !defined INCLUDE_LIGHT_EMITTER
#define INCLUDE_LIGHT_EMITTER

// Albedo-derived emitter chroma, with saturation from the albedo itself
vec3 get_emitter_lum_color(vec3 albedo) {
    albedo = max(albedo, vec3(1e-8));
    float albedo_lum = mix(
        (albedo.r + albedo.g + albedo.b) / 3.0,
        max_of(albedo),
        0.71
    );
    albedo_lum = clamp01(albedo_lum * 1.41421356);
    float emitter_lum = clamp01(
        mix(sqr(albedo_lum), sqrt(max_of(albedo)), albedo_lum) * 1.41421356
    );
    vec3 albedo_dir = normalize_safe(albedo);
    return mix(sqr(albedo_dir), albedo_dir, sqrt(emitter_lum));
}

// Exact per-block emitter colors (material IDs 32..79)
const vec3[48] emitter_colors = vec3[48](
    vec3(0.80, 0.90, 1.30) * 12.0, // Sea lantern, blue-white
    vec3(1.00, 1.00, 1.00) * 6.0,  // Medium white light
    vec3(1.00, 1.00, 1.00) * 1.0,  // Weak white light
    vec3(1.00, 0.55, 0.27) * 14.0, // Strong golden light
    vec3(1.00, 0.57, 0.30) * 8.0,  // Medium golden light
    vec3(1.00, 0.57, 0.30) * 6.0,  // Weak golden light
    vec3(1.00, 0.18, 0.10) * 5.0,  // Redstone components
    vec3(1.00, 0.38, 0.10) * 7.0,  // Lava
    vec3(1.00, 0.45, 0.10) * 9.0,  // Medium orange light
    vec3(1.00, 0.63, 0.15) * 4.0,  // Brewing stand
    vec3(1.00, 0.57, 0.30) * 12.0, // Medium golden light
    vec3(0.45, 0.73, 1.00) * 6.0,  // Soul lights
    vec3(0.45, 0.73, 1.00) * 14.0, // Beacon
    vec3(0.75, 1.00, 0.83) * 3.0,  // Sculk
    vec3(0.75, 1.00, 0.83) * 1.0,  // End portal frame
    vec3(0.60, 0.10, 1.00) * 2.5,  // Pink glow
    vec3(0.75, 1.00, 0.50) * 1.0,  // Sea pickle
    vec3(1.00, 0.50, 0.25) * 4.0,  // Nether plants
    vec3(1.00, 0.57, 0.30) * 8.0,  // Medium golden light
    vec3(1.00, 0.65, 0.30) * 8.0,  // Ochre froglight
    vec3(0.86, 1.00, 0.44) * 8.0,  // Verdant froglight
    vec3(0.75, 0.44, 1.00) * 8.0,  // Pearlescent froglight
    vec3(0.60, 0.10, 1.00) * 2.0,  // Enchanting table
    vec3(0.75, 0.44, 1.00) * 4.0,  // Amethyst cluster
    vec3(0.75, 0.44, 1.00) * 4.0,  // Calibrated sculk sensor
    vec3(0.75, 1.00, 0.83) * 6.0,  // Active sculk sensor
    vec3(1.00, 0.18, 0.10) * 3.3,  // Redstone block
    vec3(1.00, 0.50, 0.25) * 3.0,  // Open eyeblossom
    vec3(0.85, 1.30, 1.00) * 3.9,  // Copper torch and lanterns
    vec3(1.00, 0.57, 0.30) * 8.0,  // Copper bulbs
    vec3(0.60, 0.10, 1.00) * 12.0, // Nether portal
    vec3(0.0),                     // End portal
    // Colors for modded light sources (block IDs 10064-10079)
    vec3(1.00, 1.00, 1.00) * 10.0, // 32 - White
    vec3(0.85, 0.85, 0.85) * 9.0,  // 33 - Light gray
    vec3(0.55, 0.55, 0.55) * 8.0,  // 34 - Gray
    vec3(0.20, 0.20, 0.22) * 6.0,  // 35 - Black
    vec3(0.55, 0.35, 0.20) * 8.0,  // 36 - Brown
    vec3(1.00, 0.10, 0.10) * 10.0, // 37 - Red
    vec3(1.00, 0.45, 0.10) * 10.0, // 38 - Orange
    vec3(1.00, 0.95, 0.20) * 10.0, // 39 - Yellow
    vec3(0.55, 1.00, 0.20) * 10.0, // 40 - Lime
    vec3(0.15, 1.00, 0.20) * 10.0, // 41 - Green
    vec3(0.15, 0.95, 1.00) * 10.0, // 42 - Cyan
    vec3(0.45, 0.75, 1.00) * 10.0, // 43 - Light blue
    vec3(0.15, 0.30, 1.00) * 10.0, // 44 - Blue
    vec3(0.55, 0.15, 1.00) * 10.0, // 45 - Purple
    vec3(1.00, 0.20, 0.90) * 10.0, // 46 - Magenta
    vec3(1.00, 0.55, 0.85) * 10.0  // 47 - Pink
);

vec3 get_emitter_color(int index) {
    return emitter_colors[clamp(index, 0, 47)];
}

// Exact per-block emitter color when one exists; albedo-derived fallback
// for surfaces outside the emitter table
vec3 get_block_emitter_color(int material_id, vec3 albedo) {
    int index = material_id - 32;
    if (index >= 0 && index < 48) {
        return get_emitter_color(index);
    }
    return get_emitter_lum_color(albedo);
}

// Per-block emission scale; unlisted emitters use the default 80.
float get_emitter_brightness(int material_id) {
    int index = material_id - 32;

    if (index < 0 || index >= 48) {
        return 0.0;
    }

    // Classic emission scales, mapped onto the per-block table
    switch (index) {
        case 0:  return 200.0; // strong white
        case 1:  return 160.0; // medium white
        case 2:  return 80.0;  // weak white
        case 31: return 10.0;  // very dim
        case 3:  return 120.0; // strong golden / torch
        case 4:  return 120.0; // medium golden
        case 5:  return 120.0; // weak golden
        case 6:  return 20.0;  // redstone
        case 7:  return 80.0;  // lava / fire
        case 9:  return 20.0;  // brewing stand
        case 11: return 60.0;  // soul
        case 12: return 80.0;  // beacon
        case 13: return 20.0;  // dim fire
        case 14: return 120.0; // copper
    }

    return 80.0; // extra emitters
}

#endif // INCLUDE_LIGHT_EMITTER
