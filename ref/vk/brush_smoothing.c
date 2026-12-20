#include "brush_smoothing.h"

#include <math.h>
#include <stdlib.h>

#define SMOOTH_EPSILON 0.001f

typedef struct {
	int a, b, face;
	float mins[3], maxs[3];
} smooth_edge_t;

typedef struct {
	int a, b, state;
	float t, length2;
} smooth_constraint_t;

static float dot3(const float *a, const float *b) {
	return a[0]*b[0] + a[1]*b[1] + a[2]*b[2];
}

static void sub3(const float *a, const float *b, float *out) {
	for (int k = 0; k < 3; ++k) out[k] = a[k] - b[k];
}

static int root(int *parents, int i) {
	while (parents[i] != i) {
		parents[i] = parents[parents[i]];
		i = parents[i];
	}
	return i;
}

static void join(int *parents, int a, int b) {
	a = root(parents, a);
	b = root(parents, b);
	if (a < b) parents[b] = a;
	else parents[a] = b;
}

static int compareEdges(const void *pa, const void *pb) {
	const smooth_edge_t *a = pa, *b = pb;
	if (a->mins[0] != b->mins[0]) return a->mins[0] < b->mins[0] ? -1 : 1;
	return a->a < b->a ? -1 : a->a > b->a;
}

static int samePoint(const float *a, const float *b) {
	float d[3];
	sub3(a, b, d);
	return dot3(d, d) <= SMOOTH_EPSILON * SMOOTH_EPSILON;
}

// Require positive-length shared boundary, not just point contact. Partial edges
// and duplicated BSP vertex/edge indices use the same geometric test.
static int overlap(const smooth_edge_t *a, const smooth_edge_t *b, const float (*p)[3]) {
	float d[3], u[3], v[3];
	for (int k = 0; k < 3; ++k)
		if (a->maxs[k] + SMOOTH_EPSILON < b->mins[k] || b->maxs[k] + SMOOTH_EPSILON < a->mins[k]) return 0;
	sub3(p[a->b], p[a->a], d);
	sub3(p[b->a], p[a->a], u);
	sub3(p[b->b], p[a->a], v);
	const float len2 = dot3(d, d);
	if (len2 < SMOOTH_EPSILON * SMOOTH_EPSILON) return 0;
	const float t0 = dot3(u, d) / len2, t1 = dot3(v, d) / len2;
	for (int k = 0; k < 3; ++k) { u[k] -= t0*d[k]; v[k] -= t1*d[k]; }
	if (dot3(u,u) > SMOOTH_EPSILON * SMOOTH_EPSILON || dot3(v,v) > SMOOTH_EPSILON * SMOOTH_EPSILON) return 0;
	const float lo = fmaxf(0.f, fminf(t0,t1)), hi = fminf(1.f, fmaxf(t0,t1));
	return (hi-lo) * sqrtf(len2) > SMOOTH_EPSILON;
}

static void constrain(smooth_constraint_t *constraints, int *parents, int corner,
	const smooth_edge_t *edge, const float (*positions)[3]) {
	float d[3], v[3];
	sub3(positions[edge->b], positions[edge->a], d);
	sub3(positions[corner], positions[edge->a], v);
	const float len2 = dot3(d,d), t = dot3(d,v) / len2;
	if (t <= 0.f || t >= 1.f || samePoint(positions[corner], positions[edge->a]) ||
		samePoint(positions[corner], positions[edge->b])) return;
	const int r = root(parents, corner);
	if (len2 <= constraints[r].length2) return;
	constraints[r] = (smooth_constraint_t){ root(parents, edge->a), root(parents, edge->b), 0, t, len2 };
}

// Use an explicit stack: malformed chains must not overflow the process stack.
static void resolve(int node, smooth_constraint_t *constraints, float (*output)[3], int *stack) {
	int depth = 0;
	stack[depth++] = node;
	while (depth) {
		int n = stack[depth-1];
		smooth_constraint_t *c = constraints+n;
		if (c->state == 2 || c->length2 == 0.f) {
			c->state = 2;
			--depth;
			continue;
		}
		if (c->state == 0) {
			c->state = 1;
			if (constraints[c->a].state == 0) { stack[depth++] = c->a; continue; }
		}
		if (constraints[c->b].state == 0) { stack[depth++] = c->b; continue; }
		// Cycles fall back to the finite unconstrained normal already in output.
		if (constraints[c->a].state == 2 && constraints[c->b].state == 2) {
			float candidate[3];
			for (int k = 0; k < 3; ++k)
				candidate[k] = output[c->a][k]*(1.f-c->t) + output[c->b][k]*c->t;
			if (dot3(candidate,candidate) > 1e-12f)
				for (int k = 0; k < 3; ++k) output[n][k] = candidate[k];
		}
		c->state = 2;
		--depth;
	}
}

int Brush_ComputeSmoothNormals(const brush_smooth_face_t *faces, int face_count,
	const float (*positions)[3], int corner_count, float (*output)[3],
	brush_smooth_link_fn allow_link, void *context) {
	if (corner_count == 0) return 1;
	int ok = 0, edge_count = 0;
	int *parents = malloc(sizeof(*parents) * corner_count);
	int *edge_parents = malloc(sizeof(*edge_parents) * corner_count);
	int *regions = malloc(sizeof(*regions) * face_count);
	int *stack = malloc(sizeof(*stack) * corner_count);
	double *areas = calloc(face_count, sizeof(*areas));
	double (*sum)[3] = calloc(corner_count, sizeof(*sum));
	smooth_edge_t *edges = malloc(sizeof(*edges) * corner_count);
	smooth_edge_t *spans = malloc(sizeof(*spans) * corner_count);
	smooth_constraint_t *constraints = calloc(corner_count, sizeof(*constraints));
	if (!parents || !edge_parents || !regions || !stack || !areas || !sum || !edges || !spans || !constraints) goto done;
	for (int i = 0; i < corner_count; ++i) { parents[i] = i; edge_parents[i] = i; }
	for (int f = 0; f < face_count; ++f) {
		const brush_smooth_face_t *face = faces+f;
		regions[f] = f;
		for (int j = 0; j < face->count; ++j) {
			const int a = face->first+j, b = face->first+(j+1)%face->count;
			for (int k = 0; k < 3; ++k) output[a][k] = face->normal[k];
			if (face->group == 0) continue;
			smooth_edge_t *edge = edges+edge_count++;
			edge->a = a; edge->b = b; edge->face = f;
			for (int k = 0; k < 3; ++k) {
				edge->mins[k] = fminf(positions[a][k], positions[b][k]);
				edge->maxs[k] = fmaxf(positions[a][k], positions[b][k]);
			}
			if (j >= 2) {
				float u[3], v[3], cross[3];
				sub3(positions[a], positions[face->first], u);
				sub3(positions[a-1], positions[face->first], v);
				cross[0] = u[1]*v[2]-u[2]*v[1];
				cross[1] = u[2]*v[0]-u[0]*v[2];
				cross[2] = u[0]*v[1]-u[1]*v[0];
				areas[f] += 0.5 * sqrt((double)dot3(cross,cross));
			}
		}
	}
	qsort(edges, edge_count, sizeof(*edges), compareEdges);
	// Sweep on X bounds, then reject Y/Z bounds before any line arithmetic.
	for (int i = 0; i < edge_count; ++i) {
		const smooth_edge_t *a = edges+i;
		for (int j = i+1; j < edge_count && edges[j].mins[0] <= a->maxs[0]+SMOOTH_EPSILON; ++j) {
			const smooth_edge_t *b = edges+j;
			if (a->face == b->face || faces[a->face].group != faces[b->face].group ||
				!overlap(a,b,positions) || (allow_link && !allow_link(context,a->face,b->face))) continue;
			join(edge_parents,i,j);
			const int av[2] = {a->a,a->b}, bv[2] = {b->a,b->b};
			for (int x = 0; x < 2; ++x)
				for (int y = 0; y < 2; ++y)
					if (samePoint(positions[av[x]],positions[bv[y]])) join(parents,av[x],bv[y]);
			if (dot3(faces[a->face].normal,faces[b->face].normal) > 0.99999f)
				join(regions,a->face,b->face);
		}
	}
	for (int f = 0; f < face_count; ++f) {
		int r = root(regions,f);
		if (r != f) areas[r] += areas[f];
	}
	for (int f = 0; f < face_count; ++f) {
		const brush_smooth_face_t *face = faces+f;
		if (face->group == 0) continue;
		const double area_weight = pow(fmax(areas[root(regions,f)],1e-12),face->area_power);
		for (int j = 0; j < face->count; ++j) {
			int c = face->first+j, r = root(parents,c);
			float u[3], v[3];
			sub3(positions[face->first+(j+face->count-1)%face->count],positions[c],u);
			sub3(positions[face->first+(j+1)%face->count],positions[c],v);
			const double len = sqrt((double)dot3(u,u)*dot3(v,v));
			const double angle = len > 1e-12 ? acos(fmax(-1.0,fmin(1.0,dot3(u,v)/len))) : 0.0;
			for (int k = 0; k < 3; ++k) sum[r][k] += face->normal[k]*angle*area_weight;
		}
	}
	for (int c = 0; c < corner_count; ++c) {
		if (root(parents,c) != c) continue;
		double len = sqrt(sum[c][0]*sum[c][0]+sum[c][1]*sum[c][1]+sum[c][2]*sum[c][2]);
		if (len > 1e-12)
			for (int k = 0; k < 3; ++k) output[c][k] = (float)(sum[c][k]/len);
	}
	// Overlapping subdivisions need a common span. With staggered BSP cuts
	// [A,C] and [B,D], constraining C to [B,D] and B to [A,C] creates a cycle.
	// Both sides must instead interpolate the endpoints of the whole [A,D] span.
	for (int i = 0; i < edge_count; ++i) {
		if (root(edge_parents,i) == i) spans[i] = edges[i];
	}
	for (int i = 0; i < edge_count; ++i) {
		const int r = root(edge_parents,i);
		const smooth_edge_t *reference = edges+r;
		smooth_edge_t *span = spans+r;
		float direction[3];
		sub3(positions[reference->b],positions[reference->a],direction);
		int axis = 0;
		for (int k = 1; k < 3; ++k)
			if (fabsf(direction[k]) > fabsf(direction[axis])) axis = k;
		const int ends[4] = {span->a,span->b,edges[i].a,edges[i].b};
		for (int k = 0; k < 4; ++k) {
			if (positions[ends[k]][axis] < positions[span->a][axis]) span->a = ends[k];
			if (positions[ends[k]][axis] > positions[span->b][axis]) span->b = ends[k];
		}
	}
	// Retain unnormalized endpoint interpolation until the hit shader.
	for (int i = 0; i < edge_count; ++i) {
		const smooth_edge_t *span = spans+root(edge_parents,i);
		constrain(constraints,parents,edges[i].a,span,positions);
		constrain(constraints,parents,edges[i].b,span,positions);
	}
	for (int c = 0; c < corner_count; ++c)
		if (root(parents,c) == c) resolve(c,constraints,output,stack);
	for (int c = 0; c < corner_count; ++c) {
		const int r = root(parents,c);
		for (int k = 0; k < 3; ++k) output[c][k] = output[r][k];
	}
	ok = 1;
done:
	free(parents); free(edge_parents); free(regions); free(stack); free(areas); free(sum);
	free(edges); free(spans); free(constraints);
	return ok;
}
