#version 400 compatibility
/*
--------------------------------------------------------------------------------

  Luster Shader by FourthEcho

  world0/deferred8:
  SSPT atrous filter (32 texel step)

--------------------------------------------------------------------------------
*/

#define WORLD_OVERWORLD
#define PROGRAM_SSPT_FILTER_0
#define fsh
/* RENDERTARGETS: 23 */

#define svgf_size 32

#include "/program/deferred/filter.fsh"
