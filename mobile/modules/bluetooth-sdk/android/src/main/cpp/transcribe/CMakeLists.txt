cmake_minimum_required(VERSION 3.22)
project(nano_asr LANGUAGES C CXX)

# handy-computer/transcribe.cpp fcdf11ce393741db1bf7a84c9d3b6d74c6684866.
# Build separately from libsotto: each library embeds its own revision of ggml.
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(TRANSCRIBE_BUILD_TESTS OFF CACHE BOOL "")
set(TRANSCRIBE_BUILD_EXAMPLES OFF CACHE BOOL "")
set(GGML_NATIVE OFF CACHE BOOL "")
set(GGML_CPU_ARM_ARCH "armv8.2-a+dotprod" CACHE STRING "")
add_subdirectory("${TRANSCRIBE_DIR}" transcribe EXCLUDE_FROM_ALL)
# The runtime uses CMAKE_SOURCE_DIR/include when built as a top-level project.
target_include_directories(transcribe PUBLIC "${TRANSCRIBE_DIR}/include")

add_library(nano_asr SHARED nano.cpp)
target_compile_features(nano_asr PRIVATE cxx_std_17)
target_link_libraries(nano_asr PRIVATE transcribe)
target_link_options(nano_asr PRIVATE "-Wl,--exclude-libs,ALL" "-Wl,-z,max-page-size=16384")
