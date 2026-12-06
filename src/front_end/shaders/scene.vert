#version 450
// Every 3D draw: a mesh with two uv sets and vertex colours, or lines with white textures.
layout(location = 0) in vec3 position;
layout(location = 1) in vec2 uv_a;
layout(location = 2) in vec2 uv_b;
layout(location = 3) in vec4 colour;
layout(set = 1, binding = 0) uniform Placement {
	mat4 model_view_projection;
};
layout(location = 0) out vec2 out_uv_a;
layout(location = 1) out vec2 out_uv_b;
layout(location = 2) out vec4 out_colour;
layout(location = 3) out float depth;

void main() {
	out_uv_a = uv_a;
	out_uv_b = uv_b;
	out_colour = colour;
	gl_Position = model_view_projection * vec4(position, 1.0);
	depth = gl_Position.w;
}
