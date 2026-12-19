//! O gráfico dos voos gravados: cada página (`record/pages.zig`) vira curvas do gráfico da capacidade gui
//! (`gui/plot.zig`, `lines`), com a mesma grade, legenda, valores sob o mouse e menu de exportar do aerosim.
const std = @import("std");
const rl = @import("raylib");
const gui = @import("ui");
const pages = @import("../record/pages.zig");
const datalog = @import("../record/datalog.zig");

/// pontos no máximo por curva (um voo longo tem dezenas de milhares de linhas; a tela não mostra mais que isto)
const max_points = 4000;

/// as curvas de uma página, já na escala pedida (`x_scale`, `scale`) e reduzidas a `max_points`; dona da memória delas
pub const Curves = struct {
    arena: std.heap.ArenaAllocator,
    series: []gui.plot.Series = &.{},
    page: ?usize = null,

    /// sem curvas; a memória vem de `gpa`
    pub fn init(gpa: std.mem.Allocator) Curves {
        return .{ .arena = .init(gpa) };
    }

    /// libera as curvas
    pub fn deinit(curves: *Curves) void {
        curves.arena.deinit();
    }

    /// esquece as curvas (o arquivo mudou)
    pub fn clear(curves: *Curves) void {
        _ = curves.arena.reset(.retain_capacity);
        curves.series = &.{};
        curves.page = null;
    }

    /// monta as curvas da página `index` de `pages.all` com as colunas de `table`; nada se já for a página montada
    pub fn select(curves: *Curves, index: usize, table: *const datalog.Table) !void {
        if (curves.page == index) return;
        curves.clear();
        const page = &pages.all[index];
        const xs = table.col(page.x) orelse return;
        const memory = curves.arena.allocator();
        const stride = @max(1, xs.len / max_points);
        const count = (xs.len + stride - 1) / stride;
        const scaled_x = try scaled(memory, xs, page.x_scale, stride, count);
        var list: std.ArrayList(gui.plot.Series) = .empty;
        for (page.ys) |wanted| {
            const ys = table.col(wanted.col) orelse continue;
            if (ys.len < xs.len) continue;
            try list.append(memory, .{ .name = wanted.label, .xs = scaled_x, .ys = try scaled(memory, ys, wanted.scale, stride, count) });
        }
        curves.series = list.items;
        curves.page = index;
    }
};

fn scaled(memory: std.mem.Allocator, values: []const f64, factor: f64, stride: usize, count: usize) ![]f64 {
    const out = try memory.alloc(f64, count);
    for (out, 0..) |*value, k| value.* = values[k * stride] * factor;
    return out;
}

/// desenha a página `page` com as curvas de `curves` no retângulo `rect`
pub fn draw(chart: *gui.widgets.Ui, rect: rl.Rectangle, page: *const pages.Page, curves: *const Curves) void {
    gui.plot.lines(chart, rect, .{ .title = page.title, .x_label = page.xlabel, .y_label = page.ylabel, .equal_axes = page.equal_axes }, curves.series);
}
