#version 400 compatibility
#define WORLD_OVERWORLD
#define fsh
/*
--------------------------------------------------------------------------------

  Luster Shader by FourthEcho

  world/Overworld/composite25:
  Manually copies colortex6 alt to main to fix AO on Intel

--------------------------------------------------------------------------------
*/

#include "/lib/global.glsl"

layout(location = 0) out vec4 ao_history;

/* RENDERTARGETS: 6 */

uniform sampler2D colortex6;

void main() {
    ivec2 texel = ivec2(gl_FragCoord.xy);
    ao_history = texelFetch(colortex6, texel, 0);
}
