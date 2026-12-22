//! A aba Sensibilidade: roda a sensibilidade (`sensitivity.zig`) do avião selecionado fora do laço da tela e mostra
//! quanto cada variável contínua mexe na nota, a tabela com a inclinação, a curvatura e a tolerância, e um gráfico
//! nota × variável por variável (o modelo, os pontos avaliados e o avião).
const std = @import("std");
const rl = @import("raylib");
const ui_kit = @import("ui");
const run_mod = @import("../../run/run.zig");
const sensitivity = @import("../../run/sensitivity.zig");
const charts = @import("../optimize/charts.zig");
const page_workers = @import("../../run/page_workers.zig");

const widgets = ui_kit.widgets;
const theme = ui_kit.theme;
const plot = ui_kit.plot;
const jobs = ui_kit.jobs;

const gap: f32 = 16;
const plot_height: f32 = 320;

pub const Tab = struct {
    job: jobs.Job = .{},
    page_context: ?[]const u8 = null, // no navegador: o contexto da rodada, para a conta ir para um Web Worker
    page_running: bool = false,
    workers: page_workers.Workers = .{},
    stop: std.atomic.Value(bool) = .init(false),
    result: ?*sensitivity.Result = null, // o que a tela mostra
    pending: ?*sensitivity.Result = null, // o que a conta está fazendo
    settings: sensitivity.Settings = .{},
    asked: ?usize = null, // a avaliação pedida
    plots: ui_kit.scroll.ScrollArea = .{},
    saved: [300:0]u8 = [_:0]u8{0} ** 300, // onde o CSV do resultado foi gravado (vazio: não gravou)

    /// roda a sensibilidade da avaliação `index` (o resultado anterior fica até o novo chegar)
    pub fn request(tab: *Tab, run: *const run_mod.Run, index: usize, settings: sensitivity.Settings) void {
        if (tab.busy()) return;
        if (tab.pending == null) {
            tab.pending = std.heap.page_allocator.create(sensitivity.Result) catch return;
        }
        tab.settings = settings;
        tab.asked = index;
        tab.stop.store(false, .release);
        if (tab.page_context) |context_bytes| {
            const memory = std.heap.page_allocator;
            const asked = page_workers.encodeSensitivity(memory, run, index, run.evaluated.load(.acquire), settings) catch return;
            defer memory.free(asked);
            tab.workers.startSensitivity(context_bytes, asked);
            tab.page_running = true;
            return;
        }
        _ = tab.job.start(work, .{ tab, run, index, run.evaluated.load(.acquire), settings, ui_kit.system.io() });
    }

    fn work(tab: *Tab, run: *const run_mod.Run, index: usize, count: usize, settings: sensitivity.Settings, io: std.Io) void {
        const result = tab.pending.?;
        sensitivity.compute(run, io, index, count, settings, &tab.stop, result) catch {
            result.* = .{ .index = index };
            result.warn("sem memória", .{});
        };
    }

    /// recolhe a conta que acabou (chamar a cada quadro); verdadeiro quando um resultado novo chegou
    pub fn update(tab: *Tab) bool {
        if (tab.page_running) switch (tab.workers.takeSensitivity(tab.pending.?)) {
            .waiting => return false,
            .ready => tab.page_running = false,
            .failed => {
                tab.page_running = false;
                tab.pending.?.* = .{ .index = tab.asked orelse 0 };
                tab.pending.?.warn("a conta não terminou", .{});
            },
        } else if (!tab.job.finished()) return false;
        const fresh = tab.pending orelse return false;
        tab.pending = tab.result;
        tab.result = fresh;
        return true;
    }

    /// para a conta (a rodada vai mudar)
    pub fn cancel(tab: *Tab) void {
        tab.stop.store(true, .release);
        if (tab.page_running) tab.workers.stopSensitivity();
        tab.page_running = false;
        tab.job.cancel();
        _ = tab.update();
        if (tab.result) |shown| {
            std.heap.page_allocator.destroy(shown);
            tab.result = null;
        }
    }

    /// verdadeiro enquanto calcula
    pub fn busy(tab: *const Tab) bool {
        return tab.page_running or tab.job.running();
    }

    /// desenha a aba; `selected` é o avião selecionado na aba Otimizar
    pub fn draw(tab: *Tab, ui: *widgets.Ui, rect: rl.Rectangle, run: ?*const run_mod.Run, selected: ?usize, settings: sensitivity.Settings) void {
        const left_width: f32 = 380;
        const side: rl.Rectangle = .{ .x = rect.x + gap, .y = rect.y + gap, .width = left_width, .height = 250 };
        const inner = widgets.labeledCard(ui, side, "Avião");
        var buffer: [160:0]u8 = undefined;
        var y = inner.y + 6;
        if (run == null or selected == null) {
            _ = widgets.paragraph(ui.fonts.regular, "rode o otimizador e selecione um avião no mapa ou na tabela: a sensibilidade é dele", inner.x, y, inner.width, 15, theme.colors.label);
        } else {
            const i = selected.?;
            const chosen = run.?;
            theme.text(ui.fonts.regular, widgets.format(&buffer, "selecionado: nº {d}, nota {d:.2}", .{ i + 1, chosen.nota[i] }), inner.x, y, 15, theme.colors.ink);
            y += 24;
            theme.text(ui.fonts.regular, widgets.format(&buffer, "método: {s} (passo {d:.0} % da faixa)", .{ settings.method.label(), settings.step * 100 }), inner.x, y, 14, theme.colors.label);
            y += 22;
            theme.text(ui.fonts.regular, widgets.format(&buffer, "tolerância de fabricação: {d:.1} % do valor", .{settings.tolerance * 100}), inner.x, y, 14, theme.colors.label);
            y += 22;
            theme.text(ui.fonts.regular, "o método e o passo mudam em Configuração", inner.x, y, 13, theme.colors.muted);
            y += 30;
            const caption: [:0]const u8 = if (tab.busy()) "calculando..." else "Rodar a sensibilidade";
            if (widgets.primaryButton(ui, .{ .x = inner.x, .y = y, .width = inner.width, .height = 36 }, caption, !tab.busy())) {
                tab.request(chosen, i, settings);
            }
        }
        const right: rl.Rectangle = .{ .x = rect.x + left_width + 2 * gap, .y = rect.y, .width = rect.width - left_width - 2 * gap, .height = rect.height };
        const result = tab.result orelse {
            const box = widgets.labeledCard(ui, .{ .x = right.x, .y = right.y + gap, .width = @min(right.width - gap, 640), .height = 120 }, "Sensibilidade");
            const note: [:0]const u8 = if (tab.busy()) "avaliando os pontos em volta do avião..." else "aperte Rodar a sensibilidade: ela diz quanto a nota muda quando cada variável contínua sai do lugar";
            _ = widgets.paragraph(ui.fonts.regular, note, box.x, box.y + 8, box.width, 15, theme.colors.label);
            return;
        };
        tab.drawResult(ui, right, run, result);
    }

    fn drawResult(tab: *Tab, ui: *widgets.Ui, rect: rl.Rectangle, run: ?*const run_mod.Run, result: *const sensitivity.Result) void {
        const chosen = run orelse return;
        const width = rect.width - 2 * gap;
        const rows = result.rows[0..result.row_count];
        const columns: usize = if (width > 1100) 3 else 2;
        const plot_rows = (rows.len + columns - 1) / columns;
        const table_height = plot.tableHeight(rows.len);
        const bars_height = @max(220, 60 + 40 * @as(f32, @floatFromInt(rows.len)));
        const content_height = 110 + bars_height + table_height + @as(f32, @floatFromInt(plot_rows)) * (plot_height + gap) + 4 * gap;
        tab.plots.content_height = content_height;
        const top = tab.plots.begin(ui, rect);
        defer tab.plots.end(ui, rect, top + content_height);
        const x0 = rect.x + gap;
        var y = top + gap;

        // o resumo
        var buffer: [200:0]u8 = undefined;
        const head = widgets.labeledCard(ui, .{ .x = x0, .y = y, .width = width, .height = 110 }, widgets.format(&buffer, "Avião nº {d}: {s}", .{ result.index + 1, result.method.label() }));
        var line: [200:0]u8 = undefined;
        theme.text(ui.fonts.regular, widgets.format(&line, "nota {d:.3} ({s}); {d} pontos da rodada com as mesmas escolhas, {d} avaliados de novo ({d} não fecham), {d} no modelo", .{ result.base_nota, if (result.base_ok) "voo válido" else "voo inválido", result.history, result.fresh, result.failed, result.used }), head.x, head.y + 4, 14, theme.colors.ink);
        const spread = if (std.math.isFinite(result.sigma)) widgets.format(&line, "com {d:.1} % de tolerância em cada variável a nota varia ±{d:.3} (um desvio padrão){s}", .{ result.tolerance * 100, result.sigma, if (result.method == .morris) "" else if (result.quadratic) "; modelo com curvatura em todas" else "; alguma variável sem curvatura (poucos pontos que fecham)" }) else widgets.format(&line, "sem a dispersão da nota", .{});
        theme.text(ui.fonts.regular, spread, head.x, head.y + 28, 14, theme.colors.label);
        if (result.note().len > 0) theme.text(ui.fonts.regular, widgets.format(&line, "{s}", .{result.note()}), head.x, head.y + 52, 14, theme.hex(0xd62728)) else if (tab.saved[0] != 0) theme.text(ui.fonts.regular, widgets.format(&line, "CSV: {s}", .{std.mem.sliceTo(&tab.saved, 0)}), head.x, head.y + 52, 13, theme.colors.muted);
        y += 110 + gap;
        if (rows.len == 0) return;

        // quanto cada variável mexe na nota
        var labels: [sensitivity.max_variables][:0]const u8 = undefined;
        var label_buffers: [sensitivity.max_variables][64:0]u8 = undefined;
        var swings: [sensitivity.max_variables]f64 = undefined;
        var short_labels: [sensitivity.max_variables][:0]const u8 = undefined; // cabe na coluna da tabela
        var short_buffers: [sensitivity.max_variables][24:0]u8 = undefined;
        for (rows, 0..) |row, k| {
            labels[k] = geneLabel(chosen, row.gene, &label_buffers[k]);
            short_labels[k] = widgets.format(&short_buffers[k], "{s}", .{labels[k][0..@min(labels[k].len, 22)]});
            swings[k] = if (std.math.isFinite(row.swing)) row.swing else 0;
        }
        var bar_title: [64:0]u8 = undefined;
        charts.bars(ui, .{ .x = x0, .y = y, .width = width, .height = bars_height }, widgets.format(&bar_title, "Quanto mexe na nota (±{d:.0} % da faixa)", .{result.step * 100}), labels[0..rows.len], swings[0..rows.len], "{d:.3}");
        y += bars_height + gap;

        // a tabela
        const morris = result.method == .morris;
        const headers_model = [_][:0]const u8{ "variável", "valor", "∂N/∂x", "∂²N/∂x²", "nota em −h", "nota em +h", "± tolerância", "elasticidade", "por que não fecha" };
        const headers_morris = [_][:0]const u8{ "variável", "valor", "μ (∂N/∂x)", "μ*", "σ", "nota em −h", "nota em +h", "elasticidade", "passos" };
        var texts: [sensitivity.max_variables][9][48:0]u8 = undefined;
        var cells: [sensitivity.max_variables][9]plot.Cell = undefined;
        var table_rows: [sensitivity.max_variables][]const plot.Cell = undefined;
        const red = theme.hex(0xd62728);
        for (rows, 0..) |*row, k| {
            const t = &texts[k];
            cells[k][0] = .{ .text = short_labels[k] };
            cells[k][1] = .{ .text = widgets.format(&t[1], "{d:.4}", .{row.x0}) };
            cells[k][2] = .{ .text = numberText(&t[2], row.slope) };
            if (morris) {
                cells[k][3] = .{ .text = numberText(&t[3], row.mustar) };
                cells[k][4] = .{ .text = numberText(&t[4], row.sigma) };
                cells[k][5] = .{ .text = numberText(&t[5], row.minus) };
                cells[k][6] = .{ .text = numberText(&t[6], row.plus) };
                cells[k][7] = .{ .text = numberText(&t[7], row.elasticity) };
                cells[k][8] = .{ .text = widgets.format(&t[8], "{d}", .{row.near}) };
            } else {
                cells[k][3] = .{ .text = numberText(&t[3], row.curvature) };
                cells[k][4] = if (row.blocked[0]) .{ .text = widgets.format(&t[4], "não fecha", .{}), .color = red } else .{ .text = numberText(&t[4], row.minus) };
                cells[k][5] = if (row.blocked[1]) .{ .text = widgets.format(&t[5], "não fecha", .{}), .color = red } else .{ .text = numberText(&t[5], row.plus) };
                const loss = @min(row.tol_minus, row.tol_plus);
                cells[k][6] = .{ .text = numberText(&t[6], loss) };
                cells[k][7] = .{ .text = numberText(&t[7], row.elasticity) };
                const why = row.why();
                cells[k][8] = .{ .text = if (row.blocked[0] or row.blocked[1]) widgets.format(&t[8], "{s}", .{why[0..@min(why.len, 46)]}) else widgets.format(&t[8], "", .{}), .color = red };
            }
            table_rows[k] = &cells[k];
        }
        plot.table(ui, .{ .x = x0, .y = y, .width = width, .height = table_height }, "Sensibilidade de cada variável", if (morris) &headers_morris else &headers_model, table_rows[0..rows.len], &.{ 0.17, 0.07, 0.08, 0.08, 0.08, 0.08, 0.08, 0.08, 0.28 });
        y += table_height + gap;

        // nota × variável
        const plot_width = (width - gap * @as(f32, @floatFromInt(columns - 1))) / @as(f32, @floatFromInt(columns));
        for (rows, 0..) |*row, k| {
            const column: f32 = @floatFromInt(k % columns);
            const line_index: f32 = @floatFromInt(k / columns);
            const box: rl.Rectangle = .{ .x = x0 + column * (plot_width + gap), .y = y + line_index * (plot_height + gap), .width = plot_width, .height = plot_height };
            var valid_x: [sensitivity.max_axis_points]f64 = undefined;
            var valid_y: [sensitivity.max_axis_points]f64 = undefined;
            var failed_x: [sensitivity.max_axis_points]f64 = undefined;
            var failed_y: [sensitivity.max_axis_points]f64 = undefined;
            var valid_count: usize = 0;
            var failed_count: usize = 0;
            for (row.axis_x[0..row.axis_len], row.axis_y[0..row.axis_len]) |x, value| {
                if (std.math.isFinite(value)) {
                    valid_x[valid_count] = x;
                    valid_y[valid_count] = value;
                    valid_count += 1;
                } else {
                    failed_x[failed_count] = x;
                    failed_y[failed_count] = result.base_nota;
                    failed_count += 1;
                }
            }
            const base_x = [_]f64{row.x0};
            const base_y = [_]f64{result.base_nota};
            var x_label: [64:0]u8 = undefined;
            const gene = chosen.genes[row.gene];
            plot.lines(ui, box, .{ .title = labels[k], .x_label = if (gene.unit.len > 0) widgets.format(&x_label, "{s} ({s})", .{ gene.label, gene.unit }) else labels[k], .y_label = "nota" }, &.{
                .{ .name = "modelo", .xs = row.curve_x[0..row.curve_len], .ys = row.curve_y[0..row.curve_len], .color = theme.plotColor(0) },
                .{ .name = "avaliados", .xs = valid_x[0..valid_count], .ys = valid_y[0..valid_count], .points = true, .color = theme.hex(0x2ca02c) },
                .{ .name = "não fecha", .xs = failed_x[0..failed_count], .ys = failed_y[0..failed_count], .points = true, .color = red },
                .{ .name = "avião", .xs = &base_x, .ys = &base_y, .points = true, .marker = .star, .color = theme.colors.ink },
            });
        }
    }
};

fn geneLabel(run: *const run_mod.Run, gene_index: usize, buffer: *[64:0]u8) [:0]const u8 {
    const gene = run.genes[gene_index];
    return widgets.format(buffer, "{s}", .{gene.label[0..@min(gene.label.len, 40)]});
}

fn numberText(buffer: *[48:0]u8, value: f64) [:0]const u8 {
    if (!std.math.isFinite(value)) return widgets.format(buffer, "—", .{});
    const magnitude = @abs(value);
    return if (magnitude != 0 and (magnitude < 1e-3 or magnitude >= 1e5)) widgets.format(buffer, "{e:.2}", .{value}) else widgets.format(buffer, "{d:.4}", .{value});
}
