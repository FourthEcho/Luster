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

// Per-block brightness, normalized to a 32-unit reference. The first rows
// mirror the classic categories; remaining rows cover Luster's extra emitters.
float get_emitter_brightness(int material_id) {
    int index = material_id - 32;

    // Only IDs 32..79 are light-emitting blocks; everything else is dark
    if (index < 0 || index >= 48) {
        return 0.0;
    }

    switch (index) {
        case 0:  return 32.0 / 32.0; // strong white
        case 1:  return 24.0 / 32.0; // medium white
        case 2:  return 16.0 / 32.0; // weak white
        case 3:  return 20.0 / 32.0; // strong golden
        case 4:  return 16.0 / 32.0; // medium golden
        case 5:  return 8.0  / 32.0; // weak golden
        case 6:  return 4.0  / 32.0; // redstone
        case 7:  return 20.0 / 32.0; // lava / fire
        case 9:  return 8.0  / 32.0; // brewing stand
        case 11: return 16.0 / 32.0; // soul
        case 12: return 16.0 / 32.0; // beacon
        case 13: return 4.0  / 32.0; // dim fire
        case 14: return 20.0 / 32.0; // copper
        case 19: return 16.0 / 32.0; // ochre froglight
        case 20: return 16.0 / 32.0; // verdant froglight
        case 21: return 16.0 / 32.0; // pearlescent froglight
        case 28: return 20.0 / 32.0; // copper lanterns
        case 30: return 16.0 / 32.0; // nether portal
    }

    return 8.0 / 32.0;
}

#endif // INCLUDE_LIGHT_EMITTER
