"""Manufactured geometries and independent exact projection checks for A0."""

from dataclasses import dataclass
from functools import lru_cache
from itertools import product
from math import comb, fsum, lcm, pi, sqrt

import numpy as np

from reference import NODES, basis

LENGTH = .05
DEPTH = 1.
STRETCH = (1, 1.5, 2, 3, 4, 5, 8, 10, 16, 32, 64, 128)
COMBINED = (1, 2, 4, 8, 16, 32)
RADII = tuple(sorted({i / 10000 for low, high, step in
                      ((0, 1000, 250), (1000, 2000, 100), (2000, 2500, 50),
                       (2500, 5000, 250), (5000, 10000, 1000))
                      for i in range(low, high + 1, step)} | {.2499}))
SMOKE_RADII = (0., .1, .2, .2499, .25, .5, 1.)


def directions(count, interior=False):
    axes = [tuple(axis) for axis in np.vstack((np.eye(3), -np.eye(3)))]
    if interior:
        axes.extend((x / sqrt(2), y / sqrt(2), 0.) for x, y in product((-1, 1), repeat=2))
    for i in range(count):
        z = 1 - 2 * (i + .5) / count
        angle = i * pi * (3 - sqrt(5))
        radius = sqrt(1 - z*z)
        axes.append((radius * np.cos(angle), radius * np.sin(angle), z))
    return axes


def straight_nodes(element, corners):
    midsides = (corners + np.roll(corners, -1, axis=0)) / 2
    nodes = np.vstack((corners, midsides))
    return np.vstack((nodes, corners.mean(axis=0))) if element == "quad9" else nodes


def baseline(element, ratio):
    if element == "tri6":
        corners = np.array(((0, 0), (1, 0), (.5, sqrt(3)/2)))
        corners -= corners.mean(axis=0)
    else:
        corners = NODES[element][:4] - .5
    corners *= (LENGTH, LENGTH / ratio)
    return straight_nodes(element, np.column_stack((corners, np.full(len(corners), DEPTH))))


def edge_frames(corners):
    chords = np.roll(corners, -1, axis=0) - corners
    lengths = np.linalg.norm(chords, axis=1)
    tangent = chords / lengths[:, None]
    normal = np.cross(tangent[0], tangent[1])
    normal /= np.linalg.norm(normal)
    radial = np.cross(tangent, normal)
    midsides = corners + chords / 2
    assert np.all(np.sum(radial * (midsides-corners.mean(axis=0)), axis=1) > 0)
    height = np.max(np.einsum("ek,enk->en", radial, midsides[:, None] - corners), axis=1)
    return np.stack((tangent, radial, np.broadcast_to(normal, tangent.shape)), axis=1), lengths, height


@dataclass(frozen=True)
class Trajectory:
    case: str
    element: str
    pattern: str
    ratio: float
    parameter: str
    values: tuple
    offsets: tuple = ()
    direction_id: int | None = None
    centre: str = "fixed"
    limit: float | None = None

    def nodes(self, value):
        nodes = baseline(self.element, value if self.parameter == "stretch" else self.ratio)
        corners_num = 3 if self.element == "tri6" else 4
        corners = nodes[:corners_num]
        if self.parameter == "degrees":
            angle = np.deg2rad(value)
            if self.pattern == "shear":
                nodes[:, 0] += nodes[:, 1] * np.tan(angle)
            else:
                rot = np.array(((np.cos(angle), -np.sin(angle)), (np.sin(angle), np.cos(angle))))
                nodes[:, :2] = nodes[:, :2] @ rot.T
        elif self.case == "A0.2":
            if self.pattern == "corner_in_plane":
                corners[0, :2] += value * (corners.mean(axis=0) - corners[0])[:2]
            elif self.pattern == "corner_normal":
                corners[0, 2] += value * LENGTH
            elif self.pattern == "taper":
                corners[2:4, 0] *= value
            else:
                corners[:, 2] += value * LENGTH * np.array((1, -1, 1, -1))
            nodes = straight_nodes(self.element, corners)
        elif self.case == "A0.5":
            nodes[-1] += value * LENGTH * np.array(self.offsets[0][1])
        elif self.offsets:
            frame, lengths, _ = edge_frames(corners)
            for edge, direction in self.offsets:
                nodes[corners_num + edge] += value * lengths[edge] * (np.asarray(direction) @ frame[edge])
            if self.centre == "quad8_equivalent":
                # Quad8 shape weights at the centre are -1/4 on corners and
                # +1/2 on midsides. Sum before rounding to preserve symmetry.
                nodes[-1] = [fsum((-0.25 if i < 4 else 0.5)*x for i, x in enumerate(column))
                             for column in nodes[:8].T]
        return nodes


def coordinated(edges, seed):
    inward, outward = (0, -1, 0), (0, 1, 0)
    for label, selected, direction in (
        ("M2", range(edges), inward), ("M3", range(edges), outward),
        ("M6", (0, 1), inward), ("M7", (0, 1), outward),
    ):
        yield label, tuple((edge, direction) for edge in selected)
    if edges == 4:
        yield "M4", ((0, inward), (2, inward))
        yield "M5", ((0, outward), (2, outward))
        yield "M8", tuple((edge, (0, (-1)**edge, 0)) for edge in range(edges))
    for sign in (1, -1):
        yield "M9", tuple((edge, (sign, 0, 0)) for edge in range(edges))
    yield "M10", ((0, (1, 0, 0)), (1, (-1, 0, 0)))
    yield "M11", ((0, (-1, 0, 0)), (1, (1, 0, 0)))
    vectors = np.random.default_rng(seed).normal(size=(edges, 3))
    yield "M12", tuple((i, tuple(vector / np.linalg.norm(vector))) for i, vector in enumerate(vectors))


def trajectories(element, profile, sphere, seed):
    edges = 3 if element == "tri6" else 4
    radii = SMOKE_RADII if profile == "smoke" else RADII
    yield Trajectory("A0.1", element, "compression", 1, "stretch", STRETCH)
    yield Trajectory("A0.1", element, "shear", 1, "degrees", (0, 15, 30, 45, 60, 75, 80, 85))
    yield Trajectory("A0.1", element, "rotation", 1, "degrees", (0, 30, 60, 90, 180, 270))
    for pattern in ("corner_in_plane", "corner_normal", "taper", "twist"):
        if edges == 3 and pattern in ("taper", "twist"):
            continue
        values = tuple(1 / 2**i for i in range(6)) if pattern == "taper" else radii
        yield Trajectory("A0.2", element, pattern, 1, "edge_scale" if pattern == "taper" else "alpha", values)
    for ratio in COMBINED:
        selected = range(edges) if profile != "smoke" else (0, 1)
        _, lengths, heights = edge_frames(baseline(element, ratio)[:edges])
        for edge in selected:
            for direction_id, direction in enumerate(directions(sphere)):
                centres = ("fixed", "quad8_equivalent") if element == "quad9" else ("fixed",)
                for centre in centres:
                    threshold = .25 if abs(direction[0]) == 1 else None
                    if edges == 4 and direction == (0, -1, 0):
                        threshold = heights[edge] / lengths[edge]
                        if element == "quad9" and centre == "fixed":
                            threshold /= 3
                    if element == "quad9" and centre == "fixed" and direction == (0, 1, 0):
                        threshold = heights[edge] / lengths[edge]
                    values = with_limit(radii, threshold)
                    offsets = ((edge, direction),)
                    if ratio == 1:
                        yield Trajectory("A0.3", element, "M1", ratio, "alpha", values, offsets, direction_id, centre, threshold)
                    yield Trajectory("A0.6", element, "M1", ratio, "alpha", values, offsets, direction_id, centre, threshold)
        for pattern, offsets in coordinated(edges, seed):
            if ratio != 1 and pattern not in ("M4", "M10"):
                continue
            centres = ("fixed", "quad8_equivalent") if element == "quad9" else ("fixed",)
            for centre in centres:
                threshold = 1 / (2 * ratio) if pattern == "M4" else None
                yield Trajectory("A0.4" if ratio == 1 else "A0.6", element, pattern, ratio,
                                 "alpha", with_limit(radii, threshold), offsets, centre=centre, limit=threshold)
                if ratio == 1 and pattern in ("M4", "M10"):
                    yield Trajectory("A0.6", element, pattern, ratio, "alpha",
                                     with_limit(radii, threshold), offsets, centre=centre, limit=threshold)
    if element == "quad9":
        for direction_id, direction in enumerate(directions(sphere, interior=True)):
            limit = .25 if direction[2] == 0 and max(abs(direction[0]), abs(direction[1])) == 1 else None
            yield Trajectory("A0.5", element, "interior", 1, "alpha", with_limit(radii, limit),
                             ((8, direction),), direction_id, limit=limit)


def with_limit(values, limit):
    if limit is None:
        return values
    return tuple(sorted(set(values) | {x for x in (limit*.9999, limit, limit*1.0001) if x <= values[-1]}))


def integer_polynomial(element, nodes):
    """Exact coefficients of interpolation through the supplied binary64 nodes."""
    powers, inverse = basis(element)
    weights = np.rint(inverse).astype(int)
    assert np.array_equal(weights, inverse)
    ratios = [[float(x).as_integer_ratio() for x in node] for node in nodes]
    denominator = max(d for row in ratios for _, d in row)
    integer_nodes = np.array([[n * (denominator // d) for n, d in row] for row in ratios], dtype=object)
    coeffs = weights.astype(object) @ integer_nodes
    return tuple({tuple(map(int, power)): int(c) for power, c in zip(powers, column) if c} for column in coeffs.T)


def add(a, b, factor=1):
    result = dict(a)
    for k, x in b.items():
        result[k] = result.get(k, 0) + factor*x
    return {k: x for k, x in result.items() if x}


def scale(a, factor):
    return {k: factor*x for k, x in a.items() if factor*x}


def multiply(a, b):
    result = {}
    for (i, j), x in a.items():
        for (k, l), y in b.items():
            key = i+k, j+l
            result[key] = result.get(key, 0) + x*y
    return {k: x for k, x in result.items() if x}


def derivative(a, axis):
    return {(i-(axis == 0), j-(axis == 1)): x * (i, j)[axis]
            for (i, j), x in a.items() if (i, j)[axis]}


def split_polynomial(a, axis, offset):
    degree = max((key[axis] for key in a), default=0)
    result = {}
    for (i, j), coefficient in a.items():
        power = (i, j)[axis]
        scaled = coefficient << (degree-power)
        for k in range(power+1):
            key = (k, j) if axis == 0 else (i, k)
            term = scaled*comb(power, k)*offset**(power-k)
            result[key] = result.get(key, 0) + term
    return {k: x for k, x in result.items() if x}


def positive_on_box(a, subdivisions):
    if bernstein_positive(a):
        return True
    if subdivisions == 0 or not a or all(x <= 0 for x in a.values()):
        return False
    axis = subdivisions % 2
    return all(positive_on_box(split_polynomial(a, axis, offset), subdivisions-1)
               for offset in (0, 1))


def bernstein_positive(a):
    """Strict positivity on the unit box by exact integer Bernstein signs."""
    if not a:
        return False
    m = max(i for i, _ in a)
    n = max(j for _, j in a)
    dx = lcm(*(comb(m, i) for i in range(m+1)))
    dy = lcm(*(comb(n, j) for j in range(n+1)))
    scaled = {(i, j): x*(dx//comb(m, i))*(dy//comb(n, j)) for (i, j), x in a.items()}
    return all(sum(x*comb(k, i)*comb(l, j) for (i, j), x in scaled.items() if i <= k and j <= l) > 0
               for k in range(m+1) for l in range(n+1))


def value_dyadic(a, u, v, shift):
    degree = max((i+j for i, j in a), default=0)
    return sum(x*u**i*v**j << (shift*(degree-i-j)) for (i, j), x in a.items()), degree


def classify(element, nodes, determinant_sample):
    exact = classify_exact(element, nodes.tobytes(), bool(determinant_sample.min() < 0))
    return exact


@lru_cache(maxsize=4096)
def classify_exact(element, data, possible_reversal):
    """Use injectivity of a strictly monotone preconditioned perspective map."""
    x, y, z = integer_polynomial(element, np.frombuffer(data).reshape(-1, 3))
    square = element != "tri6"
    vertices = ((0, 0), (1, 0), (0, 1), (1, 1)) if square else ((0, 0), (1, 0), (0, 1))
    if any(value_dyadic(z, u, v, 0)[0] <= 0 for u, v in vertices):
        return "invalid_depth", "exact_nonpositive_vertex_depth"
    if not bernstein_positive(z):
        return "unresolved", "depth_bound_inconclusive"
    zu, zv = derivative(z, 0), derivative(z, 1)
    a, b, c, d = (add(multiply(derivative(q, axis), z), multiply(q, dz), -1)
                  for q in (x, y) for axis, dz in enumerate((zu, zv)))
    det = add(multiply(a, d), multiply(b, c), -1)
    witnesses = [(2*u, 2*v) for u, v in vertices] + [(1, 1)]
    if possible_reversal:
        witnesses.extend((u, v) for u in range(9) for v in range(9) if square or u+v <= 8)
        signs = [value_dyadic(det, u, v, 3 if index >= len(vertices)+1 else 1)[0]
                 for index, (u, v) in enumerate(witnesses)]
        if min(signs) < 0 < max(signs):
            return "noninjective", "exact_opposite_projected_orientation"
    if any(value_dyadic(det, u, v, 0)[0] == 0 for u, v in vertices):
        return "singular", "exact_zero_projected_vertex_jacobian"
    # A separated coordinate gives an inverse one coordinate at a time.
    if square and len(z) == 1:
        for first, cross, second in ((a, b, d), (d, c, a), (b, a, c), (c, d, b)):
            if not cross and any(positive_on_box(scale(first, sign), 2) and
                                 any(positive_on_box(scale(second, other), 2) for other in (1, -1))
                                 for sign in (1, -1)):
                return "admissible", "exact_bernstein_separated_coordinates"
    anchor = 1 if square else 2
    entries = [value_dyadic(q, 1, 1, anchor) for q in (a, b, c, d)]
    degree = max(k for _, k in entries)
    aa, bb, cc, dd = (x << (anchor*(degree-k)) for x, k in entries)
    orientation = 1 if aa*dd-bb*cc > 0 else -1
    g11 = add(scale(a, orientation*dd), scale(c, -orientation*bb))
    g22 = add(scale(d, orientation*aa), scale(b, -orientation*cc))
    shear = add(add(scale(b, orientation*dd), scale(d, -orientation*bb)),
                add(scale(a, -orientation*cc), scale(c, orientation*aa)))
    margin = add(scale(multiply(g11, g22), 4), multiply(shear, shear), -1)
    if bernstein_positive(g11) and bernstein_positive(margin):
        return "admissible", "exact_bernstein_strict_monotonicity"
    return "unresolved", "monotonicity_bound_inconclusive"
