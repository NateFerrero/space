#version 430 core

in vec2 v_local_px;
in vec2 v_screen_px;
in vec2 v_uv;
flat in vec4 v_uv_raw;
flat in vec2 v_half_size;
flat in vec4 v_color;
flat in vec4 v_border;
flat in vec4 v_params;
flat in vec4 v_clip;

out vec4 frag_color;

uniform sampler2D u_atlas;
uniform sampler2D u_image;
uniform vec4 u_fs_params[2];
#define u_brightness u_fs_params[0].x

float sd_round_box_2d(vec2 p, vec2 b, float r) {
    vec2 q = abs(p) - b + vec2(r);
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

float sd_segment_2d(vec2 p, vec2 a, vec2 b) {
    vec2 pa = p - a;
    vec2 ba = b - a;
    float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-6), 0.0, 1.0);
    return length(pa - ba * h);
}

void main() {
    if (v_clip.z > v_clip.x && v_clip.w > v_clip.y) {
        if (v_screen_px.x < v_clip.x || v_screen_px.y < v_clip.y ||
            v_screen_px.x > v_clip.z || v_screen_px.y > v_clip.w) {
            discard;
        }
    }

    int kind = int(v_params.x + 0.5);
    vec4 out_col = vec4(0.0);

    if (kind == 0) {
        float r = min(v_params.y, min(v_half_size.x, v_half_size.y));
        float d = sd_round_box_2d(v_local_px, v_half_size, r);
        float aa = max(fwidth(d), 0.75);

        float shadow_blur = v_params.z;
        if (shadow_blur > 0.1) {
            float d_sh = sd_round_box_2d(v_local_px - vec2(0.0, shadow_blur * 0.22), v_half_size, r);
            float sh_a = (1.0 - smoothstep(-shadow_blur * 0.15, shadow_blur, d_sh)) * 0.34 * v_color.a;
            out_col = vec4(0.0, 0.0, 0.0, sh_a);
        }

        float fill_a = (1.0 - smoothstep(-aa * 0.5, aa * 0.5, d)) * v_color.a;
        vec3 rgb = v_color.rgb;
        float a = fill_a;

        float bw = v_border.w;
        if (bw > 0.01 && v_params.w > 0.001) {
            float inner = smoothstep(-bw - aa * 0.5, -bw + aa * 0.5, d);
            float outer = 1.0 - smoothstep(-aa * 0.5, aa * 0.5, d);
            float ba = inner * outer * v_params.w;
            rgb = mix(rgb, v_border.rgb, ba);
            a = max(a, ba);
        }

        float final_a = a + out_col.a * (1.0 - a);
        vec3 final_rgb = (final_a > 1e-4) ? ((rgb * a + out_col.rgb * out_col.a * (1.0 - a)) / final_a) : vec3(0.0);
        out_col = vec4(final_rgb, final_a);
    } else if (kind == 1) {
        if (v_uv.x < 0.0 || v_uv.y < 0.0 || v_uv.x > 1.0 || v_uv.y > 1.0) discard;
        float sd = texture(u_atlas, v_uv).r - 0.5;
        float aa = max(fwidth(sd), 0.018);
        float alpha = smoothstep(-aa, aa, sd) * v_color.a;
        out_col = vec4(v_color.rgb, alpha);
    } else if (kind == 2) {
        float rad = min(v_half_size.x, v_half_size.y);
        float d = length(v_local_px) - rad;
        float aa = max(fwidth(d), 0.75);
        float fill_a = (1.0 - smoothstep(-aa * 0.5, aa * 0.5, d)) * v_color.a;
        out_col = vec4(v_color.rgb, fill_a);
    } else if (kind == 3) {
        if (v_uv.x < 0.0 || v_uv.y < 0.0 || v_uv.x > 1.0 || v_uv.y > 1.0) discard;
        float r = min(v_params.y, min(v_half_size.x, v_half_size.y));
        if (r > 0.25) {
            float d = sd_round_box_2d(v_local_px, v_half_size, r);
            if (d > 0.0) discard;
        }
        vec4 tex_col = texture(u_image, clamp(v_uv, 0.0, 1.0));
        out_col = vec4(tex_col.rgb * v_color.rgb, tex_col.a * v_color.a);
    } else if (kind == 4) {
        float dist = length(v_local_px);
        float core_r = max(v_params.y, 1.5);
        float glow_r = max(v_params.z, core_r * 2.5);
        float press = clamp(v_params.w, 0.0, 1.0);
        float hover = clamp(v_border.w, 0.0, 1.0);

        float norm_d = dist / glow_r;
        float falloff = clamp(1.0 - norm_d, 0.0, 1.0);

        // Soft contrast cushion so the glowing point stays legible on bright surfaces
        float shadow_a = exp(-(dist * dist) / max(core_r * core_r * 6.5, 1.0)) * falloff * 0.28;

        // Smooth radial corona
        float aura = exp(-norm_d * norm_d * 5.2) * falloff;
        float glow_a = aura * mix(0.48, 0.72, max(hover, press));

        // Subtle focus halo ring when hovering interactive controls or buttons
        float ring_a = 0.0;
        if (hover > 0.01) {
            float ring_r = mix(core_r * 2.9, core_r * 2.25, press);
            float rd = abs(dist - ring_r) - 0.65;
            float raa = max(fwidth(dist), 0.8);
            ring_a = (1.0 - smoothstep(-raa * 0.5, raa * 0.5, rd)) * 0.56 * hover * falloff;
        }

        // Crisp incandescent core at exact pointer coordinate
        float caa = max(fwidth(dist), 0.85);
        float core_a = 1.0 - smoothstep(core_r - caa * 0.5, core_r + caa * 0.5, dist);

        float light_a = clamp(glow_a + ring_a, 0.0, 1.0);
        vec3 light_rgb = mix(v_color.rgb, v_border.rgb, clamp(aura * 0.26, 0.0, 1.0));

        float mid_a = light_a + shadow_a * (1.0 - light_a);
        vec3 mid_rgb = (mid_a > 1e-4) ? ((light_rgb * light_a) / mid_a) : vec3(0.0);

        float raw_a = core_a + mid_a * (1.0 - core_a);
        vec3 final_rgb = (raw_a > 1e-4)
            ? ((v_border.rgb * core_a + mid_rgb * mid_a * (1.0 - core_a)) / raw_a)
            : v_border.rgb;
        out_col = vec4(final_rgb, raw_a * v_color.a);
    } else if (kind == 5) {
        float thick = max(v_params.y, 1.0) * 0.5;
        float d = sd_segment_2d(v_screen_px, v_uv_raw.xy, v_uv_raw.zw) - thick;
        float aa = max(fwidth(d), 0.75);
        float alpha = (1.0 - smoothstep(-aa * 0.5, aa * 0.5, d)) * v_color.a;
        out_col = vec4(v_color.rgb, alpha);
    }

    if (out_col.a < 0.002) discard;
    out_col.rgb *= clamp(u_brightness, 0.1, 1.0);
    frag_color = out_col;
}
