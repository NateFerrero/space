#version 430 core

out vec2 v_uv;

void main() {
    vec2 pos = vec2((gl_VertexID << 1) & 2, gl_VertexID & 2);
    v_uv = pos;
    // z = 1.0 places the fullscreen triangle at the far depth plane for Early-Z sky rejection!
    gl_Position = vec4(pos * 2.0 - 1.0, 1.0, 1.0);
}
