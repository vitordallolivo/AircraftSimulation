//! Uma régua: a faixa permitida, a faixa em que se espera ficar e as marcas (o CG de agora, o ponto neutro...), com o
//! valor escrito em cada uma. Embaixo, a escala do eixo e a mesma escala em metros.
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

const label_rows = 3;
const label_height = 18;
const bar_height = 30;
const max_labels = 16;

/// a altura do cartão da régua
pub const height: f32 = 34 + 8 + label_rows * label_height + 6 + bar_height + 44 + 14;

/// a régua num cartão que ocupa `rect`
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

    const bar_y = inner.y + label_rows * label_height + 6;
    const failure = theme.colors.failure;
    const ok = theme.colors.ok;
    rl.drawRectangleRec(.{ .x = inner.x, .y = bar_y, .width = inner.width, .height = bar_height }, .{ .r = failure.r, .g = failure.g, .b = failure.b, .a = 40 });
    const front = scale.at(ruler.allowed[0]);
    const aft = scale.at(ruler.allowed[1]);
    if (aft > front) rl.drawRectangleRec(.{ .x = front, .y = bar_y, .width = aft - front, .height = bar_height }, .{ .r = ok.r, .g = ok.g, .b = ok.b, .a = 90 });
    const ahead = scale.at(ruler.expected[0]);
    const behind = scale.at(ruler.expected[1]);
    if (behind > ahead) rl.drawRectangleRec(.{ .x = ahead, .y = bar_y + 9, .width = behind - ahead, .height = bar_height - 18 }, theme.colors.accent);

    // os nomes em cima, cada um na primeira linha em que cabe sem encostar no vizinho
    std.mem.sort(Mark, labels[0..count], {}, before);
    var taken = [_]f32{inner.x - 1} ** label_rows;
    for (labels[0..count]) |mark| {
        if (!std.math.isFinite(mark.value)) continue;
        const x = scale.at(mark.value);
        const color = if (mark.main) theme.colors.accent else theme.colors.label;
        const font = if (mark.main) ui.fonts.bold else ui.fonts.regular;
        var buffer: [96]u8 = undefined;
        const text = widgets.format(&buffer, "{s} {d:.3}", .{ mark.name, mark.value });
        const wide = theme.textWidth(font, text, 13);
        const left = std.math.clamp(x - wide / 2, inner.x, @max(inner.x, inner.x + inner.width - wide));
        var row: usize = 0;
        while (row + 1 < label_rows and left < taken[row]) row += 1;
        taken[row] = left + wide + 10;
        const y = bar_y - 6 - label_height * @as(f32, @floatFromInt(row + 1));
        theme.text(font, text, left, y, 13, color);
        const thick: f32 = if (mark.main) 3 else 1.5;
        rl.drawLineEx(.{ .x = x, .y = y + label_height - 2 }, .{ .x = x, .y = bar_y + bar_height + 3 }, thick, color);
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
            theme.text(ui.fonts.regular, length, x - theme.textWidth(ui.fonts.regular, length, 12) / 2, below + 20, 12, theme.colors.muted);
        }
    }
    const right = inner.x + inner.width;
    theme.text(ui.fonts.regular, ruler.unit, right - theme.textWidth(ui.fonts.regular, ruler.unit, 12), below + 2, 12, theme.colors.muted);
    if (ruler.length > 0) theme.text(ui.fonts.regular, "m", right - theme.textWidth(ui.fonts.regular, "m", 12), below + 20, 12, theme.colors.muted);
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
