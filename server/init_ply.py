"""Prepare filtered Brush training datasets seeded with colored LiDAR init.ply and prune outlier splats."""

from __future__ import annotations

import json
import math
import random
import shutil
import struct
from pathlib import Path
from typing import Any

from PIL import Image, ImageFilter, ImageStat

from mesh_texturer import _read_lidar_ply


def _transform_local_point(lx: float, ly: float, lz: float, m: list[float]) -> tuple[float, float, float]:
    return (
        lx * m[0] + ly * m[4] + lz * m[8] + m[12],
        lx * m[1] + ly * m[5] + lz * m[9] + m[13],
        lx * m[2] + ly * m[6] + lz * m[10] + m[14],
    )


def _sample_box_points(
    item: dict[str, Any],
    count: int,
    rng: random.Random,
    thin_wall: bool = False,
) -> list[tuple[float, float, float]]:
    dims = item.get("dimensions") or [1.0, 1.0, 1.0]
    sx = max(float(dims[0]), 0.02)
    sy = max(float(dims[1]), 0.02)
    sz = max(float(dims[2]), 0.02)
    mat = item.get("transform") or [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]

    pts: list[tuple[float, float, float]] = []
    if thin_wall:
        for _ in range(count):
            lx = rng.uniform(-0.5 * sx, 0.5 * sx)
            ly = rng.uniform(-0.5 * sy, 0.5 * sy)
            pts.append(_transform_local_point(lx, ly, 0.0, mat))
        return pts

    # Sample across the 6 faces of the bounding box weighted roughly by face area
    areas = [sy * sz, sy * sz, sx * sz, sx * sz, sx * sy, sx * sy]
    total = sum(areas) or 1.0
    probs = [a / total for a in areas]
    for _ in range(count):
        r = rng.random()
        acc = 0.0
        face = 5
        for idx, p in enumerate(probs):
            acc += p
            if r <= acc:
                face = idx
                break
        u = rng.uniform(-0.5, 0.5)
        v = rng.uniform(-0.5, 0.5)
        if face == 0:
            lx, ly, lz = -0.5 * sx, u * sy, v * sz
        elif face == 1:
            lx, ly, lz = 0.5 * sx, u * sy, v * sz
        elif face == 2:
            lx, ly, lz = u * sx, -0.5 * sy, v * sz
        elif face == 3:
            lx, ly, lz = u * sx, 0.5 * sy, v * sz
        elif face == 4:
            lx, ly, lz = u * sx, v * sy, -0.5 * sz
        else:
            lx, ly, lz = u * sx, v * sy, 0.5 * sz
        pts.append(_transform_local_point(lx, ly, lz, mat))
    return pts


def _sample_floor_mesh_points(
    floor: dict[str, Any], count: int, rng: random.Random
) -> list[tuple[float, float, float]]:
    pts = floor.get("meshPoints")
    idxs = floor.get("meshIndices")
    if not pts or not idxs or len(idxs) < 3:
        return _sample_box_points(floor, count, rng, thin_wall=False)

    tris: list[tuple[list[float], list[float], list[float], float]] = []
    total_area = 0.0
    for i in range(0, len(idxs) - 2, 3):
        a, b, c = pts[idxs[i]], pts[idxs[i + 1]], pts[idxs[i + 2]]
        ab = (b[0] - a[0], b[1] - a[1], b[2] - a[2])
        ac = (c[0] - a[0], c[1] - a[1], c[2] - a[2])
        cx = ab[1] * ac[2] - ab[2] * ac[1]
        cy = ab[2] * ac[0] - ab[0] * ac[2]
        cz = ab[0] * ac[1] - ab[1] * ac[0]
        mag = math.sqrt(cx * cx + cy * cy + cz * cz)
        if mag <= 1e-9 or (cy / mag) <= 0.5:
            continue
        area = 0.5 * mag
        tris.append((a, b, c, area))
        total_area += area

    if not tris:
        return _sample_box_points(floor, count, rng, thin_wall=False)

    cum: list[float] = []
    acc = 0.0
    for _, _, _, area in tris:
        acc += area / total_area
        cum.append(acc)

    out: list[tuple[float, float, float]] = []
    import bisect

    for _ in range(count):
        ti = min(bisect.bisect_left(cum, rng.random()), len(tris) - 1)
        a, b, c, _ = tris[ti]
        r1 = math.sqrt(rng.random())
        r2 = rng.random()
        w0 = 1.0 - r1
        w1 = r1 * (1.0 - r2)
        w2 = r1 * r2
        out.append(
            (
                w0 * a[0] + w1 * b[0] + w2 * c[0],
                w0 * a[1] + w1 * b[1] + w2 * c[1],
                w0 * a[2] + w1 * b[2] + w2 * c[2],
            )
        )
    return out


def _sample_room_points(room_data: dict[str, Any], target_total: int = 35000) -> list[tuple[float, float, float]]:
    rng = random.Random(42)
    points: list[tuple[float, float, float]] = []

    walls = room_data.get("walls") or []
    floors = room_data.get("floors") or []
    doors = room_data.get("doors") or []
    windows = room_data.get("windows") or []
    objects = room_data.get("objects") or []

    wall_budget = int(target_total * 0.45)
    floor_budget = int(target_total * 0.25)
    opening_budget = int(target_total * 0.10)
    obj_budget = target_total - wall_budget - floor_budget - opening_budget

    if walls:
        per_wall = max(120, wall_budget // len(walls))
        for w in walls:
            points.extend(_sample_box_points(w, per_wall, rng, thin_wall=True))

    if floors:
        per_floor = max(400, floor_budget // len(floors))
        for fl in floors:
            points.extend(_sample_floor_mesh_points(fl, per_floor, rng))

    openings = doors + windows
    if openings:
        per_op = max(80, opening_budget // len(openings))
        for op in openings:
            points.extend(_sample_box_points(op, per_op, rng, thin_wall=True))

    if objects:
        per_obj = max(80, obj_budget // len(objects))
        for obj in objects:
            points.extend(_sample_box_points(obj, per_obj, rng, thin_wall=False))

    return points


def _score_sharpness(img_path: Path) -> float:
    with Image.open(img_path) as im:
        gray = im.convert("L").resize((320, 240), Image.Resampling.BILINEAR)
        edges = gray.filter(ImageFilter.FIND_EDGES)
        return float(ImageStat.Stat(edges).var[0])


def _colorize_points(
    points: list[tuple[float, float, float]],
    transforms: dict[str, Any],
    images_root: Path,
) -> list[tuple[int, int, int]]:
    fl_x = float(transforms.get("fl_x") or 900.0)
    fl_y = float(transforms.get("fl_y") or fl_x)
    cx = float(transforms.get("cx") or 640.0)
    cy = float(transforms.get("cy") or 480.0)

    # Preload small thumbnails (1/4 size) of every sharp frame for fast color projection
    cams = []
    for f in transforms.get("frames", []):
        img_path = images_root / f["file_path"]
        if not img_path.exists():
            continue
        m = f["transform_matrix"]
        # Brush's opengl_c2w_to_pose: negate Y and Z columns of c2w
        rx = (m[0][0], m[1][0], m[2][0])
        ry = (-m[0][1], -m[1][1], -m[2][1])
        rz = (-m[0][2], -m[1][2], -m[2][2])
        tx, ty, tz = m[0][3], m[1][3], m[2][3]
        with Image.open(img_path) as im:
            orig_w, orig_h = im.size
            thumb_w, thumb_h = max(1, orig_w // 4), max(1, orig_h // 4)
            rgb = im.convert("RGB").resize((thumb_w, thumb_h), Image.Resampling.BILINEAR)
            pixels = rgb.load()
        cams.append((rx, ry, rz, tx, ty, tz, orig_w, orig_h, thumb_w, thumb_h, pixels))

    colors: list[tuple[int, int, int]] = []
    for px, py, pz in points:
        best_dist2 = 1e18
        best_rgb = (205, 205, 200)
        for rx, ry, rz, tx, ty, tz, ow, oh, tw, th, pixels in cams:
            dx = px - tx
            dy = py - ty
            dz = pz - tz
            zc = dx * rz[0] + dy * rz[1] + dz * rz[2]
            if zc <= 0.25 or zc > 8.0:
                continue
            xc = dx * rx[0] + dy * rx[1] + dz * rx[2]
            yc = dx * ry[0] + dy * ry[1] + dz * ry[2]
            u = fl_x * (xc / zc) + cx
            v = fl_y * (yc / zc) + cy
            if 4.0 <= u < ow - 4.0 and 4.0 <= v < oh - 4.0:
                dist2 = dx * dx + dy * dy + dz * dz
                if dist2 < best_dist2:
                    best_dist2 = dist2
                    iu = min(tw - 1, max(0, int(u * tw / ow)))
                    iv = min(th - 1, max(0, int(v * th / oh)))
                    r, g, b = pixels[iu, iv]
                    best_rgb = (int(r), int(g), int(b))
        colors.append(best_rgb)
    return colors


def _write_ply(
    ply_path: Path,
    points: list[tuple[float, float, float]],
    colors: list[tuple[int, int, int]],
) -> None:
    header = (
        "ply\n"
        "format binary_little_endian 1.0\n"
        f"element vertex {len(points)}\n"
        "property float x\n"
        "property float y\n"
        "property float z\n"
        "property uchar red\n"
        "property uchar green\n"
        "property uchar blue\n"
        "end_header\n"
    ).encode("ascii")
    buf = bytearray(header)
    pack = struct.Struct("<fffBBB").pack
    for (x, y, z), (r, g, b) in zip(points, colors):
        buf.extend(pack(x, y, z, r, g, b))
    ply_path.write_bytes(bytes(buf))


def prepare_brush_dataset(scan_dir: Path) -> Path:
    """Filter motion-blurred keyframes and seed dataset_train/init.ply from room.json."""
    src_dataset = scan_dir / "dataset"
    src_transforms = src_dataset / "transforms.json"
    transforms = json.loads(src_transforms.read_text(encoding="utf-8"))
    frames = transforms.get("frames", [])

    scored: list[tuple[float, dict[str, Any]]] = []
    for f in frames:
        img_path = src_dataset / f["file_path"]
        if not img_path.exists():
            continue
        try:
            scored.append((_score_sharpness(img_path), f))
        except Exception:
            continue

    if len(scored) > 30:
        # Keep the sharpest 75% (minimum 30 frames) while preserving chronological order
        scored_sorted = sorted(scored, key=lambda x: x[0], reverse=True)
        keep_count = max(30, int(len(scored) * 0.75))
        kept_paths = {f["file_path"] for _, f in scored_sorted[:keep_count]}
        filtered_frames = [f for f in frames if f["file_path"] in kept_paths]
    else:
        filtered_frames = [f for _, f in scored]

    train_dir = scan_dir / "dataset_train"
    if train_dir.exists():
        shutil.rmtree(train_dir)
    images_dst = train_dir / "images"
    images_dst.mkdir(parents=True, exist_ok=True)

    for f in filtered_frames:
        src_img = src_dataset / f["file_path"]
        dst_img = train_dir / f["file_path"]
        shutil.copy2(src_img, dst_img)

    out_transforms = dict(transforms)
    out_transforms["frames"] = filtered_frames

    lidar_mesh_path = scan_dir / "lidar_mesh.ply"
    room_json_path = scan_dir / "room.json"
    pts: list[tuple[float, float, float]] = []

    if lidar_mesh_path.exists() and filtered_frames:
        try:
            mesh_verts, _, _ = _read_lidar_ply(lidar_mesh_path)
            if len(mesh_verts) > 60000:
                step = max(1, len(mesh_verts) // 60000)
                pts = mesh_verts[::step][:60000]
            else:
                pts = mesh_verts
        except Exception as exc:
            print(f"[warn] failed to read lidar_mesh.ply for init.ply: {exc}")

    if not pts and room_json_path.exists() and filtered_frames:
        room_data = json.loads(room_json_path.read_text(encoding="utf-8"))
        pts = _sample_room_points(room_data, target_total=35000)

    if pts:
        colors = _colorize_points(pts, out_transforms, train_dir)
        _write_ply(train_dir / "init.ply", pts, colors)
        out_transforms["ply_file_path"] = "init.ply"

    (train_dir / "transforms.json").write_text(
        json.dumps(out_transforms, ensure_ascii=False, indent=2), encoding="utf-8"
    )
    return train_dir


def prune_splat_ply(
    ply_path: Path,
    room_json_path: Path,
    lidar_mesh_path: Path | None = None,
    margin: float = 0.35,
) -> tuple[int, int]:
    """Remove outlier Gaussian splats outside the LiDAR mesh or RoomPlan bounding box."""
    if not ply_path.exists():
        return 0, 0

    pts: list[tuple[float, float, float]] = []
    if lidar_mesh_path and lidar_mesh_path.exists():
        try:
            pts, _, _ = _read_lidar_ply(lidar_mesh_path)
        except Exception:
            pts = []

    if not pts and room_json_path.exists():
        room_data = json.loads(room_json_path.read_text(encoding="utf-8"))
        pts = _sample_room_points(room_data, target_total=4000)

    if not pts:
        return 0, 0

    min_x = min(p[0] for p in pts) - margin
    max_x = max(p[0] for p in pts) + margin
    min_y = min(p[1] for p in pts) - margin
    max_y = max(p[1] for p in pts) + margin
    min_z = min(p[2] for p in pts) - margin
    max_z = max(p[2] for p in pts) + margin

    raw = ply_path.read_bytes()
    marker = b"end_header\n"
    idx = raw.find(marker)
    if idx == -1:
        return 0, 0
    header_bytes = raw[: idx + len(marker)]
    body = raw[idx + len(marker) :]
    header_text = header_bytes.decode("ascii", errors="replace")

    vertex_count = 0
    float_props = 0
    for line in header_text.splitlines():
        if line.startswith("element vertex "):
            vertex_count = int(line.split()[-1])
        elif line.startswith("property float "):
            float_props += 1

    if vertex_count <= 0 or float_props <= 3:
        return 0, 0
    stride = float_props * 4
    if len(body) < vertex_count * stride:
        return 0, 0

    kept = bytearray()
    kept_count = 0
    unpack_xyz = struct.Struct("<fff").unpack_from
    for i in range(vertex_count):
        off = i * stride
        x, y, z = unpack_xyz(body, off)
        if min_x <= x <= max_x and min_y <= y <= max_y and min_z <= z <= max_z:
            kept.extend(body[off : off + stride])
            kept_count += 1

    if kept_count == 0:
        return vertex_count, vertex_count

    new_header = header_text.replace(f"element vertex {vertex_count}", f"element vertex {kept_count}", 1).encode("ascii")
    ply_path.write_bytes(new_header + bytes(kept))
    return vertex_count, kept_count
