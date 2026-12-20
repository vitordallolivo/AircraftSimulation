//! A sala: quem está nela, quem pode entrar e a ordem das mudanças. Não sabe nada de rede: recebe pacotes de um
//! `Transport` (`receive`) e manda pacotes por ele; o programa fala com ela pela `Border` (o que é compartilhado) e
//! pela lista "a transmitir" (`record`, `transmit`, `discard`).
//!
//! Quem abre a sala é o mestre (número 0). Ele confere quem pede para entrar (versão do programa e senha) e decide
//! se aceita; quem entra recebe o estado inteiro. Cada lote que alguém transmite passa pelo mestre, ganha um número
//! de ordem e vai para todos, que aplicam na mesma ordem e ficam iguais. A mudança de quem está mexendo no mesmo
//! campo não é atropelada: a linha dela na lista fica em conflito para a pessoa decidir.
//!
//! Memória fixa: a sala inteira é um valor (umas centenas de KB); o programa a guarda numa variável estática.
const std = @import("std");
const packet = @import("packet.zig");
const changes = @import("changes.zig");
const border_module = @import("border.zig");
const work_module = @import("work.zig");
const files = @import("files.zig");

const Change = changes.Change;
pub const Border = border_module.Border;

/// mais participantes numa sala (contando o mestre)
pub const max_members = 32;
/// eventos guardados até o programa ler (`nextEvent`)
pub const event_capacity = 128;

pub const Name = changes.Text(32);

/// o transporte: manda os bytes de um pacote para uma conexão. No mestre há uma conexão por participante (o número
/// que o transporte dá); no participante, a conexão 0 é o mestre.
pub const Transport = struct {
    context: *anyopaque,
    vtable: *const VTable,

    pub const SendError = error{
        /// a conexão caiu ou não existe
        Disconnected,
    };

    pub const VTable = struct {
        send: *const fn (context: *anyopaque, connection: u16, bytes: []const u8) SendError!void,
        close: *const fn (context: *anyopaque, connection: u16) void,
        /// quem está do outro lado (o IP, na rede): as senhas erradas contam por ele. Nulo: cada conexão conta sozinha
        peer: ?*const fn (context: *anyopaque, connection: u16) u64 = null,
    };

    /// manda um pacote inteiro
    pub fn send(transport: Transport, connection: u16, bytes: []const u8) SendError!void {
        return transport.vtable.send(transport.context, connection, bytes);
    }

    /// fecha uma conexão (a sala recusou ou saiu)
    pub fn close(transport: Transport, connection: u16) void {
        transport.vtable.close(transport.context, connection);
    }

    /// quem está do outro lado da conexão (o mesmo número para as conexões do mesmo computador)
    pub fn peer(transport: Transport, connection: u16) u64 {
        const peer_of = transport.vtable.peer orelse return (1 << 63) | @as(u64, connection);
        return peer_of(transport.context, connection);
    }
};

/// (mestre) as senhas erradas por computador: a cada erro, ele espera o dobro (1 s, 2 s, 4 s...) antes de poder
/// tentar de novo, e depois de `max_failures` erros fica bloqueado até a sala fechar. Assim, adivinhar a senha deixa
/// de ser questão de minutos
pub const PasswordGuard = struct {
    /// erros até o bloqueio
    pub const max_failures = 10;
    const capacity = 64;
    const Entry = struct { peer: u64 = 0, failures: u8 = 0, until_ms: i64 = 0 };

    entries: [capacity]Entry = @splat(.{}),
    count: usize = 0,

    /// verdadeiro se `peer` ainda não pode tentar
    pub fn blocked(guard: *const PasswordGuard, peer: u64, now_ms: i64) bool {
        const entry = guard.entries[guard.indexOf(peer) orelse return false];
        return entry.failures >= max_failures or now_ms < entry.until_ms;
    }

    /// conta um erro de `peer`
    pub fn fail(guard: *PasswordGuard, peer: u64, now_ms: i64) void {
        const entry = if (guard.indexOf(peer)) |found| &guard.entries[found] else blk: {
            // cheia: o mais antigo dá a vaga (o bloqueio de quem errou muito continua no `until_ms` dos outros)
            const index = if (guard.count < capacity) guard.count else oldest: {
                var chosen: usize = 0;
                for (guard.entries, 0..) |entry, index| if (entry.until_ms < guard.entries[chosen].until_ms) {
                    chosen = index;
                };
                break :oldest chosen;
            };
            if (guard.count < capacity) guard.count += 1;
            guard.entries[index] = .{ .peer = peer };
            break :blk &guard.entries[index];
        };
        entry.failures +|= 1;
        entry.until_ms = now_ms + (@as(i64, 1000) << @intCast(@min(entry.failures - 1, 12)));
    }

    fn indexOf(guard: *const PasswordGuard, peer: u64) ?usize {
        for (guard.entries[0..guard.count], 0..) |entry, index| if (entry.peer == peer) return index;
        return null;
    }
};

/// quem abre a sala ou quem entra nela
pub const Role = enum { host, guest };

/// o que uma sala oferece e o que um programa sabe usar: quem procura só vê, e só entra, numa sala com um serviço
/// em comum
pub const Service = enum(u3) {
    /// o estado do avião compartilhado (as mudanças de cada um, a lista "a transmitir"): o aerosim
    aircraft_state,
    /// a fila de contas distribuídas (`work`): o aeroopt
    work_queue,
    /// arquivos mandados de um para o outro (`files`)
    files,
};

/// um conjunto de serviços; vai no anúncio e no pedido de entrada como um byte (`servicesByte`)
pub const Services = std.EnumSet(Service);

/// o byte de `services` (um bit por serviço, na ordem do `Service`)
pub fn servicesByte(services: Services) u8 {
    return services.bits.mask;
}

/// os serviços de um byte lido do anúncio ou do pedido (bits desconhecidos ficam de fora)
pub fn servicesFromByte(byte: u8) Services {
    return .{ .bits = .{ .mask = @truncate(byte) } };
}

/// as duas pontas têm algum serviço em comum
pub fn sharesService(own: Services, other: Services) bool {
    return own.intersectWith(other).count() > 0;
}

/// por que o mestre não deixou entrar
pub const RefuseReason = enum(u8) {
    /// outra versão do programa (os fontes não batem)
    version = 1,
    /// senha errada
    password = 2,
    /// a sala está cheia
    full = 3,
    /// o mestre recusou
    host = 4,
    /// muitas senhas erradas deste computador: espere (ou, depois de muitas, até a sala fechar)
    blocked = 5,
    /// o programa de quem pediu não usa nada do que a sala oferece (o aerosim numa sala de contas do aeroopt)
    service = 6,
};

/// o que a sala avisa ao programa
pub const Event = union(enum) {
    /// (mestre) alguém pediu para entrar e espera `accept` ou `refuse`; o número é o do participante
    join_request: u16,
    /// alguém entrou (inclusive você, no participante, depois de aceito)
    member_joined: u16,
    /// alguém saiu (no participante, 0 é o mestre: a sala acabou)
    member_left: u16,
    /// (participante) o mestre aceitou; o estado inteiro vem em seguida
    accepted,
    /// (participante) o mestre recusou
    refused: RefuseReason,
    /// (participante) o estado inteiro chegou
    snapshot_done,
    /// um lote foi aplicado
    changes_applied: Applied,
    /// um pacote com defeito chegou desta conexão (e ela foi fechada)
    bad_packet: u16,
    /// (mestre) alguém tentou entrar com outra versão e foi recusado; quem e qual versão estão em `last_refusal`
    version_mismatch,
    /// um arquivo chegou inteiro e conferido (`receivedFile`); o número é de quem mandou
    file_received: u16,
};

/// a última recusa, para o aviso na tela: no participante, o nome e a versão do mestre; no mestre, de quem tentou
pub const Refusal = struct {
    reason: RefuseReason = .host,
    name: Name = .{},
    version: Name = .{},
    sources: [32]u8 = @splat(0),

    /// os 6 primeiros dígitos da impressão dos fontes ("abc123"), como a tela mostra ao lado da versão
    pub fn shortSources(refusal: *const Refusal) [6]u8 {
        var text: [6]u8 = undefined;
        _ = std.fmt.bufPrint(&text, "{x}", .{refusal.sources[0..3]}) catch unreachable;
        return text;
    }
};

/// o resumo de um lote aplicado
pub const Applied = struct {
    order: u32,
    author: u16,
    count: u16,
    /// mudanças em campos que você está mexendo (ficaram na sua lista como conflito, sem mudar o seu valor)
    conflicts: u16 = 0,
    /// mudanças que o programa não conseguiu aplicar (elemento que ele não tem, valor que não serve)
    failed: u16 = 0,
};

/// um participante
pub const Member = struct {
    state: State = .free,
    name: Name = .{},
    program: Name = .{},
    /// (mestre) o desafio mandado a quem pediu para entrar
    nonce: [32]u8 = @splat(0),

    /// `challenged`: pediu para entrar e ainda não respondeu o desafio da senha
    pub const State = enum { free, challenged, waiting, accepted };
};

/// quem você é: o que vai no pedido de entrada e o que o mestre confere
pub const Identity = struct {
    /// o seu nome, como os outros veem
    name: []const u8,
    /// o programa ("aerosim", "aeroopt"...)
    program: []const u8,
    /// a versão como a pessoa lê ("0.3.2"), para o aviso de versão diferente
    version: []const u8,
    /// a impressão digital dos fontes (o `fontes_sha256` do build): versões diferentes não entram
    sources: [32]u8,
    /// (mestre) o que a sala oferece; (participante) o que o programa sabe usar
    services: Services,
};

pub const Error = packet.Error || work_module.Error || Transport.SendError || changes.PendingError || border_module.ApplyError || error{
    /// a ação só vale para o mestre (ou só para o participante)
    WrongRole,
    /// ainda não está na sala
    NotInRoom,
    /// esta linha não tem volta (apagar um elemento)
    NotReversible,
};

/// a sala de um programa (mestre ou participante)
pub const Room = struct {
    role: Role,
    name: Name,
    identity_name: Name,
    program: Name,
    version: Name,
    sources: [32]u8,
    services: Services,
    password_hash: [32]u8,
    /// (mestre) de onde saem os desafios da senha
    csprng: std.Random.DefaultCsprng = undefined,
    /// (mestre) as senhas erradas por computador
    guard: PasswordGuard = .{},
    /// (mestre) o relógio em milissegundos, que o canal atualiza a cada `poll` (a sala não lê relógio)
    now_ms: i64 = 0,
    transport: Transport,
    border: Border,

    /// o seu número (0 no mestre; no participante, o que o mestre deu)
    self_id: u16 = 0,
    /// no participante: verdadeiro depois de aceito
    joined: bool = false,
    /// os participantes; o índice é o número dele (0 é o mestre)
    members: [max_members]Member = @splat(.{}),
    /// a ordem do último lote aplicado
    last_order: u32 = 0,
    /// a última recusa (o que o aviso de versão diferente mostra)
    last_refusal: Refusal = .{},
    /// a lista "a transmitir"
    pending: changes.Pending = .{},
    history: changes.History = .{},

    events: [event_capacity]Event = undefined,
    event_head: usize = 0,
    event_count: usize = 0,

    /// a fila de trabalho (dividir contas entre os computadores da sala; ver `work.zig`)
    work: work_module.Work = .{},
    /// o arquivo que está chegando (ver `files.zig`) e o número da próxima remessa que sai daqui
    incoming: files.Incoming = .{},
    file_serial: u32 = 0,

    /// onde os pacotes são montados antes de sair
    out: [packet.max_frame]u8 = undefined,

    /// manda um arquivo inteiro em pedaços conferidos pelo SHA-256; quem recebe ganha o aviso `file_received`. O
    /// participante manda ao mestre, que repassa a todos; o mestre manda a todos ou, com `to`, só ao participante `to`
    /// (o avião para quem acabou de entrar)
    pub fn sendFile(room: *Room, name: []const u8, bytes: []const u8, to: ?u16) Error!void {
        if (room.role == .guest and !room.joined) return error.NotInRoom;
        if (to) |member_id| if (room.role != .host or member_id == 0 or member_id >= max_members or room.members[member_id].state != .accepted) return error.NotInRoom;
        if (bytes.len > files.max_file or name.len > files.max_name) return error.TooLarge;
        const digest = files.digestOf(bytes);
        room.file_serial +%= 1;
        var offset: usize = 0;
        while (true) {
            var writer = room.payloadWriter();
            offset += try files.Chunk.write(&writer, room.file_serial, room.self_id, name, digest, bytes, offset);
            switch (room.role) {
                .host => if (to) |member_id| try room.sendFrame(member_id - 1, .file_chunk, writer.position) else try room.broadcast(.file_chunk, writer.position, null),
                .guest => try room.sendFrame(0, .file_chunk, writer.position),
            }
            if (offset >= bytes.len) break;
        }
    }

    /// o último arquivo que chegou inteiro e conferido (vale até começar a chegar outro)
    pub fn receivedFile(room: *const Room) ?files.File {
        return room.incoming.file();
    }

    fn onFileChunk(room: *Room, sender: ?u16, payload: []const u8) !void {
        var reader: packet.Reader = .{ .bytes = payload };
        const chunk = try files.Chunk.read(&reader);
        if (sender) |member_id| {
            // no mestre: o autor tem de ser quem mandou, e o pedaço segue igual para os outros
            if (chunk.author != member_id) return error.WrongRole;
            var writer = room.payloadWriter();
            try writer.raw(payload);
            try room.broadcast(.file_chunk, writer.position, member_id);
        }
        if (try room.incoming.add(chunk)) room.pushEvent(.{ .file_received = chunk.author });
    }

    /// (mestre) manda ao participante `member_id` o contexto da fila de trabalho, em pedaços
    pub fn sendContext(room: *Room, member_id: u16, bytes: []const u8) Error!void {
        if (room.role != .host) return error.WrongRole;
        if (member_id == 0 or member_id >= max_members or room.members[member_id].state != .accepted) return error.NotInRoom;
        if (bytes.len > work_module.max_context) return error.TooLarge;
        var offset: usize = 0;
        while (true) {
            const end = @min(offset + work_module.context_chunk, bytes.len);
            var writer = room.payloadWriter();
            try writer.int(u32, @intCast(bytes.len));
            try writer.int(u32, @intCast(offset));
            try writer.raw(bytes[offset..end]);
            try room.sendFrame(member_id - 1, .work_context, writer.position);
            offset = end;
            if (offset >= bytes.len) break;
        }
    }

    /// (mestre) manda um trabalho ao participante `member_id`
    pub fn sendJob(room: *Room, member_id: u16, job: u32, bytes: []const u8) Error!void {
        if (room.role != .host) return error.WrongRole;
        if (member_id == 0 or member_id >= max_members or room.members[member_id].state != .accepted) return error.NotInRoom;
        if (bytes.len > work_module.max_message) return error.TooLarge;
        var writer = room.payloadWriter();
        try writer.int(u32, job);
        try writer.raw(bytes);
        try room.sendFrame(member_id - 1, .work_job, writer.position);
    }

    /// (participante) devolve ao mestre o resultado do trabalho `job`
    pub fn sendResult(room: *Room, job: u32, bytes: []const u8) Error!void {
        if (room.role != .guest) return error.WrongRole;
        if (!room.joined) return error.NotInRoom;
        if (bytes.len > work_module.max_message) return error.TooLarge;
        var writer = room.payloadWriter();
        try writer.int(u32, job);
        try writer.raw(bytes);
        try room.sendFrame(0, .work_result, writer.position);
    }

    /// prepara a sala como mestre (em `room`, que o programa guarda; a sala é grande demais para a pilha). `seed` são
    /// 32 bytes aleatórios do sistema (`Io.random`): deles saem os desafios da senha
    pub fn host(room: *Room, transport: Transport, border: Border, room_name: []const u8, password: []const u8, identity: Identity, seed: [32]u8) packet.Error!void {
        try room.setup(.host, transport, border, room_name, password, identity);
        room.csprng = .init(seed);
        room.members[0] = .{ .state = .accepted, .name = room.identity_name, .program = room.program };
    }

    /// prepara a sala como participante e manda o pedido de entrada ao mestre (conexão 0)
    pub fn join(room: *Room, transport: Transport, border: Border, room_name: []const u8, password: []const u8, identity: Identity) Error!void {
        try room.setup(.guest, transport, border, room_name, password, identity);
        var writer = room.payloadWriter();
        try writer.text(room.identity_name.slice());
        try writer.text(room.program.slice());
        try writer.text(room.version.slice());
        try writer.raw(&room.sources);
        try writer.int(u8, servicesByte(room.services));
        try room.sendFrame(0, .join_request, writer.position);
    }

    fn setup(room: *Room, role: Role, transport: Transport, border: Border, room_name: []const u8, password: []const u8, identity: Identity) packet.Error!void {
        room.* = .{
            .role = role,
            .name = try .from(room_name),
            .identity_name = try .from(identity.name),
            .program = try .from(identity.program),
            .version = try .from(identity.version),
            .sources = identity.sources,
            .services = identity.services,
            .password_hash = passwordHash(room_name, password),
            .transport = transport,
            .border = border,
        };
    }

    /// o próximo aviso, se há
    pub fn nextEvent(room: *Room) ?Event {
        if (room.event_count == 0) return null;
        const event = room.events[room.event_head];
        room.event_head = (room.event_head + 1) % event_capacity;
        room.event_count -= 1;
        return event;
    }

    fn pushEvent(room: *Room, event: Event) void {
        if (room.event_count == event_capacity) { // cheio: o mais velho sai
            room.event_head = (room.event_head + 1) % event_capacity;
            room.event_count -= 1;
        }
        room.events[(room.event_head + room.event_count) % event_capacity] = event;
        room.event_count += 1;
    }

    /// guarda na lista "a transmitir" uma mudança que o programa já fez no próprio estado
    pub fn record(room: *Room, change: Change) changes.PendingError!void {
        return room.pending.add(change);
    }

    /// descarta a linha `index` da lista e devolve o valor da sala ao programa
    pub fn discard(room: *Room, index: usize) Error!void {
        const line = room.pending.slice()[index].change;
        var reverse = line;
        switch (line.action) {
            .set => {
                reverse.before = line.after;
                reverse.after = line.before;
            },
            .create => reverse.action = .delete,
            .rename => {
                reverse.element = try .from(line.after.text.slice());
                reverse.before = line.after;
                reverse.after = line.before;
            },
            .delete => return error.NotReversible,
        }
        try room.border.apply(&reverse);
        room.pending.remove(index);
    }

    /// manda a lista "a transmitir" (o mestre já dá a ordem e repassa; o participante manda ao mestre) e a esvazia
    pub fn transmit(room: *Room) Error!void {
        if (room.pending.count == 0) return;
        switch (room.role) {
            .guest => {
                if (!room.joined) return error.NotInRoom;
                var start: usize = 0;
                while (start < room.pending.count) {
                    var writer = room.payloadWriter();
                    const sent = try writePendingBatch(&writer, room.pending.slice()[start..]);
                    try room.sendFrame(0, .changes_proposed, writer.position);
                    start += sent;
                }
            },
            .host => {
                var start: usize = 0;
                while (start < room.pending.count) {
                    var writer = room.payloadWriter();
                    room.last_order += 1;
                    try writer.int(u32, room.last_order);
                    try writer.int(u16, 0);
                    const sent = try writePendingBatch(&writer, room.pending.slice()[start..]);
                    for (room.pending.slice()[start..][0..sent]) |line| room.history.append(.{ .order = room.last_order, .author = 0, .change = line.change });
                    try room.broadcast(.changes_ordered, writer.position, null);
                    room.pushEvent(.{ .changes_applied = .{ .order = room.last_order, .author = 0, .count = @intCast(sent) } });
                    start += sent;
                }
            },
        }
        room.pending.clear();
    }

    /// (mestre) deixa entrar quem pediu: manda o número, o estado inteiro e avisa os outros
    pub fn accept(room: *Room, member_id: u16) Error!void {
        if (room.role != .host) return error.WrongRole;
        const member = &room.members[member_id];
        if (member.state != .waiting) return error.NotInRoom;
        member.state = .accepted;
        const connection = member_id - 1;

        var writer = room.payloadWriter();
        try writer.int(u16, member_id);
        try writer.text(room.name.slice());
        try room.sendFrame(connection, .join_accepted, writer.position);

        // o estado inteiro, em quantos pacotes precisar
        var snapshot: SnapshotSender = .{ .room = room, .connection = connection };
        snapshot.begin();
        room.border.forEach(.{ .context = &snapshot, .visit = SnapshotSender.visit });
        try snapshot.flush();
        if (snapshot.failure) |failure| return failure;
        writer = room.payloadWriter();
        try writer.int(u32, room.last_order);
        try room.sendFrame(connection, .snapshot_end, writer.position);

        // quem já está na sala, para ele; e ele, para todos
        for (room.members, 0..) |other, other_id| {
            if (other.state != .accepted or other_id == member_id) continue;
            try room.sendMember(connection, @intCast(other_id), true);
        }
        try room.broadcastMember(member_id, true);
        room.pushEvent(.{ .member_joined = member_id });
    }

    /// (mestre) não deixa entrar quem pediu
    pub fn refuse(room: *Room, member_id: u16) Error!void {
        if (room.role != .host) return error.WrongRole;
        if (room.members[member_id].state != .waiting) return error.NotInRoom;
        room.refuseConnection(member_id - 1, .host);
        room.members[member_id] = .{};
    }

    /// sai da sala (o participante avisa o mestre; o mestre fecha tudo)
    pub fn leave(room: *Room) void {
        switch (room.role) {
            .guest => {
                room.sendFrame(0, .leave, 0) catch {};
                room.transport.close(0);
                room.joined = false;
            },
            .host => for (room.members[1..], 1..) |*member, member_id| {
                if (member.state == .free) continue;
                room.transport.close(@intCast(member_id - 1));
                member.* = .{};
            },
        }
    }

    /// o transporte avisa que a conexão caiu
    pub fn disconnected(room: *Room, connection: u16) void {
        switch (room.role) {
            .guest => {
                room.joined = false;
                room.pushEvent(.{ .member_left = 0 });
            },
            .host => {
                const member_id = connection + 1;
                if (member_id >= max_members) return;
                const was_accepted = room.members[member_id].state == .accepted;
                room.members[member_id] = .{};
                if (was_accepted) {
                    room.broadcastMember(member_id, false) catch {};
                    room.pushEvent(.{ .member_left = member_id });
                }
            },
        }
    }

    /// trata um pacote inteiro que chegou da conexão `connection`; um pacote com defeito fecha a conexão
    pub fn receive(room: *Room, connection: u16, bytes: []const u8) void {
        room.handle(connection, bytes) catch {
            room.pushEvent(.{ .bad_packet = connection });
            room.transport.close(connection);
            room.disconnected(connection);
        };
    }

    fn handle(room: *Room, connection: u16, bytes: []const u8) !void {
        const frame = try packet.decode(bytes);
        var reader: packet.Reader = .{ .bytes = frame.payload };
        switch (room.role) {
            .host => {
                const member_id = connection + 1;
                if (member_id >= max_members) return error.TooLarge;
                switch (frame.header.kind) {
                    .join_request => try room.onJoinRequest(connection, &reader),
                    .join_proof => try room.onJoinProof(connection, &reader),
                    .changes_proposed => {
                        if (room.members[member_id].state != .accepted) return error.WrongRole;
                        try room.onProposed(member_id, frame.payload);
                    },
                    .leave => {
                        room.transport.close(connection);
                        room.disconnected(connection);
                    },
                    .work_result => {
                        if (room.members[member_id].state != .accepted) return error.WrongRole;
                        try room.work.onMessage(member_id, &reader);
                    },
                    .file_chunk => {
                        if (room.members[member_id].state != .accepted) return error.WrongRole;
                        try room.onFileChunk(member_id, frame.payload);
                    },
                    else => return error.UnknownKind,
                }
            },
            .guest => switch (frame.header.kind) {
                .join_challenge => {
                    const nonce = try reader.raw(32);
                    var writer = room.payloadWriter();
                    try writer.raw(&proofHash(room.password_hash, nonce[0..32].*));
                    try room.sendFrame(0, .join_proof, writer.position);
                },
                .join_accepted => {
                    room.self_id = try reader.int(u16);
                    if (room.self_id == 0 or room.self_id >= max_members) return error.TooLarge;
                    room.joined = true;
                    room.members[room.self_id] = .{ .state = .accepted, .name = room.identity_name, .program = room.program };
                    room.pushEvent(.accepted);
                },
                .join_refused => {
                    const reason = std.enums.fromInt(RefuseReason, try reader.int(u8)) orelse .host;
                    room.last_refusal = .{ .reason = reason, .name = try .from(try reader.text()), .version = try .from(try reader.text()) };
                    @memcpy(&room.last_refusal.sources, try reader.raw(32));
                    room.pushEvent(.{ .refused = reason });
                    room.transport.close(0);
                },
                .snapshot => {
                    if (!room.joined) return error.WrongRole;
                    var applier: Applier = .{ .room = room, .author = 0, .snapshot = true };
                    _ = try changes.readBatch(&reader, &applier, Applier.visit);
                },
                .work_context => {
                    if (!room.joined) return error.WrongRole;
                    try room.work.onContext(&reader);
                },
                .work_job => {
                    if (!room.joined) return error.WrongRole;
                    try room.work.onMessage(0, &reader);
                },
                .file_chunk => {
                    if (!room.joined) return error.WrongRole;
                    try room.onFileChunk(null, frame.payload);
                },
                .snapshot_end => {
                    room.last_order = try reader.int(u32);
                    room.pushEvent(.snapshot_done);
                },
                .member => {
                    const member_id = try reader.int(u16);
                    const present = (try reader.int(u8)) != 0;
                    const name = try Name.from(try reader.text());
                    const program = try Name.from(try reader.text());
                    if (member_id >= max_members) return error.TooLarge;
                    if (member_id == room.self_id) return;
                    room.members[member_id] = if (present) .{ .state = .accepted, .name = name, .program = program } else .{};
                    room.pushEvent(if (present) .{ .member_joined = member_id } else .{ .member_left = member_id });
                },
                .changes_ordered => {
                    if (!room.joined) return error.WrongRole;
                    const order = try reader.int(u32);
                    const author = try reader.int(u16);
                    try validateBatch(reader);
                    var applier: Applier = .{ .room = room, .author = author, .order = order };
                    const count = try changes.readBatch(&reader, &applier, Applier.visit);
                    room.last_order = order;
                    room.pushEvent(.{ .changes_applied = .{ .order = order, .author = author, .count = count, .conflicts = applier.conflicts, .failed = applier.failed } });
                },
                else => return error.UnknownKind,
            },
        }
        _ = &reader;
    }

    fn onJoinRequest(room: *Room, connection: u16, reader: *packet.Reader) !void {
        const member_id = connection + 1;
        const name = try Name.from(try reader.text());
        const program = try Name.from(try reader.text());
        const version = try Name.from(try reader.text());
        const sources = try reader.raw(32);
        const services = servicesFromByte(try reader.int(u8));
        if (member_id >= max_members) return room.refuseConnection(connection, .full);
        if (!sharesService(room.services, services)) return room.refuseConnection(connection, .service);
        if (room.members[member_id].state != .free) return error.WrongRole;
        if (room.guard.blocked(room.transport.peer(connection), room.now_ms)) return room.refuseConnection(connection, .blocked);
        if (!std.mem.eql(u8, sources, &room.sources)) {
            room.last_refusal = .{ .reason = .version, .name = name, .version = version };
            @memcpy(&room.last_refusal.sources, sources);
            room.pushEvent(.version_mismatch);
            return room.refuseConnection(connection, .version);
        }
        // a senha não vai no pedido: o mestre manda um número aleatório e quem pediu devolve o HMAC dele com a senha
        // resumida, então copiar o pacote de outra pessoa não serve para entrar
        const member = &room.members[member_id];
        member.* = .{ .state = .challenged, .name = name, .program = program };
        room.csprng.fill(&member.nonce);
        var writer = room.payloadWriter();
        try writer.raw(&member.nonce);
        try room.sendFrame(connection, .join_challenge, writer.position);
    }

    fn onJoinProof(room: *Room, connection: u16, reader: *packet.Reader) !void {
        const member = &room.members[connection + 1];
        if (member.state != .challenged) return error.WrongRole;
        const proof = try reader.raw(32);
        const expected = proofHash(room.password_hash, member.nonce);
        if (!std.crypto.timing_safe.eql([32]u8, proof[0..32].*, expected)) {
            member.* = .{};
            room.guard.fail(room.transport.peer(connection), room.now_ms);
            return room.refuseConnection(connection, .password);
        }
        member.state = .waiting;
        room.pushEvent(.{ .join_request = connection + 1 });
    }

    fn onProposed(room: *Room, author: u16, payload: []const u8) !void {
        try validateBatch(.{ .bytes = payload });
        room.last_order += 1;
        var reader: packet.Reader = .{ .bytes = payload };
        var applier: Applier = .{ .room = room, .author = author, .order = room.last_order };
        const count = try changes.readBatch(&reader, &applier, Applier.visit);

        // repassa a todos com a ordem: ordem, autor e o mesmo lote
        var writer = room.payloadWriter();
        try writer.int(u32, room.last_order);
        try writer.int(u16, author);
        try writer.raw(payload);
        try room.broadcast(.changes_ordered, writer.position, null);
        room.pushEvent(.{ .changes_applied = .{ .order = room.last_order, .author = author, .count = count, .conflicts = applier.conflicts, .failed = applier.failed } });
    }

    fn refuseConnection(room: *Room, connection: u16, reason: RefuseReason) void {
        var writer = room.payloadWriter();
        writer.int(u8, @intFromEnum(reason)) catch unreachable;
        writer.text(room.identity_name.slice()) catch unreachable;
        writer.text(room.version.slice()) catch unreachable;
        writer.raw(&room.sources) catch unreachable;
        room.sendFrame(connection, .join_refused, writer.position) catch {};
        room.transport.close(connection);
    }

    fn sendMember(room: *Room, connection: u16, member_id: u16, present: bool) !void {
        var writer = room.payloadWriter();
        try writer.int(u16, member_id);
        try writer.int(u8, @intFromBool(present));
        try writer.text(room.members[member_id].name.slice());
        try writer.text(room.members[member_id].program.slice());
        try room.sendFrame(connection, .member, writer.position);
    }

    fn broadcastMember(room: *Room, member_id: u16, present: bool) !void {
        var writer = room.payloadWriter();
        try writer.int(u16, member_id);
        try writer.int(u8, @intFromBool(present));
        try writer.text(room.members[member_id].name.slice());
        try writer.text(room.members[member_id].program.slice());
        try room.broadcast(.member, writer.position, member_id);
    }

    /// manda o pacote montado em `out` para todos os aceitos (menos `except`); quem caiu é tirado da sala
    fn broadcast(room: *Room, kind: packet.Kind, payload_length: usize, except: ?u16) !void {
        const bytes = try packet.seal(&room.out, kind, room.self_id, payload_length);
        for (room.members[1..], 1..) |member, member_id| {
            if (member.state != .accepted or (except != null and member_id == except.?)) continue;
            const connection: u16 = @intCast(member_id - 1);
            room.transport.send(connection, bytes) catch {
                room.transport.close(connection);
                room.disconnected(connection);
            };
        }
    }

    fn payloadWriter(room: *Room) packet.Writer {
        return .{ .bytes = room.out[packet.header_size..] };
    }

    fn sendFrame(room: *Room, connection: u16, kind: packet.Kind, payload_length: usize) !void {
        const bytes = try packet.seal(&room.out, kind, room.self_id, payload_length);
        try room.transport.send(connection, bytes);
    }
};

/// o resumo da senha: SHA-256 do nome da sala, um zero e a senha (a senha não anda em claro)
pub fn passwordHash(room_name: []const u8, password: []const u8) [32]u8 {
    var hasher: std.crypto.hash.sha2.Sha256 = .init(.{});
    hasher.update(room_name);
    hasher.update(&.{0});
    hasher.update(password);
    return hasher.finalResult();
}

/// a resposta ao desafio da senha: HMAC-SHA256 do número do mestre, com a senha resumida como chave (RFC 2104)
pub fn proofHash(password_hash: [32]u8, nonce: [32]u8) [32]u8 {
    var out: [32]u8 = undefined;
    std.crypto.auth.hmac.sha2.HmacSha256.create(&out, &nonce, &password_hash);
    return out;
}

/// escreve o quanto couber das linhas num lote; devolve quantas foram
fn writePendingBatch(writer: *packet.Writer, lines: []const changes.PendingLine) packet.Error!usize {
    const count_position = writer.position;
    try writer.int(u16, 0);
    var count: usize = 0;
    for (lines) |line| {
        const before = writer.position;
        line.change.write(writer) catch {
            writer.position = before;
            break;
        };
        count += 1;
        if (count == std.math.maxInt(u16)) break;
    }
    if (count == 0 and lines.len > 0) return error.TooLarge;
    std.mem.writeInt(u16, writer.bytes[count_position..][0..2], @intCast(count), .little);
    return count;
}

/// confere um lote inteiro antes de aplicar qualquer mudança (um lote com defeito não aplica nada)
fn validateBatch(start: packet.Reader) packet.Error!void {
    var reader = start;
    const Ignore = struct {
        fn visit(_: void, _: *const Change) void {}
    };
    _ = try changes.readBatch(&reader, {}, Ignore.visit);
    if (!reader.done()) return error.TooLarge;
}

/// aplica as mudanças de um lote que chegou: as suas próprias já estão no seu estado (só vão para o histórico); as
/// dos outros num campo que você está mexendo viram conflito na sua lista
const Applier = struct {
    room: *Room,
    author: u16,
    order: u32 = 0,
    snapshot: bool = false,
    conflicts: u16 = 0,
    failed: u16 = 0,

    fn visit(applier: *Applier, change: *const Change) void {
        const room = applier.room;
        if (applier.snapshot) {
            room.border.apply(change) catch |err| switch (err) {
                error.AlreadyExists => {},
                else => applier.failed += 1,
            };
            return;
        }
        room.history.append(.{ .order = applier.order, .author = applier.author, .change = change.* });
        if (applier.author == room.self_id) return;
        if (room.pending.markConflict(change)) {
            applier.conflicts += 1;
            return;
        }
        room.border.apply(change) catch {
            applier.failed += 1;
        };
    }
};

/// junta o estado inteiro em pacotes `snapshot` e manda cada um quando enche
const SnapshotSender = struct {
    room: *Room,
    connection: u16,
    writer: packet.Writer = undefined,
    count: u16 = 0,
    failure: ?Error = null,

    fn begin(sender: *SnapshotSender) void {
        sender.writer = sender.room.payloadWriter();
        sender.writer.int(u16, 0) catch unreachable;
        sender.count = 0;
    }

    fn visit(context: *anyopaque, change: *const Change) void {
        const sender: *SnapshotSender = @ptrCast(@alignCast(context));
        if (sender.failure != null) return;
        const before = sender.writer.position;
        change.write(&sender.writer) catch {
            sender.writer.position = before;
            sender.flush() catch |err| {
                sender.failure = err;
                return;
            };
            sender.begin();
            change.write(&sender.writer) catch |err| {
                sender.failure = err;
                return;
            };
        };
        sender.count += 1;
    }

    fn flush(sender: *SnapshotSender) Error!void {
        if (sender.count == 0) return;
        std.mem.writeInt(u16, sender.writer.bytes[0..2], sender.count, .little);
        try sender.room.sendFrame(sender.connection, .snapshot, sender.writer.position);
        sender.count = 0;
    }
};
