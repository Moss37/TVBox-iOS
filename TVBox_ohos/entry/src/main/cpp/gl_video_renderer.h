/*
 * GLES3 zero-copy(ish) video renderer for the HarmonyOS host.
 *
 * The shared C core (native/player) hands decoded frames untouched through
 * `render_frame_native` (YUV planes, no CPU swscale/RGBA). This renderer uploads
 * the Y/U/V (or NV12) planes as GL textures and does the YUV->RGB conversion and
 * scale-mode geometry in a shader, presenting into the XComponent's
 * OHNativeWindow via EGL. That removes the per-frame CPU colour conversion the
 * packed-RGBA path used to pay. It mirrors the Android GlVideoRenderer
 * one-to-one, differing only in the window/EGL-surface platform calls.
 *
 * Threading: `Render` runs on the core's video thread and owns all EGL/GLES
 * calls. The renderer holds its own reference on whatever window it is drawing
 * to, so the window stays alive until the video thread tears the EGL surface
 * down — the NAPI thread may release its own reference at any time.
 */
#ifndef M3UTV_GL_VIDEO_RENDERER_H
#define M3UTV_GL_VIDEO_RENDERER_H

#include <native_window/external_window.h>

#include <EGL/egl.h>
#include <GLES3/gl3.h>

#include "player_core.h"

class GlVideoRenderer {
 public:
  // True for the formats the shader handles; everything else keeps the core's
  // packed-RGBA fallback. Hardware surfaces are read back by the core first, so
  // we only advertise the software YUV layouts.
  bool Supports(int32_t pixfmt, bool isHardware) const;

  // Upload + convert + present one frame. Called on the core's video thread.
  void Render(OHNativeWindow* window, const M3UTVFrame* frame);

  // Release EGL/GLES resources (call once the video thread has stopped).
  void Shutdown();

 private:
  bool EnsureContext();
  bool EnsureSurface(OHNativeWindow* window);
  bool EnsureProgram();
  void UploadPlane(GLuint tex, int unit, int width, int height, int stride,
                   const uint8_t* data, GLint internalFormat, GLenum format, int bytesPerTexel);
  void TeardownSurface();

  EGLDisplay display_ = EGL_NO_DISPLAY;
  EGLContext context_ = EGL_NO_CONTEXT;
  EGLSurface surface_ = EGL_NO_SURFACE;
  EGLConfig config_ = nullptr;
  OHNativeWindow* window_ = nullptr;  // our own referenced handle

  GLuint program_ = 0;
  GLuint vao_ = 0;
  GLuint texY_ = 0, texU_ = 0, texV_ = 0;
  GLint locScale_ = -1, locRot_ = -1, locMode_ = -1;
  GLint locC0_ = -1, locC1_ = -1, locC2_ = -1, locOff_ = -1;
  GLint locTexY_ = -1, locTexU_ = -1, locTexV_ = -1;
};

#endif  // M3UTV_GL_VIDEO_RENDERER_H
