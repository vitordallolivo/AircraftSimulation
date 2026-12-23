//! A aba "Projetos" da tela inicial: os projetos da equipe (pastas com a marca `aircraftsim.zon`, cada uma um
//! repositório git) e o painel de um projeto aberto (Visão, Áreas, Massas, Variantes, Evolução e a janela Juntar).
//! Só lê e versiona: nunca roda uma análise. Quem lê o projeto e monta o que se mostra é o núcleo
//! (`aircraft.team_overview`); quem versiona é a interface `aircraft.versioning` (o git por trás).
//! O que fala com o servidor (Atualizar, Enviar, clonar) roda numa thread (`ui.jobs`); a tela continua respondendo.
const std = @import("std");
const rl = @import("raylib");
const ui_kit = @import("ui");
const aircraft_model = @import("aircraft");
const widgets = ui_kit.widgets;
const theme = ui_kit.theme;
const blueprint = ui_kit.blueprint;
const dialogs = ui_kit.dialogs;
const popup = ui_kit.popup;
const plot = ui_kit.plot;
const jobs = ui_kit.jobs;
const panes = ui_kit.panes;
const versioning = aircraft_model.versioning;
const team = @import("team_overview.zig");
const team_plan = @import("team_plan.zig");
const plan_tabs = @import("plan_tabs.zig");
const plan_form = @import("plan_form.zig");
const roles_tabs = @import("roles_tabs.zig");
const plane_view_mod = @import("plane_view.zig");
const comparison_mod = @import("comparison.zig");
/// o lado do programa dos Projetos no navegador (a página faz o papel do git)
pub const web_github = aircraft_model.web_github;

/// no navegador (a tela inicial do site, `index.html`): sem git nem processos; o projeto vem e vai pelo GitHub (`web_github.zig`)
const in_browser = @import("builtin").os.tag == .emscripten;
const project_folder = aircraft_model.project_folder;
const delivery = aircraft_model.delivery;
const field_merge = aircraft_model.field_merge;
const aero_file = aircraft_model.aero_file;
const team_account = aircraft_model.team_account;
const google_calendar = aircraft_model.google_calendar;
const team_crypto = aircraft_model.team_crypto;
const roles = aircraft_model.roles;
const places = @import("platform").places;

// as cores das situações (a faixa das áreas, o grafo)

/// a variável de ambiente com a pasta dos projetos (o print e os testes usam outra)
pub const folder_env = project_folder.folder_env;

const Tab = enum { visao, areas, massas, variantes, pedidos, evolucao, otimizacao, historias, cronograma, equipe, reunioes };
const tab_labels = [_][:0]const u8{ "Visão", "Áreas", "Massas", "Variantes", "Pedidos", "Evolução", "Otimização" };
/// a parte "Time" da barra lateral (as abas depois das do Projeto)
const time_labels = [_][:0]const u8{ "Histórias", "Cronograma", "Equipe", "Reuniões" };
/// a aba funciona aqui? No navegador não há git nem a chave da equipe: ficam de fora os Pedidos e a Evolução (leem
/// versões antigas do projeto) e o Time (gravado só cifrado)
fn tabWorks(tab: Tab) bool {
    if (!in_browser) return true;
    return switch (tab) {
        .visao, .areas, .massas, .variantes, .otimizacao => true,
        .pedidos, .evolucao, .historias, .cronograma, .equipe, .reunioes => false,
    };
}
/// a largura da barra lateral do projeto aberto

/// uma linha da lista
const Entry = struct {
    root: []const u8,
    /// tem servidor, e quantas mudanças ainda não foram para ele
    has_server: bool = false,
    unsent: usize = 0,
    name: []const u8,
    owner: []const u8,
    variants: usize,
    last: []const u8,
    state: []const u8,
    state_tone: Tone,
    areas: [team.area_count]team.AreaSummary,
    /// o `dono/nome` do servidor quando ele é o GitHub (vazio: outro servidor ou nenhum)
    github: []const u8 = "",
    /// o servidor era o GitHub e o repositório não está mais lá (apagado, ou a conta perdeu o acesso)
    gone: bool = false,
};

/// o tag do popup do projeto que sumiu do GitHub
const gone_popup_tag: u32 = 0x60e;
/// o tag da pergunta de excluir um projeto deste PC
const remove_popup_tag: u32 = 0x60f;
/// o tag do aviso de projeto cifrado aberto no navegador
const locked_popup_tag: u32 = 0x612;
/// o tag da pergunta de quem tem acesso no GitHub e ainda não é da equipe
const admit_popup_tag: u32 = 0x613;
/// o convite que chegou ("Entrar") e o link do convite que o capitão mandou
const invitation_popup_tag: u32 = 0x614;
const link_popup_tag: u32 = 0x615;
/// de quanto em quanto tempo o projeto aberto procura quem entrou pelo GitHub (segundos)
const admit_interval_seconds: f64 = 45;
/// o tag da pergunta de apagar uma área
const area_popup_tag: u32 = 0x610;
/// o tag do aviso da principal mudada sem permissão no servidor
const undo_popup_tag: u32 = 0x611;
/// o tag dos avisos de mudança no servidor: este mais o número do aviso (até `max_watch_notices`)
const watch_popup_tag: u32 = 0x700;
const max_watch_notices = 8;
/// de quanto em quanto tempo os projetos com servidor são conferidos (segundos)
const watch_interval_seconds: f64 = 300;

/// o que roda na thread
const JobKind = enum { send_principal, ask_merge, approve_request, answer_request, drop_request, refresh_request, update_variant, close_merge, undo_server, github_invite, github_team, accept_invitation, github_remove, google_login, google_create, google_free, google_team, google_update, google_delete, update, send, clone, switch_to, create, merge_into_principal, make_principal, remove, archive, rename, login_device, login_token, list_github, publish_github, lan_search, lan_clone, host_start };

/// o que a pergunta de texto aberta pede
const PromptKind = enum { new_area, rename_area, area_files, request_title, request_change, request_refuse, member_email, none, clone_url, new_variant, rename, token, publish_name, lan_password, web_name, web_password, new_project, new_task, new_meeting, new_deadline, invite, group_email };

/// as linhas de ação da lista
const ListAction = enum { new_project, clone_url, import_aero, open_folder, login, refresh_github, logout, search_lan, host, stop_host, copy_entry };

/// um projeto de um servidor da rede local (achado pelo anúncio)
const LanProject = struct { server: []const u8, address: []const u8, name: []const u8, path: []const u8 };

/// o servidor deste PC, quando ele hospeda
const HostInfo = struct { address: []const u8, name: []const u8, password: []const u8, folder: []const u8 };

fn actionCaption(action: ListAction) [:0]const u8 {
    return switch (action) {
        .new_project => "Novo projeto…",
        .clone_url => "Abrir de um endereço…",
        .import_aero => "Importar .aero…",
        .open_folder => "Abrir pasta…",
        .login => "Entrar no GitHub…",
        .refresh_github => "Procurar projetos no GitHub",
        .logout => "Sair do GitHub",
        .search_lan => "Procurar na rede local",
        .host => "Hospedar na rede",
        .stop_host => "Parar de hospedar",
        .copy_entry => "Copiar código de entrada",
    };
}

/// a variável de ambiente com o identificador do aplicativo do GitHub (enquanto o do projeto não está no código)
pub const client_id_env = "AIRCRAFTSIM_GITHUB_CLIENT_ID";

/// o aplicativo do GitHub do projeto (`github_app.zon`, ao lado): a configuração fica no arquivo, não no código
const github_app: struct { client_id: []const u8 } = @import("github_app.zon");
/// o aplicativo do Google (`google_app.zon`, ao lado), para as reuniões na agenda de quem está no PC
const google_app: google_calendar.Config = @import("google_app.zon");
const google_id_env = "AIRCRAFTSIM_GOOGLE_CLIENT_ID";
/// o JSON do cliente do Google na pasta de configuração deste PC (`~/.config/aircraftsim` ou `%APPDATA%\aircraftsim`)
const google_client_file = "google_cliente.json";

/// o id e a chave do JSON que o Google Cloud baixa (`{"installed": {"client_id": ..., "client_secret": ...}}`)
fn googleClient(memory: std.mem.Allocator, text: []const u8) !google_calendar.Config {
    const parsed = try std.json.parseFromSliceLeaky(struct {
        installed: struct { client_id: []const u8 = "", client_secret: []const u8 = "" } = .{},
    }, memory, text, .{ .ignore_unknown_fields = true, .allocate = .alloc_always });
    return .{ .client_id = parsed.installed.client_id, .client_secret = parsed.installed.client_secret };
}

test "o JSON do cliente do Google" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const client = try googleClient(arena.allocator(), "{\"installed\":{\"client_id\":\"1-a.apps.googleusercontent.com\",\"project_id\":\"x\",\"client_secret\":\"abc\",\"redirect_uris\":[\"http://localhost\"]}}");
    try std.testing.expectEqualStrings("1-a.apps.googleusercontent.com", client.client_id);
    try std.testing.expectEqualStrings("abc", client.client_secret);
}
const google_secret_env = "AIRCRAFTSIM_GOOGLE_CLIENT_SECRET";
/// a duração das reuniões criadas na agenda e a janela das sugestões de horário (hora local)
const meeting_minutes = 60;
const suggest_from_hour = 8;
const suggest_to_hour = 22;

/// a página do GitHub que cria o token já com o nome e as permissões (as mesmas do login pelo navegador,
/// `team_account.scopes`). É o token clássico: o "fine-grained" não alcança os repositórios de outra conta em que a
/// pessoa é colaboradora ("Managing your personal access tokens", na documentação do GitHub)
pub const token_page = "https://github.com/settings/tokens/new?description=AircraftSimulation&scopes=repo,read:org,admin:ssh_signing_key";

/// abre um endereço no navegador do sistema (no Windows pelo `rundll32`, porque o `cmd /c start` corta no `&`). O
/// endereço também vai para a área de transferência, para colar no navegador se nenhum abrir. No Linux, tenta um
/// abridor depois do outro, numa thread, até um dar certo (o `xdg-open` falha em alguns sistemas, como com o
/// navegador em flatpak sem permissão de criar o namespace)
fn openBrowser(view: *View, url: []const u8) void {
    if (in_browser) return web_github.openPage(url);
    var clip: [2048:0]u8 = undefined;
    rl.setClipboardText(widgets.format(&clip, "{s}", .{url}));
    const memory = std.heap.page_allocator;
    const kept = memory.dupe(u8, url) catch return;
    // o que os abridores disserem fica em navegador.log, na pasta de configuração, para achar o porquê quando não abre
    const log_path: ?[]u8 = if (view.account) |where| std.fs.path.join(memory, &.{ where.dir, "navegador.log" }) catch null else null;
    view.browser.store(.trying, .release);
    const thread = std.Thread.spawn(.{}, tryOpeners, .{ view.io, kept, log_path, &view.browser }) catch {
        memory.free(kept);
        if (log_path) |path| memory.free(path);
        view.browser.store(.failed, .release);
        return;
    };
    thread.detach();
}

/// o resultado da última tentativa de abrir o navegador
const BrowserState = enum(u8) { idle, trying, opened, failed };

/// os abridores do sistema, na ordem; o primeiro que termina sem erro encerra. A saída deles vai para `log_path`
fn tryOpeners(io: std.Io, url: []const u8, log_path: ?[]u8, state: *std.atomic.Value(BrowserState)) void {
    const memory = std.heap.page_allocator;
    defer memory.free(url);
    defer if (log_path) |path| memory.free(path);
    const openers: []const []const []const u8 = switch (@import("builtin").os.tag) {
        .windows => &.{&.{ "rundll32", "url.dll,FileProtocolHandler" }},
        .macos => &.{&.{"open"}},
        else => &.{ &.{"xdg-open"}, &.{ "gio", "open" }, &.{"sensible-browser"}, &.{"x-www-browser"}, &.{"firefox"}, &.{"chromium"}, &.{"google-chrome"} },
    };
    var log: ?std.Io.File = null;
    if (log_path) |path| {
        if (std.fs.path.dirname(path)) |dir| std.Io.Dir.cwd().createDirPath(io, dir) catch {};
        log = std.Io.Dir.cwd().createFile(io, path, .{}) catch null;
    }
    defer if (log) |file| file.close(io);
    for (openers) |opener| {
        var argv: [3][]const u8 = undefined;
        @memcpy(argv[0..opener.len], opener);
        argv[opener.len] = url;
        if (log) |file| {
            var line: [600]u8 = undefined;
            const text = std.fmt.bufPrint(&line, "\n$ {s} {s}\n", .{ opener[0], url }) catch "";
            file.writeStreamingAll(io, text) catch {};
        }
        // o navegador escreve avisos próprios (dbus, sandbox) que não são do programa: vão para o log, não para a tela
        const output: std.process.SpawnOptions.StdIo = if (log) |file| .{ .file = file } else .ignore;
        var child = std.process.spawn(io, .{ .argv = argv[0 .. opener.len + 1], .stdin = .ignore, .stdout = output, .stderr = output }) catch |err| {
            if (log) |file| {
                var line: [120]u8 = undefined;
                file.writeStreamingAll(io, std.fmt.bufPrint(&line, "não achei o programa ({s})\n", .{@errorName(err)}) catch "") catch {};
            }
            continue;
        };
        const term = child.wait(io) catch continue;
        if (term == .exited and term.exited == 0) return state.store(.opened, .release);
    }
    state.store(.failed, .release);
}

/// o tom do estado de um projeto na lista; a cor sai do tema na hora de desenhar
/// um projeto com mudanças novas no servidor
const Arrival = struct {
    root: []const u8,
    name: []const u8,
    incoming: versioning.GitProcess.Incoming,
    /// em vez de mudanças: quantos pedidos esperam a aprovação de quem está neste PC
    waiting: usize = 0,
};

const Tone = enum {
    ok,
    warning,
    muted,

    fn color(tone: Tone) rl.Color {
        return switch (tone) {
            .ok => theme.colors.ok,
            .warning => theme.colors.warning,
            .muted => theme.colors.muted,
        };
    }
};

/// o que a janela de arquivo aberta pede
const FileKind = enum { none, import_new, import_variant, open_folder, export_aero, export_masses, google_client };

/// o menu do botão direito numa variante
const menu_items = [_][:0]const u8{ "Trocar para esta", "Comparar com a principal", "Nova variante a partir desta…", "Juntar na principal…", "Tornar principal", "Renomear", "Arquivar", "Remover" };
/// os itens do menu da bolinha, na ordem de `menu_items`
const MenuItem = enum { switch_to, compare, new_variant, merge, make_principal, rename, archive, remove };
/// os botões do cabeçalho do projeto aberto
const HeaderAction = enum { list, aerosim, aeroopt, update, send, export_aero };
const menu_owner_only = [_]bool{ false, false, false, false, true, false, false, true };

/// a janela Juntar: os arquivos em conflito e a escolha de cada campo (falso: o nosso; verdadeiro: o deles)
const Merge = struct {
    files: []const versioning.FileMerge,
    choices: [][]bool,
    file_choice: []bool,
    from: []const u8,
    /// a junção é na principal (falso: a variante aberta recebendo o servidor ou a principal)
    into_principal: bool = true,
    /// o pedido que esta junção fecha (vazio: nenhum)
    request: []const u8 = "",
    scroll: f32 = 0,
};

/// um programa a abrir com a pasta de um projeto
pub const ProgramRequest = struct { program: enum { aerosim, aeroopt }, root: []const u8 };

/// uma mudança no projeto aberto que o git grava fora da tela
const Action = union(enum) {
    /// a chave deste PC, a da equipe e o git do projeto (ao abrir e depois de Atualizar)
    configure,
    /// só reler
    read,
    /// um arquivo do Time já pronto
    plan: struct { path: []const u8, text: []const u8, message: []const u8 },
    rules: struct { text: []const u8, message: []const u8 },
    approve: struct { member: team_plan.Member, key_line: []const u8 },
    remove: team_plan.Member,
    take_run: struct { name: []const u8, data: []const u8, message: []const u8 },
    import_variant: []const u8,
    new_project: []const u8,
    import_new: []const u8,
    /// a junção parou em conflitos: lê os campos para a pessoa escolher
    conflicts: struct { from: []const u8, into_principal: bool, request: []const u8 },
    /// os campos escolhidos na janela Juntar (a janela vale até o projeto ser relido)
    finish_merge: Merge,
    abort_merge,
    override_merge: Merge,
};

/// uma mudança na fila: o projeto dela e a memória dos textos
const Step = struct {
    arena: std.heap.ArenaAllocator,
    root: []const u8 = "",
    action: Action = .read,

    fn destroy(step: *Step) void {
        const gpa = std.heap.page_allocator;
        step.arena.deinit();
        gpa.destroy(step);
    }
};

/// um trabalho do servidor que espera as mudanças da fila
const WaitingJob = struct {
    kind: JobKind,
    name: [1024]u8 = undefined,
    name_len: usize = 0,
    extra: [512]u8 = undefined,
    extra_len: usize = 0,
};

pub const View = struct {
    io: std.Io = undefined,
    environ: ?*const std.process.Environ.Map = null,
    exe_dir: []const u8 = ".",
    /// a pasta do site com a tela inicial (`index.html`), que o servidor da rede serve a quem vem pelo navegador
    site_folder: []const u8 = "",
    base: []const u8 = "projetos",
    git_program: []const u8 = "git",
    message: [300:0]u8 = [_:0]u8{0} ** 300,
    started: bool = false,

    // a lista
    list_arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator),
    entries: []const Entry = &.{},
    selected: usize = 0,

    // o git fora da tela: as mudanças entram na fila, uma thread grava e relê o projeto noutra `View` (o ajudante), e a
    // tela fica com o que ele leu quando não há janela aberta. A tela nunca espera o git
    work_job: jobs.Job = .{},
    work_queue: std.ArrayList(*Step) = .empty,
    work_steps: std.ArrayList(*Step) = .empty,
    worker: ?*View = null,
    /// o projeto relido que espera a janela aberta fechar
    ready: ?*View = null,
    waiting_jobs: std.ArrayList(WaitingJob) = .empty,
    frame_arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator),
    /// esta `View` é o ajudante: os trabalhos do servidor e a área de transferência ficam para a tela
    is_worker: bool = false,
    next_job: ?JobKind = null,
    clipboard: []const u8 = "",
    opened_root: []const u8 = "",
    want_runs: bool = false,
    /// a pasta do trabalho do servidor (a tela pode abrir outro projeto enquanto ele roda)
    job_root: [1024]u8 = undefined,
    job_root_len: usize = 0,
    list_job: jobs.Job = .{},
    list_worker: ?*View = null,
    list_again: bool = false,
    /// o servidor do projeto aberto
    origin: []const u8 = "",

    // o projeto aberto
    arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator),
    open: bool = false,
    tab: usize = 0,
    root: []const u8 = "",
    git: versioning.GitProcess = undefined,
    overview: ?team.Overview = null,
    graph: ?team.Graph = null,
    /// o avião em 3D da Visão e a peça escolhida
    plane_view: plane_view_mod.PlaneView = .{},
    /// a dica da bolinha: a tela só a desenha no fim do quadro, então o texto tem que durar
    node_tip: [200:0]u8 = undefined,
    /// as versões sobrepostas de cada aba (Pedidos, Evolução e Variantes), lidas fora da tela; cada uma guarda a sua, e
    /// voltar para a aba não lê de novo
    comparison: comparison_mod.Comparison = .{},
    comparison_evolution: comparison_mod.Comparison = .{},
    comparison_variant: comparison_mod.Comparison = .{},
    /// as variantes marcadas na Evolução
    compared: [comparison_mod.max_sides][160]u8 = undefined,
    compared_len: [comparison_mod.max_sides]usize = @splat(0),
    // as divisas dos painéis (o tamanho fica guardado neste PC)
    pane_sidebar: panes.Pane = .{ .name = "projetos_lateral", .size = 220 },
    pane_overview: panes.Pane = .{ .name = "projetos_visao", .size = 0.58 },
    pane_numbers: panes.Pane = .{ .name = "projetos_numeros", .size = 176, .vertical = true, .fixed = .second },
    pane_pieces: panes.Pane = .{ .name = "projetos_pecas", .size = 0.32, .vertical = true },
    pane_changes: panes.Pane = .{ .name = "projetos_mudancas", .size = 0.24, .vertical = true, .fixed = .second },
    pane_areas: panes.Pane = .{ .name = "projetos_areas", .size = 0.6 },
    pane_next: panes.Pane = .{ .name = "projetos_proximos", .size = 0.38, .vertical = true, .fixed = .second },
    pane_masses: panes.Pane = .{ .name = "projetos_massas", .size = 0.58 },
    pane_variants: panes.Pane = .{ .name = "projetos_variantes", .size = 420, .fixed = .second },
    pane_requests: panes.Pane = .{ .name = "projetos_pedidos", .size = 340 },
    pane_evolution: panes.Pane = .{ .name = "projetos_evolucao", .size = 260 },
    pane_team: panes.Pane = .{ .name = "projetos_equipe", .size = 0.36, .fixed = .second },
    plane_components: []const plane_view_mod.Component = &.{},
    selected_area: usize = 0,
    selected_node: ?usize = null,
    menu_node: ?usize = null,
    menu_at: rl.Vector2 = .{ .x = 0, .y = 0 },
    show_archived: bool = false,
    variant_menu: bool = false,
    /// o botão do modo claro ou escuro foi clicado: troca no começo do próximo quadro (no meio de um, as cores da
    /// planta estão no lugar das do tema)
    flip_mode: bool = false,
    masses_scroll: f32 = 0,
    merge: ?Merge = null,
    /// o cronograma, a equipe e as rodadas do aeroopt (abas Cronograma, Otimização e Equipe)
    plan: plan_tabs.State = .{},
    /// os papéis (aba Equipe) e os pedidos de junção (aba Pedidos)
    team_roles: roles_tabs.State = .{},
    variant_form: roles_tabs.VariantForm = .{},
    /// a área e o pedido que a janela aberta muda
    area_target: ?usize = null,
    request_answer: roles.RequestState = .aberto,
    /// quem entrou não tem GitHub: o acesso é pela chave do PC, e o endereço SSH vai para a área de transferência
    invite_by_key: bool = false,
    /// o trabalho do servidor que vem depois de aprovar ou tirar alguém
    invite_next: enum { none, send, invite, remove } = .none,
    request_target: [160]u8 = undefined,
    request_target_len: usize = 0,
    /// no navegador: o versionamento pelo GitHub (a página traz e leva o projeto)
    web: ?web_github.WebRepo = null,

    // as janelas
    prompt: dialogs.TextPrompt = .{},
    prompt_kind: PromptKind = .none,
    files: dialogs.FilePicker = .{},
    file_kind: FileKind = .none,

    // a conta do GitHub e a chave do PC
    account_arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator),
    account: ?team_account.Paths = null,
    browser: std.atomic.Value(BrowserState) = .init(.idle), // a última tentativa de abrir o navegador
    login: []const u8 = "",
    /// no navegador pela página de um anfitrião da rede local: o nome dele (vazio: a página fala com o GitHub)
    web_server: []const u8 = "",
    web_name: [48]u8 = undefined,
    web_name_len: usize = 0,
    signer: []const u8 = "",
    client_id: []const u8 = github_app.client_id,
    github_arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator),
    github_repos: []const team_account.Repo = &.{},
    /// todo `dono/nome` que a conta enxerga no GitHub, da última busca (para achar os projetos que sumiram de lá)
    github_all: []const []const u8 = &.{},
    github_listed: bool = false,
    /// as organizações da conta (onde dá para criar um projeto além da própria conta)
    github_orgs: []const []const u8 = &.{},
    /// "Abrir no aerosim/aeroopt": o programa e a pasta do projeto, para a tela inicial abrir (ela sabe onde estão)
    program_request: ?ProgramRequest = null,
    /// a janela "Enviar para o GitHub": onde (0 = a conta, depois as organizações), o nome e se é privado
    publish_open: bool = false,
    // a agenda do Google de quem está no PC (a conta e os e-mails ficam só aqui)
    google: google_calendar.Config = google_app,
    google_email: []const u8 = "",
    /// a chave da equipe aberta com a chave deste PC (os arquivos do Time vão cifrados para o git); nula: sem chave
    team_key: ?team_crypto.TeamKey = null,
    /// o projeto já cifra o Time, mas este PC ainda não recebeu a chave (não grava nada do Time)
    team_locked: bool = false,
    google_zone: []const u8 = "America/Sao_Paulo",
    google_arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator),
    google_loopback: ?*google_calendar.Loopback = null,
    google_url: [2048]u8 = undefined,
    google_url_len: usize = 0,
    google_url_ready: std.atomic.Value(bool) = .init(false),
    /// a reunião que o trabalho cria na agenda, e o link do Meet que voltou
    google_meeting: usize = 0,
    google_meet: [200]u8 = undefined,
    google_meet_len: usize = 0,
    /// o evento que o Google criou e a agenda dele (para a reunião ficar ligada a ele)
    google_event: [256]u8 = undefined,
    google_event_len: usize = 0,
    google_event_calendar: [256]u8 = undefined,
    google_event_calendar_len: usize = 0,
    /// a agenda da equipe que o trabalho criou (vazio: já existia) e quantos membros a receberam
    google_team_calendar: [256]u8 = undefined,
    google_team_calendar_len: usize = 0,
    google_shared: usize = 0,
    /// o pedido de horários livres: o dia, os convidados e o que voltou (minutos do dia)
    google_free_day: i64 = 0,
    google_guests: []const []const u8 = &.{},
    google_free: [48]i64 = undefined,
    google_free_count: usize = 0,
    google_hidden: usize = 0,
    /// a pessoa cujo e-mail a pergunta pede
    email_member: usize = 0,
    /// a janela de nova tarefa, reunião, prazo ou convite
    plan_form: plan_form.Form = .{},
    publish_owner: usize = 0,
    publish_private: bool = true,
    publish_name: [101:0]u8 = [_:0]u8{0} ** 101,
    /// o projeto da lista que sumiu do GitHub e espera a escolha do popup
    gone_root: [1024]u8 = undefined,
    gone_root_len: usize = 0,
    device_ready: std.atomic.Value(bool) = .init(false),
    /// o navegador já foi aberto na página do código desta vez
    device_opened: bool = false,
    cancel_login: std.atomic.Value(bool) = .init(false),
    device_code: [32]u8 = undefined,
    device_code_len: usize = 0,
    device_uri: [160]u8 = undefined,
    device_uri_len: usize = 0,
    job_login: [80]u8 = undefined,
    job_login_len: usize = 0,

    // a rede local (pela linha de comando `aircraftsim_repo.py`, o mesmo formato)
    python: []const u8 = "python3",
    cli: []const u8 = "",
    lan_arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator),
    lan_projects: []const LanProject = &.{},
    pending_lan: usize = 0,
    host_child: ?std.process.Child = null,
    host_arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator),
    host_info: ?HostInfo = null,

    /// a página do Time no navegador (aberta na primeira vez que um item do Time é escolhido)
    /// os horários livres pedidos pela página do Time
    free_state: enum { nada, buscando, pronto } = .nada,

    // a conferência dos servidores (em segundo plano, a cada `watch_interval_seconds`)
    watch_job: jobs.Job = .{},
    watch_arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator),
    watch_roots: []const []const u8 = &.{},
    watch_found: []Arrival = &.{},
    /// quando a última conferência começou (`rl.getTime`); null: ainda nenhuma
    watch_started: ?f64 = null,
    /// os commits do servidor já avisados (um aviso só por chegada)
    watch_seen: std.ArrayList([]const u8) = .empty,
    /// a pasta de cada aviso aberto (o número do aviso é a posição; null: posição livre)
    watch_notices: [max_watch_notices]?[]const u8 = @splat(null),
    // quem tem acesso ao projeto aberto no GitHub e pôs a chave do programa na conta de lá (em segundo plano)
    admit_job: jobs.Job = .{},
    admit_arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator),
    admit_root: []const u8 = "",
    admit_found: []const team_account.AccountKey = &.{},
    admit_invited: []const []const u8 = &.{},
    admit_accepted: []const []const u8 = &.{},
    /// os times do GitHub ligados ao projeto, e quem está em cada um agora
    admit_teams: []const team_account.OrgTeam = &.{},
    /// as pessoas e os times que a janela do convite oferece
    people_job: jobs.Job = .{},
    people_arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator),
    people_root: []const u8 = "",
    people: []const []const u8 = &.{},
    people_teams: []const team_account.OrgTeam = &.{},
    people_note: []const u8 = "",
    /// a busca de contas do GitHub pelo que se digita no convite
    search_job: jobs.Job = .{},
    search_arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator),
    search_text: []const u8 = "",
    search_found: []const []const u8 = &.{},
    search_typed: [40]u8 = undefined,
    search_typed_len: usize = 0,
    search_since: f64 = 0,
    search_pending: bool = false,
    /// os convites que a conta recebeu, os que já apareceram e o que está na tela
    invitations: []const team_account.Invitation = &.{},
    invitations_seen: std.ArrayList(u64) = .empty,
    invitation_id: u64 = 0,
    invitation_name: [200]u8 = undefined,
    invitation_name_len: usize = 0,
    /// o link do convite que está na tela
    invite_link: [200]u8 = undefined,
    invite_link_len: usize = 0,
    /// quando se olhou pela última vez se o capitão já deu a chave da equipe a este PC
    locked_checked: f64 = 0,
    admit_started: ?f64 = null,
    /// as chaves de quem não é da equipe pelas quais já se perguntou, e a da pergunta aberta
    admit_seen: std.ArrayList([]const u8) = .empty,
    admit_code: []const u8 = "",
    /// (no navegador) o projeto pedido está cifrado e a chave da equipe ainda não chegou
    waiting_key: bool = false,
    /// o aviso é de pedidos à espera (abre a aba Pedidos)
    watch_requests: [max_watch_notices]bool = @splat(false),

    // a thread
    job: jobs.Job = .{},
    job_kind: JobKind = .update,
    job_arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator),
    job_name: [256]u8 = undefined,
    job_name_len: usize = 0,
    job_extra: [512]u8 = undefined,
    job_extra_len: usize = 0,
    job_error: ?anyerror = null,
    job_failure: [300]u8 = undefined,
    job_failure_len: usize = 0,
    job_conflicts: bool = false,
    job_notice: [300]u8 = undefined,
    job_notice_len: usize = 0,

    /// prepara a aba: a pasta dos projetos e o git a usar
    pub fn start(view: *View, io: std.Io, environ: ?*const std.process.Environ.Map, exe_dir: []const u8, data_root: ?[]const u8) void {
        view.io = io;
        view.environ = environ;
        view.exe_dir = exe_dir;
        const gpa = std.heap.page_allocator;
        view.base = projectsFolder(gpa, io, environ) catch "projetos";
        view.git_program = versioning.findGit(gpa, io, exe_dir) catch "git";
        const memory = view.account_arena.allocator();
        view.account = team_account.paths(memory, environ) catch null;
        if (view.account) |where| if (std.Io.Dir.cwd().readFileAlloc(io, where.account_file, memory, .limited(256))) |text| {
            view.login = std.mem.trim(u8, text, " \r\n");
        } else |_| {};
        view.signer = std.process.executablePathAlloc(io, memory) catch "";
        if (environ) |map| if (map.get(client_id_env)) |chosen| {
            view.client_id = memory.dupe(u8, chosen) catch chosen;
        };
        // o JSON que o Google Cloud baixa para o cliente ("App para computador"), copiado para a pasta de
        // configuração deste PC como google_cliente.json: a chave fica só no PC, fora do repositório
        if (view.account) |where| {
            const client_file = std.fs.path.join(memory, &.{ where.dir, google_client_file }) catch "";
            if (std.Io.Dir.cwd().readFileAlloc(io, client_file, memory, .limited(1 << 16))) |text| {
                if (googleClient(memory, text)) |client| {
                    if (client.client_id.len > 0) view.google.client_id = client.client_id;
                    view.google.client_secret = client.client_secret;
                } else |_| view.setMessage("o {s} não abriu (é o JSON baixado do Google Cloud?)", .{google_client_file});
            } else |_| {}
        }
        if (environ) |map| {
            if (map.get(google_id_env)) |chosen| view.google.client_id = memory.dupe(u8, chosen) catch chosen;
            if (map.get(google_secret_env)) |chosen| view.google.client_secret = memory.dupe(u8, chosen) catch chosen;
        }
        // a conta do Google deste PC (o e-mail e o fuso, ao lado do token no cofre)
        if (view.account) |where| {
            const google_file = std.fs.path.join(memory, &.{ where.dir, "google_conta.txt" }) catch "";
            if (std.Io.Dir.cwd().readFileAlloc(io, google_file, memory, .limited(512))) |text| {
                var lines = std.mem.tokenizeAny(u8, text, "\r\n");
                view.google_email = lines.next() orelse "";
                if (lines.next()) |zone| view.google_zone = zone;
            } else |_| {}
        }
        // a linha de comando e o Python: os do pacote (`app/`) ou os do repositório
        const bundled_python = std.fs.path.join(memory, &.{ exe_dir, "app", if (@import("builtin").os.tag == .windows) "python/python.exe" else "python/bin/python3" }) catch "";
        view.python = if (exists(io, bundled_python)) bundled_python else if (@import("builtin").os.tag == .windows) "python" else "python3";
        const bundled_cli = std.fs.path.join(memory, &.{ exe_dir, "app", "aircraftsim_repo.py" }) catch "";
        view.cli = if (exists(io, bundled_cli)) bundled_cli else if (data_root) |root| std.fs.path.join(memory, &.{ root, "teams_project", "aircraftsim_repo.py" }) catch "" else "";
        // o site: o do pacote (`site/`, ao lado da tela inicial) ou o montado no repositório (`zig-out/site`)
        const site_candidates = [_][]const u8{
            std.fs.path.join(memory, &.{ exe_dir, "site" }) catch "",
            if (data_root) |root| std.fs.path.join(memory, &.{ root, "zig-out", "site" }) catch "" else "",
        };
        for (site_candidates) |folder| {
            if (folder.len == 0) continue;
            const page = std.fs.path.join(memory, &.{ folder, "index.html" }) catch continue;
            if (!exists(io, page)) continue;
            view.site_folder = folder;
            break;
        }
    }

    /// a mensagem da linha de baixo da tela
    pub fn setMessage(view: *View, comptime format: []const u8, args: anytype) void {
        _ = std.fmt.bufPrintZ(&view.message, format, args) catch {};
    }

    /// verdadeiro enquanto a thread trabalha ou o servidor ainda não disse o endereço (o print espera)
    pub fn busy(view: *View) bool {
        if (view.host_child != null and view.host_info == null) view.readHostInfo();
        return view.job.running() or view.working() or view.list_job.active or view.ready != null or view.watch_job.running() or view.admit_job.running() or view.comparison.loading() or view.comparison_evolution.loading() or view.comparison_variant.loading() or (view.host_child != null and view.host_info == null);
    }

    // ------------------------------------------------------------------ lista

    /// relê os projetos da pasta (e os abertos de outras pastas, guardados em `lista.txt`)
    pub fn reloadList(view: *View) void {
        if (in_browser) {
            view.readList();
            if (view.selected >= view.rowCount()) view.selected = 0;
            return;
        }
        if (view.list_job.active) {
            view.list_again = true;
            return;
        }
        const worker = view.newWorker("") orelse return;
        view.list_worker = worker;
        _ = view.list_job.start(readList, .{worker});
        if (jobs.synchronous) view.takeList();
    }

    /// mostra a lista que a thread leu
    fn takeList(view: *View) void {
        if (!view.list_job.finished()) return;
        const worker = view.list_worker orelse return;
        view.list_worker = null;
        std.mem.swap(std.heap.ArenaAllocator, &view.list_arena, &worker.list_arena);
        view.entries = worker.entries;
        worker.destroyWorker();
        view.markGone();
        view.dropClonedRepos();
        if (view.selected >= view.rowCount()) view.selected = 0;
        if (view.list_again) {
            view.list_again = false;
            view.reloadList();
        }
    }

    fn readList(view: *View) void {
        _ = view.list_arena.reset(.free_all);
        const memory = view.list_arena.allocator();
        var roots: std.ArrayList([]const u8) = .empty;
        if (std.Io.Dir.cwd().openDir(view.io, view.base, .{ .iterate = true })) |dir_const| {
            var dir = dir_const;
            defer dir.close(view.io);
            var walker = dir.iterate();
            while (walker.next(view.io) catch null) |item| {
                if (item.kind != .directory or item.name[0] == '.') continue; // `.arquivados` e as escondidas
                roots.append(memory, std.fs.path.join(memory, &.{ view.base, item.name }) catch continue) catch {};
            }
        } else |_| {}
        const list_path = std.fs.path.join(memory, &.{ view.base, "lista.txt" }) catch "";
        if (std.Io.Dir.cwd().readFileAlloc(view.io, list_path, memory, .limited(1 << 16))) |text| {
            var lines = std.mem.tokenizeAny(u8, text, "\r\n");
            while (lines.next()) |line| {
                for (roots.items) |known| {
                    if (std.mem.eql(u8, known, line)) break;
                } else roots.append(memory, line) catch {};
            }
        } else |_| {}
        std.mem.sort([]const u8, roots.items, {}, struct {
            fn less(_: void, left: []const u8, right: []const u8) bool {
                return std.mem.lessThan(u8, left, right);
            }
        }.less);
        var entries: std.ArrayList(Entry) = .empty;
        // no navegador, a lista é a dos projetos do GitHub (abrir traz o projeto para a memória da página)
        if (!in_browser) for (roots.items) |root| if (view.entryOf(memory, root)) |entry| entries.append(memory, entry) catch {};
        view.entries = entries.items;
    }

    fn entryOf(view: *View, memory: std.mem.Allocator, root: []const u8) ?Entry {
        var git: versioning.GitProcess = .{ .io = view.io, .memory = memory, .root = root, .program = view.git_program, .timeout_seconds = 20, .remember = true };
        const overview = team.load(memory, view.io, git.versioning(), root) catch return null;
        var last: []const u8 = "—";
        var newest: ?*const delivery.Delivery = null;
        for (overview.deliveries) |*item| {
            if (newest == null or std.mem.order(u8, item.quando, newest.?.quando) == .gt) newest = item;
        }
        if (newest) |item| {
            const area = if (item.areaOf()) |known| known.label() else item.area;
            last = std.fmt.allocPrint(memory, "{s}, {s} ({s})", .{ shortDate(memory, item.quando), item.quem, area }) catch "—";
        }
        var outdated: usize = 0;
        for (overview.areas) |summary| if (summary.state == .desatualizado) {
            outdated += 1;
        };
        const status = overview.status;
        var state: []const u8 = "em dia";
        var tone: Tone = .ok;
        if (status.behind > 0) {
            state = "atrás do servidor";
            tone = .warning;
        } else if (status.ahead > 0) {
            state = std.fmt.allocPrint(memory, "{d} para enviar", .{status.ahead}) catch "para enviar";
            tone = .warning;
        } else if (outdated > 0) {
            state = std.fmt.allocPrint(memory, "{d} área{s} desatualizada{s}", .{ outdated, plural(outdated), plural(outdated) }) catch "desatualizado";
            tone = .muted;
        } else if (!status.has_remote) {
            state = "sem servidor";
            tone = .muted;
        }
        const github = team_account.githubName(git.getConfig("remote.origin.url") catch "") orelse "";
        return .{
            .github = github,
            .gone = false, // `markGone` confere com a última busca no GitHub
            .has_server = status.has_remote,
            .unsent = status.changed.len + status.ahead,
            .root = root,
            .name = overview.marker.nome,
            .owner = overview.marker.dono,
            .variants = overview.variants.len,
            .last = last,
            .state = state,
            .state_tone = tone,
            .areas = overview.areas,
        };
    }

    /// o projeto do GitHub `github` (dono/nome) não está entre os que a conta enxerga na última busca
    fn githubGone(view: *const View, github: []const u8) bool {
        if (!view.github_listed or github.len == 0) return false;
        for (view.github_all) |name| if (std.ascii.eqlIgnoreCase(name, github)) return false;
        return true;
    }

    /// depois de uma busca no GitHub, marca na lista os projetos do PC que sumiram de lá
    fn markGone(view: *View) void {
        for (@constCast(view.entries)) |*entry| {
            if (entry.gone or !view.githubGone(entry.github)) continue;
            entry.gone = true;
            entry.state = "apagado no GitHub";
            entry.state_tone = .warning;
        }
    }

    /// o projeto sumiu do GitHub: abrir mesmo assim, mantê-lo só no PC (sem servidor) ou tirá-lo da lista
    fn askGone(view: *View, entry: Entry) void {
        view.gone_root_len = @min(entry.root.len, view.gone_root.len);
        @memcpy(view.gone_root[0..view.gone_root_len], entry.root[0..view.gone_root_len]);
        var asked = popup.Popup.init(.question, "Projeto apagado no GitHub", gone_popup_tag);
        var line: [200]u8 = undefined;
        asked.addText(std.fmt.bufPrint(&line, "{s} não está mais no GitHub:", .{entry.github}) catch "o repositório não está mais no GitHub:");
        asked.addButton("Tirar da lista");
        asked.addButton("Manter só no PC");
        asked.addButton("Abrir");
        _ = popup.show(asked);
    }

    fn answerGone(view: *View, button: u8) void {
        const root = view.gone_root[0..view.gone_root_len];
        switch (button) {
            0 => view.archiveLocal(root),
            1 => {
                var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
                defer arena.deinit();
                var git: versioning.GitProcess = .{ .io = view.io, .memory = arena.allocator(), .root = root, .program = view.git_program };
                git.forgetRemote() catch return view.setMessage("não consegui tirar o servidor do projeto", .{});
                view.setMessage("o projeto ficou só neste PC (sem servidor); \"Enviar\" cria outro no GitHub", .{});
                view.reloadList();
            },
            else => view.openProject(root),
        }
    }

    /// tira o projeto da lista sem apagar nada: os da pasta dos projetos vão para `.arquivados/`, os de fora saem da
    /// `lista.txt`
    fn archiveLocal(view: *View, root: []const u8) void {
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer arena.deinit();
        const memory = arena.allocator();
        const parent = std.fs.path.dirname(root) orelse "";
        if (std.mem.eql(u8, parent, view.base)) {
            const archive = std.fs.path.join(memory, &.{ view.base, ".arquivados" }) catch return;
            std.Io.Dir.cwd().createDirPath(view.io, archive) catch {};
            const target = std.fs.path.join(memory, &.{ archive, std.fs.path.basename(root) }) catch return;
            std.Io.Dir.rename(std.Io.Dir.cwd(), root, std.Io.Dir.cwd(), target, view.io) catch
                return view.setMessage("não consegui mover para {s}", .{archive});
            view.setMessage("saiu da lista; a cópia está em {s}", .{target});
        } else {
            const list_path = std.fs.path.join(memory, &.{ view.base, "lista.txt" }) catch return;
            const text = std.Io.Dir.cwd().readFileAlloc(view.io, list_path, memory, .limited(1 << 16)) catch "";
            var kept: std.ArrayList(u8) = .empty;
            var lines = std.mem.tokenizeAny(u8, text, "\r\n");
            while (lines.next()) |line| if (!std.mem.eql(u8, line, root)) {
                kept.appendSlice(memory, line) catch return;
                kept.append(memory, '\n') catch return;
            };
            std.Io.Dir.cwd().writeFile(view.io, .{ .sub_path = list_path, .data = kept.items }) catch return;
            view.setMessage("saiu da lista (a pasta {s} continua no PC)", .{root});
        }
        view.reloadList();
    }

    fn listActions(view: *const View) []const ListAction {
        const in_hosting = [_]ListAction{ .new_project, .clone_url, .import_aero, .open_folder, .search_lan, .stop_host, .refresh_github, .logout };
        const in_alone = [_]ListAction{ .new_project, .clone_url, .import_aero, .open_folder, .search_lan, .host, .refresh_github, .logout };
        const out_hosting = [_]ListAction{ .new_project, .clone_url, .import_aero, .open_folder, .search_lan, .stop_host, .login };
        const out_alone = [_]ListAction{ .new_project, .clone_url, .import_aero, .open_folder, .search_lan, .host, .login };
        if (in_browser) {
            // no GitHub a página também cria projetos (repositório privado); no anfitrião da rede, só abre
            const logged_github = [_]ListAction{ .new_project, .import_aero, .refresh_github, .copy_entry, .logout };
            const logged = [_]ListAction{ .refresh_github, .copy_entry, .logout };
            if (view.login.len > 0 and view.web_server.len == 0) return &logged_github;
            const not_logged = [_]ListAction{.login};
            return if (view.login.len > 0) &logged else &not_logged;
        }
        const hosting = view.host_child != null;
        if (view.login.len > 0) return if (hosting) &in_hosting else &in_alone;
        return if (hosting) &out_hosting else &out_alone;
    }

    /// o texto de uma ação da lista; na página de um anfitrião da rede, entrar e sair são na rede dele
    fn captionOf(view: *const View, action: ListAction, buffer: [:0]u8) [:0]const u8 {
        if (view.web_server.len == 0) return actionCaption(action);
        return switch (action) {
            .login => widgets.format(buffer, "Entrar na rede de {s}…", .{view.web_server}),
            .refresh_github => "Procurar projetos",
            .logout => "Sair",
            else => actionCaption(action),
        };
    }

    /// os projetos do GitHub e da rede local que ainda não estão neste PC
    fn remoteRows(view: *const View) usize {
        return view.github_repos.len + view.lan_projects.len;
    }

    /// as linhas da tabela: os projetos deste PC, os do GitHub e os da rede (as ações ficam na barra lateral)
    fn rowCount(view: *const View) usize {
        return view.entries.len + view.remoteRows();
    }

    fn activateRow(view: *View, row: usize) void {
        if (row < view.entries.len) {
            if (view.entries[row].gone) return view.askGone(view.entries[row]);
            return view.openProject(view.entries[row].root);
        }
        if (row >= view.entries.len + view.github_repos.len and row < view.entries.len + view.remoteRows()) {
            view.pending_lan = row - view.entries.len - view.github_repos.len;
            const item = view.lan_projects[view.pending_lan];
            if (view.knowsServer(item.address)) return view.startJob(.lan_clone, item.name, "");
            view.prompt_kind = .lan_password;
            var question: [160]u8 = undefined;
            view.prompt.show("Entrar no servidor", std.fmt.bufPrint(&question, "senha da equipe de {s}", .{item.server}) catch "senha da equipe", "");
            return;
        }
        if (row < view.entries.len + view.remoteRows()) {
            const repo_item = view.github_repos[row - view.entries.len];
            if (in_browser) {
                var root_buffer: [300]u8 = undefined;
                const root = std.fmt.bufPrint(&root_buffer, "{s}/{s}", .{ web_github.projects_root, repo_item.name }) catch return;
                view.setMessage("abrindo {s}…", .{repo_item.full_name});
                return web_github.request(.{ .op = "abrir", .repositorio = repo_item.full_name, .raiz = root, .variante = "" });
            }
            var folder: [1024]u8 = undefined;
            const path = std.fmt.bufPrint(&folder, "{s}{c}{s}", .{ view.base, std.fs.path.sep, repo_item.name }) catch return;
            std.Io.Dir.cwd().createDirPath(view.io, view.base) catch {};
            return view.startJob(.clone, path, repo_item.clone_url);
        }
    }

    /// pergunta se tira da lista ou apaga deste PC o projeto `entry` (o servidor, se houver, fica como está)
    fn askRemove(view: *View, entry: Entry) void {
        view.gone_root_len = @min(entry.root.len, view.gone_root.len);
        @memcpy(view.gone_root[0..view.gone_root_len], entry.root[0..view.gone_root_len]);
        var asked = popup.Popup.init(.warning, "Excluir projeto", remove_popup_tag);
        var line: [200]u8 = undefined;
        asked.addText(std.fmt.bufPrint(&line, "{s}", .{entry.root}) catch entry.name);
        if (entry.unsent > 0) asked.addText(std.fmt.bufPrint(&line, "{d} mudança(s) não enviada(s) se perdem ao apagar", .{entry.unsent}) catch "há mudanças não enviadas");
        asked.addButton("Apagar do PC");
        asked.addButton("Tirar da lista");
        asked.addButton("Cancelar");
        _ = popup.show(asked);
    }

    fn answerRemove(view: *View, button: u8) void {
        const root = view.gone_root[0..view.gone_root_len];
        switch (button) {
            0 => {
                std.Io.Dir.cwd().deleteTree(view.io, root) catch |err| {
                    // no Windows o git deixa arquivos só de leitura: sem apagar, o projeto vai para os arquivados
                    view.archiveLocal(root);
                    return view.setMessage("não apagou ({s}); foi para os arquivados", .{@errorName(err)});
                };
                view.forgetListed(root);
                view.setMessage("apagado deste PC: {s}", .{std.fs.path.basename(root)});
                view.selected = 0;
                view.reloadList();
            },
            1 => view.archiveLocal(root),
            else => {},
        }
    }

    /// tira `root` da `lista.txt` (os projetos de fora da pasta padrão)
    fn forgetListed(view: *View, root: []const u8) void {
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer arena.deinit();
        const memory = arena.allocator();
        const list_path = std.fs.path.join(memory, &.{ view.base, "lista.txt" }) catch return;
        const text = std.Io.Dir.cwd().readFileAlloc(view.io, list_path, memory, .limited(1 << 16)) catch return;
        var kept: std.ArrayList(u8) = .empty;
        var lines = std.mem.tokenizeAny(u8, text, "\r\n");
        while (lines.next()) |line| if (!std.mem.eql(u8, line, root)) {
            kept.appendSlice(memory, line) catch return;
            kept.append(memory, '\n') catch return;
        };
        std.Io.Dir.cwd().writeFile(view.io, .{ .sub_path = list_path, .data = kept.items }) catch {};
    }

    /// faz uma ação da lista (os botões de baixo dela; Entrar e Sair também vêm das Configurações)
    fn runAction(view: *View, action: ListAction) void {
        switch (action) {
            .clone_url => {
                view.prompt_kind = .clone_url;
                view.prompt.show("Abrir de um endereço", "endereço do repositório (servidor, GitHub, pasta)", "");
            },
            .import_aero => {
                if (in_browser) return web_github.request(.{ .op = "escolher_aero" }); // o seletor do navegador
                view.file_kind = .import_new;
                view.files.show("Importar .aero", homeOr(view), &.{".aero"});
            },
            .open_folder => {
                view.file_kind = .open_folder;
                view.files.show("Abrir pasta (a marca aircraftsim.zon)", homeOr(view), &.{".zon"});
            },
            .new_project => {
                view.prompt_kind = .new_project;
                view.prompt.show("Novo projeto", "nome do projeto", "");
            },
            // o login é sempre pelo navegador: com o aplicativo do GitHub, a página do código (que já vai copiado);
            // sem ele, a página que cria o token já preenchido, e o token colado volta aqui
            .login => if (view.web_server.len > 0) {
                view.prompt_kind = .web_name;
                var title: [120]u8 = undefined;
                view.prompt.show(std.fmt.bufPrint(&title, "Entrar na rede de {s}", .{view.web_server}) catch "Entrar na rede", "seu nome (aparece nas entregas)", "");
            } else if (view.client_id.len > 0 and !in_browser) {
                view.device_opened = false;
                view.startJob(.login_device, "", "");
            } else {
                openBrowser(view, token_page);
                view.setMessage("a página do GitHub abriu no navegador (o link também está copiado: Ctrl+V na barra de endereço)", .{});
                view.prompt_kind = .token;
                view.prompt.show("Entrar no GitHub", "cole o token que o GitHub mostrou (começa com ghp_)", "");
            },
            .refresh_github => if (in_browser) web_github.request(.{ .op = "projetos" }) else view.startJob(.list_github, "", ""),
            .search_lan => view.startJob(.lan_search, "", ""),
            .host => view.startJob(.host_start, "", ""),
            .stop_host => view.stopHosting(),
            .copy_entry => view.copyEntryCode(),
            .logout => {
                if (in_browser) web_github.request(.{ .op = "sair" });
                if (view.account) |where| team_account.forgetToken(view.account_arena.allocator(), view.io, where);
                view.login = "";
                view.github_repos = &.{};
                view.setMessage("saiu do GitHub", .{});
            },
        }
    }

    fn drawList(view: *View, ui: *widgets.Ui, width: f32, height: f32) bool {
        // a lista sai em desenho de planta, como a tela inicial; as janelas (arquivos, nomes) voltam ao tema comum
        blueprint.background(width, height);
        const normal_colors = theme.colors;
        theme.colors = blueprint.palette();
        const drawn = view.drawListBody(ui, width, height);
        theme.colors = normal_colors;
        view.drawWindows(ui, width, height);
        return drawn;
    }

    /// as ações da lista em grupos, como na barra do painel: o projeto, a rede e a conta
    const action_groups = [_]struct { caption: [:0]const u8, actions: []const ListAction }{
        .{ .caption = "A · PROJETO", .actions = &.{ .new_project, .import_aero, .open_folder, .clone_url } },
        .{ .caption = "B · REDE", .actions = &.{ .search_lan, .host, .stop_host, .refresh_github } },
        .{ .caption = "C · CONTA", .actions = &.{ .login, .copy_entry, .logout } },
    };

    /// a barra lateral da lista: as ações em grupos (só as que valem agora)
    fn drawListSidebar(view: *View, ui: *widgets.Ui, area: rl.Rectangle, modal: bool) void {
        rl.drawRectangleRec(.{ .x = area.x + area.width - 1.5, .y = area.y, .width = 1.5, .height = area.height }, blueprint.line);
        const mono = ui.fonts.mono;
        const left = area.x + 14;
        const right = area.x + area.width - 14;
        blueprint.teamSymbol(left + 4, area.y + 16, 44);
        theme.text(ui.fonts.bold, "Projetos", left + 60, area.y + 26, 24, blueprint.ink);
        var y = area.y + 84;
        const row_height: f32 = 38;
        const available = view.listActions();
        for (action_groups) |group| {
            var shown: usize = 0;
            for (group.actions) |action| shown += @intFromBool(std.mem.indexOfScalar(ListAction, available, action) != null);
            if (shown == 0) continue;
            theme.text(mono, group.caption, left + 8, y, 12, blueprint.muted);
            y += 22;
            blueprint.dashed(left, right, y, blueprint.faint);
            y += 8;
            for (group.actions) |action| {
                if (std.mem.indexOfScalar(ListAction, available, action) == null) continue;
                const rect: rl.Rectangle = .{ .x = left, .y = y, .width = right - left, .height = row_height };
                if (!modal and ui.hovering(rect)) rl.drawRectangleRec(rect, blueprint.hover);
                var cell: [120:0]u8 = undefined;
                theme.text(ui.fonts.regular, view.captionOf(action, &cell), rect.x + 12, rect.y + 10, 16, blueprint.ink);
                if (!modal and ui.clickedIn(rect)) view.runAction(action);
                y += row_height + 2;
            }
            y += 16;
        }
    }

    fn drawListBody(view: *View, ui: *widgets.Ui, width: f32, height: f32) bool {
        const font = ui.fonts.regular;
        const ink_color = theme.colors.ink;
        const muted = theme.colors.muted;
        const modal = view.files.open or view.prompt.open or view.loggingIn() or view.publish_open or view.plan_form.open or view.variant_form.open or view.team_roles.people != null or popup.active();
        const rows = view.rowCount();
        if (!modal) {
            if (rows > 0) {
                if (rl.isKeyPressed(.down) or rl.isKeyPressedRepeat(.down)) view.selected = (view.selected + 1) % rows;
                if (rl.isKeyPressed(.up) or rl.isKeyPressedRepeat(.up)) view.selected = (view.selected + rows - 1) % rows;
                if (rl.isKeyPressed(.enter) or rl.isKeyPressed(.kp_enter)) view.activateRow(view.selected);
                if (rl.isKeyPressed(.delete) and view.selected < view.entries.len) view.askRemove(view.entries[view.selected]);
            }
            if (rl.isKeyPressed(.escape)) return true;
            if (rl.isKeyPressed(.f5)) view.reloadList();
        }
        const side_width: f32 = 260;
        view.drawListSidebar(ui, .{ .x = 0, .y = 0, .width = side_width, .height = height }, modal);
        const left = side_width + 32;
        const usable = width - left - 32;
        var line_buffer: [400:0]u8 = undefined;
        var cell_account: [120:0]u8 = undefined;
        const account_text = if (view.web_server.len > 0)
            (if (view.login.len > 0) widgets.format(&cell_account, "{s} na rede de {s}", .{ view.login, view.web_server }) else widgets.format(&cell_account, "rede de {s}", .{view.web_server}))
        else if (view.login.len > 0) widgets.format(&cell_account, "conta: {s} (GitHub)", .{view.login}) else "sem conta do GitHub";
        const subtitle = if (in_browser)
            widgets.format(&line_buffer, "{s} · {d} projeto{s}", .{ account_text, view.github_repos.len, plural(view.github_repos.len) })
        else
            widgets.format(&line_buffer, "{s} · {s} · {d} projeto{s}", .{ account_text, view.base, view.entries.len, plural(view.entries.len) });
        theme.text(ui.fonts.bold, "Projetos da equipe", left, 26, 26, theme.colors.accent);
        view.modeButton(ui, width - 32, modal);
        theme.text(font, subtitle, left, 62, 15, muted);
        const row_height: f32 = 36;
        const columns = [_]f32{ 0, 0.28, 0.42, 0.52, 0.78 };
        const headers = [_][:0]const u8{ "projeto", "dono", "variantes", "última entrega", "estado" };
        var y: f32 = 108;
        for (headers, columns) |caption, fraction| theme.text(ui.fonts.mono, caption, left + 10 + fraction * usable, y, 13, muted);
        y += 26;
        blueprint.dashed(left, left + usable, y - 4, blueprint.faint);
        if (rows == 0) theme.text(font, "nenhum projeto neste PC", left + 10, y + 12, 17, muted);
        const remove_width: f32 = 84;
        for (0..rows) |row| {
            const rect: rl.Rectangle = .{ .x = left, .y = y, .width = usable, .height = row_height };
            const hovered = !modal and ui.hovering(rect);
            if (hovered and (rl.getMouseDelta().x != 0 or rl.getMouseDelta().y != 0)) view.selected = row;
            const active = row == view.selected;
            if (active) widgets.rounded(rect, 6, theme.colors.selected);
            const ink = ink_color;
            var cell: [200:0]u8 = undefined;
            var remove_hit = false;
            if (row < view.entries.len) {
                const entry = view.entries[row];
                theme.text(font, widgets.format(&cell, "{s}", .{entry.name}), left + 10, y + 9, 17, ink);
                theme.text(font, widgets.format(&cell, "{s}", .{entry.owner}), left + 10 + columns[1] * usable, y + 9, 17, ink);
                theme.text(font, widgets.format(&cell, "{d}", .{entry.variants}), left + 10 + columns[2] * usable, y + 9, 17, ink);
                var fitted_buffer: [200]u8 = undefined;
                theme.text(font, widgets.fitted(font, widgets.format(&cell, "{s}", .{entry.last}), 17, (columns[4] - columns[3]) * usable - 16, &fitted_buffer), left + 10 + columns[3] * usable, y + 9, 17, ink);
                theme.text(font, widgets.format(&cell, "{s}", .{entry.state}), left + 10 + columns[4] * usable, y + 9, 17, entry.state_tone.color());
                // "Excluir" no fim da linha escolhida (ou sob o mouse); Delete faz o mesmo
                if (!in_browser and (active or hovered)) {
                    const remove_rect: rl.Rectangle = .{ .x = rect.x + rect.width - remove_width - 6, .y = y + 5, .width = remove_width, .height = row_height - 10 };
                    const over = !modal and ui.hovering(remove_rect);
                    remove_hit = !modal and ui.clickedIn(remove_rect);
                    if (blueprint.button(ui.fonts.mono, remove_rect, "EXCLUIR", false, over, remove_hit)) view.askRemove(entry);
                }
            } else if (row >= view.entries.len + view.github_repos.len) {
                const item = view.lan_projects[row - view.entries.len - view.github_repos.len];
                theme.text(font, widgets.format(&cell, "{s}", .{item.name}), left + 10, y + 9, 17, ink);
                theme.text(font, widgets.format(&cell, "{s}", .{item.server}), left + 10 + columns[1] * usable, y + 9, 17, ink);
                theme.text(font, "na rede local", left + 10 + columns[4] * usable, y + 9, 17, muted);
            } else {
                const repo_item = view.github_repos[row - view.entries.len];
                theme.text(font, widgets.format(&cell, "{s}", .{repo_item.name}), left + 10, y + 9, 17, ink);
                theme.text(font, widgets.format(&cell, "{s}", .{repo_item.owner}), left + 10 + columns[1] * usable, y + 9, 17, ink);
                theme.text(font, widgets.format(&cell, "{s}", .{if (repo_item.pushed_at.len >= 10) shortDay(repo_item.pushed_at) else "—"}), left + 10 + columns[3] * usable, y + 9, 17, ink);
                theme.text(font, if (view.web_server.len > 0) "na rede" else "no GitHub", left + 10 + columns[4] * usable, y + 9, 17, muted);
            }
            if (!modal and !remove_hit and ui.clickedIn(rect)) {
                view.selected = row;
                view.activateRow(row);
            }
            y += row_height;
        }
        // as áreas do projeto escolhido
        if (view.selected < view.entries.len) {
            const entry = view.entries[view.selected];
            var x = left;
            var cell: [120:0]u8 = undefined;
            x += drawText(font, widgets.format(&cell, "{s}:", .{entry.name}), x, y + 18, 15, muted) + 12;
            for (entry.areas) |summary| {
                x += drawText(font, widgets.format(&cell, "{s}", .{summary.area.label()}), x, y + 18, 15, muted) + 8;
                rl.drawCircleV(.{ .x = x + 4, .y = y + 26 }, 5, areaStateColor(summary.state));
                x += 22;
            }
        }
        if (view.host_info) |host| {
            var cell: [300:0]u8 = undefined;
            var url_buffer: [200]u8 = undefined;
            const url = std.fmt.bufPrint(&url_buffer, "http://{s}", .{host.address}) catch "";
            const qr_top = y + 50;
            const qr_size = widgets.qrCode(url, left, qr_top, 4);
            const text_left = left + qr_size + 24;
            theme.text(font, widgets.format(&cell, "hospedando: {s}", .{host.name}), text_left, qr_top + 6, 17, ink_color);
            // o endereço e a senha: clicar na linha (ou no "Copiar" ao lado) copia
            view.copyLine(ui, font, widgets.format(&cell, "{s}", .{url}), url, "endereço", text_left, qr_top + 32, muted, modal);
            view.copyLine(ui, font, widgets.format(&cell, "senha da equipe: {s}", .{host.password}), host.password, "senha", text_left, qr_top + 64, theme.colors.warning, modal);
            theme.text(font, widgets.format(&cell, "{s}", .{host.folder}), text_left, qr_top + 100, 14, muted);
        }
        view.readHostInfo();
        theme.text(font, std.mem.sliceTo(&view.message, 0), left, height - 56, 14, muted);
        theme.text(font, if (in_browser) "setas: escolher    Enter: abrir    F5: reler    Esc: voltar" else "setas: escolher    Enter: abrir    Delete: excluir    F5: reler    Esc: voltar", left, height - 30, 14, muted);
        return false;
    }

    /// uma linha de texto que copia `value` ao clicar nela ou no botão "Copiar" ao lado
    fn copyLine(view: *View, ui: *widgets.Ui, font: rl.Font, shown: [:0]const u8, value: []const u8, what: []const u8, x: f32, y: f32, color: rl.Color, modal: bool) void {
        const text_width = theme.textWidth(font, shown, 17);
        const line_rect: rl.Rectangle = .{ .x = x - 6, .y = y - 4, .width = text_width + 12, .height = 28 };
        const button_rect: rl.Rectangle = .{ .x = x + text_width + 16, .y = y - 4, .width = 78, .height = 28 };
        if (!modal and ui.hovering(line_rect)) rl.drawRectangleRec(line_rect, blueprint.hover);
        theme.text(font, shown, x, y, 17, color);
        const font_mono = ui.fonts.mono;
        const pressed = blueprint.button(font_mono, button_rect, "COPIAR", false, !modal and ui.hovering(button_rect), !modal and ui.clickedIn(button_rect));
        if (modal or !(pressed or ui.clickedIn(line_rect))) return;
        var copy_buffer: [256:0]u8 = undefined;
        rl.setClipboardText(widgets.format(&copy_buffer, "{s}", .{value}));
        view.setMessage("{s} copiado", .{what});
    }

    // ------------------------------------------------------------------ projeto aberto

    /// pede o nome de um projeto novo (o "+ Novo projeto" da tela inicial)
    pub fn askNewProject(view: *View) void {
        view.ensureStarted();
        view.prompt_kind = .new_project;
        view.prompt.show("Novo projeto", "nome do projeto", "");
    }

    /// a tela "Configurações" da tela inicial (no desenho de planta): entrar e sair do GitHub e do Google deste PC,
    /// e o arquivo do aplicativo do Google. Devolve verdadeiro quando é para voltar à tela inicial
    pub fn drawSettings(view: *View, ui: *widgets.Ui, width: f32, height: f32) bool {
        view.ensureStarted();
        view.poll();
        blueprint.background(width, height);
        const mono = ui.fonts.mono;
        const frame = blueprint.sheet(width, height, 24);
        const left = frame.x + 28;
        const right = frame.x + frame.width - 28;
        const modal = view.prompt.open or view.files.open or view.loggingIn() or (view.job.running() and view.job_kind == .google_login);
        var back = false;

        theme.text(ui.fonts.bold, "CONFIGURAÇÕES", left, frame.y + 20, 22, blueprint.ink);
        const back_rect: rl.Rectangle = .{ .x = right - 120, .y = frame.y + 12, .width = 120, .height = 40 };
        if (blueprint.button(mono, back_rect, "← INÍCIO", false, !modal and ui.hovering(back_rect), !modal and ui.clickedIn(back_rect))) back = true;
        if (!modal and rl.isKeyPressed(.escape)) back = true;
        blueprint.rule(frame.x, frame.x + frame.width, frame.y + 64, blueprint.line);

        const column_width = @min((right - left - 40) / 2, 620);
        const top = frame.y + 100;
        var cell: [200:0]u8 = undefined;
        var second: [200:0]u8 = undefined;

        // GitHub: a conta que versiona e assina as entregas
        {
            const x = left;
            theme.text(mono, "A · GITHUB", x, top, 14, blueprint.ink);
            blueprint.dashed(x, x + column_width, top + 28, blueprint.faint);
            const logged = view.login.len > 0;
            theme.text(ui.fonts.bold, if (logged) widgets.format(&cell, "{s}", .{view.login}) else "sem conta", x, top + 48, 24, blueprint.ink);
            theme.text(mono, if (logged) "CONTA DESTE PC" else if (view.client_id.len > 0) "ENTRA PELO NAVEGADOR, COM UM CÓDIGO" else "ENTRA COM UM TOKEN DO GITHUB", x, top + 84, 12, blueprint.muted);
            const rect: rl.Rectangle = .{ .x = x, .y = top + 120, .width = 200, .height = 40 };
            if (blueprint.button(mono, rect, if (logged) "SAIR DO GITHUB" else "ENTRAR NO GITHUB", !logged, !modal and ui.hovering(rect), !modal and ui.clickedIn(rect)))
                view.runAction(if (logged) .logout else .login);
            // o código de entrada deste PC: a pessoa manda ao dono, que cola no "Convidar…"
            const code_rect: rl.Rectangle = .{ .x = x, .y = top + 176, .width = 320, .height = 40 };
            if (blueprint.button(mono, code_rect, "COPIAR MEU CÓDIGO DE ENTRADA", false, !modal and ui.hovering(code_rect), !modal and ui.clickedIn(code_rect))) view.copyEntryCode();
        }

        // Google: a agenda das reuniões (o aplicativo e a conta ficam só neste PC)
        {
            const x = left + column_width + 40;
            theme.text(mono, "B · GOOGLE AGENDA", x, top, 14, blueprint.ink);
            blueprint.dashed(x, x + column_width, top + 28, blueprint.faint);
            const ready = view.google.client_id.len > 0 and view.google.client_secret.len > 0;
            const signed = view.google_email.len > 0;
            theme.text(ui.fonts.bold, if (signed) widgets.format(&cell, "{s}", .{view.google_email}) else "sem conta", x, top + 48, 24, blueprint.ink);
            theme.text(mono, if (ready) "APLICATIVO: PRONTO" else widgets.format(&second, "APLICATIVO: FALTA O {s}", .{google_client_file}), x, top + 84, 12, if (ready) blueprint.muted else blueprint.warning);
            const sign_rect: rl.Rectangle = .{ .x = x, .y = top + 120, .width = 200, .height = 40 };
            if (signed) {
                if (blueprint.button(mono, sign_rect, "SAIR DO GOOGLE", false, !modal and ui.hovering(sign_rect), !modal and ui.clickedIn(sign_rect))) view.googleLogout();
            } else if (ready) {
                if (blueprint.button(mono, sign_rect, "ENTRAR NO GOOGLE", true, !modal and ui.hovering(sign_rect), !modal and ui.clickedIn(sign_rect))) view.startJob(.google_login, "", "");
            }
            const file_rect: rl.Rectangle = .{ .x = if (signed or ready) x + 216 else x, .y = top + 120, .width = 260, .height = 40 };
            if (blueprint.button(mono, file_rect, if (ready) "TROCAR O ARQUIVO DO APP…" else "ESCOLHER O ARQUIVO DO APP…", !ready, !modal and ui.hovering(file_rect), !modal and ui.clickedIn(file_rect))) {
                view.file_kind = .google_client;
                view.files.show("Arquivo do aplicativo do Google (.json)", homeOr(view), &.{".json"});
            }
        }

        // onde ficam as contas e o arquivo do aplicativo (só neste PC)
        if (view.account) |where| theme.text(mono, widgets.format(&cell, "GUARDADO EM {s}", .{where.dir}), left, top + 250, 12, blueprint.muted);
        theme.text(mono, std.mem.sliceTo(&view.message, 0), left, frame.y + frame.height - 30, 13, blueprint.muted);
        view.drawWindows(ui, width, height);
        return back and !modal;
    }

    /// copia o JSON do aplicativo do Google (o que o Google Cloud baixa) para a pasta de configuração deste PC
    fn installGoogleClient(view: *View, path: []const u8) void {
        const where = view.account orelse return view.setMessage("sem a pasta de configuração deste PC", .{});
        const memory = view.account_arena.allocator();
        const text = std.Io.Dir.cwd().readFileAlloc(view.io, path, memory, .limited(1 << 16)) catch return view.setMessage("não abriu {s}", .{path});
        const client = googleClient(memory, text) catch return view.setMessage("não é o JSON do Google Cloud (\"App para computador\")", .{});
        if (client.client_id.len == 0 or client.client_secret.len == 0) return view.setMessage("o JSON não tem o id e a chave do aplicativo", .{});
        std.Io.Dir.cwd().createDirPath(view.io, where.dir) catch {};
        const target = std.fs.path.join(memory, &.{ where.dir, google_client_file }) catch return;
        std.Io.Dir.cwd().writeFile(view.io, .{ .sub_path = target, .data = text }) catch return view.setMessage("não gravou {s}", .{target});
        view.google.client_id = client.client_id;
        view.google.client_secret = client.client_secret;
        view.setMessage("aplicativo do Google pronto neste PC", .{});
    }

    /// lê a lista dos projetos na primeira vez (a tela inicial mostra a tabela antes de abrir a aba)
    pub fn ensureStarted(view: *View) void {
        if (view.started) return view.takeList(); // a tela inicial mostra a lista sem abrir os Projetos
        view.started = true;
        view.reloadList();
    }

    /// confere, em segundo plano e de tempos em tempos, se os projetos com servidor têm mudanças novas lá; quando
    /// a conferência acaba, abre um aviso por projeto com chegada nova, com o botão para atualizar (a cada quadro)
    pub fn watch(view: *View) void {
        if (in_browser or !view.started) return;
        view.watchEntries();
        view.watchLocked();
        if (view.watch_job.finished()) view.noticeArrivals();
        if (view.watch_job.running() or view.job.running()) return;
        const now = rl.getTime();
        if (view.watch_started) |last| if (now - last < watch_interval_seconds) return;
        view.watch_started = now;
        _ = view.watch_arena.reset(.free_all);
        const memory = view.watch_arena.allocator();
        var roots: std.ArrayList([]const u8) = .empty;
        for (view.entries) |entry| roots.append(memory, memory.dupe(u8, entry.root) catch continue) catch {};
        view.watch_roots = roots.items;
        view.watch_found = &.{};
        _ = view.watch_job.start(watchThread, .{view});
    }

    /// com um projeto do GitHub aberto por um capitão: de tempos em tempos procura chaves novas nas contas de quem tem
    /// acesso a ele lá. A de quem já é da equipe entra sozinha; a de outra pessoa pergunta antes (a cada quadro)
    fn watchEntries(view: *View) void {
        if (view.admit_job.finished()) view.admitKeys();
        if (view.admit_job.running() or view.job.running() or view.working() or !view.open) return;
        const overview = view.overview orelse return;
        if (!overview.owner or view.team_key == null or view.login.len == 0) return;
        const now = rl.getTime();
        if (view.admit_started) |last| if (now - last < admit_interval_seconds and std.mem.eql(u8, view.admit_root, view.root)) return;
        view.admit_started = now;
        view.admit_found = &.{};
        view.admit_invited = &.{};
        view.admit_accepted = &.{};
        view.admit_teams = &.{};
        _ = view.admit_arena.reset(.free_all);
        const memory = view.admit_arena.allocator();
        view.admit_root = memory.dupe(u8, view.root) catch return;
        const teams = memory.alloc(team_account.OrgTeam, view.plan.team.times.len) catch return;
        for (teams, view.plan.team.times) |*slot, item| slot.* = .{ .name = "", .slug = memory.dupe(u8, item.time) catch return };
        view.admit_teams = teams;
        _ = view.admit_job.start(admitThread, .{view});
    }

    fn admitThread(view: *View) void {
        const memory = view.admit_arena.allocator();
        const where = view.account orelse return;
        var git: versioning.GitProcess = .{ .io = view.io, .memory = memory, .root = view.admit_root, .program = view.git_program, .timeout_seconds = 20 };
        const full_name = team_account.githubName(git.getConfig("remote.origin.url") catch return) orelse return;
        const token = team_account.loadToken(memory, view.io, where) orelse return;
        var client = view.httpClient(memory);
        defer client.deinit();
        view.admit_accepted = team_account.writers(memory, &client, token, full_name) catch return;
        view.admit_invited = team_account.invited(memory, &client, token, full_name) catch &.{};
        const owner = full_name[0 .. std.mem.indexOfScalar(u8, full_name, '/') orelse 0];
        const teams = memory.dupe(team_account.OrgTeam, view.admit_teams) catch return;
        for (teams) |*item| item.members = team_account.teamMembers(memory, &client, token, owner, item.slug) catch &.{};
        view.admit_teams = teams;
        view.admit_found = team_account.accountKeys(memory, &client, token, view.admit_accepted) catch return;
    }

    /// recolhe as chaves achadas: a nova de quem já é da equipe é aprovada na hora
    fn admitKeys(view: *View) void {
        if (!view.open or !std.mem.eql(u8, view.admit_root, view.root)) return;
        view.showAccess();
        if (view.job.running() or view.working() or view.ready != null or view.plan_form.open or view.prompt.open or popup.active()) return;
        if (view.takeTeamMembers()) return;
        for (view.admit_found) |found| if (view.admitKey(found)) return; // uma por vez: aprovar relê o projeto
    }

    /// quem está num time ligado ao projeto e ainda não é da equipe ganha a ficha, com as áreas do time; falso se
    /// não havia ninguém novo
    fn takeTeamMembers(view: *View) bool {
        const memory = view.arena.allocator();
        var team_file = view.plan.team;
        var list: std.ArrayList(team_plan.Member) = .empty;
        list.appendSlice(memory, team_file.membros) catch return false;
        for (team_file.times) |linked| for (view.admit_teams) |current| {
            if (std.mem.eql(u8, linked.time, current.slug)) addPeople(memory, &list, current.members, linked, view.login) catch return false;
        };
        const count = list.items.len - team_file.membros.len;
        if (count == 0) return false;
        team_file.membros = list.items;
        var message: [80]u8 = undefined;
        view.writePlan(.{ .team = team_file }, std.fmt.bufPrint(&message, "Equipe: {d} do GitHub", .{count}) catch "Equipe");
        return true;
    }

    /// junta em `list` as contas `people` do time `linked` que ainda não têm ficha (nem foram tiradas, nem são `own`)
    fn addPeople(memory: std.mem.Allocator, list: *std.ArrayList(team_plan.Member), people: []const []const u8, linked: team_plan.GithubTeam, own: []const u8) !void {
        for (people) |login| {
            if (std.ascii.eqlIgnoreCase(login, own)) continue;
            const known = for (list.items) |item| {
                if (std.ascii.eqlIgnoreCase(item.github, login)) break true;
            } else for (linked.fora) |out| {
                if (std.ascii.eqlIgnoreCase(out, login)) break true;
            } else false;
            if (known) continue;
            const name = try memory.dupe(u8, login);
            try list.append(memory, .{ .nome = name, .github = name, .areas = linked.areas });
        }
    }

    /// liga ao projeto o time `chosen` da organização: ele ganha acesso no GitHub e quem está nele entra na equipe
    fn linkTeam(view: *View, chosen: team_plan.GithubTeam) void {
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer arena.deinit();
        const memory = arena.allocator();
        const linked = copyOf(team_plan.GithubTeam, memory, chosen) catch return;
        const full_name = team_account.githubName(view.origin) orelse return;
        var team_file = view.plan.team;
        var teams: std.ArrayList(team_plan.GithubTeam) = .empty;
        for (team_file.times) |item| if (!std.mem.eql(u8, item.time, linked.time)) teams.append(memory, item) catch return;
        teams.append(memory, linked) catch return;
        var list: std.ArrayList(team_plan.Member) = .empty;
        list.appendSlice(memory, team_file.membros) catch return;
        for (view.people_teams) |item| if (std.mem.eql(u8, item.slug, linked.time)) addPeople(memory, &list, item.members, linked, view.login) catch return;
        team_file.times = teams.items;
        team_file.membros = list.items;
        view.writePlan(.{ .team = team_file }, "Equipe");
        view.startJob(.github_team, full_name, linked.time);
    }

    /// abre a janela do convite e busca, por trás, as pessoas e os times da organização dona do projeto
    fn openInvite(view: *View) void {
        view.plan_form.show(.invite, plan_tabs.today(view.io));
        if (in_browser or view.people_job.active) return;
        if (view.login.len == 0) {
            view.people_note = "entre no GitHub para ver a lista";
            return;
        }
        _ = view.people_arena.reset(.free_all);
        view.people = &.{};
        view.people_teams = &.{};
        view.people_root = view.people_arena.allocator().dupe(u8, view.root) catch "";
        view.people_note = "procurando…";
        _ = view.people_job.start(peopleThread, .{view});
    }

    fn peopleThread(view: *View) void {
        const memory = view.people_arena.allocator();
        const where = view.account orelse return;
        const token = team_account.loadToken(memory, view.io, where) orelse return;
        var client = view.httpClient(memory);
        defer client.deinit();
        var git: versioning.GitProcess = .{ .io = view.io, .memory = memory, .root = view.people_root, .program = view.git_program, .timeout_seconds = 20 };
        const full_name = team_account.githubName(git.getConfig("remote.origin.url") catch "") orelse "";
        const owner = full_name[0 .. std.mem.indexOfScalar(u8, full_name, '/') orelse 0];
        var people: std.ArrayList([]const u8) = .empty;
        // num projeto da organização, os times e as pessoas dela; num projeto da conta, as pessoas das organizações
        // de que a conta participa
        if (owner.len > 0 and !std.ascii.eqlIgnoreCase(owner, view.login)) {
            if (team_account.organizationTeams(memory, &client, token, owner)) |found| {
                const teams = memory.dupe(team_account.OrgTeam, found) catch return;
                for (teams) |*item| item.members = team_account.teamMembers(memory, &client, token, owner, item.slug) catch &.{};
                view.people_teams = teams;
            } else |_| {}
            people.appendSlice(memory, team_account.organizationMembers(memory, &client, token, owner) catch &.{}) catch return;
        } else for (team_account.organizations(memory, &client, token) catch &.{}) |organization| {
            for (team_account.organizationMembers(memory, &client, token, organization) catch &.{}) |login| {
                const known = for (people.items) |item| {
                    if (std.mem.eql(u8, item, login)) break true;
                } else std.ascii.eqlIgnoreCase(login, view.login);
                if (!known) people.append(memory, login) catch return;
            }
        }
        view.people = people.items;
    }

    /// (a cada quadro, com o convite aberto) entrega à janela as listas prontas e, quando a pessoa para de digitar,
    /// busca no GitHub as contas parecidas
    fn feedInvite(view: *View) void {
        const form = &view.plan_form;
        if (form.kind != .invite) return;
        if (view.people_job.finished()) view.people_note = "";
        if (!view.people_job.active) {
            form.people = view.people;
            form.teams = view.people_teams;
        }
        form.people_note = view.people_note;
        _ = view.search_job.finished();
        if (view.search_job.active) return;
        form.found = view.search_found;
        const typed = std.mem.trim(u8, std.mem.sliceTo(&form.github, 0), " @");
        const now = rl.getTime();
        if (typed.len < 3 or typed.len > view.search_typed.len or view.login.len == 0 or in_browser) return;
        if (!std.mem.eql(u8, typed, view.search_typed[0..view.search_typed_len])) {
            @memcpy(view.search_typed[0..typed.len], typed);
            view.search_typed_len = typed.len;
            view.search_since = now;
            view.search_pending = true;
            return;
        }
        if (!view.search_pending or now - view.search_since < 0.7) return;
        view.search_pending = false;
        form.found = &.{};
        view.search_found = &.{};
        _ = view.search_arena.reset(.free_all);
        view.search_text = view.search_arena.allocator().dupe(u8, typed) catch return;
        _ = view.search_job.start(searchThread, .{view});
    }

    fn searchThread(view: *View) void {
        const memory = view.search_arena.allocator();
        const where = view.account orelse return;
        const token = team_account.loadToken(memory, view.io, where) orelse return;
        var client = view.httpClient(memory);
        defer client.deinit();
        view.search_found = team_account.searchAccounts(memory, &client, token, view.search_text) catch &.{};
    }

    /// uma cópia de `value` (com os textos) em `memory`
    fn copyOf(comptime T: type, memory: std.mem.Allocator, value: T) !T {
        var out = value;
        inline for (std.meta.fields(T)) |field| switch (field.type) {
            []const u8 => @field(out, field.name) = try memory.dupe(u8, @field(value, field.name)),
            []const []const u8 => {
                const list = try memory.alloc([]const u8, @field(value, field.name).len);
                for (list, @field(value, field.name)) |*slot, text| slot.* = try memory.dupe(u8, text);
                @field(out, field.name) = list;
            },
            else => {},
        };
        return out;
    }

    /// põe na aba Equipe quem foi convidado e quem já tem acesso, do que se leu do GitHub por último
    fn showAccess(view: *View) void {
        if (view.admit_job.running() or !std.mem.eql(u8, view.admit_root, view.root)) return;
        view.plan.invited = copyList(view.arena.allocator(), view.admit_invited);
        view.plan.accepted = copyList(view.arena.allocator(), view.admit_accepted);
    }

    fn copyList(memory: std.mem.Allocator, items: []const []const u8) []const []const u8 {
        const out = memory.alloc([]const u8, items.len) catch return &.{};
        for (out, items) |*slot, item| slot.* = memory.dupe(u8, item) catch "";
        return out;
    }

    /// num projeto que este PC ainda não abre, olha de tempos em tempos se o capitão já deu a chave da equipe
    fn watchLocked(view: *View) void {
        if (in_browser or !view.open or !view.team_locked or view.login.len == 0 or view.job.running() or view.working()) return;
        const now = rl.getTime();
        if (now - view.locked_checked < admit_interval_seconds) return;
        view.locked_checked = now;
        view.startJob(.update, "", "");
    }

    /// mostra o próximo convite recebido; com o link de um convite na página, o projeto dele abre assim que puder
    fn askInvitations(view: *View) void {
        var linked_buffer: [200]u8 = undefined;
        const linked = if (in_browser) view.linkedProject(&linked_buffer) else "";
        if (linked.len > 0) {
            if (view.login.len == 0) return view.setMessage("entre no GitHub para aceitar o convite", .{});
            for (view.github_repos, 0..) |item, index| if (std.ascii.eqlIgnoreCase(item.full_name, linked)) {
                web_github.forget(view.io, "convite.txt");
                return view.activateRow(view.entries.len + index);
            };
        }
        for (view.invitations) |item| {
            if (std.mem.indexOfScalar(u64, view.invitations_seen.items, item.id) != null) continue;
            if (linked.len > 0 and !std.ascii.eqlIgnoreCase(item.full_name, linked)) continue;
            view.invitations_seen.append(std.heap.page_allocator, item.id) catch return;
            view.invitation_id = item.id;
            copyInto(&view.invitation_name, &view.invitation_name_len, item.full_name);
            var asked = popup.Popup.init(.question, "Convite", invitation_popup_tag);
            var line: [240]u8 = undefined;
            asked.addText(std.fmt.bufPrint(&line, "{s} convidou você para {s}", .{ item.inviter, std.fs.path.basenamePosix(item.full_name) }) catch item.full_name);
            asked.addButton("Agora não");
            asked.addButton("Entrar");
            _ = popup.show(asked);
            return;
        }
        if (linked.len > 0 and !popup.active()) view.setMessage("esta conta não tem convite para {s}: confira com o capitão", .{linked});
    }

    /// o projeto do link do convite com que a página abriu (vazio: nenhum)
    fn linkedProject(view: *View, buffer: []u8) []const u8 {
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer arena.deinit();
        const text = std.mem.trim(u8, web_github.readFile(arena.allocator(), view.io, "convite.txt"), " \r\n");
        const length = @min(text.len, buffer.len);
        @memcpy(buffer[0..length], text[0..length]);
        return buffer[0..length];
    }

    /// "Entrar" num convite: aceita no GitHub; depois o projeto baixa (no navegador, abre)
    fn acceptInvitation(view: *View) void {
        const full_name = view.invitation_name[0..view.invitation_name_len];
        var id: [24]u8 = undefined;
        const id_text = std.fmt.bufPrint(&id, "{d}", .{view.invitation_id}) catch return;
        if (in_browser) return web_github.request(.{ .op = "aceitar_convite", .id = id_text, .repositorio = full_name });
        view.startJob(.accept_invitation, full_name, id_text);
    }

    /// convida a conta `github` para o projeto aberto (só o usuário, sem código)
    fn inviteAccount(view: *View, github: []const u8, name: []const u8) void {
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer arena.deinit();
        const memory = arena.allocator();
        const full_name = team_account.githubName(view.origin) orelse
            return view.setMessage("o projeto não está no GitHub: publique, ou convide com o código de entrada", .{});
        if (view.login.len == 0) return view.setMessage("entre no GitHub para convidar", .{});
        view.invite_by_key = false;
        view.startJob(.github_invite, full_name, std.fmt.allocPrint(memory, "{s}\n\n{s}", .{ github, name }) catch return);
    }

    /// a ficha de um membro, com o link e o QR code do convite dele
    fn openMember(view: *View, index: usize) void {
        const member = view.plan.team.membros[index];
        view.plan_form.editMember(index, member, plan_tabs.today(view.io));
        var name_buffer: [100]u8 = undefined;
        const person = principalOf(&name_buffer, member);
        for (view.team_roles.rules.areas) |area| if (roles.has(area.membros, person)) view.plan_form.chooseAreas(&.{area.nome});
        const full_name = team_account.githubName(view.origin) orelse return;
        if (member.github.len == 0) return;
        const link = team_account.inviteLink(&view.invite_link, full_name);
        view.invite_link_len = link.len;
        view.plan_form.invite_link = view.invite_link[0..link.len];
    }

    /// o link do convite do projeto `full_name`, com o QR code
    fn showInviteLink(view: *View, full_name: []const u8, github: []const u8) void {
        const link = team_account.inviteLink(&view.invite_link, full_name);
        view.invite_link_len = link.len;
        var shown = popup.Popup.init(.info, "Convite enviado", link_popup_tag);
        var line: [160]u8 = undefined;
        shown.addText(std.fmt.bufPrint(&line, "Mande o link para {s}", .{github}) catch "Mande o link");
        shown.setCode(link);
        shown.addButton("Fechar");
        shown.addButton("Copiar link");
        _ = popup.show(shown);
    }

    fn copyInviteLink(view: *View) void {
        var link: [200:0]u8 = undefined;
        rl.setClipboardText(widgets.format(&link, "{s}", .{view.invite_link[0..view.invite_link_len]}));
        view.setMessage("link do convite copiado", .{});
    }

    /// cuida da chave `found`; falso se não há o que fazer com ela
    fn admitKey(view: *View, found: team_account.AccountKey) bool {
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer arena.deinit();
        const memory = arena.allocator();
        const signers = view.team_roles.signers;
        if (signers.len == 0) return false;
        if (std.mem.indexOf(u8, signers, found.key_line) != null) return false;
        const member = isSigner(signers, found.login) or std.ascii.eqlIgnoreCase(found.login, view.login);
        // outro PC de quem já tem um: a chave nova tomaria o lugar da do primeiro, então fica no código de entrada
        if (member and !found.browser) return false;
        const suffix: []const u8 = if (found.browser) web_github.browser_suffix else "";
        const name = std.fmt.allocPrint(memory, "{s}{s}", .{ found.login, suffix }) catch return false;
        if (member) {
            view.queue(.{ .approve = .{ .member = .{ .nome = name, .github = found.login }, .key_line = found.key_line } });
            return true;
        }
        // quem o capitão já convidou entra direto, com as áreas da ficha
        for (view.plan.team.membros) |item| if (std.ascii.eqlIgnoreCase(item.github, found.login)) {
            view.queue(.{ .approve = .{ .member = .{ .nome = name, .github = found.login, .areas = item.areas, .papel = item.papel }, .key_line = found.key_line } });
            return true;
        };
        for (view.admit_seen.items) |seen| if (std.mem.eql(u8, seen, found.key_line)) return false;
        const gpa = std.heap.page_allocator;
        view.admit_seen.append(gpa, gpa.dupe(u8, found.key_line) catch return false) catch return false;
        const code = team_account.entryCode(gpa, name, found.login, found.key_line) catch return false;
        if (view.admit_code.len > 0) gpa.free(view.admit_code);
        view.admit_code = code;
        var asked = popup.Popup.init(.question, "Entrar na equipe?", admit_popup_tag);
        asked.addText(std.fmt.allocPrint(memory, "{s} quer entrar no projeto", .{found.login}) catch return false);
        asked.addButton("Agora não");
        asked.addButton("Convidar…");
        return popup.show(asked);
    }

    /// `login` está na lista de assinantes `signers`?
    fn isSigner(signers: []const u8, login: []const u8) bool {
        var lines = std.mem.tokenizeAny(u8, signers, "\r\n");
        while (lines.next()) |line| if (std.ascii.eqlIgnoreCase(line[0 .. std.mem.indexOfScalar(u8, line, ' ') orelse line.len], login)) return true;
        return false;
    }

    fn watchThread(view: *View) void {
        const memory = view.watch_arena.allocator();
        var found: std.ArrayList(Arrival) = .empty;
        for (view.watch_roots) |root| {
            var git: versioning.GitProcess = .{ .io = view.io, .memory = memory, .root = root, .program = view.git_program, .timeout_seconds = 30 };
            const arrived = git.incoming() catch continue;
            const marker = project_folder.openMarker(memory, view.io, root) catch null;
            // os pedidos que esperam quem está neste PC (cada versão deles avisa uma vez)
            var waiting: usize = 0;
            var versions: std.ArrayList(u8) = .empty;
            const own = (git.ownName() catch null) orelse "";
            for (git.requests() catch &.{}) |item| if (item.for_me and item.data.estado == .aberto and !std.ascii.eqlIgnoreCase(item.data.quem, own)) {
                waiting += 1;
                versions.appendSlice(memory, item.commit) catch {};
            };
            if (waiting > 0) found.append(memory, .{
                .root = root,
                .name = if (marker) |known| known.nome else std.fs.path.basename(root),
                .incoming = .{ .newest = versions.items },
                .waiting = waiting,
            }) catch {};
            if (arrived.count == 0) continue;
            found.append(memory, .{
                .root = root,
                .name = if (marker) |known| known.nome else std.fs.path.basename(root),
                .incoming = arrived,
            }) catch {};
        }
        view.watch_found = found.items;
    }

    /// um aviso por projeto com chegada nova (a mesma chegada não avisa duas vezes); a lista relê o estado
    fn noticeArrivals(view: *View) void {
        if (view.watch_found.len > 0) view.reloadList();
        const gpa = std.heap.page_allocator;
        for (view.watch_found) |arrival| {
            const already = for (view.watch_seen.items) |seen| {
                if (std.mem.eql(u8, seen, arrival.incoming.newest)) break true;
            } else false;
            if (already) continue;
            const slot = for (view.watch_notices, 0..) |taken, index| {
                if (taken == null) break index;
            } else continue;
            view.watch_seen.append(gpa, gpa.dupe(u8, arrival.incoming.newest) catch continue) catch continue;
            var asked = popup.Popup.init(.info, if (arrival.waiting > 0) "Pedidos esperando você" else "Mudanças no servidor", watch_popup_tag + @as(u32, @intCast(slot)));
            var line: [240]u8 = undefined;
            asked.addText(arrival.name);
            if (arrival.waiting > 0) asked.addText(std.fmt.bufPrint(&line, "{d} pedido{s} para aprovar", .{ arrival.waiting, plural(arrival.waiting) }) catch "pedidos para aprovar") else asked.addText(std.fmt.bufPrint(&line, "{d} mudança{s} de {s}", .{ arrival.incoming.count, plural(arrival.incoming.count), arrival.incoming.authors }) catch "mudanças novas");
            asked.addButton("Depois");
            asked.addButton(if (arrival.waiting > 0) "Ver" else "Atualizar");
            if (!popup.show(asked)) continue;
            view.watch_requests[slot] = arrival.waiting > 0;
            view.watch_notices[slot] = gpa.dupe(u8, arrival.root) catch null;
        }
    }

    /// a resposta de um aviso de mudança no servidor: "Atualizar" traz as mudanças para o projeto e o abre.
    /// Devolve verdadeiro se o aviso era um destes (e a aba Projetos deve aparecer)
    pub fn answerWatch(view: *View, answer: popup.Answer) bool {
        if (answer.tag < watch_popup_tag or answer.tag >= watch_popup_tag + max_watch_notices) return false;
        const slot = answer.tag - watch_popup_tag;
        const root = view.watch_notices[slot] orelse return false;
        view.watch_notices[slot] = null;
        defer std.heap.page_allocator.free(root);
        if (answer.button != 1) return false;
        view.openProject(root);
        if (view.watch_requests[slot]) view.tab = @intFromEnum(Tab.pedidos) else view.startJob(.update, "", "");
        return true;
    }

    /// a barra lateral do projeto aberto, no desenho de planta: "A · Projeto" (as abas desenhadas aqui) e "B · Time"
    /// (a página do Time no navegador, na aba escolhida)
    fn drawSidebar(view: *View, ui: *widgets.Ui, area: rl.Rectangle, modal: bool) void {
        rl.beginScissorMode(@intFromFloat(area.x), @intFromFloat(area.y), @intFromFloat(area.width), @intFromFloat(area.height));
        blueprint.background(area.x + area.width, area.y + area.height);
        rl.endScissorMode();
        rl.drawRectangleRec(.{ .x = area.x + area.width - 1.5, .y = area.y, .width = 1.5, .height = area.height }, blueprint.line);
        const mono = ui.fonts.mono;
        var y = area.y + 18;
        const left = area.x + 14;
        const right = area.x + area.width - 14;
        const row_height: f32 = 40;
        theme.text(mono, "A · PROJETO", left + 8, y, 12, blueprint.muted);
        y += 22;
        blueprint.dashed(left, right, y, blueprint.faint);
        y += 8;
        for (tab_labels, 0..) |caption, index| {
            if (!tabWorks(@enumFromInt(index))) continue;
            const rect: rl.Rectangle = .{ .x = left, .y = y, .width = right - left, .height = row_height };
            const chosen = view.tab == index;
            if (chosen) {
                rl.drawRectangleRec(rect, blueprint.chosen);
                rl.drawRectangleLinesEx(rect, 1, blueprint.ink);
            } else if (!modal and ui.hovering(rect)) rl.drawRectangleRec(rect, blueprint.hover);
            theme.text(if (chosen) ui.fonts.bold else ui.fonts.regular, caption, rect.x + 12, rect.y + 11, 16, blueprint.ink);
            // quantos pedidos esperam quem está neste PC
            const waiting = if (index == @intFromEnum(Tab.pedidos)) view.team_roles.waiting() else 0;
            if (waiting > 0) {
                var count: [12:0]u8 = undefined;
                const text = widgets.format(&count, "{d}", .{waiting});
                const badge: rl.Rectangle = .{ .x = rect.x + rect.width - 40, .y = rect.y + 9, .width = 28, .height = 22 };
                rl.drawRectangleLinesEx(badge, 1.2, blueprint.warning);
                theme.text(mono, text, badge.x + (badge.width - theme.textWidth(mono, text, 13)) / 2, badge.y + 5, 13, blueprint.warning);
            }
            if (!modal and ui.clickedIn(rect)) view.tab = index;
            y += row_height + 4;
        }
        if (in_browser) return;
        y += 18;
        theme.text(mono, "B · TIME", left + 8, y, 12, blueprint.muted);
        y += 22;
        blueprint.dashed(left, right, y, blueprint.faint);
        y += 8;
        for (time_labels, tab_labels.len..) |caption, index| {
            const rect: rl.Rectangle = .{ .x = left, .y = y, .width = right - left, .height = row_height };
            const chosen = view.tab == index;
            if (chosen) {
                rl.drawRectangleRec(rect, blueprint.chosen);
                rl.drawRectangleLinesEx(rect, 1, blueprint.ink);
            } else if (!modal and ui.hovering(rect)) rl.drawRectangleRec(rect, blueprint.hover);
            theme.text(if (chosen) ui.fonts.bold else ui.fonts.regular, caption, rect.x + 12, rect.y + 11, 16, blueprint.ink);
            if (!modal and ui.clickedIn(rect)) view.tab = index;
            y += row_height + 4;
        }
    }

    /// grava neste PC o e-mail da pessoa `name` (achada pelo nome na equipe)
    fn saveContactNamed(view: *View, name: []const u8, email: []const u8) void {
        for (view.plan.team.membros, 0..) |member, index| {
            if (std.mem.eql(u8, member.nome, name)) return view.saveContact(index, email);
        }
        const where = view.account orelse return;
        const memory = view.arena.allocator();
        const contacts = team_plan.withEmail(memory, view.plan.contacts, name, email) catch return;
        team_plan.writeContacts(memory, view.io, where.dir, view.projectName(), contacts) catch return;
        view.plan.contacts = contacts;
    }

    /// a tabela dos projetos deste PC no desenho de planta, dentro de `area`; `highlighted` é a linha escolhida pelo
    /// teclado. Devolve a linha clicada
    pub fn drawTable(view: *View, ui: *widgets.Ui, area: rl.Rectangle, highlighted: ?usize) ?usize {
        const font = ui.fonts.mono;
        const columns = [_]f32{ 0, 0.27, 0.39, 0.47, 0.60, 0.84 };
        const headers = [_][:0]const u8{ "PROJETO", "DONO", "VAR.", "ÁREAS", "ÚLTIMA ENTREGA", "ESTADO" };
        const row_height: f32 = 40;
        var y = area.y;
        for (headers, columns) |caption, fraction| theme.text(font, caption, area.x + 10 + fraction * area.width, y, 12, blueprint.muted);
        y += 22;
        blueprint.rule(area.x, area.x + area.width, y, blueprint.ink);
        var clicked: ?usize = null;
        for (view.entries, 0..) |entry, row| {
            if (y + row_height > area.y + area.height) break;
            const rect: rl.Rectangle = .{ .x = area.x, .y = y + 1, .width = area.width, .height = row_height - 1 };
            const lit = highlighted == row;
            if (lit) rl.drawRectangleRec(rect, blueprint.chosen) else if (!ui.click_taken and ui.hovering(rect)) rl.drawRectangleRec(rect, blueprint.hover);
            const text_y = y + (row_height - 15) / 2;
            var cell: [200:0]u8 = undefined;
            theme.text(ui.fonts.bold, widgets.format(&cell, "{s}", .{entry.name}), area.x + 10, text_y, 15, blueprint.ink);
            theme.text(ui.fonts.regular, widgets.format(&cell, "{s}", .{entry.owner}), area.x + 10 + columns[1] * area.width, text_y, 15, blueprint.ink);
            theme.text(font, widgets.format(&cell, "{d}", .{entry.variants}), area.x + 10 + columns[2] * area.width, text_y, 15, blueprint.ink);
            // uma casa por área: cheia entregue, vazia desatualizada, ponto faltando
            var x = area.x + 10 + columns[3] * area.width;
            for (entry.areas) |summary| {
                switch (summary.state) {
                    .definido => rl.drawRectangleRec(.{ .x = x, .y = text_y + 2, .width = 10, .height = 10 }, blueprint.ink),
                    .desatualizado => rl.drawRectangleLinesEx(.{ .x = x, .y = text_y + 2, .width = 10, .height = 10 }, 1.2, blueprint.warning),
                    .falta => rl.drawCircleV(.{ .x = x + 5, .y = text_y + 7 }, 1.6, blueprint.muted),
                }
                x += 15;
            }
            var fitted_buffer: [200]u8 = undefined;
            theme.text(ui.fonts.regular, widgets.fitted(ui.fonts.regular, widgets.format(&cell, "{s}", .{entry.last}), 15, (columns[5] - columns[4]) * area.width - 16, &fitted_buffer), area.x + 10 + columns[4] * area.width, text_y, 15, blueprint.ink);
            theme.text(font, widgets.format(&cell, "{s}", .{entry.state}), area.x + 10 + columns[5] * area.width, text_y + 1, 13, blueprint.muted);
            y += row_height;
            blueprint.dashed(area.x, area.x + area.width, y, blueprint.faint);
            if (ui.clickedIn(rect)) clicked = row;
        }
        return clicked;
    }

    /// abre o painel do projeto da pasta `root`
    pub fn openProject(view: *View, root: []const u8) void {
        const gpa = std.heap.page_allocator;
        const kept = gpa.dupe(u8, root) catch return;
        if (view.root.len > 0) gpa.free(view.root);
        view.root = kept;
        view.open = true;
        if (!in_browser and view.waiting_key) {
            popup.dismiss(locked_popup_tag); // o aviso era do projeto de antes
            view.waiting_key = false;
        }
        view.selected_node = null;
        view.menu_node = null;
        view.merge = null;
        view.variant_form.open = false;
        view.overview = null;
        view.queue(.configure);
    }

    /// relê o projeto aberto (na thread; no navegador, na hora)
    fn reloadProject(view: *View) void {
        if (!in_browser) return view.queue(.read);
        view.readProject();
        if (view.open) view.showProject();
    }

    /// lê a pasta e o histórico do projeto para a memória desta `View` (roda na thread: nada de tela aqui)
    fn readProject(view: *View) void {
        _ = view.arena.reset(.free_all);
        const memory = view.arena.allocator();
        view.git = .{ .io = view.io, .memory = memory, .root = memory.dupe(u8, view.root) catch return, .program = view.git_program, .remember = !in_browser };
        if (in_browser) {
            view.web = .{ .io = view.io, .memory = memory, .root = view.root };
            // o projeto cifrado abre na memória da página com a chave deste navegador, se a equipe já a aceitou
            const unlocked = web_github.unlock(memory, view.io, view.root) catch |err| blk: {
                view.setMessage("a chave da equipe não abriu: {s}", .{@errorName(err)});
                break :blk false;
            };
            if (!unlocked) return view.waitForKey(memory);
            if (view.waiting_key) popup.clear(); // o aviso de que faltava a chave
            view.waiting_key = false;
        }
        view.overview = team.load(memory, view.io, view.repo(), view.git.root) catch |err| blk: {
            view.setMessage("não abriu o projeto: {s}", .{@errorName(err)});
            break :blk null;
        };
        view.loadPlan();
        view.loadRoles();
        if (view.want_runs) view.loadRuns();
    }

    /// no navegador: o projeto cifrado que espera a permissão do capitão
    fn waitForKey(view: *View, memory: std.mem.Allocator) void {
        view.overview = null;
        view.open = false;
        var notice = popup.Popup.init(.warning, "Projeto cifrado", locked_popup_tag);
        notice.addText(std.fs.path.basename(view.root));
        if (view.web_server.len > 0) {
            notice.addText("Mande o código de entrada ao capitão");
        } else {
            notice.addText("Aguardando permissão do capitão");
            web_github.askEntry(memory, view.io, view.root) catch |err| view.setMessage("a chave deste navegador não abriu: {s}", .{@errorName(err)});
        }
        popup.clear();
        view.waiting_key = true;
        notice.addButton("Fechar");
        if (view.web_server.len > 0) notice.addButton("Copiar código");
        _ = popup.show(notice);
    }

    /// põe na tela o que foi lido: as peças do 3D, os avisos, e nada escolhido que não exista mais
    fn showProject(view: *View) void {
        view.graph = null;
        view.selected_node = null;
        view.menu_node = null;
        view.plane_components = &.{};
        const plane: ?*const aircraft_model.aircraft.Aircraft = if (view.overview) |*overview| (if (overview.plane) |*found| found else null) else null;
        view.plane_view.rebuild(plane);
        if (view.plane_view.mesh) |*mesh| if (plane) |found| {
            view.plane_components = plane_view_mod.components(view.arena.allocator(), mesh, found) catch &.{};
        };
        view.showAccess();
        if (!in_browser) view.noticeLocked();
    }

    // ------------------------------------------------------------------ o git fora da tela

    /// há mudança por gravar ou sendo gravada?
    fn working(view: *const View) bool {
        return view.work_job.active or view.work_queue.items.len > 0;
    }

    /// uma `View` só com o que as leituras e as gravações usam, para rodar numa thread sem tocar na da tela
    fn newWorker(view: *const View, root: []const u8) ?*View {
        const gpa = std.heap.page_allocator;
        const worker = gpa.create(View) catch return null;
        worker.* = .{
            .io = view.io,
            .environ = view.environ,
            .exe_dir = view.exe_dir,
            .base = view.base,
            .git_program = view.git_program,
            .account = view.account,
            .login = view.login,
            .signer = view.signer,
            .google = view.google,
            .google_email = view.google_email,
            .google_zone = view.google_zone,
            .team_key = view.team_key,
            .team_locked = view.team_locked,
            .want_runs = view.want_runs or view.plan.runs_loaded,
            .is_worker = true,
            .open = true,
        };
        worker.root = gpa.dupe(u8, root) catch "";
        const memory = worker.arena.allocator();
        worker.git = .{ .io = view.io, .memory = memory, .root = worker.root, .program = view.git_program };
        return worker;
    }

    fn destroyWorker(worker: *View) void {
        const gpa = std.heap.page_allocator;
        if (worker.root.len > 0) gpa.free(worker.root);
        worker.arena.deinit();
        worker.list_arena.deinit();
        worker.job_arena.deinit();
        gpa.destroy(worker);
    }

    /// põe uma mudança na fila da thread que fala com o git (no navegador, faz na hora)
    fn queue(view: *View, action: Action) void {
        if (in_browser) {
            view.perform(action);
            return view.reloadProject();
        }
        const gpa = std.heap.page_allocator;
        const step = gpa.create(Step) catch return;
        step.* = .{ .arena = .init(gpa) };
        const memory = step.arena.allocator();
        step.root = memory.dupe(u8, view.root) catch "";
        step.action = copyAction(memory, action) catch return step.destroy();
        view.work_queue.append(gpa, step) catch return step.destroy();
        if (jobs.synchronous) view.pollWork();
    }

    fn copyAction(memory: std.mem.Allocator, action: Action) !Action {
        return switch (action) {
            .configure, .read, .abort_merge => action,
            .plan => |item| .{ .plan = try copyOf(@TypeOf(item), memory, item) },
            .rules => |item| .{ .rules = try copyOf(@TypeOf(item), memory, item) },
            .approve => |item| .{ .approve = .{ .member = try copyOf(team_plan.Member, memory, item.member), .key_line = try memory.dupe(u8, item.key_line) } },
            .remove => |member| .{ .remove = try copyOf(team_plan.Member, memory, member) },
            .take_run => |item| .{ .take_run = try copyOf(@TypeOf(item), memory, item) },
            .import_variant => |text| .{ .import_variant = try memory.dupe(u8, text) },
            .new_project => |text| .{ .new_project = try memory.dupe(u8, text) },
            .import_new => |text| .{ .import_new = try memory.dupe(u8, text) },
            .conflicts => |item| .{ .conflicts = try copyOf(@TypeOf(item), memory, item) },
            // os campos do conflito ficam na memória do projeto, que só troca depois de a thread acabar
            .finish_merge, .override_merge => action,
        };
    }

    /// faz `action` (na thread, com esta `View` sendo o ajudante)
    fn perform(view: *View, action: Action) void {
        switch (action) {
            .read => {},
            .configure => view.configureProject(),
            .plan => |item| {
                const memory = view.arena.allocator();
                project_folder.writeFiles(memory, view.io, view.root, &.{.{ .path = item.path, .data = item.text }}) catch |err| return view.setMessage("não gravou: {s}", .{@errorName(err)});
                view.deliverPlan(item.message, item.path) catch |err| return view.setMessage("guardado neste PC, mas não versionado: {s}", .{if (view.git.failure.len > 0) view.git.failure else @errorName(err)});
            },
            .rules => |item| {
                const memory = view.arena.allocator();
                view.git.saveRoles(roles.parse(memory, item.text) catch return, item.message) catch |err|
                    return view.setMessage("papéis: {s}", .{if (err == error.OwnerOnly) "só o capitão pode" else if (view.git.failure.len > 0) view.git.failure else @errorName(err)});
                view.setMessage("{s}", .{if (view.git.notice.len > 0) view.git.notice else "papéis guardados"});
            },
            .approve => |item| {
                view.approveMember(item.member, item.key_line);
                view.startInviteNext();
            },
            .remove => |member| {
                view.removeMember(member);
                view.startInviteNext();
            },
            .take_run => |item| view.saveRun(item.name, item.data, item.message),
            .import_variant => |path| view.importVariant(path),
            .new_project => |name| view.createProject(name),
            .import_new => |path| view.importNew(path),
            .conflicts => {}, // depois de reler: a janela fica na memória do projeto relido
            .finish_merge => |merge| view.finishMerge(merge),
            .abort_merge => view.repo().abortMerge() catch |err| view.setMessage("não desfez: {s}", .{@errorName(err)}),
            .override_merge => |merge| if (view.repo().override(.theirs)) view.mergeClosed(merge) else |err| view.setMessage("não passou por cima: {s}", .{@errorName(err)}),
        }
    }

    /// a thread: grava as mudanças da fila e relê o projeto uma vez só
    fn workThread(worker: *View, steps: []const *Step, read: bool) void {
        for (steps) |step| {
            worker.git.failure = "";
            worker.git.notice = "";
            worker.perform(step.action);
        }
        if (!read) return;
        worker.readProject();
        for (steps) |step| switch (step.action) {
            .conflicts => |item| worker.openMerge(item.from, item.into_principal, item.request),
            else => {},
        };
    }

    /// começa e recolhe o trabalho do git (a cada quadro)
    fn pollWork(view: *View) void {
        const gpa = std.heap.page_allocator;
        while (true) {
            if (view.work_job.finished()) view.finishWork();
            view.adoptReady();
            if (view.work_job.active or view.work_queue.items.len == 0 or view.job.active) break;
            // as mudanças seguidas do mesmo projeto vão juntas
            const root = view.work_queue.items[0].root;
            var count: usize = 1;
            while (count < view.work_queue.items.len and std.mem.eql(u8, view.work_queue.items[count].root, root)) count += 1;
            view.work_steps.clearRetainingCapacity();
            view.work_steps.appendSlice(gpa, view.work_queue.items[0..count]) catch return;
            const read = view.open and root.len > 0 and std.mem.eql(u8, root, view.root);
            const worker = view.newWorker(root) orelse return;
            view.work_queue.replaceRangeAssumeCapacity(0, count, &.{});
            view.dropReady();
            view.worker = worker;
            _ = view.work_job.start(workThread, .{ worker, view.work_steps.items, read });
            if (!jobs.synchronous) break;
        }
        if (view.working() or view.job.active or view.waiting_jobs.items.len == 0) return;
        const next = view.waiting_jobs.orderedRemove(0);
        view.startJob(next.kind, next.name[0..next.name_len], next.extra[0..next.extra_len]);
    }

    fn dropReady(view: *View) void {
        if (view.ready) |old| old.destroyWorker();
        view.ready = null;
    }

    /// a thread acabou: a mensagem, o que ela deixou para o servidor e o projeto relido
    fn finishWork(view: *View) void {
        const worker = view.worker orelse return;
        view.worker = null;
        for (view.work_steps.items) |step| step.destroy();
        view.work_steps.clearRetainingCapacity();
        if (worker.message[0] != 0) view.message = worker.message else if (std.mem.endsWith(u8, std.mem.sliceTo(&view.message, 0), "…")) view.setMessage("", .{});
        if (worker.clipboard.len > 0) if (view.arena.allocator().dupeZ(u8, worker.clipboard)) |text| rl.setClipboardText(text) else |_| {};
        if (worker.next_job) |kind| {
            view.invite_by_key = worker.invite_by_key;
            view.setRequestTarget(worker.request_target[0..worker.request_target_len]);
            view.startJob(kind, worker.job_name[0..worker.job_name_len], worker.job_extra[0..worker.job_extra_len]);
        }
        if (worker.opened_root.len > 0) {
            view.reloadList();
            view.openProject(worker.opened_root);
            return worker.destroyWorker();
        }
        if (!view.open or !std.mem.eql(u8, worker.root, view.root)) return worker.destroyWorker();
        view.ready = worker;
    }

    /// o projeto relido passa a ser o da tela, se nada que a pessoa está mexendo depende do de antes
    fn adoptReady(view: *View) void {
        const worker = view.ready orelse return;
        if (!view.open or !std.mem.eql(u8, worker.root, view.root) or view.work_queue.items.len > 0) return view.dropReady();
        if (view.overview != null) {
            if (view.job.active and jobReadsPlan(view.job_kind)) return;
            if (view.prompt.open or view.merge != null or view.plan_form.open or view.variant_form.open or view.team_roles.people != null or popup.active()) return;
            if (!jobs.synchronous and rl.isMouseButtonDown(.left)) return;
        }
        view.ready = null;
        defer worker.destroyWorker();
        view.team_key = worker.team_key;
        view.team_locked = worker.team_locked;
        if (worker.overview == null) { // a mensagem já diz por quê
            if (view.overview == null) view.open = false;
            return;
        }
        var chosen_buffer: [64]u8 = undefined;
        const chosen = view.chosenHash(&chosen_buffer);
        const old_plan = view.plan;
        const old_roles = view.team_roles;
        std.mem.swap(std.heap.ArenaAllocator, &view.arena, &worker.arena);
        view.overview = worker.overview;
        view.origin = worker.origin;
        view.git = .{ .io = view.io, .memory = view.arena.allocator(), .root = view.root, .program = view.git_program };
        view.plan = worker.plan;
        view.plan.selected_run = if (old_plan.selected_run < view.plan.runs.len) old_plan.selected_run else 0;
        view.plan.sprint_filter = if (old_plan.sprint_filter) |index| (if (index < view.plan.stories.sprints.len) index else null) else null;
        view.plan.schedule_scroll = old_plan.schedule_scroll;
        view.plan.team_calendar = old_plan.team_calendar;
        view.plan.team_day = old_plan.team_day;
        view.plan.google_email = view.google_email;
        view.plan_form.area_names = view.plan.area_names;
        view.team_roles = worker.team_roles;
        view.team_roles.selected_area = if (old_roles.selected_area) |index| (if (index < view.team_roles.rules.areas.len) index else null) else null;
        view.team_roles.selected_request = old_roles.selected_request;
        view.team_roles.scroll = old_roles.scroll;
        view.merge = worker.merge;
        view.want_runs = false;
        view.showProject();
        if (chosen.len > 0) if (view.graphOf()) |graph| for (graph.nodes, 0..) |node, index| if (std.mem.eql(u8, node.commit.hash, chosen)) {
            view.selected_node = index;
        };
    }

    /// a memória de um quadro só (esvazia no começo do próximo)
    fn frameMemory(view: *View) std.mem.Allocator {
        return view.frame_arena.allocator();
    }

    /// o commit da bolinha escolhida (vazio: nenhuma)
    fn chosenHash(view: *const View, buffer: []u8) []const u8 {
        const index = view.selected_node orelse return "";
        const graph = view.graph orelse return "";
        if (index >= graph.nodes.len) return "";
        const hash = graph.nodes[index].commit.hash;
        const length = @min(hash.len, buffer.len);
        @memcpy(buffer[0..length], hash[0..length]);
        return buffer[0..length];
    }

    /// o trabalho lê o cronograma e a equipe da tela enquanto roda?
    fn jobReadsPlan(kind: JobKind) bool {
        return switch (kind) {
            .google_create, .google_free, .google_team, .google_update => true,
            else => false,
        };
    }

    /// o aviso do projeto que este PC ainda não abre (sai sozinho quando o capitão der a chave da equipe)
    fn noticeLocked(view: *View) void {
        if (!view.team_locked) {
            if (view.waiting_key) popup.dismiss(locked_popup_tag);
            view.waiting_key = false;
            return;
        }
        if (view.waiting_key) return;
        view.waiting_key = true;
        view.locked_checked = rl.getTime();
        var notice = popup.Popup.init(.warning, "Projeto cifrado", locked_popup_tag);
        notice.addText(std.fs.path.basename(view.root));
        notice.addText(if (view.login.len > 0) "Aguardando permissão do capitão" else "Mande o código de entrada ao capitão");
        notice.addButton("Fechar");
        if (view.login.len == 0) notice.addButton("Copiar código");
        _ = popup.show(notice);
    }

    /// lê os papéis (os da principal; sem o arquivo, os de começo com o dono da marca), os nomes dos assinantes e os
    /// pedidos abertos
    fn loadRoles(view: *View) void {
        const old = view.team_roles;
        view.team_roles = .{ .selected_area = old.selected_area, .selected_request = old.selected_request, .scroll = old.scroll };
        const state = &view.team_roles;
        const overview = view.overview orelse return;
        const memory = view.arena.allocator();
        state.rules = roles.defaults(memory, overview.marker.dono) catch return;
        view.nameAreas(memory);
        if (in_browser) return;
        if (view.git.rolesAt(versioning.principal)) |found| {
            if (found) |rules| state.rules = roles.completed(memory, rules) catch rules;
        } else |_| view.setMessage("papéis: {s}", .{view.git.failure});
        if (state.selected_area) |index| if (index >= state.rules.areas.len) {
            state.selected_area = null;
        };
        state.own = (view.git.ownName() catch null) orelse "";
        var names: std.ArrayList([]const u8) = .empty;
        var lines = std.mem.tokenizeAny(u8, view.git.signersAt(versioning.principal) catch "", "\r\n");
        while (lines.next()) |line| {
            if (line[0] == '#') continue;
            const name = line[0 .. std.mem.indexOfAny(u8, line, " \t") orelse continue];
            if (!roles.has(names.items, name)) names.append(memory, name) catch break;
        }
        state.names = names.items;
        state.signers = view.git.signersAt(versioning.principal) catch "";
        view.origin = view.git.getConfig("remote.origin.url") catch "";
        state.pending = view.git.requests() catch &.{};
        view.nameAreas(memory);
    }

    /// o commit da principal agora (com o nome só, a comparação não veria a principal andar)
    fn principalCommit(view: *const View) []const u8 {
        const overview = view.overview orelse return versioning.principal;
        for (overview.history) |commit| for (commit.refs) |ref| {
            if (std.mem.eql(u8, ref, versioning.principal) or std.mem.eql(u8, ref, "HEAD -> " ++ versioning.principal)) return commit.hash;
        };
        return versioning.principal;
    }

    /// compara o pedido escolhido com a principal de onde ele saiu
    fn compareRequest(view: *View) void {
        const state = &view.team_roles;
        if (state.pending.len == 0) return;
        const item = state.pending[@min(state.selected_request, state.pending.len - 1)];
        view.comparison.show(view.io, view.git_program, view.root, &.{
            .{ .name = "principal", .commit = view.principalCommit() },
            .{ .name = "pedido", .commit = item.commit },
        }, .{ .only_changed = true, .from_fork = true });
    }

    /// as áreas do projeto, na ordem dos Papéis, para as fichas, as tarefas e as cores
    fn nameAreas(view: *View, memory: std.mem.Allocator) void {
        const areas = view.team_roles.rules.areas;
        const order = roles_tabs.treeOrder(memory, view.team_roles.rules);
        const names = memory.alloc([]const u8, order.len) catch return;
        for (names, order) |*name, index| name.* = areas[index].nome;
        view.plan.area_names = names;
    }

    /// grava as regras novas na principal e envia
    fn saveRules(view: *View, rules: roles.Roles, message: []const u8) void {
        if (roles.problem(rules)) |reason| return view.setMessage("papéis: {s}", .{reason});
        const memory = view.arena.allocator();
        const text = roles.toZon(memory, rules) catch return;
        view.team_roles.rules = roles.parse(memory, text) catch return; // já aparece; o git grava por trás
        view.nameAreas(memory);
        view.setMessage("guardando…", .{});
        view.queue(.{ .rules = .{ .text = text, .message = message } });
    }

    /// o que a pessoa pediu no cartão Papéis e na aba Pedidos
    fn answerRoles(view: *View, request: roles_tabs.Request, modal: bool) void {
        if (modal or view.job.running()) return;
        const state = &view.team_roles;
        const areas = state.rules.areas;
        const memory = view.arena.allocator();
        switch (request) {
            .none => {},
            .new_area => |parent| {
                view.area_target = parent;
                view.askPlan(.new_area, if (parent == null) "Nova área" else "Nova subárea", "nome", "");
            },
            .rename_area => |index| {
                view.area_target = index;
                view.askPlan(.rename_area, "Renomear área", "nome novo", areas[index].nome);
            },
            .area_files => |index| {
                view.area_target = index;
                view.askPlan(.area_files, "Arquivos da área", "pastas ou arquivos, separados por vírgula", std.mem.join(memory, ", ", areas[index].arquivos) catch "");
            },
            .remove_area => |index| {
                view.area_target = index;
                var asked = popup.Popup.init(.warning, "Apagar área", area_popup_tag);
                asked.addText(areas[index].nome);
                asked.addButton("Cancelar");
                asked.addButton("Apagar");
                _ = popup.show(asked);
            },
            .save => |rules| view.saveRules(rules, "Papéis: modo de juntar"),
            .approve => |index| view.startJob(.approve_request, state.pending[index].name, state.pending[index].commit),
            .ask_change => |index| {
                view.setRequestTarget(state.pending[index].name);
                view.askPlan(.request_change, "Pedir mudança", "o que falta", "");
            },
            .refuse => |index| {
                view.setRequestTarget(state.pending[index].name);
                view.askPlan(.request_refuse, "Recusar", "motivo", "");
            },
            .withdraw => |index| view.startJob(.drop_request, state.pending[index].name, ""),
            .refresh => |index| {
                view.setRequestTarget(state.pending[index].name);
                view.startJob(.refresh_request, state.pending[index].data.variante, state.pending[index].data.titulo);
            },
        }
    }

    fn setRequestTarget(view: *View, name: []const u8) void {
        copyInto(&view.request_target, &view.request_target_len, name);
    }

    /// pergunta o título do pedido para juntar `branch`; `lacking`: as áreas que faltam aprovar (vazio: não se sabe)
    fn askToMerge(view: *View, branch: []const u8, lacking: []const u8) void {
        view.setRequestTarget(branch);
        var question: [200]u8 = undefined;
        const text = if (lacking.len > 0) std.fmt.bufPrint(&question, "falta aprovar: {s} · o que muda", .{lacking}) catch "o que muda" else "o que muda";
        view.askPlan(.request_title, "Pedir para juntar", text, shortBranch(branch));
    }

    /// o nome com que a pessoa assina (a lista de assinantes e os papéis usam este)
    fn principalOf(buffer: []u8, member: team_plan.Member) []const u8 {
        // quem entra pelo navegador assina com outra chave: outro nome, para não tomar o lugar da chave do PC dela
        if (fromBrowser(member) and member.github.len > 0) return std.fmt.bufPrint(buffer, "{s}{s}", .{ member.github, browser_principal }) catch member.github;
        return if (member.github.len > 0) member.github else versioning.slugOf(buffer, member.nome);
    }

    /// o fim do nome com que a chave do navegador de alguém assina
    const browser_principal = "-navegador";

    /// a ficha veio do código de entrada de um navegador?
    fn fromBrowser(member: team_plan.Member) bool {
        return std.mem.endsWith(u8, member.nome, web_github.browser_suffix);
    }

    /// as regras com `person` como membro das áreas da ficha dele, e só delas;
    /// nulo: nada muda
    fn rulesWithAreas(memory: std.mem.Allocator, rules: roles.Roles, person: []const u8, chosen: []const []const u8) ?roles.Roles {
        const areas = memory.dupe(roles.Area, rules.areas) catch return null;
        var changed = false;
        for (areas) |*area| {
            const on = roles.has(chosen, area.nome);
            if (on == roles.has(area.membros, person)) continue;
            area.membros = roles.toggled(memory, area.membros, person, on) catch return null;
            changed = true;
        }
        if (!changed) return null;
        var out = rules;
        out.areas = areas;
        return out;
    }

    /// lê o cronograma, a equipe e a lista de assinantes do projeto aberto (as rodadas só quando a aba abre)
    fn loadPlan(view: *View) void {
        const memory = view.arena.allocator();
        const selected_run = view.plan.selected_run;
        const sprint_filter = view.plan.sprint_filter;
        view.unlockFiles(memory); // o que chegou cifrado (Atualizar) abre antes de ler
        view.plan = .{ .selected_run = selected_run, .sprint_filter = sprint_filter };
        view.plan.stories = team_plan.readStories(memory, view.io, view.root) catch |err| blk: {
            view.setMessage("não leu as histórias: {s}", .{@errorName(err)});
            break :blk .{};
        };
        view.plan.schedule = team_plan.readSchedule(memory, view.io, view.root) catch |err| blk: {
            view.setMessage("não leu o cronograma: {s}", .{@errorName(err)});
            break :blk .{};
        };
        view.plan.team = team_plan.readTeam(memory, view.io, view.root) catch |err| blk: {
            view.setMessage("não leu a equipe: {s}", .{@errorName(err)});
            break :blk .{};
        };
        if (view.account) |where| view.plan.contacts = team_plan.readContacts(memory, view.io, where.dir, view.projectName()) catch .{};
        view.plan.google_email = view.google_email;
        view.plan.google_ready = view.google.client_id.len > 0 and view.google.client_secret.len > 0 and !in_browser;
        const signers_full = std.fs.path.join(memory, &.{ view.root, project_folder.signers_path }) catch return;
        view.plan.signers = std.Io.Dir.cwd().readFileAlloc(view.io, signers_full, memory, .limited(1 << 20)) catch "";
    }

    /// as rodadas do aeroopt: as guardadas no projeto (`aeroopt/`) e as da pasta padrão do aeroopt neste PC
    fn loadRuns(view: *View) void {
        const memory = view.arena.allocator();
        var folders: [3][]const u8 = undefined;
        var count: usize = 0;
        if (std.fs.path.join(memory, &.{ view.root, team_plan.runs_folder })) |path| {
            folders[count] = path;
            count += 1;
        } else |_| {}
        const home = homeOr(view);
        for ([_][]const u8{ "Documents", "Documentos" }) |documents| {
            const path = std.fs.path.join(memory, &.{ home, documents, "AircraftSimulation", "rodadas_aeroopt" }) catch continue;
            folders[count] = path;
            count += 1;
        }
        view.plan.runs = team_plan.readRuns(memory, view.io, folders[0..count]) catch &.{};
        view.plan.runs_loaded = true;
        if (view.plan.selected_run >= view.plan.runs.len) view.plan.selected_run = 0;
    }

    /// os arquivos do Time que vão cifrados para o git
    const secret_paths = [_][]const u8{ team_plan.schedule_path, team_plan.team_path, team_plan.stories_path };

    /// abre a chave da equipe com a chave deste PC. Projeto que ainda não cifra: cria a chave, lacra para cada
    /// assinante, cifra o que já existe, tira os abertos do git e faz o commit. Com a chave: lacra para quem entrou
    /// na lista de assinantes depois e abre os arquivos do Time neste PC
    fn prepareTeamKey(view: *View, memory: std.mem.Allocator, git: *versioning.GitProcess, own: aircraft_model.ssh_signature.Key) void {
        view.team_key = null;
        view.team_locked = false;
        // as chaves lacradas e os assinantes que valem são os da principal (uma variante antiga tem os de antes)
        const sealed = git.sealedKeys() catch return;
        const signers = git.signersAt(versioning.principal) catch "";
        var changed: std.ArrayList([]const u8) = .empty;
        var message: []const u8 = "";
        var before: ?[]const u8 = null; // a variante que estava aberta, se a principal foi aberta para gravar
        const key = if (sealed.texts.len == 0) blk: {
            // o primeiro a abrir cria a chave da equipe e cifra o Time
            before = git.openPrincipal() catch return view.setMessage("a chave da equipe nasce na principal, e ela não abriu: {s}", .{git.failure});
            const fresh = team_crypto.newTeamKey(view.io);
            for (secret_paths) |path| {
                const locked = view.lockFile(memory, fresh, path) catch continue;
                if (locked) |locked_path| changed.append(memory, locked_path) catch {};
            }
            git.untrack(&secret_paths) catch {};
            const ignore_path = std.fmt.allocPrint(memory, "{s}/.gitignore", .{team_plan.folder}) catch return;
            project_folder.writeFiles(memory, view.io, view.root, &.{.{ .path = ignore_path, .data = "# o Time aberto fica só no PC; no git vão os .cifrado\n*.zon\n" }}) catch {};
            changed.append(memory, ignore_path) catch {};
            message = "dados da equipe cifrados";
            break :blk fresh;
        } else team_crypto.openAny(sealed.texts, own) orelse {
            view.team_locked = true;
            return view.setMessage("aguardando permissão do capitão", .{});
        };
        // a chave trocou desde a última vez: a de antes fica guardada, para o histórico continuar abrindo
        if (team_crypto.loadLocal(view.io, view.root)) |old_key| if (!std.mem.eql(u8, &old_key, &key)) team_crypto.keepOldKey(view.io, view.root, old_key) catch {};
        team_crypto.storeLocal(view.io, view.root, key) catch |err| view.setMessage("não guardou a chave da equipe: {s}", .{@errorName(err)});
        // lacra para cada assinante que ainda não tem (e para este PC, se ele não está na lista)
        var lines = std.mem.tokenizeAny(u8, signers, "\r\n");
        var own_listed = false;
        const own_public = own.pair.public_key.toBytes();
        while (lines.next()) |line| {
            if (line[0] == '#') continue;
            const public = team_crypto.publicOfLine(line) orelse continue;
            if (std.mem.eql(u8, &public, &own_public)) own_listed = true;
            const principal = line[0 .. std.mem.indexOfScalar(u8, line, ' ') orelse continue];
            var name_buffer: [100]u8 = undefined;
            const file_name = versioning.slugOf(&name_buffer, principal);
            if (file_name.len == 0) continue;
            var has = false;
            for (sealed.names) |name| has = has or std.mem.eql(u8, name, file_name);
            if (has) continue;
            if (before == null) before = git.openPrincipal() catch break;
            const locked = team_crypto.seal(memory, view.io, key, public) catch continue;
            const path = std.fmt.allocPrint(memory, "{s}/{s}", .{ team_crypto.sealed_folder, file_name }) catch continue;
            project_folder.writeFiles(memory, view.io, view.root, &.{.{ .path = path, .data = locked }}) catch continue;
            changed.append(memory, path) catch {};
            if (message.len == 0) message = "Chave da equipe";
        }
        if (!own_listed and sealed.texts.len == 0) {
            const locked = team_crypto.seal(memory, view.io, key, own_public) catch "";
            var name_buffer: [100]u8 = undefined;
            const path = std.fmt.allocPrint(memory, "{s}/{s}", .{ team_crypto.sealed_folder, versioning.slugOf(&name_buffer, userName(view)) }) catch "";
            if (locked.len > 0 and path.len > 0) {
                project_folder.writeFiles(memory, view.io, view.root, &.{.{ .path = path, .data = locked }}) catch {};
                changed.append(memory, path) catch {};
            }
        }
        view.team_key = key;
        // o projeto inteiro cifrado no git: a chave fica em .git (o filtro lê de lá), o filtro é este programa e o
        // que chegou cifrado (baixado antes de ter a chave) abre na pasta
        if (view.signer.len > 0) git.configureCipher(view.signer) catch |err| view.setMessage("não ligou a cifra: {s} {s}", .{ @errorName(err), git.failure });
        _ = git.revealWorkingTree() catch 0;
        if (changed.items.len > 0) git.versioning().deliver(message, changed.items) catch |err| view.setMessage("a chave da equipe não versionou: {s} {s}", .{ @errorName(err), git.failure });
        if (!git.cipherRequired()) {
            if (git.encryptProject("Projeto cifrado: no git tudo vai com a chave da equipe")) {
                view.setMessage("projeto cifrado", .{});
            } else |err| view.setMessage("não cifrou o projeto: {s} {s}", .{ @errorName(err), git.failure });
        }
        if (before) |branch| git.reopen(branch) catch |err| view.setMessage("a variante {s} não voltou a abrir: {s} {s}", .{ branch, @errorName(err), git.failure });
        view.unlockFiles(memory);
    }

    /// cifra o arquivo do Time `path` (o aberto, no PC) para `path.cifrado`; devolve o caminho do cifrado, ou nulo se
    /// o aberto não existe. Sem mudança no conteúdo, o cifrado fica como está (o git não vê mudança)
    fn lockFile(view: *View, memory: std.mem.Allocator, key: team_crypto.TeamKey, path: []const u8) !?[]const u8 {
        const plain_full = try std.fs.path.join(memory, &.{ view.root, path });
        const plain = std.Io.Dir.cwd().readFileAlloc(view.io, plain_full, memory, .limited(project_folder.max_file_size)) catch return null;
        const locked_path = try std.fmt.allocPrint(memory, "{s}{s}", .{ path, team_crypto.encrypted_suffix });
        const locked_full = try std.fs.path.join(memory, &.{ view.root, locked_path });
        if (std.Io.Dir.cwd().readFileAlloc(view.io, locked_full, memory, .limited(project_folder.max_file_size))) |old| {
            if (team_crypto.decrypt(memory, key, old)) |same| {
                if (std.mem.eql(u8, same, plain)) return locked_path;
            } else |_| {}
        } else |_| {}
        const text = try team_crypto.encrypt(memory, view.io, key, plain);
        try project_folder.writeFiles(memory, view.io, view.root, &.{.{ .path = locked_path, .data = text }});
        return locked_path;
    }

    /// abre neste PC os arquivos do Time cifrados (depois de abrir o projeto ou de trazer mudanças)
    fn unlockFiles(view: *View, memory: std.mem.Allocator) void {
        if (view.team_key == null) return;
        for (secret_paths) |path| {
            const locked_full = std.fmt.allocPrint(memory, "{s}/{s}{s}", .{ view.root, path, team_crypto.encrypted_suffix }) catch continue;
            const text = std.Io.Dir.cwd().readFileAlloc(view.io, locked_full, memory, .limited(project_folder.max_file_size)) catch continue;
            const plain = team_crypto.revealWithHistory(memory, view.io, view.root, text);
            if (team_crypto.isEncrypted(plain)) {
                view.setMessage("{s} não abriu com a chave da equipe", .{path});
                continue;
            }
            project_folder.writeFiles(memory, view.io, view.root, &.{.{ .path = path, .data = plain }}) catch {};
        }
    }

    /// versiona um arquivo do Time: com a chave da equipe vai só o cifrado; sem a chave de um projeto que cifra,
    /// nada é gravado no git
    fn deliverPlan(view: *View, message: []const u8, path: []const u8) !void {
        const memory = view.arena.allocator();
        if (view.team_key) |key| {
            const locked = (try view.lockFile(memory, key, path)) orelse return;
            return view.repo().deliver(message, &.{locked});
        }
        if (view.team_locked or in_browser) return error.SemChaveDaEquipe;
        return view.repo().deliver(message, &.{path});
    }

    fn repo(view: *View) versioning.Versioning {
        if (view.web) |*web| return web.interface();
        return view.git.versioning();
    }

    /// a página terminou um pedido (`projetos_pronto`): relê a conta, os projetos do GitHub e o aviso dela, e abre
    /// (ou relê) o projeto em `root`, se veio um
    pub fn webReady(view: *View, root: []const u8) void {
        const memory = view.github_arena.allocator();
        _ = view.github_arena.reset(.free_all);
        view.login = std.mem.trim(u8, web_github.readFile(memory, view.io, "conta.txt"), " \r\n");
        view.web_server = std.mem.trim(u8, web_github.readFile(memory, view.io, "rede.txt"), " \r\n");
        var repos: std.ArrayList(team_account.Repo) = .empty;
        var lines = std.mem.tokenizeAny(u8, web_github.readFile(memory, view.io, "repos.txt"), "\r\n");
        while (lines.next()) |line| {
            var row = std.mem.splitScalar(u8, line, '\t');
            const full_name = row.next() orelse continue;
            const name = row.next() orelse continue;
            const owner = row.next() orelse "";
            const private = std.mem.eql(u8, row.next() orelse "", "1");
            const pushed_at = row.next() orelse "";
            repos.append(memory, .{ .full_name = full_name, .name = name, .owner = owner, .clone_url = full_name, .private = private, .pushed_at = pushed_at }) catch break;
        }
        view.github_repos = repos.items;
        view.groupByOwner(memory);
        var waiting: std.ArrayList(team_account.Invitation) = .empty;
        var rows = std.mem.tokenizeAny(u8, web_github.readFile(memory, view.io, "convites.txt"), "\r\n");
        while (rows.next()) |line| {
            var row = std.mem.splitScalar(u8, line, '\t');
            const id = std.fmt.parseInt(u64, row.next() orelse continue, 10) catch continue;
            waiting.append(memory, .{ .id = id, .full_name = row.next() orelse continue, .inviter = row.next() orelse "" }) catch break;
        }
        view.invitations = waiting.items;
        const said = std.mem.trim(u8, web_github.readFile(memory, view.io, "mensagem.txt"), " \r\n");
        if (said.len > 0) view.setMessage("{s}", .{said});
        if (view.selected >= view.rowCount()) view.selected = 0;
        if (root.len == 0) {
            view.askInvitations();
            return view.takeChosenAero();
        }
        if (view.open and std.mem.eql(u8, root, view.root)) view.reloadProject() else view.openProject(root);
    }

    fn graphOf(view: *View) ?team.Graph {
        if (view.graph == null) if (view.overview) |overview| {
            view.graph = team.lanes(view.arena.allocator(), overview.history, overview.variants, view.show_archived) catch null;
        };
        return view.graph;
    }

    fn drawPanel(view: *View, ui: *widgets.Ui, width: f32, height: f32) bool {
        rl.clearBackground(theme.colors.background);
        const overview = view.overview orelse return view.drawOpening(ui, width);
        const status = overview.status;
        var subtitle_buffer: [200:0]u8 = undefined;
        const server = if (!status.has_remote)
            "sem servidor"
        else if (status.behind > 0)
            "atrás do servidor"
        else if (status.ahead > 0)
            "falta enviar"
        else
            "em dia com o servidor";
        const subtitle = widgets.format(&subtitle_buffer, "{s}{s}", .{ if (view.job.running() or view.working()) "trabalhando… · " else "", server });
        var name_buffer: [120:0]u8 = undefined;
        const modal = view.files.open or view.prompt.open or view.merge != null or view.publish_open or view.plan_form.open or view.variant_form.open or view.team_roles.people != null or popup.active();
        // só a parte de cima (cabeçalho e abas) em desenho de planta; os dados e os gráficos ficam no tema comum
        const normal_colors = theme.colors;
        const top_height = widgets.header_height;
        rl.beginScissorMode(0, 0, @intFromFloat(width), @intFromFloat(top_height));
        blueprint.background(width, top_height);
        rl.endScissorMode();
        theme.colors = blueprint.palette();
        theme.colors.panel = blueprint.rgba(0x1a5596, 0);
        // no navegador, cada mudança já vai para o GitHub, e os outros programas são outras páginas
        const buttons: []const [:0]const u8 = if (in_browser) &.{ "← Lista", "Abrir no aerosim", "Abrir no aeroopt", "Atualizar", "Exportar .aero" } else &.{ "← Lista", "Abrir no aerosim", "Abrir no aeroopt", "Atualizar", "Enviar", "Exportar .aero" };
        const actions: []const HeaderAction = if (in_browser) &.{ .list, .aerosim, .aeroopt, .update, .export_aero } else &.{ .list, .aerosim, .aeroopt, .update, .send, .export_aero };
        const pressed = plainHeader(ui, width, "Projetos", buttons, widgets.format(&name_buffer, "{s}", .{overview.marker.nome}), subtitle);
        if (!modal) if (pressed) |button| switch (actions[button]) {
            .list => {
                theme.colors = normal_colors;
                view.open = false;
                view.reloadList();
                return false;
            },
            .aerosim => view.program_request = .{ .program = .aerosim, .root = view.root },
            .aeroopt => view.program_request = .{ .program = .aeroopt, .root = view.root },
            .update => view.startJob(.update, "", ""),
            .send => if (overview.status.has_remote) view.startJob(.send, "", "") else if (view.login.len > 0) {
                var slug_buffer: [120]u8 = undefined;
                _ = widgets.format(&view.publish_name, "{s}", .{slugOf(&slug_buffer, overview.marker.nome)});
                view.publish_owner = 0;
                view.publish_private = true;
                view.publish_open = true;
            } else view.setMessage("sem servidor: entre no GitHub na lista ou hospede na rede local", .{}),
            .export_aero => {
                var file_name: [140]u8 = undefined;
                if (in_browser) { // a página pergunta onde gravar
                    view.exportAero(std.fmt.bufPrint(&file_name, web_github.folder ++ "/{s}.aero", .{overview.marker.nome}) catch return false);
                    return false;
                }
                view.file_kind = .export_aero;
                view.files.showSave("Exportar .aero", homeOr(view), &.{".aero"}, std.fmt.bufPrint(&file_name, "{s}.aero", .{overview.marker.nome}) catch "projeto.aero");
            },
        };
        // a variante aberta, com o menu para trocar, e o modo claro ou escuro ao lado
        const branch = if (status.branch.len > 0) status.branch else "—";
        var branch_buffer: [140:0]u8 = undefined;
        const branch_text = widgets.format(&branch_buffer, "variante: {s}", .{shortBranch(branch)});
        const branch_width = theme.textWidth(ui.fonts.regular, branch_text, 14) + 64;
        const branch_rect: rl.Rectangle = .{ .x = width - 14 - branch_width, .y = 10, .width = branch_width, .height = widgets.header_height - 20 };
        _ = dialogs.button(ui, branch_rect, branch_text);
        view.modeButton(ui, branch_rect.x - 10, modal);
        const arrow_x = branch_rect.x + branch_rect.width - 18;
        const arrow_y = branch_rect.y + branch_rect.height / 2;
        rl.drawTriangle(.{ .x = arrow_x, .y = arrow_y - 3 }, .{ .x = arrow_x + 5, .y = arrow_y + 4 }, .{ .x = arrow_x + 10, .y = arrow_y - 3 }, theme.colors.accent);
        if (ui.clickedIn(branch_rect) and !modal) view.variant_menu = !view.variant_menu;

        theme.colors = normal_colors;
        panes.frozen = modal;
        const sides = view.pane_sidebar.split(ui, .{ .x = 0, .y = top_height, .width = width, .height = height - top_height }, 150, 500);
        view.drawSidebar(ui, sides.first, modal);
        rl.drawRectangleRec(.{ .x = 0, .y = top_height - 1, .width = width, .height = 1.5 }, blueprint.line);
        const content: rl.Rectangle = .{ .x = sides.second.x + 2, .y = top_height + 14, .width = sides.second.width - 16, .height = height - top_height - 54 };
        switch (@as(Tab, @enumFromInt(view.tab))) {
            .visao => view.drawOverview(ui, content, &overview),
            .areas => view.drawAreas(ui, content, &overview),
            .massas => view.drawMasses(ui, content, &overview),
            .variantes => view.drawVariants(ui, content, &overview),
            .pedidos => {
                view.compareRequest();
                view.answerRoles(roles_tabs.drawRequests(ui, content, &view.team_roles, &view.comparison, &view.pane_requests), modal);
            },
            .evolucao => view.drawEvolution(ui, content, &overview),
            .otimizacao => {
                if (!view.plan.runs_loaded and !view.want_runs) {
                    view.want_runs = true;
                    view.reloadProject();
                }
                view.answerPlan(plan_tabs.drawOptimization(ui, content, &view.plan, view.arena.allocator()), modal);
            },
            .historias => view.answerPlan(plan_tabs.drawStories(ui, content, &view.plan, plan_tabs.today(view.io)), modal),
            .cronograma => view.answerPlan(plan_tabs.drawSchedule(ui, content, &view.plan, overview.deliveries, plan_tabs.today(view.io)), modal),
            .equipe => {
                if (in_browser) return false;
                const parts = view.pane_team.split(ui, content, 320, 320);
                view.answerPlan(plan_tabs.drawTeam(ui, parts.first, &view.plan, overview.owner), modal);
                view.answerRoles(roles_tabs.drawRoles(ui, parts.second, &view.team_roles, overview.owner and !modal, view.arena.allocator()), modal);
            },
            .reunioes => view.answerPlan(plan_tabs.drawMeetings(ui, content, &view.plan, plan_tabs.today(view.io)), modal),
        }
        theme.text(ui.fonts.regular, std.mem.sliceTo(&view.message, 0), sides.second.x + 4, height - 30, 14, theme.colors.muted);
        if (view.variant_menu) view.drawVariantMenu(ui, branch_rect, &overview);
        if (view.merge != null) view.drawMerge(ui, width, height);
        view.drawWindows(ui, width, height);
        if (!modal and rl.isKeyPressed(.escape)) {
            if (view.menu_node != null) view.menu_node = null else if (view.variant_menu) view.variant_menu = false else {
                view.open = false;
                view.reloadList();
            }
        }
        return false;
    }

    /// o botão do modo claro ou escuro no alto, encostado em `right`
    fn modeButton(view: *View, ui: *widgets.Ui, right: f32, modal: bool) void {
        const caption: [:0]const u8 = if (theme.mode == .dark) "Modo claro" else "Modo escuro";
        const button_width = theme.textWidth(ui.fonts.regular, caption, 14) + 32;
        const rect: rl.Rectangle = .{ .x = right - button_width, .y = 10, .width = button_width, .height = widgets.header_height - 20 };
        if (dialogs.button(ui, rect, caption) and !modal) view.flip_mode = true;
    }

    /// o projeto que ainda está sendo lido
    fn drawOpening(view: *View, ui: *widgets.Ui, width: f32) bool {
        const normal_colors = theme.colors;
        blueprint.background(width, widgets.header_height);
        theme.colors = blueprint.palette();
        theme.colors.panel = blueprint.rgba(0x1a5596, 0);
        var title: [200:0]u8 = undefined;
        const pressed = plainHeader(ui, width, "Projetos", &.{"← Lista"}, widgets.format(&title, "{s}", .{std.fs.path.basename(view.root)}), "Abrindo…");
        theme.colors = normal_colors;
        if (pressed != null or rl.isKeyPressed(.escape) or !(view.working() or view.ready != null)) {
            view.open = false;
            view.reloadList();
        }
        return false;
    }

    fn drawVariantMenu(view: *View, ui: *widgets.Ui, anchor: rl.Rectangle, overview: *const team.Overview) void {
        const row_height: f32 = 30;
        var count: usize = 0;
        for (overview.variants) |variant| if (!variant.archived) {
            count += 1;
        };
        const box: rl.Rectangle = .{ .x = anchor.x + anchor.width - 280, .y = anchor.y + anchor.height + 4, .width = 280, .height = row_height * @as(f32, @floatFromInt(count)) + 8 };
        widgets.rounded(box, 8, theme.colors.field);
        widgets.roundedLines(box, 8, theme.colors.line);
        var y = box.y + 4;
        for (overview.variants) |variant| {
            if (variant.archived) continue;
            const row: rl.Rectangle = .{ .x = box.x + 4, .y = y, .width = box.width - 8, .height = row_height };
            if (ui.hovering(row)) widgets.rounded(row, 6, theme.colors.hover);
            var cell: [140:0]u8 = undefined;
            theme.text(ui.fonts.regular, widgets.format(&cell, "{s}{s}", .{ if (variant.current) "● " else "   ", variant.shortName() }), row.x + 10, row.y + 7, 15, theme.colors.ink);
            if (ui.clickedIn(row)) {
                view.variant_menu = false;
                if (!variant.current) view.startJob(.switch_to, variant.name, "");
                return;
            }
            y += row_height;
        }
        if (ui.clicked and !ui.hovering(box) and !ui.hovering(anchor)) view.variant_menu = false;
        ui.click_taken = true;
    }

    // ------------------------------------------------------------------ Visão

    fn drawOverview(view: *View, ui: *widgets.Ui, area: rl.Rectangle, overview: *const team.Overview) void {
        const modal = view.files.open or view.prompt.open or view.merge != null or view.publish_open or view.plan_form.open or view.variant_form.open or view.team_roles.people != null or popup.active();
        // a faixa das áreas
        const strip_height: f32 = 54;
        const gap: f32 = 6;
        const box_width = (area.width - gap * @as(f32, @floatFromInt(team.area_count - 1))) / @as(f32, @floatFromInt(team.area_count));
        var cell: [200:0]u8 = undefined;
        for (overview.areas, 0..) |summary, index| {
            const box: rl.Rectangle = .{ .x = area.x + @as(f32, @floatFromInt(index)) * (box_width + gap), .y = area.y, .width = box_width, .height = strip_height };
            rl.drawRectangleRec(box, theme.colors.field);
            rl.drawRectangleRec(.{ .x = box.x, .y = box.y, .width = 4, .height = box.height }, stateColor(summary.state));
            theme.text(ui.fonts.regular, widgets.format(&cell, "{s}", .{summary.area.label()}), box.x + 14, box.y + 8, 16, theme.colors.ink);
            const who = if (summary.item) |item|
                widgets.format(&cell, "{s} · {s} · {s}", .{ item.quem, shortDateStatic(item.quando), summary.state.label() })
            else
                widgets.format(&cell, "{s}", .{summary.state.label()});
            theme.text(ui.fonts.regular, who, box.x + 14, box.y + 30, 13, theme.colors.muted);
        }
        const top = area.y + strip_height + 14;
        const bottom = area.y + area.height;
        const halves = view.pane_overview.split(ui, .{ .x = area.x, .y = top, .width = area.width, .height = bottom - top }, 320, 260);
        const left_width = halves.first.width;
        // os números (dois de quatro), embaixo do 3D
        const card_width: f32 = (left_width - 30) / 4;
        var numbers: [8]struct { name: []const u8, value: f64, unit: []const u8, origin: []const u8, color: rl.Color } = undefined;
        var number_count: usize = 0;
        if (overview.plane != null) {
            numbers[0] = .{ .name = "Massa vazia", .value = overview.empty_mass, .unit = "kg", .origin = "Montagem", .color = theme.colors.ok };
            numbers[1] = .{ .name = "CG (x)", .value = overview.cg_x, .unit = "m", .origin = "Montagem", .color = theme.colors.ok };
            number_count = 2;
        }
        for (overview.areas) |summary| {
            const item = summary.item orelse continue;
            for (item.valores) |entry| {
                if (number_count >= numbers.len) break;
                numbers[number_count] = .{ .name = entry.name, .value = entry.value, .unit = entry.unit, .origin = summary.area.label(), .color = stateColor(summary.state) };
                number_count += 1;
            }
        }
        const rows: f32 = if (number_count > 4) 2 else if (number_count > 0) 1 else 0;
        const left = if (rows > 0) view.pane_numbers.split(ui, halves.first, 64 * rows, 160) else null;
        const view_rect = if (left) |parts| parts.first else halves.first;
        const card_height: f32 = if (left) |parts| (parts.second.height - 10 * (rows - 1)) / rows else 0;
        view.plane_view.draw3d(ui, view_rect, modal);
        for (numbers[0..number_count], 0..) |number, index| {
            numberCard(ui, cardRect(area.x, left.?.second.y, card_width, card_height, index), number.name, number.value, number.unit, number.origin, number.color);
        }
        // à direita: as peças, a peça escolhida (os números dela e as entregas das áreas que a usam) e as mudanças
        const right = view.pane_pieces.split(ui, halves.second, 80, 240);
        const lower = view.pane_changes.split(ui, right.second, 80, 100);
        view.plane_view.drawList(ui, right.first, view.plane_components, modal);
        view.drawPiece(ui, lower.first, overview);
        const changes = lower.second;
        const inner = widgets.card(ui, changes, "Mudanças");
        const columns = [_]f32{ inner.x + 6, inner.x + 100, inner.x + 190 };
        var y = inner.y + 2;
        const line = team.lineOf(view.frameMemory(), overview.history, overview.status.branch) catch &.{};
        var position = line.len;
        while (position > 0) {
            position -= 1;
            const commit = line[position].*;
            if (y > inner.y + inner.height - 20) break;
            theme.text(ui.fonts.regular, widgets.format(&cell, "{s}", .{shortDateStatic(commit.date)}), columns[0], y, 14, theme.colors.ink);
            theme.text(ui.fonts.regular, widgets.format(&cell, "{s}", .{commit.author}), columns[1], y, 14, theme.colors.ink);
            var fitted_buffer: [200]u8 = undefined;
            const subject = widgets.format(&cell, "{s}", .{commit.subject});
            theme.text(ui.fonts.regular, widgets.fitted(ui.fonts.regular, subject, 14, inner.x + inner.width - columns[2] - 6, &fitted_buffer), columns[2], y, 14, if (commit.signature == .member) theme.colors.ink else theme.colors.warning);
            y += 22;
        }
    }

    /// o cartão da peça escolhida no 3D ou na lista: os números dela e, de cada área que trabalha nela, a entrega
    /// (método, quem, quando e os primeiros números) ou "falta"
    fn drawPiece(view: *View, ui: *widgets.Ui, rect: rl.Rectangle, overview: *const team.Overview) void {
        const plane = &(overview.plane orelse {
            _ = widgets.card(ui, rect, "Peça");
            return;
        });
        const mesh = view.plane_view.mesh orelse return;
        const selected = view.plane_view.selected orelse {
            _ = widgets.card(ui, rect, "Peça");
            return;
        };
        const key = mesh.components[selected];
        var title_buffer: [120:0]u8 = undefined;
        var label: []const u8 = key;
        for (view.plane_components) |component| if (component.index == selected) {
            label = component.label;
        };
        const inner = widgets.card(ui, rect, widgets.format(&title_buffer, "{s}", .{label}));
        var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer scratch.deinit();
        const memory = scratch.allocator();
        var cell: [200:0]u8 = undefined;
        var fitted_buffer: [200]u8 = undefined;
        // os números da peça em duas colunas
        const facts = plane_view_mod.facts(memory, key, plane) catch &.{};
        const half = inner.width / 2;
        var y = inner.y + 2;
        for (facts, 0..) |fact, index| {
            const x = inner.x + 6 + @as(f32, @floatFromInt(index % 2)) * half;
            if (index % 2 == 0 and index > 0) y += 20;
            if (y > inner.y + inner.height - 18) break;
            theme.text(ui.fonts.regular, widgets.fitted(ui.fonts.regular, widgets.format(&cell, "{s}", .{fact.name}), 13, half * 0.5 - 6, &fitted_buffer), x, y, 13, theme.colors.muted);
            theme.text(ui.fonts.regular, widgets.fitted(ui.fonts.regular, widgets.format(&cell, "{s}", .{fact.text}), 14, half * 0.5 - 8, &fitted_buffer), x + half * 0.5, y - 1, 14, theme.colors.ink);
        }
        y += 28;
        // o que rodou: as entregas das áreas que trabalham com este tipo de peça
        for (plane_view_mod.areasOf(plane_view_mod.kindOf(key))) |area_id| {
            if (y > inner.y + inner.height - 18) break;
            const summary = overview.areas[@intFromEnum(area_id)];
            rl.drawCircleV(.{ .x = inner.x + 11, .y = y + 8 }, 4, stateColor(summary.state));
            const text = if (summary.item) |item| blk: {
                var values_buffer: [120]u8 = undefined;
                var writer: std.Io.Writer = .fixed(&values_buffer);
                for (item.valores[0..@min(item.valores.len, 2)]) |entry| {
                    var digits: [40]u8 = undefined;
                    writer.print(" · {s} {s} {s}", .{ entry.name, ui_kit.numbers.significant(&digits, entry.value, 4), entry.unit }) catch {};
                }
                break :blk widgets.format(&cell, "{s}: {s}, {s}, {s}{s}", .{ area_id.label(), if (item.metodo.len > 0) item.metodo else item.analise, item.quem, shortDateStatic(item.quando), writer.buffered() });
            } else widgets.format(&cell, "{s}: {s}", .{ area_id.label(), summary.state.label() });
            theme.text(ui.fonts.regular, widgets.fitted(ui.fonts.regular, text, 14, inner.width - 30, &fitted_buffer), inner.x + 22, y, 14, if (summary.item != null) theme.colors.ink else theme.colors.muted);
            y += 22;
        }
    }

    // ------------------------------------------------------------------ Áreas

    fn drawAreas(view: *View, ui: *widgets.Ui, area: rl.Rectangle, overview: *const team.Overview) void {
        const halves = view.pane_areas.split(ui, area, 360, 260);
        const right = view.pane_next.split(ui, halves.second, 90, 160);
        const graph_card = halves.first;
        const inner = widgets.card(ui, graph_card, "Dependências");
        // a posição de cada área: a coluna é a profundidade no fluxo (quem ela usa vem antes)
        var depth: [team.area_count]usize = @splat(0);
        for (0..team.area_count) |_| for (delivery.requirements) |requirement| {
            const area_id = requirement.delivers orelse continue;
            for (requirement.uses) |used| depth[@intFromEnum(area_id)] = @max(depth[@intFromEnum(area_id)], depth[@intFromEnum(used)] + 1);
        };
        var per_column: [team.area_count]usize = @splat(0);
        var slot: [team.area_count]usize = undefined;
        for (0..team.area_count) |index| {
            slot[index] = per_column[depth[index]];
            per_column[depth[index]] += 1;
        }
        var max_depth: usize = 0;
        for (depth) |value| max_depth = @max(max_depth, value);
        const node_width: f32 = 190;
        const node_height: f32 = 58;
        var centers: [team.area_count]rl.Vector2 = undefined;
        for (0..team.area_count) |index| {
            const column_x = inner.x + 30 + @as(f32, @floatFromInt(depth[index])) * ((inner.width - 60 - node_width) / @as(f32, @floatFromInt(@max(max_depth, 1))));
            const count: f32 = @floatFromInt(per_column[depth[index]]);
            const row_y = inner.y + inner.height * (@as(f32, @floatFromInt(slot[index])) + 0.5) / count;
            centers[index] = .{ .x = column_x + node_width / 2, .y = row_y };
        }
        // as setas: de quem entrega para quem usa
        for (delivery.requirements) |requirement| {
            const area_id = requirement.delivers orelse continue;
            for (requirement.uses) |used| {
                const from = centers[@intFromEnum(used)];
                const to = centers[@intFromEnum(area_id)];
                const origin: rl.Vector2 = .{ .x = from.x + node_width / 2, .y = from.y };
                const finish: rl.Vector2 = .{ .x = to.x - node_width / 2, .y = to.y };
                const middle = (origin.x + finish.x) / 2;
                rl.drawSplineSegmentBezierCubic(origin, .{ .x = middle, .y = origin.y }, .{ .x = middle, .y = finish.y }, finish, 2.5, theme.colors.line);
                rl.drawTriangle(finish, .{ .x = finish.x - 10, .y = finish.y - 5 }, .{ .x = finish.x - 10, .y = finish.y + 5 }, theme.colors.muted);
            }
        }
        var cell: [160:0]u8 = undefined;
        for (overview.areas, 0..) |summary, index| {
            const rect: rl.Rectangle = .{ .x = centers[index].x - node_width / 2, .y = centers[index].y - node_height / 2, .width = node_width, .height = node_height };
            const chosen = index == view.selected_area;
            widgets.rounded(rect, 10, if (chosen) theme.colors.selected else theme.colors.field);
            widgets.roundedLines(rect, 10, stateColor(summary.state));
            rl.drawRectangleRec(.{ .x = rect.x, .y = rect.y + 8, .width = 4, .height = rect.height - 16 }, stateColor(summary.state));
            theme.text(ui.fonts.bold, widgets.format(&cell, "{s}", .{summary.area.label()}), rect.x + 14, rect.y + 9, 16, theme.colors.ink);
            theme.text(ui.fonts.regular, widgets.format(&cell, "{s}", .{summary.state.label()}), rect.x + 14, rect.y + 33, 13, stateColor(summary.state));
            if (ui.clickedIn(rect)) view.selected_area = index;
        }
        // a área escolhida e os próximos
        const side = right.first;
        const summary = overview.areas[view.selected_area];
        const detail = widgets.card(ui, side, widgets.format(&cell, "{s}", .{summary.area.label()}));
        var y = detail.y + 6;
        if (summary.item) |item| {
            y = textLine(ui, detail.x + 6, y, widgets.format(&cell, "{s} · {s}", .{ item.quem, shortDateStatic(item.quando) }), theme.colors.ink);
            if (item.mensagem.len > 0) y = textLine(ui, detail.x + 6, y, widgets.format(&cell, "\"{s}\"", .{item.mensagem}), theme.colors.muted);
            if (item.metodo.len > 0) y = textLine(ui, detail.x + 6, y, widgets.format(&cell, "método: {s}", .{item.metodo}), theme.colors.muted);
            y += 8;
            for (item.usa) |used| {
                const used_area = std.meta.stringToEnum(delivery.Area, used.area);
                var stale = false;
                for (summary.stale_uses) |changed| stale = stale or (used_area != null and changed == used_area.?);
                const label = if (used_area) |known| known.label() else used.area;
                y = textLine(ui, detail.x + 6, y, widgets.format(&cell, "usa {s} · {s}", .{ label, if (stale) "refeita depois" else "a mesma" }), if (stale) theme.colors.warning else theme.colors.ok);
            }
            if (summary.state == .desatualizado and summary.stale_uses.len == 0)
                y = textLine(ui, detail.x + 6, y, "o avião mudou no que ela leu", theme.colors.warning);
            y += 8;
            for (item.valores) |entry| {
                if (y > detail.y + detail.height - 20) break;
                var digits: [40]u8 = undefined;
                y = textLine(ui, detail.x + 6, y, widgets.format(&cell, "{s}: {s} {s}", .{ entry.name, ui_kit.numbers.significant(&digits, entry.value, 4), entry.unit }), theme.colors.ink);
            }
        } else y = textLine(ui, detail.x + 6, y, "sem entrega", theme.colors.failure);
        const next = widgets.card(ui, right.second, "Próximos");
        y = next.y + 6;
        var order: usize = 1;
        for (std.enums.values(delivery.Area)) |area_id| {
            const state = overview.areas[@intFromEnum(area_id)];
            if (state.state == .definido) continue;
            const who = if (state.item) |item| item.quem else "—";
            y = textLine(ui, next.x + 6, y, widgets.format(&cell, "{d}. {s} ({s}) · {s}", .{ order, area_id.label(), state.state.label(), who }), stateColor(state.state));
            order += 1;
        }
    }

    // ------------------------------------------------------------------ Massas

    fn drawMasses(view: *View, ui: *widgets.Ui, area: rl.Rectangle, overview: *const team.Overview) void {
        var cell: [200:0]u8 = undefined;
        const halves = view.pane_masses.split(ui, area, 360, 240);
        const table_card = halves.first;
        const inner = widgets.card(ui, table_card, "Massas");
        if (dialogs.button(ui, .{ .x = table_card.x + table_card.width - 130, .y = table_card.y + 6, .width = 118, .height = 26 }, "Exportar CSV")) {
            if (in_browser) return view.exportMasses(web_github.folder ++ "/massas.csv");
            view.file_kind = .export_masses;
            view.files.showSave("Exportar massas", homeOr(view), &.{".csv"}, "massas.csv");
        }
        if (overview.plane == null) {
            theme.text(ui.fonts.regular, "sem avião na pasta", inner.x + 6, inner.y + 6, 15, theme.colors.muted);
            return;
        }
        const columns = [_]f32{ 0, 0.42, 0.66, 0.82, 0.92 };
        const headers = [_][:0]const u8{ "item", "área", "massa (kg)", "x (m)", "%" };
        for (headers, columns) |caption, fraction| theme.text(ui.fonts.regular, caption, inner.x + 6 + fraction * inner.width, inner.y + 4, 14, theme.colors.muted);
        var total: f64 = 0;
        for (overview.masses) |row| total += row.mass;
        if (ui.hovering(inner)) view.masses_scroll = @max(0, view.masses_scroll - ui.wheel * 30);
        const body: rl.Rectangle = .{ .x = inner.x, .y = inner.y + 28, .width = inner.width, .height = inner.height - 62 };
        ui.pushClip(body);
        var y = body.y - view.masses_scroll;
        for (overview.masses) |row| {
            const percent = if (total > 0) 100 * row.mass / total else 0;
            const cells = [_][:0]const u8{
                widgets.format(cell[0..60], "{s}", .{row.item}),
                widgets.format(cell[60..100], "{s}", .{row.area}),
                widgets.format(cell[100..130], "{d:.3}", .{row.mass}),
                widgets.format(cell[130..160], "{d:.3}", .{row.x}),
                widgets.format(cell[160..190], "{d:.1}", .{percent}),
            };
            for (cells, columns) |text, fraction| theme.text(ui.fonts.regular, text, inner.x + 6 + fraction * inner.width, y, 14, theme.colors.ink);
            y += 24;
        }
        ui.popClip();
        rl.drawRectangleRec(.{ .x = inner.x, .y = inner.y + inner.height - 30, .width = inner.width, .height = 1 }, theme.colors.line);
        theme.text(ui.fonts.bold, widgets.format(&cell, "massa vazia: {d:.3} kg · CG x = {d:.3} m", .{ overview.empty_mass, overview.cg_x }), inner.x + 6, inner.y + inner.height - 22, 15, theme.colors.ink);
        // a pizza por área
        const pie_inner = widgets.card(ui, halves.second, "Por área");
        const sums = team.massByArea(view.frameMemory(), overview.masses) catch &.{};
        const radius = @min(pie_inner.width * 0.32, pie_inner.height * 0.32);
        const center: rl.Vector2 = .{ .x = pie_inner.x + pie_inner.width / 2, .y = pie_inner.y + radius + 20 };
        var angle: f32 = -90;
        for (sums, 0..) |sum, index| {
            const sweep: f32 = if (total > 0) @floatCast(360 * sum.mass / total) else 0;
            rl.drawCircleSector(center, radius, angle, angle + sweep, 48, theme.plotColor(index));
            angle += sweep;
        }
        rl.drawCircleV(center, radius * 0.45, theme.colors.field);
        var legend_y = center.y + radius + 24;
        for (sums, 0..) |sum, index| {
            rl.drawRectangleRec(.{ .x = pie_inner.x + 20, .y = legend_y + 3, .width = 12, .height = 12 }, theme.plotColor(index));
            const percent = if (total > 0) 100 * sum.mass / total else 0;
            theme.text(ui.fonts.regular, widgets.format(&cell, "{s}: {d:.3} kg ({d:.1} %)", .{ sum.area, sum.mass, percent }), pie_inner.x + 40, legend_y, 15, theme.colors.ink);
            legend_y += 24;
        }
    }

    fn exportMasses(view: *View, path: []const u8) void {
        const overview = view.overview orelse return;
        var out: std.Io.Writer.Allocating = .init(std.heap.page_allocator);
        defer out.deinit();
        out.writer.print("item;área;massa_kg;x_m\n", .{}) catch return;
        for (overview.masses) |row| out.writer.print("{s};{s};{d};{d}\n", .{ row.item, row.area, row.mass, row.x }) catch return;
        std.Io.Dir.cwd().writeFile(view.io, .{ .sub_path = path, .data = out.written() }) catch |err|
            return view.setMessage("não gravou: {s}", .{@errorName(err)});
        view.setMessage("massas gravadas em {s}", .{path});
    }

    // ------------------------------------------------------------------ Variantes

    fn drawVariants(view: *View, ui: *widgets.Ui, area: rl.Rectangle, overview: *const team.Overview) void {
        const halves = view.pane_variants.split(ui, area, 280, 500);
        const graph_card = halves.first;
        const inner = widgets.card(ui, graph_card, "Variantes");
        const modal = view.files.open or view.prompt.open or view.merge != null or view.variant_menu or view.variant_form.open;
        // os botões de cima
        var button_x = graph_card.x + graph_card.width - 12;
        const captions = [_][:0]const u8{ if (view.show_archived) "Esconder arquivadas" else "Mostrar arquivadas", "Importar .aero", "Nova variante" };
        for (captions, 0..) |caption, index| {
            if (in_browser and index == 1) continue; // o .aero entra pela lista, como projeto novo
            const button_width = theme.textWidth(ui.fonts.regular, caption, 14) + 30;
            button_x -= button_width;
            if (dialogs.button(ui, .{ .x = button_x, .y = graph_card.y + 6, .width = button_width, .height = 26 }, caption) and !modal) switch (index) {
                0 => {
                    view.show_archived = !view.show_archived;
                    view.graph = null;
                },
                1 => {
                    view.file_kind = .import_variant;
                    view.files.show("Importar .aero como variante", homeOr(view), &.{".aero"});
                },
                else => if (in_browser) {
                    view.prompt_kind = .new_variant;
                    view.prompt.show("Nova variante", "nome (a partir da variante aberta)", "");
                } else view.variant_form.show(&view.team_roles, ""),
            };
            button_x -= 8;
        }
        const graph = view.graphOf() orelse return;
        if (graph.lanes.len == 0) return;
        const label_width: f32 = @min(230, graph_card.width * 0.3);
        const row_height = @min(@as(f32, 90), (inner.height - 50) / @as(f32, @floatFromInt(graph.lanes.len)));
        const plot_left = inner.x + label_width + 30;
        const plot_right = inner.x + inner.width - 30;
        const step = if (graph.columns > 1) (plot_right - plot_left) / @as(f32, @floatFromInt(graph.columns - 1)) else 0;
        const top = inner.y + 30;
        var cell: [200:0]u8 = undefined;
        // as linhas: o nome à esquerda e a faixa tracejada
        for (graph.lanes, 0..) |lane, row| {
            const y = top + row_height * (@as(f32, @floatFromInt(row)) + 0.5);
            const color = laneColor(row);
            const label: rl.Rectangle = .{ .x = inner.x + 6, .y = y - 22, .width = label_width, .height = 44 };
            rl.drawRectangleRec(label, theme.withAlpha(color, 0.12));
            rl.drawRectangleRec(.{ .x = label.x, .y = label.y, .width = 4, .height = label.height }, color);
            const variant = lane.variant;
            const name = if (variant) |known| known.shortName() else lane.branch;
            theme.text(if (row == 0) ui.fonts.bold else ui.fonts.regular, widgets.format(&cell, "{s}", .{name}), label.x + 14, label.y + 4, 16, theme.colors.ink);
            const note = if (variant) |known|
                (if (row == 0 and known.current) widgets.format(&cell, "principal · você está aqui", .{}) else if (row == 0) widgets.format(&cell, "principal", .{}) else if (known.current) widgets.format(&cell, "{s} · você está aqui", .{known.author}) else widgets.format(&cell, "{s}{s}", .{ known.author, if (known.archived) " · arquivada" else "" }))
            else
                widgets.format(&cell, "", .{});
            theme.text(ui.fonts.regular, note, label.x + 14, label.y + 25, 12, if (row == 0) theme.colors.accent else theme.colors.muted);
            var x = plot_left;
            while (x < plot_right) : (x += 14) rl.drawLineEx(.{ .x = x, .y = y }, .{ .x = @min(x + 6, plot_right), .y = y }, 1, theme.colors.grid);
            if (!modal and ui.right_clicked and ui.hovering(label)) {
                // o botão direito no nome: o menu da ponta da variante
                for (graph.nodes, 0..) |node, index| if (node.row == row and (variant == null or std.mem.startsWith(u8, node.commit.hash, variant.?.commit))) {
                    view.menu_node = index;
                    view.menu_at = rl.getMousePosition();
                };
            }
        }
        // as ligações (do pai ao filho) e as bolinhas
        const positionOf = struct {
            fn at(node: team.Node, left: f32, column_step: f32, first: f32, height: f32) rl.Vector2 {
                return .{ .x = left + column_step * @as(f32, @floatFromInt(node.column)), .y = first + height * (@as(f32, @floatFromInt(node.row)) + 0.5) };
            }
        }.at;
        for (graph.nodes) |node| {
            const child = positionOf(node, plot_left, step, top, row_height);
            for (node.commit.parents, 0..) |parent_hash, parent_index| {
                const parent = graph.nodeOf(parent_hash) orelse continue;
                const from = positionOf(parent.*, plot_left, step, top, row_height);
                const color = laneColor(if (parent_index == 0) node.row else parent.row);
                if (parent.row == node.row) {
                    rl.drawLineEx(from, child, 6, color);
                } else if (parent_index == 0) {
                    // ramificação: desce da linha do pai e segue na da variante
                    const bend: rl.Vector2 = .{ .x = from.x + @min(step * 0.6, 40), .y = child.y };
                    rl.drawSplineSegmentBezierCubic(from, .{ .x = from.x, .y = child.y }, .{ .x = from.x, .y = child.y }, bend, 5, color);
                    rl.drawLineEx(bend, child, 6, color);
                } else {
                    // junção: sobe da variante para a linha que recebeu (tracejada)
                    dashedCurve(from, child, laneColor(parent.row));
                }
            }
        }
        for (graph.nodes, 0..) |node, index| {
            const at = positionOf(node, plot_left, step, top, row_height);
            const color = laneColor(node.row);
            rl.drawCircleV(at, 11, color);
            rl.drawCircleV(at, 7, theme.colors.field);
            if (view.selected_node == index) {
                rl.drawRing(at, 15, 17.5, 0, 360, 40, theme.colors.accent);
            }
            // os marcos (tags) em etiqueta
            for (node.commit.refs) |ref| if (std.mem.startsWith(u8, ref, "tag: ")) {
                const tag = widgets.format(&cell, "{s}", .{ref["tag: ".len..]});
                const tag_width = theme.textWidth(ui.fonts.regular, tag, 13) + 18;
                const tag_rect: rl.Rectangle = .{ .x = at.x - 10, .y = at.y - 52, .width = tag_width, .height = 24 };
                widgets.rounded(tag_rect, 5, theme.withAlpha(theme.colors.ok, 0.15));
                widgets.roundedLines(tag_rect, 5, theme.colors.ok);
                rl.drawLineEx(.{ .x = at.x, .y = at.y - 12 }, .{ .x = at.x + 4, .y = at.y - 28 }, 1, theme.colors.ok);
                theme.text(ui.fonts.regular, tag, tag_rect.x + 9, tag_rect.y + 5, 13, theme.colors.ink);
            };
            const hit: rl.Rectangle = .{ .x = at.x - 14, .y = at.y - 14, .width = 28, .height = 28 };
            if (!modal and ui.hovering(hit)) {
                if (view.menu_node == null) ui.tooltip(hit, widgets.format(&view.node_tip, "{s} · {s} · {s}", .{ node.commit.author, shortDateStatic(node.commit.date), node.commit.subject }));
                if (ui.right_clicked) {
                    view.menu_node = index;
                    view.menu_at = rl.getMousePosition();
                }
            }
            if (!modal and view.menu_node == null and ui.clickedIn(hit)) view.selectNode(index);
        }
        // as datas embaixo
        var last_label: f32 = -1000;
        for (graph.nodes) |node| {
            const at = positionOf(node, plot_left, step, top, row_height);
            if (at.x - last_label < 70) continue;
            last_label = at.x;
            theme.text(ui.fonts.regular, widgets.format(&cell, "{s}", .{shortDay(node.commit.date)}), at.x - 18, top + row_height * @as(f32, @floatFromInt(graph.lanes.len)) + 8, 13, theme.colors.muted);
        }
        view.drawSide(ui, halves.second, overview, graph);
        if (view.menu_node) |index| view.drawContextMenu(ui, graph, index, overview.owner);
    }

    fn selectNode(view: *View, index: usize) void {
        view.selected_node = index;
    }

    /// o nome da variante dona da bolinha (a ponta dela ou a linha)
    fn branchOf(graph: team.Graph, node: team.Node) []const u8 {
        return graph.lanes[node.row].branch;
    }

    fn drawSide(view: *View, ui: *widgets.Ui, rect: rl.Rectangle, overview: *const team.Overview, graph: team.Graph) void {
        const index = view.selected_node orelse {
            _ = widgets.card(ui, rect, "Escolha uma bolinha");
            return;
        };
        const node = graph.nodes[index];
        const lane = graph.lanes[node.row];
        var title: [200:0]u8 = undefined;
        const name = if (lane.variant) |variant| variant.shortName() else lane.branch;
        const inner = widgets.card(ui, rect, widgets.format(&title, "{s} · {s}", .{ name, shortDateStatic(node.commit.date) }));
        var cell: [220:0]u8 = undefined;
        var y = inner.y + 4;
        rl.drawCircleV(.{ .x = inner.x + 12, .y = y + 9 }, 6, laneColor(node.row));
        y = textLine(ui, inner.x + 24, y, widgets.format(&cell, "{s} · {s}", .{ node.commit.author, node.commit.signature.label() }), if (node.commit.signature == .member) theme.colors.ok else theme.colors.warning);
        var fitted_buffer: [220]u8 = undefined;
        y = textLine(ui, inner.x + 6, y, widgets.fitted(ui.fonts.regular, widgets.format(&cell, "{s}", .{node.commit.subject}), 14, inner.width - 12, &fitted_buffer), theme.colors.ink);
        y += 8;
        // no navegador não há o histórico para comparar
        if (!in_browser) {
            view.comparison_variant.show(view.io, view.git_program, view.root, &.{
                .{ .name = "principal", .commit = view.principalCommit() },
                .{ .name = name, .commit = node.commit.hash },
            }, .{ .graphs = false });
            const room = rect.y + rect.height - 14 - 4 * 42 - 20 - y;
            const plane_height = std.math.clamp(room * 0.45, 0, 340);
            if (plane_height > 120) {
                view.comparison_variant.drawPlane(ui, .{ .x = inner.x, .y = y, .width = inner.width, .height = plane_height });
                y += plane_height + 8;
            }
            view.comparison_variant.drawValues(ui, .{ .x = inner.x, .y = y, .width = inner.width, .height = rect.y + rect.height - 14 - 4 * 42 - 26 - y });
        }
        // as ações
        const button_height: f32 = 32;
        const branch = branchOf(graph, node);
        // a variante aberta pode receber a principal; as outras, abrir
        const here = std.mem.eql(u8, branch, overview.status.branch);
        const can_update = here and !in_browser and !std.mem.eql(u8, branch, versioning.principal);
        var bottom = rect.y + rect.height - 14 - 4 * (button_height + 10);
        const modal = view.files.open or view.prompt.open or view.merge != null or view.menu_node != null or view.variant_menu or view.variant_form.open;
        if (widgets.primaryButton(ui, .{ .x = inner.x, .y = bottom, .width = inner.width, .height = button_height }, if (can_update) "Atualizar com a principal" else "Trocar para esta", !view.job.running()) and !modal)
            view.startJob(if (can_update) .update_variant else .switch_to, branch, "");
        bottom += button_height + 10;
        if (view.menuWorks(.merge)) {
            if (dialogs.button(ui, .{ .x = inner.x, .y = bottom, .width = inner.width, .height = button_height }, "Juntar na principal…") and !modal)
                view.startJob(.merge_into_principal, branch, "");
            bottom += button_height + 10;
        }
        if (view.menuWorks(.make_principal)) {
            if (plan_tabs.lockedButton(ui, .{ .x = inner.x, .y = bottom, .width = inner.width, .height = button_height }, "Tornar principal", overview.owner, theme.colors.accent) and !modal)
                view.startJob(.make_principal, branch, "");
            bottom += button_height + 10;
        }
        if (plan_tabs.lockedButton(ui, .{ .x = inner.x, .y = bottom, .width = inner.width, .height = button_height }, "Remover", overview.owner, theme.colors.failure) and !modal)
            view.startJob(.remove, branch, "");
    }

    /// a ação de uma variante funciona aqui? No navegador, comparar e trocar a principal precisam do git, e a principal
    /// de um projeto com papéis só recebe pelo pedido assinado
    fn menuWorks(view: *const View, item: MenuItem) bool {
        if (!in_browser) return true;
        return switch (item) {
            .compare, .make_principal => false,
            .merge => !view.hasFile(aircraft_model.roles.path),
            .switch_to, .new_variant, .rename, .archive, .remove => true,
        };
    }

    /// o projeto aberto tem o arquivo (ou a pasta) `relative`?
    fn hasFile(view: *const View, relative: []const u8) bool {
        var buffer: [1200]u8 = undefined;
        const full = std.fmt.bufPrint(&buffer, "{s}/{s}", .{ view.root, relative }) catch return false;
        std.Io.Dir.cwd().access(view.io, full, .{}) catch return false;
        return true;
    }

    fn drawContextMenu(view: *View, ui: *widgets.Ui, graph: team.Graph, index: usize, owner: bool) void {
        const row_height: f32 = 32;
        var shown: f32 = 0;
        for (std.enums.values(MenuItem)) |item| shown += @floatFromInt(@intFromBool(view.menuWorks(item)));
        const box: rl.Rectangle = .{ .x = view.menu_at.x, .y = view.menu_at.y, .width = 280, .height = row_height * shown + 8 };
        widgets.glow(box, 8);
        widgets.rounded(box, 8, theme.colors.field);
        widgets.roundedLines(box, 8, theme.colors.line);
        var y = box.y + 4;
        const node = graph.nodes[index];
        const branch = branchOf(graph, node);
        for (menu_items, menu_owner_only, std.enums.values(MenuItem)) |caption, owner_only, item| {
            if (!view.menuWorks(item)) continue;
            const row: rl.Rectangle = .{ .x = box.x + 4, .y = y, .width = box.width - 8, .height = row_height };
            const enabled = !owner_only or owner;
            if (enabled and ui.hovering(row)) widgets.rounded(row, 6, theme.colors.hover);
            const color = if (!enabled) theme.colors.line else if (item == .remove) theme.colors.failure else theme.colors.ink;
            const text_width = drawText(ui.fonts.regular, caption, row.x + 12, row.y + 8, 15, color);
            if (owner_only) plan_tabs.drawLock(row.x + 20 + text_width, row.y + 9, color);
            if (enabled and ui.clickedIn(row)) {
                view.menu_node = null;
                switch (item) {
                    .switch_to => view.startJob(.switch_to, branch, ""),
                    .compare => {
                        view.tab = @intFromEnum(Tab.variantes);
                        view.selectNode(index);
                    },
                    .new_variant => if (in_browser) {
                        view.prompt_kind = .new_variant;
                        view.prompt.show("Nova variante", "nome (a partir da variante aberta)", "");
                    } else view.variant_form.show(&view.team_roles, branch),
                    .merge => view.startJob(.merge_into_principal, branch, ""),
                    .make_principal => view.startJob(.make_principal, branch, ""),
                    .rename => {
                        view.prompt_kind = .rename;
                        view.setJobName(branch);
                        view.prompt.show("Renomear variante", "nome novo", shortBranch(branch));
                    },
                    .archive => view.startJob(.archive, branch, ""),
                    .remove => view.startJob(.remove, branch, ""),
                }
                ui.click_taken = true;
                return;
            }
            y += row_height;
        }
        if ((ui.clicked or ui.right_clicked) and !ui.hovering(box)) view.menu_node = null;
        ui.click_taken = true;
    }

    // ------------------------------------------------------------------ Evolução

    /// as variantes marcadas à esquerda, uma por cima da outra: as vistas do avião, os números a cada entrega, os
    /// gráficos e os valores
    fn drawEvolution(view: *View, ui: *widgets.Ui, area: rl.Rectangle, overview: *const team.Overview) void {
        const sides_area = view.pane_evolution.split(ui, area, 180, 400);
        view.keepCompared(overview);
        const list = widgets.card(ui, sides_area.first, "Variantes");
        var sides: [comparison_mod.max_sides]comparison_mod.Side = undefined;
        var count: usize = 0;
        for (0..comparison_mod.max_sides) |slot| {
            const branch = view.comparedAt(slot) orelse continue;
            for (overview.variants) |variant| if (std.mem.eql(u8, variant.name, branch)) {
                sides[count] = .{ .name = variant.shortName(), .commit = variant.commit, .branch = variant.name };
                count += 1;
            };
        }
        var cell: [200:0]u8 = undefined;
        var fitted: [200]u8 = undefined;
        var y = list.y + 4;
        for (overview.variants) |variant| {
            if (variant.archived) continue;
            if (y + 30 > list.y + list.height) break;
            const row: rl.Rectangle = .{ .x = list.x, .y = y, .width = list.width, .height = 30 };
            const place: ?usize = for (sides[0..count], 0..) |side, index| {
                if (std.mem.eql(u8, side.branch, variant.name)) break index;
            } else null;
            if (ui.hovering(row)) widgets.rounded(row, 6, theme.colors.hover);
            const box: rl.Rectangle = .{ .x = row.x + 8, .y = row.y + 7, .width = 16, .height = 16 };
            if (place) |index| widgets.rounded(box, 4, comparison_mod.sideColor(index)) else widgets.roundedLines(box, 4, theme.colors.line);
            theme.text(if (place != null) ui.fonts.bold else ui.fonts.regular, widgets.fitted(ui.fonts.bold, widgets.format(&cell, "{s}", .{variant.shortName()}), 15, row.width - 44, &fitted), row.x + 34, row.y + 7, 15, theme.colors.ink);
            if (ui.clickedIn(row)) view.toggleCompared(variant.name, count);
            y += 34;
        }
        const inner = widgets.card(ui, sides_area.second, "Evolução");
        if (count == 0) return;
        view.comparison_evolution.show(view.io, view.git_program, view.root, sides[0..count], .{ .history = overview.history });
        view.comparison_evolution.drawTabs(ui, .{ .x = inner.x, .y = inner.y, .width = inner.width, .height = 38 }, true);
        view.comparison_evolution.draw(ui, .{ .x = inner.x, .y = inner.y + 46, .width = inner.width, .height = inner.height - 46 });
    }

    fn comparedAt(view: *const View, slot: usize) ?[]const u8 {
        const length = view.compared_len[slot];
        return if (length > 0) view.compared[slot][0..length] else null;
    }

    /// tira as marcas de variantes que não existem mais; sem marca nenhuma, começa com a principal e a variante aberta
    /// (ou a mais nova)
    fn keepCompared(view: *View, overview: *const team.Overview) void {
        var any = false;
        for (0..comparison_mod.max_sides) |slot| {
            const branch = view.comparedAt(slot) orelse continue;
            const still_there = for (overview.variants) |variant| {
                if (std.mem.eql(u8, variant.name, branch)) break true;
            } else false;
            if (still_there) any = true else view.compared_len[slot] = 0;
        }
        if (any) return;
        copyInto(&view.compared[0], &view.compared_len[0], versioning.principal);
        var other: ?versioning.Variant = null;
        for (overview.variants) |variant| {
            if (variant.archived or std.mem.eql(u8, variant.name, versioning.principal)) continue;
            if (other == null or variant.current or (!other.?.current and std.mem.order(u8, variant.date, other.?.date) == .gt)) other = variant;
        }
        if (other) |variant| copyInto(&view.compared[1], &view.compared_len[1], variant.name);
    }

    fn toggleCompared(view: *View, branch: []const u8, count: usize) void {
        for (0..comparison_mod.max_sides) |slot| if (view.comparedAt(slot)) |known| if (std.mem.eql(u8, known, branch)) {
            if (count > 1) view.compared_len[slot] = 0;
            return;
        };
        for (&view.compared, &view.compared_len) |*buffer, *length| if (length.* == 0) return copyInto(buffer, length, branch);
        view.setMessage("no máximo {d} variantes juntas", .{comparison_mod.max_sides});
    }

    // ------------------------------------------------------------------ Juntar

    fn openMerge(view: *View, from: []const u8, into_principal: bool, request: []const u8) void {
        const memory = view.arena.allocator();
        const files = view.repo().resolveConflicts() catch |err| return view.setMessage("não leu os conflitos: {s}", .{@errorName(err)});
        const choices = memory.alloc([]bool, files.len) catch return;
        const file_choice = memory.alloc(bool, files.len) catch return;
        for (files, choices, file_choice) |file, *slot, *whole| {
            const count = if (file.fields) |result| result.conflicts.len else 0;
            slot.* = memory.alloc(bool, count) catch return;
            @memset(slot.*, false);
            whole.* = false;
        }
        view.merge = .{ .files = files, .choices = choices, .file_choice = file_choice, .from = memory.dupe(u8, from) catch from, .into_principal = into_principal, .request = memory.dupe(u8, request) catch "" };
    }

    fn drawMerge(view: *View, ui: *widgets.Ui, width: f32, height: f32) void {
        var merge = &(view.merge.?);
        const overview = view.overview orelse return;
        rl.drawRectangleRec(.{ .x = 0, .y = 0, .width = width, .height = height }, .{ .r = 20, .g = 30, .b = 50, .a = 90 });
        const box: rl.Rectangle = .{ .x = width * 0.12, .y = height * 0.08, .width = width * 0.76, .height = height * 0.84 };
        var title: [200:0]u8 = undefined;
        const inner = widgets.card(ui, box, if (merge.into_principal) widgets.format(&title, "Juntar {s} na principal", .{shortBranch(merge.from)}) else widgets.format(&title, "Atualizar {s}", .{shortBranch(overview.status.branch)}));
        const columns = [_]f32{ inner.x + 6, inner.x + inner.width * 0.40, inner.x + inner.width * 0.58, inner.x + inner.width * 0.76 };
        var y = inner.y + 4;
        theme.text(ui.fonts.regular, "campo", columns[0], y, 14, theme.colors.muted);
        theme.text(ui.fonts.regular, "antes", columns[1], y, 14, theme.colors.muted);
        theme.text(ui.fonts.regular, if (merge.into_principal) "principal" else "aqui", columns[2], y, 14, theme.colors.muted);
        theme.text(ui.fonts.regular, if (merge.into_principal) "variante" else "o que chegou", columns[3], y, 14, theme.colors.muted);
        y += 26;
        const body: rl.Rectangle = .{ .x = inner.x, .y = y, .width = inner.width, .height = inner.height - (y - inner.y) - 60 };
        if (ui.hovering(body)) merge.scroll = @max(0, merge.scroll - ui.wheel * 30);
        ui.pushClip(body);
        y -= merge.scroll;
        const memory = view.arena.allocator();
        var cell: [220:0]u8 = undefined;
        var fitted_buffer: [220]u8 = undefined;
        for (merge.files, 0..) |file, file_index| {
            theme.text(ui.fonts.bold, widgets.format(&cell, "{s}", .{file.path}), columns[0], y, 15, theme.colors.accent);
            y += 24;
            if (file.fields) |result| {
                for (result.conflicts, 0..) |conflict, index| {
                    const texts = [_][]const u8{
                        conflict.path,
                        field_merge.valueText(memory, conflict.base) catch "?",
                        field_merge.valueText(memory, conflict.ours) catch "?",
                        field_merge.valueText(memory, conflict.theirs) catch "?",
                    };
                    for (texts, 0..) |text, column| {
                        const right = if (column + 1 < columns.len) columns[column + 1] else inner.x + inner.width;
                        const cell_rect: rl.Rectangle = .{ .x = columns[column] - 4, .y = y - 3, .width = right - columns[column] - 4, .height = 24 };
                        const chosen = (column == 2 and !merge.choices[file_index][index]) or (column == 3 and merge.choices[file_index][index]);
                        if (chosen) widgets.rounded(cell_rect, 5, theme.colors.selected);
                        if (column >= 2 and ui.clickedIn(cell_rect)) merge.choices[file_index][index] = column == 3;
                        theme.text(ui.fonts.regular, widgets.fitted(ui.fonts.regular, widgets.format(&cell, "{s}", .{text}), 14, cell_rect.width - 8, &fitted_buffer), columns[column], y, 14, if (chosen) theme.colors.accent else theme.colors.ink);
                    }
                    y += 26;
                }
                if (result.conflicts.len == 0) {
                    theme.text(ui.fonts.regular, "juntou sozinho", columns[0], y, 14, theme.colors.ok);
                    y += 26;
                }
            } else {
                // um arquivo que não é ZON: o arquivo inteiro de um lado
                for ([_]bool{ false, true }, 0..) |side, column| {
                    const rect: rl.Rectangle = .{ .x = columns[2 + column] - 4, .y = y - 3, .width = 120, .height = 24 };
                    const chosen = merge.file_choice[file_index] == side;
                    if (chosen) widgets.rounded(rect, 5, theme.colors.selected);
                    theme.text(ui.fonts.regular, if (merge.into_principal) (if (side) "o da variante" else "o da principal") else (if (side) "o que chegou" else "o daqui"), columns[2 + column], y, 14, if (chosen) theme.colors.accent else theme.colors.ink);
                    if (ui.clickedIn(rect)) merge.file_choice[file_index] = side;
                }
                y += 26;
            }
            y += 6;
        }
        ui.popClip();
        const button_y = box.y + box.height - 48;
        if (dialogs.button(ui, .{ .x = inner.x, .y = button_y, .width = 120, .height = 34 }, "Cancelar")) {
            view.merge = null;
            view.queue(.abort_merge);
            return;
        }
        if (plan_tabs.lockedButton(ui, .{ .x = inner.x + 132, .y = button_y, .width = 230, .height = 34 }, "Passar por cima", overview.owner, theme.colors.failure)) {
            const closing = merge.*;
            view.merge = null;
            view.queue(.{ .override_merge = closing });
            return;
        }
        if (merge.into_principal and dialogs.button(ui, .{ .x = inner.x + 374, .y = button_y, .width = 160, .height = 34 }, "Pedir para juntar…")) {
            const from = merge.from;
            if (in_browser) {
                if (view.repo().requestApproval()) |name| view.setMessage("enviado como {s}", .{name}) else |err| view.setMessage("não enviou: {s}", .{@errorName(err)});
            } else {
                view.queue(.abort_merge);
                view.askToMerge(from, "");
            }
            view.merge = null;
            if (in_browser) view.reloadProject();
            return;
        }
        if (widgets.primaryButton(ui, .{ .x = box.x + box.width - 170, .y = button_y, .width = 150, .height = 34 }, "Juntar", true)) {
            const closing = merge.*;
            view.merge = null;
            view.setMessage("juntando…", .{});
            view.queue(.{ .finish_merge = closing });
            return;
        }
        ui.click_taken = true;
    }

    fn finishMerge(view: *View, merge: Merge) void {
        const repository = view.repo();
        const memory = view.arena.allocator();
        for (merge.files, 0..) |file, file_index| {
            if (file.fields) |result| {
                var merged = result.merged;
                for (result.conflicts, 0..) |conflict, index| if (merge.choices[file_index][index]) {
                    field_merge.choose(memory, &merged, conflict.path, conflict.theirs) catch {};
                };
                repository.writeResolved(file.path, merged) catch |err| return view.setMessage("não gravou {s}: {s}", .{ file.path, @errorName(err) });
            } else {
                repository.takeSide(file.path, if (merge.file_choice[file_index]) .theirs else .ours) catch |err| return view.setMessage("não escolheu {s}: {s}", .{ file.path, @errorName(err) });
            }
        }
        var message: [300]u8 = undefined;
        const text = if (merge.into_principal) std.fmt.bufPrint(&message, "Juntar {s} na principal", .{shortBranch(merge.from)}) catch "Juntar" else "Atualizar com o que chegou";
        repository.finishMerge(text) catch |err| return view.setMessage("não fechou a junção: {s}", .{@errorName(err)});
        view.mergeClosed(merge);
    }

    /// a junção com conflito foi gravada: na principal, falta conferir pelas regras e enviar (e fechar o pedido)
    fn mergeClosed(view: *View, merge: Merge) void {
        view.merge = null;
        view.setMessage("juntou", .{});
        if (merge.into_principal and !in_browser) {
            view.setRequestTarget(merge.request);
            view.startJob(.close_merge, "", "");
        }
    }

    // ------------------------------------------------------------------ a thread

    fn setJobName(view: *View, name: []const u8) void {
        view.job_name_len = @min(name.len, view.job_name.len);
        @memcpy(view.job_name[0..view.job_name_len], name[0..view.job_name_len]);
    }

    fn startJob(view: *View, kind: JobKind, name: []const u8, extra: []const u8) void {
        if (view.is_worker) { // a tela começa quando a thread acabar
            view.next_job = kind;
            view.setJobName(name);
            copyInto(&view.job_extra, &view.job_extra_len, extra);
            return;
        }
        if (view.working() and !view.job.active) {
            // depois das mudanças que estão sendo gravadas
            var waiting: WaitingJob = .{ .kind = kind };
            copyInto(&waiting.name, &waiting.name_len, name);
            copyInto(&waiting.extra, &waiting.extra_len, extra);
            view.waiting_jobs.append(std.heap.page_allocator, waiting) catch return;
            return view.setMessage("{s}…", .{jobLabel(kind)});
        }
        if (view.job.running()) return view.setMessage("espere a tarefa anterior acabar", .{});
        view.job_kind = kind;
        view.setJobName(name);
        view.job_extra_len = @min(extra.len, view.job_extra.len);
        @memcpy(view.job_extra[0..view.job_extra_len], extra[0..view.job_extra_len]);
        copyInto(&view.job_root, &view.job_root_len, view.root);
        view.job_error = null;
        view.job_failure_len = 0;
        view.job_conflicts = false;
        view.job_notice_len = 0;
        view.setMessage("{s}…", .{jobLabel(kind)});
        _ = view.job.start(jobThread, .{view});
    }

    fn jobThread(view: *View) void {
        _ = view.job_arena.reset(.free_all);
        const memory = view.job_arena.allocator();
        const name = view.job_name[0..view.job_name_len];
        const extra = view.job_extra[0..view.job_extra_len];
        const root = view.job_root[0..view.job_root_len];
        var git: versioning.GitProcess = .{ .io = view.io, .memory = memory, .root = root, .program = view.git_program };
        var web: web_github.WebRepo = .{ .io = view.io, .memory = memory, .root = root };
        const repository = if (in_browser) web.interface() else git.versioning();
        const outcome: anyerror!void = switch (view.job_kind) {
            .update => if (repository.update()) |result| {
                view.job_conflicts = result.conflicts.len > 0;
            } else |err| err,
            .send => repository.send(),
            .clone => view.cloneJob(memory, extra, name),
            .switch_to => repository.switchTo(name),
            .create => if (in_browser) repository.create(name) else git.createFrom(name, if (extra.len > 0) extra else "HEAD"),
            .send_principal => git.sendPrincipal(),
            .ask_merge => git.askToMerge(name, extra),
            .approve_request => blk: {
                const before = git.currentName() catch |err| break :blk err;
                if (git.approve(name, extra)) |result| {
                    view.job_conflicts = result.conflicts.len > 0;
                    if (!view.job_conflicts) git.reopen(before) catch |err| break :blk err;
                } else |err| {
                    const reason = git.failure;
                    git.reopen(before) catch {};
                    git.failure = reason;
                    break :blk err;
                }
            },
            .answer_request => git.answerRequest(name, view.request_answer, extra),
            .drop_request => git.dropRequest(name),
            .refresh_request => blk: {
                repository.switchTo(name) catch |err| break :blk err;
                const result = git.updateFromPrincipal() catch |err| break :blk err;
                view.job_conflicts = result.conflicts.len > 0;
                if (!view.job_conflicts) git.askToMerge(name, extra) catch |err| break :blk err;
            },
            .update_variant => if (git.updateFromPrincipal()) |result| {
                view.job_conflicts = result.conflicts.len > 0;
            } else |err| err,
            .close_merge => blk: {
                git.closeMerge() catch |err| break :blk err;
                if (view.request_target_len > 0) git.dropRequest(view.request_target[0..view.request_target_len]) catch |err| break :blk err;
            },
            .undo_server => git.undoOnServer(),
            .merge_into_principal => blk: {
                if (!in_browser) {
                    const before = git.currentName() catch |err| break :blk err;
                    if (git.mergeIntoPrincipal(name, "", &.{})) |result| {
                        view.job_conflicts = result.conflicts.len > 0;
                        break :blk;
                    } else |err| {
                        const reason = git.failure;
                        git.reopen(before) catch {};
                        git.failure = reason;
                        break :blk err;
                    }
                }
                if (repository.merge(name)) |result| {
                    view.job_conflicts = result.conflicts.len > 0;
                } else |err| break :blk err;
            },
            .make_principal => repository.makePrincipal(name),
            .remove => repository.remove(name),
            .archive => repository.archive(name),
            .rename => repository.rename(name, extra),
            .login_device, .login_token, .list_github => view.accountJob(memory),
            .google_login, .google_create, .google_free, .google_team, .google_update, .google_delete => view.googleJob(memory),
            .publish_github => view.publishJob(memory, &git),
            // a lista de assinantes e as chaves também vão para o servidor
            .github_invite => blk: {
                view.inviteJob(memory) catch |err| break :blk err;
                git.sendPrincipal() catch |err| break :blk err;
            },
            .github_team => blk: {
                const where = view.account orelse break :blk error.NotFound;
                const token = team_account.loadToken(memory, view.io, where) orelse break :blk error.NoToken;
                var client = view.httpClient(memory);
                defer client.deinit();
                team_account.addTeam(memory, &client, token, name, extra) catch |err| break :blk err;
                git.sendPrincipal() catch |err| break :blk err;
            },
            .accept_invitation => blk: {
                const where = view.account orelse break :blk error.NotFound;
                const token = team_account.loadToken(memory, view.io, where) orelse break :blk error.NoToken;
                var client = view.httpClient(memory);
                defer client.deinit();
                break :blk team_account.acceptInvitation(memory, &client, token, extra);
            },
            .github_remove => blk: {
                view.uninviteJob(memory) catch |err| break :blk err;
                git.sendPrincipal() catch |err| break :blk err;
            },
            .lan_search, .lan_clone, .host_start => view.lanJob(memory),
        };
        copyInto(&view.job_notice, &view.job_notice_len, git.notice);
        outcome catch |err| {
            view.job_error = err;
            const failure = git.failure;
            if (failure.len > 0 or view.job_failure_len == 0) {
                view.job_failure_len = @min(failure.len, view.job_failure.len);
                @memcpy(view.job_failure[0..view.job_failure_len], failure[0..view.job_failure_len]);
            }
        };
    }

    /// recolhe o fim da tarefa (a cada quadro)
    fn poll(view: *View) void {
        view.takeList();
        view.pollWork();
        if (!view.job.finished()) return;
        const kind = view.job_kind;
        if (view.job_error) |err| {
            const reason = switch (err) {
                error.OwnerOnly => "só o capitão pode",
                error.NoToken => "entre no GitHub",
                error.NotFound => if (kind == .github_invite) "esse usuário não existe no GitHub, ou a sua conta não pode convidar neste projeto" else if (kind == .github_team) "só quem administra o projeto na organização pode dar acesso ao time" else if (kind == .accept_invitation) "o convite não vale mais: peça outro ao capitão" else view.job_failure[0..view.job_failure_len],
                error.KeyInUse => "o GitHub só aceita a chave de um PC em um repositório, e a dele já está em outro: ele precisa de uma conta do GitHub (ou a chave sai do outro projeto)",
                error.NeedsUpdate => "a principal andou: atualize a variante com ela e peça de novo",
                error.NoGit => "não achei o git",
                error.NoRemote => "o projeto não tem servidor",
                error.NotProject => "a pasta não é um projeto (falta a marca)",
                else => view.job_failure[0..view.job_failure_len],
            };
            view.setMessage("{s}: {s}", .{ jobLabel(kind), if (reason.len > 0) reason[0 .. std.mem.indexOfAny(u8, reason, "\r\n") orelse reason.len] else @errorName(err) });
        } else if (view.job_notice_len > 0) view.setMessage("{s}", .{view.job_notice[0..view.job_notice_len]}) else view.setMessage("{s}: feito", .{jobLabel(kind)});
        switch (kind) {
            .google_login, .google_create, .google_free, .google_team, .google_update, .google_delete => return view.finishGoogle(kind),
            .login_device, .login_token => {
                view.device_ready.store(false, .release);
                if (view.job_error == null) {
                    view.login = view.account_arena.allocator().dupe(u8, view.job_login[0..view.job_login_len]) catch "";
                    view.setMessage("entrou no GitHub como {s}; a chave deste PC assina as entregas", .{view.login});
                    view.startJob(.list_github, "", "");
                }
                return;
            },
            .lan_search => {
                view.dropClonedRepos();
                if (view.job_error == null) view.setMessage("{d} projeto{s} na rede local", .{ view.lan_projects.len, plural(view.lan_projects.len) });
                return;
            },
            .host_start => {
                view.reloadList();
                return;
            },
            .list_github => {
                view.dropClonedRepos();
                view.markGone();
                if (view.job_error == null) view.setMessage("{d} projeto{s} no GitHub", .{ view.github_repos.len, plural(view.github_repos.len) });
                view.askInvitations();
                return;
            },
            .accept_invitation => {
                if (view.job_error != null) return;
                const full_name = view.job_name[0..view.job_name_len];
                var folder: [1024]u8 = undefined;
                var address: [300]u8 = undefined;
                const path = std.fmt.bufPrint(&folder, "{s}{c}{s}", .{ view.base, std.fs.path.sep, std.fs.path.basenamePosix(full_name) }) catch return;
                std.Io.Dir.cwd().createDirPath(view.io, view.base) catch {};
                return view.startJob(.clone, path, std.fmt.bufPrint(&address, "https://github.com/{s}.git", .{full_name}) catch return);
            },
            else => {},
        }
        if (kind == .clone or kind == .lan_clone) {
            view.reloadList();
            if (view.job_error == null) view.openProject(view.job_name[0..view.job_name_len]);
            return;
        }
        const name = view.job_name[0..view.job_name_len];
        // quem saiu e quem entrou podem ter trocado as chaves; o que chegou também
        if (view.open and !in_browser and view.job_error == null and !view.job_conflicts and kind == .update) view.queue(.configure) else if (view.open and !view.job_conflicts) view.reloadProject();
        if (view.job_conflicts) return view.queue(.{ .conflicts = .{ .from = name, .into_principal = kind == .merge_into_principal or kind == .approve_request, .request = if (kind == .approve_request) name else "" } });
        if (view.job_error) |err| {
            if (kind == .merge_into_principal and err == error.NeedsApproval) view.askToMerge(name, view.job_failure[0..view.job_failure_len]);
            return;
        }
        if (kind == .github_team) {
            view.admit_started = null;
            view.showInviteLink(name, "o time");
        }
        if (kind == .github_invite) {
            view.admit_started = null; // a situação dos membros é relida já
            var lines = std.mem.splitScalar(u8, view.job_extra[0..view.job_extra_len], '\n');
            const github = lines.next() orelse "";
            const key_line = lines.next() orelse "";
            if (github.len > 0 and key_line.len == 0) view.showInviteLink(name, github);
        }
        if (kind == .github_invite and view.invite_by_key) view.setMessage("acesso dado; endereço do projeto copiado", .{});
        if (kind == .update and std.mem.startsWith(u8, view.job_notice[0..view.job_notice_len], "principal alterada")) {
            const captain = if (view.overview) |overview| overview.owner else false;
            var asked = popup.Popup.init(.warning, "Principal alterada sem permissão", undo_popup_tag);
            asked.addText(view.job_notice[0..view.job_notice_len]);
            asked.addText("Neste PC continua a última que vale.");
            asked.addButton("Fechar");
            if (captain) asked.addButton("Desfazer lá");
            _ = popup.show(asked);
        }
    }

    // ------------------------------------------------------------------ a conta

    fn loggingIn(view: *const View) bool {
        return view.job.running() and view.job_kind == .login_device;
    }

    /// o "credential helper" deste programa para o github.com (o token sai do cofre, nunca do endereço)
    fn helperCommand(view: *const View, memory: std.mem.Allocator) []const u8 {
        if (view.signer.len == 0) return "";
        const path = memory.dupe(u8, view.signer) catch return "";
        std.mem.replaceScalar(u8, path, '\\', '/');
        return std.fmt.allocPrint(memory, "!\"{s}\" credencial", .{path}) catch "";
    }

    fn credentialSettings(view: *const View, memory: std.mem.Allocator) []const []const u8 {
        const helper = view.helperCommand(memory);
        if (helper.len == 0) return &.{};
        const setting = std.fmt.allocPrint(memory, "credential.https://github.com.helper={s}", .{helper}) catch return &.{};
        const list = memory.alloc([]const u8, 1) catch return &.{};
        list[0] = setting;
        return list;
    }

    /// baixa o projeto de `address` para `folder` (na thread). Sem conta do GitHub neste PC, um endereço de lá é
    /// tentado primeiro por SSH com a chave do PC (a que o capitão aprovou); se não der, do jeito que foi escrito
    fn cloneJob(view: *View, memory: std.mem.Allocator, address: []const u8, folder: []const u8) !void {
        const clone = versioning.GitProcess.cloneWith;
        if (view.login.len == 0) if (team_account.githubName(address)) |full_name| if (view.account) |where| {
            if (view.signer.len > 0) _ = try team_account.ensureKey(memory, view.io, where, userName(view));
            const ssh = try team_account.sshCommand(memory, view.io, where);
            const setting = try std.fmt.allocPrint(memory, "core.sshCommand={s}", .{ssh});
            if (clone(view.io, memory, view.git_program, try team_account.sshAddress(memory, full_name), folder, &.{setting})) |_| {
                var git: versioning.GitProcess = .{ .io = view.io, .memory = memory, .root = folder, .program = view.git_program };
                return git.setConfig("core.sshCommand", ssh);
            } else |err| if (err == error.NotProject) return err;
            clone(view.io, memory, view.git_program, address, folder, view.credentialSettings(memory)) catch |err| {
                if (err == error.GitFailed) view.setJobFailure("Aguardando permissão do capitão");
                return err;
            };
            return;
        };
        return clone(view.io, memory, view.git_program, address, folder, view.credentialSettings(memory));
    }

    /// copia o código de entrada deste PC (nome, GitHub e a chave pública) para mandar ao dono da equipe
    fn copyEntryCode(view: *View) void {
        if (in_browser) {
            var page_arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
            defer page_arena.deinit();
            return web_github.copyEntryCode(page_arena.allocator(), view.io) catch |err| view.setMessage("a chave deste navegador não abriu: {s}", .{@errorName(err)});
        }
        const where = view.account orelse return view.setMessage("sem a pasta de configuração deste PC", .{});
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer arena.deinit();
        const memory = arena.allocator();
        const key = team_account.ensureKey(memory, view.io, where, userName(view)) catch |err| return view.setMessage("a chave deste PC não abriu: {s}", .{@errorName(err)});
        const code = team_account.entryCode(memory, userName(view), view.login, key.publicLine(memory) catch return) catch return;
        rl.setClipboardText(memory.dupeZ(u8, code) catch return);
        view.setMessage("código de entrada copiado: mande ao capitão da equipe", .{});
    }

    /// prepara o repositório do projeto aberto: a chave do PC assina as entregas (criada na primeira vez, sem
    /// perguntar) e o git pede a senha do GitHub a este programa
    fn configureProject(view: *View) void {
        if (in_browser) return; // no navegador a assinatura e a conta são da página
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer arena.deinit();
        const memory = arena.allocator();
        var git: versioning.GitProcess = .{ .io = view.io, .memory = memory, .root = view.root, .program = view.git_program, .timeout_seconds = 20, .remember = true };
        // quem assina é quem está neste PC (sem nome no git, o primeiro commit sairia com o do dono da marca)
        const name = git.getConfig("user.name") catch "";
        if (name.len == 0) git.setConfig("user.name", if (view.login.len > 0) view.login else (git.ownName() catch null) orelse userName(view)) catch {};
        // o e-mail de um commit fica aberto para quem lê o repositório: vai sempre um que não é de ninguém
        git.ensureProjectAuthor() catch {};
        if (view.account) |where| if (view.signer.len > 0) {
            if (team_account.ensureKey(memory, view.io, where, userName(view))) |key| {
                git.configureSigning(view.signer, where.public) catch {};
                // um projeto criado sem a chave de ninguém: quem é o dono na marca vira dono com a chave deste PC
                if (project_folder.openMarker(memory, view.io, view.root)) |marker| {
                    if (std.mem.eql(u8, marker.dono, userName(view)) or (view.login.len > 0 and std.mem.eql(u8, marker.dono, view.login))) {
                        const public_line = key.publicLine(memory) catch "";
                        if (git.claimOwner(marker.dono, public_line)) |claimed| {
                            if (claimed) view.setMessage("este PC virou o dono de {s} (a chave dele entrou nos assinantes)", .{marker.nome});
                        } else |err| view.setMessage("não pôs a chave do dono: {s} {s}", .{ @errorName(err), git.failure });
                    }
                } else |_| {}
                view.prepareTeamKey(memory, &git, key);
            } else |err| view.setMessage("a chave deste PC não abriu: {s}", .{@errorName(err)});
        };
        const helper = view.helperCommand(memory);
        if (helper.len > 0) git.setConfig("credential.https://github.com.helper", helper) catch {};
        // baixado por SSH com a chave deste PC: o caminho dela pode ter mudado de versão para versão
        const ssh = git.getConfig("core.sshCommand") catch "";
        if (view.account) |where| if (std.mem.indexOf(u8, ssh, "servidores_ssh") != null) {
            if (team_account.sshCommand(memory, view.io, where)) |now| git.setConfig("core.sshCommand", now) catch {} else |_| {}
        };
    }

    /// "Sair do Google": apaga deste PC a autorização da agenda (do cofre do sistema) e o e-mail da conta; nada muda
    /// no Google nem no projeto
    fn googleLogout(view: *View) void {
        const where = view.account orelse return;
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer arena.deinit();
        const memory = arena.allocator();
        team_account.forgetSecret(memory, view.io, where, .google);
        if (std.fs.path.join(memory, &.{ where.dir, "google_conta.txt" })) |file| std.Io.Dir.cwd().deleteFile(view.io, file) catch {} else |_| {}
        view.google_email = "";
        view.plan.google_email = "";
        view.setMessage("a conta do Google saiu deste PC", .{});
    }

    /// os projetos do GitHub juntos por dono: primeiro os da conta, depois os de cada organização ou pessoa, em ordem
    fn groupByOwner(view: *View, memory: std.mem.Allocator) void {
        const list = memory.dupe(team_account.Repo, view.github_repos) catch return;
        std.mem.sort(team_account.Repo, list, view.login, struct {
            fn before(login: []const u8, first: team_account.Repo, second: team_account.Repo) bool {
                const first_own = std.ascii.eqlIgnoreCase(first.owner, login);
                const second_own = std.ascii.eqlIgnoreCase(second.owner, login);
                if (first_own != second_own) return first_own;
                return std.ascii.lessThanIgnoreCase(first.owner, second.owner);
            }
        }.before);
        view.github_repos = list;
    }

    /// tira da lista do GitHub e da rede os que já estão neste PC
    fn dropClonedRepos(view: *View) void {
        view.dropClonedLan();
        if (view.github_repos.len == 0) return;
        const memory = view.github_arena.allocator();
        var kept: std.ArrayList(team_account.Repo) = .empty;
        for (view.github_repos) |repo_item| {
            const local = std.fs.path.join(memory, &.{ view.base, repo_item.name }) catch continue;
            var present = false;
            for (view.entries) |entry| present = present or std.mem.eql(u8, entry.root, local);
            if (!present) kept.append(memory, repo_item) catch {};
        }
        view.github_repos = kept.items;
    }

    fn dropClonedLan(view: *View) void {
        const memory = view.lan_arena.allocator();
        var kept: std.ArrayList(LanProject) = .empty;
        for (view.lan_projects) |item| {
            const local = std.fs.path.join(memory, &.{ view.base, item.name }) catch continue;
            var present = false;
            for (view.entries) |entry| present = present or std.mem.eql(u8, entry.root, local) or std.mem.eql(u8, entry.name, item.name);
            if (!present) kept.append(memory, item) catch {};
        }
        view.lan_projects = kept.items;
    }

    fn httpClient(view: *View, memory: std.mem.Allocator) std.http.Client {
        var client: std.http.Client = .{ .allocator = std.heap.page_allocator, .io = view.io };
        if (view.environ) |environ| client.initDefaultProxies(memory, environ) catch {};
        return client;
    }

    /// entrar (pelo navegador ou com o token colado), cadastrar a chave e listar os projetos (na thread)
    fn accountJob(view: *View, memory: std.mem.Allocator) !void {
        const where = view.account orelse return error.NotFound;
        var client = view.httpClient(memory);
        defer client.deinit();
        switch (view.job_kind) {
            .list_github => {
                const token = team_account.loadToken(memory, view.io, where) orelse return error.NoToken;
                view.invitations = &.{};
                _ = view.github_arena.reset(.free_all);
                const kept = view.github_arena.allocator();
                var all_names: std.ArrayList([]const u8) = .empty;
                view.github_repos = try team_account.projects(kept, &client, token, &all_names);
                view.groupByOwner(kept);
                view.github_all = all_names.items;
                view.github_orgs = team_account.organizations(kept, &client, token) catch &.{};
                view.invitations = team_account.invitations(kept, &client, token) catch &.{};
                view.github_listed = true;
                return;
            },
            .login_device => {
                view.cancel_login.store(false, .release);
                const code = try team_account.startDevice(memory, &client, view.client_id);
                view.device_code_len = @min(code.user_code.len, view.device_code.len);
                @memcpy(view.device_code[0..view.device_code_len], code.user_code[0..view.device_code_len]);
                view.device_uri_len = @min(code.verification_uri.len, view.device_uri.len);
                @memcpy(view.device_uri[0..view.device_uri_len], code.verification_uri[0..view.device_uri_len]);
                view.device_ready.store(true, .release);
                var interval: u32 = code.interval;
                var waited: u32 = 0;
                const token = while (waited < code.expires_in) {
                    var second: u32 = 0;
                    while (second < interval) : (second += 1) {
                        if (view.cancel_login.load(.acquire)) return error.Canceled;
                        view.io.sleep(.fromSeconds(1), .awake) catch {};
                    }
                    waited += interval;
                    switch (try team_account.pollDevice(memory, &client, view.client_id, code.device_code)) {
                        .pending => {},
                        .slow_down => interval += 5,
                        .token => |value| break value,
                        .failed => return error.Refused,
                    }
                } else return error.Timeout;
                try team_account.saveToken(memory, view.io, where, token);
            },
            .login_token => try team_account.saveToken(memory, view.io, where, view.job_extra[0..view.job_extra_len]),
            else => unreachable,
        }
        const token = team_account.loadToken(memory, view.io, where) orelse return error.NoToken;
        const account_user = team_account.user(memory, &client, token) catch |err| {
            team_account.forgetToken(memory, view.io, where);
            return err;
        };
        view.job_login_len = @min(account_user.login.len, view.job_login.len);
        @memcpy(view.job_login[0..view.job_login_len], account_user.login[0..view.job_login_len]);
        std.Io.Dir.cwd().writeFile(view.io, .{ .sub_path = where.account_file, .data = account_user.login }) catch {};
        // a chave do PC vira chave de assinatura da conta (as entregas aparecem "Verified" no GitHub)
        const key = try team_account.ensureKey(memory, view.io, where, account_user.login);
        const title = try std.fmt.allocPrint(memory, "AircraftSimulation ({s})", .{userName(view)});
        team_account.addSigningKey(memory, &client, token, title, try key.publicLine(memory)) catch {};
    }

    /// cria o repositório no GitHub e envia o projeto aberto para lá (na thread)
    /// dá acesso ao repositório do GitHub a quem entrou: colaborador (com conta) ou a chave do PC dela como chave de
    /// acesso do repositório (sem conta). `job_name` = `dono/nome`; `job_extra` = GitHub, chave e nome, um por linha
    fn inviteJob(view: *View, memory: std.mem.Allocator) !void {
        const where = view.account orelse return error.NotFound;
        const token = team_account.loadToken(memory, view.io, where) orelse return error.NoToken;
        var client = view.httpClient(memory);
        defer client.deinit();
        const full_name = view.job_name[0..view.job_name_len];
        var lines = std.mem.splitScalar(u8, view.job_extra[0..view.job_extra_len], '\n');
        const github = lines.next() orelse "";
        const key_line = lines.next() orelse "";
        const name = lines.next() orelse "";
        // quem já tem acesso fica com o que tem (o convite rebaixaria um administrador)
        if (github.len > 0 and team_account.isCollaborator(memory, &client, token, full_name, github)) return;
        if (github.len > 0) return team_account.addCollaborator(memory, &client, token, full_name, github);
        const title = try std.fmt.allocPrint(memory, "AircraftSimulation · {s}", .{name});
        return team_account.addDeployKey(memory, &client, token, full_name, title, key_line);
    }

    /// o convite com código de entrada: a chave de quem entrou vai para os assinantes (com o GitHub dela, ou o nome,
    /// como principal), a chave da equipe é lacrada para ela e, com o projeto no GitHub, ela ganha acesso
    fn approveMember(view: *View, member: team_plan.Member, key_line: []const u8) void {
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer arena.deinit();
        const memory = arena.allocator();
        var name_buffer: [100]u8 = undefined;
        const own_principal = principalOf(&name_buffer, member);
        if (own_principal.len == 0) return;
        // cada navegador da pessoa tem a sua chave, e um não toma o lugar do outro
        const principal = if (fromBrowser(member) and key_line.len > 6) std.fmt.allocPrint(memory, "{s}-{x}", .{ own_principal, @as(u24, @truncate(std.hash.Wyhash.hash(0, versioning.keyOf(key_line) orelse key_line))) }) catch return else own_principal;
        // os assinantes valem os da principal: a mudança vai nela, com qualquer variante aberta
        var git: versioning.GitProcess = .{ .io = view.io, .memory = memory, .root = view.root, .program = view.git_program };
        const before = git.openPrincipal() catch return view.setMessage("a principal não abriu: {s}", .{git.failure});
        defer git.reopen(before) catch |err| view.setMessage("a variante {s} não voltou a abrir: {s}", .{ before, @errorName(err) });
        const signers_full = std.fs.path.join(memory, &.{ view.root, project_folder.signers_path }) catch return;
        const old = std.Io.Dir.cwd().readFileAlloc(view.io, signers_full, memory, .limited(1 << 20)) catch "";
        var kept: std.ArrayList(u8) = .empty;
        var lines = std.mem.splitScalar(u8, old, '\n');
        while (lines.next()) |raw| {
            const line = std.mem.trimEnd(u8, raw, "\r");
            if (line.len == 0) continue;
            const first = line[0 .. std.mem.indexOfScalar(u8, line, ' ') orelse line.len];
            if (std.ascii.eqlIgnoreCase(first, principal)) continue; // a chave nova troca a velha
            kept.print(memory, "{s}\n", .{line}) catch return;
        }
        kept.print(memory, "{s} {s}\n", .{ principal, key_line }) catch return;
        project_folder.writeFiles(memory, view.io, view.root, &.{.{ .path = project_folder.signers_path, .data = kept.items }}) catch |err| return view.setMessage("não gravou a chave: {s}", .{@errorName(err)});
        var paths: std.ArrayList([]const u8) = .empty;
        paths.append(memory, project_folder.signers_path) catch return;
        // com papéis no projeto, a pessoa já entra como membro das áreas da ficha
        if (git.rolesAt(versioning.principal) catch null) |rules| if (rulesWithAreas(memory, rules, principal, member.areas)) |changed| {
            const text = roles.toZon(memory, changed) catch return;
            project_folder.writeFiles(memory, view.io, view.root, &.{.{ .path = roles.path, .data = text }}) catch return;
            paths.append(memory, roles.path) catch return;
        };
        git.versioning().deliver("Assinantes", paths.items) catch |err|
            return view.setMessage("a chave não versionou: {s} {s}", .{ @errorName(err), git.failure });
        view.configureProject(); // lacra a chave da equipe para quem entrou
        view.invite_by_key = false;
        const address = git.getConfig("remote.origin.url") catch "";
        const full_name = team_account.githubName(address) orelse {
            view.setMessage("{s} aprovado; mande o endereço do projeto para baixar", .{member.nome});
            view.invite_next = if (address.len > 0) .send else .none;
            return;
        };
        if (member.github.len == 0) {
            const ssh_address = team_account.sshAddress(memory, full_name) catch return;
            view.clipboard = view.arena.allocator().dupe(u8, ssh_address) catch return;
            view.invite_by_key = true;
        }
        const extra = std.fmt.allocPrint(memory, "{s}\n{s}\n{s}", .{ member.github, key_line, member.nome }) catch return;
        view.setJobName(full_name);
        copyInto(&view.job_extra, &view.job_extra_len, extra);
        view.invite_next = .invite;
    }

    /// o que falta no servidor depois de aprovar ou tirar alguém (começa quando a variante aberta já voltou)
    fn startInviteNext(view: *View) void {
        const next = view.invite_next;
        view.invite_next = .none;
        var name: [256]u8 = undefined;
        var extra: [512]u8 = undefined;
        const name_text = name[0..view.job_name_len];
        const extra_text = extra[0..view.job_extra_len];
        @memcpy(name_text, view.job_name[0..view.job_name_len]);
        @memcpy(extra_text, view.job_extra[0..view.job_extra_len]);
        switch (next) {
            .none => {},
            .send => view.startJob(.send_principal, "", ""),
            .invite => view.startJob(.github_invite, name_text, extra_text),
            .remove => view.startJob(.github_remove, name_text, extra_text),
        }
    }

    /// "Excluir" um membro (só capitão): a chave dele sai dos assinantes e das lacradas, a chave da equipe é trocada
    /// (lacrada de novo só para quem fica, o projeto cifrado de novo com ela; a velha fica neste PC para o histórico)
    /// e, com o projeto no GitHub, o acesso dele lá sai também
    fn removeMember(view: *View, member: team_plan.Member) void {
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer arena.deinit();
        const memory = arena.allocator();
        var name_buffer: [100]u8 = undefined;
        const principal = principalOf(&name_buffer, member);
        // na principal, com qualquer variante aberta
        var git: versioning.GitProcess = .{ .io = view.io, .memory = memory, .root = view.root, .program = view.git_program };
        const before = git.openPrincipal() catch return view.setMessage("a principal não abriu: {s}", .{git.failure});
        defer git.reopen(before) catch |err| view.setMessage("a variante {s} não voltou a abrir: {s}", .{ before, @errorName(err) });
        const signers_full = std.fs.path.join(memory, &.{ view.root, project_folder.signers_path }) catch return;
        const old = std.Io.Dir.cwd().readFileAlloc(view.io, signers_full, memory, .limited(1 << 20)) catch "";
        var kept: std.ArrayList(u8) = .empty;
        var removed_key: []const u8 = "";
        var lines = std.mem.splitScalar(u8, old, '\n');
        while (lines.next()) |raw| {
            const line = std.mem.trimEnd(u8, raw, "\r");
            if (line.len == 0) continue;
            const first = line[0 .. std.mem.indexOfScalar(u8, line, ' ') orelse line.len];
            // quem sai leva junto as chaves dos navegadores
            const with_browser = if (fromBrowser(member)) principal else std.fmt.allocPrint(memory, "{s}{s}", .{ principal, browser_principal }) catch return;
            if (line[0] != '#' and principal.len > 0 and std.ascii.startsWithIgnoreCase(first, with_browser)) {
                if (removed_key.len == 0) removed_key = versioning.keyOf(line[first.len..]) orelse "";
                continue;
            }
            if (line[0] != '#' and principal.len > 0 and std.ascii.eqlIgnoreCase(first, principal)) {
                removed_key = versioning.keyOf(line[first.len..]) orelse "";
                continue;
            }
            kept.print(memory, "{s}\n", .{line}) catch return;
        }
        var changed: std.ArrayList([]const u8) = .empty;
        if (removed_key.len > 0) {
            project_folder.writeFiles(memory, view.io, view.root, &.{.{ .path = project_folder.signers_path, .data = kept.items }}) catch |err| return view.setMessage("não tirou a chave: {s}", .{@errorName(err)});
            changed.append(memory, project_folder.signers_path) catch {};
        }
        if (git.rolesAt(versioning.principal) catch null) |rules| {
            const text = roles.toZon(memory, roles.withoutPerson(memory, rules, principal) catch return) catch return;
            project_folder.writeFiles(memory, view.io, view.root, &.{.{ .path = roles.path, .data = text }}) catch return;
            changed.append(memory, roles.path) catch {};
        }
        // a chave da equipe nova, lacrada só para quem ficou
        var key_changed = false;
        if (view.team_key) |old_key| {
            team_crypto.keepOldKey(view.io, view.root, old_key) catch {};
            const fresh = team_crypto.newTeamKey(view.io);
            const sealed_dir = std.fs.path.join(memory, &.{ view.root, team_crypto.sealed_folder }) catch return;
            std.Io.Dir.cwd().deleteTree(view.io, sealed_dir) catch {};
            var signer_lines = std.mem.tokenizeAny(u8, kept.items, "\r\n");
            while (signer_lines.next()) |line| {
                if (line[0] == '#') continue;
                const public = team_crypto.publicOfLine(line) orelse continue;
                const owner_name = line[0 .. std.mem.indexOfScalar(u8, line, ' ') orelse continue];
                var file_buffer: [100]u8 = undefined;
                const file_name = versioning.slugOf(&file_buffer, owner_name);
                if (file_name.len == 0) continue;
                const sealed = team_crypto.seal(memory, view.io, fresh, public) catch continue;
                const path = std.fmt.allocPrint(memory, "{s}/{s}", .{ team_crypto.sealed_folder, file_name }) catch continue;
                project_folder.writeFiles(memory, view.io, view.root, &.{.{ .path = path, .data = sealed }}) catch continue;
            }
            changed.append(memory, team_crypto.sealed_folder) catch {};
            team_crypto.storeLocal(view.io, view.root, fresh) catch |err| return view.setMessage("não guardou a chave nova: {s}", .{@errorName(err)});
            view.team_key = fresh;
            for (secret_paths) |path| {
                const locked = view.lockFile(memory, fresh, path) catch continue;
                if (locked) |locked_path| changed.append(memory, locked_path) catch {};
            }
            key_changed = true;
        }
        if (changed.items.len > 0) {
            const message = if (key_changed) "Assinantes: chave da equipe trocada" else "Assinantes";
            git.reencrypt(message, changed.items) catch |err| return view.setMessage("a saída não versionou: {s} {s}", .{ @errorName(err), git.failure });
        }
        // o acesso no GitHub
        const address = git.getConfig("remote.origin.url") catch "";
        const full_name = team_account.githubName(address) orelse {
            view.setMessage("{s} saiu da equipe{s}", .{ member.nome, if (key_changed) "; chave da equipe trocada" else "" });
            view.invite_next = if (address.len > 0) .send else .none;
            return;
        };
        const extra = std.fmt.allocPrint(memory, "{s}\n{s}", .{ if (fromBrowser(member)) "" else member.github, removed_key }) catch return;
        view.setJobName(full_name);
        copyInto(&view.job_extra, &view.job_extra_len, extra);
        view.invite_next = .remove;
    }

    /// tira do repositório do GitHub o acesso de quem saiu (colaborador ou chave de acesso). `job_name` =
    /// `dono/nome`; `job_extra` = GitHub e a chave, um por linha
    fn uninviteJob(view: *View, memory: std.mem.Allocator) !void {
        const where = view.account orelse return error.NotFound;
        const token = team_account.loadToken(memory, view.io, where) orelse return error.NoToken;
        var client = view.httpClient(memory);
        defer client.deinit();
        const full_name = view.job_name[0..view.job_name_len];
        var lines = std.mem.splitScalar(u8, view.job_extra[0..view.job_extra_len], '\n');
        const github = lines.next() orelse "";
        const key_line = lines.next() orelse "";
        if (github.len > 0) try team_account.removeCollaborator(memory, &client, token, full_name, github);
        if (key_line.len > 0) try team_account.removeDeployKey(memory, &client, token, full_name, key_line);
    }

    fn publishJob(view: *View, memory: std.mem.Allocator, git: *versioning.GitProcess) !void {
        const where = view.account orelse return error.NotFound;
        const token = team_account.loadToken(memory, view.io, where) orelse return error.NoToken;
        var client = view.httpClient(memory);
        defer client.deinit();
        const organization: ?[]const u8 = if (view.job_extra_len > 0) view.job_extra[0..view.job_extra_len] else null;
        const created = try team_account.createRepo(memory, &client, token, organization, view.job_name[0..view.job_name_len], view.publish_private);
        const helper = view.helperCommand(memory);
        if (helper.len > 0) try git.setConfig("credential.https://github.com.helper", helper);
        try git.publish(created.clone_url);
    }

    // ------------------------------------------------------------------ a rede local

    /// roda a linha de comando dos projetos (`aircraftsim_repo.py`); devolve a saída, ou a falha em `job_failure`
    fn runCli(view: *View, memory: std.mem.Allocator, arguments: []const []const u8, timeout_seconds: i64) ![]const u8 {
        if (view.cli.len == 0) return error.NoCli;
        var argv: std.ArrayList([]const u8) = .empty;
        try argv.appendSlice(memory, &.{ view.python, view.cli });
        try argv.appendSlice(memory, arguments);
        const result = std.process.run(memory, view.io, .{
            .argv = argv.items,
            .stdout_limit = .limited(4 << 20),
            .stderr_limit = .limited(64 << 10),
            .timeout = .{ .duration = .{ .raw = .fromSeconds(timeout_seconds), .clock = .awake } },
        }) catch |err| {
            view.setJobFailure(if (err == error.FileNotFound) "não achei o Python" else @errorName(err));
            return error.CliFailed;
        };
        if (!(result.term == .exited and result.term.exited == 0)) {
            view.setJobFailure(std.mem.trim(u8, result.stderr, " \r\n"));
            return error.CliFailed;
        }
        return result.stdout;
    }

    fn setJobFailure(view: *View, text: []const u8) void {
        view.job_failure_len = @min(text.len, view.job_failure.len);
        @memcpy(view.job_failure[0..view.job_failure_len], text[0..view.job_failure_len]);
    }

    /// a senha deste servidor já está guardada neste PC? (o arquivo da linha de comando)
    fn knowsServer(view: *View, address: []const u8) bool {
        const where = view.account orelse return false;
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer arena.deinit();
        const memory = arena.allocator();
        const path = std.fs.path.join(memory, &.{ where.dir, "servidores.json" }) catch return false;
        const text = std.Io.Dir.cwd().readFileAlloc(view.io, path, memory, .limited(1 << 20)) catch return false;
        const value = std.json.parseFromSliceLeaky(std.json.Value, memory, text, .{}) catch return false;
        return value == .object and value.object.contains(address);
    }

    fn hostStatePath(view: *const View, memory: std.mem.Allocator) ?[]const u8 {
        const where = view.account orelse return null;
        return std.fs.path.join(memory, &.{ where.dir, "servidor.json" }) catch null;
    }

    fn serverFolder(view: *const View, memory: std.mem.Allocator) []const u8 {
        const parent = std.fs.path.dirname(view.base) orelse ".";
        return std.fs.path.join(memory, &.{ parent, "servidor" }) catch "servidor";
    }

    /// procurar, entrar e baixar, hospedar (na thread)
    fn lanJob(view: *View, memory: std.mem.Allocator) !void {
        switch (view.job_kind) {
            .lan_search => {
                const output = try view.runCli(memory, &.{ "procurar", "--json", "--segundos", "3" }, 30);
                _ = view.lan_arena.reset(.free_all);
                const lan_memory = view.lan_arena.allocator();
                const value = std.json.parseFromSliceLeaky(std.json.Value, lan_memory, output, .{}) catch return error.BadReply;
                var found: std.ArrayList(LanProject) = .empty;
                if (value == .array) for (value.array.items) |server| {
                    if (server != .object) continue;
                    const server_name = jsonText(server.object, "nome");
                    const address = jsonText(server.object, "endereco");
                    const list = server.object.get("projetos") orelse continue;
                    if (list != .array) continue;
                    for (list.array.items) |project| if (project == .object) try found.append(lan_memory, .{
                        .server = server_name,
                        .address = address,
                        .name = jsonText(project.object, "nome"),
                        .path = jsonText(project.object, "caminho"),
                    });
                };
                view.lan_projects = found.items;
            },
            .lan_clone => {
                const item = view.lan_projects[view.pending_lan];
                const password = view.job_extra[0..view.job_extra_len];
                if (password.len > 0) _ = try view.runCli(memory, &.{ "entrar", item.address, "--usuario", userName(view), "--senha", password }, 30);
                const target = try std.fs.path.join(memory, &.{ view.base, item.name });
                try std.Io.Dir.cwd().createDirPath(view.io, view.base);
                const origin = try std.fmt.allocPrint(memory, "{s}/{s}", .{ item.address, item.path });
                _ = try view.runCli(memory, &.{ "clonar", origin, target }, 600);
                view.setJobName(target);
            },
            .host_start => {
                const folder = view.serverFolder(memory);
                // os projetos deste PC que ainda não têm servidor vão para a pasta do servidor
                for (view.entries) |entry| {
                    var git: versioning.GitProcess = .{ .io = view.io, .memory = memory, .root = entry.root, .program = view.git_program, .timeout_seconds = 60 };
                    const status = git.versioning().status() catch continue;
                    if (status.has_remote) continue;
                    _ = view.runCli(memory, &.{ "publicar", entry.root, folder }, 300) catch continue;
                    const bare = try std.fmt.allocPrint(memory, "{s}.git", .{bareName(try memory.alloc(u8, entry.name.len), entry.name)});
                    const remote_path = try std.fs.path.join(memory, &.{ folder, bare });
                    _ = git.setConfig("remote.origin.url", remote_path) catch {};
                    _ = git.setConfig("remote.origin.fetch", "+refs/heads/*:refs/remotes/origin/*") catch {};
                }
                const state_path = view.hostStatePath(memory) orelse return error.NotFound;
                std.Io.Dir.cwd().deleteFile(view.io, state_path) catch {};
                const name = try std.fmt.allocPrint(memory, "PC de {s}", .{userName(view)});
                if (view.cli.len == 0) return error.NoCli;
                // com o site, quem vem pelo navegador entra pela mesma tela (a página fala com este servidor)
                const with_site = [_][]const u8{ view.python, view.cli, "servir", "--pasta", folder, "--nome", name, "--estado", state_path, "--site", view.site_folder };
                view.host_child = try std.process.spawn(view.io, .{
                    .argv = if (view.site_folder.len > 0) &with_site else with_site[0 .. with_site.len - 2],
                    .stdin = .ignore,
                    .stdout = .ignore,
                    .stderr = .ignore,
                });
            },
            else => unreachable,
        }
    }

    /// lê o endereço e a senha que o servidor gravou ao começar
    fn readHostInfo(view: *View) void {
        if (view.host_child == null or view.host_info != null) return;
        _ = view.host_arena.reset(.free_all);
        const memory = view.host_arena.allocator();
        const path = view.hostStatePath(memory) orelse return;
        const text = std.Io.Dir.cwd().readFileAlloc(view.io, path, memory, .limited(1 << 20)) catch return;
        const value = std.json.parseFromSliceLeaky(std.json.Value, memory, text, .{}) catch return;
        if (value != .object) return;
        view.host_info = .{
            .address = jsonText(value.object, "endereco"),
            .name = jsonText(value.object, "nome"),
            .password = jsonText(value.object, "senha"),
            .folder = jsonText(value.object, "pasta"),
        };
    }

    fn stopHosting(view: *View) void {
        if (view.host_child) |*child| child.kill(view.io);
        view.host_child = null;
        view.host_info = null;
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer arena.deinit();
        if (view.hostStatePath(arena.allocator())) |path| std.Io.Dir.cwd().deleteFile(view.io, path) catch {};
        view.setMessage("parou de hospedar", .{});
    }

    fn drawDevice(view: *View, ui: *widgets.Ui, width: f32, height: f32) void {
        rl.drawRectangleRec(.{ .x = 0, .y = 0, .width = width, .height = height }, .{ .r = 20, .g = 30, .b = 50, .a = 90 });
        const box: rl.Rectangle = .{ .x = (width - 520) / 2, .y = height * 0.25, .width = 520, .height = 250 };
        const inner = widgets.card(ui, box, "Entrar no GitHub");
        if (!view.device_ready.load(.acquire)) {
            theme.text(ui.fonts.regular, "pedindo o código…", inner.x + 10, inner.y + 10, 16, theme.colors.muted);
        } else {
            var code: [40:0]u8 = undefined;
            const text = widgets.format(&code, "{s}", .{view.device_code[0..view.device_code_len]});
            const text_width = theme.textWidth(ui.fonts.bold, text, 40);
            theme.text(ui.fonts.bold, text, box.x + (box.width - text_width) / 2, inner.y + 20, 40, theme.colors.ink);
            var link: [180:0]u8 = undefined;
            const uri = widgets.format(&link, "{s}", .{view.device_uri[0..view.device_uri_len]});
            if (!view.device_opened) {
                view.device_opened = true;
                openBrowser(view, view.device_uri[0..view.device_uri_len]);
                rl.setClipboardText(text); // depois do endereço: o que fica copiado é o código, para colar na página
            }
            // o endereço também é um link: o clique tenta abrir de novo
            const uri_width = theme.textWidth(ui.fonts.regular, uri, 15);
            const uri_rect: rl.Rectangle = .{ .x = box.x + (box.width - uri_width) / 2, .y = inner.y + 78, .width = uri_width, .height = 20 };
            theme.text(ui.fonts.regular, uri, uri_rect.x, uri_rect.y + 2, 15, theme.colors.accent);
            if (ui.hovering(uri_rect)) {
                rl.drawLineV(.{ .x = uri_rect.x, .y = uri_rect.y + 19 }, .{ .x = uri_rect.x + uri_width, .y = uri_rect.y + 19 }, theme.colors.accent);
                rl.setMouseCursor(.pointing_hand);
            }
            if (ui.clickedIn(uri_rect)) {
                openBrowser(view, view.device_uri[0..view.device_uri_len]);
                rl.setClipboardText(text);
            }
            if (view.browser.load(.acquire) == .failed) {
                const note = "o navegador não abriu: cole o endereço no navegador e digite o código";
                const note_width = theme.textWidth(ui.fonts.regular, note, 13);
                theme.text(ui.fonts.regular, note, box.x + (box.width - note_width) / 2, inner.y + 108, 13, theme.colors.warning);
            }
            if (widgets.primaryButton(ui, .{ .x = box.x + box.width - 230, .y = box.y + box.height - 52, .width = 210, .height = 34 }, "Abrir no navegador", true)) {
                openBrowser(view, view.device_uri[0..view.device_uri_len]);
                rl.setClipboardText(text);
            }
        }
        if (dialogs.button(ui, .{ .x = box.x + 20, .y = box.y + box.height - 52, .width = 120, .height = 34 }, "Cancelar")) view.cancel_login.store(true, .release);
        ui.click_taken = true;
    }

    // ------------------------------------------------------------------ janelas

    /// a janela "Enviar para o GitHub": onde criar (a conta ou uma organização), o nome e se é privado; nada vai para
    /// o GitHub sem o "Criar e enviar"
    fn drawPublish(view: *View, ui: *widgets.Ui, width: f32, height: f32) void {
        if (rl.isKeyPressed(.escape)) {
            view.publish_open = false;
            return;
        }
        rl.drawRectangleRec(.{ .x = 0, .y = 0, .width = width, .height = height }, .{ .r = 20, .g = 30, .b = 50, .a = 90 });
        const owners = 1 + view.github_orgs.len;
        const chip_rows: f32 = @floatFromInt((owners + 2) / 3);
        const box: rl.Rectangle = .{ .x = (width - 560) / 2, .y = height * 0.2, .width = 560, .height = 250 + chip_rows * 38 };
        const inner = widgets.card(ui, box, "Enviar para o GitHub");
        const font = ui.fonts.regular;
        var y = inner.y + 6;
        theme.text(font, "onde", inner.x + 10, y, 14, theme.colors.label);
        y += 22;
        const chip_width = (inner.width - 20 - 16) / 3;
        for (0..owners) |index| {
            const column: f32 = @floatFromInt(index % 3);
            const row: f32 = @floatFromInt(index / 3);
            const chip: rl.Rectangle = .{ .x = inner.x + 10 + column * (chip_width + 8), .y = y + row * 38, .width = chip_width, .height = 30 };
            const chosen = index == view.publish_owner;
            widgets.rounded(chip, 6, if (chosen) theme.colors.accent else if (ui.hovering(chip)) theme.colors.selected else theme.colors.field);
            if (!chosen) widgets.roundedLines(chip, 6, theme.colors.line);
            var caption: [120]u8 = undefined;
            const owner = if (index == 0) view.login else view.github_orgs[index - 1];
            const label = widgets.fitted(font, owner, 15, chip.width - 16, &caption);
            theme.text(font, label, chip.x + 8, chip.y + 7, 15, if (chosen) theme.colors.on_accent else theme.colors.ink);
            if (ui.clickedIn(chip)) view.publish_owner = index;
        }
        y += chip_rows * 38 + 8;
        theme.text(font, "nome do repositório", inner.x + 10, y, 14, theme.colors.label);
        y += 22;
        const field: rl.Rectangle = .{ .x = inner.x + 10, .y = y, .width = inner.width - 20, .height = 30 };
        _ = ui_kit.raygui.textBox(field, &view.publish_name, true);
        y += 44;
        const check: rl.Rectangle = .{ .x = inner.x + 10, .y = y, .width = 20, .height = 20 };
        widgets.checkBox(check, view.publish_private);
        theme.text(font, "privado (só quem for convidado vê)", check.x + 30, y + 2, 15, theme.colors.ink);
        if (ui.clickedIn(.{ .x = check.x, .y = y, .width = 320, .height = 22 })) view.publish_private = !view.publish_private;
        const name = std.mem.sliceTo(&view.publish_name, 0);
        const ready = name.len > 0 and !view.job.running();
        const bottom = box.y + box.height - 52;
        if (dialogs.button(ui, .{ .x = box.x + 20, .y = bottom, .width = 120, .height = 34 }, "Cancelar")) view.publish_open = false;
        const confirmed = widgets.primaryButton(ui, .{ .x = box.x + box.width - 230, .y = bottom, .width = 210, .height = 34 }, "Criar e enviar", ready) or
            (ready and (rl.isKeyPressed(.enter) or rl.isKeyPressed(.kp_enter)));
        ui.click_taken = true;
        if (!confirmed) return;
        view.publish_open = false;
        const organization = if (view.publish_owner == 0) "" else view.github_orgs[view.publish_owner - 1];
        view.startJob(.publish_github, name, organization);
    }

    /// enquanto o login do Google espera o navegador
    fn drawGoogleWait(view: *View, ui: *widgets.Ui, width: f32, height: f32) void {
        rl.drawRectangleRec(.{ .x = 0, .y = 0, .width = width, .height = height }, .{ .r = 20, .g = 30, .b = 50, .a = 90 });
        const box: rl.Rectangle = .{ .x = (width - 520) / 2, .y = height * 0.25, .width = 520, .height = 190 };
        const inner = widgets.card(ui, box, "Entrar no Google");
        theme.text(ui.fonts.regular, "escolha a sua conta na página que abriu no navegador", inner.x + 10, inner.y + 14, 15, theme.colors.ink);
        theme.text(ui.fonts.regular, "endereço copiado", inner.x + 10, inner.y + 40, 13, theme.colors.muted);
        if (dialogs.button(ui, .{ .x = box.x + 20, .y = box.y + box.height - 52, .width = 120, .height = 34 }, "Cancelar")) {
            if (view.google_loopback) |loopback| loopback.cancel();
        }
        if (widgets.primaryButton(ui, .{ .x = box.x + box.width - 230, .y = box.y + box.height - 52, .width = 210, .height = 34 }, "Abrir de novo", true))
            openBrowser(view, view.google_url[0..view.google_url_len]);
        ui.click_taken = true;
    }

    fn drawWindows(view: *View, ui: *widgets.Ui, width: f32, height: f32) void {
        const screen: rl.Rectangle = .{ .x = 0, .y = 0, .width = width, .height = height };
        if (view.browser.load(.acquire) == .failed and !view.loggingIn()) {
            view.browser.store(.idle, .release);
            view.setMessage("o navegador não abriu; o endereço está copiado (o porquê fica em navegador.log, na pasta de configuração)", .{});
        }
        if (view.prompt.draw(ui, screen)) |answer| view.answerPrompt(answer);
        if (view.files.draw(ui, screen)) |path| view.answerFile(path);
        if (view.publish_open) view.drawPublish(ui, width, height);
        if (view.google_url_ready.load(.acquire)) {
            view.google_url_ready.store(false, .release);
            openBrowser(view, view.google_url[0..view.google_url_len]);
        }
        if (view.job.running() and view.job_kind == .google_login) view.drawGoogleWait(ui, width, height);
        if (view.plan_form.copy_asked) {
            view.plan_form.copy_asked = false;
            view.copyInviteLink();
        }
        if (view.plan_form.suggest_asked and !view.job.running()) view.askFreeTimes();
        if (view.plan_form.open) {
            var marked: [64]i64 = undefined;
            const marked_count = plan_tabs.markedDays(&view.plan.schedule, &marked);
            view.plan_form.sprints = view.plan.stories.sprints;
            view.feedInvite();
            if (view.plan_form.draw(ui, screen, view.plan.team.membros, plan_tabs.today(view.io), marked[0..marked_count], view.arena.allocator())) |result| view.savePlanResult(result);
        }
        if (view.team_roles.people) |people| if (roles_tabs.drawPeople(ui, screen, &view.team_roles, view.arena.allocator())) |rules| {
            view.saveRules(rules, if (people == .captains) "Papéis: capitães" else "Papéis: pessoas da área");
        };
        if (view.variant_form.draw(ui, screen, &view.team_roles, view.arena.allocator())) |name| {
            view.startJob(.create, name, view.variant_form.base[0..view.variant_form.base_length]);
        }
        if (popup.draw(ui, screen)) |answer| {
            if (answer.tag == area_popup_tag) {
                if (answer.button == 1) if (view.area_target) |index| if (index < view.team_roles.rules.areas.len) {
                    view.team_roles.selected_area = null;
                    view.saveRules(roles.without(view.arena.allocator(), view.team_roles.rules, index) catch return, "Papéis: área apagada");
                };
            } else if (answer.tag == undo_popup_tag) {
                if (answer.button == 1) view.startJob(.undo_server, "", "");
            } else if (answer.tag == gone_popup_tag) view.answerGone(answer.button) else if (answer.tag == remove_popup_tag) view.answerRemove(answer.button) else if (answer.tag == locked_popup_tag) {
                if (answer.button == 1) view.copyEntryCode();
            } else if (answer.tag == invitation_popup_tag) {
                if (answer.button == 1) view.acceptInvitation() else view.askInvitations();
            } else if (answer.tag == link_popup_tag) {
                if (answer.button == 1) {
                    view.copyInviteLink();
                }
            } else if (answer.tag == admit_popup_tag) {
                if (answer.button == 1 and view.open) {
                    view.plan_form.show(.invite, plan_tabs.today(view.io));
                    view.plan_form.takeEntryCode(view.admit_code);
                }
            } else _ = view.answerWatch(answer);
        }
        if (view.loggingIn()) view.drawDevice(ui, width, height);
    }

    fn answerPrompt(view: *View, answer: []const u8) void {
        const kind = view.prompt_kind;
        view.prompt_kind = .none;
        const text = std.mem.trim(u8, answer, " \t");
        if (text.len == 0) return;
        switch (kind) {
            .none => {},
            .new_variant => view.startJob(.create, text, ""),
            .new_area, .rename_area, .area_files => view.changeArea(kind, text),
            .request_title => {
                var branch: [160]u8 = undefined;
                const length = view.request_target_len;
                @memcpy(branch[0..length], view.request_target[0..length]);
                view.startJob(.ask_merge, branch[0..length], text);
            },
            .request_change, .request_refuse => {
                view.request_answer = if (kind == .request_change) .mudar else .recusado;
                view.startJob(.answer_request, view.request_target[0..view.request_target_len], text);
            },
            .rename => view.startJob(.rename, view.job_name[0..view.job_name_len], text),
            .token => if (in_browser) {
                view.setMessage("entrando no GitHub…", .{});
                web_github.request(.{ .op = "entrar", .token = text });
            } else view.startJob(.login_token, "", text),
            .publish_name => view.startJob(.publish_github, text, ""),
            .member_email => view.saveContact(view.email_member, text),
            .new_project => {
                if (in_browser) return view.createProject(text);
                view.setMessage("criando {s}…", .{text});
                view.queue(.{ .new_project = text });
            },
            .new_task, .new_meeting, .new_deadline, .invite, .group_email => view.savePlan(kind, text),
            .web_name => {
                view.web_name_len = @min(text.len, view.web_name.len);
                @memcpy(view.web_name[0..view.web_name_len], text[0..view.web_name_len]);
                view.prompt_kind = .web_password;
                view.prompt.show("Entrar na rede", "senha da equipe (quem hospeda vê na tela dele)", "");
            },
            .web_password => {
                view.setMessage("entrando…", .{});
                web_github.request(.{ .op = "entrar_rede", .nome = view.web_name[0..view.web_name_len], .senha = text });
            },
            .lan_password => if (view.pending_lan < view.lan_projects.len) view.startJob(.lan_clone, view.lan_projects[view.pending_lan].name, text),
            .clone_url => {
                // a pasta: o último pedaço do endereço, sem o .git
                var name = text;
                if (std.mem.lastIndexOfAny(u8, name, "/\\:")) |cut| name = name[cut + 1 ..];
                if (std.mem.endsWith(u8, name, ".git")) name = name[0 .. name.len - 4];
                if (name.len == 0) name = "projeto";
                var folder: [1024]u8 = undefined;
                const path = std.fmt.bufPrint(&folder, "{s}{c}{s}", .{ view.base, std.fs.path.sep, name }) catch return;
                std.Io.Dir.cwd().createDirPath(view.io, view.base) catch {};
                view.startJob(.clone, path, text);
            },
        }
    }

    /// área nova, nome novo ou arquivos de uma área: monta as regras e grava
    fn changeArea(view: *View, kind: PromptKind, text: []const u8) void {
        const memory = view.arena.allocator();
        const rules = view.team_roles.rules;
        if (kind == .new_area) {
            const parent = if (view.area_target) |index| rules.areas[index].nome else "";
            var changed = rules;
            changed.areas = std.mem.concat(memory, roles.Area, &.{ rules.areas, &.{.{ .nome = text, .pai = parent }} }) catch return;
            return view.saveRules(changed, "Papéis: área nova");
        }
        const index = view.area_target orelse return;
        if (index >= rules.areas.len) return;
        if (kind == .rename_area) return view.saveRules(roles.renamed(memory, rules, index, text) catch return, "Papéis: área renomeada");
        const areas = memory.dupe(roles.Area, rules.areas) catch return;
        areas[index].arquivos = splitList(memory, text);
        var changed = rules;
        changed.areas = areas;
        view.saveRules(changed, "Papéis: arquivos da área");
    }

    /// o que a pessoa pediu nas abas Cronograma, Otimização e Equipe
    fn answerPlan(view: *View, request: plan_tabs.Request, modal: bool) void {
        view.plan_form.area_names = view.plan.area_names;
        if (modal or (view.job.running() and jobReadsPlan(view.job_kind))) return;
        switch (request) {
            .none => {},
            .new_task => view.plan_form.show(.task, plan_tabs.today(view.io)),
            .new_meeting => view.plan_form.show(.meeting, plan_tabs.today(view.io)),
            .meeting_on => |day| view.plan_form.show(.meeting, day),
            .new_deadline => view.plan_form.show(.deadline, plan_tabs.today(view.io)),
            .invite => view.openInvite(),
            .invite_link => |index| if (index < view.plan.team.membros.len) view.inviteAccount(view.plan.team.membros[index].github, view.plan.team.membros[index].nome),
            .group_email => view.askPlan(.group_email, "Grupo de e-mail", "endereço do grupo", if (view.plan.contacts.grupo_email.len > 0) view.plan.contacts.grupo_email else view.plan.team.grupo_email),
            .member_email => |index| if (index < view.plan.team.membros.len) {
                view.email_member = index;
                const member = view.plan.team.membros[index];
                var question: [160]u8 = undefined;
                view.askPlan(.member_email, "E-mail", std.fmt.bufPrint(&question, "e-mail de {s}", .{member.nome}) catch "e-mail", team_plan.emailOf(view.plan.contacts, view.plan.team, member.nome));
            },
            .google_login => view.startJob(.google_login, "", ""),
            .google_logout => view.googleLogout(),
            .pick_run => |index| view.plan.selected_run = index,
            .finish_task => |index| view.finishTask(index),
            .calendar => |index| view.openCalendar(index),
            .team_calendar => view.startJob(.google_team, "", ""),
            .take_run => |index| view.takeRun(index),
            .new_story => view.plan_form.show(.story, plan_tabs.today(view.io) + 7),
            .new_sprint => view.plan_form.show(.sprint, plan_tabs.today(view.io)),
            .move_story => |move| view.changeStories(move.index, .{ .move = move.state }),
            .remove_story => |index| view.changeStories(index, .remove),
            .open_sprint => |index| if (index < view.plan.stories.sprints.len) view.plan_form.editSprint(index, view.plan.stories.sprints[index], plan_tabs.today(view.io)),
            .open_story => |index| if (index < view.plan.stories.historias.len) view.plan_form.editStory(index, view.plan.stories.historias[index], view.plan.team.membros, plan_tabs.today(view.io)),
            .open_member => |index| if (index < view.plan.team.membros.len) view.openMember(index),
            .open_task => |index| if (index < view.plan.schedule.tarefas.len) view.plan_form.editTask(index, view.plan.schedule.tarefas[index], view.plan.team.membros, plan_tabs.today(view.io)),
            .open_meeting => |index| if (index < view.plan.schedule.reunioes.len) view.plan_form.editMeeting(index, view.plan.schedule.reunioes[index], plan_tabs.today(view.io)),
            .open_deadline => |index| if (index < view.plan.schedule.prazos.len) view.plan_form.editDeadline(index, view.plan.schedule.prazos[index], plan_tabs.today(view.io)),
        }
    }

    /// muda o quadro das histórias (arrastar de coluna, tirar), grava e versiona
    fn changeStories(view: *View, index: usize, change: union(enum) { move: team_plan.StoryState, remove }) void {
        const memory = view.arena.allocator();
        var stories = view.plan.stories;
        if (index >= stories.historias.len) return;
        var list = memory.dupe(team_plan.Story, stories.historias) catch return;
        var message_buffer: [200]u8 = undefined;
        const message = switch (change) {
            .move => |target| blk: {
                list[index].estado = target;
                break :blk std.fmt.bufPrint(&message_buffer, "Histórias: {s} em {s}", .{ list[index].id, @tagName(target) }) catch "Histórias";
            },
            .remove => blk: {
                const removed = list[index].id;
                std.mem.copyForwards(team_plan.Story, list[index..], list[index + 1 ..]);
                list = list[0 .. list.len - 1];
                break :blk std.fmt.bufPrint(&message_buffer, "Histórias: {s} excluída", .{removed}) catch "Histórias";
            },
        };
        stories.historias = list;
        view.writePlan(.{ .stories = stories }, message);
    }

    /// o que um dos arquivos do Time vira depois de uma mudança
    const PlanFile = union(enum) { schedule: team_plan.Schedule, team: team_plan.Team, stories: team_plan.Stories };

    /// muda um arquivo do Time: a tela já mostra o novo, e o git grava e faz o commit com `message` por trás
    fn writePlan(view: *View, file: PlanFile, message: []const u8) void {
        const memory = view.arena.allocator();
        const refused = "não gravou: {s}";
        const path, const text = switch (file) {
            .schedule => |schedule| blk: {
                const text = team_plan.toZon(memory, schedule) catch |err| return view.setMessage(refused, .{@errorName(err)});
                view.plan.schedule = team_plan.parse(team_plan.Schedule, memory, text) catch |err| return view.setMessage(refused, .{@errorName(err)});
                break :blk .{ team_plan.schedule_path, text };
            },
            .team => |team_file| blk: {
                const text = team_plan.toZon(memory, team_file) catch |err| return view.setMessage(refused, .{@errorName(err)});
                view.plan.team = team_plan.parse(team_plan.Team, memory, text) catch |err| return view.setMessage(refused, .{@errorName(err)});
                break :blk .{ team_plan.team_path, text };
            },
            .stories => |stories| blk: {
                const text = team_plan.toZon(memory, stories) catch |err| return view.setMessage(refused, .{@errorName(err)});
                view.plan.stories = team_plan.parse(team_plan.Stories, memory, text) catch |err| return view.setMessage(refused, .{@errorName(err)});
                break :blk .{ team_plan.stories_path, text };
            },
        };
        view.setMessage("{s}", .{message});
        view.queue(.{ .plan = .{ .path = path, .text = text, .message = message } });
    }

    fn askPlan(view: *View, kind: PromptKind, title: []const u8, question: []const u8, initial: []const u8) void {
        view.prompt_kind = kind;
        view.prompt.show(title, question, initial);
    }

    /// grava o que a janela do Time preencheu (um item novo, o item aberto editado ou excluído) e versiona o arquivo
    fn savePlanResult(view: *View, given: plan_form.Result) void {
        const memory = view.arena.allocator();
        // gravar relê o projeto e esvazia a memória dele: o que ainda se usa depois fica numa cópia
        var kept_arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer kept_arena.deinit();
        const kept = kept_arena.allocator();
        const result: plan_form.Result = switch (given) {
            .invite => |member| .{ .invite = copyOf(team_plan.Member, kept, member) catch return },
            .invite_team => |chosen| return view.linkTeam(chosen),
            else => given,
        };
        const form = &view.plan_form;
        const edit = form.edit_index;
        var schedule = view.plan.schedule;
        var team_file = view.plan.team;
        var stories = view.plan.stories;
        var message_buffer: [200]u8 = undefined;
        const verb: []const u8 = if (result == .remove) "excluída" else if (edit != null) "editada" else "nova";
        const Edit = struct {
            /// a lista com `item` no lugar de `index` (ou no fim, sem índice), ou sem o `index` (`item` nulo)
            fn apply(comptime T: type, allocator: std.mem.Allocator, list: []const T, index: ?usize, item: ?T) ![]const T {
                if (index) |at| {
                    if (at >= list.len) return error.NotFound;
                    var copy = try allocator.dupe(T, list);
                    if (item) |value| {
                        copy[at] = value;
                        return copy;
                    }
                    std.mem.copyForwards(T, copy[at..], copy[at + 1 ..]);
                    return copy[0 .. copy.len - 1];
                }
                return std.mem.concat(allocator, T, &.{ list, &.{item orelse return list} });
            }
        };
        const kind = form.kind;
        var removed_member: ?team_plan.Member = null;
        // quem não pode sair: o último capitão, e quem está neste PC (sairia sem poder terminar)
        if (kind == .invite and result == .remove) if (edit) |at| if (at < team_file.membros.len) {
            var name_buffer: [100]u8 = undefined;
            const person = principalOf(&name_buffer, team_file.membros[at]);
            const captains = view.team_roles.rules.capitaes;
            if (captains.len == 1 and roles.has(captains, person)) return view.setMessage("{s} é o único capitão: escolha outro antes (Equipe → Capitães)", .{person});
            if (std.ascii.eqlIgnoreCase(person, view.team_roles.own)) return view.setMessage("outro capitão precisa tirar você", .{});
        };
        // a reunião ligada a um evento do Google: o evento muda ou sai junto
        const old_meeting: ?team_plan.Meeting = if (kind == .meeting) (if (edit) |at| (if (at < schedule.reunioes.len) copyOf(team_plan.Meeting, kept, schedule.reunioes[at]) catch return else null) else null) else null;
        const file: PlanFile, const message: []const u8 = switch (kind) {
            .task => blk: {
                const item: ?team_plan.Task = if (result == .task) result.task else null;
                schedule.tarefas = Edit.apply(team_plan.Task, memory, schedule.tarefas, edit, item) catch return;
                break :blk .{ .{ .schedule = schedule }, std.fmt.bufPrint(&message_buffer, "Cronograma: tarefa {s}", .{verb}) catch "Cronograma" };
            },
            .meeting => blk: {
                const item: ?team_plan.Meeting = if (result == .meeting) result.meeting else null;
                schedule.reunioes = Edit.apply(team_plan.Meeting, memory, schedule.reunioes, edit, item) catch return;
                if (item != null and edit == null and view.google_email.len > 0) view.google_meeting = schedule.reunioes.len - 1;
                break :blk .{ .{ .schedule = schedule }, std.fmt.bufPrint(&message_buffer, "Reuniões: reunião {s}", .{verb}) catch "Reuniões" };
            },
            .deadline => blk: {
                const item: ?team_plan.Deadline = if (result == .deadline) result.deadline else null;
                schedule.prazos = Edit.apply(team_plan.Deadline, memory, schedule.prazos, edit, item) catch return;
                break :blk .{ .{ .schedule = schedule }, std.fmt.bufPrint(&message_buffer, "Cronograma: prazo {s}", .{verb}) catch "Cronograma" };
            },
            .invite => blk: {
                const item: ?team_plan.Member = if (result == .invite) result.invite else null;
                if (edit) |at| if (at < team_file.membros.len) {
                    removed_member = copyOf(team_plan.Member, kept, team_file.membros[at]) catch return;
                };
                team_file.membros = Edit.apply(team_plan.Member, memory, team_file.membros, edit, item) catch return;
                // quem saiu não volta sozinho pelo time do GitHub
                if (item == null) if (removed_member) |member| if (member.github.len > 0) {
                    const teams = memory.dupe(team_plan.GithubTeam, team_file.times) catch return;
                    for (teams) |*linked| linked.fora = std.mem.concat(memory, []const u8, &.{ linked.fora, &.{member.github} }) catch return;
                    team_file.times = teams;
                };
                break :blk .{ .{ .team = team_file }, "Equipe" };
            },
            .story => blk: {
                var item: ?team_plan.Story = if (result == .story) result.story else null;
                if (item) |*story| if (story.id.len == 0) {
                    story.id = plan_tabs.nextStoryId(memory, stories) catch return;
                };
                stories.historias = Edit.apply(team_plan.Story, memory, stories.historias, edit, item) catch return;
                break :blk .{ .{ .stories = stories }, std.fmt.bufPrint(&message_buffer, "Histórias: história {s}", .{verb}) catch "Histórias" };
            },
            .sprint => blk: {
                const item: ?team_plan.Sprint = if (result == .sprint) result.sprint else null;
                // as histórias acompanham a sprint: o nome novo, ou o backlog quando ela sai
                if (edit) |at| if (at < stories.sprints.len) {
                    const old_name = stories.sprints[at].nome;
                    const moved = memory.dupe(team_plan.Story, stories.historias) catch return;
                    for (moved) |*story| if (std.mem.eql(u8, story.sprint, old_name)) {
                        story.sprint = if (item) |sprint| sprint.nome else "";
                    };
                    stories.historias = moved;
                    if (item == null) view.plan.sprint_filter = null;
                };
                stories.sprints = Edit.apply(team_plan.Sprint, memory, stories.sprints, edit, item) catch return;
                break :blk .{ .{ .stories = stories }, std.fmt.bufPrint(&message_buffer, "Histórias: sprint {s}", .{verb}) catch "Histórias" };
            },
        };
        view.writePlan(file, message);
        if (kind == .invite and result == .remove) if (removed_member) |member| {
            view.queue(.{ .remove = member });
        };
        const entry_key = std.mem.sliceTo(&form.entry_key, 0);
        if (kind == .invite and result == .invite and entry_key.len > 0) {
            view.queue(.{ .approve = .{ .member = result.invite, .key_line = entry_key } });
            form.entry_key[0] = 0;
        } else if (kind == .invite and result == .invite and edit == null and result.invite.github.len > 0 and !in_browser) {
            view.inviteAccount(result.invite.github, result.invite.nome);
        } else if (kind == .invite and result == .invite and edit != null and !in_browser) {
            // mudou de área na ficha: os papéis acompanham
            var name_buffer: [100]u8 = undefined;
            const person = principalOf(&name_buffer, result.invite);
            const known = view.team_roles.rules;
            if (roles.has(view.team_roles.names, person)) if (rulesWithAreas(view.arena.allocator(), known, person, result.invite.areas)) |changed| {
                view.saveRules(changed, "Papéis");
            };
        }
        if (view.google_email.len == 0) return;
        var index_text: [20]u8 = undefined;
        // com a agenda do Google, a reunião nova já vai para ela (com o Meet e os convites)
        if (kind == .meeting and result == .meeting and edit == null) {
            view.startJob(.google_create, "", std.fmt.bufPrint(&index_text, "{d}", .{view.google_meeting}) catch "0");
        }
        if (old_meeting) |meeting| if (meeting.evento.len > 0) {
            if (result == .remove) {
                const ids = std.fmt.allocPrint(memory, "{s}\n{s}", .{ meeting.agenda, meeting.evento }) catch return;
                view.startJob(.google_delete, "", ids);
            } else view.startJob(.google_update, "", std.fmt.bufPrint(&index_text, "{d}", .{edit.?}) catch "0");
        };
        // quem entra na equipe recebe a agenda dela
        if (kind == .invite and result == .invite and view.plan.team.agenda_google.len > 0) view.startJob(.google_team, "", "");
    }

    /// grava o cronograma ou a equipe com o que a pessoa escreveu e versiona o arquivo
    fn savePlan(view: *View, kind: PromptKind, text: []const u8) void {
        const memory = view.arena.allocator();
        const fields = plan_tabs.parts(memory, text) catch return;
        const field = struct {
            fn at(all: []const []const u8, index: usize) []const u8 {
                return if (index < all.len) all[index] else "";
            }
        }.at;
        var schedule = view.plan.schedule;
        var team_file = view.plan.team;
        var message: []const u8 = "";
        switch (kind) {
            .new_task => {
                const task: team_plan.Task = .{ .area = field(fields, 0), .pessoa = field(fields, 1), .nome = field(fields, 2), .inicio = field(fields, 3), .fim = field(fields, 4) };
                if (team_plan.dayOf(task.inicio) == null or team_plan.dayOf(task.fim) == null) return view.setMessage("datas em AAAA-MM-DD", .{});
                schedule.tarefas = std.mem.concat(memory, team_plan.Task, &.{ schedule.tarefas, &.{task} }) catch return;
                message = "Cronograma: tarefa nova";
            },
            .new_meeting => {
                const meeting: team_plan.Meeting = .{ .titulo = field(fields, 0), .quando = field(fields, 1), .areas = splitList(memory, field(fields, 2)) };
                if (team_plan.dayOf(meeting.quando) == null) return view.setMessage("data em AAAA-MM-DD HH:MM", .{});
                schedule.reunioes = std.mem.concat(memory, team_plan.Meeting, &.{ schedule.reunioes, &.{meeting} }) catch return;
                message = "Cronograma: reunião nova";
            },
            .new_deadline => {
                const deadline: team_plan.Deadline = .{ .nome = field(fields, 0), .data = field(fields, 1) };
                if (team_plan.dayOf(deadline.data) == null) return view.setMessage("data em AAAA-MM-DD", .{});
                schedule.prazos = std.mem.concat(memory, team_plan.Deadline, &.{ schedule.prazos, &.{deadline} }) catch return;
                message = "Cronograma: prazo novo";
            },
            .invite => {
                const member: team_plan.Member = .{ .nome = field(fields, 0), .github = field(fields, 1), .areas = splitList(memory, field(fields, 3)), .papel = field(fields, 4) };
                team_file.membros = std.mem.concat(memory, team_plan.Member, &.{ team_file.membros, &.{member} }) catch return;
                if (field(fields, 2).len > 0) view.saveContactNamed(member.nome, field(fields, 2)); // o e-mail fica só neste PC
                message = "Equipe";
            },
            .group_email => return view.saveContact(null, text),
            else => return,
        }
        const is_team = kind == .invite or kind == .group_email;
        view.writePlan(if (is_team) .{ .team = team_file } else .{ .schedule = schedule }, message);
    }

    /// botão direito numa tarefa aberta: marca feita hoje
    fn finishTask(view: *View, index: usize) void {
        const memory = view.arena.allocator();
        if (index >= view.plan.schedule.tarefas.len) return;
        const tasks = memory.dupe(team_plan.Task, view.plan.schedule.tarefas) catch return;
        var day_text: [16]u8 = undefined;
        tasks[index].feito = memory.dupe(u8, team_plan.dateOf(&day_text, plan_tabs.today(view.io))) catch return;
        var schedule = view.plan.schedule;
        schedule.tarefas = tasks;
        view.writePlan(.{ .schedule = schedule }, "Cronograma: tarefa feita");
    }

    /// abre no navegador a página do Google Agenda com a reunião preenchida, convidando o grupo (ou cada membro)
    fn openCalendar(view: *View, index: usize) void {
        const memory = view.arena.allocator();
        if (index >= view.plan.schedule.reunioes.len) return;
        const meeting = view.plan.schedule.reunioes[index];
        if (meeting.meet.len > 0) return openBrowser(view, meeting.meet);
        if (view.google_email.len > 0) {
            var index_text: [20]u8 = undefined;
            return view.startJob(.google_create, "", std.fmt.bufPrint(&index_text, "{d}", .{index}) catch "0");
        }
        const url = plan_tabs.calendarUrl(memory, meeting, view.guestsOf(memory, meeting.areas, meeting.geral)) catch return;
        openBrowser(view, url);
    }

    /// os e-mails (deste PC) de quem vai: todos, ou quem é das áreas da reunião; com o grupo, só o grupo
    fn guestsOf(view: *View, memory: std.mem.Allocator, areas: []const []const u8, everyone: bool) []const []const u8 {
        var guests: std.ArrayList([]const u8) = .empty;
        const group = if (view.plan.contacts.grupo_email.len > 0) view.plan.contacts.grupo_email else view.plan.team.grupo_email;
        if (everyone and group.len > 0) {
            guests.append(memory, group) catch {};
            return guests.items;
        }
        for (view.plan.team.membros) |member| {
            var invited = everyone or areas.len == 0;
            for (member.areas) |member_area| for (areas) |area| {
                invited = invited or std.ascii.eqlIgnoreCase(member_area, area);
            };
            if (!invited) continue;
            const email = team_plan.emailOf(view.plan.contacts, view.plan.team, member.nome);
            if (email.len > 0 and !std.ascii.eqlIgnoreCase(email, view.google_email)) guests.append(memory, email) catch {};
        }
        return guests.items;
    }

    /// o nome do projeto aberto (o da marca; sem ela, o da pasta)
    fn projectName(view: *const View) []const u8 {
        return std.fs.path.basename(view.root);
    }

    /// grava neste PC o e-mail da pessoa `member` (ou o do grupo, com nulo); nada vai para o repositório
    fn saveContact(view: *View, member: ?usize, email: []const u8) void {
        const where = view.account orelse return view.setMessage("sem pasta de configuração neste PC", .{});
        const memory = view.arena.allocator();
        var contacts = view.plan.contacts;
        if (member) |index| {
            if (index >= view.plan.team.membros.len) return;
            contacts = team_plan.withEmail(memory, contacts, view.plan.team.membros[index].nome, email) catch return;
        } else contacts.grupo_email = memory.dupe(u8, email) catch return;
        team_plan.writeContacts(memory, view.io, where.dir, view.projectName(), contacts) catch |err| return view.setMessage("não gravou: {s}", .{@errorName(err)});
        view.plan.contacts = contacts;
        view.setMessage("e-mail guardado", .{});
    }

    /// pede os horários livres do dia `day` de quem vai à reunião (a janela de Marcar reunião pediu)
    fn askFreeTimes(view: *View) void {
        const form = &view.plan_form;
        form.suggest_asked = false;
        if (view.google_email.len == 0) return form.setSuggestNote(if (view.google.client_id.len == 0) "sem o aplicativo do Google configurado" else "entre no Google na aba Equipe para ver os horários livres");
        const day = form.start.value() orelse return form.setSuggestNote("escolha o dia");
        _ = view.google_arena.reset(.free_all);
        const memory = view.google_arena.allocator();
        var areas: std.ArrayList([]const u8) = .empty;
        for (form.area_names[0..@min(form.area_names.len, form.chosen_areas.len)], 0..) |area, index| if (form.chosen_areas[index]) areas.append(memory, area) catch {};
        view.google_guests = view.guestsOf(memory, areas.items, form.general or areas.items.len == 0);
        view.google_free_day = day;
        form.suggest_state = .loading;
        view.startJob(.google_free, "", "");
    }

    /// o trabalho do Google na thread: entrar, criar a reunião ou ver os horários livres
    /// a reunião como evento do Google: hora local, uma hora de duração, convidados das áreas dela
    fn meetingEvent(view: *View, memory: std.mem.Allocator, meeting: team_plan.Meeting, start_text: []u8, end_text: []u8) !google_calendar.Event {
        const day = team_plan.dayOf(meeting.quando) orelse return error.NotFound;
        const start_minutes: i64 = if (meeting.quando.len >= 16) (std.fmt.parseInt(i64, meeting.quando[11..13], 10) catch 14) * 60 + (std.fmt.parseInt(i64, meeting.quando[14..16], 10) catch 0) else 14 * 60;
        var areas_text: std.Io.Writer.Allocating = .init(memory);
        for (meeting.areas, 0..) |area, area_index| try areas_text.writer.print("{s}{s}", .{ if (area_index > 0) ", " else "", area });
        return .{
            .title = meeting.titulo,
            .description = try std.fmt.allocPrint(memory, "Projeto {s}{s}{s}", .{ view.projectName(), if (meeting.areas.len > 0) " · " else "", areas_text.written() }),
            .start = localTime(start_text, day, start_minutes),
            .end = localTime(end_text, day, start_minutes + meeting_minutes),
            .time_zone = view.google_zone,
            .guests = view.guestsOf(memory, meeting.areas, meeting.geral),
            .request_id = try std.fmt.allocPrint(memory, "aircraftsim-{d}-{d}", .{ day, start_minutes }),
        };
    }

    fn googleJob(view: *View, memory: std.mem.Allocator) !void {
        const where = view.account orelse return error.NotFound;
        var client = view.httpClient(memory);
        defer client.deinit();
        if (view.job_kind == .google_login) {
            var pkce = google_calendar.Pkce.init(view.io);
            var loopback = try google_calendar.Loopback.open(view.io);
            defer loopback.close();
            view.google_loopback = &loopback;
            defer view.google_loopback = null;
            var redirect_buffer: [64]u8 = undefined;
            const redirect = loopback.redirect(&redirect_buffer);
            const url = try google_calendar.authUrl(memory, view.google.client_id, redirect, &pkce.challenge, &pkce.state);
            view.google_url_len = @min(url.len, view.google_url.len);
            @memcpy(view.google_url[0..view.google_url_len], url[0..view.google_url_len]);
            view.google_url_ready.store(true, .release); // a tela abre o navegador (o raylib só na thread dela)
            const code = try loopback.waitCode(memory, &pkce.state);
            const tokens = try google_calendar.exchange(memory, &client, view.google, code, &pkce.verifier, redirect);
            if (tokens.refresh.len > 0) try team_account.saveSecret(memory, view.io, where, .google, tokens.refresh);
            const calendar = try google_calendar.primary(memory, &client, tokens.access);
            const file = try std.fs.path.join(memory, &.{ where.dir, "google_conta.txt" });
            try std.Io.Dir.cwd().createDirPath(view.io, where.dir);
            try std.Io.Dir.cwd().writeFile(view.io, .{ .sub_path = file, .data = try std.fmt.allocPrint(memory, "{s}\n{s}\n", .{ calendar.email, calendar.time_zone }) });
            view.setJobName(calendar.email);
            view.job_extra_len = @min(calendar.time_zone.len, view.job_extra.len);
            @memcpy(view.job_extra[0..view.job_extra_len], calendar.time_zone[0..view.job_extra_len]);
            return;
        }
        const refresh_token = team_account.loadSecret(memory, view.io, where, .google) orelse return error.NoToken;
        const access = try google_calendar.refresh(memory, &client, view.google, refresh_token);
        switch (view.job_kind) {
            .google_create, .google_update => {
                const index = std.fmt.parseInt(usize, view.job_extra[0..view.job_extra_len], 10) catch return error.NotFound;
                if (index >= view.plan.schedule.reunioes.len) return error.NotFound;
                const meeting = view.plan.schedule.reunioes[index];
                var start_text: [32]u8 = undefined;
                var end_text: [32]u8 = undefined;
                const event = try view.meetingEvent(memory, meeting, &start_text, &end_text);
                view.google_meeting = index;
                if (view.job_kind == .google_update) return google_calendar.updateEvent(memory, &client, access, meeting.agenda, meeting.evento, event);
                const calendar = view.plan.team.agenda_google;
                const created = try google_calendar.createEvent(memory, &client, access, calendar, event);
                copyInto(&view.google_meet, &view.google_meet_len, created.meet);
                copyInto(&view.google_event, &view.google_event_len, created.id);
                copyInto(&view.google_event_calendar, &view.google_event_calendar_len, calendar);
                return;
            },
            .google_delete => {
                var lines = std.mem.splitScalar(u8, view.job_extra[0..view.job_extra_len], '\n');
                const calendar = lines.next() orelse "";
                const event_id = lines.next() orelse return error.NotFound;
                return google_calendar.deleteEvent(memory, &client, access, calendar, event_id);
            },
            .google_team => {
                // a agenda da equipe: cria uma vez (o id vai para a equipe, cifrada) e compartilha com quem tem e-mail
                var calendar = view.plan.team.agenda_google;
                view.google_team_calendar_len = 0;
                if (calendar.len == 0) {
                    const title = try std.fmt.allocPrint(memory, "{s} · equipe", .{view.projectName()});
                    calendar = try google_calendar.createCalendar(memory, &client, access, title, view.google_zone);
                    copyInto(&view.google_team_calendar, &view.google_team_calendar_len, calendar);
                }
                view.google_shared = 0;
                const group = if (view.plan.contacts.grupo_email.len > 0) view.plan.contacts.grupo_email else view.plan.team.grupo_email;
                if (group.len > 0) {
                    try google_calendar.share(memory, &client, access, calendar, group, .group);
                    view.google_shared += 1;
                }
                for (view.plan.team.membros) |member| {
                    const email = team_plan.emailOf(view.plan.contacts, view.plan.team, member.nome);
                    if (email.len == 0 or std.ascii.eqlIgnoreCase(email, view.google_email)) continue;
                    try google_calendar.share(memory, &client, access, calendar, email, .user);
                    view.google_shared += 1;
                }
                return;
            },
            else => {},
        }
        // os horários livres: um dia antes e um depois em UTC cobrem qualquer fuso; as horas voltam na hora local
        var ids: std.ArrayList([]const u8) = .empty;
        try ids.append(memory, "primary");
        try ids.appendSlice(memory, view.google_guests);
        var from_text: [32]u8 = undefined;
        var to_text: [32]u8 = undefined;
        const day = view.google_free_day;
        const answer = try google_calendar.busy(memory, &client, access, ids.items, utcTime(&from_text, day - 1), utcTime(&to_text, day + 2), view.google_zone);
        const midnight = day * 1440;
        const starts = try google_calendar.freeStarts(memory, answer.taken, midnight + suggest_from_hour * 60, midnight + suggest_to_hour * 60, meeting_minutes, 30);
        view.google_free_count = @min(starts.len, view.google_free.len);
        for (starts[0..view.google_free_count], 0..) |free_start, index| view.google_free[index] = free_start - midnight;
        view.google_hidden = answer.hidden.len;
    }

    /// recolhe o fim do trabalho do Google (na tela)
    fn finishGoogle(view: *View, kind: JobKind) void {
        if (view.job_error) |err| {
            if (kind == .google_free) {
                view.plan_form.suggest_state = .none;
                view.free_state = .nada;
            }
            const reason: []const u8 = switch (err) {
                error.Canceled => "cancelado",
                error.Refused => "o Google recusou",
                error.NoToken => "entre no Google de novo (aba Equipe)",
                error.NeedsLogin => "saia e entre no Google de novo (a agenda da equipe pede permissão nova)",
                else => @errorName(err),
            };
            view.setMessage("{s}: {s}", .{ jobLabel(kind), reason });
            if (kind == .google_free) view.plan_form.setSuggestNote(reason);
            return;
        }
        switch (kind) {
            .google_login => {
                const memory = view.account_arena.allocator();
                view.google_email = memory.dupe(u8, view.job_name[0..view.job_name_len]) catch "";
                if (view.job_extra_len > 0) view.google_zone = memory.dupe(u8, view.job_extra[0..view.job_extra_len]) catch view.google_zone;
                view.plan.google_email = view.google_email;
                view.setMessage("agenda do Google: {s}", .{view.google_email});
            },
            .google_create => {
                const memory = view.arena.allocator();
                const index = view.google_meeting;
                if (index >= view.plan.schedule.reunioes.len) return;
                const meetings = memory.dupe(team_plan.Meeting, view.plan.schedule.reunioes) catch return;
                meetings[index].meet = memory.dupe(u8, view.google_meet[0..view.google_meet_len]) catch "";
                meetings[index].evento = memory.dupe(u8, view.google_event[0..view.google_event_len]) catch "";
                meetings[index].agenda = memory.dupe(u8, view.google_event_calendar[0..view.google_event_calendar_len]) catch "";
                var schedule = view.plan.schedule;
                schedule.reunioes = meetings;
                view.writePlan(.{ .schedule = schedule }, "Cronograma: Meet da reunião");
                view.setMessage("reunião criada na {s}; os convites foram enviados", .{if (view.google_event_calendar_len > 0) "agenda da equipe" else "sua agenda"});
            },
            .google_update => view.setMessage("reunião mudada no Google; os convidados foram avisados", .{}),
            .google_delete => view.setMessage("reunião apagada do Google; os convidados foram avisados", .{}),
            .google_team => {
                if (view.google_team_calendar_len > 0) {
                    const memory = view.arena.allocator();
                    var team_file = view.plan.team;
                    team_file.agenda_google = memory.dupe(u8, view.google_team_calendar[0..view.google_team_calendar_len]) catch return;
                    view.writePlan(.{ .team = team_file }, "Equipe: agenda do Google criada");
                }
                view.setMessage("agenda da equipe compartilhada com {d} e-mail(s)", .{view.google_shared});
            },
            .google_free => {
                const form = &view.plan_form;
                form.suggestion_count = @min(view.google_free_count, form.suggestions.len);
                @memcpy(form.suggestions[0..form.suggestion_count], view.google_free[0..form.suggestion_count]);
                form.hidden_count = view.google_hidden;
                form.suggest_state = .ready;
                form.suggest_day = view.google_free_day;
                view.free_state = .pronto;
            },
            else => {},
        }
    }

    /// "Levar o nº X como variante": uma variante nova `aeroopt-<problema>-<nº>` com o melhor avião da rodada em
    /// `aeroopt/escolhido.csv` (cabeçalho e linha), versionada
    fn takeRun(view: *View, index: usize) void {
        const memory = view.arena.allocator();
        if (index >= view.plan.runs.len) return;
        const run = view.plan.runs[index];
        const best = run.best orelse return;
        var slug_buffer: [100]u8 = undefined;
        const name = std.fmt.allocPrint(memory, "aeroopt-{s}-{d}", .{ slugOf(&slug_buffer, run.problem), @as(i64, @intFromFloat(run.numbers[best])) }) catch return;
        const data = std.fmt.allocPrint(memory, "{s}\n{s}\n", .{ run.header, run.best_line }) catch return;
        const message = std.fmt.allocPrint(memory, "Otimização: avião nº {d} de {s}", .{ @as(i64, @intFromFloat(run.numbers[best])), run.problem }) catch return;
        view.setMessage("criando {s}…", .{name});
        view.queue(.{ .take_run = .{ .name = name, .data = data, .message = message } });
    }

    fn saveRun(view: *View, name: []const u8, data: []const u8, message: []const u8) void {
        const memory = view.arena.allocator();
        view.repo().create(name) catch |err| return view.setMessage("não criou a variante: {s}", .{@errorName(err)});
        const path = team_plan.runs_folder ++ "/escolhido.csv";
        project_folder.writeFiles(memory, view.io, view.root, &.{.{ .path = path, .data = data }}) catch |err| return view.setMessage("não gravou: {s}", .{@errorName(err)});
        view.repo().deliver(message, &.{path}) catch |err| return view.setMessage("não versionou: {s}", .{@errorName(err)});
        view.setMessage("variante {s}", .{name});
    }

    fn answerFile(view: *View, path: []const u8) void {
        const kind = view.file_kind;
        view.file_kind = .none;
        switch (kind) {
            .none => {},
            .open_folder => {
                const root = std.fs.path.dirname(path) orelse return;
                view.remember(root);
                view.openProject(root);
            },
            .import_new => {
                view.setMessage("importando…", .{});
                view.queue(.{ .import_new = path });
            },
            .import_variant => {
                view.setMessage("importando…", .{});
                view.queue(.{ .import_variant = path });
            },
            .export_aero => view.exportAero(path),
            .export_masses => view.exportMasses(path),
            .google_client => view.installGoogleClient(path),
        }
    }

    /// guarda uma pasta de fora da pasta dos projetos na lista
    fn remember(view: *View, root: []const u8) void {
        if (std.mem.startsWith(u8, root, view.base)) return;
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer arena.deinit();
        const memory = arena.allocator();
        std.Io.Dir.cwd().createDirPath(view.io, view.base) catch {};
        const list_path = std.fs.path.join(memory, &.{ view.base, "lista.txt" }) catch return;
        const old = std.Io.Dir.cwd().readFileAlloc(view.io, list_path, memory, .limited(1 << 16)) catch "";
        var lines = std.mem.tokenizeAny(u8, old, "\r\n");
        while (lines.next()) |line| if (std.mem.eql(u8, line, root)) return;
        const text = std.fmt.allocPrint(memory, "{s}{s}\n", .{ old, root }) catch return;
        std.Io.Dir.cwd().writeFile(view.io, .{ .sub_path = list_path, .data = text }) catch {};
    }

    /// "Novo projeto": a pasta na pasta dos projetos, com a marca, a lista de assinantes vazia e o primeiro commit;
    /// fica só neste PC até alguém mandar "Enviar" (GitHub ou servidor da rede)
    fn createProject(view: *View, name: []const u8) void {
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer arena.deinit();
        const memory = arena.allocator();
        // o mesmo "Novo projeto" do aerosim: a pasta, a marca, o avião de começo com o nome do projeto e o commit
        const bytes = project_folder.startingAero(memory, view.io, name) catch |err| return view.setMessage("não criou o avião: {s}", .{@errorName(err)});
        if (in_browser) return view.createInBrowser(name, bytes);
        std.Io.Dir.cwd().createDirPath(view.io, view.base) catch {};
        const root = versioning.createProject(memory, view.io, view.git_program, view.base, name, userName(view), bytes) catch |err| switch (err) {
            error.EmptyName => return view.setMessage("nome sem letras", .{}),
            error.PathAlreadyExists => return view.setMessage("já existe um projeto chamado {s}", .{name}),
            else => return view.setMessage("não criou o projeto: {s}", .{@errorName(err)}),
        };
        view.opened_root = view.arena.allocator().dupe(u8, root) catch "";
    }

    /// no navegador: a pasta do projeto na memória da página (a marca, o avião, a lista de assinantes vazia) e a página
    /// cria o repositório privado no GitHub com tudo no primeiro commit
    fn createInBrowser(view: *View, name: []const u8, aero_bytes: []const u8) void {
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer arena.deinit();
        const memory = arena.allocator();
        var slug_buffer: [100]u8 = undefined;
        const slug = versioning.slugOf(&slug_buffer, name);
        if (slug.len == 0) return view.setMessage("nome sem letras", .{});
        for (view.github_repos) |repo_item| if (std.ascii.eqlIgnoreCase(repo_item.name, slug)) return view.setMessage("já existe um projeto chamado {s}", .{slug});
        const root = std.fs.path.join(memory, &.{ web_github.projects_root, slug }) catch return;
        std.Io.Dir.cwd().deleteTree(view.io, root) catch {};
        std.Io.Dir.cwd().createDirPath(view.io, root) catch {};
        const marker: project_folder.Marker = .{ .id = project_folder.newId(memory, view.io) catch "", .nome = name, .dono = view.login };
        _ = project_folder.fromAero(memory, view.io, aero_bytes, root, marker) catch |err| return view.setMessage("não abriu o .aero: {s}", .{@errorName(err)});
        project_folder.writeFiles(memory, view.io, root, &.{.{ .path = project_folder.signers_path, .data = "" }}) catch {};
        view.setMessage("criando {s} no GitHub…", .{slug});
        web_github.request(.{ .op = "criar", .raiz = root, .nome = slug });
    }

    /// o .aero que o seletor do navegador gravou na memória da página vira um projeto novo
    fn takeChosenAero(view: *View) void {
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer arena.deinit();
        const memory = arena.allocator();
        const chosen = web_github.folder ++ "/importado.aero";
        const bytes = std.Io.Dir.cwd().readFileAlloc(view.io, chosen, memory, .limited(project_folder.max_file_size)) catch return;
        const name = std.mem.trim(u8, web_github.readFile(memory, view.io, "importado.txt"), " \r\n");
        std.Io.Dir.cwd().deleteFile(view.io, chosen) catch {};
        view.createInBrowser(if (name.len > 0) std.fs.path.stem(name) else "importado", bytes);
    }

    /// "Importar .aero": um projeto novo na pasta dos projetos, com o .aero dentro e o primeiro commit
    fn importNew(view: *View, path: []const u8) void {
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer arena.deinit();
        const root = versioning.importAero(arena.allocator(), view.io, view.git_program, view.base, path, userName(view)) catch |err| switch (err) {
            error.PathAlreadyExists => return view.setMessage("já existe um projeto chamado {s}", .{std.fs.path.stem(path)}),
            else => return view.setMessage("não virou projeto: {s}", .{@errorName(err)}),
        };
        view.opened_root = view.arena.allocator().dupe(u8, root) catch "";
    }

    /// "Importar .aero" nas Variantes: o .aero vira uma variante nova (`entrega/<nome>-<data>` não; a variante
    /// `variante/<nome>`), com um commit
    fn importVariant(view: *View, path: []const u8) void {
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer arena.deinit();
        const memory = arena.allocator();
        const bytes = std.Io.Dir.cwd().readFileAlloc(view.io, path, memory, .limited(project_folder.max_file_size)) catch |err|
            return view.setMessage("não leu o .aero: {s}", .{@errorName(err)});
        var git: versioning.GitProcess = .{ .io = view.io, .memory = memory, .root = view.root, .program = view.git_program };
        var web: web_github.WebRepo = .{ .io = view.io, .memory = memory, .root = view.root };
        const repository = if (in_browser) web.interface() else git.versioning();
        const name = std.fs.path.stem(path);
        repository.create(name) catch |err| return view.setMessage("não criou a variante: {s} {s}", .{ @errorName(err), git.failure });
        const marker = project_folder.openMarker(memory, view.io, view.root) catch |err| return view.setMessage("não leu a marca do projeto: {s}", .{@errorName(err)});
        _ = project_folder.fromAero(memory, view.io, bytes, view.root, marker) catch |err| return view.setMessage("não abriu o .aero: {s}", .{@errorName(err)});
        var message: [200]u8 = undefined;
        repository.deliver(std.fmt.bufPrint(&message, "Importado de {s}", .{std.fs.path.basename(path)}) catch "Importado", &.{}) catch |err|
            return view.setMessage("não entregou: {s} {s}", .{ @errorName(err), git.failure });
        view.setMessage("variante {s} criada do .aero", .{name});
    }

    fn exportAero(view: *View, path: []const u8) void {
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer arena.deinit();
        const memory = arena.allocator();
        const now = aero_file.isoNow(memory, view.io) catch "";
        const bytes = project_folder.toAero(memory, view.io, view.root, now) catch |err| return view.setMessage("não montou o .aero: {s}", .{@errorName(err)});
        std.Io.Dir.cwd().writeFile(view.io, .{ .sub_path = path, .data = bytes }) catch |err| return view.setMessage("não gravou: {s}", .{@errorName(err)});
        ui_kit.system.offerDownload(path); // no navegador, a página pergunta onde gravar no computador
        view.setMessage(".aero gravado em {s}", .{path});
    }

    // ------------------------------------------------------------------ desenho

    /// desenha a aba; devolve verdadeiro para voltar ao menu da tela inicial
    pub fn draw(view: *View, ui: *widgets.Ui, width: f32, height: f32) bool {
        if (!view.started) {
            view.started = true;
            view.reloadList();
        }
        _ = view.frame_arena.reset(.retain_capacity);
        if (view.flip_mode) ui.setMode(if (theme.mode == .dark) .light else .dark, true);
        view.flip_mode = false;
        view.poll();
        if (view.open) return view.drawPanel(ui, width, height);
        return view.drawList(ui, width, height);
    }

    /// os comandos do print (`acao=`): `abrir` abre o primeiro projeto; `visao`, `areas`, `massas`, `variantes`,
    /// `evolucao` trocam a aba; `bolinha` escolhe a última bolinha; `menu` abre o menu dela;
    /// `novo:<nome>` cria um projeto novo; `navegador` abre a página do token no navegador; `github_vazio` finge uma
    /// conta sem repositórios; `enviar` abre a janela Enviar para o GitHub; `sumido` pergunta do projeto que sumiu;
    /// `task`, `meeting`, `deadline`, `invite` abrem a janela de preencher do Cronograma e da Equipe; `abrir:<pasta>`
    /// abre um projeto da lista, `peca:N` escolhe a peça N da Visão, `time:<aba>` abre a aba do Time e
    /// `editar_historia:N`, `editar_sprint:N`, `editar_reuniao:N` abrem o item para editar
    pub fn command(view: *View, name: []const u8) void {
        if (!view.started) {
            view.started = true;
            view.reloadList();
        }
        if (std.mem.eql(u8, name, "abrir")) {
            if (view.entries.len > 0) view.openProject(view.entries[0].root);
            return;
        }
        if (std.mem.startsWith(u8, name, "abrir:")) { // o projeto da lista com esse nome de pasta
            for (view.entries) |entry| if (std.mem.eql(u8, std.fs.path.basename(entry.root), name["abrir:".len..])) return view.openProject(entry.root);
            return;
        }
        if (std.mem.startsWith(u8, name, "peca:")) { // escolhe a peça N da lista da Visão
            const index = std.fmt.parseInt(usize, name["peca:".len..], 10) catch return;
            if (index < view.plane_components.len) view.plane_view.selected = view.plane_components[index].index;
            return;
        }
        if (std.mem.startsWith(u8, name, "novo:")) return if (in_browser) view.createProject(name["novo:".len..]) else view.queue(.{ .new_project = name["novo:".len..] });
        if (std.mem.eql(u8, name, "navegador")) return openBrowser(view, token_page);
        if (std.mem.startsWith(u8, name, "editar_historia:")) return view.answerPlan(.{ .open_story = std.fmt.parseInt(usize, name["editar_historia:".len..], 10) catch 0 }, false);
        if (std.mem.startsWith(u8, name, "editar_sprint:")) return view.answerPlan(.{ .open_sprint = std.fmt.parseInt(usize, name["editar_sprint:".len..], 10) catch 0 }, false);
        if (std.mem.startsWith(u8, name, "editar_reuniao:")) return view.answerPlan(.{ .open_meeting = std.fmt.parseInt(usize, name["editar_reuniao:".len..], 10) catch 0 }, false);
        if (std.mem.startsWith(u8, name, "time:")) { // abre a aba do Time
            if (std.meta.stringToEnum(Tab, name["time:".len..])) |tab| view.tab = @intFromEnum(tab);
            return;
        }
        if (std.mem.eql(u8, name, "github_vazio")) { // a conta vê o GitHub sem nenhum repositório (os do PC sumiram de lá)
            view.login = "vitordallolivo";
            view.github_orgs = &.{ "equipe-albatroz", "udesc-aerodesign" };
            view.github_all = &.{};
            view.github_listed = true;
            view.markGone();
            return;
        }
        if (std.meta.stringToEnum(plan_form.Kind, name)) |kind| return view.plan_form.show(kind, plan_tabs.today(view.io));
        if (std.mem.eql(u8, name, "organizacao")) { // o convite com uma organização de mentira
            view.plan_form.show(.invite, plan_tabs.today(view.io));
            view.people = &.{ "ana", "bruno", "carla-lima", "diego", "elisa-m" };
            view.people_teams = &.{ .{ .name = "Aerodinâmica", .slug = "aerodinamica", .members = &.{ "ana", "diego" } }, .{ .name = "Cargas", .slug = "cargas", .members = &.{"elisa-m"} } };
            return;
        }
        if (std.mem.startsWith(u8, name, "convidar:")) { // o "OK" do convite só com o usuário do GitHub
            view.plan_form.show(.invite, plan_tabs.today(view.io));
            view.plan_form.open = false;
            const login = view.arena.allocator().dupe(u8, name["convidar:".len..]) catch return;
            return view.savePlanResult(.{ .invite = .{ .nome = login, .github = login } });
        }
        if (std.mem.startsWith(u8, name, "time_github:")) { // liga o time N da organização de mentira, com a área dele
            const index = std.fmt.parseInt(usize, name["time_github:".len..], 10) catch 0;
            if (index < view.people_teams.len) view.linkTeam(.{ .time = view.people_teams[index].slug, .areas = &.{view.people_teams[index].name} });
            view.plan_form.open = false;
            return;
        }
        if (std.mem.eql(u8, name, "google")) { // finge a conta do Google deste PC e horários livres que voltaram
            view.google_email = "vitor.exemplo@gmail.com";
            view.plan.google_email = view.google_email;
            const form = &view.plan_form;
            const free = [_]i64{ 8 * 60, 8 * 60 + 30, 10 * 60 + 30, 11 * 60, 14 * 60, 16 * 60 + 30, 19 * 60, 19 * 60 + 30, 20 * 60 };
            @memcpy(form.suggestions[0..free.len], &free);
            form.suggestion_count = free.len;
            form.hidden_count = 1;
            form.suggest_day = form.start.value() orelse 0;
            form.suggest_state = .ready;
            return;
        }
        if (std.mem.startsWith(u8, name, "area:")) { // escolhe a área N do cartão Papéis
            view.team_roles.selected_area = std.fmt.parseInt(usize, name["area:".len..], 10) catch null;
            return;
        }
        // os trabalhos dos pedidos, pelo nome: criar, juntar (a variante), pedir (a aberta), aprovar (o pedido N)
        if (std.mem.startsWith(u8, name, "comparar:")) {
            view.comparison.tab = @min(std.fmt.parseInt(usize, name["comparar:".len..], 10) catch 0, 3);
            view.comparison_evolution.tab = view.comparison.tab;
            return;
        }
        if (std.mem.startsWith(u8, name, "membro:")) return view.openMember(std.fmt.parseInt(usize, name["membro:".len..], 10) catch 0);
        if (std.mem.startsWith(u8, name, "criar:")) return view.startJob(.create, name["criar:".len..], "");
        if (std.mem.startsWith(u8, name, "juntar:")) return view.startJob(.merge_into_principal, name["juntar:".len..], "");
        if (std.mem.startsWith(u8, name, "pedir:")) return view.startJob(.ask_merge, if (view.overview) |overview| overview.status.branch else "", name["pedir:".len..]);
        if (std.mem.startsWith(u8, name, "aprovar:")) return view.answerRoles(.{ .approve = std.fmt.parseInt(usize, name["aprovar:".len..], 10) catch 0 }, false);
        if (std.mem.startsWith(u8, name, "atualizar_pedido:")) return view.answerRoles(.{ .refresh = std.fmt.parseInt(usize, name["atualizar_pedido:".len..], 10) catch 0 }, false);
        if (std.mem.startsWith(u8, name, "entra:")) { // aprova `nome|chave` (sem GitHub)
            const cut = std.mem.indexOfScalar(u8, name, '|') orelse return;
            return view.queue(.{ .approve = .{ .member = .{ .nome = name["entra:".len..cut] }, .key_line = name[cut + 1 ..] } });
        }
        if (std.mem.startsWith(u8, name, "navegador:")) { // a chave `conta|chave` de um navegador, como se o GitHub a listasse
            const cut = std.mem.indexOfScalar(u8, name, '|') orelse return;
            _ = view.admitKey(.{ .login = name["navegador:".len..cut], .key_line = name[cut + 1 ..], .browser = true });
            return;
        }
        if (std.mem.startsWith(u8, name, "link:")) return view.showInviteLink(name["link:".len..], "ana"); // a janela do convite
        if (std.mem.startsWith(u8, name, "sai:")) {
            return view.queue(.{ .remove = .{ .nome = name["sai:".len..] } });
        }
        if (std.mem.eql(u8, name, "atualizar")) return view.startJob(.update, "", "");
        if (std.mem.startsWith(u8, name, "pessoas:")) { // a janela das pessoas da área N
            view.team_roles.openPeople(.{ .area = std.fmt.parseInt(usize, name["pessoas:".len..], 10) catch 0 });
            return;
        }
        if (std.mem.eql(u8, name, "nova_area")) return view.answerRoles(.{ .new_area = view.team_roles.selected_area }, false);
        if (std.mem.startsWith(u8, name, "responder:")) {
            view.prompt.open = false;
            return view.answerPrompt(name["responder:".len..]);
        }
        if (std.mem.eql(u8, name, "nova_variante")) return view.variant_form.show(&view.team_roles, "");
        if (std.mem.eql(u8, name, "enviar")) {
            _ = widgets.format(&view.publish_name, "albatroz-2027", .{});
            view.publish_open = true;
            return;
        }
        if (std.mem.eql(u8, name, "sumido")) {
            for (view.entries) |entry| if (entry.gone) return view.askGone(entry);
            return;
        }
        if (std.mem.eql(u8, name, "hospedar")) {
            view.startJob(.host_start, "", "");
            return;
        }
        if (std.meta.stringToEnum(Tab, name)) |tab| {
            view.tab = @intFromEnum(tab);
            return;
        }
        if (std.mem.eql(u8, name, "bolinha") or std.mem.eql(u8, name, "menu")) {
            const graph = view.graphOf() orelse return;
            if (graph.nodes.len == 0) return;
            var chosen = graph.nodes.len - 1;
            for (graph.nodes, 0..) |node, index| if (node.row == graph.lanes.len - 1) {
                chosen = index;
            };
            view.selectNode(chosen);
            if (std.mem.eql(u8, name, "menu")) {
                view.menu_node = chosen;
                view.menu_at = .{ .x = 900, .y = 520 };
            }
        }
    }
};

// ------------------------------------------------------------------ ajudas

/// o cabeçalho sem o botão de tema claro ou escuro: no canto dele fica a lista das variantes
fn plainHeader(ui: *widgets.Ui, width: f32, title: [:0]const u8, buttons: []const [:0]const u8, name: [:0]const u8, note: [:0]const u8) ?usize {
    const shown = widgets.show_mode_button;
    widgets.show_mode_button = false;
    defer widgets.show_mode_button = shown;
    return widgets.header(ui, width, title, buttons, name, note);
}

/// a pasta dos projetos: `AIRCRAFTSIM_PROJETOS`, senão `<Documentos>/AircraftSimulation/projetos`
fn projectsFolder(gpa: std.mem.Allocator, io: std.Io, environ: ?*const std.process.Environ.Map) ![]const u8 {
    const map = environ orelse return "projetos";
    return project_folder.defaultBase(gpa, io, map.get("USERPROFILE") orelse map.get("HOME"), map.get(folder_env));
}

fn exists(io: std.Io, path: []const u8) bool {
    if (path.len == 0) return false;
    std.Io.Dir.cwd().access(io, path, .{}) catch return false;
    return true;
}

fn jsonText(object: std.json.ObjectMap, name: []const u8) []const u8 {
    const value = object.get(name) orelse return "";
    return if (value == .string) value.string else "";
}

/// "Aerodinâmica, Estabilidade" → as duas, sem os espaços
fn splitList(memory: std.mem.Allocator, text: []const u8) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var pieces = std.mem.tokenizeScalar(u8, text, ',');
    while (pieces.next()) |piece| {
        const trimmed = std.mem.trim(u8, piece, " \t");
        if (trimmed.len > 0) out.append(memory, trimmed) catch break;
    }
    return out.items;
}

fn homeOr(view: *const View) []const u8 {
    if (view.environ) |map| if (map.get("USERPROFILE") orelse map.get("HOME")) |home| return home;
    return ".";
}

fn userName(view: *const View) []const u8 {
    if (view.environ) |map| if (map.get("USER") orelse map.get("USERNAME")) |name| return name;
    return "dono";
}

fn newId(view: *const View) []const u8 {
    return project_folder.newId(std.heap.page_allocator, view.io) catch "projeto";
}

fn jobLabel(kind: JobKind) []const u8 {
    return switch (kind) {
        .lan_search => "Procurar na rede local",
        .lan_clone => "Baixar da rede local",
        .host_start => "Hospedar na rede",
        .login_device, .login_token => "Entrar no GitHub",
        .google_login => "Entrar no Google",
        .google_create => "Criar na agenda do Google",
        .google_team => "Agenda da equipe",
        .send_principal => "Enviar a principal",
        .ask_merge => "Pedir para juntar",
        .approve_request => "Aprovar",
        .answer_request => "Responder o pedido",
        .drop_request => "Tirar o pedido",
        .refresh_request, .update_variant => "Atualizar com a principal",
        .close_merge => "Juntar na principal",
        .undo_server => "Desfazer no servidor",
        .github_invite => "Convite no GitHub",
        .github_team => "Time do GitHub",
        .accept_invitation => "Entrar no projeto",
        .github_remove => "Tirar o acesso no GitHub",
        .google_update => "Mudar na agenda do Google",
        .google_delete => "Apagar da agenda do Google",
        .google_free => "Horários livres",
        .list_github => "Procurar no GitHub",
        .publish_github => "Enviar para o GitHub",
        .update => "Atualizar",
        .send => "Enviar",
        .clone => "Abrir do endereço",
        .switch_to => "Trocar de variante",
        .create => "Nova variante",
        .merge_into_principal => "Juntar na principal",
        .make_principal => "Tornar principal",
        .remove => "Remover",
        .archive => "Arquivar",
        .rename => "Renomear",
    };
}

/// o nome do projeto como nome de repositório ("Albatroz 2027" → "albatroz-2027")
fn slugOf(buffer: []u8, name: []const u8) []const u8 {
    return versioning.slugOf(buffer, name);
}

/// o nome do repositório que a linha de comando dá na pasta do servidor (`publicar`: o que não é letra, número,
/// ponto, `_` ou `-` vira um `-`, sem `-` nas pontas)
fn bareName(buffer: []u8, name: []const u8) []const u8 {
    var length: usize = 0;
    var index: usize = 0;
    while (index < name.len) {
        const char = name[index];
        if (std.ascii.isAlphanumeric(char) or char == '.' or char == '_' or char == '-') {
            buffer[length] = char;
            length += 1;
            index += 1;
            continue;
        }
        if (length == 0 or buffer[length - 1] != '-') {
            buffer[length] = '-';
            length += 1;
        }
        index += 1;
        while (index < name.len and !(std.ascii.isAlphanumeric(name[index]) or name[index] == '.' or name[index] == '_' or name[index] == '-')) index += 1;
    }
    var start: usize = 0;
    while (start < length and buffer[start] == '-') start += 1;
    while (length > start and buffer[length - 1] == '-') length -= 1;
    return if (length > start) buffer[start..length] else "projeto";
}

fn plural(count: usize) []const u8 {
    return if (count == 1) "" else "s";
}

fn shortBranch(branch: []const u8) []const u8 {
    if (std.mem.startsWith(u8, branch, versioning.variant_prefix)) return branch[versioning.variant_prefix.len..];
    if (std.mem.startsWith(u8, branch, versioning.archive_prefix)) return branch[versioning.archive_prefix.len..];
    return branch;
}

/// "2026-12-18T16:40:00-03:00" → "18/12 16:40"
fn shortDate(memory: std.mem.Allocator, stamp: []const u8) []const u8 {
    if (stamp.len < 16) return stamp;
    return std.fmt.allocPrint(memory, "{s}/{s} {s}", .{ stamp[8..10], stamp[5..7], stamp[11..16] }) catch stamp;
}

var date_buffer: [4][16]u8 = undefined;
var date_slot: usize = 0;

/// o mesmo, num buffer que gira (para usar direto no desenho)
fn shortDateStatic(stamp: []const u8) []const u8 {
    if (stamp.len < 16) return stamp;
    date_slot = (date_slot + 1) % date_buffer.len;
    return std.fmt.bufPrint(&date_buffer[date_slot], "{s}/{s} {s}", .{ stamp[8..10], stamp[5..7], stamp[11..16] }) catch stamp;
}

/// "2026-12-18T..." → "18/12"
fn shortDay(stamp: []const u8) []const u8 {
    if (stamp.len < 10) return stamp;
    date_slot = (date_slot + 1) % date_buffer.len;
    return std.fmt.bufPrint(&date_buffer[date_slot], "{s}/{s}", .{ stamp[8..10], stamp[5..7] }) catch stamp;
}

fn stateColor(state: team.AreaState) rl.Color {
    return switch (state) {
        .definido => theme.colors.ok,
        .desatualizado => theme.colors.warning,
        .falta => theme.colors.failure,
    };
}

fn areaStateColor(state: team.AreaState) rl.Color {
    return switch (state) {
        .definido => theme.colors.ok,
        .desatualizado => theme.colors.warning,
        .falta => theme.colors.failure,
    };
}

const lane_colors = [_]u24{ 0x5c9a1e, 0xe8a317, 0x8e4fc4, 0x3c86e0, 0xe0607e, 0x0b7285, 0xd9480f };

fn laneColor(row: usize) rl.Color {
    return theme.hex(lane_colors[row % lane_colors.len]);
}

fn cardRect(left: f32, top: f32, width: f32, height: f32, index: usize) rl.Rectangle {
    return .{ .x = left + @as(f32, @floatFromInt(index % 4)) * (width + 10), .y = top + @as(f32, @floatFromInt(index / 4)) * (height + 10), .width = width, .height = height };
}

fn numberCard(ui: *widgets.Ui, rect: rl.Rectangle, name: []const u8, value: f64, unit: []const u8, origin: []const u8, color: rl.Color) void {
    widgets.rounded(rect, 8, theme.colors.field);
    widgets.roundedLines(rect, 8, theme.colors.line);
    var cell: [160:0]u8 = undefined;
    var fitted_buffer: [160]u8 = undefined;
    theme.text(ui.fonts.regular, widgets.fitted(ui.fonts.regular, widgets.format(&cell, "{s}", .{name}), 13, rect.width - 16, &fitted_buffer), rect.x + 10, rect.y + 8, 13, theme.colors.muted);
    var number: [40]u8 = undefined;
    theme.text(ui.fonts.regular, widgets.format(&cell, "{s} {s}", .{ ui_kit.numbers.significant(&number, value, 4), unit }), rect.x + 10, rect.y + 27, 20, theme.colors.ink);
    rl.drawCircleV(.{ .x = rect.x + 15, .y = rect.y + 60 }, 4, color);
    theme.text(ui.fonts.regular, widgets.fitted(ui.fonts.regular, widgets.format(&cell, "{s}", .{origin}), 12, rect.width - 30, &fitted_buffer), rect.x + 24, rect.y + 53, 12, theme.colors.muted);
}

fn optionalNumber(buffer: []u8, value: ?f64) [:0]const u8 {
    const number = value orelse return "—";
    var digits: [40]u8 = undefined;
    return widgets.format(buffer, "{s}", .{ui_kit.numbers.significant(&digits, number, 4)});
}

/// uma linha de texto; devolve o y da próxima
fn textLine(ui: *widgets.Ui, x: f32, y: f32, content: [:0]const u8, color: rl.Color) f32 {
    theme.text(ui.fonts.regular, content, x, y, 14, color);
    return y + 21;
}

/// texto; devolve a largura
fn drawText(font: rl.Font, content: [:0]const u8, x: f32, y: f32, size: f32, color: rl.Color) f32 {
    theme.text(font, content, x, y, size, color);
    return theme.textWidth(font, content, size);
}

fn centered(font: rl.Font, text: [:0]const u8, area: rl.Rectangle, y: f32, size: f32, color: rl.Color) void {
    const w = theme.textWidth(font, text, size);
    theme.text(font, text, area.x + (area.width - w) / 2, y, size, color);
}

/// a junção (pontilhada), da variante até a linha que recebeu
fn dashedCurve(from: rl.Vector2, to: rl.Vector2, color: rl.Color) void {
    const steps = 24;
    var previous = from;
    for (1..steps + 1) |step| {
        const t: f32 = @as(f32, @floatFromInt(step)) / steps;
        const u = 1 - t;
        // Bézier cúbica com as alças na vertical do começo e na horizontal do fim
        const c1: rl.Vector2 = .{ .x = from.x + (to.x - from.x) * 0.5, .y = from.y };
        const c2: rl.Vector2 = .{ .x = to.x, .y = from.y + (to.y - from.y) * 0.3 };
        const point: rl.Vector2 = .{
            .x = u * u * u * from.x + 3 * u * u * t * c1.x + 3 * u * t * t * c2.x + t * t * t * to.x,
            .y = u * u * u * from.y + 3 * u * u * t * c1.y + 3 * u * t * t * c2.y + t * t * t * to.y,
        };
        if (step % 2 == 0) rl.drawLineEx(previous, point, 4, color);
        previous = point;
    }
}

/// `AAAA-MM-DDTHH:MM:00` do dia `day` e dos minutos `minutes` (hora local, para a agenda com o fuso dela)
/// copia `text` para o buffer fixo (cortando no tamanho dele)
fn copyInto(buffer: []u8, length: *usize, text: []const u8) void {
    length.* = @min(text.len, buffer.len);
    @memcpy(buffer[0..length.*], text[0..length.*]);
}

fn localTime(buffer: []u8, day: i64, minutes: i64) []const u8 {
    var date_text: [16]u8 = undefined;
    const whole_day = day + @divFloor(minutes, 1440);
    const in_day = @mod(minutes, 1440);
    return std.fmt.bufPrint(buffer, "{s}T{d:0>2}:{d:0>2}:00", .{ team_plan.dateOf(&date_text, whole_day), @as(u64, @intCast(@divFloor(in_day, 60))), @as(u64, @intCast(@mod(in_day, 60))) }) catch "";
}

/// `AAAA-MM-DDT00:00:00Z` do dia `day`
fn utcTime(buffer: []u8, day: i64) []const u8 {
    var date_text: [16]u8 = undefined;
    return std.fmt.bufPrint(buffer, "{s}T00:00:00Z", .{team_plan.dateOf(&date_text, day)}) catch "";
}
