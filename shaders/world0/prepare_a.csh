#version 430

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

#define WORLD_OVERWORLD
#define PROGRAM_PREPARE
uniform vec3 sun_dir;
uniform vec3 moon_dir;
uniform float sunAngle;
uniform float time_sunrise;
uniform float time_sunset;
uniform float moon_phase_brightness;

#include "/lib/global.glsl"
#include "/lib/util/color.glsl"
#include "/lib/atmos/air/constants.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/phaseFunctions.glsl"

float get_sun_exposure() {
    const float base_scale = 7.0 * SUN_I;
    float blue_hour
        = linear_step(0.05, 1.0, exp(-190.0 * sqr(sun_dir.y + 0.09604)));
    float daytime_mul
        = 1.0 + 0.5 * (time_sunset + time_sunrise) + 40.0 * blue_hour;
    return base_scale * daytime_mul;
}

vec3 get_sun_tint() {
    float blue_hour
        = linear_step(0.05, 1.0, exp(-190.0 * sqr(sun_dir.y + 0.09604)));
    vec3 morning_evening_tint = vec3(1.05, 0.84, 0.93) * 1.2;
    morning_evening_tint = mix(
        vec3(1.0), morning_evening_tint, sqr(pulse(sun_dir.y, 0.17, 0.40))
    );
    vec3 blue_hour_tint = vec3(0.95, 0.80, 1.0);
    blue_hour_tint = mix(vec3(1.0), blue_hour_tint, blue_hour);
    const vec3 tint_morning = from_srgb(vec3(SUN_MR, SUN_MG, SUN_MB));
    const vec3 tint_noon = from_srgb(vec3(SUN_NR, SUN_NG, SUN_NB));
    const vec3 tint_evening = from_srgb(vec3(SUN_ER, SUN_EG, SUN_EB));
    vec3 user_tint = mix(tint_noon, tint_morning, time_sunrise);
    user_tint = mix(user_tint, tint_evening, time_sunset);
    return morning_evening_tint * blue_hour_tint * user_tint;
}

float get_moon_exposure() {
    const float base_scale = 0.66 * MOON_I;
    float time_boost = 1.0 + 0.33 * rcp(clamp01(1.25 * max(-sun_dir.y, 0.1)));
    return base_scale * moon_phase_brightness * time_boost;
}

vec3 get_moon_tint() {
    return from_srgb(vec3(MOON_R, MOON_G, MOON_B));
}

vec3 get_sun_light_color() { return get_sun_exposure() * get_sun_tint(); }
vec3 get_moon_light_color() { return get_moon_exposure() * get_moon_tint(); }


layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;
// Iris parses workGroups as literal integers (Integer.parseInt), so these
// must be hardcoded. Keep in sync with AERIAL_PERSPECTIVE_RES (48) and
// AERIAL_PERSPECTIVE_SLICES (32): ceil(48 / 8) = 6 per XY axis.
const ivec3 workGroups = ivec3(6, 6, 32);

layout(rgba16f) writeonly uniform image3D atmosphere_aerial_perspective_lut;

uniform sampler2D atmosphere_transmittance_lut_sampler;
uniform sampler2D atmosphere_multiple_scattering_lut_sampler;
uniform sampler2D colortex4; // sky map: sky colour / SH skylight

uniform float eyeAltitude;
uniform int moonPhase;

// ---------- Volumetric fog bake ----------

uniform sampler2D noisetex;

uniform vec3 cameraPosition;
uniform vec3 light_dir;
uniform float near;
uniform float far;
uniform vec2 taa_offset;

uniform float rainStrength;
uniform float wetness;
uniform float frameTimeCounter;
uniform float world_age;
uniform int worldDay;
uniform float time_noon;
uniform float time_midnight;

uniform float biome_temperate;
uniform float biome_arid;
uniform float biome_snowy;
uniform float biome_taiga;
uniform float biome_jungle;
uniform float biome_swamp;
uniform float biome_may_rain;
uniform float biome_may_snow;
uniform float biome_temperature;
uniform float biome_humidity;
uniform float desert_sandstorm;

uniform float eye_skylight;
uniform float blindness;
uniform float darknessFactor;

uniform mat4 gbufferProjection;
uniform mat4 gbufferProjectionInverse;
uniform mat4 gbufferModelView;
uniform mat4 gbufferModelViewInverse;

#include "/lib/util/math.glsl"
#include "/lib/util/spaceConversion.glsl"
#include "/lib/atmos/overworld/density.glsl"
#define INCLUDE_WEATHER_CLOUDS
#define INCLUDE_WEATHER_RAINBOW
#include "/lib/atmos/overworld/weather.glsl"
#include "/lib/light/pcss.glsl"

const int AP_RES = AERIAL_PERSPECTIVE_RES;
const int AP_SLICES = AERIAL_PERSPECTIVE_SLICES;
const float AP_MAX_DEPTH = AERIAL_PERSPECTIVE_MAX_DISTANCE;

const ivec2 AP_TRANSMITTANCE_RES = ivec2(512, 128);
const ivec2 AP_MULTI_SCATTER_RES = ivec2(32, 32);

const float AP_EXTINCTION_EPS = 1e-15;
const float AP_SURFACE_OFFSET = 10.0;
const float AP_ALTITUDE_OFFSET = 0.01;

const float AP_PLANET_RADIUS = 6371e3;
const float AP_INNER_RADIUS = AP_PLANET_RADIUS - 1e3;
const float AP_OUTER_RADIUS = AP_PLANET_RADIUS + 110e3;
const float AP_RAYLEIGH_SCALE_HEIGHT = 8.4e3;
const float AP_MIE_SCALE_HEIGHT = 1.25e3;
const float AP_MIE_ALBEDO = 0.9;
const float AP_SUN_ANGULAR_RADIUS = SUN_ANGULAR_RADIUS * degree;
const float AP_MOON_ANGULAR_RADIUS = MOON_ANGULAR_RADIUS * degree;

const vec3 AP_RAYLEIGH_COEFFICIENT
    = vec3(8.059375432e-06, 1.671209429e-05, 4.080133294e-05)
        * rec709_to_rec2020;
const vec3 AP_MIE_COEFFICIENT
    = vec3(1.666442358e-06, 1.812685127e-06, 1.958927896e-06)
        * rec709_to_rec2020;
const vec3 AP_OZONE_COEFFICIENT
    = vec3(8.304280072e-07, 1.314911970e-06, 5.440679729e-08)
        * rec709_to_rec2020
        * vec3(OZONE_COLOR_R, OZONE_COLOR_G, OZONE_COLOR_B);

float ap_ozone_density(float altitude_km) {
    return atmos_ozone_density(altitude_km);
}

vec3 ap_density(float radius) {
    float altitude = max(radius - AP_PLANET_RADIUS, 0.0);
    vec2 rayleigh_mie = exp(
        -altitude / vec2(AP_RAYLEIGH_SCALE_HEIGHT, AP_MIE_SCALE_HEIGHT)
    );
    return vec3(rayleigh_mie, ap_ozone_density(altitude * 1e-3));
}

vec3 ap_extinction(vec3 density) {
    return AP_RAYLEIGH_COEFFICIENT * density.x
        + AP_MIE_COEFFICIENT * density.y
        + AP_OZONE_COEFFICIENT * density.z;
}

vec3 ap_mie_phase_sun(float nu) {
    float r = nvidia_phase_area(nu, 0.85, 1.0, AP_SUN_ANGULAR_RADIUS);
    float g = nvidia_phase_area(nu, 0.86, 1.0, AP_SUN_ANGULAR_RADIUS);
    float b = nvidia_phase_area(nu, 0.87, 1.0, AP_SUN_ANGULAR_RADIUS);
    return vec3(r, g, b) * 0.2;
}

vec3 ap_mie_phase_moon(float nu) {
    float moon_intensity = 1.02;

    float t = float(moonPhase) / 4.0;
    t = t > 1.0 ? 2.0 - t : t;
    t = sqr(1.0 - t) * 0.04 + 0.96;

    float radius = 2.0 * AP_MOON_ANGULAR_RADIUS;
    float r = nvidia_phase_area(nu, 0.895 * t, 1.0, radius);
    float g = nvidia_phase_area(nu, 0.90 * t, 1.0, radius);
    float b = nvidia_phase_area(nu, 0.905 * t, 1.0, radius);
    return vec3(r, g, b) * moon_intensity;
}

vec3 ap_transmittance_to_light(vec3 position, vec3 light_dir) {
    float r = length(position);
    float mu = dot(position / r, light_dir);

    if (intersect_sphere(mu, r, AP_PLANET_RADIUS).x >= 0.0) {
        return vec3(0.0);
    }

    const float H = sqrt(
        max(AP_OUTER_RADIUS * AP_OUTER_RADIUS
            - AP_INNER_RADIUS * AP_INNER_RADIUS, 0.0)
    );
    float rho = sqrt(max(r * r - AP_INNER_RADIUS * AP_INNER_RADIUS, 0.0));
    float d = intersect_sphere(mu, r, AP_OUTER_RADIUS).y;
    float d_min = AP_OUTER_RADIUS - r;
    float d_max = rho + H;

    vec2 uv = vec2(
        get_uv_from_unit_range(
            clamp((d - d_min) / max(d_max - d_min, eps), 0.0, 1.0),
            AP_TRANSMITTANCE_RES.x
        ),
        get_uv_from_unit_range(clamp(rho / max(H, eps), 0.0, 1.0),
            AP_TRANSMITTANCE_RES.y)
    );
    return textureLod(atmosphere_transmittance_lut_sampler, uv, 0.0).rgb;
}

float ap_earth_shadow(vec3 position, vec3 light_dir) {
    vec3 up = normalize(position);
    vec2 roots = intersect_sphere(
        position + up * AP_SURFACE_OFFSET,
        light_dir,
        AP_PLANET_RADIUS
    );
    return roots.x >= 0.0 ? 0.0 : 1.0;
}

struct FogPhase {
    vec3 rayleigh;
    float mie;
    float mist;
};

FogPhase ap_fog_phase(float nu, float angular_radius) {
    const float geometric = 1.0 + 0.5 + 0.25 + 0.125;

    FogPhase phase;
    phase.rayleigh = rayleigh_phase(nu) * geometric;
    phase.mist = cornette_shanks_phase(nu, AIR_FOG_MIST_ANISOTROPY) * geometric;

    phase.mie = 0.0;
    float amount = 1.0;
    float anisotropy = 1.0;
    for (int i = 0; i < 4; ++i) {
        phase.mie += amount * nvidia_phase_area(
            nu,
            AIR_FOG_MIE_ANISOTROPY * anisotropy,
            1.0,
            angular_radius
        );
        amount *= 0.5;
        anisotropy *= 0.7;
    }
    return phase;
}

void ap_integrate(
    vec3 world_position,
    vec3 world_direction,
    float t_max,
    float step_count,
    vec3 sun_color,
    vec3 moon_color,
    OverworldFogParameters fog_params,
    vec3 ambient_tint,
    out vec3 luminance,
    out float opacity
) {
    luminance = vec3(0.0);
    opacity = 0.0;
    if (t_max <= 0.0) {
        return;
    }

    float nu_sun = dot(world_direction, sun_dir);
    float nu_moon = dot(world_direction, moon_dir);
    vec3 rayleigh_ph_sun = rayleigh_phase(nu_sun);
    vec3 rayleigh_ph_moon = rayleigh_phase(nu_moon);
    vec3 mie_ph_sun = ap_mie_phase_sun(nu_sun);
    vec3 mie_ph_moon = ap_mie_phase_moon(nu_moon);

    FogPhase fog_ph_sun = ap_fog_phase(nu_sun, AP_SUN_ANGULAR_RADIUS);

    // Broaden the moon's fog lobe so the 32x32 screen-space LUT can resolve it;
    // a razor-thin lobe aliases into camera-moving bands. The sky lobe is unchanged.
    FogPhase fog_ph_moon = ap_fog_phase(
        nu_moon,
        max(AP_MOON_ANGULAR_RADIUS * 4.0, 0.10)
    );

    float evening_glow
        = 0.75 * linear_step(0.05, 1.0, exp(-300.0 * sqr(sun_dir.y + 0.02)));

    float sun_visibility = smoothstep(-0.05, 0.15, sun_dir.y);
    float moon_visibility = 1.0 - sun_visibility;

    vec3 throughput = vec3(1.0);
    vec3 L = vec3(0.0);

    float dt = t_max / step_count;

    for (int i = 0; i < int(step_count); ++i) {
        float t = (float(i) + 0.5) * dt;

        vec3 position = world_position + world_direction * t;
        vec3 fog_position = cameraPosition + world_direction * t;

        vec3 density = ap_density(length(position));
        vec3 extinction = ap_extinction(density);

#ifdef VL
        vec4 fog_density = air_fog_density(fog_position);
        vec3 fog_rlh = fog_params.rayleigh_scattering_coeff * fog_density.x;
        vec3 fog_mie = fog_params.mie_scattering_coeff * fog_density.y;
        vec3 fog_mist = fog_params.mist_scattering_coeff * fog_density.z;
        extinction += fog_params.rayleigh_scattering_coeff * fog_density.x
            + fog_params.mie_extinction_coeff * fog_density.y
            + fog_params.mist_extinction_coeff * fog_density.z
            + fog_params.ozone_extinction_coeff * fog_density.w;
#endif

        vec3 step_transmittance = exp(-extinction * dt);

        vec3 t_sun = ap_transmittance_to_light(position, sun_dir);
        vec3 t_moon = ap_transmittance_to_light(position, moon_dir);
        float shadow_sun = ap_earth_shadow(position, sun_dir);
        float shadow_moon = ap_earth_shadow(position, moon_dir);

        vec3 source_sun = sun_color * sun_visibility * shadow_sun * t_sun
            * (AP_RAYLEIGH_COEFFICIENT * density.x * rayleigh_ph_sun
               + AP_MIE_ALBEDO * AP_MIE_COEFFICIENT * density.y * mie_ph_sun);
        vec3 source_moon = moon_color * moon_visibility * shadow_moon * t_moon
            * (AP_RAYLEIGH_COEFFICIENT * density.x * rayleigh_ph_moon
               + AP_MIE_ALBEDO * AP_MIE_COEFFICIENT * density.y * mie_ph_moon);

#ifdef VL
        vec3 mist_transmittance = vec3(1.0);
#ifdef AIR_FOG_MIST_ADVANCED_SHADING
        if (fog_density.z > eps) {
            mist_transmittance = mist_light_transmittance(
                fog_position, fog_params.mist_extinction_coeff
            );
        }
#endif

        // Mist-to-light transmittance only attenuates light that actually
        // travelled through the mist; Rayleigh/Mie fog light is independent.
        vec3 fog_direct_sun = (
            fog_rlh * fog_ph_sun.rayleigh
            + fog_mie * fog_ph_sun.mie
            + fog_mist * fog_ph_sun.mist * mist_transmittance
        );
        vec3 fog_direct_moon = (
            fog_rlh * fog_ph_moon.rayleigh
            + fog_mie * fog_ph_moon.mie
            + fog_mist * fog_ph_moon.mist * mist_transmittance
        );

        vec3 fog_ambient = (fog_rlh + fog_mie + fog_mist)
            * (2.0 * isotropic_phase) * eye_skylight * ambient_tint;

        vec3 fog_source
            = sun_color * fog_direct_sun * sun_visibility * (1.0 + evening_glow)
            + moon_color * fog_direct_moon * moon_visibility
            + fog_ambient;
#else
        const vec3 fog_source = vec3(0.0);
#endif

        vec3 source = source_sun + source_moon + fog_source;
        vec3 integrated_source
            = (source - source * step_transmittance)
                / max(extinction, vec3(AP_EXTINCTION_EPS));

        L += throughput * integrated_source;
        throughput *= step_transmittance;
    }

    luminance = L;
    opacity = 1.0 - dot(throughput, vec3(1.0 / 3.0));
}

void main() {
    ivec3 pixel = ivec3(gl_GlobalInvocationID.xy, 0);
    if (pixel.x >= AP_RES || pixel.y >= AP_RES) {
        return;
    }

    // Squared slice distribution: fine slices near the camera.
    float slice = (float(gl_GlobalInvocationID.z) + 0.5) / float(AP_SLICES);
    slice = slice * slice * float(AP_SLICES);
    float t_max = slice * (AP_MAX_DEPTH / float(AP_SLICES));
    float step_count = max(2.0, (slice + 1.0));

    vec2 uv = (vec2(pixel.xy) + 0.5) / float(AP_RES);
    vec2 ndc = uv * 2.0 - 1.0;
    vec4 view = gbufferProjectionInverse * vec4(ndc, 1.0, 1.0);
    vec3 view_dir = normalize(view.xyz / view.w);
    vec3 world_dir = normalize(mat3(gbufferModelViewInverse) * view_dir);

    float view_height = AP_PLANET_RADIUS
        + max(eyeAltitude - SEA_LEVEL, 0.0);
    vec3 world_position = vec3(0.0, view_height, 0.0);

    // Clamp the segment to the fog volume: the planet surface below and the
    // fog top above. This keeps fog placement bounded like the volumetric pass.
    float r = length(world_position);
    float t_ground = -1.0;
    if (dot(world_position, world_dir) < 0.0) {
        float mu = dot(world_position / r, world_dir);
        t_ground = intersect_sphere(mu, r, AP_PLANET_RADIUS).x;
    }

    float t_top = -1.0;
    if (world_dir.y > 1e-4) {
        t_top = (AP_PLANET_RADIUS + air_fog_volume_top - r) / world_dir.y;
    }

    float fog_distance = t_max;
    if (t_ground >= 0.0) fog_distance = min(fog_distance, t_ground);
    if (t_top >= 0.0) fog_distance = min(fog_distance, t_top);

    // Use the sky-map colour for ambient fog: SH skylight when available,
    // otherwise the plain ambient sky sample. Normalize by luminance so only
    // the hue is taken; brightness stays driven by eye_skylight.
#ifdef DIRECTIONAL_SKYLIGHT
    ivec2 sky_texel = ivec2(191, 11);
#else
    ivec2 sky_texel = ivec2(191, 1);
#endif
    vec3 ambient_tint = max0(texelFetch(colortex4, sky_texel, 0).rgb);
    ambient_tint /= max(dot(ambient_tint, luminance_weights_rec2020), eps);

    vec3 luminance;
    float opacity;
    ap_integrate(
        world_position,
        world_dir,
        fog_distance,
        step_count,
        get_sun_light_color(),
        get_moon_light_color(),
        get_fog_parameters(get_weather()),
        ambient_tint,
        luminance,
        opacity
    );

    imageStore(
        atmosphere_aerial_perspective_lut,
        ivec3(pixel.xy, int(gl_GlobalInvocationID.z)),
        vec4(max(luminance, vec3(0.0)), clamp(opacity, 0.0, 1.0))
    );
}
