#version 400 compatibility
/*
--------------------------------------------------------------------------------

  Luster Shader by FourthEcho

  world-1/deferred8:
  SSPT atrous filter (32 texel step)

--------------------------------------------------------------------------------
*/

#define WORLD_NETHER
#define PROGRAM_SSPT_FILTER_0
#define fsh
/* RENDERTARGETS: 23 */

#define svgf_size 32

#include "/program/deferred/filter.fsh"
