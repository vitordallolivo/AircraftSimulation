//! A sala vista da página no navegador: o canal é o WebSocket que a própria página abre de volta para o mestre que a
//! serviu (`ws://<mesmo endereço>/sala`, ver `web.zig`). Só participante: quem abre a sala é sempre o app instalado.
//!
//! O WebSocket mora no JavaScript da página (`Module.sala*`, em `gui/web/shell.html`). O Zig não recebe
//! chamadas de volta: a cada quadro, `poll` pergunta se chegou mensagem, e a página copia os bytes direto na
//! memória do wasm (HEAPU8) no endereço que o Zig passou. Mandar é o mesmo caminho ao contrário. Assim não há
//! thread nenhuma, e a sala só é mexida pela thread do programa, como no app.
//!
//! O nome da sala vem no endereço da página (`#sala=<nome>`, o que o QR do mestre leva), porque a senha é resumida
//! junto com ele.
const std = @import("std");
const builtin = @import("builtin");
const packet = @import("packet.zig");
const room_module = @import("room.zig");

const Room = room_module.Room;

/// verdadeiro na página (wasm32-emscripten); fora dela tudo aqui responde "sem canal"
pub const in_page = builtin.os.tag == .emscripten;

/// em que pé está a sessão da página
pub const Status = enum { idle, connecting, joining, joined };

/// a sala da página: o WebSocket, a sala e o quadro de chegada (grande: guardar numa variável estática)
pub const PageSession = struct {
    room: Room = undefined,
    room_ready: bool = false,
    status: Status = .idle,
    border: ?room_module.Border = null,
    password: [64]u8 = undefined,
    password_length: usize = 0,
    identity: room_module.Identity = undefined,
    room_name: room_module.Name = .{},
    frame: [packet.max_frame]u8 = undefined,

    pub const Error = room_module.Error || error{
        /// fora da página não existe o WebSocket do mestre
        NotInPage,
        /// a sessão já está numa sala
        Busy,
        /// a senha passou do tamanho guardado
        PasswordTooLong,
    };

    /// o transporte da sala: só a conexão 0, o mestre
    pub fn transport(session: *PageSession) room_module.Transport {
        return .{ .context = session, .vtable = &.{ .send = send, .close = closeTransport } };
    }

    /// o nome da sala no endereço da página (`#sala=<nome>`), copiado em `out`; nulo se não há
    pub fn roomNameFromPage(out: []u8) ?[]const u8 {
        if (comptime !in_page) return null;
        const reply = std.os.emscripten.emscripten_run_script_string("Module.salaName ? Module.salaName() : ''") orelse return null;
        const name = std.mem.sliceTo(reply, 0);
        if (name.len == 0 or name.len > out.len) return null;
        @memcpy(out[0..name.len], name);
        return out[0..name.len];
    }

    /// abre o WebSocket para o mestre que serviu a página; o pedido de entrada sai quando ele abrir (`poll`)
    pub fn join(session: *PageSession, border: room_module.Border, room_name: []const u8, password: []const u8, identity: room_module.Identity) Error!void {
        if (comptime !in_page) return error.NotInPage;
        if (session.status != .idle) return error.Busy;
        if (password.len > session.password.len) return error.PasswordTooLong;
        session.room_name = try .from(room_name);
        @memcpy(session.password[0..password.len], password);
        session.password_length = password.len;
        session.identity = identity;
        session.border = border;
        std.os.emscripten.emscripten_run_script("Module.salaOpen && Module.salaOpen()");
        session.status = .connecting;
    }

    /// (a cada quadro) manda o pedido quando o WebSocket abre, entrega à sala o que chegou e nota a queda
    pub fn poll(session: *PageSession) void {
        if (comptime !in_page) return;
        if (session.status == .idle) return;
        const state = pageState();
        if (session.status == .connecting) {
            switch (state) {
                .connecting => return,
                .open => {
                    session.room.join(session.transport(), session.border.?, session.room_name.slice(), session.password[0..session.password_length], session.identity) catch return session.close();
                    session.room_ready = true;
                    session.status = .joining;
                },
                .closed => {
                    session.status = .idle;
                    return;
                },
            }
        }
        while (session.take()) |bytes| session.room.receive(0, bytes);
        if (state == .closed) {
            session.room.disconnected(0);
            session.status = .idle;
            return;
        }
        if (session.status == .joining and session.room.joined) session.status = .joined;
    }

    /// o próximo aviso da sala; uma recusa ou a queda do mestre já fecham a sessão
    pub fn nextEvent(session: *PageSession) ?room_module.Event {
        if (!session.room_ready) return null;
        const event = session.room.nextEvent() orelse return null;
        switch (event) {
            .refused => session.close(),
            .member_left => |member_id| if (member_id == 0) session.close(),
            else => {},
        }
        return event;
    }

    /// sai da sala
    pub fn leave(session: *PageSession) void {
        if (session.status == .idle) return;
        if (session.room_ready and session.status != .connecting) session.room.leave();
        session.close();
    }

    fn close(session: *PageSession) void {
        if (comptime in_page) std.os.emscripten.emscripten_run_script("Module.salaClose && Module.salaClose()");
        session.status = .idle;
    }

    const PageState = enum { connecting, open, closed };

    fn pageState() PageState {
        const reply = std.os.emscripten.emscripten_run_script_string("Module.salaState ? Module.salaState() : 'closed'") orelse return .closed;
        return std.meta.stringToEnum(PageState, std.mem.sliceTo(reply, 0)) orelse .closed;
    }

    /// a próxima mensagem que chegou, copiada pela página em `frame`
    fn take(session: *PageSession) ?[]const u8 {
        var script: [96]u8 = undefined;
        const text = std.fmt.bufPrintZ(&script, "Module.salaTake ? Module.salaTake({d},{d}) : 0", .{ @intFromPtr(&session.frame), session.frame.len }) catch return null;
        const reply = std.os.emscripten.emscripten_run_script_int(text.ptr);
        if (reply <= 0) return null;
        return session.frame[0..@intCast(reply)];
    }

    fn send(context: *anyopaque, index: u16, bytes: []const u8) room_module.Transport.SendError!void {
        if (comptime !in_page) return error.Disconnected;
        if (index != 0) return error.Disconnected;
        _ = context;
        var script: [96]u8 = undefined;
        const text = std.fmt.bufPrintZ(&script, "Module.salaSend ? Module.salaSend({d},{d}) : 0", .{ @intFromPtr(bytes.ptr), bytes.len }) catch return error.Disconnected;
        if (std.os.emscripten.emscripten_run_script_int(text.ptr) != 1) return error.Disconnected;
    }

    fn closeTransport(context: *anyopaque, index: u16) void {
        _ = index;
        const session: *PageSession = @ptrCast(@alignCast(context));
        session.close();
    }
};

test "fora da página a sessão do navegador recusa sem quebrar" {
    var session: PageSession = .{};
    const border = @import("border.zig");
    var table: border.SimpleTable(4, 8) = .{};
    const sources: [32]u8 = @splat(0);
    try std.testing.expectError(error.NotInPage, session.join(table.border(), "Laboratório", "", .{ .name = "Ana", .program = "aeroopt", .version = "0.3.3", .sources = sources, .services = .initOne(.work_queue) }));
    session.poll();
    try std.testing.expect(session.nextEvent() == null);
    var name: [64]u8 = undefined;
    try std.testing.expect(PageSession.roomNameFromPage(&name) == null);
}
