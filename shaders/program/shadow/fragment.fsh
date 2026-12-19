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

#if defined COLORWHEEL
layout(location = 0) out vec4 shadowcolor0_out;
#else
layout(location = 0) out vec3 shadowcolor0_out;
#endif

/* RENDERTARGETS: 0 */

in vec2 uv;

flat in uint material_mask;
flat in vec3 tint;

#ifdef WATER_CAUSTICS
in vec3 scene_pos;
#endif

#if defined POM && defined POM_DEPTH_WRITE \
    && (defined PROGRAM_SHADOW_SOLID || defined PROGRAM_SHADOW_CUTOUT) \
    && !defined COLORWHEEL
    #define SHADOW_POM_DEPTH_WRITE
    layout (depth_greater) out float gl_FragDepth;
    in vec2 atlas_tile_coord;
    in vec3 shadow_tangent_dir;
    in float shadow_view_dist;
    flat in vec2 atlas_tile_offset;
    flat in vec2 atlas_tile_scale;
#endif

// ------------
//   Uniforms
// ------------

uniform sampler2D tex;
uniform sampler2D noisetex;
#ifdef SHADOW_POM_DEPTH_WRITE
uniform sampler2D normals;
#endif

uniform sampler2D shadowtex1;

uniform mat4 gbufferModelView;
uniform mat4 gbufferModelViewInverse;
uniform mat4 gbufferProjection;
uniform mat4 gbufferProjectionInverse;

uniform mat4 shadowProjectionInverse;

uniform vec3 cameraPosition;

uniform float near;
uniform float far;

uniform float frameTimeCounter;
uniform float world_age;
uniform float rainStrength;
uniform float wetness;
uniform float time_sunrise;
uniform float time_noon;
uniform float time_sunset;
uniform float time_midnight;
uniform float biome_temperature;
uniform float biome_humidity;

uniform vec2 taa_offset;
uniform vec3 light_dir;

#include "/lib/vertex/displacement.glsl"
#include "/lib/util/color.glsl"

#ifdef SHADOW_POM_DEPTH_WRITE
vec2 shadow_get_uv_from_local_coord(vec2 local_coord) {
    return atlas_tile_offset + atlas_tile_scale * fract(local_coord);
}

float shadow_get_depth_value(vec2 local_coord, mat2 uv_gradient) {
    vec2 tile_uv = shadow_get_uv_from_local_coord(local_coord);
    return 1.0 - textureGrad(normals, tile_uv, uv_gradient[0], uv_gradient[1]).w;
}

vec2 shadow_get_parallax_uv(
    vec3 tangent_dir,
    mat2 uv_gradient,
    float parallax_fade,
    out float pom_depth
) {
    const float depth_step = rcp(float(POM_SAMPLES));

    float depth_value = shadow_get_depth_value(atlas_tile_coord, uv_gradient);
    if (depth_value < rcp(255.0)) {
        pom_depth = 0.0;
        return uv;
    }

    vec3 ray_step = vec3(
        tangent_dir.xy * rcp(-tangent_dir.z) * POM_DEPTH * (1.0 - parallax_fade),
        1.0
    ) * depth_step;
    vec3 pos = vec3(atlas_tile_coord, depth_step);

    float prev_depth_value = depth_value;
    for (int i = 0; i < POM_SAMPLES; ++i) {
        prev_depth_value = depth_value;
        depth_value = shadow_get_depth_value(pos.xy, uv_gradient);
        if (depth_value < pos.z + rcp(255.0) || i == POM_SAMPLES - 1) {
            break;
        }
        pos += ray_step;
    }

    float prev_trace_depth = pos.z - depth_step;
    float t = (prev_depth_value - prev_trace_depth)
        / max(prev_depth_value - depth_value + pos.z - prev_trace_depth, eps);
    pom_depth = prev_trace_depth + clamp01(t) * depth_step;

    return shadow_get_uv_from_local_coord(pos.xy);
}
#endif

const float air_n = 1.000293; // for 0°C and 1 atm
const float water_n = 1.333; // for 20°C

const vec3 water_absorption_coeff
    = vec3(WATER_ABSORPTION_R, WATER_ABSORPTION_G, WATER_ABSORPTION_B)
    * rec709_to_working_color;
const vec3 water_scattering_coeff = vec3(WATER_SCATTERING);
const vec3 water_extinction_coeff
    = water_absorption_coeff + water_scattering_coeff;

const float distance_through_water = 5.0; // m

// using the built-in GLSL refract() seems to cause NaNs on Intel drivers, but
// with this function, which does the exact same thing, it's fine
vec3 refract_safe(vec3 I, vec3 N, float eta) {
    float NoI = dot(N, I);
    float k = 1.0 - eta * eta * (1.0 - NoI * NoI);
    if (k < 0.0) {
        return vec3(0.0);
    } else {
        return eta * I - (eta * NoI + sqrt(k)) * N;
    }
}

vec3 biome_water_coeff(vec3 biome_water_color) {
    const float density_scale = 0.15;
    const float biome_color_contribution = 0.33;

    const vec3 base_absorption_coeff
        = vec3(WATER_ABSORPTION_R, WATER_ABSORPTION_G, WATER_ABSORPTION_B)
        * rec709_to_working_color;
    const vec3 forest_absorption_coeff
        = -density_scale * log(vec3(0.1245, 0.1797, 0.7108));

    vec3 biome_absorption_coeff = -density_scale * log(biome_water_color + eps)
        - forest_absorption_coeff;

    return max0(
        base_absorption_coeff
        + biome_absorption_coeff * biome_color_contribution
    );
}

float get_water_caustics() {
#ifndef WATER_CAUSTICS
    return 1.0;
#else
    // TBN matrix for a face pointing directly upwards
    const mat3 tbn = mat3(-1.0, 0.0, 0.0, 0.0, 0.0, -1.0, 0.0, 1.0, 0.0);

    const bool flowing_water = false;
    const vec2 flow_dir = vec2(0.0);

    vec3 world_pos = scene_pos + cameraPosition;

    vec2 coord = -world_pos.xz;
    vec3 normal
        = tbn
        * get_water_normal(
              world_pos,
              tbn[2],
              coord,
              flow_dir,
              1.0 - rainStrength,
              flowing_water
        );

    vec3 old_pos = world_pos;
    vec3 new_pos = world_pos
        + refract_safe(light_dir, normal, air_n / water_n)
            * (distance_through_water * WATER_CAUSTICS_INTENSITY);

    float old_area
        = length_squared(dFdx(old_pos)) * length_squared(dFdy(old_pos));
    float new_area
        = length_squared(dFdx(new_pos)) * length_squared(dFdy(new_pos));

    if (old_area == 0.0 || new_area == 0.0) {
        return 1.0;
    }

    return 0.25 * inversesqrt(old_area / new_area);
#endif
}

void main() {
#ifdef SHADOW_POM_DEPTH_WRITE
    gl_FragDepth = gl_FragCoord.z;
    mat2 uv_gradient = mat2(dFdx(uv), dFdy(uv));
#endif
#ifndef COLORWHEEL
    if (material_mask == 1) { // Water
#if defined PROGRAM_SHADOW_WATER || defined PROGRAM_SHADOW_FALLBACK
        vec3 biome_water_color = srgb_eotf_inv(tint) * rec709_to_working_color;
        vec3 absorption_coeff = biome_water_coeff(biome_water_color);

        shadowcolor0_out = clamp(
            0.25 * exp(-absorption_coeff * distance_through_water)
                * get_water_caustics(),
            rcp(255.0) /* 0 is reserved */,
            1.0
        );
#endif
    } else if (material_mask == 97u) { // Tinted glass
        // 0 is treated as opaque by shadow_basic and goes to shadowtex1
        shadowcolor0_out = vec3(rcp(255.0));
    } else {
#ifdef SHADOW_POM_DEPTH_WRITE
        vec3 tangent_dir = normalize(shadow_tangent_dir);
        bool has_pom = shadow_view_dist < POM_DISTANCE
            && material_mask != MATERIAL_LAVA
            && tangent_dir.z > 0.00001;
        float pom_depth = 0.0;
        vec4 base_color;
        if (has_pom) {
            float parallax_fade
                = linear_step(0.75 * POM_DISTANCE, POM_DISTANCE, shadow_view_dist);
            vec2 parallax_uv = shadow_get_parallax_uv(
                tangent_dir,
                uv_gradient,
                parallax_fade,
                pom_depth
            );
            base_color = textureGrad(tex, parallax_uv, uv_gradient[0], uv_gradient[1]);
        } else {
            base_color = textureLod(tex, uv, 0);
        }
        if (base_color.a < 0.1) {
            discard;
        }
        if (has_pom && pom_depth > 0.0) {
            float pom_dist = pom_depth * rcp(max(tangent_dir.z, 0.00001));
            float shadow_depth_range = max(-2.0 * shadowProjectionInverse[2][2], eps);
            float depth_offset
                = min(pom_dist * POM_DEPTH, POM_DEPTH) * SHADOW_DEPTH_SCALE;
            gl_FragDepth = gl_FragCoord.z + depth_offset / shadow_depth_range;
        }
#else
        vec4 base_color = textureLod(tex, uv, 0);
        if (base_color.a < 0.1) {
            discard;
        }
#endif

        shadowcolor0_out = mix(vec3(1.0), base_color.rgb * tint, base_color.a);
        shadowcolor0_out
            = 0.25 * srgb_eotf_inv(shadowcolor0_out) * rec709_to_rec2020;
        shadowcolor0_out *= step(base_color.a, 1.0 - rcp(255.0));
    }
#else
    vec4 base_color = textureLod(tex, uv, 0);
    vec2 lmcoord;
    float ao;
    vec4 overlayColor;

    clrwl_computeFragment(base_color, base_color, lmcoord, ao, overlayColor);
    base_color.rgb = mix(base_color.rgb, overlayColor.rgb, overlayColor.a);

    if (base_color.a < 0.1) {
        discard;
    }

    vec3 outColor = mix(vec3(1.0), base_color.rgb, base_color.a);
    outColor = 0.25 * srgb_eotf_inv(outColor) * rec709_to_rec2020;
    outColor *= step(base_color.a, 1.0 - rcp(255.0));

    shadowcolor0_out = vec4(outColor, 1.0);
#endif
}
