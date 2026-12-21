//! A página do Time (histórias, cronograma, equipe e reuniões) no navegador, servida pelo próprio programa num
//! endereço só deste PC (`http://127.0.0.1:<porta>`). A página é o `web/time.html`, que vai dentro do programa. Ela
//! lê e grava o projeto aberto por `/api/...`, sempre com a senha de uso único que o programa põe no endereço
//! (o cabeçalho `X-Token`); outro site aberto no navegador não tem a senha e é recusado.
//!
//! O servidor roda numa thread e não mexe no projeto: cada pedido da API vai para a fila e quem responde é a tela,
//! a cada quadro (`take` e `answer`), com as mesmas funções dos botões do programa.
//!
//!     var server: TimeServer = .{};
//!     try server.start(io);                 // escolhe uma porta livre
//!     const url = server.url(&buffer, "historias");
//!     if (server.take()) |request| server.answer(200, resposta_json);
const std = @import("std");

/// a página, dentro do programa
pub const page = @embedFile("web/time.html");

/// um pedido da página para a tela responder
pub const Request = struct {
    /// `GET` ou `POST`
    method: []const u8,
    /// o caminho depois de `/api/`, como `estado` ou `historias`
    route: []const u8,
    body: []const u8,
};

const max_body = 1 << 20;

pub const TimeServer = struct {
    io: std.Io = undefined,
    listener: ?std.Io.net.Server = null,
    port: u16 = 0,
    /// a senha deste programa aberto (32 letras hexadecimais)
    token: [32]u8 = undefined,
    lock: std.Io.Mutex = .init,
    /// o pedido esperando a tela (só um por vez: a página espera a resposta)
    pending: ?Request = null,
    taken: bool = false,
    /// a resposta da tela ao pedido em `pending`
    reply_status: u16 = 0,
    reply_body: []u8 = &.{},
    replied: std.atomic.Value(bool) = .init(false),
    arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator),

    /// abre o servidor numa porta livre do 127.0.0.1 e começa a atender (uma vez só; de novo não faz nada)
    pub fn start(server: *TimeServer, io: std.Io) !void {
        if (server.listener != null) return;
        server.io = io;
        var random: [16]u8 = undefined;
        io.random(&random);
        server.token = std.fmt.bytesToHex(random, .lower);
        const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        server.listener = try address.listen(io, .{ .reuse_address = true });
        server.port = server.listener.?.socket.address.getPort();
        const thread = try std.Thread.spawn(.{}, serve, .{server});
        thread.detach();
    }

    /// o endereço da página, já com a senha e a aba (`historias`, `cronograma`, `equipe`, `reunioes`)
    pub fn url(server: *const TimeServer, buffer: []u8, tab: []const u8) []const u8 {
        return std.fmt.bufPrint(buffer, "http://127.0.0.1:{d}/?t={s}#{s}", .{ server.port, &server.token, tab }) catch "";
    }

    /// o pedido da página que espera resposta, se há um (a tela chama a cada quadro)
    pub fn take(server: *TimeServer) ?Request {
        server.lock.lockUncancelable(server.io);
        defer server.lock.unlock(server.io);
        if (server.taken) return null;
        const request = server.pending orelse return null;
        server.taken = true;
        return request;
    }

    /// responde o pedido tomado com `take`: `status` HTTP e o corpo JSON
    pub fn answer(server: *TimeServer, status: u16, body: []const u8) void {
        server.reply_body = server.arena.allocator().dupe(u8, body) catch @constCast("{\"erro\":\"sem memória\"}");
        server.reply_status = status;
        server.replied.store(true, .release);
    }

    fn serve(server: *TimeServer) void {
        var listener = &(server.listener orelse return);
        while (true) {
            const stream = listener.accept(server.io) catch continue;
            server.handle(stream) catch {};
            stream.close(server.io);
        }
    }

    fn handle(server: *TimeServer, stream: std.Io.net.Stream) !void {
        _ = server.arena.reset(.retain_capacity);
        const memory = server.arena.allocator();
        var read_buffer: [8192]u8 = undefined;
        var reader = stream.reader(server.io, &read_buffer);
        var write_buffer: [4096]u8 = undefined;
        var writer = stream.writer(server.io, &write_buffer);
        const out = &writer.interface;
        const first = std.mem.trimEnd(u8, try reader.interface.takeDelimiterExclusive('\n'), "\r");
        var parts = std.mem.tokenizeScalar(u8, first, ' ');
        const method = try memory.dupe(u8, parts.next() orelse return error.BadRequest);
        const target = try memory.dupe(u8, parts.next() orelse return error.BadRequest);
        var length: usize = 0;
        var token_ok = false;
        while (true) {
            reader.interface.toss(1); // o '\n' da linha anterior
            const line = std.mem.trimEnd(u8, try reader.interface.takeDelimiterExclusive('\n'), "\r");
            if (line.len == 0) break;
            const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
            const name = std.mem.trim(u8, line[0..colon], " ");
            const value = std.mem.trim(u8, line[colon + 1 ..], " ");
            if (std.ascii.eqlIgnoreCase(name, "content-length")) length = std.fmt.parseInt(usize, value, 10) catch 0;
            if (std.ascii.eqlIgnoreCase(name, "x-token")) token_ok = value.len == server.token.len and std.mem.eql(u8, value, &server.token);
        }
        reader.interface.toss(1);
        const path = target[0 .. std.mem.indexOfScalar(u8, target, '?') orelse target.len];
        if (std.mem.eql(u8, method, "GET") and (std.mem.eql(u8, path, "/") or std.mem.eql(u8, path, "/time.html"))) {
            return respond(out, 200, "text/html; charset=utf-8", page);
        }
        if (!std.mem.startsWith(u8, path, "/api/")) return respond(out, 404, "text/plain; charset=utf-8", "não existe");
        if (!token_ok) return respond(out, 403, "text/plain; charset=utf-8", "sem a senha deste programa");
        if (length > max_body) return respond(out, 413, "text/plain; charset=utf-8", "grande demais");
        const body = try memory.alloc(u8, length);
        try reader.interface.readSliceAll(body);
        // a tela responde no próximo quadro; a thread espera (até 60 s, por causa do git e do Google)
        server.replied.store(false, .release);
        server.lock.lockUncancelable(server.io);
        server.pending = .{ .method = method, .route = path["/api/".len..], .body = body };
        server.taken = false;
        server.lock.unlock(server.io);
        var waited: usize = 0;
        while (!server.replied.load(.acquire) and waited < 6000) : (waited += 1) {
            server.io.sleep(.fromMilliseconds(10), .awake) catch {};
        }
        server.lock.lockUncancelable(server.io);
        server.pending = null;
        server.lock.unlock(server.io);
        if (!server.replied.load(.acquire)) return respond(out, 504, "application/json", "{\"erro\":\"o programa não respondeu\"}");
        return respond(out, server.reply_status, "application/json; charset=utf-8", server.reply_body);
    }
};

fn respond(out: *std.Io.Writer, status: u16, content_type: []const u8, body: []const u8) !void {
    const reason = switch (status) {
        200 => "OK",
        403 => "Forbidden",
        404 => "Not Found",
        413 => "Payload Too Large",
        504 => "Gateway Timeout",
        else => "Error",
    };
    try out.print("HTTP/1.1 {d} {s}\r\nContent-Type: {s}\r\nContent-Length: {d}\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n", .{ status, reason, content_type, body.len });
    try out.writeAll(body);
    try out.flush();
}
