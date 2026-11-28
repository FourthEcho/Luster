#version 400 compatibility
#define WORLD_NETHER
#define PROGRAM_DEFERRED1
#define fsh
/*
--------------------------------------------------------------------------------

  Luster Shader by FourthEcho

  program/deferred/clouds:
  No clouds in this dimension; clear the cloud buffers.

--------------------------------------------------------------------------------
*/

layout(location = 0) out vec4 clouds;
layout(location = 1) out vec2 clouds_data;

/* RENDERTARGETS: 9,10 */

in vec2 uv;

void main() {
    clouds = vec4(0.0, 0.0, 0.0, 1.0);
    clouds_data = vec2(0.0);
}
