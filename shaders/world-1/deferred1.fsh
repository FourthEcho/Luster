#version 400 compatibility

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

#define WORLD_NETHER
#define PROGRAM_DEFERRED1
#define fsh
layout(location = 0) out vec4 clouds;
layout(location = 1) out vec2 clouds_data;

/* RENDERTARGETS: 9,10 */

in vec2 uv;

void main() {
    clouds = vec4(0.0, 0.0, 0.0, 1.0);
    clouds_data = vec2(0.0);
}
