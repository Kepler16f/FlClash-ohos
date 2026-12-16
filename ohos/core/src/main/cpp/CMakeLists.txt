# the minimum version of CMake.
cmake_minimum_required(VERSION 3.5.0)
project(core)

set(NATIVERENDER_ROOT_PATH ${CMAKE_CURRENT_SOURCE_DIR})

if(DEFINED PACKAGE_FIND_FILE)
    include(${PACKAGE_FIND_FILE})
endif()

include_directories(${NATIVERENDER_ROOT_PATH}
                    ${NATIVERENDER_ROOT_PATH}/include)

link_directories(${CMAKE_SOURCE_DIR}/../../../libs/${OHOS_ARCH})

add_library(${CMAKE_PROJECT_NAME} SHARED core.cpp)
target_link_libraries(${CMAKE_PROJECT_NAME} PUBLIC libace_napi.z.so concord)
