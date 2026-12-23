//! A tela inicial do programa instalado, no desenho de planta (blueprint: fundo azul com grade, traço branco e o
//! carimbo no canto), abrindo os programas do PC e os projetos da equipe. Escolhe-se com as setas ou o
//! mouse e abre-se com Enter ou clique: o aerosim, o aeroopt, o AeroDrive ou a
//! documentação, no navegador.
//! Os programas abrem em processos próprios, com a pasta dos dados (`data/`) como pasta de trabalho.
//! No site (`index.html`, ver `web_main.zig`) é a mesma tela: os programas abrem nas páginas deles, e embaixo, no
//! lugar dos projetos do PC, fica o que muda no navegador para o programa escolhido.
const std = @import("std");
const rl = @import("raylib");
const ui_kit = @import("ui");
const widgets = ui_kit.widgets;
const theme = ui_kit.theme;
const blueprint = ui_kit.blueprint;
const places = @import("platform").places;
const updater = @import("updater.zig");
const versions_screen = @import("versions_screen.zig");
const projects_screen = @import("teams_project");
const build_info = @import("build_info");
const popup = ui_kit.popup;

/// o tag do aviso de versão nova (os avisos dos projetos têm os deles, na aba Projetos)
const version_popup_tag: u32 = 0x7e5;

/// no site, em wasm: sem processos, sem versões baixadas e sem os projetos do PC
const in_browser = @import("builtin").os.tag == .emscripten;


const Action = enum { aerosim, aeroopt, aerodrive, projects, versions, settings, docs, code_map, tracking, color_mode, quit };

/// um dos quatro programas no alto da tela
const Tile = struct { caption: [:0]const u8, program: ?theme.Program, action: Action };

const tiles = [_]Tile{
    .{ .caption = "aeroopt", .program = .aeroopt, .action = .aeroopt },
    .{ .caption = "aerosim", .program = .aerosim, .action = .aerosim },
    .{ .caption = "AeroDrive", .program = .aerodrive, .action = .aerodrive },
    .{ .caption = "Projetos da equipe", .program = null, .action = .projects },
};

/// um atalho do cabeçalho
const Link = struct { caption: [:0]const u8, action: Action };

/// os atalhos do cabeçalho, da direita para a esquerda (no site, as páginas do projeto no lugar de Versões e Sair)
const links = if (in_browser) [_]Link{
    .{ .caption = "TRACKING", .action = .tracking },
    .{ .caption = "MAPA", .action = .code_map },
    .{ .caption = "DOCUMENTAÇÃO", .action = .docs },
    .{ .caption = "MODO", .action = .color_mode },
} else [_]Link{
    .{ .caption = "SAIR", .action = .quit },
    .{ .caption = "CONFIGURAÇÕES", .action = .settings },
    .{ .caption = "DOCUMENTAÇÃO", .action = .docs },
    .{ .caption = "VERSÕES", .action = .versions },
    .{ .caption = "MODO", .action = .color_mode },
};

/// o que muda no navegador, para cada um dos quatro programas (na ordem de `tiles`), em palavras simples
const browser_limits = [tiles.len][]const [:0]const u8{
    &.{
        "As rodadas ficam mais lentas que no programa instalado.",
        "As rodadas não vão para uma pasta do computador.",
        "Abrir o avião escolhido direto no aerosim só no programa instalado.",
    },
    &.{
        "Salvar baixa o arquivo .aero para a pasta de downloads.",
        "O trabalho fica guardado neste navegador: ao voltar, dá para continuar de onde parou.",
        "Enquanto uma conta demorada roda, a página fica parada até ela acabar.",
        "AVL, lltdrek e AeroSandbox só no programa instalado.",
    },
    &.{
        "Para pilotar o seu avião, arraste o arquivo .aero para a página.",
        "No celular, os comandos são por toque.",
    },
    &.{
        "Precisa de uma conta do GitHub; o acesso fica guardado só neste navegador.",
        "Só os projetos do GitHub: os guardados no computador ficam no programa instalado.",
        "Procurar ou hospedar na rede local só no programa instalado.",
        "Pedidos, papéis e o Time só no programa instalado.",
    },
};


pub const Screen = struct {
    selected: usize = 0,
    scroll: f32 = 0, // pedido pelo laço comum; a tela inicial não rola
    exe_dir: []const u8 = ".",
    root: ?[]const u8 = null, // a pasta com data/
    message: [300:0]u8 = [_:0]u8{0} ** 300,
    files: ui_kit.dialogs.FilePicker = .{},
    io: ?std.Io = null, // o Io do processo (abrir outro programa precisa dele); o laço comum preenche
    environ: ?*const std.process.Environ.Map = null, // as variáveis de ambiente (a pasta do usuário, o proxy); o main preenche
    store: ?updater.Store = null, // onde ficam as versões baixadas
    versions: versions_screen.View = .{},
    showing_versions: bool = false,
    projects: projects_screen.View = .{},
    showing_projects: bool = false,
    showing_settings: bool = false,
    update_notice: bool = false, // o aviso de versão nova já foi dado
    notice_tag: [64]u8 = undefined, // a versão nova do aviso aberto
    notice_tag_len: usize = 0,
    logos: blueprint.Logos = .{},

    /// acha a pasta do executável e a dos dados
    pub fn start(screen: *Screen) void {
        if (in_browser) {
            screen.io = ui_kit.system.io();
            screen.projects.start(screen.io.?, null, ".", null);
            // `index.html#projetos` (o botão do aerosim) abre direto nos Projetos da equipe
            // (e `#convite=dono/projeto`, o link do convite, também)
            if (ui_kit.system.pageMark("projetos") or ui_kit.system.pageMarkStarts("convite=")) screen.showing_projects = true;
            return;
        }
        const gpa = std.heap.page_allocator;
        if (screen.io == null) screen.io = io();
        screen.exe_dir = std.process.executableDirPathAlloc(io(), gpa) catch ".";
        screen.root = places.dataRoot(gpa, io(), screen.exe_dir);
        if (screen.root == null) screen.setMessage("não achei a pasta data/ (os exemplos de avião)", .{});
        if (screen.environ) |environ| screen.store = updater.Store.fromEnvironment(gpa, environ);
        screen.versions.start(screen.io.?, screen.store, screen.environ);
        screen.projects.start(screen.io.?, screen.environ, screen.exe_dir, screen.root);
        // procura versão nova em segundo plano; o aviso aparece quando a lista chega
        if (screen.store != null) screen.versions.refresh();
    }

    /// `acao=versoes` (no print): abre a tela "Versões"; `acao=configuracoes` abre as Configurações; `acao=projetos` abre a aba Projetos, e os comandos seguintes
    /// vão para ela (`abrir`, `variantes`, `menu`...)
    pub fn command(screen: *Screen, name: []const u8) void {
        if (std.mem.eql(u8, name, "versoes")) screen.showing_versions = true;
        if (std.mem.eql(u8, name, "configuracoes")) screen.showing_settings = true;
        if (std.mem.eql(u8, name, "projetos")) {
            screen.showing_projects = true;
            return;
        }
        if (screen.showing_projects) screen.projects.command(name);
    }

    /// verdadeiro enquanto procura ou baixa uma versão (o print espera a lista chegar)
    pub fn busy(screen: *Screen) bool {
        return screen.versions.busy() or screen.projects.busy();
    }

    fn setMessage(screen: *Screen, comptime format: []const u8, args: anytype) void {
        _ = std.fmt.bufPrintZ(&screen.message, format, args) catch {};
    }

    /// abre o programa `program` (com o avião `file`, se houver) num processo próprio
    fn launch(screen: *Screen, program: places.Program, file: ?[]const u8) void {
        const gpa = std.heap.page_allocator;
        // a versão em uso: a baixada que está ativa ou a do instalador, ao lado da tela inicial
        const folder = if (screen.store) |store| store.programDir(gpa, io(), screen.exe_dir) else screen.exe_dir;
        const data = places.dataRoot(gpa, io(), folder) orelse screen.root;
        const path = places.find(gpa, io(), folder, data, program) orelse
            return screen.setMessage("não achei o {s} ao lado da tela inicial", .{@tagName(program)});
        // antes de abrir: o executável confere com o manifesto da versão (se ela tem um)
        if (std.Io.Dir.cwd().openDir(io(), folder, .{})) |dir| {
            defer dir.close(io());
            var name: [64]u8 = undefined;
            const exe_name = std.fmt.bufPrint(&name, "{s}{s}", .{ @tagName(program), places.exe_suffix }) catch "";
            const verdict = updater.verifyManifest(gpa, io(), dir, exe_name) catch updater.Verdict{};
            if (verdict.status == .alterado or verdict.status == .faltando)
                return screen.setMessage("o {s} desta versão foi alterado ou corrompido: em Versões, Enter nela baixa de novo", .{@tagName(program)});
        } else |_| {}
        var argv: [2][]const u8 = .{ path, "" };
        var count: usize = 1;
        if (file) |chosen| {
            argv[1] = chosen;
            count = 2;
        }
        _ = std.process.spawn(screen.io orelse io(), .{ .argv = argv[0..count], .cwd = if (data) |where| .{ .path = where } else .inherit }) catch |err|
            return screen.setMessage("não abriu o {s}: {s}", .{ @tagName(program), @errorName(err) });
        screen.setMessage("abrindo o {s}...", .{@tagName(program)});
    }

    /// abre a documentação (`livro.html`) no navegador padrão
    fn openDocs(screen: *Screen) void {
        const gpa = std.heap.page_allocator;
        const page = places.findDocs(gpa, io(), screen.exe_dir, screen.root) orelse
            return screen.setMessage("não achei a documentação: rode python -m ziglang build docs", .{});
        const opener_command = places.opener(page);
        _ = std.process.spawn(screen.io orelse io(), .{ .argv = opener_command[0..places.opener_len] }) catch |err|
            return screen.setMessage("não abriu o navegador: {s}", .{@errorName(err)});
        screen.setMessage("abrindo a documentação no navegador...", .{});
    }

    fn activate(screen: *Screen, action: Action) void {
        if (in_browser) return switch (action) {
            .aerosim => ui_kit.system.goPage("aerosim.html"),
            .aeroopt => ui_kit.system.goPage("aeroopt.html"),
            .aerodrive => ui_kit.system.goPage("aerodrive.html"),
            .projects => screen.showing_projects = true,
            .docs => ui_kit.system.goPage("livro.html"),
            .code_map => ui_kit.system.goPage("mapa.html"),
            .tracking => ui_kit.system.goPage("tracking.html"),
            .versions, .settings, .color_mode, .quit => {},
        };
        switch (action) {
            .aerosim => screen.launch(.aerosim, null),
            .aeroopt => screen.launch(.aeroopt, null),
            .aerodrive => screen.launch(.aerodrive, null),
            .projects => screen.showing_projects = true,
            .versions => {
                screen.showing_versions = true;
                screen.versions.reloadInstalled();
            },
            .docs => screen.openDocs(),
            .settings => screen.showing_settings = true,
            .code_map, .tracking, .color_mode => {},
            .quit => std.process.exit(0),
        }
    }

    /// desenha a tela inicial (no desenho de planta) e trata o teclado e o mouse: os quatro programas em cima, os
    /// projetos deste PC embaixo e o carimbo com a versão no canto
    pub fn draw(screen: *Screen, ui: *widgets.Ui, width: f32, height: f32) void {
        if (!in_browser) screen.projects.watch();
        if (screen.showing_projects) {
            if (screen.projects.draw(ui, width, height)) screen.showing_projects = false;
            // "Abrir no aerosim/aeroopt": o programa abre com a pasta do projeto
            if (screen.projects.program_request) |request| {
                screen.projects.program_request = null;
                if (in_browser) {
                    projects_screen.web_github.openProgram(@tagName(request.program), request.root); // a página dele, com o projeto
                    return;
                }
                screen.launch(switch (request.program) {
                    .aerosim => .aerosim,
                    .aeroopt => .aeroopt,
                }, request.root);
                screen.projects.setMessage("{s}", .{std.mem.sliceTo(&screen.message, 0)});
            }
            return;
        }
        if (!in_browser and screen.showing_settings) {
            if (screen.projects.drawSettings(ui, width, height)) screen.showing_settings = false;
            return;
        }
        if (!in_browser and screen.showing_versions) {
            blueprint.background(width, height);
            if (screen.versions.draw(ui, width, height)) screen.showing_versions = false;
            return;
        }
        blueprint.background(width, height);
        screen.projects.ensureStarted();
        if (!in_browser) screen.versions.poll();
        if (!in_browser and !screen.update_notice and screen.versions.fetched) {
            screen.update_notice = true;
            if (screen.versions.newer()) |tag| screen.askUpdate(tag);
        }
        const mono = ui.fonts.mono;
        const project_count = if (in_browser) 0 else screen.projects.entries.len;
        const choices = tiles.len + project_count;
        if (screen.selected >= choices) screen.selected = 0;
        if (!screen.blocked()) {
            const in_tiles = screen.selected < tiles.len;
            if (rl.isKeyPressed(.right) or rl.isKeyPressedRepeat(.right)) {
                if (in_tiles) screen.selected = (screen.selected + 1) % tiles.len;
            }
            if (rl.isKeyPressed(.left) or rl.isKeyPressedRepeat(.left)) {
                if (in_tiles) screen.selected = (screen.selected + tiles.len - 1) % tiles.len;
            }
            if (rl.isKeyPressed(.down) or rl.isKeyPressedRepeat(.down)) {
                screen.selected = if (in_tiles) (if (project_count > 0) tiles.len else screen.selected) else @min(screen.selected + 1, choices - 1);
            }
            if (rl.isKeyPressed(.up) or rl.isKeyPressedRepeat(.up)) {
                if (!in_tiles) screen.selected = if (screen.selected == tiles.len) 0 else screen.selected - 1;
            }
            if (rl.isKeyPressed(.escape)) screen.selected = 0;
            if (rl.isKeyPressed(.enter) or rl.isKeyPressed(.kp_enter)) screen.choose(screen.selected);
        }
        const frame = blueprint.sheet(width, height, 24);
        const left = frame.x + 28;
        const right = frame.x + frame.width - 28;

        // o cabeçalho: o nome e os atalhos à direita
        const header_height: f32 = 64;
        theme.text(ui.fonts.bold, "AIRCRAFTSIMULATION", left, frame.y + 20, 22, blueprint.ink);
        var link_x = right;
        for (links) |link| {
            if (link.action == .color_mode) {
                const normal_colors = theme.colors;
                theme.colors = blueprint.palette();
                const chosen = widgets.modeSwitch(ui, link_x, frame.y + 18, 30);
                theme.colors = normal_colors;
                if (chosen) |mode| if (!screen.blocked()) ui.setMode(mode, true);
                link_x -= widgets.mode_switch_width + 28;
                continue;
            }
            const caption = link.caption;
            const link_width = theme.textWidth(mono, caption, 13);
            link_x -= link_width;
            const rect: rl.Rectangle = .{ .x = link_x - 8, .y = frame.y + 12, .width = link_width + 16, .height = 40 };
            const hovered = !screen.blocked() and ui.hovering(rect);
            if (hovered) blueprint.rule(link_x, link_x + link_width, frame.y + 44, blueprint.ink);
            theme.text(mono, caption, link_x, frame.y + 26, 13, if (hovered) blueprint.ink else blueprint.muted);
            if (!screen.blocked() and ui.clickedIn(rect)) {
                screen.activate(link.action);
            }
            link_x -= 28;
        }
        blueprint.rule(frame.x, frame.x + frame.width, frame.y + header_height, blueprint.line);

        // os quatro programas, com as logos
        const tile_top = frame.y + header_height;
        const tile_height: f32 = 128;
        const tile_width = frame.width / @as(f32, @floatFromInt(tiles.len));
        for (tiles, 0..) |tile, index| {
            const rect: rl.Rectangle = .{ .x = frame.x + tile_width * @as(f32, @floatFromInt(index)), .y = tile_top, .width = tile_width, .height = tile_height };
            const hovered = !screen.blocked() and ui.hovering(rect);
            if (in_browser and hovered) screen.selected = index; // no site, o mouse em cima já mostra o que muda
            if (index == screen.selected) {
                rl.drawRectangleRec(rect, blueprint.chosen);
                rl.drawRectangleRec(.{ .x = rect.x, .y = rect.y + rect.height - 3, .width = rect.width, .height = 3 }, blueprint.ink);
            } else if (hovered) rl.drawRectangleRec(rect, blueprint.hover);
            if (index > 0) blueprint.divider(rect.x, rect.y, rect.y + rect.height, blueprint.line);
            const symbol: f32 = 80;
            if (tile.program) |program| screen.logos.draw(program, rect.x + 24, rect.y + 24, symbol) else blueprint.teamSymbol(rect.x + 24, rect.y + 24, symbol);
            var number: [8:0]u8 = undefined;
            theme.text(mono, widgets.format(&number, "{d:0>2}", .{index + 1}), rect.x + 124, rect.y + 40, 12, blueprint.muted);
            theme.text(ui.fonts.bold, tile.caption, rect.x + 124, rect.y + 60, 21, blueprint.ink);
            if (!screen.blocked() and ui.clickedIn(rect)) {
                screen.selected = index;
                screen.choose(index);
            }
        }
        blueprint.rule(frame.x, frame.x + frame.width, tile_top + tile_height, blueprint.line);

        const section_top = tile_top + tile_height + 24;
        if (in_browser) {
            screen.drawBrowserLimits(ui, left, right, section_top);
        } else screen.drawProjects(ui, left, right, section_top, frame);

        // o recado e o carimbo
        theme.text(mono, std.mem.sliceTo(&screen.message, 0), left, frame.y + frame.height - 30, 13, blueprint.muted);
        var version_buffer: [96:0]u8 = undefined;
        var channel_buffer: [16:0]u8 = undefined;
        var sources_buffer: [24:0]u8 = undefined;
        var account_buffer: [64:0]u8 = undefined;
        const sources = build_info.fontes_sha256;
        const version_text = if (in_browser) widgets.format(&version_buffer, "{s}", .{build_info.nome}) else version: {
            const current = screen.versions.currentTag();
            defer if (current.owned) std.heap.page_allocator.free(current.tag);
            break :version widgets.format(&version_buffer, "{s}", .{if (current.owned) current.tag else build_info.nome});
        };
        const fields = [_]blueprint.Field{
            .{ .label = "VERSÃO", .value = version_text, .width = 300 },
            .{ .label = "CANAL", .value = if (in_browser) "site" else widgets.format(&channel_buffer, "{s}", .{@tagName(screen.versions.channel)}) },
            .{ .label = "FONTES", .value = widgets.format(&sources_buffer, "{s}…{s}", .{ sources[0..6], sources[sources.len - 4 ..] }) },
            .{ .label = "CONTA", .value = widgets.format(&account_buffer, "{s}", .{if (screen.projects.login.len > 0) screen.projects.login else "—"}) },
        };
        blueprint.titleBlock(mono, frame, &fields, 160);
        if (!in_browser) {
            if (screen.files.draw(ui, .{ .x = 0, .y = 0, .width = width, .height = height })) |path| screen.launch(.aerodrive, path);
        }
        if (popup.draw(ui, .{ .x = 0, .y = 0, .width = width, .height = height })) |answer| if (!in_browser) {
            if (answer.tag == version_popup_tag) screen.answerUpdate(answer) else if (screen.projects.answerWatch(answer)) screen.showing_projects = true;
        };
    }

    /// verdadeiro com uma janela por cima (o seletor de arquivos ou um aviso): a tela inicial não reage ao mouse
    fn blocked(screen: *const Screen) bool {
        return screen.files.open or popup.active();
    }

    /// o aviso de versão nova do canal, com o botão para atualizar (a não ser que a pessoa tenha pedido para não
    /// ser avisada desta versão)
    fn askUpdate(screen: *Screen, tag: []const u8) void {
        const gpa = std.heap.page_allocator;
        if (screen.store) |store| if (store.ignoredTag(gpa, screen.io.?)) |ignored| {
            defer gpa.free(ignored);
            if (std.mem.eql(u8, ignored, tag)) return;
        };
        screen.notice_tag_len = @min(tag.len, screen.notice_tag.len);
        @memcpy(screen.notice_tag[0..screen.notice_tag_len], tag[0..screen.notice_tag_len]);
        const current = screen.versions.currentTag();
        defer if (current.owned) gpa.free(current.tag);
        var asked = popup.Popup.init(.info, "Versão nova", version_popup_tag);
        var line: [160]u8 = undefined;
        asked.addText(std.fmt.bufPrint(&line, "{s} no canal {s}", .{ tag, @tagName(screen.versions.channel) }) catch tag);
        asked.addText(std.fmt.bufPrint(&line, "em uso: {s}", .{if (current.owned) current.tag else build_info.nome}) catch "");
        asked.addCheck("não avisar desta versão", false);
        asked.addButton("Depois");
        asked.addButton("Atualizar");
        _ = popup.show(asked);
    }

    /// a resposta do aviso de versão nova: "Atualizar" baixa a versão e mostra a tela Versões com o progresso
    fn answerUpdate(screen: *Screen, answer: popup.Answer) void {
        const tag = screen.notice_tag[0..screen.notice_tag_len];
        if (answer.checked) if (screen.store) |store| store.setIgnoredTag(std.heap.page_allocator, screen.io.?, tag) catch {};
        if (answer.button != 1) return;
        screen.showing_versions = true;
        if (!screen.versions.installTag(tag)) screen.versions.reloadInstalled();
    }

    /// no site, no lugar dos projetos do PC: o que muda no navegador para o programa escolhido
    fn drawBrowserLimits(screen: *Screen, ui: *widgets.Ui, left: f32, right: f32, top: f32) void {
        const mono = ui.fonts.mono;
        const chosen = @min(screen.selected, tiles.len - 1);
        var title_buffer: [80:0]u8 = undefined;
        theme.text(mono, widgets.format(&title_buffer, "NO NAVEGADOR · {s}", .{tiles[chosen].caption}), left, top + 12, 14, blueprint.ink);
        blueprint.rule(left, right, top + 40, blueprint.faint);
        var y = top + 60;
        for (browser_limits[chosen]) |limit| {
            rl.drawRectangleRec(.{ .x = left + 2, .y = y + 6, .width = 8, .height = 8 }, blueprint.warning);
            theme.text(ui.fonts.regular, limit, left + 24, y, 18, blueprint.ink);
            y += 36;
        }
        theme.text(mono, "o resto funciona igual ao programa instalado", left, y + 10, 13, blueprint.muted);
    }

    /// os projetos deste PC, com os botões de novo e de todos
    fn drawProjects(screen: *Screen, ui: *widgets.Ui, left: f32, right: f32, section_top: f32, frame: rl.Rectangle) void {
        const mono = ui.fonts.mono;
        theme.text(mono, "PROJETOS", left, section_top + 12, 14, blueprint.ink);
        const new_rect: rl.Rectangle = .{ .x = right - 170, .y = section_top, .width = 170, .height = 40 };
        const all_rect: rl.Rectangle = .{ .x = new_rect.x - 12 - 200, .y = section_top, .width = 200, .height = 40 };
        const modal = screen.blocked();
        if (blueprint.button(mono, new_rect, "+ NOVO PROJETO", true, !modal and ui.hovering(new_rect), !modal and ui.clickedIn(new_rect))) {
            screen.projects.askNewProject();
            screen.showing_projects = true;
        }
        if (blueprint.button(mono, all_rect, "TODOS OS PROJETOS…", false, !modal and ui.hovering(all_rect), !modal and ui.clickedIn(all_rect))) screen.showing_projects = true;
        const table: rl.Rectangle = .{ .x = left, .y = section_top + 64, .width = right - left, .height = frame.y + frame.height - 60 - (section_top + 64) };
        const highlighted: ?usize = if (screen.selected >= tiles.len) screen.selected - tiles.len else null;
        if (screen.projects.drawTable(ui, table, highlighted)) |row| screen.choose(tiles.len + row);
    }

    /// a escolha `index`: um dos quatro programas ou, depois deles, um projeto da tabela
    fn choose(screen: *Screen, index: usize) void {
        if (index < tiles.len) return screen.activate(tiles[index].action);
        const row = index - tiles.len;
        if (row >= screen.projects.entries.len) return;
        screen.projects.openProject(screen.projects.entries[row].root);
        screen.showing_projects = true;
    }
};

/// texto centrado na largura de `area`, na altura `y`
fn centered(font: rl.Font, text: [:0]const u8, area: rl.Rectangle, y: f32, size: f32, color: rl.Color) void {
    const w = theme.textWidth(font, text, size);
    theme.text(font, text, area.x + (area.width - w) / 2, y, size, color);
}

fn io() std.Io {
    return std.Io.Threaded.global_single_threaded.io();
}
