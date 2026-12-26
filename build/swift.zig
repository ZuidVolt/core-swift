const std = @import("std");

pub const SwiftModuleOptions = struct {
    module_name: []const u8,
    package_name: ?[]const u8 = null, // defaults to module_name
    sources: []const std.Build.LazyPath,
    target_triple: []const u8 = "riscv32-none-none-eabi",
    optimize: std.builtin.OptimizeMode = .Debug,
    experimental_features: []const []const u8 = &.{ "Embedded", "Lifetimes" },
    defines: []const []const u8 = &.{"Embedded"},
    include_dirs: []const std.Build.LazyPath = &.{}, // swift -I <dir> (module dirs, modulemap dir)
    cxx_include_dirs: []const std.Build.LazyPath = &.{}, // -I <dir> + -Xcc -I<dir> pairs
    bridging_header: ?std.Build.LazyPath = null, // -import-bridging-header <file>
    freestanding: bool = true, // adds -Xcc -DCORE_FREESTANDING=1
    no_allocations: bool = false,
    lto: bool = false,
    emit_module: bool = true,
    emit_dependencies: bool = true, // wires swiftc .d depfile into Zig's cache
    swiftc: []const u8 = "swiftc",
};

pub const SwiftModuleResult = struct {
    step: *std.Build.Step.Run,
    object: std.Build.LazyPath,
    swiftmodule: ?std.Build.LazyPath,
    dir: std.Build.LazyPath, // generated output dir (object's dirname) for -I
};

/// Map a Zig resolved target to the matching Embedded Swift target triple.
pub fn swiftTripleForTarget(t: std.Target) []const u8 {
    if (t.cpu.arch == .riscv32 and t.os.tag == .freestanding) return "riscv32-none-none-eabi";
    if (t.cpu.arch == .thumb and t.os.tag == .freestanding) {
        if (std.mem.eql(u8, t.cpu.model.name, "cortex_m0plus")) return "armv6m-none-none-eabi";
        return "armv8m.main-none-none-eabi";
    }
    return "riscv32-none-none-eabi";
}

pub fn swiftOptimizeFlag(mode: std.builtin.OptimizeMode) []const u8 {
    return switch (mode) {
        .Debug => "-Onone",
        .ReleaseSmall => "-Osize",
        .ReleaseSafe => "-O",
        .ReleaseFast => "-Ounchecked",
    };
}

/// Emit a typed `swiftc -emit-object [-emit-module]` build step.
/// Downstream modules consume `result.dir` as an include dir, which edges the
/// Zig step graph automatically without manual `dependOn` chains.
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
        run.addDirectoryArg2(dir, .{ .prefix = "-I" });
        run.addArg("-Xcc");
        run.addDirectoryArg2(dir, .{ .prefix = "-I" });
    }
    if (opts.bridging_header) |hdr| {
        run.addArg("-import-bridging-header");
        run.addFileArg2(hdr, .{});
    }
    if (opts.emit_dependencies) {
        if (opts.emit_module) {
            run.addArg("-emit-dependencies");
            run.addArg("-emit-module-dependencies-path");
            // Under -Onone (Debug), SwiftDriver runs emit-module as a separate job
            // and writes `<module>.module.d` so it does not collide with the compile
            // job's `<module>.d`. Under optimized WMO (-O/-Osize/-Ounchecked), the
            // merged job writes `<module>.d` alongside `<module>.o`.
            const dep_name = if (std.mem.eql(u8, swiftOptimizeFlag(opts.optimize), "-Onone"))
                b.fmt("{s}.module.d", .{opts.module_name})
            else
                b.fmt("{s}.d", .{opts.module_name});
            _ = run.addDepFileOutputArg2(dep_name, .{});
        } else {
            run.addArg("-Xfrontend");
            run.addArg("-emit-dependencies-path");
            run.addArg("-Xfrontend");
            _ = run.addDepFileOutputArg2(b.fmt("{s}.d", .{opts.module_name}), .{});
        }
    }
    const object = run.addOutputFileArg2(b.fmt("{s}.o", .{opts.module_name}), .{ .prefix = "-o" });
    const swiftmodule: ?std.Build.LazyPath = if (opts.emit_module)
        run.addOutputFileArg2(b.fmt("{s}.swiftmodule", .{opts.module_name}), .{ .prefix = "-emit-module-path=" })
    else
        null;
    for (opts.sources) |src| run.addFileArg2(src, .{});

    return .{ .step = run, .object = object, .swiftmodule = swiftmodule, .dir = object.dirname() };
}

/// Generate a minimal Clang `module.modulemap` in Zig's cache exposing
/// `header_file` (copied as `header_name`) as Swift-importable C module
/// `module_name`. Returns the directory `LazyPath` to pass via `-I`.
pub fn addClangModuleMap(
    b: *std.Build,
    module_name: []const u8,
    header_name: []const u8,
    header_file: std.Build.LazyPath,
) std.Build.LazyPath {
    const wf = b.addWriteFiles();
    _ = wf.addCopyFile(header_file, header_name);
    const map = wf.add("module.modulemap", b.fmt(
        \\module {s} {{
        \\    header "{s}"
        \\    export *
        \\}}
        \\
    , .{ module_name, header_name }));
    return map.dirname();
}

/// Recursively collect `.swift` files under `dir_path` relative to `b.root`
/// (works both standalone and when `b` is a dependency's builder), sorted for
/// deterministic argv order and registered with `dependOnDirectoryContents`.
pub fn collectSwiftFiles(b: *std.Build, dir_path: []const u8) []const std.Build.LazyPath {
    b.dependOnDirectoryContents(b.path(dir_path));
    var list: std.ArrayList(std.Build.LazyPath) = .empty;
    var dir = b.root.openDir(b.graph.io, dir_path, .{ .iterate = true }) catch |err| {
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

/// Collect `.swift` files anchored at a dependency's root.
pub fn collectDepSwiftFiles(b: *std.Build, dep: *std.Build.Dependency, sub_path: []const u8) []const std.Build.LazyPath {
    b.dependOnDirectoryContents(dep.builder.path(sub_path));
    return collectSwiftFiles(dep.builder, sub_path);
}

// ── Declarative multi-module chain ──────────────────────────────────────────────────

pub const ChainModule = struct {
    name: []const u8,
    package_name: ?[]const u8 = null,
    sources: []const std.Build.LazyPath,
    dependencies: []const []const u8 = &.{}, // strictly enforced: only declared deps are passed via -I
    extra_features: []const []const u8 = &.{},
    extra_include_dirs: []const std.Build.LazyPath = &.{},
    extra_cxx_include_dirs: []const std.Build.LazyPath = &.{},
    defines: ?[]const []const u8 = null,
    no_allocations: bool = false,
    emit_module: bool = true,
    // LSP-manifest projection (ignored by compilation):
    settings_group: ?[]const u8 = null,
    manifest_extra_settings: []const @import("lsp_manifest.zig").SwiftSetting = &.{},
    manifest_path: ?[]const u8 = null,
    manifest_sources: []const []const u8 = &.{},
};

pub const ChainOptions = struct {
    cxx_dependency: *std.Build.Dependency,
    modules: []const ChainModule,
    target_triple: []const u8 = "riscv32-none-none-eabi",
    optimize: std.builtin.OptimizeMode = .Debug,
    swiftc: []const u8 = "swiftc",
    lto: bool = false,
    install: bool = false,
    defines: []const []const u8 = &.{"Embedded"},
    features: []const []const u8 = &.{ "Embedded", "Lifetimes" },
};

pub const ChainResult = struct {
    results: []SwiftModuleResult,
    modules: []const ChainModule,
};

/// Compile a dependency-ordered chain of Swift modules with strict dependency
/// isolation: each module receives ONLY CoreCxx + its declared dependencies
/// (and any explicit `extra_include_dirs`).
pub fn addEmbeddedChain(b: *std.Build, opts: ChainOptions) ChainResult {
    const cxx_map_dir = opts.cxx_dependency.namedLazyPath("CoreCxx.modulemap_dir");
    const cxx_include = opts.cxx_dependency.namedLazyPath("CoreCxx.include");

    var results: std.ArrayList(SwiftModuleResult) = .empty;
    for (opts.modules) |m| {
        var features: std.ArrayList([]const u8) = .empty;
        features.appendSlice(b.allocator, opts.features) catch @panic("OOM");
        features.appendSlice(b.allocator, m.extra_features) catch @panic("OOM");

        var dep_include_dirs: std.ArrayList(std.Build.LazyPath) = .empty;
        dep_include_dirs.append(b.allocator, cxx_map_dir) catch @panic("OOM");
        dep_include_dirs.appendSlice(b.allocator, m.extra_include_dirs) catch @panic("OOM");
        for (m.dependencies) |dep_name| {
            var by_name: ?SwiftModuleResult = null;
            for (results.items, 0..) |r, idx| {
                if (std.mem.eql(u8, opts.modules[idx].name, dep_name)) by_name = r;
            }
            const dep_result = by_name orelse std.debug.panic(
                "addEmbeddedChain: module '{s}' depends on unknown or later module '{s}'",
                .{ m.name, dep_name },
            );
            dep_include_dirs.append(b.allocator, dep_result.dir) catch @panic("OOM");
        }

        var cxx_dirs: std.ArrayList(std.Build.LazyPath) = .empty;
        cxx_dirs.append(b.allocator, cxx_include) catch @panic("OOM");
        cxx_dirs.appendSlice(b.allocator, m.extra_cxx_include_dirs) catch @panic("OOM");

        const result = addSwiftModule(b, .{
            .module_name = m.name,
            .package_name = m.package_name,
            .sources = m.sources,
            .target_triple = opts.target_triple,
            .optimize = opts.optimize,
            .experimental_features = features.items,
            .defines = m.defines orelse opts.defines,
            .include_dirs = dep_include_dirs.items,
            .cxx_include_dirs = cxx_dirs.items,
            .no_allocations = m.no_allocations,
            .emit_module = m.emit_module,
            .lto = opts.lto,
            .swiftc = opts.swiftc,
        });
        if (opts.install) {
            b.getInstallStep().dependOn(&b.addInstallLibFile(result.object, b.fmt("{s}.o", .{m.name})).step);
        }
        results.append(b.allocator, result) catch @panic("OOM");
    }
    return .{ .results = results.items, .modules = opts.modules };
}
