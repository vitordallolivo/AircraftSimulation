//! A tela do aeroopt: à esquerda o problema (`problem_panel.zig`: o projeto, abrir e gravar o `.opt.json`, um botão
//! por parte com o resumo ao lado e Otimizar/Parar); à direita a rodada (`run.zig`): quantos aviões passaram em cada
//! etapa, a convergência, o mapa dos aviões colorido pela nota, o MTOW de cada ponto, por que os aviões não fecham e
//! a tabela dos melhores. A rodada anda fora do laço da tela; cada quadro lê o que ela já avaliou.
const std = @import("std");
const rl = @import("raylib");
const ui_kit = @import("ui");
const design = @import("design");
const theme = ui_kit.theme;
const widgets = ui_kit.widgets;
const plot = ui_kit.plot;
const numbers = ui_kit.numbers;
const jobs = ui_kit.jobs;
const run_mod = @import("run.zig");
const link = @import("project_link.zig");
const inputs = @import("inputs.zig");

const panel_mod = @import("problem_panel.zig");

const tabs = [_][:0]const u8{ "Otimizar", "Sensibilidade" };
const max_evaluations = run_mod.max_evaluations;

/// as colunas dos gráficos, refeitas a cada quadro a partir da rodada (só os aviões que montaram)
const Columns = struct {
    index: [max_evaluations]f64 = undefined, // número da avaliação
    mtow: [max_evaluations]f64 = undefined,
    map_x: [max_evaluations]f64 = undefined,
    map_y: [max_evaluations]f64 = undefined,
    score: [max_evaluations]f64 = undefined,
    which: [max_evaluations]usize = undefined, // a avaliação de cada ponto
    count: usize = 0,
    generation_axis: [run_mod.max_generations]f64 = undefined,
};

pub const Screen = struct {
    panel: panel_mod.Panel = .{},
    tab: usize = 0,
    sidebar: widgets.Splitter = .{ .width = 420 }, // a largura da esquerda (arrastar a divisa muda)
    run: ?*run_mod.Run = null, // grande demais para a pilha: nasce no primeiro Otimizar
    columns: ?*Columns = null,
    job: jobs.Job = .{},
    scroll: f32 = 0,
    plots: ui_kit.scroll.ScrollArea = .{}, // a coluna dos gráficos
    generations_override: usize = 0, // gerações pedidas na linha de comando (prints curtos)

    /// a primeira mensagem da esquerda
    pub fn start(screen: *Screen) void {
        _ = widgets.format(&screen.panel.message, "abra o projeto da sprint (o avião de partida) e aperte Otimizar", .{});
    }

    /// abre um problema (`.opt.json`) ou um projeto da sprint pela linha de comando ou pela página
    pub fn openFile(screen: *Screen, path: []const u8) void {
        screen.panel.openAny(path);
    }

    /// verdadeiro enquanto a rodada anda (o print espera ela acabar)
    pub fn busy(screen: *Screen) bool {
        return screen.job.running();
    }

    /// os prints: `acao=pontuacao`, `variaveis`, `restricoes`, `categorias` ou `configuracao` abre o submenu;
    /// `acao=otimizar` começa a rodada
    pub fn command(screen: *Screen, action: []const u8) void {
        const names = [_][]const u8{ "pontuacao", "variaveis", "restricoes", "categorias", "configuracao" };
        for (names, 0..) |name, i| if (std.mem.eql(u8, name, action)) screen.panel.openPart(@enumFromInt(i));
        if (std.mem.startsWith(u8, action, "lista:")) screen.panel.openListByKey(action[6..]); // a lista marcável de uma variável
        if (std.mem.startsWith(u8, action, "geracoes=")) screen.generations_override = std.fmt.parseInt(usize, action[9..], 10) catch 0;
        if (std.mem.startsWith(u8, action, "problema=")) screen.panel.openFile(action[9..]); // o .opt.json, com o projeto já aberto
        if (std.mem.eql(u8, action, "otimizar")) screen.optimize();
    }

    /// as opções das variáveis de lista (os perfis, motores, hélices... do projeto e do catálogo)
    const Lists = struct {
        project: ?*design.store.Project,
        pub fn optionsOf(lists: Lists, memory: std.mem.Allocator, key: []const u8) ![]const []const u8 {
            const item = inputs.find(key) orelse return &.{};
            return link.available(memory, ui_kit.system.io(), lists.project, item);
        }
    };

    /// começa a rodada com o problema e o projeto abertos
    fn optimize(screen: *Screen) void {
        const panel = &screen.panel;
        if (screen.job.running()) return;
        const problem = if (panel.problem) |*opened| opened else return;
        const project = if (panel.project_data) |*opened| opened else {
            _ = widgets.format(&panel.message, "abra o projeto da sprint: é dele que sai o avião de partida", .{});
            return;
        };
        if (screen.run == null) {
            screen.run = std.heap.page_allocator.create(run_mod.Run) catch return;
            screen.run.?.* = .{};
            screen.columns = std.heap.page_allocator.create(Columns) catch return;
            screen.columns.?.* = .{};
        }
        const run = screen.run.?;
        run_mod.prepare(run, ui_kit.system.io(), problem, project.root, Lists{ .project = project }) catch |failure| {
            _ = widgets.format(&panel.message, "a rodada não começou: {s}", .{switch (failure) {
                error.NoProject => "sem projeto",
                error.NoFreeVariable => "nenhuma variável livre",
                error.TooManyVariables => "mais de 32 variáveis livres",
                error.EmptyList => "uma variável de lista sem opções",
                error.NoScoring => "a pontuação não abriu",
                error.OutOfMemory => "sem memória",
            }});
            return;
        };
        if (screen.generations_override > 0) run.generations = screen.generations_override;
        panel.running = true;
        panel.progress = 0;
        _ = widgets.format(&panel.message, "rodando: {d} variáveis, {d} aviões por geração, {d} gerações", .{ run.gene_count, run.population, run.generations });
        _ = screen.job.start(run_mod.execute, .{ run, ui_kit.system.io() });
    }

    /// acompanha a rodada: o andamento na esquerda e o fim
    fn follow(screen: *Screen) void {
        const run = screen.run orelse return;
        const panel = &screen.panel;
        const done = run.evaluated.load(.acquire);
        if (screen.job.running()) {
            panel.progress = @as(f32, @floatFromInt(done)) / @as(f32, @floatFromInt(@max(run.total(), 1)));
        }
        if (screen.job.finished()) {
            panel.running = false;
            panel.progress = 1;
            var feasible: usize = 0;
            for (0..done) |i| feasible += @intFromBool(run.ok[i]);
            const stopped = run.stop.load(.acquire);
            if (run.best(done)) |best| {
                _ = widgets.format(&panel.message, "{s}: {d} aviões, {d} fecham; melhor nota {d:.2} (MTOW {d:.3} kg)", .{ if (stopped) "parada" else "fim", done, feasible, run.nota[best], run.mtow[best] });
            } else {
                _ = widgets.format(&panel.message, "{s}: {d} aviões, nenhum se montou", .{ if (stopped) "parada" else "fim", done });
            }
        }
    }

    /// desenha a tela inteira e trata o mouse
    pub fn draw(screen: *Screen, ui: *widgets.Ui, width: f32, height: f32) void {
        screen.follow();
        rl.clearBackground(theme.colors.background);
        // com um submenu ou a janela de arquivo aberta, a tela de baixo não recebe o clique nem a roda
        const modal = screen.panel.modal();
        const clicked = ui.clicked;
        const wheel = ui.wheel;
        if (modal) {
            ui.clicked = false;
            ui.wheel = 0;
        }
        const top = widgets.header_height + 38;
        if (screen.tab == 0) {
            screen.sidebar.update(ui, 0, top, height - top, 320, width - 360);
            const sidebar_width = screen.sidebar.width;
            switch (screen.panel.drawSidebar(ui, .{ .x = 0, .y = top, .width = sidebar_width, .height = height - top })) {
                .optimize => screen.optimize(),
                .stop => if (screen.run) |run| run.stop.store(true, .release),
                .none => {},
            }
            screen.drawResults(ui, .{ .x = sidebar_width, .y = top, .width = width - sidebar_width, .height = height - top });
            screen.sidebar.draw(0, top, height - top);
        } else {
            const box: rl.Rectangle = .{ .x = 40, .y = top + 40, .width = 620, .height = 150 };
            const inner = widgets.labeledCard(ui, box, "Sensibilidade");
            theme.text(ui.fonts.regular, "esta aba ainda não foi feita; o desenho segue o mesmo tema", inner.x, inner.y + 10, 15, theme.colors.label);
        }
        var subtitle_buffer: [160]u8 = undefined;
        const subtitle = if (screen.panel.path_len > 0)
            widgets.format(&subtitle_buffer, "{s}", .{screen.panel.fileName()})
        else if (screen.panel.problem != null)
            widgets.format(&subtitle_buffer, "problema do projeto (não gravado)", .{})
        else
            widgets.format(&subtitle_buffer, "nenhum problema aberto", .{});
        _ = widgets.header(ui, width, "AeroOpt", &.{}, "", subtitle);
        _ = widgets.tabBar(ui, .{ .x = 0, .y = widgets.header_height, .width = width, .height = 38 }, &tabs, &screen.tab, 14);
        if (modal) {
            ui.clicked = clicked;
            ui.wheel = wheel;
        }
        screen.panel.drawModal(ui, .{ .x = 0, .y = 0, .width = width, .height = height });
    }

    /// refaz as colunas dos gráficos com o que a rodada já avaliou
    fn refreshColumns(screen: *Screen, count: usize) void {
        const run = screen.run.?;
        const columns = screen.columns.?;
        // o mapa: as duas primeiras variáveis contínuas (com uma só, o MTOW no eixo de cima)
        var axes: [2]?usize = .{ null, null };
        for (run.genes[0..run.gene_count], 0..) |gene, j| {
            if (gene.kind == .list) continue;
            if (axes[0] == null) axes[0] = j else if (axes[1] == null) axes[1] = j;
        }
        columns.count = 0;
        for (0..count) |i| {
            if (std.math.isNan(run.score[i])) continue;
            const k = columns.count;
            columns.index[k] = @floatFromInt(i + 1);
            columns.mtow[k] = run.mtow[i];
            columns.score[k] = run.score[i];
            columns.map_x[k] = if (axes[0]) |j| run.values[i][j] else @floatFromInt(i + 1);
            columns.map_y[k] = if (axes[1]) |j| run.values[i][j] else run.mtow[i];
            columns.which[k] = i;
            columns.count += 1;
        }
        for (0..run.generations) |g| columns.generation_axis[g] = @floatFromInt(g + 1);
    }

    fn drawResults(screen: *Screen, ui: *widgets.Ui, rect: rl.Rectangle) void {
        const run = screen.run orelse {
            const inner = widgets.labeledCard(ui, .{ .x = rect.x + 20, .y = rect.y + 20, .width = @min(rect.width - 40, 640), .height = 120 }, "Rodada");
            theme.text(ui.fonts.regular, "abra o projeto da sprint e aperte Otimizar: os gráficos aparecem enquanto os aviões são avaliados", inner.x, inner.y + 10, 15, theme.colors.label);
            return;
        };
        const count = run.evaluated.load(.acquire);
        screen.refreshColumns(count);
        const columns = screen.columns.?;
        const gap: f32 = 12;
        const column_width = (rect.width - 3 * gap) / 2;
        const row_height: f32 = 400;
        const content_height = 3 * (row_height + gap) + gap;
        screen.plots.content_height = content_height;
        if (screen.scroll > 0) { // a rolagem pedida na linha de comando (prints)
            screen.plots.offset = screen.scroll;
            screen.scroll = 0;
        }
        const top = screen.plots.begin(ui, rect);
        defer screen.plots.end(ui, rect, top + content_height);
        const x0 = rect.x + gap;
        const x1 = x0 + column_width + gap;
        var y = top + gap;

        var stage_count: [run_mod.stage_names.len]f64 = @splat(0);
        stage_count[0] = @floatFromInt(count);
        stage_count[1] = @floatFromInt(columns.count);
        for (0..count) |i| stage_count[2] += @floatFromInt(@intFromBool(run.ok[i]));
        bars(ui, .{ .x = x0, .y = y, .width = column_width, .height = row_height }, "Funil das etapas", &run_mod.stage_names, &stage_count, "{d:.0}");
        const generations = run.generations_done.load(.acquire);
        plot.lines(ui, .{ .x = x1, .y = y, .width = column_width, .height = row_height }, .{ .title = "Convergência", .x_label = "geração", .y_label = "nota" }, &.{
            .{ .name = "melhor", .xs = columns.generation_axis[0..generations], .ys = run.generation_best[0..generations] },
            .{ .name = "média", .xs = columns.generation_axis[0..generations], .ys = run.generation_mean[0..generations], .dashed = true },
        });
        y += row_height + gap;

        var best_point: ?usize = null;
        if (run.best(count)) |best| for (columns.which[0..columns.count], 0..) |i, k| {
            if (i == best) best_point = k;
        };
        var x_label: [64:0]u8 = undefined;
        var y_label: [64:0]u8 = undefined;
        screen.axisLabels(&x_label, &y_label);
        plot.cloud(ui, .{ .x = x0, .y = y, .width = column_width, .height = row_height }, .{ .title = "Mapa dos aviões", .x_label = &x_label, .y_label = &y_label }, .{ .xs = columns.map_x[0..columns.count], .ys = columns.map_y[0..columns.count], .values = columns.score[0..columns.count], .value_name = "nota", .highlight = best_point });
        plot.lines(ui, .{ .x = x1, .y = y, .width = column_width, .height = row_height }, .{ .title = "MTOW por avaliação", .x_label = "avaliação", .y_label = "MTOW (kg)" }, &.{
            .{ .name = "MTOW", .xs = columns.index[0..columns.count], .ys = columns.mtow[0..columns.count], .points = true, .color_index = 1 },
        });
        y += row_height + gap;

        var found: run_mod.Reasons = .{};
        run_mod.reasons(run, count, &found);
        var reason_labels: [run_mod.max_reasons][:0]const u8 = undefined;
        var reason_buffers: [run_mod.max_reasons][run_mod.reason_length + 1]u8 = undefined;
        for (0..found.used) |k| reason_labels[k] = widgets.format(&reason_buffers[k], "{s}", .{found.name(k)});
        bars(ui, .{ .x = x0, .y = y, .width = column_width, .height = row_height }, "Por que não fecha", reason_labels[0..found.used], found.counts[0..found.used], "{d:.0}");
        screen.drawTable(ui, .{ .x = x1, .y = y, .width = column_width, .height = row_height }, count);
    }

    /// os nomes dos eixos do mapa (as duas primeiras variáveis contínuas)
    fn axisLabels(screen: *Screen, x_label: *[64:0]u8, y_label: *[64:0]u8) void {
        const run = screen.run.?;
        var found: usize = 0;
        _ = widgets.format(x_label, "avaliação", .{});
        _ = widgets.format(y_label, "MTOW (kg)", .{});
        for (run.genes[0..run.gene_count]) |gene| {
            if (gene.kind == .list) continue;
            const target = if (found == 0) x_label else y_label;
            if (gene.unit.len > 0) _ = widgets.format(target, "{s} ({s})", .{ gene.label, gene.unit }) else _ = widgets.format(target, "{s}", .{gene.label});
            found += 1;
            if (found == 2) break;
        }
    }

    /// os 10 melhores aviões: a nota, o MTOW e as três primeiras variáveis
    fn drawTable(screen: *Screen, ui: *widgets.Ui, rect: rl.Rectangle, count: usize) void {
        const inner = widgets.labeledCard(ui, rect, "Melhores aviões");
        const run = screen.run.?;
        var order: [max_evaluations]usize = undefined;
        var listed: usize = 0;
        for (0..count) |i| if (!std.math.isNan(run.score[i])) {
            order[listed] = i;
            listed += 1;
        };
        std.mem.sort(usize, order[0..listed], run, struct {
            fn better(r: *const run_mod.Run, a: usize, b: usize) bool {
                return r.score[a] > r.score[b];
            }
        }.better);
        const shown_genes: usize = @min(run.gene_count, 3);
        var columns: [7]f32 = undefined;
        const fixed = [_]f32{ 0, 40, 110, 180 };
        for (fixed, 0..) |offset, k| columns[k] = inner.x + offset;
        const gene_width = (inner.width - 240) / @as(f32, @floatFromInt(@max(shown_genes, 1)));
        for (0..shown_genes) |j| columns[4 + j] = inner.x + 240 + gene_width * @as(f32, @floatFromInt(j));
        var head: [7][:0]const u8 = undefined;
        var head_buffers: [3][24]u8 = undefined;
        head[0] = "#";
        head[1] = "nota";
        head[2] = "MTOW";
        head[3] = "fecha";
        for (0..shown_genes) |j| head[4 + j] = widgets.format(&head_buffers[j], "{s}", .{run.genes[j].label[0..@min(run.genes[j].label.len, 20)]});
        const head_colors = [_]rl.Color{theme.colors.accent};
        widgets.tableRow(ui, inner.y, columns[0 .. 4 + shown_genes], head[0 .. 4 + shown_genes], &head_colors, 13);
        rl.drawRectangleRec(.{ .x = inner.x, .y = inner.y + 20, .width = inner.width, .height = 2 }, theme.colors.accent);
        var y = inner.y + 28;
        var buffers: [7][32]u8 = undefined;
        // o mesmo avião (a elite passa igual de uma geração para a outra) aparece uma vez só
        var unique: usize = 0;
        for (order[0..listed]) |i| {
            const repeated = for (order[0..unique]) |kept| {
                if (std.mem.eql(f64, run.values[kept][0..run.gene_count], run.values[i][0..run.gene_count])) break true;
            } else false;
            if (repeated) continue;
            order[unique] = i;
            unique += 1;
            if (unique == 12) break;
        }
        for (order[0..unique], 0..) |i, rank| {
            var cells: [7][:0]const u8 = undefined;
            cells[0] = widgets.format(&buffers[0], "{d}", .{rank + 1});
            cells[1] = widgets.format(&buffers[1], "{d:.2}", .{run.nota[i]});
            cells[2] = widgets.format(&buffers[2], "{d:.3}", .{run.mtow[i]});
            cells[3] = if (run.ok[i]) "sim" else "não";
            for (0..shown_genes) |j| {
                var value_buffer: [32]u8 = undefined;
                const text = run.valueText(&value_buffer, i, j);
                cells[4 + j] = widgets.format(&buffers[4 + j], "{s}", .{text[0..@min(text.len, 22)]});
            }
            const row_color = if (rank == 0) theme.colors.accent else theme.colors.ink;
            const colors = [_]rl.Color{ theme.colors.muted, row_color, theme.colors.label, if (run.ok[i]) theme.colors.label else theme.colors.muted, theme.colors.label, theme.colors.label, theme.colors.label };
            widgets.tableRow(ui, y, columns[0 .. 4 + shown_genes], cells[0 .. 4 + shown_genes], colors[0 .. 4 + shown_genes], 14);
            y += 26;
            if (y > inner.y + inner.height - 20) break;
        }
    }
};

/// barras horizontais retas, de uma cor só, todas a partir do zero (o comprimento é o valor), com a escala embaixo
/// e o valor no fim de cada barra
fn bars(ui: *widgets.Ui, rect: rl.Rectangle, title: [:0]const u8, labels: []const [:0]const u8, values: []const f64, comptime value_format: []const u8) void {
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
