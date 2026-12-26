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

alloc-audit-sil *args:
    just alloc-audit --sil {{ args }}

alloc-self-test:
    just alloc-audit --self-test

alloc-baseline:
    just alloc-audit --sil --update-baseline

alloc-diff:
    just alloc-audit --sil --diff

alloc-policy *args:
    just alloc-audit --sil --policy Scripts/alloc-policy.json {{ args }}

# Trait matrix: each named config gets its own JSON report. Coverage lines
# (files that emitted code) go to stderr with the rest of the notes. A config
# that fails to compile is reported but does not abort the others: the matrix
# exists to expose exactly those combinations. The host leg is SIL-only and is
# diffed against its own baseline (Scripts/alloc-baseline-host.json): host
# sites are a different population from the embedded ones, so sharing one
# baseline would report every host group as new.
alloc-matrix:
    #!/usr/bin/env bash
    set -uo pipefail
    mkdir -p .build/alloc-reports
    status=0
    for config in minimal default; do
        if just alloc-audit --sil --config "$config" --policy Scripts/alloc-policy.json --json > ".build/alloc-reports/$config.json"; then
            echo "$config: ok"
        else
            echo "$config: FAILED (see .build/alloc-reports/$config.json)" >&2
            status=1
        fi
    done
    if just alloc-audit --target host --config default --sil --policy Scripts/alloc-policy.json --diff --baseline Scripts/alloc-baseline-host.json --json > ".build/alloc-reports/host.json"; then
        echo "host: ok"
    else
        echo "host: FAILED (see .build/alloc-reports/host.json)" >&2
        status=1
    fi
    echo "reports: .build/alloc-reports/{minimal,default,host}.json"
    exit $status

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

check: build-debug format lint clang-tidy check-cxx-embedded alloc-audit

clean:
    swift package clean
    swift package clean --package-path Proofs

reset:
    rm -rf .build Package.resolved Proofs/.build Proofs/Package.resolved
    swift package resolve

# Dogfood: generate an LSP-only manifest into lsp-check/ (symlinked sources)
# and verify SwiftPM accepts it. Never touches the real Package.swift, which
# stays handcrafted and authoritative for CoreSwift itself.
lsp-check:
    mkdir -p lsp-check
    ln -sfn ../Sources lsp-check/Sources
    ln -sfn ../Tests lsp-check/Tests
    ln -sfn ../Benchmarks lsp-check/Benchmarks
    zig build gen-package
    swift package describe --package-path lsp-check > /dev/null
    @echo "lsp-check: generated manifest OK"

# Cross-compile static aarch64-swift-linux-musl (Pi Zero 2 W) and smoke-test
# natively inside Alpine 3.25 via Apple's `container` runtime.
check-musl-arm64:
    #!/usr/bin/env bash
    set -euo pipefail
    swift build --swift-sdk aarch64-swift-linux-musl
    BIN_DIR="$(swift build --swift-sdk aarch64-swift-linux-musl --show-bin-path)"
    container run --rm -v "${BIN_DIR}:/bin-out:ro" alpine:3.25 /bin-out/CoreBenchmarks > /dev/null
    echo "check-musl-arm64: static aarch64-musl build + Alpine 3.25 native run OK"
