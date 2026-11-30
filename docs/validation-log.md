# 検証ログ

## 2026-11-15: 気づき2件の保存・振り返り・書き出し

- ブランチ: `feat/v0-receiver`
- 検証端末: iPhone Air（iOS実機）
- 検証ビルド: Ability Cam `1.0` (`1`)
- ビルドコマンド:
  ```sh
  xcodebuild -workspace /Users/natsuki/ability-camera/ios/AbilityCam.xcworkspace -scheme AbilityCam -destination 'generic/platform=iOS' build
  ```
- 結果: `BUILD SUCCEEDED`。このビルドをiPhone Airにインストールして起動。
- 同一のテスト観察に「話して記録」1件、「文字で記録」1件を保存し、観察を終了。
- アプリを終了して再起動後、記録一覧の対象行に「家族の印 2」が表示されることを確認。
- 音声の気づき（2026-11-15 00:01:22 JST）と文字の気づき（00:01:41 JST）をそれぞれ選択。本文、再生位置、同時刻の顔・声観察が一致することを実機画面で確認。
- 観察JSONL: `mark` イベント0件、解析フレーム2,226件。各気づき時刻の前後1秒以内に対応するカメラフレームあり。
- family sidecar: `family_note` 2件（音声1件・文字1件）。両方本文あり、同一の観察記録IDと観察範囲に紐づく。
- アプリの「この記録を共有」操作で生成された `.abilityrecord` を端末から取得し、コンテナ構造・完全な読み取り・記録ID・原本およびsidecarのSHA-256を確認。2件のfamily note、本文、観察参照を含み、元JSONLの`mark`件数は0件のまま。出力は `/tmp/ability-cam-export-temp/abilitycam-379D5CBC-E992-42D5-B1A0-91E3E9E33B23.abilityrecord`。
- 別端末への読み戻し: 未確認。iPhone Air以外のiPhoneは接続状態が`unavailable`で、ワークスペースにmacOS Viewer schemeもありません。書き出しファイルの内容検証までは完了。
- `git diff --check`: 成功。

## 2026-11-15: Release Archive版の気づき2件再検証

- ブランチ: `feat/v0-receiver`。既存の未コミット差分を保持して検証。
- 関連する既存ソース差分: `ios/AbilityCam/History.swift`（一覧の家族の印件数）、`ios/AbilityCam/Replay.swift`（既存の印との重複を除いた気づき件数）、`ios/AbilityCam/ReplayView.swift`（時系列表示・共有）、`ios/AbilityCam/Session.swift`（追記読み込みと印集計）。音声・文字の保存形式と共有コンテナは `ios/AbilityCam/FamilyRecord.swift`、`ios/AbilityCam/AbilityRecordBundle.swift` の現行実装を使用。
- Archiveコマンド:
  ```sh
  xcodebuild -workspace /Users/natsuki/ability-camera/ios/AbilityCam.xcworkspace -scheme AbilityCam -configuration Release -destination 'generic/platform=iOS' -archivePath /private/tmp/AbilityCam-1.0-1-20261115.xcarchive archive
  ```
- 結果: `ARCHIVE SUCCEEDED`。Archive: `/private/tmp/AbilityCam-1.0-1-20261115.xcarchive`、バージョン `1.0`、ビルド `1`。署名は `Apple Development: natsuki346@icloud.com (VRQ8TWFSKP)`。
- 署名上の制約: このArchiveは開発用署名でiPhone Airにインストールできたが、App Store Connect配布用のApple Distribution署名ではない。TestFlightへのアップロード可能な配布成果物であることは未確認。
- iPhone Air（UDID `714BA518-7313-5532-9F48-5606298C3AD7`）へのインストール後、新しい観察に音声1件・文字1件を保存。観察を終了し、アプリを終了・再起動。
- 実機UI: 記録一覧で「家族の印 2」を確認。音声の気づき（2026-11-15 00:18:52 JST）と文字の気づき（00:19:08 JST）をそれぞれ開き、本文・時刻・同時刻の顔と声の観察が一致することを確認。
- Archive版の観察JSONLと追記をアプリコンテナから読み取り。追記は `family_note` 2件（音声1、文字1）、両件とも本文あり、同じ観察記録IDへの参照あり。原本JSONLに `kind == "mark"` は0件。
- 「この記録を共有」で生成した `.abilityrecord` を端末から取得し、形式版1、原本・追記のSHA-256一致、音声1件・文字1件、両方の本文、同一観察記録への参照を検証。ハッシュ: 原本 `fbd3f1355c77b74cd5885b5a3d1f2a8f3b04c5adcde882d918794b08beb0e267`、追記 `9e8e757202935d2cd77ca308294c404e81962e0868ebc4262899969991bb52e7`。一時取得先: `/tmp/ability-cam-archive-export/abilitycam-13DDBBAF-523F-4E14-AD00-5296C8DB5137.abilityrecord`。
- 別端末への読み戻し: 未確認。検証時に利用可能な別のiPhoneはありません。書き出し内容の検証まで完了。
- `git diff --check`: 成功。

## 2026-11-20: XIAO の音声を顔のコマの撮影時刻で対応付ける（AudioTimeline・XiaoAVJoin）

- ブランチ: `feat/v0-receiver`（ブランチは作らず、既存の未コミット差分を保持したまま）。
- 集計に使った記録: XIAO の C10・60秒（試験 id=9、取得の待ち 100ms）。`start_ms=1795182020926`〜`end_ms=1795182080926`。
  iPhone の記録 `ability-cam-20261120-223945.jsonl`、受信器 `/private/tmp/xiao-c10-mac.log`、iPhone のコンソール `/private/tmp/xiao-c10-100ms-iphone.log`（書き込み中のため複製してから集計）。
- 音声チャンク（1秒）の到着。**どれも「XIAO の時計 + 起動時1回の offset」と受信側の時計の差で、時計のずれを含む（実際の遅れではない）**。60チャンク、seq の抜け 0。

  | | 中央値 | P95 | P99 | 最大 | 最小 |
  |---|---|---|---|---|---|
  | (a) Mac `[audio-rx]` received_ms − (captured_ms + 1000) | 7 | 1235 | 1323 | 1377 | −115 |
  | (b) iPhone `[xiao-audio-fetch]` received_ms − (captured_ms + 1000) | 80 | 1357 | 1418 | 1429 | −58 |
  | (b − a) iPhone の取得 − Mac の受信（同じ seq） | 106 | 240 | 618 | 728 | 32 |

  - (a) は2つに分かれる：54本は −115〜+505ms、6本は 854〜1377ms。マイナスは、XIAO がチャンクの始まりを「最後のサンプルが届いた時刻 − 1000ms」としていることと時計のずれによる。
  - (c) 音声の解析が終わるまで：この記録には無い。今回から `[xiao-audio] stage=ingested ... wait_from_end_ms=`（解析が終わった時刻 − (captured_ms + 1000)）で取れる。
- 仮の値（C 試験のあとに決め直す）：
  - `maxWaitS = 2.0`（XiaoAVJoin。コマが音声を待つ上限）。(b) の最大 1429ms に、取得から解析までの時間を足しても収まる見込みで置いた。次の C 試験で `[xiao-audio] wait_from_end_ms` の P99 から決め直す。
  - `toleranceMs = 20`（AudioTimeline。最寄りの区間との差の許容）。チャンクの captured_ms の間隔が 990〜1005ms で、つなぎ目が 5〜10ms 重なる・空くため。
  - `maxPending = 64`、保持 5000ms（watermark から）。
- 別の課題（今回は直さない）:
  - XIAO は4コマ/秒前後のため、コマの間が 0.3秒（FrameGap.minMs）を超えやすく、そのたびに `frame_gap` と `engine.interruptVoiceOn()` で発声候補の区間が切れる。
  - review.py は `audio_available` を読まない（XIAO の記録で、アプリの発声候補の区切りとレポートが違いうる）。
  - `analysis/check_app.py` は、今の作業ツリーではビルドできない（FaceSketch.swift が FaceMesh.swift・FaceRegistration.swift の型を使うようになったが SOURCES に無い。足しても FaceMesh.swift が MediaPipeTasksVision を import するため Mac でビルドできない）。analysis の unittest の errors 28 はこれ。failures 2 は Baseline.swift の eye_open_left/right 追加に test_review の文字列が追いついていないもの。どちらも今回の変更の前から。
- テスト（Mac、swiftc）: `ios/Tests/AudioTimelineTests.swift`・`ios/Tests/XiaoAVJoinTests.swift`（動かし方はファイルの先頭）、既存の VoiceOnDetectorTests・AudioLevelHistoryTests が通った。
- ビルド: 共有の `AbilityCam.xcodeproj`（生成物・git 外）は変えず、`ios` を作業用の場所に複製し、新しい2ファイルを project.pbxproj に足してビルド（シミュレーター、generic/platform=iOS の署名なし）。どちらも成功。
  共有の project.pbxproj に `AudioTimeline.swift`・`AudioMeasure.swift` を足すまで、Xcode からのビルドは失敗する（実機に入れる前に必要）。
