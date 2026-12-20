//! O módulo `build_info` dos programas (o papel de um .h gerado): a versão do `build.zig.zon` da raiz, o `git describe`
//! e o SHA-256 dos fontes (`fontes_sha256`). Uma conta só para os quatro programas: cada `build.zig` chama
//! `@import("aerosim").build_info.module(b)` (o núcleo é a dependência "aerosim" de todos), então o mesmo código dá o
//! mesmo `fontes_sha256` em qualquer programa, e a sala compara por ele. `b` é o build do programa, uma pasta abaixo
//! da raiz.
const std = @import("std");

/// as pastas cujos fontes entram no `fontes_sha256` (os quatro programas e o núcleo), a partir da raiz
const source_folders = [_][]const u8{ "core", "gui", "aerosim", "aeroopt", "aerodrive", "launcher" };

/// o módulo `build_info` do programa de `b`: versão, `git describe` e o SHA-256 dos fontes, refeito a cada `zig build`
pub fn module(b: *std.Build) *std.Build.Module {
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
    options.addOption([]const u8, "nome", readableName(b.allocator, package_version, forced, std.mem.trim(u8, described, " \r\n")));
    options.addOption([]const u8, "fontes_sha256", &sourcesChecksum(b, root));
    return options.createModule();
}

/// o nome da versão para a tela: a tag de uma versão publicada (`v0.3.3`) ou, fora dela, a versão em andamento do
/// build.zig.zon com o commit (`0.3.4 em desenvolvimento (6592e02)`; "+ mudanças" com arquivos não commitados). O
/// `git describe` sozinho dava `v0.3.2-97-g6592e02`: a última tag alcançável e quantos commits depois dela
fn readableName(gpa: std.mem.Allocator, package_version: []const u8, forced: ?[]const u8, described: []const u8) []const u8 {
    if (forced) |tag| return tag;
    const dirty = std.mem.endsWith(u8, described, "-dirty");
    const plain = if (dirty) described[0 .. described.len - "-dirty".len] else described;
    // `vX.Y.Z-N-gHASH`: depois de uma tag; sem "-g", é a própria tag (ou só o hash, sem tag nenhuma)
    const hash = if (std.mem.lastIndexOf(u8, plain, "-g")) |cut| plain[cut + 2 ..] else if (std.mem.startsWith(u8, plain, "v") and !dirty) return plain else plain;
    return std.fmt.allocPrint(gpa, "{s} em desenvolvimento ({s}{s})", .{ package_version, hash, if (dirty) " + mudanças" else "" }) catch package_version;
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
