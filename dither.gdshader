shader_type canvas_item;

// Ordered dithering (8x8 Bayer) + limited-palette quantization.
// Drawn on a full-screen ColorRect in a CanvasLayer above the world
// and below the HUD, so only the scenery is dithered.

uniform sampler2D screen_texture : hint_screen_texture, repeat_disable, filter_nearest;
uniform vec4 palette[16];
uniform float dither_strength : hint_range(0.0, 0.5) = 0.10;
uniform float pixel_size : hint_range(1.0, 8.0) = 3.0;
uniform bool dither_enabled = true;

// Recursive Bayer threshold (0..1), no texture lookup needed.
float bayer2(vec2 a) {
	a = floor(a);
	return fract(dot(a, vec2(0.5, a.y * 0.75)));
}
float bayer4(vec2 a) {
	return bayer2(a * 0.5) * 0.25 + bayer2(a);
}
float bayer8(vec2 a) {
	return bayer4(a * 0.5) * 0.25 + bayer2(a);
}

void fragment() {
	// Work on a fixed 960x540 logical grid so the dither pattern
	// keeps the same size at any window size.
	vec2 vp = vec2(960.0, 540.0);
	vec2 grid = floor(UV * vp / pixel_size);
	vec2 uv = (grid * pixel_size + pixel_size * 0.5) / vp;
	vec3 col = texture(screen_texture, uv).rgb;

	if (dither_enabled) {
		float threshold = bayer8(grid) - 0.5;
		col += threshold * dither_strength;
	}

	// Snap to the nearest of the 16 palette colours (luma-weighted).
	vec3 best = palette[0].rgb;
	float best_dist = 1e9;
	for (int i = 0; i < 16; i++) {
		vec3 d = col - palette[i].rgb;
		float dist = dot(d * vec3(0.30, 0.59, 0.11), d);
		if (dist < best_dist) {
			best_dist = dist;
			best = palette[i].rgb;
		}
	}
	COLOR = vec4(best, 1.0);
}
