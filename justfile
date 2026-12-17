export CLICOLOR_FORCE := "1"

SOURCE := "Sources/"
BUILD_DIR := ".build"
EXE_NAME := "CoreBenchmarks"

SWIFT := "./Scripts/SwiftFilter swift"
SWIFTTESTS := "./Scripts/SwiftFilter --compact-tests swift test"

run *args:
    {{ SWIFT }} run -c release -Xswiftc -g {{ EXE_NAME }} {{ args }}

build *args:
    {{ SWIFT }} build {{ args }}

format:
    swift-format -r -p {{ SOURCE }} --in-place --configuration .swift-format.json
    clang-format -i Sources/CoreCxx/*.cpp Sources/CoreCxx/priv/*.hpp Sources/CoreCxx/include/*.h

clang-format-check:
    clang-format --dry-run --Werror Sources/CoreCxx/*.cpp Sources/CoreCxx/priv/*.hpp Sources/CoreCxx/include/*.h

clang-tidy:
    clang-tidy Sources/CoreCxx/*.cpp \
        --header-filter='Sources/CoreCxx/.*' \
        -- \
        -std=c++20 \
        -ffreestanding \
        -fno-exceptions \
        -fno-rtti \
        -nostdinc++ \
        -ISources/CoreCxx/include \
        -ISources/CoreCxx/priv \
        -DCORE_FREESTANDING=1 \
        -Wnullability \
        -Wnullability-completeness \
        -Wnullable-to-nonnull-conversion

lint: clang-format-check
    swift-format lint -r -p {{ SOURCE }}
    swiftlint --config .swiftlint.yml {{ SOURCE }} --fix --autocorrect


build-debug *args:
    {{ SWIFT }} build {{args}}

build-release *args:
    {{ SWIFT }} build -c release {{args}}

build-profile *args:
    {{ SWIFT }} build -c release -Xswiftc -g {{args}}

debug: build-debug
    {{ BUILD_DIR }}/debug/{{ EXE_NAME }}

release: build-release
    {{ BUILD_DIR }}/release/{{ EXE_NAME }}

profile: build-profile
    xcrun xctrace record --launch -- {{ BUILD_DIR }}/release/{{ EXE_NAME }}

check-cxx-embedded *args:
    #!/usr/bin/env bash
    set -euo pipefail
    SCRIPT="Scripts/EmbeddedCheck.swift"
    BIN="Scripts/EmbeddedCheck"
    if [ ! -f "$BIN" ] || [ "$SCRIPT" -nt "$BIN" ]; then
        echo "⚙ Compiling EmbeddedCheck..."
        swiftc -Ounchecked "$SCRIPT" -o "$BIN"
    fi
    "$BIN" {{ args }}

check-embedded-fast *args:
    just check-cxx-embedded --skip-alpine {{ args }}

alloc-audit *args:
    #!/usr/bin/env bash
    set -euo pipefail
    SCRIPT="Scripts/AllocAudit.swift"
    BIN="Scripts/AllocAudit"
    if [ ! -f "$BIN" ] || [ "$SCRIPT" -nt "$BIN" ]; then
        echo "⚙ Compiling AllocAudit..."
        swiftc -Ounchecked "$SCRIPT" -o "$BIN"
    fi
    "$BIN" {{ args }}

# Downstream dependents CI gate: inventory + parallel rebuild of every
# project that depends on core-swift (see Scripts/Downstream.swift).
downstream *args:
    #!/usr/bin/env bash
    set -euo pipefail
    SCRIPT="Scripts/Downstream.swift"
    BIN="Scripts/Downstream"
    if [ ! -f "$BIN" ] || [ "$SCRIPT" -nt "$BIN" ]; then
        echo "⚙ Compiling Downstream..."
        swiftc -Ounchecked -parse-as-library "$SCRIPT" -o "$BIN"
    fi
    "$BIN" {{ args }}

test *args:
    {{ SWIFTTESTS }} {{ args }}

test-release *args:
    {{ SWIFTTESTS }} -c release -Xswiftc -g {{ args }}

test-asan *args:
    {{ SWIFTTESTS }} -c release --sanitize=address -Xswiftc -g {{ args }}

test-tsan *args:
    {{ SWIFTTESTS }} -c release --sanitize=thread -Xswiftc -g {{ args }}

test-ub *args:
    {{ SWIFTTESTS }} -c release --sanitize=undefined -Xswiftc -g -Xswiftc -sanitize=undefined {{ args }}

proofs *args:
    {{ SWIFT }} run --package-path Proofs Proofs -- {{ args }}

test-all: test proofs

check: build-debug format lint clang-tidy check-cxx-embedded

clean:
    swift package clean
    swift package clean --package-path Proofs

reset:
    rm -rf .build Package.resolved Proofs/.build Proofs/Package.resolved
    swift package resolve
