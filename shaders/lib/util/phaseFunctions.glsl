#if !defined INCLUDE_UTILITY_PHASE_FUNCTIONS
#define INCLUDE_UTILITY_PHASE_FUNCTIONS

#include "/lib/util/math.glsl"

const float isotropic_phase = 0.25 / pi;

vec3 rayleigh_phase(float nu) {
    const vec3 depolarization = vec3(2.786, 2.842, 2.899) * 1e-2;
    const vec3 gamma = depolarization / (2.0 - depolarization);
    const vec3 k = 3.0 / (16.0 * pi * (1.0 + 2.0 * gamma));

    vec3 phase = (1.0 + 3.0 * gamma) + (1.0 - gamma) * sqr(nu);

    return k * phase;
}

float henyey_greenstein_phase(float nu, float g) {
    float gg = g * g;

    return (isotropic_phase - isotropic_phase * gg)
        / pow1d5(1.0 + gg - 2.0 * g * nu);
}

float cornette_shanks_phase(float nu, float g) {
    float gg = g * g;

    float p1 = 1.5 * (1.0 - gg) / (2.0 + gg);
    float p2 = (1.0 + nu * nu) / pow1d5((1.0 + gg - 2.0 * g * nu));

    return p1 * p2 * isotropic_phase;
}

// Mie phase function integrated over a spherical light source
float nvidia_phase_area(float nu, float g, float a, float radius) {
    float radius_eff = max(radius, eps); // Prevent divide by 0
    float cosr = cos(radius_eff);
    float sinr = sin(radius_eff);
    float mu = nu * cosr + sqrt(max(0.0, 1.0 - nu * nu)) * sinr;
    if (nu > cosr) {
        mu = 1.0; // keep center bright
    }
    float gg = g * g;
    return ((1.0 - gg) * (1.0 + a * mu * mu))
        / (pi * pow1d5(1.0 + gg - (2.0 * g * mu)) * 4.0
           * (1.0 + (a * (1.0 + 2.0 * gg)) / 3.0));
}

// A phase function specifically designed for leaves. k_d is the diffuse
// reflection, and smaller values returns a brighter phase value. Thanks to
// Jessie for sharing this in the #snippets channel of the shader_l_a_b_s
// discord server

#endif // INCLUDE_UTILITY_PHASE_FUNCTIONS
