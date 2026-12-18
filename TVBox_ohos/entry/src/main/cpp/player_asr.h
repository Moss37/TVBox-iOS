#ifndef M3UTV_PLAYER_ASR_H
#define M3UTV_PLAYER_ASR_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct M3UTVAsr {
  int dummy;
} M3UTVAsr;

typedef void (*M3UTVAsrSink)(const char* text, const char* language, int64_t startMs, int64_t endMs,
                             void* ctx);

static inline M3UTVAsr* m3utv_asr_create(void) {
  static M3UTVAsr stub = {0};
  return &stub;
}

static inline void m3utv_asr_destroy(M3UTVAsr* asr) {
  (void)asr;
}

static inline int m3utv_asr_start(M3UTVAsr* asr, const char* modelPath, const char* language,
                                  M3UTVAsrSink sink, void* ctx, char* errorOut,
                                  size_t errorCapacity) {
  (void)asr;
  (void)modelPath;
  (void)language;
  (void)sink;
  (void)ctx;
  if (errorOut != NULL && errorCapacity > 0) {
    errorOut[0] = '\0';
  }
  return 0;
}

static inline void m3utv_asr_stop(M3UTVAsr* asr) {
  (void)asr;
}

static inline int m3utv_asr_running(const M3UTVAsr* asr) {
  (void)asr;
  return 0;
}

static inline void m3utv_asr_clear(M3UTVAsr* asr) {
  (void)asr;
}

static inline void m3utv_asr_feed(M3UTVAsr* asr, const int16_t* samples, size_t count,
                                  int64_t startMs) {
  (void)asr;
  (void)samples;
  (void)count;
  (void)startMs;
}

#ifdef __cplusplus
}
#endif

#endif
