//! A janela que escolhe uma grandeza do catálogo único (`evaluate/catalog.zig`): a lista por componente, com o nome
//! e a unidade, e a busca por palavras. Quem abre (as Restrições, o "Otimizar uma parte") recebe a chave escolhida.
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

pub const QuantityPicker = struct {
    arena: std.heap.ArenaAllocator = std.heap.ArenaAllocator.init(std.heap.page_allocator),
    rows: []const catalog.Listed = &.{},
    open: bool = false,
    title: [:0]const u8 = "Grandeza do avião",
    filter: [96:0]u8 = @splat(0),
    filter_editing: bool = false,
    area: scroll.ScrollArea = .{},

    /// abre a janela com as grandezas do avião `plane` (nulo: só as que têm nome); `paths_only` deixa de fora as do
    /// avaliador (mtow, pv...), que não são números do avião montado
    pub fn show(picker: *QuantityPicker, title: [:0]const u8, plane: ?*const aircraft_values.Root, paths_only: bool) void {
        _ = picker.arena.reset(.retain_capacity);
        const all: []catalog.Listed = catalog.list(picker.arena.allocator(), plane) catch @constCast(&[_]catalog.Listed{});
        var kept: usize = 0;
        for (all) |row| {
            if (paths_only and !aircraft_values.valid(row.key)) continue;
            all[kept] = row;
            kept += 1;
        }
        picker.rows = all[0..kept];
        picker.title = title;
        picker.filter = @splat(0);
        picker.filter_editing = false; // clicar na busca começa a digitar (como no editor de blocos)
        picker.area = .{};
        picker.open = true;
    }

    /// desenha a janela por cima de `whole`; devolve a chave escolhida (a janela fecha)
    pub fn draw(picker: *QuantityPicker, ui: *widgets.Ui, whole: rl.Rectangle) ?[]const u8 {
        if (!picker.open) return null;
        if (rl.isKeyPressed(.escape)) {
            picker.open = false;
            return null;
        }
        rl.drawRectangleRec(whole, .{ .r = 20, .g = 30, .b = 50, .a = 60 });
        const box_width = @min(whole.width - 80, 620);
        const box_height = @min(whole.height - 100, 640);
        const box: rl.Rectangle = .{ .x = whole.x + (whole.width - box_width) / 2, .y = whole.y + (whole.height - box_height) / 2, .width = box_width, .height = box_height };
        const inner = widgets.card(ui, box, picker.title);
        const search: rl.Rectangle = .{ .x = inner.x, .y = inner.y, .width = inner.width, .height = 30 };
        if (picker.filter_editing) {
            if (rg.textBox(search, &picker.filter, true)) picker.filter_editing = false;
        } else {
            widgets.rounded(search, 5, theme.colors.field);
            widgets.roundedLines(search, 5, theme.colors.line);
            const typed = std.mem.sliceTo(&picker.filter, 0);
            var buffer: [120]u8 = undefined;
            theme.text(ui.fonts.regular, if (typed.len > 0) widgets.format(&buffer, "{s}", .{typed}) else "buscar (ex.: massa asa)", search.x + 6, search.y + 7, 14, if (typed.len > 0) theme.colors.ink else theme.colors.muted);
            if (ui.clickedIn(search)) picker.filter_editing = true;
        }
        const list: rl.Rectangle = .{ .x = inner.x, .y = inner.y + 38, .width = inner.width, .height = inner.height - 38 - 48 };
        widgets.rounded(list, 5, theme.colors.field);
        const top = picker.area.begin(ui, list);
        const words = std.mem.sliceTo(&picker.filter, 0);
        var y = top + 4;
        var chosen: ?[]const u8 = null;
        var buffer: [200]u8 = undefined;
        for (picker.rows) |row| {
            if (!matches(row.text, words) and !matches(row.key, words)) continue;
            const line: rl.Rectangle = .{ .x = list.x + 2, .y = y, .width = list.width - 16, .height = 24 };
            if (line.y + line.height > list.y and line.y < list.y + list.height) {
                if (ui.hovering(line)) rl.drawRectangleRec(line, theme.colors.hover);
                theme.text(ui.fonts.regular, widgets.format(&buffer, "{s}", .{row.text}), line.x + 6, line.y + 5, 14, theme.colors.ink);
                if (ui.clickedIn(line)) chosen = row.key;
            }
            y += 24;
        }
        picker.area.end(ui, list, y);
        if (dialogs.button(ui, .{ .x = box.x + box.width - 130, .y = box.y + box.height - 46, .width = 110, .height = 32 }, "Cancelar")) picker.open = false;
        ui.click_taken = true;
        ui.wheel = 0;
        if (chosen != null) picker.open = false;
        return chosen;
    }
};
