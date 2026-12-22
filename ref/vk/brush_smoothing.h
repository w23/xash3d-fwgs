#pragma once

// Independent of BSP/render allocation so the topology and weighting can be tested directly.
typedef struct {
	int first, count, group;
	float normal[3];
	float area_power;
} brush_smooth_face_t;

typedef int (*brush_smooth_link_fn)(void *context, int face_a, int face_b);

// Positions/output contain one entry per polygon corner, not per triangle.
// T-junction outputs deliberately retain the length of the interpolated normal:
// normalizing them here would break continuity after GPU interpolation.
int Brush_ComputeSmoothNormals(const brush_smooth_face_t *faces, int face_count,
	const float (*positions)[3], int corner_count, float (*output)[3],
	brush_smooth_link_fn allow_link, void *context);
