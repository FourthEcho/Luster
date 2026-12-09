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

#if !defined INCLUDE_VERTEX_UTILITY
#define INCLUDE_VERTEX_UTILITY

uint get_material_mask() {
#if defined PROGRAM_GBUFFERS_TERRAIN || defined PROGRAM_GBUFFERS_WATER
    // Terrain
    return uint(max0(mc_Entity.x - 10000.0));
#elif defined PROGRAM_GBUFFERS_ENTITIES \
    || defined PROGRAM_GBUFFERS_ENTITIES_TRANSLUCENT
    // Entities
    uint id = uint(max(entityId - 10000, 0));
#ifdef IS_IRIS
    uint item_id = uint(max(currentRenderedItemId - 10000, 0));
    id = id == 100 ? item_id : id;
#endif
    return id;
#elif defined PROGRAM_GBUFFERS_BLOCK \
    || defined PROGRAM_GBUFFERS_BLOCK_TRANSLUCENT
    // Block entities
    return uint(max(blockEntityId - 10000, 0));
#elif (defined PROGRAM_GBUFFERS_HAND || defined PROGRAM_GBUFFERS_HAND_WATER) \
    && defined IS_IRIS
    return uint(max(currentRenderedItemId - 10000, 0));
#elif defined PROGRAM_GBUFFERS_BEACONBEAM || defined PROGRAM_GBUFFERS_SPIDEREYES
    // Glowing stuff
    light_levels.x = 1.0;
    return 32u; // full emissive
#else
    // Other
    return 0u;
#endif
}

mat3 get_tbn_matrix() {
    mat3 tbn;
    vec3 normal_view = gl_NormalMatrix * gl_Normal;
    tbn[2] = dot(normal_view, normal_view) > 1e-12
        ? mat3(gbufferModelViewInverse) * normalize(normal_view)
        : vec3(0.0, 1.0, 0.0);

    vec3 tangent_view = gl_NormalMatrix * at_tangent.xyz;
    tbn[0] = dot(tangent_view, tangent_view) > 1e-12
        ? mat3(gbufferModelViewInverse) * normalize(tangent_view)
        : stable_tangent(tbn[2]);

    vec3 bitangent = cross(tbn[0], tbn[2]);
    tbn[1] = dot(bitangent, bitangent) > 1e-12
        ? normalize(bitangent) * (at_tangent.w < 0.0 ? -1.0 : 1.0)
        : cross(stable_tangent(tbn[2]), tbn[2]);
    return tbn;
}

#endif // INCLUDE_VERTEX_UTILITY
