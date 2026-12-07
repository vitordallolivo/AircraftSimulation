//! O canal da rede local (app instalado): o mestre anuncia a sala por UDP e espera conexões TCP; quem entra acha a
//! sala na lista (`Finder`) e conecta. Só a biblioteca padrão do Zig, sem servidor de fora.
//!
//! Cada conexão tem uma thread que só lê: ela confere o cabeçalho de cada pacote (tamanho máximo antes de ler o
//! conteúdo) e põe o pacote inteiro numa fila de memória fixa. O programa chama `poll` no laço dele (a cada quadro
//! da tela), e é ali, na thread do programa, que a sala recebe os pacotes; assim a sala nunca é mexida por duas
//! threads. Mandar é direto, da thread do programa.
//!
//! Não compila para o navegador (lá o canal é o WebSocket da página servida pelo mestre).
const std = @import("std");
const packet = @import("packet.zig");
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

    // o anúncio (só no mestre)
    announce_socket: ?net.Socket = null,
    announce_target: net.IpAddress = undefined,
    announce_bytes: [256]u8 = undefined,
    announce_length: usize = 0,
    last_announce: ?Io.Timestamp = null,

    /// o transporte que a sala usa
    pub fn transport(lan: *Lan) room_module.Transport {
        return .{ .context = lan, .vtable = &.{ .send = send, .close = close } };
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

    /// (mestre) passa a anunciar a sala na rede: o nome da sala, de quem é, o programa e a versão. `target` é para
    /// onde vai o anúncio (padrão: todos da rede, 255.255.255.255)
    pub fn announce(lan: *Lan, room: *const Room, target: ?net.IpAddress) Error!void {
        var writer: packet.Writer = .{ .bytes = &lan.announce_bytes };
        writer.raw("SALA?") catch unreachable;
        writer.int(u16, lan.port) catch unreachable;
        writer.text(room.name.slice()) catch unreachable;
        writer.text(room.identity_name.slice()) catch unreachable;
        writer.text(room.program.slice()) catch unreachable;
        writer.text(room.version.slice()) catch unreachable;
        lan.announce_length = writer.position;
        lan.announce_target = target orelse .{ .ip4 = .{ .bytes = @splat(255), .port = announce_port } };
        const local: net.IpAddress = .{ .ip4 = .unspecified(0) };
        lan.announce_socket = try local.bind(lan.io, .{ .mode = .dgram, .allow_broadcast = true });
    }

    /// (na thread do programa, a cada quadro) entrega à sala os pacotes que chegaram, avisa das conexões que caíram
    /// e repete o anúncio
    pub fn poll(lan: *Lan, room: *Room) void {
        for (&lan.connections, 0..) |*connection, index| {
            const state = connection.state.load(.acquire);
            if (state != .open and state != .ended) continue;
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
        writer.interface.writeAll(bytes) catch return error.Disconnected;
        writer.interface.flush() catch return error.Disconnected;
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
    last_seen: Io.Timestamp,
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

    /// as salas achadas
    pub fn list(finder: *const Finder) []const FoundRoom {
        return finder.rooms[0..finder.count];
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
    try state.rooms[0].host(state.lans[0].transport(), state.tables[0].border(), "Laboratório", "", .{ .name = "Mestre", .program = "aerosim", .version = "0.3.2", .sources = sources });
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
    try state.rooms[1].join(state.lans[1].transport(), state.tables[1].border(), "Laboratório", "", .{ .name = "Ana", .program = "aerosim", .version = "0.3.2", .sources = sources });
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
