# Patch ESP-IDF's generated sections.ld for Embedded Swift on RISC-V (ESP32-C6):
# 1. Place .got and .got.plt in drom_seg (read-only flash, never overwritten by
#    heap_init; placing them in sram_seg after _heap_start corrupts __stack_chk_guard).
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

set(_needle "\n  /DISCARD/ :")
string(FIND "${_content}" "${_needle}" _pos)
if(_pos EQUAL -1)
    set(_needle "\n/DISCARD/ :")
    string(FIND "${_content}" "${_needle}" _pos)
endif()

if(NOT _pos EQUAL -1)
    set(_insertion "\n  /* core_swift_esp32c6_fix */\n  .got :\n  {\n    *(.got)\n    *(.got.*)\n    *(.igot)\n    *(.igot.*)\n  } > drom_seg\n\n  .got.plt :\n  {\n    *(.got.plt)\n    *(.got.plt.*)\n    *(.igot.plt)\n    *(.igot.plt.*)\n  } > drom_seg\n")
    string(REPLACE "${_needle}" "${_insertion}${_needle}" _patched "${_content}")
    string(REPLACE "*(.rela.*)" "*(.rela.*)\n    *(.swift_modhash)" _patched "${_patched}")
    file(WRITE "${SECTIONS_LD}" "${_patched}")
    message(STATUS "Patched ${SECTIONS_LD} for Embedded Swift (drom_seg .got + discard .swift_modhash)")
endif()
