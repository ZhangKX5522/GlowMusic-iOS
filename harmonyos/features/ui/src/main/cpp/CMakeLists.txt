cmake_minimum_required(VERSION 3.16)
project(lumia_stage LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

add_library(lumia_stage SHARED
    lumia_stage_renderer.cpp
    lumia_stage_napi.cpp
)

target_include_directories(lumia_stage PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}
)

target_compile_options(lumia_stage PRIVATE
    -Wall
    -Wextra
    -Wno-unused-parameter
    -O2
)

target_link_libraries(lumia_stage PUBLIC
    libace_napi.z.so
    libace_ndk.z.so
    libEGL.so
    libGLESv3.so
    libnative_display_soloist.so
    libhilog_ndk.z.so
)
