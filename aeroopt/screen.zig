//! A tela do aeroopt: à esquerda o problema (`problem_panel.zig`: o projeto, abrir e gravar o `.opt.json`, um botão
//! por parte com o resumo ao lado e Otimizar/Parar); à direita a rodada (`run.zig`), na ordem da janela antiga:
//! o andamento das etapas, a nota de cada avião, o mapa dos aviões (os eixos escolhidos, a cor pela nota), o caminho
//! da busca (coordenadas paralelas), a tabela dos aviões, por que não fecham, e o avião selecionado com os valores e
//! a vista 3D. Clicar num avião do mapa ou da tabela seleciona. A rodada anda fora do laço da tela; cada quadro lê o
//! que ela já avaliou. Os avisos (a rodada que não começa, o fim) vão pelos popups comuns (`ui.popup`).
const std = @import("std");
const rl = @import("raylib");
const ui_kit = @import("ui");
const design = @import("design");
const theme = ui_kit.theme;
const widgets = ui_kit.widgets;
const plot = ui_kit.plot;
const numbers = ui_kit.numbers;
const jobs = ui_kit.jobs;
const dialogs = ui_kit.dialogs;
const popup = ui_kit.popup;
const run_mod = @import("run.zig");
const link = @import("project_link.zig");
const inputs = @import("inputs.zig");
const plane_view_mod = @import("plane_view.zig");
const scoring_mod = @import("scoring.zig");
const best_plots_mod = @import("best_plots.zig");
const sensitivity_tab = @import("sensitivity_tab.zig");
const sensitivity_mod = @import("sensitivity.zig");
const outputs = @import("outputs.zig");
const places = @import("places");

const panel_mod = @import("problem_panel.zig");

const tabs = [_][:0]const u8{ "Otimizar", "Sensibilidade" };
const max_evaluations = run_mod.max_evaluations;
const gap: f32 = 12;
/// o tag dos popups do aeroopt
const popup_tag: u32 = 41;

/// as grandezas do resultado que o mapa pode usar como eixo (depois das variáveis livres)
const Result = enum {
    pv,
    cp,
    mtow,
    ee,
    nota,
    span,
    battery,

    fn label(result: Result) [:0]const u8 {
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
const Axis = union(enum) {
    gene: usize,
    result: Result,
};

/// o valor do eixo para a avaliação `i` (uma lista vira o índice da opção)
fn axisValue(run: *const run_mod.Run, axis: Axis, i: usize) f64 {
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
fn axisCount(run: *const run_mod.Run) usize {
    return run.gene_count + std.meta.fields(Result).len;
}

fn axisAt(run: *const run_mod.Run, index: usize) Axis {
    if (index < run.gene_count) return .{ .gene = index };
    return .{ .result = @enumFromInt(index - run.gene_count) };
}

/// o nome do eixo (a variável com a unidade)
fn axisLabel(run: *const run_mod.Run, axis: Axis, buffer: *[64:0]u8) [:0]const u8 {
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
const Columns = struct {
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
    selected: ?usize = null, // a avaliação selecionada (mapa ou tabela)
    axis_x: usize = 0,
    axis_y: usize = 1,
    plane_view: plane_view_mod.PlaneView = .{},
    select_best: bool = false, // `acao=melhor`: o print espera o avião e os gráficos do melhor
    best_plots: best_plots_mod.BestPlots = .{},
    sensitivity: sensitivity_tab.Tab = .{},
    run_folder: outputs.RunFolder = .{}, // onde a rodada grava os CSV e os projetos

    /// a primeira mensagem da esquerda
    pub fn start(screen: *Screen) void {
        // começa com um problema novo sobre o avião em branco: dá para mexer em tudo e otimizar sem abrir nada
        screen.panel.newProblem();
    }

    /// abre um problema (`.opt.json`) ou um projeto da sprint pela linha de comando ou pela página
    pub fn openFile(screen: *Screen, path: []const u8) void {
        screen.panel.openAny(path);
    }

    /// verdadeiro enquanto a rodada anda ou o avião selecionado monta (o print espera)
    pub fn busy(screen: *Screen) bool {
        return screen.job.running() or screen.plane_view.busy() or screen.best_plots.busy() or screen.sensitivity.busy() or (screen.select_best and screen.run != null and screen.selected == null);
    }

    /// os prints: `acao=pontuacao`, `variaveis`, `restricoes`, `categorias` ou `configuracao` abre o submenu;
    /// `problema=<arquivo>` abre o problema; `geracoes=N`; `otimizar` começa a rodada; `melhor` seleciona o melhor
    /// no fim; `eixos=X,Y` escolhe os eixos do mapa (os números da lista)
    pub fn command(screen: *Screen, action: []const u8) void {
        const names = [_][]const u8{ "pontuacao", "variaveis", "restricoes", "categorias", "configuracao" };
        for (names, 0..) |name, i| if (std.mem.eql(u8, name, action)) screen.panel.openPart(@enumFromInt(i));
        if (std.mem.startsWith(u8, action, "lista:")) screen.panel.openListByKey(action[6..]); // a lista marcável de uma variável
        if (std.mem.startsWith(u8, action, "geracoes=")) screen.generations_override = std.fmt.parseInt(usize, action[9..], 10) catch 0;
        if (std.mem.startsWith(u8, action, "problema=")) screen.panel.openFile(action[9..]); // o .opt.json, com o projeto já aberto
        if (std.mem.startsWith(u8, action, "eixo_x=")) screen.axis_x = std.fmt.parseInt(usize, action[7..], 10) catch 0;
        if (std.mem.startsWith(u8, action, "eixo_y=")) screen.axis_y = std.fmt.parseInt(usize, action[7..], 10) catch 1;
        if (std.mem.eql(u8, action, "otimizar")) screen.optimize();
        if (std.mem.eql(u8, action, "melhor")) screen.select_best = true;
        if (std.mem.eql(u8, action, "sensibilidade")) screen.tab = 1;
        if (std.mem.eql(u8, action, "blocos")) screen.panel.openScoreEditor(); // o editor de blocos da pontuação
        if (std.mem.eql(u8, action, "fluxo")) screen.panel.openFlowEditor(); // o editor do fluxo da otimização
        if (std.mem.startsWith(u8, action, "fluxo_bloco=")) screen.panel.flow_editor.editor.selected = std.fmt.parseInt(u32, action[12..], 10) catch null;
        if (std.mem.startsWith(u8, action, "bloco=")) screen.panel.score_editor.editor.selected = std.fmt.parseInt(u32, action[6..], 10) catch null;
        if (std.mem.startsWith(u8, action, "blocos=")) screen.panel.score_editor.open(action[7..], if (screen.panel.project_data) |project| project.root else null);
        if (std.mem.startsWith(u8, action, "formula=")) screen.panel.score_editor.editor.openFormulaOf(std.fmt.parseInt(u32, action[8..], 10) catch 0);
        if (std.mem.eql(u8, action, "salvar_blocos")) _ = screen.panel.score_editor.save();
        if (std.mem.startsWith(u8, action, "novo=")) { // um bloco novo do tipo dado, ao lado dos outros, escolhido
            const editor = &screen.panel.score_editor.editor;
            if (editor.graph) |*graph| if (graph.add(action[5..], 1100, 100)) |node| {
                editor.selected = node;
            } else |_| {};
        }
        if (std.mem.startsWith(u8, action, "busca=")) {
            const typed = action[6..];
            const filter = &screen.panel.score_editor.editor.filter;
            @memcpy(filter[0..@min(typed.len, filter.len - 1)], typed[0..@min(typed.len, filter.len - 1)]);
        }
        if (std.mem.startsWith(u8, action, "graficos=")) screen.best_plots.tab = @min(std.fmt.parseInt(usize, action[9..], 10) catch 0, screen.best_plots.tabs.len - 1);
    }

    /// as opções das variáveis de lista (os perfis, motores, hélices... do projeto e do catálogo)
    const Lists = struct {
        project: ?*design.store.Project,
        pub fn optionsOf(lists: Lists, memory: std.mem.Allocator, key: []const u8) ![]const []const u8 {
            const item = inputs.find(key) orelse return &.{};
            return link.available(memory, ui_kit.system.io(), lists.project, item);
        }
    };

    fn warn(title: []const u8, text: []const u8) void {
        var message = popup.Popup.init(.warning, title, popup_tag);
        message.addText(text);
        message.addButton("Fechar");
        _ = popup.show(message);
    }

    /// começa a rodada com o problema e o projeto abertos
    fn optimize(screen: *Screen) void {
        const panel = &screen.panel;
        if (screen.job.running()) return;
        const problem = if (panel.problem) |*opened| opened else return;
        if (panel.project_data == null) panel.project_data = design.store.empty(std.heap.page_allocator, "") catch null; // o avião em branco
        const project = if (panel.project_data) |*opened| opened else return;
        if (screen.run == null) {
            screen.run = std.heap.page_allocator.create(run_mod.Run) catch return;
            screen.run.?.* = .{};
            screen.columns = std.heap.page_allocator.create(Columns) catch return;
            screen.columns.?.* = .{};
        }
        screen.plane_view.job.cancel(); // a montagem do avião selecionado e os gráficos leem a rodada que vai mudar
        screen.best_plots.cancel();
        screen.sensitivity.cancel();
        screen.selected = null;
        const run = screen.run.?;
        run_mod.prepare(run, ui_kit.system.io(), problem, project.root, Lists{ .project = project }) catch |failure| {
            warn("A rodada não começou", switch (failure) {
                error.NoProject => "sem projeto",
                error.NoFreeVariable => "nenhuma variável livre: marque as que a busca pode mudar em Variáveis",
                error.TooManyVariables => "mais de 32 variáveis livres",
                error.EmptyList => "uma variável de lista está sem opções",
                error.NoScoring => "a pontuação do problema não abriu",
                error.OutOfMemory => "sem memória",
            });
            return;
        };
        if (screen.generations_override > 0) run.generations = screen.generations_override;
        const problem_name = if (problem.name.len > 0) problem.name else if (panel.path_len > 0) panel.fileName()[0 .. std.mem.indexOf(u8, panel.fileName(), ".opt") orelse panel.fileName().len] else "rodada";
        screen.run_folder.begin(ui_kit.system.io(), problem_name) catch {
            screen.run_folder.path_len = 0;
        };
        // os eixos do mapa: as duas primeiras contínuas, ou PV × carga paga
        var continuous: [2]?usize = .{ null, null };
        for (run.genes[0..run.gene_count], 0..) |gene, j| {
            if (gene.kind == .list) continue;
            if (continuous[0] == null) continuous[0] = j else if (continuous[1] == null) continuous[1] = j;
        }
        if (continuous[1] != null) {
            screen.axis_x = continuous[0].?;
            screen.axis_y = continuous[1].?;
        } else {
            screen.axis_x = run.gene_count + @intFromEnum(Result.pv);
            screen.axis_y = run.gene_count + @intFromEnum(Result.cp);
        }
        panel.running = true;
        panel.progress = 0;
        _ = widgets.format(&panel.message, "rodando: {d} variáveis, {d} aviões por geração, {d} gerações", .{ run.gene_count, run.population, run.totalGenerations() });
        _ = screen.job.start(run_mod.execute, .{ run, ui_kit.system.io() });
    }

    /// acompanha a rodada: o andamento na esquerda e o fim
    fn follow(screen: *Screen) void {
        screen.plane_view.update();
        const sensitivity_done = screen.sensitivity.update();
        const run = screen.run orelse return;
        if (sensitivity_done) screen.saveSensitivity(run);
        screen.best_plots.update(run);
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
            var summary = popup.Popup.init(.info, if (stopped) "Rodada parada" else "Fim da rodada", popup_tag);
            var line: [120]u8 = undefined;
            summary.addText(std.fmt.bufPrint(&line, "{d} aviões avaliados, {d} fecham com voo válido", .{ done, feasible }) catch "");
            if (run.best(done)) |best| {
                _ = widgets.format(&panel.message, "{s}: {d} aviões, {d} fecham; melhor nota {d:.2} (MTOW {d:.3} kg)", .{ if (stopped) "parada" else "fim", done, feasible, run.nota[best], run.mtow[best] });
                summary.addText(std.fmt.bufPrint(&line, "melhor: nº {d}, nota {d:.2}, MTOW {d:.3} kg, PV {d:.3} kg", .{ best + 1, run.nota[best], run.mtow[best], run.empty[best] }) catch "");
                summary.addText(if (run.ok[best]) "o melhor fecha e faz um voo válido" else "o melhor ainda não fecha: veja \"Por que não fecha\"");
                screen.select(best); // o melhor fica selecionado: o 3D e os gráficos são dele
                const settings = screen.sensitivitySettings();
                if (settings.on) screen.sensitivity.request(run, best, settings);
            } else {
                _ = widgets.format(&panel.message, "{s}: {d} aviões, nenhum se montou", .{ if (stopped) "parada" else "fim", done });
            }
            if (screen.run_folder.path_len > 0) {
                var path_buffer: [300]u8 = undefined;
                if (outputs.saveRunCsv(ui_kit.system.io(), &screen.run_folder, &path_buffer, run, done)) |path| {
                    summary.addText(std.fmt.bufPrint(&line, "CSV: {s}", .{path[0..@min(path.len, 100)]}) catch "");
                } else |_| summary.addText("o CSV da rodada não foi gravado");
            }
            summary.addButton("Fechar");
            if (!jobs.synchronous) _ = popup.show(summary); // no print, a tela fica sem a janela por cima
        }
    }

    /// grava o CSV da sensibilidade que acabou de chegar, na pasta da rodada
    fn saveSensitivity(screen: *Screen, run: *const run_mod.Run) void {
        const result = screen.sensitivity.result orelse return;
        screen.sensitivity.saved[0] = 0;
        if (screen.run_folder.path_len == 0 or result.row_count == 0) return;
        var path_buffer: [300]u8 = undefined;
        const path = outputs.saveSensitivityCsv(ui_kit.system.io(), &screen.run_folder, &path_buffer, run, result) catch return;
        _ = widgets.format(&screen.sensitivity.saved, "{s}", .{path});
    }

    /// grava o projeto da sprint com o avião `i` na pasta da rodada (`aviao<N>/sprint.json`); devolve o caminho
    fn saveProject(screen: *Screen, i: usize, buffer: []u8) ?[]const u8 {
        const run = screen.run orelse return null;
        if (screen.run_folder.path_len == 0) return null;
        var folder_buffer: [300]u8 = undefined;
        const folder = std.fmt.bufPrint(&folder_buffer, "{s}/aviao{d}", .{ screen.run_folder.folder(), i + 1 }) catch return null;
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const path = outputs.saveProject(arena.allocator(), ui_kit.system.io(), run, i, folder) catch |failure| {
            warn("O projeto não foi gravado", @errorName(failure));
            return null;
        };
        return std.fmt.bufPrint(buffer, "{s}", .{path}) catch null;
    }

    /// "Gravar projeto com este avião": o projeto vai para a pasta da rodada e o aviso diz onde
    fn keepProject(screen: *Screen, i: usize) void {
        var buffer: [300]u8 = undefined;
        const path = screen.saveProject(i, &buffer) orelse return;
        var message = popup.Popup.init(.info, "Projeto gravado", popup_tag);
        message.addText(path);
        message.addText("os valores do avião estão nos rascunhos das etapas, com a asa e o conjunto já guardados");
        message.addButton("Fechar");
        _ = popup.show(message);
    }

    /// "Abrir no aerosim": grava o projeto do avião e abre o aerosim com ele (todas as análises)
    fn openInAerosim(screen: *Screen, i: usize) void {
        var buffer: [300]u8 = undefined;
        const path = screen.saveProject(i, &buffer) orelse return;
        const gpa = std.heap.page_allocator;
        const io = ui_kit.system.io();
        const exe_dir = std.process.executableDirPathAlloc(io, gpa) catch ".";
        const root = places.dataRoot(gpa, io, exe_dir);
        const program = places.find(gpa, io, exe_dir, root, .aerosim) orelse return warn("O aerosim não abriu", "não achei o aerosim ao lado do aeroopt");
        const argv = [_][]const u8{ program, path };
        _ = std.process.spawn(io, .{ .argv = &argv }) catch |failure| return warn("O aerosim não abriu", @errorName(failure));
    }

    /// as opções da sensibilidade do problema aberto (o menu Configuração)
    fn sensitivitySettings(screen: *const Screen) sensitivity_mod.Settings {
        return if (screen.panel.problem) |*opened| sensitivity_mod.Settings.fromProblem(opened) else .{};
    }

    /// seleciona a avaliação `i`: o mapa e a tabela marcam, e o avião monta em 3D
    fn select(screen: *Screen, i: usize) void {
        const run = screen.run orelse return;
        screen.selected = i;
        screen.plane_view.show(run, i);
        if (!screen.job.running()) screen.best_plots.request(run, i); // no meio da rodada, só no fim
    }

    /// desenha a tela inteira e trata o mouse
    pub fn draw(screen: *Screen, ui: *widgets.Ui, width: f32, height: f32) void {
        screen.follow();
        rl.clearBackground(theme.colors.background);
        // com um submenu, um popup ou a janela de arquivo aberta, a tela de baixo não recebe o clique nem a roda
        const modal = screen.panel.modal() or popup.active();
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
            const running = screen.job.running();
            if (screen.scroll > 0 and screen.sensitivity.result != null) { // a rolagem pedida na linha de comando (prints)
                screen.sensitivity.plots.offset = screen.scroll;
                screen.scroll = 0;
            }
            screen.sensitivity.draw(ui, .{ .x = 0, .y = top, .width = width, .height = height - top }, if (running) null else screen.run, screen.selected, screen.sensitivitySettings());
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
        if (popup.draw(ui, .{ .x = 0, .y = 0, .width = width, .height = height })) |_| {}
    }

    /// refaz as colunas dos gráficos com o que a rodada já avaliou
    fn refreshColumns(screen: *Screen, count: usize) void {
        const run = screen.run.?;
        const columns = screen.columns.?;
        columns.valid_count = 0;
        columns.invalid_count = 0;
        columns.count = count;
        columns.path_count = 0;
        var best = -std.math.inf(f64);
        for (0..count) |i| {
            columns.index[i] = @floatFromInt(i + 1);
            const nota = run.nota[i];
            if (i > 0 and run.phase_of[i] != run.phase_of[i - 1]) best = -std.math.inf(f64); // outra Busca do pipeline: outra nota
            if (!std.math.isNan(run.score[i]) and run.score[i] > best) {
                best = run.score[i];
                columns.path[columns.path_count] = i;
                columns.path_count += 1;
            }
            columns.best_y[i] = if (std.math.isInf(best)) std.math.nan(f64) else run.nota[columns.path[columns.path_count - 1]];
            if (std.math.isNan(nota)) continue;
            if (run.ok[i]) {
                columns.valid_x[columns.valid_count] = columns.index[i];
                columns.valid_y[columns.valid_count] = nota;
                columns.valid_count += 1;
            } else {
                columns.invalid_x[columns.invalid_count] = columns.index[i];
                columns.invalid_y[columns.invalid_count] = nota;
                columns.invalid_count += 1;
            }
        }
        // os aviões distintos (a elite passa igual de uma geração para a outra), do melhor para o pior
        var listed: usize = 0;
        for (0..count) |i| if (!std.math.isNan(run.score[i])) {
            columns.order[listed] = i;
            listed += 1;
        };
        std.mem.sort(usize, columns.order[0..listed], run, struct {
            fn better(r: *const run_mod.Run, a: usize, b: usize) bool {
                // com o pipeline, a última Busca vem primeiro (as notas de Buscas diferentes não se comparam)
                if (r.phase_of[a] != r.phase_of[b]) return r.phase_of[a] > r.phase_of[b];
                return r.score[a] > r.score[b] or (r.score[a] == r.score[b] and a < b);
            }
        }.better);
        var unique: usize = 0;
        for (columns.order[0..listed]) |i| {
            const repeated = unique > 0 and run_mod.sameValues(run.values[columns.order[unique - 1]][0..run.gene_count], run.values[i][0..run.gene_count]);
            if (repeated) continue;
            columns.order[unique] = i;
            unique += 1;
        }
        columns.order_count = unique;
    }

    fn drawResults(screen: *Screen, ui: *widgets.Ui, rect: rl.Rectangle) void {
        const run = screen.run orelse {
            const inner = widgets.labeledCard(ui, .{ .x = rect.x + 20, .y = rect.y + 20, .width = @min(rect.width - 40, 640), .height = 120 }, "Rodada");
            _ = widgets.paragraph(ui.fonts.regular, "Abra o projeto da sprint e aperte Otimizar: os gráficos aparecem enquanto os aviões são avaliados.", inner.x, inner.y + 10, inner.width, 15, theme.colors.label);
            return;
        };
        const count = run.evaluated.load(.acquire);
        screen.refreshColumns(count);
        const columns = screen.columns.?;
        const width = rect.width - 2 * gap;
        const half = (width - gap) / 2;
        const row_height: f32 = 380;
        // o cartão do avião selecionado cresce com as linhas dele (as variáveis, as vagas da nota, as condições)
        const selected_rows = run.gene_count + 5 + run.scoring.slot_names.len;
        const selected_height = @max(460, plot.tableHeight(selected_rows));
        const button_row: f32 = 62 + gap;
        const content_height = 4 * (row_height + gap) + selected_height + 2 * gap + 60 + button_row + screen.best_plots.height() + gap;
        screen.plots.content_height = content_height;
        if (screen.scroll > 0) { // a rolagem pedida na linha de comando (prints)
            screen.plots.offset = screen.scroll;
            screen.scroll = 0;
        }
        // a vista 3D desenha na textura antes do recorte da coluna
        const top = screen.plots.begin(ui, rect);
        defer screen.plots.end(ui, rect, top + content_height);
        const x0 = rect.x + gap;
        const x1 = x0 + half + gap;
        var y = top + gap;

        // o andamento das etapas e a nota de cada avião
        var stage_count: [run_mod.stage_names.len]f64 = @splat(0);
        stage_count[0] = @floatFromInt(count);
        for (0..count) |i| {
            stage_count[1] += @floatFromInt(@intFromBool(!std.math.isNan(run.mtow[i])));
            stage_count[2] += @floatFromInt(@intFromBool(run.ok[i]));
        }
        bars(ui, .{ .x = x0, .y = y, .width = half, .height = row_height }, "Andamento das etapas", &run_mod.stage_names, &stage_count, "{d:.0}");
        plot.lines(ui, .{ .x = x1, .y = y, .width = half, .height = row_height }, .{ .title = "Nota de cada avião", .x_label = "avaliação", .y_label = "nota" }, &.{
            .{ .name = "voo válido", .xs = columns.valid_x[0..columns.valid_count], .ys = columns.valid_y[0..columns.valid_count], .points = true, .color = theme.hex(0x2ca02c) },
            .{ .name = "voo inválido", .xs = columns.invalid_x[0..columns.invalid_count], .ys = columns.invalid_y[0..columns.invalid_count], .points = true, .color = theme.hex(0xd62728) },
            .{ .name = "melhor até aqui", .xs = columns.index[0..count], .ys = columns.best_y[0..count], .color = theme.colors.ink },
        });
        y += row_height + gap;

        // o mapa dos aviões, com a escolha dos eixos
        screen.drawMap(ui, .{ .x = x0, .y = y, .width = width, .height = row_height + 40 }, count);
        y += row_height + 40 + gap;

        // o caminho da busca
        drawPaths(ui, .{ .x = x0, .y = y, .width = width, .height = row_height }, run, columns, screen.selected);
        y += row_height + gap;

        // a tabela dos aviões e por que não fecham
        screen.drawTable(ui, .{ .x = x0, .y = y, .width = half, .height = row_height });
        var found: run_mod.Reasons = .{};
        run_mod.reasons(run, count, &found);
        var reason_labels: [run_mod.max_reasons][:0]const u8 = undefined;
        var reason_buffers: [run_mod.max_reasons][run_mod.reason_length + 1]u8 = undefined;
        for (0..found.used) |k| reason_labels[k] = widgets.format(&reason_buffers[k], "{s}", .{found.name(k)});
        bars(ui, .{ .x = x1, .y = y, .width = half, .height = row_height }, "Por que não fecha", reason_labels[0..found.used], found.counts[0..found.used], "{d:.0}");
        y += row_height + gap;

        // o avião selecionado: os valores e o 3D
        screen.drawSelected(ui, .{ .x = x0, .y = y, .width = half, .height = selected_height });
        var view_title: [80:0]u8 = undefined;
        const title = if (screen.plane_view.shown) |i| widgets.format(&view_title, "Avião nº {d} (arraste para girar)", .{i + 1}) else widgets.format(&view_title, "Avião selecionado", .{});
        screen.plane_view.draw(ui, .{ .x = x1, .y = y, .width = half, .height = @min(selected_height, 620) }, title);
        y += selected_height + gap;

        // o que sai do avião selecionado: o projeto da sprint com ele e o aerosim aberto nele
        if (screen.selected) |i| if (!screen.job.running()) {
            const button_width: f32 = 300;
            if (dialogs.button(ui, .{ .x = x0, .y = y, .width = button_width, .height = 36 }, "Gravar projeto com este avião")) screen.keepProject(i);
            if (!ui_kit.system.in_browser and dialogs.button(ui, .{ .x = x0 + button_width + gap, .y = y, .width = button_width, .height = 36 }, "Abrir no aerosim (todas as análises)")) screen.openInAerosim(i);
            if (screen.run_folder.path_len > 0) {
                var folder_text: [300:0]u8 = undefined;
                theme.text(ui.fonts.regular, widgets.format(&folder_text, "pasta da rodada (os CSV da otimização e da sensibilidade e os projetos): {s}", .{screen.run_folder.folder()}), x0, y + 44, 13, theme.colors.muted);
            }
        };
        y += button_row;

        // os gráficos do avião selecionado (o melhor, no fim da rodada)
        screen.best_plots.draw(ui, .{ .x = x0, .y = y, .width = width, .height = 0 });
    }

    /// o mapa: os pontos coloridos pela nota (roxo → amarelo), borda vermelha no voo inválido, anel preto no melhor e
    /// vermelho no selecionado; com PV × carga paga, as linhas de EE constante. Clicar num ponto seleciona
    fn drawMap(screen: *Screen, ui: *widgets.Ui, rect: rl.Rectangle, count: usize) void {
        const run = screen.run.?;
        const axes_total = axisCount(run);
        screen.axis_x = @min(screen.axis_x, axes_total - 1);
        screen.axis_y = @min(screen.axis_y, axes_total - 1);
        const inner = widgets.card(ui, rect, "Mapa dos aviões");
        // a escolha dos eixos: um botão por eixo, cada clique passa para o próximo
        var x_buffer: [64:0]u8 = undefined;
        var y_buffer: [64:0]u8 = undefined;
        const x_axis = axisAt(run, screen.axis_x);
        const y_axis = axisAt(run, screen.axis_y);
        const x_label = axisLabel(run, x_axis, &x_buffer);
        const y_label = axisLabel(run, y_axis, &y_buffer);
        var caption_x: [80:0]u8 = undefined;
        var caption_y: [80:0]u8 = undefined;
        const button_width = @min(320, (inner.width - 40) / 2);
        theme.text(ui.fonts.regular, "x:", inner.x, inner.y + 6, 14, theme.colors.label);
        if (dialogs.button(ui, .{ .x = inner.x + 20, .y = inner.y, .width = button_width, .height = 28 }, widgets.format(&caption_x, "{s}  ▸", .{x_label}))) screen.axis_x = (screen.axis_x + 1) % axes_total;
        theme.text(ui.fonts.regular, "y:", inner.x + button_width + 36, inner.y + 6, 14, theme.colors.label);
        if (dialogs.button(ui, .{ .x = inner.x + button_width + 56, .y = inner.y, .width = button_width, .height = 28 }, widgets.format(&caption_y, "{s}  ▸", .{y_label}))) screen.axis_y = (screen.axis_y + 1) % axes_total;
        const area: rl.Rectangle = .{ .x = inner.x, .y = inner.y + 36, .width = inner.width - 64, .height = inner.height - 36 };
        // as faixas dos dados (só quem montou)
        var x_range: numbers.Range = .{ .low = std.math.inf(f64), .high = -std.math.inf(f64) };
        var y_range = x_range;
        var nota_range = x_range;
        for (0..count) |i| {
            if (std.math.isNan(run.nota[i])) continue;
            const x = axisValue(run, x_axis, i);
            const y = axisValue(run, y_axis, i);
            if (!std.math.isFinite(x) or !std.math.isFinite(y)) continue;
            x_range = .{ .low = @min(x_range.low, x), .high = @max(x_range.high, x) };
            y_range = .{ .low = @min(y_range.low, y), .high = @max(y_range.high, y) };
            nota_range = .{ .low = @min(nota_range.low, run.nota[i]), .high = @max(nota_range.high, run.nota[i]) };
        }
        if (!(x_range.high >= x_range.low)) {
            x_range = .{ .low = 0, .high = 1 };
            y_range = .{ .low = 0, .high = 1 };
            nota_range = .{ .low = 0, .high = 1 };
        }
        const ee_lines = x_axis == .result and x_axis.result == .pv and y_axis == .result and y_axis.result == .cp;
        if (ee_lines) { // de 0, para as retas de EE saírem da origem
            x_range.low = 0;
            y_range.low = 0;
        }
        x_range = padded(x_range, 0.05);
        y_range = padded(y_range, 0.06);
        const frame = plot.drawFrame(ui, area, .{ .title = "", .x_label = x_label, .y_label = y_label }, x_range, y_range, 0, false);
        rl.beginScissorMode(@intFromFloat(frame.area.x), @intFromFloat(frame.area.y), @intFromFloat(frame.area.width), @intFromFloat(frame.area.height));
        if (ee_lines) for ([_]f64{ 0.5, 1.0, 1.5, 2.0, 3.0 }) |ee| {
            const end = frame.toScreen(x_range.high, ee * x_range.high);
            rl.drawLineEx(frame.toScreen(0, 0), end, 1, theme.colors.grid);
            var text: [16:0]u8 = undefined;
            const clamped: rl.Vector2 = .{ .x = @min(end.x, frame.area.x + frame.area.width - 50), .y = @max(end.y, frame.area.y + 4) };
            theme.text(ui.fonts.mono, widgets.format(&text, "EE {d}", .{ee}), clamped.x, clamped.y, 12, theme.colors.muted);
        };
        const best = run.best(count);
        var nearest: ?usize = null;
        var nearest_distance: f32 = 10;
        for (0..count) |i| {
            if (std.math.isNan(run.nota[i])) continue;
            const x = axisValue(run, x_axis, i);
            const y = axisValue(run, y_axis, i);
            if (!std.math.isFinite(x) or !std.math.isFinite(y)) continue;
            const at = frame.toScreen(x, y);
            const fraction: f32 = if (nota_range.high > nota_range.low) @floatCast((run.nota[i] - nota_range.low) / (nota_range.high - nota_range.low)) else 1;
            rl.drawCircleV(at, 5, plot.ramp(fraction));
            if (!run.ok[i]) rl.drawCircleLinesV(at, 5.5, theme.hex(0xd62728));
            const distance = rl.Vector2.distance(at, ui.mouse);
            if (distance < nearest_distance) {
                nearest_distance = distance;
                nearest = i;
            }
        }
        for ([_]?usize{ best, screen.selected }, 0..) |marked, k| if (marked) |i| {
            if (i >= count or std.math.isNan(run.nota[i])) continue;
            const at = frame.toScreen(axisValue(run, x_axis, i), axisValue(run, y_axis, i));
            const color = if (k == 0) theme.colors.ink else theme.hex(0xd62728);
            rl.drawCircleLinesV(at, 9, color);
            rl.drawCircleLinesV(at, 10, color);
            var text: [16:0]u8 = undefined;
            theme.text(ui.fonts.mono, widgets.format(&text, "nº {d}", .{i + 1}), at.x + 12, at.y - 6, 12, color);
        };
        rl.endScissorMode();
        if (nearest) |i| if (ui.hovering(frame.area)) {
            var tip: [96:0]u8 = undefined;
            const text = widgets.format(&tip, "nº {d} · nota {d:.2} · MTOW {d:.3} kg", .{ i + 1, run.nota[i], run.mtow[i] });
            theme.text(ui.fonts.regular, text, frame.area.x + 8, frame.area.y + 6, 13, theme.colors.label);
            if (ui.clicked) {
                ui.clicked = false;
                screen.select(i);
            }
        };
        plot.colorBar(ui, .{ .x = inner.x + inner.width - 46, .y = frame.area.y, .width = 12, .height = frame.area.height }, nota_range, "nota");
    }

    /// os aviões distintos, do melhor para o pior (clicar numa linha seleciona)
    fn drawTable(screen: *Screen, ui: *widgets.Ui, rect: rl.Rectangle) void {
        const inner = widgets.labeledCard(ui, rect, "Aviões");
        const run = screen.run.?;
        const columns_data = screen.columns.?;
        const offsets = [_]f32{ 0, 34, 92, 150, 222, 294, 366 };
        var columns: [offsets.len]f32 = undefined;
        for (offsets, 0..) |offset, k| columns[k] = inner.x + offset;
        const head = [_][:0]const u8{ "#", "nº", "ger.", "nota", "MTOW", "PV", "situação" };
        const head_colors = [_]rl.Color{theme.colors.accent};
        widgets.tableRow(ui, inner.y, &columns, &head, &head_colors, 13);
        rl.drawRectangleRec(.{ .x = inner.x, .y = inner.y + 20, .width = inner.width, .height = 2 }, theme.colors.accent);
        var y = inner.y + 28;
        var buffers: [7][96]u8 = undefined;
        for (columns_data.order[0..columns_data.order_count], 0..) |i, rank| {
            if (y > inner.y + inner.height - 20) break;
            const row: rl.Rectangle = .{ .x = inner.x - 4, .y = y - 4, .width = inner.width + 8, .height = 24 };
            const chosen = screen.selected != null and screen.selected.? == i;
            if (chosen) rl.drawRectangleRec(row, theme.colors.grid);
            if (ui.hovering(row)) {
                rl.drawRectangleLinesEx(row, 1, theme.colors.line);
                if (ui.clicked) {
                    ui.clicked = false;
                    screen.select(i);
                }
            }
            const reason = run.reason(i);
            const cells = [_][:0]const u8{
                widgets.format(&buffers[0], "{d}", .{rank + 1}),
                widgets.format(&buffers[1], "{d}", .{i + 1}),
                widgets.format(&buffers[2], "{d}", .{run.generation_of[i] + 1}),
                widgets.format(&buffers[3], "{d:.2}", .{run.nota[i]}),
                widgets.format(&buffers[4], "{d:.3}", .{run.mtow[i]}),
                widgets.format(&buffers[5], "{d:.3}", .{run.empty[i]}),
                if (run.ok[i]) "voo válido" else widgets.fitted(ui.fonts.regular, reason, 13, inner.x + inner.width - columns[6], &buffers[6]),
            };
            const colors = [_]rl.Color{ theme.colors.muted, theme.colors.label, theme.colors.label, if (rank == 0) theme.colors.accent else theme.colors.ink, theme.colors.label, theme.colors.label, if (run.ok[i]) theme.hex(0x2ca02c) else theme.hex(0xd62728) };
            widgets.tableRow(ui, y, &columns, &cells, &colors, 13);
            y += 24;
        }
    }

    /// os valores do avião selecionado: as variáveis, as grandezas da nota, os fatores, as condições e o motivo
    fn drawSelected(screen: *Screen, ui: *widgets.Ui, rect: rl.Rectangle) void {
        const run = screen.run.?;
        const i = screen.selected orelse {
            const inner = widgets.labeledCard(ui, rect, "Valores do avião selecionado");
            theme.text(ui.fonts.regular, "clique num avião do mapa ou da tabela", inner.x, inner.y + 10, 14, theme.colors.muted);
            return;
        };
        const max_rows = 64;
        var texts: [max_rows][2][64:0]u8 = undefined;
        var cells: [max_rows][2]plot.Cell = undefined;
        var rows: [max_rows][]const plot.Cell = undefined;
        var count: usize = 0;
        const Add = struct {
            fn row(list_texts: *[max_rows][2][64:0]u8, list_cells: *[max_rows][2]plot.Cell, n: *usize, name: []const u8, value: []const u8, color: ?rl.Color) void {
                if (n.* == max_rows) return;
                const k = n.*;
                list_cells[k] = .{ .{ .text = widgets.format(&list_texts[k][0], "{s}", .{name[0..@min(name.len, 60)]}) }, .{ .text = widgets.format(&list_texts[k][1], "{s}", .{value[0..@min(value.len, 60)]}), .color = color } };
                n.* += 1;
            }
        };
        var value: [64]u8 = undefined;
        Add.row(&texts, &cells, &count, "nº (geração)", std.fmt.bufPrint(&value, "{d} ({d})", .{ i + 1, run.generation_of[i] + 1 }) catch "", null);
        for (0..run.gene_count) |j| Add.row(&texts, &cells, &count, run.genes[j].label, run.valueText(&value, i, j), null);
        Add.row(&texts, &cells, &count, "MTOW (kg)", std.fmt.bufPrint(&value, "{d:.3}", .{run.mtow[i]}) catch "", null);
        Add.row(&texts, &cells, &count, "PV (kg)", std.fmt.bufPrint(&value, "{d:.3}", .{run.empty[i]}) catch "", null);
        // as vagas da pontuação: as entradas e os termos
        const scoring = &run.scoring;
        for (scoring.slot_names, 0..) |name, k| {
            if (k == scoring.score_slot or std.mem.startsWith(u8, name, "validade_")) continue;
            const is_term = for (scoring.terms) |slot| {
                if (slot == k) break true;
            } else false;
            const is_input = k < scoring.inputs.len;
            if (!is_term and !is_input) continue;
            var label: [64]u8 = undefined;
            Add.row(&texts, &cells, &count, std.fmt.bufPrint(&label, "{s}: {s}", .{ if (is_input) "entrada" else "fator", name }) catch name, std.fmt.bufPrint(&value, "{d:.4}", .{run.slots[i][k]}) catch "", null);
        }
        for (scoring.validity) |condition| {
            const holds = condition.comparison.holds(run.slots[i][condition.slot], condition.value);
            var label: [64]u8 = undefined;
            Add.row(&texts, &cells, &count, std.fmt.bufPrint(&label, "{s} {s}", .{ if (holds) "✔" else "✖", condition.text }) catch "", std.fmt.bufPrint(&value, "{d:.3}", .{run.slots[i][condition.slot]}) catch "", if (holds) theme.hex(0x2ca02c) else theme.hex(0xd62728));
        }
        Add.row(&texts, &cells, &count, "nota", std.fmt.bufPrint(&value, "{d:.3}", .{run.nota[i]}) catch "", theme.colors.accent);
        if (!run.ok[i]) Add.row(&texts, &cells, &count, "não fecha", run.reason(i), theme.hex(0xd62728));
        for (0..count) |k| rows[k] = &cells[k];
        var title: [64:0]u8 = undefined;
        // as linhas que cabem no cartão
        const fitting: usize = @intFromFloat(@max(0, (rect.height - 34 - 8 - 24 - 12) / 24));
        plot.table(ui, rect, widgets.format(&title, "Valores do avião nº {d}", .{i + 1}), &.{ "", "valor" }, rows[0..@min(count, fitting)], &.{ 0.6, 0.4 });
    }
};

fn padded(range: numbers.Range, fraction: f64) numbers.Range {
    const span = if (range.high > range.low) range.high - range.low else @max(@abs(range.high), 1) * 0.1;
    return .{ .low = range.low - fraction * span, .high = range.high + fraction * span };
}

/// o caminho da busca (coordenadas paralelas): um eixo por variável livre e a nota; cada avião é uma linha, a cor é
/// a geração (claro → escuro), o caminho dos melhores até ali em preto e o selecionado em vermelho
fn drawPaths(ui: *widgets.Ui, rect: rl.Rectangle, run: *const run_mod.Run, columns: *const Columns, selected: ?usize) void {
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
