// Ability Cam v0：XIAO ESP32S3 Sense のファームウェア
//
// 静止画（640x480 JPEG、通常は5fps）と音声（PCM 16bit・モノラル・16kHz、1秒ごと）を
// 受信側に HTTP で送る。通信の決まりは docs/xiao-protocol-v0.md。
//
// 確かめたいことは2つだけ：①身につけて撮影・録音・送信が続けられるか ②平均消費電流。
// それ以外は作らない（ため込み・再送・SD 保存はしない）。
//
// ボード設定：XIAO_ESP32S3、PSRAM = OPI PSRAM（必須）
//   arduino-cli の FQBN：esp32:esp32:XIAO_ESP32S3:PSRAM=opi

#include <Arduino.h>
#include <WiFi.h>
#include <HTTPClient.h>
#include <Preferences.h>
#include <ESP_I2S.h>
#include "esp_camera.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "esp_wifi.h"
#include "secrets.h"  // secrets.example.h をコピーして作る（git に入れない）

// ---------- 設定 ----------
static const uint32_t FRAME_INTERVAL_MS = 200;  // 5 fps プレビュー
static const uint32_t TRIAL_DURATION_MS = 60000;
static const uint32_t STATUS_INTERVAL_MS = 10000;
static const uint32_t AUDIO_RATE = 16000;
static const size_t AUDIO_CHUNK_BYTES = AUDIO_RATE * 2;  // 1秒分 = 32,000 バイト
static const size_t AUDIO_READ_BYTES = 3200;             // 0.1秒ずつ読む
static const int AUDIO_BUF_COUNT = 3;                    // 送信待ちに使う 1秒分のバッファの数
static const uint32_t HTTP_TIMEOUT_MS = 3000;

// マイク（PDM）
static const int PIN_MIC_CLK = 42;
static const int PIN_MIC_DATA = 41;

// カメラ（XIAO ESP32S3 Sense。arduino-esp32 の CameraWebServer/camera_pins.h と同じ）
#define PWDN_GPIO_NUM -1
#define RESET_GPIO_NUM -1
#define XCLK_GPIO_NUM 10
#define SIOD_GPIO_NUM 40
#define SIOC_GPIO_NUM 39
#define Y9_GPIO_NUM 48
#define Y8_GPIO_NUM 11
#define Y7_GPIO_NUM 12
#define Y6_GPIO_NUM 14
#define Y5_GPIO_NUM 16
#define Y4_GPIO_NUM 18
#define Y3_GPIO_NUM 17
#define Y2_GPIO_NUM 15
#define VSYNC_GPIO_NUM 38
#define HREF_GPIO_NUM 47
#define PCLK_GPIO_NUM 13

#ifndef LED_BUILTIN
#define LED_BUILTIN 21
#endif

// ---------- モード ----------
// 1：静止画＋音声 2：静止画のみ 3：音声のみ 4：待機（Wi-Fi 接続のみ）
enum Mode : uint8_t { MODE_AV = 1, MODE_FRAME = 2, MODE_AUDIO = 3, MODE_IDLE = 4 };
static Mode mode = MODE_AV;
static bool modeHasFrame(Mode m) { return m == MODE_AV || m == MODE_FRAME; }
static bool modeHasAudio(Mode m) { return m == MODE_AV || m == MODE_AUDIO; }

// ---------- 状態 ----------
static Preferences prefs;
static constexpr uint8_t SERIAL_LOG_QUEUE_DEPTH = 12;
static constexpr size_t SERIAL_LOG_LINE_CAPACITY = 768;
static constexpr uint32_t SERIAL_LOG_TASK_STACK_BYTES = 3072;
struct SerialLogRecord {
  size_t len = 0;
  bool flushBarrier = false;
  TaskHandle_t waiter = nullptr;
  char line[SERIAL_LOG_LINE_CAPACITY];
};
static SerialLogRecord serialLogRecords[SERIAL_LOG_QUEUE_DEPTH];
static StaticQueue_t serialLogFreeQueueStorage;
static uint8_t serialLogFreeQueueBuffer[SERIAL_LOG_QUEUE_DEPTH * sizeof(uint8_t)];
static StaticQueue_t serialLogReadyQueueStorage;
static uint8_t serialLogReadyQueueBuffer[SERIAL_LOG_QUEUE_DEPTH * sizeof(uint8_t)];
static QueueHandle_t serialLogFreeQueue = nullptr;
static QueueHandle_t serialLogReadyQueue = nullptr;
static portMUX_TYPE serialLogStatsMux = portMUX_INITIALIZER_UNLOCKED;
static uint32_t serialLogDropped = 0;
static uint8_t serialLogQueueHighWater = 0;
static uint32_t serialLogMaxWriteUs = 0;

static void serialLogTask(void *) {
  for (;;) {
    uint8_t slot;
    if (xQueueReceive(serialLogReadyQueue, &slot, portMAX_DELAY) != pdTRUE) continue;
    SerialLogRecord &record = serialLogRecords[slot];
    if (record.flushBarrier) {
      Serial.flush();
      TaskHandle_t waiter = record.waiter;
      record.flushBarrier = false;
      record.waiter = nullptr;
      xQueueSend(serialLogFreeQueue, &slot, portMAX_DELAY);
      if (waiter) xTaskNotifyGive(waiter);
      continue;
    }

    uint64_t startedUs = (uint64_t)esp_timer_get_time();
    size_t sent = 0;
    while (sent < record.len) {
      size_t written = Serial.write((const uint8_t *)record.line + sent, record.len - sent);
      if (written > 0) sent += written;
      else vTaskDelay(pdMS_TO_TICKS(1));
    }
    uint64_t elapsedUs = (uint64_t)esp_timer_get_time() - startedUs;
    portENTER_CRITICAL(&serialLogStatsMux);
    if (elapsedUs > serialLogMaxWriteUs) {
      serialLogMaxWriteUs = elapsedUs > UINT32_MAX ? UINT32_MAX : (uint32_t)elapsedUs;
    }
    portEXIT_CRITICAL(&serialLogStatsMux);
    record.len = 0;
    xQueueSend(serialLogFreeQueue, &slot, portMAX_DELAY);
  }
}

static bool startSerialLogTask() {
  serialLogFreeQueue = xQueueCreateStatic(SERIAL_LOG_QUEUE_DEPTH, sizeof(uint8_t),
                                          serialLogFreeQueueBuffer, &serialLogFreeQueueStorage);
  serialLogReadyQueue = xQueueCreateStatic(SERIAL_LOG_QUEUE_DEPTH, sizeof(uint8_t),
                                           serialLogReadyQueueBuffer, &serialLogReadyQueueStorage);
  if (!serialLogFreeQueue || !serialLogReadyQueue) return false;
  for (uint8_t i = 0; i < SERIAL_LOG_QUEUE_DEPTH; ++i) {
    if (xQueueSend(serialLogFreeQueue, &i, 0) != pdTRUE) return false;
  }
  TaskHandle_t task = nullptr;
  return xTaskCreatePinnedToCore(serialLogTask, "serial-log", SERIAL_LOG_TASK_STACK_BYTES,
                                 nullptr, 1, &task, 0) == pdPASS;
}

static int serialLogVprintf(const char *format, va_list args) {
  uint8_t slot;
  if (!serialLogFreeQueue || !serialLogReadyQueue ||
      xQueueReceive(serialLogFreeQueue, &slot, 0) != pdTRUE) {
    portENTER_CRITICAL(&serialLogStatsMux);
    serialLogDropped++;
    portEXIT_CRITICAL(&serialLogStatsMux);
    return 0;
  }
  SerialLogRecord &record = serialLogRecords[slot];
  int len = vsnprintf(record.line, sizeof(record.line), format, args);
  if (len < 0 || (size_t)len >= sizeof(record.line)) {
    portENTER_CRITICAL(&serialLogStatsMux);
    serialLogDropped++;
    portEXIT_CRITICAL(&serialLogStatsMux);
    xQueueSend(serialLogFreeQueue, &slot, 0);
    return 0;  // Drop a whole oversized line; never enqueue a truncated record.
  }
  record.len = (size_t)len;
  record.flushBarrier = false;
  record.waiter = nullptr;
  if (xQueueSend(serialLogReadyQueue, &slot, 0) != pdTRUE) {
    portENTER_CRITICAL(&serialLogStatsMux);
    serialLogDropped++;
    portEXIT_CRITICAL(&serialLogStatsMux);
    xQueueSend(serialLogFreeQueue, &slot, 0);
    return 0;
  }
  UBaseType_t waiting = uxQueueMessagesWaiting(serialLogReadyQueue);
  portENTER_CRITICAL(&serialLogStatsMux);
  if (waiting > serialLogQueueHighWater) serialLogQueueHighWater = waiting;
  portEXIT_CRITICAL(&serialLogStatsMux);
  return len;
}

static int serialLogf(const char *format, ...) {
  va_list args;
  va_start(args, format);
  int result = serialLogVprintf(format, args);
  va_end(args);
  return result;
}

static void serialLogln(const char *line) {
  if (!serialLogReadyQueue) {
    Serial.println(line);  // Startup failure occurs before other tasks are created.
    return;
  }
  serialLogf("%s\n", line);
}

static void serialLogFlush() {
  uint8_t slot;
  if (xQueueReceive(serialLogFreeQueue, &slot, portMAX_DELAY) != pdTRUE) return;
  SerialLogRecord &record = serialLogRecords[slot];
  record.len = 0;
  record.flushBarrier = true;
  record.waiter = xTaskGetCurrentTaskHandle();
  xQueueSend(serialLogReadyQueue, &slot, portMAX_DELAY);
  ulTaskNotifyTake(pdTRUE, portMAX_DELAY);
}

static void serialLogStats(uint32_t &dropped, uint8_t &queueHighWater, uint32_t &maxWriteUs) {
  portENTER_CRITICAL(&serialLogStatsMux);
  dropped = serialLogDropped;
  queueHighWater = serialLogQueueHighWater;
  maxWriteUs = serialLogMaxWriteUs;
  portEXIT_CRITICAL(&serialLogStatsMux);
}

// Observe HTTPClient transport boundaries. All overrides delegate unchanged to
// NetworkClient; response timing begins after the full request body write returns.
class MeasuredWiFiClient : public WiFiClient {
 public:
  uint64_t bodyWriteUs = 0;
  uint32_t bodyWriteCalls = 0;
  uint32_t bodyWriteZeroReturns = 0;
  size_t bodyWriteBytes = 0;
  uint64_t bodyWriteElapsedUs = 0;
  uint64_t httpBeginUs = 0;
  uint64_t httpSetupUs = 0;
  uint64_t tcpConnectUs = 0;
  uint32_t tcpConnectCalls = 0;
  uint64_t requestHeaderWriteUs = 0;
  uint64_t responseWaitUs = 0;
  int64_t responseHeaderProcessUs = -1;
  uint64_t httpEndUs = 0;
  int64_t phaseOtherUs = 0;
  bool reusePathKnown = false;
  bool reusePath = false;
  bool bodyWriteComplete = false;
  bool responseFirstByteSeen = false;

  void resetBodyWriteMetrics() {
    expectedBodyBytes = 0;
    bodyBytesSeen = 0;
    bodyWriteUs = 0;
    bodyWriteCalls = 0;
    bodyWriteZeroReturns = 0;
    bodyWriteBytes = 0;
    bodyWriteComplete = false;
    measuringBody = false;
  }
  void resetRequestMetrics() {
    resetBodyWriteMetrics();
    bodyWriteElapsedUs = 0;
    httpBeginUs = 0;
    httpSetupUs = 0;
    tcpConnectUs = 0;
    tcpConnectCalls = 0;
    requestHeaderWriteUs = 0;
    responseWaitUs = 0;
    responseHeaderProcessUs = -1;
    httpEndUs = 0;
    phaseOtherUs = 0;
    reusePathKnown = false;
    reusePath = false;
    responseFirstByteSeen = false;
    bodyWriteStartedUs = 0;
    bodyWriteCompletedUs = 0;
    responseFirstByteUs = 0;
    requestActive = false;
    measureRequestHeaders = false;
    measureResponse = false;
  }

  void expectBody(size_t bytes) { expectedBodyBytes = bytes; }
  void startPostCall() {
    requestActive = true;
    measureRequestHeaders = true;
  }

  int connect(const char *host, uint16_t port, int32_t timeout) override {
    if (!requestActive) return WiFiClient::connect(host, port, timeout);
    const int64_t startedUs = esp_timer_get_time();
    const int result = WiFiClient::connect(host, port, timeout);
    tcpConnectUs += (uint64_t)(esp_timer_get_time() - startedUs);
    tcpConnectCalls++;
    return result;
  }

  int available() override {
    const int count = WiFiClient::available();
    if (requestActive && measureResponse && !responseFirstByteSeen && count > 0) {
      responseFirstByteUs = (uint64_t)esp_timer_get_time();
      responseWaitUs = responseFirstByteUs - bodyWriteCompletedUs;
      responseFirstByteSeen = true;
    }
    return count;
  }

  size_t write(const uint8_t *buf, size_t size) override {
    if (!measuringBody && expectedBodyBytes > 0 && size >= expectedBodyBytes) {
      measuringBody = true;
      measureRequestHeaders = false;
      bodyWriteStartedUs = (uint64_t)esp_timer_get_time();
    }
    if (!measuringBody) {
      const bool measureHeaderWrite = requestActive && measureRequestHeaders;
      const int64_t startedUs = measureHeaderWrite ? esp_timer_get_time() : 0;
      const size_t written = WiFiClient::write(buf, size);
      if (measureHeaderWrite) {
        requestHeaderWriteUs += (uint64_t)(esp_timer_get_time() - startedUs);
      }
      return written;
    }
    const int64_t startedUs = esp_timer_get_time();
    const size_t written = WiFiClient::write(buf, size);
    const uint64_t finishedUs = (uint64_t)esp_timer_get_time();
    bodyWriteUs += finishedUs - (uint64_t)startedUs;
    bodyWriteCalls++;
    if (written == 0) bodyWriteZeroReturns++;
    bodyWriteBytes += written;
    bodyBytesSeen += written;
    if (bodyBytesSeen >= expectedBodyBytes) {
      measuringBody = false;
      bodyWriteElapsedUs = finishedUs - bodyWriteStartedUs;
      bodyWriteCompletedUs = finishedUs;
      bodyWriteComplete = true;
      measureResponse = true;
    }
    return written;
  }

  void finishPostCall() {
    measureResponse = false;
    // HTTPClient calls its own connect path once per POST. No transport connect
    // call means the existing-socket reuse branch was selected; it does not
    // prove that the reused request succeeded.
    reusePathKnown = true;
    reusePath = tcpConnectCalls == 0;
    if (measuringBody) {
      bodyWriteElapsedUs = (uint64_t)esp_timer_get_time() - bodyWriteStartedUs;
      measuringBody = false;
    }
    if (responseFirstByteSeen) {
      responseHeaderProcessUs = (int64_t)((uint64_t)esp_timer_get_time() - responseFirstByteUs);
    }
  }

  void finishRequestMetrics(uint32_t postTotalUs) {
    // A negative residual exposes timer overlap or inconsistent phase accounting.
    uint64_t classifiedUs = httpBeginUs + httpSetupUs + tcpConnectUs + requestHeaderWriteUs +
                            bodyWriteElapsedUs + httpEndUs;
    if (responseFirstByteSeen && responseHeaderProcessUs >= 0) {
      classifiedUs += responseWaitUs + (uint64_t)responseHeaderProcessUs;
    }
    phaseOtherUs = (int64_t)postTotalUs - (int64_t)classifiedUs;
    requestActive = false;
  }

  void printPhase(const char *kind, uint32_t seq, int64_t capturedServerMs,
                  uint32_t trialId, uint32_t postTotalUs) const {
    const int64_t measuredResponseWaitUs = responseFirstByteSeen ? (int64_t)responseWaitUs : -1;
    serialLogf("[http-phase] kind=%s device=%s seq=%u captured_ms=%lld trial_id=%u post_total_us=%u begin_us=%llu setup_us=%llu reuse_path_known=%u reuse_path=%u connect_calls=%u connect_us=%llu header_write_us=%llu body_elapsed_us=%llu body_bytes=%u body_expected_bytes=%u body_complete=%u response_first=%u response_wait_us=%lld response_process_us=%lld end_us=%llu other_us=%lld\n",
                  kind, DEVICE_ID, (unsigned)seq, (long long)capturedServerMs, (unsigned)trialId,
                  (unsigned)postTotalUs, (unsigned long long)httpBeginUs,
                  (unsigned long long)httpSetupUs, reusePathKnown ? 1u : 0u,
                  reusePath ? 1u : 0u, (unsigned)tcpConnectCalls,
                  (unsigned long long)tcpConnectUs, (unsigned long long)requestHeaderWriteUs,
                  (unsigned long long)bodyWriteElapsedUs, (unsigned)bodyBytesSeen,
                  (unsigned)expectedBodyBytes, bodyWriteComplete ? 1u : 0u,
                  responseFirstByteSeen ? 1u : 0u, (long long)measuredResponseWaitUs,
                  (long long)responseHeaderProcessUs, (unsigned long long)httpEndUs,
                  (long long)phaseOtherUs);
  }

 private:
  size_t expectedBodyBytes = 0;
  size_t bodyBytesSeen = 0;
  bool measuringBody = false;
  bool requestActive = false;
  bool measureRequestHeaders = false;
  bool measureResponse = false;
  uint64_t bodyWriteStartedUs = 0;
  uint64_t bodyWriteCompletedUs = 0;
  uint64_t responseFirstByteUs = 0;
};

static MeasuredWiFiClient netClient;
static HTTPClient http;
static MeasuredWiFiClient audioNetClient;
static HTTPClient audioHttp;

static volatile bool timeSynced = false;
static int64_t timeOffsetMs = 0;  // 受信側のエポックミリ秒 − 本体の起動からのミリ秒
static volatile bool wifiUp = false;

static bool cameraOn = false;
static uint16_t cameraPid = 0;
static volatile bool micWanted = false;
static volatile bool micOn = false;

// 数（それぞれ書き込むのは1つのタスクだけ）
struct Counts {
  uint32_t ok = 0, fail = 0, drop = 0;
};
struct TimingWindow {
  uint64_t sumMs = 0;
  uint32_t maxMs = 0;
  uint32_t count = 0;

  void add(uint32_t durationMs) {
    sumMs += durationMs;
    if (durationMs > maxMs) maxMs = durationMs;
    count++;
  }
  uint32_t averageMs() const { return count ? (uint32_t)(sumMs / count) : 0; }
  void clear() { sumMs = 0; maxMs = 0; count = 0; }
};
static Counts frameCnt;
static volatile uint32_t audioDrop = 0;  // 録音タスクが書く
static Counts audioCnt;                  // ok・fail は音声送信タスクが書く
static portMUX_TYPE audioStatsMux = portMUX_INITIALIZER_UNLOCKED;
static uint32_t captureFail = 0;
static uint32_t frameCaptureMsLast = 0;
static uint32_t framePostMsLast = 0;
static uint32_t framePostUsLast = 0;
static TimingWindow frameHttpTiming;
static TimingWindow audioHttpTiming;
static TimingWindow frameScheduleLateTiming;
static uint32_t frameScheduleSkipped = 0;
static uint32_t reconnects = 0;

static uint32_t frameSeq = 0;
static uint32_t audioSeq = 0;  // 録音タスクだけが書く
static volatile uint32_t audioCaptureTrialId = 0;  // 音声チャンク作成時に送信タスクへ渡す

// 一時的な60秒計測。NVSには保存せず、終了時に直前の通常モードへ戻す。
struct TrialStats {
  bool active = false;
  char profile = 0;              // A=取得のみ、B=画像送信、C=画像＋音声
  uint8_t targetFps = 0;         // 0=間隔制限なし（A/C max）
  uint32_t id = 0;
  bool serverEpoch = false;
  int64_t startMs = 0;            // server epoch、または明示したXIAO uptime ms
  uint32_t captureOk = 0, captureFail = 0;
  uint64_t jpegBytes = 0;
  uint32_t jpegMax = 0;
  uint32_t txOk = 0, txFail = 0, sendOmitted = 0;
  uint32_t captureScheduleSkipped = 0;
  uint64_t captureDurationSum = 0, sensorAgeSum = 0;
  uint32_t captureDurationMax = 0, sensorAgeMax = 0;
  uint64_t intervalBins[8193] = {};  // 1ms buckets through 8192ms; overflow count is reported
  uint64_t captureBins[2049] = {};
  uint32_t intervalN = 0, intervalMax = 0;
  uint32_t intervalOverflow = 0;
  volatile uint32_t fbOverflow = 0;
  bool summaryOutput = false;
  int64_t lastCapturedMs = 0;
  uint32_t audioOkStart = 0, audioFailStart = 0, audioDropStart = 0;
} trial;
static uint32_t trialNextId = 1;
static Mode modeBeforeTrial = MODE_AV;
static int64_t lastSyncTryMs = -100000;
static portMUX_TYPE trialLogMux = portMUX_INITIALIZER_UNLOCKED;

// Camera driver can emit a burst of FB-OVF lines while capture-only runs.
// Count those events but suppress the burst during measurement and summary so
// it cannot flood USB CDC and corrupt the trial records.
static int trialLogVprintf(const char *format, va_list args) {
  char message[192];
  va_list copy;
  va_copy(copy, args);
  vsnprintf(message, sizeof(message), format, copy);
  va_end(copy);
  if ((trial.active || trial.summaryOutput) && strstr(message, "FB-OVF")) {
    portENTER_CRITICAL(&trialLogMux);
    trial.fbOverflow++;
    portEXIT_CRITICAL(&trialLogMux);
    return 0;
  }
  return serialLogVprintf(format, args);
}

static uint32_t histogramQuantile(const uint64_t *bins, uint32_t maxBin, uint32_t n,
                                  uint32_t numerator, uint32_t denominator) {
  if (!n) return 0;
  uint64_t target = ((uint64_t)(n - 1) * numerator) / denominator;
  uint64_t seen = 0;
  for (uint32_t i = 0; i <= maxBin; ++i) {
    seen += bins[i];
    if (seen > target) return i;
  }
  return maxBin;
}

static void finishTrial(const char *reason);

struct AudioChunk {
  uint8_t *buf;
  uint32_t seq;
  int64_t startLocalMs;
  uint32_t trialId;
};
static QueueHandle_t audioFree;  // 空いているバッファ
static QueueHandle_t audioFull;  // 送信待ち
static uint8_t *audioDiscard;    // 空きが無いときに読み捨てる先
static bool audioSendBusy = false;  // audioSenderTask がHTTP処理中か

static inline int64_t localMs() { return esp_timer_get_time() / 1000; }
static inline int64_t toServerMs(int64_t local) { return local + timeOffsetMs; }
static int64_t trialNowMs() {
  int64_t local = localMs();
  return trial.serverEpoch ? toServerMs(local) : local;
}

// ---------- HTTP ----------
static String baseUrl() {
#ifdef XIAO_IPHONE_HOST
  return String("http://") + XIAO_IPHONE_HOST + ":8080";
#else
  return String("http://") + RECEIVER_HOST + ":" + String(RECEIVER_PORT);
#endif
}

// 200 なら true。失敗は呼んだ側で数える（再送しない）
static bool postBody(HTTPClient &client, WiFiClient &transport, const char *path,
                     const char *contentType, uint8_t *body, size_t len, uint32_t seq,
                     int64_t capturedServerMs) {
  auto &measured = static_cast<MeasuredWiFiClient &>(transport);
  measured.resetRequestMetrics();
  int64_t phaseStartedUs = esp_timer_get_time();
  bool began = client.begin(transport, baseUrl() + path);
  measured.httpBeginUs = (uint64_t)(esp_timer_get_time() - phaseStartedUs);
  if (!began) return false;
  phaseStartedUs = esp_timer_get_time();
  client.setConnectTimeout(HTTP_TIMEOUT_MS);
  client.setTimeout(HTTP_TIMEOUT_MS);
#ifdef XIAO_IPHONE_HOST
  client.addHeader("X-Ability-Key", XIAO_IPHONE_KEY);
#endif
  client.addHeader("Content-Type", contentType);
  client.addHeader("X-Device-Id", DEVICE_ID);
  client.addHeader("X-Seq", String(seq));
  client.addHeader("X-Captured-Ms", String((long long)capturedServerMs));
  measured.expectBody(len);
  measured.httpSetupUs = (uint64_t)(esp_timer_get_time() - phaseStartedUs);
  measured.startPostCall();
  int code = client.POST(body, len);
  measured.finishPostCall();
  phaseStartedUs = esp_timer_get_time();
  client.end();
  measured.httpEndUs = (uint64_t)(esp_timer_get_time() - phaseStartedUs);
  return code == 200;
}

static bool syncTime() {
  if (!http.begin(netClient, baseUrl() + "/v0/time")) return false;
  http.setConnectTimeout(HTTP_TIMEOUT_MS);
  http.setTimeout(HTTP_TIMEOUT_MS);
  int64_t t0 = localMs();
  int code = http.GET();
  int64_t t1 = localMs();
  bool ok = false;
  if (code == 200) {
    String s = http.getString();
    s.trim();
    char *end = nullptr;
    unsigned long long serverMs = strtoull(s.c_str(), &end, 10);
    if (end != s.c_str() && serverMs > 0) {
      // 往復の真ん中を受信側の時刻に合わせる
      timeOffsetMs = (int64_t)serverMs - (t0 + t1) / 2;
      ok = true;
      serialLogf("[time] 合わせた offset=%lld ms 往復=%lld ms\n", (long long)timeOffsetMs,
                    (long long)(t1 - t0));
    }
  }
  http.end();
  if (!ok) serialLogf("[time] 失敗 code=%d\n", code);
  return ok;
}

// ---------- Wi-Fi ----------
static bool everConnected = false;
static wifi_ps_type_t initialWifiPs = WIFI_PS_MIN_MODEM;
static bool initialWifiPsCaptured = false;

static const char *wifiPsName(wifi_ps_type_t mode) {
  switch (mode) {
    case WIFI_PS_NONE: return "none";
    case WIFI_PS_MIN_MODEM: return "min_modem";
    case WIFI_PS_MAX_MODEM: return "max_modem";
    default: return "unknown";
  }
}

static void reportWifiPs(const char *stage) {
  wifi_ps_type_t effective = WIFI_PS_NONE;
  esp_err_t err = esp_wifi_get_ps(&effective);
  if (err != ESP_OK) {
    serialLogf("[wifi-ps] stage=%s get_err=%d\n", stage, (int)err);
    return;
  }
  serialLogf("[wifi-ps] stage=%s effective=%s(%d) initial=%s(%d)\n",
                stage, wifiPsName(effective), (int)effective,
                initialWifiPsCaptured ? wifiPsName(initialWifiPs) : "uncaptured",
                (int)initialWifiPs);
}

static void setWifiPs(wifi_ps_type_t mode, const char *stage) {
  if (WiFi.status() != WL_CONNECTED) {
    serialLogf("[wifi-ps] stage=%s not_connected\n", stage);
    return;
  }
  bool setOk = WiFi.setSleep(mode);
  wifi_ps_type_t effective = WIFI_PS_NONE;
  esp_err_t getErr = esp_wifi_get_ps(&effective);
  serialLogf("[wifi-ps] stage=%s requested=%s(%d) set_ok=%u get_err=%d effective=%s(%d)\n",
                stage, wifiPsName(mode), (int)mode, setOk ? 1u : 0u, (int)getErr,
                getErr == ESP_OK ? wifiPsName(effective) : "unknown", (int)effective);
}

static void onWiFiEvent(WiFiEvent_t event, WiFiEventInfo_t info) {
  if (event == ARDUINO_EVENT_WIFI_STA_DISCONNECTED) {
    serialLogf("[wifi] 切断イベント reason=%u\n",
                  (unsigned)info.wifi_sta_disconnected.reason);
  }
}

static void wifiBegin() {
  WiFi.mode(WIFI_STA);
  WiFi.setAutoReconnect(true);
  WiFi.onEvent(onWiFiEvent);
  WiFi.begin(WIFI_SSID, WIFI_PASS);
}

static void wifiMaintain() {
  bool up = WiFi.status() == WL_CONNECTED;
  if (up && !wifiUp) {
    if (everConnected) reconnects++;
    everConnected = true;
    serialLogf("[wifi] つながった ip=%s rssi=%d\n", WiFi.localIP().toString().c_str(),
                  WiFi.RSSI());
    wifi_ps_type_t effective = WIFI_PS_NONE;
    esp_err_t psErr = esp_wifi_get_ps(&effective);
    if (psErr == ESP_OK && !initialWifiPsCaptured) {
      initialWifiPs = effective;
      initialWifiPsCaptured = true;
    }
    reportWifiPs("connected");
  } else if (!up && wifiUp) {
    serialLogln("[wifi] 切れた");
  }
  wifiUp = up;

  if (!up) {
    // WiFi.setAutoReconnect(true) に任せる。接続処理中に begin/config を重ねない。
    return;
  }

  // 起動時に1回合わせる。失敗したら5秒ごとにやり直す
  if (!timeSynced && localMs() - lastSyncTryMs > 5000) {
    lastSyncTryMs = localMs();
    timeSynced = syncTime();
  }
}

// ---------- カメラ ----------
static bool cameraStart() {
  camera_config_t c = {};
  c.pin_pwdn = PWDN_GPIO_NUM;
  c.pin_reset = RESET_GPIO_NUM;
  c.pin_xclk = XCLK_GPIO_NUM;
  c.pin_sccb_sda = SIOD_GPIO_NUM;
  c.pin_sccb_scl = SIOC_GPIO_NUM;
  c.pin_d7 = Y9_GPIO_NUM;
  c.pin_d6 = Y8_GPIO_NUM;
  c.pin_d5 = Y7_GPIO_NUM;
  c.pin_d4 = Y6_GPIO_NUM;
  c.pin_d3 = Y5_GPIO_NUM;
  c.pin_d2 = Y4_GPIO_NUM;
  c.pin_d1 = Y3_GPIO_NUM;
  c.pin_d0 = Y2_GPIO_NUM;
  c.pin_vsync = VSYNC_GPIO_NUM;
  c.pin_href = HREF_GPIO_NUM;
  c.pin_pclk = PCLK_GPIO_NUM;
  c.xclk_freq_hz = 20000000;
  c.ledc_timer = LEDC_TIMER_0;
  c.ledc_channel = LEDC_CHANNEL_0;
  c.pixel_format = PIXFORMAT_JPEG;
  c.frame_size = FRAMESIZE_VGA;  // 640x480
  c.jpeg_quality = 12;
  c.fb_count = 2;
  c.fb_location = CAMERA_FB_IN_PSRAM;
  c.grab_mode = CAMERA_GRAB_LATEST;  // 古いコマをためず、利用できる最新のコマを使う
  esp_err_t err = esp_camera_init(&c);
  if (err != ESP_OK) {
    serialLogf("[cam] 起動できない err=0x%x\n", err);
    return false;
  }
  sensor_t *s = esp_camera_sensor_get();
  cameraPid = s ? s->id.PID : 0;
  serialLogf("[cam] 起動 PID=0x%04x (%s)\n", cameraPid,
                cameraPid == OV3660_PID   ? "OV3660"
                : cameraPid == OV5640_PID ? "OV5640"
                                          : "?");
  return true;
}

static void cameraStop() {
  esp_camera_deinit();
  serialLogln("[cam] 止めた");
}

static int64_t nextFrameMs = 0;

static void frameTick() {
  int64_t now = localMs();
  const uint32_t intervalMs = trial.active ? (trial.targetFps ? (1000 + trial.targetFps / 2) / trial.targetFps : 0) : FRAME_INTERVAL_MS;
  if (intervalMs) {
    if (now < nextFrameMs) return;
    int64_t plannedMs = nextFrameMs;
    frameScheduleLateTiming.add((uint32_t)(now - plannedMs));
    nextFrameMs += intervalMs;
    if (nextFrameMs <= now) {
      uint32_t skipped = (uint32_t)((now - nextFrameMs) / intervalMs + 1);
      frameScheduleSkipped += skipped;
      if (trial.active) {
        trial.captureScheduleSkipped += skipped;
        if (trial.profile != 'A') trial.sendOmitted += skipped;
      }
      nextFrameMs = now + intervalMs;  // 遅れたら今から数え直す
    }
  }

  uint32_t seq = frameSeq++;
  bool captureOnlyTrial = trial.active && trial.profile == 'A';
  if (!cameraOn || (!captureOnlyTrial && (!wifiUp || !timeSynced))) {
    frameCnt.drop++;
    if (trial.active && !captureOnlyTrial) trial.sendOmitted++;
    return;
  }
  uint32_t captureStartedMs = millis();
  camera_fb_t *fb = esp_camera_fb_get();
  frameCaptureMsLast = millis() - captureStartedMs;
  if (!fb) {
    captureFail++;
    frameCnt.drop++;
    if (trial.active) trial.captureFail++;
    return;
  }
  int64_t capLocal = (int64_t)fb->timestamp.tv_sec * 1000 + fb->timestamp.tv_usec / 1000;
  int64_t capturedServerMs = trial.active && !trial.serverEpoch ? capLocal : toServerMs(capLocal);
  // Count and send only frames whose camera-driver timestamp belongs to the
  // fixed trial window. This also rejects pre-trial frames still in the camera
  // buffer and frames acquired after the 60-second deadline.
  if (trial.active && (capturedServerMs < trial.startMs ||
                       capturedServerMs >= trial.startMs + TRIAL_DURATION_MS)) {
    esp_camera_fb_return(fb);
    return;
  }
  int64_t sensorAge = localMs() - capLocal;
  uint32_t sensorAgeMs = (uint32_t)(sensorAge > 0 ? sensorAge : 0);
  bool ok = false;
  int32_t postRssiDbm = wifiUp ? WiFi.RSSI() : 0;
  if (!trial.active || trial.profile != 'A') {
    uint32_t postStartedUs = micros();
    uint32_t postStartedMs = millis();
    ok = postBody(http, netClient, "/v0/frame", "image/jpeg", fb->buf, fb->len, seq,
                  capturedServerMs);
    framePostUsLast = micros() - postStartedUs;
    framePostMsLast = millis() - postStartedMs;
    netClient.finishRequestMetrics(framePostUsLast);
    frameHttpTiming.add(framePostMsLast);
  } else {
    framePostMsLast = 0;
  }
  size_t jpegBytes = fb->len;
  esp_camera_fb_return(fb);
  if (trial.active) {
    trial.captureOk++;
    trial.jpegBytes += jpegBytes;
    if (jpegBytes > trial.jpegMax) trial.jpegMax = jpegBytes;
    uint32_t capMs = frameCaptureMsLast;
    if (capMs > 2048) capMs = 2048;
    trial.captureBins[capMs]++;
    trial.captureDurationSum += frameCaptureMsLast;
    if (frameCaptureMsLast > trial.captureDurationMax) trial.captureDurationMax = frameCaptureMsLast;
    uint32_t ageMs = sensorAgeMs > 2048 ? 2048 : sensorAgeMs;
    trial.sensorAgeSum += sensorAgeMs;
    if (sensorAgeMs > trial.sensorAgeMax) trial.sensorAgeMax = sensorAgeMs;
    if (trial.lastCapturedMs > 0 && capturedServerMs >= trial.lastCapturedMs) {
      int64_t rawInterval = capturedServerMs - trial.lastCapturedMs;
      uint32_t interval = (uint32_t)(rawInterval > 8192 ? 8192 : rawInterval);
      trial.intervalBins[interval]++;
      trial.intervalN++;
      if (rawInterval > 8192) trial.intervalOverflow++;
      uint32_t actualInterval = (uint64_t)rawInterval > UINT32_MAX ? UINT32_MAX : (uint32_t)rawInterval;
      if (actualInterval > trial.intervalMax) trial.intervalMax = actualInterval;
    }
    trial.lastCapturedMs = capturedServerMs;
    if (trial.profile != 'A') {
      if (ok) trial.txOk++;
      else trial.txFail++;
    }
  }
  if (!trial.active || trial.profile != 'A') {
    if (ok) frameCnt.ok++;
    else frameCnt.fail++;
    const uint64_t writeUs = netClient.bodyWriteUs;
    const uint32_t unclassifiedUs = framePostUsLast > writeUs ? framePostUsLast - (uint32_t)writeUs : 0;
    serialLogf("[frame-tx] device=%s seq=%u captured_ms=%lld done_ms=%lld ok=%u tx_n=%u trial_id=%u jpeg_bytes=%u cap_ms=%u http_ms=%u sensor_age_ms=%u rssi_dbm=%ld post_total_us=%u body_write_us=%llu body_write_calls=%u body_write_zero=%u body_write_bytes=%u unclassified_us=%u\n",
                  DEVICE_ID, (unsigned)seq, (long long)capturedServerMs, (long long)toServerMs(localMs()),
                  ok ? 1u : 0u, (unsigned)(frameCnt.ok + frameCnt.fail), trial.active ? (unsigned)trial.id : 0u, (unsigned)jpegBytes,
                  (unsigned)frameCaptureMsLast, (unsigned)framePostMsLast, (unsigned)sensorAgeMs, (long)postRssiDbm,
                  (unsigned)framePostUsLast, (unsigned long long)writeUs, (unsigned)netClient.bodyWriteCalls,
                  (unsigned)netClient.bodyWriteZeroReturns, (unsigned)netClient.bodyWriteBytes, (unsigned)unclassifiedUs);
    netClient.printPhase("frame", seq, capturedServerMs,
                         trial.active ? (unsigned)trial.id : 0u, framePostUsLast);
  }
}

// ---------- マイク（録音タスク） ----------
// I2S はこのタスクだけが触る。メインは micWanted を切り替えるだけ。
static I2SClass i2s;

static void audioTask(void *) {
  AudioChunk cur = {nullptr, 0, 0, 0};
  size_t filled = 0;
  for (;;) {
    if (micWanted && !micOn) {
      i2s.setPinsPdmRx(PIN_MIC_CLK, PIN_MIC_DATA);
      if (i2s.begin(I2S_MODE_PDM_RX, AUDIO_RATE, I2S_DATA_BIT_WIDTH_16BIT, I2S_SLOT_MODE_MONO)) {
        micOn = true;
        filled = 0;
        serialLogln("[mic] 起動");
      } else {
        serialLogln("[mic] 起動できない");
        vTaskDelay(pdMS_TO_TICKS(5000));
        continue;
      }
    } else if (!micWanted && micOn) {
      i2s.end();
      micOn = false;
      if (cur.buf) {
        xQueueSend(audioFree, &cur, 0);
        cur.buf = nullptr;
      }
      serialLogln("[mic] 止めた");
    }
    if (!micOn) {
      vTaskDelay(pdMS_TO_TICKS(100));
      continue;
    }

    // 1秒分の始まり：空いているバッファを取る。無ければ読み捨てて数える
    if (filled == 0 && cur.buf == nullptr) {
      if (xQueueReceive(audioFree, &cur, 0) != pdTRUE) cur.buf = nullptr;
    }
    if (cur.buf == nullptr && audioDiscard == nullptr) {  // メモリが取れなかった
      vTaskDelay(pdMS_TO_TICKS(1000));
      continue;
    }
    uint8_t *dst = cur.buf ? cur.buf + filled : audioDiscard + filled;
    size_t n = i2s.readBytes((char *)dst, AUDIO_READ_BYTES);
    filled += n;
    if (filled < AUDIO_CHUNK_BYTES) continue;

    // 1秒分たまった。最後のサンプルが届いた時刻から1秒戻したのを始まりにする
    int64_t startLocal = localMs() - 1000;
    uint32_t seq = audioSeq++;
    filled = 0;
    if (cur.buf == nullptr) {
      audioDrop++;  // 送信が追いつかずバッファが無かった
      continue;
    }
    cur.seq = seq;
    cur.startLocalMs = startLocal;
    cur.trialId = audioCaptureTrialId;
    if (wifiUp && timeSynced) {
      xQueueSend(audioFull, &cur, 0);  // キューの長さ = バッファの数なので必ず入る
    } else {
      audioDrop++;
      xQueueSend(audioFree, &cur, 0);
    }
    cur.buf = nullptr;
  }
}

static void audioSenderTask(void *) {
  audioHttp.setReuse(true);
  for (;;) {
    AudioChunk c;
    if (xQueueReceive(audioFull, &c, portMAX_DELAY) != pdTRUE) continue;
    portENTER_CRITICAL(&audioStatsMux);
    audioSendBusy = true;
    portEXIT_CRITICAL(&audioStatsMux);
    bool ok = false;
    uint32_t postMs = 0;
    uint32_t postUs = 0;
    int32_t postRssiDbm = wifiUp ? WiFi.RSSI() : 0;
    const int64_t capturedServerMs = toServerMs(c.startLocalMs);
    audioNetClient.resetRequestMetrics();
    if (wifiUp) {
      uint32_t postStartedUs = micros();
      uint32_t postStartedMs = millis();
      ok = postBody(audioHttp, audioNetClient, "/v0/audio", "application/octet-stream",
                    c.buf, AUDIO_CHUNK_BYTES, c.seq, capturedServerMs);
      postUs = micros() - postStartedUs;
      postMs = millis() - postStartedMs;
    }
    audioNetClient.finishRequestMetrics(postUs);
    portENTER_CRITICAL(&audioStatsMux);
    if (ok) audioCnt.ok++;
    else audioCnt.fail++;
    if (wifiUp) audioHttpTiming.add(postMs);
    portEXIT_CRITICAL(&audioStatsMux);
    const uint64_t writeUs = audioNetClient.bodyWriteUs;
    const uint32_t unclassifiedUs = postUs > writeUs ? postUs - (uint32_t)writeUs : 0;
    serialLogf("[audio-tx] device=%s seq=%u captured_ms=%lld done_ms=%lld ok=%u bytes=%u http_ms=%u rssi_dbm=%ld post_total_us=%u body_write_us=%llu body_write_calls=%u body_write_zero=%u body_write_bytes=%u unclassified_us=%u\n",
                  DEVICE_ID, (unsigned)c.seq, (long long)capturedServerMs,
                  (long long)toServerMs(localMs()), ok ? 1u : 0u, (unsigned)AUDIO_CHUNK_BYTES,
                  (unsigned)postMs, (long)postRssiDbm, (unsigned)postUs, (unsigned long long)writeUs,
                  (unsigned)audioNetClient.bodyWriteCalls, (unsigned)audioNetClient.bodyWriteZeroReturns,
                  (unsigned)audioNetClient.bodyWriteBytes, (unsigned)unclassifiedUs);
    audioNetClient.printPhase("audio", c.seq, capturedServerMs, c.trialId, postUs);
    xQueueSend(audioFree, &c, 0);
    portENTER_CRITICAL(&audioStatsMux);
    audioSendBusy = false;
    portEXIT_CRITICAL(&audioStatsMux);
  }
}

// ---------- モードの切り替え ----------
static void applyMode(Mode m) {
  mode = m;
  bool wantCam = modeHasFrame(m);
  if (wantCam && !cameraOn) cameraOn = cameraStart();
  else if (!wantCam && cameraOn) {
    cameraStop();
    cameraOn = false;
  }
  nextFrameMs = localMs();
  micWanted = modeHasAudio(m);
  serialLogf("[mode] %d（1=静止画＋音声 2=静止画のみ 3=音声のみ 4=待機）\n", (int)m);
}

static void startTrial(char profile, uint8_t fps) {
  if (trial.active || !strchr("ABC", profile) || ((profile == 'A' || profile == 'C') ? fps != 0 && fps != 5 && fps != 10 && fps != 15 && fps != 20
                                                                                       : fps != 5 && fps != 10 && fps != 15 && fps != 20)) {
    serialLogln("[trial] invalid_or_busy; use: trial A|C max|5|10|15|20, trial B 5|10|15|20");
    return;
  }
  if (profile != 'A' && (!wifiUp || !timeSynced)) {
    serialLogln("[trial] not_ready; profile B/C need Wi-Fi and time sync");
    return;
  }
  modeBeforeTrial = mode;
  // First stop audio capture and let prior queued chunks finish before timing starts.
  applyMode(MODE_FRAME);
  if (!cameraOn) {
    applyMode(modeBeforeTrial);
    serialLogln("[trial] camera_start_failed");
    return;
  }
  uint32_t micStopStarted = millis();
  while (micOn && millis() - micStopStarted < 2000) vTaskDelay(pdMS_TO_TICKS(20));
  if (micOn) {
    applyMode(modeBeforeTrial);
    serialLogln("[trial] not_ready; microphone did not stop for setup");
    return;
  }
  uint32_t drainStarted = millis();
  bool drained = false;
  do {
    bool busy;
    portENTER_CRITICAL(&audioStatsMux);
    busy = audioSendBusy;
    portEXIT_CRITICAL(&audioStatsMux);
    if (!busy && uxQueueMessagesWaiting(audioFull) == 0) {
      vTaskDelay(pdMS_TO_TICKS(50));
      portENTER_CRITICAL(&audioStatsMux);
      busy = audioSendBusy;
      portEXIT_CRITICAL(&audioStatsMux);
      drained = !busy && uxQueueMessagesWaiting(audioFull) == 0;
    } else {
      vTaskDelay(pdMS_TO_TICKS(20));
    }
  } while (!drained && millis() - drainStarted < 12000);
  if (!drained) {
    applyMode(modeBeforeTrial);
    serialLogln("[trial] not_ready; audio sender did not drain in 12s");
    return;
  }
  if (profile == 'C') {
    applyMode(MODE_AV);
    uint32_t micWaitStarted = millis();
    while (!micOn && millis() - micWaitStarted < 3000) vTaskDelay(pdMS_TO_TICKS(20));
    if (!micOn) {
      applyMode(modeBeforeTrial);
      serialLogln("[trial] not_ready; microphone did not start");
      return;
    }
  }
  audioCaptureTrialId = 0;
  memset(&trial, 0, sizeof(trial));
  trial.active = true;
  trial.profile = profile;
  trial.targetFps = fps;
  trial.id = trialNextId++;
  trial.serverEpoch = timeSynced;
  trial.startMs = trial.serverEpoch ? toServerMs(localMs()) : localMs();
  audioCaptureTrialId = profile == 'C' ? trial.id : 0;
  if (profile == 'A') {
    WiFi.setAutoReconnect(false);
  }
  portENTER_CRITICAL(&audioStatsMux);
  trial.audioOkStart = audioCnt.ok;
  trial.audioFailStart = audioCnt.fail;
  portEXIT_CRITICAL(&audioStatsMux);
  trial.audioDropStart = audioDrop;
  uint32_t rateLimitMs = fps ? (1000 + fps / 2) / fps : 0;
  serialLogf("[trial] stage=start device=%s id=%u profile=%c target_fps=%u rate_limit_ms=%u duration_s=60 time_basis=%s start_ms=%lld jpeg=640x480 quality=12 xclk_hz=20000000 audio=%u\n",
                DEVICE_ID, (unsigned)trial.id, profile, (unsigned)fps, (unsigned)rateLimitMs,
                trial.serverEpoch ? "server_epoch" : "xiao_uptime",
                (long long)trial.startMs, profile == 'C' ? 1u : 0u);
}

static void finishTrial(const char *reason) {
  if (!trial.active) return;
  int64_t finalizedMs = trialNowMs();
  int64_t endMs = finalizedMs;
  if (strcmp(reason, "60s") == 0) endMs = trial.startMs + TRIAL_DURATION_MS;
  trial.summaryOutput = true;
  trial.active = false;
  audioCaptureTrialId = 0;
  Counts audioSnapshot;
  portENTER_CRITICAL(&audioStatsMux);
  audioSnapshot = audioCnt;
  portEXIT_CRITICAL(&audioStatsMux);
  uint32_t audioOk = audioSnapshot.ok - trial.audioOkStart;
  uint32_t audioFail = audioSnapshot.fail - trial.audioFailStart;
  uint32_t audioDropped = (uint32_t)audioDrop - trial.audioDropStart;
  int64_t durationMs = endMs - trial.startMs;
  if (durationMs < 1) durationMs = 1;
  double durationS = durationMs / 1000.0;
  uint32_t intervalP50 = histogramQuantile(trial.intervalBins, 8192, trial.intervalN, 50, 100);
  uint32_t intervalP95 = histogramQuantile(trial.intervalBins, 8192, trial.intervalN, 95, 100);
  uint32_t capP50 = histogramQuantile(trial.captureBins, 2048, trial.captureOk, 50, 100);
  uint32_t capP95 = histogramQuantile(trial.captureBins, 2048, trial.captureOk, 95, 100);
  double fps = trial.captureOk / durationS;
  uint32_t rateLimitMs = trial.targetFps ? (1000 + trial.targetFps / 2) / trial.targetFps : 0;
  // Keep each record short: USB CDC TX buffering and concurrent driver logs
  // can truncate a single long printf. The battery-mode timeout is zero, so
  // grant the summary a bounded flush timeout after measurement has ended.
#if ARDUINO_USB_CDC_ON_BOOT && ARDUINO_USB_MODE
  Serial.setTxTimeoutMs(1000);
#endif
  serialLogf("[trial] stage=end id=%u reason=%s profile=%c target_fps=%u rate_limit_ms=%u achieved_fps=%.3f time_basis=%s start_ms=%lld end_ms=%lld duration_ms=%lld capture_ok=%u capture_fail=%u capture_schedule_skipped=%u\n",
                (unsigned)trial.id, reason, trial.profile, (unsigned)trial.targetFps,
                (unsigned)rateLimitMs, fps, trial.serverEpoch ? "server_epoch" : "xiao_uptime",
                (long long)trial.startMs, (long long)endMs, (long long)durationMs,
                (unsigned)trial.captureOk, (unsigned)trial.captureFail, (unsigned)trial.captureScheduleSkipped);
  serialLogFlush();
  serialLogf("[trial] stage=quality id=%u jpeg_avg_bytes=%u jpeg_max_bytes=%u\n",
                (unsigned)trial.id, trial.captureOk ? (unsigned)(trial.jpegBytes / trial.captureOk) : 0u,
                (unsigned)trial.jpegMax);
  serialLogFlush();
  serialLogf("[trial] stage=timing id=%u capture_ms_avg=%u capture_ms_p50=%u capture_ms_p95=%u capture_ms_max=%u sensor_age_ms_avg=%u sensor_age_ms_max=%u\n",
                (unsigned)trial.id, trial.captureOk ? (unsigned)(trial.captureDurationSum / trial.captureOk) : 0u,
                (unsigned)capP50, (unsigned)capP95, (unsigned)trial.captureDurationMax,
                trial.captureOk ? (unsigned)(trial.sensorAgeSum / trial.captureOk) : 0u, (unsigned)trial.sensorAgeMax);
  serialLogFlush();
  uint32_t fbOverflow;
  portENTER_CRITICAL(&trialLogMux);
  fbOverflow = trial.fbOverflow;
  portEXIT_CRITICAL(&trialLogMux);
  serialLogf("[trial] stage=interval id=%u frame_interval_ms_p50=%u frame_interval_ms_p95=%u frame_interval_ms_max=%u frame_interval_overflow_gt8192=%u fb_ovf=%u\n",
                (unsigned)trial.id, (unsigned)intervalP50, (unsigned)intervalP95,
                (unsigned)trial.intervalMax, (unsigned)trial.intervalOverflow, (unsigned)fbOverflow);
  serialLogFlush();
  serialLogf("[trial] stage=io id=%u tx_ok=%u tx_fail=%u tx_omitted=%u audio_ok=%u audio_fail=%u audio_drop=%u\n",
                (unsigned)trial.id, (unsigned)trial.txOk, (unsigned)trial.txFail, (unsigned)trial.sendOmitted,
                trial.profile == 'C' ? (unsigned)audioOk : 0u,
                trial.profile == 'C' ? (unsigned)audioFail : 0u,
                trial.profile == 'C' ? (unsigned)audioDropped : 0u);
  serialLogFlush();
#if ARDUINO_USB_CDC_ON_BOOT && ARDUINO_USB_MODE
  Serial.setTxTimeoutMs(0);
#endif
  if (trial.profile == 'A') {
    WiFi.setAutoReconnect(true);
    lastSyncTryMs = -100000;  // resume time sync immediately after the trial
  }
  trial.summaryOutput = false;
  // Restore the pre-trial mode only after emitting the summary.
  applyMode(modeBeforeTrial);
}

static void handleSerial() {
  static char line[48];
  static size_t used = 0;
  while (Serial.available()) {
    int ch = Serial.read();
    if (ch == '\r') continue;
    if (ch == '\n') {
      line[used] = '\0';
      if (used == 1 && line[0] >= '1' && line[0] <= '4') {
        Mode m = (Mode)(line[0] - '0');
        prefs.putUChar("mode", (uint8_t)m);  // 既存の通常モード選択だけ保存
        applyMode(m);
      } else {
        char profile = 0;
        char rate[12] = {};
        if (strcmp(line, "wifi ps status") == 0) {
          reportWifiPs("status");
        } else if (strcmp(line, "wifi ps none") == 0) {
          setWifiPs(WIFI_PS_NONE, "none");
        } else if (strcmp(line, "wifi ps current") == 0) {
          if (initialWifiPsCaptured) setWifiPs(initialWifiPs, "current");
          else serialLogln("[wifi-ps] stage=current initial_not_captured");
        } else if (sscanf(line, "trial %c %11s", &profile, rate) == 2) {
          bool digits = rate[0] != '\0' && strspn(rate, "0123456789") == strlen(rate);
          bool maxRate = strcmp(rate, "max") == 0 && (profile == 'A' || profile == 'C');
          if (digits || maxRate) startTrial(profile, maxRate ? 0 : (uint8_t)atoi(rate));
          else serialLogln("[trial] invalid_rate; use max for profile A/C or fps 5/10/15/20");
        } else if (strcmp(line, "trial stop") == 0) {
          finishTrial("manual");
        } else if (used) {
          serialLogln("[cmd] use: wifi ps status|current|none; trial A|C max|5|10|15|20; trial B 5|10|15|20; trial stop");
        }
      }
      used = 0;
    } else if (used + 1 < sizeof(line)) {
      line[used++] = (char)ch;
    }
  }
}

// ---------- 状態の表示 ----------
static void printStatus() {
  Counts audioCountsSnapshot;
  TimingWindow audioTimingSnapshot;
  uint32_t logDropped, logMaxWriteUs;
  uint8_t logQueueHighWater;
  portENTER_CRITICAL(&audioStatsMux);
  audioCountsSnapshot = audioCnt;
  audioTimingSnapshot = audioHttpTiming;
  audioHttpTiming.clear();
  portEXIT_CRITICAL(&audioStatsMux);
  serialLogStats(logDropped, logQueueHighWater, logMaxWriteUs);
  serialLogf(
      "[status] up=%llus mode=%d wifi=%s rssi=%d time=%s cam=%s mic=%s | "
      "frame seq_next=%u ok=%u fail=%u drop=%u capfail=%u cap_ms=%u post_ms=%u | audio ok=%u fail=%u drop=%u | "
      "http_ms frame_avg=%u frame_max=%u frame_n=%u audio_avg=%u audio_max=%u audio_n=%u | "
      "schedule_late_ms_avg=%u schedule_late_ms_max=%u schedule_n=%u schedule_skipped=%u | "
      "reconnect=%u heap=%u minheap=%u psram=%u | serial_log dropped=%u queue_high_water=%u max_write_us=%u\n",
      (unsigned long long)(localMs() / 1000), (int)mode, wifiUp ? "ok" : "down",
      wifiUp ? (int)WiFi.RSSI() : 0, timeSynced ? "ok" : "no",
      modeHasFrame(mode) ? (cameraOn ? "on" : "err") : "off",
      modeHasAudio(mode) ? (micOn ? "on" : "wait") : "off", (unsigned)frameSeq,
      (unsigned)frameCnt.ok,
      (unsigned)frameCnt.fail, (unsigned)frameCnt.drop, (unsigned)captureFail,
      (unsigned)frameCaptureMsLast, (unsigned)framePostMsLast,
      (unsigned)audioCountsSnapshot.ok, (unsigned)audioCountsSnapshot.fail, (unsigned)audioDrop,
      frameHttpTiming.averageMs(), frameHttpTiming.maxMs, frameHttpTiming.count,
      audioTimingSnapshot.averageMs(), audioTimingSnapshot.maxMs, audioTimingSnapshot.count,
      frameScheduleLateTiming.averageMs(), frameScheduleLateTiming.maxMs,
      frameScheduleLateTiming.count, frameScheduleSkipped,
      (unsigned)reconnects,
      (unsigned)ESP.getFreeHeap(), (unsigned)ESP.getMinFreeHeap(), (unsigned)ESP.getFreePsram(),
      (unsigned)logDropped, (unsigned)logQueueHighWater, (unsigned)logMaxWriteUs);
  frameHttpTiming.clear();
  frameScheduleLateTiming.clear();
  frameScheduleSkipped = 0;
  if (trial.active) {
    serialLogf("[trial-status] id=%u profile=%c target_fps=%u elapsed_ms=%lld capture_ok=%u capture_fail=%u tx_ok=%u tx_fail=%u tx_omitted=%u audio_ok=%u audio_fail=%u audio_drop=%u\n",
                  (unsigned)trial.id, trial.profile, (unsigned)trial.targetFps,
                  (long long)(trialNowMs() - trial.startMs), (unsigned)trial.captureOk,
                  (unsigned)trial.captureFail, (unsigned)trial.txOk, (unsigned)trial.txFail,
                  (unsigned)trial.sendOmitted,
                  trial.profile == 'C' ? (unsigned)(audioCountsSnapshot.ok - trial.audioOkStart) : 0u,
                  trial.profile == 'C' ? (unsigned)(audioCountsSnapshot.fail - trial.audioFailStart) : 0u,
                  trial.profile == 'C' ? (unsigned)((uint32_t)audioDrop - trial.audioDropStart) : 0u);
  }
}

// 起動時にモードの番号だけ LED を点滅させる（電池につないでシリアルが見えないときの確認用）
static void blinkMode(int n) {
  pinMode(LED_BUILTIN, OUTPUT);
  for (int i = 0; i < n; i++) {
    digitalWrite(LED_BUILTIN, LOW);  // XIAO の LED は LOW で点く
    delay(200);
    digitalWrite(LED_BUILTIN, HIGH);
    delay(300);
  }
}

static uint8_t *allocBuf(size_t n) {
  uint8_t *p = (uint8_t *)ps_malloc(n);
  if (!p) p = (uint8_t *)malloc(n);
  if (!p) serialLogln("[boot] 音声のバッファを取れない");
  return p;
}

void setup() {
  Serial.begin(115200);
  if (!startSerialLogTask()) {
    Serial.println("[boot] serial log queue/task initialization failed");
    while (true) delay(1000);
  }
  esp_log_set_vprintf(trialLogVprintf);
#if ARDUINO_USB_CDC_ON_BOOT && ARDUINO_USB_MODE
  Serial.setTxTimeoutMs(0);  // Mac につないでいないとき（電池のとき）に出力で止まらない
#endif
  delay(1500);
  serialLogf("\n[boot] Ability Cam XIAO v0\n");
  if (!psramFound()) serialLogln("[boot] PSRAM が無い：ボード設定で OPI PSRAM を有効にする");

  prefs.begin("xiao", false);
  uint8_t m = prefs.getUChar("mode", MODE_AV);
  if (m < MODE_AV || m > MODE_IDLE) m = MODE_AV;
  blinkMode(m);

  audioFree = xQueueCreate(AUDIO_BUF_COUNT, sizeof(AudioChunk));
  audioFull = xQueueCreate(AUDIO_BUF_COUNT, sizeof(AudioChunk));
  audioDiscard = allocBuf(AUDIO_CHUNK_BYTES);
  for (int i = 0; i < AUDIO_BUF_COUNT; i++) {
    AudioChunk c = {allocBuf(AUDIO_CHUNK_BYTES), 0, 0, 0};
    if (c.buf) xQueueSend(audioFree, &c, 0);
  }

  http.setReuse(true);
  wifiBegin();
  applyMode((Mode)m);
  BaseType_t senderStarted = xTaskCreatePinnedToCore(audioSenderTask, "audio-send", 6144,
                                                      nullptr, 3, nullptr, 0);
  if (senderStarted != pdPASS) {
    micWanted = false;
    serialLogln("[audio-send] タスクを起動できない");
  } else if (xTaskCreatePinnedToCore(audioTask, "audio", 4096, nullptr, 5, nullptr, 0) != pdPASS) {
    micWanted = false;
    serialLogln("[mic] タスクを起動できない");
  }
}

void loop() {
  static uint32_t lastStatus = 0;
  handleSerial();
  if (!(trial.active && trial.profile == 'A')) wifiMaintain();
  if (trial.active && trialNowMs() - trial.startMs >= TRIAL_DURATION_MS) finishTrial("60s");
  if (modeHasFrame(mode)) frameTick();
  if (millis() - lastStatus >= STATUS_INTERVAL_MS) {
    lastStatus = millis();
    printStatus();
  }
  if (trial.active && trial.profile == 'A' && trial.targetFps == 0) delay(0);
  else delay(10);
}
