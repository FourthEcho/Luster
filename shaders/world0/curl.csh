#include "/lib/global.glsl"

layout(local_size_x = 8, local_size_y = 8, local_size_z = 8) in;
const ivec3 workGroups = ivec3(8, 8, 8);

layout(rgb8) writeonly uniform image3D cloud_curl;
uniform sampler3D colortex0;

void main() {
    ivec3 p = ivec3(gl_GlobalInvocationID);
    if (any(greaterThanEqual(p, ivec3(64)))) return;
    imageStore(cloud_curl, p, vec4(texelFetch(colortex0, p, 0).rgb, 1.0));
}
