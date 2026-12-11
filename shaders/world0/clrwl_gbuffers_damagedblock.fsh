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

#define WORLD_OVERWORLD
#define PROGRAM_GBUFFERS_DAMAGEDBLOCK
#define COLORWHEEL
#define fsh
#ifdef USE_SEPARATE_ENTITY_DRAWS
#if MC_VERSION >= 260300
/* RENDERTARGETS: 0 */
#else
/* RENDERTARGETS: 3 */
#endif
#else
/* RENDERTARGETS: 3 */
#endif

#include "/program/gbuffer/overlay.fsh"
