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

#include "/lib/util/color.glsl"

// Custom emitter hues. The vanilla albedo of these blocks pulls the glow off-hue,
// so override it with explicit colors in both the gbuffer and SSPT paths.
// Redstone torches: fully saturated red, no green/blue bleed. Red is slightly
// boosted above 1.0 so the glow reads as a more vivid red.
const vec3 redstone_torch_emission_color = vec3(1.15, 0.0, 0.0);
// Torches and lanterns: warm orange. Green is kept well below red so the
// block's own albedo cannot push the glow into green-yellow, and blue is nearly
// zero to keep the hue warm.
const vec3 torch_lantern_emission_color = vec3(1.0, 0.26, 0.03);
// Soul lights (soul torch/lantern/fire/campfire): light sky blue rather than
// the deeper blue the stock tint produces.
const vec3 soul_emission_color = vec3(0.45, 0.72, 1.0);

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

// Legacy intensity values remain dedicated to the handheld-light palette.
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


// Material-derived screen-space emission adapted to Luster material masks.
// The legacy emitter helpers above remain available for handheld lighting.
float get_emitter_luminance(vec3 albedo) {
    albedo = max(albedo, vec3(1e-8));

    float albedo_lum = mix(
        (albedo.r + albedo.g + albedo.b) / 3.0,
        max_of(albedo),
        0.71
    );
    albedo_lum = clamp01(albedo_lum * 1.41421356);

    return clamp01(
        mix(sqr(albedo_lum), sqrt(max_of(albedo)), albedo_lum)
            * 1.41421356
    );
}

int get_emission_id(int material_id) {
    switch (material_id) {
        case 32: return 1;  // Sea lantern
        case 33: return 2;  // End rod
        case 34: return 4;  // Glow lichen
        case 35: return 2;  // Glowstone and lamps
        case 36: return 3;  // Furnace, smoker, blast furnace, torchflower, trial spawner
        case 37: return 4;  // Glow berries (cave vines)
        case 38: return 3;  // Redstone components
        case 39: return 2;  // Lava
        case 41: return 4;  // Brewing stand
        case 42: return 2;  // Jack-o'-lantern
        case 43: return 11; // Soul lights
        case 44: return 3;  // Beacon
        case 45: return 4;  // End portal frame
        case 46: return 4;  // Sculk and ominous trial spawner
        case 47: return 3;  // Spawner, dragon head
        case 49: return 4;  // Nether plants (crimson/warped fungus)
        case 51: return 2;  // Ochre froglight
        case 52: return 2;  // Verdant froglight
        case 53: return 2;  // Pearlescent froglight
        case 54: return 4;  // Enchanting table
        case 55: return 4;  // Amethyst cluster
        case 56: return 4;  // Calibrated sculk sensors
        case 57: return 3;  // Active sculk sensors
        case 58: return 4;  // Redstone wire
        case 59: return 4;  // Open eyeblossom
        case 60: return 14; // Copper torch and lanterns
        case 61: return 2;  // Lit copper bulbs
        case 62: return 3;  // Nether portal
        case 64: case 65: case 66: case 67:
        case 68: case 69: case 70: case 71:
        case 72: case 73: case 74: case 75:
        case 76: case 77: case 78: case 79:
            return 2;       // Modded lamps (Simply Light, Luminax)
        case 98: return 10; // Torch and lantern emitters (warm orange)
        case 99: return 12; // Fire and campfires
        case 100: return 2; // Shroomlight
        case 101: return 3; // Crying obsidian
        case 110: return 3; // Exposed and weathered copper bulbs
        case 111: return 4; // Sculk catalyst
        case 112: return 4; // Shrieking sculk shrieker
        case 113: return 4; // Oxidized copper bulbs
        case 114: return 15; // Redstone torches (saturated red)
        case 115: return 3; // Redstone block
        case 116: return 3; // Magma block
        case 102: return 4; // One-candle sea pickle
        case 103: return 3; // Two-candle sea pickle
        case 104: return 2; // Three-candle sea pickle
        case 105: return 1; // Four-candle sea pickle
        case 106: return 4; // One candle
        case 107: return 4; // Two candles
        case 108: return 3; // Three candles
        case 109: return 3; // Four candles
    }

    return 0;
}

float get_emission_scale(int emission_id) {
    switch (emission_id) {
        case 1: return 200.0;
        case 2: return 160.0;
        case 3: return 80.0;
        case 4: return 10.0;
        case 10: return 120.0;
        case 11: return 260.0;
        case 12: return 80.0;
        case 13: return 20.0;
        case 14: return 120.0;
        case 15: return 370.0; // redstone torch, saturated red
    }
    return 80.0;
}

vec3 get_block_emitter_color(int material_id, vec3 albedo) {
    int emission_id = get_emission_id(material_id);
    vec3 albedo_709 = max(
        albedo * rec2020_to_rec709,
        vec3(1e-8)
    );
    float emitter_lum = get_emitter_luminance(albedo_709);

    if (emission_id == 10) {
        return (torch_lantern_emission_color * emitter_lum) * rec709_to_rec2020;
    }
    if (emission_id == 11) {
        return (soul_emission_color * emitter_lum) * rec709_to_rec2020;
    }
    if (emission_id == 12 || emission_id == 13) {
        return (vec3(1.0, 0.45, 0.12) * emitter_lum) * rec709_to_rec2020;
    }
    if (emission_id == 14) {
        return (vec3(0.40, 1.00, 0.50) * emitter_lum) * rec709_to_rec2020;
    }
    if (emission_id == 15) {
        return (redstone_torch_emission_color * emitter_lum) * rec709_to_rec2020;
    }

    if (emission_id > 0) {
        vec3 normalized_albedo = normalize_safe(albedo_709);
        vec3 emission_albedo = mix(
            sqr(normalized_albedo),
            normalized_albedo,
            sqrt(emitter_lum)
        ) * emitter_lum;
        return emission_albedo * rec709_to_rec2020;
    }

    int index = material_id - 32;
    if (index >= 0 && index < 48) {
        vec3 palette_color = max0(get_emitter_color(index));
        float palette_peak = max_of(palette_color);
        if (palette_peak > 1e-8) {
            return (palette_color / palette_peak * emitter_lum)
                * rec709_to_rec2020;
        }
    }

    return get_emitter_lum_color(albedo) * emitter_lum;
}

float get_block_emitter_brightness(int material_id) {
    int emission_id = get_emission_id(material_id);
    if (emission_id > 0) {
        return get_emission_scale(emission_id);
    }

    if (material_id >= 32 && material_id <= 79) {
        return 80.0;
    }

    return 0.0;
}

vec3 get_emission_radiance(
    int emission_id,
    vec3 albedo,
    float texture_emission
) {
    albedo = max(albedo, vec3(1e-8));
    vec3 emission_albedo = albedo;
    float emitter_lum = 0.0;

#if EMISSION_MODE == EMISSION_MODE_HARDCODED
    emitter_lum = get_emitter_luminance(albedo);
    emission_albedo = mix(
        sqr(normalize_safe(albedo)),
        normalize_safe(albedo),
        sqrt(emitter_lum)
    ) * emitter_lum;
#elif EMISSION_MODE == EMISSION_MODE_HARDCODED_LABPBR || EMISSION_MODE == EMISSION_MODE_HARDCODED_OLDPBR
    emitter_lum = max(
        get_emitter_luminance(albedo),
        texture_emission
    );
    emission_albedo = mix(
        sqr(normalize_safe(albedo)),
        normalize_safe(albedo),
        sqrt(emitter_lum)
    ) * emitter_lum;
#elif EMISSION_MODE == EMISSION_MODE_LABPBR_ONLY || EMISSION_MODE == EMISSION_MODE_OLDPBR_ONLY
    emitter_lum = texture_emission;
    emission_albedo *= texture_emission;
#else
    return vec3(0.0);
#endif

    switch (emission_id) {
        case 1: return emission_albedo * 200.0;
        case 2: return emission_albedo * 160.0;
        case 3: return emission_albedo * 80.0;
        case 4: return emission_albedo * 10.0;
        case 10:
            return torch_lantern_emission_color * 120.0 * emitter_lum;
        case 11:
            return soul_emission_color * 260.0 * emitter_lum;
        case 12:
            return vec3(1.0, 0.45, 0.12) * 80.0 * emitter_lum;
        case 13:
            return vec3(1.0, 0.45, 0.12) * 20.0 * emitter_lum;
        case 14:
            return vec3(0.40, 1.00, 0.50) * 120.0 * emitter_lum;
        case 15:
            return redstone_torch_emission_color * 370.0 * emitter_lum;
    }

#if EMISSION_MODE == EMISSION_MODE_HARDCODED
    return vec3(0.0);
#elif EMISSION_MODE == EMISSION_MODE_HARDCODED_LABPBR || EMISSION_MODE == EMISSION_MODE_HARDCODED_OLDPBR
    return albedo * texture_emission * 80.0;
#else
    return emission_albedo * 80.0;
#endif
}

vec3 get_sspt_emission_radiance(
    int material_id,
    vec3 material_albedo,
    vec3 material_emission
) {
#if EMISSION_MODE == EMISSION_MODE_OFF
    return vec3(0.0);
#else
    vec3 albedo_709 = max(
        material_albedo * rec2020_to_rec709,
        vec3(1e-8)
    );
    vec3 emission_709 = max(
        material_emission * rec2020_to_rec709,
        vec3(0.0)
    );
    // PBR emission is stored as an albedo-scaled vector in this material model.
    float texture_emission = clamp01(max_of(
        emission_709 / max(albedo_709, vec3(1e-8))
    ));

    int emission_id = get_emission_id(material_id);
    const float emitter_to_scene_scale = 7.0 / 128.0;
    return get_emission_radiance(
        emission_id,
        albedo_709,
        texture_emission
    ) * rec709_to_rec2020 * emitter_to_scene_scale;
#endif
}

#endif // INCLUDE_LIGHT_EMITTER
