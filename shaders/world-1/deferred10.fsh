#version 400 compatibility
/*
--------------------------------------------------------------------------------

  Luster Shader by FourthEcho

  world-1/deferred10:
  SSPT atrous filter and scene composite

--------------------------------------------------------------------------------
*/

#define WORLD_NETHER
#define PROGRAM_SSPT_COMPOSITE
#define fsh
/* RENDERTARGETS: 0 */

#define svgf_size 8

#include "/program/deferred/filter.fsh"
