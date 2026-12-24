//! A tela do aerosim: o cabeçalho, as abas das áreas e as subabas de cada uma, na mesma arrumação da antiga GUI PyQt.
//! As abas vêm de `manager.layout` (`aerosim/manager/manager.zig`): cada subaba é uma
//! `Page` (`page.zig`), uma análise do Simulation Manager ou uma etapa da sprint. A Montagem é daqui mesmo: o avião aberto em 3D (`assembly.zig`), com o CG.
const std = @import("std");
const rl = @import("raylib");
const ui_kit = @import("ui");
const checks_kit = ui_kit.checks;
const organizer_findings = @import("organizer").arrange;
const theme = ui_kit.theme;
const widgets = ui_kit.widgets;
const view3d = ui_kit.view3d;
const templates = @import("aircraft_model").templates;
const jobs = ui_kit.jobs;
const page_mod = @import("page.zig");
const python_bridge = @import("python_bridge.zig");
const data_sources = @import("document");
const assembly_mod = @import("assembly.zig");
const box_plan = @import("box_plan.zig");
const config_tab = @import("tabs/config_tab.zig");
const aircraft_model = @import("aircraft_model");
/// o andamento de "entregar_tudo"
const DeliverAll = struct {
    step: usize = 0, // a análise da vez em `delivery.requirements`
    asked: bool = false, // a rodada dela já foi pedida
    save_to: [std.fs.max_path_bytes]u8 = undefined,
    save_len: usize = 0,
};
/// o popup "Projeto da equipe?" depois de salvar um `.aero` (abaixo dos números da sala)
const team_question_tag: u32 = 900;
const manager = @import("analysis");
const load_store = manager.load_store;
const design = @import("design");
const sheet_window = ui_kit.sheet_window;
const zon_json = @import("aerosim").zon_json;
const core_room = @import("aerosim").room;
const room_panel = @import("room_panel.zig");
const room_share = @import("room_share.zig");
const places = @import("platform").places;

const Page = page_mod.Page;
const Json = std.json.Value;

/// uma área: o título na barra de cima e as subabas (uma `Page` cada; `null` é a Montagem)
const Area = struct {
    title: [:0]const u8,
    single: bool, // uma página só, sem a barra de subabas
    labels: []const [:0]const u8,
    pages: []?*Page,
    active: usize = 0,
};

const waiting_labels = [_][:0]const u8{"Montagem"};

pub const Screen = struct {
    area: usize = 0,
    scroll: f32 = 0, // rolagem inicial (prints), passada à página aberta
    io: ?std.Io = null, // a `Io` do processo (o programa a passa em `ui/app.zig`): a ponte abre o Python com ela
    bridge: python_bridge.Bridge = .{},
    /// o projeto aberto das etapas (o Dimensionamento): um só desta janela, passado às páginas
    design_session: design.stages.Session = .{},
    /// o que as análises guardam entre uma rodada e outra (as tabelas da Missão, dos tanques, das cargas...): fica
    /// com esta janela, e cada análise acerta o dela quando o avião muda
    workspace: manager.Workspace = .init(std.heap.page_allocator),
    layout_memory: std.heap.ArenaAllocator = std.heap.ArenaAllocator.init(std.heap.page_allocator), // as áreas e os títulos
    areas: []Area = &.{},
    area_labels: []const [:0]const u8 = &waiting_labels,
    shown: ?*Page = null, // a página do último quadro (trocar de página pede ela de novo)
    requirements: Page = .{ .kind = .stage, .name = "requisitos", .title = "Condições e restrições", .grids_beside = true },
    requirements_open: bool = false,
    sheet_window: sheet_window.SheetWindow = .{}, // a janela "Planilha…" da área aberta
    /// a prévia de "Exportar → Dados em Excel" e do "Exportar…" das áreas (desta janela)
    sheet_preview: sheet_window.SheetWindow = sheet_window.previewWindow(),
    // o jeito celular (janela estreita, `ui/phone.zig`): as fichas das subabas e a lista do "Mais" da barra de baixo
    area_chips: ui_kit.phone.Chips = .{},
    more_open: bool = false,
    pending_tab: ?usize = null, // aba=N da linha de comando, até as abas chegarem
    pending_run: bool = false, // acao=rodar, idem
    // "entregar_tudo": roda cada análise que entrega, na ordem das dependências, e entrega o resultado dela
    deliver_all: ?DeliverAll = null,
    pending_stage: [512]u8 = undefined, // acao=etapa:<botão>: aperta o botão da etapa quando ela abrir
    pending_stage_len: usize = 0,
    pending_file: [1024]u8 = undefined, // um perfil arrastado antes de as abas chegarem
    pending_file_len: usize = 0,
    cellmap_workbook: [1024]u8 = undefined, // a planilha por endereço de célula que espera o arquivo de mapa
    cellmap_workbook_len: usize = 0,
    files: ui_kit.dialogs.FilePicker = .{}, // abrir e salvar o avião (cabeçalho)
    assembly_view: view3d.View = .{}, // a vista 3D da Montagem
    assembly: ?assembly_mod.Assembly = null, // o avião aberto
    fleet: [max_fleet]?assembly_mod.Assembly = [_]?assembly_mod.Assembly{null} ** max_fleet, // os outros aviões
    // abertos (as variantes); o lugar `fleet_current` fica vazio, porque esse está em `assembly`
    fleet_count: usize = 0,
    fleet_current: usize = 0,
    assembly_note: [240:0]u8 = [_:0]u8{0} ** 240,
    assembly_panel: ?AssemblyPanel = null, // o resumo ao lado do 3D (`config_tab.panel`), refeito ao abrir
    assembly_scroll: ui_kit.scroll.ScrollArea = .{},
    // a Montagem no celular: a folha embaixo do 3D e as fichas dela (Peças, Peça escolhida, Resumo)
    assembly_sheet: ui_kit.phone.Sheet = .{},
    assembly_tabs: ui_kit.phone.Chips = .{},
    assembly_tab: usize = 0,
    assembly_drag: ?PieceDrag = null, // a peça sendo arrastada no 3D
    drag_lock: DragLock = .screen, // por onde a peça arrastada anda: no plano da tela ou só num eixo
    painting: bool = false, // a edição que está entrando só muda a cor de uma peça
    box_cut: BoxCut = .plan, // como a caixa aparece: as duas vistas planas, ou o 3D, inteiro ou cortado
    box_cut_at: f64 = 0.5, // onde fica o plano do corte, de 0 a 1 da caixa
    box_label_text: [3][32]u8 = undefined, // as medidas da caixa escritas na vista
    box_findings: checks_kit.ChecksPanel = .{}, // o diagnóstico da caixa (a linha escolhida)
    restore_open: bool = false, // o menu do "Restaurar" aberto: como foi aberto ou um modelo padrão
    assembly_angle: ViewAngle = .free, // a vista da Montagem: 3D livre ou lateral, superior e frontal em escala
    assembly_editor: ?AssemblyEditor = null, // a lista de componentes e o editor da peça escolhida
    pending_assembly: [256]u8 = undefined, // acao=montagem:...: botões ("+ EH"), "peca=N", "editar=campo=valor", "trazer=arquivo#N" ou "vista=Lateral", até o avião abrir
    pending_assembly_len: usize = 0,
    pending_undo: usize = 0, // acao=desfazer: Ctrl+Z pelos prints, quando a tela estiver pronta
    undoing: bool = false, // o Ctrl+Z está refazendo o avião (essa mudança não vai para o histórico)
    importing_file: bool = false, // a janela de arquivos aberta é a de trazer uma peça de outro avião
    pending_export: bool = false, // "Exportar…" pedido: a prévia abre quando o avião estiver aberto
    loader: ui_kit.jobs.Job = .{}, // lê o .json fora do laço da tela
    loading: Loading = .{},
    message: [240:0]u8 = [_:0]u8{0} ** 240,
    // abrir pelo usuário (Abrir…, arrastar, outro projeto): o avião que chega fecha os outros abertos e apaga os
    // resultados de antes; a remontagem do projeto pelas etapas não
    fresh_open: bool = false,
    // o que está aberto, na linha de cima: o avião (e a variante) e o projeto
    in_use: [256:0]u8 = [_:0]u8{0} ** 256, // o projeto, ao lado do nome
    in_use_name: [160:0]u8 = [_:0]u8{0} ** 160, // o nome do avião (e da variante), em destaque
    // a primeira edição de um avião montado vira uma variante: a janela pede o nome dela
    variant_prompt: ui_kit.dialogs.TextPrompt = .{},
    team_work: TeamWork = .{},
    commit_later: bool = false, // "Salvar" só na pasta: o commit sai no trabalho que vem em seguida
    variant_base: usize = 0, // o avião de onde a variante saiu (Cancelar volta para ele)
    branch_list: ui_kit.menus.ItemList = .{}, // as variantes (branches) do projeto da equipe
    variant_list: ui_kit.menus.ItemList = .{}, // a lista "Variantes" da Montagem
    keep_base: bool = false, // edições que não fazem variante (Salvar grava o refino no arquivo)
    // a sala (rede local): a janela, e as travas para a mudança que veio da sala não voltar para a lista "a transmitir"
    room_window: room_panel.Panel = .{},
    applying_remote: bool = false, // a edição que está sendo aplicada veio da sala
    room_quiet: bool = false, // a edição é só o nome de uma variante nova: o `create` dela sai inteiro depois
    // a tela de início: "Continuar <projeto>", Abrir…, Projetos da equipe, Novo projeto; e a pasta do projeto novo
    start_window: ui_kit.start_window.Window = .{},
    // "Novo": o nome do projeto da equipe novo; "Importar .aero…": a janela de arquivos é para trazer um .aero ao projeto
    project_prompt: ui_kit.dialogs.TextPrompt = .{},
    // "Salvar" num projeto da equipe: o que mudou (a mensagem do commit, que fica no histórico)
    save_prompt: ui_kit.dialogs.TextPrompt = .{},
    save_message: [512]u8 = undefined,
    save_message_len: usize = 0,
    waiting_save: bool = false, // no navegador: o "Salvar" foi para o GitHub e a resposta ainda não chegou
    importing_into_project: bool = false,
    // no navegador: o trabalho guardado na página (IndexedDB) que o "Continuar" abre, e o último guardado
    continue_file: [256]u8 = undefined,
    continue_file_len: usize = 0,
    // o .aero salvo que a pergunta "virar projeto da equipe?" está esperando
    team_question: [std.fs.max_path_bytes]u8 = undefined,
    team_question_len: usize = 0,
    kept_hash: u64 = 0,
    kept_at: f64 = 0,

    /// abre a subaba de número `index`, contando todas em ordem (a Montagem é a última), para os prints
    pub fn selectTab(screen: *Screen, index: usize) void {
        screen.pending_tab = index;
    }

    /// a tela ainda vai mudar sozinha (aba ou "rodar" pendente, uma conta andando): o print espera
    pub fn busy(screen: *const Screen) bool {
        if (screen.pending_export or screen.team_work.job.active) return true;
        if (screen.deliver_all != null) return true;
        if (screen.pending_tab != null or screen.pending_run or screen.pending_stage_len > 0 or screen.pending_assembly_len > 0 or screen.pending_undo > 0) return true;
        const page = screen.shown orelse return false;
        return page.settling();
    }

    /// prepara a tela (chamar com a janela aberta). Abre vazia: nenhum avião e um projeto novo, sem nada guardado;
    /// "Abrir" traz um avião ou um projeto da sprint
    pub fn start(screen: *Screen) void {
        screen.requirements.bridge = &screen.bridge;
        screen.requirements.workspace = &screen.workspace;
        screen.requirements.session = &screen.design_session;
        screen.sheet_window.importer.program_library = &screen.design_session.library;
        design.stages.connect(&screen.design_session, &screen.workspace, io());
        screen.noteInUse(); // "nada aberto" até a pessoa escolher
        // com janela de verdade (não no print nem no navegador): a tela de início, sempre, com nada aberto. Com um
        // projeto da última vez, o "Continuar" dele
        if (!ui_kit.system.in_browser and ui_kit.system.process_io != null) {
            var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            defer arena.deinit();
            if (design.stages.lastProjectPath(arena.allocator(), io())) |path| return screen.offerContinue(path);
            return screen.start_window.show("", ""); // nada para continuar: "Novo projeto", "Abrir…" ou os Projetos
        }
        // no navegador: o trabalho que a página guardou da última vez (posto em /trabalho antes do programa começar);
        // sem nada guardado, a tela de início sem o "Continuar". Nunca abre um avião sozinho
        if (ui_kit.system.in_browser) {
            if (!screen.browserWork()) screen.start_window.show("", "");
        }
    }

    /// a pasta, na memória da página, onde fica o trabalho guardado no navegador
    const work_folder = "/trabalho";

    /// o `.aero` que a página guardou (IndexedDB) e pôs em /trabalho: oferece "Continuar" com ele
    fn browserWork(screen: *Screen) bool {
        var dir = std.Io.Dir.cwd().openDir(io(), work_folder, .{ .iterate = true }) catch return false;
        defer dir.close(io());
        var walker = dir.iterate();
        while (walker.next(io()) catch null) |item| {
            if (item.kind != .file or !std.mem.endsWith(u8, item.name, ".aero")) continue;
            const path = std.fmt.bufPrint(&screen.continue_file, "{s}/{s}", .{ work_folder, item.name }) catch return false;
            screen.continue_file_len = path.len;
            var when: [40]u8 = undefined;
            const date = dir.readFile(io(), "quando.txt", &when) catch "";
            screen.start_window.show(std.fs.path.stem(item.name), date);
            return true;
        }
        return false;
    }

    /// no navegador, de tempos em tempos: o avião aberto (ou o projeto das etapas) vai para a memória da página
    /// (IndexedDB) para o "Continuar" da próxima vez; só quando mudou
    fn keepInBrowser(screen: *Screen) void {
        const now = rl.getTime();
        if (now - screen.kept_at < 20) return;
        if (screen.teamRoot() != null) return; // o projeto da equipe fica no GitHub; o trabalho guardado é o de fora dele
        screen.kept_at = now;
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const memory = arena.allocator();
        const project = design.stages.projectPart(&screen.design_session, memory);
        var hasher = std.hash.Wyhash.init(0);
        if (project) |part| hasher.update(part.data);
        const stem_source = design.stages.projectFileStem(&screen.design_session);
        var bytes: []const u8 = "";
        var stem: []const u8 = stem_source orelse "projeto";
        if (screen.assembly) |*opened| {
            const source = screen.baseSource() orelse opened.source;
            const variants = screen.extraParts(memory) catch &.{};
            hasher.update(source);
            for (variants) |part| hasher.update(part.data);
            if (stem_source == null) stem = std.fs.path.stem(std.fs.path.basename(opened.path));
            const hash = hasher.final();
            if (hash == screen.kept_hash) return;
            screen.kept_hash = hash;
            bytes = aeroBytes(memory, "x.aero", opened.path, source, project, variants) catch return;
        } else {
            if (project == null) return;
            const hash = hasher.final();
            if (hash == screen.kept_hash) return;
            screen.kept_hash = hash;
            bytes = (design.stages.projectDocument(&screen.design_session, memory) catch null) orelse return;
        }
        std.Io.Dir.cwd().createDirPath(io(), "/guardado") catch {};
        var path_buffer: [256]u8 = undefined;
        const path = std.fmt.bufPrint(&path_buffer, "/guardado/{s}.aero", .{if (stem.len > 0) stem else "projeto"}) catch return;
        std.Io.Dir.cwd().writeFile(io(), .{ .sub_path = path, .data = bytes }) catch return;
        ui_kit.system.keepWork(path);
    }

    /// no navegador: mostra a resposta do GitHub ao último "Salvar" (a variante onde ficou, ou por que não foi)
    fn followSave(screen: *Screen) void {
        if (!screen.waiting_save) return;
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const answer = aircraft_model.web_github.takeMessage(arena.allocator(), io()) orelse return;
        screen.waiting_save = false;
        _ = std.fmt.bufPrintZ(&screen.assembly_note, "{s}", .{answer}) catch {};
        ui_kit.toast.show(answer);
        screen.noteInUse(); // pode ter ido para uma variante nova
    }

    /// "Continuar": abre o último projeto (ou `.aero`) e o avião dele, se ele já tiver um
    fn continueLast(screen: *Screen) void {
        if (!design.stages.continueLastProject(&screen.design_session, io())) return ui_kit.toast.show("o último projeto não existe mais");
        screen.markStagesStale();
        screen.fresh_open = true;
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        if (design.stages.projectAircraft(&screen.design_session, io(), arena.allocator())) |path| screen.openAircraft(path);
        screen.noteInUse();
    }

    /// a janela "Continuar <projeto> (data)": o nome é o da pasta (ou do .aero) e a data a da última mudança
    fn offerContinue(screen: *Screen, path: []const u8) void {
        const name = if (std.mem.endsWith(u8, path, ".aero")) std.fs.path.stem(path) else std.fs.path.basename(path);
        var date_buffer: [40]u8 = undefined;
        var date: []const u8 = "";
        if (std.Io.Dir.cwd().statFile(io(), path, .{})) |stat| {
            const seconds: u64 = @intCast(@max(@divFloor(stat.mtime.nanoseconds, std.time.ns_per_s), 0));
            const epoch: std.time.epoch.EpochSeconds = .{ .secs = seconds };
            const year_day = epoch.getEpochDay().calculateYearDay();
            const month_day = year_day.calculateMonthDay();
            date = std.fmt.bufPrint(&date_buffer, "{d:0>2}/{d:0>2}/{d}", .{ month_day.day_index + 1, month_day.month.numeric(), year_day.year }) catch "";
        } else |_| {}
        screen.start_window.show(name, date);
    }

    /// "Novo projeto": pede o nome; o projeto da equipe nasce com ele (pasta, git e o avião), e abre
    fn askProjectName(screen: *Screen) void {
        screen.project_prompt.show("Novo projeto", "nome do projeto", "");
    }

    /// a pasta dos projetos da equipe, o git e quem está no PC (o dono dos projetos que se criam aqui)
    const TeamPlace = struct { base: []const u8, git: []const u8, owner: []const u8 };

    fn teamPlace(memory: std.mem.Allocator) TeamPlace {
        const project_folder = aircraft_model.project_folder;
        const home = if (std.c.getenv("HOME") orelse std.c.getenv("USERPROFILE")) |value| std.mem.span(value) else null;
        const chosen = if (std.c.getenv(project_folder.folder_env)) |value| std.mem.span(value) else null;
        const exe_dir = std.process.executableDirPathAlloc(io(), memory) catch ".";
        return .{
            .base = project_folder.defaultBase(memory, io(), home, chosen) catch "projetos",
            .git = aircraft_model.versioning.findGit(memory, io(), exe_dir) catch "git",
            .owner = if (std.c.getenv("USER") orelse std.c.getenv("USERNAME")) |value| std.mem.span(value) else "dono",
        };
    }

    /// cria o projeto da equipe `name` (com o avião de começo e o primeiro commit) na pasta dos projetos e abre ele
    fn createTeamProject(screen: *Screen, name: []const u8) void {
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const memory = arena.allocator();
        const place = teamPlace(memory);
        var text: [300]u8 = undefined;
        const bytes = aircraft_model.project_folder.startingAero(memory, io(), name) catch |err|
            return ui_kit.toast.show(std.fmt.bufPrint(&text, "não criou o avião: {s}", .{@errorName(err)}) catch "não criou o avião");
        if (ui_kit.system.in_browser) return screen.createInPage(memory, name, bytes);
        std.Io.Dir.cwd().createDirPath(io(), place.base) catch {};
        const root = aircraft_model.versioning.createProject(memory, screen.io orelse io(), place.git, place.base, name, place.owner, bytes) catch |err| switch (err) {
            error.PathAlreadyExists => return ui_kit.toast.show(std.fmt.bufPrint(&text, "já existe um projeto chamado {s}", .{name}) catch "já existe"),
            else => return ui_kit.toast.show(std.fmt.bufPrint(&text, "não criou o projeto: {s}", .{@errorName(err)}) catch "não criou o projeto"),
        };
        _ = screen.openTeamProject(root);
        screen.showAssembly();
    }

    /// "Novo projeto" no navegador, que não tem git nem pasta: o avião de começo vai para a memória da página e abre;
    /// o "Continuar" da próxima vez guarda ele, e "Salvar" grava no computador
    fn createInPage(screen: *Screen, memory: std.mem.Allocator, name: []const u8, bytes: []const u8) void {
        var slug_buffer: [100]u8 = undefined;
        const slug = aircraft_model.versioning.slugOf(&slug_buffer, name);
        const path = std.fmt.allocPrint(memory, "{s}/{s}.aero", .{ work_folder, if (slug.len > 0) slug else "projeto" }) catch return;
        std.Io.Dir.cwd().createDirPath(io(), work_folder) catch {};
        std.Io.Dir.cwd().writeFile(io(), .{ .sub_path = path, .data = bytes }) catch |err| {
            var text: [160]u8 = undefined;
            return ui_kit.toast.show(std.fmt.bufPrint(&text, "não criou o projeto: {s}", .{@errorName(err)}) catch "não criou o projeto");
        };
        screen.openFile(path);
        screen.showAssembly();
    }

    /// a pasta do projeto da equipe aberto (o `.aero` de trabalho dele), se há um
    fn teamRoot(screen: *const Screen) ?[]const u8 {
        const opened = screen.assembly orelse return null;
        return aircraft_model.project_folder.rootOfWorking(opened.path);
    }

    /// "Salvar" num projeto da equipe: grava o `.aero` de trabalho, leva para a pasta e faz o commit com `message`
    fn saveInProject(screen: *Screen, message: []const u8) void {
        const opened = screen.assembly orelse return;
        const trimmed = std.mem.trim(u8, message, " ");
        screen.save_message_len = @min(trimmed.len, screen.save_message.len);
        @memcpy(screen.save_message[0..screen.save_message_len], trimmed[0..screen.save_message_len]);
        var working: [std.fs.max_path_bytes]u8 = undefined;
        @memcpy(working[0..opened.path.len], opened.path);
        screen.save(working[0..opened.path.len]);
    }

    /// o projeto da equipe aberto está numa variante (uma branch que não é a principal)?
    fn onTeamVariant(screen: *const Screen) bool {
        const root = screen.teamRoot() orelse return false;
        var memory: [1024]u8 = undefined;
        var fixed = std.heap.FixedBufferAllocator.init(&memory);
        const branch = aircraft_model.project_folder.currentBranch(fixed.allocator(), io(), root) orelse return false;
        return !std.mem.eql(u8, branch, aircraft_model.versioning.principal);
    }

    /// o que o git faz por trás enquanto a tela segue: o commit do "Salvar", a variante nova e a troca de variante
    const TeamWork = struct {
        job: ui_kit.jobs.Job = .{},
        arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator),
        kind: enum { save, branch, switch_to, list } = .list,
        io: std.Io = undefined,
        git: []const u8 = "",
        root: []const u8 = "",
        /// a mensagem do commit, ou o nome da variante
        text: []const u8 = "",
        /// o `.aero` de trabalho com o avião da variante nova
        working: []const u8 = "",
        aero: []const u8 = "",
        note: []const u8 = "",
        failed: bool = false,
        /// as variantes do projeto e a que está aberta
        branches: []const aircraft_model.versioning.Variant = &.{},
        /// outro "Salvar" chegou no meio: faz o commit dele em seguida
        again: bool = false,

        fn run(work: *TeamWork) void {
            const memory = work.arena.allocator();
            work.note = work.step(memory) catch |err| blk: {
                work.failed = true;
                break :blk @errorName(err);
            };
            var git: aircraft_model.versioning.GitProcess = .{ .io = work.io, .memory = memory, .root = work.root, .program = work.git };
            work.branches = git.versioning().variants() catch &.{};
        }

        fn step(work: *TeamWork, memory: std.mem.Allocator) ![]const u8 {
            const versioning = aircraft_model.versioning;
            const project_folder = aircraft_model.project_folder;
            const paths = [_][]const u8{project_folder.aerosim_folder};
            const name = std.fs.path.basename(work.root);
            switch (work.kind) {
                .list => return "",
                .save => {
                    const before = project_folder.currentBranch(memory, work.io, work.root) orelse "";
                    const committed = try versioning.commitChanges(memory, work.io, work.git, work.root, work.text, &paths);
                    const after = project_folder.currentBranch(memory, work.io, work.root) orelse before;
                    if (!std.mem.eql(u8, before, after)) return std.fmt.allocPrint(memory, "a principal pede aprovação: salvo na variante {s}", .{after});
                    return std.fmt.allocPrint(memory, "{s} · {s}", .{ if (committed) "salvo" else "nada mudou", name });
                },
                .branch => {
                    const branch = try versioning.branchFromHere(memory, work.io, work.git, work.root, work.text);
                    try std.Io.Dir.cwd().writeFile(work.io, .{ .sub_path = work.working, .data = work.aero });
                    try project_folder.saveWorking(memory, work.io, work.working);
                    _ = try versioning.commitChanges(memory, work.io, work.git, work.root, try std.fmt.allocPrint(memory, "Variante {s}", .{work.text}), &paths);
                    return std.fmt.allocPrint(memory, "variante {s} criada no projeto", .{branch});
                },
                .switch_to => {
                    _ = try versioning.commitChanges(memory, work.io, work.git, work.root, "Salvo antes de trocar de variante", &paths);
                    var git: versioning.GitProcess = .{ .io = work.io, .memory = memory, .root = work.root, .program = work.git };
                    try git.versioning().switchTo(work.text);
                    return std.fmt.allocPrint(memory, "variante {s}", .{work.text});
                },
            }
        }

        /// a tela espera (a pasta do projeto está mudando de variante)?
        fn blocks(work: *const TeamWork) bool {
            return work.job.active and (work.kind == .branch or work.kind == .switch_to);
        }
    };

    /// começa um trabalho do git no projeto aberto; falso se outro ainda roda
    fn startTeamWork(screen: *Screen, kind: @FieldType(TeamWork, "kind"), text: []const u8) bool {
        const work = &screen.team_work;
        const root = screen.teamRoot() orelse return false;
        if (work.job.active) return false;
        // as variantes da lista moram na mesma memória: somem até o trabalho acabar
        work.branches = &.{};
        _ = work.arena.reset(.free_all);
        const memory = work.arena.allocator();
        work.kind = kind;
        work.io = screen.io orelse io();
        work.git = teamPlace(memory).git;
        work.root = memory.dupe(u8, root) catch return false;
        work.text = memory.dupe(u8, text) catch return false;
        work.failed = false;
        return true;
    }

    /// recolhe o trabalho do git que acabou (a cada quadro)
    fn pollTeamWork(screen: *Screen) void {
        const work = &screen.team_work;
        if (!work.job.active) if (screen.teamRoot()) |root| if (!ui_kit.system.in_browser and !std.mem.eql(u8, root, work.root)) {
            if (screen.startTeamWork(.list, "")) _ = work.job.start(TeamWork.run, .{work});
        };
        if (!work.job.finished()) return;
        if (work.note.len > 0) {
            var text: [300]u8 = undefined;
            const shown = if (work.failed) std.fmt.bufPrint(&text, "o git não gravou: {s}", .{work.note}) catch "o git não gravou" else work.note;
            _ = std.fmt.bufPrintZ(&screen.assembly_note, "{s}", .{shown}) catch {};
            ui_kit.toast.show(shown);
        }
        const open = screen.teamRoot() orelse return;
        if (!std.mem.eql(u8, open, work.root)) return;
        if (work.kind == .branch or work.kind == .switch_to) {
            _ = screen.openTeamProject(work.root);
            screen.showAssembly();
        } else screen.noteInUse();
        if (work.again) {
            work.again = false;
            if (screen.startTeamWork(.save, "Salvo no aerosim")) _ = work.job.start(TeamWork.run, .{work});
        }
    }

    /// a variante que acabou de ganhar o nome vira a branch `variante/<name>` do projeto: a variante aberta fica como
    /// estava, e a tela passa para a nova
    fn startBranch(screen: *Screen, name: []const u8) void {
        const opened = &(screen.assembly orelse return);
        const work = &screen.team_work;
        if (!screen.startTeamWork(.branch, if (name.len > 0) name else "variante")) return ui_kit.toast.show("espere o salvamento anterior acabar");
        const memory = work.arena.allocator();
        opened.variant = false; // no arquivo da branch, é ela o avião montado
        const variants = screen.extraParts(memory) catch &.{};
        opened.variant = true;
        work.working = memory.dupe(u8, opened.path) catch return;
        work.aero = aeroBytes(memory, opened.path, opened.path, memory.dupe(u8, opened.source) catch return, design.stages.projectPart(&screen.design_session, memory), variants) catch |err| {
            var text: [160]u8 = undefined;
            return ui_kit.toast.show(std.fmt.bufPrint(&text, "a variante não foi criada: {s}", .{@errorName(err)}) catch "a variante não foi criada");
        };
        _ = work.job.start(TeamWork.run, .{work});
    }

    /// abre a variante `index` da lista do projeto (o que não foi salvo vai antes para a de agora)
    fn openBranch(screen: *Screen, index: usize) void {
        const work = &screen.team_work;
        if (work.job.active or index >= work.branches.len or work.branches[index].current) return;
        var name: [200]u8 = undefined;
        const wanted = std.fmt.bufPrint(&name, "{s}", .{work.branches[index].name}) catch return;
        if (screen.assembly) |*opened| if (opened.history.count > 0) {
            var working: [std.fs.max_path_bytes]u8 = undefined;
            @memcpy(working[0..opened.path.len], opened.path);
            screen.commit_later = true;
            screen.save(working[0..opened.path.len]);
            screen.commit_later = false;
        };
        if (screen.startTeamWork(.switch_to, wanted)) _ = work.job.start(TeamWork.run, .{work});
    }

    /// "Importar .aero…": o `.aero` em `path` entra no projeto aberto numa variante nova (uma branch dele), que abre
    fn importIntoProject(screen: *Screen, path: []const u8) void {
        var root_buffer: [std.fs.max_path_bytes]u8 = undefined;
        const root_now = screen.teamRoot() orelse return ui_kit.toast.show("abra um projeto antes de importar");
        if (screen.team_work.job.active) return ui_kit.toast.show("espere o salvamento anterior acabar");
        const root = root_buffer[0..root_now.len];
        @memcpy(root, root_now);
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const memory = arena.allocator();
        const place = teamPlace(memory);
        var text: [300]u8 = undefined;
        // o que estava aberto e não foi salvo vai para o projeto antes (a importação guarda e faz o commit dele)
        var working: [std.fs.max_path_bytes]u8 = undefined;
        if (screen.assembly) |opened| {
            @memcpy(working[0..opened.path.len], opened.path);
            screen.commit_later = true; // o commit do que estava aberto sai na importação
            screen.save(working[0..opened.path.len]);
            screen.commit_later = false;
        }
        const variant = aircraft_model.versioning.importAsVariant(memory, screen.io orelse io(), place.git, root, path) catch |err|
            return ui_kit.toast.show(std.fmt.bufPrint(&text, "não importou: {s}", .{@errorName(err)}) catch "não importou");
        _ = screen.openTeamProject(root);
        screen.showAssembly();
        ui_kit.toast.show(std.fmt.bufPrint(&text, "{s} importado na variante {s}", .{ std.fs.path.basename(path), variant }) catch "importado");
    }

    /// "Projetos da equipe": abre a tela inicial (ao lado do aerosim no pacote, ou a do repositório) já nos Projetos
    fn openTeamProjects(screen: *Screen) void {
        if (ui_kit.system.in_browser) return std.os.emscripten.emscripten_run_script("window.location.href = 'index.html#projetos'"); // os Projetos do site
        const gpa = std.heap.page_allocator;
        const exe_dir = std.process.executableDirPathAlloc(io(), gpa) catch ".";
        const root = places.dataRoot(gpa, io(), exe_dir);
        const path = places.findLauncher(gpa, io(), exe_dir, root) orelse return ui_kit.toast.show("não achei a tela inicial ao lado do aerosim");
        _ = std.process.spawn(screen.io orelse io(), .{ .argv = &.{ path, "acao=projetos" }, .cwd = if (root) |where| .{ .path = where } else .inherit }) catch |err| {
            var text: [160]u8 = undefined;
            return ui_kit.toast.show(std.fmt.bufPrint(&text, "não abriu os Projetos: {s}", .{@errorName(err)}) catch "não abriu os Projetos");
        };
        ui_kit.toast.show("abrindo os Projetos da equipe…");
    }

    /// o que a tela de início escolheu
    fn startChoice(screen: *Screen, choice: ui_kit.start_window.Choice) void {
        switch (choice) {
            .continue_last => if (screen.continue_file_len > 0) {
                screen.openFile(screen.continue_file[0..screen.continue_file_len]);
                screen.showAssembly();
            } else screen.continueLast(),
            .open => screen.command("abrir"),
            .team_projects => screen.openTeamProjects(),
            .new_project => screen.askProjectName(),
        }
    }

    /// um comando pelo nome (`acao=` da linha de comando, para os prints): "abrir", "salvar", "rodar" (roda a análise
    /// aberta assim que os campos chegam)
    pub fn command(screen: *Screen, name: []const u8) void {
        if (std.mem.eql(u8, name, "novo")) {
            screen.newProject();
        } else if (std.mem.eql(u8, name, "inicio")) { // a janela "Continuar" com o último projeto (prints)
            var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            defer arena.deinit();
            screen.offerContinue(design.stages.lastProjectPath(arena.allocator(), io()) orelse "projeto");
        } else if (std.mem.eql(u8, name, "projetos_equipe")) { // o botão "Projetos da equipe" da tela de início (prints)
            screen.openTeamProjects();
        } else if (std.mem.eql(u8, name, "abrir")) {
            var buffer: [256]u8 = undefined;
            var fixed = std.heap.FixedBufferAllocator.init(&buffer);
            const folder = if (screen.assembly) |*opened| std.fs.path.dirname(opened.path) orelse "." else exampleFolder(fixed.allocator());
            screen.files.show("Abrir avião (.aero, .json, .cfg ou .xlsx)", folder, &data_sources.aircraft_extensions);
        } else if (std.mem.eql(u8, name, "salvar")) {
            if (ui_kit.system.in_browser and screen.teamRoot() == null) return screen.saveToDevice();
            const opened = &(screen.assembly orelse {
                _ = std.fmt.bufPrintZ(&screen.assembly_note, "nenhum avião aberto para salvar", .{}) catch {};
                return;
            });
            // num projeto da equipe salva no projeto, com o que mudou no histórico (sem perguntar onde)
            if (aircraft_model.project_folder.rootOfWorking(opened.path) != null) return screen.save_prompt.show("Salvar no projeto", "o que mudou", "");
            // o avião aberto de um .cfg ou .xlsx antigo é salvo em .json, com o mesmo nome
            var name_buffer: [256]u8 = undefined;
            const base = std.fs.path.basename(opened.path);
            const aero_name = if (data_sources.Format.fromPath(base) == .aero) base else std.fmt.bufPrint(&name_buffer, "{s}.aero", .{std.fs.path.stem(base)}) catch base;
            var folder_memory: [3 * std.fs.max_path_bytes]u8 = undefined;
            var folder_fixed = std.heap.FixedBufferAllocator.init(&folder_memory);
            screen.files.showSave("Salvar avião (.aero)", saveFolder(folder_fixed.allocator(), opened.path), &.{".aero"}, aero_name);
        } else if (std.mem.eql(u8, name, "importar")) { // "Importar .aero…": o .aero entra no projeto numa variante
            if (screen.teamRoot() == null) return ui_kit.toast.show("abra um projeto antes de importar");
            screen.importing_into_project = true;
            screen.files.show("Importar .aero no projeto (numa variante nova)", ".", &.{".aero"});
        } else if (std.mem.startsWith(u8, name, "importar:")) { // o mesmo, já com o arquivo (prints)
            screen.importIntoProject(name["importar:".len..]);
        } else if (std.mem.startsWith(u8, name, "salvar:")) { // "Salvar" no projeto com a mensagem (prints)
            screen.saveInProject(name["salvar:".len..]);
        } else if (std.mem.startsWith(u8, name, "novo:")) { // "Novo" com o nome do projeto (prints)
            screen.closeEverything();
            screen.createTeamProject(name["novo:".len..]);
        } else if (std.mem.eql(u8, name, "rodar")) {
            screen.pending_run = true;
        } else if (std.mem.startsWith(u8, name, "etapa:") or std.mem.startsWith(u8, name, "campo:")) {
            screen.pending_stage_len = @min(name.len, screen.pending_stage.len);
            @memcpy(screen.pending_stage[0..screen.pending_stage_len], name[0..screen.pending_stage_len]);
        } else if (std.mem.startsWith(u8, name, "montagem:")) { // um botão da Montagem pelo nome, para os prints
            const length = @min(name.len - 9, screen.pending_assembly.len - screen.pending_assembly_len);
            @memcpy(screen.pending_assembly[screen.pending_assembly_len..][0..length], name[9..][0..length]);
            screen.pending_assembly_len += length;
            if (screen.pending_assembly_len < screen.pending_assembly.len) {
                screen.pending_assembly[screen.pending_assembly_len] = ';';
                screen.pending_assembly_len += 1;
            }
        } else if (std.mem.startsWith(u8, name, "planilha:")) { // a janela da planilha da área aberta (prints)
            screen.openSheetWindow();
            screen.sheet_window.openPath(name["planilha:".len..]);
        } else if (std.mem.startsWith(u8, name, "bloco:")) { // marca o bloco da planilha aberta (prints)
            design.sheets.setRange(&screen.sheet_window.importer, name["bloco:".len..]);
        } else if (std.mem.startsWith(u8, name, "variante:")) { // variante:<nome>|<caminho>*=<fator> ou =<valor> (prints e exemplos)
            screen.scriptedVariant(name["variante:".len..]);
        } else if (std.mem.startsWith(u8, name, "entregar_tudo")) { // entregar_tudo[:<arquivo .aero>]: roda e entrega cada área, e salva
            var all: DeliverAll = .{};
            const path = if (std.mem.startsWith(u8, name, "entregar_tudo:")) name["entregar_tudo:".len..] else "";
            all.save_len = @min(path.len, all.save_to.len);
            @memcpy(all.save_to[0..all.save_len], path[0..all.save_len]);
            screen.deliver_all = all;
        } else if (std.mem.startsWith(u8, name, "salvar_em:")) { // salva o avião aberto no caminho (prints)
            screen.save(name["salvar_em:".len..]);
        } else if (std.mem.eql(u8, name, "exportar")) { // "Exportar…": a prévia da planilha de desempenho, e dela se grava
            screen.pending_export = true;
        } else if (std.mem.startsWith(u8, name, "exportar_em:")) { // a prévia, gravada no caminho assim que montar (prints)
            screen.pending_export = true;
            screen.sheet_preview.saveWhenReady(name["exportar_em:".len..]);
        } else if (std.mem.eql(u8, name, "fechar_planilha")) {
            screen.sheet_window.open = false;
        } else if (std.mem.eql(u8, name, "usar_polinomio")) { // "Usar no motor do avião" (prints)
            screen.usePolynomial();
        } else if (std.mem.startsWith(u8, name, "tipo:")) { // a aba do tipo do bloco, pelo nome interno (prints)
            if (std.meta.stringToEnum(design.sheets.Kind, name["tipo:".len..])) |kind| design.sheets.setKind(&screen.sheet_window.importer, kind);
        } else if (std.mem.startsWith(u8, name, "dados_excel:")) { // "Exportar → Dados em Excel" do gráfico com esse título (prints)
            ui_kit.plot.requestExport(name["dados_excel:".len..], .xlsx);
        } else if (std.mem.startsWith(u8, name, "salvar_dados:")) { // grava a prévia dos dados no caminho (prints)
            screen.sheet_preview.saveWhenReady(name["salvar_dados:".len..]);
        } else if (std.mem.startsWith(u8, name, "desmarcar:")) { // tira o conjunto N (de 0) da prévia da exportação (prints)
            const index = std.fmt.parseInt(usize, name["desmarcar:".len..], 10) catch 0;
            if (index < sheet_window.max_choices) screen.sheet_preview.pending_unchecked[index] = true;
        } else if (std.mem.startsWith(u8, name, "aba_previa:")) { // a aba mostrada na prévia da exportação, de 0 (prints)
            screen.sheet_preview.export_data.sheet = std.fmt.parseInt(usize, name["aba_previa:".len..], 10) catch 0;
        } else if (std.mem.startsWith(u8, name, "rolar:")) { // a primeira linha e coluna à vista na planilha: rolar:linha.coluna (prints)
            var parts = std.mem.splitScalar(u8, name["rolar:".len..], '.');
            const row = std.fmt.parseInt(u32, parts.next() orelse "1", 10) catch 1;
            screen.sheet_window.pending_scroll = .{ .row = row, .column = std.fmt.parseInt(u32, parts.next() orelse "1", 10) catch 1 };
        } else if (std.mem.startsWith(u8, name, "folha:")) { // a aba da planilha, de 0 (prints)
            design.sheets.selectSheet(&screen.sheet_window.importer, std.fmt.parseInt(usize, name["folha:".len..], 10) catch 0);
        } else if (std.mem.eql(u8, name, "condicoes")) {
            screen.requirements_open = true;
        } else if (std.mem.startsWith(u8, name, "projeto:")) { // abre um projeto da sprint (prints)
            screen.openProject(name[8..]);
        } else if (std.mem.eql(u8, name, "desfazer")) {
            screen.pending_undo += 1;
        }
    }

    /// "Usar no motor do avião": o polinômio marcado na planilha vai para todos os motores do avião aberto
    fn usePolynomial(screen: *Screen) void {
        const window = &screen.sheet_window;
        const opened = &(screen.assembly orelse return window.say("abra um avião antes (ou rode Motores e montagem): o polinômio vai para os motores dele", .{}));
        const polynomial = design.sheets.markedPolynomial(&screen.sheet_window.importer) catch return window.say("o polinômio marcado não vale: marque os coeficientes e as células de T0 e da rotação", .{});
        const memory = opened.document_arena.allocator();
        const name = design.sheets.comboName(&screen.sheet_window.importer);
        const source = design.sheets.markedSource(&screen.sheet_window.importer, memory) catch "";
        const count = design.sheets.putPolynomial(memory, &opened.document, polynomial, if (name.len > 0) name else "da planilha", source) catch 0;
        if (count == 0) return window.say("o avião aberto não tem motor para receber o polinômio", .{});
        screen.commitDocument(null);
        window.say("o polinômio vai para {d} motor{s} de {s} (modelo de tração: polinômio). Salve o avião para guardar", .{ count, if (count == 1) "" else "es", opened.loaded.ac.name });
    }

    /// "Exportar…" da área aberta: simula, monta a planilha no formato da equipe (Desempenho, Aerodinâmica) e mostra
    /// a prévia (a mesma do "Exportar" dos gráficos); é nela que se escolhe onde gravar
    fn previewSheets(screen: *Screen) void {
        const area = if (screen.areas.len > 0) screen.areas[screen.area].title else "Desempenho";
        if (std.mem.eql(u8, area, "Aerodinâmica")) return screen.previewAerodynamics();
        if (std.mem.eql(u8, area, "Estabilidade")) return screen.previewStability();
        var note: [512]u8 = undefined;
        const opened = &(screen.assembly orelse return ui_kit.toast.show("abra um avião antes de exportar"));
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const sheet = manager.performance_sheet;
        const bytes = sheet.workbook(arena.allocator(), &opened.loaded.ac, &sheet.default_altitudes) catch |err| {
            return ui_kit.toast.show(std.fmt.bufPrint(&note, "não exportou: {s}", .{@errorName(err)}) catch "não exportou");
        };
        var name_buffer: [256]u8 = undefined;
        const file_name = std.fmt.bufPrint(&name_buffer, "{s}_desempenho.xlsx", .{std.fs.path.stem(opened.path)}) catch "desempenho.xlsx";
        screen.sheet_preview.previewWorkbook("Desempenho", file_name, bytes);
    }

    /// a planilha de aerodinâmica (um bloco por asa) na prévia, com a lista das superfícies para escolher
    fn previewAerodynamics(screen: *Screen) void {
        const opened = &(screen.assembly orelse return ui_kit.toast.show("abra um avião antes de exportar"));
        var name_buffer: [256]u8 = undefined;
        const file_name = std.fmt.bufPrint(&name_buffer, "{s}_aerodinamica.xlsx", .{std.fs.path.stem(opened.path)}) catch "aerodinamica.xlsx";
        sheet_export.start(&opened.loaded.ac, .aerodynamics);
        screen.sheet_preview.previewWorkbookWithChoices("Aerodinâmica", file_name, sheet_export.labels(), sheet_export.rebuild);
    }

    /// a prévia da planilha de estabilidade e controle (no formato da Outputs), com a lista das superfícies
    fn previewStability(screen: *Screen) void {
        const opened = &(screen.assembly orelse return ui_kit.toast.show("abra um avião antes de exportar"));
        var name_buffer: [256]u8 = undefined;
        const file_name = std.fmt.bufPrint(&name_buffer, "{s}_estabilidade.xlsx", .{std.fs.path.stem(opened.path)}) catch "estabilidade.xlsx";
        sheet_export.start(&opened.loaded.ac, .stability);
        screen.sheet_preview.previewWorkbookWithChoices("Estabilidade", file_name, sheet_export.labels(), sheet_export.rebuild);
    }

    /// a janela "Planilha…" para a área aberta
    fn openSheetWindow(screen: *Screen) void {
        const title = if (screen.areas.len > 0) screen.areas[screen.area].title else "";
        screen.sheet_window.show(title);
    }

    /// abre o projeto da sprint em `path` no lugar do aberto; as etapas pedem a página de novo
    fn openProject(screen: *Screen, path: []const u8) void {
        design.stages.openProject(&screen.design_session, io(), path) catch |err| {
            _ = std.fmt.bufPrintZ(&screen.message, "não abriu o projeto '{s}': {s}", .{ std.fs.path.basename(path), @errorName(err) }) catch {};
            return;
        };
        for (screen.areas) |area| for (area.pages) |maybe| if (maybe) |page| if (page.kind == .stage) page.markStale();
        screen.requirements.markStale();
        screen.clearResults();
        _ = std.fmt.bufPrintZ(&screen.assembly_note, "projeto aberto: {s}", .{path}) catch {};
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        if (design.stages.projectAircraft(&screen.design_session, io(), arena.allocator())) |aircraft_path| {
            // o avião que o projeto montou: abre sem trocar o projeto
            screen.fresh_open = true;
            screen.openAircraft(aircraft_path);
        }
        screen.noteInUse();
    }

    /// Ctrl+Z: desfaz a última mudança do que está na tela (a janela das condições, a página aberta ou a Montagem)
    fn undo(screen: *Screen) void {
        if (screen.files.open) return;
        if (screen.requirements_open) return screen.requirements.undo();
        const page: ?*Page = if (screen.areas.len > 0) screen.areas[screen.area].pages[screen.areas[screen.area].active] else null;
        if (page) |p| return p.undo();
        screen.undoAssembly();
    }

    /// desfaz a última mudança no avião da Montagem (mover, editar, acrescentar, remover, vento, restaurar)
    fn undoAssembly(screen: *Screen) void {
        const opened = &(screen.assembly orelse return);
        const previous = opened.history.pop() orelse {
            _ = std.fmt.bufPrintZ(&screen.assembly_note, "nada para desfazer", .{}) catch {};
            return;
        };
        defer opened.history.release(previous);
        opened.document = std.json.parseFromSliceLeaky(std.json.Value, opened.document_arena.allocator(), previous, .{ .allocate = .alloc_always }) catch return;
        screen.undoing = true;
        defer screen.undoing = false;
        screen.commitDocument(null);
        _ = std.fmt.bufPrintZ(&screen.assembly_note, "desfeito (Ctrl+Z) · {d} passo{s} para trás ainda", .{ opened.history.count, if (opened.history.count == 1) "" else "s" }) catch {};
    }

    /// a edição do formulário vai para o arquivo aberto: grava na árvore, lê o avião de novo e refaz o 3D, o resumo e
    /// o formulário (o que "Salvar" grava passa a ser o texto editado)
    fn applyEdit(screen: *Screen) void {
        const opened = &(screen.assembly orelse return);
        const editor = &(screen.assembly_editor orelse return);
        screen.painting = editor.readBack();
        defer screen.painting = false;
        const component = editor.list[editor.selected];
        config_tab.apply(opened.document_arena.allocator(), &opened.document, &opened.loaded.ac, component, editor.specs) catch |err| {
            _ = std.fmt.bufPrintZ(&screen.assembly_note, "a edição não vale: {s}", .{@errorName(err)}) catch {};
            return;
        };
        screen.commitDocument(null);
    }

    /// lê de novo o avião da árvore do arquivo (depois de editar, acrescentar, remover ou trazer uma peça) e refaz o
    /// 3D, o resumo e a lista; `select` é a peça a deixar escolhida (null: a mesma linha)
    fn commitDocument(screen: *Screen, select: ?config_tab.Component) void {
        const opened = &(screen.assembly orelse return);
        const editor = &(screen.assembly_editor orelse return);
        var diagnosis: assembly_mod.Diagnosis = .{};
        // numa sala, o texto e o nome de antes da edição: o que mudou vai para a lista "a transmitir"
        const sharing = screen.roomActive() and !screen.applying_remote and !screen.room_quiet;
        const share_before: ?[]u8 = if (sharing) std.heap.page_allocator.dupe(u8, opened.source) catch null else null;
        defer if (share_before) |text| std.heap.page_allocator.free(text);
        var share_name: [160]u8 = undefined;
        const share_name_len = @min(opened.loaded.ac.name.len, share_name.len);
        @memcpy(share_name[0..share_name_len], opened.loaded.ac.name[0..share_name_len]);
        // o avião de antes vai para o Ctrl+Z (sai de novo se a edição não vale ou não mudou nada)
        const remembered = !screen.undoing;
        if (remembered) opened.history.push(opened.source);
        var stepped = remembered;
        const failed = blk: {
            const text = config_tab.serialize(std.heap.page_allocator, opened.document) catch |err| break :blk @errorName(err);
            defer std.heap.page_allocator.free(text);
            opened.reload(std.heap.page_allocator, io(), text, &diagnosis) catch |err| break :blk if (diagnosis.len > 0) diagnosis.text() else @errorName(err);
            // as superfícies presas ("presa em") vão para o ponto delas, e o avião é lido de novo
            const mounted = config_tab.placeMounted(opened.document_arena.allocator(), &opened.document, &opened.loaded.ac) catch |err| break :blk @errorName(err);
            // a fuselagem livre: os corpos e as massas que saem dos blocos
            const shaped = config_tab.placeFreeBody(opened.document_arena.allocator(), &opened.document, &opened.loaded.ac) catch |err| break :blk @errorName(err);
            const moved = mounted or shaped;
            if (moved) {
                const placed = config_tab.serialize(std.heap.page_allocator, opened.document) catch |err| break :blk @errorName(err);
                defer std.heap.page_allocator.free(placed);
                opened.reload(std.heap.page_allocator, io(), placed, &diagnosis) catch |err| break :blk if (diagnosis.len > 0) diagnosis.text() else @errorName(err);
            }
            break :blk null;
        };
        if (remembered) if (opened.history.count > 0 and std.mem.eql(u8, opened.history.steps[opened.history.count - 1], opened.source)) {
            opened.history.release(opened.history.pop().?); // nada mudou (ou não valeu): não é um passo
            stepped = false;
        };
        if (failed) |reason| {
            _ = std.fmt.bufPrintZ(&screen.assembly_note, "a edição não vale e foi desfeita: {s}", .{reason}) catch {};
            // a árvore volta a ser a do último avião que valeu (e o formulário, os valores dele)
            if (std.json.parseFromSliceLeaky(std.json.Value, opened.document_arena.allocator(), opened.source, .{})) |previous| {
                opened.document = previous;
            } else |_| {}
            editor.rebuild(&opened.loaded.ac) catch {};
            return;
        }
        if (screen.assembly_panel) |*old| old.deinit();
        screen.assembly_panel = AssemblyPanel.build(&opened.loaded.ac) catch null;
        if (select) |wanted| {
            const fresh = config_tab.components(editor.arena.allocator(), &opened.loaded.ac) catch &.{};
            for (fresh, 0..) |component, i| if (component.part == wanted.part and component.index == wanted.index) {
                editor.selected = i;
            };
            editor.form.area = .{};
        }
        editor.rebuild(&opened.loaded.ac) catch {};
        _ = std.fmt.bufPrintZ(&screen.assembly_note, "{s} · editado (Salvar grava) · {d} peças", .{ std.fs.path.basename(opened.path), opened.mesh.piece_count }) catch {};
        // as análises rodam o avião editado, mesmo antes de salvar
        screen.shareAircraft();
        // a primeira mudança no avião montado não mexe nele: vira uma variante, e a janela pede o nome dela
        // (com uma variante do projeto da equipe aberta, a mudança já é dela)
        // (pintar uma peça não faz outro avião, então não pede variante)
        const branching = stepped and !screen.painting and !opened.variant and !screen.keep_base and opened.history.count > 0 and !screen.onTeamVariant();
        // a variante nova só chega à sala inteira quando ganha o nome (`nameVariant`)
        if (share_before) |text| if (!branching) screen.roomRecord(text, share_name[0..share_name_len], opened);
        if (branching) screen.branchVariant();
    }

    /// a mudança que acabou de entrar no avião montado vai para uma variante nova: o avião volta a ser como era, a
    /// cópia com a mudança passa a ser o avião atual, e a janela pede o nome dela (Cancelar desfaz a variante)
    fn branchVariant(screen: *Screen) void {
        const opened = &(screen.assembly orelse return);
        if (screen.fleet_count >= max_fleet) return; // sem lugar: a mudança fica no próprio avião, como antes
        var diagnosis: assembly_mod.Diagnosis = .{};
        var copy = assembly_mod.fromBytes(std.heap.page_allocator, io(), opened.path, opened.source, &diagnosis) catch return;
        copy.variant = true;
        // o avião de onde saiu volta ao texto de antes da mudança (o passo sai do Ctrl+Z dele)
        const before = opened.history.pop() orelse {
            copy.deinit();
            return;
        };
        defer opened.history.release(before);
        opened.reload(std.heap.page_allocator, io(), before, &diagnosis) catch {};
        if (std.json.parseFromSliceLeaky(std.json.Value, opened.document_arena.allocator(), opened.source, .{})) |previous| {
            opened.document = previous;
        } else |_| {}
        screen.variant_base = screen.fleet_current;
        screen.fleet[screen.fleet_current] = screen.assembly;
        screen.assembly = copy;
        screen.fleet_current = screen.fleet_count;
        screen.fleet_count += 1;
        screen.showSwitched();
        var name_buffer: [64]u8 = undefined;
        const suggestion = std.fmt.bufPrint(&name_buffer, "variante {d}", .{screen.fleet_count - 1}) catch "variante";
        screen.variant_prompt.show("Nova variante", "nome", suggestion);
    }

    /// o nome que a janela deu à variante nova: o avião passa a se chamar "<avião> — <nome>"
    fn nameVariant(screen: *Screen, typed: []const u8) void {
        const opened = &(screen.assembly orelse return);
        if (!opened.variant) return;
        const base_name = if (screen.fleet[screen.variant_base]) |*base| base.loaded.ac.name else opened.loaded.ac.name;
        const trimmed = std.mem.trim(u8, typed, " ");
        var name_buffer: [160]u8 = undefined;
        const name = std.fmt.bufPrint(&name_buffer, "{s} — {s}", .{ base_name, if (trimmed.len > 0) trimmed else "variante" }) catch base_name;
        config_tab.rename(opened.document_arena.allocator(), &opened.document, name) catch {};
        screen.room_quiet = true;
        screen.commitDocument(null);
        screen.room_quiet = false;
        // o nome não é um passo do Ctrl+Z da variante
        if (opened.history.pop()) |step| opened.history.release(step);
        screen.fleetNote("variante nova");
        if (screen.roomActive()) return screen.roomShareElement(opened);
        // num projeto da equipe, a variante é uma branch dele
        if (!ui_kit.system.in_browser and screen.teamRoot() != null) screen.startBranch(trimmed);
    }

    // ---- a sala (rede local): as variantes abertas viram elementos que os outros programas da rede veem

    /// o tipo de elemento das variantes na sala
    const shared_kind = "avião";

    /// verdadeiro com a sala aberta (ou entrada): a edição vai para a lista "a transmitir"
    fn roomActive(screen: *const Screen) bool {
        return screen.room_window.active();
    }

    /// o avião aberto de número `index` (o atual está em `assembly`, os outros em `fleet`)
    fn fleetEntry(screen: *Screen, index: usize) ?*assembly_mod.Assembly {
        if (index >= screen.fleet_count) return null;
        if (index == screen.fleet_current) return if (screen.assembly) |*current| current else null;
        return if (screen.fleet[index]) |*other| other else null;
    }

    /// o avião aberto com o nome `name` (o nome é o que identifica o elemento na sala)
    fn findShared(screen: *Screen, name: []const u8) ?*assembly_mod.Assembly {
        for (0..screen.fleet_count) |index| {
            const entry = screen.fleetEntry(index) orelse continue;
            if (std.mem.eql(u8, entry.loaded.ac.name, name)) return entry;
        }
        return null;
    }

    /// o que a sala usa para ler e gravar os aviões abertos
    fn roomBorder(screen: *Screen) core_room.Border {
        return .{ .context = screen, .vtable = &.{ .read = roomRead, .apply = roomApply, .forEach = roomForEach, .describe = roomDescribe } };
    }

    fn roomRead(context: *anyopaque, kind: []const u8, element: []const u8, field: []const u8) ?core_room.Value {
        const screen: *Screen = @ptrCast(@alignCast(context));
        if (!std.mem.eql(u8, kind, shared_kind)) return null;
        const entry = screen.findShared(element) orelse return null;
        return room_share.read(entry.document, field);
    }

    fn roomApply(context: *anyopaque, change: *const core_room.Change) core_room.border.ApplyError!void {
        const screen: *Screen = @ptrCast(@alignCast(context));
        if (!std.mem.eql(u8, change.kind.slice(), shared_kind)) return error.NotFound;
        switch (change.action) {
            .set => {
                const entry = screen.findShared(change.element.slice()) orelse return error.NotFound;
                room_share.write(entry.document_arena.allocator(), &entry.document, change.field.slice(), change.after) catch return error.InvalidValue;
                entry.shared_dirty = true; // `refreshShared` lê o avião de novo uma vez por quadro, não a cada folha
            },
            .create => try screen.roomCreate(change.element.slice()),
            // apagar e renomear variantes ainda não andam pela sala
            .delete, .rename => return error.InvalidValue,
        }
    }

    /// uma variante que outra pessoa criou: nasce como cópia do avião atual com o nome dela; as folhas dela chegam em seguida
    fn roomCreate(screen: *Screen, name: []const u8) core_room.border.ApplyError!void {
        if (screen.findShared(name) != null) return error.AlreadyExists;
        if (screen.fleet_count >= max_fleet) return error.Full;
        const template = screen.fleetEntry(screen.fleet_current) orelse return error.NotFound;
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const memory = arena.allocator();
        var document = std.json.parseFromSliceLeaky(Json, memory, template.source, .{}) catch return error.InvalidValue;
        config_tab.rename(memory, &document, name) catch return error.InvalidValue;
        const text = config_tab.serialize(memory, document) catch return error.InvalidValue;
        var diagnosis: assembly_mod.Diagnosis = .{};
        var created = assembly_mod.fromBytes(std.heap.page_allocator, io(), template.path, text, &diagnosis) catch return error.InvalidValue;
        created.variant = true;
        screen.fleet[screen.fleet_count] = created;
        screen.fleet_count += 1;
    }

    fn roomForEach(context: *anyopaque, visitor: core_room.border.Visitor) void {
        const screen: *Screen = @ptrCast(@alignCast(context));
        const kind = core_room.changes.KindName.from(shared_kind) catch return;
        for (0..screen.fleet_count) |index| {
            const entry = screen.fleetEntry(index) orelse continue;
            const element = core_room.changes.ElementName.from(entry.loaded.ac.name) catch continue; // nome grande demais: não vai
            const created: core_room.Change = .{ .action = .create, .kind = kind, .element = element };
            visitor.visit(visitor.context, &created);
            const Emit = struct {
                visitor: core_room.border.Visitor,
                kind: core_room.changes.KindName,
                element: core_room.changes.ElementName,
                fn leaf(emit: @This(), path: []const u8, value: core_room.Value) void {
                    const change: core_room.Change = .{ .kind = emit.kind, .element = emit.element, .field = core_room.changes.FieldPath.from(path) catch return, .after = value };
                    emit.visitor.visit(emit.visitor.context, &change);
                }
            };
            _ = room_share.forEachLeaf(entry.document, Emit{ .visitor = visitor, .kind = kind, .element = element }, Emit.leaf);
        }
    }

    fn roomDescribe(_: *anyopaque, _: []const u8, field: []const u8) core_room.changes.Description {
        return .{ .label = field };
    }

    /// o que mudou entre `before_text` e o avião `opened` entra na lista "a transmitir", com o nome `element` de antes
    fn roomRecord(screen: *Screen, before_text: []const u8, element: []const u8, opened: *const assembly_mod.Assembly) void {
        if (comptime !room_panel.available) return;
        const session = screen.room_window.live() orelse return;
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const before = std.json.parseFromSliceLeaky(Json, arena.allocator(), before_text, .{}) catch return;
        const Sink = struct {
            element: []const u8,
            room: *core_room.Room,
            full: bool = false,
            fn emit(sink: *@This(), path: []const u8, was: core_room.Value, now: core_room.Value) void {
                const change = core_room.Change.set(shared_kind, sink.element, path, was, now) catch return;
                sink.room.record(change) catch {
                    sink.full = true;
                };
            }
        };
        var sink: Sink = .{ .element = element, .room = &session.room };
        _ = room_share.diff(before, opened.document, &sink, Sink.emit);
        if (sink.full) ui_kit.toast.show("a lista de mudanças da sala está cheia: transmita ou descarte");
    }

    /// uma variante nova inteira (o `create` e todas as folhas) entra na lista "a transmitir"
    fn roomShareElement(screen: *Screen, opened: *const assembly_mod.Assembly) void {
        if (comptime !room_panel.available) return;
        const session = screen.room_window.live() orelse return;
        const name = opened.loaded.ac.name;
        const kind = core_room.changes.KindName.from(shared_kind) catch return;
        const element = core_room.changes.ElementName.from(name) catch {
            ui_kit.toast.show("o nome da variante é grande demais para a sala (até 48 letras)");
            return;
        };
        session.room.record(.{ .action = .create, .kind = kind, .element = element }) catch return;
        const Emit = struct {
            kind: core_room.changes.KindName,
            element: core_room.changes.ElementName,
            room: *core_room.Room,
            fn leaf(emit: @This(), path: []const u8, value: core_room.Value) void {
                const field = core_room.changes.FieldPath.from(path) catch return;
                emit.room.record(.{ .kind = emit.kind, .element = emit.element, .field = field, .after = value }) catch {};
            }
        };
        _ = room_share.forEachLeaf(opened.document, Emit{ .kind = kind, .element = element, .room = &session.room }, Emit.leaf);
    }

    /// as folhas que chegaram da sala viram avião de novo: o atual pela Montagem (3D, resumo e formulário), os outros
    /// só relidos
    fn refreshShared(screen: *Screen) void {
        for (0..screen.fleet_count) |index| {
            const entry = screen.fleetEntry(index) orelse continue;
            if (!entry.shared_dirty) continue;
            entry.shared_dirty = false;
            if (index == screen.fleet_current) {
                screen.applying_remote = true;
                screen.undoing = true;
                screen.commitDocument(null);
                screen.undoing = false;
                screen.applying_remote = false;
            } else {
                const text = config_tab.serialize(std.heap.page_allocator, entry.document) catch continue;
                defer std.heap.page_allocator.free(text);
                var diagnosis: assembly_mod.Diagnosis = .{};
                entry.reload(std.heap.page_allocator, io(), text, &diagnosis) catch {};
            }
        }
    }

    /// um aviso curto no canto da tela
    fn roomSay(comptime format: []const u8, args: anytype) void {
        var buffer: [240]u8 = undefined;
        ui_kit.toast.show(std.fmt.bufPrint(&buffer, format, args) catch "sala");
    }

    /// a cada quadro: recebe o que chegou da sala, reage aos avisos e relê os aviões que mudaram
    fn roomTick(screen: *Screen) void {
        if (comptime !room_panel.available) return;
        if (screen.room_window.live()) |session| {
            session.poll();
            while (session.nextEvent()) |event| roomEvent(session, event);
        }
        screen.refreshShared();
    }

    fn roomEvent(session: *room_panel.Session, event: core_room.Event) void {
        const members = &session.room.members;
        switch (event) {
            .join_request => |id| _ = ui_kit.popup.show(room_panel.joinPopup(id, members[id].name.slice(), members[id].program.slice())),
            .version_mismatch => _ = ui_kit.popup.show(room_panel.versionPopup(&session.room.last_refusal, true)),
            .refused => |reason| _ = ui_kit.popup.show(if (reason == .version) room_panel.versionPopup(&session.room.last_refusal, false) else room_panel.refusedPopup(reason)),
            .accepted => roomSay("você entrou na sala «{s}»", .{session.room.name.slice()}),
            .snapshot_done => roomSay("sala recebida: as variantes do mestre estão abertas", .{}),
            .changes_applied => |applied| if (applied.author != session.room.self_id) {
                const author = if (applied.author < members.len) members[applied.author].name.slice() else "alguém";
                if (applied.conflicts > 0)
                    roomSay("{s} mudou {d} campo(s); {d} em conflito com o que você está mexendo (veja em Sala…)", .{ author, applied.count, applied.conflicts })
                else
                    roomSay("{s} mudou {d} campo(s)", .{ author, applied.count });
            },
            .member_joined => |id| if (id != session.room.self_id) roomSay("{s} entrou na sala", .{members[id].name.slice()}),
            .member_left => |id| if (id == 0 and session.room.role == .guest) roomSay("a sala foi fechada pelo mestre", .{}) else roomSay("um participante saiu da sala", .{}),
            .bad_packet => roomSay("um pacote com defeito foi recusado e a conexão foi fechada", .{}),
            .file_received => |id| if (session.room.receivedFile()) |file| {
                const author = if (id < members.len and members[id].state == .accepted) members[id].name.slice() else "alguém";
                _ = ui_kit.popup.show(room_panel.filePopup(author, file.name));
            },
        }
    }

    /// o que a pessoa pediu na janela da sala
    fn roomAction(screen: *Screen, action: room_panel.Action) void {
        if (comptime !room_panel.available) return;
        const panel = &screen.room_window;
        const session = panel.session() orelse return panel.say("sem memória para a sala", .{});
        panel.lobby.clearNote();
        switch (action) {
            .open_room => if (comptime !room_panel.in_page) {
                if (screen.assembly == null) return panel.say("abra um avião (ou use Novo) antes de abrir uma sala", .{});
                session.host(io(), screen.roomBorder(), panel.lobby.roomNameText(), panel.lobby.passwordText(), panel.identity()) catch |err|
                    return panel.say("não abriu a sala: {s}", .{@errorName(err)});
                // a página do aerosim vai junto, para quem entra pelo navegador
                _ = session.servePage(io(), room_panel.page);
            },
            // quem entra sem avião aberto recebe o do mestre logo depois de aceito
            .join => |index| if (comptime !room_panel.in_page) {
                var found_buffer: [16]room_panel.FoundRoom = undefined;
                const found = panel.rooms(&found_buffer);
                if (index >= found.len) return;
                session.join(io(), found[index], screen.roomBorder(), panel.lobby.passwordText(), panel.identity()) catch |err|
                    panel.say("não entrou na sala: {s}", .{@errorName(err)});
            },
            .join_page => if (comptime room_panel.in_page) {
                var name_buffer: [96]u8 = undefined;
                const name = room_panel.pageRoomName(&name_buffer) orelse return;
                session.join(screen.roomBorder(), name, panel.lobby.passwordText(), panel.identity()) catch |err|
                    panel.say("não entrou na sala: {s}", .{@errorName(err)});
            },
            .send_aircraft => screen.sendAircraft(null),
            .leave => {
                session.leave();
                ui_kit.popup.clear();
                panel.say("você saiu da sala", .{});
            },
            .review => _ = ui_kit.popup.show(room_panel.reviewPopup(&session.room.pending, session.room.border)),
            .history => _ = ui_kit.popup.show(room_panel.historyPopup(&session.room.history, &session.room.members, session.room.border)),
            .close => {},
        }
    }

    /// manda o avião aberto, o `.aero` inteiro como o "Salvar" grava, a todos da sala ou só a `to` (quem acabou de
    /// entrar)
    fn sendAircraft(screen: *Screen, to: ?u16) void {
        const opened = &(screen.assembly orelse return roomSay("nenhum avião aberto para enviar", .{}));
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const memory = arena.allocator();
        const stem = design.stages.projectFileStem(&screen.design_session) orelse std.fs.path.stem(std.fs.path.basename(opened.path));
        const name = std.fmt.allocPrint(memory, "{s}.aero", .{if (stem.len > 0) stem else "aviao"}) catch return;
        const variants = screen.extraParts(memory) catch &.{};
        const bytes = aeroBytes(memory, name, opened.path, screen.baseSource() orelse opened.source, design.stages.projectPart(&screen.design_session, memory), variants) catch |err|
            return roomSay("não montou o avião para enviar: {s}", .{@errorName(err)});
        const session = screen.room_window.live() orelse return;
        session.room.sendFile(name, bytes, to) catch |err| return roomSay("não enviou o avião: {s}", .{@errorName(err)});
        if (to == null) roomSay("{s} enviado à sala", .{name});
    }

    /// abre o avião que chegou pela sala: ele é gravado na pasta "recebidos" (no navegador, na memória da página) e
    /// aberto como qualquer `.aero`; o "Salvar" grava onde a pessoa quiser
    fn openReceived(screen: *Screen) void {
        const session = screen.room_window.live() orelse return;
        const file = session.room.receivedFile() orelse return;
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const memory = arena.allocator();
        const root = design.stages.projectsRoot(memory) catch return;
        const folder = std.fs.path.join(memory, &.{ root, "recebidos" }) catch return;
        std.Io.Dir.cwd().createDirPath(io(), folder) catch {};
        var safe = memory.dupe(u8, std.fs.path.basename(file.name)) catch return;
        for (safe) |*char| if (char.* == '\'' or char.* == '\\' or char.* == '/') {
            char.* = '_';
        };
        if (safe.len == 0) safe = memory.dupe(u8, "recebido.aero") catch return;
        const path = std.fs.path.join(memory, &.{ folder, safe }) catch return;
        std.Io.Dir.cwd().writeFile(io(), .{ .sub_path = path, .data = file.bytes }) catch |err| return roomSay("não gravou o avião recebido: {s}", .{@errorName(err)});
        screen.openFile(path);
    }

    /// a resposta de um popup da sala
    fn roomAnswer(screen: *Screen, answer: ui_kit.popup.Answer) void {
        if (comptime !room_panel.available) return;
        const session = screen.room_window.live() orelse return;
        if (answer.tag >= room_panel.Tag.join) {
            const member_id: u16 = @intCast(answer.tag - room_panel.Tag.join);
            if (answer.button == 1) {
                session.room.accept(member_id) catch |err| return roomSay("não deu para aceitar: {s}", .{@errorName(err)});
                // quem entra recebe o avião aberto inteiro (com o projeto, os perfis e as hélices)
                screen.sendAircraft(member_id);
            } else session.room.refuse(member_id) catch {};
            return;
        }
        if (answer.tag == room_panel.Tag.file) {
            if (answer.button == 1) screen.openReceived();
            return;
        }
        if (answer.tag != room_panel.Tag.review) return;
        switch (answer.button) {
            room_panel.Review.transmit => {
                const count = session.room.pending.count;
                session.room.transmit() catch |err| return roomSay("não transmitiu: {s}", .{@errorName(err)});
                roomSay("{d} mudança(s) transmitida(s)", .{count});
            },
            room_panel.Review.discard => {
                while (session.room.pending.count > 0) session.room.discard(0) catch session.room.pending.remove(0);
                roomSay("as mudanças a transmitir foram descartadas", .{});
            },
            else => {},
        }
    }

    /// Cancelar na janela da variante: a variante fecha e volta o avião de onde ela saiu, sem a mudança
    fn dropVariant(screen: *Screen) void {
        const opened = &(screen.assembly orelse return);
        if (!opened.variant or screen.fleet_count <= 1) return;
        const base = screen.variant_base;
        screen.closeAircraft();
        screen.selectAircraft(@min(base, screen.fleet_count - 1));
        screen.fleetNote("variante desfeita");
    }

    /// clicar numa peça no 3D escolhe ela na lista; arrastar move ela no plano da tela, e soltar grava a posição.
    /// Clicar fora das peças gira a vista, como antes
    fn dragPiece(screen: *Screen, ui: *widgets.Ui, area: rl.Rectangle) void {
        const opened = &(screen.assembly orelse return);
        const editor = &(screen.assembly_editor orelse return);
        if (screen.assembly_drag) |*drag| {
            if (rl.isMouseButtonDown(.left)) {
                const axes = screen.assembly_view.screenAxes();
                const scale = screen.assembly_view.metersPerPixel(area, drag.depth);
                const dx: f64 = ui.mouse.x - drag.start.x;
                const dy: f64 = ui.mouse.y - drag.start.y;
                for (&drag.offset, axes[0], axes[1]) |*moved, right, up| moved.* = scale * (dx * right - dy * up);
                // a trava ("só x", "só y", "só z"): fica só a parte do movimento ao longo do eixo
                if (screen.drag_lock.axis()) |kept| {
                    for (&drag.offset, 0..) |*moved, k| if (k != kept) {
                        moved.* = 0;
                    };
                }
                return;
            }
            // soltou: grava
            const offset = drag.offset;
            const component = config_tab.componentOf(opened.mesh.components[drag.component]);
            screen.assembly_drag = null;
            if (@abs(offset[0]) + @abs(offset[1]) + @abs(offset[2]) < 1e-4) return;
            const target = component orelse return;
            const moved = config_tab.moveBy(opened.document_arena.allocator(), &opened.document, &opened.loaded.ac, target, offset) catch false;
            if (moved) screen.commitDocument(null);
            return;
        }
        if (!ui.clicked or ui.click_taken or !ui.hovering(area)) return;
        // a faixa de baixo (a trava do arraste e a nota) e o menu do "Restaurar" aberto não pegam peça
        if (screen.restore_open or ui.mouse.y > area.y + area.height - 62) return;
        const ray = screen.assembly_view.ray(ui.mouse, area) orelse return;
        const hit = opened.mesh.pick(ray) orelse return;
        ui.click_taken = true; // a vista não gira
        const key = opened.mesh.components[hit.component];
        if (config_tab.componentOf(key)) |component| {
            for (editor.list, 0..) |row, i| if (row.part == component.part and row.index == component.index and i != editor.selected) {
                editor.selected = i;
                editor.form.area = .{};
                editor.want_rebuild = true;
            };
        }
        screen.assembly_drag = .{ .component = hit.component, .start = ui.mouse, .depth = hit.distance };
    }

    /// "Restaurar": o avião volta a ser o do arquivo como foi aberto (desfaz todas as edições)
    fn restoreAircraft(screen: *Screen) void {
        const opened = &(screen.assembly orelse return);
        opened.document = std.json.parseFromSliceLeaky(std.json.Value, opened.document_arena.allocator(), opened.original, .{}) catch return;
        screen.commitDocument(null);
        _ = std.fmt.bufPrintZ(&screen.assembly_note, "{s} · restaurado como foi aberto", .{std.fs.path.basename(opened.path)}) catch {};
    }

    /// "Restaurar → modelo padrão": o avião vira o modelo `index` de `templates.all` (as edições se perdem, como no
    /// Python); "Salvar" grava o modelo no arquivo aberto
    fn restoreTemplate(screen: *Screen, index: usize) void {
        const opened = &(screen.assembly orelse return);
        if (index >= templates.all.len) return;
        const chosen = templates.all[index];
        opened.document = std.json.parseFromSliceLeaky(std.json.Value, opened.document_arena.allocator(), chosen.json, .{}) catch return;
        screen.showSwitched();
        screen.commitDocument(null);
        _ = std.fmt.bufPrintZ(&screen.assembly_note, "modelo padrão: {s} (Salvar grava)", .{chosen.name}) catch {};
    }

    /// "Acertar o CG" (`design.balance.rebalance`): move a bateria ou o lastro para o CG voltar ao de projeto
    fn fitCg(screen: *Screen) void {
        const opened = &(screen.assembly orelse return);
        const memory = opened.document_arena.allocator();
        const result = design.balance.rebalance(memory, &opened.loaded.ac) catch return;
        if (result.mover) |mover| {
            const written = blk: {
                const node = if (opened.document.object.getPtr("aeronave")) |inner| &inner.object else &opened.document.object;
                switch (mover) {
                    .item => |index| {
                        const mass = node.getPtr("mass") orelse break :blk false;
                        const items = mass.object.getPtr("items") orelse break :blk false;
                        if (index >= items.array.items.len) break :blk false;
                        items.array.items[index].object.put(memory, "x", .{ .float = result.x }) catch break :blk false;
                    },
                    .ballast => {
                        const ballast = node.getPtr("ballast") orelse break :blk false;
                        ballast.object.put(memory, "x", .{ .float = result.x }) catch break :blk false;
                    },
                }
                break :blk true;
            };
            if (written) screen.commitDocument(null);
        }
        _ = std.fmt.bufPrintZ(&screen.assembly_note, "{s}{s}", .{ if (result.ok) "CG acertado: " else "CG não acertado: ", result.message }) catch {};
    }

    /// um botão embaixo da lista: acrescenta uma peça, remove a escolhida ou abre outro arquivo para trazer uma peça dele
    fn partButton(screen: *Screen, pressed: usize) void {
        const opened = &(screen.assembly orelse return);
        const editor = &(screen.assembly_editor orelse return);
        const memory = opened.document_arena.allocator();
        if (pressed < new_parts.len) {
            const added = config_tab.add(memory, &opened.document, &opened.loaded.ac, new_parts[pressed]) catch |err| {
                _ = std.fmt.bufPrintZ(&screen.assembly_note, "não acrescentou: {s}", .{@errorName(err)}) catch {};
                return;
            };
            return screen.commitDocument(added);
        }
        if (pressed == new_parts.len) { // Remover
            const component = editor.list[editor.selected];
            const removed = config_tab.remove(memory, &opened.document, component) catch false;
            if (!removed) {
                _ = std.fmt.bufPrintZ(&screen.assembly_note, "'{s}' não se remove (é um dado do avião, não uma peça)", .{component.label}) catch {};
                return;
            }
            if (editor.selected > 0 and editor.selected + 1 >= editor.list.len) editor.selected -= 1;
            return screen.commitDocument(null);
        }
        screen.importing_file = true; // Trazer de outro avião
        screen.files.show("Trazer uma peça de outro avião", std.fs.path.dirname(opened.path) orelse ".", &data_sources.aircraft_extensions);
    }

    /// os comandos da Montagem pedidos na linha de comando, agora que o avião abriu
    fn runPendingAssembly(screen: *Screen) void {
        var pending: [256]u8 = undefined;
        const length = screen.pending_assembly_len;
        @memcpy(pending[0..length], screen.pending_assembly[0..length]);
        screen.pending_assembly_len = 0;
        var steps = std.mem.tokenizeScalar(u8, pending[0..length], ';');
        while (steps.next()) |step| {
            if (std.mem.startsWith(u8, step, "variante=")) { // responde a janela do nome da variante
                screen.variant_prompt.open = false;
                screen.nameVariant(step["variante=".len..]);
            } else if (std.mem.startsWith(u8, step, "salvar=")) { // salva o avião aberto (com as variantes) no caminho
                screen.save(step["salvar=".len..]);
            } else if (std.mem.startsWith(u8, step, "ver=")) { // mostra o avião `N` da lista das variantes (de 0)
                screen.selectAircraft(std.fmt.parseInt(usize, step["ver=".len..], 10) catch continue);
            } else if (std.mem.startsWith(u8, step, "vista=")) {
                for (std.enums.values(ViewAngle)) |angle| if (std.ascii.eqlIgnoreCase(angle.caption(), step[6..])) {
                    screen.assembly_angle = angle;
                };
            } else if (std.mem.startsWith(u8, step, "editar=")) { // editar=campo=valor na peça escolhida
                const rest = step[7..];
                const equal = std.mem.indexOfScalar(u8, rest, '=') orelse continue;
                const editor = &screen.assembly_editor.?;
                const opened = &screen.assembly.?;
                for (editor.specs) |*spec| if (std.mem.eql(u8, spec.name, rest[0..equal])) {
                    const value = rest[equal + 1 ..];
                    switch (spec.kind) {
                        .number, .integer, .optional_number => {
                            spec.number = std.fmt.parseFloat(f64, value) catch spec.number;
                            spec.automatic = false;
                        },
                        .toggle => spec.checked = std.mem.eql(u8, value, "sim"),
                        .choice, .text, .color => spec.text = value,
                    }
                    break;
                };
                config_tab.apply(opened.document_arena.allocator(), &opened.document, &opened.loaded.ac, editor.list[editor.selected], editor.specs) catch continue;
                screen.commitDocument(null);
            } else if (std.mem.startsWith(u8, step, "peca=")) {
                const index = std.fmt.parseInt(usize, step[5..], 10) catch continue;
                const editor = &screen.assembly_editor.?;
                editor.selected = index;
                editor.rebuild(&screen.assembly.?.loaded.ac) catch {};
            } else if (std.mem.startsWith(u8, step, "trazer=")) {
                const hash = std.mem.lastIndexOfScalar(u8, step, '#') orelse continue;
                screen.startImport(step[7..hash]);
                const index = std.fmt.parseInt(usize, step[hash + 1 ..], 10) catch continue;
                screen.importPart(index);
            } else if (std.mem.startsWith(u8, step, "mover=")) { // mover=dx dy dz na peça escolhida (o que o arraste grava)
                var offset: view3d.Body = .{ 0, 0, 0 };
                var numbers = std.mem.tokenizeScalar(u8, step[6..], ' ');
                for (&offset) |*moved| moved.* = std.fmt.parseFloat(f64, numbers.next() orelse "0") catch 0;
                const editor = &screen.assembly_editor.?;
                const opened = &screen.assembly.?;
                const moved = config_tab.moveBy(opened.document_arena.allocator(), &opened.document, &opened.loaded.ac, editor.list[editor.selected], offset) catch false;
                if (moved) screen.commitDocument(null);
            } else if (std.mem.startsWith(u8, step, "modelo=")) { // Restaurar → modelo padrão N
                screen.restoreTemplate(std.fmt.parseInt(usize, step[7..], 10) catch continue);
            } else if (std.mem.startsWith(u8, step, "arraste=")) {
                for (std.enums.values(DragLock)) |lock| if (std.mem.eql(u8, lock.caption(), step[8..])) {
                    screen.drag_lock = lock;
                };
            } else if (std.mem.startsWith(u8, step, "camera=")) { // camera=azimute elevação (graus) [aproximação], como o arraste e a roda deixam
                var words = std.mem.tokenizeScalar(u8, step[7..], ' ');
                screen.assembly_view.azimuth = std.fmt.parseFloat(f32, words.next() orelse continue) catch continue;
                screen.assembly_view.elevation = std.math.clamp(std.fmt.parseFloat(f32, words.next() orelse "22") catch 22, -85, 85);
                screen.assembly_view.zoom = std.fmt.parseFloat(f32, words.next() orelse "1") catch 1;
            } else if (std.mem.startsWith(u8, step, "corte=")) { // corte=x 0.4 (plan, none, x, y, z): como a caixa aparece e onde fica o plano
                var words = std.mem.tokenizeScalar(u8, step[6..], ' ');
                const which = words.next() orelse continue;
                for (std.enums.values(BoxCut)) |cut| if (std.mem.eql(u8, @tagName(cut), which)) {
                    screen.box_cut = cut;
                };
                screen.box_cut_at = std.math.clamp(std.fmt.parseFloat(f64, words.next() orelse "0.5") catch 0.5, 0, 1);
            } else if (std.mem.eql(u8, step, "menu restaurar")) {
                screen.restore_open = true;
            } else if (std.mem.eql(u8, step, "Restaurar")) {
                screen.restoreAircraft();
            } else if (std.mem.eql(u8, step, "Acertar o CG")) {
                screen.fitCg();
            } else {
                for (part_buttons, 0..) |caption, i| if (std.mem.eql(u8, caption, step)) screen.partButton(i);
                for (fleet_buttons, 0..) |caption, i| if (std.mem.eql(u8, caption, step)) screen.fleetButton(i);
            }
        }
    }

    /// um botão da barra dos aviões abertos (`fleet_buttons`)
    fn fleetButton(screen: *Screen, pressed: usize) void {
        switch (pressed) {
            0 => if (screen.fleet_current > 0) screen.selectAircraft(screen.fleet_current - 1),
            1 => screen.selectAircraft(screen.fleet_current + 1),
            2 => screen.addVariant(),
            else => screen.closeAircraft(),
        }
    }

    /// "+" ou "−" de uma lista da peça (seções, comandos...)
    fn listButton(screen: *Screen, pressed: usize) void {
        const opened = &(screen.assembly orelse return);
        const editor = &(screen.assembly_editor orelse return);
        const list = editor.lists[pressed / 2];
        const component = editor.list[editor.selected];
        const memory = opened.document_arena.allocator();
        if (pressed % 2 == 0) {
            config_tab.addItem(memory, &opened.document, &opened.loaded.ac, component, list.key) catch return;
        } else {
            const removed = config_tab.removeItem(memory, &opened.document, component, list.key) catch false;
            if (!removed) return;
        }
        screen.commitDocument(null);
    }

    /// abriu o arquivo de onde trazer a peça: mostra as peças dele no lugar da lista
    fn startImport(screen: *Screen, path: []const u8) void {
        const editor = &(screen.assembly_editor orelse return);
        editor.stopImport();
        editor.importing = ImportSource.read(path) catch |err| {
            _ = std.fmt.bufPrintZ(&screen.assembly_note, "não abriu '{s}': {s}", .{ std.fs.path.basename(path), @errorName(err) }) catch {};
            return;
        };
    }

    /// traz a peça `index` do arquivo aberto para importar
    fn importPart(screen: *Screen, index: usize) void {
        const opened = &(screen.assembly orelse return);
        const editor = &(screen.assembly_editor orelse return);
        const source = &(editor.importing orelse return);
        const imported = config_tab.importPart(opened.document_arena.allocator(), &opened.document, &source.document, source.list[index]) catch |err| {
            _ = std.fmt.bufPrintZ(&screen.assembly_note, "não trouxe a peça: {s}", .{@errorName(err)}) catch {};
            return;
        };
        editor.stopImport();
        screen.commitDocument(imported);
    }

    /// grava o avião aberto em `path` e, junto, o resultado de cada área que rodou desde o último "Salvar" (é a
    /// entrega dela); enquanto não há edição, o avião é o texto do arquivo como foi lido
    fn save(screen: *Screen, path: []const u8) void {
        const opened = &(screen.assembly orelse return);
        const what = if (screen.save_message_len > 0) screen.save_message[0..screen.save_message_len] else "Salvo no aerosim";
        for (screen.areas) |area| for (area.pages) |maybe| if (maybe) |page| page.deliver(what);
        // o "Refino dos Solvers" das análises vai junto no arquivo do avião
        if (opened.document == .object) {
            const node = if (opened.document.object.getPtr("aeronave")) |inner| (if (inner.* == .object) &inner.object else &opened.document.object) else &opened.document.object;
            page_mod.shared.numericsInto(opened.document_arena.allocator(), node) catch {};
            screen.keep_base = true;
            defer screen.keep_base = false;
            screen.commitDocument(null);
        }
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const memory = arena.allocator();
        const variants = screen.extraParts(memory) catch &.{};
        const data = aeroBytes(memory, path, opened.path, screen.baseSource() orelse opened.source, design.stages.projectPart(&screen.design_session, memory), variants) catch |err| {
            _ = std.fmt.bufPrintZ(&screen.assembly_note, "não salvou '{s}': {s}", .{ std.fs.path.basename(path), @errorName(err) }) catch {};
            return;
        };
        std.Io.Dir.cwd().writeFile(io(), .{ .sub_path = path, .data = data }) catch |err| {
            _ = std.fmt.bufPrintZ(&screen.assembly_note, "não salvou '{s}': {s}", .{ std.fs.path.basename(path), @errorName(err) }) catch {};
            return;
        };
        const team_root = aircraft_model.project_folder.rootOfWorking(path);
        if (team_root == null) ui_kit.system.offerDownload(path); // o projeto da equipe vai para o GitHub, não para o computador
        // o arquivo salvo é o aberto daqui em diante: o projeto passa a gravar nele, e ele volta na próxima vez
        if (data_sources.Format.fromPath(path) == .aero) {
            design.stages.adoptDocument(&screen.design_session, io(), path);
            opened.path = opened.document_arena.allocator().dupe(u8, path) catch opened.path;
            for (screen.fleet[0..screen.fleet_count]) |*slot| if (slot.*) |*other| {
                other.path = other.document_arena.allocator().dupe(u8, path) catch other.path;
            };
            screen.shareAircraft();
        }
        // o `.aero` de trabalho de um projeto da equipe volta para a pasta (as mudanças aparecem nos Projetos)
        if (team_root) |root| {
            aircraft_model.project_folder.saveWorking(memory, io(), path) catch |err| {
                _ = std.fmt.bufPrintZ(&screen.assembly_note, "não levou para o projeto '{s}': {s}", .{ std.fs.path.basename(root), @errorName(err) }) catch {};
                return;
            };
            const message = if (screen.save_message_len > 0) screen.save_message[0..screen.save_message_len] else "Salvo no aerosim";
            screen.save_message_len = 0;
            if (ui_kit.system.in_browser) {
                const sent = aircraft_model.web_github.save(memory, io(), root, message) catch false;
                _ = std.fmt.bufPrintZ(&screen.assembly_note, "{s}", .{if (sent) "salvando…" else "nada mudou"}) catch {};
                screen.waiting_save = sent;
                ui_kit.toast.show(std.mem.sliceTo(&screen.assembly_note, 0));
                return;
            }
            if (screen.commit_later) return;
            if (screen.startTeamWork(.save, message)) {
                _ = std.fmt.bufPrintZ(&screen.assembly_note, "salvando…", .{}) catch {};
                _ = screen.team_work.job.start(TeamWork.run, .{&screen.team_work});
            } else screen.team_work.again = true;
            return;
        }
        _ = std.fmt.bufPrintZ(&screen.assembly_note, "salvo em {s}", .{path}) catch {};
        if (!ui_kit.system.in_browser and data_sources.Format.fromPath(path) == .aero) screen.askTeamProject(path);
    }

    /// depois de salvar um `.aero`: pergunta se ele vira um projeto da equipe ou continua como arquivo (a não ser
    /// que a pessoa já tenha marcado "não perguntar de novo" para este arquivo)
    fn askTeamProject(screen: *Screen, path: []const u8) void {
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        if (silencedAero(arena.allocator(), path)) return;
        screen.team_question_len = @min(path.len, screen.team_question.len);
        @memcpy(screen.team_question[0..screen.team_question_len], path[0..screen.team_question_len]);
        var question = ui_kit.popup.Popup.init(.question, "Projeto da equipe?", team_question_tag);
        question.addText(std.fs.path.basename(path));
        question.addCheck("não perguntar de novo para este arquivo", false);
        question.addButton("Continuar no .aero");
        question.addButton("Virar projeto");
        _ = ui_kit.popup.show(question);
    }

    /// a resposta de "Projeto da equipe?": vira projeto (a pasta nova, com o primeiro commit, e o aerosim passa a
    /// trabalhar nela) ou continua no arquivo; a caixa marcada guarda o arquivo na lista dos que não perguntam
    fn teamAnswer(screen: *Screen, answer: ui_kit.popup.Answer) void {
        const path = screen.team_question[0..screen.team_question_len];
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const memory = arena.allocator();
        if (answer.button == 0) {
            if (answer.checked) silenceAero(memory, path);
            return;
        }
        const project_folder = aircraft_model.project_folder;
        const home = if (std.c.getenv("HOME") orelse std.c.getenv("USERPROFILE")) |text| std.mem.span(text) else null;
        const chosen = if (std.c.getenv(project_folder.folder_env)) |text| std.mem.span(text) else null;
        const base = project_folder.defaultBase(memory, io(), home, chosen) catch return;
        const owner = if (std.c.getenv("USER") orelse std.c.getenv("USERNAME")) |text| std.mem.span(text) else "dono";
        const git = aircraft_model.versioning.findGit(memory, io(), std.process.executableDirPathAlloc(io(), memory) catch ".") catch "git";
        // o git roda num processo: precisa do Io do programa (o padrão não abre processos)
        const root = aircraft_model.versioning.importAero(memory, screen.io orelse io(), git, base, path, owner) catch |err| {
            var text: [200]u8 = undefined;
            return ui_kit.toast.show(if (err == error.PathAlreadyExists)
                std.fmt.bufPrint(&text, "já existe um projeto chamado {s}", .{std.fs.path.stem(path)}) catch "já existe esse projeto"
            else
                std.fmt.bufPrint(&text, "não virou projeto: {s}", .{@errorName(err)}) catch "não virou projeto");
        };
        silenceAero(memory, path); // o arquivo já virou projeto: não pergunta mais dele
        screen.openFile(root);
        _ = std.fmt.bufPrintZ(&screen.assembly_note, "virou o projeto da equipe {s}", .{root}) catch {};
    }

    /// o arquivo da lista dos `.aero` que não perguntam se viram projeto (um caminho por linha)
    fn silencedFile(memory: std.mem.Allocator) ![]const u8 {
        return std.fs.path.join(memory, &.{ try design.stages.projectsRoot(memory), "aero_sem_projeto.txt" });
    }

    fn silencedAero(memory: std.mem.Allocator, path: []const u8) bool {
        const file = silencedFile(memory) catch return false;
        const text = std.Io.Dir.cwd().readFileAlloc(io(), file, memory, .limited(1 << 20)) catch return false;
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| if (std.mem.eql(u8, std.mem.trim(u8, line, " \r"), path)) return true;
        return false;
    }

    fn silenceAero(memory: std.mem.Allocator, path: []const u8) void {
        if (silencedAero(memory, path)) return;
        const file = silencedFile(memory) catch return;
        const old = std.Io.Dir.cwd().readFileAlloc(io(), file, memory, .limited(1 << 20)) catch "";
        const text = std.fmt.allocPrint(memory, "{s}{s}\n", .{ old, path }) catch return;
        if (std.fs.path.dirname(file)) |parent| std.Io.Dir.cwd().createDirPath(io(), parent) catch {};
        std.Io.Dir.cwd().writeFile(io(), .{ .sub_path = file, .data = text }) catch {};
    }

    /// "Salvar" no navegador: o arquivo vai para o computador (a página pergunta onde gravar, ou baixa), sem passar
    /// pela pasta da memória da página. Sem avião aberto, vai o projeto das etapas com o avião que elas já montam
    fn saveToDevice(screen: *Screen) void {
        const folder = "/salvos";
        std.Io.Dir.cwd().createDirPath(io(), folder) catch {};
        var path_buffer: [512]u8 = undefined;
        // o nome é o do projeto (o arquivo de onde ele veio); um avião aberto sem projeto fica com o nome dele
        const project_stem = design.stages.projectFileStem(&screen.design_session);
        if (screen.assembly) |*opened| {
            const stem = project_stem orelse std.fs.path.stem(std.fs.path.basename(opened.path));
            const path = std.fmt.bufPrint(&path_buffer, "{s}/{s}.aero", .{ folder, if (stem.len > 0) stem else "aviao" }) catch return;
            return screen.save(path);
        }
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const bytes = (design.stages.projectDocument(&screen.design_session, arena.allocator()) catch null) orelse return ui_kit.toast.show("nada para salvar");
        const path = std.fmt.bufPrint(&path_buffer, "{s}/{s}.aero", .{ folder, project_stem orelse "projeto" }) catch return;
        std.Io.Dir.cwd().writeFile(io(), .{ .sub_path = path, .data = bytes }) catch |err| {
            var text: [160]u8 = undefined;
            return ui_kit.toast.show(std.fmt.bufPrint(&text, "não salvou: {s}", .{@errorName(err)}) catch "não salvou");
        };
        ui_kit.system.offerDownload(path);
    }

    /// os bytes a gravar em `path`: o `.aero` com a data de agora e a de criação do arquivo que já estava lá (ou do
    /// aberto, `source_path`); outra extensão grava o texto JSON como está
    fn aeroBytes(memory: std.mem.Allocator, path: []const u8, source_path: []const u8, json: []const u8, project: ?aircraft_model.aero_file.Part, variants: []const aircraft_model.aero_file.Part) ![]const u8 {
        const aero_file = aircraft_model.aero_file;
        if (data_sources.Format.fromPath(path) != .aero) return json;
        var created: []const u8 = "";
        // as outras partes do arquivo de origem vão junto; o projeto é o de agora (ou nenhum)
        var parts: std.ArrayList(aero_file.Part) = .empty;
        for ([_][]const u8{ path, source_path }, 0..) |candidate, k| {
            const bytes = std.Io.Dir.cwd().readFileAlloc(io(), candidate, memory, .limited(assembly_mod.max_file_bytes)) catch continue;
            if (created.len == 0) created = aero_file.createdOf(memory, bytes);
            if (k == 1 and aero_file.looksLike(bytes)) {
                var diagnosis: aircraft_model.aircraft.Diag = .{};
                if (aero_file.readDocument(memory, bytes, &diagnosis)) |document| {
                    for (document.parts) |item| if (!std.mem.eql(u8, item.name, aero_file.project_part) and !std.mem.startsWith(u8, item.name, variant_prefix) and !std.mem.eql(u8, item.name, load_store.part_name) and !std.mem.startsWith(u8, item.name, aircraft_model.delivery.folder ++ "/")) try parts.append(memory, item);
                } else |_| {}
            }
        }
        if (project) |part| try parts.append(memory, part);
        try parts.appendSlice(memory, variants);
        return aero_file.writeDocument(memory, json, .{ .program = "aerosim", .now = try aero_file.isoNow(memory, io()), .created = created }, parts.items);
    }

    /// abre o arquivo `path`: um `.aero` é o avião (Montagem); um `.json` é o avião antigo ou um projeto da sprint; um `.dat` ou uma polar vão
    /// para a etapa Perfis
    pub fn openFile(screen: *Screen, path: []const u8) void {
        screen.start_window.open = false; // um arquivo pedido (linha de comando, arrastado) passa na frente da tela de início
        if (screen.openTeamProject(path)) return;
        const format = data_sources.Format.fromPath(path);
        // a janela "Planilha…" aberta: a planilha escolhida (no aparelho ou arrastada) vai para ela
        if (format == .xlsx and screen.sheet_window.open) return screen.sheet_window.openPath(path);
        if (format == .xlsx) {
            var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            defer arena.deinit();
            const bytes = std.Io.Dir.cwd().readFileAlloc(io(), path, arena.allocator(), .limited(assembly_mod.max_file_bytes)) catch return screen.openAircraftFresh(path);
            if (data_sources.isProgramWorkbook(arena.allocator(), bytes)) return screen.openAircraftFresh(path);
            // uma planilha das equipes (por endereço de célula): pede o mapa que diz de qual célula sai cada campo
            screen.cellmap_workbook_len = @min(path.len, screen.cellmap_workbook.len);
            @memcpy(screen.cellmap_workbook[0..screen.cellmap_workbook_len], path[0..screen.cellmap_workbook_len]);
            screen.files.show("Mapa de células desta planilha (.json)", "data/mappings", &.{".json"});
            return;
        }
        if (format == .ini or format == .aero) return screen.openAircraftFresh(path);
        if (format == .json) {
            const bytes = std.Io.Dir.cwd().readFileAlloc(io(), path, std.heap.page_allocator, .limited(assembly_mod.max_file_bytes)) catch return screen.openAircraftFresh(path);
            defer std.heap.page_allocator.free(bytes);
            if (screen.cellmap_workbook_len > 0 and data_sources.cellmap.isMap(bytes)) return screen.importCellMap(bytes);
            if (design.stages.isProject(bytes)) return screen.openProject(path);
            return screen.openAircraftFresh(path);
        }
        const perfis = screen.findPage("perfis") orelse {
            const length = @min(path.len, screen.pending_file.len);
            @memcpy(screen.pending_file[0..length], path[0..length]);
            screen.pending_file_len = length;
            return;
        };
        perfis.act(if (std.mem.endsWith(u8, path, ".dat")) "dat" else "polar", path);
        screen.showPage(perfis);
    }

    /// um projeto da equipe (a pasta, a marca `aircraftsim.zon` ou o `.aero` de trabalho dela): abre o `.aero` de
    /// trabalho feito agora da pasta; devolve se `path` era um projeto
    fn openTeamProject(screen: *Screen, path: []const u8) bool {
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const memory = arena.allocator();
        const project_folder = aircraft_model.project_folder;
        const root = project_folder.projectRoot(memory, io(), path) orelse return false;
        const now = aircraft_model.aero_file.isoNow(memory, io()) catch "";
        var text: [200]u8 = undefined;
        if (ui_kit.system.in_browser and !(aircraft_model.web_github.unlock(memory, io(), root) catch false)) {
            ui_kit.toast.show("sem permissão: abra o projeto nos Projetos da equipe");
            return true;
        }
        // um projeto que ainda não tem avião (criado nos Projetos) ganha o de começo, com o nome dele, e o commit
        if (!project_folder.hasAircraft(io(), root)) {
            const marker = project_folder.openMarker(memory, io(), root) catch |err| {
                ui_kit.toast.show(std.fmt.bufPrint(&text, "não abriu o projeto '{s}': {s}", .{ std.fs.path.basename(root), @errorName(err) }) catch "não abriu o projeto");
                return true;
            };
            const bytes = project_folder.startingAero(memory, io(), if (marker.nome.len > 0) marker.nome else std.fs.path.basename(root)) catch return true;
            _ = project_folder.fromAero(memory, io(), bytes, root, marker) catch return true;
            const place = teamPlace(memory);
            if (!ui_kit.system.in_browser) _ = aircraft_model.versioning.commitChanges(memory, screen.io orelse io(), place.git, root, "Avião do projeto criado", &.{project_folder.aerosim_folder}) catch {};
        }
        const working = project_folder.openWorking(memory, io(), root, now) catch |err| {
            ui_kit.toast.show(std.fmt.bufPrint(&text, "não abriu o projeto '{s}': {s}", .{ std.fs.path.basename(root), @errorName(err) }) catch "não abriu o projeto");
            return true;
        };
        screen.openAircraftFresh(working);
        return true;
    }

    /// a página de uma análise ou etapa pelo nome
    fn findPage(screen: *Screen, name: []const u8) ?*Page {
        for (screen.areas) |area| for (area.pages) |maybe| if (maybe) |page| if (std.mem.eql(u8, page.name, name)) return page;
        return null;
    }

    /// leva a tela até a página `target`
    fn showPage(screen: *Screen, target: *Page) void {
        for (screen.areas, 0..) |*area, a| for (area.pages, 0..) |maybe, k| if (maybe == target) {
            screen.area = a;
            area.active = k;
        };
    }

    /// `variante:<nome>|<caminho>*=<fator>` (ou `=<valor>`): muda um número do avião montado (o caminho em pontos,
    /// como `surfaces.0.sections.2.chord`), o que abre uma variante nova com esse nome; depois volta ao avião montado
    fn scriptedVariant(screen: *Screen, text: []const u8) void {
        const bar = std.mem.indexOfScalar(u8, text, '|') orelse return;
        const variant_name = text[0..bar];
        const change = text[bar + 1 ..];
        const multiply = std.mem.indexOf(u8, change, "*=");
        const equal = std.mem.indexOfScalar(u8, change, '=') orelse return;
        const field_path = change[0 .. multiply orelse equal];
        const number = std.fmt.parseFloat(f64, change[equal + 1 ..]) catch return;
        const opened = &(screen.assembly orelse return);
        if (opened.document != .object) return;
        const root = if (opened.document.object.getPtr("aeronave")) |inner| inner else &opened.document;
        var node = root;
        var parts = std.mem.splitScalar(u8, field_path, '.');
        while (parts.next()) |part| {
            node = switch (node.*) {
                .object => |*object| object.getPtr(part) orelse return ui_kit.toast.show("variante: caminho não existe"),
                .array => |*array| blk: {
                    const index = std.fmt.parseInt(usize, part, 10) catch return;
                    if (index >= array.items.len) return ui_kit.toast.show("variante: índice fora da lista");
                    break :blk &array.items[index];
                },
                else => return ui_kit.toast.show("variante: caminho não existe"),
            };
        }
        const old_value: f64 = switch (node.*) {
            .float => |value| value,
            .integer => |value| @floatFromInt(value),
            else => return ui_kit.toast.show("variante: o campo não é número"),
        };
        node.* = .{ .float = if (multiply != null) old_value * number else number };
        screen.commitDocument(null);
        if (screen.variant_prompt.open) {
            screen.variant_prompt.open = false;
            screen.nameVariant(variant_name);
        }
        screen.selectAircraft(screen.variant_base);
    }

    /// um passo de "entregar_tudo": mostra a próxima análise que entrega, pede a rodada e, quando ela termina, entrega
    /// o resultado; no fim salva o avião (com as entregas) no arquivo pedido
    fn stepDeliverAll(screen: *Screen) void {
        const all = if (screen.deliver_all) |*value| value else return; // aponta para o pedido guardado, não para uma cópia
        const requirements = aircraft_model.delivery.requirements;
        while (all.step < requirements.len and requirements[all.step].delivers == null) all.step += 1;
        if (all.step >= requirements.len) {
            var path_buffer: [std.fs.max_path_bytes]u8 = undefined; // copiado: o `null` abaixo apaga o pedido
            const path = path_buffer[0..all.save_len];
            @memcpy(path, all.save_to[0..all.save_len]);
            screen.deliver_all = null;
            if (path.len > 0) screen.save(path);
            return;
        }
        const target = screen.findPage(requirements[all.step].analysis) orelse {
            all.step += 1;
            return;
        };
        if (!all.asked) {
            screen.showPage(target);
            target.command("rodar");
            all.asked = true;
            return;
        }
        if (screen.shown != target or target.settling()) return;
        if (target.summary.len > 0 or target.charts.len > 0) {
            target.deliver("rodada completa do exemplo");
        } else {
            var text: [120]u8 = undefined;
            ui_kit.toast.show(std.fmt.bufPrint(&text, "{s} não deu resultado: sem entrega", .{requirements[all.step].analysis}) catch "sem resultado");
        }
        all.step += 1;
        all.asked = false;
    }

    /// leva a tela até a Montagem
    fn showAssembly(screen: *Screen) void {
        for (screen.areas, 0..) |*area, a| for (area.pages, 0..) |maybe, k| if (maybe == null) {
            screen.area = a;
            area.active = k;
        };
        if (screen.areas.len == 0) screen.area = 1;
    }

    /// abre o avião em `path` (.json) na Montagem: a leitura e as peças saem numa thread; a tela segue desenhando e
    /// troca o avião quando ela acaba (`collectAircraft`)
    /// lê a planilha que esperava o mapa (`map_bytes`), partindo do avião aberto (ou do modelo do mapa, sem avião),
    /// grava o avião em `<pasta dos projetos>/importados/<planilha>.json` e o abre
    fn importCellMap(screen: *Screen, map_bytes: []const u8) void {
        const workbook_path = screen.cellmap_workbook[0..screen.cellmap_workbook_len];
        screen.cellmap_workbook_len = 0;
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const memory = arena.allocator();
        const fail = struct {
            fn note(target: *Screen, comptime format: []const u8, args: anytype) void {
                _ = std.fmt.bufPrintZ(&target.assembly_note, format, args) catch {};
            }
        }.note;
        const workbook = std.Io.Dir.cwd().readFileAlloc(io(), workbook_path, memory, .limited(assembly_mod.max_file_bytes)) catch return fail(screen, "não consegui ler a planilha", .{});
        const base = if (screen.assembly) |*opened| opened.source else data_sources.cellmap.baseTemplate(map_bytes) orelse templates.all[0].json;
        const result = data_sources.cellmap.read(memory, map_bytes, workbook, base) catch |err| return fail(screen, "o mapa não leu a planilha ({s})", .{@errorName(err)});
        const folder = std.fs.path.join(memory, &.{ design.stages.projectsRoot(memory) catch return, "importados" }) catch return;
        std.Io.Dir.cwd().createDirPath(io(), folder) catch return fail(screen, "não consegui criar {s}", .{folder});
        const target = std.fmt.allocPrint(memory, "{s}/{s}.aero", .{ folder, std.fs.path.stem(workbook_path) }) catch return;
        const aero = aeroBytes(memory, target, workbook_path, result.json, null, &.{}) catch return fail(screen, "não consegui montar {s}", .{target});
        std.Io.Dir.cwd().writeFile(io(), .{ .sub_path = target, .data = aero }) catch return fail(screen, "não consegui gravar {s}", .{target});
        screen.openAircraftFresh(target);
        if (result.warnings.len > 0) fail(screen, "planilha lida com {d} avisos; o primeiro: {s}", .{ result.warnings.len, result.warnings[0] });
    }

    /// abre o avião em `path` pedido pelo usuário (Abrir…, arrastar, outro projeto): ele fecha os outros aviões
    /// abertos e apaga os resultados de antes
    fn openAircraftFresh(screen: *Screen, path: []const u8) void {
        // uma coisa aberta por vez: o `.aero` traz o projeto dele (ou nenhum), e o projeto de antes fecha
        if (data_sources.Format.fromPath(path) == .aero) {
            design.stages.openDocument(&screen.design_session, io(), path) catch {};
        } else {
            design.stages.closeProject(&screen.design_session, io()) catch {};
        }
        screen.markStagesStale();
        screen.fresh_open = true;
        screen.openAircraft(path);
    }

    fn openAircraft(screen: *Screen, path: []const u8) void {
        if (screen.loader.running()) {
            _ = std.fmt.bufPrintZ(&screen.assembly_note, "ainda abrindo {s}...", .{std.fs.path.basename(screen.loading.pathText())}) catch {};
            return;
        }
        screen.loader.cancel();
        const copied = @min(path.len, screen.loading.path.len);
        @memcpy(screen.loading.path[0..copied], path[0..copied]);
        screen.loading.path_len = copied;
        _ = std.fmt.bufPrintZ(&screen.assembly_note, "abrindo {s}...", .{std.fs.path.basename(path)}) catch {};
        _ = screen.loader.start(Loading.work, .{&screen.loading});
        screen.collectAircraft();
    }

    /// no quadro em que a leitura acabou: troca o avião aberto e avisa as páginas (o Python abre o mesmo arquivo)
    fn collectAircraft(screen: *Screen) void {
        if (!screen.loader.finished()) return;
        const path = screen.loading.pathText();
        const loaded = screen.loading.result orelse {
            screen.fresh_open = false;
            _ = std.fmt.bufPrintZ(&screen.assembly_note, "não abriu '{s}': {s}", .{ std.fs.path.basename(path), screen.loading.reasonText() }) catch {};
            return;
        };
        screen.loading.result = null;
        screen.adoptAircraft(loaded);
        _ = std.fmt.bufPrintZ(&screen.assembly_note, "{s} · {d} peças · arraste outro avião para a janela para trocar · arraste para girar, roda para aproximar", .{ std.fs.path.basename(path), loaded.mesh.piece_count }) catch {};
    }

    /// troca o avião atual por `loaded`; aberto pelo usuário (`fresh_open`), fecha os outros e apaga os resultados
    fn adoptAircraft(screen: *Screen, loaded: assembly_mod.Assembly) void {
        screen.variant_prompt.open = false;
        // o projeto remontou o avião enquanto se olha uma variante: troca só o avião montado, e a variante fica
        if (!screen.fresh_open) if (screen.assembly) |*current| if (current.variant) {
            for (screen.fleet[0..screen.fleet_count]) |*slot| if (slot.*) |*base| if (!base.variant) {
                base.deinit();
                slot.* = loaded;
                screen.noteInUse();
                return;
            };
        };
        if (screen.assembly) |*old| old.deinit();
        screen.assembly = loaded;
        if (screen.fresh_open) {
            // abriu outro arquivo: os outros aviões e variantes abertos fecham, e os resultados de antes somem
            screen.fresh_open = false;
            for (screen.fleet[0..screen.fleet_count]) |*slot| if (slot.*) |*other| {
                other.deinit();
                slot.* = null;
            };
            screen.fleet_count = 1;
            screen.fleet_current = 0;
            screen.clearResults();
            screen.loadVariants();
        }
        if (screen.fleet_count == 0) screen.fleet_count = 1; // a remontagem do projeto troca o avião atual; os outros ficam
        screen.showSwitched();
    }

    /// as variantes guardadas no `.aero` aberto (as partes `variantes/`) entram na lista, depois do avião montado
    fn loadVariants(screen: *Screen) void {
        if (screen.workspace.tables(aircraft_model.delivery.Store)) |store| store.clear() else |_| {}
        const opened = &(screen.assembly orelse return);
        if (data_sources.Format.fromPath(opened.path) != .aero) return;
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const memory = arena.allocator();
        const bytes = std.Io.Dir.cwd().readFileAlloc(io(), opened.path, memory, .limited(assembly_mod.max_file_bytes)) catch return;
        var diagnosis: aircraft_model.aircraft.Diag = .{};
        const document = aircraft_model.aero_file.readDocument(memory, bytes, &diagnosis) catch return;
        // as entregas das áreas que vieram no arquivo
        if (screen.workspace.tables(aircraft_model.delivery.Store)) |store| store.restore(document.parts) catch {} else |_| {}
        for (document.parts) |item| {
            // o que Cargas e Estruturas guardaram com o avião
            if (std.mem.eql(u8, item.name, load_store.part_name)) {
                if (screen.workspace.tables(load_store.Store)) |store| load_store.restore(store, &opened.loaded.ac, item.data) else |_| {}
                continue;
            }
            if (!std.mem.startsWith(u8, item.name, variant_prefix) or screen.fleet_count >= max_fleet) continue;
            const json = zon_json.zonToJson(memory, item.data) catch continue;
            var variant = assembly_mod.fromBytes(std.heap.page_allocator, io(), opened.path, json, &diagnosis) catch continue;
            variant.variant = true;
            screen.fleet[screen.fleet_count] = variant;
            screen.fleet_count += 1;
        }
    }

    /// as partes que o "Salvar" põe no `.aero` além do avião e do projeto: as variantes, as entregas das áreas e o que
    /// Cargas e Estruturas dividem (`cargas.zon`, se tem algo)
    fn extraParts(screen: *Screen, memory: std.mem.Allocator) ![]const aircraft_model.aero_file.Part {
        var parts: std.ArrayList(aircraft_model.aero_file.Part) = .empty;
        try parts.appendSlice(memory, try screen.variantParts(memory));
        const deliveries = try screen.workspace.tables(aircraft_model.delivery.Store);
        try parts.appendSlice(memory, try deliveries.parts(memory));
        const store = try screen.workspace.tables(load_store.Store);
        if (store.cases().len + store.materials.count + store.components.count > 0)
            try parts.append(memory, .{ .name = load_store.part_name, .data = try load_store.save(store, memory) });
        return parts.items;
    }

    /// as variantes abertas como partes do `.aero` ("Salvar" leva o avião montado e todas as variantes juntos)
    fn variantParts(screen: *Screen, memory: std.mem.Allocator) ![]const aircraft_model.aero_file.Part {
        var parts: std.ArrayList(aircraft_model.aero_file.Part) = .empty;
        for (0..screen.fleet_count) |k| {
            const entry: ?*const assembly_mod.Assembly = if (k == screen.fleet_current) (if (screen.assembly) |*current| current else null) else if (screen.fleet[k]) |*other| other else null;
            const plane = entry orelse continue;
            if (!plane.variant) continue;
            try parts.append(memory, .{ .name = try std.fmt.allocPrint(memory, "{s}{d:0>2}.zon", .{ variant_prefix, parts.items.len + 1 }), .data = try zon_json.jsonToZon(memory, plane.source) });
        }
        return parts.items;
    }

    /// o texto do avião montado (o que não é variante) da lista; nulo: só há variantes abertas
    fn baseSource(screen: *Screen) ?[]const u8 {
        if (screen.assembly) |*current| if (!current.variant) return current.source;
        for (screen.fleet[0..screen.fleet_count]) |*slot| if (slot.*) |*base| if (!base.variant) return base.source;
        return null;
    }

    /// "Novo": um avião novo, do modelo padrão, no lugar de tudo o que estava aberto ("Salvar" pede onde gravar)
    /// "Novo": fecha tudo (o avião, as variantes, o projeto e os resultados) e começa um projeto vazio; no PC a
    /// janela do sistema pergunta onde gravar, como na tela de início
    fn newProject(screen: *Screen) void {
        screen.closeEverything();
        if (ui_kit.system.in_browser or ui_kit.system.process_io == null) {
            design.stages.closeProject(&screen.design_session, io()) catch {};
            _ = std.fmt.bufPrintZ(&screen.assembly_note, "projeto novo, vazio · Salvar escolhe onde gravar", .{}) catch {};
            return;
        }
        screen.askProjectName();
    }

    /// nada aberto: sem avião, sem variantes, sem resultados, e as etapas pedem a página de novo
    fn closeEverything(screen: *Screen) void {
        screen.variant_prompt.open = false;
        if (screen.assembly) |*old| old.deinit();
        screen.assembly = null;
        for (screen.fleet[0..screen.fleet_count]) |*slot| if (slot.*) |*other| {
            other.deinit();
            slot.* = null;
        };
        screen.fleet_count = 0;
        screen.fleet_current = 0;
        if (screen.assembly_panel) |*old| old.deinit();
        screen.assembly_panel = null;
        if (screen.assembly_editor) |*editor| editor.stopImport();
        screen.assembly_editor = null;
        screen.assembly_drag = null;
        for (screen.areas) |area| for (area.pages) |maybe| if (maybe) |page| page.setAircraftPath(null);
        if (screen.workspace.tables(aircraft_model.delivery.Store)) |store| store.clear() else |_| {}
        screen.clearResults();
        design.stages.closeProject(&screen.design_session, io()) catch {};
        screen.markStagesStale();
        screen.noteInUse();
    }

    /// depois de trocar o avião atual (abrir, variante, troca, fechar): o resumo, a lista e o editor são do novo, e as
    /// páginas passam a usar o arquivo dele
    fn showSwitched(screen: *Screen) void {
        const opened = &(screen.assembly orelse return);
        if (screen.assembly_panel) |*old| old.deinit();
        screen.assembly_panel = AssemblyPanel.build(&opened.loaded.ac) catch null;
        if (screen.assembly_editor == null) screen.assembly_editor = .{};
        const editor = &screen.assembly_editor.?;
        editor.stopImport();
        editor.selected = 0;
        editor.form.area = .{};
        editor.rebuild(&opened.loaded.ac) catch {};
        screen.assembly_drag = null;
        screen.shareAircraft();
    }

    /// as páginas passam a usar o avião atual da Montagem como ele está na tela (edições não salvas e variante)
    fn shareAircraft(screen: *Screen) void {
        const opened = &(screen.assembly orelse return);
        for (screen.areas) |area| for (area.pages) |maybe| if (maybe) |page| page.setAircraft(opened.path, opened.source);
        screen.noteInUse();
    }

    /// o arquivo aberto mudou: as etapas e a janela das condições pedem a página de novo (o projeto é outro)
    fn markStagesStale(screen: *Screen) void {
        for (screen.areas) |area| for (area.pages) |maybe| if (maybe) |page| if (page.kind == .stage) page.markStale();
        screen.requirements.markStale();
    }

    /// apaga os resultados das análises (abriu outro avião ou projeto)
    fn clearResults(screen: *Screen) void {
        for (screen.areas) |area| for (area.pages) |maybe| if (maybe) |page| page.clearResult();
    }

    /// a linha de cima diz com que avião as análises rodam (e qual variante) e qual projeto as etapas mostram
    fn noteInUse(screen: *Screen) void {
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const project = design.stages.projectName(&screen.design_session, arena.allocator());
        const opened = &(screen.assembly orelse {
            screen.in_use_name[0] = 0;
            _ = (if (project.len > 0) std.fmt.bufPrintZ(&screen.in_use, "projeto: {s} · sem avião", .{project}) else std.fmt.bufPrintZ(&screen.in_use, "nada aberto", .{})) catch {};
            return;
        });
        _ = std.fmt.bufPrintZ(&screen.in_use_name, "{s}", .{opened.loaded.ac.name}) catch {};
        const team_root = aircraft_model.project_folder.rootOfWorking(opened.path);
        var branch_memory: [512]u8 = undefined;
        var branch_fixed = std.heap.FixedBufferAllocator.init(&branch_memory);
        _ = (if (team_root) |root|
            std.fmt.bufPrintZ(&screen.in_use, "projeto da equipe: {s} · {s}", .{ std.fs.path.basename(root), aircraft_model.project_folder.currentBranch(branch_fixed.allocator(), io(), root) orelse "main" })
        else if (project.len > 0)
            std.fmt.bufPrintZ(&screen.in_use, "projeto: {s}", .{project})
        else
            std.fmt.bufPrintZ(&screen.in_use, "sem projeto", .{})) catch {};
    }

    /// passa para o avião aberto `index` (a barra "Anterior", "Próximo"); o atual fica guardado como está
    fn selectAircraft(screen: *Screen, index: usize) void {
        if (index >= screen.fleet_count or index == screen.fleet_current or screen.assembly == null) return;
        screen.fleet[screen.fleet_current] = screen.assembly;
        screen.assembly = screen.fleet[index];
        screen.fleet[index] = null;
        screen.fleet_current = index;
        screen.showSwitched();
        screen.fleetNote("aberto");
    }

    /// o avião `json` (o Salvar de uma etapa) vira uma variante nova do avião aberto e a janela pede o nome dela
    fn variantFrom(screen: *Screen, json: []const u8) void {
        const opened = &(screen.assembly orelse return);
        if (screen.fleet_count >= max_fleet) {
            _ = std.fmt.bufPrintZ(&screen.assembly_note, "já há {d} aviões abertos; feche um antes", .{max_fleet}) catch {};
            return;
        }
        var diagnosis: assembly_mod.Diagnosis = .{};
        var copy = assembly_mod.fromBytes(std.heap.page_allocator, io(), opened.path, json, &diagnosis) catch |err| {
            _ = std.fmt.bufPrintZ(&screen.assembly_note, "a variante não abriu: {s}", .{if (diagnosis.len > 0) diagnosis.text() else @errorName(err)}) catch {};
            return;
        };
        copy.variant = true;
        screen.variant_base = screen.fleet_current;
        screen.fleet[screen.fleet_current] = screen.assembly;
        screen.assembly = copy;
        screen.fleet_current = screen.fleet_count;
        screen.fleet_count += 1;
        var name_buffer: [64]u8 = undefined;
        const suggestion = std.fmt.bufPrint(&name_buffer, "variante {d}", .{screen.fleet_count - 1}) catch "variante";
        screen.variant_prompt.show("Nova variante", "nome", suggestion);
    }

    /// "+ Variante": uma cópia do avião atual, com as edições dele, para variar a partir dele, e passa para ela
    fn addVariant(screen: *Screen) void {
        const opened = &(screen.assembly orelse return);
        if (screen.team_work.job.active and screen.teamRoot() != null) return;
        if (screen.fleet_count >= max_fleet) {
            _ = std.fmt.bufPrintZ(&screen.assembly_note, "já há {d} aviões abertos; feche um antes", .{max_fleet}) catch {};
            return;
        }
        var diagnosis: assembly_mod.Diagnosis = .{};
        const copy = assembly_mod.fromBytes(std.heap.page_allocator, io(), opened.path, opened.source, &diagnosis) catch |err| {
            _ = std.fmt.bufPrintZ(&screen.assembly_note, "a variante não abriu: {s}", .{if (diagnosis.len > 0) diagnosis.text() else @errorName(err)}) catch {};
            return;
        };
        var name_buffer: [160]u8 = undefined;
        const name = std.fmt.bufPrint(&name_buffer, "{s} (variante {d})", .{ opened.loaded.ac.name, screen.fleet_count + 1 }) catch opened.loaded.ac.name;
        screen.variant_base = screen.fleet_current;
        screen.fleet[screen.fleet_current] = screen.assembly;
        screen.assembly = copy;
        screen.fleet_current = screen.fleet_count;
        screen.fleet_count += 1;
        const fresh = &screen.assembly.?;
        fresh.variant = true;
        if (!ui_kit.system.in_browser and !screen.roomActive() and screen.teamRoot() != null) {
            screen.showSwitched();
            return screen.variant_prompt.show("Nova variante", "nome", "");
        }
        config_tab.rename(fresh.document_arena.allocator(), &fresh.document, name) catch {};
        screen.showSwitched();
        screen.commitDocument(null);
        screen.fleetNote("variante nova");
    }

    /// "Fechar": fecha o avião atual e passa para o vizinho (o último que sobra não fecha)
    fn closeAircraft(screen: *Screen) void {
        if (screen.fleet_count <= 1) return;
        if (screen.assembly) |*old| old.deinit();
        const removed = screen.fleet_current;
        for (removed..screen.fleet_count - 1) |slot| screen.fleet[slot] = screen.fleet[slot + 1];
        screen.fleet_count -= 1;
        screen.fleet[screen.fleet_count] = null;
        screen.fleet_current = @min(removed, screen.fleet_count - 1);
        screen.assembly = screen.fleet[screen.fleet_current];
        screen.fleet[screen.fleet_current] = null;
        screen.showSwitched();
        screen.fleetNote("aberto");
    }

    /// a nota embaixo do 3D: qual avião é este entre os abertos
    fn fleetNote(screen: *Screen, what: []const u8) void {
        const opened = &(screen.assembly orelse return);
        _ = std.fmt.bufPrintZ(&screen.assembly_note, "{s}: {s} ({d} de {d}) · {d} peças", .{ what, opened.loaded.ac.name, screen.fleet_current + 1, screen.fleet_count, opened.mesh.piece_count }) catch {};
    }

    /// monta as áreas na primeira vez, da tabela em Zig (`manager.layout`): nada vem do Python
    fn collectLayout(screen: *Screen) void {
        if (screen.areas.len > 0) return;
        screen.buildAreas() catch {
            _ = std.fmt.bufPrintZ(&screen.message, "sem memória para as abas", .{}) catch {};
        };
    }

    /// a análise em Zig entra como subaba nova nesta área (é da área e nenhuma subaba da tabela tem o nome dela)
    fn appended(simulation: *const manager.Simulation, area: manager.Area) bool {
        if (!std.mem.eql(u8, simulation.area, area.title)) return false;
        for (area.tabs) |tab| if (std.mem.eql(u8, tab.name, simulation.name)) return false;
        return true;
    }

    /// uma página nova (`null` é a Montagem)
    fn newPage(screen: *Screen, tab: manager.Tab, path: []const u8, grids_beside: bool) !?*Page {
        if (tab.kind == .assembly) return null;
        const page = try std.heap.page_allocator.create(Page);
        const in_zig = if (tab.kind == .simulation) manager.find(tab.name) else null;
        page.* = .{
            .kind = switch (tab.kind) {
                .simulation => .simulation,
                .stage => .stage,
                else => .todo,
            },
            .name = tab.name,
            .title = tab.title,
            .bridge = &screen.bridge,
            .workspace = &screen.workspace,
            .session = &screen.design_session,
            .analysis = in_zig, // já portada para o Zig: roda sem o Python
            .grids_beside = grids_beside,
        };
        page.setAircraftPath(path);
        page.stale = false;
        return page;
    }

    /// as áreas e as páginas a partir de `manager.layout`, com as análises em Zig que não estão nela no fim da área
    fn buildAreas(screen: *Screen) !void {
        const memory = screen.layout_memory.allocator();
        const areas = try memory.alloc(Area, manager.layout.len);
        const labels = try memory.alloc([:0]const u8, manager.layout.len);
        const path = if (screen.assembly) |*opened| opened.path else "";
        for (manager.layout, 0..) |area, a| {
            var zig_analyses: usize = 0;
            for (&manager.all) |*simulation| zig_analyses += @intFromBool(appended(simulation, area));
            const tab_labels = try memory.alloc([:0]const u8, area.tabs.len + zig_analyses);
            const pages = try memory.alloc(?*Page, area.tabs.len + zig_analyses);
            for (area.tabs, 0..) |tab, k| {
                tab_labels[k] = tab.title;
                pages[k] = try screen.newPage(tab, path, tab.grids_beside);
            }
            var slot = area.tabs.len;
            for (&manager.all) |*simulation| if (appended(simulation, area)) {
                tab_labels[slot] = simulation.title;
                pages[slot] = try screen.newPage(.{ .title = simulation.title, .kind = .simulation, .name = simulation.name }, path, true);
                slot += 1;
            };
            labels[a] = area.title;
            areas[a] = .{ .title = area.title, .single = area.single, .labels = tab_labels, .pages = pages };
        }
        screen.areas = areas;
        screen.area_labels = labels;
        screen.area = @min(screen.area, areas.len - 1);
        // o padrão é a Aerodinâmica → Analisar, como a aba que o aerosim em Zig abria antes
        if (screen.pending_tab == null) for (areas, 0..) |*area, a| if (std.mem.eql(u8, area.title, "Aerodinâmica")) {
            screen.area = a;
            area.active = area.pages.len - 1;
        };
        if (screen.pending_tab) |index| {
            var count: usize = 0;
            for (areas, 0..) |*area, a| for (area.pages, 0..) |_, k| {
                if (count == index) {
                    screen.area = a;
                    area.active = k;
                }
                count += 1;
            };
            screen.pending_tab = null;
        }
        // acao=montagem:... (prints): os comandos só rodam com a Montagem na tela
        if (screen.pending_assembly_len > 0 and screen.assembly != null and screen.areas.len > 0) screen.showAssembly();
        if (screen.pending_file_len > 0) {
            const length = screen.pending_file_len;
            screen.pending_file_len = 0;
            screen.openFile(screen.pending_file[0..length]);
        }
    }

    /// desenha a tela inteira e trata o mouse
    pub fn draw(screen: *Screen, ui: *widgets.Ui, width: f32, height: f32) void {
        rl.clearBackground(theme.colors.background);
        if (ui_kit.system.in_browser) {
            screen.keepInBrowser();
            screen.followSave();
        } else screen.pollTeamWork();
        screen.collectAircraft();
        screen.collectLayout();
        if (comptime room_panel.available) screen.roomTick();
        if (screen.pending_export and screen.assembly != null) {
            screen.pending_export = false;
            screen.previewSheets();
        }
        if (rl.isFileDropped()) {
            const dropped = rl.loadDroppedFiles();
            defer rl.unloadDroppedFiles(dropped);
            for (0..dropped.count) |k| {
                const path = std.mem.sliceTo(dropped.paths[k], 0);
                screen.openFile(path);
                if (data_sources.Format.fromPath(path) != null) screen.showAssembly();
            }
        }
        if (ui_kit.undo.pressed()) screen.undo();
        // a página aberta
        const page: ?*Page = if (screen.areas.len > 0) screen.areas[screen.area].pages[screen.areas[screen.area].active] else null;
        const single = screen.areas.len == 0 or screen.areas[screen.area].single;
        // a janela estreita (um celular em pé): cabeçalho curto, as subabas em fichas e as áreas na barra de baixo
        const phone = ui_kit.phone.isPhone(width);
        if (!phone) screen.more_open = false;
        const top = if (phone) ui_kit.phone.header_height + (if (single) @as(f32, 0) else ui_kit.phone.chips_height) else widgets.header_height + 38 + (if (single) @as(f32, 0) else 32);
        const bottom: f32 = if (phone) ui_kit.phone.bar_height else 0;
        // com uma janela aberta (seletor de arquivo, pergunta, condições), a tela de baixo não recebe o clique nem a roda
        const page_modal = if (page) |p| p.modalOpen() else false;
        // "Exportar → Dados em Excel" dos gráficos e tabelas: a prévia monta a planilha antes de gravar
        ui.exporter = screen.sheet_preview.exporter(); // o Excel do botão direito abre a prévia desta janela
        const modal = screen.start_window.open or screen.project_prompt.open or screen.save_prompt.open or screen.files.open or screen.requirements_open or screen.sheet_window.open or screen.sheet_preview.open or screen.variant_prompt.open or screen.team_work.blocks() or page_modal or screen.room_window.open or ui_kit.popup.active();
        const wheel = ui.wheel;
        if (modal) {
            ui.click_taken = true;
            ui.wheel = 0;
        }
        const content: rl.Rectangle = .{ .x = 0, .y = top, .width = width, .height = height - top - bottom };
        // a lista do "Mais" aberta fica por cima da página: a página não recebe o toque
        if (screen.more_open and !modal) {
            ui.click_taken = true;
            ui.wheel = 0;
        }
        screen.stepDeliverAll();
        if (page) |p| {
            p.process_io = screen.io;
            p.phone = phone;
            if (screen.shown != p) {
                if (screen.shown != null) p.markStale(); // outra página pode ter mudado o projeto
                screen.shown = p;
            }
            if (screen.pending_run) {
                p.command("rodar");
                screen.pending_run = false;
            }
            if (screen.pending_stage_len > 0) {
                p.command(screen.pending_stage[0..screen.pending_stage_len]);
                screen.pending_stage_len = 0;
            }
            if (screen.scroll > 0) {
                p.scroll_to = screen.scroll;
                screen.scroll = 0;
            }
            p.draw(ui, content);
            if (p.wants_new_project) {
                p.wants_new_project = false;
                screen.askProjectName();
            }
            if (p.wants_requirements) {
                p.wants_requirements = false;
                screen.requirements_open = true;
                screen.requirements.stale = true;
            }
            if (p.takeReloaded()) |path| screen.openAircraft(path);
            if (p.takeVariant()) |json| {
                defer std.heap.page_allocator.free(json);
                screen.variantFrom(json);
            }
            if (p.takeOpened()) |path| {
                screen.openAircraft(path);
                if (screen.findPage(p.goTo())) |target| screen.showPage(target) else screen.showAssembly();
            }
        } else if (screen.areas.len == 0 and screen.area == 0) {
            screen.drawWaiting(ui, content);
        } else {
            screen.shown = null;
            screen.drawAssembly(ui, content);
        }
        // acao=desfazer (prints): um Ctrl+Z quando o que estava pendente acabou
        if (screen.pending_undo > 0 and screen.pending_stage_len == 0 and screen.pending_assembly_len == 0 and screen.pending_tab == null and !(if (page) |p| p.settling() else false)) {
            screen.pending_undo -= 1;
            screen.undo();
        }
        if (screen.more_open and !modal) {
            ui.click_taken = false;
            ui.wheel = wheel;
        }
        if (phone) {
            var marks: [16]ui_kit.phone.Mark = undefined;
            const marked = areaMarks(screen.area_labels, &marks);
            if (screen.more_open and !modal) _ = ui_kit.phone.moreMenu(ui, content, screen.area_labels, marked, &screen.area, &screen.more_open);
            if (ui_kit.phone.header(ui, width, "AeroSim", &.{ "Novo", "Abrir", "Salvar" })) |button| {
                // no navegador do celular, "Abrir" pega o arquivo do aparelho (a página esconde a barra dela)
                switch (button) {
                    0 => screen.command("novo"),
                    1 => if (!ui_kit.system.pickFromDevice()) screen.command("abrir"),
                    else => screen.command("salvar"),
                }
            }
            if (!single) {
                const area = &screen.areas[screen.area];
                const tint = if (screen.area < marked.len) marked[screen.area].color else theme.colors.accent;
                _ = screen.area_chips.draw(ui, .{ .x = 0, .y = ui_kit.phone.header_height, .width = width, .height = ui_kit.phone.chips_height }, area.labels, &area.active, tint);
            }
            _ = ui_kit.phone.bottomBar(ui, .{ .x = 0, .y = height - bottom, .width = width, .height = bottom }, screen.area_labels, marked, &screen.area, &screen.more_open);
        } else {
            // no navegador, "Sala…" só aparece na página servida pelo aerosim que abriu a sala (o endereço traz o nome)
            var page_room: [96]u8 = undefined;
            const header_buttons: []const [:0]const u8 = if (comptime !ui_kit.system.in_browser)
                (if (screen.teamRoot() != null) &.{ "Novo", "Abrir…", "Salvar", "Sala…", "Importar .aero…" } else &.{ "Novo", "Abrir…", "Salvar", "Sala…" })
            else if (room_panel.pageRoomName(&page_room) != null)
                &.{ "Novo", "Abrir…", "Salvar", "Sala…", "Início" }
            else
                &.{ "Novo", "Abrir…", "Salvar", "Início" };
            if (widgets.header(ui, width, "AeroSim", header_buttons, std.mem.sliceTo(&screen.in_use_name, 0), std.mem.sliceTo(&screen.in_use, 0))) |button| {
                // no navegador, "Abrir" pega o arquivo do computador (o seletor do sistema), não a pasta da página
                switch (button) {
                    0 => screen.command("novo"),
                    1 => if (!ui_kit.system.pickFromDevice()) screen.command("abrir"),
                    2 => screen.command("salvar"),
                    else => if (std.mem.eql(u8, header_buttons[button], "Início")) ui_kit.system.goHome() else if (std.mem.eql(u8, header_buttons[button], "Importar .aero…")) screen.command("importar") else {
                        screen.room_window.open = true;
                        if (comptime !room_panel.in_page) if (screen.room_window.session()) |session| session.find(io()) catch {};
                    },
                }
            }
            _ = widgets.tabBar(ui, .{ .x = 0, .y = widgets.header_height, .width = width, .height = 38 }, screen.area_labels, &screen.area, 14);
            if (!single) {
                const area = &screen.areas[screen.area];
                _ = widgets.tabBar(ui, .{ .x = 0, .y = widgets.header_height + 38, .width = width, .height = 32 }, area.labels, &area.active, 13);
            }
            // "Planilha…": trazer dados de uma planilha para esta área (na Montagem não tem)
            if (screen.areas.len > 0 and !std.mem.eql(u8, screen.areas[screen.area].title, "Montagem")) {
                const row_y = widgets.header_height + (if (single) @as(f32, 0) else 38);
                const row_height: f32 = if (single) 38 else 32;
                if (ui_kit.dialogs.button(ui, .{ .x = width - 128, .y = row_y + 4, .width = 116, .height = row_height - 8 }, "Planilha…")) screen.openSheetWindow();
                // "Exportar…" (nas áreas que têm planilha da equipe): simula e gera a planilha daquela área
                if (exportable(screen.areas[screen.area].title) and ui_kit.dialogs.button(ui, .{ .x = width - 252, .y = row_y + 4, .width = 116, .height = row_height - 8 }, "Exportar…")) screen.command("exportar");
            }
        }
        if (modal) {
            ui.click_taken = false;
            ui.wheel = wheel;
            const whole: rl.Rectangle = .{ .x = 0, .y = 0, .width = width, .height = height };
            if (page) |p| p.drawModal(ui, whole);
            if (screen.start_window.draw(ui, "AeroSim", width, height)) |choice| screen.startChoice(choice);
            if (screen.save_prompt.open) {
                if (screen.save_prompt.draw(ui, whole)) |typed| {
                    var message: [512]u8 = undefined;
                    @memcpy(message[0..typed.len], typed);
                    screen.saveInProject(message[0..typed.len]);
                }
            }
            if (screen.project_prompt.open) {
                if (screen.project_prompt.draw(ui, whole)) |typed| {
                    var name: [512]u8 = undefined;
                    const trimmed = std.mem.trim(u8, typed, " ");
                    @memcpy(name[0..trimmed.len], trimmed);
                    screen.createTeamProject(name[0..trimmed.len]);
                }
            }
            if (screen.requirements_open) screen.drawRequirements(ui, whole);
            if (screen.areas.len > 0) screen.sheet_window.follow(screen.areas[screen.area].title);
            screen.sheet_window.draw(ui, whole);
            screen.sheet_preview.draw(ui, whole);
            if (screen.sheet_window.wants_aircraft) {
                screen.sheet_window.wants_aircraft = false;
                screen.usePolynomial();
            }
            if (screen.variant_prompt.open) {
                if (screen.variant_prompt.draw(ui, whole)) |typed| screen.nameVariant(typed) else if (!screen.variant_prompt.open) screen.dropVariant();
            }
            if (screen.team_work.blocks()) {
                rl.drawRectangleRec(whole, .{ .r = 20, .g = 30, .b = 50, .a = 90 });
                const caption: [:0]const u8 = if (screen.team_work.kind == .branch) "Criando a variante…" else "Abrindo a variante…";
                const caption_width = theme.textWidth(ui.fonts.bold, caption, 18);
                const box: rl.Rectangle = .{ .x = whole.x + (whole.width - caption_width - 60) / 2, .y = whole.y + whole.height * 0.4, .width = caption_width + 60, .height = 60 };
                widgets.rounded(box, 8, theme.colors.field);
                widgets.roundedLines(box, 8, theme.colors.line);
                theme.text(ui.fonts.bold, caption, box.x + 30, box.y + 21, 18, theme.colors.ink);
                ui.click_taken = true;
            }
            // a janela da sala e, por cima dela, o popup da vez (com um popup aberto a janela de baixo não recebe o clique)
            const popup_open = ui_kit.popup.active();
            const clicked_before = ui.clicked;
            if (popup_open) ui.clicked = false;
            if (comptime room_panel.available) {
                if (screen.room_window.draw(ui, whole)) |action| screen.roomAction(action);
            }
            ui.clicked = clicked_before;
            if (popup_open) {
                ui.click_taken = false;
                if (ui_kit.popup.draw(ui, whole)) |answer| {
                    if (answer.tag == team_question_tag) screen.teamAnswer(answer) else screen.roomAnswer(answer);
                }
            }
            const saving = screen.files.saving;
            if (screen.files.draw(ui, whole)) |path| {
                if (saving) screen.save(path) else if (screen.importing_into_project) {
                    screen.importing_into_project = false;
                    screen.importIntoProject(path);
                } else if (screen.importing_file) {
                    screen.importing_file = false;
                    screen.startImport(path);
                } else {
                    screen.openFile(path);
                    screen.showAssembly();
                }
            }
        }
    }

    /// "Condições e restrições…": a etapa "requisitos" numa janela por cima; ao fechar, as etapas refazem a conta
    fn drawRequirements(screen: *Screen, ui: *widgets.Ui, whole: rl.Rectangle) void {
        rl.drawRectangleRec(whole, .{ .r = 20, .g = 30, .b = 50, .a = 90 });
        const margin: f32 = if (ui_kit.phone.isPhone(whole.width)) 6 else 60;
        const box: rl.Rectangle = .{ .x = whole.x + margin, .y = whole.y + margin * 5 / 6, .width = whole.width - 2 * margin, .height = whole.height - margin * 5 / 3 };
        _ = widgets.card(ui, box, "Condições, restrições e variáveis de projeto");
        screen.requirements.process_io = screen.io;
        screen.requirements.draw(ui, .{ .x = box.x + 4, .y = box.y + 40, .width = box.width - 8, .height = box.height - 90 });
        const close: rl.Rectangle = .{ .x = box.x + box.width - 140, .y = box.y + box.height - 44, .width = 120, .height = 32 };
        if (widgets.primaryButton(ui, close, "Fechar", true) or rl.isKeyPressed(.escape)) {
            screen.requirements_open = false;
            for (screen.areas) |area| for (area.pages) |maybe| if (maybe) |p| if (p.kind == .stage) p.markStale();
        }
        ui.click_taken = true;
        ui.wheel = 0;
    }

    /// antes de as abas chegarem do Python
    fn drawWaiting(screen: *Screen, ui: *widgets.Ui, rect: rl.Rectangle) void {
        const box: rl.Rectangle = .{ .x = rect.x + 40, .y = rect.y + 40, .width = @min(rect.width - 80, 720), .height = 150 };
        const inner = widgets.labeledCard(ui, box, "As abas vêm do Python");
        _ = widgets.paragraph(ui.fonts.regular, std.mem.sliceTo(&screen.message, 0), inner.x, inner.y + 10, inner.width, 15, theme.colors.label);
    }

    /// a Montagem: à esquerda o resumo do avião (massa e CG, dimensões, aerodinâmica...), à direita o avião aberto em
    /// 3D, todas as peças nas cores da GUI, com o chão e os eixos do corpo
    fn drawAssembly(screen: *Screen, ui: *widgets.Ui, rect: rl.Rectangle) void {
        // à esquerda a lista de componentes e o resumo embaixo; à direita o editor da peça; no meio o 3D
        const side_width: f32 = if (screen.assembly_panel != null) @min(460, rect.width * 0.3) else 0;
        const editor_width: f32 = if (screen.assembly_editor != null and screen.assembly != null) @min(400, rect.width * 0.26) else 0;
        const phone = ui_kit.phone.isPhone(rect.width);
        if (screen.pending_assembly_len > 0 and screen.assembly != null and screen.assembly_editor != null) screen.runPendingAssembly();
        if (screen.assembly_editor) |*editor| if (screen.assembly) |*opened| if (editor.want_rebuild) {
            editor.want_rebuild = false;
            editor.rebuild(&opened.loaded.ac) catch {};
        };
        if (phone) return screen.drawAssemblyPhone(ui, rect);
        const list_height = screen.drawAssemblySide(ui, rect, side_width) orelse return;
        if (screen.assembly_panel) |*shown| shown.draw(ui, &screen.assembly_scroll, .{ .x = rect.x + 12, .y = rect.y + 12 + list_height, .width = side_width - 6, .height = rect.height - 24 - list_height });
        if (editor_width > 0) screen.drawAssemblyEditor(ui, .{ .x = rect.x + rect.width - 12 - editor_width + 6, .y = rect.y + 12, .width = editor_width - 6, .height = rect.height - 24 });
        var card_rect: rl.Rectangle = .{ .x = rect.x + 12 + side_width, .y = rect.y + 12, .width = rect.width - 24 - side_width - editor_width, .height = rect.height - 24 };
        // embaixo do 3D, a régua do CG (na vista da caixa o avião está desmontado: não há CG para mostrar)
        if (screen.assembly_panel) |shown| if (shown.ruler) |ruler| if (screen.assembly_angle != .box) {
            card_rect.height -= ui_kit.ruler.height + 10;
            ui_kit.ruler.draw(ui, .{ .x = card_rect.x, .y = card_rect.y + card_rect.height + 10, .width = card_rect.width, .height = ui_kit.ruler.height }, ruler);
        };
        screen.drawAssemblyView(ui, card_rect, false);
    }

    /// a coluna da esquerda da Montagem: os aviões abertos, o vento, a lista das peças e os botões; devolve a altura
    /// usada (nulo: trocou de avião, o resto do quadro não vale)
    fn drawAssemblySide(screen: *Screen, ui: *widgets.Ui, rect: rl.Rectangle, side_width: f32) ?f32 {
        var list_height: f32 = 0;
        if (screen.assembly_editor) |*editor| if (screen.assembly) |*opened| {
            // os aviões abertos (a barra das variantes do Python): qual é este, trocar, uma variante nova e fechar
            var fleet_buffer: [200]u8 = undefined;
            theme.text(ui.fonts.bold, if (screen.fleet_count > 1) "Variantes (clique para ver)" else widgets.format(&fleet_buffer, "Avião: {s}", .{opened.loaded.ac.name}), rect.x + 16, rect.y + 12, 15, theme.colors.ink);
            // a lista do avião montado e das variantes dele: clicar mostra a escolhida (e as análises passam a usá-la)
            var variants_height: f32 = 0;
            if (screen.fleet_count > 1) {
                var labels: [max_fleet][:0]const u8 = undefined;
                var label_buffers: [max_fleet][168]u8 = undefined;
                for (0..screen.fleet_count) |k| {
                    const entry: ?*const assembly_mod.Assembly = if (k == screen.fleet_current) opened else if (screen.fleet[k]) |*other| other else null;
                    labels[k] = if (entry) |plane| widgets.format(&label_buffers[k], "{s}{s}", .{ plane.loaded.ac.name, if (plane.variant) "" else "  (montado)" }) else "";
                }
                variants_height = @min(@as(f32, @floatFromInt(screen.fleet_count)), 4) * ui_kit.menus.ItemList.line_height + 6;
                if (screen.variant_list.draw(ui, .{ .x = rect.x + 12, .y = rect.y + 34, .width = side_width - 6, .height = variants_height }, labels[0..screen.fleet_count], screen.fleet_current)) |picked| {
                    screen.selectAircraft(picked);
                    return null;
                }
                variants_height += 8;
            }
            // as variantes do projeto da equipe: clicar abre a escolhida
            const work = &screen.team_work;
            if (!work.job.active and work.branches.len > 1 and screen.teamRoot() != null) {
                var labels: [24][:0]const u8 = undefined;
                var label_buffers: [24][120]u8 = undefined;
                const shown = @min(work.branches.len, labels.len);
                var current: usize = 0;
                for (work.branches[0..shown], 0..) |branch, k| {
                    labels[k] = widgets.format(&label_buffers[k], "{s}", .{if (std.mem.eql(u8, branch.name, aircraft_model.versioning.principal)) "principal" else branch.shortName()});
                    if (branch.current) current = k;
                }
                const top = rect.y + 34 + variants_height;
                const height = @min(@as(f32, @floatFromInt(shown)), 5) * ui_kit.menus.ItemList.line_height + 6;
                if (screen.branch_list.draw(ui, .{ .x = rect.x + 12, .y = top, .width = side_width - 6, .height = height }, labels[0..shown], current)) |picked| {
                    screen.openBranch(picked);
                    return null;
                }
                variants_height += height + 8;
            }
            var fleet_height: f32 = 0;
            if (ui_kit.menus.buttonGrid(ui, rect.x + 12, rect.y + 34 + variants_height, side_width - 6, &fleet_buttons, 4, &fleet_height)) |pressed| {
                screen.fleetButton(pressed);
                return null;
            }
            const wind_top = 34 + variants_height + fleet_height + 10;
            // o vento (a caixa "Vento" do Python): a velocidade a 10 m e de onde vem, de 1 m/s e de 15° por clique
            const environment = opened.loaded.ac.environment;
            var wind_buffer: [96]u8 = undefined;
            theme.text(ui.fonts.bold, widgets.format(&wind_buffer, "Vento: {d:.1} m/s a 10 m, vem de {d:.0}°", .{ environment.wind_speed, environment.wind_from }), rect.x + 16, rect.y + wind_top, 15, theme.colors.ink);
            var wind_height: f32 = 0;
            const wind_buttons = [_][:0]const u8{ "− 1 m/s", "+ 1 m/s", "−15°", "+15°" };
            if (ui_kit.menus.buttonGrid(ui, rect.x + 12, rect.y + wind_top + 22, side_width - 6, &wind_buttons, 4, &wind_height)) |pressed| {
                const speed = @max(0, environment.wind_speed + switch (pressed) {
                    0 => @as(f64, -1),
                    1 => 1,
                    else => 0,
                });
                const turned = environment.wind_from + switch (pressed) {
                    2 => @as(f64, -15),
                    3 => 15,
                    else => 0,
                };
                const from = @mod(turned + 180, 360) - 180; // −180 a 180, como o mostrador do Python
                config_tab.setWind(opened.document_arena.allocator(), &opened.document, speed, from) catch {};
                screen.commitDocument(null);
            }
            const top = wind_top + 22 + wind_height + 8;
            list_height = @min(300, rect.height * 0.32);
            const list_rect: rl.Rectangle = .{ .x = rect.x + 12, .y = rect.y + top, .width = side_width - 6, .height = list_height };
            var buttons_height: f32 = 0;
            if (editor.importing) |*source| {
                if (source.drawList(ui, list_rect)) |picked| screen.importPart(picked);
                if (ui_kit.menus.buttonGrid(ui, list_rect.x, list_rect.y + list_height + 8, list_rect.width, &.{"Cancelar"}, 1, &buttons_height) != null) editor.stopImport();
            } else {
                editor.drawList(ui, list_rect);
                if (ui_kit.menus.buttonGrid(ui, list_rect.x, list_rect.y + list_height + 8, list_rect.width, &part_buttons, 4, &buttons_height)) |pressed| screen.partButton(pressed);
            }
            list_height += top - 12 + 8 + buttons_height + 6;
        };
        return list_height;
    }

    /// o formulário da peça escolhida na Montagem
    fn drawAssemblyEditor(screen: *Screen, ui: *widgets.Ui, editor_rect: rl.Rectangle) void {
        const editor = &screen.assembly_editor.?;
        var list_button: ?usize = null;
        if (editor.drawForm(ui, editor_rect, &list_button)) screen.applyEdit();
        if (list_button) |pressed| screen.listButton(pressed);
    }

    /// a Montagem no celular: o 3D em cima e a folha embaixo, com as fichas Peças, Peça escolhida e Resumo
    fn drawAssemblyPhone(screen: *Screen, ui: *widgets.Ui, rect: rl.Rectangle) void {
        const tabs_height: f32 = 44;
        const sheet = screen.assembly_sheet.place(ui, rect, tabs_height);
        screen.drawAssemblyView(ui, .{ .x = rect.x + 8, .y = rect.y + 8, .width = rect.width - 16, .height = @max(80, sheet.y - rect.y - 16) }, true);
        const inner = ui_kit.phone.Sheet.drawBack(sheet);
        const tabs = [_][:0]const u8{ "Peças", "Peça escolhida", "Resumo" };
        _ = screen.assembly_tabs.draw(ui, .{ .x = inner.x, .y = inner.y, .width = inner.width, .height = tabs_height }, &tabs, &screen.assembly_tab, theme.hex(0xa61e4d));
        const body: rl.Rectangle = .{ .x = inner.x, .y = inner.y + tabs_height, .width = inner.width, .height = @max(0, inner.height - tabs_height) };
        if (body.height < 40) return;
        ui.pushClip(body);
        defer ui.popClip();
        switch (screen.assembly_tab) {
            0 => _ = screen.drawAssemblySide(ui, .{ .x = body.x - 4, .y = body.y - 4, .width = body.width, .height = body.height }, body.width - 12),
            1 => if (screen.assembly_editor != null and screen.assembly != null) screen.drawAssemblyEditor(ui, .{ .x = body.x + 8, .y = body.y + 4, .width = body.width - 16, .height = body.height - 8 }),
            else => if (screen.assembly_panel) |*shown| shown.draw(ui, &screen.assembly_scroll, .{ .x = body.x + 8, .y = body.y + 4, .width = body.width - 16, .height = body.height - 8 }),
        }
    }

    /// onde ficam os botões no alto do cartão do 3D (fora do celular): as quatro vistas à direita do título, e
    /// "Restaurar" e "Acertar o CG" antes delas quando cabem, ou numa segunda linha dentro do 3D
    const TopBar = struct { views_x: f32, view_width: f32, one_row: bool };

    /// mede o título e reparte a largura do cartão entre ele e os botões, sem passar da borda esquerda
    fn topBar(ui: *widgets.Ui, card_rect: rl.Rectangle, title: [:0]const u8) TopBar {
        const title_end = card_rect.x + 16 + ui_kit.tex.width(ui.fonts.regular, title, 16) + 12;
        const right = card_rect.x + card_rect.width - 8;
        // as vistas encolhem até 64 px quando o cartão é estreito
        const view_count: f32 = @floatFromInt(std.enums.values(ViewAngle).len);
        const view_width: f32 = std.math.clamp((right - title_end) / view_count - 6, 64, 86);
        const views_x = right - view_count * (view_width + 6) + 6;
        const actions_width: f32 = 2 * (110 + 6) + 12;
        return .{ .views_x = views_x, .view_width = view_width, .one_row = views_x - actions_width >= title_end };
    }

    /// o cartão do 3D da Montagem em `card_rect`, com os botões das vistas, o Restaurar, o Acertar o CG e a trava do
    /// arraste (no celular, em grades dentro do cartão)
    fn drawAssemblyView(screen: *Screen, ui: *widgets.Ui, card_rect: rl.Rectangle, phone: bool) void {
        const area = cardInside(card_rect);
        screen.dragPiece(ui, area);
        const flat_box = screen.assembly_angle == .box and screen.box_cut == .plan and !phone;
        if (!flat_box) screen.assembly_view.handleInput(ui, area);
        if (screen.assembly_view.dragging and screen.assembly_angle != .box) screen.assembly_angle = .free;
        screen.assembly_angle.aim(&screen.assembly_view);
        var title_buffer: [160]u8 = undefined;
        var title: [:0]const u8 = "Montagem: nenhum avião aberto (arraste um .aero para a janela)";
        if (screen.assembly_angle == .box) if (screen.assembly) |*opened| {
            title = widgets.format(&title_buffer, "Montagem", .{});
            if (flat_box) {
                _ = widgets.card(ui, card_rect, title);
                if (opened.boxView(std.heap.page_allocator, io())) |shown| box_plan.draw(ui, .{ .x = area.x, .y = area.y, .width = area.width, .height = area.height - 62 }, shown, &screen.box_cut_at);
            } else {
                screen.drawBoxView(ui, area, opened);
                _ = widgets.card(ui, card_rect, title);
                screen.assembly_view.blit(ui, area);
            }
            if (opened.box) |*shown| {
                // o texto para antes dos botões, quando eles estão na segunda linha
                const room = if (phone or topBar(ui, card_rect, title).one_row) area.width - 20 else area.width - 2 * (110 + 6) - 24;
                ui.pushClip(.{ .x = area.x + 10, .y = area.y + 4, .width = room, .height = 24 });
                defer ui.popClip();
                theme.text(ui.fonts.bold, shown.message, area.x + 10, area.y + 8, 16, if (shown.fits) theme.colors.ink else theme.colors.failure);
            }
            if (opened.boxPending()) theme.text(ui.fonts.bold, "Arrumando a caixa…", area.x + 10, area.y + 8, 16, theme.colors.ink);
            if (!flat_box) if (opened.box) |*shown| screen.drawBoxFindings(ui, area, shown.findings);
            screen.drawAssemblyButtons(ui, card_rect, area, title, phone);
            return;
        };
        if (screen.assembly) |*opened| {
            const plane = &opened.mesh;
            // o nome do avião está no resumo; o título curto deixa lugar para os botões
            title = widgets.format(&title_buffer, "Montagem", .{});
            // na lateral (cortada no plano de simetria), o zoom é no comprimento e na altura, sem a envergadura
            const size = if (screen.assembly_angle == .side) @max(plane.high[0] - plane.low[0], plane.high[2] - plane.low[2]) else plane.size();
            const middle = plane.center();
            // a vista mais estreita (com o resumo ao lado) afasta a câmera para caberem o avião e os eixos
            const narrow: f64 = if (screen.assembly_angle != .free) 1.0 else @max(1.0, 1.6 * area.height / @max(area.width, 1));
            if (screen.assembly_view.begin(area, middle, 1.1 * size * narrow)) {
                defer screen.assembly_view.end();
                // o chão um pouco abaixo da peça mais baixa (z para baixo), quadriculado de 25 cm
                view3d.floor(.{ middle[0], middle[1], 0 }, plane.high[2] + 0.02, 1.6 * size, 0.25);
                // a lateral é um corte: só a metade do lado de lá do plano de simetria (y ≥ 0), vista de dentro
                const moving: ?u16 = if (screen.assembly_drag) |drag| drag.component else null;
                const offset: [3]f64 = if (screen.assembly_drag) |drag| drag.offset else .{ 0, 0, 0 };
                if (screen.assembly_angle == .side) plane.drawCut(1, 0) else plane.drawMoving(moving, offset);
                const weights = assembly_mod.balance(&opened.loaded.ac);
                // o CG e as cotas por cima das peças (sem o teste de profundidade), para se verem atrás da asa
                rl.gl.rlDrawRenderBatchActive();
                rl.gl.rlDisableDepthTest();
                drawBalance(&screen.assembly_view, weights, if (screen.assembly_panel) |shown| shown.place.ratio else null, plane.low[2], size);
                drawWind(&screen.assembly_view, opened.loaded.ac.environment, middle, plane.low[2], size);
                if (screen.assembly_panel) |shown| {
                    drawNeutralPoint(&screen.assembly_view, shown.neutral_x, size);
                    if (shown.allowed_x) |range| drawCenterRange(range, weights.cg, size);
                }
                if (screen.assembly_angle != .free) drawCgDimensions(&screen.assembly_view, screen.assembly_angle, weights.cg, size);
                rl.gl.rlDrawRenderBatchActive();
                rl.gl.rlEnableDepthTest();
                view3d.bodyAxes(&screen.assembly_view, .{ plane.low[0] - 0.12 * size, plane.low[1] - 0.12 * size, plane.high[2] + 0.04 * size }, 0.14 * size);
            }
        }
        _ = widgets.card(ui, card_rect, title);
        if (screen.assembly) |*opened| {
            screen.assembly_view.blit(ui, area);
            // o símbolo do CG por cima de tudo (na imagem já colada): o círculo em quartos preto e branco
            const weights = assembly_mod.balance(&opened.loaded.ac);
            if (screen.assembly_view.project(weights.cg, area)) |at| {
                ui.pushClip(area);
                defer ui.popClip();
                drawCgSymbol(at, 7);
                theme.text(ui.fonts.bold, "CG", at.x + 12, at.y - 8, 14, theme.hex(0xd62728));
            }
            // numa vista em escala, o CG nos dois eixos que ela mostra: x do bordo de ataque da CMA, z do chão
            const axes: ?[2]usize = switch (screen.assembly_angle) {
                .side => .{ 0, 2 },
                .top => .{ 0, 1 },
                .front => .{ 1, 2 },
                .free, .box => null,
            };
            if (axes) |shown| if (screen.assembly_panel) |panel| {
                const cg = assembly_mod.balance(&opened.loaded.ac).cg;
                var buffer: [200]u8 = undefined;
                var pieces: [2][96]u8 = undefined;
                var texts: [2][]const u8 = .{ "", "" };
                for (shown, &pieces, &texts) |axis, *piece, *text| text.* = switch (axis) {
                    0 => if (phone) widgets.format(piece, "x_CG = {d:.3}", .{panel.place.ratio}) else widgets.format(piece, "x_CG = {d:.3} ({d:.4} m do bordo de ataque)", .{ panel.place.ratio, panel.place.distance }),
                    1 => widgets.format(piece, "y_CG = {d:.3} m", .{cg[1]}),
                    else => if (panel.place.height) |height| (if (phone) widgets.format(piece, "z_CG = {d:.3} m", .{height}) else widgets.format(piece, "z_CG = {d:.4} m do chão", .{height})) else "",
                };
                const text = widgets.format(&buffer, "{s}     {s}", .{ texts[0], texts[1] });
                theme.text(ui.fonts.bold, text, area.x + 10, if (phone) area.y + area.height - 64 else area.y + 8, if (phone) 14 else 16, theme.hex(0xd62728));
            };
        }
        screen.drawAssemblyButtons(ui, card_rect, area, title, phone);
    }

    /// a caixa de transporte no 3D: a caixa em arame e as peças arrumadas dentro (as que não couberam, ao lado)
    /// o diagnóstico da caixa no canto de baixo da vista: a ocupação e cada peça de fora, com o que fazer
    fn drawBoxFindings(screen: *Screen, ui: *widgets.Ui, area: rl.Rectangle, findings: []const organizer_findings.Finding) void {
        if (findings.len == 0) return;
        var list: [checks_kit.max_checks]checks_kit.Check = undefined;
        const count = @min(findings.len, list.len);
        for (findings[0..count], list[0..count]) |finding, *check| check.* = .{
            .status = if (finding.failed) .falha else .info,
            .item = finding.item,
            .value = finding.value,
            .criterion = finding.criterion,
            .why = finding.why,
            .fix = finding.fix,
        };
        const height = checks_kit.ChecksPanel.height(count);
        const width = @min(area.width - 20, 620);
        const rect: rl.Rectangle = .{ .x = area.x + 10, .y = area.y + area.height - height - 58, .width = width, .height = height };
        screen.box_findings.draw(ui, rect, list[0..count]);
    }

    fn drawBoxView(screen: *Screen, ui: *widgets.Ui, area: rl.Rectangle, opened: *assembly_mod.Assembly) void {
        _ = ui;
        const shown = opened.boxView(std.heap.page_allocator, io()) orelse return;
        const middle: [3]f64 = .{ 0.5 * (shown.low[0] + shown.high[0]), 0.5 * (shown.low[1] + shown.high[1]), 0.5 * (shown.low[2] + shown.high[2]) };
        var diagonal: f64 = 0;
        for (0..3) |i| diagonal += (shown.high[i] - shown.low[i]) * (shown.high[i] - shown.low[i]);
        const size = @max(@sqrt(diagonal), 0.2);
        if (!screen.assembly_view.begin(area, middle, 1.8 * size)) return;
        defer screen.assembly_view.end();
        view3d.floor(.{ middle[0], middle[1], 0 }, 0.001, 1.3 * size, 0.05);
        const length = shown.container[0];
        const width = shown.container[1];
        const height = -shown.container[2];
        // o corte: só o que fica antes do plano (na altura, o que fica embaixo dele), e a linha onde o plano corta
        const cut_axis = screen.box_cut.axis();
        const plane: f64 = if (cut_axis) |axis| switch (axis) {
            0 => screen.box_cut_at * length,
            1 => screen.box_cut_at * width,
            else => screen.box_cut_at * height,
        } else 0;
        const keep_below = if (cut_axis) |axis| axis != 2 else true;
        for (shown.triangles) |triangle| {
            const axis = cut_axis orelse {
                view3d.triangle(triangle.a, triangle.b, triangle.c, triangle.color);
                continue;
            };
            drawClipped(triangle, axis, plane, keep_below);
        }
        const box_color = if (shown.fits) theme.colors.accent else theme.colors.failure;
        const corners = [8][3]f64{ .{ 0, 0, 0 }, .{ length, 0, 0 }, .{ length, width, 0 }, .{ 0, width, 0 }, .{ 0, 0, height }, .{ length, 0, height }, .{ length, width, height }, .{ 0, width, height } };
        const edges = [12][2]usize{ .{ 0, 1 }, .{ 1, 2 }, .{ 2, 3 }, .{ 3, 0 }, .{ 4, 5 }, .{ 5, 6 }, .{ 6, 7 }, .{ 7, 4 }, .{ 0, 4 }, .{ 1, 5 }, .{ 2, 6 }, .{ 3, 7 } };
        for (edges) |edge| view3d.segment(corners[edge[0]], corners[edge[1]], box_color);
        // o plano do corte, em contorno
        if (cut_axis) |axis| {
            var square: [4][3]f64 = undefined;
            for (&square, 0..) |*corner, k| {
                const first = k == 1 or k == 2;
                const second = k >= 2;
                corner.* = switch (axis) {
                    0 => .{ plane, if (first) width else 0, if (second) height else 0 },
                    1 => .{ if (first) length else 0, plane, if (second) height else 0 },
                    else => .{ if (first) length else 0, if (second) width else 0, plane },
                };
            }
            for (0..4) |k| view3d.segment(square[k], square[(k + 1) % 4], theme.colors.ink);
        }
        // as medidas da caixa e o nome de cada peça
        // os textos ficam na tela: a vista só desenha os nomes depois, no `blit`
        const buffers = &screen.box_label_text;
        screen.assembly_view.label(.{ 0.5 * length, 0, 0 }, widgets.format(&buffers[0], "{d:.0} mm", .{1000 * length}), box_color);
        screen.assembly_view.label(.{ length, 0.5 * width, 0 }, widgets.format(&buffers[1], "{d:.0} mm", .{1000 * width}), box_color);
        screen.assembly_view.label(.{ length, width, 0.5 * height }, widgets.format(&buffers[2], "{d:.0} mm", .{-1000 * height}), box_color);
        for (shown.labels) |piece| {
            if (cut_axis) |axis| {
                const coordinate = piece.at[axis];
                if (if (keep_below) coordinate > plane else coordinate < plane) continue;
            }
            screen.assembly_view.label(piece.at, piece.name, theme.colors.ink);
        }
    }

    /// desenha o pedaço do triângulo que fica de um lado do plano `coordenada[axis] = plane` (o recorte de Sutherland
    /// e Hodgman), e a borda dele sobre o plano em traço escuro
    fn drawClipped(triangle: assembly_mod.Triangle, axis: usize, plane: f64, keep_below: bool) void {
        const corners = [3]view3d.Body{ triangle.a, triangle.b, triangle.c };
        var kept: [4]view3d.Body = undefined;
        var count: usize = 0;
        var on_plane: [2]view3d.Body = undefined;
        var crossings: usize = 0;
        for (0..3) |k| {
            const current = corners[k];
            const next = corners[(k + 1) % 3];
            const current_side = if (keep_below) plane - current[axis] else current[axis] - plane;
            const next_side = if (keep_below) plane - next[axis] else next[axis] - plane;
            if (current_side >= 0) {
                kept[count] = current;
                count += 1;
            }
            if ((current_side >= 0) != (next_side >= 0)) {
                const t = current_side / (current_side - next_side);
                const crossing: view3d.Body = .{ current[0] + t * (next[0] - current[0]), current[1] + t * (next[1] - current[1]), current[2] + t * (next[2] - current[2]) };
                kept[count] = crossing;
                count += 1;
                if (crossings < 2) on_plane[crossings] = crossing;
                crossings += 1;
            }
        }
        if (count >= 3) view3d.triangle(kept[0], kept[1], kept[2], triangle.color);
        if (count == 4) view3d.triangle(kept[0], kept[2], kept[3], triangle.color);
        if (crossings == 2) view3d.segment(on_plane[0], on_plane[1], theme.colors.ink);
    }

    /// os botões em cima do 3D da Montagem: as vistas, o Restaurar, o Acertar o CG e a trava do arraste
    fn drawAssemblyButtons(screen: *Screen, ui: *widgets.Ui, card_rect: rl.Rectangle, area: rl.Rectangle, title: [:0]const u8, phone: bool) void {
        // "Restaurar" e "Acertar o CG", antes dos botões das vistas
        var restore_at: ?rl.Vector2 = null;
        const bar = topBar(ui, card_rect, title);
        // no celular: as vistas e as duas ações numa grade de três no alto do 3D, a trava do arraste numa de quatro
        // embaixo
        if (phone) {
            const view_count = std.enums.values(ViewAngle).len;
            var captions: [view_count + 2][:0]const u8 = undefined;
            for (std.enums.values(ViewAngle), 0..) |angle, k| captions[k] = angle.caption();
            captions[view_count] = "Restaurar";
            captions[view_count + 1] = "Acertar o CG";
            var used: f32 = 0;
            const grid_x = area.x + 6;
            const grid_y = area.y + 6;
            const grid_width = area.width - 12;
            const pressed = if (screen.assembly != null) ui_kit.menus.buttonGrid(ui, grid_x, grid_y, grid_width, &captions, 3, &used) else ui_kit.menus.buttonGrid(ui, grid_x, grid_y, grid_width, captions[0..view_count], view_count, &used);
            const cell_width = (grid_width - 2 * 6) / 3;
            for (std.enums.values(ViewAngle), 0..) |angle, k| if (screen.assembly_angle == angle and screen.assembly != null) {
                const rows: f32 = @floatFromInt((captions.len + 2) / 3);
                rl.drawRectangleLinesEx(.{ .x = grid_x + @as(f32, @floatFromInt(k % 3)) * (cell_width + 6), .y = grid_y + @as(f32, @floatFromInt(k / 3)) * (used / rows), .width = cell_width, .height = used / rows - 6 }, 2, theme.colors.accent);
            };
            if (pressed) |index| {
                if (index < view_count) screen.assembly_angle = std.enums.values(ViewAngle)[index] else if (index == view_count) screen.restore_open = !screen.restore_open else screen.fitCg();
            }
            if (screen.restore_open) restore_at = .{ .x = area.x + 6, .y = grid_y + used };
            if (screen.assembly != null) {
                var lock_captions: [std.enums.values(DragLock).len][:0]const u8 = undefined;
                for (std.enums.values(DragLock), 0..) |lock, k| lock_captions[k] = lock.caption();
                var lock_used: f32 = 0;
                if (ui_kit.menus.buttonGrid(ui, grid_x, area.y + area.height - 40, grid_width, &lock_captions, lock_captions.len, &lock_used)) |index| screen.drag_lock = std.enums.values(DragLock)[index];
            }
        } else if (screen.assembly != null) {
            const actions = [_][:0]const u8{ "Restaurar", "Acertar o CG" };
            for (actions, 0..) |caption, k| {
                const button_width: f32 = 110;
                // na mesma linha das vistas quando cabe; senão, numa segunda linha à direita, dentro do 3D
                const right = if (bar.one_row) bar.views_x - 12 else card_rect.x + card_rect.width - 8;
                const button: rl.Rectangle = .{ .x = right - (2 - @as(f32, @floatFromInt(k))) * (button_width + 6) + 6, .y = if (bar.one_row) card_rect.y + 5 else card_rect.y + 5 + 32, .width = button_width, .height = 26 };
                if (ui_kit.dialogs.button(ui, button, caption)) {
                    if (k == 0) screen.restore_open = !screen.restore_open else screen.fitCg();
                }
                if (k == 0 and screen.restore_open) restore_at = .{ .x = button.x, .y = button.y + button.height + 4 };
            }
        }
        // os botões das vistas, à direita do título (por cima do cartão); arrastar volta ao 3D livre
        for (if (phone) &[_]ViewAngle{} else std.enums.values(ViewAngle), 0..) |angle, k| {
            const button: rl.Rectangle = .{ .x = bar.views_x + @as(f32, @floatFromInt(k)) * (bar.view_width + 6), .y = card_rect.y + 5, .width = bar.view_width, .height = 26 };
            if (ui_kit.dialogs.button(ui, button, angle.caption())) screen.assembly_angle = angle;
            if (screen.assembly_angle == angle) rl.drawRectangleLinesEx(button, 2, theme.colors.accent);
        }
        if (!phone) theme.text(ui.fonts.regular, std.mem.sliceTo(&screen.assembly_note, 0), area.x + 6, area.y + area.height - 18, 12, theme.colors.muted);
        // na vista da caixa, o corte (nenhum, x, y ou z) e onde fica o plano, no canto de baixo à direita do 3D
        if (screen.assembly != null and !phone and screen.assembly_angle == .box) {
            const cut_width: f32 = 78;
            const cuts = std.enums.values(BoxCut);
            const step_width: f32 = 34;
            const row_x = area.x + area.width - @as(f32, @floatFromInt(cuts.len)) * (cut_width + 4) - 2 * (step_width + 4) - 4;
            const row_y = area.y + area.height - 58;
            for (cuts, 0..) |cut, k| {
                const button: rl.Rectangle = .{ .x = row_x + @as(f32, @floatFromInt(k)) * (cut_width + 4), .y = row_y, .width = cut_width, .height = 26 };
                if (ui_kit.dialogs.button(ui, button, cut.caption())) screen.box_cut = cut;
                if (screen.box_cut == cut) rl.drawRectangleLinesEx(button, 2, theme.colors.accent);
            }
            const steps_x = row_x + @as(f32, @floatFromInt(cuts.len)) * (cut_width + 4);
            for ([_][:0]const u8{ "−", "+" }, 0..) |caption, k| {
                const button: rl.Rectangle = .{ .x = steps_x + @as(f32, @floatFromInt(k)) * (step_width + 4), .y = row_y, .width = step_width, .height = 26 };
                if (ui_kit.dialogs.button(ui, button, caption)) screen.box_cut_at = std.math.clamp(screen.box_cut_at + (if (k == 0) @as(f64, -0.05) else 0.05), 0, 1);
            }
            if (screen.box_cut.axis() != null) if (screen.assembly.?.box) |*shown| {
                const axis = screen.box_cut.axis().?;
                var buffer: [48]u8 = undefined;
                const names = [3][]const u8{ "x", "y", "z" };
                const text = widgets.format(&buffer, "{s} = {d:.0} mm", .{ names[axis], 1000 * screen.box_cut_at * shown.container[axis] });
                theme.text(ui.fonts.regular, text, row_x - 48, row_y - 20, 13, theme.colors.ink);
            };
            // a roda com o Shift move o plano
            if (screen.box_cut.axis() != null and ui.hovering(area) and rl.isKeyDown(.left_shift) and ui.wheel != 0) {
                screen.box_cut_at = std.math.clamp(screen.box_cut_at + 0.02 * @as(f64, ui.wheel), 0, 1);
                ui.wheel = 0;
            }
        } else if (screen.assembly != null and !phone) { // a trava do arraste, no canto de baixo à direita do 3D
            const lock_width: f32 = 96;
            const locks = std.enums.values(DragLock);
            const row_x = area.x + area.width - @as(f32, @floatFromInt(locks.len)) * (lock_width + 4) - 4;
            const row_y = area.y + area.height - 58;
            theme.text(ui.fonts.regular, "arraste:", row_x - 62, row_y + 6, 13, theme.colors.muted);
            for (locks, 0..) |lock, k| {
                const button: rl.Rectangle = .{ .x = row_x + @as(f32, @floatFromInt(k)) * (lock_width + 4), .y = row_y, .width = lock_width, .height = 26 };
                if (ui_kit.dialogs.button(ui, button, lock.caption())) screen.drag_lock = lock;
                if (screen.drag_lock == lock) rl.drawRectangleLinesEx(button, 2, theme.colors.accent);
            }
        }
        // o menu do "Restaurar", por cima de tudo: como foi aberto ou um dos modelos padrão
        if (restore_at) |corner| {
            var captions: [1 + templates.all.len][:0]const u8 = undefined;
            var caption_buffers: [templates.all.len][96]u8 = undefined;
            captions[0] = "como estava ao abrir";
            for (templates.all, 0..) |template, k| captions[k + 1] = widgets.format(&caption_buffers[k], "modelo padrão: {s}", .{template.name});
            const menu_width: f32 = @min(400, card_rect.x + card_rect.width - corner.x - 4);
            const box: rl.Rectangle = .{ .x = corner.x, .y = corner.y, .width = menu_width, .height = @as(f32, @floatFromInt(captions.len)) * 34 + 8 };
            rl.drawRectangleRec(box, theme.colors.panel);
            rl.drawRectangleLinesEx(box, 1, theme.colors.muted);
            var used: f32 = 0;
            if (ui_kit.menus.buttonGrid(ui, box.x + 4, box.y + 4, menu_width - 8, &captions, 1, &used)) |pressed| {
                screen.restore_open = false;
                if (pressed == 0) screen.restoreAircraft() else screen.restoreTemplate(pressed - 1);
            }
        }
    }
};

/// o símbolo e a cor de cada área no celular, pelo título que vem de `manager.layout` (uma área nova sem símbolo
/// ganha o círculo e uma cor da paleta)
fn areaMarks(labels: []const [:0]const u8, marks: *[16]ui_kit.phone.Mark) []const ui_kit.phone.Mark {
    const known = [_]struct { title: []const u8, mark: ui_kit.phone.Mark }{
        .{ .title = "Biblioteca", .mark = .{ .symbol = .library, .color = theme.hex(0x6741d9) } },
        .{ .title = "Dimensionamento", .mark = .{ .symbol = .sizing, .color = theme.hex(0x0b7285) } },
        .{ .title = "Aerodinâmica", .mark = .{ .symbol = .aerodynamics, .color = theme.hex(0x1864ab) } },
        .{ .title = "Estabilidade", .mark = .{ .symbol = .stability, .color = theme.hex(0x2b8a3e) } },
        .{ .title = "Desempenho", .mark = .{ .symbol = .performance, .color = theme.hex(0xe67700) } },
        .{ .title = "Cargas", .mark = .{ .symbol = .loads, .color = theme.hex(0xc92a2a) } },
        .{ .title = "Estruturas", .mark = .{ .symbol = .generic, .color = theme.hex(0x5f3dc4) } },
        .{ .title = "Montagem", .mark = .{ .symbol = .assembly, .color = theme.hex(0xa61e4d) } },
    };
    const count = @min(labels.len, marks.len);
    for (labels[0..count], 0..) |label, k| {
        marks[k] = .{ .color = theme.plotColor(k) };
        for (known) |entry| if (std.mem.startsWith(u8, label, entry.title)) {
            marks[k] = entry.mark;
        };
    }
    return marks[0..count];
}

/// a lista de componentes da Montagem e o formulário da peça escolhida (`_fill_list` e `_edit` do Python): os campos
/// saem de `config_tab.specs`, a edição vai para a árvore do arquivo (`config_tab.apply`) e o avião é lido de novo
const AssemblyEditor = struct {
    arena: std.heap.ArenaAllocator = std.heap.ArenaAllocator.init(std.heap.page_allocator),
    list: []const config_tab.Component = &.{},
    labels: []const [:0]const u8 = &.{},
    selected: usize = 0,
    specs: []config_tab.Spec = &.{},
    first_field: []usize = &.{}, // o primeiro campo do formulário de cada `specs[i]` (o número opcional tem dois)
    form: ui_kit.form.Form = .{ .groups = &.{}, .fields = &.{} },
    list_scroll: ui_kit.scroll.ScrollArea = .{},
    title: [:0]const u8 = "",
    lists: []const config_tab.EditableList = &.{}, // as listas da peça (seções, comandos...), com "+" e "−"
    list_buttons: []const [:0]const u8 = &.{},
    want_rebuild: bool = false, // escolheu outra peça: refazer o formulário no quadro
    importing: ?ImportSource = null, // o outro avião de onde trazer uma peça (a lista mostra as peças dele)

    /// fecha o outro avião sem trazer nada
    fn stopImport(editor: *AssemblyEditor) void {
        if (editor.importing) |*source| source.deinit();
        editor.importing = null;
    }

    /// refaz a lista e os campos da peça escolhida com os valores de `aircraft`
    fn rebuild(editor: *AssemblyEditor, aircraft: *const aircraft_model.aircraft.Aircraft) !void {
        _ = editor.arena.reset(.retain_capacity);
        const memory = editor.arena.allocator();
        editor.list = try config_tab.components(memory, aircraft);
        const labels = try memory.alloc([:0]const u8, editor.list.len);
        for (editor.list, labels) |component, *label| label.* = try memory.dupeZ(u8, component.label);
        editor.labels = labels;
        if (editor.selected >= editor.list.len) editor.selected = 0;
        const component = editor.list[editor.selected];
        editor.title = labels[editor.selected];
        const form_layout = try config_tab.layout(memory, aircraft, component);
        editor.specs = form_layout.specs;
        editor.lists = form_layout.lists;
        const captions = try memory.alloc([:0]const u8, 2 * form_layout.lists.len);
        for (form_layout.lists, 0..) |list, k| {
            captions[2 * k] = try std.fmt.allocPrintSentinel(memory, "+ {s}", .{list.item}, 0);
            captions[2 * k + 1] = try std.fmt.allocPrintSentinel(memory, "− {s}", .{list.item}, 0);
        }
        editor.list_buttons = captions;
        var fields: std.ArrayList(ui_kit.form.Field) = .empty;
        editor.first_field = try memory.alloc(usize, editor.specs.len);
        for (editor.specs, editor.first_field) |spec, *first| {
            first.* = fields.items.len;
            const label = try memory.dupeZ(u8, spec.label);
            const unit = try memory.dupeZ(u8, spec.unit);
            const help = try memory.dupeZ(u8, spec.help);
            var field: ui_kit.form.Field = .{ .label = label, .unit = unit, .help = help, .group = spec.group };
            switch (spec.kind) {
                .number, .integer => field.number = spec.number,
                .optional_number => {
                    try fields.append(memory, .{ .label = try std.fmt.allocPrintSentinel(memory, "{s}: auto", .{spec.label}, 0), .help = help, .group = spec.group, .kind = .toggle, .checked = spec.automatic });
                    field.number = spec.number;
                    field.enabled = !spec.automatic;
                },
                .toggle => {
                    field.kind = .toggle;
                    field.checked = spec.checked;
                },
                .choice => {
                    field.kind = .choice;
                    field.choices = try std.mem.joinZ(memory, ";", spec.choices);
                    for (spec.choices, 0..) |option, k| if (std.mem.eql(u8, option, spec.text)) {
                        field.choice = @intCast(k);
                    };
                },
                .text, .color => {
                    field.kind = if (spec.kind == .color) .color else .text;
                    field.setText(spec.text);
                },
            }
            try fields.append(memory, field);
        }
        const groups = try memory.alloc(ui_kit.form.Group, form_layout.groups.len);
        for (groups, form_layout.groups, 0..) |*group, title, g| group.* = .{ .title = if (g == 0) editor.title else try memory.dupeZ(u8, title) };
        editor.form.groups = groups;
        editor.form.fields = fields.items;
        editor.form.editing = null;
        editor.form.open_choice = null;
    }

    /// os valores do formulário de volta nos campos; verdadeiro se o que mudou foi só a cor
    fn readBack(editor: *AssemblyEditor) bool {
        const fields = editor.form.fields;
        var painted = false;
        for (editor.specs, editor.first_field) |*spec, first| {
            if (spec.kind == .color and !std.mem.eql(u8, spec.text, fields[first].textValue())) painted = true;
            switch (spec.kind) {
                .number, .integer => spec.number = fields[first].number,
                .optional_number => {
                    spec.automatic = fields[first].checked;
                    spec.number = fields[first + 1].number;
                },
                .toggle => spec.checked = fields[first].checked,
                .choice => spec.text = if (fields[first].choice >= 0 and fields[first].choice < spec.choices.len) spec.choices[@intCast(fields[first].choice)] else spec.text,
                .text, .color => spec.text = fields[first].textValue(),
            }
        }
        return painted; // cada edição muda um campo só
    }

    /// a lista de componentes, um por linha; o clique escolhe a peça
    fn drawList(editor: *AssemblyEditor, ui: *widgets.Ui, rect: rl.Rectangle) void {
        const row_height: f32 = 22;
        theme.text(ui.fonts.bold, "Componentes", rect.x + 4, rect.y, 16, theme.colors.ink);
        const box: rl.Rectangle = .{ .x = rect.x, .y = rect.y + 24, .width = rect.width, .height = rect.height - 24 };
        rl.drawRectangleRec(box, theme.colors.field);
        rl.drawRectangleLinesEx(box, 1, theme.colors.line);
        var y = editor.list_scroll.begin(ui, box);
        var picked: ?usize = null;
        for (editor.labels, 0..) |label, i| {
            const row: rl.Rectangle = .{ .x = box.x + 1, .y = y, .width = box.width - 14, .height = row_height };
            if (i == editor.selected) rl.drawRectangleRec(row, theme.colors.accent_hover) else if (ui.hovering(row)) rl.drawRectangleRec(row, theme.colors.hover);
            theme.text(ui.fonts.regular, label, row.x + 6, row.y + 3, 14, if (i == editor.selected) theme.colors.on_accent else theme.colors.ink);
            if (ui.clickedIn(row)) picked = i;
            y += row_height;
        }
        editor.list_scroll.end(ui, box, y + 4);
        if (picked) |index| if (index != editor.selected) {
            editor.selected = index;
            editor.form.area = .{};
            editor.want_rebuild = true;
        };
    }

    /// o formulário da peça e, embaixo, o "+" e o "−" de cada lista; verdadeiro se um valor mudou (`list_button` diz
    /// qual botão foi apertado)
    fn drawForm(editor: *AssemblyEditor, ui: *widgets.Ui, rect: rl.Rectangle, list_button: *?usize) bool {
        var buttons_height: f32 = 36 * @as(f32, @floatFromInt(editor.lists.len));
        var form_rect = rect;
        form_rect.height -= buttons_height + (if (editor.lists.len > 0) @as(f32, 8) else 0);
        if (editor.lists.len > 0) list_button.* = ui_kit.menus.buttonGrid(ui, rect.x, form_rect.y + form_rect.height + 8, rect.width, editor.list_buttons, 2, &buttons_height);
        const changed = editor.form.draw(ui, form_rect);
        // o número opcional: a caixa só edita fora do "auto"
        for (editor.specs, editor.first_field) |spec, first| if (spec.kind == .optional_number) {
            editor.form.fields[first + 1].enabled = !editor.form.fields[first].checked;
        };
        return changed;
    }
};

/// os botões embaixo da lista de componentes, na ordem do Python, mais o de trazer uma peça de outro arquivo
const new_parts = [_]config_tab.NewPart{ .wing, .htail, .vtail, .motor, .boom, .tank, .body, .compartment, .block, .volume, .link, .cell };
/// por onde a peça arrastada no 3D anda (o "arraste:" do Python): no plano da tela ou só ao longo de um eixo
const DragLock = enum {
    screen,
    x,
    y,
    z,

    /// o texto do botão
    fn caption(lock: DragLock) [:0]const u8 {
        return switch (lock) {
            .screen => "plano da tela",
            .x => "só x",
            .y => "só y",
            .z => "só z",
        };
    }

    /// o eixo que fica (nulo: os três, no plano da tela)
    fn axis(lock: DragLock) ?usize {
        return switch (lock) {
            .screen => null,
            .x => 0,
            .y => 1,
            .z => 2,
        };
    }
};

/// como a caixa aparece: duas vistas planas (`box_plan.zig`), o 3D inteiro ou o 3D cortado num plano normal a um eixo
/// da caixa, mostrando o que fica antes dele (na altura, embaixo)
const BoxCut = enum {
    plan,
    none,
    x,
    y,
    z,

    /// o texto do botão
    fn caption(cut: BoxCut) [:0]const u8 {
        return switch (cut) {
            .plan => "2D",
            .none => "3D",
            .x => "corte x",
            .y => "corte y",
            .z => "corte z",
        };
    }

    /// o eixo normal ao plano (nulo: sem corte)
    fn axis(cut: BoxCut) ?usize {
        return switch (cut) {
            .plan, .none => null,
            .x => 0,
            .y => 1,
            .z => 2,
        };
    }
};

/// a barra dos aviões abertos na Montagem
const fleet_buttons = [_][:0]const u8{ "Anterior", "Próximo", "+ Variante", "Fechar" };
/// quantos aviões ficam abertos ao mesmo tempo
const max_fleet = 8;
/// as variantes dentro do `.aero`: uma parte por variante, `variantes/01.zon`, `variantes/02.zon`...
const variant_prefix = "variantes/";

const part_buttons = [_][:0]const u8{ "+ Asa", "+ EH", "+ EV", "+ Motor", "+ Tubo", "+ Tanque", "+ Corpo", "+ Compartimento", "+ Bloco", "+ Volume", "+ Ligação", "+ Casa", "Remover", "Trazer de outro" };

/// o outro avião aberto para trazer uma peça dele: a árvore do arquivo e a lista das peças
const ImportSource = struct {
    arena: *std.heap.ArenaAllocator, // fora da struct: as listas da árvore guardam o ponteiro do alocador
    document: std.json.Value,
    list: []const config_tab.Component,
    labels: []const [:0]const u8,
    title: [:0]const u8,
    scroll: ui_kit.scroll.ScrollArea = .{},

    fn read(path: []const u8) !ImportSource {
        const arena = try std.heap.page_allocator.create(std.heap.ArenaAllocator);
        errdefer std.heap.page_allocator.destroy(arena);
        arena.* = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        errdefer arena.deinit();
        const memory = arena.allocator();
        var diagnosis: assembly_mod.Diagnosis = .{};
        const bytes = try assembly_mod.readAircraftText(memory, io(), path, &diagnosis);
        var loaded = try aircraft_model.aircraft.parse(std.heap.page_allocator, bytes, &diagnosis);
        defer loaded.deinit();
        const list = try config_tab.components(memory, &loaded.ac);
        const labels = try memory.alloc([:0]const u8, list.len);
        for (list, labels) |*component, *label| {
            component.label = try memory.dupe(u8, component.label);
            label.* = try memory.dupeZ(u8, component.label);
        }
        return .{
            .arena = arena,
            .document = try std.json.parseFromSliceLeaky(std.json.Value, memory, bytes, .{}),
            .list = list,
            .labels = labels,
            .title = try std.fmt.allocPrintSentinel(memory, "Trazer de {s}", .{loaded.ac.name}, 0),
        };
    }

    fn deinit(source: *ImportSource) void {
        source.arena.deinit();
        std.heap.page_allocator.destroy(source.arena);
    }

    /// as peças do outro avião; devolve a clicada
    fn drawList(source: *ImportSource, ui: *widgets.Ui, rect: rl.Rectangle) ?usize {
        const row_height: f32 = 22;
        theme.text(ui.fonts.bold, source.title, rect.x + 4, rect.y, 16, theme.colors.accent);
        const box: rl.Rectangle = .{ .x = rect.x, .y = rect.y + 24, .width = rect.width, .height = rect.height - 24 };
        rl.drawRectangleRec(box, theme.colors.field);
        rl.drawRectangleLinesEx(box, 1, theme.colors.accent);
        var y = source.scroll.begin(ui, box);
        var picked: ?usize = null;
        for (source.labels, 0..) |label, i| {
            const row: rl.Rectangle = .{ .x = box.x + 1, .y = y, .width = box.width - 14, .height = row_height };
            if (ui.hovering(row)) rl.drawRectangleRec(row, theme.colors.hover);
            theme.text(ui.fonts.regular, label, row.x + 6, row.y + 3, 14, theme.colors.ink);
            if (ui.clickedIn(row)) picked = i;
            y += row_height;
        }
        source.scroll.end(ui, box, y + 4);
        return picked;
    }
};

/// o pedido de leitura de um avião e o que a thread devolve
const Loading = struct {
    path: [1024]u8 = undefined,
    path_len: usize = 0,
    result: ?assembly_mod.Assembly = null,
    reason: [200]u8 = undefined,
    reason_len: usize = 0,

    fn pathText(loading: *const Loading) []const u8 {
        return loading.path[0..loading.path_len];
    }

    fn reasonText(loading: *const Loading) []const u8 {
        return loading.reason[0..loading.reason_len];
    }

    /// roda na thread: lê o `.json` e monta as peças
    fn work(loading: *Loading) void {
        var diagnosis: assembly_mod.Diagnosis = .{};
        loading.result = assembly_mod.load(std.heap.page_allocator, io(), loading.pathText(), &diagnosis) catch |err| {
            const reason = if (diagnosis.len > 0) diagnosis.text() else @errorName(err);
            const copied = @min(reason.len, loading.reason.len);
            @memcpy(loading.reason[0..copied], reason[0..copied]);
            loading.reason_len = copied;
            loading.result = null;
            return;
        };
    }
};

/// a pasta dos aviões de exemplo (`data/aircraft`), perto da atual
/// a pasta que o "Salvar" sugere para o avião em `path`: a dele, menos quando ele está na pasta `data` do programa
/// (os exemplos, dentro da versão instalada, que some ao trocar de versão ou desinstalar); aí
/// `<pasta dos projetos>/avioes`, fora das versões
fn saveFolder(memory: std.mem.Allocator, path: []const u8) []const u8 {
    const folder = std.fs.path.dirname(path) orelse ".";
    const example = assembly_mod.findExample(memory, io()) orelse return folder;
    const data = std.fs.path.dirname(std.fs.path.dirname(example) orelse return folder) orelse return folder;
    var data_real: [std.fs.max_path_bytes]u8 = undefined;
    var folder_real: [std.fs.max_path_bytes]u8 = undefined;
    const data_length = std.Io.Dir.cwd().realPathFile(io(), data, &data_real) catch return folder;
    const folder_length = std.Io.Dir.cwd().realPathFile(io(), folder, &folder_real) catch return folder;
    if (!std.mem.startsWith(u8, folder_real[0..folder_length], data_real[0..data_length])) return folder;
    const root = design.stages.projectsRoot(memory) catch return folder;
    const own = std.fs.path.join(memory, &.{ root, "avioes" }) catch return folder;
    std.Io.Dir.cwd().createDirPath(io(), own) catch return folder;
    return own;
}

fn exampleFolder(memory: std.mem.Allocator) []const u8 {
    const example = assembly_mod.findExample(memory, io()) orelse return ".";
    return std.fs.path.dirname(example) orelse ".";
}

/// a leitura de arquivos (sem threads)
fn io() std.Io {
    return ui_kit.system.io();
}

/// o CG na Montagem: uma cruz nos três eixos e uma haste até acima do avião com o rótulo (com a carga; o vazio em
/// cinza quando é outro ponto); `ratio` é o x_CG como razão da CMA
fn drawBalance(view: *view3d.View, weights: assembly_mod.Balance, ratio: ?f64, top: f64, size: f64) void {
    const loaded_color = theme.hex(0xd62728);
    const empty_color = theme.colors.muted;
    const arm = 0.04 * size;
    const moved = @abs(weights.cg[0] - weights.empty_cg[0]) + @abs(weights.cg[2] - weights.empty_cg[2]) > 1e-4;
    if (moved) {
        cross(weights.empty_cg, arm, empty_color);
        view.label(.{ weights.empty_cg[0], weights.empty_cg[1], weights.empty_cg[2] + 0.05 * size }, widgets.format(&empty_label, "CG vazio ({d:.2} kg)", .{weights.empty_mass}), empty_color);
    }
    cross(weights.cg, arm, loaded_color);
    view3d.segment(weights.cg, .{ weights.cg[0], weights.cg[1], top - 0.1 * size }, loaded_color);
    view.label(.{ weights.cg[0], weights.cg[1], top - 0.1 * size }, if (ratio) |place| widgets.format(&loaded_label, "x_CG = {d:.3}  ({d:.2} kg)", .{ place, weights.mass }) else widgets.format(&loaded_label, "CG  ({d:.2} kg)", .{weights.mass}), loaded_color);
}

/// de onde se olha a Montagem: o 3D livre (arrastar gira) ou uma vista em escala, sem perspectiva, para ler o CG
const ViewAngle = enum {
    free,
    side, // de lado (do −y): x e z
    top, // de cima: x e y
    front, // de frente: y e z
    box, // a caixa de transporte: as peças arrumadas nela (3D livre)

    fn caption(angle: ViewAngle) [:0]const u8 {
        return switch (angle) {
            .free => "3D",
            .side => "Lateral",
            .top => "Superior",
            .front => "Frontal",
            .box => "Caixa",
        };
    }

    /// põe a câmera na direção da vista (azimute e elevação de `View.begin`)
    fn aim(angle: ViewAngle, view: *view3d.View) void {
        if (angle == .free or angle == .box) {
            if (view.orthographic) {
                view.orthographic = false;
                view.azimuth = -130;
                view.elevation = 22;
            }
            return;
        }
        view.orthographic = true;
        const direction: [2]f32 = switch (angle) {
            .side => .{ 90, 0 },
            .top => .{ 180, 89.9 }, // quase a pino: a câmera de cima com o nariz para cima na tela
            .front => .{ 0, 0 },
            .free, .box => unreachable,
        };
        view.azimuth = direction[0];
        view.elevation = direction[1];
    }
};

/// a peça sendo arrastada no 3D: onde o mouse apertou, a que distância do olho ela está e quanto já andou (m)
const PieceDrag = struct {
    component: u16,
    start: rl.Vector2,
    depth: f64,
    offset: [3]f64 = .{ 0, 0, 0 },
};

/// a seta do vento (azul, como na Montagem em Python): acima do avião, apontando para onde o vento sopra; o ângulo é
/// de onde ele vem, 0 = de frente (+x), 90 = da direita (+y)
/// o ponto neutro: um traço vertical verde em x_NP, no plano de simetria (o `_draw_markers` do Python, ±0,3 m)
fn drawNeutralPoint(view: *view3d.View, neutral_x: f64, size: f64) void {
    if (!std.math.isFinite(neutral_x)) return;
    const color = theme.hex(0x1a9a1a);
    const half = @max(0.3, 0.12 * size);
    view3d.segment(.{ neutral_x, 0, -half }, .{ neutral_x, 0, half }, color);
    view3d.segment(.{ neutral_x + 0.004 * size, 0, -half }, .{ neutral_x + 0.004 * size, 0, half }, color);
    view.label(.{ neutral_x, 0, -half - 0.02 * size }, "PN", color);
}

/// a faixa em que o CG pode ficar: uma barra verde na altura do CG, com um traço em cada limite
fn drawCenterRange(range: [2]f64, cg: [3]f64, size: f64) void {
    if (!std.math.isFinite(range[0]) or !std.math.isFinite(range[1]) or range[0] <= range[1]) return;
    const color = theme.colors.ok;
    const tick = 0.03 * size;
    for ([_]f64{ -0.002, 0, 0.002 }) |shift| view3d.segment(.{ range[0], cg[1], cg[2] + shift * size }, .{ range[1], cg[1], cg[2] + shift * size }, color);
    for (range) |x| view3d.segment(.{ x, cg[1], cg[2] - tick }, .{ x, cg[1], cg[2] + tick }, color);
}

fn drawWind(view: *view3d.View, environment: aircraft_model.aircraft.Environment, center: [3]f64, top: f64, size: f64) void {
    if (!(environment.wind_speed > 0)) return;
    const color = theme.hex(0x1f77b4);
    const from = std.math.degreesToRadians(environment.wind_from);
    const toward = [2]f64{ -@cos(from), -@sin(from) }; // para onde sopra
    const length = 0.35 * size;
    const height = top - 0.15 * size;
    const tip: [3]f64 = .{ center[0] + 0.5 * length * toward[0], center[1] + 0.5 * length * toward[1], height };
    const tail: [3]f64 = .{ tip[0] - length * toward[0], tip[1] - length * toward[1], height };
    view3d.segment(tail, tip, color);
    const head = 0.08 * size;
    for ([2]f64{ 1, -1 }) |side| {
        const back: [3]f64 = .{ tip[0] - head * toward[0] - side * 0.5 * head * toward[1], tip[1] - head * toward[1] + side * 0.5 * head * toward[0], height };
        view3d.segment(tip, back, color);
    }
    view.label(tail, widgets.format(&wind_label, "vento {d:.1} m/s", .{environment.wind_speed}), color);
}

var wind_label: [40]u8 = undefined;

/// o símbolo do centro de gravidade: um círculo em quatro quartos, pretos e brancos alternados, com a borda vermelha
fn drawCgSymbol(center: rl.Vector2, radius: f32) void {
    rl.drawCircleV(center, radius + 2, theme.hex(0xd62728));
    for (0..4) |quarter| {
        const start: f32 = 90 * @as(f32, @floatFromInt(quarter));
        rl.drawCircleSector(center, radius, start, start + 90, 16, if (quarter % 2 == 0) rl.Color.black else rl.Color.white);
    }
}

/// as cotas do CG numa vista em escala: da referência (0, 0, 0) até o CG pelos dois eixos que a vista mostra
fn drawCgDimensions(view: *view3d.View, angle: ViewAngle, cg: [3]f64, size: f64) void {
    const color = theme.hex(0xd62728);
    const origin: [3]f64 = .{ 0, 0, 0 };
    const axes: [2]usize = switch (angle) {
        .side => .{ 0, 2 },
        .top => .{ 0, 1 },
        .front => .{ 1, 2 },
        .free, .box => return,
    };
    var corner = origin;
    corner[axes[0]] = cg[axes[0]];
    view3d.segment(origin, corner, color);
    view3d.segment(corner, cg, color);
    cross(origin, 0.03 * size, theme.colors.muted);
    _ = view;
}

// os textos dos rótulos ficam vivos até o `blit` da vista
var empty_label: [64]u8 = undefined;
var loaded_label: [64]u8 = undefined;

fn cross(center: [3]f64, arm: f64, color: rl.Color) void {
    for (0..3) |axis| {
        var from = center;
        var to = center;
        from[axis] -= arm;
        to[axis] += arm;
        view3d.segment(from, to, color);
    }
}

/// a parte de dentro de um cartão onde vai a imagem 3D (abaixo do título)
fn cardInside(rect: rl.Rectangle) rl.Rectangle {
    return .{ .x = rect.x + 4, .y = rect.y + 34, .width = rect.width - 8, .height = rect.height - 40 };
}

/// o resumo da Montagem pronto para desenhar: o texto do painel em células da tabela, numa arena só dele
const AssemblyPanel = struct {
    arena: std.heap.ArenaAllocator,
    name: [:0]const u8,
    summary: []const u8,
    titles: []const [:0]const u8,
    tables: []const []const []const ui_kit.plot.Cell,
    warnings: []const []const u8,
    neutral_x: f64, // o ponto neutro (o traço verde no 3D, como o `set_markers` do Python)
    ruler: ?ui_kit.ruler.Ruler = null, // onde o CG pode ficar, embaixo do 3D
    allowed_x: ?[2]f64 = null, // a mesma faixa, desenhada na asa
    place: config_tab.Panel.Place, // onde o CG está

    fn build(aircraft: *const aircraft_model.aircraft.Aircraft) !AssemblyPanel {
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        errdefer arena.deinit();
        const memory = arena.allocator();
        const panel = try config_tab.panel(memory, aircraft);
        const titles = try memory.alloc([:0]const u8, panel.sections.len);
        const tables = try memory.alloc([]const []const ui_kit.plot.Cell, panel.sections.len);
        for (panel.sections, titles, tables) |section, *title, *table| {
            title.* = try memory.dupeZ(u8, section.title);
            const rows = try memory.alloc([]const ui_kit.plot.Cell, section.rows.len);
            for (section.rows, rows) |row, *cells| {
                const pair = try memory.alloc(ui_kit.plot.Cell, 2);
                pair[0] = .{ .text = try memory.dupeZ(u8, row.item) };
                pair[1] = .{ .text = try memory.dupeZ(u8, row.value), .color = if (row.warning) theme.hex(0xbb0000) else null };
                cells.* = pair;
            }
            table.* = rows;
        }
        return .{ .arena = arena, .name = try memory.dupeZ(u8, panel.name), .summary = panel.summary, .titles = titles, .tables = tables, .warnings = panel.warnings, .neutral_x = panel.neutral_x, .ruler = if (panel.ruler) |found| try rulerOf(memory, found) else null, .allowed_x = panel.allowed_x, .place = panel.place };
    }

    /// a régua do núcleo no formato da tela
    fn rulerOf(memory: std.mem.Allocator, found: manager.Ruler) !ui_kit.ruler.Ruler {
        const marks = try memory.alloc(ui_kit.ruler.Mark, found.marks.len);
        for (found.marks, marks) |mark, *shown| shown.* = .{ .name = try memory.dupeZ(u8, mark.name), .value = @floatCast(mark.value), .main = mark.main };
        return .{
            .title = try memory.dupeZ(u8, found.title),
            .unit = try memory.dupeZ(u8, found.unit),
            .allowed = .{ @floatCast(found.allowed[0]), @floatCast(found.allowed[1]) },
            .expected = .{ @floatCast(found.expected[0]), @floatCast(found.expected[1]) },
            .length = @floatCast(found.length),
            .marks = marks,
        };
    }

    fn deinit(shown: *AssemblyPanel) void {
        shown.arena.deinit();
    }

    /// os blocos um embaixo do outro, com a rolagem
    fn draw(shown: *const AssemblyPanel, ui: *widgets.Ui, area: *ui_kit.scroll.ScrollArea, rect: rl.Rectangle) void {
        var y = area.begin(ui, rect);
        const width = rect.width - 14;
        theme.text(ui.fonts.bold, shown.name, rect.x + 4, y + 4, 18, theme.colors.ink);
        y += 30;
        y += widgets.paragraph(ui.fonts.regular, shown.summary, rect.x + 4, y, width - 8, 14, theme.colors.label) + 10;
        for (shown.titles, shown.tables) |title, rows| {
            const height = ui_kit.plot.tableHeight(rows.len);
            ui_kit.plot.table(ui, .{ .x = rect.x, .y = y, .width = width, .height = height }, title, &.{ "item", "valor" }, rows, &.{ 0.36, 0.64 });
            y += height + 10;
        }
        if (shown.warnings.len > 0) {
            theme.text(ui.fonts.bold, "Avisos", rect.x + 4, y, 16, theme.hex(0xbb0000));
            y += 24;
            for (shown.warnings) |warning| y += widgets.paragraph(ui.fonts.regular, warning, rect.x + 12, y, width - 16, 14, theme.hex(0xbb0000)) + 4;
        }
        area.end(ui, rect, y + 10);
    }
};

/// a área tem planilha da equipe para exportar (o botão "Exportar…" aparece nela)
fn exportable(area: []const u8) bool {
    for ([_][]const u8{ "Desempenho", "Aerodinâmica", "Estabilidade" }) |name| if (std.mem.eql(u8, area, name)) return true;
    return false;
}

/// o que a prévia do "Exportar…" precisa para refazer a planilha quando o usuário marca ou desmarca uma superfície:
/// o avião, que planilha é e, para cada caixa da lista, a superfície dela
const sheet_export = struct {
    const Kind = enum { aerodynamics, stability };
    var aircraft: ?*const aircraft_model.aircraft.Aircraft = null;
    var kind: Kind = .aerodynamics;
    var surface_of: [sheet_window.max_choices]usize = undefined;
    var names: [sheet_window.max_choices][]const u8 = undefined;
    var name_storage: [sheet_window.max_choices][64]u8 = undefined;
    var count: usize = 0;
    var arena: ?std.heap.ArenaAllocator = null;

    /// guarda o avião e monta a lista: uma caixa por superfície ligada, com o papel dela
    fn start(plane: *const aircraft_model.aircraft.Aircraft, which: Kind) void {
        aircraft = plane;
        kind = which;
        count = 0;
        for (plane.surfaces, 0..) |surface, index| {
            if (!surface.enabled or count == sheet_window.max_choices) continue;
            const role = if (std.mem.eql(u8, surface.role, "wing")) "asa" else if (std.mem.eql(u8, surface.role, "htail")) "EH" else if (std.mem.eql(u8, surface.role, "vtail")) "EV" else surface.role;
            // o papel entre parênteses, a não ser que o nome já seja ele ("EH", "asa")
            names[count] = if (std.ascii.eqlIgnoreCase(surface.name, role)) surface.name else std.fmt.bufPrint(&name_storage[count], "{s} ({s})", .{ surface.name, role }) catch surface.name;
            surface_of[count] = index;
            count += 1;
        }
    }

    fn labels() []const []const u8 {
        return names[0..count];
    }

    /// monta a planilha com as superfícies marcadas; os bytes valem até a próxima chamada
    fn rebuild(chosen: []const bool) ?[]const u8 {
        const plane = aircraft orelse return null;
        if (arena) |*old| old.deinit();
        arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        const memory = arena.?.allocator();
        const include = memory.alloc(bool, plane.surfaces.len) catch return null;
        @memset(include, false);
        for (chosen, surface_of[0..chosen.len]) |on, index| include[index] = on;
        var note: [512]u8 = undefined;
        const built = switch (kind) {
            .aerodynamics => manager.aero_sheet.workbook(memory, plane, include),
            .stability => manager.stability_sheet.workbook(memory, plane, include),
        };
        return built catch |err| {
            ui_kit.toast.show(std.fmt.bufPrint(&note, "não exportou: {s}", .{@errorName(err)}) catch "não exportou");
            return null;
        };
    }
};
