"""Project ARKit keyframe photos onto a LiDAR triangle mesh and export a colored .glb."""

from __future__ import annotations

import json
import math
import struct
from pathlib import Path
from typing import Any

from PIL import Image, ImageFilter, ImageStat


def _read_lidar_ply(ply_path: Path) -> tuple[list[tuple[float, float, float]], list[tuple[float, float, float]], list[tuple[int, int, int]]]:
    raw = ply_path.read_bytes()
    marker = b"end_header\n"
    idx = raw.find(marker)
    if idx == -1:
        marker = b"end_header\r\n"
        idx = raw.find(marker)
    if idx == -1:
        raise ValueError("Invalid PLY header")

    header_text = raw[:idx].decode("ascii", errors="replace")
    body = raw[idx + len(marker) :]

    vertex_count = 0
    face_count = 0
    in_vertex = False
    vertex_props: list[str] = []
    for line in header_text.splitlines():
        parts = line.strip().split()
        if not parts:
            continue
        if parts[0] == "element" and len(parts) >= 3:
            if parts[1] == "vertex":
                vertex_count = int(parts[2])
                in_vertex = True
            elif parts[1] == "face":
                face_count = int(parts[2])
                in_vertex = False
            else:
                in_vertex = False
        elif parts[0] == "property" and in_vertex and len(parts) >= 3:
            vertex_props.append(parts[-1])

    has_normals = "nx" in vertex_props and "ny" in vertex_props and "nz" in vertex_props
    v_stride = len(vertex_props) * 4
    if vertex_count <= 0 or v_stride < 12:
        raise ValueError("Unsupported vertex layout in PLY")

    verts: list[tuple[float, float, float]] = []
    norms: list[tuple[float, float, float]] = []
    unpack_v = struct.Struct("<6f" if has_normals else "<3f").unpack_from
    off = 0
    for _ in range(vertex_count):
        vals = unpack_v(body, off)
        verts.append((vals[0], vals[1], vals[2]))
        if has_normals:
            norms.append((vals[3], vals[4], vals[5]))
        else:
            norms.append((0.0, 1.0, 0.0))
        off += v_stride

    faces: list[tuple[int, int, int]] = []
    for _ in range(face_count):
        if off >= len(body):
            break
        n_idx = body[off]
        off += 1
        idxs = struct.unpack_from(f"<{n_idx}i", body, off)
        off += 4 * n_idx
        for k in range(1, len(idxs) - 1):
            faces.append((idxs[0], idxs[k], idxs[k + 1]))

    return verts, norms, faces


def _subdivide_large_triangles(
    verts: list[tuple[float, float, float]],
    norms: list[tuple[float, float, float]],
    faces: list[tuple[int, int, int]],
    edge_threshold: float = 0.08,
    max_verts: int = 85000,
) -> tuple[list[tuple[float, float, float]], list[tuple[float, float, float]], list[tuple[int, int, int]]]:
    """One-pass midpoint subdivision on large triangles so vertex colors stay sharp."""
    verts = list(verts)
    norms = list(norms)
    edge_cache: dict[tuple[int, int], int] = {}
    new_faces: list[tuple[int, int, int]] = []
    thresh2 = edge_threshold * edge_threshold

    def midpoint(i: int, j: int) -> int:
        key = (i, j) if i < j else (j, i)
        if key in edge_cache:
            return edge_cache[key]
        a, b = verts[i], verts[j]
        na, nb = norms[i], norms[j]
        nv = ((a[0] + b[0]) * 0.5, (a[1] + b[1]) * 0.5, (a[2] + b[2]) * 0.5)
        nx, ny, nz = (na[0] + nb[0]) * 0.5, (na[1] + nb[1]) * 0.5, (na[2] + nb[2]) * 0.5
        nlen = math.sqrt(nx * nx + ny * ny + nz * nz) or 1.0
        idx = len(verts)
        verts.append(nv)
        norms.append((nx / nlen, ny / nlen, nz / nlen))
        edge_cache[key] = idx
        return idx

    def d2(p: tuple[float, float, float], q: tuple[float, float, float]) -> float:
        return (p[0] - q[0]) ** 2 + (p[1] - q[1]) ** 2 + (p[2] - q[2]) ** 2

    for i0, i1, i2 in faces:
        if len(verts) < max_verts:
            p0, p1, p2 = verts[i0], verts[i1], verts[i2]
            if max(d2(p0, p1), d2(p1, p2), d2(p2, p0)) > thresh2:
                m01 = midpoint(i0, i1)
                m12 = midpoint(i1, i2)
                m20 = midpoint(i2, i0)
                new_faces.extend(
                    [
                        (i0, m01, m20),
                        (i1, m12, m01),
                        (i2, m20, m12),
                        (m01, m12, m20),
                    ]
                )
                continue
        new_faces.append((i0, i1, i2))

    return verts, norms, new_faces


def _score_sharpness(img_path: Path) -> float:
    with Image.open(img_path) as im:
        gray = im.convert("L").resize((240, 180), Image.Resampling.BILINEAR)
        return float(ImageStat.Stat(gray.filter(ImageFilter.FIND_EDGES)).var[0])


def _project_colors(
    verts: list[tuple[float, float, float]],
    norms: list[tuple[float, float, float]],
    dataset_dir: Path,
    max_cams: int = 50,
) -> list[tuple[int, int, int, int]]:
    transforms_path = dataset_dir / "transforms.json"
    if not transforms_path.exists():
        return [(215, 218, 214, 255)] * len(verts)

    transforms = json.loads(transforms_path.read_text(encoding="utf-8"))
    fl_x = float(transforms.get("fl_x") or 900.0)
    fl_y = float(transforms.get("fl_y") or fl_x)
    cx = float(transforms.get("cx") or 640.0)
    cy = float(transforms.get("cy") or 480.0)

    frames = transforms.get("frames", [])
    scored: list[tuple[float, dict[str, Any]]] = []
    for f in frames:
        p = dataset_dir / f["file_path"]
        if p.exists():
            try:
                scored.append((_score_sharpness(p), f))
            except Exception:
                continue

    if len(scored) > max_cams:
        scored.sort(key=lambda x: x[0], reverse=True)
        chosen = [f for _, f in scored[:max_cams]]
    else:
        chosen = [f for _, f in scored]

    cams = []
    for f in chosen:
        p = dataset_dir / f["file_path"]
        m = f["transform_matrix"]
        rx = (m[0][0], m[1][0], m[2][0])
        ry = (-m[0][1], -m[1][1], -m[2][1])
        rz = (-m[0][2], -m[1][2], -m[2][2])
        tx, ty, tz = m[0][3], m[1][3], m[2][3]
        with Image.open(p) as im:
            ow, oh = im.size
            tw, th = max(1, ow // 2), max(1, oh // 2)
            rgb = im.convert("RGB").resize((tw, th), Image.Resampling.BILINEAR)
            pixels = rgb.load()
        cams.append((rx, ry, rz, tx, ty, tz, ow, oh, tw, th, pixels))

    colors: list[tuple[int, int, int, int]] = []
    for (vx, vy, vz), (nx, ny, nz) in zip(verts, norms):
        best_score = -1.0
        best_rgb = (212, 215, 210, 255)
        for rx, ry, rz, tx, ty, tz, ow, oh, tw, th, pixels in cams:
            dx = vx - tx
            dy = vy - ty
            dz = vz - tz
            zc = dx * rz[0] + dy * rz[1] + dz * rz[2]
            if zc <= 0.25 or zc > 6.5:
                continue
            xc = dx * rx[0] + dy * rx[1] + dz * rx[2]
            yc = dx * ry[0] + dy * ry[1] + dz * ry[2]
            u = fl_x * (xc / zc) + cx
            v = fl_y * (yc / zc) + cy
            if u < 4.0 or u >= ow - 4.0 or v < 4.0 or v >= oh - 4.0:
                continue

            dist2 = dx * dx + dy * dy + dz * dz
            dist = math.sqrt(dist2) or 1.0
            # View direction from vertex back to camera
            facing = -(dx * nx + dy * ny + dz * nz) / dist
            if facing < 0.12:
                continue
            # Prefer cameras facing straight onto the surface and closer to it
            score = facing / (dist2 + 0.35)
            if score > best_score:
                best_score = score
                iu = min(tw - 1, max(0, int(u * tw / ow)))
                iv = min(th - 1, max(0, int(v * th / oh)))
                r, g, b = pixels[iu, iv]
                best_rgb = (int(r), int(g), int(b), 255)
        colors.append(best_rgb)
    return colors


def _export_glb(
    out_path: Path,
    verts: list[tuple[float, float, float]],
    norms: list[tuple[float, float, float]],
    colors: list[tuple[int, int, int, int]],
    faces: list[tuple[int, int, int]],
) -> None:
    min_pos = [
        min(v[0] for v in verts),
        min(v[1] for v in verts),
        min(v[2] for v in verts),
    ]
    max_pos = [
        max(v[0] for v in verts),
        max(v[1] for v in verts),
        max(v[2] for v in verts),
    ]

    pos_bytes = bytearray(len(verts) * 12)
    norm_bytes = bytearray(len(verts) * 12)
    col_bytes = bytearray(len(verts) * 4)
    idx_bytes = bytearray(len(faces) * 12)

    pack3f = struct.Struct("<3f").pack_into
    pack4b = struct.Struct("<4B").pack_into
    pack3i = struct.Struct("<3I").pack_into

    for i, ((vx, vy, vz), (nx, ny, nz), (r, g, b, a)) in enumerate(zip(verts, norms, colors)):
        pack3f(pos_bytes, i * 12, vx, vy, vz)
        pack3f(norm_bytes, i * 12, nx, ny, nz)
        pack4b(col_bytes, i * 4, r, g, b, a)

    for i, (a, b, c) in enumerate(faces):
        pack3i(idx_bytes, i * 12, a, b, c)

    bin_buf = bytearray()
    pos_off = 0
    bin_buf.extend(pos_bytes)
    norm_off = len(bin_buf)
    bin_buf.extend(norm_bytes)
    col_off = len(bin_buf)
    bin_buf.extend(col_bytes)
    idx_off = len(bin_buf)
    bin_buf.extend(idx_bytes)
    while len(bin_buf) % 4 != 0:
        bin_buf.append(0)

    gltf = {
        "asset": {"version": "2.0", "generator": "HomeformMeshTexturer"},
        "scene": 0,
        "scenes": [{"nodes": [0]}],
        "nodes": [{"mesh": 0, "name": "LidarColoredMesh"}],
        "materials": [
            {
                "name": "VertexColorMat",
                "pbrMetallicRoughness": {"roughnessFactor": 0.88, "metallicFactor": 0.0},
                "doubleSided": True,
            }
        ],
        "meshes": [
            {
                "primitives": [
                    {
                        "attributes": {"POSITION": 0, "NORMAL": 1, "COLOR_0": 2},
                        "indices": 3,
                        "material": 0,
                    }
                ]
            }
        ],
        "buffers": [{"byteLength": len(bin_buf)}],
        "bufferViews": [
            {"buffer": 0, "byteOffset": pos_off, "byteLength": len(pos_bytes), "target": 34962},
            {"buffer": 0, "byteOffset": norm_off, "byteLength": len(norm_bytes), "target": 34962},
            {"buffer": 0, "byteOffset": col_off, "byteLength": len(col_bytes), "target": 34962},
            {"buffer": 0, "byteOffset": idx_off, "byteLength": len(idx_bytes), "target": 34963},
        ],
        "accessors": [
            {
                "bufferView": 0,
                "componentType": 5126,
                "count": len(verts),
                "type": "VEC3",
                "min": min_pos,
                "max": max_pos,
            },
            {
                "bufferView": 1,
                "componentType": 5126,
                "count": len(verts),
                "type": "VEC3",
            },
            {
                "bufferView": 2,
                "componentType": 5121,
                "normalized": True,
                "count": len(verts),
                "type": "VEC4",
            },
            {
                "bufferView": 3,
                "componentType": 5125,
                "count": len(faces) * 3,
                "type": "SCALAR",
            },
        ],
    }

    json_bytes = bytearray(json.dumps(gltf, separators=(",", ":")).encode("utf-8"))
    while len(json_bytes) % 4 != 0:
        json_bytes.append(0x20)

    total_len = 12 + 8 + len(json_bytes) + 8 + len(bin_buf)
    glb = bytearray()
    glb.extend(struct.pack("<3I", 0x46546C67, 2, total_len))
    glb.extend(struct.pack("<2I", len(json_bytes), 0x4E4F534A))
    glb.extend(json_bytes)
    glb.extend(struct.pack("<2I", len(bin_buf), 0x004E4942))
    glb.extend(bin_buf)
    out_path.write_bytes(bytes(glb))


def build_colored_glb_from_lidar_mesh(mesh_ply_path: Path, dataset_dir: Path, out_glb_path: Path) -> dict[str, Any]:
    """Subdivide raw ARKit LiDAR mesh, project keyframe colors, and export mesh.glb."""
    verts, norms, faces = _read_lidar_ply(mesh_ply_path)
    verts, norms, faces = _subdivide_large_triangles(verts, norms, faces, edge_threshold=0.08, max_verts=85000)
    colors = _project_colors(verts, norms, dataset_dir, max_cams=50)
    _export_glb(out_glb_path, verts, norms, colors, faces)
    return {
        "vertices": len(verts),
        "faces": len(faces),
        "bytes": out_glb_path.stat().st_size,
    }
