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

#if !defined INCLUDE_ATMOS_SKY
#define INCLUDE_ATMOS_SKY

#include "/lib/util/color.glsl"
#include "/lib/util/dither.glsl"
#include "/lib/util/math.glsl"
#include "/lib/offset/random.glsl"

#if !defined INCLUDE_SKY_STARS
#define INCLUDE_SKY_STARS

// Stars based on https://www.shadertoy.com/view/Md2SR3

vec3 unstable_star_field(vec2 coord, float star_threshold) {
    const float min_temp = 4500.0;
    const float max_temp = 8500.0;

    vec4 noise = hash4(coord);

    float star = linear_step(star_threshold, 1.0, noise.x);
    star = pow16(star) * STARS_INTENSITY;

    float temp = mix(min_temp, max_temp, noise.y);
    vec3 color = blackbody(temp);

    const float twinkle_speed = 2.0;
    float twinkle_amount = noise.z;
    float twinkle_offset = tau * noise.w;
    star *= 1.0
        - twinkle_amount
            * cos(frameTimeCounter * twinkle_speed + twinkle_offset);

    return star * color;
}

// Stabilizes the star field by sampling at the four neighboring integer
// coordinates and interpolating
vec3 stable_star_field(vec2 coord, float star_threshold) {
    coord = abs(coord) + 33.3 * step(0.0, coord);
    vec2 i, f = modf(coord, i);

    f.x = cubic_smooth(f.x);
    f.y = cubic_smooth(f.y);

    return unstable_star_field(i + vec2(0.0, 0.0), star_threshold) * (1.0 - f.x)
        * (1.0 - f.y)
        + unstable_star_field(i + vec2(1.0, 0.0), star_threshold) * f.x
        * (1.0 - f.y)
        + unstable_star_field(i + vec2(0.0, 1.0), star_threshold) * f.y
        * (1.0 - f.x)
        + unstable_star_field(i + vec2(1.0, 1.0), star_threshold) * f.x * f.y;
}

vec3 draw_stars(vec3 ray_dir, float galaxy_luminance) {
    // Adjust star threshold so that brightest stars appear first
#if defined WORLD_OVERWORLD
    float star_threshold = 1.0
        - 0.05 * STARS_COVERAGE * smoothstep(-0.2, 0.05, -sun_dir.y)
        - 0.5 * cube(galaxy_luminance);
#else
    float star_threshold = 1.0 - 0.008 * STARS_COVERAGE;
#endif

    // Project ray direction onto the plane
    vec2 coord = ray_dir.xy * rcp(abs(ray_dir.z) + length(ray_dir.xy) + 1e-6)
        + 41.21 * sign(ray_dir.z);
    coord *= 600.0;

    return stable_star_field(coord, star_threshold);
}

#endif // INCLUDE_SKY_STARS

//----------------------------------------------------------------------------//
#if defined WORLD_OVERWORLD

#include "/lib/light/colors.glsl"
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

#include "/lib/atmos/air/atmosphere.glsl"
#include "/lib/atmos/projection.glsl"
#if !defined INCLUDE_SKY_RAINBOW
#define INCLUDE_SKY_RAINBOW

#include "/lib/util/color.glsl"
#include "/lib/util/math.glsl"

// Colours of the rainbow, specified in CIE LAB
const vec3[] rainbow_colors_lab = vec3[](
    // Black (padding)
    vec3(0.0, 0.0, 0.0),
    // Red
    vec3(1.9204079259259252, 8.615652850435307, 3.034993236839206),
    // Orange
    vec3(5.150595481481478, 2.0166722671075, 7.751801674224828),
    // Yellow
    vec3(8.374896406590196, -4.55693490912186, 12.458460748771072),
    // Green
    vec3(6.460375111111109, -13.197961166655613, 9.433616874771245),
    // Blue
    vec3(2.5902924592592598, 0.6233705627450292, -9.638464531481834),
    // Indigo
    vec3(0.6521799259259282, 4.582758912741708, -12.47089864973529),
    // Violet
    vec3(2.57258785185185, 13.19841176317703, -9.435757721780169),
    // Black (padding)
    vec3(0.0, 0.0, 0.0)
);

const float first_rainbow_middle_angle = 42.0 * degree;
const float first_rainbow_thickness = 4.0 * degree;
const float second_rainbow_middle_angle = 47.0 * degree;
const float second_rainbow_thickness = 3.0 * degree;
const float rainbow_start_distance = 500.0;
const float rainbow_end_distance = 600.0;

vec3 draw_single_rainbow(float view_angle, float start_angle, float end_angle) {
    float rainbow_progress
        = linear_step_unclamped(start_angle, end_angle, view_angle);

    if (clamp01(rainbow_progress) != rainbow_progress) {
        return vec3(0.0);
    }

    float color_position
        = rainbow_progress * float(rainbow_colors_lab.length() - 1);
    int color_index = min(
        int(floor(color_position)),
        rainbow_colors_lab.length() - 2
    );
    float color_blend = clamp01(color_position - float(color_index));

    vec3 rainbow_color_lab = mix(
        rainbow_colors_lab[color_index],
        rainbow_colors_lab[color_index + 1],
        color_blend
    );
    vec3 rainbow_color = max0(lab_to_xyz(rainbow_color_lab) * xyz_to_rec2020);
    float rainbow_intensity
        = rainbow_progress - rainbow_progress * dampen(rainbow_progress);

    return rainbow_color * rainbow_intensity;
}

vec3 draw_rainbows(
    vec3 fragment_color,
    vec3 direction_world,
    float view_distance
) {
#ifndef RAINBOWS
    return fragment_color;
#endif

    if (rainbow_amount < eps) {
        return fragment_color;
    }

    float rainbow_angle = fast_acos(clamp01(-dot(direction_world, light_dir)));

    vec3 first_rainbow = draw_single_rainbow(
        rainbow_angle,
        first_rainbow_middle_angle + first_rainbow_thickness * 0.5,
        first_rainbow_middle_angle - first_rainbow_thickness * 0.5
    );

    vec3 second_rainbow = draw_single_rainbow(
        rainbow_angle,
        second_rainbow_middle_angle - second_rainbow_thickness * 0.5,
        second_rainbow_middle_angle + second_rainbow_thickness * 0.5
    );

    // Real atmospheric transmittance from the camera toward the rainbow, so
    // it reddens and dims with the actual time-of-day atmosphere.
    vec3 rainbow_transmittance = atmosphere_transmittance(
        vec3(0.0, atmosphere_view_height(eyeAltitude), 0.0),
        direction_world
    );

    vec3 rainbow_color = light_color * 0.1
        * (3.0 * first_rainbow + 0.5 * second_rainbow)
        * sqr(rainbow_transmittance);
    float rainbow_fade = rainbow_amount
        * smoothstep(rainbow_start_distance,
                     rainbow_end_distance,
                     view_distance)
        * smoothstep(0.0, 0.05, direction_world.y);
    ;

    // Rainbows remains toggleable; their intensity is fixed.
    const float rainbow_intensity = 1.0;
    return fragment_color + rainbow_color * rainbow_fade * rainbow_intensity;
}

#endif // INCLUDE_SKY_RAINBOW



#include "/lib/util/math.glsl"

#if defined PROGRAM_DEFERRED0
#include "/lib/atmos/clouds/common.glsl"
#include "/lib/atmos/clouds/shadow.glsl"

#endif

const float sun_luminance = rcp(
    cone_angle_to_solid_angle(sun_angular_radius)
); // luminance of sun disk
const float moon_luminance = 10.0; // luminance of moon disk

vec3 draw_sun(vec3 ray_dir) {
    float nu = dot(ray_dir, sun_dir);

    // Limb darkening model from
    // http://www.physics.hmc.edu/faculty/esin/a101/limbdarkening.pdf
    const vec3 alpha = vec3(0.429, 0.522, 0.614);
    // Normalized disc position: 1 at the sun's center, 0 at its edge
    float center_to_edge = max0(1.0 - fast_acos(nu) * rcp(sun_angular_radius));
    if (center_to_edge <= 0.0) {
        return vec3(0.0);
    }
    vec3 limb_darkening
        = pow(vec3(1.0 - sqr(1.0 - center_to_edge)), 0.5 * alpha);

    return sun_luminance * sun_color * limb_darkening;
}

vec4 draw_moon(vec3 ray_dir) {
    const float angle = 0.7;
    const mat2 rot = mat2(cos(angle), sin(angle), -sin(angle), cos(angle));

    const vec3 lit_color
        = vec3(MOON_R, MOON_G <= 0.03 ? 0.0 : MOON_G - 0.03, MOON_B);
    const vec3 glow_color
        = vec3(MOON_R <= 0.05 ? 0.0 : MOON_R - 0.05, MOON_G, MOON_B);

    // Cut out the moon disc.
    float MoV = dot(ray_dir, moon_dir);
    if (MoV < cos(moon_angular_radius)) {
        return vec4(0.0);
    }

    // Find distance from center to edge.
    float dist = clamp01(fast_acos(MoV) / moon_angular_radius);

    // Transform the coordinate space such that z is parallel to moon_dir
    vec3 tangent = stable_tangent(moon_dir);
    vec3 bitangent = normalize_safe(cross(tangent, moon_dir));
    mat3 tbn = mat3(tangent, bitangent, moon_dir);

    // View ray offset from the moon direction, used as moon noise coordinates
    vec2 offset = ((ray_dir - moon_dir) * tbn).xy;
    offset = fract(offset + 0.5);

    vec3 noise = texture(noisetex, 2.0 * offset).xyz;
    float moon_texture
        = pow1d5(noise.x) * 0.75 + 0.6 * cube(noise.y) - 0.1 * noise.z;

    // Find the distance to the moon if it were 1 unit away, and its normal.
    float moon_dist
        = intersect_sphere(-moon_dir, ray_dir, moon_angular_radius).x;
    vec3 moon_normal = normalize(ray_dir * moon_dist - moon_dir);

    // Keep the phase light fixed in the moon's local tangent frame.
    // A ray-relative light direction changes across the disc and distorts the terminator.
    float light_angle = 0.125 * tau * float(moonPhase);
    vec3 moon_light_dir = cos(light_angle) * -moon_dir
        + sin(light_angle) * tangent;
    float moon_shadow = dampen(max0(dot(moon_normal, moon_light_dir)));

    float edge_glow = sqr(sqr(sqr(dist)));

    vec3 color = max(moon_shadow * lit_color * (1.0 + 4.0 * edge_glow),
                     0.5 * glow_color * (0.1 + 0.1 * edge_glow))
        * (0.2 + 0.8 * moon_texture);
    color = moon_luminance * sqr(color);
    return vec4(color, 1.0);
}

#ifdef GALAXY
uniform sampler2D galaxy_sampler;

vec3 draw_galaxy(vec3 ray_dir, out float galaxy_luminance) {
    const vec3 galaxy_tint = vec3(0.75, 0.66, 1.0) * GALAXY_INTENSITY;

    float galaxy_intensity = 0.05 + 1.0 * linear_step(-0.1, 0.25, -sun_dir.y);

    float lon = atan(ray_dir.x, ray_dir.z);
    float lat = fast_acos(-ray_dir.y);

    vec3 galaxy
        = texture(galaxy_sampler, vec2(lon * rcp(tau) + 0.5, lat * rcp(pi)))
              .rgb;

    galaxy = srgb_eotf_inv(galaxy) * rec709_to_working_color;

    galaxy *= galaxy_intensity * galaxy_tint;

    galaxy_luminance = dot(galaxy, luminance_weights_rec2020);

    galaxy = mix(vec3(galaxy_luminance), galaxy, 2.0);

    return max0(galaxy);
}
#endif

vec3 draw_sky(
    vec3 ray_dir,
    vec3 atmosphere,
    vec4 clouds_result,
    float clouds_apparent_distance
) {
    vec3 sky = vec3(0.0);

#if defined SHADOW
    // Trick to make stars rotate with sun and moon
    mat3 rot = (sunAngle < 0.5)
        ? mat3(shadowModelViewInverse)
        : mat3(
              -shadowModelViewInverse[0].xyz,
              shadowModelViewInverse[1].xyz,
              -shadowModelViewInverse[2].xyz
          );

    vec3 celestial_dir = ray_dir * rot;
#else
    vec3 celestial_dir = ray_dir;
#endif

    // Galaxy

#ifdef GALAXY
    float galaxy_luminance;
    sky += draw_galaxy(celestial_dir, galaxy_luminance);
#else
    const float galaxy_luminance = 0.0;
#endif

    // Sun, moon stars

#if defined PROGRAM_DEFERRED4
    vec3 skytextured_output
        = texelFetch(colortex0, ivec2(gl_FragCoord.xy), 0).rgb;
    sky += skytextured_output;

#ifdef STARS
    // Stars
    float stars_visibility
        = clamp01(1.0 - dot(skytextured_output, vec3(0.33) * 256.0));
    sky += draw_stars(celestial_dir, galaxy_luminance) * stars_visibility;
#endif

    // Shader sun
    sky += draw_sun(ray_dir);

    // Shader moon — atmospheric transmittance is applied to sky below.
    vec4 moon = draw_moon(ray_dir);
    sky *= 1.0 - moon.a;
    sky += moon.rgb;
#endif

    // Atmosphere

    sky *= atmosphere_transmittance(
               ray_dir.y,
               atmosphere_view_height(eyeAltitude)
           )
        * (1.0 - rainStrength);
    sky += atmosphere;


    // Clouds and crepuscular rays

    sky *= clouds_result.a; // Transmittance
    sky += clouds_result.rgb; // Scattering

    // Rainbow

    sky = draw_rainbows(
        sky,
        ray_dir,
        mix(clouds_apparent_distance,
            1e6,
            linear_step(1.0, 0.95, clouds_result.w))
    );

#if !defined RENDER_BELOW_HORIZON && !defined PLANET_SURFACE_PROXY
    // Below-horizon sky is sampled from the horizon band, which reads greyer
    // than the upper sky. Ramp in a saturation boost so it stays blue.
    // Fade the blue boost out as the sun sets; at night the horizon band is
    // already dark and the boost would pop as an unrelated blue flash.
    float below_horizon = (1.0 - smoothstep(-0.20, -0.01, ray_dir.y))
        * smoothstep(-0.10, 0.20, sun_dir.y);
    vec3 grey_sky = vec3(dot(sky, luminance_weights_rec2020));
    // The 1.4 extrapolation can push weak channels negative in rain/desaturated
    // skies; clamp so the below-horizon band can never turn black.
    vec3 below_sky = max0(mix(grey_sky, sky, 1.4));
    below_sky.b *= 1.05;
    sky = mix(sky, below_sky, below_horizon);
#endif

    // Cave sky fix

#if !defined PROGRAM_DEFERRED0
    // Fade lower part of sky into cave fog color when underground so that the
    // sky isn't visible beyond the render distance
    float underground_sky_fade
        = biome_cave * smoothstep(-0.1, 0.1, 0.4 - ray_dir.y);
    sky = mix(sky, vec3(0.0), underground_sky_fade);
#endif

    return sky;
}

#if defined PROGRAM_DEFERRED0
vec4 get_clouds_result(
    vec3 ray_dir,
    vec3 clear_sky,
    out float clouds_apparent_distance
) {
    clouds_apparent_distance = 1e6;

    ivec2 texel = ivec2(gl_FragCoord.xy);
    texel.x = texel.x % (sky_map_res.x - 4);

    float dither = interleaved_gradient_noise(vec2(texel));

    // Clouds

    const vec3 air_viewer_pos = vec3(0.0, planet_radius, 0.0);
    CloudsResult result
        = draw_clouds(air_viewer_pos, ray_dir, clear_sky, -1.0, dither);

    // Lightning flash
    result.scattering.rgb += LIGHTNING_FLASH_UNIFORM * lightning_flash_intensity
        * result.scattering.a;

    clouds_apparent_distance = result.apparent_distance;

    // Cloud scattering and transmittance

    vec4 clouds_result = vec4(
        result.scattering.xyz,
        result.transmittance
    );

    // Crepuscular rays
#ifdef CREPUSCULAR_RAYS
    vec4 crepuscular_rays
        = draw_crepuscular_rays(colortex8, ray_dir, false, 0.5);
    clouds_result *= crepuscular_rays.w;
    clouds_result.rgb += crepuscular_rays.xyz;
#endif



    return clouds_result;
}

vec3 draw_sky(vec3 ray_dir, float view_height) {
    vec3 atmosphere = atmosphere_scattering(
        ray_dir,
        sun_color,
        sun_dir,
        moon_color,
        moon_dir,
        view_height
    );
    float clouds_apparent_distance;
    vec4 clouds_result
        = get_clouds_result(ray_dir, atmosphere, clouds_apparent_distance);
    return draw_sky(
        ray_dir,
        atmosphere,
        clouds_result,
        clouds_apparent_distance
    );
}
#endif

//----------------------------------------------------------------------------//
#elif defined WORLD_NETHER

vec3 draw_sky(vec3 ray_dir) { return ambient_color; }

//----------------------------------------------------------------------------//
#elif defined WORLD_END

#include "/lib/atmos/air/atmosphere.glsl"

const float sun_solid_angle = cone_angle_to_solid_angle(sun_angular_radius);
const vec3 end_sun_color = vec3(1.0, 0.5, 0.25);

vec3 draw_sun(vec3 ray_dir) {
    float nu = dot(ray_dir, sun_dir);
    float r = fast_acos(nu);

    // Sun disk

    vec3 sun_disk = vec3(r < sun_angular_radius);

    // Solar flare effect

    // Transform the coordinate space such that z is parallel to sun_dir
    vec3 tangent = stable_tangent(sun_dir);
    vec3 bitangent = normalize_safe(cross(tangent, sun_dir));
    mat3 rot = mat3(tangent, bitangent, sun_dir);

    // Vector from ray dir to sun dir
    vec2 q = ((ray_dir - sun_dir) * rot).xy;

    float theta = fract(
        linear_step(-pi, pi, atan(q.y, q.x)) + 0.015 * frameTimeCounter
        - 0.33 * r
    );

    float flare
        = texture(noisetex, vec2(theta, r - 0.025 * frameTimeCounter)).x;
    flare = pow5(flare) * exp(-25.0 * (r - sun_angular_radius));
    flare = r < sun_angular_radius ? 0.0 : flare;

    return end_sun_color * rcp(sun_solid_angle) * max0(sun_disk + 0.1 * flare);
}

vec3 draw_sky(vec3 ray_dir) {
    // Sky gradient

    float up_gradient
        = linear_step(0.0, 0.4, ray_dir.y) + linear_step(0.1, 0.8, -ray_dir.y);
    vec3 sky = ambient_color * mix(0.1, 0.04, up_gradient);
    float mie_phase = cornette_shanks_phase(dot(ray_dir, sun_dir), AIR_FOG_MIE_SKY_ANISOTROPY);
    sky += 0.1 * (ambient_color + 0.5 * end_sun_color) * mie_phase;

#if defined PROGRAM_DEFERRED4
    // Sun

#ifdef END_SUN_EFFECT
    sky += draw_sun(ray_dir);
#endif

    // Stars

    vec3 stars_fade
        = exp2(-0.1 * max0(1.0 - ray_dir.y) / max(ambient_color, eps))
        * linear_step(-0.2, 0.0, ray_dir.y);
    sky += draw_stars(ray_dir, 0.0).xzy * stars_fade;
#endif

    return sky;
}

#endif

#endif // INCLUDE_ATMOS_SKY
