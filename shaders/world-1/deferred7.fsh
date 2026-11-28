#version 400 compatibility
/*
--------------------------------------------------------------------------------

  Luster Shader by FourthEcho

  world-1/deferred7:
  SSPT temporal accumulation

--------------------------------------------------------------------------------
*/

#define WORLD_NETHER
#define PROGRAM_SSPT_ACCUMULATION
#define fsh
/* RENDERTARGETS: 23,24,25 */

#include "/program/deferred/accumulate.fsh"
