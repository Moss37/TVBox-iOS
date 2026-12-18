#include "gl_video_renderer.h"
#include "player_core.h"

#include <algorithm>
#include <cerrno>
#include <chrono>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <memory>
#include <mutex>
#include <new>
#include <string>
#include <utility>
#include <vector>

#include <napi/native_api.h>
#include <native_buffer/buffer_common.h>
#include <native_buffer/native_buffer.h>
#include <native_window/external_window.h>
#include <ohaudio/native_audiorenderer.h>
#include <ohaudio/native_audiostreambuilder.h>

namespace {

struct PlayerEvent {
  int32_t generation;
  std::string state;
  int32_t videoWidth;
  int32_t videoHeight;
  int32_t errorCode;
  std::string errorMessage;
  int32_t fps = 0;
  int32_t droppedFps = 0;
};

struct PlayerHost {
  M3UTVPlayer* player = nullptr;

  std::mutex eventsMutex;
  napi_threadsafe_function events = nullptr;

  std::mutex windowMutex;
  OHNativeWindow* window = nullptr;
  std::string surfaceId;

  std::mutex audioMutex;
  OH_AudioRenderer* renderer = nullptr;
};

PlayerHost g_player;
GlVideoRenderer g_gl;

class FpsMeter {
 public:
  void SetEmitter(std::function<void(int32_t, int32_t)> emit) {
    std::lock_guard<std::mutex> lock(mutex_);
    emit_ = std::move(emit);
  }

  void OnPresented() { Tick(1, 0); }

  void Reset() {
    std::lock_guard<std::mutex> lock(mutex_);
    frames_ = 0;
    dropped_ = 0;
    windowStart_ = std::chrono::steady_clock::time_point();
  }

 private:
  void Tick(int presented, int dropped) {
    std::function<void(int32_t, int32_t)> emit;
    int32_t fps = 0;
    int32_t droppedFps = 0;
    {
      std::lock_guard<std::mutex> lock(mutex_);
      const auto now = std::chrono::steady_clock::now();
      if (windowStart_ == std::chrono::steady_clock::time_point()) {
        windowStart_ = now;
        frames_ = 0;
        dropped_ = 0;
      }
      frames_ += presented;
      dropped_ += dropped;
      const auto elapsed =
          std::chrono::duration_cast<std::chrono::milliseconds>(now - windowStart_).count();
      if (elapsed < 1000 || !emit_) return;
      const int64_t seconds = std::max<int64_t>(elapsed, 1);
      fps = static_cast<int32_t>(frames_ * 1000 / seconds);
      droppedFps = static_cast<int32_t>(dropped_ * 1000 / seconds);
      frames_ = 0;
      dropped_ = 0;
      windowStart_ = now;
      emit = emit_;
    }
    emit(fps, droppedFps);
  }

  std::mutex mutex_;
  std::function<void(int32_t, int32_t)> emit_;
  std::chrono::steady_clock::time_point windowStart_;
  int64_t frames_ = 0;
  int64_t dropped_ = 0;
};

FpsMeter g_fps;

bool ParseSurfaceId(const std::string& value, uint64_t& result) {
  if (value.empty() || value.front() == '-' || value.front() == '+') return false;
  errno = 0;
  char* end = nullptr;
  const unsigned long long parsed = std::strtoull(value.c_str(), &end, 10);
  if (errno == ERANGE || end == value.c_str() || *end != '\0') return false;
  result = static_cast<uint64_t>(parsed);
  return true;
}

napi_value Undefined(napi_env env) {
  napi_value value = nullptr;
  napi_get_undefined(env, &value);
  return value;
}

napi_value ThrowTypeError(napi_env env, const char* message) {
  napi_throw_type_error(env, nullptr, message);
  return nullptr;
}

napi_value ThrowError(napi_env env, const std::string& message) {
  napi_throw_error(env, nullptr, message.c_str());
  return nullptr;
}

bool IsType(napi_env env, napi_value value, napi_valuetype expected) {
  napi_valuetype actual = napi_undefined;
  return napi_typeof(env, value, &actual) == napi_ok && actual == expected;
}

bool ReadString(napi_env env, napi_value value, std::string& result) {
  if (!IsType(env, value, napi_string)) return false;
  size_t length = 0;
  if (napi_get_value_string_utf8(env, value, nullptr, 0, &length) != napi_ok) return false;
  std::vector<char> buffer(length + 1, '\0');
  size_t copied = 0;
  if (napi_get_value_string_utf8(env, value, buffer.data(), buffer.size(), &copied) != napi_ok ||
      copied > length) {
    return false;
  }
  result.assign(buffer.data(), copied);
  return true;
}

bool ReadInt32(napi_env env, napi_value value, int32_t& result) {
  return IsType(env, value, napi_number) && napi_get_value_int32(env, value, &result) == napi_ok;
}

bool ReadInt64(napi_env env, napi_value value, int64_t& result) {
  return IsType(env, value, napi_number) && napi_get_value_int64(env, value, &result) == napi_ok;
}

bool ReadBoolean(napi_env env, napi_value value, bool& result) {
  return IsType(env, value, napi_boolean) && napi_get_value_bool(env, value, &result) == napi_ok;
}

void SetStringProperty(napi_env env, napi_value object, const char* name, const std::string& value) {
  napi_value jsValue = nullptr;
  if (napi_create_string_utf8(env, value.c_str(), value.size(), &jsValue) == napi_ok) {
    napi_set_named_property(env, object, name, jsValue);
  }
}

void SetIntProperty(napi_env env, napi_value object, const char* name, int32_t value) {
  napi_value jsValue = nullptr;
  if (napi_create_int32(env, value, &jsValue) == napi_ok) {
    napi_set_named_property(env, object, name, jsValue);
  }
}

void CallPlayerEvent(napi_env env, napi_value jsCallback, void*, void* data) {
  std::unique_ptr<PlayerEvent> event(static_cast<PlayerEvent*>(data));
  if (!env || !jsCallback || !event) return;
  napi_value object = nullptr;
  napi_value receiver = nullptr;
  if (napi_create_object(env, &object) != napi_ok || napi_get_undefined(env, &receiver) != napi_ok) {
    return;
  }
  SetIntProperty(env, object, "generation", event->generation);
  SetStringProperty(env, object, "state", event->state);
  SetIntProperty(env, object, "videoWidth", event->videoWidth);
  SetIntProperty(env, object, "videoHeight", event->videoHeight);
  SetIntProperty(env, object, "errorCode", event->errorCode);
  SetStringProperty(env, object, "errorMessage", event->errorMessage);
  if (event->state == "fps") {
    SetIntProperty(env, object, "fps", event->fps);
    SetIntProperty(env, object, "droppedFps", event->droppedFps);
  }
  napi_value arguments[] = {object};
  napi_call_function(env, receiver, jsCallback, 1, arguments, nullptr);
}

void HostRenderFrame(const uint8_t* rgba, int32_t width, int32_t height, void* ctx) {
  auto* host = static_cast<PlayerHost*>(ctx);
  std::lock_guard<std::mutex> lock(host->windowMutex);
  OHNativeWindow* window = host->window;
  if (!window || !rgba || width <= 0 || height <= 0) return;
  int32_t code = OH_NativeWindow_NativeWindowHandleOpt(window, SET_BUFFER_GEOMETRY, width, height);
  if (code == 0) {
    code = OH_NativeWindow_NativeWindowHandleOpt(window, SET_FORMAT, NATIVEBUFFER_PIXEL_FMT_RGBA_8888);
  }
  if (code == 0) {
    code = OH_NativeWindow_NativeWindowHandleOpt(
        window, SET_USAGE, static_cast<uint64_t>(NATIVEBUFFER_USAGE_CPU_WRITE));
  }
  OH_NativeWindow_NativeWindowSetScalingModeV2(window, OH_SCALING_MODE_SCALE_TO_WINDOW_V2);
  if (code != 0) return;
  Region region{nullptr, 0};
  OHNativeWindowBuffer* windowBuffer = nullptr;
  code = OH_NativeWindow_LockBuffer(window, region, &windowBuffer);
  if (code != 0 || !windowBuffer) return;
  OH_NativeBuffer* nativeBuffer = nullptr;
  void* address = nullptr;
  OH_NativeBuffer_Config config{};
  code = OH_NativeBuffer_FromNativeWindowBuffer(windowBuffer, &nativeBuffer);
  if (code == 0) code = OH_NativeBuffer_MapAndGetConfig(nativeBuffer, &address, &config);
  if (code == 0 && address && config.stride >= width * 4) {
    auto* destination = static_cast<uint8_t*>(address);
    const size_t rowBytes = static_cast<size_t>(width) * 4;
    for (int32_t row = 0; row < height; ++row) {
      std::memcpy(destination + static_cast<size_t>(row) * config.stride,
                  rgba + static_cast<size_t>(row) * rowBytes, rowBytes);
    }
    OH_NativeBuffer_Unmap(nativeBuffer);
    OH_NativeWindow_UnlockAndFlushBuffer(window);
    g_fps.OnPresented();
  } else {
    if (nativeBuffer && address) OH_NativeBuffer_Unmap(nativeBuffer);
    OH_NativeWindow_UnlockAndFlushBuffer(window);
  }
}

void HostRenderFrameNative(const M3UTVFrame* frame, void* ctx) {
  auto* host = static_cast<PlayerHost*>(ctx);
  std::lock_guard<std::mutex> lock(host->windowMutex);
  if (!host->window || !frame) return;
  g_gl.Render(host->window, frame);
  g_fps.OnPresented();
}

int HostSupportsPixfmt(int32_t pixfmt, int32_t isHardware, void* /*ctx*/) {
  return g_gl.Supports(pixfmt, isHardware != 0) ? 1 : 0;
}

int32_t HostOnAudioWrite(OH_AudioRenderer*, void* userData, void* audioData, int32_t size) {
  auto* host = static_cast<PlayerHost*>(userData);
  if (!host || !host->player || !audioData || size <= 0) return 0;
  return static_cast<int32_t>(
      m3utv_player_pull_audio(host->player, static_cast<uint8_t*>(audioData), static_cast<size_t>(size)));
}

void HostAudioConfigure(int32_t sampleRate, int32_t channels, void* ctx) {
  auto* host = static_cast<PlayerHost*>(ctx);
  std::lock_guard<std::mutex> lock(host->audioMutex);
  if (host->renderer) {
    OH_AudioRenderer_Stop(host->renderer);
    OH_AudioRenderer_Release(host->renderer);
    host->renderer = nullptr;
  }
  OH_AudioStreamBuilder* builder = nullptr;
  if (OH_AudioStreamBuilder_Create(&builder, AUDIOSTREAM_TYPE_RENDERER) != AUDIOSTREAM_SUCCESS ||
      !builder) {
    return;
  }
  const bool configured =
      OH_AudioStreamBuilder_SetSamplingRate(builder, sampleRate) == AUDIOSTREAM_SUCCESS &&
      OH_AudioStreamBuilder_SetChannelCount(builder, channels) == AUDIOSTREAM_SUCCESS &&
      OH_AudioStreamBuilder_SetSampleFormat(builder, AUDIOSTREAM_SAMPLE_S16LE) == AUDIOSTREAM_SUCCESS &&
      OH_AudioStreamBuilder_SetEncodingType(builder, AUDIOSTREAM_ENCODING_TYPE_RAW) == AUDIOSTREAM_SUCCESS &&
      OH_AudioStreamBuilder_SetLatencyMode(builder, AUDIOSTREAM_LATENCY_MODE_NORMAL) == AUDIOSTREAM_SUCCESS &&
      OH_AudioStreamBuilder_SetRendererInfo(builder, AUDIOSTREAM_USAGE_MOVIE) == AUDIOSTREAM_SUCCESS &&
      OH_AudioStreamBuilder_SetRendererWriteDataCallbackAdvanced(builder, HostOnAudioWrite, host) ==
          AUDIOSTREAM_SUCCESS &&
      OH_AudioStreamBuilder_GenerateRenderer(builder, &host->renderer) == AUDIOSTREAM_SUCCESS;
  OH_AudioStreamBuilder_Destroy(builder);
  if (!configured || !host->renderer ||
      OH_AudioRenderer_Start(host->renderer) != AUDIOSTREAM_SUCCESS) {
    if (host->renderer) {
      OH_AudioRenderer_Release(host->renderer);
      host->renderer = nullptr;
    }
  }
}

void HostAudioStop(void* ctx) {
  auto* host = static_cast<PlayerHost*>(ctx);
  std::lock_guard<std::mutex> lock(host->audioMutex);
  if (host->renderer) {
    OH_AudioRenderer_Stop(host->renderer);
    OH_AudioRenderer_Release(host->renderer);
    host->renderer = nullptr;
  }
}

void HostOnEvent(int32_t generation, const char* state, int32_t width, int32_t height, int32_t code,
                 const char* message, void* ctx) {
  if (state != nullptr && std::strcmp(state, "fps") == 0) return;
  auto* host = static_cast<PlayerHost*>(ctx);
  std::lock_guard<std::mutex> lock(host->eventsMutex);
  if (!host->events) return;
  auto* data = new (std::nothrow) PlayerEvent{generation, state ? state : "", width, height, code,
                                              message ? message : ""};
  if (!data) return;
  if (napi_call_threadsafe_function(host->events, data, napi_tsfn_nonblocking) != napi_ok) {
    delete data;
  }
}

M3UTVPlayer* EnsurePlayer() {
  if (g_player.player == nullptr) {
    static const M3UTVPlayerHost host = {
        .render_frame = HostRenderFrame,
        .render_frame_native = HostRenderFrameNative,
        .supports_pixfmt = HostSupportsPixfmt,
        .audio_configure = HostAudioConfigure,
        .audio_stop = HostAudioStop,
        .on_event = HostOnEvent,
        .on_subtitle = nullptr,
    };
    g_player.player = m3utv_player_create(&host, &g_player);
  }
  return g_player.player;
}

napi_value SetEventCallback(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1] = {nullptr};
  if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) != napi_ok || argc != 1 ||
      !IsType(env, argv[0], napi_function)) {
    return ThrowTypeError(env, "setEventCallback requires one function");
  }
  if (EnsurePlayer() == nullptr) return ThrowError(env, "Unable to create native player");
  std::lock_guard<std::mutex> lock(g_player.eventsMutex);
  if (g_player.events) {
    napi_release_threadsafe_function(g_player.events, napi_tsfn_abort);
    g_player.events = nullptr;
  }
  napi_value name = nullptr;
  if (napi_create_string_utf8(env, "tvbox-ffmpeg-events", NAPI_AUTO_LENGTH, &name) != napi_ok ||
      napi_create_threadsafe_function(env, argv[0], nullptr, name, 128, 1, nullptr, nullptr, nullptr,
                                      CallPlayerEvent, &g_player.events) != napi_ok) {
    return ThrowError(env, "Unable to create native player event callback");
  }
  g_fps.SetEmitter([](int32_t fps, int32_t droppedFps) {
    auto* host = &g_player;
    std::lock_guard<std::mutex> lock(host->eventsMutex);
    if (!host->events) return;
    auto* data = new (std::nothrow) PlayerEvent{};
    if (!data) return;
    data->state = "fps";
    data->fps = fps;
    data->droppedFps = droppedFps;
    if (napi_call_threadsafe_function(host->events, data, napi_tsfn_nonblocking) != napi_ok) {
      delete data;
    }
  });
  return Undefined(env);
}

napi_value SetSurfaceId(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1] = {nullptr};
  std::string surfaceId;
  if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) != napi_ok || argc != 1 ||
      !ReadString(env, argv[0], surfaceId)) {
    return ThrowTypeError(env, "setSurfaceId requires one decimal string");
  }
  uint64_t id = 0;
  if (!ParseSurfaceId(surfaceId, id)) return ThrowTypeError(env, "Invalid XComponent surface ID");
  M3UTVPlayer* player = EnsurePlayer();
  if (player == nullptr) return ThrowError(env, "Unable to create native player");
  OHNativeWindow* created = nullptr;
  const int32_t code = OH_NativeWindow_CreateNativeWindowFromSurfaceId(id, &created);
  if (code != 0 || !created) {
    return ThrowError(env, "Unable to create NativeWindow from surface ID (" + std::to_string(code) + ")");
  }
  int32_t geometryHeight = 0;
  int32_t geometryWidth = 0;
  if (OH_NativeWindow_NativeWindowHandleOpt(created, GET_BUFFER_GEOMETRY, &geometryHeight,
                                            &geometryWidth) != 0 ||
      geometryWidth <= 0 || geometryHeight <= 0) {
    geometryWidth = 1920;
    geometryHeight = 1080;
  }
  {
    std::lock_guard<std::mutex> lock(g_player.windowMutex);
    if (g_player.window) OH_NativeWindow_DestroyNativeWindow(g_player.window);
    g_player.window = created;
    g_player.surfaceId = surfaceId;
  }
  m3utv_player_set_surface_size(player, geometryWidth, geometryHeight);
  m3utv_player_set_native_window(player, created);
  return Undefined(env);
}

napi_value ClearSurfaceId(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1] = {nullptr};
  if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) != napi_ok) {
    return ThrowError(env, "Unable to read clearSurfaceId arguments");
  }
  std::string surfaceId;
  if (argc == 1 && !ReadString(env, argv[0], surfaceId)) {
    return ThrowTypeError(env, "clearSurfaceId accepts an optional string");
  }
  if (g_player.player) m3utv_player_set_surface_size(g_player.player, 0, 0);
  if (g_player.player) m3utv_player_set_native_window(g_player.player, nullptr);
  std::lock_guard<std::mutex> lock(g_player.windowMutex);
  if (!surfaceId.empty() && surfaceId != g_player.surfaceId) return Undefined(env);
  g_player.surfaceId.clear();
  if (g_player.window) {
    OH_NativeWindow_DestroyNativeWindow(g_player.window);
    g_player.window = nullptr;
  }
  return Undefined(env);
}

napi_value SetScaleMode(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1] = {nullptr};
  int32_t mode = 0;
  if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) != napi_ok || argc != 1 ||
      !ReadInt32(env, argv[0], mode) || mode < 0 || mode > 2) {
    return ThrowTypeError(env, "setScaleMode requires 0, 1, or 2");
  }
  M3UTVPlayer* player = EnsurePlayer();
  if (player == nullptr) return ThrowError(env, "Unable to create native player");
  m3utv_player_set_scale_mode(player, mode);
  return Undefined(env);
}

napi_value SetHeaders(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1] = {nullptr};
  std::string headers;
  if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) != napi_ok || argc != 1 ||
      !ReadString(env, argv[0], headers)) {
    return ThrowTypeError(env, "setHeaders requires one string");
  }
  M3UTVPlayer* player = EnsurePlayer();
  if (player == nullptr) return ThrowError(env, "Unable to create native player");
  m3utv_player_set_headers(player, headers.c_str());
  return Undefined(env);
}

napi_value Play(napi_env env, napi_callback_info info) {
  size_t argc = 5;
  napi_value argv[5] = {nullptr, nullptr, nullptr, nullptr, nullptr};
  std::string url;
  std::string userAgent;
  std::string proxyUrl;
  int32_t generation = 0;
  int32_t timeoutMs = 0;
  if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) != napi_ok || argc != 5 ||
      !ReadString(env, argv[0], url) || !ReadString(env, argv[1], userAgent) ||
      !ReadString(env, argv[2], proxyUrl) || !ReadInt32(env, argv[3], generation) ||
      !ReadInt32(env, argv[4], timeoutMs)) {
    return ThrowTypeError(env, "play requires url, userAgent, proxyUrl, generation, and timeoutMs");
  }
  if (url.empty()) return ThrowTypeError(env, "Playback URL must not be empty");
  if (generation <= 0 || timeoutMs <= 0) {
    return ThrowTypeError(env, "generation and timeoutMs must be positive integers");
  }
  M3UTVPlayer* player = EnsurePlayer();
  if (player == nullptr) return ThrowError(env, "Unable to create native player");
  g_fps.Reset();
  m3utv_player_play(player, url.c_str(), userAgent.c_str(), proxyUrl.c_str(), generation, timeoutMs);
  return Undefined(env);
}

napi_value Pause(napi_env env, napi_callback_info /*info*/) {
  if (g_player.player) m3utv_player_set_paused(g_player.player, 1);
  return Undefined(env);
}

napi_value Resume(napi_env env, napi_callback_info /*info*/) {
  if (g_player.player) m3utv_player_set_paused(g_player.player, 0);
  return Undefined(env);
}

napi_value Seek(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1] = {nullptr};
  int64_t posMs = 0;
  if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) != napi_ok || argc != 1 ||
      !ReadInt64(env, argv[0], posMs)) {
    return ThrowTypeError(env, "seek requires positionMs");
  }
  if (g_player.player) m3utv_player_seek(g_player.player, posMs);
  return Undefined(env);
}

napi_value Stop(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1] = {nullptr};
  if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) != napi_ok) {
    return ThrowError(env, "Unable to read stop arguments");
  }
  bool released = false;
  if (argc == 1 && !ReadBoolean(env, argv[0], released)) {
    return ThrowTypeError(env, "stop accepts an optional boolean");
  }
  if (g_player.player) m3utv_player_stop(g_player.player, released ? 1 : 0);
  g_fps.Reset();
  return Undefined(env);
}

napi_value GetPositionMs(napi_env env, napi_callback_info /*info*/) {
  const int64_t pos = g_player.player ? m3utv_player_get_position_ms(g_player.player) : 0;
  napi_value result = nullptr;
  if (napi_create_int64(env, pos, &result) != napi_ok) return Undefined(env);
  return result;
}

napi_value GetDurationMs(napi_env env, napi_callback_info /*info*/) {
  const int64_t dur = g_player.player ? m3utv_player_get_duration_ms(g_player.player) : 0;
  napi_value result = nullptr;
  if (napi_create_int64(env, dur, &result) != napi_ok) return Undefined(env);
  return result;
}

napi_value GetBytesRead(napi_env env, napi_callback_info /*info*/) {
  const int64_t bytes = g_player.player ? m3utv_player_get_bytes_read(g_player.player) : 0;
  napi_value result = nullptr;
  if (napi_create_int64(env, bytes, &result) != napi_ok) return Undefined(env);
  return result;
}

void ShutdownPlayer() {
  if (g_player.player) {
    m3utv_player_destroy(g_player.player);
    g_player.player = nullptr;
  }
  {
    std::lock_guard<std::mutex> lock(g_player.windowMutex);
    g_gl.Shutdown();
    g_player.surfaceId.clear();
    if (g_player.window) {
      OH_NativeWindow_DestroyNativeWindow(g_player.window);
      g_player.window = nullptr;
    }
  }
  {
    std::lock_guard<std::mutex> lock(g_player.audioMutex);
    if (g_player.renderer) {
      OH_AudioRenderer_Stop(g_player.renderer);
      OH_AudioRenderer_Release(g_player.renderer);
      g_player.renderer = nullptr;
    }
  }
  {
    std::lock_guard<std::mutex> lock(g_player.eventsMutex);
    if (g_player.events) {
      napi_release_threadsafe_function(g_player.events, napi_tsfn_abort);
      g_player.events = nullptr;
    }
  }
  g_fps.Reset();
}

napi_value Shutdown(napi_env env, napi_callback_info /*info*/) {
  ShutdownPlayer();
  return Undefined(env);
}

napi_value Init(napi_env env, napi_value exports) {
  const napi_property_descriptor descriptors[] = {
      {"setEventCallback", nullptr, SetEventCallback, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"setSurfaceId", nullptr, SetSurfaceId, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"clearSurfaceId", nullptr, ClearSurfaceId, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"setScaleMode", nullptr, SetScaleMode, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"setHeaders", nullptr, SetHeaders, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"play", nullptr, Play, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"pause", nullptr, Pause, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"resume", nullptr, Resume, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"seek", nullptr, Seek, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"stop", nullptr, Stop, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"getPositionMs", nullptr, GetPositionMs, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"getDurationMs", nullptr, GetDurationMs, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"getBytesRead", nullptr, GetBytesRead, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"shutdown", nullptr, Shutdown, nullptr, nullptr, nullptr, napi_default, nullptr},
  };
  napi_define_properties(env, exports, sizeof(descriptors) / sizeof(descriptors[0]), descriptors);
  return exports;
}

napi_module g_module = {
    1,
    0,
    nullptr,
    Init,
    "tvbox_ffmpeg_player",
    nullptr,
    {nullptr},
};

}  // namespace

extern "C" __attribute__((constructor)) void RegisterTvboxFfmpegPlayerModule() {
  napi_module_register(&g_module);
}
