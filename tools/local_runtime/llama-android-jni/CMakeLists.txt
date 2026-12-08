cmake_minimum_required(VERSION 3.22)
project(ares_llama LANGUAGES C CXX)

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

if(NOT DEFINED ARES_LLAMA_SRC_DIR OR NOT EXISTS "${ARES_LLAMA_SRC_DIR}/CMakeLists.txt")
    message(FATAL_ERROR "ARES_LLAMA_SRC_DIR must point to the verified pinned llama.cpp source tree")
endif()

# CPU NEON only, static internal archives, no subprocesses, no GPU/OpenSSL/server tools.
set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
set(GGML_BACKEND_DL OFF CACHE BOOL "" FORCE)
set(GGML_OPENMP OFF CACHE BOOL "" FORCE)
set(GGML_NATIVE OFF CACHE BOOL "" FORCE)
set(GGML_LLAMAFILE OFF CACHE BOOL "" FORCE)
set(GGML_CPU_KLEIDIAI OFF CACHE BOOL "" FORCE)
set(GGML_VULKAN OFF CACHE BOOL "" FORCE)
set(GGML_METAL OFF CACHE BOOL "" FORCE)
set(GGML_CUDA OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_COMMON ON CACHE BOOL "" FORCE)
set(LLAMA_BUILD_TESTS OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_TOOLS OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_SERVER OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_APP OFF CACHE BOOL "" FORCE)
set(LLAMA_OPENSSL OFF CACHE BOOL "" FORCE)
set(LLAMA_SUBPROCESS OFF CACHE BOOL "" FORCE)
set(LLAMA_LLGUIDANCE OFF CACHE BOOL "" FORCE)

add_subdirectory("${ARES_LLAMA_SRC_DIR}" "${CMAKE_CURRENT_BINARY_DIR}/llama_build" EXCLUDE_FROM_ALL)

add_library(ares_llama SHARED ares_llama_jni.cpp)

target_include_directories(ares_llama PRIVATE
    "${ARES_LLAMA_SRC_DIR}/include"
    "${ARES_LLAMA_SRC_DIR}/common"
    "${ARES_LLAMA_SRC_DIR}/ggml/include"
)

target_link_libraries(ares_llama PRIVATE
    llama
    llama-common
    android
    log
)

# Enforce 16 KB ELF LOAD alignment for Android 15+ compatibility.
target_link_options(ares_llama PRIVATE
    "-Wl,-z,max-page-size=16384"
    "-Wl,-z,common-page-size=16384"
    "-Wl,--gc-sections"
)
