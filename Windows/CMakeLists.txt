cmake_minimum_required(VERSION 3.21)
project(SnapLiteWindows VERSION 0.2.0 LANGUAGES CXX RC)

if(NOT WIN32 OR NOT MSVC OR NOT CMAKE_SIZEOF_VOID_P EQUAL 8)
  message(FATAL_ERROR "Use an MSVC x64 developer prompt and a Windows 11 SDK.")
endif()
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")

add_library(snaplite_native STATIC src/image.cpp src/capture.cpp src/overlay.cpp src/pin.cpp
  src/annotations.cpp src/annotation_render.cpp src/toolbar.cpp src/ocr.cpp src/snap.cpp src/hotkeys.cpp)
target_include_directories(snaplite_native PUBLIC src)
target_compile_definitions(snaplite_native PUBLIC UNICODE _UNICODE WIN32_LEAN_AND_MEAN NOMINMAX
  _WIN32_WINNT=0x0A00 WINVER=0x0A00)
target_compile_options(snaplite_native PUBLIC "$<$<COMPILE_LANGUAGE:CXX>:/W4;/permissive-;/utf-8;/EHsc>")
target_link_libraries(snaplite_native PUBLIC user32 gdi32 shell32 comdlg32 dwmapi windowscodecs
  ole32 d2d1 dwrite shcore windowsapp advapi32 comctl32)

add_executable(SnapLite WIN32 src/main.cpp resources/SnapLite.rc resources/SnapLite.manifest)
target_include_directories(SnapLite PRIVATE resources)
target_link_libraries(SnapLite PRIVATE snaplite_native)
target_link_options(SnapLite PRIVATE /DYNAMICBASE /HIGHENTROPYVA /NXCOMPAT)
include(CTest)
if(BUILD_TESTING)
  add_executable(SnapLiteTests tests/main.cpp tests/capture_checks.cpp tests/image_checks.cpp tests/selection_checks.cpp
    tests/overlay_checks.cpp tests/annotation_checks.cpp tests/ocr_checks.cpp tests/snap_checks.cpp tests/hotkey_checks.cpp resources/SnapLite.manifest)
  target_link_libraries(SnapLiteTests PRIVATE snaplite_native)
  add_test(NAME native COMMAND SnapLiteTests)
  set_tests_properties(native PROPERTIES TIMEOUT 30)
endif()
