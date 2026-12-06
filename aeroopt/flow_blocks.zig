//! O fluxo da otimização em blocos: o mesmo editor da pontuação, com uma biblioteca que mostra o que a rodada faz,
//! na ordem: as variáveis livres entram na Busca, cada candidato é montado, passa pelas etapas que estiverem no
//! fluxo, ganha a Nota (com a Penalidade, se houver) e a busca fica com a maior. Tirar um bloco desliga a etapa;
//! tirar uma variável a deixa no valor do avião. Assim dá para montar uma rodada mais simples (só a asa, sem
//! restrições, outro método de busca) vendo o que roda.
//!
//! O fluxo não guarda nada à parte: ele é feito a partir do problema (`fromProblem`) e escrito de volta nele
//! (`toProblem`): variáveis, `params.etapas`, a pontuação e o `solver`. O desenho (onde cada bloco está) vai junto,
//! em `params.fluxo`, só para abrir igual da próxima vez.
const std = @import("std");
const core = @import("aerosim");
const problem_mod = @import("problem.zig");
const inputs = @import("inputs.zig");
const summary = @import("summary.zig");

const blocks = core.blocks;
const Value = std.json.Value;
const Problem = problem_mod.Problem;

/// os nomes de uma lista de métodos, na ordem (as opções de um parâmetro de escolha)
fn labelsOf(comptime methods: []const summary.Method) []const []const u8 {
    comptime {
        var labels: [methods.len][]const u8 = undefined;
        for (methods, &labels) |method, *label| label.* = method.label;
        const final = labels;
        return &final;
    }
}

/// o voa sem a opção "desligada" (desligar é tirar o bloco)
const fly_choices = blk: {
    var count = 0;
    for (summary.fly_methods) |method| count += @intFromBool(!std.mem.eql(u8, method.key, "desligada"));
    var kept: [count]summary.Method = undefined;
    var k = 0;
    for (summary.fly_methods) |method| if (!std.mem.eql(u8, method.key, "desligada")) {
        kept[k] = method;
        k += 1;
    };
    break :blk kept;
};

const not_yet = " Ainda não roda nesta versão: o fluxo guarda a escolha para quando a etapa chegar.";

const kinds = [_]blocks.Kind{
    .{ .id = "variavel", .label = "Variável livre", .group = "Variáveis", .outputs = &.{"valor"}, .help = "Uma entrada do avião que a busca muda entre o mínimo e o máximo. Ligue na Busca. Numa lista (motor, perfil...) a busca escolhe entre as opções, e os limites não contam.", .params = &.{
        .{ .name = "entrada", .label = "entrada do avião", .kind = .path, .default = "wing.span" },
        .{ .name = "minimo", .label = "mínimo", .default = "1" },
        .{ .name = "maximo", .label = "máximo", .default = "3" },
    } },
    .{ .id = "busca", .label = "Busca", .group = "Busca", .variadic = "variável", .outputs = &.{"candidatos"}, .help = "Escolhe os valores das variáveis ligadas, geração por geração, e manda cada avião para a avaliação.", .params = &.{
        .{ .name = "metodo", .label = "método", .kind = .choice, .choices = labelsOf(&summary.configuration_methods), .default = summary.configuration_methods[0].label },
        .{ .name = "populacao", .label = "aviões por geração", .default = "16" },
        .{ .name = "geracoes", .label = "gerações", .default = "8" },
        .{ .name = "semente", .label = "semente (a mesma semente repete a rodada)", .default = "1" },
    } },
    .{ .id = "montar", .label = "Montar o avião", .group = "Avaliação", .inputs = &.{"candidatos"}, .outputs = &.{"avião"}, .requires = &.{"asa"}, .provides = &.{"avião montado"}, .help = "Põe os valores nos rascunhos do projeto, guarda a asa e a empenagem e acha o ponto de projeto: o MTOW na pista, o peso vazio e a bateria." },
    .{ .id = "voa", .label = "Voa (eficiência e carga)", .group = "Avaliação", .inputs = &.{"avião"}, .outputs = &.{"avião"}, .requires = &.{ "avião montado", "asa" }, .provides = &.{"eficiência e carga"}, .help = "Busca a eficiência e a carga com que o avião voa." ++ not_yet, .params = &.{
        .{ .name = "metodo", .label = "método", .kind = .choice, .choices = labelsOf(&fly_choices), .default = fly_choices[0].label },
    } },
    .{ .id = "superficies", .label = "Superfícies", .group = "Avaliação", .inputs = &.{"avião"}, .outputs = &.{"avião"}, .requires = &.{ "avião montado", "cauda" }, .provides = &.{"cauda dimensionada"}, .help = "Ajusta as superfícies de cauda para a estabilidade." ++ not_yet, .params = &.{
        .{ .name = "metodo", .label = "método", .kind = .choice, .choices = labelsOf(&summary.surface_methods), .default = summary.surface_methods[0].label },
        .{ .name = "avaliacoes", .label = "avaliações", .default = "12" },
    } },
    .{ .id = "decolagem", .label = "Decolagem", .group = "Avaliação", .inputs = &.{"avião"}, .outputs = &.{"avião"}, .requires = &.{ "avião montado", "asa", "controle", "motor" }, .provides = &.{"decolagem"}, .help = "Confere a decolagem no 6GDL. A corrida na pista é sempre calculada (ela dá o MTOW)." ++ not_yet, .params = &.{
        .{ .name = "metodo", .label = "método", .kind = .choice, .choices = labelsOf(&summary.takeoff_methods), .default = summary.takeoff_methods[0].label },
    } },
    .{ .id = "restricoes", .label = "Restrições do problema", .group = "Avaliação", .inputs = &.{"avião"}, .outputs = &.{"avião"}, .requires = &.{"avião montado"}, .help = "Confere as restrições ligadas no menu Restrições (quem não cumpre perde a penalidade). Sem este bloco valem só as do projeto." },
    .{ .id = "nota", .label = "Nota", .group = "Nota", .inputs = &.{"avião"}, .outputs = &.{"nota"}, .requires = &.{"avião montado"}, .help = "A nota de cada avião: um objetivo simples ou a pontuação de um regulamento (a do menu Pontuação).", .params = &.{
        .{ .name = "pontuacao", .label = "pontuação", .kind = .choice, .choices = labelsOf(&summary.scoring_choices), .default = summary.scoring_choices[0].label },
        .{ .name = "arquivo", .label = "arquivo (só com \"outro arquivo\")", .kind = .text, .default = "" },
    } },
    .{ .id = "penalidade", .label = "Penalidade", .group = "Nota", .inputs = &.{"nota"}, .outputs = &.{"nota"}, .help = "Tira este valor da nota para cada motivo de não fechar e para cada condição do regulamento que falha. Sem o bloco, nada é tirado.", .params = &.{
        .{ .name = "por_motivo", .label = "por motivo", .default = "10" },
    } },
    .{ .id = "objetivo", .label = "Maior nota", .group = "Nota", .inputs = &.{"nota"}, .outputs = &.{"melhor avião"}, .provides = &.{"melhor avião"}, .help = "A busca fica com os aviões de maior nota, e a próxima geração sai deles." },
    .{ .id = "sensibilidade", .label = "Sensibilidade", .group = "Depois", .inputs = &.{"melhor avião"}, .outputs = &.{}, .requires = &.{"melhor avião"}, .help = "No fim, mede quanto a nota do melhor avião muda com cada variável (a aba Sensibilidade).", .params = &.{
        .{ .name = "metodo", .label = "método", .kind = .choice, .choices = labelsOf(&summary.sensitivity_methods), .default = summary.sensitivity_methods[0].label },
        .{ .name = "passo", .label = "passo (% da faixa)", .default = "10" },
    } },
};

/// a biblioteca do fluxo
pub const library = blocks.Library{ .kinds = &kinds };

/// as chaves das entradas do avião, na ordem do catálogo (os caminhos do bloco Variável)
pub const input_keys = blk: {
    var keys: [inputs.all.len][]const u8 = undefined;
    for (inputs.all, &keys) |input, *key| key.* = input.key;
    break :blk keys;
};

/// os nomes das entradas, na mesma ordem
pub const input_labels = blk: {
    var labels: [inputs.all.len][]const u8 = undefined;
    for (inputs.all, &labels) |input, *label| label.* = if (input.unit.len > 0) input.label ++ " (" ++ input.unit ++ ")" else input.label;
    break :blk labels;
};

fn keyOf(methods: []const summary.Method, label: []const u8) []const u8 {
    for (methods) |method| if (std.mem.eql(u8, method.label, label)) return method.key;
    return methods[0].key;
}

fn numberText(memory: std.mem.Allocator, value: f64) ![]const u8 {
    return std.fmt.allocPrint(memory, "{d}", .{value});
}

fn parsed(text: []const u8, default: f64) f64 {
    const value = std.fmt.parseFloat(f64, std.mem.trim(u8, text, " ")) catch return default;
    return if (std.math.isFinite(value)) value else default;
}

/// o fluxo de um problema: as variáveis livres, a busca, as etapas ligadas, a nota e o que vem depois. Os blocos
/// vão para onde estavam em `params.fluxo` (o mesmo tipo e, nas variáveis, a mesma entrada)
pub fn fromProblem(gpa: std.mem.Allocator, problem: *const Problem) (blocks.Error || error{NoSpaceLeft})!blocks.Graph {
    var graph = blocks.Graph.init(gpa, &library);
    errdefer graph.deinit();
    var buffer: [64]u8 = undefined;
    const stages = summary.section_of(problem, "etapas");
    const sensitivity = summary.section_of(problem, "sensibilidade");
    const column: f32 = 240;

    // a busca e as variáveis à esquerda dela
    const search = try graph.add("busca", column, 0);
    try graph.setParam(search, "metodo", summary.methodLabel(&summary.configuration_methods, summary.text(stages, "configurações", "gerações")));
    try graph.setParam(search, "populacao", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(stages, "população", 16)}));
    try graph.setParam(search, "geracoes", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(stages, "gerações", 8)}));
    const seed: f64 = if (problem.solver == .object) if (problem.solver.object.get("seed")) |value| switch (value) {
        .integer => |x| @floatFromInt(x),
        .float => |x| x,
        else => 1,
    } else 1 else 1;
    try graph.setParam(search, "semente", try std.fmt.bufPrint(&buffer, "{d}", .{seed}));
    var row: f32 = 0;
    for (problem.variables) |variable| {
        if (!variable.free) continue;
        const node = try graph.add("variavel", 0, row);
        try graph.setParam(node, "entrada", variable.key);
        try graph.setParam(node, "minimo", try std.fmt.bufPrint(&buffer, "{d}", .{variable.lower}));
        try graph.setParam(node, "maximo", try std.fmt.bufPrint(&buffer, "{d}", .{variable.upper}));
        try graph.connect(node, 0, search, 255); // além das que existem: a entrada livre
        row += 110;
    }

    // a corrente: montar → etapas ligadas → nota → penalidade → maior nota → sensibilidade
    var previous = try graph.add("montar", 2 * column, 0);
    try graph.connect(search, 0, previous, 0);
    var x: f32 = 3 * column;
    var y: f32 = 0;
    const Chain = struct {
        fn next(chain_graph: *blocks.Graph, from: u32, id: []const u8, at_x: *f32, at_y: *f32) blocks.Error!u32 {
            const node = try chain_graph.add(id, at_x.*, at_y.*);
            try chain_graph.connect(from, 0, node, 0);
            at_x.* += column;
            if (at_x.* > 3 * column) { // a corrente desce uma linha para caber na tela
                at_x.* = column;
                at_y.* += 150;
            }
            return node;
        }
    };
    const fly = summary.text(stages, "voa", "buscar");
    if (!std.mem.eql(u8, fly, "desligada")) {
        previous = try Chain.next(&graph, previous, "voa", &x, &y);
        try graph.setParam(previous, "metodo", summary.methodLabel(&fly_choices, fly));
    }
    const surfaces = summary.text(stages, "superfícies", "coordenadas");
    if (!std.mem.eql(u8, surfaces, "desligada")) {
        previous = try Chain.next(&graph, previous, "superficies", &x, &y);
        try graph.setParam(previous, "metodo", summary.methodLabel(&summary.surface_methods, surfaces));
        try graph.setParam(previous, "avaliacoes", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(stages, "avaliações", 12)}));
    }
    const takeoff = summary.text(stages, "decolagem", "6gdl");
    if (!std.mem.eql(u8, takeoff, "desligada")) {
        previous = try Chain.next(&graph, previous, "decolagem", &x, &y);
        try graph.setParam(previous, "metodo", summary.methodLabel(&summary.takeoff_methods, takeoff));
    }
    if (summary.boolean(stages, "restrições", true)) previous = try Chain.next(&graph, previous, "restricoes", &x, &y);
    previous = try Chain.next(&graph, previous, "nota", &x, &y);
    const bundled = for (summary.scoring_choices[0 .. summary.scoring_choices.len - 1]) |choice| {
        if (std.ascii.eqlIgnoreCase(choice.key, problem.scoring)) break choice.label;
    } else null;
    try graph.setParam(previous, "pontuacao", bundled orelse summary.scoring_choices[summary.scoring_choices.len - 1].label);
    if (bundled == null) try graph.setParam(previous, "arquivo", problem.scoring);
    const penalty: f64 = if (problem.solver == .object) if (problem.solver.object.get("penalty")) |value| switch (value) {
        .integer => |number| @floatFromInt(number),
        .float => |number| number,
        else => 10,
    } else 10 else 10;
    if (penalty > 0) {
        previous = try Chain.next(&graph, previous, "penalidade", &x, &y);
        try graph.setParam(previous, "por_motivo", try std.fmt.bufPrint(&buffer, "{d}", .{penalty}));
    }
    previous = try Chain.next(&graph, previous, "objetivo", &x, &y);
    if (summary.boolean(sensitivity, "ligada", true)) {
        previous = try Chain.next(&graph, previous, "sensibilidade", &x, &y);
        try graph.setParam(previous, "metodo", summary.methodLabel(&summary.sensitivity_methods, summary.text(sensitivity, "método", "local")));
        try graph.setParam(previous, "passo", try std.fmt.bufPrint(&buffer, "{d}", .{100 * summary.number(sensitivity, "passo", 0.10)}));
    }
    placeAsSaved(&graph, problem);
    return graph;
}

/// põe os blocos onde estavam no desenho gravado em `params.fluxo`
fn placeAsSaved(graph: *blocks.Graph, problem: *const Problem) void {
    const saved = problem.param("fluxo") orelse return;
    if (saved != .object) return;
    const nodes = saved.object.get("blocos") orelse return;
    if (nodes != .array) return;
    var used: [256]bool = @splat(false);
    for (graph.nodes.items, 0..) |*node, index| {
        const kind = graph.library.kinds[node.kind];
        const entry = if (std.mem.eql(u8, kind.id, "variavel")) graph.getParam(@intCast(index), "entrada") orelse "" else "";
        for (nodes.array.items, 0..) |item, k| {
            if (k >= used.len or used[k] or item != .object) continue;
            const id = item.object.get("tipo") orelse continue;
            if (id != .string or !std.mem.eql(u8, id.string, kind.id)) continue;
            if (entry.len > 0) {
                const params = item.object.get("parametros") orelse continue;
                if (params != .object) continue;
                const saved_entry = params.object.get("entrada") orelse continue;
                if (saved_entry != .string or !std.mem.eql(u8, saved_entry.string, entry)) continue;
            }
            node.x = coordinate(item.object.get("x")) orelse node.x;
            node.y = coordinate(item.object.get("y")) orelse node.y;
            used[k] = true;
            break;
        }
    }
}

fn coordinate(value: ?Value) ?f32 {
    return switch (value orelse return null) {
        .float => |x| @floatCast(x),
        .integer => |x| @floatFromInt(x),
        else => null,
    };
}

/// o que está errado no fluxo (para a tela dizer)
pub const Fault = union(enum) {
    missing: []const u8, // falta o bloco (o nome dele)
    repeated: []const u8, // o bloco aparece mais de uma vez
    unconnected: u32, // o bloco tem uma entrada solta
    mismatch: u32, // uma ligação leva uma coisa para uma entrada de outra (nota numa entrada de avião)
    no_variable, // nenhuma variável ligada na busca
    unknown_input: u32, // a variável aponta para uma entrada que não existe

    /// a frase para a tela
    pub fn describe(fault: Fault, graph: *const blocks.Graph, buffer: []u8) []const u8 {
        return switch (fault) {
            .missing => |name| std.fmt.bufPrint(buffer, "Falta o bloco \"{s}\".", .{name}) catch "",
            .repeated => |name| std.fmt.bufPrint(buffer, "O bloco \"{s}\" aparece mais de uma vez.", .{name}) catch "",
            .unconnected => |node| std.fmt.bufPrint(buffer, "O bloco \"{s}\" tem uma entrada sem ligação.", .{graph.kindOf(node).label}) catch "",
            .mismatch => |node| std.fmt.bufPrint(buffer, "Uma ligação que chega em \"{s}\" traz outra coisa (a saída e a entrada têm de ter o mesmo nome).", .{graph.kindOf(node).label}) catch "",
            .no_variable => "Ligue pelo menos uma variável na Busca.",
            .unknown_input => |node| std.fmt.bufPrint(buffer, "A variável \"{s}\" não é uma entrada do avião.", .{graph.getParam(node, "entrada") orelse ""}) catch "",
        };
    }
};

/// o único bloco do tipo `id` (ou o problema: falta, repetido)
fn single(graph: *const blocks.Graph, id: []const u8, label: []const u8) union(enum) { node: u32, fault: Fault } {
    var found: ?u32 = null;
    for (graph.nodes.items, 0..) |node, index| if (std.mem.eql(u8, graph.library.kinds[node.kind].id, id)) {
        if (found != null) return .{ .fault = .{ .repeated = label } };
        found = @intCast(index);
    };
    return if (found) |node| .{ .node = node } else .{ .fault = .{ .missing = label } };
}

/// confere o fluxo: os blocos que não podem faltar, as entradas ligadas e cada ligação levando o que a entrada pede
pub fn check(graph: *const blocks.Graph) ?Fault {
    const required = [_][2][]const u8{ .{ "busca", "Busca" }, .{ "montar", "Montar o avião" }, .{ "nota", "Nota" }, .{ "objetivo", "Maior nota" } };
    for (required) |pair| switch (single(graph, pair[0], pair[1])) {
        .fault => |fault| return fault,
        .node => {},
    };
    for ([_][2][]const u8{ .{ "voa", "Voa" }, .{ "superficies", "Superfícies" }, .{ "decolagem", "Decolagem" }, .{ "restricoes", "Restrições do problema" }, .{ "penalidade", "Penalidade" }, .{ "sensibilidade", "Sensibilidade" } }) |pair| {
        switch (single(graph, pair[0], pair[1])) {
            .fault => |fault| if (fault == .repeated) return fault,
            .node => {},
        }
    }
    if (graph.check()) |problem| return .{ .unconnected = problem.node };
    for (graph.links.items) |link| {
        const output = graph.kindOf(link.from).outputs[link.from_port];
        const target = graph.kindOf(link.to);
        const wanted = if (target.variadic.len > 0) "valor" else target.inputs[link.to_port];
        if (!std.mem.eql(u8, output, wanted)) return .{ .mismatch = link.to };
    }
    for (graph.nodes.items, 0..) |node, index| if (std.mem.eql(u8, graph.library.kinds[node.kind].id, "variavel")) {
        if (inputs.find(graph.getParam(@intCast(index), "entrada") orelse "") == null) return .{ .unknown_input = @intCast(index) };
    };
    const search = single(graph, "busca", "Busca").node;
    if (graph.source(search, 0) == null) return .no_variable;
    return null;
}

/// o bloco do tipo `id`, se o fluxo tem
fn find(graph: *const blocks.Graph, id: []const u8) ?u32 {
    for (graph.nodes.items, 0..) |node, index| if (std.mem.eql(u8, graph.library.kinds[node.kind].id, id)) return @intCast(index);
    return null;
}

/// params[`top`][`key`] = value (cria o grupo se faltar)
fn put(memory: std.mem.Allocator, problem: *Problem, top: []const u8, key: []const u8, value: Value) !void {
    if (problem.params != .object) problem.params = .{ .object = .empty };
    const entry = try problem.params.object.getOrPut(memory, top);
    if (!entry.found_existing or entry.value_ptr.* != .object) entry.value_ptr.* = .{ .object = .empty };
    try entry.value_ptr.object.put(memory, key, value);
}

fn putSolver(memory: std.mem.Allocator, problem: *Problem, key: []const u8, value: Value) !void {
    if (problem.solver != .object) problem.solver = .{ .object = .empty };
    try problem.solver.object.put(memory, key, value);
}

fn whole(text: []const u8, default: f64) Value {
    return .{ .integer = @intFromFloat(@round(@max(parsed(text, default), 0))) };
}

/// escreve o fluxo no problema (as variáveis livres e os limites, a busca, as etapas, a nota e o desenho);
/// devolve o que está errado sem mexer em nada
pub fn toProblem(memory: std.mem.Allocator, graph: *const blocks.Graph, problem: *Problem) !?Fault {
    if (check(graph)) |fault| return fault;
    const search = find(graph, "busca").?;

    // as variáveis: só as ligadas na busca ficam livres (uma entrada nova entra no problema)
    var variables: std.ArrayList(problem_mod.Variable) = .empty;
    try variables.appendSlice(memory, problem.variables);
    for (variables.items) |*variable| variable.free = false;
    for (graph.links.items) |link| {
        if (link.to != search) continue;
        const key = graph.getParam(link.from, "entrada").?;
        const input = inputs.find(key).?;
        const variable = for (variables.items) |*candidate| {
            if (std.mem.eql(u8, candidate.key, key)) break candidate;
        } else blk: {
            try variables.append(memory, .{ .key = try memory.dupe(u8, key), .kind = input.kind, .lower = input.lower, .upper = input.upper, .group = input.group.label() });
            break :blk &variables.items[variables.items.len - 1];
        };
        variable.free = true;
        if (variable.kind != .list) {
            const lower = parsed(graph.getParam(link.from, "minimo").?, input.lower);
            const upper = parsed(graph.getParam(link.from, "maximo").?, input.upper);
            variable.lower = @min(lower, upper);
            variable.upper = @max(lower, upper);
        }
    }
    problem.variables = variables.items;

    // a busca
    try put(memory, problem, "etapas", "configurações", .{ .string = keyOf(&summary.configuration_methods, graph.getParam(search, "metodo").?) });
    try put(memory, problem, "etapas", "população", whole(graph.getParam(search, "populacao").?, 16));
    try put(memory, problem, "etapas", "gerações", whole(graph.getParam(search, "geracoes").?, 8));
    try putSolver(memory, problem, "seed", whole(graph.getParam(search, "semente").?, 1));

    // as etapas: sem o bloco, desligada
    try put(memory, problem, "etapas", "voa", .{ .string = if (find(graph, "voa")) |node| keyOf(&fly_choices, graph.getParam(node, "metodo").?) else "desligada" });
    if (find(graph, "superficies")) |node| {
        try put(memory, problem, "etapas", "superfícies", .{ .string = keyOf(&summary.surface_methods, graph.getParam(node, "metodo").?) });
        try put(memory, problem, "etapas", "avaliações", whole(graph.getParam(node, "avaliacoes").?, 12));
    } else try put(memory, problem, "etapas", "superfícies", .{ .string = "desligada" });
    try put(memory, problem, "etapas", "decolagem", .{ .string = if (find(graph, "decolagem")) |node| keyOf(&summary.takeoff_methods, graph.getParam(node, "metodo").?) else "desligada" });
    try put(memory, problem, "etapas", "restrições", .{ .bool = find(graph, "restricoes") != null });

    // a nota e a penalidade
    const score = find(graph, "nota").?;
    const choice = keyOf(&summary.scoring_choices, graph.getParam(score, "pontuacao").?);
    const file = std.mem.trim(u8, graph.getParam(score, "arquivo").?, " ");
    if (choice.len > 0) problem.scoring = choice else if (file.len > 0) problem.scoring = try memory.dupe(u8, file);
    try putSolver(memory, problem, "penalty", .{ .float = if (find(graph, "penalidade")) |node| @max(parsed(graph.getParam(node, "por_motivo").?, 10), 0) else 0 });

    // depois
    if (find(graph, "sensibilidade")) |node| {
        try put(memory, problem, "sensibilidade", "ligada", .{ .bool = true });
        try put(memory, problem, "sensibilidade", "método", .{ .string = keyOf(&summary.sensitivity_methods, graph.getParam(node, "metodo").?) });
        try put(memory, problem, "sensibilidade", "passo", .{ .float = std.math.clamp(parsed(graph.getParam(node, "passo").?, 10), 1, 50) / 100 });
    } else try put(memory, problem, "sensibilidade", "ligada", .{ .bool = false });

    // o desenho, para abrir igual
    var text: std.Io.Writer.Allocating = .init(memory);
    try graph.save(&text.writer);
    const drawing = try std.json.parseFromSliceLeaky(Value, memory, text.written(), .{});
    if (problem.params != .object) problem.params = .{ .object = .empty };
    try problem.params.object.put(memory, "fluxo", drawing);
    return null;
}

/// o que o avião de partida tem, como os requisitos dos blocos pedem ("asa", "cauda", "controle", "motor")
pub fn planeTags(plane: anytype, out: *[4][]const u8) []const []const u8 {
    var count: usize = 0;
    var wing = false;
    var tail = false;
    var control = false;
    for (plane.surfaces) |surface| {
        if (!surface.enabled) continue;
        if (std.mem.eql(u8, surface.role, "wing")) wing = true;
        if (std.mem.eql(u8, surface.role, "htail") or std.mem.eql(u8, surface.role, "vtail") or std.mem.eql(u8, surface.role, "vtail_v")) tail = true;
        if (surface.controls.len > 0) control = true;
    }
    const found = [_]struct { bool, []const u8 }{ .{ wing, "asa" }, .{ tail, "cauda" }, .{ control, "controle" }, .{ plane.propulsion.len > 0, "motor" } };
    for (found) |entry| if (entry[0]) {
        out[count] = entry[1];
        count += 1;
    };
    return out[0..count];
}

/// o fluxo em uma linha, para o resumo ao lado do botão ("2 variáveis → CMA-ES 8 × 16 → montar → voa → nota")
pub fn writeSummary(out: *std.Io.Writer, problem: *const Problem) !void {
    const stages = summary.section_of(problem, "etapas");
    try out.print("{d} variáveis → {s} → montar", .{ problem.freeCount(), summary.methodLabel(&summary.configuration_methods, summary.text(stages, "configurações", "gerações")) });
    if (!std.mem.eql(u8, summary.text(stages, "voa", "buscar"), "desligada")) try out.writeAll(" → voa");
    if (!std.mem.eql(u8, summary.text(stages, "superfícies", "coordenadas"), "desligada")) try out.writeAll(" → superfícies");
    if (!std.mem.eql(u8, summary.text(stages, "decolagem", "6gdl"), "desligada")) try out.writeAll(" → decolagem");
    if (summary.boolean(stages, "restrições", true)) try out.writeAll(" → restrições");
    try out.writeAll(" → nota");
}

// ---------------------------------------------------------------------- testes

test "o fluxo do problema volta igual para o problema" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    var variables = [_]problem_mod.Variable{
        .{ .key = "wing.span", .lower = 1.8, .upper = 2.4, .free = true },
        .{ .key = "wing.area", .lower = 0.5, .upper = 0.9, .free = true },
        .{ .key = "wing.taper", .lower = 0.4, .upper = 1.0, .free = false },
    };
    const params = try std.json.parseFromSliceLeaky(Value, memory,
        \\{"etapas":{"configurações":"cma-es","população":12,"gerações":5,"voa":"desligada","superfícies":"de","avaliações":24,"decolagem":"pista"},
        \\ "sensibilidade":{"ligada":false}}
    , .{});
    var problem: Problem = .{ .variables = &variables, .scoring = "sae_br_2026_micro", .params = params };
    var graph = try fromProblem(std.testing.allocator, &problem);
    defer graph.deinit();
    try std.testing.expect(check(&graph) == null);
    // a busca recebe as duas livres (mais a entrada livre no fim); sem voa nem sensibilidade
    try std.testing.expectEqual(@as(usize, 3), graph.inputsOf(find(&graph, "busca").?).len);
    try std.testing.expect(find(&graph, "voa") == null and find(&graph, "sensibilidade") == null);
    try std.testing.expectEqualStrings("CMA-ES", graph.getParam(find(&graph, "busca").?, "metodo").?);

    // tirar a área e as restrições e trocar a nota: a área fica presa, as restrições desligam
    graph.disconnect(find(&graph, "busca").?, 1);
    const constraints = find(&graph, "restricoes").?;
    const before = graph.source(constraints, 0).?.from;
    const after = graph.links.items[for (graph.links.items, 0..) |link, k| {
        if (link.from == constraints) break k;
    } else unreachable].to;
    graph.remove(constraints);
    try graph.connect(if (before > constraints) before - 1 else before, 0, if (after > constraints) after - 1 else after, 0);
    try graph.setParam(find(&graph, "nota").?, "pontuacao", "maior MTOW");
    try std.testing.expect((try toProblem(memory, &graph, &problem)) == null);
    try std.testing.expect(problem.variables[0].free and !problem.variables[1].free);
    try std.testing.expectEqualStrings("MTOW", problem.scoring);
    const stages = summary.section_of(&problem, "etapas");
    try std.testing.expectEqualStrings("cma-es", summary.text(stages, "configurações", ""));
    try std.testing.expect(!summary.boolean(stages, "restrições", true));
    try std.testing.expectEqualStrings("desligada", summary.text(stages, "voa", ""));

    // de novo do problema: o mesmo fluxo, nos mesmos lugares
    var again = try fromProblem(std.testing.allocator, &problem);
    defer again.deinit();
    try std.testing.expect(find(&again, "restricoes") == null);
    try std.testing.expectEqual(graph.nodes.items[find(&graph, "nota").?].x, again.nodes.items[find(&again, "nota").?].x);
}

test "a decolagem avisa quando o avião não tem controle nem motor" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var variables = [_]problem_mod.Variable{.{ .key = "wing.span", .lower = 1.8, .upper = 2.4, .free = true }};
    var problem: Problem = .{ .variables = &variables };
    var graph = try fromProblem(std.testing.allocator, &problem);
    defer graph.deinit();
    const Plane = struct {
        surfaces: []const struct { enabled: bool = true, role: []const u8, controls: []const u8 = &.{} },
        propulsion: []const u8 = &.{},
    };
    var tags: [4][]const u8 = undefined;
    const glider = Plane{ .surfaces = &.{ .{ .role = "wing" }, .{ .role = "htail" } } };
    const context = planeTags(glider, &tags);
    var out: [8][]const u8 = undefined;
    const missing = graph.missing(find(&graph, "decolagem").?, context, &out);
    try std.testing.expectEqual(@as(usize, 2), missing.len);
    try std.testing.expectEqualStrings("controle", missing[0]);
    try std.testing.expectEqualStrings("motor", missing[1]);
    try std.testing.expect(graph.missing(find(&graph, "voa").?, context, &out).len == 0);
}

test "o fluxo recusa nota ligada numa entrada de avião" {
    var graph = blocks.Graph.init(std.testing.allocator, &library);
    defer graph.deinit();
    const variable = try graph.add("variavel", 0, 0);
    const search = try graph.add("busca", 0, 0);
    const build = try graph.add("montar", 0, 0);
    const score = try graph.add("nota", 0, 0);
    const best = try graph.add("objetivo", 0, 0);
    const penalty = try graph.add("penalidade", 0, 0);
    try graph.connect(variable, 0, search, 0);
    try graph.connect(search, 0, build, 0);
    try graph.connect(build, 0, score, 0);
    try graph.connect(score, 0, penalty, 0);
    try graph.connect(build, 0, best, 0); // avião numa entrada de nota
    try std.testing.expectEqual(Fault{ .mismatch = best }, check(&graph).?);
    try graph.connect(penalty, 0, best, 0);
    try std.testing.expect(check(&graph) == null);
}
