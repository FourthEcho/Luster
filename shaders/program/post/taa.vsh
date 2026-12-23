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

out vec2 uv;

flat out float exposure;

#if DEBUG_VIEW == DEBUG_VIEW_HISTOGRAM
flat out vec4[HISTOGRAM_BINS / 4] histogram_pdf;
flat out float histogram_selected_bin;
#endif

uniform sampler2D colortex0; // Scene color
uniform sampler2D colortex5; // Scene history

uniform float frameTime;
uniform float screenBrightness;

uniform vec2 view_res;

#include "/lib/util/color.glsl"

// ISO 12232:2019 / Frostbite reflected-meter to saturation-based exposure
// L_avg = (K / S) * 2^EV100, L_max = (78 / (S * q)) * 2^EV100 = 1.2 * 2^EV100
const float K = 12.5;
const float sensitivity = 100.0;
const float q_factor = 1.2; // 78 / (S * q) for S = 100, q = 0.65
const float calibration = (K / sensitivity) / q_factor;

#define get_exposure_from_ev_100(ev100) exp2(-(ev100))
#define get_ev100_from_luminance(l) log2(max(l, 1e-6) / calibration)
#define get_exposure_from_luminance(l) calibration / max(l, 1e-6)
#define get_luminance_from_exposure(e) calibration / max(e, 1e-6)

// Wide metering range decoupled from the EV100 clamp so highlights and shadows
// distribute across histogram bins instead of clipping into the endpoints.
const float histogram_min_ev = -6.0;
const float histogram_max_ev = 16.0;
const float min_luminance
    = get_luminance_from_exposure(get_exposure_from_ev_100(histogram_min_ev));
const float max_luminance
    = get_luminance_from_exposure(get_exposure_from_ev_100(histogram_max_ev));
const float min_log_luminance = log2(min_luminance);
const float max_log_luminance = log2(max_luminance);

#ifdef MANUAL_EXPOSURE_USE_SCREEN_BRIGHTNESS
// The slider interpolates between the two EV100 limits, not their
// luminance equivalents.
float manual_exposure_value
    = mix(AUTO_EXPOSURE_MIN, AUTO_EXPOSURE_MAX, screenBrightness);
#else
const float manual_exposure_value = MANUAL_EXPOSURE_VALUE;
#endif

#ifdef ADVANCED_EXPOSURE
float get_bin_from_luminance(float luminance) {
    const float bin_count = HISTOGRAM_BINS;
    const float rcp_log_luminance_range
        = 1.0 / (max_log_luminance - min_log_luminance);
    const float scaled_min_log_luminance
        = min_log_luminance * rcp_log_luminance_range;

    if (luminance <= min_luminance) {
        return 0.0;
    }

    float log_luminance = clamp01(
        log2(luminance) * rcp_log_luminance_range - scaled_min_log_luminance
    );

    return min(bin_count * log_luminance, bin_count - 1.0);
}

float get_log_luminance_from_bin(int bin) {
    const float log_luminance_range = max_log_luminance - min_log_luminance;

    float t = (float(bin) + 0.5) * rcp(float(HISTOGRAM_BINS));

    return t * log_luminance_range + min_log_luminance;
}

void build_histogram(out float[HISTOGRAM_BINS] pdf) {
    for (int i = 0; i < HISTOGRAM_BINS; ++i) {
        pdf[i] = 0.0;
    }

    const ivec2 tiles = ivec2(32, 18);
    const vec2 tile_size = rcp(vec2(tiles));

    float lod = ceil(log2(max_of(view_res * tile_size)));

    float total_weight = 0.0;

    for (int y = 0; y < tiles.y; ++y) {
        for (int x = 0; x < tiles.x; ++x) {
            vec2 coord = vec2(x, y) * tile_size + (0.5 * tile_size);

            vec3 rgb
                = max0(textureLod(colortex0, coord * taau_render_scale, lod).rgb);
            float luminance = dot(rgb, luminance_weights_rec2020);
            if (isnan(luminance) || isinf(luminance)) continue;

            vec2 ndc = coord * 2.0 - 1.0;
            float spatial_weight = 0.25 + 0.75 * exp(-2.5 * dot(ndc, ndc));

            float bin = get_bin_from_luminance(luminance);

            uint bin0 = uint(bin);
            uint bin1 = min(bin0 + 1u, uint(HISTOGRAM_BINS) - 1u);

            float weight1 = fract(bin);
            float weight0 = 1.0 - weight1;

            pdf[bin0] += weight0 * spatial_weight;
            pdf[bin1] += weight1 * spatial_weight;
            total_weight += spatial_weight;
        }
    }

    float inv_weight = rcp(max(total_weight, 1e-6));
    for (int i = 0; i < HISTOGRAM_BINS; ++i) {
        pdf[i] *= inv_weight;
    }
}

float get_trimmed_log_average_luminance(float[HISTOGRAM_BINS] pdf) {
    const float low_percentile = AUTO_EXPOSURE_TRIM;
    const float high_percentile = 1.0 - AUTO_EXPOSURE_TRIM;

    float cdf = 0.0;
    float weighted_log_sum = 0.0;
    float weight_sum = 0.0;

    for (int i = 0; i < HISTOGRAM_BINS; ++i) {
        float bin_start = cdf;
        float bin_end = cdf + pdf[i];
        cdf = bin_end;

        float overlap = max0(min(bin_end, high_percentile) - max(bin_start, low_percentile));
        if (overlap > 0.0) {
            float log_lum = get_log_luminance_from_bin(i);
            weighted_log_sum += log_lum * overlap;
            weight_sum += overlap;
        }
    }

    if (weight_sum <= 1e-6) {
        return min_luminance;
    }

    return exp2(weighted_log_sum / weight_sum);
}
#endif // ADVANCED_EXPOSURE

void main() {
    uv = gl_MultiTexCoord0.xy;

    // Advanced exposure (histogram)

#ifdef ADVANCED_EXPOSURE
    float previous_exposure = texelFetch(colortex5, ivec2(0), 0).a;

    float[HISTOGRAM_BINS] pdf;
    build_histogram(pdf);

    float luminance = get_trimmed_log_average_luminance(pdf);
    float target_ev100 = clamp(
        get_ev100_from_luminance(luminance),
        AUTO_EXPOSURE_MIN,
        AUTO_EXPOSURE_MAX
    );

    float previous_ev100;
    if (!(previous_exposure > 0.0) || isnan(previous_exposure) || isinf(previous_exposure)) {
        previous_ev100 = target_ev100;
    } else {
        previous_ev100 = -log2(previous_exposure);
    }

    // Adapt in EV100 (log2) space for perceptually uniform Weber-Fechner response
    float adjustment_rate = target_ev100 > previous_ev100
        ? AUTO_EXPOSURE_RATE_DIM_TO_BRIGHT
        : AUTO_EXPOSURE_RATE_BRIGHT_TO_DIM;
    float blend_weight = exp(-adjustment_rate * frameTime);

    float adapted_ev100 = mix(target_ev100, previous_ev100, blend_weight);
    exposure = get_exposure_from_ev_100(adapted_ev100);
#else
    exposure = get_exposure_from_ev_100(manual_exposure_value);
#endif

#if defined ADVANCED_EXPOSURE && DEBUG_VIEW == DEBUG_VIEW_HISTOGRAM
    for (int i = 0; i < HISTOGRAM_BINS; ++i) {
        histogram_pdf[i >> 2][i & 3] = pdf[i];
    }
    histogram_selected_bin = get_bin_from_luminance(luminance);
#endif

    gl_Position = vec4(gl_Vertex.xy * 2.0 - 1.0, 0.0, 1.0);
}
