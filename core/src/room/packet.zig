//! O pacote da sala: um cabeçalho fixo de 16 bytes e o conteúdo. Tudo o que anda entre os participantes passa por
//! aqui, e nada é aceito sem conferir a marca, a versão do protocolo, o tipo, o tamanho máximo e a soma (CRC-32).
//!
//!   marca "SALA" (u32) · protocolo (u8) · tipo (u8) · remetente (u16) · tamanho (u32) · CRC-32 do conteúdo (u32)
//!
//! Os números vão em little-endian. O tamanho é conferido antes de ler o conteúdo, então um pacote grande demais é
//! recusado sem gastar memória.
const std = @import("std");

/// "SALA" em ASCII, a marca do começo de todo pacote
pub const magic: u32 = std.mem.readInt(u32, "SALA", .little);
/// a versão do protocolo; muda quando o formato muda, e versões diferentes não conversam
pub const protocol_version: u8 = 3;
/// tamanho do cabeçalho em bytes
pub const header_size = 16;
/// maior conteúdo de um pacote (bytes); o resto vai em vários pacotes
pub const max_payload = 60 * 1024;
/// maior pacote inteiro (cabeçalho + conteúdo)
pub const max_frame = header_size + max_payload;

/// o que o pacote leva
pub const Kind = enum(u8) {
    /// quem quer entrar: nome, programa, versão e impressão dos fontes (a senha vem depois, em `join_proof`)
    join_request = 1,
    /// o mestre aceitou: o número do participante e o nome da sala
    join_accepted = 2,
    /// o mestre recusou: o motivo
    join_refused = 3,
    /// quem sai avisa
    leave = 4,
    /// alguém entrou ou saiu (o mestre avisa todos)
    member = 5,
    /// um lote de mudanças que um participante quer transmitir (vai para o mestre)
    changes_proposed = 6,
    /// um lote de mudanças já com o número de ordem do mestre (vai para todos)
    changes_ordered = 7,
    /// um pedaço do estado inteiro, para quem acabou de entrar
    snapshot = 8,
    /// fim do estado inteiro: daqui em diante só chegam lotes em ordem
    snapshot_end = 9,
    /// um pedaço do contexto da fila de trabalho (mestre → quem ajuda): tamanho total, posição, bytes
    work_context = 10,
    /// um trabalho (mestre → quem ajuda): número e bytes
    work_job = 11,
    /// o resultado de um trabalho (quem ajuda → mestre): número e bytes
    work_result = 12,
    /// o desafio do mestre a quem pediu para entrar: um número aleatório só desta conexão
    join_challenge = 13,
    /// a resposta ao desafio: HMAC-SHA256 do número com a senha resumida como chave
    join_proof = 14,
    /// um pedaço de um arquivo (o `.aero`, por exemplo): de quem manda ao mestre, e do mestre a todos (`files.zig`)
    file_chunk = 15,
};

pub const Error = error{
    /// os bytes não começam com "SALA"
    BadMagic,
    /// a outra ponta fala outra versão do protocolo
    ProtocolMismatch,
    /// um tipo que não existe
    UnknownKind,
    /// conteúdo maior que `max_payload`
    TooLarge,
    /// faltam bytes (o pacote ainda não chegou inteiro, ou foi cortado)
    Truncated,
    /// a soma do conteúdo não bate
    BadChecksum,
};

/// o cabeçalho já lido e conferido
pub const Header = struct {
    kind: Kind,
    /// quem mandou: 0 é o mestre, os outros são o número que o mestre deu
    sender: u16,
    /// tamanho do conteúdo
    length: u32,
    checksum: u32,
};

/// lê e confere o cabeçalho (sem o conteúdo): serve para saber quantos bytes ler em seguida
pub fn readHeader(bytes: []const u8) Error!Header {
    if (bytes.len < header_size) return error.Truncated;
    if (std.mem.readInt(u32, bytes[0..4], .little) != magic) return error.BadMagic;
    if (bytes[4] != protocol_version) return error.ProtocolMismatch;
    const kind = std.enums.fromInt(Kind, bytes[5]) orelse return error.UnknownKind;
    const length = std.mem.readInt(u32, bytes[8..12], .little);
    if (length > max_payload) return error.TooLarge;
    return .{
        .kind = kind,
        .sender = std.mem.readInt(u16, bytes[6..8], .little),
        .length = length,
        .checksum = std.mem.readInt(u32, bytes[12..16], .little),
    };
}

/// um pacote inteiro conferido: o cabeçalho e o conteúdo (uma fatia dos mesmos bytes)
pub const Frame = struct {
    header: Header,
    payload: []const u8,
};

/// confere um pacote inteiro (cabeçalho, tamanho e soma) e devolve o conteúdo
pub fn decode(bytes: []const u8) Error!Frame {
    const header = try readHeader(bytes);
    if (bytes.len < header_size + header.length) return error.Truncated;
    const payload = bytes[header_size..][0..header.length];
    if (std.hash.Crc32.hash(payload) != header.checksum) return error.BadChecksum;
    return .{ .header = header, .payload = payload };
}

/// escreve o cabeçalho de `payload` na frente dele: `buffer[0..header_size]` recebe o cabeçalho e o pacote inteiro é
/// `buffer[0 .. header_size + payload.len]` (o conteúdo já tem de estar em `buffer[header_size..]`)
pub fn seal(buffer: []u8, kind: Kind, sender: u16, payload_length: usize) Error![]const u8 {
    if (payload_length > max_payload) return error.TooLarge;
    if (buffer.len < header_size + payload_length) return error.Truncated;
    const payload = buffer[header_size..][0..payload_length];
    std.mem.writeInt(u32, buffer[0..4], magic, .little);
    buffer[4] = protocol_version;
    buffer[5] = @intFromEnum(kind);
    std.mem.writeInt(u16, buffer[6..8], sender, .little);
    std.mem.writeInt(u32, buffer[8..12], @intCast(payload_length), .little);
    std.mem.writeInt(u32, buffer[12..16], std.hash.Crc32.hash(payload), .little);
    return buffer[0 .. header_size + payload_length];
}

/// escreve números e textos curtos no conteúdo de um pacote, sem passar do fim
pub const Writer = struct {
    bytes: []u8,
    position: usize = 0,

    /// um inteiro em little-endian
    pub fn int(writer: *Writer, comptime T: type, value: T) Error!void {
        const size = @sizeOf(T);
        if (writer.position + size > writer.bytes.len) return error.TooLarge;
        std.mem.writeInt(T, writer.bytes[writer.position..][0..size], value, .little);
        writer.position += size;
    }

    /// bytes crus, sem tamanho na frente
    pub fn raw(writer: *Writer, data: []const u8) Error!void {
        if (writer.position + data.len > writer.bytes.len) return error.TooLarge;
        @memcpy(writer.bytes[writer.position..][0..data.len], data);
        writer.position += data.len;
    }

    /// um texto curto: o tamanho (u8) e os bytes
    pub fn text(writer: *Writer, data: []const u8) Error!void {
        if (data.len > 255) return error.TooLarge;
        try writer.int(u8, @intCast(data.len));
        try writer.raw(data);
    }

    /// o que já foi escrito
    pub fn written(writer: *const Writer) []const u8 {
        return writer.bytes[0..writer.position];
    }
};

/// lê o que o `Writer` escreveu; qualquer leitura além do fim é `error.Truncated`
pub const Reader = struct {
    bytes: []const u8,
    position: usize = 0,

    /// um inteiro em little-endian
    pub fn int(reader: *Reader, comptime T: type) Error!T {
        const size = @sizeOf(T);
        if (reader.position + size > reader.bytes.len) return error.Truncated;
        const value = std.mem.readInt(T, reader.bytes[reader.position..][0..size], .little);
        reader.position += size;
        return value;
    }

    /// `count` bytes crus
    pub fn raw(reader: *Reader, count: usize) Error![]const u8 {
        if (reader.position + count > reader.bytes.len) return error.Truncated;
        const data = reader.bytes[reader.position..][0..count];
        reader.position += count;
        return data;
    }

    /// um texto curto (tamanho u8 e os bytes)
    pub fn text(reader: *Reader) Error![]const u8 {
        const length = try reader.int(u8);
        return reader.raw(length);
    }

    /// verdadeiro se tudo foi lido
    pub fn done(reader: *const Reader) bool {
        return reader.position == reader.bytes.len;
    }
};

test "pacote: ida e volta, e cada defeito é recusado" {
    var buffer: [max_frame]u8 = undefined;
    var writer: Writer = .{ .bytes = buffer[header_size..] };
    try writer.int(u32, 1234);
    try writer.text("Variante B");
    const frame_bytes = try seal(&buffer, .changes_proposed, 3, writer.position);

    const frame = try decode(frame_bytes);
    try std.testing.expectEqual(Kind.changes_proposed, frame.header.kind);
    try std.testing.expectEqual(@as(u16, 3), frame.header.sender);
    var reader: Reader = .{ .bytes = frame.payload };
    try std.testing.expectEqual(@as(u32, 1234), try reader.int(u32));
    try std.testing.expectEqualStrings("Variante B", try reader.text());
    try std.testing.expect(reader.done());
    try std.testing.expectError(error.Truncated, reader.int(u8));

    // cortado no meio
    try std.testing.expectError(error.Truncated, decode(frame_bytes[0 .. frame_bytes.len - 1]));
    // um bit trocado no conteúdo
    var damaged = buffer;
    damaged[header_size + 1] ^= 1;
    try std.testing.expectError(error.BadChecksum, decode(damaged[0..frame_bytes.len]));
    // marca, protocolo e tipo
    damaged = buffer;
    damaged[0] = 'X';
    try std.testing.expectError(error.BadMagic, decode(damaged[0..frame_bytes.len]));
    damaged = buffer;
    damaged[4] = protocol_version + 1;
    try std.testing.expectError(error.ProtocolMismatch, decode(damaged[0..frame_bytes.len]));
    damaged = buffer;
    damaged[5] = 200;
    try std.testing.expectError(error.UnknownKind, decode(damaged[0..frame_bytes.len]));
    // tamanho declarado maior que o máximo: recusado só pelo cabeçalho
    damaged = buffer;
    std.mem.writeInt(u32, damaged[8..12], max_payload + 1, .little);
    try std.testing.expectError(error.TooLarge, readHeader(damaged[0..header_size]));
}
