//! A árvore do JSON (`std.json.Value`) como TOML e de volta: o problema do aeroopt pode ser gravado em `.toml` (o
//! mesmo formato da pontuação) sem mudar nada do que ele guarda.
//!
//! Gravar: os números, textos e listas simples de uma tabela vêm primeiro (`chave = valor`); depois cada objeto vira
//! `[a.b]` e cada lista de objetos vira `[[a.b]]`. O que não cabe nisso (lista de listas, lista mista) vai em linha
//! (`{ ... }`, `[ ... ]`). O TOML não tem nulo: chave nula não é escrita.
//!
//! Ler: o pedaço do TOML 1.0 que isso escreve e que se escreve à mão: tabelas, listas de tabelas, chaves com ponto
//! e entre aspas, textos "..." e '...', números (com `_`, `inf`, `nan`), verdadeiro/falso, listas e tabelas em linha,
//! comentários `#`. Sem datas e sem textos de várias linhas.
const std = @import("std");

const Value = std.json.Value;

pub const Error = error{ BadToml, OutOfMemory };

// ------------------------------------------------------------------ gravar

/// o objeto `root` como texto TOML
pub fn write(memory: std.mem.Allocator, root: Value) error{OutOfMemory}![]u8 {
    var out: std.Io.Writer.Allocating = .init(memory);
    const writer = &out.writer;
    var path: std.ArrayList([]const u8) = .empty;
    if (root == .object) writeTable(memory, writer, &path, root.object) catch return error.OutOfMemory;
    return out.written();
}

/// uma lista que vira `[[...]]`: não vazia e só de objetos
fn isTableArray(value: Value) bool {
    if (value != .array or value.array.items.len == 0) return false;
    for (value.array.items) |item| if (item != .object) return false;
    return true;
}

fn writeTable(memory: std.mem.Allocator, writer: *std.Io.Writer, path: *std.ArrayList([]const u8), object: std.json.ObjectMap) !void {
    var entries = object.iterator();
    while (entries.next()) |entry| {
        const value = entry.value_ptr.*;
        if (value == .null or value == .object or isTableArray(value)) continue;
        try writeKey(writer, entry.key_ptr.*);
        try writer.writeAll(" = ");
        try writeInline(writer, value);
        try writer.writeAll("\n");
    }
    entries = object.iterator();
    while (entries.next()) |entry| {
        const value = entry.value_ptr.*;
        if (value != .object and !isTableArray(value)) continue;
        try path.append(memory, entry.key_ptr.*);
        defer _ = path.pop();
        if (value == .object) {
            try writer.writeAll("\n[");
            try writePath(writer, path.items);
            try writer.writeAll("]\n");
            try writeTable(memory, writer, path, value.object);
        } else for (value.array.items) |item| {
            try writer.writeAll("\n[[");
            try writePath(writer, path.items);
            try writer.writeAll("]]\n");
            try writeTable(memory, writer, path, item.object);
        }
    }
}

fn writePath(writer: *std.Io.Writer, path: []const []const u8) !void {
    for (path, 0..) |key, k| {
        if (k > 0) try writer.writeAll(".");
        try writeKey(writer, key);
    }
}

fn isBare(key: []const u8) bool {
    if (key.len == 0) return false;
    for (key) |char| if (!(std.ascii.isAlphanumeric(char) or char == '_' or char == '-')) return false;
    return true;
}

fn writeKey(writer: *std.Io.Writer, key: []const u8) !void {
    if (isBare(key)) return writer.writeAll(key);
    try writeString(writer, key);
}

fn writeString(writer: *std.Io.Writer, text: []const u8) !void {
    try writer.writeAll("\"");
    for (text) |char| switch (char) {
        '"' => try writer.writeAll("\\\""),
        '\\' => try writer.writeAll("\\\\"),
        '\n' => try writer.writeAll("\\n"),
        '\t' => try writer.writeAll("\\t"),
        '\r' => try writer.writeAll("\\r"),
        0...8, 11, 12, 14...31, 127 => try writer.print("\\u{x:0>4}", .{char}),
        else => try writer.writeByte(char),
    };
    try writer.writeAll("\"");
}

fn writeFloat(writer: *std.Io.Writer, number: f64) !void {
    if (std.math.isNan(number)) return writer.writeAll("nan");
    if (std.math.isInf(number)) return writer.writeAll(if (number > 0) "inf" else "-inf");
    var buffer: [64]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, "{d}", .{number}) catch unreachable;
    try writer.writeAll(text);
    // sem ponto nem expoente, o TOML lê inteiro
    if (std.mem.indexOfAny(u8, text, ".e") == null) try writer.writeAll(".0");
}

fn writeInline(writer: *std.Io.Writer, value: Value) std.Io.Writer.Error!void {
    switch (value) {
        .null => try writer.writeAll("{}"), // não acontece numa chave (ela é pulada); numa lista, a tabela vazia
        .bool => |flag| try writer.writeAll(if (flag) "true" else "false"),
        .integer => |number| try writer.print("{d}", .{number}),
        .float => |number| try writeFloat(writer, number),
        .number_string => |text| try writer.writeAll(text),
        .string => |text| try writeString(writer, text),
        .array => |list| {
            try writer.writeAll("[");
            for (list.items, 0..) |item, k| {
                if (k > 0) try writer.writeAll(", ");
                try writeInline(writer, item);
            }
            try writer.writeAll("]");
        },
        .object => |object| {
            try writer.writeAll("{ ");
            var first = true;
            var entries = object.iterator();
            while (entries.next()) |entry| {
                if (entry.value_ptr.* == .null) continue;
                if (!first) try writer.writeAll(", ");
                first = false;
                try writeKey(writer, entry.key_ptr.*);
                try writer.writeAll(" = ");
                try writeInline(writer, entry.value_ptr.*);
            }
            try writer.writeAll(if (first) "}" else " }");
        },
    }
}

// ------------------------------------------------------------------ ler

/// o texto TOML como a árvore do JSON (um objeto); tudo fica na `memory` (uma arena)
pub fn parse(memory: std.mem.Allocator, text: []const u8) Error!Value {
    var reader: Reader = .{ .memory = memory, .text = text };
    var root: Value = .{ .object = .empty };
    var current: *std.json.ObjectMap = &root.object;
    while (true) {
        reader.skipBlank();
        if (reader.done()) break;
        if (reader.peek() == '[') {
            const array_table = reader.startsWith("[[");
            reader.position += if (array_table) 2 else 1;
            var keys: [16][]const u8 = undefined;
            const count = try reader.keyPath(&keys);
            reader.skipSpaces();
            if (!reader.expect(if (array_table) "]]" else "]")) return error.BadToml;
            current = try tableAt(memory, &root.object, keys[0..count], array_table);
            try reader.endLine();
            continue;
        }
        var keys: [16][]const u8 = undefined;
        const count = try reader.keyPath(&keys);
        reader.skipSpaces();
        if (!reader.expect("=")) return error.BadToml;
        reader.skipSpaces();
        const value = try reader.value();
        const owner = try tableAt(memory, current, keys[0 .. count - 1], false);
        try owner.put(memory, keys[count - 1], value);
        try reader.endLine();
    }
    return root;
}

/// a tabela no caminho `keys` (criada se falta); numa lista de tabelas, a última; `append`: põe uma nova no fim
fn tableAt(memory: std.mem.Allocator, start: *std.json.ObjectMap, keys: []const []const u8, append: bool) Error!*std.json.ObjectMap {
    var table = start;
    for (keys, 0..) |key, k| {
        const last = k + 1 == keys.len;
        const slot = try table.getOrPut(memory, key);
        if (!slot.found_existing) slot.value_ptr.* = if (last and append) .{ .array = std.json.Array.init(memory) } else .{ .object = .empty };
        const value = slot.value_ptr;
        if (last and append) {
            if (value.* != .array) return error.BadToml;
            try value.array.append(.{ .object = .empty });
            table = &value.array.items[value.array.items.len - 1].object;
        } else switch (value.*) {
            .object => table = &value.object,
            .array => |list| {
                if (list.items.len == 0 or list.items[list.items.len - 1] != .object) return error.BadToml;
                table = &value.array.items[list.items.len - 1].object;
            },
            else => return error.BadToml,
        }
    }
    return table;
}

const Reader = struct {
    memory: std.mem.Allocator,
    text: []const u8,
    position: usize = 0,

    fn done(reader: *const Reader) bool {
        return reader.position >= reader.text.len;
    }

    fn peek(reader: *const Reader) u8 {
        return if (reader.done()) 0 else reader.text[reader.position];
    }

    fn startsWith(reader: *const Reader, prefix: []const u8) bool {
        return std.mem.startsWith(u8, reader.text[reader.position..], prefix);
    }

    fn expect(reader: *Reader, prefix: []const u8) bool {
        if (!reader.startsWith(prefix)) return false;
        reader.position += prefix.len;
        return true;
    }

    fn skipSpaces(reader: *Reader) void {
        while (reader.peek() == ' ' or reader.peek() == '\t') reader.position += 1;
    }

    fn skipComment(reader: *Reader) void {
        if (reader.peek() != '#') return;
        while (!reader.done() and reader.peek() != '\n') reader.position += 1;
    }

    /// espaços, linhas em branco e comentários
    fn skipBlank(reader: *Reader) void {
        while (!reader.done()) {
            const char = reader.peek();
            if (char == ' ' or char == '\t' or char == '\n' or char == '\r') {
                reader.position += 1;
            } else if (char == '#') reader.skipComment() else break;
        }
    }

    /// o fim de uma linha: só espaço e comentário até ela
    fn endLine(reader: *Reader) Error!void {
        reader.skipSpaces();
        reader.skipComment();
        if (reader.peek() == '\r') reader.position += 1;
        if (!reader.done() and reader.peek() != '\n') return error.BadToml;
    }

    fn keyPath(reader: *Reader, keys: *[16][]const u8) Error!usize {
        var count: usize = 0;
        while (true) {
            reader.skipSpaces();
            if (count == keys.len) return error.BadToml;
            keys[count] = try reader.key();
            count += 1;
            reader.skipSpaces();
            if (reader.peek() != '.') return count;
            reader.position += 1;
        }
    }

    fn key(reader: *Reader) Error![]const u8 {
        const char = reader.peek();
        if (char == '"') return reader.basicString();
        if (char == '\'') return reader.literalString();
        const start = reader.position;
        while (!reader.done() and (std.ascii.isAlphanumeric(reader.peek()) or reader.peek() == '_' or reader.peek() == '-')) reader.position += 1;
        if (reader.position == start) return error.BadToml;
        return reader.text[start..reader.position];
    }

    fn literalString(reader: *Reader) Error![]const u8 {
        reader.position += 1;
        const start = reader.position;
        while (!reader.done() and reader.peek() != '\'' and reader.peek() != '\n') reader.position += 1;
        if (reader.peek() != '\'') return error.BadToml;
        const text = reader.text[start..reader.position];
        reader.position += 1;
        return text;
    }

    fn basicString(reader: *Reader) Error![]const u8 {
        reader.position += 1;
        var out: std.ArrayList(u8) = .empty;
        while (true) {
            if (reader.done() or reader.peek() == '\n') return error.BadToml;
            const char = reader.peek();
            reader.position += 1;
            if (char == '"') break;
            if (char != '\\') {
                try out.append(reader.memory, char);
                continue;
            }
            const escaped = reader.peek();
            reader.position += 1;
            switch (escaped) {
                '"' => try out.append(reader.memory, '"'),
                '\\' => try out.append(reader.memory, '\\'),
                'n' => try out.append(reader.memory, '\n'),
                't' => try out.append(reader.memory, '\t'),
                'r' => try out.append(reader.memory, '\r'),
                'b' => try out.append(reader.memory, 8),
                'f' => try out.append(reader.memory, 12),
                'u', 'U' => {
                    const digits: usize = if (escaped == 'u') 4 else 8;
                    if (reader.position + digits > reader.text.len) return error.BadToml;
                    const code = std.fmt.parseInt(u21, reader.text[reader.position .. reader.position + digits], 16) catch return error.BadToml;
                    reader.position += digits;
                    var encoded: [4]u8 = undefined;
                    const length = std.unicode.utf8Encode(code, &encoded) catch return error.BadToml;
                    try out.appendSlice(reader.memory, encoded[0..length]);
                },
                else => return error.BadToml,
            }
        }
        return out.items;
    }

    fn value(reader: *Reader) Error!Value {
        const char = reader.peek();
        if (char == '"') return .{ .string = try reader.basicString() };
        if (char == '\'') return .{ .string = try reader.literalString() };
        if (char == '[') return reader.array();
        if (char == '{') return reader.inlineTable();
        if (reader.expect("true")) return .{ .bool = true };
        if (reader.expect("false")) return .{ .bool = false };
        return reader.number();
    }

    fn number(reader: *Reader) Error!Value {
        const start = reader.position;
        while (!reader.done()) {
            const char = reader.peek();
            if (std.ascii.isAlphanumeric(char) or char == '+' or char == '-' or char == '.' or char == '_') reader.position += 1 else break;
        }
        const raw = reader.text[start..reader.position];
        if (raw.len == 0) return error.BadToml;
        var buffer: [64]u8 = undefined;
        var length: usize = 0;
        for (raw) |char| if (char != '_') {
            if (length == buffer.len) return error.BadToml;
            buffer[length] = char;
            length += 1;
        };
        const clean = buffer[0..length];
        const unsigned = std.mem.trimStart(u8, clean, "+-");
        if (std.mem.eql(u8, unsigned, "inf")) return .{ .float = if (clean[0] == '-') -std.math.inf(f64) else std.math.inf(f64) };
        if (std.mem.eql(u8, unsigned, "nan")) return .{ .float = std.math.nan(f64) };
        if (std.mem.indexOfAny(u8, clean, ".eE") == null) {
            if (std.fmt.parseInt(i64, clean, 10)) |whole| return .{ .integer = whole } else |_| {}
        }
        return .{ .float = std.fmt.parseFloat(f64, clean) catch return error.BadToml };
    }

    fn array(reader: *Reader) Error!Value {
        reader.position += 1;
        var list = std.json.Array.init(reader.memory);
        while (true) {
            reader.skipBlank();
            if (reader.peek() == ']') break;
            try list.append(try reader.value());
            reader.skipBlank();
            if (reader.peek() == ',') {
                reader.position += 1;
                continue;
            }
            if (reader.peek() != ']') return error.BadToml;
        }
        reader.position += 1;
        return .{ .array = list };
    }

    fn inlineTable(reader: *Reader) Error!Value {
        reader.position += 1;
        var table: Value = .{ .object = .empty };
        reader.skipSpaces();
        if (reader.peek() == '}') {
            reader.position += 1;
            return table;
        }
        while (true) {
            var keys: [16][]const u8 = undefined;
            const count = try reader.keyPath(&keys);
            reader.skipSpaces();
            if (!reader.expect("=")) return error.BadToml;
            reader.skipSpaces();
            const item = try reader.value();
            const owner = try tableAt(reader.memory, &table.object, keys[0 .. count - 1], false);
            try owner.put(reader.memory, keys[count - 1], item);
            reader.skipSpaces();
            if (reader.peek() == ',') {
                reader.position += 1;
                reader.skipSpaces();
                continue;
            }
            if (!reader.expect("}")) return error.BadToml;
            return table;
        }
    }
};

// ------------------------------------------------------------------ testes

fn same(first: Value, second: Value) bool {
    switch (first) {
        .object => |object| {
            if (second != .object or second.object.count() != object.count()) return false;
            var entries = object.iterator();
            while (entries.next()) |entry| {
                const other = second.object.get(entry.key_ptr.*) orelse return false;
                if (!same(entry.value_ptr.*, other)) return false;
            }
            return true;
        },
        .array => |list| {
            if (second != .array or second.array.items.len != list.items.len) return false;
            for (list.items, second.array.items) |item, other| if (!same(item, other)) return false;
            return true;
        },
        .string => |text| return second == .string and std.mem.eql(u8, text, second.string),
        .bool => |flag| return second == .bool and second.bool == flag,
        .integer, .float => {
            const number_first: f64 = if (first == .integer) @floatFromInt(first.integer) else first.float;
            const number_second: f64 = switch (second) {
                .integer => |whole| @floatFromInt(whole),
                .float => |real| real,
                else => return false,
            };
            return number_first == number_second or (std.math.isNan(number_first) and std.math.isNan(number_second));
        },
        else => return false,
    }
}

test "o JSON do problema vai para TOML e volta igual" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const original = try std.json.parseFromSliceLeaky(Value, memory,
        \\{"formato":"aeroopt/1","name":"micro \"2026\"","variables":[{"key":"wing.span","lo":1.5,"hi":2.0,"free":true,"options":[]},
        \\ {"key":"power.motor","kind":"lista","options":["Scorpion A-4020-500Kv","Genérico 900Kv"]}],
        \\ "solver":{"seed":1,"penalty":10.0},
        \\ "params":{"etapas":{"população":16,"contínuas_por_dentro":"não","ga_imigrantes":0.0,"x":-1e-7},
        \\   "fases":[{"método":"de","variáveis":[{"chave":"wing.taper","mínimo":0.5}],"etapas":{"voa":"desligada"}},{"método":"gerações"}],
        \\   "partes":[{"fase":0,"variáveis":[{"chave":"wing.span"}]}],
        \\   "vazio":{},"listas":[[1,2],[3]],"mista":[1,"a",{"b":2}],"nada":null}}
    , .{});
    const text = try write(memory, original);
    const back = try parse(memory, text);
    var without_null = original;
    _ = without_null.object.getPtr("params").?.object.swapRemove("nada");
    try std.testing.expect(same(without_null, back));
    try std.testing.expect(std.mem.indexOf(u8, text, "[[params.fases.\"variáveis\"]]") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "[params.etapas]") != null);
}

test "o TOML escrito à mão: comentários, chaves com ponto, listas em várias linhas" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const read = try parse(memory,
        \\# a Micro
        \\name = 'micro' # o nome
        \\solver.seed = 3
        \\[params.etapas]
        \\"população" = 1_000
        \\lista = [
        \\  1.5, # um
        \\  inf,
        \\]
        \\ponto = { x = 1, y.z = true }
    );
    try std.testing.expectEqualStrings("micro", read.object.get("name").?.string);
    try std.testing.expectEqual(@as(i64, 3), read.object.get("solver").?.object.get("seed").?.integer);
    const stages = read.object.get("params").?.object.get("etapas").?.object;
    try std.testing.expectEqual(@as(i64, 1000), stages.get("população").?.integer);
    try std.testing.expect(std.math.isInf(stages.get("lista").?.array.items[1].float));
    try std.testing.expect(stages.get("ponto").?.object.get("y").?.object.get("z").?.bool);
    try std.testing.expectError(error.BadToml, parse(memory, "a = [1, 2"));
}
