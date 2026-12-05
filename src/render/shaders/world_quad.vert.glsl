#version 430 core

struct WorldQuad {
    vec4 center_kind; // xyz = world center, w = kind
    vec4 axis_u;      // xyz = world half-width, w = submode
    vec4 axis_v;      // xyz = world half-height, w = theme_or_corner
    vec4 color;       // rgba
    vec4 uv;          // u0, v0, u1, v1 (or fg color for screen_bg)
    vec4 params;      // x = aspect, y = scanline, z = seed, w = extra
};

layout(std430, binding = 0) readonly buffer WorldQuads {
    WorldQuad quads[];
};

uniform vec4 u_vs_params[6];

out vec2 v_quad_p; // [-1..+1] local quad coords
out vec2 v_uv;
flat out int v_kind;
flat out int v_submode;
flat out float v_aux;
flat out vec4 v_color;
flat out vec4 v_uv_raw;
flat out vec4 v_params;

void main() {
    WorldQuad q = quads[gl_InstanceID];

    const vec2 corners[6] = vec2[6](
        vec2(0.0, 0.0), vec2(1.0, 0.0), vec2(1.0, 1.0),
        vec2(0.0, 0.0), vec2(1.0, 1.0), vec2(0.0, 1.0)
    );
    vec2 c = corners[gl_VertexID];
    vec2 qp = c * 2.0 - 1.0; // -1..+1

    vec3 wpos = q.center_kind.xyz + q.axis_u.xyz * qp.x + q.axis_v.xyz * qp.y;

    v_quad_p = qp;
    v_uv = mix(q.uv.xy, q.uv.zw, c);
    v_kind = int(q.center_kind.w + 0.5);
    v_submode = int(q.axis_u.w + 0.5);
    v_aux = q.axis_v.w;
    v_color = q.color;
    v_uv_raw = q.uv;
    v_params = q.params;

    mat4 vp = mat4(u_vs_params[0], u_vs_params[1], u_vs_params[2], u_vs_params[3]);
    gl_Position = vp * vec4(wpos, 1.0);
}
