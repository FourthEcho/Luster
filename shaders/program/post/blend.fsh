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

layout(location = 0) out vec3 fragment_color;

/* RENDERTARGETS: 0 */

#ifdef BLOOMY_FOG
layout(location = 1) out float bloomy_fog;

/* RENDERTARGETS: 0,3 */
#endif

in vec2 uv;

flat in vec3 ambient_color;
flat in vec3 light_color;

#ifdef WORLD_OVERWORLD
#include "/lib/atmos/overworld/parameters.glsl"
flat in OverworldFogParameters fog_params;
#endif

// ------------
//   Uniforms
// ------------

uniform sampler2D noisetex;

uniform sampler2D colortex0; // scene color
uniform sampler2D colortex3; // refraction data
uniform sampler2D colortex4; // sky map
uniform sampler2D colortex5; // scene history
uniform sampler2D colortex6; // fog transmittance
uniform sampler2D colortex7; // fog scattering
uniform sampler2D colortex11; // clouds history
uniform sampler2D colortex12; // clouds data
uniform sampler2D colortex13; // rendered translucent layer

#ifdef SHADOW
uniform sampler2D shadowtex1;
#endif

#ifdef DISTANT_HORIZONS
uniform sampler2D colortex1; // distant water gbuffer
#endif

#ifdef VOXY
uniform sampler2D colortex16; // distant water gbuffer 0
#endif

uniform sampler2D depthtex0;
uniform sampler2D depthtex1;

uniform mat4 gbufferModelView;
uniform mat4 gbufferModelViewInverse;
uniform mat4 gbufferProjection;
uniform mat4 gbufferProjectionInverse;

uniform mat4 gbufferPreviousModelView;
uniform mat4 gbufferPreviousProjection;

uniform mat4 shadowModelView;
uniform mat4 shadowProjection;

uniform vec3 cameraPosition;
uniform vec3 previousCameraPosition;

uniform float near;
uniform float far;

uniform float frameTimeCounter;
uniform float sunAngle;
uniform float rainStrength;
uniform float wetness;

uniform int worldTime;
uniform int moonPhase;
uniform int frameCounter;

uniform int isEyeInWater;
uniform float eyeAltitude;
uniform float blindness;
uniform float nightVision;
uniform float darknessFactor;

uniform vec3 light_dir;
uniform vec3 sun_dir;
uniform vec3 moon_dir;

uniform vec2 view_res;
uniform vec2 view_pixel_size;
uniform vec2 taa_offset;

uniform float eye_skylight;

uniform float biome_cave;
uniform float biome_may_rain;
uniform float biome_may_snow;

uniform float time_sunrise;
uniform float time_noon;
uniform float time_sunset;
uniform float time_midnight;

// ------------
//   Includes
// ------------

#define SSRT_LOD
#define TEMPORAL_REPROJECTION

#include "/lib/atmos/simpleFog.glsl"
#if !defined INCLUDE_MISC_LIGHTNING_FLASH
#define INCLUDE_MISC_LIGHTNING_FLASH

#ifdef LIGHTNING_FLASH
#if defined IS_IRIS
uniform float lightning_flash_iris;
#define LIGHTNING_FLASH_UNIFORM lightning_flash_iris
#else
uniform float lightning_flash_of;
#define LIGHTNING_FLASH_UNIFORM lightning_flash_of
#endif
#else
#define LIGHTNING_FLASH_UNIFORM 0.0
#endif

const float lightning_flash_intensity = LIGHTNING_FLASH_INTENSITY;

#endif // INCLUDE_MISC_LIGHTNING_FLASH

#include "/lib/util/lodMod.glsl"
#include "/lib/offset/random.glsl"
#include "/lib/util/color.glsl"
#include "/lib/util/encode.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/spaceConversion.glsl"
#include "/lib/light/pcss.glsl"

#ifdef WORLD_OVERWORLD
#include "/lib/atmos/overworld/analytic.glsl"
#define INCLUDE_CLOUDS_READBACK
#include "/lib/atmos/clouds/core.glsl"

#ifdef LOD_MOD_ACTIVE
uniform sampler2D colortex8;
uniform mat4 shadowModelViewInverse;

#include "/lib/atmos/clouds/shadow.glsl"
#endif
#endif

#if defined WORLD_OVERWORLD && defined AERIAL_PERSPECTIVE
// Distance to the fog volume boundary. The froxel bake clamps segments to the
// same ground/top limits, so the lookup must match.
float ap_lookup_fog_distance(vec2 screen_uv) {
    vec2 ndc = screen_uv * 2.0 - 1.0;
    vec4 view_pos = gbufferProjectionInverse * vec4(ndc, 1.0, 1.0);
    vec3 world_dir = normalize(
        mat3(gbufferModelViewInverse) * normalize(view_pos.xyz / view_pos.w)
    );

    float camera_radius = planet_radius + max(eyeAltitude - SEA_LEVEL, 0.0);

    if (dot(vec3(0.0, camera_radius, 0.0), world_dir) < 0.0) {
        return intersect_sphere(
            dot(vec3(0.0, 1.0, 0.0), world_dir),
            camera_radius,
            planet_radius
        ).x;
    }

    if (world_dir.y > 1e-4) {
        return (planet_radius + air_fog_volume_top - camera_radius)
            / world_dir.y;
    }

    return -1.0;
}

vec3 sample_shaft_bilateral(sampler2D shaft_tex, vec2 screen_uv, float center_depth) {
    vec2 low_res = vec2(textureSize(shaft_tex, 0));
    vec2 inv_low_res = rcp(low_res);
    vec2 tex_coord = screen_uv * low_res - 0.5;
    vec2 base = floor(tex_coord);
    vec2 f = fract(tex_coord);

    bool center_is_sky = center_depth >= 0.99999;
    float center_lin = center_is_sky
        ? far
        : screen_to_view_space_depth(gbufferProjectionInverse, center_depth);

    vec3 sum = vec3(0.0);
    float weight_sum = 0.0;

    for (int y = 0; y <= 1; ++y) {
        for (int x = 0; x <= 1; ++x) {
            vec2 sample_uv = clamp(
                (base + vec2(float(x), float(y)) + 0.5) * inv_low_res,
                vec2(0.0),
                vec2(1.0)
            );
            vec3 sample_col = texture(shaft_tex, sample_uv).rgb;
            float sample_depth = texture(depthtex0, sample_uv).x;
            bool sample_is_sky = sample_depth >= 0.99999;

            float bilinear_w = (x == 0 ? (1.0 - f.x) : f.x)
                * (y == 0 ? (1.0 - f.y) : f.y);
            float depth_w;
            if (center_is_sky || sample_is_sky) {
                depth_w = (center_is_sky == sample_is_sky) ? 1.0 : 0.05;
            } else {
                float sample_lin = screen_to_view_space_depth(
                    gbufferProjectionInverse,
                    sample_depth
                );
                float rel_diff = abs(sample_lin - center_lin) / max(center_lin, 1.0);
                depth_w = exp(-rel_diff * 8.0);
            }

            float w = bilinear_w * depth_w;
            sum += sample_col * w;
            weight_sum += w;
        }
    }

    return weight_sum > eps ? (sum / weight_sum) : texture(shaft_tex, screen_uv).rgb;
}
#endif

#ifdef LOD_MOD_ACTIVE
#if !defined INCLUDE_MISC_DISTANT_WATER
#define INCLUDE_MISC_DISTANT_WATER

#include "/lib/brdf/specular.glsl"

#include "/lib/vertex/displacement.glsl"
#include "/lib/util/bicubic.glsl"

vec4 draw_distant_water(
    vec3 position_screen,
    vec3 position_view,
    vec3 position_world,
    vec3 direction_world,
    vec3 flat_normal,
    vec3 tint,
    vec2 light_levels,
    float view_distance,
    float layer_distance
) {
    vec4 water_color = vec4(0.0);

    // Use hardcoded TBN matrix pointing upwards that is the same for LoD water
    // and regular water
    const mat3 tbn
        = mat3(vec3(1.0, 0.0, 0.0), vec3(0.0, 0.0, 1.0), vec3(0.0, 1.0, 0.0));

    // Common fog

    float fog_visibility = common_fog(view_distance, false).a;

    // Cloud shadows

#if defined WORLD_OVERWORLD && defined CLOUD_SHADOWS
    float cloud_shadows
        = get_cloud_shadows(colortex8, position_world - cameraPosition);
#else
    const float cloud_shadows = 1.0;
#endif

    // Water absorption approx (must match gbuffers_water)

#ifdef DISTANT_HORIZONS
    tint.rgb *= 1.45;
#endif

    vec3 biome_water_color = srgb_eotf_inv(tint.rgb) * rec709_to_working_color;
    vec3 absorption_coeff = biome_water_coeff(biome_water_color);

    mat2x3 water_fog = water_fog_simple(
        light_color * cloud_shadows,
        ambient_color,
        absorption_coeff,
        light_levels,
        layer_distance,
        dot(light_dir, direction_world),
        0.0
    );

    float brightness_control = 1.0 - exp(-0.33 * layer_distance);
    brightness_control
        = (1.0 - light_levels.y) + brightness_control * light_levels.y;

    water_color.rgb = water_fog[0] * (1.0 + 6.0 * sqr(water_fog[1]))
        * brightness_control * fog_visibility;
    water_color.a = 1.0 - water_fog[1].x;

    // Get water wave normal

    // Account for 1/8 height difference between water and terrain
    vec3 water_surface_pos = position_world - vec3(0.0, rcp(8.0), 0.0);

    vec3 normal = flat_normal;

#ifdef WATER_WAVES
    if (flat_normal.y > eps) {
        vec2 coord = -(water_surface_pos * tbn).xy;
        normal = tbn
            * get_water_normal(
                     water_surface_pos,
                     flat_normal,
                     coord,
                     vec2(0.0),
                     light_levels.y,
                     false
            );
    }
#endif

    // Specular highlight

#if (defined WORLD_OVERWORLD || defined WORLD_END)
    float NoL = dot(normal, light_dir);
    float NoV = clamp01(dot(normal, -direction_world));
    float LoV = dot(light_dir, -direction_world);
    float halfway_norm = inversesqrt(max(2.0 * LoV + 2.0, eps));
    float NoH = (NoL + NoV) * halfway_norm;
    float LoH = LoV * halfway_norm + halfway_norm;

    water_color.rgb
        += get_specular_highlight(water_material, NoL, NoV, LoV, LoH)
        * light_color * cloud_shadows * fog_visibility;
#endif

    // Specular reflections

#if defined ENVIRONMENT_REFLECTIONS || defined SKY_REFLECTIONS
    mat3 new_tbn = get_tbn_matrix(normal);
    water_color.rgb
        += get_specular_reflections(
               water_material,
               new_tbn,
               position_screen,
               position_view,
               position_world,
               normal,
               flat_normal,
               direction_world,
               direction_world * new_tbn,
               light_levels.y,
               true
           )
        * fog_visibility;
#endif

    // Purkinje shift

    water_color.rgb = purkinje_shift(water_color.rgb, light_levels, sun_dir, eye_skylight);

    return water_color;
}

#endif // INCLUDE_MISC_DISTANT_WATER

#endif



vec3 blend_layers_with_fog(
    vec3 background_color,
    vec4 translucent_color,
    vec3 front_position_world,
    vec3 back_position_world,
    bool is_translucent,
    bool is_sky,
    bool front_is_hand,
    bool back_is_hand
) {
    if (back_is_hand) {
        return background_color * (1.0 - translucent_color.a)
            + translucent_color.rgb;
    }

    // Apply analytic fog behind translucents

#if defined WORLD_OVERWORLD
    if (is_translucent) {
        mat2x3 analytic_fog = air_fog_analytic(
            front_position_world,
            back_position_world,
            is_sky,
            eye_skylight,
            1.0
        );

        background_color = background_color * analytic_fog[1] + analytic_fog[0];
    }
#endif

    return background_color * (1.0 - translucent_color.a)
        + translucent_color.rgb;
}


void main() {
    ivec2 texel = ivec2(gl_FragCoord.xy);

    // Sample textures

    float front_depth = texelFetch(depthtex0, texel, 0).x;
    float back_depth = texelFetch(depthtex1, texel, 0).x;

    vec4 refraction_data = texelFetch(colortex3, texel, 0);
    vec4 translucent_color = texelFetch(colortex13, texel, 0);

    vec3 fog_transmittance = vec3(1.0);
#ifdef VL
    vec3 fog_scattering = vec3(0.0);
#endif

    // LoD mod support

#ifdef LOD_MOD_ACTIVE
    float front_depth_lod = texelFetch(lod_depth_tex, texel, 0).x;
    float back_depth_lod = texelFetch(lod_depth_tex_solid, texel, 0).x;

    bool front_is_lod_terrain = is_lod_terrain(front_depth, front_depth_lod);
    bool back_is_lod_terrain = is_lod_terrain(back_depth, back_depth_lod);

    bool is_translucent_lod = front_depth_lod != back_depth_lod;
#else
#define front_depth_lod front_depth
#define back_depth_lod back_depth
#define front_is_lod_terrain false
#define back_is_lod_terrain false
#define is_translucent_lod false
#endif

    bool is_translucent = front_depth != back_depth;
    bool is_sky = back_depth == 1.0 && back_depth_lod == 1.0;

    // Space conversions

    bool front_is_hand;
    bool back_is_hand;
    fix_hand_depth(front_depth, front_is_hand);
    fix_hand_depth(back_depth, back_is_hand);

    vec3 front_position_screen
        = vec3(uv, front_is_lod_terrain ? front_depth_lod : front_depth);
    vec3 front_position_view = screen_to_view_space(
        front_position_screen,
        true,
        front_is_lod_terrain
    );
    vec3 front_position_scene = view_to_scene_space(front_position_view);
    vec3 front_position_world = front_position_scene + cameraPosition;

    vec3 back_position_screen
        = vec3(uv, back_is_lod_terrain ? back_depth_lod : back_depth);
    vec3 back_position_view
        = screen_to_view_space(back_position_screen, true, back_is_lod_terrain);
    vec3 back_position_world
        = view_to_scene_space(back_position_view) + cameraPosition;

    vec3 direction_world;
    float view_distance;
    length_normalize(
        front_position_scene - gbufferModelViewInverse[3].xyz,
        direction_world,
        view_distance
    );

    // Refraction

    vec2 refracted_uv = uv;
    float layer_dist = abs(view_distance - length(back_position_view));

#ifdef REFRACTIONS
    // The refraction buffer is written by the water pass; this single toggle
    // enables or disables the complete screen-space refraction path.
    bool do_refraction = is_translucent && refraction_data != vec4(0.0);
    if (do_refraction) {
        vec2 normal_tangent = vec2(
            unsplit_2x8(refraction_data.xy) * 2.0 - 1.0,
            unsplit_2x8(refraction_data.zw) * 2.0 - 1.0
        );

        vec2 refract_offset = normal_tangent.xy * rcp(max(view_distance, 1.0))
            * min(layer_dist, 8.0) * (0.1 * REFRACTION_INTENSITY);

        // Fade refraction near screen borders to prevent edge clamping
        float edge_dist = max_of(abs((uv + refract_offset) * 2.0 - 1.0));
        refract_offset *= 1.0 - sqr(smoothstep(0.7, 1.0, edge_dist));

        if (REFRACTION_DISPERSION_INTENSITY > 0.0) {
            // Chromatic dispersion: sample R/G/B at slightly different offsets.
            // Keep this as a runtime constant branch: GLSL #if only accepts
            // integer constant expressions, not this floating-point setting.
            float disp = REFRACTION_DISPERSION_INTENSITY * 0.01;
            // Depth check for each channel
            float depth_r = texture(depthtex1, uv + refract_offset * (1.0 + disp)).x;
            float depth_g = texture(depthtex1, uv + refract_offset).x;
            float depth_b = texture(depthtex1, uv + refract_offset * (1.0 - disp)).x;
            vec2 uv_r = mix(uv + refract_offset * (1.0 + disp), uv, float(depth_r < front_depth));
            vec2 uv_g = mix(uv + refract_offset, uv, float(depth_g < front_depth));
            vec2 uv_b = mix(uv + refract_offset * (1.0 - disp), uv, float(depth_b < front_depth));
            fragment_color = vec3(
                texture(colortex0, uv_r * taau_render_scale).r,
                texture(colortex0, uv_g * taau_render_scale).g,
                texture(colortex0, uv_b * taau_render_scale).b
            );
            // Skip the default fragment_color assignment below.
            refracted_uv = uv; // prevent double-sampling
        } else {
            refracted_uv = uv + refract_offset;
            float depth_refracted = texture(depthtex1, refracted_uv).x;
            refracted_uv = mix(refracted_uv, uv, float(depth_refracted < front_depth));
        }
    }
#endif

#ifdef REFRACTIONS
    if (!(is_translucent && refraction_data != vec4(0.0)
            && REFRACTION_DISPERSION_INTENSITY > 0.0)) {
        fragment_color = texture(colortex0, refracted_uv * taau_render_scale).rgb;
    }
#else
    fragment_color = texture(colortex0, refracted_uv * taau_render_scale).rgb;
#endif
    vec3 original_color = fragment_color;

    // Draw LoD water

#if defined LOD_MOD_ACTIVE
    if (front_depth_lod != back_depth_lod) {
        // if there is a layer of LoD water behind the translucent layer, these
        // will store the position of that layer
        vec3 lod_position_screen = front_position_screen;
        vec3 lod_position_view = front_position_view;
        vec3 lod_position_world = front_position_world;

        // detect whether translucent LoD terrain may be behind the translucent
        // layer
        float z_mc
            = screen_to_view_space_depth(gbufferProjectionInverse, front_depth);
        float z_lod = screen_to_view_space_depth(
            lod_projection_matrix_inverse,
            front_depth_lod
        );

        const float error_margin = 1.0;
        bool lod_behind_translucent
            = z_lod > z_mc + error_margin && back_depth == 1.0;

        if (front_is_lod_terrain || lod_behind_translucent) {
            if (lod_behind_translucent) {
                lod_position_screen = vec3(uv, front_depth_lod);
                lod_position_view = screen_to_view_space(
                    lod_projection_matrix_inverse,
                    lod_position_screen,
                    true
                );
                lod_position_world
                    = view_to_scene_space(lod_position_view) + cameraPosition;
            }

            // Unpack gbuffer data

#ifdef VOXY
            vec4 gbuffer_data = texelFetch(colortex16, texel, 0);
            bool is_water = min_of(gbuffer_data) > eps;
#else
            vec4 gbuffer_data = texelFetch(colortex1, texel, 0);
#endif

            mat4x2 data = mat4x2(
                unpack_unorm_2x8(gbuffer_data.x),
                unpack_unorm_2x8(gbuffer_data.y),
                unpack_unorm_2x8(gbuffer_data.z),
                unpack_unorm_2x8(gbuffer_data.w)
            );

            vec3 tint = vec3(data[0], data[1].x);
            vec3 flat_normal = decode_unit_vector(data[2]);
            vec2 light_levels = data[3];

#ifdef DISTANT_HORIZONS
            uint material_mask = uint(255.0 * data[1].y);
            bool is_water = material_mask == MATERIAL_WATER;
#else
            float water_alpha = data[1].y;
#endif

            if (is_water) { // Water
                vec4 water_color = draw_distant_water(
                    lod_position_screen,
                    lod_position_view,
                    lod_position_world,
                    direction_world,
                    flat_normal,
                    tint,
                    light_levels,
                    length_knowing_direction(
                        cameraPosition - lod_position_world,
                        direction_world
                    ),
                    length_knowing_direction(
                        lod_position_world - back_position_world,
                        direction_world
                    )
                );

#ifdef VOXY
                // Account for darkening by alpha of water surface
                // water_color *= 8.0;
#endif

                fragment_color
                    = fragment_color * (1.0 - water_color.a) + water_color.rgb;
            }

            back_position_world = lod_behind_translucent
                ? lod_position_world
                : back_position_world;
        }
    }
#endif

    // Blend layers

    fragment_color = blend_layers_with_fog(
        fragment_color,
        translucent_color,
        front_position_world,
        back_position_world,
        is_translucent,
        is_sky,
        front_is_hand,
        back_is_hand
    );

    // Border fog

#ifdef BORDER_FOG
    fragment_color = mix(
        original_color,
        fragment_color,
        border_fog(front_position_scene, direction_world)
    );
#endif

    // Blend clouds in front of translucents

#if defined WORLD_OVERWORLD
    float clouds_apparent_distance;
    vec4 clouds_result
        = read_clouds(refracted_uv, clouds_apparent_distance);

    if (is_translucent || is_translucent_lod) {
        if (clouds_apparent_distance < view_distance) {
            fragment_color
                = fragment_color * clouds_result.w + clouds_result.xyz;
        }
    }
#endif

    // Blend fog

#if defined WORLD_OVERWORLD && defined AERIAL_PERSPECTIVE
    if (!is_sky && isEyeInWater != 1) {
        // The froxel volume bakes both physical aerial perspective and the
        // volumetric fog, so it owns the full fog composite.
        mat2x3 aerial_perspective = atmosphere_aerial_perspective(
            uv,
            view_distance,
            ap_lookup_fog_distance(uv)
        );

        // Add half-res shadowed direct light-shaft scattering baked in composite0.
#ifdef VL
        vec3 shaft_scattering = sample_shaft_bilateral(colortex7, uv, front_depth);
        aerial_perspective[0] += shaft_scattering;
#endif

        fragment_color = fragment_color * aerial_perspective[1]
            + aerial_perspective[0];
        fog_transmittance = aerial_perspective[1];
    } else if (!is_sky || isEyeInWater == 1) {
#endif

#ifdef VL
        // No AP (Nether/End/water): volumetric fog owns transmittance.
        fog_transmittance = smooth_filter(colortex6, uv).rgb;
        fog_scattering = smooth_filter(colortex7, uv).rgb;
        fragment_color = fragment_color * fog_transmittance + fog_scattering;
#endif

#if defined WORLD_OVERWORLD && defined AERIAL_PERSPECTIVE
    }
#ifdef VL
    else {
        // Sky with AP + VL: apply biome fog parameters without double-scattering
        // the physical atmosphere already rendered into the sky pass, then add
        // near-field shadowed light shafts computed for sky pixels.
        mat2x3 analytic_fog = air_fog_analytic(
            cameraPosition,
            front_position_world,
            true,
            eye_skylight,
            1.0
        );
        vec3 shaft_scattering = sample_shaft_bilateral(colortex7, uv, front_depth);

        fragment_color = fragment_color * analytic_fog[1] + analytic_fog[0] + shaft_scattering;
        fog_transmittance = analytic_fog[1];
    }
#endif
#endif

#ifdef BLOOMY_FOG
#ifdef VL
    bloomy_fog
        = clamp01(dot(fog_transmittance, vec3(luminance_weights_rec2020)));
    bloomy_fog = isEyeInWater == 1.0 ? sqrt(bloomy_fog) : bloomy_fog;
#endif
#endif

#if !defined VL
    // Analytic fog

    if (isEyeInWater == 1) {
        // Underwater fog
        float LoV = dot(direction_world, light_dir);

        mat2x3 analytic_fog = water_fog_simple(
            light_color,
            ambient_color,
            water_absorption_coeff,
            vec2(0.0, eye_skylight),
            view_distance,
            LoV,
            15.0 * eye_skylight
        );

        fragment_color *= analytic_fog[1];
        fragment_color += analytic_fog[0];

#ifdef BLOOMY_FOG
        bloomy_fog = sqrt(clamp01(dot(analytic_fog[1], vec3(0.33))));
#endif
    } else {
#if defined WORLD_OVERWORLD
        // Overworld fog

        mat2x3 analytic_fog = air_fog_analytic(
            cameraPosition,
            front_position_world,
            is_sky,
            eye_skylight,
            1.0
        );

        fragment_color *= analytic_fog[1];
        fragment_color += analytic_fog[0];

#ifdef BLOOMY_FOG
        bloomy_fog
            = clamp01(dot(analytic_fog[1], vec3(luminance_weights_rec2020)));
#endif
#else
#ifdef BLOOMY_FOG
        bloomy_fog = 1.0;
#endif
#endif
    }
#endif

#ifdef BLOOMY_FOG
#if defined WORLD_NETHER
    bloomy_fog
        = spherical_fog(
              view_distance,
              nether_fog_start,
              nether_bloomy_fog_density
          ) * 0.33
        + 0.67;
#elif defined WORLD_END
    bloomy_fog = bloomy_fog * 0.5 + 0.5;
#endif
#endif
}
