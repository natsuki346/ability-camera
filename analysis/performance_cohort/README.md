# Ability Cam performance cohort analyzer

Read-only performance analysis for R1, R2 OFF, and R2 ON backup generations. This directory is Codex①'s performance-analysis area; it does not change app, receiver, or firmware code.

## Run the R1 / R2 OFF reference comparison

```sh
python3 analysis/performance_cohort/analyze.py \
  --case r1="$HOME/Library/Application Support/AbilityCam-development-backups/codex2-r6-baseline-120s-20261125-184918" \
  --case r2_off="$HOME/Library/Application Support/AbilityCam-development-backups/codex2-r2-off-baseline-120s-20261125-201059" \
  --out-dir analysis/performance_cohort/out/r1-r2-off
```

When the R2 ON backup arrives, add it as a third case:

```sh
python3 analysis/performance_cohort/analyze.py \
  --case r1="$HOME/Library/Application Support/AbilityCam-development-backups/codex2-r6-baseline-120s-20261125-184918" \
  --case r2_off="$HOME/Library/Application Support/AbilityCam-development-backups/codex2-r2-off-baseline-120s-20261125-201059" \
  --case r2_on="$HOME/Library/Application Support/AbilityCam-development-backups/<R2-ON-backup>" \
  --out-dir analysis/performance_cohort/out/r2-on-ab
```

The analyzer discovers R1's `xiao.serial.live.log` / root JSONL layout and R2's `serial/xiao.serial.postflash.log` / `iphone/` layout. It reads the backup tree only. Outputs are `report.md`, `report.json`, and one `sequence-<case>.csv` plus `sequence-<case>.svg` per input case. The SVG lanes show TX success/replacement/drop and the received, decoded, analyzed, recorded, and valid-feature sequence positions. CSV contains a row for every sequence, including holes.

## Cohort and timing rules

1. Read the 120-second start/duration from `conditions.json` or `measurement-conditions.json`. R1 and R2 set the start to the authenticated TCP stream event. CLI `--start-utc` and `--duration-s` overrides are available for incomplete backups.
2. Estimate the firmware epoch to serial-host offset from TX rows in the window: `median(done_ms - serial_line_epoch_ms)`.
3. Convert each frame capture timestamp with `host_capture_ms = captured_ms - offset`. Ignore uptime-form timestamps below `1e12` for epoch window selection and report them as unaligned.
4. Select capture events in the half-open host-time window, then join all iPhone stages on `(device_id, seq, session_id, generation, trial_id)`. Use the same capture-time cohort for FPS, stage latency percentiles, and serial-to-iPhone sequence loss.
5. Keep the historical event-time view separately. It filters serial TX/replacement lines by log time and maps iPhone monotonic time using sequence-matched TX/receive pairs. It is useful for comparisons with the prior R1/R2 reports, but it does not define the official capture cohort.

The report audits the auth event, synchronization RTT/uncertainty, host offset spread, sequence values near both window edges, unaligned timestamps, status reconnect deltas, connection events, sequence holes, send/receive differences, missing pipeline stages, and observation frame rows that do not match XIAO capture timestamps. High clock uncertainty remains a boundary warning even when the post-hoc offset fit is stable.

Stage FPS are reported separately for capture, successful send, receive, decode completion, analysis completion (`features_done`), `write_done`, and `features_valid`. Per-frame latency P50/P95/P99/max is reported for capture interval, send write, receive-to-decode start, decode, decode-to-analysis, analysis, analysis-to-write start, write, and receive-to-record. A/B comparisons include each FPS delta and each stage's latency percentile delta. Condition checks compare duration, iOS build, normalized camera settings, RSSI, and recorded subject distance/lighting.

## Existing tools reused

- The existing `analysis/xiao_trial_report.py` parser remains appropriate for its older 60-second HTTP/Mac receiver log format; it does not natively parse the R2 `[stream-tx]` plus iPhone pipeline sidecar format.
- The preserved R1 `sequence_cohort_report.py` supplied the capture-time and sequence-join method.
- The R2 backup's `analysis/analyze_r2.py` supplied its authenticated-window and pipeline fields. Its historical result is kept as the event-time comparison series, while this analyzer applies capture-time selection to both backups.

## R1 and R2 OFF reference readout

The generated reference output is in [`reference/r1-r2-off-20261125`](reference/r1-r2-off-20261125/).

| Metric | R1 | R2 OFF, capture-time cohort |
|---|---:|---:|
| Captured / FPS | 1,625 / 13.542 | 1,396 / 11.633 |
| Successful send / FPS | 340 / 2.833 | 303 / 2.525 |
| Receive / analysis / write_done | 340 / 340 / 340 | 303 / 303 / 303 |
| Valid features | 331 | 258 |
| Replaced / fraction | 1,285 / 79.08% | 1,093 / 78.30% |
| Queue drop / sequence holes | 0 / 0 | 0 / 0 |
| Send P50 / P95 / P99 (ms) | 303 / 625.05 / 818.96 | 320 / 789.7 / 965.98 |
| Capture interval P50 / P95 / P99 (ms) | 72 / 109 / 180 | 72 / 180 / 288 |
| Analysis P50 / P95 / P99 (ms) | 17.222 / 18.354 / 25.020 | 17.143 / 18.319 / 21.831 |
| Receive-to-record P50 / P95 / P99 (ms) | 25.835 / 27.888 / 32.853 | 25.831 / 27.637 / 30.175 |

The existing R2 comparison reports 1,395 captures, 1,092 replacements, and 257 valid features (its event-time window has 303 sends, 302 writes, 257 valid features). Capture-time selection with the median clock correction yields 1,396 / 1,093 / 258. R2 OFF reports 154 ms authentication clock uncertainty; nine sequence values fall within that uncertainty band at the start/end boundaries. Treat the revised R2 capture/replace/valid totals as boundary-sensitive and keep the old values explicitly labeled for historical comparison. R1 has 14 ms authentication uncertainty and one capture within the boundary band.

R1 and R2 OFF report matching camera settings and the same iOS build, with no reconnect-counter change or serial-to-iPhone sequence loss. However, RSSI medians differ by 6 dB and subject distance/lighting were not recorded for both runs, so their difference is not a controlled firmware-only effect. The tool will repeat these condition checks for R2 OFF vs R2 ON.

## Tests

```sh
python3 -m unittest discover -s analysis/performance_cohort/tests -v
```

Tests use synthetic serial/observation/pipeline inputs to cover sequence joins, queue replacement/drop classification, latency percentiles, sequence holes, reconnect deltas, clock-edge warnings, A/B deltas, and timeline output.
