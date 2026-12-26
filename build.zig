const std = @import("std");
pub const swift = @import("build/swift.zig");
pub const lsp = @import("build/lsp_manifest.zig");

// Re-export the public Zig build DSL for `@import("core_swift")` consumers.
pub const SwiftModuleOptions = swift.SwiftModuleOptions;
pub const SwiftModuleResult = swift.SwiftModuleResult;
pub const ChainModule = swift.ChainModule;
pub const ChainOptions = swift.ChainOptions;
pub const ChainResult = swift.ChainResult;
pub const addSwiftModule = swift.addSwiftModule;
pub const addClangModuleMap = swift.addClangModuleMap;
pub const addEmbeddedChain = swift.addEmbeddedChain;
pub const collectSwiftFiles = swift.collectSwiftFiles;
pub const collectDepSwiftFiles = swift.collectDepSwiftFiles;
pub const swiftTripleForTarget = swift.swiftTripleForTarget;
pub const swiftOptimizeFlag = swift.swiftOptimizeFlag;

pub const SwiftSetting = lsp.SwiftSetting;
pub const CxxSetting = lsp.CxxSetting;
pub const Dep = lsp.Dep;
pub const PackageDep = lsp.PackageDep;
pub const SettingGroup = lsp.SettingGroup;
pub const ModuleKind = lsp.ModuleKind;
pub const ModuleSpec = lsp.ModuleSpec;
pub const TraitDef = lsp.TraitDef;
pub const PlatformSpec = lsp.PlatformSpec;
pub const ProductSpec = lsp.ProductSpec;
pub const ManifestOptions = lsp.ManifestOptions;
pub const core_product_dep = lsp.core_product_dep;
pub const base_swift_settings = lsp.base_swift_settings;
pub const core_extra_settings = lsp.core_extra_settings;
pub const core_trait_defs = lsp.core_trait_defs;
pub const core_default_traits = lsp.core_default_traits;
pub const addLspManifest = lsp.addLspManifest;
pub const writeSourceIfChanged = lsp.writeSourceIfChanged;
pub const manifestModules = lsp.manifestModules;

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Package trait flags mirroring SwiftPM's default-traits + --disable-default-traits.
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

    const lto = b.option(bool, "lto", "Enable LLVM ThinLTO (-lto=llvm-thin)") orelse false;
    const swiftc = b.option([]const u8, "swiftc", "Path to swiftc") orelse "swiftc";
    const swift_triple = b.option([]const u8, "swift_triple", "Swift target triple override") orelse
        swift.swiftTripleForTarget(target.result);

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

    // 1. Freestanding C++20 CoreCxx static library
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

    // 2. Lazily expose Embedded Swift Core artifacts (`Core.o`, `Core.swiftmodule`,
    //    `Core.module_dir`, `CoreCxx.modulemap_dir`, `CoreCxx.include`) via
    //    `addNamedLazyPath`. Running `zig build` in core-swift itself never invokes
    //    `swiftc`; downstream packages pull these lazily across `b.dependency`.
    const cxx_map_dir = swift.addClangModuleMap(
        b,
        "CoreCxx",
        "core_cxx_abi.h",
        b.path("Sources/CoreCxx/include/core_cxx_abi.h"),
    );

    var core_defines: std.ArrayList([]const u8) = .empty;
    core_defines.append(b.allocator, "Embedded") catch @panic("OOM");
    if (trait_net) core_defines.append(b.allocator, "Net") catch @panic("OOM");
    if (trait_fs) core_defines.append(b.allocator, "FS") catch @panic("OOM");
    if (trait_async) core_defines.append(b.allocator, "AsyncIO") catch @panic("OOM");
    if (trait_process) core_defines.append(b.allocator, "Process") catch @panic("OOM");
    if (trait_terminal) core_defines.append(b.allocator, "Terminal") catch @panic("OOM");
    if (trait_virtual_io) core_defines.append(b.allocator, "VirtualIO") catch @panic("OOM");

    const core_swift_mod = swift.addSwiftModule(b, .{
        .module_name = "Core",
        .package_name = "Core",
        .sources = swift.collectSwiftFiles(b, "Sources/Core"),
        .target_triple = swift_triple,
        .optimize = optimize,
        .defines = core_defines.items,
        .include_dirs = &.{cxx_map_dir},
        .cxx_include_dirs = &.{b.path("Sources/CoreCxx/include")},
        .lto = lto,
        .swiftc = swiftc,
    });
    b.addNamedLazyPath("Core.o", core_swift_mod.object);
    b.addNamedLazyPath("Core.swiftmodule", core_swift_mod.swiftmodule.?);
    b.addNamedLazyPath("Core.module_dir", core_swift_mod.dir);
    b.addNamedLazyPath("CoreCxx.modulemap_dir", cxx_map_dir);
    b.addNamedLazyPath("CoreCxx.include", b.path("Sources/CoreCxx/include"));

    const embedded_core_step = b.step("embedded-core", "Compile Embedded Swift Core.o + Core.swiftmodule");
    embedded_core_step.dependOn(&core_swift_mod.step.step);

    // 3. LSP-only manifest dogfood (`lsp-check/Package.swift`; real Package.swift stays authoritative)
    const gen_step = b.step("gen-package", "Generate LSP-only Package.swift into lsp-check/");
    gen_step.dependOn(&lsp.addLspManifest(b, coreManifestOptions()).step);
}

fn coreManifestOptions() lsp.ManifestOptions {
    return .{
        .package_name = "Core",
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
        .default_traits = &lsp.core_default_traits,
        .traits = &lsp.core_trait_defs,
        .package_dependencies = &.{
            .{ .url = .{ .url = "https://github.com/x-sheep/swift-property-based.git", .requirement = "from: \"2.0.0\"" } },
        },
        .cxx_language_standard = ".cxx2b",
        .setting_groups = &.{
            .{ .name = "baseSwiftSettings", .settings = &lsp.base_swift_settings },
            .{ .name = "coreSettings", .base = "baseSwiftSettings", .settings = &lsp.core_extra_settings },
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
