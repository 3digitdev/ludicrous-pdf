cmake_minimum_required(VERSION 3.24)
project(LudicrousPDF LANGUAGES CXX)
if(NOT WIN32 OR NOT CMAKE_VS_PLATFORM_NAME STREQUAL "x64")
  message(FATAL_ERROR "Use the Visual Studio generator with -A x64")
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
endif()
