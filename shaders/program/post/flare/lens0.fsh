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

layout(location = 0) out vec4 bokeh_blur;

/* RENDERTARGETS: 29 */

const bool colortex5MipmapEnabled = true;

in vec2 uv;

uniform sampler2D colortex5;

uniform float aspectRatio;

#include "/lib/offset/bokeh.glsl"

vec3 clamp_flare_color(vec3 color) {
    return clamp(color, 0.0, 65504.0);
}

void main() {
    bokeh_blur = vec4(0.0, 0.0, 0.0, 1.0);

#ifdef LENS_FLARE_TOGGLE
    vec2 blur_coord = uv * LENS_FLARE_BOKEH_LOD;

    // Write the cleared value for out-of-range texels. Discarding would leave
    // last frame's bokeh data in those texels and make the flare flicker.
    if (clamp01(blur_coord) != blur_coord) {
        return;
    }

    for (int i = 0; i < 50; ++i) {
        vec2 bokeh = pentagonal_bokeh_50[i];
        vec2 offset = bokeh * vec2(1.0, aspectRatio * DOF_ANAMORPHIC_STRETCH) * 10e-3;

        vec3 scene_color = textureLod(
            colortex5, blur_coord + offset, LENS_FLARE_BOKEH_LOD
        ).rgb;

        bokeh_blur.rgb += max0(scene_color - float(LENS_FLARE_THRESHOLD));
    }

    bokeh_blur.rgb /= 50.0;
    bokeh_blur.rgb = clamp_flare_color(bokeh_blur.rgb);
#endif
}
