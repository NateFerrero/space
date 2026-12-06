#version 430 core

in vec2 v_uv;
out vec4 frag_color;

// [0] = cam_right.xyz, aspect
// [1] = cam_up.xyz, fov_tan
// [2] = cam_fwd.xyz, time
// [3] = sky_top.xyz, star_density
// [4] = sky_horizon.xyz, planet_radius
// [5] = nebula_color.xyz, 0
// [6] = nebula_accent.xyz, 0
// [7] = planet_dir.xyz, 0
// [8] = planet_color.xyz, 0
// [9] = sun_dir.xyz, 0
// [10] = planet_center_cam.xyz, planet_r_world
uniform vec4 u_params[11];

float hash31(vec3 p) {
    p = fract(p * vec3(443.897, 441.423, 437.195));
    p += dot(p, p.yzx + 19.19);
    return fract((p.x + p.y) * p.z);
}

vec3 hash33(vec3 p) {
    p = fract(p * vec3(443.897, 441.423, 437.195));
    p += dot(p, p.yxz + 19.19);
    return fract((p.xxy + p.yxx) * p.zyx);
}

vec3 star_layer(vec3 rd, float scale, float density_thresh, float t) {
    vec3 p = rd * scale;
    vec3 id = floor(p);
    vec3 f = fract(p) - 0.5;
    vec3 rnd = hash33(id);
    if (rnd.x < density_thresh) return vec3(0.0);

    vec3 star_pos = (rnd - 0.5) * 0.68;
    float d = length(f - star_pos);
    float size = mix(0.025, 0.085, rnd.y * rnd.y);
    float core = smoothstep(size, size * 0.12, d);
    float twinkle = 0.84 + 0.16 * sin(t * (1.2 + rnd.z * 3.0) + rnd.x * 40.0);

    // Warm/cool stellar color temperatures
    vec3 warm_star = vec3(1.0, 0.82, 0.62);
    vec3 cool_star = vec3(0.70, 0.86, 1.0);
    vec3 scol = mix(warm_star, cool_star, rnd.z);
    return scol * core * twinkle * mix(0.4, 2.4, rnd.y * rnd.y);
}

void main() {
    vec2 ndc = v_uv * 2.0 - 1.0;
    float aspect = u_params[0].w;
    float fov_tan = u_params[1].w;
    float t = u_params[2].w;

    vec3 rd = normalize(
        u_params[2].xyz +
        u_params[0].xyz * (ndc.x * aspect * fov_tan) +
        u_params[1].xyz * (ndc.y * fov_tan)
    );

    vec3 sky_top = u_params[3].xyz;
    float star_dens = u_params[3].w;
    vec3 sky_hor = u_params[4].xyz;
    float planet_r = u_params[4].w;
    vec3 neb_col = u_params[5].xyz;
    vec3 neb_acc = u_params[6].xyz;
    vec3 planet_dir = normalize(u_params[7].xyz);
    vec3 planet_col = u_params[8].xyz;
    vec3 sun_dir = normalize(u_params[9].xyz);
    vec3 planet_center = u_params[10].xyz;
    float planet_r_world = u_params[10].w;

    // Base deep-space gradient
    float h = clamp(rd.y * 0.5 + 0.5, 0.0, 1.0);
    vec3 col = mix(sky_hor, sky_top, smoothstep(0.35, 0.92, h));

    // Cheap sweeping galactic / nebula band
    float band_coord = dot(rd, normalize(vec3(0.42, 0.78, -0.46)));
    float swirl = sin(rd.x * 5.2 + rd.z * 3.7) * 0.12 + sin(rd.y * 9.3 - rd.x * 4.1) * 0.06;
    float band = exp(-pow((band_coord + swirl) * 4.2, 2.0));
    float fine_wisp = 0.5 + 0.5 * sin(rd.x * 14.0 + sin(rd.y * 11.0 + rd.z * 8.0) * 2.2);
    col += neb_col * band * (0.45 + 0.55 * fine_wisp) * 0.55;
    col += neb_acc * band * pow(fine_wisp, 3.0) * 0.35;

    // Two crisp star layers
    if (star_dens > 0.05) {
        float thresh1 = clamp(1.0 - 0.18 * star_dens, 0.45, 0.99);
        float thresh2 = clamp(1.0 - 0.10 * star_dens, 0.55, 0.995);
        col += star_layer(rd, 68.0, thresh1, t) * 1.45;
        col += star_layer(rd + vec3(0.37, 0.19, -0.23), 136.0, thresh2, t * 0.7) * 1.05;
    }

    // Ringed gas giant + sunlit crescent in deep space
    if (planet_r > 0.005) {
        // Warm solar illumination angle across planet & rings so sunlit bands gleam outside the viewport
        vec3 p_sun = normalize(vec3(-0.64, 0.42, 0.64));
        vec3 ro = vec3(0.0);
        bool world_planet = planet_r_world > 0.5;
        vec3 pc = world_planet ? planet_center : (planet_dir * 1.0);
        float pr = world_planet ? planet_r_world : planet_r;
        vec3 oc = ro - pc;
        float b = dot(oc, rd);
        float c = dot(oc, oc) - pr * pr;
        float disc = b * b - c;

        // Ring plane normal (tilted gracefully)
        vec3 ring_n = normalize(vec3(0.24, 0.92, 0.30));
        float denom = dot(rd, ring_n);
        float t_ring = (abs(denom) > 1e-4) ? (-dot(oc, ring_n) / denom) : -1.0;

        float t_planet = (disc > 0.0) ? (-b - sqrt(disc)) : -1.0;

        // Compute ring contribution
        vec4 ring_rgba = vec4(0.0);
        if (t_ring > 0.0) {
            vec3 rp = oc + rd * t_ring;
            float r_dist = length(rp) / pr;
            if (r_dist > 1.32 && r_dist < 2.38) {
                float u_r = (r_dist - 1.32) / (2.38 - 1.32);
                float cassini = smoothstep(0.02, 0.06, abs(u_r - 0.58));
                float r_bands = 0.62 + 0.38 * sin(u_r * 46.0) * cos(u_r * 19.0);
                float edge_fade = smoothstep(0.0, 0.08, u_r) * smoothstep(1.0, 0.90, u_r);
                float p_shad = 1.0;
                float s_proj = dot(rp, p_sun);
                if (s_proj < 0.0) {
                    float perp = length(rp - p_sun * s_proj);
                    p_shad = smoothstep(pr * 0.92, pr * 1.06, perp);
                }
                vec3 rcol = mix(planet_col * 0.95, vec3(0.92, 0.86, 0.76), 0.55) * r_bands * (0.12 + 0.95 * p_shad);
                float ralpha = edge_fade * cassini * 0.78;
                ring_rgba = vec4(rcol, ralpha);
            }
        }

        if (t_planet > 0.0) {
            vec3 hit = oc + rd * t_planet;
            vec3 pn = normalize(hit);
            float lat = dot(pn, ring_n);
            float bands = 0.5 + 0.5 * sin(lat * 22.0 + sin(lat * 7.0) * 1.4);
            vec3 p_alb = mix(planet_col * 0.68, planet_col * 1.28, bands);
            float ndl = max(dot(pn, p_sun), 0.0);
            float limb = pow(1.0 - max(dot(pn, -rd), 0.0), 3.2);
            vec3 p_lit = p_alb * (0.015 + 1.45 * smoothstep(-0.04, 0.85, ndl)) + vec3(0.32, 0.58, 0.92) * limb * (0.10 + 0.90 * ndl) * 0.50;
            col = p_lit;
            if (t_ring > 0.0 && t_ring < t_planet) {
                col = mix(col, ring_rgba.rgb, ring_rgba.a);
            }
        } else {
            vec3 halo_dir = planet_dir;
            float halo_r = planet_r;
            if (world_planet) {
                float pc_len = length(pc);
                if (pc_len > 1e-4) {
                    halo_dir = pc / pc_len;
                    halo_r = clamp(pr / pc_len, 0.0005, 0.8);
                }
            }
            float ang_d = length(cross(rd, halo_dir));
            if (dot(rd, halo_dir) > 0.0) {
                float halo = exp(-max(ang_d - halo_r, 0.0) / (halo_r * 0.16)) * step(halo_r, ang_d);
                col += vec3(0.20, 0.42, 0.76) * halo * 0.18;
            }
            if (ring_rgba.a > 0.001) {
                col = mix(col, ring_rgba.rgb, ring_rgba.a);
            }
        }
    }

    frag_color = vec4(max(col, vec3(0.0)), 1.0);
}
