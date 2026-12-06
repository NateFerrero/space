#version 430 core

layout(location = 0) in vec3 a_pos;
layout(location = 1) in vec3 a_normal;
layout(location = 2) in vec4 a_uv_ao;
layout(location = 3) in vec4 a_ids;

struct NodeGpu {
    vec4 col0;
    vec4 col1;
    vec4 col2;
    vec4 col3;
};

layout(std430, binding = 0) readonly buffer NodeBuf {
    NodeGpu nodes[];
};

// [0..3] render VP, [4] camera position, [5] forward/aspect, [6..9] mirror-view VP
uniform vec4 u_vs_params[10];

out vec3 v_world_pos;
out vec3 v_local_pos;
out vec3 v_normal;
out vec4 v_uv_ao;
out vec2 v_face_scale;
out vec4 v_mirror_clip;
flat out int v_mat_id;

void main() {
    int node_id = int(a_ids.x + 0.5);
    v_mat_id = int(a_ids.y + 0.5);
    NodeGpu n = nodes[node_id];

    vec3 c0 = n.col0.xyz;
    vec3 c1 = n.col1.xyz;
    vec3 c2 = n.col2.xyz;
    vec3 wpos = c0 * a_pos.x + c1 * a_pos.y + c2 * a_pos.z + n.col3.xyz;

    // Exact cofactor normal matrix (handles non-uniform scale cleanly)
    vec3 wn = cross(c1, c2) * a_normal.x + cross(c2, c0) * a_normal.y + cross(c0, c1) * a_normal.z;
    float wn_len = length(wn);
    v_normal = (wn_len > 1e-7) ? (wn / wn_len) : vec3(0.0, 1.0, 0.0);

    v_world_pos = wpos;
    v_local_pos = a_pos;
    v_uv_ao = a_uv_ao;
    v_face_scale = a_ids.zw;

    mat4 vp = mat4(u_vs_params[0], u_vs_params[1], u_vs_params[2], u_vs_params[3]);
    mat4 mirror_vp = mat4(u_vs_params[6], u_vs_params[7], u_vs_params[8], u_vs_params[9]);
    v_mirror_clip = mirror_vp * vec4(wpos, 1.0);
    gl_Position = vp * vec4(wpos, 1.0);
}
