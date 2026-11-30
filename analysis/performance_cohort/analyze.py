#!/usr/bin/env python3
"""Analyze Ability Cam R1/R2 transport trials using capture-time sequence cohorts.

This is a read-only report generator. It adapts the sequence/capture clock method
from the preserved R1 baseline analyzer and the serial/pipeline parsers used by
the R2 OFF analyzer. Standard library only.
"""

from __future__ import annotations

import argparse
import csv
import datetime as dt
import hashlib
import html
import json
import math
import re
import statistics
from collections import Counter, defaultdict
from pathlib import Path
from typing import Any


def parse_fields(line: str) -> dict[str, str]:
    return dict(re.findall(r"([A-Za-z0-9_]+)=([^\s|]+)", line))


def parse_time(value: str | None) -> dt.datetime | None:
    if not value:
        return None
    try:
        parsed = dt.datetime.fromisoformat(value.replace("Z", "+00:00"))
        if parsed.tzinfo is None:
            parsed = parsed.replace(tzinfo=dt.timezone.utc)
        return parsed.astimezone(dt.timezone.utc)
    except ValueError:
        return None


def percentile(values: list[float], p: float) -> float | None:
    if not values:
        return None
    xs = sorted(values)
    position = (len(xs) - 1) * p
    low = int(position)
    high = min(low + 1, len(xs) - 1)
    return round(xs[low] + (xs[high] - xs[low]) * (position - low), 3)


def distribution(values: list[float]) -> dict[str, Any]:
    return {
        "n": len(values),
        "p50": percentile(values, .50),
        "p95": percentile(values, .95),
        "p99": percentile(values, .99),
        "max": round(max(values), 3) if values else None,
    }


def ranks(values: list[float]) -> list[float]:
    ordered = sorted(enumerate(values), key=lambda item: item[1])
    result = [0.0] * len(values)
    i = 0
    while i < len(ordered):
        j = i + 1
        while j < len(ordered) and ordered[j][1] == ordered[i][1]:
            j += 1
        rank = (i + j - 1) / 2 + 1
        for k in range(i, j):
            result[ordered[k][0]] = rank
        i = j
    return result


def pearson(a: list[float], b: list[float]) -> float | None:
    if not a or len(a) != len(b):
        return None
    ma, mb = statistics.mean(a), statistics.mean(b)
    denominator = math.sqrt(sum((x-ma) ** 2 for x in a) * sum((y-mb) ** 2 for y in b))
    return round(sum((x-ma) * (y-mb) for x, y in zip(a, b)) / denominator, 3) if denominator else None


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for block in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def load_json(path: Path) -> Any:
    return json.loads(path.read_text())


def find_one(root: Path, patterns: tuple[str, ...], description: str, required: bool = True) -> Path | None:
    candidates: list[Path] = []
    for pattern in patterns:
        candidates.extend(sorted(root.rglob(pattern)))
    # Preserve preference order while removing duplicate paths.
    candidates = list(dict.fromkeys(candidates))
    if len(candidates) == 1:
        return candidates[0]
    if not candidates and not required:
        return None
    if not candidates:
        raise ValueError(f"Could not find {description} below {root}")
    # Prefer the canonical R1/R2 files where a backup also has pre/post logs.
    preferred = [p for p in candidates if p.name in {
        "xiao.serial.postflash.log", "xiao.serial.live.log", "observation.jsonl",
        "pipeline.jsonl", "conditions.json", "measurement-conditions.json",
    }]
    if len(preferred) == 1:
        return preferred[0]
    raise ValueError(f"Ambiguous {description} below {root}: " + ", ".join(str(p) for p in candidates))


def discover_inputs(root: Path) -> dict[str, Path | None]:
    serial = find_one(root, (
        "serial/xiao.serial.postflash.log", "xiao.serial.live.log", "xiao.serial.postflash.log",
        "xiao.serial*.log",
    ), "XIAO serial log")
    observation_candidates = list(root.rglob("observation.jsonl"))
    observation_candidates += [p for p in root.rglob("iphone/ability-cam-*.jsonl")
                               if not p.name.endswith(".pipeline.jsonl")]
    observation_candidates = list(dict.fromkeys(observation_candidates))
    if len(observation_candidates) != 1:
        raise ValueError(f"Expected one observation JSONL below {root}, found: {observation_candidates}")
    observation = observation_candidates[0]
    # A sidecar is commonly named '<record>.jsonl.pipeline.jsonl'.
    sidecar = Path(str(observation) + ".pipeline.jsonl") if observation else None
    if sidecar and sidecar.exists():
        pipeline = sidecar
    else:
        pipeline = find_one(root, ("pipeline.jsonl", "iphone/*.pipeline.jsonl"), "pipeline JSONL")
    conditions = find_one(root, ("conditions.json", "measurement-conditions.json"),
                          "conditions file", required=False)
    sessions = find_one(root, ("sessions.jsonl", "iphone/sessions.jsonl"),
                        "sessions JSONL", required=False)
    return {"serial": serial, "observation": observation, "pipeline": pipeline,
            "conditions": conditions, "sessions": sessions}


def get_window(conditions: dict[str, Any] | None, serial_path: Path,
               start_override: str | None, duration_override: float | None) -> tuple[dt.datetime, float, list[str]]:
    alerts: list[str] = []
    start = parse_time(start_override)
    duration = duration_override
    if conditions:
        window = conditions.get("measurement_window") or conditions.get("measurement_window_jst") or {}
        if start is None:
            start = (parse_time(window.get("start_utc"))
                     or parse_time(window.get("start_tcp_authenticated"))
                     or parse_time(window.get("start")))
        if duration is None:
            duration = (window.get("duration_s") or window.get("duration_seconds")
                        or (sum(window.get("halves_s", [])) if window.get("halves_s") else None)
                        or (sum(window.get("windows_s", [])) if window.get("windows_s") else None))
    if start is None:
        # Derive the requested start from the first authenticated stream event.
        for line in serial_path.read_text(errors="replace").splitlines():
            if "[stream-auth]" in line or "[stream] connected and authenticated" in line:
                start = parse_time(line.split()[0])
                if start:
                    alerts.append("Window start inferred from serial authentication event.")
                    break
    if start is None:
        raise ValueError("No measurement start in conditions, CLI, or serial authentication log")
    if duration is None:
        duration = 120
        alerts.append("Duration defaulted to 120 seconds; confirm this trial was a 120-second run.")
    duration = float(duration)
    if duration <= 0:
        raise ValueError("Duration must be positive")
    return start, duration, alerts


def load_serial(path: Path) -> dict[str, Any]:
    tx: list[dict[str, Any]] = []
    queue: list[dict[str, Any]] = []
    auth: list[dict[str, Any]] = []
    status: list[dict[str, Any]] = []
    stream_events: list[dict[str, Any]] = []
    for line in path.read_text(errors="replace").splitlines():
        match = re.match(r"([^ ]+) .*? \[([^]]+)\](.*)", line)
        if not match:
            continue
        timestamp, tag, rest = match.groups()
        when = parse_time(timestamp)
        fields = parse_fields(rest)
        if when is None:
            continue
        event = {"time": when, "tag": tag, "fields": fields, "line": line}
        if tag == "stream-tx":
            tx.append(event)
        elif tag == "frame-queue":
            queue.append(event)
        elif tag == "stream-auth":
            auth.append(event)
        elif tag == "stream-status":
            status.append(event)
        elif tag == "stream":
            stream_events.append(event)
    return {"tx": tx, "queue": queue, "auth": auth, "status": status,
            "stream_events": stream_events}


def pipeline_key(row: dict[str, Any]) -> tuple[Any, ...]:
    return (row.get("device_id"), str(row.get("seq")), row.get("session_id"),
            row.get("generation"), row.get("trial_id"))


def analyze_case(label: str, root: Path, start_override: str | None = None,
                 duration_override: float | None = None) -> dict[str, Any]:
    root = root.expanduser().resolve()
    paths = discover_inputs(root)
    conditions = load_json(paths["conditions"]) if paths["conditions"] else {}
    start, duration_s, alerts = get_window(conditions, paths["serial"], start_override, duration_override)
    end = start + dt.timedelta(seconds=duration_s)
    start_ms, end_ms = start.timestamp() * 1000, end.timestamp() * 1000
    serial = load_serial(paths["serial"])
    tx = serial["tx"]
    tx_event_window = [e for e in tx if start <= e["time"] < end]
    offset_samples = [int(e["fields"]["done_ms"]) - e["time"].timestamp() * 1000
                      for e in tx_event_window
                      if e["fields"].get("ok") == "1" and e["fields"].get("done_ms", "").isdigit()]
    if not offset_samples:
        raise ValueError(f"{label}: no successful timestamped TX rows in measurement window")
    device_to_host_offset_ms = statistics.median(offset_samples)
    offset_p10 = percentile([float(x) for x in offset_samples], .10)
    offset_p90 = percentile([float(x) for x in offset_samples], .90)

    def host_capture(fields: dict[str, str]) -> float | None:
        captured = fields.get("captured_ms", "")
        if not captured.isdigit() or int(captured) < 1_000_000_000_000:
            return None
        return int(captured) - device_to_host_offset_ms

    # Source serial events are assigned to the trial by capture time, not TX log time.
    capture_events: dict[int, dict[str, Any]] = {}
    unaligned_rows: list[dict[str, Any]] = []
    for event in tx + serial["queue"]:
        fields = event["fields"]
        seq_raw = fields.get("seq", "")
        if not seq_raw.isdigit():
            continue
        seq = int(seq_raw)
        capture_ms = host_capture(fields)
        if capture_ms is None:
            if start <= event["time"] < end:
                unaligned_rows.append({"seq": seq, "tag": event["tag"], "time": event["time"].isoformat(),
                                       "captured_ms": fields.get("captured_ms")})
            continue
        if not start_ms <= capture_ms < end_ms:
            continue
        tag = event["tag"]
        stage = fields.get("stage", "")
        if tag == "stream-tx":
            disposition = "tx_ok" if fields.get("ok") == "1" else "send_fail"
        elif stage == "replaced":
            disposition = "replaced"
        elif stage == "drop":
            disposition = "queue_drop"
        else:
            disposition = "other"
        record = capture_events.setdefault(seq, {"seq": seq, "capture_host_ms": round(capture_ms, 3),
                                                "dispositions": set(), "tx_rows": [], "serial_lines": []})
        record["dispositions"].add(disposition)
        record["serial_lines"].append(event["line"])
        if tag == "stream-tx":
            record["tx_rows"].append(fields)
            record.setdefault("tx_times", []).append(event["time"].timestamp() * 1000)

    tx_ok_seq = {s for s, e in capture_events.items() if "tx_ok" in e["dispositions"]}
    send_fail_seq = {s for s, e in capture_events.items() if "send_fail" in e["dispositions"]}
    replaced_seq = {s for s, e in capture_events.items() if "replaced" in e["dispositions"]}
    queue_drop_seq = {s for s, e in capture_events.items() if "queue_drop" in e["dispositions"]}
    seqs = sorted(capture_events)
    sequence_gaps = sorted(set(range(seqs[0], seqs[-1] + 1)) - set(seqs)) if seqs else []
    conflicting_dispositions = {str(s): sorted(capture_events[s]["dispositions"])
                                for s in seqs if len(capture_events[s]["dispositions"]) > 1}

    # R2 OFF analyzer used the serial TX wall-time window and a seq-derived
    # phone monotonic offset. Preserve that historical event-window view.
    event_tx_ok = {int(e["fields"]["seq"]) for e in tx_event_window
                   if e["fields"].get("ok") == "1" and e["fields"].get("seq", "").isdigit()}
    event_replaced = {int(e["fields"]["seq"]) for e in serial["queue"]
                      if start <= e["time"] < end and e["fields"].get("stage") == "replaced"
                      and e["fields"].get("seq", "").isdigit()}

    pipeline_rows = [json.loads(line) for line in paths["pipeline"].read_text().splitlines()]
    received_rows = [r for r in pipeline_rows if r.get("stage") == "received"
                     and r.get("captured_ms") is not None
                     and start_ms <= int(r["captured_ms"]) - device_to_host_offset_ms < end_ms]
    cohort_keys = {pipeline_key(r) for r in received_rows}
    cohort = [r for r in pipeline_rows if pipeline_key(r) in cohort_keys]
    by_stage: dict[str, dict[tuple[Any, ...], dict[str, Any]]] = defaultdict(dict)
    for row in cohort:
        by_stage[row.get("stage", "unknown")][pipeline_key(row)] = row
    stage_counts = {name: len(rows) for name, rows in by_stage.items()}
    received_seq = {int(r["seq"]) for r in received_rows if str(r.get("seq", "")).isdigit()}
    missing_stage_sequences = {}
    for stage in ("decode_done", "analysis_start", "features_done", "write_done"):
        present = {int(row["seq"]) for row in by_stage.get(stage, {}).values()
                   if str(row.get("seq", "")).isdigit()}
        missing_stage_sequences[stage] = sorted(received_seq - present)
        if missing_stage_sequences[stage]:
            alerts.append(f"{stage} missing for {len(missing_stage_sequences[stage])} received sequence(s).")

    # Reproduce the preserved event-time report separately: match TX event wall
    # timestamps to phone monotonic receive timestamps by sequence, then clip the
    # phone cohort with the resulting median offset.
    rx_all = [r for r in pipeline_rows if r.get("stage") == "received" and r.get("seq") is not None
              and r.get("mono_ns") is not None]
    rx_mono_by_seq = {int(r["seq"]): int(r["mono_ns"]) / 1e6 for r in rx_all}
    phone_clock_offsets = [rx_mono_by_seq[int(e["fields"]["seq"])] - e["time"].timestamp() * 1000
                           for e in tx_event_window
                           if e["fields"].get("seq", "").isdigit()
                           and int(e["fields"]["seq"]) in rx_mono_by_seq]
    phone_clock_offset = statistics.median(phone_clock_offsets) if phone_clock_offsets else None
    event_rx_rows = ([r for r in rx_all
                      if start_ms + phone_clock_offset <= int(r["mono_ns"]) / 1e6 < end_ms + phone_clock_offset]
                     if phone_clock_offset is not None else [])
    event_cohort_keys = {pipeline_key(r) for r in event_rx_rows}
    event_pipeline_cohort = [r for r in pipeline_rows if pipeline_key(r) in event_cohort_keys]
    event_pipeline_stages = Counter(r.get("stage", "unknown") for r in event_pipeline_cohort)
    stage_rates = {
        "capture": len(seqs) / duration_s,
        "send": len(tx_ok_seq) / duration_s,
        "receive": len(received_rows) / duration_s,
        "decode": len(by_stage.get("decode_done", {})) / duration_s,
        "analysis": len(by_stage.get("features_done", {})) / duration_s,
        "record": len(by_stage.get("write_done", {})) / duration_s,
        "valid_features": len(by_stage.get("features_valid", {})) / duration_s,
    }

    def stage_latency(a: str, b: str) -> list[float]:
        left, right = by_stage.get(a, {}), by_stage.get(b, {})
        values = []
        for frame_key in left.keys() & right.keys():
            one, two = left[frame_key], right[frame_key]
            if one.get("mono_ns") is None or two.get("mono_ns") is None:
                continue
            values.append((int(two["mono_ns"]) - int(one["mono_ns"])) / 1e6)
        return values

    tx_rows = [fields for s in tx_ok_seq for fields in capture_events[s]["tx_rows"]
               if fields.get("ok") == "1"]
    write_ms = [float(f["write_ms"]) for f in tx_rows if f.get("write_ms", "").replace(".", "", 1).isdigit()]
    jpeg = [float(f["bytes"]) for f in tx_rows if f.get("bytes", "").isdigit()]
    rssi = [float(f["rssi_dbm"]) for f in tx_rows if f.get("rssi_dbm", "").lstrip("-").isdigit()]
    capture_us = [float(f["capture_us"]) for f in tx_rows if f.get("capture_us", "").isdigit()]
    capture_intervals = [capture_events[b]["capture_host_ms"] - capture_events[a]["capture_host_ms"]
                         for a, b in zip(seqs, seqs[1:])]
    tx_in_seq_order = sorted(tx_ok_seq)
    send_sequence_gaps = [b - a - 1 for a, b in zip(tx_in_seq_order, tx_in_seq_order[1:])]
    send_completion_times = sorted(t for seq in tx_ok_seq
                                   for t in capture_events[seq].get("tx_times", []))
    send_intervals = [b-a for a, b in zip(send_completion_times, send_completion_times[1:])]

    # Auth, synchronization, reconnect, and boundary checks.
    auth_in_window = [e for e in serial["auth"] if start <= e["time"] < end]
    auth_nearest = min(serial["auth"], key=lambda e: abs((e["time"] - start).total_seconds()), default=None)
    auth_fields = auth_nearest["fields"] if auth_nearest else {}
    auth_delta_ms = ((auth_nearest["time"] - start).total_seconds() * 1000) if auth_nearest else None
    sync_uncertainty = int(auth_fields["sync_uncertainty_ms"]) if auth_fields.get("sync_uncertainty_ms", "").isdigit() else None
    reconnect_delta = None
    in_window_status = [e for e in serial["status"] if start <= e["time"] < end
                        and e["fields"].get("reconnects", "").isdigit()]
    if len(in_window_status) >= 2:
        reconnect_delta = int(in_window_status[-1]["fields"]["reconnects"]) - int(in_window_status[0]["fields"]["reconnects"])
    status_deltas: dict[str, int] = {}
    if len(in_window_status) >= 2:
        for name in ("captured", "capture_fail", "sent", "send_fail", "replaced", "queue_drop", "reconnects"):
            first, last = in_window_status[0]["fields"].get(name), in_window_status[-1]["fields"].get(name)
            if first and last and first.lstrip("-").isdigit() and last.lstrip("-").isdigit():
                status_deltas[name] = int(last) - int(first)
    reconnect_events = [e for e in serial["stream_events"] if start <= e["time"] < end
                        and ("disconnect" in e["line"].lower() or "reconnect" in e["line"].lower())]
    boundary_distance_ms = min((min(abs(e["capture_host_ms"] - start_ms), abs(e["capture_host_ms"] - end_ms))
                                for e in capture_events.values()), default=None)
    boundary_candidates: dict[int, dict[str, float]] = defaultdict(dict)
    if sync_uncertainty is not None:
        for event in tx + serial["queue"]:
            seq_raw = event["fields"].get("seq", "")
            host_ms = host_capture(event["fields"])
            if not seq_raw.isdigit() or host_ms is None:
                continue
            seq = int(seq_raw)
            if abs(host_ms - start_ms) <= sync_uncertainty:
                boundary_candidates[seq]["start_distance_ms"] = round(host_ms - start_ms, 3)
            if abs(host_ms - end_ms) <= sync_uncertainty:
                boundary_candidates[seq]["end_distance_ms"] = round(host_ms - end_ms, 3)
    if not auth_in_window:
        alerts.append("No stream authentication event inside the requested measurement window.")
    if auth_delta_ms is not None and abs(auth_delta_ms) > 1000:
        alerts.append(f"Nearest auth event is {auth_delta_ms:.1f} ms from the requested start.")
    if sync_uncertainty is None:
        alerts.append("Authentication sync uncertainty was not present in the serial log.")
    elif boundary_candidates:
        alerts.append(f"{len(boundary_candidates)} sequence(s) lie within clock-sync uncertainty of a window edge: {sorted(boundary_candidates)}.")
    if auth_fields.get("drift_unbounded") == "1":
        alerts.append("Authentication reports drift_unbounded=1; do not assume long-run clock drift is bounded.")
    if offset_p10 is not None and offset_p90 is not None and offset_p90 - offset_p10 > 25:
        alerts.append("Device-to-host clock offset P10-P90 spread exceeds 25 ms.")
    if reconnect_delta not in (None, 0):
        alerts.append(f"Reconnect counter changed by {reconnect_delta} inside the window.")
    if status_deltas.get("capture_fail", 0) > 0:
        alerts.append(f"Status counter reports {status_deltas['capture_fail']} camera capture failure(s).")
    if status_deltas.get("send_fail", 0) > 0:
        alerts.append(f"Status counter reports {status_deltas['send_fail']} send failure(s).")
    if status_deltas.get("queue_drop", 0) > 0:
        alerts.append(f"Status counter reports {status_deltas['queue_drop']} queue drop(s).")
    if reconnect_events:
        alerts.append("Connect/disconnect stream event(s) occurred inside the measurement window.")
    if sequence_gaps:
        alerts.append(f"Captured sequence has {len(sequence_gaps)} hole(s): {sequence_gaps[:20]}.")
    if conflicting_dispositions:
        alerts.append(f"{len(conflicting_dispositions)} sequence(s) have conflicting serial dispositions.")
    missing_rx = sorted(tx_ok_seq - received_seq)
    rx_without_tx = sorted(received_seq - tx_ok_seq)
    if missing_rx:
        alerts.append(f"TX success absent from iPhone receive cohort for {len(missing_rx)} sequence(s).")
    if rx_without_tx:
        alerts.append(f"iPhone receive cohort has {len(rx_without_tx)} sequence(s) absent from TX successes.")
    unaligned_in_window = [x for x in unaligned_rows if x["tag"] == "stream-tx"]
    if unaligned_in_window:
        alerts.append(f"{len(unaligned_in_window)} in-window serial frame(s) have uptime/unmapped capture timestamps.")

    # Match observation frame rows to XIAO sidecars by their captured timestamp.
    observation_rows = [json.loads(line) for line in paths["observation"].read_text().splitlines()]
    sidecars = [r for r in observation_rows if r.get("type") == "xiao_stream"]
    observation_frames = [r for r in observation_rows if r.get("type") == "frame"
                          and str(r.get("t_ms", "")).isdigit()]
    remaining_frames = list(observation_frames)
    xiao_record_seqs: set[int] = set()
    for row in sidecars:
        seq = row.get("seq")
        captured = row.get("captured_ms")
        if seq is None or captured is None:
            continue
        match = next((frame for frame in remaining_frames
                      if abs(int(frame["t_ms"]) - int(captured)) <= 2), None)
        if match is not None:
            remaining_frames.remove(match)
            if start_ms <= int(captured) - device_to_host_offset_ms < end_ms:
                xiao_record_seqs.add(int(seq))
    record_row_missing = sorted((tx_ok_seq & received_seq) - xiao_record_seqs)
    record_row_extra = sorted(xiao_record_seqs - (tx_ok_seq & received_seq))
    if record_row_missing or record_row_extra:
        alerts.append("Observation frame rows do not match the received XIAO sequence cohort one-to-one.")

    session_started_ms = None
    if paths["sessions"]:
        try:
            sessions = [json.loads(line) for line in paths["sessions"].read_text().splitlines() if line.strip()]
            record_file = observation_rows[0].get("record_file") if observation_rows else None
            matching = [s for s in sessions if s.get("file") == record_file]
            if matching:
                session_started_ms = matching[-1].get("started_ms")
        except (json.JSONDecodeError, OSError):
            alerts.append("Could not parse sessions JSONL to inspect the recording-session boundary.")

    timing = conditions.get("timing", {})
    measurement_conditions = conditions.get("measurement_window_jst", {})
    session_start_text = (measurement_conditions.get("observation_session_started")
                          or timing.get("recording_session_started_jst"))
    session_end_text = timing.get("recording_session_ended_jst")
    session_start = parse_time(session_start_text)
    session_end = parse_time(session_end_text)
    session_start_delta_ms = ((session_start - start).total_seconds() * 1000) if session_start else None
    session_end_delta_ms = ((session_end - end).total_seconds() * 1000) if session_end else None
    if session_start_delta_ms is not None and session_start_delta_ms > 0:
        alerts.append(f"Observation recording session starts {session_start_delta_ms:.1f} ms after the measurement window start.")
    if session_end_delta_ms is not None and session_end_delta_ms < 0:
        alerts.append(f"Observation recording session ends {-session_end_delta_ms:.1f} ms before the measurement window end.")

    fps = {name: round(value, 4) for name, value in stage_rates.items()}
    latency_values = {
        "send_write": write_ms,
        "capture_interval": capture_intervals,
        "receive_to_decode_start": stage_latency("received", "decode_start"),
        "decode": stage_latency("decode_start", "decode_done"),
        "decode_to_analysis": stage_latency("decode_done", "analysis_start"),
        "analysis": stage_latency("analysis_start", "features_done"),
        "analysis_to_write_start": stage_latency("features_done", "write_start"),
        "write": stage_latency("write_start", "write_done"),
        "receive_to_record": stage_latency("received", "write_done"),
    }

    sequence_rows = []
    all_seq = list(range(seqs[0], seqs[-1] + 1)) if seqs else []
    for seq in all_seq:
        event = capture_events.get(seq)
        disposition = "+".join(sorted(event["dispositions"])) if event else "missing_sequence"
        sequence_rows.append({
            "seq": seq,
            "capture_host_ms": event["capture_host_ms"] if event else "",
            "serial_disposition": disposition,
            "received": int(seq in received_seq),
            "decoded": int(any(int(r.get("seq", -1)) == seq for r in by_stage.get("decode_done", {}).values())),
            "analysis_done": int(any(int(r.get("seq", -1)) == seq for r in by_stage.get("features_done", {}).values())),
            "write_done": int(any(int(r.get("seq", -1)) == seq for r in by_stage.get("write_done", {}).values())),
            "features_valid": int(any(int(r.get("seq", -1)) == seq for r in by_stage.get("features_valid", {}).values())),
        })

    artifact_hashes = {str(p.relative_to(root)): sha256(p) for p in paths.values() if p and p.is_file()}
    summary = {
        "label": label,
        "backup_path": str(root),
        "input_paths": {k: str(v) if v else None for k, v in paths.items()},
        "input_sha256": artifact_hashes,
        "window": {"start_utc": start.isoformat(), "end_utc": end.isoformat(),
                   "duration_s": duration_s, "basis": "capture_time_corrected_then_sequence_join"},
        "conditions": conditions,
        "clock": {"device_to_host_offset_ms_median": round(device_to_host_offset_ms, 3),
                  "offset_ms_p10": offset_p10, "offset_ms_p90": offset_p90,
                  "phone_monotonic_offset_ms_median": round(phone_clock_offset, 3) if phone_clock_offset is not None else None,
                  "phone_offset_ms_p10": percentile([float(x) for x in phone_clock_offsets], .10),
                  "phone_offset_ms_p90": percentile([float(x) for x in phone_clock_offsets], .90),
                  "auth_event_count_in_window": len(auth_in_window),
                  "auth_nearest_delta_ms": round(auth_delta_ms, 3) if auth_delta_ms is not None else None,
                  "sync_rtt_ms": int(auth_fields["sync_rtt_ms"]) if auth_fields.get("sync_rtt_ms", "").isdigit() else None,
                  "sync_uncertainty_ms": sync_uncertainty,
                  "drift_unbounded": auth_fields.get("drift_unbounded"),
                  "nearest_capture_to_window_edge_ms": round(boundary_distance_ms, 3) if boundary_distance_ms is not None else None,
                  "boundary_sensitive_sequences": {str(seq): distances for seq, distances in sorted(boundary_candidates.items())},
                  "unaligned_in_window": unaligned_rows},
        "reconnect": {"status_samples": len(in_window_status), "counter_delta": reconnect_delta,
                      "coarse_status_counter_deltas": status_deltas,
                      "stream_events": [e["line"] for e in reconnect_events]},
        "capture_cohort": {"captured_sequence_count": len(seqs), "fps": fps["capture"],
                           "sequence_range": [seqs[0], seqs[-1]] if seqs else None,
                           "sequence_gaps": sequence_gaps,
                           "tx_success": len(tx_ok_seq), "send_fail": len(send_fail_seq),
                           "received": len(received_rows), "pipeline_stages": stage_counts,
                           "queue_replaced": len(replaced_seq),
                           "replacement_fraction": round(len(replaced_seq) / len(seqs), 5) if seqs else None,
                           "queue_drop": len(queue_drop_seq),
                           "max_replacements_between_successful_sends": max(send_sequence_gaps, default=0),
                           "conflicting_dispositions": conflicting_dispositions,
                           "tx_without_receive": missing_rx, "receive_without_tx": rx_without_tx,
                           "missing_pipeline_sequences_by_stage": missing_stage_sequences,
                           "xiao_observation_frame_rows": len(xiao_record_seqs),
                           "record_row_missing_sequences": record_row_missing,
                           "record_row_extra_sequences": record_row_extra,
                           "unpaired_observation_frame_rows_total": len(remaining_frames)},
        "fps": fps,
        "send_interval_ms": distribution(send_intervals),
        "rssi_dbm": distribution(rssi),
        "jpeg_bytes": distribution(jpeg),
        "capture_us": distribution(capture_us),
        "latency_ms": {name: distribution(values) for name, values in latency_values.items()},
        "associations": {"write_vs_jpeg_pearson": pearson(write_ms, jpeg),
                          "write_vs_jpeg_spearman": pearson(ranks(write_ms), ranks(jpeg)) if write_ms else None,
                          "write_vs_rssi_pearson": pearson(write_ms, rssi),
                          "write_vs_capture_us_pearson": pearson(write_ms, capture_us)},
        "event_time_comparison": {"tx_success": len(event_tx_ok), "queue_replaced": len(event_replaced),
                                  "pipeline_stages": dict(event_pipeline_stages),
                                  "received": len(event_rx_rows),
                                  "analysis_complete": event_pipeline_stages.get("features_done", 0),
                                  "write_done": event_pipeline_stages.get("write_done", 0),
                                  "valid_features": event_pipeline_stages.get("features_valid", 0),
                                  "tx_sequences_different_from_capture_cohort": sorted(event_tx_ok ^ tx_ok_seq),
                                  "replace_sequences_different_from_capture_cohort": sorted(event_replaced ^ replaced_seq)},
        "session_started_ms": session_started_ms,
        "recording_session_boundary": {"start_source": session_start_text,
                                       "end_source": session_end_text,
                                       "start_delta_ms_vs_measurement": round(session_start_delta_ms, 3) if session_start_delta_ms is not None else None,
                                       "end_delta_ms_vs_measurement_end": round(session_end_delta_ms, 3) if session_end_delta_ms is not None else None},
        "alerts": alerts,
        "sequence_rows": sequence_rows,
    }
    return summary


def camera_settings(conditions: dict[str, Any]) -> dict[str, Any] | None:
    xiao = conditions.get("xiao", {})
    camera = (xiao.get("last_confirmed_camera") or xiao.get("camera") or xiao.get("configured_camera")
              or conditions.get("firmware", {}).get("configured_camera"))
    if isinstance(camera, dict):
        return {
            "resolution": camera.get("resolution"),
            "jpeg_quality": camera.get("jpeg_quality"),
            "xclk_hz": camera.get("xclk_hz"),
            "frame_buffers": camera.get("frame_buffers", camera.get("frame_buffer_count")),
            "fps": camera.get("normal_fps", camera.get("target_fps")),
            "audio": camera.get("audio"),
        }
    if isinstance(camera, str):
        text = camera.lower().replace(" ", "")
        q = re.search(r"q(?:uality)?(\d+)", text)
        xclk = re.search(r"xclk(\d+)mhz", text)
        buffers = re.search(r"fb(\d+)", text)
        fps = re.search(r"(?:target)?(\d+)fps", text)
        return {"resolution": "VGA 640x480" if "vga640x480" in text else None,
                "jpeg_quality": int(q.group(1)) if q else None,
                "xclk_hz": int(xclk.group(1)) * 1_000_000 if xclk else None,
                "frame_buffers": int(buffers.group(1)) if buffers else None,
                "fps": int(fps.group(1)) if fps else None,
                "audio": False if "audiooff" in text else None}
    return None


def compatibility(a: dict[str, Any], b: dict[str, Any]) -> dict[str, Any]:
    ca, cb = a["conditions"], b["conditions"]
    ios_a, ios_b = ca.get("ios", {}), cb.get("ios", {})
    camera_a, camera_b = camera_settings(ca), camera_settings(cb)
    duration_equal = a["window"]["duration_s"] == b["window"]["duration_s"]
    app_equal = ios_a.get("build_id") == ios_b.get("build_id") and bool(ios_a.get("build_id"))
    camera_equal = camera_a == camera_b and camera_a is not None
    rssi_a = a["rssi_dbm"].get("p50")
    rssi_b = b["rssi_dbm"].get("p50")
    rssi_delta = abs(rssi_a - rssi_b) if rssi_a is not None and rssi_b is not None else None
    issues = []
    if not duration_equal:
        issues.append("measurement durations differ")
    if not app_equal:
        issues.append("iOS build differs or is unconfirmed")
    if not camera_equal:
        issues.append("camera settings differ or are unconfirmed")
    if rssi_delta is None or rssi_delta > 3:
        issues.append("RSSI differs by more than 3 dB or is unconfirmed")
    if not (bool(ca.get("environment", {}).get("subject_distance")) and bool(cb.get("environment", {}).get("subject_distance"))):
        issues.append("subject distance not recorded in both runs")
    if not (bool(ca.get("environment", {}).get("lighting")) and bool(cb.get("environment", {}).get("lighting"))):
        issues.append("lighting not recorded in both runs")
    return {
        "duration_equal": duration_equal,
        "ios_build_equal": app_equal,
        "camera_settings_equal": camera_equal,
        "camera_a": camera_a,
        "camera_b": camera_b,
        "subject_distance_recorded_both": bool(ca.get("environment", {}).get("subject_distance")) and bool(cb.get("environment", {}).get("subject_distance")),
        "lighting_recorded_both": bool(ca.get("environment", {}).get("lighting")) and bool(cb.get("environment", {}).get("lighting")),
        "rssi_p50_dbm": {a["label"]: rssi_a, b["label"]: rssi_b},
        "rssi_delta_db": rssi_delta,
        "issues": issues,
        "same_condition_confidence": "recorded settings and environment match" if not issues else "not fully controlled: " + "; ".join(issues),
    }


def write_timeline_svg(case: dict[str, Any], path: Path) -> None:
    rows = case["sequence_rows"]
    width, left, row_h, top = 1200, 132, 22, 24
    n = max(1, len(rows))
    cell = width / n
    labels = ["serial: tx/replaced/drop", "iPhone receive", "decode", "analysis", "write_done", "valid features"]
    colors = {"tx_ok": "#25864a", "send_fail": "#c23b3b", "replaced": "#e79b24",
              "queue_drop": "#a51d31", "missing_sequence": "#333333"}
    svg = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{left+width+8}" height="{top+row_h*len(labels)+42}" viewBox="0 0 {left+width+8} {top+row_h*len(labels)+42}">',
           '<rect width="100%" height="100%" fill="white"/>',
           '<style>text{font:12px sans-serif}.axis{fill:#555}</style>']
    for index, label in enumerate(labels):
        y = top + index * row_h
        svg.append(f'<text x="4" y="{y+15}">{html.escape(label)}</text>')
        for pos, row in enumerate(rows):
            if index == 0:
                disposition = row["serial_disposition"]
                state = next((d for d in colors if d in disposition.split("+")), "")
                color = colors.get(state, "#eee")
            else:
                field = [None, "received", "decoded", "analysis_done", "write_done", "features_valid"][index]
                color = "#2878b5" if row[field] else "#f0f0f0"
            svg.append(f'<rect x="{left+pos*cell:.2f}" y="{y}" width="{max(cell, .7):.2f}" height="17" fill="{color}"/>')
    legend_y = top + row_h * len(labels) + 20
    svg.append(f'<text class="axis" x="{left}" y="{legend_y}">seq {rows[0]["seq"] if rows else "?"} → {rows[-1]["seq"] if rows else "?"}</text>')
    legend = [("#25864a", "TX success"), ("#e79b24", "replaced"), ("#a51d31", "queue drop"),
              ("#2878b5", "stage present"), ("#f0f0f0", "stage absent")]
    x = left + 180
    for color, label in legend:
        svg.append(f'<rect x="{x}" y="{legend_y-11}" width="10" height="10" fill="{color}"/>')
        svg.append(f'<text class="axis" x="{x+14}" y="{legend_y-2}">{html.escape(label)}</text>')
        x += 124
    svg.append('</svg>')
    path.write_text("\n".join(svg) + "\n")


def format_value(value: Any) -> str:
    return "—" if value is None else str(value)


def build_report(cases: list[dict[str, Any]]) -> tuple[dict[str, Any], str]:
    by_label = {case["label"].lower(): case for case in cases}
    pairs: list[tuple[dict[str, Any], dict[str, Any]]] = []
    if "r2_off" in by_label and "r2_on" in by_label:
        pairs.append((by_label["r2_off"], by_label["r2_on"]))
    if "r1" in by_label and "r2_off" in by_label:
        pairs.append((by_label["r1"], by_label["r2_off"]))
    if not pairs and len(cases) >= 2:
        pairs = list(zip(cases, cases[1:]))
    comparisons = []
    for before, after in pairs:
        condition_check = compatibility(before, after)
        rows = {}
        for metric in ("capture", "send", "receive", "decode", "analysis", "record", "valid_features"):
            old, new = before["fps"].get(metric), after["fps"].get(metric)
            rows[metric] = {"before": old, "after": new,
                            "change_percent": round((new-old)*100/old, 2) if old else None}
        latency = {}
        for metric in before["latency_ms"]:
            latency[metric] = {}
            for q in ("p50", "p95", "p99"):
                old = before["latency_ms"][metric].get(q)
                new = after["latency_ms"][metric].get(q)
                latency[metric][q] = {"before": old, "after": new,
                                      "change_percent": round((new-old)*100/old, 2) if old else None}
        comparisons.append({"before": before["label"], "after": after["label"],
                            "conditions": condition_check, "fps": rows, "latency_ms": latency})
    result = {"method": "capture_time_corrected_then_sequence_join", "cases": cases, "comparisons": comparisons}
    md = ["# Ability Cam performance comparison", "",
          "Official counts use capture-time-corrected sequence cohorts. Legacy event-time counts are retained per case for audit.", "",
          "## Stage FPS", "",
          "| Case | Captured | Sent | Received | Decoded | Analysis complete | write_done | Valid features |", "|---|---:|---:|---:|---:|---:|---:|---:|"]
    for case in cases:
        fps = case["fps"]
        md.append("| {} | {} | {} | {} | {} | {} | {} | {} |".format(
            case["label"], *(format_value(fps.get(k)) for k in ("capture", "send", "receive", "decode", "analysis", "record", "valid_features"))))
    md += ["", "## Stage latency percentiles (ms)", "",
           "| Case | Stage | N | P50 | P95 | P99 | Max |", "|---|---|---:|---:|---:|---:|---:|"]
    for case in cases:
        for stage, stats in case["latency_ms"].items():
            md.append(f'| {case["label"]} | {stage} | {stats["n"]} | {format_value(stats["p50"])} | {format_value(stats["p95"])} | {format_value(stats["p99"])} | {format_value(stats["max"])} |')
    md += ["", "## A/B deltas", ""]
    if not comparisons:
        md.append("Add at least two `--case label=backup-path` inputs to generate an A/B comparison.")
    for comparison in comparisons:
        md.append(f'### {comparison["before"]} → {comparison["after"]}')
        md.append("")
        md.append("Recorded condition review: " + comparison["conditions"]["same_condition_confidence"] + ".")
        md.append("")
        md.append("| Metric | Before | After | Change |")
        md.append("|---|---:|---:|---:|")
        for metric, row in comparison["fps"].items():
            md.append(f'| {metric} FPS | {format_value(row["before"])} | {format_value(row["after"])} | {format_value(row["change_percent"])}% |')
        for stage, qs in comparison["latency_ms"].items():
            for q, row in qs.items():
                md.append(f'| {stage} {q} | {format_value(row["before"])} | {format_value(row["after"])} | {format_value(row["change_percent"])}% |')
        md.append("")
    md += ["## Sequence and run integrity", ""]
    for case in cases:
        c = case["capture_cohort"]
        legacy = case["event_time_comparison"]
        md.append(f'- **{case["label"]}:** official cohort: {c["captured_sequence_count"]} captures, {c["tx_success"]} TX successes, {c["queue_replaced"]} replacements, {c["queue_drop"]} queue drops; sequence range {c["sequence_range"]}; holes {len(c["sequence_gaps"])}; reconnect delta {case["reconnect"]["counter_delta"]}.')
        md.append(f'  Legacy event-time view retained: TX {legacy["tx_success"]}, replacements {legacy["queue_replaced"]}, received {legacy["received"]}, analysis complete {legacy["analysis_complete"]}, write_done {legacy["write_done"]}, valid features {legacy["valid_features"]}.')
        missing = c["missing_pipeline_sequences_by_stage"]
        md.append(f'  Missing stages by sequence: ' + ("; ".join(f"{stage}={seqs[:10]}" for stage, seqs in missing.items() if seqs) or "none"))
        md.append(f'  Clock offset median {case["clock"]["device_to_host_offset_ms_median"]} ms; auth uncertainty {case["clock"]["sync_uncertainty_ms"]} ms; alerts: {"; ".join(case["alerts"]) or "none"}.')
        md.append(f'  Timeline: `sequence-{case["label"]}.svg`; per-sequence CSV: `sequence-{case["label"]}.csv`.')
    md += ["", "## Interpretation limits", "",
           "Non-identical RSSI, scene, lighting, thermal state, or distance can confound attribution. A/B deltas are descriptive and do not establish causality. Check each case's alerts and conditions before drawing a firmware conclusion.", ""]
    return result, "\n".join(md)


def write_case_csv(case: dict[str, Any], path: Path) -> None:
    fields = ["seq", "capture_host_ms", "serial_disposition", "received", "decoded",
              "analysis_done", "write_done", "features_valid"]
    with path.open("w", newline="") as target:
        writer = csv.DictWriter(target, fieldnames=fields)
        writer.writeheader()
        writer.writerows(case["sequence_rows"])


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--case", action="append", required=True, metavar="LABEL=BACKUP_DIR",
                        help="Input backup. Repeat for r1, r2_off, and later r2_on.")
    parser.add_argument("--out-dir", type=Path, required=True, help="Directory for JSON, Markdown, CSV, and SVG reports")
    parser.add_argument("--start-utc", help="Override start time if a backup lacks a trustworthy conditions field")
    parser.add_argument("--duration-s", type=float, help="Override trial duration; defaults to conditions or 120s")
    args = parser.parse_args()
    cases = []
    for item in args.case:
        if "=" not in item:
            parser.error(f"Invalid --case {item!r}; use LABEL=BACKUP_DIR")
        label, path = item.split("=", 1)
        cases.append(analyze_case(label, Path(path), args.start_utc, args.duration_s))
    output = args.out_dir.expanduser().resolve()
    output.mkdir(parents=True, exist_ok=True)
    for case in cases:
        safe = re.sub(r"[^A-Za-z0-9_.-]+", "_", case["label"])
        write_case_csv(case, output / f"sequence-{safe}.csv")
        write_timeline_svg(case, output / f"sequence-{safe}.svg")
    result, markdown = build_report(cases)
    (output / "report.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    (output / "report.md").write_text(markdown)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
