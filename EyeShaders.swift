// The eye's three passes on the graphics card, in Metal: the same shaders as ego.js on
// aloeveraz.github.io (EYE, LETTERS, SCREEN), line for line, so the eye is the same eye.
//
// Where they differ is only how Metal is not WebGL:
// - Metal counts pixels from the top, WebGL from the bottom. Each pass works out WebGL's
//   gl_FragCoord (`fc`) and keeps its own sums unchanged; textures made here are stored top
//   down, so a WebGL texture coordinate (u, v) is read at (u, 1 - v).
// - GLSL's mod() floors; Metal's fmod() truncates: gmod() is GLSL's.
// - smoothstep() with its edges the wrong way round is undefined in both; WebGL works it out
//   by the formula, and so does sstep(). pow(x, 2.0) of a negative x is undefined too: sq().
// - Uniforms come in as one array of floats (`u`), unpacked at the head of each pass into
//   the names ego.js gives them.
// SCREEN also carries what the page did round the eye's canvas: the pop as it wakes and the
// jolt as it is slammed shut (CSS animations there), and the switch canvas's ripple and swirl
// into the iris drawn in characters over it (portfolio.js, fx).

enum EyeShaders {
    static let source = #"""
#include <metal_stdlib>
using namespace metal;

constant float TAU = 6.2831853;

struct VOut { float4 position [[position]]; };

vertex VOut fullQuad(uint id [[vertex_id]]) {
    float2 p = float2((id << 1) & 2, id & 2);
    VOut o;
    o.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
    return o;
}

static float gmod(float x, float y) { return x - y * floor(x / y); }
static float2 gmod(float2 x, float y) { return x - y * floor(x / y); }
static float sstep(float a, float b, float x) { float t = clamp((x - a) / (b - a), 0.0, 1.0); return t * t * (3.0 - 2.0 * t); }
static float sq(float x) { return x * x; }
static float hash(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}
static float noise(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash(i), hash(i + float2(1, 0)), f.x), mix(hash(i + float2(0, 1)), hash(i + float2(1, 1)), f.x), f.y);
}
static float fbm(float2 p) {
    float a = 0.5, s = 0.0;
    for (int i = 0; i < 4; i++) {
        s += a * noise(p);
        p = p * 2.03 + 17.1;
        a *= 0.5;
    }
    return s;
}

// ---- FLOW: the aura flowing over the skin, on a quarter of the eye's cells each way: it is
// smooth (its shapes are sixty cells across), and worked out for every cell it was most of
// what the eye cost ----
fragment float4 flow(VOut in [[stage_in]], constant float *u [[buffer(0)]]) {
    float uTime = u[23];
    float2 cell = floor(in.position.xy) * 4.0 + 1.5;
    return float4(fbm(cell * 0.016 + float2(uTime * 0.05, -uTime * 0.035) + fbm(cell * 0.01 - uTime * 0.03) * 2.4), 0.0, 0.0, 1.0);
}

// ---- EYE: the eye, one cell at a time, on a small picture ----
fragment float4 eye(VOut in [[stage_in]], constant float *u [[buffer(0)]], texture2d<float> flowTex [[texture(0)]]) {
    constexpr sampler lin(filter::linear, address::clamp_to_edge);
    float2 uGrid = float2(u[0], u[1]), uEye = float2(u[2], u[3]), uLookAt = float2(u[4], u[5]), uLid = float2(u[6], u[7]);
    float3 uSize = float3(u[8], u[9], u[10]);
    float3x3 uTurn = float3x3(float3(u[11], u[12], u[13]), float3(u[14], u[15], u[16]), float3(u[17], u[18], u[19]));
    float uBall = u[20], uCap = u[21], uIris = u[22], uTime = u[23], uOpen = u[24], uPupil = u[25], uShock = u[26], uTall = u[27];
    float uFollow = u[28], uBirth = u[29], uBlank = u[30], uSkin = u[31], uSleep = u[32];
    const float3 LIGHT = float3(0.26, -0.34, 0.9);

    float2 cell = floor(in.position.xy);
    if (uSleep > 0.999) return float4(0.0);
    float2 r = cell / uGrid;
    float x = cell.x, y = cell.y;
    float uu = clamp((x - uEye.x - uLid.x) / uSize.x, -1.0, 1.0);
    float edge = pow(1.0 - uu * uu, 1.08);
    float middle = uEye.y + uLid.y;
    float born = uBirth;
    float wireIn = sstep(0.0, 0.2, born), wireOut = 1.0 - sstep(0.78, 0.96, born);
    float sealed = sstep(0.86, 0.99, born);
    float veinsIn = sstep(0.4, 0.68, born);
    float irisIn = sstep(0.55, 0.84, born);
    float skinIn = max(sstep(0.66, 0.92, born), uSkin);
    float spin = (1.0 - sstep(0.1, 0.9, born)) * 3.0;
    float opening = mix(2.6, edge, skinIn);
    float top = middle - uOpen * uSize.y * opening, foot = middle + uOpen * uSize.z * opening;
    float lidTop = middle - uOpen * uSize.y * edge, lidFoot = middle + uOpen * uSize.z * edge;
    float dim = mix(0.24 + 0.76 * sstep(0.14, 0.68, r.x), 0.46, uTall) * (0.3 + 0.7 * sstep(0.05, 0.17, r.y));
    float warm = sstep(0.25, 0.95, r.x) * sstep(0.8, 0.1, r.y);
    float cool = sstep(0.7, 0.1, r.x) * sstep(0.3, 1.0, r.y);
    float3 tint = float3(206.0 + warm * 49.0 - cool * 90.0, 190.0 - warm * 70.0 - cool * 20.0, 255.0 - warm * 14.0) / 255.0;
    float3 color = tint;
    const float3 WIRE = float3(0.5, 0.95, 1.0);
    float tone;
    float2 toEye = cell - uEye;
    float wedgeAt = (atan2(toEye.y, toEye.x) / TAU + 0.5) * 10.0;
    float wedge = floor(wedgeAt);
    float due = 0.18 + 0.3 * hash(float2(wedge, 7.0));
    float apart = (1.0 - sstep(due, due + 0.16, born)) * (1.0 - uBlank);
    float mid = (wedge + 0.5) / 10.0 * TAU - TAU * 0.5;
    float2 outward = float2(cos(mid), sin(mid));
    float2 placed = toEye - outward * apart * uBall * 0.5;
    bool gap = apart > 0.0 && dot(placed, outward) < 0.0;
    float seamAt = min(fract(wedgeAt), 1.0 - fract(wedgeAt)) * TAU / 10.0 * length(toEye);
    float seam = (1.0 - sealed) * sstep(1.6, 0.4, seamAt) * (1.0 - uBlank);
    float moving = apart * (1.0 - apart) * 4.0;
    toEye = placed;
    float ringAt = length(toEye) / (uIris * 0.1), angle = atan2(toEye.y, toEye.x);
    float2 fromBall = toEye / uBall;
    float rr = length(fromBall);
    if (y > top && y < foot) {
        float2 flat2 = toEye / uBall;
        float reach = dot(flat2, flat2);
        if (gap) tone = 0.0;
        else if (reach < 1.0) {
            float3 n = float3(flat2, sqrt(1.0 - reach));
            float3 p = uTurn * n;
            p.xy = float2x2(float2(cos(spin), sin(spin)), float2(-sin(spin), cos(spin))) * p.xy;
            float away = acos(clamp(p.z, -1.0, 1.0));
            float k = away / uCap;
            angle = atan2(p.y, p.x);
            ringAt = k * 10.0;
            float light = max(0.0, dot(n, LIGHT));
            tone = 0.05 + 0.6 * pow(light, 1.5);
            float rn = fbm(p.xy / (1.0 + max(p.z, -0.6)) * 13.0);
            float reachOf = mix(2.6, 0.75, veinsIn);
            float vein = pow(1.0 - abs(rn * 2.0 - 1.0), 18.0) * sstep(0.75, 1.9, k) * sstep(reachOf - 0.12, reachOf, k) * step(0.001, veinsIn);
            float tip = pow(1.0 - abs(rn * 2.0 - 1.0), 14.0) * exp(-sq((k - reachOf) / 0.07)) * veinsIn * (1.0 - veinsIn) * 4.0;
            float flare = 0.4 + 0.6 * pow(0.5 + 0.5 * sin(uTime * 1.3 + rn * 22.0), 3.0);
            if (vein * flare > 0.12) {
                tone = max(tone, vein * flare * 1.4);
                color = mix(color, float3(1.0, 0.36, 0.72), 0.85);
            }
            if (tip > 0.2) {
                tone = max(tone, tip);
                color = mix(color, float3(1.0, 0.85, 0.95), 0.8);
            }
            float lat = sstep(0.92, 1.0, abs(fract(away * 5.2 - uTime * 0.03) - 0.5) * 2.0);
            float lon = sstep(0.95, 1.0, abs(fract(angle / TAU * 16.0) - 0.5) * 2.0);
            if (k > 1.04) tone += (0.1 * lat + 0.07 * lon) * (0.3 + light);
            if (k < 1.0) {
                float pupil = 0.36 + uPupil + (1.0 - irisIn) * 0.45;
                float irisKey = (1.0 - k) * 0.85 + fract(angle / TAU + 0.5) * 0.15;
                float irisHere = sstep(irisKey - 0.06, irisKey, irisIn * 1.1) * step(0.001, irisIn);
                float fibre = 0.5 + 0.5 * sin(angle * 34.0 + sin(angle * 9.0 + uTime * 0.3) * 1.6 + uTime * 0.25);
                float fine = 0.5 + 0.5 * sin(angle * 71.0 - uTime * 0.7);
                tone = 0.2 + 0.62 * fibre * sstep(pupil - 0.06, 0.7, k) * sstep(1.0, 0.78, k);
                tone += 0.24 * exp(-sq((k - 0.48) / 0.07)) + 0.12 * fine * sstep(1.0, 0.6, k);
                tone += 0.55 * exp(-sq((k - fract(uTime * 0.17) * 1.25) / 0.045));
                tone += 0.3 * exp(-sq((k - fract(uTime * 0.17 + 0.5) * 1.25) / 0.03));
                tone *= sstep(1.0, 0.9, k) * 0.9 + 0.1;
                color = mix(float3(1.0, 0.5 + k * 0.24, 0.84), float3(0.74, 0.5, 1.0), sstep(0.42, 0.7, k));
                color = mix(color, float3(0.55, 0.58, 1.0), 0.42 * (0.5 + 0.5 * sin(angle * 3.0 + uTime * 0.8)) * sstep(0.5, 0.92, k));
                color = mix(color, float3(0.78, 0.36, 1.0), uFollow * 0.6);
                tone += uFollow * 0.1;
                if (k < pupil) tone = 0.0;
                else tone = max(tone, 0.14 * sstep(pupil * 1.3, pupil, k));
                tone *= 0.42 + 0.72 * light;
                tone = mix(0.05 + 0.6 * pow(light, 1.5), tone, irisHere);
                color = mix(tint, color, irisHere);
            }
            float rim = pow(1.0 - n.z, 2.6);
            tone += rim * 0.6;
            color = mix(color, float3(0.62, 0.42, 1.0), min(1.0, rim * 1.4));
            float2 glint = (toEye - (uLookAt - uEye) * 0.28) / uIris;
            if (born > 0.9 && (length(glint - float2(0.3, -0.34)) < 0.09 || length(glint + float2(0.24, -0.3)) < 0.035)) {
                tone = 1.0;
                color = float3(1.0);
            }
            float bare = (1.0 - skinIn) * (1.0 - uBlank);
            tone *= 1.0 - 0.45 * bare * (0.5 + 0.5 * step(0.5, fract(y * 0.5)));
            color = mix(color, float3(0.86, 0.34, 0.5), 0.5 * bare * (1.0 - irisIn));
            float lines = 16.0 * wireIn;
            float wireLon = step(fract(angle / TAU + 0.5) * 16.0, lines) * sstep(0.9, 1.0, abs(fract(angle / TAU * 16.0) - 0.5) * 2.0);
            float wireLat = step(away / 3.1416 * 9.0, lines) * sstep(0.88, 1.0, abs(fract(away * 2.9) - 0.5) * 2.0);
            float marks = 0.0;
            if (abs(length(toEye) - uIris) < 0.7 || abs(length(toEye) - uIris * (0.36 + uPupil)) < 0.6) marks = step(0.5, fract(atan2(toEye.y, toEye.x) * 12.0));
            if ((abs(toEye.x) < 0.6 || abs(toEye.y) < 0.6) && length(toEye) < uBall) marks = max(marks, step(0.45, fract(length(toEye) * 0.25)));
            float wire = max(max(wireLon, wireLat) * wireIn, marks * wireIn * 0.8) * wireOut;
            tone = max(tone * mix(0.15 + 0.85 * sstep(0.12, 0.5, born), 0.42, uBlank), wire * 0.95);
            color = mix(color, WIRE, wire * 0.85);
            float cut = moving * (sstep(1.4, 0.3, seamAt) + sstep(0.9, 1.0, rr));
            tone = max(tone * (1.0 - seam * 0.85), cut * 0.9);
            color = mix(color, WIRE, min(1.0, cut));
            float fuse = exp(-sq((rr - (1.15 - sealed * 1.3)) / 0.07)) * sealed * (1.0 - sealed) * 4.0;
            tone += fuse * 0.85;
            color = mix(color, float3(0.9, 0.97, 1.0), min(1.0, fuse));
        } else tone = 0.025;
        float under = (y - top) / (uGrid.y * 0.07);
        if (under < 1.0) tone *= 0.15 + 0.85 * under;
        float above = (foot - y) / (uGrid.y * 0.03);
        if (above < 1.0) tone *= 0.5 + 0.5 * above;
    } else {
        float crease = middle - (uSize.y + uGrid.y * 0.085) * pow(edge, 0.8);
        float fold = middle + (uSize.z + uGrid.y * 0.07) * pow(edge, 0.8);
        tone = 0.05 + 0.2 * exp(-sq((y - top) / (uGrid.y * 0.16))) + 0.16 * exp(-sq((y - foot) / (uGrid.y * 0.1)));
        tone *= 1.0 - uSleep;
        tone += 0.46 * exp(-sq((y - crease) / (uGrid.y * 0.009 + 0.9))) * min(1.0, edge * 2.6);
        tone += 0.24 * exp(-sq((y - fold) / (uGrid.y * 0.007 + 0.8))) * min(1.0, edge * 2.6);
        float flow = flowTex.sample(lin, (cell + 0.5) / (float2(flowTex.get_width(), flowTex.get_height()) * 4.0)).r;
        tone += 0.34 * sstep(0.42, 0.78, flow) * (1.0 - uSleep);
        color = mix(color, float3(0.5, 0.42, 1.0), sstep(0.42, 0.72, flow) * 0.6);
        float toLid = min(abs(y - top), abs(y - foot));
        if (edge > 0.02 && toLid < 1.3) tone = abs(y - top) < 1.3 ? 0.92 : 0.6;
        float fromEdge = max(abs(r.x - 0.5) * 2.0, abs(r.y - 0.5) * 2.0);
        tone *= sstep(1.0 - skinIn * 1.15, 1.0 - skinIn * 1.15 + 0.12, fromEdge) * skinIn;
    }
    if (wireOut > 0.0 && edge > 0.02 && (abs(y - lidTop) < 0.7 || abs(y - lidFoot) < 0.7) && step(0.5, fract(x * 0.2)) > 0.0) {
        tone = max(tone, 0.7 * wireIn * wireOut * (1.0 - skinIn * 0.6));
        color = mix(color, WIRE, 0.85);
    }
    float ring = floor(ringAt);
    if (ring > 10.0 && born > 0.7) {
        float way = gmod(ring, 2.0) * 2.0 - 1.0;
        float count = 16.0 + ring * 2.0;
        float at = floor((angle / TAU + 0.5 + uTime * way * (0.012 + 0.03 * hash(float2(ring, 3.0)))) * count);
        float life = hash(float2(ring, at));
        if (life > 0.9 && fract(ringAt) < 0.34) {
            tone = max(tone, 0.55 + 0.45 * sin(uTime * 3.0 + life * 40.0));
            color = mix(color, float3(1.0), 0.6);
        }
    }
    if (uShock >= 0.0) {
        float wave = exp(-sq((length(cell - uLookAt) / uGrid.x - uShock * 1.5) / 0.018)) * (1.0 - uShock);
        tone += wave * 1.3;
        color = mix(color, float3(1.0, 0.78, 0.96), min(1.0, wave * 2.0));
    }
    float level = clamp(tone * (0.35 + 0.65 * dim), 0.0, 1.0);
    float faint = 1.0 - uSleep;
    return float4(color * (0.38 + 0.62 * dim) * faint * level, level * faint);
}

// ---- LETTERS: the eye in characters, and the sleeping line ----
struct LettersU {
    float2 uRes; float3 uGlyph; float uTime, uGlitch, uScramble;
    float2 uRest, uEye; float3 uPointer, uStrain; float uPx, uSleepNow; float3 uRestGlyph;
};
constant float TREMBLE = 0.9, BULGE = 7.5, RAYS = 0.22, RAYS_AT_REST = 0.1, RAY_LENGTH = 14.0, COUNTER = 0.35, SLAM = 1.8;
constant int GLINTS = 6;
constant bool SPARKS = true;

static float4 rest(float2 cell, float time, thread const LettersU &U, thread float &restScramble) {
    restScramble = 0.0;
    float2 d = cell - U.uEye;
    float v = U.uRest.x;
    float strain = U.uStrain.x;
    d.y -= strain * (0.5 + 0.5 * sin(time * 53.0)) * sin(time * 37.0 + d.x * 0.4) * TREMBLE;
    if (abs(d.y) > 22.0) return float4(0.0);
    float reach = U.uRest.y * (0.92 + 0.12 * sin(time * 0.55) + 0.05 * sin(time * 1.37 + 1.0));
    float u = d.x / reach;
    if (abs(u) >= 1.0) return float4(0.0);
    float taper = pow(1.0 - u * u, 0.9);
    float wave = 0.5 + 0.5 * sin(u * 11.0 - time * 2.4) * sin(u * 4.3 + time * 0.9);
    wave = mix(wave, 0.5 + 0.5 * sin(u * 17.0 + time * 3.1), COUNTER);
    float pulseAt = fract(time / 3.4) * 1.3;
    float pulse = exp(-sq((abs(u) - pulseAt) / 0.045)) * (1.0 - pulseAt / 1.3);
    float near = U.uPointer.z * exp(-abs(U.uPointer.y - U.uEye.y) / (30.0 * v));
    float toward = near * exp(-sq((cell.x - U.uPointer.x) / (reach * 0.16)));
    float rippleAt = fract(time * 0.9);
    float ripple = near * exp(-sq((abs(cell.x - U.uPointer.x) - rippleAt * reach * 0.4) / (1.5 * v))) * (1.0 - rippleAt);
    float heart = 0.0, glint = 0.0;
    {
        float p = fract(time / 3.6);
        float beat = p < 0.16 ? mix(0.12, 0.9, sstep(0.0, 0.16, p))
            : p < 0.3 ? mix(0.9, 0.34, sstep(0.16, 0.3, p))
            : p < 0.42 ? mix(0.34, 0.66, sstep(0.3, 0.42, p))
            : p < 0.7 ? mix(0.66, 0.2, sstep(0.42, 0.7, p))
            : mix(0.2, 0.12, sstep(0.7, 1.0, p));
        heart = beat * exp(-sq(u / 0.12));
        float along = reach * 0.82;
        for (int i = 0; i < GLINTS; i++) {
            float slot = float(i);
            float every = 1.7 + 0.9 * slot;
            float at = time / every + hash(float2(slot, 1.7));
            float n = floor(at);
            float h1 = hash(float2(n, slot * 7.0 + 1.0)), h2 = hash(float2(n, slot * 7.0 + 2.0)), h3 = hash(float2(n, slot * 7.0 + 3.0));
            float h4 = hash(float2(n, slot * 7.0 + 4.0)), h5 = hash(float2(n, slot * 7.0 + 5.0));
            if (h1 < 0.3) continue;
            float lasts = min(0.95, (0.8 + 1.5 * h2) / every);
            float t = fract(at) / lasts;
            if (t >= 1.0) continue;
            float from = (h4 * 2.0 - 1.0) * along * 0.55;
            float to = clamp(from + (h3 < 0.5 ? -1.0 : 1.0) * along * (0.45 + 0.7 * h5), -along, along);
            float eased = 1.0 - pow(1.0 - t, 2.2);
            float shine = (0.45 + 0.5 * h2) * (t < 0.3 ? t / 0.3 : t < 0.65 ? mix(1.0, 0.8, (t - 0.3) / 0.35) : 0.8 * (1.0 - t) / 0.35);
            glint += shine * exp(-sq((d.x - mix(from, to, eased)) / (4.5 * v * (0.5 + h5) * mix(0.4, 1.0, eased))));
        }
    }
    float at = (u - U.uStrain.y) * reach;
    float bulge = strain * strain * exp(-sq((u - U.uStrain.y) / 0.22)) * BULGE;
    float open = (0.55 + 0.45 * wave + 1.4 * pulse + 2.4 * toward + 1.3 * ripple + 1.6 * heart + 1.1 * glint + 1.4 * strain * TREMBLE + 2.0 * U.uStrain.z) * taper + bulge * taper;
    float across = abs(d.y) / max(open, 0.05);
    float3 tint = mix(float3(0.74, 0.55, 1.0), float3(1.0, 0.62, 0.92), 0.5 + 0.5 * sin(u * 3.0 + time * 0.45));
    tint = mix(tint, float3(0.6, 0.62, 1.0), (0.5 + 0.5 * sin(-u * 2.1 + time * 0.31 + 2.0)) * 0.6);
    float column = floor(cell.x / 2.0);
    float rayAt = hash(float2(column, floor(time * 6.0)));
    float ray = 0.0;
    float pressing = max(strain, RAYS_AT_REST);
    if (pressing > 0.08 && rayAt > 1.0 - pressing * RAYS && abs(u) < 0.85) {
        float reachOut = (3.0 + RAY_LENGTH * hash(float2(column, 3.1))) * pressing;
        float past = abs(d.y) - open;
        if (past > 0.0 && past < reachOut) ray = (1.0 - past / reachOut) * pressing;
    }
    if (ray > 0.0 && across >= 1.0) {
        restScramble = 0.7;
        return float4(float3(1.0, 0.94, 1.0), ray);
    }
    if (SPARKS && across >= 1.0 && abs(u) < 0.9) {
        float lane = floor(cell.x / 1.5);
        float which = hash(float2(lane, 9.7));
        if (which > 0.72) {
            float rise = fract(time * (0.25 + 0.5 * hash(float2(lane, 2.3))) + which * 7.0);
            float height = open + rise * (6.0 + 8.0 * which);
            if (abs(abs(d.y) - height) < 0.7 && (d.y < 0.0) == (which > 0.86)) {
                restScramble = 0.5;
                return float4(mix(float3(1.0), tint, rise), (1.0 - rise) * 0.55 * taper);
            }
        }
    }
    if (across >= 1.0) return float4(mix(tint, float3(0.42, 0.25, 0.9), 0.5), 0.07 * taper * exp(-(abs(d.y) - open) / (1.5 + 1.5 * v)));
    float core = 1.0 - across * across;
    float bright = core * (0.8 + 0.3 * wave + 0.8 * pulse + 0.6 * toward + 0.8 * ripple + heart + glint + 1.2 * strain + SLAM * U.uStrain.z) * (0.35 + 0.65 * taper);
    float3 color = mix(tint, float3(1.0), sstep(0.2, 0.75, core * taper * (0.7 + 0.3 * wave) + pulse + 0.5 * toward + glint + 0.5 * heart));
    if (bulge > 1.2) {
        float inside = length(float2(at, d.y * 1.6)) / bulge;
        if (inside < 0.38) bright *= 0.05 + inside;
        else if (inside < 0.95) {
            color = mix(float3(1.0, 0.5, 0.86), float3(0.62, 0.42, 1.0), sstep(0.38, 0.95, inside));
            bright = max(bright, 0.55 + 0.4 * sin(atan2(d.y, at) * 17.0 + time * 4.0));
        }
    }
    restScramble = clamp(1.5 * pulse + ripple + 0.4 * toward + 0.6 * glint + 0.55 * strain + U.uStrain.z, 0.0, 0.95);
    return float4(color, clamp(bright, 0.0, 1.0));
}

// ---- CELLS: each character worked out once, on a grid of one pixel per character cell ----
// (it used to be worked out again for every pixel of the cell). Each texel says what goes
// in its cell: rgb its colour, a which character (0 for none). Everything here depends only
// on the cell and the time, exactly as it did per pixel, so the eye is drawn the same.
static LettersU lettersU(constant float *u) {
    LettersU U;
    U.uRes = float2(u[0], u[1]); U.uGlyph = float3(u[2], u[3], u[4]); U.uTime = u[5]; U.uGlitch = u[6]; U.uScramble = u[7];
    U.uRest = float2(u[8], u[9]); U.uEye = float2(u[10], u[11]); U.uPointer = float3(u[12], u[13], u[14]);
    U.uStrain = float3(u[15], u[16], u[17]); U.uPx = u[18]; U.uSleepNow = u[19]; U.uRestGlyph = float3(u[20], u[21], u[22]);
    return U;
}

// The sleeping line's characters, tiny and packed close.
fragment float4 restCells(VOut in [[stage_in]], constant float *u [[buffer(0)]]) {
    LettersU U = lettersU(u);
    float2 g = U.uRestGlyph.xy;
    float2 ci = floor(in.position.xy);
    float restScramble;
    float4 r = rest((ci + 0.5) * g / U.uPx, U.uTime, U, restScramble);
    float lit = r.a * U.uSleepNow;
    if (lit < 0.12 && hash(ci + floor(U.uTime * 3.0 + hash(ci) * 9.0) * 0.37) > lit * 5.0) lit = 0.0;
    if (lit <= 0.03) return float4(0.0);
    float steps = U.uRestGlyph.z - 1.0;
    float pace = hash(ci + 0.37);
    float tick = floor(U.uTime * (3.0 + 7.0 * pace) + pace * 17.0);
    float index = floor(lit * steps + 0.5);
    if (hash(ci * 1.31 + tick) < 0.15) index += hash(ci + tick * 2.7) < 0.5 ? -1.0 : 1.0;
    if (hash(ci * 2.9 + tick * 1.9) < restScramble) index = 1.0 + floor(hash(ci * 4.1 + tick) * steps);
    index = clamp(index, 1.0, steps);
    return float4(r.rgb * (0.9 + 0.6 * lit), index);
}

// The eye's characters.
fragment float4 cells(VOut in [[stage_in]], constant float *u [[buffer(0)]], texture2d<float> scene [[texture(0)]]) {
    constexpr sampler lin(filter::linear, address::clamp_to_edge);
    LettersU U = lettersU(u);
    float2 ci = floor(in.position.xy);
    float2 corner = ci * U.uGlyph.xy;
    float lit = 0.0, weight = 0.0;
    float3 hue = float3(0.0);
    for (int i = 0; i < 6; i++) {
        float2 onPage = corner + U.uGlyph.xy * float2(float(i % 2) * 0.5 + 0.25, float(i / 2) / 3.0 + 1.0 / 6.0);
        float4 t = scene.sample(lin, onPage / U.uRes, level(0.0));
        lit = max(lit, t.a);
        hue += t.rgb;
        weight += t.a;
    }
    if (lit <= 0.035) return float4(0.0);
    hue /= max(weight, 0.001);
    float steps = U.uGlyph.z - 1.0;
    float pace = hash(ci + 0.37);
    float tick = floor(U.uTime * (2.5 + 7.5 * pace) + pace * 17.0);
    float index = floor(lit * steps + hash(ci * 0.71 + 3.3));
    if (hash(ci * 1.31 + tick) < 0.17) index += hash(ci + tick * 2.7) < 0.5 ? -1.0 : 1.0;
    float acrossScreen = ci.x * U.uGlyph.x / U.uRes.x;
    float sweep = exp(-sq((acrossScreen - fract(U.uTime * 0.06) * 1.6 + 0.3) / 0.035)) * 0.55;
    if (hash(ci * 2.9 + tick * 1.9) < U.uScramble + sweep) index = 1.0 + floor(hash(ci * 4.1 + tick) * steps);
    index = clamp(index, 1.0, steps);
    return float4(hue * (0.95 + 0.65 * lit), index);
}

// ---- The characters, stamped from the cells: the eye's and the sleeping line's, at a
// point of the screen (`px`, its pixels from the top left). Drawn straight onto the screen
// (SCREEN), and at half size for the light to come off (GLOW). ----
static float3 stamp(float2 px, thread const LettersU &U, texture2d<float> cellTex, texture2d<float> glyphs,
                    texture2d<float> restGlyphs, texture2d<float> restTex, sampler s) {
    float2 fc = float2(px.x, U.uRes.y - px.y);
    float3 line = float3(0.0);
    if (U.uSleepNow > 0.001) {
        float2 g = U.uRestGlyph.xy;
        float2 ci = floor(px / g);
        uint2 size = uint2(restTex.get_width(), restTex.get_height());
        float4 c = restTex.read(uint2(clamp(ci, float2(0.0), float2(size) - 1.0)));
        if (c.a >= 1.0) {
            float2 inCell = clamp(px - ci * g, float2(0.5), g - 0.5);
            float ink = restGlyphs.sample(s, float2((c.a * g.x + inCell.x) / (g.x * U.uRestGlyph.z), inCell.y / g.y), level(0.0)).r;
            line = c.rgb * ink;
        }
    }
    if (U.uSleepNow >= 0.999) return line;
    float2 uv = fc / U.uRes;
    float beat = floor(U.uTime * 24.0);
    float band = floor(uv.y * 44.0);
    float tear = (hash(float2(band, beat)) - 0.5) * U.uGlitch * step(0.7, hash(float2(band * 3.1, beat))) * 0.14;
    float2 tp = float2(px.x + tear * U.uRes.x, px.y);
    float2 g = U.uGlyph.xy;
    float2 ci = floor(tp / g);
    uint2 size = uint2(cellTex.get_width(), cellTex.get_height());
    float4 c = cellTex.read(uint2(clamp(ci, float2(0.0), float2(size) - 1.0)));
    if (c.a < 1.0) return line;
    float2 inC = clamp(tp - ci * g, float2(0.5), g - 0.5);
    float ink = glyphs.sample(s, float2((c.a * g.x + inC.x) / (g.x * U.uGlyph.z), inC.y / g.y), level(0.0)).r;
    return c.rgb * ink + line;
}

// ---- GLOW: the characters at half the screen's size (each pixel the average of the four
// under it), and smaller and smaller copies of that, for the light ----
fragment float4 glow(VOut in [[stage_in]], constant float *u [[buffer(0)]],
                     texture2d<float> cellTex [[texture(0)]], texture2d<float> glyphs [[texture(1)]],
                     texture2d<float> restGlyphs [[texture(2)]], texture2d<float> restTex [[texture(3)]]) {
    constexpr sampler lin(filter::linear, address::clamp_to_edge);
    LettersU U = lettersU(u);
    return float4(stamp(floor(in.position.xy) * 2.0 + 1.0, U, cellTex, glyphs, restGlyphs, restTex, lin), 1.0);
}

// ---- DOWN: each smaller copy of the characters, for the light (one bilinear tap is the
// average of the four pixels under it); done here rather than by Metal's own mipmapping,
// which keeps a whole extra screen of memory to do it ----
fragment float4 down(VOut in [[stage_in]], texture2d<float> bigger [[texture(0)]]) {
    constexpr sampler lin(filter::linear, address::clamp_to_edge);
    float2 size = float2(bigger.get_width(), bigger.get_height());
    return bigger.sample(lin, (floor(in.position.xy) * 2.0 + 1.0) / size, level(0.0));
}

// ---- LIGHT: the soft part of the light off the characters (the wider bloom and the shafts
// off those round the pupil), worked out at a quarter of the screen's size: it is blurred
// light, and it was most of what a frame cost ----
fragment float4 light(VOut in [[stage_in]], constant float *u [[buffer(0)]], texture2d<float> lettersTex [[texture(0)]]) {
    constexpr sampler mip(filter::linear, mip_filter::linear, address::clamp_to_edge);
    float2 uRes = float2(u[0], u[1]), uPupilAt = float2(u[2], u[3]);
    float uTime = u[4], uFollow = u[6], uBirth = u[7], uBlank = u[10], uShift = u[11];
    float2 size = float2(u[23], u[24]);
    float2 uv = float2(in.position.x / size.x, 1.0 - in.position.y / size.y);
    // The glow is half size already: each level here is one finer than on the full picture.
    float3 far = (lettersTex.sample(mip, float2(uv.x, 1.0 - uv.y), level(uShift - 2.0)).rgb * 0.45
                  + lettersTex.sample(mip, float2(uv.x, 1.0 - uv.y), level(uShift + 0.5)).rgb * 0.18) * (1.0 + (1.0 - uBirth) * 0.5) * (1.0 - 0.65 * uBlank);
    float3 shafts = float3(0.0);
    float2 toPupil = (uPupilAt - uv) / 9.0;
    float2 walk = uv + toPupil * hash(uv * uRes + uTime);
    float fall = 1.0;
    for (int i = 0; i < 9; i++) {
        shafts += lettersTex.sample(mip, float2(walk.x, 1.0 - walk.y), level(uShift + 2.0)).rgb * fall;
        walk += toPupil;
        fall *= 0.9;
    }
    shafts *= 0.06 * (0.8 + 0.5 * uFollow);
    return float4(far * 0.62 + shafts, 1.0);
}

// ---- SCREEN: the characters, the light off them, and what was round the canvas ----
fragment float4 screen(VOut in [[stage_in]], constant float *u [[buffer(0)]], constant float *lu [[buffer(1)]],
                       texture2d<float> lettersTex [[texture(0)]], texture2d<float> fxGrid [[texture(1)]], texture2d<float> glyphs [[texture(2)]],
                       texture2d<float> lightTex [[texture(3)]], texture2d<float> cellTex [[texture(4)]],
                       texture2d<float> restGlyphs [[texture(5)]], texture2d<float> restTex [[texture(6)]]) {
    LettersU U = lettersU(lu);
    constexpr sampler lin(filter::linear, address::clamp_to_edge);
    constexpr sampler mip(filter::linear, mip_filter::linear, address::clamp_to_edge);
    constexpr sampler near(filter::nearest, address::clamp_to_edge);
    float2 uRes = float2(u[0], u[1]), uPupilAt = float2(u[2], u[3]);
    float uTime = u[4], uTall = u[5], uFollow = u[6], uBirth = u[7], uLattice = u[8], uSleep = u[9], uBlank = u[10], uShift = u[11];
    float popScale = u[12]; float2 popOrigin = float2(u[13], u[14]); float brightness = u[15]; float2 jolt = float2(u[16], u[17]);
    float fxOn = u[18]; float3 fxGlyph = float3(u[19], u[20], u[21]); float fxSeed = u[22];

    // The eye's canvas, moved as the page moved it: the point of it under this pixel.
    float2 top = in.position.xy;
    float2 src = popOrigin + (top - popOrigin) / popScale - jolt;
    float3 color = float3(0.0);
    if (src.x >= 0.0 && src.y >= 0.0 && src.x < uRes.x && src.y < uRes.y) {
        float2 fc = float2(src.x, uRes.y - src.y);
        float2 uv = fc / uRes;
        float3 crisp = stamp(floor(src) + 0.5, U, cellTex, glyphs, restGlyphs, restTex, near);
        float3 base = float3(0.016, 0.008, 0.035);
        float3 nearL = lettersTex.sample(mip, float2(uv.x, 1.0 - uv.y), level(max(0.0, uShift - 3.2))).rgb;
        float3 nearBloom = nearL * 0.9 * (1.0 + (1.0 - uBirth) * 0.5) * (1.0 - 0.65 * uBlank) * 0.62;
        float3 soft = lightTex.sample(lin, float2(uv.x, 1.0 - uv.y)).rgb;
        float quiet = mix(0.38 + 0.62 * sstep(0.1, 0.66, uv.x), 0.6, uTall);
        color = base + crisp + (nearBloom + soft) * quiet;
        float2 onPage = float2(fc.x, uRes.y - fc.y);
        float2 major = gmod(onPage, uLattice), minor = gmod(onPage, uLattice * 0.25);
        float lattice = (major.x < 1.0 || major.y < 1.0) ? 0.09 : (minor.x < 1.0 || minor.y < 1.0) ? 0.03 : 0.0;
        color += float3(0.57, 0.78, 1.0) * lattice * (1.0 - sstep(0.25, 0.85, uBirth)) * (1.0 - uSleep);
        color *= 0.955 + 0.045 * sin(fc.y * 2.2);
        float2 edge = uv - 0.5;
        color *= 1.0 - dot(edge, edge) * 0.72;
        color *= brightness;
    }
    // Over it, the switch canvas's ripple and swirl, in characters: black where it is drawn,
    // and a character in its colour where it is bright enough.
    if (fxOn > 0.5) {
        float2 ci = floor(top / fxGlyph.xy);
        uint2 size = uint2(fxGrid.get_width(), fxGrid.get_height());
        if (ci.x < float(size.x) && ci.y < float(size.y)) {
            float4 f = fxGrid.read(uint2(ci));
            if (f.a * 255.0 >= 6.0) {
                color *= 1.0 - f.a;
                float most = max(max(f.r, f.g), max(f.b, 1.0 / 255.0));
                float lit = min(1.0, pow(most * f.a * 1.6, 0.8));
                if (lit >= 0.04) {
                    float steps = fxGlyph.z - 1.0;
                    float index = floor(lit * steps + hash(ci + fxSeed) * 0.9);
                    if (hash(ci * 1.7 + fxSeed) < 0.12) index += hash(ci * 2.3 + fxSeed) < 0.5 ? -1.0 : 1.0;
                    index = clamp(index, 1.0, steps);
                    float2 g = fxGlyph.xy;
                    float2 inC = clamp(top - ci * g, float2(0.5), g - 0.5);
                    float ink = glyphs.sample(near, float2((index * g.x + inC.x) / (g.x * fxGlyph.z), inC.y / g.y), level(0.0)).r;
                    float ga = ink * min(1.0, 0.55 + 0.6 * lit);
                    color = color * (1.0 - ga) + (f.rgb / most) * ga;
                }
            }
        }
    }
    return float4(color, 1.0);
}
"""#
}
