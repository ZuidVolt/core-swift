idf_component_register(
    SRCS "core_esp_shim.c" "core_esp_net_shim.c"
    INCLUDE_DIRS "."
    REQUIRES driver esp_timer esp_hw_support esp_wifi esp_netif esp_event nvs_flash lwip
)

if(NOT DEFINED SWIFTC)
    set(SWIFTC "/Users/cooper/Library/Developer/Toolchains/swift-latest.xctoolchain/usr/bin/swiftc")
endif()

option(CORE_ESP_ENABLE_NET "Enable Core Net + EspWiFi + lwIP" OFF)

get_filename_component(CORE_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../../.." ABSOLUTE)
set(CORECXX_A "${CORE_ROOT}/Scripts/.cache/embedded-check/cxx/esp32c6/libCoreCxx.a")
set(MAIN_O "${CMAKE_CURRENT_BINARY_DIR}/Main.o")

if(CORE_ESP_ENABLE_NET)
    set(SWIFT_NET_DIR "${CMAKE_CURRENT_BINARY_DIR}/swift_net")
    file(MAKE_DIRECTORY "${SWIFT_NET_DIR}")
    set(CORE_O "${SWIFT_NET_DIR}/Core.o")
    set(CORE_MOD "${SWIFT_NET_DIR}/Core.swiftmodule")
    set(COREESP_O "${SWIFT_NET_DIR}/CoreESP.o")
    set(COREESP_MOD "${SWIFT_NET_DIR}/CoreESP.swiftmodule")
    set(SWIFT_MOD_DIR "${SWIFT_NET_DIR}")
    set(EXTRA_SWIFT_FLAGS -D Net)

    file(GLOB_RECURSE CORE_SRCS "${CORE_ROOT}/Sources/Core/*.swift")
    file(GLOB_RECURSE COREESP_SRCS "${CORE_ROOT}/Sources/CoreESP/*.swift")

    add_custom_command(
        OUTPUT "${CORE_O}" "${CORE_MOD}"
        COMMAND ${SWIFTC}
            -enable-experimental-feature Embedded
            -enable-experimental-feature Lifetimes
            -enable-experimental-feature NonescapableTypes
            -target riscv32-none-none-eabi
            -Xcc -march=rv32imac -Xcc -mabi=ilp32
            -wmo -Osize -D Embedded -D CORE_FREESTANDING -D Net
            -parse-as-library
            -module-name Core -package-name Core
            -Xcc -DCORE_FREESTANDING=1
            -Xcc -fmodule-map-file=${CORE_ROOT}/Scripts/.cache/embedded-check/CoreCxx.embedded.modulemap
            -I${CORE_ROOT}/Sources/CoreCxx/include
            -emit-module -emit-module-path "${CORE_MOD}"
            -o "${CORE_O}" -c ${CORE_SRCS}
        DEPENDS ${CORE_SRCS}
        COMMENT "Compiling Core [esp32c6 + Net]"
    )

    add_custom_command(
        OUTPUT "${COREESP_O}" "${COREESP_MOD}"
        COMMAND ${SWIFTC}
            -enable-experimental-feature Embedded
            -enable-experimental-feature Lifetimes
            -enable-experimental-feature NonescapableTypes
            -enable-experimental-feature Extern
            -target riscv32-none-none-eabi
            -Xcc -march=rv32imac -Xcc -mabi=ilp32
            -wmo -Osize -D Embedded -D CORE_FREESTANDING -D Net
            -parse-as-library
            -module-name CoreESP -package-name Core
            -Xcc -DCORE_FREESTANDING=1
            -Xcc -fmodule-map-file=${CORE_ROOT}/Scripts/.cache/embedded-check/CoreCxx.embedded.modulemap
            -I${SWIFT_NET_DIR}
            -I${CORE_ROOT}/Sources/CoreCxx/include
            -emit-module -emit-module-path "${COREESP_MOD}"
            -o "${COREESP_O}" -c ${COREESP_SRCS}
        DEPENDS ${COREESP_SRCS} "${CORE_MOD}"
        COMMENT "Compiling CoreESP [esp32c6 + Net]"
    )
else()
    set(CORE_O "${CORE_ROOT}/Scripts/.cache/embedded-check/swift/esp32c6/Core.o")
    set(COREESP_O "${CORE_ROOT}/Scripts/.cache/embedded-check/swift/esp32c6/CoreESP.o")
    set(SWIFT_MOD_DIR "${CORE_ROOT}/Scripts/.cache/embedded-check/swift/esp32c6")
    set(EXTRA_SWIFT_FLAGS "")
endif()

add_custom_command(
    OUTPUT "${MAIN_O}"
    COMMAND ${SWIFTC}
        -enable-experimental-feature Embedded
        -enable-experimental-feature Lifetimes
        -enable-experimental-feature NonescapableTypes
        -enable-experimental-feature Extern
        -target riscv32-none-none-eabi
        -Xcc -march=rv32imac -Xcc -mabi=ilp32
        -wmo -Osize -D Embedded -D CORE_FREESTANDING ${EXTRA_SWIFT_FLAGS}
        -parse-as-library
        -cxx-interoperability-mode=default
        -Xcc -std=c++20 -Xcc -ffreestanding -Xcc -DCORE_FREESTANDING=1
        -Xcc -fno-exceptions -Xcc -fno-rtti -Xcc -nostdinc++
        -module-name FirmwareApp -package-name FirmwareApp
        -Xcc -fmodule-map-file=${CORE_ROOT}/Scripts/.cache/embedded-check/CoreCxx.embedded.modulemap
        -I${CORE_ROOT}/Sources/CoreCxx/include
        -I${SWIFT_MOD_DIR}
        -o "${MAIN_O}" -c "${CMAKE_CURRENT_SOURCE_DIR}/Main.swift"
    DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/Main.swift" "${CORE_O}" "${COREESP_O}"
    COMMENT "Compiling Firmware/esp32c6/main/Main.swift for esp32c6"
)
add_custom_target(core_esp_swift_main DEPENDS "${MAIN_O}")
add_dependencies(${COMPONENT_LIB} core_esp_swift_main)
target_link_libraries(${COMPONENT_LIB} INTERFACE "${MAIN_O}" "${COREESP_O}" "${CORE_O}" "${CORECXX_A}")
