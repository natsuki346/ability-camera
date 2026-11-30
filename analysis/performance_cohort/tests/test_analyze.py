import datetime as dt
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import analyze  # noqa: E402


class CohortAnalysisTests(unittest.TestCase):
    def make_backup(self, root: Path, *, gap=False, reconnect_delta=0,
                    sync_uncertainty=4, capture_offsets=(1000, 2500)):
        start = dt.datetime.fromisoformat("2026-11-25T20:00:00+00:00")
        start_ms = int(start.timestamp() * 1000)
        (root / "serial").mkdir(parents=True)
        (root / "iphone").mkdir()
        (root / "conditions.json").write_text(json.dumps({
            "measurement_window": {"start_utc": start.isoformat(), "duration_s": 120},
            "xiao": {"configured_camera": "VGA 640x480, JPEG q12, XCLK 20MHz, FB 3, target 20 FPS, audio OFF"},
            "ios": {"build_id": "test-ios"},
            "environment": {"subject_distance": "fixed", "lighting": "fixed"},
        }))

        def stamp(offset_ms):
            return (start + dt.timedelta(milliseconds=offset_ms)).isoformat(timespec="milliseconds").replace("+00:00", "+00:00")

        auth = f"{stamp(0)} mono_ns=1 [stream-auth] device=d sync_rtt_ms=8 sync_uncertainty_ms={sync_uncertainty} drift_unbounded=0"
        serial = [auth]
        serial.append(f"{stamp(10000)} mono_ns=2 [stream-status] reconnects=5")
        serial.append(f"{stamp(110000)} mono_ns=3 [stream-status] reconnects={5 + reconnect_delta}")
        # Device epoch is 1,000 ms ahead of the serial host wall clock.
        sent = [(10, capture_offsets[0], 1000), (13, capture_offsets[1], 3000)]
        for count, (seq, capture_delta, tx_delta) in enumerate(sent, start=1):
            host_tx_ms = start_ms + tx_delta
            serial.append(
                f"{stamp(tx_delta)} mono_ns=4 [stream-tx] kind=frame device_id=d seq={seq} "
                f"captured_ms={start_ms + capture_delta + 1000} done_ms={host_tx_ms + 1000} "
                f"bytes=10000 capture_us=5000 write_ms=10 ok=1 counter={count} replacements=0 rssi_dbm=-40"
            )
        serial.append(f"{stamp(1500)} mono_ns=5 [frame-queue] stage=replaced device=d seq=11 captured_ms={start_ms + 1500 + 1000}")
        if not gap:
            serial.append(f"{stamp(2000)} mono_ns=6 [frame-queue] stage=drop device=d seq=12 captured_ms={start_ms + 2000 + 1000} reason=disconnect")
        (root / "serial" / "xiao.serial.postflash.log").write_text("\n".join(serial) + "\n")

        pipeline = []
        observation = []
        for seq, capture_delta, rx_delta in [(10, capture_offsets[0], 1050), (13, capture_offsets[1], 3050)]:
            captured = start_ms + capture_delta + 1000
            # Phone monotonic clock is aligned to the serial wall clock with a 50 ms offset.
            base_mono = int((start_ms + rx_delta + 50) * 1_000_000)
            identity = {"device_id": "d", "seq": seq, "session_id": "s", "generation": 1, "trial_id": "t",
                        "captured_ms": captured, "input_source": "xiao_tcp"}
            stages = ["received", "decode_start", "decode_done", "analysis_start", "features_done",
                      "write_start", "write_done", "features_valid"]
            for index, stage in enumerate(stages):
                pipeline.append({**identity, "stage": stage, "mono_ns": base_mono + index * 1_000_000})
            observation.append({"type": "xiao_stream", "seq": seq, "captured_ms": captured})
            observation.append({"type": "frame", "t_ms": captured})
        (root / "iphone" / "ability-cam-test.jsonl").write_text("\n".join(json.dumps(x) for x in observation) + "\n")
        (root / "iphone" / "ability-cam-test.jsonl.pipeline.jsonl").write_text("\n".join(json.dumps(x) for x in pipeline) + "\n")
        return start

    def test_capture_cohort_joins_serial_pipeline_and_observation(self):
        with tempfile.TemporaryDirectory() as temp:
            start = self.make_backup(Path(temp))
            result = analyze.analyze_case("r2_off", Path(temp))
            cohort = result["capture_cohort"]
            self.assertEqual(cohort["captured_sequence_count"], 4)
            self.assertEqual(cohort["sequence_range"], [10, 13])
            self.assertEqual(cohort["sequence_gaps"], [])
            self.assertEqual(cohort["tx_success"], 2)
            self.assertEqual(cohort["queue_replaced"], 1)
            self.assertEqual(cohort["queue_drop"], 1)
            self.assertEqual(cohort["received"], 2)
            self.assertEqual(cohort["pipeline_stages"]["write_done"], 2)
            self.assertEqual(cohort["pipeline_stages"]["features_valid"], 2)
            self.assertEqual(cohort["xiao_observation_frame_rows"], 2)
            self.assertEqual(cohort["record_row_missing_sequences"], [])
            self.assertEqual(result["event_time_comparison"]["write_done"], 2)
            self.assertEqual(result["window"]["start_utc"], start.isoformat())
            self.assertEqual(result["latency_ms"]["analysis"]["p50"], 1.0)

    def test_sequence_holes_reconnections_and_edge_uncertainty_are_flagged(self):
        with tempfile.TemporaryDirectory() as temp:
            self.make_backup(Path(temp), gap=True, reconnect_delta=1)
            result = analyze.analyze_case("r2_on", Path(temp))
            self.assertEqual(result["capture_cohort"]["sequence_gaps"], [12])
            self.assertEqual(result["reconnect"]["counter_delta"], 1)
            self.assertTrue(any("Reconnect counter changed" in alert for alert in result["alerts"]))
            self.assertTrue(any("hole(s)" in alert for alert in result["alerts"]))
            # There are no edge frames in this fixture, so no boundary warning is expected.
            self.assertEqual(result["clock"]["boundary_sensitive_sequences"], {})

    def test_clock_uncertainty_reports_edge_sequences(self):
        with tempfile.TemporaryDirectory() as temp:
            self.make_backup(Path(temp), sync_uncertainty=154, capture_offsets=(10, 2500))
            result = analyze.analyze_case("r2_off", Path(temp))
            self.assertEqual(result["clock"]["boundary_sensitive_sequences"], {"10": {"start_distance_ms": 10.0}})
            self.assertTrue(any("within clock-sync uncertainty" in alert for alert in result["alerts"]))

    def test_automatic_ab_report_contains_fps_and_percentile_deltas(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            self.make_backup(root / "off")
            self.make_backup(root / "on")
            before = analyze.analyze_case("r2_off", root / "off")
            after = analyze.analyze_case("r2_on", root / "on")
            report, markdown = analyze.build_report([before, after])
            self.assertEqual(report["comparisons"][0]["before"], "r2_off")
            self.assertIn("send", report["comparisons"][0]["fps"])
            self.assertIn("p95", report["comparisons"][0]["latency_ms"]["send_write"])
            self.assertIn("Stage latency percentiles", markdown)
            svg = root / "timeline.svg"
            analyze.write_timeline_svg(before, svg)
            self.assertIn("replaced", svg.read_text())


if __name__ == "__main__":
    unittest.main()
