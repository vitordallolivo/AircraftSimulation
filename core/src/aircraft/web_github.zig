//! O versionamento dos Projetos no navegador: sem git, o projeto vem do GitHub pela página (`gui/web/github.js`,
//! com a Git Data API, que aceita chamadas do navegador) para a memória do programa, e cada mudança volta pelo mesmo
//! caminho. A página escreve o que leu em `/web` (a árvore, as variantes, o histórico) e chama
//! `projetos_pronto`; este arquivo lê isso e implementa a interface `aircraft.versioning` em cima, e os pedidos que
//! mudam algo (Entregar, Nova variante, Trocar, Juntar...) vão para a página, que responde chamando
//! `projetos_pronto` de novo.
//!
//!     /web/estado.txt     variante aberta, principal, conta, dono (1/0)
//!     /web/arvore.txt     caminho \t sha do blob (a árvore da variante aberta, como veio)
//!     /web/variantes.txt  nome \t commit \t autor \t data \t assunto
//!     /web/historico.txt  commit \t pais (espaço) \t autor \t data \t assinado (1/0) \t refs (espaço) \t assunto
//!     /web/mensagem.txt   o que a página tem a dizer da última operação
const std = @import("std");
const versioning = @import("versioning.zig");
const project_folder = @import("project_folder.zig");

/// a pasta das respostas da página
pub const folder = "/web";

/// a raiz do projeto aberto na memória (a página grava cada projeto em `/projetos/<repositório>`)
pub const projects_root = "/projetos";

const in_browser = @import("builtin").os.tag == .emscripten;

/// manda um pedido para a página (`Module.github`): `fields` vira um objeto JSON
pub fn request(fields: anytype) void {
    if (!in_browser) return;
    var out: std.Io.Writer.Allocating = .init(std.heap.page_allocator);
    defer out.deinit();
    out.writer.writeAll("Module.github && Module.github(") catch return;
    std.json.Stringify.value(fields, .{}, &out.writer) catch return;
    out.writer.writeAll(")") catch return;
    out.writer.writeByte(0) catch return;
    const text = out.written();
    std.os.emscripten.emscripten_run_script(@ptrCast(text.ptr));
}

/// abre o projeto da pasta `root` na página do programa `program` (`aerosim` ou `aeroopt`), na variante aberta
pub fn openProgram(program: []const u8, root: []const u8) void {
    request(.{ .op = "programa", .programa = program, .raiz = root });
}

/// "Salvar" no navegador: manda para o GitHub, com a mensagem `message`, o que mudou em `aerosim/` desde que o projeto
/// da pasta `root` chegou; falso se nada mudou. A resposta vem depois, por `takeMessage`
pub fn save(memory: std.mem.Allocator, io: std.Io, root: []const u8, message: []const u8) versioning.Error!bool {
    var repo: WebRepo = .{ .io = io, .memory = memory, .root = root };
    const paths = try savedPaths(memory, try repo.changed());
    if (paths.len == 0) return false;
    request(.{ .op = "salvar", .raiz = root, .mensagem = message, .caminhos = paths });
    return true;
}

/// dos arquivos mudados, os que o "Salvar" manda: os de `aerosim/`; vazio se só a data do manifesto mudou
fn savedPaths(memory: std.mem.Allocator, changed_paths: []const []const u8) error{OutOfMemory}![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var real_change = false;
    for (changed_paths) |path| {
        if (!std.mem.startsWith(u8, path, project_folder.aerosim_folder ++ "/")) continue;
        try out.append(memory, path);
        real_change = real_change or !std.mem.endsWith(u8, path, "/manifesto.zon");
    }
    return if (real_change) out.items else &.{};
}

/// a conta que entrou nesta página (vazio sem conta)
pub fn account(memory: std.mem.Allocator, io: std.Io) []const u8 {
    return std.mem.trim(u8, readFile(memory, io, "conta.txt"), " \r\n");
}

/// a resposta da página ao último pedido, uma vez só (nulo enquanto ela não chega)
pub fn takeMessage(memory: std.mem.Allocator, io: std.Io) ?[]const u8 {
    const text = readFile(memory, io, "mensagem.txt");
    if (text.len == 0) return null;
    std.Io.Dir.cwd().deleteFile(io, folder ++ "/mensagem.txt") catch {};
    return text;
}

/// abre uma página (o GitHub para criar o token) numa aba nova
pub fn openPage(url: []const u8) void {
    request(.{ .op = "pagina", .url = url });
}

/// lê um arquivo de `/web` (vazio se não tem)
pub fn readFile(memory: std.mem.Allocator, io: std.Io, name: []const u8) []const u8 {
    const path = std.fs.path.join(memory, &.{ folder, name }) catch return "";
    return std.Io.Dir.cwd().readFileAlloc(io, path, memory, .limited(16 << 20)) catch "";
}

/// as colunas de uma linha separada por tabulações
fn columns(memory: std.mem.Allocator, line: []const u8) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var pieces = std.mem.splitScalar(u8, line, '\t');
    while (pieces.next()) |piece| out.append(memory, piece) catch break;
    return out.items;
}

fn at(row: []const []const u8, index: usize) []const u8 {
    return if (index < row.len) row[index] else "";
}

/// a interface de versionamento por cima do que a página trouxe
pub const WebRepo = struct {
    io: std.Io,
    memory: std.mem.Allocator,
    /// a pasta do projeto na memória do programa
    root: []const u8,

    pub fn interface(repo: *WebRepo) versioning.Versioning {
        return .{ .context = repo, .vtable = &vtable };
    }


    const vtable: versioning.Versioning.VTable = .{
        .status = status,
        .deliver = deliver,
        .variants = variants,
        .create = create,
        .switchTo = switchTo,
        .update = update,
        .send = send,
        .merge = merge,
        .history = history,
        .makePrincipal = notHere,
        .remove = remove,
        .archive = archive,
        .resolveConflicts = resolveConflicts,
        .writeResolved = writeResolved,
        .takeSide = takeSide,
        .finishMerge = notHereText,
        .override = override,
        .abortMerge = abortMerge,
        .requestApproval = requestApproval,
        .rename = rename,
        .fileAt = fileAt,
        .owner = owner,
    };

    fn self(context: *anyopaque) *WebRepo {
        return @ptrCast(@alignCast(context));
    }

    /// a variante aberta, a principal, a conta e se ela é dona
    fn state(repo: *WebRepo) []const []const u8 {
        const text = std.mem.trim(u8, readFile(repo.memory, repo.io, "estado.txt"), "\r\n");
        return columns(repo.memory, text);
    }

    fn status(context: *anyopaque) versioning.Error!versioning.Status {
        const repo = self(context);
        return .{ .branch = at(repo.state(), 0), .changed = try repo.changed(), .has_remote = true };
    }

    /// os arquivos da pasta que mudaram desde que vieram do GitHub (o sha do blob do git, conferido aqui)
    fn changed(repo: *WebRepo) versioning.Error![]const []const u8 {
        const memory = repo.memory;
        var known: std.StringHashMapUnmanaged([]const u8) = .empty;
        var lines = std.mem.tokenizeAny(u8, readFile(memory, repo.io, "arvore.txt"), "\r\n");
        while (lines.next()) |line| {
            const row = columns(memory, line);
            try known.put(memory, at(row, 0), at(row, 1));
        }
        var out: std.ArrayList([]const u8) = .empty;
        var seen: std.StringHashMapUnmanaged(void) = .empty;
        var dir = std.Io.Dir.cwd().openDir(repo.io, repo.root, .{ .iterate = true }) catch return out.items;
        defer dir.close(repo.io);
        var walker = dir.walk(memory) catch return out.items;
        defer walker.deinit();
        while (walker.next(repo.io) catch null) |item| {
            if (item.kind != .file) continue;
            if (std.mem.startsWith(u8, item.path, ".git/")) continue; // só daqui: a variante aberta e a chave da equipe
            const path = try memory.dupe(u8, item.path);
            try seen.put(memory, path, {});
            const bytes = dir.readFileAlloc(repo.io, path, memory, .limited(64 << 20)) catch continue;
            const sha = blobSha(memory, bytes) catch continue;
            if (known.get(path)) |old| {
                if (!std.mem.eql(u8, old, sha)) try out.append(memory, path);
            } else try out.append(memory, path);
        }
        var removed = known.keyIterator();
        while (removed.next()) |path| if (!seen.contains(path.*)) try out.append(memory, path.*);
        return out.items;
    }

    fn deliver(context: *anyopaque, message: []const u8, paths: []const []const u8) versioning.Error!void {
        const repo = self(context);
        const list = if (paths.len > 0) paths else try repo.changed();
        if (list.len == 0) return;
        request(.{ .op = "entregar", .raiz = repo.root, .mensagem = message, .caminhos = list });
    }

    fn variants(context: *anyopaque) versioning.Error![]const versioning.Variant {
        const repo = self(context);
        const memory = repo.memory;
        const current = at(repo.state(), 0);
        var out: std.ArrayList(versioning.Variant) = .empty;
        var lines = std.mem.tokenizeAny(u8, readFile(memory, repo.io, "variantes.txt"), "\r\n");
        while (lines.next()) |line| {
            const row = columns(memory, line);
            const name = at(row, 0);
            const item: versioning.Variant = .{
                .name = name,
                .commit = at(row, 1),
                .author = at(row, 2),
                .date = at(row, 3),
                .subject = at(row, 4),
                .signature = .unsigned,
                .current = std.mem.eql(u8, name, current),
                .archived = std.mem.startsWith(u8, name, versioning.archive_prefix),
            };
            // a principal primeiro
            if (std.mem.eql(u8, name, versioning.principal)) try out.insert(memory, 0, item) else try out.append(memory, item);
        }
        return out.items;
    }

    fn history(context: *anyopaque, count: usize) versioning.Error![]const versioning.Commit {
        const repo = self(context);
        const memory = repo.memory;
        var out: std.ArrayList(versioning.Commit) = .empty;
        var lines = std.mem.tokenizeAny(u8, readFile(memory, repo.io, "historico.txt"), "\r\n");
        while (lines.next()) |line| {
            if (out.items.len >= count) break;
            const row = columns(memory, line);
            try out.append(memory, .{
                .hash = at(row, 0),
                .parents = words(memory, at(row, 1)),
                .author = at(row, 2),
                .date = at(row, 3),
                .signer = "",
                .signature = if (std.mem.eql(u8, at(row, 4), "1")) .member else .unsigned,
                .refs = words(memory, at(row, 5)),
                .subject = at(row, 6),
            });
        }
        return out.items;
    }

    fn words(memory: std.mem.Allocator, text: []const u8) []const []const u8 {
        var out: std.ArrayList([]const u8) = .empty;
        var pieces = std.mem.tokenizeScalar(u8, text, ' ');
        while (pieces.next()) |piece| out.append(memory, piece) catch break;
        return out.items;
    }

    fn branchName(repo: *WebRepo, name: []const u8) []const u8 {
        if (std.mem.eql(u8, name, versioning.principal) or std.mem.startsWith(u8, name, versioning.variant_prefix) or std.mem.startsWith(u8, name, versioning.archive_prefix)) return name;
        return std.fmt.allocPrint(repo.memory, "{s}{s}", .{ versioning.variant_prefix, name }) catch name;
    }

    fn create(context: *anyopaque, name: []const u8) versioning.Error!void {
        const repo = self(context);
        request(.{ .op = "nova_variante", .raiz = repo.root, .variante = repo.branchName(name) });
    }

    fn switchTo(context: *anyopaque, name: []const u8) versioning.Error!void {
        const repo = self(context);
        request(.{ .op = "abrir", .raiz = repo.root, .variante = repo.branchName(name) });
    }

    fn update(context: *anyopaque) versioning.Error!versioning.MergeResult {
        const repo = self(context);
        request(.{ .op = "abrir", .raiz = repo.root, .variante = at(repo.state(), 0) });
        return .{};
    }

    /// cada entrega já vai direto para o GitHub: não há o que enviar
    fn send(_: *anyopaque) versioning.Error!void {}

    fn merge(context: *anyopaque, from: []const u8) versioning.Error!versioning.MergeResult {
        const repo = self(context);
        request(.{ .op = "juntar", .raiz = repo.root, .base = versioning.principal, .de = repo.branchName(from) });
        return .{};
    }

    fn remove(context: *anyopaque, name: []const u8) versioning.Error!void {
        const repo = self(context);
        if (!try owner(context)) return error.OwnerOnly;
        request(.{ .op = "remover", .raiz = repo.root, .variante = repo.branchName(name) });
    }

    fn archive(context: *anyopaque, name: []const u8) versioning.Error!void {
        const repo = self(context);
        const branch = repo.branchName(name);
        const short = if (std.mem.startsWith(u8, branch, versioning.variant_prefix)) branch[versioning.variant_prefix.len..] else branch;
        request(.{ .op = "renomear", .raiz = repo.root, .variante = branch, .nova = try std.fmt.allocPrint(repo.memory, "{s}{s}", .{ versioning.archive_prefix, short }) });
    }

    fn rename(context: *anyopaque, name: []const u8, new_name: []const u8) versioning.Error!void {
        const repo = self(context);
        request(.{ .op = "renomear", .raiz = repo.root, .variante = repo.branchName(name), .nova = repo.branchName(new_name) });
    }

    fn owner(context: *anyopaque) versioning.Error!bool {
        return std.mem.eql(u8, at(self(context).state(), 3), "1");
    }

    fn fileAt(_: *anyopaque, _: []const u8, _: []const u8) versioning.Error!?[]const u8 {
        return null;
    }

    // a junção campo a campo e o "Passar por cima" precisam do git: no navegador, só no PC
    fn notHere(_: *anyopaque, _: []const u8) versioning.Error!void {
        return error.NoGit;
    }
    fn notHereText(_: *anyopaque, _: []const u8) versioning.Error!void {
        return error.NoGit;
    }
    fn resolveConflicts(_: *anyopaque) versioning.Error![]const versioning.FileMerge {
        return error.NoGit;
    }
    fn writeResolved(_: *anyopaque, _: []const u8, _: std.json.Value) versioning.Error!void {
        return error.NoGit;
    }
    fn takeSide(_: *anyopaque, _: []const u8, _: versioning.Side) versioning.Error!void {
        return error.NoGit;
    }
    fn override(_: *anyopaque, _: versioning.Side) versioning.Error!void {
        return error.NoGit;
    }
    fn abortMerge(_: *anyopaque) versioning.Error!void {}
    fn requestApproval(_: *anyopaque) versioning.Error![]const u8 {
        return error.NoGit;
    }
};

/// o sha do blob do git (`blob <tamanho>\0` + o conteúdo, em SHA-1), em hexadecimal
pub fn blobSha(memory: std.mem.Allocator, bytes: []const u8) ![]const u8 {
    var hasher = std.crypto.hash.Sha1.init(.{});
    var header: [32]u8 = undefined;
    hasher.update(try std.fmt.bufPrint(&header, "blob {d}\x00", .{bytes.len}));
    hasher.update(bytes);
    var digest: [std.crypto.hash.Sha1.digest_length]u8 = undefined;
    hasher.final(&digest);
    return std.fmt.allocPrint(memory, "{x}", .{digest});
}

test "Salvar no navegador manda só o avião, e nada quando só a data mudou" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const all = try savedPaths(memory, &.{ ".aircraftsim/aberto.aero", "aerosim/aeronave.zon", "aerosim/manifesto.zon" });
    try std.testing.expectEqual(@as(usize, 2), all.len);
    try std.testing.expectEqualStrings("aerosim/aeronave.zon", all[0]);
    try std.testing.expectEqual(@as(usize, 0), (try savedPaths(memory, &.{ ".aircraftsim/aberto.aero", "aerosim/manifesto.zon" })).len);
}

test "sha do blob igual ao do git" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    // `printf 'ola\n' | git hash-object --stdin`
    try std.testing.expectEqualStrings("4734ad1a2feb87cfb9cbd476caefafd6086be643", try blobSha(arena.allocator(), "ola\n"));
}
