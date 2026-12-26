const std = @import("std");
const swift = @import("swift.zig");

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

pub const PackageDep = union(enum) {
    url: struct { url: []const u8, requirement: []const u8 },
    path: struct { name: ?[]const u8 = null, path: []const u8 },
};

pub const SettingGroup = struct {
    name: []const u8,
    base: ?[]const u8 = null,
    settings: []const SwiftSetting,
};

pub const ModuleKind = enum { library, executable, test_target };

pub const ModuleSpec = struct {
    name: []const u8,
    kind: ModuleKind = .library,
    path: ?[]const u8 = null,
    exclude: []const []const u8 = &.{},
    sources: []const []const u8 = &.{},
    dependencies: []const Dep = &.{},
    swift_settings_group: ?[]const u8 = null,
    extra_settings: []const SwiftSetting = &.{},
    cxx_settings: []const CxxSetting = &.{},
};

pub const core_product_dep = Dep{ .product = .{ .name = "Core", .package = "core-swift" } };

pub const TraitDef = struct {
    name: []const u8,
    description: []const u8,
    enabled_traits: []const []const u8 = &.{},
};

pub const PlatformSpec = struct {
    os: enum { macOS, iOS, tvOS, watchOS },
    version: []const u8,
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
    package_dependencies: []const PackageDep = &.{},
    cxx_language_standard: ?[]const u8 = null,
    setting_groups: []const SettingGroup = &.{},
    modules: []const ModuleSpec = &.{},
    output_path: []const u8 = "Package.swift",
};

/// Write `contents` to `rel_path` only when the file does not exist or its
/// bytes differ, preserving `mtime` so `sourcekit-lsp` does not re-index
/// unnecessarily. Registers `dependOnFileContents` (when the file exists) or
/// `dependOnDirectoryContents` on its nearest existing parent directory (when
/// it does not exist yet) so Zig 0.17's configure cache stays sound.
pub fn writeSourceIfChanged(b: *std.Build, rel_path: []const u8, contents: []const u8) *std.Build.Step.UpdateSourceFiles {
    const usf = b.addUpdateSourceFiles();
    const existing = b.root.root_dir.handle.readFileAlloc(
        b.graph.io,
        rel_path,
        b.allocator,
        .limited(4 * 1024 * 1024),
    ) catch null;
    if (existing) |bytes| {
        b.dependOnFileContents(b.path(rel_path));
        if (std.mem.eql(u8, bytes, contents)) return usf;
    } else {
        var watch_dir: []const u8 = std.fs.path.dirname(rel_path) orelse ".";
        while (!std.mem.eql(u8, watch_dir, ".")) {
            if (b.root.root_dir.handle.openDir(b.graph.io, watch_dir, .{})) |d| {
                d.close(b.graph.io);
                break;
            } else |_| {
                watch_dir = std.fs.path.dirname(watch_dir) orelse ".";
            }
        }
        b.dependOnDirectoryContents(b.path(watch_dir));
    }
    usf.addBytesToSource(contents, rel_path);
    return usf;
}

/// Render `opts` to a `Package.swift` and enqueue a write-if-changed
/// `UpdateSourceFiles` step on `b`.
pub fn addLspManifest(b: *std.Build, opts: ManifestOptions) *std.Build.Step.UpdateSourceFiles {
    const gpa = b.allocator;
    var buf: std.ArrayList(u8) = .empty;

    buf.print(gpa, "// DO NOT EDIT - Generated by `zig build gen-package`.\n", .{}) catch @panic("OOM");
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
            buf.print(gpa, "        .{s}(name: \"{s}\", targets: [", .{ pf, prod.name }) catch @panic("OOM");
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
            switch (dep) {
                .url => |u| buf.print(gpa, "        .package(url: \"{s}\", {s}),\n", .{ u.url, u.requirement }) catch @panic("OOM"),
                .path => |p| {
                    if (p.name) |n| {
                        buf.print(gpa, "        .package(name: \"{s}\", path: \"{s}\"),\n", .{ n, p.path }) catch @panic("OOM");
                    } else {
                        buf.print(gpa, "        .package(path: \"{s}\"),\n", .{p.path}) catch @panic("OOM");
                    }
                },
            }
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
        if (m.exclude.len > 0) {
            buf.appendSlice(gpa, ",\n            exclude: [") catch @panic("OOM");
            for (m.exclude, 0..) |e, i| {
                if (i > 0) buf.appendSlice(gpa, ", ") catch @panic("OOM");
                buf.print(gpa, "\"{s}\"", .{e}) catch @panic("OOM");
            }
            buf.appendSlice(gpa, "]") catch @panic("OOM");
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

    return writeSourceIfChanged(b, opts.output_path, buf.items);
}

pub fn manifestModules(alloc: std.mem.Allocator, specs: []const swift.ChainModule, cxx_module_name: ?[]const u8) []ModuleSpec {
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
