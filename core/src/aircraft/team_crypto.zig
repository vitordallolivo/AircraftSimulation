//! Os dados da equipe cifrados no git (no jeito do git-crypt e do age): a equipe tem uma chave de 32 bytes, os
//! arquivos de gestão vão para o repositório cifrados com ela (XChaCha20-Poly1305) e a chave vai para cada membro
//! lacrada com a chave pública Ed25519 dele (a mesma da lista de assinantes), convertida para X25519.
//!
//!   .aircraftsim/chaves/<nome>   a chave da equipe lacrada para <nome> (uma linha de texto)
//!   gestao/<arquivo>.cifrado     o arquivo de gestão cifrado (o `.zon` aberto fica só no PC, fora do git)
//!
//! Lacrar: um par X25519 de uso único, o segredo comum com a pública do membro, a chave de cifrar tirada dele por
//! HKDF-SHA256 (com as duas públicas no `info`) e a chave da equipe cifrada com XChaCha20-Poly1305. Abrir: o mesmo
//! segredo pela privada Ed25519 do PC convertida para X25519. Fontes: RFC 7748 (X25519), RFC 5869 (HKDF),
//! draft-irtf-cfrg-xchacha (XChaCha20-Poly1305) e a conversão Ed25519 → X25519 da biblioteca do Zig
//! (`std.crypto.dh.X25519.KeyPair.fromEd25519`, a mesma do libsodium).
//!
//!     const chave = team_crypto.newTeamKey(io);
//!     const lacrada = try team_crypto.seal(memory, io, chave, publica_ed25519);
//!     const texto = try team_crypto.encrypt(memory, io, chave, "dados");
//!     const de_volta = try team_crypto.decrypt(memory, try team_crypto.open(lacrada, chave_do_pc), texto);
const std = @import("std");
const ssh_signature = @import("ssh_signature.zig");

const X25519 = std.crypto.dh.X25519;
const Ed25519 = std.crypto.sign.Ed25519;
const Aead = std.crypto.aead.chacha_poly.XChaCha20Poly1305;
const Hkdf = std.crypto.kdf.hkdf.HkdfSha256;
const base64 = std.base64.standard;

/// a pasta das chaves lacradas, uma por membro
pub const sealed_folder = ".aircraftsim/chaves";
/// o fim do nome de um arquivo cifrado
pub const encrypted_suffix = ".cifrado";

const sealed_header = "aircraftsim-chave-v1 ";
const encrypted_header = "aircraftsim-cifrado-v1\n";
const info_prefix = "aircraftsim chave da equipe";

pub const key_length = 32;
pub const TeamKey = [key_length]u8;

pub const Error = error{ BadFormat, NotForThisKey, Tampered, BadKey };

/// uma chave nova da equipe (aleatória)
pub fn newTeamKey(io: std.Io) TeamKey {
    var key: TeamKey = undefined;
    io.random(&key);
    return key;
}

/// a chave pública Ed25519 de uma linha de chave (`ssh-ed25519 AAAA...` ou `nome ssh-ed25519 AAAA...`, como a lista
/// de assinantes); nula se a linha não tem uma
pub fn publicOfLine(line: []const u8) ?[32]u8 {
    var words = std.mem.tokenizeAny(u8, line, " \t\r");
    while (words.next()) |word| {
        if (!std.mem.eql(u8, word, ssh_signature.key_type)) continue;
        const encoded = words.next() orelse return null;
        var blob: [64]u8 = undefined;
        const size = base64.Decoder.calcSizeForSlice(encoded) catch return null;
        if (size != 51) return null; // 4 + 11 ("ssh-ed25519") + 4 + 32
        base64.Decoder.decode(blob[0..size], encoded) catch return null;
        return blob[size - 32 ..][0..32].*;
    }
    return null;
}

/// a chave de cifrar do lacre: HKDF-SHA256 do segredo comum, com as duas públicas no `info`
fn wrapKey(shared: [32]u8, ephemeral_public: [32]u8, recipient_public: [32]u8) [Aead.key_length]u8 {
    const prk = Hkdf.extract("", &shared);
    var info: [info_prefix.len + 64]u8 = undefined;
    @memcpy(info[0..info_prefix.len], info_prefix);
    @memcpy(info[info_prefix.len..][0..32], &ephemeral_public);
    @memcpy(info[info_prefix.len + 32 ..][0..32], &recipient_public);
    var key: [Aead.key_length]u8 = undefined;
    Hkdf.expand(&key, &info, prk);
    return key;
}

/// lacra a chave da equipe para o membro de pública Ed25519 `recipient`: uma linha de texto
pub fn seal(memory: std.mem.Allocator, io: std.Io, team_key: TeamKey, recipient: [32]u8) ![]const u8 {
    const recipient_x = X25519.publicKeyFromEd25519(Ed25519.PublicKey.fromBytes(recipient) catch return error.BadKey) catch return error.BadKey;
    const ephemeral = X25519.KeyPair.generate(io);
    const shared = X25519.scalarmult(ephemeral.secret_key, recipient_x) catch return error.BadKey;
    const key = wrapKey(shared, ephemeral.public_key, recipient_x);
    var raw: [32 + Aead.nonce_length + key_length + Aead.tag_length]u8 = undefined;
    @memcpy(raw[0..32], &ephemeral.public_key);
    const nonce = raw[32..][0..Aead.nonce_length];
    io.random(nonce);
    const sealed_body = raw[32 + Aead.nonce_length ..][0..key_length];
    const tag = raw[32 + Aead.nonce_length + key_length ..][0..Aead.tag_length];
    Aead.encrypt(sealed_body, tag, &team_key, sealed_header, nonce.*, key);
    const text = try memory.alloc(u8, sealed_header.len + base64.Encoder.calcSize(raw.len) + 1);
    @memcpy(text[0..sealed_header.len], sealed_header);
    _ = base64.Encoder.encode(text[sealed_header.len .. text.len - 1], &raw);
    text[text.len - 1] = '\n';
    return text;
}

/// abre a chave da equipe lacrada em `text` com a chave do PC; `error.NotForThisKey` se ela é de outra pessoa
pub fn open(text: []const u8, own: ssh_signature.Key) Error!TeamKey {
    const line = std.mem.trim(u8, text, " \r\n");
    if (!std.mem.startsWith(u8, line, sealed_header)) return error.BadFormat;
    var raw: [32 + Aead.nonce_length + key_length + Aead.tag_length]u8 = undefined;
    const encoded = line[sealed_header.len..];
    const size = base64.Decoder.calcSizeForSlice(encoded) catch return error.BadFormat;
    if (size != raw.len) return error.BadFormat;
    base64.Decoder.decode(&raw, encoded) catch return error.BadFormat;
    const own_x = X25519.KeyPair.fromEd25519(own.pair) catch return error.BadKey;
    const ephemeral_public = raw[0..32].*;
    const shared = X25519.scalarmult(own_x.secret_key, ephemeral_public) catch return error.BadKey;
    const key = wrapKey(shared, ephemeral_public, own_x.public_key);
    var team_key: TeamKey = undefined;
    const nonce = raw[32..][0..Aead.nonce_length].*;
    const sealed_body = raw[32 + Aead.nonce_length ..][0..key_length];
    const tag = raw[32 + Aead.nonce_length + key_length ..][0..Aead.tag_length].*;
    Aead.decrypt(&team_key, sealed_body, tag, sealed_header, nonce, key) catch return error.NotForThisKey;
    return team_key;
}

/// cifra `plain` com a chave da equipe: um texto (cabeçalho e base64 do nonce, do cifrado e da etiqueta)
pub fn encrypt(memory: std.mem.Allocator, io: std.Io, team_key: TeamKey, plain: []const u8) ![]const u8 {
    var nonce: [Aead.nonce_length]u8 = undefined;
    io.random(&nonce);
    return encryptWithNonce(memory, team_key, plain, nonce);
}

fn encryptWithNonce(memory: std.mem.Allocator, team_key: TeamKey, plain: []const u8, chosen_nonce: [Aead.nonce_length]u8) ![]const u8 {
    const raw = try memory.alloc(u8, Aead.nonce_length + plain.len + Aead.tag_length);
    const nonce = raw[0..Aead.nonce_length];
    nonce.* = chosen_nonce;
    const body = raw[Aead.nonce_length..][0..plain.len];
    const tag = raw[Aead.nonce_length + plain.len ..][0..Aead.tag_length];
    Aead.encrypt(body, tag, plain, encrypted_header, nonce.*, team_key);
    var out: std.Io.Writer.Allocating = .init(memory);
    try out.writer.writeAll(encrypted_header);
    // em linhas de 76, para o git mostrar a mudança em pedaços
    const encoded = try memory.alloc(u8, base64.Encoder.calcSize(raw.len));
    _ = base64.Encoder.encode(encoded, raw);
    var start: usize = 0;
    while (start < encoded.len) : (start += 76) try out.writer.print("{s}\n", .{encoded[start..@min(start + 76, encoded.len)]});
    return out.written();
}

/// decifra o texto de `encrypt`; `error.Tampered` se a chave não é a da equipe ou o arquivo foi mexido
pub fn decrypt(memory: std.mem.Allocator, team_key: TeamKey, text: []const u8) ![]const u8 {
    if (!std.mem.startsWith(u8, text, encrypted_header)) return error.BadFormat;
    var encoded: std.ArrayList(u8) = .empty;
    for (text[encrypted_header.len..]) |char| if (char != '\n' and char != '\r' and char != ' ') try encoded.append(memory, char);
    const size = base64.Decoder.calcSizeForSlice(encoded.items) catch return error.BadFormat;
    if (size < Aead.nonce_length + Aead.tag_length) return error.BadFormat;
    const raw = try memory.alloc(u8, size);
    base64.Decoder.decode(raw, encoded.items) catch return error.BadFormat;
    const plain_length = size - Aead.nonce_length - Aead.tag_length;
    const plain = try memory.alloc(u8, plain_length);
    const nonce = raw[0..Aead.nonce_length].*;
    const tag = raw[Aead.nonce_length + plain_length ..][0..Aead.tag_length].*;
    Aead.decrypt(plain, raw[Aead.nonce_length..][0..plain_length], tag, encrypted_header, nonce, team_key) catch return error.Tampered;
    return plain;
}

// ------------------------------------------------------------------ o projeto inteiro cifrado no git

/// as regras do git para o projeto cifrado (`.gitattributes`): tudo passa pelo filtro `aircraftsim` (o git guarda o
/// cifrado, a pasta do PC fica aberta), menos o que precisa ser lido sem a chave: a marca, as chaves e as próprias
/// regras. Cifrado não se junta linha a linha (`merge=binary`): o programa junta campo a campo, aberto
pub const attributes =
    \\# AircraftSimulation: no git tudo vai cifrado com a chave da equipe (no PC fica aberto)
    \\* filter=aircraftsim diff=aircraftsim merge=binary
    \\.gitattributes -filter -diff -merge
    \\.gitignore -filter -diff -merge
    \\**/.gitignore -filter -diff -merge
    \\.gitkeep -filter -diff -merge
    \\**/.gitkeep -filter -diff -merge
    \\aircraftsim.zon -filter -diff -merge
    \\.aircraftsim/** -filter -diff -merge
    \\*.cifrado -filter -diff merge=binary
    \\
;

/// o arquivo `path` (da raiz do projeto) vai aberto para o git? (as exceções de `attributes`)
pub fn staysOpen(path: []const u8) bool {
    if (std.mem.startsWith(u8, path, ".aircraftsim/") or std.mem.eql(u8, path, "aircraftsim.zon") or std.mem.eql(u8, path, ".gitattributes")) return true;
    if (std.mem.endsWith(u8, path, encrypted_suffix)) return true;
    const name = std.fs.path.basename(path);
    return std.mem.eql(u8, name, ".gitignore") or std.mem.eql(u8, name, ".gitkeep");
}

/// a marca de que o projeto já está cifrado inteiro (a linha do filtro nas regras)
pub const attributes_mark = "filter=aircraftsim";

/// onde o PC guarda a chave da equipe aberta, dentro da pasta `.git` (nunca vai para o servidor)
pub const local_key_path = ".git/aircraftsim-chave";

/// guarda a chave da equipe aberta em `.git` do projeto `root` (o filtro do git a lê de lá)
pub fn storeLocal(io: std.Io, root: []const u8, key: TeamKey) !void {
    var path_buffer: [1024]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buffer, "{s}/{s}", .{ root, local_key_path });
    const hex = std.fmt.bytesToHex(key, .lower);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = &hex });
}

/// a chave da equipe guardada em `.git` do projeto `root` (nula sem ela)
pub fn loadLocal(io: std.Io, root: []const u8) ?TeamKey {
    var path_buffer: [1024]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buffer, "{s}/{s}", .{ root, local_key_path }) catch return null;
    var text: [2 * key_length + 4]u8 = undefined;
    const read = std.Io.Dir.cwd().readFile(io, path, &text) catch return null;
    if (read.len < 2 * key_length) return null;
    var key: TeamKey = undefined;
    _ = std.fmt.hexToBytes(&key, read[0 .. 2 * key_length]) catch return null;
    return key;
}

/// onde o PC guarda as chaves da equipe de antes de uma troca (uma por linha, em hexadecimal), para o histórico
/// antigo continuar abrindo
pub const old_keys_path = ".git/aircraftsim-chaves-antigas";

/// guarda `key` entre as chaves antigas do projeto `root` (se ainda não está lá)
pub fn keepOldKey(io: std.Io, root: []const u8, key: TeamKey) !void {
    var path_buffer: [1024]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buffer, "{s}/{s}", .{ root, old_keys_path });
    var text: [64 * (2 * key_length + 1)]u8 = undefined;
    const old = std.Io.Dir.cwd().readFile(io, path, &text) catch text[0..0];
    const hex = std.fmt.bytesToHex(key, .lower);
    if (std.mem.indexOf(u8, old, &hex) != null) return;
    if (old.len + hex.len + 1 > text.len) return; // a lista cheia: as mais velhas ficam
    @memcpy(text[old.len..][0..hex.len], &hex);
    text[old.len + hex.len] = '\n';
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = text[0 .. old.len + hex.len + 1] });
}

/// o conteúdo aberto com a chave do PC ou, se não abre, com uma das chaves antigas (o histórico de antes da troca)
pub fn revealWithHistory(memory: std.mem.Allocator, io: std.Io, root: []const u8, text: []const u8) []const u8 {
    if (!isEncrypted(text)) return text;
    if (loadLocal(io, root)) |key| if (decrypt(memory, key, text)) |plain| return plain else |_| {};
    var path_buffer: [1024]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buffer, "{s}/{s}", .{ root, old_keys_path }) catch return text;
    var list: [64 * (2 * key_length + 1)]u8 = undefined;
    const old = std.Io.Dir.cwd().readFile(io, path, &list) catch return text;
    var lines = std.mem.tokenizeAny(u8, old, "\r\n");
    while (lines.next()) |line| {
        if (line.len != 2 * key_length) continue;
        var key: TeamKey = undefined;
        _ = std.fmt.hexToBytes(&key, line) catch continue;
        if (decrypt(memory, key, text)) |plain| return plain else |_| {}
    }
    return text;
}

/// cifra sempre igual para o mesmo conteúdo (o nonce sai do HMAC do conteúdo, como no git-crypt): sem isso o git
/// veria todo arquivo como mudado a cada vez que olha a pasta
pub fn encryptFixed(memory: std.mem.Allocator, team_key: TeamKey, plain: []const u8) ![]const u8 {
    var mac: [std.crypto.auth.hmac.sha2.HmacSha256.mac_length]u8 = undefined;
    std.crypto.auth.hmac.sha2.HmacSha256.create(&mac, plain, &team_key);
    return encryptWithNonce(memory, team_key, plain, mac[0..Aead.nonce_length].*);
}

/// o conteúdo é um cifrado deste formato?
pub fn isEncrypted(text: []const u8) bool {
    return std.mem.startsWith(u8, text, encrypted_header);
}

/// o conteúdo aberto quando dá (cifrado com a chave `key`); o mesmo conteúdo quando não é cifrado ou não abre
pub fn reveal(memory: std.mem.Allocator, key: ?TeamKey, text: []const u8) []const u8 {
    if (!isEncrypted(text)) return text;
    const known = key orelse return text;
    return decrypt(memory, known, text) catch text;
}

/// enquanto este arquivo existe, tudo sai cifrado com a chave de agora (a troca da chave da equipe)
pub const renew_path = ".git/aircraftsim-recifra";

/// o que o git já guarda de `file` (no índice), se está cifrado com uma chave antiga e o conteúdo é o mesmo `plain`:
/// sem isto, depois de uma troca da chave, um arquivo sem mudança nenhuma apareceria como mudado nas variantes de antes
fn unchangedInIndex(memory: std.mem.Allocator, io: std.Io, root: []const u8, key: TeamKey, file: []const u8, plain: []const u8) ?[]const u8 {
    const old_keys = std.fs.path.join(memory, &.{ root, old_keys_path }) catch return null;
    std.Io.Dir.cwd().access(io, old_keys, .{}) catch return null; // a chave nunca trocou
    const renewing = std.fs.path.join(memory, &.{ root, renew_path }) catch return null;
    if (std.Io.Dir.cwd().access(io, renewing, .{})) |_| return null else |_| {}
    const spec = std.fmt.allocPrint(memory, ":{s}", .{file}) catch return null;
    const result = std.process.run(memory, io, .{ .argv = &.{ "git", "cat-file", "blob", spec }, .stdout_limit = .limited(1 << 30), .stderr_limit = .limited(1 << 16) }) catch return null;
    if (result.term != .exited or result.term.exited != 0 or !isEncrypted(result.stdout)) return null;
    if (decrypt(memory, key, result.stdout)) |_| return null else |_| {}
    return if (std.mem.eql(u8, revealWithHistory(memory, io, root, result.stdout), plain)) result.stdout else null;
}

/// o filtro do git (`<programa> cifra limpa|abre|texto [arquivo]`): `limpa` cifra o que vai para o git (recusa sem
/// a chave, para nada sair aberto), `abre` decifra o que vem dele (sem a chave fica como veio) e `texto` mostra um
/// arquivo aberto para o `git diff`. Devolve a saída e o código de saída
pub fn runFilter(memory: std.mem.Allocator, io: std.Io, arguments: []const []const u8, input: []const u8) !struct { output: []const u8, code: u8 } {
    const mode = if (arguments.len > 0) arguments[0] else "";
    const root = findRoot(memory, io) orelse ".";
    const key = loadLocal(io, root);
    if (std.mem.eql(u8, mode, "limpa")) {
        if (input.len == 0 or isEncrypted(input)) return .{ .output = input, .code = 0 }; // vazio não diz nada
        const known = key orelse return .{ .output = "sem a chave da equipe neste PC: o arquivo não vai aberto para o git\n", .code = 1 };
        if (arguments.len > 1) if (unchangedInIndex(memory, io, root, known, arguments[1], input)) |same| return .{ .output = same, .code = 0 };
        return .{ .output = try encryptFixed(memory, known, input), .code = 0 };
    }
    if (std.mem.eql(u8, mode, "abre")) return .{ .output = revealWithHistory(memory, io, root, input), .code = 0 };
    if (std.mem.eql(u8, mode, "texto")) {
        const file = if (arguments.len > 1) arguments[1] else return .{ .output = "", .code = 1 };
        const text = std.Io.Dir.cwd().readFileAlloc(io, file, memory, .limited(1 << 30)) catch return .{ .output = "", .code = 1 };
        return .{ .output = revealWithHistory(memory, io, root, text), .code = 0 };
    }
    return .{ .output = "uso: cifra limpa | abre | texto <arquivo>\n", .code = 2 };
}

/// a pasta do projeto (a que tem `.git`) subindo da pasta atual
fn findRoot(memory: std.mem.Allocator, io: std.Io) ?[]const u8 {
    var current: []const u8 = std.process.currentPathAlloc(io, memory) catch return null;
    while (true) {
        const candidate = std.fs.path.join(memory, &.{ current, ".git" }) catch return null;
        if (std.Io.Dir.cwd().access(io, candidate, .{})) |_| return current else |_| {}
        current = std.fs.path.dirname(current) orelse return null;
    }
}

/// a chave da equipe que o PC consegue abrir entre as lacradas em `sealed` (o conteúdo de cada arquivo de
/// `.aircraftsim/chaves`); nula se nenhuma é para ele
pub fn openAny(sealed: []const []const u8, own: ssh_signature.Key) ?TeamKey {
    for (sealed) |text| if (open(text, own)) |key| return key else |_| {};
    return null;
}

test "lacrar para um membro, abrir só com a chave dele, cifrar e decifrar" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const io = std.testing.io;
    const ana = ssh_signature.Key.generate(io, "ana");
    const bruno = ssh_signature.Key.generate(io, "bruno");
    // a pública lida de uma linha da lista de assinantes
    const line = try std.fmt.allocPrint(memory, "ana {s}", .{try ana.publicLine(memory)});
    const public = publicOfLine(line).?;
    try std.testing.expectEqualSlices(u8, &ana.pair.public_key.toBytes(), &public);
    const team_key = newTeamKey(io);
    const sealed = try seal(memory, io, team_key, public);
    try std.testing.expectEqualSlices(u8, &team_key, &(try open(sealed, ana)));
    try std.testing.expectError(error.NotForThisKey, open(sealed, bruno));
    try std.testing.expect(openAny(&.{sealed}, bruno) == null);
    const plain = ".{ .reunioes = .{.{ .titulo = \"bom dia\" }} }";
    const text = try encrypt(memory, io, team_key, plain);
    try std.testing.expect(std.mem.indexOf(u8, text, "bom dia") == null);
    try std.testing.expectEqualStrings(plain, try decrypt(memory, team_key, text));
    // outra chave ou um byte trocado: não abre
    try std.testing.expectError(error.Tampered, decrypt(memory, newTeamKey(io), text));
    var tampered = try memory.dupe(u8, text);
    tampered[encrypted_header.len + 40] = if (tampered[encrypted_header.len + 40] == 'A') 'B' else 'A';
    try std.testing.expectError(error.Tampered, decrypt(memory, team_key, tampered));
}
