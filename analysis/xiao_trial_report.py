#!/usr/bin/env python3
"""Aggregate one 60-second XIAO -> Mac -> iPhone trial from existing logs.

The report deliberately marks stages unconfirmed when the current log format
does not provide a timestamp or an unambiguous (device_id, seq) join key.
Standard library only.
"""

from __future__ import annotations

import argparse
import json
import math
import re
import statistics
from dataclasses import dataclass
from pathlib import Path

WINDOW_MS = 60_000


def fields(line: str) -> dict[str, str]:
    return dict(re.findall(r"([A-Za-z_][A-Za-z0-9_]*)=([^\s|]+)", line))


def integer(value: str | None) -> int | None:
    try:
        return int(value) if value is not None else None
    except ValueError:
        return None


def inside(t: int | None, start: int, end: int) -> bool:
    return t is not None and start <= t < end


@dataclass(frozen=True, order=True)
class FrameKey:
    device_id: str
    seq: int


@dataclass
class FrameSample:
    key: FrameKey
    captured_ms: int
    face: bool
    row: dict


@dataclass
class Inputs:
    xiao_tx: list[tuple[FrameKey, int, bool]]
    mac_rx: list[tuple[FrameKey, int, int]]
    phone_fetch: list[tuple[FrameKey | None, int, int, int, int | None]]
    analysis_start: list[tuple[str | None, int, int, int | None, int | None]]
    analysis_done: list[tuple[str | None, int, int, int | None, int | None]]
    preview: list[tuple[str | None, int, int | None, int]]
    queue_replacements: list[tuple[str | None, int, int | None, int]]
    queue_replaced_total: int | None
    queue_replace_timestamps: bool
    batch_skipped: list[tuple[int, int]]
    saved: list[FrameSample]
    jsonl_frames: list[tuple[int, bool]]
    jsonl_input_source: str | None
    jsonl_start_ms: int | None
    audio_rows: list[tuple[int, list]]
    serial_status: list[tuple[int, int, int, int]]
    mac_audio_status: list[tuple[int, int]]
    audio_tx: list[tuple[FrameKey, int, bool]]
    audio_rx: list[tuple[FrameKey, int, int]]
    phone_audio_fetch: list[tuple[FrameKey, int, int]]
    frame_http: list[tuple[int, float]]
    audio_http: list[tuple[int, float]]
    xiao_trial_start_ms: int | None
    xiao_trial_end_ms: int | None
    xiao_trial_audio_counts: tuple[int, int, int] | None
    xiao_trial_profile: str | None
    xiao_trial_result: dict[str, str] | None
    xiao_trials: list[dict[str, str]]
    xiao_time_basis: str | None
    mac_start_ms: int | None
    mac_end_ms: int | None
    iphone_trial: tuple[int, int] | None
    device_ids: set[str]


def load_inputs(xiao_path: Path | None, mac_path: Path | None,
                iphone_path: Path | None, jsonl_path: Path | None,
                requested_device_id: str | None) -> Inputs:
    raw_tx: list[tuple[int, int, bool]] = []
    mac_rx: list[tuple[FrameKey, int, int]] = []
    phone_fetch: list[tuple[FrameKey | None, int, int, int, int | None]] = []
    analysis_start: list[tuple[str | None, int, int, int | None, int | None]] = []
    analysis_done: list[tuple[str | None, int, int, int | None, int | None]] = []
    preview: list[tuple[str | None, int, int | None, int]] = []
    queue_replacements: list[tuple[str | None, int, int | None, int]] = []
    batch_skipped: list[tuple[int, int]] = []
    queue_replaced_total: int | None = None
    queue_replace_timestamps = False
    serial_status: list[tuple[int, int, int, int]] = []
    mac_audio_status: list[tuple[int, int]] = []
    audio_tx: list[tuple[FrameKey, int, bool]] = []
    audio_rx: list[tuple[FrameKey, int, int]] = []
    phone_audio_fetch: list[tuple[FrameKey, int, int]] = []
    frame_http: list[tuple[int, float]] = []
    audio_http: list[tuple[int, float]] = []
    xiao_trial_start_ms: int | None = None
    xiao_trial_end_ms: int | None = None
    xiao_trial_audio_counts: tuple[int, int, int] | None = None
    xiao_trial_profile: str | None = None
    xiao_trial_result: dict[str, str] | None = None
    xiao_trials: list[dict[str, str]] = []
    xiao_trial_starts: dict[str, dict[str, str]] = {}
    xiao_trial_by_id: dict[str, dict[str, str]] = {}
    xiao_time_basis: str | None = None
    mac_start_ms: int | None = None
    mac_end_ms: int | None = None
    iphone_trial_start: int | None = None
    iphone_trial_end: int | None = None
    saved_raw: list[dict] = []
    jsonl_frames: list[tuple[int, bool]] = []
    jsonl_input_source: str | None = None
    jsonl_start_ms: int | None = None
    audio_rows: list[tuple[int, list]] = []
    device_ids: set[str] = set()

    if xiao_path:
        for line in xiao_path.read_text(errors="replace").splitlines():
            if line.startswith("[frame-tx]"):
                f = fields(line)
                seq, captured = integer(f.get("seq")), integer(f.get("captured_ms"))
                if seq is not None and captured is not None:
                    raw_tx.append((seq, captured, f.get("ok") == "1"))
                    http_ms = integer(f.get("http_ms"))
                    if http_ms is not None:
                        frame_http.append((captured, float(http_ms)))
                    if f.get("device"):
                        device_ids.add(f["device"])
            elif line.startswith("[audio-tx]"):
                f = fields(line)
                seq, captured = integer(f.get("seq")), integer(f.get("captured_ms"))
                if seq is not None and captured is not None and f.get("device"):
                    device_ids.add(f["device"])
                    audio_tx.append((FrameKey(f["device"], seq), captured, f.get("ok") == "1"))
                    http_ms = integer(f.get("http_ms"))
                    if http_ms is not None:
                        audio_http.append((captured, float(http_ms)))
            elif line.startswith("[trial]"):
                f = fields(line)
                if f.get("stage") == "start":
                    xiao_trial_start_ms = integer(f.get("start_ms"))
                    xiao_time_basis = f.get("time_basis", "server_epoch")
                    xiao_trial_starts[f.get("id", "")] = f
                    if f.get("device"):
                        device_ids.add(f["device"])
                elif f.get("stage") == "end":
                    xiao_trial_end_ms = integer(f.get("end_ms"))
                    xiao_time_basis = f.get("time_basis", xiao_time_basis or "server_epoch")
                    xiao_trial_profile = f.get("profile")
                    xiao_trial_result = {**xiao_trial_starts.get(f.get("id", ""), {}), **f}
                    xiao_trials.append(xiao_trial_result)
                    if f.get("id"):
                        xiao_trial_by_id[f["id"]] = xiao_trial_result
                    vals = tuple(integer(f.get(name)) for name in ("audio_ok", "audio_fail", "audio_drop"))
                    if all(v is not None for v in vals):
                        xiao_trial_audio_counts = (int(vals[0]), int(vals[1]), int(vals[2]))
                elif f.get("stage") in {"quality", "timing", "interval", "io"}:
                    # New firmware emits short, independently parseable summary
                    # lines. Merge by trial id; legacy single-line summaries remain valid.
                    result = xiao_trial_by_id.get(f.get("id", ""))
                    if result is None and f.get("id") in xiao_trial_starts:
                        result = dict(xiao_trial_starts[f["id"]])
                        xiao_trial_by_id[f["id"]] = result
                        xiao_trials.append(result)
                    if result is not None:
                        result.update(f)
                        xiao_trial_result = result
                        if f.get("stage") == "io":
                            vals = tuple(integer(f.get(name)) for name in ("audio_ok", "audio_fail", "audio_drop"))
                            if all(v is not None for v in vals):
                                xiao_trial_audio_counts = (int(vals[0]), int(vals[1]), int(vals[2]))
            elif line.startswith("[status]"):
                f = fields(line)
                up = integer(f.get("up", "").removesuffix("s"))
                # In status lines the first "ok" is the frame counter; audio ok is separate.
                m = re.search(r"\baudio\s+ok=(\d+)", line)
                audio_ok = integer(m.group(1)) if m else None
                audio_drop_match = re.search(r"\baudio\s+ok=\d+\s+fail=\d+\s+drop=(\d+)", line)
                audio_drop = integer(audio_drop_match.group(1)) if audio_drop_match else None
                frame_ok = integer(re.search(r"\bframe\s+seq_next=\d+\s+ok=(\d+)", line).group(1)) if re.search(r"\bframe\s+seq_next=\d+\s+ok=(\d+)", line) else None
                if up is not None and audio_ok is not None and audio_drop is not None and frame_ok is not None:
                    serial_status.append((up, frame_ok, audio_ok, audio_drop))

    if mac_path:
        for line in mac_path.read_text(errors="replace").splitlines():
            if line.startswith("[receiver]"):
                f = fields(line)
                if f.get("stage") == "start":
                    mac_start_ms = integer(f.get("start_ms"))
                elif f.get("stage") == "end":
                    mac_end_ms = integer(f.get("end_ms"))
            elif line.startswith("[frame-rx]"):
                f = fields(line)
                seq, captured, received = integer(f.get("seq")), integer(f.get("captured_ms")), integer(f.get("received_ms"))
                device = f.get("device")
                if None not in (seq, captured, received) and device:
                    device_ids.add(device)
                    mac_rx.append((FrameKey(device, seq), captured, received))
            elif line.startswith("[audio-rx]"):
                f = fields(line)
                seq, captured, received = integer(f.get("seq")), integer(f.get("captured_ms")), integer(f.get("received_ms"))
                device = f.get("device")
                if None not in (seq, captured, received) and device:
                    device_ids.add(device)
                    audio_rx.append((FrameKey(device, seq), captured, received))
            elif line.startswith("[status]"):
                # Mac receiver's monotonic uptime and per-kind cumulative received counts.
                up = integer(fields(line).get("up", "").removesuffix("s"))
                if up is None:
                    mt = re.search(r"\bup=(\d+)s", line)
                    up = integer(mt.group(1)) if mt else None
                m = re.search(r"audio(?:\[([^]]+)\])?\s+received=(\d+)", line)
                if up is not None and m:
                    mac_audio_status.append((up, int(m.group(2))))

    if iphone_path:
        for line in iphone_path.read_text(errors="replace").splitlines():
            f = fields(line)
            if line.startswith("[xiao-fetch]"):
                seq = integer(f.get("selected_seq")); captured = integer(f.get("selected_captured_ms")); t = integer(f.get("received_ms"))
                if seq is not None and t is not None:
                    key = FrameKey(f["device"], seq) if f.get("device") else None
                    if f.get("device"):
                        device_ids.add(f["device"])
                    phone_fetch.append((key, seq, t, integer(f.get("batch_skipped")) or 0, captured))
                    batch_skipped.append((captured if captured is not None else t,
                                          integer(f.get("batch_skipped")) or 0))
            elif line.startswith("[xiao-audio-fetch]"):
                seq, captured, received = integer(f.get("seq")), integer(f.get("captured_ms")), integer(f.get("received_ms"))
                if None not in (seq, captured, received) and f.get("device"):
                    phone_audio_fetch.append((FrameKey(f["device"], seq), captured, received))
            elif line.startswith("[xiao-frame]") and f.get("stage") == "analysis_start":
                seq, t = integer(f.get("seq")), integer(f.get("captured_ms"))
                if seq is not None and t is not None:
                    analysis_start.append((f.get("device"), seq, t,
                                           integer(f.get("fetch_to_start_ms")), integer(f.get("queue_wait_ms"))))
                    if f.get("device"):
                        device_ids.add(f["device"])
                if integer(f.get("pending_replaced_n")):
                    # This is a cumulative-on-pending count, not a timestamped event.
                    pass
            elif line.startswith("[xiao-frame]") and f.get("stage") == "analysis_done":
                seq, t = integer(f.get("seq")), integer(f.get("captured_ms"))
                if seq is not None and t is not None:
                    analysis_done.append((f.get("device"), seq, t,
                                          integer(f.get("started_ms")), integer(f.get("completed_ms"))))
                    if f.get("device"):
                        device_ids.add(f["device"])
            elif line.startswith("[xiao-frame]") and f.get("stage") == "preview_updated":
                seq, captured, t = integer(f.get("seq")), integer(f.get("captured_ms")), integer(f.get("updated_ms"))
                if seq is not None and t is not None:
                    preview.append((f.get("device"), seq, captured, t))
                    if f.get("device"):
                        device_ids.add(f["device"])
            elif line.startswith("[xiao-frame]") and f.get("stage") == "queue_replace":
                seq, captured, t = (integer(f.get("replaced_seq")), integer(f.get("replaced_captured_ms")),
                                    integer(f.get("replaced_ms")))
                if seq is not None and t is not None:
                    queue_replacements.append((f.get("device"), seq, captured, t))
                    if f.get("device"):
                        device_ids.add(f["device"])
            elif line.startswith("[xiao-trial]") and f.get("stage") == "start_ms":
                iphone_trial_start = integer(f.get("value"))
                queue_replace_timestamps = f.get("queue_replace_timestamps") == "1"
            elif line.startswith("[xiao-trial]") and f.get("stage") == "end_ms":
                iphone_trial_end = integer(f.get("value"))
                queue_replaced_total = integer(f.get("queue_replaced"))

    if jsonl_path:
        with jsonl_path.open(errors="replace") as handle:
            for line in handle:
                try:
                    row = json.loads(line)
                except (json.JSONDecodeError, UnicodeDecodeError):
                    continue
                if not isinstance(row, dict):
                    continue
                if "schema" in row and jsonl_input_source is None:
                    jsonl_input_source = row.get("input_source")
                    jsonl_start_ms = integer(str(row.get("started_at_ms", "")))
                if row.get("type") == "frame" and row.get("xiao_seq") is not None:
                    device = row.get("xiao_device_id")
                    seq = integer(str(row.get("xiao_seq")))
                    captured = integer(str(row.get("xiao_captured_ms", row.get("t_ms", ""))))
                    if device and seq is not None and captured is not None:
                        device_ids.add(str(device))
                        saved_raw.append({"device": str(device), "seq": seq, "captured": captured,
                                          "face": row.get("face") is True, "row": row})
                if row.get("type") == "frame":
                    captured_any = integer(str(row.get("xiao_captured_ms", row.get("t_ms", ""))))
                    if captured_any is not None:
                        jsonl_frames.append((captured_any, row.get("face") is True))
                elif row.get("type") == "audio":
                    t = integer(str(row.get("t_ms", "")))
                    if t is not None:
                        audio_rows.append((t, row.get("rms_db") if isinstance(row.get("rms_db"), list) else []))

    # Firmware's existing frame-tx line has no device field. Resolve only when the
    # caller supplied an ID or the companion records establish exactly one ID.
    device = requested_device_id
    if device is None and len(device_ids) == 1:
        device = next(iter(device_ids))
    tx = [(FrameKey(device, seq), captured, ok) for seq, captured, ok in raw_tx] if device else []
    saved = [FrameSample(FrameKey(x["device"], x["seq"]), x["captured"], x["face"], x["row"]) for x in saved_raw]
    return Inputs(tx, mac_rx, phone_fetch, analysis_start, analysis_done, preview, queue_replacements,
                  queue_replaced_total, queue_replace_timestamps, batch_skipped, saved,
                  jsonl_frames, jsonl_input_source, jsonl_start_ms, audio_rows, serial_status, mac_audio_status,
                  audio_tx, audio_rx, phone_audio_fetch, frame_http, audio_http,
                  xiao_trial_start_ms, xiao_trial_end_ms, xiao_trial_audio_counts, xiao_trial_profile,
                  xiao_trial_result, xiao_trials, xiao_time_basis, mac_start_ms, mac_end_ms,
                  (iphone_trial_start, iphone_trial_end) if iphone_trial_start is not None and iphone_trial_end is not None else None,
                  device_ids)


def percentile(values: list[float], p: float) -> float | None:
    if not values:
        return None
    xs = sorted(values)
    pos = (len(xs) - 1) * p
    lo, hi = math.floor(pos), math.ceil(pos)
    return xs[lo] + (xs[hi] - xs[lo]) * (pos - lo)


def timing_line(label: str, values: list[float]) -> str:
    """Show only observed, non-missing measurements; never turn absent fields into 0 ms."""
    if not values:
        return f"- {label}: 未確認（有効な計測値なし）"
    return (f"- {label}: n={len(values)} 中央値/P95/最大 "
            f"{statistics.median(values):.1f}/{percentile(values, .95):.1f}/{max(values):.1f} ms")


def show_count(label: str, value: int | None, note: str = "") -> str:
    if value is None:
        return f"- {label}: 未確認{('（' + note + '）') if note else ''}"
    return f"- {label}: {value}件{('（' + note + '）') if note else ''}"


def report(inputs: Inputs, start_ms: int | None, device_id: str | None,
           xiao_up_start: int | None = None, mac_up_start: int | None = None) -> str:
    selected_trial = inputs.xiao_trial_result
    if inputs.xiao_trials:
        if start_ms is None:
            selected_trial = inputs.xiao_trials[-1]
        else:
            selected_trial = min(inputs.xiao_trials,
                                 key=lambda item: abs((integer(item.get("start_ms")) or start_ms) - start_ms))
    trial_start_ms = integer(selected_trial.get("start_ms")) if selected_trial else inputs.xiao_trial_start_ms
    trial_end_ms = integer(selected_trial.get("end_ms")) if selected_trial else inputs.xiao_trial_end_ms
    trial_profile = selected_trial.get("profile") if selected_trial else inputs.xiao_trial_profile
    trial_time_basis = selected_trial.get("time_basis", inputs.xiao_time_basis) if selected_trial else inputs.xiao_time_basis
    trial_audio_counts = tuple(integer(selected_trial.get(name)) for name in ("audio_ok", "audio_fail", "audio_drop")) if selected_trial else inputs.xiao_trial_audio_counts
    if start_ms is None and inputs.xiao_trial_start_ms is not None:
        start_ms = trial_start_ms
    if start_ms is None and inputs.iphone_trial:
        start_ms = inputs.iphone_trial[0]
    if start_ms is None and inputs.jsonl_start_ms is not None:
        start_ms = inputs.jsonl_start_ms
    if start_ms is None and inputs.saved:
        start_ms = min(x.captured_ms for x in inputs.saved)
    if start_ms is None:
        return "60秒窓の開始時刻を決められません。--start-ms またはiPhoneのxiao-trial startログが必要です。"
    end_ms = start_ms + WINDOW_MS
    common_epoch = trial_time_basis != "xiao_uptime"
    device = device_id or (next(iter(inputs.device_ids)) if len(inputs.device_ids) == 1 else None)
    tx_rows = [(k, t) for k, t, ok in inputs.xiao_tx if ok and inside(t, start_ms, end_ms) and (device is None or k.device_id == device)]
    rx_rows = [(k, t) for k, t, _ in inputs.mac_rx if inside(t, start_ms, end_ms) and (device is None or k.device_id == device)]
    saved_samples = [x for x in inputs.saved if inside(x.captured_ms, start_ms, end_ms) and (device is None or x.key.device_id == device)]
    saved_rows = [(x.key, x.captured_ms) for x in saved_samples]
    tx = {k for k, _ in tx_rows}; rx = {k for k, _ in rx_rows}; saved_keys = {k for k, _ in saved_rows}
    known_by_seq: dict[int, set[FrameKey]] = {}
    capture_by_key: dict[FrameKey, set[int]] = {}
    for key, captured in tx_rows + rx_rows + saved_rows:
        known_by_seq.setdefault(key.seq, set()).add(key)
        capture_by_key.setdefault(key, set()).add(captured)

    def resolve(seq: int, captured: int | None = None, explicit_device: str | None = None) -> FrameKey | None:
        if explicit_device is not None:
            return FrameKey(explicit_device, seq)
        candidates = known_by_seq.get(seq, set())
        expected_device = explicit_device or device
        if expected_device is not None:
            candidates = {key for key in candidates if key.device_id == expected_device}
        if captured is not None:
            candidates = {key for key in candidates if captured in capture_by_key.get(key, set())}
        if len(candidates) == 1:
            return next(iter(candidates))
        # Newer iPhone fetch logs carry device_id and captured_ms, which is enough
        # to identify the fetched key even if an earlier stage log is unavailable.
        return None

    fetch_rows = [(key, seq, t, n, captured) for key, seq, t, n, captured in inputs.phone_fetch
                  if captured is not None and inside(captured, start_ms, end_ms)]
    fetch = {key or resolved for key, seq, _, _, captured in fetch_rows
             if (resolved := (key or resolve(seq, captured))) is not None}
    starts = {key for explicit_device, seq, captured, _, _ in inputs.analysis_start if inside(captured, start_ms, end_ms)
              if (key := resolve(seq, captured, explicit_device)) is not None}
    done = {key for explicit_device, seq, captured, _, _ in inputs.analysis_done if inside(captured, start_ms, end_ms)
            if (key := resolve(seq, captured, explicit_device)) is not None}
    preview = {key for explicit_device, seq, captured, updated in inputs.preview
               if captured is not None and inside(captured, start_ms, end_ms)
               if (key := resolve(seq, None, explicit_device)) is not None}

    has_tx = bool(inputs.xiao_tx)
    has_trace_jsonl = bool(inputs.saved)
    observed_frames = [(t, face) for t, face in inputs.jsonl_frames if inside(t, start_ms, end_ms)]
    xiao_legacy_jsonl = inputs.jsonl_input_source == "xiao_http_v0"
    metric_frames = [(x.captured_ms, x.face) for x in saved_samples] if has_trace_jsonl else (observed_frames if xiao_legacy_jsonl else [])
    saved_count = len(saved_samples) if has_trace_jsonl and common_epoch else None
    identifiable_device = device is not None
    iphone_covers_window = bool(inputs.iphone_trial and inputs.iphone_trial[0] <= start_ms and inputs.iphone_trial[1] >= end_ms)
    phone_times_complete = all(item[4] is not None for item in inputs.phone_fetch)
    phone_window_covered = iphone_covers_window and inputs.queue_replace_timestamps and phone_times_complete
    mac_covers_window = bool(inputs.mac_start_ms is not None and inputs.mac_end_ms is not None
                             and inputs.mac_start_ms <= start_ms and inputs.mac_end_ms >= end_ms)
    xiao_trial_exact = bool(selected_trial and integer(selected_trial.get("start_ms")) == start_ms
                            and integer(selected_trial.get("end_ms")) == end_ms)
    raw_trial_tx = [(k, t, ok) for k, t, ok in inputs.xiao_tx
                    if inside(t, start_ms, end_ms) and (device is None or k.device_id == device)]
    tx_trace_complete = bool(xiao_trial_exact and inputs.xiao_trial_result
                             and len(raw_trial_tx) == (integer(inputs.xiao_trial_result.get("tx_ok")) or 0)
                             + (integer(inputs.xiao_trial_result.get("tx_fail")) or 0)
                             and sum(ok for _, _, ok in raw_trial_tx) == integer(inputs.xiao_trial_result.get("tx_ok")))
    if trial_profile == "A" and xiao_trial_exact:
        tx_count = 0
    elif xiao_trial_exact and selected_trial:
        tx_count = integer(selected_trial.get("tx_ok")) if common_epoch else None
    else:
        tx_count = None
    rx_count = len(rx) if identifiable_device and mac_covers_window and common_epoch else None
    fetch_count = len(fetch) if identifiable_device and phone_window_covered and common_epoch else None
    start_count = len(starts) if identifiable_device and phone_window_covered and common_epoch else None
    done_count = len(done) if identifiable_device and phone_window_covered and common_epoch else None
    preview_count = len(preview) if identifiable_device and phone_window_covered and common_epoch else None
    id_note = f"{device}（" + ("照合可能" if identifiable_device else "device_id不明") + ")"

    basis_label = "epoch ms" if common_epoch else "XIAO uptime ms（他端末と時刻照合不可）"
    lines = ["Ability Cam XIAO 60秒トライアル集計", f"窓: [{start_ms}, {end_ms}) {basis_label}", f"端末: {id_note}", "", "### フレーム経路（device_id + seq）"]
    if selected_trial:
        r = selected_trial
        aligned = integer(r.get("start_ms")) == start_ms and integer(r.get("end_ms")) == end_ms
        target_fps = r.get("target_fps", "未記録")
        rate_label = "上限なし" if r.get("profile") == "A" and target_fps == "0" else f"{target_fps} fps"
        lines += ["", "### XIAO試験本体"]
        lines.append(f"- 試験ID / profile / 設定fps / 達成fps: {r.get('id', '未記録')} / {r.get('profile', '未記録')} / {rate_label} / {r.get('achieved_fps', '未記録')} fps")
        window_match = "指定60秒窓と一致" if common_epoch else "XIAO uptimeの60秒窓と一致"
        lines.append(f"- 撮影窓: {r.get('start_ms', '未記録')}..{r.get('end_ms', '未記録')}（" + (window_match if aligned else "時刻基準が異なる、または60秒窓と不一致") + ")")
        lines.append(f"- JPEG取得成功/失敗/撮影予定を飛ばした数: {r.get('capture_ok', '未記録')}/{r.get('capture_fail', '未記録')}/{r.get('capture_schedule_skipped', '未記録')}、平均/最大サイズ: {r.get('jpeg_avg_bytes', '未記録')}/{r.get('jpeg_max_bytes', '未記録')} bytes")
        lines.append(f"- 取得処理時間 avg/p50/p95/max: {r.get('capture_ms_avg', '未記録')}/{r.get('capture_ms_p50', '未記録')}/{r.get('capture_ms_p95', '未記録')}/{r.get('capture_ms_max', '未記録')} ms")
        lines.append(f"- フレーム古さ（取得完了−camera_fb timestamp）avg/max: {r.get('sensor_age_ms_avg', '未記録')}/{r.get('sensor_age_ms_max', '未記録')} ms")
        lines.append(f"- camera_fb timestamp間隔 p50/p95/max: {r.get('frame_interval_ms_p50', '未記録')}/{r.get('frame_interval_ms_p95', '未記録')}/{r.get('frame_interval_ms_max', '未記録')} ms")
        lines.append(f"- FB-OVF（試験中に抑制して件数計測）: {r.get('fb_ovf', '未記録')}件")
        if integer(r.get("frame_interval_overflow_gt8192")):
            lines.append(f"  - 8192ms超の間隔: {r.get('frame_interval_overflow_gt8192')}件。p50/p95は8192ms上限bucketに入る場合、実値ではなく下限です")
        if r.get("profile") == "A":
            lines.append("- 画像HTTP送信: 試験設定により無効（JPEGはRAM上で直ちに返却し、保存しない）")
        else:
            image_ms = [v for t, v in inputs.frame_http if inside(t, start_ms, end_ms)]
            lines.append(f"- 画像HTTP時間 avg/p95/max: {statistics.mean(image_ms):.1f}/{percentile(image_ms, .95):.1f}/{max(image_ms):.1f} ms" if image_ms else "- 画像HTTP時間: 未確認（frame-tx http_msなし）")
        if r.get("profile") == "C":
            audio_ms = [v for t, v in inputs.audio_http if inside(t, start_ms, end_ms)]
            lines.append(f"- 音声HTTP時間 avg/p95/max: {statistics.mean(audio_ms):.1f}/{percentile(audio_ms, .95):.1f}/{max(audio_ms):.1f} ms" if audio_ms else "- 音声HTTP時間: 未確認（audio-tx http_msなし）")
        audio_counts = ("0/0/0（設定で無効）" if r.get("profile") in {"A", "B"}
                        else f"{r.get('audio_ok', '未記録')}/{r.get('audio_fail', '未記録')}/{r.get('audio_drop', '未記録')}")
        lines.append(f"- 画像送信成功/失敗/省略: {r.get('tx_ok', '未記録')}/{r.get('tx_fail', '未記録')}/{r.get('tx_omitted', '未記録')}、音声送信成功/失敗/drop: {audio_counts}")
    else:
        lines += ["", "### XIAO試験本体", "- 試験条件・取得統計: 未確認（[trial] stage=end サマリーなし）"]
    lines.extend([
        show_count("XIAO送信成功", tx_count, "60秒trialサマリー、Aは送信無効" if tx_count is not None else "60秒trialサマリーまたは共通時刻なし"),
        show_count("Mac受信", rx_count, "receiver start/endが60秒窓を包含しframe-rxを撮影時刻で抽出" if rx_count is not None else "ログなし／device_id未確定／receiverログが窓全体を覆わない"),
        show_count("iPhone取得（バッチ選択）", fetch_count, "xiao-fetch selected_seq" if fetch_count is not None else "ログなし／device_id未確定"),
        show_count("解析開始", start_count, "analysis_start" if start_count is not None else "ログなし／device_id未確定"),
        show_count("解析完了", done_count, "analysis_done" if done_count is not None else "ログなし／device_id未確定"),
        show_count("プレビュー更新", preview_count, "preview_updated" if preview_count is not None else "ログなし／device_id未確定"),
        show_count("JSONL保存", saved_count, "xiao_device_id + xiao_seq" if saved_count is not None else "XIAO追跡フィールド付きframe行なし"),
    ])
    start_timing_by_key: dict[FrameKey, tuple[int | None, int | None]] = {}
    for explicit_device, seq, captured, fetch_to_start, queue_wait in inputs.analysis_start:
        if not inside(captured, start_ms, end_ms):
            continue
        key = resolve(seq, captured, explicit_device)
        if key is not None:
            start_timing_by_key[key] = (fetch_to_start, queue_wait)
    done_timing_by_key: dict[FrameKey, tuple[int | None, int | None]] = {}
    for explicit_device, seq, captured, started, completed in inputs.analysis_done:
        if not inside(captured, start_ms, end_ms):
            continue
        key = resolve(seq, captured, explicit_device)
        if key is not None:
            done_timing_by_key[key] = (started, completed)
    fetch_to_start_values = [float(pair[0]) for pair in start_timing_by_key.values()
                             if pair[0] is not None and pair[0] >= 0]
    queue_wait_values = [float(pair[1]) for pair in start_timing_by_key.values()
                         if pair[1] is not None and pair[1] >= 0]
    proc_by_key = {sample.key: sample.row.get("proc_ms") for sample in saved_samples}
    analysis_duration_values: list[float] = []
    for key, (started, completed) in done_timing_by_key.items():
        proc_ms = proc_by_key.get(key)
        if isinstance(proc_ms, (int, float)) and math.isfinite(proc_ms) and proc_ms >= 0:
            analysis_duration_values.append(float(proc_ms))
        elif started is not None and completed is not None and completed >= started:
            # Millisecond epoch timestamps are a lower-resolution fallback for rows
            # without proc_ms. Missing timestamps are never substituted with zero.
            analysis_duration_values.append(float(completed - started))
    lines += ["", "### iPhone解析時間（device_id + seqで照合）",
              timing_line("取得→解析開始", fetch_to_start_values),
              timing_line("解析キュー待ち", queue_wait_values),
              timing_line("解析時間（JSONL proc_ms優先、欠落時は開始/完了時刻）", analysis_duration_values)]
    if tx_trace_complete and all(v is not None for v in (tx_count, rx_count, fetch_count, start_count, done_count, saved_count)):
        lines.append(f"- 連番の段階別集合: tx→Mac 未受信 {len(tx-rx)}、Mac→取得 未取得 {len(rx-fetch)}、開始→完了 未完了 {len(starts-done)}、完了→保存 未保存 {len(done-saved_keys)}件")
    else:
        lines.append("- 段階間の欠落数: 未確認（必要なログの全窓カバー、一意なdevice_id/seq対応、またはXIAO per-frame送信行の完全性が不足）")
    lines += ["", "### 取得・表示の間引き"]
    skipped = sum(n for t, n in inputs.batch_skipped if inside(t, start_ms, end_ms))
    lines.append(show_count("取得バッチ内で省いたframe", skipped if phone_window_covered else None,
                            "選択frameのcaptured_msで帰属（古いログはphone received_ms）" if inputs.phone_fetch else "xiao-fetchログなし"))
    trial_is_exact_window = bool(inputs.iphone_trial and inputs.iphone_trial[0] == start_ms and inputs.iphone_trial[1] == end_ms)
    queue_events = [event for event in inputs.queue_replacements
                    if event[2] is not None and inside(event[2], start_ms, end_ms)
                    and (device is None or event[0] == device)]
    queue_count = (len(queue_events) if inputs.queue_replace_timestamps and iphone_covers_window
                   else inputs.queue_replaced_total if trial_is_exact_window else None)
    lines.append(show_count("解析待ちで置換されたframe", queue_count,
                            "置換された入力frameのcaptured_msで窓を分類" if inputs.queue_replace_timestamps and iphone_covers_window
                            else "xiao-trial endのsession total（試行がちょうど60秒の場合のみ）" if queue_count is not None
                            else "queue_replace時刻ログがない、またはiPhone記録が窓全体を覆わない"))
    lines.append(show_count("プレビュー更新", preview_count, "更新したframeのcaptured_msで窓に帰属" if preview_count is not None else "時刻またはdevice_idを照合できない"))
    lines += ["", "### 60秒の観察指標"]
    if not metric_frames:
        lines.append("- 保存fps: 未確認（窓内のXIAO由来frame行がない、または入力元が特定できない）")
        lines.append("- 保存フレーム間隔 中央値 / P95 / 最大: 未確認")
        lines.append("- 顔取得率: 未確認")
    else:
        metric_times = sorted(t for t, _ in metric_frames)
        metric_intervals = [b - a for a, b in zip(metric_times, metric_times[1:])]
        face_n = sum(face for _, face in metric_frames)
        metric_count = len(metric_frames)
        lines.append(f"- 保存fps: {metric_count / 60:.3f} frame/s（窓内の保存frame行数 ÷ 60秒）")
        if metric_intervals:
            lines.append(f"- 保存フレーム間隔 中央値 / P95 / 最大: {statistics.median(metric_intervals):.1f} / {percentile(metric_intervals, .95):.1f} / {max(metric_intervals):.1f} ms")
        else:
            lines.append("- 保存フレーム間隔 中央値 / P95 / 最大: 未確認（窓内に2 frame未満）")
        lines.append(f"- 顔取得率: {face_n}/{metric_count} = {face_n/metric_count*100:.1f}%（JSONL保存frameのface=true率）")
        if not has_trace_jsonl:
            lines.append("  - 旧XIAO JSONLは連番フィールドがないため、上記はframe行の時刻集計であり、seq照合件数は未確認です。")

    audio_saved = sum(len(values) for t, values in inputs.audio_rows if inside(t, start_ms, end_ms))
    audio_rows_n = sum(1 for t, _ in inputs.audio_rows if inside(t, start_ms, end_ms))
    lines.append(f"- iPhone音声解析値保存: {audio_rows_n} audio行 / {audio_saved} RMSブロック" if inputs.audio_rows else "- iPhone音声解析値保存: 未確認（JSONLにaudio行なし）")
    audio_tx_window = [(key, ok) for key, t, ok in inputs.audio_tx
                       if inside(t, start_ms, end_ms) and (device is None or key.device_id == device)]
    audio_rx_window = [(key, t) for key, t, _ in inputs.audio_rx
                       if inside(t, start_ms, end_ms) and (device is None or key.device_id == device)]
    audio_fetch_window = [(key, t) for key, t, _ in inputs.phone_audio_fetch
                          if inside(t, start_ms, end_ms) and (device is None or key.device_id == device)]
    trial_exact = (integer(selected_trial.get("start_ms")) == start_ms and trial_end_ms is not None
                   and end_ms <= trial_end_ms <= end_ms + 1500) if selected_trial else False
    if audio_tx_window and common_epoch:
        audio_tx_ok = {key for key, ok in audio_tx_window if ok}
        audio_tx_fail = len(audio_tx_window) - len(audio_tx_ok)
        lines.append(f"- XIAO音声HTTP送信成功/失敗: {len(audio_tx_ok)}/{audio_tx_fail}件（audio-txのcaptured_ms）")
    elif trial_exact and trial_profile == "C" and trial_audio_counts and all(v is not None for v in trial_audio_counts):
        lines.append(f"- XIAO音声HTTP送信成功/失敗: {trial_audio_counts[0]}/{trial_audio_counts[1]}件（60秒trial end summary）")
    elif inputs.serial_status and xiao_up_start is not None:
        at_start = [x for x in inputs.serial_status if x[0] == xiao_up_start]
        at_end = [x for x in inputs.serial_status if x[0] == xiao_up_start + 60]
        if at_start and at_end:
            lines.append(f"- XIAO音声HTTP送信成功/失敗: {at_end[-1][2]-at_start[-1][2]}件 / 未確認（status up={xiao_up_start}..{xiao_up_start+60}秒の累計差）")
        else:
            lines.append("- XIAO音声HTTP送信成功/失敗: 未確認（status累計に指定60秒窓の両境界がない）")
    else:
        lines.append("- XIAO音声HTTP送信成功/失敗: 未確認（音声送信ログなし）")
    if audio_rx_window and common_epoch:
        lines.append(f"- Mac音声受信: {len({key for key, _ in audio_rx_window})}件（audio-rxのcaptured_ms）")
    elif inputs.mac_audio_status and mac_up_start is not None:
        at_start = [x for x in inputs.mac_audio_status if x[0] == mac_up_start]
        at_end = [x for x in inputs.mac_audio_status if x[0] == mac_up_start + 60]
        if at_start and at_end:
            lines.append(f"- Mac音声受信: {at_end[-1][1]-at_start[-1][1]}件（status up={mac_up_start}..{mac_up_start+60}秒の累計差）")
        else:
            lines.append("- Mac音声受信: 未確認（status累計に指定60秒窓の両境界がない）")
    else:
        lines.append("- Mac音声受信: 未確認（audio-rx/statusログなし）")
    lines.append(show_count("iPhone音声取得", len({key for key, _ in audio_fetch_window}) if audio_fetch_window and common_epoch else None,
                            "audio seq・captured_msで集計" if audio_fetch_window else "xiao-audio-fetchログなし"))
    if audio_tx_window and audio_rx_window and common_epoch:
        tx_audio_keys = {key for key, ok in audio_tx_window if ok}
        rx_audio_keys = {key for key, _ in audio_rx_window}
        lines.append(f"- XIAO送信→Mac受信の音声連番一致: {len(tx_audio_keys & rx_audio_keys)}件")
    else:
        lines.append("- XIAO送信→Mac受信の音声連番一致: 未確認（両端のaudio seqログが必要）")
    if trial_exact and trial_profile == "C" and trial_audio_counts and trial_audio_counts[2] is not None:
        lines.append(f"- XIAO音声drop: {trial_audio_counts[2]}件（trial開始から終了までの集計）")
    elif inputs.serial_status and xiao_up_start is not None:
        at_start = [x for x in inputs.serial_status if x[0] == xiao_up_start]
        at_end = [x for x in inputs.serial_status if x[0] == xiao_up_start + 60]
        lines.append(f"- XIAO音声drop: {at_end[-1][3]-at_start[-1][3]}件" if at_start and at_end
                     else "- XIAO音声drop: 未確認（statusの両境界なし）")
    else:
        lines.append("- XIAO音声drop: 未確認（60秒試行サマリーまたは一致するstatus境界なし）")
    lines += ["", "### 判読上の注意",
              "- 窓はXIAO/Macと同期したepochの半開区間[captured_ms, captured_ms+60秒)です。解析・保存が窓の終了後に完了しても、入力frameのcaptured_msが窓内ならその段階に含めます。終了後のログも取得してください。",
              "- camera_fb timestampはカメラドライバがframe bufferへ付けた時刻であり、センサー露光開始時刻ではありません。sensor_age_msは取得直後の処理時刻との差です。",
              "- Aの時刻同期前試行はxiao_uptime基準です。Mac/iPhone/JSONLとの時刻照合は行わず、epoch時刻の試行と混ぜません。",
              "- 新しいXIAO/iPhone/Macログにはdevice_id・seqがあります。旧ログに端末IDやcaptured_msがない場合、一意に照合できない段階は未確認です。iPhone wall clockのreceive/update時刻は窓の判定に使わず、入力frameのcaptured_msを優先します。",
              "- JSONL audio行は音量RMSブロックで、XIAO audio seqを含みません。送信→Mac受信→iPhone取得のseqは照合できますが、iPhoneのaudio行とのseq照合は未確認です。"]
    return "\n".join(lines)


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--xiao", type=Path, help="XIAO serial log")
    p.add_argument("--mac", type=Path, help="Mac receiver stdout log")
    p.add_argument("--iphone", type=Path, help="iPhone app console log")
    p.add_argument("--jsonl", type=Path, help="iPhone observation JSONL")
    p.add_argument("--start-ms", type=int, help="60-second window start, epoch milliseconds")
    p.add_argument("--device-id", help="XIAO X-Device-Id; required to join serial seq safely unless unique ID is present elsewhere")
    p.add_argument("--xiao-up-start", type=int, help="XIAO [status] uptime at the 60-second audio-count window start (both boundary snapshots required)")
    p.add_argument("--mac-up-start", type=int, help="Mac [status] uptime at the 60-second audio-count window start (both boundary snapshots required)")
    args = p.parse_args()
    inputs = load_inputs(args.xiao, args.mac, args.iphone, args.jsonl, args.device_id)
    print(report(inputs, args.start_ms, args.device_id, args.xiao_up_start, args.mac_up_start))


if __name__ == "__main__":
    main()
