// Metal 셰이더 원본. 카메라를 열 때 한 번 컴파일해 프로세스 동안 캐시한다.
// (패키지의 .metal 빌드 설정에 기대지 않고, 같은 원본을 단위 테스트에서도 컴파일·실행해 검증한다)
enum FilmShaders {
    static let source = #"""
#include <metal_stdlib>
using namespace metal;

// Swift FilmUniforms와 같은 순서·크기 (float 16개 = 64바이트)
struct FilmUniforms {
    float exposure, contrast, shadowFade, saturation;
    float temperature, tint, grainAmount, grainSize;
    float halation, bloom, vignette, lutStrength;
    float iso, seed, width, height;
};

constexpr sampler linearClamp(coord::normalized, address::clamp_to_edge, filter::linear);

static inline float luma(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }

static inline float hash12(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

// 선형 RAW 값에 노출·화이트밸런스
static inline float3 exposeWB(float3 c, constant FilmUniforms &u) {
    c *= exp2(u.exposure);
    c *= float3(1.0 + 0.25 * u.temperature, 1.0 - 0.15 * u.tint, 1.0 - 0.25 * u.temperature);
    c *= float3(1.0 + 0.08 * u.tint, 1.0, 1.0 + 0.08 * u.tint);
    return max(c, 0.0);
}

// 하이라이트 롤오프(어깨) → 표시 감마 → S커브 → 섀도 페이드
static inline float3 filmCurve(float3 x, float contrast, float fade) {
    float3 shoulder = x / (1.0 + 0.55 * x);
    float3 d = pow(saturate(shoulder * 1.32), float3(1.0 / 2.2));
    d = mix(d, d * d * (3.0 - 2.0 * d), saturate(contrast));
    return fade + d * (1.0 - fade);
}

// ① 1/4 해상도로 줄이며 밝은 부분만 남김 (선형 RAW에서 1을 넘는 하이라이트 = 할레이션 원천)
kernel void halation_downsample(texture2d<half, access::sample> src [[texture(0)]],
                                texture2d<half, access::write> dst [[texture(1)]],
                                constant FilmUniforms &u [[buffer(0)]],
                                uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 uv = (float2(gid) + 0.5) / float2(dst.get_width(), dst.get_height());
    float2 px = 1.0 / float2(src.get_width(), src.get_height());
    float3 acc = 0.0;
    for (int j = -1; j <= 1; j += 2)
        for (int i = -1; i <= 1; i += 2)
            acc += float3(src.sample(linearClamp, uv + float2(i, j) * px).rgb);
    acc = exposeWB(acc * 0.25, u);
    float m = smoothstep(0.8, 3.0, luma(acc));
    dst.write(half4(half3(acc * m), 1.0h), gid);
}

// ② 분리형 가우시안 (선형 보간을 이용한 9탭)
kernel void blur_pass(texture2d<half, access::sample> src [[texture(0)]],
                      texture2d<half, access::write> dst [[texture(1)]],
                      constant float2 &dir [[buffer(0)]],
                      uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 size = float2(dst.get_width(), dst.get_height());
    float2 uv = (float2(gid) + 0.5) / size;
    float2 d = dir / size;
    half4 c = src.sample(linearClamp, uv) * 0.2270270h;
    c += (src.sample(linearClamp, uv + d * 1.3846154) + src.sample(linearClamp, uv - d * 1.3846154)) * 0.3162162h;
    c += (src.sample(linearClamp, uv + d * 3.2307692) + src.sample(linearClamp, uv - d * 3.2307692)) * 0.0702703h;
    dst.write(c, gid);
}

// ③ 단일 패스 현상: 노출·WB → 할레이션·블룸 합성 → 커브 → 3D LUT → 채도 → 그레인 → 비네팅 (+미세 색수차)
kernel void fused_develop(texture2d<half, access::sample> src [[texture(0)]],
                          texture2d<half, access::sample> halo [[texture(1)]],
                          texture3d<half, access::sample> lut [[texture(2)]],
                          texture2d<half, access::write> dst [[texture(3)]],
                          constant FilmUniforms &u [[buffer(0)]],
                          uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 size = float2(dst.get_width(), dst.get_height());
    float2 uv = (float2(gid) + 0.5) / size;
    float2 fromCenter = uv - 0.5;

    // 가장자리로 갈수록 R·B가 아주 조금 벌어지는 색수차 (읽기 3번, 같은 캐시 라인)
    float2 ca = fromCenter * (0.0009 * length(fromCenter) * 2.0);
    float3 c = float3(float(src.sample(linearClamp, uv + ca).r),
                      float(src.sample(linearClamp, uv).g),
                      float(src.sample(linearClamp, uv - ca).b));
    c = exposeWB(c, u);

    float3 h = float3(halo.sample(linearClamp, uv).rgb);
    c += h * float3(1.0, 0.36, 0.16) * u.halation + h * (0.5 * u.bloom);

    float3 d = filmCurve(c, u.contrast, u.shadowFade);

    const float n = 33.0;
    float3 lutUV = saturate(d) * ((n - 1.0) / n) + 0.5 / n;
    float3 graded = float3(lut.sample(linearClamp, lutUV).rgb);
    d = mix(d, graded, u.lutStrength);

    float l = luma(d);
    d = saturate(l + (d - l) * u.saturation);

    // ISO에 비례하는 절차적 그레인 (중간 밝기에서 가장 강함)
    float2 gp = floor(float2(gid) / max(u.grainSize, 0.5));
    float g = hash12(gp + u.seed) + hash12(gp * 1.37 + u.seed + 17.0) - 1.0;
    float amp = u.grainAmount * 0.075 * sqrt(u.iso / 400.0) * (0.35 + 2.6 * l * (1.0 - l));
    d += g * amp;

    float aspect = size.x / size.y;
    float r = length(fromCenter * float2(aspect, 1.0)) / length(float2(aspect, 1.0) * 0.5);
    d *= 1.0 - u.vignette * smoothstep(0.45, 1.05, r);

    dst.write(half4(half3(saturate(d)), 1.0h), gid);
}

// ④ 다중 노출: 선형 공간에서 7가지 블렌드
kernel void double_exposure(texture2d<half, access::read> a [[texture(0)]],
                            texture2d<half, access::sample> b [[texture(1)]],
                            texture2d<half, access::write> dst [[texture(2)]],
                            constant int &mode [[buffer(0)]],
                            uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 uv = (float2(gid) + 0.5) / float2(dst.get_width(), dst.get_height());
    float3 x = pow(float3(a.read(gid).rgb), 2.2);
    float3 y = pow(float3(b.sample(linearClamp, uv).rgb), 2.2);
    float3 o;
    switch (mode) {
        case 1: o = 1.0 - (1.0 - x) * (1.0 - y); break;                         // 스크린
        case 2: o = x * y; break;                                                // 곱하기
        case 3: o = max(x, y); break;                                            // 밝게
        case 4: o = min(x, y); break;                                            // 어둡게
        case 5: o = select(1.0 - 2.0 * (1.0 - x) * (1.0 - y), 2.0 * x * y, x < 0.5); break; // 오버레이
        case 6: o = min(x + y, 1.0); break;                                      // 더하기
        default: o = 0.5 * (x + y); break;                                       // 반반
    }
    dst.write(half4(half3(pow(saturate(o), 1.0 / 2.2)), 1.0h), gid);
}

// ⑤ 빈티지 렌즈의 회오리 보케: 가장자리일수록 원 둘레 방향으로 흐림
kernel void swirly_bokeh(texture2d<half, access::sample> src [[texture(0)]],
                         texture2d<half, access::write> dst [[texture(1)]],
                         constant float &amount [[buffer(0)]],
                         uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 size = float2(dst.get_width(), dst.get_height());
    float2 uv = (float2(gid) + 0.5) / size;
    float2 p = uv - 0.5;
    float r = length(p * float2(size.x / size.y, 1.0));
    float w = amount * smoothstep(0.25, 0.75, r) * 0.035;
    float2 tangent = float2(-p.y, p.x);
    half4 acc = 0.0h;
    for (int i = -4; i <= 4; i++) acc += src.sample(linearClamp, uv + tangent * (w * float(i) / 4.0));
    dst.write(acc / 9.0h, gid);
}

// 실시간 미리보기: 카메라 프레임(BGRA)을 회전·채우기 하고 같은 룩을 가볍게 적용
struct VOut { float4 pos [[position]]; float2 uv; };

vertex VOut preview_vertex(uint vid [[vertex_id]]) {
    float2 p = float2((vid << 1) & 2, vid & 2);
    VOut o;
    o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
    o.uv = float2(p.x, 1.0 - p.y);
    return o;
}

struct PreviewParams { float2 scale; float rotate; float time; };

fragment half4 preview_fragment(VOut in [[stage_in]],
                                texture2d<half, access::sample> cam [[texture(0)]],
                                texture3d<half, access::sample> lut [[texture(1)]],
                                constant FilmUniforms &u [[buffer(0)]],
                                constant PreviewParams &pp [[buffer(1)]]) {
    float2 uv = (in.uv - 0.5) / pp.scale + 0.5;
    if (pp.rotate > 0.5) uv = float2(uv.y, 1.0 - uv.x);   // 센서는 가로 → 세로 화면
    float3 c = float3(cam.sample(linearClamp, uv).rgb);
    c = pow(c, float3(2.2));
    c = exposeWB(c, u);
    float3 d = filmCurve(c * 0.9, u.contrast, u.shadowFade);
    const float n = 33.0;
    float3 g = float3(lut.sample(linearClamp, saturate(d) * ((n - 1.0) / n) + 0.5 / n).rgb);
    d = mix(d, g, u.lutStrength);
    float l = luma(d);
    d = saturate(l + (d - l) * u.saturation);
    float2 fc = in.uv - 0.5;
    d *= 1.0 - u.vignette * smoothstep(0.45, 1.05, length(fc) / 0.7071);
    float gr = hash12(floor(in.pos.xy / max(u.grainSize, 0.5)) + pp.time) - 0.5;
    d += gr * u.grainAmount * 0.05 * sqrt(u.iso / 400.0);
    return half4(half3(saturate(d)), 1.0h);
}
"""#
}
