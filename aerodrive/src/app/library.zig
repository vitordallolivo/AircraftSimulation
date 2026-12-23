//! Biblioteca de aviões: os `.aero` (e os `.json` antigos) das pastas de exemplos e de "meus aviões" (os salvos pela
//! GUI), em ordem de nome, e os projetos da equipe (uma pasta por projeto, com o avião salvo na variante aberta). Pasta que não existe é pulada. Arquivos que são o MESMO avião e só
//! mudam o campo (decola da mesa, pousa na plataforma — escolhas do menu Voar) aparecem uma vez.
const std = @import("std");
const storage = @import("storage.zig");
const fz = @import("aircraft").fuzz;
const aero_file = @import("aircraft").aero_file;
const aircraft = @import("aircraft").aircraft;
const project_folder = @import("aircraft").project_folder;

/// as extensões de avião que a biblioteca mostra (o `.json` é o formato antigo)
const extensions = [_][]const u8{ aero_file.extension, ".json" };

/// a extensão de avião de `file` (`.aero` ou `.json`), ou null
fn aircraftExtension(file: []const u8) ?[]const u8 {
    for (extensions) |extension| if (std.ascii.endsWithIgnoreCase(file, extension)) return extension;
    return null;
}

pub const Group = enum {
    examples,
    mine,
    projects,

    pub fn label(g: Group) [:0]const u8 {
        return switch (g) {
            .examples => "Exemplos",
            .mine => "Meus aviões",
            .projects => "Projetos",
        };
    }
};

pub const Entry = struct {
    name: [:0]const u8, // nome do arquivo sem a extensão, com _ virando espaço (ou o nome do projeto)
    path: []const u8, // o arquivo, ou a pasta do projeto (`readAircraft` lê os dois)
    group: Group,
};

pub const max_entries = 256;

pub const Library = struct {
    arena: std.heap.ArenaAllocator,
    entries: []Entry = &.{},

    pub fn deinit(l: *Library) void {
        l.arena.deinit();
    }

    pub fn find(l: *const Library, path: []const u8) ?usize {
        for (l.entries, 0..) |e, i| if (std.mem.eql(u8, e.path, path)) return i;
        return null;
    }
};

/// os bytes do avião de `path`: o arquivo, ou o `.aero` montado a partir da pasta de um projeto da equipe
pub fn readAircraft(files: storage.Storage, io: std.Io, gpa: std.mem.Allocator, path: []const u8, max_bytes: usize) ![]u8 {
    if (aircraftExtension(path) == null) {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const memory = arena.allocator();
        if (project_folder.toAero(memory, io, path, try aero_file.isoNow(memory, io))) |bytes| return gpa.dupe(u8, bytes) else |_| {}
    }
    return files.read(gpa, path, max_bytes);
}

/// procura nas pastas (a primeira pasta de exemplos que existir, a de "meus aviões" e a dos projetos da equipe)
pub fn scan(files: storage.Storage, io: std.Io, gpa: std.mem.Allocator, examples: []const []const u8, mine: []const u8, projects: ?[]const u8) !Library {
    var lib: Library = .{ .arena = .init(gpa) };
    errdefer lib.deinit();
    const a = lib.arena.allocator();
    var list: std.ArrayList(Entry) = .empty;
    for (examples) |dir| {
        const before = list.items.len;
        try addDir(files, a, &list, dir, .examples);
        if (list.items.len > before) break; // a mesma pasta vista de dois lugares: só uma vez
    }
    try addDir(files, a, &list, mine, .mine);
    // o mesmo avião em dois arquivos (só o campo muda): fica o de nome mais curto
    var keep: std.ArrayList(Entry) = .empty;
    var prints: std.ArrayList(u64) = .empty;
    for (list.items) |e| {
        const bytes = files.read(gpa, e.path, 16 << 20) catch {
            try keep.append(a, e);
            try prints.append(a, 0);
            continue;
        };
        defer gpa.free(bytes);
        const fp = fingerprint(gpa, bytes) orelse 0;
        var dup = false;
        if (fp != 0) for (prints.items, 0..) |q, i| if (q == fp) {
            if (e.name.len < keep.items[i].name.len) keep.items[i] = e;
            dup = true;
            break;
        };
        if (!dup) {
            try keep.append(a, e);
            try prints.append(a, fp);
        }
    }
    if (projects) |folder| try addProjects(files, io, a, &keep, folder);
    lib.entries = keep.items;
    return lib;
}

/// impressão digital do avião: o avião sem o nome e sem o campo (airfield); null se não for avião
pub fn fingerprint(gpa: std.mem.Allocator, bytes: []const u8) ?u64 {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const aa = arena.allocator();
    var diagnosis: aircraft.Diag = .{};
    const text = if (aero_file.looksLike(bytes)) (aero_file.readDocument(aa, bytes, &diagnosis) catch return null).json else bytes;
    var v = std.json.parseFromSliceLeaky(std.json.Value, aa, text, .{}) catch return null;
    if (v != .object) return null;
    _ = v.object.orderedRemove("nome");
    if (v.object.getPtr("aeronave")) |ac| if (ac.* == .object) {
        _ = ac.object.orderedRemove("name");
        _ = ac.object.orderedRemove("airfield");
    };
    _ = v.object.orderedRemove("name");
    _ = v.object.orderedRemove("airfield");
    const txt = std.json.Stringify.valueAlloc(aa, v, .{}) catch return null;
    return std.hash.Wyhash.hash(1, txt) | 1;
}

fn addDir(files: storage.Storage, a: std.mem.Allocator, list: *std.ArrayList(Entry), dir_path: []const u8, g: Group) !void {
    var listing = files.list(a, dir_path) catch |err| return if (err == error.OutOfMemory) err else {};
    defer listing.deinit();
    const start = list.items.len;
    for (listing.entries) |e| {
        if (list.items.len >= max_entries) break;
        if (e.kind != .file) continue;
        const name = entryName(a, e.name) catch continue orelse continue;
        try list.append(a, .{ .name = name, .path = try std.fs.path.join(a, &.{ dir_path, e.name }), .group = g });
    }
    sortByName(list.items[start..]);
}

/// os projetos de `base` que já têm avião
fn addProjects(files: storage.Storage, io: std.Io, a: std.mem.Allocator, list: *std.ArrayList(Entry), base: []const u8) !void {
    var listing = files.list(a, base) catch |err| return if (err == error.OutOfMemory) err else {};
    defer listing.deinit();
    const start = list.items.len;
    for (listing.entries) |folder| {
        if (list.items.len >= max_entries) break;
        if (folder.kind != .folder) continue;
        const root = try std.fs.path.join(a, &.{ base, folder.name });
        const marker = project_folder.openMarker(a, io, root) catch continue;
        if (!project_folder.hasAircraft(io, root)) continue;
        const name = if (marker.nome.len > 0) marker.nome else folder.name;
        try list.append(a, .{ .name = try a.dupeZ(u8, name), .path = root, .group = .projects });
    }
    sortByName(list.items[start..]);
}

fn sortByName(entries: []Entry) void {
    std.mem.sort(Entry, entries, {}, struct {
        fn before(_: void, first: Entry, second: Entry) bool {
            return std.ascii.lessThanIgnoreCase(first.name, second.name);
        }
    }.before);
}

/// nome de arquivo para guardar um avião que veio de fora: só o nome (sem pastas), letras, números, espaço, ponto,
/// _ e -; termina em ".json" se veio um `.json` e em ".aero" no resto ("../x/Meu avião!.JSON" → "Meu avi_o_.json")
pub fn safeFileName(buf: *[96]u8, file_name: []const u8) []const u8 {
    const base = std.fs.path.basename(file_name);
    const found = aircraftExtension(base);
    const stem = if (found) |extension| base[0 .. base.len - extension.len] else base;
    const extension = if (found) |known| (if (std.mem.eql(u8, known, ".json")) ".json" else aero_file.extension) else aero_file.extension;
    var len: usize = 0;
    for (stem) |char| {
        if (len >= buf.len - extension.len) break;
        const keep = std.ascii.isAlphanumeric(char) or char == ' ' or char == '_' or char == '-' or (char == '.' and len > 0);
        buf[len] = if (keep) char else '_';
        len += 1;
    }
    if (len == 0) {
        @memcpy(buf[0..5], "aviao");
        len = 5;
    }
    @memcpy(buf[len .. len + extension.len], extension);
    return buf[0 .. len + extension.len];
}

/// "Asa_voadora.aero" → "Asa voadora"; outro tipo de arquivo → null
pub fn entryName(a: std.mem.Allocator, file: []const u8) !?[:0]u8 {
    const extension = aircraftExtension(file) orelse return null;
    if (file.len <= extension.len or file[0] == '.') return null;
    const stem = file[0 .. file.len - extension.len];
    const out = try a.allocSentinel(u8, stem.len, 0);
    for (stem, 0..) |c, i| out[i] = if (c == '_' or c == 0) ' ' else c;
    return out;
}

// ------------------------------------------------------------------ testes
const testing = std.testing;

test "acha os exemplos do repositório em ordem" {
    var disk: storage.DiskStorage = .{ .io = testing.io };
    var lib = try scan(disk.storage(), testing.io, testing.allocator, &.{ "../data/aircraft", "data/aircraft" }, "/nao/existe", null);
    defer lib.deinit();
    try testing.expect(lib.entries.len >= 3);
    for (lib.entries[1..], lib.entries[0 .. lib.entries.len - 1]) |b, a| try testing.expect(!std.ascii.lessThanIgnoreCase(b.name, a.name));
    try testing.expect(lib.find("../data/aircraft/Asa_voadora.aero") != null);
    // "decola da mesa, pousa na plataforma" é o Convencional: aparece uma vez só
    try testing.expect(lib.find("../data/aircraft/Convencional_original.aero") != null);
    try testing.expect(lib.find("../data/aircraft/Convencional_decola_da_mesa_pousa_na_plataforma.aero") == null);
}

test "os projetos da equipe aparecem na lista e abrem pela pasta" {
    var temporary = testing.tmpDir(.{ .iterate = true });
    defer temporary.cleanup();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const base = try temporary.dir.realPathFileAlloc(testing.io, ".", memory);
    const root = try std.fs.path.join(memory, &.{ base, "micro" });
    _ = try project_folder.fromAero(memory, testing.io, try project_folder.startingAero(memory, testing.io, "Avião da equipe"), root, .{ .id = "1", .nome = "Avião da equipe" });
    try temporary.dir.createDirPath(testing.io, "sem_aviao"); // uma pasta qualquer não vira projeto
    var disk: storage.DiskStorage = .{ .io = testing.io };
    var lib = try scan(disk.storage(), testing.io, testing.allocator, &.{}, "/nao/existe", base);
    defer lib.deinit();
    try testing.expectEqual(@as(usize, 1), lib.entries.len);
    try testing.expectEqualStrings("Avião da equipe", lib.entries[0].name);
    try testing.expectEqual(Group.projects, lib.entries[0].group);
    const bytes = try readAircraft(disk.storage(), testing.io, testing.allocator, lib.entries[0].path, 1 << 20);
    defer testing.allocator.free(bytes);
    var diagnosis: aircraft.Diag = .{};
    var loaded = try aircraft.parse(testing.allocator, bytes, &diagnosis);
    loaded.deinit();
}

test "impressão digital ignora nome e campo" {
    const a = "{\"nome\":\"A\",\"aeronave\":{\"name\":\"A\",\"x\":1,\"airfield\":{\"takeoff_from\":\"chão\"}}}";
    const b = "{\"nome\":\"B\",\"aeronave\":{\"name\":\"B\",\"x\":1,\"airfield\":{\"takeoff_from\":\"mesa\"}}}";
    const c = "{\"aeronave\":{\"x\":2}}";
    try testing.expectEqual(fingerprint(testing.allocator, a).?, fingerprint(testing.allocator, b).?);
    try testing.expect(fingerprint(testing.allocator, a).? != fingerprint(testing.allocator, c).?);
    try testing.expect(fingerprint(testing.allocator, "não é json") == null);
}

test "nome seguro para o avião que veio de fora" {
    var buf: [96]u8 = undefined;
    try testing.expectEqualStrings("Asa voadora.json", safeFileName(&buf, "Asa voadora.json"));
    try testing.expectEqualStrings("Meu avi__o_.json", safeFileName(&buf, "../x/Meu avião!.JSON"));
    try testing.expectEqualStrings("aviao.aero", safeFileName(&buf, ""));
    try testing.expectEqualStrings("_x.aero", safeFileName(&buf, ".x"));
    try testing.expectEqualStrings("Bimotor.aero", safeFileName(&buf, "/tmp/Bimotor.aero"));
}

fn fuzzSafeName(_: void, source: *fz.Src) anyerror!void {
    var input: [200]u8 = undefined;
    var buf: [96]u8 = undefined;
    const name = safeFileName(&buf, input[0..source.bytes(&input)]);
    try testing.expect(aircraftExtension(name) != null and name.len > 5 and name[0] != '.');
    for (name) |char| try testing.expect(char != '/' and char != '\\' and char != 0);
}

test "fuzz: nome seguro" {
    try fz.check({}, fuzzSafeName, .{});
}

fn fuzzName(_: void, src: *fz.Src) anyerror!void {
    var buf: [64]u8 = undefined;
    const n = src.bytes(&buf);
    if (src.boolean() and n + 5 <= buf.len) @memcpy(buf[n .. n + 5], ".json");
    const name = buf[0 .. if (n + 5 <= buf.len) n + 5 else n];
    const r = try entryName(testing.allocator, name);
    if (r) |s| {
        defer testing.allocator.free(s);
        try testing.expect(std.mem.indexOfScalar(u8, s, 0) == null and s.len + 5 == name.len);
    }
}

test "fuzz: nomes de arquivo" {
    try fz.check({}, fuzzName, .{});
}

fn fuzzPrint(_: void, src: *fz.Src) anyerror!void {
    var buf: [256]u8 = undefined;
    const n = src.bytes(&buf);
    if (src.boolean()) for (buf[0..n]) |*c| {
        c.* = "{}[]:,\"aeronvm 01"[c.* % 17];
    };
    _ = fingerprint(testing.allocator, buf[0..n]);
}

test "fuzz: impressão digital" {
    try fz.check({}, fuzzPrint, .{});
}
