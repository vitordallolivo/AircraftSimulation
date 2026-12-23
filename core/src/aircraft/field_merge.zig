//! A junção campo a campo de dois ZON (o "Juntar" do braço Projetos): quando o git acusa conflito num arquivo do
//! projeto, lê as três versões (`:1:` a base, `:2:` a nossa, `:3:` a deles) e junta campo por campo. Só pergunta o
//! que mudou dos dois lados no mesmo campo, para valores diferentes; o resto entra sozinho.
//!
//! Uma lista (as seções da asa, as pernas da missão) é um valor só: mudou dos dois lados, é um conflito.
//!
//!     var result = try field_merge.merge3(memory, base, nosso, deles);   // result.merged, result.conflicts
//!     try field_merge.choose(memory, &result.merged, result.conflicts[0].path, result.conflicts[0].theirs);
//!     const texto = try field_merge.toZon(memory, result.merged);
const std = @import("std");
const core = @import("aerosim");

const zon_json = core.zon_json;
const Value = std.json.Value;

/// um campo que mudou dos dois lados
pub const Conflict = struct {
    /// o caminho do campo (`surfaces.0.chord`, `requisitos.massa`)
    path: []const u8,
    /// os três valores (nulo: o campo não existia daquele lado)
    base: ?Value,
    ours: ?Value,
    theirs: ?Value,
};

/// a junção: o resultado (nos conflitos, o nosso valor) e o que ficou para escolher
pub const Result = struct { merged: Value, conflicts: []const Conflict };

/// junta os textos ZON das três versões
pub fn mergeText(memory: std.mem.Allocator, base: []const u8, ours: []const u8, theirs: []const u8) !Result {
    return merge3(memory, try zon_json.read(memory, base), try zon_json.read(memory, ours), try zon_json.read(memory, theirs));
}

/// junta três árvores campo a campo
pub fn merge3(memory: std.mem.Allocator, base: Value, ours: Value, theirs: Value) !Result {
    var conflicts: std.ArrayList(Conflict) = .empty;
    const merged = (try mergeValue(memory, "", base, ours, theirs, &conflicts)) orelse Value.null;
    return .{ .merged = merged, .conflicts = conflicts.items };
}

fn mergeValue(memory: std.mem.Allocator, path: []const u8, base: ?Value, ours: ?Value, theirs: ?Value, conflicts: *std.ArrayList(Conflict)) error{OutOfMemory}!?Value {
    if (same(ours, theirs)) return ours;
    if (same(base, ours)) return theirs; // só eles mudaram
    if (same(base, theirs)) return ours; // só nós mudamos
    // os dois mudaram: objetos se juntam campo por campo; o resto é conflito
    if (isObject(ours) and isObject(theirs) and (base == null or isObject(base))) {
        var out: std.json.ObjectMap = .empty;
        const empty: std.json.ObjectMap = .empty;
        const base_map = if (base) |value| value.object else empty;
        const ours_map = ours.?.object;
        const theirs_map = theirs.?.object;
        // a ordem: a nossa, depois o que só eles têm
        for (ours_map.keys()) |key| {
            const child = try joinPath(memory, path, key);
            if (try mergeValue(memory, child, base_map.get(key), ours_map.get(key), theirs_map.get(key), conflicts)) |value| try out.put(memory, key, value);
        }
        for (theirs_map.keys()) |key| {
            if (ours_map.contains(key)) continue;
            const child = try joinPath(memory, path, key);
            if (try mergeValue(memory, child, base_map.get(key), null, theirs_map.get(key), conflicts)) |value| try out.put(memory, key, value);
        }
        return .{ .object = out };
    }
    try conflicts.append(memory, .{ .path = path, .base = base, .ours = ours, .theirs = theirs });
    return ours;
}

/// quem vale num campo que mudou dos dois lados
pub const Winner = enum { existing, after };

/// leva para `existing` o que mudou de `before` para `after`; o que não mudou fica como está em `existing`, e onde os dois
/// mexeram vale o lado `winner`. Uma lista de itens com `name` (as asas, os motores) anda item por item: o que só `existing` tem
/// fica, e o que ele tirou não volta
pub fn follow(memory: std.mem.Allocator, before: ?Value, existing: ?Value, after: ?Value, winner: Winner) error{OutOfMemory}!?Value {
    if (same(before, after)) return existing;
    if (same(before, existing)) return after;
    const old = before orelse Value.null;
    const mine = existing orelse return after;
    const new = after orelse return if (winner == .existing) mine else null;
    if (mine == .object and new == .object) {
        var out: std.json.ObjectMap = .empty;
        const old_map: std.json.ObjectMap = if (old == .object) old.object else .empty;
        for (mine.object.keys(), mine.object.values()) |key, value| {
            if (try follow(memory, old_map.get(key), value, new.object.get(key), winner)) |kept| try out.put(memory, key, kept);
        }
        for (new.object.keys(), new.object.values()) |key, value| {
            if (mine.object.contains(key)) continue;
            if (try follow(memory, old_map.get(key), null, value, winner)) |kept| try out.put(memory, key, kept);
        }
        return .{ .object = out };
    }
    if (mine == .array and new == .array) {
        const old_items: []const Value = if (old == .array) old.array.items else &.{};
        const mine_items = mine.array.items;
        const new_items = new.array.items;
        var out = std.json.Array.init(memory);
        if (named(old_items) and named(mine_items) and named(new_items)) {
            for (mine_items, 0..) |item, index| {
                const source = partner(mine_items, index, old_items);
                const target = if (source) |from| partner(old_items, from, new_items) else find(new_items, nameOf(item).?);
                if (target) |to| {
                    if (try follow(memory, if (source) |from| old_items[from] else null, item, new_items[to], winner)) |kept| try out.append(kept);
                } else if (source == null) try out.append(item);
            }
            for (new_items) |item| {
                const name = nameOf(item).?;
                if (find(mine_items, name) == null and find(old_items, name) == null) try out.append(item);
            }
            return .{ .array = out };
        }
        if (old_items.len == mine_items.len and new_items.len == mine_items.len) {
            for (old_items, mine_items, new_items) |was, item, now| try out.append((try follow(memory, was, item, now, winner)) orelse now);
            return .{ .array = out };
        }
    }
    return if (winner == .existing) mine else new;
}

/// todos os itens são objetos com `name`
fn named(items: []const Value) bool {
    for (items) |item| if (nameOf(item) == null) return false;
    return true;
}

fn nameOf(item: Value) ?[]const u8 {
    if (item != .object) return null;
    const name = item.object.get("name") orelse return null;
    return if (name == .string) name.string else null;
}

fn find(items: []const Value, name: []const u8) ?usize {
    for (items, 0..) |item, index| if (std.mem.eql(u8, nameOf(item).?, name)) return index;
    return null;
}

/// o par de `items[index]` na outra lista: o do mesmo nome ou, se ele mudou de nome, o da mesma posição que ficou sem par
fn partner(items: []const Value, index: usize, others: []const Value) ?usize {
    if (find(others, nameOf(items[index]).?)) |same_name| return same_name;
    if (items.len != others.len) return null;
    return if (find(items, nameOf(others[index]).?) == null) index else null;
}

test "levar uma mudança para o avião já mexido: o que é dele fica, o que tirou não volta" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const before = try zon_json.read(memory, ".{ .span = 2.0, .body = .{ .length = 1.0, .stations = .{} }, .motors = .{ .{ .name = \"m1\", .x = 0.5, .Kv = 300.0 }, .{ .name = \"m2\", .x = 0.1, .Kv = 300.0 } } }");
    const existing = try zon_json.read(memory, ".{ .span = 2.0, .body = .{ .length = 1.0, .stations = .{ 1.0, 2.0 } }, .motors = .{ .{ .name = \"m1\", .x = 0.7, .Kv = 300.0 }, .{ .name = \"meu\", .x = 0.9, .Kv = 500.0 }, .{ .name = \"outro\", .x = 0.2, .Kv = 1.0 } } }");
    const after = try zon_json.read(memory, ".{ .span = 2.4, .body = .{ .length = 1.2, .stations = .{} }, .motors = .{ .{ .name = \"m1\", .x = 0.5, .Kv = 400.0 }, .{ .name = \"m2\", .x = 0.1, .Kv = 400.0 }, .{ .name = \"m3\", .x = 0.0, .Kv = 400.0 } } }");
    const expected = try zon_json.read(memory, ".{ .span = 2.4, .body = .{ .length = 1.2, .stations = .{ 1.0, 2.0 } }, .motors = .{ .{ .name = \"m1\", .x = 0.7, .Kv = 400.0 }, .{ .name = \"meu\", .x = 0.9, .Kv = 500.0 }, .{ .name = \"outro\", .x = 0.2, .Kv = 1.0 }, .{ .name = \"m3\", .x = 0.0, .Kv = 400.0 } } }");
    try std.testing.expect(same(expected, try follow(memory, before, existing, after, .after)));
    // só mudou de nome: a mudança continua chegando nele
    const renamed = try follow(memory, try zon_json.read(memory, ".{ .{ .name = \"asa\", .c = 1.0 } }"), try zon_json.read(memory, ".{ .{ .name = \"minha\", .c = 1.0 } }"), try zon_json.read(memory, ".{ .{ .name = \"asa\", .c = 2.0 } }"), .after);
    try std.testing.expect(same(try zon_json.read(memory, ".{ .{ .name = \"minha\", .c = 2.0 } }"), renamed));
    // mexido dos dois lados: vale o lado pedido
    const one: Value = .{ .integer = 1 };
    const two: Value = .{ .integer = 2 };
    const three: Value = .{ .integer = 3 };
    try std.testing.expect(same(two, try follow(memory, one, two, three, .existing)));
    try std.testing.expect(same(three, try follow(memory, one, two, three, .after)));
}

fn isObject(value: ?Value) bool {
    return if (value) |inner| inner == .object else false;
}

fn joinPath(memory: std.mem.Allocator, path: []const u8, key: []const u8) ![]const u8 {
    if (path.len == 0) return memory.dupe(u8, key);
    return std.fmt.allocPrint(memory, "{s}.{s}", .{ path, key });
}

/// dois valores iguais (nulo = o campo não existe)
pub fn same(left: ?Value, right: ?Value) bool {
    const a = left orelse return right == null;
    const b = right orelse return false;
    return equal(a, b);
}

fn equal(a: Value, b: Value) bool {
    switch (a) {
        .null => return b == .null,
        .bool => |flag| return b == .bool and b.bool == flag,
        .integer, .float, .number_string => {
            const left = number(a) orelse return false;
            const right = number(b) orelse return false;
            return left == right;
        },
        .string => |text| return b == .string and std.mem.eql(u8, text, b.string),
        .array => |list| {
            if (b != .array or b.array.items.len != list.items.len) return false;
            for (list.items, b.array.items) |item, other| if (!equal(item, other)) return false;
            return true;
        },
        .object => |map| {
            if (b != .object or b.object.count() != map.count()) return false;
            var iterator = map.iterator();
            while (iterator.next()) |entry| {
                const other = b.object.get(entry.key_ptr.*) orelse return false;
                if (!equal(entry.value_ptr.*, other)) return false;
            }
            return true;
        },
    }
}

fn number(value: Value) ?f64 {
    return switch (value) {
        .integer => |whole| @floatFromInt(whole),
        .float => |real| real,
        .number_string => |text| std.fmt.parseFloat(f64, text) catch null,
        else => null,
    };
}

/// um campo que mudou de uma versão para a outra (o painel de uma variante: "campo · principal · aqui")
pub const Change = struct { path: []const u8, before: ?Value, after: ?Value };

/// os campos que mudaram de `before` para `after` (textos ZON); nas listas do mesmo tamanho, item por item (com o
/// `name` do item no caminho, quando ele tem: `surfaces.EH.area`)
pub fn diffText(memory: std.mem.Allocator, before: []const u8, after: []const u8) ![]const Change {
    var changes: std.ArrayList(Change) = .empty;
    try diffValue(memory, "", try zon_json.read(memory, before), try zon_json.read(memory, after), &changes);
    return changes.items;
}

/// o mesmo, de dois textos JSON (o avião já lido, com os valores padrão escritos: um campo que só passou a existir no
/// arquivo não é mudança)
pub fn diffJson(memory: std.mem.Allocator, before: []const u8, after: []const u8) ![]const Change {
    var changes: std.ArrayList(Change) = .empty;
    const options: std.json.ParseOptions = .{ .allocate = .alloc_always };
    try diffValue(memory, "", try std.json.parseFromSliceLeaky(Value, memory, before, options), try std.json.parseFromSliceLeaky(Value, memory, after, options), &changes);
    return changes.items;
}

fn diffValue(memory: std.mem.Allocator, path: []const u8, before: ?Value, after: ?Value, changes: *std.ArrayList(Change)) error{OutOfMemory}!void {
    if (same(before, after)) return;
    if (isObject(before) and isObject(after)) {
        const before_map = before.?.object;
        const after_map = after.?.object;
        for (before_map.keys()) |key| try diffValue(memory, try joinPath(memory, path, key), before_map.get(key), after_map.get(key), changes);
        for (after_map.keys()) |key| {
            if (before_map.contains(key)) continue;
            try diffValue(memory, try joinPath(memory, path, key), null, after_map.get(key), changes);
        }
        return;
    }
    if (before != null and after != null and before.? == .array and after.? == .array and before.?.array.items.len == after.?.array.items.len) {
        for (before.?.array.items, after.?.array.items, 0..) |left, right, index| {
            var label: []const u8 = try std.fmt.allocPrint(memory, "{d}", .{index});
            if (right == .object) if (right.object.get("name")) |name| if (name == .string) {
                label = name.string;
            };
            try diffValue(memory, try joinPath(memory, path, label), left, right, changes);
        }
        return;
    }
    try changes.append(memory, .{ .path = path, .before = before, .after = after });
}

/// escolhe o valor de um campo em conflito (`value` nulo: tira o campo)
pub fn choose(memory: std.mem.Allocator, root: *Value, path: []const u8, value: ?Value) !void {
    if (path.len == 0) {
        root.* = value orelse .null;
        return;
    }
    var node = root;
    var pieces = std.mem.splitScalar(u8, path, '.');
    var key = pieces.next().?;
    while (pieces.next()) |next| {
        if (node.* != .object) return error.BadPath;
        node = node.object.getPtr(key) orelse return error.BadPath;
        key = next;
    }
    if (node.* != .object) return error.BadPath;
    if (value) |chosen| try node.object.put(memory, key, chosen) else _ = node.object.orderedRemove(key);
}

/// o resultado de volta em ZON (como o núcleo escreve)
pub fn toZon(memory: std.mem.Allocator, value: Value) ![]const u8 {
    return zon_json.toZon(memory, value);
}

/// o valor de um lado em texto curto, para a tabela do Juntar ("—" quando não existe)
pub fn valueText(memory: std.mem.Allocator, value: ?Value) ![]const u8 {
    const inner = value orelse return "—";
    return switch (inner) {
        .string => |text| text,
        .object, .array => std.json.Stringify.valueAlloc(memory, inner, .{}),
        else => std.json.Stringify.valueAlloc(memory, inner, .{}),
    };
}

test "junta o que mudou de um lado só e acusa o que mudou dos dois" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const base = ".{ .massa = 3.0, .corda = 0.4, .nome = \"asa\", .perfil = .{ .nome = \"NACA 2412\", .cl_max = 1.6 } }";
    const ours = ".{ .massa = 3.2, .corda = 0.4, .nome = \"asa\", .perfil = .{ .nome = \"NACA 2412\", .cl_max = 1.7 } }";
    const theirs = ".{ .massa = 3.0, .corda = 0.45, .nome = \"asa\", .perfil = .{ .nome = \"NACA 2412\", .cl_max = 1.8 }, .novo = true }";
    var result = try mergeText(memory, base, ours, theirs);
    try std.testing.expectEqual(@as(usize, 1), result.conflicts.len);
    try std.testing.expectEqualStrings("perfil.cl_max", result.conflicts[0].path);
    const merged = result.merged.object;
    try std.testing.expectEqual(@as(f64, 3.2), number(merged.get("massa").?).?); // só nós
    try std.testing.expectEqual(@as(f64, 0.45), number(merged.get("corda").?).?); // só eles
    try std.testing.expect(merged.get("novo").?.bool); // campo novo deles
    try choose(memory, &result.merged, "perfil.cl_max", result.conflicts[0].theirs);
    try std.testing.expectEqual(@as(f64, 1.8), number(result.merged.object.get("perfil").?.object.get("cl_max").?).?);
    const text = try toZon(memory, result.merged);
    try std.testing.expect(std.mem.indexOf(u8, text, ".cl_max = 1.8") != null);
}

test "listas mudadas dos dois lados são um conflito só; iguais dos dois lados não" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const conflicting = try mergeText(memory, ".{ .xs = .{ 1.0, 2.0 } }", ".{ .xs = .{ 1.0, 3.0 } }", ".{ .xs = .{ 1.0, 4.0 } }");
    try std.testing.expectEqual(@as(usize, 1), conflicting.conflicts.len);
    const agreeing = try mergeText(memory, ".{ .xs = .{ 1.0, 2.0 } }", ".{ .xs = .{ 1.0, 3.0 } }", ".{ .xs = .{ 1.0, 3.0 } }");
    try std.testing.expectEqual(@as(usize, 0), agreeing.conflicts.len);
}
