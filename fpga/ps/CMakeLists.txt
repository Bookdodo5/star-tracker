cmake_minimum_required(VERSION 3.16)
project(StarTrackerPS LANGUAGES C CXX)

# Cross build for the board:
#   cmake -S fpga/ps -B fpga/ps/build -DCMAKE_TOOLCHAIN_FILE=arm-linux-gnueabihf.cmake
if(NOT CMAKE_BUILD_TYPE)
    set(CMAKE_BUILD_TYPE Release)
endif()
set(CMAKE_C_STANDARD 99)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(ID ${CMAKE_CURRENT_SOURCE_DIR}/../../identifier)

add_executable(star_tracker_ps
    main.cpp
    star_tracker.cpp
    dev_mem_io.cpp
    board_check.cpp
    bringup.cpp
    sky.cpp
    ${ID}/src/attitude.c
    ${ID}/src/catalog_db.c
    ${ID}/src/identify_tetra.c
    ${ID}/src/star_math.c
    ${ID}/src/verify.c
    ${ID}/generated/catalog_db_generated.c
    ${ID}/generated/tetra_db_generated.c
)
target_include_directories(star_tracker_ps PRIVATE ${ID}/include)
target_compile_options(star_tracker_ps PRIVATE -Wall -Wextra)
target_link_libraries(star_tracker_ps PRIVATE m)
if(CMAKE_CROSSCOMPILING)
    # static: runs on any root file system, whatever libstdc++ it ships
    target_link_options(star_tracker_ps PRIVATE -static)
endif()
