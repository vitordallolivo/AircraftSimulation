//! O versionamento do projeto da equipe (braço Projetos): entregar, variantes, atualizar, enviar, juntar e o
//! histórico, por trás de uma interface (`Versioning`, ponteiros de função) com duas implementações:
//!
//!   - `GitProcess`: o `git` do sistema como processo filho (no Windows, o MinGit que vai no instalador);
//!   - `None`: sem git (navegador sem conta, PC sem git): só o `.aero`; tudo responde `error.NoGit`.
//!
//! Variante = branch `variante/<nome>`; a principal é a `main`; arquivada = `arquivo/<nome>`. Tornar principal,
//! remover e passar por cima são só do dono do projeto (a chave do PC é a do `dono` da marca, em
//! `.aircraftsim/assinantes`). Nada do repositório é executado: clone sem submódulos e sem links.
//!
//!     var git: versioning.GitProcess = .{ .io = io, .memory = memory, .root = "Albatroz" };
//!     const repo = git.versioning();
//!     try repo.deliver("asa final", &.{"aerosim"});
//!     const lista = try repo.variants();
const std = @import("std");
const project_folder = @import("project_folder.zig");
const field_merge = @import("field_merge.zig");
const team_crypto = @import("team_crypto.zig");

/// o que pode dar errado ao versionar
pub const Error = error{ NoGit, GitFailed, NotProject, OwnerOnly, Conflict, NoRemote, OutOfMemory };

/// o prefixo das variantes
pub const variant_prefix = "variante/";
/// o prefixo das variantes arquivadas
pub const archive_prefix = "arquivo/";
/// a principal
pub const principal = "main";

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
    /// quanto uma operação pode demorar
    timeout_seconds: i64 = 120,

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
        try git.ensureAuthor(marker.dono);
        _ = try git.run(&.{ "add", "-A" });
        _ = try git.run(&.{ "commit", "-q", "-m", message });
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
        try arguments.appendSlice(memory, &.{ "clone", "-q", "--no-recurse-submodules", "-c", "core.symlinks=false", "-c", "submodule.recurse=false", url, folder });
        _ = try git.run(arguments.items);
        _ = project_folder.openMarker(memory, io, folder) catch return error.NotProject;
    }

    /// tira o servidor (`origin`): o projeto passa a viver só neste PC, com o histórico inteiro
    pub fn forgetRemote(git: *GitProcess) Error!void {
        if (try git.hasRemote()) _ = try git.run(&.{ "remote", "remove", "origin" });
    }

    /// grava uma configuração do repositório (`git config chave valor`)
    pub fn setConfig(git: *GitProcess, key: []const u8, value: []const u8) Error!void {
        _ = try git.run(&.{ "config", key, value });
    }

    /// uma configuração do repositório (vazia se não tem)
    pub fn getConfig(git: *GitProcess, key: []const u8) Error![]const u8 {
        return std.mem.trim(u8, (try git.runAllowingFailure(&.{ "config", "--get", key })).output, " \r\n");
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
        try git.setConfig("filter.aircraftsim.clean", std.fmt.allocPrint(git.memory, "{s} limpa", .{command}) catch return error.OutOfMemory);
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

    /// abre na pasta os arquivos que chegaram cifrados (um projeto baixado antes deste PC ter a chave): o git, com o
    /// filtro, vê o aberto igual ao que guarda, e nada aparece como mudado
    pub fn revealWorkingTree(git: *GitProcess) Error!usize {
        const key = team_crypto.loadLocal(git.io, git.root) orelse return 0;
        var opened: usize = 0;
        var paths = std.mem.splitScalar(u8, try git.run(&.{ "ls-files", "-z" }), 0);
        while (paths.next()) |path| {
            if (path.len == 0 or std.mem.endsWith(u8, path, team_crypto.encrypted_suffix) or !project_folder.safePath(path)) continue;
            const full = std.fs.path.join(git.memory, &.{ git.root, path }) catch return error.OutOfMemory;
            const text = std.Io.Dir.cwd().readFileAlloc(git.io, full, git.memory, .limited(project_folder.max_file_size)) catch continue;
            if (!team_crypto.isEncrypted(text)) continue;
            const plain = team_crypto.decrypt(git.memory, key, text) catch continue;
            std.Io.Dir.cwd().writeFile(git.io, .{ .sub_path = full, .data = plain }) catch continue;
            opened += 1;
        }
        return opened;
    }

    /// o arquivo aberto de um conteúdo que veio do git (cifrado, com a chave deste PC)
    fn revealed(git: *GitProcess, bytes: []const u8) []const u8 {
        return team_crypto.reveal(git.memory, team_crypto.loadLocal(git.io, git.root), bytes);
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

    /// sem nome no git deste PC (`user.name`, nem no repositório), o repositório ganha `fallback` (senão
    /// "aircraftsim") como nome e um e-mail que não é de ninguém (`<nome>@aircraftsim.local`), só para o commit sair
    pub fn ensureAuthor(git: *GitProcess, fallback: []const u8) Error!void {
        const named = git.runAllowingFailure(&.{ "config", "user.name" }) catch Outcome{ .ok = false, .output = "" };
        if (named.ok and std.mem.trim(u8, named.output, " \r\n").len > 0) return;
        const author = if (fallback.len > 0) fallback else "aircraftsim";
        _ = try git.run(&.{ "config", "user.name", author });
        const email = std.fmt.allocPrint(git.memory, "{s}@aircraftsim.local", .{author}) catch return error.OutOfMemory;
        _ = try git.run(&.{ "config", "user.email", email });
    }

    /// `ensureAuthor` com o dono da marca do projeto
    fn ensureProjectAuthor(git: *GitProcess) Error!void {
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

    fn runAllowingFailure(git: *GitProcess, arguments: []const []const u8) Error!Outcome {
        var argv: std.ArrayList([]const u8) = .empty;
        try argv.appendSlice(git.memory, &.{ git.program, "-C", git.root, "-c", "core.quotepath=false" });
        try argv.appendSlice(git.memory, arguments);
        const result = std.process.run(git.memory, git.io, .{
            .argv = argv.items,
            .stdout_limit = .limited(64 << 20),
            .stderr_limit = .limited(1 << 20),
            .timeout = .{ .duration = .{ .raw = .fromSeconds(git.timeout_seconds), .clock = .awake } },
        }) catch |err| return switch (err) {
            error.FileNotFound => error.NoGit,
            error.OutOfMemory => error.OutOfMemory,
            else => error.GitFailed,
        };
        const ok = switch (result.term) {
            .exited => |code| code == 0,
            else => false,
        };
        if (!ok) git.failure = std.mem.trim(u8, result.stderr, " \r\n");
        return .{ .ok = ok, .output = result.stdout };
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
        return result;
    }

    fn deliver(context: *anyopaque, message: []const u8, paths: []const []const u8) Error!void {
        const git = self(context);
        var arguments: std.ArrayList([]const u8) = .empty;
        try arguments.appendSlice(git.memory, &.{ "add", "-A", "--" });
        if (paths.len == 0) try arguments.append(git.memory, ".") else try arguments.appendSlice(git.memory, paths);
        try git.ensureCipher();
        _ = try git.run(arguments.items);
        try git.ensureProjectAuthor();
        _ = try git.run(&.{ "commit", "-q", "-m", message });
    }

    fn variants(context: *anyopaque) Error![]const Variant {
        const git = self(context);
        const current = std.mem.trim(u8, (try git.runAllowingFailure(&.{ "symbolic-ref", "--short", "-q", "HEAD" })).output, " \r\n");
        const output = try git.run(&.{ "for-each-ref", "--format=%(refname:short)%09%(objectname:short)%09%(authorname)%09%(committerdate:iso-strict)%09%(contents:subject)", "refs/heads/" });
        var list: std.ArrayList(Variant) = .empty;
        var lines = std.mem.tokenizeScalar(u8, output, '\n');
        while (lines.next()) |line| {
            var fields = std.mem.splitScalar(u8, line, '\t');
            const name = fields.next() orelse continue;
            const signature = std.mem.trim(u8, (try git.runAllowingFailure(&.{ "log", "-1", "--format=%G?", name })).output, " \r\n");
            const variant: Variant = .{
                .name = name,
                .commit = fields.next() orelse "",
                .author = fields.next() orelse "",
                .date = fields.next() orelse "",
                .subject = fields.rest(),
                .signature = Signature.fromGit(if (signature.len > 0) signature[0] else 'N'),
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
        _ = try git.run(&.{ "switch", "-q", try git.branchName(name) });
    }

    fn conflicts(git: *GitProcess) Error![]const []const u8 {
        const output = try git.run(&.{ "diff", "--name-only", "--diff-filter=U", "-z" });
        var list: std.ArrayList([]const u8) = .empty;
        var names = std.mem.splitScalar(u8, output, 0);
        while (names.next()) |name| if (name.len > 0) try list.append(git.memory, name);
        return list.items;
    }

    fn update(context: *anyopaque) Error!MergeResult {
        const git = self(context);
        const remote = std.mem.trim(u8, (try git.runAllowingFailure(&.{ "remote" })).output, " \r\n");
        if (remote.len == 0) return error.NoRemote;
        _ = try git.run(&.{ "fetch", "-q", "--prune", "origin" });
        const upstream = try git.runAllowingFailure(&.{ "rev-parse", "--abbrev-ref", "@{u}" });
        if (!upstream.ok) return .{}; // a variante ainda não foi enviada: nada para juntar
        const merged = try git.runAllowingFailure(&.{ "merge", "--no-edit", "-q", "@{u}" });
        if (merged.ok) return .{};
        const found = try git.conflicts();
        if (found.len == 0) return error.GitFailed;
        return .{ .conflicts = found };
    }

    fn send(context: *anyopaque) Error!void {
        const git = self(context);
        const remote = std.mem.trim(u8, (try git.runAllowingFailure(&.{ "remote" })).output, " \r\n");
        if (remote.len == 0) return error.NoRemote;
        _ = try git.run(&.{ "push", "-q", "-u", "origin", "HEAD" });
    }

    fn merge(context: *anyopaque, from: []const u8) Error!MergeResult {
        const git = self(context);
        const branch = try git.branchName(from);
        const merged = try git.runAllowingFailure(&.{ "merge", "--no-ff", "--no-edit", "-q", "-m", try std.fmt.allocPrint(git.memory, "Juntar {s}", .{branch}), branch });
        if (merged.ok) return .{};
        const found = try git.conflicts();
        if (found.len == 0) return error.GitFailed;
        return .{ .conflicts = found };
    }

    fn history(context: *anyopaque, count: usize) Error![]const Commit {
        const git = self(context);
        const limit = try std.fmt.allocPrint(git.memory, "-n{d}", .{count});
        const output = try git.run(&.{ "log", "--branches", "--tags", "--date-order", limit, "--format=%H%x1f%P%x1f%an%x1f%cI%x1f%G?%x1f%GS%x1f%D%x1f%s%x1e" });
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
            const letter = fields.next() orelse "N";
            const signer = fields.next() orelse "";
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
                .signer = signer,
                .signature = Signature.fromGit(if (letter.len > 0) letter[0] else 'N'),
                .refs = refs.items,
                .subject = fields.rest(),
            });
        }
        return list.items;
    }

    /// a chave deste PC é a do dono do projeto?
    fn isOwner(git: *GitProcess) Error!bool {
        const marker = project_folder.openMarker(git.memory, git.io, git.root) catch return error.NotProject;
        const signers_path = try std.fs.path.join(git.memory, &.{ git.root, project_folder.signers_path });
        const signers = std.Io.Dir.cwd().readFileAlloc(git.io, signers_path, git.memory, .limited(1 << 20)) catch return false;
        const key_path = std.mem.trim(u8, (try git.runAllowingFailure(&.{ "config", "user.signingkey" })).output, " \r\n");
        if (key_path.len == 0) return false;
        const public_path = if (std.mem.endsWith(u8, key_path, ".pub")) key_path else try std.fmt.allocPrint(git.memory, "{s}.pub", .{key_path});
        const public = std.Io.Dir.cwd().readFileAlloc(git.io, public_path, git.memory, .limited(1 << 16)) catch return false;
        const own_key = keyOf(public) orelse return false;
        return ownerKeyMatches(signers, marker.dono, own_key);
    }

    fn requireOwner(git: *GitProcess) Error!void {
        if (!try git.isOwner()) return error.OwnerOnly;
    }

    fn hasRemote(git: *GitProcess) Error!bool {
        return std.mem.trim(u8, (try git.runAllowingFailure(&.{"remote"})).output, " \r\n").len > 0;
    }

    fn makePrincipal(context: *anyopaque, name: []const u8) Error!void {
        const git = self(context);
        try git.requireOwner();
        const branch = try git.branchName(name);
        if (std.mem.eql(u8, branch, principal)) return;
        const date = std.mem.trim(u8, try git.run(&.{ "log", "-1", "--format=%cd", "--date=format:%Y-%m-%d-%H%M", principal }), " \r\n");
        const old = try std.fmt.allocPrint(git.memory, "{s}principal-{s}", .{ variant_prefix, date });
        _ = try git.run(&.{ "branch", "-f", old, principal });
        const current = std.mem.trim(u8, (try git.runAllowingFailure(&.{ "symbolic-ref", "--short", "-q", "HEAD" })).output, " \r\n");
        if (std.mem.eql(u8, current, principal)) {
            _ = try git.run(&.{ "reset", "--keep", "-q", branch });
        } else {
            _ = try git.run(&.{ "branch", "-f", principal, branch });
        }
        if (try git.hasRemote()) _ = try git.run(&.{ "push", "-q", "--force-with-lease", "origin", principal, old });
    }

    fn remove(context: *anyopaque, name: []const u8) Error!void {
        const git = self(context);
        try git.requireOwner();
        const branch = try git.branchName(name);
        if (std.mem.eql(u8, branch, principal)) return error.GitFailed;
        _ = try git.run(&.{ "branch", "-q", "-D", branch });
        if (try git.hasRemote()) _ = try git.runAllowingFailure(&.{ "push", "-q", "origin", "--delete", branch });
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
                try list.append(git.memory, .{ .path = path, .fields = null });
                continue;
            }
            const base = try git.stage(1, path);
            const ours = try git.stage(2, path);
            const theirs = try git.stage(3, path);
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
    }

    fn override(context: *anyopaque, side: Side) Error!void {
        const git = self(context);
        try git.requireOwner();
        for (try git.conflicts()) |path| try takeSide(context, path, side);
        try git.ensureProjectAuthor();
        _ = try git.run(&.{ "commit", "-q", "--no-edit" });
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
        const spec = try std.fmt.allocPrint(git.memory, "{s}:{s}", .{ revision, path });
        const result = try git.runAllowingFailure(&.{ "show", spec });
        return if (result.ok) git.revealed(result.output) else null;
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
    const base_name = if (stem.len > 0) stem else "importado";
    const taken = try repo.variants();
    var name: []const u8 = try memory.dupe(u8, base_name);
    var number: usize = 2;
    while (true) : (number += 1) {
        var used = false;
        for (taken) |variant| used = used or std.mem.eql(u8, variant.shortName(), name);
        if (!used) break;
        name = try std.fmt.allocPrint(memory, "{s}-{d}", .{ base_name, number });
    }
    try repo.create(name);
    try project_folder.replaceAircraft(memory, io, root, bytes);
    const message = try std.fmt.allocPrint(memory, "Importado {s}", .{std.fs.path.basename(aero_path)});
    _ = try commitChanges(memory, io, program, root, message, &.{project_folder.aerosim_folder});
    return name;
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
