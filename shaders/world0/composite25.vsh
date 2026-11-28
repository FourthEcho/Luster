#version 400 compatibility
#define WORLD_OVERWORLD
#define vsh
/*
--------------------------------------------------------------------------------

  Luster Shader by FourthEcho

  world/Overworld/composite25:
  Manually copies colortex6 alt to main to fix AO on Intel

--------------------------------------------------------------------------------
*/

#include "/lib/global.glsl"

void main() { gl_Position = vec4(gl_Vertex.xy * 2.0 - 1.0, 0.0, 1.0); }
