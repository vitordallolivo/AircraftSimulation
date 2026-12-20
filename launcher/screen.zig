//! A tela inicial do programa instalado: a mesma do site (`web/index.html`), no estilo de uma BIOS (fundo azul,
//! moldura dupla, letra de máquina de escrever), agora abrindo os programas do PC. Escolhe-se com as setas ou o
//! mouse e abre-se com Enter ou clique: o aerosim, o aeroopt, o AeroDrive, o AeroDrive já com um avião (.aero) ou a
//! documentação, no navegador.
//! Os programas abrem em processos próprios, com a pasta dos dados (`data/`) como pasta de trabalho.
const std = @import("std");
const rl = @import("raylib");
const ui_kit = @import("ui");
const widgets = ui_kit.widgets;
const theme = ui_kit.theme;
const places = @import("platform").places;
const updater = @import("updater.zig");
const versions_screen = @import("versions_screen.zig");
const projects_screen = @import("projects_screen.zig");
const build_info = @import("build_info");

// as cores do site (web/index.html)
const blue = theme.hex(0x0000aa);
const gray = theme.hex(0xc0c0c0);
const white = theme.hex(0xffffff);
const faded = theme.hex(0x7f7fd4);

const Action = enum { aerosim, aeroopt, aerodrive, projects, load, versions, docs, quit };

const Item = struct {
    caption: [:0]const u8,
    help: [:0]const u8,
    action: Action,
};

const items = [_]Item{
    .{ .caption = "aerosim — projetar", .help = "Projetar o avião: dimensionamento, aerodinâmica, estabilidade, desempenho e cargas.", .action = .aerosim },
    .{ .caption = "aeroopt — otimizar", .help = "Otimização do projeto para a competição.", .action = .aeroopt },
    .{ .caption = "AeroDrive — pilotar o avião", .help = "Simulação em tempo real: escolha um avião e pilote com teclado ou controle.", .action = .aerodrive },
    .{ .caption = "Projetos da equipe", .help = "Os projetos da equipe: áreas, massas, variantes e evolução.", .action = .projects },
    .{ .caption = "Carregar avião (.aero)", .help = "Escolha o .aero de um avião feito no aerosim; o AeroDrive abre já com ele.", .action = .load },
    .{ .caption = "Versões (atualizar, beta, voltar)", .help = "Escolha o canal (oficial ou beta), baixe uma versão nova ou volte para uma anterior.", .action = .versions },
    .{ .caption = "Documentação", .help = "Abre no navegador o livro com todos os .md, o mapa do código e o tracking.", .action = .docs },
    .{ .caption = "Sair", .help = "Fecha a tela inicial (os programas abertos continuam).", .action = .quit },
};

const row_height: f32 = 34;
const font_size: f32 = 20;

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

    fn activate(screen: *Screen, index: usize) void {
        switch (items[index].action) {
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

    /// desenha a tela inicial e trata o teclado e o mouse
    pub fn draw(screen: *Screen, ui: *widgets.Ui, width: f32, height: f32) void {
        rl.clearBackground(blue);
        const font = ui.fonts.mono;
        if (screen.showing_projects) {
            if (screen.projects.draw(ui, width, height)) screen.showing_projects = false;
            return;
        }
        if (screen.showing_versions) {
            if (screen.versions.draw(ui, width, height)) screen.showing_versions = false;
            return;
        }
        screen.versions.poll();
        if (!screen.update_notice and screen.versions.fetched) {
            screen.update_notice = true;
            if (screen.versions.newer()) |tag| screen.setMessage("versão nova no canal {s}: {s} (abra Versões)", .{ @tagName(screen.versions.channel), tag });
        }
        if (!screen.files.open) {
            if (rl.isKeyPressed(.down) or rl.isKeyPressedRepeat(.down)) screen.selected = (screen.selected + 1) % items.len;
            if (rl.isKeyPressed(.up) or rl.isKeyPressedRepeat(.up)) screen.selected = (screen.selected + items.len - 1) % items.len;
            if (rl.isKeyPressed(.escape)) screen.selected = 0;
            if (rl.isKeyPressed(.enter) or rl.isKeyPressed(.kp_enter)) screen.activate(screen.selected);
        }
        // a moldura dupla, no meio da janela
        const box_width = @min(width - 32, 760);
        const box_height: f32 = 150 + row_height * @as(f32, @floatFromInt(items.len)) + 94;
        const box: rl.Rectangle = .{ .x = (width - box_width) / 2, .y = @max(16, (height - box_height) / 2 - 16), .width = box_width, .height = box_height };
        rl.drawRectangleLinesEx(box, 2, white);
        rl.drawRectangleLinesEx(.{ .x = box.x + 6, .y = box.y + 6, .width = box.width - 12, .height = box.height - 12 }, 2, white);
        centered(font, "AircraftSimulation", box, box.y + 34, 26, white);
        centered(font, "dimensionar uma aeronave e voar o resultado", box, box.y + 70, 17, gray);
        var y = box.y + 118;
        for (items, 0..) |item, k| {
            const row: rl.Rectangle = .{ .x = box.x + 36, .y = y, .width = box.width - 72, .height = row_height };
            if (!screen.files.open and ui.hovering(row) and (rl.getMouseDelta().x != 0 or rl.getMouseDelta().y != 0)) screen.selected = k;
            const active = k == screen.selected;
            if (active) rl.drawRectangleRec(row, gray);
            var line: [96:0]u8 = undefined;
            const text = widgets.format(&line, "{s}{s}", .{ if (active) "> " else "  ", item.caption });
            theme.text(font, text, row.x + 10, row.y + (row_height - font_size) / 2, font_size, if (active) blue else gray);
            if (!screen.files.open and ui.clickedIn(row)) {
                screen.selected = k;
                screen.activate(k);
            }
            y += row_height;
        }
        theme.text(font, items[screen.selected].help, box.x + 36, y + 22, 14, gray);
        theme.text(font, std.mem.sliceTo(&screen.message, 0), box.x + 36, y + 46, 14, faded);
        var version_line: [96:0]u8 = undefined;
        const current = screen.versions.currentTag();
        defer if (current.owned) std.heap.page_allocator.free(current.tag);
        const version_text = if (current.owned)
            widgets.format(&version_line, "em uso: {s}  ·  tela inicial {s}", .{ current.tag, build_info.tag })
        else
            widgets.format(&version_line, "versão {s}", .{build_info.tag});
        centered(font, version_text, box, box.y + box.height - 28, 13, faded);
        // o rodapé com as teclas
        const footer = "setas: escolher    Enter: abrir    Esc: voltar ao começo";
        centered(font, footer, .{ .x = 0, .y = 0, .width = width, .height = height }, box.y + box.height + 14, 15, gray);
        if (screen.files.draw(ui, .{ .x = 0, .y = 0, .width = width, .height = height })) |path| screen.launch(.aerodrive, path);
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
