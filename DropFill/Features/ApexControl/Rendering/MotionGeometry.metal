#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// APEX CONTROL 120fps 배경: 단계 색의 은은한 광원 + 박자에 맞춰 숨 쉬는 링.
// SwiftUI colorEffect로 매 프레임 GPU에서 그린다 (OLED 검정은 0으로 남겨 전력 절약).

[[ stitchable ]] half4 apexAura(float2 position, half4 color, float2 size, float phase, float breath,
                                half4 tint, float intensity) {
    float2 uv = (position - size * 0.5) / max(min(size.x, size.y), 1.0);
    float r = length(uv);
    float beat = 0.5 + 0.5 * sin(phase * 6.2831853);
    float spread = mix(9.0, 4.5, beat);
    float glow = exp(-r * r * spread) * intensity * 0.55;
    float ringR = 0.16 + 0.22 * breath;
    float ring = smoothstep(0.010, 0.0, abs(r - ringR)) * intensity * 0.85;
    float a = clamp(glow + ring, 0.0, 1.0);
    return half4(tint.rgb * half(a), half(a));
}

// 화면 테두리 경고 (위쪽 또는 아래쪽에서 번지는 빛). edge: 0 위, 1 아래
[[ stitchable ]] half4 apexBezel(float2 position, half4 color, float2 size, float edge, float strength, half4 tint) {
    float y = position.y / max(size.y, 1.0);
    float d = edge < 0.5 ? y : 1.0 - y;
    float side = min(position.x, size.x - position.x) / max(size.x, 1.0);
    float a = (exp(-d * 14.0) + exp(-side * 30.0) * 0.35) * strength;
    a = clamp(a, 0.0, 1.0);
    return half4(tint.rgb * half(a), half(a));
}
