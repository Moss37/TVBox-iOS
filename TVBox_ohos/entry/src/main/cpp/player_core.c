#include "player_core.h"

#include <limits.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include <libavcodec/avcodec.h>
#ifdef M3UTV_ENABLE_AVFILTER
#include <libavfilter/avfilter.h>
#include <libavfilter/buffersink.h>
#include <libavfilter/buffersrc.h>
#endif
#include <libavformat/avformat.h>
#include <libavutil/channel_layout.h>
#include <libavutil/error.h>
#include <libavutil/display.h>
#include <libavutil/hwcontext.h>
#include <libavutil/pixdesc.h>
#include <libavutil/hwcontext.h>
#include <libavutil/log.h>
#include <libavutil/mathematics.h>
#include <libavutil/opt.h>
#include <libswresample/swresample.h>
#include <libswscale/swscale.h>

/*
 * HarmonyOS hardware decode (OHCODEC) needs the on-screen OHNativeWindow bound
 * into the FFmpeg hw device context. Only the OHOS FFmpeg build ships this
 * header, so gate on its presence — the Android/Apple builds compile this file
 * unchanged with the OHCODEC path simply absent.
 */
#if defined(__has_include)
#  if __has_include(<libavutil/hwcontext_oh.h>)
#    include <libavutil/hwcontext_oh.h>
#    define M3UTV_HAVE_OHCODEC 1
#  endif
#endif

#include "player_asr.h"

/* One-line diagnostics from the shared core. Android routes these to logcat so
 * they sit alongside the host's own tags; other platforms use stderr. */
#ifdef __ANDROID__
#include <android/log.h>
#define M3UTV_LOGI(...) __android_log_print(ANDROID_LOG_INFO, "m3utv-core", __VA_ARGS__)
#elif defined(__OHOS__)
#include <hilog/log.h>
#define M3UTV_LOGI(...) OH_LOG_Print(LOG_APP, LOG_INFO, 0x0000, "M3UTVCore", __VA_ARGS__)
#else
#define M3UTV_LOGI(...) (fprintf(stderr, "m3utv-core: " __VA_ARGS__), fprintf(stderr, "\n"))
#endif

/*
 * Platform-independent playback core. This is a straight C port of the OHOS
 * FfmpegPlayer decode path: same demux/decode, same dedicated video thread,
 * same audio-clock A/V sync, same scale-mode geometry and subtitle cue
 * scheduling. Everything that touched an OHOS API (NativeWindow, AudioRenderer,
 * NAPI) is replaced by the host callback table; audio is drained through a PCM
 * ring the host pulls.
 */

#define M3UTV_MAX_PCM_BYTES (8 * 1024 * 1024)
#define M3UTV_MAX_VIDEO_QUEUE_BYTES (64 * 1024 * 1024)
#define M3UTV_SUBTITLE_STARTUP_LEAD_MS 5000

/*
 * libvlc-style resilience. A flaky IPTV source often fails to open on the first
 * try or drops packets mid-stream for a moment; libvlc retries rather than
 * giving up. The core mirrors that: it retries the open a few times with
 * exponential backoff, and rides out a short burst of read errors (re-emitting
 * "buffering") before surfacing a failure to the UI. FFmpeg's own protocol-level
 * reconnect (set in openInput) handles most HTTP drops without ever returning an
 * error; these bounds cover the cases it can't.
 */
#define M3UTV_OPEN_MAX_ATTEMPTS 3
#define M3UTV_OPEN_RETRY_BASE_MS 500
#define M3UTV_READ_MAX_RETRIES 3
#define M3UTV_READ_RETRY_DELAY_MS 300

/*
 * Playback-stall (rebuffering) detection. If neither the audio clock nor a new
 * picture has advanced for this long while we are supposed to be playing, the
 * input has underrun — tell the host to raise its loading indicator, then clear
 * it the moment progress resumes. This is how VLC surfaces buffering mid-stream,
 * distinct from an open failure or a hard read error.
 */
#define M3UTV_STALL_ENTER_MS 700

/*
 * libvlc-style A/V clock behaviour. VLC never lets video block the pipeline: a
 * picture that arrives too late for the master (audio) clock is dropped so the
 * image catches up instead of accumulating delay, and it caps how far it will
 * wait for a future picture so a PTS discontinuity (common at live HLS segment
 * boundaries) can't freeze the screen.
 *
 * - LATE_DROP_MS: once the audio clock is this far past a picture's PTS, drop it
 *   (still decoded, so references stay intact — dropping only skips display).
 * - DISCONTINUITY_MS: if a picture's PTS is this far *ahead* of the play clock,
 *   treat it as a timeline jump: show it now and re-base the software clock
 *   rather than spin-waiting for a clock that will never reach it.
 */
#define M3UTV_VIDEO_LATE_DROP_MS 250
#define M3UTV_VIDEO_DISCONTINUITY_MS 4000
/* Never drop an unbounded run of pictures: after this many consecutive drops
 * show one anyway, so a persistent clock skew degrades to a low frame rate
 * rather than a frozen image. */
#define M3UTV_VIDEO_MAX_CONSECUTIVE_DROPS 48

/* Decoder-error resilience. A corrupt packet on a flaky IPTV feed should make
 * the decoder skip that frame and keep going, not tear playback down — VLC
 * rides through decode errors the same way. Only a sustained run of failures
 * (this many in a row, with no good frame in between) is treated as fatal. */
#define M3UTV_DECODE_MAX_ERRORS 60
/* After this many consecutive late-drops, ask the decoder to skip non-reference
 * frames (VLC hurry_up) so it can catch up; lifted as soon as we render again. */
#define M3UTV_VIDEO_HURRY_UP_DROPS 16
/* Packets fed to the interlace probe before giving up and calling the stream
 * progressive. Interlaced broadcast signals every frame, so a handful settles it. */
#define M3UTV_DEINT_PROBE_PACKETS 16

typedef struct VideoPacketNode {
  AVPacket *packet;
  struct VideoPacketNode *next;
} VideoPacketNode;

typedef struct SubtitleCue {
  int64_t id;
  int64_t startMs;
  int64_t endMs;
  int64_t mediaEndMs;
  int ready;
  int presented;
  int missed;
  struct SubtitleCue *next;
} SubtitleCue;

struct M3UTVPlayer {
  M3UTVPlayerHost host;
  void *ctx;

  pthread_t worker;
  int workerStarted;
  pthread_t videoWorker;
  int videoWorkerStarted;

  atomic_bool cancelled;
  atomic_int activeGeneration;
  atomic_llong deadlineMs;
  atomic_bool shuttingDown;
  atomic_bool playing;
  /* Whether the host has been told playback is rebuffering (mid-stream stall or
   * a read-error burst). Transitions are deduplicated so the loading indicator
   * is raised once and cleared once. */
  atomic_bool buffering;

  /* surface + scaling (host reports the size; window handle only for hw decode) */
  pthread_mutex_t surfaceMutex;
  int32_t surfaceWidth;
  int32_t surfaceHeight;
  int32_t scaleMode;
  void *nativeWindow;  /* opaque; only used to bind an OHCODEC hw decoder */
  int32_t videoWidth;
  int32_t videoHeight;
  int firstVideoFrame;
  /* rendered-frame-rate meter: counts presented pictures over a ~1s window and
   * emits an "fps" event so the host can show a health overlay. */
  int fpsFrameCount;
  int64_t fpsWindowStartMs;
  int32_t fpsLast;
  /* Total bytes read off the input stream since play started. The demux thread
   * accumulates it, the host thread reads it once a second to derive a network
   * speed -- so no privileged OS traffic API is needed (HarmonyOS's
   * statistics.getAllRxBytes requires the system_basic GET_NETWORK_STATS perm a
   * normal app can't hold). Plain int64_t: a benign read/write race is fine for
   * a display-only counter. */
  int64_t bytesRead;

  /* audio: PCM ring pulled by the host */
  pthread_mutex_t audioMutex;
  pthread_cond_t audioSpace;
  uint8_t *pcm;        /* circular PCM ring */
  size_t pcmCount;     /* bytes currently buffered */
  size_t pcmHead;      /* ring read offset */
  size_t pcmCapacity;
  int32_t outputSampleRate;
  int64_t audioBasePtsMs;
  int64_t audioFramesSubmitted;
  atomic_llong audioPlaybackPtsMs;
  /*
   * The audio clock the video thread paces against. `audioPlaybackPtsMs` only
   * moves when the host pulls PCM, which on Android happens once per AAudio
   * callback — 50-90 ms apart in practice. Pacing the video straight off that
   * staircase releases frames in bursts and shows them up to a frame and a half
   * late, which reads as judder. So the clock the pacer reads is a free-running
   * monotonic timeline (`audioClockValueMs` at `audioClockWallMs`) that is
   * nudged toward the pulled position; see audioClockInterpolatedMs.
   */
  atomic_llong audioClockValueMs;
  atomic_llong audioClockWallMs;
  atomic_llong audioClockOffset;
  atomic_int audioClockReady;
  SwrContext *swr;
  int audioConfigured;

  /* video packet queue between demux thread and video thread */
  pthread_mutex_t videoQueueMutex;
  pthread_cond_t videoQueueChanged;
  VideoPacketNode *videoHead;
  VideoPacketNode *videoTail;
  size_t videoQueueBytes;
  int videoQueueFinished;

  struct SwsContext *sws;
  uint8_t *rgba;
  size_t rgbaCapacity;
  /* persistent scratch for the scaled image, reused across frames instead of a
   * malloc/free per picture. */
  uint8_t *scaled;
  size_t scaledCapacity;
  /* cached sws colour setup so we only re-apply it when the source changes. */
  int swsColorspace;
  int swsColorRange;

  /* hardware decode (negotiated per stream; falls back to software) */
  enum AVPixelFormat hwPixFmt;
  enum AVHWDeviceType hwType;
  int32_t videoRotation;
  /* cached host zero-copy capability, resolved per format (0/1, -1 = unknown) */
  int nativeSwSupported;
  int nativeSwFormat;
  int nativeHwSupported;

  /*
   * Deinterlacing. Broadcast HD is commonly 1080i25: the container carries a
   * single 25fps stream whose pictures each hold two fields shot 20 ms apart.
   * Weaving those two fields into one frame leaves comb teeth on anything that
   * moved, so the decoder output is pushed through a yadif graph, which emits
   * the two fields as their own frames at 50fps. Owned by the video thread.
   */
#ifdef M3UTV_ENABLE_AVFILTER
  AVFilterGraph *deintGraph;
  AVFilterContext *deintSrc;
  AVFilterContext *deintSink;
#else
  void *deintGraph;
  void *deintSrc;
  void *deintSink;
#endif
  int deintEnabled;
  /*
   * Interlace decision taken from the bitstream rather than from the picture
   * (see probeInterlace): 0 undecided, 1 progressive, 2 interlaced. Only an
   * interlaced verdict switches yadif on.
   */
  int deintDecided;
  int deintScanCount;

  /* subtitles */
  M3UTVAsr *asr;
  pthread_mutex_t subtitleMutex;
  SubtitleCue *cueHead;
  SubtitleCue *cueTail;
  atomic_bool subtitleSyncEnabled;
  atomic_bool subtitlePriming;
  atomic_llong subtitleRecognizedThroughMs;
  atomic_llong nextSubtitleCueId;
  SwrContext *asrSwr;
  int32_t asrInputRate;
  int32_t asrInputFormat;
  int32_t asrInputChannels;
  int16_t *asrSamples;
  size_t asrSamplesCapacity;

  /* play parameters captured for the worker */
  char *playUrl;
  char *playUserAgent;
  char *playProxy;
  char *playHeaders;
  pthread_mutex_t headersMutex;
  int32_t playGeneration;
  int32_t playTimeoutMs;

  /* VOD pause / seek / position / duration */
  atomic_bool paused;
  atomic_llong pendingSeekMs;
  atomic_llong currentPositionMs;
  atomic_llong durationMs;
  atomic_int videoFlushSerial;
};

/* --- small helpers ----------------------------------------------------------- */

static int64_t nowMs(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static void sleepMs(int ms) {
  struct timespec ts;
  ts.tv_sec = ms / 1000;
  ts.tv_nsec = (long)(ms % 1000) * 1000000L;
  nanosleep(&ts, NULL);
}

static char *dupStr(const char *s) {
  if (s == NULL) return NULL;
  size_t n = strlen(s) + 1;
  char *out = (char *)malloc(n);
  if (out != NULL) memcpy(out, s, n);
  return out;
}

static int64_t frameTimeMs(const AVFrame *frame, const AVStream *stream) {
  if (frame == NULL || stream == NULL) return AV_NOPTS_VALUE;
  const int64_t ts = frame->best_effort_timestamp;
  if (ts == AV_NOPTS_VALUE) return AV_NOPTS_VALUE;
  AVRational ms = {1, 1000};
  return av_rescale_q(ts, stream->time_base, ms);
}

static int64_t subtitleDisplayEndMs(const char *text, int64_t startMs, int64_t mediaEndMs) {
  if (text == NULL || text[0] == '\0' || startMs < 0) return mediaEndMs;
  size_t characters = 0;
  for (const unsigned char *p = (const unsigned char *)text; *p != '\0'; ++p) {
    if ((*p & 0xC0) != 0x80 && *p > 0x20) ++characters;
  }
  int64_t readingMs = (int64_t)characters * 220;
  if (readingMs < 4000) readingMs = 4000;
  if (readingMs > 8000) readingMs = 8000;
  const int64_t end = startMs + readingMs;
  return end > mediaEndMs ? end : mediaEndMs;
}

static int playerCancelled(M3UTVPlayer *p, int32_t generation) {
  return atomic_load(&p->cancelled) || generation != atomic_load(&p->activeGeneration) ||
         atomic_load(&p->shuttingDown);
}

static void emitEvent(M3UTVPlayer *p, int32_t generation, const char *state, int32_t w, int32_t h,
                      int32_t code, const char *message) {
  if (generation != atomic_load(&p->activeGeneration) && strcmp(state, "released") != 0) return;
  if (p->host.on_event != NULL) {
    p->host.on_event(generation, state, w, h, code, message != NULL ? message : "", p->ctx);
  }
}

static void failPlayback(M3UTVPlayer *p, int32_t generation, int32_t code, const char *message) {
  emitEvent(p, generation, "error", p->videoWidth, p->videoHeight, code, message);
}

/*
 * Raise / clear the rebuffering ("loading") state, deduplicated so the host gets
 * exactly one "buffering" when a mid-stream stall begins and one "playing" when
 * it ends, no matter which thread (demux or video) notices first. Only used for
 * mid-stream stalls; the initial open/ready/first-frame events are emitted
 * directly and never touch this flag.
 */
static void enterBuffering(M3UTVPlayer *p, int32_t generation) {
  if (!atomic_exchange(&p->buffering, true)) {
    emitEvent(p, generation, "buffering", p->videoWidth, p->videoHeight, 0, "");
  }
}

static void exitBuffering(M3UTVPlayer *p, int32_t generation) {
  if (atomic_exchange(&p->buffering, false)) {
    emitEvent(p, generation, "playing", p->videoWidth, p->videoHeight, 0, "");
  }
}

/*
 * Count one just-presented picture and, once ~1s of wall time has elapsed, emit
 * the measured rendered frame rate as an "fps" event (fps carried in `code`).
 * Called on the video thread right after a frame is put on screen. Dropped
 * pictures are deliberately not counted, so this reflects what the viewer sees.
 */
static void countPresentedFrame(M3UTVPlayer *p, int32_t generation) {
  const int64_t now = nowMs();
  if (p->fpsWindowStartMs <= 0) { p->fpsWindowStartMs = now; p->fpsFrameCount = 0; }
  p->fpsFrameCount++;
  const int64_t elapsed = now - p->fpsWindowStartMs;
  if (elapsed >= 1000) {
    const int32_t fps = (int32_t)((int64_t)p->fpsFrameCount * 1000 / elapsed);
    if (fps != p->fpsLast) {
      p->fpsLast = fps;
      emitEvent(p, generation, "fps", p->videoWidth, p->videoHeight, fps, "");
    }
    p->fpsWindowStartMs = now;
    p->fpsFrameCount = 0;
  }
}

static const char *avErr(int code, char *buf, size_t bufLen) {
  if (av_strerror(code, buf, bufLen) < 0) {
    snprintf(buf, bufLen, "FFmpeg error %d", code);
  }
  return buf;
}

/* --- lifecycle --------------------------------------------------------------- */

static void ffmpegLogCallback(void *ptr, int level, const char *fmt, va_list vl) {
  (void)ptr;
  if (level > AV_LOG_WARNING) return;
  char line[512];
  vsnprintf(line, sizeof(line), fmt, vl);
  size_t len = strlen(line);
  while (len > 0 && (line[len - 1] == '\n' || line[len - 1] == '\r')) {
    line[--len] = '\0';
  }
  if (len > 0) {
    M3UTV_LOGI("ffmpeg[%{public}d]: %{public}s", level, line);
  }
}

M3UTVPlayer *m3utv_player_create(const M3UTVPlayerHost *host, void *ctx) {
  av_log_set_callback(ffmpegLogCallback);
  M3UTVPlayer *p = (M3UTVPlayer *)calloc(1, sizeof(M3UTVPlayer));
  if (p == NULL) return NULL;
  if (host != NULL) p->host = *host;
  p->ctx = ctx;
  pthread_mutex_init(&p->surfaceMutex, NULL);
  pthread_mutex_init(&p->audioMutex, NULL);
  pthread_cond_init(&p->audioSpace, NULL);
  pthread_mutex_init(&p->videoQueueMutex, NULL);
  pthread_cond_init(&p->videoQueueChanged, NULL);
  pthread_mutex_init(&p->subtitleMutex, NULL);
  p->scaleMode = M3UTV_SCALE_FIT;
  p->hwPixFmt = AV_PIX_FMT_NONE;
  p->hwType = AV_HWDEVICE_TYPE_NONE;
  p->nativeSwSupported = -1;
  p->nativeSwFormat = AV_PIX_FMT_NONE;
  p->nativeHwSupported = -1;
  p->swsColorspace = -1;
  p->swsColorRange = -1;
  p->audioBasePtsMs = -1;
  atomic_store(&p->audioPlaybackPtsMs, -1);
  atomic_store(&p->audioClockWallMs, 0);
  atomic_store(&p->audioClockValueMs, 0);
  atomic_store(&p->audioClockOffset, 0);
  atomic_store(&p->audioClockReady, 0);
  atomic_store(&p->nextSubtitleCueId, 1);
  atomic_store(&p->subtitleRecognizedThroughMs, -1);
  pthread_mutex_init(&p->headersMutex, NULL);
  atomic_store(&p->paused, false);
  atomic_store(&p->pendingSeekMs, -1);
  atomic_store(&p->currentPositionMs, 0);
  atomic_store(&p->durationMs, 0);
  atomic_store(&p->videoFlushSerial, 0);
  p->asr = m3utv_asr_create();
  if (p->asr == NULL) {
    pthread_mutex_destroy(&p->surfaceMutex);
    pthread_mutex_destroy(&p->audioMutex);
    pthread_cond_destroy(&p->audioSpace);
    pthread_mutex_destroy(&p->videoQueueMutex);
    pthread_cond_destroy(&p->videoQueueChanged);
    pthread_mutex_destroy(&p->subtitleMutex);
    free(p);
    return NULL;
  }
  return p;
}

void m3utv_player_set_surface_size(M3UTVPlayer *p, int32_t width, int32_t height) {
  if (p == NULL) return;
  pthread_mutex_lock(&p->surfaceMutex);
  p->surfaceWidth = width > 0 ? width : 0;
  p->surfaceHeight = height > 0 ? height : 0;
  pthread_mutex_unlock(&p->surfaceMutex);
}

void m3utv_player_set_scale_mode(M3UTVPlayer *p, int32_t mode) {
  if (p == NULL) return;
  pthread_mutex_lock(&p->surfaceMutex);
  p->scaleMode = (mode == M3UTV_SCALE_FILL || mode == M3UTV_SCALE_ZOOM) ? mode : M3UTV_SCALE_FIT;
  pthread_mutex_unlock(&p->surfaceMutex);
}

void m3utv_player_set_native_window(M3UTVPlayer *p, void *nativeWindow) {
  if (p == NULL) return;
  pthread_mutex_lock(&p->surfaceMutex);
  p->nativeWindow = nativeWindow;
  pthread_mutex_unlock(&p->surfaceMutex);
}

/* Audio clock in ms, derived from bytes the host has pulled. */
static int64_t audioPlaybackPositionMs(M3UTVPlayer *p) {
  return atomic_load(&p->audioPlaybackPtsMs);
}

/* Records the latest audio position the host pulled. The first call also starts
 * the free-running clock on that position; later calls only move the target the
 * clock is nudged toward, so the clock itself stays continuous. */
static void noteAudioClockAnchorAt(M3UTVPlayer *p, int64_t wallMs, int64_t positionMs) {
  const int64_t known = atomic_load(&p->audioPlaybackPtsMs);
  if (atomic_load(&p->audioClockReady) && known >= 0 && positionMs - known > 2000) {
    /* Discontinuity (seek): restart the clock rather than slewing across it. */
    atomic_store(&p->audioClockReady, 0);
  }
  atomic_store(&p->audioPlaybackPtsMs, positionMs);
  if (!atomic_load(&p->audioClockReady)) {
    atomic_store(&p->audioClockValueMs, positionMs);
    atomic_store(&p->audioClockWallMs, wallMs);
    atomic_store(&p->audioClockOffset, 0);
    atomic_store(&p->audioClockReady, 1);
  }
}

size_t m3utv_player_pull_audio(M3UTVPlayer *p, uint8_t *out, size_t bytes) {
  if (p == NULL || out == NULL || bytes == 0) return 0;
  if (atomic_load(&p->paused)) {
    memset(out, 0, bytes);
    return bytes;
  }
  pthread_mutex_lock(&p->audioMutex);
  if (atomic_load(&p->subtitlePriming)) { pthread_mutex_unlock(&p->audioMutex); return 0; }
  size_t wanted = bytes & ~(size_t)3;
  size_t count = (wanted < p->pcmCount ? wanted : p->pcmCount) & ~(size_t)3;
  if (count > 0) {
    size_t firstChunk = p->pcmCapacity - p->pcmHead;
    if (firstChunk > count) firstChunk = count;
    memcpy(out, p->pcm + p->pcmHead, firstChunk);
    if (count > firstChunk) memcpy(out + firstChunk, p->pcm, count - firstChunk);
    p->pcmHead = (p->pcmHead + count) % p->pcmCapacity;
    p->pcmCount -= count;
    p->audioFramesSubmitted += (int64_t)(count / 4);
    if (p->audioBasePtsMs >= 0 && p->outputSampleRate > 0) {
      const int64_t positionMs =
          p->audioBasePtsMs + p->audioFramesSubmitted * 1000 / p->outputSampleRate;
      noteAudioClockAnchorAt(p, nowMs(), positionMs);
    }
  }
  pthread_cond_broadcast(&p->audioSpace);
  pthread_mutex_unlock(&p->audioMutex);
  pthread_cond_broadcast(&p->videoQueueChanged);
  return count;
}

/*
 * Smooth audio clock for the video pacer.
 *
 * The raw position only moves when the host pulls PCM, which on Android is once
 * per AAudio callback — 50-90 ms apart in practice. Pacing the video straight
 * off that staircase releases frames in bursts and shows them up to a frame and
 * a half late, which reads as judder. So the clock the pacer reads advances at
 * real-time rate and only *bends* toward the audio position, rather than being
 * snapped onto it: nothing here ever moves the clock backwards or by more than
 * the wall time that actually elapsed, so the value the pacer sees is
 * continuous. It also tracks the true position, so A/V sync holds.
 */
static int64_t audioClockInterpolatedMs(M3UTVPlayer *p) {
  const int64_t wall = nowMs();
  const int64_t pulled = atomic_load(&p->audioPlaybackPtsMs);
  if (!atomic_load(&p->audioClockReady) || pulled < 0) return pulled;

  int64_t clock = atomic_load(&p->audioClockValueMs);
  const int64_t wallAt = atomic_load(&p->audioClockWallMs);
  clock += wall - wallAt;  /* always advance by the real elapsed time */

  int64_t off = atomic_load(&p->audioClockOffset);
  /* Nudge toward the audio position by a fraction of the error. The offset is
   * the smoothed part of that error and is carried forward, which is what keeps
   * the correction gradual instead of a step per pull. */
  const int64_t err = pulled - clock;
  off += (err - off) / 8;
  if (off > 2000) off = 2000;
  if (off < -2000) off = -2000;
  clock += off / 8;

  /* Never run away from the audio timeline; a gentle cap, not a snap. */
  if (clock > pulled + 150) clock = pulled + 150;

  atomic_store(&p->audioClockValueMs, clock);
  atomic_store(&p->audioClockWallMs, wall);
  atomic_store(&p->audioClockOffset, off);
  return clock;
}

/* --- subtitles --------------------------------------------------------------- */

static void clearCuesLocked(M3UTVPlayer *p) {
  SubtitleCue *cue = p->cueHead;
  while (cue != NULL) {
    SubtitleCue *next = cue->next;
    free(cue);
    cue = next;
  }
  p->cueHead = NULL;
  p->cueTail = NULL;
}

static void resetSubtitleSync(M3UTVPlayer *p) {
  pthread_mutex_lock(&p->subtitleMutex);
  clearCuesLocked(p);
  atomic_store(&p->subtitleRecognizedThroughMs, -1);
  pthread_mutex_unlock(&p->subtitleMutex);
}

/* whisper sink: queue a recognized segment as a pending cue (ported 1:1). */
static void asrSink(const char *text, const char *language, int64_t startMs, int64_t endMs,
                    void *ctx) {
  M3UTVPlayer *p = (M3UTVPlayer *)ctx;
  if (!atomic_load(&p->subtitleSyncEnabled)) return;
  const int64_t positionMs = atomic_load(&p->audioPlaybackPtsMs);
  if (startMs < 0 || endMs <= startMs) return;
  int64_t recognizedThrough = atomic_load(&p->subtitleRecognizedThroughMs);
  while (endMs > recognizedThrough &&
         !atomic_compare_exchange_weak(&p->subtitleRecognizedThroughMs, &recognizedThrough, endMs)) {
  }
  if (!atomic_load(&p->subtitlePriming) && positionMs >= 0 && positionMs >= endMs) return;
  const int64_t cueId = atomic_fetch_add(&p->nextSubtitleCueId, 1);
  const int hasText = text != NULL && text[0] != '\0';
  const int64_t displayEndMs = subtitleDisplayEndMs(text, startMs, endMs);
  pthread_mutex_lock(&p->subtitleMutex);
  if (hasText && p->cueTail != NULL && p->cueTail->startMs <= startMs &&
      p->cueTail->endMs > startMs) {
    p->cueTail->endMs = startMs;
  }
  SubtitleCue *cue = (SubtitleCue *)calloc(1, sizeof(SubtitleCue));
  if (cue != NULL) {
    cue->id = cueId;
    cue->startMs = startMs;
    cue->endMs = displayEndMs;
    cue->mediaEndMs = endMs;
    cue->missed = !hasText;
    if (p->cueTail != NULL) p->cueTail->next = cue; else p->cueHead = cue;
    p->cueTail = cue;
  }
  pthread_mutex_unlock(&p->subtitleMutex);
  if (p->host.on_subtitle != NULL) {
    p->host.on_subtitle(cueId, "recognized", text != NULL ? text : "",
                        language != NULL ? language : "", startMs, displayEndMs, p->ctx);
  }
}

int m3utv_player_start_subtitles(M3UTVPlayer *p, const char *modelPath, const char *language,
                                 char *errorOut, int errorCapacity) {
  if (p == NULL) return 0;
  resetSubtitleSync(p);
  atomic_store(&p->subtitleSyncEnabled, true);
  const int started = m3utv_asr_start(p->asr, modelPath, language, asrSink, p, errorOut, errorCapacity);
  if (!started) atomic_store(&p->subtitleSyncEnabled, false);
  return started;
}

void m3utv_player_stop_subtitles(M3UTVPlayer *p) {
  if (p == NULL) return;
  atomic_store(&p->subtitleSyncEnabled, false);
  atomic_store(&p->subtitlePriming, false);
  m3utv_asr_stop(p->asr);
  if (p->asrSwr != NULL) { swr_free(&p->asrSwr); p->asrSwr = NULL; }
  p->asrInputRate = 0;
  p->asrInputFormat = -1;
  p->asrInputChannels = 0;
  resetSubtitleSync(p);
  pthread_cond_broadcast(&p->audioSpace);
  pthread_cond_broadcast(&p->videoQueueChanged);
}

void m3utv_player_complete_subtitle(M3UTVPlayer *p, int64_t cueId) {
  if (p == NULL) return;
  const int64_t positionMs = audioPlaybackPositionMs(p);
  const int priming = atomic_load(&p->subtitlePriming);
  pthread_mutex_lock(&p->subtitleMutex);
  for (SubtitleCue *cue = p->cueHead; cue != NULL; cue = cue->next) {
    if (cue->id == cueId) {
      cue->ready = 1;
      if (!priming && positionMs >= 0 && positionMs >= cue->mediaEndMs) cue->missed = 1;
      break;
    }
  }
  pthread_mutex_unlock(&p->subtitleMutex);
  if (priming && positionMs >= 0 &&
      atomic_load(&p->subtitleRecognizedThroughMs) - positionMs >= M3UTV_SUBTITLE_STARTUP_LEAD_MS) {
    atomic_store(&p->subtitlePriming, false);
  }
  pthread_cond_broadcast(&p->audioSpace);
  pthread_cond_broadcast(&p->videoQueueChanged);
}

static void publishDueSubtitleEvents(M3UTVPlayer *p, int64_t positionMs) {
  pthread_mutex_lock(&p->subtitleMutex);
  for (SubtitleCue *cue = p->cueHead; cue != NULL; cue = cue->next) {
    if (positionMs >= cue->mediaEndMs && !cue->ready) cue->missed = 1;
    if (cue->ready && !cue->missed && !cue->presented && positionMs >= cue->startMs &&
        positionMs < cue->endMs) {
      cue->presented = 1;
      if (p->host.on_subtitle != NULL) {
        p->host.on_subtitle(cue->id, "present", "", "", cue->startMs, cue->endMs, p->ctx);
      }
    }
    if (positionMs >= cue->endMs && p->host.on_subtitle != NULL) {
      p->host.on_subtitle(cue->id, "clear", "", "", cue->startMs, cue->endMs, p->ctx);
    }
  }
  while (p->cueHead != NULL && positionMs >= p->cueHead->endMs) {
    SubtitleCue *front = p->cueHead;
    p->cueHead = front->next;
    if (p->cueHead == NULL) p->cueTail = NULL;
    free(front);
  }
  pthread_mutex_unlock(&p->subtitleMutex);
}

/* Resamples a decoded frame to 16 kHz mono S16 and feeds the ASR. */
static void feedSubtitleAudio(M3UTVPlayer *p, const AVFrame *frame, int64_t frameTimeMs) {
  if (!m3utv_asr_running(p->asr) || frame == NULL || frame->nb_samples <= 0) return;
  const int32_t inputRate = frame->sample_rate > 0 ? frame->sample_rate : 48000;
  const int32_t inputFormat = frame->format;
  const int32_t inputChannels = frame->ch_layout.nb_channels > 0 ? frame->ch_layout.nb_channels : 2;
  if (p->asrSwr == NULL || p->asrInputRate != inputRate || p->asrInputFormat != inputFormat ||
      p->asrInputChannels != inputChannels) {
    if (p->asrSwr != NULL) { swr_free(&p->asrSwr); p->asrSwr = NULL; }
    AVChannelLayout outputLayout = AV_CHANNEL_LAYOUT_MONO;
    AVChannelLayout inputLayout;
    memset(&inputLayout, 0, sizeof(inputLayout));
    const AVChannelLayout *sourceLayout = &frame->ch_layout;
    if (frame->ch_layout.nb_channels <= 0) {
      av_channel_layout_default(&inputLayout, 2);
      sourceLayout = &inputLayout;
    }
    const int allocated = swr_alloc_set_opts2(&p->asrSwr, &outputLayout, AV_SAMPLE_FMT_S16, 16000,
                                              sourceLayout, (enum AVSampleFormat)inputFormat,
                                              inputRate, 0, NULL);
    if (allocated < 0 || swr_init(p->asrSwr) < 0) {
      if (p->asrSwr != NULL) { swr_free(&p->asrSwr); p->asrSwr = NULL; }
      return;
    }
    p->asrInputRate = inputRate;
    p->asrInputFormat = inputFormat;
    p->asrInputChannels = inputChannels;
  }
  const int64_t delay = swr_get_delay(p->asrSwr, inputRate);
  const int64_t capacity64 = av_rescale_rnd(delay + frame->nb_samples, 16000, inputRate, AV_ROUND_UP);
  if (capacity64 <= 0 || capacity64 > (1 << 20)) return;
  const size_t capacity = (size_t)capacity64;
  if (capacity > p->asrSamplesCapacity) {
    int16_t *grown = (int16_t *)realloc(p->asrSamples, capacity * sizeof(int16_t));
    if (grown == NULL) return;
    p->asrSamples = grown;
    p->asrSamplesCapacity = capacity;
  }
  uint8_t *output[1];
  output[0] = (uint8_t *)p->asrSamples;
  const uint8_t **input = (const uint8_t **)frame->extended_data;
  const int samples = swr_convert(p->asrSwr, output, (int)capacity, input, frame->nb_samples);
  if (samples > 0) m3utv_asr_feed(p->asr, p->asrSamples, (size_t)samples, frameTimeMs);
}

/* --- audio ------------------------------------------------------------------- */

static void releaseAudio(M3UTVPlayer *p) {
  pthread_mutex_lock(&p->audioMutex);
  p->pcmCount = 0;
  p->pcmHead = 0;
  p->audioBasePtsMs = -1;
  p->audioFramesSubmitted = 0;
  atomic_store(&p->audioPlaybackPtsMs, -1);
  atomic_store(&p->audioClockReady, 0);
  const int wasConfigured = p->audioConfigured;
  p->audioConfigured = 0;
  pthread_mutex_unlock(&p->audioMutex);
  pthread_cond_broadcast(&p->audioSpace);
  if (wasConfigured && p->host.audio_stop != NULL) p->host.audio_stop(p->ctx);
  if (p->swr != NULL) { swr_free(&p->swr); p->swr = NULL; }
  p->outputSampleRate = 0;
}

/* Configures swr + tells the host to (re)open its stereo S16 output. */
static int configureAudio(M3UTVPlayer *p, AVFrame *frame, char *errBuf, size_t errLen) {
  const int inputRate = frame->sample_rate > 0 ? frame->sample_rate : 48000;
  if (p->audioConfigured && p->outputSampleRate == inputRate && p->swr != NULL) return 1;
  releaseAudio(p);
  AVChannelLayout outputLayout = AV_CHANNEL_LAYOUT_STEREO;
  AVChannelLayout inputLayout;
  memset(&inputLayout, 0, sizeof(inputLayout));
  const AVChannelLayout *sourceLayout = &frame->ch_layout;
  if (frame->ch_layout.nb_channels <= 0) {
    av_channel_layout_default(&inputLayout, 2);
    sourceLayout = &inputLayout;
  }
  int code = swr_alloc_set_opts2(&p->swr, &outputLayout, AV_SAMPLE_FMT_S16, inputRate,
                                 sourceLayout, (enum AVSampleFormat)frame->format, inputRate, 0, NULL);
  av_channel_layout_uninit(&inputLayout);
  if (code >= 0) code = swr_init(p->swr);
  if (code < 0) { avErr(code, errBuf, errLen); releaseAudio(p); return 0; }
  p->outputSampleRate = inputRate;
  p->audioConfigured = 1;
  if (p->host.audio_configure != NULL) p->host.audio_configure(inputRate, 2, p->ctx);
  return 1;
}

static int queueAudio(M3UTVPlayer *p, AVFrame *frame, int64_t frameTimeMs, char *errBuf, size_t errLen) {
  if (!configureAudio(p, frame, errBuf, errLen)) return 0;
  feedSubtitleAudio(p, frame, frameTimeMs);
  const int inputRate = frame->sample_rate > 0 ? frame->sample_rate : p->outputSampleRate;
  const int64_t delay = swr_get_delay(p->swr, inputRate);
  const int64_t capacity64 = av_rescale_rnd(delay + frame->nb_samples, p->outputSampleRate,
                                            inputRate, AV_ROUND_UP);
  if (capacity64 <= 0 || capacity64 > INT_MAX) { snprintf(errBuf, errLen, "Invalid converted audio size"); return 0; }
  const size_t maxBytes = (size_t)capacity64 * 4;
  uint8_t *converted = (uint8_t *)malloc(maxBytes);
  if (converted == NULL) { snprintf(errBuf, errLen, "Out of memory"); return 0; }
  uint8_t *output[1] = {converted};
  const uint8_t **input = (const uint8_t **)frame->extended_data;
  const int samples = swr_convert(p->swr, output, (int)capacity64, input, frame->nb_samples);
  if (samples < 0) { avErr(samples, errBuf, errLen); free(converted); return 0; }
  const size_t bytes = (size_t)samples * 4;
  if (bytes > M3UTV_MAX_PCM_BYTES) { snprintf(errBuf, errLen, "Audio frame exceeds queue"); free(converted); return 0; }

  pthread_mutex_lock(&p->audioMutex);
  const int wasEmpty = (p->pcmCount == 0);
  int isDiscontinuous = 0;
  if (p->audioBasePtsMs >= 0 && frameTimeMs >= 0 && p->outputSampleRate > 0) {
    const int64_t expectedPts = p->audioBasePtsMs +
        p->audioFramesSubmitted * 1000 / p->outputSampleRate +
        (int64_t)(p->pcmCount / 4) * 1000 / p->outputSampleRate;
    if (frameTimeMs > expectedPts + 500 || frameTimeMs < expectedPts - 500) {
      isDiscontinuous = 1;
    }
  }
  if ((p->audioBasePtsMs < 0 || wasEmpty || isDiscontinuous) && frameTimeMs >= 0) {
    p->audioBasePtsMs = frameTimeMs;
    p->audioFramesSubmitted = 0;
    atomic_store(&p->audioClockReady, 0);
    noteAudioClockAnchorAt(p, nowMs(), frameTimeMs);
  }
  /* Wait for room in the ring (bounded by M3UTV_MAX_PCM_BYTES). The old code
   * memmove-compacted the whole buffer on every push; a real circular ring
   * needs no compaction — the read/write offsets just wrap. */
  while (!atomic_load(&p->cancelled)) {
    if (p->pcmCount + bytes <= M3UTV_MAX_PCM_BYTES) break;
    struct timespec ts;
    clock_gettime(CLOCK_REALTIME, &ts);
    ts.tv_nsec += 20 * 1000000L;
    if (ts.tv_nsec >= 1000000000L) { ts.tv_sec += 1; ts.tv_nsec -= 1000000000L; }
    pthread_cond_timedwait(&p->audioSpace, &p->audioMutex, &ts);
  }
  if (atomic_load(&p->cancelled)) { pthread_mutex_unlock(&p->audioMutex); free(converted); return 1; }
  if (p->pcmCount + bytes > p->pcmCapacity) {
    /* Grow and linearize: copy the (up to two) live segments to the front of a
     * fresh buffer so the ring restarts unwrapped at offset 0. */
    size_t next = p->pcmCapacity == 0 ? (1 << 20) : p->pcmCapacity;
    while (next < p->pcmCount + bytes) next *= 2;
    uint8_t *grown = (uint8_t *)malloc(next);
    if (grown == NULL) { pthread_mutex_unlock(&p->audioMutex); free(converted); return 1; }
    size_t firstChunk = p->pcmCapacity - p->pcmHead;
    if (firstChunk > p->pcmCount) firstChunk = p->pcmCount;
    if (firstChunk > 0) memcpy(grown, p->pcm + p->pcmHead, firstChunk);
    if (p->pcmCount > firstChunk) memcpy(grown + firstChunk, p->pcm, p->pcmCount - firstChunk);
    free(p->pcm);
    p->pcm = grown;
    p->pcmCapacity = next;
    p->pcmHead = 0;
  }
  /* Append at the write cursor, wrapping if it reaches the end. */
  size_t tail = (p->pcmHead + p->pcmCount) % p->pcmCapacity;
  size_t firstSpace = p->pcmCapacity - tail;
  if (firstSpace > bytes) firstSpace = bytes;
  memcpy(p->pcm + tail, converted, firstSpace);
  if (bytes > firstSpace) memcpy(p->pcm, converted + firstSpace, bytes - firstSpace);
  p->pcmCount += bytes;
  pthread_mutex_unlock(&p->audioMutex);
  free(converted);
  return 1;
}

/* --- video render ------------------------------------------------------------ */

/*
 * Does the host want this frame on the zero-copy native path? Cached per format:
 * software formats can change (rare), hardware capability is fixed for the run.
 */
static int32_t mapPixfmt(enum AVPixelFormat f) {
  switch (f) {
    case AV_PIX_FMT_YUV420P:
    case AV_PIX_FMT_YUVJ420P: return M3UTV_PIXFMT_YUV420P;
    case AV_PIX_FMT_NV12: return M3UTV_PIXFMT_NV12;
    case AV_PIX_FMT_YUV420P10LE: return M3UTV_PIXFMT_YUV420P10;
    default: return M3UTV_PIXFMT_UNKNOWN;
  }
}

static int32_t mapColorspace(enum AVColorSpace c, int height) {
  switch (c) {
    case AVCOL_SPC_BT709: return M3UTV_COLORSPACE_BT709;
    case AVCOL_SPC_BT2020_NCL:
    case AVCOL_SPC_BT2020_CL: return M3UTV_COLORSPACE_BT2020;
    case AVCOL_SPC_BT470BG:
    case AVCOL_SPC_SMPTE170M: return M3UTV_COLORSPACE_BT601;
    default: return height >= 720 ? M3UTV_COLORSPACE_BT709 : M3UTV_COLORSPACE_BT601;
  }
}

static int32_t mapRange(enum AVColorRange r, enum AVPixelFormat f) {
  if (r == AVCOL_RANGE_JPEG || f == AV_PIX_FMT_YUVJ420P) return M3UTV_RANGE_FULL;
  return M3UTV_RANGE_LIMITED;
}

static int32_t mapHwType(enum AVHWDeviceType t) {
  switch (t) {
    case AV_HWDEVICE_TYPE_VIDEOTOOLBOX: return M3UTV_HW_VIDEOTOOLBOX;
    case AV_HWDEVICE_TYPE_MEDIACODEC: return M3UTV_HW_MEDIACODEC;
    default: return M3UTV_HW_OTHER;
  }
}

/* --- deinterlacing ----------------------------------------------------------- */

/* Defined below with the render helpers; the deinterlace path calls them. */
static int hostSupportsNative(M3UTVPlayer *p, enum AVPixelFormat fmt, int isHardware);
static int renderNativeHardware(M3UTVPlayer *p, AVFrame *frame, int32_t generation);
static int renderVideo(M3UTVPlayer *p, AVFrame *frame, int32_t generation, char *errBuf,
                       size_t errLen);

/*
 * The interlace verdict comes from the bitstream, not the picture.
 *
 * Broadcast HD on these feeds is 1080i25: each picture holds a top and a bottom
 * field shot 20 ms apart, so weaving the two into one frame leaves comb teeth on
 * anything that moved — the 横纹 seen on 湖北经视. The picture-timing SEI
 * announces that as pic_struct=3, and running the decoded frames through yadif
 * is what takes the teeth out.
 *
 * Neither picture-side signal can be trusted for the decision. FFmpeg sets
 * interlaced_frame for pic_struct 3/4 only when the picture is genuinely field-
 * or MBAFF-coded; a frame-coded picture is assumed to be soft-telecine instead,
 * so AV_FRAME_FLAG_INTERLACED stays 0 across a whole stream whose every frame
 * announces pic_struct=3. avformat doesn't copy the parser's field order into
 * AVCodecParameters either. Measured on 湖北经视: dec_field_order=0,
 * stream_field_order=0, bitstream pic_struct=3 on all 75 frames sampled.
 *
 * Reading pic_struct out of the SEI by hand is a trap, and the reason this probe
 * used to never fire. pic_struct is NOT the first field of the payload: whenever
 * the SPS enables HRD (nal_hrd_parameters_present_flag) the payload opens with
 * cpb_removal_delay and dpb_output_delay, sized by two lengths carried in that
 * same SPS — 10 and 5 bits on this channel — putting pic_struct 15 bits in. A
 * fixed-offset read sees only the high nibble of cpb_removal_delay, returns 0
 * for every frame, and silently leaves yadif off.
 *
 * FFmpeg's own parser already resolves all of that — SPS, HRD lengths, emulation
 * prevention — and reports the result as AVCodecParserContext.field_order, so we
 * drive it instead of the raw SEI bits. TT/BB/TB/BT all describe an interlaced
 * picture; progressive and "not said yet" both stay undecided, so a stream that
 * never speaks keeps the progressive default.
 */
static int probeInterlace(AVCodecParserContext *parser, AVCodecContext *parserCtx,
                          const AVPacket *packet) {
  if (parser == NULL || parserCtx == NULL || packet->data == NULL) return 0;
  const uint8_t *data = packet->data;
  int size = packet->size;
  while (size > 0) {
    uint8_t *out = NULL;
    int outSize = 0;
    const int used = av_parser_parse2(parser, parserCtx, &out, &outSize, data, size,
                                      AV_NOPTS_VALUE, AV_NOPTS_VALUE, 0);
    if (used <= 0) break;
    data += used;
    size -= used;
    switch (parser->field_order) {
      case AV_FIELD_TT:
      case AV_FIELD_BB:
      case AV_FIELD_TB:
      case AV_FIELD_BT:
        return 1;
      default:
        break;
    }
  }
  return 0;
}

static void tearDownDeinterlacer(M3UTVPlayer *p) {
#ifdef M3UTV_ENABLE_AVFILTER
  if (p->deintGraph != NULL) avfilter_graph_free(&p->deintGraph);
#endif
  p->deintGraph = NULL;
  p->deintSrc = NULL;
  p->deintSink = NULL;
  p->deintEnabled = 0;
  p->deintDecided = 0;
  p->deintScanCount = 0;
}

#ifdef M3UTV_ENABLE_AVFILTER
/*
 * One source -> yadif -> sink graph. yadif's default `send_field` mode is what
 * we want: it emits both fields as separate frames, so a 25i stream presents at
 * 50fps exactly like VLC's default deinterlacing, instead of the 25fps weave
 * that shows comb teeth.
 */
static int buildDeinterlacer(M3UTVPlayer *p, enum AVPixelFormat pixFmt, int width, int height) {
  tearDownDeinterlacer(p);
  if (pixFmt == AV_PIX_FMT_NONE || width <= 0 || height <= 0) return 0;

  char args[256];
  snprintf(args, sizeof(args), "video_size=%dx%d:pix_fmt=%d:time_base=%d/%d:pixel_aspect=%d/%d",
           width, height, pixFmt, 1, 25, 1, 1);

  AVFilterGraph *graph = avfilter_graph_alloc();
  if (graph == NULL) return 0;
  const AVFilter *src = avfilter_get_by_name("buffer");
  const AVFilter *yadif = avfilter_get_by_name("yadif");
  const AVFilter *sink = avfilter_get_by_name("buffersink");
  if (src == NULL || yadif == NULL || sink == NULL) {
    avfilter_graph_free(&graph);
    return 0;
  }

  AVFilterContext *srcCtx = NULL, *yadifCtx = NULL, *sinkCtx = NULL;
  int code = avfilter_graph_create_filter(&srcCtx, src, "in", args, NULL, graph);
  if (code >= 0) code = avfilter_graph_create_filter(&yadifCtx, yadif, "yadif", "mode=send_field", NULL, graph);
  if (code >= 0) code = avfilter_graph_create_filter(&sinkCtx, sink, "out", NULL, NULL, graph);
  if (code >= 0) code = avfilter_link(srcCtx, 0, yadifCtx, 0);
  if (code >= 0) code = avfilter_link(yadifCtx, 0, sinkCtx, 0);
  if (code >= 0) code = avfilter_graph_config(graph, NULL);
  if (code < 0) {
    avfilter_graph_free(&graph);
    return 0;
  }

  p->deintGraph = graph;
  p->deintSrc = srcCtx;
  p->deintSink = sinkCtx;
  p->deintEnabled = 1;
  M3UTV_LOGI("deinterlacing %dx%d fmt=%d via yadif(send_field)", width, height, (int)pixFmt);
  return 1;
}

static int pushThroughDeinterlacer(M3UTVPlayer *p, AVFrame *in,
                                   int (*emit)(M3UTVPlayer *, AVFrame *, int32_t, void *),
                                   int32_t generation, void *emitCtx, char *errBuf, size_t errLen) {
  int code = av_buffersrc_add_frame_flags(p->deintSrc, in, AV_BUFFERSRC_FLAG_KEEP_REF);
  if (code < 0) { avErr(code, errBuf, errLen); return 0; }
  for (;;) {
    AVFrame *out = av_frame_alloc();
    if (out == NULL) { snprintf(errBuf, errLen, "Out of memory"); return 0; }
    code = av_buffersink_get_frame(p->deintSink, out);
    if (code == AVERROR(EAGAIN) || code == AVERROR_EOF) { av_frame_free(&out); break; }
    if (code < 0) { av_frame_free(&out); avErr(code, errBuf, errLen); return 0; }
    const int ok = emit(p, out, generation, emitCtx);
    av_frame_free(&out);
    if (!ok) return 0;
  }
  return 1;
}
#else
static int buildDeinterlacer(M3UTVPlayer *p, enum AVPixelFormat pixFmt, int width, int height) {
  (void)p; (void)pixFmt; (void)width; (void)height;
  return 0;
}

static int pushThroughDeinterlacer(M3UTVPlayer *p, AVFrame *in,
                                   int (*emit)(M3UTVPlayer *, AVFrame *, int32_t, void *),
                                   int32_t generation, void *emitCtx, char *errBuf, size_t errLen) {
  (void)errBuf; (void)errLen;
  return emit(p, in, generation, emitCtx);
}
#endif

/*
 * Renders one frame the deinterlacer produced. Decided per frame — a hardware
 * surface goes to the host's zero-copy path, everything else to the software
 * path — so it mirrors what the non-deinterlaced branch does inline.
 */
static int emitDeinterlacedFrame(M3UTVPlayer *p, AVFrame *out, int32_t generation, void *ctx) {
  (void)ctx;
  if (playerCancelled(p, generation)) return 1;
  char errBuf[AV_ERROR_MAX_STRING_SIZE];
  const int isHwFrame = p->hwPixFmt != AV_PIX_FMT_NONE && out->format == p->hwPixFmt;
  if (isHwFrame && hostSupportsNative(p, (enum AVPixelFormat)out->format, 1)) {
    if (!renderNativeHardware(p, out, generation)) return 0;
  } else if (!renderVideo(p, out, generation, errBuf, sizeof(errBuf))) {
    return 0;
  }
  countPresentedFrame(p, generation);
  return 1;
}

static int hostSupportsNative(M3UTVPlayer *p, enum AVPixelFormat fmt, int isHardware) {
  if (p->host.render_frame_native == NULL || p->host.supports_pixfmt == NULL) return 0;
  if (isHardware) {
    if (p->nativeHwSupported < 0)
      p->nativeHwSupported = p->host.supports_pixfmt(M3UTV_PIXFMT_HW, 1, p->ctx) ? 1 : 0;
    return p->nativeHwSupported;
  }
  const int32_t mapped = mapPixfmt(fmt);
  if (mapped == M3UTV_PIXFMT_UNKNOWN) return 0;  /* keep the RGBA/swscale path */
  if (p->nativeSwSupported < 0 || p->nativeSwFormat != (int)fmt) {
    p->nativeSwFormat = (int)fmt;
    p->nativeSwSupported = p->host.supports_pixfmt(mapped, 0, p->ctx) ? 1 : 0;
  }
  return p->nativeSwSupported;
}

static void markFirstFrame(M3UTVPlayer *p, int width, int height, int32_t generation) {
  p->videoWidth = width;
  p->videoHeight = height;
  if (!p->firstVideoFrame) {
    p->firstVideoFrame = 1;
    emitEvent(p, generation, "playing", width, height, 0, "");
  }
}

static void fillNativeFrame(M3UTVPlayer *p, M3UTVFrame *nf, const AVFrame *frame) {
  memset(nf, 0, sizeof(*nf));
  nf->pixfmt = mapPixfmt((enum AVPixelFormat)frame->format);
  nf->width = frame->width;
  nf->height = frame->height;
  for (int i = 0; i < 4; ++i) {
    nf->plane[i] = frame->data[i];
    nf->stride[i] = frame->linesize[i];
  }
  nf->colorspace = mapColorspace(frame->colorspace, frame->height);
  nf->range = mapRange(frame->color_range, (enum AVPixelFormat)frame->format);
  nf->rotation = p->videoRotation;
  pthread_mutex_lock(&p->surfaceMutex);
  nf->scale_mode = p->scaleMode;
  pthread_mutex_unlock(&p->surfaceMutex);
}

/* Software frame delivered untouched: host uploads the YUV planes and converts
 * + scales on the GPU. No swscale, no RGBA, no letterbox copy. */
static int renderNativeSoftware(M3UTVPlayer *p, AVFrame *frame, int32_t generation) {
  if (playerCancelled(p, generation)) return 1;
  if (frame->width <= 0 || frame->height <= 0) return 1;
  M3UTVFrame nf;
  fillNativeFrame(p, &nf, frame);
  p->host.render_frame_native(&nf, p->ctx);
  markFirstFrame(p, frame->width, frame->height, generation);
  return 1;
}

/* Hardware frame delivered without readback: host imports the native surface
 * handle (CVPixelBufferRef / AVMediaCodecBuffer* / …) directly. True zero-copy. */
static int renderNativeHardware(M3UTVPlayer *p, AVFrame *frame, int32_t generation) {
  if (playerCancelled(p, generation)) return 1;
  if (frame->width <= 0 || frame->height <= 0) return 1;
  M3UTVFrame nf;
  fillNativeFrame(p, &nf, frame);
  nf.pixfmt = M3UTV_PIXFMT_HW;
  nf.hw_handle = (void *)frame->data[3];
  nf.hw_type = mapHwType(p->hwType);
  p->host.render_frame_native(&nf, p->ctx);
  markFirstFrame(p, frame->width, frame->height, generation);
  return 1;
}

/* Software fallback: scale + colour-convert + letterbox into an RGBA buffer. */
static int renderVideo(M3UTVPlayer *p, AVFrame *frame, int32_t generation, char *errBuf, size_t errLen) {
  if (playerCancelled(p, generation)) return 1;
  const int width = frame->width;
  const int height = frame->height;
  if (width <= 0 || height <= 0) return 1;

  /* Prefer the host's zero-copy path for this (software / read-back) format. */
  if (hostSupportsNative(p, (enum AVPixelFormat)frame->format, 0))
    return renderNativeSoftware(p, frame, generation);

  pthread_mutex_lock(&p->surfaceMutex);
  int32_t targetW = p->surfaceWidth;
  int32_t targetH = p->surfaceHeight;
  int32_t mode = p->scaleMode;
  pthread_mutex_unlock(&p->surfaceMutex);
  if (targetW <= 0 || targetH <= 0) { targetW = width; targetH = height; }

  int32_t destW = targetW;
  int32_t destH = targetH;
  if (mode != M3UTV_SCALE_FILL) {
    const double ws = (double)targetW / width;
    const double hs = (double)targetH / height;
    const double scale = mode == M3UTV_SCALE_ZOOM ? (ws > hs ? ws : hs) : (ws < hs ? ws : hs);
    destW = (int32_t)(width * scale + 0.5);
    destH = (int32_t)(height * scale + 0.5);
    if (destW < 1) destW = 1;
    if (destH < 1) destH = 1;
  }
  struct SwsContext *prevSws = p->sws;
  p->sws = sws_getCachedContext(prevSws, width, height, (enum AVPixelFormat)frame->format,
                                destW, destH, AV_PIX_FMT_RGBA, SWS_BILINEAR, NULL, NULL, NULL);
  if (p->sws == NULL) { snprintf(errBuf, errLen, "Unable to create video converter"); return 0; }
  /* A rebuilt context resets to default (BT.601) coefficients, so re-apply the
   * source colour space/range whenever it changed. Without this, HD (BT.709)
   * and BT.2020 sources decode with washed-out / shifted colours. */
  if (p->sws != prevSws) { p->swsColorspace = -1; p->swsColorRange = -1; }
  if ((int)frame->colorspace != p->swsColorspace || (int)frame->color_range != p->swsColorRange) {
    int *invTable = NULL, *table = NULL, srcRange = 0, dstRange = 0, brightness = 0, contrast = 0, saturation = 0;
    if (sws_getColorspaceDetails(p->sws, &invTable, &srcRange, &table, &dstRange, &brightness,
                                 &contrast, &saturation) >= 0) {
      enum AVColorSpace cs = frame->colorspace;
      if (cs == AVCOL_SPC_UNSPECIFIED) cs = height >= 720 ? AVCOL_SPC_BT709 : AVCOL_SPC_SMPTE170M;
      srcRange = frame->color_range == AVCOL_RANGE_JPEG ? 1 : 0;
      sws_setColorspaceDetails(p->sws, sws_getCoefficients(cs), srcRange, table, dstRange,
                               brightness, contrast, saturation);
    }
    p->swsColorspace = (int)frame->colorspace;
    p->swsColorRange = (int)frame->color_range;
  }
  const size_t scaledLine = (size_t)destW * 4;
  /* Compose into a target-sized RGBA frame so the host just uploads it. */
  const size_t frameLine = (size_t)targetW * 4;
  const size_t frameBytes = frameLine * (size_t)targetH;
  if (frameBytes > p->rgbaCapacity) {
    uint8_t *grown = (uint8_t *)realloc(p->rgba, frameBytes);
    if (grown == NULL) { snprintf(errBuf, errLen, "Out of memory"); return 0; }
    p->rgba = grown;
    p->rgbaCapacity = frameBytes;
  }
  const int32_t destX = (targetW - destW) / 2;
  const int32_t destY = (targetH - destH) / 2;
  const int letterboxed = destX > 0 || destY > 0 || destW < targetW || destH < targetH;
  if (!letterboxed) {
    /* Scaled image fills the surface exactly: scale straight into the upload
     * buffer, no scratch allocation, no copy, no clear. */
    uint8_t *out[1] = {p->rgba};
    int outLines[1] = {(int)frameLine};
    if (sws_scale(p->sws, (const uint8_t *const *)frame->data, frame->linesize, 0, height, out, outLines) <= 0) {
      snprintf(errBuf, errLen, "Unable to convert video frame");
      return 0;
    }
  } else {
    /* Letterboxed: scale into a reused scratch, then blit the visible rows into
     * a cleared target. The scratch persists across frames instead of a
     * malloc/free per picture. */
    const size_t scaledBytes = scaledLine * (size_t)destH;
    if (scaledBytes > p->scaledCapacity) {
      uint8_t *grown = (uint8_t *)realloc(p->scaled, scaledBytes);
      if (grown == NULL) { snprintf(errBuf, errLen, "Out of memory"); return 0; }
      p->scaled = grown;
      p->scaledCapacity = scaledBytes;
    }
    uint8_t *out[1] = {p->scaled};
    int outLines[1] = {(int)scaledLine};
    if (sws_scale(p->sws, (const uint8_t *const *)frame->data, frame->linesize, 0, height, out, outLines) <= 0) {
      snprintf(errBuf, errLen, "Unable to convert video frame");
      return 0;
    }
    memset(p->rgba, 0, frameBytes);
    const int32_t clipX = destX > 0 ? destX : 0;
    const int32_t clipY = destY > 0 ? destY : 0;
    const int32_t clipRight = (destX + destW) < targetW ? (destX + destW) : targetW;
    const int32_t clipBottom = (destY + destH) < targetH ? (destY + destH) : targetH;
    for (int32_t row = clipY; row < clipBottom; ++row) {
      memcpy(p->rgba + (size_t)row * frameLine + (size_t)clipX * 4,
             p->scaled + (size_t)(row - destY) * scaledLine + (size_t)(clipX - destX) * 4,
             (size_t)(clipRight - clipX) * 4);
    }
  }
  if (p->host.render_frame != NULL) p->host.render_frame(p->rgba, targetW, targetH, p->ctx);
  p->videoWidth = width;
  p->videoHeight = height;
  if (!p->firstVideoFrame) {
    p->firstVideoFrame = 1;
    emitEvent(p, generation, "playing", width, height, 0, "");
  }
  return 1;
}

/* --- demux / decode ---------------------------------------------------------- */

static int interruptCallback(void *opaque) {
  M3UTVPlayer *p = (M3UTVPlayer *)opaque;
  if (p == NULL || atomic_load(&p->cancelled)) return 1;
  const int64_t deadline = atomic_load(&p->deadlineMs);
  return (deadline > 0 && nowMs() >= deadline) ? 1 : 0;
}

static int openInput(M3UTVPlayer *p, const char *url, const char *userAgent, const char *proxyUrl,
                     int32_t generation, int32_t timeoutMs, AVFormatContext **format, char *errBuf,
                     size_t errLen) {
  AVFormatContext *ctx = avformat_alloc_context();
  if (ctx == NULL) { snprintf(errBuf, errLen, "Unable to allocate input context"); return 0; }
  ctx->interrupt_callback.callback = interruptCallback;
  ctx->interrupt_callback.opaque = p;
  AVDictionary *options = NULL;
  if (userAgent != NULL && userAgent[0] != '\0') av_dict_set(&options, "user_agent", userAgent, 0);
  if (proxyUrl != NULL && proxyUrl[0] != '\0') av_dict_set(&options, "http_proxy", proxyUrl, 0);
  pthread_mutex_lock(&p->headersMutex);
  if (p->playHeaders != NULL && p->playHeaders[0] != '\0') {
    av_dict_set(&options, "headers", p->playHeaders, 0);
  }
  pthread_mutex_unlock(&p->headersMutex);
  char timeoutValue[32];
  snprintf(timeoutValue, sizeof(timeoutValue), "%lld", (long long)timeoutMs * 1000);
  av_dict_set(&options, "rw_timeout", timeoutValue, 0);
  /* Protocol-level auto-reconnect (HTTP/HLS): ride out transient drops, HTTP
   * 4xx/5xx and network errors without the demux loop ever seeing them, with a
   * capped backoff between attempts. libvlc leans on the same idea. */
  av_dict_set(&options, "reconnect", "1", 0);
  av_dict_set(&options, "reconnect_streamed", "1", 0);
  av_dict_set(&options, "reconnect_on_network_error", "1", 0);
  av_dict_set(&options, "reconnect_on_http_error", "4xx,5xx", 0);
  av_dict_set(&options, "reconnect_delay_max", "5", 0);
  av_dict_set(&options, "allowed_extensions", "ALL", 0);
  av_dict_set(&options, "extension_picky", "0", 0);
  av_dict_set(&options, "tls_verify", "0", 0);
  av_dict_set(&options, "probesize", "524288", 0);
  av_dict_set(&options, "analyzeduration", "1000000", 0);
  /* Drop packets the demuxer flags as corrupt instead of forwarding garbage to
   * the decoder, and synthesize missing timestamps. Both are what VLC leans on
   * to stay watchable on lossy live feeds. */
  av_dict_set(&options, "fflags", "discardcorrupt+genpts+nobuffer", 0);
  atomic_store(&p->deadlineMs, nowMs() + timeoutMs);
  int code = avformat_open_input(&ctx, url, NULL, &options);
  av_dict_free(&options);
  if (code >= 0 && !playerCancelled(p, generation)) code = avformat_find_stream_info(ctx, NULL);
  atomic_store(&p->deadlineMs, 0);
  if (code < 0 || playerCancelled(p, generation)) {
    if (playerCancelled(p, generation)) snprintf(errBuf, errLen, "Playback cancelled");
    else avErr(code, errBuf, errLen);
    M3UTV_LOGI("openInput failed: code=%{public}d err=%{public}s url=%{public}s", code, errBuf, url);
    avformat_close_input(&ctx);
    return 0;
  }
  M3UTV_LOGI("openInput OK: streams=%{public}u duration=%{public}lld url=%{public}s", ctx->nb_streams, (long long)ctx->duration, url);
  *format = ctx;
  return 1;
}

/*
 * get_format callback: keep the negotiated hardware pixel format when the codec
 * offers it, otherwise let FFmpeg fall back to software. Mirrors VLC's
 * ffmpeg_GetFormat, which only accepts a hw format it has a device for.
 */
static enum AVPixelFormat selectHwFormat(AVCodecContext *ctx, const enum AVPixelFormat *formats) {
  M3UTVPlayer *p = (M3UTVPlayer *)ctx->opaque;
  const enum AVPixelFormat wanted = p != NULL ? p->hwPixFmt : AV_PIX_FMT_NONE;
  if (wanted != AV_PIX_FMT_NONE) {
    for (const enum AVPixelFormat *f = formats; *f != AV_PIX_FMT_NONE; ++f) {
      if (*f == wanted) return *f;
    }
  }
  /* No hardware surface on offer: decode in software from here on. */
  if (p != NULL) p->hwPixFmt = AV_PIX_FMT_NONE;
  for (const enum AVPixelFormat *f = formats; *f != AV_PIX_FMT_NONE; ++f) {
    if (!(av_pix_fmt_desc_get(*f)->flags & AV_PIX_FMT_FLAG_HWACCEL)) return *f;
  }
  return formats[0];
}

/*
 * Try to attach a hardware decode device (VideoToolbox on Apple, MediaCodec on
 * Android, VAAPI/whatever the FFmpeg build offers elsewhere). On success the
 * decoder emits hardware surfaces that the video thread reads back to system
 * memory for the existing RGBA path; on any failure we simply keep software
 * decoding. This is the VLC vlc_va_New idea reduced to what the RGBA host
 * contract can consume.
 */
/*
 * Creates the FFmpeg hw device for `type`. Most backends take no parameters
 * (av_hwdevice_ctx_create). HarmonyOS OHCODEC is the exception: its device
 * context carries the OHNativeWindow the decoder renders through, so it must be
 * allocated, populated, then initialised. Returns a device ref or NULL.
 */
static AVBufferRef *createHwDevice(M3UTVPlayer *p, enum AVHWDeviceType type) {
#ifdef M3UTV_HAVE_OHCODEC
  if (type == AV_HWDEVICE_TYPE_OHCODEC) {
    pthread_mutex_lock(&p->surfaceMutex);
    void *window = p->nativeWindow;
    pthread_mutex_unlock(&p->surfaceMutex);
    if (window == NULL) return NULL;  // no surface to bind: fall back to software
    AVBufferRef *device = av_hwdevice_ctx_alloc(type);
    if (device == NULL) return NULL;
    AVHWDeviceContext *hw = (AVHWDeviceContext *)device->data;
    AVOHCodecDeviceContext *oh = (AVOHCodecDeviceContext *)hw->hwctx;
    oh->native_window = window;
    if (av_hwdevice_ctx_init(device) < 0) { av_buffer_unref(&device); return NULL; }
    return device;
  }
#else
  (void)p;
#endif
  AVBufferRef *device = NULL;
  if (av_hwdevice_ctx_create(&device, type, NULL, NULL, 0) < 0) return NULL;
  return device;
}

static void tryEnableHardware(M3UTVPlayer *p, AVCodecContext *ctx, const AVCodec *codec) {
  for (int i = 0;; ++i) {
    const AVCodecHWConfig *config = avcodec_get_hw_config(codec, i);
    if (config == NULL) break;
    if (!(config->methods & AV_CODEC_HW_CONFIG_METHOD_HW_DEVICE_CTX)) continue;
    AVBufferRef *device = createHwDevice(p, config->device_type);
    if (device == NULL) continue;
    ctx->hw_device_ctx = av_buffer_ref(device);
    av_buffer_unref(&device);
    if (ctx->hw_device_ctx == NULL) continue;
    p->hwPixFmt = config->pix_fmt;
    p->hwType = config->device_type;
    ctx->opaque = p;
    ctx->get_format = selectHwFormat;
    return;
  }
}

static AVCodecContext *openDecoder(M3UTVPlayer *p, AVFormatContext *format, int streamIndex,
                                   int wantHardware, char *errBuf, size_t errLen) {
  if (streamIndex < 0 || streamIndex >= (int)format->nb_streams) return NULL;
  const AVStream *stream = format->streams[streamIndex];
  const AVCodecParameters *params = stream != NULL ? stream->codecpar : NULL;
  if (params == NULL) { snprintf(errBuf, errLen, "Unsupported codec"); return NULL; }
  const AVCodec *codec = avcodec_find_decoder(params->codec_id);
  if (codec == NULL) { snprintf(errBuf, errLen, "Unsupported codec"); return NULL; }
  AVCodecContext *ctx = avcodec_alloc_context3(codec);
  if (ctx == NULL) { snprintf(errBuf, errLen, "Unable to allocate decoder"); return NULL; }
  int code = avcodec_parameters_to_context(ctx, params);
  if (code < 0) { avErr(code, errBuf, errLen); avcodec_free_context(&ctx); return NULL; }
  if (wantHardware && params->codec_type == AVMEDIA_TYPE_VIDEO) {
    /* Multi-threaded software decode — the biggest single win for HD/live TV.
     * FFmpeg picks the thread count from the CPU when left at 0; enabling both
     * frame- and slice-threading lets each codec use whatever it supports, the
     * same policy VLC applies in OpenVideoCodec. */
    ctx->thread_count = 0;
    ctx->thread_type = FF_THREAD_SLICE | FF_THREAD_FRAME;
    ctx->flags2 |= AV_CODEC_FLAG2_FAST;
    tryEnableHardware(p, ctx, codec);
  }
  code = avcodec_open2(ctx, codec, NULL);
  if (code < 0) { avErr(code, errBuf, errLen); avcodec_free_context(&ctx); return NULL; }
  return ctx;
}

static int queueVideoPacket(M3UTVPlayer *p, const AVPacket *packet, int32_t generation) {
  if (packet == NULL) return 1;
  AVPacket *copy = av_packet_clone(packet);
  if (copy == NULL) return 0;
  const size_t bytes = (size_t)(copy->size > 0 ? copy->size : 0);
  pthread_mutex_lock(&p->videoQueueMutex);
  while (!playerCancelled(p, generation) && p->videoQueueBytes != 0 &&
         p->videoQueueBytes + bytes > M3UTV_MAX_VIDEO_QUEUE_BYTES) {
    struct timespec ts;
    clock_gettime(CLOCK_REALTIME, &ts);
    ts.tv_nsec += 20 * 1000000L;
    if (ts.tv_nsec >= 1000000000L) { ts.tv_sec += 1; ts.tv_nsec -= 1000000000L; }
    pthread_cond_timedwait(&p->videoQueueChanged, &p->videoQueueMutex, &ts);
  }
  if (playerCancelled(p, generation)) { pthread_mutex_unlock(&p->videoQueueMutex); av_packet_free(&copy); return 0; }
  VideoPacketNode *node = (VideoPacketNode *)malloc(sizeof(VideoPacketNode));
  if (node == NULL) { pthread_mutex_unlock(&p->videoQueueMutex); av_packet_free(&copy); return 0; }
  node->packet = copy;
  node->next = NULL;
  if (p->videoTail != NULL) p->videoTail->next = node; else p->videoHead = node;
  p->videoTail = node;
  p->videoQueueBytes += bytes;
  pthread_mutex_unlock(&p->videoQueueMutex);
  pthread_cond_broadcast(&p->videoQueueChanged);
  return 1;
}

typedef struct {
  M3UTVPlayer *player;
  AVCodecContext *decoder;
  AVStream *stream;
  int hasAudio;
  int32_t generation;
} VideoWorkerArg;

static void *videoWorker(void *raw) {
  VideoWorkerArg *arg = (VideoWorkerArg *)raw;
  M3UTVPlayer *p = arg->player;
  AVCodecContext *decoder = arg->decoder;
  AVStream *stream = arg->stream;
  const int hasAudio = arg->hasAudio;
  const int32_t generation = arg->generation;
  free(arg);

  char errBuf[AV_ERROR_MAX_STRING_SIZE];
  AVFrame *frame = av_frame_alloc();
  AVFrame *swFrame = av_frame_alloc();  /* readback target for hardware surfaces */
  /* Interlace probe (see probeInterlace). Local to this thread: it is only
   * needed until the opening packets have been judged, and keeping it here
   * means no sharing with the next generation's worker. */
  AVCodecParserContext *interlaceProbe = av_parser_init(stream->codecpar->codec_id);
  AVCodecContext *interlaceProbeCtx =
      interlaceProbe != NULL ? avcodec_alloc_context3(NULL) : NULL;
  if (interlaceProbeCtx == NULL && interlaceProbe != NULL) {
    av_parser_close(interlaceProbe);
    interlaceProbe = NULL;
  }
  int failed = frame == NULL || swFrame == NULL;
  int64_t firstVideoPts = -1;
  int64_t wallClockStart = 0;
  int consecutiveDrops = 0;
  int hurrying = 0;  /* VLC-style hurry_up: shed decode work when we fall behind */
  int decodeErrors = 0;  /* consecutive decode failures; reset on a good frame */

  int localFlushSerial = atomic_load(&p->videoFlushSerial);
  while (!failed && !playerCancelled(p, generation)) {
    while (atomic_load(&p->paused) && !playerCancelled(p, generation)) {
      sleepMs(20);
    }
    const int curSerial = atomic_load(&p->videoFlushSerial);
    if (curSerial != localFlushSerial) {
      localFlushSerial = curSerial;
      avcodec_flush_buffers(decoder);
      firstVideoPts = -1;
      wallClockStart = 0;
      consecutiveDrops = 0;
    }
    AVPacket *packet = NULL;
    pthread_mutex_lock(&p->videoQueueMutex);
    const int64_t waitStartMs = nowMs();
    while (!playerCancelled(p, generation) && p->videoHead == NULL && !p->videoQueueFinished) {
      struct timespec ts;
      clock_gettime(CLOCK_REALTIME, &ts);
      ts.tv_nsec += 10 * 1000000L;
      if (ts.tv_nsec >= 1000000000L) { ts.tv_sec += 1; ts.tv_nsec -= 1000000000L; }
      pthread_cond_timedwait(&p->videoQueueChanged, &p->videoQueueMutex, &ts);
      if (p->firstVideoFrame && nowMs() - waitStartMs > M3UTV_STALL_ENTER_MS) {
        enterBuffering(p, generation);
      }
    }
    if (playerCancelled(p, generation)) { pthread_mutex_unlock(&p->videoQueueMutex); break; }
    if (p->videoHead == NULL) {
      if (p->videoQueueFinished) { pthread_mutex_unlock(&p->videoQueueMutex); break; }
      pthread_mutex_unlock(&p->videoQueueMutex);
      continue;
    }
    if (p->firstVideoFrame && nowMs() - waitStartMs > M3UTV_STALL_ENTER_MS) {
      exitBuffering(p, generation);
    }
    VideoPacketNode *node = p->videoHead;
    p->videoHead = node->next;
    if (p->videoHead == NULL) p->videoTail = NULL;
    packet = node->packet;
    p->videoQueueBytes -= (size_t)(packet->size > 0 ? packet->size : 0);
    free(node);
    pthread_mutex_unlock(&p->videoQueueMutex);
    pthread_cond_broadcast(&p->videoQueueChanged);

    /* Sample the opening packets for an interlace verdict. Interlaced broadcast
     * signals every frame, so a handful settles it. A stream that never says
     * anything is left progressive rather than risk softening a good picture. */
    if (p->deintDecided == 0 && p->deintScanCount < M3UTV_DEINT_PROBE_PACKETS &&
        packet->data != NULL && packet->size > 0) {
      if (probeInterlace(interlaceProbe, interlaceProbeCtx, packet)) {
        p->deintDecided = 2;
        M3UTV_LOGI("bitstream: interlaced; enabling yadif");
      } else if (++p->deintScanCount >= M3UTV_DEINT_PROBE_PACKETS) {
        p->deintDecided = 1;
        M3UTV_LOGI("no interlace signalling; treating as progressive");
      }
    }
    const int sendCode = avcodec_send_packet(decoder, packet);
    av_packet_free(&packet);
    if (sendCode < 0 && sendCode != AVERROR(EAGAIN)) {
      /* Corrupt packet: skip it and keep going unless failures pile up. */
      if (++decodeErrors > M3UTV_DECODE_MAX_ERRORS) { avErr(sendCode, errBuf, sizeof(errBuf)); failed = 1; break; }
      continue;
    }
    while (!playerCancelled(p, generation)) {
      const int code = avcodec_receive_frame(decoder, frame);
      if (code == AVERROR(EAGAIN) || code == AVERROR_EOF) break;
      if (code < 0) {
        /* Decode error mid-stream: drop this frame, don't tear playback down,
         * unless the errors are sustained (a genuinely broken stream). */
        if (++decodeErrors > M3UTV_DECODE_MAX_ERRORS) { avErr(code, errBuf, sizeof(errBuf)); failed = 1; }
        break;
      }
      decodeErrors = 0;
      /* A hardware surface the host can import goes straight through, no
       * readback — true zero-copy. Otherwise read it back to system memory so
       * the software/RGBA path can consume it. On transfer error, skip it. */
      AVFrame *decoded = frame;
      const int isHwFrame = p->hwPixFmt != AV_PIX_FMT_NONE && frame->format == p->hwPixFmt;
      const int nativeHw = isHwFrame && hostSupportsNative(p, (enum AVPixelFormat)frame->format, 1);
      if (isHwFrame && !nativeHw) {
        av_frame_unref(swFrame);
        if (av_hwframe_transfer_data(swFrame, frame, 0) < 0) { av_frame_unref(frame); continue; }
        av_frame_copy_props(swFrame, frame);
        decoded = swFrame;
      }
      const int64_t framePts = frameTimeMs(frame, stream);
      if (framePts >= 0) {
        atomic_store(&p->currentPositionMs, framePts);
      }
      int dropLate = 0;
      if (framePts >= 0) {
        if (firstVideoPts < 0) { firstVideoPts = framePts; wallClockStart = nowMs(); }
        /* Stall watch: if the clock we are pacing to stops advancing while a
         * frame waits to be shown, the input has underrun — raise the host's
         * loading indicator, and drop it as soon as the clock moves again. */
        int64_t stallSincePts = INT64_MIN;
        int64_t stallSinceMs = nowMs();
        while (!playerCancelled(p, generation)) {
          if (atomic_load(&p->paused)) { sleepMs(20); stallSinceMs = nowMs(); wallClockStart += 20; continue; }
          if (atomic_load(&p->videoFlushSerial) != localFlushSerial) break;
          if (atomic_load(&p->subtitlePriming)) { sleepMs(5); continue; }
          int64_t playbackPts;
          if (hasAudio) playbackPts = audioClockInterpolatedMs(p);
          else {
            const int64_t elapsed = nowMs() - wallClockStart;
            playbackPts = firstVideoPts + (elapsed > 0 ? elapsed : 0);
          }
          if (playbackPts >= 0) publishDueSubtitleEvents(p, playbackPts);
          if (playbackPts != stallSincePts) {
            stallSincePts = playbackPts;
            stallSinceMs = nowMs();
            exitBuffering(p, generation);
          } else if (p->firstVideoFrame && nowMs() - stallSinceMs > M3UTV_STALL_ENTER_MS) {
            enterBuffering(p, generation);
          }
          /* Show the very first picture as soon as it decodes so the screen lights up fast, like VLC. */
          if (!p->firstVideoFrame) break;
          if (playbackPts < 0) { sleepMs(5); continue; }
          /* Timeline jump far ahead of the clock: don't stall, show it now and
           * re-base clocks. */
          if (framePts - playbackPts > M3UTV_VIDEO_DISCONTINUITY_MS) {
            firstVideoPts = framePts;
            wallClockStart = nowMs();
            if (hasAudio) noteAudioClockAnchorAt(p, nowMs(), framePts);
            break;
          }
          /* Timeline jump far behind the clock (backward discontinuity or loop):
           * re-base instead of dropping 64 consecutive frames! */
          if (playbackPts - framePts > M3UTV_VIDEO_DISCONTINUITY_MS) {
            firstVideoPts = framePts;
            wallClockStart = nowMs();
            if (hasAudio) noteAudioClockAnchorAt(p, nowMs(), framePts);
            break;
          }
          if (playbackPts >= framePts - 10) {
            /* Frame is due, or already late. Drop a badly-late picture (audio is
             * the master clock) so video catches up instead of lagging further,
             * mirroring VLC's late-picture drop. Never drop the first frame. */
            if (hasAudio && p->firstVideoFrame &&
                playbackPts - framePts > M3UTV_VIDEO_LATE_DROP_MS &&
                consecutiveDrops < M3UTV_VIDEO_MAX_CONSECUTIVE_DROPS) {
              dropLate = 1;
            }
            break;
          }
          const int64_t waitMs = (framePts - 10) - playbackPts;
          if (waitMs <= 0) break;
          sleepMs(waitMs > 10 ? 5 : 1);
        }
      }
      if (hasAudio) {
        const int64_t playbackPts = audioPlaybackPositionMs(p);
        if (playbackPts >= 0) publishDueSubtitleEvents(p, playbackPts);
      }
      if (dropLate) {
        consecutiveDrops++;
        /* Sustained lateness: tell the decoder to skip non-reference frames so
         * it spends less time per packet and the pipeline can catch up. This is
         * VLC's hurry_up escalation; we lift it once we stop dropping. */
        if (!hurrying && consecutiveDrops >= M3UTV_VIDEO_HURRY_UP_DROPS) {
          hurrying = 1;
          decoder->skip_frame = AVDISCARD_NONREF;
        }
        av_frame_unref(frame);
        av_frame_unref(swFrame);
        continue;
      }
      consecutiveDrops = 0;
      if (hurrying) { hurrying = 0; decoder->skip_frame = AVDISCARD_DEFAULT; }
      /* Build the graph once the bitstream has said "interlaced" and a frame has
       * told us the pixel format to feed the buffer source. */
      if (p->deintDecided == 2 && p->deintGraph == NULL && (!isHwFrame || !nativeHw)) {
        buildDeinterlacer(p, (enum AVPixelFormat)decoded->format, decoded->width, decoded->height);
      }
      if (!playerCancelled(p, generation)) {
        /* An interlaced stream is paced once per *field pair* here (the frame we
         * just judged due), then both fields are released together at 50fps.
         * Deinterlacing must happen after this pacing, not before: yadif
         * alternates which field it emits first, so a frame it buffers has to
         * keep its place in the queue rather than being reordered by the A/V
         * clock. */
        int ok = 1;
        if (p->deintEnabled) {
          ok = pushThroughDeinterlacer(p, decoded, emitDeinterlacedFrame, generation, p,
                                       errBuf, sizeof(errBuf));
        } else {
          ok = nativeHw ? renderNativeHardware(p, frame, generation)
                        : renderVideo(p, decoded, generation, errBuf, sizeof(errBuf));
          if (ok) countPresentedFrame(p, generation);
        }
        if (!ok) { failed = 1; break; }
      }
      av_frame_unref(frame);
      av_frame_unref(swFrame);
    }
  }
  if (!failed && !playerCancelled(p, generation) && avcodec_send_packet(decoder, NULL) >= 0) {
    while (!playerCancelled(p, generation)) {
      const int code = avcodec_receive_frame(decoder, frame);
      if (code == AVERROR(EAGAIN) || code == AVERROR_EOF) break;
      if (code < 0) { failed = 1; break; }
      AVFrame *decoded = frame;
      const int isHwFrame = p->hwPixFmt != AV_PIX_FMT_NONE && frame->format == p->hwPixFmt;
      const int nativeHw = isHwFrame && hostSupportsNative(p, (enum AVPixelFormat)frame->format, 1);
      if (isHwFrame && !nativeHw) {
        av_frame_unref(swFrame);
        if (av_hwframe_transfer_data(swFrame, frame, 0) < 0) { av_frame_unref(frame); continue; }
        av_frame_copy_props(swFrame, frame);
        decoded = swFrame;
      }
      const int ok = nativeHw ? renderNativeHardware(p, frame, generation)
                              : renderVideo(p, decoded, generation, errBuf, sizeof(errBuf));
      if (!ok) { failed = 1; break; }
      av_frame_unref(frame);
      av_frame_unref(swFrame);
    }
  }
  av_frame_free(&frame);
  av_frame_free(&swFrame);
  if (interlaceProbe != NULL) av_parser_close(interlaceProbe);
  avcodec_free_context(&interlaceProbeCtx);
  if (failed && !playerCancelled(p, generation)) {
    failPlayback(p, generation, AVERROR(EIO), errBuf);
    atomic_store(&p->cancelled, true);
    pthread_cond_broadcast(&p->audioSpace);
    pthread_cond_broadcast(&p->videoQueueChanged);
  }
  return NULL;
}

static void *worker(void *raw) {
  M3UTVPlayer *p = (M3UTVPlayer *)raw;
  const int32_t generation = p->playGeneration;
  const int32_t timeoutMs = p->playTimeoutMs;
  char *url = p->playUrl; p->playUrl = NULL;
  char *userAgent = p->playUserAgent; p->playUserAgent = NULL;
  char *proxy = p->playProxy; p->playProxy = NULL;

  avformat_network_init();
  char errBuf[AV_ERROR_MAX_STRING_SIZE];
  AVFormatContext *format = NULL;
  int opened = 0;
  /* Retry a failed open a few times with exponential backoff before giving up. */
  for (int attempt = 0; attempt < M3UTV_OPEN_MAX_ATTEMPTS && !playerCancelled(p, generation); ++attempt) {
    emitEvent(p, generation, "buffering", 0, 0, 0, "");
    if (openInput(p, url, userAgent, proxy, generation, timeoutMs, &format, errBuf, sizeof(errBuf))) {
      opened = 1;
      break;
    }
    if (playerCancelled(p, generation)) break;
    const int delayMs = M3UTV_OPEN_RETRY_BASE_MS << attempt;
    for (int waited = 0; waited < delayMs && !playerCancelled(p, generation); waited += 50) sleepMs(50);
  }
  free(url); free(userAgent); free(proxy);
  if (!opened) {
    if (!playerCancelled(p, generation)) failPlayback(p, generation, AVERROR(EIO), errBuf);
    return NULL;
  }

  const int videoIndex = av_find_best_stream(format, AVMEDIA_TYPE_VIDEO, -1, -1, NULL, 0);
  const int audioIndex = av_find_best_stream(format, AVMEDIA_TYPE_AUDIO, -1, videoIndex, NULL, 0);
  if (videoIndex < 0 && audioIndex < 0) {
    avformat_close_input(&format);
    failPlayback(p, generation, AVERROR_STREAM_NOT_FOUND, "No playable audio or video stream");
    return NULL;
  }
  AVCodecContext *video = openDecoder(p, format, videoIndex, 1, errBuf, sizeof(errBuf));
  AVCodecContext *audio = openDecoder(p, format, audioIndex, 0, errBuf, sizeof(errBuf));
  if ((videoIndex >= 0 && video == NULL) || (audioIndex >= 0 && audio == NULL)) {
    avcodec_free_context(&video);
    avcodec_free_context(&audio);
    avformat_close_input(&format);
    failPlayback(p, generation, AVERROR_DECODER_NOT_FOUND, errBuf);
    return NULL;
  }
  p->videoWidth = video != NULL ? video->width : 0;
  p->videoHeight = video != NULL ? video->height : 0;
  const int64_t durMs = (format->duration != AV_NOPTS_VALUE && format->duration > 0)
      ? (format->duration / 1000) : 0;
  atomic_store(&p->durationMs, durMs);
  atomic_store(&p->currentPositionMs, 0);
  /* Display rotation (if the container carries a display matrix) so the host
   * can rotate on the GPU in the native path. */
  p->videoRotation = 0;
  if (videoIndex >= 0) {
    const AVCodecParameters *cp = format->streams[videoIndex]->codecpar;
    const AVPacketSideData *sd = av_packet_side_data_get(cp->coded_side_data, cp->nb_coded_side_data,
                                                         AV_PKT_DATA_DISPLAYMATRIX);
    if (sd != NULL && sd->data != NULL && sd->size >= 9 * (int)sizeof(int32_t)) {
      double deg = -av_display_rotation_get((const int32_t *)sd->data);
      int r = ((int)(deg < 0 ? deg - 0.5 : deg + 0.5)) % 360;
      if (r < 0) r += 360;
      p->videoRotation = r;
    }
  }
  atomic_store(&p->subtitlePriming, audio != NULL && m3utv_asr_running(p->asr));
  emitEvent(p, generation, "ready", p->videoWidth, p->videoHeight, 0, "");

  AVPacket *packet = av_packet_alloc();
  AVFrame *frame = av_frame_alloc();
  int failed = packet == NULL || frame == NULL;
  if (failed) snprintf(errBuf, sizeof(errBuf), "Unable to allocate packet or frame");

  pthread_mutex_lock(&p->videoQueueMutex);
  p->videoQueueFinished = 0;
  pthread_mutex_unlock(&p->videoQueueMutex);
  if (!failed && video != NULL) {
    VideoWorkerArg *arg = (VideoWorkerArg *)malloc(sizeof(VideoWorkerArg));
    arg->player = p; arg->decoder = video; arg->stream = format->streams[videoIndex];
    arg->hasAudio = audio != NULL; arg->generation = generation;
    if (pthread_create(&p->videoWorker, NULL, videoWorker, arg) == 0) p->videoWorkerStarted = 1;
    else free(arg);
  }

  int64_t nextAudioTimeMs = 0;
  int readErrors = 0;
  int audioDecodeErrors = 0;  /* consecutive audio decode failures */
  while (!failed && !playerCancelled(p, generation)) {
    while (atomic_load(&p->paused) && !playerCancelled(p, generation) &&
           atomic_load(&p->pendingSeekMs) < 0) {
      sleepMs(20);
    }
    if (playerCancelled(p, generation)) break;
    const int64_t seekTargetMs = atomic_exchange(&p->pendingSeekMs, -1);
    if (seekTargetMs >= 0) {
      const int64_t targetUs = seekTargetMs * 1000;
      if (av_seek_frame(format, -1, targetUs, AVSEEK_FLAG_BACKWARD) >= 0) {
        pthread_mutex_lock(&p->videoQueueMutex);
        VideoPacketNode *node = p->videoHead;
        while (node != NULL) {
          VideoPacketNode *next = node->next;
          av_packet_free(&node->packet);
          free(node);
          node = next;
        }
        p->videoHead = NULL;
        p->videoTail = NULL;
        p->videoQueueBytes = 0;
        pthread_mutex_unlock(&p->videoQueueMutex);
        atomic_fetch_add(&p->videoFlushSerial, 1);
        pthread_cond_broadcast(&p->videoQueueChanged);
        if (audio != NULL) avcodec_flush_buffers(audio);
        pthread_mutex_lock(&p->audioMutex);
        p->pcmHead = 0;
        p->pcmCount = 0;
        p->audioBasePtsMs = -1;
        p->audioFramesSubmitted = 0;
        atomic_store(&p->audioClockReady, 0);
        pthread_cond_broadcast(&p->audioSpace);
        pthread_mutex_unlock(&p->audioMutex);
        atomic_store(&p->currentPositionMs, seekTargetMs);
      }
      continue;
    }
    const int readCode = av_read_frame(format, packet);
    if (readCode == AVERROR_EOF) break;
    if (readCode < 0) {
      /* Ride out a brief run of read errors (a packet drop FFmpeg's own
       * reconnect couldn't absorb) before declaring failure. Signal the UI it
       * is rebuffering on the first error of a burst. */
      av_packet_unref(packet);
      if (++readErrors <= M3UTV_READ_MAX_RETRIES && !playerCancelled(p, generation)) {
        enterBuffering(p, generation);
        sleepMs(M3UTV_READ_RETRY_DELAY_MS);
        continue;
      }
      avErr(readCode, errBuf, sizeof(errBuf));
      failed = 1;
      break;
    }
    if (packet->size > 0) p->bytesRead += packet->size;
    if (readErrors > 0) {
      /* Recovered: clear the rebuffering state in the UI. */
      readErrors = 0;
      exitBuffering(p, generation);
    }
    if (packet->stream_index == videoIndex && video != NULL) {
      if (!queueVideoPacket(p, packet, generation)) failed = 1;
    } else if (packet->stream_index == audioIndex && audio != NULL) {
      const int sendCode = avcodec_send_packet(audio, packet);
      if (sendCode < 0 && sendCode != AVERROR(EAGAIN)) {
        /* Skip a corrupt audio packet; only give up if failures are sustained. */
        if (++audioDecodeErrors > M3UTV_DECODE_MAX_ERRORS) { avErr(sendCode, errBuf, sizeof(errBuf)); failed = 1; }
      } else {
        while (!playerCancelled(p, generation)) {
          const int code = avcodec_receive_frame(audio, frame);
          if (code == AVERROR(EAGAIN) || code == AVERROR_EOF) break;
          if (code < 0) {
            if (++audioDecodeErrors > M3UTV_DECODE_MAX_ERRORS) { avErr(code, errBuf, sizeof(errBuf)); failed = 1; }
            break;
          }
          audioDecodeErrors = 0;
          int64_t frameTime = frameTimeMs(frame, format->streams[audioIndex]);
          if (frameTime == AV_NOPTS_VALUE) frameTime = nextAudioTimeMs;
          const int sampleRate = frame->sample_rate > 0 ? frame->sample_rate : 48000;
          nextAudioTimeMs = frameTime + (int64_t)frame->nb_samples * 1000 / sampleRate;
          const int ok = queueAudio(p, frame, frameTime, errBuf, sizeof(errBuf));
          av_frame_unref(frame);
          if (!ok) { failed = 1; break; }
        }
      }
    }
    av_packet_unref(packet);
  }
  if (!failed && !playerCancelled(p, generation) && audio != NULL &&
      avcodec_send_packet(audio, NULL) >= 0) {
    while (!playerCancelled(p, generation)) {
      const int code = avcodec_receive_frame(audio, frame);
      if (code == AVERROR(EAGAIN) || code == AVERROR_EOF) break;
      if (code < 0) break;
      int64_t frameTime = frameTimeMs(frame, format->streams[audioIndex]);
      if (frameTime == AV_NOPTS_VALUE) frameTime = nextAudioTimeMs;
      queueAudio(p, frame, frameTime, errBuf, sizeof(errBuf));
      av_frame_unref(frame);
    }
  }
  pthread_mutex_lock(&p->videoQueueMutex);
  p->videoQueueFinished = 1;
  pthread_mutex_unlock(&p->videoQueueMutex);
  pthread_cond_broadcast(&p->videoQueueChanged);
  if (p->videoWorkerStarted) { pthread_join(p->videoWorker, NULL); p->videoWorkerStarted = 0; }
  av_packet_free(&packet);
  av_frame_free(&frame);
  avcodec_free_context(&video);
  avcodec_free_context(&audio);
  avformat_close_input(&format);
  releaseAudio(p);
  if (failed && !playerCancelled(p, generation)) failPlayback(p, generation, AVERROR(EIO), errBuf);
  else if (!playerCancelled(p, generation)) emitEvent(p, generation, "completed", p->videoWidth, p->videoHeight, 0, "");
  return NULL;
}

void m3utv_player_play(M3UTVPlayer *p, const char *url, const char *userAgent, const char *proxyUrl,
                       int32_t generation, int32_t timeoutMs) {
  if (p == NULL || url == NULL || url[0] == '\0') return;
  m3utv_player_stop(p, 0);
  if (m3utv_asr_running(p->asr)) {
    m3utv_asr_clear(p->asr);
    resetSubtitleSync(p);
    atomic_store(&p->subtitleSyncEnabled, true);
  }
  atomic_store(&p->cancelled, false);
  atomic_store(&p->paused, false);
  atomic_store(&p->pendingSeekMs, -1);
  atomic_store(&p->currentPositionMs, 0);
  atomic_store(&p->durationMs, 0);
  atomic_store(&p->activeGeneration, generation);
  atomic_store(&p->shuttingDown, false);
  atomic_store(&p->buffering, false);
  p->playUrl = dupStr(url);
  p->playUserAgent = dupStr(userAgent);
  p->playProxy = dupStr(proxyUrl);
  p->playGeneration = generation;
  p->playTimeoutMs = timeoutMs < 1 ? 1 : timeoutMs;
  if (p->playUrl == NULL || (userAgent != NULL && p->playUserAgent == NULL) ||
      (proxyUrl != NULL && p->playProxy == NULL)) {
    free(p->playUrl); p->playUrl = NULL;
    free(p->playUserAgent); p->playUserAgent = NULL;
    free(p->playProxy); p->playProxy = NULL;
    failPlayback(p, generation, AVERROR(ENOMEM), "Unable to copy playback parameters");
    return;
  }
  if (pthread_create(&p->worker, NULL, worker, p) == 0) {
    p->workerStarted = 1;
  } else {
    free(p->playUrl); p->playUrl = NULL;
    free(p->playUserAgent); p->playUserAgent = NULL;
    free(p->playProxy); p->playProxy = NULL;
    failPlayback(p, generation, AVERROR(EIO), "Unable to start playback worker");
  }
}

void m3utv_player_stop(M3UTVPlayer *p, int32_t released) {
  if (p == NULL) return;
  atomic_store(&p->cancelled, true);
  atomic_store(&p->subtitlePriming, false);
  atomic_store(&p->deadlineMs, 0);
  if (m3utv_asr_running(p->asr)) m3utv_asr_clear(p->asr);
  pthread_cond_broadcast(&p->audioSpace);
  pthread_cond_broadcast(&p->videoQueueChanged);
  if (p->workerStarted) { pthread_join(p->worker, NULL); p->workerStarted = 0; }
  if (p->videoWorkerStarted) { pthread_join(p->videoWorker, NULL); p->videoWorkerStarted = 0; }
  free(p->playUrl); p->playUrl = NULL;
  free(p->playUserAgent); p->playUserAgent = NULL;
  free(p->playProxy); p->playProxy = NULL;
  pthread_mutex_lock(&p->videoQueueMutex);
  VideoPacketNode *node = p->videoHead;
  while (node != NULL) { VideoPacketNode *next = node->next; av_packet_free(&node->packet); free(node); node = next; }
  p->videoHead = NULL; p->videoTail = NULL; p->videoQueueBytes = 0; p->videoQueueFinished = 0;
  pthread_mutex_unlock(&p->videoQueueMutex);
  releaseAudio(p);
  if (p->sws != NULL) { sws_freeContext(p->sws); p->sws = NULL; }
  p->firstVideoFrame = 0;
  p->fpsFrameCount = 0;
  p->fpsWindowStartMs = 0;
  p->fpsLast = 0;
  p->bytesRead = 0;
  p->videoWidth = 0;
  p->videoHeight = 0;
  if (released) emitEvent(p, atomic_load(&p->activeGeneration), "released", 0, 0, 0, "");
}

int64_t m3utv_player_get_bytes_read(const M3UTVPlayer *p) {
  return p == NULL ? 0 : p->bytesRead;
}

void m3utv_player_set_headers(M3UTVPlayer *p, const char *headersCrLf) {
  if (p == NULL) return;
  pthread_mutex_lock(&p->headersMutex);
  free(p->playHeaders);
  p->playHeaders = (headersCrLf != NULL && headersCrLf[0] != '\0') ? dupStr(headersCrLf) : NULL;
  pthread_mutex_unlock(&p->headersMutex);
}

void m3utv_player_set_paused(M3UTVPlayer *p, int32_t paused) {
  if (p == NULL) return;
  const bool next = paused != 0;
  const bool prev = atomic_exchange(&p->paused, next);
  if (prev != next) {
    emitEvent(p, atomic_load(&p->activeGeneration), next ? "paused" : "playing",
              p->videoWidth, p->videoHeight, 0, "");
  }
}

void m3utv_player_seek(M3UTVPlayer *p, int64_t positionMs) {
  if (p == NULL) return;
  const int64_t clamped = positionMs < 0 ? 0 : positionMs;
  atomic_store(&p->pendingSeekMs, clamped);
}

int64_t m3utv_player_get_position_ms(const M3UTVPlayer *p) {
  if (p == NULL) return 0;
  const int64_t audioPts = atomic_load(&p->audioPlaybackPtsMs);
  const int64_t videoPts = atomic_load(&p->currentPositionMs);
  const int64_t best = videoPts > 0 ? videoPts : (audioPts > 0 ? audioPts : 0);
  return best;
}

int64_t m3utv_player_get_duration_ms(const M3UTVPlayer *p) {
  return p == NULL ? 0 : atomic_load(&p->durationMs);
}

void m3utv_player_destroy(M3UTVPlayer *p) {
  if (p == NULL) return;
  atomic_store(&p->shuttingDown, true);
  m3utv_player_stop(p, 0);
  m3utv_player_stop_subtitles(p);
  m3utv_asr_destroy(p->asr);
  free(p->pcm);
  free(p->rgba);
  free(p->scaled);
  free(p->asrSamples);
  free(p->playHeaders);
  pthread_mutex_destroy(&p->headersMutex);
  pthread_mutex_destroy(&p->surfaceMutex);
  pthread_mutex_destroy(&p->audioMutex);
  pthread_cond_destroy(&p->audioSpace);
  pthread_mutex_destroy(&p->videoQueueMutex);
  pthread_cond_destroy(&p->videoQueueChanged);
  pthread_mutex_destroy(&p->subtitleMutex);
  free(p);
}
