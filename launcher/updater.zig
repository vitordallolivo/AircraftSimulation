//! As versões do programa instalado: atualizar, passar para o beta e voltar para uma versão anterior.
//!
//! A fonte são os "Releases" do GitHub do projeto. Cada versão publicada é uma tag: `vX.Y.Z` é oficial e
//! `vX.Y.Z-beta.N` é beta (o GitHub a marca como "pre-release"). Cada uma traz o programa já compilado num zip por
//! sistema (`AircraftSimulation-windows.zip`, `AircraftSimulation-linux.zip`) e, ao lado, o SHA-256 dele
//! (`<zip>.sha256`, a saída do `sha256sum`).
//!
//! No computador, as versões baixadas ficam numa pasta do usuário, uma pasta por versão:
//!
//!     Windows: %LOCALAPPDATA%\AircraftSimulation\versoes\<tag>\
//!     Linux:   ~/.local/share/AircraftSimulation/versoes/<tag>/   (ou $XDG_DATA_HOME)
//!
//! e o arquivo `versao_ativa.txt` diz qual delas a tela inicial abre. Sem ele (ou vazio), abre a que veio com o
//! instalador, ao lado da tela inicial. Trocar de versão (ou voltar para uma antiga) é só mudar esse arquivo; nada
//! é apagado. `canal.txt` guarda o canal escolhido (oficial ou beta).
//!
//! Cada versão leva também o `manifesto.sha256`: o SHA-256 de cada arquivo dela, gravado pelo `zig build pacote`
//! (no formato do `sha256sum`). Ao baixar, todos os arquivos são conferidos contra ele; antes de abrir um programa, a
//! tela confere o executável dele. Arquivo corrompido ou trocado não abre. (É uma conferência de integridade, não
//! uma assinatura: quem trocar o zip e o manifesto juntos passa por ela.)
//!
//! Esta parte não abre janela, então tem teste: o fluxo inteiro (lista, download, conferência do SHA-256, extração
//! e troca) roda contra um servidor HTTP local, no teste do fim do arquivo.
const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;

/// o repositório onde as versões são publicadas
pub const repository = "vitordallolivo/AircraftSimulation";
/// a lista de versões publicadas (as mais novas primeiro)
pub const releases_url = "https://api.github.com/repos/" ++ repository ++ "/releases?per_page=50";
/// variável de ambiente que troca a lista de versões por outra (um servidor de teste)
pub const releases_env = "AIRCRAFTSIMULATION_RELEASES";

/// o zip deste sistema, como está nos Releases
pub const asset_name = "AircraftSimulation-" ++ (if (builtin.os.tag == .windows) "windows" else "linux") ++ ".zip";

/// o maior download aceito (o zip de uma versão, com o Python dos métodos de fora, fica bem abaixo disso)
pub const max_download: u64 = 2 << 30;
/// o maior tamanho extraído aceito (contra um zip que, aberto, encheria o disco)
pub const max_extracted: u64 = 4 << 30;

pub const Channel = enum {
    oficial,
    beta,

    /// o outro canal (a tecla que troca)
    pub fn other(channel: Channel) Channel {
        return if (channel == .oficial) .beta else .oficial;
    }
};

/// uma versão publicada
pub const Release = struct {
    tag: []const u8,
    beta: bool,
    zip_url: []const u8,
    checksum_url: []const u8,
};

/// o que o GitHub devolve (só os campos usados)
const ApiRelease = struct {
    tag_name: []const u8,
    prerelease: bool = false,
    draft: bool = false,
    assets: []const ApiAsset = &.{},
};
const ApiAsset = struct {
    name: []const u8,
    browser_download_url: []const u8,
};

/// verdadeiro se a tag serve de nome de pasta: só letras, números, `.`, `-` e `_` (ela vem da rede)
pub fn validTag(tag: []const u8) bool {
    if (tag.len == 0 or tag.len > 64 or tag[0] == '.') return false;
    for (tag) |char| switch (char) {
        'a'...'z', 'A'...'Z', '0'...'9', '.', '-', '_' => {},
        else => return false,
    };
    return true;
}

/// verdadeiro se a tag é de beta (`vX.Y.Z-beta.N`), mesmo que a pessoa esqueça de marcar "pre-release"
pub fn isBetaTag(tag: []const u8) bool {
    return std.mem.indexOf(u8, tag, "-beta") != null;
}

/// lê a lista de versões do GitHub: só as que têm o zip deste sistema e o SHA-256 dele, na ordem do GitHub (as mais
/// novas primeiro). Rascunhos, tags que não servem de nome de pasta e links que não são `https://` ficam de fora
/// (`allow_http`: aceita `http://`, só para o servidor de teste de `releases_env`)
pub fn parseReleases(arena: std.mem.Allocator, json: []const u8, allow_http: bool) ![]Release {
    const parsed = try std.json.parseFromSliceLeaky([]const ApiRelease, arena, json, .{ .ignore_unknown_fields = true });
    var list: std.ArrayList(Release) = .empty;
    const checksum_name = asset_name ++ ".sha256";
    for (parsed) |release| {
        if (release.draft or !validTag(release.tag_name)) continue;
        var zip_url: ?[]const u8 = null;
        var checksum_url: ?[]const u8 = null;
        for (release.assets) |asset| {
            if (std.mem.eql(u8, asset.name, asset_name)) zip_url = asset.browser_download_url;
            if (std.mem.eql(u8, asset.name, checksum_name)) checksum_url = asset.browser_download_url;
        }
        const zip_link = zip_url orelse continue;
        const checksum_link = checksum_url orelse continue;
        if (!secureUrl(zip_link, allow_http) or !secureUrl(checksum_link, allow_http)) continue;
        try list.append(arena, .{
            .tag = release.tag_name,
            .beta = release.prerelease or isBetaTag(release.tag_name),
            .zip_url = zip_link,
            .checksum_url = checksum_link,
        });
    }
    return list.toOwnedSlice(arena);
}

/// verdadeiro se o link é `https://` (ou `http://`, quando `allow_http`)
pub fn secureUrl(url: []const u8, allow_http: bool) bool {
    return std.mem.startsWith(u8, url, "https://") or (allow_http and std.mem.startsWith(u8, url, "http://"));
}

/// verdadeiro se a versão aparece no canal: o oficial só mostra as oficiais; o beta mostra todas
pub fn shows(release: Release, channel: Channel) bool {
    return channel == .beta or !release.beta;
}

/// a versão mais nova do canal (a primeira da lista do GitHub), ou null
pub fn newest(releases: []const Release, channel: Channel) ?Release {
    for (releases) |release| if (shows(release, channel)) return release;
    return null;
}

/// o SHA-256 escrito num arquivo `.sha256` (os 64 primeiros caracteres hexadecimais, como o `sha256sum` grava)
pub fn parseChecksum(text: []const u8) ![32]u8 {
    const trimmed = std.mem.trim(u8, text, " \t\r\n");
    if (trimmed.len < 64) return error.ChecksumInvalido;
    var digest: [32]u8 = undefined;
    _ = std.fmt.hexToBytes(&digest, trimmed[0..64]) catch return error.ChecksumInvalido;
    return digest;
}

/// o SHA-256 de um arquivo
pub fn fileChecksum(io: Io, dir: Io.Dir, path: []const u8) ![32]u8 {
    const file = try dir.openFile(io, path, .{});
    defer file.close(io);
    var buffer: [64 * 1024]u8 = undefined;
    var reader = file.reader(io, &buffer);
    var hasher: std.crypto.hash.sha2.Sha256 = .init(.{});
    while (true) {
        const chunk = reader.interface.peekGreedy(1) catch |err| switch (err) {
            error.EndOfStream => break,
            error.ReadFailed => return reader.err.?,
        };
        hasher.update(chunk);
        reader.interface.toss(chunk.len);
    }
    return hasher.finalResult();
}

/// quanto de um download já chegou (lido pela tela enquanto a thread baixa)
pub const Progress = struct {
    received: std.atomic.Value(u64) = .init(0),
    total: std.atomic.Value(u64) = .init(0), // 0: o servidor não disse o tamanho
};

/// baixa `url` e escreve em `out`; segue os redirecionamentos (o GitHub manda o zip de outro endereço)
pub fn download(client: *std.http.Client, url: []const u8, out: *Io.Writer, progress: ?*Progress) !void {
    const uri = try std.Uri.parse(url);
    var request = try client.request(.GET, uri, .{
        .redirect_behavior = .init(5),
        // sem compressão: o cliente pede gzip por padrão, mas o corpo é lido cru (a lista chegava comprimida e o
        // JSON não se lia: "SyntaxError")
        .headers = .{ .accept_encoding = .{ .override = "identity" } },
        .extra_headers = &.{.{ .name = "accept", .value = "application/vnd.github+json, application/octet-stream" }},
    });
    defer request.deinit();
    try request.sendBodiless();
    var redirect_buffer: [8 * 1024]u8 = undefined;
    var response = try request.receiveHead(&redirect_buffer);
    if (response.head.status != .ok) return error.RespostaRuim;
    const announced = response.head.content_length orelse 0;
    if (announced > max_download) return error.ArquivoGrandeDemais;
    if (progress) |counter| counter.total.store(announced, .release);
    var received: u64 = 0;
    var transfer: [64 * 1024]u8 = undefined;
    const body = response.reader(&transfer);
    while (true) {
        const count = body.stream(out, .limited(256 * 1024)) catch |err| switch (err) {
            error.EndOfStream => break,
            error.ReadFailed => return response.bodyErr() orelse error.ReadFailed,
            error.WriteFailed => return error.WriteFailed,
        };
        received += count;
        if (received > max_download) return error.ArquivoGrandeDemais; // o servidor não disse o tamanho, ou mentiu
        if (progress) |counter| _ = counter.received.fetchAdd(count, .acq_rel);
    }
    try out.flush();
}

/// baixa `url` para a memória (a lista de versões, o .sha256)
pub fn downloadAlloc(client: *std.http.Client, gpa: std.mem.Allocator, url: []const u8) ![]u8 {
    var out: Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    try download(client, url, &out.writer, null);
    return out.toOwnedSlice();
}

/// extrai o zip `path` para `dest`, recusando o que aberto passa de `max_extracted`. No Linux, devolve o bit de executável a quem o tinha (o zip guarda o modo do
/// Unix nos 16 bits de cima dos atributos externos; o extrator da biblioteca padrão não o aplica)
pub fn extractZip(io: Io, dir: Io.Dir, path: []const u8, dest: Io.Dir) !void {
    const file = try dir.openFile(io, path, .{});
    defer file.close(io);
    var buffer: [16 * 1024]u8 = undefined;
    var reader = file.reader(io, &buffer);
    var total: u64 = 0;
    var sizes = try std.zip.Iterator.init(&reader);
    while (try sizes.next()) |entry| {
        total += entry.uncompressed_size;
        if (total > max_extracted) return error.ArquivoGrandeDemais;
    }
    var entries = try std.zip.Iterator.init(&reader);
    var name_buffer: [std.fs.max_path_bytes]u8 = undefined;
    while (try entries.next()) |entry| {
        try entry.extract(&reader, .{ .allow_backslashes = true }, &name_buffer, dest);
        if (comptime Io.File.Permissions.has_executable_bit) {
            const name = name_buffer[0..entry.filename_len];
            if (name.len == 0 or name[name.len - 1] == '/') continue;
            try reader.seekTo(entry.header_zip_offset);
            const header = try reader.interface.takeStruct(std.zip.CentralDirectoryFileHeader, .little);
            const mode = (header.external_file_attributes >> 16) & 0o777;
            if (mode & 0o111 != 0) try dest.setFilePermissions(io, name, .fromMode(@intCast(mode)), .{});
        }
    }
}

/// o nome do manifesto, na raiz de cada versão
pub const manifest_name = "manifesto.sha256";

/// grava em `dir` (aberta com `.iterate = true`) o `manifesto.sha256`: uma linha `<sha256>  <caminho>` por arquivo
/// (caminhos com `/`, em ordem)
pub fn writeManifest(gpa: std.mem.Allocator, io: Io, dir: Io.Dir) !void {
    var paths: std.ArrayList([]u8) = .empty;
    defer {
        for (paths.items) |item| gpa.free(item);
        paths.deinit(gpa);
    }
    var walker = try dir.walk(gpa);
    defer walker.deinit();
    while (try walker.next(io)) |entry| {
        if (entry.kind != .file and entry.kind != .sym_link) continue;
        if (std.mem.eql(u8, entry.path, manifest_name)) continue;
        const relative = try gpa.dupe(u8, entry.path);
        std.mem.replaceScalar(u8, relative, '\\', '/');
        try paths.append(gpa, relative);
    }
    std.mem.sort([]u8, paths.items, {}, struct {
        fn less(_: void, left: []u8, right: []u8) bool {
            return std.mem.lessThan(u8, left, right);
        }
    }.less);
    var out: Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    for (paths.items) |relative| {
        const digest = fileChecksum(io, dir, relative) catch continue; // um link para pasta não é arquivo
        try out.writer.print("{x}  {s}\n", .{ &digest, relative });
    }
    try dir.writeFile(io, .{ .sub_path = manifest_name, .data = out.written() });
}

/// o resultado da conferência contra o manifesto
pub const Verdict = struct {
    status: enum { ok, sem_manifesto, alterado, faltando } = .ok,
    file: [256]u8 = [_]u8{0} ** 256, // o arquivo que falhou

    /// o nome do arquivo que falhou
    pub fn fileName(verdict: *const Verdict) []const u8 {
        return std.mem.sliceTo(&verdict.file, 0);
    }

    fn fail(status: @FieldType(Verdict, "status"), path: []const u8) Verdict {
        var verdict: Verdict = .{ .status = status };
        const length = @min(path.len, verdict.file.len - 1);
        @memcpy(verdict.file[0..length], path[0..length]);
        return verdict;
    }
};

/// confere os arquivos de `dir` contra o manifesto dele: todos, ou só `only` (o executável que vai abrir). Sem
/// manifesto (o programa compilado no repositório), devolve `sem_manifesto` e quem chama segue
pub fn verifyManifest(gpa: std.mem.Allocator, io: Io, dir: Io.Dir, only: ?[]const u8) !Verdict {
    const text = dir.readFileAlloc(io, manifest_name, gpa, .limited(64 << 20)) catch |err| switch (err) {
        error.FileNotFound => return .{ .status = .sem_manifesto },
        else => return err,
    };
    defer gpa.free(text);
    var lines = std.mem.tokenizeAny(u8, text, "\r\n");
    while (lines.next()) |line| {
        if (line.len < 67) continue;
        const relative = line[66..];
        if (only) |wanted| if (!std.mem.eql(u8, wanted, relative)) continue;
        const expected = parseChecksum(line[0..64]) catch continue;
        const got = fileChecksum(io, dir, relative) catch return Verdict.fail(.faltando, relative);
        if (!std.mem.eql(u8, &got, &expected)) return Verdict.fail(.alterado, relative);
    }
    return .{};
}

/// a pasta do usuário onde ficam as versões e as escolhas
pub const Store = struct {
    base: []const u8,

    /// a pasta do usuário deste sistema, a partir das variáveis de ambiente; null se não há nenhuma
    pub fn fromEnvironment(gpa: std.mem.Allocator, environ: *const std.process.Environ.Map) ?Store {
        const base = if (builtin.os.tag == .windows)
            std.fs.path.join(gpa, &.{ environ.get("LOCALAPPDATA") orelse return null, "AircraftSimulation" })
        else if (environ.get("XDG_DATA_HOME")) |data|
            std.fs.path.join(gpa, &.{ data, "AircraftSimulation" })
        else
            std.fs.path.join(gpa, &.{ environ.get("HOME") orelse return null, ".local", "share", "AircraftSimulation" });
        return .{ .base = base catch return null };
    }

    fn path(store: Store, gpa: std.mem.Allocator, parts: []const []const u8) ![]u8 {
        var all: [4][]const u8 = undefined;
        all[0] = store.base;
        @memcpy(all[1 .. parts.len + 1], parts);
        return std.fs.path.join(gpa, all[0 .. parts.len + 1]);
    }

    /// a pasta de uma versão baixada
    pub fn versionDir(store: Store, gpa: std.mem.Allocator, tag: []const u8) ![]u8 {
        return store.path(gpa, &.{ "versoes", tag });
    }

    fn readSmall(store: Store, gpa: std.mem.Allocator, io: Io, name: []const u8) ?[]u8 {
        const file = store.path(gpa, &.{name}) catch return null;
        defer gpa.free(file);
        var buffer: [128]u8 = undefined;
        const text = Io.Dir.cwd().readFile(io, file, &buffer) catch return null;
        const trimmed = std.mem.trim(u8, text, " \t\r\n");
        if (trimmed.len == 0) return null;
        return gpa.dupe(u8, trimmed) catch null;
    }

    fn writeSmall(store: Store, gpa: std.mem.Allocator, io: Io, name: []const u8, text: []const u8) !void {
        try Io.Dir.cwd().createDirPath(io, store.base);
        const file = try store.path(gpa, &.{name});
        defer gpa.free(file);
        try Io.Dir.cwd().writeFile(io, .{ .sub_path = file, .data = text });
    }

    /// a versão ativa (a tag), se ela ainda está baixada; null: a que veio com o instalador
    pub fn active(store: Store, gpa: std.mem.Allocator, io: Io) ?[]u8 {
        const tag = store.readSmall(gpa, io, "versao_ativa.txt") orelse return null;
        if (!validTag(tag) or !store.isInstalled(gpa, io, tag)) {
            gpa.free(tag);
            return null;
        }
        return tag;
    }

    /// troca a versão ativa (null: volta para a do instalador)
    pub fn setActive(store: Store, gpa: std.mem.Allocator, io: Io, tag: ?[]const u8) !void {
        if (tag) |name| if (!validTag(name)) return error.TagInvalida;
        try store.writeSmall(gpa, io, "versao_ativa.txt", tag orelse "");
    }

    /// a versão nova que a pessoa pediu para não ser avisada de novo ("não avisar desta versão"); null: nenhuma
    pub fn ignoredTag(store: Store, gpa: std.mem.Allocator, io: Io) ?[]u8 {
        return store.readSmall(gpa, io, "aviso_ignorado.txt");
    }

    /// grava a versão de que a pessoa não quer mais aviso
    pub fn setIgnoredTag(store: Store, gpa: std.mem.Allocator, io: Io, tag: []const u8) !void {
        if (!validTag(tag)) return error.TagInvalida;
        try store.writeSmall(gpa, io, "aviso_ignorado.txt", tag);
    }

    /// o canal escolhido (oficial, se nunca foi escolhido)
    pub fn channel(store: Store, gpa: std.mem.Allocator, io: Io) Channel {
        const text = store.readSmall(gpa, io, "canal.txt") orelse return .oficial;
        defer gpa.free(text);
        return std.meta.stringToEnum(Channel, text) orelse .oficial;
    }

    /// grava o canal escolhido
    pub fn setChannel(store: Store, gpa: std.mem.Allocator, io: Io, chosen: Channel) !void {
        try store.writeSmall(gpa, io, "canal.txt", @tagName(chosen));
    }

    /// verdadeiro se a versão já está baixada (a pasta dela existe)
    pub fn isInstalled(store: Store, gpa: std.mem.Allocator, io: Io, tag: []const u8) bool {
        if (!validTag(tag)) return false;
        const dir = store.versionDir(gpa, tag) catch return false;
        defer gpa.free(dir);
        Io.Dir.cwd().access(io, dir, .{}) catch return false;
        return true;
    }

    /// as versões já baixadas (os nomes das pastas em `versoes/`)
    pub fn installed(store: Store, gpa: std.mem.Allocator, io: Io) ![][]u8 {
        var list: std.ArrayList([]u8) = .empty;
        errdefer {
            for (list.items) |tag| gpa.free(tag);
            list.deinit(gpa);
        }
        const folder = try store.path(gpa, &.{"versoes"});
        defer gpa.free(folder);
        var dir = Io.Dir.cwd().openDir(io, folder, .{ .iterate = true }) catch return list.toOwnedSlice(gpa);
        defer dir.close(io);
        var entries = dir.iterate();
        while (try entries.next(io)) |entry| {
            if (entry.kind != .directory or !validTag(entry.name)) continue;
            try list.append(gpa, try gpa.dupe(u8, entry.name));
        }
        return list.toOwnedSlice(gpa);
    }

    /// a pasta dos programas a abrir: a da versão ativa, ou `bundled` (a do instalador, ao lado da tela inicial)
    pub fn programDir(store: Store, gpa: std.mem.Allocator, io: Io, bundled: []const u8) []const u8 {
        const tag = store.active(gpa, io) orelse return bundled;
        defer gpa.free(tag);
        return store.versionDir(gpa, tag) catch bundled;
    }

    /// baixa a versão, confere o SHA-256, extrai em `versoes/<tag>` e a deixa ativa. Se algo falha no meio, a versão
    /// que estava ativa continua ativa e nada pela metade fica em `versoes/<tag>`
    pub fn install(store: Store, client: *std.http.Client, gpa: std.mem.Allocator, release: Release, progress: ?*Progress) !void {
        const io = client.io;
        if (!validTag(release.tag)) return error.TagInvalida;
        const folder = try store.path(gpa, &.{"versoes"});
        defer gpa.free(folder);
        try Io.Dir.cwd().createDirPath(io, folder);
        var versions = try Io.Dir.cwd().openDir(io, folder, .{});
        defer versions.close(io);

        const checksum_text = try downloadAlloc(client, gpa, release.checksum_url);
        defer gpa.free(checksum_text);
        const expected = try parseChecksum(checksum_text);

        var names: [3][80]u8 = undefined;
        const zip_name = try std.fmt.bufPrint(&names[0], "{s}.zip.parcial", .{release.tag});
        const temporary = try std.fmt.bufPrint(&names[1], "{s}.parcial", .{release.tag});
        defer versions.deleteFile(io, zip_name) catch {};
        {
            const file = try versions.createFile(io, zip_name, .{});
            defer file.close(io);
            var buffer: [64 * 1024]u8 = undefined;
            var writer = file.writer(io, &buffer);
            try download(client, release.zip_url, &writer.interface, progress);
        }
        const got = try fileChecksum(io, versions, zip_name);
        if (!std.mem.eql(u8, &got, &expected)) return error.ChecksumNaoBate;

        versions.deleteTree(io, temporary) catch {};
        {
            var dest = try versions.createDirPathOpen(io, temporary, .{});
            defer dest.close(io);
            extractZip(io, versions, zip_name, dest) catch |err| {
                versions.deleteTree(io, temporary) catch {};
                return err;
            };
            const verdict = try verifyManifest(gpa, io, dest, null);
            if (verdict.status == .alterado or verdict.status == .faltando) {
                versions.deleteTree(io, temporary) catch {};
                return error.ManifestoNaoBate;
            }
        }
        versions.deleteTree(io, release.tag) catch {};
        try versions.rename(temporary, versions, release.tag, io);
        try store.setActive(gpa, io, release.tag);
    }
};

/// a lista de versões do GitHub (ou de `releases_env`, se definida); `allow_http` só para o servidor de teste
pub fn fetchReleases(client: *std.http.Client, arena: std.mem.Allocator, url: []const u8, allow_http: bool) ![]Release {
    const json = try downloadAlloc(client, arena, url);
    return parseReleases(arena, json, allow_http);
}

// ---------------------------------------------------------------------------------------------------------------
// testes

const sample_json =
    \\[
    \\ {"tag_name":"v0.3.3-beta.1","prerelease":true,"draft":false,"assets":[
    \\   {"name":"AircraftSimulation-windows.zip","browser_download_url":"https://x/w1.zip"},
    \\   {"name":"AircraftSimulation-windows.zip.sha256","browser_download_url":"https://x/w1.sha256"},
    \\   {"name":"AircraftSimulation-linux.zip","browser_download_url":"https://x/l1.zip"},
    \\   {"name":"AircraftSimulation-linux.zip.sha256","browser_download_url":"https://x/l1.sha256"}]},
    \\ {"tag_name":"v0.3.2","prerelease":false,"assets":[
    \\   {"name":"AircraftSimulation-windows.zip","browser_download_url":"https://x/w2.zip"},
    \\   {"name":"AircraftSimulation-windows.zip.sha256","browser_download_url":"https://x/w2.sha256"},
    \\   {"name":"AircraftSimulation-linux.zip","browser_download_url":"https://x/l2.zip"},
    \\   {"name":"AircraftSimulation-linux.zip.sha256","browser_download_url":"https://x/l2.sha256"}]},
    \\ {"tag_name":"v0.3.1","prerelease":false,"assets":[]},
    \\ {"tag_name":"rascunho","draft":true,"assets":[]},
    \\ {"tag_name":"../fora","assets":[
    \\   {"name":"AircraftSimulation-linux.zip","browser_download_url":"https://x/m.zip"},
    \\   {"name":"AircraftSimulation-linux.zip.sha256","browser_download_url":"https://x/m.sha256"},
    \\   {"name":"AircraftSimulation-windows.zip","browser_download_url":"https://x/m.zip"},
    \\   {"name":"AircraftSimulation-windows.zip.sha256","browser_download_url":"https://x/m.sha256"}]}
    \\]
;

test "a lista do GitHub: só versões com o zip e o SHA-256 deste sistema, e o canal escolhe quais aparecem" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const releases = try parseReleases(arena_state.allocator(), sample_json, false);
    // a v0.3.1 não tem zip, o rascunho fica de fora e "../fora" não serve de nome de pasta
    try std.testing.expectEqual(@as(usize, 2), releases.len);
    try std.testing.expectEqualStrings("v0.3.3-beta.1", releases[0].tag);
    try std.testing.expect(releases[0].beta);
    try std.testing.expect(!releases[1].beta);
    try std.testing.expect(std.mem.endsWith(u8, releases[1].checksum_url, "2.sha256"));
    // oficial: a mais nova é a v0.3.2; beta: a v0.3.3-beta.1
    try std.testing.expectEqualStrings("v0.3.2", newest(releases, .oficial).?.tag);
    try std.testing.expectEqualStrings("v0.3.3-beta.1", newest(releases, .beta).?.tag);
}

test "tag vira nome de pasta só se não sai da pasta" {
    try std.testing.expect(validTag("v0.3.2-beta.1"));
    try std.testing.expect(!validTag("../x"));
    try std.testing.expect(!validTag("a/b"));
    try std.testing.expect(!validTag("a\\b"));
    try std.testing.expect(!validTag(".."));
    try std.testing.expect(!validTag(""));
    try std.testing.expect(isBetaTag("v1.0.0-beta.3"));
    try std.testing.expect(!isBetaTag("v1.0.0"));
}

test "o .sha256 do sha256sum: o valor hexadecimal no começo da linha" {
    // SHA-256 de "abc" (FIPS 180-2, apêndice B.1)
    const text = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad  AircraftSimulation-linux.zip\n";
    const digest = try parseChecksum(text);
    var expected: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash("abc", &expected, .{});
    try std.testing.expectEqualSlices(u8, &expected, &digest);
    try std.testing.expectError(error.ChecksumInvalido, parseChecksum("curto"));
}

/// um zip mínimo (sem compressão), para o teste: cada arquivo com o modo do Unix nos atributos externos
fn testZip(gpa: std.mem.Allocator, files: []const struct { name: []const u8, data: []const u8, mode: u32 }) ![]u8 {
    var out: Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    const writer = &out.writer;
    var offsets: [8]u32 = undefined;
    for (files, 0..) |file, k| {
        offsets[k] = @intCast(out.written().len);
        const crc = std.hash.Crc32.hash(file.data);
        try writer.writeStruct(std.zip.LocalFileHeader{
            .signature = std.zip.local_file_header_sig,
            .version_needed_to_extract = 10,
            .flags = @bitCast(@as(u16, 0)),
            .compression_method = .store,
            .last_modification_time = 0,
            .last_modification_date = 0,
            .crc32 = crc,
            .compressed_size = @intCast(file.data.len),
            .uncompressed_size = @intCast(file.data.len),
            .filename_len = @intCast(file.name.len),
            .extra_len = 0,
        }, .little);
        try writer.writeAll(file.name);
        try writer.writeAll(file.data);
    }
    const directory_start: u32 = @intCast(out.written().len);
    for (files, 0..) |file, k| {
        try writer.writeStruct(std.zip.CentralDirectoryFileHeader{
            .signature = std.zip.central_file_header_sig,
            .version_made_by = 3 << 8, // Unix
            .version_needed_to_extract = 10,
            .flags = @bitCast(@as(u16, 0)),
            .compression_method = .store,
            .last_modification_time = 0,
            .last_modification_date = 0,
            .crc32 = std.hash.Crc32.hash(file.data),
            .compressed_size = @intCast(file.data.len),
            .uncompressed_size = @intCast(file.data.len),
            .filename_len = @intCast(file.name.len),
            .extra_len = 0,
            .comment_len = 0,
            .disk_number = 0,
            .internal_file_attributes = 0,
            .external_file_attributes = file.mode << 16,
            .local_file_header_offset = offsets[k],
        }, .little);
        try writer.writeAll(file.name);
    }
    const directory_size: u32 = @as(u32, @intCast(out.written().len)) - directory_start;
    try writer.writeStruct(std.zip.EndRecord{
        .signature = std.zip.end_record_sig,
        .disk_number = 0,
        .central_directory_disk_number = 0,
        .record_count_disk = @intCast(files.len),
        .record_count_total = @intCast(files.len),
        .central_directory_size = directory_size,
        .central_directory_offset = directory_start,
        .comment_len = 0,
    }, .little);
    return out.toOwnedSlice();
}

/// o servidor do teste: responde `count` pedidos, cada caminho com o seu conteúdo
const TestServer = struct {
    server: Io.net.Server,
    routes: []const struct { path: []const u8, body: []const u8 },
    count: usize,

    fn run(test_server: *TestServer, io: Io) void {
        for (0..test_server.count) |_| {
            const stream = test_server.server.accept(io) catch return;
            defer stream.close(io);
            var in_buffer: [4096]u8 = undefined;
            var out_buffer: [4096]u8 = undefined;
            var reader = stream.reader(io, &in_buffer);
            var writer = stream.writer(io, &out_buffer);
            var http: std.http.Server = .init(&reader.interface, &writer.interface);
            var request = http.receiveHead() catch return;
            var body: []const u8 = "";
            var status: std.http.Status = .not_found;
            for (test_server.routes) |route| if (std.mem.eql(u8, route.path, request.head.target)) {
                body = route.body;
                status = .ok;
            };
            request.respond(body, .{ .status = status, .keep_alive = false }) catch return;
        }
    }
};

test "o fluxo inteiro contra um servidor local: lista, baixa, confere o SHA-256, extrai, troca e volta" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var base_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const base_len = try tmp.dir.realPath(io, &base_buffer);
    const store: Store = .{ .base = base_buffer[0..base_len] };

    // dois zips: a versão nova (com um "programa" executável) e um com o SHA-256 errado
    var manifest_buffer: [400]u8 = undefined;
    var program_digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash("programa", &program_digest, .{});
    var plane_digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash("avião", &plane_digest, .{});
    const manifest = try std.fmt.bufPrint(&manifest_buffer, "{x}  aerosim\n{x}  data/aircraft/exemplo.aero\n", .{ &program_digest, &plane_digest });
    const zip = try testZip(gpa, &.{
        .{ .name = "aerosim", .data = "programa", .mode = 0o100755 },
        .{ .name = "data/aircraft/exemplo.aero", .data = "avião", .mode = 0o100644 },
        .{ .name = manifest_name, .data = manifest, .mode = 0o100644 },
    });
    defer gpa.free(zip);
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(zip, &digest, .{});
    var checksum_line: [100]u8 = undefined;
    const checksum = try std.fmt.bufPrint(&checksum_line, "{x}  {s}\n", .{ &digest, asset_name });

    var address = try Io.net.IpAddress.parse("127.0.0.1", 0);
    var test_server: TestServer = .{ .server = try address.listen(io, .{ .reuse_address = true }), .routes = undefined, .count = 4 };
    defer test_server.server.deinit(io);
    const port = test_server.server.socket.address.getPort();
    var json_buffer: [1024]u8 = undefined;
    const json = try std.fmt.bufPrint(&json_buffer,
        \\[{{"tag_name":"v9.9.9","prerelease":false,"assets":[
        \\ {{"name":"{s}","browser_download_url":"http://127.0.0.1:{d}/bom.zip"}},
        \\ {{"name":"{s}.sha256","browser_download_url":"http://127.0.0.1:{d}/bom.sha256"}}]}},
        \\ {{"tag_name":"v9.9.8","prerelease":false,"assets":[
        \\ {{"name":"{s}","browser_download_url":"http://127.0.0.1:{d}/bom.zip"}},
        \\ {{"name":"{s}.sha256","browser_download_url":"http://127.0.0.1:{d}/errado.sha256"}}]}}]
    , .{ asset_name, port, asset_name, port, asset_name, port, asset_name, port });
    const wrong = "0000000000000000000000000000000000000000000000000000000000000000  x.zip\n";
    test_server.routes = &.{
        .{ .path = "/releases", .body = json },
        .{ .path = "/bom.zip", .body = zip },
        .{ .path = "/bom.sha256", .body = checksum },
        .{ .path = "/errado.sha256", .body = wrong },
    };
    // o 5º pedido (o zip da v9.9.8) não chega: o SHA-256 vem antes e a conta para no zip
    test_server.count = 5;
    const thread = try std.Thread.spawn(.{}, TestServer.run, .{ &test_server, io });
    defer thread.join();

    var client: std.http.Client = .{ .allocator = gpa, .io = io };
    defer client.deinit();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    var url_buffer: [64]u8 = undefined;
    const releases = try fetchReleases(&client, arena_state.allocator(), try std.fmt.bufPrint(&url_buffer, "http://127.0.0.1:{d}/releases", .{port}), true);
    try std.testing.expectEqual(@as(usize, 2), releases.len);

    // antes de tudo: nenhuma versão baixada, abre a do instalador
    try std.testing.expectEqual(@as(?[]u8, null), store.active(gpa, io));
    try std.testing.expectEqualStrings("/instalador", store.programDir(gpa, io, "/instalador"));

    // instala a v9.9.9: fica ativa, com o programa executável
    var progress: Progress = .{};
    try store.install(&client, gpa, releases[0], &progress);
    try std.testing.expectEqual(@as(u64, zip.len), progress.received.load(.acquire));
    const tag = store.active(gpa, io).?;
    defer gpa.free(tag);
    try std.testing.expectEqualStrings("v9.9.9", tag);
    var read_buffer: [64]u8 = undefined;
    try std.testing.expectEqualStrings("avião", try tmp.dir.readFile(io, "versoes/v9.9.9/data/aircraft/exemplo.aero", &read_buffer));
    if (Io.File.Permissions.has_executable_bit) {
        const stat = try tmp.dir.statFile(io, "versoes/v9.9.9/aerosim", .{});
        try std.testing.expect(stat.permissions.toMode() & 0o100 != 0);
    }
    const dir = store.programDir(gpa, io, "/instalador");
    defer gpa.free(dir);
    try std.testing.expect(std.mem.endsWith(u8, dir, "v9.9.9"));

    // a v9.9.8 com o SHA-256 errado não instala, e a v9.9.9 continua ativa, sem sobra pela metade
    try std.testing.expectError(error.ChecksumNaoBate, store.install(&client, gpa, releases[1], null));
    const still = store.active(gpa, io).?;
    defer gpa.free(still);
    try std.testing.expectEqualStrings("v9.9.9", still);
    try std.testing.expect(!store.isInstalled(gpa, io, "v9.9.8"));
    const list = try store.installed(gpa, io);
    defer {
        for (list) |name| gpa.free(name);
        gpa.free(list);
    }
    try std.testing.expectEqual(@as(usize, 1), list.len);

    // voltar para a do instalador e o canal escolhido
    try store.setActive(gpa, io, null);
    try std.testing.expectEqual(@as(?[]u8, null), store.active(gpa, io));
    try std.testing.expectEqual(Channel.oficial, store.channel(gpa, io));
    try store.setChannel(gpa, io, .beta);
    try std.testing.expectEqual(Channel.beta, store.channel(gpa, io));
}

test "o manifesto: grava o SHA-256 de cada arquivo e acusa o que mudou ou sumiu" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "data/aircraft");
    try tmp.dir.writeFile(io, .{ .sub_path = "aerosim", .data = "abc" });
    try tmp.dir.writeFile(io, .{ .sub_path = "data/aircraft/a.aero", .data = "avião" });
    try writeManifest(gpa, io, tmp.dir);
    var buffer: [400]u8 = undefined;
    const text = try tmp.dir.readFile(io, manifest_name, &buffer);
    // SHA-256 de "abc" (FIPS 180-2, apêndice B.1), na linha do executável
    try std.testing.expect(std.mem.indexOf(u8, text, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad  aerosim\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "  data/aircraft/a.aero\n") != null);
    try std.testing.expect((try verifyManifest(gpa, io, tmp.dir, null)).status == .ok);
    // um byte trocado no executável: só ele já acusa
    try tmp.dir.writeFile(io, .{ .sub_path = "aerosim", .data = "abd" });
    const changed = try verifyManifest(gpa, io, tmp.dir, "aerosim");
    try std.testing.expect(changed.status == .alterado);
    try std.testing.expectEqualStrings("aerosim", changed.fileName());
    // conferir só outro arquivo não olha o executável
    try std.testing.expect((try verifyManifest(gpa, io, tmp.dir, "data/aircraft/a.aero")).status == .ok);
    try tmp.dir.writeFile(io, .{ .sub_path = "aerosim", .data = "abc" });
    try tmp.dir.deleteFile(io, "data/aircraft/a.aero");
    try std.testing.expect((try verifyManifest(gpa, io, tmp.dir, null)).status == .faltando);
    // sem manifesto (o programa do repositório): segue
    try tmp.dir.deleteFile(io, manifest_name);
    try std.testing.expect((try verifyManifest(gpa, io, tmp.dir, null)).status == .sem_manifesto);
}

test "só links https: um http na lista do GitHub fica de fora" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const json =
        \\[{"tag_name":"v1.0.0","assets":[
        \\ {"name":"AircraftSimulation-linux.zip","browser_download_url":"http://x/l.zip"},
        \\ {"name":"AircraftSimulation-linux.zip.sha256","browser_download_url":"https://x/l.sha256"},
        \\ {"name":"AircraftSimulation-windows.zip","browser_download_url":"http://x/w.zip"},
        \\ {"name":"AircraftSimulation-windows.zip.sha256","browser_download_url":"https://x/w.sha256"}]}]
    ;
    try std.testing.expectEqual(@as(usize, 0), (try parseReleases(arena_state.allocator(), json, false)).len);
    try std.testing.expectEqual(@as(usize, 1), (try parseReleases(arena_state.allocator(), json, true)).len);
}
