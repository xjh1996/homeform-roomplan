"""Zero-dependency LAN sync server, RTX 4070 3DGS runner & Web 3D Workbench for Homeform."""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import threading
import time
import uuid
from collections import deque
from datetime import datetime, timezone
from email.parser import BytesParser
from email.policy import default as email_default
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any
from urllib.parse import unquote

from init_ply import prepare_brush_dataset, prune_splat_ply
from mesh_texturer import build_colored_glb_from_lidar_mesh
from usdz_parser import parse_roomplan_usdz

ROOT_DIR = Path(__file__).resolve().parent.parent
SERVER_DIR = Path(__file__).resolve().parent
SCANS_DIR = ROOT_DIR / "scans"
BRUSH_EXE = ROOT_DIR / "tools" / "brush" / "brush_app.exe"
SAFE_ID_RE = re.compile(r"^[A-Za-z0-9_-]+$")
SAFE_IMG_RE = re.compile(r"^[A-Za-z0-9_.-]+\.(jpg|jpeg|png)$", re.IGNORECASE)
REFINE_RE = re.compile(r"Refine iter (\d+),\s*(\d+)\s*splats")

JOBS_LOCK = threading.Lock()
RECONSTRUCT_JOBS: dict[str, dict[str, Any]] = {}


def _parse_multipart(
    content_type: str, body: bytes
) -> tuple[dict[str, str], dict[str, list[tuple[str, bytes]]]]:
    """Parse multipart/form-data supporting multiple files under the same field name."""
    header = f"Content-Type: {content_type}\r\nMIME-Version: 1.0\r\n\r\n".encode("utf-8")
    msg = BytesParser(policy=email_default).parsebytes(header + body)
    fields: dict[str, str] = {}
    files: dict[str, list[tuple[str, bytes]]] = {}
    if not msg.is_multipart():
        return fields, files
    for part in msg.iter_parts():
        name = part.get_param("name", header="content-disposition")
        if not name:
            continue
        filename = part.get_filename()
        payload = part.get_payload(decode=True) or b""
        if filename is not None:
            files.setdefault(name, []).append((Path(filename).name, payload))
        else:
            charset = part.get_content_charset() or "utf-8"
            fields[name] = payload.decode(charset, errors="replace")
    return fields, files


def _find_splat_filename(scan_dir: Path) -> str | None:
    for candidate in ("splat.ply", "splat.splat"):
        if (scan_dir / candidate).exists():
            return candidate
    return None


def _build_scan_summary(scan_dir: Path) -> dict[str, Any] | None:
    meta_path = scan_dir / "meta.json"
    if not meta_path.exists():
        return None
    try:
        meta = json.loads(meta_path.read_text(encoding="utf-8"))
    except Exception:
        return None

    scan_id = scan_dir.name
    usdz_exists = (scan_dir / "model.usdz").exists()
    json_exists = (scan_dir / "room.json").exists()
    mesh_exists = (scan_dir / "lidar_mesh.ply").exists()
    glb_exists = (scan_dir / "mesh.glb").exists()
    splat_file = _find_splat_filename(scan_dir)
    dataset_images_dir = scan_dir / "dataset" / "images"
    frames_count = meta.get("framesCount", 0)
    if dataset_images_dir.exists():
        frames_count = len(list(dataset_images_dir.glob("*")))
    has_frames = (scan_dir / "dataset" / "transforms.json").exists() and frames_count > 0

    return {
        "id": scan_id,
        "name": meta.get("name") or "未命名空间",
        "homeName": meta.get("homeName") or "我的家",
        "createdAt": meta.get("createdAt") or "",
        "areaSquareMeters": meta.get("areaSquareMeters"),
        "counts": meta.get("counts"),
        "sections": meta.get("sections", []),
        "hasUsdz": usdz_exists,
        "hasJson": json_exists,
        "hasLidarMesh": mesh_exists,
        "hasGlb": glb_exists,
        "hasFrames": has_frames,
        "framesCount": frames_count,
        "hasSplat": splat_file is not None,
        "usdzUrl": f"/scans/{scan_id}/model.usdz" if usdz_exists else None,
        "jsonUrl": f"/scans/{scan_id}/room.json" if json_exists else None,
        "glbUrl": f"/scans/{scan_id}/mesh.glb" if glb_exists else None,
        "splatUrl": f"/scans/{scan_id}/{splat_file}" if splat_file else None,
    }


def list_scans() -> list[dict[str, Any]]:
    SCANS_DIR.mkdir(parents=True, exist_ok=True)
    items: list[dict[str, Any]] = []
    for entry in SCANS_DIR.iterdir():
        if entry.is_dir():
            summary = _build_scan_summary(entry)
            if summary:
                items.append(summary)
    items.sort(key=lambda x: x.get("createdAt") or x["id"], reverse=True)
    return items


def save_scan(
    *,
    name: str,
    home_name: str,
    area_sqm: float | None,
    usdz_bytes: bytes | None,
    room_json_bytes: bytes | None,
    splat_file: tuple[str, bytes] | None = None,
    mesh_bytes: bytes | None = None,
    glb_bytes: bytes | None = None,
) -> dict[str, Any]:
    SCANS_DIR.mkdir(parents=True, exist_ok=True)
    stamp = datetime.now().strftime("%Y%m%d_%H%M%S")
    scan_id = f"{stamp}_{uuid.uuid4().hex[:6]}"
    scan_dir = SCANS_DIR / scan_id
    scan_dir.mkdir(parents=True, exist_ok=True)

    if usdz_bytes:
        (scan_dir / "model.usdz").write_bytes(usdz_bytes)

    if mesh_bytes:
        (scan_dir / "lidar_mesh.ply").write_bytes(mesh_bytes)

    if glb_bytes:
        (scan_dir / "mesh.glb").write_bytes(glb_bytes)

    if splat_file and splat_file[1]:
        ext = Path(splat_file[0]).suffix.lower()
        target_name = "splat.splat" if ext == ".splat" else "splat.ply"
        (scan_dir / target_name).write_bytes(splat_file[1])

    parsed_room: dict[str, Any] | None = None
    if room_json_bytes:
        try:
            parsed_room = json.loads(room_json_bytes.decode("utf-8"))
            (scan_dir / "room.json").write_text(
                json.dumps(parsed_room, ensure_ascii=False), encoding="utf-8"
            )
        except Exception:
            parsed_room = None

    if parsed_room is None and usdz_bytes:
        try:
            parsed_room = parse_roomplan_usdz(scan_dir / "model.usdz")
            (scan_dir / "room.json").write_text(
                json.dumps(parsed_room, ensure_ascii=False), encoding="utf-8"
            )
        except Exception as exc:
            print(f"[warn] failed to parse USDZ for {scan_id}: {exc}")

    final_area = area_sqm
    counts = None
    sections: list[dict[str, Any]] = []
    if parsed_room:
        if final_area is None:
            final_area = parsed_room.get("areaSquareMeters")
        counts = parsed_room.get("counts")
        sections = parsed_room.get("sections", [])

    meta = {
        "id": scan_id,
        "name": name.strip() or "未命名空间",
        "homeName": home_name.strip() or "我的家",
        "createdAt": datetime.now(timezone.utc).isoformat(),
        "areaSquareMeters": final_area,
        "counts": counts,
        "sections": sections,
        "framesCount": 0,
    }
    (scan_dir / "meta.json").write_text(json.dumps(meta, ensure_ascii=False, indent=2), encoding="utf-8")
    return _build_scan_summary(scan_dir) or meta


def _update_job(scan_id: str, **fields: Any) -> None:
    with JOBS_LOCK:
        job = RECONSTRUCT_JOBS.setdefault(scan_id, {})
        job.update(fields)


def _run_brush_job(scan_id: str, total_steps: int) -> None:
    scan_dir = SCANS_DIR / scan_id
    out_ply = scan_dir / "splat.ply"
    temp_ply = scan_dir / "splat_new.ply"
    if temp_ply.exists():
        temp_ply.unlink()

    tail: deque[str] = deque(maxlen=25)
    try:
        _update_job(
            scan_id,
            stage="preparing",
            percent=5,
            step=0,
            totalSteps=total_steps,
            splats=0,
            message="正在筛选清晰帧并生成 LiDAR 初始点云…",
        )
        train_dir = prepare_brush_dataset(scan_dir)
        _update_job(
            scan_id,
            stage="loading",
            percent=10,
            message="正在加载数据集到 RTX 4070…",
        )
        cmd = [
            str(BRUSH_EXE),
            str(train_dir),
            "--total-steps",
            str(total_steps),
            "--refine-every",
            "100",
            "--max-splats",
            "1000000",
            "--sh-degree",
            "2",
            "--export-every",
            str(total_steps),
            "--export-path",
            str(scan_dir),
            "--export-name",
            "splat_new.ply",
        ]
        env = {**os.environ, "RUST_LOG": "brush_cli=info,brush_process=info"}
        proc = subprocess.Popen(
            cmd,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            encoding="utf-8",
            errors="replace",
            cwd=str(scan_dir),
            env=env,
        )
        assert proc.stdout is not None
        for line in proc.stdout:
            clean = line.strip()
            if not clean:
                continue
            tail.append(clean)
            if "Start training loop." in clean:
                _update_job(
                    scan_id,
                    stage="training",
                    percent=12,
                    trainStartedAtEpoch=time.time(),
                    message=f"RTX 4070 开始训练（共 {total_steps} 步）…",
                    logTail=list(tail),
                )
            elif "Done training!" in clean:
                _update_job(
                    scan_id,
                    stage="pruning",
                    percent=96,
                    step=total_steps,
                    message="训练完成，正在裁剪外围噪点…",
                    logTail=list(tail),
                )
            else:
                m = REFINE_RE.search(clean)
                if m:
                    step = int(m.group(1))
                    splats = int(m.group(2))
                    pct = min(95, 12 + int(83 * step / max(1, total_steps)))
                    _update_job(
                        scan_id,
                        stage="training",
                        percent=pct,
                        step=step,
                        splats=splats,
                        message=f"RTX 4070 训练中：{step} / {total_steps} 步 · {splats:,} 高斯点",
                        logTail=list(tail),
                    )
                else:
                    _update_job(scan_id, logTail=list(tail))
        code = proc.wait()
        if code == 0 and temp_ply.exists():
            before_n, after_n = prune_splat_ply(
                temp_ply,
                scan_dir / "room.json",
                lidar_mesh_path=scan_dir / "lidar_mesh.ply",
                margin=0.35,
            )
            shutil.move(str(temp_ply), str(out_ply))
            prune_note = f" · 裁剪噪点 {before_n}→{after_n}" if before_n > 0 else ""
            _update_job(
                scan_id,
                status="done",
                stage="done",
                percent=100,
                step=total_steps,
                splats=after_n if after_n > 0 else before_n,
                message=f"RTX 4070 实景彩模重建完成（{total_steps} 步{prune_note}）",
                logTail=list(tail),
                finishedAt=datetime.now(timezone.utc).isoformat(),
            )
        else:
            _update_job(
                scan_id,
                status="error",
                stage="error",
                message=f"Brush 重建失败（退出码 {code}）",
                logTail=list(tail),
                finishedAt=datetime.now(timezone.utc).isoformat(),
            )
    except Exception as exc:
        _update_job(
            scan_id,
            status="error",
            stage="error",
            message=f"启动 Brush 异常：{exc}",
            logTail=list(tail),
            finishedAt=datetime.now(timezone.utc).isoformat(),
        )


class HomeformHandler(BaseHTTPRequestHandler):
    server_version = "HomeformWorkbench/2.0"

    def end_headers(self) -> None:
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, DELETE, OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "Content-Type")
        super().end_headers()

    def _send_json(self, payload: Any, status: int = HTTPStatus.OK) -> None:
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _send_bytes(self, data: bytes, content_type: str, status: int = HTTPStatus.OK) -> None:
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_OPTIONS(self) -> None:
        self.send_response(HTTPStatus.NO_CONTENT)
        self.end_headers()

    def do_GET(self) -> None:
        path = unquote(self.path.split("?", 1)[0])
        if path in ("/", "/index.html"):
            index_file = SERVER_DIR / "index.html"
            if not index_file.exists():
                self._send_json({"error": "index.html not found"}, HTTPStatus.NOT_FOUND)
                return
            self._send_bytes(index_file.read_bytes(), "text/html; charset=utf-8")
            return

        if path == "/logo.png":
            logo_file = SERVER_DIR / "logo.png"
            if not logo_file.exists():
                self._send_json({"error": "logo.png not found"}, HTTPStatus.NOT_FOUND)
                return
            self._send_bytes(logo_file.read_bytes(), "image/png")
            return

        if path == "/api/health":
            self._send_json(
                {
                    "ok": True,
                    "scansCount": len(list_scans()),
                    "brushAvailable": BRUSH_EXE.exists(),
                }
            )
            return

        if path == "/api/scans":
            self._send_json({"scans": list_scans()})
            return

        if path.startswith("/api/scans/") and path.endswith("/reconstruct-status"):
            parts = path.strip("/").split("/")
            if len(parts) == 4 and SAFE_ID_RE.match(parts[2]):
                with JOBS_LOCK:
                    job = dict(RECONSTRUCT_JOBS.get(parts[2], {"status": "idle"}))
                if job.get("status") == "running" and job.get("startedAtEpoch"):
                    now = time.time()
                    job["elapsedSeconds"] = max(0, int(now - job["startedAtEpoch"]))
                    step = int(job.get("step") or 0)
                    total_steps = int(job.get("totalSteps") or 15000)
                    t_start = job.get("trainStartedAtEpoch")
                    if t_start and step >= 200 and step < total_steps:
                        train_elapsed = now - t_start
                        job["etaSeconds"] = max(5, int((total_steps - step) * (train_elapsed / step)) + 8)
                self._send_json(job)
                return

        if path.startswith("/scans/"):
            parts = path.strip("/").split("/")
            if len(parts) != 3:
                self._send_json({"error": "Invalid scan path"}, HTTPStatus.BAD_REQUEST)
                return
            _, scan_id, filename = parts
            allowed_files = ("model.usdz", "room.json", "meta.json", "splat.ply", "splat.splat", "lidar_mesh.ply", "mesh.glb")
            if not SAFE_ID_RE.match(scan_id) or filename not in allowed_files:
                self._send_json({"error": "Forbidden"}, HTTPStatus.FORBIDDEN)
                return
            target = SCANS_DIR / scan_id / filename
            if not target.exists():
                self._send_json({"error": "File not found"}, HTTPStatus.NOT_FOUND)
                return
            if filename.endswith(".usdz"):
                ctype = "model/vnd.usdz+zip"
            elif filename.endswith(".glb"):
                ctype = "model/gltf-binary"
            elif filename.endswith(".json"):
                ctype = "application/json; charset=utf-8"
            else:
                ctype = "application/octet-stream"
            self._send_bytes(target.read_bytes(), ctype)
            return

        self._send_json({"error": "Not found"}, HTTPStatus.NOT_FOUND)

    def do_POST(self) -> None:
        path = unquote(self.path.split("?", 1)[0])
        if path == "/api/upload":
            self._handle_upload()
            return

        parts = path.strip("/").split("/")
        if len(parts) == 4 and parts[0] == "api" and parts[1] == "scans" and SAFE_ID_RE.match(parts[2]):
            scan_id = parts[2]
            if parts[3] == "frames":
                self._handle_frames_upload(scan_id)
                return
            if parts[3] == "reconstruct":
                self._handle_reconstruct(scan_id)
                return
            if parts[3] == "bake-mesh":
                self._handle_bake_mesh(scan_id)
                return

        self._send_json({"error": "Not found"}, HTTPStatus.NOT_FOUND)

    def _handle_upload(self) -> None:
        content_length = int(self.headers.get("Content-Length", "0"))
        if content_length <= 0 or content_length > 400 * 1024 * 1024:
            self._send_json({"error": "Invalid Content-Length"}, HTTPStatus.BAD_REQUEST)
            return

        body = self.rfile.read(content_length)
        fields, files = _parse_multipart(self.headers.get("Content-Type", ""), body)

        usdz_list = files.get("usdz", [])
        json_list = files.get("roomJson", [])
        splat_list = files.get("splat", [])
        mesh_list = files.get("mesh", [])
        glb_list = files.get("glb", [])
        usdz_bytes = usdz_list[0][1] if usdz_list and usdz_list[0][1] else None
        json_bytes = json_list[0][1] if json_list and json_list[0][1] else None
        splat_file = splat_list[0] if splat_list and splat_list[0][1] else None
        mesh_bytes = mesh_list[0][1] if mesh_list and mesh_list[0][1] else None
        glb_bytes = glb_list[0][1] if glb_list and glb_list[0][1] else None

        if not usdz_bytes and not json_bytes and not splat_file and not mesh_bytes and not glb_bytes:
            self._send_json({"error": "Missing model file"}, HTTPStatus.BAD_REQUEST)
            return

        area_val: float | None = None
        if fields.get("areaSquareMeters"):
            try:
                area_val = float(fields["areaSquareMeters"])
            except ValueError:
                area_val = None

        scan = save_scan(
            name=fields.get("name", "未命名空间"),
            home_name=fields.get("homeName", "我的家"),
            area_sqm=area_val,
            usdz_bytes=usdz_bytes,
            room_json_bytes=json_bytes,
            splat_file=splat_file,
            mesh_bytes=mesh_bytes,
            glb_bytes=glb_bytes,
        )
        self._send_json({"ok": True, "id": scan["id"], "scan": scan}, HTTPStatus.CREATED)

    def _handle_frames_upload(self, scan_id: str) -> None:
        scan_dir = SCANS_DIR / scan_id
        if not scan_dir.exists():
            self._send_json({"error": "Scan not found"}, HTTPStatus.NOT_FOUND)
            return

        content_length = int(self.headers.get("Content-Length", "0"))
        if content_length <= 0 or content_length > 400 * 1024 * 1024:
            self._send_json({"error": "Invalid Content-Length"}, HTTPStatus.BAD_REQUEST)
            return

        body = self.rfile.read(content_length)
        _, files = _parse_multipart(self.headers.get("Content-Type", ""), body)

        transforms_list = files.get("transformsJson", [])
        frame_list = files.get("frame", [])
        if not transforms_list or not frame_list:
            self._send_json({"error": "Missing transformsJson or frame files"}, HTTPStatus.BAD_REQUEST)
            return

        dataset_dir = scan_dir / "dataset"
        images_dir = dataset_dir / "images"
        images_dir.mkdir(parents=True, exist_ok=True)

        (dataset_dir / "transforms.json").write_bytes(transforms_list[0][1])
        saved_count = 0
        for fname, payload in frame_list:
            clean_name = Path(fname).name
            if not SAFE_IMG_RE.match(clean_name) or not payload:
                continue
            (images_dir / clean_name).write_bytes(payload)
            saved_count += 1

        meta_path = scan_dir / "meta.json"
        if meta_path.exists():
            meta = json.loads(meta_path.read_text(encoding="utf-8"))
            meta["framesCount"] = len(list(images_dir.glob("*")))
            meta_path.write_text(json.dumps(meta, ensure_ascii=False, indent=2), encoding="utf-8")

        mesh_ply = scan_dir / "lidar_mesh.ply"
        bake_info = None
        if mesh_ply.exists():
            try:
                bake_info = build_colored_glb_from_lidar_mesh(mesh_ply, dataset_dir, scan_dir / "mesh.glb")
            except Exception as exc:
                print(f"[warn] auto GLB bake failed for {scan_id}: {exc}")

        self._send_json({"ok": True, "savedFrames": saved_count, "bakedGlb": bake_info, "scan": _build_scan_summary(scan_dir)})

    def _handle_bake_mesh(self, scan_id: str) -> None:
        scan_dir = SCANS_DIR / scan_id
        mesh_ply = scan_dir / "lidar_mesh.ply"
        dataset_dir = scan_dir / "dataset"
        if not mesh_ply.exists():
            self._send_json({"error": "该扫描缺少 LiDAR 网格数据"}, HTTPStatus.BAD_REQUEST)
            return
        try:
            info = build_colored_glb_from_lidar_mesh(mesh_ply, dataset_dir, scan_dir / "mesh.glb")
            self._send_json({"ok": True, "bakedGlb": info, "scan": _build_scan_summary(scan_dir)})
        except Exception as exc:
            self._send_json({"error": f"贴图烘焙失败：{exc}"}, HTTPStatus.INTERNAL_SERVER_ERROR)

    def _handle_reconstruct(self, scan_id: str) -> None:
        scan_dir = SCANS_DIR / scan_id
        transforms_path = scan_dir / "dataset" / "transforms.json"
        if not transforms_path.exists():
            self._send_json({"error": "该扫描缺少实景关键帧数据"}, HTTPStatus.BAD_REQUEST)
            return
        if not BRUSH_EXE.exists():
            self._send_json({"error": "未找到 Brush 重建引擎 (tools/brush/brush_app.exe)"}, HTTPStatus.INTERNAL_SERVER_ERROR)
            return

        with JOBS_LOCK:
            cur = RECONSTRUCT_JOBS.get(scan_id)
            if cur and cur.get("status") == "running":
                self._send_json({"ok": True, "alreadyRunning": True, **cur})
                return
            RECONSTRUCT_JOBS[scan_id] = {
                "status": "running",
                "stage": "preparing",
                "percent": 2,
                "step": 0,
                "totalSteps": 15000,
                "splats": 0,
                "message": "正在启动 RTX 4070 3DGS 重建…",
                "logTail": [],
                "startedAtEpoch": time.time(),
                "startedAt": datetime.now(timezone.utc).isoformat(),
            }

        t = threading.Thread(target=_run_brush_job, args=(scan_id, 15000), daemon=True)
        t.start()
        self._send_json({"ok": True, "status": "running", "message": "已启动 RTX 4070 3DGS 重建"})

    def do_DELETE(self) -> None:
        path = unquote(self.path.split("?", 1)[0])
        if not path.startswith("/api/scans/"):
            self._send_json({"error": "Not found"}, HTTPStatus.NOT_FOUND)
            return
        scan_id = path[len("/api/scans/") :].strip("/")
        if not SAFE_ID_RE.match(scan_id):
            self._send_json({"error": "Invalid scan id"}, HTTPStatus.BAD_REQUEST)
            return
        target = SCANS_DIR / scan_id
        if not target.exists() or not target.is_dir():
            self._send_json({"error": "Not found"}, HTTPStatus.NOT_FOUND)
            return
        shutil.rmtree(target)
        self._send_json({"ok": True, "deleted": scan_id})


def main() -> None:
    parser = argparse.ArgumentParser(description="Homeform LAN Sync Server & 3D Workbench")
    parser.add_argument("--port", type=int, default=int(os.environ.get("PORT", "8765")))
    parser.add_argument("--import-usdz", type=str, help="Import an existing USDZ file into scans/ and exit")
    parser.add_argument("--name", type=str, default="首次扫描空间", help="Display name when using --import-usdz")
    parser.add_argument("--home", type=str, default="我的家", help="Home name when using --import-usdz")
    args = parser.parse_args()

    if args.import_usdz:
        src = Path(args.import_usdz)
        if not src.exists():
            raise SystemExit(f"USDZ file not found: {src}")
        scan = save_scan(
            name=args.name,
            home_name=args.home,
            area_sqm=None,
            usdz_bytes=src.read_bytes(),
            room_json_bytes=None,
        )
        print(json.dumps(scan, ensure_ascii=False, indent=2))
        return

    SCANS_DIR.mkdir(parents=True, exist_ok=True)
    server = ThreadingHTTPServer(("0.0.0.0", args.port), HomeformHandler)
    print(f"Homeform Workbench listening on http://0.0.0.0:{args.port}")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
