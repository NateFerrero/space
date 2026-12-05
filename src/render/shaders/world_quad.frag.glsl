#version 430 core

in vec2 v_quad_p;
in vec2 v_uv;
flat in int v_kind;
flat in int v_submode;
flat in float v_aux;
flat in vec4 v_color;
flat in vec4 v_uv_raw;
flat in vec4 v_params;

out vec4 frag_color;

uniform sampler2D u_atlas;
uniform vec4 u_fs_params[2];
#define u_time u_fs_params[0].x

float sd_round_box(vec2 p, vec2 b, float r) {
    vec2 q = abs(p) - b + vec2(r);
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

float sd_seg(vec2 p, vec2 a, vec2 b) {
    vec2 pa = p - a;
    vec2 ba = b - a;
    float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-6), 0.0, 1.0);
    return length(pa - ba * h);
}

void main() {
    if (v_kind == 0) {
        // Soft contact shadow decal (premultiplied alpha)
        float aspect = max(v_params.x, 0.1);
        vec2 p = vec2(v_quad_p.x * aspect, v_quad_p.y);
        vec2 b = vec2(aspect * 0.72, 0.72);
        float r = clamp(v_aux, 0.05, 1.0) * min(b.x, b.y);
        float d = sd_round_box(p, b, r);
        float falloff = 1.0 - smoothstep(-0.18, 0.34, d);
        float a = falloff * falloff * v_color.a;
        if (a < 0.002) discard;
        frag_color = vec4(v_color.rgb * a, a);
        return;
    }

    if (v_kind == 1) {
        // 3D Programmable Screen Background & Retro Vector Graphics
        float aspect = max(v_params.x, 0.1);
        float scan_on = v_params.y;
        float seed = v_params.z;
        vec2 p = v_quad_p; // -1..+1
        vec2 pa = vec2(p.x * aspect, p.y);
        vec3 fg = v_uv_raw.xyz;
        vec3 bg = v_color.rgb;
        float alpha = v_color.a;

        // Subtle CRT glass vignette + phosphor ambient glow
        float r2 = dot(p * vec2(0.85, 0.95), p * vec2(0.85, 0.95));
        vec3 col = bg * (1.15 - 0.32 * r2) + fg * (0.028 * max(1.0 - r2 * 0.7, 0.0));

        // Thin outer phosphor frame hairline
        vec2 edge_d = abs(p);
        float border = smoothstep(0.945, 0.962, max(edge_d.x, edge_d.y)) * (1.0 - smoothstep(0.978, 0.992, max(edge_d.x, edge_d.y)));
        col += fg * border * 0.28;

        if (v_submode == 0) {
            // Terminal mode: header divider + blinking block cursor
            float hdr_line = 1.0 - smoothstep(0.004, 0.012, abs(p.y - 0.68));
            hdr_line *= step(abs(p.x), 0.91);
            col += fg * hdr_line * 0.38;

            // Blinking retro cursor near bottom-left
            float blink = step(0.0, sin(u_time * 5.8 + seed));
            vec2 cpos = p - vec2(-0.82, -0.76);
            if (abs(cpos.x) < 0.025 && abs(cpos.y) < 0.055) {
                col += fg * blink * 0.85;
            }
        } else if (v_submode == 1) {
            // Telemetry mode: animated horizontal bars + live waveform in lower half
            float hdr_line = 1.0 - smoothstep(0.004, 0.012, abs(p.y - 0.68));
            col += fg * hdr_line * step(abs(p.x), 0.91) * 0.35;

            for (int bi = 0; bi < 3; bi++) {
                float by = -0.18 - float(bi) * 0.19;
                if (abs(p.y - by) < 0.042 && abs(p.x) < 0.86) {
                    float u = (p.x + 0.86) / 1.72;
                    float fill = 0.58 + 0.30 * sin(u_time * (0.9 + float(bi) * 0.45) + float(bi) * 2.1 + seed);
                    float seg = step(0.18, fract(u * 18.0));
                    col += fg * (0.10 + 0.65 * step(u, fill) * seg);
                }
            }
            // Bottom sparkline
            if (p.y < -0.68 && p.y > -0.92 && abs(p.x) < 0.86) {
                float wave = -0.80 + 0.07 * sin(p.x * 14.0 - u_time * 3.8) * cos(p.x * 5.0 + u_time * 1.4);
                float wd = abs(p.y - wave);
                col += fg * (1.0 - smoothstep(0.006, 0.022, wd)) * 0.85;
            }
        } else if (v_submode == 2) {
            // Oscilloscope mode: phosphor graticule + live Lissajous / sine wave
            vec2 gf = abs(fract((p + 1.0) * vec2(5.0, 4.0)) - 0.5);
            float grid = smoothstep(0.47, 0.495, max(gf.x, gf.y));
            float axes = 1.0 - smoothstep(0.005, 0.015, min(abs(p.x), abs(p.y)));
            col += fg * (grid * 0.10 + axes * 0.18);

            // Animated dual trace
            float y1 = 0.46 * sin(p.x * 6.5 - u_time * 4.2) * cos(p.x * 1.6 + u_time * 0.9);
            float y2 = 0.26 * cos(p.x * 11.0 + u_time * 2.7);
            float d1 = abs(p.y - y1);
            float d2 = abs(p.y - y2);
            col += fg * (1.0 - smoothstep(0.010, 0.045, d1)) * step(abs(p.x), 0.92) * 1.15;
            col += fg * (1.0 - smoothstep(0.008, 0.035, d2)) * step(abs(p.x), 0.92) * 0.45;
        } else if (v_submode == 3) {
            // Orbital Radar / Star-Chart mode
            vec2 rc = vec2(pa.x, pa.y + 0.10);
            float rr = length(rc);
            float rings = 0.0;
            for (int ri = 1; ri <= 3; ri++) {
                rings += 1.0 - smoothstep(0.006, 0.018, abs(rr - float(ri) * 0.24));
            }
            float cross_h = (1.0 - smoothstep(0.004, 0.014, min(abs(rc.x), abs(rc.y)))) * step(rr, 0.76);
            float ang = atan(rc.y, rc.x);
            float sweep_a = mod(-u_time * 1.35 + seed, 6.2831853) - 3.1415926;
            float da = mod(ang - sweep_a + 6.2831853, 6.2831853);
            float trail = exp(-da * 3.8) * step(rr, 0.74);

            // Two orbiting blips
            vec2 b1 = vec2(cos(u_time * 0.45), sin(u_time * 0.45)) * 0.46;
            vec2 b2 = vec2(cos(-u_time * 0.8 + 1.8), sin(-u_time * 0.8 + 1.8)) * 0.26;
            float blips = (1.0 - smoothstep(0.018, 0.042, length(rc - b1))) +
                          (1.0 - smoothstep(0.015, 0.036, length(rc - b2)));

            col += fg * (rings * 0.22 + cross_h * 0.16 + trail * 0.42 + blips * 1.25);
        } else if (v_submode == 4) {
            // Friendly Desk Companion Bot Visor Face!
            float blink_cycle = mod(u_time + seed * 1.7, 4.4);
            float eye_open = smoothstep(0.0, 0.09, abs(blink_cycle - 3.9));
            float glance_x = 0.12 * sin(u_time * 0.85 + seed) * smoothstep(0.2, 0.8, sin(u_time * 0.37));
            float glance_y = 0.05 * cos(u_time * 0.62);

            vec2 eye_size = vec2(0.22 * aspect, mix(0.025, 0.28, eye_open));
            float el = sd_round_box(pa - vec2(-0.38 * aspect + glance_x, 0.12 + glance_y), eye_size, min(eye_size.x, eye_size.y) * 0.65);
            float er = sd_round_box(pa - vec2( 0.38 * aspect + glance_x, 0.12 + glance_y), eye_size, min(eye_size.x, eye_size.y) * 0.65);
            float eyes = 1.0 - smoothstep(-0.015, 0.025, min(el, er));

            // Friendly gentle status smile / voice indicator below eyes
            float smile_y = -0.38 + 0.09 * (pa.x * pa.x) / max(aspect * aspect, 0.1) + 0.02 * sin(pa.x * 16.0 + u_time * 6.0);
            float mouth = (1.0 - smoothstep(0.015, 0.042, abs(pa.y - smile_y))) * step(abs(pa.x), 0.34 * aspect);

            col += fg * (eyes * 1.25 + mouth * 0.75);
        } else if (v_submode == 5) {
            // Nixie / retro clock frame
            float box_d = abs(sd_round_box(pa, vec2(0.86 * aspect, 0.76), 0.14)) - 0.018;
            col += fg * (1.0 - smoothstep(0.0, 0.02, box_d)) * 0.45;
        }

        // Subtle horizontal CRT scanlines
        if (scan_on > 0.5) {
            float scan = 0.90 + 0.10 * sin(v_quad_p.y * 135.0);
            col *= scan;
        }

        frag_color = vec4(col * alpha, alpha);
        return;
    }

    if (v_kind == 2) {
        // Crisp 3D World-Space SDF Glyph sampled from FontAtlas
        float sd = texture(u_atlas, v_uv).r - 0.5;
        float aa = clamp(fwidth(sd), 0.015, 0.22);
        float alpha = smoothstep(-aa, aa, sd) * v_color.a;
        if (alpha < 0.005) discard;
        frag_color = vec4(v_color.rgb * alpha, alpha);
        return;
    }

    // kind == 3: Pure additive soft radial lamp/LED glow (alpha = 0 in premultiplied mode!)
    float d = length(v_quad_p);
    float g = max(1.0 - d, 0.0);
    float glow = g * g * g;
    if (glow < 0.002) discard;
    frag_color = vec4(v_color.rgb * glow, 0.0);
}
