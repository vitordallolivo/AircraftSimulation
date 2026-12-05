//! As mudanças da sala: "no elemento E, o campo C passa de antes para depois". É o formato único que todos os
//! programas usam para compartilhar elementos (uma variante do aerosim, uma regra da pontuação do aeroopt...).
//!
//! Aqui ficam três coisas, todas de memória fixa:
//! - `Change`: uma mudança, e como ela vai e volta de bytes;
//! - `Pending`: a lista "a transmitir", que junta as mudanças do mesmo campo numa linha só (o primeiro "antes" e o
//!   último "depois") e tira a linha quando o valor volta ao original;
//! - `History`: o histórico da sala (quem, em que ordem, antes → depois), com as últimas `history_capacity` linhas.
const std = @import("std");
const packet = @import("packet.zig");

/// maior nome de tipo de elemento ("variante", "pontuação"...)
pub const max_kind = 32;
/// maior nome de elemento ("Variante B")
pub const max_element = 48;
/// maior caminho de campo ("asas[0].envergadura")
pub const max_field = 64;
/// maior valor de texto
pub const max_text = 64;
/// linhas da lista "a transmitir"
pub const pending_capacity = 256;
/// linhas do histórico guardadas (as mais antigas saem)
pub const history_capacity = 512;

/// um texto de tamanho máximo fixo, guardado por valor
pub fn Text(comptime capacity: usize) type {
    return struct {
        const Self = @This();
        length: u8 = 0,
        bytes: [capacity]u8 = undefined,

        /// copia `source`; `error.TooLarge` se não cabe
        pub fn from(source: []const u8) packet.Error!Self {
            if (source.len > capacity) return error.TooLarge;
            var text: Self = .{ .length = @intCast(source.len) };
            @memcpy(text.bytes[0..source.len], source);
            return text;
        }

        /// os bytes do texto
        pub fn slice(text: *const Self) []const u8 {
            return text.bytes[0..text.length];
        }

        /// verdadeiro se o texto é igual a `other`
        pub fn eql(text: *const Self, other: []const u8) bool {
            return std.mem.eql(u8, text.slice(), other);
        }
    };
}

pub const KindName = Text(max_kind);
pub const ElementName = Text(max_element);
pub const FieldPath = Text(max_field);
pub const TextValue = Text(max_text);

/// o valor de um campo
pub const Value = union(enum) {
    /// sem valor (o "antes" de um campo novo, o "depois" de um apagado)
    none,
    number: f64,
    integer: i64,
    flag: bool,
    text: TextValue,

    /// verdadeiro se os dois valores são iguais (números comparados bit a bit, para NaN e -0 não enganarem)
    pub fn eql(value: Value, other: Value) bool {
        if (std.meta.activeTag(value) != std.meta.activeTag(other)) return false;
        return switch (value) {
            .none => true,
            .number => |number| @as(u64, @bitCast(number)) == @as(u64, @bitCast(other.number)),
            .integer => |integer| integer == other.integer,
            .flag => |flag| flag == other.flag,
            .text => |text| text.eql(other.text.slice()),
        };
    }

    /// um valor de texto; `error.TooLarge` se não cabe
    pub fn fromText(source: []const u8) packet.Error!Value {
        return .{ .text = try TextValue.from(source) };
    }

    fn write(value: Value, writer: *packet.Writer) packet.Error!void {
        try writer.int(u8, @intFromEnum(std.meta.activeTag(value)));
        switch (value) {
            .none => {},
            .number => |number| try writer.int(u64, @bitCast(number)),
            .integer => |integer| try writer.int(i64, integer),
            .flag => |flag| try writer.int(u8, @intFromBool(flag)),
            .text => |text| try writer.text(text.slice()),
        }
    }

    fn read(reader: *packet.Reader) packet.Error!Value {
        const tag = std.enums.fromInt(std.meta.Tag(Value), try reader.int(u8)) orelse return error.UnknownKind;
        return switch (tag) {
            .none => .none,
            .number => .{ .number = @bitCast(try reader.int(u64)) },
            .integer => .{ .integer = try reader.int(i64) },
            .flag => .{ .flag = (try reader.int(u8)) != 0 },
            .text => .{ .text = try TextValue.from(try reader.text()) },
        };
    }
};

/// o que a mudança faz
pub const Action = enum(u8) {
    /// o campo passa de `before` para `after`
    set = 0,
    /// o elemento nasce (o campo fica vazio)
    create = 1,
    /// o elemento some (o campo fica vazio)
    delete = 2,
    /// o elemento muda de nome: `before` e `after` são textos com o nome velho e o novo
    rename = 3,
};

/// uma mudança: o tipo do elemento, o elemento, o campo, e o valor antes e depois
pub const Change = struct {
    action: Action = .set,
    kind: KindName = .{},
    element: ElementName = .{},
    field: FieldPath = .{},
    before: Value = .none,
    after: Value = .none,

    /// uma mudança de valor `set`; `error.TooLarge` se algum nome não cabe
    pub fn set(kind: []const u8, element: []const u8, field: []const u8, before: Value, after: Value) packet.Error!Change {
        return .{
            .kind = try KindName.from(kind),
            .element = try ElementName.from(element),
            .field = try FieldPath.from(field),
            .before = before,
            .after = after,
        };
    }

    /// verdadeiro se as duas mudanças falam do mesmo campo do mesmo elemento
    pub fn sameField(change: *const Change, other: *const Change) bool {
        return change.kind.eql(other.kind.slice()) and change.element.eql(other.element.slice()) and
            change.field.eql(other.field.slice());
    }

    /// escreve a mudança no conteúdo de um pacote
    pub fn write(change: *const Change, writer: *packet.Writer) packet.Error!void {
        try writer.int(u8, @intFromEnum(change.action));
        try writer.text(change.kind.slice());
        try writer.text(change.element.slice());
        try writer.text(change.field.slice());
        try change.before.write(writer);
        try change.after.write(writer);
    }

    /// lê uma mudança do conteúdo de um pacote (cada texto conferido contra o tamanho máximo)
    pub fn read(reader: *packet.Reader) packet.Error!Change {
        const action = std.enums.fromInt(Action, try reader.int(u8)) orelse return error.UnknownKind;
        return .{
            .action = action,
            .kind = try KindName.from(try reader.text()),
            .element = try ElementName.from(try reader.text()),
            .field = try FieldPath.from(try reader.text()),
            .before = try Value.read(reader),
            .after = try Value.read(reader),
        };
    }
};

/// escreve um lote de mudanças: a quantidade (u16) e cada uma
pub fn writeBatch(writer: *packet.Writer, batch: []const Change) packet.Error!void {
    if (batch.len > std.math.maxInt(u16)) return error.TooLarge;
    try writer.int(u16, @intCast(batch.len));
    for (batch) |*change| try change.write(writer);
}

/// lê um lote de mudanças, chamando `visit(context, &mudança)` para cada uma (sem guardar o lote inteiro)
pub fn readBatch(reader: *packet.Reader, context: anytype, comptime visit: fn (@TypeOf(context), *const Change) void) packet.Error!u16 {
    const count = try reader.int(u16);
    for (0..count) |_| {
        const change = try Change.read(reader);
        visit(context, &change);
    }
    return count;
}

/// uma linha da lista "a transmitir": a mudança e se ela está em conflito (outro mudou o mesmo campo antes)
pub const PendingLine = struct {
    change: Change,
    /// outra pessoa transmitiu este campo depois que você começou a mexer: o `before` já é o valor novo dela
    conflict: bool = false,
};

pub const PendingError = error{
    /// a lista está cheia: transmita ou descarte antes
    PendingFull,
};

/// a lista "a transmitir": as mudanças que você fez e ainda não mandou, uma linha por campo
pub const Pending = struct {
    lines: [pending_capacity]PendingLine = undefined,
    count: usize = 0,

    /// junta uma mudança na lista: o mesmo campo vira uma linha só (o primeiro "antes" e o último "depois"); se o
    /// "depois" volta ao "antes", a linha some. Criar, apagar e renomear entram sempre como linha nova.
    pub fn add(pending: *Pending, change: Change) PendingError!void {
        if (change.action == .set) {
            if (pending.find(&change)) |index| {
                const line = &pending.lines[index];
                line.change.after = change.after;
                if (!line.conflict and line.change.before.eql(line.change.after)) pending.remove(index);
                return;
            }
            if (change.before.eql(change.after)) return;
        }
        if (pending.count == pending_capacity) return error.PendingFull;
        pending.lines[pending.count] = .{ .change = change };
        pending.count += 1;
    }

    /// a linha `set` do mesmo campo, se existe
    pub fn find(pending: *const Pending, change: *const Change) ?usize {
        for (pending.lines[0..pending.count], 0..) |*line, index| {
            if (line.change.action == .set and line.change.sameField(change)) return index;
        }
        return null;
    }

    /// tira a linha `index` (as de baixo sobem, a ordem fica)
    pub fn remove(pending: *Pending, index: usize) void {
        std.debug.assert(index < pending.count);
        std.mem.copyForwards(PendingLine, pending.lines[index .. pending.count - 1], pending.lines[index + 1 .. pending.count]);
        pending.count -= 1;
    }

    /// outra pessoa transmitiu `incoming`: se você está mexendo no mesmo campo, a sua linha fica em conflito e o
    /// "antes" dela passa a ser o valor novo da sala. Devolve verdadeiro se havia uma linha (então o seu valor local
    /// fica como está até você transmitir ou descartar)
    pub fn markConflict(pending: *Pending, incoming: *const Change) bool {
        const index = pending.find(incoming) orelse return false;
        const line = &pending.lines[index];
        line.change.before = incoming.after;
        line.conflict = true;
        return true;
    }

    /// as linhas, na ordem em que entraram
    pub fn slice(pending: *const Pending) []const PendingLine {
        return pending.lines[0..pending.count];
    }

    /// esvazia a lista (depois de transmitir)
    pub fn clear(pending: *Pending) void {
        pending.count = 0;
    }
};

/// uma linha do histórico: a ordem que o mestre deu, quem mandou e a mudança
pub const HistoryLine = struct {
    order: u32,
    author: u16,
    change: Change,
};

/// o histórico da sala: as últimas `history_capacity` mudanças aplicadas, da mais velha para a mais nova
pub const History = struct {
    lines: [history_capacity]HistoryLine = undefined,
    /// quantas já entraram desde o começo (a posição da próxima é `total % history_capacity`)
    total: usize = 0,

    /// guarda uma mudança aplicada
    pub fn append(history: *History, line: HistoryLine) void {
        history.lines[history.total % history_capacity] = line;
        history.total += 1;
    }

    /// quantas linhas estão guardadas
    pub fn len(history: *const History) usize {
        return @min(history.total, history_capacity);
    }

    /// a linha `index`, contando da mais velha guardada (0) para a mais nova (`len() - 1`)
    pub fn at(history: *const History, index: usize) *const HistoryLine {
        std.debug.assert(index < history.len());
        const first = history.total - history.len();
        return &history.lines[(first + index) % history_capacity];
    }
};

/// o nome legível e a unidade de um campo, para a lista e o histórico (o programa dono do elemento diz)
pub const Description = struct {
    label: []const u8,
    unit: []const u8 = "",
};

/// escreve um valor como a tela mostra (número com vírgula decimal)
pub fn formatValue(value: Value, writer: *std.Io.Writer) std.Io.Writer.Error!void {
    switch (value) {
        .none => try writer.writeAll("—"),
        .number => |number| {
            var buffer: [64]u8 = undefined;
            const text = std.fmt.bufPrint(&buffer, "{d}", .{number}) catch "?";
            for (text) |char| try writer.writeByte(if (char == '.') ',' else char);
        },
        .integer => |integer| try writer.print("{d}", .{integer}),
        .flag => |flag| try writer.writeAll(if (flag) "sim" else "não"),
        .text => |text| try writer.writeAll(text.slice()),
    }
}

/// escreve a linha da lista ou do histórico: "Variante B · envergadura: 1,5 → 1,62 m"
pub fn formatLine(change: *const Change, description: Description, writer: *std.Io.Writer) std.Io.Writer.Error!void {
    try writer.writeAll(change.element.slice());
    switch (change.action) {
        .create => return writer.writeAll(": novo"),
        .delete => return writer.writeAll(": apagado"),
        .rename => {
            try writer.writeAll(": nome ");
            try formatValue(change.before, writer);
            try writer.writeAll(" → ");
            return formatValue(change.after, writer);
        },
        .set => {},
    }
    try writer.print(" · {s}: ", .{description.label});
    try formatValue(change.before, writer);
    try writer.writeAll(" → ");
    try formatValue(change.after, writer);
    if (description.unit.len > 0) try writer.print(" {s}", .{description.unit});
}

test "mudanças: ida e volta em bytes, texto grande demais recusado" {
    var buffer: [packet.max_payload]u8 = undefined;
    var writer: packet.Writer = .{ .bytes = &buffer };
    const batch = [_]Change{
        try .set("variante", "Variante B", "envergadura", .{ .number = 1.5 }, .{ .number = 1.62 }),
        try .set("pontuação", "Regular 2026", "peso_carga", .{ .integer = 10 }, .{ .integer = 12 }),
        .{ .action = .rename, .kind = try .from("variante"), .element = try .from("Variante B"), .before = try .fromText("Variante B"), .after = try .fromText("Asa longa") },
    };
    try writeBatch(&writer, &batch);

    const Collect = struct {
        items: [3]Change = undefined,
        count: usize = 0,
        fn visit(collect: *@This(), change: *const Change) void {
            collect.items[collect.count] = change.*;
            collect.count += 1;
        }
    };
    var collect: Collect = .{};
    var reader: packet.Reader = .{ .bytes = writer.written() };
    try std.testing.expectEqual(@as(u16, 3), try readBatch(&reader, &collect, Collect.visit));
    try std.testing.expect(reader.done());
    for (batch, collect.items) |sent, received| {
        try std.testing.expectEqual(sent.action, received.action);
        try std.testing.expect(sent.sameField(&received));
        try std.testing.expect(sent.before.eql(received.before));
        try std.testing.expect(sent.after.eql(received.after));
    }
    try std.testing.expectError(error.TooLarge, ElementName.from("x" ** (max_element + 1)));
}

test "a transmitir: o mesmo campo vira uma linha, voltar ao original tira a linha, conflito" {
    var pending: Pending = .{};
    try pending.add(try .set("variante", "B", "envergadura", .{ .number = 1.5 }, .{ .number = 1.55 }));
    try pending.add(try .set("variante", "B", "envergadura", .{ .number = 1.55 }, .{ .number = 1.62 }));
    try pending.add(try .set("variante", "B", "corda", .{ .number = 0.3 }, .{ .number = 0.32 }));
    try std.testing.expectEqual(@as(usize, 2), pending.count);
    const first = pending.slice()[0].change;
    try std.testing.expect(first.before.eql(.{ .number = 1.5 })); // o primeiro "antes"
    try std.testing.expect(first.after.eql(.{ .number = 1.62 })); // o último "depois"

    // a corda volta ao valor original: a linha some
    try pending.add(try .set("variante", "B", "corda", .{ .number = 0.32 }, .{ .number = 0.3 }));
    try std.testing.expectEqual(@as(usize, 1), pending.count);

    // outra pessoa transmitiu a envergadura = 1,7: a linha fica em conflito, com o "antes" novo
    const incoming = try Change.set("variante", "B", "envergadura", .{ .number = 1.5 }, .{ .number = 1.7 });
    try std.testing.expect(pending.markConflict(&incoming));
    try std.testing.expect(pending.slice()[0].conflict);
    try std.testing.expect(pending.slice()[0].change.before.eql(.{ .number = 1.7 }));

    var text_buffer: [128]u8 = undefined;
    var text: std.Io.Writer = .fixed(&text_buffer);
    try formatLine(&pending.slice()[0].change, .{ .label = "envergadura", .unit = "m" }, &text);
    try std.testing.expectEqualStrings("B · envergadura: 1,7 → 1,62 m", text.buffered());
}

test "histórico: guarda as últimas, da mais velha para a mais nova" {
    var history: History = .{};
    for (0..history_capacity + 3) |order| {
        history.append(.{ .order = @intCast(order), .author = 1, .change = try .set("v", "A", "x", .none, .{ .integer = @intCast(order) }) });
    }
    try std.testing.expectEqual(@as(usize, history_capacity), history.len());
    try std.testing.expectEqual(@as(u32, 3), history.at(0).order);
    try std.testing.expectEqual(@as(u32, history_capacity + 2), history.at(history.len() - 1).order);
}
