cmake_minimum_required(VERSION 3.24)
project(LudicrousPDF VERSION 0.2.2 LANGUAGES C CXX RC)
# Ship the runtime inside each module. The C API returns owning buffers to
# brick_core for disposal, so allocations never cross CRT boundaries.
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")
if(NOT WIN32 OR NOT MSVC OR NOT MSVC_CXX_ARCHITECTURE_ID STREQUAL "x64")
  message(FATAL_ERROR "Use MSVC x64 (Visual Studio or Ninja Multi-Config)")
endif()

# Match scripts/fetch-pdfium.sh. Keep Windows binaries out of the Mac vendor tree.
include(FetchContent)
FetchContent_Declare(pdfium_win
  URL https://github.com/bblanchon/pdfium-binaries/releases/download/chromium/8206/pdfium-v8-win-x64.tgz
  URL_HASH SHA256=e191876ad63ba83c104599daf331f1357e533ae945ebe8f6b89d288eea980d62
  DOWNLOAD_EXTRACT_TIMESTAMP TRUE)
FetchContent_MakeAvailable(pdfium_win)
find_package(PDFium CONFIG REQUIRED PATHS "${pdfium_win_SOURCE_DIR}" NO_DEFAULT_PATH)

add_library(brick_core SHARED ../core/brick_pdf.cpp)
target_compile_features(brick_core PUBLIC cxx_std_20)
target_compile_definitions(brick_core PRIVATE NOMINMAX WIN32_LEAN_AND_MEAN)
target_include_directories(brick_core PUBLIC ../core/include)
target_link_libraries(brick_core PRIVATE pdfium)
set_target_properties(brick_core PROPERTIES WINDOWS_EXPORT_ALL_SYMBOLS ON)
add_custom_command(TARGET brick_core POST_BUILD
  COMMAND ${CMAKE_COMMAND} -E copy_if_different
    "$<TARGET_FILE:pdfium>" "$<TARGET_FILE_DIR:brick_core>" VERBATIM)

# Verify Windows update metadata using the release public key already pinned on Mac.
file(READ "${CMAKE_CURRENT_SOURCE_DIR}/../macos/Info.plist" app_info)
string(REGEX MATCH "<key>SUPublicEDKey</key>[ \r\n\t]*<string>([a-zA-Z0-9+/=]+)</string>" public_entry "${app_info}")
if(NOT public_entry)
  message(FATAL_ERROR "Missing Ludicrous PDF release public key")
endif()
set(update_key "${CMAKE_MATCH_1}")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "../macos/Info.plist")
FetchContent_Declare(monocypher
  URL https://monocypher.org/download/monocypher-4.0.3.tar.gz
  URL_HASH SHA512=40904ada5c7ee4f7741733e38b69a30a4b0561cbffba5ffe7c2dce16136d540251ec0d9056ff606510d3b5b708fb8a40db7e0870d4a0b2dc17ba2bfb880f8965
  DOWNLOAD_EXTRACT_TIMESTAMP TRUE)
FetchContent_MakeAvailable(monocypher)
if(EXISTS "${monocypher_SOURCE_DIR}/monocypher-4.0.3/src/monocypher.c")
  set(monocypher_SOURCE_DIR "${monocypher_SOURCE_DIR}/monocypher-4.0.3")
endif()
add_library(update_signatures STATIC "${monocypher_SOURCE_DIR}/src/monocypher.c"
  "${monocypher_SOURCE_DIR}/src/optional/monocypher-ed25519.c")
target_include_directories(update_signatures PUBLIC "${monocypher_SOURCE_DIR}/src"
  "${monocypher_SOURCE_DIR}/src/optional")
install(FILES "${monocypher_SOURCE_DIR}/LICENCE.md" DESTINATION licenses RENAME Monocypher.md)

add_library(viewer STATIC chrome.cpp viewer.cpp engine.cpp editing.cpp desktop.cpp preferences.cpp workspace.cpp update.cpp update_ui.cpp)
target_compile_definitions(viewer PRIVATE LUDICROUS_VERSION="${PROJECT_VERSION}" LUDICROUS_PUBLIC_KEY="${update_key}")
target_compile_definitions(viewer PUBLIC UNICODE _UNICODE WIN32_LEAN_AND_MEAN NOMINMAX)
target_link_libraries(viewer PUBLIC brick_core d2d1 comctl32 comdlg32 ole32 shell32 shlwapi dwmapi uxtheme windowsapp winhttp bcrypt crypt32 advapi32 update_signatures)
add_executable(LudicrousPDF WIN32 main.cpp viewer.manifest app.rc)
target_link_libraries(LudicrousPDF PRIVATE viewer)

# A local, self-contained app folder with the runtime and its notices.
install(TARGETS LudicrousPDF brick_core RUNTIME DESTINATION .)
install(FILES "$<TARGET_FILE:pdfium>" ../samples/wayfarer-character-sheet.pdf DESTINATION .)
install(FILES ../LICENSE DESTINATION . RENAME LICENSE.txt)
install(FILES "${pdfium_win_SOURCE_DIR}/LICENSE" DESTINATION . RENAME PDFium-LICENSE.txt)
install(DIRECTORY "${pdfium_win_SOURCE_DIR}/licenses" DESTINATION .)

include(CTest)
if(BUILD_TESTING)
  find_package(Python3 3.10 REQUIRED COMPONENTS Interpreter)
  file(MAKE_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/../tmp")
  foreach(script tests/search_rotation tests/text_annotations tests/editing samples/tests/check_interactions)
    get_filename_component(name "${script}" NAME)
    add_test(NAME ${name} COMMAND "${Python3_EXECUTABLE}" -X utf8
      "${CMAKE_CURRENT_SOURCE_DIR}/../${script}.py")
    set_tests_properties(${name} PROPERTIES TIMEOUT 90
      ENVIRONMENT "BRICK_TEST_LIBRARY=$<TARGET_FILE:brick_core>")
  endforeach()
  add_test(NAME windows_save COMMAND "${Python3_EXECUTABLE}" -X utf8
    "${CMAKE_CURRENT_SOURCE_DIR}/save_test.py" "$<TARGET_FILE:brick_core>")
  set_tests_properties(windows_save PROPERTIES TIMEOUT 30)

  add_executable(update_test update_test.cpp viewer.manifest app.rc)
  target_link_libraries(update_test PRIVATE viewer)
  add_test(NAME windows_update COMMAND "${Python3_EXECUTABLE}" -X utf8
    "${CMAKE_CURRENT_SOURCE_DIR}/update_test.py" "$<TARGET_FILE:update_test>")
  set_tests_properties(windows_update PROPERTIES TIMEOUT 45)
  add_executable(desktop_test desktop_test.cpp viewer.manifest app.rc)
  target_link_libraries(desktop_test PRIVATE viewer psapi dxgi)
  add_test(NAME desktop_smoke COMMAND "${Python3_EXECUTABLE}" -X utf8
    "${CMAKE_CURRENT_SOURCE_DIR}/desktop_test.py" "$<TARGET_FILE:desktop_test>")
  add_test(NAME desktop_features COMMAND "${Python3_EXECUTABLE}" -X utf8
    "${CMAKE_CURRENT_SOURCE_DIR}/desktop_test.py" "$<TARGET_FILE:desktop_test>" --features)
  add_test(NAME desktop_session COMMAND "${Python3_EXECUTABLE}" -X utf8
    "${CMAKE_CURRENT_SOURCE_DIR}/desktop_test.py" "$<TARGET_FILE:desktop_test>" --session)
  add_test(NAME desktop_tabs COMMAND "${Python3_EXECUTABLE}" -X utf8
    "${CMAKE_CURRENT_SOURCE_DIR}/desktop_test.py" "$<TARGET_FILE:desktop_test>" --tabs)
  set_tests_properties(desktop_smoke desktop_features desktop_session desktop_tabs
    PROPERTIES TIMEOUT 45 LABELS desktop)
endif()
