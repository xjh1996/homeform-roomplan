"""Parse Apple RoomPlan parametric USDZ files into structured room.json."""

from __future__ import annotations

import json
import math
import re
import zipfile
from datetime import datetime, timezone
from pathlib import Path
from typing import Any


_CAT_RE = re.compile(r'string\s+Category\s*=\s*"([^"]+)"')
_UUID_RE = re.compile(r'string\s+UUID\s*=\s*"([^"]+)"')
_NAME_RE = re.compile(r'def\s+Xform\s+"([^"]+)"')
_SCALE_RE = re.compile(r"double3\s+xformOp:scale\s*=\s*\(([^)]+)\)")
_MATRIX_RE = re.compile(
    r"matrix4d\s+xformOp:transform\s*=\s*\(\s*\(([^)]+)\)\s*,\s*\(([^)]+)\)\s*,\s*\(([^)]+)\)\s*,\s*\(([^)]+)\)\s*\)"
)
_POINTS_RE = re.compile(r"point3f\[\]\s+points\s*=\s*\[(.*?)\]", re.S)
_TUPLE3_RE = re.compile(r"\(\s*([^,]+)\s*,\s*([^,]+)\s*,\s*([^)]+)\s*\)")
_COUNTS_RE = re.compile(r"int\[\]\s+faceVertexCounts\s*=\s*\[([^\]]*)\]")
_INDICES_RE = re.compile(r"int\[\]\s+faceVertexIndices\s*=\s*\[([^\]]*)\]")
_SECTION_RE = re.compile(
    r'def\s+Xform\s+"([A-Za-z0-9_]+)"\s*\(\s*kind\s*=\s*"assembly"\s*\)\s*\{\s*'
    r'matrix4d\s+xformOp:transform\s*=\s*\(\s*\(([^)]+)\)\s*,\s*\(([^)]+)\)\s*,\s*\(([^)]+)\)\s*,\s*\(([^)]+)\)\s*\)',
    re.S,
)


def _parse_floats(csv_text: str) -> list[float]:
    return [float(x.strip()) for x in csv_text.split(",") if x.strip()]


def _parse_matrix(text: str) -> list[float]:
    m = _MATRIX_RE.search(text)
    if not m:
        return [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]
    rows = [_parse_floats(m.group(i)) for i in range(1, 5)]
    return [v for row in rows for v in row]


def _transform_point(pt: tuple[float, float, float], mat: list[float]) -> list[float]:
    x, y, z = pt
    wx = x * mat[0] + y * mat[4] + z * mat[8] + mat[12]
    wy = x * mat[1] + y * mat[5] + z * mat[9] + mat[13]
    wz = x * mat[2] + y * mat[6] + z * mat[10] + mat[14]
    return [wx, wy, wz]


def _tri_normal_and_area(a: list[float], b: list[float], c: list[float]) -> tuple[float, float]:
    abx, aby, abz = b[0] - a[0], b[1] - a[1], b[2] - a[2]
    acx, acy, acz = c[0] - a[0], c[1] - a[1], c[2] - a[2]
    cx = aby * acz - abz * acy
    cy = abz * acx - abx * acz
    cz = abx * acy - aby * acx
    mag = math.sqrt(cx * cx + cy * cy + cz * cz)
    if mag <= 1e-12:
        return 0.0, 0.0
    return cy / mag, 0.5 * mag


def _parse_mesh(text: str, mat: list[float]) -> tuple[list[list[float]], list[int], float]:
    pts_match = _POINTS_RE.search(text)
    idx_match = _INDICES_RE.search(text)
    cnt_match = _COUNTS_RE.search(text)
    if not pts_match or not idx_match:
        return [], [], 0.0

    local_pts = [
        (float(m.group(1)), float(m.group(2)), float(m.group(3)))
        for m in _TUPLE3_RE.finditer(pts_match.group(1))
    ]
    world_pts = [_transform_point(p, mat) for p in local_pts]
    raw_indices = [int(x.strip()) for x in idx_match.group(1).split(",") if x.strip()]

    if cnt_match:
        counts = [int(x.strip()) for x in cnt_match.group(1).split(",") if x.strip()]
    else:
        counts = [3] * (len(raw_indices) // 3)

    tri_indices: list[int] = []
    cursor = 0
    up_area = 0.0
    down_area = 0.0
    total_area = 0.0
    for count in counts:
        poly = raw_indices[cursor : cursor + count]
        cursor += count
        if len(poly) < 3:
            continue
        for i in range(1, len(poly) - 1):
            i0, i1, i2 = poly[0], poly[i], poly[i + 1]
            tri_indices.extend([i0, i1, i2])
            if i0 < len(world_pts) and i1 < len(world_pts) and i2 < len(world_pts):
                ny_unit, tri_a = _tri_normal_and_area(world_pts[i0], world_pts[i1], world_pts[i2])
                total_area += tri_a
                if ny_unit > 0.7:
                    up_area += tri_a
                elif ny_unit < -0.7:
                    down_area += tri_a

    area = max(up_area, down_area) if (up_area > 0 or down_area > 0) else total_area
    return world_pts, tri_indices, area


def _parse_sections(root_text: str) -> list[dict[str, Any]]:
    sections: list[dict[str, Any]] = []
    grp_idx = root_text.find("Section_grp")
    if grp_idx == -1:
        return sections
    sub = root_text[grp_idx:]
    for m in _SECTION_RE.finditer(sub):
        sec_name = m.group(1)
        if sec_name.endswith("_centerTop"):
            continue
        r3 = _parse_floats(m.group(5))
        if len(r3) >= 3:
            sections.append({"name": sec_name, "position": [r3[0], r3[1], r3[2]]})
    return sections


def parse_roomplan_usdz(usdz_path: str | Path) -> dict[str, Any]:
    """Extract architectural elements, objects, floor meshes, and area from a RoomPlan USDZ."""
    walls: list[dict[str, Any]] = []
    doors: list[dict[str, Any]] = []
    windows: list[dict[str, Any]] = []
    openings: list[dict[str, Any]] = []
    floors: list[dict[str, Any]] = []
    objects: list[dict[str, Any]] = []
    sections: list[dict[str, Any]] = []
    total_floor_area = 0.0

    with zipfile.ZipFile(usdz_path, "r") as zf:
        names = zf.namelist()
        root_usda = next((n for n in names if "/" not in n and n.endswith(".usda")), None)
        if root_usda:
            root_text = zf.read(root_usda).decode("utf-8", errors="replace")
            sections = _parse_sections(root_text)

        for name in sorted(names):
            if not name.startswith("assets/") or not name.endswith(".usda"):
                continue
            text = zf.read(name).decode("utf-8", errors="replace")
            cat_m = _CAT_RE.search(text)
            raw_category = cat_m.group(1) if cat_m else Path(name).parent.name
            category = raw_category.split("(", 1)[0].strip()
            uuid_m = _UUID_RE.search(text)
            item_id = uuid_m.group(1) if uuid_m else Path(name).stem
            name_m = _NAME_RE.search(text)
            item_name = name_m.group(1) if name_m else Path(name).stem

            scale_m = _SCALE_RE.search(text)
            dims = _parse_floats(scale_m.group(1))[:3] if scale_m else [1.0, 1.0, 1.0]
            mat = _parse_matrix(text)
            pos = [mat[12], mat[13], mat[14]]

            entry: dict[str, Any] = {
                "id": item_id,
                "name": item_name,
                "category": category,
                "dimensions": dims,
                "position": pos,
                "transform": mat,
            }

            cat_lower = category.lower()
            if cat_lower == "wall":
                walls.append(entry)
            elif cat_lower == "door":
                doors.append(entry)
            elif cat_lower == "window":
                windows.append(entry)
            elif cat_lower == "opening":
                openings.append(entry)
            elif cat_lower == "floor":
                pts, idxs, area = _parse_mesh(text, mat)
                if pts and idxs:
                    entry["meshPoints"] = pts
                    entry["meshIndices"] = idxs
                if area > 0:
                    entry["areaSquareMeters"] = round(area, 2)
                    total_floor_area += area
                elif len(dims) >= 2:
                    s = sorted([abs(d) for d in dims], reverse=True)
                    est = s[0] * s[1]
                    entry["areaSquareMeters"] = round(est, 2)
                    total_floor_area += est
                floors.append(entry)
            else:
                objects.append(entry)

    return {
        "version": 1,
        "source": "usdz_parser",
        "exportedAt": datetime.now(timezone.utc).isoformat(),
        "areaSquareMeters": round(total_floor_area, 2) if total_floor_area > 0 else None,
        "counts": {
            "walls": len(walls),
            "doors": len(doors),
            "windows": len(windows),
            "openings": len(openings),
            "floors": len(floors),
            "objects": len(objects),
        },
        "walls": walls,
        "doors": doors,
        "windows": windows,
        "openings": openings,
        "floors": floors,
        "objects": objects,
        "sections": sections,
    }


if __name__ == "__main__":
    import sys

    if len(sys.argv) < 2:
        print("Usage: python usdz_parser.py <path-to-usdz>")
        raise SystemExit(1)
    result = parse_roomplan_usdz(sys.argv[1])
    print(json.dumps({"areaSquareMeters": result["areaSquareMeters"], "counts": result["counts"], "sections": result["sections"]}, ensure_ascii=False, indent=2))
