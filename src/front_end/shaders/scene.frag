#version 450
layout(location = 0) in vec2 uv_a;
layout(location = 1) in vec2 uv_b;
layout(location = 2) in vec4 colour;
layout(location = 3) in float depth;
layout(set = 2, binding = 0) uniform sampler2D layer_a;
layout(set = 2, binding = 1) uniform sampler2D layer_b;
layout(set = 3, binding = 0) uniform Material {
	float cutoff;
	float two_layers;
	float brightness;
	float blended;
};
layout(location = 0) out vec4 final_colour;
const vec3 fog_colour = vec3(0.59, 0.71, 0.82);

void main() {
	vec4 a = texture(layer_a, uv_a);
	vec4 b = texture(layer_b, uv_b);
	// two layers: vertex alpha weights B over A and the surface is solid; one layer: alpha is the surface's
	vec3 rgb = mix(a.rgb, b.rgb, two_layers * b.a * colour.a) * colour.rgb * brightness;
	float alpha = two_layers > 0.5 ? 1.0 : a.a * colour.a;
	if (cutoff > 0.0 && alpha < cutoff) discard;
	float fog = clamp((depth - 25.0) / 900.0, 0.0, 1.0);
	// only a blended material lets its alpha through; others keep masks and the like in their textures' alpha
	final_colour = vec4(mix(rgb, fog_colour, fog), blended > 0.5 ? alpha : 1.0);
}
