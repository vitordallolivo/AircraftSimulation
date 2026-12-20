//! O que o braço "Projetos" mostra de um projeto da equipe, tirado da pasta e do histórico: a situação de cada área,
//! a planilha de massas, a evolução ao longo das entregas na principal e o grafo das variantes. Só lê: nunca roda
//! uma análise (os números vêm das entregas que as áreas fizeram).
//!
//!     var git: versioning.GitProcess = .{ .io = io, .memory = memory, .root = pasta, .program = programa_git };
//!     const overview = try team_overview.load(memory, io, git.versioning(), pasta);
//!     // overview.areas, overview.masses, overview.history, overview.variants
//!     const graph = try team_overview.lanes(memory, overview.history, overview.variants, false);
const std = @import("std");
const core = @import("aerosim");
const aircraft_model = @import("aircraft");
const aircraft = aircraft_model.aircraft;
const delivery = aircraft_model.delivery;
const versioning = aircraft_model.versioning;
const project_folder = aircraft_model.project_folder;
const params = aircraft_model.params;
const field_merge = aircraft_model.field_merge;

/// o caminho do avião dentro da pasta do projeto
pub const aircraft_path = project_folder.aerosim_folder ++ "/aviao.zon";

/// a situação de uma área (a cor da faixa e do grafo das áreas)
pub const AreaState = enum {
    /// entregou e o avião ainda é o que ela leu
    definido,
    /// entregou, mas o avião mudou no que ela leu (ou a entrega que ela usou mudou depois)
    desatualizado,
    /// ainda não entregou
    falta,

    /// o nome na tela
    pub fn label(state: AreaState) []const u8 {
        return switch (state) {
            .definido => "definido",
            .desatualizado => "desatualizado",
            .falta => "falta",
        };
    }
};

/// uma área e a entrega dela
pub const AreaSummary = struct {
    area: delivery.Area,
    state: AreaState,
    item: ?*const delivery.Delivery,
    /// as áreas cuja entrega mudou depois que esta usou (o motivo do "desatualizado" além do avião)
    stale_uses: []const delivery.Area = &.{},
};

/// uma linha da planilha de massas
pub const MassRow = struct { item: []const u8, area: []const u8, mass: f64, x: f64 };

/// tudo o que o painel mostra de um projeto aberto
pub const Overview = struct {
    root: []const u8,
    marker: project_folder.Marker,
    /// o avião (nulo: a pasta ainda não tem `aerosim/aviao.zon`)
    plane: ?aircraft.Aircraft = null,
    /// o avião em JSON (o mesmo texto das impressões das entregas)
    json: []const u8 = "",
    deliveries: []const delivery.Delivery = &.{},
    areas: [area_count]AreaSummary,
    masses: []const MassRow = &.{},
    empty_mass: f64 = 0,
    cg_x: f64 = 0,
    history: []const versioning.Commit = &.{},
    variants: []const versioning.Variant = &.{},
    status: versioning.Status = .{},
    owner: bool = false,
};

pub const area_count = std.meta.fields(delivery.Area).len;

/// o avião de um texto ZON (`aerosim/aviao.zon`) e o JSON dele, como o aerosim grava (para as impressões baterem)
pub fn aircraftOf(memory: std.mem.Allocator, zon_text: []const u8) !struct { plane: aircraft.Aircraft, json: []const u8 } {
    const raw = try core.zon_json.zonToJson(memory, zon_text);
    var diag: aircraft.Diag = .{};
    const loaded = try aircraft.parse(memory, raw, &diag);
    const json = try std.json.Stringify.valueAlloc(memory, loaded.ac, .{ .emit_null_optional_fields = false });
    return .{ .plane = loaded.ac, .json = json };
}

/// as entregas guardadas num commit (ou na pasta, com `repo` nulo): `aerosim/entregas/<área>.zon`
pub fn deliveriesAt(memory: std.mem.Allocator, io: std.Io, repo: ?versioning.Versioning, revision: []const u8, root: []const u8) ![]const delivery.Delivery {
    var list: std.ArrayList(delivery.Delivery) = .empty;
    inline for (std.meta.fields(delivery.Area)) |field| {
        const path = project_folder.aerosim_folder ++ "/" ++ delivery.folder ++ "/" ++ field.name ++ ".zon";
        const text: ?[]const u8 = if (repo) |versions|
            versions.fileAt(revision, path) catch null
        else
            readOptional(memory, io, root, path);
        if (text) |content| if (delivery.parse(memory, content)) |item| try list.append(memory, item) else |_| {};
    }
    return list.items;
}

fn readOptional(memory: std.mem.Allocator, io: std.Io, root: []const u8, relative: []const u8) ?[]const u8 {
    const path = std.fs.path.join(memory, &.{ root, relative }) catch return null;
    return std.Io.Dir.cwd().readFileAlloc(io, path, memory, .limited(project_folder.max_file_size)) catch null;
}

/// a situação de cada área: falta, definido ou desatualizado (o avião mudou no que ela leu, ou uma entrega que ela
/// usou foi refeita depois)
pub fn areaStates(memory: std.mem.Allocator, deliveries: []const delivery.Delivery, json: []const u8) ![area_count]AreaSummary {
    var out: [area_count]AreaSummary = undefined;
    for (std.enums.values(delivery.Area), 0..) |area, index| {
        const item = delivery.find(deliveries, area);
        out[index] = .{ .area = area, .state = .falta, .item = item };
        const found = item orelse continue;
        var stale: std.ArrayList(delivery.Area) = .empty;
        for (found.usa) |used| {
            const used_area = std.meta.stringToEnum(delivery.Area, used.area) orelse continue;
            const now = delivery.find(deliveries, used_area) orelse continue;
            if (!std.mem.eql(u8, now.impressao, used.impressao)) try stale.append(memory, used_area);
        }
        out[index].stale_uses = stale.items;
        const current = json.len > 0 and delivery.isCurrent(memory, found, json);
        out[index].state = if (current and stale.items.len == 0) .definido else .desatualizado;
    }
    return out;
}

/// a planilha de massas: a base, os itens da Montagem, o lastro, a propulsão e a estrutura (as duas últimas só
/// quando o avião as soma); a área diz quem responde por cada linha
pub fn massSheet(memory: std.mem.Allocator, plane: *const aircraft.Aircraft) ![]const MassRow {
    var rows: std.ArrayList(MassRow) = .empty;
    const mass = plane.mass;
    try rows.append(memory, .{ .item = "base", .area = "Montagem", .mass = mass.base_mass, .x = mass.base_cg[0] });
    for (mass.items) |item| try rows.append(memory, .{ .item = if (item.name.len > 0) item.name else "item", .area = "Montagem", .mass = item.mass, .x = item.x });
    if (plane.ballast.enabled and plane.ballast.mass > 0) try rows.append(memory, .{ .item = "lastro", .area = "Estabilidade", .mass = plane.ballast.mass, .x = plane.ballast.x });
    if (mass.include_propulsion) for (plane.propulsion) |unit| {
        if (!unit.enabled) continue;
        try rows.append(memory, .{ .item = try std.fmt.allocPrint(memory, "{s}: motor", .{unit.name}), .area = "Desempenho", .mass = unit.motor.mass, .x = unit.x });
        try rows.append(memory, .{ .item = try std.fmt.allocPrint(memory, "{s}: hélice", .{unit.name}), .area = "Desempenho", .mass = unit.propeller.mass, .x = unit.x });
        try rows.append(memory, .{ .item = try std.fmt.allocPrint(memory, "{s}: bateria", .{unit.name}), .area = "Desempenho", .mass = unit.battery.mass, .x = unit.x });
    };
    if (mass.include_structure) {
        for (plane.surfaces) |*surface| if (surface.enabled and surface.mass > 0) {
            const position = aircraft.tailOnBoom(plane, surface);
            try rows.append(memory, .{ .item = surface.name, .area = "Estruturas", .mass = surface.mass, .x = position.x });
        };
        if (plane.fuselage.enabled and plane.fuselage.mass > 0) try rows.append(memory, .{ .item = "fuselagem", .area = "Estruturas", .mass = plane.fuselage.mass, .x = plane.fuselage.x_nose - 0.45 * plane.fuselage.length });
        for (plane.allBooms()) |boom| if (boom.enabled and boom.mass > 0) try rows.append(memory, .{ .item = boom.name, .area = "Estruturas", .mass = boom.mass, .x = boom.middle()[0] });
    }
    return rows.items;
}

/// a soma das massas por área (a pizza da aba Massas), na ordem em que aparecem
pub fn massByArea(memory: std.mem.Allocator, rows: []const MassRow) ![]const MassRow {
    var out: std.ArrayList(MassRow) = .empty;
    for (rows) |row| {
        var found: ?*MassRow = null;
        for (out.items) |*sum| {
            if (std.mem.eql(u8, sum.area, row.area)) found = sum;
        }
        if (found) |sum| sum.mass += row.mass else try out.append(memory, .{ .item = row.area, .area = row.area, .mass = row.mass, .x = 0 });
    }
    return out.items;
}

/// lê o projeto da pasta `root`: a marca, o avião, as entregas e o estado das áreas, as massas, o histórico, as
/// variantes e a situação com o servidor
pub fn load(memory: std.mem.Allocator, io: std.Io, repo: versioning.Versioning, root: []const u8) !Overview {
    const marker = try project_folder.openMarker(memory, io, root);
    var overview: Overview = .{ .root = root, .marker = marker, .areas = undefined };
    if (readOptional(memory, io, root, aircraft_path)) |text| {
        if (aircraftOf(memory, text)) |read| {
            overview.plane = read.plane;
            overview.json = read.json;
        } else |_| {}
    }
    overview.deliveries = try deliveriesAt(memory, io, null, "", root);
    overview.areas = try areaStates(memory, overview.deliveries, overview.json);
    if (overview.plane) |*plane| {
        overview.masses = try massSheet(memory, plane);
        const dry = params.dryMass(plane);
        overview.empty_mass = dry.m;
        overview.cg_x = dry.cg[0];
    }
    overview.history = repo.history(200) catch &.{};
    overview.variants = repo.variants() catch &.{};
    overview.status = repo.status() catch .{};
    overview.owner = repo.owner() catch false;
    return overview;
}

// ------------------------------------------------------------------ evolução

/// um ponto da evolução: um commit da principal, a massa vazia do avião e os números das entregas nele
pub const EvolutionPoint = struct {
    hash: []const u8,
    date: []const u8,
    author: []const u8,
    subject: []const u8,
    empty_mass: ?f64,
    values: []const delivery.Value,
};

/// os commits da principal (do mais antigo ao mais novo), seguindo o primeiro pai a partir de `main`
pub fn principalLine(memory: std.mem.Allocator, history: []const versioning.Commit) ![]const *const versioning.Commit {
    return lineOf(memory, history, versioning.principal);
}

/// os commits de uma variante (do mais antigo ao mais novo), seguindo o primeiro pai a partir da ponta `branch`
pub fn lineOf(memory: std.mem.Allocator, history: []const versioning.Commit, branch: []const u8) ![]const *const versioning.Commit {
    var line: std.ArrayList(*const versioning.Commit) = .empty;
    var cursor: ?*const versioning.Commit = null;
    search: for (history) |*commit| {
        for (commit.refs) |ref| if (std.mem.eql(u8, ref, branch)) {
            cursor = commit;
            break :search;
        };
    }
    while (cursor) |commit| {
        try line.append(memory, commit);
        cursor = if (commit.parents.len > 0) commitOf(history, commit.parents[0]) else null;
    }
    std.mem.reverse(*const versioning.Commit, line.items);
    return line.items;
}

/// o commit de hash `hash` (inteiro ou abreviado) no histórico
pub fn commitOf(history: []const versioning.Commit, hash: []const u8) ?*const versioning.Commit {
    if (hash.len == 0) return null;
    for (history) |*commit| if (std.mem.startsWith(u8, commit.hash, hash)) return commit;
    return null;
}

/// a evolução ao longo da principal: em cada commit, a massa vazia e os números das entregas (lê do histórico)
pub fn evolution(memory: std.mem.Allocator, io: std.Io, repo: versioning.Versioning, history: []const versioning.Commit) ![]const EvolutionPoint {
    var points: std.ArrayList(EvolutionPoint) = .empty;
    for (try principalLine(memory, history)) |commit| {
        var empty_mass: ?f64 = null;
        if (repo.fileAt(commit.hash, aircraft_path) catch null) |text| {
            if (aircraftOf(memory, text)) |read| empty_mass = params.dryMass(&read.plane).m else |_| {}
        }
        var values: std.ArrayList(delivery.Value) = .empty;
        for (try deliveriesAt(memory, io, repo, commit.hash, "")) |item| try values.appendSlice(memory, item.valores);
        try points.append(memory, .{ .hash = commit.hash, .date = commit.date, .author = commit.author, .subject = commit.subject, .empty_mass = empty_mass, .values = values.items });
    }
    return points.items;
}

/// o primeiro número das entregas cujo nome tem `keyword` (sem diferenciar maiúsculas), ponto a ponto
pub fn seriesOf(memory: std.mem.Allocator, points: []const EvolutionPoint, keyword: []const u8) ![]const ?f64 {
    const out = try memory.alloc(?f64, points.len);
    for (points, out) |point, *slot| {
        slot.* = null;
        for (point.values) |entry| if (std.ascii.indexOfIgnoreCase(entry.name, keyword) != null) {
            slot.* = entry.value;
            break;
        };
    }
    return out;
}

// ------------------------------------------------------------------ grafo das variantes

/// uma linha do grafo: uma variante
pub const Lane = struct { branch: []const u8, variant: ?*const versioning.Variant };

/// uma bolinha do grafo: um commit, a linha (variante) e a coluna (a ordem no tempo, da esquerda para a direita)
pub const Node = struct { commit: *const versioning.Commit, row: usize, column: usize };

/// o grafo tipo git-flow
pub const Graph = struct {
    lanes: []const Lane,
    nodes: []const Node,
    columns: usize,

    /// a bolinha do commit `hash`
    pub fn nodeOf(graph: Graph, hash: []const u8) ?*const Node {
        for (graph.nodes) |*node| if (std.mem.startsWith(u8, node.commit.hash, hash)) return node;
        return null;
    }
};

/// monta o grafo: a principal na primeira linha, depois cada variante (as arquivadas só com `show_archived`); cada
/// commit fica na linha da primeira variante que chega nele pelo primeiro pai
pub fn lanes(memory: std.mem.Allocator, history: []const versioning.Commit, variants: []const versioning.Variant, show_archived: bool) !Graph {
    var rows: std.ArrayList(Lane) = .empty;
    for (variants) |*variant| if (std.mem.eql(u8, variant.name, versioning.principal)) try rows.append(memory, .{ .branch = variant.name, .variant = variant });
    for (variants) |*variant| {
        if (std.mem.eql(u8, variant.name, versioning.principal)) continue;
        if (variant.archived and !show_archived) continue;
        try rows.append(memory, .{ .branch = variant.name, .variant = variant });
    }
    const owner = try memory.alloc(?usize, history.len);
    @memset(owner, null);
    for (rows.items, 0..) |lane, row| {
        const variant = lane.variant orelse continue;
        var cursor: ?*const versioning.Commit = commitOf(history, variant.commit);
        while (cursor) |commit| {
            const index = (@intFromPtr(commit) - @intFromPtr(history.ptr)) / @sizeOf(versioning.Commit);
            if (owner[index] != null) break;
            owner[index] = row;
            cursor = if (commit.parents.len > 0) commitOf(history, commit.parents[0]) else null;
        }
    }
    var nodes: std.ArrayList(Node) = .empty;
    var column: usize = 0;
    var index = history.len;
    while (index > 0) { // o histórico vem do mais novo ao mais velho; a coluna 0 é o mais velho
        index -= 1;
        const row = owner[index] orelse continue; // de uma variante escondida
        try nodes.append(memory, .{ .commit = &history[index], .row = row, .column = column });
        column += 1;
    }
    return .{ .lanes = rows.items, .nodes = nodes.items, .columns = column };
}

// ------------------------------------------------------------------ comparar

/// um número nas duas versões (nulo: não tem naquela)
pub const Difference = struct { name: []const u8, before: ?f64, after: ?f64 };

/// os campos do avião que mudaram de `before` para `after` (commits ou variantes)
pub fn aircraftChanges(memory: std.mem.Allocator, repo: versioning.Versioning, before: []const u8, after: []const u8) ![]const field_merge.Change {
    const old = (repo.fileAt(before, aircraft_path) catch null) orelse ".{}";
    const new = (repo.fileAt(after, aircraft_path) catch null) orelse ".{}";
    return field_merge.diffText(memory, old, new) catch &.{};
}

/// a massa vazia e os números das entregas nas duas versões
pub fn compareNumbers(memory: std.mem.Allocator, io: std.Io, repo: versioning.Versioning, before: []const u8, after: []const u8) ![]const Difference {
    var out: std.ArrayList(Difference) = .empty;
    try out.append(memory, .{ .name = "Massa vazia", .before = emptyMassAt(memory, repo, before), .after = emptyMassAt(memory, repo, after) });
    const old = try deliveriesAt(memory, io, repo, before, "");
    const new = try deliveriesAt(memory, io, repo, after, "");
    for (new) |item| for (item.valores) |entry| try out.append(memory, .{ .name = entry.name, .before = valueIn(old, entry.name), .after = entry.value });
    for (old) |item| for (item.valores) |entry| if (valueIn(new, entry.name) == null) try out.append(memory, .{ .name = entry.name, .before = entry.value, .after = null });
    return out.items;
}

fn emptyMassAt(memory: std.mem.Allocator, repo: versioning.Versioning, revision: []const u8) ?f64 {
    const text = (repo.fileAt(revision, aircraft_path) catch null) orelse return null;
    const read = aircraftOf(memory, text) catch return null;
    return params.dryMass(&read.plane).m;
}

fn valueIn(deliveries: []const delivery.Delivery, name: []const u8) ?f64 {
    for (deliveries) |item| if (item.value(name)) |found| return found;
    return null;
}

test "grafo: a principal na primeira linha e cada variante na dela" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    // c3 (variante/leve) ← c2 (main) ← c1
    const history = [_]versioning.Commit{
        .{ .hash = "c3", .parents = &.{"c2"}, .author = "ana", .date = "", .signer = "", .signature = .unsigned, .refs = &.{"variante/leve"}, .subject = "" },
        .{ .hash = "c2", .parents = &.{"c1"}, .author = "vitor", .date = "", .signer = "", .signature = .unsigned, .refs = &.{"main"}, .subject = "" },
        .{ .hash = "c1", .parents = &.{}, .author = "vitor", .date = "", .signer = "", .signature = .unsigned, .refs = &.{}, .subject = "" },
    };
    const variants = [_]versioning.Variant{
        .{ .name = "variante/leve", .commit = "c3", .author = "ana", .date = "", .subject = "", .signature = .unsigned, .current = false, .archived = false },
        .{ .name = "main", .commit = "c2", .author = "vitor", .date = "", .subject = "", .signature = .unsigned, .current = true, .archived = false },
    };
    const graph = try lanes(memory, &history, &variants, false);
    try std.testing.expectEqual(@as(usize, 2), graph.lanes.len);
    try std.testing.expectEqualStrings("main", graph.lanes[0].branch);
    try std.testing.expectEqual(@as(usize, 1), graph.nodeOf("c3").?.row);
    try std.testing.expectEqual(@as(usize, 0), graph.nodeOf("c1").?.row);
    try std.testing.expectEqual(@as(usize, 2), graph.nodeOf("c3").?.column);
    const line = try principalLine(memory, &history);
    try std.testing.expectEqual(@as(usize, 2), line.len);
}
