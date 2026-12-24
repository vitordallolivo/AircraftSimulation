//! Uma régua: a faixa permitida, por onde o valor anda e um ponto no valor de agora. Embaixo, a escala do eixo, a mesma escala em metros e a
//! legenda das cores.
const std = @import("std");
const rl = @import("raylib");
const theme = @import("theme.zig");
const widgets = @import("widgets.zig");

/// uma marca com nome; a principal é a mais forte
pub const Mark = struct { name: [:0]const u8, value: f32, main: bool = false };

/// o que a régua mostra, na unidade do eixo; `length` é quanto vale 1 do eixo, em m (0: sem a escala em m). Um
/// limite que não existe é NaN
pub const Ruler = struct {
    title: [:0]const u8,
    unit: [:0]const u8,
    allowed: [2]f32,
    expected: [2]f32,
    length: f32 = 0,
    marks: []const Mark,
};

const legend_rows = 1;
const legend_height = 18;
const bar_height = 30;

/// a altura do cartão da régua
pub const height: f32 = 34 + 8 + bar_height + 40 + legend_rows * legend_height + 10;

/// a régua num cartão que ocupa `rect`: uma barra só (verde onde o CG pode ficar, vermelha fora) e um ponto no CG de
/// agora (a marca principal). Embaixo, a escala e a legenda das cores, como a de um gráfico
pub fn draw(ui: *widgets.Ui, rect: rl.Rectangle, ruler: Ruler) void {
    const inner = widgets.labeledCard(ui, rect, ruler.title);
    var current: f32 = std.math.nan(f32);
    for (ruler.marks) |mark| if (mark.main) {
        current = mark.value;
    };
    var low: f32 = std.math.inf(f32);
    var high: f32 = -std.math.inf(f32);
    for ([_]f32{ ruler.allowed[0], ruler.allowed[1], current, ruler.expected[0], ruler.expected[1] }) |value| if (std.math.isFinite(value)) {
        low = @min(low, value);
        high = @max(high, value);
    };
    if (!(high > low)) return;
    const spare = 0.15 * (high - low);
    const scale: Scale = .{ .low = low - spare, .high = high + spare, .x = inner.x, .width = inner.width };

    const bar_y = inner.y + 4;
    const outside: rl.Color = .{ .r = theme.colors.failure.r, .g = theme.colors.failure.g, .b = theme.colors.failure.b, .a = 50 };
    const allowed: rl.Color = .{ .r = theme.colors.ok.r, .g = theme.colors.ok.g, .b = theme.colors.ok.b, .a = 110 };
    rl.drawRectangleRec(.{ .x = inner.x, .y = bar_y, .width = inner.width, .height = bar_height }, outside);
    const front = scale.at(ruler.allowed[0]);
    const aft = scale.at(ruler.allowed[1]);
    if (aft > front) rl.drawRectangleRec(.{ .x = front, .y = bar_y, .width = aft - front, .height = bar_height }, allowed);
    // por onde o CG anda (o líquido balançando, a carga saindo): uma faixa mais escura no meio da barra
    const moving = rl.colorAlpha(theme.colors.label, 0.45);
    const ahead = scale.at(ruler.expected[0]);
    const behind = scale.at(ruler.expected[1]);
    const travels = std.math.isFinite(ahead) and std.math.isFinite(behind) and behind > ahead;
    if (travels) rl.drawRectangleRec(.{ .x = ahead, .y = bar_y + 10, .width = behind - ahead, .height = bar_height - 20 }, moving);
    if (std.math.isFinite(current)) {
        const center: rl.Vector2 = .{ .x = scale.at(current), .y = bar_y + bar_height / 2 };
        rl.drawCircleV(center, 8, theme.colors.field);
        rl.drawCircleV(center, 6, theme.colors.accent);
    }

    // a escala: a unidade do eixo e, embaixo, os metros
    const spacing = niceStep((scale.high - scale.low) / 10);
    var value = @ceil(scale.low / spacing) * spacing;
    const below = bar_y + bar_height + 6;
    while (value <= scale.high) : (value += spacing) {
        const x = scale.at(value);
        if (x > inner.x + inner.width - 90) break; // ali ficam as unidades
        rl.drawLineEx(.{ .x = x, .y = below - 4 }, .{ .x = x, .y = below }, 1, theme.colors.muted);
        var buffer: [32]u8 = undefined;
        const text = widgets.format(&buffer, "{d:.2}", .{value});
        theme.text(ui.fonts.regular, text, x - theme.textWidth(ui.fonts.regular, text, 12) / 2, below + 2, 12, theme.colors.muted);
        if (ruler.length > 0) {
            const length = widgets.format(&buffer, "{d:.3}", .{value * ruler.length});
            theme.text(ui.fonts.regular, length, x - theme.textWidth(ui.fonts.regular, length, 12) / 2, below + 18, 12, theme.colors.muted);
        }
    }
    const right = inner.x + inner.width;
    theme.text(ui.fonts.regular, ruler.unit, right - theme.textWidth(ui.fonts.regular, ruler.unit, 12), below + 2, 12, theme.colors.muted);
    if (ruler.length > 0) theme.text(ui.fonts.regular, "m", right - theme.textWidth(ui.fonts.regular, "m", 12), below + 18, 12, theme.colors.muted);

    // a legenda: a cor de cada faixa e o ponto, com o nome
    var legend_x = inner.x;
    const legend_y = below + 38;
    for ([_]struct { name: [:0]const u8, color: rl.Color }{ .{ .name = "permitido", .color = allowed }, .{ .name = "fora", .color = outside } }) |band| {
        rl.drawRectangleRec(.{ .x = legend_x, .y = legend_y + 2, .width = 16, .height = 12 }, band.color);
        theme.text(ui.fonts.regular, band.name, legend_x + 22, legend_y, 13, theme.colors.label);
        legend_x += 22 + theme.textWidth(ui.fonts.regular, band.name, 13) + 18;
    }
    if (travels) {
        rl.drawRectangleRec(.{ .x = legend_x, .y = legend_y + 5, .width = 16, .height = 6 }, moving);
        theme.text(ui.fonts.regular, "andar do CG", legend_x + 22, legend_y, 13, theme.colors.label);
        legend_x += 22 + theme.textWidth(ui.fonts.regular, "andar do CG", 13) + 18;
    }
    if (std.math.isFinite(current)) {
        rl.drawCircleV(.{ .x = legend_x + 8, .y = legend_y + 8 }, 6, theme.colors.accent);
        theme.text(ui.fonts.regular, "atual", legend_x + 22, legend_y, 13, theme.colors.label);
    }
}

const Scale = struct {
    low: f32,
    high: f32,
    x: f32,
    width: f32,

    fn at(scale: Scale, value: f32) f32 {
        return scale.x + scale.width * (value - scale.low) / (scale.high - scale.low);
    }
};

/// o passo redondo (1, 2 ou 5 vezes uma potência de 10) a partir de `rough`
fn niceStep(rough: f32) f32 {
    const power = std.math.pow(f32, 10, @floor(@log10(rough)));
    for ([_]f32{ 1, 2, 5 }) |factor| if (factor * power >= rough) return factor * power;
    return 10 * power;
}

test "o passo da escala é redondo" {
    try std.testing.expectEqual(@as(f32, 5), niceStep(3.4));
    try std.testing.expectEqual(@as(f32, 10), niceStep(6));
    try std.testing.expectApproxEqRel(@as(f32, 0.05), niceStep(0.034), 1e-5);
}
