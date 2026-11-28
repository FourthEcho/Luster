#version 400 compatibility
/*
--------------------------------------------------------------------------------

  Luster Shader by FourthEcho

  world0/deferred7:
  SSPT temporal accumulation

--------------------------------------------------------------------------------
*/

#define WORLD_OVERWORLD
#define PROGRAM_SSPT_ACCUMULATION
#define fsh
/* RENDERTARGETS: 23,24,25 */

#include "/program/deferred/accumulate.fsh"
