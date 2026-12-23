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

/* RENDERTARGETS: 21,22 */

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
uniform sampler2D colortex4;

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

/* ------ includes ------ */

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
    float hit_thickness = max(ray_depth_step * 1.25, ray_view_depth * 0.1);
    bool crossed_surface = depth_delta >= 0.0 && depth_delta <= hit_thickness;

    return crossed_surface ? vec3(screen_pos.xy, depth_sample) : vec3(1.1);
}

#ifdef sspt_full_range_rt
// Traces the full screen span with perspective-correct depth interpolation
vec3 screenspace_rt(vec3 position, vec3 direction, float noise, vec2 origin_screen_uv) {
    const int max_steps = 16;

    float ray_length = combined_far * sqrt(3.0);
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

    float step_t = t_exit / float(max_steps);
    ivec2 origin_texel = full_res_texel(origin_screen_uv, combined_depth_tex);

    // Closest-texel pre-tap before the jittered march loop
    float screen_len = length(screen_delta);
    if (screen_len > eps) {
        float pre_t = min(max_of(view_pixel_size * pi) / screen_len, t_exit);
        float pre_next_t = min(pre_t + step_t, t_exit);
        float pre_rcp_w = mix(start_rcp_w, end_rcp_w, pre_t);
        float pre_next_rcp_w = mix(start_rcp_w, end_rcp_w, pre_next_t);
        float pre_view_z = mix(start_z_over_w, end_z_over_w, pre_t) / pre_rcp_w;
        float pre_next_view_z = mix(start_z_over_w, end_z_over_w, pre_next_t) / pre_next_rcp_w;
        vec3 pre_screen = mix(screen_position, end_screen_position, pre_t);
        if (clamp01(pre_screen.xy) == pre_screen.xy) {
            vec3 pre_hit = ray_hit(
                pre_screen,
                -pre_view_z,
                abs(pre_next_view_z - pre_view_z),
                origin_texel
            );
            if (pre_hit.z < 1.0 || clamp01(pre_hit.xy) == pre_hit.xy) return pre_hit;
        }
    }

    for (int i = 0; i < max_steps; ++i) {
        float t = (float(i) + noise) * step_t;
        float next_t = min(t + step_t, t_exit);
        float rcp_w = mix(start_rcp_w, end_rcp_w, t);
        float next_rcp_w = mix(start_rcp_w, end_rcp_w, next_t);

        float sample_view_z = mix(start_z_over_w, end_z_over_w, t) / rcp_w;
        float next_view_z = mix(start_z_over_w, end_z_over_w, next_t) / next_rcp_w;
        vec3 sample_screen = mix(screen_position, end_screen_position, t);

        if (clamp01(sample_screen.xy) != sample_screen.xy) break;

        vec3 hit = ray_hit(
            sample_screen,
            -sample_view_z,
            abs(next_view_z - sample_view_z),
            origin_texel
        );
        if (hit.z < 1.0 || clamp01(hit.xy) == hit.xy) return hit;
    }

    return vec3(1.1);
}
#else
// Short range variant; bounded view-space steps rescaled so the ray ends
// on-screen
vec3 screenspace_rt(vec3 position, vec3 direction, float noise, vec2 origin_screen_uv) {
    const int max_steps = 10;

    float ray_length = tau;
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

    vec3 step_vector = direction * (ray_length / float(max_steps));

    vec3 end_position = position + step_vector * float(max_steps);
    vec3 end_screen_position = view_to_screen_space(combined_projection_matrix, end_position, true);

    vec2 max_pos_xy = max(abs(end_screen_position.xy * 2.0 - 1.0), vec2(1.0));
    float step_mult = min_of(rcp(max_pos_xy));
    step_vector *= step_mult;

    vec3 sample_pos = position + step_vector * (0.25 + 0.25 * noise);
    vec4 sample_clip = combined_projection_matrix * vec4(sample_pos, 1.0);
    vec4 step_clip = combined_projection_matrix * vec4(step_vector, 0.0);
    float sample_view_z = sample_pos.z;
    float ray_depth_step = abs(step_vector.z);
    ivec2 origin_texel = full_res_texel(origin_screen_uv, combined_depth_tex);

    vec2 jitter_offset = taa_offset * rcp(taau_render_scale);

    // Closest-texel pre-tap before the jittered march loop
    vec3 pre_pos = position + step_vector * (1.0 / 6.0);
    vec4 pre_clip = combined_projection_matrix * vec4(pre_pos, 1.0);
    if (pre_clip.w > eps) {
        vec3 pre_ndc = pre_clip.xyz * rcp(pre_clip.w);
        pre_ndc.xy += jitter_offset;
        vec3 pre_screen = pre_ndc * 0.5 + 0.5;
        if (clamp01(pre_screen.xy) == pre_screen.xy) {
            vec3 pre_hit = ray_hit(pre_screen, -pre_pos.z, ray_depth_step, origin_texel);
            if (pre_hit.z < 1.0 || clamp01(pre_hit.xy) == pre_hit.xy) return pre_hit;
        }
    }

    for (int i = 0; i < max_steps; ++i) {
        if (sample_clip.w <= eps) break;
        vec3 ndc_pos = sample_clip.xyz * rcp(sample_clip.w);
        ndc_pos.xy += jitter_offset;
        vec3 screen_pos = ndc_pos * 0.5 + 0.5;
        if (clamp01(screen_pos.xy) != screen_pos.xy) break;

        vec3 hit = ray_hit(screen_pos, -sample_view_z, ray_depth_step, origin_texel);
        if (hit.z < 1.0 || clamp01(hit.xy) == hit.xy) return hit;

        sample_clip += step_clip;
        sample_view_z += step_vector.z;
    }

    return vec3(1.1);
}
#endif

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

vec3 trace_indirect(
    vec3 view_pos,
    vec3 scene_normal,
    vec3 flat_normal_scene,
    vec2 dither,
    float sky_lightmap,
    bool hand,
    float initial_roughness,
    float initial_f0
) {
    vec3 view_normal = normalize_safe(mat3(gbufferModelView) * scene_normal);
    vec3 flat_view_normal = normalize_safe(mat3(gbufferModelView) * flat_normal_scene);

    vec3 emission = vec3(0.0);
    vec3 bounce = vec3(0.0);
    vec3 skylight = vec3(0.0);

    // R2 sequence constants (plastic constant)
    const vec2 r2_stride = vec2(
        1.0 / 1.3247179572447460,
        1.0 / (1.3247179572447460 * 1.3247179572447460)
    );

    for (int i = 0; i < sspt_spp; ++i) {
        float sample_index = float(frameCounter) * float(sspt_spp) + float(i);
        vec2 sample_sequence = fract(
            0.5 + r2_stride * sample_index + dither
        );

        vec3 contribution = vec3(1.0);
        vec3 ray_direction = normalize(view_pos);
        vec3 hit_normal = view_normal;
        vec3 hit_normal_scene = scene_normal;
        float hit_sky_lightmap = sky_lightmap;
        float hit_roughness = initial_roughness;
        float hit_f0 = initial_f0;
        vec3 ray_origin = view_pos + flat_view_normal * 0.04;
        vec2 ray_origin_screen = uv;

        for (int n = 0; n < sspt_bounces; ++n) {
            vec2 bounce_sequence = fract(
                sample_sequence + r2_stride * float(n + 1)
            );
            vec2 vector_xy = fract(bounce_sequence + dither.yx * 0.5);
            float march_noise = fract(
                dither.y + vector_xy.x * 0.7548776662
                    + vector_xy.y * 0.5698402960 + float(n) * 0.3819660113
            );

            vec3 old_direction = ray_direction;

            ray_direction = cosine_vector(hit_normal_scene, vector_xy);
            ray_direction = normalize(mat3(gbufferModelView) * ray_direction);

            if (dot(hit_normal, ray_direction) < 0.0) {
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
                contribution *= brdf;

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

                emission += max0(hit_emission_data.rgb) * emission_falloff * path_throughput;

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

                bounce += hit_direct * hit_albedo * path_throughput * rcp_pi;
                contribution = path_throughput * hit_albedo * hit_diffuse_weight;

                if (max_of(contribution) < eps) {
                    break;
                }
            } else {
                skylight += sample_sspt_skylight(
                    ray_direction,
                    hit_sky_lightmap
                ) * contribution;
                break;
            }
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

    // Sky pixels stay zero; the filter gbuffer holds neutral data
    sspt_result = vec4(0.0);
    filter_gbuffer = vec4(0.5, 0.5, 0.5, 1.0);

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
#ifdef NORMAL_MAPPING
#ifdef LOD_MOD_ACTIVE
    bool is_lod = is_lod_terrain(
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
#endif

    vec3 view_normal = normalize_safe(mat3(gbufferModelView) * scene_normal);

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

    vec2 light_levels = unpack_unorm_2x8(gbuffer_data_0.w);

    vec4 emission_data = texelFetch(colortex19, gbuffer_texel, 0);
    float roughness = clamp01(emission_data.a);
    float f0 = clamp01(texelFetch(colortex27, gbuffer_texel, 0).a);

    vec3 indirect_light = trace_indirect(
        view_pos,
        scene_normal,
        flat_normal_scene,
        dither,
        light_levels.y,
        is_hand,
        roughness,
        f0
    );


    // Blocklight gate for the SSPT GI injection, gated by the vanilla
    // lightmap level and the temporally stabilised contact AO
    float blocklight_level = light_levels.x;
    float contact_ao = clamp01(texture(colortex6, uv).x);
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

    sspt_result = vec4(clamp16F(indirect_light), lightmap_gate);
}
