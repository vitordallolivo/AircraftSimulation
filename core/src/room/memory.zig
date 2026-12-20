//! O canal na memória: várias salas no mesmo programa, ligadas sem rede. O nó 0 é o mestre e os outros são
//! participantes; a conexão `c` do mestre é o nó `c + 1`, e a conexão 0 de um participante é o mestre. Os pacotes
//! ficam numa fila até `deliver` entregar, então dá para testar a sala inteira (entrar, recusar, conflito, queda) sem
//! rede e sem threads.
const std = @import("std");
const packet = @import("packet.zig");
const room_module = @import("room.zig");

const Room = room_module.Room;

/// `nodes` salas ligadas na memória, com uma fila de `queue_bytes` bytes
pub fn Network(comptime nodes: usize, comptime queue_bytes: usize) type {
    return struct {
        const Self = @This();

        /// um pacote na fila, ou o aviso de que `from` fechou a conexão (`length == null`)
        const Queued = struct { from: u16, to: u16, start: usize, length: ?usize };

        rooms: [nodes]*Room = undefined,
        links: [nodes]Link = undefined,
        /// `closed_by[guest][0]`: o mestre fechou a conexão com esse participante; `[1]`: o participante fechou
        closed_by: [nodes][2]bool = @splat(.{ false, false }),
        queue: [256]Queued = undefined,
        queue_count: usize = 0,
        bytes: [queue_bytes]u8 = undefined,
        bytes_used: usize = 0,

        /// o transporte de um nó (o contexto aponta para a rede e o número do nó)
        const Link = struct { network: *Self, node: u16 };

        /// liga as salas às posições da rede (chamar antes de `host`/`join`)
        pub fn init(network: *Self, rooms: [nodes]*Room) void {
            network.* = .{ .rooms = rooms };
            for (0..nodes) |node| network.links[node] = .{ .network = network, .node = @intCast(node) };
        }

        /// religa um participante que saiu (para ele entrar de novo)
        pub fn reopen(network: *Self, guest: u16) void {
            network.closed_by[guest] = .{ false, false };
        }

        /// o transporte do nó `node`
        pub fn transport(network: *Self, node: u16) room_module.Transport {
            return .{ .context = &network.links[node], .vtable = &.{ .send = send, .close = close } };
        }

        fn peer(from: u16, connection: u16) u16 {
            return if (from == 0) connection + 1 else 0;
        }

        fn connectionAt(to: u16, from: u16) u16 {
            return if (to == 0) from - 1 else 0;
        }

        /// o participante da ligação entre `a` e `b` (um dos dois é o mestre)
        fn guestOf(a: u16, b: u16) u16 {
            return if (a == 0) b else a;
        }

        /// verdadeiro se `node` já fechou a ligação com o participante `guest`
        fn closedBy(network: *const Self, guest: u16, node: u16) bool {
            return network.closed_by[guest][if (node == 0) 0 else 1];
        }

        fn enqueue(network: *Self, item: Queued) void {
            if (network.queue_count == network.queue.len) @panic("fila da rede na memória cheia");
            network.queue[network.queue_count] = item;
            network.queue_count += 1;
        }

        fn send(context: *anyopaque, connection: u16, data: []const u8) room_module.Transport.SendError!void {
            const link: *Link = @ptrCast(@alignCast(context));
            const network = link.network;
            const to = peer(link.node, connection);
            if (to >= nodes) return error.Disconnected;
            const guest = guestOf(link.node, to);
            if (network.closedBy(guest, link.node) or network.closedBy(guest, to)) return error.Disconnected;
            if (network.bytes_used + data.len > queue_bytes) @panic("fila da rede na memória cheia");
            @memcpy(network.bytes[network.bytes_used..][0..data.len], data);
            network.enqueue(.{ .from = link.node, .to = to, .start = network.bytes_used, .length = data.len });
            network.bytes_used += data.len;
        }

        fn close(context: *anyopaque, connection: u16) void {
            const link: *Link = @ptrCast(@alignCast(context));
            const network = link.network;
            const to = peer(link.node, connection);
            if (to >= nodes) return;
            const guest = guestOf(link.node, to);
            if (network.closedBy(guest, link.node)) return;
            network.closed_by[guest][if (link.node == 0) 0 else 1] = true;
            // como no TCP: o que já foi mandado chega antes do aviso de fechamento
            network.enqueue(.{ .from = link.node, .to = to, .start = 0, .length = null });
        }

        /// entrega tudo o que está na fila (e o que for chegando por causa disso), na ordem
        pub fn deliver(network: *Self) void {
            var index: usize = 0;
            while (index < network.queue_count) : (index += 1) {
                const item = network.queue[index];
                const guest = guestOf(item.from, item.to);
                if (network.closedBy(guest, item.to)) continue; // quem recebe já fechou: não lê mais nada
                const connection = connectionAt(item.to, item.from);
                if (item.length) |length| {
                    network.rooms[item.to].receive(connection, network.bytes[item.start..][0..length]);
                } else {
                    network.closed_by[guest][if (item.to == 0) 0 else 1] = true;
                    network.rooms[item.to].disconnected(connection);
                }
            }
            network.queue_count = 0;
            network.bytes_used = 0;
        }

        /// o pacote `index` da fila, para um teste estragar de propósito
        pub fn queuedBytes(network: *Self, index: usize) []u8 {
            const item = network.queue[index];
            return network.bytes[item.start..][0..item.length.?];
        }
    };
}

// ---------------------------------------------------------------------------------------------------------------
// testes da sala inteira, com três salas na memória

const border = @import("border.zig");
const changes = @import("changes.zig");
const Table = border.SimpleTable(8, 16);

const sources_ok: [32]u8 = @splat(7);

const Fixture = struct {
    network: Network(3, 1 << 20),
    rooms: [3]Room,
    tables: [3]Table,

    fn create() !*Fixture {
        const fixture = try std.testing.allocator.create(Fixture);
        fixture.tables = @splat(.{});
        fixture.network.init(.{ &fixture.rooms[0], &fixture.rooms[1], &fixture.rooms[2] });
        return fixture;
    }

    fn destroy(fixture: *Fixture) void {
        std.testing.allocator.destroy(fixture);
    }

    fn host(fixture: *Fixture) !void {
        try fixture.rooms[0].host(fixture.network.transport(0), fixture.tables[0].border(), "Projeto", "asa", .{ .name = "Vitor", .program = "aerosim", .version = "0.3.2", .sources = sources_ok, .services = .initOne(.aircraft_state) }, @splat(7));
    }

    fn join(fixture: *Fixture, node: u16, password: []const u8, sources: [32]u8) !void {
        try fixture.rooms[node].join(fixture.network.transport(node), fixture.tables[node].border(), "Projeto", password, .{ .name = "Ana", .program = "aerosim", .version = if (sources[0] == 7) "0.3.2" else "0.3.1", .sources = sources, .services = .initOne(.aircraft_state) });
        fixture.network.deliver();
    }

    fn drain(room: *Room) void {
        while (room.nextEvent()) |_| {}
    }
};

test "sala: um programa que não usa nenhum serviço da sala é recusado antes da senha" {
    const fixture = try Fixture.create();
    defer fixture.destroy();
    try fixture.host(); // a sala do aerosim: estado do avião
    try fixture.rooms[1].join(fixture.network.transport(1), fixture.tables[1].border(), "Projeto", "asa", .{ .name = "Conta", .program = "aeroopt", .version = "0.3.2", .sources = sources_ok, .services = .initOne(.work_queue) });
    fixture.network.deliver();
    fixture.network.deliver();
    try std.testing.expectEqual(room_module.Event{ .refused = .service }, fixture.rooms[1].nextEvent().?);
    try std.testing.expect(fixture.rooms[0].nextEvent() == null); // o mestre nem vê o pedido
    try std.testing.expect(room_module.sharesService(.initMany(&.{ .aircraft_state, .files }), .initOne(.files)));
    try std.testing.expectEqual(@as(u8, 0b010), room_module.servicesByte(.initOne(.work_queue)));
    try std.testing.expect(room_module.servicesFromByte(0b101).contains(.files));
}

test "sala: entrar recebe o estado inteiro; mudanças chegam a todos na mesma ordem" {
    const fixture = try Fixture.create();
    defer fixture.destroy();
    // o mestre já tem uma variante antes de abrir
    try fixture.tables[0].applyChange(&.{ .action = .create, .kind = try .from("variante"), .element = try .from("A") });
    _ = try fixture.tables[0].edit("variante", "A", "envergadura", .{ .number = 1.5 });
    try fixture.host();

    try fixture.join(1, "asa", sources_ok);
    try std.testing.expectEqual(room_module.Event{ .join_request = 1 }, fixture.rooms[0].nextEvent().?);
    try fixture.rooms[0].accept(1);
    fixture.network.deliver();
    try std.testing.expectEqual(room_module.Event.accepted, fixture.rooms[1].nextEvent().?);
    try std.testing.expect(fixture.tables[1].get("variante", "A", "envergadura").?.eql(.{ .number = 1.5 }));

    try fixture.join(2, "asa", sources_ok);
    try fixture.rooms[0].accept(2);
    fixture.network.deliver();
    try std.testing.expect(fixture.rooms[2].joined);
    try std.testing.expectEqual(room_module.Member.State.accepted, fixture.rooms[2].members[1].state); // sabe do outro

    // o participante 1 muda e transmite: o mestre ordena e todos ficam iguais
    try fixture.rooms[1].record(try fixture.tables[1].edit("variante", "A", "envergadura", .{ .number = 1.62 }));
    try fixture.rooms[1].transmit();
    fixture.network.deliver(); // proposta -> mestre
    fixture.network.deliver(); // ordenada -> todos
    for (&fixture.tables) |*table| try std.testing.expect(table.get("variante", "A", "envergadura").?.eql(.{ .number = 1.62 }));
    for (&fixture.rooms) |*room| try std.testing.expectEqual(@as(u32, 1), room.last_order);
    try std.testing.expectEqual(@as(usize, 1), fixture.rooms[2].history.len());
    try std.testing.expectEqual(@as(u16, 1), fixture.rooms[2].history.at(0).author);

    // o mestre também transmite: ordem 2
    try fixture.rooms[0].record(try fixture.tables[0].edit("variante", "A", "corda", .{ .number = 0.3 }));
    try fixture.rooms[0].transmit();
    fixture.network.deliver();
    for (&fixture.tables) |*table| try std.testing.expect(table.get("variante", "A", "corda").?.eql(.{ .number = 0.3 }));
    for (&fixture.rooms) |*room| try std.testing.expectEqual(@as(u32, 2), room.last_order);
}

test "sala: senha errada e versão diferente são recusadas; o mestre pode recusar" {
    const fixture = try Fixture.create();
    defer fixture.destroy();
    try fixture.host();

    try fixture.join(1, "errada", sources_ok);
    fixture.network.deliver();
    try std.testing.expectEqual(room_module.Event{ .refused = .password }, fixture.rooms[1].nextEvent().?);
    try std.testing.expect(fixture.rooms[0].nextEvent() == null); // o mestre nem é incomodado

    try fixture.join(2, "asa", @splat(9));
    fixture.network.deliver();
    try std.testing.expectEqual(room_module.Event{ .refused = .version }, fixture.rooms[2].nextEvent().?);
    // os dois lados sabem a versão do outro, para o aviso
    try std.testing.expectEqualStrings("0.3.2", fixture.rooms[2].last_refusal.version.slice());
    try std.testing.expectEqualStrings("Vitor", fixture.rooms[2].last_refusal.name.slice());
    try std.testing.expectEqual(room_module.Event.version_mismatch, fixture.rooms[0].nextEvent().?);
    try std.testing.expectEqualStrings("0.3.1", fixture.rooms[0].last_refusal.version.slice());
    try std.testing.expectEqualStrings("090909", &fixture.rooms[0].last_refusal.shortSources());

    // de novo, certo (depois da espera de 1 s pela senha errada), e o mestre recusa
    fixture.rooms[0].now_ms += 1_000;
    fixture.network.reopen(1);
    _ = fixture.rooms[1].nextEvent(); // o aviso de que a conexão fechou
    try fixture.join(1, "asa", sources_ok);
    try fixture.rooms[0].refuse(1);
    fixture.network.deliver();
    try std.testing.expectEqual(room_module.Event{ .refused = .host }, fixture.rooms[1].nextEvent().?);
}

test "sala: a prova da senha copiada de outra entrada não serve; quem não foi aceito não recebe nada" {
    const fixture = try Fixture.create();
    defer fixture.destroy();
    try fixture.tables[0].applyChange(&.{ .action = .create, .kind = try .from("variante"), .element = try .from("A") });
    try fixture.host();

    // Ana entra com a senha certa, mas o mestre ainda não aceitou
    try fixture.join(1, "asa", sources_ok);
    try std.testing.expectEqual(room_module.Event{ .join_request = 1 }, fixture.rooms[0].nextEvent().?);
    const copied = room_module.proofHash(room_module.passwordHash("Projeto", "asa"), fixture.rooms[0].members[1].nonce);

    // quem escutou a rede não sabe a senha (a tentativa dele é recusada) e então repete o pedido e a prova de Ana pela
    // conexão 1 (nó 2): o desafio novo é outro número
    try fixture.join(2, "não sei", sources_ok);
    fixture.network.deliver();
    try std.testing.expectEqual(room_module.Event{ .refused = .password }, fixture.rooms[2].nextEvent().?);
    fixture.network.reopen(2);
    fixture.rooms[0].now_ms += 1_000; // a espera pela senha errada
    var buffer: [packet.max_frame]u8 = undefined;
    var writer: packet.Writer = .{ .bytes = buffer[packet.header_size..] };
    try writer.text("Intruso");
    try writer.text("aerosim");
    try writer.text("0.3.2");
    try writer.raw(&sources_ok);
    try writer.int(u8, room_module.servicesByte(.initOne(.aircraft_state)));
    fixture.rooms[0].receive(1, try packet.seal(&buffer, .join_request, 0, writer.position));
    try std.testing.expectEqual(room_module.Member.State.challenged, fixture.rooms[0].members[2].state);
    try std.testing.expect(!std.mem.eql(u8, &fixture.rooms[0].members[1].nonce, &fixture.rooms[0].members[2].nonce));
    writer = .{ .bytes = buffer[packet.header_size..] };
    try writer.raw(&copied);
    fixture.rooms[0].receive(1, try packet.seal(&buffer, .join_proof, 0, writer.position));
    try std.testing.expectEqual(room_module.Member.State.free, fixture.rooms[0].members[2].state);
    try std.testing.expect(fixture.rooms[0].nextEvent() == null); // o mestre nem vê o pedido

    // o mestre transmite antes de aceitar Ana: nada chega a ela
    fixture.network.deliver();
    try fixture.rooms[0].record(try fixture.tables[0].edit("variante", "A", "corda", .{ .number = 0.3 }));
    try fixture.rooms[0].transmit();
    fixture.network.deliver();
    try std.testing.expect(!fixture.rooms[1].joined);
    try std.testing.expect(fixture.tables[1].get("variante", "A", "corda") == null);
    try std.testing.expectEqual(@as(u32, 0), fixture.rooms[1].last_order);
}

test "sala: cada senha errada faz esperar o dobro, e depois de 10 o computador fica bloqueado" {
    const fixture = try Fixture.create();
    defer fixture.destroy();
    try fixture.host();
    fixture.rooms[0].now_ms = 1_000;

    try fixture.join(1, "errada", sources_ok);
    fixture.network.deliver();
    try std.testing.expectEqual(room_module.Event{ .refused = .password }, fixture.rooms[1].nextEvent().?);
    // logo em seguida, mesmo com a senha certa: tem de esperar 1 s
    fixture.network.reopen(1);
    _ = fixture.rooms[1].nextEvent();
    try fixture.join(1, "asa", sources_ok);
    try std.testing.expectEqual(room_module.Event{ .refused = .blocked }, fixture.rooms[1].nextEvent().?);
    // passado 1 s, a certa entra
    fixture.rooms[0].now_ms += 1_000;
    fixture.network.reopen(1);
    _ = fixture.rooms[1].nextEvent();
    try fixture.join(1, "asa", sources_ok);
    try std.testing.expectEqual(room_module.Event{ .join_request = 1 }, fixture.rooms[0].nextEvent().?);

    var guard: room_module.PasswordGuard = .{};
    var now: i64 = 0;
    for (0..room_module.PasswordGuard.max_failures) |failure| {
        try std.testing.expect(!guard.blocked(42, now));
        guard.fail(42, now);
        try std.testing.expect(guard.blocked(42, now)); // espera 1, 2, 4... s
        now += @as(i64, 1000) << @intCast(failure);
    }
    try std.testing.expect(guard.blocked(42, now + 1_000_000_000)); // bloqueado de vez
    try std.testing.expect(!guard.blocked(43, now)); // os outros computadores não
}

test "sala: quem está mexendo no mesmo campo fica com conflito, não é atropelado" {
    const fixture = try Fixture.create();
    defer fixture.destroy();
    try fixture.tables[0].applyChange(&.{ .action = .create, .kind = try .from("variante"), .element = try .from("A") });
    _ = try fixture.tables[0].edit("variante", "A", "envergadura", .{ .number = 1.5 });
    try fixture.host();
    try fixture.join(1, "asa", sources_ok);
    try fixture.rooms[0].accept(1);
    fixture.network.deliver();
    Fixture.drain(&fixture.rooms[1]);

    // o participante mexe (sem transmitir) e o mestre transmite o mesmo campo
    try fixture.rooms[1].record(try fixture.tables[1].edit("variante", "A", "envergadura", .{ .number = 1.8 }));
    try fixture.rooms[0].record(try fixture.tables[0].edit("variante", "A", "envergadura", .{ .number = 1.7 }));
    try fixture.rooms[0].transmit();
    fixture.network.deliver();

    const applied = fixture.rooms[1].nextEvent().?.changes_applied;
    try std.testing.expectEqual(@as(u16, 1), applied.conflicts);
    try std.testing.expect(fixture.tables[1].get("variante", "A", "envergadura").?.eql(.{ .number = 1.8 })); // o seu valor fica
    const line = fixture.rooms[1].pending.slice()[0];
    try std.testing.expect(line.conflict);
    try std.testing.expect(line.change.before.eql(.{ .number = 1.7 })); // o "antes" agora é o valor da sala

    // descartar a linha devolve o valor da sala
    try fixture.rooms[1].discard(0);
    try std.testing.expect(fixture.tables[1].get("variante", "A", "envergadura").?.eql(.{ .number = 1.7 }));
}

test "sala: pacote estragado fecha a conexão e não aplica nada; quem sai é avisado" {
    const fixture = try Fixture.create();
    defer fixture.destroy();
    try fixture.tables[0].applyChange(&.{ .action = .create, .kind = try .from("variante"), .element = try .from("A") });
    try fixture.host();
    try fixture.join(1, "asa", sources_ok);
    try fixture.join(2, "asa", sources_ok);
    try fixture.rooms[0].accept(1);
    try fixture.rooms[0].accept(2);
    fixture.network.deliver();
    Fixture.drain(&fixture.rooms[0]);
    Fixture.drain(&fixture.rooms[2]);

    try fixture.rooms[1].record(try fixture.tables[1].edit("variante", "A", "x", .{ .integer = 1 }));
    try fixture.rooms[1].transmit();
    fixture.network.queuedBytes(0)[packet.header_size + 3] ^= 0xFF; // estraga o conteúdo
    fixture.network.deliver();
    try std.testing.expectEqual(room_module.Event{ .bad_packet = 0 }, fixture.rooms[0].nextEvent().?);
    try std.testing.expectEqual(room_module.Event{ .member_left = 1 }, fixture.rooms[0].nextEvent().?);
    try std.testing.expect(fixture.tables[0].get("variante", "A", "x") == null);
    fixture.network.deliver(); // o aviso de saída chega ao outro
    try std.testing.expectEqual(room_module.Event{ .member_left = 1 }, fixture.rooms[2].nextEvent().?);
    try std.testing.expectEqual(room_module.Member.State.free, fixture.rooms[2].members[1].state);
}

test "sala: a fila de trabalho leva o contexto grande, os trabalhos e os resultados" {
    const fixture = try Fixture.create();
    defer fixture.destroy();
    try fixture.host();
    try fixture.join(1, "asa", sources_ok);
    try fixture.rooms[0].accept(1);
    fixture.network.deliver();
    Fixture.drain(&fixture.rooms[0]);
    Fixture.drain(&fixture.rooms[1]);

    // um contexto maior que um pacote vai em pedaços e chega igual
    const context = try std.testing.allocator.alloc(u8, 150_000);
    defer std.testing.allocator.free(context);
    for (context, 0..) |*byte, i| byte.* = @truncate(i *% 31);
    try fixture.rooms[0].sendContext(1, context);
    try fixture.rooms[0].sendJob(1, 7, "avião 7");
    fixture.network.deliver();
    try std.testing.expectEqualSlices(u8, context, fixture.rooms[1].work.contextBytes());
    var message: @import("work.zig").Message = .{};
    try std.testing.expect(fixture.rooms[1].work.take(&message));
    try std.testing.expectEqual(@as(u32, 7), message.job);
    try std.testing.expectEqualStrings("avião 7", message.data());

    // quem ajuda devolve com o mesmo número; o mestre sabe de quem veio
    try fixture.rooms[1].sendResult(7, "nota 85");
    fixture.network.deliver();
    try std.testing.expect(fixture.rooms[0].work.take(&message));
    try std.testing.expectEqual(@as(u32, 7), message.job);
    try std.testing.expectEqual(@as(u16, 1), message.member);
    try std.testing.expectEqualStrings("nota 85", message.data());
    // só o mestre manda trabalho, e só a quem está na sala
    try std.testing.expectError(error.WrongRole, fixture.rooms[1].sendJob(0, 1, "x"));
    try std.testing.expectError(error.NotInRoom, fixture.rooms[0].sendJob(2, 1, "x"));
}

test "sala: um arquivo de um participante chega inteiro ao mestre e aos outros, conferido pelo SHA-256" {
    const fixture = try Fixture.create();
    defer fixture.destroy();
    try fixture.host();
    for ([_]u16{ 1, 2 }) |guest| {
        try fixture.join(guest, "asa", sources_ok);
        try fixture.rooms[0].accept(guest);
        fixture.network.deliver();
    }
    for (&fixture.rooms) |*room| Fixture.drain(room);

    // o .aero de 150 kB vai em pedaços: participante 1 → mestre → participante 2
    const aircraft = try std.testing.allocator.alloc(u8, 150_000);
    defer std.testing.allocator.free(aircraft);
    for (aircraft, 0..) |*byte, i| byte.* = @truncate(i *% 13 +% 5);
    try fixture.rooms[1].sendFile("Aura.aero", aircraft, null);
    fixture.network.deliver(); // pedaços -> mestre (e o mestre já repassa)
    fixture.network.deliver(); // repasse -> participante 2
    for ([_]usize{ 0, 2 }) |index| {
        try std.testing.expectEqual(room_module.Event{ .file_received = 1 }, fixture.rooms[index].nextEvent().?);
        const received = fixture.rooms[index].receivedFile().?;
        try std.testing.expectEqualStrings("Aura.aero", received.name);
        try std.testing.expectEqualSlices(u8, aircraft, received.bytes);
    }
    // quem mandou não recebe de volta
    try std.testing.expect(fixture.rooms[1].nextEvent() == null);

    // o mestre manda a todos
    try fixture.rooms[0].sendFile("perfil.dat", "S1223\n1.0 0.0\n", null);
    fixture.network.deliver();
    for ([_]usize{ 1, 2 }) |index| {
        try std.testing.expectEqual(room_module.Event{ .file_received = 0 }, fixture.rooms[index].nextEvent().?);
        try std.testing.expectEqualStrings("S1223\n1.0 0.0\n", fixture.rooms[index].receivedFile().?.bytes);
    }

    // ou só a um (o avião para quem acabou de entrar)
    try fixture.rooms[0].sendFile("só.aero", "x", 2);
    fixture.network.deliver();
    try std.testing.expect(fixture.rooms[1].nextEvent() == null);
    try std.testing.expectEqual(room_module.Event{ .file_received = 0 }, fixture.rooms[2].nextEvent().?);
    try std.testing.expectError(error.NotInRoom, fixture.rooms[0].sendFile("x", "x", 5));
}
