//! Painéis que a pessoa aumenta e diminui: um retângulo vira dois, com uma divisa de arrastar no meio, e o tamanho
//! escolhido fica guardado neste PC. Uma chamada por divisa, antes de desenhar os dois lados:
//!
//!     var lista: panes.Pane = .{ .name = "pedidos_lista", .size = 340 };
//!     const lados = lista.split(ui, area, 200, 400);
//!     // lados.first tem a largura escolhida; lados.second, o resto
const std = @import("std");
const rl = @import("raylib");
const theme = @import("theme.zig");
const system = @import("system.zig");
const widgets = @import("widgets.zig");

/// uma janela aberta por cima: as divisas não respondem
pub var frozen: bool = false;

/// o espaço entre os dois lados (a divisa fica no meio dele)
pub const gap: f32 = 14;

/// quem tem o tamanho guardado: o primeiro lado (esquerda ou cima) ou o segundo (direita ou baixo)
pub const Fixed = enum { first, second };

/// uma divisa. `size` começa com o tamanho padrão, em pixels da tela, ou em fração da área se for até 1
pub const Pane = struct {
    /// o nome da preferência guardada (letras e `_`)
    name: []const u8,
    size: f32,
    vertical: bool = false,
    fixed: Fixed = .first,
    loaded: bool = false,
    dragging: bool = false,
    active: bool = false,

    /// divide `area`: o lado de tamanho escolhido tem pelo menos `minimum`, e o outro, `rest_minimum`
    pub fn split(pane: *Pane, ui: *widgets.Ui, area: rl.Rectangle, minimum: f32, rest_minimum: f32) struct { first: rl.Rectangle, second: rl.Rectangle } {
        const length = if (pane.vertical) area.height else area.width;
        if (!pane.loaded) pane.load();
        if (pane.size <= 1) pane.size = @round(length * pane.size);
        const highest = @max(minimum, length - gap - rest_minimum);
        // a janela pequena aperta o painel, mas o tamanho escolhido volta quando ela cresce
        const shown = std.math.clamp(pane.size, @min(minimum, highest), highest);
        var first = if (pane.fixed == .first) shown else length - gap - shown;
        const start = if (pane.vertical) area.y else area.x;
        const at = start + first;
        const grip: rl.Rectangle = if (pane.vertical) .{ .x = area.x, .y = at, .width = area.width, .height = gap } else .{ .x = at, .y = area.y, .width = gap, .height = area.height };
        const hovered = !frozen and !ui.click_taken and ui.hovering(grip);
        if (hovered and ui.clicked) {
            pane.dragging = true;
            ui.click_taken = true;
        }
        if (pane.dragging) {
            if (rl.isMouseButtonDown(.left)) {
                const mouse = (if (pane.vertical) ui.mouse.y else ui.mouse.x) - start - gap / 2;
                pane.size = std.math.clamp(if (pane.fixed == .first) mouse else length - gap - mouse, @min(minimum, highest), highest);
                first = if (pane.fixed == .first) pane.size else length - gap - pane.size;
            } else {
                pane.dragging = false;
                pane.save();
            }
        }
        const active = hovered or pane.dragging;
        if (active) rl.setMouseCursor(if (pane.vertical) .resize_ns else .resize_ew) else if (pane.active) rl.setMouseCursor(.default);
        pane.active = active;
        pane.drawGrip(area, start + first + gap / 2);
        if (pane.vertical) return .{
            .first = .{ .x = area.x, .y = area.y, .width = area.width, .height = first },
            .second = .{ .x = area.x, .y = area.y + first + gap, .width = area.width, .height = length - first - gap },
        };
        return .{
            .first = .{ .x = area.x, .y = area.y, .width = first, .height = area.height },
            .second = .{ .x = area.x + first + gap, .y = area.y, .width = length - first - gap, .height = area.height },
        };
    }

    /// a marca no meio da divisa; com o mouse em cima, a divisa inteira
    fn drawGrip(pane: *const Pane, area: rl.Rectangle, middle: f32) void {
        const color = if (pane.active) theme.colors.accent else theme.colors.line;
        const thickness: f32 = 3;
        const total = if (pane.vertical) area.width else area.height;
        const length: f32 = if (pane.active) total else @min(36, total);
        const from = (if (pane.vertical) area.x else area.y) + (total - length) / 2;
        const mark: rl.Rectangle = if (pane.vertical) .{ .x = from, .y = middle - thickness / 2, .width = length, .height = thickness } else .{ .x = middle - thickness / 2, .y = from, .width = thickness, .height = length };
        widgets.rounded(mark, thickness / 2, color);
    }

    fn load(pane: *Pane) void {
        pane.loaded = true;
        var name: [80]u8 = undefined;
        var answer: [16]u8 = undefined;
        const text = system.loadSetting(std.fmt.bufPrint(&name, "painel_{s}", .{pane.name}) catch return, &answer) orelse return;
        const size = std.fmt.parseInt(u16, text, 10) catch return;
        if (size > 1) pane.size = @floatFromInt(size);
    }

    fn save(pane: *const Pane) void {
        var name: [80]u8 = undefined;
        var value: [16]u8 = undefined;
        system.saveSetting(std.fmt.bufPrint(&name, "painel_{s}", .{pane.name}) catch return, std.fmt.bufPrint(&value, "{d}", .{@as(u16, @intFromFloat(@max(2, pane.size)))}) catch return);
    }
};

/// a barra de rolagem de uma lista: aparece quando o conteúdo não cabe, anda com a roda do mouse, com o arrasto e com o
/// clique acima ou abaixo da alça
pub const ScrollBar = struct {
    /// quanto o conteúdo já subiu
    offset: f32 = 0,
    dragging: bool = false,
    /// onde a alça foi pega, a partir do topo dela
    held_at: f32 = 0,
    /// a barra é da janela que está por cima (anda mesmo com o resto da tela parado)
    in_window: bool = false,

    /// o espaço que a barra ocupa à direita
    pub const width: f32 = 16;

    /// rola `area`, com `content` de altura dentro, e desenha a barra; devolve a área que sobra para o conteúdo
    pub fn update(bar: *ScrollBar, ui: *widgets.Ui, area: rl.Rectangle, content: f32) rl.Rectangle {
        const highest = @max(0, content - area.height);
        if (highest == 0 or area.height < 40) {
            bar.offset = 0;
            bar.dragging = false;
            return area;
        }
        const stopped = frozen and !bar.in_window;
        if (!stopped and ui.hovering(area)) bar.offset -= ui.wheel * 60;
        const track: rl.Rectangle = .{ .x = area.x + area.width - 10, .y = area.y, .width = 10, .height = area.height };
        const handle_height = @max(28, area.height * area.height / content);
        const travel = area.height - handle_height;
        bar.offset = std.math.clamp(bar.offset, 0, highest);
        const hovered = !stopped and !ui.click_taken and ui.hovering(track);
        if (hovered and ui.clicked) {
            const top = track.y + travel * bar.offset / highest;
            const inside = ui.mouse.y >= top and ui.mouse.y <= top + handle_height;
            bar.dragging = true;
            bar.held_at = if (inside) ui.mouse.y - top else handle_height / 2;
            ui.click_taken = true;
        }
        if (bar.dragging) {
            if (rl.isMouseButtonDown(.left)) bar.offset = std.math.clamp((ui.mouse.y - bar.held_at - track.y) / travel * highest, 0, highest) else bar.dragging = false;
        }
        const active = hovered or bar.dragging;
        widgets.rounded(track, 5, theme.colors.hover);
        widgets.rounded(.{ .x = track.x + 1, .y = track.y + travel * bar.offset / highest, .width = 8, .height = handle_height }, 4, if (active) theme.colors.accent else theme.colors.muted);
        return .{ .x = area.x, .y = area.y, .width = area.width - width, .height = area.height };
    }
};
