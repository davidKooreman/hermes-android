cmake_minimum_required(VERSION 3.28)
project(ares_llama_apple LANGUAGES C CXX OBJC)

# Builds the AresLlama C-ABI shim (ares_llama_c.cpp) statically linked against the
# pinned llama.cpp (llama + llama-common + ggml{,-base,-cpu,-metal,-blas}) into ONE
# dynamic Mach-O:
#   ARES_LLAMA_OUTPUT=framework -> AresLlama (install name @rpath/AresLlama.framework/AresLlama)
#   ARES_LLAMA_OUTPUT=dylib     -> libares_llama.dylib (install name @rpath/libares_llama.dylib)
# Only the ares_llama_* C ABI is exported (exported_symbols.txt); everything else is
# dead-stripped. Driven by tools/local_runtime/ios/build_llama_xcframework.sh.

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

if(NOT DEFINED ARES_LLAMA_SRC_DIR OR NOT EXISTS "${ARES_LLAMA_SRC_DIR}/CMakeLists.txt")
    message(FATAL_ERROR "ARES_LLAMA_SRC_DIR must point to the verified pinned llama.cpp source tree")
endif()
set(ARES_LLAMA_OUTPUT "framework" CACHE STRING "framework | dylib")
set(ARES_LLAMA_COMMIT "unknown" CACHE STRING "Pinned llama.cpp commit (reported by ares_llama_build_info)")
option(ARES_LLAMA_METAL "Enable the ggml Metal backend" ON)

# Mirrors upstream build-xcframework.sh (static libs, Metal + embedded library, BLAS via
# Accelerate, no OpenMP, no native CPU tuning) plus Ares' Android pins (common ON, no
# tools/server/tests/examples, no OpenSSL/curl/subprocess/llguidance, no mtmd).
set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
set(GGML_BACKEND_DL OFF CACHE BOOL "" FORCE)
set(GGML_OPENMP OFF CACHE BOOL "" FORCE)
set(GGML_NATIVE OFF CACHE BOOL "" FORCE)
set(GGML_METAL ${ARES_LLAMA_METAL} CACHE BOOL "" FORCE)
set(GGML_METAL_EMBED_LIBRARY ON CACHE BOOL "" FORCE)
set(GGML_ACCELERATE ON CACHE BOOL "" FORCE)
set(GGML_BLAS ON CACHE BOOL "" FORCE)
set(GGML_BLAS_VENDOR "Apple" CACHE STRING "" FORCE)
set(GGML_VULKAN OFF CACHE BOOL "" FORCE)
set(GGML_CUDA OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_COMMON ON CACHE BOOL "" FORCE)
set(LLAMA_BUILD_TESTS OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_TOOLS OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_SERVER OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_APP OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_MTMD OFF CACHE BOOL "" FORCE)
set(LLAMA_OPENSSL OFF CACHE BOOL "" FORCE)
set(LLAMA_SUBPROCESS OFF CACHE BOOL "" FORCE)
set(LLAMA_LLGUIDANCE OFF CACHE BOOL "" FORCE)

add_subdirectory("${ARES_LLAMA_SRC_DIR}" "${CMAKE_CURRENT_BINARY_DIR}/llama_build" EXCLUDE_FROM_ALL)

add_library(ares_llama SHARED ares_llama_c.cpp ares_llama.h)

target_include_directories(ares_llama PRIVATE
    "${CMAKE_CURRENT_SOURCE_DIR}"
    "${ARES_LLAMA_SRC_DIR}/include"
    "${ARES_LLAMA_SRC_DIR}/common"
    "${ARES_LLAMA_SRC_DIR}/ggml/include"
)

target_compile_definitions(ares_llama PRIVATE
    ARES_LLAMA_COMMIT="${ARES_LLAMA_COMMIT}"
    ARES_LLAMA_METAL=$<BOOL:${ARES_LLAMA_METAL}>
)
set_target_properties(ares_llama PROPERTIES
    CXX_VISIBILITY_PRESET hidden
    VISIBILITY_INLINES_HIDDEN ON
)

target_link_libraries(ares_llama PRIVATE llama llama-common)
target_link_libraries(ares_llama PRIVATE
    "-framework Foundation"
    "-framework Accelerate"
)
if(ARES_LLAMA_METAL)
    target_link_libraries(ares_llama PRIVATE "-framework Metal" "-framework MetalKit")
endif()

set(_ares_exports "${CMAKE_CURRENT_SOURCE_DIR}/exported_symbols.txt")
target_link_options(ares_llama PRIVATE
    "LINKER:-exported_symbols_list,${_ares_exports}"
    "LINKER:-dead_strip"
    "LINKER:-headerpad_max_install_names"
)
set_property(TARGET ares_llama APPEND PROPERTY LINK_DEPENDS "${_ares_exports}")

if(ARES_LLAMA_OUTPUT STREQUAL "framework")
    # Plain Mach-O named AresLlama; the build script assembles AresLlama.framework.
    set_target_properties(ares_llama PROPERTIES
        OUTPUT_NAME AresLlama
        PREFIX ""
        SUFFIX ""
        INSTALL_NAME_DIR "@rpath/AresLlama.framework"
        BUILD_WITH_INSTALL_NAME_DIR ON
    )
elseif(ARES_LLAMA_OUTPUT STREQUAL "dylib")
    set_target_properties(ares_llama PROPERTIES
        OUTPUT_NAME ares_llama
        INSTALL_NAME_DIR "@rpath"
        BUILD_WITH_INSTALL_NAME_DIR ON
    )
else()
    message(FATAL_ERROR "ARES_LLAMA_OUTPUT must be 'framework' or 'dylib'")
endif()
