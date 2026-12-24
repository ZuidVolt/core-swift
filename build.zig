const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Package trait flags mirroring SwiftPM's default-traits + --disable-default-traits:
    // - By default (`zig build`), all default traits are enabled.
    // - Pass `-Ddisable_default_traits=true` for bare-metal/embedded, then opt in
    //   selectively (e.g., `-Ddisable_default_traits=true -Dnet=true`).
    const disable_default_traits = b.option(
        bool,
        "disable_default_traits",
        "Disable all default Core package traits (for embedded targets)",
    ) orelse false;
    const default_on = !disable_default_traits;

    const trait_net = b.option(bool, "net", "Enable Core Net trait") orelse default_on;
    const trait_fs = b.option(bool, "fs", "Enable Core FS trait") orelse default_on;
    const trait_process = b.option(bool, "process", "Enable Core Process trait") orelse default_on;
    const trait_async = b.option(bool, "async", "Enable Core Async trait") orelse default_on;
    const trait_terminal = b.option(bool, "terminal", "Enable Core Terminal trait") orelse default_on;
    const trait_virtual_io = b.option(bool, "virtual_io", "Enable Core VirtualIO trait") orelse default_on;

    // Expose resolved traits as a Zig options module for downstream build.zig consumers
    const trait_options = b.addOptions();
    trait_options.addOption(bool, "net", trait_net);
    trait_options.addOption(bool, "fs", trait_fs);
    trait_options.addOption(bool, "process", trait_process);
    trait_options.addOption(bool, "async", trait_async);
    trait_options.addOption(bool, "terminal", trait_terminal);
    trait_options.addOption(bool, "virtual_io", trait_virtual_io);
    _ = b.addModule("core_traits", .{
        .root_source_file = trait_options.getOutput(),
    });

    const cxx_mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
    });
    cxx_mod.addIncludePath(b.path("Sources/CoreCxx/include"));
    cxx_mod.addIncludePath(b.path("Sources/CoreCxx/priv"));
    cxx_mod.addCSourceFiles(.{
        .root = b.path("Sources/CoreCxx"),
        .files = &.{
            "core_arena.cpp",
            "core_bytes.cpp",
            "core_hash.cpp",
            "core_json.cpp",
            "core_platform.cpp",
            "core_pool.cpp",
            "core_string_simd.cpp",
            "core_table.cpp",
        },
        .flags = &.{
            "-std=c++20",
            "-ffreestanding",
            "-fno-exceptions",
            "-fno-rtti",
            "-nostdinc++",
            "-fno-builtin",
            "-ffunction-sections",
            "-fdata-sections",
            "-DCORE_FREESTANDING=1",
            "-Wall",
            "-Wextra",
        },
    });

    const core_cxx = b.addLibrary(.{
        .linkage = .static,
        .name = "CoreCxx",
        .root_module = cxx_mod,
    });
    core_cxx.installHeadersDirectory(b.path("Sources/CoreCxx/include"), "", .{});
    b.installArtifact(core_cxx);

    // EXPERIMENT (build-zig-extension branch): LSP-only manifest generation.
    // `zig build gen-package` renders Package.swift from the comptime module
    // graph below via addLspManifest. The real build never consumes this file;
    // it exists so sourcekit-lsp has an SPM manifest to index against.
    const gen_step = b.step("gen-package", "Generate LSP-only Package.swift from the Zig module graph (experimental)");
    gen_step.dependOn(&addLspManifest(b, coreManifestOptions()).step);
}

// ── LSP manifest generation (experimental prototype) ─────────────────────────────────
//
// Port of py2c/build.swift's generateLSPConfig to Zig comptime data:
// a typed module graph in, a Package.swift out. Downstream packages import
// this file via @import("core_swift") and call addLspManifest with their own
// ManifestOptions; the rendered file is gitignored and never built by Zig.

pub const SwiftSetting = union(enum) {
    swift_language_mode_v6,
    default_isolation_nil,
    upcoming_feature: []const u8,
    experimental_feature: []const u8,
    define: struct { name: []const u8, to: ?[]const u8 = null },
    unsafe_flags: []const []const u8,
    treat_all_warnings_error,
    treat_warning_error: []const u8,

    pub fn render(s: SwiftSetting, buf: *std.ArrayList(u8), gpa: std.mem.Allocator) !void {
        switch (s) {
            .swift_language_mode_v6 => try buf.appendSlice(gpa, ".swiftLanguageMode(.v6)"),
            .default_isolation_nil => try buf.appendSlice(gpa, ".defaultIsolation(nil)"),
            .upcoming_feature => |n| try buf.print(gpa, ".enableUpcomingFeature(\"{s}\")", .{n}),
            .experimental_feature => |n| try buf.print(gpa, ".enableExperimentalFeature(\"{s}\")", .{n}),
            .define => |d| {
                if (d.to) |v| {
                    try buf.print(gpa, ".define(\"{s}\", to: \"{s}\")", .{ d.name, v });
                } else {
                    try buf.print(gpa, ".define(\"{s}\")", .{d.name});
                }
            },
            .unsafe_flags => |flags| {
                try buf.appendSlice(gpa, ".unsafeFlags([");
                for (flags, 0..) |f, i| {
                    if (i > 0) try buf.appendSlice(gpa, ", ");
                    try buf.print(gpa, "\"{s}\"", .{f});
                }
                try buf.appendSlice(gpa, "])");
            },
            .treat_all_warnings_error => try buf.appendSlice(gpa, ".treatAllWarnings(as: .error)"),
            .treat_warning_error => |n| try buf.print(gpa, ".treatWarning(\"{s}\", as: .error)", .{n}),
        }
    }
};

pub const CxxSetting = union(enum) {
    header_search_path: []const u8,
    define: struct { name: []const u8, to: []const u8 },
    unsafe_flags: []const []const u8,

    fn render(s: CxxSetting, buf: *std.ArrayList(u8), gpa: std.mem.Allocator) !void {
        switch (s) {
            .header_search_path => |p| try buf.print(gpa, ".headerSearchPath(\"{s}\")", .{p}),
            .define => |d| try buf.print(gpa, ".define(\"{s}\", to: \"{s}\")", .{ d.name, d.to }),
            .unsafe_flags => |flags| {
                try buf.appendSlice(gpa, ".unsafeFlags([");
                for (flags, 0..) |f, i| {
                    if (i > 0) try buf.appendSlice(gpa, ", ");
                    try buf.print(gpa, "\"{s}\"", .{f});
                }
                try buf.appendSlice(gpa, "])");
            },
        }
    }
};

pub const Dep = union(enum) {
    by_name: []const u8,
    product: struct { name: []const u8, package: []const u8 },
};

pub const SettingGroup = struct {
    name: []const u8, // emitted as `let <name>: [SwiftSetting] = [...]`
    base: ?[]const u8 = null, // parent group name: renders `<base> + [settings]`
    settings: []const SwiftSetting,
};

pub const ModuleKind = enum { library, executable, test_target };

pub const ModuleSpec = struct {
    name: []const u8,
    kind: ModuleKind = .library,
    path: ?[]const u8 = null, // null = SPM default Sources/<name>
    sources: []const []const u8 = &.{}, // explicit sources (nonstandard layouts)
    dependencies: []const Dep = &.{},
    swift_settings_group: ?[]const u8 = null, // SettingGroup.name to reference
    extra_settings: []const SwiftSetting = &.{}, // rendered as `<group> + [...]`
    cxx_settings: []const CxxSetting = &.{},
};

/// Shorthand for the ubiquitous dependency on Core's library product.
pub const core_product_dep = Dep{ .product = .{ .name = "Core", .package = "core-swift" } };

pub const TraitDef = struct {
    name: []const u8,
    description: []const u8,
    enabled_traits: []const []const u8 = &.{},
};

pub const PlatformSpec = struct {
    os: enum { macOS, iOS, tvOS, watchOS },
    version: []const u8, // e.g. "v27"
};

pub const ProductSpec = struct {
    name: []const u8,
    targets: []const []const u8,
    kind: enum { library, executable } = .library,
};

pub const ManifestOptions = struct {
    package_name: []const u8,
    tools_version: []const u8 = "6.4",
    platforms: []const PlatformSpec = &.{},
    products: []const ProductSpec = &.{},
    default_traits: []const []const u8 = &.{},
    traits: []const TraitDef = &.{},
    package_dependencies: []const struct { url: []const u8, requirement: []const u8 } = &.{},
    cxx_language_standard: ?[]const u8 = null, // e.g. ".cxx2b"
    setting_groups: []const SettingGroup = &.{},
    modules: []const ModuleSpec = &.{},
    output_path: []const u8 = "Package.swift",
};

/// Render `opts` to a Package.swift and enqueue it as an update-source-files
/// step on the CALLER's build. NOTE (prototype): no write-if-changed guard yet —
/// 0.17's UpdateSourceFiles rewrites unconditionally; the guard (configure-time
/// byte compare + b.dependOnFileContents) is a planned phase-2 addition.
pub fn addLspManifest(b: *std.Build, opts: ManifestOptions) *std.Build.Step.UpdateSourceFiles {
    const gpa = b.allocator;
    var buf: std.ArrayList(u8) = .empty;

    buf.print(gpa, "// DO NOT EDIT - Generated by `zig build gen-package` (build-zig-extension prototype).\n", .{}) catch @panic("OOM");
    buf.print(gpa, "// swift-tools-version: {s}\n", .{opts.tools_version}) catch @panic("OOM");
    buf.appendSlice(gpa, "import PackageDescription\n\n") catch @panic("OOM");

    for (opts.setting_groups) |group| {
        if (group.base) |base_name| {
            buf.print(gpa, "let {s} = {s} + [\n", .{ group.name, base_name }) catch @panic("OOM");
        } else {
            buf.print(gpa, "let {s}: [SwiftSetting] = [\n", .{group.name}) catch @panic("OOM");
        }
        for (group.settings) |setting| {
            buf.appendSlice(gpa, "    ") catch @panic("OOM");
            setting.render(&buf, gpa) catch @panic("OOM");
            buf.appendSlice(gpa, ",\n") catch @panic("OOM");
        }
        buf.appendSlice(gpa, "]\n\n") catch @panic("OOM");
    }

    buf.appendSlice(gpa, "let package = Package(\n") catch @panic("OOM");
    buf.print(gpa, "    name: \"{s}\",\n", .{opts.package_name}) catch @panic("OOM");

    if (opts.platforms.len > 0) {
        buf.appendSlice(gpa, "    platforms: [") catch @panic("OOM");
        for (opts.platforms, 0..) |p, i| {
            if (i > 0) buf.appendSlice(gpa, ", ") catch @panic("OOM");
            buf.print(gpa, ".{s}(.{s})", .{ @tagName(p.os), p.version }) catch @panic("OOM");
        }
        buf.appendSlice(gpa, "],\n") catch @panic("OOM");
    }

    if (opts.products.len > 0) {
        buf.appendSlice(gpa, "    products: [\n") catch @panic("OOM");
        for (opts.products) |prod| {
            const pf = switch (prod.kind) {
                .library => "library",
                .executable => "executable",
            };
            buf.print(gpa, "        .{s}(name: \"", .{pf}) catch @panic("OOM");
            buf.appendSlice(gpa, prod.name) catch @panic("OOM");
            buf.appendSlice(gpa, "\", targets: [") catch @panic("OOM");
            for (prod.targets, 0..) |t, i| {
                if (i > 0) buf.appendSlice(gpa, ", ") catch @panic("OOM");
                buf.print(gpa, "\"{s}\"", .{t}) catch @panic("OOM");
            }
            buf.appendSlice(gpa, "]),\n") catch @panic("OOM");
        }
        buf.appendSlice(gpa, "    ],\n") catch @panic("OOM");
    }

    if (opts.default_traits.len > 0 or opts.traits.len > 0) {
        buf.appendSlice(gpa, "    traits: [\n") catch @panic("OOM");
        if (opts.default_traits.len > 0) {
            buf.appendSlice(gpa, "        .default(enabledTraits: [") catch @panic("OOM");
            for (opts.default_traits, 0..) |t, i| {
                if (i > 0) buf.appendSlice(gpa, ", ") catch @panic("OOM");
                buf.print(gpa, "\"{s}\"", .{t}) catch @panic("OOM");
            }
            buf.appendSlice(gpa, "]),\n") catch @panic("OOM");
        }
        for (opts.traits) |trait| {
            buf.print(gpa, "        .trait(name: \"{s}\", description: \"{s}\"", .{ trait.name, trait.description }) catch @panic("OOM");
            if (trait.enabled_traits.len > 0) {
                buf.appendSlice(gpa, ", enabledTraits: [") catch @panic("OOM");
                for (trait.enabled_traits, 0..) |t, i| {
                    if (i > 0) buf.appendSlice(gpa, ", ") catch @panic("OOM");
                    buf.print(gpa, "\"{s}\"", .{t}) catch @panic("OOM");
                }
                buf.appendSlice(gpa, "]") catch @panic("OOM");
            }
            buf.appendSlice(gpa, "),\n") catch @panic("OOM");
        }
        buf.appendSlice(gpa, "    ],\n") catch @panic("OOM");
    }

    if (opts.package_dependencies.len > 0) {
        buf.appendSlice(gpa, "    dependencies: [\n") catch @panic("OOM");
        for (opts.package_dependencies) |dep| {
            buf.print(gpa, "        .package(url: \"{s}\", {s}),\n", .{ dep.url, dep.requirement }) catch @panic("OOM");
        }
        buf.appendSlice(gpa, "    ],\n") catch @panic("OOM");
    }

    buf.appendSlice(gpa, "    targets: [\n") catch @panic("OOM");
    for (opts.modules) |m| {
        const func_name = switch (m.kind) {
            .library => "target",
            .executable => "executableTarget",
            .test_target => "testTarget",
        };
        buf.print(gpa, "        .{s}(\n            name: \"{s}\"", .{ func_name, m.name }) catch @panic("OOM");
        if (m.dependencies.len > 0) {
            buf.appendSlice(gpa, ",\n            dependencies: [") catch @panic("OOM");
            for (m.dependencies, 0..) |dep, i| {
                if (i > 0) buf.appendSlice(gpa, ", ") catch @panic("OOM");
                switch (dep) {
                    .by_name => |n| buf.print(gpa, "\"{s}\"", .{n}) catch @panic("OOM"),
                    .product => |p| buf.print(gpa, ".product(name: \"{s}\", package: \"{s}\")", .{ p.name, p.package }) catch @panic("OOM"),
                }
            }
            buf.appendSlice(gpa, "]") catch @panic("OOM");
        }
        if (m.path) |p| {
            buf.print(gpa, ",\n            path: \"{s}\"", .{p}) catch @panic("OOM");
        }
        if (m.sources.len > 0) {
            buf.appendSlice(gpa, ",\n            sources: [") catch @panic("OOM");
            for (m.sources, 0..) |s, i| {
                if (i > 0) buf.appendSlice(gpa, ", ") catch @panic("OOM");
                buf.print(gpa, "\"{s}\"", .{s}) catch @panic("OOM");
            }
            buf.appendSlice(gpa, "]") catch @panic("OOM");
        }
        if (m.swift_settings_group) |g| {
            buf.print(gpa, ",\n            swiftSettings: {s}", .{g}) catch @panic("OOM");
            if (m.extra_settings.len > 0) {
                buf.appendSlice(gpa, " + [") catch @panic("OOM");
                for (m.extra_settings, 0..) |s, i| {
                    if (i > 0) buf.appendSlice(gpa, ", ") catch @panic("OOM");
                    s.render(&buf, gpa) catch @panic("OOM");
                }
                buf.appendSlice(gpa, "]") catch @panic("OOM");
            }
        } else if (m.extra_settings.len > 0) {
            buf.appendSlice(gpa, ",\n            swiftSettings: [") catch @panic("OOM");
            for (m.extra_settings, 0..) |s, i| {
                if (i > 0) buf.appendSlice(gpa, ", ") catch @panic("OOM");
                s.render(&buf, gpa) catch @panic("OOM");
            }
            buf.appendSlice(gpa, "]") catch @panic("OOM");
        }
        if (m.cxx_settings.len > 0) {
            buf.appendSlice(gpa, ",\n            cxxSettings: [") catch @panic("OOM");
            for (m.cxx_settings, 0..) |cs, i| {
                if (i > 0) buf.appendSlice(gpa, ", ") catch @panic("OOM");
                cs.render(&buf, gpa) catch @panic("OOM");
            }
            buf.appendSlice(gpa, "]") catch @panic("OOM");
        }
        buf.appendSlice(gpa, "\n        ),\n") catch @panic("OOM");
    }
    buf.appendSlice(gpa, "    ]") catch @panic("OOM");

    if (opts.cxx_language_standard) |std_name| {
        buf.print(gpa, ",\n    cxxLanguageStandard: {s}", .{std_name}) catch @panic("OOM");
    }
    buf.appendSlice(gpa, "\n)\n") catch @panic("OOM");

    const usf = b.addUpdateSourceFiles();
    usf.addBytesToSource(buf.items, opts.output_path);
    return usf;
}

// Core's own graph, transcribed from Package.swift (the real manifest).
// This duplication is exactly what same-source generation will eliminate.
pub const base_swift_settings = [_]SwiftSetting{
    .swift_language_mode_v6,
    .default_isolation_nil,
    .{ .upcoming_feature = "ExistentialAny" },
    .{ .upcoming_feature = "InternalImportsByDefault" },
    .{ .upcoming_feature = "MemberImportVisibility" },
    .{ .upcoming_feature = "InferIsolatedConformances" },
    .{ .upcoming_feature = "NonisolatedNonsendingByDefault" },
    .{ .upcoming_feature = "ImmutableWeakCaptures" },
    .{ .upcoming_feature = "NoncopyableGenerics" },
    .{ .upcoming_feature = "NonescapableTypes" },
    .{ .experimental_feature = "Lifetimes" },
    .{ .experimental_feature = "BorrowingSequence" },
    .treat_all_warnings_error,
};

pub const core_extra_settings = [_]SwiftSetting{
    .{ .treat_warning_error = "EmbeddedRestrictions" },
    .{ .treat_warning_error = "PerformanceHints" },
};

pub const core_trait_defs = [_]TraitDef{
    .{ .name = "FS", .description = "Enables FS (File, BorrowedFile, Dir, Lock, Metadata, Flags), Pipe, and POSIX filesystem backend hooks." },
    .{ .name = "Parsers", .description = "Enables MicroJSONReader, PureJson, and JSONArray parsers." },
    .{ .name = "AsyncIO", .description = "Enables Reactor, AsyncLineSequence, BlockingExecutor, File/Pipe async I/O, and NativeThread." },
    .{ .name = "Net", .description = "Enables Net.Socket, Tcp, Unix, URL, and URLComponents.", .enabled_traits = &.{"AsyncIO"} },
    .{ .name = "Process", .description = "Enables Subprocess spawning, capture, Signal, and ThisProcess.", .enabled_traits = &.{ "FS", "AsyncIO" } },
    .{ .name = "Terminal", .description = "Enables ANSI, Width, Progress, and Query terminal utilities." },
    .{ .name = "VirtualIO", .description = "Enables deterministic VirtualIO and MockBackend test doubles.", .enabled_traits = &.{ "FS", "AsyncIO", "Net", "Process" } },
    .{ .name = "FoundationInterop", .description = "Enables Foundation Data, Date, and TimeInterval convenience bridges on ByteBuffer, ByteSpan, UnixMoment, and Duration." },
};

pub const core_default_traits = [_][]const u8{ "FS", "Parsers", "AsyncIO", "Net", "Process", "Terminal", "VirtualIO" };

fn coreManifestOptions() ManifestOptions {
    return .{
        .package_name = "Core",
        // Dogfood: CoreSwift's handcrafted Package.swift stays authoritative.
        // Generation targets lsp-check/ (symlinked sources) purely as a
        // comparison test — downstream embedded projects use the default
        // "Package.swift" output at their own root.
        .output_path = "lsp-check/Package.swift",
        .platforms = &.{
            .{ .os = .macOS, .version = "v27" },
            .{ .os = .iOS, .version = "v27" },
            .{ .os = .tvOS, .version = "v27" },
            .{ .os = .watchOS, .version = "v27" },
        },
        .products = &.{
            .{ .name = "Core", .targets = &.{"Core"} },
        },
        .default_traits = &core_default_traits,
        .traits = &core_trait_defs,
        .package_dependencies = &.{
            .{ .url = "https://github.com/x-sheep/swift-property-based.git", .requirement = "from: \"2.0.0\"" },
        },
        .cxx_language_standard = ".cxx2b",
        .setting_groups = &.{
            .{ .name = "baseSwiftSettings", .settings = &base_swift_settings },
            .{ .name = "coreSettings", .base = "baseSwiftSettings", .settings = &core_extra_settings },
        },
        .modules = &.{
            .{
                .name = "CoreCxx",
                .kind = .library,
                .cxx_settings = &.{
                    .{ .header_search_path = "include" },
                    .{ .header_search_path = "priv" },
                },
            },
            .{
                .name = "Core",
                .kind = .library,
                .dependencies = &.{.{ .by_name = "CoreCxx" }},
                .swift_settings_group = "coreSettings",
            },
            .{
                .name = "CoreTests",
                .kind = .test_target,
                .path = "Tests/Core",
                .dependencies = &.{
                    .{ .by_name = "Core" },
                    .{ .product = .{ .name = "PropertyBased", .package = "swift-property-based" } },
                },
                .swift_settings_group = "baseSwiftSettings",
            },
            .{
                .name = "CoreBenchmarks",
                .kind = .executable,
                .path = "Benchmarks",
                .dependencies = &.{.{ .by_name = "Core" }},
                .swift_settings_group = "baseSwiftSettings",
            },
        },
    };
}

// ── Embedded Swift compile helper ────────────────────────────────────────────────────
//
// The compile-side counterpart of addLspManifest: one typed builder for the
// `swiftc -emit-object -emit-module` invocation every embedded Swift module
// needs. Returns LazyPaths; downstream modules consume `result.dir` as an
// include dir, which also edges the step graph (no manual dependOn chains).

pub const SwiftModuleOptions = struct {
    module_name: []const u8,
    package_name: ?[]const u8 = null, // defaults to module_name
    sources: []const std.Build.LazyPath,
    target_triple: []const u8 = "riscv32-none-none-eabi",
    optimize: std.builtin.OptimizeMode = .Debug,
    experimental_features: []const []const u8 = &.{ "Embedded", "Lifetimes" },
    defines: []const []const u8 = &.{"Embedded"},
    include_dirs: []const std.Build.LazyPath = &.{}, // swift -I <dir> (module dirs, modulemap dir)
    cxx_include_dirs: []const std.Build.LazyPath = &.{}, // -Xcc -I<dir> pairs
    freestanding: bool = true, // adds -Xcc -DCORE_FREESTANDING=1
    no_allocations: bool = false,
    lto: bool = false,
    emit_module: bool = true,
    swiftc: []const u8 = "swiftc",
};

pub const SwiftModuleResult = struct {
    step: *std.Build.Step.Run,
    object: std.Build.LazyPath,
    swiftmodule: ?std.Build.LazyPath,
    dir: std.Build.LazyPath, // generated output dir (object's dirname) for -I
};

pub fn addSwiftModule(b: *std.Build, opts: SwiftModuleOptions) SwiftModuleResult {
    const gpa = b.allocator;
    var argv: std.ArrayList([]const u8) = .empty;
    const add = struct {
        fn f(list: *std.ArrayList([]const u8), alloc: std.mem.Allocator, items: []const []const u8) void {
            list.appendSlice(alloc, items) catch @panic("OOM");
        }
    }.f;

    add(&argv, gpa, &.{ opts.swiftc, "-target", opts.target_triple });
    for (opts.experimental_features) |feat| add(&argv, gpa, &.{ "-enable-experimental-feature", feat });
    add(&argv, gpa, &.{swiftOptimizeFlag(opts.optimize)});
    if (opts.no_allocations) add(&argv, gpa, &.{"-no-allocations"});
    add(&argv, gpa, &.{ "-Xfrontend", "-function-sections", "-wmo", "-parse-as-library" });
    add(&argv, gpa, &.{ "-module-name", opts.module_name, "-package-name", opts.package_name orelse opts.module_name });
    for (opts.defines) |d| add(&argv, gpa, &.{ "-D", d });
    add(&argv, gpa, &.{"-emit-object"});
    if (opts.emit_module) add(&argv, gpa, &.{"-emit-module"});
    if (opts.lto) add(&argv, gpa, &.{"-lto=llvm-thin"});

    const run = b.addSystemCommand(argv.items);
    for (opts.include_dirs) |dir| run.addDirectoryArg2(dir, .{ .prefix = "-I" });
    if (opts.freestanding) {
        run.addArg("-Xcc");
        run.addArg("-DCORE_FREESTANDING=1");
    }
    for (opts.cxx_include_dirs) |dir| {
        // Visible to swiftc as a plain include dir AND to clang via -Xcc
        // (matches the historical hand-written invocations).
        run.addDirectoryArg2(dir, .{ .prefix = "-I" });
        run.addArg("-Xcc");
        run.addDirectoryArg2(dir, .{ .prefix = "-I" });
    }
    const object = run.addOutputFileArg2(b.fmt("{s}.o", .{opts.module_name}), .{ .prefix = "-o" });
    const swiftmodule: ?std.Build.LazyPath = if (opts.emit_module)
        run.addOutputFileArg2(b.fmt("{s}.swiftmodule", .{opts.module_name}), .{ .prefix = "-emit-module-path=" })
    else
        null;
    for (opts.sources) |src| run.addFileArg2(src, .{});

    return .{ .step = run, .object = object, .swiftmodule = swiftmodule, .dir = object.dirname() };
}

/// Recursively collect `.swift` files under `dir_path` (relative to the build
/// root) as tracked LazyPath inputs, sorted for deterministic argv order.
/// Registers a directory-contents configure dependency (Zig 0.17 cache rule).
pub fn collectSwiftFiles(b: *std.Build, dir_path: []const u8) []const std.Build.LazyPath {
    b.dependOnDirectoryContents(b.path(dir_path));
    var list: std.ArrayList(std.Build.LazyPath) = .empty;
    var dir = std.Io.Dir.cwd().openDir(b.graph.io, dir_path, .{ .iterate = true }) catch |err| {
        std.debug.panic("collectSwiftFiles: failed to open {s}: {}", .{ dir_path, err });
    };
    defer dir.close(b.graph.io);
    var walker = dir.walk(b.allocator) catch |err| {
        std.debug.panic("collectSwiftFiles: failed to walk {s}: {}", .{ dir_path, err });
    };
    defer walker.deinit();
    while (walker.next(b.graph.io) catch |err| {
        std.debug.panic("collectSwiftFiles: walk error in {s}: {}", .{ dir_path, err });
    }) |entry| {
        if (entry.kind != .file) continue;
        if (!std.mem.endsWith(u8, entry.path, ".swift")) continue;
        list.append(b.allocator, b.path(b.fmt("{s}/{s}", .{ dir_path, entry.path }))) catch @panic("OOM");
    }
    const items = list.items;
    std.mem.sort(std.Build.LazyPath, items, {}, struct {
        fn lt(_: void, a: std.Build.LazyPath, c: std.Build.LazyPath) bool {
            return std.mem.order(u8, a.getDisplayName(), c.getDisplayName()) == .lt;
        }
    }.lt);
    return items;
}

fn swiftOptimizeFlag(mode: std.builtin.OptimizeMode) []const u8 {
    return switch (mode) {
        .Debug => "-Onone",
        .ReleaseSmall => "-Osize",
        .ReleaseSafe => "-O",
        .ReleaseFast => "-Ounchecked",
    };
}

/// Like collectSwiftFiles, but anchored at a dependency's root: walks
/// `dep`'s `sub_path` on disk and returns LazyPaths owned by the dep builder.
/// No relative-path literals in the caller's build.zig.
pub fn collectDepSwiftFiles(b: *std.Build, dep: *std.Build.Dependency, sub_path: []const u8) []const std.Build.LazyPath {
    b.dependOnDirectoryContents(dep.builder.path(sub_path));
    var list: std.ArrayList(std.Build.LazyPath) = .empty;
    var dir = dep.builder.root.openDir(b.graph.io, sub_path, .{ .iterate = true }) catch |err| {
        std.debug.panic("collectDepSwiftFiles: failed to open dep {s}: {}", .{ sub_path, err });
    };
    defer dir.close(b.graph.io);
    var walker = dir.walk(b.allocator) catch |err| {
        std.debug.panic("collectDepSwiftFiles: failed to walk dep {s}: {}", .{ sub_path, err });
    };
    defer walker.deinit();
    while (walker.next(b.graph.io) catch |err| {
        std.debug.panic("collectDepSwiftFiles: walk error in dep {s}: {}", .{ sub_path, err });
    }) |entry| {
        if (entry.kind != .file) continue;
        if (!std.mem.endsWith(u8, entry.path, ".swift")) continue;
        list.append(b.allocator, dep.builder.path(b.fmt("{s}/{s}", .{ sub_path, entry.path }))) catch @panic("OOM");
    }
    const items = list.items;
    std.mem.sort(std.Build.LazyPath, items, {}, struct {
        fn lt(_: void, a: std.Build.LazyPath, c: std.Build.LazyPath) bool {
            return std.mem.order(u8, a.getDisplayName(), c.getDisplayName()) == .lt;
        }
    }.lt);
    return items;
}

// ── Declarative embedded module chain ──────────────────────────────────────────────
//
// One spec list drives BOTH the swiftc compile steps (addEmbeddedChain) and
// the LSP manifest (manifestModules) — the graph is declared once, in the
// downstream build.zig, mirroring how Package.swift declares targets.

pub const ChainModule = struct {
    name: []const u8,
    sources: []const std.Build.LazyPath,
    dependencies: []const []const u8 = &.{}, // names of earlier chain modules
    extra_features: []const []const u8 = &.{},
    defines: ?[]const []const u8 = null, // null = chain-level defines
    no_allocations: bool = false,
    emit_module: bool = true,
    // LSP-manifest projection (ignored by compilation):
    settings_group: ?[]const u8 = null,
    manifest_extra_settings: []const SwiftSetting = &.{},
    manifest_path: ?[]const u8 = null,
    manifest_sources: []const []const u8 = &.{},
};

pub const ChainOptions = struct {
    cxx_dependency: *std.Build.Dependency,
    modules: []const ChainModule,
    optimize: std.builtin.OptimizeMode = .Debug,
    swiftc: []const u8 = "swiftc",
    lto: bool = false,
    install: bool = false, // install each <Name>.o to zig-out/lib
    defines: []const []const u8 = &.{"Embedded"},
    features: []const []const u8 = &.{ "Embedded", "Lifetimes" },
};

pub const ChainResult = struct {
    results: []SwiftModuleResult,
    modules: []const ChainModule,
};

/// Compile a dependency-ordered chain of Swift modules for a freestanding
/// target: generates the CoreCxx modulemap, accumulates module include dirs
/// from declared dependencies, and emits one swiftc step per module.
pub fn addEmbeddedChain(b: *std.Build, opts: ChainOptions) ChainResult {
    const gen_files = b.addWriteFiles();
    _ = gen_files.addCopyFile(opts.cxx_dependency.builder.path("Sources/CoreCxx/include/core_cxx_abi.h"), "core_cxx_abi.h");
    const modulemap = gen_files.add("module.modulemap", "module CoreCxx {\n    header \"core_cxx_abi.h\"\n    export *\n}\n");

    var include_dirs: std.ArrayList(std.Build.LazyPath) = .empty;
    include_dirs.append(b.allocator, modulemap.dirname()) catch @panic("OOM");

    var results: std.ArrayList(SwiftModuleResult) = .empty;
    for (opts.modules) |m| {
        var features: std.ArrayList([]const u8) = .empty;
        features.appendSlice(b.allocator, opts.features) catch @panic("OOM");
        features.appendSlice(b.allocator, m.extra_features) catch @panic("OOM");

        var dep_include_dirs: std.ArrayList(std.Build.LazyPath) = .empty;
        dep_include_dirs.appendSlice(b.allocator, include_dirs.items) catch @panic("OOM");
        for (m.dependencies) |dep_name| {
            var by_name: ?SwiftModuleResult = null;
            for (results.items, 0..) |r, idx| {
                if (std.mem.eql(u8, opts.modules[idx].name, dep_name)) by_name = r;
            }
            const dep_result = by_name orelse std.debug.panic("addEmbeddedChain: module '{s}' depends on unknown or later module '{s}'", .{ m.name, dep_name });
            dep_include_dirs.append(b.allocator, dep_result.dir) catch @panic("OOM");
        }

        const result = addSwiftModule(b, .{
            .module_name = m.name,
            .sources = m.sources,
            .optimize = opts.optimize,
            .experimental_features = features.items,
            .defines = m.defines orelse opts.defines,
            .include_dirs = dep_include_dirs.items,
            .cxx_include_dirs = &.{opts.cxx_dependency.builder.path("Sources/CoreCxx/include")},
            .no_allocations = m.no_allocations,
            .emit_module = m.emit_module,
            .lto = opts.lto,
            .swiftc = opts.swiftc,
        });
        if (opts.install) {
            b.getInstallStep().dependOn(&b.addInstallLibFile(result.object, b.fmt("{s}.o", .{m.name})).step);
        }
        include_dirs.append(b.allocator, result.dir) catch @panic("OOM");
        results.append(b.allocator, result) catch @panic("OOM");
    }
    return .{ .results = results.items, .modules = opts.modules };
}

/// Project chain specs to LSP ModuleSpecs. If `cxx_module_name` is set, a
/// CoreCxx-shaped CXX target is prepended and the first Swift module depends
/// on it (the convention for Core-based graphs).
pub fn manifestModules(alloc: std.mem.Allocator, specs: []const ChainModule, cxx_module_name: ?[]const u8) []ModuleSpec {
    var out: std.ArrayList(ModuleSpec) = .empty;
    if (cxx_module_name) |cxx_name| {
        out.append(alloc, .{
            .name = cxx_name,
            .cxx_settings = &.{
                .{ .header_search_path = "include" },
                .{ .header_search_path = "priv" },
            },
        }) catch @panic("OOM");
    }
    for (specs, 0..) |spec, i| {
        var deps: std.ArrayList(Dep) = .empty;
        if (i == 0) {
            if (cxx_module_name) |cxx_name| deps.append(alloc, .{ .by_name = cxx_name }) catch @panic("OOM");
        }
        for (spec.dependencies) |d| deps.append(alloc, .{ .by_name = d }) catch @panic("OOM");
        out.append(alloc, .{
            .name = spec.name,
            .kind = if (spec.emit_module) .library else .executable,
            .path = spec.manifest_path,
            .sources = spec.manifest_sources,
            .dependencies = deps.items,
            .swift_settings_group = spec.settings_group,
            .extra_settings = spec.manifest_extra_settings,
        }) catch @panic("OOM");
    }
    return out.items;
}
