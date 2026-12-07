//! Mandar um arquivo inteiro pela sala (o `.aero` do avião, com o projeto, os perfis e as hélices dentro). O arquivo
//! vai em pedaços de até `chunk_size` bytes; cada pedaço leva o número da remessa, quem mandou, o tamanho total, a
//! posição, o SHA-256 do arquivo inteiro e o nome. Quem recebe junta os pedaços em ordem numa memória fixa e, no
//! último, confere o SHA-256: só um arquivo que bate vira o aviso `file_received`; um que não bate é jogado fora.
//!
//!   pedaço   remessa (u32) · autor (u16) · total (u32) · posição (u32) · SHA-256 (32) · nome (texto) · bytes
//!
//! O CRC-32 de cada pacote já pega um pedaço estragado no caminho; o SHA-256 confere que o arquivo montado é o mesmo
//! que saiu (nenhum pedaço faltou, trocou de lugar ou veio de outra remessa). Não diz quem gravou o arquivo: isso só
//! uma assinatura diria, e o `.aero` não é assinado.
const std = @import("std");
const packet = @import("packet.zig");
const changes = @import("changes.zig");

/// maior arquivo (bytes)
pub const max_file = 4 * 1024 * 1024;
/// maior nome de arquivo (bytes)
pub const max_name = 128;
/// bytes do arquivo por pedaço (o resto do pacote é o cabeçalho do pedaço)
pub const chunk_size = packet.max_payload - 64 - max_name;

pub const Name = changes.Text(max_name);

pub const Error = error{
    /// arquivo ou nome maior que o que cabe
    TooLarge,
    /// pedaço fora de ordem, de outra remessa, ou passando do tamanho anunciado
    BadChunk,
};

/// o resumo do arquivo inteiro, que vai em cada pedaço
pub fn digestOf(bytes: []const u8) [32]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    return digest;
}

/// o cabeçalho de um pedaço, lido do pacote
pub const Chunk = struct {
    serial: u32,
    author: u16,
    total: u32,
    offset: u32,
    digest: [32]u8,
    name: []const u8,
    bytes: []const u8,

    /// lê um pedaço (`reader` no começo do conteúdo do pacote); confere os tamanhos, não o resumo
    pub fn read(reader: *packet.Reader) (packet.Error || Error)!Chunk {
        const serial = try reader.int(u32);
        const author = try reader.int(u16);
        const total = try reader.int(u32);
        const offset = try reader.int(u32);
        const digest = (try reader.raw(32))[0..32].*;
        const name = try reader.text();
        if (total > max_file or name.len > max_name) return error.TooLarge;
        const bytes = reader.bytes[reader.position..];
        reader.position = reader.bytes.len;
        if (@as(u64, offset) + bytes.len > total) return error.BadChunk;
        return .{ .serial = serial, .author = author, .total = total, .offset = offset, .digest = digest, .name = name, .bytes = bytes };
    }

    /// escreve o pedaço `offset` de `bytes` (até `chunk_size`); devolve quantos bytes do arquivo foram
    pub fn write(writer: *packet.Writer, serial: u32, author: u16, name: []const u8, digest: [32]u8, bytes: []const u8, offset: usize) (packet.Error || Error)!usize {
        if (bytes.len > max_file or name.len > max_name) return error.TooLarge;
        const end = @min(offset + chunk_size, bytes.len);
        try writer.int(u32, serial);
        try writer.int(u16, author);
        try writer.int(u32, @intCast(bytes.len));
        try writer.int(u32, @intCast(offset));
        try writer.raw(&digest);
        try writer.text(name);
        try writer.raw(bytes[offset..end]);
        return end - offset;
    }
};

/// o arquivo que está chegando (um por vez: uma remessa nova no meio de outra descarta a anterior)
pub const Incoming = struct {
    bytes: [max_file]u8 = undefined,
    length: usize = 0,
    total: usize = 0,
    serial: u32 = 0,
    author: u16 = 0,
    digest: [32]u8 = @splat(0),
    name: Name = .{},
    /// a remessa chegou inteira e o resumo bateu: `file()` vale até a próxima começar
    complete: bool = false,
    /// remessas jogadas fora (resumo diferente ou pedaço fora de ordem)
    rejected: usize = 0,

    /// junta um pedaço; devolve verdadeiro quando o arquivo fechou e o resumo bateu
    pub fn add(incoming: *Incoming, chunk: Chunk) Error!bool {
        if (chunk.offset == 0) {
            incoming.* = .{ .rejected = incoming.rejected, .serial = chunk.serial, .author = chunk.author, .total = chunk.total, .digest = chunk.digest };
            incoming.name = Name.from(chunk.name) catch return error.TooLarge;
        } else if (incoming.complete or chunk.serial != incoming.serial or chunk.author != incoming.author or chunk.offset != incoming.length or chunk.total != incoming.total) {
            incoming.rejected += 1;
            return error.BadChunk;
        }
        @memcpy(incoming.bytes[chunk.offset..][0..chunk.bytes.len], chunk.bytes);
        incoming.length = chunk.offset + chunk.bytes.len;
        if (incoming.length < incoming.total) return false;
        if (!std.mem.eql(u8, &digestOf(incoming.bytes[0..incoming.length]), &incoming.digest)) {
            incoming.rejected += 1;
            incoming.length = 0;
            return false;
        }
        incoming.complete = true;
        return true;
    }

    /// o arquivo que chegou inteiro (nome e bytes), ou nulo
    pub fn file(incoming: *const Incoming) ?File {
        if (!incoming.complete) return null;
        return .{ .name = incoming.name.slice(), .bytes = incoming.bytes[0..incoming.length], .author = incoming.author };
    }
};

/// um arquivo recebido
pub const File = struct { name: []const u8, bytes: []const u8, author: u16 };

test "o arquivo vai em pedaços e volta igual; um byte trocado é recusado pelo SHA-256" {
    const allocator = std.testing.allocator;
    const original = try allocator.alloc(u8, 3 * chunk_size + 1234);
    defer allocator.free(original);
    for (original, 0..) |*byte, i| byte.* = @truncate(i *% 31 +% 7);
    const digest = digestOf(original);
    const incoming = try allocator.create(Incoming);
    defer allocator.destroy(incoming);
    incoming.* = .{};
    var buffer: [packet.max_payload]u8 = undefined;
    var offset: usize = 0;
    var pieces: usize = 0;
    var finished = false;
    while (offset < original.len) : (pieces += 1) {
        var writer: packet.Writer = .{ .bytes = &buffer };
        offset += try Chunk.write(&writer, 7, 2, "avião.aero", digest, original, offset);
        var reader: packet.Reader = .{ .bytes = writer.written() };
        finished = try incoming.add(try Chunk.read(&reader));
    }
    try std.testing.expectEqual(@as(usize, 4), pieces);
    try std.testing.expect(finished);
    const received = incoming.file().?;
    try std.testing.expectEqualStrings("avião.aero", received.name);
    try std.testing.expectEqual(@as(u16, 2), received.author);
    try std.testing.expectEqualSlices(u8, original, received.bytes);

    // o mesmo arquivo com um byte trocado no caminho (depois do CRC): o resumo não bate e nada é entregue
    offset = 0;
    finished = false;
    while (offset < original.len) {
        var writer: packet.Writer = .{ .bytes = &buffer };
        offset += try Chunk.write(&writer, 8, 2, "avião.aero", digest, original, offset);
        if (offset == original.len) buffer[writer.position - 1] ^= 0xff;
        var reader: packet.Reader = .{ .bytes = writer.written() };
        finished = try incoming.add(try Chunk.read(&reader));
    }
    try std.testing.expect(!finished);
    try std.testing.expect(incoming.file() == null);
    try std.testing.expectEqual(@as(usize, 1), incoming.rejected);
}

test "pedaço fora de ordem e arquivo grande demais são recusados" {
    const incoming = try std.testing.allocator.create(Incoming);
    defer std.testing.allocator.destroy(incoming);
    incoming.* = .{};
    const data = "abcdef";
    const digest = digestOf(data);
    var buffer: [512]u8 = undefined;
    var writer: packet.Writer = .{ .bytes = &buffer };
    try writer.int(u32, 1);
    try writer.int(u16, 0);
    try writer.int(u32, 6);
    try writer.int(u32, 3); // começa no meio: não há remessa aberta com 3 bytes
    try writer.raw(&digest);
    try writer.text("x.aero");
    try writer.raw("def");
    var reader: packet.Reader = .{ .bytes = writer.written() };
    try std.testing.expectError(error.BadChunk, incoming.add(try Chunk.read(&reader)));

    var big: packet.Writer = .{ .bytes = &buffer };
    try big.int(u32, 1);
    try big.int(u16, 0);
    try big.int(u32, max_file + 1);
    try big.int(u32, 0);
    try big.raw(&digest);
    try big.text("x.aero");
    var big_reader: packet.Reader = .{ .bytes = big.written() };
    try std.testing.expectError(error.TooLarge, Chunk.read(&big_reader));
}
