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

layout(location = 0) out vec3 bloom_input;
layout(location = 1) out vec4 result;
layout(location = 2) out vec4 exposure_tiles;

/* RENDERTARGETS: 0,5,26 */

/*
const int colortex26Format = RGBA16F;
*/

in vec2 uv;

uniform sampler2D colortex26; // exposure tiles: R = luminance tiles, G = previous exposure

flat in float exposure;

#if DEBUG_VIEW == DEBUG_VIEW_HISTOGRAM
flat in vec4[HISTOGRAM_BINS / 4] histogram_pdf;
flat in float histogram_selected_bin;
#endif

// ------------
//   Uniforms
// ------------

uniform sampler2D colortex0; // Scene color
uniform sampler2D colortex5; // Scene history

#ifdef TAAU
uniform sampler2D colortex1; // TAA min color
uniform sampler2D colortex2; // TAA max color
#endif

uniform sampler2D depthtex0;

uniform mat4 gbufferModelView;
uniform mat4 gbufferModelViewInverse;
uniform mat4 gbufferProjection;
uniform mat4 gbufferProjectionInverse;

uniform mat4 gbufferPreviousModelView;
uniform mat4 gbufferPreviousProjection;

uniform vec3 cameraPosition;
uniform vec3 previousCameraPosition;

uniform float near;
uniform float far;

uniform vec2 view_res;
uniform vec2 view_pixel_size;
uniform vec2 taa_offset;

#define TEMPORAL_REPROJECTION

#include "/lib/util/lodMod.glsl"
#include "/lib/util/bicubic.glsl"
#include "/lib/util/color.glsl"
#include "/lib/util/spaceConversion.glsl"

#define TAA_OFFCENTER_REJECTION 0.35
#define LANCZOS_A RESAMPLING_PARAM

#if defined ADVANCED_EXPOSURE
const bool colortex0MipmapEnabled = true;
#endif

vec3 min_of(vec3 a, vec3 b, vec3 c, vec3 d, vec3 f) {
    return min(a, min(b, min(c, min(d, f))));
}

vec3 max_of(vec3 a, vec3 b, vec3 c, vec3 d, vec3 f) {
    return max(a, max(b, max(c, max(d, f))));
}

// Invertible tonemapping operator (Reinhard) applied before blending the
// current and previous frames Improves the appearance of emissive objects
vec3 reinhard(vec3 rgb) { return rgb / (rgb + 1.0); }

vec3 reinhard_inverse(vec3 rgb) { return rgb / (1.0 - rgb); }

// Estimates the closest fragment in a 5x5 radius with 5 samples in a cross
// pattern Improves reprojection for objects in motion
vec3 get_closest_fragment(sampler2D depth_sampler, vec2 sample_uv) {
    ivec2 depth_size = textureSize(depth_sampler, 0);

    // TAAU rasterizes geometry into the scaled lower-left viewport of the
    // full-resolution depth attachment. Use the actual view resolution for
    // viewport mapping, and the sampler size only to guard texture access.
    vec2 active_size = view_res * taau_render_scale;
    ivec2 active_max = min(
        ivec2(ceil(active_size)) - ivec2(1),
        depth_size - ivec2(1)
    );
    ivec2 texel0 = clamp(ivec2(sample_uv * active_size), ivec2(0), active_max);
    ivec2 texel1 = clamp(texel0 + ivec2(-2, -2), ivec2(0), active_max);
    ivec2 texel2 = clamp(texel0 + ivec2(2, -2), ivec2(0), active_max);
    ivec2 texel3 = clamp(texel0 + ivec2(-2, 2), ivec2(0), active_max);
    ivec2 texel4 = clamp(texel0 + ivec2(2, 2), ivec2(0), active_max);

    float depth0 = texelFetch(depth_sampler, texel0, 0).x;
    float depth1 = texelFetch(depth_sampler, texel1, 0).x;
    float depth2 = texelFetch(depth_sampler, texel2, 0).x;
    float depth3 = texelFetch(depth_sampler, texel3, 0).x;
    float depth4 = texelFetch(depth_sampler, texel4, 0).x;

    vec3 pos = depth0 < depth1 ? vec3(texel0, depth0) : vec3(texel1, depth1);
    vec3 pos1 = depth2 < depth3 ? vec3(texel2, depth2) : vec3(texel3, depth3);
    pos = pos.z < pos1.z ? pos : pos1;
    pos = pos.z < depth4 ? pos : vec3(texel4, depth4);

    return vec3((pos.xy + 0.5) * view_pixel_size / taau_render_scale, pos.z);
}

float lanczos_weight(float x) {
    return x == 0.0
        ? 1.0
        : LANCZOS_A * sin(pi * x) * sin(pi * x / LANCZOS_A)
            / (pi * pi * x * x);
}

vec4 lanczos_filter(sampler2D tex, vec2 coord) {
    ivec2 size = textureSize(tex, 0);
    vec2 pos = coord * vec2(size) - 0.5;
    ivec2 base_texel = ivec2(pos);
    ivec2 max_texel = size - ivec2(1);

    vec3 sum = vec3(0.0);
    float weight_sum = 0.0;
    float confidence = 0.0;

    for (int x = -1; x < 1; ++x) {
        for (int y = -1; y < 1; ++y) {
            ivec2 texel = clamp(base_texel + ivec2(x, y), ivec2(0), max_texel);
            float w = max(
                lanczos_weight(pos.x - float(texel.x))
                    * lanczos_weight(pos.y - float(texel.y)),
                1e-10
            );
            sum += w * texelFetch(tex, texel, 0).rgb;
            weight_sum += w;
            confidence = max(confidence, w);
        }
    }

    return vec4(sum / weight_sum, confidence);
}

// AABB clipping from "Temporal Reprojection Anti-Aliasing in INSIDE"
vec3 clip_aabb(
    vec3 history_color,
    vec3 min_color,
    vec3 max_color,
    out bool history_clipped
) {
    vec3 p_clip = 0.5 * (max_color + min_color);
    vec3 e_clip = 0.5 * (max_color - min_color);

    vec3 v_clip = history_color - p_clip;
    vec3 v_unit = v_clip / max(e_clip, 1e-3);
    vec3 a_unit = abs(v_unit);
    float ma_unit = max_of(a_unit);
    history_clipped = ma_unit > 1.0;

    return history_clipped ? p_clip + v_clip / ma_unit : history_color;
}

vec3 clip_aabb(vec3 history_color, vec3 min_color, vec3 max_color) {
    bool history_clipped;
    return clip_aabb(history_color, min_color, max_color, history_clipped);
}

float aabb_clip_distance(vec3 color, vec3 min_color, vec3 max_color) {
    vec3 distance_to_edge = min(color - min_color, max_color - color);
    return clamp01(length(distance_to_edge) * exposure * 5.0);
}

vec3 neighborhood_clipping(
    ivec2 texel,
    vec3 current_color,
    vec3 history_color,
    float distance_factor,
    out float clip_distance
) {
    vec3 min_color, max_color;

    // Fetch 3x3 neighborhood
    // a b c
    // d e f
    // g h i
    ivec2 source_max = textureSize(colortex0, 0) - ivec2(1);
    ivec2 p_a = clamp(texel + ivec2(-1, 1), ivec2(0), source_max);
    ivec2 p_b = clamp(texel + ivec2(0, 1), ivec2(0), source_max);
    ivec2 p_c = clamp(texel + ivec2(1, 1), ivec2(0), source_max);
    ivec2 p_d = clamp(texel + ivec2(-1, 0), ivec2(0), source_max);
    ivec2 p_f = clamp(texel + ivec2(1, 0), ivec2(0), source_max);
    ivec2 p_g = clamp(texel + ivec2(-1, -1), ivec2(0), source_max);
    ivec2 p_h = clamp(texel + ivec2(0, -1), ivec2(0), source_max);
    ivec2 p_i = clamp(texel + ivec2(1, -1), ivec2(0), source_max);

    vec3 a = texelFetch(colortex0, p_a, 0).rgb;
    vec3 b = texelFetch(colortex0, p_b, 0).rgb;
    vec3 c = texelFetch(colortex0, p_c, 0).rgb;
    vec3 d = texelFetch(colortex0, p_d, 0).rgb;
    vec3 e = current_color;
    vec3 f = texelFetch(colortex0, p_f, 0).rgb;
    vec3 g = texelFetch(colortex0, p_g, 0).rgb;
    vec3 h = texelFetch(colortex0, p_h, 0).rgb;
    vec3 i = texelFetch(colortex0, p_i, 0).rgb;

    // Convert to YCoCg
    // Clipping in a luminance-chrominance color space is superior because the
    // eyes are more sensitive to luminance than chrominance so an AABB where
    // luminance is one of the axes will result in less visible ghosting than
    // one which is not aligned to the luminance
    a = rgb_to_ycocg(reinhard(a));
    b = rgb_to_ycocg(reinhard(b));
    c = rgb_to_ycocg(reinhard(c));
    d = rgb_to_ycocg(reinhard(d));
    e = rgb_to_ycocg(reinhard(e));
    f = rgb_to_ycocg(reinhard(f));
    g = rgb_to_ycocg(reinhard(g));
    h = rgb_to_ycocg(reinhard(h));
    i = rgb_to_ycocg(reinhard(i));

    // Soft minimum and maximum ("Hybrid Reconstruction Antialiasing")
    //        b         a b c
    // (min d e f + min d e f) / 2
    //        h         g h i
    min_color = min_of(b, d, e, f, h);
    min_color += min_of(min_color, a, c, g, i);
    min_color *= 0.5;

    max_color = max_of(b, d, e, f, h);
    max_color += max_of(max_color, a, c, g, i);
    max_color *= 0.5;


    // Perform AABB clipping in YCoCg space, which results in a tighter AABB
    // because luminance (Y) is separated from chrominance (CoCg) as its own
    // axis
    history_color = rgb_to_ycocg(history_color);
    bool history_clipped = false;
    clip_distance = history_clipped
        ? 0.0
        : aabb_clip_distance(history_color, min_color, max_color);
    history_color = clip_aabb(
        history_color, min_color, max_color, history_clipped
    );
    history_color = ycocg_to_rgb(history_color);

    return history_color;
}

#if defined ADVANCED_EXPOSURE && DEBUG_VIEW == DEBUG_VIEW_HISTOGRAM
void draw_histogram(ivec2 texel) {
    const int width = 512;
    const int height = 256;

    const vec3 white = vec3(1.0);
    const vec3 black = vec3(0.0);
    const vec3 red = vec3(1.0, 0.0, 0.0);

    vec2 coord = texel / vec2(width, height);

    if (all(lessThan(texel, ivec2(width, height)))) {
        int index = int(HISTOGRAM_BINS * coord.x);
        float threshold = coord.y;

        result.rgb
            = histogram_pdf[index >> 2][index & 3] > threshold ? black : white;

        float median = max0(1.0 - abs(index - histogram_selected_bin));
        result.rgb = mix(result.rgb, red, median) / exposure;
    }
}
#endif

void main() {
    // Output and scene input can have different dimensions during TAAU.
    ivec2 output_texel = ivec2(gl_FragCoord.xy);
    ivec2 scene_size = textureSize(colortex0, 0);
    ivec2 texel = clamp(
        ivec2(uv * vec2(scene_size)),
        ivec2(0),
        scene_size - ivec2(1)
    );

    exposure_tiles = vec4(0.0, texelFetch(colortex26, ivec2(gl_FragCoord.xy), 0).g, 0.0, 0.0);

#ifdef TAA
#ifndef LOD_MOD_ACTIVE
    vec3 closest = get_closest_fragment(depthtex0, uv);

    const bool is_lod = false;
#else
    vec3 closest = get_closest_fragment(depthtex0, uv);
    vec3 closest_lod = get_closest_fragment(lod_depth_tex, uv);

    bool is_lod = is_lod_terrain(closest.z, closest_lod.z);

    closest = is_lod ? closest_lod : closest;
#endif

    vec3 closest_view = screen_to_view_space(closest, false, is_lod);
    vec3 closest_scene = view_to_scene_space(closest_view);

    bool hand = closest.z < hand_depth;

    vec2 velocity
        = closest.xy - reproject_scene_space(closest_scene, hand, is_lod).xy;
    vec2 previous_uv = uv - velocity;

    ivec2 history_size = textureSize(colortex5, 0);
    vec2 history_half_texel = 0.5 / vec2(history_size);
    bool history_valid = all(greaterThanEqual(previous_uv, vec2(0.0)))
        && all(lessThan(previous_uv, vec2(1.0)));
    vec2 safe_history_uv = clamp(
        previous_uv,
        history_half_texel,
        vec2(1.0) - history_half_texel
    );

    // Never issue out-of-range history fetches. Invalid reprojection starts a
    // fresh sample age and therefore receives full current-frame weight.
    vec3 history_color = history_valid
        ? catmull_rom_filter_fast_rgb(colortex5, safe_history_uv, 0.6)
        : vec3(0.0);
    history_color = max0(history_color); // Eliminate NaNs in the history

    float pixel_age = 0.0;
    if (history_valid) {
        ivec2 history_texel = clamp(
            ivec2(previous_uv * vec2(history_size)),
            ivec2(0),
            history_size - ivec2(1)
        );
        pixel_age = max0(texelFetch(colortex5, history_texel, 0).a);
    }
    pixel_age += 1.0;

    // Distance factor to favour responsiveness closer to the camera and image
    // stability further away
    float distance_factor = 1.0 - exp2(-0.025 * length(closest_view));

    // Dynamic blend weight lending equal weight to all frames in the history,
    // drastically reducing time taken to converge when upscaling
    float blend_weight = mix(TAA_BLEND_WEIGHT * 3.5, TAA_BLEND_WEIGHT, distance_factor);
    float alpha = max(1.0 / (pixel_age * pixel_age), blend_weight);

#ifndef TAAU
    // Native resolution TAA
    vec3 current_color = texelFetch(colortex0, texel, 0).rgb;

    // "Tonemapping" before applying TAA in order to perform the AA in SDR
    // This improves the result because the differences between the luminances
    // are closer to how they will be in the final output
    current_color = reinhard(current_color);
    history_color = reinhard(history_color);

    float clip_distance;
    history_color = neighborhood_clipping(
        texel,
        current_color,
        history_color,
        distance_factor,
        clip_distance
    );
#else
    // Temporal upscaling
    vec2 pos = clamp01(uv + 0.5 * taa_offset * rcp(taau_render_scale))
        * taau_render_scale;

    vec4 current_sample = lanczos_filter(colortex0, pos);
    vec3 current_color = current_sample.rgb;
    float confidence = current_sample.a;

    if (min_of(current_color) < 0.0) {
        // Fix negatives arising around very dark objects
        current_color = texture(colortex0, pos).rgb;
    }

    current_color = reinhard(current_color);
    history_color = reinhard(history_color);

    // Interpolate AABB bounds across pixels
    vec3 min_color = texture(colortex1, pos).rgb * 2.0 - 1.0;
    vec3 max_color = texture(colortex2, pos).rgb * 2.0 - 1.0;

    history_color = rgb_to_ycocg(history_color);
    bool history_clipped = false;
    float clip_distance = history_clipped
        ? 0.0
        : aabb_clip_distance(history_color, min_color, max_color);
    history_color = clip_aabb(
        history_color, min_color, max_color, history_clipped
    );
    history_color = ycocg_to_rgb(history_color);

    if (taau_render_scale < 1.0) alpha *= confidence;
    alpha *= 1.0 - clip_distance;
    float luma_difference = distance(history_color, current_color)
        / max(dot(history_color, luminance_weights), 1e-4);
    luma_difference = sqr(luma_difference) * TAA_LUMA_REJECTION;
    alpha /= 1.0 + luma_difference * TAA_ANTI_FLICKER;
#endif

    // Offcenter rejection from Jessie, which is originally by Zombye
    // Reduces blur in motion
    vec2 pixel_offset = 1.0 - abs(2.0 * fract(view_res * previous_uv) - 1.0);
    float offcenter_rejection
        = sqrt(pixel_offset.x * pixel_offset.y) * TAA_OFFCENTER_REJECTION
        + (1.0 - TAA_OFFCENTER_REJECTION);

    alpha = 1.0 - alpha;
    alpha *= offcenter_rejection;
    alpha = 1.0 - alpha;

    current_color = mix(history_color, current_color, alpha);
    current_color = reinhard_inverse(current_color);

    result = vec4(current_color, pixel_age * offcenter_rejection);
#else // TAA disabled
    result = texelFetch(colortex0, texel, 0);
#endif

    // Store exposure in the alpha component of the bottom left texel of the
    // history buffer
    if (output_texel == ivec2(0)) {
        result.a = exposure;
    }

#if defined ADVANCED_EXPOSURE && DEBUG_VIEW == DEBUG_VIEW_HISTOGRAM
    draw_histogram(texel);
#endif

    bloom_input = result.rgb;

#ifdef LOCAL_EXPOSURE
    // One tile per 256 screen pixels, written into the tile buffer corner.
    ivec2 tile_res = ivec2(view_res / 256.0);
    ivec2 tile_pos = ivec2(gl_FragCoord.xy);

    if (all(lessThan(tile_pos, tile_res))) {
        vec2 tile_uv = (vec2(tile_pos) + 0.5) / vec2(tile_res);
        vec2 span = 1.0 / vec2(tile_res);

        float luminance = 0.0;
        for (int y = 0; y < 4; ++y) {
            for (int x = 0; x < 4; ++x) {
                vec2 offset = (vec2(float(x), float(y)) + 0.5) * 0.25 - 0.5;
                vec3 rgb = texture(
                    colortex0, (tile_uv + offset * span) * taau_render_scale
                ).rgb;
                luminance += dot(max0(rgb), luminance_weights_ap1);
            }
        }

        exposure_tiles.r = luminance * 0.0625;
    }
#endif
}
