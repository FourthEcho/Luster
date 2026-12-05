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

layout(local_size_x = 8, local_size_y = 8) in;
const ivec2 workGroups = ivec2(32, 32);

layout(rgba8) writeonly uniform image2D cloud_noise;
uniform sampler2D colortex0;
uniform int frameCounter;

void main() {
    if (frameCounter > 0) return;
    ivec2 p = ivec2(gl_GlobalInvocationID.xy);
    if (p.x >= 256 || p.y >= 256) return;
    imageStore(cloud_noise, p, texelFetch(colortex0, p, 0));
}
