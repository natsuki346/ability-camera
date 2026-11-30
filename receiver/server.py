#!/usr/bin/env python3
"""Minimal, non-persisting HTTP receiver for the Ability Cam XIAO v0 protocol."""

from __future__ import annotations

import argparse
import base64
from collections import defaultdict
from collections import deque
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import threading
import time
from datetime import datetime, timezone
from urllib.parse import parse_qs, urlsplit


REPORT_INTERVAL_SECONDS = 10
AUDIO_BYTES_PER_SECOND = 32_000
JPEG_START_OF_FRAME_MARKERS = {
    0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7,
    0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF,
}


def jpeg_dimensions(data: bytes) -> tuple[int, int] | None:
    """Read JPEG width and height from its start-of-frame marker."""
    if not data.startswith(b"\xff\xd8"):
        return None
    index = 2
    while index < len(data):
        if data[index] != 0xFF:
            return None
        while index < len(data) and data[index] == 0xFF:
            index += 1
        if index >= len(data):
            return None
        marker = data[index]
        index += 1
        if marker in {0xD8, 0x01} or 0xD0 <= marker <= 0xD7:
            continue
        if marker in {0xD9, 0xDA} or index + 2 > len(data):
            return None
        segment_length = int.from_bytes(data[index:index + 2], "big")
        if segment_length < 2 or index + segment_length > len(data):
            return None
        if marker in JPEG_START_OF_FRAME_MARKERS:
            if segment_length < 7:
                return None
            height = int.from_bytes(data[index + 3:index + 5], "big")
            width = int.from_bytes(data[index + 5:index + 7], "big")
            return width, height
        index += segment_length
    return None


class ReceiveStats:
    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._received: dict[tuple[str, str], int] = defaultdict(int)
        self._missing: dict[tuple[str, str], int] = defaultdict(int)
        self._highest_seq: dict[tuple[str, str], int] = {}
        self._resets: dict[tuple[str, str], int] = defaultdict(int)
        self._capture_lag_ms: dict[tuple[str, str], int] = {}
        self._first_seq: dict[tuple[str, str], int] = {}
        self._last_seq: dict[tuple[str, str], int] = {}

    def record(self, kind: str, device_id: str, seq: int, captured_ms: int, received_ms: int) -> int:
        key = (kind, device_id)
        with self._lock:
            self._first_seq.setdefault(key, seq)
            self._last_seq[key] = seq
            highest = self._highest_seq.get(key)
            if highest is None:
                # Sequence numbering starts at zero, so a first observation above
                # zero means earlier generated frames did not reach this receiver.
                self._missing[key] += seq
                self._highest_seq[key] = seq
            elif seq == 0 and highest > 0:
                # X-Seq restarts at zero after the device reboots.
                self._resets[key] += 1
                self._highest_seq[key] = 0
            else:
                if seq > highest + 1:
                    self._missing[key] += seq - highest - 1
                if seq > highest:
                    self._highest_seq[key] = seq
            self._received[key] += 1
            self._capture_lag_ms[key] = received_ms - captured_ms
            return self._received[key]

    def snapshot(self) -> list[tuple[str, str, int, int, int, int | None, int | None, int | None]]:
        with self._lock:
            keys = set(self._received) | {("frame", ""), ("audio", "")}
            return [
                (kind, device_id, self._received[(kind, device_id)],
                 self._missing[(kind, device_id)], self._resets[(kind, device_id)],
                 self._capture_lag_ms.get((kind, device_id)), self._first_seq.get((kind, device_id)),
                 self._last_seq.get((kind, device_id)))
                for kind, device_id in sorted(keys)
            ]


class LivePayloads:
    """Short in-memory relay for the paired iPhone; raw media is never written to disk."""
    def __init__(self, capacity: int = 30) -> None:
        self._lock = threading.Lock()
        self._items = {"frame": deque(maxlen=capacity), "audio": deque(maxlen=capacity)}
        self._cursor = {"frame": 0, "audio": 0}

    def publish(self, kind: str, device_id: str, seq: int, captured_ms: str, received_ms: int,
                body: bytes) -> None:
        with self._lock:
            self._cursor[kind] += 1
            self._items[kind].append({
                "cursor": self._cursor[kind], "device_id": device_id, "seq": seq,
                "captured_ms": int(captured_ms), "received_ms": received_ms,
                "payload_base64": base64.b64encode(body).decode("ascii"),
            })

    def read_after(self, frame_cursor: int, audio_cursor: int) -> dict[str, object]:
        with self._lock:
            return {
                "frames": [item for item in self._items["frame"] if item["cursor"] > frame_cursor],
                "audio": [item for item in self._items["audio"] if item["cursor"] > audio_cursor],
                "frame_cursor": self._cursor["frame"], "audio_cursor": self._cursor["audio"],
            }


class ReceiverServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def __init__(self, address: tuple[str, int]) -> None:
        super().__init__(address, ReceiverHandler)
        self.stats = ReceiveStats()
        self.live_payloads = LivePayloads()
        self.started_at = time.monotonic()


class ReceiverHandler(BaseHTTPRequestHandler):
    # XIAO's HTTPClient already enables setReuse(true). Keep the response
    # connection alive so frame/audio POSTs can reuse the TCP connection.
    protocol_version = "HTTP/1.1"
    server: ReceiverServer

    def log_message(self, _format: str, *_args: object) -> None:
        # Keep request-level payload and access logs out of the terminal.
        return

    def do_GET(self) -> None:
        request = urlsplit(self.path)
        if request.path == "/v0/stream":
            query = parse_qs(request.query)
            try:
                frame_cursor = max(0, int(query.get("frame_after", ["0"])[0]))
                audio_cursor = max(0, int(query.get("audio_after", ["0"])[0]))
            except ValueError:
                self._reply(400, b"stream cursors must be integers\n", "text/plain; charset=utf-8")
                return
            payload = json.dumps(self.server.live_payloads.read_after(frame_cursor, audio_cursor),
                                 separators=(",", ":")).encode("utf-8")
            self._reply(200, payload, "application/json; charset=utf-8")
            return
        if request.path != "/v0/time":
            self._reply(404)
            return
        now_ms = int(datetime.now(timezone.utc).timestamp() * 1000)
        self._reply(200, str(now_ms).encode("ascii"), "text/plain; charset=utf-8")

    def do_POST(self) -> None:
        routes = {
            "/v0/frame": ("frame", "image/jpeg", None),
            "/v0/audio": ("audio", "application/octet-stream", AUDIO_BYTES_PER_SECOND),
        }
        route = routes.get(self.path)
        if route is None:
            self._reply(404)
            return

        kind, expected_type, expected_size = route
        content_type = self.headers.get("Content-Type", "").split(";", 1)[0].strip().lower()
        if content_type != expected_type:
            self._reply(400, b"unexpected Content-Type\n", "text/plain; charset=utf-8")
            return

        try:
            content_length = int(self.headers.get("Content-Length", ""))
            seq = int(self.headers.get("X-Seq", ""))
        except ValueError:
            self._reply(400, b"Content-Length and X-Seq are required integers\n", "text/plain; charset=utf-8")
            return
        device_id = self.headers.get("X-Device-Id", "").strip()
        captured_ms = self.headers.get("X-Captured-Ms", "")
        if not device_id or seq < 0 or not captured_ms.isdecimal():
            self._reply(400, b"X-Device-Id, non-negative X-Seq, and X-Captured-Ms are required\n",
                        "text/plain; charset=utf-8")
            return
        if content_length < 0 or (expected_size is not None and content_length != expected_size):
            self._reply(400, b"unexpected body size\n", "text/plain; charset=utf-8")
            return

        # Measure the body read separately from validation/registration and response.
        # All durations use this Mac's monotonic clock; they are not XIAO response times.
        body_read_started_ns = time.perf_counter_ns()
        body = self.rfile.read(content_length)
        body_read_finished_ns = time.perf_counter_ns()
        if len(body) != content_length:
            self._reply(400, b"incomplete request body\n", "text/plain; charset=utf-8")
            return
        process_started_ns = body_read_finished_ns
        if kind == "frame":
            if not body.endswith(b"\xff\xd9") or jpeg_dimensions(body) != (640, 480):
                self._reply(400, b"body must be a 640x480 JPEG image\n", "text/plain; charset=utf-8")
                return

        received_ms = int(datetime.now(timezone.utc).timestamp() * 1000)
        received_n = self.server.stats.record(kind, device_id, seq, int(captured_ms), received_ms)
        if kind != "frame":
            print(f"[audio-rx] device={device_id} seq={seq} captured_ms={captured_ms} received_ms={received_ms} received_n={received_n} bytes={content_length}", flush=True)
        self.server.live_payloads.publish(kind, device_id, seq, captured_ms, received_ms, body)
        process_finished_ns = time.perf_counter_ns()
        reply_started_ns = process_finished_ns
        self._reply(200)
        reply_finished_ns = time.perf_counter_ns()
        if kind == "frame":
            print(f"[frame-rx] device={device_id} seq={seq} captured_ms={captured_ms} received_ms={received_ms} received_n={received_n}", flush=True)
            print(
                f"[frame-rx-timing] device={device_id} seq={seq} clock=perf_counter_ns "
                f"body_read_ms={(body_read_finished_ns - body_read_started_ns) / 1_000_000:.3f} "
                f"validate_register_ms={(process_finished_ns - process_started_ns) / 1_000_000:.3f} "
                f"reply_write_ms={(reply_finished_ns - reply_started_ns) / 1_000_000:.3f}",
                flush=True,
            )

    def _reply(self, status: int, body: bytes = b"", content_type: str | None = None) -> None:
        self.send_response(status)
        self.send_header("Content-Length", str(len(body)))
        if content_type:
            self.send_header("Content-Type", content_type)
        self.end_headers()
        if body:
            self.wfile.write(body)


def report_periodically(server: ReceiverServer, stop: threading.Event) -> None:
    while not stop.wait(REPORT_INTERVAL_SECONDS):
        elapsed = int(time.monotonic() - server.started_at)
        entries = []
        for kind, device_id, received, missing, resets, capture_lag_ms, first_seq, last_seq in server.stats.snapshot():
            label = f"{kind}" + (f"[{device_id}]" if device_id else "")
            lag = f" capture_to_mac_ms={capture_lag_ms}" if capture_lag_ms is not None else ""
            seq_range = f" seq={first_seq}..{last_seq}" if first_seq is not None else ""
            entries.append(f"{label} received={received} seq_missing={missing} seq_resets={resets}{seq_range}{lag}")
        print(f"[status] up={elapsed}s | " + " | ".join(entries), flush=True)


def main() -> None:
    parser = argparse.ArgumentParser(description="Ability Cam XIAO v0 HTTP receiver")
    parser.add_argument("--host", default="0.0.0.0", help="listen address (default: all interfaces)")
    parser.add_argument("--port", type=int, default=8080)
    args = parser.parse_args()

    server = ReceiverServer((args.host, args.port))
    stop = threading.Event()
    reporter = threading.Thread(target=report_periodically, args=(server, stop), daemon=True)
    reporter.start()
    started_ms = int(datetime.now(timezone.utc).timestamp() * 1000)
    print(f"[receiver] stage=start start_ms={started_ms}", flush=True)
    print(f"[receiver] listening on http://{args.host}:{args.port} (reports every {REPORT_INTERVAL_SECONDS}s)",
          flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\n[receiver] stopping", flush=True)
    finally:
        ended_ms = int(datetime.now(timezone.utc).timestamp() * 1000)
        print(f"[receiver] stage=end end_ms={ended_ms}", flush=True)
        stop.set()
        server.server_close()


if __name__ == "__main__":
    main()
