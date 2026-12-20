//! A janela "Sala…" do aeroopt, como a do aerosim: o seu nome e a senha; sem sala, criar uma (com nome) ou entrar
//! numa das salas da rede para ajudar; dentro, quem está e quantas contas faz, e sair. Quem decide o que fazer com
//! cada pedido é a tela; aqui só se desenha.
const std = @import("std");
const rl = @import("raylib");
const ui_kit = @import("ui");
const core = @import("aerosim");
const build_info = @import("build_info");
const room_work = @import("room_work.zig");

const theme = ui_kit.theme;
const widgets = ui_kit.widgets;
const rg = ui_kit.raygui;
const room = core.room;

/// o que a janela pede à tela
pub const Action = union(enum) {
    /// criar uma sala com o nome e a senha digitados
    create,
    /// entrar para ajudar na sala `index` da lista das achadas
    join: usize,
    /// (na página) ajudar a sala do app que serviu a página
    help_page,
    /// fechar a sala daqui ou sair da sala em que ajuda
    leave,
    /// fechar a janela
    close,
};

const Field = enum { none, name, password, room_name };

/// a janela "Sala…"
pub const Window = struct {
    open: bool = false,
    name: [32:0]u8 = [_:0]u8{0} ** 32,
    password: [32:0]u8 = [_:0]u8{0} ** 32,
    room_name: [48:0]u8 = textFrom("Otimização"),
    focus: Field = .none,
    /// as salas desta janela (criadas na primeira vez que ela abre); a lista das salas da rede é a da sala de quem
    /// otimiza (um `Finder` só)
    rooms_memory: ?*room_work.Rooms = null,
    /// a mensagem da última ação
    note: [160:0]u8 = [_:0]u8{0} ** 160,

    fn textFrom(text: []const u8) [48:0]u8 {
        var buffer: [48:0]u8 = [_:0]u8{0} ** 48;
        @memcpy(buffer[0..text.len], text);
        return buffer;
    }

    /// as salas, criando na primeira vez; nulas se faltou memória
    pub fn rooms(window: *Window) ?*room_work.Rooms {
        if (window.rooms_memory == null) window.rooms_memory = room_work.Rooms.create() catch null;
        return window.rooms_memory;
    }

    /// as salas, se já existem
    pub fn live(window: *const Window) ?*room_work.Rooms {
        return window.rooms_memory;
    }

    fn finder(window: *Window) ?*room.lan.Finder {
        if (comptime !room_work.available) return null;
        const current = window.live() orelse return null;
        return &current.own_room.session.finder;
    }

    /// guarda uma mensagem na janela
    pub fn say(window: *Window, comptime format: []const u8, args: anytype) void {
        _ = std.fmt.bufPrintZ(&window.note, format, args) catch {};
    }

    /// abre a janela (e começa a procurar salas)
    pub fn show(window: *Window, io: std.Io) void {
        window.open = true;
        window.note[0] = 0;
        if (comptime room_work.available) if (window.rooms()) |current| current.own_room.session.find(io) catch {};
    }

    fn finish(window: *Window) Action {
        window.open = false;
        window.focus = .none;
        if (window.finder()) |list| list.stop();
        return .close;
    }

    /// a sala achada `index` (para entrar)
    pub fn found(window: *Window, index: usize) ?room.lan.FoundRoom {
        const finder_list = window.finder() orelse return null;
        var buffer: [16]room.lan.FoundRoom = undefined;
        const list = finder_list.serving(room_work.services, &buffer);
        return if (index < list.len) list[index] else null;
    }

    /// desenha a janela por cima de `whole`; devolve o que a pessoa pediu
    pub fn draw(window: *Window, ui: *widgets.Ui, whole: rl.Rectangle) ?Action {
        if (comptime room_work.in_page) return window.drawPage(ui, whole);
        if (comptime !room_work.available) return null;
        if (!window.open) return null;
        if (rl.isKeyPressed(.escape) and window.focus == .none) return window.finish();
        const current = window.rooms() orelse return window.finish();
        const finder_list = &current.own_room.session.finder;
        finder_list.poll();
        rl.drawRectangleRec(whole, .{ .r = 20, .g = 30, .b = 50, .a = 90 });
        const width = @min(@as(f32, 640), whole.width - 24);
        const height = @min(@as(f32, 470), whole.height - 24);
        const box: rl.Rectangle = .{ .x = whole.x + (whole.width - width) / 2, .y = whole.y + @max(12, (whole.height - height) / 4), .width = width, .height = height };
        const inner = widgets.card(ui, box, "Sala");
        var action: ?Action = null;
        var y = inner.y + 6;

        const host = &current.own_room;
        const helper = &current.assistant;
        const helping = helper.status.load(.acquire) != .stopped;
        if (!host.open() and !helping) {
            // quem sou e a senha
            theme.text(ui.fonts.regular, "Seu nome", inner.x + 10, y + 6, 14, theme.colors.label);
            window.field(ui, .name, .{ .x = inner.x + 92, .y = y, .width = 170, .height = 28 }, &window.name);
            theme.text(ui.fonts.regular, "Senha da sala", inner.x + 282, y + 6, 14, theme.colors.label);
            window.field(ui, .password, .{ .x = inner.x + 388, .y = y, .width = inner.width - 398, .height = 28 }, &window.password);
            y += 40;
            theme.text(ui.fonts.regular, "Nome da sala", inner.x + 10, y + 6, 14, theme.colors.label);
            window.field(ui, .room_name, .{ .x = inner.x + 110, .y = y, .width = inner.width - 250, .height = 28 }, &window.room_name);
            if (widgets.primaryButton(ui, .{ .x = inner.x + inner.width - 130, .y = y - 2, .width = 120, .height = 32 }, "Criar sala", true)) action = .create;
            y += 46;
            theme.text(ui.fonts.bold, "Salas na rede local", inner.x + 10, y, 14, theme.colors.accent);
            y += 26;
            var found_buffer: [16]room.lan.FoundRoom = undefined;
            const list = finder_list.serving(room_work.services, &found_buffer);
            const own_sources = room_work.identity("").sources;
            var shown: usize = 0;
            for (list, 0..) |item, index| {
                if (shown == 6) break;
                var line: [200]u8 = undefined;
                const text = widgets.format(&line, "{s} · de {s} · {s}", .{ item.room_name.slice(), item.host_name.slice(), item.version.slice() });
                theme.text(ui.fonts.regular, text, inner.x + 10, y + 6, 14, theme.colors.ink);
                // o mesmo teste da entrada: os fontes do build (dois builds de desenvolvimento da mesma versão diferem)
                if (!item.sameCode(own_sources))
                    theme.text(ui.fonts.regular, "código diferente", inner.x + inner.width - 270, y + 6, 13, theme.colors.warning);
                if (ui_kit.dialogs.button(ui, .{ .x = inner.x + inner.width - 130, .y = y, .width = 120, .height = 28 }, "Entrar")) action = .{ .join = index };
                y += 34;
                shown += 1;
            }
            if (shown == 0) theme.text(ui.fonts.regular, "nenhuma sala por enquanto", inner.x + 10, y, 14, theme.colors.muted);
        } else if (host.open()) {
            const r = &host.session.room;
            var line: [200]u8 = undefined;
            theme.text(ui.fonts.bold, widgets.format(&line, "Sala «{s}»: você é o mestre", .{r.name.slice()}), inner.x + 10, y, 15, theme.colors.accent);
            y += 30;
            // o QR code do endereço da página, à direita, para o celular abrir pela câmera
            var qr_address: [200]u8 = undefined;
            if (host.pageAddress(&qr_address, finder_list.list(), true)) |link| if (!std.mem.startsWith(u8, link, "http://<")) {
                _ = widgets.qrCode(link, inner.x + inner.width - 4 * 45 - 10, y, 4);
            };
            theme.text(ui.fonts.bold, "Quem está", inner.x + 10, y, 14, theme.colors.label);
            y += 24;
            var shown: usize = 0;
            for (r.members, 0..) |member, member_id| {
                if (member.state != .accepted or shown == 8) continue;
                var who: [120]u8 = undefined;
                const text = if (member_id == 0)
                    widgets.format(&who, "{s} (mestre)", .{member.name.slice()})
                else if (host.capacity[member_id] > 0)
                    widgets.format(&who, "{s} · {d} contas de uma vez", .{ member.name.slice(), host.capacity[member_id] })
                else
                    widgets.format(&who, "{s} · esperando a rodada", .{member.name.slice()});
                theme.text(ui.fonts.regular, text, inner.x + 20, y, 14, theme.colors.ink);
                y += 22;
                shown += 1;
            }
            y += 10;
            var address: [200]u8 = undefined;
            if (host.pageAddress(&address, finder_list.list(), false)) |link| {
                theme.text(ui.fonts.bold, "Pelo navegador", inner.x + 10, y, 14, theme.colors.label);
                y += 22;
                theme.text(ui.fonts.regular, link, inner.x + 20, y, 14, theme.colors.ink);
                y += 30;
            }
            var count: [96]u8 = undefined;
            theme.text(ui.fonts.regular, widgets.format(&count, "aviões feitos pelos ajudantes: {d}", .{host.done}), inner.x + 10, y, 14, theme.colors.muted);
            y += 30;
            if (ui_kit.dialogs.button(ui, .{ .x = inner.x + 10, .y = y, .width = 150, .height = 32 }, "Fechar a sala")) action = .leave;
        } else {
            var line: [200]u8 = undefined;
            const status = helper.status.load(.acquire);
            const headline = switch (status) {
                .looking, .joining => widgets.format(&line, "Entrando na sala «{s}»…", .{helper.room_name.slice()}),
                .preparing => widgets.format(&line, "Sala «{s}»: preparando a rodada", .{helper.room_name.slice()}),
                .refused => widgets.format(&line, "A sala «{s}» recusou: {s}", .{ helper.room_name.slice(), switch (helper.refusal) {
                    .password => "senha errada",
                    .version => "outra versão do aeroopt",
                    .service => "a sala é de outro programa",
                    .full => "a sala está cheia",
                    .host => "o mestre recusou",
                    .blocked => "muitas senhas erradas; espere e tente de novo",
                } }),
                else => widgets.format(&line, "Ajudando na sala «{s}»", .{helper.room_name.slice()}),
            };
            theme.text(ui.fonts.bold, headline, inner.x + 10, y, 15, theme.colors.accent);
            y += 30;
            var count: [96]u8 = undefined;
            theme.text(ui.fonts.regular, widgets.format(&count, "aviões feitos aqui: {d}", .{helper.done.load(.monotonic)}), inner.x + 10, y, 14, theme.colors.muted);
            y += 30;
            if (ui_kit.dialogs.button(ui, .{ .x = inner.x + 10, .y = y, .width = 150, .height = 32 }, "Sair da sala")) action = .leave;
        }
        theme.text(ui.fonts.regular, std.mem.sliceTo(&window.note, 0), inner.x + 10, box.y + box.height - 84, 13, theme.colors.muted);
        if (widgets.primaryButton(ui, .{ .x = box.x + box.width - 140, .y = box.y + box.height - 46, .width = 120, .height = 32 }, "Fechar", true)) action = window.finish();
        ui.click_taken = true;
        ui.wheel = 0;
        return action;
    }

    /// a janela na página: só ajudar a sala do app que serviu a página
    fn drawPage(window: *Window, ui: *widgets.Ui, whole: rl.Rectangle) ?Action {
        if (!window.open) return null;
        if (rl.isKeyPressed(.escape) and window.focus == .none) return window.finish();
        rl.drawRectangleRec(whole, .{ .r = 20, .g = 30, .b = 50, .a = 90 });
        const width = @min(@as(f32, 640), whole.width - 24);
        const height = @min(@as(f32, 300), whole.height - 24);
        const box: rl.Rectangle = .{ .x = whole.x + (whole.width - width) / 2, .y = whole.y + @max(12, (whole.height - height) / 4), .width = width, .height = height };
        const inner = widgets.card(ui, box, "Sala");
        var action: ?Action = null;
        var y = inner.y + 6;
        const current = window.rooms() orelse return window.finish();
        const helper = &current.page_helper;
        var name_buffer: [64]u8 = undefined;
        const page_room = room_work.PageHelper.pageRoom(&name_buffer);
        var line: [200]u8 = undefined;
        if (page_room == null) {
            theme.text(ui.fonts.regular, "abra o endereço que o app mestre mostra na janela Sala", inner.x + 10, y + 6, 14, theme.colors.muted);
        } else if (helper.status == .stopped or helper.status == .refused) {
            theme.text(ui.fonts.regular, "Seu nome", inner.x + 10, y + 6, 14, theme.colors.label);
            window.field(ui, .name, .{ .x = inner.x + 92, .y = y, .width = 170, .height = 28 }, &window.name);
            theme.text(ui.fonts.regular, "Senha da sala", inner.x + 282, y + 6, 14, theme.colors.label);
            window.field(ui, .password, .{ .x = inner.x + 388, .y = y, .width = inner.width - 398, .height = 28 }, &window.password);
            y += 46;
            if (helper.status == .refused) {
                theme.text(ui.fonts.regular, widgets.format(&line, "A sala recusou: {s}", .{switch (helper.refusal) {
                    .password => "senha errada",
                    .version => "outra versão do aeroopt",
                    .service => "a sala é de outro programa",
                    .full => "a sala está cheia",
                    .host => "o mestre recusou",
                    .blocked => "muitas senhas erradas; espere e tente de novo",
                }}), inner.x + 10, y + 6, 14, theme.colors.warning);
                y += 30;
            }
            const label = widgets.format(&line, "Ajudar a sala «{s}»", .{page_room.?});
            if (widgets.primaryButton(ui, .{ .x = inner.x + 10, .y = y, .width = 260, .height = 32 }, label, true)) action = .help_page;
        } else {
            const headline = switch (helper.status) {
                .preparing => widgets.format(&line, "Sala «{s}»: preparando a rodada", .{helper.room_name.slice()}),
                .working => widgets.format(&line, "Ajudando na sala «{s}»", .{helper.room_name.slice()}),
                else => widgets.format(&line, "Entrando na sala «{s}»…", .{helper.room_name.slice()}),
            };
            theme.text(ui.fonts.bold, headline, inner.x + 10, y, 15, theme.colors.accent);
            y += 30;
            var count: [96]u8 = undefined;
            theme.text(ui.fonts.regular, widgets.format(&count, "aviões feitos aqui: {d}", .{helper.done}), inner.x + 10, y, 14, theme.colors.muted);
            y += 30;
            if (ui_kit.dialogs.button(ui, .{ .x = inner.x + 10, .y = y, .width = 150, .height = 32 }, "Sair da sala")) action = .leave;
        }
        if (widgets.primaryButton(ui, .{ .x = box.x + box.width - 140, .y = box.y + box.height - 46, .width = 120, .height = 32 }, "Fechar", true)) action = window.finish();
        ui.click_taken = true;
        ui.wheel = 0;
        return action;
    }

    /// um campo de texto: o clique nele dá o foco, e o clique fora tira
    fn field(window: *Window, ui: *widgets.Ui, which: Field, rect: rl.Rectangle, buffer: anytype) void {
        if (ui.clicked and !ui.click_taken) {
            if (ui.hovering(rect)) window.focus = which else if (window.focus == which) window.focus = .none;
        }
        _ = rg.textBox(rect, buffer, window.focus == which);
    }
};
