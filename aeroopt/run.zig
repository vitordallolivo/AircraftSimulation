//! A rodada do aeroopt: a busca do núcleo (`core.optim.ga`, o algoritmo genético) escolhe os valores das variáveis
//! livres do problema, e cada candidato é avaliado sobre o projeto da sprint (`evaluate.point`). A rodada roda fora
//! do laço da tela (`ui.jobs`): ela só escreve nos vetores abaixo e sobe `evaluated` depois de cada avaliação; a
//! tela lê até `evaluated`, a cada quadro, e nunca escreve. `stop` pede a parada entre duas avaliações.
//!
//! Os candidatos de uma geração são avaliados em paralelo (um por thread, cada um com a própria memória). A nota é a
//! da pontuação do problema (`scoring.zig`: o regulamento, ou MTOW/EE); quem não fecha ou não faz um voo válido perde
//! `penalty` por motivo, como a penalidade fixa do Python. As restrições do problema vão para o projeto antes da
//! rodada, e o avaliador as confere.
const std = @import("std");
const core = @import("aerosim");
const evaluate = @import("evaluate.zig");
const inputs = @import("inputs.zig");
const problem_mod = @import("problem.zig");
const design = @import("design");
const scoring_mod = @import("scoring.zig");

const genetic = core.optim.ga;
const cmaes = core.optim.cmaes;
const differential = core.optim.de;
const Value = std.json.Value;

pub const max_evaluations = 4096;
pub const max_genes = genetic.max_genes;
pub const max_generations = 256;
pub const why_length = 240;
/// o maior número de motivos diferentes que o gráfico "Por que não fecha" conta
pub const max_reasons = 12;

/// uma variável livre do problema como gene da busca
pub const Gene = struct {
    key: []const u8,
    label: []const u8,
    unit: []const u8,
    kind: problem_mod.VariableKind,
    lower: f64,
    upper: f64,
    options: []const []const u8, // lista: as opções que a busca escolhe (o gene é o índice)
};

/// a busca que escolhe os valores dos genes (`etapas.configurações` do problema)
pub const Method = enum {
    genetic, // algoritmo genético (`gerações`; `todas` também cai aqui por enquanto)
    cma_es, // estratégia evolutiva com covariância adaptada (CMA-ES)
    differential, // evolução diferencial

    /// o método pelo nome do arquivo
    pub fn fromKey(key: []const u8) Method {
        if (std.mem.eql(u8, key, "cma-es")) return .cma_es;
        if (std.mem.eql(u8, key, "de")) return .differential;
        return .genetic;
    }
};

/// as etapas por onde cada avião passa (o funil)
pub const stage_names = [_][:0]const u8{ "Avaliados", "Montou", "Fecha" };

pub const Run = struct {
    // ---- montado antes de começar (a tela escreve; a rodada só lê)
    arena: std.heap.ArenaAllocator = std.heap.ArenaAllocator.init(std.heap.page_allocator),
    genes: [max_genes]Gene = undefined,
    gene_count: usize = 0,
    base: Value = .null, // a raiz do projeto da sprint (só lida)
    population: usize = 16,
    generations: usize = 20,
    seed: i32 = 1,
    penalty: f64 = 10,
    method: Method = .genetic,
    workers: usize = 4,
    scoring: scoring_mod.Scoring = .{},

    // ---- escrito pela rodada; a tela lê até `evaluated`
    values: [max_evaluations][max_genes]f64 = undefined, // o valor de cada gene (lista: o índice da opção)
    mtow: [max_evaluations]f64 = undefined,
    empty: [max_evaluations]f64 = undefined,
    span: [max_evaluations]f64 = undefined, // envergadura (m)
    battery: [max_evaluations]f64 = undefined, // massa das baterias (kg)
    score: [max_evaluations]f64 = undefined,
    ok: [max_evaluations]bool = undefined, // fecha e faz um voo válido
    nota: [max_evaluations]f64 = undefined, // a nota do regulamento, sem penalidade
    generation_of: [max_evaluations]u32 = undefined,
    why: [max_evaluations][why_length]u8 = undefined,
    why_len: [max_evaluations]u8 = undefined,
    slots: [max_evaluations][core.optim.types.max_slots]f64 = undefined, // as vagas da pontuação (entradas, fatores, condições)
    generation_best: [max_generations]f64 = undefined, // a melhor nota até a geração
    generation_mean: [max_generations]f64 = undefined, // a média das notas da geração (quem montou)
    evaluated: std.atomic.Value(usize) = .init(0),
    generations_done: std.atomic.Value(usize) = .init(0),
    stop: std.atomic.Value(bool) = .init(false),
    failed: [160]u8 = [_]u8{0} ** 160, // erro que parou a rodada (vazio: nenhum)

    /// quantas avaliações a rodada vai fazer
    pub fn total(run: *const Run) usize {
        return @min(run.population * run.generations, max_evaluations);
    }

    /// o índice do melhor avião até `count` (nulo sem nenhum)
    pub fn best(run: *const Run, count: usize) ?usize {
        var found: ?usize = null;
        for (0..count) |i| {
            if (std.math.isNan(run.score[i])) continue;
            if (found == null or run.score[i] > run.score[found.?]) found = i;
        }
        return found;
    }

    /// o texto do motivo da avaliação `i`
    pub fn reason(run: *const Run, i: usize) []const u8 {
        return run.why[i][0..run.why_len[i]];
    }

    /// o valor do gene `j` da avaliação `i` como texto (lista: o nome da opção)
    pub fn valueText(run: *const Run, buffer: []u8, i: usize, j: usize) []const u8 {
        const gene = run.genes[j];
        const value = run.values[i][j];
        return switch (gene.kind) {
            .list => if (gene.options.len > 0) gene.options[@min(@as(usize, @intFromFloat(value)), gene.options.len - 1)] else "—",
            .integer => std.fmt.bufPrint(buffer, "{d:.0}", .{@round(value)}) catch "",
            .continuous => std.fmt.bufPrint(buffer, "{d:.3}", .{value}) catch "",
        };
    }
};

pub const PrepareError = error{ NoProject, NoFreeVariable, TooManyVariables, EmptyList, NoScoring, OutOfMemory };

/// monta a rodada a partir do problema e do projeto: os genes (as variáveis livres) e as opções da busca
/// (`params.etapas`: população e gerações; `solver`: semente e penalidade)
pub fn prepare(run: *Run, io: std.Io, problem: *const problem_mod.Problem, project_root: ?Value, lists: anytype) PrepareError!void {
    _ = run.arena.reset(.free_all);
    const memory = run.arena.allocator();
    const root = project_root orelse return error.NoProject;
    run.base = try design.stages.clone(memory, root); // a rodada não depende do projeto aberto na tela
    // sem o bloco Restrições no fluxo (`etapas.restrições` falso), valem só as do projeto
    const stage_params = if (problem.param("etapas")) |value| value else Value.null;
    const own_constraints = !(stage_params == .object and if (stage_params.object.get("restrições")) |flag| flag == .bool and !flag.bool else false);
    if (own_constraints) try writeConstraints(memory, &run.base, problem.constraints);
    run.scoring = scoring_mod.load(memory, io, problem.scoring) catch |failure| switch (failure) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.NoScoring,
    };
    run.gene_count = 0;
    for (problem.variables) |variable| {
        if (!variable.free) continue;
        if (run.gene_count == max_genes) return error.TooManyVariables;
        const input = inputs.find(variable.key);
        var options: []const []const u8 = &.{};
        if (variable.kind == .list) {
            const listed = if (variable.options.len > 0) variable.options else try lists.optionsOf(memory, variable.key);
            const copies = try memory.alloc([]const u8, listed.len);
            for (listed, copies) |name, *copy| copy.* = try memory.dupe(u8, name);
            options = copies;
            if (options.len == 0) return error.EmptyList;
        }
        run.genes[run.gene_count] = .{
            .key = try memory.dupe(u8, variable.key),
            .label = if (input) |item| item.label else variable.key,
            .unit = if (input) |item| item.unit else "",
            .kind = variable.kind,
            .lower = variable.lower,
            .upper = @max(variable.upper, variable.lower),
            .options = options,
        };
        run.gene_count += 1;
    }
    if (run.gene_count == 0) return error.NoFreeVariable;
    const stages = if (problem.param("etapas")) |value| value else Value.null;
    run.population = std.math.clamp(integer(stages, "população", 16), 4, genetic.max_pop);
    run.generations = std.math.clamp(integer(stages, "gerações", 20), 1, max_generations);
    run.method = Method.fromKey(textOf(stages, "configurações", "gerações"));
    // o CMA-ES e a evolução diferencial guardam no máximo 64 aviões por geração
    if (run.method != .genetic) run.population = @min(run.population, @min(cmaes.max_lambda, differential.max_np));
    if (run.method == .differential) run.population = @max(run.population, 4);
    run.seed = @intCast(std.math.clamp(integer(problem.solver, "seed", 1), 0, std.math.maxInt(i32)));
    run.penalty = number(problem.solver, "penalty", 10);
    run.workers = std.math.clamp(std.Thread.getCpuCount() catch 1, 1, 16);
    run.evaluated.store(0, .release);
    run.generations_done.store(0, .release);
    run.stop.store(false, .release);
    run.failed[0] = 0;
}

/// as restrições do problema no lugar das do projeto (o avaliador confere as do projeto)
fn writeConstraints(memory: std.mem.Allocator, root: *Value, constraints: []const problem_mod.Constraint) !void {
    if (root.* != .object) return;
    const gop = try root.object.getOrPut(memory, "requirements");
    if (!gop.found_existing or gop.value_ptr.* != .object) gop.value_ptr.* = .{ .object = .empty };
    var list = std.json.Array.init(memory);
    for (constraints) |constraint| {
        var object: std.json.ObjectMap = .empty;
        try object.put(memory, "key", .{ .string = constraint.key });
        try object.put(memory, "op", .{ .string = constraint.comparison.symbol() });
        try object.put(memory, "value", .{ .float = constraint.value });
        try object.put(memory, "active", .{ .bool = constraint.active });
        try object.put(memory, "tol", .{ .float = constraint.tolerance });
        try list.append(.{ .object = object });
    }
    try gop.value_ptr.object.put(memory, "constraints", .{ .array = list });
}

fn textOf(object: Value, name: []const u8, default: []const u8) []const u8 {
    if (object != .object) return default;
    const value = object.object.get(name) orelse return default;
    return if (value == .string) value.string else default;
}

fn integer(object: Value, name: []const u8, default: usize) usize {
    const value = number(object, name, @floatFromInt(default));
    return if (value >= 0 and std.math.isFinite(value)) @intFromFloat(value) else default;
}

fn number(object: Value, name: []const u8, default: f64) f64 {
    if (object != .object) return default;
    const value = object.object.get(name) orelse return default;
    return switch (value) {
        .float => |x| x,
        .integer => |x| @floatFromInt(x),
        else => default,
    };
}

/// a configuração do algoritmo genético para os genes da rodada
fn geneticConfig(run: *const Run, generation: usize) genetic.GaCfg {
    var config: genetic.GaCfg = .{ .n_genes = @intCast(run.gene_count), .pop = @intCast(run.population), .elite = 2, .seed = run.seed, .generation = @intCast(generation) };
    for (run.genes[0..run.gene_count], 0..) |gene, j| {
        config.card[j] = if (gene.kind == .list) @intCast(gene.options.len) else 0;
        config.lo[j] = gene.lower;
        config.hi[j] = gene.upper;
    }
    return config;
}

/// a rodada inteira (chamar fora do laço da tela, por `ui.jobs`), com o método escolhido
pub fn execute(run: *Run, io: std.Io) void {
    switch (run.method) {
        .genetic => executeGenetic(run, io),
        .cma_es => executeCmaEs(run, io),
        .differential => executeDifferential(run, io),
    }
}

/// o valor do gene `j` a partir do ponto normalizado em [0, 1] (lista: o índice da opção; inteira: arredondada)
fn denormalize(run: *const Run, j: usize, unit: f64) f64 {
    const gene = run.genes[j];
    const clamped = std.math.clamp(unit, 0, 1);
    return switch (gene.kind) {
        .list => @min(@floor(clamped * @as(f64, @floatFromInt(gene.options.len))), @as(f64, @floatFromInt(gene.options.len - 1))),
        .integer => @round(gene.lower + clamped * (gene.upper - gene.lower)),
        .continuous => gene.lower + clamped * (gene.upper - gene.lower),
    };
}

/// avalia uma geração de pontos normalizados (`points`: `count` × genes) e devolve as notas em `fitness`; falso
/// quando a rodada parou ou não cabe mais
fn evaluateNormalized(run: *Run, io: std.Io, generation: usize, points: []const f64, count: usize, fitness: []f64, best_so_far: *f64) bool {
    const gene_count = run.gene_count;
    const first = run.evaluated.load(.acquire);
    if (first + count > max_evaluations or run.stop.load(.acquire)) return false;
    for (0..count) |k| {
        for (0..gene_count) |j| run.values[first + k][j] = denormalize(run, j, points[k * gene_count + j]);
        run.generation_of[first + k] = @intCast(generation);
    }
    evaluateBatch(run, io, first, count);
    if (run.evaluated.load(.acquire) < first + count) return false;
    var sum: f64 = 0;
    var counted: f64 = 0;
    for (0..count) |k| {
        const score = run.score[first + k];
        fitness[k] = score;
        if (std.math.isNan(score)) continue;
        best_so_far.* = @max(best_so_far.*, score);
        sum += score;
        counted += 1;
    }
    run.generation_best[generation] = best_so_far.*;
    run.generation_mean[generation] = if (counted > 0) sum / counted else std.math.nan(f64);
    run.generations_done.store(generation + 1, .release);
    return true;
}

/// o CMA-ES do núcleo: a geração sai de uma elipse que aprende a forma da região boa (começa no meio das faixas)
fn executeCmaEs(run: *Run, io: std.Io) void {
    const state = std.heap.page_allocator.create(cmaes.CmaState) catch return;
    defer std.heap.page_allocator.destroy(state);
    const middle: [max_genes]f64 = @splat(0.5);
    cmaes.init(state, run.gene_count, middle[0..run.gene_count], 0.3, @intCast(run.population), run.seed);
    const count: usize = @intCast(state.lambda);
    var points: [cmaes.max_lambda * max_genes]f64 = undefined;
    var fitness: [cmaes.max_lambda]f64 = undefined;
    var best_so_far = -std.math.inf(f64);
    for (0..run.generations) |generation| {
        cmaes.ask(state, points[0 .. count * run.gene_count]);
        if (!evaluateNormalized(run, io, generation, points[0 .. count * run.gene_count], count, fitness[0..count], &best_so_far)) break;
        cmaes.tell(state, points[0 .. count * run.gene_count], fitness[0..count]);
    }
}

/// a evolução diferencial do núcleo: a primeira geração é sorteada; depois, cada avião ganha um teste feito com a
/// diferença entre outros dois, e o teste só fica se for pelo menos tão bom
fn executeDifferential(run: *Run, io: std.Io) void {
    const gene_count = run.gene_count;
    const count = run.population;
    const seed: u64 = @intCast(run.seed);
    var population: [differential.max_np * max_genes]f64 = undefined;
    var trials: [differential.max_np * max_genes]f64 = undefined;
    var fitness: [differential.max_np]f64 = undefined;
    var trial_fitness: [differential.max_np]f64 = undefined;
    const middle: [max_genes]f64 = @splat(0.5);
    if (!differential.initPop(gene_count, count, middle[0..gene_count], seed, population[0 .. count * gene_count])) return;
    var best_so_far = -std.math.inf(f64);
    if (!evaluateNormalized(run, io, 0, population[0 .. count * gene_count], count, fitness[0..count], &best_so_far)) return;
    for (1..run.generations) |generation| {
        if (!differential.trialsWith(gene_count, count, population[0 .. count * gene_count], fitness[0..count], .{}, seed, generation, trials[0 .. count * gene_count])) return;
        if (!evaluateNormalized(run, io, generation, trials[0 .. count * gene_count], count, trial_fitness[0..count], &best_so_far)) return;
        _ = differential.select(gene_count, count, population[0 .. count * gene_count], fitness[0..count], trials[0 .. count * gene_count], trial_fitness[0..count]);
    }
}

/// o algoritmo genético do núcleo, gene a gene (as listas como índices)
fn executeGenetic(run: *Run, io: std.Io) void {
    var genes: [genetic.max_pop * max_genes]f64 = undefined;
    var children: [genetic.max_pop * max_genes]f64 = undefined;
    var fitness: [genetic.max_pop]f64 = undefined;
    const gene_count = run.gene_count;
    const population = run.population;
    var config = geneticConfig(run, 0);
    genetic.init(&config, genes[0 .. population * gene_count]);
    var best_so_far = -std.math.inf(f64);
    for (0..run.generations) |generation| {
        const first = run.evaluated.load(.acquire);
        if (first + population > max_evaluations or run.stop.load(.acquire)) break;
        for (0..population) |k| {
            @memcpy(run.values[first + k][0..gene_count], genes[k * gene_count .. (k + 1) * gene_count]);
            run.generation_of[first + k] = @intCast(generation);
        }
        evaluateBatch(run, io, first, population);
        const done = run.evaluated.load(.acquire);
        if (done < first + population) break; // parou no meio da geração
        var sum: f64 = 0;
        var counted: f64 = 0;
        for (0..population) |k| {
            const score = run.score[first + k];
            fitness[k] = score;
            if (std.math.isNan(score)) continue;
            best_so_far = @max(best_so_far, score);
            sum += score;
            counted += 1;
        }
        run.generation_best[generation] = best_so_far;
        run.generation_mean[generation] = if (counted > 0) sum / counted else std.math.nan(f64);
        run.generations_done.store(generation + 1, .release);
        config = geneticConfig(run, generation + 1);
        genetic.next(&config, genes[0 .. population * gene_count], fitness[0..population], children[0 .. population * gene_count]);
        @memcpy(genes[0 .. population * gene_count], children[0 .. population * gene_count]);
    }
}

/// avalia as avaliações `first .. first + count` em paralelo; `evaluated` sobe na ordem, quando todas acabam
fn evaluateBatch(run: *Run, io: std.Io, first: usize, count: usize) void {
    var next = std.atomic.Value(usize).init(first);
    const Worker = struct {
        fn work(owner: *Run, worker_io: std.Io, cursor: *std.atomic.Value(usize), end: usize) void {
            while (!owner.stop.load(.acquire)) {
                const i = cursor.fetchAdd(1, .monotonic);
                if (i >= end) return;
                evaluateOne(owner, worker_io, i);
            }
        }
    };
    var threads: [16]?std.Thread = @splat(null);
    const extra = @min(run.workers, count) -| 1;
    for (threads[0..extra]) |*thread| thread.* = std.Thread.spawn(.{}, Worker.work, .{ run, io, &next, first + count }) catch null;
    Worker.work(run, io, &next, first + count);
    for (threads[0..extra]) |thread| if (thread) |started| started.join();
    if (!run.stop.load(.acquire)) run.evaluated.store(first + count, .release);
}

/// a avaliação de um conjunto de valores dos genes, com a nota do regulamento e a penalidade
pub const Graded = struct {
    point: evaluate.Point,
    nota: f64, // a nota do regulamento, sem penalidade
    score: f64, // a nota com a penalidade (NaN: não montou)
    ok: bool, // fecha e faz um voo válido
    why: []const u8, // na memória de quem chamou
    slots: [core.optim.types.max_slots]f64,
};

/// as grandezas da nota de um avião avaliado
pub fn quantitiesOf(result: evaluate.Point) std.EnumArray(scoring_mod.Quantity, f64) {
    // as grandezas da nota (a carga paga dividida igual entre LAPES e líquido quando o avião leva os dois: é o que
    // dá a maior CP_M = 2·min(C_LAPES, C_Liq))
    const payload = @max(result.mtow - result.empty, 0);
    const both = result.lapes and result.liquid;
    var quantities = std.EnumArray(scoring_mod.Quantity, f64).initFill(std.math.nan(f64));
    quantities.set(.mtow, result.mtow);
    quantities.set(.pv, result.empty);
    quantities.set(.cp, payload);
    quantities.set(.ee, if (result.empty > 0) payload / result.empty else 0);
    quantities.set(.c_lapes, if (both) 0.5 * payload else if (result.lapes) payload else 0);
    quantities.set(.c_liq, if (both) 0.5 * payload else if (result.liquid) payload else 0);
    quantities.set(.m_bat, result.battery);
    quantities.set(.s_to, result.takeoff_run);
    quantities.set(.b, result.span);
    quantities.set(.n_sup, result.surfaces);
    return quantities;
}

/// monta e dá a nota de um avião com os valores `values` dos genes (lista: o índice da opção); `memory` guarda o
/// motivo e o que o avaliador alocou
pub fn grade(run: *const Run, io: std.Io, values: []const f64, memory: std.mem.Allocator) Graded {
    var listed: [max_genes]evaluate.Assignment = undefined;
    var path_values: [core.optim.types.max_slots]f64 = undefined;
    const paths = run.scoring.path_names[0..@min(run.scoring.path_names.len, path_values.len)];
    const result = evaluate.point(std.heap.page_allocator, io, run.base, assignmentsOf(run, values, &listed), memory, paths, path_values[0..paths.len]) catch |failure| evaluate.Point{ .why = @errorName(failure), .violation = 1 };
    const quantities = quantitiesOf(result);
    const graded = run.scoring.evaluate(quantities, path_values[0..paths.len]);
    var why: std.ArrayList(u8) = .empty;
    why.appendSlice(memory, result.why) catch {};
    if (graded.first_broken) |k| {
        const condition = run.scoring.validity[k];
        const rule = condition.source[0 .. std.mem.indexOfScalar(u8, condition.source, ':') orelse condition.source.len];
        if (why.items.len > 0) why.appendSlice(memory, "; ") catch {};
        why.print(memory, "voo não vale ({s})", .{if (rule.len > 0) rule else condition.text}) catch {};
    }
    const missing = result.violation + @as(f64, @floatFromInt(graded.broken));
    return .{
        .point = result,
        .nota = graded.score,
        .score = if (std.math.isNan(result.mtow)) std.math.nan(f64) else graded.score - run.penalty * missing,
        .ok = result.ok and graded.valid,
        .why = why.items,
        .slots = graded.slots,
    };
}

/// avalia o candidato `i` (os valores já estão em `run.values[i]`)
fn evaluateOne(run: *Run, io: std.Io, i: usize) void {
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer scratch.deinit();
    const graded = grade(run, io, run.values[i][0..run.gene_count], scratch.allocator());
    const result = graded.point;
    run.mtow[i] = result.mtow;
    run.empty[i] = result.empty;
    run.span[i] = result.span;
    run.battery[i] = result.battery;
    run.nota[i] = graded.nota;
    run.ok[i] = graded.ok;
    run.score[i] = graded.score;
    const length = @min(graded.why.len, why_length);
    @memcpy(run.why[i][0..length], graded.why[0..length]);
    run.why_len[i] = @intCast(length);
    run.slots[i] = graded.slots;
}

/// os valores do candidato `i` como o avaliador lê (`out` tem `max_genes` lugares)
pub fn assignments(run: *const Run, i: usize, out: *[max_genes]evaluate.Assignment) []evaluate.Assignment {
    return assignmentsOf(run, run.values[i][0..run.gene_count], out);
}

/// os valores `values` dos genes como o avaliador lê
pub fn assignmentsOf(run: *const Run, values: []const f64, out: *[max_genes]evaluate.Assignment) []evaluate.Assignment {
    for (run.genes[0..run.gene_count], 0..) |gene, j| {
        const value = values[j];
        out[j] = .{ .key = gene.key, .value = switch (gene.kind) {
            .list => .{ .string = gene.options[@min(@as(usize, @intFromFloat(@max(value, 0))), gene.options.len - 1)] },
            .continuous, .integer => .{ .float = value },
        } };
    }
    return out[0..run.gene_count];
}

/// o tamanho do nome de um motivo
pub const reason_length = 48;

/// os motivos contados: o nome (sem os números) e quantas vezes apareceu
pub const Reasons = struct {
    names: [max_reasons][reason_length]u8 = undefined,
    lengths: [max_reasons]usize = undefined,
    counts: [max_reasons]f64 = undefined,
    used: usize = 0,

    /// o nome do motivo `k`
    pub fn name(reasons_found: *const Reasons, k: usize) []const u8 {
        return reasons_found.names[k][0..reasons_found.lengths[k]];
    }
};

/// o motivo sem os números: tira cada palavra com algarismo e a unidade logo depois (kg, m, %), e uma palavra que
/// fica repetida ("precisa de 0.01 kg de lastro" → "precisa de lastro")
/// o motivo sem os números e as unidades (para juntar os iguais); devolve o tamanho em `out`
pub fn reasonName(text: []const u8, out: *[reason_length]u8) usize {
    var length: usize = 0;
    var last: []const u8 = "";
    var skip_unit = false;
    var words = std.mem.tokenizeScalar(u8, text, ' ');
    while (words.next()) |word| {
        if (std.mem.indexOfAny(u8, word, "0123456789") != null and std.mem.indexOfScalar(u8, word, '[') == null) { // a regra (R[9.4.0.1]) fica
            skip_unit = true;
            continue;
        }
        if (skip_unit and word.len <= 3 and !std.mem.eql(u8, word, "de")) {
            skip_unit = false;
            continue;
        }
        skip_unit = false;
        if (std.mem.eql(u8, word, last)) continue;
        const room = reason_length - length;
        const needed = word.len + @intFromBool(length > 0);
        if (needed > room) break;
        if (length > 0) {
            out[length] = ' ';
            length += 1;
        }
        @memcpy(out[length .. length + word.len], word);
        length += word.len;
        last = word;
    }
    return length;
}

/// os motivos de quem não fecha, contados até `count`, do mais comum para o menos
pub fn reasons(run: *const Run, count: usize, found: *Reasons) void {
    found.used = 0;
    for (0..count) |i| {
        if (run.ok[i]) continue;
        var parts = std.mem.splitSequence(u8, run.reason(i), "; ");
        while (parts.next()) |part| {
            var buffer: [reason_length]u8 = undefined;
            const cut = std.mem.indexOfScalar(u8, part, ':') orelse part.len;
            const length = reasonName(part[0..cut], &buffer);
            if (length == 0) continue;
            const slot = for (0..found.used) |k| {
                if (std.mem.eql(u8, found.name(k), buffer[0..length])) break k;
            } else blk: {
                if (found.used == max_reasons) break :blk null;
                const k = found.used;
                @memcpy(found.names[k][0..length], buffer[0..length]);
                found.lengths[k] = length;
                found.counts[k] = 0;
                found.used += 1;
                break :blk k;
            };
            if (slot) |k| found.counts[k] += 1;
        }
    }
    if (found.used > 1) for (1..found.used) |i| {
        var j = i;
        while (j > 0 and found.counts[j] > found.counts[j - 1]) : (j -= 1) {
            std.mem.swap(f64, &found.counts[j], &found.counts[j - 1]);
            std.mem.swap([reason_length]u8, &found.names[j], &found.names[j - 1]);
            std.mem.swap(usize, &found.lengths[j], &found.lengths[j - 1]);
        }
    };
}

test "o ponto normalizado vira o valor do gene" {
    var run: Run = .{};
    run.genes[0] = .{ .key = "wing.span", .label = "", .unit = "", .kind = .continuous, .lower = 1, .upper = 3, .options = &.{} };
    run.genes[1] = .{ .key = "power.motor", .label = "", .unit = "", .kind = .list, .lower = 0, .upper = 0, .options = &.{ "a", "b", "c" } };
    run.genes[2] = .{ .key = "wing.n", .label = "", .unit = "", .kind = .integer, .lower = 2, .upper = 6, .options = &.{} };
    run.gene_count = 3;
    try std.testing.expectEqual(@as(f64, 2), denormalize(&run, 0, 0.5));
    try std.testing.expectEqual(@as(f64, 2), denormalize(&run, 1, 1.0)); // a borda de cima é a última opção
    try std.testing.expectEqual(@as(f64, 0), denormalize(&run, 1, 0.2));
    try std.testing.expectEqual(@as(f64, 5), denormalize(&run, 2, 0.7));
    try std.testing.expectEqual(Method.cma_es, Method.fromKey("cma-es"));
    try std.testing.expectEqual(Method.genetic, Method.fromKey("todas"));
}

test "o motivo sem os números" {
    var buffer: [reason_length]u8 = undefined;
    const length = reasonName("precisa de 0.01 kg de lastro de equilíbrio", &buffer);
    try std.testing.expectEqualStrings("precisa de lastro de equilíbrio", buffer[0..length]);
}

test "uma rodada curta sobre o projeto de exemplo" {
    const io = std.testing.io;
    var project = design.store.open(std.heap.page_allocator, io, "../data/sprint/projeto_s1223.json") catch return error.SkipZigTest;
    defer project.deinit();
    var variables = [_]problem_mod.Variable{
        .{ .key = "wing.span", .lower = 1.8, .upper = 2.4, .free = true },
        .{ .key = "wing.area", .lower = 0.5, .upper = 0.9, .free = true },
    };
    const problem: problem_mod.Problem = .{ .variables = &variables };
    const NoLists = struct {
        fn optionsOf(_: @This(), _: std.mem.Allocator, _: []const u8) ![]const []const u8 {
            return &.{};
        }
    };
    const run = try std.testing.allocator.create(Run);
    defer std.testing.allocator.destroy(run);
    run.* = .{};
    defer run.arena.deinit();
    try prepare(run, io, &problem, project.root, NoLists{});
    run.population = 4;
    run.generations = 2;
    for ([_]Method{ .cma_es, .differential }) |method| { // os outros dois métodos também andam e ficam na faixa
        run.method = method;
        run.evaluated.store(0, .release);
        run.generations_done.store(0, .release);
        execute(run, io);
        try std.testing.expectEqual(@as(usize, 2), run.generations_done.load(.acquire));
        for (0..run.evaluated.load(.acquire)) |i| try std.testing.expect(run.values[i][0] >= 1.8 and run.values[i][0] <= 2.4);
    }
    run.method = .genetic;
    run.evaluated.store(0, .release);
    run.generations_done.store(0, .release);
    execute(run, io);
    try std.testing.expectEqual(@as(usize, 8), run.evaluated.load(.acquire));
    try std.testing.expectEqual(@as(usize, 2), run.generations_done.load(.acquire));
    // a melhor nota não cai de uma geração para a outra (a elite passa igual)
    try std.testing.expect(run.generation_best[1] >= run.generation_best[0]);
    for (0..8) |i| {
        try std.testing.expect(run.values[i][0] >= 1.8 and run.values[i][0] <= 2.4);
        try std.testing.expect(run.values[i][1] >= 0.5 and run.values[i][1] <= 0.9);
    }
}
