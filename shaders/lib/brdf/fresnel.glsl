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

#if !defined INCLUDE_BRDF_FRESNEL
#define INCLUDE_BRDF_FRESNEL

#include "/lib/util/math.glsl"

float f0_to_ior(float f0) {
    float sqrt_f0 = sqrt(f0) * 0.99999;
    return (1.0 + sqrt_f0) / (1.0 - sqrt_f0);
}

vec3 fresnel_dielectric_n(float cos_theta, float n) {
    float g_sq = sqr(n) + sqr(cos_theta) - 1.0;

    if (g_sq < 0.0) {
        return vec3(1.0); // Imaginary g => TIR
    }

    float g = sqrt(g_sq);
    float a = g - cos_theta;
    float b = g + cos_theta;

    return vec3(
        0.5 * sqr(a / b)
        * (1.0 + sqr((b * cos_theta - 1.0) / (a * cos_theta + 1.0)))
    );
}

vec3 fresnel_dielectric(float cos_theta, float f0) {
    float n = f0_to_ior(f0);
    return fresnel_dielectric_n(cos_theta, n);
}

vec3 fresnel_lazanyi_2019(float cos_theta, vec3 f0, vec3 f82) {
    vec3 a = 17.6513846 * (f0 - f82) + 8.16666667 * (1.0 - f0);
    float m = pow5(1.0 - cos_theta);
    return clamp01(f0 + (1.0 - f0) * m - a * cos_theta * (m - m * cos_theta));
}

vec3 fresnel_lazanyi_tinted(float cos_theta, vec3 tint) {
    vec3 f0 = clamp(tint, vec3(0.02), vec3(0.99));
    vec3 f82 = mix(f0, vec3(0.97), 0.8);
    return fresnel_lazanyi_2019(cos_theta, f0, f82);
}

#endif // INCLUDE_BRDF_FRESNEL