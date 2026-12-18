#ifndef M3UTV_PLAYER_CORE_H
#define M3UTV_PLAYER_CORE_H

#include <stddef.h>
#include <stdint.h>

/*
 * Platform-independent FFmpeg playback core, shared by all three apps.
 *
 * The core owns everything that is not tied to an OS: demuxing, decoding, the
 * video worker thread, audio/video PTS sync, RGBA conversion, resampling, the
 * scale-mode geometry and the whisper subtitle tap. Everything platform-
 * specific — putting a frame on screen, playing PCM, delivering events to the
 * UI language — is injected by the host through the callback table below.
 *
 * Pure C ABI (like native/qr and native/push) so NAPI, JNI and Swift bind to it
 * without a shared C++ ABI. Strings are UTF-8; pointers handed to callbacks are
 * valid only for the duration of that call.
 *
 * Audio uses a PULL model: the core keeps a PCM ring buffer; the host's audio
 * callback (OHAudioRenderer / iOS AudioQueue / Android AAudio) calls
 * m3utv_player_pull_audio to fill each output buffer. The audio clock is
 * derived from how many bytes the host has pulled, and video is paced to it.
 */

#ifdef __cplusplus
extern "C" {
#endif

typedef struct M3UTVPlayer M3UTVPlayer;

enum {
  M3UTV_SCALE_FIT = 0,
  M3UTV_SCALE_FILL = 1,
  M3UTV_SCALE_ZOOM = 2
};

/* Pixel layout of a native frame's planes. Stable across FFmpeg versions so the
 * host never links libav*; the core maps the decoder's format onto these. */
enum {
  M3UTV_PIXFMT_UNKNOWN = 0,
  M3UTV_PIXFMT_YUV420P = 1, /* plane[0]=Y, plane[1]=U, plane[2]=V (8-bit) */
  M3UTV_PIXFMT_NV12 = 2,    /* plane[0]=Y, plane[1]=interleaved UV (8-bit) */
  M3UTV_PIXFMT_HW = 3,      /* opaque hardware surface — read hw_handle */
  M3UTV_PIXFMT_YUV420P10 = 4 /* plane[0]=Y, plane[1]=U, plane[2]=V (10-bit LE) */
};

/* Colour primaries/matrix the host feeds into its YUV->RGB conversion. */
enum {
  M3UTV_COLORSPACE_BT601 = 0,
  M3UTV_COLORSPACE_BT709 = 1,
  M3UTV_COLORSPACE_BT2020 = 2
};

enum {
  M3UTV_RANGE_LIMITED = 0, /* MPEG / studio swing (16-235) */
  M3UTV_RANGE_FULL = 1     /* JPEG / full swing (0-255) */
};

/* Concrete type of M3UTVFrame.hw_handle, so the host knows how to import it. */
enum {
  M3UTV_HW_NONE = 0,
  M3UTV_HW_VIDEOTOOLBOX = 1, /* hw_handle is a CVPixelBufferRef */
  M3UTV_HW_MEDIACODEC = 2,   /* hw_handle is an AVMediaCodecBuffer* */
  M3UTV_HW_OTHER = 3
};

/*
 * A decoded frame handed to the host untouched, for GPU upload + colour convert
 * + scaling (the zero-copy path). The core does no swscale, no RGBA conversion
 * and no letterboxing for these; the host uploads the planes (or imports the
 * hardware surface) as textures and does the colour-space conversion and
 * scale-mode geometry itself in a shader.
 *
 *  - pixfmt     : one of M3UTV_PIXFMT_*; M3UTV_PIXFMT_HW means the pixels live in
 *                 `hw_handle` and the plane pointers are not usable.
 *  - colorspace : one of M3UTV_COLORSPACE_*.
 *  - range      : one of M3UTV_RANGE_*.
 *  - hw_handle  : non-NULL only for hardware frames; its type is `hw_type`.
 *  - hw_type    : one of M3UTV_HW_*.
 *  - rotation   : display rotation in degrees (0/90/180/270) from the stream's
 *                 display matrix; the host applies it.
 *  - scale_mode : the active M3UTV_SCALE_* mode the host should honour.
 * Plane pointers/strides are valid only for the duration of the callback.
 */
typedef struct {
  int32_t pixfmt;
  int32_t width;
  int32_t height;
  const uint8_t* plane[4];
  int32_t stride[4];
  void* hw_handle;
  int32_t hw_type;
  int32_t colorspace;
  int32_t range;
  int32_t rotation;
  int32_t scale_mode;
} M3UTVFrame;

/*
 * Host callbacks. All are invoked on core-owned threads; the host must hop to
 * its UI thread itself where needed. `ctx` is the pointer passed to
 * m3utv_player_create.
 */
typedef struct {
  /*
   * A decoded video frame as tightly-packed RGBA8888 (row length = width*4).
   * The core has already scaled/letterboxed it to the target surface size the
   * host reported via m3utv_player_set_surface_size. Called on the video thread.
   */
  void (*render_frame)(const uint8_t* rgba, int32_t width, int32_t height, void* ctx);

  /*
   * Optional zero-copy path. When both `render_frame_native` and
   * `supports_pixfmt` are set and `supports_pixfmt` accepts a frame's format,
   * the core delivers the decoded frame here — untouched — instead of calling
   * `render_frame`, skipping all CPU scaling/colour conversion. The host uploads
   * the planes (or imports `hw_handle`) as GPU textures and converts + scales in
   * a shader. Leave both NULL to keep the packed-RGBA `render_frame` path.
   *
   * `supports_pixfmt` is queried once per format change: it receives the
   * M3UTV_PIXFMT_* value and `is_hardware` (1 when the frame is a hardware
   * surface whose `hw_handle` the host must import). Return non-zero to take the
   * frame on the native path. Called on the video thread, like `render_frame`.
   */
  void (*render_frame_native)(const M3UTVFrame* frame, void* ctx);
  int (*supports_pixfmt)(int32_t pixfmt, int32_t is_hardware, void* ctx);

  /*
   * Audio output format was (re)configured. The host should (re)build its audio
   * output for signed-16 interleaved PCM at this rate/channel count and start
   * pulling. Called before any audio is available.
   */
  void (*audio_configure)(int32_t sampleRate, int32_t channels, void* ctx);

  /* Playback stopped; the host should tear its audio output down. */
  void (*audio_stop)(void* ctx);

  /*
   * A lifecycle/telemetry event: state is one of
   * "buffering"/"ready"/"playing"/"completed"/"error"/"released"; width/height
   * carry the video size when known; code/message describe an error.
   *
   * Additionally, a "fps" telemetry event is emitted roughly once a second while
   * video is playing: `code` carries the measured rendered frames-per-second and
   * width/height the video size. Hosts that don't want an FPS overlay can ignore
   * the "fps" state; it never affects playback state.
   */
  void (*on_event)(int32_t generation, const char* state, int32_t width, int32_t height,
                   int32_t code, const char* message, void* ctx);

  /*
   * A subtitle lifecycle event. phase is "recognized"/"present"/"clear";
   * text/language are set for "recognized"; startMs/endMs are media timestamps.
   */
  void (*on_subtitle)(int64_t cueId, const char* phase, const char* text, const char* language,
                      int64_t startMs, int64_t endMs, void* ctx);
} M3UTVPlayerHost;

/* Creates an idle player bound to the host callbacks. Returns NULL on failure. */
M3UTVPlayer* m3utv_player_create(const M3UTVPlayerHost* host, void* ctx);

/* Stops and frees the player. NULL is a no-op. */
void m3utv_player_destroy(M3UTVPlayer* player);

/*
 * Reports the on-screen surface size in pixels so the core can scale frames to
 * it. Call whenever the surface is created or resized; 0x0 means "no surface"
 * and video rendering is suppressed until a real size arrives.
 */
void m3utv_player_set_surface_size(M3UTVPlayer* player, int32_t width, int32_t height);

/* Sets the scale mode (M3UTV_SCALE_*). Applies to subsequent frames. */
void m3utv_player_set_scale_mode(M3UTVPlayer* player, int32_t mode);

/*
 * Optional: hand the core an opaque native window handle for platforms whose
 * hardware decoder must be bound to the on-screen surface (HarmonyOS OHCODEC
 * takes an OHNativeWindow* in its device context). Pass NULL to clear it. The
 * core only uses this when it negotiates such a hardware decoder; platforms
 * whose hardware path is a plain hwaccel (Apple VideoToolbox, etc.) never need
 * to call this. Set it before m3utv_player_play so the decoder can pick it up.
 */
void m3utv_player_set_native_window(M3UTVPlayer* player, void* nativeWindow);

/*
 * Starts playing `url`. `userAgent`/`proxyUrl` may be empty. `generation` tags
 * every event from this playback so the host can drop stale ones; `timeoutMs`
 * bounds the open/read. Stops any current playback first.
 */
void m3utv_player_play(M3UTVPlayer* player, const char* url, const char* userAgent,
                       const char* proxyUrl, int32_t generation, int32_t timeoutMs);

/* Stops playback. `released` non-zero also emits a "released" event. */
void m3utv_player_stop(M3UTVPlayer* player, int32_t released);

/* Sets custom HTTP headers formatted as "Key: Value\r\n..." before play(). */
void m3utv_player_set_headers(M3UTVPlayer* player, const char* headersCrLf);

/* Pauses or resumes current playback (audio outputs silence while paused). */
void m3utv_player_set_paused(M3UTVPlayer* player, int32_t paused);

/* Requests a seek to `positionMs` on the next demux iteration. */
void m3utv_player_seek(M3UTVPlayer* player, int64_t positionMs);

/* Current playback position and stream duration in milliseconds (0 if live/unknown). */
int64_t m3utv_player_get_position_ms(const M3UTVPlayer* player);
int64_t m3utv_player_get_duration_ms(const M3UTVPlayer* player);

/*
 * Total bytes read off the input stream since the current playback started
 * (reset to 0 on stop/play). The host can sample this once a second and take
 * the delta to show a network speed, without needing any privileged OS traffic
 * API (HarmonyOS's statistics.getAllRxBytes needs the system_basic
 * GET_NETWORK_STATS permission a normal app can't hold). Returns 0 when player
 * is NULL or nothing has been read yet.
 */
int64_t m3utv_player_get_bytes_read(const M3UTVPlayer* player);

/*
 * Fills up to `bytes` of signed-16 interleaved PCM into `out`, returning the
 * number of bytes written (0 when nothing is buffered). Called from the host's
 * audio output callback. Thread-safe against play/stop.
 */
size_t m3utv_player_pull_audio(M3UTVPlayer* player, uint8_t* out, size_t bytes);

/* Live subtitles: loads the whisper model and taps decoded audio into it. */
int m3utv_player_start_subtitles(M3UTVPlayer* player, const char* modelPath, const char* language,
                                 char* errorOut, int errorCapacity);
void m3utv_player_stop_subtitles(M3UTVPlayer* player);
/* Marks a recognized cue's text ready for presentation at its media time. */
void m3utv_player_complete_subtitle(M3UTVPlayer* player, int64_t cueId);

#ifdef __cplusplus
}
#endif

#endif  /* M3UTV_PLAYER_CORE_H */
