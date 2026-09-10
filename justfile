SOURCE := "Sources/"
BUILD_DIR := ".build/arm64-apple-macosx"
EXE_NAME := ""

format:
    swift-format -r -p {{ SOURCE }} --in-place
    clang-format -i Sources/CoreCxx/*.cpp Sources/CoreCxx/include/*.hpp

clang-format-check:
    clang-format --dry-run --Werror Sources/CoreCxx/*.cpp Sources/CoreCxx/include/*.hpp

clang-tidy:
    clang-tidy Sources/CoreCxx/*.cpp \
        --header-filter='Sources/CoreCxx/.*' \
        -- \
        -std=c++2b \
        -ffreestanding \
        -fno-exceptions \
        -fno-rtti \
        -nostdinc++ \
        -ISources/CoreCxx/include \
        -DCORE_FREESTANDING=1

lint: clang-format-check
    swift-format lint -r -p {{ SOURCE }}
    swiftlint --config .swiftlint.yml {{ SOURCE }} --fix --autocorrect


build-debug:
    swift build

build-release:
    swift build -c release

build-profile:
    swift build -c release -Xswiftc -g

run:
    swift run

debug: build-debug
    {{ BUILD_DIR }}/debug/{{ EXE_NAME }}

release: build-release
    {{ BUILD_DIR }}/release/{{ EXE_NAME }}

profile: build-profile
    xcrun xctrace record --launch -- {{ BUILD_DIR }}/release/{{ EXE_NAME }}

check-cxx-embedded:
    clang++ -std=c++2b \
        --target=armv7em-none-none-eabi \
        -mcpu=cortex-m4 \
        -mthumb \
        -ffreestanding \
        -fno-exceptions \
        -fno-rtti \
        -nostdinc++ \
        -ISources/CoreCxx/include \
        -c Sources/CoreCxx/core_arena.cpp \
        -o .build/core_arena_m4.o
    clang++ -std=c++2b \
        --target=armv7em-none-none-eabi \
        -mcpu=cortex-m4 \
        -mthumb \
        -ffreestanding \
        -fno-exceptions \
        -fno-rtti \
        -nostdinc++ \
        -ISources/CoreCxx/include \
        -c Sources/CoreCxx/core_platform.cpp \
        -o .build/core_platform_m4.o
    clang++ -std=c++2b \
        --target=armv7em-none-none-eabi \
        -mcpu=cortex-m4 \
        -mthumb \
        -ffreestanding \
        -fno-exceptions \
        -fno-rtti \
        -nostdinc++ \
        -ISources/CoreCxx/include \
        -c Sources/CoreCxx/core_string_simd.cpp \
        -o .build/core_string_simd_m4.o
    @echo "Verifying object symbols (must contain zero standard library / exception references):"
    llvm-nm --undefined-only .build/core_arena_m4.o .build/core_platform_m4.o .build/core_string_simd_m4.o

test:
    swift test --filter CoreTests 2>&1 | grep -v 'Failed frontend command:' | grep -v 'builtin-Swift' | grep -v 'Applications/Xcode'

prove:
    swift test --filter Proofs 2>&1 | grep -v 'Failed frontend command:' | grep -v 'builtin-Swift' | grep -v 'Applications/Xcode'

test-all:
    swift test 2>&1 | grep -v 'Failed frontend command:' | grep -v 'builtin-Swift' | grep -v 'Applications/Xcode'

coverage:
    swift test --enable-code-coverage 2>&1 | grep -v 'Failed frontend command:' | grep -v 'builtin-Swift' | grep -v 'Applications/Xcode'

check: build-debug format lint clang-tidy check-cxx-embedded test prove

clean:
    swift package clean

reset:
    rm -rf .build Package.resolved
    swift package reset
    swift package resolve
