// Fullscreen triangle without vertex buffers.
struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) uv: vec2<f32>,
};

@vertex
fn vs_main(@builtin(vertex_index) index: u32) -> VertexOutput {
    // Three oversized vertices cover the viewport with one triangle.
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
    let glow = 1.0 - length(uv - vec2<f32>(0.5, 0.55)) * 1.6;
    let base = mix(vec3<f32>(0.05, 0.10, 0.35), vec3<f32>(0.35, 0.85, 1.0), uv.y);
    let colour = base * clamp(glow, 0.15, 1.4);
    return vec4<f32>(colour, 1.0);
}
