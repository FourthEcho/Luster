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

#if !defined INCLUDE_BRDF_HAMMON
#define INCLUDE_BRDF_HAMMON

#include "/lib/util/math.glsl"
#include "/lib/brdf/fresnel.glsl"

float diffuse_hammon(
    float roughness,
    float f0,
    float NoL,
    float NoV,
    float NoH,
    float LoV
) {
    if (NoL <= 0.0) {
        return 0.0;
    }

    float facing = 0.5 * LoV + 0.5;

    float fresnel_nl = fresnel_dielectric(max(NoL, 1e-2), f0).x;
    float fresnel_nv = fresnel_dielectric(max(NoV, 1e-2), f0).x;
    float energy_conservation_factor
        = 1.0 - (4.0 * sqrt(f0) + 5.0 * f0 * f0) * (1.0 / 9.0);

    float single_rough = max0(facing) * (0.9 - 0.4 * facing)
        * (0.5 + NoH) * rcp(max(NoH, 0.02));
    float single_smooth = (1.0 - fresnel_nl) * (1.0 - fresnel_nv)
        / max(energy_conservation_factor, eps);

    float single = min(
        mix(single_smooth, single_rough, roughness) * rcp_pi,
        1.0
    );
    float multi = 0.1159 * roughness;

    return single + multi;
}

// BRDF path weight for cosine-distributed rays.
float hammon_path_weight(
    float roughness,
    float f0,
    float NoL,
    float NoV,
    float NoH,
    float LoV
) {
    if (NoL <= eps) {
        return 0.0;
    }

    return clamp(
        diffuse_hammon(roughness, f0, NoL, NoV, NoH, LoV) * pi,
        0.0,
        half_pi
    );
}

#endif // INCLUDE_BRDF_HAMMON
