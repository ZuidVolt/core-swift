# Patch ESP-IDF's generated sections.ld for Embedded Swift on RISC-V (ESP32-C6):
# 1. Merge .got and .got.plt directly into .flash.rodata (before _rodata_end)
#    so they stay in DROM without creating a 3rd flash-mapped segment
#    (ESP-IDF bootloader asserts rom_index < 2).
# 2. Discard .swift_modhash so GNU ld does not insert a gap between .flash.rodata
#    and .flash.init_array.

if(NOT EXISTS "${SECTIONS_LD}")
    return()
endif()

file(READ "${SECTIONS_LD}" _content)
string(FIND "${_content}" "/* core_swift_esp32c6_fix */" _already)
if(NOT _already EQUAL -1)
    return()
endif()

set(_rodata_needle "_rodata_end = ABSOLUTE(.);")
string(FIND "${_content}" "${_rodata_needle}" _pos)
if(NOT _pos EQUAL -1)
    set(_got_insert "/* core_swift_esp32c6_fix */\n    *(.got)\n    *(.got.*)\n    *(.got.plt)\n    *(.got.plt.*)\n    *(.igot)\n    *(.igot.*)\n    *(.igot.plt)\n    *(.igot.plt.*)\n    ${_rodata_needle}")
    string(REPLACE "${_rodata_needle}" "${_got_insert}" _patched "${_content}")
    string(REPLACE "*(.rela.*)" "*(.rela.*)\n    *(.swift_modhash)" _patched "${_patched}")
    file(WRITE "${SECTIONS_LD}" "${_patched}")
    message(STATUS "Patched ${SECTIONS_LD} for Embedded Swift (.flash.rodata .got + discard .swift_modhash)")
endif()
