//! A tela inicial do programa instalado (o menu do site, no PC), em Zig com raylib. Usa as peças comuns das telas
//! (a capacidade `gui`, na raiz), como o aeroopt.
//!
//!   zig build run                                abre a tela inicial
//!   zig build test                               testes (sem janela)
//!
//! O executável se chama `aircraftsimulation`: é ele que o pacote (o .exe do Windows, o AppImage) abre primeiro.
//!
//! A cada compilação, o build gera o módulo `build_info` (o papel de um .h gerado): a versão do `build.zig.zon` da
//! raiz, o `git describe` (ou `-Dversao=<tag>`, que o pacote passa ao montar uma versão publicada) e o SHA-256 dos
//! fontes dos programas (`fontes_sha256`). A tela mostra os três, e com eles se sabe de qual código o executável saiu.
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .ReleaseSafe });

    // ---- a capacidade "platform" do núcleo (onde estão os programas e os dados)
    const core_package = b.dependency("aerosim", .{ .target = target, .release = true });
    const platform = core_package.module("platform");

    // ---- testes: só o que não abre janela (onde estão os programas e os dados)
    const tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("tests.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "platform", .module = platform }},
    }) });
    const info = buildInfo(b);
    b.step("test", "Testes (sem janela)").dependOn(&b.addRunArtifact(tests).step);

    // ---- o programa
    const display = b.option(enum { X11, Wayland, Both }, "display", "Linux: X11 (padrão), Wayland ou Both") orelse .X11;
    const raylib_zig = b.lazyDependency("raylib_zig", .{ .target = target, .optimize = .ReleaseFast, .linux_display_backend = display }) orelse return;
    const raylib = raylib_zig.module("raylib");
    const raygui = raylib_zig.module("raygui");
    const ui = b.createModule(.{
        .root_source_file = b.path("../gui/ui.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "raylib", .module = raylib },
            .{ .name = "raygui", .module = raygui },
        },
    });
    const program = b.createModule(.{
        .root_source_file = b.path("main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "raylib", .module = raylib },
            .{ .name = "ui", .module = ui },
            .{ .name = "platform", .module = platform },
            .{ .name = "build_info", .module = info },
        },
    });
    const exe = b.addExecutable(.{
        .name = "aircraftsimulation",
        .root_module = program,
        // o LLD acusa como erro as .so que o Zig 0.16 põe dentro do libraylib.a; o ligador do próprio Zig não
        // (é o que os exemplos do raylib fazem fora do Windows)
        .use_lld = target.result.os.tag == .windows,
    });
    exe.root_module.linkLibrary(raylib_zig.artifact("raylib"));
    // no Windows, sem a janela preta do console atrás da tela inicial
    if (target.result.os.tag == .windows) exe.subsystem = .windows;
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    if (b.args) |args| run.addArgs(args);
    b.step("run", "Abre a tela inicial").dependOn(&run.step);
}

/// as pastas cujos fontes entram no `fontes_sha256` (os quatro programas e o núcleo), a partir da raiz
const source_folders = [_][]const u8{ "core", "gui", "aerosim", "aeroopt", "aerodrive", "launcher" };

/// o módulo `build_info`: versão, `git describe` e o SHA-256 dos fontes, refeito a cada `zig build`
fn buildInfo(b: *std.Build) *std.Build.Module {
    const io = b.graph.io;
    const root = b.build_root.handle.openDir(io, "..", .{}) catch @panic("sem a pasta da raiz");
    const zon = root.readFileAlloc(io, "build.zig.zon", b.allocator, .limited(64 * 1024)) catch "";
    const package_version = zonVersion(zon) orelse "0.0.0";
    const forced = b.option([]const u8, "versao", "a tag da versão publicada (o pacote passa; sem ela, o git describe)");
    var code: u8 = 0;
    const described = b.runAllowFail(&.{ "git", "-C", b.pathFromRoot(".."), "describe", "--tags", "--always", "--dirty" }, &code, .ignore) catch "";
    const options = b.addOptions();
    options.addOption([]const u8, "versao", package_version);
    options.addOption([]const u8, "tag", forced orelse std.mem.trim(u8, described, " \r\n"));
    options.addOption([]const u8, "fontes_sha256", &sourcesChecksum(b, root));
    return options.createModule();
}

/// o `.version = "..."` do build.zig.zon
fn zonVersion(zon: []const u8) ?[]const u8 {
    const key = ".version = \"";
    const start = (std.mem.indexOf(u8, zon, key) orelse return null) + key.len;
    const end = std.mem.indexOfScalarPos(u8, zon, start, '"') orelse return null;
    return zon[start..end];
}

/// SHA-256 (em hexadecimal) de todos os .zig e .zon de `source_folders`, na ordem dos caminhos: para cada arquivo
/// entra o caminho, um byte zero e o conteúdo. Fica de fora o que o build gera ou baixa (zig-out, zig-pkg, caches)
fn sourcesChecksum(b: *std.Build, root: std.Io.Dir) [64]u8 {
    const io = b.graph.io;
    var paths: std.ArrayList([]const u8) = .empty;
    for (source_folders) |folder| {
        var dir = root.openDir(io, folder, .{ .iterate = true }) catch continue;
        defer dir.close(io);
        var walker = dir.walkSelectively(b.allocator) catch continue;
        defer walker.deinit();
        while (walker.next(io) catch null) |entry| {
            if (entry.kind == .directory) {
                // o que o build gera ou baixa não é fonte
                if (std.mem.eql(u8, entry.basename, "zig-out") or std.mem.eql(u8, entry.basename, "zig-pkg") or
                    std.mem.eql(u8, entry.basename, ".zig-cache")) continue;
                walker.enter(io, entry) catch {};
                continue;
            }
            if (entry.kind != .file) continue;
            if (!std.mem.endsWith(u8, entry.basename, ".zig") and !std.mem.endsWith(u8, entry.basename, ".zon")) continue;
            const relative = b.fmt("{s}/{s}", .{ folder, entry.path });
            std.mem.replaceScalar(u8, @constCast(relative), '\\', '/');
            paths.append(b.allocator, relative) catch @panic("sem memória");
        }
    }
    std.mem.sort([]const u8, paths.items, {}, struct {
        fn less(_: void, left: []const u8, right: []const u8) bool {
            return std.mem.lessThan(u8, left, right);
        }
    }.less);
    var hasher: std.crypto.hash.sha2.Sha256 = .init(.{});
    for (paths.items) |path| {
        const content = root.readFileAlloc(io, path, b.allocator, .unlimited) catch continue;
        hasher.update(path);
        hasher.update(&.{0});
        hasher.update(content);
    }
    return std.fmt.bytesToHex(hasher.finalResult(), .lower);
}
