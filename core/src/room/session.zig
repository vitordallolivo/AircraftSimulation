//! A borda pronta para os programas: uma sessão de sala na rede local, com tudo junto (achar salas, abrir, entrar,
//! receber). O programa guarda uma `Session` numa variável estática, entrega a sua `Border` (o que ele compartilha) e
//! chama `poll` a cada quadro da tela; o resto ele lê da sala (`session.room`: participantes, lista "a
//! transmitir", histórico, última recusa) e dos avisos (`nextEvent`).
//!
//!   abrir:  session.host(io, border, "Laboratório", "senha", identidade)   -> os outros veem a sala na lista
//!   achar:  session.find(io); ... session.finder.list()                  -> as salas anunciadas
//!   entrar: session.join(io, sala_achada, border, "senha", identidade)
//!   mexer:  programa muda o próprio estado; session.room.record(mudança); session.room.transmit()
const std = @import("std");
const room_module = @import("room.zig");
const lan_module = @import("lan.zig");

const Io = std.Io;

pub const Error = lan_module.Error || room_module.Error || error{
    /// a sessão já está numa sala
    Busy,
};

/// em que pé está a sessão
pub const Status = enum { idle, hosting, joining, joined };

/// a pasta com a página `page` do programa para o navegador: `site/` ao lado do programa (no pacote) ou `../web` (o
/// `zig build -Dtarget=wasm32-emscripten` em desenvolvimento); nula se não há
pub fn openSite(io: Io, page: []const u8) ?Io.Dir {
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const length = std.process.executableDirPath(io, &buffer) catch return null;
    for ([_][]const u8{ "site", "../web" }) |folder| {
        var path: [std.fs.max_path_bytes + 16]u8 = undefined;
        const full = std.fmt.bufPrint(&path, "{s}/{s}", .{ buffer[0..length], folder }) catch continue;
        const dir = Io.Dir.cwd().openDir(io, full, .{}) catch continue;
        if (dir.statFile(io, page, .{})) |_| return dir else |_| dir.close(io);
    }
    return null;
}

/// uma sala na rede local para um programa (grande: as filas de cada conexão)
pub const Session = struct {
    lan: lan_module.Lan = .{},
    finder: lan_module.Finder = .{},
    room: room_module.Room = undefined,
    /// `room` já foi preparada uma vez (os avisos e a última recusa continuam legíveis depois de sair)
    room_ready: bool = false,
    status: Status = .idle,

    /// começa a procurar salas anunciadas na rede (a lista fica em `finder.list()`)
    pub fn find(session: *Session, io: Io) Io.net.IpAddress.BindError!void {
        if (session.finder.socket != null) return;
        try session.finder.start(io, lan_module.announce_port);
    }

    /// abre uma sala: espera conexões na porta padrão (ou outra livre) e anuncia na rede
    pub fn host(session: *Session, io: Io, border: room_module.Border, room_name: []const u8, password: []const u8, identity: room_module.Identity) Error!void {
        if (session.status != .idle) return error.Busy;
        session.lan.listen(io, lan_module.default_port) catch |err| switch (err) {
            error.AddressInUse => try session.lan.listen(io, 0),
            else => return err,
        };
        errdefer session.lan.stop();
        var seed: [32]u8 = undefined;
        io.randomSecure(&seed) catch io.random(&seed);
        try session.room.host(session.lan.transport(), border, room_name, password, identity, seed);
        session.room_ready = true;
        try session.lan.announce(&session.room, null);
        session.status = .hosting;
    }

    /// entra numa sala achada (ou em qualquer endereço): conecta e manda o pedido; o mestre aceita ou recusa
    pub fn join(session: *Session, io: Io, found: lan_module.FoundRoom, border: room_module.Border, password: []const u8, identity: room_module.Identity) Error!void {
        if (session.status != .idle) return error.Busy;
        try session.lan.connect(io, found.address);
        errdefer session.lan.stop();
        session.room_ready = true;
        try session.room.join(session.lan.transport(), border, found.room_name.slice(), password, identity);
        session.status = .joining;
    }

    /// (a cada quadro) recebe o que chegou, atualiza a lista de salas e o estado da sessão
    pub fn poll(session: *Session) void {
        session.finder.poll();
        if (session.status == .idle) return;
        session.lan.poll(&session.room);
        if (session.status == .joining and session.room.joined) session.status = .joined;
    }

    /// o próximo aviso da sala; uma recusa ou a queda do mestre já fecham a sessão
    pub fn nextEvent(session: *Session) ?room_module.Event {
        if (!session.room_ready) return null;
        const event = session.room.nextEvent() orelse return null;
        switch (event) {
            .refused => if (session.status != .idle) session.close(),
            .member_left => |member_id| if (member_id == 0 and session.room.role == .guest and session.status != .idle) session.close(),
            else => {},
        }
        return event;
    }

    /// sai da sala (o mestre fecha a sala para todos)
    pub fn leave(session: *Session) void {
        if (session.status == .idle) return;
        session.room.leave();
        session.lan.poll(&session.room);
        session.close();
    }

    fn close(session: *Session) void {
        session.lan.stop();
        if (session.lan.site) |site| site.close(session.lan.io);
        session.lan.site = null;
        session.status = .idle;
    }

    /// (mestre) serve a página do programa (`page`, como "aerosim.html") na porta da sala, para o navegador entrar;
    /// falso se a página não está junto do programa (`openSite`)
    pub fn servePage(session: *Session, io: Io, page: []const u8) bool {
        const site = openSite(io, page) orelse return false;
        session.lan.serveSite(site);
        return true;
    }

    /// (mestre) o endereço que o navegador abre para entrar na sala: `http://<ip>:<porta>/<page>#sala=<nome>`. O IP
    /// desta máquina vem do anúncio da própria sala, que a procura também ouve (`found`); nulo se a página não está
    /// sendo servida. `encoded`: o nome da sala em %XX (o QR code), senão como se lê (a linha na janela)
    pub fn pageAddress(session: *const Session, buffer: []u8, found: []const lan_module.FoundRoom, page: []const u8, encoded: bool) ?[:0]const u8 {
        if (session.lan.site == null or session.status != .hosting) return null;
        const own = &session.room;
        // o nome vai codificado (%C3%A7...), para a câmera do celular abrir o endereço como ele é
        var name: [3 * 32]u8 = undefined;
        var name_length: usize = 0;
        for (own.name.slice()) |byte| {
            if (!encoded or std.ascii.isAlphanumeric(byte) or byte == '-' or byte == '_' or byte == '.') {
                name[name_length] = byte;
                name_length += 1;
            } else {
                _ = std.fmt.bufPrint(name[name_length..][0..3], "%{X:0>2}", .{byte}) catch return null;
                name_length += 3;
            }
        }
        for (found) |item| {
            if (item.address.getPort() != session.lan.port or !std.mem.eql(u8, item.room_name.slice(), own.name.slice())) continue;
            const bytes = switch (item.address) {
                .ip4 => |ip4| ip4.bytes,
                else => continue,
            };
            return std.fmt.bufPrintZ(buffer, "http://{d}.{d}.{d}.{d}:{d}/{s}#sala={s}", .{ bytes[0], bytes[1], bytes[2], bytes[3], session.lan.port, page, name[0..name_length] }) catch null;
        }
        return std.fmt.bufPrintZ(buffer, "http://<IP deste computador>:{d}/{s}#sala={s}", .{ session.lan.port, page, name[0..name_length] }) catch null;
    }

    /// fecha tudo (sala e procura)
    pub fn deinit(session: *Session) void {
        session.leave();
        session.finder.stop();
    }
};
