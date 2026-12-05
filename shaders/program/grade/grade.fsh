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

layout(location = 0) out vec3 scene_color;
layout(location = 1) out vec4 exposure_history;

/* RENDERTARGETS: 0,26 */

/*
const int colortex26Format = RG16F;
*/

in vec2 uv;

#if GRADE_WHITE_BALANCE != 6500
flat in mat3 white_balance_matrix;
#endif

// ------------
//   Uniforms
// ------------

uniform sampler2D colortex0; // bloom tiles
uniform sampler2D colortex3; // fog transmittance
uniform sampler2D colortex5;
#define SCENE_SAMPLER colortex5

#ifdef LENS_FLARE_TOGGLE
uniform sampler2D colortex28;
#endif

#ifdef LOCAL_EXPOSURE
uniform sampler2D colortex26; // R = local exposure luminance tiles, G = previous per-pixel exposure
#endif

uniform float aspectRatio;
uniform float blindness;
uniform float darknessFactor;
uniform float frameTime;
uniform float frameTimeCounter;

uniform float biome_cave;

uniform vec2 view_pixel_size;

#if !defined INCLUDE_MISC_TONEMAP_OPERATORS
#define INCLUDE_MISC_TONEMAP_OPERATORS

#include "/lib/academy/aces.glsl"
#include "/lib/util/color.glsl"

// ACES RRT and ODT
vec3 tonemap_aces_full(vec3 rgb) {
    rgb *= 1.6 * ACES_RRT_EXPOSURE_BIAS; // Match the exposure to the RRT
    rgb = pow(max0(rgb), vec3(ACES_RRT_GAMMA_LIFT));

    rgb = rgb * rec2020_to_ap0;

    rgb = aces_rrt(rgb);
    rgb = aces_odt(rgb);

    vec3 result = rgb * ap1_to_rec2020;
    vec3 gray = vec3(dot(result, luminance_weights));
    return mix(gray, result, 1.0 + ACES_ODT_SAT_OFFSET);
}

// ACES RRT and ODT approximation
vec3 tonemap_aces_fit(vec3 rgb) {
    rgb *= 1.6 * ACES_RRT_EXPOSURE_BIAS; // Match the exposure to the RRT
    rgb = pow(max0(rgb), vec3(ACES_RRT_GAMMA_LIFT));

    rgb = rgb * rec2020_to_ap0;

    rgb = rrt_sweeteners(rgb);
    rgb = rrt_and_odt_fit(rgb);

    vec3 grayscale = vec3(dot(rgb, luminance_weights));
    rgb = mix(grayscale, rgb, clamp01(odt_sat_factor + ACES_ODT_SAT_OFFSET));

    return rgb * ap1_to_rec2020;
}

vec3 tonemap_hejl_2015(vec3 rgb) {
    const float white_point = 5.0;

    vec4 vh = vec4(rgb, white_point);
    vec4 va = (1.425 * vh) + 0.05; // eval filmic curve
    vec4 vf = ((vh * va + 0.004) / ((vh * (va + 0.55) + 0.0491))) - 0.0821;

    return vf.rgb / vf.www; // white point correction
}

// Filmic tonemapping operator made by Jim Hejl and Richard Burgess
// Modified by Tech to not lose color information below 0.004
vec3 tonemap_hejl_burgess(vec3 rgb) {
    rgb = rgb * min(vec3(1.0), 1.0 - 0.8 * exp(rcp(-0.004) * rgb));
    rgb = (rgb * (6.2 * rgb + 0.5)) / (rgb * (6.2 * rgb + 1.7) + 0.06);
    return srgb_eotf_inv(rgb); // Revert built-in sRGB conversion
}

// Timothy Lottes 2016, "Advanced Techniques and Optimization of HDR Color
// Pipelines" https://gpuopen.com/wp-content/uploads/2016/03/GdcVdrLottes.pdf
vec3 tonemap_lottes(vec3 rgb) {
    const vec3 a = vec3(1.5); // Contrast
    const vec3 d = vec3(0.91); // Shoulder contrast
    const vec3 hdr_max = vec3(8.0); // White point
    const vec3 mid_in = vec3(0.26); // Fixed midpoint x
    const vec3 mid_out = vec3(0.32); // Fixed midput y

    const vec3 b = (-pow(mid_in, a) + pow(hdr_max, a) * mid_out)
        / ((pow(hdr_max, a * d) - pow(mid_in, a * d)) * mid_out);
    const vec3 c = (pow(hdr_max, a * d) * pow(mid_in, a)
                    - pow(hdr_max, a) * pow(mid_in, a * d) * mid_out)
        / ((pow(hdr_max, a * d) - pow(mid_in, a * d)) * mid_out);

    rgb = max(rgb, vec3(1e-6));
    return pow(rgb, a) / (pow(rgb, a * d) * b + c);
}

// Filmic tonemapping operator made by John Hable for Uncharted 2
vec3 tonemap_uncharted_2_partial(vec3 rgb) {
    const float a = 0.15;
    const float b = 0.50;
    const float c = 0.10;
    const float d = 0.20;
    const float e = 0.02;
    const float f = 0.30;

    return ((rgb * (a * rgb + (c * b)) + (d * e))
            / (rgb * (a * rgb + b) + d * f))
        - e / f;
}

vec3 tonemap_uncharted_2(vec3 rgb) {
    const float exposure_bias = 2.0;
    const vec3 w = vec3(11.2);

    vec3 curr = tonemap_uncharted_2_partial(rgb * exposure_bias);
    vec3 white_scale = vec3(1.0) / tonemap_uncharted_2_partial(w);
    return curr * white_scale;
}

// Tone mapping operator made by Tech for his shader pack Lux
vec3 tonemap_tech(vec3 rgb) {
    vec3 a = rgb * min(vec3(1.0), 1.0 - exp(-1.0 / 0.038 * rgb));
    a = mix(a, rgb, rgb * rgb);
    return a / (a + 0.6);
}

// Tonemapping operator made by Zombye for his old shader pack Ozius
// It was given to me by Jessie
vec3 tonemap_ozius(vec3 rgb) {
    const vec3 a = vec3(0.46, 0.46, 0.46);
    const vec3 b = vec3(0.60, 0.60, 0.60);

    rgb = max(rgb * 1.6, vec3(1e-6));

    vec3 cr = mix(vec3(dot(rgb, luminance_weights_ap1)), rgb, 0.5) + 1.0;

    rgb = pow(rgb / (1.0 + rgb), a);
    return pow(max(rgb * rgb * (-2.0 * rgb + 3.0), vec3(1e-6)), cr / b);
}

vec3 tonemap_reinhard(vec3 rgb) { return rgb / (rgb + 1.0); }

vec3 tonemap_reinhard_jodie(vec3 rgb) {
    vec3 reinhard = rgb / (rgb + 1.0);
    return mix(rgb / (dot(rgb, luminance_weights) + 1.0), reinhard, reinhard);
}

#endif // INCLUDE_MISC_TONEMAP_OPERATORS

#include "/lib/util/bicubic.glsl"

vec3 rgb_to_oklab(vec3 color) {
    vec3 lms = vec3(
        dot(color, vec3(0.4122214708, 0.5363325363, 0.0514459929)),
        dot(color, vec3(0.2119034982, 0.6806995451, 0.1073969566)),
        dot(color, vec3(0.0883024619, 0.2817188376, 0.6299787005))
    );
    lms = sign(lms) * pow(abs(lms), vec3(1.0 / 3.0));
    return vec3(
        0.2104542553 * lms.x + 0.7936177850 * lms.y - 0.0040720468 * lms.z,
        1.9779984951 * lms.x - 2.4285922050 * lms.y + 0.4505937099 * lms.z,
        0.0259040371 * lms.x + 0.7827717662 * lms.y - 0.8086757660 * lms.z
    );
}

vec3 oklab_to_rgb(vec3 lab) {
    float l = lab.x + 0.3963377774 * lab.y + 0.2158037573 * lab.z;
    float m = lab.x - 0.1055613458 * lab.y - 0.0638541728 * lab.z;
    float s = lab.x - 0.0894841775 * lab.y - 1.2914855480 * lab.z;
    vec3 lms = vec3(l * l * l, m * m * m, s * s * s);
    return max0(vec3(
        dot(lms, vec3(4.0767416621, -3.3077115913, 0.2309699292)),
        dot(lms, vec3(-1.2684380046, 2.6097574011, -0.3413193965)),
        dot(lms, vec3(-0.0041960863, -0.7034186147, 1.7076147010))
    ));
}

vec2 rotate_2d(vec2 value, float angle) {
    float cs = cos(angle);
    float sn = sin(angle);
    return vec2(cs * value.x - sn * value.y, sn * value.x + cs * value.y);
}

vec2 hue_vector(float degrees, float saturation) {
    float angle = radians(degrees);
    return vec2(cos(angle), sin(angle)) * saturation;
}

vec3 grade_linear_input(vec3 color) {
    color *= GRADE_BRIGHTNESS;

    float pivot = max(GRADE_PIVOT, 1e-4);
    color = log2(max(color, vec3(1e-6)));
    color = exp2((color - log2(pivot)) * GRADE_CONTRAST + log2(pivot));
    color = max0(color);

    float temperature = clamp((6500.0 - GRADE_WHITE_BALANCE) / 2500.0, -1.0, 1.0);
    color *= vec3(1.0 + 0.08 * temperature, 1.0 + 0.005 * temperature, 1.0 - 0.10 * temperature);

    vec3 lift = vec3(GRADE_LIFT_R, GRADE_LIFT_G, GRADE_LIFT_B);
    vec3 gamma = max(vec3(GRADE_GAMMA_R, GRADE_GAMMA_G, GRADE_GAMMA_B), vec3(0.05));
    vec3 gain = vec3(GRADE_GAIN_R, GRADE_GAIN_G, GRADE_GAIN_B);
    color = max0(color + lift);
    color = pow(color, 1.0 / gamma) * gain;

    return max0(color);
}

vec3 rgb_to_hsv(vec3 c) {
    vec4 K = vec4(0.0, -1.0 / 3.0, 2.0 / 3.0, -1.0);
    vec4 p = mix(vec4(c.bg, K.wz), vec4(c.gb, K.xy), step(c.b, c.g));
    vec4 q = mix(vec4(p.xyw, c.r), vec4(c.r, p.yzx), step(p.x, c.r));
    float d = q.x - min(q.w, q.y);
    float e = 1e-10;
    return vec3(abs(q.z + (q.w - q.y) / (6.0 * d + e)), d / (q.x + e), q.x);
}

vec3 hsv_to_rgb(vec3 c) {
    vec3 p = abs(fract(c.xxx + vec3(0.0, 2.0 / 3.0, 1.0 / 3.0)) * 6.0 - 3.0);
    return c.z * mix(vec3(1.0), clamp(p - 1.0, 0.0, 1.0), c.y);
}

float hue_mask(float hue, float center, float width) {
    float delta = abs(fract(hue - center + 0.5) - 0.5);
    return 1.0 - smoothstep(width, width + 0.06, delta);
}

vec3 grade_display_output(vec3 color) {
    vec3 lab = rgb_to_oklab(clamp01(color));
    float chroma = length(lab.yz);
    float vibranceMask = 1.0 - clamp(chroma * 3.5, 0.0, 1.0);
    lab.yz *= max(GRADE_SATURATION + GRADE_VIBRANCE * vibranceMask, 0.0);
    lab.x = clamp((lab.x - GRADE_OKLAB_PIVOT) * GRADE_OKLAB_CONTRAST + GRADE_OKLAB_PIVOT, 0.0, 1.0);

    float shadows = 1.0 - smoothstep(GRADE_SHADOW_LOW, GRADE_SHADOW_HIGH, lab.x);
    float highlights = smoothstep(GRADE_HIGHLIGHT_LOW, GRADE_HIGHLIGHT_HIGH, lab.x);
    float mids = clamp(1.0 - shadows - highlights, 0.0, 1.0);

    if (chroma > 1e-6) {
        lab.yz = rotate_2d(lab.yz, radians(GRADE_SHADOW_HUE) * shadows * GRADE_SHADOW_STRENGTH);
        lab.yz = rotate_2d(lab.yz, radians(GRADE_MID_HUE) * mids * GRADE_MID_STRENGTH);
        lab.yz = rotate_2d(lab.yz, radians(GRADE_HIGHLIGHT_HUE) * highlights * GRADE_HIGHLIGHT_STRENGTH);
    }
    lab.yz += hue_vector(GRADE_SHADOW_TINT_HUE, GRADE_SHADOW_TINT_SAT * shadows) * sqrt(max(lab.x, 0.0));
    lab.yz += hue_vector(GRADE_HIGHLIGHT_TINT_HUE, GRADE_HIGHLIGHT_TINT_SAT * highlights) * sqrt(max(lab.x, 0.0));

    vec3 graded = oklab_to_rgb(lab);
    vec3 hsv = rgb_to_hsv(clamp01(graded));
    float orange = hue_mask(hsv.x, 30.0 / 360.0, 20.0 / 360.0);
    float teal = hue_mask(hsv.x, 210.0 / 360.0, 24.0 / 360.0);
    float green = hue_mask(hsv.x, 115.0 / 360.0, 44.0 / 360.0);
    hsv.y = clamp01(hsv.y * (1.0 + GRADE_ORANGE_SAT_BOOST * orange));
    hsv.y = clamp01(hsv.y * (1.0 + GRADE_TEAL_SAT_BOOST * teal));
    hsv.y = clamp01(hsv.y * (1.0 + GRADE_GREEN_SAT_BOOST * green));
    hsv.x = fract(hsv.x + GRADE_GREEN_HUE_SHIFT / 360.0 * green);
    graded = mix(graded, hsv_to_rgb(hsv), clamp01(GRADE_SELECTIVE_BLEND));

    float whiteScale = max(1.0 - GRADE_BLACK_POINT - GRADE_WHITE_POINT, 1e-4);
    graded = (graded - GRADE_BLACK_POINT) / whiteScale;

    return clamp01(graded);
}


vec3 get_bloom() {
    // Upsample last bloom tile. 

    vec2 pad_amount = 6.0 * view_pixel_size;
    vec2 uv_src = clamp(uv, pad_amount, 1.0 - pad_amount) * 0.5;

    return BLOOM_UPSAMPLING_FILTER(colortex0, uv_src).rgb;
}

float vignette(vec2 uv) {
    const float vignette_intensity = 0.08 * VIGNETTE_INTENSITY;

    float darkness_pulse = 1.0 - dampen(abs(cos(2.0 * frameTimeCounter)));

    vec2 coords = 2.0 * uv - 1.0; // -1..1 across the screen
    float radius = max(abs(coords.x), abs(coords.y));

    // Remap the falloff so it starts at VIGNETTE_START and reaches full
    // strength at VIGNETTE_END
    float falloff = clamp(
        (radius - VIGNETTE_START) / max(VIGNETTE_END - VIGNETTE_START, eps), 0.0, 1.0
    ) / max(radius, eps);
    coords *= falloff;

    float vignette = (1.0 - coords.x * coords.x) * (1.0 - coords.y * coords.y);
    vignette = pow(
        vignette,
        VIGNETTE_EXPONENT
            * (vignette_intensity + 0.1 * biome_cave + 0.3 * blindness
               + 0.2 * darkness_pulse * darknessFactor)
    );

    return vignette;
}

#ifdef LOCAL_EXPOSURE
float get_local_exposure(float global_exposure, out float tiled_luminance) {
    const float calibration = exp2(AUTO_EXPOSURE_BIAS) * 12.5 / 100.0 / 1.2;
    float avg_luminance = max(calibration / max(global_exposure, 1e-4), 1e-4);

    // Tiles occupy the lower-left 1/256 corner of a full-res buffer.
    tiled_luminance = bicubic_filter(colortex26, uv * 0.00390625).r;

    float deviation = abs(tiled_luminance - avg_luminance);
    float range = max(deviation / max(avg_luminance, 1e-8), 1e-8);
    float similarity = 1.0 / (1.0 + deviation / range);
    similarity *= similarity;
    float smoothed
        = mix(tiled_luminance, avg_luminance, mix(0.87, 0.73, similarity));

    float target = calibration / max(smoothed, 1e-4);
    target = clamp(target, global_exposure * 0.5, global_exposure * 2.0);

    float last = texelFetch(colortex26, ivec2(gl_FragCoord.xy), 0).g;
    if (!(last > 0.0) || isnan(last) || isinf(last)) {
        last = global_exposure;
    }

    float rate = target < last ? 0.075 : 0.05;
    return mix(last, target, clamp01(rate * frameTime / 0.033));
}
#endif

void main() {
    ivec2 texel = ivec2(gl_FragCoord.xy);

    scene_color = texelFetch(SCENE_SAMPLER, texel, 0).rgb;

#ifdef LENS_FLARE_TOGGLE
    scene_color += textureLod(colortex28, uv * 0.5, 0).rgb;
#endif

    float exposure = texelFetch(SCENE_SAMPLER, ivec2(0), 0).a;

#ifdef BLOOM
    vec3 bloom = get_bloom();
    float bloom_intensity = 0.12 * BLOOM_INTENSITY;

    scene_color = mix(scene_color, bloom, bloom_intensity);

#ifdef BLOOMY_FOG
    float fog_transmittance = texture(colortex3, uv * taau_render_scale).x;
    scene_color = mix(
        bloom,
        scene_color,
        pow(fog_transmittance, BLOOMY_FOG_INTENSITY)
    );
#endif
#endif

#ifdef LOCAL_EXPOSURE
    float tiled_luminance;
    exposure = get_local_exposure(exposure, tiled_luminance);
#endif

#ifdef LOCAL_EXPOSURE
    exposure_history = vec4(tiled_luminance, exposure, 0.0, 1.0);
#else
    exposure_history = vec4(0.0, exposure, 0.0, 1.0);
#endif

    scene_color *= exposure;

#ifdef VIGNETTE
    scene_color *= vignette(uv);
#endif

#ifdef DO_COLOR_GRADING
    scene_color = grade_linear_input(scene_color);
#endif

#ifdef TONEMAP_COMPARISON
    scene_color
        = uv.x < TONEMAP_SPLIT ? tonemap_left(scene_color) : tonemap_right(scene_color);
#else
    scene_color = TONEMAP_OPERATOR(scene_color);
#endif

    scene_color = clamp01(scene_color * working_to_display_color);
#ifdef DO_COLOR_GRADING
    scene_color = grade_display_output(scene_color);
#endif

#if 0 // Tonemap plot
	const float scale = 2.0;
	vec2 uv_scaled = uv * scale * vec2(1.0, 1.0 / aspectRatio);
	float x = uv_scaled.x;
	float y = TONEMAP_OPERATOR(vec3(x)).x;

	if (abs(uv_scaled.x - 1.0) < 0.001 * scale) scene_color = vec3(1.0, 0.0, 0.0);
	if (abs(uv_scaled.y - 1.0) < 0.001 * scale) scene_color = vec3(1.0, 0.0, 0.0);
	if (abs(uv_scaled.y - y) < 0.001 * scale) scene_color = vec3(1.0);
#endif
}
