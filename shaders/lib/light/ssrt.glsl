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

#if !defined INCLUDE_LIGHT_SSRT_LIB
#define INCLUDE_LIGHT_SSRT_LIB

bool raymarch_shadow(
    sampler2D depth_sampler,
    mat4 projection_matrix,
    mat4 projection_matrix_inverse,
    vec3 ray_origin_screen,
    vec3 ray_origin_view,
    vec3 ray_dir_view,
    bool has_sss,
    float dither,
    out float sss_depth
) {
    const uint step_count = 24u;
    const float step_ratio = 2.0; // geometric sample distribution
    const float z_tolerance = 10.0; // assumed thickness in blocks

    vec3 ray_dir_screen = normalize(
        view_to_screen_space(
            projection_matrix,
            ray_origin_view + ray_dir_view,
            true
        )
        - ray_origin_screen
    );

    float ray_length = min_of(
        abs(sign(ray_dir_screen) - ray_origin_screen)
        / max(abs(ray_dir_screen), eps)
    );
    ray_length = min(
        ray_length,
        max(0.1, exp(-max0(length(ray_origin_view) * 0.025 - 1.0)))
    );

    const float initial_step_scale = step_ratio == 1.0
        ? rcp(float(step_count))
        : (step_ratio - 1.0) / (pow(step_ratio, float(step_count)) - 1.0);
    float step_length = ray_length * initial_step_scale;

    vec3 ray_pos = ray_origin_screen + length(view_pixel_size) * ray_dir_screen;

    bool hit = false;
    bool hit_after_sss = false;
    bool sss_raymarch = has_sss;
    vec3 exit_pos = ray_origin_view;

    for (int i = 0; i < step_count; ++i) {
        step_length *= step_ratio;
        vec3 ray_step = ray_dir_screen * step_length;
        vec3 dithered_pos = ray_pos + dither * ray_step;
        ray_pos += ray_step;

#ifdef LOD_MOD_ACTIVE
        if (dithered_pos.z < 0.0) {
            continue;
        }
#endif
        if (clamp01(dithered_pos) != dithered_pos) {
            break;
        }

        float depth = texelFetch(
                          depth_sampler,
                          ivec2(dithered_pos.xy * view_res * taau_render_scale),
                          0
        )
                          .x;

        float z_ray = screen_to_view_space_depth(
            projection_matrix_inverse,
            dithered_pos.z
        );
        float z_sample
            = screen_to_view_space_depth(projection_matrix_inverse, depth);

        bool inside = depth != 0.0 && depth < dithered_pos.z
            && abs(z_tolerance - (z_ray - z_sample)) < z_tolerance;
        hit = inside || hit;

        if (sss_raymarch) {
            if (!inside) {
                exit_pos = dithered_pos;
                sss_raymarch = false;
            }
        }

        else if (!sss_raymarch) {
            hit_after_sss = inside || hit_after_sss;
            if (hit) {
                break;
            }
        }
    }

    exit_pos = screen_to_view_space(projection_matrix_inverse, exit_pos, true);
    sss_depth = hit_after_sss ? -1.0
                              : max0(distance(ray_origin_view, exit_pos) * 0.2);

    return hit;
}

float get_screen_space_shadows(
    vec2 position_screen_xy,
    vec3 position_view,
    float depth,
#ifdef LOD_MOD_ACTIVE
    float depth_lod,
#endif
    float skylight,
    bool has_sss,
    inout float sss_depth
) {
    // Dithering for ray offset
    float dither = texelFetch(noisetex, ivec2(gl_FragCoord.xy) & 511, 0).b;
    dither = r1(frameCounter, dither);

    // Slightly randomise ray direction to create soft shadows
    vec2 hash = hash2(gl_FragCoord.xy);
    vec3 ray_dir
        = normalize(view_light_dir + 0.03 * uniform_sphere_sample(hash));

#ifdef LOD_MOD_ACTIVE
    // Which depth map to raymarch depends on distance
    // Closer fragments: use combined depth texture (so MC terrain can cast)
    // Further fragments: use LoD depth texture (maximise precision)

    bool raymarch_combined_depth = length_squared(position_view)
        < sqr(far + 64.0); // heuristic of 4 chunks overlap
    bool hit;

    if (raymarch_combined_depth) {
        hit = raymarch_shadow(
            combined_depth_tex,
            combined_projection_matrix,
            combined_projection_matrix_inverse,
            vec3(position_screen_xy, depth),
            position_view,
            ray_dir,
            has_sss,
            dither,
            sss_depth
        );
    } else {
        hit = raymarch_shadow(
            lod_depth_tex,
            lod_projection_matrix,
            lod_projection_matrix_inverse,
            vec3(position_screen_xy, depth_lod),
            screen_to_view_space(
                lod_projection_matrix_inverse,
                vec3(position_screen_xy, depth_lod),
                true
            ),
            ray_dir,
            has_sss,
            dither,
            sss_depth
        );
    }
#else
    bool hit = raymarch_shadow(
        depthtex1,
        gbufferProjection,
        gbufferProjectionInverse,
        vec3(position_screen_xy, depth),
        position_view,
        view_light_dir,
        has_sss,
        dither,
        sss_depth
    );
#endif

    return float(!hit) * get_lightmap_light_leak_prevention(skylight);
}

#if defined CONTACT_SHADOWS && (defined WORLD_OVERWORLD || defined WORLD_END)

// linearize_depth() returns positive view distance, while the projection
// matrix expects negative view-space Z in the camera's forward direction.
float cs_linear_to_screen_depth(float linear_depth) {
    float linear_z = -linear_depth;
    return (combined_projection_matrix[2].z * linear_z
            + combined_projection_matrix[3].z)
        * 0.5 / max(-linear_z, eps) + 0.5;
}

vec3 cs_view_to_screen(vec3 view_pos) {
    // Match the jittered depth buffer used by contact-shadow ray marching.
    return view_to_screen_space(combined_projection_matrix, view_pos, true);
}

float cs_ascribe_depth(float depth, float amount) {
    depth = 1.0 - 2.0 * depth;
    depth = (depth + combined_projection_matrix[2].z * amount)
        / (1.0 + amount);
    return 0.5 - 0.5 * depth;
}

float cs_linear_depth_bilinear(vec2 pixel_pos) {
    ivec2 size = textureSize(combined_depth_tex, 0);
    pixel_pos = clamp(pixel_pos, vec2(0.0), vec2(size - 1));
    ivec2 i = clamp(ivec2(floor(pixel_pos)), ivec2(0), size - 2);
    vec2 f = pixel_pos - vec2(i);

    float d00 = linearize_depth(
        combined_near,
        combined_far,
        texelFetch(combined_depth_tex, i, 0).x
    );
    float d10 = linearize_depth(
        combined_near,
        combined_far,
        texelFetch(combined_depth_tex, i + ivec2(1, 0), 0).x
    );
    float d01 = linearize_depth(
        combined_near,
        combined_far,
        texelFetch(combined_depth_tex, i + ivec2(0, 1), 0).x
    );
    float d11 = linearize_depth(
        combined_near,
        combined_far,
        texelFetch(combined_depth_tex, i + ivec2(1, 1), 0).x
    );

    return mix(mix(d00, d10, f.x), mix(d01, d11, f.x), f.y);
}

float get_contact_shadow(vec3 view_pos, vec3 light_dir, float noise) {
    const int steps = 16;
    const float stride = 4.0;

    vec3 start = cs_view_to_screen(view_pos);
    vec3 ahead = cs_view_to_screen(view_pos + abs(view_pos.z) * light_dir);
    vec3 delta = ahead - start;

    ivec2 tex_size_i = textureSize(combined_depth_tex, 0);
    vec2 tex_size = vec2(tex_size_i);

    vec2 delta_px = delta.xy * tex_size;
    float step_scale = max(abs(delta_px.x), abs(delta_px.y));
    if (step_scale < 1e-4) return 1.0;

    vec2 start_px = start.xy * tex_size;

    vec2 edge = vec2(1.0);
    if (delta_px.x > eps) {
        edge.x = (tex_size.x - 1.0 - start_px.x) / delta_px.x;
    } else if (delta_px.x < -eps) {
        edge.x = -start_px.x / delta_px.x;
    }
    if (delta_px.y > eps) {
        edge.y = (tex_size.y - 1.0 - start_px.y) / delta_px.y;
    } else if (delta_px.y < -eps) {
        edge.y = -start_px.y / delta_px.y;
    }
    float exit_t = clamp(min(edge.x, edge.y), 0.0, 1.0);

    vec2 step_px = delta_px / step_scale;
    float step_z = delta.z / step_scale;
    float iterations = min(float(steps), exit_t * step_scale / stride);

    float first_step = floor(stride * noise + 1.0);
    bool hit = false;

    for (int i = 0; i < int(iterations) && !hit; ++i) {
        float t = float(i) * stride + first_step;
        vec2 sample_px = start_px + step_px * t;
        float max_z = start.z + step_z * t;
        float min_z = i == 0
            ? start.z
            : max_z - stride * abs(step_z);

        if (min_z > 1.0 || max_z < 0.0) break;

        ivec2 texel = ivec2(sample_px);
        if (any(lessThan(texel, ivec2(0)))
            || any(greaterThanEqual(texel, tex_size_i))) break;

        float amount = 1e-2 * (i == 0 ? first_step : stride)
            * abs(combined_projection_matrix_inverse[1].y);

        float depth = texelFetch(combined_depth_tex, texel, 0).x;
        float depth_interp = cs_linear_to_screen_depth(
            cs_linear_depth_bilinear(sample_px)
        );

        hit = max_z >= depth
            && min_z <= cs_ascribe_depth(depth, amount)
            && max_z >= depth_interp
            && min_z <= cs_ascribe_depth(depth_interp, amount)
            && depth > 0.65 && depth < 1.0;
    }

    return hit ? 0.0 : 1.0;
}

#endif

#endif // INCLUDE_LIGHT_SSRT_LIB
