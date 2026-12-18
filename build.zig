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
}
