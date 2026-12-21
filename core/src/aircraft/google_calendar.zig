//! A agenda do Google de quem está no PC: entrar com a própria conta do Google (que não precisa ser a do GitHub),
//! criar a reunião com o link do Meet e os convidados, e ver os horários ocupados. A conta fica só neste PC: o
//! "refresh token" vai para o cofre do sistema (o mesmo do token do GitHub, `team_account`), e os e-mails nunca vão
//! para o repositório do projeto.
//!
//! O login é o dos "aplicativos instalados" do Google (OAuth 2.0 for Mobile & Desktop Apps): o programa abre o
//! navegador na página de consentimento, escuta num endereço do próprio PC (`http://127.0.0.1:<porta>`) a volta com o
//! código e troca o código pelo token, com PKCE (RFC 7636) para ninguém no meio usar o código.
//!
//!     var pkce = Pkce.init(io);
//!     var loopback = try Loopback.open(io);
//!     const url = try authUrl(memory, config.client_id, loopback.redirect(&buffer), &pkce.challenge, &pkce.state);
//!     // abrir `url` no navegador; depois:
//!     const code = try loopback.waitCode(memory, &pkce.state);
//!     const tokens = try exchange(memory, &client, config, code, &pkce.verifier, redirect);
const std = @import("std");

/// o aplicativo do projeto no Google Cloud (tipo "Computador"); fica num arquivo de configuração, nunca no código
pub const Config = struct {
    client_id: []const u8 = "",
    /// o Google chama de segredo, mas num aplicativo instalado ele não é secreto (está dentro do programa)
    client_secret: []const u8 = "",
};

pub const auth_endpoint = "https://accounts.google.com/o/oauth2/v2/auth";
pub const token_endpoint = "https://oauth2.googleapis.com/token";
pub const calendar_api = "https://www.googleapis.com/calendar/v3";
/// criar eventos, ver os horários ocupados, ler a agenda principal (o e-mail e o fuso dela) e criar a agenda da
/// equipe (só as agendas que o programa criou: `calendar.app.created`)
pub const scopes = "https://www.googleapis.com/auth/calendar.events https://www.googleapis.com/auth/calendar.freebusy https://www.googleapis.com/auth/calendar.calendarlist.readonly https://www.googleapis.com/auth/calendar.app.created";

/// `NeedsLogin`: a conta entrou antes da permissão nova (agenda da equipe) e tem que entrar de novo
pub const Error = error{ Refused, BadReply, Canceled, NoCode, NeedsLogin };

const base64url = std.base64.url_safe_no_pad;

/// o par do PKCE e o `state` contra quem forja a volta (RFC 7636: verificador de 43 caracteres, desafio S256)
pub const Pkce = struct {
    verifier: [43]u8,
    challenge: [43]u8,
    state: [22]u8,

    pub fn init(io: std.Io) Pkce {
        var random: [32 + 16]u8 = undefined;
        io.random(&random);
        return fromRandom(random);
    }

    fn fromRandom(random: [48]u8) Pkce {
        var pkce: Pkce = undefined;
        _ = base64url.Encoder.encode(&pkce.verifier, random[0..32]);
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(&pkce.verifier, &digest, .{});
        _ = base64url.Encoder.encode(&pkce.challenge, &digest);
        _ = base64url.Encoder.encode(&pkce.state, random[32..48]);
        return pkce;
    }
};

test "PKCE do exemplo da RFC 7636 (apêndice B)" {
    // o verificador do apêndice B e o desafio que a RFC dá para ele
    const verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk";
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(verifier, &digest, .{});
    var challenge: [43]u8 = undefined;
    _ = base64url.Encoder.encode(&challenge, &digest);
    try std.testing.expectEqualStrings("E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM", &challenge);
    const pkce = Pkce.fromRandom([_]u8{7} ** 48);
    try std.testing.expectEqual(@as(usize, 43), pkce.verifier.len);
}

/// `text` com os caracteres reservados em %XX (para a URL e o corpo em formulário)
fn percent(writer: *std.Io.Writer, text: []const u8) !void {
    for (text) |char| {
        if (std.ascii.isAlphanumeric(char) or char == '-' or char == '_' or char == '.' or char == '~') {
            try writer.writeByte(char);
        } else try writer.print("%{X:0>2}", .{char});
    }
}

/// a página de consentimento do Google, que volta para `redirect` com o código
pub fn authUrl(memory: std.mem.Allocator, client_id: []const u8, redirect: []const u8, challenge: []const u8, state: []const u8) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(memory);
    const writer = &out.writer;
    try writer.writeAll(auth_endpoint ++ "?response_type=code&client_id=");
    try percent(writer, client_id);
    try writer.writeAll("&redirect_uri=");
    try percent(writer, redirect);
    try writer.writeAll("&scope=");
    try percent(writer, scopes);
    try writer.writeAll("&code_challenge_method=S256&code_challenge=");
    try writer.writeAll(challenge);
    try writer.writeAll("&state=");
    try writer.writeAll(state);
    // "offline" dá o refresh token (não precisa entrar de novo); "consent" garante que ele venha
    try writer.writeAll("&access_type=offline&prompt=consent");
    return out.written();
}

/// o código da primeira linha do pedido que o navegador fez ao PC (`GET /?state=...&code=... HTTP/1.1`)
pub fn parseCallback(request_line: []const u8, expected_state: []const u8) Error![]const u8 {
    const start = std.mem.indexOfScalar(u8, request_line, '?') orelse return error.NoCode;
    const end = std.mem.indexOfScalarPos(u8, request_line, start, ' ') orelse request_line.len;
    var code: ?[]const u8 = null;
    var state_ok = false;
    var pairs = std.mem.splitScalar(u8, request_line[start + 1 .. end], '&');
    while (pairs.next()) |pair| {
        const equals = std.mem.indexOfScalar(u8, pair, '=') orelse continue;
        const name = pair[0..equals];
        const value = pair[equals + 1 ..];
        if (std.mem.eql(u8, name, "error")) return error.Refused;
        if (std.mem.eql(u8, name, "code")) code = value;
        if (std.mem.eql(u8, name, "state")) state_ok = std.mem.eql(u8, value, expected_state);
    }
    if (!state_ok) return error.Refused;
    return code orelse error.NoCode;
}

test "a volta do Google para o PC" {
    try std.testing.expectEqualStrings("4/0Ab_xyz", try parseCallback("GET /?state=abc&code=4/0Ab_xyz&scope=x HTTP/1.1", "abc"));
    try std.testing.expectError(error.Refused, parseCallback("GET /?state=abc&error=access_denied HTTP/1.1", "abc"));
    try std.testing.expectError(error.Refused, parseCallback("GET /?state=outro&code=1 HTTP/1.1", "abc"));
    try std.testing.expectError(error.NoCode, parseCallback("GET /favicon.ico HTTP/1.1", "abc"));
}

/// o endereço do próprio PC que recebe a volta do navegador (uma porta livre escolhida pelo sistema)
pub const Loopback = struct {
    io: std.Io,
    server: std.Io.net.Server,
    port: u16,
    canceled: std.atomic.Value(bool) = .init(false),

    pub fn open(io: std.Io) !Loopback {
        const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        const server = try address.listen(io, .{});
        return .{ .io = io, .server = server, .port = server.socket.address.getPort() };
    }

    /// `http://127.0.0.1:<porta>`
    pub fn redirect(loopback: *const Loopback, buffer: []u8) []const u8 {
        return std.fmt.bufPrint(buffer, "http://127.0.0.1:{d}", .{loopback.port}) catch "";
    }

    /// espera o navegador voltar com o código (ignora o que não é a volta, como o favicon) e responde a página que
    /// diz para voltar ao programa
    pub fn waitCode(loopback: *Loopback, memory: std.mem.Allocator, expected_state: []const u8) ![]const u8 {
        while (true) {
            const stream = try loopback.server.accept(loopback.io);
            defer stream.close(loopback.io);
            if (loopback.canceled.load(.acquire)) return error.Canceled;
            var read_buffer: [4096]u8 = undefined;
            var reader = stream.reader(loopback.io, &read_buffer);
            const line = reader.interface.takeDelimiterExclusive('\n') catch continue;
            const answer = parseCallback(std.mem.trimEnd(u8, line, "\r"), expected_state);
            var write_buffer: [1024]u8 = undefined;
            var writer = stream.writer(loopback.io, &write_buffer);
            const page = if (answer) |_|
                "<!doctype html><meta charset=utf-8><title>AircraftSimulation</title><p style='font:18px sans-serif;margin:3em'>Pronto: pode fechar esta aba e voltar ao AircraftSimulation."
            else |_|
                "<!doctype html><meta charset=utf-8><title>AircraftSimulation</title><p style='font:18px sans-serif;margin:3em'>O Google não deu o acesso. Volte ao AircraftSimulation e tente de novo.";
            writer.interface.print("HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ page.len, page }) catch {};
            writer.interface.flush() catch {};
            const code = answer catch |err| {
                if (err == error.NoCode) continue; // o favicon ou outro pedido do navegador
                return err;
            };
            return memory.dupe(u8, code);
        }
    }

    /// desiste de esperar (o botão Cancelar): acorda a espera com uma conexão a si mesmo
    pub fn cancel(loopback: *Loopback) void {
        loopback.canceled.store(true, .release);
        const self_address: std.Io.net.IpAddress = .{ .ip4 = .loopback(loopback.port) };
        if (self_address.connect(loopback.io, .{ .mode = .stream })) |wake| wake.close(loopback.io) else |_| {}
    }

    pub fn close(loopback: *Loopback) void {
        loopback.server.deinit(loopback.io);
    }
};

/// os tokens que o Google devolve
pub const Tokens = struct { access: []const u8, refresh: []const u8 };

fn post(memory: std.mem.Allocator, client: *std.http.Client, url: []const u8, content_type: []const u8, token: ?[]const u8, body: []const u8) !struct { status: std.http.Status, body: []const u8 } {
    var out: std.Io.Writer.Allocating = .init(memory);
    const authorization = if (token) |value| try std.fmt.allocPrint(memory, "Bearer {s}", .{value}) else null;
    const result = try client.fetch(.{
        .location = .{ .url = url },
        .method = .POST,
        .payload = body,
        .response_writer = &out.writer,
        .headers = .{
            .authorization = if (authorization) |value| .{ .override = value } else .default,
            .user_agent = .{ .override = "AircraftSimulation" },
            .content_type = .{ .override = content_type },
            .accept_encoding = .{ .override = "identity" },
        },
    });
    return .{ .status = result.status, .body = out.written() };
}

/// PATCH ou DELETE com o token (o corpo vazio no DELETE)
fn send(memory: std.mem.Allocator, client: *std.http.Client, method: std.http.Method, url: []const u8, token: []const u8, body: ?[]const u8) !struct { status: std.http.Status, body: []const u8 } {
    var out: std.Io.Writer.Allocating = .init(memory);
    const authorization = try std.fmt.allocPrint(memory, "Bearer {s}", .{token});
    const result = try client.fetch(.{
        .location = .{ .url = url },
        .method = method,
        .payload = body,
        .response_writer = &out.writer,
        .headers = .{
            .authorization = .{ .override = authorization },
            .user_agent = .{ .override = "AircraftSimulation" },
            .content_type = .{ .override = "application/json" },
            .accept_encoding = .{ .override = "identity" },
        },
    });
    return .{ .status = result.status, .body = out.written() };
}

fn get(memory: std.mem.Allocator, client: *std.http.Client, url: []const u8, token: []const u8) !struct { status: std.http.Status, body: []const u8 } {
    var out: std.Io.Writer.Allocating = .init(memory);
    const authorization = try std.fmt.allocPrint(memory, "Bearer {s}", .{token});
    const result = try client.fetch(.{
        .location = .{ .url = url },
        .response_writer = &out.writer,
        .headers = .{
            .authorization = .{ .override = authorization },
            .user_agent = .{ .override = "AircraftSimulation" },
            .accept_encoding = .{ .override = "identity" },
        },
    });
    return .{ .status = result.status, .body = out.written() };
}

fn textOf(object: std.json.ObjectMap, name: []const u8) []const u8 {
    const value = object.get(name) orelse return "";
    return if (value == .string) value.string else "";
}

fn objectOf(memory: std.mem.Allocator, text: []const u8) !std.json.ObjectMap {
    const value = std.json.parseFromSliceLeaky(std.json.Value, memory, text, .{}) catch return error.BadReply;
    return if (value == .object) value.object else error.BadReply;
}

/// o corpo em formulário (`nome=valor&...`)
fn formBody(memory: std.mem.Allocator, pairs: []const [2][]const u8) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(memory);
    for (pairs, 0..) |pair, index| {
        if (index > 0) try out.writer.writeByte('&');
        try out.writer.writeAll(pair[0]);
        try out.writer.writeByte('=');
        try percent(&out.writer, pair[1]);
    }
    return out.written();
}

/// troca o código da volta pelos tokens
pub fn exchange(memory: std.mem.Allocator, client: *std.http.Client, config: Config, code: []const u8, verifier: []const u8, redirect_uri: []const u8) !Tokens {
    const body = try formBody(memory, &.{
        .{ "grant_type", "authorization_code" },  .{ "code", code },
        .{ "client_id", config.client_id },       .{ "client_secret", config.client_secret },
        .{ "redirect_uri", redirect_uri },        .{ "code_verifier", verifier },
    });
    const reply = try post(memory, client, token_endpoint, "application/x-www-form-urlencoded", null, body);
    if (reply.status != .ok) return error.Refused;
    const object = try objectOf(memory, reply.body);
    const access = textOf(object, "access_token");
    if (access.len == 0) return error.BadReply;
    return .{ .access = access, .refresh = textOf(object, "refresh_token") };
}

/// um token de acesso novo a partir do refresh token guardado
pub fn refresh(memory: std.mem.Allocator, client: *std.http.Client, config: Config, refresh_token: []const u8) ![]const u8 {
    const body = try formBody(memory, &.{
        .{ "grant_type", "refresh_token" },
        .{ "refresh_token", refresh_token },
        .{ "client_id", config.client_id },
        .{ "client_secret", config.client_secret },
    });
    const reply = try post(memory, client, token_endpoint, "application/x-www-form-urlencoded", null, body);
    if (reply.status != .ok) return error.Refused;
    const access = textOf(try objectOf(memory, reply.body), "access_token");
    return if (access.len > 0) access else error.BadReply;
}

/// a agenda principal: o e-mail da conta e o fuso dela
pub const Primary = struct { email: []const u8, time_zone: []const u8 };

pub fn primary(memory: std.mem.Allocator, client: *std.http.Client, access: []const u8) !Primary {
    const reply = try get(memory, client, calendar_api ++ "/users/me/calendarList/primary", access);
    if (reply.status != .ok) return error.Refused;
    const object = try objectOf(memory, reply.body);
    return .{ .email = textOf(object, "id"), .time_zone = textOf(object, "timeZone") };
}

/// uma reunião para a agenda: início e fim na hora local (`AAAA-MM-DDTHH:MM:00`) do fuso `time_zone`
pub const Event = struct {
    title: []const u8,
    description: []const u8 = "",
    start: []const u8,
    end: []const u8,
    time_zone: []const u8,
    guests: []const []const u8 = &.{},
    /// um texto único por reunião: o Google cria o Meet uma vez só para ele
    request_id: []const u8,
};

/// o corpo JSON do evento, com o pedido do Meet
pub fn eventJson(memory: std.mem.Allocator, event: Event) ![]const u8 {
    const Attendee = struct { email: []const u8 };
    const attendees = try memory.alloc(Attendee, event.guests.len);
    for (event.guests, attendees) |guest, *attendee| attendee.* = .{ .email = guest };
    var out: std.Io.Writer.Allocating = .init(memory);
    try std.json.Stringify.value(.{
        .summary = event.title,
        .description = event.description,
        .start = .{ .dateTime = event.start, .timeZone = event.time_zone },
        .end = .{ .dateTime = event.end, .timeZone = event.time_zone },
        .attendees = attendees,
        .conferenceData = .{ .createRequest = .{ .requestId = event.request_id, .conferenceSolutionKey = .{ .type = "hangoutsMeet" } } },
    }, .{}, &out.writer);
    return out.written();
}

test "o evento leva os convidados e o pedido do Meet" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const json = try eventJson(arena.allocator(), .{ .title = "Revisão", .start = "2026-12-22T14:00:00", .end = "2026-12-22T15:00:00", .time_zone = "America/Sao_Paulo", .guests = &.{ "a@x.com", "b@y.com" }, .request_id = "r1" });
    const value = try std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), json, .{});
    try std.testing.expectEqualStrings("Revisão", value.object.get("summary").?.string);
    try std.testing.expectEqual(@as(usize, 2), value.object.get("attendees").?.array.items.len);
    try std.testing.expectEqualStrings("hangoutsMeet", value.object.get("conferenceData").?.object.get("createRequest").?.object.get("conferenceSolutionKey").?.object.get("type").?.string);
}

/// o que a agenda devolveu do evento criado: o id dele, a página e o link do Meet
pub const Created = struct { id: []const u8, page: []const u8, meet: []const u8 };

/// `/calendars/<agenda>` com o id da agenda escapado (`primary` ou `...@group.calendar.google.com`)
fn calendarUrl(memory: std.mem.Allocator, calendar: []const u8, rest: []const u8) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(memory);
    try out.writer.writeAll(calendar_api ++ "/calendars/");
    try percent(&out.writer, if (calendar.len > 0) calendar else "primary");
    try out.writer.writeAll(rest);
    return out.written();
}

/// cria a reunião na agenda `calendar` (vazio: a principal), com o Meet, e manda o convite aos convidados
pub fn createEvent(memory: std.mem.Allocator, client: *std.http.Client, access: []const u8, calendar: []const u8, event: Event) !Created {
    const body = try eventJson(memory, event);
    const url = try calendarUrl(memory, calendar, "/events?conferenceDataVersion=1&sendUpdates=all");
    const reply = try post(memory, client, url, "application/json", access, body);
    if (reply.status == .forbidden) return error.NeedsLogin;
    if (reply.status != .ok) return error.Refused;
    const object = try objectOf(memory, reply.body);
    return .{ .id = textOf(object, "id"), .page = textOf(object, "htmlLink"), .meet = textOf(object, "hangoutLink") };
}

/// muda título, hora e convidados da reunião `event_id` (o Meet fica o mesmo) e avisa os convidados
pub fn updateEvent(memory: std.mem.Allocator, client: *std.http.Client, access: []const u8, calendar: []const u8, event_id: []const u8, event: Event) !void {
    const Attendee = struct { email: []const u8 };
    const attendees = try memory.alloc(Attendee, event.guests.len);
    for (event.guests, attendees) |guest, *attendee| attendee.* = .{ .email = guest };
    var body: std.Io.Writer.Allocating = .init(memory);
    try std.json.Stringify.value(.{
        .summary = event.title,
        .description = event.description,
        .start = .{ .dateTime = event.start, .timeZone = event.time_zone },
        .end = .{ .dateTime = event.end, .timeZone = event.time_zone },
        .attendees = attendees,
    }, .{}, &body.writer);
    var rest: std.Io.Writer.Allocating = .init(memory);
    try rest.writer.writeAll("/events/");
    try percent(&rest.writer, event_id);
    try rest.writer.writeAll("?sendUpdates=all");
    const reply = try send(memory, client, .PATCH, try calendarUrl(memory, calendar, rest.written()), access, body.written());
    if (reply.status == .forbidden) return error.NeedsLogin;
    if (reply.status != .ok) return error.Refused;
}

/// apaga a reunião `event_id` e avisa os convidados (já apagada no Google: segue sem erro)
pub fn deleteEvent(memory: std.mem.Allocator, client: *std.http.Client, access: []const u8, calendar: []const u8, event_id: []const u8) !void {
    var rest: std.Io.Writer.Allocating = .init(memory);
    try rest.writer.writeAll("/events/");
    try percent(&rest.writer, event_id);
    try rest.writer.writeAll("?sendUpdates=all");
    const reply = try send(memory, client, .DELETE, try calendarUrl(memory, calendar, rest.written()), access, null);
    switch (reply.status) {
        .ok, .no_content, .gone, .not_found => {},
        .forbidden => return error.NeedsLogin,
        else => return error.Refused,
    }
}

/// cria uma agenda nova (a da equipe) com o nome `title` no fuso `time_zone`; devolve o id dela
pub fn createCalendar(memory: std.mem.Allocator, client: *std.http.Client, access: []const u8, title: []const u8, time_zone: []const u8) ![]const u8 {
    var body: std.Io.Writer.Allocating = .init(memory);
    try std.json.Stringify.value(.{ .summary = title, .timeZone = time_zone }, .{}, &body.writer);
    const reply = try post(memory, client, calendar_api ++ "/calendars", "application/json", access, body.written());
    if (reply.status == .forbidden) return error.NeedsLogin;
    if (reply.status != .ok) return error.Refused;
    const id = textOf(try objectOf(memory, reply.body), "id");
    return if (id.len > 0) try memory.dupe(u8, id) else error.BadReply;
}

/// quem recebe a agenda: uma pessoa ou um grupo de e-mail
pub const Sharee = enum { user, group };

/// o corpo da regra de acesso: `email` pode ver e mudar os eventos da agenda
pub fn shareJson(memory: std.mem.Allocator, email: []const u8, kind: Sharee) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(memory);
    try std.json.Stringify.value(.{ .role = "writer", .scope = .{ .type = @tagName(kind), .value = email } }, .{}, &out.writer);
    return out.written();
}

test "a regra de acesso dá escrita à pessoa" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const json = try shareJson(arena.allocator(), "a@x.com", .group);
    try std.testing.expectEqualStrings("{\"role\":\"writer\",\"scope\":{\"type\":\"group\",\"value\":\"a@x.com\"}}", json);
}

/// dá a `email` acesso de escrita à agenda `calendar` (o Google avisa a pessoa por e-mail)
pub fn share(memory: std.mem.Allocator, client: *std.http.Client, access: []const u8, calendar: []const u8, email: []const u8, kind: Sharee) !void {
    const url = try calendarUrl(memory, calendar, "/acl?sendNotifications=true");
    const reply = try post(memory, client, url, "application/json", access, try shareJson(memory, email, kind));
    if (reply.status == .forbidden) return error.NeedsLogin;
    if (reply.status != .ok) return error.Refused;
}

/// um intervalo ocupado, em minutos desde 1970 (UTC)
pub const Busy = struct { from: i64, to: i64 };

/// os minutos desde 1970 de `AAAA-MM-DDTHH:MM:SSZ` (o formato que o Google devolve no freeBusy)
pub fn minutesOf(text: []const u8) ?i64 {
    if (text.len < 16) return null;
    const year = std.fmt.parseInt(i64, text[0..4], 10) catch return null;
    const month = std.fmt.parseInt(i64, text[5..7], 10) catch return null;
    const day = std.fmt.parseInt(i64, text[8..10], 10) catch return null;
    const hour = std.fmt.parseInt(i64, text[11..13], 10) catch return null;
    const minute = std.fmt.parseInt(i64, text[14..16], 10) catch return null;
    const shifted_year = if (month <= 2) year - 1 else year;
    const era = @divFloor(shifted_year, 400);
    const year_of_era = shifted_year - era * 400;
    const shifted_month = if (month > 2) month - 3 else month + 9;
    const day_of_year = @divFloor(153 * shifted_month + 2, 5) + day - 1;
    const days = era * 146097 + year_of_era * 365 + @divFloor(year_of_era, 4) - @divFloor(year_of_era, 100) + day_of_year - 719468;
    return days * 1440 + hour * 60 + minute;
}

/// os horários ocupados de várias agendas juntos, e as que o Google não mostrou (não compartilhadas com quem pergunta)
pub const BusyAnswer = struct { taken: []const Busy, hidden: []const []const u8 };

/// os horários ocupados das agendas `ids` ("primary" é a de quem entrou; as outras, pelo e-mail) entre `from` e `to`
/// (`AAAA-MM-DDTHH:MM:SSZ`). Com `time_zone`, o Google devolve as horas nesse fuso, e os minutos saem na hora local
pub fn busy(memory: std.mem.Allocator, client: *std.http.Client, access: []const u8, ids: []const []const u8, from: []const u8, to: []const u8, time_zone: []const u8) !BusyAnswer {
    const Item = struct { id: []const u8 };
    const items = try memory.alloc(Item, ids.len);
    for (ids, items) |id, *item| item.* = .{ .id = id };
    var body: std.Io.Writer.Allocating = .init(memory);
    try std.json.Stringify.value(.{ .timeMin = from, .timeMax = to, .timeZone = time_zone, .items = items }, .{}, &body.writer);
    const reply = try post(memory, client, calendar_api ++ "/freeBusy", "application/json", access, body.written());
    if (reply.status != .ok) return error.Refused;
    return parseBusy(memory, reply.body);
}

fn parseBusy(memory: std.mem.Allocator, body: []const u8) !BusyAnswer {
    const object = try objectOf(memory, body);
    var taken: std.ArrayList(Busy) = .empty;
    var hidden: std.ArrayList([]const u8) = .empty;
    const calendars = object.get("calendars") orelse return .{ .taken = taken.items, .hidden = hidden.items };
    if (calendars != .object) return error.BadReply;
    var entries = calendars.object.iterator();
    while (entries.next()) |entry| {
        const calendar = entry.value_ptr.*;
        if (calendar != .object) continue;
        if (calendar.object.get("errors") != null) {
            try hidden.append(memory, entry.key_ptr.*);
            continue;
        }
        const list = calendar.object.get("busy") orelse continue;
        if (list != .array) continue;
        for (list.array.items) |item| if (item == .object) {
            const start = minutesOf(textOf(item.object, "start")) orelse continue;
            const end = minutesOf(textOf(item.object, "end")) orelse continue;
            try taken.append(memory, .{ .from = start, .to = end });
        };
    }
    return .{ .taken = taken.items, .hidden = hidden.items };
}

test "ocupados de duas agendas e uma que não está visível" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const answer = try parseBusy(arena.allocator(),
        \\{"calendars":{"primary":{"busy":[{"start":"2026-12-22T09:00:00-03:00","end":"2026-12-22T10:00:00-03:00"}]},
        \\"ana@x.com":{"busy":[{"start":"2026-12-22T14:00:00-03:00","end":"2026-12-22T15:00:00-03:00"}]},
        \\"bruno@y.com":{"errors":[{"domain":"global","reason":"notFound"}],"busy":[]}}}
    );
    try std.testing.expectEqual(@as(usize, 2), answer.taken.len);
    try std.testing.expectEqual(@as(usize, 1), answer.hidden.len);
    try std.testing.expectEqualStrings("bruno@y.com", answer.hidden[0]);
    // a hora sai como está no texto (a local, com o fuso pedido)
    try std.testing.expectEqual(@as(i64, 9 * 60), @mod(answer.taken[0].from, 1440));
}

/// os começos livres (minutos) de `duration` minutos dentro de [`window_from`, `window_to`), de `step` em `step`,
/// que não encostam em nenhum ocupado
pub fn freeStarts(memory: std.mem.Allocator, taken: []const Busy, window_from: i64, window_to: i64, duration: i64, step: i64) ![]const i64 {
    var out: std.ArrayList(i64) = .empty;
    var start = window_from;
    while (start + duration <= window_to) : (start += step) {
        const end = start + duration;
        for (taken) |interval| {
            if (start < interval.to and end > interval.from) break;
        } else try out.append(memory, start);
    }
    return out.items;
}

test "horários livres entre os ocupados" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const day = minutesOf("2026-12-22T00:00:00Z").?;
    try std.testing.expectEqual(minutesOf("2026-12-22T14:30:00Z").? - day, 14 * 60 + 30);
    // ocupado das 9h às 10h30 e das 13h às 14h; janela das 8h às 15h, reunião de 1 h, de meia em meia hora
    const taken = [_]Busy{ .{ .from = day + 9 * 60, .to = day + 10 * 60 + 30 }, .{ .from = day + 13 * 60, .to = day + 14 * 60 } };
    const starts = try freeStarts(arena.allocator(), &taken, day + 8 * 60, day + 15 * 60, 60, 30);
    const expected = [_]i64{ 8 * 60, 10 * 60 + 30, 11 * 60, 11 * 60 + 30, 12 * 60, 14 * 60 };
    try std.testing.expectEqual(expected.len, starts.len);
    for (expected, starts) |want, got| try std.testing.expectEqual(day + want, got);
}
