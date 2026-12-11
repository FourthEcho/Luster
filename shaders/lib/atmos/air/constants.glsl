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

#if !defined INCLUDE_ATMOS_AIR_CONSTANTS
#define INCLUDE_ATMOS_AIR_CONSTANTS

const float ATMOS_PLANET_RADIUS = 6371e3;
const float ATMOS_INNER_RADIUS = ATMOS_PLANET_RADIUS - 1e3;
const float ATMOS_OUTER_RADIUS = ATMOS_PLANET_RADIUS + 110e3;
const float ATMOS_RAYLEIGH_SCALE_HEIGHT = 8.4e3;
const float ATMOS_MIE_SCALE_HEIGHT = 1.25e3;
const float ATMOS_MIE_ALBEDO = 0.9;
// Ray origins are lifted 1 m off the surface to avoid self-intersection
// artefacts at the horizon (at planet_radius = 6371e3 m, 1 float32 ULP is 0.5 m,
// so smaller offsets like 0.01 m round back to the surface).
const float ATMOS_SURFACE_OFFSET = 1.0;

const vec3 ATMOS_RAYLEIGH_COEFFICIENT
    = vec3(6.800000000e-06, 1.671209429e-05, 4.080133294e-05)
        * rec709_to_rec2020;
const vec3 ATMOS_MIE_COEFFICIENT
    = vec3(1.666442358e-06, 1.812685127e-06, 1.958927896e-06)
        * rec709_to_rec2020;
const vec3 ATMOS_OZONE_COEFFICIENT
    = vec3(8.304280072e-07, 1.314911970e-06, 5.440679729e-08)
        * rec709_to_rec2020
        * vec3(OZONE_COLOR_R, OZONE_COLOR_G, OZONE_COLOR_B);

// Ozone density profile (km altitude -> density scale). Shared by all LUT bakers.
float atmos_ozone_density(float altitude_km) {
#ifdef ALTERNATIVE_OZONE_CURVE
    float layer = max(0.0, 1.0 - abs(altitude_km - 25.0) / 15.0);
    return OZONE_DENSITY * layer;
#else
    float o1 = 12.5 * exp(-altitude_km / 8.0);
    float o2 = 30.0 * exp(-sqr(altitude_km - 18.0) / 80.0);
    float o3 = 75.0 * exp(-sqr(altitude_km - 23.5) / 50.0);
    float o4 = 50.0 * exp(-sqr(altitude_km - 30.0) / 150.0);
    return 7.428e-3 * OZONE_DENSITY * (o1 + o2 + o3 + o4);
#endif
}

#endif // INCLUDE_ATMOS_AIR_CONSTANTS
