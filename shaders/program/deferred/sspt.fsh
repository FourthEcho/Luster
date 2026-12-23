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

layout(location = 0) out vec4 sspt_result;      // traced indirect radiance
layout(location = 1) out vec4 filter_gbuffer;   // view normal, sqrt distance
layout(location = 2) out vec4 sspt_guide;       // ray guide: octahedral scene dir, luma, confidence

/* RENDERTARGETS: 21,22,29 */

in vec2 uv;

/* ------ uniforms ------ */

uniform sampler2D noisetex;

uniform sampler2D colortex1;  // gbuffer 0
#ifdef NORMAL_MAPPING
uniform sampler2D colortex2;  // gbuffer 1 (normal-mapped normal)
#endif
uniform sampler2D colortex6;  // AO (ambient occlusion)
uniform sampler2D colortex19; // emitter radiance + material roughness
uniform sampler2D colortex20; // material albedo + diffuse weight
uniform sampler2D colortex27; // pre-albedo direct lighting + F0
uniform sampler2D colortex29; // previous frame ray guide
uniform sampler2D colortex4;

uniform sampler2D depthtex1;
uniform sampler2D hiz_depth_pyramid_sampler;

uniform int isEyeInWater;


uniform int frameCounter;

uniform float near;
uniform float far;

uniform vec2 view_res;
uniform vec2 view_pixel_size;
uniform vec2 taa_offset;

uniform vec3 cameraPosition;
uniform vec3 previousCameraPosition;

uniform mat4 gbufferModelView;
uniform mat4 gbufferModelViewInverse;
uniform mat4 gbufferProjection;
uniform mat4 gbufferProjectionInverse;
uniform mat4 gbufferPreviousModelView;
uniform mat4 gbufferPreviousProjection;

/* ------ includes ------ */

#define TEMPORAL_REPROJECTION
#include "/lib/util/lodMod.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/spaceConversion.glsl"
#include "/lib/util/encode.glsl"
#include "/lib/util/color.glsl"
#include "/lib/atmos/projection.glsl"

#include "/lib/brdf/hammon.glsl"

/* ------ cosine sampling ------ */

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

/* ------ screen-space ray tracing ------ */

ivec2 full_res_texel(vec2 coord, sampler2D sampler) {
    ivec2 size = textureSize(sampler, 0);
    ivec2 active_size = clamp(
        ivec2(ceil(vec2(size) * taau_render_scale)),
        ivec2(1),
        size
    );
    return clamp(ivec2(coord * vec2(size) * taau_render_scale), ivec2(0), active_size - 1);
}

vec3 ray_hit(vec3 screen_pos, float ray_view_depth, float ray_depth_step, ivec2 origin_texel) {
    if (screen_pos.z <= 0.0 || clamp01(screen_pos.xy) != screen_pos.xy) {
        return vec3(1.1);
    }

    ivec2 sample_texel = full_res_texel(screen_pos.xy, combined_depth_tex);
    if (all(equal(sample_texel, origin_texel))) {
        return vec3(1.1);
    }

    float depth_sample = texelFetch(combined_depth_tex, sample_texel, 0).x;

    // Keep an in-bounds sky miss distinguishable from a generic trace miss.
    if (depth_sample >= 1.0) {
        return vec3(screen_pos.xy, 1.1);
    }

    if (screen_pos.z >= 1.0 || depth_sample >= screen_pos.z) {
        return vec3(1.1);
    }

    float hit_view_depth = screen_to_view_space_depth(
        combined_projection_matrix_inverse,
        depth_sample
    );

    float depth_delta = ray_view_depth - hit_view_depth;
    float hit_thickness = max(ray_depth_step * 1.1, min(ray_view_depth * 0.04, 0.75));
    bool crossed_surface = depth_delta >= 0.0 && depth_delta <= hit_thickness;

    return crossed_surface ? vec3(screen_pos.xy, depth_sample) : vec3(1.1);
}

// Packed min/max-depth Hi-Z atlas helpers (matches program/deferred/hiz.csh)
const int HIZ_MAX_LEVEL = 4;

ivec2 hiz_level_size(int level) {
    return ivec2(256 >> level, 128 >> level);
}

ivec2 hiz_level_offset(int level) {
    if (level == 0) return ivec2(0, 0);
    if (level == 1) return ivec2(256, 0);
    if (level == 2) return ivec2(256, 64);
    if (level == 3) return ivec2(256, 96);
    return ivec2(256, 112);
}

vec2 fetch_hiz_minmax_depth(ivec2 cell, int level) {
    ivec2 sz = hiz_level_size(level);
    ivec2 c = clamp(cell, ivec2(0), sz - 1);
    return texelFetch(hiz_depth_pyramid_sampler, hiz_level_offset(level) + c, 0).xy;
}

// Unified Hi-Z screen-space ray traversal with full-res hit verification
// and 3-step binary refinement. sspt_full_range_rt toggles range & step cap.
vec3 screenspace_rt(vec3 position, vec3 direction, float noise, vec2 origin_screen_uv) {
#ifdef sspt_full_range_rt
    const int max_iter = 32;
    float ray_length = combined_far * sqrt(3.0);
#else
    const int max_iter = 16;
    float ray_length = 16.0;
#endif

    if (direction.z > 1e-5) {
        float near_distance = (-combined_near - position.z) / direction.z;
        if (near_distance > 0.0) ray_length = min(ray_length, near_distance);
    } else if (direction.z < -1e-5) {
        float far_distance = (-combined_far - position.z) / direction.z;
        if (far_distance > 0.0) ray_length = min(ray_length, far_distance);
    }
    if (ray_length <= 1e-4) {
        return vec3(1.1);
    }

    vec3 end_position = position + direction * ray_length;
    vec4 start_clip = combined_projection_matrix * vec4(position, 1.0);
    vec4 end_clip = combined_projection_matrix * vec4(end_position, 1.0);
    if (start_clip.w <= eps || end_clip.w <= eps) {
        return vec3(1.1);
    }

    float start_rcp_w = rcp(start_clip.w);
    float end_rcp_w = rcp(end_clip.w);
    vec3 start_ndc = start_clip.xyz * start_rcp_w;
    vec3 end_ndc = end_clip.xyz * end_rcp_w;
    vec2 jitter_offset = taa_offset * rcp(taau_render_scale);
    start_ndc.xy += jitter_offset;
    end_ndc.xy += jitter_offset;
    vec3 screen_position = start_ndc * 0.5 + 0.5;
    vec3 end_screen_position = end_ndc * 0.5 + 0.5;

    if (clamp01(screen_position.xy) != screen_position.xy) {
        return vec3(1.1);
    }

    vec2 screen_delta = end_screen_position.xy - screen_position.xy;
    float t_exit = 1.0;
    if (screen_delta.x > eps) {
        t_exit = min(t_exit, (1.0 - screen_position.x) / screen_delta.x);
    } else if (screen_delta.x < -eps) {
        t_exit = min(t_exit, -screen_position.x / screen_delta.x);
    }
    if (screen_delta.y > eps) {
        t_exit = min(t_exit, (1.0 - screen_position.y) / screen_delta.y);
    } else if (screen_delta.y < -eps) {
        t_exit = min(t_exit, -screen_position.y / screen_delta.y);
    }
    t_exit = clamp01(t_exit);

    if (t_exit <= eps) {
        return vec3(1.1);
    }

    float start_z_over_w = position.z * start_rcp_w;
    float end_z_over_w = end_position.z * end_rcp_w;
    ivec2 origin_texel = full_res_texel(origin_screen_uv, combined_depth_tex);

    float screen_len = length(screen_delta);
    // Closest-texel pre-tap before entering the Hi-Z loop
    if (screen_len > eps) {
        float pre_t = min(max_of(view_pixel_size * pi) / screen_len, t_exit);
        float pre_rcp_w = mix(start_rcp_w, end_rcp_w, pre_t);
        float pre_view_z = mix(start_z_over_w, end_z_over_w, pre_t) / pre_rcp_w;
        float pre_next_t = min(pre_t + max_of(view_pixel_size * 2.0) / screen_len, t_exit);
        float pre_next_rcp_w = mix(start_rcp_w, end_rcp_w, pre_next_t);
        float pre_next_view_z = mix(start_z_over_w, end_z_over_w, pre_next_t) / pre_next_rcp_w;
        vec3 pre_screen = mix(screen_position, end_screen_position, pre_t);
        if (clamp01(pre_screen.xy) == pre_screen.xy) {
            vec3 pre_hit = ray_hit(
                pre_screen,
                -pre_view_z,
                abs(pre_next_view_z - pre_view_z),
                origin_texel
            );
            if (pre_hit.z < 1.0) return pre_hit;
        }
    }

    float t = screen_len > eps
        ? min(max_of(view_pixel_size) * (0.5 + 0.5 * noise) / screen_len, t_exit)
        : 0.0;
    const float t_nudge = 1e-4;
    int level = 1;
    vec2 last_hit_sky = vec2(1.1);

    for (int i = 0; i < max_iter && t < t_exit; ++i) {
        vec3 cur_screen = mix(screen_position, end_screen_position, t);
        if (clamp01(cur_screen.xy) != cur_screen.xy) {
            break;
        }

        ivec2 sz = hiz_level_size(level);
        vec2 fsz = vec2(sz);
        ivec2 cell = clamp(ivec2(floor(cur_screen.xy * fsz)), ivec2(0), sz - 1);

        float t_next_x = t_exit + 1.0;
        if (screen_delta.x > eps) {
            t_next_x = (float(cell.x + 1) / fsz.x - screen_position.x) / screen_delta.x;
        } else if (screen_delta.x < -eps) {
            t_next_x = (float(cell.x) / fsz.x - screen_position.x) / screen_delta.x;
        }

        float t_next_y = t_exit + 1.0;
        if (screen_delta.y > eps) {
            t_next_y = (float(cell.y + 1) / fsz.y - screen_position.y) / screen_delta.y;
        } else if (screen_delta.y < -eps) {
            t_next_y = (float(cell.y) / fsz.y - screen_position.y) / screen_delta.y;
        }

        float t_cell_end = clamp(min(t_next_x, t_next_y), t, t_exit);
        vec3 end_cell_screen = mix(screen_position, end_screen_position, t_cell_end);
        float ray_z_min = min(cur_screen.z, end_cell_screen.z);
        float ray_z_max = max(cur_screen.z, end_cell_screen.z);
        vec2 cell_minmax = fetch_hiz_minmax_depth(cell, level);
        float cell_min_depth = cell_minmax.x;
        float cell_max_depth = cell_minmax.y;

        if (ray_z_max < cell_min_depth) {
            // Entire segment stays in front of the nearest surface in this cell
            t = max(t_cell_end, t) + t_nudge;
            level = min(level + 1, HIZ_MAX_LEVEL);
            continue;
        }

        if (cell_max_depth < 1.0 && ray_z_min > cell_max_depth + 0.002) {
            // Entire segment sits behind the farthest occluder in this cell
            t = max(t_cell_end, t) + t_nudge;
            level = min(level + 1, HIZ_MAX_LEVEL);
            continue;
        }

        if (level > 0) {
            level -= 1;
            continue;
        }

        // Level 0 hit candidate: verify against full-resolution depth + binary refinement
        float t_lo = t;
        float t_hi = t_cell_end;
        float span_dt = max(t_hi - t_lo, t_nudge);
        float z_lo = mix(start_z_over_w, end_z_over_w, t_lo) / mix(start_rcp_w, end_rcp_w, t_lo);
        float z_hi = mix(start_z_over_w, end_z_over_w, t_hi) / mix(start_rcp_w, end_rcp_w, t_hi);
        float step_depth = abs(z_hi - z_lo);

        // Probe entry, midpoint, and exit of the level-0 cell
        bool found_cross = false;
        float cross_t = t_hi;
        bool saw_sky = false;
        vec2 last_sky_uv = vec2(1.1);
        for (int s = 0; s < 3; ++s) {
            float probe_t = mix(t_lo, t_hi, float(s) * 0.5);
            vec3 probe_screen = mix(screen_position, end_screen_position, probe_t);
            if (clamp01(probe_screen.xy) != probe_screen.xy) continue;
            ivec2 probe_texel = full_res_texel(probe_screen.xy, combined_depth_tex);
            if (all(equal(probe_texel, origin_texel))) continue;
            float d = texelFetch(combined_depth_tex, probe_texel, 0).x;
            if (d >= 1.0) {
                saw_sky = true;
                last_sky_uv = probe_screen.xy;
                continue;
            }
            if (probe_screen.z >= d) {
                found_cross = true;
                cross_t = probe_t;
                t_hi = probe_t;
                t_lo = max(t, probe_t - span_dt * 0.5);
                break;
            }
        }

        if (found_cross) {
            // 3-step binary refinement onto exact depth crossing
            for (int r = 0; r < 3; ++r) {
                float mid_t = 0.5 * (t_lo + t_hi);
                vec3 mid_screen = mix(screen_position, end_screen_position, mid_t);
                ivec2 mid_texel = full_res_texel(mid_screen.xy, combined_depth_tex);
                float d = texelFetch(combined_depth_tex, mid_texel, 0).x;
                if (mid_screen.z >= d && d < 1.0) {
                    cross_t = mid_t;
                    t_hi = mid_t;
                } else {
                    t_lo = mid_t;
                }
            }

            vec3 hit_screen = mix(screen_position, end_screen_position, cross_t);
            float hit_rcp_w = mix(start_rcp_w, end_rcp_w, cross_t);
            float hit_view_z = mix(start_z_over_w, end_z_over_w, cross_t) / hit_rcp_w;
            vec3 hit = ray_hit(hit_screen, -hit_view_z, step_depth, origin_texel);
            if (hit.z < 1.0) return hit;
            if (clamp01(hit.xy) == hit.xy) last_hit_sky = hit.xy;
        }

        if (saw_sky) {
            // Only record sky escape; let subsequent cells catch solid geometry
            last_hit_sky = last_sky_uv;
        }
        t = max(t_cell_end, t) + t_nudge;
    }

    return clamp01(last_hit_sky) == last_hit_sky ? vec3(last_hit_sky, 1.1) : vec3(1.1);
}

/* ------ hit surface data ------ */

void decode_gbuffer_0(
    vec4 gbuffer_data_0,
    out vec3 albedo,
    out vec3 normal_scene
) {
    mat4x2 data = mat4x2(
        unpack_unorm_2x8(gbuffer_data_0.x),
        unpack_unorm_2x8(gbuffer_data_0.y),
        unpack_unorm_2x8(gbuffer_data_0.z),
        unpack_unorm_2x8(gbuffer_data_0.w)
    );

    albedo = vec3(data[0], data[1].x);
    normal_scene = decode_unit_vector(data[2]);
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


float brdf_weight(
    float roughness,
    float f0,
    vec3 normal,
    vec3 incoming,
    vec3 outgoing
) {
    float NoL = dot(outgoing, normal);
    float NoV = clamp01(dot(incoming, normal));
    float LoV = dot(outgoing, incoming);
    float halfway_norm = inversesqrt(max(2.0 * LoV + 2.0, 1e-4));
    float NoH = (NoL + NoV) * halfway_norm;

    return hammon_path_weight(roughness, f0, NoL, NoV, NoH, LoV);
}

const vec3 sspt_skylight_color
    = from_srgb(vec3(SKYLIGHT_R, SKYLIGHT_G, SKYLIGHT_B)) * SKYLIGHT_I;

#if defined WORLD_OVERWORLD
float sspt_skylight_visibility(float lightmap, float exponent) {
    if (sspt_lightmap_blend <= 0.0) {
        return 1.0;
    }

    return pow(
        clamp01(lightmap),
        exponent * sspt_lightmap_blend
    );
}
#endif

vec3 sample_sspt_skylight(vec3 ray_direction, float sky_lightmap) {
    vec3 ambient_color = texelFetch(
        colortex4,
        ivec2(sky_map_res.x, 1),
        0
    ).rgb;

#if defined WORLD_OVERWORLD
    vec3 world_direction = normalize(
        mat3(gbufferModelViewInverse) * ray_direction
    );
    float ground_visibility
        = exp(-max0(-world_direction.y) * sqr(pi));

    vec3 sky_map_color = texture(
        colortex4,
        project_sky(world_direction)
    ).rgb;

    vec3 sky_radiance = mix(
        ambient_color * (0.04 * sspt_skylight_visibility(sky_lightmap, 4.0)),
        sky_map_color * sspt_skylight_visibility(sky_lightmap, 3.0),
        ground_visibility
    );
    sky_radiance += ambient_color * (0.15 * MIN_AMBIENT_I)
        * (0.5 + 0.5 * ground_visibility);

    return sky_radiance * sspt_skylight_color;
#elif defined WORLD_NETHER
    // Match world-1/deferred5.fsh ambient brightening and desaturation.
    vec3 nether_ambient = 16.0
        * mix(ambient_color, vec3(dot(ambient_color, luminance_weights_rec2020)), 0.5);
    return nether_ambient * sspt_skylight_color * rcp_pi;
#elif defined WORLD_END
    return ambient_color * sspt_skylight_color * rcp_pi;
#else
    return vec3(0.0);
#endif
}

/* ------ path tracing ------ */

// Hash-based Owen-scrambled Sobol (Heitz et al. 2019 / Burley 2020)
uint owen_hash(uint x) {
    x ^= x * 0x3d20adeau;
    x += 0x165667b1u;
    x ^= x * 0x05526c56u;
    x ^= x * 0x53a22864u;
    return x;
}

uint owen_scramble(uint x, uint seed) {
    x = bitfieldReverse(x);
    x = owen_hash(x ^ seed);
    return bitfieldReverse(x);
}

uint sobol_dim1(uint index) {
    uint result = 0u;
    uint v = 1u << 31u;
    while (index != 0u) {
        if ((index & 1u) != 0u) {
            result ^= v;
        }
        index >>= 1u;
        v ^= v >> 1u;
    }
    return result;
}

vec2 sobol_owen_2d(uint index, uint seed) {
    uint idx = owen_scramble(index, seed);
    uint x = owen_scramble(bitfieldReverse(idx), seed ^ 0x9e3779b9u);
    uint y = owen_scramble(sobol_dim1(idx), seed ^ 0x7f4a7c15u);
    return vec2(x, y) * (1.0 / 4294967296.0);
}

float sobol_owen_1d(uint index, uint seed) {
    uint idx = owen_scramble(index, seed);
    uint x = owen_scramble(bitfieldReverse(idx), seed ^ 0x243f6a88u);
    return float(x) * (1.0 / 4294967296.0);
}

// Normalized von Mises-Fisher lobe for temporal ray guiding (kappa = 8.0)
// Inspired by AMD GI-1.0 (Boisse et al. 2022)
const float GUIDE_VMF_KAPPA = 8.0;
const float GUIDE_VMF_EXP_NEG2K = 1.1253517e-7; // exp(-16.0)
const float GUIDE_VMF_NORM = 1.2732397;         // kappa / (tau * (1 - exp(-2*kappa)))

vec3 sample_vmf(vec3 mean_dir, vec2 xy) {
    float cos_theta = 1.0 + log(max(1.0 - xy.x * (1.0 - GUIDE_VMF_EXP_NEG2K), 1e-6)) / GUIDE_VMF_KAPPA;
    cos_theta = clamp(cos_theta, -1.0, 1.0);
    float sin_theta = sqrt(max0(1.0 - sqr(cos_theta)));
    float phi = tau * xy.y;

    vec3 helper = abs(mean_dir.z) < 0.999
        ? vec3(0.0, 0.0, 1.0)
        : vec3(0.0, 1.0, 0.0);
    vec3 tangent = normalize_safe(cross(helper, mean_dir));
    vec3 bitangent = cross(mean_dir, tangent);

    return normalize_safe(
        tangent * (sin_theta * cos(phi))
        + bitangent * (sin_theta * sin(phi))
        + mean_dir * cos_theta
    );
}

float vmf_pdf(vec3 dir, vec3 mean_dir) {
    return GUIDE_VMF_NORM * exp(GUIDE_VMF_KAPPA * (dot(dir, mean_dir) - 1.0));
}

vec3 trace_indirect(
    vec3 view_pos,
    vec3 scene_normal,
    vec3 flat_normal_scene,
    vec2 dither,
    float sky_lightmap,
    bool hand,
    float initial_roughness,
    float initial_f0,
    vec3 guide_dir_scene,
    float p_guide,
    out vec3 best_dir_scene,
    out float best_luma
) {
    vec3 view_normal = normalize_safe(mat3(gbufferModelView) * scene_normal);
    vec3 flat_view_normal = normalize_safe(mat3(gbufferModelView) * flat_normal_scene);

    vec3 emission = vec3(0.0);
    vec3 bounce = vec3(0.0);
    vec3 skylight = vec3(0.0);
    best_dir_scene = scene_normal;
    best_luma = 0.0;

    uint pixel_seed = owen_hash(
        uint(dither.x * 65535.0)
        ^ (uint(dither.y * 65535.0) << 16u)
        ^ (uint(gl_FragCoord.x) * 1973u)
        ^ (uint(gl_FragCoord.y) * 9277u)
    );

    for (int i = 0; i < sspt_spp; ++i) {
        uint sample_index = uint(frameCounter) * uint(sspt_spp) + uint(i);

        vec3 contribution = vec3(1.0);
        vec3 ray_direction = normalize(view_pos);
        vec3 hit_normal = view_normal;
        vec3 hit_normal_scene = scene_normal;
        float hit_sky_lightmap = sky_lightmap;
        float hit_roughness = initial_roughness;
        float hit_f0 = initial_f0;
        vec3 ray_origin = view_pos + flat_view_normal * 0.04;
        vec2 ray_origin_screen = uv;

        vec3 sample_emission = vec3(0.0);
        vec3 sample_bounce = vec3(0.0);
        vec3 sample_skylight = vec3(0.0);
        vec3 first_dir_scene = scene_normal;

        for (int n = 0; n < sspt_bounces; ++n) {
            uint bounce_seed = pixel_seed ^ (uint(n + 1) * 0x9e3779b9u);
            vec2 vector_xy = sobol_owen_2d(sample_index, bounce_seed);
            float march_noise = sobol_owen_1d(sample_index, bounce_seed ^ 0x6a09e667u);

            vec3 old_direction = ray_direction;
            vec3 dir_scene;
            float mis_weight = 1.0;

            if (n == 0 && p_guide > 0.0) {
                float lobe_pick = sobol_owen_1d(sample_index, bounce_seed ^ 0xbb67ae85u);
                if (lobe_pick < p_guide) {
                    dir_scene = sample_vmf(guide_dir_scene, vector_xy);
                } else {
                    dir_scene = cosine_vector(hit_normal_scene, vector_xy);
                }

                float cos_n = dot(dir_scene, hit_normal_scene);
                if (cos_n <= 1e-4) {
                    // Below hemisphere: zero contribution without flipping to keep PDF unbiased
                    break;
                }
                float pdf_cos = cos_n * rcp_pi;
                float pdf_vmf = vmf_pdf(dir_scene, guide_dir_scene);
                float pdf_mix = mix(pdf_cos, pdf_vmf, p_guide);
                mis_weight = pdf_cos / max(pdf_mix, 1e-6);
            } else {
                dir_scene = cosine_vector(hit_normal_scene, vector_xy);
            }

            if (n == 0) {
                first_dir_scene = dir_scene;
            }

            ray_direction = normalize(mat3(gbufferModelView) * dir_scene);

            if (n > 0 && dot(hit_normal, ray_direction) < 0.0) {
                ray_direction = -ray_direction;
            }

            vec3 hit_position = screenspace_rt(
                ray_origin,
                ray_direction,
                march_noise,
                ray_origin_screen
            );

            float brdf = brdf_weight(
                hit_roughness,
                hit_f0,
                hit_normal,
                -old_direction,
                ray_direction
            );
            contribution *= brdf * mis_weight;

            vec3 hit_attenuation = vec3(1.0);

            if (hit_position.z < 1.0) {
                ivec2 hit_texel = full_res_texel(hit_position.xy, colortex1);

                vec4 hit_gbuffer = texelFetch(colortex1, hit_texel, 0);

                vec3 hit_albedo;
                vec3 hit_flat_normal_scene;
                decode_gbuffer_0(
                    hit_gbuffer,
                    hit_albedo,
                    hit_flat_normal_scene
                );
                hit_normal_scene = hit_flat_normal_scene;
#ifdef NORMAL_MAPPING
#ifdef LOD_MOD_ACTIVE
                bool hit_is_lod = is_lod_terrain(
                    texelFetch(depthtex1, hit_texel, 0).x,
                    texelFetch(lod_depth_tex_shading, hit_texel, 0).x
                );
                if (!hit_is_lod) {
                    hit_normal_scene = decode_unit_vector(
                        texelFetch(colortex2, hit_texel, 0).xy
                    );
                }
#else
                hit_normal_scene = decode_unit_vector(
                    texelFetch(colortex2, hit_texel, 0).xy
                );
#endif
#endif
                hit_sky_lightmap = unpack_unorm_2x8(hit_gbuffer.w).y;

                hit_normal = normalize_safe(
                    mat3(gbufferModelView) * hit_normal_scene
                );
                vec3 hit_flat_normal = normalize_safe(
                    mat3(gbufferModelView) * hit_flat_normal_scene
                );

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

                float emitter_distance = distance(hit_view_pos, view_pos);

                // Cubic emission distance falloff, measured from the surface
                // that started the path rather than accumulated bounce length
                float emission_falloff = 1.0 - linear_step(
                    sspt_emission_distance * rcp_pi,
                    sspt_emission_distance,
                    emitter_distance
                );
                emission_falloff = cube(emission_falloff);

                vec3 path_throughput = contribution * hit_attenuation;

                vec4 hit_emission_data = texelFetch(colortex19, hit_texel, 0);

                sample_emission += max0(hit_emission_data.rgb) * emission_falloff * path_throughput;

                // Emission is two-sided, but opaque surfaces still stop the path.
                // This lets a ray collect a back-facing emitter without tracing
                // through the object behind it.
                if (dot(hit_normal, -ray_direction) <= 1e-3) {
                    break;
                }

                ray_origin = hit_view_pos + hit_flat_normal * 0.04;
                ray_origin_screen = hit_position.xy;

                hit_roughness = clamp01(hit_emission_data.a);

                float hit_diffuse_weight = texelFetch(
                    colortex20,
                    hit_texel,
                    0
                ).a;

                vec4 hit_direct_data = texelFetch(
                    colortex27,
                    hit_texel,
                    0
                );
                vec3 hit_direct = hit_direct_data.rgb;
                hit_f0 = clamp01(hit_direct_data.a);

                sample_bounce += hit_direct * hit_albedo * path_throughput * rcp_pi;
                contribution = path_throughput * hit_albedo * hit_diffuse_weight;

                if (max_of(contribution) < eps) {
                    break;
                }
            } else {
                sample_skylight += sample_sspt_skylight(
                    ray_direction,
                    hit_sky_lightmap
                ) * contribution;
                break;
            }
        }

        emission += sample_emission;
        bounce += sample_bounce;
        skylight += sample_skylight;

        float sample_luma = dot(
            sample_emission * float(!hand) * rcp(pi) * (BLOCKLIGHT_I * 2.71828183)
            + sample_bounce + sample_skylight,
            luminance_weights_rec2020
        );
        if (sample_luma > best_luma) {
            best_luma = sample_luma;
            best_dir_scene = first_dir_scene;
        }
    }

    emission *= rcp(float(sspt_spp));
    bounce *= rcp(float(sspt_spp));
    skylight *= rcp(float(sspt_spp));

    emission *= float(!hand) * rcp(pi) * (BLOCKLIGHT_I * 2.71828183);

    return emission + bounce + skylight;
}

/* ------ main ------ */

void main() {
    // This pass renders at the sspt buffer resolution; uv spans the screen
    ivec2 gbuffer_texel = full_res_texel(uv, colortex1);

    // Sky pixels stay zero; the filter gbuffer and ray guide hold neutral data
    sspt_result = vec4(0.0);
    filter_gbuffer = vec4(0.5, 0.5, 0.5, 1.0);
    sspt_guide = vec4(0.5, 0.5, 0.0, 0.0);

    float depth = texelFetch(
        combined_depth_tex,
        full_res_texel(uv, combined_depth_tex),
        0
    ).x;

#ifdef GL_KHR_shader_subgroup_vote
    if (subgroupAll(depth >= 1.0)) {
        return;
    }
#endif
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

    // Unpack gbuffer normals; normal-mapped normals drive the lobe and filter
    // guide while flat normals keep ray origins slightly off the surface.
    vec4 gbuffer_data_0 = texelFetch(colortex1, gbuffer_texel, 0);

    vec3 flat_normal_scene;
    vec3 unused_albedo;
    decode_gbuffer_0(gbuffer_data_0, unused_albedo, flat_normal_scene);

    vec3 scene_normal = flat_normal_scene;
    bool is_lod = false;
#ifdef NORMAL_MAPPING
#ifdef LOD_MOD_ACTIVE
    is_lod = is_lod_terrain(
        texelFetch(depthtex1, gbuffer_texel, 0).x,
        texelFetch(lod_depth_tex_shading, gbuffer_texel, 0).x
    );
    if (!is_lod) {
        scene_normal = decode_unit_vector(
            texelFetch(colortex2, gbuffer_texel, 0).xy
        );
    }
#else
    scene_normal = decode_unit_vector(
        texelFetch(colortex2, gbuffer_texel, 0).xy
    );
#endif
#elif defined LOD_MOD_ACTIVE
    is_lod = is_lod_terrain(
        texelFetch(depthtex1, gbuffer_texel, 0).x,
        texelFetch(lod_depth_tex_shading, gbuffer_texel, 0).x
    );
#endif

    vec3 view_normal = normalize_safe(mat3(gbufferModelView) * scene_normal);

    // Filter side data: view-space normal and compressed view distance
    filter_gbuffer = vec4(
        view_normal * 0.5 + 0.5,
        sqrt(clamp01(-view_pos.z / far))
    );

    // Reproject previous frame's ray guide (scene-space dir, luma, confidence)
    vec3 guide_dir_scene = scene_normal;
    float prev_guide_luma = 0.0;
    float prev_guide_conf = 0.0;
    float p_guide = 0.0;

    if (!is_hand && frameCounter > 0) {
        vec3 scene_pos = view_to_scene_space(view_pos);
        vec3 reproj = reproject_scene_space(scene_pos, false, is_lod);
        if (all(greaterThan(reproj.xy, vec2(0.0)))
            && all(lessThan(reproj.xy, vec2(1.0)))) {
            ivec2 guide_size = max(textureSize(colortex29, 0), ivec2(1));
            ivec2 guide_texel = clamp(
                ivec2(reproj.xy * vec2(guide_size)),
                ivec2(0),
                guide_size - 1
            );
            vec4 prev_guide = texelFetch(colortex29, guide_texel, 0);
            vec3 decoded_dir = decode_unit_vector(prev_guide.xy);
            if (prev_guide.w > 0.05 && dot(decoded_dir, scene_normal) > 0.05) {
                guide_dir_scene = decoded_dir;
                prev_guide_luma = max0(prev_guide.z);
                prev_guide_conf = clamp01(prev_guide.w);
                p_guide = clamp(prev_guide_conf * 0.5, 0.0, 0.5);
            }
        }
    }

    // Blue noise dithers for the ray march
    vec2 dither = vec2(
        texelFetch(noisetex, ivec2(gl_FragCoord.xy) & 511, 0).b,
        texelFetch(noisetex, (ivec2(gl_FragCoord.xy) + 249) & 511, 0).b
    );

    vec2 light_levels = unpack_unorm_2x8(gbuffer_data_0.w);

    vec4 emission_data = texelFetch(colortex19, gbuffer_texel, 0);
    float roughness = clamp01(emission_data.a);
    float f0 = clamp01(texelFetch(colortex27, gbuffer_texel, 0).a);

    vec3 best_dir_scene = scene_normal;
    float best_luma = 0.0;
    vec3 indirect_light = trace_indirect(
        view_pos,
        scene_normal,
        flat_normal_scene,
        dither,
        light_levels.y,
        is_hand,
        roughness,
        f0,
        guide_dir_scene,
        p_guide,
        best_dir_scene,
        best_luma
    );

    // Update temporal ray guide (decays cleanly when emitters are removed)
    vec3 out_guide_dir = guide_dir_scene;
    float out_guide_luma = prev_guide_luma * 0.96;
    float out_guide_conf = prev_guide_conf * 0.94;
    if (best_luma > 1e-4 && (prev_guide_conf <= 0.05 || best_luma > prev_guide_luma * 0.5)) {
        float learn_rate = prev_guide_conf <= 0.05
            ? 1.0
            : clamp(best_luma / (best_luma + prev_guide_luma + 1e-4), 0.15, 0.75);
        out_guide_dir = normalize_safe(mix(guide_dir_scene, best_dir_scene, learn_rate));
        if (dot(out_guide_dir, scene_normal) <= 0.05) {
            out_guide_dir = best_dir_scene;
        }
        out_guide_luma = mix(prev_guide_luma, best_luma, 0.35);
        out_guide_conf = min(prev_guide_conf + 0.15, 1.0);
    }
    sspt_guide = vec4(
        encode_unit_vector(out_guide_dir),
        clamp16F(out_guide_luma),
        out_guide_conf
    );


    // Blocklight gate for the SSPT GI injection, gated by the vanilla
    // lightmap level and the temporally stabilised contact AO
    float blocklight_level = light_levels.x;
#ifdef DSSAO_ENABLED
    float contact_ao = clamp01(texture(colortex6, uv).x);
#else
    float contact_ao = 1.0;
#endif
    float surface_emission = max_of(max0(emission_data.rgb));
    uint material_mask = uint(255.0 * unpack_unorm_2x8(gbuffer_data_0.y).y);
    bool is_foliage = material_mask == MATERIAL_LEAVES
        || material_mask == MATERIAL_SMALL_PLANTS
        || material_mask == MATERIAL_TALL_PLANTS_LOWER
        || material_mask == MATERIAL_TALL_PLANTS_UPPER;
    float lightmap_fade = 1.0 - clamp01(
        max(surface_emission, 0.9 * float(is_foliage))
    );
    float lightmap_gate = lightmap_fade
        * pow(blocklight_level, 5.0) * sqr(contact_ao) * sspt_lightmap_blend;

    sspt_result = vec4(clamp16F(max0(indirect_light)), lightmap_gate);
}
