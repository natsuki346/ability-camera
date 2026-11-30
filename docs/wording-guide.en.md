# 英語版の言葉と色の決まり（wording-guide.en）

英語版（English UI）の画面・許可を求める文・レポートの英語は、この決まりに従う。日本語の [`wording-guide.md`](wording-guide.md) の英語版にあたる。
**日本語の決まりがいちばん上**：状態の名前を付けない・事実だけ・本人を主語にしない・良い／悪いを付けない。訳がこれとぶつかるときは、自然な英語より決まりを取る。
色の決まりは日本語版の「5. 色」と同じ（言語で変えない）。

- 2026-11-21 作成。コードはまだ英語に対応していない（文は日本語でコードに直接書かれている）。この文書は訳の決まりと、訳す前に決めることの一覧。
- 「要確認」と書いた訳は、候補を並べただけで、まだ決めていない。使う前に決める（いちばん下の一覧）。
- 2026-11-21（2回目）：要確認のうち8件を決め、「1.1 決めたこと（2回目）」に移した。文書の中の訳の例もそれにそろえた。残りの8件は実装のときに決める。

## 1. 決めたこと（2026-11-21）

| 項目 | 決まり |
|---|---|
| 綴り | **イギリス英語**：colour, recognise, vocalised, behaviour, centre, organise, programme（予定の意味のとき）, licence（名詞） |
| 「いつも」「普段」 | **usual**。データのタブも含めて同じ。`baseline` は使わない。`normal` も使わない。例：As usual / stronger than usual / Usual range / Today's usual / Saved usual |
| 本人 | **登録した名前（ニックネーム）**。名前を出せない所だけ **the person**。`patient`・`subject`・`user` は使わない |
| 声が出た | **Vocalised**。例：`Vocalised (2 s)` |
| 家族のメモ | **Family note** |
| 家族の印（メモの補足の任意の解釈） | **Comfortable / Uncomfortable / Not sure**。見出しは「家族の解釈」と分かる形（下の 3.8） |
| 試すモード | **Practice mode** |
| 観察 | **session**：`Start session` / `In session` / `End session` |
| 言語の切り替え | アプリの中のボタンで、その場で切り替える。**許可を求める文（Info.plist）だけは iOS の言語設定に従う**（iOS の決まりのため） |
| 記録（JSONL）に書く値 | **言語によらない英語の名前**で書き、画面で訳す。古い日本語の値は対応表で読む（下の 1.2） |

### 1.1 決めたこと（2回目、2026-11-21）

| 項目 | 決まり |
|---|---|
| 話して記録／文字で記録 | **Speak a note** / **Type a note** |
| 変化を観測中（状態の1行） | **Different from usual**（`As usual` と対にする。`observing`・`monitoring` は使わない） |
| 動きの名前 | **-ing の名詞にそろえる**：Brow lowering・Eye narrowing・Mouth opening・Mouth-corner raising など。文の形は `Brow lowering, stronger than usual (12 s)` |
| 「（点）」の指標 | **(face points)**（`landmarks` は使わない）。例：`Brow–eye distance (face points)` |
| 記録者・介助者 | **Carers** |
| 試すモードの指示 | **短い日常の動詞**：Do nothing / Draw your brows together / Smile / Turn your head to the side / Relax（`Return to normal` は使わない）。指示は動きを頼むだけで、本人の状態は言わない。結果は数だけ：`Different from usual: 4 of 5` |
| 記録中 12分 | **In session · 12 min**（`Recording` は録画・録音に聞こえるので使わない） |
| 音声のメモの認識言語 | **アプリの言語に合わせる**。英語なら `en-GB` の端末内認識。端末で使えなければ、今と同じく文字入力に回す。**実装は AudioAnalyzer.swift:126（今は `ja-JP` 固定）の変更なので、Codex の作業が終わってから行う** |

### 1.2 記録に書く値の名前（案。コードはまだ）

- 今は、家族の印・場面などが日本語のまま記録の `value` に入っている（例 `"kind":"mark","value":"不快"`、`"kind":"scene","value":"食事"`）。
- 英語版では、**新しく書く値を下の名前にし、画面で訳す**。古い記録の日本語の値は、この対応表で同じ名前として読む（書き換えない）。
- 記録のキー（`voice_on`・`eyes_closed`・`co_change` など）は今も英語なので変えない。

| 種類 | 記録の名前（新） | 古い値（日本語） | 日本語の画面 | 英語の画面 |
|---|---|---|---|---|
| 家族の印 | `pleasant` | 快 | 快 | Comfortable |
| 〃 | `unpleasant` | 不快 | 不快 | Uncomfortable |
| 〃 | `unsure` | 分からない | 分からない | Not sure |
| 場面 | `meal` | 食事 | 食事 | Meal |
| 〃 | `repositioning` | 姿勢を変える | 姿勢を変える | Repositioning（要確認） |
| 〃 | `bathing_dressing` | 入浴・着替え | 入浴・着替え | Bathing / dressing |
| 〃 | `visitor` | 人が来た | 人が来た | Visitor |
| 〃 | `other` | その他 | その他 | Other |
| 〃 | `none` | なし | 場面なし | No scene |

- 家族の印の「詳しい中身」（`detail`）は、家族が書いた言葉なので**訳さない**（書かれた言葉のまま出す）。初めの選択肢（お腹がすいた など）を英語でも用意するかは、設定から外したので今は決めない。
- 家族のメモの本文・文字起こしは訳さない。

## 2. 使わない英語

| 使わない語 | 理由・代わり |
|---|---|
| detect / detected / detection | 「検知」と同じ。顔は `Face visible` / `Face not visible`、音は `Sound` / `No sound` |
| alert | 通知候補は `notification candidate` ではなく `possible notification (not sent)`（要確認）。`alert` は出さない |
| abnormal / anomaly | 「異常」。違いは `different from usual` |
| normal | `usual` を使う。状態の1行は `As usual` |
| monitor / monitoring | 「監視」「見守り」。`record`・`observe`（session として）を使う |
| pain / painful / distress / discomfort（状態として） | 状態の名前。研究の名前（PSPI）を引くときも本人について使わない。家族の印の `Uncomfortable` は家族の解釈としてだけ使う（下の 3.8） |
| patient / subject / user | 名前か `the person` |
| identified / identification / verified / verification / recognised（人や声について） | 「識別」「確認」。声は `closest to … (for reference)` |
| match / matched（人や声について） | 「一致」。**ファイル・記録の版の照合には使ってよい**（日本語の例外と同じ）：`SHA-256 does not match`、`Record ID does not match` |
| candidate（人や声について） | 「候補」。声は `Voice: closest to …`。`Vocalised` も `voice candidate` とは言わない |
| baseline | `usual`（`Usual range`・`Saved usual`・`Today's usual`） |
| emergency / urgent / danger / warning | 「緊急」「危険」 |
| calm / happy / sad / angry / upset / sleepy / tired / anxious / in pain | 気持ち・状態の名前。動きの名前・事実だけ |
| smile / smiling / frown / frowning / grimace（動きの名前・結果の文として） | 気持ちに聞こえる。名前は `Mouth-corner raising`・`Brow lowering`（下の 3.3）。**試すモードの指示の動詞 `Smile` だけは使ってよい**（動きを頼むだけ。1.1） |
| observing / observed（状態として） | 監視に聞こえる。状態の1行は `Different from usual` |
| recording（session の意味で） | 録画・録音に聞こえる。`In session` |
| landmarks | 「（点）」は `(face points)` |
| reassure / don't worry / everything is fine | 「安心してください」 |
| %（変化の大きさ） | 「パーセントで変化を表さない」。記録の質（顔が映っていた割合など）は % でよい |

- `recognise` は「音声認識（speech recognition）」の機能名としてだけ使ってよい（`on-device speech recognition`）。人や声を見分ける意味では使わない。

## 3. よく出る文の訳

日本語の wording-guide.md の節の順。〇〇は登録した名前、N は数。

### 3.1 文の形（日本語の「2. 文の形」）

- 形は「**何が**, **どちらに** (**どれだけ**)」：`Brow lowering, stronger than usual (12 s)`。時刻は `13:42:05`。
- 表情は `stronger than usual`（弱いときは画面に出さない。出すときは `weaker than usual`）。
- 声の大きさ：`Voice louder than usual` / `Voice quieter than usual`。声の高さ：`Voice higher than usual` / `Voice lower than usual`。
- 目を閉じている・声が出たは比べない：`Eyes closed (4 s)`・`Vocalised (2 s)`（`than usual` を付けない）。
- 時刻つき：`Voice higher than usual (from 13:42:05, 8 s)`。

### 3.2 使う語

| 日本語 | 英語 |
|---|---|
| 変化 | change |
| 記録 | record（名詞）、record（動詞）。記録のファイルは `record file` |
| 確認（家族が内容を確かめる） | check（`Checked by family`） |
| いつもの範囲 | usual range |
| 手がかり | cue（要確認：clue / cue） |
| 普段 | usual（名詞として使うときは `the usual`、`usual values`） |

### 3.3 動きの名前（`Metric.label`）

気持ちに聞こえる語（smile・frown・grimace）を避け、どこがどう動くかだけ。

| 日本語 | 英語 | メモ |
|---|---|---|
| 眉を寄せる | Brow lowering | MediaPipe browDown |
| 口角を上げる | Mouth-corner raising | 文の形 `Mouth-corner raising, stronger than usual` |
| 目を細める | Eye narrowing | |
| 口を開ける | Mouth opening | |
| 声の大きさ | Voice loudness | 文では `Voice louder/quieter than usual` |
| 声の高さ | Voice pitch | 文では `Voice higher/lower than usual` |
| 目のまわりを縮める | Tightening around the eyes | |
| 鼻・上唇を上げる | Nose / upper-lip raising | |
| 口を結ぶ・横に引く | Lips pressed / stretched | |
| 頬を上げる | Cheek raising | |
| 眉と目の間（点） | Brow–eye distance (face points) | 「（点）」は `(face points)` |
| 眉頭の間（点） | Inner-brow gap (face points) | |
| 目の開き（点）・左／右 | Eye opening (face points) / Left eye opening (face points) / Right eye opening (face points) | 左右は本人から見て（下の 3.11） |
| 口角の高さ（点） | Mouth-corner height (face points) | |
| 眉頭と目頭の間（点） | Inner brow–inner eye distance (face points) | |
| 眉頭の間2（点） | Inner-brow gap 2 (face points) | |
| 目を閉じている | Eyes closed | |
| 声が出た | Vocalised | |

- 名前は -ing の名詞（Brow lowering・Eye narrowing・Mouth opening・Mouth-corner raising・Cheek raising）。「（点）」の指標は距離・開きの名詞に `(face points)`。
- カードの短い形（日本語で「いつもより」を省く所）：`Brow lowering: stronger (4 s)`、`Voice: louder (2 s)`、`Eyes closed (3 s)`。3つ目からは `+1 more`。

### 3.4 声（本人の声・声が出た）

| 日本語 | 英語 |
|---|---|
| 声が出た（2秒）／出ていない | Vocalised (2 s) / Not vocalised |
| 口の動きと声の高さで数えています。だれの声かは決めていません | Counted from mouth movement and voice pitch. It does not decide whose voice it is. |
| 声：本人以外の声が入っています | Voice: another voice is present |
| 声の高さ：普段を集めています（本人の声 4/10秒） | Voice pitch: collecting usual (person's voice 4/10 s)（要確認：person's voice → 名前） |
| 声の普段が増えない理由：声の高さが取れていません／口が動いていません／顔が読めていません | Usual voice not growing: no voice pitch / mouth not moving / face not readable |
| 声の普段を集め直しています。この間は口の動きだけで本人の声を数えます | Collecting usual voice again. Meanwhile, only mouth movement is used to count the person's voice. |

- 「話しかけた」「訴えた」「呼んだ」にあたる語（spoke to, called out, complained, moaned, cried）は使わない。`Vocalised` だけ。
- 「声を出してくれた」のような良い・悪い（managed to, finally）も付けない。

### 3.5 だれの声か（話者の区別）

| 日本語 | 英語 |
|---|---|
| 声：〇〇に近い（参考） | **Voice: closest to 〇〇 (for reference)** |
| 声：だれに近いか分からない | **Voice: unclear whose** |
| 声：マイク停止 | Voice: microphone off |
| 声：マイクの音を取れていません | Voice: no microphone input |
| 声：だれに近いかは記録していません | Voice: closeness not recorded |
| 声：音を待っています | Voice: waiting for sound |
| 声：更新が止まっています | Voice: not updating |
| 声：観察していません（見る側） | Voice: no session |
| 凡例：記録している人／登録した介助者／だれに近いか分からない | 〇〇 (or: the person) / Registered carer / Unclear |
| 「音量の推移」の説明 | Microphone level for the last 5 s. Not a recording: the loudness of all sound reaching one microphone. Colours show which registered voice it was closest to, for reference only; this has not been checked for accuracy (umber = the person, slate blue = registered carer, grey = unclear). |
| リプレイの段「声の近さ」 | Voice closeness |
| 近さのテストの結果：登録した声に近い（参考）／別の人の声に近い（参考）／だれに近いか分からない | Closest to the registered voice (for reference) / Closest to another person (for reference) / Unclear whose |

- `Voice: unclear whose` は短さ優先で決めた形。文として長く出す所（説明・アクセシビリティの読み上げ）は `It is unclear whose voice this is closest to.`
- 似ている度合いの数字（データのタブ）は `similarity`（記録の質の数字）。`match rate`・`confidence` は使わない。

### 3.6 記録する人・最初の画面

| 日本語 | 英語 |
|---|---|
| だれを記録しますか | Who are you recording? |
| 押すと記録を始めます | Tap to start a session |
| ＋ 人を足す | + Add a person |
| 顔が映っています／映っていません | Face visible / Face not visible |
| カメラ：広角 | Camera: wide |
| **映像と音声は保存しません。家族のメモは文字で残します** | **Video and audio are not saved. Family notes are kept as text.** |
| 記録者・介助者 | Carers |
| 声の登録は任意です。声の特徴を数値にして、この端末の中だけに保護して保存します。録音は保存しません。だれの声に近いかの参考にだけ使い、本人確認や認証には使いません。 | Voice registration is optional. Voice features are turned into numbers and stored securely on this device only. No recording is kept. They are used only as a reference for whose voice a sound is closest to, never to confirm identity or for authentication. |
| 別に話した声で近さを試す | Try closeness with a separate sample |
| 30秒の初めの顔スキャンです。表情の数値をまとめて、この人の顔の普段（いつもの範囲）として登録します。本人確認には使わず、映像や顔の点は保存しません。 | A 30-second first face scan. Facial movement values are summarised and saved as this person's usual (usual range). It is not used to confirm identity, and no video or face points are saved. |
| 顔の普段：登録済み／未登録 | Usual face: saved / not saved |
| 30秒スキャンを開始 | Start 30 s scan |
| スキャンを省略して、普段なしで観察 | Skip scan and start session without usual |
| この人で観察を始める | Start session with this person |

### 3.7 記録中の画面（撮る側の「いま」）

| 日本語 | 英語 |
|---|---|
| 記録中 12分39秒 | In session · 12 min 39 s（分だけのときは `In session · 12 min`） |
| いま／データ | Now / Data |
| 場面／選択／場面なし | Scene / Choose / No scene |
| 基準：保存／今日 | Comparing with: saved usual / today's usual |
| カメラ停止／顔の更新停止／顔を待っています／顔を検出できません | Camera off / Face not updating / Waiting for face / Face not visible |
| マイク入力 | Microphone |
| **状態の1行** | |
| いつも通り | **As usual** |
| 変化を観測中 | **Different from usual** |
| 普段を確認中 | Collecting usual |
| 普段との差を確認できません | Cannot compare with usual |
| 顔を確認できません | Face not readable |
| 確認できません | Not available |
| 話して記録／文字で記録 | Speak a note / Type a note |
| 保存中：場面：食事 | Saving: Scene: Meal |
| 保存できませんでした：… ／再試行 | Could not save: … / Try again |
| 家族記録：未確認 1・確認状況不明 0 | Family notes: not checked 1 · check status unknown 0 |

### 3.8 家族の印（家族の解釈）

- 見出し：`Family's interpretation (optional)`。選択肢：`Comfortable` / `Uncomfortable` / `Not sure` / `Don't record`。
- 説明：`Saved as the family's own interpretation, not as an automatic observation or a correct answer.`
- **家族の解釈としてだけ使う**。アプリ・レポートが本人の状態として出さない（`The person is uncomfortable` とは書かない）。出すときは必ず `Family's interpretation: Uncomfortable` の形。
- 前の記録の印は `Family mark: Uncomfortable`（要確認：mark / tag / interpretation）。

### 3.9 家族のメモ（Family note）

| 日本語 | 英語 |
|---|---|
| 気づきを残す | Add a family note |
| 気づきを記録（見出し） | Family note |
| 何がありましたか？ | What happened? |
| 話した内容 | What was said |
| 文字起こし案・未確認 | Draft transcript – not checked |
| 周囲の声が混じる可能性があります。文章を確認・修正してください | Other voices nearby may be included. Please check and correct the text. |
| 声の近さの表示は、文字起こしのだれが話したかを確かめたものではありません | Voice closeness does not confirm who said what in the transcript. |
| 観察か解釈かは自動で分類しません。必要なら下の補足に分けて記録できます | The app does not sort notes into observation or interpretation. You can add details below if needed. |
| 詳しく残す／必要な場合だけ補足 | Add details / Optional details |
| 見えた・聞こえたこと／どう受け取ったか／何を手がかりにしたか／場面／対応／その後の変化 | What was seen or heard / How it was understood / What it was based on / Scene / What was done / What happened next |
| 情報の出どころ：自分が見聞きした／家族から聞いた | Source: saw or heard it myself / heard from family |
| 保存済み・内容未確認／保存済み・家族が内容を確認／保存済み・確認状況不明 | Saved · not checked / Saved · checked by family / Saved · check status unknown |
| 内容を確認しました | Mark as checked |
| 記録内容を家族が確認した意味です。本人の状態の正しさを証明するものではありません | This means the family has checked what was written. It does not prove anything about the person's state. |
| 音声入力を開始／停止／終了して確認／キャンセル | Start voice input / Stop / Finish and review / Cancel |
| 端末内認識に対応しない場合は音声入力を行わず、文字入力を使えます。音声は保存・外部送信しません | If on-device speech recognition is not available for this language, use Type a note instead. Audio is not saved or sent anywhere. |
| 日本語のオンデバイス文字起こしを使います。音声ファイルは保存・送信せず、確認した文字だけを送ります。（見る側） | Uses on-device transcription in the app's language. Audio is not saved or sent; only the checked text is sent.（認識の言語はアプリの言語。1.1） |
| 話すと波形が反応します | The waveform moves when you speak |
| 保存しました／保存しました（音声認識は未確定） | Saved / Saved (transcript not final) |
| 設定「認識の原文を残す（検証用）」 | Keep raw recognised text (for testing) |

- 「マイク入力を検知中」にあたる文（`Microphone detected` など）は出さない（日本語と同じ）。

### 3.10 保存と送信の文・許可を求める文

| 日本語 | 英語 |
|---|---|
| 最初の画面 | Video and audio are not saved. Family notes are kept as text. |
| 見る側の役割 | View the face drawing and differences from usual on an iPad or Mac in real time. Records are not saved; only family notes that could not be sent yet are kept on this device until they are sent. |
| 見る側「記録を見る」 | Choose from the Files app. Opened records are shown temporarily and disappear from the list when the app is closed. Received records (.abilityrecord) are unpacked into this device's temporary folder to read them. Family notes added during replay are saved next to the opened record. |
| XIAO の設定 | Receives JPEG and PCM from a Mac receiver on the same Wi‑Fi and passes them to the iPhone's face and voice analysis. Video and audio are processed in memory only and not saved. … |
| カメラ（NSCameraUsageDescription） | Used to analyse changes in facial movement during care, as they happen. Video is not saved or sent to the internet. Only when turned on in Settings, a small video is sent to a nearby viewing device. |
| マイク（NSMicrophoneUsageDescription） | Used to analyse voice loudness and pitch, and to transcribe family voice notes on this device. No audio files are saved or sent anywhere. |
| 音声認識（NSSpeechRecognitionUsageDescription） | Used to make a draft transcript of family voice notes on this device. Audio is not saved or sent; the family checks the draft before it is saved. |
| ローカルネットワーク（NSLocalNetworkUsageDescription） | Used to send the face drawing and differences from usual directly to an iPad or Mac at home, and, when using XIAO, to receive video and audio from a Mac on the same Wi‑Fi. Video is sent only when turned on in Settings; audio is never sent. The internet is not used. |

- `not sent to the internet` と `nearby device` を使い、「どこにも送らない」とは書かない（日本語と同じ）。XIAO は試作で、暗号化していない HTTP（README の事実）。

### 3.11 顔の向き・左右

- `Head direction: right 25° (from the person's side)`。左右は本人から見た向き：`(from the person's side)`（要確認：`(person's left/right)`）。
- 向きの段：`Front / Right / Left / Not visible / Angled`。`turned away`・`avoided` は使わない。
- 普段との違い（レポート）：`Tilted further right than usual (from 13:42:05, 12 s, from the person's side)`。

### 3.12 動きの重なり・目を閉じている割合・研究用の値

- 動きの重なり：`Brow lowering, tightening around the eyes and voice loudness were above usual at the same time (from 13:42:05, 4 s)`。
- 目を閉じている割合：`Eyes closed in 20% of frames over the last 30 s`（割合の事実なので % でよい）。`sleepy`・`drowsy` は使わない。
- 左右の差：`Left stronger than usual (from the person's side)`。`paralysis`・`weak side` は使わない。
- 研究用の値：`Upper-face movement total (PSPI-type, research only)`。`pain score` とは書かない。

### 3.13 試すモード（Practice mode）

- アプリが人に何かを頼むのはこのモードだけ。**短い日常の動詞**で、動きを頼むだけ（1.1）。本人の状態は言わない。良い・悪い（`Well done`・`Try harder`・`Good`）は付けない。

| 日本語 | 英語 |
|---|---|
| 何もしないでください | Do nothing |
| 眉を寄せてください | Draw your brows together |
| 戻してください | Relax（`Return to normal` は使わない） |
| 笑ってください | Smile |
| 顔を横に向けてください | Turn your head to the side |
| いちばん強く眉を寄せてください | Draw your brows together as far as you can |
| いちばん大きく笑ってください | Smile as widely as you can |

- `Smile` は指示の動詞としてだけ使う。動きの名前・結果の文は `Mouth-corner raising`（3.3）。
- 結果は数だけ：`Different from usual: 4 of 5`。`failed`・`not detected`・`missed` とは書かない。その人の最大は `Movement range saved`。

### 3.14 そのほか

- 「いつもと大きな違いはありません」（見る側・レポート）：`No large difference from usual`。
- 「通知候補（実際には通知しない）」：要確認（下の一覧）。
- 「本人」（文の中で名前が出せないとき）：`the person`。

## 4. 書き方

| 項目 | 決まり |
|---|---|
| 秒 | `(12 s)`（数と s の間に空白。`12s`・`12 sec` にしない）。分を含むとき `1 min 20 s` |
| 時刻 | 24時間 `13:42:05` |
| 単位 | `dB`・`dBFS`・`Hz`・`°`（`25°` は空白なし、`−32.0 dBFS`・`180 Hz` は空白あり）。マイナスは `−`（U+2212） |
| 日付 | 端末の地域の書き方に任せる（`Date.formatted` など）。手で並べない |
| 数と複数形 | String Catalog の複数形の機能（plural variations）を使う：`1 time` / `2 times`、`1 section` / `3 sections` |
| 割合 | 記録の質だけ `%`。変化の大きさには使わない |
| 区切り | 日本語の「・」は ` · `（中黒、前後に空白）か、文に合わせて `,`。「：」は `: ` |
| 大文字 | ボタン・見出しは文の形（Sentence case：`Start session`、`Add a family note`）。Title Case にしない |
| 名前 | 登録した名前をそのまま出す（`Mr`・`Ms` などを足さない） |

## 5. 訳が決まっていない言葉（訳す前に聞く）

2026-11-21（2回目）に8件を決めて 1.1 に移した（話して記録／文字で記録、変化を観測中、口角を上げる〈-ing の名詞〉、「（点）」、記録者・介助者、試すモードの指示、記録中 12分、音声のメモの認識言語）。
**残りの8件は、実装のとき（String Catalog に文を出すとき）に決める。**

| 日本語 | 候補 | 決めること |
|---|---|---|
| 介助者（1人のとき・凡例） | carer ・ registered carer | 「記録者・介助者」は `Carers` に決めた。単数・凡例の言い方（`Registered carer` など）をそろえる |
| 家族の印（前の記録） | Family mark ・ Family tag ・ Family's interpretation | 前の記録の表示名 |
| 手がかり | cue ・ clue ・ what it was based on | |
| 通知候補（実際には通知しない） | Possible notification (not sent) ・ Would-notify (not sent) | `alert` を使わない言い方 |
| 本人から見て（左右） | (from the person's side) ・ (person's left/right) | 短さ |
| 普段を確認中・声の普段 | Collecting usual ・ Gathering usual ・ Usual voice | `usual` を名詞で使う所の自然さ |
| 姿勢を変える（場面） | Repositioning ・ Changing position | |
| 本人（名前が無いときの言い方） | the person ・ this person | |
