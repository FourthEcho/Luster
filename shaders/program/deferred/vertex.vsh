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

out vec2 uv;

void main() {
    uv = gl_MultiTexCoord0.xy;

#if defined PROGRAM_SSPT_COMPOSITE
    // Composites the filtered result into the TAAU-scaled scene region
    vec2 vertex_pos = gl_Vertex.xy * taau_render_scale;
#else
    vec2 vertex_pos = gl_Vertex.xy;
#endif

    gl_Position = vec4(vertex_pos * 2.0 - 1.0, 0.0, 1.0);
}
