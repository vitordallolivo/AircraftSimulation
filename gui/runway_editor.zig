//! O desenho da pista da Decolagem, para arrastar: x_warning (a linha vermelha), z_warning (a verde) e, na mesa, a
//! borda e o chão. A curva é um esboço do que conta como decolado, não o resultado de uma conta.
const std = @import("std");
const rl = @import("raylib");
const plot = @import("plot.zig");
const theme = @import("theme.zig");
const widgets = @import("widgets.zig");
const tex = @import("tex.zig");

/// o que se ajusta (m)
pub const Runway = struct {
    x_warning: f64,
    z_warning: f64, // na mesa, negativo: quanto pode afundar abaixo dela
    x_error: f64 = 0, // quanto pode passar do x_warning
    z_error: f64 = 0,
    table: ?Table = null, // null: do chão

    pub const Table = struct { length: f64, height: f64 };
};

const Handle = enum { none, x_warning, z_warning, edge, ground };

/// o que o mouse segura; a janela do desenho não muda enquanto se arrasta
pub const State = struct {
    held: Handle = .none,
    far: f64 = 0,
    low: f64 = 0,
    high: f64 = 0,
};

/// as faixas que mostram tudo com folga
fn fit(state: *State, runway: Runway) void {
    const length = if (runway.table) |table| table.length else 0;
    state.far = 1.3 * @max(runway.x_warning, length, 1);
    const up = @max(runway.z_warning, 0);
    const down = if (runway.table) |table| table.height else 0;
    const tall = @max(up + down, @abs(runway.z_warning), 0.3);
    state.low = -down - 0.28 * tall;
    state.high = up + 1.1 * tall;
}

/// arredonda para um passo que combina com o tamanho do desenho (1, 2 ou 5 vezes uma potência de dez)
fn snap(value: f64, extent: f64) f64 {
    const power = std.math.pow(f64, 10, @floor(std.math.log10(extent / 100)));
    const share = extent / 100 / power;
    const step = power * @as(f64, if (share < 2) 1 else if (share < 5) 2 else 5);
    const places = 1 / step;
    return if (step < 1) @round(value * @round(places)) / @round(places) else @round(value / step) * step;
}

/// desenha e arrasta; verdadeiro se um valor mudou
pub fn draw(ui: *widgets.Ui, rect: rl.Rectangle, runway: *Runway, state: *State) bool {
    if (!ui.held) state.held = .none;
    if (state.held == .none) fit(state, runway.*);
    const frame = plot.drawFrame(ui, rect, .{ .title = "", .x_label = "pista (m)", .y_label = "altura (m)" }, .{ .low = 0, .high = state.far }, .{ .low = state.low, .high = state.high }, 0, false);
    const area = frame.area;
    const changed = drag(ui, frame, runway, state);

    const zero = frame.toScreen(0, 0);
    const limit = frame.toScreen(runway.x_warning, runway.z_warning);
    const right = area.x + area.width;
    const bottom = area.y + area.height;
    ui.pushClip(area);
    // o erro aceito, em faixas claras
    if (runway.x_error > 0) rl.drawRectangleRec(.{ .x = limit.x, .y = area.y, .width = frame.toScreen(runway.x_warning + runway.x_error, 0).x - limit.x, .height = area.height }, faded(theme.colors.failure, 34));
    if (runway.z_error > 0) rl.drawRectangleRec(.{ .x = area.x, .y = limit.y, .width = area.width, .height = frame.toScreen(0, runway.z_warning - runway.z_error).y - limit.y }, faded(theme.colors.ok, 40));

    // o chão, ou a mesa com o chão lá embaixo
    if (runway.table) |table| {
        const corner = frame.toScreen(table.length, -table.height);
        hatch(area.x, corner.x, zero.y, area);
        rl.drawLineEx(.{ .x = area.x, .y = zero.y }, .{ .x = corner.x, .y = zero.y }, 2.5, theme.colors.ink);
        rl.drawLineEx(.{ .x = corner.x, .y = zero.y }, corner, 2.5, theme.colors.ink);
        hatch(area.x, right, corner.y, area);
        rl.drawLineEx(.{ .x = area.x, .y = corner.y }, .{ .x = right, .y = corner.y }, 2, theme.colors.ink);
    } else {
        hatch(area.x, right, zero.y, area);
        rl.drawLineEx(.{ .x = area.x, .y = zero.y }, .{ .x = right, .y = zero.y }, 2.5, theme.colors.ink);
    }
    sketch(ui, frame, runway.*, state);

    plot.dashedLine(.{ .x = limit.x, .y = area.y + 26 }, .{ .x = limit.x, .y = bottom }, theme.colors.failure);
    plot.dashedLine(.{ .x = area.x, .y = limit.y }, .{ .x = right - 12, .y = limit.y }, theme.colors.ok);
    ui.popClip();

    // os nomes com o valor e os pegadores
    var buffer: [64]u8 = undefined;
    var caption = widgets.format(&buffer, "x_warning = {d} m", .{rounded(runway.x_warning)});
    const wide = tex.width(ui.fonts.bold, caption, 14);
    _ = tex.draw(ui.fonts.bold, caption, std.math.clamp(limit.x - wide / 2, area.x + 4, right - wide - 4), area.y + 2, 14, theme.colors.failure);
    knob(ui, handlePoint(frame, runway.*, .x_warning), theme.colors.failure, state.held == .x_warning);
    caption = widgets.format(&buffer, "z_warning = {d} m", .{rounded(runway.z_warning)});
    _ = tex.draw(ui.fonts.bold, caption, right - tex.width(ui.fonts.bold, caption, 14) - 24, limit.y - 21, 14, theme.colors.ok);
    knob(ui, handlePoint(frame, runway.*, .z_warning), theme.colors.ok, state.held == .z_warning);
    if (runway.table) |table| {
        const edge = handlePoint(frame, runway.*, .edge);
        knob(ui, edge, theme.colors.accent, state.held == .edge);
        caption = widgets.format(&buffer, "mesa: {d} m", .{rounded(table.length)});
        theme.text(ui.fonts.regular, caption, @max(edge.x - theme.textWidth(ui.fonts.regular, caption, 13) - 14, area.x + 4), edge.y + 12, 13, theme.colors.accent);
        const ground = handlePoint(frame, runway.*, .ground);
        knob(ui, ground, theme.colors.accent, state.held == .ground);
        theme.text(ui.fonts.regular, widgets.format(&buffer, "{d} m até o chão", .{rounded(table.height)}), ground.x + 14, ground.y - 20, 13, theme.colors.accent);
    }
    return changed;
}

fn rounded(value: f64) f64 {
    return @round(value * 1e4) / 1e4;
}

fn handlePoint(frame: plot.Frame, runway: Runway, handle: Handle) rl.Vector2 {
    const area = frame.area;
    const table = runway.table orelse Runway.Table{ .length = 0, .height = 0 };
    return switch (handle) {
        .none => .{ .x = -1000, .y = -1000 },
        .x_warning => .{ .x = frame.toScreen(runway.x_warning, 0).x, .y = area.y + 30 },
        .z_warning => .{ .x = area.x + area.width - 10, .y = frame.toScreen(0, runway.z_warning).y },
        .edge => frame.toScreen(table.length, 0),
        .ground => .{ .x = frame.toScreen(table.length, 0).x, .y = frame.toScreen(0, -table.height).y },
    };
}

fn drag(ui: *widgets.Ui, frame: plot.Frame, runway: *Runway, state: *State) bool {
    const area = frame.area;
    if (ui.pressed and !ui.click_taken and ui.hovering(.{ .x = area.x - 10, .y = area.y - 10, .width = area.width + 20, .height = area.height + 20 })) {
        // o pegador mais perto; longe deles, a linha debaixo do mouse
        var nearest: f32 = 22;
        for ([_]Handle{ .x_warning, .z_warning, .edge, .ground }) |handle| {
            if (runway.table == null and (handle == .edge or handle == .ground)) continue;
            const at = handlePoint(frame, runway.*, handle);
            const away = std.math.hypot(at.x - ui.mouse.x, at.y - ui.mouse.y);
            if (away < nearest) {
                nearest = away;
                state.held = handle;
            }
        }
        if (state.held == .none) {
            const limit = frame.toScreen(runway.x_warning, runway.z_warning);
            if (@abs(limit.x - ui.mouse.x) < 8) state.held = .x_warning else if (@abs(limit.y - ui.mouse.y) < 8) state.held = .z_warning;
        }
    }
    if (state.held == .none) return false;
    ui.drag_used = true;
    const before = runway.*;
    const at = frame.toData(.{ .x = std.math.clamp(ui.mouse.x, area.x, area.x + area.width), .y = std.math.clamp(ui.mouse.y, area.y, area.y + area.height) });
    const across = snap(at[0], state.far);
    const up = snap(at[1], state.high - state.low);
    switch (state.held) {
        .none => {},
        .x_warning => runway.x_warning = @max(across, 1),
        .z_warning => runway.z_warning = if (runway.table) |table| @max(up, -table.height) else @max(up, 0),
        .edge => runway.table.?.length = @max(across, 0.1),
        .ground => runway.table.?.height = @max(-up, 0.01),
    }
    return !std.meta.eql(before, runway.*);
}

fn faded(color: rl.Color, alpha: u8) rl.Color {
    return .{ .r = color.r, .g = color.g, .b = color.b, .a = alpha };
}

fn hatch(from: f32, to: f32, level: f32, area: rl.Rectangle) void {
    var x = from - 8;
    while (x < to) : (x += 8) {
        const right = @min(x + 9, to);
        rl.drawLineEx(.{ .x = @max(x, area.x), .y = level + 10 }, .{ .x = right, .y = level + 10 - (right - x) }, 1, theme.colors.muted);
    }
}

fn knob(ui: *widgets.Ui, at: rl.Vector2, color: rl.Color, held: bool) void {
    const near = std.math.hypot(at.x - ui.mouse.x, at.y - ui.mouse.y) < 22;
    if (held or near) rl.drawCircleV(at, 13, faded(color, 60));
    rl.drawCircleV(at, 8, color);
    rl.drawCircleV(at, 3.5, theme.colors.field);
}

/// o esboço da decolagem: do chão, passa do z_warning antes do x_warning; da mesa, afunda depois da borda e sobe
fn sketch(ui: *widgets.Ui, frame: plot.Frame, runway: Runway, state: *const State) void {
    const steps = 90;
    const passes = 0.84 * runway.x_warning;
    var before = frame.toScreen(0, 0);
    for (1..steps + 1) |k| {
        const x = state.far * @as(f64, @floatFromInt(k)) / steps;
        const at = frame.toScreen(x, sketchHeight(runway, x, passes, state.far));
        rl.drawLineEx(before, at, 3, theme.colors.accent);
        before = at;
    }
    const mark, const name: [:0]const u8 = if (runway.table) |table| .{ table.length, "borda: decolou" } else .{ passes, "n_dec" };
    const at = frame.toScreen(mark, if (runway.table == null) runway.z_warning else 0);
    if (runway.table == null) rl.drawCircleV(at, 5, theme.colors.ink);
    _ = tex.draw(ui.fonts.regular, name, @max(at.x - tex.width(ui.fonts.regular, name, 13) - 10, frame.area.x + 4), at.y - 22, 13, theme.colors.ink);
}

fn sketchHeight(runway: Runway, x: f64, passes: f64, far: f64) f64 {
    if (runway.table) |table| {
        if (x <= table.length) return 0;
        const share = (x - table.length) / @max(far - table.length, 1e-6);
        const sink = 0.7 * @max(-runway.z_warning, 0);
        const rise = @max(table.height, @abs(runway.z_warning));
        // cai até `sink` num terço do caminho e depois sobe
        return if (share < 0.35) -sink * std.math.sin(share / 0.35 * std.math.pi / 2) else -sink + (sink + 0.8 * rise) * std.math.pow(f64, (share - 0.35) / 0.65, 1.6);
    }
    const leaves = 0.45 * passes;
    if (x <= leaves) return 0;
    return @max(runway.z_warning, 0.02) * std.math.pow(f64, (x - leaves) / (passes - leaves), 1.4);
}

test "o arraste cai em valores redondos e o esboço respeita o x_warning e o z_warning" {
    try std.testing.expectApproxEqAbs(@as(f64, 57.5), snap(57.62, 60), 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 0.96), snap(0.957, 1.4), 1e-9);
    const ground: Runway = .{ .x_warning = 60, .z_warning = 1 };
    try std.testing.expectApproxEqAbs(@as(f64, 1), sketchHeight(ground, 0.84 * 60, 0.84 * 60, 78), 1e-9);
    const table: Runway = .{ .x_warning = 40, .z_warning = -0.8, .table = .{ .length = 10, .height = 1.5 } };
    var x: f64 = 0;
    while (x < 52) : (x += 0.5) try std.testing.expect(sketchHeight(table, x, 0.84 * 40, 52) > -0.8);
}
