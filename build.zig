const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Package trait flags (mirroring Package.swift traits; all false by default for embedded)
    const trait_net = b.option(bool, "net", "Enable Core Net trait") orelse false;
    const trait_fs = b.option(bool, "fs", "Enable Core FS trait") orelse false;
    const trait_process = b.option(bool, "process", "Enable Core Process trait") orelse false;
    const trait_async = b.option(bool, "async", "Enable Core Async trait") orelse false;
    const trait_terminal = b.option(bool, "terminal", "Enable Core Terminal trait") orelse false;
    const trait_virtual_io = b.option(bool, "virtual_io", "Enable Core VirtualIO trait") orelse false;
    _ = .{ trait_net, trait_fs, trait_process, trait_async, trait_terminal, trait_virtual_io };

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
    b.installArtifact(core_cxx);
}
