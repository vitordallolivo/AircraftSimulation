//! A conta da equipe no GitHub e a chave do PC: entrar pelo "device flow" (o programa mostra um código, a pessoa
//! confirma no navegador), guardar o token no cofre do sistema (Gerenciador de Credenciais no Windows, o chaveiro
//! do `secret-tool` no Linux; sem eles, um arquivo só do usuário), listar os repositórios que são projetos, criar o
//! repositório de um projeto e cadastrar a chave do PC como chave de assinatura (as entregas saem "Verified").
//!
//! O token nunca vai para o log, para um arquivo do projeto nem para o endereço do remoto: o git pede a senha ao
//! próprio programa (`credencial get`, o "credential helper"), que lê o cofre.
//!
//!     const where = try team_account.paths(memory, environ);
//!     const key = try team_account.ensureKey(memory, io, where, "vitor@pc");
//!     const code = try team_account.startDevice(memory, &client, client_id);   // mostrar code.user_code
//!     // ... de tempos em tempos: team_account.pollDevice(memory, &client, client_id, code.device_code)
const std = @import("std");
const builtin = @import("builtin");
const ssh_signature = @import("ssh_signature.zig");

/// a API do GitHub
pub const api = "https://api.github.com";
/// o que o programa pede: os repositórios, as organizações (para listar os da equipe) e cadastrar a chave de assinatura
pub const scopes = "repo read:org admin:ssh_signing_key";
/// o tópico que marca um repositório como projeto (além do arquivo da marca)
pub const marker_topic = "aircraftsim-projeto";
/// o nome no cofre
const vault_service = "aircraftsim";

pub const Error = error{ NoToken, Refused, BadReply, NotFound, KeyInUse };

/// onde ficam a chave, o token (sem cofre) e a conta
pub const Paths = struct {
    dir: []const u8,
    key: []const u8,
    public: []const u8,
    token_file: []const u8,
    account_file: []const u8,
};

/// a pasta de configuração: `%APPDATA%\aircraftsim` ou `$XDG_CONFIG_HOME/aircraftsim` (`~/.config/aircraftsim`),
/// a mesma da linha de comando
pub fn paths(memory: std.mem.Allocator, environ: ?*const std.process.Environ.Map) !Paths {
    const map = environ orelse return error.NotFound;
    const dir = if (map.get("APPDATA")) |appdata|
        try std.fs.path.join(memory, &.{ appdata, "aircraftsim" })
    else if (map.get("XDG_CONFIG_HOME")) |config|
        try std.fs.path.join(memory, &.{ config, "aircraftsim" })
    else if (map.get("HOME")) |home|
        try std.fs.path.join(memory, &.{ home, ".config", "aircraftsim" })
    else
        return error.NotFound;
    return .{
        .dir = dir,
        .key = try std.fs.path.join(memory, &.{ dir, "chave" }),
        .public = try std.fs.path.join(memory, &.{ dir, "chave.pub" }),
        .token_file = try std.fs.path.join(memory, &.{ dir, "github_token" }),
        .account_file = try std.fs.path.join(memory, &.{ dir, "conta.txt" }),
    };
}

const private_permissions: std.Io.File.Permissions = if (builtin.os.tag == .windows) .default_file else @enumFromInt(0o600);

/// a chave do PC: lê a que existe ou cria uma (Ed25519, formato do OpenSSH, sem perguntar nada)
pub fn ensureKey(memory: std.mem.Allocator, io: std.Io, where: Paths, comment: []const u8) !ssh_signature.Key {
    const cwd = std.Io.Dir.cwd();
    if (cwd.readFileAlloc(io, where.key, memory, .limited(1 << 16))) |text| {
        return ssh_signature.Key.parsePrivate(memory, text);
    } else |_| {}
    try cwd.createDirPath(io, where.dir);
    const key = ssh_signature.Key.generate(io, comment);
    var check: [4]u8 = undefined;
    io.random(&check);
    try cwd.writeFile(io, .{ .sub_path = where.key, .data = try key.privateText(memory, std.mem.readInt(u32, &check, .little)), .flags = .{ .permissions = private_permissions } });
    try cwd.writeFile(io, .{ .sub_path = where.public, .data = try key.publicLine(memory) });
    return key;
}

// ------------------------------------------------------------------ o cofre

/// onde um segredo fica guardado: a conta do GitHub (o token) ou a do Google (o "refresh token" da agenda)
pub const Service = enum {
    github,
    google,

    fn label(service: Service) []const u8 {
        return switch (service) {
            .github => "--label=AircraftSimulation GitHub",
            .google => "--label=AircraftSimulation Google",
        };
    }
};

/// o arquivo do segredo quando não há cofre (só o usuário lê)
fn secretFile(memory: std.mem.Allocator, where: Paths, service: Service) []const u8 {
    return switch (service) {
        .github => where.token_file,
        .google => std.fs.path.join(memory, &.{ where.dir, "google_token" }) catch where.token_file,
    };
}

/// guarda o token do GitHub no cofre (ou no arquivo só do usuário)
pub fn saveToken(memory: std.mem.Allocator, io: std.Io, where: Paths, token: []const u8) !void {
    return saveSecret(memory, io, where, .github, token);
}

/// o token do GitHub guardado (nulo: ninguém entrou neste PC)
pub fn loadToken(memory: std.mem.Allocator, io: std.Io, where: Paths) ?[]const u8 {
    return loadSecret(memory, io, where, .github);
}

/// tira o token do GitHub do cofre e do arquivo (Sair)
pub fn forgetToken(memory: std.mem.Allocator, io: std.Io, where: Paths) void {
    forgetSecret(memory, io, where, .github);
    std.Io.Dir.cwd().deleteFile(io, where.account_file) catch {};
}

/// guarda o segredo de `service` no cofre do sistema (no Linux, o `secret-tool`; sem ele, um arquivo só do usuário)
pub fn saveSecret(memory: std.mem.Allocator, io: std.Io, where: Paths, service: Service, secret: []const u8) !void {
    const file = secretFile(memory, where, service);
    if (builtin.os.tag == .windows) {
        if (windowsVault.write(service, secret)) return else |_| {}
    } else if (secretTool(memory, io, &.{ "secret-tool", "store", service.label(), "service", vault_service, "account", @tagName(service) }, secret)) |_| {
        std.Io.Dir.cwd().deleteFile(io, file) catch {};
        return;
    } else |_| {}
    try std.Io.Dir.cwd().createDirPath(io, where.dir);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = file, .data = secret, .flags = .{ .permissions = private_permissions } });
}

/// o segredo guardado de `service` (nulo: ninguém entrou neste PC)
pub fn loadSecret(memory: std.mem.Allocator, io: std.Io, where: Paths, service: Service) ?[]const u8 {
    if (builtin.os.tag == .windows) {
        if (windowsVault.read(memory, service)) |secret| return secret;
    } else {
        const result = std.process.run(memory, io, .{
            .argv = &.{ "secret-tool", "lookup", "service", vault_service, "account", @tagName(service) },
            .stdout_limit = .limited(1 << 14),
            .stderr_limit = .limited(1 << 14),
            .timeout = .{ .duration = .{ .raw = .fromSeconds(10), .clock = .awake } },
        }) catch null;
        if (result) |found| if (found.term == .exited and found.term.exited == 0) {
            const secret = std.mem.trim(u8, found.stdout, " \r\n");
            if (secret.len > 0) return secret;
        };
    }
    const text = std.Io.Dir.cwd().readFileAlloc(io, secretFile(memory, where, service), memory, .limited(1 << 14)) catch return null;
    const secret = std.mem.trim(u8, text, " \r\n");
    return if (secret.len > 0) secret else null;
}

/// tira o segredo de `service` do cofre e do arquivo
pub fn forgetSecret(memory: std.mem.Allocator, io: std.Io, where: Paths, service: Service) void {
    if (builtin.os.tag == .windows) {
        windowsVault.delete(service);
    } else {
        _ = std.process.run(memory, io, .{ .argv = &.{ "secret-tool", "clear", "service", vault_service, "account", @tagName(service) } }) catch {};
    }
    std.Io.Dir.cwd().deleteFile(io, secretFile(memory, where, service)) catch {};
}

fn secretTool(memory: std.mem.Allocator, io: std.Io, argv: []const []const u8, secret: []const u8) !void {
    _ = memory;
    var child = try std.process.spawn(io, .{ .argv = argv, .stdin = .pipe, .stdout = .ignore, .stderr = .ignore });
    try child.stdin.?.writeStreamingAll(io, secret);
    child.stdin.?.close(io);
    child.stdin = null;
    const term = try child.wait(io);
    if (!(term == .exited and term.exited == 0)) return error.Refused;
}

/// o Gerenciador de Credenciais do Windows (advapi32: CredWriteW, CredReadW, CredDeleteW)
const windowsVault = struct {
    const windows = std.os.windows;
    const Credential = extern struct {
        flags: u32 = 0,
        kind: u32 = 1, // CRED_TYPE_GENERIC
        target_name: ?[*:0]const u16 = null,
        comment: ?[*:0]const u16 = null,
        last_written: [2]u32 = .{ 0, 0 },
        blob_size: u32 = 0,
        blob: ?[*]const u8 = null,
        persist: u32 = 2, // CRED_PERSIST_LOCAL_MACHINE
        attribute_count: u32 = 0,
        attributes: ?*anyopaque = null,
        target_alias: ?[*:0]const u16 = null,
        user_name: ?[*:0]const u16 = null,
    };
    extern "advapi32" fn CredWriteW(credential: *const Credential, flags: u32) callconv(.winapi) i32;
    extern "advapi32" fn CredReadW(target: [*:0]const u16, kind: u32, flags: u32, credential: *?*Credential) callconv(.winapi) i32;
    extern "advapi32" fn CredDeleteW(target: [*:0]const u16, kind: u32, flags: u32) callconv(.winapi) i32;
    extern "advapi32" fn CredFree(buffer: *anyopaque) callconv(.winapi) void;

    fn targetOf(service: Service) [*:0]const u16 {
        return switch (service) {
            .github => std.unicode.utf8ToUtf16LeStringLiteral("aircraftsim:github"),
            .google => std.unicode.utf8ToUtf16LeStringLiteral("aircraftsim:google"),
        };
    }

    fn write(service: Service, secret: []const u8) !void {
        if (builtin.os.tag != .windows) return error.Refused;
        const credential: Credential = .{ .target_name = targetOf(service), .blob_size = @intCast(secret.len), .blob = secret.ptr };
        if (CredWriteW(&credential, 0) == 0) return error.Refused;
    }

    fn read(memory: std.mem.Allocator, service: Service) ?[]const u8 {
        if (builtin.os.tag != .windows) return null;
        var found: ?*Credential = null;
        if (CredReadW(targetOf(service), 1, 0, &found) == 0) return null;
        const credential = found orelse return null;
        defer CredFree(credential);
        const blob = credential.blob orelse return null;
        return memory.dupe(u8, blob[0..credential.blob_size]) catch null;
    }

    fn delete(service: Service) void {
        if (builtin.os.tag != .windows) return;
        _ = CredDeleteW(targetOf(service), 1, 0);
    }
};

// ------------------------------------------------------------------ o GitHub

/// a resposta de uma chamada
pub const Reply = struct { status: std.http.Status, body: []const u8 };

/// uma chamada ao GitHub (com o token, se há); o corpo em JSON
pub fn call(memory: std.mem.Allocator, client: *std.http.Client, method: std.http.Method, url: []const u8, token: ?[]const u8, body: ?[]const u8) !Reply {
    var out: std.Io.Writer.Allocating = .init(memory);
    const authorization = if (token) |value| try std.fmt.allocPrint(memory, "Bearer {s}", .{value}) else null;
    const result = try client.fetch(.{
        .location = .{ .url = url },
        .method = method,
        .payload = body,
        .response_writer = &out.writer,
        .headers = .{
            .authorization = if (authorization) |value| .{ .override = value } else .default,
            .user_agent = .{ .override = "AircraftSimulation" },
            .content_type = if (body != null) .{ .override = "application/json" } else .default,
        },
        // o login (github.com/login/...) responde em JSON só com "application/json"
        .extra_headers = if (std.mem.startsWith(u8, url, "https://github.com/login/")) &.{
            .{ .name = "accept", .value = "application/json" },
        } else &.{
            .{ .name = "accept", .value = "application/vnd.github+json" },
            .{ .name = "x-github-api-version", .value = "2022-11-28" },
        },
    });
    return .{ .status = result.status, .body = out.written() };
}

fn parseObject(memory: std.mem.Allocator, text: []const u8) !std.json.ObjectMap {
    const value = std.json.parseFromSliceLeaky(std.json.Value, memory, text, .{}) catch return error.BadReply;
    return if (value == .object) value.object else error.BadReply;
}

fn textOf(object: std.json.ObjectMap, name: []const u8) []const u8 {
    const value = object.get(name) orelse return "";
    return if (value == .string) value.string else "";
}

fn numberOf(object: std.json.ObjectMap, name: []const u8) i64 {
    const value = object.get(name) orelse return 0;
    return if (value == .integer) value.integer else 0;
}

/// o começo do "device flow": o código que a pessoa digita em `verification_uri`
pub const DeviceCode = struct { device_code: []const u8, user_code: []const u8, verification_uri: []const u8, interval: u32, expires_in: u32 };

/// pede o código ao GitHub
pub fn startDevice(memory: std.mem.Allocator, client: *std.http.Client, client_id: []const u8) !DeviceCode {
    const body = try std.fmt.allocPrint(memory, "{{\"client_id\":\"{s}\",\"scope\":\"{s}\"}}", .{ client_id, scopes });
    const reply = try call(memory, client, .POST, "https://github.com/login/device/code", null, body);
    if (reply.status != .ok) return error.Refused;
    const object = try parseObject(memory, reply.body);
    return .{
        .device_code = textOf(object, "device_code"),
        .user_code = textOf(object, "user_code"),
        .verification_uri = textOf(object, "verification_uri"),
        .interval = @intCast(@max(5, numberOf(object, "interval"))),
        .expires_in = @intCast(@max(0, numberOf(object, "expires_in"))),
    };
}

/// o que a espera pelo navegador deu
pub const Poll = union(enum) { pending, slow_down, token: []const u8, failed: []const u8 };

/// pergunta se a pessoa já confirmou no navegador
pub fn pollDevice(memory: std.mem.Allocator, client: *std.http.Client, client_id: []const u8, device_code: []const u8) !Poll {
    const body = try std.fmt.allocPrint(memory, "{{\"client_id\":\"{s}\",\"device_code\":\"{s}\",\"grant_type\":\"urn:ietf:params:oauth:grant-type:device_code\"}}", .{ client_id, device_code });
    const reply = try call(memory, client, .POST, "https://github.com/login/oauth/access_token", null, body);
    const object = try parseObject(memory, reply.body);
    const token = textOf(object, "access_token");
    if (token.len > 0) return .{ .token = token };
    const failure = textOf(object, "error");
    if (std.mem.eql(u8, failure, "authorization_pending")) return .pending;
    if (std.mem.eql(u8, failure, "slow_down")) return .slow_down;
    return .{ .failed = if (failure.len > 0) failure else "sem resposta" };
}

/// quem entrou
pub const User = struct { login: []const u8, name: []const u8 };

/// a conta do token
pub fn user(memory: std.mem.Allocator, client: *std.http.Client, token: []const u8) !User {
    const reply = try call(memory, client, .GET, api ++ "/user", token, null);
    if (reply.status != .ok) return error.Refused;
    const object = try parseObject(memory, reply.body);
    return .{ .login = textOf(object, "login"), .name = textOf(object, "name") };
}

/// um repositório que é projeto
pub const Repo = struct { full_name: []const u8, name: []const u8, owner: []const u8, clone_url: []const u8, private: bool, pushed_at: []const u8 };

/// os repositórios da conta e das organizações dela que são projetos: com o tópico da marca, ou com o arquivo
/// `aircraftsim.zon` na raiz
/// `all_names`, se dado, recebe o `dono/nome` de todo repositório que a conta enxerga (projeto ou não), para saber
/// quais projetos do PC sumiram do GitHub
pub fn projects(memory: std.mem.Allocator, client: *std.http.Client, token: []const u8, all_names: ?*std.ArrayList([]const u8)) ![]const Repo {
    var out: std.ArrayList(Repo) = .empty;
    var page: usize = 1;
    while (page <= 10) : (page += 1) {
        const url = try std.fmt.allocPrint(memory, api ++ "/user/repos?per_page=100&sort=pushed&page={d}", .{page});
        const reply = try call(memory, client, .GET, url, token, null);
        if (reply.status != .ok) return error.Refused;
        const value = std.json.parseFromSliceLeaky(std.json.Value, memory, reply.body, .{}) catch return error.BadReply;
        if (value != .array) return error.BadReply;
        for (value.array.items) |item| {
            if (item != .object) continue;
            const object = item.object;
            var marked = false;
            if (object.get("topics")) |topics| if (topics == .array) for (topics.array.items) |topic| {
                marked = marked or (topic == .string and std.mem.eql(u8, topic.string, marker_topic));
            };
            const full_name = textOf(object, "full_name");
            if (all_names) |names| try names.append(memory, full_name);
            if (!marked) {
                const marker_url = try std.fmt.allocPrint(memory, api ++ "/repos/{s}/contents/aircraftsim.zon", .{full_name});
                const marker = call(memory, client, .GET, marker_url, token, null) catch continue;
                marked = marker.status == .ok;
            }
            if (!marked) continue;
            const owner_name = if (object.get("owner")) |owner| (if (owner == .object) textOf(owner.object, "login") else "") else "";
            try out.append(memory, .{
                .full_name = full_name,
                .name = textOf(object, "name"),
                .owner = owner_name,
                .clone_url = textOf(object, "clone_url"),
                .private = if (object.get("private")) |flag| flag == .bool and flag.bool else false,
                .pushed_at = textOf(object, "pushed_at"),
            });
        }
        if (value.array.items.len < 100) break;
    }
    return out.items;
}

/// o `dono/nome` de um endereço de repositório do GitHub (https, ssh ou com usuário na frente); nulo se não é do GitHub
pub fn githubName(url: []const u8) ?[]const u8 {
    const host = "github.com";
    const at = std.mem.indexOf(u8, url, host) orelse return null;
    var rest = url[at + host.len ..];
    if (rest.len == 0 or (rest[0] != '/' and rest[0] != ':')) return null;
    rest = std.mem.trim(u8, rest[1..], "/ \r\n");
    if (std.mem.endsWith(u8, rest, ".git")) rest = rest[0 .. rest.len - 4];
    const slash = std.mem.indexOfScalar(u8, rest, '/') orelse return null;
    if (slash == 0 or slash + 1 >= rest.len or std.mem.indexOfScalarPos(u8, rest, slash + 1, '/') != null) return null;
    return rest;
}

test "dono/nome de um endereço do GitHub" {
    try std.testing.expectEqualStrings("vitor/albatroz", githubName("https://github.com/vitor/albatroz.git").?);
    try std.testing.expectEqualStrings("equipe/asa", githubName("git@github.com:equipe/asa.git").?);
    try std.testing.expectEqualStrings("equipe/asa", githubName("https://x-access-token@github.com/equipe/asa").?);
    try std.testing.expect(githubName("http://192.168.0.5:8730/albatroz") == null);
    try std.testing.expect(githubName("https://github.com/so-o-dono") == null);
}

/// as organizações de que a conta participa (os nomes de login), na ordem do GitHub
pub fn organizations(memory: std.mem.Allocator, client: *std.http.Client, token: []const u8) ![]const []const u8 {
    const reply = try call(memory, client, .GET, api ++ "/user/orgs?per_page=100", token, null);
    if (reply.status != .ok) return error.Refused;
    return organizationNames(memory, reply.body);
}

/// um time de uma organização
pub const OrgTeam = struct { name: []const u8, slug: []const u8, members: []const []const u8 = &.{} };

/// as pessoas da organização `organization` (só as públicas, se a conta não é dela)
pub fn organizationMembers(memory: std.mem.Allocator, client: *std.http.Client, token: []const u8, organization: []const u8) ![]const []const u8 {
    return logins(memory, client, token, try std.fmt.allocPrint(memory, api ++ "/orgs/{s}/members", .{organization}));
}

/// os times de `organization` que a conta enxerga (`error.Refused`: não é uma organização, ou ela não liberou)
pub fn organizationTeams(memory: std.mem.Allocator, client: *std.http.Client, token: []const u8, organization: []const u8) ![]const OrgTeam {
    const url = try std.fmt.allocPrint(memory, api ++ "/orgs/{s}/teams?per_page=100", .{organization});
    const reply = try call(memory, client, .GET, url, token, null);
    if (reply.status != .ok) return error.Refused;
    return teamsOf(memory, reply.body);
}

fn teamsOf(memory: std.mem.Allocator, body: []const u8) ![]const OrgTeam {
    const value = std.json.parseFromSliceLeaky(std.json.Value, memory, body, .{}) catch return error.BadReply;
    if (value != .array) return error.BadReply;
    var out: std.ArrayList(OrgTeam) = .empty;
    for (value.array.items) |item| if (item == .object) {
        const slug = textOf(item.object, "slug");
        if (slug.len > 0) try out.append(memory, .{ .name = textOf(item.object, "name"), .slug = slug });
    };
    return out.items;
}

/// quem está no time `slug` de `organization`
pub fn teamMembers(memory: std.mem.Allocator, client: *std.http.Client, token: []const u8, organization: []const u8, slug: []const u8) ![]const []const u8 {
    return logins(memory, client, token, try std.fmt.allocPrint(memory, api ++ "/orgs/{s}/teams/{s}/members", .{ organization, slug }));
}

/// dá ao time `slug` da organização dona o acesso de gravar no repositório `full_name`; o time que já tem acesso fica
/// com o que tem
pub fn addTeam(memory: std.mem.Allocator, client: *std.http.Client, token: []const u8, full_name: []const u8, slug: []const u8) !void {
    const owner = full_name[0 .. std.mem.indexOfScalar(u8, full_name, '/') orelse return error.NotFound];
    const url = try std.fmt.allocPrint(memory, api ++ "/orgs/{s}/teams/{s}/repos/{s}", .{ owner, slug, full_name });
    const now = try call(memory, client, .GET, url, token, null);
    if (now.status == .no_content) return;
    const reply = try call(memory, client, .PUT, url, token, "{\"permission\":\"push\"}");
    switch (reply.status) {
        .no_content => {},
        .not_found => return error.NotFound,
        else => return error.Refused,
    }
}

/// as contas do GitHub cujo nome de usuário parece `typed` (as cinco primeiras)
pub fn searchAccounts(memory: std.mem.Allocator, client: *std.http.Client, token: []const u8, typed: []const u8) ![]const []const u8 {
    for (typed) |char| if (!std.ascii.isAlphanumeric(char) and char != '-') return &.{};
    const url = try std.fmt.allocPrint(memory, api ++ "/search/users?q={s}+in:login+type:user&per_page=5", .{typed});
    const reply = try call(memory, client, .GET, url, token, null);
    if (reply.status != .ok) return error.Refused;
    const object = try parseObject(memory, reply.body);
    const items = object.get("items") orelse return error.BadReply;
    if (items != .array) return error.BadReply;
    var out: std.ArrayList([]const u8) = .empty;
    for (items.array.items) |item| if (item == .object) try out.append(memory, textOf(item.object, "login"));
    return out.items;
}

/// os logins de uma lista de contas do GitHub, de todas as páginas (até mil)
fn logins(memory: std.mem.Allocator, client: *std.http.Client, token: []const u8, url: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (1..11) |page| {
        const reply = try call(memory, client, .GET, try std.fmt.allocPrint(memory, "{s}?per_page=100&page={d}", .{ url, page }), token, null);
        if (reply.status != .ok) return error.Refused;
        const found = try organizationNames(memory, reply.body);
        try out.appendSlice(memory, found);
        if (found.len < 100) break;
    }
    return out.items;
}

test "times da organização: nome e endereço de cada um" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const teams = try teamsOf(arena.allocator(), "[{\"name\":\"Aerodinâmica\",\"slug\":\"aerodinamica\"},{\"name\":\"sem endereço\"}]");
    try std.testing.expectEqual(@as(usize, 1), teams.len);
    try std.testing.expectEqualStrings("aerodinamica", teams[0].slug);
}

/// os logins da resposta de `/user/orgs` (separado para o teste)
fn organizationNames(memory: std.mem.Allocator, body: []const u8) ![]const []const u8 {
    const value = std.json.parseFromSliceLeaky(std.json.Value, memory, body, .{}) catch return error.BadReply;
    if (value != .array) return error.BadReply;
    var out: std.ArrayList([]const u8) = .empty;
    for (value.array.items) |item| if (item == .object) {
        const login = textOf(item.object, "login");
        if (login.len > 0) try out.append(memory, login);
    };
    return out.items;
}

test "organizações da resposta do GitHub" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const names = try organizationNames(arena.allocator(), "[{\"login\":\"equipe-albatroz\",\"id\":1},{\"id\":2},{\"login\":\"udesc\"}]");
    try std.testing.expectEqual(@as(usize, 2), names.len);
    try std.testing.expectEqualStrings("equipe-albatroz", names[0]);
    try std.testing.expectEqualStrings("udesc", names[1]);
}

/// o "código de entrada" de quem entra numa equipe: uma linha sem segredo com a chave pública do PC, o usuário do
/// GitHub (`-` sem conta) e o nome, que a pessoa manda ao dono para ele colar no "Convidar…"
pub const entry_header = "aircraftsim-entrada-v1";

/// o que um código de entrada traz
pub const Entry = struct { github: []const u8, key_line: []const u8, name: []const u8 };

/// o código de entrada de `name` (GitHub `github`, vazio sem conta) com a linha pública `public_line`
pub fn entryCode(memory: std.mem.Allocator, name: []const u8, github: []const u8, public_line: []const u8) ![]const u8 {
    var words = std.mem.tokenizeAny(u8, public_line, " \t\r\n");
    const key_type = words.next() orelse return error.BadKey;
    const body = words.next() orelse return error.BadKey;
    return std.fmt.allocPrint(memory, "{s} {s} {s} {s} {s}", .{ entry_header, if (github.len > 0) github else "-", key_type, body, name });
}

/// lê um código de entrada (com espaços e quebras de linha em volta, como chega colado de uma mensagem)
pub fn parseEntry(text: []const u8) ?Entry {
    const start = std.mem.indexOf(u8, text, entry_header) orelse return null;
    var words = std.mem.tokenizeAny(u8, text[start + entry_header.len ..], " \t\r\n");
    const github = words.next() orelse return null;
    const key_type = words.next() orelse return null;
    if (!std.mem.eql(u8, key_type, "ssh-ed25519")) return null;
    const body = words.next() orelse return null;
    const key_start = std.mem.indexOf(u8, text, key_type).?;
    const key_line = text[key_start .. std.mem.indexOfPos(u8, text, key_start, body).? + body.len];
    const name = std.mem.trim(u8, words.rest(), " \t\r\n");
    return .{ .github = if (std.mem.eql(u8, github, "-")) "" else github, .key_line = key_line, .name = name };
}

test "código de entrada: ida e volta, com o nome de duas palavras e sem GitHub" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const code = try entryCode(arena.allocator(), "Carla Souza", "", "ssh-ed25519 AAAAC3Nz carla@pc\n");
    const entry = parseEntry(try std.fmt.allocPrint(arena.allocator(), "oi, segue:\n{s}\n", .{code})).?;
    try std.testing.expectEqualStrings("", entry.github);
    try std.testing.expectEqualStrings("ssh-ed25519 AAAAC3Nz", entry.key_line);
    try std.testing.expectEqualStrings("Carla Souza", entry.name);
}

/// convida `login` como colaborador (pode enviar) do repositório `full_name`; já colaborador também serve
pub fn addCollaborator(memory: std.mem.Allocator, client: *std.http.Client, token: []const u8, full_name: []const u8, login: []const u8) !void {
    const url = try std.fmt.allocPrint(memory, "{s}/repos/{s}/collaborators/{s}", .{ api, full_name, login });
    const reply = try call(memory, client, .PUT, url, token, "{\"permission\":\"push\"}");
    switch (reply.status) {
        .created, .no_content => {},
        .forbidden, .unauthorized => return error.Refused,
        .not_found => return error.NotFound,
        else => return error.BadReply,
    }
}

/// cadastra a chave pública `key_line` como chave de acesso (com escrita) só do repositório `full_name`: quem não tem
/// conta no GitHub baixa e envia por SSH com ela. `error.KeyInUse` se a chave já serve outro repositório
pub fn addDeployKey(memory: std.mem.Allocator, client: *std.http.Client, token: []const u8, full_name: []const u8, title: []const u8, key_line: []const u8) !void {
    const url = try std.fmt.allocPrint(memory, "{s}/repos/{s}/keys", .{ api, full_name });
    var body: std.Io.Writer.Allocating = .init(memory);
    try std.json.Stringify.value(.{ .title = title, .key = key_line, .read_only = false }, .{}, &body.writer);
    const reply = try call(memory, client, .POST, url, token, body.written());
    switch (reply.status) {
        .created => {},
        .unprocessable_entity => return error.KeyInUse,
        .forbidden, .unauthorized => return error.Refused,
        .not_found => return error.NotFound,
        else => return error.BadReply,
    }
}

/// tira `login` dos colaboradores do repositório `full_name` (o convite pendente também sai); quem já não era: tudo bem
pub fn removeCollaborator(memory: std.mem.Allocator, client: *std.http.Client, token: []const u8, full_name: []const u8, login: []const u8) !void {
    const url = try std.fmt.allocPrint(memory, "{s}/repos/{s}/collaborators/{s}", .{ api, full_name, login });
    const reply = try call(memory, client, .DELETE, url, token, null);
    switch (reply.status) {
        .no_content, .not_found => {},
        .forbidden, .unauthorized => return error.Refused,
        else => return error.BadReply,
    }
}

/// tira do repositório `full_name` a chave de acesso igual a `key_line` (a chave do PC de quem saiu); sem ela: tudo bem
pub fn removeDeployKey(memory: std.mem.Allocator, client: *std.http.Client, token: []const u8, full_name: []const u8, key_line: []const u8) !void {
    var wanted = std.mem.tokenizeAny(u8, key_line, " \t\r\n");
    const wanted_type = wanted.next() orelse return;
    const wanted_body = wanted.next() orelse return;
    const url = try std.fmt.allocPrint(memory, "{s}/repos/{s}/keys?per_page=100", .{ api, full_name });
    const reply = try call(memory, client, .GET, url, token, null);
    if (reply.status == .forbidden or reply.status == .unauthorized) return error.Refused;
    if (reply.status != .ok) return error.BadReply;
    const parsed = std.json.parseFromSliceLeaky(std.json.Value, memory, reply.body, .{}) catch return error.BadReply;
    if (parsed != .array) return error.BadReply;
    for (parsed.array.items) |item| {
        if (item != .object) continue;
        const key_text = if (item.object.get("key")) |value| (if (value == .string) value.string else "") else "";
        var words = std.mem.tokenizeAny(u8, key_text, " \t\r\n");
        if (!std.mem.eql(u8, words.next() orelse "", wanted_type) or !std.mem.eql(u8, words.next() orelse "", wanted_body)) continue;
        const id = item.object.get("id") orelse continue;
        if (id != .integer) continue;
        const delete_url = try std.fmt.allocPrint(memory, "{s}/repos/{s}/keys/{d}", .{ api, full_name, id.integer });
        const deleted = try call(memory, client, .DELETE, delete_url, token, null);
        if (deleted.status != .no_content and deleted.status != .not_found) return error.BadReply;
    }
}

/// a chave do servidor do GitHub (a impressão é a publicada em docs.github.com, "GitHub's SSH key fingerprints":
/// SHA256:+DiY3wvvV6TuJJhbpZisF/zLDA0zPMSvHdkr4UvCOqU), para o ssh não aceitar outro no lugar dele
const github_host_key = "github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl\n";

/// o `ssh` que o git usa nos projetos (`core.sshCommand`): só com a chave deste PC, e com a lista de servidores
/// conhecidos do programa (o GitHub já nela)
pub fn sshCommand(memory: std.mem.Allocator, io: std.Io, where: Paths) ![]const u8 {
    const known = try std.fs.path.join(memory, &.{ where.dir, "servidores_ssh" });
    if (std.Io.Dir.cwd().access(io, known, .{})) |_| {} else |_| try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = known, .data = github_host_key });
    const key = try memory.dupe(u8, where.key);
    std.mem.replaceScalar(u8, key, '\\', '/');
    std.mem.replaceScalar(u8, known, '\\', '/');
    return std.fmt.allocPrint(memory, "ssh -i \"{s}\" -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o 'UserKnownHostsFile=\"{s}\"'", .{ key, known });
}

/// o endereço SSH de um projeto do GitHub (`git@github.com:dono/nome.git`), para quem não tem conta lá
pub fn sshAddress(memory: std.mem.Allocator, full_name: []const u8) ![]const u8 {
    return std.fmt.allocPrint(memory, "git@github.com:{s}.git", .{full_name});
}

/// cria o repositório `name` (na conta, ou na organização `organization`), privado ou público, com o tópico da marca
pub fn createRepo(memory: std.mem.Allocator, client: *std.http.Client, token: []const u8, organization: ?[]const u8, name: []const u8, private: bool) !Repo {
    const url = if (organization) |org| try std.fmt.allocPrint(memory, api ++ "/orgs/{s}/repos", .{org}) else api ++ "/user/repos";
    var body: std.Io.Writer.Allocating = .init(memory);
    try std.json.Stringify.value(.{ .name = name, .private = private, .description = repo_description }, .{}, &body.writer);
    const reply = try call(memory, client, .POST, url, token, body.written());
    if (reply.status != .created) return error.Refused;
    const object = try parseObject(memory, reply.body);
    const full_name = textOf(object, "full_name");
    const topics_url = try std.fmt.allocPrint(memory, api ++ "/repos/{s}/topics", .{full_name});
    _ = call(memory, client, .PUT, topics_url, token, "{\"names\":[\"" ++ marker_topic ++ "\"]}") catch {};
    return .{ .full_name = full_name, .name = textOf(object, "name"), .owner = organization orelse "", .clone_url = textOf(object, "clone_url"), .private = private, .pushed_at = "" };
}

/// cadastra a chave do PC como chave de assinatura da conta (já cadastrada: tudo bem)
pub fn addSigningKey(memory: std.mem.Allocator, client: *std.http.Client, token: []const u8, title: []const u8, public_line: []const u8) !void {
    var body: std.Io.Writer.Allocating = .init(memory);
    try std.json.Stringify.value(.{ .title = title, .key = std.mem.trim(u8, public_line, " \r\n") }, .{}, &body.writer);
    const reply = try call(memory, client, .POST, api ++ "/user/ssh_signing_keys", token, body.written());
    if (reply.status != .created and reply.status != .unprocessable_entity) return error.Refused;
}

/// o começo do título com que o programa cadastra uma chave na conta do GitHub, e o título da chave de um navegador
pub const key_title = "AircraftSimulation";
pub const browser_key_title = key_title ++ " (navegador)";

/// uma chave deste programa na conta de quem tem acesso ao repositório; o GitHub garante que ela é da conta `login`
pub const AccountKey = struct { login: []const u8, key_line: []const u8, browser: bool };

/// as contas que podem gravar no repositório `full_name`
pub fn writers(memory: std.mem.Allocator, client: *std.http.Client, token: []const u8, full_name: []const u8) ![]const []const u8 {
    const url = try std.fmt.allocPrint(memory, "{s}/repos/{s}/collaborators?per_page=100", .{ api, full_name });
    const people = try call(memory, client, .GET, url, token, null);
    if (people.status != .ok) return error.Refused;
    return writersOf(memory, people.body);
}

/// as contas convidadas para o repositório `full_name` que ainda não aceitaram
pub fn invited(memory: std.mem.Allocator, client: *std.http.Client, token: []const u8, full_name: []const u8) ![]const []const u8 {
    const url = try std.fmt.allocPrint(memory, "{s}/repos/{s}/invitations?per_page=100", .{ api, full_name });
    const reply = try call(memory, client, .GET, url, token, null);
    if (reply.status != .ok) return error.Refused;
    const value = std.json.parseFromSliceLeaky(std.json.Value, memory, reply.body, .{}) catch return error.BadReply;
    if (value != .array) return error.BadReply;
    var out: std.ArrayList([]const u8) = .empty;
    for (value.array.items) |item| {
        if (item != .object) continue;
        const invitee = item.object.get("invitee") orelse continue;
        if (invitee == .object) try out.append(memory, textOf(invitee.object, "login"));
    }
    return out.items;
}

/// a descrição que `createRepo` dá ao repositório; é por ela que se sabe que um convite é de um projeto daqui
const repo_description = "Projeto do AircraftSimulation";

/// um convite de projeto que a conta recebeu e ainda não respondeu
pub const Invitation = struct { id: u64, full_name: []const u8, inviter: []const u8 };

/// os convites de projetos do AircraftSimulation que esperam a conta de `token`
pub fn invitations(memory: std.mem.Allocator, client: *std.http.Client, token: []const u8) ![]const Invitation {
    const reply = try call(memory, client, .GET, api ++ "/user/repository_invitations?per_page=100", token, null);
    if (reply.status != .ok) return error.Refused;
    return invitationsOf(memory, reply.body);
}

fn invitationsOf(memory: std.mem.Allocator, body: []const u8) ![]const Invitation {
    const value = std.json.parseFromSliceLeaky(std.json.Value, memory, body, .{}) catch return error.BadReply;
    if (value != .array) return error.BadReply;
    var out: std.ArrayList(Invitation) = .empty;
    for (value.array.items) |item| {
        if (item != .object) continue;
        const id = item.object.get("id") orelse continue;
        const repository = item.object.get("repository") orelse continue;
        if (id != .integer or id.integer < 0 or repository != .object) continue;
        if (!std.mem.eql(u8, textOf(repository.object, "description"), repo_description)) continue;
        const inviter = if (item.object.get("inviter")) |who| (if (who == .object) textOf(who.object, "login") else "") else "";
        try out.append(memory, .{ .id = @intCast(id.integer), .full_name = textOf(repository.object, "full_name"), .inviter = inviter });
    }
    return out.items;
}

test "convites: só os de projetos daqui, com quem convidou" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const found = try invitationsOf(arena.allocator(), "[{\"id\":7,\"repository\":{\"full_name\":\"ana/asa\",\"description\":\"Projeto do AircraftSimulation\"},\"inviter\":{\"login\":\"ana\"}},{\"id\":8,\"repository\":{\"full_name\":\"bia/site\",\"description\":null}}]");
    try std.testing.expectEqual(@as(usize, 1), found.len);
    try std.testing.expectEqual(@as(u64, 7), found[0].id);
    try std.testing.expectEqualStrings("ana/asa", found[0].full_name);
    try std.testing.expectEqualStrings("ana", found[0].inviter);
}

/// aceita o convite `id` (de `invitations`)
pub fn acceptInvitation(memory: std.mem.Allocator, client: *std.http.Client, token: []const u8, id: []const u8) !void {
    const url = try std.fmt.allocPrint(memory, "{s}/user/repository_invitations/{s}", .{ api, id });
    const reply = try call(memory, client, .PATCH, url, token, null);
    switch (reply.status) {
        .no_content, .not_modified => {},
        .not_found => return error.NotFound,
        else => return error.Refused,
    }
}

/// o link do convite do projeto `full_name`: abre o site nele. Não leva senha nem chave; quem confere é o GitHub (a
/// conta foi convidada) e o capitão
pub fn inviteLink(buffer: []u8, full_name: []const u8) []const u8 {
    return std.fmt.bufPrint(buffer, "https://vitordallolivo.github.io/AircraftSimulation/#convite={s}", .{full_name}) catch "";
}

/// as chaves do programa cadastradas nas contas `people`
pub fn accountKeys(memory: std.mem.Allocator, client: *std.http.Client, token: []const u8, people: []const []const u8) ![]const AccountKey {
    var out: std.ArrayList(AccountKey) = .empty;
    for (people) |login| {
        const keys_url = try std.fmt.allocPrint(memory, "{s}/users/{s}/ssh_signing_keys?per_page=100", .{ api, login });
        const reply = call(memory, client, .GET, keys_url, token, null) catch continue;
        if (reply.status == .ok) try keysOf(memory, login, reply.body, &out);
    }
    return out.items;
}

/// as contas que podem gravar, da resposta de `/collaborators`
fn writersOf(memory: std.mem.Allocator, body: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    const value = std.json.parseFromSliceLeaky(std.json.Value, memory, body, .{}) catch return error.BadReply;
    if (value != .array) return error.BadReply;
    for (value.array.items) |item| {
        if (item != .object) continue;
        const permissions = item.object.get("permissions") orelse continue;
        if (permissions != .object) continue;
        const push = permissions.object.get("push") orelse continue;
        if (push == .bool and push.bool) try out.append(memory, textOf(item.object, "login"));
    }
    return out.items;
}

/// as chaves do programa da conta `login`, da resposta de `/users/<login>/ssh_signing_keys`, juntadas em `out`
fn keysOf(memory: std.mem.Allocator, login: []const u8, body: []const u8, out: *std.ArrayList(AccountKey)) !void {
    const value = std.json.parseFromSliceLeaky(std.json.Value, memory, body, .{}) catch return;
    if (value != .array) return;
    for (value.array.items) |item| {
        if (item != .object) continue;
        const title = textOf(item.object, "title");
        if (!std.mem.startsWith(u8, title, key_title)) continue;
        var words = std.mem.tokenizeAny(u8, textOf(item.object, "key"), " \t\r\n");
        const kind = words.next() orelse continue;
        const text = words.next() orelse continue;
        if (!std.mem.eql(u8, kind, "ssh-ed25519")) continue;
        try out.append(memory, .{ .login = login, .key_line = try std.fmt.allocPrint(memory, "{s} {s}", .{ kind, text }), .browser = std.mem.eql(u8, title, browser_key_title) });
    }
}

test "chaves da conta: só de quem grava no repositório, e só as deste programa" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const people = try writersOf(memory, "[{\"login\":\"ana\",\"permissions\":{\"push\":true}},{\"login\":\"leitor\",\"permissions\":{\"push\":false}}]");
    try std.testing.expectEqual(@as(usize, 1), people.len);
    var found: std.ArrayList(AccountKey) = .empty;
    try keysOf(memory, people[0], "[{\"key\":\"ssh-ed25519 AAAA\",\"title\":\"AircraftSimulation (navegador)\"},{\"key\":\"ssh-ed25519 BBBB\",\"title\":\"notebook\"},{\"key\":\"ssh-ed25519 CCCC\",\"title\":\"AircraftSimulation (ana)\"}]", &found);
    try std.testing.expectEqual(@as(usize, 2), found.items.len);
    try std.testing.expect(found.items[0].browser and !found.items[1].browser);
    try std.testing.expectEqualStrings("ssh-ed25519 AAAA", found.items[0].key_line);
}

/// `login` já tem acesso ao repositório `full_name`?
pub fn isCollaborator(memory: std.mem.Allocator, client: *std.http.Client, token: []const u8, full_name: []const u8, login: []const u8) bool {
    const url = std.fmt.allocPrint(memory, "{s}/repos/{s}/collaborators/{s}", .{ api, full_name, login }) catch return false;
    const reply = call(memory, client, .GET, url, token, null) catch return false;
    return reply.status == .no_content;
}

/// o "credential helper" do git: para `get` em github.com, devolve a conta e o token do cofre (o token nunca vai
/// para o endereço do remoto); para o resto, nada (o git segue para o próximo helper)
pub fn credentialReply(memory: std.mem.Allocator, io: std.Io, where: Paths, operation: []const u8, request: []const u8) ![]const u8 {
    if (!std.mem.eql(u8, operation, "get")) return "";
    var host: []const u8 = "";
    var lines = std.mem.tokenizeAny(u8, request, "\r\n");
    while (lines.next()) |line| if (std.mem.startsWith(u8, line, "host=")) {
        host = line["host=".len..];
    };
    if (!std.mem.eql(u8, host, "github.com")) return "";
    const token = loadToken(memory, io, where) orelse return "";
    return std.fmt.allocPrint(memory, "username=x-access-token\npassword={s}\n", .{token});
}

test "credencial: só responde para o github.com" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const where: Paths = .{ .dir = "/nao/existe", .key = "", .public = "", .token_file = "/nao/existe/token", .account_file = "" };
    try std.testing.expectEqualStrings("", try credentialReply(arena.allocator(), std.testing.io, where, "get", "protocol=https\nhost=192.168.0.10\n"));
    try std.testing.expectEqualStrings("", try credentialReply(arena.allocator(), std.testing.io, where, "store", "host=github.com\n"));
}
