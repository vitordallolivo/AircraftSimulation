//! A assinatura das entregas sem depender do `ssh-keygen`: a chave Ed25519 do PC (no formato do OpenSSH, a mesma
//! que a linha de comando `aircraftsim-repo` cria) e o formato SSHSIG que o git usa com `gpg.format=ssh`.
//!
//! O git chama o programa de `gpg.ssh.program` com os argumentos do `ssh-keygen -Y`; `run` responde a eles:
//!
//!     -Y sign -n git -f <chave> <arquivo>           grava <arquivo>.sig
//!     -Y find-principals -f <assinantes> -s <sig>   imprime os nomes da lista com a chave da assinatura
//!     -Y verify -n git -f <assinantes> -I <nome> -s <sig>   (dados na entrada) "Good "git" signature for ..."
//!     -Y check-novalidate -n git -s <sig>           (dados na entrada) confere sem a lista
//!
//! Formatos: PROTOCOL.sshsig e PROTOCOL.key do OpenSSH (openssh-portable, arquivos `PROTOCOL.sshsig` e
//! `PROTOCOL.key`); a saída do verify segue a que o git lê (`gpg-interface.c`, `parse_ssh_output`).
const std = @import("std");

const Ed25519 = std.crypto.sign.Ed25519;
const base64 = std.base64.standard;

pub const Error = error{ BadKey, BadSignature, WrongNamespace, UnknownSigner, Unsupported };

pub const key_type = "ssh-ed25519";
const private_magic = "openssh-key-v1\x00";
const private_begin = "-----BEGIN OPENSSH PRIVATE KEY-----";
const private_end = "-----END OPENSSH PRIVATE KEY-----";
const signature_begin = "-----BEGIN SSH SIGNATURE-----";
const signature_end = "-----END SSH SIGNATURE-----";
const hash_name = "sha512";

/// a chave do PC
pub const Key = struct {
    pair: Ed25519.KeyPair,
    comment: []const u8 = "",

    /// gera uma chave nova
    pub fn generate(io: std.Io, comment: []const u8) Key {
        return .{ .pair = Ed25519.KeyPair.generate(io), .comment = comment };
    }

    /// a pública como o OpenSSH escreve (`ssh-ed25519 AAAA... comentário`)
    pub fn publicLine(key: Key, memory: std.mem.Allocator) ![]const u8 {
        const blob = try publicBlob(memory, key.pair.public_key.toBytes());
        return std.fmt.allocPrint(memory, "{s} {s}{s}{s}\n", .{ key_type, try encode(memory, blob), if (key.comment.len > 0) " " else "", key.comment });
    }

    /// a privada no formato do OpenSSH, sem senha
    pub fn privateText(key: Key, memory: std.mem.Allocator, check: u32) ![]const u8 {
        var section: std.ArrayList(u8) = .empty;
        try putInt(memory, &section, check);
        try putInt(memory, &section, check);
        try putString(memory, &section, key_type);
        try putString(memory, &section, &key.pair.public_key.toBytes());
        try putString(memory, &section, &key.pair.secret_key.toBytes());
        try putString(memory, &section, key.comment);
        var pad: u8 = 1;
        while (section.items.len % 8 != 0) : (pad += 1) try section.append(memory, pad);
        var body: std.ArrayList(u8) = .empty;
        try body.appendSlice(memory, private_magic);
        try putString(memory, &body, "none");
        try putString(memory, &body, "none");
        try putString(memory, &body, "");
        try putInt(memory, &body, 1);
        try putString(memory, &body, try publicBlob(memory, key.pair.public_key.toBytes()));
        try putString(memory, &body, section.items);
        return armor(memory, private_begin, private_end, body.items);
    }

    /// lê a privada do OpenSSH (só Ed25519 sem senha)
    pub fn parsePrivate(memory: std.mem.Allocator, text: []const u8) !Key {
        const body = try unarmor(memory, text, private_begin, private_end);
        if (!std.mem.startsWith(u8, body, private_magic)) return error.BadKey;
        var reader: Reader = .{ .data = body[private_magic.len..] };
        if (!std.mem.eql(u8, try reader.string(), "none")) return error.Unsupported; // com senha
        _ = try reader.string();
        _ = try reader.string();
        if (try reader.int() != 1) return error.Unsupported;
        _ = try reader.string();
        var section: Reader = .{ .data = try reader.string() };
        if (try section.int() != try section.int()) return error.BadKey;
        if (!std.mem.eql(u8, try section.string(), key_type)) return error.Unsupported;
        _ = try section.string();
        const secret = try section.string();
        if (secret.len != Ed25519.SecretKey.encoded_length) return error.BadKey;
        const comment = try section.string();
        const pair = Ed25519.KeyPair.fromSecretKey(try Ed25519.SecretKey.fromBytes(secret[0..Ed25519.SecretKey.encoded_length].*)) catch return error.BadKey;
        return .{ .pair = pair, .comment = comment };
    }
};

/// o blob da chave pública (`string "ssh-ed25519"`, `string chave`)
pub fn publicBlob(memory: std.mem.Allocator, public: [32]u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try putString(memory, &out, key_type);
    try putString(memory, &out, &public);
    return out.items;
}

/// a impressão da chave como o OpenSSH mostra (`SHA256:...`, base64 sem `=`)
pub fn fingerprint(memory: std.mem.Allocator, blob: []const u8) ![]const u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(blob, &digest, .{});
    const encoder = std.base64.standard_no_pad.Encoder;
    const text = try memory.alloc(u8, encoder.calcSize(digest.len));
    _ = encoder.encode(text, &digest);
    return std.fmt.allocPrint(memory, "SHA256:{s}", .{text});
}

/// o texto que se assina: `SSHSIG`, o espaço de nomes, o reservado, o hash e o SHA-512 da mensagem
fn signedData(memory: std.mem.Allocator, namespace: []const u8, message: []const u8) ![]const u8 {
    var digest: [64]u8 = undefined;
    std.crypto.hash.sha2.Sha512.hash(message, &digest, .{});
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(memory, "SSHSIG");
    try putString(memory, &out, namespace);
    try putString(memory, &out, "");
    try putString(memory, &out, hash_name);
    try putString(memory, &out, &digest);
    return out.items;
}

/// assina `message` no espaço de nomes `namespace` (o git usa "git"); devolve o texto armado
pub fn sign(memory: std.mem.Allocator, key: Key, namespace: []const u8, message: []const u8) ![]const u8 {
    const signature = key.pair.sign(try signedData(memory, namespace, message), null) catch return error.BadKey;
    var signature_blob: std.ArrayList(u8) = .empty;
    try putString(memory, &signature_blob, key_type);
    try putString(memory, &signature_blob, &signature.toBytes());
    var body: std.ArrayList(u8) = .empty;
    try body.appendSlice(memory, "SSHSIG");
    try putInt(memory, &body, 1);
    try putString(memory, &body, try publicBlob(memory, key.pair.public_key.toBytes()));
    try putString(memory, &body, namespace);
    try putString(memory, &body, "");
    try putString(memory, &body, hash_name);
    try putString(memory, &body, signature_blob.items);
    return armor(memory, signature_begin, signature_end, body.items);
}

/// uma assinatura lida
pub const Parsed = struct { public_blob: []const u8, public: [32]u8, namespace: []const u8, hash: []const u8, signature: [64]u8 };

/// lê o texto armado de uma assinatura
pub fn parse(memory: std.mem.Allocator, text: []const u8) !Parsed {
    const body = try unarmor(memory, text, signature_begin, signature_end);
    if (!std.mem.startsWith(u8, body, "SSHSIG")) return error.BadSignature;
    var reader: Reader = .{ .data = body[6..] };
    if (try reader.int() != 1) return error.Unsupported;
    const blob = try reader.string();
    const namespace = try reader.string();
    _ = try reader.string();
    const hash = try reader.string();
    var signature_reader: Reader = .{ .data = try reader.string() };
    var key_reader: Reader = .{ .data = blob };
    if (!std.mem.eql(u8, try key_reader.string(), key_type)) return error.Unsupported;
    if (!std.mem.eql(u8, try signature_reader.string(), key_type)) return error.Unsupported;
    const public = try key_reader.string();
    const signature = try signature_reader.string();
    if (public.len != 32 or signature.len != 64) return error.BadSignature;
    return .{ .public_blob = blob, .public = public[0..32].*, .namespace = namespace, .hash = hash, .signature = signature[0..64].* };
}

/// confere a assinatura de `message` (sem olhar quem assinou)
pub fn verify(memory: std.mem.Allocator, parsed: Parsed, namespace: []const u8, message: []const u8) !void {
    if (!std.mem.eql(u8, parsed.namespace, namespace)) return error.WrongNamespace;
    if (!std.mem.eql(u8, parsed.hash, hash_name) and !std.mem.eql(u8, parsed.hash, "sha256")) return error.Unsupported;
    var digest_buffer: [64]u8 = undefined;
    const digest: []const u8 = if (std.mem.eql(u8, parsed.hash, "sha256")) blk: {
        std.crypto.hash.sha2.Sha256.hash(message, digest_buffer[0..32], .{});
        break :blk digest_buffer[0..32];
    } else blk: {
        std.crypto.hash.sha2.Sha512.hash(message, &digest_buffer, .{});
        break :blk &digest_buffer;
    };
    var data: std.ArrayList(u8) = .empty;
    try data.appendSlice(memory, "SSHSIG");
    try putString(memory, &data, parsed.namespace);
    try putString(memory, &data, "");
    try putString(memory, &data, parsed.hash);
    try putString(memory, &data, digest);
    const public = Ed25519.PublicKey.fromBytes(parsed.public) catch return error.BadSignature;
    Ed25519.Signature.fromBytes(parsed.signature).verify(data.items, public) catch return error.BadSignature;
}

/// os nomes da lista de assinantes (`allowed_signers`) que têm a chave `blob` e aceitam o espaço de nomes
pub fn principalsOf(memory: std.mem.Allocator, signers: []const u8, blob: []const u8, namespace: []const u8) ![]const []const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    const wanted = try encode(memory, blob);
    var lines = std.mem.tokenizeAny(u8, signers, "\r\n");
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t");
        if (line.len == 0 or line[0] == '#') continue;
        var words = std.mem.tokenizeAny(u8, line, " \t");
        const principals = words.next() orelse continue;
        var namespaces_ok = true;
        var found = false;
        while (words.next()) |word| {
            if (std.mem.startsWith(u8, word, "namespaces=")) {
                const list = std.mem.trim(u8, word["namespaces=".len..], "\"");
                namespaces_ok = false;
                var items = std.mem.splitScalar(u8, list, ',');
                while (items.next()) |item| namespaces_ok = namespaces_ok or std.mem.eql(u8, item, namespace);
            } else if (std.mem.eql(u8, word, key_type)) {
                const body = words.next() orelse break;
                found = std.mem.eql(u8, body, wanted);
                break;
            }
        }
        if (!found or !namespaces_ok) continue;
        var each = std.mem.splitScalar(u8, principals, ',');
        while (each.next()) |name| try names.append(memory, name);
    }
    return names.items;
}

/// o que o programa de assinatura responde a uma chamada do git (`-Y ...`): a saída e o código de saída
pub const Outcome = struct { output: []const u8 = "", code: u8 = 0 };

/// responde aos argumentos do `ssh-keygen -Y` que o git usa; `input` é a entrada (os dados no verify)
pub fn run(memory: std.mem.Allocator, io: std.Io, arguments: []const []const u8, input: []const u8) !Outcome {
    var operation: []const u8 = "";
    var namespace: []const u8 = "git";
    var file: []const u8 = "";
    var principal: []const u8 = "";
    var signature_path: []const u8 = "";
    var rest: std.ArrayList([]const u8) = .empty;
    var index: usize = 0;
    while (index < arguments.len) : (index += 1) {
        const argument = arguments[index];
        const value = if (index + 1 < arguments.len) arguments[index + 1] else "";
        if (std.mem.eql(u8, argument, "-Y")) {
            operation = value;
            index += 1;
        } else if (std.mem.eql(u8, argument, "-n")) {
            namespace = value;
            index += 1;
        } else if (std.mem.eql(u8, argument, "-f")) {
            file = value;
            index += 1;
        } else if (std.mem.eql(u8, argument, "-I")) {
            principal = value;
            index += 1;
        } else if (std.mem.eql(u8, argument, "-s")) {
            signature_path = value;
            index += 1;
        } else if (std.mem.eql(u8, argument, "-O") or std.mem.eql(u8, argument, "-U")) {
            if (std.mem.eql(u8, argument, "-O")) index += 1; // opções do OpenSSH (verify-time...): não fazem diferença aqui
        } else try rest.append(memory, argument);
    }
    const cwd = std.Io.Dir.cwd();
    if (std.mem.eql(u8, operation, "sign")) {
        // o git pode passar a pública (`user.signingkey` = `chave.pub`): a privada é o mesmo caminho sem `.pub`
        const private_path = if (std.mem.endsWith(u8, file, ".pub")) file[0 .. file.len - 4] else file;
        const key_text = cwd.readFileAlloc(io, private_path, memory, .limited(1 << 16)) catch return .{ .output = "não achei a chave\n", .code = 1 };
        const key = Key.parsePrivate(memory, key_text) catch return .{ .output = "a chave não abriu (só Ed25519 sem senha)\n", .code = 1 };
        for (rest.items) |path| {
            const data = cwd.readFileAlloc(io, path, memory, .limited(1 << 30)) catch return .{ .output = "não li o arquivo\n", .code = 1 };
            const signed = try sign(memory, key, namespace, data);
            const target = try std.fmt.allocPrint(memory, "{s}.sig", .{path});
            cwd.writeFile(io, .{ .sub_path = target, .data = signed }) catch return .{ .output = "não gravei a assinatura\n", .code = 1 };
        }
        if (rest.items.len == 0) return .{ .output = try sign(memory, key, namespace, input) };
        return .{};
    }
    const signature_text = cwd.readFileAlloc(io, signature_path, memory, .limited(1 << 16)) catch return .{ .output = "não li a assinatura\n", .code = 255 };
    const parsed = parse(memory, signature_text) catch return .{ .output = "assinatura ilegível\n", .code = 255 };
    const print = try fingerprint(memory, parsed.public_blob);
    if (std.mem.eql(u8, operation, "find-principals")) {
        const signers = cwd.readFileAlloc(io, file, memory, .limited(1 << 20)) catch return .{ .code = 1 };
        const names = try principalsOf(memory, signers, parsed.public_blob, namespace);
        if (names.len == 0) return .{ .code = 1 };
        return .{ .output = try std.mem.join(memory, "\n", names) };
    }
    if (std.mem.eql(u8, operation, "check-novalidate")) {
        verify(memory, parsed, namespace, input) catch return .{ .output = "Signature verification failed\n", .code = 255 };
        return .{ .output = try std.fmt.allocPrint(memory, "Good \"{s}\" signature with ED25519 key {s}\n", .{ namespace, print }) };
    }
    if (std.mem.eql(u8, operation, "verify")) {
        const signers = cwd.readFileAlloc(io, file, memory, .limited(1 << 20)) catch return .{ .code = 255 };
        const names = try principalsOf(memory, signers, parsed.public_blob, namespace);
        var allowed = false;
        for (names) |name| allowed = allowed or std.mem.eql(u8, name, principal);
        verify(memory, parsed, namespace, input) catch return .{ .output = "Signature verification failed\n", .code = 255 };
        if (!allowed) return .{ .output = "Could not verify signature: signer not in the allowed list\n", .code = 255 };
        return .{ .output = try std.fmt.allocPrint(memory, "Good \"{s}\" signature for {s} with ED25519 key {s}\n", .{ namespace, principal, print }) };
    }
    return .{ .output = "operação não suportada\n", .code = 2 };
}

// ------------------------------------------------------------------ texto binário do OpenSSH

fn putInt(memory: std.mem.Allocator, out: *std.ArrayList(u8), value: u32) !void {
    var bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &bytes, value, .big);
    try out.appendSlice(memory, &bytes);
}

fn putString(memory: std.mem.Allocator, out: *std.ArrayList(u8), value: []const u8) !void {
    try putInt(memory, out, @intCast(value.len));
    try out.appendSlice(memory, value);
}

const Reader = struct {
    data: []const u8,
    position: usize = 0,

    fn int(reader: *Reader) !u32 {
        if (reader.position + 4 > reader.data.len) return error.BadKey;
        const value = std.mem.readInt(u32, reader.data[reader.position..][0..4], .big);
        reader.position += 4;
        return value;
    }

    fn string(reader: *Reader) ![]const u8 {
        const length = try reader.int();
        if (reader.position + length > reader.data.len) return error.BadKey;
        const value = reader.data[reader.position .. reader.position + length];
        reader.position += length;
        return value;
    }
};

fn encode(memory: std.mem.Allocator, data: []const u8) ![]const u8 {
    const text = try memory.alloc(u8, base64.Encoder.calcSize(data.len));
    _ = base64.Encoder.encode(text, data);
    return text;
}

fn armor(memory: std.mem.Allocator, begin: []const u8, end: []const u8, body: []const u8) ![]const u8 {
    const text = try encode(memory, body);
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(memory, begin);
    try out.append(memory, '\n');
    var start: usize = 0;
    while (start < text.len) : (start += 70) {
        try out.appendSlice(memory, text[start..@min(text.len, start + 70)]);
        try out.append(memory, '\n');
    }
    try out.appendSlice(memory, end);
    try out.append(memory, '\n');
    return out.items;
}

fn unarmor(memory: std.mem.Allocator, text: []const u8, begin: []const u8, end: []const u8) ![]const u8 {
    const first = std.mem.indexOf(u8, text, begin) orelse return error.BadKey;
    const last = std.mem.indexOfPos(u8, text, first, end) orelse return error.BadKey;
    var compact: std.ArrayList(u8) = .empty;
    for (text[first + begin.len .. last]) |char| if (!std.ascii.isWhitespace(char)) try compact.append(memory, char);
    const size = base64.Decoder.calcSizeForSlice(compact.items) catch return error.BadKey;
    const out = try memory.alloc(u8, size);
    base64.Decoder.decode(out, compact.items) catch return error.BadKey;
    return out;
}

test "assina e confere no formato do OpenSSH (e a chave vai e volta)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const key: Key = .{ .pair = try Ed25519.KeyPair.generateDeterministic(@splat(7)), .comment = "teste" };
    const again = try Key.parsePrivate(memory, try key.privateText(memory, 0x1234));
    try std.testing.expectEqualSlices(u8, &key.pair.public_key.toBytes(), &again.pair.public_key.toBytes());
    const signed = try sign(memory, again, "git", "o commit");
    const parsed = try parse(memory, signed);
    try verify(memory, parsed, "git", "o commit");
    try std.testing.expectError(error.BadSignature, verify(memory, parsed, "git", "outro commit"));
    try std.testing.expectError(error.WrongNamespace, verify(memory, parsed, "file", "o commit"));
    const line = try key.publicLine(memory);
    const signers = try std.fmt.allocPrint(memory, "# lista\nvitor namespaces=\"git\" {s}", .{line});
    const names = try principalsOf(memory, signers, parsed.public_blob, "git");
    try std.testing.expectEqual(@as(usize, 1), names.len);
    try std.testing.expectEqualStrings("vitor", names[0]);
}
