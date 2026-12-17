cmake_minimum_required(VERSION 3.16)
list(APPEND EXTRA_COMPONENT_DIRS "${CMAKE_CURRENT_LIST_DIR}/../../Sources/CoreESPShims")
include($ENV{IDF_PATH}/tools/cmake/project.cmake)
project(core_esp_firmware)
