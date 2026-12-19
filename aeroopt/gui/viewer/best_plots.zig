//! Os gráficos de um avião da rodada (o melhor, ou o selecionado): o candidato é montado de novo e passa pelas
//! análises comuns (`manager`: o dimensionamento inicial, as polares, a estabilidade estática e dinâmica, a
//! decolagem da Missão, a tração, o desempenho e as cargas), com os valores padrão de cada uma, fora do laço da tela. Cada análise devolve o resultado em JSON e os
//! gráficos 2D são lidos pela peça comum (`plot.readChart`) e desenhados numa aba por análise. Nada fica gravado.
const std = @import("std");
const rl = @import("raylib");
const ui_kit = @import("ui");
const manager = @import("analysis");
const aircraft_model = @import("aircraft_model");
const evaluate = @import("../../evaluate/evaluate.zig");
const run_mod = @import("../../run/run.zig");

const widgets = ui_kit.widgets;
const theme = ui_kit.theme;
const plot = ui_kit.plot;
const jobs = ui_kit.jobs;

/// uma análise da lista: o nome no manager, o título da aba, os valores pedidos e, se só alguns gráficos interessam,
/// o começo dos títulos deles
const Analysis = struct {
    name: []const u8,
    title: [:0]const u8,
    request: []const u8 = "\"values\": {}",
    keep: []const []const u8 = &.{},
};

/// as análises de projeto, uma aba cada, na ordem das áreas do aerosim (a decolagem é a da Missão; dela ficam só os
/// gráficos da decolagem)
const analyses = [_]Analysis{
    .{ .name = "sizing", .title = "Dimensionamento inicial" },
    .{ .name = "wings", .title = "Aerodinâmica (polares)" },
    .{ .name = "stability", .title = "Estabilidade estática" },
    .{ .name = "estabilidade_dinamica", .title = "Estabilidade dinâmica" },
    .{ .name = "mission", .title = "Decolagem", .keep = &.{ "Decolagem", "Acionamento", "Folga" } },
    .{ .name = "thrust", .title = "Tração" },
    .{ .name = "envelope", .title = "Desempenho e envelope" },
    .{ .name = "loads", .title = "Cargas" },
};
const titles = blk: {
    var list: [analyses.len][:0]const u8 = undefined;
    for (analyses, 0..) |analysis, k| list[k] = analysis.title;
    break :blk list;
};

/// o resultado de uma análise: os gráficos ou o motivo de não ter rodado
const Tab = struct {
    arena: std.heap.ArenaAllocator = std.heap.ArenaAllocator.init(std.heap.page_allocator),
    charts: []const plot.Chart = &.{},
    failure: [200:0]u8 = [_:0]u8{0} ** 200,
    ready: std.atomic.Value(bool) = .init(false),
};

pub const BestPlots = struct {
    tabs: [analyses.len]Tab = [_]Tab{.{}} ** analyses.len,
    tab: usize = 0,
    job: jobs.Job = .{},
    stop: std.atomic.Value(bool) = .init(false),
    shown: ?usize = null, // a avaliação dos gráficos
    wanted: ?usize = null, // a pedida enquanto outra roda (roda em seguida)
    chart_height: f32 = 400,

    /// pede os gráficos da avaliação `index` (se outra roda, esta espera e roda em seguida)
    pub fn request(best_plots: *BestPlots, run: *const run_mod.Run, index: usize) void {
        if (best_plots.shown == index and !best_plots.job.running()) return;
        best_plots.wanted = index;
        if (best_plots.job.running()) {
            best_plots.stop.store(true, .release);
            return;
        }
        best_plots.begin(run);
    }

    fn begin(best_plots: *BestPlots, run: *const run_mod.Run) void {
        const index = best_plots.wanted orelse return;
        best_plots.wanted = null;
        best_plots.shown = index;
        best_plots.stop.store(false, .release);
        for (&best_plots.tabs) |*tab| {
            _ = tab.arena.reset(.free_all);
            tab.charts = &.{};
            tab.failure[0] = 0;
            tab.ready.store(false, .release);
        }
        _ = best_plots.job.start(work, .{ best_plots, run, index, ui_kit.system.io() });
    }

    /// recolhe a rodada que acabou e começa a pedida no meio dela (chamar a cada quadro)
    pub fn update(best_plots: *BestPlots, run: *const run_mod.Run) void {
        if (best_plots.job.finished() and best_plots.wanted != null) best_plots.begin(run);
    }

    /// espera a rodada acabar (antes de a rodada do aeroopt mudar)
    pub fn cancel(best_plots: *BestPlots) void {
        best_plots.stop.store(true, .release);
        best_plots.job.cancel();
        best_plots.wanted = null;
    }

    /// verdadeiro enquanto as análises rodam
    pub fn busy(best_plots: *const BestPlots) bool {
        return best_plots.job.running() or best_plots.wanted != null;
    }

    /// a altura que `draw` ocupa
    pub fn height(best_plots: *const BestPlots) f32 {
        const tab = &best_plots.tabs[best_plots.tab];
        const count: f32 = @floatFromInt(if (tab.ready.load(.acquire)) tab.charts.len else 0);
        return 34 + 38 + 16 + @max(1, @ceil(count / 2)) * (best_plots.chart_height + 12);
    }

    /// as abas e os gráficos da aba aberta, a partir de `rect.y`, na largura de `rect`
    pub fn draw(best_plots: *BestPlots, ui: *widgets.Ui, rect: rl.Rectangle) void {
        const box: rl.Rectangle = .{ .x = rect.x, .y = rect.y, .width = rect.width, .height = best_plots.height() };
        var title_buffer: [96:0]u8 = undefined;
        const title = if (best_plots.shown) |i| widgets.format(&title_buffer, "Gráficos do avião nº {d}", .{i + 1}) else widgets.format(&title_buffer, "Gráficos do melhor avião", .{});
        const inner = widgets.labeledCard(ui, box, title);
        _ = widgets.tabBar(ui, .{ .x = inner.x, .y = inner.y, .width = inner.width, .height = 34 }, &titles, &best_plots.tab, 13);
        const top = inner.y + 44;
        const tab = &best_plots.tabs[best_plots.tab];
        if (best_plots.shown == null) {
            theme.text(ui.fonts.regular, "aparecem sozinhos com o melhor avião no fim da rodada, ou do avião que se clica; não ficam gravados", inner.x, top, 14, theme.colors.muted);
            return;
        }
        if (!tab.ready.load(.acquire)) {
            theme.text(ui.fonts.regular, "rodando a análise...", inner.x, top, 14, theme.colors.muted);
            return;
        }
        if (tab.failure[0] != 0) {
            theme.text(ui.fonts.regular, std.mem.sliceTo(&tab.failure, 0), inner.x, top, 14, theme.hex(0xd62728));
            return;
        }
        const column_width = (inner.width - 12) / 2;
        for (tab.charts, 0..) |read, k| {
            const column: f32 = @floatFromInt(k % 2);
            const row: f32 = @floatFromInt(k / 2);
            plot.drawChart(ui, .{ .x = inner.x + column * (column_width + 12), .y = top + row * (best_plots.chart_height + 12), .width = column_width, .height = best_plots.chart_height }, read);
        }
    }
};

/// a rodada: monta o avião e passa por cada análise, uma aba por vez
fn work(best_plots: *BestPlots, run: *const run_mod.Run, index: usize, io: std.Io) void {
    var listed: [run_mod.max_genes]evaluate.Assignment = undefined;
    var designed = evaluate.assemble(run.items, std.heap.page_allocator, io, run.base, run_mod.assignments(run, index, &listed)) catch {
        for (&best_plots.tabs) |*tab| finish(tab, "o avião não se montou");
        return;
    };
    defer designed.deinit();
    const assembled = designed.plane orelse {
        for (&best_plots.tabs) |*tab| finish(tab, "o avião não se montou");
        return;
    };
    // o melhor avião é um documento só dele: as análises guardam aqui o que dividem entre si
    var workspace = manager.Workspace.init(std.heap.page_allocator);
    defer workspace.deinit();
    for (analyses, &best_plots.tabs) |analysis, *tab| {
        if (best_plots.stop.load(.acquire)) return finish(tab, "parado");
        runOne(analysis, &workspace, &assembled.plane, tab, &best_plots.stop, io) catch |failure| {
            if (tab.failure[0] == 0) _ = widgets.format(&tab.failure, "a análise parou: {s}", .{@errorName(failure)});
        };
        tab.ready.store(true, .release);
    }
}

fn finish(tab: *Tab, text: []const u8) void {
    _ = widgets.format(&tab.failure, "{s}", .{text});
    tab.ready.store(true, .release);
}

/// roda uma análise até o fim e lê os gráficos dela
fn runOne(analysis: Analysis, workspace: *manager.Workspace, aircraft: *const aircraft_model.aircraft.Aircraft, tab: *Tab, stop: *const std.atomic.Value(bool), io: std.Io) !void {
    const simulation = manager.find(analysis.name) orelse return error.UnknownAnalysis;
    var job: manager.Run = .{ .arena = std.heap.ArenaAllocator.init(std.heap.page_allocator), .aircraft = aircraft, .workspace = workspace, .stop = stop, .io = io };
    defer job.arena.deinit();
    const values = manager.Values.fromRequest(job.memory(), analysis.request);
    simulation.start(&job, values) catch {
        _ = widgets.format(&tab.failure, "não rodou: {s}", .{std.mem.sliceTo(&job.failure, 0)});
        return;
    };
    while (!(simulation.advance(&job) catch {
        _ = widgets.format(&tab.failure, "não rodou: {s}", .{std.mem.sliceTo(&job.failure, 0)});
        return;
    })) {
        if (stop.load(.acquire)) return error.Stopped;
    }
    const memory = tab.arena.allocator();
    var text: std.Io.Writer.Allocating = .init(memory);
    try simulation.result(&job, &text.writer);
    const reply = try std.json.parseFromSliceLeaky(std.json.Value, memory, text.written(), .{});
    var charts: std.ArrayList(plot.Chart) = .empty;
    if (reply == .object) if (reply.object.get("plots")) |list| if (list == .array) for (list.array.items) |item| {
        const read = (plot.readChart(memory, item) catch null) orelse continue;
        if (analysis.keep.len > 0) {
            const kept = for (analysis.keep) |prefix| {
                if (std.mem.startsWith(u8, read.title, prefix)) break true;
            } else false;
            if (!kept) continue;
        }
        try charts.append(memory, read);
    };
    tab.charts = charts.items;
}
