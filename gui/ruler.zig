//! Uma régua: a faixa permitida, a faixa em que se espera ficar e as marcas (o CG de agora, o ponto neutro...), cada
//! uma com a sua cor. Embaixo, a escala do eixo, a mesma escala em metros e a legenda das cores.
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

const legend_rows = 3;
const legend_height = 18;
const bar_height = 30;
const max_labels = 16;

/// a altura do cartão da régua
pub const height: f32 = 34 + 8 + bar_height + 40 + legend_rows * legend_height + 10;

/// a régua num cartão que ocupa `rect`: a barra com uma linha colorida por marca e, embaixo da escala, a legenda
/// (a cor e o nome), como a de um gráfico
pub fn draw(ui: *widgets.Ui, rect: rl.Rectangle, ruler: Ruler) void {
    const inner = widgets.labeledCard(ui, rect, ruler.title);
    var low: f32 = std.math.inf(f32);
    var high: f32 = -std.math.inf(f32);
    var labels: [max_labels]Mark = undefined;
    var count: usize = 0;
    for ([_]Mark{ .{ .name = "limite da frente", .value = ruler.allowed[0] }, .{ .name = "limite de trás", .value = ruler.allowed[1] } }) |limit| {
        labels[count] = limit;
        count += 1;
    }
    for (ruler.marks[0..@min(ruler.marks.len, max_labels - 2)]) |mark| {
        labels[count] = mark;
        count += 1;
    }
    for (labels[0..count]) |mark| if (std.math.isFinite(mark.value)) {
        low = @min(low, mark.value);
        high = @max(high, mark.value);
    };
    for (ruler.expected) |value| if (std.math.isFinite(value)) {
        low = @min(low, value);
        high = @max(high, value);
    };
    if (!(high > low)) return;
    const spare = 0.12 * (high - low);
    const scale: Scale = .{ .low = low - spare, .high = high + spare, .x = inner.x, .width = inner.width };

    const bar_y = inner.y + 4;
    const failure = theme.colors.failure;
    const ok = theme.colors.ok;
    rl.drawRectangleRec(.{ .x = inner.x, .y = bar_y, .width = inner.width, .height = bar_height }, .{ .r = failure.r, .g = failure.g, .b = failure.b, .a = 40 });
    const front = scale.at(ruler.allowed[0]);
    const aft = scale.at(ruler.allowed[1]);
    if (aft > front) rl.drawRectangleRec(.{ .x = front, .y = bar_y, .width = aft - front, .height = bar_height }, .{ .r = ok.r, .g = ok.g, .b = ok.b, .a = 90 });
    const ahead = scale.at(ruler.expected[0]);
    const behind = scale.at(ruler.expected[1]);
    if (behind > ahead) rl.drawRectangleRec(.{ .x = ahead, .y = bar_y + 11, .width = behind - ahead, .height = bar_height - 22 }, rl.colorAlpha(theme.colors.label, 0.35));

    // uma linha por marca, cada uma com a cor dela; a principal mais grossa por cima
    std.mem.sort(Mark, labels[0..count], {}, before);
    var colors: [max_labels]rl.Color = undefined;
    var next_color: usize = 0;
    for (labels[0..count], 0..) |mark, k| {
        const limit = std.mem.startsWith(u8, mark.name, "limite");
        // os dois limites em verdes diferentes: o da frente claro, o de trás escuro
        const back_limit = limit and std.mem.endsWith(u8, mark.name, "trás");
        colors[k] = if (mark.main) theme.colors.accent else if (back_limit) theme.hex(0x1b5e20) else if (limit) theme.colors.ok else blk: {
            defer next_color += 1;
            break :blk mark_colors[next_color % mark_colors.len];
        };
    }
    for (0..2) |pass| for (labels[0..count], colors[0..count]) |mark, color| {
        if (!std.math.isFinite(mark.value) or mark.main != (pass == 1)) continue;
        const x = scale.at(mark.value);
        rl.drawLineEx(.{ .x = x, .y = bar_y - 3 }, .{ .x = x, .y = bar_y + bar_height + 3 }, if (mark.main) 4 else 2.5, color);
    };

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

    // a legenda: as faixas (um quadrado da cor) e as marcas (um traço da cor e o nome, sem número), uma ao lado da outra
    var legend_x = inner.x;
    var legend_y = below + 38;
    const bands = [_]struct { name: [:0]const u8, color: rl.Color, shown: bool }{
        .{ .name = "permitido", .color = .{ .r = ok.r, .g = ok.g, .b = ok.b, .a = 90 }, .shown = aft > front },
        .{ .name = "fora", .color = .{ .r = failure.r, .g = failure.g, .b = failure.b, .a = 40 }, .shown = true },
        .{ .name = "onde o CG anda", .color = rl.colorAlpha(theme.colors.label, 0.35), .shown = behind > ahead },
    };
    for (bands) |band| if (band.shown) {
        const wide = 22 + theme.textWidth(ui.fonts.regular, band.name, 13) + 18;
        rl.drawRectangleRec(.{ .x = legend_x, .y = legend_y + 2, .width = 16, .height = 12 }, band.color);
        theme.text(ui.fonts.regular, band.name, legend_x + 22, legend_y, 13, theme.colors.label);
        legend_x += wide;
    };
    for (labels[0..count], colors[0..count]) |mark, color| {
        if (!std.math.isFinite(mark.value)) continue;
        const text = mark.name;
        const font = if (mark.main) ui.fonts.bold else ui.fonts.regular;
        const wide = 22 + theme.textWidth(font, text, 13) + 18;
        if (legend_x + wide > right and legend_x > inner.x) {
            legend_x = inner.x;
            legend_y += legend_height;
        }
        rl.drawLineEx(.{ .x = legend_x, .y = legend_y + 8 }, .{ .x = legend_x + 16, .y = legend_y + 8 }, if (mark.main) 4 else 3, color);
        theme.text(font, text, legend_x + 22, legend_y, 13, theme.colors.label);
        legend_x += wide;
    }
}

/// as cores das marcas que não são o CG de agora nem os limites (a paleta de categorias dos gráficos, sem o azul e o
/// verde, que já são o CG e a faixa)
const mark_colors = [_]rl.Color{ theme.hex(0xd62728), theme.hex(0xff7f0e), theme.hex(0x9467bd), theme.hex(0x8c564b), theme.hex(0xe377c2), theme.hex(0x17becf), theme.hex(0x7f7f7f) };

const Scale = struct {
    low: f32,
    high: f32,
    x: f32,
    width: f32,

    fn at(scale: Scale, value: f32) f32 {
        return scale.x + scale.width * (value - scale.low) / (scale.high - scale.low);
    }
};

fn before(_: void, one: Mark, other: Mark) bool {
    return one.value < other.value;
}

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
