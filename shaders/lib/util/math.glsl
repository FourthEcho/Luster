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

#if !defined INCLUDE_UTIL_MATH
#define INCLUDE_UTIL_MATH

// Hillaire's sub-texel UV constraints for lookup tables: map unit coordinates
// into the valid [0.5/res, 1 - 0.5/res] interior so derivatives at LUT edges
// cannot create seams (notably at the zenith).
float from_unit_to_sub_uvs(float u, float resolution) {
    return (u + 0.5 / resolution) * (resolution / (resolution + 1.0));
}

float from_sub_uvs_to_unit(float u, float resolution) {
    return (u - 0.5 / resolution) * (resolution / (resolution - 1.0));
}

#if !defined INCLUDE_UTILITY_FAST_MATH
#define INCLUDE_UTILITY_FAST_MATH

// -----------------------
//   Trig approximations
// -----------------------

// Faster alternative to acos
// Source: https://seblagarde.wordpress.com/2014/12/01/inverse-trigonometric-functions-gpu-optimization-for-amd-gcn-architecture/#more-3316
// Max relative error: 3.9 * 10^-4
// Max absolute error: 6.1 * 10^-4
// Polynomial degree: 2
float fast_acos(float x) {
    const float C0 = 1.57018;
    const float C1 = -0.201877;
    const float C2 = 0.0464619;

    x = clamp(x, -1.0, 1.0);
    float res = (C2 * abs(x) + C1) * abs(x) + C0; // p(x)
    res *= sqrt(1.0 - abs(x));

    return x >= 0 ? res : pi - res; // Undo range reduction
}

vec2 fast_acos(vec2 v) { return vec2(fast_acos(v.x), fast_acos(v.y)); }

// -------------------
//   Power functions
// -------------------

float pow4(float x) { return sqr(sqr(x)); }

float pow5(float x) { return pow4(x) * x; }


float pow8(float x) { return sqr(pow4(x)); }

float pow12(float x) { return cube(pow4(x)); }

float pow16(float x) {
    x *= x;
    x *= x;
    x *= x;
    x *= x;
    return x;
}

float pow32(float x) {
    x *= x;
    x *= x;
    x *= x;
    x *= x;
    x *= x;
    return x;
}



float pow1d5(float x) { return x * sqrt(x); }

// ---------------------------
//   Vector helper functions
// ---------------------------

float rcp_length(vec2 v) { return inversesqrt(dot(v, v)); }

float rcp_length(vec3 v) { return inversesqrt(dot(v, v)); }

// Computes the length of a vector and normalizes it using one inversesqrt
void length_normalize(vec2 v, out vec2 normalized, out float len) {
    float len_sq = length_squared(v);
    float rcp_len = inversesqrt(len_sq);
    len = len_sq * rcp_len;
    normalized = rcp_len * v;
}

void length_normalize(vec3 v, out vec3 normalized, out float len) {
    float len_sq = length_squared(v);
    float rcp_len = inversesqrt(len_sq);
    len = len_sq * rcp_len;
    normalized = rcp_len * v;
}

vec2 clamp_length(vec2 v, float min_len, float max_len) {
    float len;
    vec2 normalized;
    length_normalize(v, normalized, len);

    return normalized * clamp(len, min_len, max_len);
}

vec3 clamp_length(vec3 v, float min_len, float max_len) {
    float len;
    vec3 normalized;
    length_normalize(v, normalized, len);

    return normalized * clamp(len, min_len, max_len);
}

// Compute the length of a vector, knowing its direction
float length_knowing_direction(vec3 v, vec3 v_norm) {
    if (v_norm.x != 0.0) {
        return abs(v.x / v_norm.x);
    } else if (v_norm.y != 0.0) {
        return abs(v.y / v_norm.y);
    } else {
        return abs(v.z / v_norm.z);
    }
}

// ------------------------
//   F16 helper functions
// ------------------------

#define rcp_f16(x) (f16(1.0) / (x))
#define clamp01_f16(x) clamp(x, f16(0.0), f16(1.0))
#define max0_f16(x) max(x, f16(0.0))
#define min1_f16(x) min(x, f16(1.0))

#endif // INCLUDE_UTILITY_FAST_MATH

#if !defined INCLUDE_UTILITY_GEOMETRY
#define INCLUDE_UTILITY_GEOMETRY



// Sphere/AABB intersection methods from https://www.scratchapixel.com

// Returns +-1
vec3 sign_non_zero(vec3 v) {
    return vec3(
        v.x >= 0.0 ? 1.0 : -1.0,
        v.y >= 0.0 ? 1.0 : -1.0,
        v.z >= 0.0 ? 1.0 : -1.0
    );
}

// from https://ebruneton.github.io/precomputed_atmospheric_scattering/
vec2 intersect_sphere(float mu, float r, float sphere_radius) {
    float discriminant
        = sqr(r * mu) - (r - sphere_radius) * (r + sphere_radius);

    if (discriminant < 0.0) {
        return vec2(-1.0);
    }

    discriminant = sqrt(discriminant);
    return -r * mu + vec2(-discriminant, discriminant);
}

vec2 intersect_sphere(vec3 ray_origin, vec3 ray_dir, float sphere_radius) {
    float b = dot(ray_origin, ray_dir);
    float r = length(ray_origin);
    float discriminant
        = sqr(b) - (r - sphere_radius) * (r + sphere_radius);

    if (discriminant < 0.0) {
        return vec2(-1.0);
    }

    discriminant = sqrt(discriminant);
    return -b + vec2(-discriminant, discriminant);
}

vec2 intersect_spherical_shell(
    float mu,
    float r,
    float inner_sphere_radius,
    float outer_sphere_radius
) {
    vec2 inner_sphere_dists = intersect_sphere(mu, r, inner_sphere_radius);
    vec2 outer_sphere_dists = intersect_sphere(mu, r, outer_sphere_radius);

    bool inner_sphere_intersected = inner_sphere_dists.y >= 0.0;
    bool outer_sphere_intersected = outer_sphere_dists.y >= 0.0;

    if (!outer_sphere_intersected) {
        return vec2(-1.0);
    }

    vec2 dists;
    dists.x = inner_sphere_intersected && inner_sphere_dists.x < 0.0
        ? inner_sphere_dists.y
        : max0(outer_sphere_dists.x);
    dists.y = inner_sphere_intersected && inner_sphere_dists.x > 0.0
        ? inner_sphere_dists.x
        : outer_sphere_dists.y;

    return dists;
}

vec2 intersect_spherical_shell(
    vec3 ray_origin,
    vec3 ray_dir,
    float inner_sphere_radius,
    float outer_sphere_radius
) {
    vec2 inner_sphere_dists
        = intersect_sphere(ray_origin, ray_dir, inner_sphere_radius);
    vec2 outer_sphere_dists
        = intersect_sphere(ray_origin, ray_dir, outer_sphere_radius);

    bool inner_sphere_intersected = inner_sphere_dists.y >= 0.0;
    bool outer_sphere_intersected = outer_sphere_dists.y >= 0.0;

    if (!outer_sphere_intersected) {
        return vec2(-1.0);
    }

    vec2 dists;
    dists.x = inner_sphere_intersected && inner_sphere_dists.x < 0.0
        ? inner_sphere_dists.y
        : max0(outer_sphere_dists.x);
    dists.y = inner_sphere_intersected && inner_sphere_dists.x > 0.0
        ? inner_sphere_dists.x
        : outer_sphere_dists.y;

    return dists;
}

vec2 intersect_cylindrical_shell(
    vec3 ray_origin,
    vec3 ray_dir,
    float inner_cylinder_radius,
    float outer_cylinder_radius
) {
    float len_o = length(ray_origin.xz);
    float rlen_d = rcp_length(ray_dir.xz);

    float t1 = (inner_cylinder_radius - len_o) * rlen_d;
    float t2 = (outer_cylinder_radius - len_o) * rlen_d;

    return vec2(t1, t2);
}

#endif // INCLUDE_UTILITY_GEOMETRY

#if !defined INCLUDE_UTIL_SLERP
#define INCLUDE_UTIL_SLERP



vec3 slerp(vec3 v0, vec3 v1, float t) {
    // Bent normals are unit vectors, but temporally filtered XY history can
    // overshoot slightly. Normalize and clamp before evaluating the arc.
    float len0 = dot(v0, v0);
    float len1 = dot(v1, v1);
    if (len0 <= 1e-12) v0 = vec3(0.0, 0.0, 1.0);
    else v0 *= inversesqrt(len0);
    if (len1 <= 1e-12) v1 = v0;
    else v1 *= inversesqrt(len1);

    t = clamp(t, 0.0, 1.0);
    float cos_theta = clamp(dot(v0, v1), -1.0, 1.0);

    // Near-parallel vectors are more stable with normalized lerp.
    if (cos_theta > 0.9995) {
        vec3 blended = mix(v0, v1, t);
        float blended_len = dot(blended, blended);
        return blended_len > 1e-12
            ? blended * inversesqrt(blended_len)
            : v0;
    }

    // Antipodal vectors have no unique shortest arc. Select a stable
    // perpendicular axis rather than dividing by sin(pi).
    if (cos_theta < -0.9995) {
        vec3 reference_axis = abs(v0.x) < 0.8
            ? vec3(1.0, 0.0, 0.0)
            : vec3(0.0, 1.0, 0.0);
        vec3 orthogonal = normalize(cross(v0, reference_axis));
        return normalize(v0 * cos(pi * t) + orthogonal * sin(pi * t));
    }

    float theta = acos(cos_theta);
    float sin_theta = sin(theta);
    if (abs(sin_theta) <= 1e-6) {
        return normalize(mix(v0, v1, t));
    }

    float w0 = sin((1.0 - t) * theta) / sin_theta;
    float w1 = sin(t * theta) / sin_theta;
    vec3 result = v0 * w0 + v1 * w1;
    float result_len = dot(result, result);
    return result_len > 1e-12
        ? result * inversesqrt(result_len)
        : v0;
}

#endif // INCLUDE_UTIL_SLERP

#endif // INCLUDE_UTIL_MATH
