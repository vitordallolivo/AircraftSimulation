//! O canal da rede local (app instalado): o mestre anuncia a sala por UDP e espera conexões TCP; quem entra acha a
//! sala na lista (`Finder`) e conecta. Só a biblioteca padrão do Zig, sem servidor de fora.
//!
//! Cada conexão tem uma thread que só lê: ela confere o cabeçalho de cada pacote (tamanho máximo antes de ler o
//! conteúdo) e põe o pacote inteiro numa fila de memória fixa. O programa chama `poll` no laço dele (a cada quadro
//! da tela), e é ali, na thread do programa, que a sala recebe os pacotes; assim a sala nunca é mexida por duas
//! threads. Mandar é direto, da thread do programa.
//!
//! Na mesma porta, o mestre atende o navegador (`web.zig`): uma conexão que começa com "GET " recebe os arquivos da
//! pasta do site (`serveSite`) ou, em `/sala`, vira um WebSocket que leva os mesmos pacotes, um por mensagem.
//!
//! Não compila para o navegador (lá o canal é o WebSocket da página servida pelo mestre).
const std = @import("std");
const packet = @import("packet.zig");
const web = @import("web.zig");
const room_module = @import("room.zig");

const Io = std.Io;
const net = Io.net;
const Room = room_module.Room;

/// a porta TCP padrão do mestre
pub const default_port: u16 = 47800;
/// a porta do anúncio UDP
pub const announce_port: u16 = 47801;
/// de quanto em quanto tempo o mestre anuncia a sala (ms)
pub const announce_interval_ms = 1000;
/// uma sala que não anuncia há este tempo sai da lista (ms)
pub const finder_forget_ms = 4000;
/// tamanho da fila de entrada de cada conexão (dois pacotes do maior tamanho)
pub const inbox_size = 2 * packet.max_frame;

/// uma fila de bytes com um só produtor (a thread que lê) e um só consumidor (a thread do programa), sem trava
pub const Inbox = struct {
    bytes: [inbox_size]u8 = undefined,
    /// quanto já foi escrito desde o começo (só o produtor muda)
    written: std.atomic.Value(usize) = .init(0),
    /// quanto já foi lido desde o começo (só o consumidor muda)
    consumed: std.atomic.Value(usize) = .init(0),

    /// verdadeiro se `count` bytes cabem agora
    pub fn fits(inbox: *const Inbox, count: usize) bool {
        return inbox.written.load(.monotonic) - inbox.consumed.load(.acquire) + count <= inbox_size;
    }

    /// (produtor) copia `data` para a fila; tem de caber (`fits`)
    pub fn push(inbox: *Inbox, data: []const u8) void {
        const start = inbox.written.load(.monotonic);
        for (data, 0..) |byte, offset| inbox.bytes[(start + offset) % inbox_size] = byte;
        inbox.written.store(start + data.len, .release);
    }

    /// (consumidor) copia o próximo pacote inteiro para `destination`, se há um
    pub fn pop(inbox: *Inbox, destination: *[packet.max_frame]u8) ?[]const u8 {
        const start = inbox.consumed.load(.monotonic);
        const available = inbox.written.load(.acquire) - start;
        if (available < packet.header_size) return null;
        for (destination[0..packet.header_size], 0..) |*byte, offset| byte.* = inbox.bytes[(start + offset) % inbox_size];
        // o cabeçalho já foi conferido por quem pôs o pacote aqui
        const length = std.mem.readInt(u32, destination[8..12], .little);
        const total = packet.header_size + length;
        if (available < total) return null;
        for (destination[packet.header_size..total], packet.header_size..) |*byte, offset| byte.* = inbox.bytes[(start + offset) % inbox_size];
        inbox.consumed.store(start + total, .release);
        return destination[0..total];
    }
};

/// uma conexão: o fluxo TCP, a thread que lê e a fila de entrada
const Connection = struct {
    state: std.atomic.Value(State) = .init(.free),
    stream: net.Stream = undefined,
    reader_thread: ?std.Thread = null,
    /// a sala fechou esta conexão (não precisa avisar a sala de novo quando ela cair)
    closed_here: bool = false,
    /// é um navegador: os pacotes vão e vêm dentro de quadros do WebSocket
    websocket: bool = false,
    /// o computador do outro lado (o IP): as senhas erradas e o limite de conexões contam por ele
    peer: u64 = 0,
    /// quando a conexão abriu (ms do relógio de `poll`; 0 até o primeiro `poll` ver a conexão)
    opened_ms: i64 = 0,
    /// (thread que lê) mandando um arquivo do site: o prazo de entrar não vale enquanto isso
    sending_file: std.atomic.Value(bool) = .init(false),
    /// o prazo acabou e a conexão já foi derrubada
    expired: bool = false,
    inbox: Inbox = .{},
    read_buffer: [4096]u8 = undefined,
    write_buffer: [4096]u8 = undefined,
    frame: [packet.max_frame]u8 = undefined,

    const State = enum(u8) {
        free,
        /// a thread de aceitar pegou esta vaga e está preparando
        opening,
        open,
        /// a outra ponta fechou ou mandou lixo: a thread do programa recolhe em `poll`
        ended,
    };
};

pub const Error = net.IpAddress.ListenError || net.IpAddress.ConnectError || net.IpAddress.BindError || std.Thread.SpawnError || error{
    /// `listen` ou `connect` chamados de novo
    AlreadyStarted,
};

/// (mestre) quanto tempo uma conexão tem para virar participante (pedido de entrada respondido) antes de cair;
/// uma conexão parada não segura uma vaga da sala
pub const join_deadline_ms = 10_000;
/// (mestre) conexões abertas ao mesmo tempo por computador (a página abre umas 4 para os arquivos e 1 para a sala)
pub const max_connections_per_peer = 8;

/// o número de um computador: o IP, sem a porta
fn peerOf(address: net.IpAddress) u64 {
    return switch (address) {
        .ip4 => |ip4| std.mem.readInt(u32, &ip4.bytes, .big),
        .ip6 => |ip6| std.hash.Wyhash.hash(0, &ip6.bytes),
    };
}

/// o canal da rede local de uma sala (mestre ou participante); grande (as filas), então fica numa variável estática
pub const Lan = struct {
    io: Io = undefined,
    role: room_module.Role = .guest,
    started: bool = false,
    stopping: std.atomic.Value(bool) = .init(false),

    server: ?net.Server = null,
    port: u16 = default_port,
    accept_thread: ?std.Thread = null,
    connections: [room_module.max_members - 1]Connection = @splat(.{}),
    frame: [packet.max_frame]u8 = undefined,
    /// (mestre) o prazo para uma conexão virar participante (os testes encurtam)
    join_deadline_ms: i64 = join_deadline_ms,
    /// (mestre) a pasta com a página do programa para o navegador; nula: só o WebSocket, e os arquivos dão 404
    site: ?Io.Dir = null,

    // o anúncio (só no mestre)
    announce_socket: ?net.Socket = null,
    announce_target: net.IpAddress = undefined,
    announce_bytes: [256]u8 = undefined,
    announce_length: usize = 0,
    last_announce: ?Io.Timestamp = null,

    /// o transporte que a sala usa
    pub fn transport(lan: *Lan) room_module.Transport {
        return .{ .context = lan, .vtable = &.{ .send = send, .close = close, .peer = peer } };
    }

    /// (mestre) espera conexões em `port` (0: o sistema escolhe; a porta fica em `lan.port`)
    pub fn listen(lan: *Lan, io: Io, port: u16) Error!void {
        if (lan.started) return error.AlreadyStarted;
        lan.io = io;
        lan.role = .host;
        const address: net.IpAddress = .{ .ip4 = .unspecified(port) };
        // sem `reuse_address`: no Linux ele liga o SO_REUSEPORT, e dois mestres na mesma máquina dividiriam a porta
        lan.server = try address.listen(io, .{});
        lan.port = lan.server.?.socket.address.getPort();
        lan.started = true;
        lan.accept_thread = try std.Thread.spawn(.{}, acceptLoop, .{lan});
    }

    /// (mestre) serve a página do programa (a pasta do site em wasm) na porta da sala, para quem entra pelo navegador
    pub fn serveSite(lan: *Lan, dir: Io.Dir) void {
        lan.site = dir;
    }

    /// (participante) conecta ao mestre em `address` (a conexão 0)
    pub fn connect(lan: *Lan, io: Io, address: net.IpAddress) Error!void {
        if (lan.started) return error.AlreadyStarted;
        lan.io = io;
        lan.role = .guest;
        // sem prazo: o Zig 0.16 ainda não implementa o prazo do connect (`netConnectIpPosix`); na rede local a recusa é imediata
        const stream = try address.connect(io, .{ .mode = .stream });
        lan.started = true;
        try lan.open(0, stream);
    }

    /// (mestre) passa a anunciar a sala na rede: o nome da sala, de quem é, o programa, a versão, a impressão dos
    /// fontes e os serviços. `target` é para
    /// onde vai o anúncio (padrão: todos da rede, 255.255.255.255)
    pub fn announce(lan: *Lan, room: *const Room, target: ?net.IpAddress) Error!void {
        var writer: packet.Writer = .{ .bytes = &lan.announce_bytes };
        writer.raw("SALA?") catch unreachable;
        writer.int(u16, lan.port) catch unreachable;
        writer.text(room.name.slice()) catch unreachable;
        writer.text(room.identity_name.slice()) catch unreachable;
        writer.text(room.program.slice()) catch unreachable;
        writer.text(room.version.slice()) catch unreachable;
        writer.raw(&room.sources) catch unreachable;
        writer.int(u8, room_module.servicesByte(room.services)) catch unreachable;
        lan.announce_length = writer.position;
        lan.announce_target = target orelse .{ .ip4 = .{ .bytes = @splat(255), .port = announce_port } };
        const local: net.IpAddress = .{ .ip4 = .unspecified(0) };
        lan.announce_socket = try local.bind(lan.io, .{ .mode = .dgram, .allow_broadcast = true });
    }

    /// (na thread do programa, a cada quadro) entrega à sala os pacotes que chegaram, avisa das conexões que caíram
    /// e repete o anúncio
    pub fn poll(lan: *Lan, room: *Room) void {
        const now_ms = Io.Clock.awake.now(lan.io).toMilliseconds();
        room.now_ms = now_ms;
        for (&lan.connections, 0..) |*connection, index| {
            const state = connection.state.load(.acquire);
            if (state != .open and state != .ended) continue;
            if (lan.role == .host and state == .open) lan.checkDeadline(room, connection, index, now_ms);
            while (connection.inbox.pop(&lan.frame)) |bytes| {
                if (connection.closed_here) continue;
                room.receive(@intCast(index), bytes);
            }
            if (state == .ended) {
                const closed_here = connection.closed_here;
                lan.release(connection);
                if (!closed_here) room.disconnected(@intCast(index));
            }
        }
        if (lan.announce_socket) |socket| {
            const now = Io.Clock.awake.now(lan.io);
            const due = if (lan.last_announce) |last| last.durationTo(now).toMilliseconds() >= announce_interval_ms else true;
            if (due) {
                lan.last_announce = now;
                socket.send(lan.io, &lan.announce_target, lan.announce_bytes[0..lan.announce_length]) catch {};
            }
        }
    }

    /// derruba a conexão que passou do prazo sem virar participante (nem está baixando um arquivo do site)
    fn checkDeadline(lan: *Lan, room: *const Room, connection: *Connection, index: usize, now_ms: i64) void {
        if (connection.opened_ms == 0) connection.opened_ms = now_ms;
        if (connection.expired or connection.sending_file.load(.acquire)) return;
        const member_state = room.members[index + 1].state;
        if (member_state == .waiting or member_state == .accepted) return;
        if (now_ms - connection.opened_ms < lan.join_deadline_ms) return;
        connection.expired = true;
        // a thread que lê acorda com erro e marca `ended`; o próximo `poll` recolhe
        connection.stream.shutdown(lan.io, .both) catch {};
    }

    fn peer(context: *anyopaque, index: u16) u64 {
        const lan: *Lan = @ptrCast(@alignCast(context));
        if (index >= lan.connections.len) return 0;
        return lan.connections[index].peer;
    }

    /// fecha tudo e espera as threads acabarem
    pub fn stop(lan: *Lan) void {
        if (!lan.started) return;
        lan.stopping.store(true, .release);
        if (lan.server) |*server| {
            // acorda a thread que espera conexões com uma conexão a si mesma
            const self_address: net.IpAddress = .{ .ip4 = .loopback(lan.port) };
            if (self_address.connect(lan.io, .{ .mode = .stream })) |wake| wake.close(lan.io) else |_| {}
            if (lan.accept_thread) |thread| thread.join();
            server.deinit(lan.io);
            lan.server = null;
        }
        for (&lan.connections) |*connection| {
            const state = connection.state.load(.acquire);
            if (state == .open or state == .ended) {
                connection.stream.shutdown(lan.io, .both) catch {};
                lan.release(connection);
            }
        }
        if (lan.announce_socket) |socket| socket.close(lan.io);
        lan.announce_socket = null;
        lan.started = false;
        lan.stopping.store(false, .release);
    }

    fn open(lan: *Lan, index: usize, stream: net.Stream) std.Thread.SpawnError!void {
        const connection = &lan.connections[index];
        connection.stream = stream;
        connection.closed_here = false;
        connection.websocket = false;
        connection.peer = peerOf(stream.socket.address);
        connection.opened_ms = 0;
        connection.expired = false;
        connection.sending_file.store(false, .release);
        connection.inbox = .{};
        connection.state.store(.open, .release);
        connection.reader_thread = std.Thread.spawn(.{}, readLoop, .{ lan, connection }) catch |err| {
            stream.close(lan.io);
            connection.state.store(.free, .release);
            return err;
        };
    }

    fn release(lan: *Lan, connection: *Connection) void {
        if (connection.reader_thread) |thread| thread.join();
        connection.reader_thread = null;
        connection.stream.close(lan.io);
        connection.state.store(.free, .release);
    }

    fn acceptLoop(lan: *Lan) void {
        while (!lan.stopping.load(.acquire)) {
            const stream = lan.server.?.accept(lan.io) catch continue;
            if (lan.stopping.load(.acquire)) {
                stream.close(lan.io);
                break;
            }
            const from = peerOf(stream.socket.address);
            var same_peer: usize = 0;
            for (&lan.connections) |*connection| {
                if (connection.state.load(.acquire) != .free and connection.peer == from) same_peer += 1;
            }
            if (same_peer >= max_connections_per_peer) {
                stream.close(lan.io); // este computador já tem conexões demais
                continue;
            }
            const index = for (&lan.connections, 0..) |*connection, index| {
                if (connection.state.cmpxchgStrong(.free, .opening, .acq_rel, .acquire) == null) break index;
            } else {
                stream.close(lan.io); // sala cheia
                continue;
            };
            lan.open(index, stream) catch {};
        }
    }

    fn readLoop(lan: *Lan, connection: *Connection) void {
        var reader = connection.stream.reader(lan.io, &connection.read_buffer);
        if (lan.role == .host) {
            const first = reader.interface.peek(4) catch return connection.state.store(.ended, .release);
            if (web.looksHttp(first)) {
                lan.serveHttp(connection, &reader.interface);
                // o navegador espera o fim da conexão (Connection: close); `poll` fecha o resto depois
                if (!connection.websocket) connection.stream.shutdown(lan.io, .both) catch {};
                return connection.state.store(.ended, .release);
            }
        }
        while (true) {
            const header_bytes = connection.frame[0..packet.header_size];
            reader.interface.readSliceAll(header_bytes) catch break;
            const header = packet.readHeader(header_bytes) catch break;
            const total = packet.header_size + header.length;
            reader.interface.readSliceAll(connection.frame[packet.header_size..total]) catch break;
            while (!connection.inbox.fits(total)) {
                if (lan.stopping.load(.acquire)) return connection.state.store(.ended, .release);
                lan.io.sleep(.fromMilliseconds(1), .awake) catch {};
            }
            connection.inbox.push(connection.frame[0..total]);
        }
        connection.state.store(.ended, .release);
    }

    fn send(context: *anyopaque, index: u16, bytes: []const u8) room_module.Transport.SendError!void {
        const lan: *Lan = @ptrCast(@alignCast(context));
        if (index >= lan.connections.len) return error.Disconnected;
        const connection = &lan.connections[index];
        if (connection.state.load(.acquire) != .open or connection.closed_here) return error.Disconnected;
        var writer = connection.stream.writer(lan.io, &connection.write_buffer);
        if (connection.websocket) {
            var frame_header: [10]u8 = undefined;
            writer.interface.writeAll(web.writeFrameHeader(.binary, bytes.len, &frame_header)) catch return error.Disconnected;
        }
        writer.interface.writeAll(bytes) catch return error.Disconnected;
        writer.interface.flush() catch return error.Disconnected;
    }

    /// (thread que lê) um navegador: lê o pedido; em `/sala` responde o aperto de mão e passa a ler quadros, senão
    /// manda o arquivo pedido e fecha
    fn serveHttp(lan: *Lan, connection: *Connection, reader: *Io.Reader) void {
        var length: usize = 0;
        const end = while (length < web.max_request) {
            connection.frame[length] = reader.takeByte() catch return;
            length += 1;
            if (web.requestEnd(connection.frame[0..length])) |end| break end;
        } else return;
        const request = web.parseRequest(connection.frame[0..end]) catch return;
        var writer = connection.stream.writer(lan.io, &connection.write_buffer);
        if (request.websocket_key) |key| {
            if (!std.mem.eql(u8, request.path, web.socket_path)) return lan.reply(&writer.interface, web.not_found);
            if (!request.sameOrigin()) return lan.reply(&writer.interface, web.forbidden);
            var response: [256]u8 = undefined;
            // o aperto de mão sai desta thread, antes de a sala saber da conexão (ela só manda depois do pedido de
            // entrada, que vem depois daqui), então não disputa o `write_buffer` com `send`
            lan.reply(&writer.interface, web.handshake(key, &response) catch return);
            connection.websocket = true;
            return lan.readFrames(connection, reader);
        }
        lan.sendFile(&writer.interface, connection, request.path);
    }

    fn reply(lan: *Lan, writer: *Io.Writer, bytes: []const u8) void {
        _ = lan;
        writer.writeAll(bytes) catch return;
        writer.flush() catch return;
    }

    fn sendFile(lan: *Lan, writer: *Io.Writer, connection: *Connection, request_path: []const u8) void {
        connection.sending_file.store(true, .release);
        defer connection.sending_file.store(false, .release);
        const dir = lan.site orelse return lan.reply(writer, web.not_found);
        const path = web.sitePath(request_path) orelse return lan.reply(writer, web.not_found);
        const file = dir.openFile(lan.io, path, .{}) catch return lan.reply(writer, web.not_found);
        defer file.close(lan.io);
        const size = file.length(lan.io) catch return lan.reply(writer, web.not_found);
        var header: [512]u8 = undefined;
        writer.writeAll(web.fileHeader(web.contentType(path), size, &header) catch return) catch return;
        var file_reader = file.reader(lan.io, &.{});
        while (true) {
            const count = file_reader.interface.readSliceShort(&connection.frame) catch return;
            if (count == 0) break;
            writer.writeAll(connection.frame[0..count]) catch return;
            if (count < connection.frame.len) break;
        }
        writer.flush() catch return;
    }

    /// (thread que lê) os quadros do navegador: cada mensagem binária (com as continuações) é um pacote da sala
    fn readFrames(lan: *Lan, connection: *Connection, reader: *Io.Reader) void {
        var total: usize = 0;
        while (true) {
            var header_bytes: [14]u8 = undefined;
            reader.readSliceAll(header_bytes[0..2]) catch return;
            const header_size = web.frameHeaderSize(header_bytes[0..2].*);
            reader.readSliceAll(header_bytes[2..header_size]) catch return;
            const header = web.readFrameHeader(header_bytes[0..header_size]) catch return;
            const mask = header.mask orelse return; // o navegador sempre mascara
            switch (header.opcode) {
                .binary, .continuation => {},
                .ping, .pong => {
                    // sem resposta: responder daqui disputaria o `write_buffer` com `send`; o navegador não manda ping
                    reader.discardAll(@intCast(@min(header.length, 125))) catch return;
                    continue;
                },
                else => return, // fechar, texto ou desconhecido
            }
            if (header.opcode == .binary) total = 0;
            if (header.length > connection.frame.len - total) return; // maior que um pacote
            const part = connection.frame[total..][0..@intCast(header.length)];
            reader.readSliceAll(part) catch return;
            web.unmask(mask, 0, part);
            total += part.len;
            if (!header.final) continue;
            const packet_header = packet.readHeader(connection.frame[0..@min(total, packet.header_size)]) catch return;
            if (packet.header_size + packet_header.length != total) return;
            while (!connection.inbox.fits(total)) {
                if (lan.stopping.load(.acquire)) return;
                lan.io.sleep(.fromMilliseconds(1), .awake) catch {};
            }
            connection.inbox.push(connection.frame[0..total]);
            total = 0;
        }
    }

    fn close(context: *anyopaque, index: u16) void {
        const lan: *Lan = @ptrCast(@alignCast(context));
        if (index >= lan.connections.len) return;
        const connection = &lan.connections[index];
        if (connection.state.load(.acquire) != .open or connection.closed_here) return;
        connection.closed_here = true;
        // a thread que lê recebe o fim e marca `ended`; `poll` recolhe
        connection.stream.shutdown(lan.io, .both) catch {};
    }
};

/// uma sala achada na rede
pub const FoundRoom = struct {
    address: net.IpAddress,
    room_name: room_module.Name = .{},
    host_name: room_module.Name = .{},
    program: room_module.Name = .{},
    version: room_module.Name = .{},
    /// a impressão dos fontes do mestre: a mesma conta que a entrada confere
    sources: [32]u8 = @splat(0),
    services: room_module.Services = .initEmpty(),
    last_seen: Io.Timestamp,

    /// o mesmo código que `own` (o `fontes_sha256`): só assim a entrada passa; a lista avisa antes de tentar
    pub fn sameCode(found: *const FoundRoom, own: [32]u8) bool {
        return std.mem.eql(u8, &found.sources, &own);
    }

    /// a sala oferece algo que um programa com `wanted` sabe usar
    pub fn serves(found: *const FoundRoom, wanted: room_module.Services) bool {
        return room_module.sharesService(found.services, wanted);
    }
};

/// a lista das salas anunciadas na rede (quem vai entrar abre um `Finder` e chama `poll` a cada quadro)
pub const Finder = struct {
    io: Io = undefined,
    socket: ?net.Socket = null,
    rooms: [16]FoundRoom = undefined,
    count: usize = 0,
    buffer: [256]u8 = undefined,

    /// começa a ouvir os anúncios em `port` (padrão `announce_port`)
    pub fn start(finder: *Finder, io: Io, port: u16) net.IpAddress.BindError!void {
        if (finder.socket != null) return; // já procurando
        finder.io = io;
        const address: net.IpAddress = .{ .ip4 = .unspecified(port) };
        finder.socket = try address.bind(io, .{ .mode = .dgram });
    }

    /// lê os anúncios que chegaram (sem esperar) e tira da lista as salas que pararam de anunciar
    pub fn poll(finder: *Finder) void {
        const socket = finder.socket orelse return;
        const now = Io.Clock.awake.now(finder.io);
        while (true) {
            const message = socket.receiveTimeout(finder.io, &finder.buffer, .{ .duration = .{ .raw = .fromMilliseconds(0), .clock = .awake } }) catch break;
            finder.remember(message.from, message.data, now) catch continue;
        }
        var index: usize = 0;
        while (index < finder.count) {
            if (finder.rooms[index].last_seen.durationTo(now).toMilliseconds() > finder_forget_ms) {
                finder.rooms[index] = finder.rooms[finder.count - 1];
                finder.count -= 1;
            } else index += 1;
        }
    }

    fn remember(finder: *Finder, from: net.IpAddress, data: []const u8, now: Io.Timestamp) packet.Error!void {
        var reader: packet.Reader = .{ .bytes = data };
        if (!std.mem.eql(u8, try reader.raw(5), "SALA?")) return error.BadMagic;
        var address = from;
        address.setPort(try reader.int(u16));
        const found: FoundRoom = .{
            .address = address,
            .room_name = try .from(try reader.text()),
            .host_name = try .from(try reader.text()),
            .program = try .from(try reader.text()),
            .version = try .from(try reader.text()),
            .sources = (try reader.raw(32))[0..32].*,
            .services = room_module.servicesFromByte(try reader.int(u8)),
            .last_seen = now,
        };
        for (finder.rooms[0..finder.count]) |*known| {
            if (known.address.eql(&found.address)) {
                known.* = found;
                return;
            }
        }
        if (finder.count == finder.rooms.len) return;
        finder.rooms[finder.count] = found;
        finder.count += 1;
    }

    /// as salas achadas (todas, de qualquer programa)
    pub fn list(finder: *const Finder) []const FoundRoom {
        return finder.rooms[0..finder.count];
    }

    /// as salas achadas que oferecem algo de `wanted`, copiadas em `out` (as que a tela mostra)
    pub fn serving(finder: *const Finder, wanted: room_module.Services, out: []FoundRoom) []FoundRoom {
        var count: usize = 0;
        for (finder.list()) |found| {
            if (!found.serves(wanted) or count == out.len) continue;
            out[count] = found;
            count += 1;
        }
        return out[0..count];
    }

    /// para de ouvir
    pub fn stop(finder: *Finder) void {
        if (finder.socket) |socket| socket.close(finder.io);
        finder.socket = null;
        finder.count = 0;
    }
};

test "rede local: anúncio, entrar e trocar uma mudança pelo TCP de verdade (na própria máquina)" {
    const border = @import("border.zig");
    const Table = border.SimpleTable(4, 8);
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const State = struct {
        lans: [2]Lan,
        rooms: [2]Room,
        tables: [2]Table,
        finder: Finder,

        /// roda os `poll` até `done` dar verdadeiro (ou 2 s)
        fn pumpUntil(state: *@This(), comptime done: fn (*@This()) bool) !void {
            for (0..2000) |_| {
                state.lans[0].poll(&state.rooms[0]);
                if (state.lans[1].started) state.lans[1].poll(&state.rooms[1]);
                state.finder.poll();
                if (done(state)) return;
                std.testing.io.sleep(.fromMilliseconds(1), .awake) catch {};
            }
            return error.Timeout;
        }
    };
    const state = try allocator.create(State);
    defer allocator.destroy(state);
    state.lans = @splat(.{});
    state.tables = @splat(.{});
    state.finder = .{};
    const sources: [32]u8 = @splat(1);

    // o mestre, numa porta livre, anunciando para a própria máquina (o teste não depende da rede ter broadcast)
    try state.tables[0].applyChange(&.{ .action = .create, .kind = try .from("variante"), .element = try .from("A") });
    _ = try state.tables[0].edit("variante", "A", "envergadura", .{ .number = 1.5 });
    try state.lans[0].listen(io, 0);
    defer state.lans[0].stop();
    try state.rooms[0].host(state.lans[0].transport(), state.tables[0].border(), "Laboratório", "", .{ .name = "Mestre", .program = "aerosim", .version = "0.3.2", .sources = sources, .services = .initOne(.aircraft_state) }, @splat(7));
    try state.finder.start(io, 0);
    defer state.finder.stop();
    const finder_port = state.finder.socket.?.address.getPort();
    try state.lans[0].announce(&state.rooms[0], .{ .ip4 = .loopback(finder_port) });

    try state.pumpUntil(struct {
        fn done(current: *State) bool {
            return current.finder.count == 1;
        }
    }.done);
    const found = state.finder.list()[0];
    try std.testing.expectEqualStrings("Laboratório", found.room_name.slice());
    try std.testing.expectEqualStrings("Mestre", found.host_name.slice());
    try std.testing.expectEqualStrings("0.3.2", found.version.slice());

    // entra pelo endereço anunciado, o mestre aceita e o estado chega
    try state.lans[1].connect(io, found.address);
    defer state.lans[1].stop();
    try state.rooms[1].join(state.lans[1].transport(), state.tables[1].border(), "Laboratório", "", .{ .name = "Ana", .program = "aerosim", .version = "0.3.2", .sources = sources, .services = .initOne(.aircraft_state) });
    try state.pumpUntil(struct {
        fn done(current: *State) bool {
            return current.rooms[0].members[1].state == .waiting;
        }
    }.done);
    try state.rooms[0].accept(1);
    try state.pumpUntil(struct {
        fn done(current: *State) bool {
            return current.tables[1].get("variante", "A", "envergadura") != null;
        }
    }.done);

    // a Ana muda e transmite; o mestre recebe
    try state.rooms[1].record(try state.tables[1].edit("variante", "A", "envergadura", .{ .number = 1.62 }));
    try state.rooms[1].transmit();
    try state.pumpUntil(struct {
        fn done(current: *State) bool {
            return current.tables[0].get("variante", "A", "envergadura").?.eql(.{ .number = 1.62 }) and current.rooms[1].last_order == 1;
        }
    }.done);

    // a Ana sai: o mestre fica sabendo
    state.rooms[1].leave();
    try state.pumpUntil(struct {
        fn done(current: *State) bool {
            return current.rooms[0].members[1].state == .free;
        }
    }.done);
}

test "navegador: a página e o WebSocket na porta da sala (na própria máquina)" {
    const border = @import("border.zig");
    const Table = border.SimpleTable(4, 8);
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    // o pacote de entrada que a página mandaria: uma sala de convidado que escreve num transporte de mentira
    const Capture = struct {
        bytes: [512]u8 = undefined,
        length: usize = 0,
        fn send(context: *anyopaque, index: u16, bytes: []const u8) room_module.Transport.SendError!void {
            _ = index;
            const capture: *@This() = @ptrCast(@alignCast(context));
            @memcpy(capture.bytes[0..bytes.len], bytes);
            capture.length = bytes.len;
        }
        fn close(context: *anyopaque, index: u16) void {
            _ = context;
            _ = index;
        }
    };
    const State = struct { lan: Lan, host: Room, guest: Room, tables: [2]Table, capture: Capture };
    const state = try allocator.create(State);
    defer allocator.destroy(state);
    state.lan = .{};
    state.tables = @splat(.{});
    state.capture = .{};
    const sources: [32]u8 = @splat(1);

    var site = std.testing.tmpDir(.{});
    defer site.cleanup();
    try site.dir.writeFile(io, .{ .sub_path = "index.html", .data = "<p>sala</p>" });

    try state.lan.listen(io, 0);
    defer state.lan.stop();
    state.lan.serveSite(site.dir);
    try state.host.host(state.lan.transport(), state.tables[0].border(), "Laboratório", "", .{ .name = "Mestre", .program = "aeroopt", .version = "0.3.3", .sources = sources, .services = .initOne(.work_queue) }, @splat(7));
    const address: net.IpAddress = .{ .ip4 = .loopback(state.lan.port) };

    // a página
    {
        const stream = try address.connect(io, .{ .mode = .stream });
        defer stream.close(io);
        var write_buffer: [256]u8 = undefined;
        var writer = stream.writer(io, &write_buffer);
        try writer.interface.writeAll("GET / HTTP/1.1\r\nHost: x\r\n\r\n");
        try writer.interface.flush();
        var read_buffer: [1024]u8 = undefined;
        var reader = stream.reader(io, &read_buffer);
        var answer: [1024]u8 = undefined;
        var length: usize = 0;
        while (reader.interface.takeByte()) |byte| : (length += 1) answer[length] = byte else |_| {}
        try std.testing.expect(std.mem.startsWith(u8, answer[0..length], "HTTP/1.1 200 OK\r\nContent-Type: text/html"));
        try std.testing.expect(std.mem.endsWith(u8, answer[0..length], "\r\n\r\n<p>sala</p>"));
    }

    // o WebSocket: aperto de mão, pedido de entrada num quadro mascarado, o mestre aceita e a resposta volta num quadro
    const stream = try address.connect(io, .{ .mode = .stream });
    defer stream.close(io);
    var write_buffer: [1024]u8 = undefined;
    var writer = stream.writer(io, &write_buffer);
    try writer.interface.writeAll("GET /sala HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n" ++
        "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n");
    try writer.interface.flush();
    var read_buffer: [4096]u8 = undefined;
    var reader = stream.reader(io, &read_buffer);
    var response: [256]u8 = undefined;
    var length: usize = 0;
    while (web.requestEnd(response[0..length]) == null) : (length += 1) response[length] = try reader.interface.takeByte();
    try std.testing.expect(std.mem.indexOf(u8, response[0..length], "101 Switching Protocols") != null);
    try std.testing.expect(std.mem.indexOf(u8, response[0..length], "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=") != null);

    // quadros do lado da página: mandar mascarado, ler um quadro inteiro
    const Page = struct {
        fn send(page_writer: *Io.Writer, bytes: []const u8) !void {
            const mask = [4]u8{ 1, 2, 3, 4 };
            var frame: [600]u8 = undefined;
            frame[0] = 0x82;
            frame[1] = 0x80 | 126;
            std.mem.writeInt(u16, frame[2..4], @intCast(bytes.len), .big);
            frame[4..8].* = mask;
            @memcpy(frame[8..][0..bytes.len], bytes);
            web.unmask(mask, 0, frame[8..][0..bytes.len]);
            try page_writer.writeAll(frame[0 .. 8 + bytes.len]);
            try page_writer.flush();
        }
        fn read(page_reader: *Io.Reader, out: []u8) ![]u8 {
            var header_bytes: [10]u8 = undefined;
            try page_reader.readSliceAll(header_bytes[0..2]);
            const header_size = web.frameHeaderSize(header_bytes[0..2].*);
            try page_reader.readSliceAll(header_bytes[2..header_size]);
            const header = try web.readFrameHeader(header_bytes[0..header_size]);
            try std.testing.expectEqual(web.Opcode.binary, header.opcode);
            try page_reader.readSliceAll(out[0..@intCast(header.length)]);
            return out[0..@intCast(header.length)];
        }
    };
    const capture_transport: room_module.Transport = .{ .context = &state.capture, .vtable = &.{ .send = Capture.send, .close = Capture.close } };
    try state.guest.join(capture_transport, state.tables[1].border(), "Laboratório", "", .{ .name = "Navegador", .program = "aeroopt", .version = "0.3.3", .sources = sources, .services = .initOne(.work_queue) });
    try Page.send(&writer.interface, state.capture.bytes[0..state.capture.length]);

    // o mestre responde com o desafio; a sala da página devolve a prova (que o transporte de mentira captura)
    var incoming: [packet.max_frame]u8 = undefined;
    challenged: for (0..2000) |_| {
        state.lan.poll(&state.host);
        for (state.host.members) |member| if (member.state == .challenged) break :challenged;
        io.sleep(.fromMilliseconds(1), .awake) catch {};
    } else return error.Timeout;
    const challenge = try Page.read(&reader.interface, &incoming);
    try std.testing.expectEqual(packet.Kind.join_challenge, (try packet.readHeader(challenge[0..packet.header_size])).kind);
    state.guest.receive(0, challenge);
    try Page.send(&writer.interface, state.capture.bytes[0..state.capture.length]);

    // a página usou uma vaga que só volta a ficar livre no `poll`, então o navegador pode estar em outra
    const member_id: u16 = waiting: for (0..2000) |_| {
        state.lan.poll(&state.host);
        for (state.host.members, 0..) |member, id| if (member.state == .waiting) break :waiting @intCast(id);
        io.sleep(.fromMilliseconds(1), .awake) catch {};
    } else return error.Timeout;
    try state.host.accept(member_id);

    const accepted = try Page.read(&reader.interface, &incoming);
    const answer = try packet.readHeader(accepted[0..packet.header_size]);
    try std.testing.expectEqual(packet.Kind.join_accepted, answer.kind);
}

test "rede local: conexão parada cai no prazo e um computador não abre mais que o limite" {
    const border = @import("border.zig");
    const Table = border.SimpleTable(4, 8);
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const State = struct { lan: Lan, host: Room, table: Table };
    const state = try allocator.create(State);
    defer allocator.destroy(state);
    state.lan = .{ .join_deadline_ms = 200 };
    state.table = .{};
    try state.lan.listen(io, 0);
    defer state.lan.stop();
    try state.host.host(state.lan.transport(), state.table.border(), "Laboratório", "", .{ .name = "Mestre", .program = "aeroopt", .version = "0.3.3", .sources = @splat(1), .services = .initOne(.work_queue) }, @splat(7));
    const address: net.IpAddress = .{ .ip4 = .loopback(state.lan.port) };

    // o mesmo computador abre o limite mais uma: a última é fechada logo de cara
    var streams: [max_connections_per_peer + 1]net.Stream = undefined;
    for (&streams) |*stream| stream.* = try address.connect(io, .{ .mode = .stream });
    defer for (&streams) |*stream| stream.close(io);
    var byte: [1]u8 = undefined;
    var last_reader = streams[max_connections_per_peer].reader(io, &.{});
    try std.testing.expectError(error.EndOfStream, last_reader.interface.readSliceAll(&byte));

    // as outras não mandam nada: passado o prazo, o mestre derruba e as vagas voltam
    const Count = struct {
        fn open(lan: *Lan) usize {
            var count: usize = 0;
            for (&lan.connections) |*connection| if (connection.state.load(.acquire) != .free) {
                count += 1;
            };
            return count;
        }
    };
    for (0..400) |_| {
        state.lan.poll(&state.host);
        if (Count.open(&state.lan) == 0) break;
        io.sleep(.fromMilliseconds(5), .awake) catch {};
    } else return error.Timeout;
    var first_reader = streams[0].reader(io, &.{});
    if (first_reader.interface.readSliceAll(&byte)) |_| return error.StillOpen else |_| {}
}
