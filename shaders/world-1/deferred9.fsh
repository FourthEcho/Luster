#version 400 compatibility
/*
--------------------------------------------------------------------------------

  Luster Shader by FourthEcho

  world-1/deferred9:
  SSPT atrous filter (16 texel step)

--------------------------------------------------------------------------------
*/

#define WORLD_NETHER
#define PROGRAM_SSPT_FILTER_1
#define fsh
/* RENDERTARGETS: 23 */

#define svgf_size 16

#include "/program/deferred/filter.fsh"
