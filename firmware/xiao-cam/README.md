# xiao-cam（Ability Cam v0 のファームウェア）

Seeed Studio XIAO ESP32S3 Sense 用。胸元の試作機で、静止画と音声を受信側に送り続ける。

- 確かめたいこと：①身につけて撮影・録音・送信が続けられるか ②平均消費電流
- 通信の決まり：[`docs/xiao-protocol-v0.md`](../../docs/xiao-protocol-v0.md)
- 届いた日の確認手順：[`docs/xiao-v0-checklist.md`](../../docs/xiao-v0-checklist.md)

## 何をするか

- 起動 → Wi-Fi につなぐ → `GET /v0/time` で受信側と時刻を合わせる
- 静止画：640×480 JPEG を200msごと（最大5枚/秒）に `POST /v0/frame`
- 音声：PDM マイク（GPIO42 クロック／GPIO41 データ）を取り続け、1秒分（32,000 バイト）ごとに `POST /v0/audio`
- Wi-Fi が切れたら自分でつなぎ直す。切れている間のデータは捨てる（ためない・再送しない）
- 映像・音声は本体に保存しない（SD カードは使わない）

## 準備

1. `secrets.example.h` を `secrets.h` にコピーして、Wi-Fi（2.4GHz）・受信側の IP・本体の名前を書く。`secrets.h` は git に入らない
2. ボード：**XIAO_ESP32S3**、**PSRAM：OPI PSRAM**（必須）。ほかは初期値のまま（USB CDC On Boot：Enabled）
   - arduino-esp32 3.x（Espressif の「esp32」ボードパッケージ）

arduino-cli なら：

```sh
cd firmware/xiao-cam
arduino-cli compile --fqbn esp32:esp32:XIAO_ESP32S3:PSRAM=opi .
arduino-cli upload  --fqbn esp32:esp32:XIAO_ESP32S3:PSRAM=opi -p /dev/cu.usbmodem* .
arduino-cli monitor -p /dev/cu.usbmodem* -c baudrate=115200
```

## シリアル（115200）

| 入力 | 意味 |
|---|---|
| `1` | 静止画＋音声 |
| `2` | 静止画のみ |
| `3` | 音声のみ |
| `4` | 待機（Wi-Fi 接続のみ。カメラ・マイクは止める） |

- 選んだモードは本体に覚えさせる。電源を入れ直しても同じモードで始まる（電池につなぐとシリアルが見えないため）
- 起動のとき、モードの番号だけ本体の LED が点滅する（例：モード3なら3回）。その後は消える

10秒ごとに1行出る：

```
[status] up=120s mode=1 wifi=ok rssi=-52 time=ok cam=on mic=on | frame seq_next=600 ok=590 fail=0 drop=1 capfail=0 cap_ms=12 post_ms=35 | audio ok=118 fail=0 drop=1 | http_ms frame_avg=35 frame_max=283 frame_n=50 audio_avg=48 audio_max=91 audio_n=10 | schedule_late_ms_avg=4 schedule_late_ms_max=287 schedule_n=50 schedule_skipped=12 | reconnect=0 heap=... minheap=... psram=...
```

| 項目 | 意味 |
|---|---|
| `ok` / `fail` | 送って 200 が返った数／返らなかった数（つながらない・時間切れを含む） |
| `drop` | 作ったが送らずに捨てた数（Wi-Fi が切れていた・時刻が合っていない・撮れなかった・送信が追いつかなかった） |
| `capfail` | カメラからコマが取れなかった数（`drop` にも入る） |
| `cap_ms` / `post_ms` | 直近のカメラフレーム取得時間／HTTP送信時間（ms） |
| `seq_next` | 次に使う画像連番（成功数との差で送信失敗・未送信を照合） |
| `http_ms frame_avg/max` / `audio_avg/max` | 直近10秒間の画像／音声HTTP送信時間の平均・最大（ms）。`*_n` は計測件数 |
| `schedule_late_ms_avg/max` | 撮影処理開始が予定時刻から遅れた時間の平均・最大（ms） |
| `schedule_skipped` | 直近10秒間に実行できず飛ばした撮影予定の数。`schedule_n` は遅れ計測件数 |

## 60秒fps切り分け（シリアル一時コマンド）

通常起動と既存の1〜4モードは従来どおりです。次のコマンドはNVSへ保存せず、60秒後にコマンド前のモードへ戻ります。JPEG設定（VGA 640×480、quality 12、XCLK 20MHz、PSRAM 2バッファ、`CAMERA_GRAB_LATEST`）とPCM形式は変えません。

```text
trial A max   # JPEGを取得してサイズ・時間を集計。HTTP送信せず、画像を保存しない上限測定
trial A 5     # 取得のみ、5 fps設定（10 / 15 / 20 も同様）
trial B 5     # JPEG取得＋MacへHTTP送信（10 / 15 / 20 も同様）
trial C 5     # JPEG＋1秒PCM音声を同時送信（10 / 15 / 20 も同様）
trial stop    # 試験を途中終了
```

開始前にカメラを初期化します。B/CはWi-Fiと受信器時刻同期が必要です。A中はメインループの時刻同期・再接続維持処理とWi-Fi自動再接続を休止し、終了時に復帰します。試験結果は`[trial] stage=end/quality/timing/interval/io`の短い複数行で出し、各行の試験IDで集計器が結合します。`interval`行の`fb_ovf`は計測中のカメラ`FB-OVF`数です（出力を抑えて件数のみ計測）。取得時間は`esp_camera_fb_get()`の処理時間、`sensor_age_ms`は取得直後の現在時刻−カメラドライバのframe-buffer timestampです。後者は露光開始の実センサー時刻を意味しません。固定60秒窓外のbuffer timestampは集計・送信しません。`time_basis=server_epoch`ならMac/iPhoneと照合可能、`xiao_uptime`なら端末間照合はできません。

各10秒の既存`[status]`に加えて`[trial-status]`が出ます。B/Cの個別`[frame-tx]`と音声`[audio-tx]`、Macの`[frame-rx]`/`[audio-rx]`には端末ID・連番・撮影/受信時刻が出ます。Aは速度測定へのシリアル出力負荷を避けるためフレームごとのログを出さず、終了時の集計だけを出します。
| `reconnect` | 起動後に Wi-Fi がつながり直した回数 |
| `heap` / `minheap` / `psram` | 空きメモリ（バイト）。`minheap` は起動してからいちばん少なかったとき |
| `cam` / `mic` | `on` 動いている、`off` そのモードでは使わない、`err`／`wait` 使うはずだが動いていない |

`X-Seq` は送れなかった分も進むので、受信側は番号の抜けで届かなかった数を数えられる。
