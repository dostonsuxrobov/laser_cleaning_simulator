shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_disabled, unshaded, shadows_disabled;

// Dirt vision. The object itself becomes completely invisible; only the dirt
// that is still on it shows, as a softly pulsing highlight - including dirt on
// the far side of a part, seen straight through it. Nothing else in the scene
// is touched. (The object's shadow is kept by cleanable_mesh.gd.)

#include "res://cleanable/aim_ring.gdshaderinc"

uniform sampler2D dirt_mask : hint_default_black, filter_linear, repeat_disable;

// Highlight colors: rust still on top / only the base layer left.
uniform vec3 rust_color : source_color = vec3(1.0, 0.5, 0.12);
uniform vec3 base_color : source_color = vec3(0.35, 0.65, 1.0);
uniform float dirt_opacity : hint_range(0.0, 1.0) = 0.9;

// Gentle breathing of the highlight.
uniform float pulse_speed : hint_range(0.0, 10.0) = 2.5;
uniform float pulse_amount : hint_range(0.0, 0.5) = 0.18;

varying vec3 world_pos;
varying vec3 world_nrm;

void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	world_nrm = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
}

void fragment() {
	vec2 mask = clamp(texture(dirt_mask, UV).rg, vec2(0.0), vec2(1.0));
	float dirt = max(mask.r, mask.g);

	// Remaining dirt: brighter the more there is, breathing slowly.
	// Clean surface: nothing at all.
	float pulse = 1.0 + pulse_amount * sin(TIME * pulse_speed);
	vec3 color = mix(base_color, rust_color, smoothstep(0.0, 0.25, mask.r)) * pulse;
	float alpha = smoothstep(0.02, 0.35, dirt) * dirt_opacity;

	// Aiming ring + heat glow, exactly as in the normal view
	float aim_dist = aim_distance(world_pos, world_nrm);
	vec3 aim = aim_ring(aim_dist, fwidth(aim_dist));
	color = mix(color, aim_heat_color, aim.z * 0.5);
	alpha = max(alpha, aim.z * 0.35);
	color = mix(color, vec3(0.0), aim.y * 0.6);
	alpha = max(alpha, aim.y * 0.6);
	color = mix(color, aim_ring_color, aim.x);
	alpha = max(alpha, aim.x);

	ALBEDO = color;
	ALPHA = alpha;
}
