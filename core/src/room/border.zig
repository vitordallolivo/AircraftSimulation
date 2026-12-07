//! A borda entre a sala e um programa: é por aqui que o aerosim, o aeroopt ou qualquer outro diz à sala o que
//! compartilha. A sala não sabe o que é uma variante ou uma regra; ela só lê um campo, aplica uma mudança, pede a
//! lista de tudo (para quem acaba de entrar) e pergunta o nome legível de um campo.
//!
//! Um programa implementa os quatro e entrega um `Border`. Os tipos de elemento que ele não conhece (`kind`) ele
//! ignora, então programas diferentes cabem na mesma sala.
//!
//! `SimpleTable` é uma borda pronta, com elementos e campos numa tabela de memória fixa: serve aos testes, ao
//! exemplo e a um programa que ainda não tem a sua.
const std = @import("std");
const changes = @import("changes.zig");

const Change = changes.Change;
const Value = changes.Value;

pub const ApplyError = error{
    /// o elemento ou o campo não existe aqui
    NotFound,
    /// o elemento já existe (criar ou renomear para um nome usado)
    AlreadyExists,
    /// não cabe mais nada
    Full,
    /// o valor não serve para este campo (tipo errado, fora da faixa)
    InvalidValue,
};

/// quem recebe cada mudança de `forEach`
pub const Visitor = struct {
    context: *anyopaque,
    visit: *const fn (context: *anyopaque, change: *const Change) void,
};

/// a borda de um programa: um ponteiro para o estado dele e as quatro funções
pub const Border = struct {
    context: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        /// o valor atual de um campo (nulo se o programa não tem esse elemento ou campo)
        read: *const fn (context: *anyopaque, kind: []const u8, element: []const u8, field: []const u8) ?Value,
        /// aplica uma mudança que veio da sala
        apply: *const fn (context: *anyopaque, change: *const Change) ApplyError!void,
        /// tudo o que o programa compartilha, como mudanças `create` e `set` (o estado inteiro para quem entra)
        forEach: *const fn (context: *anyopaque, visitor: Visitor) void,
        /// o nome legível e a unidade de um campo, para a lista e o histórico
        describe: *const fn (context: *anyopaque, kind: []const u8, field: []const u8) changes.Description,
    };

    /// o valor atual de um campo
    pub fn read(border: Border, kind: []const u8, element: []const u8, field: []const u8) ?Value {
        return border.vtable.read(border.context, kind, element, field);
    }

    /// aplica uma mudança
    pub fn apply(border: Border, change: *const Change) ApplyError!void {
        return border.vtable.apply(border.context, change);
    }

    /// passa cada elemento e campo para `visitor`
    pub fn forEach(border: Border, visitor: Visitor) void {
        border.vtable.forEach(border.context, visitor);
    }

    /// o nome legível e a unidade de um campo
    pub fn describe(border: Border, kind: []const u8, field: []const u8) changes.Description {
        return border.vtable.describe(border.context, kind, field);
    }
};

/// uma borda pronta: até `max_elements` elementos com até `max_fields` campos cada, em memória fixa
pub fn SimpleTable(comptime max_elements: usize, comptime max_fields: usize) type {
    return struct {
        const Self = @This();

        pub const Field = struct {
            path: changes.FieldPath,
            value: Value,
        };

        pub const Element = struct {
            used: bool = false,
            kind: changes.KindName = .{},
            name: changes.ElementName = .{},
            fields: [max_fields]Field = undefined,
            field_count: usize = 0,
        };

        elements: [max_elements]Element = @splat(.{}),

        /// a borda que a sala usa
        pub fn border(table: *Self) Border {
            return .{ .context = table, .vtable = &.{ .read = readFn, .apply = applyFn, .forEach = forEachFn, .describe = describeFn } };
        }

        /// o elemento `name` do tipo `kind`, se existe
        pub fn element(table: *Self, kind: []const u8, name: []const u8) ?*Element {
            for (&table.elements) |*item| {
                if (item.used and item.kind.eql(kind) and item.name.eql(name)) return item;
            }
            return null;
        }

        /// o valor de um campo, se existe
        pub fn get(table: *Self, kind: []const u8, name: []const u8, field: []const u8) ?Value {
            const item = table.element(kind, name) orelse return null;
            for (item.fields[0..item.field_count]) |*entry| {
                if (entry.path.eql(field)) return entry.value;
            }
            return null;
        }

        /// muda um campo direto, sem passar pela sala (o que o programa faz quando a pessoa edita); devolve a
        /// mudança para a lista "a transmitir"
        pub fn edit(table: *Self, kind: []const u8, name: []const u8, field: []const u8, value: Value) (ApplyError || @import("packet.zig").Error)!Change {
            const before = table.get(kind, name, field) orelse .none;
            const change = try Change.set(kind, name, field, before, value);
            try table.applyChange(&change);
            return change;
        }

        /// aplica uma mudança (criar, apagar, renomear ou mudar um campo)
        pub fn applyChange(table: *Self, change: *const Change) ApplyError!void {
            const kind = change.kind.slice();
            const name = change.element.slice();
            switch (change.action) {
                .create => {
                    if (table.element(kind, name) != null) return error.AlreadyExists;
                    for (&table.elements) |*item| {
                        if (item.used) continue;
                        item.* = .{ .used = true, .kind = change.kind, .name = change.element };
                        return;
                    }
                    return error.Full;
                },
                .delete => (table.element(kind, name) orelse return error.NotFound).used = false,
                .rename => {
                    if (change.after != .text) return error.InvalidValue;
                    const new_name = change.after.text.slice();
                    if (table.element(kind, new_name) != null) return error.AlreadyExists;
                    const item = table.element(kind, name) orelse return error.NotFound;
                    item.name = changes.ElementName.from(new_name) catch return error.InvalidValue;
                },
                .set => {
                    const item = table.element(kind, name) orelse return error.NotFound;
                    for (item.fields[0..item.field_count]) |*entry| {
                        if (entry.path.eql(change.field.slice())) {
                            entry.value = change.after;
                            return;
                        }
                    }
                    if (item.field_count == max_fields) return error.Full;
                    item.fields[item.field_count] = .{ .path = change.field, .value = change.after };
                    item.field_count += 1;
                },
            }
        }

        fn readFn(context: *anyopaque, kind: []const u8, name: []const u8, field: []const u8) ?Value {
            const table: *Self = @ptrCast(@alignCast(context));
            return table.get(kind, name, field);
        }

        fn applyFn(context: *anyopaque, change: *const Change) ApplyError!void {
            const table: *Self = @ptrCast(@alignCast(context));
            return table.applyChange(change);
        }

        fn forEachFn(context: *anyopaque, visitor: Visitor) void {
            const table: *Self = @ptrCast(@alignCast(context));
            for (&table.elements) |*item| {
                if (!item.used) continue;
                const created: Change = .{ .action = .create, .kind = item.kind, .element = item.name };
                visitor.visit(visitor.context, &created);
                for (item.fields[0..item.field_count]) |*entry| {
                    const value: Change = .{ .kind = item.kind, .element = item.name, .field = entry.path, .after = entry.value };
                    visitor.visit(visitor.context, &value);
                }
            }
        }

        fn describeFn(_: *anyopaque, _: []const u8, field: []const u8) changes.Description {
            return .{ .label = field };
        }
    };
}

test "tabela simples: criar, mudar, renomear, apagar e listar" {
    const Table = SimpleTable(4, 8);
    var table: Table = .{};
    const target = table.border();
    try target.apply(&.{ .action = .create, .kind = try .from("variante"), .element = try .from("A") });
    try std.testing.expectError(error.AlreadyExists, target.apply(&.{ .action = .create, .kind = try .from("variante"), .element = try .from("A") }));
    const change = try table.edit("variante", "A", "envergadura", .{ .number = 1.5 });
    try std.testing.expect(change.before.eql(.none));
    try std.testing.expect(target.read("variante", "A", "envergadura").?.eql(.{ .number = 1.5 }));
    // outro tipo com o mesmo nome é outro elemento
    try std.testing.expect(target.read("pontuação", "A", "envergadura") == null);

    try target.apply(&.{ .action = .rename, .kind = try .from("variante"), .element = try .from("A"), .before = try .fromText("A"), .after = try .fromText("B") });
    try std.testing.expect(target.read("variante", "B", "envergadura") != null);

    const Count = struct {
        total: usize = 0,
        fn visit(context: *anyopaque, _: *const Change) void {
            const count: *@This() = @ptrCast(@alignCast(context));
            count.total += 1;
        }
    };
    var count: Count = .{};
    target.forEach(.{ .context = &count, .visit = Count.visit });
    try std.testing.expectEqual(@as(usize, 2), count.total); // o create e o campo

    try target.apply(&.{ .action = .delete, .kind = try .from("variante"), .element = try .from("B") });
    try std.testing.expect(target.read("variante", "B", "envergadura") == null);
}
