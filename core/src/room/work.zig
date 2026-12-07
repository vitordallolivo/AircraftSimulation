//! A fila de trabalho da sala: dividir contas entre os computadores. O mestre manda a cada participante o contexto (o
//! que todas as contas precisam, uma vez, em pedaços) e depois um trabalho por vez (um número e uns bytes); quem
//! ajuda faz a conta e devolve o resultado com o mesmo número. A sala não sabe o que é a conta: o contexto, o
//! trabalho e o resultado são só bytes, que o programa monta e lê (no aeroopt: o problema, os valores de um avião e a
//! nota dele). Quem cai no meio de um trabalho não devolve nada; quem mandou percebe pela saída do participante
//! (`Room.members`) e refaz a conta em casa.
//!
//! Tudo em memória fixa: um contexto de até `max_context` bytes e uma fila de `queue_capacity` mensagens de até
//! `max_message` bytes. O que chega é conferido pelo pacote (marca, tamanho, CRC) e o tamanho declarado do contexto
//! é conferido antes de copiar.
const std = @import("std");
const packet = @import("packet.zig");

/// maior contexto (bytes): o problema inteiro, com o projeto embutido
pub const max_context = 1024 * 1024;
/// maior trabalho ou resultado (bytes)
pub const max_message = 4096;
/// mensagens que esperam o programa ler
pub const queue_capacity = 64;
/// conteúdo de um pedaço do contexto (o resto do pacote é o cabeçalho do pedaço)
pub const context_chunk = packet.max_payload - 16;

pub const Error = error{
    /// contexto ou mensagem maior que o que cabe
    TooLarge,
    /// pedaço do contexto fora de ordem ou de outro contexto
    BadChunk,
};

/// um trabalho (no participante) ou um resultado (no mestre)
pub const Message = struct {
    /// quem mandou (no mestre, o participante; no participante, 0)
    member: u16 = 0,
    /// o número do trabalho, igual no pedido e no resultado
    job: u32 = 0,
    length: u16 = 0,
    bytes: [max_message]u8 = undefined,

    /// o conteúdo
    pub fn data(message: *const Message) []const u8 {
        return message.bytes[0..message.length];
    }
};

/// o lado da fila de trabalho que mora em cada sala
pub const Work = struct {
    /// (participante) o contexto que o mestre mandou
    context: [max_context]u8 = undefined,
    context_length: usize = 0,
    context_expected: usize = 0,
    /// (participante) o contexto chegou inteiro; muda de número a cada contexto novo
    context_serial: u32 = 0,
    context_ready: bool = false,

    queue: [queue_capacity]Message = undefined,
    head: usize = 0,
    count: usize = 0,
    /// mensagens que não couberam na fila (o programa demorou a ler)
    dropped: usize = 0,

    /// o contexto que chegou inteiro (vazio enquanto não chega)
    pub fn contextBytes(work: *const Work) []const u8 {
        return if (work.context_ready) work.context[0..work.context_length] else &.{};
    }

    /// tira a mensagem mais velha da fila (copia em `out`); falso se não há
    pub fn take(work: *Work, out: *Message) bool {
        if (work.count == 0) return false;
        out.* = work.queue[work.head];
        work.head = (work.head + 1) % queue_capacity;
        work.count -= 1;
        return true;
    }

    /// um pedaço do contexto: tamanho total, posição e os bytes
    pub fn onContext(work: *Work, reader: *packet.Reader) (Error || packet.Error)!void {
        const total = try reader.int(u32);
        const offset = try reader.int(u32);
        const chunk = reader.bytes[reader.position..];
        if (total > max_context) return error.TooLarge;
        if (offset == 0) {
            work.context_expected = total;
            work.context_length = 0;
            work.context_ready = false;
        }
        if (offset != work.context_length or total != work.context_expected or offset + chunk.len > total) return error.BadChunk;
        @memcpy(work.context[offset..][0..chunk.len], chunk);
        work.context_length += chunk.len;
        if (work.context_length == total) {
            work.context_ready = true;
            work.context_serial +%= 1;
        }
    }

    /// um trabalho (participante) ou um resultado (mestre) chegou de `member`
    pub fn onMessage(work: *Work, member: u16, reader: *packet.Reader) (Error || packet.Error)!void {
        const job = try reader.int(u32);
        const content = reader.bytes[reader.position..];
        if (content.len > max_message) return error.TooLarge;
        if (work.count == queue_capacity) {
            work.dropped += 1;
            return;
        }
        const slot = &work.queue[(work.head + work.count) % queue_capacity];
        slot.member = member;
        slot.job = job;
        slot.length = @intCast(content.len);
        @memcpy(slot.bytes[0..content.len], content);
        work.count += 1;
    }
};

test "fila de trabalho: o contexto chega em pedaços e as mensagens saem na ordem" {
    const work = try std.testing.allocator.create(Work);
    defer std.testing.allocator.destroy(work);
    work.* = .{};
    var whole: [100]u8 = undefined;
    for (&whole, 0..) |*byte, i| byte.* = @intCast(i);
    var payload: [128]u8 = undefined;
    for ([_][2]usize{ .{ 0, 60 }, .{ 60, 100 } }) |range| {
        var writer: packet.Writer = .{ .bytes = &payload };
        try writer.int(u32, 100);
        try writer.int(u32, @intCast(range[0]));
        try writer.raw(whole[range[0]..range[1]]);
        var reader: packet.Reader = .{ .bytes = writer.written() };
        try work.onContext(&reader);
    }
    try std.testing.expectEqualSlices(u8, &whole, work.contextBytes());
    // um pedaço fora de ordem é recusado
    var writer: packet.Writer = .{ .bytes = &payload };
    try writer.int(u32, 100);
    try writer.int(u32, 30);
    try writer.raw(whole[0..10]);
    var reader: packet.Reader = .{ .bytes = writer.written() };
    try std.testing.expectError(error.BadChunk, work.onContext(&reader));

    for (0..3) |job| {
        var message_writer: packet.Writer = .{ .bytes = &payload };
        try message_writer.int(u32, @intCast(job));
        try message_writer.raw("abc");
        var message_reader: packet.Reader = .{ .bytes = message_writer.written() };
        try work.onMessage(2, &message_reader);
    }
    var out: Message = .{};
    for (0..3) |job| {
        try std.testing.expect(work.take(&out));
        try std.testing.expectEqual(@as(u32, @intCast(job)), out.job);
        try std.testing.expectEqual(@as(u16, 2), out.member);
        try std.testing.expectEqualStrings("abc", out.data());
    }
    try std.testing.expect(!work.take(&out));
}
