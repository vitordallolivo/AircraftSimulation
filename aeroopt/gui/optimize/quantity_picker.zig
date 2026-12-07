//! A janela que escolhe uma grandeza do catálogo único (`evaluate/catalog.zig`): a lista por componente, com o nome
//! e a unidade, e a busca por palavras. Quem abre (as Restrições) recebe a chave escolhida. No modo "criar", a mesma
//! lista monta uma grandeza nova: um nome e a conta, e clicar numa grandeza põe o nome dela na conta.
const std = @import("std");
const rl = @import("raylib");
const ui_kit = @import("ui");
const rg = ui_kit.raygui;
const theme = ui_kit.theme;
const widgets = ui_kit.widgets;
const dialogs = ui_kit.dialogs;
const scroll = ui_kit.scroll;
const matches = ui_kit.blocks_editor.matches;
const catalog = @import("../../evaluate/catalog.zig");
const aircraft_values = @import("../../evaluate/aircraft_values.zig");
const scoring = @import("../../scoring/scoring.zig");

pub const QuantityPicker = struct {
    arena: std.heap.ArenaAllocator = std.heap.ArenaAllocator.init(std.heap.page_allocator),
    rows: []const catalog.Listed = &.{},
    open: bool = false,
    title: [:0]const u8 = "Grandeza do avião",
    filter: [96:0]u8 = @splat(0),
    area: scroll.ScrollArea = .{},
    creating: bool = false, // o modo "criar": nome e conta em cima da lista
    name: [64:0]u8 = @splat(0),
    formula: [512:0]u8 = @splat(0),
    editing: enum { none, filter, name, formula } = .none,

    /// o que a janela devolve: a grandeza escolhida ou a criada
    pub const Choice = union(enum) {
        picked: []const u8,
        created: struct { name: []const u8, text: []const u8 },
    };

    /// abre a janela para criar uma grandeza (o nome e a conta), com a lista para clicar nos nomes
    pub fn showCreate(picker: *QuantityPicker, plane: ?*const aircraft_values.Root, user: []const scoring.Extra) void {
        picker.show("Criar uma grandeza: um nome e a conta (clique na lista para pôr um nome na conta)", plane, user, false);
        picker.creating = true;
        picker.name = @splat(0);
        picker.formula = @splat(0);
        picker.editing = .name;
    }

    /// abre a janela com as grandezas do avião `plane` (nulo: só as que têm nome); `paths_only` deixa de fora as do
    /// avaliador (mtow, pv...), que não são números do avião montado
    pub fn show(picker: *QuantityPicker, title: [:0]const u8, plane: ?*const aircraft_values.Root, user: []const scoring.Extra, paths_only: bool) void {
        _ = picker.arena.reset(.retain_capacity);
        const all: []catalog.Listed = catalog.list(picker.arena.allocator(), plane, user) catch @constCast(&[_]catalog.Listed{});
        var kept: usize = 0;
        for (all) |row| {
            const is_user = for (user) |extra| {
                if (std.mem.eql(u8, extra.name, row.key)) break true;
            } else false;
            if (paths_only and !is_user and !aircraft_values.valid(row.key)) continue;
            all[kept] = row;
            kept += 1;
        }
        picker.rows = all[0..kept];
        picker.title = title;
        picker.filter = @splat(0);
        picker.area = .{};
        picker.open = true;
        picker.creating = false;
        picker.editing = .none;
    }

    /// desenha a janela por cima de `whole`; devolve a grandeza escolhida ou a criada (a janela fecha)
    pub fn draw(picker: *QuantityPicker, ui: *widgets.Ui, whole: rl.Rectangle) ?Choice {
        if (!picker.open) return null;
        if (rl.isKeyPressed(.escape)) {
            picker.open = false;
            return null;
        }
        rl.drawRectangleRec(whole, .{ .r = 20, .g = 30, .b = 50, .a = 60 });
        const box_width = @min(whole.width - 80, 680);
        const box_height = @min(whole.height - 100, 680);
        const box: rl.Rectangle = .{ .x = whole.x + (whole.width - box_width) / 2, .y = whole.y + (whole.height - box_height) / 2, .width = box_width, .height = box_height };
        const inner = widgets.card(ui, box, picker.title);
        var y = inner.y;
        if (picker.creating) {
            y = picker.field(ui, inner.x, y, inner.width, "nome", &picker.name, .name, "ex.: carga_alar_mtow");
            y = picker.field(ui, inner.x, y, inner.width, "conta", &picker.formula, .formula, "ex.: mtow / built.wing.area");
        }
        y = picker.field(ui, inner.x, y, inner.width, "", &picker.filter, .filter, "buscar (ex.: massa asa)");
        const list: rl.Rectangle = .{ .x = inner.x, .y = y, .width = inner.width, .height = inner.y + inner.height - 48 - y };
        widgets.rounded(list, 5, theme.colors.field);
        const top = picker.area.begin(ui, list);
        const words = std.mem.sliceTo(&picker.filter, 0);
        var row_y = top + 4;
        var chosen: ?[]const u8 = null;
        var buffer: [200]u8 = undefined;
        for (picker.rows) |row| {
            if (!matches(row.text, words) and !matches(row.key, words)) continue;
            const line: rl.Rectangle = .{ .x = list.x + 2, .y = row_y, .width = list.width - 16, .height = 24 };
            if (line.y + line.height > list.y and line.y < list.y + list.height) {
                if (ui.hovering(line)) rl.drawRectangleRec(line, theme.colors.hover);
                theme.text(ui.fonts.regular, widgets.format(&buffer, "{s}", .{row.text}), line.x + 6, line.y + 5, 14, theme.colors.ink);
                if (ui.clickedIn(line)) chosen = row.key;
            }
            row_y += 24;
        }
        picker.area.end(ui, list, row_y);
        var answer: ?Choice = null;
        if (picker.creating) {
            // clicar põe o nome da grandeza no fim da conta
            if (chosen) |key| {
                const used = std.mem.sliceTo(&picker.formula, 0).len;
                if (used + key.len + 1 < picker.formula.len) {
                    @memcpy(picker.formula[used .. used + key.len], key);
                    picker.formula[used + key.len] = 0;
                }
            }
            const name = std.mem.trim(u8, std.mem.sliceTo(&picker.name, 0), " ");
            const text = std.mem.trim(u8, std.mem.sliceTo(&picker.formula, 0), " ");
            if (widgets.primaryButton(ui, .{ .x = box.x + box.width - 130, .y = box.y + box.height - 46, .width = 110, .height = 32 }, "Criar", name.len > 0 and text.len > 0) and name.len > 0 and text.len > 0) {
                answer = .{ .created = .{ .name = name, .text = text } };
                picker.open = false;
            }
            if (dialogs.button(ui, .{ .x = box.x + box.width - 250, .y = box.y + box.height - 46, .width = 110, .height = 32 }, "Cancelar")) picker.open = false;
        } else {
            if (dialogs.button(ui, .{ .x = box.x + box.width - 130, .y = box.y + box.height - 46, .width = 110, .height = 32 }, "Cancelar")) picker.open = false;
            if (chosen) |key| {
                answer = .{ .picked = key };
                picker.open = false;
            }
        }
        ui.click_taken = true;
        ui.wheel = 0;
        return answer;
    }

    /// um campo de texto com o nome à esquerda: clicar começa a digitar; devolve o y de baixo
    fn field(picker: *QuantityPicker, ui: *widgets.Ui, x: f32, y: f32, width: f32, caption: []const u8, text: [:0]u8, which: @TypeOf(picker.editing), hint: []const u8) f32 {
        var buffer: [600]u8 = undefined;
        const label_width: f32 = if (caption.len > 0) 60 else 0;
        if (caption.len > 0) theme.text(ui.fonts.regular, widgets.format(&buffer, "{s}", .{caption}), x, y + 7, 14, theme.colors.label);
        const box: rl.Rectangle = .{ .x = x + label_width, .y = y, .width = width - label_width, .height = 30 };
        if (picker.editing == which) {
            if (rg.textBox(box, text, true)) picker.editing = .none;
        } else {
            widgets.rounded(box, 5, theme.colors.field);
            widgets.roundedLines(box, 5, theme.colors.line);
            const typed = std.mem.sliceTo(text, 0);
            theme.text(if (which == .formula) ui.fonts.mono else ui.fonts.regular, widgets.format(&buffer, "{s}", .{if (typed.len > 0) typed else hint}), box.x + 6, box.y + 7, 14, if (typed.len > 0) theme.colors.ink else theme.colors.muted);
            if (ui.clickedIn(box)) picker.editing = which;
        }
        return y + 38;
    }
};
