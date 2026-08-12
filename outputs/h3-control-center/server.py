#!/usr/bin/env python3
"""Local-only control server for H3 Local Studio (Python 3.9+)."""

from __future__ import annotations

import datetime as dt
import json
import mimetypes
import os
import platform
import re
import secrets
import shutil
import signal
import subprocess
import threading
import time
import urllib.parse
from email import policy
from email.parser import BytesParser
from http import HTTPStatus
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, Dict, List, Optional


HOST = "127.0.0.1"
PORT = int(os.environ.get("H3_CONTROL_PORT", "43173"))
BASE_DIR = Path(__file__).resolve().parent
STATIC_DIR = BASE_DIR / "static"
PROJECT_ROOT = Path(
    os.environ.get("H3_PROJECT_ROOT", str(BASE_DIR.parent.parent))
).expanduser().resolve()
REPO_DIR = Path(os.environ.get("H3_REPO_DIR", str(PROJECT_ROOT / "work" / "h3"))).expanduser().resolve()
MODEL_DIR = Path(os.environ.get("H3_MODEL_DIR", str(REPO_DIR / "MiniMax-H3"))).expanduser().resolve()
OUTPUT_DIR = REPO_DIR / "outputs"
DEPLOY_SCRIPT = PROJECT_ROOT / "outputs" / "h3-one-click.command"
CLEANUP_SCRIPT = PROJECT_ROOT / "outputs" / "h3-one-click-cleanup.command"
RUNTIME_DIR = PROJECT_ROOT / "work" / "h3-control-runtime"
UPLOAD_DIR = RUNTIME_DIR / "uploads"
JOB_LOG = RUNTIME_DIR / "job.log"
SERVER_PID = RUNTIME_DIR / "server.pid"
MAX_UPLOAD_BYTES = 20 * 1024 * 1024
MAX_UPLOAD_BODY_BYTES = MAX_UPLOAD_BYTES + 1024 * 1024
ALLOWED_FRAME_COUNTS = {22, 39, 56, 107, 243, 362}

RUNTIME_DIR.mkdir(parents=True, exist_ok=True)
UPLOAD_DIR.mkdir(parents=True, exist_ok=True)


class JobState:
    def __init__(self) -> None:
        self.lock = threading.Lock()
        self.action = "idle"
        self.exit_code: Optional[int] = None
        self.process: Optional[subprocess.Popen[Any]] = None
        self.started_at: Optional[dt.datetime] = None

    def is_running(self) -> bool:
        with self.lock:
            return self.process is not None and self.process.poll() is None

    def snapshot(self) -> Dict[str, Any]:
        with self.lock:
            running = self.process is not None and self.process.poll() is None
            exit_code = self.exit_code
            if self.process is not None and not running:
                exit_code = self.process.poll()
            started = self.started_at.strftime("%H:%M:%S") if self.started_at else None
            action = self.action
        return {
            "action": action,
            "exitCode": exit_code,
            "log": tail_text(JOB_LOG),
            "running": running,
            "startedAt": started,
        }

    def start(self, action: str, command: List[str], cwd: Path) -> None:
        with self.lock:
            if self.process is not None and self.process.poll() is None:
                raise RuntimeError("目前已有工作進行中")
            RUNTIME_DIR.mkdir(parents=True, exist_ok=True)
            with JOB_LOG.open("w", encoding="utf-8") as log:
                log.write("$ " + " ".join(display_arg(item) for item in command) + "\n\n")
            log_handle = JOB_LOG.open("ab", buffering=0)
            try:
                process = subprocess.Popen(
                    command,
                    cwd=str(cwd),
                    env={**os.environ, "PYTHONUNBUFFERED": "1"},
                    stdin=subprocess.DEVNULL,
                    stdout=log_handle,
                    stderr=subprocess.STDOUT,
                    start_new_session=True,
                )
            finally:
                log_handle.close()
            self.action = action
            self.exit_code = None
            self.process = process
            self.started_at = dt.datetime.now()
        threading.Thread(target=self._wait, args=(process,), daemon=True).start()

    def _wait(self, process: subprocess.Popen[Any]) -> None:
        code = process.wait()
        with self.lock:
            if self.process is process:
                self.exit_code = code
        with JOB_LOG.open("a", encoding="utf-8") as log:
            log.write("\n\n[h3-control] 工作結束，exit code: %d\n" % code)

    def stop(self) -> bool:
        with self.lock:
            process = self.process
            if process is None or process.poll() is not None:
                return False
            pid = process.pid
        try:
            os.killpg(pid, signal.SIGTERM)
        except ProcessLookupError:
            return False
        with JOB_LOG.open("a", encoding="utf-8") as log:
            log.write("\n[h3-control] 已送出停止訊號。\n")
        return True


JOB = JobState()
HTTP_SERVER: Optional[ThreadingHTTPServer] = None


def display_arg(value: str) -> str:
    if not value or any(char.isspace() for char in value):
        return json.dumps(value, ensure_ascii=False)
    return value


def tail_text(path: Path, limit: int = 180_000) -> str:
    try:
        with path.open("rb") as file:
            file.seek(0, os.SEEK_END)
            size = file.tell()
            file.seek(max(0, size - limit))
            return file.read().decode("utf-8", errors="replace")
    except OSError:
        return ""


def command_exists(name: str) -> bool:
    return shutil.which(name) is not None


def human_size(byte_count: int) -> str:
    value = float(max(0, byte_count))
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if value < 1000 or unit == "TB":
            return ("%.0f %s" if value >= 10 or unit == "B" else "%.1f %s") % (value, unit)
        value /= 1000
    return "—"


def disk_usage(path: Path) -> int:
    target = path if path.exists() else path.parent
    try:
        result = subprocess.run(
            ["/usr/bin/du", "-sk", str(target)],
            check=False,
            capture_output=True,
            text=True,
            timeout=5,
        )
        return int(result.stdout.split()[0]) * 1024 if result.returncode == 0 else 0
    except (OSError, ValueError, subprocess.TimeoutExpired):
        return 0


def detect_machine() -> str:
    try:
        result = subprocess.run(
            ["/usr/sbin/system_profiler", "SPHardwareDataType"],
            check=False,
            capture_output=True,
            text=True,
            timeout=8,
        )
        for line in result.stdout.splitlines():
            if "Chip:" in line:
                return line.split(":", 1)[1].strip()
    except (OSError, subprocess.TimeoutExpired):
        pass
    return "Apple Silicon" if platform.machine() == "arm64" else platform.machine()


def detect_memory() -> str:
    try:
        result = subprocess.run(
            ["/usr/sbin/sysctl", "-n", "hw.memsize"],
            check=False,
            capture_output=True,
            text=True,
            timeout=3,
        )
        memory = int(result.stdout.strip())
        return "%d GB" % round(memory / (1024 ** 3))
    except (OSError, ValueError, subprocess.TimeoutExpired):
        pass

    try:
        result = subprocess.run(
            ["/usr/sbin/system_profiler", "SPHardwareDataType"],
            check=False,
            capture_output=True,
            text=True,
            timeout=8,
        )
        for line in result.stdout.splitlines():
            if "Memory:" in line:
                return line.split(":", 1)[1].strip()
    except (OSError, subprocess.TimeoutExpired):
        pass
    return "—"


MACHINE = detect_machine()
MEMORY = detect_memory()
METAL_LOCK = threading.Lock()
METAL_STATUS = "unknown"
METAL_MESSAGE = "尚未檢查 Metal"
METAL_CHECKED_AT = 0.0


def count_related_processes() -> int:
    patterns = ["hf download MiniMaxAI/MiniMax-H3", str(REPO_DIR / "h3")]
    found = set()
    for pattern in patterns:
        try:
            result = subprocess.run(
                ["/usr/bin/pgrep", "-f", pattern],
                check=False,
                capture_output=True,
                text=True,
                timeout=2,
            )
            for value in result.stdout.split():
                if value.isdigit() and int(value) != os.getpid():
                    found.add(int(value))
        except (OSError, subprocess.TimeoutExpired):
            pass
    return len(found)


def model_is_complete() -> bool:
    required = [
        MODEL_DIR / ".h3-fl2va-ready",
        MODEL_DIR / "FL2VA" / "transformer" / "model-00013-of-00013.safetensors",
        MODEL_DIR / "FL2VA" / "text_encoder" / "model-00014-of-00014.safetensors",
        MODEL_DIR / "FL2VA" / "video_vae" / "source" / "model.safetensors",
        MODEL_DIR / "FL2VA" / "audio_vae" / "model.safetensors",
    ]
    return all(path.is_file() for path in required)


def probe_metal(force: bool = False) -> Dict[str, Any]:
    global METAL_STATUS, METAL_MESSAGE, METAL_CHECKED_AT
    binary = REPO_DIR / "h3"
    if not binary.is_file() or not os.access(binary, os.X_OK) or not model_is_complete():
        return {
            "message": "等待模型與推論引擎完成部署",
            "ready": False,
            "status": "not-configured",
        }

    now = time.monotonic()
    with METAL_LOCK:
        if METAL_STATUS == "ready":
            return {"message": METAL_MESSAGE, "ready": True, "status": METAL_STATUS}
        if not force and METAL_CHECKED_AT and now - METAL_CHECKED_AT < 15:
            return {
                "message": METAL_MESSAGE,
                "ready": False,
                "status": METAL_STATUS,
            }
        if JOB.is_running():
            return {
                "message": METAL_MESSAGE,
                "ready": METAL_STATUS == "ready",
                "status": METAL_STATUS,
            }

        METAL_CHECKED_AT = now
        try:
            result = subprocess.run(
                [str(binary), "--info", "-d", str(MODEL_DIR)],
                check=False,
                capture_output=True,
                text=True,
                timeout=20,
            )
            if result.returncode == 0:
                METAL_STATUS = "ready"
                METAL_MESSAGE = "Metal 裝置已連線"
            else:
                detail_lines = [
                    line.strip()
                    for line in (result.stderr + "\n" + result.stdout).splitlines()
                    if line.strip()
                ]
                detail = detail_lines[-1][:240] if detail_lines else "Metal 探測失敗"
                if "no Metal device available" in detail:
                    detail = "控制服務無法存取 Metal；請用一鍵控制台腳本重新啟動"
                METAL_STATUS = "unavailable"
                METAL_MESSAGE = detail
        except (OSError, subprocess.TimeoutExpired) as error:
            METAL_STATUS = "unavailable"
            METAL_MESSAGE = "Metal 探測失敗：%s" % error
        return {
            "message": METAL_MESSAGE,
            "ready": METAL_STATUS == "ready",
            "status": METAL_STATUS,
        }


def list_outputs() -> List[Dict[str, str]]:
    if not OUTPUT_DIR.is_dir():
        return []
    files = sorted(OUTPUT_DIR.glob("*.mp4"), key=lambda item: item.stat().st_mtime, reverse=True)
    return [
        {
            "modified": dt.datetime.fromtimestamp(path.stat().st_mtime).strftime("%m/%d %H:%M"),
            "name": path.name,
            "size": human_size(path.stat().st_size),
            "url": "/media/" + urllib.parse.quote(path.name),
        }
        for path in files[:12]
    ]


def status_payload() -> Dict[str, Any]:
    repo_ready = (REPO_DIR / "Makefile").is_file() and (REPO_DIR / "h3.c").is_file()
    binary_ready = (REPO_DIR / "h3").is_file() and os.access(REPO_DIR / "h3", os.X_OK)
    complete = model_is_complete()
    metal = probe_metal()
    try:
        free = shutil.disk_usage(str(PROJECT_ROOT)).free
    except OSError:
        free = 0
    return {
        "activeProcesses": count_related_processes(),
        "binaryReady": binary_ready,
        "diskFree": human_size(free),
        "engineReady": binary_ready and complete and metal["ready"],
        "ffmpegReady": command_exists("ffmpeg") and command_exists("ffprobe"),
        "hfReady": command_exists("hf"),
        "machine": MACHINE,
        "memory": MEMORY,
        "metalMessage": metal["message"],
        "metalReady": metal["ready"],
        "metalStatus": metal["status"],
        "modelComplete": complete,
        "modelSize": human_size(disk_usage(MODEL_DIR)) if MODEL_DIR.exists() else "0 GB",
        "outputs": list_outputs(),
        "repoReady": repo_ready,
        "job": JOB.snapshot(),
    }


def require_file(path: Path, label: str) -> None:
    if not path.is_file():
        raise RuntimeError("找不到%s：%s" % (label, path))


def uploaded_image_path(upload_id: Any) -> Optional[Path]:
    if upload_id in (None, ""):
        return None
    token = str(upload_id)
    if not re.fullmatch(r"[0-9a-f]{32}\.(?:png|jpg)", token):
        raise RuntimeError("圖片識別碼無效")
    candidate = (UPLOAD_DIR / token).resolve()
    try:
        candidate.relative_to(UPLOAD_DIR.resolve())
    except ValueError:
        raise RuntimeError("圖片路徑無效")
    if not candidate.is_file():
        raise RuntimeError("上傳圖片已不存在，請重新選擇")
    return candidate


def image_extension(data: bytes) -> str:
    if data.startswith(b"\x89PNG\r\n\x1a\n"):
        return ".png"
    if data.startswith(b"\xff\xd8\xff"):
        return ".jpg"
    raise RuntimeError("只接受有效的 PNG 或 JPEG 圖片")


def inspect_image(path: Path) -> Dict[str, int]:
    ffprobe = shutil.which("ffprobe")
    if ffprobe is None:
        raise RuntimeError("FFprobe 尚未就緒，無法檢查圖片")
    try:
        result = subprocess.run(
            [
                ffprobe,
                "-v", "error",
                "-select_streams", "v:0",
                "-show_entries", "stream=width,height",
                "-of", "json",
                str(path),
            ],
            check=False,
            capture_output=True,
            text=True,
            timeout=12,
        )
        payload = json.loads(result.stdout) if result.returncode == 0 else {}
        stream = payload.get("streams", [])[0]
        width = int(stream.get("width", 0))
        height = int(stream.get("height", 0))
    except (OSError, ValueError, IndexError, json.JSONDecodeError, subprocess.TimeoutExpired):
        width = 0
        height = 0
    if width < 1 or height < 1:
        raise RuntimeError("圖片無法解碼")
    if width > 8192 or height > 8192 or width * height > 40_000_000:
        raise RuntimeError("圖片尺寸過大；最長邊限 8192，總像素限 4,000 萬")
    return {"width": width, "height": height}


def save_uploaded_image(content_type: str, body: bytes) -> Dict[str, Any]:
    try:
        envelope = (
            "Content-Type: %s\r\nMIME-Version: 1.0\r\n\r\n" % content_type
        ).encode("latin-1") + body
        message = BytesParser(policy=policy.default).parsebytes(envelope)
    except (UnicodeEncodeError, ValueError):
        raise RuntimeError("圖片上傳格式錯誤")
    if not message.is_multipart():
        raise RuntimeError("圖片上傳格式錯誤")

    matches = []
    for part in message.iter_parts():
        if part.get_content_disposition() != "form-data":
            continue
        if part.get_param("name", header="content-disposition") != "file":
            continue
        matches.append(part)
    if len(matches) != 1:
        raise RuntimeError("一次只能上傳一張圖片")

    part = matches[0]
    data = part.get_payload(decode=True)
    if not isinstance(data, bytes) or not data:
        raise RuntimeError("圖片內容是空的")
    if len(data) > MAX_UPLOAD_BYTES:
        raise RuntimeError("圖片不可超過 20 MB")

    extension = image_extension(data)
    upload_id = secrets.token_hex(16) + extension
    destination = UPLOAD_DIR / upload_id
    destination.write_bytes(data)
    try:
        dimensions = inspect_image(destination)
    except Exception:
        try:
            destination.unlink()
        except OSError:
            pass
        raise

    original_name = Path(part.get_filename() or ("image" + extension)).name[:160]
    return {
        "height": dimensions["height"],
        "id": upload_id,
        "name": original_name,
        "size": human_size(len(data)),
        "url": "/uploads/" + upload_id,
        "width": dimensions["width"],
    }


def delete_uploaded_image(upload_id: Any) -> str:
    if JOB.is_running():
        raise RuntimeError("工作進行中，暫時不能移除輸入圖片")
    path = uploaded_image_path(upload_id)
    if path is None:
        raise RuntimeError("未指定要移除的圖片")
    try:
        path.unlink()
    except OSError as error:
        raise RuntimeError("無法移除圖片：%s" % error)
    return "已移除暫存圖片"


def start_action(payload: Dict[str, Any]) -> str:
    action = payload.get("action")
    if action == "stop":
        return "已送出停止訊號" if JOB.stop() else "目前沒有可停止的工作"
    if action == "reveal":
        OUTPUT_DIR.mkdir(parents=True, exist_ok=True)
        subprocess.Popen(["/usr/bin/open", str(OUTPUT_DIR)], start_new_session=True)
        return "已打開輸出資料夾"
    if JOB.is_running():
        raise RuntimeError("目前已有工作進行中，請先停止或等候完成")

    if action == "deploy":
        if payload.get("licenseAccepted") is not True:
            raise RuntimeError("請先確認模型授權")
        require_file(DEPLOY_SCRIPT, "部署腳本")
        JOB.start(
            "deploy",
            [str(DEPLOY_SCRIPT), "--setup-only", "--yes", "--accept-license"],
            PROJECT_ROOT,
        )
        return "部署工作已開始"

    if action == "generate":
        prompt = str(payload.get("prompt", "")).strip()
        mode = payload.get("mode")
        try:
            frames = int(payload.get("frames", 22))
        except (TypeError, ValueError):
            raise RuntimeError("影片時長格式錯誤")
        first_frame = uploaded_image_path(payload.get("firstFrame"))
        last_frame = uploaded_image_path(payload.get("lastFrame"))
        if not prompt:
            raise RuntimeError("請先輸入影片提示詞")
        if len(prompt) > 4000:
            raise RuntimeError("提示詞最多 4000 字")
        if mode not in ("preview", "balanced"):
            raise RuntimeError("未知的生成模式")
        if frames not in ALLOWED_FRAME_COUNTS:
            raise RuntimeError("影片時長不在支援範圍")
        if last_frame is not None and first_frame is None:
            raise RuntimeError("使用尾幀時也必須提供首幀")
        binary = REPO_DIR / "h3"
        require_file(binary, "H3 執行檔")
        if not model_is_complete():
            raise RuntimeError("模型尚未完整部署")
        metal = probe_metal(force=True)
        if not metal["ready"]:
            raise RuntimeError(str(metal["message"]))
        if not command_exists("ffmpeg") or not command_exists("ffprobe"):
            raise RuntimeError("FFmpeg／FFprobe 尚未就緒")
        OUTPUT_DIR.mkdir(parents=True, exist_ok=True)
        output = OUTPUT_DIR / ("h3-%s.mp4" % dt.datetime.now().strftime("%Y%m%d-%H%M%S"))
        if mode == "balanced":
            settings = ["--width", "512", "--height", "512", "--frames", str(frames), "--steps", "20", "--layers", "45", "--reuse", "2"]
        else:
            settings = ["--width", "256", "--height", "256", "--frames", str(frames), "--steps", "4", "--layers", "50", "--reuse", "1"]
        command = [str(binary), "-d", str(MODEL_DIR)] + settings
        if first_frame is not None:
            command += ["--first-frame", str(first_frame)]
        if last_frame is not None:
            command += ["--last-frame", str(last_frame)]
        command += ["--ssd-streaming", "--profile", "-p", prompt, "-o", str(output)]
        JOB.start("generate", command, REPO_DIR)
        return "影片生成已開始"

    if action == "cleanup":
        if payload.get("confirmation") != "DELETE H3":
            raise RuntimeError("清除確認字串不符")
        require_file(CLEANUP_SCRIPT, "清除腳本")
        JOB.start("cleanup", [str(CLEANUP_SCRIPT), "--yes"], PROJECT_ROOT)
        return "清除工作已開始"

    raise RuntimeError("未知操作")


class Handler(SimpleHTTPRequestHandler):
    server_version = "H3LocalStudio/1.1"

    def log_message(self, fmt: str, *args: Any) -> None:
        print("[h3-control] %s - %s" % (self.address_string(), fmt % args))

    def end_headers(self) -> None:
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("X-Frame-Options", "DENY")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header(
            "Content-Security-Policy",
            "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; "
            "connect-src 'self'; img-src 'self' data:; media-src 'self'; frame-ancestors 'none'",
        )
        super().end_headers()

    def send_json(self, payload: Dict[str, Any], status: int = 200) -> None:
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self) -> None:
        path = urllib.parse.urlparse(self.path).path
        if path == "/api/health":
            self.send_json({"ok": True})
            return
        if path == "/api/status":
            self.send_json(status_payload())
            return
        if path.startswith("/media/"):
            self.serve_media(path[len("/media/"):])
            return
        if path.startswith("/uploads/"):
            self.serve_upload(path[len("/uploads/"):])
            return
        self.serve_static(path)

    def do_POST(self) -> None:
        path = urllib.parse.urlparse(self.path).path
        if self.headers.get("X-H3-Control") != "local":
            self.send_json({"error": "拒絕非本機控制請求"}, HTTPStatus.FORBIDDEN)
            return
        try:
            if path == "/api/upload":
                if JOB.is_running():
                    raise RuntimeError("工作進行中，暫時不能上傳圖片")
                if self.headers.get_content_type() != "multipart/form-data":
                    self.send_json({"error": "請使用圖片上傳格式"}, HTTPStatus.UNSUPPORTED_MEDIA_TYPE)
                    return
                length = int(self.headers.get("Content-Length", "0"))
                if length < 1 or length > MAX_UPLOAD_BODY_BYTES:
                    self.send_json({"error": "圖片不可超過 20 MB"}, HTTPStatus.REQUEST_ENTITY_TOO_LARGE)
                    return
                uploaded = save_uploaded_image(
                    self.headers.get("Content-Type", ""),
                    self.rfile.read(length),
                )
                self.send_json({"file": uploaded, "message": "圖片已安全載入"}, HTTPStatus.CREATED)
                return

            if self.headers.get_content_type() != "application/json":
                self.send_json({"error": "請求格式錯誤"}, HTTPStatus.UNSUPPORTED_MEDIA_TYPE)
                return
            length = int(self.headers.get("Content-Length", "0"))
            if length < 1 or length > 16_384:
                raise ValueError("invalid request size")
            payload = json.loads(self.rfile.read(length).decode("utf-8"))
            if path == "/api/action":
                message = start_action(payload)
                self.send_json({"message": message})
                return
            if path == "/api/upload/delete":
                self.send_json({"message": delete_uploaded_image(payload.get("id"))})
                return
            if path == "/api/shutdown":
                self.send_json({"message": "控制台正在關閉"})
                if HTTP_SERVER is not None:
                    threading.Thread(target=HTTP_SERVER.shutdown, daemon=True).start()
                return
            self.send_json({"error": "找不到端點"}, HTTPStatus.NOT_FOUND)
        except (json.JSONDecodeError, ValueError):
            self.send_json({"error": "無效的 JSON 請求"}, HTTPStatus.BAD_REQUEST)
        except RuntimeError as error:
            self.send_json({"error": str(error)}, HTTPStatus.CONFLICT)
        except Exception as error:  # defensive local boundary
            self.send_json({"error": "操作失敗：%s" % error}, HTTPStatus.INTERNAL_SERVER_ERROR)

    def serve_static(self, request_path: str) -> None:
        relative = "index.html" if request_path in ("", "/") else urllib.parse.unquote(request_path.lstrip("/"))
        candidate = (STATIC_DIR / relative).resolve()
        try:
            candidate.relative_to(STATIC_DIR.resolve())
        except ValueError:
            self.send_error(HTTPStatus.FORBIDDEN)
            return
        if candidate.is_dir():
            candidate = candidate / "index.html"
        if not candidate.is_file():
            self.send_error(HTTPStatus.NOT_FOUND)
            return
        self.serve_file(candidate)

    def serve_media(self, encoded_name: str) -> None:
        name = urllib.parse.unquote(encoded_name)
        if not name or name != Path(name).name or not name.lower().endswith(".mp4"):
            self.send_error(HTTPStatus.BAD_REQUEST)
            return
        candidate = (OUTPUT_DIR / name).resolve()
        try:
            candidate.relative_to(OUTPUT_DIR.resolve())
        except ValueError:
            self.send_error(HTTPStatus.FORBIDDEN)
            return
        if not candidate.is_file():
            self.send_error(HTTPStatus.NOT_FOUND)
            return
        self.serve_file(candidate, attachment=False)

    def serve_upload(self, encoded_name: str) -> None:
        try:
            candidate = uploaded_image_path(urllib.parse.unquote(encoded_name))
        except RuntimeError:
            self.send_error(HTTPStatus.BAD_REQUEST)
            return
        if candidate is None:
            self.send_error(HTTPStatus.NOT_FOUND)
            return
        self.serve_file(candidate)

    def serve_file(self, path: Path, attachment: bool = False) -> None:
        content_type = mimetypes.guess_type(str(path))[0] or "application/octet-stream"
        size = path.stat().st_size
        self.send_response(HTTPStatus.OK)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(size))
        if attachment:
            self.send_header("Content-Disposition", "attachment")
        self.end_headers()
        with path.open("rb") as file:
            shutil.copyfileobj(file, self.wfile)


def main() -> None:
    global HTTP_SERVER
    if not STATIC_DIR.joinpath("index.html").is_file():
        raise SystemExit("Missing control-center static files: %s" % STATIC_DIR)
    SERVER_PID.write_text(str(os.getpid()), encoding="utf-8")
    HTTP_SERVER = ThreadingHTTPServer((HOST, PORT), Handler)
    HTTP_SERVER.daemon_threads = True
    print("[h3-control] H3 Local Studio: http://%s:%d" % (HOST, PORT), flush=True)
    try:
        HTTP_SERVER.serve_forever(poll_interval=0.4)
    finally:
        try:
            SERVER_PID.unlink()
        except OSError:
            pass
        HTTP_SERVER.server_close()


if __name__ == "__main__":
    main()
