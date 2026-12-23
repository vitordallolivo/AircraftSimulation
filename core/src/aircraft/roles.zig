//! Os papéis do projeto da equipe: quem é capitão, as áreas e subáreas (membros, revisores, arquivos) e quem pode
//! pôr o quê na principal. Só regras e textos, sem git: quem lê os commits e aplica é o `versioning`.
//!
//! O arquivo é `.aircraftsim/papeis.zon`, aberto e mudado só por capitão. Sem ele, o projeto segue como antes: qualquer
//! membro junta, e só o dono mexe na principal à força. Com ele, cada passo da principal tem de estar assinado por quem
//! podia mudar aqueles arquivos, conforme as regras do passo anterior (`missing`).
//!
//!     const falta = try roles.missing(memory, regras, &.{"ana"}, &.{"ana"}, &.{"aerosim/entregas/cargas.zon"});
//!     // vazio: pode; senão, os nomes do que ainda precisa de aprovação ("Cargas", "Geral", "Capitão")
const std = @import("std");
const delivery = @import("delivery.zig");
const ssh_signature = @import("ssh_signature.zig");

/// o arquivo das regras
pub const path = ".aircraftsim/papeis.zon";
/// o espaço de nomes da assinatura de uma aprovação (separado do "git" dos commits)
pub const approval_namespace = "aircraftsim-aprovacao";

/// como uma mudança entra na principal
pub const Mode = enum {
    /// precisa de um revisor da área (ou de um capitão)
    pedido,
    /// qualquer membro da área junta direto
    livre,
};

/// uma área do projeto, ou uma subárea (`pai` é o nome da área de cima)
pub const Area = struct {
    nome: []const u8 = "",
    pai: []const u8 = "",
    membros: []const []const u8 = &.{},
    revisores: []const []const u8 = &.{},
    juntar: Mode = .pedido,
    /// as pastas e os arquivos dela (o começo do caminho; vale o mais específico)
    arquivos: []const []const u8 = &.{},
};

/// o arquivo das regras; os nomes de pessoas são os da lista de assinantes
pub const Roles = struct {
    capitaes: []const []const u8 = &.{},
    areas: []const Area = &.{},
    /// o que não é de área nenhuma (o avião montado, as massas)
    juntar_geral: Mode = .pedido,
    /// o que qualquer membro muda direto (o Time e as rodadas)
    livres: []const []const u8 = &.{ "gestao/", "aeroopt/", "aerosim/manifesto.zon", ".aircraftsim/chaves/" },
    /// até o capitão precisa de outra pessoa para o que ele mesmo fez
    capitao_passa_por_pedido: bool = false,
    /// o revisor aprova o que ele mesmo fez
    auto_aprovar: bool = false,
    /// quais áreas de começo este arquivo já recebeu (`starting_areas_version`): as novas entram uma vez só, e a que o
    /// capitão apagar não volta
    areas_de_comeco: u32 = 0,
};

/// as áreas do projeto que não entregam análise, com as subáreas
const project_areas = [_]Area{
    .{ .nome = "Elétrica" },
    .{ .nome = "SW", .pai = "Elétrica" },
    .{ .nome = "HW", .pai = "Elétrica" },
    .{ .nome = "Modelagem" },
    .{ .nome = "Marketing" },
};
const starting_areas_version = 1;

/// as regras de um projeto de antes, com as áreas de começo que ele ainda não recebeu
pub fn completed(memory: std.mem.Allocator, rules: Roles) !Roles {
    if (rules.areas_de_comeco >= starting_areas_version) return rules;
    var list: std.ArrayList(Area) = .empty;
    try list.appendSlice(memory, rules.areas);
    for (project_areas) |area| if (areaNamed(rules, area.nome) == null) try list.append(memory, area);
    var out = rules;
    out.areas = list.items;
    out.areas_de_comeco = starting_areas_version;
    return out;
}

/// as regras de um projeto que ainda não tem o arquivo: `owner` capitão, as cinco áreas que entregam e as
/// outras do projeto
pub fn defaults(memory: std.mem.Allocator, owner: []const u8) !Roles {
    const kinds = std.enums.values(delivery.Area);
    const areas = try memory.alloc(Area, kinds.len);
    for (kinds, areas) |kind, *area| area.* = .{
        .nome = kind.label(),
        .arquivos = try memory.dupe([]const u8, &.{try std.fmt.allocPrint(memory, "aerosim/entregas/{s}", .{@tagName(kind)})}),
    };
    return completed(memory, .{ .capitaes = try memory.dupe([]const u8, &.{owner}), .areas = areas });
}

/// lê o texto das regras
pub fn parse(memory: std.mem.Allocator, text: []const u8) !Roles {
    return parseZon(Roles, memory, text);
}

/// o texto das regras
pub fn toZon(memory: std.mem.Allocator, value: anytype) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(memory);
    try std.zon.stringify.serialize(value, .{}, &out.writer);
    try out.writer.writeByte('\n');
    return out.written();
}

fn parseZon(comptime T: type, memory: std.mem.Allocator, text: []const u8) !T {
    @setEvalBranchQuota(100_000);
    return std.zon.parse.fromSliceAlloc(T, memory, try memory.dupeZ(u8, text), null, .{ .ignore_unknown_fields = true });
}

/// `name` está em `list`? (sem diferença de maiúsculas, como no GitHub)
pub fn has(list: []const []const u8, name: []const u8) bool {
    for (list) |item| if (std.ascii.eqlIgnoreCase(item, name)) return true;
    return false;
}

/// `name` é capitão?
pub fn isCaptain(rules: Roles, name: []const u8) bool {
    return has(rules.capitaes, name);
}

/// a posição da área `name`
pub fn areaNamed(rules: Roles, name: []const u8) ?usize {
    for (rules.areas, 0..) |area, index| if (std.ascii.eqlIgnoreCase(area.nome, name)) return index;
    return null;
}

/// quantas áreas há acima desta (0: é uma área; a conta para num ciclo escrito à mão)
pub fn depth(rules: Roles, index: usize) usize {
    var steps: usize = 0;
    var current = index;
    while (steps < rules.areas.len) : (steps += 1) current = areaNamed(rules, rules.areas[current].pai) orelse return steps;
    return steps;
}

const Role = enum { member, reviewer };

/// `name` tem o papel na área ou numa área acima dela (o que vale em cima vale embaixo; revisor também é membro)
fn holds(rules: Roles, index: usize, role: Role, name: []const u8) bool {
    var current = index;
    for (0..rules.areas.len) |_| {
        const area = rules.areas[current];
        if (has(area.revisores, name) or (role == .member and has(area.membros, name))) return true;
        current = areaNamed(rules, area.pai) orelse return false;
    }
    return false;
}

/// `name` é membro da área (ou de uma acima)?
pub fn isMember(rules: Roles, index: usize, name: []const u8) bool {
    return holds(rules, index, .member, name);
}

/// a área tem revisor (dela ou de cima)?
pub fn hasReviewer(rules: Roles, index: usize) bool {
    var current = index;
    for (0..rules.areas.len) |_| {
        if (rules.areas[current].revisores.len > 0) return true;
        current = areaNamed(rules, rules.areas[current].pai) orelse return false;
    }
    return false;
}

/// o caminho `file` está em `prefix` (uma pasta, um arquivo, ou o começo do nome até o ponto)
fn inside(prefix_text: []const u8, file: []const u8) bool {
    const prefix = std.mem.trimEnd(u8, prefix_text, "/");
    if (prefix.len == 0 or !std.mem.startsWith(u8, file, prefix)) return false;
    return file.len == prefix.len or file[prefix.len] == '/' or (file[prefix.len] == '.' and prefix.len == prefix_text.len);
}

/// de quem é um arquivo
pub const Place = union(enum) { captain, free, general, area: usize };

/// de quem é o arquivo `file`: as regras e as chaves são dos capitães; depois a área mais específica; depois o que é
/// livre; o resto é geral
pub fn placeOf(rules: Roles, file: []const u8) Place {
    const locked = [_][]const u8{ path, ".aircraftsim/assinantes", ".gitattributes", "aircraftsim.zon" };
    for (locked) |item| if (std.mem.eql(u8, file, item)) return .captain;
    var best: ?usize = null;
    var best_length: usize = 0;
    for (rules.areas, 0..) |area, index| for (area.arquivos) |prefix| {
        if (!inside(prefix, file)) continue;
        const longer = prefix.len > best_length or (prefix.len == best_length and best != null and depth(rules, index) > depth(rules, best.?));
        if (best == null or longer) {
            best = index;
            best_length = prefix.len;
        }
    };
    if (best) |index| return .{ .area = index };
    for (rules.livres) |prefix| if (inside(prefix, file)) return .free;
    return .general;
}

/// `person` libera sozinho a mudança em `place`? `authors` é quem fez a mudança
fn clears(rules: Roles, authors: []const []const u8, person: []const u8, place: Place) bool {
    const own = has(authors, person);
    if (isCaptain(rules, person) and (place == .captain or !own or !rules.capitao_passa_por_pedido)) return true;
    return switch (place) {
        .captain => false,
        .free => true,
        .general => rules.juntar_geral == .livre,
        .area => |index| (holds(rules, index, .reviewer, person) and (!own or rules.auto_aprovar)) or
            (rules.areas[index].juntar == .livre and isMember(rules, index, person)),
    };
}

/// o que falta aprovar para a mudança nos arquivos `files`, feita por `authors` e aprovada por `approvers` (quem assina
/// o passo e quem assinou uma aprovação), entrar na principal: os nomes das áreas; vazio: pode
pub fn missing(memory: std.mem.Allocator, rules: Roles, authors: []const []const u8, approvers: []const []const u8, files: []const []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (files) |file| {
        const place = placeOf(rules, file);
        const cleared = for (approvers) |person| {
            if (clears(rules, authors, person, place)) break true;
        } else false;
        if (cleared) continue;
        const name = switch (place) {
            .captain => "Capitão",
            .free => "Assinatura",
            .general => "Geral",
            .area => |index| rules.areas[index].nome,
        };
        if (!has(out.items, name)) try out.append(memory, name);
    }
    return out.items;
}

/// os nomes das áreas em que os arquivos `files` mexem
pub fn touched(memory: std.mem.Allocator, rules: Roles, files: []const []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (files) |file| {
        const name = switch (placeOf(rules, file)) {
            .captain => "Capitão",
            .free => continue,
            .general => "Geral",
            .area => |index| rules.areas[index].nome,
        };
        if (!has(out.items, name)) try out.append(memory, name);
    }
    return out.items;
}

/// o que há de errado nas regras (nulo: podem ser gravadas)
pub fn problem(rules: Roles) ?[]const u8 {
    if (rules.capitaes.len == 0) return "o projeto precisa de pelo menos um capitão";
    for (rules.areas, 0..) |area, index| {
        if (area.nome.len == 0) return "a área precisa de nome";
        if (areaNamed(rules, area.nome).? != index) return "já existe uma área com esse nome";
        if (area.pai.len > 0 and areaNamed(rules, area.pai) == null) return "a área de cima não existe";
        if (depth(rules, index) >= rules.areas.len) return "uma área não pode ficar dentro dela mesma";
    }
    return null;
}

/// as regras com a área `index` chamada `name` (as subáreas dela acompanham)
pub fn renamed(memory: std.mem.Allocator, rules: Roles, index: usize, name: []const u8) !Roles {
    var out = rules;
    const areas = try memory.dupe(Area, rules.areas);
    for (areas) |*area| if (std.ascii.eqlIgnoreCase(area.pai, rules.areas[index].nome)) {
        area.pai = name;
    };
    areas[index].nome = name;
    out.areas = areas;
    return out;
}

/// as regras sem a área `index`; as subáreas dela sobem para a área de cima
pub fn without(memory: std.mem.Allocator, rules: Roles, index: usize) !Roles {
    var out = rules;
    var areas: std.ArrayList(Area) = .empty;
    for (rules.areas, 0..) |area, other| {
        if (other == index) continue;
        var kept = area;
        if (std.ascii.eqlIgnoreCase(area.pai, rules.areas[index].nome)) kept.pai = rules.areas[index].pai;
        try areas.append(memory, kept);
    }
    out.areas = areas.items;
    return out;
}

/// as regras com `person` com o papel certo em cada lista (`on` nas áreas marcadas), para a ficha do membro
pub fn withPerson(memory: std.mem.Allocator, rules: Roles, person: []const u8, areas_on: []const bool, reviewer_on: []const bool, captain: bool) !Roles {
    var out = rules;
    out.capitaes = try toggled(memory, rules.capitaes, person, captain);
    const areas = try memory.dupe(Area, rules.areas);
    for (areas, areas_on, reviewer_on) |*area, on, review| {
        area.membros = try toggled(memory, area.membros, person, on);
        area.revisores = try toggled(memory, area.revisores, person, review);
    }
    out.areas = areas;
    return out;
}

/// as regras sem `person` em lugar nenhum
pub fn withoutPerson(memory: std.mem.Allocator, rules: Roles, person: []const u8) !Roles {
    const off = try memory.alloc(bool, rules.areas.len);
    @memset(off, false);
    return withPerson(memory, rules, person, off, off, false);
}

/// `list` com `name` dentro (`on`) ou fora
pub fn toggled(memory: std.mem.Allocator, list: []const []const u8, name: []const u8, on: bool) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (list) |item| if (!std.ascii.eqlIgnoreCase(item, name)) try out.append(memory, item);
    if (on) try out.append(memory, name);
    return out.items;
}

/// `name` em minúsculas sem acento, com `-` no lugar do resto (`Aerodinâmica` → `aerodinamica`), para o nome das variantes
pub fn slug(memory: std.mem.Allocator, name: []const u8) ![]const u8 {
    const plain = "aaaaaaaceeeeiiiidnooooo/ouuuuyty"; // U+00C0 a U+00DF (e as minúsculas, 32 depois), em ordem
    var out: std.ArrayList(u8) = .empty;
    var index: usize = 0;
    while (index < name.len) : (index += 1) {
        var char = std.ascii.toLower(name[index]);
        if (char == 0xC3 and index + 1 < name.len) {
            index += 1;
            char = plain[(name[index] - 0x80) % 32];
        }
        if (std.ascii.isAlphanumeric(char)) try out.append(memory, char) else if (out.items.len > 0 and out.getLast() != '-') try out.append(memory, '-');
    }
    return std.mem.trim(u8, out.items, "-");
}

/// o começo do nome das variantes da área (`aerodinamica/perfis`)
pub fn branchFolder(memory: std.mem.Allocator, rules: Roles, index: usize) ![]const u8 {
    const own = try slug(memory, rules.areas[index].nome);
    if (depth(rules, index) >= rules.areas.len) return own;
    const parent = areaNamed(rules, rules.areas[index].pai) orelse return own;
    return std.fmt.allocPrint(memory, "{s}/{s}", .{ try branchFolder(memory, rules, parent), own });
}

/// a área de uma variante pelo nome dela (sem o prefixo `variante/`): a mais específica
pub fn areaOfVariant(memory: std.mem.Allocator, rules: Roles, name: []const u8) ?usize {
    var best: ?usize = null;
    var best_length: usize = 0;
    for (rules.areas, 0..) |_, index| {
        const folder = branchFolder(memory, rules, index) catch continue;
        if (folder.len > best_length and name.len > folder.len and name[folder.len] == '/' and std.mem.startsWith(u8, name, folder)) {
            best = index;
            best_length = folder.len;
        }
    }
    return best;
}

// ------------------------------------------------------------------ o commit e a assinatura dele

/// um commit como o git guarda (`git cat-file commit`), separado
pub const Object = struct {
    parents: []const []const u8,
    tree: []const u8,
    /// tudo menos a assinatura (é isto que ela assina)
    payload: []const u8,
    /// a assinatura armada (vazia: sem)
    signature: []const u8,
    message: []const u8,
};

/// separa o texto de um commit
pub fn parseObject(memory: std.mem.Allocator, raw: []const u8) !Object {
    const end = std.mem.indexOf(u8, raw, "\n\n") orelse return error.BadCommit;
    var parents: std.ArrayList([]const u8) = .empty;
    var payload: std.ArrayList(u8) = .empty;
    var signature: std.ArrayList(u8) = .empty;
    var tree: []const u8 = "";
    var in_signature = false;
    var lines = std.mem.splitScalar(u8, raw[0..end], '\n');
    while (lines.next()) |line| {
        if (in_signature and line.len > 0 and line[0] == ' ') {
            try signature.print(memory, "{s}\n", .{line[1..]});
            continue;
        }
        in_signature = std.mem.startsWith(u8, line, "gpgsig ");
        if (in_signature) {
            try signature.print(memory, "{s}\n", .{line["gpgsig ".len..]});
            continue;
        }
        if (std.mem.startsWith(u8, line, "parent ")) try parents.append(memory, line["parent ".len..]);
        if (std.mem.startsWith(u8, line, "tree ")) tree = line["tree ".len..];
        try payload.print(memory, "{s}\n", .{line});
    }
    try payload.appendSlice(memory, raw[end + 1 ..]);
    return .{ .parents = parents.items, .tree = tree, .payload = payload.items, .signature = signature.items, .message = raw[end + 2 ..] };
}

/// o texto de um commit com a assinatura de volta no cabeçalho
pub fn withSignature(memory: std.mem.Allocator, payload: []const u8, signature: []const u8) ![]const u8 {
    const end = std.mem.indexOf(u8, payload, "\n\n") orelse return error.BadCommit;
    var out: std.ArrayList(u8) = .empty;
    try out.print(memory, "{s}\ngpgsig ", .{payload[0..end]});
    var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, signature, "\r\n"), '\n');
    try out.appendSlice(memory, lines.next().?);
    while (lines.next()) |line| try out.print(memory, "\n {s}", .{line});
    try out.appendSlice(memory, payload[end..]);
    return out.items;
}

/// quem assinou `object`, pela lista de assinantes (nulo: sem assinatura válida de alguém da lista)
pub fn signerOf(memory: std.mem.Allocator, signers: []const u8, object: Object) ?[]const u8 {
    return nameOf(memory, signers, object.signature, "git", object.payload);
}

fn nameOf(memory: std.mem.Allocator, signers: []const u8, armored: []const u8, namespace: []const u8, message: []const u8) ?[]const u8 {
    const parsed = ssh_signature.parse(memory, armored) catch return null;
    ssh_signature.verify(memory, parsed, namespace, message) catch return null;
    const names = ssh_signature.principalsOf(memory, signers, parsed.public_blob, "git") catch return null;
    return if (names.len > 0) names[0] else null;
}

/// quem aprovou o commit `hash`, pelas assinaturas soltas em `text` (a mensagem da junção ou o pedido)
pub fn approversIn(memory: std.mem.Allocator, signers: []const u8, text: []const u8, hash: []const u8) ![]const []const u8 {
    const begin = "-----BEGIN SSH SIGNATURE-----";
    const end = "-----END SSH SIGNATURE-----";
    var out: std.ArrayList([]const u8) = .empty;
    var at: usize = 0;
    while (std.mem.indexOfPos(u8, text, at, begin)) |start| {
        const stop = (std.mem.indexOfPos(u8, text, start, end) orelse break) + end.len;
        at = stop;
        const name = nameOf(memory, signers, text[start..stop], approval_namespace, hash) orelse continue;
        if (!has(out.items, name)) try out.append(memory, name);
    }
    return out.items;
}

// ------------------------------------------------------------------ o pedido de junção

/// a situação de um pedido
pub const RequestState = enum {
    aberto,
    mudar,
    recusado,

    /// o nome na tela
    pub fn label(state: RequestState) []const u8 {
        return switch (state) {
            .aberto => "aberto",
            .mudar => "pede mudança",
            .recusado => "recusado",
        };
    }
};

/// um comentário num pedido
pub const Comment = struct { quem: []const u8 = "", texto: []const u8 = "" };

/// o pedido para juntar uma variante na principal (vai cifrado com a chave da equipe na mensagem de um commit só dele,
/// no ramo `pedido/<variante>`, em cima do commit a revisar)
pub const Request = struct {
    titulo: []const u8 = "",
    texto: []const u8 = "",
    quem: []const u8 = "",
    variante: []const u8 = "",
    estado: RequestState = .aberto,
    comentarios: []const Comment = &.{},
    /// as aprovações assinadas (valem só para o commit revisado)
    aprovacoes: []const []const u8 = &.{},
};

/// lê um pedido
pub fn parseRequest(memory: std.mem.Allocator, text: []const u8) !Request {
    return parseZon(Request, memory, text);
}

test "papéis: área, subárea, duas áreas, geral e capitão" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    var rules = try defaults(memory, "vitor");
    const areas = try memory.dupe(Area, rules.areas);
    areas[0].revisores = &.{"carla"};
    areas[2].membros = &.{"ana"};
    areas[2].juntar = .livre;
    rules.areas = try std.mem.concat(memory, Area, &.{ areas, &.{.{ .nome = "Perfis", .pai = "Aerodinâmica", .membros = &.{"joao"}, .arquivos = &.{"aerosim/projeto/perfis"} }} });
    try std.testing.expect(problem(rules) == null);
    const aero = "aerosim/entregas/aerodinamica/polar.csv";
    const performance = "aerosim/entregas/desempenho.zon";
    const airfoils = "aerosim/projeto/perfis.zon";
    // área livre: o membro junta direto; na de pedido, só o revisor, e não o que ele mesmo fez
    try std.testing.expectEqual(0, (try missing(memory, rules, &.{"ana"}, &.{"ana"}, &.{performance})).len);
    try std.testing.expectEqualStrings("Aerodinâmica", (try missing(memory, rules, &.{"carla"}, &.{"carla"}, &.{aero}))[0]);
    try std.testing.expectEqual(0, (try missing(memory, rules, &.{"joao"}, &.{"carla"}, &.{ aero, airfoils })).len); // herda
    // duas áreas: falta a outra
    const two = try missing(memory, rules, &.{"ana"}, &.{"ana"}, &.{ performance, aero });
    try std.testing.expectEqual(1, two.len);
    try std.testing.expectEqual(0, (try missing(memory, rules, &.{"ana"}, &.{ "ana", "carla" }, &.{ performance, aero })).len);
    // o capitão pode tudo; as regras só ele muda; o Time é de todos, com assinatura
    try std.testing.expectEqual(0, (try missing(memory, rules, &.{"vitor"}, &.{"vitor"}, &.{ path, aero, "aerosim/aviao.zon" })).len);
    try std.testing.expectEqualStrings("Capitão", (try missing(memory, rules, &.{"carla"}, &.{"carla"}, &.{path}))[0]);
    try std.testing.expectEqualStrings("Geral", (try missing(memory, rules, &.{"ana"}, &.{"ana"}, &.{"aerosim/aviao.zon"}))[0]);
    try std.testing.expectEqual(0, (try missing(memory, rules, &.{"ana"}, &.{"ana"}, &.{"gestao/historias.zon.cifrado"})).len);
    try std.testing.expectEqual(1, (try missing(memory, rules, &.{}, &.{}, &.{"gestao/historias.zon.cifrado"})).len);
    // ida e volta do arquivo, o nome da variante e apagar a área de cima
    const back = try parse(memory, try toZon(memory, rules));
    const airfoil_area = back.areas.len - 1;
    try std.testing.expectEqualStrings("aerodinamica/perfis", try branchFolder(memory, back, airfoil_area));
    try std.testing.expectEqual(airfoil_area, areaOfVariant(memory, back, "aerodinamica/perfis/leve").?);
    try std.testing.expectEqualStrings("", (try without(memory, back, 0)).areas[airfoil_area - 1].pai);
}

test "projeto de antes ganha Elétrica, SW, HW, Modelagem e Marketing uma vez só, e a apagada não volta" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const old = try parse(memory, ".{ .capitaes = .{\"vitor\"}, .areas = .{ .{ .nome = \"Cargas\" }, .{ .nome = \"Marketing\", .membros = .{\"ana\"} } } }");
    const now = try completed(memory, old);
    try std.testing.expectEqual(6, now.areas.len); // a Marketing que já existia fica como estava
    try std.testing.expectEqualStrings("ana", now.areas[areaNamed(now, "Marketing").?].membros[0]);
    try std.testing.expectEqualStrings("Elétrica", now.areas[areaNamed(now, "SW").?].pai);
    const removed = try without(memory, now, now.areas.len - 1);
    const saved = try parse(memory, try toZon(memory, removed));
    try std.testing.expectEqual(5, (try completed(memory, saved)).areas.len);
}

test "a assinatura do commit sai e volta no mesmo lugar, e a aprovação vale só para o commit dela" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const key = ssh_signature.Key.generate(std.testing.io, "ana");
    const signers = try std.fmt.allocPrint(memory, "ana {s}\n", .{std.mem.trim(u8, try key.publicLine(memory), "\n")});
    const payload = "tree abc\nparent def\nauthor ana <a@aircraftsim.local> 1 +0000\ncommitter ana <a@aircraftsim.local> 1 +0000\n\nasa\n";
    const raw = try withSignature(memory, payload, try ssh_signature.sign(memory, key, "git", payload));
    const object = try parseObject(memory, raw);
    try std.testing.expectEqualStrings(payload, object.payload);
    try std.testing.expectEqualStrings("def", object.parents[0]);
    try std.testing.expectEqualStrings("ana", signerOf(memory, signers, object).?);
    const approval = try ssh_signature.sign(memory, key, approval_namespace, "abc123");
    try std.testing.expectEqual(1, (try approversIn(memory, signers, approval, "abc123")).len);
    try std.testing.expectEqual(0, (try approversIn(memory, signers, approval, "outro")).len);
}
