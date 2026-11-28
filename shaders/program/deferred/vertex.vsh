/*
--------------------------------------------------------------------------------

  Luster Shader by FourthEcho

  program/deferred/vertex:
  Fullscreen vertex shader for the SSPT passes

--------------------------------------------------------------------------------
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
