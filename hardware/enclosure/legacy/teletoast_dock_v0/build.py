"""Generate a solid, unpowered fit model. Dimensions are in mm."""
from pathlib import Path
import math
import struct
from collections import Counter

import numpy as np
from scipy.spatial import Delaunay


def rounded_rectangle(width, height, radius, cx, cz):
    points = []
    for i, (sx, sz) in enumerate(((1, 1), (-1, 1), (-1, -1), (1, -1))):
        for j in range(9):
            angle = math.radians(90 * i + j * 90 / 8)
            points.append((cx + sx * (width / 2 - radius) + radius * math.cos(angle),
                           cz + sz * (height / 2 - radius) + radius * math.sin(angle)))
    return points


def circle(cx, cz, radius):
    return [(cx + radius * math.cos(i * math.tau / 24),
             cz + radius * math.sin(i * math.tau / 24)) for i in range(24)]


def ring(contour, y):
    return [(x, y, z) for x, z in contour]


triangles = []


def wall(a, b):
    for i in range(len(a)):
        j = (i + 1) % len(a)
        triangles.extend(((a[i], b[i], b[j]), (a[i], b[j], a[j])))


def panel(outline, pockets, y, depth):
    loops = [outline, *pockets]
    points = [point for loop in loops for point in loop]
    groups = [i for i, loop in enumerate(loops) for _ in loop]
    face = ring(points, y)
    def facet(vertices):
        triangles.append(tuple(vertices if depth > 0 else reversed(vertices)))
    for ids in Delaunay(points).simplices:
        if groups[ids[0]] and len({groups[i] for i in ids}) == 1:
            continue
        facet([face[i] for i in ids])
    for loop in pockets:
        rim, floor = ring(loop, y), ring(loop, y + depth)
        wall(floor, rim) if depth > 0 else wall(rim, floor)
        for j in range(1, len(loop) - 1):
            facet([floor[0], floor[j], floor[j + 1]])


outline = rounded_rectangle(24, 8, 2, 0, 4)
length = 18
contacts = [circle(x, 4, 0.65) for x in (-4, -2, 0, 2, 4)]
panel(outline, contacts, 0, 0.65)
panel(outline, [rounded_rectangle(9, 3.4, 1.4, 0, 4)], length, -1)
wall(ring(outline, 0), ring(outline, length))

# Verify a closed surface, including all pocket rims.
edges = Counter((a, b) for t in triangles for a, b in zip(t, (*t[1:], t[0])))
assert all(count == 1 and edges[b, a] == 1 for (a, b), count in edges.items())
with Path(__file__).with_name("dock-fit.stl").open("wb") as output:
    output.write(bytes(80) + struct.pack("<I", len(triangles)))
    for triangle in triangles:
        a, b, c = np.asarray(triangle)
        normal = np.cross(b - a, c - a)
        assert np.linalg.norm(normal) > 0
        output.write(struct.pack("<12fH", *(normal / np.linalg.norm(normal)), *a, *b, *c, 0))
