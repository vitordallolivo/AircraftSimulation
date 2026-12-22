//! A tela do aeroopt: à esquerda o problema (`problem_panel.zig`: o projeto, abrir e gravar o `.opt.json`, um botão
//! por parte com o resumo ao lado e Otimizar/Parar); à direita a rodada (`run.zig`), na ordem da janela antiga:
//! o andamento das etapas, a nota de cada avião, o mapa dos aviões (os eixos escolhidos, a cor pela nota), o caminho
//! da busca (coordenadas paralelas), a tabela dos aviões, por que não fecham, e o avião selecionado com os valores e
//! a vista 3D. Clicar num avião do mapa ou da tabela seleciona. A rodada anda fora do laço da tela; cada quadro lê o
//! que ela já avaliou. Os avisos (a rodada que não começa, o fim) vão pelos popups comuns (`ui.popup`).
const std = @import("std");
const equipment = @import("aircraft_model").catalog;
const rl = @import("raylib");
const ui_kit = @import("ui");
const design = @import("design");
const core = @import("aerosim");
const theme = ui_kit.theme;
const widgets = ui_kit.widgets;
const plot = ui_kit.plot;
const numbers = ui_kit.numbers;
const jobs = ui_kit.jobs;
const dialogs = ui_kit.dialogs;
const popup = ui_kit.popup;
const run_mod = @import("../run/run.zig");
const link = @import("../problem/project_link.zig");
const inputs = @import("../problem/inputs.zig");
const plane_view_mod = @import("viewer/plane_view.zig");
const scoring_mod = @import("../scoring/scoring.zig");
const best_plots_mod = @import("viewer/best_plots.zig");
const sensitivity_tab = @import("sensitivity/sensitivity_tab.zig");
const sensitivity_mod = @import("../run/sensitivity.zig");
const outputs = @import("../run/outputs.zig");
const places = @import("platform").places;

const panel_mod = @import("optimize/problem_panel.zig");
const room_work = @import("room_work.zig");
const room_window_mod = @import("room_window.zig");
const context_mod = @import("../run/context.zig");
const page_workers = @import("../run/page_workers.zig");

const tabs = [_][:0]const u8{ "Otimizar", "Sensibilidade" };
const max_evaluations = run_mod.max_evaluations;
const gap: f32 = 12;
/// o tag dos popups do aeroopt
const popup_tag: u32 = 41;

const charts = @import("optimize/charts.zig");
const Axis = charts.Axis;
const Result = charts.Result;
const Columns = charts.Columns;
const axisValue = charts.axisValue;
const axisCount = charts.axisCount;
const axisAt = charts.axisAt;
const axisLabel = charts.axisLabel;
const padded = charts.padded;
const drawPaths = charts.drawPaths;
pub const bars = charts.bars;

pub const Screen = struct {
    panel: panel_mod.Panel = .{},
    tab: usize = 0,
    sidebar: widgets.Splitter = .{ .width = 420 }, // a largura da esquerda (arrastar a divisa muda)
    run: ?*run_mod.Run = null, // grande demais para a pilha: nasce no primeiro Otimizar
    columns: ?*Columns = null,
    job: jobs.Job = .{},
    paced: ?run_mod.Paced = null, // no navegador: a rodada anda um pedaço por quadro, com as contas nos Web Workers
    workers: page_workers.Workers = .{},
    help_thread: ?std.Thread = null, // esta máquina ajudando a sala de outra (Entrar, na janela Sala…)
    room_window: room_window_mod.Window = .{},
    /// a prévia de "Exportar → Dados em Excel" (botão direito dos gráficos e tabelas) e das variáveis, a mesma do aerosim
    sheet_preview: ui_kit.sheet_window.SheetWindow = ui_kit.sheet_window.previewWindow(),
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
    trials: outputs.TrialsLog = .{}, // os aviões tentados dentro das etapas e das partes, linha a linha
    saved_rows: usize = 0, // quantas linhas o CSV da otimização já tem gravadas
    saved_at: i96 = 0, // quando o CSV da otimização foi regravado (ns)
    runs_root: [std.fs.max_path_bytes]u8 = undefined, // a pasta das rodadas (escolhida ao abrir ou a padrão)
    runs_root_len: usize = 0,
    folder_dialog: ui_kit.native_dialog.Dialog = .{}, // a janela do sistema que escolhe a pasta das rodadas, ao abrir
    folder_answer: ?ui_kit.native_dialog.State = null, // a resposta já sabida (sem janela do sistema: .failed)
    asking_folder: bool = false,
    ask_folder_later: bool = false, // perguntar a pasta das rodadas no primeiro quadro

    /// a primeira mensagem da esquerda
    pub fn start(screen: *Screen) void {
        // a biblioteca do programa (os motores, as hélices e as baterias do usuário, as mesmas do aerosim)
        design.library.reload(&screen.panel.library, ui_kit.system.io());
        screen.panel.flow_editor.items = &screen.panel.library.catalog;
        screen.panel.score_editor.items = &screen.panel.library.catalog;
        // começa com um problema novo sobre o avião em branco: dá para mexer em tudo e otimizar sem abrir nada
        screen.panel.newProblem();
        // a pasta das rodadas: a padrão até a pessoa escolher; no PC, a escolha abre logo (no print, só com acao=pasta)
        var home_buffer: [std.fs.max_path_bytes]u8 = undefined;
        const home = if (ui_kit.system.in_browser) "" else dialogs.home(&home_buffer);
        var root_buffer: [std.fs.max_path_bytes]u8 = undefined;
        screen.setRunsRoot(outputs.defaultRoot(ui_kit.system.io(), &root_buffer, if (std.mem.eql(u8, home, ".")) "" else home));
        // a pergunta da pasta fica para o primeiro quadro: um projeto da equipe aberto junto já diz onde gravar
        screen.ask_folder_later = !ui_kit.system.in_browser and !jobs.synchronous;
    }

    fn setRunsRoot(screen: *Screen, folder: []const u8) void {
        const length = @min(folder.len, screen.runs_root.len);
        std.mem.copyForwards(u8, screen.runs_root[0..length], folder[0..length]);
        screen.runs_root_len = length;
    }

    /// a pasta das rodadas
    fn runsRoot(screen: *const Screen) []const u8 {
        return screen.runs_root[0..screen.runs_root_len];
    }

    /// abre a janela do sistema de escolher pasta para as rodadas, começando na padrão (criada antes, para a janela
    /// abrir nela). Sem janela do sistema (zenity ou kdialog faltando no Linux), não há escolha: o aviso diz a padrão
    fn askRunsFolder(screen: *Screen) void {
        std.Io.Dir.cwd().createDirPath(ui_kit.system.io(), screen.runsRoot()) catch {};
        screen.asking_folder = true;
        if (!screen.folder_dialog.beginFolder("Escolha a pasta onde o aeroopt grava as rodadas", screen.runsRoot())) screen.folder_answer = .failed;
    }

    /// a resposta da janela da pasta: escolheu, fica nela; cancelou (ou não há janela), o aviso diz a pasta padrão
    fn drawFolderPicker(screen: *Screen, ui: *widgets.Ui, width: f32, height: f32) void {
        if (!screen.asking_folder) return;
        const answer = screen.folder_answer orelse screen.folder_dialog.finished() orelse {
            // a janela do sistema está aberta: a tela fica escurecida e sem reagir até ela fechar
            ui.click_taken = true;
            ui.wheel = 0;
            rl.drawRectangleRec(.{ .x = 0, .y = 0, .width = width, .height = height }, .{ .r = 20, .g = 30, .b = 50, .a = 60 });
            return;
        };
        screen.folder_answer = null;
        screen.asking_folder = false;
        if (answer == .chosen) return screen.setRunsRoot(screen.folder_dialog.path());
        var message = popup.Popup.init(.info, "Pasta das rodadas", popup_tag);
        message.addText(if (answer == .failed) "sem janela de pasta no sistema: as rodadas vão para" else "nenhuma pasta escolhida: as rodadas vão para");
        message.addText(screen.runsRoot());
        message.addButton("Fechar");
        _ = popup.show(message);
    }

    /// abre um problema (`.opt.json`) ou um projeto da sprint pela linha de comando ou pela página
    pub fn openFile(screen: *Screen, path: []const u8) void {
        if (screen.openTeamProject(path)) return;
        screen.panel.openAny(path);
    }

    /// um projeto da equipe (a pasta, a marca ou o `.aero` de trabalho dela): abre o avião e as etapas do projeto e
    /// grava as rodadas em `<projeto>/aeroopt` (sem perguntar a pasta); devolve se `path` era um projeto
    fn openTeamProject(screen: *Screen, path: []const u8) bool {
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const memory = arena.allocator();
        const project_folder = @import("aircraft_model").project_folder;
        const root = project_folder.projectRoot(memory, ui_kit.system.io(), path) orelse return false;
        if (ui_kit.system.in_browser and !(@import("aircraft_model").web_github.unlock(memory, ui_kit.system.io(), root) catch false)) {
            _ = widgets.format(&screen.panel.message, "projeto cifrado: copie o código de entrada nos Projetos da equipe e mande ao capitão", .{});
            return true;
        }
        const now = @import("aircraft_model").aero_file.isoNow(memory, ui_kit.system.io()) catch "";
        const working = project_folder.openWorking(memory, ui_kit.system.io(), root, now) catch |err| {
            _ = widgets.format(&screen.panel.message, "não abriu o projeto {s}: {s}", .{ std.fs.path.basename(root), @errorName(err) });
            return true;
        };
        const runs = std.fs.path.join(memory, &.{ root, "aeroopt" }) catch return true;
        screen.setRunsRoot(runs);
        screen.ask_folder_later = false;
        screen.panel.openAny(working);
        return true;
    }

    /// verdadeiro enquanto a rodada anda
    fn running(screen: *const Screen) bool {
        return screen.paced != null or screen.job.running();
    }

    /// (a cada quadro) anda a rodada da página; verdadeiro uma vez, quando a rodada acabou
    fn advance(screen: *Screen) bool {
        if (screen.paced) |*paced| {
            if (paced.step(ui_kit.system.io(), screen.workers.remote())) return false;
            paced.deinit();
            screen.paced = null;
            screen.workers.stop();
            return true;
        }
        return screen.job.finished();
    }

    /// verdadeiro enquanto a rodada anda ou o avião selecionado monta (o print espera)
    pub fn busy(screen: *Screen) bool {
        return screen.running() or screen.plane_view.busy() or screen.best_plots.busy() or screen.sensitivity.busy() or (screen.select_best and screen.run != null and screen.selected == null);
    }

    /// os prints: `acao=pontuacao`, `variaveis`, `restricoes` ou `configuracao` (o fluxo) abre o submenu;
    /// `problema=<arquivo>` abre o problema; `geracoes=N`; `otimizar` começa a rodada; `melhor` seleciona o melhor
    /// no fim; `eixos=X,Y` escolhe os eixos do mapa (os números da lista)
    pub fn command(screen: *Screen, action: []const u8) void {
        const names = [_][]const u8{ "pontuacao", "variaveis", "configuracao" };
        for (names, 0..) |name, i| if (std.mem.eql(u8, name, action)) screen.panel.openPart(@enumFromInt(i));
        if (std.mem.eql(u8, action, "restricoes")) screen.panel.openConstraints(); // a aba Restrições das Variáveis
        if (std.mem.eql(u8, action, "grandezas")) screen.panel.openQuantityPicker(); // a lista de grandezas das Restrições
        if (std.mem.eql(u8, action, "sala")) screen.room_window.show(ui_kit.system.io()); // a janela Sala…
        if (std.mem.eql(u8, action, "biblioteca")) screen.panel.openLibrary(); // a aba Biblioteca das Variáveis
        if (std.mem.startsWith(u8, action, "exportar=")) screen.panel.exportVariables(action[9..]); // a planilha das variáveis
        if (std.mem.startsWith(u8, action, "importar=")) screen.panel.importVariables(action[9..]);
        if (std.mem.eql(u8, action, "previa_variaveis")) { // a prévia do Excel das variáveis
            screen.panel.preview = &screen.sheet_preview;
            screen.panel.previewVariables();
        }
        if (std.mem.startsWith(u8, action, "salvar_dados=")) screen.sheet_preview.saveWhenReady(action[13..]); // grava a prévia aberta
        if (std.mem.startsWith(u8, action, "lista:")) screen.panel.openListByKey(action[6..]); // a lista marcável de uma variável
        if (std.mem.startsWith(u8, action, "geracoes=")) screen.generations_override = std.fmt.parseInt(usize, action[9..], 10) catch 0;
        if (std.mem.startsWith(u8, action, "problema=")) screen.panel.openFile(action[9..]); // o .opt.json, com o projeto já aberto
        if (std.mem.startsWith(u8, action, "eixo_x=")) screen.axis_x = std.fmt.parseInt(usize, action[7..], 10) catch 0;
        if (std.mem.startsWith(u8, action, "eixo_y=")) screen.axis_y = std.fmt.parseInt(usize, action[7..], 10) catch 1;
        if (std.mem.eql(u8, action, "otimizar")) screen.optimize();
        if (std.mem.eql(u8, action, "pasta")) screen.askRunsFolder(); // a escolha da pasta das rodadas
        if (std.mem.eql(u8, action, "pasta_cancelar")) screen.folder_answer = .cancelled; // a pessoa cancelou
        if (std.mem.eql(u8, action, "melhor")) screen.select_best = true;
        if (std.mem.eql(u8, action, "sensibilidade")) screen.tab = 1;
        if (std.mem.eql(u8, action, "blocos")) screen.panel.openScoreEditor(); // o editor de blocos da pontuação
        if (std.mem.eql(u8, action, "fluxo")) screen.panel.openFlowEditor(); // o editor do fluxo da otimização
        if (std.mem.startsWith(u8, action, "fluxo_bloco=")) screen.panel.flow_editor.editor.selected = std.fmt.parseInt(u32, action[12..], 10) catch null;
        if (std.mem.eql(u8, action, "fluxo_salvar")) { // o Salvar do fluxo (o desenho vira o problema)
            if (screen.panel.problem) |*opened| _ = screen.panel.flow_editor.save(screen.panel.memory(), opened);
        }
        if (std.mem.startsWith(u8, action, "gravar=")) screen.panel.saveFile(action[7..]); // o Gravar… (.toml pelo nome)
        if (std.mem.startsWith(u8, action, "fluxo_rolar=")) { // o quadro da direita do fluxo rolado (o bloco de fluxo_bloco)
            screen.panel.flow_editor.editor.inspector_node = screen.panel.flow_editor.editor.selected;
            screen.panel.flow_editor.editor.inspector_area.offset = std.fmt.parseFloat(f32, action[12..]) catch 0;
            screen.panel.flow_editor.editor.inspector_area.content_height = 1e5; // o quadro ainda não foi desenhado
        }
        if (std.mem.eql(u8, action, "reduzir")) screen.panel.score_editor.editor.reduce();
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
        items: *const equipment.Catalog,
        pub fn optionsOf(lists: Lists, memory: std.mem.Allocator, key: []const u8) ![]const []const u8 {
            const item = inputs.find(key) orelse return &.{};
            return link.available(lists.items, memory, ui_kit.system.io(), lists.project, item);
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
        if (screen.running()) return;
        const problem = if (panel.problem) |*opened| opened else return;
        if (panel.project_data == null) panel.project_data = design.store.empty(std.heap.page_allocator, "") catch null; // o avião em branco
        const project = if (panel.project_data) |*opened| opened else return;
        if (screen.run == null) {
            screen.run = std.heap.page_allocator.create(run_mod.Run) catch return;
            screen.run.?.* = .{};
            screen.run.?.items = &screen.panel.library.catalog;
            screen.columns = std.heap.page_allocator.create(Columns) catch return;
            screen.columns.?.* = .{};
        }
        screen.plane_view.job.cancel(); // a montagem do avião selecionado e os gráficos leem a rodada que vai mudar
        screen.best_plots.cancel();
        screen.sensitivity.cancel();
        screen.selected = null;
        const run = screen.run.?;
        run_mod.prepare(run, ui_kit.system.io(), problem, project.root, Lists{ .project = project, .items = &screen.panel.library.catalog }) catch |failure| {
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
        screen.trials.end(ui_kit.system.io());
        run.trials = null;
        screen.saved_rows = 0;
        if (screen.run_folder.begin(ui_kit.system.io(), screen.runsRoot(), problem_name)) |_| {
            if (screen.trials.begin(ui_kit.system.io(), &screen.run_folder, run)) |_| {
                run.trials = screen.trials.sink();
            } else |_| {}
        } else |_| {
            screen.run_folder.path_len = 0;
            warn("A pasta da rodada não foi criada", screen.runsRoot());
        }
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
        // com a sala aberta, os computadores dela recebem o contexto desta rodada e ajudam nas contas
        run.remote = null;
        if (comptime room_work.available) if (screen.room_window.live()) |rooms| if (rooms.own_room.open()) {
            if (context_mod.write(run.arena.allocator(), ui_kit.system.io(), run, problem, project.root)) |bytes| {
                rooms.own_room.setContext(bytes);
                run.remote = rooms.own_room.remote();
            } else |_| {}
        };
        if (comptime page_workers.in_page) if (context_mod.write(run.arena.allocator(), ui_kit.system.io(), run, problem, project.root)) |bytes| {
            screen.sensitivity.page_context = bytes;
            screen.workers.start(bytes);
            screen.paced = .start(run);
            return;
        } else |_| {};
        _ = screen.job.start(run_mod.execute, .{ run, ui_kit.system.io() });
    }

    /// o que a pessoa pediu na janela Sala…: criar a sala daqui, entrar para ajudar a de outro computador, sair
    fn roomAction(screen: *Screen, action: room_window_mod.Action) void {
        const window = &screen.room_window;
        const name = window.lobby.nameText();
        const password = window.lobby.passwordText();
        const rooms = window.rooms() orelse return window.say("sem memória para a sala", .{});
        if (comptime room_work.in_page) switch (action) {
            .help_page => if (!rooms.page_helper.start(password, name)) window.say("não deu para entrar na sala", .{}),
            .leave => rooms.page_helper.stop(),
            else => {},
        };
        if (comptime !room_work.available) return;
        switch (action) {
            .create => {
                const room_name = window.lobby.roomNameText();
                if (room_name.len == 0) return window.say("dê um nome à sala", .{});
                // a procura continua: o anúncio da própria sala diz o endereço desta máquina na rede (para o navegador)
                rooms.own_room.start(ui_kit.system.io(), room_name, password, name) catch window.say("não deu para abrir a sala nesta rede", .{});
            },
            .help_page => {},
            .join => |index| {
                const found = window.found(index) orelse return;
                rooms.own_room.session.finder.stop();
                rooms.assistant.choose(found, password, name);
                screen.help_thread = core.parallel.spawn(room_work.Helper.help, .{ &rooms.assistant, ui_kit.system.io(), null });
            },
            .leave => {
                if (rooms.own_room.open()) rooms.own_room.stop();
                if (screen.help_thread) |thread| {
                    rooms.assistant.stop.store(true, .release);
                    thread.join();
                    screen.help_thread = null;
                }
                rooms.own_room.session.find(ui_kit.system.io()) catch {};
            },
            .close => {},
        }
    }

    /// a cada quadro: a sala recebe o que chegou e a coluna da esquerda mostra como ela está
    fn roomTick(screen: *Screen) void {
        const panel = &screen.panel;
        if (comptime room_work.in_page) {
            var name: [64]u8 = undefined;
            panel.room_available = room_work.PageHelper.pageRoom(&name) != null;
            const rooms = screen.room_window.live() orelse return;
            const helper = &rooms.page_helper;
            helper.step(ui_kit.system.io());
            panel.room_helping = helper.status != .stopped and helper.status != .refused;
            panel.room_done = helper.done;
            return;
        }
        if (comptime !room_work.available) return;
        panel.room_available = true;
        // as salas só existem depois que a janela Sala… abriu pela primeira vez
        const rooms = screen.room_window.live() orelse return;
        rooms.own_room.tick();
        panel.room_hosting = rooms.own_room.open();
        panel.room_helpers = rooms.own_room.helpers().count;
        panel.room_helping = rooms.assistant.status.load(.acquire) != .stopped;
        panel.room_done = rooms.assistant.done.load(.monotonic);
    }

    /// acompanha a rodada: o andamento na esquerda e o fim
    fn follow(screen: *Screen) void {
        screen.roomTick();
        screen.plane_view.update();
        const sensitivity_done = screen.sensitivity.update();
        const run = screen.run orelse return;
        if (sensitivity_done) screen.saveSensitivity(run);
        screen.best_plots.update(run);
        const panel = &screen.panel;
        const over = screen.advance();
        const done = run.evaluated.load(.acquire);
        if (screen.running()) {
            panel.progress = @as(f32, @floatFromInt(done)) / @as(f32, @floatFromInt(@max(run.total(), 1)));
            // durante a rodada: os aviões tentados vão para o arquivo a cada quadro, e o CSV da otimização é
            // regravado a cada segundo com os que já acabaram (uma rodada parada no meio não perde nada)
            screen.trials.flush(ui_kit.system.io());
            const now = std.Io.Clock.real.now(ui_kit.system.io()).nanoseconds;
            if (screen.run_folder.path_len > 0 and done > screen.saved_rows and now - screen.saved_at >= std.time.ns_per_s) {
                var path_buffer: [std.fs.max_path_bytes]u8 = undefined;
                if (outputs.saveRunCsv(ui_kit.system.io(), &screen.run_folder, &path_buffer, run, done)) |_| {
                    screen.saved_rows = done;
                } else |_| {}
                screen.saved_at = now;
            }
        }
        if (over) {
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
            screen.trials.end(ui_kit.system.io());
            run.trials = null;
            if (screen.run_folder.path_len > 0) {
                var path_buffer: [std.fs.max_path_bytes]u8 = undefined;
                if (outputs.saveRunCsv(ui_kit.system.io(), &screen.run_folder, &path_buffer, run, done)) |_| {
                    screen.saved_rows = done;
                    summary.addText("pasta da rodada:");
                    summary.addText(screen.run_folder.folder());
                    summary.addText(std.fmt.bufPrint(&line, "{d} aviões da busca e {d} tentados dentro das etapas gravados", .{ done, screen.trials.count }) catch "");
                } else |_| summary.addText("o CSV da rodada não foi gravado");
            }
            summary.addButton("Fechar");
            if (!jobs.synchronous or ui_kit.system.in_browser) _ = popup.show(summary); // no print, a tela fica sem a janela por cima
        }
    }

    /// grava o CSV da sensibilidade que acabou de chegar, na pasta da rodada
    fn saveSensitivity(screen: *Screen, run: *const run_mod.Run) void {
        const result = screen.sensitivity.result orelse return;
        screen.sensitivity.saved[0] = 0;
        if (screen.run_folder.path_len == 0 or result.row_count == 0) return;
        var path_buffer: [std.fs.max_path_bytes]u8 = undefined;
        const path = outputs.saveSensitivityCsv(ui_kit.system.io(), &screen.run_folder, &path_buffer, run, result) catch return;
        _ = widgets.format(&screen.sensitivity.saved, "{s}", .{path});
    }

    /// grava o projeto da sprint com o avião `i` na pasta da rodada (`aviao<N>/sprint.json`); devolve o caminho
    fn saveProject(screen: *Screen, i: usize, buffer: []u8) ?[]const u8 {
        const run = screen.run orelse return null;
        if (screen.run_folder.path_len == 0) return null;
        var folder_buffer: [std.fs.max_path_bytes]u8 = undefined;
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
        var buffer: [std.fs.max_path_bytes]u8 = undefined;
        const path = screen.saveProject(i, &buffer) orelse return;
        var message = popup.Popup.init(.info, "Projeto gravado", popup_tag);
        message.addText(path);
        message.addText("os valores do avião estão nos rascunhos das etapas, com a asa e o conjunto já guardados");
        message.addButton("Fechar");
        _ = popup.show(message);
    }

    /// "Abrir no aerosim": grava o projeto do avião e abre o aerosim com ele (todas as análises)
    fn openInAerosim(screen: *Screen, i: usize) void {
        var buffer: [std.fs.max_path_bytes]u8 = undefined;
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
        if (!screen.running()) screen.best_plots.request(run, i); // no meio da rodada, só no fim
    }

    /// desenha a tela inteira e trata o mouse
    pub fn draw(screen: *Screen, ui: *widgets.Ui, width: f32, height: f32) void {
        screen.follow();
        rl.clearBackground(theme.colors.background);
        if (screen.ask_folder_later) {
            screen.ask_folder_later = false;
            screen.askRunsFolder();
        }
        // com um submenu, um popup ou a janela de arquivo aberta, a tela de baixo não recebe o clique nem a roda
        ui.exporter = screen.sheet_preview.exporter(); // o Excel do botão direito abre a prévia desta janela
        screen.panel.preview = &screen.sheet_preview;
        const modal = screen.panel.modal() or screen.room_window.open or screen.sheet_preview.open or popup.active() or screen.asking_folder;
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
                .room => screen.room_window.show(ui_kit.system.io()),
            }
            screen.drawResults(ui, .{ .x = sidebar_width, .y = top, .width = width - sidebar_width, .height = height - top });
            screen.sidebar.draw(0, top, height - top);
        } else {
            const running_now = screen.running();
            if (screen.scroll > 0 and screen.sensitivity.result != null) { // a rolagem pedida na linha de comando (prints)
                screen.sensitivity.plots.offset = screen.scroll;
                screen.scroll = 0;
            }
            screen.sensitivity.draw(ui, .{ .x = 0, .y = top, .width = width, .height = height - top }, if (running_now) null else screen.run, screen.selected, screen.sensitivitySettings());
        }
        var subtitle_buffer: [160]u8 = undefined;
        const subtitle = if (screen.panel.path_len > 0)
            widgets.format(&subtitle_buffer, "{s}", .{screen.panel.fileName()})
        else if (screen.panel.problem != null)
            widgets.format(&subtitle_buffer, "problema do projeto (não gravado)", .{})
        else
            widgets.format(&subtitle_buffer, "nenhum problema aberto", .{});
        // o problema aberto em destaque, como o avião aberto no aerosim
        var name_buffer: [160]u8 = undefined;
        const highlight = if (screen.panel.problem) |opened| widgets.format(&name_buffer, "{s}", .{if (opened.name.len > 0) opened.name else screen.panel.fileName()}) else widgets.format(&name_buffer, "", .{});
        _ = widgets.header(ui, width, "AeroOpt", &.{}, highlight, subtitle);
        _ = widgets.tabBar(ui, .{ .x = 0, .y = widgets.header_height, .width = width, .height = 38 }, &tabs, &screen.tab, 14);
        if (modal) {
            ui.clicked = clicked;
            ui.wheel = wheel;
        }
        // a prévia fica por cima de tudo (ela abre de dentro das Variáveis): com ela aberta, o de baixo não recebe o clique
        const covered = screen.sheet_preview.open;
        if (covered) {
            ui.clicked = false;
            ui.wheel = 0;
        }
        screen.panel.drawModal(ui, .{ .x = 0, .y = 0, .width = width, .height = height });
        if (screen.room_window.draw(ui, .{ .x = 0, .y = 0, .width = width, .height = height })) |action| screen.roomAction(action);
        if (covered) {
            ui.clicked = clicked;
            ui.wheel = wheel;
        }
        screen.sheet_preview.draw(ui, .{ .x = 0, .y = 0, .width = width, .height = height });
        screen.drawFolderPicker(ui, width, height);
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
            if (run.ok[i] and !std.math.isNan(run.score[i]) and run.score[i] > best) { // a linha do melhor só passa por quem fecha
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
            _ = widgets.paragraph(ui.fonts.regular, "Aperte Otimizar: cada avião aparece nos gráficos assim que termina.", inner.x, inner.y + 10, inner.width, 15, theme.colors.label);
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
        const content_height = 5 * (row_height + gap) + selected_height + 2 * gap + 60 + button_row + screen.best_plots.height() + gap;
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

        // por geração: a diversidade da população (1 = espalhada como sorteada, 0 = todos iguais) e a melhor e a
        // média das notas
        const generations = @min(run.generations_done.load(.acquire), run_mod.max_generations);
        var generation_x: [run_mod.max_generations]f64 = undefined;
        for (0..generations) |k| generation_x[k] = @floatFromInt(k + 1);
        plot.lines(ui, .{ .x = x0, .y = y, .width = half, .height = row_height }, .{ .title = "Diversidade", .x_label = "geração", .y_label = "diversidade" }, &.{
            .{ .name = "diversidade da população", .xs = generation_x[0..generations], .ys = run.generation_diversity[0..generations], .points = true, .color = theme.hex(0x1f77b4) },
        });
        plot.lines(ui, .{ .x = x1, .y = y, .width = half, .height = row_height }, .{ .title = "Nota por geração", .x_label = "geração", .y_label = "nota" }, &.{
            .{ .name = "melhor até aqui", .xs = generation_x[0..generations], .ys = run.generation_best[0..generations], .color = theme.colors.ink },
            .{ .name = "média da geração", .xs = generation_x[0..generations], .ys = run.generation_mean[0..generations], .points = true, .color = theme.hex(0xff7f0e) },
        });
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
        if (screen.selected) |i| if (!screen.running()) {
            const button_width: f32 = 300;
            if (dialogs.button(ui, .{ .x = x0, .y = y, .width = button_width, .height = 36 }, "Gravar projeto com este avião")) screen.keepProject(i);
            if (!ui_kit.system.in_browser and dialogs.button(ui, .{ .x = x0 + button_width + gap, .y = y, .width = button_width, .height = 36 }, "Abrir no aerosim (todas as análises)")) screen.openInAerosim(i);
            if (screen.run_folder.path_len > 0) {
                var folder_text: [std.fs.max_path_bytes + 100:0]u8 = undefined;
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
        ui.pushClip(frame.area); // o recorte da Ui conta o fator da tela do celular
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
        ui.popClip();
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
