//! A janela de início dos programas: com um projeto para continuar, "Continuar <projeto> (data)", "Abrir…",
//! "Projetos da equipe" e "Novo projeto". Só desenha e devolve a escolha; quem abre, cria ou pede a pasta é o
//! programa. Sem projeto para continuar, o programa não mostra esta janela (pede a pasta direto).
//!
//!     window.show("Albatroz", "2026-12-20 14:32");
//!     if (window.draw(ui, "aerosim", width, height)) |choice| switch (choice) { ... }
const std = @import("std");
const rl = @import("raylib");
const theme = @import("theme.zig");
const widgets = @import("widgets.zig");
const dialogs = @import("dialogs.zig");

/// o que a pessoa escolheu
pub const Choice = enum { continue_last, open, team_projects, new_project };

pub const Window = struct {
    open: bool = false,
    name: [160:0]u8 = [_:0]u8{0} ** 160,
    date: [40:0]u8 = [_:0]u8{0} ** 40,

    /// abre a janela com o projeto `name` (mexido em `date`) para continuar
    pub fn show(window: *Window, name: []const u8, date: []const u8) void {
        _ = widgets.format(&window.name, "{s}", .{name});
        _ = widgets.format(&window.date, "{s}", .{date});
        window.open = true;
    }

    /// desenha a janela no meio da tela, por cima de tudo; a escolha fecha a janela (menos "Projetos da equipe",
    /// que abre outro programa e deixa esta aberta)
    pub fn draw(window: *Window, ui: *widgets.Ui, program_name: [:0]const u8, width: f32, height: f32) ?Choice {
        if (!window.open) return null;
        rl.drawRectangleRec(.{ .x = 0, .y = 0, .width = width, .height = height }, theme.withAlpha(theme.colors.ink, 0.35));
        const box_width = @min(520, width - 40);
        const box: rl.Rectangle = .{ .x = (width - box_width) / 2, .y = @max(20, height / 2 - 170), .width = box_width, .height = 236 };
        widgets.glow(box, 14);
        widgets.rounded(box, 12, theme.colors.panel);
        widgets.roundedLines(box, 12, theme.colors.line);
        _ = widgets.programName(ui.fonts.bold, program_name, box.x + 24, box.y + 18, 30);
        var choice: ?Choice = null;
        // "Continuar": o projeto em destaque e a data embaixo, no botão principal
        const main: rl.Rectangle = .{ .x = box.x + 24, .y = box.y + 72, .width = box.width - 48, .height = 74 };
        var caption: [200:0]u8 = undefined;
        // sem nada para continuar (`name` vazio), o botão principal é o "Novo projeto"
        const last = std.mem.sliceTo(&window.name, 0);
        const main_choice: Choice = if (last.len > 0) .continue_last else .new_project;
        const main_caption = if (last.len > 0) widgets.format(&caption, "Continuar {s}", .{last}) else widgets.format(&caption, "Novo projeto", .{});
        if (widgets.primaryButton(ui, main, main_caption, true)) choice = main_choice;
        const date = std.mem.sliceTo(&window.date, 0);
        if (date.len > 0) {
            const date_z = widgets.format(&caption, "{s}", .{date});
            theme.text(ui.fonts.regular, date_z, main.x + (main.width - theme.textWidth(ui.fonts.regular, date_z, 13)) / 2, main.y + main.height - 20, 13, theme.withAlpha(theme.colors.panel, 0.85));
        }
        const Item = struct { caption: [:0]const u8, choice: Choice };
        const all_items = [_]Item{
            .{ .caption = "Abrir…", .choice = .open },
            .{ .caption = "Projetos da equipe", .choice = .team_projects },
            .{ .caption = "Novo projeto", .choice = .new_project },
        };
        const items: []const Item = if (last.len > 0) &all_items else all_items[0..2];
        const gap: f32 = 10;
        const item_width = (main.width - gap * @as(f32, @floatFromInt(items.len - 1))) / @as(f32, @floatFromInt(items.len));
        for (items, 0..) |item, index| {
            const rect: rl.Rectangle = .{ .x = main.x + @as(f32, @floatFromInt(index)) * (item_width + gap), .y = main.y + main.height + 18, .width = item_width, .height = 40 };
            if (dialogs.button(ui, rect, item.caption)) choice = item.choice;
        }
        if (rl.isKeyPressed(.enter)) choice = main_choice;
        ui.click_taken = true;
        if (choice) |picked| {
            if (picked != .team_projects) window.open = false;
        }
        return choice;
    }
};
