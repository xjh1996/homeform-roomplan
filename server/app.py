"""Zero-dependency LAN sync server & Web 3D Space Workbench for Homeform."""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import uuid
from datetime import datetime, timezone
from email.parser import BytesParser
from email.policy import default as email_default
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any
from urllib.parse import unquote

from usdz_parser import parse_roomplan_usdz

ROOT_DIR = Path(__file__).resolve().parent.parent
SERVER_DIR = Path(__file__).resolve().parent
SCANS_DIR = ROOT_DIR / "scans"
SAFE_ID_RE = re.compile(r"^[A-Za-z0-9_-]+$")


def _parse_multipart(content_type: str, body: bytes) -> tuple[dict[str, str], dict[str, tuple[str, bytes]]]:
    """Parse multipart/form-data without the deprecated cgi module."""
    header = f"Content-Type: {content_type}\r\nMIME-Version: 1.0\r\n\r\n".encode("utf-8")
    msg = BytesParser(policy=email_default).parsebytes(header + body)
    fields: dict[str, str] = {}
    files: dict[str, tuple[str, bytes]] = {}
    if not msg.is_multipart():
        return fields, files
    for part in msg.iter_parts():
        name = part.get_param("name", header="content-disposition")
        if not name:
            continue
        filename = part.get_filename()
        payload = part.get_payload(decode=True) or b""
        if filename is not None:
            files[name] = (Path(filename).name, payload)
        else:
            charset = part.get_content_charset() or "utf-8"
            fields[name] = payload.decode(charset, errors="replace")
    return fields, files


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
    summary = {
        "id": scan_id,
        "name": meta.get("name") or "未命名空间",
        "homeName": meta.get("homeName") or "我的家",
        "createdAt": meta.get("createdAt") or "",
        "areaSquareMeters": meta.get("areaSquareMeters"),
        "counts": meta.get("counts"),
        "sections": meta.get("sections", []),
        "hasUsdz": usdz_exists,
        "hasJson": json_exists,
        "usdzUrl": f"/scans/{scan_id}/model.usdz" if usdz_exists else None,
        "jsonUrl": f"/scans/{scan_id}/room.json" if json_exists else None,
    }
    return summary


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
) -> dict[str, Any]:
    SCANS_DIR.mkdir(parents=True, exist_ok=True)
    stamp = datetime.now().strftime("%Y%m%d_%H%M%S")
    scan_id = f"{stamp}_{uuid.uuid4().hex[:6]}"
    scan_dir = SCANS_DIR / scan_id
    scan_dir.mkdir(parents=True, exist_ok=True)

    if usdz_bytes:
        (scan_dir / "model.usdz").write_bytes(usdz_bytes)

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
    }
    (scan_dir / "meta.json").write_text(json.dumps(meta, ensure_ascii=False, indent=2), encoding="utf-8")
    return _build_scan_summary(scan_dir) or meta


class HomeformHandler(BaseHTTPRequestHandler):
    server_version = "HomeformWorkbench/1.0"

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

        if path == "/api/health":
            self._send_json({"ok": True, "scansCount": len(list_scans())})
            return

        if path == "/api/scans":
            self._send_json({"scans": list_scans()})
            return

        if path.startswith("/scans/"):
            parts = path.strip("/").split("/")
            if len(parts) != 3:
                self._send_json({"error": "Invalid scan path"}, HTTPStatus.BAD_REQUEST)
                return
            _, scan_id, filename = parts
            if not SAFE_ID_RE.match(scan_id) or filename not in ("model.usdz", "room.json", "meta.json"):
                self._send_json({"error": "Forbidden"}, HTTPStatus.FORBIDDEN)
                return
            target = SCANS_DIR / scan_id / filename
            if not target.exists():
                self._send_json({"error": "File not found"}, HTTPStatus.NOT_FOUND)
                return
            if filename.endswith(".usdz"):
                ctype = "model/vnd.usdz+zip"
            else:
                ctype = "application/json; charset=utf-8"
            self._send_bytes(target.read_bytes(), ctype)
            return

        self._send_json({"error": "Not found"}, HTTPStatus.NOT_FOUND)

    def do_POST(self) -> None:
        path = unquote(self.path.split("?", 1)[0])
        if path != "/api/upload":
            self._send_json({"error": "Not found"}, HTTPStatus.NOT_FOUND)
            return

        content_length = int(self.headers.get("Content-Length", "0"))
        if content_length <= 0 or content_length > 300 * 1024 * 1024:
            self._send_json({"error": "Invalid Content-Length"}, HTTPStatus.BAD_REQUEST)
            return

        body = self.rfile.read(content_length)
        content_type = self.headers.get("Content-Type", "")
        fields, files = _parse_multipart(content_type, body)

        usdz_bytes = files["usdz"][1] if "usdz" in files and files["usdz"][1] else None
        json_bytes = files["roomJson"][1] if "roomJson" in files and files["roomJson"][1] else None
        if not usdz_bytes and not json_bytes:
            self._send_json({"error": "Missing usdz or roomJson file"}, HTTPStatus.BAD_REQUEST)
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
        )
        self._send_json({"ok": True, "id": scan["id"], "scan": scan}, HTTPStatus.CREATED)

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
