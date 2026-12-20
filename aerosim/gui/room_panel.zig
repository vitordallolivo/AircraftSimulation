//! A janela "Sala…" do aerosim e os popups da sala. A janela abre ou acha uma sala na rede local, mostra quem está
//! nela e leva à lista "a transmitir"; os popups (`ui/popup.zig`) são o pedido de entrada, o aviso de versão diferente,
//! a recusa, a revisão do que vai ser transmitido (antes → depois) e o histórico. Quem decide o que fazer com cada
//! resposta é a tela (`screen.zig`); aqui só se desenha e se monta o texto.
//!
//! No navegador a página só entra numa sala: a aberta pelo aerosim instalado que serviu a página (o endereço traz
//! `#sala=<nome>`). Sem isso (o site publicado), a tela nem mostra o botão.
const std = @import("std");
const builtin = @import("builtin");
const rl = @import("raylib");
const rg = @import("raygui");
const ui_kit = @import("ui");
const core = @import("aerosim");
const build_info = @import("build_info");

const theme = ui_kit.theme;
const widgets = ui_kit.widgets;
const popup = ui_kit.popup;
const room = core.room;

/// a sala existe nos dois: no PC abre, acha e entra; no navegador só entra (`in_page`)
pub const available = true;
/// verdadeiro na página do navegador
pub const in_page = room.browser.in_page;

/// o que o aerosim oferece numa sala e sabe usar na dos outros: o estado do avião
pub const services: room.Services = .initOne(.aircraft_state);
/// uma sala achada na rede
pub const FoundRoom = room.lan.FoundRoom;

/// a sessão da sala: no PC a da rede local, na página a do WebSocket de volta ao mestre que a serviu
pub const Session = if (in_page) room.browser.PageSession else room.Session;

/// (página) o nome da sala no endereço da página (`#sala=<nome>`); nulo no PC ou no site publicado
pub fn pageRoomName(buffer: []u8) ?[]const u8 {
    if (comptime !in_page) return null;
    return room.browser.PageSession.roomNameFromPage(buffer);
}

/// a página do aerosim que o mestre serve ao navegador
pub const page = "aerosim.html";

/// os `tag`s dos popups, para a tela saber a que pergunta uma resposta pertence
pub const Tag = struct {
    /// o pedido de entrada de um participante: `join + número dele`
    pub const join: u32 = 1000;
    /// "Transmitir mudanças": voltar, descartar tudo ou transmitir
    pub const review: u32 = 1;
    /// avisos que só se lê (versão diferente, recusa)
    pub const notice: u32 = 2;
    /// o histórico
    pub const history: u32 = 3;
    /// um arquivo recebido: Ignorar ou Abrir
    pub const file: u32 = 4;
};

/// os botões do popup de revisão, na ordem em que aparecem
pub const Review = struct {
    pub const back: u8 = 0;
    pub const discard: u8 = 1;
    pub const transmit: u8 = 2;
};

/// o que a janela pede à tela
pub const Action = union(enum) {
    /// abrir uma sala com o nome e a senha digitados
    open_room,
    /// entrar na sala `index` da lista das achadas
    join: usize,
    /// (página) entrar na sala do endereço da página
    join_page,
    /// mandar o avião aberto (o `.aero` inteiro) a todos da sala
    send_aircraft,
    /// sair da sala
    leave,
    /// abrir o popup com o que vai ser transmitido
    review,
    /// abrir o popup do histórico
    history,
    /// fechar a janela
    close,
};

const Field = enum { none, name, password, room_name };

/// a janela "Sala…"
pub const Panel = struct {
    open: bool = false,
    name: [32:0]u8 = nameFrom("Eu"),
    password: [32:0]u8 = [_:0]u8{0} ** 32,
    room_name: [48:0]u8 = nameFrom48("Projeto"),
    focus: Field = .none,
    /// a mensagem da última ação (erro ao abrir a sala, por exemplo)
    note: [160:0]u8 = [_:0]u8{0} ** 160,
    /// a sessão da sala desta janela (a da tela que a abriu); criada na primeira vez que se abre ou procura uma sala,
    /// fora da pilha (as filas das conexões são grandes)
    session_memory: ?*Session = null,

    /// a sessão, criando na primeira vez; nula se faltou memória
    pub fn session(panel: *Panel) ?*Session {
        if (panel.session_memory == null) {
            const created = std.heap.page_allocator.create(Session) catch return null;
            created.* = .{};
            panel.session_memory = created;
        }
        return panel.session_memory;
    }

    /// a sessão, se já existe (nada de sala antes disso)
    pub fn live(panel: *const Panel) ?*Session {
        return panel.session_memory;
    }

    /// em que pé está a sessão (a página "conectando" conta como entrando)
    pub fn status(panel: *const Panel) room.session.Status {
        const current = panel.live() orelse return .idle;
        if (comptime in_page) return switch (current.status) {
            .idle => .idle,
            .connecting, .joining => .joining,
            .joined => .joined,
        };
        return current.status;
    }

    /// a sala está aberta ou entrada (a edição vai para a lista "a transmitir")
    pub fn active(panel: *const Panel) bool {
        const now = panel.status();
        return now == .hosting or now == .joined;
    }

    fn nameFrom(text: []const u8) [32:0]u8 {
        var buffer: [32:0]u8 = [_:0]u8{0} ** 32;
        @memcpy(buffer[0..text.len], text);
        return buffer;
    }

    fn nameFrom48(text: []const u8) [48:0]u8 {
        var buffer: [48:0]u8 = [_:0]u8{0} ** 48;
        @memcpy(buffer[0..text.len], text);
        return buffer;
    }

    /// guarda uma mensagem na janela
    pub fn say(panel: *Panel, comptime format: []const u8, args: anytype) void {
        _ = std.fmt.bufPrintZ(&panel.note, format, args) catch {};
    }

    /// as salas achadas que o aerosim sabe usar (as que oferecem o estado do avião), na ordem em que a lista mostra
    pub fn rooms(panel: *const Panel, buffer: []room.lan.FoundRoom) []room.lan.FoundRoom {
        const current = panel.live() orelse return buffer[0..0];
        return current.finder.serving(services, buffer);
    }

    /// quem você é na sala, com o que o build sabe deste programa
    pub fn identity(panel: *const Panel) room.Identity {
        var sources: [32]u8 = undefined;
        if (std.fmt.hexToBytes(&sources, build_info.fontes_sha256)) |_| {} else |_| @memset(&sources, 0);
        return .{
            .name = std.mem.sliceTo(&panel.name, 0),
            .program = "aerosim",
            .version = build_info.versao,
            .sources = sources,
            .services = services,
        };
    }

    /// desenha a janela por cima de `whole`; devolve o que a pessoa pediu
    pub fn draw(panel: *Panel, ui: *widgets.Ui, whole: rl.Rectangle) ?Action {
        if (!available or !panel.open) return null;
        if (rl.isKeyPressed(.escape) and panel.focus == .none) return panel.finish();
        rl.drawRectangleRec(whole, .{ .r = 20, .g = 30, .b = 50, .a = 90 });
        const width = @min(@as(f32, 640), whole.width - 24);
        const box: rl.Rectangle = .{ .x = whole.x + (whole.width - width) / 2, .y = whole.y + @max(24, (whole.height - 580) / 4), .width = width, .height = @min(@as(f32, 580), whole.height - 24) };
        const inner = widgets.card(ui, box, "Sala");
        var action: ?Action = null;
        var y = inner.y + 6;

        // quem sou e a senha
        theme.text(ui.fonts.regular, "Seu nome", inner.x + 10, y + 6, 14, theme.colors.label);
        panel.field(ui, .name, .{ .x = inner.x + 92, .y = y, .width = 170, .height = 28 }, &panel.name);
        theme.text(ui.fonts.regular, "Senha da sala", inner.x + 282, y + 6, 14, theme.colors.label);
        panel.field(ui, .password, .{ .x = inner.x + 388, .y = y, .width = inner.width - 398, .height = 28 }, &panel.password);
        y += 40;

        const state = panel.status();
        if (state == .idle and in_page) {
            var name_buffer: [96]u8 = undefined;
            var line: [160]u8 = undefined;
            const name = pageRoomName(&name_buffer) orelse "";
            theme.text(ui.fonts.bold, widgets.format(&line, "Sala «{s}»", .{name}), inner.x + 10, y + 6, 15, theme.colors.accent);
            if (widgets.primaryButton(ui, .{ .x = inner.x + inner.width - 130, .y = y - 2, .width = 120, .height = 32 }, "Entrar", name.len > 0)) action = .join_page;
            y += 46;
        } else if (state == .idle) {
            if (comptime !in_page) panel.drawFinder(ui, inner, y, &action);
        } else {
            _ = panel.drawInRoom(ui, inner, y, state, &action);
        }
        theme.text(ui.fonts.regular, std.mem.sliceTo(&panel.note, 0), inner.x + 10, box.y + box.height - 84, 13, theme.colors.muted);
        if (widgets.primaryButton(ui, .{ .x = box.x + box.width - 140, .y = box.y + box.height - 46, .width = 120, .height = 32 }, "Fechar", true)) action = panel.finish();
        ui.click_taken = true;
        ui.wheel = 0;
        return action;
    }

    /// (PC) sem sala: o nome para abrir uma e a lista das salas anunciadas na rede
    fn drawFinder(panel: *Panel, ui: *widgets.Ui, inner: rl.Rectangle, top: f32, action: *?Action) void {
        var y = top;
        {
            theme.text(ui.fonts.regular, "Nome da sala", inner.x + 10, y + 6, 14, theme.colors.label);
            panel.field(ui, .room_name, .{ .x = inner.x + 110, .y = y, .width = inner.width - 250, .height = 28 }, &panel.room_name);
            if (widgets.primaryButton(ui, .{ .x = inner.x + inner.width - 130, .y = y - 2, .width = 120, .height = 32 }, "Abrir sala", true)) action.* = .open_room;
            y += 46;
            theme.text(ui.fonts.bold, "Salas na rede local", inner.x + 10, y, 14, theme.colors.accent);
            y += 26;
            var found_buffer: [16]room.lan.FoundRoom = undefined;
            const found = panel.rooms(&found_buffer);
            const own_sources = panel.identity().sources;
            if (found.len == 0) theme.text(ui.fonts.regular, "nenhuma sala anunciada por enquanto", inner.x + 10, y, 14, theme.colors.muted);
            for (found[0..@min(found.len, 6)], 0..) |item, index| {
                var line: [200]u8 = undefined;
                const text = widgets.format(&line, "{s} · de {s} · {s} {s}", .{ item.room_name.slice(), item.host_name.slice(), item.program.slice(), item.version.slice() });
                theme.text(ui.fonts.regular, text, inner.x + 10, y + 6, 14, theme.colors.ink);
                // o mesmo teste da entrada: os fontes do build (dois builds de desenvolvimento da mesma versão diferem)
                if (!item.sameCode(own_sources))
                    theme.text(ui.fonts.regular, "código diferente", inner.x + inner.width - 270, y + 6, 13, theme.colors.warning);
                if (ui_kit.dialogs.button(ui, .{ .x = inner.x + inner.width - 130, .y = y, .width = 120, .height = 28 }, "Entrar")) action.* = .{ .join = index };
                y += 34;
            }
        }
    }

    /// a sala aberta ou entrada: quem está, o endereço para o navegador (no mestre), a lista "a transmitir" e o avião
    fn drawInRoom(panel: *Panel, ui: *widgets.Ui, inner: rl.Rectangle, top: f32, state: room.session.Status, action: *?Action) f32 {
        var y = top;
        const current = panel.live() orelse return y;
        // (página) o WebSocket ainda abrindo: a sala ainda não foi preparada
        if (!current.room_ready) {
            theme.text(ui.fonts.bold, "Entrando na sala…", inner.x + 10, y, 15, theme.colors.accent);
            if (ui_kit.dialogs.button(ui, .{ .x = inner.x + 10, .y = y + 40, .width = 150, .height = 32 }, "Sair da sala")) action.* = .leave;
            return y + 80;
        }
        const r = &current.room;
        var line: [200]u8 = undefined;
        const headline = switch (state) {
            .hosting => widgets.format(&line, "Sala «{s}»: você é o mestre", .{r.name.slice()}),
            .joining => widgets.format(&line, "Entrando na sala «{s}»… (o mestre precisa aceitar)", .{r.name.slice()}),
            else => widgets.format(&line, "Você está na sala «{s}»", .{r.name.slice()}),
        };
        theme.text(ui.fonts.bold, headline, inner.x + 10, y, 15, theme.colors.accent);
        y += 26;
        // no mestre: o endereço para entrar pelo navegador, e o QR dele à direita para a câmera do celular
        var qr_bottom: f32 = 0;
        if (comptime !in_page) if (state == .hosting) {
            var address: [200]u8 = undefined;
            if (current.pageAddress(&address, current.finder.list(), page, false)) |link| {
                theme.text(ui.fonts.regular, link, inner.x + 10, y, 13, theme.colors.ink);
                y += 22;
            }
            var encoded: [200]u8 = undefined;
            if (current.pageAddress(&encoded, current.finder.list(), page, true)) |link| if (!std.mem.startsWith(u8, link, "http://<")) {
                qr_bottom = y + widgets.qrCode(link, inner.x + inner.width - 4 * 45 - 10, y, 4);
            };
        };
        theme.text(ui.fonts.bold, "Quem está", inner.x + 10, y, 14, theme.colors.label);
        y += 24;
        var shown: usize = 0;
        for (r.members, 0..) |member, member_id| {
            if (member.state != .accepted or shown == 7) continue;
            var who: [120]u8 = undefined;
            const mark: []const u8 = if (member_id == 0) " (mestre)" else if (member_id == r.self_id and r.role == .guest) " (você)" else "";
            theme.text(ui.fonts.regular, widgets.format(&who, "{s}{s} · {s}", .{ member.name.slice(), mark, member.program.slice() }), inner.x + 20, y, 14, theme.colors.ink);
            y += 22;
            shown += 1;
        }
        const in_room = state == .hosting or state == .joined;
        y = @max(@max(y + 8, inner.y + 230), qr_bottom + 8);
        var count: [96]u8 = undefined;
        const pending = r.pending.count;
        theme.text(ui.fonts.regular, widgets.format(&count, "mudanças a transmitir: {d}", .{pending}), inner.x + 10, y + 6, 14, if (pending > 0) theme.colors.warning else theme.colors.muted);
        if (widgets.primaryButton(ui, .{ .x = inner.x + inner.width - 330, .y = y, .width = 200, .height = 32 }, "Ver e transmitir…", pending > 0 and in_room)) action.* = .review;
        if (ui_kit.dialogs.button(ui, .{ .x = inner.x + inner.width - 120, .y = y, .width = 110, .height = 32 }, "Histórico")) action.* = .history;
        y += 44;
        if (ui_kit.dialogs.button(ui, .{ .x = inner.x + 10, .y = y, .width = 150, .height = 32 }, "Sair da sala")) action.* = .leave;
        if (widgets.primaryButton(ui, .{ .x = inner.x + 170, .y = y, .width = 170, .height = 32 }, "Enviar avião", in_room)) action.* = .send_aircraft;
        return y + 40;
    }

    fn finish(panel: *Panel) Action {
        panel.open = false;
        panel.focus = .none;
        return .close;
    }

    /// um campo de texto: o clique nele dá o foco, e o clique fora tira
    fn field(panel: *Panel, ui: *widgets.Ui, which: Field, rect: rl.Rectangle, buffer: anytype) void {
        if (ui.clicked and !ui.click_taken) {
            if (ui.hovering(rect)) panel.focus = which else if (panel.focus == which) panel.focus = .none;
        }
        _ = rg.textBox(rect, buffer, panel.focus == which);
    }
};

/// o texto de um valor como a tela mostra, num buffer
fn valueText(value: room.Value, buffer: []u8) []const u8 {
    var writer: std.Io.Writer = .fixed(buffer);
    room.changes.formatValue(value, &writer) catch {};
    return writer.buffered();
}

/// o popup de revisão: cada linha da lista "a transmitir" como "elemento · campo: antes → depois", em conflito se for
pub fn reviewPopup(pending: *const room.changes.Pending, border: room.Border) popup.Popup {
    var result = popup.Popup.init(.question, "Transmitir mudanças", Tag.review);
    var label_buffer: [128]u8 = undefined;
    var before_buffer: [48]u8 = undefined;
    var after_buffer: [48]u8 = undefined;
    for (pending.slice()) |line| {
        const change = &line.change;
        switch (change.action) {
            .set => {
                const description = border.describe(change.kind.slice(), change.field.slice());
                const label = std.fmt.bufPrint(&label_buffer, "{s} · {s}", .{ change.element.slice(), description.label }) catch change.element.slice();
                var after_text = valueText(change.after, &after_buffer);
                if (description.unit.len > 0 and after_text.len + description.unit.len + 1 <= after_buffer.len) {
                    after_text = std.fmt.bufPrint(&after_buffer, "{s} {s}", .{ after_text, description.unit }) catch after_text;
                }
                result.addChange(label, valueText(change.before, &before_buffer), after_text, line.conflict);
            },
            .create => result.addChange(change.element.slice(), "—", "novo", false),
            .delete => result.addChange(change.element.slice(), "existia", "apagado", false),
            .rename => result.addChange(change.element.slice(), valueText(change.before, &before_buffer), valueText(change.after, &after_buffer), false),
        }
    }
    result.addButton("Voltar");
    result.addButton("Descartar tudo");
    result.addButton("Transmitir");
    return result;
}

/// o popup do histórico: quem mudou o quê, da mais nova para a mais velha
pub fn historyPopup(history: *const room.changes.History, members: []const room.Member, border: room.Border) popup.Popup {
    var result = popup.Popup.init(.info, "Histórico da sala", Tag.history);
    var label_buffer: [128]u8 = undefined;
    var before_buffer: [48]u8 = undefined;
    var after_buffer: [48]u8 = undefined;
    var index = history.len();
    var shown: usize = 0;
    while (index > 0 and shown < popup.max_lines - 1) : (shown += 1) {
        index -= 1;
        const line = history.at(index);
        const change = &line.change;
        const author = if (line.author < members.len and members[line.author].state == .accepted) members[line.author].name.slice() else "alguém";
        const description = border.describe(change.kind.slice(), change.field.slice());
        const label = std.fmt.bufPrint(&label_buffer, "#{d} {s}: {s} · {s}", .{ line.order, author, change.element.slice(), if (change.action == .set) description.label else @tagName(change.action) }) catch author;
        if (change.action == .set) {
            result.addChange(label, valueText(change.before, &before_buffer), valueText(change.after, &after_buffer), false);
        } else result.addChange(label, "", "", false);
    }
    if (history.len() == 0) result.addText("ainda não houve nenhuma mudança nesta sala");
    result.addButton("Fechar");
    return result;
}

/// o pedido de entrada de `name` (do programa `program`): Recusar ou Aceitar
pub fn joinPopup(member_id: u16, name: []const u8, program: []const u8) popup.Popup {
    var result = popup.Popup.init(.question, "Alguém quer entrar na sala", Tag.join + member_id);
    var line: [160]u8 = undefined;
    result.addText(std.fmt.bufPrint(&line, "{s} ({s}) pediu para entrar.", .{ name, program }) catch name);
    result.addText("Quem entra recebe o avião aberto e as variantes.");
    result.addButton("Recusar");
    result.addButton("Aceitar");
    return result;
}

/// o aviso de versão diferente. No mestre (`host_side`), `refusal` é de quem tentou entrar; no participante, é do mestre
pub fn versionPopup(refusal: *const room.Refusal, host_side: bool) popup.Popup {
    var result = popup.Popup.init(.warning, "Versões diferentes", Tag.notice);
    var line: [200]u8 = undefined;
    const own_hash = build_info.fontes_sha256[0..6];
    const other_hash = std.fmt.bytesToHex(refusal.sources[0..3].*, .lower);
    if (host_side) {
        result.addText(std.fmt.bufPrint(&line, "{s} tentou entrar com a versão {s} ({s}).", .{ refusal.name.slice(), refusal.version.slice(), &other_hash }) catch "versão diferente");
        result.addText(std.fmt.bufPrint(&line, "A sua sala está na {s} ({s}).", .{ build_info.versao, own_hash }) catch "");
        result.addText("Quem está em outra versão não entra: o formato dos dados pode ter mudado.");
    } else {
        result.addText(std.fmt.bufPrint(&line, "Você está na versão {s} ({s}); a sala de {s} está na {s} ({s}).", .{ build_info.versao, own_hash, refusal.name.slice(), refusal.version.slice(), &other_hash }) catch "versão diferente");
        result.addText("Na tela inicial, em Versões, dá para baixar a mesma versão e tentar de novo.");
    }
    result.addButton("OK");
    return result;
}

/// um arquivo chegou pela sala: Ignorar ou Abrir
pub fn filePopup(author: []const u8, name: []const u8) popup.Popup {
    var result = popup.Popup.init(.question, "Avião recebido", Tag.file);
    var line: [200]u8 = undefined;
    result.addText(std.fmt.bufPrint(&line, "{s} mandou {s}.", .{ author, name }) catch name);
    result.addButton("Ignorar");
    result.addButton("Abrir");
    return result;
}

/// o aviso de uma recusa que não foi de versão
pub fn refusedPopup(reason: room.RefuseReason) popup.Popup {
    var result = popup.Popup.init(.warning, "Não entrou na sala", Tag.notice);
    result.addText(switch (reason) {
        .password => "A senha da sala não confere.",
        .full => "A sala está cheia.",
        .host => "O mestre não deixou você entrar.",
        .version => "A sala está em outra versão.",
        .service => "A sala é de outro programa: ela não oferece nada que o aerosim use.",
        .blocked => "Muitas senhas erradas deste computador. Espere um pouco e tente de novo.",
    });
    result.addButton("OK");
    return result;
}

test "o popup de revisão mostra antes → depois, o conflito e os três botões" {
    const border = room.border;
    var table: border.SimpleTable(4, 8) = .{};
    var pending: room.changes.Pending = .{};
    try pending.add(try room.Change.set("avião", "Asa B", "surfaces[0].span", .{ .number = 1.5 }, .{ .number = 1.62 }));
    try pending.add(try room.Change.set("avião", "Asa B", "mass", .{ .integer = 2 }, .{ .integer = 3 }));
    const incoming = try room.Change.set("avião", "Asa B", "mass", .{ .integer = 2 }, .{ .integer = 4 });
    try std.testing.expect(pending.markConflict(&incoming));

    const result = reviewPopup(&pending, table.border());
    try std.testing.expectEqual(@as(usize, 2), result.line_count);
    try std.testing.expectEqual(@as(usize, 3), result.button_count);
    try std.testing.expectEqualStrings("Asa B · surfaces[0].span", std.mem.sliceTo(&result.lines[0].label, 0));
    try std.testing.expectEqualStrings("1,5", std.mem.sliceTo(&result.lines[0].before, 0));
    try std.testing.expectEqualStrings("1,62", std.mem.sliceTo(&result.lines[0].after, 0));
    try std.testing.expectEqual(popup.LineKind.change, result.lines[0].kind);
    try std.testing.expectEqual(popup.LineKind.conflict, result.lines[1].kind);
    try std.testing.expectEqualStrings("4", std.mem.sliceTo(&result.lines[1].before, 0)); // o "antes" já é o valor da sala
}

test "versão diferente: o texto diz as duas versões, nos dois lados" {
    var refusal: room.Refusal = .{ .reason = .version, .sources = @splat(0xab) };
    refusal.name = try .from("Ana");
    refusal.version = try .from("0.0.1");
    const host_side = versionPopup(&refusal, true);
    try std.testing.expect(std.mem.indexOf(u8, std.mem.sliceTo(&host_side.lines[0].label, 0), "Ana tentou entrar com a versão 0.0.1 (ababab)") != null);
    const guest_side = versionPopup(&refusal, false);
    try std.testing.expect(std.mem.indexOf(u8, std.mem.sliceTo(&guest_side.lines[0].label, 0), "0.0.1") != null);
    try std.testing.expectEqual(Tag.notice, guest_side.tag);
    const join = joinPopup(3, "Ana", "aerosim");
    try std.testing.expectEqual(Tag.join + 3, join.tag);
    try std.testing.expectEqual(@as(usize, 2), join.button_count);
}
