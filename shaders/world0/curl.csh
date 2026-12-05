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

layout(local_size_x = 8, local_size_y = 8, local_size_z = 8) in;
const ivec3 workGroups = ivec3(8, 8, 8);

layout(rgb8) writeonly uniform image3D cloud_curl;
uniform sampler3D colortex0;
uniform int frameCounter;

void main() {
    if (frameCounter > 0) return;
    ivec3 p = ivec3(gl_GlobalInvocationID);
    if (any(greaterThanEqual(p, ivec3(64)))) return;
    imageStore(cloud_curl, p, vec4(texelFetch(colortex0, p, 0).rgb, 1.0));
}
