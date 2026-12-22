//! O que a equipe planeja e quem ela é: o cronograma (`gestao/cronograma.zon`: tarefas por área e pessoa, reuniões
//! e prazos), a equipe (`gestao/equipe.zon`: membros, áreas, papel e o grupo de e-mail) e as rodadas do aeroopt
//! (os `otimizacao_*.csv` que ele grava), lidos para as abas Cronograma, Equipe e Otimização. Só lê e grava esses
//! arquivos: quem versiona é a interface `aircraft.versioning`.
//!
//!     const plan = try team_plan.readSchedule(memory, io, pasta);
//!     const day = team_plan.dayOf("2027-01-15"); // dias desde 1970-01-01
const std = @import("std");

/// o cronograma, a equipe e as rodadas ficam nesta pasta do projeto
pub const folder = "gestao";
pub const schedule_path = "gestao/cronograma.zon";
pub const team_path = "gestao/equipe.zon";
pub const stories_path = "gestao/historias.zon";
/// as rodadas do aeroopt que a equipe guarda no projeto
pub const runs_folder = "aeroopt";

/// uma tarefa do cronograma; datas em `AAAA-MM-DD`, `feito` vazio enquanto não acabou
pub const Task = struct {
    area: []const u8 = "",
    pessoa: []const u8 = "",
    nome: []const u8 = "",
    inicio: []const u8 = "",
    fim: []const u8 = "",
    feito: []const u8 = "",
};

/// uma reunião (`AAAA-MM-DD HH:MM`) com as áreas que ela trata
pub const Meeting = struct {
    titulo: []const u8 = "",
    quando: []const u8 = "",
    areas: []const []const u8 = &.{},
    /// o link do Meet, quando a reunião foi criada na agenda do Google de alguém da equipe
    meet: []const u8 = "",
    /// reunião geral: chama a equipe inteira (sem olhar as áreas)
    geral: bool = false,
    /// o evento no Google (para mudar ou apagar junto) e a agenda dele (vazio: a principal de quem criou)
    evento: []const u8 = "",
    agenda: []const u8 = "",
};

/// um prazo (o da competição, o do relatório)
pub const Deadline = struct {
    nome: []const u8 = "",
    data: []const u8 = "",
};

/// o arquivo `gestao/cronograma.zon`
pub const Schedule = struct {
    tarefas: []const Task = &.{},
    reunioes: []const Meeting = &.{},
    prazos: []const Deadline = &.{},
};

/// um membro da equipe; `chave` é a linha pública dele em `.aircraftsim/assinantes` (vazia: ainda não mandou)
pub const Member = struct {
    nome: []const u8 = "",
    github: []const u8 = "",
    email: []const u8 = "",
    areas: []const []const u8 = &.{},
    papel: []const u8 = "",
};

/// o arquivo `gestao/equipe.zon`
pub const Team = struct {
    grupo_email: []const u8 = "",
    /// a agenda da equipe no Google (o id dela), compartilhada com os membros
    agenda_google: []const u8 = "",
    membros: []const Member = &.{},
    /// os times da organização do GitHub que participam do projeto
    times: []const GithubTeam = &.{},
};

/// um time da organização do GitHub ligado ao projeto: quem está nele entra na equipe com estas áreas
pub const GithubTeam = struct {
    /// o nome curto do time no GitHub (o do endereço)
    time: []const u8 = "",
    areas: []const []const u8 = &.{},
    /// quem o capitão tirou da equipe, e por isso não volta sozinho
    fora: []const []const u8 = &.{},
};

/// em que coluna do quadro a história está
pub const StoryState = enum { a_fazer, fazendo, revisao, feito };

/// uma história do quadro (o que a equipe quer pronto, de quem é e de que área); datas em `AAAA-MM-DD`
pub const Story = struct {
    /// `H-1`, `H-2`… (o número não se repete no projeto)
    id: []const u8 = "",
    titulo: []const u8 = "",
    descricao: []const u8 = "",
    area: []const u8 = "",
    pessoa: []const u8 = "",
    estado: StoryState = .a_fazer,
    pontos: u32 = 1,
    prazo: []const u8 = "",
    /// a sprint da história (o nome); vazio: fica no backlog
    sprint: []const u8 = "",
    /// a área cuja entrega fecha a história (vazio: nenhuma)
    entrega: []const u8 = "",
};

/// um ciclo de trabalho, do início ao fim
pub const Sprint = struct {
    nome: []const u8 = "",
    inicio: []const u8 = "",
    fim: []const u8 = "",
};

/// o arquivo `gestao/historias.zon`
pub const Stories = struct {
    sprints: []const Sprint = &.{},
    historias: []const Story = &.{},
};

/// as histórias do projeto em `root` (vazio sem o arquivo)
pub fn readStories(memory: std.mem.Allocator, io: std.Io, root: []const u8) !Stories {
    return readOptional(Stories, memory, io, root, stories_path);
}

/// grava as histórias do projeto em `root`
pub fn writeStories(memory: std.mem.Allocator, io: std.Io, root: []const u8, stories: Stories) !void {
    return writeZon(memory, io, root, stories_path, stories);
}

/// lê um ZON opcional da pasta `root` (sem o arquivo: o valor padrão)
fn readOptional(comptime T: type, memory: std.mem.Allocator, io: std.Io, root: []const u8, path: []const u8) !T {
    const full = try std.fs.path.join(memory, &.{ root, path });
    const text = std.Io.Dir.cwd().readFileAlloc(io, full, memory, .limited(1 << 20)) catch |err| switch (err) {
        error.FileNotFound => return .{},
        else => return err,
    };
    const source = try memory.dupeZ(u8, text);
    @setEvalBranchQuota(100_000);
    return std.zon.parse.fromSliceAlloc(T, memory, source, null, .{ .ignore_unknown_fields = true });
}

/// grava `value` em ZON no arquivo `path` da pasta `root` (cria a pasta `gestao/`)
fn writeZon(memory: std.mem.Allocator, io: std.Io, root: []const u8, path: []const u8, value: anytype) !void {
    var out: std.Io.Writer.Allocating = .init(memory);
    try std.zon.stringify.serialize(value, .{}, &out.writer);
    try out.writer.writeByte('\n');
    const full = try std.fs.path.join(memory, &.{ root, path });
    if (std.fs.path.dirname(full)) |parent| try std.Io.Dir.cwd().createDirPath(io, parent);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = full, .data = out.written() });
}

/// o cronograma do projeto em `root` (vazio sem o arquivo)
pub fn readSchedule(memory: std.mem.Allocator, io: std.Io, root: []const u8) !Schedule {
    return readOptional(Schedule, memory, io, root, schedule_path);
}

/// grava o cronograma do projeto em `root`
pub fn writeSchedule(memory: std.mem.Allocator, io: std.Io, root: []const u8, schedule: Schedule) !void {
    return writeZon(memory, io, root, schedule_path, schedule);
}

/// a equipe do projeto em `root` (vazia sem o arquivo)
pub fn readTeam(memory: std.mem.Allocator, io: std.Io, root: []const u8) !Team {
    return readOptional(Team, memory, io, root, team_path);
}

/// grava a equipe do projeto em `root`
pub fn writeTeam(memory: std.mem.Allocator, io: std.Io, root: []const u8, team: Team) !void {
    return writeZon(memory, io, root, team_path, team);
}

/// o e-mail de uma pessoa da equipe, guardado só neste PC
pub const Contact = struct {
    nome: []const u8 = "",
    email: []const u8 = "",
};

/// os e-mails da equipe neste PC (`<pasta de configuração>/contatos/<projeto>.zon`): nunca vão para o repositório
/// nem para o GitHub
pub const Contacts = struct {
    grupo_email: []const u8 = "",
    emails: []const Contact = &.{},
};

/// o arquivo dos contatos do projeto `project_name`, dentro da pasta de configuração
pub fn contactsPath(memory: std.mem.Allocator, project_name: []const u8) ![]const u8 {
    var slug: std.ArrayList(u8) = .empty;
    for (project_name) |char| try slug.append(memory, if (std.ascii.isAlphanumeric(char)) std.ascii.toLower(char) else '_');
    if (slug.items.len == 0) try slug.appendSlice(memory, "projeto");
    return std.fmt.allocPrint(memory, "contatos/{s}.zon", .{slug.items});
}

/// os contatos do projeto neste PC (vazios sem o arquivo)
pub fn readContacts(memory: std.mem.Allocator, io: std.Io, config_dir: []const u8, project_name: []const u8) !Contacts {
    return readOptional(Contacts, memory, io, config_dir, try contactsPath(memory, project_name));
}

/// grava os contatos do projeto neste PC
pub fn writeContacts(memory: std.mem.Allocator, io: std.Io, config_dir: []const u8, project_name: []const u8, contacts: Contacts) !void {
    return writeZon(memory, io, config_dir, try contactsPath(memory, project_name), contacts);
}

/// o e-mail de `name`: o deste PC; sem ele, o que um arquivo antigo da equipe ainda tiver
pub fn emailOf(contacts: Contacts, team: Team, name: []const u8) []const u8 {
    for (contacts.emails) |contact| if (std.ascii.eqlIgnoreCase(contact.nome, name) and contact.email.len > 0) return contact.email;
    for (team.membros) |member| if (std.ascii.eqlIgnoreCase(member.nome, name)) return member.email;
    return "";
}

/// os contatos com o e-mail de `name` trocado por `email` (ou acrescentado)
pub fn withEmail(memory: std.mem.Allocator, contacts: Contacts, name: []const u8, email: []const u8) !Contacts {
    var list: std.ArrayList(Contact) = .empty;
    var found = false;
    for (contacts.emails) |contact| {
        if (std.ascii.eqlIgnoreCase(contact.nome, name)) {
            found = true;
            if (email.len > 0) try list.append(memory, .{ .nome = contact.nome, .email = email });
        } else try list.append(memory, contact);
    }
    if (!found and email.len > 0) try list.append(memory, .{ .nome = name, .email = email });
    return .{ .grupo_email = contacts.grupo_email, .emails = list.items };
}

test "os e-mails ficam no PC e o antigo do repositório só vale sem o daqui" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const team: Team = .{ .membros = &.{ .{ .nome = "Ana", .email = "ana@antigo" }, .{ .nome = "Bruno" } } };
    var contacts: Contacts = .{};
    try std.testing.expectEqualStrings("ana@antigo", emailOf(contacts, team, "Ana"));
    contacts = try withEmail(memory, contacts, "Ana", "ana@novo");
    contacts = try withEmail(memory, contacts, "Bruno", "bruno@x");
    try std.testing.expectEqualStrings("ana@novo", emailOf(contacts, team, "ana"));
    try std.testing.expectEqualStrings("bruno@x", emailOf(contacts, team, "Bruno"));
    try std.testing.expectEqualStrings("contatos/albatroz_2027.zon", try contactsPath(memory, "Albatroz 2027"));
}

/// os dias desde 1970-01-01 da data `AAAA-MM-DD` (o começo do texto; a hora é ignorada), ou nulo se não é data.
/// A conta dos dias civis de Howard Hinnant ("chrono-Compatible Low-Level Date Algorithms", days_from_civil)
pub fn dayOf(text: []const u8) ?i64 {
    if (text.len < 10 or text[4] != '-' or text[7] != '-') return null;
    const year_read = std.fmt.parseInt(i64, text[0..4], 10) catch return null;
    const month = std.fmt.parseInt(i64, text[5..7], 10) catch return null;
    const day = std.fmt.parseInt(i64, text[8..10], 10) catch return null;
    if (month < 1 or month > 12 or day < 1 or day > 31) return null;
    const year = if (month <= 2) year_read - 1 else year_read;
    const era = @divFloor(year, 400);
    const year_of_era = year - era * 400;
    const shifted_month = if (month > 2) month - 3 else month + 9;
    const day_of_year = @divFloor(153 * shifted_month + 2, 5) + day - 1;
    const day_of_era = year_of_era * 365 + @divFloor(year_of_era, 4) - @divFloor(year_of_era, 100) + day_of_year;
    return era * 146097 + day_of_era - 719468;
}

/// a data `AAAA-MM-DD` do dia `days` desde 1970-01-01 (o inverso de `dayOf`, civil_from_days do mesmo autor)
pub fn dateOf(buffer: []u8, days: i64) []const u8 {
    const shifted = days + 719468;
    const era = @divFloor(shifted, 146097);
    const day_of_era = shifted - era * 146097;
    const year_of_era = @divFloor(day_of_era - @divFloor(day_of_era, 1460) + @divFloor(day_of_era, 36524) - @divFloor(day_of_era, 146096), 365);
    const day_of_year = day_of_era - (365 * year_of_era + @divFloor(year_of_era, 4) - @divFloor(year_of_era, 100));
    const shifted_month = @divFloor(5 * day_of_year + 2, 153);
    const day = day_of_year - @divFloor(153 * shifted_month + 2, 5) + 1;
    const month = if (shifted_month < 10) shifted_month + 3 else shifted_month - 9;
    const year = year_of_era + era * 400 + @as(i64, if (month <= 2) 1 else 0);
    return std.fmt.bufPrint(buffer, "{d:0>4}-{d:0>2}-{d:0>2}", .{ @as(u64, @intCast(year)), @as(u64, @intCast(month)), @as(u64, @intCast(day)) }) catch "";
}

/// como está uma tarefa no dia `today`
pub const TaskState = enum { feita, em_dia, atrasada };

/// o estado de `task` no dia `today` (dias desde 1970)
pub fn taskState(task: Task, today: i64) TaskState {
    if (task.feito.len > 0) return .feita;
    const end = dayOf(task.fim) orelse return .em_dia;
    return if (end < today) .atrasada else .em_dia;
}

// ------------------------------------------------------------------ rodadas do aeroopt

/// uma rodada do aeroopt (um `otimizacao_<problema>_<data>.csv`): as colunas que as abas usam, um valor por avião
pub const Run = struct {
    path: []const u8,
    /// o problema e a data, tirados do nome do arquivo
    problem: []const u8,
    date: []const u8,
    numbers: []const f64,
    generations: []const f64,
    scores: []const f64,
    mtow: []const f64,
    empty_mass: []const f64,
    /// o avião de maior nota (índice nas listas), se há algum
    best: ?usize,
    /// a linha inteira do melhor avião, com o cabeçalho (o "Levar como variante" grava as duas)
    header: []const u8,
    best_line: []const u8,
};

/// separa uma linha de CSV nos campos (aspas duplas guardam vírgulas)
fn splitFields(memory: std.mem.Allocator, line: []const u8) ![]const []const u8 {
    var fields: std.ArrayList([]const u8) = .empty;
    var start: usize = 0;
    var quoted = false;
    for (line, 0..) |char, index| {
        if (char == '"') quoted = !quoted;
        if (char == ',' and !quoted) {
            try fields.append(memory, line[start..index]);
            start = index + 1;
        }
    }
    try fields.append(memory, line[start..]);
    return fields.items;
}

fn columnOf(header: []const []const u8, name: []const u8) ?usize {
    for (header, 0..) |field, index| if (std.mem.eql(u8, std.mem.trim(u8, field, " \""), name)) return index;
    return null;
}

/// lê uma rodada do texto de um `otimizacao_*.csv`
pub fn parseRun(memory: std.mem.Allocator, path: []const u8, text: []const u8) !Run {
    var lines = std.mem.splitScalar(u8, text, '\n');
    const header_line = std.mem.trimEnd(u8, lines.next() orelse return error.EmptyRun, "\r");
    const header = try splitFields(memory, header_line);
    const number_column = columnOf(header, "nº");
    const generation_column = columnOf(header, "geração");
    const score_column = columnOf(header, "nota") orelse return error.NoScore;
    const mtow_column = columnOf(header, "MTOW (kg)");
    const empty_column = columnOf(header, "PV (kg)");
    var numbers: std.ArrayList(f64) = .empty;
    var generations: std.ArrayList(f64) = .empty;
    var scores: std.ArrayList(f64) = .empty;
    var mtow: std.ArrayList(f64) = .empty;
    var empty_mass: std.ArrayList(f64) = .empty;
    var best: ?usize = null;
    var best_line: []const u8 = "";
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (line.len == 0) continue;
        const fields = try splitFields(memory, line);
        const value = struct {
            fn of(row: []const []const u8, column: ?usize) f64 {
                const index = column orelse return std.math.nan(f64);
                if (index >= row.len) return std.math.nan(f64);
                return std.fmt.parseFloat(f64, std.mem.trim(u8, row[index], " \"")) catch std.math.nan(f64);
            }
        }.of;
        const score = value(fields, score_column);
        try numbers.append(memory, value(fields, number_column));
        try generations.append(memory, value(fields, generation_column));
        try scores.append(memory, score);
        try mtow.append(memory, value(fields, mtow_column));
        try empty_mass.append(memory, value(fields, empty_column));
        if (std.math.isFinite(score) and (best == null or score > scores.items[best.?])) {
            best = scores.items.len - 1;
            best_line = line;
        }
    }
    // o nome: otimizacao_<problema>_<data>.csv
    const stem = std.fs.path.stem(path);
    const body = if (std.mem.startsWith(u8, stem, "otimizacao_")) stem["otimizacao_".len..] else stem;
    // a data do aeroopt é `AAAA-MM-DD_HHMMSS` (tem um `_` dentro): corta antes dela quando o nome termina assim
    const stamp_length = "AAAA-MM-DD_HHMMSS".len;
    const cut = if (body.len > stamp_length and body[body.len - stamp_length - 1] == '_' and body[body.len - 7] == '_' and dayOf(body[body.len - stamp_length ..][0..10]) != null)
        body.len - stamp_length - 1
    else
        std.mem.lastIndexOfScalar(u8, body, '_');
    return .{
        .path = path,
        .problem = if (cut) |at| body[0..at] else body,
        .date = if (cut) |at| body[at + 1 ..] else "",
        .numbers = numbers.items,
        .generations = generations.items,
        .scores = scores.items,
        .mtow = mtow.items,
        .empty_mass = empty_mass.items,
        .best = best,
        .header = header_line,
        .best_line = best_line,
    };
}

/// as rodadas do aeroopt das pastas `folders` (as do projeto e a pasta padrão do aeroopt), da mais nova à mais velha
pub fn readRuns(memory: std.mem.Allocator, io: std.Io, folders: []const []const u8) ![]const Run {
    var runs: std.ArrayList(Run) = .empty;
    for (folders) |path| try collectRuns(memory, io, path, 1, &runs);
    std.mem.sort(Run, runs.items, {}, struct {
        fn newer(_: void, left: Run, right: Run) bool {
            return std.mem.order(u8, left.date, right.date) == .gt;
        }
    }.newer);
    return runs.items;
}

/// junta em `runs` os `otimizacao_*.csv` da pasta `path`; o aeroopt grava cada rodada numa pasta própria
/// (`<problema>_<data>/`), então desce `depth` níveis
fn collectRuns(memory: std.mem.Allocator, io: std.Io, path: []const u8, depth: usize, runs: *std.ArrayList(Run)) std.mem.Allocator.Error!void {
    var dir = std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch return;
    defer dir.close(io);
    var walker = dir.iterate();
    while (walker.next(io) catch null) |item| {
        if (item.kind == .directory and depth > 0) {
            try collectRuns(memory, io, try std.fs.path.join(memory, &.{ path, item.name }), depth - 1, runs);
            continue;
        }
        if (item.kind != .file or !std.mem.startsWith(u8, item.name, "otimizacao_") or !std.mem.endsWith(u8, item.name, ".csv")) continue;
        const full = try std.fs.path.join(memory, &.{ path, item.name });
        const text = std.Io.Dir.cwd().readFileAlloc(io, full, memory, .limited(64 << 20)) catch continue;
        const run = parseRun(memory, full, text) catch continue;
        try runs.append(memory, run);
    }
}

/// o melhor valor de nota até cada geração (a curva de convergência): `xs` as gerações, `ys` o melhor até ela
pub fn convergence(memory: std.mem.Allocator, run: Run) !struct { xs: []f64, ys: []f64 } {
    var top: f64 = -std.math.inf(f64);
    var xs: std.ArrayList(f64) = .empty;
    var ys: std.ArrayList(f64) = .empty;
    for (run.generations, run.scores, 0..) |generation, score, index| {
        if (std.math.isFinite(score)) top = @max(top, score);
        const x = if (std.math.isFinite(generation)) generation else @as(f64, @floatFromInt(index));
        if (!std.math.isFinite(top)) continue;
        if (xs.items.len > 0 and xs.items[xs.items.len - 1] == x) {
            ys.items[ys.items.len - 1] = top;
        } else {
            try xs.append(memory, x);
            try ys.append(memory, top);
        }
    }
    return .{ .xs = xs.items, .ys = ys.items };
}

test "datas: ida e volta e o estado das tarefas" {
    try std.testing.expectEqual(@as(?i64, 0), dayOf("1970-01-01"));
    try std.testing.expectEqual(@as(?i64, 20807), dayOf("2026-12-20"));
    var buffer: [16]u8 = undefined;
    try std.testing.expectEqualStrings("2026-12-20", dateOf(&buffer, 20807));
    try std.testing.expectEqualStrings("2024-02-29", dateOf(&buffer, dayOf("2024-02-29").?));
    const today = dayOf("2026-12-20").?;
    try std.testing.expectEqual(TaskState.atrasada, taskState(.{ .fim = "2026-12-10" }, today));
    try std.testing.expectEqual(TaskState.feita, taskState(.{ .fim = "2026-12-10", .feito = "2026-12-09" }, today));
    try std.testing.expectEqual(TaskState.em_dia, taskState(.{ .fim = "2026-12-30" }, today));
}

test "rodada do aeroopt: as colunas, o melhor e a convergência" {
    const text =
        \\nº,geração,envergadura (m),MTOW (kg),PV (kg),nota,nota com penalidade,fecha,motivo
        \\1,0,2.4,9.1,3.2,120,120,sim,
        \\2,0,2.5,9.4,3.3,131,131,sim,
        \\3,1,2.6,9.9,3.5,128,100,não,"estol, na curva"
        \\4,2,2.6,10.2,3.6,142,142,sim,
    ;
    const memory = std.testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(memory);
    defer arena.deinit();
    const run = try parseRun(arena.allocator(), "x/otimizacao_regular_2026_2026-12-20_100000.csv", text);
    try std.testing.expectEqualStrings("regular_2026", run.problem);
    try std.testing.expectEqualStrings("2026-12-20_100000", run.date);
    try std.testing.expectEqual(@as(?usize, 3), run.best);
    try std.testing.expectEqual(@as(f64, 10.2), run.mtow[3]);
    const curve = try convergence(arena.allocator(), run);
    try std.testing.expectEqualSlices(f64, &.{ 0, 1, 2 }, curve.xs);
    try std.testing.expectEqualSlices(f64, &.{ 131, 131, 142 }, curve.ys);
}

test "histórias: gravar e ler de volta (acentos e as colunas)" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const io = std.testing.io;
    var scratch = std.testing.tmpDir(.{});
    defer scratch.cleanup();
    const root = try scratch.dir.realPathFileAlloc(io, ".", memory);
    try std.testing.expectEqual(@as(usize, 0), (try readStories(memory, io, root)).historias.len);
    const written: Stories = .{
        .sprints = &.{.{ .nome = "Sprint 1", .inicio = "2026-12-21", .fim = "2027-01-04" }},
        .historias = &.{
            .{ .id = "H-1", .titulo = "Margem estática com CG novo", .area = "estabilidade", .estado = .revisao, .pontos = 3, .sprint = "Sprint 1", .entrega = "estabilidade" },
            .{ .id = "H-2", .titulo = "Polar \"com\" flap" },
        },
    };
    try writeStories(memory, io, root, written);
    const read = try readStories(memory, io, root);
    try std.testing.expectEqual(@as(usize, 2), read.historias.len);
    try std.testing.expectEqualStrings("Margem estática com CG novo", read.historias[0].titulo);
    try std.testing.expectEqual(StoryState.revisao, read.historias[0].estado);
    try std.testing.expectEqual(@as(u32, 3), read.historias[0].pontos);
    try std.testing.expectEqualStrings("Polar \"com\" flap", read.historias[1].titulo);
    try std.testing.expectEqual(StoryState.a_fazer, read.historias[1].estado);
    try std.testing.expectEqualStrings("2027-01-04", read.sprints[0].fim);
}
