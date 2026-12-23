//! A caixa de transporte em duas vistas planas, na mesma escala da tela: de lado, com as peças transparentes, e o corte
//! na largura, com o contorno de cada peça. A linha do corte se arrasta na vista de lado.
const std = @import("std");
const rl = @import("raylib");
const ui_kit = @import("ui");
const widgets = ui_kit.widgets;
const theme = ui_kit.theme;
const assembly_mod = @import("assembly.zig");

/// uma vista: o retângulo da caixa na tela e quantos pixels vale um metro
const Frame = struct {
    rect: rl.Rectangle,
    scale: f32,

    /// a caixa de `width` × `height` metros, a maior que cabe em `area`, encostada em cima e no meio da largura
    fn fit(area: rl.Rectangle, width: f64, height: f64) Frame {
        const scale: f32 = @max(@min(area.width / @as(f32, @floatCast(width)), area.height / @as(f32, @floatCast(height))), 1);
        const size: rl.Vector2 = .{ .x = @as(f32, @floatCast(width)) * scale, .y = @as(f32, @floatCast(height)) * scale };
        return .{ .scale = scale, .rect = .{ .x = area.x + 0.5 * (area.width - size.x), .y = area.y, .width = size.x, .height = size.y } };
    }

    /// um ponto da caixa na tela: `across` para a direita e `up` para cima (m)
    fn at(frame: Frame, across: f64, up: f64) rl.Vector2 {
        return .{ .x = frame.rect.x + @as(f32, @floatCast(across)) * frame.scale, .y = frame.rect.y + frame.rect.height - @as(f32, @floatCast(up)) * frame.scale };
    }
};

const margin: f32 = 46; // a escala em mm à esquerda e embaixo
const legend_row: f32 = 20;

/// desenha as duas vistas em `area`; `cut` (de 0 a 1 do comprimento) é onde fica o corte
pub fn draw(ui: *widgets.Ui, area: rl.Rectangle, shown: *const assembly_mod.BoxView, cut: *f64) void {
    ui.pushClip(area);
    defer ui.popClip();
    rl.drawRectangleRec(area, theme.colors.field);
    const length = shown.container[0];
    const width = shown.container[1];
    const height = shown.container[2];
    if (!(length > 0 and width > 0 and height > 0)) return;
    const legend_height = legend(ui, .{ .x = area.x + margin, .y = area.y + area.height, .width = area.width - 2 * margin, .height = 0 }, shown, false);
    const free = area.height - legend_height - 2 * margin - 34;
    // a de lado usa a largura toda; o corte fica com o resto da altura
    const side_height = @min(0.42 * free, (area.width - 2 * margin) * @as(f32, @floatCast(height / length)));
    const side: Frame = .fit(.{ .x = area.x + margin, .y = area.y + 34, .width = area.width - 2 * margin, .height = side_height }, length, height);
    const section: Frame = .fit(.{ .x = area.x + margin, .y = side.rect.y + side.rect.height + margin, .width = area.width - 2 * margin, .height = free - side_height }, width, height);
    // arrastar na vista de lado leva o corte
    const reach: rl.Rectangle = .{ .x = side.rect.x - 8, .y = side.rect.y - 8, .width = side.rect.width + 16, .height = side.rect.height + 16 };
    if (ui.held and rl.checkCollisionPointRec(ui.press_point, reach) and rl.checkCollisionPointRec(ui.press_point, area)) {
        cut.* = std.math.clamp((ui.mouse.x - side.rect.x) / side.rect.width, 0, 1);
        ui.drag_used = true;
    }
    const plane = std.math.clamp(cut.*, 0.0005, 0.9995) * length;
    for (shown.triangles, shown.owners) |triangle, piece| {
        if (!shown.labels[piece].placed) continue;
        const color = pieceColor(piece);
        // a vista de lado: comprimento e altura (o z do 3D é para baixo)
        const points = [3]rl.Vector2{ side.at(triangle.a[0], -triangle.a[2]), side.at(triangle.b[0], -triangle.b[2]), side.at(triangle.c[0], -triangle.c[2]) };
        const turned = (points[1].x - points[0].x) * (points[2].y - points[0].y) - (points[1].y - points[0].y) * (points[2].x - points[0].x);
        const fill = theme.withAlpha(color, 0.09);
        // o raylib só desenha o triângulo no sentido anti-horário
        if (turned < 0) rl.drawTriangle(points[0], points[1], points[2], fill) else rl.drawTriangle(points[0], points[2], points[1], fill);
        for (0..3) |k| rl.drawLineV(points[k], points[(k + 1) % 3], theme.withAlpha(color, 0.10));
        // o corte: onde o triângulo cruza o plano
        if (crossing(triangle, plane)) |ends| rl.drawLineEx(section.at(ends[0][1], -ends[0][2]), section.at(ends[1][1], -ends[1][2]), 2, color);
    }
    const box_color = if (shown.fits) theme.colors.ink else theme.colors.failure;
    for ([_]Frame{ side, section }) |frame| rl.drawRectangleLinesEx(.{ .x = frame.rect.x - 3, .y = frame.rect.y - 3, .width = frame.rect.width + 6, .height = frame.rect.height + 6 }, 3, box_color);
    rulers(ui, side, length, height, 0.1, 0.05);
    rulers(ui, section, width, height, 0.05, if (section.scale > 1500) 0.02 else 0.05);
    const line_x = side.at(plane, 0).x;
    rl.drawLineEx(.{ .x = line_x, .y = side.rect.y - 9 }, .{ .x = line_x, .y = side.rect.y + side.rect.height + 9 }, 2, theme.colors.accent);
    rl.drawCircleV(.{ .x = line_x, .y = side.rect.y - 11 }, 5, theme.colors.accent);
    var buffer: [48]u8 = undefined;
    const caption = widgets.format(&buffer, "corte em {d:.0} mm", .{1000 * plane});
    theme.text(ui.fonts.regular, caption, section.rect.x, section.rect.y - 24, 14, theme.colors.accent);
    _ = legend(ui, .{ .x = area.x + margin, .y = area.y + area.height - legend_height, .width = area.width - 2 * margin, .height = legend_height }, shown, true);
}

/// a cor de cada peça: as das curvas dos gráficos, e as mesmas mais apagadas depois que acabam
fn pieceColor(piece: usize) rl.Color {
    const base = theme.colors.plot[piece % theme.colors.plot.len];
    if (piece < theme.colors.plot.len) return base;
    const paper = theme.colors.muted;
    return .{ .r = base.r / 2 + paper.r / 2, .g = base.g / 2 + paper.g / 2, .b = base.b / 2 + paper.b / 2, .a = 255 };
}

/// os dois pontos onde o triângulo cruza o plano x = `plane`
fn crossing(triangle: assembly_mod.Triangle, plane: f64) ?[2][3]f64 {
    const corners = [3][3]f64{ triangle.a, triangle.b, triangle.c };
    var ends: [2][3]f64 = undefined;
    var count: usize = 0;
    for (0..3) |k| {
        const from = corners[k];
        const to = corners[(k + 1) % 3];
        if ((from[0] < plane) == (to[0] < plane)) continue;
        const share = (plane - from[0]) / (to[0] - from[0]);
        for (0..3) |i| ends[count][i] = from[i] + share * (to[i] - from[i]);
        count += 1;
    }
    return if (count == 2) ends else null;
}

/// a escala em mm embaixo e à esquerda de uma vista
fn rulers(ui: *widgets.Ui, frame: Frame, width: f64, height: f64, step_across: f64, step_up: f64) void {
    var buffer: [16]u8 = undefined;
    var across: f64 = 0;
    while (across <= width + 1e-9) : (across += step_across) {
        const text = widgets.format(&buffer, "{d:.0}", .{1000 * across});
        const point = frame.at(across, 0);
        theme.text(ui.fonts.regular, text, point.x - 0.5 * theme.textWidth(ui.fonts.regular, text, 12), point.y + 7, 12, theme.colors.muted);
    }
    var up: f64 = 0;
    while (up <= height + 1e-9) : (up += step_up) {
        const text = widgets.format(&buffer, "{d:.0}", .{1000 * up});
        const point = frame.at(0, up);
        theme.text(ui.fonts.regular, text, point.x - 9 - theme.textWidth(ui.fonts.regular, text, 12), point.y - 7, 12, theme.colors.muted);
    }
}

/// o nome e a cor de cada peça, em linhas; devolve a altura que elas pedem (sem `visible`, só mede)
fn legend(ui: *widgets.Ui, area: rl.Rectangle, shown: *const assembly_mod.BoxView, visible: bool) f32 {
    var x = area.x;
    var y = area.y;
    for (shown.labels, 0..) |label, piece| {
        if (!label.placed) continue;
        const wide = 20 + theme.textWidth(ui.fonts.regular, label.name, 13) + 16;
        if (x > area.x and x + wide > area.x + area.width) {
            x = area.x;
            y += legend_row;
        }
        if (visible) {
            rl.drawRectangleRec(.{ .x = x, .y = y + 4, .width = 14, .height = 9 }, pieceColor(piece));
            theme.text(ui.fonts.regular, label.name, x + 20, y, 13, theme.colors.ink);
        }
        x += wide;
    }
    return y - area.y + legend_row + 4;
}

test "o corte de um triângulo: os dois pontos no plano" {
    const triangle: assembly_mod.Triangle = .{ .a = .{ 0, 0, 0 }, .b = .{ 1, 0, 0 }, .c = .{ 1, 1, -1 }, .color = .{ .r = 0, .g = 0, .b = 0, .a = 255 } };
    const ends = crossing(triangle, 0.5).?;
    for (ends) |end| try std.testing.expectApproxEqAbs(@as(f64, 0.5), end[0], 1e-12);
    try std.testing.expectEqual(@as(?[2][3]f64, null), crossing(triangle, 2));
}
