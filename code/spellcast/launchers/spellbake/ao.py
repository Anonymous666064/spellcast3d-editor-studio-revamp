"""Ambient occlusion at hit points on the high poly (design section 4.4, step L15).

AO is the fraction of cosine-weighted hemisphere directions around the shading normal
that leave the surface without hitting it within ``max_distance``. Directions come from
a Hammersley set of rays * subsamples points: the S x S samples of one texel take
interleaved subsets of it, so together they cover the hemisphere as one well-spread set
of 32 directions per texel. Each texel rotates the set by a Cranley-Patterson offset of
its own (one of ROTATIONS, picked by a hash of the texel index), which turns banding into
fine noise and keeps the result reproducible. Directions below the geometric surface
count as occluded.

The rays are most of a bake's work (32 per texel), so they are built with as little
memory traffic as the arithmetic allows: the rotated sets come from a table made once
(no square root or cosine per ray), the directions are turned into world space in one
float32 pass, and they go to Embree as they are, in batches that stay in the
processor's cache.
"""

from __future__ import annotations

import functools

import numpy as np

from .rays import Scene

RAYS_PER_TEXEL = 32
# Rays cast per occlusion query batch: their float32 origins and directions (12 bytes each)
# stay in the cache of the core that builds them.
_BATCH_RAYS = 1 << 16
# The offsets a texel's set of directions may be rotated by (a power of two).
ROTATIONS = 1024


def rays_per_sample(supersample: int) -> int:
    """K = ceil(32 / S^2): the rays each of a texel's S x S samples casts."""
    return -(-RAYS_PER_TEXEL // (supersample * supersample))


def hammersley(count: int) -> np.ndarray:
    """(count, 2) points (i / count, radical inverse of i in base 2)."""
    i = np.arange(count, dtype=np.uint64)
    bits = i.copy()
    bits = ((bits << np.uint64(16)) | (bits >> np.uint64(16))) & np.uint64(0xFFFFFFFF)
    bits = ((bits & np.uint64(0x55555555)) << np.uint64(1)) | ((bits & np.uint64(0xAAAAAAAA)) >> np.uint64(1))
    bits = ((bits & np.uint64(0x33333333)) << np.uint64(2)) | ((bits & np.uint64(0xCCCCCCCC)) >> np.uint64(2))
    bits = ((bits & np.uint64(0x0F0F0F0F)) << np.uint64(4)) | ((bits & np.uint64(0xF0F0F0F0)) >> np.uint64(4))
    bits = ((bits & np.uint64(0x00FF00FF)) << np.uint64(8)) | ((bits & np.uint64(0xFF00FF00)) >> np.uint64(8))
    return np.stack([i / max(count, 1), bits.astype(np.float64) / 2.0 ** 32], axis=1)


def _mix(texel: np.ndarray) -> np.ndarray:
    """A 64-bit mix of each texel index (splitmix64)."""
    x = np.asarray(texel, dtype=np.uint64) + np.uint64(0x9E3779B97F4A7C15)
    x = (x ^ (x >> np.uint64(30))) * np.uint64(0xBF58476D1CE4E5B9)
    x = (x ^ (x >> np.uint64(27))) * np.uint64(0x94D049BB133111EB)
    x ^= x >> np.uint64(31)
    return x


def texel_rotation(texel: np.ndarray) -> np.ndarray:
    """(n, 2) offsets in [0, 1) from the mix of the texel index."""
    x = _mix(texel)
    low = (x & np.uint64(0xFFFFFFFF)).astype(np.float64) / 2.0 ** 32
    high = (x >> np.uint64(32)).astype(np.float64) / 2.0 ** 32
    return np.stack([low, high], axis=1)


def frame(normal: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
    """Two unit vectors completing each unit normal to an orthonormal basis
    (Duff et al. 2017, branchless)."""
    x, y, z = normal[:, 0], normal[:, 1], normal[:, 2]
    s = np.where(z >= 0.0, 1.0, -1.0)
    a = -1.0 / (s + z)
    b = x * y * a
    t = np.stack([1.0 + s * x * x * a, s * b, -s * x], axis=1)
    bt = np.stack([b, s + y * y * a, -y], axis=1)
    return t, bt


def cosine_directions(normal: np.ndarray, xi: np.ndarray) -> np.ndarray:
    """(n, K, 3) cosine-weighted directions around each unit normal from (n, K, 2) points."""
    r = np.sqrt(xi[..., 0])
    phi = 2.0 * np.pi * xi[..., 1]
    z = np.sqrt(np.maximum(0.0, 1.0 - xi[..., 0]))
    t, b = frame(normal)
    return ((r * np.cos(phi))[..., None] * t[:, None] + (r * np.sin(phi))[..., None] * b[:, None]
            + z[..., None] * normal[:, None])


@functools.lru_cache(maxsize=8)
def direction_table(rays: int, subsamples: int) -> np.ndarray:
    """(ROTATIONS, subsamples, rays, 3) float32: the cosine-weighted directions around +Z that
    sample s of a texel casts when the texel's set is rotated by offset j - the points
    s, s + subsamples, ... of the Hammersley set, moved by texel_rotation(j)."""
    pattern = hammersley(rays * subsamples)
    xi = np.mod(pattern[None] + texel_rotation(np.arange(ROTATIONS))[:, None], 1.0)
    around_z = cosine_directions(np.array([[0.0, 0.0, 1.0]]), xi.reshape(1, -1, 2))
    table = around_z.reshape(ROTATIONS, rays, subsamples, 3).transpose(0, 2, 1, 3)
    table = np.ascontiguousarray(table, dtype=np.float32)
    table.setflags(write=False)
    return table


def _bases(normal: np.ndarray) -> np.ndarray:
    """(n, 3, 3) float32: frame() of each unit normal with the normal as its third row, so a
    direction around +Z times it is that direction around the normal."""
    x, y, z = normal[:, 0], normal[:, 1], normal[:, 2]
    s = np.where(z >= 0, np.float32(1.0), np.float32(-1.0))
    a = np.float32(-1.0) / (s + z)
    b = x * y * a
    basis = np.empty((len(normal), 3, 3), dtype=np.float32)
    basis[:, 0, 0], basis[:, 0, 1], basis[:, 0, 2] = 1.0 + s * x * x * a, s * b, -s * x
    basis[:, 1, 0], basis[:, 1, 1], basis[:, 1, 2] = b, s + y * y * a, -y
    basis[:, 2] = normal
    return basis


def ambient_occlusion(
    scene: Scene,
    points: np.ndarray,
    normals: np.ndarray,
    geometric_normals: np.ndarray,
    texel: np.ndarray,
    sub: np.ndarray,
    *,
    supersample: int,
    max_distance: float,
) -> np.ndarray:
    """(n,) float32 unoccluded fraction at each point.

    ``normals`` are the unit shading normals the hemisphere is built around,
    ``geometric_normals`` the unit normals of the hit triangles (rays start 1e-4 * diag
    off the surface along them, and directions below them count as occluded);
    ``texel`` and ``sub`` are the raster.SampleBand fields of each point."""
    points = np.asarray(points, dtype=np.float64)
    count = len(points)
    rays = rays_per_sample(supersample)
    subsamples = supersample * supersample
    table = direction_table(rays, subsamples)
    reach = scene.in_units(max_distance)
    lift = 1e-4 * scene.diag
    open_fraction = np.empty(count, dtype=np.float32)
    step = max(1, _BATCH_RAYS // rays)
    for start in range(0, count, step):
        part = slice(start, min(start + step, count))
        g = np.asarray(geometric_normals[part], dtype=np.float64)
        rotation = (_mix(texel[part]) & np.uint64(ROTATIONS - 1)).astype(np.intp)
        sample = np.asarray(sub[part], dtype=np.intp) % subsamples
        # (n, K, 3): each sample's directions around its shading normal
        directions = np.matmul(table[rotation, sample], _bases(np.asarray(normals[part], dtype=np.float32)))
        above = np.matmul(directions, g.astype(np.float32)[:, :, None])[..., 0] > 0
        origins = np.repeat(scene.to_units(points[part] + lift * g), rays, axis=0)
        # A direction below the surface is not cast (a ray of no length finds nothing): it counts as occluded.
        hit = scene.occluded_units(origins, directions.reshape(-1, 3), np.where(above, reach, np.float32(0.0)).reshape(-1))
        open_fraction[part] = np.count_nonzero(above & ~hit.reshape(above.shape), axis=1) / rays
    return open_fraction
