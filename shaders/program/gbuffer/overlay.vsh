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

uniform vec2 taa_offset;

// Shared simple gbuffer vertex stage. The mode macro is set by each wrapper,
// following the same pattern as program/gbuffer/solid.vsh.
#if defined(PROGRAM_GBUFFERS_BASIC) || defined(PROGRAM_GBUFFERS_LINE)
flat out vec2 light_levels;
flat out vec4 tint;
in vec4 vaColor;

#ifdef PROGRAM_GBUFFERS_LINE
// gbuffers_line seems to break in Iris 1.6 when the compatibility profile is
// used, so we must use the core spec
in vec3 vaPosition;
in vec3 vaNormal;
in ivec2 vaUV2;

uniform mat4 projectionMatrix;
uniform mat4 modelViewMatrix;

#if BOX_LINE_WIDTH != 2
uniform int renderStage;
#endif
#endif

uniform vec2 view_res;
uniform vec2 view_pixel_size;

void basic_main() {
#if defined PROGRAM_GBUFFERS_LINE
    light_levels = clamp01(vec2(vaUV2) * rcp(240.0));

    // Taken from Minecraft 1.17's rendertype_lines.vsh

    const float view_shrink = 1.0 - (1.0 / 256.0);
    const mat4 view_scale = mat4(
        view_shrink,
        0.0,
        0.0,
        0.0,
        0.0,
        view_shrink,
        0.0,
        0.0,
        0.0,
        0.0,
        view_shrink,
        0.0,
        0.0,
        0.0,
        0.0,
        1.0
    );

    vec4 line_pos_start = vec4(vaPosition, 1.0);
    line_pos_start
        = projectionMatrix * view_scale * modelViewMatrix * line_pos_start;
    vec4 line_pos_end = vec4(vaPosition + vaNormal, 1.0);
    line_pos_end
        = projectionMatrix * view_scale * modelViewMatrix * line_pos_end;

    vec3 ndc1 = line_pos_start.xyz / line_pos_start.w;
    vec3 ndc2 = line_pos_end.xyz / line_pos_end.w;

    vec2 line_screen_dir = normalize((ndc2.xy - ndc1.xy) * view_res);

    vec2 line_offset =
#if BOX_LINE_WIDTH != 2
        vec2(-line_screen_dir.y, line_screen_dir.x) * view_pixel_size
        * ((renderStage == MC_RENDER_STAGE_OUTLINE) ? float(BOX_LINE_WIDTH)
                                                    : 2.0);
#else
        vec2(-line_screen_dir.y, line_screen_dir.x) * view_pixel_size * 2.0;
#endif

    if (line_offset.x < 0.0) {
        line_offset *= -1.0;
    }

    vec4 clip_pos = (gl_VertexID & 1) == 0
        ? vec4(
              (ndc1 + vec3(line_offset, 0.0)) * line_pos_start.w,
              line_pos_start.w
          )
        : vec4(
              (ndc1 - vec3(line_offset, 0.0)) * line_pos_start.w,
              line_pos_start.w
          );
#else
    light_levels = clamp01(gl_MultiTexCoord1.xy * rcp(240.0));
    vec3 view_pos = transform(gl_ModelViewMatrix, gl_Vertex.xyz);
    vec4 clip_pos = project(gl_ProjectionMatrix, view_pos);
#endif


    tint = vaColor;
    #ifdef TAA
    clip_pos.xy = clip_pos.xy * taau_render_scale
        + clip_pos.w * (taau_render_scale - 1.0);
#ifdef TAAU
    clip_pos.xy += taa_offset * clip_pos.w;
#else
    clip_pos.xy += taa_offset * clip_pos.w * 0.66;
#endif
#endif

    gl_Position = clip_pos;
}
#elif defined(PROGRAM_GBUFFERS_ARMOR_GLINT)
out vec2 uv;

uniform sampler2D noisetex;

uniform mat4 gbufferModelView;
uniform mat4 gbufferModelViewInverse;
uniform mat4 gbufferProjection;
uniform mat4 gbufferProjectionInverse;

uniform vec3 cameraPosition;

uniform float near;
uniform float far;

uniform ivec2 atlasSize;

uniform float frameTimeCounter;
uniform float rainStrength;

uniform vec3 light_dir;

#include "/lib/util/spaceConversion.glsl"
#include "/lib/vertex/displacement.glsl"

void glint_main() {
    uv = mat2(gl_TextureMatrix[0]) * gl_MultiTexCoord0.xy
        + gl_TextureMatrix[0][3].xy;

    vec3 pos = transform(gl_ModelViewMatrix, gl_Vertex.xyz);
    pos = view_to_scene_space(pos);
    pos = pos + cameraPosition;
    pos = animate_vertex(pos, false, 1.0, 0);
    pos = pos - cameraPosition;

    vec3 view_pos = scene_to_view_space(pos);
    vec4 clip_pos = project(gl_ProjectionMatrix, view_pos);


    #ifdef TAA
    clip_pos.xy = clip_pos.xy * taau_render_scale
        + clip_pos.w * (taau_render_scale - 1.0);
#ifdef TAAU
    clip_pos.xy += taa_offset * clip_pos.w;
#else
    clip_pos.xy += taa_offset * clip_pos.w * 0.66;
#endif
#endif

    gl_Position = clip_pos;
}
#elif defined(PROGRAM_GBUFFERS_DAMAGEDBLOCK)
out vec2 uv;

uniform vec2 view_pixel_size;

void damaged_main() {
    uv = mat2(gl_TextureMatrix[0]) * gl_MultiTexCoord0.xy
        + gl_TextureMatrix[0][3].xy;

    vec3 view_pos = transform(gl_ModelViewMatrix, gl_Vertex.xyz);
    vec4 clip_pos = project(gl_ProjectionMatrix, view_pos);


    #ifdef TAA
    clip_pos.xy = clip_pos.xy * taau_render_scale
        + clip_pos.w * (taau_render_scale - 1.0);
#ifdef TAAU
    clip_pos.xy += taa_offset * clip_pos.w;
#else
    clip_pos.xy += taa_offset * clip_pos.w * 0.66;
#endif
#endif

    gl_Position = clip_pos;
}
#else
#error "overlay.vsh requires a gbuffer mode macro"
#endif

void main() {
#if defined(PROGRAM_GBUFFERS_BASIC) || defined(PROGRAM_GBUFFERS_LINE)
    basic_main();
#elif defined(PROGRAM_GBUFFERS_ARMOR_GLINT)
    glint_main();
#elif defined(PROGRAM_GBUFFERS_DAMAGEDBLOCK)
    damaged_main();
#endif
}
