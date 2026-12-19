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

#if !defined INCLUDE_LIGHTING_PCSS
#define INCLUDE_LIGHTING_PCSS

#include "/lib/util/math.glsl"

#if !defined INCLUDE_LIGHTING_PCSS_COMMON
#define INCLUDE_LIGHTING_PCSS_COMMON

// Fade from close shadows (shadow maps) to distant shadows (lightmap or SSRT)
float get_shadow_distance_fade(vec3 scene_pos, vec3 shadow_screen_pos) {
    float effective_shadow_distance = min(shadowDistance, far);
    return linear_step(
        0.1,
        1.0,
        pow32(
            max(max_of(abs(shadow_screen_pos.xy * 2.0 - 1.0)),
                length_squared(scene_pos) * rcp(sqr(effective_shadow_distance)))
        )
    );
}

// Fake, lightmap-based shadows for outside of the shadow range or when shadows
// are disabled
float get_lightmap_shadows(float skylight) {
    return smoothstep(13.5 / 15.0, 14.5 / 15.0, skylight);
}

// Prevents light leaking in caves by cancelling out sunlight in very low
// skylight
float get_lightmap_light_leak_prevention(float skylight) {
    return smoothstep(0.0 / 15.0, 2.0 / 15.0, skylight);
}

#endif // INCLUDE_LIGHTING_PCSS_COMMON

#if !defined INCLUDE_LIGHTING_DISTORTION
#define INCLUDE_LIGHTING_DISTORTION

#include "/lib/util/math.glsl"

// Euclidian distance is defined as sqrt(a^2 + b^2 + ...). This function instead
// does quartic_root(a^4 + b^4 + ...). This results in smaller distances along
// the diagonal axes
float quartic_length(vec2 v) { return sqrt(sqrt(pow4(v.x) + pow4(v.y))); }

float get_distortion_factor(vec2 shadow_clip_pos) {
    return quartic_length(shadow_clip_pos) * SHADOW_DISTORTION
        + (1.0 - SHADOW_DISTORTION);
}

vec3 distort_shadow_space(vec3 shadow_clip_pos, float distortion_factor) {
    return shadow_clip_pos
        * vec3(vec2(rcp(distortion_factor)), SHADOW_DEPTH_SCALE);
}

vec3 distort_shadow_space(vec3 shadow_clip_pos) {
    float distortion_factor = get_distortion_factor(shadow_clip_pos.xy);
    return distort_shadow_space(shadow_clip_pos, distortion_factor);
}


// Shadow bias method from Complementary Reimagined by Emin
// Many thanks to Emin for letting me use it <3
// https://www.complementary.dev/reimagined
vec3 get_shadow_bias(vec3 scene_pos, vec3 normal, float NoL, float skylight) {
#if defined WORLD_END
    skylight = 1.0;
#endif

    // Shadow bias without peter-panning
    return 0.25 * normal * clamp01(0.12 + 0.01 * length(scene_pos))
        * (2.0 - clamp01(NoL));
}

#endif // INCLUDE_LIGHTING_DISTORTION


#ifdef fsh

#if defined WORLD_OVERWORLD || defined WORLD_END

#ifdef PCSS_SHADOWS

#include "/lib/util/color.glsl"
#include "/lib/util/bicubic.glsl"
#include "/lib/util/dither.glsl"
#include "/lib/offset/random.glsl"
#if !defined INCLUDE_UTILITY_ROTATION
#define INCLUDE_UTILITY_ROTATION

mat2 get_rotation_matrix(float angle) {
    float cosine = cos(angle);
    float sine = sin(angle);
    return mat2(cosine, -sine, sine, cosine);
}

// Rotation matrix using Rodriguez's rotation formula
// https://math.stackexchange.com/questions/3233842/rotation-matrix-from-axis-angle-representation
mat3 get_rotation_matrix(vec3 axis, float cosine, float sine) {
    vec3 mul = axis - axis * cosine;
    vec3 add = axis * sine;
    vec3 axis_sq = axis * axis;
    vec3 diagonal = axis_sq + (cosine - cosine * axis_sq);

    return mat3(
        diagonal.x,
        axis.x * mul.y - add.z,
        axis.x * mul.z + add.y,
        axis.x * mul.y + add.z,
        diagonal.y,
        axis.y * mul.z - add.x,
        axis.x * mul.z - mul.y,
        axis.y * mul.z + add.x,
        diagonal.z
    );
}

mat3 get_rotation_matrix(vec3 axis, float angle) {
    return get_rotation_matrix(axis, cos(angle), sin(angle));
}

#endif // INCLUDE_UTILITY_ROTATION


// Compare a depth value against shadowtex1. The filtered PCSS implementation
// is compiled only in passes that bind shadowtex1 as a comparison sampler;
// raw-depth consumers include this file only for the shared distortion helpers.
float shadow_compare(vec2 uv, float reference_depth) {
    return texture(shadowtex1, vec3(uv, reference_depth));
}

const ivec2[9] blur_kernel_offsets_3x3 = ivec2[9](
    ivec2(-1, -1),
    ivec2(0, -1),
    ivec2(1, -1),
    ivec2(-1, 0),
    ivec2(0, 0),
    ivec2(1, 0),
    ivec2(-1, 1),
    ivec2(0, 1),
    ivec2(1, 1)
);

const int shadow_pcf_steps_min = 6;
const float shadow_pcf_steps_scale = 1.0;
const float shadow_blocker_search_radius = 0.5;
const float shadow_softness = 1.0;
const int shadow_blocker_search_steps = 3;
const float shadow_blocker_max_depth = 0.1;

const int shadow_map_res = int(float(shadowMapResolution) * MC_SHADOW_QUALITY);
const float shadow_map_pixel_size = rcp(float(shadow_map_res));

// one Vogel tap -> 4 hardware-filtered taps at half-texel offsets
float shadow_sample_4tap(vec3 shadow_screen_pos, vec2 uv) {
    float o = shadow_map_pixel_size * 0.5;

    float shadow = 0.0;
    shadow += shadow_compare(uv - vec2(o), shadow_screen_pos.z);
    shadow += shadow_compare(uv + vec2(o, -o), shadow_screen_pos.z);
    shadow += shadow_compare(uv + vec2(-o, o), shadow_screen_pos.z);
    shadow += shadow_compare(uv + vec2(o), shadow_screen_pos.z);

    return shadow * 0.25;
}

vec2 blocker_search(
    vec3 scene_pos,
    float dither,
    bool has_sss,
    out vec3 sss_tint
) {
    int step_count = has_sss ? SSS_STEPS : shadow_blocker_search_steps;

    vec3 shadow_view_pos = transform(shadowModelView, scene_pos);
    vec3 shadow_clip_pos = project_ortho(shadowProjection, shadow_view_pos);
    float ref_z = shadow_clip_pos.z * (SHADOW_DEPTH_SCALE * 0.5) + 0.5;

    float distortion_factor = get_distortion_factor(shadow_clip_pos.xy);
    float radius = shadow_blocker_search_radius * shadowProjection[0].x
        * (0.5 + 0.5 * linear_step(0.2, 0.4, light_dir.y));
    radius = max(radius, 4.0 * shadow_map_pixel_size * distortion_factor);

    float min_blocker_depth = max(ref_z - shadow_blocker_max_depth, 0.0);

    float depth_sum = 0.0;
    float weight_sum = 0.0;
    float depth_sum_sss = 0.0;
    vec3 sss_tint_sum = vec3(0.0);

    for (int i = 0; i < step_count; ++i) {
        vec2 offset = vogel_disc_sample(i, step_count, dither * tau) * radius;
        vec2 uv = shadow_clip_pos.xy + offset;
        uv /= get_distortion_factor(uv);
        uv = uv * 0.5 + 0.5;

        ivec2 texel = clamp(
            ivec2(uv * shadow_map_res),
            ivec2(0),
            ivec2(shadow_map_res - 1)
        );
        float depth = texelFetch(shadowtex0, texel, 0).x;
        float weight = step(depth, ref_z);
        depth = max(depth, min_blocker_depth);

        depth_sum += weight * depth;
        weight_sum += weight;
        depth_sum_sss += max0(ref_z - depth);

        if (has_sss) {
            vec3 sample_color = texelFetch(shadowcolor0, texel, 0).rgb * 4.0;
            float has_tint = weight * step(eps, max_of(sample_color));
            sss_tint_sum += mix(vec3(1.0), sample_color, has_tint);
        }
    }

    sss_tint = has_sss ? sss_tint_sum * rcp(float(step_count)) : vec3(1.0);

    float blocker_depth = weight_sum == 0.0 ? 0.0 : depth_sum / weight_sum;
    float sss_depth = -shadowProjectionInverse[2].z * depth_sum_sss
        * rcp(SHADOW_DEPTH_SCALE * float(step_count));

    return vec2(blocker_depth, sss_depth);
}

vec2 blocker_search(vec3 scene_pos, float dither, bool has_sss) {
    vec3 unused_tint;
    return blocker_search(scene_pos, dither, has_sss, unused_tint);
}

vec4 shadow_sample_color_bilinear(
    vec3 shadow_screen_pos_translucent,
    vec2 uv_translucent
) {
    vec2 pos_texel = uv_translucent * shadow_map_res - 0.5;
    ivec2 base_texel = clamp(
        ivec2(floor(pos_texel)),
        ivec2(0),
        ivec2(shadow_map_res - 2)
    );
    vec2 f = clamp01(pos_texel - vec2(base_texel));
    vec2 gather_uv = (vec2(base_texel) + 1.0) * shadow_map_pixel_size;

    vec4 solid_occ = textureGather(
        shadowtex1,
        gather_uv,
        shadow_screen_pos_translucent.z
    ).wzxy;
    vec4 trans_depth = textureGather(shadowtex0, gather_uv, 0).wzxy;
    vec4 trans_occ = step(shadow_screen_pos_translucent.z, trans_depth);

    vec3 tint00 = texelFetch(shadowcolor0, base_texel + ivec2(0, 0), 0).rgb * 4.0;
    vec3 tint10 = texelFetch(shadowcolor0, base_texel + ivec2(1, 0), 0).rgb * 4.0;
    vec3 tint01 = texelFetch(shadowcolor0, base_texel + ivec2(0, 1), 0).rgb * 4.0;
    vec3 tint11 = texelFetch(shadowcolor0, base_texel + ivec2(1, 1), 0).rgb * 4.0;

    vec3 c00 = vec3(trans_occ.x)
        + (solid_occ.x - trans_occ.x) * tint00;
    vec3 c10 = vec3(trans_occ.y)
        + (solid_occ.y - trans_occ.y) * tint10;
    vec3 c01 = vec3(trans_occ.z)
        + (solid_occ.z - trans_occ.z) * tint01;
    vec3 c11 = vec3(trans_occ.w)
        + (solid_occ.w - trans_occ.w) * tint11;

    vec3 combined = mix(mix(c00, c10, f.x), mix(c01, c11, f.x), f.y);
    float solid = mix(
        mix(solid_occ.x, solid_occ.y, f.x),
        mix(solid_occ.z, solid_occ.w, f.x),
        f.y
    );

    return vec4(clamp01(combined), solid);
}

vec3 shadow_pcf(
    vec3 shadow_screen_pos,
    vec3 shadow_clip_pos,
    vec3 shadow_screen_pos_translucent,
    vec3 shadow_clip_pos_translucent,
    float penumbra_size,
    float dither
) {
    // penumbra_size > max_filter_radius: blur
    // penumbra_size < min_filter_radius: anti-alias (blur then sharpen)
    float distortion_factor = get_distortion_factor(shadow_clip_pos.xy);
    float min_filter_radius = 2.0 * shadow_map_pixel_size * distortion_factor;

    float filter_radius = max(penumbra_size, min_filter_radius);
    float filter_scale = sqr(filter_radius / min_filter_radius);

    int step_count
        = int(shadow_pcf_steps_min + shadow_pcf_steps_scale * filter_scale);
    step_count = min(step_count, SHADOW_PCF_ITERATIONS);

    float shadow = 0.0;

    vec3 color_sum = vec3(0.0);
    float color_solid_sum = 0.0;
    vec3 color_min = vec3(1.0);
    bool has_translucent = false;

    // perform first 4 iterations and filter shadow color
    for (int i = 0; i < 4; ++i) {
        vec2 offset
            = vogel_disc_sample(i, step_count, dither * tau) * filter_radius;

        vec2 uv = shadow_clip_pos.xy + offset;
        uv /= get_distortion_factor(uv);
        uv = uv * 0.5 + 0.5;

        shadow += shadow_sample_4tap(shadow_screen_pos, uv);

        vec2 uv_t = shadow_clip_pos_translucent.xy + offset;
        uv_t /= get_distortion_factor(uv_t);
        uv_t = uv_t * 0.5 + 0.5;

        vec4 sample_color = shadow_sample_color_bilinear(
            shadow_screen_pos_translucent,
            uv_t
        );
        float sample_solid = sample_color.a;
        color_sum += sample_color.rgb;
        color_solid_sum += sample_solid;

        if (max_of(vec3(sample_solid) - sample_color.rgb) > eps) {
            has_translucent = true;
            if (sample_solid > eps) {
                color_min = min(
                    color_min,
                    sample_color.rgb * rcp(sample_solid)
                );
            }
        }
    }

    // exit early if outside shadow (and no translucent color in probe) or fully occluded
    if (shadow > 4.0 - eps) {
        if (!has_translucent) {
            return vec3(1.0);
        }
    } else if (shadow < eps) {
        return vec3(0.0);
    }

    // perform remaining iterations
    for (int i = 4; i < step_count; ++i) {
        vec2 offset
            = vogel_disc_sample(i, step_count, dither * tau) * filter_radius;

        vec2 uv = shadow_clip_pos.xy + offset;
        uv /= get_distortion_factor(uv);
        uv = uv * 0.5 + 0.5;

        shadow += shadow_sample_4tap(shadow_screen_pos, uv);

        if (has_translucent) {
            vec2 uv_t = shadow_clip_pos_translucent.xy + offset;
            uv_t /= get_distortion_factor(uv_t);
            uv_t = uv_t * 0.5 + 0.5;

            vec4 sample_color = shadow_sample_color_bilinear(
                shadow_screen_pos_translucent,
                uv_t
            );
            float sample_solid = sample_color.a;
            color_sum += sample_color.rgb;
            color_solid_sum += sample_solid;

            if (max_of(vec3(sample_solid) - sample_color.rgb) > eps) {
                if (sample_solid > eps) {
                    color_min = min(
                        color_min,
                        sample_color.rgb * rcp(sample_solid)
                    );
                }
            }
        }
    }

    float rcp_steps = rcp(float(step_count));
    float raw_shadow = shadow * rcp_steps;

    // sharpening for small penumbra sizes
    float sharpening_threshold
        = 0.4 * max0((min_filter_radius - penumbra_size) / min_filter_radius);
    float sharpened_shadow = linear_step(
        sharpening_threshold,
        1.0 - sharpening_threshold,
        raw_shadow
    );

    float color_edge_weight = clamp01(abs(raw_shadow - sharpened_shadow));
    vec3 color_factor = color_sum * rcp(max(color_solid_sum, eps));
    vec3 color = has_translucent
        ? mix(color_factor, color_min, sqrt(color_edge_weight))
        : vec3(1.0);
    return sharpened_shadow * clamp01(color);
}

vec2 blocker_search_uncolored(vec3 scene_pos, float dither, bool has_sss) {
    int step_count = has_sss ? SSS_STEPS : shadow_blocker_search_steps;

    vec3 shadow_view_pos = transform(shadowModelView, scene_pos);
    vec3 shadow_clip_pos = project_ortho(shadowProjection, shadow_view_pos);
    float ref_z = shadow_clip_pos.z * (SHADOW_DEPTH_SCALE * 0.5) + 0.5;

    float distortion_factor = get_distortion_factor(shadow_clip_pos.xy);
    float radius = shadow_blocker_search_radius * shadowProjection[0].x
        * (0.5 + 0.5 * linear_step(0.2, 0.4, light_dir.y));
    radius = max(radius, 4.0 * shadow_map_pixel_size * distortion_factor);

    float min_blocker_depth = max(ref_z - shadow_blocker_max_depth, 0.0);

    float depth_sum = 0.0;
    float weight_sum = 0.0;
    float depth_sum_sss = 0.0;

    for (int i = 0; i < step_count; ++i) {
        vec2 offset = vogel_disc_sample(i, step_count, dither * tau) * radius;
        vec2 uv = shadow_clip_pos.xy + offset;
        uv /= get_distortion_factor(uv);
        uv = uv * 0.5 + 0.5;

        ivec2 texel = clamp(
            ivec2(uv * shadow_map_res),
            ivec2(0),
            ivec2(shadow_map_res - 1)
        );
        float depth = texelFetch(shadowtex0, texel, 0).x;
        float weight = step(depth, ref_z);
        depth = max(depth, min_blocker_depth);

        depth_sum += weight * depth;
        weight_sum += weight;
        depth_sum_sss += max0(ref_z - depth);
    }

    float blocker_depth = weight_sum == 0.0 ? 0.0 : depth_sum / weight_sum;
    float sss_depth = -shadowProjectionInverse[2].z * depth_sum_sss
        * rcp(SHADOW_DEPTH_SCALE * float(step_count));

    return vec2(blocker_depth, sss_depth);
}

vec3 shadow_pcf_uncolored(
    vec3 shadow_screen_pos,
    vec3 shadow_clip_pos,
    float penumbra_size,
    float dither
) {
    float distortion_factor = get_distortion_factor(shadow_clip_pos.xy);
    float min_filter_radius = 2.0 * shadow_map_pixel_size * distortion_factor;

    float filter_radius = max(penumbra_size, min_filter_radius);
    float filter_scale = sqr(filter_radius / min_filter_radius);

    int step_count
        = int(shadow_pcf_steps_min + shadow_pcf_steps_scale * filter_scale);
    step_count = min(step_count, SHADOW_PCF_ITERATIONS);

    float shadow = 0.0;

    for (int i = 0; i < 4; ++i) {
        vec2 offset
            = vogel_disc_sample(i, step_count, dither * tau) * filter_radius;

        vec2 uv = shadow_clip_pos.xy + offset;
        uv /= get_distortion_factor(uv);
        uv = uv * 0.5 + 0.5;

        shadow += shadow_sample_4tap(shadow_screen_pos, uv);
    }

    if (shadow > 4.0 - eps) {
        return vec3(1.0);
    } else if (shadow < eps) {
        return vec3(0.0);
    }

    for (int i = 4; i < step_count; ++i) {
        vec2 offset
            = vogel_disc_sample(i, step_count, dither * tau) * filter_radius;

        vec2 uv = shadow_clip_pos.xy + offset;
        uv /= get_distortion_factor(uv);
        uv = uv * 0.5 + 0.5;

        shadow += shadow_sample_4tap(shadow_screen_pos, uv);
    }

    float rcp_steps = rcp(float(step_count));
    float raw_shadow = shadow * rcp_steps;

    float sharpening_threshold
        = 0.4 * max0((min_filter_radius - penumbra_size) / min_filter_radius);
    float sharpened_shadow = linear_step(
        sharpening_threshold,
        1.0 - sharpening_threshold,
        raw_shadow
    );

    return vec3(sharpened_shadow);
}

vec3 get_filtered_shadows(
    vec3 scene_pos,
    vec3 flat_normal,
    float skylight,
    float cloud_shadows,
    float sss_amount,
    inout float distance_fade,
    inout float sss_depth,
    out vec3 sss_tint
) {
    sss_depth = 0.0;
    sss_tint = vec3(1.0);

    float NoL = dot(flat_normal, light_dir);

    vec3 bias = get_shadow_bias(scene_pos, flat_normal, NoL, skylight);

    // Light leaking prevention from Complementary Reimagined, used with
    // permission
    vec3 edge_factor
        = 0.1 - 0.2 * fract(scene_pos + cameraPosition + flat_normal * 0.01);
    edge_factor -= edge_factor * skylight;

    vec3 shadow_view_pos
        = transform(shadowModelView, scene_pos + bias + edge_factor);
    vec3 shadow_clip_pos = project_ortho(shadowProjection, shadow_view_pos);
    vec3 shadow_screen_pos = distort_shadow_space(shadow_clip_pos) * 0.5 + 0.5;

    distance_fade = get_shadow_distance_fade(scene_pos, shadow_screen_pos);

    if (distance_fade >= 1.0) {
        return vec3(1.0);
    }

    float dither = texelFetch(noisetex, ivec2(gl_FragCoord.xy) & 511, 0).b;
    dither = r1(frameCounter, dither);

#ifdef SHADOW_VPS
    vec2 blocker_search_result
        = blocker_search(scene_pos + bias, dither, sss_amount > eps, sss_tint);

    sss_depth = blocker_search_result.y;

    if (NoL < 1e-3) {
        return vec3(0.0); // now we can exit early for SSS blocks
    }
    if (blocker_search_result.x < eps) {
        return vec3(1.0); // blocker search empty handed => no occluders
    }

    float penumbra_size = 16.0 * SHADOW_PENUMBRA_SCALE
        * (shadow_screen_pos.z - blocker_search_result.x)
        / blocker_search_result.x;
    penumbra_size
        *= 5.0 - 4.0 * cloud_shadows; // Increase penumbra radius inside cloud
                                      // shadows, nice overcast look
    penumbra_size = min(penumbra_size, shadow_blocker_search_radius);
    penumbra_size *= shadowProjection[0].x;
#else
    float penumbra_size = sqrt(0.5) * shadow_map_pixel_size;

    // Increase blur radius to approximate subsurface scattering
    penumbra_size *= 1.0 + 7.0 * sss_amount;
#endif

    penumbra_size *= shadow_softness;

    // Calculate position without light leaking fix applied, for colored shadow
    // Applying light leaking fix to translucent shadows causes artifacts on
    // water caustics
    vec3 shadow_view_pos_translucent
        = transform(shadowModelView, scene_pos + bias);
    vec3 shadow_clip_pos_translucent
        = project_ortho(shadowProjection, shadow_view_pos_translucent);
    vec3 shadow_screen_pos_translucent
        = distort_shadow_space(shadow_clip_pos_translucent) * 0.5 + 0.5;

    vec3 shadow = shadow_pcf(
        shadow_screen_pos,
        shadow_clip_pos,
        shadow_screen_pos_translucent,
        shadow_clip_pos_translucent,
        penumbra_size,
        dither
    );

    float shadow_luminance = dot(shadow, vec3(0.2126, 0.7152, 0.0722));
    shadow = mix(vec3(shadow_luminance), shadow, SHADOW_COLOR_STRENGTH);

    return shadow;
}

vec3 get_filtered_shadows(
    vec3 scene_pos,
    vec3 flat_normal,
    float skylight,
    float cloud_shadows,
    float sss_amount,
    inout float distance_fade,
    inout float sss_depth
) {
    vec3 unused_tint;
    return get_filtered_shadows(
        scene_pos,
        flat_normal,
        skylight,
        cloud_shadows,
        sss_amount,
        distance_fade,
        sss_depth,
        unused_tint
    );
}

vec3 get_filtered_shadows_uncolored(
    vec3 scene_pos,
    vec3 flat_normal,
    float skylight,
    float cloud_shadows,
    float sss_amount,
    inout float distance_fade,
    inout float sss_depth
) {
    sss_depth = 0.0;

    float NoL = dot(flat_normal, light_dir);

    vec3 bias = get_shadow_bias(scene_pos, flat_normal, NoL, skylight);

    // Light leaking prevention from Complementary Reimagined, used with
    // permission
    vec3 edge_factor
        = 0.1 - 0.2 * fract(scene_pos + cameraPosition + flat_normal * 0.01);
    edge_factor -= edge_factor * skylight;

    vec3 shadow_view_pos
        = transform(shadowModelView, scene_pos + bias + edge_factor);
    vec3 shadow_clip_pos = project_ortho(shadowProjection, shadow_view_pos);
    vec3 shadow_screen_pos = distort_shadow_space(shadow_clip_pos) * 0.5 + 0.5;

    distance_fade = get_shadow_distance_fade(scene_pos, shadow_screen_pos);

    if (distance_fade >= 1.0) {
        return vec3(1.0);
    }

    float dither = texelFetch(noisetex, ivec2(gl_FragCoord.xy) & 511, 0).b;
    dither = r1(frameCounter, dither);

#ifdef SHADOW_VPS
    vec2 blocker_search_result
        = blocker_search_uncolored(scene_pos + bias, dither, sss_amount > eps);

    sss_depth = blocker_search_result.y;

    if (NoL < 1e-3) {
        return vec3(0.0); // now we can exit early for SSS blocks
    }
    if (blocker_search_result.x < eps) {
        return vec3(1.0); // blocker search empty handed => no occluders
    }

    float penumbra_size = 16.0 * SHADOW_PENUMBRA_SCALE
        * (shadow_screen_pos.z - blocker_search_result.x)
        / blocker_search_result.x;
    penumbra_size
        *= 5.0 - 4.0 * cloud_shadows; // Increase penumbra radius inside cloud
                                      // shadows, nice overcast look
    penumbra_size = min(penumbra_size, shadow_blocker_search_radius);
    penumbra_size *= shadowProjection[0].x;
#else
    float penumbra_size = sqrt(0.5) * shadow_map_pixel_size;

    // Increase blur radius to approximate subsurface scattering
    penumbra_size *= 1.0 + 7.0 * sss_amount;
#endif

    penumbra_size *= shadow_softness;

    vec3 shadow = shadow_pcf_uncolored(
        shadow_screen_pos,
        shadow_clip_pos,
        penumbra_size,
        dither
    );

    return shadow;
}
#endif // PCSS_SHADOWS
#endif // WORLD_OVERWORLD || WORLD_END

#endif // fsh

#endif // INCLUDE_LIGHTING_PCSS
