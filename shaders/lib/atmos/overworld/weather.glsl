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

#if !defined INCLUDE_WEATHER_OVERWORLD
#define INCLUDE_WEATHER_OVERWORLD

#include "/lib/util/math.glsl"
#include "/lib/offset/random.glsl"

struct Weather {
    float temperature; // [0, 1]
    float humidity; // [0, 1]
    float wind; // [0, 1]
};

float weather_temperature() {
    const float temperature_variation_speed = 0.37 * golden_ratio * rcp(600.0)
        * WEATHER_TEMPERATURE_VARIATION_SPEED;
    const float random_temperature_min = 0.0;
    const float random_temperature_max = 1.0;
    const float biome_temperature_influence = 0.1;

#ifdef RANDOM_WEATHER_VARIATION
    float temperature = mix(
        random_temperature_min,
        random_temperature_max,
        noise_1d(world_age * temperature_variation_speed + 2.5)
    );
#else
    float temperature = 0.5;
#endif

    // Time-of-day-based variation

    temperature -= 0.2 * time_sunrise + 0.2 * time_midnight;

    // Biome-based variation

#ifdef BIOME_WEATHER_VARIATION
    temperature
        *= 1.0 + (biome_temperature - 0.6) * biome_temperature_influence;
#endif

    // User adjustment

    temperature += WEATHER_TEMPERATURE_BIAS;

    return clamp01(temperature);
}

float weather_humidity() {
    const float humidity_variation_speed
        = 0.37 * golden_ratio * rcp(600.0) * WEATHER_HUMIDITY_VARIATION_SPEED;
    const float random_humidity_min = 0.2;
    const float random_humidity_max = 0.8;
    const float biome_humidity_influence = 0.1;

#ifdef RANDOM_WEATHER_VARIATION
    float humidity = mix(
        random_humidity_min,
        random_humidity_max,
        noise_1d(world_age * humidity_variation_speed + 46.618)
    );
#else
    float humidity = 0.5;
#endif

    // Biome-based variation

#ifdef BIOME_WEATHER_VARIATION
    humidity *= 1.0 + (biome_humidity + 0.2) * biome_humidity_influence;
#endif

    // Weather-based variation

    humidity += wetness;

    // User adjustment

    humidity += WEATHER_HUMIDITY_BIAS;

    return clamp01(humidity);
}

float weather_wind() {
    const float wind_variation_speed
        = 0.5 * golden_ratio * rcp(600.0) * WEATHER_WIND_VARIATION_SPEED;
    const float random_wind_min = 0.0;
    const float random_wind_max = 1.0;

#ifdef RANDOM_WEATHER_VARIATION
    float wind = mix(
        random_wind_min,
        random_wind_max,
        noise_1d(world_age * wind_variation_speed + 83.236)
    );
#else
    float wind = WIND_INTENSITY_OVERRIDE;
#endif

    // Weather-based variation

    wind += 0.33 * wetness;

    // User adjustment

    wind += WEATHER_WIND_BIAS;

    return clamp01(wind);
}

Weather get_weather() {
    Weather weather;

    weather.temperature = weather_temperature();
    weather.humidity = weather_humidity();
    weather.wind = weather_wind();

    return weather;
}

#endif // INCLUDE_WEATHER_OVERWORLD

#if !defined INCLUDE_WEATHER_CLOUDS
#define INCLUDE_WEATHER_CLOUDS

#include "/lib/atmos/clouds/core.glsl"

float clouds_cumulus_congestus_blend(Weather weather, vec2 l0_coverage) {
    float temperature_weight = linear_step(0.5, 1.0, weather.temperature);
    float humidity_weight = linear_step(0.3, 0.9, weather.humidity);
    float wind_weight = sqr(weather.wind);
    float l0_high_coverage
        = linear_step(0.45, 0.5, dot(l0_coverage, vec2(0.66, 0.33)));

    return clamp01(
        1.5 * dampen(dampen(temperature_weight * humidity_weight * wind_weight))
        * (1.0 - l0_high_coverage)
    );
}

float clouds_l0_cumulus_stratus_blend(Weather weather) {
    float temperature_weight
        = dampen(linear_step(0.5, 1.0, 1.0 - weather.temperature));
    float wind_weight = dampen(1.0 - weather.wind);

    return clamp01(temperature_weight * wind_weight);
}

vec2 clouds_l0_coverage(Weather weather) {
    // Coverage gate for the volumetric cumulus layer (see
    // lib/atmos/clouds/common.glsl); the per-position coverage itself comes
    // from the weather map. This only drives early exits, the congestus
    // blend.
    float weather_drive = 1.0 - sqr(weather.humidity * weather.temperature);
    float stratus_sheet = sqr(clouds_l0_cumulus_stratus_blend(weather));
#ifdef USE_DESERT_SANDSTORM
    float anvil_drive = wetness * (1.0 - desert_sandstorm);
#else
    float anvil_drive = wetness;
#endif

    return clamp01(
        (vec2(0.4, 1.0) * weather_drive
         + vec2(0.0, 0.3 * stratus_sheet + anvil_drive))
            * COVERAGE
    );
}

float clouds_l1_cumulus_stratus_blend(Weather weather) {
    float temperature_weight
        = linear_step(0.5, 0.66, 1.0 - weather.temperature);

    return cubic_smooth(temperature_weight);
}

vec2 clouds_l1_coverage(Weather weather, float cumulus_stratus_blend) {
    // Altocumulus: high humidity, high wind, not too high temperature
    vec2 coverage_ac = (linear_step(0.4, 1.0, weather.humidity) * 0.5 + 0.5)
        * linear_step(0.4, 0.66, weather.wind)
        * (linear_step(1.0, 0.8, weather.temperature)) * vec2(0.5, 1.5);

    // Altostratus: high wind, high humidity
    vec2 coverage_as
        = vec2(linear_step(0.25, 0.45, weather.wind * weather.humidity));

    return clamp01(mix(coverage_ac, coverage_as, cumulus_stratus_blend))
        * CLOUDS_ALTOCUMULUS_COVERAGE;
}

float clouds_cirrus_amount(Weather weather) {
    float temperature_weight = 0.6
        - 0.4 * sqr(linear_step(0.5, 0.9, weather.temperature))
        + 0.4 * (1.0 - linear_step(0.0, 0.2, weather.temperature));
    float humidity_weight
        = 1.0 - 0.5 * linear_step(0.5, 0.75, weather.humidity);

    return clamp01(
               0.5 * temperature_weight * humidity_weight + 0.5 * rainStrength
           )
        * CLOUDS_CIRRUS_COVERAGE;
}

float clouds_cirrocumulus_amount(Weather weather) {
    float temperature_weight
        = 1.0 - 0.3 * linear_step(0.5, 1.0, weather.temperature);
    float humidity_weight = 0.5 + 0.5 * linear_step(0.4, 1.0, weather.humidity);
    float wind_weight = pow1d5(weather.wind);

    return 0.8 * dampen(temperature_weight * humidity_weight * wind_weight)
        * CLOUDS_CIRROCUMULUS_COVERAGE;
}

float clouds_noctilucent_amount() {
    float intensity = hash1(fract(float(worldDay) * golden_ratio));
    intensity = linear_step(CLOUDS_NOCTILUCENT_RARITY, 1.0, intensity);

    return dampen(intensity) * CLOUDS_NOCTILUCENT_INTENSITY;
}

CloudsParameters get_clouds_parameters(Weather weather) {
    CloudsParameters params;

    // Shaping parameters

    // Volumetric layer 0 - cumulus/stratocumulus/stratus
    params.l0_cumulus_stratus_blend = clouds_l0_cumulus_stratus_blend(weather);
    params.l0_coverage = clouds_l0_coverage(weather);

    // Volumetric layer 1 - altocumulus
    params.l1_cumulus_stratus_blend = clouds_l1_cumulus_stratus_blend(weather);
    params.l1_coverage
        = clouds_l1_coverage(weather, params.l1_cumulus_stratus_blend);

    // Weather parameters driving the volumetric cumulus density
    // (see lib/atmos/clouds/common.glsl)
    params.vol_weather = vec3(weather.humidity, weather.temperature, weather.wind);
    params.vol_wetness = wetness;
#ifdef USE_DESERT_SANDSTORM
    params.vol_sandstorm = desert_sandstorm;
#else
    params.vol_sandstorm = 0.0;
#endif
    params.vol_density = (0.6 * time_midnight
                                + 0.7 * (time_sunrise + time_sunset)
                                + 1.0 * time_noon)
        * CLOUDS_CUMULUS_DENSITY;
    // Backscatter ramps up around sunrise and down around
    // sunset, boosting the silver lining at dusk
    params.vol_silver_lining = 1.0
        - 0.75 * clamp(time_sunrise - time_sunset, -1.0, 1.0);

    // Planar clouds
    params.cirrus_amount = clouds_cirrus_amount(weather);
    params.cirrocumulus_amount = clouds_cirrocumulus_amount(weather);
    params.noctilucent_amount = clouds_noctilucent_amount();

    params.cumulus_congestus_blend
        = clouds_cumulus_congestus_blend(weather, params.l0_coverage);

    // Lighting parameters

    params.l0_shadow
        = linear_step(
              0.7,
              1.0,
              dot(params.l1_coverage, vec2(0.25, 0.75))
                  * (1.0 + params.l1_cumulus_stratus_blend)
          )
        * dampen(day_factor);
    // Volumetric cloud extinction coefficient, sigmaT
    params.l0_extinction_coeff = 0.1 * CLOUDS_CUMULUS_DENSITY * (1.0 - 0.6 * params.l0_shadow);
    params.l0_scattering_coeff = params.l0_extinction_coeff;

    return params;
}

#endif // INCLUDE_WEATHER_CLOUDS

#if !defined INCLUDE_WEATHER_FOG
#define INCLUDE_WEATHER_FOG

#include "/lib/atmos/overworld/parameters.glsl"
#include "/lib/util/color.glsl"

uniform float biome_pale_garden;
uniform float biome_badlands;
uniform float biome_cherry_grove;
uniform float biome_dark_forest;
uniform float biome_mushroom_fields;
uniform float time_morning;
uniform float time_forenoon;
uniform float time_dusk;
uniform float time_dawn;
uniform float mist_biome_activity;
uniform float fog_mie_biome_activity;

OverworldFogParameters get_fog_parameters(Weather weather) {
    OverworldFogParameters params;

    // Rayleigh coefficient

    const vec3 rayleigh_normal
        = from_srgb(
              vec3(AIR_FOG_RAYLEIGH_R, AIR_FOG_RAYLEIGH_G, AIR_FOG_RAYLEIGH_B)
          )
        * AIR_FOG_RAYLEIGH_DENSITY;
    const vec3 rayleigh_rain
        = from_srgb(vec3(
              AIR_FOG_RAYLEIGH_R_RAIN,
              AIR_FOG_RAYLEIGH_G_RAIN,
              AIR_FOG_RAYLEIGH_B_RAIN
          ))
        * AIR_FOG_RAYLEIGH_DENSITY_RAIN;
    const vec3 rayleigh_arid
        = from_srgb(vec3(
              AIR_FOG_RAYLEIGH_R_ARID,
              AIR_FOG_RAYLEIGH_G_ARID,
              AIR_FOG_RAYLEIGH_B_ARID
          ))
        * AIR_FOG_RAYLEIGH_DENSITY_ARID;
    const vec3 rayleigh_snowy
        = from_srgb(vec3(
              AIR_FOG_RAYLEIGH_R_SNOWY,
              AIR_FOG_RAYLEIGH_G_SNOWY,
              AIR_FOG_RAYLEIGH_B_SNOWY
          ))
        * AIR_FOG_RAYLEIGH_DENSITY_SNOWY;
    const vec3 rayleigh_taiga
        = from_srgb(vec3(
              AIR_FOG_RAYLEIGH_R_TAIGA,
              AIR_FOG_RAYLEIGH_G_TAIGA,
              AIR_FOG_RAYLEIGH_B_TAIGA
          ))
        * AIR_FOG_RAYLEIGH_DENSITY_TAIGA;
    const vec3 rayleigh_jungle
        = from_srgb(vec3(
              AIR_FOG_RAYLEIGH_R_JUNGLE,
              AIR_FOG_RAYLEIGH_G_JUNGLE,
              AIR_FOG_RAYLEIGH_B_JUNGLE
          ))
        * AIR_FOG_RAYLEIGH_DENSITY_JUNGLE;
    const vec3 rayleigh_swamp
        = from_srgb(vec3(
              AIR_FOG_RAYLEIGH_R_SWAMP,
              AIR_FOG_RAYLEIGH_G_SWAMP,
              AIR_FOG_RAYLEIGH_B_SWAMP
          ))
        * AIR_FOG_RAYLEIGH_DENSITY_SWAMP;
    const vec3 rayleigh_pale_garden
        = from_srgb(vec3(
              AIR_FOG_RAYLEIGH_R_PALE_GARDEN,
              AIR_FOG_RAYLEIGH_G_PALE_GARDEN,
              AIR_FOG_RAYLEIGH_B_PALE_GARDEN
          ))
        * AIR_FOG_RAYLEIGH_DENSITY_PALE_GARDEN;
    const vec3 rayleigh_badlands
        = from_srgb(vec3(
              AIR_FOG_RAYLEIGH_R_BADLANDS,
              AIR_FOG_RAYLEIGH_G_BADLANDS,
              AIR_FOG_RAYLEIGH_B_BADLANDS
          ))
        * AIR_FOG_RAYLEIGH_DENSITY_BADLANDS;
    const vec3 rayleigh_cherry_grove
        = from_srgb(vec3(
              AIR_FOG_RAYLEIGH_R_CHERRY_GROVE,
              AIR_FOG_RAYLEIGH_G_CHERRY_GROVE,
              AIR_FOG_RAYLEIGH_B_CHERRY_GROVE
          ))
        * AIR_FOG_RAYLEIGH_DENSITY_CHERRY_GROVE;
    const vec3 rayleigh_dark_forest
        = from_srgb(vec3(
              AIR_FOG_RAYLEIGH_R_DARK_FOREST,
              AIR_FOG_RAYLEIGH_G_DARK_FOREST,
              AIR_FOG_RAYLEIGH_B_DARK_FOREST
          ))
        * AIR_FOG_RAYLEIGH_DENSITY_DARK_FOREST;
    const vec3 rayleigh_mushroom_fields
        = from_srgb(vec3(
              AIR_FOG_RAYLEIGH_R_MUSHROOM_FIELDS,
              AIR_FOG_RAYLEIGH_G_MUSHROOM_FIELDS,
              AIR_FOG_RAYLEIGH_B_MUSHROOM_FIELDS
          ))
        * AIR_FOG_RAYLEIGH_DENSITY_MUSHROOM_FIELDS;

    params.rayleigh_scattering_coeff = max0(
        rayleigh_normal * max0(biome_temperate)
        + rayleigh_arid * biome_arid + rayleigh_badlands * biome_badlands
        + rayleigh_snowy * biome_snowy + rayleigh_taiga * biome_taiga
        + rayleigh_jungle * biome_jungle + rayleigh_swamp * biome_swamp
        + rayleigh_pale_garden * biome_pale_garden
        + rayleigh_cherry_grove * biome_cherry_grove
        + rayleigh_dark_forest * biome_dark_forest
        + rayleigh_mushroom_fields * biome_mushroom_fields
    );

    // rain
    params.rayleigh_scattering_coeff = mix(
        params.rayleigh_scattering_coeff
            * (1.0 + weather.humidity * weather.temperature),
        rayleigh_rain,
        rainStrength * biome_may_rain
    );

    // Mie coefficient

    // Increased mie density and scattering strength during late sunset / blue
    // hour
    float blue_hour
        = linear_step(0.05, 1.0, exp(-190.0 * sqr(sun_dir.y + 0.07283)));

    float mie = AIR_FOG_MIE_DENSITY_MORNING * time_sunrise
        + AIR_FOG_MIE_DENSITY_NOON * time_noon
        + AIR_FOG_MIE_DENSITY_EVENING * time_sunset
        + AIR_FOG_MIE_DENSITY_MIDNIGHT * time_midnight
        + AIR_FOG_MIE_DENSITY_BLUE_HOUR * blue_hour;

    // Weather influence
    mie = mix(
        mie
            + 8.0 * AIR_FOG_MIE_DENSITY_NOON
                * sqr(clamp01(weather.humidity * rcp(0.8))),
        AIR_FOG_MIE_DENSITY_RAIN,
        rainStrength * biome_may_rain
    );
    mie = mix(mie, AIR_FOG_MIE_DENSITY_SNOW, rainStrength * biome_may_snow);
    mie = max(mie, fog_mie_biome_activity * 4.4e-4);

    float mie_albedo = mix(0.9, 0.5, rainStrength * biome_may_rain);
    params.mie_scattering_coeff = vec3(mie_albedo * mie)
        * vec3(AIR_FOG_MIE_R, AIR_FOG_MIE_G, AIR_FOG_MIE_B);
    params.mie_extinction_coeff = vec3(mie)
        * vec3(AIR_FOG_MIE_R, AIR_FOG_MIE_G, AIR_FOG_MIE_B);

    float mist_activity = max(
        1.0 * time_morning
            + 0.06 * time_forenoon
            + 0.5 * time_dusk
            + 1.4 * time_dawn
            + 2.0 * wetness,
        mist_biome_activity
    );
    params.mist_activity = mist_activity;

    vec3 mist_tint = from_srgb(vec3(
        AIR_FOG_MIST_R,
        AIR_FOG_MIST_G,
        AIR_FOG_MIST_B
    ));
    params.mist_extinction_coeff
        = mist_tint * (0.01 * AIR_FOG_MIST_DENSITY);
    params.mist_scattering_coeff
        = params.mist_extinction_coeff;

    // Ozone absorption, matched to the atmosphere LUTs. Pure absorption:
    // it contributes to extinction but never to scattering.
    // OZONE_DENSITY is already applied by air_fog_ozone_ground_density(), so
    // don't apply it again here (the atmosphere LUTs use the base coefficient).
    params.ozone_extinction_coeff
        = vec3(8.304280072e-07, 1.314911970e-06, 5.440679729e-08)
            * rec709_to_rec2020
            * vec3(OZONE_COLOR_R, OZONE_COLOR_G, OZONE_COLOR_B);

    return params;
}

#endif // INCLUDE_WEATHER_FOG

#if !defined INCLUDE_WEATHER_RAINBOW
#define INCLUDE_WEATHER_RAINBOW


float get_rainbow_amount(Weather weather) {
    return max(wetness, 0.5 * linear_step(0.6, 1.0, weather.humidity))
        * (1.0 - rainStrength);
}

#endif // INCLUDE_WEATHER_RAINBOW
