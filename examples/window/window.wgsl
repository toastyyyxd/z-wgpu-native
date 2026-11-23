// Fullscreen triangle with a subtle animated-looking gradient.
struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) uv: vec2<f32>,
};

@vertex
fn vs_main(@builtin(vertex_index) index: u32) -> VertexOutput {
    let x = f32(i32(index) - 1);
    let y = f32(i32(index & 1u) * 2 - 1);
    var out: VertexOutput;
    out.position = vec4<f32>(x * 3.0, y * 3.0, 0.0, 1.0);
    out.uv = vec2<f32>(x * 0.5 + 0.5, y * 0.5 + 0.5);
    return out;
}

@fragment
fn fs_main(in: VertexOutput) -> @location(0) vec4<f32> {
    let uv = in.uv;
    let rings = 0.5 + 0.5 * sin(length(uv - vec2<f32>(0.5)) * 34.0);
    let base = mix(vec3<f32>(0.04, 0.08, 0.30), vec3<f32>(0.45, 0.90, 1.0), uv.y);
    return vec4<f32>(base * (0.55 + 0.45 * rings), 1.0);
}
