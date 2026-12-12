cmake_minimum_required(VERSION 3.22)
project(sotto LANGUAGES C CXX)

# Build with a pinned local llama.cpp checkout. No server, model download or GPU runtime.
set(BUILD_SHARED_LIBS OFF)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(GGML_NATIVE OFF)
set(GGML_OPENMP OFF)
set(GGML_LLAMAFILE OFF)
set(GGML_CPU_ARM_ARCH "armv8.2-a+dotprod")
set(LLAMA_OPENSSL OFF)
set(LLAMA_BUILD_COMMON OFF)
add_subdirectory("${LLAMA_DIR}" llama EXCLUDE_FROM_ALL)

add_library(sotto SHARED sotto.cpp)
target_compile_features(sotto PRIVATE cxx_std_17)
target_link_libraries(sotto PRIVATE llama)
target_link_options(sotto PRIVATE "-Wl,--exclude-libs,ALL" "-Wl,-z,max-page-size=16384")
