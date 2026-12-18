cmake_minimum_required(VERSION 3.5.0)
project(tvbox_ffmpeg_player LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(DEPS "${CMAKE_CURRENT_SOURCE_DIR}/third_party/install/${OHOS_ARCH}")

foreach(name avformat avcodec avutil swresample swscale)
  set(path "${DEPS}/lib/lib${name}.so")
  if(NOT EXISTS "${path}")
    message(FATAL_ERROR "Missing ${path}.")
  endif()
  add_library(${name} SHARED IMPORTED)
  set_target_properties(${name} PROPERTIES IMPORTED_LOCATION "${path}")
endforeach()

add_library(tvbox_ffmpeg_player SHARED
  napi_init.cpp
  gl_video_renderer.cpp
  player_core.c)
target_include_directories(tvbox_ffmpeg_player PRIVATE
  "${DEPS}/include"
  "${CMAKE_CURRENT_SOURCE_DIR}")
target_compile_options(tvbox_ffmpeg_player PRIVATE -Wall -Wextra -Werror=return-type)

file(GLOB FFMPEG_VERSIONED_LIBS
  "${DEPS}/lib/libavformat.so.*"
  "${DEPS}/lib/libavcodec.so.*"
  "${DEPS}/lib/libavutil.so.*"
  "${DEPS}/lib/libswresample.so.*"
  "${DEPS}/lib/libswscale.so.*")
if(NOT FFMPEG_VERSIONED_LIBS)
  message(FATAL_ERROR "Missing versioned FFmpeg shared libraries under ${DEPS}/lib.")
endif()
foreach(ffmpeg_lib IN LISTS FFMPEG_VERSIONED_LIBS)
  get_filename_component(ffmpeg_name "${ffmpeg_lib}" NAME)
  get_filename_component(ffmpeg_real "${ffmpeg_lib}" REALPATH)
  add_custom_command(TARGET tvbox_ffmpeg_player POST_BUILD
    COMMAND "${CMAKE_COMMAND}" -E copy_if_different
      "${ffmpeg_real}"
      "$<TARGET_FILE_DIR:tvbox_ffmpeg_player>/${ffmpeg_name}"
    VERBATIM)
endforeach()

find_library(ACE_NAPI_LIB ace_napi.z)
find_library(NATIVE_WINDOW_LIB native_window)
find_library(NATIVE_BUFFER_LIB native_buffer)
find_library(OH_AUDIO_LIB ohaudio)
find_library(HILOG_LIB hilog_ndk.z)
find_library(Z_LIB z)
find_library(DL_LIB dl)
find_library(EGL_LIB EGL)
find_library(GLES_LIB GLESv3)

target_link_libraries(tvbox_ffmpeg_player PRIVATE
  avformat avcodec avutil swresample swscale
  ${ACE_NAPI_LIB} ${NATIVE_WINDOW_LIB} ${NATIVE_BUFFER_LIB}
  ${OH_AUDIO_LIB} ${HILOG_LIB} ${Z_LIB} ${DL_LIB} ${EGL_LIB} ${GLES_LIB})
