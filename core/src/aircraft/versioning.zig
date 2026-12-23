//! O versionamento do projeto da equipe (braço Projetos): entregar, variantes, atualizar, enviar, juntar e o
//! histórico, por trás de uma interface (`Versioning`, ponteiros de função) com duas implementações:
//!
//!   - `GitProcess`: o `git` do sistema como processo filho (no Windows, o MinGit que vai no instalador);
//!   - `None`: sem git (navegador sem conta, PC sem git): só o `.aero`; tudo responde `error.NoGit`.
//!
//! Variante = branch `variante/<nome>`; a principal é a `main`; arquivada = `arquivo/<nome>`. Tornar principal,
//! remover e passar por cima são só dos capitães (`roles.zig`; sem as regras, o `dono` da marca, pela chave dele em
//! `.aircraftsim/assinantes`). Com as regras, cada passo novo da principal é conferido (`checkPrincipal`) e uma mudança
//! sem permissão não entra. Os commits nunca levam o e-mail de ninguém. Nada do repositório é executado: clone sem submódulos e sem links.
//!
//!     var git: versioning.GitProcess = .{ .io = io, .memory = memory, .root = "Albatroz" };
//!     const repo = git.versioning();
//!     try repo.deliver("asa final", &.{"aerosim"});
//!     const lista = try repo.variants();
const std = @import("std");
const project_folder = @import("project_folder.zig");
const field_merge = @import("field_merge.zig");
const team_crypto = @import("team_crypto.zig");
const roles_mod = @import("roles.zig");
const ssh_signature = @import("ssh_signature.zig");

/// o que pode dar errado ao versionar
pub const Error = error{ NoGit, GitFailed, NotProject, OwnerOnly, Conflict, NoRemote, NeedsApproval, NeedsUpdate, OutOfMemory };

/// o prefixo das variantes
pub const variant_prefix = "variante/";
/// o prefixo das variantes arquivadas
pub const archive_prefix = "arquivo/";
/// o prefixo dos pedidos de junção (só no servidor; sem servidor, em `refs/aircraftsim/`)
pub const request_prefix = "pedido/";
/// a principal
pub const principal = "main";
const remote_principal = "refs/remotes/origin/" ++ principal;
/// o fim do e-mail que os commits levam: não é de ninguém, porque o git mostra esse campo a quem lê o repositório
pub const commit_email_domain = "@aircraftsim.local";
/// o último passo da principal do servidor já conferido
const checked_path = ".git/aircraftsim-conferida";

/// a assinatura de um commit, como o histórico mostra
pub const Signature = enum {
    /// assinado por uma chave da lista de membros
    member,
    /// assinado, mas por uma chave que ainda não está na lista (aprovar)
    unknown_key,
    /// sem assinatura
    unsigned,
    /// assinatura que não confere
    bad,

    /// a letra do `%G?` do git
    pub fn fromGit(letter: u8) Signature {
        return switch (letter) {
            'G', 'U' => .member,
            'N' => .unsigned,
            'E' => .unknown_key,
            else => .bad,
        };
    }

    /// o nome na tela
    pub fn label(signature: Signature) []const u8 {
        return switch (signature) {
            .member => "assinada",
            .unknown_key => "chave desconhecida",
            .unsigned => "sem assinatura",
            .bad => "assinatura inválida",
        };
    }
};

/// uma variante (uma branch) e o último commit dela
pub const Variant = struct {
    name: []const u8,
    commit: []const u8,
    author: []const u8,
    date: []const u8,
    subject: []const u8,
    signature: Signature,
    current: bool,
    archived: bool,

    /// o nome sem o prefixo (`variante/leve` → `leve`)
    pub fn shortName(variant: Variant) []const u8 {
        if (std.mem.startsWith(u8, variant.name, variant_prefix)) return variant.name[variant_prefix.len..];
        if (std.mem.startsWith(u8, variant.name, archive_prefix)) return variant.name[archive_prefix.len..];
        return variant.name;
    }
};

/// um commit do histórico (para o grafo das Variantes)
pub const Commit = struct {
    hash: []const u8,
    parents: []const []const u8,
    author: []const u8,
    date: []const u8,
    signer: []const u8,
    signature: Signature,
    /// as branches e marcos que apontam para ele (`main`, `variante/leve`, `tag: v1`)
    refs: []const []const u8,
    subject: []const u8,
};

/// a situação da pasta
pub const Status = struct {
    branch: []const u8 = "",
    /// os arquivos mudados e ainda não entregues
    changed: []const []const u8 = &.{},
    /// commits para enviar e para receber (com servidor)
    ahead: usize = 0,
    behind: usize = 0,
    has_remote: bool = false,
};

/// o resultado de juntar: os arquivos em conflito (vazio: juntou e fez o commit)
pub const MergeResult = struct { conflicts: []const []const u8 = &.{} };

/// um arquivo em conflito depois da junção campo a campo: o que já se juntou e os campos que falta escolher; um
/// arquivo que não é ZON (`fields` nulo) se escolhe inteiro, de um lado ou do outro
pub const FileMerge = struct { path: []const u8, fields: ?field_merge.Result };

/// o lado que vale por inteiro ("Passar por cima", só o dono)
pub const Side = enum { ours, theirs };

/// a interface do versionamento; quem usa não sabe se é o git, outro programa ou nada
pub const Versioning = struct {
    context: *anyopaque,
    vtable: *const VTable,

    /// as operações (cada uma pode demorar: a tela chama numa tarefa em segundo plano)
    pub const VTable = struct {
        status: *const fn (context: *anyopaque) Error!Status,
        deliver: *const fn (context: *anyopaque, message: []const u8, paths: []const []const u8) Error!void,
        variants: *const fn (context: *anyopaque) Error![]const Variant,
        create: *const fn (context: *anyopaque, name: []const u8) Error!void,
        switchTo: *const fn (context: *anyopaque, name: []const u8) Error!void,
        update: *const fn (context: *anyopaque) Error!MergeResult,
        send: *const fn (context: *anyopaque) Error!void,
        merge: *const fn (context: *anyopaque, from: []const u8) Error!MergeResult,
        history: *const fn (context: *anyopaque, count: usize) Error![]const Commit,
        makePrincipal: *const fn (context: *anyopaque, name: []const u8) Error!void,
        remove: *const fn (context: *anyopaque, name: []const u8) Error!void,
        archive: *const fn (context: *anyopaque, name: []const u8) Error!void,
        resolveConflicts: *const fn (context: *anyopaque) Error![]const FileMerge,
        writeResolved: *const fn (context: *anyopaque, path: []const u8, merged: std.json.Value) Error!void,
        takeSide: *const fn (context: *anyopaque, path: []const u8, side: Side) Error!void,
        finishMerge: *const fn (context: *anyopaque, message: []const u8) Error!void,
        override: *const fn (context: *anyopaque, side: Side) Error!void,
        abortMerge: *const fn (context: *anyopaque) Error!void,
        requestApproval: *const fn (context: *anyopaque) Error![]const u8,
        rename: *const fn (context: *anyopaque, name: []const u8, new_name: []const u8) Error!void,
        fileAt: *const fn (context: *anyopaque, revision: []const u8, path: []const u8) Error!?[]const u8,
        owner: *const fn (context: *anyopaque) Error!bool,
    };

    /// os arquivos mudados, a branch aberta e o que falta enviar e receber
    pub fn status(repo: Versioning) Error!Status {
        return repo.vtable.status(repo.context);
    }
    /// "Entregar…": junta os caminhos (vazio: tudo) e faz um commit assinado com a mensagem
    pub fn deliver(repo: Versioning, message: []const u8, paths: []const []const u8) Error!void {
        return repo.vtable.deliver(repo.context, message, paths);
    }
    /// as variantes (a principal primeiro)
    pub fn variants(repo: Versioning) Error![]const Variant {
        return repo.vtable.variants(repo.context);
    }
    /// cria a variante `variante/<name>` a partir da aberta e troca para ela
    pub fn create(repo: Versioning, name: []const u8) Error!void {
        return repo.vtable.create(repo.context, name);
    }
    /// troca para a variante (ou a principal)
    pub fn switchTo(repo: Versioning, name: []const u8) Error!void {
        return repo.vtable.switchTo(repo.context, name);
    }
    /// "Atualizar": traz o que está no servidor e junta na aberta
    pub fn update(repo: Versioning) Error!MergeResult {
        return repo.vtable.update(repo.context);
    }
    /// "Enviar": manda a aberta para o servidor
    pub fn send(repo: Versioning) Error!void {
        return repo.vtable.send(repo.context);
    }
    /// "Juntar": junta a variante `from` na aberta
    pub fn merge(repo: Versioning, from: []const u8) Error!MergeResult {
        return repo.vtable.merge(repo.context, from);
    }
    /// os últimos `count` commits de todas as variantes (o grafo)
    pub fn history(repo: Versioning, count: usize) Error![]const Commit {
        return repo.vtable.history(repo.context, count);
    }
    /// 🔒 a variante vira a principal; a principal de antes vira `variante/principal-<data>`
    pub fn makePrincipal(repo: Versioning, name: []const u8) Error!void {
        return repo.vtable.makePrincipal(repo.context, name);
    }
    /// 🔒 apaga a variante (aqui e no servidor)
    pub fn remove(repo: Versioning, name: []const u8) Error!void {
        return repo.vtable.remove(repo.context, name);
    }
    /// guarda a variante em `arquivo/<nome>` (some da lista, não se perde)
    pub fn archive(repo: Versioning, name: []const u8) Error!void {
        return repo.vtable.archive(repo.context, name);
    }
    /// depois de um conflito: junta campo a campo cada arquivo ZON; os que se resolveram sozinhos já ficam prontos,
    /// e a lista diz o que falta escolher
    pub fn resolveConflicts(repo: Versioning) Error![]const FileMerge {
        return repo.vtable.resolveConflicts(repo.context);
    }
    /// grava o arquivo com os campos escolhidos e marca como resolvido
    pub fn writeResolved(repo: Versioning, path: []const u8, merged: std.json.Value) Error!void {
        return repo.vtable.writeResolved(repo.context, path, merged);
    }
    /// um arquivo inteiro de um lado (o que não é ZON)
    pub fn takeSide(repo: Versioning, path: []const u8, side: Side) Error!void {
        return repo.vtable.takeSide(repo.context, path, side);
    }
    /// a junção feita: o commit assinado
    pub fn finishMerge(repo: Versioning, message: []const u8) Error!void {
        return repo.vtable.finishMerge(repo.context, message);
    }
    /// 🔒 "Passar por cima": tudo de um lado e o commit
    pub fn override(repo: Versioning, side: Side) Error!void {
        return repo.vtable.override(repo.context, side);
    }
    /// desiste da junção (volta como estava)
    pub fn abortMerge(repo: Versioning) Error!void {
        return repo.vtable.abortMerge(repo.context);
    }
    /// "Mandar para o dono aprovar": desiste da junção aqui e envia a variante aberta como `pedido/<variante>`;
    /// devolve o nome enviado
    pub fn requestApproval(repo: Versioning) Error![]const u8 {
        return repo.vtable.requestApproval(repo.context);
    }
    /// "Renomear": a variante `name` passa a se chamar `new_name`
    pub fn rename(repo: Versioning, name: []const u8, new_name: []const u8) Error!void {
        return repo.vtable.rename(repo.context, name, new_name);
    }
    /// o arquivo `path` como estava em `revision` (commit ou variante); nulo se não existia lá
    pub fn fileAt(repo: Versioning, revision: []const u8, path: []const u8) Error!?[]const u8 {
        return repo.vtable.fileAt(repo.context, revision, path);
    }
    /// este PC assina como o dono do projeto? (as ações com cadeado)
    pub fn owner(repo: Versioning) Error!bool {
        return repo.vtable.owner(repo.context);
    }
};

/// sem git: só o `.aero` (tudo responde `error.NoGit`, menos a situação, que é vazia)
pub const None = struct {
    /// a interface
    pub fn versioning(none: *None) Versioning {
        return .{ .context = none, .vtable = &.{
            .status = status,
            .deliver = deliver,
            .variants = variants,
            .create = named,
            .switchTo = named,
            .update = update,
            .send = send,
            .merge = named_merge,
            .history = history,
            .makePrincipal = named,
            .remove = named,
            .archive = named,
            .resolveConflicts = resolveConflicts,
            .writeResolved = writeResolved,
            .takeSide = takeSide,
            .finishMerge = named,
            .override = override,
            .abortMerge = abortMerge,
            .requestApproval = requestApproval,
            .rename = rename,
            .fileAt = fileAt,
            .owner = owner,
        } };
    }
    fn rename(_: *anyopaque, _: []const u8, _: []const u8) Error!void {
        return error.NoGit;
    }
    fn fileAt(_: *anyopaque, _: []const u8, _: []const u8) Error!?[]const u8 {
        return null;
    }
    fn owner(_: *anyopaque) Error!bool {
        return false;
    }
    fn status(_: *anyopaque) Error!Status {
        return .{};
    }
    fn resolveConflicts(_: *anyopaque) Error![]const FileMerge {
        return error.NoGit;
    }
    fn writeResolved(_: *anyopaque, _: []const u8, _: std.json.Value) Error!void {
        return error.NoGit;
    }
    fn takeSide(_: *anyopaque, _: []const u8, _: Side) Error!void {
        return error.NoGit;
    }
    fn override(_: *anyopaque, _: Side) Error!void {
        return error.NoGit;
    }
    fn abortMerge(_: *anyopaque) Error!void {
        return error.NoGit;
    }
    fn requestApproval(_: *anyopaque) Error![]const u8 {
        return error.NoGit;
    }
    fn deliver(_: *anyopaque, _: []const u8, _: []const []const u8) Error!void {
        return error.NoGit;
    }
    fn variants(_: *anyopaque) Error![]const Variant {
        return &.{};
    }
    fn named(_: *anyopaque, _: []const u8) Error!void {
        return error.NoGit;
    }
    fn update(_: *anyopaque) Error!MergeResult {
        return error.NoGit;
    }
    fn send(_: *anyopaque) Error!void {
        return error.NoGit;
    }
    fn named_merge(_: *anyopaque, _: []const u8) Error!MergeResult {
        return error.NoGit;
    }
    fn history(_: *anyopaque, _: usize) Error![]const Commit {
        return &.{};
    }
};

/// o `git` do sistema como processo filho, na pasta do projeto `root`
pub const GitProcess = struct {
    io: std.Io,
    /// a memória das respostas (listas, textos); quem chama libera tudo junto (uma arena)
    memory: std.mem.Allocator,
    /// a pasta do projeto
    root: []const u8,
    /// o executável (no Windows, o do MinGit que vai junto)
    program: []const u8 = "git",
    /// a última mensagem de erro do git (para a tela)
    failure: []const u8 = "",
    /// um aviso da última operação que deu certo (a principal alterada sem permissão, o salvo que foi para outra variante)
    notice: []const u8 = "",
    /// quanto uma operação pode demorar
    timeout_seconds: i64 = 120,
    /// guarda as respostas das leituras (o mesmo arquivo do mesmo commit é lido muitas vezes ao abrir um projeto) até
    /// o próximo comando que muda alguma coisa. Só para uma leitura curta: o que outro programa mudar não aparece
    remember: bool = false,
    answers: std.StringHashMapUnmanaged(Outcome) = .empty,

    /// a interface
    pub fn versioning(git: *GitProcess) Versioning {
        return .{ .context = git, .vtable = &.{
            .status = status,
            .deliver = deliver,
            .variants = variants,
            .create = create,
            .switchTo = switchTo,
            .update = update,
            .send = send,
            .merge = merge,
            .history = history,
            .makePrincipal = makePrincipal,
            .remove = remove,
            .archive = archive,
            .resolveConflicts = resolveConflicts,
            .writeResolved = writeResolved,
            .takeSide = takeSide,
            .finishMerge = finishMerge,
            .override = override,
            .abortMerge = abortMerge,
            .requestApproval = requestApproval,
            .rename = rename,
            .fileAt = fileAt,
            .owner = owner,
        } };
    }

    /// faz da pasta `folder` (que já tem a marca) um repositório com a principal e um primeiro commit
    /// Sem nome no git deste PC (`user.name`), o repositório ganha o dono da marca como nome e um e-mail que não é
    /// de ninguém (`<dono>@aircraftsim.local`), só para o commit sair
    pub fn initialize(io: std.Io, memory: std.mem.Allocator, program: []const u8, folder: []const u8, message: []const u8) Error!void {
        const marker = project_folder.openMarker(memory, io, folder) catch return error.NotProject;
        var git: GitProcess = .{ .io = io, .memory = memory, .root = folder, .program = program };
        _ = try git.run(&.{ "init", "-q", "-b", principal });
        _ = try git.run(&.{ "config", "core.symlinks", "false" });
        _ = try git.run(&.{ "config", "core.autocrlf", "false" }); // o Windows não troca os fins de linha
        try git.ensureAuthor(marker.dono);
        _ = try git.run(&.{ "add", "-A" });
        _ = try git.run(&.{ "commit", "-q", "-m", message });
    }

    // ------------------------------------------------------------------ os commits por dentro

    /// a variante aberta (vazio: nenhuma)
    pub fn currentName(git: *GitProcess) Error![]const u8 {
        return std.mem.trim(u8, (try git.runAllowingFailure(&.{ "symbolic-ref", "--short", "-q", "HEAD" })).output, " \r\n");
    }

    /// o commit de uma variante ou revisão, daqui ou do servidor (o próprio nome, se não achou)
    fn resolve(git: *GitProcess, name: []const u8) Error![]const u8 {
        for ([_][]const u8{ "", "refs/remotes/origin/" }) |where| {
            const found = try git.runAllowingFailure(&.{ "rev-parse", "-q", "--verify", try std.fmt.allocPrint(git.memory, "{s}{s}^{{commit}}", .{ where, name }) });
            if (found.ok) return std.mem.trim(u8, found.output, " \r\n");
        }
        return name;
    }

    /// `ancestor` já está em `commit`?
    fn contains(git: *GitProcess, commit: []const u8, ancestor: []const u8) Error!bool {
        return (try git.runAllowingFailure(&.{ "merge-base", "--is-ancestor", ancestor, commit })).ok;
    }

    fn linesOf(git: *GitProcess, arguments: []const []const u8) Error![]const []const u8 {
        var out: std.ArrayList([]const u8) = .empty;
        var items = std.mem.tokenizeAny(u8, try git.run(arguments), "\x00\r\n");
        while (items.next()) |item| try out.append(git.memory, item);
        return out.items;
    }

    fn object(git: *GitProcess, commit: []const u8) Error!roles_mod.Object {
        return roles_mod.parseObject(git.memory, try git.run(&.{ "cat-file", "commit", commit })) catch error.GitFailed;
    }

    /// grava `text` num arquivo em `.git` para o git ler (evita o limite de tamanho da linha de comando)
    fn scratch(git: *GitProcess, text: []const u8) Error![]const u8 {
        const name = ".git/aircraftsim-texto";
        const full = try std.fs.path.join(git.memory, &.{ git.root, name });
        std.Io.Dir.cwd().writeFile(git.io, .{ .sub_path = full, .data = text }) catch return error.GitFailed;
        return name;
    }

    /// um commit novo, assinado, com o conteúdo de `source` e os pais `parents`, sem mexer na pasta
    fn commitTree(git: *GitProcess, source: []const u8, parents: []const []const u8, message: []const u8) Error![]const u8 {
        try git.ensureProjectAuthor();
        var arguments: std.ArrayList([]const u8) = .empty;
        try arguments.append(git.memory, "commit-tree");
        if (std.mem.eql(u8, try git.getConfig("commit.gpgsign"), "true")) try arguments.append(git.memory, "-S");
        for (parents) |parent| try arguments.appendSlice(git.memory, &.{ "-p", parent });
        try arguments.appendSlice(git.memory, &.{ "-F", try git.scratch(message), try std.fmt.allocPrint(git.memory, "{s}^{{tree}}", .{source}) });
        return std.mem.trim(u8, try git.run(arguments.items), " \r\n");
    }

    /// a chave deste PC (a privada ao lado da pública que assina)
    fn ownKey(git: *GitProcess) Error!?ssh_signature.Key {
        const public_path = try git.getConfig("user.signingkey");
        if (public_path.len == 0) return null;
        const private = if (std.mem.endsWith(u8, public_path, ".pub")) public_path[0 .. public_path.len - 4] else public_path;
        const text = std.Io.Dir.cwd().readFileAlloc(git.io, private, git.memory, .limited(1 << 16)) catch return null;
        return ssh_signature.Key.parsePrivate(git.memory, text) catch null;
    }

    fn privateEmail(line: []const u8) bool {
        const start = std.mem.lastIndexOfScalar(u8, line, '<') orelse return false;
        const end = std.mem.lastIndexOfScalar(u8, line, '>') orelse return false;
        if (end <= start) return false;
        const email = line[start + 1 .. end];
        for ([_][]const u8{ commit_email_domain, "@users.noreply.github.com", "noreply@github.com" }) |safe| if (std.mem.endsWith(u8, email, safe)) return false;
        return std.mem.indexOfScalar(u8, email, '@') != null;
    }

    /// refaz os commits que ainda não foram para o servidor e levam o e-mail de alguém (o git guarda o e-mail do autor
    /// aberto, e o GitHub recusa o envio com GH007): o e-mail vira `<nome>@aircraftsim.local`, o conteúdo e as datas
    /// ficam, e o que era assinado por este PC é assinado de novo. O que já foi enviado não muda
    pub fn hideEmails(git: *GitProcess) Error!void {
        const merging = (try git.runAllowingFailure(&.{ "rev-parse", "-q", "--verify", "MERGE_HEAD" })).ok;
        if (merging) return;
        const people = try git.run(&.{ "log", "--branches", "--tags", "--format=<%ae>%n<%ce>", "--not", "--remotes" });
        var lines = std.mem.tokenizeAny(u8, people, "\r\n");
        while (lines.next()) |line| {
            if (privateEmail(line)) break;
        } else return;
        const key = try git.ownKey();
        var renewed: std.StringHashMapUnmanaged([]const u8) = .empty;
        for (try git.linesOf(&.{ "rev-list", "--reverse", "--topo-order", "--branches", "--tags", "--not", "--remotes" })) |hash| {
            const old = try git.object(hash);
            const end = std.mem.indexOf(u8, old.payload, "\n\n") orelse return error.GitFailed;
            var text: std.ArrayList(u8) = .empty;
            var changed = false;
            var headers = std.mem.splitScalar(u8, old.payload[0..end], '\n');
            while (headers.next()) |line| {
                const person = std.mem.startsWith(u8, line, "author ") or std.mem.startsWith(u8, line, "committer ");
                if (std.mem.startsWith(u8, line, "parent ")) {
                    const parent = line["parent ".len..];
                    const now = renewed.get(parent) orelse parent;
                    changed = changed or !std.mem.eql(u8, now, parent);
                    try text.print(git.memory, "parent {s}\n", .{now});
                } else if (person and privateEmail(line)) {
                    changed = true;
                    const start = std.mem.lastIndexOfScalar(u8, line, '<').?;
                    const stop = std.mem.lastIndexOfScalar(u8, line, '>').?;
                    const name_start = std.mem.indexOfScalar(u8, line, ' ').? + 1;
                    const name = line[name_start..start];
                    const visible = std.mem.trim(u8, name[0 .. std.mem.indexOfScalar(u8, name, '@') orelse name.len], " ");
                    const slug = roles_mod.slug(git.memory, visible) catch return error.OutOfMemory;
                    try text.print(git.memory, "{s}{s} <{s}{s}>{s}\n", .{ line[0..name_start], visible, if (slug.len > 0) slug else "membro", commit_email_domain, line[stop + 1 ..] });
                } else try text.print(git.memory, "{s}\n", .{line});
            }
            if (!changed) continue;
            try text.appendSlice(git.memory, old.payload[end + 1 ..]);
            var complete: []const u8 = text.items;
            if (old.signature.len > 0) {
                const signed = ssh_signature.parse(git.memory, old.signature) catch null;
                const own = key orelse return git.fail("a chave que assinou as entregas não está neste PC");
                if (signed == null or !std.mem.eql(u8, &signed.?.public, &own.pair.public_key.toBytes())) return git.fail("há uma entrega de outra chave com e-mail, ainda não enviada: envie do PC dela");
                const signature = ssh_signature.sign(git.memory, own, "git", complete) catch return error.GitFailed;
                complete = roles_mod.withSignature(git.memory, complete, signature) catch return error.GitFailed;
            }
            const now = std.mem.trim(u8, try git.run(&.{ "hash-object", "-t", "commit", "-w", "--no-filters", try git.scratch(complete) }), " \r\n");
            try renewed.put(git.memory, hash, now);
        }
        var refs = std.mem.tokenizeAny(u8, try git.run(&.{ "for-each-ref", "--format=%(refname) %(objectname)", "refs/heads/", "refs/tags/" }), "\r\n");
        while (refs.next()) |line| {
            const cut = std.mem.indexOfScalar(u8, line, ' ') orelse continue;
            if (renewed.get(line[cut + 1 ..])) |now| _ = try git.run(&.{ "update-ref", line[0..cut], now, line[cut + 1 ..] });
        }
    }

    fn fail(git: *GitProcess, reason: []const u8) Error {
        git.failure = reason;
        return error.GitFailed;
    }

    // ------------------------------------------------------------------ os papéis e a principal

    /// as regras do projeto em `revision` (nulo: o projeto não tem)
    pub fn rolesAt(git: *GitProcess, revision: []const u8) Error!?roles_mod.Roles {
        const result = try git.runAllowingFailure(&.{ "show", try std.fmt.allocPrint(git.memory, "{s}:{s}", .{ revision, roles_mod.path }) });
        if (!result.ok) return null;
        return roles_mod.parse(git.memory, result.output) catch git.fail("o arquivo dos papéis não abriu");
    }

    /// a lista de assinantes em `revision` (vazia: não tem)
    pub fn signersAt(git: *GitProcess, revision: []const u8) Error![]const u8 {
        const result = try git.runAllowingFailure(&.{ "show", try std.fmt.allocPrint(git.memory, "{s}:{s}", .{ revision, project_folder.signers_path }) });
        return if (result.ok) result.output else "";
    }

    /// o nome de quem está neste PC na lista de assinantes (nulo: a chave dele não foi aprovada)
    pub fn ownName(git: *GitProcess) Error!?[]const u8 {
        const key_path = try git.getConfig("user.signingkey");
        if (key_path.len == 0) return null;
        const public_path = if (std.mem.endsWith(u8, key_path, ".pub")) key_path else try std.fmt.allocPrint(git.memory, "{s}.pub", .{key_path});
        const public = std.Io.Dir.cwd().readFileAlloc(git.io, public_path, git.memory, .limited(1 << 16)) catch return null;
        const own = keyOf(public) orelse return null;
        const signers_path = try std.fs.path.join(git.memory, &.{ git.root, project_folder.signers_path });
        const here = std.Io.Dir.cwd().readFileAlloc(git.io, signers_path, git.memory, .limited(1 << 20)) catch "";
        for ([_][]const u8{ try git.signersAt(principal), here }) |signers| {
            var lines = std.mem.tokenizeAny(u8, signers, "\r\n");
            while (lines.next()) |line| {
                if (line[0] == '#') continue;
                const name = line[0 .. std.mem.indexOfAny(u8, line, " \t") orelse continue];
                if (ownerKeyMatches(line, name, own)) return name;
            }
        }
        return null;
    }

    /// quem fez os commits que `tip` tem e `base` não (os que ninguém da lista assinou ficam de fora)
    fn authorsOf(git: *GitProcess, signers: []const u8, base: []const u8, tip: []const u8) Error![]const []const u8 {
        var out: std.ArrayList([]const u8) = .empty;
        for (try git.linesOf(&.{ "rev-list", "--no-merges", tip, "--not", base })) |hash| {
            const name = roles_mod.signerOf(git.memory, signers, try git.object(hash)) orelse continue;
            if (!roles_mod.has(out.items, name)) try out.append(git.memory, name);
        }
        return out.items;
    }

    /// o que há de errado no passo `commit` da principal, pelas regras do passo anterior (nulo: vale)
    fn stepProblem(git: *GitProcess, commit: []const u8) Error!?[]const u8 {
        const step = try git.object(commit);
        if (step.parents.len == 0) return null;
        const before = step.parents[0];
        const signers = try git.signersAt(before);
        const signer = roles_mod.signerOf(git.memory, signers, step);
        const rules = (try git.rolesAt(before)) orelse {
            // o passo que cria as regras: só o dono da marca
            if ((try git.rolesAt(commit)) == null) return null;
            const text = (try git.runAllowingFailure(&.{ "show", try std.fmt.allocPrint(git.memory, "{s}:{s}", .{ before, project_folder.marker_name }) })).output;
            const marker = project_folder.readMarker(git.memory, text) catch return "a marca do projeto não abriu";
            if (signer) |name| if (std.ascii.eqlIgnoreCase(name, marker.dono)) return null;
            return "os papéis não foram criados pelo dono";
        };
        const who = signer orelse return "sem a assinatura de um membro";
        const files = try git.linesOf(&.{ "diff", "--name-only", "--no-renames", "-z", before, commit });
        var approvers: std.ArrayList([]const u8) = .empty;
        try approvers.append(git.memory, who);
        var authors: []const []const u8 = &.{who};
        if (step.parents.len > 1) {
            authors = try git.authorsOf(signers, before, step.parents[1]);
            // a aprovação de outra pessoa vale para o conteúdo que ela viu: a junção tem de ser igual a ele
            if (std.mem.eql(u8, step.tree, (try git.object(step.parents[1])).tree))
                try approvers.appendSlice(git.memory, roles_mod.approversIn(git.memory, signers, step.message, step.parents[1]) catch return error.OutOfMemory);
        }
        const missing = roles_mod.missing(git.memory, rules, authors, approvers.items, files) catch return error.OutOfMemory;
        if (missing.len == 0) return null;
        return try std.fmt.allocPrint(git.memory, "{s} mudou sem aprovação: {s}", .{ who, try std.mem.join(git.memory, ", ", missing) });
    }

    /// confere os passos novos da principal do servidor (depois de um `fetch`); devolve o último que vale (vazio: não há
    /// principal lá). Um passo sem permissão vira o aviso `notice`, e o que vem depois dele não entra
    pub fn checkPrincipal(git: *GitProcess) Error![]const u8 {
        const tip_result = try git.runAllowingFailure(&.{ "rev-parse", "-q", "--verify", remote_principal });
        if (!tip_result.ok) return "";
        const tip = std.mem.trim(u8, tip_result.output, " \r\n");
        const checked_full = try std.fs.path.join(git.memory, &.{ git.root, checked_path });
        var known = std.mem.trim(u8, std.Io.Dir.cwd().readFileAlloc(git.io, checked_full, git.memory, .limited(128)) catch "", " \r\n");
        if (known.len > 0 and !try git.contains(tip, known)) {
            git.notice = "o histórico da principal foi trocado no servidor; continua valendo a deste PC";
            return known;
        }
        if (known.len == 0) {
            // a primeira conferência começa onde as regras nasceram
            const born = try git.linesOf(&.{ "rev-list", "--first-parent", "--reverse", tip, "--", roles_mod.path });
            if (born.len == 0) return tip;
            known = if (try git.stepProblem(born[0])) |reason| {
                git.notice = reason;
                return try git.resolve(try std.fmt.allocPrint(git.memory, "{s}^1", .{born[0]}));
            } else born[0];
        }
        for (try git.linesOf(&.{ "rev-list", "--first-parent", "--reverse", try std.fmt.allocPrint(git.memory, "{s}..{s}", .{ known, tip }) })) |step| {
            if (try git.stepProblem(step)) |reason| {
                git.notice = try std.fmt.allocPrint(git.memory, "principal alterada sem permissão: {s}", .{reason});
                break;
            }
            known = step;
        }
        std.Io.Dir.cwd().writeFile(git.io, .{ .sub_path = checked_full, .data = known }) catch {};
        return known;
    }

    /// com outra variante aberta, a principal daqui avança até `valid`, se só falta avançar
    fn forwardPrincipal(git: *GitProcess, valid: []const u8) Error!void {
        if (valid.len == 0) return;
        const here = try git.runAllowingFailure(&.{ "rev-parse", "-q", "--verify", "refs/heads/" ++ principal });
        if (here.ok and !try git.contains(valid, principal)) return;
        _ = try git.run(&.{ "update-ref", "refs/heads/" ++ principal, valid });
    }

    /// abre a principal e traz o que vale do servidor
    fn syncPrincipal(git: *GitProcess) Error!void {
        const with_server = try git.hasRemote();
        if (with_server) _ = try git.run(&.{ "fetch", "-q", "--prune", "origin" });
        const valid = if (with_server) try git.checkPrincipal() else "";
        if (!std.mem.eql(u8, try git.currentName(), principal)) {
            try git.forwardPrincipal(valid);
            try git.openBranch(principal);
        }
        if (valid.len == 0 or try git.contains(principal, valid)) return;
        try git.ensureProjectAuthor();
        const result = try git.joined(try git.runAllowingFailure(&.{ "merge", "--no-edit", "-q", valid }));
        if (result.conflicts.len > 0) {
            _ = try git.runAllowingFailure(&.{ "merge", "--abort" });
            return git.fail("a principal deste PC e a do servidor mudaram a mesma coisa: use Atualizar nela antes");
        }
        try git.flipUpdate();
    }

    /// atualizar a principal com trabalho ainda não enviado cria uma junção com o daqui na frente; com as regras, o do
    /// servidor é que tem de ser o passo anterior (senão a mudança dos outros sai com a assinatura de quem atualizou)
    fn flipUpdate(git: *GitProcess) Error!void {
        if (!std.mem.eql(u8, try git.currentName(), principal)) return;
        const step = try git.object("HEAD");
        if (step.parents.len != 2 or !try git.contains(remote_principal, step.parents[1])) return;
        if ((try git.rolesAt(step.parents[1])) == null) return;
        const flipped = try git.commitTree("HEAD", &.{ step.parents[1], step.parents[0] }, step.message);
        _ = try git.run(&.{ "reset", "--soft", "-q", flipped });
    }

    /// antes de enviar a principal: os passos daqui valem pelas regras?
    fn checkOwnSteps(git: *GitProcess) Error!void {
        if (!(try git.runAllowingFailure(&.{ "rev-parse", "-q", "--verify", remote_principal })).ok) return;
        for (try git.linesOf(&.{ "rev-list", "--first-parent", "--reverse", remote_principal ++ ".." ++ principal })) |step| if (try git.stepProblem(step)) |reason| {
            git.failure = reason;
            return error.NeedsApproval;
        };
    }

    /// uma entrega na principal que as regras não deixam direto: abre uma variante (com o que está por entregar junto)
    /// e a entrega sai nela
    fn leavePrincipal(git: *GitProcess) Error!void {
        if (!std.mem.eql(u8, try git.currentName(), principal)) return;
        const rules = (try git.rolesAt("HEAD")) orelse return;
        const files = try git.linesOf(&.{ "diff", "--cached", "--name-only", "--no-renames", "-z" });
        const own = (try git.ownName()) orelse "";
        const people: []const []const u8 = if (own.len > 0) &.{own} else &.{};
        const missing = roles_mod.missing(git.memory, rules, people, people, files) catch return error.OutOfMemory;
        if (missing.len == 0) return;
        const folder = if (roles_mod.areaNamed(rules, missing[0])) |index| roles_mod.branchFolder(git.memory, rules, index) catch return error.OutOfMemory else "geral";
        const person = roles_mod.slug(git.memory, own) catch return error.OutOfMemory;
        var number: usize = 1;
        while (number < 1000) : (number += 1) {
            const name = try std.fmt.allocPrint(git.memory, "{s}{s}/{s}-{d}", .{ variant_prefix, folder, if (person.len > 0) person else "membro", number });
            if (!std.mem.eql(u8, try git.resolve(name), name)) continue; // já existe
            _ = try git.run(&.{ "switch", "-q", "-c", name });
            git.notice = try std.fmt.allocPrint(git.memory, "a principal pede aprovação: ficou na variante {s}", .{name[variant_prefix.len..]});
            return;
        }
        return error.GitFailed;
    }

    /// o que falta aprovar para o conteúdo de `commit` entrar na principal daqui, com `approvers` aprovando
    fn missingFor(git: *GitProcess, commit: []const u8, approvers: []const []const u8) Error![]const []const u8 {
        const rules = (try git.rolesAt(principal)) orelse return &.{};
        const files = try git.linesOf(&.{ "diff", "--name-only", "--no-renames", "-z", try std.fmt.allocPrint(git.memory, principal ++ "...{s}", .{commit}) });
        const authors = try git.authorsOf(try git.signersAt(principal), principal, commit);
        return roles_mod.missing(git.memory, rules, authors, approvers, files) catch error.OutOfMemory;
    }

    /// a junção que o git deixou pela metade: resolve sozinho o que não é conflito de verdade; o que sobra, a tela pergunta
    fn joined(git: *GitProcess, outcome: Outcome) Error!MergeResult {
        if (outcome.ok) return .{};
        const reason = git.failure;
        if ((try git.conflicts()).len == 0) return git.fail(reason);
        _ = try git.versioning().resolveConflicts();
        const left = try git.conflicts();
        if (left.len > 0) return .{ .conflicts = left };
        _ = try git.run(&.{ "commit", "-q", "--no-edit" });
        return .{};
    }

    /// "Juntar na principal": confere antes se quem está neste PC pode (`error.NeedsApproval`, com o que falta em
    /// `failure`), traz a principal do servidor, junta e envia. `approvals`: as aprovações assinadas do pedido
    /// (`error.NeedsUpdate`: elas só valem com a variante em dia com a principal); `revision`: o commit exato (vazio: a
    /// ponta da variante)
    pub fn mergeIntoPrincipal(git: *GitProcess, from: []const u8, revision: []const u8, approvals: []const []const u8) Error!MergeResult {
        const branch = try git.branchName(from);
        const commit = if (revision.len > 0) revision else try git.resolve(branch);
        try git.syncPrincipal();
        const signatures = try std.mem.join(git.memory, "\n", approvals);
        if ((try git.rolesAt(principal)) != null) {
            const own = (try git.ownName()) orelse return git.fail("a chave deste PC ainda não foi aprovada no projeto");
            var approvers: std.ArrayList([]const u8) = .empty;
            try approvers.append(git.memory, own);
            if ((try git.missingFor(commit, approvers.items)).len > 0) {
                try approvers.appendSlice(git.memory, roles_mod.approversIn(git.memory, try git.signersAt(principal), signatures, commit) catch return error.OutOfMemory);
                const missing = try git.missingFor(commit, approvers.items);
                if (missing.len > 0) {
                    git.failure = try std.mem.join(git.memory, ", ", missing);
                    return error.NeedsApproval;
                }
                if (!try git.contains(commit, principal)) return error.NeedsUpdate;
            }
        }
        const message = try std.fmt.allocPrint(git.memory, "Juntar {s}\n\n{s}", .{ branch, signatures });
        try git.ensureProjectAuthor();
        const result = try git.joined(try git.runAllowingFailure(&.{ "merge", "--no-ff", "--no-edit", "-q", "-F", try git.scratch(message), commit }));
        if (result.conflicts.len == 0) try git.closeMerge();
        return result;
    }

    /// depois de juntar na principal num projeto com regras: confere o passo como os outros PCs vão conferir e envia; se
    /// não vale ou o envio falha, a principal volta ao que era
    pub fn closeMerge(git: *GitProcess) Error!void {
        const step = try git.object("HEAD");
        if (step.parents.len < 2 or (try git.rolesAt(step.parents[0])) == null) return;
        if (try git.stepProblem("HEAD")) |reason| {
            _ = try git.runAllowingFailure(&.{ "reset", "--keep", "-q", step.parents[0] });
            git.failure = reason;
            return error.NeedsApproval;
        }
        if (!try git.hasRemote()) return;
        try git.hideEmails();
        const sent = try git.runAllowingFailure(&.{ "push", "-q", "-u", "origin", principal });
        if (sent.ok) return;
        const reason = git.failure;
        _ = try git.runAllowingFailure(&.{ "reset", "--keep", "-q", step.parents[0] });
        return git.fail(reason);
    }

    /// "Atualizar com a principal": a variante aberta recebe o que a principal tem de novo
    pub fn updateFromPrincipal(git: *GitProcess) Error!MergeResult {
        if (try git.hasRemote()) {
            _ = try git.run(&.{ "fetch", "-q", "--prune", "origin" });
            try git.forwardPrincipal(try git.checkPrincipal());
        }
        try git.ensureProjectAuthor();
        return git.joined(try git.runAllowingFailure(&.{ "merge", "--no-edit", "-q", "-m", "Atualizar com a principal", principal }));
    }

    /// "Nova variante a partir de…": `base` é uma variante, a principal ou um commit
    pub fn createFrom(git: *GitProcess, name: []const u8, base: []const u8) Error!void {
        const branch = try git.branchName(name);
        if (std.mem.eql(u8, base, "HEAD")) {
            _ = try git.run(&.{ "switch", "-q", "--no-track", "-c", branch });
            return;
        }
        const from = try git.resolve(base);
        try git.keepWork("Salvo antes da variante nova");
        _ = try git.run(&.{ "switch", "-q", "--discard-changes", "--no-track", "-c", branch, from });
    }

    /// os arquivos que mudam de `before` para `after`
    pub fn changedFiles(git: *GitProcess, before: []const u8, after: []const u8) Error![]const []const u8 {
        return git.linesOf(&.{ "diff", "--name-only", "--no-renames", "-z", before, after });
    }

    /// o commit de onde `commit` saiu da principal (o "antes" das diferenças de um pedido)
    pub fn baseOf(git: *GitProcess, commit: []const u8) Error![]const u8 {
        return std.mem.trim(u8, try git.run(&.{ "merge-base", principal, commit }), " \r\n");
    }

    /// "Desfazer no servidor" (só capitão): a principal de lá volta ao último passo que vale
    pub fn undoOnServer(git: *GitProcess) Error!void {
        try git.requireOwner();
        _ = try git.run(&.{ "fetch", "-q", "--prune", "origin" });
        const tip = std.mem.trim(u8, try git.run(&.{ "rev-parse", remote_principal }), " \r\n");
        const valid = try git.checkPrincipal();
        git.notice = "";
        if (std.mem.eql(u8, tip, valid)) return;
        _ = try git.run(&.{ "push", "-q", "--force-with-lease=" ++ principal ++ ":" ++ remote_principal, "origin", try std.fmt.allocPrint(git.memory, "{s}:refs/heads/{s}", .{ valid, principal }) });
    }

    /// abre a principal para mudar o que só vale nela (as regras, os assinantes, as chaves); devolve a variante que
    /// estava aberta, para o `reopen`. Não vai ao servidor
    pub fn openPrincipal(git: *GitProcess) Error![]const u8 {
        const before = try git.currentName();
        if (!std.mem.eql(u8, before, principal)) try git.openBranch(principal);
        return before;
    }

    /// traz e envia a principal, e volta para a variante que estava aberta (sem servidor: nada)
    pub fn sendPrincipal(git: *GitProcess) Error!void {
        if (!try git.hasRemote()) return;
        const before = try git.currentName();
        _ = try git.run(&.{ "fetch", "-q", "--prune", "origin" });
        if (!try git.contains(principal, remote_principal)) try git.syncPrincipal(); // abre a principal só se há o que trazer
        try git.hideEmails();
        try git.checkOwnSteps();
        _ = try git.run(&.{ "push", "-q", "-u", "origin", principal });
        try git.reopen(before);
    }

    /// grava as regras na principal (só capitão), com o commit `message`, e envia
    pub fn saveRoles(git: *GitProcess, rules: roles_mod.Roles, message: []const u8) Error!void {
        try git.requireOwner();
        if (roles_mod.problem(rules)) |reason| return git.fail(reason);
        const before = try git.openPrincipal();
        const text = roles_mod.toZon(git.memory, rules) catch return error.OutOfMemory;
        project_folder.writeFiles(git.memory, git.io, git.root, &.{.{ .path = roles_mod.path, .data = text }}) catch return error.GitFailed;
        deliver(git, message, &.{roles_mod.path}) catch |err| {
            const reason = git.failure;
            git.reopen(before) catch {};
            git.failure = reason;
            return err;
        };
        // gravado neste PC; sem conseguir enviar agora, vai junto no próximo "Enviar"
        git.sendPrincipal() catch |err| {
            git.notice = try std.fmt.allocPrint(git.memory, "guardado neste PC, mas não enviado: {s}", .{if (git.failure.len > 0) git.failure else @errorName(err)});
        };
        try git.reopen(before);
    }

    /// as chaves da equipe lacradas que valem (as da principal: uma variante antiga ainda tem as de antes de uma troca)
    pub fn sealedKeys(git: *GitProcess) Error!struct { names: []const []const u8, texts: []const []const u8 } {
        const folder = team_crypto.sealed_folder ++ "/";
        var names: std.ArrayList([]const u8) = .empty;
        var texts: std.ArrayList([]const u8) = .empty;
        const found = try git.runAllowingFailure(&.{ "ls-tree", "-r", "-l", "-z", principal, "--", folder });
        var sizes: std.ArrayList(usize) = .empty;
        var wanted: std.ArrayList([]const u8) = .empty;
        try wanted.append(git.memory, "show");
        var files = std.mem.tokenizeScalar(u8, if (found.ok) found.output else "", 0);
        while (files.next()) |entry| { // "modo blob hash    tamanho\tarquivo"
            const tab = std.mem.indexOfScalar(u8, entry, '\t') orelse continue;
            var words = std.mem.tokenizeScalar(u8, entry[0..tab], ' ');
            for (0..3) |_| _ = words.next();
            try sizes.append(git.memory, std.fmt.parseInt(usize, words.next() orelse continue, 10) catch continue);
            try names.append(git.memory, entry[tab + 1 + folder.len ..]);
            try wanted.append(git.memory, try std.fmt.allocPrint(git.memory, "{s}:{s}", .{ principal, entry[tab + 1 ..] }));
        }
        if (names.items.len == 0) return .{ .names = &.{}, .texts = &.{} };
        // todas de uma vez: um processo do git por chave demora no Windows. Saem coladas, e o tamanho separa
        const together = try git.run(wanted.items);
        var at: usize = 0;
        for (sizes.items) |size| {
            if (at + size > together.len) return git.fail("as chaves da equipe não vieram inteiras");
            try texts.append(git.memory, together[at..][0..size]);
            at += size;
        }
        return .{ .names = names.items, .texts = texts.items };
    }

    /// volta para a variante `before` depois do `openPrincipal`
    pub fn reopen(git: *GitProcess, before: []const u8) Error!void {
        if (before.len == 0 or std.mem.eql(u8, before, principal)) return;
        try git.openBranch(before);
    }

    // ------------------------------------------------------------------ os pedidos de junção

    /// um pedido como a tela mostra
    pub const Pending = struct {
        /// o nome do ramo do pedido, sem o prefixo
        name: []const u8,
        /// o commit a revisar
        commit: []const u8,
        date: []const u8,
        data: roles_mod.Request,
        /// as áreas em que a mudança mexe, e as que ainda faltam aprovar agora e depois de este PC aprovar
        areas: []const []const u8,
        missing: []const []const u8,
        missing_with_me: []const []const u8,
        /// a principal andou depois da variante
        stale: bool,
        /// a aprovação de quem está neste PC serve para alguma coisa
        for_me: bool,
    };

    fn requestFolder(git: *GitProcess) Error![]const u8 {
        return if (try git.hasRemote()) "refs/remotes/origin/" ++ request_prefix else "refs/aircraftsim/" ++ request_prefix;
    }

    /// os pedidos abertos (os do servidor, da última vez que se buscou)
    pub fn requests(git: *GitProcess) Error![]const Pending {
        var out: std.ArrayList(Pending) = .empty;
        const folder = try git.requestFolder();
        const own = (try git.ownName()) orelse "";
        const signers = try git.signersAt(principal);
        const found_rules = try git.rolesAt(principal);
        const rules: roles_mod.Roles = found_rules orelse .{};
        const manages = try git.isOwner();
        for (try git.linesOf(&.{ "for-each-ref", "--format=%(refname)", folder })) |ref| {
            const step = git.object(ref) catch continue;
            if (step.parents.len == 0) continue;
            const commit = step.parents[0];
            const cut = std.mem.indexOf(u8, step.message, "\n\n") orelse continue; // um pedido de antes, sem ficha
            const data = roles_mod.parseRequest(git.memory, git.revealed(std.mem.trim(u8, step.message[cut..], "\r\n"))) catch continue;
            if (try git.contains(principal, commit)) continue; // já entrou
            const files = try git.linesOf(&.{ "diff", "--name-only", "--no-renames", "-z", try std.fmt.allocPrint(git.memory, principal ++ "...{s}", .{commit}) });
            const signatures = try std.mem.join(git.memory, "\n", data.aprovacoes);
            const approvers = roles_mod.approversIn(git.memory, signers, signatures, commit) catch return error.OutOfMemory;
            const with_me = if (own.len > 0) try std.mem.concat(git.memory, []const u8, &.{ approvers, &.{own} }) else approvers;
            const missing = try git.missingFor(commit, approvers);
            const missing_with_me = try git.missingFor(commit, with_me);
            try out.append(git.memory, .{
                .name = ref[folder.len..],
                .commit = commit,
                .date = std.mem.trim(u8, try git.run(&.{ "log", "-1", "--format=%cI", ref }), " \r\n"),
                .data = data,
                .areas = roles_mod.touched(git.memory, rules, files) catch return error.OutOfMemory,
                .missing = missing,
                .missing_with_me = missing_with_me,
                .stale = !try git.contains(commit, principal),
                .for_me = if (found_rules != null) missing_with_me.len < missing.len or (missing.len == 0 and own.len > 0) else manages,
            });
        }
        return out.items;
    }

    /// grava o pedido `data` do commit `commit` (cifrado com a chave da equipe) e envia
    fn writeRequest(git: *GitProcess, name: []const u8, commit: []const u8, data: roles_mod.Request) Error!void {
        const plain = roles_mod.toZon(git.memory, data) catch return error.OutOfMemory;
        const text = if (team_crypto.loadLocal(git.io, git.root)) |key|
            team_crypto.encrypt(git.memory, git.io, key, plain) catch return error.GitFailed
        else if (git.cipherRequired()) return git.fail("este PC ainda não tem a chave da equipe") else plain;
        const step = try git.commitTree(commit, &.{commit}, try std.fmt.allocPrint(git.memory, "Pedido de junção\n\n{s}", .{text}));
        if (try git.hasRemote()) {
            _ = try git.run(&.{ "push", "-q", "--force", "origin", try std.fmt.allocPrint(git.memory, "{s}:refs/heads/{s}{s}", .{ step, request_prefix, name }) });
        } else _ = try git.run(&.{ "update-ref", try std.fmt.allocPrint(git.memory, "refs/aircraftsim/{s}{s}", .{ request_prefix, name }), step });
    }

    /// "Pedir para juntar": a variante `branch` como está agora vira um pedido (um pedido dela de antes é trocado, com
    /// os comentários; as aprovações dele não valem para o conteúdo novo)
    pub fn askToMerge(git: *GitProcess, branch: []const u8, title: []const u8) Error!void {
        try git.hideEmails();
        const commit = try git.resolve(try git.branchName(branch));
        const name = if (std.mem.startsWith(u8, branch, variant_prefix)) branch[variant_prefix.len..] else branch;
        var data: roles_mod.Request = .{};
        for (try git.requests()) |old| if (std.mem.eql(u8, old.name, name)) {
            data = old.data;
        };
        data.titulo = title;
        data.quem = (try git.ownName()) orelse "";
        data.variante = branch;
        data.estado = .aberto;
        data.aprovacoes = &.{};
        if (try git.hasRemote()) _ = try git.runAllowingFailure(&.{ "push", "-q", "-u", "origin", branch });
        try git.writeRequest(name, commit, data);
    }

    fn requestNamed(git: *GitProcess, name: []const u8) Error!Pending {
        if (try git.hasRemote()) _ = try git.run(&.{ "fetch", "-q", "--prune", "origin" });
        for (try git.requests()) |item| if (std.mem.eql(u8, item.name, name)) return item;
        return git.fail("o pedido não existe mais");
    }

    /// "Aprovar": se com isto nada falta, junta na principal; senão guarda a aprovação assinada no pedido, e o aviso diz
    /// quem falta. `commit` é o que a pessoa viu: se a variante mudou depois, não aprova
    pub fn approve(git: *GitProcess, name: []const u8, commit: []const u8) Error!MergeResult {
        const item = try git.requestNamed(name);
        if (!std.mem.eql(u8, item.commit, commit)) return git.fail("a variante mudou depois que você abriu o pedido: confira de novo");
        if (item.missing_with_me.len == 0) {
            const result = try git.mergeIntoPrincipal(item.data.variante, commit, item.data.aprovacoes);
            if (result.conflicts.len == 0) try git.dropRequest(name);
            return result;
        }
        if (item.missing_with_me.len == item.missing.len) {
            git.failure = try std.mem.join(git.memory, ", ", item.missing);
            return error.NeedsApproval;
        }
        const key = (try git.ownKey()) orelse return git.fail("sem a chave deste PC");
        const signature = ssh_signature.sign(git.memory, key, roles_mod.approval_namespace, commit) catch return error.GitFailed;
        var data = item.data;
        data.aprovacoes = try std.mem.concat(git.memory, []const u8, &.{ data.aprovacoes, &.{signature} });
        try git.writeRequest(name, commit, data);
        git.notice = try std.fmt.allocPrint(git.memory, "aprovado; ainda falta: {s}", .{try std.mem.join(git.memory, ", ", item.missing_with_me)});
        return .{};
    }

    /// "Pedir mudança" e "Recusar": a situação nova do pedido, com o comentário
    pub fn answerRequest(git: *GitProcess, name: []const u8, state: roles_mod.RequestState, comment: []const u8) Error!void {
        const item = try git.requestNamed(name);
        var data = item.data;
        data.estado = state;
        if (comment.len > 0) data.comentarios = try std.mem.concat(git.memory, roles_mod.Comment, &.{ data.comentarios, &.{.{ .quem = (try git.ownName()) orelse "", .texto = comment }} });
        try git.writeRequest(name, item.commit, data);
    }

    /// tira o pedido (juntou, ou quem pediu desistiu)
    pub fn dropRequest(git: *GitProcess, name: []const u8) Error!void {
        if (try git.hasRemote()) {
            _ = try git.run(&.{ "push", "-q", "origin", "--delete", try std.fmt.allocPrint(git.memory, "{s}{s}", .{ request_prefix, name }) });
        } else _ = try git.run(&.{ "update-ref", "-d", try std.fmt.allocPrint(git.memory, "refs/aircraftsim/{s}{s}", .{ request_prefix, name }) });
    }

    /// tira `paths` do git sem apagar do disco (`git rm --cached`): o arquivo continua no PC e sai do próximo commit
    pub fn untrack(git: *GitProcess, paths: []const []const u8) Error!void {
        var arguments: std.ArrayList([]const u8) = .empty;
        try arguments.appendSlice(git.memory, &.{ "rm", "-q", "--cached", "--ignore-unmatch", "--" });
        try arguments.appendSlice(git.memory, paths);
        _ = try git.run(arguments.items);
    }

    /// clona `url` em `folder` (sem submódulos, sem links) e confere a marca; sem marca: `error.NotProject` (a
    /// pasta fica, quem chamou apaga)
    pub fn clone(io: std.Io, memory: std.mem.Allocator, program: []const u8, url: []const u8, folder: []const u8) Error!void {
        return cloneWith(io, memory, program, url, folder, &.{});
    }

    /// o mesmo, com configurações a mais para a hora de baixar (`-c chave=valor`, como o "credential helper")
    pub fn cloneWith(io: std.Io, memory: std.mem.Allocator, program: []const u8, url: []const u8, folder: []const u8, settings: []const []const u8) Error!void {
        var git: GitProcess = .{ .io = io, .memory = memory, .root = ".", .program = program };
        var arguments: std.ArrayList([]const u8) = .empty;
        try arguments.appendSlice(memory, &.{ "-c", "protocol.file.allow=user", "-c", "core.symlinks=false" });
        for (settings) |setting| try arguments.appendSlice(memory, &.{ "-c", setting });
        try arguments.appendSlice(memory, &.{ "clone", "-q", "--no-recurse-submodules", "-c", "core.symlinks=false", "-c", "core.autocrlf=false", "-c", "submodule.recurse=false", url, folder });
        _ = try git.run(arguments.items);
        _ = project_folder.openMarker(memory, io, folder) catch return error.NotProject;
    }

    /// tira o servidor (`origin`): o projeto passa a viver só neste PC, com o histórico inteiro
    pub fn forgetRemote(git: *GitProcess) Error!void {
        if (try git.hasRemote()) _ = try git.run(&.{ "remote", "remove", "origin" });
    }

    /// grava uma configuração do repositório (`git config chave valor`)
    pub fn setConfig(git: *GitProcess, key: []const u8, value: []const u8) Error!void {
        if (value.len > 0 and std.mem.eql(u8, try git.getConfig(key), value)) return;
        _ = try git.run(&.{ "config", key, value });
    }

    /// uma configuração do repositório (vazia se não tem)
    pub fn getConfig(git: *GitProcess, key: []const u8) Error![]const u8 {
        if (git.remember) return git.listedConfig(&.{ "config", "--list", "-z" }, key);
        return std.mem.trim(u8, (try git.runAllowingFailure(&.{ "config", "--get", key })).output, " \r\n");
    }

    /// a configuração `key` na lista inteira (`git config --list -z`: "chave\nvalor", vale a última)
    fn listedConfig(git: *GitProcess, arguments: []const []const u8, key: []const u8) Error![]const u8 {
        var value: []const u8 = "";
        var entries = std.mem.splitScalar(u8, (try git.runAllowingFailure(arguments)).output, 0);
        while (entries.next()) |entry| {
            const cut = std.mem.indexOfScalar(u8, entry, '\n') orelse continue;
            if (std.ascii.eqlIgnoreCase(entry[0..cut], key)) value = entry[cut + 1 ..];
        }
        return std.mem.trim(u8, value, " \r\n");
    }

    /// assina as entregas com a chave do PC pelo programa `signer` (que responde como o `ssh-keygen -Y`) e confere
    /// pela lista de assinantes do projeto
    pub fn configureSigning(git: *GitProcess, signer: []const u8, public_key: []const u8) Error!void {
        try git.setConfig("gpg.format", "ssh");
        try git.setConfig("gpg.ssh.program", signer);
        try git.setConfig("user.signingkey", public_key);
        try git.setConfig("commit.gpgsign", "true");
        try git.setConfig("tag.gpgsign", "true");
        try git.setConfig("gpg.ssh.allowedSignersFile", project_folder.signers_path);
    }

    /// liga o filtro da cifra neste repositório: o git chama `program cifra limpa|abre|texto` (qualquer programa do
    /// AircraftSimulation responde) e falha em vez de guardar aberto se o filtro não roda
    pub fn configureCipher(git: *GitProcess, program: []const u8) Error!void {
        const path = git.memory.dupe(u8, program) catch return error.OutOfMemory;
        std.mem.replaceScalar(u8, path, '\\', '/');
        const command = std.fmt.allocPrint(git.memory, "\"{s}\" cifra", .{path}) catch return error.OutOfMemory;
        try git.setConfig("filter.aircraftsim.clean", std.fmt.allocPrint(git.memory, "{s} limpa %f", .{command}) catch return error.OutOfMemory);
        try git.setConfig("filter.aircraftsim.smudge", std.fmt.allocPrint(git.memory, "{s} abre", .{command}) catch return error.OutOfMemory);
        try git.setConfig("filter.aircraftsim.required", "true");
        try git.setConfig("diff.aircraftsim.textconv", std.fmt.allocPrint(git.memory, "{s} texto", .{command}) catch return error.OutOfMemory);
    }

    /// o projeto pede o filtro da cifra (as regras têm a linha dele)?
    pub fn cipherRequired(git: *GitProcess) bool {
        const path = std.fs.path.join(git.memory, &.{ git.root, ".gitattributes" }) catch return false;
        const text = std.Io.Dir.cwd().readFileAlloc(git.io, path, git.memory, .limited(1 << 16)) catch return false;
        return std.mem.indexOf(u8, text, team_crypto.attributes_mark) != null;
    }

    /// antes de entregar num projeto cifrado: sem o filtro ligado neste repositório (outro programa abriu o projeto
    /// primeiro), liga com este programa
    fn ensureCipher(git: *GitProcess) Error!void {
        if (!git.cipherRequired()) return;
        const current = try git.getConfig("filter.aircraftsim.clean");
        if (current.len > 0) {
            // o programa do filtro ainda existe? (uma versão nova fica em outra pasta)
            const quoted_end = std.mem.indexOfScalarPos(u8, current, 1, '"') orelse current.len;
            const program = if (current.len > 1 and current[0] == '"') current[1..quoted_end] else current;
            if (std.Io.Dir.cwd().access(git.io, program, .{})) |_| return else |_| {}
        }
        const own = std.process.executablePathAlloc(git.io, git.memory) catch return error.GitFailed;
        try git.configureCipher(own);
    }

    /// cifra o projeto inteiro daqui para a frente: grava as regras do filtro, passa tudo o que o git guarda pelo
    /// filtro (o filtro já tem que estar ligado, com a chave em `.git`) e faz o commit `message`. O histórico de
    /// antes continua aberto
    pub fn encryptProject(git: *GitProcess, message: []const u8) Error!void {
        project_folder.writeFiles(git.memory, git.io, git.root, &.{.{ .path = ".gitattributes", .data = team_crypto.attributes }}) catch return error.GitFailed;
        _ = try git.run(&.{ "add", "--", ".gitattributes" });
        _ = try git.run(&.{ "add", "--renormalize", "--", "." });
        try git.ensureProjectAuthor();
        _ = try git.run(&.{ "commit", "-q", "-m", message });
    }

    /// depois de trocar a chave da equipe (a nova já em `.git`): junta `paths` (as chaves lacradas, os assinantes),
    /// passa tudo de novo pelo filtro (sai cifrado com a chave nova) e faz o commit `message`
    pub fn reencrypt(git: *GitProcess, message: []const u8, paths: []const []const u8) Error!void {
        var arguments: std.ArrayList([]const u8) = .empty;
        try arguments.appendSlice(git.memory, &.{ "add", "-A", "--" });
        try arguments.appendSlice(git.memory, paths);
        _ = try git.run(arguments.items);
        if (git.cipherRequired()) {
            try git.ensureCipher();
            const renewing = try std.fs.path.join(git.memory, &.{ git.root, team_crypto.renew_path });
            std.Io.Dir.cwd().writeFile(git.io, .{ .sub_path = renewing, .data = "" }) catch return error.GitFailed;
            defer std.Io.Dir.cwd().deleteFile(git.io, renewing) catch {};
            _ = try git.run(&.{ "add", "--renormalize", "--", "." });
        }
        try git.ensureProjectAuthor();
        _ = try git.run(&.{ "commit", "-q", "-m", message });
    }

    /// abre na pasta os arquivos que chegaram cifrados (um projeto baixado antes deste PC ter a chave): o git, com o
    /// filtro, vê o aberto igual ao que guarda, e nada aparece como mudado
    pub fn revealWorkingTree(git: *GitProcess) Error!usize {
        const key = team_crypto.loadLocal(git.io, git.root) orelse return 0;
        var opened: std.ArrayList([]const u8) = .empty;
        var paths = std.mem.splitScalar(u8, try git.run(&.{ "ls-files", "-z" }), 0);
        while (paths.next()) |path| {
            if (path.len == 0 or std.mem.endsWith(u8, path, team_crypto.encrypted_suffix) or !project_folder.safePath(path)) continue;
            const full = std.fs.path.join(git.memory, &.{ git.root, path }) catch return error.OutOfMemory;
            const text = std.Io.Dir.cwd().readFileAlloc(git.io, full, git.memory, .limited(project_folder.max_file_size)) catch continue;
            if (!team_crypto.isEncrypted(text)) continue;
            const plain = team_crypto.decrypt(git.memory, key, text) catch continue;
            std.Io.Dir.cwd().writeFile(git.io, .{ .sub_path = full, .data = plain }) catch continue;
            try opened.append(git.memory, path);
        }
        // o git compara primeiro o tamanho: sem anotar o do arquivo aberto, ele o veria como mudado e recusaria trocar de
        // variante e atualizar. Aqui entram também os que uma versão anterior abriu sem anotar (iguais ao que ele guarda)
        const seen = try git.runAllowingFailure(&.{ "diff-files", "--name-only", "-z" });
        var changed: std.ArrayList([]const u8) = .empty;
        var listed = std.mem.tokenizeScalar(u8, if (seen.ok) seen.output else "", 0);
        while (listed.next()) |path| {
            const full = std.fs.path.join(git.memory, &.{ git.root, path }) catch return error.OutOfMemory;
            std.Io.Dir.cwd().access(git.io, full, .{}) catch continue; // apagado: o hash-object pararia nele
            try changed.append(git.memory, path);
        }
        // em grupos (a linha de comando do Windows tem limite), e não um processo do git por arquivo
        const group = 100;
        var from: usize = 0;
        while (from < changed.items.len) : (from += group) {
            const paths_now = changed.items[from..@min(from + group, changed.items.len)];
            const kept = try git.runAllowingFailure(try std.mem.concat(git.memory, []const u8, &.{ &.{ "ls-files", "-s", "-z", "--" }, paths_now }));
            const here = try git.runAllowingFailure(try std.mem.concat(git.memory, []const u8, &.{ &.{ "hash-object", "--" }, paths_now }));
            if (!kept.ok or !here.ok) continue;
            var hashes = std.mem.tokenizeAny(u8, here.output, "\r\n");
            for (paths_now) |path| {
                const hash = hashes.next() orelse break;
                var entries = std.mem.tokenizeScalar(u8, kept.output, 0);
                while (entries.next()) |entry| { // "modo hash estágio\tarquivo"
                    const tab = std.mem.indexOfScalar(u8, entry, '\t') orelse continue;
                    if (!std.mem.eql(u8, entry[tab + 1 ..], path)) continue;
                    if (std.mem.indexOf(u8, entry[0..tab], hash) != null) try opened.append(git.memory, path);
                    break;
                }
            }
        }
        from = 0;
        while (from < opened.items.len) : (from += group)
            _ = try git.run(try std.mem.concat(git.memory, []const u8, &.{ &.{ "add", "--" }, opened.items[from..@min(from + group, opened.items.len)] }));
        return opened.items.len;
    }

    /// o arquivo aberto de um conteúdo que veio do git (cifrado, com a chave deste PC)
    fn revealed(git: *GitProcess, bytes: []const u8) []const u8 {
        return team_crypto.revealWithHistory(git.memory, git.io, git.root, bytes);
    }

    /// a lista de assinantes vazia (o projeto foi criado sem a chave de ninguém): põe a chave `public_line` deste PC
    /// como a do dono `owner` e faz o commit. Devolve falso se a lista já tem alguém (aí nada muda)
    pub fn claimOwner(git: *GitProcess, owner_name: []const u8, public_line: []const u8) Error!bool {
        const path = std.fs.path.join(git.memory, &.{ git.root, project_folder.signers_path }) catch return error.OutOfMemory;
        const old = std.Io.Dir.cwd().readFileAlloc(git.io, path, git.memory, .limited(1 << 20)) catch "";
        var lines = std.mem.tokenizeAny(u8, old, "\r\n");
        while (lines.next()) |line| {
            const trimmed = std.mem.trim(u8, line, " \t");
            if (trimmed.len > 0 and trimmed[0] != '#') return false;
        }
        var words = std.mem.tokenizeAny(u8, public_line, " \t\r\n");
        const key_type = words.next() orelse return false;
        const body = words.next() orelse return false;
        const text = std.fmt.allocPrint(git.memory, "{s}{s} {s} {s}\n", .{ signers_header, owner_name, key_type, body }) catch return error.OutOfMemory;
        if (std.fs.path.dirname(path)) |parent| std.Io.Dir.cwd().createDirPath(git.io, parent) catch return error.GitFailed;
        std.Io.Dir.cwd().writeFile(git.io, .{ .sub_path = path, .data = text }) catch return error.GitFailed;
        _ = try git.run(&.{ "add", project_folder.signers_path });
        try git.ensureAuthor(owner_name);
        _ = try git.run(&.{ "commit", "-q", "-m", "Chave do dono" });
        return true;
    }

    /// o autor dos commits deste repositório: o nome do git deste PC (senão `fallback`, senão "aircraftsim") e sempre um
    /// e-mail que não é de ninguém (`<nome>@aircraftsim.local`), porque o e-mail de um commit fica aberto para quem lê
    /// o repositório
    pub fn ensureAuthor(git: *GitProcess, fallback: []const u8) Error!void {
        const named = try git.getConfig("user.name");
        // um nome que é um e-mail também não vai: fica só o que vem antes do @
        const author = if (named.len > 0) named[0 .. std.mem.indexOfScalar(u8, named, '@') orelse named.len] else if (fallback.len > 0) fallback else "aircraftsim";
        if (!std.mem.eql(u8, author, named)) try git.setConfig("user.name", author);
        const slug = roles_mod.slug(git.memory, author) catch return error.OutOfMemory;
        const email = try std.fmt.allocPrint(git.memory, "{s}" ++ commit_email_domain, .{if (slug.len > 0) slug else "membro"});
        const current = try git.listedConfig(&.{ "config", "--list", "--local", "-z" }, "user.email");
        if (!std.mem.eql(u8, current, email)) _ = try git.run(&.{ "config", "user.email", email });
    }

    /// `ensureAuthor` com o dono da marca do projeto
    pub fn ensureProjectAuthor(git: *GitProcess) Error!void {
        const marker = project_folder.openMarker(git.memory, git.io, git.root) catch return git.ensureAuthor("");
        return git.ensureAuthor(marker.dono);
    }

    /// põe o projeto no servidor `url` pela primeira vez (todas as variantes e marcos)
    pub fn publish(git: *GitProcess, url: []const u8) Error!void {
        if (try git.hasRemote()) {
            _ = try git.run(&.{ "remote", "set-url", "origin", url });
        } else {
            _ = try git.run(&.{ "remote", "add", "origin", url });
        }
        try git.hideEmails();
        _ = try git.run(&.{ "push", "-q", "-u", "origin", "--all" });
        _ = try git.run(&.{ "push", "-q", "origin", "--tags" });
    }

    /// o que chegou no servidor e ainda não está nesta cópia: quantos commits, de quem e o commit mais novo de lá
    pub const Incoming = struct {
        count: usize = 0,
        /// os autores, sem repetir, separados por vírgula
        authors: []const u8 = "",
        /// o commit mais novo do servidor (para avisar uma vez só por chegada)
        newest: []const u8 = "",
    };

    /// busca o servidor (`git fetch`, sem mexer nos arquivos) e conta o que chegou na variante aberta. Sem servidor,
    /// ou com a variante ainda não enviada, devolve zero
    pub fn incoming(git: *GitProcess) Error!Incoming {
        if (!try git.hasRemote()) return .{};
        _ = try git.run(&.{ "fetch", "-q", "--prune", "origin" });
        const upstream = try git.runAllowingFailure(&.{ "rev-parse", "@{u}" });
        if (!upstream.ok) return .{};
        const log = try git.run(&.{ "log", "--format=%an", "HEAD..@{u}" });
        var result: Incoming = .{ .newest = std.mem.trim(u8, upstream.output, " \r\n") };
        var authors: std.ArrayList(u8) = .empty;
        var lines = std.mem.tokenizeAny(u8, log, "\r\n");
        while (lines.next()) |author| {
            result.count += 1;
            var seen = std.mem.splitSequence(u8, authors.items, ", ");
            const known = while (seen.next()) |name| {
                if (std.mem.eql(u8, name, author)) break true;
            } else false;
            if (known) continue;
            if (authors.items.len > 0) try authors.appendSlice(git.memory, ", ");
            try authors.appendSlice(git.memory, author);
        }
        result.authors = authors.items;
        return result;
    }

    /// roda o git com `arguments` na pasta do projeto; devolve a saída
    fn run(git: *GitProcess, arguments: []const []const u8) Error![]const u8 {
        const result = try git.runAllowingFailure(arguments);
        if (!result.ok) return error.GitFailed;
        return result.output;
    }

    const Outcome = struct { ok: bool, output: []const u8 };

    /// comandos que só leem o que está guardado (nunca a pasta): a resposta vale até o próximo que muda alguma coisa
    fn onlyReads(arguments: []const []const u8) bool {
        const first = arguments[0];
        if (std.mem.eql(u8, first, "config")) return arguments.len > 1 and std.mem.startsWith(u8, arguments[1], "--");
        if (std.mem.eql(u8, first, "remote")) return arguments.len == 1;
        // entre dois commits ("a...b"), sem olhar a pasta
        if (std.mem.eql(u8, first, "diff")) return std.mem.indexOf(u8, arguments[arguments.len - 1], "...") != null;
        for ([_][]const u8{ "show", "cat-file", "merge-base", "ls-tree", "for-each-ref", "rev-list", "rev-parse", "log" }) |name| if (std.mem.eql(u8, first, name)) return true;
        return false;
    }

    /// comandos que leem a pasta ou o ramo aberto: não se guardam, mas também não apagam o que está guardado
    fn leavesHistory(arguments: []const []const u8) bool {
        for ([_][]const u8{ "status", "symbolic-ref", "diff", "diff-files", "ls-files", "hash-object" }) |name| if (std.mem.eql(u8, arguments[0], name)) return true;
        return false;
    }

    fn runAllowingFailure(git: *GitProcess, arguments: []const []const u8) Error!Outcome {
        if (!git.remember) return git.spawn(arguments);
        if (!onlyReads(arguments)) {
            if (!leavesHistory(arguments)) git.answers = .empty;
            return git.spawn(arguments);
        }
        const key = try std.mem.join(git.memory, "\x00", arguments);
        if (git.answers.get(key)) |known| return known;
        const outcome = try git.spawn(arguments);
        try git.answers.put(git.memory, key, outcome);
        return outcome;
    }

    fn spawn(git: *GitProcess, arguments: []const []const u8) Error!Outcome {
        // sem repositório na própria pasta (nenhum projeto aberto, ou o `.git` apagado), o git subiria e mexeria no
        // repositório de cima
        const creates = arguments.len > 0 and std.mem.eql(u8, arguments[0], "init");
        if (git.root.len == 0) return git.fail("nenhum projeto aberto");
        if (!creates) {
            const marker = try std.fs.path.join(git.memory, &.{ git.root, ".git" });
            std.Io.Dir.cwd().access(git.io, marker, .{}) catch return git.fail("a pasta do projeto não tem o histórico (.git)");
        }
        var argv: std.ArrayList([]const u8) = .empty;
        // os fins de linha ficam como o programa grava (o git do Windows os troca e vê arquivo igual como mudado), e uma
        // leitura não trava a pasta para quem está gravando
        try argv.appendSlice(git.memory, &.{ git.program, "--no-optional-locks", "-C", git.root, "-c", "core.quotepath=false", "-c", "core.autocrlf=input", "-c", "core.safecrlf=false", "-c", "core.longpaths=true" });
        try argv.appendSlice(git.memory, arguments);
        // outro git mexendo na mesma pasta (o aerosim aberto junto): espera a vez
        var attempt: usize = 0;
        while (true) : (attempt += 1) {
            const outcome = try git.execute(argv.items, arguments[0]);
            if (outcome.ok or attempt >= 10 or std.mem.indexOf(u8, git.failure, "index.lock") == null) return outcome;
            if (!try git.dropOldLock()) std.Io.sleep(git.io, .fromMilliseconds(300), .awake) catch {};
        }
    }

    /// apaga a trava que um git interrompido deixou em `.git/index.lock` (com ela, nada mais grava no projeto). Só a
    /// que é mais velha que qualquer comando daqui pode durar
    fn dropOldLock(git: *GitProcess) Error!bool {
        const path = try std.fs.path.join(git.memory, &.{ git.root, ".git", "index.lock" });
        const stat = std.Io.Dir.cwd().statFile(git.io, path, .{}) catch return false;
        const age = std.Io.Timestamp.now(git.io, .real).toSeconds() - stat.mtime.toSeconds();
        if (age < 5 * 60) return false;
        std.Io.Dir.cwd().deleteFile(git.io, path) catch return false;
        return true;
    }

    fn execute(git: *GitProcess, argv: []const []const u8, command: []const u8) Error!Outcome {
        const result = std.process.run(git.memory, git.io, .{
            .argv = argv,
            .stdout_limit = .limited(64 << 20),
            .stderr_limit = .limited(1 << 20),
            .timeout = .{ .duration = .{ .raw = .fromSeconds(git.timeout_seconds), .clock = .awake } },
        }) catch |err| return switch (err) {
            error.FileNotFound => error.NoGit,
            error.OutOfMemory => error.OutOfMemory,
            error.Timeout => git.fail("o git demorou demais e foi parado"),
            else => git.fail(@errorName(err)),
        };
        const ok = switch (result.term) {
            .exited => |code| code == 0,
            else => false,
        };
        if (!ok) {
            // alguns erros saem na saída comum ("nothing to commit"); sem texto nenhum, fica o comando
            const said = reasonOf(std.mem.trim(u8, result.stderr, " \r\n"));
            const other = std.mem.trim(u8, result.stdout, " \r\n");
            git.failure = if (said.len > 0) said else if (other.len > 0) other else try std.fmt.allocPrint(git.memory, "o git parou em {s}", .{command});
        }
        return .{ .ok = ok, .output = result.stdout };
    }

    /// a mensagem do git a partir do erro: os avisos ("warning: ...") que vêm antes não são o motivo
    fn reasonOf(said: []const u8) []const u8 {
        var at: usize = 0;
        while (at < said.len) {
            const end = std.mem.indexOfScalarPos(u8, said, at, '\n') orelse said.len;
            const line = said[at..end];
            if (!std.mem.startsWith(u8, line, "warning:") and !std.mem.startsWith(u8, line, "hint:")) return said[at..];
            at = end + 1;
        }
        return said;
    }

    fn self(context: *anyopaque) *GitProcess {
        return @ptrCast(@alignCast(context));
    }

    fn status(context: *anyopaque) Error!Status {
        const git = self(context);
        const output = try git.run(&.{ "status", "--porcelain=v2", "--branch", "-z" });
        var result: Status = .{};
        var changed: std.ArrayList([]const u8) = .empty;
        var entries = std.mem.splitScalar(u8, output, 0);
        while (entries.next()) |entry| {
            if (std.mem.startsWith(u8, entry, "# branch.head ")) {
                result.branch = entry["# branch.head ".len..];
            } else if (std.mem.startsWith(u8, entry, "# branch.upstream ")) {
                result.has_remote = true;
            } else if (std.mem.startsWith(u8, entry, "# branch.ab ")) {
                var numbers = std.mem.tokenizeScalar(u8, entry["# branch.ab ".len..], ' ');
                result.ahead = std.fmt.parseInt(usize, std.mem.trimStart(u8, numbers.next() orelse "+0", "+"), 10) catch 0;
                result.behind = std.fmt.parseInt(usize, std.mem.trimStart(u8, numbers.next() orelse "-0", "-"), 10) catch 0;
            } else if (entry.len > 2 and (entry[0] == '1' or entry[0] == 'u')) {
                // "1 XY sub mH mI mW hH hI caminho": o caminho é o último campo
                const last = std.mem.lastIndexOfScalar(u8, entry, ' ') orelse continue;
                try changed.append(git.memory, entry[last + 1 ..]);
            } else if (entry.len > 2 and entry[0] == '2') {
                const last = std.mem.lastIndexOfScalar(u8, entry, ' ') orelse continue;
                try changed.append(git.memory, entry[last + 1 ..]);
                _ = entries.next(); // o caminho de antes do renomear
            } else if (entry.len > 2 and entry[0] == '?') {
                try changed.append(git.memory, entry[2..]);
            }
        }
        result.changed = changed.items;
        if (!result.has_remote and try git.hasRemote()) { // a variante ainda não foi: conta o que nenhum ramo de lá tem
            result.has_remote = true;
            const count = (try git.runAllowingFailure(&.{ "rev-list", "--count", "HEAD", "--not", "--remotes" })).output;
            result.ahead = std.fmt.parseInt(usize, std.mem.trim(u8, count, " \r\n"), 10) catch 0;
        }
        return result;
    }

    fn deliver(context: *anyopaque, message: []const u8, paths: []const []const u8) Error!void {
        const git = self(context);
        var arguments: std.ArrayList([]const u8) = .empty;
        try arguments.appendSlice(git.memory, &.{ "add", "-A", "--" });
        if (paths.len == 0) try arguments.append(git.memory, ".") else try arguments.appendSlice(git.memory, paths);
        try git.ensureCipher();
        _ = try git.run(arguments.items);
        // o conteúdo já estava gravado (ex.: a tentativa anterior gravou e só o envio falhou): não há o que entregar
        try git.commitAdded(message);
    }

    fn variants(context: *anyopaque) Error![]const Variant {
        const git = self(context);
        const current = std.mem.trim(u8, (try git.runAllowingFailure(&.{ "symbolic-ref", "--short", "-q", "HEAD" })).output, " \r\n");
        const output = try git.run(&.{ "for-each-ref", "--format=%(refname:short)%09%(objectname)%09%(objectname:short)%09%(authorname)%09%(committerdate:iso-strict)%09%(contents:subject)", "refs/heads/", "refs/remotes/origin/" ++ variant_prefix });
        const signed = try git.signaturesOf(&.{ "--no-walk", "--branches", "--remotes=origin/" ++ variant_prefix ++ "*" });
        var list: std.ArrayList(Variant) = .empty;
        var lines = std.mem.tokenizeScalar(u8, output, '\n');
        while (lines.next()) |line| {
            var fields = std.mem.splitScalar(u8, line, '\t');
            const full_name = fields.next() orelse continue;
            // a variante de outra pessoa, que só está no servidor, entra com o mesmo nome (trocar para ela a traz)
            const name = if (std.mem.startsWith(u8, full_name, "origin/")) full_name["origin/".len..] else full_name;
            const known = for (list.items) |other| {
                if (std.mem.eql(u8, other.name, name)) break true;
            } else false;
            if (known) continue;
            const found = signed.get(fields.next() orelse "");
            const variant: Variant = .{
                .name = name,
                .commit = fields.next() orelse "",
                .author = fields.next() orelse "",
                .date = fields.next() orelse "",
                .subject = fields.rest(),
                .signature = if (found) |known_signature| known_signature.state else .unsigned,
                .current = std.mem.eql(u8, name, current),
                .archived = std.mem.startsWith(u8, name, archive_prefix),
            };
            if (std.mem.eql(u8, name, principal)) try list.insert(git.memory, 0, variant) else try list.append(git.memory, variant);
        }
        return list.items;
    }

    fn branchName(git: *GitProcess, name: []const u8) Error![]const u8 {
        if (std.mem.eql(u8, name, principal) or std.mem.startsWith(u8, name, variant_prefix) or std.mem.startsWith(u8, name, archive_prefix)) return name;
        return std.fmt.allocPrint(git.memory, "{s}{s}", .{ variant_prefix, name });
    }

    fn create(context: *anyopaque, name: []const u8) Error!void {
        const git = self(context);
        _ = try git.run(&.{ "switch", "-q", "-c", try git.branchName(name) });
    }

    fn switchTo(context: *anyopaque, name: []const u8) Error!void {
        const git = self(context);
        const branch = try git.branchName(name);
        if (std.mem.eql(u8, branch, try git.currentName())) return;
        try git.keepWork("Salvo antes de trocar de variante");
        try git.openKept(branch);
    }

    /// guarda na variante aberta, com o commit `message`, o que está na pasta e ainda não foi versionado: trocar de
    /// variante não perde nada, não leva o trabalho de uma para a outra e não para no meio. O manifesto que só trocou a
    /// data volta ao que era
    pub fn keepWork(git: *GitProcess, message: []const u8) Error!void {
        if ((try git.runAllowingFailure(&.{ "rev-parse", "-q", "--verify", "MERGE_HEAD" })).ok) return git.fail("termine a junção antes");
        // pelo `add`, e não pelo `status`, que esconde os arquivos regravados iguais com outro tamanho
        try git.ensureCipher();
        if (!(try git.runAllowingFailure(&.{ "add", "-A", "--", "." })).ok) try git.addWhatOpens();
        const changed = try git.linesOf(&.{ "diff", "--cached", "--name-only", "--no-renames", "-z" });
        if (changed.len == 0) return;
        for (changed) |path| {
            if (!std.mem.endsWith(u8, path, aero_manifest_suffix)) return git.commitAdded(message);
        }
        var manifests: std.ArrayList([]const u8) = .empty;
        try manifests.appendSlice(git.memory, &.{ "checkout", "-q", "HEAD", "--" });
        try manifests.appendSlice(git.memory, changed);
        // o manifesto que a variante ainda não tinha não volta ao que era: entra no commit
        if (!(try git.runAllowingFailure(manifests.items)).ok) {
            _ = try git.run(&.{ "add", "--", "." });
            try git.commitAdded(message);
        }
    }

    /// um arquivo novo que não abre (outro programa ainda grava nele) não segura a troca: fica na pasta, e o resto
    /// entra. Um que o projeto já guarda e não abre é erro
    fn addWhatOpens(git: *GitProcess) Error!void {
        _ = try git.run(&.{ "add", "-u", "--", "." });
        for (try git.linesOf(&.{ "ls-files", "--others", "--exclude-standard", "-z" })) |path| _ = try git.runAllowingFailure(&.{ "add", "--", path });
    }

    fn commitAdded(git: *GitProcess, message: []const u8) Error!void {
        try git.ensureProjectAuthor();
        if ((try git.runAllowingFailure(&.{ "diff", "--cached", "--quiet" })).ok) return;
        try git.leavePrincipal();
        _ = try git.run(&.{ "commit", "-q", "-m", message });
    }

    /// depois do `keepWork`: abre `branch` mesmo com arquivos que o git ainda vê como mudados (já estão guardados). Um
    /// arquivo que ficou de fora e existe do outro lado não é apagado
    fn openKept(git: *GitProcess, branch: []const u8) Error!void {
        for (try git.linesOf(&.{ "ls-files", "--others", "--exclude-standard", "-z" })) |path| {
            const there = try git.runAllowingFailure(&.{ "cat-file", "-e", try std.fmt.allocPrint(git.memory, "{s}:{s}", .{ try git.resolve(branch), path }) });
            if (there.ok) return git.fail(try std.fmt.allocPrint(git.memory, "{s} está aberto em outro programa: feche e tente de novo", .{path}));
        }
        _ = try git.run(&.{ "switch", "-q", "--discard-changes", branch });
    }

    /// abre `branch` levando junto o que ainda não foi versionado (quem chama volta logo depois); se o que mudou for dos
    /// mesmos arquivos, guarda antes na variante aberta
    fn openBranch(git: *GitProcess, branch: []const u8) Error!void {
        if ((try git.runAllowingFailure(&.{ "switch", "-q", branch })).ok) return;
        try git.keepWork("Salvo antes de trocar de variante");
        try git.openKept(branch);
    }

    fn conflicts(git: *GitProcess) Error![]const []const u8 {
        // "modo hash lado<tab>caminho", uma linha por lado do conflito
        const output = try git.run(&.{ "ls-files", "-u", "-z" });
        var list: std.ArrayList([]const u8) = .empty;
        var entries = std.mem.tokenizeScalar(u8, output, 0);
        while (entries.next()) |entry| {
            const name = entry[(std.mem.indexOfScalar(u8, entry, '\t') orelse continue) + 1 ..];
            if (list.items.len == 0 or !std.mem.eql(u8, list.getLast(), name)) try list.append(git.memory, name);
        }
        return list.items;
    }

    fn update(context: *anyopaque) Error!MergeResult {
        const git = self(context);
        const remote = std.mem.trim(u8, (try git.runAllowingFailure(&.{ "remote" })).output, " \r\n");
        if (remote.len == 0) return error.NoRemote;
        _ = try git.run(&.{ "fetch", "-q", "--prune", "origin" });
        try git.ensureProjectAuthor();
        const valid = try git.checkPrincipal();
        const on_principal = std.mem.eql(u8, try git.currentName(), principal);
        if (!on_principal) try git.forwardPrincipal(valid);
        const upstream = try git.runAllowingFailure(&.{ "rev-parse", "--abbrev-ref", "@{u}" });
        if (!upstream.ok) return .{}; // a variante ainda não foi enviada: nada para juntar
        const target = if (on_principal and valid.len > 0) valid else "@{u}";
        const result = try git.joined(try git.runAllowingFailure(&.{ "merge", "--no-edit", "-q", target }));
        if (result.conflicts.len == 0) try git.flipUpdate();
        return result;
    }

    fn send(context: *anyopaque) Error!void {
        const git = self(context);
        const remote = std.mem.trim(u8, (try git.runAllowingFailure(&.{ "remote" })).output, " \r\n");
        if (remote.len == 0) return error.NoRemote;
        try git.hideEmails();
        if (std.mem.eql(u8, try git.currentName(), principal)) try git.checkOwnSteps();
        _ = try git.run(&.{ "push", "-q", "-u", "origin", "HEAD" });
    }

    fn merge(context: *anyopaque, from: []const u8) Error!MergeResult {
        const git = self(context);
        const branch = try git.branchName(from);
        try git.ensureProjectAuthor();
        return git.joined(try git.runAllowingFailure(&.{ "merge", "--no-ff", "--no-edit", "-q", "-m", try std.fmt.allocPrint(git.memory, "Juntar {s}", .{branch}), try git.resolve(branch) }));
    }

    const Signed = struct { state: Signature = .unsigned, name: []const u8 = "" };

    /// a assinatura de cada commit que `git rev-list` acha com `revisions`, conferida aqui mesmo pela lista de
    /// assinantes da pasta (pelo `%G?` o git abriria o programa que confere duas vezes por commit)
    fn signaturesOf(git: *GitProcess, revisions: []const []const u8) Error!std.StringHashMapUnmanaged(Signed) {
        var out: std.StringHashMapUnmanaged(Signed) = .empty;
        const signers_path = try std.fs.path.join(git.memory, &.{ git.root, project_folder.signers_path });
        const signers = std.Io.Dir.cwd().readFileAlloc(git.io, signers_path, git.memory, .limited(1 << 20)) catch "";
        const listed = try git.runAllowingFailure(try std.mem.concat(git.memory, []const u8, &.{ &.{ "rev-list", "--header" }, revisions }));
        var records = std.mem.tokenizeScalar(u8, listed.output, 0);
        while (records.next()) |record| {
            const hash_end = std.mem.indexOfScalar(u8, record, '\n') orelse continue;
            const hash = record[0..hash_end];
            const head_end = std.mem.indexOfPos(u8, record, hash_end, "\n\n") orelse continue;
            // a mensagem vem com quatro espaços na frente de cada linha
            var raw: std.ArrayList(u8) = .empty;
            try raw.appendSlice(git.memory, record[hash_end + 1 .. head_end + 2]);
            var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, record[head_end + 2 ..], "\n"), '\n');
            while (lines.next()) |line| try raw.print(git.memory, "{s}\n", .{if (std.mem.startsWith(u8, line, "    ")) line[4..] else line});
            var found = try git.checked(signers, raw.items);
            // o rev-list apara os espaços do fim das linhas: antes de dizer que não confere, lê o commit como ele é
            if (found.state == .bad) found = try git.checked(signers, (try git.runAllowingFailure(&.{ "cat-file", "commit", hash })).output);
            try out.put(git.memory, hash, found);
        }
        return out;
    }

    fn checked(git: *GitProcess, signers: []const u8, raw: []const u8) Error!Signed {
        const commit = roles_mod.parseObject(git.memory, raw) catch return .{};
        if (commit.signature.len == 0) return .{};
        const parsed = ssh_signature.parse(git.memory, commit.signature) catch return .{ .state = .unknown_key };
        ssh_signature.verify(git.memory, parsed, "git", commit.payload) catch return .{ .state = .bad };
        const names = ssh_signature.principalsOf(git.memory, signers, parsed.public_blob, "git") catch return .{ .state = .unknown_key };
        return if (names.len > 0) .{ .state = .member, .name = names[0] } else .{ .state = .unknown_key };
    }

    fn history(context: *anyopaque, count: usize) Error![]const Commit {
        const git = self(context);
        const limit = try std.fmt.allocPrint(git.memory, "-n{d}", .{count});
        const output = try git.run(&.{ "log", "--branches", "--tags", "--remotes=origin/" ++ variant_prefix ++ "*", "--date-order", limit, "--format=%H%x1f%P%x1f%an%x1f%cI%x1f%D%x1f%s%x1e" });
        const signed = try git.signaturesOf(&.{ "--branches", "--tags", "--remotes=origin/" ++ variant_prefix ++ "*", "--date-order", limit });
        var list: std.ArrayList(Commit) = .empty;
        var records = std.mem.splitScalar(u8, output, 0x1e);
        while (records.next()) |raw| {
            const record = std.mem.trim(u8, raw, "\r\n");
            if (record.len == 0) continue;
            var fields = std.mem.splitScalar(u8, record, 0x1f);
            const hash = fields.next() orelse continue;
            var parents: std.ArrayList([]const u8) = .empty;
            var parent_words = std.mem.tokenizeScalar(u8, fields.next() orelse "", ' ');
            while (parent_words.next()) |parent| try parents.append(git.memory, parent);
            const author = fields.next() orelse "";
            const date = fields.next() orelse "";
            const signature: Signed = signed.get(hash) orelse .{};
            var refs: std.ArrayList([]const u8) = .empty;
            var ref_words = std.mem.tokenizeSequence(u8, fields.next() orelse "", ", ");
            while (ref_words.next()) |ref| {
                const clean = if (std.mem.startsWith(u8, ref, "HEAD -> ")) ref["HEAD -> ".len..] else ref;
                if (!std.mem.eql(u8, clean, "HEAD")) try refs.append(git.memory, clean);
            }
            try list.append(git.memory, .{
                .hash = hash,
                .parents = parents.items,
                .author = author,
                .date = date,
                .signer = signature.name,
                .signature = signature.state,
                .refs = refs.items,
                .subject = fields.rest(),
            });
        }
        return list.items;
    }

    /// quem está neste PC manda no projeto: é capitão (com as regras) ou, sem elas, o dono da marca
    fn isOwner(git: *GitProcess) Error!bool {
        const own = (try git.ownName()) orelse return false;
        if (try git.rolesAt(principal)) |rules| return roles_mod.isCaptain(rules, own);
        const marker = project_folder.openMarker(git.memory, git.io, git.root) catch return error.NotProject;
        return std.ascii.eqlIgnoreCase(own, marker.dono);
    }

    fn requireOwner(git: *GitProcess) Error!void {
        if (!try git.isOwner()) return error.OwnerOnly;
    }

    fn hasRemote(git: *GitProcess) Error!bool {
        return std.mem.trim(u8, (try git.runAllowingFailure(&.{"remote"})).output, " \r\n").len > 0;
    }

    /// a principal ganha um passo assinado com o conteúdo da variante (a de antes continua no histórico e fica também
    /// em `variante/principal-<data>`)
    fn makePrincipal(context: *anyopaque, name: []const u8) Error!void {
        const git = self(context);
        try git.requireOwner();
        const branch = try git.branchName(name);
        if (std.mem.eql(u8, branch, principal)) return;
        const with_server = try git.hasRemote();
        const before = try git.currentName();
        try git.syncPrincipal(); // termina na principal
        const date = std.mem.trim(u8, try git.run(&.{ "log", "-1", "--format=%cd", "--date=format:%Y-%m-%d-%H%M", principal }), " \r\n");
        const old = try std.fmt.allocPrint(git.memory, "{s}principal-{s}", .{ variant_prefix, date });
        _ = try git.run(&.{ "branch", "-f", old, principal });
        const commit = try git.resolve(branch);
        const step = try git.commitTree(commit, &.{ principal, commit }, try std.fmt.allocPrint(git.memory, "Tornar principal: {s}", .{branch}));
        _ = try git.run(&.{ "reset", "--keep", "-q", step });
        if (with_server) {
            try git.hideEmails();
            _ = try git.run(&.{ "push", "-q", "origin", principal, old });
        }
        if (before.len > 0 and !std.mem.eql(u8, before, principal)) _ = try git.runAllowingFailure(&.{ "switch", "-q", before });
    }

    fn remove(context: *anyopaque, name: []const u8) Error!void {
        const git = self(context);
        try git.requireOwner();
        const branch = try git.branchName(name);
        if (std.mem.eql(u8, branch, principal)) return error.GitFailed;
        const with_server = try git.hasRemote();
        const deleted = try git.runAllowingFailure(&.{ "branch", "-q", "-D", branch });
        if (!deleted.ok and !with_server) return error.GitFailed;
        if (with_server) _ = try git.runAllowingFailure(&.{ "push", "-q", "origin", "--delete", branch });
    }

    fn archive(context: *anyopaque, name: []const u8) Error!void {
        const git = self(context);
        const branch = try git.branchName(name);
        if (std.mem.eql(u8, branch, principal)) return error.GitFailed;
        const short = if (std.mem.startsWith(u8, branch, variant_prefix)) branch[variant_prefix.len..] else branch;
        const target = try std.fmt.allocPrint(git.memory, "{s}{s}", .{ archive_prefix, short });
        _ = try git.run(&.{ "branch", "-q", "-m", branch, target });
        if (try git.hasRemote()) {
            _ = try git.run(&.{ "push", "-q", "origin", target });
            _ = try git.runAllowingFailure(&.{ "push", "-q", "origin", "--delete", branch });
        }
    }

    fn resolveConflicts(context: *anyopaque) Error![]const FileMerge {
        const git = self(context);
        var list: std.ArrayList(FileMerge) = .empty;
        for (try git.conflicts()) |path| {
            if (!std.mem.endsWith(u8, path, ".zon")) {
                if (try git.takeOnlyChange(path, try git.stage(1, path), try git.stage(2, path), try git.stage(3, path))) continue;
                try list.append(git.memory, .{ .path = path, .fields = null });
                continue;
            }
            const base = try git.stage(1, path);
            const ours = try git.stage(2, path);
            const theirs = try git.stage(3, path);
            if (try git.takeOnlyChange(path, base, ours, theirs)) continue;
            const result = field_merge.mergeText(git.memory, base orelse ".{}", ours orelse ".{}", theirs orelse ".{}") catch {
                try list.append(git.memory, .{ .path = path, .fields = null }); // ZON quebrado: escolhe o arquivo inteiro
                continue;
            };
            if (result.conflicts.len == 0) {
                try writeResolved(context, path, result.merged);
                continue;
            }
            try list.append(git.memory, .{ .path = path, .fields = result });
        }
        return list.items;
    }

    /// cifrado, o git vê conflito onde só um lado mudou (a chave da equipe trocou): aberto, fica o lado que mudou
    fn takeOnlyChange(git: *GitProcess, path: []const u8, base: ?[]const u8, ours: ?[]const u8, theirs: ?[]const u8) Error!bool {
        const old = base orelse "";
        const left = ours orelse return false;
        const right = theirs orelse return false;
        if (!std.mem.eql(u8, left, right) and !std.mem.eql(u8, old, right) and !std.mem.eql(u8, old, left)) return false;
        const text = if (std.mem.eql(u8, old, left)) right else left;
        if (!project_folder.safePath(path)) return error.GitFailed;
        const full = try std.fs.path.join(git.memory, &.{ git.root, path });
        std.Io.Dir.cwd().writeFile(git.io, .{ .sub_path = full, .data = text }) catch return error.GitFailed;
        try git.ensureCipher();
        _ = try git.run(&.{ "add", "--", path });
        return true;
    }

    /// uma versão do arquivo durante o conflito (1 base, 2 nossa, 3 deles); nula se não existe daquele lado
    fn stage(git: *GitProcess, number: u8, path: []const u8) Error!?[]const u8 {
        const spec = try std.fmt.allocPrint(git.memory, ":{d}:{s}", .{ number, path });
        const result = try git.runAllowingFailure(&.{ "show", spec });
        return if (result.ok) git.revealed(result.output) else null;
    }

    fn writeResolved(context: *anyopaque, path: []const u8, merged: std.json.Value) Error!void {
        const git = self(context);
        if (!project_folder.safePath(path)) return error.GitFailed;
        const text = field_merge.toZon(git.memory, merged) catch return error.OutOfMemory;
        const full = try std.fs.path.join(git.memory, &.{ git.root, path });
        std.Io.Dir.cwd().writeFile(git.io, .{ .sub_path = full, .data = try std.mem.concat(git.memory, u8, &.{ text, "\n" }) }) catch return error.GitFailed;
        try git.ensureCipher();
        _ = try git.run(&.{ "add", "--", path });
    }

    fn takeSide(context: *anyopaque, path: []const u8, side: Side) Error!void {
        const git = self(context);
        _ = try git.run(&.{ "checkout", if (side == .ours) "--ours" else "--theirs", "--", path });
        try git.ensureCipher();
        _ = try git.run(&.{ "add", "--", path });
    }

    fn finishMerge(context: *anyopaque, message: []const u8) Error!void {
        const git = self(context);
        if ((try git.conflicts()).len > 0) return error.Conflict;
        try git.ensureProjectAuthor();
        _ = try git.run(&.{ "commit", "-q", "-m", message });
        try git.flipUpdate();
    }

    fn override(context: *anyopaque, side: Side) Error!void {
        const git = self(context);
        try git.requireOwner();
        for (try git.conflicts()) |path| try takeSide(context, path, side);
        try git.ensureProjectAuthor();
        _ = try git.run(&.{ "commit", "-q", "--no-edit" });
        try git.flipUpdate();
    }

    fn abortMerge(context: *anyopaque) Error!void {
        const git = self(context);
        _ = try git.run(&.{ "merge", "--abort" });
    }

    fn requestApproval(context: *anyopaque) Error![]const u8 {
        const git = self(context);
        _ = git.runAllowingFailure(&.{ "merge", "--abort" }) catch {};
        if (!try git.hasRemote()) return error.NoRemote;
        const branch = std.mem.trim(u8, try git.run(&.{ "symbolic-ref", "--short", "HEAD" }), " \r\n");
        const short = if (std.mem.startsWith(u8, branch, variant_prefix)) branch[variant_prefix.len..] else branch;
        const target = try std.fmt.allocPrint(git.memory, "pedido/{s}", .{short});
        _ = try git.run(&.{ "push", "-q", "origin", try std.fmt.allocPrint(git.memory, "HEAD:refs/heads/{s}", .{target}) });
        return target;
    }

    fn rename(context: *anyopaque, name: []const u8, new_name: []const u8) Error!void {
        const git = self(context);
        const branch = try git.branchName(name);
        if (std.mem.eql(u8, branch, principal)) return error.GitFailed;
        const target = try git.branchName(new_name);
        _ = try git.run(&.{ "branch", "-q", "-m", branch, target });
        if (try git.hasRemote()) {
            _ = try git.runAllowingFailure(&.{ "push", "-q", "origin", target });
            _ = try git.runAllowingFailure(&.{ "push", "-q", "origin", "--delete", branch });
        }
    }

    fn fileAt(context: *anyopaque, revision: []const u8, path: []const u8) Error!?[]const u8 {
        const git = self(context);
        if (!project_folder.safePath(path)) return null;
        if (git.remember) return git.storedFile(revision, path);
        const spec = try std.fmt.allocPrint(git.memory, "{s}:{s}", .{ try git.resolve(revision), path });
        const result = try git.runAllowingFailure(&.{ "show", spec });
        return if (result.ok) git.revealed(result.output) else null;
    }

    /// o arquivo `path` de `revision` pelo nome do conteúdo: quando ele não muda de um commit para o outro (quase
    /// sempre), é lido uma vez só
    fn storedFile(git: *GitProcess, revision: []const u8, path: []const u8) Error!?[]const u8 {
        const folder = if (std.mem.indexOfScalar(u8, path, '/')) |cut| path[0 .. cut + 1] else path;
        const commit = if (revision.len == 40) revision else try git.resolve(revision);
        const listed = try git.runAllowingFailure(&.{ "ls-tree", "-r", "-z", commit, "--", folder });
        if (!listed.ok) return null;
        var entries = std.mem.tokenizeScalar(u8, listed.output, 0);
        while (entries.next()) |entry| { // "modo blob hash<tab>caminho"
            const cut = std.mem.indexOfScalar(u8, entry, '\t') orelse continue;
            if (!std.mem.eql(u8, entry[cut + 1 ..], path)) continue;
            const hash = entry[(std.mem.lastIndexOfScalar(u8, entry[0..cut], ' ') orelse continue) + 1 .. cut];
            const content = try git.runAllowingFailure(&.{ "cat-file", "blob", hash });
            return if (content.ok) git.revealed(content.output) else null;
        }
        return null;
    }

    fn owner(context: *anyopaque) Error!bool {
        return self(context).isOwner();
    }
};


/// "virar projeto da equipe": cria `<base>/<nome do .aero>` com o `.aero` em `aero_path` dentro, a marca (dono
/// `owner_name`) e o primeiro commit; devolve a pasta. `error.PathAlreadyExists` se já há um projeto com esse nome
pub fn importAero(memory: std.mem.Allocator, io: std.Io, program: []const u8, base: []const u8, aero_path: []const u8, owner_name: []const u8) ![]const u8 {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, aero_path, memory, .limited(project_folder.max_file_size));
    const stem = std.fs.path.stem(aero_path);
    const root = try std.fs.path.join(memory, &.{ base, stem });
    if (std.Io.Dir.cwd().access(io, root, .{})) |_| return error.PathAlreadyExists else |_| {}
    try std.Io.Dir.cwd().createDirPath(io, root);
    errdefer std.Io.Dir.cwd().deleteTree(io, root) catch {}; // sem o repositório, a pasta pela metade não fica
    const marker: project_folder.Marker = .{ .id = try project_folder.newId(memory, io), .nome = stem, .dono = owner_name, .programas = &.{"aerosim"} };
    _ = try project_folder.fromAero(memory, io, bytes, root, marker);
    try GitProcess.initialize(io, memory, program, root, "Projeto criado do .aero");
    return root;
}

/// o nome da pasta de um projeto a partir do nome dele: minúsculas, letras e números, o resto vira `-`
pub fn slugOf(buffer: []u8, name: []const u8) []const u8 {
    var length: usize = 0;
    for (name) |char| {
        if (length >= buffer.len) break;
        const lower = std.ascii.toLower(char);
        if (std.ascii.isAlphanumeric(lower)) {
            buffer[length] = lower;
            length += 1;
        } else if (length > 0 and buffer[length - 1] != '-') {
            buffer[length] = '-';
            length += 1;
        }
    }
    while (length > 0 and buffer[length - 1] == '-') length -= 1;
    return buffer[0..length];
}

/// "Novo projeto" dos programas: cria `<base>/<nome>` com a marca (dono `owner_name`), a lista de assinantes vazia,
/// o avião do `.aero` em `aero_bytes` e o primeiro commit; devolve a pasta. `error.PathAlreadyExists` se já existe
pub fn createProject(memory: std.mem.Allocator, io: std.Io, program: []const u8, base: []const u8, name: []const u8, owner_name: []const u8, aero_bytes: []const u8) ![]const u8 {
    var slug_buffer: [100]u8 = undefined;
    const slug = slugOf(&slug_buffer, name);
    if (slug.len == 0) return error.EmptyName;
    const root = try std.fs.path.join(memory, &.{ base, slug });
    if (std.Io.Dir.cwd().access(io, root, .{})) |_| return error.PathAlreadyExists else |_| {}
    try std.Io.Dir.cwd().createDirPath(io, root);
    errdefer std.Io.Dir.cwd().deleteTree(io, root) catch {}; // sem o repositório, a pasta pela metade não fica
    const marker: project_folder.Marker = .{ .id = try project_folder.newId(memory, io), .nome = name, .dono = owner_name };
    _ = try project_folder.fromAero(memory, io, aero_bytes, root, marker);
    try project_folder.writeFiles(memory, io, root, &.{.{ .path = project_folder.signers_path, .data = "" }});
    try GitProcess.initialize(io, memory, program, root, "Projeto criado");
    return root;
}

const aero_manifest_suffix = "/manifesto.zon";

/// faz o commit de tudo o que mudou em `paths` da pasta `root` (vazio: a pasta inteira) com a mensagem `message`;
/// falso se nada mudou (o commit não sai)
pub fn commitChanges(memory: std.mem.Allocator, io: std.Io, program: []const u8, root: []const u8, message: []const u8, paths: []const []const u8) Error!bool {
    var git: GitProcess = .{ .io = io, .memory = memory, .root = root, .program = program };
    var arguments: std.ArrayList([]const u8) = .empty;
    try arguments.appendSlice(memory, &.{ "status", "--porcelain", "--" });
    if (paths.len == 0) try arguments.append(memory, ".") else try arguments.appendSlice(memory, paths);
    // só a data do manifesto (que todo "Salvar" refaz) não é mudança
    var real_change = false;
    var lines = std.mem.tokenizeAny(u8, try git.run(arguments.items), "\r\n");
    while (lines.next()) |line| real_change = real_change or !std.mem.endsWith(u8, line, aero_manifest_suffix);
    if (!real_change) return false;
    try git.versioning().deliver(message, paths);
    return true;
}

/// "Importar .aero" num projeto aberto: guarda o que estava por gravar na variante aberta, cria a variante
/// `variante/<nome do arquivo>` (com número se o nome já existe), troca o avião dela pelo do `.aero` e faz o commit;
/// devolve o nome da variante
pub fn importAsVariant(memory: std.mem.Allocator, io: std.Io, program: []const u8, root: []const u8, aero_path: []const u8) ![]const u8 {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, aero_path, memory, .limited(project_folder.max_file_size));
    var git: GitProcess = .{ .io = io, .memory = memory, .root = root, .program = program };
    const repo = git.versioning();
    _ = try commitChanges(memory, io, program, root, "Salvo antes de importar um .aero", &.{project_folder.aerosim_folder});
    var slug_buffer: [100]u8 = undefined;
    const stem = slugOf(&slug_buffer, std.fs.path.stem(aero_path));
    const name = try freeName(memory, repo, if (stem.len > 0) stem else "importado");
    try repo.create(name);
    try project_folder.replaceAircraft(memory, io, root, bytes);
    const message = try std.fmt.allocPrint(memory, "Importado {s}", .{std.fs.path.basename(aero_path)});
    _ = try commitChanges(memory, io, program, root, message, &.{project_folder.aerosim_folder});
    return name;
}

/// "+ Variante" de um projeto aberto: guarda na variante aberta o que estava por gravar e cria `variante/<nome>` a
/// partir dela (com número se o nome já existe), que fica aberta; devolve o nome
pub fn branchFromHere(memory: std.mem.Allocator, io: std.Io, program: []const u8, root: []const u8, wanted: []const u8) ![]const u8 {
    var git: GitProcess = .{ .io = io, .memory = memory, .root = root, .program = program };
    _ = try commitChanges(memory, io, program, root, "Salvo antes da variante nova", &.{project_folder.aerosim_folder});
    var slug_buffer: [100]u8 = undefined;
    const stem = slugOf(&slug_buffer, wanted);
    const name = try freeName(memory, git.versioning(), if (stem.len > 0) stem else "variante");
    try git.versioning().create(name);
    return name;
}

/// `wanted`, ou `wanted-2`, `wanted-3`..., o primeiro que nenhuma variante usa
fn freeName(memory: std.mem.Allocator, repo: Versioning, wanted: []const u8) ![]const u8 {
    const taken = try repo.variants();
    var name: []const u8 = try memory.dupe(u8, wanted);
    var number: usize = 2;
    while (true) : (number += 1) {
        const used = for (taken) |variant| {
            if (std.mem.eql(u8, variant.shortName(), name)) break true;
        } else false;
        if (!used) return name;
        name = try std.fmt.allocPrint(memory, "{s}-{d}", .{ wanted, number });
    }
}

/// o git a usar: o portátil que vai no instalador do Windows (`<pasta do programa>/app/git/cmd/git.exe`), se tem;
/// senão o do sistema (`git`, no PATH)
pub fn findGit(memory: std.mem.Allocator, io: std.Io, program_folder: []const u8) ![]const u8 {
    const portable = try std.fs.path.join(memory, &.{ program_folder, "app", "git", "cmd", "git.exe" });
    std.Io.Dir.cwd().access(io, portable, .{}) catch return "git";
    return portable;
}

/// a chave (`tipo base64`) de uma linha de chave pública ssh
pub fn keyOf(line: []const u8) ?[]const u8 {
    var words = std.mem.tokenizeAny(u8, line, " \t\r\n");
    const kind = words.next() orelse return null;
    const body = words.next() orelse return null;
    if (!std.mem.startsWith(u8, kind, "ssh-")) return null;
    return line[@intFromPtr(kind.ptr) - @intFromPtr(line.ptr) .. @intFromPtr(body.ptr) - @intFromPtr(line.ptr) + body.len];
}

/// o começo da lista de assinantes (o mesmo do `aircraftsim-repo`)
pub const signers_header = "# quem pode assinar entregas neste projeto (formato allowed_signers do git); só o dono muda\n";

/// a lista de assinantes (`allowed_signers`) dá a `key` o nome `owner`?
pub fn ownerKeyMatches(signers: []const u8, owner: []const u8, key: []const u8) bool {
    var lines = std.mem.tokenizeAny(u8, signers, "\r\n");
    while (lines.next()) |line| {
        if (line.len == 0 or line[0] == '#') continue;
        var words = std.mem.tokenizeAny(u8, line, " \t");
        const name = words.next() orelse continue;
        if (!std.mem.eql(u8, name, owner)) continue;
        while (words.next()) |word| {
            if (!std.mem.startsWith(u8, word, "ssh-")) continue;
            const body = words.next() orelse break;
            if (std.mem.startsWith(u8, key, word) and std.mem.endsWith(u8, key, body) and key.len == word.len + 1 + body.len) return true;
        }
    }
    return false;
}

test "a chave do dono na lista de assinantes" {
    const signers = "# membros\nvitor namespaces=\"git\" ssh-ed25519 AAAAdono\nana namespaces=\"git\" ssh-ed25519 AAAAana\n";
    try std.testing.expect(ownerKeyMatches(signers, "vitor", "ssh-ed25519 AAAAdono"));
    try std.testing.expect(!ownerKeyMatches(signers, "vitor", "ssh-ed25519 AAAAana"));
    try std.testing.expect(!ownerKeyMatches(signers, "ana", "ssh-ed25519 AAAAdono"));
    try std.testing.expectEqualStrings("ssh-ed25519 AAAAx", keyOf("ssh-ed25519 AAAAx comentario\n").?);
    try std.testing.expect(keyOf("lixo") == null);
}

test "as letras de assinatura do git" {
    try std.testing.expectEqual(Signature.member, Signature.fromGit('G'));
    try std.testing.expectEqual(Signature.unsigned, Signature.fromGit('N'));
    try std.testing.expectEqual(Signature.unknown_key, Signature.fromGit('E'));
    try std.testing.expectEqual(Signature.bad, Signature.fromGit('B'));
}

test "entregar, criar variante, juntar e o histórico pelo git (pula sem git)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const root = try std.fmt.allocPrint(memory, ".zig-cache/tmp/{s}", .{temporary.sub_path});
    var git: GitProcess = .{ .io = io, .memory = memory, .root = root };
    _ = git.run(&.{ "init", "-q", "-b", "main" }) catch |err| switch (err) {
        error.NoGit => return error.SkipZigTest,
        else => return err,
    };
    for ([_][]const u8{ "user.name=teste", "user.email=teste@aircraftsim.local", "commit.gpgsign=false" }) |setting| {
        const equals = std.mem.indexOfScalar(u8, setting, '=').?;
        _ = try git.run(&.{ "config", setting[0..equals], setting[equals + 1 ..] });
    }
    try temporary.dir.writeFile(io, .{ .sub_path = project_folder.marker_name, .data = try project_folder.markerText(memory, .{ .id = "x", .nome = "Teste", .dono = "vitor" }) });
    const repo = git.versioning();
    try repo.deliver("primeira", &.{});
    try repo.create("leve");
    try temporary.dir.writeFile(io, .{ .sub_path = "nota.txt", .data = "leve\n" });
    try std.testing.expectEqual(@as(usize, 1), (try repo.status()).changed.len);
    try repo.deliver("asa menor", &.{});
    const list = try repo.variants();
    try std.testing.expectEqual(@as(usize, 2), list.len);
    try std.testing.expectEqualStrings("main", list[0].name);
    try std.testing.expect(list[1].current);
    try repo.switchTo("main");
    const merged = try repo.merge("leve");
    try std.testing.expectEqual(@as(usize, 0), merged.conflicts.len);
    const commits = try repo.history(10);
    try std.testing.expect(commits.len >= 3);
    try std.testing.expectError(error.OwnerOnly, repo.remove("leve")); // sem chave de assinatura: não é o dono
    try repo.archive("leve");
    try std.testing.expect((try repo.variants())[1].archived);
}

test "projeto novo com avião, salvar no histórico e importar .aero numa variante (pula sem git)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const base = try std.fmt.allocPrint(memory, ".zig-cache/tmp/{s}", .{temporary.sub_path});
    const bytes = try project_folder.startingAero(memory, io, "Albatroz 2027");
    const root = createProject(memory, io, "git", base, "Albatroz 2027", "vitor", bytes) catch |err| switch (err) {
        error.NoGit => return error.SkipZigTest,
        else => return err,
    };
    try std.testing.expectEqualStrings("albatroz-2027", std.fs.path.basename(root));
    try std.testing.expect(project_folder.hasAircraft(io, root));
    try std.testing.expectEqualStrings("Albatroz 2027", (try project_folder.openMarker(memory, io, root)).nome);
    // nada mudou: sem commit; só a data do manifesto também não conta
    try std.testing.expect(!try commitChanges(memory, io, "git", root, "nada", &.{project_folder.aerosim_folder}));
    var git: GitProcess = .{ .io = io, .memory = memory, .root = root };
    _ = try git.run(&.{ "config", "commit.gpgsign", "false" });
    // trocar de variante com a pasta mexida: o que mudou fica guardado na variante, e só a data do manifesto não conta
    const first = try std.fmt.allocPrint(memory, "{s}/{s}/aviao.zon", .{ root, project_folder.aerosim_folder });
    const manifest = try std.fmt.allocPrint(memory, "{s}/{s}/manifesto.zon", .{ root, project_folder.aerosim_folder });
    const original = try std.Io.Dir.cwd().readFileAlloc(io, first, memory, .limited(project_folder.max_file_size));
    try git.versioning().create("asa");
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = first, .data = "// asa\n" });
    try git.versioning().deliver("asa", &.{});
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = first, .data = "// asa maior\n" });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = manifest, .data = "// outra data\n" });
    try git.versioning().switchTo("main");
    try std.testing.expectEqualStrings("main", project_folder.currentBranch(memory, io, root).?);
    try std.testing.expectEqualStrings(original, try std.Io.Dir.cwd().readFileAlloc(io, first, memory, .limited(project_folder.max_file_size)));
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = manifest, .data = "// só a data\n" });
    try git.versioning().switchTo("asa");
    try std.testing.expectEqualStrings("// asa maior\n", try std.Io.Dir.cwd().readFileAlloc(io, first, memory, .limited(project_folder.max_file_size)));
    try git.versioning().switchTo("main");
    try std.testing.expectEqual(@as(usize, 0), (try git.versioning().status()).changed.len);
    // como no Windows: o git troca os fins de linha, e o programa regrava os arquivos sem isso
    _ = try git.run(&.{ "config", "core.autocrlf", "true" });
    try git.versioning().switchTo("asa");
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = first, .data = "// asa maior\n" });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = manifest, .data = "// só a data\n// de novo\n" });
    const steps = (try git.linesOf(&.{ "rev-list", variant_prefix ++ "asa", "--" })).len;
    try git.versioning().switchTo("main");
    try std.testing.expectEqualStrings("main", project_folder.currentBranch(memory, io, root).?);
    try std.testing.expectEqual(steps, (try git.linesOf(&.{ "rev-list", variant_prefix ++ "asa", "--" })).len);
    // um git interrompido deixou a trava há tempos: a troca a tira
    const lock = try std.fmt.allocPrint(memory, "{s}/.git/index.lock", .{root});
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = lock, .data = "" });
    var held = try std.Io.Dir.cwd().openFile(io, lock, .{ .mode = .read_write });
    try held.setTimestamps(io, .{ .modify_timestamp = .{ .new = .fromNanoseconds(std.time.ns_per_s) } });
    held.close(io);
    try git.openBranch("variante/asa");
    // um arquivo novo que não abre fica na pasta e não segura a troca
    for ([_][2][]const u8{ .{ "filter.preso.clean", "false" }, .{ "filter.preso.required", "true" } }) |pair| _ = try git.run(&.{ "config", pair[0], pair[1] });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fmt.allocPrint(memory, "{s}/.git/info/attributes", .{root}), .data = "*.preso filter=preso\n" });
    const stuck = try std.fmt.allocPrint(memory, "{s}/aeroopt/rodada.preso", .{root});
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = stuck, .data = "gravando" });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = first, .data = "// asa enorme\n" });
    try git.versioning().switchTo("main");
    try std.testing.expectEqualStrings("main", project_folder.currentBranch(memory, io, root).?);
    try std.Io.Dir.cwd().access(io, stuck, .{});
    try std.Io.Dir.cwd().deleteFile(io, stuck);
    try git.versioning().switchTo("asa");
    try std.testing.expectEqualStrings("// asa enorme\n", try std.Io.Dir.cwd().readFileAlloc(io, first, memory, .limited(project_folder.max_file_size)));
    try std.testing.expectEqualStrings("error: x", GitProcess.reasonOf("warning: a\nerror: x"));
    try git.openBranch("main");
    // o .aero importado vira a variante com o nome do arquivo, aberta, com o avião dele
    const other = try std.fs.path.join(memory, &.{ base, "Outro avião.aero" });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = other, .data = try project_folder.startingAero(memory, io, "Outro") });
    try std.testing.expectEqualStrings("outro-avi-o", try importAsVariant(memory, io, "git", root, other));
    try std.testing.expectEqualStrings("outro-avi-o", project_folder.currentBranch(memory, io, root).?);
    try std.testing.expectEqualStrings("outro-avi-o-2", try importAsVariant(memory, io, "git", root, other));
    const commits = try git.versioning().history(10);
    try std.testing.expect(commits.len >= 2);
}

test "conflito no mesmo campo: a junção campo a campo pergunta só ele (pula sem git)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const root = try std.fmt.allocPrint(memory, ".zig-cache/tmp/{s}", .{temporary.sub_path});
    var git: GitProcess = .{ .io = io, .memory = memory, .root = root };
    _ = git.run(&.{ "init", "-q", "-b", "main" }) catch |err| switch (err) {
        error.NoGit => return error.SkipZigTest,
        else => return err,
    };
    for ([_][2][]const u8{ .{ "user.name", "teste" }, .{ "user.email", "teste@aircraftsim.local" }, .{ "commit.gpgsign", "false" } }) |setting| _ = try git.run(&.{ "config", setting[0], setting[1] });
    const repo = git.versioning();
    try temporary.dir.writeFile(io, .{ .sub_path = "etapa.zon", .data = ".{\n    .massa = 3.0,\n    .corda = 0.4,\n}\n" });
    try repo.deliver("base", &.{});
    try repo.create("leve");
    try temporary.dir.writeFile(io, .{ .sub_path = "etapa.zon", .data = ".{\n    .massa = 2.5,\n    .corda = 0.45,\n}\n" });
    try repo.deliver("leve", &.{});
    try repo.switchTo("main");
    try temporary.dir.writeFile(io, .{ .sub_path = "etapa.zon", .data = ".{\n    .massa = 3.5,\n    .corda = 0.4,\n}\n" });
    try repo.deliver("pesado", &.{});
    const merged = try repo.merge("leve");
    try std.testing.expectEqual(@as(usize, 1), merged.conflicts.len);
    const files = try repo.resolveConflicts();
    try std.testing.expectEqual(@as(usize, 1), files.len);
    var result = files[0].fields.?;
    try std.testing.expectEqual(@as(usize, 1), result.conflicts.len); // a corda veio sozinha; só a massa pergunta
    try std.testing.expectEqualStrings("massa", result.conflicts[0].path);
    try field_merge.choose(memory, &result.merged, "massa", result.conflicts[0].theirs);
    try repo.writeResolved(files[0].path, result.merged);
    try repo.finishMerge("Juntar leve");
    const text = try temporary.dir.readFileAlloc(io, "etapa.zon", memory, .limited(1 << 16));
    try std.testing.expect(std.mem.indexOf(u8, text, ".massa = 2.5") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, ".corda = 0.45") != null);
}
