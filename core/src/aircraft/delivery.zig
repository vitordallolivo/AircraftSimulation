//! Entregas entre as áreas: o resultado que uma área passa adiante, com a impressão SHA-256 do que ela leu.
//!
//! As áreas (Aerodinâmica, Estabilidade, Desempenho, Cargas, Estruturas) são pessoas diferentes em PCs diferentes.
//! Quem roda uma análise e salva o avião grava no `.aero` (e na pasta do projeto) a parte
//! `entregas/<área>.zon`: o método, quem, quando, a mensagem, os números principais, as curvas em CSV e a impressão
//! do pedaço do avião que a análise leu. Quem vem depois usa a entrega sem rodar de novo; se o avião mudou naquele
//! pedaço, a impressão não bate e a entrega aparece desatualizada.
//!
//! Cada análise declara o que lê do avião e de quais entregas depende (`requirements`, como `deps`/`outs` do DVC).
//! Rodar não entrega sozinho: a entrega sai no "Salvar", com a impressão do avião na hora da rodada.
//!
//!     const print = try delivery.fingerprint(memory, json_do_aviao, delivery.requirementOf("wings").?.reads, "faixas");
//!     const estado = delivery.stateOf(memory, "envelope", entregas, json_do_aviao);  // .ready, .missing, .uses
const std = @import("std");
const core = @import("aerosim");
const aircraft = @import("aircraft.zig");
const aero_file = @import("aero_file.zig");

/// as áreas que entregam
pub const Area = enum {
    aerodinamica,
    estabilidade,
    desempenho,
    cargas,
    estruturas,

    /// o nome na tela
    pub fn label(area: Area) []const u8 {
        return switch (area) {
            .aerodinamica => "Aerodinâmica",
            .estabilidade => "Estabilidade",
            .desempenho => "Desempenho",
            .cargas => "Cargas",
            .estruturas => "Estruturas",
        };
    }
};

/// a pasta das entregas dentro do `.aero` e de `aerosim/` na pasta do projeto
pub const folder = "entregas";

/// o que uma análise lê e entrega
pub const Requirement = struct {
    /// o nome da análise (`manager.find`)
    analysis: []const u8,
    /// a área que entrega o resultado dela (nulo: a análise só usa, não entrega)
    delivers: ?Area,
    /// as chaves do avião que ela lê (as de primeiro nível do JSON do avião)
    reads: []const []const u8,
    /// as entregas de outras áreas que ela usa no lugar de rodar de novo
    uses: []const Area = &.{},
};

const aero_reads = [_][]const u8{ "surfaces", "fuselage", "booms", "boom", "environment", "Sref", "cref", "bref", "modifiers", "numerics" };
const stability_reads = aero_reads ++ [_][]const u8{ "mass", "propulsion", "tanks", "payload", "ballast", "design_cg", "design_cg_percents" };
const performance_reads = [_][]const u8{ "propulsion", "mass", "tanks", "payload", "ballast", "environment", "performance", "mission", "takeoff", "airfield", "gear", "power_limit", "shared_battery", "numerics" };
const loads_reads = aero_reads ++ [_][]const u8{ "mass", "gear", "payload", "tanks" };

/// o que cada análise lê e entrega (a ordem das áreas é a do fluxo do projeto)
pub const requirements = [_]Requirement{
    .{ .analysis = "wings", .delivers = .aerodinamica, .reads = &aero_reads },
    .{ .analysis = "stability", .delivers = .estabilidade, .reads = &stability_reads, .uses = &.{.aerodinamica} },
    .{ .analysis = "estabilidade_dinamica", .delivers = null, .reads = &stability_reads, .uses = &.{ .aerodinamica, .estabilidade } },
    .{ .analysis = "envelope", .delivers = .desempenho, .reads = &performance_reads, .uses = &.{ .aerodinamica, .estabilidade } },
    .{ .analysis = "thrust", .delivers = null, .reads = &performance_reads },
    .{ .analysis = "mission", .delivers = null, .reads = &performance_reads, .uses = &.{ .aerodinamica, .estabilidade } },
    .{ .analysis = "loads", .delivers = .cargas, .reads = &loads_reads, .uses = &.{.aerodinamica} },
    .{ .analysis = "verification", .delivers = .estruturas, .reads = &loads_reads, .uses = &.{.cargas} },
};

/// o que a análise `name` lê e entrega (nulo: ela não participa das entregas)
pub fn requirementOf(name: []const u8) ?*const Requirement {
    for (&requirements) |*requirement| if (std.mem.eql(u8, requirement.analysis, name)) return requirement;
    return null;
}

/// um número da entrega (o que a Visão e a Evolução mostram)
pub const Value = struct { name: []const u8, value: f64, unit: []const u8 = "" };

/// a entrega que uma usou, com a impressão que ela tinha (para saber se a de cima mudou depois)
pub const Used = struct { area: []const u8, impressao: []const u8 };

/// os textos de um gráfico entregue: o nome da curva em CSV, o título e os eixos
pub const Graph = struct { nome: []const u8, titulo: []const u8 = "", x: []const u8 = "", y: []const u8 = "" };

/// a entrega de uma área (a parte `entregas/<área>.zon`)
pub const Delivery = struct {
    area: []const u8 = "",
    analise: []const u8 = "",
    metodo: []const u8 = "",
    quem: []const u8 = "",
    quando: []const u8 = "",
    mensagem: []const u8 = "",
    /// SHA-256 (hexadecimal) do que a análise leu do avião e do método
    impressao: []const u8 = "",
    usa: []const Used = &.{},
    valores: []const Value = &.{},
    /// os nomes das curvas em CSV que vão junto (`entregas/<área>/<nome>.csv`)
    curvas: []const []const u8 = &.{},
    /// o título e os eixos de cada curva (as entregas antigas não têm)
    graficos: []const Graph = &.{},

    /// os textos do gráfico `name`, se a entrega os guardou
    pub fn graph(item: Delivery, name: []const u8) ?Graph {
        for (item.graficos) |entry| if (std.mem.eql(u8, entry.nome, name)) return entry;
        return null;
    }

    /// a área desta entrega (nula se o texto não é uma área conhecida)
    pub fn areaOf(item: Delivery) ?Area {
        return std.meta.stringToEnum(Area, item.area);
    }

    /// o número `name` da entrega
    pub fn value(item: Delivery, name: []const u8) ?f64 {
        for (item.valores) |entry| if (std.mem.eql(u8, entry.name, name)) return entry.value;
        return null;
    }
};

/// o nome da parte de uma área: `entregas/aerodinamica.zon`
pub fn partName(memory: std.mem.Allocator, area: Area) ![]const u8 {
    return std.fmt.allocPrint(memory, "{s}/{s}.zon", .{ folder, @tagName(area) });
}

/// o nome da parte de uma curva: `entregas/aerodinamica/polar.csv`
pub fn curvePartName(memory: std.mem.Allocator, area: Area, curve: []const u8) ![]const u8 {
    return std.fmt.allocPrint(memory, "{s}/{s}/{s}.csv", .{ folder, @tagName(area), curve });
}

/// a entrega em ZON (o texto da parte)
pub fn toZon(memory: std.mem.Allocator, item: Delivery) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(memory);
    try std.zon.stringify.serialize(item, .{}, &out.writer);
    try out.writer.writeByte('\n');
    return out.written();
}

/// lê o texto de uma entrega
pub fn parse(memory: std.mem.Allocator, text: []const u8) !Delivery {
    @setEvalBranchQuota(200_000);
    const source = try memory.dupeZ(u8, text);
    return std.zon.parse.fromSliceAlloc(Delivery, memory, source, null, .{ .ignore_unknown_fields = true });
}

/// as entregas entre as partes de um `.aero` (`name`, `data`), uma por área (a última vale)
pub fn collect(memory: std.mem.Allocator, parts: anytype) ![]const Delivery {
    var found: std.ArrayList(Delivery) = .empty;
    for (parts) |part| {
        if (!std.mem.startsWith(u8, part.name, folder ++ "/") or !std.mem.endsWith(u8, part.name, ".zon")) continue;
        if (std.mem.indexOfScalar(u8, part.name[folder.len + 1 ..], '/') != null) continue;
        const item = parse(memory, part.data) catch continue;
        if (item.areaOf() == null) continue;
        const index = for (found.items, 0..) |existing, i| {
            if (std.mem.eql(u8, existing.area, item.area)) break i;
        } else null;
        if (index) |i| found.items[i] = item else try found.append(memory, item);
    }
    return found.items;
}

/// a entrega da área `area`, se tem
pub fn find(deliveries: []const Delivery, area: Area) ?*const Delivery {
    for (deliveries) |*item| if (item.areaOf() == area) return item;
    return null;
}

/// a impressão SHA-256 (hexadecimal) do que se lê do avião: as chaves `reads` do JSON do avião, na ordem dada, e o
/// texto do método (`method`, com o refino); o mesmo avião e o mesmo método dão a mesma impressão em qualquer PC
pub fn fingerprint(memory: std.mem.Allocator, aircraft_json: []const u8, reads: []const []const u8, method: []const u8) ![64]u8 {
    var root = try std.json.parseFromSliceLeaky(std.json.Value, memory, aircraft_json, .{});
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    for (reads) |key| {
        hasher.update(key);
        hasher.update("=");
        const found = if (root == .object) root.object.getPtr(key) else null;
        if (found) |item| {
            dropColors(item);
            const text = try std.json.Stringify.valueAlloc(memory, item.*, .{});
            hasher.update(text);
        } else hasher.update("null");
        hasher.update("\n");
    }
    hasher.update("metodo=");
    hasher.update(method);
    var digest: [32]u8 = undefined;
    hasher.final(&digest);
    return std.fmt.bytesToHex(digest, .lower);
}

/// tira do JSON as cores das peças: pintar o avião não muda resultado nenhum
fn dropColors(value: *std.json.Value) void {
    switch (value.*) {
        .object => |*object| {
            _ = object.orderedRemove("color");
            for (object.values()) |*item| dropColors(item);
        },
        .array => |*array| for (array.items) |*item| dropColors(item),
        else => {},
    }
}

/// a situação de uma análise com as entregas que existem
pub const State = union(enum) {
    /// pode rodar (ou não depende de ninguém)
    ready,
    /// falta a entrega desta área
    missing: Area,
    /// usa a entrega desta área; `current` diz se o avião ainda é o que ela leu
    uses: struct { area: Area, delivery: *const Delivery, current: bool },
};

/// a entrega de `area` ainda vale para o avião `aircraft_json`? (refaz a impressão com o método dela)
pub fn isCurrent(memory: std.mem.Allocator, item: *const Delivery, aircraft_json: []const u8) bool {
    const area = item.areaOf() orelse return false;
    const requirement = for (&requirements) |*candidate| {
        if (candidate.delivers == area) break candidate;
    } else return false;
    const print = fingerprint(memory, aircraft_json, requirement.reads, item.metodo) catch return false;
    return std.mem.eql(u8, &print, item.impressao);
}

/// a situação da análise `analysis` (por área de que ela depende, a primeira que falta ou a primeira usada)
pub fn stateOf(memory: std.mem.Allocator, analysis: []const u8, deliveries: []const Delivery, aircraft_json: []const u8) State {
    const requirement = requirementOf(analysis) orelse return .ready;
    for (requirement.uses) |area| {
        const item = find(deliveries, area) orelse continue;
        return .{ .uses = .{ .area = area, .delivery = item, .current = isCurrent(memory, item, aircraft_json) } };
    }
    return .ready;
}

/// as entregas que ficaram desatualizadas (o avião mudou no que elas leram), para a faixa de "Mudanças"
pub fn outdated(memory: std.mem.Allocator, deliveries: []const Delivery, aircraft_json: []const u8) ![]const Area {
    var out: std.ArrayList(Area) = .empty;
    for (deliveries) |*item| if (!isCurrent(memory, item, aircraft_json)) if (item.areaOf()) |area| try out.append(memory, area);
    return out.items;
}

/// as partes de entrega do documento aberto (`entregas/...`), guardadas no `manager.Workspace` da tela: o "Salvar"
/// põe aqui o que rodou, leva para o `.aero` e abrir o arquivo traz de volta
pub const Store = struct {
    arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator),
    names: std.ArrayList([]const u8) = .empty,
    datas: std.ArrayList([]const u8) = .empty,
    /// sobe a cada mudança (quem mostra a situação refaz quando muda)
    version: u64 = 0,

    /// põe (ou troca) a parte `name`
    pub fn put(store: *Store, name: []const u8, data: []const u8) !void {
        store.version += 1;
        const memory = store.arena.allocator();
        const copy = try memory.dupe(u8, data);
        for (store.names.items, 0..) |existing, i| if (std.mem.eql(u8, existing, name)) {
            store.datas.items[i] = copy;
            return;
        };
        try store.names.append(memory, try memory.dupe(u8, name));
        try store.datas.append(memory, copy);
    }

    /// esquece tudo (outro avião aberto)
    pub fn clear(store: *Store) void {
        store.version += 1;
        store.names = .empty;
        store.datas = .empty;
        _ = store.arena.reset(.free_all);
    }

    /// o conteúdo da parte `name`, se tem
    pub fn part(store: *const Store, name: []const u8) ?[]const u8 {
        for (store.names.items, 0..) |existing, i| if (std.mem.eql(u8, existing, name)) return store.datas.items[i];
        return null;
    }

    /// as partes em pares (`name`, `data`), na memória de `memory`
    pub fn parts(store: *const Store, memory: std.mem.Allocator) ![]const aero_file.Part {
        const out = try memory.alloc(aero_file.Part, store.names.items.len);
        for (out, store.names.items, store.datas.items) |*item, name, data| item.* = .{ .name = name, .data = data };
        return out;
    }

    /// as entregas lidas das partes
    pub fn deliveries(store: *const Store, memory: std.mem.Allocator) ![]const Delivery {
        return collect(memory, try store.parts(memory));
    }

    /// guarda as partes de entrega de um documento aberto (as outras ficam de fora)
    pub fn restore(store: *Store, document_parts: []const aero_file.Part) !void {
        store.clear();
        for (document_parts) |item| if (std.mem.startsWith(u8, item.name, folder ++ "/")) try store.put(item.name, item.data);
    }
};

/// a impressão do avião `plane` (o mesmo texto em qualquer PC: o avião lido, escrito de novo em JSON)
pub fn fingerprintAircraft(memory: std.mem.Allocator, plane: *const aircraft.Aircraft, reads: []const []const u8, method: []const u8) ![64]u8 {
    const json = try std.json.Stringify.valueAlloc(memory, plane.*, .{ .emit_null_optional_fields = false });
    return fingerprint(memory, json, reads, method);
}

/// os nomes das derivadas que a tabela aerodinâmica aceita (os campos de `core.types.AeroTable`)
pub const table_derivatives = [_][]const u8{ "CYb", "Clb", "Cnb", "CYp", "Clp", "Cnp", "CLq", "Cmq", "CYr", "Clr", "Cnr", "CLde", "Cmde", "Clda", "Cnda", "CYdr", "Cldr", "Cndr" };

/// a polar entregue pela Aerodinâmica (CSV `alpha_graus,CL,CD,Cm`) como a tabela do avião (`sim.aero_table`), com as
/// derivadas da entrega da Estabilidade, se tem (os números com o nome do campo da tabela, ex.: `Cmq`)
pub fn tableData(memory: std.mem.Allocator, csv: []const u8, reference: [3]f64, stability: ?*const Delivery) !aircraft.AeroTableData {
    var alpha: std.ArrayList(f64) = .empty;
    var lift: std.ArrayList(f64) = .empty;
    var drag: std.ArrayList(f64) = .empty;
    var moment: std.ArrayList(f64) = .empty;
    var lines = std.mem.tokenizeAny(u8, csv, "\r\n");
    while (lines.next()) |line| {
        var fields = std.mem.tokenizeAny(u8, line, ",; \t");
        var numbers: [4]f64 = .{ 0, 0, 0, 0 };
        var filled: usize = 0;
        while (fields.next()) |field| {
            if (filled == 4) break;
            numbers[filled] = std.fmt.parseFloat(f64, field) catch break;
            filled += 1;
        }
        if (filled < 3) continue; // o cabeçalho ou uma linha quebrada
        if (alpha.items.len == core.limits.max_tab) return error.TooManyPoints;
        if (alpha.items.len > 0 and numbers[0] <= alpha.items[alpha.items.len - 1]) return error.AlphaNotIncreasing;
        try alpha.append(memory, numbers[0]);
        try lift.append(memory, numbers[1]);
        try drag.append(memory, numbers[2]);
        try moment.append(memory, numbers[3]);
    }
    if (alpha.items.len < 2) return error.TooFewPoints;
    var derivatives: std.ArrayList(aircraft.NamedValue) = .empty;
    if (stability) |item| for (table_derivatives) |name| if (item.value(name)) |number| try derivatives.append(memory, .{ .name = name, .value = number });
    return .{ .alpha = alpha.items, .CL = lift.items, .CD = drag.items, .Cm = moment.items, .ref = reference, .derivatives = derivatives.items };
}

test "a impressão muda só quando muda o que a análise lê" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const reads = requirementOf("wings").?.reads;
    const base = try fingerprint(memory, "{\"surfaces\":[{\"x\":0.1}],\"mass\":{\"base_mass\":3}}", reads, "faixas");
    const other_mass = try fingerprint(memory, "{\"surfaces\":[{\"x\":0.1}],\"mass\":{\"base_mass\":4}}", reads, "faixas");
    const other_wing = try fingerprint(memory, "{\"surfaces\":[{\"x\":0.2}],\"mass\":{\"base_mass\":3}}", reads, "faixas");
    const other_method = try fingerprint(memory, "{\"surfaces\":[{\"x\":0.1}],\"mass\":{\"base_mass\":3}}", reads, "linha sustentadora");
    try std.testing.expectEqualStrings(&base, &other_mass); // a Aerodinâmica não lê a massa
    const painted = try fingerprint(memory, "{\"surfaces\":[{\"color\":\"#ff0000\",\"x\":0.1}],\"mass\":{\"base_mass\":3}}", reads, "faixas");
    try std.testing.expectEqualStrings(&base, &painted); // pintar não desatualiza a entrega
    try std.testing.expect(!std.mem.eql(u8, &base, &other_wing));
    try std.testing.expect(!std.mem.eql(u8, &base, &other_method));
}

test "a entrega vai para ZON e volta; a situação do Desempenho segue a da Aerodinâmica" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const plane = "{\"surfaces\":[{\"x\":0.1}]}";
    const print = try fingerprint(memory, plane, requirementOf("wings").?.reads, "faixas");
    const item: Delivery = .{
        .area = "aerodinamica",
        .analise = "wings",
        .metodo = "faixas",
        .quem = "ana",
        .quando = "2026-12-20T12:00:00Z",
        .mensagem = "asa final",
        .impressao = &print,
        .valores = &.{.{ .name = "CLmax", .value = 1.42 }},
        .curvas = &.{"polar"},
    };
    const text = try toZon(memory, item);
    const parts = [_]struct { name: []const u8, data: []const u8 }{.{ .name = try partName(memory, .aerodinamica), .data = text }};
    const deliveries = try collect(memory, &parts);
    try std.testing.expectEqual(@as(usize, 1), deliveries.len);
    try std.testing.expectEqual(@as(?f64, 1.42), deliveries[0].value("CLmax"));

    const now = stateOf(memory, "envelope", deliveries, plane);
    try std.testing.expect(now == .uses and now.uses.current and now.uses.area == .aerodinamica);
    const later = stateOf(memory, "envelope", deliveries, "{\"surfaces\":[{\"x\":0.3}]}");
    try std.testing.expect(later == .uses and !later.uses.current);
    try std.testing.expect(stateOf(memory, "envelope", &.{}, plane) == .ready);
}

test "a polar em CSV vira a tabela do avião, com as derivadas da Estabilidade" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const stability: Delivery = .{ .area = "estabilidade", .valores = &.{ .{ .name = "Cmq", .value = -12.5 }, .{ .name = "margem", .value = 0.12 } } };
    const table = try tableData(memory, "alpha,CL,CD,Cm\n-4,-0.1,0.02,0.05\n0,0.3,0.018,0.0\n8,1.1,0.05,-0.08\n", .{ 0.1, 0, 0 }, &stability);
    try std.testing.expectEqual(@as(usize, 3), table.alpha.len);
    try std.testing.expectEqual(@as(f64, 1.1), table.CL[2]);
    try std.testing.expectEqual(@as(usize, 1), table.derivatives.len);
    try std.testing.expectError(error.AlphaNotIncreasing, tableData(memory, "0,0.3,0.02\n0,0.4,0.02\n", .{ 0, 0, 0 }, null));
}
