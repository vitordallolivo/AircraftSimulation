//! A tela inicial do programa instalado, no desenho de planta (blueprint: fundo azul com grade, traço branco e o
//! carimbo no canto), abrindo os programas do PC e os projetos da equipe. Escolhe-se com as setas ou o
//! mouse e abre-se com Enter ou clique: o aerosim, o aeroopt, o AeroDrive, o AeroDrive já com um avião (.aero) ou a
//! documentação, no navegador.
//! Os programas abrem em processos próprios, com a pasta dos dados (`data/`) como pasta de trabalho.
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

// as cores do site (web/index.html)
const blue = theme.hex(0x0000aa);
const gray = theme.hex(0xc0c0c0);
const white = theme.hex(0xffffff);
const faded = theme.hex(0x7f7fd4);

const Action = enum { aerosim, aeroopt, aerodrive, projects, load, versions, docs, quit };

/// um dos quatro programas no alto da tela
const Tile = struct { caption: [:0]const u8, program: ?theme.Program, action: Action };

const tiles = [_]Tile{
    .{ .caption = "aeroopt", .program = .aeroopt, .action = .aeroopt },
    .{ .caption = "aerosim", .program = .aerosim, .action = .aerosim },
    .{ .caption = "AeroDrive", .program = .aerodrive, .action = .aerodrive },
    .{ .caption = "Projetos da equipe", .program = null, .action = .projects },
};

/// os atalhos do cabeçalho, da direita para a esquerda
const links = [_]struct { caption: [:0]const u8, action: Action }{
    .{ .caption = "SAIR", .action = .quit },
    .{ .caption = "DOCUMENTAÇÃO", .action = .docs },
    .{ .caption = "VERSÕES", .action = .versions },
    .{ .caption = "ABRIR .AERO NO AERODRIVE", .action = .load },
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
    update_notice: bool = false, // o aviso de versão nova já foi dado
    logos: blueprint.Logos = .{},

    /// acha a pasta do executável e a dos dados
    pub fn start(screen: *Screen) void {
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

    /// `acao=versoes` (no print): abre a tela "Versões"; `acao=projetos` abre a aba Projetos, e os comandos seguintes
    /// vão para ela (`abrir`, `variantes`, `menu`...)
    pub fn command(screen: *Screen, name: []const u8) void {
        if (std.mem.eql(u8, name, "versoes")) screen.showing_versions = true;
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
        switch (action) {
            .aerosim => screen.launch(.aerosim, null),
            .aeroopt => screen.launch(.aeroopt, null),
            .aerodrive => screen.launch(.aerodrive, null),
            .load => {
                var buffer: [1024]u8 = undefined;
                const folder = if (screen.root) |root| std.fmt.bufPrint(&buffer, "{s}/data/aircraft", .{root}) catch "." else ".";
                screen.files.show("Carregar avião (.aero)", folder, &.{ ".aero", ".json" });
            },
            .projects => screen.showing_projects = true,
            .versions => {
                screen.showing_versions = true;
                screen.versions.reloadInstalled();
            },
            .docs => screen.openDocs(),
            .quit => std.process.exit(0),
        }
    }

    /// desenha a tela inicial (no desenho de planta) e trata o teclado e o mouse: os quatro programas em cima, os
    /// projetos deste PC embaixo e o carimbo com a versão no canto
    pub fn draw(screen: *Screen, ui: *widgets.Ui, width: f32, height: f32) void {
        if (screen.showing_projects) {
            if (screen.projects.draw(ui, width, height)) screen.showing_projects = false;
            return;
        }
        if (screen.showing_versions) {
            rl.clearBackground(blue);
            if (screen.versions.draw(ui, width, height)) screen.showing_versions = false;
            return;
        }
        blueprint.background(width, height);
        screen.projects.ensureStarted();
        screen.versions.poll();
        if (!screen.update_notice and screen.versions.fetched) {
            screen.update_notice = true;
            if (screen.versions.newer()) |tag| screen.setMessage("versão nova no canal {s}: {s} (abra Versões)", .{ @tagName(screen.versions.channel), tag });
        }
        const mono = ui.fonts.mono;
        const project_count = screen.projects.entries.len;
        const choices = tiles.len + project_count;
        if (screen.selected >= choices) screen.selected = 0;
        if (!screen.files.open) {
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
            const link_width = theme.textWidth(mono, link.caption, 13);
            link_x -= link_width;
            const rect: rl.Rectangle = .{ .x = link_x - 8, .y = frame.y + 12, .width = link_width + 16, .height = 40 };
            const hovered = !screen.files.open and ui.hovering(rect);
            if (hovered) blueprint.rule(link_x, link_x + link_width, frame.y + 44, blueprint.ink);
            theme.text(mono, link.caption, link_x, frame.y + 26, 13, if (hovered) blueprint.ink else blueprint.muted);
            if (!screen.files.open and ui.clickedIn(rect)) screen.activate(link.action);
            link_x -= 28;
        }
        blueprint.rule(frame.x, frame.x + frame.width, frame.y + header_height, blueprint.line);

        // os quatro programas, com as logos
        const tile_top = frame.y + header_height;
        const tile_height: f32 = 128;
        const tile_width = frame.width / @as(f32, @floatFromInt(tiles.len));
        for (tiles, 0..) |tile, index| {
            const rect: rl.Rectangle = .{ .x = frame.x + tile_width * @as(f32, @floatFromInt(index)), .y = tile_top, .width = tile_width, .height = tile_height };
            const hovered = !screen.files.open and ui.hovering(rect);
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
            if (!screen.files.open and ui.clickedIn(rect)) {
                screen.selected = index;
                screen.choose(index);
            }
        }
        blueprint.rule(frame.x, frame.x + frame.width, tile_top + tile_height, blueprint.line);

        // os projetos deste PC
        const section_top = tile_top + tile_height + 24;
        theme.text(mono, "PROJETOS", left, section_top + 12, 14, blueprint.ink);
        const new_rect: rl.Rectangle = .{ .x = right - 170, .y = section_top, .width = 170, .height = 40 };
        const all_rect: rl.Rectangle = .{ .x = new_rect.x - 12 - 200, .y = section_top, .width = 200, .height = 40 };
        const modal = screen.files.open;
        if (blueprint.button(mono, new_rect, "+ NOVO PROJETO", true, !modal and ui.hovering(new_rect), !modal and ui.clickedIn(new_rect))) {
            screen.projects.askNewProject();
            screen.showing_projects = true;
        }
        if (blueprint.button(mono, all_rect, "TODOS OS PROJETOS…", false, !modal and ui.hovering(all_rect), !modal and ui.clickedIn(all_rect))) screen.showing_projects = true;
        const table: rl.Rectangle = .{ .x = left, .y = section_top + 64, .width = right - left, .height = frame.y + frame.height - 60 - (section_top + 64) };
        const highlighted: ?usize = if (screen.selected >= tiles.len) screen.selected - tiles.len else null;
        if (screen.projects.drawTable(ui, table, highlighted)) |row| screen.choose(tiles.len + row);

        // o recado e o carimbo
        theme.text(mono, std.mem.sliceTo(&screen.message, 0), left, frame.y + frame.height - 30, 13, blueprint.muted);
        const current = screen.versions.currentTag();
        defer if (current.owned) std.heap.page_allocator.free(current.tag);
        var version_buffer: [48:0]u8 = undefined;
        var channel_buffer: [16:0]u8 = undefined;
        var sources_buffer: [24:0]u8 = undefined;
        var account_buffer: [64:0]u8 = undefined;
        const sources = build_info.fontes_sha256;
        const fields = [_]blueprint.Field{
            .{ .label = "VERSÃO", .value = widgets.format(&version_buffer, "{s}", .{if (current.owned) current.tag else build_info.tag}) },
            .{ .label = "CANAL", .value = widgets.format(&channel_buffer, "{s}", .{@tagName(screen.versions.channel)}) },
            .{ .label = "FONTES", .value = widgets.format(&sources_buffer, "{s}…{s}", .{ sources[0..6], sources[sources.len - 4 ..] }) },
            .{ .label = "CONTA", .value = widgets.format(&account_buffer, "{s}", .{if (screen.projects.login.len > 0) screen.projects.login else "—"}) },
        };
        blueprint.titleBlock(mono, frame, &fields, 160);
        if (screen.files.draw(ui, .{ .x = 0, .y = 0, .width = width, .height = height })) |path| screen.launch(.aerodrive, path);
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
