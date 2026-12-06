#version 430 core

in vec3 v_world_pos;
in vec3 v_local_pos;
in vec3 v_normal;
in vec4 v_uv_ao;
in vec2 v_face_scale;
in vec4 v_mirror_clip;
flat in int v_mat_id;

out vec4 frag_color;

struct MatGpu {
    vec4 albedo_rough;   // rgb = albedo, w = roughness
    vec4 emissive_metal; // rgb = emission, w = metallic
    vec4 pattern;        // x = kind, y = scale, z = strength, w = sheen
    vec4 optic;          // x = transmission, y = ior, z = clearcoat, w = clearcoat_rough
};

layout(std430, binding = 1) readonly buffer MatBuf {
    MatGpu mats[];
};

// [0] = cam_pos.xyz, time
// [1] = sun_dir.xyz, sun_intensity
// [2] = sun_color.xyz, ambient
// [3] = hemi_sky.xyz, fog_density
// [4] = hemi_ground.xyz, 0
// [5] = fog_color.xyz, 0
// [6..29] = 12 point lights (2 vec4s each: pos_inv_r, color_enabled)
// [30] = planar mirror clip plane (normal.xyz, signed offset)
// [31..36] = 2 spotlights (3 vec4s each: pos_inv_r, dir_cos_outer, color_cos_inner)
uniform vec4 u_fs_params[37];
uniform sampler2D u_facade_atlas;
uniform sampler2D u_mirror;

float hash21(vec2 p) {
    p = fract(p * vec2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

void apply_pattern(
    int kind,
    float p_scale,
    float p_strength,
    vec3 wpos,
    vec3 lpos,
    vec3 nrm,
    vec2 uv,
    inout vec3 albedo,
    inout float rough,
    inout vec3 emission
) {
    if (kind == 0 || p_strength <= 0.001) return;

    // Triplanar world-aligned coords for seamless architectural & wood surfaces
    vec3 an = abs(nrm);
    vec2 p2 = (an.y >= an.x && an.y >= an.z) ? wpos.xz : ((an.x >= an.z) ? wpos.zy : wpos.xy);
    vec2 sp = p2 * max(p_scale, 0.05);

    if (kind == 1) {
        // Warm oiled walnut/teak wood grain
        float warp = sin(sp.y * 5.5 + sin(sp.x * 2.3) * 1.4) * 0.35;
        float grain = sin((sp.y * 26.0 + warp * 8.0) + sin(sp.x * 3.1) * 1.8);
        float fine = sin(sp.y * 110.0 + sp.x * 4.0) * 0.3;
        float g = 0.5 + 0.5 * (grain * 0.75 + fine * 0.25);
        albedo *= mix(1.0 - p_strength * 0.55, 1.0 + p_strength * 0.35, g);
        rough = clamp(rough + (0.5 - g) * 0.08, 0.06, 0.98);
    } else if (kind == 2) {
        // Brushed anodized aluminum / titanium
        float streak = sin(sp.x * 190.0 + sin(sp.y * 18.0) * 0.6) * 0.5 + 0.5;
        albedo *= mix(1.0 - p_strength * 0.22, 1.0 + p_strength * 0.22, streak);
        rough = clamp(rough + (streak - 0.5) * 0.07, 0.05, 0.95);
    } else if (kind == 3) {
        // Spaceship bulkhead panel seams + subtle plate tone variation
        vec2 cell = floor(sp * 1.25);
        vec2 f = abs(fract(sp * 1.25) - 0.5);
        float seam = smoothstep(0.475, 0.496, max(f.x, f.y));
        float tint = (hash21(cell) - 0.5) * p_strength * 0.35;
        albedo *= (1.0 + tint) * (1.0 - seam * p_strength * 1.15);
        rough = mix(rough, min(rough + 0.25, 0.95), seam);
    } else if (kind == 4) {
        // Cozy woven acoustic fabric / ergonomic chair upholstery
        float wx = sin(sp.x * 140.0);
        float wy = sin(sp.y * 140.0);
        float weave = 0.5 + 0.5 * (wx * wy);
        albedo *= mix(1.0 - p_strength * 0.35, 1.0 + p_strength * 0.25, weave);
    } else if (kind == 5) {
        // Woven cabin rug with subtle geometric accent stripes & warm border trim
        float weave = 0.5 + 0.5 * sin(sp.x * 95.0) * sin(sp.y * 95.0);
        float border_band = smoothstep(0.38, 0.44, max(abs(uv.x - 0.5), abs(uv.y - 0.5)));
        float stripe = smoothstep(0.035, 0.015, abs(fract(sp.y * 2.2) - 0.5) - 0.38);
        vec3 warm_band = albedo * vec3(1.36, 0.94, 0.60);
        albedo = mix(albedo, warm_band, max(stripe, border_band * 0.75) * p_strength * 1.4);
        albedo *= mix(0.90, 1.06, weave * p_strength + 0.5);
    } else if (kind == 6) {
        // Precision desk mat / drafting grid
        vec2 gf = abs(fract(sp * 8.0) - 0.5);
        float line_minor = smoothstep(0.472, 0.495, max(gf.x, gf.y));
        vec2 gf_maj = abs(fract(sp * 1.6) - 0.5);
        float line_major = smoothstep(0.486, 0.498, max(gf_maj.x, gf_maj.y));
        float grid = max(line_minor * 0.35, line_major * 0.85);
        albedo = mix(albedo, albedo + vec3(0.10, 0.14, 0.16), grid * p_strength);
    } else if (kind == 7) {
        // Deck tile checker
        vec2 ci = floor(sp);
        float chk = mod(ci.x + ci.y, 2.0);
        albedo *= mix(1.0 - p_strength * 0.22, 1.0 + p_strength * 0.12, chk);
    } else if (kind == 8) {
        // Bot-dock diagonal industrial caution stripe
        float diag = fract((sp.x + sp.y) * 3.5);
        float band = smoothstep(0.46, 0.50, diag) - smoothstep(0.96, 1.0, diag);
        albedo = mix(albedo, vec3(0.06, 0.065, 0.075), band * clamp(p_strength * 2.0, 0.0, 0.92));
    } else if (kind == 9) {
        // Organic plant leaf variation
        float v = 0.5 + 0.5 * sin(lpos.x * 32.0 + lpos.y * 24.0 + lpos.z * 29.0);
        albedo *= mix(0.82, 1.18, v * p_strength * 2.0);
    } else if (kind == 16) {
        // Programmatic city plaza & boulevard flagstones (atlas row 6)
        vec2 cell_id = floor(sp);
        vec2 fuv = clamp(fract(sp), 0.75 / 64.0, 63.25 / 64.0);
        int col = int(floor(hash21(cell_id + vec2(17.0, 31.0)) * 8.0));
        vec4 tx = texture(u_facade_atlas, (vec2(float(col), 6.0) + fuv) * 0.125);
        float str = clamp(p_strength, 0.0, 1.0);
        if (tx.a >= 0.502) {
            float es = (tx.a - 0.502) / 0.498;
            albedo = tx.rgb * 0.45;
            rough = 0.24;
            emission += tx.rgb * es * 1.15 * str;
        } else {
            float sm = tx.a / 0.498;
            albedo = mix(albedo, clamp(albedo * (tx.rgb * 2.0), vec3(0.02), vec3(1.0)), str);
            rough = clamp(mix(rough, 1.0 - sm * 0.80, str * 0.75), 0.08, 0.96);
        }
    } else if (kind >= 10 && kind <= 17) {
        // Programmatically generated multi-district building facade atlas (rows 0..5, 7)
        float str = clamp(p_strength, 0.0, 1.0);
        if (an.y >= 0.68 && kind != 17) {
            // Horizontal rooftop / soffit of building primitive -> technical roof cladding (row 7, cols 4..7)
            vec2 ruv = wpos.xz * max(p_scale, 0.1);
            vec2 rcell = floor(ruv);
            vec2 rfuv = clamp(fract(ruv), 0.75 / 64.0, 63.25 / 64.0);
            int rcol = 4 + int(floor(hash21(rcell + vec2(9.0, 23.0)) * 4.0));
            vec4 rtx = texture(u_facade_atlas, (vec2(float(rcol), 7.0) + rfuv) * 0.125);
            float rsm = min(rtx.a, 0.498) / 0.498;
            albedo = mix(albedo, clamp(albedo * (rtx.rgb * 1.65), vec3(0.02), vec3(0.95)), str);
            rough = clamp(mix(rough, 1.0 - rsm * 0.72, str * 0.7), 0.12, 0.95);
        } else {
            float u_coord;
            float v_coord;
            if (an.y >= 0.85) {
                u_coord = wpos.x;
                v_coord = wpos.z;
            } else {
                u_coord = (an.x > an.z) ? ((nrm.x > 0.0) ? -wpos.z : wpos.z) : ((nrm.z > 0.0) ? wpos.x : -wpos.x);
                v_coord = wpos.y;
            }
            vec2 bay_uv = vec2(u_coord, v_coord) * max(p_scale, 0.05);
            vec2 bay_id = floor(bay_uv);
            vec2 fuv = clamp(vec2(fract(bay_uv.x), 1.0 - fract(bay_uv.y)), 0.75 / 64.0, 63.25 / 64.0);

            vec2 bldg_seed = floor(wpos.xz * 0.125) * vec2(13.7, 29.3);
            float h_bay = hash21(bay_id + bldg_seed);
            float h_room = hash21(bay_id * 1.73 + bldg_seed + vec2(41.2, 19.8));

            int row = (kind == 17) ? 7 : (kind - 10);
            int col = (kind == 17) ? int(floor(h_bay * 4.0)) : int(floor(h_bay * 8.0));
            vec4 tx = texture(u_facade_atlas, (vec2(float(col), float(row)) + fuv) * 0.125);

            if (tx.a >= 0.502) {
                float occ_prob = (kind == 15) ? 0.90 : ((kind == 17) ? 0.95 : ((kind == 10) ? 0.76 : 0.62));
                if (h_room < occ_prob) {
                    float es = ((tx.a - 0.502) / 0.498) * mix(0.55, 1.45, fract(h_room * 7.13));
                    vec3 wcol = tx.rgb * mix(vec3(1.06, 0.96, 0.88), vec3(0.90, 1.02, 1.08), fract(h_room * 13.7));
                    albedo = wcol * 0.32;
                    rough = 0.14;
                    emission += wcol * es * 1.70 * clamp(p_strength, 0.25, 1.4);
                } else {
                    // Unlit room window -> sleek sky-reflecting dark glass
                    albedo = vec3(0.05, 0.065, 0.095);
                    rough = 0.09;
                }
            } else {
                float sm = tx.a / 0.498;
                albedo = mix(albedo, clamp(albedo * (tx.rgb * 2.0), vec3(0.02), vec3(1.0)), str);
                rough = clamp(mix(rough, 1.0 - sm * 0.86, str * 0.80), 0.06, 0.96);
            }
        }
    }
}

vec3 shade_light(
    vec3 N,
    vec3 V,
    vec3 L,
    vec3 light_rgb,
    vec3 diff_col,
    vec3 f0,
    float rough,
    float sheen
) {
    float ndl = max(dot(N, L), 0.0);
    if (ndl <= 0.0) return vec3(0.0);

    vec3 H = normalize(L + V);
    float ndh = max(dot(N, H), 0.0);
    float vdh = max(dot(V, H), 0.0);

    // Cheap normalized Blinn-Phong / GGX approximation
    float alpha = max(rough * rough, 0.008);
    float spec_pow = max(2.0 / (alpha * alpha) - 2.0, 2.0);
    spec_pow = min(spec_pow, 512.0);
    float D = ((spec_pow + 2.0) * 0.15915494) * pow(ndh, spec_pow);
    vec3 F = f0 + (1.0 - f0) * pow(1.0 - vdh, 5.0);
    vec3 spec = D * F * 0.25;

    // Optional soft fabric sheen on grazing angles
    float rim = sheen * pow(1.0 - max(dot(N, V), 0.0), 3.0);

    return (diff_col + spec + vec3(rim * 0.15)) * light_rgb * ndl;
}

void main() {
    MatGpu mat = mats[v_mat_id];
    if (int(mat.pattern.x + 0.5) == 19) discard;

    vec3 cam_pos = u_fs_params[0].xyz;
    vec3 sun_dir = normalize(u_fs_params[1].xyz);
    float sun_int = u_fs_params[1].w;
    vec3 sun_col = u_fs_params[2].xyz * sun_int;
    float amb_str = u_fs_params[2].w;
    vec3 hemi_sky = u_fs_params[3].xyz;
    float fog_dens = u_fs_params[3].w;
    vec3 hemi_gnd = u_fs_params[4].xyz;
    vec3 fog_col = u_fs_params[5].xyz;

    float nlen = length(v_normal);
    vec3 N = (nlen > 1e-5) ? (v_normal / nlen) : vec3(0.0, 1.0, 0.0);
    vec3 to_cam = cam_pos - v_world_pos;
    float dist = length(to_cam);
    vec3 V = (dist > 1e-5) ? (to_cam / dist) : vec3(0.0, 0.0, 1.0);

    vec3 albedo = mat.albedo_rough.rgb;
    float rough = clamp(mat.albedo_rough.w, 0.05, 0.99);
    float metallic = clamp(mat.emissive_metal.w, 0.0, 1.0);
    vec3 emission = mat.emissive_metal.rgb;
    int p_kind = int(mat.pattern.x + 0.5);
    float sheen = mat.pattern.w;
    float transmission = clamp(mat.optic.x, 0.0, 1.0);
    // Pass id: 0 opaque, 1 plasma, 2 glass, 3 reflected opaque scene.
    // Plasma (transmission > 0.9) never writes depth. Glass is a clear pane.
    float pass_id = u_fs_params[4].w;
    bool is_plasma = transmission > 0.90;
    bool is_glass = transmission > 0.20 && !is_plasma;
    bool is_mirror = p_kind == 18;
    bool is_live_mirror = is_mirror && dot(N, u_fs_params[30].xyz) > 0.90;
    bool opaque_pass = pass_id < 0.5;
    bool plasma_pass = pass_id > 0.5 && pass_id < 1.5;
    bool glass_pass = pass_id > 1.5 && pass_id < 2.5;
    bool mirror_scene_pass = pass_id > 2.5;
    if (opaque_pass && (is_plasma || is_glass)) discard;
    if (plasma_pass && !is_plasma) discard;
    if (glass_pass && !is_glass) discard;
    if (mirror_scene_pass) {
        vec4 mirror_plane = u_fs_params[30];
        if (dot(v_world_pos, mirror_plane.xyz) + mirror_plane.w < 0.004) discard;
        if (is_plasma || is_glass || is_mirror) discard;
    }
    float ior = clamp(mat.optic.y, 1.0, 2.5);
    float clearcoat = clamp(mat.optic.z, 0.0, 1.0);
    float coat_rough = clamp(mat.optic.w, 0.02, 0.6);

    apply_pattern(p_kind, mat.pattern.y, mat.pattern.z, v_world_pos, v_local_pos, N, v_uv_ao.xy, albedo, rough, emission);

    float ao = clamp(v_uv_ao.z, 0.15, 1.0);
    float bevel_edge = v_uv_ao.w;

    // Subtle crisp edge highlight on chamfered bevels so retro hardware edges pop
    rough = max(rough - bevel_edge * 0.08, 0.05);

    // Dielectric F0 from IOR (glass / clearcoat), metals still tint with albedo
    float f0_d = pow((ior - 1.0) / (ior + 1.0), 2.0);
    vec3 diff_col = albedo * (1.0 - metallic) * (1.0 - transmission) * 0.318309886;
    vec3 f0 = mix(vec3(f0_d), albedo, metallic);

    // 1. Cabin hemisphere ambient + richer environment reflection (metals + glass)
    vec3 hemi = mix(hemi_gnd, hemi_sky, 0.5 + 0.5 * N.y) * amb_str * ao;
    vec3 R = reflect(-V, N);
    vec3 env_refl = mix(hemi_gnd * 0.85, hemi_sky * 1.55, smoothstep(-0.35, 0.72, R.y));
    // Fake distant window / star streak in the reflection lobe
    env_refl += sun_col * 0.22 * pow(max(dot(R, sun_dir), 0.0), mix(24.0, 120.0, 1.0 - rough));
    float ndv = max(dot(N, V), 0.0);
    float fres = pow(1.0 - ndv, 5.0);
    float metal_boost = mix(1.0, 1.55, metallic);
    vec3 env_spec = env_refl * mix(f0, vec3(max(1.0 - rough, 0.05)), fres * 0.65) *
        (1.0 - rough * 0.68) * ao * amb_str * 1.35 * metal_boost;

    vec3 color = albedo * (1.0 - metallic * 0.78) * (1.0 - transmission * 0.85) * hemi + env_spec;

    // Transmissive glass / canopy: see-through tint + strong fresnel rim (no OIT needed)
    if (transmission > 0.001) {
        vec3 refr_dir = normalize(mix(-V, refract(-V, N, 1.0 / ior), 0.65));
        vec3 refr_env = mix(hemi_gnd, hemi_sky * 1.25, smoothstep(-0.3, 0.55, refr_dir.y));
        refr_env += sun_col * 0.12 * pow(max(dot(refr_dir, sun_dir), 0.0), 40.0);
        vec3 glass_body = albedo * refr_env * (0.45 + 0.55 * transmission);
        float glass_F = mix(f0_d, 1.0, fres);
        color = mix(glass_body, env_refl * albedo + env_spec, glass_F * (0.55 + 0.45 * transmission));
        color += shade_light(N, V, sun_dir, sun_col * 0.65, vec3(0.0), f0, rough * 0.85, 0.0) * transmission;
    }

    // 2. Directional viewport starlight / sun
    color += shade_light(N, V, sun_dir, sun_col, diff_col, f0, rough, sheen);

    // 3. Up to 12 analytical point lights (stitched add-ons bring their own)
    for (int i = 0; i < 12; i++) {
        vec4 lp = u_fs_params[6 + i * 2];
        vec4 lc = u_fs_params[7 + i * 2];
        if (lc.w < 0.5) continue;

        vec3 lvec = lp.xyz - v_world_pos;
        float d2 = dot(lvec, lvec);
        float inv_r = lp.w;
        float r2 = d2 * (inv_r * inv_r);
        if (r2 >= 1.0) continue;

        float win = 1.0 - r2;
        float atten = (win * win) / (1.0 + 3.2 * r2);
        vec3 L = lvec * inversesqrt(max(d2, 1e-5));
        color += shade_light(N, V, L, lc.rgb * atten, diff_col, f0, rough, sheen);
        if (clearcoat > 0.001) {
            color += shade_light(N, V, L, lc.rgb * atten * clearcoat, vec3(0.0), vec3(0.04), coat_rough, 0.0);
        }
    }

    // 3b. Up to 2 analytical spotlights (equipped or active world flashlights / lamps)
    for (int i = 0; i < 2; i++) {
        vec4 sp = u_fs_params[31 + i * 3];
        vec4 sd = u_fs_params[32 + i * 3];
        vec4 sc = u_fs_params[33 + i * 3];
        if (dot(sc.rgb, sc.rgb) < 1e-4) continue;

        vec3 lvec = sp.xyz - v_world_pos;
        float d2 = dot(lvec, lvec);
        float inv_r = sp.w;
        float r2 = d2 * (inv_r * inv_r);
        if (r2 >= 1.0) continue;

        float inv_d = inversesqrt(max(d2, 1e-5));
        vec3 L = lvec * inv_d;
        float dist_s = d2 * inv_d;
        float theta = dot(-L, sd.xyz);
        float cone = smoothstep(sd.w, sc.w, theta);
        float spill = 0.09 * smoothstep(3.4, 0.25, dist_s) * smoothstep(-0.15, 0.65, theta);
        float beam = max(cone, spill);
        if (beam <= 0.001) continue;

        float win = 1.0 - r2;
        float atten = (win * win) / (1.0 + 1.35 * r2);
        vec3 srgb = sc.rgb * (atten * beam);
        color += shade_light(N, V, L, srgb, diff_col, f0, rough, sheen);
        if (clearcoat > 0.001) {
            color += shade_light(N, V, L, srgb * clearcoat, vec3(0.0), vec3(0.04), coat_rough, 0.0);
        }
    }

    // Clearcoat lobe on directional light (lacquer / wet metal)
    if (clearcoat > 0.001) {
        color += shade_light(N, V, sun_dir, sun_col * clearcoat, vec3(0.0), vec3(f0_d), coat_rough, 0.0);
        color += env_refl * f0_d * clearcoat * (1.0 - coat_rough) * fres * ao * 0.55;
    }

    // 4. Emissive indicators / backlit elements
    color += emission;

    // 5. Subtle atmospheric cabin depth
    if (fog_dens > 1e-5) {
        float fog = 1.0 - exp(-max(dist - 1.2, 0.0) * fog_dens);
        color = mix(color, fog_col, clamp(fog, 0.0, 0.65));
    }

    if (is_plasma) {
        // Clear skin: a faint cycling tint plus a brighter fresnel rim. Never opaque.
        float rim = pow(1.0 - clamp(ndv, 0.0, 1.0), 1.65);
        float alpha = clamp(0.018 + rim * 0.14, 0.0, 0.16);
        vec3 tint = max(albedo * 0.20 + emission, vec3(0.0));
        frag_color = vec4(tint * alpha, alpha);
    } else if (glass_pass) {
        // Shop windows sit near transmission 0.4. The canopy is nearer 0.85:
        // clear through the middle, only a thin rim so the pane still reads as glass.
        float rim = pow(1.0 - clamp(ndv, 0.0, 1.0), 1.7);
        float clarity = smoothstep(0.32, 0.82, transmission);
        float face = mix(0.055, 0.008, clarity);
        float rim_w = mix(0.50, 0.14, clarity);
        float alpha = clamp(face + rim * rim_w, 0.0, mix(0.58, 0.22, clarity));
        vec3 glass_tint = mix(max(color, vec3(0.0)), albedo * 0.22 + vec3(0.015), clarity);
        frag_color = vec4(glass_tint * alpha, alpha);
    } else if (is_live_mirror && !mirror_scene_pass) {
        vec2 mirror_uv = v_mirror_clip.xy / max(v_mirror_clip.w, 1e-5) * 0.5 + 0.5;
        vec3 reflected = texture(u_mirror, mirror_uv).rgb;
        // Keep the glass-silver coating subtle; most of the surface is the live reflected scene.
        reflected *= mix(albedo, vec3(1.0), 0.94);
        frag_color = vec4(max(reflected, vec3(0.0)), 1.0);
    } else {
        frag_color = vec4(max(color, vec3(0.0)), 1.0);
    }
}
