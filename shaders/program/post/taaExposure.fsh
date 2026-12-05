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
const int colortex26Format = RG16F;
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

// Finds the nearest surface sample in a 5x5 neighborhood.
vec3 get_closest_fragment(
    sampler2D depth_sampler,
    ivec2 texel0,
    float depth_scale
) {
    ivec2 texture_size = textureSize(depth_sampler, 0);
    ivec2 active_size = clamp(
        ivec2(ceil(view_res * depth_scale - 0.5)),
        ivec2(1),
        texture_size
    );
    ivec2 max_texel = active_size - ivec2(1);

    texel0 = clamp(texel0, ivec2(0), max_texel);
    ivec2 texel1 = clamp(texel0 + ivec2(-2, -2), ivec2(0), max_texel);
    ivec2 texel2 = clamp(texel0 + ivec2(2, -2), ivec2(0), max_texel);
    ivec2 texel3 = clamp(texel0 + ivec2(-2, 2), ivec2(0), max_texel);
    ivec2 texel4 = clamp(texel0 + ivec2(2, 2), ivec2(0), max_texel);

    float depth0 = texelFetch(depth_sampler, texel0, 0).x;
    float depth1 = texelFetch(depth_sampler, texel1, 0).x;
    float depth2 = texelFetch(depth_sampler, texel2, 0).x;
    float depth3 = texelFetch(depth_sampler, texel3, 0).x;
    float depth4 = texelFetch(depth_sampler, texel4, 0).x;

    vec3 pos = depth0 < depth1 ? vec3(texel0, depth0) : vec3(texel1, depth1);
    vec3 pos1 = depth2 < depth3 ? vec3(texel2, depth2) : vec3(texel3, depth3);
    pos = pos.z < pos1.z ? pos : pos1;
    pos = pos.z < depth4 ? pos : vec3(texel4, depth4);

    return vec3((pos.xy + 0.5) * view_pixel_size * rcp(depth_scale), pos.z);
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

float get_flicker_reduction(
    vec3 history_color,
    vec3 min_color,
    vec3 max_color
) {
    const float flicker_sensitivity = 5.0;

    vec3 min_offset = history_color - min_color;
    vec3 max_offset = max_color - history_color;

    float distance_to_clip
        = length(min(min_offset, max_offset)) * flicker_sensitivity * exposure;
    return clamp01(distance_to_clip);
}

vec3 neighborhood_clipping(
    ivec2 texel,
    vec3 current_color,
    vec3 history_color,
    float distance_factor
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
    history_color = clip_aabb(history_color, min_color, max_color);
    history_color = ycocg_to_rgb(history_color);

    return history_color;
}

vec4 catmull_rom_filter_clamped(
    sampler2D sampler,
    vec2 coord,
    out float confidence,
    vec2 uv_min,
    vec2 uv_max
) {
    vec2 res = vec2(textureSize(sampler, 0));
    vec2 pixel_size = 1.0 / res;

    vec2 sample_pos = coord * res;
    vec2 tex_pos_1 = floor(sample_pos - 0.5) + 0.5;
    vec2 f = sample_pos - tex_pos_1;

    vec2 w0 = f * (-0.5 + f * (1.0 - 0.5 * f));
    vec2 w1 = 1.0 + f * f * (-2.5 + 1.5 * f);
    vec2 w2 = f * (0.5 + f * (2.0 - 1.5 * f));
    vec2 w3 = f * f * (-0.5 + 0.5 * f);

    vec2 w12 = w1 + w2;
    vec2 offset12 = w2 / w12;

    vec2 tex_pos_0 = tex_pos_1 - 1.0;
    vec2 tex_pos_3 = tex_pos_1 + 2.0;
    vec2 tex_pos_12 = tex_pos_1 + offset12;

    tex_pos_0 *= pixel_size;
    tex_pos_3 *= pixel_size;
    tex_pos_12 *= pixel_size;

    tex_pos_0 = clamp(tex_pos_0, uv_min, uv_max);
    tex_pos_3 = clamp(tex_pos_3, uv_min, uv_max);
    tex_pos_12 = clamp(tex_pos_12, uv_min, uv_max);

    vec4 result = vec4(0.0);
    result += texture(sampler, vec2(tex_pos_0.x, tex_pos_0.y)) * w0.x * w0.y;
    result += texture(sampler, vec2(tex_pos_12.x, tex_pos_0.y)) * w12.x * w0.y;
    result += texture(sampler, vec2(tex_pos_3.x, tex_pos_0.y)) * w3.x * w0.y;
    result += texture(sampler, vec2(tex_pos_0.x, tex_pos_12.y)) * w0.x * w12.y;
    result += texture(sampler, vec2(tex_pos_12.x, tex_pos_12.y)) * w12.x * w12.y;
    result += texture(sampler, vec2(tex_pos_3.x, tex_pos_12.y)) * w3.x * w12.y;
    result += texture(sampler, vec2(tex_pos_0.x, tex_pos_3.y)) * w0.x * w3.y;
    result += texture(sampler, vec2(tex_pos_12.x, tex_pos_3.y)) * w12.x * w3.y;
    result += texture(sampler, vec2(tex_pos_3.x, tex_pos_3.y)) * w3.x * w3.y;

    confidence = max_of(vec4(w0.x, w1.x, w2.x, w3.x))
        * max_of(vec4(w0.y, w1.y, w2.y, w3.y));

    return result;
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
    ivec2 output_texel = ivec2(gl_FragCoord.xy);
    ivec2 texel = ivec2(gl_FragCoord.xy * taau_render_scale);

#ifdef LOCAL_EXPOSURE
    exposure_tiles = vec4(0.0, texelFetch(colortex26, ivec2(gl_FragCoord.xy), 0).g, 0.0, 0.0);
#else
    exposure_tiles = vec4(0.0);
#endif

#ifdef TAA
#ifndef LOD_MOD_ACTIVE
    vec3 closest = get_closest_fragment(depthtex0, texel, taau_render_scale);

    const bool is_lod = false;
#else
    vec3 closest = get_closest_fragment(depthtex0, texel, taau_render_scale);
    ivec2 lod_texel = ivec2(gl_FragCoord.xy * lod_depth_tex_scale);
    vec3 closest_lod = get_closest_fragment(
        lod_depth_tex, lod_texel, lod_depth_tex_scale
    );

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
#ifdef TAAU
    float taau_min_sample_weight = clamp(TAAU_MIN_SAMPLE_WEIGHT, 0.0, 0.25);
    float blend_weight = mix(
        taau_min_sample_weight * 3.5,
        taau_min_sample_weight,
        distance_factor
    );
#else
    const float native_sample_weight = 0.10;
    float blend_weight = mix(
        native_sample_weight * 3.5,
        native_sample_weight,
        distance_factor
    );
#endif
    float alpha = max(1.0 / pixel_age, blend_weight);

#ifndef TAAU
    // Native resolution TAA
    vec3 current_color = texelFetch(colortex0, texel, 0).rgb;

    // "Tonemapping" before applying TAA in order to perform the AA in SDR
    // This improves the result because the differences between the luminances
    // are closer to how they will be in the final output
    current_color = reinhard(current_color);
    history_color = reinhard(history_color);

    history_color = neighborhood_clipping(
        texel,
        current_color,
        history_color,
        distance_factor
    );
#else
    // Temporal upscaling
    ivec2 scene_size = textureSize(colortex0, 0);
    ivec2 active_size = clamp(
        ivec2(ceil(vec2(scene_size) * taau_render_scale - 0.5)),
        ivec2(1),
        scene_size
    );
    vec2 scene_min_uv = 0.5 / vec2(scene_size);
    vec2 scene_max_uv = (vec2(active_size) - 0.5) / vec2(scene_size);
    vec2 pos = clamp(
        clamp01(uv + 0.5 * taa_offset * rcp(taau_render_scale))
            * taau_render_scale,
        scene_min_uv,
        scene_max_uv
    );

    float confidence;
    vec3 current_color = catmull_rom_filter_clamped(
        colortex0, pos, confidence, scene_min_uv, scene_max_uv
    ).rgb;

    if (min_of(current_color) < 0.0) {
        current_color = texture(colortex0, pos).rgb;
    }

    current_color = reinhard(current_color);
    history_color = reinhard(history_color);

    // Interpolate AABB bounds across pixels
    vec3 min_color = texture(colortex1, pos).rgb * 2.0 - 1.0;
    vec3 max_color = texture(colortex2, pos).rgb * 2.0 - 1.0;

    bool history_clipped;
    history_color = rgb_to_ycocg(history_color);
    history_color = clip_aabb(
        history_color, min_color, max_color, history_clipped
    );
    float flicker_reduction = history_clipped
        ? 0.0
        : get_flicker_reduction(history_color, min_color, max_color);
    history_color = ycocg_to_rgb(history_color);

    alpha *= pow(
        clamp01(confidence),
        clamp(TAAU_CONFIDENCE_REJECTION, 0.0, 8.0)
    );
    alpha *= 1.0
        - clamp(TAAU_FLICKER_REDUCTION, 0.0, 1.0) * flicker_reduction;
#endif

    // Offcenter rejection from Jessie, which is originally by Zombye
    // Reduces blur in motion
    vec2 pixel_offset = 1.0 - abs(2.0 * fract(view_res * previous_uv) - 1.0);
    float offcenter_strength = clamp(TAA_OFFCENTER_REJECTION, 0.0, 0.5);
    float offcenter_rejection
        = sqrt(pixel_offset.x * pixel_offset.y) * offcenter_strength
        + (1.0 - offcenter_strength);

    alpha = 1.0 - alpha;
    alpha *= offcenter_rejection;
    alpha = 1.0 - alpha;

#ifdef TAAU
    alpha = max(alpha, taau_min_sample_weight);
#endif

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
