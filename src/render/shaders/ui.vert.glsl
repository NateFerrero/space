#version 430 core

struct UiPrim {
    vec4 rect;
    vec4 color;
    vec4 border;
    vec4 params;
    vec4 uv;
    vec4 clip;
};

layout(std430, binding = 0) readonly buffer UiPrims {
    UiPrim prims[];
};

uniform vec4 u_vs_params[2];
#define u_viewport u_vs_params[0].xy

out vec2 v_local_px;
out vec2 v_screen_px;
out vec2 v_uv;
flat out vec4 v_uv_raw;
flat out vec2 v_half_size;
flat out vec4 v_color;
flat out vec4 v_border;
flat out vec4 v_params;
flat out vec4 v_clip;

void main() {
    UiPrim p = prims[gl_InstanceID];

    const vec2 corners[6] = vec2[6](
        vec2(0.0, 0.0), vec2(1.0, 0.0), vec2(1.0, 1.0),
        vec2(0.0, 0.0), vec2(1.0, 1.0), vec2(0.0, 1.0)
    );
    vec2 c = corners[gl_VertexID];

    int kind = int(p.params.x + 0.5);
    float pad = (kind == 0) ? (max(p.params.z, 0.0) * 1.6 + 2.0) : ((kind == 1 || kind == 3) ? 0.0 : 2.0);

    vec2 top_left = p.rect.xy - vec2(pad);
    vec2 quad_size = p.rect.zw + vec2(pad * 2.0);
    vec2 screen_px = top_left + c * quad_size;
    vec2 center = p.rect.xy + p.rect.zw * 0.5;

    v_local_px = screen_px - center;
    v_screen_px = screen_px;
    v_half_size = p.rect.zw * 0.5;
    v_color = p.color;
    v_border = p.border;
    v_params = p.params;
    v_clip = p.clip;
    v_uv_raw = p.uv;

    vec2 rect_uv = (screen_px - p.rect.xy) / max(p.rect.zw, vec2(0.001));
    v_uv = mix(p.uv.xy, p.uv.zw, rect_uv);

    vec2 ndc = vec2(
        (screen_px.x / max(u_viewport.x, 1.0)) * 2.0 - 1.0,
        1.0 - (screen_px.y / max(u_viewport.y, 1.0)) * 2.0
    );
    gl_Position = vec4(ndc, 0.0, 1.0);
}
