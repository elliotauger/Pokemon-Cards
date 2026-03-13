shader_type spatial;

uniform vec4 base_color : source_color = vec4(0.15, 0.55, 0.12, 1.0);
uniform vec4 stripe_color : source_color = vec4(0.12, 0.48, 0.10, 1.0);
uniform float stripe_width : hint_range(0.5, 10.0) = 3.0;
uniform float stripe_sharpness : hint_range(0.5, 20.0) = 8.0;

void fragment() {
	// Mow stripes running along the Z axis (down the fairway)
	float stripe = sin(UV.x * TAU * stripe_sharpness) * 0.5 + 0.5;
	stripe = smoothstep(0.4, 0.6, stripe);

	vec3 color = mix(base_color.rgb, stripe_color.rgb, stripe);

	// Subtle variation to look more natural
	float grain = fract(sin(dot(UV, vec2(12.9898, 78.233))) * 43758.5453);
	color += (grain - 0.5) * 0.015;

	ALBEDO = color;
	ROUGHNESS = 0.85;
	METALLIC = 0.0;
}
