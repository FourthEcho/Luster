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
