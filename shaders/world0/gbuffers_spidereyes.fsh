#version 400 compatibility
#define WORLD_OVERWORLD
#define PROGRAM_GBUFFERS_SPIDEREYES
#define fsh

#include "/settings.glsl"

#if defined IS_IRIS && defined USE_SEPARATE_ENTITY_DRAWS
#include "/program/gbuffer/translucent.fsh"
#else
#include "/program/gbuffer/solid.fsh"
#endif
