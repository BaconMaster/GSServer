// Red night mode. Turns every colour into a shade of pure red.
// Coloured parts get a lift so that green text stays as readable as white text,
// and the power curve darkens grey panels.
// Compile: fxc /T ps_2_0 /E main /Fo NightMode.ps NightMode.fx
sampler2D Input : register(s0);

float4 main(float2 uv : TEXCOORD) : COLOR
{
    float4 c = tex2D(Input, uv);
    // WPF passes premultiplied colours
    float3 rgb = c.rgb / max(c.a, 0.004);
    float high = max(rgb.r, max(rgb.g, rgb.b));
    float low = min(rgb.r, min(rgb.g, rgb.b));
    float shade = pow(saturate(high + 0.35 * (high - low)), 1.4);
    return float4(shade * c.a, 0, 0, c.a);
}
