//! O avião do aerosim como elemento da sala: o texto `.json` do avião é visto como uma lista de folhas (cada número,
//! sim/não ou texto curto, com o caminho até ele, como `surfaces[0].span`). Duas folhas iguais não dão mudança; uma
//! folha diferente dá "caminho: antes → depois". É assim que a sala compartilha uma variante sem saber o que é uma
//! asa: quem mexe manda as folhas que mudaram, e quem recebe grava cada folha na árvore do próprio avião.
//!
//! O que não vira folha (e portanto não é compartilhado ao vivo): `null`, listas e objetos vazios, textos com mais de
//! `room.changes.max_text` bytes (as coordenadas de um perfil, por exemplo, que o arquivo só aponta com `path`) e
//! caminhos com mais de `room.changes.max_field` bytes. `Stats.skipped` conta o que ficou de fora.
const std = @import("std");
const room = @import("aerosim").room;

const Value = room.Value;
const max_path = room.changes.max_field;

/// o que o percurso deixou de fora e o que emitiu
pub const Stats = struct {
    leaves: usize = 0,
    skipped: usize = 0,
};

/// o valor da sala que corresponde a uma folha, ou nulo se o nó não é uma folha compartilhável
pub fn leaf(node: ?std.json.Value) ?Value {
    const value = node orelse return null;
    return switch (value) {
        .integer => |integer| .{ .integer = integer },
        .float => |float| .{ .number = float },
        .number_string => |text| .{ .number = std.fmt.parseFloat(f64, text) catch return null },
        .bool => |flag| .{ .flag = flag },
        .string => |text| room.changes.Value.fromText(text) catch null,
        else => null,
    };
}

/// verdadeiro se o texto serve de nome de campo (sem os caracteres do caminho)
fn plainKey(key: []const u8) bool {
    if (key.len == 0) return false;
    return std.mem.indexOfAny(u8, key, ".[]") == null;
}

/// um caminho em construção: o texto cabe em `max_path` bytes
const Path = struct {
    buffer: [max_path]u8 = undefined,
    length: usize = 0,

    fn text(path: *const Path) []const u8 {
        return path.buffer[0..path.length];
    }

    /// acrescenta `.chave` (ou `chave`, no começo); devolve o tamanho de antes para voltar com `restore`, ou nulo se
    /// não cabe
    fn pushKey(path: *Path, key: []const u8) ?usize {
        if (!plainKey(key)) return null;
        const before = path.length;
        const dot: usize = if (before > 0) 1 else 0;
        if (before + dot + key.len > max_path) return null;
        if (dot == 1) path.buffer[before] = '.';
        @memcpy(path.buffer[before + dot ..][0..key.len], key);
        path.length = before + dot + key.len;
        return before;
    }

    /// acrescenta `[i]`
    fn pushIndex(path: *Path, index: usize) ?usize {
        var digits: [24]u8 = undefined;
        const text_index = std.fmt.bufPrint(&digits, "[{d}]", .{index}) catch return null;
        const before = path.length;
        if (before + text_index.len > max_path) return null;
        @memcpy(path.buffer[before..][0..text_index.len], text_index);
        path.length = before + text_index.len;
        return before;
    }

    fn restore(path: *Path, length: usize) void {
        path.length = length;
    }
};

/// percorre as folhas de `node` e chama `visit(context, caminho, valor)` para cada uma
pub fn forEachLeaf(node: std.json.Value, context: anytype, comptime visit: fn (@TypeOf(context), []const u8, Value) void) Stats {
    var stats: Stats = .{};
    var path: Path = .{};
    walkLeaves(node, &path, context, visit, &stats);
    return stats;
}

fn walkLeaves(node: std.json.Value, path: *Path, context: anytype, comptime visit: fn (@TypeOf(context), []const u8, Value) void, stats: *Stats) void {
    switch (node) {
        .object => |object| {
            var iterator = object.iterator();
            while (iterator.next()) |entry| {
                const before = path.pushKey(entry.key_ptr.*) orelse {
                    stats.skipped += 1;
                    continue;
                };
                walkLeaves(entry.value_ptr.*, path, context, visit, stats);
                path.restore(before);
            }
        },
        .array => |array| for (array.items, 0..) |item, index| {
            const before = path.pushIndex(index) orelse {
                stats.skipped += 1;
                continue;
            };
            walkLeaves(item, path, context, visit, stats);
            path.restore(before);
        },
        else => if (leaf(node)) |value| {
            stats.leaves += 1;
            visit(context, path.text(), value);
        } else {
            if (node != .null) stats.skipped += 1;
        },
    }
}

/// compara `before` e `after` e chama `emit(context, caminho, antes, depois)` para cada folha que mudou, apareceu
/// (antes `.none`) ou sumiu (depois `.none`)
pub fn diff(before: std.json.Value, after: std.json.Value, context: anytype, comptime emit: fn (@TypeOf(context), []const u8, Value, Value) void) Stats {
    var stats: Stats = .{};
    var path: Path = .{};
    walkDiff(before, after, &path, context, emit, &stats);
    return stats;
}

fn walkDiff(a: ?std.json.Value, b: ?std.json.Value, path: *Path, context: anytype, comptime emit: fn (@TypeOf(context), []const u8, Value, Value) void, stats: *Stats) void {
    const leaf_a = leaf(a);
    const leaf_b = leaf(b);
    if (leaf_a != null or leaf_b != null) {
        const value_a = leaf_a orelse .none;
        const value_b = leaf_b orelse .none;
        if (!value_a.eql(value_b)) {
            stats.leaves += 1;
            emit(context, path.text(), value_a, value_b);
        }
    }
    // os filhos: a união das chaves (ou dos índices) dos dois lados
    const object_a: ?std.json.ObjectMap = if (a) |value| (if (value == .object) value.object else null) else null;
    const object_b: ?std.json.ObjectMap = if (b) |value| (if (value == .object) value.object else null) else null;
    if (object_a != null or object_b != null) {
        if (object_a) |object| {
            var iterator = object.iterator();
            while (iterator.next()) |entry| {
                const mark = path.pushKey(entry.key_ptr.*) orelse {
                    stats.skipped += 1;
                    continue;
                };
                walkDiff(entry.value_ptr.*, if (object_b) |other| other.get(entry.key_ptr.*) else null, path, context, emit, stats);
                path.restore(mark);
            }
        }
        if (object_b) |object| {
            var iterator = object.iterator();
            while (iterator.next()) |entry| {
                if (object_a != null and object_a.?.contains(entry.key_ptr.*)) continue; // já visto acima
                const mark = path.pushKey(entry.key_ptr.*) orelse {
                    stats.skipped += 1;
                    continue;
                };
                walkDiff(null, entry.value_ptr.*, path, context, emit, stats);
                path.restore(mark);
            }
        }
    }
    const array_a: ?std.json.Array = if (a) |value| (if (value == .array) value.array else null) else null;
    const array_b: ?std.json.Array = if (b) |value| (if (value == .array) value.array else null) else null;
    if (array_a != null or array_b != null) {
        const length_a = if (array_a) |array| array.items.len else 0;
        const length_b = if (array_b) |array| array.items.len else 0;
        for (0..@max(length_a, length_b)) |index| {
            const mark = path.pushIndex(index) orelse {
                stats.skipped += 1;
                continue;
            };
            walkDiff(
                if (index < length_a) array_a.?.items[index] else null,
                if (index < length_b) array_b.?.items[index] else null,
                path,
                context,
                emit,
                stats,
            );
            path.restore(mark);
        }
    }
}

pub const ReadError = error{NotFound};

/// a folha em `path` (nulo se não existe ou não é uma folha compartilhável)
pub fn read(document: std.json.Value, path: []const u8) ?Value {
    var node = document;
    var tokens = Tokens.init(path);
    while (tokens.next()) |token| {
        switch (token) {
            .key => |key| {
                if (node != .object) return null;
                node = node.object.get(key) orelse return null;
            },
            .index => |index| {
                if (node != .array or index >= node.array.items.len) return null;
                node = node.array.items[index];
            },
        }
    }
    return leaf(node);
}

/// grava `value` na folha `path`, criando objetos e listas que faltem; `.none` apaga a folha (numa lista, só se for
/// a última; no meio ela vira `null`, para os índices dos outros não andarem)
pub fn write(allocator: std.mem.Allocator, document: *std.json.Value, path: []const u8, value: Value) !void {
    var node: *std.json.Value = document;
    var tokens = Tokens.init(path);
    var token = tokens.next() orelse return error.BadPath;
    while (true) {
        const following = tokens.next();
        const is_last = following == null;
        switch (token) {
            .key => |key| {
                if (node.* != .object) {
                    if (value == .none) return;
                    node.* = .{ .object = .empty };
                }
                if (is_last) {
                    if (value == .none) {
                        _ = node.object.orderedRemove(key);
                    } else {
                        const owned = try allocator.dupe(u8, key);
                        try node.object.put(allocator, owned, try toJson(allocator, value));
                    }
                    return;
                }
                if (node.object.getPtr(key) == null) {
                    if (value == .none) return;
                    const owned = try allocator.dupe(u8, key);
                    try node.object.put(allocator, owned, .null);
                }
                node = node.object.getPtr(key).?;
            },
            .index => |index| {
                if (node.* != .array) {
                    if (value == .none) return;
                    node.* = .{ .array = std.json.Array.init(allocator) };
                }
                if (is_last) {
                    if (value == .none) {
                        if (index + 1 == node.array.items.len) _ = node.array.pop() else if (index < node.array.items.len) node.array.items[index] = .null;
                        return;
                    }
                    while (node.array.items.len <= index) try node.array.append(.null);
                    node.array.items[index] = try toJson(allocator, value);
                    return;
                }
                if (index >= node.array.items.len) {
                    if (value == .none) return;
                    while (node.array.items.len <= index) try node.array.append(.null);
                }
                node = &node.array.items[index];
            },
        }
        token = following.?;
    }
}

fn toJson(allocator: std.mem.Allocator, value: Value) !std.json.Value {
    return switch (value) {
        .none => .null,
        .number => |number| .{ .float = number },
        .integer => |integer| .{ .integer = integer },
        .flag => |flag| .{ .bool = flag },
        .text => |text| .{ .string = try allocator.dupe(u8, text.slice()) },
    };
}

const Token = union(enum) { key: []const u8, index: usize };

/// os pedaços de um caminho: `a.b[2].c` → a, b, [2], c
const Tokens = struct {
    rest: []const u8,

    fn init(path: []const u8) Tokens {
        return .{ .rest = path };
    }

    fn next(tokens: *Tokens) ?Token {
        if (tokens.rest.len == 0) return null;
        if (tokens.rest[0] == '.') tokens.rest = tokens.rest[1..];
        if (tokens.rest.len == 0) return null;
        if (tokens.rest[0] == '[') {
            const close = std.mem.indexOfScalar(u8, tokens.rest, ']') orelse return null;
            const index = std.fmt.parseInt(usize, tokens.rest[1..close], 10) catch return null;
            tokens.rest = tokens.rest[close + 1 ..];
            return .{ .index = index };
        }
        const end = std.mem.indexOfAny(u8, tokens.rest, ".[") orelse tokens.rest.len;
        const key = tokens.rest[0..end];
        tokens.rest = tokens.rest[end..];
        return .{ .key = key };
    }
};

fn textOf(value: Value, buffer: []u8) []const u8 {
    var writer: std.Io.Writer = .fixed(buffer);
    room.changes.formatValue(value, &writer) catch {};
    return writer.buffered();
}

const Collect = struct {
    lines: [16][96]u8 = undefined,
    length: [16]usize = @splat(0),
    count: usize = 0,

    fn emit(collect: *Collect, path: []const u8, before: Value, after: Value) void {
        var before_buffer: [32]u8 = undefined;
        var after_buffer: [32]u8 = undefined;
        const text = std.fmt.bufPrint(&collect.lines[collect.count], "{s}: {s} → {s}", .{ path, textOf(before, &before_buffer), textOf(after, &after_buffer) }) catch return;
        collect.length[collect.count] = text.len;
        collect.count += 1;
    }

    fn line(collect: *const Collect, index: usize) []const u8 {
        return collect.lines[index][0..collect.length[index]];
    }
};

test "diff: só as folhas que mudaram, com o caminho; aparecer e sumir" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const before = try std.json.parseFromSliceLeaky(std.json.Value, memory,
        \\{"name":"A","surfaces":[{"span":1.5,"chord":0.3,"flap":true},{"span":0.6}],"mass":2}
    , .{});
    const after = try std.json.parseFromSliceLeaky(std.json.Value, memory,
        \\{"name":"A","surfaces":[{"span":1.62,"chord":0.3,"flap":true},{"span":0.6},{"span":0.2}],"mass":2,"note":"novo"}
    , .{});
    var collect: Collect = .{};
    const stats = diff(before, after, &collect, Collect.emit);
    try std.testing.expectEqual(@as(usize, 3), collect.count);
    try std.testing.expectEqual(@as(usize, 3), stats.leaves);
    try std.testing.expectEqualStrings("surfaces[0].span: 1,5 → 1,62", collect.line(0));
    try std.testing.expectEqualStrings("surfaces[2].span: — → 0,2", collect.line(1));
    try std.testing.expectEqualStrings("note: — → novo", collect.line(2));

    // sem mudança, nada
    var none: Collect = .{};
    _ = diff(before, before, &none, Collect.emit);
    try std.testing.expectEqual(@as(usize, 0), none.count);
}

test "ler e gravar uma folha; criar o que falta; apagar" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    var document = try std.json.parseFromSliceLeaky(std.json.Value, memory,
        \\{"surfaces":[{"span":1.5},{"span":0.6}],"mass":2}
    , .{});
    try std.testing.expect(read(document, "surfaces[1].span").?.eql(.{ .number = 0.6 }));
    try std.testing.expect(read(document, "surfaces[5].span") == null);

    try write(memory, &document, "surfaces[0].span", .{ .number = 1.62 });
    try std.testing.expect(read(document, "surfaces[0].span").?.eql(.{ .number = 1.62 }));
    try write(memory, &document, "surfaces[2].span", .{ .number = 0.2 }); // a asa nova nasce
    try std.testing.expectEqual(@as(usize, 3), document.object.get("surfaces").?.array.items.len);
    try write(memory, &document, "motor.power", .{ .integer = 300 }); // um objeto novo
    try std.testing.expect(read(document, "motor.power").?.eql(.{ .integer = 300 }));
    try write(memory, &document, "mass", .none);
    try std.testing.expect(read(document, "mass") == null);
    try write(memory, &document, "surfaces[2].span", .none);
    try write(memory, &document, "surfaces[2]", .none); // a última some da lista
    try std.testing.expectEqual(@as(usize, 2), document.object.get("surfaces").?.array.items.len);

    // ida e volta: o que o diff emite, gravado na árvore de antes, dá a árvore de depois
    const target = try std.json.parseFromSliceLeaky(std.json.Value, memory,
        \\{"surfaces":[{"span":9},{"span":0.6},{"span":0.2,"flap":true}],"motor":{"power":250},"name":"B"}
    , .{});
    const Apply = struct {
        memory: std.mem.Allocator,
        document: *std.json.Value,
        fn emit(apply: @This(), path: []const u8, _: Value, after: Value) void {
            write(apply.memory, apply.document, path, after) catch unreachable;
        }
    };
    _ = diff(document, target, Apply{ .memory = memory, .document = &document }, Apply.emit);
    var again: Collect = .{};
    _ = diff(document, target, &again, Collect.emit);
    try std.testing.expectEqual(@as(usize, 0), again.count);
}

test "o que não é folha fica de fora e é contado" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const long = "x" ** (room.changes.max_text + 1);
    const text = try std.fmt.allocPrint(memory, "{{\"a\":1,\"b\":null,\"c.d\":2,\"e\":\"{s}\",\"f\":[]}}", .{long});
    const document = try std.json.parseFromSliceLeaky(std.json.Value, memory, text, .{});
    const Count = struct {
        total: usize = 0,
        fn visit(count: *@This(), _: []const u8, _: Value) void {
            count.total += 1;
        }
    };
    var count: Count = .{};
    const stats = forEachLeaf(document, &count, Count.visit);
    try std.testing.expectEqual(@as(usize, 1), count.total); // só o "a"
    try std.testing.expectEqual(@as(usize, 2), stats.skipped); // "c.d" e o texto longo
}
