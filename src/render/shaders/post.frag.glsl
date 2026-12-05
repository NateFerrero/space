#version 430 core

in vec2 v_uv;
out vec4 frag_color;

uniform sampler2D u_tex0;
uniform vec4 u_params[2];

#define u_brightness  u_params[0].x
#define u_exposure    u_params[0].y
#define u_sharpen     u_params[0].z
#define u_texel       u_params[1].xy

vec3 agx_default_contrast_approx(vec3 x) {
    vec3 x2 = x * x;
    vec3 x4 = x2 * x2;
    return + 15.5     * x4 * x2
           - 40.14    * x4 * x
           + 31.96    * x4
           - 6.868    * x2 * x
           + 0.4298   * x2
           + 0.1191   * x
           - 0.00232;
}

vec3 tonemap_agx(vec3 val) {
    const mat3 agx_mat = mat3(
        0.842479062253094,  0.0423282422610123, 0.0423756549057051,
        0.0784335999999992, 0.878468636469772,  0.0784336,
        0.0792237451477643, 0.0791661274605434, 0.879142973793104
    );
    const mat3 agx_mat_inv = mat3(
         1.19687900512017,   -0.0528968517574562, -0.0529716355144438,
        -0.0980208811401368,  1.15190312990417,   -0.0980434501171241,
        -0.0990297440797205, -0.0989611768448433,  1.15107367264116
    );
    const float min_ev = -12.47393;
    const float max_ev = 4.026069;

    val = agx_mat * max(val, vec3(1e-6));
    val = clamp(log2(val), min_ev, max_ev);
    val = (val - min_ev) / (max_ev - min_ev);
    val = agx_default_contrast_approx(val);
    val = agx_mat_inv * val;
    return clamp(val, 0.0, 1.0);
}

vec3 apply_rcas(vec2 uv, float sharpness) {
    vec3 e = texture(u_tex0, uv).rgb;
    if (sharpness <= 0.001) return e;
    vec3 b = texture(u_tex0, uv + vec2(0.0, -u_texel.y)).rgb;
    vec3 d = texture(u_tex0, uv + vec2(-u_texel.x, 0.0)).rgb;
    vec3 f = texture(u_tex0, uv + vec2( u_texel.x, 0.0)).rgb;
    vec3 h = texture(u_tex0, uv + vec2(0.0,  u_texel.y)).rgb;

    float lb = dot(b, vec3(0.25, 0.5, 0.25));
    float ld = dot(d, vec3(0.25, 0.5, 0.25));
    float le = dot(e, vec3(0.25, 0.5, 0.25));
    float lf = dot(f, vec3(0.25, 0.5, 0.25));
    float lh = dot(h, vec3(0.25, 0.5, 0.25));

    float mn4 = min(min(lb, ld), min(lf, lh));
    float mx4 = max(max(lb, ld), max(lf, lh));
    float hit_min = min(mn4, le) / max(4.0 * mx4, 1e-5);
    float hit_max = (1.0 - max(mx4, le)) / max(4.0 * mn4 - 4.0, -1e-5);
    float lobe = max(-hit_min, hit_max);
    float w = clamp(lobe, -0.1875, 0.0) * sharpness;
    return max((w * (b + d + f + h) + e) / (4.0 * w + 1.0), vec3(0.0));
}

void main() {
    vec3 hdr = apply_rcas(v_uv, u_sharpen);
    vec3 srgb = tonemap_agx(hdr * u_exposure);
    srgb *= clamp(u_brightness, 0.05, 1.0);
    frag_color = vec4(srgb, 1.0);
}
