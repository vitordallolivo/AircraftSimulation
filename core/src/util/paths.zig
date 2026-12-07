//! Qualquer número dentro de um struct, pelo caminho: `stall_speed`, `plane.fuselage.length`,
//! `plane.surfaces.wing.span`, `plane.propulsion.0.prop.diameter`... O catálogo não é escrito à mão: ele anda
//! pelos tipos na compilação (`@typeInfo`), então um campo novo aparece sozinho para quem usa (a pontuação do
//! aeroopt, os blocos de conta da interface).
//!
//! Um caminho é uma lista de segmentos separados por ponto. Num struct, o segmento é o nome do campo; numa lista,
//! é o índice (`surfaces.0`) ou, se os itens têm `role` ou `name`, o primeiro com esse papel ou nome
//! (`surfaces.htail`, `surfaces.EH`); num vetor de 3, `x`, `y` ou `z`. Números (`f64`, inteiros) e sim/não (1 ou 0)
//! são folhas; um opcional vazio dá NaN; textos, enums e uniões ficam de fora.
const std = @import("std");

/// um número do struct, com o caminho
pub const Entry = struct { path: []const u8, value: f64 };

/// o catálogo dos números de `Root`
pub fn Catalog(comptime Root: type) type {
    return struct {
        /// o número no caminho `path` (null: o caminho não existe neste valor)
        pub fn lookup(root: *const Root, path: []const u8) ?f64 {
            return find(Root, root, path);
        }

        /// verdadeiro se o caminho pode existir (confere os nomes dos campos; índices e papéis só no valor de verdade)
        pub fn valid(path: []const u8) bool {
            return validIn(Root, path, 0);
        }

        /// todos os números (as listas pelo índice)
        pub fn list(memory: std.mem.Allocator, root: *const Root) ![]Entry {
            var out: std.ArrayList(Entry) = .empty;
            try walk(Root, root, memory, "", &out);
            return out.items;
        }
    };
}

fn split(path: []const u8) struct { []const u8, []const u8 } {
    const end = std.mem.indexOfScalar(u8, path, '.') orelse path.len;
    return .{ path[0..end], if (end < path.len) path[end + 1 ..] else "" };
}

/// os tipos que viram número
fn isLeaf(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .float, .int, .bool => true,
        .optional => |optional| isLeaf(optional.child),
        else => false,
    };
}

fn leafValue(comptime T: type, value: *const T) f64 {
    return switch (@typeInfo(T)) {
        .float => @floatCast(value.*),
        .int => @floatFromInt(value.*),
        .bool => if (value.*) 1 else 0,
        .optional => |optional| if (value.*) |*inner| leafValue(optional.child, inner) else std.math.nan(f64),
        else => unreachable,
    };
}

/// o tipo dá algum número lá dentro (para não listar structs só de textos)
fn hasNumbers(comptime T: type) bool {
    @setEvalBranchQuota(100_000);
    return switch (@typeInfo(T)) {
        .float, .int, .bool => true,
        .optional => |optional| hasNumbers(optional.child),
        .array => |array| hasNumbers(array.child),
        .pointer => |pointer| pointer.child != u8 and (pointer.size == .one or pointer.size == .slice) and hasNumbers(pointer.child),
        .@"struct" => |info| blk: {
            inline for (info.fields) |field| if (hasNumbers(field.type)) break :blk true;
            break :blk false;
        },
        else => false,
    };
}

fn find(comptime T: type, value: *const T, path: []const u8) ?f64 {
    @setEvalBranchQuota(100_000);
    if (isLeaf(T)) return if (path.len == 0) leafValue(T, value) else null;
    if (path.len == 0) return null;
    const segment, const rest = split(path);
    switch (@typeInfo(T)) {
        .optional => |optional| return if (value.*) |*inner| find(optional.child, inner, path) else std.math.nan(f64),
        .pointer => |pointer| switch (pointer.size) {
            .one => return find(pointer.child, value.*, path),
            .slice => {
                if (pointer.child == u8) return null;
                if (std.fmt.parseInt(usize, segment, 10)) |k| {
                    return if (k < value.len) find(pointer.child, &value.*[k], rest) else null;
                } else |_| {}
                if (@typeInfo(pointer.child) == .@"struct") {
                    inline for (.{ "role", "name" }) |key| if (@hasField(pointer.child, key) and @TypeOf(@field(@as(pointer.child, undefined), key)) == []const u8) {
                        for (value.*) |*item| if (std.mem.eql(u8, @field(item.*, key), segment)) return find(pointer.child, item, rest);
                    };
                }
                return null;
            },
            else => return null,
        },
        .array => |array| {
            const axis: ?usize = if (array.len == 3 and segment.len == 1 and segment[0] >= 'x' and segment[0] <= 'z') segment[0] - 'x' else std.fmt.parseInt(usize, segment, 10) catch null;
            const k = axis orelse return null;
            return if (k < array.len) find(array.child, &value.*[k], rest) else null;
        },
        .@"struct" => |info| {
            inline for (info.fields) |field| {
                if (comptime hasNumbers(field.type)) {
                    if (std.mem.eql(u8, field.name, segment)) return find(field.type, &@field(value.*, field.name), rest);
                }
            }
            return null;
        },
        else => return null,
    }
}

fn validIn(comptime T: type, path: []const u8, depth: usize) bool {
    @setEvalBranchQuota(100_000);
    if (isLeaf(T)) return path.len == 0;
    if (path.len == 0 or depth > 12) return false;
    const segment, const rest = split(path);
    return switch (@typeInfo(T)) {
        .optional => |optional| validIn(optional.child, path, depth + 1),
        .pointer => |pointer| switch (pointer.size) {
            .one => validIn(pointer.child, path, depth + 1),
            .slice => pointer.child != u8 and segment.len > 0 and validIn(pointer.child, rest, depth + 1),
            else => false,
        },
        .array => |array| segment.len > 0 and validIn(array.child, rest, depth + 1),
        .@"struct" => |info| blk: {
            inline for (info.fields) |field| {
                if (comptime hasNumbers(field.type)) {
                    if (std.mem.eql(u8, field.name, segment)) break :blk validIn(field.type, rest, depth + 1);
                }
            }
            break :blk false;
        },
        else => false,
    };
}

fn walk(comptime T: type, value: *const T, memory: std.mem.Allocator, prefix: []const u8, out: *std.ArrayList(Entry)) !void {
    @setEvalBranchQuota(100_000);
    if (isLeaf(T)) return out.append(memory, .{ .path = prefix, .value = leafValue(T, value) });
    switch (@typeInfo(T)) {
        .optional => |optional| if (value.*) |*inner| try walk(optional.child, inner, memory, prefix, out),
        .pointer => |pointer| switch (pointer.size) {
            .one => try walk(pointer.child, value.*, memory, prefix, out),
            .slice => if (pointer.child != u8 and !isLeaf(pointer.child)) {
                for (value.*, 0..) |*item, k| try walk(pointer.child, item, memory, try std.fmt.allocPrint(memory, "{s}.{d}", .{ prefix, k }), out);
            },
            else => {},
        },
        .array => |array| for (value, 0..) |*item, k| {
            const name = if (array.len == 3) try std.fmt.allocPrint(memory, "{s}.{c}", .{ prefix, @as(u8, 'x') + @as(u8, @intCast(k)) }) else try std.fmt.allocPrint(memory, "{s}.{d}", .{ prefix, k });
            try walk(array.child, item, memory, name, out);
        },
        .@"struct" => |info| inline for (info.fields) |field| {
            if (comptime hasNumbers(field.type)) {
                const name = if (prefix.len == 0) field.name else try std.fmt.allocPrint(memory, "{s}.{s}", .{ prefix, field.name });
                try walk(field.type, &@field(value.*, field.name), memory, name, out);
            }
        },
        else => {},
    }
}

test "caminhos por campo, lista pelo papel e pelo índice, vetor xyz, opcional vazio" {
    const Part = struct { role: []const u8, x: f64, on: bool };
    const Thing = struct { mass: f64, count: u32, pos: [3]f64, parts: []const Part, extra: ?f64, label: []const u8 };
    const parts = [_]Part{ .{ .role = "wing", .x = 0.3, .on = true }, .{ .role = "htail", .x = 1.1, .on = false } };
    const thing = Thing{ .mass = 2.5, .count = 4, .pos = .{ 1, 2, 3 }, .parts = &parts, .extra = null, .label = "a" };
    const catalog = Catalog(Thing);
    try std.testing.expectEqual(@as(f64, 2.5), catalog.lookup(&thing, "mass").?);
    try std.testing.expectEqual(@as(f64, 4), catalog.lookup(&thing, "count").?);
    try std.testing.expectEqual(@as(f64, 2), catalog.lookup(&thing, "pos.y").?);
    try std.testing.expectEqual(@as(f64, 1.1), catalog.lookup(&thing, "parts.htail.x").?);
    try std.testing.expectEqual(@as(f64, 1.1), catalog.lookup(&thing, "parts.1.x").?);
    try std.testing.expectEqual(@as(f64, 1), catalog.lookup(&thing, "parts.wing.on").?);
    try std.testing.expect(std.math.isNan(catalog.lookup(&thing, "extra").?));
    try std.testing.expect(catalog.lookup(&thing, "label") == null);
    try std.testing.expect(catalog.valid("parts.qualquer.x"));
    try std.testing.expect(!catalog.valid("parts.qualquer.nada"));
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const all = try catalog.list(arena.allocator(), &thing);
    // mass, count, pos.x/y/z, parts.0.x/on, parts.1.x/on, extra (vazio: NaN)
    try std.testing.expectEqual(@as(usize, 10), all.len);
    for (all) |entry| {
        const back = catalog.lookup(&thing, entry.path).?;
        try std.testing.expect(back == entry.value or (std.math.isNan(back) and std.math.isNan(entry.value)));
    }
}
