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

const vec3 emitter_lambda  = vec3(660.0, 550.0, 440.0);
const vec3 emitter_lambda2 = emitter_lambda * emitter_lambda;
const vec3 emitter_lambda5 = emitter_lambda2 * emitter_lambda2 * emitter_lambda;
const vec3 emitter_a = emitter_lambda5
    / (2.0 * 6.63e-16 * 3.0e17 * 3.0e17);
const vec3 emitter_b = (6.63e-16 * 3.0e17)
    / (1.38e-5 * emitter_lambda);
const vec3 emitter_bb = emitter_a
    * (exp(emitter_b / BLOCKLIGHT_TEMPERATURE) - 1.0);
const vec3 emitter_chroma
    = (min(emitter_bb.r, min(emitter_bb.g, emitter_bb.b)) / emitter_bb)
        * BLOCKLIGHT_I;

const vec3 emitter_tint = emitter_chroma
    / max(dot(emitter_chroma, vec3(0.2126, 0.7152, 0.0722)), eps);

// Matches blocklight_scale (3*pi) / 15 for emitter table entries
const float emitter_table_scale = 9.42477796 * 2.0 * rcp(15.0);

const float euler = 2.718281828459045;

layout(location = 0) out vec4 sspt_result;      // radiance, lightmap gate
layout(location = 1) out vec4 filter_gbuffer;   // view normal, sqrt distance

/* RENDERTARGETS: 21,22 */

in vec2 uv;

// ------------
//   Uniforms
// ------------

uniform sampler2D noisetex;

uniform sampler2D colortex1;  // gbuffer 0
uniform sampler2D colortex6;  // ambient occlusion (ao, sss, bent normal)
uniform sampler2D colortex14; // ao history data (reversed depth, age)
uniform sampler2D colortex19; // emissive radiance
uniform sampler2D colortex30; // hardcoded per-block emitter colors
uniform sampler2D colortex27; // pre-albedo direct lighting

uniform sampler2D depthtex1;

uniform int isEyeInWater;

uniform int frameCounter;

uniform float near;
uniform float far;

uniform vec2 view_res;
uniform vec2 view_pixel_size;
uniform vec2 taa_offset;

uniform mat4 gbufferModelView;
uniform mat4 gbufferModelViewInverse;
uniform mat4 gbufferProjection;
uniform mat4 gbufferProjectionInverse;

// ------------
//   Includes
// ------------

#include "/lib/util/lodMod.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/spaceConversion.glsl"
#include "/lib/util/encode.glsl"
#include "/lib/util/color.glsl"

#include "/lib/brdf/hammon.glsl"

const float bounce_scale = 0.125;


// ------------
//   AO finishing
// ------------

// Depth-aware upscale of the temporally stabilized AO scalar
float fetch_finishing_ao(vec2 screen_uv, float lin_z, bool is_hand) {
    if (is_hand) {
        return 1.0;
    }

    vec2 ao_size = vec2(textureSize(colortex6, 0));
    vec2 ao_pos = screen_uv * ao_size - 0.5;
    ivec2 base = ivec2(floor(ao_pos));
    vec2 f = fract(ao_pos);
    ivec2 max_texel = ivec2(ao_size) - 1;

    vec4 ao_taps;
    ao_taps.x = texelFetch(colortex6, clamp(base, ivec2(0), max_texel), 0).x;
    ao_taps.y = texelFetch(colortex6, clamp(base + ivec2(1, 0), ivec2(0), max_texel), 0).x;
    ao_taps.z = texelFetch(colortex6, clamp(base + ivec2(0, 1), ivec2(0), max_texel), 0).x;
    ao_taps.w = texelFetch(colortex6, clamp(base + ivec2(1, 1), ivec2(0), max_texel), 0).x;

    vec4 ao_depths;
    ao_depths.x = texelFetch(colortex14, clamp(base, ivec2(0), max_texel), 0).x;
    ao_depths.y = texelFetch(colortex14, clamp(base + ivec2(1, 0), ivec2(0), max_texel), 0).x;
    ao_depths.z = texelFetch(colortex14, clamp(base + ivec2(0, 1), ivec2(0), max_texel), 0).x;
    ao_depths.w = texelFetch(colortex14, clamp(base + ivec2(1, 1), ivec2(0), max_texel), 0).x;

    vec4 tap_view_depth = vec4(
        screen_to_view_space_depth(combined_projection_matrix_inverse, 1.0 - ao_depths.x),
        screen_to_view_space_depth(combined_projection_matrix_inverse, 1.0 - ao_depths.y),
        screen_to_view_space_depth(combined_projection_matrix_inverse, 1.0 - ao_depths.z),
        screen_to_view_space_depth(combined_projection_matrix_inverse, 1.0 - ao_depths.w)
    );

    vec4 dist = abs(tap_view_depth - lin_z);

    vec4 w = exp2(-10.0 * dist);
    w.x *= (1.0 - f.x) * (1.0 - f.y);
    w.y *= f.x * (1.0 - f.y);
    w.z *= (1.0 - f.x) * f.y;
    w.w *= f.x * f.y;

    float w_sum = dot(w, vec4(1.0));

    if (w_sum <= 1e-6) {
        float best_dist = dist.x;
        float best_ao = ao_taps.x;
        if (dist.y < best_dist) { best_dist = dist.y; best_ao = ao_taps.y; }
        if (dist.z < best_dist) { best_dist = dist.z; best_ao = ao_taps.z; }
        if (dist.w < best_dist) { best_ao = ao_taps.w; }
        return clamp01(best_ao);
    }

    return clamp01(dot(ao_taps, w) / w_sum);
}

// ------------
//   Dither
// ------------

#define HASHSCALE3 vec3(0.1031, 0.1030, 0.0973)
vec2 hash22(vec2 p) {
    vec3 p3 = fract(vec3(p.xyx) * HASHSCALE3);
    p3 += dot(p3, p3.yzx + 19.19);
    return fract((p3.xx + p3.yz) * p3.zy);
}

// ------------
//   Cosine sampling
// ------------

// Lambertian BRDF sampling without a tangent frame
vec3 cosine_vector(vec3 vector, vec2 xy) {
    float phi = tau * xy.x;
    float r = sqrt(clamp01(xy.y));
    vec3 local_dir = vec3(
        r * cos(phi),
        r * sin(phi),
        sqrt(max0(1.0 - xy.y))
    );

    vec3 helper = abs(vector.z) < 0.999
        ? vec3(0.0, 0.0, 1.0)
        : vec3(0.0, 1.0, 0.0);
    vec3 tangent = normalize_safe(cross(helper, vector));
    vec3 bitangent = cross(vector, tangent);

    return normalize_safe(
        tangent * local_dir.x + bitangent * local_dir.y + vector * local_dir.z
    );
}

// ------------
//   Screen-space ray tracing
// ------------

ivec2 full_res_texel(vec2 coord, sampler2D sampler) {
    // Clamped so edge coordinates cannot fetch out of bounds
    return min(
        ivec2(coord * vec2(textureSize(sampler, 0)) * taau_render_scale),
        ivec2(textureSize(sampler, 0)) - 1
    );
}

ivec2 depth_texel(vec2 coord) {
    return min(
        ivec2(coord * view_res * taau_render_scale),
        ivec2(view_res * taau_render_scale) - 1
    );
}

// Relative-depth hit test; 1.1 marks a miss
vec3 ray_hit(vec3 screen_pos) {
    float depth_sample = texelFetch(
        combined_depth_tex,
        depth_texel(screen_pos.xy),
        0
    ).x;

    if (depth_sample >= screen_pos.z) {
        return vec3(1.1);
    }

    float hit_view_depth = screen_to_view_space_depth(
        combined_projection_matrix_inverse,
        depth_sample
    );
    float ray_view_depth = screen_to_view_space_depth(
        combined_projection_matrix_inverse,
        screen_pos.z
    );

    float dist = abs(hit_view_depth - ray_view_depth)
        / max(abs(ray_view_depth), 1e-6);

    return dist <= 0.1 ? vec3(screen_pos.xy, depth_sample) : vec3(1.1);
}

#ifdef sspt_full_range_rt
// Traces the full screen span; every pixel can be hit
vec3 screenspace_rt(vec3 position, vec3 direction, float noise) {
    const int max_steps = 16;

    float ray_length = ((position.z + direction.z * far * sqrt(3.0)) > -sqrt(3.0) * near)
        ? (-sqrt(3.0) * near - position.z) / direction.z
        : far * sqrt(3.0);

    vec3 screen_position = view_to_screen_space(combined_projection_matrix, position, true);
    vec3 end_position = position + direction * ray_length;
    vec3 end_screen_position = view_to_screen_space(combined_projection_matrix, end_position, true);

    vec3 screen_direction = normalize(end_screen_position - screen_position);
        screen_direction.xy = normalize(screen_direction.xy);

    vec3 max_length = (step(0.0, screen_direction) - screen_position) / screen_direction;
    float step_mult = min_of(max_length);
    vec3 screen_vector = screen_direction * step_mult / float(max_steps);

    vec3 screen_pos = screen_position
        + screen_direction * max_of(view_pixel_size * pi);

    if (clamp01(screen_pos.xy) == screen_pos.xy) {
        vec3 hit = ray_hit(screen_pos);
        if (hit.z < 1.0) return hit;
    }

        screen_pos += screen_vector * noise;

    for (int i = 0; i < max_steps; ++i) {
        if (clamp01(screen_pos.xy) != screen_pos.xy) break;

        vec3 hit = ray_hit(screen_pos);
        if (hit.z < 1.0) return hit;

        screen_pos += screen_vector;
    }

    return vec3(1.1);
}
#else
// Short range variant; bounded view-space steps rescaled so the ray ends
// on-screen
vec3 screenspace_rt(vec3 position, vec3 direction, float noise) {
    const int max_steps = 10;
    const float step_size = tau / float(max_steps);

    vec3 step_vector = direction * step_size;

    vec3 end_position = position + step_vector * float(max_steps);
    vec3 end_screen_position = view_to_screen_space(combined_projection_matrix, end_position, true);

    vec2 max_pos_xy = max(abs(end_screen_position.xy * 2.0 - 1.0), vec2(1.0));
    float step_mult = min_of(rcp(max_pos_xy));
        step_vector *= step_mult;

    // Closest texel iteration
    vec3 sample_pos = position;

        sample_pos += step_vector / 6.0;
    vec3 screen_pos = view_to_screen_space(combined_projection_matrix, sample_pos, true);

    if (clamp01(screen_pos.xy) == screen_pos.xy) {
        vec3 hit = ray_hit(screen_pos);
        if (hit.z < 1.0) return hit;
    }

        sample_pos += step_vector * noise;

    for (int i = 0; i < max_steps; ++i) {
        vec3 screen_pos = view_to_screen_space(combined_projection_matrix, sample_pos, true);
            sample_pos += step_vector;
        if (clamp01(screen_pos.xy) != screen_pos.xy) break;

        vec3 hit = ray_hit(screen_pos);
        if (hit.z < 1.0) return hit;
    }

    return vec3(1.1);
}
#endif

// ------------
//   Hit surface data
// ------------

void decode_gbuffer_0(
    vec4 gbuffer_data_0,
    out vec3 albedo,
    out vec3 normal_scene,
    out float material_id
) {
    mat4x2 data = mat4x2(
        unpack_unorm_2x8(gbuffer_data_0.x),
        unpack_unorm_2x8(gbuffer_data_0.y),
        unpack_unorm_2x8(gbuffer_data_0.z),
        unpack_unorm_2x8(gbuffer_data_0.w)
    );

    albedo = vec3(data[0], data[1].x);
    normal_scene = decode_unit_vector(data[2]);
    material_id = data[1].y * 255.0;
}

float emitter_scale_sspt(int index) {
    // Category weighting: bright whites, golden torch/lantern, soul, fire,
    // copper, then the extra block categories keep a moderate boost
    if (index == 0) return 3.0;                  // strong white
    if (index == 1) return 4.0;                  // medium white
    if (index == 2) return 8.0;                  // weak white
    if (index >= 3 && index <= 5) return 2.5;    // golden lanterns
    if (index == 6) return 3.0;                  // redstone
    if (index == 7) return 2.0;                  // lava / fire
    if (index == 11 || index == 12) return 1.6;  // soul / beacon
    if (index == 28) return 4.0;                 // copper
    return 2.0;                                  // remaining block categories
}

vec3 emitter_palette_sspt(int index) {
    if (index == 0) return vec3(12.0);                 // sea lantern, nether star
    if (index == 1) return vec3(6.0);                  // end rod
    if (index == 2) return vec3(1.0);                  // glow lichen
    if (index == 3) return vec3(14.0, 7.7, 3.8);       // strong golden
    if (index == 4) return vec3(8.0, 4.6, 2.4);        // lanterns
    if (index == 5) return vec3(6.0, 3.4, 1.8);        // weak golden
    if (index == 6) return vec3(5.0, 0.9, 0.5);        // redstone
    if (index == 7) return vec3(7.0, 2.7, 0.7);        // lava
    if (index == 11 || index == 12) return vec3(2.7, 4.4, 6.0); // soul, beacon
    if (index == 19) return vec3(6.9, 8.0, 3.5);       // verdant froglight
    if (index == 20) return vec3(6.0, 3.5, 8.0);       // pearlescent froglight
    if (index == 28) return vec3(3.3, 5.2, 3.9);       // copper
    return vec3(8.0, 4.6, 2.4);
}

// Patch-weighted emissive radiance: the mip level matches the travelled ray
// distance so an emitter's neighborhood average feeds the ray instead of a
// single point texel; keeps the contribution continuous in ray count
vec3 hit_emission(
    ivec2 hit_texel,
    float hit_distance,
    vec3 albedo,
    float material_id,
    out bool table_emitter
) {
    float mip = log2(clamp(hit_distance, 1.0, 16.0));

    vec3 emitter = textureLod(
        colortex19,
        (vec2(hit_texel) + 0.5) / vec2(textureSize(colortex19, 0)),
        mip
    ).rgb;

    float strength = max_of(emitter);

    // Exact per-block emitter colors live in rows 0..47 for material IDs
    // 32..79. Check the table FIRST: vanilla emitters often carry no texture
    // emission in colortex19, but still have a hardcoded block color.
    int table_index = int(round(material_id)) - 32;
    if (0 <= table_index && table_index < 48) {
        vec3 table_color = texelFetch(
            colortex30,
            ivec2(table_index, 0),
            0
        ).rgb;

        if (max_of(table_color) <= eps) {
            table_color = emitter_palette_sspt(table_index);
        }

        if (max_of(table_color) > eps) {
            table_emitter = true;
            return table_color * emitter_table_scale
                * emitter_scale_sspt(table_index);
        }
    }

    // No table entry: only textured emission can contribute
    if (strength <= eps) {
        table_emitter = false;
        return vec3(0.0);
    }

    // Albedo-driven fallback for emissive materials without a table entry
    vec3 albedo_dir = normalize_safe(albedo + vec3(eps));
    float albedo_luma
        = mix((albedo.r + albedo.g + albedo.b) / 3.0, max_of(albedo), 0.71)
            * 1.41421356;
    float chroma_mix = clamp(albedo_luma, 0.0, 1.0);

    table_emitter = false;
    vec3 albedo_emitter
        = mix(albedo_dir * albedo_dir, albedo_dir, sqrt(chroma_mix))
            * strength;

    // Keep the authored radiance when it is already brighter/more saturated
    return max(emitter, albedo_emitter);
}

vec3 traced_water_attenuation(vec3 view_pos, vec3 hit_view_pos) {
    if (isEyeInWater != 1) {
        return vec3(1.0);
    }

    vec3 absorption_coeff = vec3(
        WATER_ABSORPTION_R_UNDERWATER,
        WATER_ABSORPTION_G_UNDERWATER,
        WATER_ABSORPTION_B_UNDERWATER
    );

    return exp(-absorption_coeff * distance(hit_view_pos, view_pos));
}

// Diffuse path weight around the cosine estimate
float brdf_weight(vec3 normal, vec3 incoming, vec3 outgoing) {
    float NoL = dot(outgoing, normal);
    float NoV = clamp01(dot(incoming, normal));
    float LoV = dot(outgoing, incoming);
    float halfway_norm = inversesqrt(2.0 * LoV + 2.0);
    float NoH = (NoL + NoV) * halfway_norm;

    return hammon_path_weight(1.0, 0.0, NoL, NoV, NoH, LoV);
}

// ------------
//   Path tracing
// ------------

vec3 trace_indirect(
    vec3 view_pos,
    vec3 scene_normal,
    vec2 dither,
    bool hand,
    float contact_ao
) {
    vec3 view_normal = mat3(gbufferModelView) * scene_normal;

    vec3 table_emission = vec3(0.0);
    vec3 procedural_emission = vec3(0.0);
    vec3 bounce = vec3(0.0);

    // R2 sequence constants (plastic constant)
    const float a1 = 1.0 / 1.3247179572447460;
    const float a2 = a1 * a1;

    for (int i = 0; i < sspt_spp; ++i) {
        int frame_counter_new = frameCounter + i * 31;

        vec2 quasirandom_curr = 0.5 + fract(vec2(a1, a2) * float(frame_counter_new) + 0.5);
        vec2 noise_curr = hash22(gl_FragCoord.xy + float(frame_counter_new));

        vec3 contribution = vec3(1.0);
        vec3 ray_direction = normalize(view_pos);
        vec3 hit_normal = view_normal;
        vec3 hit_normal_scene = scene_normal;
        vec3 ray_origin = view_pos;

        for (int n = 0; n < sspt_bounces; ++n) {
            ++quasirandom_curr;
            noise_curr += hash22(
                vec2(gl_FragCoord.xy + vec2(cos(quasirandom_curr.x), sin(quasirandom_curr.y)))
            );

            vec2 vector_xy = fract(sqrt(2.0) * quasirandom_curr + noise_curr);

            vec3 old_direction = ray_direction;

                ray_direction = cosine_vector(hit_normal_scene, vector_xy);
                ray_direction = normalize(mat3(gbufferModelView) * ray_direction);

            if (dot(hit_normal, ray_direction) < 0.0) {
                ray_direction = -ray_direction;
            }

            vec3 hit_position = screenspace_rt(ray_origin, ray_direction, dither.y);

            float brdf = brdf_weight(hit_normal, -old_direction, ray_direction);
            vec3 pre_brdf_throughput = contribution;
                contribution *= brdf;

            vec3 hit_attenuation = vec3(1.0);

            if (hit_position.z < 1.0) {
                ivec2 hit_texel = depth_texel(hit_position.xy);

                vec4 hit_gbuffer = texelFetch(colortex1, hit_texel, 0);

                vec3 hit_albedo, hit_normal_scene;
                float hit_material_id;
                decode_gbuffer_0(
                    hit_gbuffer,
                    hit_albedo,
                    hit_normal_scene,
                    hit_material_id
                );

                hit_normal = mat3(gbufferModelView) * hit_normal_scene;

                vec3 hit_view_pos = screen_to_view_space(
                    combined_projection_matrix_inverse,
                    hit_position,
                    true
                );
                vec3 segment_origin = ray_origin;
                hit_attenuation = traced_water_attenuation(
                    segment_origin,
                    hit_view_pos
                );

                ray_origin = hit_view_pos;

                float hit_distance = distance(hit_view_pos, segment_origin);

                // Cubic emission distance falloff
                float emission_falloff = 1.0 - linear_step(
                    sspt_emission_distance * rcp_pi,
                    sspt_emission_distance,
                    hit_distance
                );
                    emission_falloff = cube(emission_falloff);

                // Table-driven emission is read directly from the color
                // buffer. Unknown emitters fall back to procedural gbuffer
                // color and keep the BRDF/throughput weighting.
                bool table_emitter;
                vec3 emitted = hit_emission(
                    hit_texel,
                    hit_distance,
                    hit_albedo,
                    hit_material_id,
                    table_emitter
                );

                vec3 emitted_path = emitted * emission_falloff
                    * hit_attenuation * pre_brdf_throughput;

                if (table_emitter) {
                    // Exact table color, no extra chroma shaping
                    table_emission += emitted_path;
                } else {
                    procedural_emission += emitted_path
                        * brdf * emitter_tint * euler * 4.0;
                }

                // Direct-light bounce from the pre-albedo lighting buffer;
                // BRDF weighted and finished with the AO scalar
                vec3 hit_direct = texelFetch(
                    colortex27,
                    full_res_texel(hit_position.xy, colortex27),
                    0
                ).rgb;

                bounce += hit_direct * hit_albedo
                    * contribution * contact_ao * hit_attenuation * bounce_scale;

                contribution *= hit_albedo;

                if (max_of(contribution) < eps) {
                    break;
                }
            } else {
                // Skylight is handled by the SH skylight pass
                break;
            }
        }
    }

    table_emission *= rcp(float(sspt_spp));
    procedural_emission *= rcp(float(sspt_spp));
    bounce *= rcp(float(sspt_spp));

    // Procedural colors may need chroma lifting; table colors stay exact
    float procedural_luma
        = dot(max0(procedural_emission), vec3(0.2125, 0.7154, 0.0721));
    procedural_emission = mix(
        vec3(procedural_luma),
        procedural_emission,
        1.8
    );

    vec3 emission = table_emission + procedural_emission;
    emission *= float(!hand);

    return emission + bounce;
}

// ------------
//   Main
// ------------

void main() {
    // This pass renders at the sspt buffer resolution; uv spans the screen
    ivec2 gbuffer_texel = full_res_texel(uv, colortex1);

    // Sky pixels stay zero; the filter gbuffer holds neutral data
    sspt_result = vec4(0.0);
    filter_gbuffer = vec4(0.5, 0.5, 0.5, 1.0);

    float depth = texelFetch(
        combined_depth_tex,
        full_res_texel(uv, combined_depth_tex),
        0
    ).x;

    if (depth >= 1.0) {
        return;
    }

    bool is_hand;
    float depth_mc = depth;
    fix_hand_depth(depth_mc, is_hand);

    vec3 view_pos = screen_to_view_space(
        combined_projection_matrix_inverse,
        vec3(uv, depth_mc),
        true
    );

    // Gbuffer unpack; the flat normal drives the ray lobe so foliage
    // normal maps cannot steer rays into geometry
    vec4 gbuffer_data_0 = texelFetch(colortex1, gbuffer_texel, 0);

    vec3 flat_normal_scene;
    vec3 unused_albedo;
    float unused_material_id;
    decode_gbuffer_0(
        gbuffer_data_0,
        unused_albedo,
        flat_normal_scene,
        unused_material_id
    );

    vec3 view_normal = mat3(gbufferModelView) * flat_normal_scene;

    // Filter side data: view-space normal and compressed view distance
    filter_gbuffer = vec4(
        view_normal * 0.5 + 0.5,
        sqrt(clamp01(-view_pos.z / far))
    );

    // Blue noise dithers for the ray march
    vec2 dither = vec2(
        texelFetch(noisetex, ivec2(gl_FragCoord.xy) & 511, 0).b,
        texelFetch(noisetex, (ivec2(gl_FragCoord.xy) + 249) & 511, 0).b
    );

    // AO is temporally stabilized by the AO pass; it finishes the traced
    // bounce lighting, never the emission
    float lin_z = screen_to_view_space_depth(
        combined_projection_matrix_inverse,
        depth
    );
    float contact_ao = fetch_finishing_ao(uv, lin_z, is_hand);

    // Lightmap gate: blocklight level and AO decide how much indirect
    // survives in enclosed spaces; sspt_lightmap_blend tunes the strength
    float blocklight_level = unpack_unorm_2x8(gbuffer_data_0.w).x;
    float lightmap_gate = pow(clamp(blocklight_level, 0.0, 1.0), 5.0)
        * sqr(contact_ao) * sspt_lightmap_blend;

    vec3 indirect_light = trace_indirect(
        view_pos,
        flat_normal_scene,
        dither,
        is_hand,
        contact_ao
    );

    sspt_result = vec4(indirect_light, lightmap_gate);
}
