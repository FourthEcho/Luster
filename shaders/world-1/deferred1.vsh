#version 400 compatibility
#define WORLD_NETHER
#define PROGRAM_DEFERRED1
#define vsh
/*
--------------------------------------------------------------------------------

  Luster Shader by FourthEcho

  program/deferred/clouds:
  No clouds in this dimension.

--------------------------------------------------------------------------------
*/

out vec2 uv;

void main() {
    uv = gl_MultiTexCoord0.xy;
    gl_Position = vec4(gl_Vertex.xy * 2.0 - 1.0, 0.0, 1.0);
}
