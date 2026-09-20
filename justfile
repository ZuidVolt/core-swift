SOURCE := "Sources/"
BUILD_DIR := ".build/arm64-apple-macosx"
EXE_NAME := "CoreBenchmarks"

REMOVE_SWIFT_FRONTEND_LOGS := "2>&1 | grep -v 'Failed frontend command:' | grep -v 'builtin-Swift' | grep -v 'Applications/Xcode'"

run *args:
    swift run -c release -Xswiftc -g {{ EXE_NAME }} {{ args }} {{ REMOVE_SWIFT_FRONTEND_LOGS }}

build *args:
    swift build {{ args }} {{ REMOVE_SWIFT_FRONTEND_LOGS }}

format:
    swift-format -r -p {{ SOURCE }} --in-place --configuration .swift-format.json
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
        -DCORE_FREESTANDING=1 \
        -Wnullability \
        -Wnullability-completeness \
        -Wnullable-to-nonnull-conversion

lint: clang-format-check
    swift-format lint -r -p {{ SOURCE }}
    swiftlint --config .swiftlint.yml {{ SOURCE }} --fix --autocorrect


build-debug:
    swift build {{ REMOVE_SWIFT_FRONTEND_LOGS }}

build-release:
    swift build -c release {{ REMOVE_SWIFT_FRONTEND_LOGS }}

build-profile:
    swift build -c release -Xswiftc -g {{ REMOVE_SWIFT_FRONTEND_LOGS }}

debug: build-debug
    {{ BUILD_DIR }}/debug/{{ EXE_NAME }}

release: build-release
    {{ BUILD_DIR }}/release/{{ EXE_NAME }}

profile: build-profile
    xcrun xctrace record --launch -- {{ BUILD_DIR }}/release/{{ EXE_NAME }}

check-cxx-embedded:
    #!/usr/bin/env bash
    set -euo pipefail
    SCRIPT="Scripts/EmbeddedCheck.swift"
    BIN="Scripts/EmbeddedCheck"
    if [ ! -f "$BIN" ] || [ "$SCRIPT" -nt "$BIN" ]; then
        echo "⚙ Compiling EmbeddedCheck..."
        swiftc -Ounchecked "$SCRIPT" -o "$BIN"
    fi
    "$BIN"

test *args:
    swift test {{ args }} {{ REMOVE_SWIFT_FRONTEND_LOGS }}

test-release *args:
    swift test -c release -Xswiftc -g {{ args }} {{ REMOVE_SWIFT_FRONTEND_LOGS }}

test-asan *args:
    swift test -c release --sanitize=address -Xswiftc -g {{ args }} {{ REMOVE_SWIFT_FRONTEND_LOGS }}

test-tsan *args:
    swift test -c release --sanitize=thread -Xswiftc -g  {{ args }} {{ REMOVE_SWIFT_FRONTEND_LOGS }}

test-ub *args:
    swift test -c release --sanitize=undefined -Xswiftc -g -Xswiftc -sanitize=undefined {{ args }} {{ REMOVE_SWIFT_FRONTEND_LOGS }}

proofs *args:
    swift run --package-path Proofs Proofs -- {{ args }}

test-all: test proofs

check: build-debug format lint clang-tidy check-cxx-embedded

clean:
    swift package clean
    swift package clean --package-path Proofs

reset:
    rm -rf .build Package.resolved Proofs/.build Proofs/Package.resolved
    swift package resolve
