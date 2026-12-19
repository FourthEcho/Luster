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

#include "/lib/global.glsl"
#include "/lib/util/math.glsl"
#include "/lib/light/emitter.glsl"

#ifdef DIRECTIONAL_LIGHTMAPS
#define INCLUDE_LIGHT_DIRECTIONAL_LIGHTMAPS

vec2 get_directional_lightmaps(
    vec2 light_levels,
    vec3 normal,
    vec2 blocklight_gradient,
    vec2 skylight_gradient,
    mat2x3 position_gradient
) {
    vec2 lightmap_mul = vec2(1.0);

    // Blocklight
    vec3 blocklight_dir = position_gradient * blocklight_gradient;
    float blocklight_dir_len_sq = length_squared(blocklight_dir);

    if (light_levels.x > 1e-3
        && length_squared(blocklight_gradient) > 1e-12
        && blocklight_dir_len_sq > 1e-12) {
        blocklight_dir *= inversesqrt(blocklight_dir_len_sq);

        float directional_blocklight = clamp01(
            dot(blocklight_dir, normal) + 0.8
        ) * DIRECTIONAL_LIGHTMAPS_INTENSITY
          + (1.0 - DIRECTIONAL_LIGHTMAPS_INTENSITY);

        lightmap_mul.x = directional_blocklight
            * inversesqrt(sqrt(light_levels.x) + eps);
    }

    // Skylight
    vec3 skylight_dir = position_gradient * skylight_gradient;
    float skylight_dir_len_sq = length_squared(skylight_dir);

    if (light_levels.y > 1e-3
        && length_squared(skylight_gradient) > 1e-12
        && skylight_dir_len_sq > 1e-12) {
        skylight_dir *= inversesqrt(skylight_dir_len_sq);

        float directional_skylight = clamp01(
            dot(skylight_dir, normal) + 0.8
        ) * DIRECTIONAL_LIGHTMAPS_INTENSITY
          + (1.0 - DIRECTIONAL_LIGHTMAPS_INTENSITY);

        lightmap_mul.y = directional_skylight
            * inversesqrt(sqrt(light_levels.y) + eps);
    }

    return lightmap_mul;
}
#endif

layout(
    location = 0
) out vec4 gbuffer_data_0; // albedo, block ID, flat normal, light levels
layout(
    location = 1
) out vec4 gbuffer_data_1; // detailed normal, specular map (optional)

/* RENDERTARGETS: 1 */

#ifdef NORMAL_MAPPING
/* RENDERTARGETS: 1,2 */
#endif

#if defined SPECULAR_MAPPING || defined SPECULAR_MAP_REQUIRED \
    || (defined POM && defined POM_SHADOW)
/* RENDERTARGETS: 1,2 */
#endif

// POM only moves the traced surface farther from the camera; depth_greater
// accurately describes the conservative depth range for this fragment shader.
#if defined PROGRAM_GBUFFERS_TERRAIN && defined POM && defined POM_DEPTH_WRITE
layout (depth_greater) out float gl_FragDepth;
#endif

in vec2 uv;
in vec3 scene_pos;
in vec4 tint;

flat in uint material_mask;
flat in mat3 tbn;

#if defined POM
in vec2 atlas_tile_coord;
in vec3 tangent_pos;
flat in vec2 atlas_tile_offset;
flat in vec2 atlas_tile_scale;
#endif

#ifdef COLORWHEEL
vec2 light_levels;
float vanilla_ao;
#else
in vec2 light_levels;
#if defined PROGRAM_GBUFFERS_TERRAIN
in float vanilla_ao;
#endif
#endif

#if defined PROGRAM_GBUFFERS_ENTITIES || defined PROGRAM_GBUFFERS_HAND
in vec2 uv_local;
#endif


// ------------
//   Uniforms
// ------------

uniform sampler2D noisetex;

uniform sampler2D gtexture;

#if defined NORMAL_MAPPING || defined POM
uniform sampler2D normals;
#endif

#if defined SPECULAR_MAPPING || defined SPECULAR_MAP_REQUIRED
uniform sampler2D specular;
#endif

uniform mat4 gbufferModelView;
uniform mat4 gbufferModelViewInverse;
uniform mat4 gbufferProjection;
uniform mat4 gbufferProjectionInverse;

uniform vec3 cameraPosition;

uniform float near;
uniform float far;

uniform int frameCounter;
uniform float frameTimeCounter;

uniform vec2 view_res;
uniform vec2 view_pixel_size;
uniform vec2 taa_offset;

uniform vec3 light_dir;

uniform float alphaTestRef = 0.1;

#if defined PROGRAM_GBUFFERS_ENTITIES
uniform int entityId;
uniform vec4 entityColor;
#endif

#if defined PROGRAM_GBUFFERS_PARTICLES
#define NO_NORMAL
#endif

#if defined PROGRAM_GBUFFERS_TERRAIN && defined POM
#if !defined INCLUDE_MISC_PARALLAX
#define INCLUDE_MISC_PARALLAX

vec2 get_uv_from_local_coord(vec2 local_coord) {
    return atlas_tile_offset + atlas_tile_scale * fract(local_coord);
}

vec2 get_local_coord_from_uv(vec2 uv) {
    return (uv - atlas_tile_offset) * rcp(atlas_tile_scale);
}

float get_height_value(vec2 local_coord, mat2 uv_gradient) {
    vec2 uv = get_uv_from_local_coord(local_coord);
    return textureGrad(normals, uv, uv_gradient[0], uv_gradient[1]).w;
}

float get_depth_value(vec2 local_coord, mat2 uv_gradient) {
    return 1.0 - get_height_value(local_coord, uv_gradient);
}

vec2 get_parallax_uv(
    vec3 tangent_dir,
    mat2 uv_gradient,
    float parallax_fade,
    float dither,
    out vec3 previous_ray_pos,
    out float pom_depth,
    out float step_depth
) {
    const float depth_step = rcp(float(POM_SAMPLES));

    // Perform one POM step at the original position, fixes POM tiling
    // Thanks to Null for teaching me this
    float depth_value = get_depth_value(atlas_tile_coord, uv_gradient);
    if (depth_value < rcp(255.0)) {
        previous_ray_pos = vec3(atlas_tile_coord, 0.0);
        pom_depth = 0.0;
        step_depth = 0.0;
        return uv;
    }

    vec3 ray_step = vec3(
                        tangent_dir.xy * rcp(-tangent_dir.z) * POM_DEPTH
                            * (1.0 - parallax_fade),
                        1.0
                    )
        * depth_step;
    vec3 pos = vec3(atlas_tile_coord + ray_step.xy * dither, depth_step);
    previous_ray_pos = vec3(atlas_tile_coord, 0.0);

    float prev_depth_value = depth_value;
    for (int i = 0; i < POM_SAMPLES; ++i) {
        prev_depth_value = depth_value;
        depth_value = get_depth_value(pos.xy, uv_gradient);
        if (depth_value < pos.z + rcp(255.0) || i == POM_SAMPLES - 1) {
            break;
        }
        previous_ray_pos = pos;
        pos += ray_step;
    }

    float prev_trace_depth = pos.z - depth_step;
    float t = (prev_depth_value - prev_trace_depth)
        / max(
            prev_depth_value - depth_value + pos.z - prev_trace_depth,
            eps
        );
    float trace_depth = prev_trace_depth + clamp01(t) * depth_step;

    pom_depth = trace_depth;

    // Depth of the step edge crossed by the last trace sample, if any
    step_depth = max0(trace_depth - depth_value);

    return get_uv_from_local_coord(pos.xy);
}

// Calculates an axis-aligned normal from the height field, fixes the shading
// of steep slopes created by POM. Recommended for lower resolution resource
// packs
vec3 get_slope_normal(
    vec3 tangent_dir,
    vec2 local_coord,
    mat2 uv_gradient,
    float height
) {
    vec2 tile_tex_size = atlas_tile_scale * vec2(textureSize(normals, 0));
    vec2 texel_size = rcp(tile_tex_size);

    // Snap to the texel grid and step towards the viewer to find slopes too
    // steep to be represented by the normal map
    vec2 coord_snapped = floor(local_coord * tile_tex_size) * texel_size;
    vec2 coord_offset = local_coord - coord_snapped - 0.5 * texel_size;
    vec2 step_sign = sign(tangent_dir.xy);

    vec2 coord_x = coord_snapped + vec2(texel_size.x * step_sign.x, 0.0);
    float height_x = get_height_value(coord_x, uv_gradient);
    bool has_x = height > height_x && sign(coord_offset.x) == step_sign.x;

    vec2 coord_y = coord_snapped + vec2(0.0, texel_size.y * step_sign.y);
    float height_y = get_height_value(coord_y, uv_gradient);
    bool has_y = height > height_y && sign(coord_offset.y) == step_sign.y;

    if (abs(coord_offset.x) < abs(coord_offset.y)) {
        if (has_y) return vec3(0.0, step_sign.y, 0.0);
        if (has_x) return vec3(step_sign.x, 0.0, 0.0);
    } else {
        if (has_x) return vec3(step_sign.x, 0.0, 0.0);
        if (has_y) return vec3(0.0, step_sign.y, 0.0);
    }

    float s = step(abs(tangent_dir.y), abs(tangent_dir.x));
    return vec3(vec2(1.0 - s, s) * step_sign, 0.0);
}

float linearize_perspective_depth(float depth, mat4 projection_mat) {
    return projection_mat[3].z / (projection_mat[2].z + depth * 2.0 - 1.0);
}

float delinearize_perspective_depth(float depth, mat4 projection_mat) {
    return (-projection_mat[2].z * depth + projection_mat[3].z) * 0.5 / depth + 0.5;
}

bool get_parallax_shadow(
    vec3 pos,
    mat2 uv_gradient,
    float view_distance,
    float dither
) {
    float parallax_fade
        = linear_step(0.75 * POM_DISTANCE, POM_DISTANCE, view_distance);

    vec3 tangent_dir = light_dir * tbn;
    vec3 ray_step = vec3(
                        tangent_dir.xy * rcp(tangent_dir.z) * POM_DEPTH
                            * (1.0 - parallax_fade),
                        -1.0
                    )
        * pos.z * rcp(float(POM_SHADOW_SAMPLES));

    pos.xy += ray_step.xy * dither;

    float max_height = get_depth_value(pos.xy, uv_gradient);
    for (int i = 0; i < POM_SHADOW_SAMPLES; ++i) {
        pos += ray_step;
        float offset_height = get_depth_value(pos.xy, uv_gradient);
        float diff = pos.z - offset_height;
        if (diff > 0.0 && max_height - offset_height > eps) {
            return true;
        }
    }

    return false;
}

#endif // INCLUDE_MISC_PARALLAX

#endif


#if !defined INCLUDE_MISC_MATERIAL_FIX
#define INCLUDE_MISC_MATERIAL_FIX

// Change the material mask of some handheld/dropped items to help the hardcoded
// emission

#if defined PROGRAM_GBUFFERS_ENTITIES || defined PROGRAM_GBUFFERS_HAND
uint fix_material_mask() {
#if defined PROGRAM_GBUFFERS_ENTITIES
    if (entityId != 10100) {
        return material_mask;
    }
    bool is_top_face = tbn[2].y > 0.5;
#else
    bool is_top_face = (mat3(gbufferModelView) * tbn[2]).y > 0.5;
#endif

    // Warped stems
    if (19 <= material_mask && material_mask < 22) {
        bool is_lit = !is_top_face
            || any(
                lessThan(vec4(uv_local, 1.0 - uv_local), vec4(rcp(16.0) - 1e-3))
            );
        return is_lit ? 22u : 0u;
    }

    // Crimson stems
    if (23 <= material_mask && material_mask < 26) {
        bool is_lit = !is_top_face
            || any(
                lessThan(vec4(uv_local, 1.0 - uv_local), vec4(rcp(16.0) - 1e-3))
            );
        return is_lit ? 26u : 0u;
    }

    return material_mask;
}
#endif

#endif // INCLUDE_MISC_MATERIAL_FIX

#include "/lib/util/dither.glsl"
#include "/lib/util/encode.glsl"
#include "/lib/util/math.glsl"
#include "/lib/offset/random.glsl"
#include "/lib/util/spaceConversion.glsl"

#if defined PROGRAM_GBUFFERS_TERRAIN && defined POM
#define read_tex(x) textureGrad(x, parallax_uv, uv_gradient[0], uv_gradient[1])
#else
#define read_tex(x) texture(x, uv, lod_bias)
#endif

#if TEXTURE_FORMAT == TEXTURE_FORMAT_LAB
void decode_normal_map(vec3 normal_map, out vec3 normal, out float ao) {
    normal.xy = normal_map.xy * 2.0 - 1.0;
    normal.z = sqrt(clamp01(1.0 - dot(normal.xy, normal.xy)));
    ao = normal_map.z;
}
#elif TEXTURE_FORMAT == TEXTURE_FORMAT_OLD
void decode_normal_map(vec3 normal_map, out vec3 normal, out float ao) {
    normal = normal_map * 2.0 - 1.0;
    ao = length(normal);
    normal = ao > eps ? normal * rcp(ao) : vec3(0.0, 0.0, 1.0);
}
#endif

#if defined PROGRAM_GBUFFERS_BLOCK
vec3 draw_end_portal() {
    const int layer_count = 8; // Number of layers
    const float depth_scale = 0.33; // Apparent distance between layers
    const float depth_fade = 0.5; // How quickly the layers fade to black
    const float threshold = 0.99; // Threshold for the "stars". Lower values
                                  // mean more stars appear
    const float twinkle_speed = 0.4; // How fast the stars appear to twinkle
    const float twinkle_amount = 0.04; // How many twinkling stars appear
    const vec3 color0 = pow(vec3(0.80, 0.90, 0.99), vec3(2.2));
    const vec3 color1 = pow(vec3(0.75, 0.40, 0.93), vec3(2.2));
    const vec3 color2 = pow(vec3(0.20, 0.70, 0.90), vec3(2.2));

    vec3 screen_pos = vec3(
        gl_FragCoord.xy * view_pixel_size * rcp(taau_render_scale),
        gl_FragCoord.z
    );
    vec3 view_pos = screen_to_view_space(screen_pos, true);
    vec3 scene_pos = view_to_scene_space(view_pos);

    vec3 world_pos = scene_pos + cameraPosition;
    vec3 world_dir = normalize(scene_pos - gbufferModelViewInverse[3].xyz);

    // Get tangent-space position/direction without tangent/bitangent

    vec2 tangent_pos, tangent_dir;
    if (abs(tbn[2].x) > 0.5) {
        tangent_pos = world_pos.yz;
        tangent_dir = world_dir.yz / abs(world_dir.x + eps);
    } else if (abs(tbn[2].y) > 0.5) {
        tangent_pos = world_pos.xz;
        tangent_dir = world_dir.xz / abs(world_dir.y + eps);
    } else {
        tangent_pos = world_pos.xy;
        tangent_dir = world_dir.xy / abs(world_dir.z + eps);
    }

    vec3 result = vec3(0.0);

    for (int i = 0; i < layer_count; ++i) {
        // Random layer offset
        vec2 layer_offset = r2(i) * 512.0;

        // Make layers drift over time
        float angle = i * golden_angle;
        vec2 drift
            = 0.033 * vec2(cos(angle), sin(angle)) * frameTimeCounter * r1(i);

        // Snap tangent_pos to a grid and calculate a seed for the RNG
        ivec2 grid_pos = ivec2((tangent_pos + drift) * 32.0 + layer_offset);
        uint seed = uint(80000 * grid_pos.y + grid_pos.x);

        // 4 random numbers for this grid cell
        vec4 random = rand_next_vec4(seed);

        // Twinkling animation
        float twinkle_offset = tau * random.w;
        random.x *= 1.0
            - twinkle_amount
                * cos(frameTimeCounter * twinkle_speed + twinkle_offset);

        // Stomp all values below threshold to zero
        float intensity = pow8(linear_step(threshold, 1.0, random.x));

        // Blend between the 3 colors
        vec3 color = mix(color0, color1, random.y);
        color = mix(color, color2, random.z);

        // Fade away with depth
        float fade = exp2(-depth_fade * float(i));

        result += color * intensity * exp2(-3.0 * (1.0 - fade) * (1.0 - color))
            * fade;

        // Step along the view ray
        tangent_pos
            += tangent_dir * depth_scale * gbufferProjection[1][1] * rcp(1.37);

        if (random.x > threshold) {
            break;
        }
    }

    result *= 0.8;
    result = sqrt(result);
    result *= sqrt(result);

    return result;
}
#endif

const float lod_bias = log2(taau_render_scale);

void main() {
#if defined DIRECTIONAL_LIGHTMAPS && defined NORMAL_MAPPING \
    && !defined NO_NORMAL && !defined COLORWHEEL
    // Capture screen-space derivatives before any non-uniform control flow.
    vec2 directional_blocklight_gradient = vec2(
        dFdx(light_levels.x), dFdy(light_levels.x)
    );
    vec2 directional_skylight_gradient = vec2(
        dFdx(light_levels.y), dFdy(light_levels.y)
    );
    mat2x3 directional_position_gradient = mat2x3(
        dFdx(scene_pos), dFdy(scene_pos)
    );
#endif

    vec2 coord = gl_FragCoord.xy * view_pixel_size * rcp(taau_render_scale);
    if (clamp01(coord) != coord) {
        discard;
        return;
    }

#if defined PROGRAM_GBUFFERS_TERRAIN && defined POM && defined POM_DEPTH_WRITE
    // Default depth, only overwritten when POM is applied
    gl_FragDepth = gl_FragCoord.z;
#endif

    bool parallax_shadow = false;
    float dither = interleaved_gradient_noise(gl_FragCoord.xy, frameCounter);

#if defined PROGRAM_GBUFFERS_TERRAIN && defined POM
    float view_distance = length(tangent_pos);

    bool has_pom
        = view_distance < POM_DISTANCE; // Only calculate POM for close terrain
    has_pom = has_pom
        && material_mask
            != MATERIAL_LAVA; // Do not calculate POM for water or lava

    vec3 tangent_dir = -normalize(tangent_pos);
    mat2 uv_gradient = mat2(dFdx(uv), dFdy(uv));

    vec2 parallax_uv;
    float parallax_fade
        = linear_step(0.75 * POM_DISTANCE, POM_DISTANCE, view_distance);
    float pom_depth = 0.0;
    float step_depth = 0.0;

    if (has_pom) {
        vec3 shadow_trace_pos;

        parallax_uv = get_parallax_uv(
            tangent_dir,
            uv_gradient,
            parallax_fade,
            dither,
            shadow_trace_pos,
            pom_depth,
            step_depth
        );
#ifdef POM_SHADOW
        if (dot(tbn[2], light_dir) >= eps) {
            parallax_shadow = get_parallax_shadow(
                shadow_trace_pos,
                uv_gradient,
                view_distance,
                dither
            );
        } else {
            parallax_shadow = false;
        }
#endif
    } else {
        parallax_uv = uv;
        parallax_shadow = false;
    }
#endif

#if defined PROGRAM_GBUFFERS_TERRAIN && defined POM && defined POM_DEPTH_WRITE
    if (has_pom && pom_depth > 0.0) {
        // Move the fragment to the surface height traced by POM using Kappa's
        // perspective depth linearization so it is occluded by geometry in front
        float f = max(tangent_dir.z, 0.00001);
        float pom_dist = pom_depth * rcp(f);
        float depth = linearize_perspective_depth(gl_FragCoord.z, gbufferProjection);
        gl_FragDepth = delinearize_perspective_depth(
            depth + pom_dist * POM_DEPTH * (1.0 - parallax_fade),
            gbufferProjection
        );
    }
#endif

    //--//

    vec4 base_color;
#if defined COLORWHEEL
    base_color = read_tex(gtexture);
    vec4 overlayColor;

    clrwl_computeFragment(
        base_color,
        base_color,
        light_levels,
        vanilla_ao,
        overlayColor
    );
    light_levels = clamp((light_levels - 1.0 / 32.0) * 32.0 / 30.0, 0.0, 1.0);
#else
    base_color = read_tex(gtexture) * tint;

#if defined IRIS_INLINE_GLINT
    if (mc_hasGlint()) {
        base_color.rgb += sqr(mc_sampleGlint());
    }
#endif
#endif

#ifdef NORMAL_MAPPING
    vec3 normal_map = read_tex(normals).xyz;
#endif
#if defined SPECULAR_MAPPING || defined SPECULAR_MAP_REQUIRED
    vec4 specular_map = read_tex(specular);
#endif
#if defined PROGRAM_GBUFFERS_ENTITIES
    if (material_mask == MATERIAL_LIGHTNING_BOLT) {
        base_color = vec4(1.0);
    }
    if (base_color.a < alphaTestRef && material_mask != MATERIAL_BOAT) {
        discard;
        return;
    } // Save transparent quad in boats, which masks out water
#elif !defined PROGRAM_GBUFFERS_TERRAIN_SOLID
    if (base_color.a < alphaTestRef) {
        discard;
        return;
    }
#endif

#if defined PROGRAM_GBUFFERS_TERRAIN && defined VANILLA_AO
#ifdef DSSAO_ENABLED
    // Keep vanilla AO active alongside shader AO, but weaken and lift it so
    // the two occlusion terms don't stack into near-black corners.
    const float vanilla_ao_strength = 0.9;
    const float vanilla_ao_lift = 0.5;
#else
    const float vanilla_ao_strength = 1.0;
    const float vanilla_ao_lift = 0.0;
#endif
    base_color.rgb *= lift(vanilla_ao, vanilla_ao_lift) * vanilla_ao_strength
        + (1.0 - vanilla_ao_strength);
#endif

#if defined PROGRAM_GBUFFERS_ENTITIES
    base_color.rgb = mix(base_color.rgb, entityColor.rgb, entityColor.a);
#endif

#if defined COLORWHEEL
    base_color.rgb = mix(base_color.rgb, overlayColor.rgb, overlayColor.a);
#endif

#if defined PROGRAM_GBUFFERS_BLOCK
    // parallax end portal
    if (material_mask == MATERIAL_END_PORTAL) {
        base_color.rgb = draw_end_portal();
    }
#endif

#if defined PROGRAM_GBUFFERS_BEACONBEAM
    // Discard the translucent edge part of the beam
    if (base_color.a < 0.5) {
        discard;
    }
#endif

    vec2 adjusted_light_levels = light_levels;

#if defined NORMAL_MAPPING
    vec3 normal;
    float material_ao;
    mat3 normal_tbn = tbn;
#ifdef VERTEX_ATTRIBUTE_FIX_ACTIVE
    normal_tbn = get_vertex_attribute_fix_tbn(
        scene_pos, uv, tbn[2], tbn, vec2(textureSize(normals, 0))
    );
#endif
    decode_normal_map(normal_map, normal, material_ao);

#if defined PROGRAM_GBUFFERS_TERRAIN && defined POM
#ifdef POM_SLOPE_NORMALS
    if (has_pom && step_depth >= 0.024) {
        normal = normal_tbn * get_slope_normal(
            tangent_dir,
            get_local_coord_from_uv(parallax_uv),
            uv_gradient,
            1.0 - pom_depth
        );
    } else {
        normal = normal_tbn * normal;
    }
#else
    normal = normal_tbn * normal;
#endif
#else
    normal = normal_tbn * normal;
#endif
    normal = dot(normal, normal) > 1e-12 ? normalize(normal) : tbn[2];

#ifdef TEXTURE_AO
    adjusted_light_levels *= mix(0.7, 1.0, material_ao);
#endif

#if defined DIRECTIONAL_LIGHTMAPS && !defined NO_NORMAL && !defined COLORWHEEL
    adjusted_light_levels *= get_directional_lightmaps(
        light_levels,
        normal,
        directional_blocklight_gradient,
        directional_skylight_gradient,
        directional_position_gradient
    );
#endif
#endif

#if defined NO_NORMAL
    // No normal vector => make one from screen-space partial derivatives
    vec3 particle_normal = normalize(cross(dFdx(scene_pos), dFdy(scene_pos)));
#define flat_normal particle_normal
#define detailed_normal particle_normal
#else
#define flat_normal tbn[2]
#define detailed_normal normal
#endif

#if defined PROGRAM_GBUFFERS_ENTITIES || defined PROGRAM_GBUFFERS_HAND
    uint new_material_mask = fix_material_mask();
#define material_mask new_material_mask
#endif

    gbuffer_data_0.x = pack_unorm_2x8(base_color.rg);
    gbuffer_data_0.y = pack_unorm_2x8(
        base_color.b,
        clamp01(float(material_mask) * rcp(255.0))
    );
    gbuffer_data_0.z = pack_unorm_2x8(encode_unit_vector(flat_normal));
    gbuffer_data_0.w
        = pack_unorm_2x8(dither_8bit(adjusted_light_levels, dither));

#ifdef NORMAL_MAPPING
    gbuffer_data_1.xy = encode_unit_vector(detailed_normal);
#endif

#if defined SPECULAR_MAPPING || defined SPECULAR_MAP_REQUIRED
#if defined POM && defined POM_SHADOW
    // Reserve the upper half of alpha for the POM shadow bit while retaining
    // the emissive channel at half precision in emission-only mode.
    specular_map.a *= step(specular_map.a, 0.999);
    specular_map.a
        = clamp01(specular_map.a * 0.5 + 0.5 * float(parallax_shadow));
#endif

    gbuffer_data_1.z = pack_unorm_2x8(specular_map.xy);
    gbuffer_data_1.w = pack_unorm_2x8(specular_map.zw);
#else
#if defined POM && defined POM_SHADOW
    gbuffer_data_1.z = float(parallax_shadow);
#endif
#endif

#if defined PROGRAM_GBUFFERS_PARTICLES
    // Kill the little rain splash particles
    if (base_color.r < 0.29 && base_color.g < 0.45 && base_color.b > 0.75) {
        discard;
    }
#endif
}
