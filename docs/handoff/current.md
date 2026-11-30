# 引き継ぎ（2026-11-21）：家族のメモまわりの小さな修正（英語版の前）

## 次の人への注意

1. **家族のメモのファイルの保護を実機で確かめる。**
   - `<記録名>.jsonl.family.jsonl` に `completeFileProtectionUnlessOpen` を付けた（FamilyRecord.swift:658）。
   - 確かめること：端末をロックしたまま記録を終えたとき（裏に回って finalize が `FamilyRecordFile.load` で家族のメモの数を読むとき）に、メモの数が抜けないか。
   - 抜ける場合は、記録（`.jsonl` 本体・`sessions.jsonl`）と同じ初めの値の保護に戻す（`options: .atomic` だけにする）。
2. **Xcode のプロジェクトの作り直し（`ios/setup.sh`）は、Codex が次にビルドするときに合わせて行う。**
   - 作り直したあと、Info.plist の許可を求める文（カメラ・ローカルネットワーク）が、project.yml の新しい文になっているか確かめる。
   - 今の Info.plist（git の外）は前の文のまま。

## 次にやること（Codex の作業が終わってから、別に頼まれる）

1. **AnalysisModel.swift の中の文を、wording-guide の言い方にする**：
   - デフォルト基準線の知らせ（:247・:248・:258・:259・:1264・:1265・:2243・:2254・:2868）
   - 声の近さのテストの結果（:1509「十分な判定材料が得られず」、:1708「不明（判定保留）」、:1709-1713「対象記録者の候補と一致」「観察対象者の声候補」「別の記録者候補」「識別精度は未検証です」）
   - :1858「…一致しません」
2. **StartView.swift:589・590 の失敗の見分け方**：AnalysisModel の文の「登録が完了しません」「保存できません」の文字で、失敗のアイコンと「保存を再試行」を出し分けている。1 で文を変えるときに、文字ではなく状態（成功・失敗）で見分けるように一緒に直す。
3. **`-uiPreview` で状態の1行が「顔を確認できません」になる件**：AnalysisModel.swift の `fillPreview` が顔の解析の時刻（`latestAnalysisAt`）と `faceShape` を入れていないため。直したら、撮る側の「いま」の「いつも通り」「変化を観測中」のスクリーンショットを撮り直す。
4. 見る側（iPad）とリプレイのスクリーンショット：見る側は撮る側とつながっていないと「いま」が出ず、リプレイは記録一覧かファイルを選ぶ操作が要る。今の起動引数だけでは撮れないので、見る側の作り物の表示（起動引数）か UI テストを足すかを決める。

## 6回目：英語版の言葉の決まり（docs だけ）

- **新しく作った**：`docs/wording-guide.en.md`（未追跡）。コード・ほかの docs には触れていない。コミットしていない。
- 中身：
  1. 2026-11-21 に決めたこと：イギリス英語、usual（baseline・normal は使わない）、名前か the person、Vocalised、Family note、Comfortable／Uncomfortable／Not sure、Practice mode、session、アプリの中で言語を切り替える（許可を求める文だけ iOS の言語）。
     記録に書く値を言語によらない名前にする案と、古い日本語の値との対応表（`pleasant`・`unpleasant`・`unsure`、`meal`・`repositioning`・`bathing_dressing`・`visitor`・`other`・`none`）。
  2. 使わない英語（detect・alert・abnormal・normal・monitor・pain・patient・subject・identified・verified・match／candidate〈人や声〉・baseline ほか）。`match` はファイル・記録の版の照合だけ使ってよい。
  3. 日本語のガイドの節の順の訳。動きの名前は smile・frown を避けた（Brow lowering、Mouth-corner raising ほか）。状態の1行は As usual、声は「Voice: closest to 〇〇 (for reference)」「Voice: unclear whose」、最初の画面・家族のメモ・許可を求める4つの文。
  4. 書き方（`(12 s)`、24時間、dB・Hz・°、日付は端末の地域、複数形は String Catalog、Sentence case）。
  5. 訳が決まっていない言葉の一覧（16件：話して記録／文字で記録、変化を観測中、口角を上げる、「（点）」、記録者・介助者、carer、家族の印の表示名、通知候補、左右の言い方、試すモードの指示〈smile／frown を指示の動詞に使うか〉、場面「姿勢を変える」、英語版の音声のメモの認識言語、session と record の使い分け など）。
- **6回目の続き（要確認のうち8件を決めた、docs だけ）**：`docs/wording-guide.en.md` の「1.1 決めたこと（2回目）」に移し、文書の中の訳の例をそろえた。
  - 話して記録／文字で記録 → Speak a note / Type a note
  - 変化を観測中 → Different from usual（As usual と対。observing・monitoring は使わない）
  - 動きの名前は -ing の名詞（Brow lowering・Eye narrowing・Mouth opening・Mouth-corner raising）、文は `Brow lowering, stronger than usual (12 s)`
  - 「（点）」→ (face points)（landmarks は使わない）
  - 記録者・介助者 → Carers
  - 試すモードの指示は短い日常の動詞（Do nothing / Draw your brows together / Smile / Turn your head to the side / Relax）。結果は `Different from usual: 4 of 5`。`Smile` は指示の動詞だけで、動きの名前には使わない
  - 記録中 12分 → In session · 12 min（Recording は使わない）
  - 音声のメモの認識言語はアプリの言語（英語なら en-GB の端末内認識、使えなければ文字入力）。**実装は AudioAnalyzer.swift:126 の変更で、Codex の作業が終わってから**
  - あわせて、使わない英語に `observing / observed`（状態として）・`recording`（session の意味で）・`landmarks` を足した。
  - 「1.1 記録に書く値」は「1.2」に番号を変えた。
  - 残りの要確認8件（介助者の単数・凡例、家族の印の表示名、手がかり、通知候補、左右の言い方、普段を確認中・声の普段、姿勢を変える、名前が無いときの本人）は 5章に残し、実装のとき（String Catalog に文を出すとき）に決める。
- **英語にする前に決めること**（コードの作業になる）：
  - 文をコードから String Catalog に出す。
  - 記録に書く値を英語の名前にする（読み込みは古い日本語の値も読む）。
  - 音声のメモの認識言語（今は `ja-JP` 固定、AudioAnalyzer.swift:126。Codex の作業中のファイル）。

## 5回目（15:34〜）：「一致」の例外・「声が出た」にそろえる・詳しい中身の設定を外す

- 始める前の確認：
  - 最近変わったファイルは、どれもこちらで変えたもの（Codex の最後は AnalysisModel.swift 11:58、AudioAnalyzer.swift 11/20 23:06 のまま）。
  - AnalysisModel.swift・AudioAnalyzer.swift・AudioTimeline.swift・XiaoReceiverClient.swift・FaceAnalyzer.swift・firmware・receiver には触れていない。
- コミット、プロセスの停止、実機へのインストールはしていない。

### 決めたこと（ユーザー）

1. 「一致しません」（ファイル・記録の版の照合）は残し、wording-guide に例外を書く。
2. 「発声候補」「声候補」は、画面では「声が出た」にそろえる。記録の中の名前は変えない。
3. 家族の印の「詳しい中身」の設定は、設定の画面から外す。前の記録の詳しい中身は今まで通り読む。
4. CaregiverStore の「声の登録済み・候補用」を直す。

### 変えたファイルと行

| ファイル | 行 | 内容 |
|---|---|---|
| `docs/wording-guide.md` | 28-30 | 1：例外「一致」。ファイル・記録の版の照合には使ってよい。人や声を見分ける意味では使わない |
| 同 | 52-56 | 2：「声が出た」節に、画面の名前・説明の文（「口の動きと声の高さで数えています。だれの声かは決めていません」）・記録の名前は変えないこと・リプレイの「声の近さ」の段 |
| 同 | 「例外：家族の印」の中 | 3：設定の「家族の印の詳しい中身」を外したこと。`mark_details` と `detail` を読むコードは残す |
| 同 | 216 | 3：「家族の印の詳しい中身」の節の見出しを「前の作り。今は画面に出さず、前の記録を読むときだけ使う」に |
| `ios/AbilityCam/DiffEngine.swift` | 391-393 | 2：`voiceOnLabel` を「発声候補（口元・F0）」→「声が出た」（表示の名前だけ。判定・キー `voice_on` はそのまま）。撮る側のデータのタブ（LivePages.swift:62）・見る側の行と時間の流れの凡例（ViewerView.swift:554・945）・リプレイの段の名前にも効く |
| `ios/AbilityCam/Replay.swift` | 453 | 2：当時保存した change の voice_on の名前を `DiffTarget.voiceOnLabel` に |
| 同 | 464 | 2：「当時保存した発声候補区間（口元・F0、話者未確認）」→「当時保存した『声が出た』の区間」 |
| `ios/AbilityCam/ReplayView.swift` | 115 | 2：「保存数値から再解析した発声候補 N区間（区間長合計）」→「保存した数値から数え直した『声が出た』 N区間（合計）」 |
| 同 | 413 | いちばん下の段の名前「声候補」→「**声の近さ**」。この段は「声が出た」ではなく話者の段（`ys[4]`、だれの声に近いか）なので、「声が出た」ではなくこの名前にした |
| 同 | 444 | 2：段の説明。「焦げ茶＝声が出た（口の動きと声の高さで数えています。だれの声かは決めておらず、普段とも比べません）」と、「声の近さ」の段の色の意味 |
| `ios/AbilityCam/ViewerView.swift` | 546・550・557 | 2：見る側の「声が出た」の行。「候補区間 N秒／候補区間なし」→「N秒／出ていない」、説明「口元・F0による候補。話者照合とは別。…」→「口の動きと声の高さで数えています。だれの声かは決めていません」 |
| `ios/AbilityCam/Person.swift` | 725-727 | 3：設定の人ごとの画面から「家族の印の詳しい中身」の項目と説明（「アプリが状態として判定したり…」）を外した |
| 同 | （消した） | 3：その項目からだけ開いていた `MarkDetailsEditor`（前の 768-814、説明「家族の印を押したあと…判定・表示には使いません…」を含む）。`Person.markDetails`・`markOptions`・`PersonStore.setMarkDetails`・`MarkDetails` と、記録のヘッダ `mark_details`（AnalysisModel が書く）・`mark` の `detail` を読むコード（Replay・ReplayView）は残した |
| `ios/AbilityCam/CaregiverStore.swift` | 64 | 4：「声の登録済み・候補用」→「声の登録済み（だれの声に近いかの参考用）」 |
| `ios/Tests/FamilyReplayTests.swift` | 40・41 | 2 の文に合わせた（Mac ではビルドできない。前からの理由） |

- 変えていない所：
  - `analysis/criteria.json:302` の `_note` に「発声候補」「検知」がある（レポート側の説明で、画面ではない）。
  - README の家族の印の詳しい中身の説明（v1.13 の節など）は、前の作りのまま。
  - AnalysisModel.swift:1710「観察対象者の声候補」ほかは「次にやること」1 のまま。

### テストとビルド（5回目）

- CaregiverRegistrationTests・SpeakerCandidateTests・VoiceOnDetectorTests（DiffEngine と一緒にビルド）・FamilyRecordTests・LiveFamilyNoteTests・AbilityRecordBundleTests・RoleAvailabilityTests：**通った**。
- FamilyReplayTests：文を直したが、Mac ではビルドできない（前からの理由）。
- シミュレーターのビルド：**成功**（作業用の複製）。警告は前からの1件（AnalysisModel.swift:1892）だけ。
- `git diff --check`：問題なし。
- スクリーンショットは今回は撮っていない（変えたのは見る側・リプレイ・設定の人ごとの画面の文で、今の起動引数では撮れない画面）。

### 4回目の 6 の一覧の、そのあと

- 「一致」（AbilityRecordBundle・History:264・SensorCaptureImport:191・ReplayView:887・1851）：例外として残す（決まり）。
- 「発声候補」「声候補」：画面からは無くなった。
- Person.swift:729・784：設定を外したので無くなった。ReplayView.swift:827「…カメラの判定や正解ラベルではありません」は、しないと言う文として残っている。
- CaregiverStore.swift:64：直した。
- 残りは AnalysisModel.swift の中だけ（「次にやること」1）。

---

## 4回目（15:24〜）：AnalysisModel に触らずに直せる残りを片付けた

- 始める前の確認：
  - Codex が最後に変えたのは、今も AnalysisModel.swift・AudioTimeline.swift（11:58）。重ならない。
  - AnalysisModel.swift・AudioAnalyzer.swift には触れていない。
- コミット、プロセスの停止、実機へのインストールはしていない。
- 起動中の「iPhone SE (3rd generation) AbilityCam」シミュレーターには触れていない。

### 変えたファイルと行

| ファイル | 行 | 内容 |
|---|---|---|
| `ios/AbilityCam/Theme.swift` | 43-51 | `Palette.speaker(_:)`：話者の色を1か所に（焦げ茶 #6B4E3D・青灰 #5B7FA6・灰 #7D848C）。撮る側・見る側・リプレイで使う |
| `ios/AbilityCam/SpeakerCandidate.swift` | 171-173 | `SpeakerCandidateDisplay.unknownVoiceText`（「声：だれに近いか分からない」）・`voiceText(name:)`（「声：〇〇に近い（参考）」） |
| `ios/AbilityCam/ContentView.swift` | 350・354・684・688・721・729-730 | 3回目の文と色を、上の2つを使う形に（見た目は同じ） |
| 同 | （消した） | 5：`liveFamilyNoteEntry`・`changeLogPanel`・`acquisitionSummary`・`pastMarksLine`と、それだけが使っていた `clockText`・`faceMotionClock`・`changeLogCard`・`faceAcquisitionStatus`・`audioAcquisitionStatus` |
| `ios/AbilityCam/ViewerView.swift` | 402・403・441 | 1：「デフォルト基準線」→「顔の普段」、「本人のデフォルト基準線」→「この人の顔の普段」 |
| 同 | 592 | 「普段との差は未判定です」→「普段とはまだ比べていません」（データのタブと同じ文） |
| 同 | 668-675 | 1：話者の表示を撮る側と同じに（「声：更新が止まっています」「声：観察していません」「声：だれに近いかは記録していません」「声：だれに近いか分からない」）。前は「現在の話者判定なし」「話者候補の解析なし」「不明・判定結果なし」 |
| 同 | 733-738 | 1：凡例「本人候補／登録介助者候補／不明・判定保留」→「記録している人／登録した介助者／だれに近いか分からない」、「直近の話者：」をやめて「声：…」 |
| 同 | 746-751 | 1：`currentSpeakerText`→「声：〇〇に近い（参考）」 |
| 同 | 782 | 名前が無いとき「本人候補」「不明」→「記録している人」「だれに近いか分からない」 |
| 同 | 788 | 1：色を `Palette.speaker`（前は青緑・紫・灰） |
| 同 | 808-809 | 1：変化の声の行「｜話者不明・判定保留」「｜〇〇（候補）」→ 撮る側と同じ |
| `ios/AbilityCam/Replay.swift` | 43-46 | 2：観察の要約「本人の声候補（既存判定）」「本人ではない候補（既存判定）」「話者不明」→「声：本人の声として数えた（声の高さと口の動き）」「声：本人以外の声として数えた（…）」「声：だれの声か分からない」 |
| 同 | 493-504 | 2：話者の行「本人の声候補」「登録介助者の声候補」「話者不明・判定保留」「当時保存した話者候補／判定保留結果」「判定方法不明」「候補表示で、識別精度は未検証です」→「声：〇〇に近い（参考）」「声：だれに近いか分からない」「当時保存した声の近さ（分からない）」「比べ方不明」「近さの参考で、正しさは確かめていません」 |
| `ios/AbilityCam/ReplayView.swift` | 536・543 | 家族のメモの線の青緑（teal）→ 濃紺の点線（ガイドの「家族の印＝濃紺の点線」） |
| 同 | 561 | 2：話者の段の色を `Palette.speaker` |
| 同 | 1017 | 「話者判定値」→「声の近さの値」 |
| 同 | 1104-1118 | 2：`replayEventLabel`：「声：記録している人に近い（参考）」「声：登録した介助者（プロフィールID …）に近い（参考）」に、登録した名前を入れる |
| 同 | 1315-1317 | 2：家族のメモの「閉じる」の赤み → 濃紺の文と薄い青灰の地 |
| 同 | 1370-1372 | 2：音声入力のボタンの赤・青緑 → 濃紺の文。入力中は薄い青灰の地、それ以外は白（アイコン pause／mic と文で分かる） |
| 同 | 1652 | 「話者候補は文字起こしの発言者確認ではありません」→「声の近さの表示は、文字起こしのだれが話したかを確かめたものではありません」 |
| `ios/AbilityCam/LivePages.swift` | 179・206・264・431 | 3：「未判定」「基準線未読込」「本人のデフォルト基準線」→「普段とはまだ比べていません」「顔の普段を読み込めていない」「この人の顔の普段」 |
| `ios/AbilityCam/Person.swift` | 365・368・389・391・395 | 3：顔の普段を登録できないときの理由（「デフォルト基準線」「特徴量」「互換性」をやめた）。この文は AnalysisModel の「…の登録が完了しませんでした：（理由）」の理由の部分に入る |
| 同 | 622・623 | 3：声の登録の見出し・説明（「候補表示用」「特徴量」「類似度による候補」「識別精度」→「だれの声に近いかの参考用」「声の特徴の数値」「似ている度合いから、だれの声に近いかを参考として出すだけ」） |
| 同 | 696 | 「保存基準」「一致する場合」→「保存した普段」「同じなら」 |
| `ios/AbilityCam/StartView.swift` | 114-370 の文字の色 | 4：`PersonStartView`（最初の画面）の文字を `ContentView.navy`（ダークでも濃紺のまま）→ `Palette.face`（ダークでは明るい色）。18か所と、介助者の欄の tint（:169）。白の地に固定している声の登録・顔スキャンの画面は濃紺のまま |
| `ios/Tests/FamilyReplayTests.swift` | 35・47-49 | 2 の文の変更に合わせた（このテストは Mac ではビルドできない。前からの理由） |

### 6：使わない言葉・信号の色が残っている所（画面のコード、コメントは除く）

- **信号の色**（`.red`・`.green`・`.orange`・`.teal`・`.purple` など）：**0件**。
- **使わない言葉**（判定・一致・識別・候補・基準線・特徴量・異常・検知・通常）：

| ファイル | 行 | 中身 | メモ |
|---|---|---|---|
| AnalysisModel.swift | 247・248・258・259・1264・1265・2243・2254・2868 | 基準線・特徴量 | 上の「次にやること」1 |
| 同 | 1509・1708・1709・1710・1711・1713 | 判定・一致・候補・識別（声の近さのテストの結果） | 同じ |
| 同 | 1858 | 「対象者が現在の観察対象と一致しません」（見る側から送ったメモを断る理由） | 同じ |
| AbilityRecordBundle.swift | 53・123・126・127・129・168・171・177 | 「一致しません」（書き出しの SHA-256・ID の照合の失敗） | ファイルが同じかどうかの事実で、人を見分ける話ではない。残してよいか決める |
| History.swift | 264 | 「原本が一致したため…」 | 同じ |
| SensorCaptureImport.swift | 191 | 「BLE原本とJSONLのframe情報が一致しません」 | 同じ |
| ReplayView.swift | 887・1851 | 「確認状況不明（確認情報と記録版が一致しません）」 | 同じ（記録の版） |
| CaregiverStore.swift | 64 | 「声の登録済み・候補用」 | 声の近さの言い方にする |
| DiffEngine.swift | 391 | 「発声候補（口元・F0）」 | 「声が出た」（voice_on）のもとの言い方。決め直す |
| Replay.swift | 453・464 | 「発声候補（口元・F0、話者未確認）」「当時保存した発声候補区間」 | 同じ |
| ReplayView.swift | 115・413・444 | 「発声候補」「声候補」（リプレイの段の名前と説明） | 同じ |
| ViewerView.swift | 550・557 | 「候補区間」「口元・F0による候補。話者照合とは別」 | 同じ |
| Person.swift | 729・784 | 「アプリが状態として判定したり…しません」 | 判定しないと言う文。ただし家族の印の「詳しい中身」の設定で、印のボタンはもう無い。設定を残すかを決める |
| ReplayView.swift | 827 | 「…カメラの判定や正解ラベルではありません」 | 同じく、しないと言う文 |

### スクリーンショット

`/private/tmp/claude-501/-Users-natsuki-ability-camera/73c91e03-7170-49d6-9f6c-e0637e1cfc40/scratchpad/shots2/`
- `start_1person_{light,dark}.png`：ダークモードで「記録者・介助者」の見出しと説明が明るい色になり、読める。
- `now_diff_{light,dark}.png`
- 見る側とリプレイは撮れていない（上の「次にやること」4）。

### テストとビルド（4回目）

- SpeakerCandidateTests・FamilyRecordTests・LiveFamilyNoteTests・AbilityRecordBundleTests・RoleAvailabilityTests：**通った**。
- FamilyReplayTests：期待する文を直したが、Mac ではビルドできない（前からの理由）。
- シミュレーターのビルド：**成功**（作業用の複製。最後の変更のあとにもう一度）。警告は前からの1件（AnalysisModel.swift:1892）だけ。
- `git diff --check`：問題なし。

---

## 3回目（15:12〜）：画面の文と色を wording-guide に合わせた

- 始める前の確認：
  - Codex が最後に変えたのは、今も AnalysisModel.swift・AudioTimeline.swift（11:58）。今回のファイルとは重ならない。
  - **AnalysisModel.swift・AudioAnalyzer.swift には触れていない**。そのため、AnalysisModel の中の文（下の「残り」）は直していない。
- コミット、プロセスの停止、実機へのインストールはしていない。
- 起動中のシミュレーター「iPhone SE (3rd generation) AbilityCam」には触れず、別の iPhone 17 を起動して撮り、終わったら止めた。

### 変えたファイルと行

| ファイル | 行 | 内容 |
|---|---|---|
| `ios/AbilityCam/ContentView.swift` | 221-232、253-263 | 1・2：状態の1行。「通常」→「**いつも通り**」。緑（`normalGreen`・`normalTint`）をやめ、文は濃紺、地は薄い青灰、アイコンで分ける（いつも通り `equal.circle`／変化を観測中 `arrow.up.arrow.down.circle`／普段 `hourglass`／顔 `face.dashed`／カメラ `video.slash`）。ほかの状態の文はガイドの使わない語に当たらないので、そのまま |
| 同 | 479-480、502-504 | 2：場面と保存の知らせの赤をやめ、濃紺と `exclamationmark.circle`（失敗）・`info.circle`（ほか） |
| 同 | 551 | 青灰 `slate`（#4F5B6B）を足し、`normalGreen`・`normalTint` を消した |
| 同 | 64 | 4：「音量の推移」の説明（色の意味と「正しさは確かめていません」。前は「話者候補」「識別精度」「話者判定区間」） |
| 同 | 417・421 | 4：変化のカードの声の行「｜声：だれに近いか分からない」「｜声：〇〇に近い（参考）」（前は「｜話者不明」「｜〇〇（候補）」） |
| 同 | 753-756 | 顔の絵の違いの光を、システムのオレンジ → ガイドのアンバー #E69F00 |
| 同 | 783-826 | 4：「マイク入力」の帯の話者の表示を「声：〇〇に近い（参考）」「声：だれに近いか分からない」ほかに（前は「話者：〇〇・一致候補（精度未検証）」「（登録介助者・一致候補）」「不明」「更新停止・現在の判定なし」など） |
| 同 | 864-875 | 2：音の棒の色。オレンジ・紫・青緑 → 焦げ茶（記録している人）・青灰（介助者）・灰（分からない） |
| 同 | （消した） | 5：使っていない `marks`・`markColor`・`markDetailChips`・`scenes`（前の 670-753）。4：同じく使っていない `LiveObservationPanel` の `voiceSummary`・`audioHistory`・`candidateLegend`・`candidateColor`・`speakerStatus`・`currentDBFS`・`currentSubjectPitch`・`latestUsableSpeakerInterval`・`candidateText` と、それだけが使っていた `AudioLevelChart`（「本人候補」「判定保留」「一致候補」が残っていた所。**指示の一覧の外なので確認してほしい**） |
| `ios/AbilityCam/SpeakerCandidate.swift` | 164-167 | 4：`SpeakerCandidateDisplay.label` が「〇〇（本人候補）」→「〇〇」、名前が無いとき「本人候補」→「記録している人」、unknown「不明」→「だれに近いか分からない」（リプレイの話者の段の名前にも効く） |
| `ios/AbilityCam/StartView.swift` | 144・160 | 3・4：「話者識別」→「だれの声に近いか」 |
| 同 | 185・451 | 4：「候補」→「近い人」、「精度未検証」→「参考（正しさは確かめていません）」 |
| 同 | 199-201・475-477 | 4：近さのテストの結果「一致候補／別候補／判定保留」→「登録した声に近い（参考）／別の人の声に近い（参考）／だれに近いか分からない」 |
| 同 | 271 | 「話者判定」→「声の近さ」 |
| 同 | 395・406・438・444 | 3：声の登録の説明（「特徴量」「原音声」「識別テスト」「照合」「判定材料」をやめた） |
| 同 | 521-529 | 3：「デフォルト顔基準線」→「顔の普段」。2：未登録・使えないときのオレンジ → 濃紺 |
| 同 | 563 | 3：「初期顔スキャン」「表情特徴量」「デフォルト基準線」→「初めの顔スキャン」「表情の数値」「顔の普段（いつもの範囲）」 |
| 同 | 588-591・606 | 2：失敗の赤 → 濃紺と `exclamationmark.circle` |
| 同 | 645-648 | 3：「基準線なしで観察」→「普段なしで観察」、「基準線を保存中…」→「普段を保存中…」 |
| `ios/AbilityCam/ViewerView.swift` | 1016-1018 | 2：家族のメモの未送信のオレンジ → 濃紺と `arrow.up.circle`／`exclamationmark.circle` |
| 同 | 1083-1088 | 2：場面の送信結果の緑・赤 → 濃紺と `checkmark.circle`／`exclamationmark.circle`／`arrow.up.circle` |
| 同 | 1204・1209 | 2：見る側のメモの画面のオレンジ・緑 → 濃紺（アイコンは前から） |
| `docs/wording-guide.md` | 5-7、50-63、82-110、114-145、229・270-276・294 | 6：今の作りの節を足した（記録中の画面：今の作り、「観察」という言葉〈仮・後で決め直す・英語は session〉、最初の画面に増えたもの、だれの声か〈画面に出す・「〇〇に近い（参考）」〉、色）。前の作りの節は「前の作り、663ddfe 時点」と書いて残した |
| `docs/research-expressions.md` | 全体 | 7：`git show 663ddfe:docs/research-expressions.md` の内容をそのまま書いた（未追跡） |
| `docs/speaker-plan.md` | 全体、4、144-163 | 7：同じく 663ddfe から書き、「2026-11-21：画面に出すことにした」の節を足した（未追跡） |
| `README.md` | 63・133 | 8：見る側「何も保存しない」→ AbilityCamApp.swift:18 と同じ内容 |

- `docs/screenshots/` は戻していない。

### スクリーンショット（作業用の場所、リポジトリには入れていない）

`/private/tmp/claude-501/-Users-natsuki-ability-camera/73c91e03-7170-49d6-9f6c-e0637e1cfc40/scratchpad/shots/`
- `start_1person_{light,dark}.png`（`-role camera -uiPreviewStart -previewPeople 1`）
- `now_diff_{light,dark}.png`（`-role camera -uiPreview -liveTab now`）
- `now_calm_{light,dark}.png`（同じく `-previewCalm`）

見て分かったこと：
- **見た目の確認用の起動（`-uiPreview`）では、状態の1行が「顔を確認できません」になる。** 作り物の値に顔の解析の時刻が入らないため。「いつも通り」「変化を観測中」の見た目は撮れていない。
  - 直すのは AnalysisModel.swift の `fillPreview`（Codex の作業中なので触っていない）。
  - そのため、diff と calm は同じ画面になった。
- 撮る側の「いま」は、ダークモードでも白い地のまま（作りどおり）。
- **最初の画面のダークモードで、「記録者・介助者」の見出しと説明が、黒の地に濃紺で読みにくい**（前からある。StartView の介助者の欄が、ダークで色を替えない `ContentView.navy` を使っている）。今回は直していない。
- 最初の画面のいちばん下に「映像と音声は保存しません。家族のメモは文字で残します」が出ている。

### テストとビルド（3回目）

- SpeakerCandidateTests・FamilyRecordTests・LiveFamilyNoteTests・AbilityRecordBundleTests・RoleAvailabilityTests：**通った**。
- シミュレーターのビルド：**成功**（作業用の複製、最後の変更のあとにもう一度）。警告は前からの1件（AnalysisModel.swift:1892）だけ。
- `git diff --check`：問題なし。

### 残り（直していない。次に決める）

- **AnalysisModel.swift の中の文**（Codex の作業中のため）：
  - 「初期顔スキャンとデフォルト基準線を保存しました」（:247・:258）
  - 「デフォルト顔基準線の登録が完了しませんでした」（:248・:259）
  - 「デフォルト基準線を維持して比較中」（:1264-1265）
  - :2243・:2254・:2868 の基準線の文
  - 「不明（判定保留）」（:1708）
  - StartView.swift:589 は「登録が完了しません」の文字で失敗を見分けているので、AnalysisModel の文を変えるときは一緒に直す。
- **見る側の話者の表示**：`currentSpeakerText`（:745-753）、凡例「本人候補」「登録介助者候補」「不明・判定保留」（:734-736）、色（:791）、「｜話者不明・判定保留」（:815）。
- **見る側の数字の「デフォルト基準線」**：ViewerView.swift:402・403・441。
- **リプレイ**：話者の段の色（ReplayView.swift:562）、「話者不明・判定保留」（Replay.swift:495-498）、家族のメモの画面の赤み（ReplayView.swift:1316-1376）。
- **データのタブ**：「基準線未読込」（LivePages.swift:206・264）、「本人のデフォルト基準線」（LivePages.swift:431）。
- **設定の人ごとの画面**：Person.swift:365・368・389-395（基準線・特徴量）、:623（「類似度による候補」「識別精度」）。
- **ContentView.swift の、どこからも呼ばれていない View**：`liveFamilyNoteEntry`・`changeLogPanel`・`acquisitionSummary`・`pastMarksLine`（消すかは後で）。
- 最初の画面のダークモードの「記録者・介助者」の色（上）。

---

## 2回目（15:05〜）：wording-guide を戻した・見る側の「何も保存しません」を直した

- 始める前の確認：
  - Codex が最後に変えたのは、今も AnalysisModel.swift・AudioTimeline.swift（11:55〜11:58）。
  - 今回触ったファイルとは重ならない。AnalysisModel.swift・AudioAnalyzer.swift には触れていない。
- コミット、プロセスの停止、実機へのインストールはしていない。

### 変えたファイルと行

| ファイル | 行 | 内容 |
|---|---|---|
| `docs/wording-guide.md`（新しく置いた、git では未追跡） | 全体 | `git show 663ddfe:docs/wording-guide.md` の内容をそのまま書いた（checkout・restore はしていない）。その上で下を直した |
| 同 | 5-7 | 戻したことと、直したのは a〜d だけであることの注記 |
| 同 | 26-27 | d：「検知」は機器の状態にも使わない。使う所が無いので例外は作らない |
| 同 | 72 | c：最初の画面の文を「映像と音声は保存しません。家族のメモは文字で残します」に |
| 同 | 121-129 | a：快／不快／分からないのボタンは外し、家族のメモに置き換えた。印はメモの補足「家族の印（任意・家族の解釈）」としてだけ残る。本人の状態として判定・表示しない決まりはそのまま |
| 同 | 131-143 | b：家族のメモ（気づき）の主な文と、残すもの（確認・修正した文だけ。認識の原文は検証用の設定のときだけ） |
| 同 | 145-157 | c：保存と送信の文（最初の画面・許可を求める文4つ・XIAO・見る側の役割の説明・「記録を見る」の説明） |
| `ios/AbilityCam/AbilityCamApp.swift` | 18 | 見る側の役割の説明「…その場で見ます（記録は保存しません。送れていない家族のメモの文字だけ、送れるまでこの端末に一時保存します）」 |
| `ios/AbilityCam/History.swift` | 174 | 見る側の「記録を見る」の説明。前は「この端末には保存されず」だったが、受け取った `.abilityrecord` は一時フォルダに取り出し（AbilityRecordBundle.swift:134-146。重なったとき以外は消さない）、リプレイで足した家族のメモは開いた記録の隣に保存する（README.md:368 も同じ）ので、そのことを書いた |

- README.md:11（「wording-guide が正」）は変えていない。
- 見る側の画面で、ほかに同じ意味の文は無かった。ViewerView.swift:390「映像（表示するだけで保存しません）」・:72「時間の流れはこの端末のメモリに最長15分表示します…」は事実に合っている。
- README.md:63「見る側：何も保存しない」・:133「見る側（Mac・iPad）：何も保存しないので…」も、同じく今の動きと合っていない（README は今回の対象外として変えていない）。

### 1-e：ガイドの説明が古くなっている所（直していない。直すかは後で決める）

| ガイドの場所 | ガイドの説明 | 今の作り |
|---|---|---|
| 「記録中の画面：『いま』と『データ』」（v1.11.3）・「『いま』の作り直し（v1.14）」 | 真ん中に「いまの状態」のカード（顔のイラスト、largeTitle で「いつも通りです」／「眉を寄せる動きが強い（4秒）」）、映像はカードの角の窓（ドラッグで四隅）、家族の印 80pt・詳しく（任意）・場面3列のグリッド | ContentView.swift:30-50。topBar → 場面のプルダウン（`sceneEntry`）→ いま／データの切り替え（`tabSelector`）→ ViewersBar → `LiveObservationPanel`（顔の絵か映像、「基準：保存／今日」、声の話者・本人候補の高さ）→ `AudioWaveBand`（音量の推移）→ `nowControls`（状態の1行と変化のカード、メモのボタン）→ `liveFooter`。`NowCard` は無く、「いつも通りです」はコードのどこにも無い |
| 同 | 違いが無いときは「いつも通りです」 | `nowControls` の状態の1行は「通常」「変化を観測中」「普段を確認中」「普段との差を確認できません」「顔を確認できません」「確認できません」（ContentView.swift:250-258） |
| 「場面のボタンを押したとき（v1.16）」 | 「場面を記録しました：食事（13:42:05）」、3列のグリッド | 撮る側はプルダウン（「場面」「選択」「場面なし」、ContentView.swift:460-480）、知らせは「保存中：場面：〇〇」（AnalysisModel.swift:1799）。見る側は「現在の場面」のカード（ViewerView.swift:1053-1093） |
| 「家族の印の詳しい中身（v1.13）」 | 快・不快のあと10秒「詳しく（任意）」、見る側でも押せる | ボタンを外したので出ない（ContentView.swift の `markDetailChips` は残っているが、どこからも呼ばれていない） |
| 「記録する人（v1.11）」 | 記録中の画面の上を押すと「記録を終えますか？」（記録を終える／続ける） | サイドバーの「観察を終了」→「観察を終了しますか？」（AppShell.swift:162・214）。画面に「観察」（観察中・観察記録・観察を開始）が増え、ガイドの「記録」と言い方が分かれている |
| 「だれの声か（話者の区別、v1.10）」 | 画面には出さない。出すときは「〇〇の声（4秒）」「だれの声か分からない声」。「本人と判定」「一致率」と書かない | 「いま」に出している：「話者：」「本人候補」「登録介助者候補」「判定保留・不明」「〇〇・一致候補（精度未検証）」（ContentView.swift:856-973）。「判定」「一致」がガイドの決まりとぶつかる |
| 「5. 色」（赤・黄・緑を使わない） | 赤と信号の色は使わない | 状態の「通常」を緑（`normalGreen` #275B36、ContentView.swift:221-230）。失敗の文を `.red`（ContentView.swift:475・497、StartView.swift:589・604）。見る側の送信結果を緑・赤（ViewerView.swift:1084）。話者候補の色にオレンジ（ContentView.swift:1090）。使っていない `markColor` にも赤・緑（:698-700） |
| 最初の画面（v1.11.1） | 「だれを記録しますか」と人のボタン・カメラ・保存しない文 | 介助者の登録（`caregiverSection`）・初期顔スキャン（30秒）・声の登録の説明が増えた。「デフォルト基準線」「表情特徴量」「特徴量」のような言い方が、ガイドに無い（StartView.swift:395・563） |
| 見る側 | 家族の印のボタン・「詳しく（任意）」 | 外れ、家族のメモ（話して記録／文字で記録）と「現在の場面」のカードに |
| 参照しているファイル | `docs/screenshots/…`・`docs/research-expressions.md`・`docs/speaker-plan.md` | どれも今の作業ツリーに無い（deb6d4d で消えている） |

### テストとビルド（2回目）

- FamilyRecordTests・LiveFamilyNoteTests・AbilityRecordBundleTests・RoleAvailabilityTests：**通った**。変えた文字列を確かめるテストは無い。
- シミュレーターのビルド：**成功**（`ios` を作業用の場所に複製し、別の DerivedData で）。警告は前からの1件だけ（AnalysisModel.swift:1892）。
- `git diff --check`：問題なし。

---

## 1回目（14:46〜）：家族のメモまわりの小さな修正

- ブランチ `feat/v0-receiver`。ブランチは作らず、既存の未コミット差分を残したまま。**コミットはしていない。**
- 始める前の確認：
  - Codex は今日 11:55〜11:58 に AnalysisModel.swift と AudioTimeline.swift を変えている。
  - 14:25 ごろから、受信器（server.py）と iPhone のコンソールが新しく動いている。
  - そのため、**AnalysisModel.swift・AudioAnalyzer.swift・AudioTimeline.swift には触れていない。**
  - 見る側から届くメモも `FamilyRecordFile.save` を通るので、そこで原文を外している（AnalysisModel を変えずに済む）。
- プロセスの停止、実機へのインストールはしていない。

## 変えたファイルと行（今回の分だけ）

| ファイル | 行 | 内容 |
|---|---|---|
| `ios/AbilityCam/FamilyRecord.swift` | 465-493 | `FamilyTranscriptPolicy`（UserDefaults `familyNoteKeepRecognitionOriginal`、初めは false）と、`FamilyVoiceTranscription.forStorage`・`FamilyRecord.forStorage`。オフなら originalText を外す。すでに保存した同じ記録の同じ入力（session id）の originalText は、保存されたままにする |
| 同 | 528-535 | `FamilyNoteDraftStore.save` に `keepRecognitionOriginal`（下書きにも原文を入れない） |
| 同 | 595-603 | `FamilyRecordFile.save` に `keepRecognitionOriginal`。保存する1件だけを `forStorage` にする（ほかの行は書き換えない） |
| 同 | 657-658 | 家族のメモのファイルの書き込みに `.completeFileProtectionUnlessOpen`（下書きと同じ） |
| `ios/AbilityCam/ReplayView.swift` | 1520-1522 | 閉じる前の「保存していない入力があります」の比べを、保存する形（原文を外したもの）で行う（保存したあとに、毎回この確認が出ないように） |
| 同 | 1974-1977 | 「マイク入力を検知中」を消した。音があるときは文を出さない（高さを保つため空白、読み上げもしない）。音が無いときは「話すと波形が反応します」のまま |
| `ios/AbilityCam/ViewerView.swift` | 1275-1279 | 見る側から送る `voiceTranscription` の原文を外す（送るもの・`viewer-pending-family-notes.json` の両方に入らない） |
| `ios/AbilityCam/AbilityCamApp.swift` | 94 | `@AppStorage(FamilyTranscriptPolicy.keepOriginalKey)` |
| 同 | 171-173 | 設定の「確かめる用の設定」に、トグル「認識の原文を残す（検証用）」と説明。撮る側の設定だけに出る（`if link != nil` の中）。見る側はいつもオフ |
| `ios/AbilityCam/StartView.swift` | 50 | 「映像と音声は保存しません。家族のメモは文字で残します」 |
| `ios/project.yml` | 34 | カメラの許可を求める文：「映像は保存せず、インターネットには送りません。設定でオンにしたときだけ、近くの見る側の端末に小さな映像を送ります。」 |
| 同 | 37 | ローカルネットワークの許可を求める文：見る側への送信と、XIAO の受け取りの両方を書き、「映像は設定でオンにしたときだけ送り、音声は送りません。インターネットは使いません。」 |
| `README.md` | 16-19 | 「インターネットには送らない」にし、外に出るもの（見る側・XIAO）と家族のメモの扱いを足した |
| `ios/Tests/FamilyRecordTests.swift` | 73-75、97-100、119 | 原文が残る前提の確かめを、残らない前提に直した |
| 同 | 155、159-250 | 新しいテスト `recognitionOriginalPolicy`（下に内容） |

- `ios/AbilityCam/Info.plist` は project.yml から作られるファイルで、git の外（.gitignore:25）。今は前の文のままなので、`xcodegen generate` で作り直すまで、アプリには前の許可の文が出る。触っていない。
- `docs/wording-guide.md` は今の作業ツリーに無い（コミット deb6d4d で消えている。README:11 は今も「文言のルールは wording-guide が正」と書いている）。今回は反映していない（下の「決めてほしいこと」）。

## 1. 「検知」

- 家族のメモの画面：ReplayView.swift の「マイク入力を検知中」を消した。
- ほかに残っているのは `README.md:26`「医療機器にはしない。『気持ちが分かる』『痛みを検知』とは言わない」だけ。これは使わない言い方の例で、機器の状態を言っているのではない。
- 「機器の状態には『検知』を使ってよい」という例外は、使う所が無くなったので、今は要らない。

## 2. 認識の原文（originalText）

- **初め（オフ）**：家族のメモのファイル・下書き・見る側から送るものに、originalText を入れない。
  - 残るもの：家族が確認・修正した文（`prompt`、`voiceTranscription.savedText`）、入力の情報（id・`startedAtMs`・`endedAtMs`・`status`・`inputMethod`・`recognitionMethod`・`locale`・`operatingSystemVersion`）。
- **オン（設定の「確かめる用の設定」→「認識の原文を残す（検証用）」）**：今まで通り残す。オンにしてから保存したメモにだけ効く。
- **すでに保存した記録**：
  - 読むだけでは書き換えない。
  - 前から原文つきで保存してある記録を直して保存したときも、前の入力の原文はそのまま残る（`history` の前の版にも残る）。新しく足した入力の原文だけを残さない。
- 画面の中（メモリ）では、保存する前の確認のため、「認識された案の原文」の欄に原文が出るのは今まで通り。ファイルには書かない。
- 見る側でアプリを更新する前に、まだ届いていなかったメモには原文が入っている。届いたあと、iPhone が保存するときに外す（iPhone の設定がオフなら）。

## 3. ファイルの保護

| ファイル | 今の保護 |
|---|---|
| `<記録名>.jsonl.family.jsonl`（家族のメモ） | **今回から** `completeFileProtectionUnlessOpen`（FamilyRecord.swift:658） |
| `family-note-drafts.json`・`viewer-pending-family-notes.json` | 前から `completeFileProtectionUnlessOpen` |
| 観察の記録 `.jsonl` 本体 | **指定なし**。SessionLogger.swift:290 の `FileManager.createFile(atPath:contents:nil)`（attributes なし）→ アプリの初めの値 `completeUntilFirstUserAuthentication`（entitlement で変えていない） |
| `sessions.jsonl` | **指定なし**。Session.swift:152 の `createFile`（attributes なし）。追記は FileHandle |
| ほかの指定なし | 書き出しを読み込むときの記録・家族のメモ（AbilityRecordBundle.swift:140・142）、MarkDetail.swift:77、ReplayView.swift:165。どれも `.atomic` だけ |
| 参考 | CaregiverStore.swift:204・268 は `.completeFileProtection` |

- 気をつける点：
  - project.yml で `UIFileSharingEnabled`・`LSSupportsOpeningDocumentsInPlace` が true。Documents の記録と家族のメモは、ロックを解いた端末の「ファイル」アプリや、Mac の Finder から見える。保護は、ロック中の端末を守るもので、これを隠すものではない。
  - `completeFileProtectionUnlessOpen` にしたので、端末がロックされてから約10秒たつと、家族のメモのファイルは読めない。
    - 記録を終えるとき（裏に回ったとき）に、AnalysisModel の finalize が家族のメモの数を読んでいる（`FamilyRecordFile.load`）。
    - ロックの直後なら読めるが、遅れると数が抜けうる（実機で未確認）。
- 記録本体と sessions.jsonl を直すかは、報告を見て決める（今回は直していない）。

## 4. 通信の範囲（コードで確かめたこと）

- **見る側（iPad・Mac）**：
  - `MultipeerConnectivity`（Link.swift:2、`MCSession(... encryptionPreference: .required)` :297・:389・:794）。サービスは `_abilitycam._tcp/_udp`。
  - 近くの端末どうしの直接の通信（同じ Wi-Fi、または端末どうしの Wi-Fi・Bluetooth）で、インターネットには出ない。**同じ Wi-Fi でなくてもつながることがある**ので、「同じ Wi-Fi の中の端末だけ」とは書かず、「近くの端末」とした。
  - 送るもの：顔の絵・数値・家族の印と場面・家族のメモの文字。映像は「見る側に映像も送る」がオンのときだけ（480px、毎秒5コマまで）。音声は送らない。
- **XIAO（試作）**：
  - XIAO → Mac：ファームウェアが `http://RECEIVER_HOST:RECEIVER_PORT` に POST する（xiao-cam.ino:195）。
  - Mac の受信器（receiver/server.py）は、初めの値で `0.0.0.0` で待ち受ける（:246、すべてのネットワークの口）。
  - iPhone → Mac：設定に入れた IP の `:8080/v0/stream` に、**暗号化していない HTTP** で取りに行く（XiaoReceiverClient.swift:43-53）。
  - **アプリは、その IP が同じ Wi-Fi の中かどうかを確かめていない**（ATS は IP アドレスあての通信には効かない）。同じ Wi-Fi の Mac で使う前提で、そう書いた。
  - 保存はしない（どこもメモリの中だけ）。
- AbilityCamApp.swift:131（XIAO の設定の説明「同じWi-Fi上のMac受信器から…メモリ内だけで処理し保存しません」）は事実に合っているので変えていない。HTTP で暗号化していないことは README:18 にだけ書いた。
- 変えていないが、合っていない文：`AbilityCamApp.swift:18` 見る側の「何も保存しません」。見る側は、まだ届いていないメモの文字を `viewer-pending-family-notes.json` に一時保存している。

## テストとビルド

- `ios/Tests/FamilyRecordTests.swift`：**通った**。足した確かめ：
  - オフ：ファイルに `originalText` の文字が無い。直した文・入力の時刻・方法・言語・OS の版は残る。
  - オン：残る。オフのメモを保存しても、オンで残した行は書き換えない。
  - 原文つきの古い記録を直したとき：前の入力の原文は残り、新しく足した入力の原文は残らない。
  - 変えずに保存し直しても版が上がらない。
  - 下書きもオフなら原文なし、オンなら残る。
  - 見る側から送る形（`forStorage`）の JSON に `originalText` が無い。
  - 古い記録（原文つきの音声メモ・文字のメモ）が読め、読んでもファイルが変わらない。
- `ios/Tests/LiveFamilyNoteTests.swift`・`ios/Tests/AbilityRecordBundleTests.swift`：**通った**。書き出しのテストは原文つきの家族のメモをそのまま入れていて、古い記録が今まで通り書き出し・読み込みできることを確かめている。
- `ios/Tests/FamilyReplayTests.swift`：**Mac ではビルドできない**（今回の変更の前から）。Replay.swift → FaceSketch.swift → FaceMesh.swift が MediaPipeTasksVision を import するため。analysis の check_app.py と同じ理由。
- 動かし方（リポジトリの直下）：

  ```sh
  swiftc -o /tmp/FamilyRecordTests ios/Tests/FamilyRecordTests.swift ios/AbilityCam/FamilyRecord.swift && /tmp/FamilyRecordTests
  swiftc -o /tmp/LiveFamilyNoteTests ios/Tests/LiveFamilyNoteTests.swift ios/AbilityCam/FamilyRecord.swift && /tmp/LiveFamilyNoteTests
  swiftc -o /tmp/AbilityRecordBundleTests ios/Tests/AbilityRecordBundleTests.swift ios/AbilityCam/FamilyRecord.swift ios/AbilityCam/AbilityRecordBundle.swift && /tmp/AbilityRecordBundleTests
  ```

- シミュレーターのビルド：**成功**。
  - Codex のビルドとぶつからないように、`ios` を作業用の場所に複製し、別の DerivedData で `generic/platform=iOS Simulator` をビルドした。共有の project.pbxproj には、AudioTimeline.swift・AudioMeasure.swift がもう入っていた。
  - 警告は前からの1件だけ（AnalysisModel.swift:1892、FamilyRecord の Sendable。Codex の変更で行がずれた）。
- `git diff --check`：問題なし。
- **確かめていないこと**：
  - 実機で、音声でメモを残して保存し、ファイルを見ること。
  - シミュレーターでは端末内の音声認識と記録の開始が使えないので、保存のところ（`FamilyRecordFile.save`）をテストで確かめた。
  - 実機で確かめる手順：
    1. 設定オフのまま「話して記録」→ 保存し、`Documents/<記録名>.jsonl.family.jsonl` に `originalText` が無いことを見る。
    2. 設定をオンにしてもう1件保存し、その行にだけ有ることを見る。
    3. 見る側からも1件送り、同じことを見る。

## 決めてほしいこと（2回目の時点）

1. ~~wording-guide を戻すか~~ → 2回目で戻した。
2. 観察の記録 `.jsonl` 本体と `sessions.jsonl` にも保護を付けるか（付けるなら、記録中・裏に回ったときの書き込みに気をつける。記録本体は開いたままの FileHandle で追記するので `completeUnlessOpen` が合う）。家族のメモの保護を実機で確かめた結果（上の「次の人への注意」1）を見てから。
3. ~~見る側の「何も保存しません」~~ → 2回目で直した。README.md:63・:133 の同じ文は残っている。
4. Info.plist の作り直し → 上の「次の人への注意」2。
5. 1-e の一覧（ガイドの古い説明）を、どこまで直すか。
