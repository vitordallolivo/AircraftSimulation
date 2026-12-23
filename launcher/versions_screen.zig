//! A tela "Versões" da tela inicial: escolher o canal (oficial ou beta), baixar uma versão nova e voltar para uma
//! anterior, no mesmo estilo de BIOS. Quem baixa, confere e troca é o `updater.zig`; aqui só se pede e se mostra.
//! A lista do GitHub e o download rodam numa thread (`ui.jobs`), e a tela continua respondendo.
const std = @import("std");
const rl = @import("raylib");
const ui_kit = @import("ui");
const build_info = @import("build_info");
const widgets = ui_kit.widgets;
const theme = ui_kit.theme;
const jobs = ui_kit.jobs;
const updater = @import("updater.zig");

const blueprint = ui_kit.blueprint;
// as cores do desenho de planta da tela inicial
const ink = blueprint.ink;
const muted = blueprint.muted;
const warning = blueprint.warning;

const row_height: f32 = 30;
const font_size: f32 = 18;
const max_rows = 12;

/// uma linha da lista: a versão do instalador, uma versão (baixada ou não) ou voltar
const Row = struct {
    kind: enum { bundled, release, back },
    tag: []const u8 = "",
    beta: bool = false,
    release: ?updater.Release = null, // null: só baixada (não está na lista do GitHub)
};

pub const View = struct {
    store: ?updater.Store = null,
    environ: ?*const std.process.Environ.Map = null,
    io: std.Io = undefined,
    channel: updater.Channel = .oficial,
    selected: usize = 0,
    message: [300:0]u8 = [_:0]u8{0} ** 300,

    // a lista do GitHub: a thread escreve em `pending_*`; a tela copia quando ela acaba
    fetch_job: jobs.Job = .{},
    arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator),
    releases: []const updater.Release = &.{},
    pending_releases: []const updater.Release = &.{},
    pending_error: ?anyerror = null,
    fetched: bool = false,
    installed: [][]u8 = &.{}, // as já baixadas (relidas ao entrar e depois de cada download)

    // o download
    install_job: jobs.Job = .{},
    installing: ?updater.Release = null,
    install_error: ?anyerror = null,
    progress: updater.Progress = .{},

    /// prepara a tela com a pasta das versões e as variáveis de ambiente (o proxy)
    pub fn start(view: *View, io: std.Io, store: ?updater.Store, environ: ?*const std.process.Environ.Map) void {
        view.io = io;
        view.store = store;
        view.environ = environ;
        if (store) |folder| view.channel = folder.channel(std.heap.page_allocator, io);
        view.reloadInstalled();
    }

    /// relê a lista das versões já baixadas
    pub fn reloadInstalled(view: *View) void {
        const gpa = std.heap.page_allocator;
        for (view.installed) |tag| gpa.free(tag);
        gpa.free(view.installed);
        view.installed = &.{};
        const store = view.store orelse return;
        view.installed = store.installed(gpa, view.io) catch &.{};
    }

    fn setMessage(view: *View, comptime format: []const u8, args: anytype) void {
        _ = std.fmt.bufPrintZ(&view.message, format, args) catch {};
    }

    /// verdadeiro enquanto procura ou baixa (o print espera)
    pub fn busy(view: *const View) bool {
        return view.fetch_job.running() or view.install_job.running();
    }

    fn client(view: *View, arena: std.mem.Allocator) std.http.Client {
        var http: std.http.Client = .{ .allocator = std.heap.page_allocator, .io = view.io };
        if (view.environ) |environ| http.initDefaultProxies(arena, environ) catch {};
        return http;
    }

    fn fetchThread(view: *View) void {
        const arena = view.arena.allocator();
        var http = view.client(arena);
        defer http.deinit();
        // a lista de teste (variável de ambiente) pode ter http; a do GitHub, só https
        const test_url: ?[]const u8 = if (view.environ) |environ| environ.get(updater.releases_env) else null;
        view.pending_releases = updater.fetchReleases(&http, arena, test_url orelse updater.releases_url, test_url != null) catch |err| {
            view.pending_error = err;
            return;
        };
        view.pending_error = null;
    }

    /// procura as versões publicadas (numa thread)
    pub fn refresh(view: *View) void {
        if (view.fetch_job.running() or view.install_job.running()) return;
        view.releases = &.{};
        _ = view.arena.reset(.free_all);
        view.setMessage("procurando versões...", .{});
        _ = view.fetch_job.start(fetchThread, .{view});
    }

    fn installThread(view: *View, release: updater.Release) void {
        var scratch: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer scratch.deinit();
        var http = view.client(scratch.allocator());
        defer http.deinit();
        view.install_error = null;
        view.store.?.install(&http, std.heap.page_allocator, release, &view.progress) catch |err| {
            view.install_error = err;
        };
    }

    /// a versão nova do canal, se é outra que a em uso (para o aviso na tela inicial)
    pub fn newer(view: *View) ?[]const u8 {
        const latest = updater.newest(view.releases, view.channel) orelse return null;
        const current = view.currentTag();
        defer if (current.owned) std.heap.page_allocator.free(current.tag);
        if (std.mem.eql(u8, latest.tag, current.tag)) return null;
        return latest.tag;
    }

    pub const Current = struct { tag: []const u8, owned: bool };

    /// a versão em uso: a baixada que está ativa, ou a do instalador (a tag com que a tela inicial foi compilada)
    pub fn currentTag(view: *View) Current {
        if (view.store) |store| if (store.active(std.heap.page_allocator, view.io)) |tag| return .{ .tag = tag, .owned = true };
        return .{ .tag = build_info.tag, .owned = false };
    }

    /// a cada quadro, recolhe o que as threads terminaram
    pub fn poll(view: *View) void {
        if (view.fetch_job.finished()) {
            view.fetched = true;
            if (view.pending_error) |err| {
                view.setMessage("não consegui ler a lista de versões ({s}); sem internet, dá para trocar entre as já baixadas", .{@errorName(err)});
            } else {
                view.releases = view.pending_releases;
                view.setMessage("{d} versões publicadas", .{view.releases.len});
            }
        }
        if (view.install_job.finished()) {
            const tag = if (view.installing) |release| release.tag else "";
            if (view.install_error) |err| {
                view.setMessage("{s} não instalou: {s}; a em uso não mudou", .{ tag, describe(err) });
            } else view.setMessage("pronto: {s} baixada, conferida e em uso", .{tag});
            view.installing = null;
            view.reloadInstalled();
        }
    }

    fn rows(view: *View, buffer: *[max_rows + 2]Row) []Row {
        var count: usize = 0;
        buffer[count] = .{ .kind = .bundled, .tag = build_info.tag };
        count += 1;
        for (view.releases) |release| {
            if (!updater.shows(release, view.channel) or count >= max_rows) continue;
            buffer[count] = .{ .kind = .release, .tag = release.tag, .beta = release.beta, .release = release };
            count += 1;
        }
        // as já baixadas que não estão na lista (sem internet, ou antigas demais): dá para voltar para elas
        {
            for (view.installed) |tag| {
                var listed = false;
                for (buffer[1..count]) |row| listed = listed or std.mem.eql(u8, row.tag, tag);
                if (listed or count >= max_rows) continue;
                buffer[count] = .{ .kind = .release, .tag = tag, .beta = updater.isBetaTag(tag) };
                count += 1;
            }
        }
        buffer[count] = .{ .kind = .back };
        count += 1;
        return buffer[0..count];
    }

    fn switchChannel(view: *View) void {
        view.channel = view.channel.other();
        if (view.store) |store| store.setChannel(std.heap.page_allocator, view.io, view.channel) catch {};
        view.selected = 0;
        view.setMessage("canal {s}: {s}", .{ @tagName(view.channel), if (view.channel == .beta) "as betas e as oficiais" else "só as oficiais" });
    }

    /// Enter numa linha: volta para a do instalador, troca para uma já baixada ou baixa uma nova. Devolve verdadeiro
    /// para sair da tela
    fn activate(view: *View, row: Row) bool {
        if (row.kind == .back) return true;
        if (view.install_job.running()) return false;
        const store = view.store orelse {
            view.setMessage("sem pasta do usuário para guardar as versões", .{});
            return false;
        };
        const gpa = std.heap.page_allocator;
        if (row.kind == .bundled) {
            store.setActive(gpa, view.io, null) catch |err| return view.failed(err);
            view.setMessage("em uso: a do instalador ({s})", .{build_info.nome});
            return false;
        }
        // uma já baixada vira a em uso; Enter na que já está em uso baixa de novo (se um arquivo dela estragou)
        const current = view.currentTag();
        defer if (current.owned) gpa.free(current.tag);
        const again = current.owned and std.mem.eql(u8, current.tag, row.tag);
        if (store.isInstalled(gpa, view.io, row.tag) and !(again and row.release != null)) {
            store.setActive(gpa, view.io, row.tag) catch |err| return view.failed(err);
            view.setMessage("em uso: {s} (já baixada; Enter de novo baixa outra vez)", .{row.tag});
            return false;
        }
        const release = row.release orelse return false;
        view.installing = release;
        view.progress = .{};
        view.setMessage("baixando {s}{s}...", .{ release.tag, if (again) " de novo" else "" });
        _ = view.install_job.start(installThread, .{ view, release });
        return false;
    }

    /// baixa e põe em uso a versão `tag` da lista (o "Atualizar" do aviso de versão nova); falso se ela não está
    /// na lista ou outra já está baixando
    pub fn installTag(view: *View, tag: []const u8) bool {
        for (view.releases) |release| {
            if (!std.mem.eql(u8, release.tag, tag)) continue;
            return !view.activate(.{ .kind = .release, .tag = release.tag, .release = release }) and view.installing != null;
        }
        return false;
    }

    fn failed(view: *View, err: anyerror) bool {
        view.setMessage("não deu: {s}", .{@errorName(err)});
        return false;
    }

    /// desenha a tela "Versões" dentro da moldura; devolve verdadeiro quando a pessoa volta ao menu
    pub fn draw(view: *View, ui: *widgets.Ui, width: f32, height: f32) bool {
        view.poll();
        const font = ui.fonts.mono;
        var row_buffer: [max_rows + 2]Row = undefined;
        const list = view.rows(&row_buffer);
        if (view.selected >= list.len) view.selected = 0;
        var leave = false;
        if (rl.isKeyPressed(.down) or rl.isKeyPressedRepeat(.down)) view.selected = (view.selected + 1) % list.len;
        if (rl.isKeyPressed(.up) or rl.isKeyPressedRepeat(.up)) view.selected = (view.selected + list.len - 1) % list.len;
        if (rl.isKeyPressed(.tab)) view.switchChannel();
        if (rl.isKeyPressed(.f5)) view.refresh();
        if (rl.isKeyPressed(.escape)) leave = true;
        if (rl.isKeyPressed(.enter) or rl.isKeyPressed(.kp_enter)) leave = view.activate(list[view.selected]) or leave;

        const box_width = @min(width - 32, 820);
        const box_height: f32 = 140 + row_height * @as(f32, @floatFromInt(list.len)) + 84;
        const box: rl.Rectangle = .{ .x = (width - box_width) / 2, .y = @max(16, (height - box_height) / 2 - 16), .width = box_width, .height = box_height };
        rl.drawRectangleRec(box, blueprint.rgba(0x1a5596, 200));
        rl.drawRectangleLinesEx(box, 1.5, blueprint.line);
        theme.text(ui.fonts.bold, "VERSÕES", box.x + 36, box.y + 26, 22, ink);
        blueprint.rule(box.x, box.x + box.width, box.y + 60, blueprint.line);

        var line: [160:0]u8 = undefined;
        const current = view.currentTag();
        defer if (current.owned) std.heap.page_allocator.free(current.tag);
        const in_use = if (current.owned)
            widgets.format(&line, "em uso: {s}", .{current.tag})
        else
            widgets.format(&line, "em uso: a do instalador ({s})", .{build_info.nome});
        theme.text(ui.fonts.regular, in_use, box.x + 36, box.y + 72, 16, ink);

        // o canal: as duas opções, a escolhida em destaque; clique ou Tab troca
        const channel_y = box.y + 100;
        theme.text(font, "CANAL", box.x + 36, channel_y, 14, muted);
        var x = box.x + 36 + theme.textWidth(font, "CANAL", 14) + 18;
        inline for (.{ updater.Channel.oficial, updater.Channel.beta }) |option| {
            const label = widgets.format(&line, " {s} ", .{@tagName(option)});
            const label_width = theme.textWidth(font, label, 16);
            const area: rl.Rectangle = .{ .x = x - 2, .y = channel_y - 3, .width = label_width + 4, .height = 22 };
            if (view.channel == option) rl.drawRectangleRec(area, ink) else rl.drawRectangleLinesEx(area, 1, blueprint.faint);
            theme.text(font, label, x, channel_y, 16, if (view.channel == option) blueprint.ground() else muted);
            if (ui.clickedIn(area) and view.channel != option) view.switchChannel();
            x += label_width + 12;
        }
        theme.text(font, "Tab troca", x + 6, channel_y + 1, 13, muted);

        var y = box.y + 140;
        for (list, 0..) |row, k| {
            const area: rl.Rectangle = .{ .x = box.x + 36, .y = y, .width = box.width - 72, .height = row_height };
            if (ui.hovering(area) and (rl.getMouseDelta().x != 0 or rl.getMouseDelta().y != 0)) view.selected = k;
            const active = k == view.selected;
            if (active) {
                rl.drawRectangleRec(area, blueprint.chosen);
                rl.drawRectangleRec(.{ .x = area.x, .y = area.y, .width = 3, .height = area.height }, ink);
            }
            blueprint.rule(area.x, area.x + area.width, area.y + area.height, blueprint.faint);
            const color = if (active) ink else muted;
            const marker: []const u8 = "";
            const text_y = area.y + (row_height - font_size) / 2;
            switch (row.kind) {
                .back => theme.text(font, widgets.format(&line, "{s}voltar ao menu", .{marker}), area.x + 10, text_y, font_size, color),
                .bundled, .release => {
                    const name = if (row.kind == .bundled) widgets.format(&line, "{s}a do instalador ({s})", .{ marker, build_info.nome }) else widgets.format(&line, "{s}{s}", .{ marker, row.tag });
                    theme.text(font, name, area.x + 10, text_y, font_size, color);
                    if (row.kind == .release) theme.text(font, if (row.beta) "beta" else "oficial", area.x + area.width * 0.52, text_y, font_size, if (row.beta) warning else color);
                    const state = view.rowState(row, current);
                    theme.text(font, state, area.x + area.width * 0.70, text_y, font_size, color);
                },
            }
            if (ui.clickedIn(area)) {
                view.selected = k;
                leave = view.activate(row) or leave;
            }
            y += row_height;
        }

        // o andamento do download, a mensagem e as teclas
        if (view.install_job.running()) {
            const received = view.progress.received.load(.acquire);
            const total = view.progress.total.load(.acquire);
            const status = if (total > 0)
                widgets.format(&line, "baixando {s}: {d:.1} de {d:.1} MiB", .{ view.installing.?.tag, mib(received), mib(total) })
            else
                widgets.format(&line, "baixando {s}: {d:.1} MiB", .{ view.installing.?.tag, mib(received) });
            theme.text(font, status, box.x + 36, y + 16, 14, ink);
        } else theme.text(font, std.mem.sliceTo(&view.message, 0), box.x + 36, y + 16, 14, muted);
        const build = widgets.format(&line, "tela inicial {s} · fontes {s}", .{ build_info.nome, build_info.fontes_sha256[0..12] });
        theme.text(font, build, box.x + 36, y + 40, 13, muted);
        const footer = "setas: escolher    Enter: usar ou baixar    Tab: canal    F5: procurar    Esc: voltar";
        centered(font, footer, .{ .x = 0, .y = 0, .width = width, .height = height }, box.y + box.height + 14, 14, muted);
        return leave;
    }

    /// o estado de uma linha: em uso, baixada ou a baixar
    fn rowState(view: *View, row: Row, current: Current) [:0]const u8 {
        if (view.installing) |release| if (std.mem.eql(u8, release.tag, row.tag)) return "baixando...";
        if (row.kind == .bundled) return if (current.owned) "instalada" else "em uso";
        if (current.owned and std.mem.eql(u8, current.tag, row.tag)) return "em uso";
        if (std.mem.eql(u8, row.tag, build_info.tag)) return if (current.owned) "= a do instalador" else "em uso";
        if (view.store) |store| if (store.isInstalled(std.heap.page_allocator, view.io, row.tag)) return "baixada";
        return "baixar";
    }
};

/// o erro do download em palavras
fn describe(err: anyerror) []const u8 {
    return switch (err) {
        error.ChecksumNaoBate => "o SHA-256 não bate com o publicado",
        error.ManifestoNaoBate => "um arquivo não bate com o manifesto",
        error.ChecksumInvalido => "o arquivo .sha256 publicado não é válido",
        error.RespostaRuim => "o servidor não entregou o arquivo",
        error.ArquivoGrandeDemais => "o arquivo passa do tamanho máximo",
        else => @errorName(err),
    };
}

fn mib(bytes: u64) f64 {
    return @as(f64, @floatFromInt(bytes)) / (1 << 20);
}

/// texto centrado na largura de `area`, na altura `y`
fn centered(font: rl.Font, text: [:0]const u8, area: rl.Rectangle, y: f32, size: f32, color: rl.Color) void {
    const text_width = theme.textWidth(font, text, size);
    theme.text(font, text, area.x + (area.width - text_width) / 2, y, size, color);
}
