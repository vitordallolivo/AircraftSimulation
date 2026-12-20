//! O que as janelas "Sala…" dos programas têm em comum (fix.md §9): quem você é (o nome e a senha), abrir uma sala com
//! um nome e a lista das salas da rede que o programa sabe usar, com o aviso "código diferente" (o mesmo teste da
//! entrada). O que se faz dentro da sala (o estado do avião no aerosim, a fila de contas no aeroopt) é de cada programa,
//! que desenha embaixo.
//!
//!   var lobby: room_lobby.Lobby = .init("Eu", "Projeto");
//!   y = lobby.drawWho(ui, inner, y);
//!   if (lobby.drawFinder(ui, inner, y, salas, fontes_deste_build, "Abrir sala")) |escolha| ...
const std = @import("std");
const rl = @import("raylib");
const rg = @import("raygui");
const room = @import("aerosim").room;
const theme = @import("theme.zig");
const widgets = @import("widgets.zig");
const dialogs = @import("dialogs.zig");

/// o campo de texto com o foco
pub const Field = enum { none, name, password, room_name };

/// o que a pessoa escolheu na parte comum
pub const Choice = union(enum) {
    /// abrir (criar) uma sala com o nome digitado
    open_room,
    /// entrar na sala `index` da lista mostrada
    join: usize,
};

/// as linhas da lista: quantas cabem e a altura de cada uma (pixels)
const max_rows = 6;
const row_height: f32 = 34;
const field_height: f32 = 28;

/// a parte comum de uma janela "Sala…"
pub const Lobby = struct {
    name: [32:0]u8 = @splat(0),
    password: [32:0]u8 = @splat(0),
    room_name: [48:0]u8 = @splat(0),
    focus: Field = .none,
    /// a mensagem da última ação (erro ao abrir a sala, por exemplo)
    note: [160:0]u8 = @splat(0),

    /// com o nome da pessoa e o da sala já escritos
    pub fn init(default_name: []const u8, default_room: []const u8) Lobby {
        var lobby: Lobby = .{};
        const name_length = @min(default_name.len, lobby.name.len);
        @memcpy(lobby.name[0..name_length], default_name[0..name_length]);
        const room_length = @min(default_room.len, lobby.room_name.len);
        @memcpy(lobby.room_name[0..room_length], default_room[0..room_length]);
        return lobby;
    }

    /// o nome digitado
    pub fn nameText(lobby: *const Lobby) []const u8 {
        return std.mem.sliceTo(&lobby.name, 0);
    }

    /// a senha digitada
    pub fn passwordText(lobby: *const Lobby) []const u8 {
        return std.mem.sliceTo(&lobby.password, 0);
    }

    /// o nome da sala digitado
    pub fn roomNameText(lobby: *const Lobby) []const u8 {
        return std.mem.sliceTo(&lobby.room_name, 0);
    }

    /// guarda uma mensagem na janela
    pub fn say(lobby: *Lobby, comptime format: []const u8, args: anytype) void {
        _ = std.fmt.bufPrintZ(&lobby.note, format, args) catch {};
    }

    /// apaga a mensagem
    pub fn clearNote(lobby: *Lobby) void {
        lobby.note[0] = 0;
    }

    /// algum campo está sendo digitado (o Esc fecha o campo, não a janela)
    pub fn typing(lobby: *const Lobby) bool {
        return lobby.focus != .none;
    }

    /// tira o foco dos campos (a janela fechou)
    pub fn blur(lobby: *Lobby) void {
        lobby.focus = .none;
    }

    /// o nome e a senha, numa linha; devolve onde a próxima linha começa
    pub fn drawWho(lobby: *Lobby, ui: *widgets.Ui, inner: rl.Rectangle, top: f32) f32 {
        theme.text(ui.fonts.regular, "Seu nome", inner.x + 10, top + 6, 14, theme.colors.label);
        lobby.field(ui, .name, .{ .x = inner.x + 92, .y = top, .width = 170, .height = field_height }, &lobby.name);
        theme.text(ui.fonts.regular, "Senha da sala", inner.x + 282, top + 6, 14, theme.colors.label);
        lobby.field(ui, .password, .{ .x = inner.x + 388, .y = top, .width = inner.width - 398, .height = field_height }, &lobby.password);
        return top + 40;
    }

    /// sem sala: o nome para abrir uma (o botão diz `open_label`) e a lista das salas `found` (as que o programa sabe
    /// usar, `Finder.serving`); a que tem outro código que não `own_sources` ganha o aviso antes de tentar
    pub fn drawFinder(lobby: *Lobby, ui: *widgets.Ui, inner: rl.Rectangle, top: f32, found: []const room.lan.FoundRoom, own_sources: [32]u8, open_label: [:0]const u8) ?Choice {
        var choice: ?Choice = null;
        var y = top;
        theme.text(ui.fonts.regular, "Nome da sala", inner.x + 10, y + 6, 14, theme.colors.label);
        lobby.field(ui, .room_name, .{ .x = inner.x + 110, .y = y, .width = inner.width - 250, .height = field_height }, &lobby.room_name);
        if (widgets.primaryButton(ui, .{ .x = inner.x + inner.width - 130, .y = y - 2, .width = 120, .height = 32 }, open_label, true)) choice = .open_room;
        y += 46;
        theme.text(ui.fonts.bold, "Salas na rede local", inner.x + 10, y, 14, theme.colors.accent);
        y += 26;
        if (found.len == 0) theme.text(ui.fonts.regular, "nenhuma sala anunciada por enquanto", inner.x + 10, y, 14, theme.colors.muted);
        for (found[0..@min(found.len, max_rows)], 0..) |item, index| {
            var line: [200]u8 = undefined;
            const text = widgets.format(&line, "{s} · de {s} · {s}", .{ item.room_name.slice(), item.host_name.slice(), item.version.slice() });
            theme.text(ui.fonts.regular, text, inner.x + 10, y + 6, 14, theme.colors.ink);
            // o mesmo teste da entrada: os fontes do build (dois builds de desenvolvimento da mesma versão diferem)
            if (!item.sameCode(own_sources)) theme.text(ui.fonts.regular, "código diferente", inner.x + inner.width - 270, y + 6, 13, theme.colors.warning);
            if (dialogs.button(ui, .{ .x = inner.x + inner.width - 130, .y = y, .width = 120, .height = 28 }, "Entrar")) choice = .{ .join = index };
            y += row_height;
        }
        return choice;
    }

    /// a mensagem da última ação, em (x, y)
    pub fn drawNote(lobby: *const Lobby, ui: *widgets.Ui, x: f32, y: f32) void {
        theme.text(ui.fonts.regular, std.mem.sliceTo(&lobby.note, 0), x, y, 13, theme.colors.muted);
    }

    /// um campo de texto: o clique nele dá o foco, e o clique fora tira
    pub fn field(lobby: *Lobby, ui: *widgets.Ui, which: Field, rect: rl.Rectangle, buffer: anytype) void {
        if (ui.clicked and !ui.click_taken) {
            if (ui.hovering(rect)) lobby.focus = which else if (lobby.focus == which) lobby.focus = .none;
        }
        _ = rg.textBox(rect, buffer, lobby.focus == which);
    }
};

/// a impressão dos fontes do build (o `fontes_sha256` em hexadecimal) em bytes; zeros se o texto não serve
pub fn sourcesFromHex(hex: []const u8) [32]u8 {
    var sources: [32]u8 = @splat(0);
    _ = std.fmt.hexToBytes(&sources, hex) catch return @splat(0);
    return sources;
}

test "a sala com outro código aparece com o aviso; os fontes saem do texto do build" {
    const own = sourcesFromHex("01" ** 32);
    try std.testing.expectEqual(@as(u8, 1), own[31]);
    try std.testing.expectEqual(@as(u8, 0), sourcesFromHex("zz")[0]);
    var found: room.lan.FoundRoom = .{ .address = undefined, .last_seen = undefined, .sources = own };
    try std.testing.expect(found.sameCode(own));
    found.sources[0] = 9;
    try std.testing.expect(!found.sameCode(own));
    var lobby: Lobby = .init("Ana", "Projeto");
    try std.testing.expectEqualStrings("Ana", lobby.nameText());
    lobby.say("sala {s}", .{"aberta"});
    try std.testing.expectEqualStrings("sala aberta", std.mem.sliceTo(&lobby.note, 0));
}
