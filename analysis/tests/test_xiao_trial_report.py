import json
import tempfile
import unittest
from pathlib import Path

from analysis.xiao_trial_report import load_inputs, report


class XiaoTrialReportTests(unittest.TestCase):
    def test_full_frame_join_and_metrics(self):
        start = 1_800_000_000_000
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            xiao = root / "xiao.log"
            mac = root / "mac.log"
            iphone = root / "iphone.log"
            jsonl = root / "trial.jsonl"
            seqs = [(7, start), (8, start + 200), (9, start + 500)]
            xiao.write_text(
                f"[trial] stage=start device=xiao-01 id=1 profile=C target_fps=20 duration_s=60 time_basis=server_epoch start_ms={start}\n" +
                "[status] up=100s mode=1 wifi=ok time=ok cam=on mic=on | frame seq_next=3 ok=3 fail=0 drop=0 capfail=0 cap_ms=1 post_ms=2 | audio ok=10 fail=0 drop=0 | http_ms frame_avg=2 frame_max=2 frame_n=3 audio_avg=1 audio_max=1 audio_n=10 | schedule_late_ms_avg=0 schedule_late_ms_max=0 schedule_n=3 schedule_skipped=0\n" +
                "[status] up=160s mode=1 wifi=ok time=ok cam=on mic=on | frame seq_next=63 ok=63 fail=0 drop=0 capfail=0 cap_ms=1 post_ms=2 | audio ok=16 fail=0 drop=0 | http_ms frame_avg=2 frame_max=2 frame_n=3 audio_avg=1 audio_max=1 audio_n=10 | schedule_late_ms_avg=0 schedule_late_ms_max=0 schedule_n=3 schedule_skipped=0\n" + "".join(
                f"[frame-tx] device=xiao-01 seq={seq} captured_ms={t} done_ms={t+20} ok=1 tx_n={i} http_ms=20\n"
                for i, (seq, t) in enumerate(seqs, 1)) +
                f"[audio-tx] device=xiao-01 seq=20 captured_ms={start+1000} done_ms={start+1020} ok=1 bytes=32000 http_ms=20\n" +
                f"[trial] stage=end device=xiao-01 id=1 reason=60s profile=C target_fps=20 achieved_fps=0.050 time_basis=server_epoch start_ms={start} end_ms={start+60000} finalized_ms={start+60010} duration_ms=60000 capture_ok=3 capture_fail=0 capture_schedule_skipped=0 jpeg_avg_bytes=40000 jpeg_max_bytes=50000 capture_ms_avg=10 capture_ms_p50=9 capture_ms_p95=14 capture_ms_max=18 sensor_age_ms_avg=40 sensor_age_ms_max=80 frame_interval_ms_p50=250 frame_interval_ms_p95=295 frame_interval_ms_max=300 tx_ok=3 tx_fail=0 tx_omitted=0 audio_ok=60 audio_fail=0 audio_drop=0\n")
            mac.write_text(
                f"[receiver] stage=start start_ms={start-10000}\n" +
                "[status] up=50s | audio[xiao-01] received=10 seq_missing=0 seq_resets=0 seq=0..9\n" +
                "[status] up=110s | audio[xiao-01] received=16 seq_missing=0 seq_resets=0 seq=0..15\n" + "".join(
                f"[frame-rx] device=xiao-01 seq={seq} captured_ms={t} received_ms={t+25} received_n={i}\n"
                for i, (seq, t) in enumerate(seqs, 1)) +
                f"[audio-rx] device=xiao-01 seq=20 captured_ms={start+1000} received_ms={start+1030} received_n=1 bytes=32000\n" +
                f"[receiver] stage=end end_ms={start+70000}\n")
            iphone.write_text(
                f"[xiao-trial] stage=start_ms value={start} queue_replace_timestamps=1\n" +
                "".join(f"[xiao-fetch] device=xiao-01 received_ms={t+30} fetched_n=1 batch_skipped=0 selected_seq={seq} selected_captured_ms={t}\n" for seq, t in seqs) +
                "".join(f"[xiao-frame] device=xiao-01 stage=analysis_start seq={seq} captured_ms={t} phone_received_ms={t+30} started_ms={t+40} fetch_to_start_ms=0 queue_wait_ms=0 batch_skipped_n=0 pending_replaced_n=0\n" for seq, t in seqs) +
                "".join(f"[xiao-frame] device=xiao-01 stage=analysis_done seq={seq} captured_ms={t} started_ms={t+40} completed_ms={t+50}\n" for seq, t in seqs) +
                "".join(f"[xiao-frame] device=xiao-01 stage=preview_updated seq={seq} captured_ms={t} updated_ms={t+55} preview_n={i}\n" for i, (seq, t) in enumerate(seqs, 1)) +
                f"[xiao-frame] device=xiao-01 stage=queue_replace replaced_seq=7 replaced_captured_ms={start+100} by_seq=8 replaced_ms={start+150} replaced_total=1\n" +
                f"[xiao-frame] device=xiao-01 stage=queue_replace replaced_seq=8 replaced_captured_ms={start+200} by_seq=9 replaced_ms={start+250} replaced_total=2\n" +
                f"[xiao-audio-fetch] device=xiao-01 seq=20 captured_ms={start+1000} received_ms={start+1040}\n" +
                f"[xiao-trial] stage=end_ms value={start+60_000} batch_skipped=0 preview_updates=3 queue_replaced=2\n")
            rows = [{"schema": "ability-cam.ios.v0.2"}]
            for i, (seq, t) in enumerate(seqs):
                rows.append({"type": "frame", "t_ms": t, "face": i != 1,
                             "xiao_device_id": "xiao-01", "xiao_seq": seq,
                             "xiao_captured_ms": t, "xiao_saved_ms": t + 60, "proc_ms": 12.5})
            rows.append({"type": "audio", "t_ms": start + 1_000, "rms_db": [-44.0, -42.0]})
            jsonl.write_text("".join(json.dumps(row) + "\n" for row in rows))

            inputs = load_inputs(xiao, mac, iphone, jsonl, "xiao-01")
            text = report(inputs, start, "xiao-01", xiao_up_start=100, mac_up_start=50)
            self.assertIn("XIAO送信成功: 3件", text)
            self.assertIn("Mac受信: 3件", text)
            self.assertIn("iPhone取得（バッチ選択）: 3件", text)
            self.assertIn("解析完了: 3件", text)
            self.assertIn("取得→解析開始: n=3 中央値/P95/最大 0.0/0.0/0.0 ms", text)
            self.assertIn("解析キュー待ち: n=3 中央値/P95/最大 0.0/0.0/0.0 ms", text)
            self.assertIn("解析時間（JSONL proc_ms優先、欠落時は開始/完了時刻）: n=3 中央値/P95/最大 12.5/12.5/12.5 ms", text)
            self.assertIn("プレビュー更新: 3件", text)
            self.assertIn("JSONL保存: 3件", text)
            self.assertIn("保存fps: 0.050", text)
            self.assertIn("250.0 / 295.0 / 300.0 ms", text)
            self.assertIn("顔取得率: 2/3 = 66.7%", text)
            self.assertIn("解析待ちで置換されたframe: 2件", text)
            self.assertIn("XIAO音声HTTP送信成功/失敗: 1/0件", text)
            self.assertIn("Mac音声受信: 1件", text)
            self.assertIn("iPhone音声取得: 1件", text)
            self.assertIn("XIAO送信→Mac受信の音声連番一致: 1件", text)
            self.assertIn("XIAO音声drop: 0件", text)
            self.assertIn("iPhoneのaudio行とのseq照合は未確認", text)
            self.assertIn("連番の段階別集合", text)

    def test_unsynced_capture_only_does_not_join_epoch_logs(self):
        start = 10_000
        with tempfile.TemporaryDirectory() as td:
            xiao = Path(td) / "xiao.log"
            xiao.write_text(
                f"[trial] stage=start device=xiao-01 id=2 profile=A target_fps=0 duration_s=60 time_basis=xiao_uptime start_ms={start}\n"
                f"[trial] stage=end device=xiao-01 id=2 reason=60s profile=A target_fps=0 achieved_fps=38.0 time_basis=xiao_uptime start_ms={start} end_ms={start+60000} finalized_ms={start+60010} duration_ms=60000 capture_ok=2280 capture_fail=0 capture_schedule_skipped=0 jpeg_avg_bytes=40000 jpeg_max_bytes=50000 capture_ms_avg=20 capture_ms_p50=19 capture_ms_p95=30 capture_ms_max=50 sensor_age_ms_avg=40 sensor_age_ms_max=80 frame_interval_ms_p50=26 frame_interval_ms_p95=35 frame_interval_ms_max=80 tx_ok=0 tx_fail=0 tx_omitted=0 audio_ok=0 audio_fail=0 audio_drop=0\n")
            inputs = load_inputs(xiao, None, None, None, None)
            text = report(inputs, None, None)
            self.assertIn("XIAO uptime ms（他端末と時刻照合不可）", text)
            self.assertIn("Mac受信: 未確認", text)
            self.assertIn("XIAO送信成功: 0件", text)

    def test_selects_matching_trial_when_serial_log_has_multiple_trials(self):
        first = 1_800_000_000_000
        second = first + 120_000
        with tempfile.TemporaryDirectory() as td:
            xiao = Path(td) / "xiao.log"
            xiao.write_text(
                f"[trial] stage=start device=xiao-01 id=3 profile=B target_fps=5 time_basis=server_epoch start_ms={first}\n"
                f"[trial] stage=end device=xiao-01 id=3 profile=B target_fps=5 time_basis=server_epoch start_ms={first} end_ms={first+60000} duration_ms=60000 capture_ok=300 tx_ok=300 tx_fail=0 tx_omitted=0 audio_ok=0 audio_fail=0 audio_drop=0\n"
                f"[trial] stage=start device=xiao-01 id=4 profile=C target_fps=20 time_basis=server_epoch start_ms={second}\n"
                f"[trial] stage=end device=xiao-01 id=4 profile=C target_fps=20 time_basis=server_epoch start_ms={second} end_ms={second+60000} duration_ms=60000 capture_ok=1200 tx_ok=1200 tx_fail=0 tx_omitted=0 audio_ok=60 audio_fail=0 audio_drop=0\n")
            inputs = load_inputs(xiao, None, None, None, "xiao-01")
            text = report(inputs, first, "xiao-01")
            self.assertIn("3 / B / 5 fps / 未記録 fps", text)

    def test_merges_short_trial_summary_lines_by_id(self):
        with tempfile.TemporaryDirectory() as td:
            xiao = Path(td) / "xiao.log"
            xiao.write_text(
                f"[trial] stage=start device=xiao-01 id=8 profile=A target_fps=0 time_basis=xiao_uptime start_ms=1000\n"
                f"[trial] stage=end id=8 reason=60s profile=A target_fps=0 achieved_fps=9.750 time_basis=xiao_uptime start_ms=1000 end_ms=61000 duration_ms=60000 capture_ok=585 capture_fail=0 capture_schedule_skipped=0\n"
                f"[trial] stage=quality id=8 jpeg_avg_bytes=48200 jpeg_max_bytes=71000\n"
                f"[trial] stage=timing id=8 capture_ms_avg=37 capture_ms_p50=36 capture_ms_p95=48 capture_ms_max=72 sensor_age_ms_avg=113 sensor_age_ms_max=291\n"
                f"[trial] stage=interval id=8 frame_interval_ms_p50=102 frame_interval_ms_p95=140 frame_interval_ms_max=991 frame_interval_overflow_gt8192=0 fb_ovf=12\n"
                f"[trial] stage=io id=8 tx_ok=0 tx_fail=0 tx_omitted=0 audio_ok=0 audio_fail=0 audio_drop=0\n")
            inputs = load_inputs(xiao, None, None, None, None)
            text = report(inputs, None, None)
            self.assertIn("9.750 fps", text)
            self.assertIn("102/140/991 ms", text)
            self.assertIn("48200", text)
            self.assertIn("37/36/48/72", text)
            self.assertIn("113/291", text)
            self.assertIn("12件", text)

    def test_old_jsonl_and_missing_logs_are_unconfirmed(self):
        start = 1_800_000_000_000
        with tempfile.TemporaryDirectory() as td:
            path = Path(td) / "old.jsonl"
            path.write_text(json.dumps({"schema": "ability-cam.ios.v0.2"}) + "\n" +
                            json.dumps({"type": "frame", "t_ms": start, "face": True}) + "\n")
            inputs = load_inputs(None, None, None, path, None)
            text = report(inputs, start, None)
            self.assertIn("XIAO送信成功: 未確認", text)
            self.assertIn("JSONL保存: 未確認", text)
            self.assertIn("保存フレーム間隔 中央値 / P95 / 最大: 未確認", text)
            self.assertIn("取得→解析開始: 未確認（有効な計測値なし）", text)
            self.assertIn("解析キュー待ち: 未確認（有効な計測値なし）", text)
            self.assertIn("解析時間（JSONL proc_ms優先、欠落時は開始/完了時刻）: 未確認（有効な計測値なし）", text)


if __name__ == "__main__":
    unittest.main()
