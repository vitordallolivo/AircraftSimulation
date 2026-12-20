//! A esquerda do aeroopt: abrir e gravar o problema (`.opt.json`, com o avião de partida dentro), um botão por parte do
//! problema (pontuação, variáveis e restrições, configuração) com o resumo ao lado, e Otimizar/Parar.
//! Cada botão abre o submenu por cima da tela; OK fica com o que mudou, Cancelar volta ao que era.
const std = @import("std");
const rl = @import("raylib");
const ui_kit = @import("ui");
const theme = ui_kit.theme;
const widgets = ui_kit.widgets;
const dialogs = ui_kit.dialogs;
const table = ui_kit.table;
const form_mod = ui_kit.form;
const design = @import("design");
const registry = design.registry;
const problem_mod = @import("../../problem/problem.zig");
const inputs = @import("../../problem/inputs.zig");
const summaries = @import("../../problem/summary.zig");
const link = @import("../../problem/project_link.zig");
const variables_io = @import("../../problem/variables_io.zig");
const LibraryTab = @import("library_tab.zig").LibraryTab;
const scoring = @import("../../scoring/scoring.zig");
const store = design.store;
const stages = design.stages;
const ScoreEditor = @import("../editors/score_editor.zig").ScoreEditor;
const FlowEditor = @import("../editors/flow_editor.zig").FlowEditor;
const flow_blocks = @import("../../flow/flow_blocks.zig");
const QuantityPicker = @import("quantity_picker.zig").QuantityPicker;
const run_mod = @import("../../run/run.zig");
const catalog = @import("../../evaluate/catalog.zig");
const evaluate = @import("../../evaluate/evaluate.zig");
const aircraft_values = @import("../../evaluate/aircraft_values.zig");

const Problem = problem_mod.Problem;
const Value = std.json.Value;

pub const Part = summaries.Part;
const Method = summaries.Method;
const scoring_choices = summaries.scoring_choices;
const isolate = summaries.isolate;
const choiceList = summaries.choiceList;
const section_of = summaries.section_of;
const text = summaries.text;
const number = summaries.number;
const boolean = summaries.boolean;
const writeSummary = summaries.writeSummary;

/// o que o painel pede para a tela fazer
pub const Request = enum { none, optimize, stop, room };

/// o maior número de itens numa lista marcável
const max_list = 256;

pub const Panel = struct {
    arena: std.heap.ArenaAllocator = std.heap.ArenaAllocator.init(std.heap.page_allocator),
    problem: ?Problem = null,
    path: [std.fs.max_path_bytes]u8 = undefined,
    path_len: usize = 0,
    project: [std.fs.max_path_bytes]u8 = undefined,
    project_len: usize = 0,
    picker: dialogs.FilePicker = .{},
    /// a prévia do Excel do programa (a tela liga): exportar as variáveis em .xlsx passa por ela, como no aerosim
    preview: ?*ui_kit.sheet_window.SheetWindow = null,
    pending: enum { none, open_problem, save_problem, export_variables, import_variables, add_library } = .none,
    /// a aba Biblioteca das Variáveis (perfis, motores, hélices, baterias e equipamentos)
    library_tab: LibraryTab = .{},
    /// a biblioteca do programa (os motores, as hélices e as baterias do usuário, as mesmas do aerosim)
    library: design.library.Library = .{},
    library_kind: design.library.Kind = .airfoils, // o que o arquivo escolhido vai ser na biblioteca
    // o que o regulamento da pontuação muda nas etapas, em texto (lido de novo só quando a pontuação muda)
    rules_for: [160]u8 = undefined,
    rules_for_len: usize = 0,
    rules_text: [600]u8 = undefined,
    rules_len: usize = 0,
    menu: ?Part = null,
    before: []const u8 = "", // o problema ao abrir o submenu (Cancelar volta a ele)
    group_tab: usize = 0, // a aba de grupo do submenu Variáveis
    variable_table: table.EditTable = .{},
    constraint_table: table.EditTable = .{},
    menu_scroll: ui_kit.scroll.ScrollArea = .{},
    sidebar_scroll: ui_kit.scroll.ScrollArea = .{}, // a coluna inteira rola quando os resumos não cabem
    menu_groups: [6]form_mod.Group = undefined,
    menu_fields: [16]form_mod.Field = undefined,
    menu_form: form_mod.Form = undefined,
    // a sala de cálculo (a tela atualiza a cada quadro): aberta aqui, quantos ajudam, se esta máquina ajuda outra
    room_available: bool = false,
    room_hosting: bool = false,
    room_helpers: usize = 0,
    room_helping: bool = false,
    room_done: usize = 0,
    project_data: ?store.Project = null, // o projeto da sprint aberto (os valores do avião e os perfis dele)
    list_item: ?*const inputs.Input = null, // a lista marcável aberta (por cima do submenu Variáveis)
    quantity_picker: QuantityPicker = .{}, // a lista de grandezas do avião (uma restrição nova)
    picker_plane: ?evaluate.Designed = null, // o avião de partida montado uma vez, para a lista das grandezas
    list_names: []const []const u8 = &.{},
    list_marks: [max_list]bool = undefined,
    list_scroll: ui_kit.scroll.ScrollArea = .{},
    running: bool = false,
    progress: f32 = 0,
    message: [200:0]u8 = [_:0]u8{0} ** 200,
    /// o editor de blocos da pontuação (aberto pelo submenu Pontuação)
    score_editor: ScoreEditor = .{},
    /// o editor de blocos do fluxo da otimização (botão "Fluxo…")
    flow_editor: FlowEditor = .{},

    pub fn memory(panel: *Panel) std.mem.Allocator {
        return panel.arena.allocator();
    }

    /// o nome do arquivo do problema aberto (vazio se nenhum)
    pub fn fileName(panel: *const Panel) []const u8 {
        return std.fs.path.basename(panel.path[0..panel.path_len]);
    }

    fn say(panel: *Panel, comptime fmt: []const u8, args: anytype) void {
        _ = widgets.format(&panel.message, fmt, args);
    }

    /// lê o problema de um arquivo (o anterior sai da memória)
    pub fn openFile(panel: *Panel, path: []const u8) void {
        var fresh = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        const opened = problem_mod.load(fresh.allocator(), ui_kit.system.io(), path) catch |err| {
            fresh.deinit();
            panel.say("não deu para abrir {s}: {s}", .{ std.fs.path.basename(path), switch (err) {
                error.CannotRead => "o arquivo não abre",
                error.NotProblem => "não é um problema do aeroopt",
                error.OutOfMemory => "falta memória",
            } });
            return;
        };
        // o avião de partida vem dentro do mesmo arquivo (`params.projeto`): um arquivo só abre tudo
        if (embeddedProject(&opened)) |root| panel.useEmbedded(root, path);
        panel.arena.deinit();
        panel.arena = fresh;
        panel.problem = opened;
        summaries.migrateCategories(panel.memory(), &panel.problem.?) catch {}; // as categorias antigas viram a variável
        _ = link.foldBounds(&panel.problem.?); // o que é variável não fica também como restrição
        _ = variables_io.applyMasses(&panel.problem.?, panel.projectPointer(), ui_kit.system.io()); // as massas do ano
        _ = variables_io.applyEquipment(&panel.problem.?, panel.projectPointer()); // a soma dos equipamentos
        panel.menu = null;
        const length = @min(path.len, panel.path.len);
        @memcpy(panel.path[0..length], path[0..length]);
        panel.path_len = length;
        panel.say("{s}: {d} variáveis livres de {d}", .{ std.fs.path.basename(path), opened.freeCount(), opened.variables.len });
    }

    /// grava o problema em `path`
    pub fn saveFile(panel: *Panel, path: []const u8) void {
        const opened = &(panel.problem orelse return);
        // o avião de partida vai dentro do mesmo arquivo: abrir ele abre tudo
        if (panel.project_data) |*project| {
            if (opened.params != .object) opened.params = .{ .object = .empty };
            const copy = stages.clone(panel.memory(), project.root) catch Value.null;
            // sem avião aberto (o projeto vazio do começo), nada vai junto
            if (copy == .object and copy.object.count() > 0) opened.params.object.put(panel.memory(), "projeto", copy) catch {};
        }
        const as_toml = std.mem.endsWith(u8, path, ".toml"); // o mesmo problema em TOML, se o nome pede
        const bytes = (if (as_toml) problem_mod.writeToml(panel.memory(), opened) else problem_mod.write(panel.memory(), opened)) catch {
            panel.say("falta memória para gravar", .{});
            return;
        };
        std.Io.Dir.cwd().writeFile(ui_kit.system.io(), .{ .sub_path = path, .data = bytes }) catch {
            panel.say("não deu para gravar {s}", .{std.fs.path.basename(path)});
            return;
        };
        const length = @min(path.len, panel.path.len);
        @memcpy(panel.path[0..length], path[0..length]);
        panel.path_len = length;
        panel.say("gravado em {s}", .{std.fs.path.basename(path)});
    }

    /// monta a planilha das variáveis, das restrições e das massas padrão e abre a prévia (de lá se grava)
    pub fn previewVariables(panel: *Panel) void {
        const opened = &(panel.problem orelse return);
        const window = panel.preview orelse return panel.say("{s}", .{"a prévia da planilha não está ligada"});
        const bytes = variables_io.exportBytes(panel.memory(), ui_kit.system.io(), opened, panel.projectPointer(), .xlsx) catch {
            panel.say("não deu para montar a planilha das variáveis", .{});
            return;
        };
        window.previewWorkbook("Variáveis", "variaveis.xlsx", bytes);
    }

    /// grava as variáveis, as restrições e as massas padrão por ano numa planilha ou num JSON (pela extensão)
    pub fn exportVariables(panel: *Panel, path: []const u8) void {
        const opened = &(panel.problem orelse return);
        const format = variables_io.Format.of(path) orelse .xlsx;
        const io = ui_kit.system.io();
        const bytes = variables_io.exportBytes(panel.memory(), io, opened, panel.projectPointer(), format) catch {
            panel.say("não deu para montar o arquivo das variáveis", .{});
            return;
        };
        var with_extension: [std.fs.max_path_bytes]u8 = undefined;
        const target = if (variables_io.Format.of(path) == null) std.fmt.bufPrint(&with_extension, "{s}.xlsx", .{path}) catch path else path;
        std.Io.Dir.cwd().writeFile(io, .{ .sub_path = target, .data = bytes }) catch {
            panel.say("não deu para gravar {s}", .{std.fs.path.basename(target)});
            return;
        };
        panel.say("variáveis gravadas em {s}", .{std.fs.path.basename(target)});
    }

    /// traz de volta as variáveis, as restrições e as massas padrão de uma planilha ou de um JSON
    pub fn importVariables(panel: *Panel, path: []const u8) void {
        const opened = &(panel.problem orelse return);
        const format = variables_io.Format.of(path) orelse {
            panel.say("{s}: use uma planilha .xlsx ou um .json", .{std.fs.path.basename(path)});
            return;
        };
        const io = ui_kit.system.io();
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, panel.memory(), .limited(64 << 20)) catch {
            panel.say("não deu para ler {s}", .{std.fs.path.basename(path)});
            return;
        };
        const imported = variables_io.importBytes(panel.memory(), io, opened, panel.projectPointer(), bytes, format) catch {
            panel.say("{s} não tem as abas Variáveis, Restrições ou Massas padrão que o aeroopt grava", .{std.fs.path.basename(path)});
            return;
        };
        if (panel.menu != null and panel.menu.? == .variables) panel.fillConstraintForm(opened);
        if (imported.year.len > 0)
            panel.say("{s}: {d} variáveis, {d} restrições e as massas de {s} no avião", .{ std.fs.path.basename(path), imported.variables, imported.constraints, imported.year })
        else
            panel.say("{s}: {d} variáveis e {d} restrições", .{ std.fs.path.basename(path), imported.variables, imported.constraints });
    }

    /// começa do zero, sem arquivo nenhum: o avião de partida é o projeto em branco (os valores padrão de cada etapa)
    /// e o problema tem todas as entradas do catálogo, com a asa (envergadura e área) livre e o MTOW como nota. É o
    /// começo de quando o regulamento acabou de sair e ainda não se sabe como o avião vai ser
    pub fn newProblem(panel: *Panel) void {
        var fresh = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        const fresh_memory = fresh.allocator();
        const variables = fresh_memory.alloc(problem_mod.Variable, inputs.all.len) catch {
            fresh.deinit();
            return;
        };
        for (inputs.all, variables) |item, *variable| variable.* = .{
            .key = item.key,
            .kind = item.kind,
            .lower = item.lower,
            .upper = item.upper,
            .group = item.group.label(),
            .free = std.mem.eql(u8, item.key, "wing.span") or std.mem.eql(u8, item.key, "wing.area"),
        };
        if (panel.project_data == null) {
            panel.project_data = store.empty(std.heap.page_allocator, "") catch null;
            panel.project_len = 0;
        }
        panel.arena.deinit();
        panel.arena = fresh;
        panel.problem = .{ .name = "novo", .variables = variables, .scoring = "MTOW" };
        panel.menu = null;
        panel.path_len = 0;
        panel.say("problema novo: avião em branco, envergadura e área livres, nota = MTOW (mude em cada botão)", .{});
    }

    /// abre o projeto da sprint (o avião de partida e os valores de cada entrada) e monta o problema a partir das
    /// variáveis dele, como a tela antiga
    pub fn openProject(panel: *Panel, path: []const u8) void {
        if (!panel.loadProject(path)) return;
        var fresh = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        const name = displayName(path);
        const built = link.fromProject(fresh.allocator(), &panel.project_data.?, name) catch {
            fresh.deinit();
            panel.say("projeto {s} aberto, mas o problema não se montou", .{std.fs.path.basename(path)});
            return;
        };
        panel.arena.deinit();
        panel.arena = fresh;
        panel.problem = built;
        _ = link.foldBounds(&panel.problem.?);
        panel.menu = null;
        panel.path_len = 0;
        panel.say("projeto {s}: {d} variáveis livres de {d}", .{ name, built.freeCount(), built.variables.len });
    }

    /// o nome de um arquivo de projeto: o da pasta, para o `.aero` de trabalho de um projeto da equipe
    fn displayName(path: []const u8) []const u8 {
        if (@import("aircraft_model").project_folder.rootOfWorking(path)) |root| return std.fs.path.basename(root);
        return std.fs.path.stem(path);
    }

    /// lê o projeto da sprint sem mexer no problema; falso se não abriu. Um `.aero` traz o projeto das etapas dele
    fn loadProject(panel: *Panel, path: []const u8) bool {
        const is_aero = std.ascii.endsWithIgnoreCase(path, ".aero");
        const opened = (if (is_aero) design.stages.documentProject(ui_kit.system.io(), path) else store.open(std.heap.page_allocator, ui_kit.system.io(), path)) catch |err| {
            const shown = displayName(path);
            if (err == error.NotProject and is_aero) panel.say("{s}: o avião não tem as etapas do aerosim para montar o problema", .{shown}) else panel.say("não deu para abrir o projeto {s}: {s}", .{ shown, @errorName(err) });
            return false;
        };
        if (panel.project_data) |*old| old.deinit();
        panel.project_data = opened;
        const length = @min(path.len, panel.project.len);
        @memcpy(panel.project[0..length], path[0..length]);
        panel.project_len = length;
        return true;
    }

    /// o projeto que o arquivo do problema leva dentro (`params.projeto`), se levar
    fn embeddedProject(opened: *const problem_mod.Problem) ?Value {
        if (opened.params != .object) return null;
        const stored = opened.params.object.get("projeto") orelse return null;
        return if (stored == .object) stored else null;
    }

    /// passa a usar o projeto que veio dentro do arquivo `path` (o nome mostrado é o do arquivo)
    fn useEmbedded(panel: *Panel, root: Value, path: []const u8) void {
        var project = store.empty(std.heap.page_allocator, "") catch return panel.say("falta memória para o projeto", .{});
        project.root = stages.clone(project.memory(), root) catch {
            project.deinit();
            return panel.say("falta memória para o projeto", .{});
        };
        project.reserve() catch {};
        if (panel.project_data) |*old| old.deinit();
        panel.project_data = project;
        const length = @min(path.len, panel.project.len);
        @memcpy(panel.project[0..length], path[0..length]);
        panel.project_len = length;
    }

    /// abre um arquivo da linha de comando ou da página: o projeto da sprint (tem os rascunhos) ou o problema
    pub fn openAny(panel: *Panel, path: []const u8) void {
        if (std.ascii.endsWithIgnoreCase(path, ".aero")) return panel.openProject(path); // o avião do aerosim, com as etapas
        var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer scratch.deinit();
        const bytes = std.Io.Dir.cwd().readFileAlloc(ui_kit.system.io(), path, scratch.allocator(), .limited(1 << 24)) catch return panel.openFile(path);
        const root = std.json.parseFromSliceLeaky(Value, scratch.allocator(), bytes, .{}) catch return panel.openFile(path);
        const is_project = root == .object and root.object.get("formato") == null and (root.object.get("wing_draft") != null or root.object.get("requirements") != null);
        if (is_project) panel.openProject(path) else panel.openFile(path);
    }

    /// o projeto aberto, se houver
    fn projectPointer(panel: *Panel) ?*store.Project {
        return if (panel.project_data) |*opened| opened else null;
    }

    /// verdadeiro com um submenu ou uma janela de arquivo aberta (a tela de baixo não recebe o clique)
    pub fn modal(panel: *const Panel) bool {
        return panel.menu != null or panel.list_item != null or panel.quantity_picker.open or panel.picker.open or panel.score_editor.active() or panel.flow_editor.active();
    }

    /// a coluna da esquerda; devolve o que se pediu (otimizar, parar)
    pub fn drawSidebar(panel: *Panel, ui: *widgets.Ui, rect: rl.Rectangle) Request {
        rl.drawRectangleRec(rect, theme.colors.panel);
        rl.drawRectangleRec(.{ .x = rect.x + rect.width - 1, .y = rect.y, .width = 1, .height = rect.height }, theme.colors.line);
        const pad: f32 = 12;
        const x = rect.x + pad;
        const width = rect.width - 2 * pad - 14; // a barra de rolar fica à direita
        var y = panel.sidebar_scroll.begin(ui, rect) + 10;
        defer panel.sidebar_scroll.end(ui, rect, y + 12);
        var request: Request = .none;

        y = section(ui, "Problema", x, y, width);
        const half = (width - 8) / 2;
        if (dialogs.button(ui, .{ .x = x, .y = y, .width = half, .height = 30 }, "Abrir…")) {
            panel.pending = .open_problem;
            panel.picker.show("Abrir: o problema (.opt.json ou .opt.toml) ou o projeto de uma sprint", "data", &.{ ".json", ".toml" });
        }
        if (dialogs.button(ui, .{ .x = x + half + 8, .y = y, .width = half, .height = 30 }, "Gravar…")) {
            if (panel.problem == null) panel.say("abra um problema antes de gravar", .{}) else {
                panel.pending = .save_problem;
                const name = if (panel.path_len > 0) panel.fileName() else "problema.opt.json";
                panel.picker.showSave("Gravar o problema com o avião de partida (.opt.json ou .opt.toml)", "data", &.{ ".json", ".toml" }, name);
            }
        }
        y += 40;
        y = section(ui, "O problema", x, y, width);
        // só os botões: o que cada parte tem fica no submenu dela
        inline for (std.meta.fields(Part)) |field| {
            const part: Part = @enumFromInt(field.value);
            if (dialogs.button(ui, .{ .x = x, .y = y, .width = width, .height = 30 }, part.caption())) {
                if (panel.problem == null) panel.say("abra um problema primeiro", .{}) else panel.openMenu(part);
            }
            y += 38;
        }
        y += 6;
        if (panel.room_available) {
            var room_label: [48]u8 = undefined;
            const room_text = if (panel.room_hosting)
                widgets.format(&room_label, "Sala… ({d} ajudando)", .{panel.room_helpers})
            else if (panel.room_helping)
                widgets.format(&room_label, "Sala… (ajudando: {d})", .{panel.room_done})
            else
                widgets.format(&room_label, "Sala…", .{});
            if (dialogs.button(ui, .{ .x = x, .y = y, .width = width, .height = 30 }, room_text)) request = .room;
            y += 44;
        }

        if (widgets.primaryButton(ui, .{ .x = x, .y = y, .width = half, .height = 34 }, "▶ Otimizar", !panel.running and panel.problem != null)) request = .optimize;
        if (dialogs.button(ui, .{ .x = x + half + 8, .y = y, .width = half, .height = 34 }, "Parar") and panel.running) request = .stop;
        y += 44;
        widgets.progressBar(.{ .x = x, .y = y, .width = width, .height = 7 }, panel.progress);
        y += 16;
        y += widgets.paragraph(ui.fonts.regular, std.mem.sliceTo(&panel.message, 0), x, y, width, 13, theme.colors.muted);
        return request;
    }

    /// as janelas por cima da tela inteira: o submenu aberto e a de arquivo
    pub fn drawModal(panel: *Panel, ui: *widgets.Ui, whole: rl.Rectangle) void {
        // o editor de blocos fica por cima de tudo e com todo o mouse: o submenu de baixo não é desenhado (ele
        // pegaria o clique antes)
        if (panel.score_editor.active()) return panel.drawScoreEditor(ui, whole);
        if (panel.flow_editor.active()) {
            if (panel.problem) |*opened| panel.flow_editor.draw(ui, whole, panel.memory(), opened) else panel.flow_editor.close();
            return;
        }
        if (panel.menu) |part| panel.drawMenu(ui, whole, part);
        if (panel.list_item) |item| panel.drawList(ui, whole, item);
        if (panel.quantity_picker.draw(ui, whole)) |choice| if (panel.problem) |*opened| switch (choice) {
            .picked => |key| panel.addPathConstraint(opened, key),
            .created => |made| panel.addUserQuantity(opened, made.name, made.text),
        };
        if (panel.picker.draw(ui, whole)) |path| {
            const what = panel.pending;
            panel.pending = .none;
            switch (what) {
                .open_problem => panel.openAny(path), // um projeto que veio por aqui abre como projeto
                .save_problem => panel.saveFile(path),
                .export_variables => panel.exportVariables(path),
                .import_variables => panel.importVariables(path),
                .add_library => panel.library_tab.addFile(&panel.library, panel.memory(), panel.library_kind, path),
                .none => {},
            }
        }
    }

    fn drawScoreEditor(panel: *Panel, ui: *widgets.Ui, whole: rl.Rectangle) void {
        panel.score_editor.draw(ui, whole);
        if (panel.score_editor.saved_path) |path| {
            panel.score_editor.saved_path = null;
            panel.rules_for_len = 0; // o arquivo mudou: o que o regulamento muda é lido de novo
            if (panel.problem) |*opened| {
                opened.scoring = panel.memory().dupe(u8, path) catch opened.scoring;
                if (panel.menu != null and panel.menu.? == .score) panel.fillScore(opened);
            }
        }
    }

    /// abre o editor de blocos com o fluxo da otimização do problema
    pub fn openFlowEditor(panel: *Panel) void {
        const opened = &(panel.problem orelse return);
        panel.flow_editor.open(opened, if (panel.project_data) |project| project.root else null);
    }

    /// abre o editor de blocos com a pontuação do problema (os prints)
    pub fn openScoreEditor(panel: *Panel) void {
        const opened = &(panel.problem orelse return);
        if (panel.menu != null and panel.menu.? == .score) panel.applyScore(opened);
        panel.score_editor.user = panel.userQuantities(opened);
        panel.score_editor.open(opened.scoring, if (panel.project_data) |project| project.root else null);
    }

    // ------------------------------------------------------------------ resumos

    /// o resumo ao lado do botão de uma parte
    fn summary(panel: *Panel, part: Part, buffer: []u8) []const u8 {
        const opened = &(panel.problem orelse return "—");
        var out: std.Io.Writer = .fixed(buffer);
        switch (part) { // o que não couber fica de fora
            .settings => flow_blocks.writeSummary(&out, opened) catch {},
            .variables => {
                writeSummary(&out, opened, .variables) catch {};
                out.writeAll("\nrestrições: ") catch {};
                summaries.writeConstraints(&out, opened) catch {};
            },
            .score => {
                writeSummary(&out, opened, .score) catch {};
                const rules = panel.rulesOf(opened.scoring);
                if (rules.len > 0) out.print("\no regulamento muda nas etapas: {s}", .{rules}) catch {};
            },
        }
        const written = out.buffered();
        return if (written.len == 0) "—" else written;
    }

    /// o que o regulamento da pontuação `name` muda nas etapas ("corrida de decolagem ≤ 8 m; ..."), guardado até a
    /// pontuação mudar
    fn rulesOf(panel: *Panel, name: []const u8) []const u8 {
        if (panel.rules_for_len == name.len and std.mem.eql(u8, panel.rules_for[0..name.len], name)) return panel.rules_text[0..panel.rules_len];
        const length = @min(name.len, panel.rules_for.len);
        @memcpy(panel.rules_for[0..length], name[0..length]);
        panel.rules_for_len = length;
        panel.rules_len = 0;
        var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer scratch.deinit();
        const loaded = scoring.load(scratch.allocator(), ui_kit.system.io(), name) catch return "";
        var out: std.Io.Writer = .fixed(&panel.rules_text);
        for (loaded.modules, 0..) |item, i| {
            if (i > 0) out.writeAll("; ") catch break;
            if (item.quantity.len > 0) {
                const quantity = registry.quantity(item.quantity);
                const sign: []const u8 = switch (item.comparison) {
                    .at_most => "≤",
                    .at_least => "≥",
                    .equal => "=",
                };
                out.print("{s} {s} {d}{s}{s}", .{ quantity.label, sign, item.value, if (quantity.unit.len > 0) " " else "", quantity.unit }) catch break;
            } else {
                const dot = std.mem.indexOfScalar(u8, item.field, '.') orelse 0;
                const key = item.field[if (dot > 0) dot + 1 else 0..];
                const label = for (registry.requirement_fields ++ registry.rule_fields) |field| {
                    if (std.mem.eql(u8, field.key, key)) break field.label;
                } else key;
                out.print("{s} = {d}", .{ label, item.value }) catch break;
            }
        }
        panel.rules_len = out.buffered().len;
        return panel.rules_text[0..panel.rules_len];
    }

    // ------------------------------------------------------------------ submenus

    /// abre as Variáveis na aba Biblioteca (os prints)
    pub fn openLibrary(panel: *Panel) void {
        panel.openPart(.variables);
        panel.group_tab = std.meta.fields(inputs.Group).len + 1;
    }

    /// abre as Variáveis na aba Restrições (os prints)
    pub fn openConstraints(panel: *Panel) void {
        panel.openPart(.variables);
        panel.group_tab = std.meta.fields(inputs.Group).len;
    }

    /// abre o submenu de uma parte (se houver problema aberto)
    pub fn openPart(panel: *Panel, part: Part) void {
        if (panel.problem != null) panel.openMenu(part);
    }

    fn openMenu(panel: *Panel, part: Part) void {
        if (part == .settings) return panel.openFlowEditor(); // a configuração é o fluxo
        const opened = &(panel.problem orelse return);
        panel.before = problem_mod.write(panel.memory(), opened) catch "";
        panel.menu = part;
        panel.menu_scroll = .{};
        switch (part) {
            .variables => panel.fillConstraintForm(opened), // a aba Restrições
            .score => panel.fillScore(opened),
            .settings => {}, // o fluxo abre no editor de blocos
        }
    }

    fn closeMenu(panel: *Panel, keep: bool) void {
        const part = panel.menu orelse return;
        panel.menu = null;
        const opened = &(panel.problem orelse return);
        if (!keep) {
            if (panel.before.len > 0) {
                if (problem_mod.parse(panel.memory(), panel.before)) |restored| panel.problem = restored else |_| {}
            }
            return;
        }
        switch (part) {
            .score => panel.applyScore(opened),
            .variables => panel.applyConstraintForm(opened),
            .settings => {},
        }
    }

    fn drawMenu(panel: *Panel, ui: *widgets.Ui, whole: rl.Rectangle, part: Part) void {
        const covered = panel.list_item != null or panel.picker.open; // a lista marcável ou o arquivo por cima fica com o clique
        const clicked = ui.clicked;
        const wheel = ui.wheel;
        if (covered) {
            ui.clicked = false;
            ui.wheel = 0;
        }
        defer if (covered) {
            ui.clicked = clicked;
            ui.wheel = wheel;
            ui.click_taken = false; // o clique é da lista de cima, que é desenhada depois
        };
        if (!covered and rl.isKeyPressed(.escape)) return panel.closeMenu(false);
        rl.drawRectangleRec(whole, .{ .r = 20, .g = 30, .b = 50, .a = 90 });
        const wide = part == .variables;
        const box_width = @min(whole.width - 80, if (wide) @as(f32, 1100) else 640);
        const box_height = @min(whole.height - 80, if (wide) @as(f32, 760) else 560);
        const box: rl.Rectangle = .{ .x = whole.x + (whole.width - box_width) / 2, .y = whole.y + (whole.height - box_height) / 2, .width = box_width, .height = box_height };
        const inner = widgets.card(ui, box, part.title());
        const footer: f32 = 50;
        const body: rl.Rectangle = .{ .x = inner.x, .y = inner.y, .width = inner.width, .height = inner.height - footer };
        const opened = &(panel.problem orelse return);
        switch (part) {
            .variables => panel.drawVariables(ui, body, opened),
            .score, .settings => _ = panel.menu_form.draw(ui, body),
        }
        if (part == .score and widgets.primaryButton(ui, .{ .x = box.x + 20, .y = box.y + box.height - 46, .width = 250, .height = 32 }, "Criar ou editar em blocos", true)) return panel.openScoreEditor();
        if (part == .variables) {
            if (dialogs.button(ui, .{ .x = box.x + 20, .y = box.y + box.height - 46, .width = 130, .height = 32 }, "Importar…")) {
                panel.pending = .import_variables;
                panel.picker.show("Importar variáveis (.xlsx ou .json)", "data", &.{ ".xlsx", ".json" });
            }
            if (dialogs.button(ui, .{ .x = box.x + 160, .y = box.y + box.height - 46, .width = 150, .height = 32 }, "Exportar Excel…")) panel.previewVariables();
            if (dialogs.button(ui, .{ .x = box.x + 320, .y = box.y + box.height - 46, .width = 150, .height = 32 }, "Exportar JSON…")) {
                panel.pending = .export_variables;
                panel.picker.showSave("Exportar variáveis, restrições e massas (.json)", "data", &.{".json"}, "variaveis.json");
            }
        }
        if (part != .variables) _ = panel.menu_form.drawOpen(ui);
        if (dialogs.button(ui, .{ .x = box.x + box.width - 250, .y = box.y + box.height - 46, .width = 110, .height = 32 }, "Cancelar")) return panel.closeMenu(false);
        if (widgets.primaryButton(ui, .{ .x = box.x + box.width - 130, .y = box.y + box.height - 46, .width = 110, .height = 32 }, "OK", true)) return panel.closeMenu(true);
        ui.click_taken = true;
        ui.wheel = 0;
    }

    // ---- a lista marcável de uma variável (perfis, motores, hélices, baterias, escolhas)

    /// abre a lista marcável de uma variável pela chave (os prints)
    pub fn openListByKey(panel: *Panel, key: []const u8) void {
        const opened = &(panel.problem orelse return);
        const item = inputs.find(key) orelse return;
        panel.openList(opened, item);
    }

    fn openList(panel: *Panel, opened: *Problem, item: *const inputs.Input) void {
        const names = link.available(&panel.library.catalog, panel.memory(), ui_kit.system.io(), panel.projectPointer(), item) catch &.{};
        panel.list_names = names[0..@min(names.len, max_list)];
        const variable = opened.variable(item.key);
        for (panel.list_names, 0..) |name, i| {
            panel.list_marks[i] = false;
            if (variable) |found| for (found.options) |option| if (std.mem.eql(u8, option, name)) {
                panel.list_marks[i] = true;
            };
        }
        panel.list_item = item;
        panel.list_scroll = .{};
    }

    fn drawList(panel: *Panel, ui: *widgets.Ui, whole: rl.Rectangle, item: *const inputs.Input) void {
        if (rl.isKeyPressed(.escape)) {
            panel.list_item = null;
            return;
        }
        rl.drawRectangleRec(whole, .{ .r = 20, .g = 30, .b = 50, .a = 60 });
        const box_height = @min(whole.height - 120, 560);
        const box: rl.Rectangle = .{ .x = whole.x + (whole.width - 440) / 2, .y = whole.y + (whole.height - box_height) / 2, .width = 440, .height = box_height };
        var title_buffer: [160]u8 = undefined;
        const inner = widgets.card(ui, box, widgets.format(&title_buffer, "{s}: o que a busca pode escolher", .{item.label}));
        theme.text(ui.fonts.regular, "nenhum marcado: fica o do avião", inner.x + 4, inner.y + 2, 13, theme.colors.muted);
        const area: rl.Rectangle = .{ .x = inner.x, .y = inner.y + 24, .width = inner.width, .height = inner.height - 24 - 50 };
        const top = panel.list_scroll.begin(ui, area);
        var y = top;
        var name_buffer: [128]u8 = undefined;
        for (panel.list_names, 0..) |name, i| {
            const row: rl.Rectangle = .{ .x = area.x, .y = y, .width = area.width - 12, .height = 28 };
            if (ui.hovering(row)) rl.drawRectangleRec(row, theme.colors.hover);
            widgets.checkBox(.{ .x = row.x + 6, .y = row.y + 6, .width = 16, .height = 16 }, panel.list_marks[i]);
            theme.text(ui.fonts.regular, widgets.format(&name_buffer, "{s}", .{name}), row.x + 32, row.y + 6, 14, theme.colors.ink);
            if (ui.clickedIn(row)) panel.list_marks[i] = !panel.list_marks[i];
            y += 28;
        }
        if (panel.list_names.len == 0) theme.text(ui.fonts.regular, "nada para escolher (abra o projeto da sprint)", area.x + 6, y + 6, 14, theme.colors.muted);
        panel.list_scroll.end(ui, area, y);
        if (dialogs.button(ui, .{ .x = box.x + box.width - 250, .y = box.y + box.height - 46, .width = 110, .height = 32 }, "Cancelar")) panel.list_item = null;
        if (widgets.primaryButton(ui, .{ .x = box.x + box.width - 130, .y = box.y + box.height - 46, .width = 110, .height = 32 }, "OK", true)) panel.applyList(item);
        ui.click_taken = true;
        ui.wheel = 0;
    }

    /// os marcados viram as opções da variável; com algum marcado ela fica livre
    fn applyList(panel: *Panel, item: *const inputs.Input) void {
        panel.list_item = null;
        const opened = &(panel.problem orelse return);
        const variable = opened.variable(item.key) orelse panel.addVariable(opened, item) orelse return;
        var marked: std.ArrayList([]const u8) = .empty;
        for (panel.list_names, 0..) |name, i| if (panel.list_marks[i]) marked.append(panel.memory(), panel.memory().dupe(u8, name) catch return) catch return;
        variable.options = marked.items;
        variable.free = marked.items.len > 0;
    }

    // ---- Variáveis

    fn drawVariables(panel: *Panel, ui: *widgets.Ui, body: rl.Rectangle, opened: *Problem) void {
        var x = body.x + 4;
        const y = body.y + 4;
        theme.text(ui.fonts.regular, "isolar (só as numéricas; as listas ficam como estão):", x, y + 7, 13, theme.colors.label);
        x += 340;
        inline for (std.meta.fields(inputs.Group)) |field| {
            const group: inputs.Group = @enumFromInt(field.value);
            var buffer: [48]u8 = undefined;
            const caption = widgets.format(&buffer, "{s}", .{group.label()});
            const width = theme.textWidth(ui.fonts.regular, caption, 14) + 20;
            if (dialogs.button(ui, .{ .x = x, .y = y, .width = width, .height = 28 }, caption)) isolate(opened, group);
            x += width + 6;
        }
        if (dialogs.button(ui, .{ .x = x, .y = y, .width = 80, .height = 28 }, "nenhuma")) isolate(opened, null);

        // uma aba por grupo e, por último, as restrições (o que o avião tem de cumprir)
        const group_count = std.meta.fields(inputs.Group).len;
        var labels: [group_count + 2][:0]const u8 = undefined;
        var label_buffers: [group_count][48]u8 = undefined;
        inline for (std.meta.fields(inputs.Group), 0..) |field, i| {
            const group: inputs.Group = @enumFromInt(field.value);
            labels[i] = widgets.format(&label_buffers[i], "{s}", .{group.label()});
        }
        labels[group_count] = "Restrições";
        labels[group_count + 1] = "Biblioteca";
        _ = widgets.tabBar(ui, .{ .x = body.x, .y = y + 38, .width = body.width, .height = 34 }, &labels, &panel.group_tab, 14);
        const below: rl.Rectangle = .{ .x = body.x, .y = y + 80, .width = body.width, .height = body.y + body.height - (y + 80) };
        if (panel.group_tab == group_count) return panel.drawConstraints(ui, below, opened);
        if (panel.group_tab == group_count + 1) {
            switch (panel.library_tab.draw(&panel.library, ui, below, panel.memory(), opened, panel.projectPointer())) {
                .add_file => |kind| {
                    panel.pending = .add_library;
                    panel.library_kind = kind;
                    panel.picker.show("Acrescentar à biblioteca (.dat)", "data", &.{".dat"});
                },
                .none => {},
            }
            return;
        }
        const group: inputs.Group = @enumFromInt(panel.group_tab);

        const columns = [_]table.Column{
            .{ .title = "livre", .kind = .check, .width = 0.06, .help = "marcada: a busca escolhe; desmarcada: fica no valor do avião" },
            .{ .title = "variável", .kind = .label, .width = 0.30 },
            .{ .title = "limite inferior", .kind = .number, .width = 0.13 },
            .{ .title = "limite superior", .kind = .number, .width = 0.13 },
            .{ .title = "lista (o que a busca pode escolher)", .kind = .button, .width = 0.26 },
            .{ .title = "valor do avião", .kind = .label, .help = "o valor no projeto da sprint" },
        };
        var rows: [inputs.all.len][columns.len]table.Cell = undefined;
        var row_slices: [inputs.all.len][]const table.Cell = undefined;
        var row_inputs: [inputs.all.len]*const inputs.Input = undefined;
        var texts: [inputs.all.len][3][160]u8 = undefined;
        const project = panel.projectPointer();
        var count: usize = 0;
        for (&inputs.all) |*item| {
            if (item.group != group) continue;
            const found = opened.variable(item.key);
            const is_list = item.kind == .list;
            var value_buffer: [64]u8 = undefined;
            rows[count] = .{
                .{ .checked = if (found) |v| v.free else false, .enabled = !is_list },
                .{ .text = if (item.unit.len > 0) widgets.format(&texts[count][0], "{s} ({s})", .{ item.label, item.unit }) else widgets.format(&texts[count][0], "{s}", .{item.label}) },
                .{ .number = if (found) |v| v.lower else item.lower, .enabled = !is_list, .blank = is_list },
                .{ .number = if (found) |v| v.upper else item.upper, .enabled = !is_list, .blank = is_list },
                .{ .text = if (is_list) listText(&texts[count][1], found) else "", .enabled = is_list },
                if (project) |opened_project| .{ .text = widgets.format(&texts[count][2], "{s}", .{link.valueText(&value_buffer, opened_project, item)}) } else .{ .text = "—", .color = theme.colors.muted },
            };
            row_slices[count] = &rows[count];
            row_inputs[count] = item;
            count += 1;
        }
        const area: rl.Rectangle = .{ .x = body.x, .y = y + 80, .width = body.width, .height = body.y + body.height - (y + 80) };
        panel.menu_scroll.content_height = panel.variable_table.fullHeight(count) + 8;
        const top = panel.menu_scroll.begin(ui, area);
        const edit = panel.variable_table.draw(ui, area.x, top, area.width - 12, &columns, row_slices[0..count]);
        panel.menu_scroll.end(ui, area, top + panel.menu_scroll.content_height);
        if (panel.variable_table.drawOpen(ui, &columns)) |open_edit| panel.applyVariableEdit(opened, row_inputs[open_edit.row], open_edit);
        if (edit) |made| panel.applyVariableEdit(opened, row_inputs[made.row], made);
    }

    fn applyVariableEdit(panel: *Panel, opened: *Problem, item: *const inputs.Input, edit: table.Edit) void {
        if (edit.value == .pressed) return panel.openList(opened, item);
        const variable = opened.variable(item.key) orelse panel.addVariable(opened, item) orelse return;
        switch (edit.value) {
            .check => |checked| variable.free = checked,
            .number => |typed| switch (edit.column) {
                2 => variable.lower = typed,
                3 => variable.upper = typed,
                else => {},
            },
            else => {},
        }
    }

    /// uma entrada do catálogo que ainda não está no problema entra nele (presa, com a faixa de sempre)
    fn addVariable(panel: *Panel, opened: *Problem, item: *const inputs.Input) ?*problem_mod.Variable {
        const grown = panel.memory().alloc(problem_mod.Variable, opened.variables.len + 1) catch return null;
        @memcpy(grown[0..opened.variables.len], opened.variables);
        grown[opened.variables.len] = .{ .key = item.key, .kind = item.kind, .lower = item.lower, .upper = item.upper, .group = item.group.label(), .free = false };
        opened.variables = grown;
        return &grown[grown.len - 1];
    }

    // ---- Restrições

    fn fillConstraintForm(panel: *Panel, opened: *const Problem) void {
        const geometry = section_of(opened, "geometria");
        const stability = section_of(opened, "estabilidade");
        panel.menu_groups[0] = .{ .title = "Geometria (o avião cabe e gira na decolagem)" };
        panel.menu_groups[1] = .{ .title = "Estabilidade (modelo linear do núcleo)" };
        panel.menu_fields[0] = .{ .label = "conferir a geometria", .group = 0, .kind = .toggle, .checked = boolean(geometry, "ligada", false) };
        panel.menu_fields[1] = .{ .label = "rotação na decolagem", .unit = "°", .group = 0, .number = number(geometry, "rotação", 12), .minimum = 0, .maximum = 30 };
        panel.menu_fields[2] = .{ .label = "folga das peças ao chão, da envergadura", .unit = "%", .group = 0, .number = 100 * number(geometry, "folga", 0), .minimum = 0, .maximum = 50 };
        panel.menu_fields[3] = .{ .label = "folga da hélice ao chão, do diâmetro", .unit = "%", .group = 0, .number = 100 * number(geometry, "folga_hélice", 0.02), .minimum = 0, .maximum = 50 };
        panel.menu_fields[4] = .{ .label = "uma peça só", .group = 0, .kind = .toggle, .checked = boolean(geometry, "uma_peça", false) };
        panel.menu_fields[5] = .{ .label = "conferir a estabilidade", .group = 1, .kind = .toggle, .checked = boolean(stability, "ligada", false) };
        panel.menu_fields[6] = .{ .label = "até o nível", .group = 1, .number = number(stability, "nível", 2), .minimum = 1, .maximum = 3 };
        panel.menu_form = .{ .groups = panel.menu_groups[0..2], .fields = panel.menu_fields[0..7] };
    }

    fn applyConstraintForm(panel: *Panel, opened: *Problem) void {
        const fields = &panel.menu_fields;
        panel.put(opened, "geometria", "ligada", .{ .bool = fields[0].checked });
        panel.put(opened, "geometria", "rotação", .{ .float = fields[1].number });
        panel.put(opened, "geometria", "folga", .{ .float = fields[2].number / 100 });
        panel.put(opened, "geometria", "folga_hélice", .{ .float = fields[3].number / 100 });
        panel.put(opened, "geometria", "uma_peça", .{ .bool = fields[4].checked });
        panel.put(opened, "estabilidade", "ligada", .{ .bool = fields[5].checked });
        panel.put(opened, "estabilidade", "nível", .{ .integer = @intFromFloat(@round(fields[6].number)) });
    }

    fn drawConstraints(panel: *Panel, ui: *widgets.Ui, body: rl.Rectangle, opened: *Problem) void {
        const form_width = @min(380, body.width * 0.36);
        _ = panel.menu_form.draw(ui, .{ .x = body.x, .y = body.y, .width = form_width, .height = body.height });
        const columns = [_]table.Column{
            .{ .title = "ligada", .kind = .check, .width = 0.09 },
            .{ .title = "grandeza", .kind = .label, .width = 0.42 },
            .{ .title = "sinal", .kind = .choice, .width = 0.12 },
            .{ .title = "valor", .kind = .number, .width = 0.18 },
            .{ .title = "tolerância", .kind = .number, .help = "só no \"=\": a diferença relativa aceita" },
        };
        // todas as grandezas do registro aparecem; as que o problema não tem ficam desligadas e entram ao marcar
        const max_rows = 96;
        var rows: [max_rows][columns.len]table.Cell = undefined;
        var row_slices: [max_rows][]const table.Cell = undefined;
        var texts: [max_rows][120]u8 = undefined;
        var keys: [max_rows][]const u8 = undefined;
        var count: usize = 0;
        for (opened.constraints) |item| {
            if (count == max_rows) break;
            keys[count] = item.key;
            count += 1;
        }
        for (registry.quantities) |item| {
            if (count == max_rows) break;
            if (findConstraint(opened, item.key) == null) {
                keys[count] = item.key;
                count += 1;
            }
        }
        for (keys[0..count], 0..) |key, i| {
            // uma grandeza do catálogo (caminho do avião) mostra o nome do catálogo; as do registro, o delas
            var quantity = registry.quantity(key);
            if (catalog.find(key)) |entry| if (!registry_has(key)) {
                quantity = .{ .key = key, .label = widgets.format(&texts[i], "{s} · {s}", .{ entry.component.label(), entry.label }), .unit = entry.unit };
            };
            for (panel.userQuantities(opened)) |extra| if (std.mem.eql(u8, extra.name, key)) {
                quantity = .{ .key = key, .label = widgets.format(&texts[i], "{s} · {s}", .{ catalog.Component.user.label(), key }) };
            };
            const present = findConstraint(opened, key);
            const item: problem_mod.Constraint = if (present) |index| opened.constraints[index] else .{ .key = key, .active = false };
            rows[i] = .{
                .{ .checked = item.active },
                .{ .text = if (quantity.unit.len > 0) widgets.format(&texts[i], "{s} ({s})", .{ quantity.label, quantity.unit }) else widgets.format(&texts[i], "{s}", .{quantity.label}) },
                .{ .choices = "≤;≥;=", .choice = @intFromEnum(item.comparison) },
                .{ .number = item.value },
                .{ .number = item.tolerance, .enabled = item.comparison == .equal },
            };
            row_slices[i] = &rows[i];
        }
        // qualquer grandeza do avião vira restrição (o catálogo único)
        if (dialogs.button(ui, .{ .x = body.x + form_width + 12, .y = body.y + 4, .width = 240, .height = 30 }, "Restringir outra grandeza…")) panel.openQuantityPicker();
        if (dialogs.button(ui, .{ .x = body.x + form_width + 260, .y = body.y + 4, .width = 180, .height = 30 }, "Criar grandeza…")) panel.openQuantityCreator();
        const area: rl.Rectangle = .{ .x = body.x + form_width + 12, .y = body.y + 42, .width = body.width - form_width - 12, .height = body.height - 42 };
        panel.menu_scroll.content_height = panel.constraint_table.fullHeight(count) + 8;
        const top = panel.menu_scroll.begin(ui, area);
        const edit = panel.constraint_table.draw(ui, area.x, top, area.width - 12, &columns, row_slices[0..count]);
        panel.menu_scroll.end(ui, area, top + panel.menu_scroll.content_height);
        _ = panel.menu_form.drawOpen(ui);
        if (panel.constraint_table.drawOpen(ui, &columns)) |open_edit| panel.editConstraint(opened, keys[open_edit.row], open_edit);
        if (edit) |made| panel.editConstraint(opened, keys[made.row], made);
    }

    /// abre a lista das grandezas do avião (montado uma vez, na primeira vez que abre)
    pub fn openQuantityPicker(panel: *Panel) void {
        const opened = &(panel.problem orelse return);
        panel.quantity_picker.show("Restringir uma grandeza do avião", panel.samplePlane(), panel.userQuantities(opened), true);
    }

    /// abre a janela que cria uma grandeza (um nome e a conta)
    pub fn openQuantityCreator(panel: *Panel) void {
        const opened = &(panel.problem orelse return);
        panel.quantity_picker.showCreate(panel.samplePlane(), panel.userQuantities(opened));
    }

    /// o avião de partida montado uma vez (a lista das grandezas e o valor inicial de uma restrição nova)
    fn samplePlane(panel: *Panel) ?*const aircraft_values.Root {
        if (panel.picker_plane == null) if (panel.project_data) |project| {
            panel.picker_plane = evaluate.assemble(&panel.library.catalog, std.heap.page_allocator, ui_kit.system.io(), project.root, &.{}) catch null;
        };
        return if (panel.picker_plane) |designed| designed.plane else null;
    }

    /// as grandezas criadas pelo usuário no problema (`params.grandezas`)
    pub fn userQuantities(panel: *Panel, opened: *const Problem) []const scoring.Extra {
        const additions = run_mod.additionsOf(panel.memory(), opened, false) catch return &.{};
        return additions.quantities;
    }

    /// guarda a grandeza criada em `params.grandezas` (o mesmo nome troca a conta) e a põe nas Restrições, desligada
    fn addUserQuantity(panel: *Panel, opened: *Problem, name_in: []const u8, text_in: []const u8) void {
        const arena = panel.memory();
        // o nome vira um nome que a conta aceita: letras, números e _
        const name = arena.dupe(u8, name_in) catch return;
        for (name) |*char| if (!(std.ascii.isAlphanumeric(char.*) or char.* == '_' or char.* >= 0x80)) {
            char.* = '_';
        };
        const formula = arena.dupe(u8, text_in) catch return;
        if (opened.params != .object) opened.params = .{ .object = .empty };
        const entry = opened.params.object.getOrPut(arena, "grandezas") catch return;
        if (!entry.found_existing or entry.value_ptr.* != .array) entry.value_ptr.* = .{ .array = .init(arena) };
        var item: std.json.ObjectMap = .empty;
        item.put(arena, "nome", .{ .string = name }) catch return;
        item.put(arena, "conta", .{ .string = formula }) catch return;
        for (entry.value_ptr.array.items) |*existing| if (existing.* == .object) if (existing.object.get("nome")) |known| if (known == .string and std.mem.eql(u8, known.string, name)) {
            existing.* = .{ .object = item };
            return;
        };
        entry.value_ptr.array.append(.{ .object = item }) catch return;
        if (findConstraint(opened, name) == null) panel.editConstraint(opened, name, .{ .row = 0, .column = 0, .value = .{ .check = false } });
        panel.say("grandeza {s} criada: aparece na lista das Restrições e no bloco Grandeza do avião da pontuação", .{name});
    }

    /// uma restrição nova sobre a grandeza `key` do catálogo, ligada, com o valor do avião de partida como limite
    fn addPathConstraint(panel: *Panel, opened: *Problem, chosen: []const u8) void {
        const key = panel.memory().dupe(u8, chosen) catch return; // a lista solta a memória dela ao abrir de novo
        panel.editConstraint(opened, key, .{ .row = 0, .column = 0, .value = .{ .check = true } });
        const plane = panel.samplePlane();
        const index = findConstraint(opened, key) orelse return;
        if (plane) |found| if (aircraft_values.lookup(found, key)) |value| if (std.math.isFinite(value)) {
            opened.constraints[index].value = value;
        };
    }

    /// muda a restrição desta grandeza; uma que o problema ainda não tem entra na lista (marcada)
    fn editConstraint(panel: *Panel, opened: *Problem, key: []const u8, edit: table.Edit) void {
        const index = findConstraint(opened, key) orelse blk: {
            const grown = panel.memory().alloc(problem_mod.Constraint, opened.constraints.len + 1) catch return;
            @memcpy(grown[0..opened.constraints.len], opened.constraints);
            grown[opened.constraints.len] = .{ .key = key };
            opened.constraints = grown;
            break :blk grown.len - 1;
        };
        applyConstraintEdit(&opened.constraints[index], edit);
    }

    // ---- Pontuação e Configuração (formulários)

    /// verdadeiro se a grandeza é uma das restrições do registro (as que as etapas do projeto conferem)
    fn registry_has(key: []const u8) bool {
        for (registry.quantities) |item| if (std.mem.eql(u8, item.key, key)) return true;
        return false;
    }

    fn fillScore(panel: *Panel, opened: *const Problem) void {
        panel.menu_groups[0] = .{ .title = "Pontuação" };
        const other = scoring_choices.len - 1;
        var chosen: usize = other;
        for (scoring_choices[0..other], 0..) |choice, i| if (std.ascii.eqlIgnoreCase(choice.key, opened.scoring)) {
            chosen = i;
        };
        panel.menu_fields[0] = .{ .label = "nota pela qual a busca escolhe", .group = 0, .kind = .choice, .choices = comptime choiceList(&scoring_choices), .choice = @intCast(chosen) };
        panel.menu_fields[1] = .{ .label = "outro arquivo (só com a última opção)", .group = 0, .kind = .text, .help = "o nome do arquivo .toml de pontuação, na pasta pontuacao/" };
        panel.menu_fields[1].setText(if (chosen == other) opened.scoring else "");
        panel.menu_form = .{ .groups = panel.menu_groups[0..1], .fields = panel.menu_fields[0..2] };
    }

    fn applyScore(panel: *Panel, opened: *Problem) void {
        const chosen: usize = @intCast(panel.menu_fields[0].choice);
        const key = if (chosen + 1 < scoring_choices.len) scoring_choices[chosen].key else panel.menu_fields[1].textValue();
        if (key.len == 0) return; // "outro arquivo" sem nome: fica o de antes
        opened.scoring = panel.memory().dupe(u8, key) catch opened.scoring;
    }

    // ---- params do arquivo

    /// params[`top`] = value
    fn putTop(panel: *Panel, opened: *Problem, top: []const u8, value: Value) void {
        if (opened.params != .object) opened.params = .{ .object = .empty };
        opened.params.object.put(panel.memory(), top, value) catch {};
    }

    /// params[`top`][`key`] = value (cria o grupo se faltar)
    fn put(panel: *Panel, opened: *Problem, top: []const u8, key: []const u8, value: Value) void {
        if (opened.params != .object) opened.params = .{ .object = .empty };
        const entry = opened.params.object.getOrPut(panel.memory(), top) catch return;
        if (!entry.found_existing or entry.value_ptr.* != .object) entry.value_ptr.* = .{ .object = .empty };
        entry.value_ptr.object.put(panel.memory(), key, value) catch {};
    }
};

// ---------------------------------------------------------------------- ajudas

/// o título de uma seção da coluna, com a linha embaixo; devolve onde o conteúdo começa
fn section(ui: *widgets.Ui, title: [:0]const u8, x: f32, y: f32, width: f32) f32 {
    theme.text(ui.fonts.bold, title, x, y, 14, theme.colors.accent);
    rl.drawRectangleRec(.{ .x = x, .y = y + 20, .width = width, .height = 1 }, theme.colors.line);
    return y + 28;
}

/// a posição da restrição desta grandeza no problema
fn findConstraint(opened: *const Problem, key: []const u8) ?usize {
    for (opened.constraints, 0..) |item, i| if (std.mem.eql(u8, item.key, key)) return i;
    return null;
}

fn applyConstraintEdit(constraint: *problem_mod.Constraint, edit: table.Edit) void {
    switch (edit.value) {
        .check => |checked| constraint.active = checked,
        .choice => |choice| constraint.comparison = @enumFromInt(@as(u2, @intCast(std.math.clamp(choice, 0, 2)))),
        .number => |value| switch (edit.column) {
            3 => constraint.value = value,
            4 => constraint.tolerance = value,
            else => {},
        },
        else => {},
    }
}
/// o texto da coluna "lista": as opções marcadas, ou "todos"
fn listText(buffer: []u8, found: ?*problem_mod.Variable) [:0]const u8 {
    const variable = found orelse return widgets.format(buffer, "escolher… (nenhum: o do avião)", .{});
    if (variable.options.len == 0) return widgets.format(buffer, "escolher… (nenhum: o do avião)", .{});
    var out: std.Io.Writer = .fixed(buffer[0 .. buffer.len - 1]);
    out.print("escolher… ({d}: ", .{variable.options.len}) catch {};
    for (variable.options, 0..) |option, i| out.print("{s}{s}", .{ if (i > 0) ", " else "", option }) catch break;
    out.writeAll(")") catch {};
    const length = out.buffered().len;
    buffer[length] = 0;
    return buffer[0..length :0];
}
