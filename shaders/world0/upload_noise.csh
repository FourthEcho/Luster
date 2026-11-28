#include "/lib/global.glsl"

layout(local_size_x = 8, local_size_y = 8) in;
const ivec2 workGroups = ivec2(32, 32);

layout(rgba8) writeonly uniform image2D cloud_noise;
uniform sampler2D colortex0;

void main() {
    ivec2 p = ivec2(gl_GlobalInvocationID.xy);
    if (p.x >= 256 || p.y >= 256) return;
    imageStore(cloud_noise, p, texelFetch(colortex0, p, 0));
}
