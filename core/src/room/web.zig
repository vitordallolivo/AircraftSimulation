//! A página e o WebSocket da sala. O mestre (sempre o app instalado) serve, na mesma porta TCP da sala, a página do
//! programa para o navegador (os arquivos do site em wasm) e aceita o WebSocket dela, que leva os mesmos pacotes da
//! sala. Quem está no navegador entra sem instalar nada: abre `http://<ip do mestre>:<porta>/` e a página conecta em
//! `ws://<ip do mestre>:<porta>/sala`.
//!
//! Aqui ficam só as contas, sem rede: ler o pedido HTTP, a chave do aperto de mão do WebSocket (RFC 6455, seção
//! 4.2.2), os quadros (RFC 6455, seção 5.2) e o tipo de cada arquivo. Quem usa é a `lan.zig`.
const std = @import("std");

/// o caminho do WebSocket da sala
pub const socket_path = "/sala";
/// o maior pedido HTTP aceito (linha + cabeçalhos)
pub const max_request = 4096;
/// o texto fixo que a RFC 6455 junta à chave do navegador antes do SHA-1
const handshake_guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";

/// os primeiros bytes de uma conexão que é de um navegador (um pacote da sala começa com "SALA")
pub fn looksHttp(first: []const u8) bool {
    return std.mem.startsWith(u8, first, "GET ");
}

/// onde acaba o pedido (depois da linha vazia), ou nulo se ainda não chegou inteiro
pub fn requestEnd(bytes: []const u8) ?usize {
    const at = std.mem.indexOf(u8, bytes, "\r\n\r\n") orelse return null;
    return at + 4;
}

/// o que interessa de um pedido HTTP
pub const Request = struct {
    /// o caminho pedido, sem a parte depois de "?"
    path: []const u8,
    /// a chave do aperto de mão, quando o navegador quer um WebSocket
    websocket_key: ?[]const u8 = null,
    /// o endereço que o navegador usou ("192.168.0.10:47800")
    host: []const u8 = "",
    /// a página que abriu o WebSocket ("http://192.168.0.10:47800"); o navegador sempre manda
    origin: ?[]const u8 = null,

    /// verdadeiro se o WebSocket veio da própria página do mestre (ou de um programa, que não manda `Origin`). Uma
    /// página de outro site aberta no navegador de alguém da rede não consegue falar com a sala
    pub fn sameOrigin(request: Request) bool {
        const origin = request.origin orelse return true;
        return std.mem.startsWith(u8, origin, "http://") and std.mem.eql(u8, origin["http://".len..], request.host);
    }
};

/// lê a linha do pedido e os cabeçalhos; só GET é aceito
pub fn parseRequest(bytes: []const u8) error{BadRequest}!Request {
    var lines = std.mem.splitSequence(u8, bytes, "\r\n");
    const first = lines.next() orelse return error.BadRequest;
    var words = std.mem.splitScalar(u8, first, ' ');
    if (!std.mem.eql(u8, words.next() orelse "", "GET")) return error.BadRequest;
    const target = words.next() orelse return error.BadRequest;
    if (!std.mem.startsWith(u8, words.next() orelse "", "HTTP/1.")) return error.BadRequest;
    var request: Request = .{ .path = target[0 .. std.mem.indexOfScalar(u8, target, '?') orelse target.len] };
    var upgrade = false;
    while (lines.next()) |line| {
        if (line.len == 0) break;
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse return error.BadRequest;
        const name = std.mem.trim(u8, line[0..colon], " ");
        const value = std.mem.trim(u8, line[colon + 1 ..], " \t");
        if (std.ascii.eqlIgnoreCase(name, "Sec-WebSocket-Key")) request.websocket_key = value;
        if (std.ascii.eqlIgnoreCase(name, "Host")) request.host = value;
        if (std.ascii.eqlIgnoreCase(name, "Origin")) request.origin = value;
        if (std.ascii.eqlIgnoreCase(name, "Upgrade") and std.ascii.eqlIgnoreCase(value, "websocket")) upgrade = true;
    }
    if (!upgrade) request.websocket_key = null;
    return request;
}

/// a resposta do aperto de mão: base64(SHA-1(chave + guid)) (RFC 6455, seção 4.2.2, item 5.4)
pub fn acceptKey(key: []const u8, out: *[28]u8) []const u8 {
    var sha = std.crypto.hash.Sha1.init(.{});
    sha.update(key);
    sha.update(handshake_guid);
    var digest: [20]u8 = undefined;
    sha.final(&digest);
    return std.base64.standard.Encoder.encode(out, &digest);
}

/// a resposta HTTP que aceita o WebSocket
pub fn handshake(key: []const u8, buffer: []u8) error{NoSpaceLeft}![]const u8 {
    var accept: [28]u8 = undefined;
    return std.fmt.bufPrint(buffer, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n" ++
        "Sec-WebSocket-Accept: {s}\r\n\r\n", .{acceptKey(key, &accept)});
}

/// o cabeçalho de um arquivo servido. Os dois "Cross-Origin" deixam a página usar threads no navegador
/// (SharedArrayBuffer só existe com eles)
pub fn fileHeader(content_type: []const u8, length: u64, buffer: []u8) error{NoSpaceLeft}![]const u8 {
    return std.fmt.bufPrint(buffer, "HTTP/1.1 200 OK\r\nContent-Type: {s}\r\nContent-Length: {d}\r\n" ++
        "Cross-Origin-Opener-Policy: same-origin\r\nCross-Origin-Embedder-Policy: require-corp\r\n" ++
        "Cache-Control: no-cache\r\nConnection: close\r\n\r\n", .{ content_type, length });
}

/// a resposta de um arquivo que não existe (ou de um pedido recusado)
pub const not_found = "HTTP/1.1 404 Not Found\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: 15\r\n" ++
    "Connection: close\r\n\r\nNão encontrado";
/// a resposta a um WebSocket aberto por uma página de outro site
pub const forbidden = "HTTP/1.1 403 Forbidden\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: 8\r\n" ++
    "Connection: close\r\n\r\nProibido";

/// o tipo do arquivo pela extensão
pub fn contentType(path: []const u8) []const u8 {
    const extension = std.fs.path.extension(path);
    const types = [_]struct { []const u8, []const u8 }{
        .{ ".html", "text/html; charset=utf-8" },
        .{ ".js", "text/javascript; charset=utf-8" },
        .{ ".wasm", "application/wasm" },
        .{ ".css", "text/css; charset=utf-8" },
        .{ ".json", "application/json" },
        .{ ".png", "image/png" },
        .{ ".svg", "image/svg+xml" },
        .{ ".ico", "image/x-icon" },
        .{ ".txt", "text/plain; charset=utf-8" },
    };
    for (types) |entry| if (std.ascii.eqlIgnoreCase(extension, entry[0])) return entry[1];
    return "application/octet-stream";
}

/// o caminho do arquivo dentro da pasta do site, ou nulo se o pedido tenta sair dela; "/" vira "index.html"
pub fn sitePath(request_path: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, request_path, "/")) return null;
    const relative = request_path[1..];
    if (relative.len == 0) return "index.html";
    // `\` e `:` são separador e unidade no Windows ("C:/..." sairia da pasta); `%` seria um caminho codificado
    if (std.mem.indexOfAny(u8, relative, "\\%:") != null) return null;
    var parts = std.mem.splitScalar(u8, relative, '/');
    while (parts.next()) |part| if (part.len == 0 or std.mem.eql(u8, part, "..") or std.mem.eql(u8, part, ".")) return null;
    return relative;
}

/// o tipo de um quadro do WebSocket (RFC 6455, seção 5.2)
pub const Opcode = enum(u4) {
    continuation = 0,
    text = 1,
    binary = 2,
    close = 8,
    ping = 9,
    pong = 10,
    _,
};

/// o cabeçalho de um quadro já lido
pub const FrameHeader = struct {
    final: bool,
    opcode: Opcode,
    /// a máscara (todo quadro do navegador vem mascarado; os do mestre não)
    mask: ?[4]u8,
    length: u64,
};

/// quantos bytes tem o cabeçalho, sabendo os dois primeiros
pub fn frameHeaderSize(first: [2]u8) usize {
    const length_bytes: usize = switch (first[1] & 0x7f) {
        126 => 2,
        127 => 8,
        else => 0,
    };
    const mask_bytes: usize = if (first[1] & 0x80 != 0) 4 else 0;
    return 2 + length_bytes + mask_bytes;
}

/// lê o cabeçalho de um quadro (`bytes` com `frameHeaderSize` bytes)
pub fn readFrameHeader(bytes: []const u8) error{BadFrame}!FrameHeader {
    if (bytes.len < 2 or bytes.len != frameHeaderSize(bytes[0..2].*)) return error.BadFrame;
    if (bytes[0] & 0x70 != 0) return error.BadFrame; // sem extensões
    const short = bytes[1] & 0x7f;
    var position: usize = 2;
    const length: u64 = switch (short) {
        126 => blk: {
            position += 2;
            break :blk std.mem.readInt(u16, bytes[2..4], .big);
        },
        127 => blk: {
            position += 8;
            break :blk std.mem.readInt(u64, bytes[2..10], .big);
        },
        else => short,
    };
    return .{
        .final = bytes[0] & 0x80 != 0,
        .opcode = @enumFromInt(@as(u4, @truncate(bytes[0]))),
        .mask = if (bytes[1] & 0x80 != 0) bytes[position..][0..4].* else null,
        .length = length,
    };
}

/// tira a máscara de um pedaço do conteúdo; `offset` é onde o pedaço começa dentro do quadro
pub fn unmask(mask: [4]u8, offset: u64, data: []u8) void {
    for (data, 0..) |*byte, i| byte.* ^= mask[@intCast((offset + i) % 4)];
}

/// escreve o cabeçalho de um quadro final do mestre (sem máscara)
pub fn writeFrameHeader(opcode: Opcode, length: u64, out: *[10]u8) []const u8 {
    out[0] = 0x80 | @as(u8, @intFromEnum(opcode));
    if (length < 126) {
        out[1] = @intCast(length);
        return out[0..2];
    }
    if (length <= std.math.maxInt(u16)) {
        out[1] = 126;
        std.mem.writeInt(u16, out[2..4], @intCast(length), .big);
        return out[0..4];
    }
    out[1] = 127;
    std.mem.writeInt(u64, out[2..10], length, .big);
    return out[0..10];
}

test "aperto de mão: a chave do exemplo da RFC 6455" {
    var out: [28]u8 = undefined;
    // RFC 6455, seção 1.3: "dGhlIHNhbXBsZSBub25jZQ==" -> "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="
    try std.testing.expectEqualStrings("s3pPLMBiTxaQ9kYGzzhZRbK+xOo=", acceptKey("dGhlIHNhbXBsZSBub25jZQ==", &out));
    var buffer: [256]u8 = undefined;
    const response = try handshake("dGhlIHNhbXBsZSBub25jZQ==", &buffer);
    try std.testing.expect(std.mem.indexOf(u8, response, "Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n") != null);
}

test "pedido HTTP: página, WebSocket e caminhos recusados" {
    const page = try parseRequest("GET /aeroopt.wasm?v=3 HTTP/1.1\r\nHost: 192.168.0.5:47800\r\n\r\n");
    try std.testing.expectEqualStrings("/aeroopt.wasm", page.path);
    try std.testing.expect(page.websocket_key == null);
    const socket = try parseRequest("GET /sala HTTP/1.1\r\nHost: x\r\nupgrade: WebSocket\r\nConnection: Upgrade\r\n" ++
        "Sec-WebSocket-Key: abc==\r\nSec-WebSocket-Version: 13\r\n\r\n");
    try std.testing.expectEqualStrings("abc==", socket.websocket_key.?);
    try std.testing.expect(socket.sameOrigin()); // sem Origin: um programa
    const own = try parseRequest("GET /sala HTTP/1.1\r\nHost: 10.0.0.2:47800\r\nOrigin: http://10.0.0.2:47800\r\n\r\n");
    try std.testing.expect(own.sameOrigin());
    const other = try parseRequest("GET /sala HTTP/1.1\r\nHost: 10.0.0.2:47800\r\nOrigin: https://site.qualquer\r\n\r\n");
    try std.testing.expect(!other.sameOrigin());
    try std.testing.expectError(error.BadRequest, parseRequest("POST / HTTP/1.1\r\n\r\n"));
    try std.testing.expect(looksHttp("GET /"));
    try std.testing.expect(!looksHttp("SALA"));
    try std.testing.expectEqual(@as(?usize, 4 + 14), requestEnd("GET / HTTP/1.1\r\n\r\nresto"));

    try std.testing.expectEqualStrings("index.html", sitePath("/").?);
    try std.testing.expectEqualStrings("js/app.js", sitePath("/js/app.js").?);
    try std.testing.expect(sitePath("/../segredo") == null);
    try std.testing.expect(sitePath("/a//b") == null);
    try std.testing.expect(sitePath("/%2e%2e/x") == null);
    try std.testing.expect(sitePath("/..\\segredo") == null);
    try std.testing.expect(sitePath("/a\\b") == null);
    try std.testing.expect(sitePath("/C:/Windows/win.ini") == null);
    try std.testing.expectEqualStrings("application/wasm", contentType("aeroopt.wasm"));
    try std.testing.expectEqualStrings("application/octet-stream", contentType("dados.bin"));
}

test "quadros: o do navegador (mascarado) e o do mestre, nos três tamanhos" {
    // exemplo da RFC 6455, seção 5.7: "Hello" mascarado
    var masked = [_]u8{ 0x81, 0x85, 0x37, 0xfa, 0x21, 0x3d, 0x7f, 0x9f, 0x4d, 0x51, 0x58 };
    const size = frameHeaderSize(masked[0..2].*);
    try std.testing.expectEqual(@as(usize, 6), size);
    const header = try readFrameHeader(masked[0..size]);
    try std.testing.expect(header.final);
    try std.testing.expectEqual(Opcode.text, header.opcode);
    try std.testing.expectEqual(@as(u64, 5), header.length);
    unmask(header.mask.?, 0, masked[size..]);
    try std.testing.expectEqualStrings("Hello", masked[size..]);

    var out: [10]u8 = undefined;
    for ([_]u64{ 5, 300, 70_000 }) |length| {
        const written = writeFrameHeader(.binary, length, &out);
        try std.testing.expectEqual(frameHeaderSize(written[0..2].*), written.len);
        const back = try readFrameHeader(written);
        try std.testing.expectEqual(length, back.length);
        try std.testing.expectEqual(Opcode.binary, back.opcode);
        try std.testing.expect(back.mask == null);
    }
    try std.testing.expectError(error.BadFrame, readFrameHeader(&.{ 0xc2, 0x00 })); // bit de extensão
}
