//! O que a esquerda do aeroopt mostra do problema sem desenhar nada: os nomes dos métodos de cada etapa, as
//! categorias, os resumos ao lado dos botões e o "isolar" de um grupo de variáveis (separado da tela para os testes
//! rodarem sem janela).
const std = @import("std");
const design = @import("design");
const registry = design.registry;
const problem_mod = @import("problem.zig");
const inputs = @import("inputs.zig");

const Problem = problem_mod.Problem;

/// uma parte do problema: um botão da esquerda e o submenu dele
pub const Part = enum {
    score,
    variables,
    settings,

    /// o texto do botão
    pub fn caption(part: Part) [:0]const u8 {
        return switch (part) {
            .score => "Pontuação…",
            .variables => "Variáveis…",
            .settings => "Configuração…", // o fluxo da otimização, no editor de blocos
        };
    }

    /// o título do submenu
    pub fn title(part: Part) [:0]const u8 {
        return switch (part) {
            .score => "Pontuação: o arquivo do regulamento ou um objetivo simples",
            .variables => "Variáveis e restrições: o que a busca escolhe (livre, limites ou a lista marcada) e o que o avião cumpre",
            .settings => "Configuração: o fluxo da otimização",
        };
    }
};

/// um método: a chave que o `.opt.json` guarda e o nome na tela
pub const Method = struct { key: []const u8, label: [:0]const u8 };

pub const configuration_methods = [_]Method{
    .{ .key = "gerações", .label = "algoritmo genético" },
    .{ .key = "cma-es", .label = "CMA-ES" },
    .{ .key = "de", .label = "evolução diferencial" },
    .{ .key = "todas", .label = "todas as combinações" },
};
pub const fly_methods = [_]Method{
    .{ .key = "buscar", .label = "gerações" },
    .{ .key = "cma-es", .label = "CMA-ES" },
    .{ .key = "de", .label = "evolução diferencial" },
    .{ .key = "coordenadas", .label = "coordenadas" },
    .{ .key = "conferir", .label = "só conferir" },
    .{ .key = "desligada", .label = "desligada" },
};
pub const surface_methods = [_]Method{
    .{ .key = "coordenadas", .label = "coordenadas" },
    .{ .key = "gerações", .label = "gerações" },
    .{ .key = "cma-es", .label = "CMA-ES" },
    .{ .key = "de", .label = "evolução diferencial" },
};
/// a decolagem de cada avião: a simplificada (o profundor acionado num ponto fixo, uma simulação por massa), a
/// completa (a busca do acionamento da aba Missão em cada massa) ou só a corrida calculada
pub const takeoff_methods = [_]Method{ .{ .key = "6gdl_simples", .label = "6GDL simplificada" }, .{ .key = "6gdl", .label = "6GDL completa" }, .{ .key = "pista", .label = "pista" } };
/// o método da decolagem quando o problema não diz
pub const takeoff_default = "6gdl_simples";
/// as pontuações que vêm com o programa: os objetivos simples e os regulamentos da pasta `pontuacao/` (um arquivo
/// de fora entra pela última opção, com o nome digitado)
pub const scoring_choices = [_]Method{
    .{ .key = "MTOW", .label = "maior MTOW" },
    .{ .key = "EE", .label = "eficiência estrutural (EE)" },
    .{ .key = "sae_br_2026_micro", .label = "SAE Brasil 2026 Micro" },
    .{ .key = "sae_br_2026_regular", .label = "SAE Brasil 2026 Regular" },
    .{ .key = "", .label = "outro arquivo (.toml)" },
};
/// as opções do algoritmo genético (as do AeroGA): a primeira de cada lista é a da configuração especializada
pub const ga_selections = [_]Method{ .{ .key = "torneio", .label = "torneio (o melhor de k sorteados)" }, .{ .key = "posição", .label = "posição (peso pela ordem)" }, .{ .key = "roleta", .label = "roleta (peso pela nota)" } };
pub const ga_crossovers = [_]Method{ .{ .key = "sbx", .label = "SBX (filho perto de um dos pais)" }, .{ .key = "1 ponto", .label = "1 ponto de corte" }, .{ .key = "2 pontos", .label = "2 pontos de corte" } };
pub const ga_mutations = [_]Method{ .{ .key = "polinomial", .label = "polinomial (passo de Deb)" }, .{ .key = "gaussiana", .label = "gaussiana (passo normal)" } };
pub const ga_curves = [_]Method{ .{ .key = "reta", .label = "reta (da sorteada a 0 no fim)" }, .{ .key = "sigmoide invertida", .label = "sigmoide invertida (cai no meio)" }, .{ .key = "sigmoide", .label = "sigmoide (sobe no meio)" }, .{ .key = "desligada", .label = "desligada (mutação fixa)" } };
/// o que a condição de uma busca mede (bloco "Se …" do fluxo), contado só dentro da busca
pub const condition_measures = [_]Method{
    .{ .key = "avaliados", .label = "aviões avaliados" },
    .{ .key = "gerações", .label = "gerações" },
    .{ .key = "fecham", .label = "aviões que fecham" },
    .{ .key = "fecham_geração", .label = "% que fecha na última geração" },
    .{ .key = "sem_melhora", .label = "gerações sem melhorar a nota" },
    .{ .key = "diversidade", .label = "diversidade da última geração" },
    .{ .key = "melhor", .label = "melhor nota" },
};
pub const condition_ops = [_]Method{ .{ .key = ">=", .label = "≥" }, .{ .key = ">", .label = ">" }, .{ .key = "<=", .label = "≤" }, .{ .key = "<", .label = "<" }, .{ .key = "==", .label = "=" } };
pub const condition_joins = [_]Method{ .{ .key = "só", .label = "só a primeira" }, .{ .key = "e", .label = "e" }, .{ .key = "ou", .label = "ou" }, .{ .key = "e não", .label = "e não" } };
pub const yes_no = [_]Method{ .{ .key = "sim", .label = "sim" }, .{ .key = "não", .label = "não" } };

pub const sensitivity_methods = [_]Method{ .{ .key = "local", .label = "modelo local" }, .{ .key = "eixos", .label = "um por vez" }, .{ .key = "morris", .label = "Morris" } };

/// um problema antigo que marcava categorias (`params.categorias`: monoplano, biplano, tandem, asa voadora) passa a
/// ter a variável de lista "categoria" livre com elas; as outras marcas antigas saem
pub fn migrateCategories(memory: std.mem.Allocator, opened: *Problem) !void {
    const marked = opened.param("categorias") orelse return;
    if (opened.params == .object) _ = opened.params.object.orderedRemove("categorias");
    if (marked != .array or opened.variable("wing.category") != null) return;
    var options: std.ArrayList([]const u8) = .empty;
    for (marked.array.items) |item| if (item == .string) for (inputs.categories) |known| if (std.mem.eql(u8, known, item.string)) try options.append(memory, known);
    if (options.items.len == 0) return;
    const item = inputs.find("wing.category").?;
    const grown = try memory.alloc(problem_mod.Variable, opened.variables.len + 1);
    @memcpy(grown[0..opened.variables.len], opened.variables);
    grown[opened.variables.len] = .{ .key = item.key, .kind = .list, .options = options.items, .group = item.group.label(), .free = true };
    opened.variables = grown;
}

test "as categorias antigas viram a variável categoria" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var opened = try problem_mod.parse(arena.allocator(), "{\"variables\":[],\"params\":{\"categorias\":[\"monoplano\",\"asa alta\",\"tandem\"]}}");
    try migrateCategories(arena.allocator(), &opened);
    const variable = opened.variable("wing.category").?;
    try std.testing.expect(variable.free and variable.options.len == 2);
    try std.testing.expectEqualStrings("tandem", variable.options[1]);
    try std.testing.expect(opened.param("categorias") == null);
}

/// isola um grupo: as numéricas dele ficam livres e as dos outros presas (`null`: todas presas); as listas não
/// mudam
pub fn isolate(opened: *Problem, group: ?inputs.Group) void {
    for (opened.variables) |*variable| {
        if (variable.kind == .list) continue;
        variable.free = group != null and inputs.groupOf(variable) == group.?;
    }
}

/// as opções de um menu de métodos no formato do raygui ("a;b;c"), montadas na compilação
pub fn choiceList(comptime methods: []const Method) [:0]const u8 {
    comptime {
        var joined: [:0]const u8 = "";
        for (methods, 0..) |method, i| joined = joined ++ (if (i > 0) ";" else "") ++ method.label;
        return joined;
    }
}

pub fn methodIndex(methods: []const Method, key: []const u8) i32 {
    for (methods, 0..) |method, i| if (std.mem.eql(u8, method.key, key)) return @intCast(i);
    return 0;
}

pub fn methodLabel(methods: []const Method, key: []const u8) []const u8 {
    for (methods) |method| if (std.mem.eql(u8, method.key, key)) return method.label;
    return key;
}

pub fn section_of(opened: *const Problem, name: []const u8) ?std.json.ObjectMap {
    const value = opened.param(name) orelse return null;
    return if (value == .object) value.object else null;
}

/// o grupo `name` de um objeto do problema (ex.: `fases[k].etapas`), nulo se faltar
pub fn section_of_object(object: std.json.ObjectMap, name: []const u8) ?std.json.ObjectMap {
    const value = object.get(name) orelse return null;
    return if (value == .object) value.object else null;
}

pub fn text(object: ?std.json.ObjectMap, key: []const u8, default: []const u8) []const u8 {
    const value = (object orelse return default).get(key) orelse return default;
    return if (value == .string) value.string else default;
}

pub fn number(object: ?std.json.ObjectMap, key: []const u8, default: f64) f64 {
    const value = (object orelse return default).get(key) orelse return default;
    return switch (value) {
        .integer => |integer| @floatFromInt(integer),
        .float => |float| float,
        else => default,
    };
}

pub fn boolean(object: ?std.json.ObjectMap, key: []const u8, default: bool) bool {
    const value = (object orelse return default).get(key) orelse return default;
    return if (value == .bool) value.bool else default;
}

/// um número curto ("1.4", "13", "0.025")
fn short(value: f64) ShortNumber {
    return .{ .value = value };
}

const ShortNumber = struct {
    value: f64,
    pub fn format(self: ShortNumber, out: *std.Io.Writer) std.Io.Writer.Error!void {
        if (self.value == @round(self.value) and @abs(self.value) < 1e9) return out.print("{d:.0}", .{self.value});
        var buffer: [32]u8 = undefined;
        const written = std.fmt.bufPrint(&buffer, "{d:.4}", .{self.value}) catch return out.print("{d}", .{self.value});
        var end = written.len;
        while (end > 0 and written[end - 1] == '0') end -= 1;
        try out.writeAll(written[0..end]);
    }
};

/// o resumo de uma parte do problema (o texto ao lado do botão), como a tela antiga mostrava
pub fn writeSummary(out: *std.Io.Writer, opened: *const Problem, part: Part) !void {
    switch (part) {
        .score => try out.print("{s}", .{methodLabel(&scoring_choices, opened.scoring)}),
        .variables => {
            var any = false;
            for (opened.variables) |variable| {
                if (!variable.free) continue;
                if (any) try out.writeAll("; ");
                any = true;
                const label = inputs.label(variable.key);
                if (variable.kind == .list) {
                    try out.print("{s}: ", .{label});
                    if (variable.options.len == 0) try out.writeAll("todos") else for (variable.options, 0..) |option, i| try out.print("{s}{s}", .{ if (i > 0) ", " else "", option });
                } else try out.print("{s} {f}…{f}", .{ label, short(variable.lower), short(variable.upper) });
            }
            if (!any) try out.writeAll("nenhuma livre: o avião como está");
        },
        .settings => {
            const stages = section_of(opened, "etapas");
            const search = text(stages, "configurações", "gerações");
            if (std.mem.eql(u8, search, "todas"))
                try out.writeAll("todas as combinações")
            else
                try out.print("{s}: {f} gerações × {f}", .{ methodLabel(&configuration_methods, search), short(number(stages, "gerações", 8)), short(number(stages, "população", 16)) });
            try writeStages(out, stages);
            const sensitivity = section_of(opened, "sensibilidade");
            if (boolean(sensitivity, "ligada", true))
                try out.print("; sensibilidade: {s}", .{methodLabel(&sensitivity_methods, text(sensitivity, "método", "local"))})
            else
                try out.writeAll("; sem sensibilidade");
        },
    }
}

/// as etapas de cada candidato de uma busca (voa, superfícies, decolagem), como "; voa: …; superfícies …"
fn writeStages(out: *std.Io.Writer, stages: ?std.json.ObjectMap) !void {
    try out.print("; voa: {s}", .{methodLabel(&fly_methods, text(stages, "voa", "buscar"))});
    if (std.mem.eql(u8, text(stages, "superfícies", "coordenadas"), "desligada"))
        try out.writeAll("; sem superfícies")
    else
        try out.print("; superfícies por {s} ({f} pontos)", .{ methodLabel(&surface_methods, text(stages, "superfícies", "coordenadas")), short(number(stages, "avaliações", 12)) });
    const takeoff = text(stages, "decolagem", takeoff_default);
    if (std.mem.eql(u8, takeoff, "6gdl_simples"))
        try out.print("; decolagem no 6GDL simplificada (acionamento em {f} m)", .{short(number(stages, "acionamento", 0))})
    else
        try out.print("; decolagem {s}", .{if (std.mem.eql(u8, takeoff, "6gdl")) "no 6GDL completa" else "só na pista"});
}

/// a condição ("Se …") da busca `phase`, como "para se aviões avaliados ≥ 64 e não aviões que fecham = 0"
pub fn writeCondition(out: *std.Io.Writer, opened: *const Problem, phase: usize) !void {
    const conditions = opened.param("condições") orelse return;
    if (conditions != .array) return;
    for (conditions.array.items) |item| {
        if (item != .object or number(item.object, "fase", -1) != @as(f64, @floatFromInt(phase))) continue;
        try out.print(" (para se {s} {s} {f}", .{ methodLabel(&condition_measures, text(item.object, "medida", "avaliados")), methodLabel(&condition_ops, text(item.object, "op", ">=")), short(number(item.object, "valor", 0)) });
        const join = text(item.object, "junção", "só");
        if (!std.mem.eql(u8, join, "só"))
            try out.print(" {s} {s} {s} {f}", .{ join, methodLabel(&condition_measures, text(item.object, "medida2", "fecham")), methodLabel(&condition_ops, text(item.object, "op2", "==")), short(number(item.object, "valor2", 0)) });
        try out.writeAll(")");
        return;
    }
}

/// as restrições ligadas, a geometria e a estabilidade (o resumo da aba Restrições das Variáveis)
pub fn writeConstraints(out: *std.Io.Writer, opened: *const Problem) !void {
    var any = false;
    for (opened.constraints) |constraint| {
        if (!constraint.active) continue;
        if (any) try out.writeAll("; ");
        any = true;
        try out.print("{s} {s} {f}", .{ registry.quantity(constraint.key).label, constraint.comparison.symbol(), short(constraint.value) });
    }
    if (!any) try out.writeAll("nenhuma ligada");
    const geometry = section_of(opened, "geometria");
    if (boolean(geometry, "ligada", false)) {
        try out.print("; geometria com rotação de {f}°", .{short(number(geometry, "rotação", 12))});
        if (boolean(geometry, "uma_peça", false)) try out.writeAll("; uma peça só");
    }
    const stability = section_of(opened, "estabilidade");
    if (boolean(stability, "ligada", false)) try out.print("; estabilidade até o nível {f}", .{short(number(stability, "nível", 2))});
}

test "resumos do problema Micro" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const sample =
        \\{"formato":"aeroopt/1","name":"teste","scoring":"sae","evaluator":"etapas",
        \\ "variables":[{"key":"wing.span","kind":"contínua","lo":1.4,"hi":1.85,"group":"asa","free":true},
        \\  {"key":"power.motor","kind":"lista","options":["A","B"],"group":"propulsão","free":true},
        \\  {"key":"tail.arm","kind":"contínua","lo":0.5,"hi":1.2,"group":"empenagem","free":true}],
        \\ "constraints":[{"key":"V_S","op":"≤","value":13,"active":true},{"key":"RC","op":"≥","value":1,"active":false}],
        \\ "params":{"geometria":{"ligada":true,"rotação":12},
        \\  "etapas":{"configurações":"gerações","população":16,"gerações":20,"voa":"buscar","superfícies":"de","avaliações":24,"decolagem":"6gdl"}}}
    ;
    var opened = try problem_mod.parse(arena.allocator(), sample);
    var buffer: [512]u8 = undefined;
    var out: std.Io.Writer = .fixed(&buffer);
    try writeSummary(&out, &opened, .variables);
    try std.testing.expectEqualStrings("envergadura 1.4…1.85; motor: A, B; braço da cauda 0.5…1.2", out.buffered());
    out = .fixed(&buffer);
    try writeConstraints(&out, &opened);
    try std.testing.expectEqualStrings("velocidade de estol ≤ 13; geometria com rotação de 12°", out.buffered());
    out = .fixed(&buffer);
    try writeSummary(&out, &opened, .settings);
    try std.testing.expectEqualStrings("algoritmo genético: 20 gerações × 16; voa: gerações; superfícies por evolução diferencial (24 pontos); decolagem no 6GDL completa; sensibilidade: modelo local", out.buffered());
    isolate(&opened, .wing);
    try std.testing.expect(opened.variable("wing.span").?.free and !opened.variable("tail.arm").?.free and opened.variable("power.motor").?.free);
}
