#include "gl_video_renderer.h"

#include <cmath>
#include <cstring>

namespace {

constexpr int kPixfmtYuv420p = 1;  // M3UTV_PIXFMT_YUV420P
constexpr int kPixfmtNv12 = 2;     // M3UTV_PIXFMT_NV12

const char* kVertexShader =
    "#version 300 es\n"
    "uniform vec2 uScale;\n"
    "uniform float uRot;\n"
    "out vec2 vUv;\n"
    "void main() {\n"
    "  vec2 pos[4] = vec2[4](vec2(-1.,-1.), vec2(1.,-1.), vec2(-1.,1.), vec2(1.,1.));\n"
    "  vec2 uv[4]  = vec2[4](vec2(0.,1.),  vec2(1.,1.),  vec2(0.,0.),  vec2(1.,0.));\n"
    "  gl_Position = vec4(pos[gl_VertexID] * uScale, 0., 1.);\n"
    "  vec2 c = uv[gl_VertexID] - 0.5;\n"
    "  float s = sin(uRot), co = cos(uRot);\n"
    "  vUv = vec2(c.x * co - c.y * s, c.x * s + c.y * co) + 0.5;\n"
    "}\n";

const char* kFragmentShader =
    "#version 300 es\n"
    "precision mediump float;\n"
    "uniform sampler2D texY;\n"
    "uniform sampler2D texU;\n"
    "uniform sampler2D texV;\n"
    "uniform int uMode;\n"
    "uniform vec3 c0;\n"
    "uniform vec3 c1;\n"
    "uniform vec3 c2;\n"
    "uniform vec3 off;\n"
    "in vec2 vUv;\n"
    "out vec4 frag;\n"
    "void main() {\n"
    "  float y = texture(texY, vUv).r;\n"
    "  float cb, cr;\n"
    "  if (uMode == 2) { vec2 uv = texture(texU, vUv).rg; cb = uv.x; cr = uv.y; }\n"
    "  else { cb = texture(texU, vUv).r; cr = texture(texV, vUv).r; }\n"
    "  vec3 rgb = c0 * y + c1 * cb + c2 * cr + off;\n"
    "  frag = vec4(clamp(rgb, 0.0, 1.0), 1.0);\n"
    "}\n";

GLuint Compile(GLenum type, const char* src) {
  GLuint shader = glCreateShader(type);
  glShaderSource(shader, 1, &src, nullptr);
  glCompileShader(shader);
  GLint ok = GL_FALSE;
  glGetShaderiv(shader, GL_COMPILE_STATUS, &ok);
  if (ok != GL_TRUE) {
    glDeleteShader(shader);
    return 0;
  }
  return shader;
}

// YUV->RGB columns so rgb = c0*Y + c1*Cb + c2*Cr + off, samples in [0,1].
struct YuvMatrix {
  float c0[3];
  float c1[3];
  float c2[3];
  float off[3];
};

YuvMatrix BuildMatrix(int colorspace, int range) {
  float kr, kb;
  switch (colorspace) {
    case 1: kr = 0.2126f; kb = 0.0722f; break;   // BT.709
    case 2: kr = 0.2627f; kb = 0.0593f; break;   // BT.2020
    default: kr = 0.299f; kb = 0.114f; break;    // BT.601
  }
  const float kg = 1.0f - kr - kb;
  const float rV = 2.0f * (1.0f - kr);
  const float bU = 2.0f * (1.0f - kb);
  const float gU = -2.0f * (1.0f - kb) * kb / kg;
  const float gV = -2.0f * (1.0f - kr) * kr / kg;
  float yGain = 1.0f, yBias = 0.0f, chromaGain = 1.0f;
  if (range != 1) {  // limited range
    yGain = 255.0f / 219.0f;
    yBias = -16.0f / 255.0f * yGain;
    chromaGain = 255.0f / 224.0f;
  }
  YuvMatrix m;
  m.c0[0] = yGain; m.c0[1] = yGain; m.c0[2] = yGain;
  m.c1[0] = 0.0f;             m.c1[1] = gU * chromaGain; m.c1[2] = bU * chromaGain;
  m.c2[0] = rV * chromaGain;  m.c2[1] = gV * chromaGain; m.c2[2] = 0.0f;
  m.off[0] = yBias - m.c2[0] * 0.5f;
  m.off[1] = yBias - m.c1[1] * 0.5f - m.c2[1] * 0.5f;
  m.off[2] = yBias - m.c1[2] * 0.5f;
  return m;
}

}  // namespace

bool GlVideoRenderer::Supports(int32_t pixfmt, bool isHardware) const {
  if (isHardware) return false;  // core reads hardware surfaces back to YUV first
  return pixfmt == kPixfmtNv12 || pixfmt == kPixfmtYuv420p;
}

bool GlVideoRenderer::EnsureContext() {
  if (context_ != EGL_NO_CONTEXT) return true;
  display_ = eglGetDisplay(EGL_DEFAULT_DISPLAY);
  if (display_ == EGL_NO_DISPLAY) return false;
  if (eglInitialize(display_, nullptr, nullptr) != EGL_TRUE) return false;
  const EGLint attribs[] = {EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT, EGL_SURFACE_TYPE,
                            EGL_WINDOW_BIT,       EGL_RED_SIZE,       8,
                            EGL_GREEN_SIZE,       8,                  EGL_BLUE_SIZE,
                            8,                    EGL_NONE};
  EGLint numConfigs = 0;
  if (eglChooseConfig(display_, attribs, &config_, 1, &numConfigs) != EGL_TRUE || numConfigs < 1) {
    return false;
  }
  const EGLint ctxAttribs[] = {EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE};
  context_ = eglCreateContext(display_, config_, EGL_NO_CONTEXT, ctxAttribs);
  return context_ != EGL_NO_CONTEXT;
}

bool GlVideoRenderer::EnsureSurface(OHNativeWindow* window) {
  if (window == nullptr) return false;
  if (surface_ != EGL_NO_SURFACE && window_ == window) return true;
  TeardownSurface();
  window_ = window;
  OH_NativeWindow_NativeObjectReference(window_);
  surface_ = eglCreateWindowSurface(display_, config_,
                                    reinterpret_cast<EGLNativeWindowType>(window_), nullptr);
  if (surface_ == EGL_NO_SURFACE) {
    OH_NativeWindow_NativeObjectUnreference(window_);
    window_ = nullptr;
    return false;
  }
  return true;
}

void GlVideoRenderer::TeardownSurface() {
  if (surface_ != EGL_NO_SURFACE) {
    eglMakeCurrent(display_, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    eglDestroySurface(display_, surface_);
    surface_ = EGL_NO_SURFACE;
  }
  if (window_ != nullptr) {
    OH_NativeWindow_NativeObjectUnreference(window_);
    window_ = nullptr;
  }
}

bool GlVideoRenderer::EnsureProgram() {
  if (program_ != 0) return true;
  GLuint vs = Compile(GL_VERTEX_SHADER, kVertexShader);
  GLuint fs = Compile(GL_FRAGMENT_SHADER, kFragmentShader);
  if (vs == 0 || fs == 0) {
    if (vs) glDeleteShader(vs);
    if (fs) glDeleteShader(fs);
    return false;
  }
  program_ = glCreateProgram();
  glAttachShader(program_, vs);
  glAttachShader(program_, fs);
  glLinkProgram(program_);
  glDeleteShader(vs);
  glDeleteShader(fs);
  GLint ok = GL_FALSE;
  glGetProgramiv(program_, GL_LINK_STATUS, &ok);
  if (ok != GL_TRUE) {
    glDeleteProgram(program_);
    program_ = 0;
    return false;
  }
  locScale_ = glGetUniformLocation(program_, "uScale");
  locRot_ = glGetUniformLocation(program_, "uRot");
  locMode_ = glGetUniformLocation(program_, "uMode");
  locC0_ = glGetUniformLocation(program_, "c0");
  locC1_ = glGetUniformLocation(program_, "c1");
  locC2_ = glGetUniformLocation(program_, "c2");
  locOff_ = glGetUniformLocation(program_, "off");
  locTexY_ = glGetUniformLocation(program_, "texY");
  locTexU_ = glGetUniformLocation(program_, "texU");
  locTexV_ = glGetUniformLocation(program_, "texV");
  glGenVertexArrays(1, &vao_);
  glGenTextures(1, &texY_);
  glGenTextures(1, &texU_);
  glGenTextures(1, &texV_);
  return true;
}

void GlVideoRenderer::UploadPlane(GLuint tex, int unit, int width, int height, int stride,
                                  const uint8_t* data, GLint internalFormat, GLenum format,
                                  int bytesPerTexel) {
  glActiveTexture(GL_TEXTURE0 + unit);
  glBindTexture(GL_TEXTURE_2D, tex);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
  glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
  glPixelStorei(GL_UNPACK_ROW_LENGTH, stride / bytesPerTexel);
  glTexImage2D(GL_TEXTURE_2D, 0, internalFormat, width, height, 0, format, GL_UNSIGNED_BYTE, data);
  glPixelStorei(GL_UNPACK_ROW_LENGTH, 0);
}

void GlVideoRenderer::Render(OHNativeWindow* window, const M3UTVFrame* frame) {
  if (frame == nullptr || frame->width <= 0 || frame->height <= 0) return;
  if (!EnsureContext() || !EnsureSurface(window)) return;
  // The core spins up a fresh video thread on every channel switch, and an EGL
  // context is bound per-thread. Bind it to *this* thread for the frame and
  // release it at the end, so the next stream's thread can bind it too —
  // otherwise the context stays owned by the previous (now-exited) thread and
  // every GL call here silently no-ops, freezing the picture on the last frame.
  if (eglMakeCurrent(display_, surface_, surface_, context_) != EGL_TRUE) return;
  if (!EnsureProgram()) {
    eglMakeCurrent(display_, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    return;
  }

  // OHOS reports the window geometry as (height, width) in that order.
  int winH = 0, winW = 0;
  OH_NativeWindow_NativeWindowHandleOpt(window_, GET_BUFFER_GEOMETRY, &winH, &winW);
  const int surfW = winW > 0 ? winW : frame->width;
  const int surfH = winH > 0 ? winH : frame->height;

  // Scale-mode geometry (letterbox / zoom), honouring display rotation.
  const int rot = ((frame->rotation % 360) + 360) % 360;
  const bool rotated = rot == 90 || rot == 270;
  const float vw = static_cast<float>(rotated ? frame->height : frame->width);
  const float vh = static_cast<float>(rotated ? frame->width : frame->height);
  const float rotationRad = static_cast<float>(rot) * 3.14159265f / 180.0f;
  float sx = 1.0f, sy = 1.0f;
  if (vw > 0 && vh > 0 && surfW > 0 && surfH > 0) {
    const float videoAspect = vw / vh;
    const float surfAspect = static_cast<float>(surfW) / static_cast<float>(surfH);
    if (frame->scale_mode == 1) {  // FILL: stretch
      sx = 1.0f; sy = 1.0f;
    } else if (frame->scale_mode == 2) {  // ZOOM: cover
      if (videoAspect > surfAspect) { sx = videoAspect / surfAspect; sy = 1.0f; }
      else { sx = 1.0f; sy = surfAspect / videoAspect; }
    } else {  // FIT: letterbox
      if (videoAspect > surfAspect) { sx = 1.0f; sy = surfAspect / videoAspect; }
      else { sx = videoAspect / surfAspect; sy = 1.0f; }
    }
  }

  glViewport(0, 0, surfW, surfH);
  glClearColor(0.0f, 0.0f, 0.0f, 1.0f);
  glClear(GL_COLOR_BUFFER_BIT);
  glUseProgram(program_);
  glBindVertexArray(vao_);

  const int w = frame->width, h = frame->height;
  const int cw = (w + 1) / 2, ch = (h + 1) / 2;
  const int mode = frame->pixfmt;
  UploadPlane(texY_, 0, w, h, frame->stride[0], frame->plane[0], GL_R8, GL_RED, 1);
  if (mode == kPixfmtNv12) {
    UploadPlane(texU_, 1, cw, ch, frame->stride[1], frame->plane[1], GL_RG8, GL_RG, 2);
  } else {
    UploadPlane(texU_, 1, cw, ch, frame->stride[1], frame->plane[1], GL_R8, GL_RED, 1);
    UploadPlane(texV_, 2, cw, ch, frame->stride[2], frame->plane[2], GL_R8, GL_RED, 1);
  }

  const YuvMatrix m = BuildMatrix(frame->colorspace, frame->range);
  glUniform2f(locScale_, sx, sy);
  glUniform1f(locRot_, rotationRad);
  glUniform1i(locMode_, mode);
  glUniform3fv(locC0_, 1, m.c0);
  glUniform3fv(locC1_, 1, m.c1);
  glUniform3fv(locC2_, 1, m.c2);
  glUniform3fv(locOff_, 1, m.off);
  glUniform1i(locTexY_, 0);
  glUniform1i(locTexU_, 1);
  glUniform1i(locTexV_, 2);

  glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
  eglSwapBuffers(display_, surface_);
  // Release the context so the next frame's (possibly different) video thread
  // can bind it.
  eglMakeCurrent(display_, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
}

void GlVideoRenderer::Shutdown() {
  if (display_ == EGL_NO_DISPLAY) return;
  eglMakeCurrent(display_, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
  if (texY_) glDeleteTextures(1, &texY_);
  if (texU_) glDeleteTextures(1, &texU_);
  if (texV_) glDeleteTextures(1, &texV_);
  if (vao_) glDeleteVertexArrays(1, &vao_);
  if (program_) glDeleteProgram(program_);
  texY_ = texU_ = texV_ = vao_ = program_ = 0;
  TeardownSurface();
  if (context_ != EGL_NO_CONTEXT) { eglDestroyContext(display_, context_); context_ = EGL_NO_CONTEXT; }
  eglTerminate(display_);
  display_ = EGL_NO_DISPLAY;
}
