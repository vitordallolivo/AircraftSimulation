//! Os gráficos da aba Otimizar que não dependem da tela: os eixos do mapa (as variáveis livres e as grandezas do
//! resultado), as colunas refeitas a cada quadro, o caminho da busca (coordenadas paralelas) e as barras.
const std = @import("std");
const rl = @import("raylib");
const ui_kit = @import("ui");
const theme = ui_kit.theme;
const widgets = ui_kit.widgets;
const numbers = ui_kit.numbers;
const plot = ui_kit.plot;
const run_mod = @import("../../run/run.zig");

const max_evaluations = run_mod.max_evaluations;

/// as grandezas do resultado que o mapa pode usar como eixo (depois das variáveis livres)
pub const Result = enum {
    pv,
    cp,
    mtow,
    ee,
    nota,
    span,
    battery,

    pub fn label(result: Result) [:0]const u8 {
        return switch (result) {
            .pv => "PV (kg)",
            .cp => "carga paga (kg)",
            .mtow => "MTOW (kg)",
            .ee => "EE",
            .nota => "nota",
            .span => "envergadura (m)",
            .battery => "bateria (kg)",
        };
    }
};

/// um eixo do mapa: uma variável livre (o gene) ou uma grandeza do resultado
pub const Axis = union(enum) {
    gene: usize,
    result: Result,
};

/// o valor do eixo para a avaliação `i` (uma lista vira o índice da opção)
pub fn axisValue(run: *const run_mod.Run, axis: Axis, i: usize) f64 {
    return switch (axis) {
        .gene => |j| run.values[i][j],
        .result => |result| switch (result) {
            .pv => run.empty[i],
            .cp => run.mtow[i] - run.empty[i],
            .mtow => run.mtow[i],
            .ee => if (run.empty[i] > 0) (run.mtow[i] - run.empty[i]) / run.empty[i] else std.math.nan(f64),
            .nota => run.nota[i],
            .span => run.span[i],
            .battery => run.battery[i],
        },
    };
}

/// quantos eixos há: as variáveis e as grandezas
pub fn axisCount(run: *const run_mod.Run) usize {
    return run.gene_count + std.meta.fields(Result).len;
}

pub fn axisAt(run: *const run_mod.Run, index: usize) Axis {
    if (index < run.gene_count) return .{ .gene = index };
    return .{ .result = @enumFromInt(index - run.gene_count) };
}

/// o nome do eixo (a variável com a unidade)
pub fn axisLabel(run: *const run_mod.Run, axis: Axis, buffer: *[64:0]u8) [:0]const u8 {
    return switch (axis) {
        .gene => |j| blk: {
            const gene = run.genes[j];
            if (gene.kind == .list) break :blk widgets.format(buffer, "{s} (opção)", .{gene.label});
            if (gene.unit.len > 0) break :blk widgets.format(buffer, "{s} ({s})", .{ gene.label, gene.unit });
            break :blk widgets.format(buffer, "{s}", .{gene.label});
        },
        .result => |result| widgets.format(buffer, "{s}", .{result.label()}),
    };
}

/// as colunas dos gráficos, refeitas a cada quadro a partir da rodada
pub const Columns = struct {
    index: [max_evaluations]f64 = undefined, // número da avaliação
    valid_x: [max_evaluations]f64 = undefined,
    valid_y: [max_evaluations]f64 = undefined,
    invalid_x: [max_evaluations]f64 = undefined,
    invalid_y: [max_evaluations]f64 = undefined,
    best_y: [max_evaluations]f64 = undefined, // a melhor nota até a avaliação
    valid_count: usize = 0,
    invalid_count: usize = 0,
    count: usize = 0,
    path: [max_evaluations]usize = undefined, // as avaliações que foram a melhor até ali (o caminho da busca)
    path_count: usize = 0,
    order: [max_evaluations]usize = undefined, // os aviões distintos, do melhor para o pior
    order_count: usize = 0,
};

pub fn padded(range: numbers.Range, fraction: f64) numbers.Range {
    const span = if (range.high > range.low) range.high - range.low else @max(@abs(range.high), 1) * 0.1;
    return .{ .low = range.low - fraction * span, .high = range.high + fraction * span };
}

/// o caminho da busca (coordenadas paralelas): um eixo por variável livre e a nota; cada avião é uma linha, a cor é
/// a geração (claro → escuro), o caminho dos melhores até ali em preto e o selecionado em vermelho
pub fn drawPaths(ui: *widgets.Ui, rect: rl.Rectangle, run: *const run_mod.Run, columns: *const Columns, selected: ?usize) void {
    const inner = widgets.card(ui, rect, "Caminho da busca");
    const axes = run.gene_count + 1;
    if (axes < 2 or columns.count == 0) return;
    const area: rl.Rectangle = .{ .x = inner.x + 20, .y = inner.y + 8, .width = inner.width - 40, .height = inner.height - 70 };
    const step = area.width / @as(f32, @floatFromInt(axes - 1));
    var nota_low = std.math.inf(f64);
    var nota_high = -std.math.inf(f64);
    for (0..columns.count) |i| if (!std.math.isNan(run.nota[i])) {
        nota_low = @min(nota_low, run.nota[i]);
        nota_high = @max(nota_high, run.nota[i]);
    };
    if (!(nota_high > nota_low)) {
        nota_low = 0;
        nota_high = 1;
    }
    const Position = struct {
        fn of(r: *const run_mod.Run, i: usize, axis: usize, low: f64, high: f64) f64 {
            if (axis == r.gene_count) return if (std.math.isNan(r.nota[i])) std.math.nan(f64) else (r.nota[i] - low) / (high - low);
            const gene = r.genes[axis];
            const value = r.values[i][axis];
            if (gene.kind == .list) return if (gene.options.len > 1) value / @as(f64, @floatFromInt(gene.options.len - 1)) else 0.5;
            return if (gene.upper > gene.lower) (value - gene.lower) / (gene.upper - gene.lower) else 0.5;
        }
    };
    const generations: f32 = @floatFromInt(@max(run.generations_done.load(.acquire), 1));
    const Line = struct {
        fn draw(r: *const run_mod.Run, box: rl.Rectangle, spacing: f32, i: usize, count: usize, low: f64, high: f64, color: rl.Color, thickness: f32) void {
            var previous: ?rl.Vector2 = null;
            for (0..count) |axis| {
                const position = Position.of(r, i, axis, low, high);
                if (std.math.isNan(position)) {
                    previous = null;
                    continue;
                }
                const point: rl.Vector2 = .{ .x = box.x + spacing * @as(f32, @floatFromInt(axis)), .y = box.y + box.height * (1 - @as(f32, @floatCast(std.math.clamp(position, 0, 1)))) };
                if (previous) |from| rl.drawLineEx(from, point, thickness, color);
                previous = point;
            }
        }
    };
    for (0..columns.count) |i| {
        var color = plot.ramp(1 - @as(f32, @floatFromInt(run.generation_of[i])) / generations);
        color.a = 70;
        Line.draw(run, area, step, i, axes, nota_low, nota_high, color, 1.2);
    }
    for (columns.path[0..columns.path_count], 0..) |i, k| {
        const last = k + 1 == columns.path_count;
        var color = theme.colors.ink;
        color.a = @intFromFloat(90 + 165 * @as(f32, @floatFromInt(k + 1)) / @as(f32, @floatFromInt(columns.path_count)));
        Line.draw(run, area, step, i, axes, nota_low, nota_high, color, if (last) 3.2 else 1.8);
    }
    if (selected) |i| if (i < columns.count) Line.draw(run, area, step, i, axes, nota_low, nota_high, theme.hex(0xd62728), 2.5);
    // os eixos, os nomes e as pontas
    var buffer: [48:0]u8 = undefined;
    for (0..axes) |axis| {
        const x = area.x + step * @as(f32, @floatFromInt(axis));
        rl.drawLineEx(.{ .x = x, .y = area.y }, .{ .x = x, .y = area.y + area.height }, 1.5, theme.colors.line);
        const name: []const u8 = if (axis == run.gene_count) "nota" else run.genes[axis].label;
        // o nome cabe nas três alturas alternadas (cortado com "…" sem partir um acento)
        const shown = widgets.fitted(ui.fonts.regular, name, 12, @max(step * 3 - 10, 40), &buffer);
        const text_width = theme.textWidth(ui.fonts.regular, shown, 12);
        const label_x = std.math.clamp(x - text_width / 2, inner.x, inner.x + inner.width - text_width);
        // os nomes alternam em duas alturas para não se encostarem
        theme.text(ui.fonts.regular, shown, label_x, area.y + area.height + 8 + @as(f32, @floatFromInt(axis % 3)) * 15, 12, theme.colors.label);
        if (axis < run.gene_count and run.genes[axis].kind != .list) {
            theme.text(ui.fonts.mono, widgets.format(&buffer, "{d:.3}", .{run.genes[axis].upper}), x + 3, area.y - 2, 11, theme.colors.muted);
            theme.text(ui.fonts.mono, widgets.format(&buffer, "{d:.3}", .{run.genes[axis].lower}), x + 3, area.y + area.height - 12, 11, theme.colors.muted);
        }
    }
}

/// barras horizontais retas, de uma cor só, todas a partir do zero (o comprimento é o valor), com a escala embaixo
/// e o valor no fim de cada barra
pub fn bars(ui: *widgets.Ui, rect: rl.Rectangle, title: [:0]const u8, labels: []const [:0]const u8, values: []const f64, comptime value_format: []const u8) void {
    const inner = widgets.card(ui, rect, title);
    var high: f64 = 0;
    for (values) |v| high = @max(high, v);
    if (!(high > 0)) high = 1;
    const step = numbers.niceStep(high, 5);
    const axis_high = @ceil(high / step) * step;
    const label_width: f32 = 270;
    const scale_height: f32 = 24;
    const area: rl.Rectangle = .{ .x = inner.x + label_width, .y = inner.y + 4, .width = inner.width - label_width - 60, .height = inner.height - scale_height - 8 };
    var buffer: [32]u8 = undefined;
    // escala: grade e marcas
    var tick: f64 = 0;
    while (tick <= axis_high + step * 1e-9) : (tick += step) {
        const x = area.x + @as(f32, @floatCast(tick / axis_high)) * area.width;
        rl.drawLineEx(.{ .x = x, .y = area.y }, .{ .x = x, .y = area.y + area.height }, 1, if (tick == 0) theme.colors.line else theme.colors.grid);
        const text = if (step >= 1) widgets.format(&buffer, "{d:.0}", .{tick}) else widgets.format(&buffer, "{d:.2}", .{tick});
        theme.text(ui.fonts.mono, text, x - theme.textWidth(ui.fonts.mono, text, 12) / 2, area.y + area.height + 6, 12, theme.colors.muted);
    }
    const n: f32 = @floatFromInt(labels.len);
    const slot = area.height / n;
    const thickness = @min(slot * 0.6, 28);
    for (labels, values, 0..) |caption, value, i| {
        const y = area.y + (@as(f32, @floatFromInt(i)) + 0.5) * slot - thickness / 2;
        theme.text(ui.fonts.regular, caption, inner.x + 6, y + (thickness - 14) / 2, 14, theme.colors.label);
        const length = area.width * @as(f32, @floatCast(value / axis_high));
        rl.drawRectangleRec(.{ .x = area.x, .y = y, .width = length, .height = thickness }, theme.plotColor(1));
        theme.text(ui.fonts.mono, widgets.format(&buffer, value_format, .{value}), area.x + length + 8, y + (thickness - 14) / 2, 14, theme.colors.ink);
    }
}
