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
const evaluate = @import("../evaluate/evaluate.zig");
const aircraft_values = @import("../evaluate/aircraft_values.zig");
const catalog = @import("../evaluate/catalog.zig");
const equipment = @import("aircraft_model").catalog;
const inputs = @import("../problem/inputs.zig");
const problem_mod = @import("../problem/problem.zig");
const design = @import("design");
const scoring_mod = @import("../scoring/scoring.zig");
const summary = @import("../problem/summary.zig");

const genetic = core.optim.ga;
const cmaes = core.optim.cmaes;
const differential = core.optim.de;
const Value = std.json.Value;

pub const max_evaluations = 16384;
pub const max_genes = genetic.max_genes;
pub const max_generations = 256;
pub const why_length = 240;
/// o maior número de motivos diferentes que o gráfico "Por que não fecha" conta
pub const max_reasons = 12;
/// quantas buscas em sequência (pipeline) uma rodada pode ter
pub const max_phases = 8;
/// quantos blocos "Otimizar uma parte" cabem na rodada (somando as buscas)
pub const max_parts = 4;
const maximize = core.optim.maximize;

/// uma busca do pipeline: o método, quais genes ela muda (os outros ficam no melhor avião da busca de antes; na
/// primeira, no valor do avião), as faixas, a nota e a penalidade dela
pub const Phase = struct {
    method: Method = .genetic,
    population: usize = 16,
    generations: usize = 8,
    seed: i32 = 1,
    active: [max_genes]bool = @splat(false),
    lower: [max_genes]f64 = @splat(0),
    upper: [max_genes]f64 = @splat(1),
    scoring: scoring_mod.Scoring = .{},
    penalty: f64 = 10,
    constraints: bool = true, // as restrições do problema valem nesta busca
    parent: ?u8 = null, // a busca depois da qual esta roda (nula: a primeira)
    branch: Outcome = .always, // em que saída da busca de antes esta roda
    condition: ?Condition = null, // checada a cada geração: verdadeira, a busca para e segue pelo "sim"
    // as etapas de cada candidato nesta busca (as da primeira valem nas outras que não têm as suas)
    fly: ?Stage = null,
    surfaces: ?Stage = null,
    checks: evaluate.Checks = .{},
    genetic: ?GeneticSettings = null, // as opções do genético desta busca (nula: as da primeira)
};

/// as opções do algoritmo genético de uma busca
pub const GeneticSettings = struct {
    options: genetic.Options,
    network: bool,
    p_mut: f64,
    sigma: f64,
    elite: usize,
};

/// uma volta do fluxo (o bloco "Voltar para uma Busca"): quando a busca `from` termina pela saída `branch`, a rodada
/// volta para a busca `to`, no máximo `times` vezes; depois segue pela Busca ligada ali (ou termina)
pub const Loop = struct {
    from: u8 = 0,
    branch: Outcome = .always,
    to: u8 = 0,
    times: usize = 1,
    used: usize = 0, // as voltas já dadas nesta rodada
};

/// quantas voltas cabem no fluxo
pub const max_loops = 8;
/// quantas buscas uma rodada roda no total, contando as repetidas pelas voltas
pub const max_trace = 64;

/// como uma busca terminou: pela condição dela ("sim") ou rodando todas as gerações ("não")
pub const Outcome = enum {
    always,
    yes,
    no,

    fn fromKey(key: []const u8) Outcome {
        if (std.mem.eql(u8, key, "sim")) return .yes;
        if (std.mem.eql(u8, key, "não")) return .no;
        return .always;
    }
};

/// a condição de uma busca (o bloco "Se …"): uma ou duas comparações sobre o que a busca já fez
pub const Condition = struct {
    pub const Measure = enum { evaluated, generations, feasible, feasible_last, stalled, diversity, best };
    pub const Op = enum { at_least, above, at_most, below, equal };
    pub const Join = enum { only, both, either, but_not };
    pub const Clause = struct { measure: Measure = .generations, op: Op = .at_least, value: f64 = 0 };

    first: Clause = .{},
    second: Clause = .{},
    join: Join = .only,

    fn measureOf(key: []const u8) Measure {
        const keys = [_][]const u8{ "avaliados", "gerações", "fecham", "fecham_geração", "sem_melhora", "diversidade", "melhor" };
        for (keys, 0..) |candidate, k| if (std.mem.eql(u8, candidate, key)) return @enumFromInt(k);
        return .generations;
    }

    fn opOf(key: []const u8) Op {
        const keys = [_][]const u8{ ">=", ">", "<=", "<", "==" };
        for (keys, 0..) |candidate, k| if (std.mem.eql(u8, candidate, key)) return @enumFromInt(k);
        return .at_least;
    }

    fn joinOf(key: []const u8) Join {
        const keys = [_][]const u8{ "só", "e", "ou", "e não" };
        for (keys, 0..) |candidate, k| if (std.mem.eql(u8, candidate, key)) return @enumFromInt(k);
        return .only;
    }

    /// lê `{medida, op, valor, junção, medida2, op2, valor2}` (as chaves de `summary.condition_*`)
    pub fn fromValue(item: Value) Condition {
        return .{
            .first = .{ .measure = measureOf(textOf(item, "medida", "gerações")), .op = opOf(textOf(item, "op", ">=")), .value = number(item, "valor", 0) },
            .second = .{ .measure = measureOf(textOf(item, "medida2", "gerações")), .op = opOf(textOf(item, "op2", ">=")), .value = number(item, "valor2", 0) },
            .join = joinOf(textOf(item, "junção", "só")),
        };
    }

    fn holds(clause: Clause, measured: f64) bool {
        if (std.math.isNan(measured)) return false;
        return switch (clause.op) {
            .at_least => measured >= clause.value,
            .above => measured > clause.value,
            .at_most => measured <= clause.value,
            .below => measured < clause.value,
            .equal => @abs(measured - clause.value) < 1e-9,
        };
    }

    /// verdadeira com os números da busca (`measures` na ordem de `Measure`)
    pub fn met(condition: Condition, measures: [@typeInfo(Measure).@"enum".fields.len]f64) bool {
        const a = holds(condition.first, measures[@intFromEnum(condition.first.measure)]);
        const b = holds(condition.second, measures[@intFromEnum(condition.second.measure)]);
        return switch (condition.join) {
            .only => a,
            .both => a and b,
            .either => a or b,
            .but_not => a and !b,
        };
    }
};

/// uma parte otimizada dentro de cada candidato (o bloco "Otimizar uma parte"): antes da nota da busca, uma busca
/// pequena muda só os genes desta parte, partindo dos valores do candidato, com a nota dela; o candidato fica com o
/// melhor que ela achou
pub const Part = struct {
    phase: u8 = 0, // a busca do pipeline em cujo ramo a parte está
    settings: maximize.Settings = .{},
    genes: [max_genes]usize = undefined,
    gene_count: usize = 0,
    lower: [max_genes]f64 = undefined, // a faixa de cada gene da parte (na ordem de `genes`)
    upper: [max_genes]f64 = undefined,
    scoring: scoring_mod.Scoring = .{},
    penalty: f64 = 10,
    goal: Goal = .score,
    before_fly: bool = false, // roda antes da conferência do Voa (no fluxo, a parte vem antes do bloco Voa)

    /// o que a parte procura: a maior nota dela ou um ponto que voa (a conferência do Voa)
    pub const Goal = enum { score, fly };
};

/// uma etapa de busca dentro de cada candidato (Voa, Superfícies): o método e o orçamento
pub const Stage = struct {
    settings: maximize.Settings = .{},
    check_only: bool = false, // Voa "só conferir": não procura, só reprova o que não voa
};

/// a etapa a partir da chave do método e do orçamento de avaliações (`etapas.avaliações`)
fn stageOf(key: []const u8, budget: usize) ?Stage {
    if (std.mem.eql(u8, key, "desligada")) return null;
    const method: maximize.Method = if (std.mem.eql(u8, key, "cma-es")) .cma_es else if (std.mem.eql(u8, key, "de")) .differential else if (std.mem.eql(u8, key, "coordenadas")) .coordinates else .genetic;
    const population: usize = if (method == .coordinates) 1 else std.math.clamp(budget / 4, 4, 8);
    return .{
        .settings = .{ .method = method, .population = @max(population, 4), .generations = if (method == .coordinates) budget -| 1 else @max((budget -| 1) / population, 1) },
        .check_only = std.mem.eql(u8, key, "conferir"),
    };
}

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
    /// o catálogo de motores, hélices e baterias (com a biblioteca do usuário) que os candidatos usam
    items: *const equipment.Catalog = &equipment.builtin,
    population: usize = 16,
    generations: usize = 20,
    seed: i32 = 1,
    penalty: f64 = 10,
    method: Method = .genetic,
    ga_options: genetic.Options = genetic.specialized, // as opções do algoritmo genético (as do AeroGA)
    ga_p_mut: f64 = genetic.specialized_p_mut,
    ga_sigma: f64 = 0.1,
    ga_elite: usize = 2,
    ga_network: bool = false, // ilhas na rede: cada computador da sala soma uma ilha do tamanho da população
    workers: usize = 4,
    remote: ?Remote = null, // os computadores de uma sala que ajudam nas contas (a tela liga)
    scoring: scoring_mod.Scoring = .{},
    /// a primeira busca é a dos campos de cima (a tela pode mudar as gerações); as outras (o pipeline) vêm daqui
    phases: [max_phases]Phase = @splat(.{}),
    phase_count: usize = 1,
    parts: [max_parts]Part = @splat(.{}),
    part_count: usize = 0,
    // as etapas de cada candidato (`params.etapas` e o menu Restrições): nulo = desligada
    fly: ?Stage = null, // Voa: procura nas contínuas da busca um ponto que voa (`check_only`: só confere)
    surfaces: ?Stage = null, // Superfícies: procura nas contínuas da busca o ponto de maior nota
    checks: evaluate.Checks = .{},
    path_limits: []const evaluate.Limit = &.{}, // as restrições do problema sobre números do avião (o catálogo único)
    additions: scoring_mod.Additions = .{}, // as grandezas criadas pelo usuário e as restrições sobre elas (vão em toda nota)
    base_constrained: Value = .null, // o projeto com as restrições do problema
    base_plain: Value = .null, // o projeto só com as restrições dele
    // a busca em andamento: os genes que ela muda e os valores dos outros
    active: [max_genes]usize = undefined,
    active_count: usize = 0,
    fixed: [max_genes]f64 = @splat(std.math.nan(f64)),
    generation_offset: usize = 0,
    current_phase: u8 = 0,
    phase_first: usize = 0, // a primeira avaliação da busca que está rodando
    phase_fired: bool = false, // a condição da busca que está rodando ficou verdadeira (ela para e segue pelo "sim")
    loops: [max_loops]Loop = @splat(.{}),
    loop_count: usize = 0,
    revisit: bool = false, // a busca que está rodando já rodou antes (uma volta): ela começa com o melhor avião
    phase_trace: [max_trace]u8 = undefined, // as buscas na ordem em que rodaram
    phase_trace_count: usize = 0,

    // ---- escrito pela rodada; a tela lê até `evaluated`
    values: [max_evaluations][max_genes]f64 = undefined, // o valor de cada gene (lista: o índice da opção)
    proposed: [max_evaluations][max_genes]f64 = undefined, // o que a busca propôs, antes das etapas mexerem
    mtow: [max_evaluations]f64 = undefined,
    empty: [max_evaluations]f64 = undefined,
    span: [max_evaluations]f64 = undefined, // envergadura (m)
    battery: [max_evaluations]f64 = undefined, // massa das baterias (kg)
    score: [max_evaluations]f64 = undefined,
    ok: [max_evaluations]bool = undefined, // fecha e faz um voo válido
    nota: [max_evaluations]f64 = undefined, // a nota do regulamento, sem penalidade
    generation_of: [max_evaluations]u32 = undefined,
    phase_of: [max_evaluations]u8 = undefined, // em qual busca do pipeline o avião foi avaliado
    why: [max_evaluations][why_length]u8 = undefined,
    why_len: [max_evaluations]u8 = undefined,
    slots: [max_evaluations][core.optim.types.max_slots]f64 = undefined, // as vagas da pontuação (entradas, fatores, condições)
    generation_best: [max_generations]f64 = undefined, // a melhor nota até a geração
    generation_mean: [max_generations]f64 = undefined, // a média das notas da geração (quem montou)
    generation_diversity: [max_generations]f64 = @splat(std.math.nan(f64)), // a diversidade da geração (1 sorteada, 0 iguais)
    evaluated: std.atomic.Value(usize) = .init(0),
    finished: [max_evaluations]std.atomic.Value(bool) = undefined, // a avaliação acabou (`evaluated` anda por cima)
    generations_done: std.atomic.Value(usize) = .init(0),
    stop: std.atomic.Value(bool) = .init(false),
    failed: [160]u8 = [_]u8{0} ** 160, // erro que parou a rodada (vazio: nenhum)
    trials: ?TrialSink = null, // quem recebe cada avião tentado dentro das etapas e das partes (a tela grava)

    /// quantas avaliações a rodada vai fazer
    pub fn total(run: *const Run) usize {
        var sum = run.population * run.generations;
        for (run.phases[1..run.phase_count]) |phase| sum += phase.population * phase.generations;
        for (run.loops[0..run.loop_count]) |loop| sum += loop.times * (if (loop.to == 0) run.population * run.generations else run.phases[loop.to].population * run.phases[loop.to].generations);
        return @min(sum, max_evaluations);
    }

    /// quantas gerações a rodada vai ter, somando as buscas
    pub fn totalGenerations(run: *const Run) usize {
        var sum = run.generations;
        for (run.phases[1..run.phase_count]) |phase| sum += phase.generations;
        for (run.loops[0..run.loop_count]) |loop| sum += loop.times * (if (loop.to == 0) run.generations else run.phases[loop.to].generations);
        return @min(sum, max_generations);
    }

    /// o índice do melhor avião até `count` (nulo sem nenhum)
    pub fn best(run: *const Run, count: usize) ?usize {
        var found: ?usize = null;
        // com o pipeline, o melhor é o da última busca que já rodou (as notas de buscas diferentes não se comparam)
        const last_phase = if (count > 0) run.phase_of[count - 1] else 0;
        for (0..count) |i| {
            if (run.phase_of[i] != last_phase) continue;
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
        if (std.math.isNan(value)) return "—"; // a busca desta linha não mexe neste gene e ele ficou no valor do avião
        return switch (gene.kind) {
            .list => if (gene.options.len > 0) gene.options[@min(@as(usize, @intFromFloat(value)), gene.options.len - 1)] else "—",
            .integer => std.fmt.bufPrint(buffer, "{d:.0}", .{@round(value)}) catch "",
            .continuous => std.fmt.bufPrint(buffer, "{d:.3}", .{value}) catch "",
        };
    }
};

/// a etapa em que um avião foi tentado dentro de um candidato da busca
pub const TrialStage = enum {
    voa, // a etapa Voa procurando um ponto que voa
    superficies, // a etapa Superfícies procurando a maior nota
    parte, // a busca de uma parte otimizada

    /// o nome na planilha
    pub fn label(stage: TrialStage) []const u8 {
        return switch (stage) {
            .voa => "Voa",
            .superficies => "Superfícies",
            .parte => "Parte otimizada",
        };
    }
};

/// um avião tentado dentro de um candidato: as etapas e as partes montam vários e o candidato fica só com o melhor;
/// estes são todos os outros
pub const Trial = struct {
    candidate: usize, // a avaliação da busca (a linha da tabela) em que ele foi tentado
    stage: TrialStage,
    values: []const f64, // os valores dos genes (lista: o índice da opção; NaN: o valor do avião)
    mtow: f64 = std.math.nan(f64),
    empty: f64 = std.math.nan(f64),
    nota: f64 = std.math.nan(f64),
    score: f64 = std.math.nan(f64),
    ok: bool = false,
    why: []const u8 = "",

    /// o avião tentado com a nota que ele tirou
    pub fn graded(candidate: usize, stage: TrialStage, values: []const f64, result: Graded) Trial {
        return .{ .candidate = candidate, .stage = stage, .values = values, .mtow = result.point.mtow, .empty = result.point.empty, .nota = result.nota, .score = result.score, .ok = result.ok, .why = result.why };
    }

    /// o avião tentado só para ver se voa (sem nota)
    pub fn flown(candidate: usize, stage: TrialStage, values: []const f64, found: evaluate.Flight) Trial {
        return .{ .candidate = candidate, .stage = stage, .values = values, .ok = found.violation <= 0, .why = if (found.violation <= 0 and found.why.len == 0) "voa" else found.why };
    }
};

/// quem recebe os aviões tentados; `record` é chamado das threads da rodada, ao mesmo tempo
pub const TrialSink = struct {
    context: *anyopaque,
    record: *const fn (context: *anyopaque, run: *const Run, trial: Trial) void,
};

fn recordTrial(run: *const Run, trial: Trial) void {
    if (run.trials) |sink| sink.record(sink.context, run, trial);
}

pub const PrepareError = error{ NoProject, NoFreeVariable, TooManyVariables, EmptyList, NoScoring, OutOfMemory };

/// monta a rodada a partir do problema e do projeto: os genes (as variáveis livres) e as opções da busca
/// (`params.etapas`: população e gerações; `solver`: semente e penalidade)
pub fn prepare(run: *Run, io: std.Io, problem: *const problem_mod.Problem, project_root: ?Value, lists: anytype) PrepareError!void {
    _ = run.arena.reset(.free_all);
    const memory = run.arena.allocator();
    const root = project_root orelse return error.NoProject;
    run.base_plain = try design.stages.clone(memory, root); // a rodada não depende do projeto aberto na tela
    run.base_constrained = try design.stages.clone(memory, root);
    try writeConstraints(memory, &run.base_constrained, problem.constraints);
    run.path_limits = try pathLimits(memory, problem.constraints);
    run.additions = try additionsOf(memory, problem, constraintsOn(problem));
    // sem o bloco Restrições no fluxo (`etapas.restrições` falso), valem só as do projeto
    const stage_params = if (problem.param("etapas")) |value| value else Value.null;
    const own_constraints = !(stage_params == .object and if (stage_params.object.get("restrições")) |flag| flag == .bool and !flag.bool else false);
    run.base = if (own_constraints) run.base_constrained else run.base_plain;
    run.scoring = scoring_mod.loadWith(memory, io, problem.scoring, run.additions) catch |failure| switch (failure) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.NoScoring,
    };
    // o regulamento muda as etapas nos dois casos (são regras da prova, não restrições escolhidas)
    try applyModules(memory, &run.base_plain, run.scoring.modules);
    try applyModules(memory, &run.base_constrained, run.scoring.modules);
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
        clipToModules(&run.genes[run.gene_count], run.scoring.modules);
        run.gene_count += 1;
    }
    if (run.gene_count == 0) return error.NoFreeVariable;
    const stages = if (problem.param("etapas")) |value| value else Value.null;
    run.population = std.math.clamp(integer(stages, "população", 16), 4, genetic.max_pop);
    run.generations = std.math.clamp(integer(stages, "gerações", 20), 1, max_generations);
    run.method = Method.fromKey(textOf(stages, "configurações", "gerações"));
    readGeneticOptions(run, stages);
    // o CMA-ES e a evolução diferencial guardam no máximo 64 aviões por geração
    if (run.method != .genetic) run.population = @min(run.population, @min(cmaes.max_lambda, differential.max_np));
    if (run.method == .differential) run.population = @max(run.population, 4);
    run.seed = @intCast(std.math.clamp(integer(problem.solver, "seed", 1), 0, std.math.maxInt(i32)));
    run.penalty = number(problem.solver, "penalty", 10);
    // as etapas de cada candidato da primeira busca (as outras partem destas)
    readStages(run, problem, stages, Value.null);
    // a primeira busca muda todos os genes livres do problema; as do pipeline (`params.fases`) acrescentam os delas
    run.phase_count = 1;
    run.phases[0] = .{ .constraints = own_constraints };
    for (0..run.gene_count) |j| {
        run.phases[0].active[j] = true;
        run.phases[0].lower[j] = run.genes[j].lower;
        run.phases[0].upper[j] = run.genes[j].upper;
    }
    if (problem.param("fases")) |phases| if (phases == .array) for (phases.array.items) |item| {
        if (run.phase_count == max_phases or item != .object) break;
        const before = run.phase_count;
        try preparePhase(run, memory, io, item, lists);
        if (run.phase_count > before) phaseStages(run, problem, stages, item, &run.phases[run.phase_count - 1]);
    };
    // as condições das buscas (o bloco "Se …"): `params.condições` [{fase, medida, op, valor, junção, ...}]
    if (problem.param("condições")) |conditions| if (conditions == .array) for (conditions.array.items) |item| {
        if (item != .object) continue;
        const index = integer(item, "fase", 0);
        if (index >= run.phase_count) continue;
        run.phases[index].condition = Condition.fromValue(item);
    };
    // as voltas (o bloco "Voltar para uma Busca"): `params.voltas` [{fase, ramo, para, vezes}]
    run.loop_count = 0;
    if (problem.param("voltas")) |loops| if (loops == .array) for (loops.array.items) |item| {
        if (item != .object or run.loop_count == max_loops) continue;
        const from = integer(item, "fase", 0);
        const to = integer(item, "para", 0);
        if (from >= run.phase_count or to >= run.phase_count) continue;
        run.loops[run.loop_count] = .{ .from = @intCast(from), .branch = Outcome.fromKey(textOf(item, "ramo", "sempre")), .to = @intCast(to), .times = std.math.clamp(integer(item, "vezes", 1), 1, max_trace) };
        run.loop_count += 1;
    };
    run.phases[0].fly = run.fly;
    run.phases[0].surfaces = run.surfaces;
    run.phases[0].checks = run.checks;
    run.part_count = 0;
    if (problem.param("partes")) |parts| if (parts == .array) for (parts.array.items) |item| {
        if (run.part_count == max_parts or item != .object) break;
        try preparePart(run, memory, io, item, lists);
    };
    insideSearch(run, stages);
    const processes = integer(stages, "processos", 0); // 0: um por núcleo
    run.workers = if (processes > 0) @min(processes, 16) else core.parallel.workers(16); // no navegador: 1
    run.evaluated.store(0, .release);
    run.generations_done.store(0, .release);
    run.stop.store(false, .release);
    run.failed[0] = 0;
}

/// lê as etapas de cada candidato em `run.fly`, `run.surfaces` e `run.checks`: as chaves de `own` (as de uma busca
/// do pipeline, `fases[k].etapas`) e, no que faltar, as de `stages` (`params.etapas`, as da primeira busca)
fn readStages(run: *Run, problem: *const problem_mod.Problem, stages: Value, own: Value) void {
    const source = if (own == .object) own else stages;
    const budget: usize = @intCast(std.math.clamp(integer(source, "avaliações", integer(stages, "avaliações", 24)), 1, 400));
    const fly_budget: usize = @intCast(std.math.clamp(integer(source, "avaliações_voa", integer(stages, "avaliações_voa", budget)), 1, 400));
    run.fly = stageOf(textOf(source, "voa", textOf(stages, "voa", "buscar")), fly_budget);
    if (run.fly) |*fly| fly.settings.good_enough = 0; // achou um que voa: para
    run.surfaces = stageOf(textOf(source, "superfícies", textOf(stages, "superfícies", "coordenadas")), budget);
    const stability = if (problem.param("estabilidade")) |value| value else Value.null;
    const takeoff = textOf(source, "decolagem", textOf(stages, "decolagem", summary.takeoff_default));
    run.checks = .{ .takeoff_6dof = std.mem.eql(u8, takeoff, "6gdl") or std.mem.eql(u8, takeoff, "6gdl_simples") };
    if (std.mem.eql(u8, takeoff, "6gdl_simples")) run.checks.takeoff_simple = .{
        .trigger = number(source, "acionamento", number(stages, "acionamento", 0)),
        .iterations = @intCast(std.math.clamp(integer(source, "iterações_massa", integer(stages, "iterações_massa", 20)), 1, 60)),
        .deflection = number(source, "deflexão_decolagem", number(stages, "deflexão_decolagem", 10)),
    };
    const geometry = if (problem.param("geometria")) |value| value else Value.null;
    if (geometry == .object) if (geometry.object.get("ligada")) |on| if (on == .bool and on.bool) {
        const one_piece = if (geometry.object.get("uma_peça")) |flag| flag == .bool and flag.bool else false;
        run.checks.geometry = .{ .rotation = number(geometry, "rotação", 12), .clearance = number(geometry, "folga", 0), .prop_clearance = number(geometry, "folga_hélice", 0.02), .one_piece = one_piece };
    };
    if (stability == .object) if (stability.object.get("ligada")) |on| if (on == .bool and on.bool) {
        run.checks.stability_level = @intCast(std.math.clamp(integer(stability, "nível", 2), 1, 4));
    };
}

/// o gene da entrada `input` (acrescentado se a rodada ainda não tem)
fn geneOf(run: *Run, memory: std.mem.Allocator, input: *const inputs.Input, lists: anytype) PrepareError!usize {
    for (run.genes[0..run.gene_count], 0..) |gene, j| if (std.mem.eql(u8, gene.key, input.key)) return j;
    if (run.gene_count == max_genes) return error.TooManyVariables;
    var options: []const []const u8 = &.{};
    if (input.kind == .list) {
        const listed = try lists.optionsOf(memory, input.key);
        const copies = try memory.alloc([]const u8, listed.len);
        for (listed, copies) |name, *copy| copy.* = try memory.dupe(u8, name);
        options = copies;
        if (options.len == 0) return error.EmptyList;
    }
    run.genes[run.gene_count] = .{ .key = try memory.dupe(u8, input.key), .label = input.label, .unit = input.unit, .kind = input.kind, .lower = input.lower, .upper = input.upper, .options = options };
    run.gene_count += 1;
    return run.gene_count - 1;
}

/// um bloco "Otimizar uma parte" a partir do `params.partes` do problema (o fluxo em blocos escreve)
fn preparePart(run: *Run, memory: std.mem.Allocator, io: std.Io, item: Value, lists: anytype) PrepareError!void {
    var part: Part = .{
        .phase = @intCast(std.math.clamp(integer(item, "fase", 0), 0, @as(i64, @intCast(run.phase_count - 1)))),
        .settings = .{
            .method = if (std.mem.eql(u8, textOf(item, "método", "cma-es"), "de")) .differential else .cma_es,
            .population = @intCast(std.math.clamp(integer(item, "população", 6), 4, maximize.max_population)),
            .generations = @intCast(std.math.clamp(integer(item, "gerações", 3), 0, 50)),
            .seed = @intCast(std.math.clamp(integer(item, "semente", 1), 0, std.math.maxInt(i32))),
        },
        .penalty = number(item, "penalidade", 10),
        .before_fly = if (item.object.get("antes_do_voa")) |flag| flag == .bool and flag.bool else false,
    };
    // "voar": procura um ponto que passa na conferência do Voa e para no primeiro que acha
    if (std.mem.eql(u8, textOf(item, "pontuação", "MTOW"), "voar")) {
        part.goal = .fly;
        part.settings.good_enough = 0;
    } else part.scoring = scoring_mod.loadWith(memory, io, textOf(item, "pontuação", "MTOW"), run.additions) catch |failure| switch (failure) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.NoScoring,
    };
    const variables = item.object.get("variáveis") orelse return;
    if (variables != .array) return;
    for (variables.array.items) |entry| {
        if (entry != .object or part.gene_count == maximize.max_dims) continue;
        const input = inputs.find(textOf(entry, "chave", "")) orelse continue;
        part.genes[part.gene_count] = try geneOf(run, memory, input, lists);
        part.lower[part.gene_count] = number(entry, "mínimo", input.lower);
        part.upper[part.gene_count] = @max(number(entry, "máximo", input.upper), part.lower[part.gene_count]);
        part.gene_count += 1;
    }
    if (part.gene_count == 0) return;
    run.parts[run.part_count] = part;
    run.part_count += 1;
}

/// "catálogo por fora" (`etapas.contínuas_por_dentro` = "sim"): a primeira busca muda só as listas (motor, hélice,
/// bateria, perfis) e, dentro de cada candidato, uma busca pequena (CMA-ES ou DE) acha as contínuas para aquela
/// combinação, com a mesma nota. Uma lista boa não morre por uma geometria ruim sorteada junto, nem o contrário
fn insideSearch(run: *Run, stages: Value) void {
    if (!std.mem.eql(u8, textOf(stages, "contínuas_por_dentro", "não"), "sim") or run.part_count == max_parts) return;
    var part: Part = .{
        .phase = 0,
        .settings = .{
            .method = if (std.mem.eql(u8, textOf(stages, "por_dentro_método", "cma-es"), "de")) .differential else .cma_es,
            .population = @intCast(std.math.clamp(integer(stages, "por_dentro_população", 6), 4, maximize.max_population)),
            .generations = @intCast(std.math.clamp(integer(stages, "por_dentro_gerações", 4), 1, 50)),
            .seed = @intCast(@max(run.seed, 0)),
        },
        .scoring = run.scoring,
        .penalty = run.penalty,
    };
    var lists_left = false;
    for (0..run.gene_count) |j| if (run.phases[0].active[j] and run.genes[j].kind == .list) {
        lists_left = true;
    };
    if (!lists_left) return; // sem lista livre, não há o que pôr por fora
    for (0..run.gene_count) |j| {
        if (!run.phases[0].active[j] or run.genes[j].kind != .continuous or part.gene_count == maximize.max_dims) continue;
        part.genes[part.gene_count] = j;
        part.lower[part.gene_count] = run.genes[j].lower;
        part.upper[part.gene_count] = run.genes[j].upper;
        part.gene_count += 1;
        run.phases[0].active[j] = false;
    }
    if (part.gene_count == 0) return;
    run.parts[run.part_count] = part;
    run.part_count += 1;
}

/// uma busca do pipeline a partir do `params.fases` do problema (o fluxo em blocos escreve)
fn preparePhase(run: *Run, memory: std.mem.Allocator, io: std.Io, item: Value, lists: anytype) PrepareError!void {
    var phase: Phase = .{
        .method = Method.fromKey(textOf(item, "método", "gerações")),
        .population = std.math.clamp(integer(item, "população", 16), 4, genetic.max_pop),
        .generations = std.math.clamp(integer(item, "gerações", 8), 1, max_generations),
        .seed = @intCast(std.math.clamp(integer(item, "semente", 1), 0, std.math.maxInt(i32))),
        .penalty = number(item, "penalidade", 10),
        .constraints = if (item.object.get("restrições")) |flag| flag != .bool or flag.bool else true,
        // sem "depois", a busca de antes na lista (o pipeline em fila de sempre)
        .parent = @intCast(@min(integer(item, "depois", run.phase_count - 1), run.phase_count - 1)),
        .branch = Outcome.fromKey(textOf(item, "ramo", "sempre")),
    };
    if (phase.method != .genetic) phase.population = @min(phase.population, @min(cmaes.max_lambda, differential.max_np));
    phase.scoring = scoring_mod.loadWith(memory, io, textOf(item, "pontuação", "MTOW"), run.additions) catch |failure| switch (failure) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.NoScoring,
    };
    const variables = item.object.get("variáveis") orelse return;
    if (variables != .array) return;
    for (variables.array.items) |entry| {
        if (entry != .object) continue;
        const key = textOf(entry, "chave", "");
        const input = inputs.find(key) orelse continue;
        const index = try geneOf(run, memory, input, lists);
        phase.active[index] = true;
        phase.lower[index] = number(entry, "mínimo", input.lower);
        phase.upper[index] = @max(number(entry, "máximo", input.upper), phase.lower[index]);
    }
    run.phases[run.phase_count] = phase;
    run.phase_count += 1;
}

/// as etapas de cada candidato numa busca do pipeline: as do item (`fases[k].etapas`) e, no que faltar, as da primeira
fn phaseStages(run: *Run, problem: *const problem_mod.Problem, stages: Value, item: Value, phase: *Phase) void {
    const first_fly = run.fly;
    const first_surfaces = run.surfaces;
    const first_checks = run.checks;
    const own = item.object.get("etapas") orelse Value.null;
    readStages(run, problem, stages, own);
    // as opções do genético: as da própria Busca, se o fluxo escreveu (senão, as da primeira)
    if (own == .object and own.object.get("ga_seleção") != null) {
        const first_genetic = geneticOf(run);
        readGeneticOptions(run, own);
        phase.genetic = geneticOf(run);
        useGenetic(run, first_genetic);
    }
    phase.fly = run.fly;
    phase.surfaces = run.surfaces;
    phase.checks = run.checks;
    run.fly = first_fly;
    run.surfaces = first_surfaces;
    run.checks = first_checks;
}

/// a entrada do avião que é a própria grandeza de uma regra (a busca não passa do limite dela)
const module_inputs = [_][2][]const u8{ .{ "b", "wing.span" }, .{ "S", "wing.area" } };

/// corta a faixa de um gene no limite que o regulamento dá para a grandeza dele
fn clipToModules(gene: *Gene, modules: []const scoring_mod.Module) void {
    for (modules) |item| for (module_inputs) |pair| {
        if (!std.mem.eql(u8, item.quantity, pair[0]) or !std.mem.eql(u8, gene.key, pair[1])) continue;
        switch (item.comparison) {
            .at_most => gene.upper = @max(@min(gene.upper, item.value), gene.lower),
            .at_least => gene.lower = @min(@max(gene.lower, item.value), gene.upper),
            .equal => {},
        }
    };
}

/// põe no projeto o que o regulamento muda: cada restrição de `grandeza` entra (ou troca a de mesma chave) nas
/// restrições do projeto, e cada `campo` ("requirements.obstacle_h") recebe o número
fn applyModules(memory: std.mem.Allocator, root: *Value, modules: []const scoring_mod.Module) !void {
    if (root.* != .object) return;
    for (modules) |item| {
        const section_name = if (item.field.len > 0) item.field[0 .. std.mem.indexOfScalar(u8, item.field, '.') orelse continue] else "requirements";
        const gop = try root.object.getOrPut(memory, section_name);
        if (!gop.found_existing or gop.value_ptr.* != .object) gop.value_ptr.* = .{ .object = .empty };
        const section = &gop.value_ptr.object;
        if (item.field.len > 0) {
            try section.put(memory, item.field[section_name.len + 1 ..], .{ .float = item.value });
            continue;
        }
        const list_entry = try section.getOrPut(memory, "constraints");
        if (!list_entry.found_existing or list_entry.value_ptr.* != .array) list_entry.value_ptr.* = .{ .array = std.json.Array.init(memory) };
        var object: std.json.ObjectMap = .empty;
        try object.put(memory, "key", .{ .string = item.quantity });
        try object.put(memory, "op", .{ .string = switch (item.comparison) {
            .at_most => "≤",
            .at_least => "≥",
            .equal => "=",
        } });
        try object.put(memory, "value", .{ .float = item.value });
        try object.put(memory, "active", .{ .bool = true });
        try object.put(memory, "tol", .{ .float = 0.02 });
        const list = &list_entry.value_ptr.array;
        const existing = for (list.items) |*entry| {
            if (entry.* == .object) if (entry.object.get("key")) |key| if (key == .string and std.mem.eql(u8, key.string, item.quantity)) break entry;
        } else null;
        if (existing) |entry| {
            // uma restrição do problema mais apertada que a regra fica (a regra é o limite da prova, não a meta)
            const own = entry.object;
            const own_value = if (own.get("value")) |value| (if (value == .float) value.float else if (value == .integer) @as(f64, @floatFromInt(value.integer)) else null) else null;
            const own_active = if (own.get("active")) |flag| flag != .bool or flag.bool else true;
            const own_sign = if (own.get("op")) |sign| (if (sign == .string) sign.string else "") else "";
            const same_sign = std.mem.eql(u8, own_sign, object.get("op").?.string);
            const stricter = if (own_value) |value| switch (item.comparison) {
                .at_most => value <= item.value,
                .at_least => value >= item.value,
                .equal => false,
            } else false;
            if (!(own_active and same_sign and stricter)) entry.* = .{ .object = object };
        } else try list.append(.{ .object = object });
    }
}

/// as restrições do problema no lugar das do projeto (o avaliador confere as do projeto)
fn writeConstraints(memory: std.mem.Allocator, root: *Value, constraints: []const problem_mod.Constraint) !void {
    if (root.* != .object) return;
    const gop = try root.object.getOrPut(memory, "requirements");
    if (!gop.found_existing or gop.value_ptr.* != .object) gop.value_ptr.* = .{ .object = .empty };
    var list = std.json.Array.init(memory);
    for (constraints) |constraint| {
        if (!inRegistry(constraint.key)) continue; // as do catálogo único a rodada confere (`pathLimits`)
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

/// verdadeiro se a grandeza é uma das restrições que as etapas do projeto conferem
fn inRegistry(key: []const u8) bool {
    for (design.registry.quantities) |item| if (std.mem.eql(u8, item.key, key)) return true;
    return false;
}

/// verdadeiro se as restrições do problema valem na primeira busca (o bloco Restrições está no fluxo)
fn constraintsOn(problem: *const problem_mod.Problem) bool {
    const stage_params = if (problem.param("etapas")) |value| value else Value.null;
    return !(stage_params == .object and if (stage_params.object.get("restrições")) |flag| flag == .bool and !flag.bool else false);
}

/// as grandezas criadas pelo usuário (`params.grandezas` [{nome, conta}]) e, com as restrições ligadas, as
/// restrições do problema sobre elas
pub fn additionsOf(memory: std.mem.Allocator, problem: *const problem_mod.Problem, with_rules: bool) !scoring_mod.Additions {
    var quantities: std.ArrayList(scoring_mod.Extra) = .empty;
    if (problem.param("grandezas")) |listed| if (listed == .array) for (listed.array.items) |item| {
        const name = textOf(item, "nome", "");
        const text = textOf(item, "conta", "");
        if (name.len == 0 or text.len == 0) continue;
        try quantities.append(memory, .{ .name = try memory.dupe(u8, name), .text = try memory.dupe(u8, text) });
    };
    var rules: std.ArrayList(scoring_mod.Rule) = .empty;
    if (with_rules) for (problem.constraints) |constraint| {
        if (!constraint.active) continue;
        const is_user = for (quantities.items) |extra| {
            if (std.mem.eql(u8, extra.name, constraint.key)) break true;
        } else false;
        if (!is_user) continue;
        try rules.append(memory, .{ .name = try memory.dupe(u8, constraint.key), .comparison = switch (constraint.comparison) {
            .at_most => .at_most,
            .at_least => .at_least,
            .equal => .equal,
        }, .value = constraint.value });
    };
    return .{ .quantities = quantities.items, .rules = rules.items };
}

/// as restrições ligadas sobre números do avião (os caminhos do catálogo único, fora do registro)
fn pathLimits(memory: std.mem.Allocator, constraints: []const problem_mod.Constraint) ![]const evaluate.Limit {
    var limits: std.ArrayList(evaluate.Limit) = .empty;
    for (constraints) |constraint| {
        if (!constraint.active or inRegistry(constraint.key) or !aircraft_values.valid(constraint.key)) continue;
        const entry = catalog.find(constraint.key);
        try limits.append(memory, .{
            .path = try memory.dupe(u8, constraint.key),
            .comparison = switch (constraint.comparison) {
                .at_most => .at_most,
                .at_least => .at_least,
                .equal => .equal,
            },
            .value = constraint.value,
            .tolerance = constraint.tolerance,
            .label = if (entry) |found| found.label else "",
        });
    }
    return limits.items;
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
/// as opções do algoritmo genético (`etapas.ga_*`); sem elas, a configuração especializada do núcleo
/// as opções do genético que a rodada usa agora
fn geneticOf(run: *const Run) GeneticSettings {
    return .{ .options = run.ga_options, .network = run.ga_network, .p_mut = run.ga_p_mut, .sigma = run.ga_sigma, .elite = run.ga_elite };
}

/// passa a usar as opções do genético de uma busca
fn useGenetic(run: *Run, settings: GeneticSettings) void {
    run.ga_options = settings.options;
    run.ga_network = settings.network;
    run.ga_p_mut = settings.p_mut;
    run.ga_sigma = settings.sigma;
    run.ga_elite = settings.elite;
}

fn readGeneticOptions(run: *Run, stages: Value) void {
    var options = genetic.specialized;
    const selection = textOf(stages, "ga_seleção", "torneio");
    options.selection = if (std.mem.eql(u8, selection, "posição")) .rank else if (std.mem.eql(u8, selection, "roleta")) .roulette else .tournament;
    options.tournament_size = std.math.clamp(integer(stages, "ga_torneio", 3), 2, 16);
    const crossover = textOf(stages, "ga_cruzamento", "sbx");
    options.crossover = if (std.mem.eql(u8, crossover, "1 ponto")) .one_point else if (std.mem.eql(u8, crossover, "2 pontos")) .two_point else .sbx;
    options.sbx_eta = number(stages, "ga_eta_sbx", 15);
    options.mutation = if (std.mem.eql(u8, textOf(stages, "ga_mutação", "polinomial"), "gaussiana")) .gaussian else .polynomial;
    options.polynomial_eta = number(stages, "ga_eta_mutação", 20);
    options.edge_probability = std.math.clamp(number(stages, "ga_borda", 10) / 100, 0, 1);
    const curve = textOf(stages, "ga_diversidade", "reta");
    options.diversity_curve = if (std.mem.eql(u8, curve, "desligada")) .off else if (std.mem.eql(u8, curve, "sigmoide")) .sigmoid else if (std.mem.eql(u8, curve, "sigmoide invertida")) .inverse_sigmoid else .linear;
    const last = number(stages, "ga_p_mut_fim", 5);
    options.p_mut_end = if (last < 0) null else last / 100;
    options.unique_elite = !std.mem.eql(u8, textOf(stages, "ga_elite_única", "sim"), "não");
    options.tabu_on = !std.mem.eql(u8, textOf(stages, "ga_tabu", "sim"), "não");
    options.latin_start = !std.mem.eql(u8, textOf(stages, "ga_latino", "sim"), "não");
    options.islands = std.math.clamp(integer(stages, "ga_ilhas", 1), 1, 16);
    options.migration_every = std.math.clamp(integer(stages, "ga_migração", 5), 1, 1000);
    options.immigrants = std.math.clamp(number(stages, "ga_imigrantes", 0) / 100, 0, 0.9);
    options.restart_after = std.math.clamp(integer(stages, "ga_recomeço", 0), 0, 1000);
    run.ga_options = options;
    run.ga_network = std.mem.eql(u8, textOf(stages, "ga_ilhas_rede", "não"), "sim");
    run.ga_p_mut = std.math.clamp(number(stages, "ga_p_mut", 100 * genetic.specialized_p_mut) / 100, 0, 1);
    run.ga_sigma = number(stages, "ga_sigma", 0.1);
    run.ga_elite = std.math.clamp(integer(stages, "ga_elite", 2), 0, 16);
}

fn geneticConfig(run: *const Run, generation: usize) genetic.GaCfg {
    var config: genetic.GaCfg = .{ .n_genes = @intCast(run.active_count), .pop = @intCast(run.population), .elite = @intCast(run.ga_elite), .seed = run.seed, .generation = @intCast(generation), .p_mut = run.ga_p_mut, .sigma = run.ga_sigma };
    for (run.active[0..run.active_count], 0..) |gene_index, j| {
        const gene = run.genes[gene_index];
        config.card[j] = if (gene.kind == .list) @intCast(gene.options.len) else 0;
        config.lo[j] = gene.lower;
        config.hi[j] = gene.upper;
    }
    return config;
}

/// passa a avaliar como a busca `k`: a nota, a penalidade, o projeto, as etapas, as restrições e os genes que ela
/// muda (quem ajuda numa sala chama isto antes de cada lote de outra busca)
pub fn usePhase(run: *Run, k: usize) void {
    const phase = run.phases[k];
    run.current_phase = @intCast(k);
    run.scoring = phase.scoring;
    run.penalty = phase.penalty;
    run.base = if (phase.constraints) run.base_constrained else run.base_plain;
    run.fly = phase.fly;
    run.surfaces = phase.surfaces;
    run.checks = phase.checks;
    run.checks.limits = if (phase.constraints) run.path_limits else &.{};
    if (phase.genetic orelse run.phases[0].genetic) |settings| useGenetic(run, settings);
    run.active_count = 0;
    for (0..run.gene_count) |j| if (phase.active[j]) {
        run.active[run.active_count] = j;
        run.active_count += 1;
        run.genes[j].lower = phase.lower[j];
        run.genes[j].upper = phase.upper[j];
    };
}

/// a rodada inteira (chamar fora do laço da tela, por `ui.jobs`), com o método escolhido
pub fn execute(run: *Run, io: std.Io) void {
    var execution = Execution.start(run);
    defer execution.deinit();
    while (execution.nextBatch()) |batch| {
        evaluateBatch(run, io, batch.first, batch.count);
        execution.batchDone();
    }
}

/// os aviões de uma geração: as avaliações `first .. first + count`
pub const Batch = struct { first: usize, count: usize };

/// a rodada em passos: `nextBatch` prepara os aviões de uma geração (os valores vão para `run.values`), quem chama os
/// avalia, e `batchDone` leva as notas para a busca. `execute` faz isso até o fim; na página do navegador, `Paced` faz
/// um pedaço por quadro
pub const Execution = struct {
    run: *Run,
    next_phase: ?usize = 0,
    search: ?*Search = null,
    batch: Batch = .{ .first = 0, .count = 0 },

    /// a memória da busca que está rodando (fora da pilha: com as ilhas na rede, uma geração pode ter mil aviões)
    const Search = struct {
        points: [genetic.max_pop * max_genes]f64, // a geração (os genes, ou os pontos normalizados)
        trials: [genetic.max_pop * max_genes]f64, // os filhos, ou os testes da evolução diferencial
        fitness: [genetic.max_pop]f64,
        trial_fitness: [genetic.max_pop]f64,
        cma: cmaes.CmaState,
        config: genetic.GaCfg,
        options: genetic.Options,
        failed: []f64, // os que não fecharam (os genes que a busca propôs): o tabu da geração seguinte
        failed_rows: usize,
        best_so_far: f64,
        stalled: usize, // gerações sem a melhor nota subir (para o recomeço)
        generation: usize,
        own_population: usize,
        over: bool,

        comptime {
            std.debug.assert(genetic.max_pop >= differential.max_np and genetic.max_pop >= cmaes.max_lambda);
        }
    };

    /// prepara a rodada (sem avaliar nada); `run` já passou por `prepare`
    pub fn start(run: *Run) Execution {
        // a primeira busca é a dos campos (a tela pode ter mudado as gerações antes de começar)
        run.phases[0].method = run.method;
        run.phases[0].population = run.population;
        run.phases[0].generations = run.generations;
        run.phases[0].seed = run.seed;
        run.phases[0].scoring = run.scoring;
        run.phases[0].penalty = run.penalty;
        run.phases[0].genetic = geneticOf(run);
        run.generation_offset = 0;
        run.fixed = @splat(std.math.nan(f64)); // a primeira busca: os genes que ela não muda ficam no valor do avião
        run.phase_trace_count = 0;
        for (run.loops[0..run.loop_count]) |*loop| loop.used = 0;
        return .{ .run = run };
    }

    /// libera a memória da busca (no fim ou numa rodada largada no meio)
    pub fn deinit(execution: *Execution) void {
        const search = execution.search orelse return;
        execution.run.population = search.own_population;
        if (search.failed.len > 0) std.heap.page_allocator.free(search.failed);
        std.heap.page_allocator.destroy(search);
        execution.search = null;
    }

    /// os próximos aviões a avaliar; nulo: a rodada acabou
    pub fn nextBatch(execution: *Execution) ?Batch {
        while (true) {
            if (execution.search) |search| {
                if (execution.propose(search)) |batch| {
                    execution.batch = batch;
                    return batch;
                }
                execution.deinit();
                execution.chooseNext();
            } else if (!execution.beginPhase()) return null;
        }
    }

    /// começa a busca `next_phase`; falso: não há outra, ou a rodada parou
    fn beginPhase(execution: *Execution) bool {
        const run = execution.run;
        const k = execution.next_phase orelse return false;
        execution.next_phase = null;
        const phase = run.phases[k];
        if (run.stop.load(.acquire) or run.phase_trace_count == max_trace) return false;
        if (run.phase_trace_count > 0) {
            // as outras buscas partem do melhor avião da busca de antes
            const done = run.evaluated.load(.acquire);
            const best_before = run.best(done) orelse return false;
            @memcpy(run.fixed[0..run.gene_count], run.values[best_before][0..run.gene_count]);
            run.generation_offset = run.generations_done.load(.acquire);
        }
        if (run.generation_offset + phase.generations > max_generations) return false;
        run.current_phase = @intCast(k);
        run.revisit = std.mem.indexOfScalar(u8, run.phase_trace[0..run.phase_trace_count], @intCast(k)) != null;
        run.phase_trace[run.phase_trace_count] = @intCast(k);
        run.phase_trace_count += 1;
        run.phase_first = run.evaluated.load(.acquire);
        run.phase_fired = false;
        run.method = phase.method;
        run.population = phase.population;
        run.generations = phase.generations;
        // numa volta, outra semente (senão a busca sorteia os mesmos aviões de antes)
        run.seed = phase.seed +% @as(i32, @intCast(run.phase_trace_count));
        if (!run.revisit) run.seed = phase.seed;
        usePhase(run, k);
        if (run.active_count == 0 or !execution.beginSearch()) execution.chooseNext();
        return true;
    }

    /// a primeira geração do método da busca; falso se ele não começa
    fn beginSearch(execution: *Execution) bool {
        const run = execution.run;
        const search = std.heap.page_allocator.create(Search) catch return false;
        search.failed = &.{};
        search.failed_rows = 0;
        search.best_so_far = std.math.nan(f64);
        search.stalled = 0;
        search.generation = 0;
        search.own_population = run.population;
        search.over = false;
        execution.search = search;
        const middle: [max_genes]f64 = @splat(0.5);
        switch (run.method) {
            .genetic => beginGenetic(run, search),
            // a geração sai de uma elipse que aprende a forma da região boa (começa no meio das faixas)
            .cma_es => cmaes.init(&search.cma, run.active_count, middle[0..run.active_count], 0.3, @intCast(run.population), run.seed),
            // a primeira geração é sorteada
            .differential => if (!differential.initPop(run.active_count, run.population, middle[0..run.active_count], @intCast(run.seed), search.points[0 .. run.population * run.active_count])) {
                execution.deinit();
                return false;
            },
        }
        return true;
    }

    /// o algoritmo genético do núcleo, gene a gene (as listas como índices)
    fn beginGenetic(run: *Run, search: *Search) void {
        // ilhas na rede: cada computador da sala (este e os que ajudam) ganha uma ilha com a população da Busca
        const islands = networkIslands(run);
        run.population = @min(run.population * islands, genetic.max_pop);
        search.options = run.ga_options;
        if (islands > 1) search.options.islands = islands;
        search.config = geneticConfig(run, 0);
        genetic.initWith(&search.config, search.options, search.points[0 .. run.population * run.active_count]);
        // numa volta, o melhor avião de antes entra na primeira geração (a busca não perde o que já achou)
        if (run.revisit) for (run.active[0..run.active_count], 0..) |gene_index, j| {
            const value = run.fixed[gene_index];
            if (!std.math.isNan(value)) search.points[j] = std.math.clamp(value, run.genes[gene_index].lower, run.genes[gene_index].upper);
        };
        search.failed = std.heap.page_allocator.alloc(f64, max_evaluations * @max(run.active_count, 1)) catch &.{};
    }

    /// põe a geração da vez em `run.values`; nulo: a busca acabou
    fn propose(execution: *Execution, search: *Search) ?Batch {
        const run = execution.run;
        const dims = run.active_count;
        // a evolução diferencial avalia sempre a geração sorteada
        if (search.over or (search.generation >= run.generations and !(run.method == .differential and search.generation == 0))) return null;
        const count: usize = if (run.method == .cma_es) @intCast(search.cma.lambda) else run.population;
        const first = run.evaluated.load(.acquire);
        var points: []const f64 = search.points[0 .. count * dims];
        switch (run.method) {
            .genetic => {},
            .cma_es => cmaes.ask(&search.cma, search.points[0 .. count * dims]),
            // cada avião ganha um teste feito com a diferença entre outros dois
            .differential => if (search.generation > 0) {
                if (!differential.trialsWith(dims, count, search.points[0 .. count * dims], search.fitness[0..count], .{}, @intCast(run.seed), search.generation, search.trials[0 .. count * dims])) return null;
                points = search.trials[0 .. count * dims];
            },
        }
        if (first + count > max_evaluations or run.stop.load(.acquire)) return null;
        for (0..count) |k| {
            var row: [max_genes]f64 = undefined;
            for (run.active[0..dims], 0..) |gene_index, j| row[j] = if (run.method == .genetic) points[k * dims + j] else denormalize(run, gene_index, points[k * dims + j]);
            writeRow(run, first + k, row[0..dims], search.generation);
        }
        return .{ .first = first, .count = count };
    }

    /// a geração de `nextBatch` foi avaliada (`run.evaluated` passou dela; senão, a rodada parou no meio): a busca
    /// aprende com as notas
    pub fn batchDone(execution: *Execution) void {
        const run = execution.run;
        const search = execution.search orelse return;
        const first = execution.batch.first;
        const count = execution.batch.count;
        const dims = run.active_count;
        search.over = true;
        if (run.evaluated.load(.acquire) < first + count) return;
        const generation = search.generation;
        const before = search.best_so_far;
        const testing = run.method == .differential and generation > 0;
        const fitness = if (testing) search.trial_fitness[0..count] else search.fitness[0..count];
        recordGeneration(run, generation, first, count, fitness, &search.best_so_far);
        if (run.method == .genetic) run.generation_diversity[run.generation_offset + generation] = genetic.diversity(&search.config, search.points[0 .. count * dims]);
        if (phaseShouldEnd(run)) return;
        switch (run.method) {
            .genetic => {
                for (0..count) |k| if (!run.ok[first + k] and (search.failed_rows + 1) * dims <= search.failed.len) {
                    @memcpy(search.failed[search.failed_rows * dims .. (search.failed_rows + 1) * dims], search.points[k * dims .. (k + 1) * dims]);
                    search.failed_rows += 1;
                };
                search.config = geneticConfig(run, generation + 1);
                var options = search.options;
                options.total_generations = run.generations;
                if (options.tabu_on) options.tabu = search.failed[0 .. search.failed_rows * dims];
                search.stalled = if (search.best_so_far > before or (std.math.isNan(before) and !std.math.isNan(search.best_so_far))) 0 else search.stalled + 1;
                options.stalled = search.stalled;
                if (options.restart_after > 0 and search.stalled >= options.restart_after) search.stalled = 0;
                genetic.nextWith(&search.config, options, search.points[0 .. count * dims], search.fitness[0..count], search.trials[0 .. count * dims]);
                @memcpy(search.points[0 .. count * dims], search.trials[0 .. count * dims]);
            },
            .cma_es => cmaes.tell(&search.cma, search.points[0 .. count * dims], fitness),
            // o teste só fica se for pelo menos tão bom
            .differential => if (testing) {
                _ = differential.select(dims, count, search.points[0 .. count * dims], search.fitness[0..count], search.trials[0 .. count * dims], fitness);
            },
        }
        search.over = false;
        search.generation += 1;
    }

    /// a próxima: a primeira busca ligada na que acabou pela saída em que ela terminou (ou ligada direto)
    fn chooseNext(execution: *Execution) void {
        const run = execution.run;
        const k: usize = run.current_phase;
        const outcome: Outcome = if (run.phase_fired) .yes else .no;
        // primeiro as voltas que ainda têm vez (o "for"); esgotadas, segue pela Busca ligada
        for (run.loops[0..run.loop_count]) |*loop| {
            if (loop.from != k or !(loop.branch == .always or loop.branch == outcome) or loop.used >= loop.times) continue;
            if (loop.to >= run.phase_count) continue;
            loop.used += 1;
            execution.next_phase = loop.to;
            return;
        }
        for (run.phases[0..run.phase_count], 0..) |candidate, j| {
            if (j == 0 or candidate.parent == null or candidate.parent.? != k) continue;
            if (candidate.branch == .always or candidate.branch == outcome) {
                execution.next_phase = j;
                return;
            }
        }
    }
};

/// a rodada um pedaço por vez, para a página do navegador, onde nada pode prender a tela: as contas vão para `remote`
/// (os Web Workers) e cada `step` manda o que cabe e recebe o que voltou. Dá o mesmo resultado que `execute`
pub const Paced = struct {
    execution: Execution,
    batch: ?Batch = null,
    next: usize = 0, // a próxima avaliação da geração a mandar

    /// começa a rodada (`run` já passou por `prepare`)
    pub fn start(run: *Run) Paced {
        return .{ .execution = Execution.start(run) };
    }

    /// larga a rodada (o que já foi avaliado fica) e libera a memória da busca
    pub fn deinit(paced: *Paced) void {
        paced.execution.deinit();
    }

    /// um passo; falso quando a rodada acabou ou parou
    pub fn step(paced: *Paced, io: std.Io, remote: Remote) bool {
        const run = paced.execution.run;
        if (run.stop.load(.acquire)) return false;
        const batch = paced.batch orelse blk: {
            const fresh = paced.execution.nextBatch() orelse return false;
            for (run.finished[fresh.first .. fresh.first + fresh.count]) |*flag| flag.store(false, .release);
            paced.batch = fresh;
            paced.next = fresh.first;
            break :blk fresh;
        };
        const end = batch.first + batch.count;
        var bytes: [max_message]u8 = undefined;
        while (paced.next < end) : (paced.next += 1) {
            if (fromCache(run, paced.next, batch.first)) {
                finish(run, paced.next, end);
            } else if (!remote.vtable.send(remote.context, @intCast(paced.next), encodeJob(run, paced.next, &bytes))) break;
        }
        var job: u32 = 0;
        var length: usize = 0;
        while (remote.vtable.receive(remote.context, &job, &bytes, &length)) {
            if (job < batch.first or job >= end or run.finished[job].load(.acquire)) continue;
            if (!applyResult(run, job, bytes[0..length])) evaluateFresh(run, io, job);
            finish(run, job, end);
        }
        // sem ninguém para mandar (o navegador não deixou criar os trabalhadores): uma por passo, aqui mesmo
        if (paced.next < end and !remote.helping()) {
            evaluateFresh(run, io, paced.next);
            finish(run, paced.next, end);
            paced.next += 1;
        }
        // quem parou no meio de uma conta: ela volta para cá
        if (remote.vtable.lost(remote.context, &job)) if (job >= batch.first and job < end and !run.finished[job].load(.acquire)) {
            evaluateFresh(run, io, job);
            finish(run, job, end);
        };
        if (paced.next == end and allFinished(run, batch.first, end)) {
            run.evaluated.store(end, .release);
            paced.execution.batchDone();
            paced.batch = null;
        }
        return true;
    }
};

/// os números da busca que está rodando, na ordem de `Condition.Measure`
pub fn phaseMeasures(run: *const Run) [@typeInfo(Condition.Measure).@"enum".fields.len]f64 {
    const done = run.evaluated.load(.acquire);
    const first = @min(run.phase_first, done);
    const generations = run.generations_done.load(.acquire) -| run.generation_offset;
    var feasible: f64 = 0;
    var best_score = std.math.nan(f64);
    for (first..done) |i| {
        if (run.ok[i]) feasible += 1;
        if (run.ok[i] and !std.math.isNan(run.nota[i]) and (std.math.isNan(best_score) or run.nota[i] > best_score)) best_score = run.nota[i];
    }
    // a última geração: as `population` avaliações mais novas da busca
    const last_count = @min(run.population, done - first);
    var feasible_last: f64 = 0;
    for (done - last_count..done) |i| feasible_last += @floatFromInt(@intFromBool(run.ok[i]));
    // gerações sem melhorar: desde a última vez que a melhor nota da busca subiu
    var stalled: f64 = 0;
    if (generations > 1) {
        const last = run.generation_offset + generations - 1;
        var g = last;
        while (g > run.generation_offset and !(run.generation_best[g] > run.generation_best[g - 1])) : (g -= 1) stalled += 1;
    }
    const diversity = if (generations > 0) run.generation_diversity[run.generation_offset + generations - 1] else std.math.nan(f64);
    return .{
        @floatFromInt(done - first),
        @floatFromInt(generations),
        feasible,
        if (last_count > 0) 100 * feasible_last / @as(f64, @floatFromInt(last_count)) else std.math.nan(f64),
        stalled,
        diversity,
        best_score,
    };
}

/// depois de cada geração: verdadeiro se a condição da busca ficou verdadeira (ela para e segue pelo "sim")
fn phaseShouldEnd(run: *Run) bool {
    const condition = run.phases[run.current_phase].condition orelse return false;
    if (!condition.met(phaseMeasures(run))) return false;
    run.phase_fired = true;
    return true;
}

/// a linha de valores de um candidato: os genes da busca vêm de `active_values`, os outros de `fixed`
fn writeRow(run: *Run, i: usize, active_values: []const f64, generation: usize) void {
    @memcpy(run.values[i][0..run.gene_count], run.fixed[0..run.gene_count]);
    for (run.active[0..run.active_count], 0..) |gene_index, j| run.values[i][gene_index] = active_values[j];
    run.generation_of[i] = @intCast(run.generation_offset + generation);
    run.phase_of[i] = run.current_phase;
}

/// anota a melhor e a média da geração (na contagem da rodada inteira)
fn recordGeneration(run: *Run, generation: usize, first: usize, count: usize, fitness: []f64, best_so_far: *f64) void {
    var sum: f64 = 0;
    var counted: f64 = 0;
    for (0..count) |k| {
        const score = run.score[first + k];
        fitness[k] = score;
        // o gráfico mostra a nota do regulamento, e só de quem fecha
        if (std.math.isNan(score) or !run.ok[first + k]) continue;
        const nota = run.nota[first + k];
        best_so_far.* = if (std.math.isNan(best_so_far.*)) nota else @max(best_so_far.*, nota);
        sum += nota;
        counted += 1;
    }
    const global = run.generation_offset + generation;
    run.generation_best[global] = best_so_far.*;
    run.generation_mean[global] = if (counted > 0) sum / counted else std.math.nan(f64);
    run.generations_done.store(global + 1, .release);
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

/// quantas ilhas a busca genética roda com as ilhas na rede ligadas: um por computador da sala (1 sem sala)
fn networkIslands(run: *const Run) usize {
    if (!run.ga_network) return 1;
    const remote = run.remote orelse return 1;
    const most = @max(genetic.max_pop / @max(run.population, 1), 1);
    return std.math.clamp(1 + remote.machines(), 1, most);
}

/// avalia as avaliações `first .. first + count` em paralelo; `evaluated` sobe na ordem, a cada uma que acaba
fn evaluateBatch(run: *Run, io: std.Io, first: usize, count: usize) void {
    var next = std.atomic.Value(usize).init(first);
    const Worker = struct {
        fn work(owner: *Run, worker_io: std.Io, cursor: *std.atomic.Value(usize), end: usize, cursor_start: usize) void {
            while (!owner.stop.load(.acquire)) {
                const i = cursor.fetchAdd(1, .monotonic);
                if (i >= end) return;
                evaluateOne(owner, worker_io, i, cursor_start);
                owner.finished[i].store(true, .release);
                advance(owner, end);
            }
        }
    };
    for (run.finished[first .. first + count]) |*flag| flag.store(false, .release);
    var threads: [16]?std.Thread = @splat(null);
    // com ajudantes numa sala, esta thread só reparte o trabalho; as outras fazem as contas daqui
    const remote = if (run.remote) |found| if (found.helping()) found else null else null;
    const extra = if (remote != null) @min(run.workers, count) else @min(run.workers, count) -| 1;
    for (threads[0..extra]) |*thread| thread.* = core.parallel.spawn(Worker.work, .{ run, io, &next, first + count, first }); // sem threads (o navegador): esta faz tudo
    if (remote) |helpers| dispatch(run, io, helpers, &next, first, count) else Worker.work(run, io, &next, first + count, first);
    for (threads[0..extra]) |thread| if (thread) |started| started.join();
    if (!run.stop.load(.acquire)) run.evaluated.store(first + count, .release);
}

/// os computadores de uma sala que ajudam nas contas (a tela implementa; a rodada não sabe de rede)
pub const Remote = struct {
    context: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        /// há alguém ajudando agora
        helping: *const fn (context: *anyopaque) bool,
        /// manda o avião `job` (os bytes de `encodeJob`) a quem tem vaga; falso se ninguém tem
        send: *const fn (context: *anyopaque, job: u32, bytes: []const u8) bool,
        /// o próximo resultado que chegou (os bytes de `encodeResult`); falso se nenhum
        receive: *const fn (context: *anyopaque, job: *u32, bytes: []u8, length: *usize) bool,
        /// os trabalhos de quem saiu da sala e não vão mais voltar: devolve um por vez
        lost: *const fn (context: *anyopaque, job: *u32) bool,
        /// quantos computadores ajudam agora (sem contar este)
        machines: *const fn (context: *anyopaque) usize,
    };

    /// há alguém ajudando agora
    pub fn helping(remote: Remote) bool {
        return remote.vtable.helping(remote.context);
    }

    /// quantos computadores ajudam agora (sem contar este)
    pub fn machines(remote: Remote) usize {
        return remote.vtable.machines(remote.context);
    }
};

/// o maior trabalho e o maior resultado (bytes)
pub const max_message = 4096;

/// reparte as avaliações `first .. first + count` entre os ajudantes da sala, enquanto as threads daqui pegam as
/// mesmas do mesmo contador; o resultado de cada um entra como se tivesse sido feito aqui
fn dispatch(run: *Run, io: std.Io, remote: Remote, next: *std.atomic.Value(usize), first: usize, count: usize) void {
    const end = first + count;
    var bytes: [max_message]u8 = undefined;
    var pending: usize = 0; // mandados e ainda sem resposta
    var held: ?usize = null; // tirado do contador, esperando vaga num ajudante
    while (!run.stop.load(.acquire)) {
        var busy = false;
        // manda enquanto alguém tem vaga
        while (true) {
            const i = held orelse blk: {
                const taken = next.fetchAdd(1, .monotonic);
                if (taken >= end) break;
                break :blk taken;
            };
            held = null;
            if (fromCache(run, i, first)) {
                finish(run, i, end);
                continue;
            }
            const job = encodeJob(run, i, &bytes);
            if (!remote.vtable.send(remote.context, @intCast(i), job)) {
                held = i;
                break;
            }
            pending += 1;
            busy = true;
        }
        // recebe o que voltou
        var job: u32 = 0;
        var length: usize = 0;
        while (remote.vtable.receive(remote.context, &job, &bytes, &length)) {
            busy = true;
            if (job < first or job >= end or run.finished[job].load(.acquire)) continue;
            if (!applyResult(run, job, bytes[0..length])) evaluateFresh(run, io, job);
            finish(run, job, end);
            pending -|= 1;
        }
        // quem saiu: a conta volta para cá
        while (remote.vtable.lost(remote.context, &job)) {
            busy = true;
            if (job < first or job >= end or run.finished[job].load(.acquire)) continue;
            evaluateFresh(run, io, job);
            finish(run, job, end);
            pending -|= 1;
        }
        // sem ajudante (a sala fechou): o que ficou na mão é feito aqui
        if (held) |i| if (!remote.helping()) {
            held = null;
            evaluateFresh(run, io, i);
            finish(run, i, end);
            busy = true;
        };
        if (held == null and next.load(.monotonic) >= end and pending == 0) break;
        if (held == null and next.load(.monotonic) >= end and allFinished(run, first, end)) break;
        if (!busy) io.sleep(.fromMilliseconds(1), .awake) catch {};
    }
}

fn finish(run: *Run, i: usize, end: usize) void {
    run.finished[i].store(true, .release);
    advance(run, end);
}

fn allFinished(run: *const Run, first: usize, end: usize) bool {
    for (run.finished[first..end]) |*flag| if (!flag.load(.acquire)) return false;
    return true;
}

/// o pedido de um avião: a busca e o valor de cada gene (já com os fixos da busca)
pub fn encodeJob(run: *const Run, i: usize, buffer: *[max_message]u8) []const u8 {
    var writer: Bytes = .{ .buffer = buffer };
    writer.int(u8, run.phase_of[i]);
    writer.int(u16, @intCast(run.gene_count));
    for (run.values[i][0..run.gene_count]) |value| writer.float(value);
    return writer.written();
}

/// (quem ajuda) avalia o pedido `job` na vaga `slot` e escreve o resultado em `out`; nulo se o pedido não serve
/// (outro número de genes) ou se a busca dele não é a de agora (`phase` diz qual é)
pub fn evaluateJob(run: *Run, io: std.Io, slot: usize, job: []const u8, out: *[max_message]u8) ?[]const u8 {
    var reader: Bytes = .{ .buffer = @constCast(job), .length = job.len };
    const phase = reader.read(u8) orelse return null;
    const genes = reader.read(u16) orelse return null;
    if (genes != run.gene_count or phase >= run.phase_count or phase != run.current_phase) return null;
    for (0..genes) |j| run.values[slot][j] = reader.readFloat() orelse return null;
    run.phase_of[slot] = phase;
    evaluateFresh(run, io, slot);
    return encodeResult(run, slot, out);
}

/// a busca de um pedido (para quem ajuda trocar de busca antes de avaliar)
pub fn phaseOfJob(job: []const u8) ?u8 {
    return if (job.len > 0) job[0] else null;
}

/// o resultado de um avião: os valores depois das etapas, os números e o motivo
fn encodeResult(run: *const Run, i: usize, buffer: *[max_message]u8) []const u8 {
    var writer: Bytes = .{ .buffer = buffer };
    writer.int(u16, @intCast(run.gene_count));
    for (run.values[i][0..run.gene_count]) |value| writer.float(value);
    for ([_]f64{ run.mtow[i], run.empty[i], run.span[i], run.battery[i], run.nota[i], run.score[i] }) |value| writer.float(value);
    writer.int(u8, @intFromBool(run.ok[i]));
    writer.int(u8, run.why_len[i]);
    writer.raw(run.why[i][0..run.why_len[i]]);
    for (run.slots[i]) |value| writer.float(value);
    return writer.written();
}

/// põe na avaliação `i` o resultado que veio de um ajudante; falso se os bytes não servem
fn applyResult(run: *Run, i: usize, bytes: []const u8) bool {
    var reader: Bytes = .{ .buffer = @constCast(bytes), .length = bytes.len };
    const genes = reader.read(u16) orelse return false;
    if (genes != run.gene_count) return false;
    var values: [max_genes]f64 = undefined;
    for (values[0..genes]) |*value| value.* = reader.readFloat() orelse return false;
    var numbers: [6]f64 = undefined;
    for (&numbers) |*value| value.* = reader.readFloat() orelse return false;
    const ok = reader.read(u8) orelse return false;
    const why_len = reader.read(u8) orelse return false;
    if (why_len > why_length) return false;
    const why = reader.rawRead(why_len) orelse return false;
    var slots: [core.optim.types.max_slots]f64 = undefined;
    for (&slots) |*value| value.* = reader.readFloat() orelse return false;
    @memcpy(run.values[i][0..genes], values[0..genes]);
    run.mtow[i] = numbers[0];
    run.empty[i] = numbers[1];
    run.span[i] = numbers[2];
    run.battery[i] = numbers[3];
    run.nota[i] = numbers[4];
    run.score[i] = numbers[5];
    run.ok[i] = ok != 0;
    @memcpy(run.why[i][0..why_len], why);
    run.why_len[i] = why_len;
    run.slots[i] = slots;
    return true;
}

/// bytes em little-endian, sem alocar (os pedidos e resultados da sala)
const Bytes = struct {
    buffer: []u8,
    length: usize = 0,
    position: usize = 0,
    full: bool = false,

    fn int(bytes: *Bytes, comptime T: type, value: T) void {
        const size = @sizeOf(T);
        if (bytes.length + size > bytes.buffer.len) return bytes.fail();
        std.mem.writeInt(T, bytes.buffer[bytes.length..][0..size], value, .little);
        bytes.length += size;
    }

    fn float(bytes: *Bytes, value: f64) void {
        bytes.int(u64, @bitCast(value));
    }

    fn raw(bytes: *Bytes, data: []const u8) void {
        if (bytes.length + data.len > bytes.buffer.len) return bytes.fail();
        @memcpy(bytes.buffer[bytes.length..][0..data.len], data);
        bytes.length += data.len;
    }

    fn fail(bytes: *Bytes) void {
        bytes.full = true;
    }

    fn written(bytes: *const Bytes) []const u8 {
        return bytes.buffer[0..bytes.length];
    }

    fn read(bytes: *Bytes, comptime T: type) ?T {
        const size = @sizeOf(T);
        if (bytes.position + size > bytes.length) return null;
        const value = std.mem.readInt(T, bytes.buffer[bytes.position..][0..size], .little);
        bytes.position += size;
        return value;
    }

    fn readFloat(bytes: *Bytes) ?f64 {
        return @bitCast(bytes.read(u64) orelse return null);
    }

    fn rawRead(bytes: *Bytes, count: usize) ?[]const u8 {
        if (bytes.position + count > bytes.length) return null;
        const data = bytes.buffer[bytes.position..][0..count];
        bytes.position += count;
        return data;
    }
};

/// sobe `evaluated` por cima das avaliações já acabadas em ordem: a tela mostra cada avião assim que ele e os de
/// antes dele terminam, sem esperar a geração inteira
fn advance(run: *Run, end: usize) void {
    var current = run.evaluated.load(.acquire);
    while (current < end and run.finished[current].load(.acquire)) {
        current = if (run.evaluated.cmpxchgWeak(current, current + 1, .acq_rel, .acquire)) |seen| seen else current + 1;
    }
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
    return gradeWith(run, io, values, memory, &run.scoring, run.penalty);
}

/// `grade` com outra nota e outra penalidade (a de uma parte otimizada)
pub fn gradeWith(run: *const Run, io: std.Io, values: []const f64, memory: std.mem.Allocator, scoring: *const scoring_mod.Scoring, penalty: f64) Graded {
    var listed: [max_genes]evaluate.Assignment = undefined;
    var path_values: [core.optim.types.max_slots]f64 = undefined;
    const paths = scoring.path_names[0..@min(scoring.path_names.len, path_values.len)];
    const result = evaluate.pointWith(run.items, std.heap.page_allocator, io, run.base, assignmentsOf(run, values, &listed), memory, paths, path_values[0..paths.len], run.checks) catch |failure| evaluate.Point{ .why = @errorName(failure), .violation = 1 };
    const quantities = quantitiesOf(result);
    const graded = scoring.evaluate(quantities, path_values[0..paths.len]);
    var why: std.ArrayList(u8) = .empty;
    why.appendSlice(memory, result.why) catch {};
    if (graded.first_broken) |k| {
        const condition = scoring.validity[k];
        const rule = condition.source[0 .. std.mem.indexOfScalar(u8, condition.source, ':') orelse condition.source.len];
        if (why.items.len > 0) why.appendSlice(memory, "; ") catch {};
        why.print(memory, "voo não vale ({s})", .{if (rule.len > 0) rule else condition.text}) catch {};
    }
    const missing = result.violation + @as(f64, @floatFromInt(graded.broken));
    return .{
        .point = result,
        // voo que não vale não pontua (o regulamento dá zero na bateria); a busca continua vendo o quanto ele perde
        // (`score`), para andar para onde o voo passa a valer
        .nota = if (graded.valid) graded.score else 0,
        .score = if (std.math.isNan(result.mtow)) std.math.nan(f64) else rankedScore(graded.score - penalty * missing, result.ok and graded.valid),
        .ok = result.ok and graded.valid,
        .why = why.items,
        .slots = graded.slots,
    };
}

/// quanto um avião que não fecha fica abaixo de qualquer um que fecha (regra de viabilidade de Deb, 2000: o viável
/// sempre ganha do inviável; entre inviáveis, ganha quem perde menos)
const invalid_offset: f64 = 1e6;

/// a nota que a busca compara: a do avião que fecha fica como está; a do que não fecha desce `invalid_offset`, para
/// nenhum inválido passar à frente de um válido
fn rankedScore(score: f64, ok: bool) f64 {
    return if (ok) score else score - invalid_offset;
}

/// avalia o candidato `i` (os valores já estão em `run.values[i]`)
fn evaluateOne(run: *Run, io: std.Io, i: usize, batch_first: usize) void {
    if (fromCache(run, i, batch_first)) return;
    evaluateFresh(run, io, i);
}

/// o mesmo avião na mesma busca já foi avaliado antes desta geração: copia (o pipeline repete o melhor de antes);
/// compara o que a busca propôs, porque as etapas e as partes mudam os valores depois
fn fromCache(run: *Run, i: usize, batch_first: usize) bool {
    @memcpy(run.proposed[i][0..run.gene_count], run.values[i][0..run.gene_count]);
    for (0..batch_first) |j| {
        if (run.phase_of[j] != run.phase_of[i]) continue;
        if (!sameValues(run.proposed[j][0..run.gene_count], run.proposed[i][0..run.gene_count])) continue;
        @memcpy(run.values[i][0..run.gene_count], run.values[j][0..run.gene_count]);
        run.mtow[i] = run.mtow[j];
        run.empty[i] = run.empty[j];
        run.span[i] = run.span[j];
        run.battery[i] = run.battery[j];
        run.nota[i] = run.nota[j];
        run.ok[i] = run.ok[j];
        run.score[i] = run.score[j];
        run.why[i] = run.why[j];
        run.why_len[i] = run.why_len[j];
        run.slots[i] = run.slots[j];
        return true;
    }
    return false;
}

/// avalia o candidato `i` do zero: as etapas, as partes e a nota (sem olhar os de antes)
pub fn evaluateFresh(run: *Run, io: std.Io, i: usize) void {
    // as partes otimizadas, na ordem do ramo: cada uma muda os genes dela e o candidato fica com o melhor; as que
    // vêm antes do Voa rodam antes da conferência
    for (run.parts[0..run.part_count]) |*part| {
        if (!part.before_fly or part.phase != run.phase_of[i] or run.stop.load(.acquire)) continue;
        optimizePart(run, io, part, &run.values[i], i);
    }
    // Voa: confere se voa (os arquivos de antes ainda podem pedir que procure); se não voa, o candidato morre aqui
    if (run.fly) |fly| if (!flyStage(run, io, fly, i)) return;
    for (run.parts[0..run.part_count]) |*part| {
        if (part.before_fly or part.phase != run.phase_of[i] or run.stop.load(.acquire)) continue;
        optimizePart(run, io, part, &run.values[i], i);
    }
    // Superfícies: o ponto de maior nota nas contínuas da busca, partindo do que voou
    if (run.surfaces) |surfaces| surfaceStage(run, io, surfaces, &run.values[i], i);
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

/// a conta que a busca de uma parte maximiza: o ponto em [0, 1] vira os valores dos genes da parte no candidato
const PartObjective = struct {
    run: *const Run,
    io: std.Io,
    part: *const Part,
    values: *[max_genes]f64,
    candidate: usize,

    fn place(objective: PartObjective, point: []const f64) void {
        const part = objective.part;
        for (part.genes[0..part.gene_count], point, 0..) |gene_index, unit, k| {
            const gene = objective.run.genes[gene_index];
            objective.values[gene_index] = switch (gene.kind) {
                .list => @min(@floor(unit * @as(f64, @floatFromInt(gene.options.len))), @as(f64, @floatFromInt(gene.options.len - 1))),
                .integer => @round(part.lower[k] + unit * (part.upper[k] - part.lower[k])),
                .continuous => part.lower[k] + unit * (part.upper[k] - part.lower[k]),
            };
        }
    }

    pub fn score(objective: PartObjective, point: []const f64) f64 {
        if (objective.run.stop.load(.acquire)) return std.math.nan(f64);
        objective.place(point);
        var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer scratch.deinit();
        if (objective.part.goal == .fly) {
            var listed: [max_genes]evaluate.Assignment = undefined;
            const run = objective.run;
            const found = evaluate.flight(run.items, std.heap.page_allocator, objective.io, run.base, assignmentsOf(run, objective.values[0..run.gene_count], &listed), scratch.allocator(), run.checks) catch |failure| evaluate.Flight{ .why = @errorName(failure) };
            recordTrial(run, .flown(objective.candidate, .parte, objective.values[0..run.gene_count], found));
            return -found.violation;
        }
        const result = gradeWith(objective.run, objective.io, objective.values[0..objective.run.gene_count], scratch.allocator(), &objective.part.scoring, objective.part.penalty);
        recordTrial(objective.run, .graded(objective.candidate, .parte, objective.values[0..objective.run.gene_count], result));
        return result.score;
    }
};

/// roda a busca de uma parte dentro do candidato `values`, partindo dos valores dele (o gene sem valor parte do meio
/// da faixa), e deixa nele o melhor que ela achou
fn optimizePart(run: *const Run, io: std.Io, part: *const Part, values: *[max_genes]f64, candidate: usize) void {
    var start: [max_genes]f64 = undefined;
    for (part.genes[0..part.gene_count], 0..) |gene_index, k| {
        const gene = run.genes[gene_index];
        const value = values[gene_index];
        start[k] = if (std.math.isNan(value)) 0.5 else switch (gene.kind) {
            .list => (value + 0.5) / @as(f64, @floatFromInt(@max(gene.options.len, 1))),
            .continuous, .integer => if (part.upper[k] > part.lower[k]) (value - part.lower[k]) / (part.upper[k] - part.lower[k]) else 0.5,
        };
    }
    const objective: PartObjective = .{ .run = run, .io = io, .part = part, .values = values, .candidate = candidate };
    var best: [max_genes]f64 = undefined;
    _ = maximize.maximize(objective, start[0..part.gene_count], part.settings, best[0..part.gene_count]);
    objective.place(best[0..part.gene_count]);
}

/// as contínuas que a busca em andamento muda (as que as etapas Voa e Superfícies podem mexer), com a faixa
const Continuous = struct {
    genes: [max_genes]usize = undefined,
    count: usize = 0,

    fn of(run: *const Run) Continuous {
        var found: Continuous = .{};
        for (run.active[0..run.active_count]) |gene_index| if (run.genes[gene_index].kind == .continuous and found.count < maximize.max_dims) {
            found.genes[found.count] = gene_index;
            found.count += 1;
        };
        return found;
    }

    /// o ponto em [0, 1] dos valores do candidato
    fn unit(continuous: *const Continuous, run: *const Run, values: *const [max_genes]f64, out: []f64) void {
        for (continuous.genes[0..continuous.count], out[0..continuous.count]) |gene_index, *point| {
            const gene = run.genes[gene_index];
            const value = values[gene_index];
            point.* = if (std.math.isNan(value) or gene.upper <= gene.lower) 0.5 else (value - gene.lower) / (gene.upper - gene.lower);
        }
    }

    /// os valores do candidato a partir do ponto em [0, 1]
    fn place(continuous: *const Continuous, run: *const Run, point: []const f64, values: *[max_genes]f64) void {
        for (continuous.genes[0..continuous.count], point[0..continuous.count]) |gene_index, at| {
            const gene = run.genes[gene_index];
            values[gene_index] = gene.lower + std.math.clamp(at, 0, 1) * (gene.upper - gene.lower);
        }
    }
};

/// a conta da etapa Voa: menos a violação do que é preciso para voar (0 = voa)
const FlyObjective = struct {
    run: *const Run,
    io: std.Io,
    continuous: *const Continuous,
    values: *[max_genes]f64,
    why: *[why_length]u8,
    why_len: *u8,
    candidate: usize,

    pub fn score(objective: FlyObjective, point: []const f64) f64 {
        if (objective.run.stop.load(.acquire)) return std.math.nan(f64);
        objective.continuous.place(objective.run, point, objective.values);
        var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer scratch.deinit();
        var listed: [max_genes]evaluate.Assignment = undefined;
        const found = evaluate.flight(objective.run.items, std.heap.page_allocator, objective.io, objective.run.base, assignmentsOf(objective.run, objective.values[0..objective.run.gene_count], &listed), scratch.allocator(), objective.run.checks) catch |failure| evaluate.Flight{ .why = @errorName(failure) };
        const length = @min(found.why.len, why_length);
        @memcpy(objective.why[0..length], found.why[0..length]);
        objective.why_len.* = @intCast(length);
        recordTrial(objective.run, .flown(objective.candidate, .voa, objective.values[0..objective.run.gene_count], found));
        return -found.violation;
    }
};

/// a etapa Voa do candidato `i`: confere se ele voa e, se não voa e a etapa procura, anda nas contínuas da busca
/// até achar um ponto que voa (o primeiro que acha). Falso quando nenhum voa: o candidato fica sem nota, com o
/// motivo do melhor ponto
fn flyStage(run: *Run, io: std.Io, fly: Stage, i: usize) bool {
    const continuous = Continuous.of(run);
    var start: [max_genes]f64 = undefined;
    continuous.unit(run, &run.values[i], &start);
    var why: [why_length]u8 = undefined;
    var why_len: u8 = 0;
    const objective: FlyObjective = .{ .run = run, .io = io, .continuous = &continuous, .values = &run.values[i], .why = &why, .why_len = &why_len, .candidate = i };
    var settings = fly.settings;
    if (fly.check_only or continuous.count == 0) settings.generations = 0;
    var best: [max_genes]f64 = undefined;
    const found = maximize.maximize(objective, start[0..@max(continuous.count, 1)], settings, best[0..@max(continuous.count, 1)]);
    if (continuous.count > 0) continuous.place(run, best[0..continuous.count], &run.values[i]);
    if (found.score >= 0) return true;
    // não voa: o motivo do melhor ponto (o último avaliado pode não ser ele: confere de novo, uma conta a mais)
    if (continuous.count > 0 and found.evaluations > 1) _ = objective.score(best[0..continuous.count]);
    const prefix = "não voa: ";
    const length = @min(prefix.len + why_len, why_length);
    @memcpy(run.why[i][0..prefix.len], prefix);
    @memcpy(run.why[i][prefix.len..length], why[0 .. length - prefix.len]);
    run.why_len[i] = @intCast(length);
    run.mtow[i] = std.math.nan(f64);
    run.empty[i] = std.math.nan(f64);
    run.span[i] = std.math.nan(f64);
    run.battery[i] = std.math.nan(f64);
    run.nota[i] = std.math.nan(f64);
    run.ok[i] = false;
    run.score[i] = std.math.nan(f64);
    run.slots[i] = @splat(std.math.nan(f64));
    return false;
}

/// a conta da etapa Superfícies: a nota da busca (com a penalidade) do candidato com as contínuas no ponto
const SurfaceObjective = struct {
    run: *const Run,
    io: std.Io,
    continuous: *const Continuous,
    values: *[max_genes]f64,
    candidate: usize,

    pub fn score(objective: SurfaceObjective, point: []const f64) f64 {
        if (objective.run.stop.load(.acquire)) return std.math.nan(f64);
        objective.continuous.place(objective.run, point, objective.values);
        var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer scratch.deinit();
        const result = grade(objective.run, objective.io, objective.values[0..objective.run.gene_count], scratch.allocator());
        recordTrial(objective.run, .graded(objective.candidate, .superficies, objective.values[0..objective.run.gene_count], result));
        return result.score;
    }
};

/// a etapa Superfícies: procura nas contínuas da busca o ponto de maior nota, partindo dos valores do candidato
fn surfaceStage(run: *const Run, io: std.Io, surfaces: Stage, values: *[max_genes]f64, candidate: usize) void {
    const continuous = Continuous.of(run);
    if (continuous.count == 0) return;
    var start: [max_genes]f64 = undefined;
    continuous.unit(run, values, &start);
    var best: [max_genes]f64 = undefined;
    const objective: SurfaceObjective = .{ .run = run, .io = io, .continuous = &continuous, .values = values, .candidate = candidate };
    _ = maximize.maximize(objective, start[0..continuous.count], surfaces.settings, best[0..continuous.count]);
    continuous.place(run, best[0..continuous.count], values);
}

/// os mesmos valores (NaN igual a NaN: o gene que fica no valor do avião)
pub fn sameValues(first: []const f64, second: []const f64) bool {
    for (first, second) |a, b| {
        if (std.math.isNan(a) and std.math.isNan(b)) continue;
        if (a != b) return false;
    }
    return true;
}

/// os valores do candidato `i` como o avaliador lê (`out` tem `max_genes` lugares)
pub fn assignments(run: *const Run, i: usize, out: *[max_genes]evaluate.Assignment) []evaluate.Assignment {
    return assignmentsOf(run, run.values[i][0..run.gene_count], out);
}

/// os valores `values` dos genes como o avaliador lê
pub fn assignmentsOf(run: *const Run, values: []const f64, out: *[max_genes]evaluate.Assignment) []evaluate.Assignment {
    var count: usize = 0;
    for (run.genes[0..run.gene_count], 0..) |gene, j| {
        const value = values[j];
        if (std.math.isNan(value)) continue; // gene que esta busca não muda: fica o valor do avião
        out[count] = .{ .key = gene.key, .value = switch (gene.kind) {
            .list => .{ .string = gene.options[@min(@as(usize, @intFromFloat(@max(value, 0))), gene.options.len - 1)] },
            .continuous, .integer => .{ .float = value },
        } };
        count += 1;
    }
    return out[0..count];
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
    // só a montagem e a nota (as etapas de cada avião têm o teste delas)
    var quick = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer quick.deinit();
    const quick_params = try std.json.parseFromSliceLeaky(std.json.Value, quick.allocator(),
        \\{"etapas":{"voa":"desligada","superfícies":"desligada","decolagem":"pista"}}
    , .{});
    const problem: problem_mod.Problem = .{ .variables = &variables, .params = quick_params };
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

test "a rodada em passos, com as contas em outro lugar, dá o mesmo que a rodada inteira" {
    const io = std.testing.io;
    var project = design.store.open(std.heap.page_allocator, io, "../data/sprint/projeto_s1223.json") catch return error.SkipZigTest;
    defer project.deinit();
    var variables = [_]problem_mod.Variable{
        .{ .key = "wing.span", .lower = 1.8, .upper = 2.4, .free = true },
        .{ .key = "wing.area", .lower = 0.5, .upper = 0.9, .free = true },
    };
    var quick = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer quick.deinit();
    const quick_params = try std.json.parseFromSliceLeaky(std.json.Value, quick.allocator(),
        \\{"etapas":{"voa":"desligada","superfícies":"desligada","decolagem":"pista"}}
    , .{});
    const problem: problem_mod.Problem = .{ .variables = &variables, .params = quick_params };
    const NoLists = struct {
        pub fn optionsOf(_: @This(), _: std.mem.Allocator, _: []const u8) ![]const []const u8 {
            return &.{};
        }
    };
    // o "outro lugar": outra `Run` com o mesmo problema, que responde na ordem inversa e com duas vagas
    const Elsewhere = struct {
        run: *Run,
        jobs: [2]u32 = undefined,
        results: [2][max_message]u8 = undefined,
        lengths: [2]usize = undefined,
        count: usize = 0,

        fn from(context: *anyopaque) *@This() {
            return @ptrCast(@alignCast(context));
        }
        fn helping(_: *anyopaque) bool {
            return true;
        }
        fn send(context: *anyopaque, job: u32, bytes: []const u8) bool {
            const place = from(context);
            if (place.count == 2) return false;
            const result = evaluateJob(place.run, std.testing.io, 0, bytes, &place.results[place.count]) orelse return false;
            place.jobs[place.count] = job;
            place.lengths[place.count] = result.len;
            place.count += 1;
            return true;
        }
        fn receive(context: *anyopaque, job: *u32, bytes: []u8, length: *usize) bool {
            const place = from(context);
            if (place.count == 0) return false;
            place.count -= 1;
            job.* = place.jobs[place.count];
            length.* = place.lengths[place.count];
            @memcpy(bytes[0..length.*], place.results[place.count][0..length.*]);
            return true;
        }
        fn lost(_: *anyopaque, _: *u32) bool {
            return false;
        }
        fn machines(_: *anyopaque) usize {
            return 1;
        }
    };
    var runs: [3]*Run = undefined;
    for (&runs) |*run| {
        run.* = try std.testing.allocator.create(Run);
        run.*.* = .{};
        try prepare(run.*, io, &problem, project.root, NoLists{});
        run.*.population = 5;
        run.*.generations = 3;
    }
    defer for (runs) |run| {
        run.arena.deinit();
        std.testing.allocator.destroy(run);
    };
    const whole = runs[0];
    const stepped = runs[1];
    runs[2].phases[0].scoring = runs[2].scoring; // como quem ajuda começa (`context.prepareHelper`)
    runs[2].phases[0].penalty = runs[2].penalty;
    usePhase(runs[2], 0);
    for ([_]Method{ .genetic, .cma_es, .differential }) |method| {
        for (runs[0..2]) |run| {
            run.method = method;
            run.evaluated.store(0, .release);
            run.generations_done.store(0, .release);
        }
        execute(whole, io);
        var place: Elsewhere = .{ .run = runs[2] };
        var paced = Paced.start(stepped);
        defer paced.deinit();
        while (paced.step(io, .{ .context = &place, .vtable = &.{ .helping = Elsewhere.helping, .send = Elsewhere.send, .receive = Elsewhere.receive, .lost = Elsewhere.lost, .machines = Elsewhere.machines } })) {}
        const count = whole.evaluated.load(.acquire);
        try std.testing.expect(count >= 15);
        try std.testing.expectEqual(count, stepped.evaluated.load(.acquire));
        for (0..count) |i| {
            try std.testing.expect(sameValues(whole.values[i][0..2], stepped.values[i][0..2]));
            try std.testing.expectEqual(whole.mtow[i], stepped.mtow[i]);
        }
    }
}

test "duas buscas em sequência: a segunda parte do melhor da primeira" {
    const io = std.testing.io;
    var project = design.store.open(std.heap.page_allocator, io, "../data/sprint/projeto_s1223.json") catch return error.SkipZigTest;
    defer project.deinit();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var variables = [_]problem_mod.Variable{.{ .key = "wing.span", .lower = 1.8, .upper = 2.4, .free = true }};
    const params = try std.json.parseFromSliceLeaky(Value, arena.allocator(),
        \\{"etapas":{"voa":"desligada","superfícies":"desligada","decolagem":"pista"},"fases":[{"método":"de","população":4,"gerações":2,"semente":3,"pontuação":"MTOW","penalidade":5,
        \\  "variáveis":[{"chave":"wing.taper","mínimo":0.5,"máximo":0.9}]}]}
    , .{});
    const problem: problem_mod.Problem = .{ .variables = &variables, .params = params };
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
    try std.testing.expectEqual(@as(usize, 2), run.phase_count);
    try std.testing.expectEqual(@as(usize, 2), run.gene_count);
    try std.testing.expectEqual(@as(usize, 16), run.total());
    execute(run, io);
    try std.testing.expectEqual(@as(usize, 16), run.evaluated.load(.acquire));
    try std.testing.expectEqual(@as(usize, 4), run.generations_done.load(.acquire));
    // a primeira não mexe no afilamento; a segunda fica com a envergadura do melhor da primeira
    var first_best: ?usize = null;
    for (0..8) |i| {
        try std.testing.expectEqual(@as(u8, 0), run.phase_of[i]);
        try std.testing.expect(std.math.isNan(run.values[i][1]));
        if (!std.math.isNan(run.score[i]) and (first_best == null or run.score[i] > run.score[first_best.?])) first_best = i;
    }
    for (8..16) |i| {
        try std.testing.expectEqual(@as(u8, 1), run.phase_of[i]);
        try std.testing.expectEqual(run.values[first_best.?][0], run.values[i][0]);
        try std.testing.expect(run.values[i][1] >= 0.5 and run.values[i][1] <= 0.9);
    }
    // o melhor da rodada é da última busca
    try std.testing.expect(run.best(16).? >= 8);
    var buffer: [16]u8 = undefined;
    try std.testing.expectEqualStrings("—", run.valueText(&buffer, 0, 1));
}

test "uma parte otimizada dentro de cada candidato" {
    const io = std.testing.io;
    var project = design.store.open(std.heap.page_allocator, io, "../data/sprint/projeto_s1223.json") catch return error.SkipZigTest;
    defer project.deinit();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var variables = [_]problem_mod.Variable{.{ .key = "wing.span", .lower = 1.8, .upper = 2.4, .free = true }};
    const params = try std.json.parseFromSliceLeaky(Value, arena.allocator(),
        \\{"etapas":{"voa":"desligada","superfícies":"desligada","decolagem":"pista"},"partes":[{"fase":0,"método":"de","população":4,"gerações":1,"pontuação":"MTOW",
        \\  "variáveis":[{"chave":"wing.taper","mínimo":0.5,"máximo":0.9}]}]}
    , .{});
    const problem: problem_mod.Problem = .{ .variables = &variables, .params = params };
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
    run.generations = 1;
    try std.testing.expectEqual(@as(usize, 1), run.part_count);
    try std.testing.expectEqual(@as(usize, 2), run.gene_count);
    execute(run, io);
    try std.testing.expectEqual(@as(usize, 4), run.evaluated.load(.acquire));
    // cada candidato sai com o afilamento que a parte escolheu, dentro da faixa dela, e a nota com ele
    for (0..4) |i| {
        try std.testing.expect(run.values[i][1] >= 0.5 and run.values[i][1] <= 0.9);
        var scratch = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer scratch.deinit();
        const again = grade(run, io, run.values[i][0..2], scratch.allocator());
        try std.testing.expect(std.math.isNan(run.score[i]) == std.math.isNan(again.score));
        if (!std.math.isNan(again.score)) try std.testing.expectEqual(again.score, run.score[i]);
    }
}

test "as etapas Voa e Superfícies mexem nas contínuas dentro da faixa" {
    const io = std.testing.io;
    var project = design.store.open(std.heap.page_allocator, io, "../data/sprint/projeto_s1223.json") catch return error.SkipZigTest;
    defer project.deinit();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var variables = [_]problem_mod.Variable{
        .{ .key = "wing.span", .lower = 1.8, .upper = 2.4, .free = true },
        .{ .key = "wing.area", .lower = 0.5, .upper = 0.9, .free = true },
    };
    const params = try std.json.parseFromSliceLeaky(Value, arena.allocator(),
        \\{"etapas":{"voa":"buscar","superfícies":"coordenadas","avaliações":4,"decolagem":"pista"}}
    , .{});
    const problem: problem_mod.Problem = .{ .variables = &variables, .params = params };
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
    try std.testing.expect(run.fly != null and run.surfaces != null and !run.checks.takeoff_6dof);
    try std.testing.expectEqual(maximize.Method.coordinates, run.surfaces.?.settings.method);
    run.population = 4;
    run.generations = 1;
    execute(run, io);
    try std.testing.expectEqual(@as(usize, 4), run.evaluated.load(.acquire));
    var moved = false;
    for (0..4) |i| {
        try std.testing.expect(run.values[i][0] >= 1.8 and run.values[i][0] <= 2.4);
        try std.testing.expect(run.values[i][1] >= 0.5 and run.values[i][1] <= 0.9);
        moved = moved or run.values[i][0] != run.proposed[i][0] or run.values[i][1] != run.proposed[i][1];
        // a Superfícies nunca piora o que a busca propôs: a nota fica a do melhor ponto dela
        if (run.ok[i]) try std.testing.expect(!std.math.isNan(run.score[i]));
    }
    try std.testing.expect(moved);
}

test "cada busca do pipeline com as etapas dela; sem elas, as da primeira" {
    const io = std.testing.io;
    var project = design.store.open(std.heap.page_allocator, io, "../data/sprint/projeto_s1223.json") catch return error.SkipZigTest;
    defer project.deinit();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var variables = [_]problem_mod.Variable{.{ .key = "wing.span", .lower = 1.8, .upper = 2.4, .free = true }};
    const params = try std.json.parseFromSliceLeaky(Value, arena.allocator(),
        \\{"etapas":{"voa":"buscar","superfícies":"coordenadas","avaliações":4,"decolagem":"pista"},
        \\ "fases":[{"método":"de","variáveis":[{"chave":"wing.area"}],"etapas":{"voa":"desligada","superfícies":"desligada","decolagem":"6gdl_simples","deflexão_decolagem":15}},
        \\  {"método":"de","variáveis":[{"chave":"wing.taper"}]}]}
    , .{});
    const problem: problem_mod.Problem = .{ .variables = &variables, .params = params };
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
    try std.testing.expectEqual(@as(usize, 3), run.phase_count);
    try std.testing.expect(run.phases[0].fly != null and run.phases[0].surfaces != null and !run.phases[0].checks.takeoff_6dof);
    try std.testing.expect(run.phases[1].fly == null and run.phases[1].surfaces == null and run.phases[1].checks.takeoff_6dof);
    try std.testing.expectEqual(@as(f64, 15), run.phases[1].checks.takeoff_simple.?.deflection);
    try std.testing.expect(run.phases[2].fly != null and run.phases[2].surfaces != null and !run.phases[2].checks.takeoff_6dof);
    // a rodada começa com as etapas da primeira
    try std.testing.expect(run.fly != null and !run.checks.takeoff_6dof);
}

test "uma volta repete a busca: para 3 vezes, com outra semente e o melhor avião na primeira geração" {
    const io = std.testing.io;
    var project = design.store.open(std.heap.page_allocator, io, "../data/sprint/projeto_s1223.json") catch return error.SkipZigTest;
    defer project.deinit();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var variables = [_]problem_mod.Variable{.{ .key = "wing.span", .lower = 1.8, .upper = 2.4, .free = true }};
    const params = try std.json.parseFromSliceLeaky(Value, arena.allocator(),
        \\{"etapas":{"voa":"desligada","superfícies":"desligada","decolagem":"pista","população":4,"gerações":1},
        \\ "voltas":[{"fase":0,"ramo":"sempre","para":0,"vezes":2}]}
    , .{});
    const problem: problem_mod.Problem = .{ .variables = &variables, .scoring = "MTOW", .params = params };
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
    try std.testing.expectEqual(@as(usize, 1), run.loop_count);
    try std.testing.expectEqual(@as(usize, 12), run.total());
    execute(run, io);
    // a primeira e mais duas voltas
    try std.testing.expectEqual(@as(usize, 3), run.phase_trace_count);
    try std.testing.expectEqual(@as(usize, 12), run.evaluated.load(.acquire));
    // a primeira geração de cada volta começa com o melhor de antes
    const first_best = run.best(4).?;
    try std.testing.expectEqual(run.values[first_best][0], run.values[4][0]);
}

test "uma restrição do catálogo (um número do avião) reprova quem passa do limite" {
    const io = std.testing.io;
    var project = design.store.open(std.heap.page_allocator, io, "../data/sprint/projeto_s1223.json") catch return error.SkipZigTest;
    defer project.deinit();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var variables = [_]problem_mod.Variable{.{ .key = "wing.span", .lower = 1.8, .upper = 2.4, .free = true }};
    // a envergadura montada tem de ser no máximo 1 m: nenhum avião da faixa cumpre
    var constraints = [_]problem_mod.Constraint{.{ .key = "built.wing.span", .comparison = .at_most, .value = 1.0 }};
    const params = try std.json.parseFromSliceLeaky(Value, arena.allocator(),
        \\{"etapas":{"voa":"desligada","superfícies":"desligada","decolagem":"pista"}}
    , .{});
    const problem: problem_mod.Problem = .{ .variables = &variables, .constraints = &constraints, .scoring = "MTOW", .params = params };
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
    try std.testing.expectEqual(@as(usize, 1), run.path_limits.len);
    run.checks.limits = run.path_limits;
    var scratch = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer scratch.deinit();
    const graded = grade(run, io, &.{2.0}, scratch.allocator());
    try std.testing.expect(!graded.ok);
    try std.testing.expect(std.mem.indexOf(u8, graded.why, "envergadura ≤ 1.000") != null);
}

test "condição da busca: uma ou duas comparações, juntas por e, ou, e não" {
    var measures: [@typeInfo(Condition.Measure).@"enum".fields.len]f64 = @splat(0);
    measures[@intFromEnum(Condition.Measure.evaluated)] = 40;
    measures[@intFromEnum(Condition.Measure.feasible)] = 0;
    const after_32: Condition = .{ .first = .{ .measure = .evaluated, .op = .at_least, .value = 32 } };
    try std.testing.expect(after_32.met(measures));
    var none_feasible = after_32;
    none_feasible.join = .both;
    none_feasible.second = .{ .measure = .feasible, .op = .equal, .value = 0 };
    try std.testing.expect(none_feasible.met(measures));
    measures[@intFromEnum(Condition.Measure.feasible)] = 3;
    try std.testing.expect(!none_feasible.met(measures));
    var but_not = none_feasible;
    but_not.join = .but_not;
    try std.testing.expect(but_not.met(measures));
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const read = Condition.fromValue(try std.json.parseFromSliceLeaky(Value, arena.allocator(), "{\"medida\":\"sem_melhora\",\"op\":\">=\",\"valor\":3,\"junção\":\"ou\",\"medida2\":\"diversidade\",\"op2\":\"<\",\"valor2\":0.2}", .{}));
    try std.testing.expectEqual(Condition.Measure.stalled, read.first.measure);
    try std.testing.expectEqual(Condition.Join.either, read.join);
    try std.testing.expectEqual(Condition.Op.below, read.second.op);
}

test "catálogo por fora: a busca fica com as listas e as contínuas vão para dentro de cada candidato" {
    const io = std.testing.io;
    var project = design.store.open(std.heap.page_allocator, io, "../data/sprint/projeto_s1223.json") catch return error.SkipZigTest;
    defer project.deinit();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var variables = [_]problem_mod.Variable{
        .{ .key = "wing.span", .lower = 1.8, .upper = 2.4, .free = true },
        .{ .key = "power.motor", .kind = .list, .options = &.{ "a", "b" }, .free = true },
        .{ .key = "wing.taper", .lower = 0.5, .upper = 0.9, .free = true },
    };
    const params = try std.json.parseFromSliceLeaky(Value, arena.allocator(),
        \\{"etapas":{"voa":"desligada","superfícies":"desligada","decolagem":"pista","contínuas_por_dentro":"sim","por_dentro_gerações":2}}
    , .{});
    const problem: problem_mod.Problem = .{ .variables = &variables, .params = params };
    const TwoOptions = struct {
        fn optionsOf(_: @This(), _: std.mem.Allocator, _: []const u8) ![]const []const u8 {
            return &.{ "a", "b" };
        }
    };
    const run = try std.testing.allocator.create(Run);
    defer std.testing.allocator.destroy(run);
    run.* = .{};
    defer run.arena.deinit();
    try prepare(run, io, &problem, project.root, TwoOptions{});
    try std.testing.expectEqual(@as(usize, 1), run.part_count);
    try std.testing.expectEqual(@as(usize, 2), run.parts[0].gene_count);
    try std.testing.expectEqual(@as(usize, 2), run.parts[0].settings.generations);
    for (0..run.gene_count) |j| try std.testing.expectEqual(run.genes[j].kind == .list, run.phases[0].active[j]);
}

test "cada busca com as opções do genético dela; ilhas na rede: uma por computador da sala" {
    const io = std.testing.io;
    var project = design.store.open(std.heap.page_allocator, io, "../data/sprint/projeto_s1223.json") catch return error.SkipZigTest;
    defer project.deinit();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var variables = [_]problem_mod.Variable{.{ .key = "wing.span", .lower = 1.8, .upper = 2.4, .free = true }};
    const params = try std.json.parseFromSliceLeaky(Value, arena.allocator(),
        \\{"etapas":{"voa":"desligada","superfícies":"desligada","decolagem":"pista"},"fases":[{"método":"gerações","população":8,"gerações":2,
        \\  "etapas":{"ga_seleção":"torneio","ga_ilhas":3,"ga_ilhas_rede":"sim","ga_recomeço":4},"variáveis":[{"chave":"wing.taper"}]}]}
    , .{});
    const problem: problem_mod.Problem = .{ .variables = &variables, .params = params };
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
    run.phases[0].genetic = geneticOf(run);
    // a primeira, sem ilhas; a segunda, com as dela
    usePhase(run, 0);
    try std.testing.expectEqual(@as(usize, 1), run.ga_options.islands);
    try std.testing.expect(!run.ga_network);
    usePhase(run, 1);
    try std.testing.expectEqual(@as(usize, 3), run.ga_options.islands);
    try std.testing.expectEqual(@as(usize, 4), run.ga_options.restart_after);
    try std.testing.expect(run.ga_network);
    // sem sala, uma ilha só; com 2 ajudantes, 3 (este e os dois)
    run.population = 8;
    try std.testing.expectEqual(@as(usize, 1), networkIslands(run));
    const TwoHelpers = struct {
        fn helping(_: *anyopaque) bool {
            return true;
        }
        fn send(_: *anyopaque, _: u32, _: []const u8) bool {
            return false;
        }
        fn receive(_: *anyopaque, _: *u32, _: []u8, _: *usize) bool {
            return false;
        }
        fn lost(_: *anyopaque, _: *u32) bool {
            return false;
        }
        fn machines(_: *anyopaque) usize {
            return 2;
        }
    };
    var unused: u8 = 0;
    run.remote = .{ .context = &unused, .vtable = &.{ .helping = TwoHelpers.helping, .send = TwoHelpers.send, .receive = TwoHelpers.receive, .lost = TwoHelpers.lost, .machines = TwoHelpers.machines } };
    try std.testing.expectEqual(@as(usize, 3), networkIslands(run));
    usePhase(run, 0);
    try std.testing.expectEqual(@as(usize, 1), networkIslands(run));
}
