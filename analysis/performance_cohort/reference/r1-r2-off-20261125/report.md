# Ability Cam performance comparison

Official counts use capture-time-corrected sequence cohorts. Legacy event-time counts are retained per case for audit.

## Stage FPS

| Case | Captured | Sent | Received | Decoded | Analysis complete | write_done | Valid features |
|---|---:|---:|---:|---:|---:|---:|---:|
| r1 | 13.5417 | 2.8333 | 2.8333 | 2.8333 | 2.8333 | 2.8333 | 2.7583 |
| r2_off | 11.6333 | 2.525 | 2.525 | 2.525 | 2.525 | 2.525 | 2.15 |

## Stage latency percentiles (ms)

| Case | Stage | N | P50 | P95 | P99 | Max |
|---|---|---:|---:|---:|---:|---:|
| r1 | send_write | 340 | 303.0 | 625.05 | 818.96 | 1030.0 |
| r1 | capture_interval | 1624 | 72.0 | 109.0 | 180.0 | 288.0 |
| r1 | receive_to_decode_start | 340 | 0.059 | 0.075 | 0.129 | 0.924 |
| r1 | decode | 340 | 8.087 | 9.201 | 9.59 | 12.797 |
| r1 | decode_to_analysis | 340 | 0.034 | 0.046 | 0.069 | 0.102 |
| r1 | analysis | 340 | 17.222 | 18.354 | 25.02 | 26.96 |
| r1 | analysis_to_write_start | 340 | 0.299 | 0.357 | 0.567 | 2.36 |
| r1 | write | 340 | 0.161 | 0.209 | 0.24 | 0.28 |
| r1 | receive_to_record | 340 | 25.835 | 27.888 | 32.853 | 36.123 |
| r2_off | send_write | 303 | 320.0 | 789.7 | 965.98 | 1451.0 |
| r2_off | capture_interval | 1395 | 72.0 | 180.0 | 288.0 | 576.0 |
| r2_off | receive_to_decode_start | 303 | 0.058 | 0.069 | 0.075 | 0.102 |
| r2_off | decode | 303 | 8.126 | 9.115 | 9.305 | 9.484 |
| r2_off | decode_to_analysis | 303 | 0.036 | 0.044 | 0.055 | 0.081 |
| r2_off | analysis | 303 | 17.143 | 18.319 | 21.831 | 25.863 |
| r2_off | analysis_to_write_start | 303 | 0.326 | 0.39 | 0.85 | 4.585 |
| r2_off | write | 303 | 0.189 | 0.221 | 0.234 | 0.286 |
| r2_off | receive_to_record | 303 | 25.831 | 27.637 | 30.175 | 35.096 |

## A/B deltas

### r1 → r2_off

Recorded condition review: not fully controlled: RSSI differs by more than 3 dB or is unconfirmed; subject distance not recorded in both runs; lighting not recorded in both runs.

| Metric | Before | After | Change |
|---|---:|---:|---:|
| capture FPS | 13.5417 | 11.6333 | -14.09% |
| send FPS | 2.8333 | 2.525 | -10.88% |
| receive FPS | 2.8333 | 2.525 | -10.88% |
| decode FPS | 2.8333 | 2.525 | -10.88% |
| analysis FPS | 2.8333 | 2.525 | -10.88% |
| record FPS | 2.8333 | 2.525 | -10.88% |
| valid_features FPS | 2.7583 | 2.15 | -22.05% |
| send_write p50 | 303.0 | 320.0 | 5.61% |
| send_write p95 | 625.05 | 789.7 | 26.34% |
| send_write p99 | 818.96 | 965.98 | 17.95% |
| capture_interval p50 | 72.0 | 72.0 | 0.0% |
| capture_interval p95 | 109.0 | 180.0 | 65.14% |
| capture_interval p99 | 180.0 | 288.0 | 60.0% |
| receive_to_decode_start p50 | 0.059 | 0.058 | -1.69% |
| receive_to_decode_start p95 | 0.075 | 0.069 | -8.0% |
| receive_to_decode_start p99 | 0.129 | 0.075 | -41.86% |
| decode p50 | 8.087 | 8.126 | 0.48% |
| decode p95 | 9.201 | 9.115 | -0.93% |
| decode p99 | 9.59 | 9.305 | -2.97% |
| decode_to_analysis p50 | 0.034 | 0.036 | 5.88% |
| decode_to_analysis p95 | 0.046 | 0.044 | -4.35% |
| decode_to_analysis p99 | 0.069 | 0.055 | -20.29% |
| analysis p50 | 17.222 | 17.143 | -0.46% |
| analysis p95 | 18.354 | 18.319 | -0.19% |
| analysis p99 | 25.02 | 21.831 | -12.75% |
| analysis_to_write_start p50 | 0.299 | 0.326 | 9.03% |
| analysis_to_write_start p95 | 0.357 | 0.39 | 9.24% |
| analysis_to_write_start p99 | 0.567 | 0.85 | 49.91% |
| write p50 | 0.161 | 0.189 | 17.39% |
| write p95 | 0.209 | 0.221 | 5.74% |
| write p99 | 0.24 | 0.234 | -2.5% |
| receive_to_record p50 | 25.835 | 25.831 | -0.02% |
| receive_to_record p95 | 27.888 | 27.637 | -0.9% |
| receive_to_record p99 | 32.853 | 30.175 | -8.15% |

## Sequence and run integrity

- **r1:** official cohort: 1625 captures, 340 TX successes, 1285 replacements, 0 queue drops; sequence range [2398, 4022]; holes 0; reconnect delta 0.
  Legacy event-time view retained: TX 339, replacements 1286, received 339, analysis complete 338, write_done 338, valid features 329.
  Missing stages by sequence: none
  Clock offset median 2032.523 ms; auth uncertainty 14 ms; alerts: 1 sequence(s) lie within clock-sync uncertainty of a window edge: [4022].; Authentication reports drift_unbounded=1; do not assume long-run clock drift is bounded.; 1 in-window serial frame(s) have uptime/unmapped capture timestamps.; Observation recording session starts 499.0 ms after the measurement window start..
  Timeline: `sequence-r1.svg`; per-sequence CSV: `sequence-r1.csv`.
- **r2_off:** official cohort: 1396 captures, 303 TX successes, 1093 replacements, 0 queue drops; sequence range [3863, 5258]; holes 0; reconnect delta 0.
  Legacy event-time view retained: TX 303, replacements 1092, received 303, analysis complete 302, write_done 302, valid features 257.
  Missing stages by sequence: none
  Clock offset median 67.476 ms; auth uncertainty 154 ms; alerts: 9 sequence(s) lie within clock-sync uncertainty of a window edge: [3862, 3863, 3864, 3865, 5256, 5257, 5258, 5259, 5260].; Authentication reports drift_unbounded=1; do not assume long-run clock drift is bounded.; 1 in-window serial frame(s) have uptime/unmapped capture timestamps..
  Timeline: `sequence-r2_off.svg`; per-sequence CSV: `sequence-r2_off.csv`.

## Interpretation limits

Non-identical RSSI, scene, lighting, thermal state, or distance can confound attribution. A/B deltas are descriptive and do not establish causality. Check each case's alerts and conditions before drawing a firmware conclusion.
