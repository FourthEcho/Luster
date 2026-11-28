/*
--------------------------------------------------------------------------------

  Luster Shader by FourthEcho

  program/post/flare/lens2:
  Add the accumulated lens flare to the scene before tone mapping.
  
--------------------------------------------------------------------------------
*/

#include "/lib/global.glsl"

layout(location = 0) out vec4 scene_color;

/* RENDERTARGETS: 29 */

in vec2 uv;

uniform sampler2D colortex5;
uniform sampler2D colortex28;

void main() {
    scene_color = texelFetch(colortex5, ivec2(gl_FragCoord.xy), 0);

#ifdef LENS_FLARE_TOGGLE
    scene_color.rgb += textureLod(colortex28, uv * 0.5, 0).rgb;
#endif
}
