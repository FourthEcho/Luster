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

#if !defined INCLUDE_POST_LENS2
#define INCLUDE_POST_LENS2

#include "/lib/global.glsl"

in vec2 uv;

// Uniforms shared by both passes
uniform sampler2D colortex0;
uniform sampler2D depthtex0;
uniform mat4 gbufferProjection;
uniform mat4 gbufferProjectionInverse;
uniform float near, far;
uniform vec2 view_pixel_size;
uniform vec2 taa_offset;

#if defined DOF_PASS

// Depth of field
uniform float aspectRatio;
uniform float centerDepthSmooth;
uniform float screenBrightness;

#include "/lib/util/lodMod.glsl"
#include "/lib/util/spaceConversion.glsl"

#include "/lib/offset/bokeh.glsl"

// The bokeh gather reads from mip levels, so large out-of-focus areas stay
// smooth instead of dissolving into scattered sample points
const bool colortex0MipmapEnabled = true;

const vec2 sensor_width
    = DOF_SENSOR_WIDTH * vec2(1.0 / DOF_ANAMORPHIC_STRETCH, 1.0) * 1e-3;

// View-space distance of a screen depth value
float screen_to_view_distance(float depth) {
    float z_ndc = depth * 2.0 - 1.0;
    return gbufferProjectionInverse[3].z
        / (gbufferProjectionInverse[2].w * z_ndc + gbufferProjectionInverse[3].w);
}

// Circle of confusion diameter in UV space for a view-space distance and a
// view-space focus distance, from focal length and aperture diameter
vec2 get_coc(float dist, float focus, vec2 focal_length, vec2 aperture) {
    vec2 numerator   = focal_length * aperture * (dist - focus);
    vec2 denominator = dist * (focus - aperture);

    return abs(numerator) * rcp(max(denominator, 1e-20)) * 1e3 * focal_length * tau;
}

vec2 corner_uv(vec2 pos, float lod) {
    vec2 max_uv
        = vec2(1.0) - 2.0 * exp2(lod) * view_pixel_size * rcp(taau_render_scale);
    return clamp(pos, vec2(0.0), max_uv) * taau_render_scale;
}

// Focus distance as a screen depth value, per the selected focus mode
float get_focus_screen_depth() {
#if DOF_FOCUS_MODE == DOF_FOCUS_MODE_AUTO // Automatic
    float focus = centerDepthSmooth;
#elif DOF_FOCUS_MODE == DOF_FOCUS_MODE_MANUAL // Manual
    float focus = DOF_FOCUS_DISTANCE;
          focus = (far * (focus - near)) / (focus * (far - near));
#elif DOF_FOCUS_MODE == DOF_FOCUS_MODE_MANUAL_PLUS // Manual + brightness
    float focus = screenBrightness * DOF_FOCUS_DISTANCE;
          focus = (far * (focus - near)) / (focus * (far - near));
#elif DOF_FOCUS_MODE == DOF_FOCUS_MODE_AUTO_PLUS // Automatic + brightness
    float offset    = screenBrightness * 2.0 - 1.0;
    float autofocus = linearize_depth(centerDepthSmooth) * 0.5;
    float focus     = offset > 0.0
        ? autofocus + (offset * DOF_FOCUS_DISTANCE)
        : autofocus * clamp01(offset * 0.9 + 1.1);
          focus = (far * (focus - near)) / (focus * (far - near));
#endif

    return focus;
}

void main() {
    ivec2 texel = ivec2(gl_FragCoord.xy);

    float depth = texelFetch(depthtex0, texel, 0).x;

#ifdef LOD_MOD_ACTIVE
    float depth_lod = texelFetch(lod_depth_tex, texel, 0).x;
    if (is_lod_terrain(depth, depth_lod)) {
        depth = view_to_screen_space_depth(
            gbufferProjection,
            screen_to_view_space_depth(lod_projection_matrix_inverse, depth_lod)
        );
    }
#endif

    // Very close geometry (the hand) is not blurred
    if (depth < hand_depth) {
        scene_color = texelFetch(colortex0, texel, 0).rgb;
        return;
    }

    float focus_dist = screen_to_view_distance(get_focus_screen_depth());
    float dist       = screen_to_view_distance(depth);

    vec2 focal_length = 0.5 * sensor_width * gbufferProjection[0].x;
    vec2 aperture     = focal_length / DOF_FSTOP;

    vec2 pixel_coc   = get_coc(dist, focus_dist, focal_length, aperture);
    float coc_pixels = max_of(pixel_coc) * rcp(min_of(view_pixel_size));

    vec3 sharp_color = texelFetch(colortex0, texel, 0).rgb;

    // No visible blur when the circle of confusion is smaller than a pixel
    if (coc_pixels < 0.5) {
        scene_color = sharp_color;
        return;
    }

    vec2 projection_coord = (uv - 0.5) * vec2(DOF_ANAMORPHIC_STRETCH * aspectRatio, 1.0);
    vec2 dispersion_dir   = projection_coord * rcp(max(length(projection_coord), 1e-4));
          dispersion_dir   = clamp(dispersion_dir, -1.0, 1.0);

    vec2 view_res = rcp(view_pixel_size);

    vec3 result = vec3(0.0);
    uint weight = 0u;

#if DOF_SAMPLES == 30
    for (uint i = 0u; i < 30u; ++i) {
        vec2 bokeh = pentagonal_bokeh_dof_30[i];
#elif DOF_SAMPLES == 50
    for (uint i = 0u; i < 50u; ++i) {
        vec2 bokeh = pentagonal_bokeh_dof_50[i];
#elif DOF_SAMPLES == 75
    for (uint i = 0u; i < 75u; ++i) {
        vec2 bokeh = pentagonal_bokeh_dof_75[i];
#else
    #error "DOF_SAMPLES must be 30, 50, or 75"
#endif

        vec2 offset = bokeh * vec2(1.0, aspectRatio) * pixel_coc;

        float sample_depth = texture(depthtex0, corner_uv(uv + offset, 0.0)).x;

        vec2 coc = get_coc(
            screen_to_view_distance(sample_depth), focus_dist, focal_length, aperture
        );

        // Mip level matches the blur diameter in scene-content pixels
        // (the corner holds taau_render_scale of the full resolution)
        float mip_level = clamp(
            log2(max_of(coc) * 0.5 * view_res.y * taau_render_scale), 0.0, 4.0
        );

        vec2 sample_uv = uv + bokeh * vec2(1.0, aspectRatio) * coc;

        vec3 color = textureLod(
            colortex0, corner_uv(sample_uv, mip_level), mip_level
        ).rgb;

#ifdef DOF_CHROMATIC_DISPERSION
        vec2 chroma_offset = dispersion_dir * 4e-1 * coc * DOF_DISPERSION_SCALE;

        color.r = textureLod(
            colortex0, corner_uv(sample_uv + chroma_offset, mip_level), mip_level
        ).r;
        color.b = textureLod(
            colortex0, corner_uv(sample_uv - chroma_offset, mip_level), mip_level
        ).b;
#endif

        result += color;
        ++weight;
    }

    result *= rcp(float(weight));

    // Feather the focus transition instead of switching sharp/blur at a
    // single circle-of-confusion threshold
    float bokeh_blend = smoothstep(0.5, 1.5, coc_pixels);

    scene_color = mix(sharp_color, result, bokeh_blend);

#ifdef DOF_SHOW_FOCUS_PLANE
    float depth_diff  = abs(depth - get_focus_screen_depth());
    float focus_band  = 1.0 - smoothstep(0.0, 0.003, depth_diff);

    // Tint in-focus pixels with a subtle green overlay
    scene_color = mix(scene_color, scene_color * vec3(0.6, 1.4, 0.6), focus_band * 0.35);
#endif
}

#ifndef DOF
#error "This program should be disabled if Depth of Field is disabled"
#endif

#elif defined MOTION_BLUR_PASS

// Motion blur
uniform mat4 gbufferModelView;
uniform mat4 gbufferModelViewInverse;
uniform mat4 gbufferPreviousModelView;
uniform mat4 gbufferPreviousProjection;
uniform vec3 cameraPosition;
uniform vec3 previousCameraPosition;
uniform float frameTime;
uniform vec2 view_res;

#define TEMPORAL_REPROJECTION
#include "/lib/util/spaceConversion.glsl"

void main() {
    ivec2 texel = ivec2(gl_FragCoord.xy);
    ivec2 view_texel = ivec2(gl_FragCoord.xy * taau_render_scale);

    float depth = texelFetch(depthtex0, view_texel, 0).x;

    if (depth < hand_depth) {
        scene_color = texelFetch(colortex0, texel, 0).rgb;
        return;
    }

    vec2 velocity = uv - reproject(vec3(uv, depth)).xy;
    ;
    vec2 pos = uv;
    vec2 increment
        = (0.5 * MOTION_BLUR_INTENSITY / float(MOTION_BLUR_SAMPLES)) * velocity;

    vec3 color_sum = vec3(0.0);
    float weight_sum = 0.0;

    for (uint i = 0u; i < MOTION_BLUR_SAMPLES; ++i, pos += increment) {
        ivec2 tap = ivec2(pos * view_res);
        ivec2 view_tap = ivec2(pos * view_res * taau_render_scale);

        vec3 color = texelFetch(colortex0, tap, 0).rgb;
        float depth = texelFetch(depthtex0, view_tap, 0).x;
        float weight = (clamp01(pos) == pos && depth > hand_depth) ? 1.0 : 0.0;

        color_sum += color * weight;
        weight_sum += weight;
    }

    scene_color = color_sum * rcp(weight_sum);
}

#else
#error "lens2.fsh requires DOF_PASS or MOTION_BLUR_PASS"
#endif

#endif // INCLUDE_POST_LENS2
