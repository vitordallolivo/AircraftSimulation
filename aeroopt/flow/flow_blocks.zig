//! O fluxo da otimização em blocos: o mesmo editor da pontuação, com uma biblioteca que mostra o que a rodada faz,
//! na ordem: as variáveis livres entram na Busca, cada candidato é montado, passa pelas etapas que estiverem no
//! fluxo, ganha a Nota (com a Penalidade, se houver) e a busca fica com a maior. Tirar um bloco desliga a etapa;
//! tirar uma variável a deixa no valor do avião. Assim dá para montar uma rodada mais simples (só a asa, sem
//! restrições, outro método de busca) vendo o que roda.
//!
//! Várias Buscas formam um pipeline: ligar a Maior nota de uma na partida de outra faz a segunda começar do melhor
//! avião da primeira, mexendo só nas variáveis dela, com a nota, a penalidade, as restrições e as etapas (Voa, Superfícies, Decolagem) do próprio ramo.
//!
//! O fluxo não guarda nada à parte: ele é feito a partir do problema (`fromProblem`) e escrito de volta nele
//! (`toProblem`): variáveis, `params.etapas`, a pontuação e o `solver`. O desenho (onde cada bloco está) vai junto,
//! em `params.fluxo`, só para abrir igual da próxima vez.
const std = @import("std");
const core = @import("aerosim");
const problem_mod = @import("../problem/problem.zig");
const inputs = @import("../problem/inputs.zig");
const summary = @import("../problem/summary.zig");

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

/// os métodos de "Otimizar uma parte" (os do núcleo que rodam dentro de cada candidato)
const part_methods = [_]summary.Method{ .{ .key = "cma-es", .label = "CMA-ES" }, .{ .key = "de", .label = "evolução diferencial" } };

/// as notas de um "Otimizar uma parte": fazer voar (a estabilidade e o controle do Voa) ou uma das pontuações
const part_scorings = [_]summary.Method{.{ .key = "voar", .label = "fazer voar (estabilidade e controle)" }} ++ summary.scoring_choices;

const kinds = [_]blocks.Kind{
    .{ .id = "variavel", .label = "Variável livre", .group = "Variáveis", .outputs = &.{"valor"}, .help = "Uma entrada do avião que a busca muda entre o mínimo e o máximo. Ligue na Busca. Numa lista (motor, perfil...) a busca escolhe entre as opções, e os limites não contam.", .params = &.{
        .{ .name = "entrada", .label = "entrada do avião", .kind = .path, .default = "wing.span" },
        .{ .name = "minimo", .label = "mínimo", .default = "1" },
        .{ .name = "maximo", .label = "máximo", .default = "3" },
    } },
    .{ .id = "busca", .label = "Busca", .group = "Busca", .inputs = &.{"partida"}, .optional = &.{"partida"}, .variadic = "variável", .outputs = &.{"candidatos"}, .help = "Escolhe os valores das variáveis ligadas, geração por geração, e manda cada avião para a avaliação. Com a partida solta, começa do avião do projeto; ligada na Maior nota de outra Busca, começa do melhor avião dela e mexe só nas variáveis que estão ligadas aqui (um pipeline). Os campos \"genético\" valem só com o algoritmo genético; os padrões são a configuração especializada (a que achou mais nas funções de teste).", .params = &.{
        .{ .name = "metodo", .label = "método", .kind = .choice, .choices = labelsOf(&summary.configuration_methods), .default = summary.configuration_methods[0].label },
        .{ .name = "populacao", .label = "aviões por geração", .default = "16" },
        .{ .name = "geracoes", .label = "gerações", .default = "8" },
        .{ .name = "semente", .label = "semente (a mesma semente repete a rodada)", .default = "1" },
        .{ .name = "processos", .label = "aviões avaliados ao mesmo tempo (0 = um por núcleo)", .default = "0" },
        .{ .name = "ga_selecao", .label = "genético: seleção", .kind = .choice, .choices = labelsOf(&summary.ga_selections), .default = summary.ga_selections[0].label },
        .{ .name = "ga_cruzamento", .label = "genético: cruzamento", .kind = .choice, .choices = labelsOf(&summary.ga_crossovers), .default = summary.ga_crossovers[0].label },
        .{ .name = "ga_mutacao", .label = "genético: mutação", .kind = .choice, .choices = labelsOf(&summary.ga_mutations), .default = summary.ga_mutations[0].label },
        .{ .name = "ga_diversidade", .label = "genético: mutação guiada pela diversidade (curva esperada)", .kind = .choice, .choices = labelsOf(&summary.ga_curves), .default = summary.ga_curves[0].label },
        .{ .name = "ga_tabu", .label = "genético: tabu (filho igual a um que falhou é mutado de novo)", .kind = .choice, .choices = labelsOf(&summary.yes_no), .default = summary.yes_no[0].label },
        .{ .name = "ga_elite_unica", .label = "genético: elite sem repetidos", .kind = .choice, .choices = labelsOf(&summary.yes_no), .default = summary.yes_no[0].label },
        .{ .name = "ga_latino", .label = "genético: primeira geração por hipercubo latino", .kind = .choice, .choices = labelsOf(&summary.yes_no), .default = summary.yes_no[0].label },
        .{ .name = "ga_p_mut", .label = "genético: chance de mutação por gene (%)", .default = "25" },
        .{ .name = "ga_p_mut_fim", .label = "genético: chance de mutação na última geração (%; −1 = não cai)", .default = "5" },
        .{ .name = "ga_borda", .label = "genético: mutação que leva o gene ao limite (% das mutações)", .default = "10" },
        .{ .name = "ga_elite", .label = "genético: elite (passam iguais)", .default = "2" },
        .{ .name = "ga_torneio", .label = "genético: tamanho do torneio", .default = "3" },
        .{ .name = "ga_eta_sbx", .label = "genético: espalhamento do SBX (η; maior = mais perto dos pais)", .default = "15" },
        .{ .name = "ga_eta_mutacao", .label = "genético: espalhamento da polinomial (η; maior = passo menor)", .default = "20" },
        .{ .name = "ga_sigma", .label = "genético: passo da gaussiana (fração da faixa)", .default = "0.1" },
        .{ .name = "ga_ilhas", .label = "genético: ilhas (populações separadas)", .default = "1" },
        .{ .name = "ga_ilhas_rede", .label = "genético: ilhas na rede (cada computador da sala soma uma ilha)", .kind = .choice, .choices = labelsOf(&summary.yes_no), .default = "não" },
        .{ .name = "ga_migracao", .label = "genético: migração entre ilhas a cada (gerações)", .default = "5" },
        .{ .name = "ga_imigrantes", .label = "genético: imigrantes sorteados por geração (%)", .default = "0" },
        .{ .name = "ga_recomeco", .label = "genético: recomeça depois de tantas gerações sem melhorar (0 = não)", .default = "0" },
    } },
    .{ .id = "condicao", .label = "Se … (condição da busca)", .group = "Busca", .inputs = &.{"melhor avião"}, .outputs = &.{ "sim", "não" }, .help = "Ligue na Maior nota de uma Busca. Depois de cada geração dela, confere a condição (contada só dentro dessa Busca): verdadeira, a Busca para e a rodada segue pela Busca ligada no \"sim\"; se a Busca roda todas as gerações sem a condição ficar verdadeira, segue pela ligada no \"não\". Uma saída sem nada ligado termina a rodada. Serve para trocar de método, de variáveis ou de etapas no meio da rodada (ex.: depois de 64 aviões, se nenhum fecha, passa para uma Busca só com a cauda).", .params = &.{
        .{ .name = "medida", .label = "se", .kind = .choice, .choices = labelsOf(&summary.condition_measures), .default = summary.condition_measures[0].label },
        .{ .name = "op", .label = "for", .kind = .choice, .choices = labelsOf(&summary.condition_ops), .default = summary.condition_ops[0].label },
        .{ .name = "valor", .label = "a", .default = "64" },
        .{ .name = "juncao", .label = "junta com a segunda comparação", .kind = .choice, .choices = labelsOf(&summary.condition_joins), .default = summary.condition_joins[0].label },
        .{ .name = "medida2", .label = "segunda: se", .kind = .choice, .choices = labelsOf(&summary.condition_measures), .default = summary.condition_measures[2].label },
        .{ .name = "op2", .label = "segunda: for", .kind = .choice, .choices = labelsOf(&summary.condition_ops), .default = summary.condition_ops[4].label },
        .{ .name = "valor2", .label = "segunda: a", .default = "0" },
    } },
    .{ .id = "volta", .label = "Voltar para uma Busca", .group = "Busca", .inputs = &.{"melhor avião"}, .outputs = &.{}, .help = "Ligue na Maior nota de uma Busca (ou numa saída de um \"Se …\"). Quando a rodada chega aqui, volta para a Busca escolhida, partindo do melhor avião até agora, no máximo este número de vezes; esgotadas as voltas, segue pela Busca ligada no mesmo lugar (ou termina). Com o \"Se …\" vira um \"enquanto\" (repete enquanto a condição não fica verdadeira); sozinho, um \"para N vezes\". Numa volta, a busca usa outra semente e o melhor avião entra na primeira geração.", .params = &.{
        .{ .name = "busca", .label = "voltar para a Busca nº (a ordem do resumo da Configuração; 1 = a primeira)", .default = "1" },
        .{ .name = "vezes", .label = "quantas voltas no máximo", .default = "3" },
    } },
    .{ .id = "montar", .label = "Montar o avião", .group = "Avaliação", .inputs = &.{"candidatos"}, .outputs = &.{"avião"}, .requires = &.{"asa"}, .provides = &.{"avião montado"}, .help = "Põe os valores nos rascunhos do projeto, guarda a asa e a empenagem e acha o ponto de projeto: o MTOW na pista, o peso vazio e a bateria." },
    .{ .id = "parte", .label = "Otimizar uma parte", .group = "Avaliação", .inputs = &.{"avião"}, .variadic = "variável", .outputs = &.{"avião"}, .requires = &.{"avião montado"}, .help = "Uma busca pequena dentro de cada avião: parte dos valores do candidato, muda só as variáveis ligadas aqui (a cauda, o motor, o que for) e fica com o melhor pela nota deste bloco. Custa (1 + aviões × gerações) avaliações a mais por avião. Pode repetir o bloco para otimizar partes diferentes, uma depois da outra.", .params = &.{
        .{ .name = "metodo", .label = "método", .kind = .choice, .choices = labelsOf(&part_methods), .default = part_methods[0].label },
        .{ .name = "populacao", .label = "aviões por geração", .default = "6" },
        .{ .name = "geracoes", .label = "gerações", .default = "3" },
        .{ .name = "pontuacao", .label = "nota da parte", .kind = .choice, .choices = labelsOf(&part_scorings), .default = summary.scoring_choices[0].label },
        .{ .name = "arquivo", .label = "arquivo (só com \"outro arquivo\")", .kind = .text, .default = "" },
        .{ .name = "penalidade", .label = "penalidade por motivo", .default = "10" },
        .{ .name = "semente", .label = "semente", .default = "1" },
    } },
    .{ .id = "voa", .label = "Voa (estabilidade e controle)", .group = "Avaliação", .inputs = &.{"avião"}, .outputs = &.{"avião"}, .requires = &.{ "avião montado", "asa" }, .provides = &.{"voa"}, .help = "Confere se o avião voa: na massa de projeto trima, o profundor roda na pista, equilibra sem lastro e tem a margem estática (e a estabilidade dinâmica, se ligada na aba Restrições das Variáveis). Não procura nada: quem não voa fica sem nota. Para procurar um ponto que voa, ponha antes um \"Otimizar uma parte\" com a nota \"fazer voar\"." },
    .{ .id = "decolagem", .label = "Decolagem", .group = "Avaliação", .inputs = &.{"avião"}, .outputs = &.{"avião"}, .requires = &.{ "avião montado", "asa", "controle", "motor" }, .provides = &.{"decolagem"}, .help = "O MTOW é a maior massa cuja corrida até passar a altura do obstáculo cabe na pista. Na 6GDL simplificada, o profundor é acionado sempre no mesmo ponto da pista (0 = a 10 % do x_warning) e a massa é achada por bisseção, uma simulação por massa. Na completa, cada massa procura o acionamento como a aba Missão (bem mais lenta). Com \"pista\", vale só a corrida calculada. Sem o bloco, também só a corrida.", .params = &.{
        .{ .name = "metodo", .label = "método", .kind = .choice, .choices = labelsOf(&summary.takeoff_methods), .default = summary.takeoff_methods[0].label },
        .{ .name = "acionamento", .label = "acionamento do profundor (m; 0 = 10 % do x_warning)", .default = "0" },
        .{ .name = "iteracoes", .label = "iterações da massa (simplificada)", .default = "20" },
        .{ .name = "deflexao", .label = "deflexão do profundor no acionamento (graus, simplificada)", .default = "10" },
    } },
    .{ .id = "restricoes", .label = "Restrições do problema", .group = "Avaliação", .inputs = &.{"avião"}, .outputs = &.{"avião"}, .requires = &.{"avião montado"}, .help = "Confere as restrições ligadas na aba Restrições das Variáveis (quem não cumpre perde a penalidade). Sem este bloco valem só as do projeto." },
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
        .{ .name = "tolerancia", .label = "tolerância de fabricação (% do valor)", .default = "1" },
        .{ .name = "trajetorias", .label = "Morris: trajetórias", .default = "6" },
        .{ .name = "niveis", .label = "Morris: níveis da grade (par)", .default = "4" },
        .{ .name = "semente", .label = "Morris: semente", .default = "1" },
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

/// a seed do solver (1 sem nenhuma)
fn solverNumber(problem: *const Problem, key: []const u8, default: f64) f64 {
    if (problem.solver != .object) return default;
    return switch (problem.solver.object.get(key) orelse return default) {
        .integer => |x| @floatFromInt(x),
        .float => |x| x,
        else => default,
    };
}

/// quantas contínuas uma busca escondida de antes desenha num "Otimizar uma parte"
const max_genes_drawn = 32;

/// um "Otimizar uma parte" no lugar de uma busca escondida de antes (Voa que procurava, Superfícies): o método
/// dela (CMA-ES, ou evolução diferencial) e as avaliações dela repartidas em gerações de 6 aviões
fn hiddenPart(graph: *blocks.Graph, node: u32, method: []const u8, evaluations: f64, seed: f64, penalty: f64, scoring: []const u8) !void {
    var buffer: [64]u8 = undefined;
    try graph.setParam(node, "metodo", if (std.mem.eql(u8, method, "de")) part_methods[1].label else part_methods[0].label);
    try graph.setParam(node, "populacao", "6");
    try graph.setParam(node, "geracoes", try std.fmt.bufPrint(&buffer, "{d}", .{@max(@floor((evaluations - 1) / 6), 1)}));
    try graph.setParam(node, "semente", try std.fmt.bufPrint(&buffer, "{d}", .{seed}));
    try graph.setParam(node, "penalidade", try std.fmt.bufPrint(&buffer, "{d}", .{penalty}));
    try setPartScoring(graph, node, scoring);
}

/// as variáveis de um "Otimizar uma parte" desenhado, embaixo das outras; devolve a linha seguinte
fn hiddenVariables(graph: *blocks.Graph, part: u32, variables: []const PhaseVariable, first_row: f32) !f32 {
    var buffer: [64]u8 = undefined;
    var row = first_row;
    for (variables) |variable| {
        const node = try graph.add("variavel", 0, row);
        try graph.setParam(node, "entrada", variable.key);
        try graph.setParam(node, "minimo", try std.fmt.bufPrint(&buffer, "{d}", .{variable.lower}));
        try graph.setParam(node, "maximo", try std.fmt.bufPrint(&buffer, "{d}", .{variable.upper}));
        try graph.connect(node, 0, part, 255);
        row += 80;
    }
    return row;
}

/// a nota de um bloco "Otimizar uma parte": uma das que vêm junto ou outro arquivo
fn setPartScoring(graph: *blocks.Graph, node: u32, scoring: []const u8) !void {
    if (std.mem.eql(u8, scoring, part_scorings[0].key)) return graph.setParam(node, "pontuacao", part_scorings[0].label);
    const bundled = for (summary.scoring_choices[0 .. summary.scoring_choices.len - 1]) |choice| {
        if (std.ascii.eqlIgnoreCase(choice.key, scoring)) break choice.label;
    } else null;
    try graph.setParam(node, "pontuacao", bundled orelse summary.scoring_choices[summary.scoring_choices.len - 1].label);
    if (bundled == null) try graph.setParam(node, "arquivo", scoring);
}

/// o "catálogo por fora" de um arquivo de antes (`etapas.contínuas_por_dentro` = "sim"), desenhado como parte
const Inside = struct {
    method: []const u8,
    population: f64,
    generations: f64,
    variables: []const PhaseVariable,
};

/// o que um ramo da avaliação tem, para `fromProblem` montar
const BranchSettings = struct {
    method: []const u8,
    population: f64,
    generations: f64,
    seed: f64,
    constraints: bool,
    scoring: []const u8,
    penalty: f64,
};

/// desenha uma Busca com as suas variáveis e o ramo dela (montar → [etapas] → [restrições] → nota → [penalidade] →
/// maior nota) a partir de `top`; devolve a Maior nota e onde o próximo ramo pode começar
fn addBranch(graph: *blocks.Graph, problem: *const Problem, branch: BranchSettings, variables: anytype, own_stages: ?std.json.ObjectMap, partida: ?blocks.Link, top: f32, phase: i64, inside: ?Inside) (blocks.Error || error{NoSpaceLeft})!struct { best: u32, bottom: f32 } {
    var buffer: [64]u8 = undefined;
    const stages = summary.section_of(problem, "etapas");
    // as etapas do ramo: as dele (`fases[k].etapas`); sem elas, as da primeira Busca (os arquivos de antes)
    const branch_stages = own_stages orelse stages;
    const column: f32 = 240;
    const search = try graph.add("busca", column, top);
    try graph.setParam(search, "metodo", summary.methodLabel(&summary.configuration_methods, branch.method));
    try graph.setParam(search, "populacao", try std.fmt.bufPrint(&buffer, "{d}", .{branch.population}));
    try graph.setParam(search, "geracoes", try std.fmt.bufPrint(&buffer, "{d}", .{branch.generations}));
    try graph.setParam(search, "semente", try std.fmt.bufPrint(&buffer, "{d}", .{branch.seed}));
    try graph.setParam(search, "ga_selecao", summary.methodLabel(&summary.ga_selections, summary.text(stages, "ga_seleção", summary.ga_selections[0].key)));
    try graph.setParam(search, "ga_cruzamento", summary.methodLabel(&summary.ga_crossovers, summary.text(stages, "ga_cruzamento", summary.ga_crossovers[0].key)));
    try graph.setParam(search, "ga_mutacao", summary.methodLabel(&summary.ga_mutations, summary.text(stages, "ga_mutação", summary.ga_mutations[0].key)));
    try graph.setParam(search, "ga_diversidade", summary.methodLabel(&summary.ga_curves, summary.text(stages, "ga_diversidade", summary.ga_curves[0].key)));
    try graph.setParam(search, "ga_tabu", summary.methodLabel(&summary.yes_no, summary.text(stages, "ga_tabu", summary.yes_no[0].key)));
    try graph.setParam(search, "ga_elite_unica", summary.methodLabel(&summary.yes_no, summary.text(stages, "ga_elite_única", summary.yes_no[0].key)));
    try graph.setParam(search, "ga_latino", summary.methodLabel(&summary.yes_no, summary.text(stages, "ga_latino", summary.yes_no[0].key)));
    try graph.setParam(search, "ga_p_mut", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(stages, "ga_p_mut", 25)}));
    try graph.setParam(search, "ga_p_mut_fim", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(stages, "ga_p_mut_fim", 5)}));
    try graph.setParam(search, "ga_borda", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(stages, "ga_borda", 10)}));
    try graph.setParam(search, "ga_elite", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(stages, "ga_elite", 2)}));
    try graph.setParam(search, "ga_torneio", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(stages, "ga_torneio", 3)}));
    try graph.setParam(search, "ga_eta_sbx", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(stages, "ga_eta_sbx", 15)}));
    try graph.setParam(search, "ga_eta_mutacao", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(stages, "ga_eta_mutação", 20)}));
    try graph.setParam(search, "ga_sigma", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(stages, "ga_sigma", 0.1)}));
    try graph.setParam(search, "ga_ilhas", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(stages, "ga_ilhas", 1)}));
    try graph.setParam(search, "ga_ilhas_rede", summary.methodLabel(&summary.yes_no, summary.text(stages, "ga_ilhas_rede", "não")));
    try graph.setParam(search, "ga_migracao", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(stages, "ga_migração", 5)}));
    try graph.setParam(search, "ga_imigrantes", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(stages, "ga_imigrantes", 0)}));
    try graph.setParam(search, "ga_recomeco", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(stages, "ga_recomeço", 0)}));
    if (partida) |from| try graph.connect(from.from, from.from_port, search, 0);
    var row: f32 = top;
    for (variables) |variable| {
        const node = try graph.add("variavel", 0, row);
        try graph.setParam(node, "entrada", variable.key);
        try graph.setParam(node, "minimo", try std.fmt.bufPrint(&buffer, "{d}", .{variable.lower}));
        try graph.setParam(node, "maximo", try std.fmt.bufPrint(&buffer, "{d}", .{variable.upper}));
        try graph.connect(node, 0, search, 255); // além das que existem: a entrada livre
        row += 80;
    }

    var previous = try graph.add("montar", 2 * column, top);
    try graph.connect(search, 0, previous, 0);
    var x: f32 = 3 * column;
    var y: f32 = top;
    const Chain = struct {
        fn next(chain_graph: *blocks.Graph, from: u32, id: []const u8, at_x: *f32, at_y: *f32) blocks.Error!u32 {
            const node = try chain_graph.add(id, at_x.*, at_y.*);
            try chain_graph.connect(from, 0, node, 0);
            at_x.* += column;
            if (at_x.* > 3 * column) { // a corrente desce uma linha para caber na tela (ao lado da Busca)
                at_x.* = 2 * column;
                at_y.* += 150;
            }
            return node;
        }
    };
    // um "Otimizar uma parte" cresce com as variáveis: o que vem depois começa embaixo dele
    const PartRoom = struct {
        fn below(chain_graph: *const blocks.Graph, part: u32, variable_count: usize, at_x: *f32, at_y: *f32) void {
            const node = chain_graph.nodes.items[part];
            at_x.* = 2 * column;
            at_y.* = @max(at_y.*, node.y + 88 + 22 * @as(f32, @floatFromInt(variable_count + 2))); // a altura do bloco no editor e um respiro
        }
    };
    // as partes deste ramo que vêm antes do Voa (`params.partes` com a mesma `fase` e `antes_do_voa`)
    if (problem.param("partes")) |parts| if (parts == .array) for (parts.array.items) |item| {
        if (item != .object or summary.number(item.object, "fase", 0) != @as(f64, @floatFromInt(phase))) continue;
        if (!summary.boolean(item.object, "antes_do_voa", false)) continue;
        previous = try Chain.next(graph, previous, "parte", &x, &y);
        try graph.setParam(previous, "metodo", summary.methodLabel(&part_methods, summary.text(item.object, "método", "cma-es")));
        try graph.setParam(previous, "populacao", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(item.object, "população", 6)}));
        try graph.setParam(previous, "geracoes", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(item.object, "gerações", 3)}));
        try graph.setParam(previous, "semente", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(item.object, "semente", 1)}));
        try graph.setParam(previous, "penalidade", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(item.object, "penalidade", 10)}));
        try setPartScoring(graph, previous, summary.text(item.object, "pontuação", "MTOW"));
        if (item.object.get("variáveis")) |listed| if (listed == .array) for (listed.array.items) |entry| {
            if (entry != .object) continue;
            const key = summary.text(entry.object, "chave", "");
            const input = inputs.find(key) orelse continue;
            const node = try graph.add("variavel", 0, row);
            try graph.setParam(node, "entrada", key);
            try graph.setParam(node, "minimo", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(entry.object, "mínimo", input.lower)}));
            try graph.setParam(node, "maximo", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(entry.object, "máximo", input.upper)}));
            try graph.connect(node, 0, previous, 255);
            row += 80;
        };
        PartRoom.below(graph, previous, if (item.object.get("variáveis")) |listed| (if (listed == .array) listed.array.items.len else 0) else 0, &x, &y);
    };
    // as contínuas da Busca (e as do catálogo por fora): o que as buscas escondidas de antes mexiam
    var hidden: [max_genes_drawn]PhaseVariable = undefined;
    var hidden_count: usize = 0;
    for (variables) |variable| {
        const input = inputs.find(variable.key) orelse continue;
        if (input.kind == .list or hidden_count == hidden.len) continue;
        hidden[hidden_count] = .{ .key = variable.key, .lower = variable.lower, .upper = variable.upper };
        hidden_count += 1;
    }
    if (inside) |part| for (part.variables) |variable| if (hidden_count < hidden.len) {
        hidden[hidden_count] = variable;
        hidden_count += 1;
    };
    const fly = summary.text(branch_stages, "voa", "buscar");
    if (!std.mem.eql(u8, fly, "desligada")) {
        // o Voa que procurava (arquivos de antes): a busca vira um "Otimizar uma parte" com a nota "fazer voar"
        if (!std.mem.eql(u8, fly, "conferir") and hidden_count > 0) {
            previous = try Chain.next(graph, previous, "parte", &x, &y);
            try hiddenPart(graph, previous, fly, summary.number(branch_stages, "avaliações_voa", summary.number(branch_stages, "avaliações", 24)), branch.seed, branch.penalty, part_scorings[0].key);
            row = try hiddenVariables(graph, previous, hidden[0..hidden_count], row);
            PartRoom.below(graph, previous, hidden_count, &x, &y);
        }
        previous = try Chain.next(graph, previous, "voa", &x, &y);
    }
    if (inside) |part| {
        previous = try Chain.next(graph, previous, "parte", &x, &y);
        try graph.setParam(previous, "metodo", summary.methodLabel(&part_methods, part.method));
        try graph.setParam(previous, "populacao", try std.fmt.bufPrint(&buffer, "{d}", .{part.population}));
        try graph.setParam(previous, "geracoes", try std.fmt.bufPrint(&buffer, "{d}", .{part.generations}));
        try graph.setParam(previous, "semente", try std.fmt.bufPrint(&buffer, "{d}", .{branch.seed}));
        try graph.setParam(previous, "penalidade", try std.fmt.bufPrint(&buffer, "{d}", .{branch.penalty}));
        try setPartScoring(graph, previous, branch.scoring);
        for (part.variables) |variable| {
            const node = try graph.add("variavel", 0, row);
            try graph.setParam(node, "entrada", variable.key);
            try graph.setParam(node, "minimo", try std.fmt.bufPrint(&buffer, "{d}", .{variable.lower}));
            try graph.setParam(node, "maximo", try std.fmt.bufPrint(&buffer, "{d}", .{variable.upper}));
            try graph.connect(node, 0, previous, 255);
            row += 80;
        }
        PartRoom.below(graph, previous, part.variables.len, &x, &y);
    }
    // as partes deste ramo depois do Voa, com as variáveis delas embaixo das da Busca
    if (problem.param("partes")) |parts| if (parts == .array) for (parts.array.items) |item| {
        if (item != .object or summary.number(item.object, "fase", 0) != @as(f64, @floatFromInt(phase))) continue;
        if (summary.boolean(item.object, "antes_do_voa", false)) continue;
        previous = try Chain.next(graph, previous, "parte", &x, &y);
        try graph.setParam(previous, "metodo", summary.methodLabel(&part_methods, summary.text(item.object, "método", "cma-es")));
        try graph.setParam(previous, "populacao", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(item.object, "população", 6)}));
        try graph.setParam(previous, "geracoes", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(item.object, "gerações", 3)}));
        try graph.setParam(previous, "semente", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(item.object, "semente", 1)}));
        try graph.setParam(previous, "penalidade", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(item.object, "penalidade", 10)}));
        try setPartScoring(graph, previous, summary.text(item.object, "pontuação", "MTOW"));
        if (item.object.get("variáveis")) |listed| if (listed == .array) for (listed.array.items) |entry| {
            if (entry != .object) continue;
            const key = summary.text(entry.object, "chave", "");
            const input = inputs.find(key) orelse continue;
            const node = try graph.add("variavel", 0, row);
            try graph.setParam(node, "entrada", key);
            try graph.setParam(node, "minimo", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(entry.object, "mínimo", input.lower)}));
            try graph.setParam(node, "maximo", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(entry.object, "máximo", input.upper)}));
            try graph.connect(node, 0, previous, 255);
            row += 80;
        };
        PartRoom.below(graph, previous, if (item.object.get("variáveis")) |listed| (if (listed == .array) listed.array.items.len else 0) else 0, &x, &y);
    };
    // as Superfícies de antes (uma busca da maior nota nas contínuas): viram um "Otimizar uma parte" com a nota do
    // ramo; com o catálogo por fora, a parte dele já faz isso
    const surfaces = summary.text(branch_stages, "superfícies", "coordenadas");
    if (!std.mem.eql(u8, surfaces, "desligada") and inside == null and hidden_count > 0) {
        previous = try Chain.next(graph, previous, "parte", &x, &y);
        try hiddenPart(graph, previous, surfaces, summary.number(branch_stages, "avaliações", 12), branch.seed, branch.penalty, branch.scoring);
        row = try hiddenVariables(graph, previous, hidden[0..hidden_count], row);
        PartRoom.below(graph, previous, hidden_count, &x, &y);
    }
    {
        const takeoff = summary.text(branch_stages, "decolagem", summary.takeoff_default);
        if (!std.mem.eql(u8, takeoff, "desligada")) {
            previous = try Chain.next(graph, previous, "decolagem", &x, &y);
            try graph.setParam(previous, "metodo", summary.methodLabel(&summary.takeoff_methods, takeoff));
            try graph.setParam(previous, "acionamento", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(branch_stages, "acionamento", 0)}));
            try graph.setParam(previous, "iteracoes", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(branch_stages, "iterações_massa", 20)}));
            try graph.setParam(previous, "deflexao", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(branch_stages, "deflexão_decolagem", 10)}));
        }
    }
    if (branch.constraints) previous = try Chain.next(graph, previous, "restricoes", &x, &y);
    previous = try Chain.next(graph, previous, "nota", &x, &y);
    const bundled = for (summary.scoring_choices[0 .. summary.scoring_choices.len - 1]) |choice| {
        if (std.ascii.eqlIgnoreCase(choice.key, branch.scoring)) break choice.label;
    } else null;
    try graph.setParam(previous, "pontuacao", bundled orelse summary.scoring_choices[summary.scoring_choices.len - 1].label);
    if (bundled == null) try graph.setParam(previous, "arquivo", branch.scoring);
    if (branch.penalty > 0) {
        previous = try Chain.next(graph, previous, "penalidade", &x, &y);
        try graph.setParam(previous, "por_motivo", try std.fmt.bufPrint(&buffer, "{d}", .{branch.penalty}));
    }
    previous = try Chain.next(graph, previous, "objetivo", &x, &y);
    return .{ .best = previous, .bottom = @max(row, y + 150) };
}

/// o "Se …" da busca `phase` (`params.condições` com a mesma `fase`), ligado na Maior nota `best`; nulo sem condição
fn addCondition(graph: *blocks.Graph, problem: *const Problem, phase: i64, best: u32) (blocks.Error || error{NoSpaceLeft})!?u32 {
    const conditions = problem.param("condições") orelse return null;
    if (conditions != .array) return null;
    var buffer: [64]u8 = undefined;
    for (conditions.array.items) |item| {
        if (item != .object or summary.number(item.object, "fase", -1) != @as(f64, @floatFromInt(phase))) continue;
        const after = graph.nodes.items[best];
        const node = try graph.add("condicao", after.x + 240, after.y);
        try graph.connect(best, 0, node, 0);
        try graph.setParam(node, "medida", summary.methodLabel(&summary.condition_measures, summary.text(item.object, "medida", "avaliados")));
        try graph.setParam(node, "op", summary.methodLabel(&summary.condition_ops, summary.text(item.object, "op", ">=")));
        try graph.setParam(node, "valor", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(item.object, "valor", 0)}));
        try graph.setParam(node, "juncao", summary.methodLabel(&summary.condition_joins, summary.text(item.object, "junção", "só")));
        try graph.setParam(node, "medida2", summary.methodLabel(&summary.condition_measures, summary.text(item.object, "medida2", "fecham")));
        try graph.setParam(node, "op2", summary.methodLabel(&summary.condition_ops, summary.text(item.object, "op2", "==")));
        try graph.setParam(node, "valor2", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(item.object, "valor2", 0)}));
        return node;
    }
    return null;
}

/// uma variável de uma busca do pipeline (`params.fases[k].variáveis`)
const PhaseVariable = struct { key: []const u8, lower: f64, upper: f64 };

/// o fluxo de um problema: as variáveis livres, a busca, as etapas ligadas, a nota e o que vem depois; com
/// `params.fases`, as outras Buscas do pipeline, cada uma ligada na Maior nota da de antes. Os blocos vão para onde
/// estavam em `params.fluxo` (o mesmo tipo, o mesmo ramo e, nas variáveis, a mesma entrada)
pub fn fromProblem(gpa: std.mem.Allocator, problem: *const Problem) (blocks.Error || error{NoSpaceLeft})!blocks.Graph {
    var graph = blocks.Graph.init(gpa, &library);
    errdefer graph.deinit();
    var buffer: [64]u8 = undefined;
    const stages = summary.section_of(problem, "etapas");
    const sensitivity = summary.section_of(problem, "sensibilidade");

    var free: [128]PhaseVariable = undefined;
    var free_count: usize = 0;
    for (problem.variables) |variable| if (variable.free and free_count < free.len) {
        free[free_count] = .{ .key = variable.key, .lower = variable.lower, .upper = variable.upper };
        free_count += 1;
    };
    // "catálogo por fora" (arquivos de antes): a Busca fica com as listas e as contínuas vão para uma parte
    var inside: ?Inside = null;
    var continuous: [128]PhaseVariable = undefined;
    if (std.mem.eql(u8, summary.text(stages, "contínuas_por_dentro", "não"), "sim")) {
        var lists: usize = 0;
        var continuous_count: usize = 0;
        for (free[0..free_count]) |variable| {
            const input = inputs.find(variable.key) orelse continue;
            if (input.kind == .list) {
                free[lists] = variable;
                lists += 1;
            } else {
                continuous[continuous_count] = variable;
                continuous_count += 1;
            }
        }
        if (lists > 0 and continuous_count > 0) {
            free_count = lists;
            inside = .{
                .method = summary.text(stages, "por_dentro_método", "cma-es"),
                .population = summary.number(stages, "por_dentro_população", 6),
                .generations = summary.number(stages, "por_dentro_gerações", 4),
                .variables = continuous[0..continuous_count],
            };
        }
    }
    var placed = try addBranch(&graph, problem, .{
        .method = summary.text(stages, "configurações", "gerações"),
        .population = summary.number(stages, "população", 16),
        .generations = summary.number(stages, "gerações", 8),
        .seed = solverNumber(problem, "seed", 1),
        .constraints = summary.boolean(stages, "restrições", true),
        .scoring = problem.scoring,
        .penalty = solverNumber(problem, "penalty", 10),
    }, free[0..free_count], null, null, 0, 0, inside);
    // cada busca: a Maior nota e o "Se …" dela (as de depois saem daqui)
    var bests: [max_searches]u32 = undefined;
    var ifs: [max_searches]?u32 = @splat(null);
    bests[0] = placed.best;
    ifs[0] = try addCondition(&graph, problem, 0, placed.best);
    var bottom = placed.bottom;

    // as outras buscas do pipeline
    var phase_index: i64 = 1;
    if (problem.param("fases")) |phases| if (phases == .array) for (phases.array.items) |item| {
        if (item != .object) continue;
        var own: [64]PhaseVariable = undefined;
        var own_count: usize = 0;
        if (item.object.get("variáveis")) |listed| if (listed == .array) for (listed.array.items) |entry| {
            if (entry != .object or own_count == own.len) continue;
            const key = summary.text(entry.object, "chave", "");
            const input = inputs.find(key) orelse continue;
            own[own_count] = .{ .key = key, .lower = summary.number(entry.object, "mínimo", input.lower), .upper = summary.number(entry.object, "máximo", input.upper) };
            own_count += 1;
        };
        if (phase_index >= max_searches) break;
        const parent: usize = @intFromFloat(std.math.clamp(summary.number(item.object, "depois", @floatFromInt(phase_index - 1)), 0, @as(f64, @floatFromInt(phase_index - 1))));
        const ramo = summary.text(item.object, "ramo", "sempre");
        const partida: blocks.Link = if (ifs[parent]) |node| (if (std.mem.eql(u8, ramo, "sim")) .{ .from = node, .from_port = 0, .to = 0, .to_port = 0 } else if (std.mem.eql(u8, ramo, "não")) .{ .from = node, .from_port = 1, .to = 0, .to_port = 0 } else .{ .from = bests[parent], .from_port = 0, .to = 0, .to_port = 0 }) else .{ .from = bests[parent], .from_port = 0, .to = 0, .to_port = 0 };
        placed = try addBranch(&graph, problem, .{
            .method = summary.text(item.object, "método", "gerações"),
            .population = summary.number(item.object, "população", 16),
            .generations = summary.number(item.object, "gerações", 8),
            .seed = summary.number(item.object, "semente", 1),
            .constraints = summary.boolean(item.object, "restrições", true),
            .scoring = summary.text(item.object, "pontuação", "MTOW"),
            .penalty = summary.number(item.object, "penalidade", 10),
        }, own[0..own_count], summary.section_of_object(item.object, "etapas"), partida, bottom + 60, phase_index, null);
        bests[@intCast(phase_index)] = placed.best;
        ifs[@intCast(phase_index)] = try addCondition(&graph, problem, phase_index, placed.best);
        bottom = placed.bottom;
        phase_index += 1;
    };
    // as voltas: cada uma saindo da Maior nota (ou do "Se …") da Busca dela
    if (problem.param("voltas")) |loops| if (loops == .array) for (loops.array.items) |item| {
        if (item != .object) continue;
        const from = summary.number(item.object, "fase", 0);
        if (from < 0 or from >= @as(f64, @floatFromInt(phase_index))) continue;
        const k: usize = @intFromFloat(from);
        const ramo = summary.text(item.object, "ramo", "sempre");
        const source: struct { node: u32, port: u8 } = if (ifs[k] != null and std.mem.eql(u8, ramo, "sim")) .{ .node = ifs[k].?, .port = 0 } else if (ifs[k] != null and std.mem.eql(u8, ramo, "não")) .{ .node = ifs[k].?, .port = 1 } else .{ .node = bests[k], .port = 0 };
        const after = graph.nodes.items[source.node];
        const node = try graph.add("volta", after.x + 240, after.y + 120);
        try graph.connect(source.node, source.port, node, 0);
        try graph.setParam(node, "busca", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(item.object, "para", 0) + 1}));
        try graph.setParam(node, "vezes", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(item.object, "vezes", 1)}));
    };

    if (summary.boolean(sensitivity, "ligada", true)) {
        const after = &graph.nodes.items[placed.best];
        const node = try graph.add("sensibilidade", after.x + 240, after.y);
        try graph.connect(placed.best, 0, node, 0);
        try graph.setParam(node, "metodo", summary.methodLabel(&summary.sensitivity_methods, summary.text(sensitivity, "método", "local")));
        try graph.setParam(node, "passo", try std.fmt.bufPrint(&buffer, "{d}", .{100 * summary.number(sensitivity, "passo", 0.10)}));
        try graph.setParam(node, "tolerancia", try std.fmt.bufPrint(&buffer, "{d}", .{100 * summary.number(sensitivity, "tolerância", 0.01)}));
        try graph.setParam(node, "trajetorias", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(sensitivity, "trajetórias", 6)}));
        try graph.setParam(node, "niveis", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(sensitivity, "níveis", 4)}));
        try graph.setParam(node, "semente", try std.fmt.bufPrint(&buffer, "{d}", .{summary.number(sensitivity, "semente", 1)}));
    }
    placeAsSaved(&graph, problem);
    return graph;
}

/// põe os blocos onde estavam no desenho gravado em `params.fluxo` (o mesmo tipo, o mesmo ramo e, nas variáveis, a
/// mesma entrada)
fn placeAsSaved(graph: *blocks.Graph, problem: *const Problem) void {
    const saved = problem.param("fluxo") orelse return;
    if (saved != .object) return;
    const nodes = saved.object.get("blocos") orelse return;
    if (nodes != .array) return;
    var found: [max_searches]Branch = undefined;
    const branches = switch (branchesOf(graph, &found)) {
        .branches => |list| list,
        .fault => &.{},
    };
    var used: [256]bool = @splat(false);
    for (graph.nodes.items, 0..) |*node, index| {
        const kind = graph.library.kinds[node.kind];
        const entry = if (std.mem.eql(u8, kind.id, "variavel")) graph.getParam(@intCast(index), "entrada") orelse "" else "";
        const phase = phaseOf(graph, branches, @intCast(index));
        for (nodes.array.items, 0..) |item, k| {
            if (k >= used.len or used[k] or item != .object) continue;
            const id = item.object.get("tipo") orelse continue;
            if (id != .string or !std.mem.eql(u8, id.string, kind.id)) continue;
            if (item.object.get("fase")) |saved_phase| if (saved_phase == .integer and saved_phase.integer != phase) continue;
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

/// quantas Buscas cabem num pipeline (as fases da rodada)
pub const max_searches = 8;
/// quantos blocos "Otimizar uma parte" cabem num ramo
pub const max_parts = 4;

/// o que está errado no fluxo (para a tela dizer)
pub const Fault = union(enum) {
    missing: []const u8, // falta o bloco (o nome dele)
    missing_in: struct { search: u32, name: []const u8 }, // o ramo de uma Busca não tem o bloco
    repeated: []const u8, // o bloco aparece mais de uma vez
    unconnected: u32, // o bloco tem uma entrada solta
    mismatch: u32, // uma ligação leva uma coisa para uma entrada de outra (nota numa entrada de avião)
    no_variable: u32, // nenhuma variável ligada na busca
    unknown_input: u32, // a variável aponta para uma entrada que não existe
    split: u32, // a saída do bloco vai para mais de um bloco no meio da avaliação
    queue, // as Buscas não formam uma fila (duas começam do projeto, uma volta para outra...)
    too_many, // mais Buscas do que cabem
    too_many_parts, // mais partes num ramo do que cabem
    bad_loop: u32, // uma volta solta (fora de uma Maior nota ou de um "Se …") ou para uma Busca que não existe

    /// a frase para a tela
    pub fn describe(fault: Fault, graph: *const blocks.Graph, buffer: []u8) []const u8 {
        return switch (fault) {
            .missing => |name| std.fmt.bufPrint(buffer, "Falta o bloco \"{s}\".", .{name}) catch "",
            .missing_in => |where| std.fmt.bufPrint(buffer, "Depois da Busca falta o bloco \"{s}\" (cada Busca tem a sua avaliação até a Maior nota).", .{where.name}) catch "",
            .repeated => |name| std.fmt.bufPrint(buffer, "O bloco \"{s}\" aparece mais de uma vez.", .{name}) catch "",
            .unconnected => |node| std.fmt.bufPrint(buffer, "O bloco \"{s}\" tem uma entrada sem ligação.", .{graph.kindOf(node).label}) catch "",
            .mismatch => |node| std.fmt.bufPrint(buffer, "Uma ligação que chega em \"{s}\" traz outra coisa (a saída e a entrada têm de ter o mesmo nome; a partida de uma Busca vem de uma Maior nota).", .{graph.kindOf(node).label}) catch "",
            .no_variable => |node| std.fmt.bufPrint(buffer, "Ligue pelo menos uma variável em \"{s}\".", .{graph.kindOf(node).label}) catch "",
            .unknown_input => |node| std.fmt.bufPrint(buffer, "A variável \"{s}\" não é uma entrada do avião.", .{graph.getParam(node, "entrada") orelse ""}) catch "",
            .split => |node| std.fmt.bufPrint(buffer, "A saída de \"{s}\" vai para mais de um bloco; a avaliação de uma Busca segue uma linha só.", .{graph.kindOf(node).label}) catch "",
            .queue => "As Buscas têm de formar uma árvore: só a primeira começa do avião do projeto (partida solta), cada outra começa da Maior nota de uma Busca ou de uma saída de um \"Se …\" ligado nela, e uma Maior nota tem no máximo um \"Se …\".",
            .too_many => std.fmt.bufPrint(buffer, "Cabem até {d} Buscas em sequência.", .{max_searches}) catch "",
            .too_many_parts => std.fmt.bufPrint(buffer, "Cabem até {d} blocos \"Otimizar uma parte\" em cada Busca.", .{max_parts}) catch "",
            .bad_loop => "Um \"Voltar para uma Busca\" tem de sair da Maior nota de uma Busca (ou de um \"Se …\" dela) e apontar para uma Busca que existe (1 = a primeira, na ordem do resumo).",
        };
    }
};

/// uma Busca e o ramo da avaliação dela, na ordem do pipeline
const Branch = struct {
    search: u32,
    build: u32,
    score: u32,
    best: u32,
    penalty: ?u32 = null,
    constraints: ?u32 = null,
    fly: ?u32 = null, // as etapas deste ramo (cada Busca tem as dela; sem o bloco, desligada)
    takeoff: ?u32 = null,
    parts: [max_parts]u32 = undefined, // os blocos "Otimizar uma parte", na ordem do ramo
    part_before_fly: [max_parts]bool = undefined, // a parte vem antes do Voa (roda antes da conferência)
    part_count: u8 = 0,
    members: [16]u32 = undefined, // os blocos do ramo (sem as variáveis)
    member_count: u8 = 0,
    parent: ?u8 = null, // a Busca (índice na ordem) depois da qual esta roda; nula na primeira
    ramo: []const u8 = "sempre", // a saída da de antes: "sempre" (direto da Maior nota), "sim" ou "não" (de um "Se …")
    condition: ?u32 = null, // o "Se …" ligado na Maior nota desta Busca
};

fn idOf(graph: *const blocks.Graph, node: u32) []const u8 {
    return graph.kindOf(node).id;
}

/// o ramo da Busca `search`: segue a saída de bloco em bloco até a Maior nota
fn walk(graph: *const blocks.Graph, search: u32) union(enum) { branch: Branch, fault: Fault } {
    var branch: Branch = .{ .search = search, .build = undefined, .score = undefined, .best = undefined };
    var build: ?u32 = null;
    var score: ?u32 = null;
    var node = search;
    while (branch.member_count < branch.members.len) {
        branch.members[branch.member_count] = node;
        branch.member_count += 1;
        const id = idOf(graph, node);
        if (std.mem.eql(u8, id, "montar") and build == null) build = node;
        if (std.mem.eql(u8, id, "nota") and score == null) score = node;
        if (std.mem.eql(u8, id, "penalidade")) branch.penalty = node;
        if (std.mem.eql(u8, id, "restricoes")) branch.constraints = node;
        if (std.mem.eql(u8, id, "voa")) branch.fly = node;
        if (std.mem.eql(u8, id, "decolagem")) branch.takeoff = node;
        if (std.mem.eql(u8, id, "parte")) {
            if (branch.part_count == max_parts) return .{ .fault = .too_many_parts };
            branch.parts[branch.part_count] = node;
            branch.part_before_fly[branch.part_count] = branch.fly == null;
            branch.part_count += 1;
        }
        if (std.mem.eql(u8, id, "objetivo")) {
            branch.build = build orelse return .{ .fault = .{ .missing_in = .{ .search = search, .name = "Montar o avião" } } };
            branch.score = score orelse return .{ .fault = .{ .missing_in = .{ .search = search, .name = "Nota" } } };
            branch.best = node;
            return .{ .branch = branch };
        }
        var next: ?u32 = null;
        for (graph.links.items) |link| {
            if (link.from != node) continue;
            if (next != null) return .{ .fault = .{ .split = node } };
            next = link.to;
        }
        node = next orelse return .{ .fault = .{ .missing_in = .{ .search = search, .name = if (build == null) "Montar o avião" else if (score == null) "Nota" else "Maior nota" } } };
    }
    return .{ .fault = .{ .missing_in = .{ .search = search, .name = "Maior nota" } } };
}

/// as Buscas na ordem do pipeline (a primeira, depois as que saem dela, e assim por diante), cada uma com o seu ramo,
/// a de antes e a saída por onde chega
fn branchesOf(graph: *const blocks.Graph, out: *[max_searches]Branch) union(enum) { branches: []Branch, fault: Fault } {
    var searches: [max_searches]u32 = undefined;
    var search_count: usize = 0;
    for (0..graph.nodes.items.len) |index| if (std.mem.eql(u8, idOf(graph, @intCast(index)), "busca")) {
        if (search_count == max_searches) return .{ .fault = .too_many };
        searches[search_count] = @intCast(index);
        search_count += 1;
    };
    if (search_count == 0) return .{ .fault = .{ .missing = "Busca" } };
    // a primeira: a única com a partida solta
    var root: ?u32 = null;
    for (searches[0..search_count]) |search| if (graph.source(search, 0) == null) {
        if (root != null) return .{ .fault = .queue };
        root = search;
    };
    switch (walk(graph, root orelse return .{ .fault = .queue })) {
        .fault => |fault| return .{ .fault = fault },
        .branch => |branch| out[0] = branch,
    }
    var count: usize = 1;
    var cursor: usize = 0;
    while (cursor < count) : (cursor += 1) {
        const best = out[cursor].best;
        // o "Se …" ligado nesta Maior nota (no máximo um)
        for (graph.links.items) |link| {
            if (link.from != best or !std.mem.eql(u8, idOf(graph, link.to), "condicao")) continue;
            if (out[cursor].condition != null) return .{ .fault = .queue };
            out[cursor].condition = link.to;
        }
        // as Buscas que saem daqui: direto da Maior nota ou de uma saída do "Se …"
        for (searches[0..search_count]) |search| {
            const partida = graph.source(search, 0) orelse continue;
            const ramo: []const u8 = if (partida.from == best) "sempre" else if (out[cursor].condition != null and partida.from == out[cursor].condition.?) (if (partida.from_port == 0) "sim" else "não") else continue;
            for (out[0..count]) |seen| if (seen.search == search) return .{ .fault = .queue };
            if (count == max_searches) return .{ .fault = .too_many };
            switch (walk(graph, search)) {
                .fault => |fault| return .{ .fault = fault },
                .branch => |branch| out[count] = branch,
            }
            out[count].parent = @intCast(cursor);
            out[count].ramo = ramo;
            count += 1;
        }
    }
    if (count != search_count) return .{ .fault = .queue }; // uma Busca que não sai de nenhuma
    return .{ .branches = out[0..count] };
}

/// em que Busca do pipeline o bloco está (as variáveis: a da Busca em que entram; o resto: a última)
fn phaseOf(graph: *const blocks.Graph, branches: []const Branch, node: u32) i64 {
    for (branches, 0..) |branch, k| {
        for (branch.members[0..branch.member_count]) |member| if (member == node) return @intCast(k);
        for (graph.links.items) |link| {
            if (link.from != node) continue;
            if (link.to == branch.search) return @intCast(k);
            for (branch.parts[0..branch.part_count]) |part| if (link.to == part) return @intCast(k);
        }
    }
    return @as(i64, @intCast(branches.len)) - 1;
}

/// uma volta como o problema guarda: de qual Busca sai, por qual saída, para qual Busca (índices na ordem) e quantas vezes
const LoopSpec = struct { from: usize, ramo: []const u8, to: usize, times: i64 };

/// a volta do bloco `node` (nula: solta, ou para uma Busca que não existe)
fn loopOf(graph: *const blocks.Graph, branches: []const Branch, node: u32) ?LoopSpec {
    const source = graph.source(node, 0) orelse return null;
    const target = std.fmt.parseInt(i64, std.mem.trim(u8, graph.getParam(node, "busca") orelse "1", " "), 10) catch return null;
    if (target < 1 or target > branches.len) return null;
    const times = std.fmt.parseInt(i64, std.mem.trim(u8, graph.getParam(node, "vezes") orelse "1", " "), 10) catch 1;
    for (branches, 0..) |branch, k| {
        const ramo: []const u8 = if (source.from == branch.best) "sempre" else if (branch.condition != null and source.from == branch.condition.?) (if (source.from_port == 0) "sim" else "não") else continue;
        return .{ .from = k, .ramo = ramo, .to = @intCast(target - 1), .times = @max(times, 1) };
    }
    return null;
}

/// confere o fluxo: as Buscas em fila, cada uma com o seu ramo (montar, nota e maior nota), as entradas ligadas e
/// cada ligação levando o que a entrada pede
pub fn check(graph: *const blocks.Graph) ?Fault {
    var sensitivities: usize = 0;
    for (graph.nodes.items) |node| sensitivities += @intFromBool(std.mem.eql(u8, graph.library.kinds[node.kind].id, "sensibilidade"));
    if (sensitivities > 1) return .{ .repeated = "Sensibilidade" };
    if (graph.check()) |problem| return .{ .unconnected = problem.node };
    for (graph.links.items) |link| {
        const output = graph.kindOf(link.from).outputs[link.from_port];
        const target = graph.kindOf(link.to);
        const wanted = if (link.to_port >= target.inputs.len) "valor" else if (std.mem.eql(u8, target.inputs[link.to_port], "partida")) "melhor avião" else target.inputs[link.to_port];
        const from_condition = std.mem.eql(u8, graph.kindOf(link.from).id, "condicao") and std.mem.eql(u8, wanted, "melhor avião") and (std.mem.eql(u8, target.id, "busca") or std.mem.eql(u8, target.id, "volta"));
        if (!from_condition and !std.mem.eql(u8, output, wanted)) return .{ .mismatch = link.to };
    }
    for (graph.nodes.items, 0..) |node, index| if (std.mem.eql(u8, graph.library.kinds[node.kind].id, "variavel")) {
        if (inputs.find(graph.getParam(@intCast(index), "entrada") orelse "") == null) return .{ .unknown_input = @intCast(index) };
    };
    var found: [max_searches]Branch = undefined;
    const branches = switch (branchesOf(graph, &found)) {
        .fault => |fault| return fault,
        .branches => |list| list,
    };
    for (0..graph.nodes.items.len) |index| if (std.mem.eql(u8, idOf(graph, @intCast(index)), "volta")) {
        if (loopOf(graph, branches, @intCast(index)) == null) return .{ .bad_loop = @intCast(index) };
    };
    for (branches) |branch| {
        if (graph.source(branch.search, 1) == null) return .{ .no_variable = branch.search };
        for (branch.parts[0..branch.part_count]) |part| if (graph.source(part, 1) == null) return .{ .no_variable = part };
    }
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

/// a nota de um ramo como o problema guarda (a chave da pontuação embutida ou o arquivo)
fn scoringOf(memory: std.mem.Allocator, graph: *const blocks.Graph, score: u32, current: []const u8) ![]const u8 {
    const choice = keyOf(&summary.scoring_choices, graph.getParam(score, "pontuacao").?);
    const file = std.mem.trim(u8, graph.getParam(score, "arquivo").?, " ");
    if (choice.len > 0) return choice;
    if (file.len > 0) return memory.dupe(u8, file);
    return current;
}

/// os limites que a variável `node` pede (lista: os do catálogo)
fn boundsOf(graph: *const blocks.Graph, node: u32, input: *const inputs.Input) [2]f64 {
    if (input.kind == .list) return .{ input.lower, input.upper };
    const lower = parsed(graph.getParam(node, "minimo").?, input.lower);
    const upper = parsed(graph.getParam(node, "maximo").?, input.upper);
    return .{ @min(lower, upper), @max(lower, upper) };
}

/// as variáveis ligadas nas entradas que crescem do bloco `node` (uma Busca ou uma parte), como o problema guarda
fn variablesOf(memory: std.mem.Allocator, graph: *const blocks.Graph, node: u32) !Value {
    var listed: std.json.Array = .init(memory);
    for (graph.links.items) |link| {
        if (link.to != node or link.to_port < graph.kindOf(node).inputs.len) continue;
        const key = graph.getParam(link.from, "entrada").?;
        const bounds = boundsOf(graph, link.from, inputs.find(key).?);
        var entry: std.json.ObjectMap = .empty;
        try entry.put(memory, "chave", .{ .string = try memory.dupe(u8, key) });
        try entry.put(memory, "mínimo", .{ .float = bounds[0] });
        try entry.put(memory, "máximo", .{ .float = bounds[1] });
        try listed.append(.{ .object = entry });
    }
    return .{ .array = listed };
}

/// as etapas Voa, Superfícies e Decolagem do ramo `branch` como o problema guarda (`etapas` da primeira Busca,
/// `fases[k].etapas` das outras); sem o bloco no ramo, a etapa fica desligada
fn writeStages(memory: std.mem.Allocator, graph: *const blocks.Graph, branch: Branch, out: *std.json.ObjectMap) !void {
    // o Voa só confere; as buscas são blocos "Otimizar uma parte" (as Superfícies de antes viraram uma)
    try out.put(memory, "voa", .{ .string = if (branch.fly != null) "conferir" else "desligada" });
    try out.put(memory, "superfícies", .{ .string = "desligada" });
    if (branch.takeoff) |node| {
        try out.put(memory, "decolagem", .{ .string = keyOf(&summary.takeoff_methods, graph.getParam(node, "metodo").?) });
        try out.put(memory, "acionamento", .{ .float = @max(parsed(graph.getParam(node, "acionamento") orelse "0", 0), 0) });
        try out.put(memory, "iterações_massa", whole(graph.getParam(node, "iteracoes") orelse "20", 20));
        try out.put(memory, "deflexão_decolagem", .{ .float = @abs(parsed(graph.getParam(node, "deflexao") orelse "10", 10)) });
    } else try out.put(memory, "decolagem", .{ .string = "desligada" });
}

/// as opções do genético do bloco Busca (as chaves `ga_*` das etapas)
fn writeGenetic(memory: std.mem.Allocator, graph: *const blocks.Graph, search: u32, out: *std.json.ObjectMap) !void {
    try out.put(memory, "ga_seleção", .{ .string = keyOf(&summary.ga_selections, graph.getParam(search, "ga_selecao") orelse summary.ga_selections[0].label) });
    try out.put(memory, "ga_cruzamento", .{ .string = keyOf(&summary.ga_crossovers, graph.getParam(search, "ga_cruzamento") orelse summary.ga_crossovers[0].label) });
    try out.put(memory, "ga_mutação", .{ .string = keyOf(&summary.ga_mutations, graph.getParam(search, "ga_mutacao") orelse summary.ga_mutations[0].label) });
    try out.put(memory, "ga_diversidade", .{ .string = keyOf(&summary.ga_curves, graph.getParam(search, "ga_diversidade") orelse summary.ga_curves[0].label) });
    try out.put(memory, "ga_tabu", .{ .string = keyOf(&summary.yes_no, graph.getParam(search, "ga_tabu") orelse summary.yes_no[0].label) });
    try out.put(memory, "ga_elite_única", .{ .string = keyOf(&summary.yes_no, graph.getParam(search, "ga_elite_unica") orelse summary.yes_no[0].label) });
    try out.put(memory, "ga_latino", .{ .string = keyOf(&summary.yes_no, graph.getParam(search, "ga_latino") orelse summary.yes_no[0].label) });
    try out.put(memory, "ga_p_mut", .{ .float = parsed(graph.getParam(search, "ga_p_mut") orelse "25", 25) });
    try out.put(memory, "ga_p_mut_fim", .{ .float = parsed(graph.getParam(search, "ga_p_mut_fim") orelse "5", 5) });
    try out.put(memory, "ga_borda", .{ .float = parsed(graph.getParam(search, "ga_borda") orelse "10", 10) });
    try out.put(memory, "ga_elite", .{ .float = parsed(graph.getParam(search, "ga_elite") orelse "2", 2) });
    try out.put(memory, "ga_torneio", .{ .float = parsed(graph.getParam(search, "ga_torneio") orelse "3", 3) });
    try out.put(memory, "ga_eta_sbx", .{ .float = parsed(graph.getParam(search, "ga_eta_sbx") orelse "15", 15) });
    try out.put(memory, "ga_eta_mutação", .{ .float = parsed(graph.getParam(search, "ga_eta_mutacao") orelse "20", 20) });
    try out.put(memory, "ga_sigma", .{ .float = parsed(graph.getParam(search, "ga_sigma") orelse "0.1", 0.1) });
    try out.put(memory, "ga_ilhas", .{ .float = parsed(graph.getParam(search, "ga_ilhas") orelse "1", 1) });
    try out.put(memory, "ga_ilhas_rede", .{ .string = keyOf(&summary.yes_no, graph.getParam(search, "ga_ilhas_rede") orelse "não") });
    try out.put(memory, "ga_migração", .{ .float = parsed(graph.getParam(search, "ga_migracao") orelse "5", 5) });
    try out.put(memory, "ga_imigrantes", .{ .float = parsed(graph.getParam(search, "ga_imigrantes") orelse "0", 0) });
    try out.put(memory, "ga_recomeço", .{ .float = parsed(graph.getParam(search, "ga_recomeco") orelse "0", 0) });
}

/// escreve o fluxo no problema (as variáveis livres e os limites, a busca, as etapas, a nota, as outras Buscas do
/// pipeline em `params.fases` e o desenho); devolve o que está errado sem mexer em nada
pub fn toProblem(memory: std.mem.Allocator, graph: *const blocks.Graph, problem: *Problem) !?Fault {
    if (check(graph)) |fault| return fault;
    var found: [max_searches]Branch = undefined;
    const branches = branchesOf(graph, &found).branches;
    const first = branches[0];
    const search = first.search;

    // as variáveis: só as ligadas na primeira busca ficam livres (uma entrada nova entra no problema)
    var variables: std.ArrayList(problem_mod.Variable) = .empty;
    try variables.appendSlice(memory, problem.variables);
    for (variables.items) |*variable| variable.free = false;
    for (graph.links.items) |link| {
        if (link.to != search or link.to_port == 0) continue;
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
            const bounds = boundsOf(graph, link.from, input);
            variable.lower = bounds[0];
            variable.upper = bounds[1];
        }
    }
    problem.variables = variables.items;

    // a busca
    try put(memory, problem, "etapas", "configurações", .{ .string = keyOf(&summary.configuration_methods, graph.getParam(search, "metodo").?) });
    try put(memory, problem, "etapas", "população", whole(graph.getParam(search, "populacao").?, 16));
    try put(memory, problem, "etapas", "gerações", whole(graph.getParam(search, "geracoes").?, 8));
    try putSolver(memory, problem, "seed", whole(graph.getParam(search, "semente").?, 1));
    try put(memory, problem, "etapas", "processos", whole(graph.getParam(search, "processos").?, 0));
    var search_settings: std.json.ObjectMap = .empty;
    try writeGenetic(memory, graph, search, &search_settings);
    var setting_entries = search_settings.iterator();
    while (setting_entries.next()) |entry| try put(memory, problem, "etapas", entry.key_ptr.*, entry.value_ptr.*);
    // o "catálogo por fora" de antes virou um bloco "Otimizar uma parte" desenhado (fromProblem converte)
    try put(memory, problem, "etapas", "contínuas_por_dentro", .{ .string = "não" });

    // as etapas da primeira Busca: sem o bloco no ramo dela, desligada
    var first_stages: std.json.ObjectMap = .empty;
    try writeStages(memory, graph, first, &first_stages);
    var stage_entries = first_stages.iterator();
    while (stage_entries.next()) |entry| try put(memory, problem, "etapas", entry.key_ptr.*, entry.value_ptr.*);
    try put(memory, problem, "etapas", "restrições", .{ .bool = first.constraints != null });

    // a nota e a penalidade
    problem.scoring = try scoringOf(memory, graph, first.score, problem.scoring);
    try putSolver(memory, problem, "penalty", .{ .float = if (first.penalty) |node| @max(parsed(graph.getParam(node, "por_motivo").?, 10), 0) else 0 });

    // as outras buscas do pipeline: cada uma com as suas variáveis, a nota, a penalidade e as restrições
    var phases: std.json.Array = .init(memory);
    for (branches[1..]) |branch| {
        var item: std.json.ObjectMap = .empty;
        try item.put(memory, "método", .{ .string = keyOf(&summary.configuration_methods, graph.getParam(branch.search, "metodo").?) });
        try item.put(memory, "população", whole(graph.getParam(branch.search, "populacao").?, 16));
        try item.put(memory, "gerações", whole(graph.getParam(branch.search, "geracoes").?, 8));
        try item.put(memory, "semente", whole(graph.getParam(branch.search, "semente").?, 1));
        try item.put(memory, "pontuação", .{ .string = try scoringOf(memory, graph, branch.score, problem.scoring) });
        try item.put(memory, "penalidade", .{ .float = if (branch.penalty) |node| @max(parsed(graph.getParam(node, "por_motivo").?, 10), 0) else 0 });
        try item.put(memory, "restrições", .{ .bool = branch.constraints != null });
        try item.put(memory, "variáveis", try variablesOf(memory, graph, branch.search));
        var own_stages: std.json.ObjectMap = .empty;
        try writeStages(memory, graph, branch, &own_stages);
        try writeGenetic(memory, graph, branch.search, &own_stages);
        try item.put(memory, "etapas", .{ .object = own_stages });
        try item.put(memory, "depois", .{ .integer = branch.parent orelse 0 });
        try item.put(memory, "ramo", .{ .string = branch.ramo });
        try phases.append(.{ .object = item });
    }
    // as condições ("Se …") de cada busca, pelo índice dela na ordem
    var conditions: std.json.Array = .init(memory);
    for (branches, 0..) |branch, k| if (branch.condition) |node| {
        var item: std.json.ObjectMap = .empty;
        try item.put(memory, "fase", .{ .integer = @intCast(k) });
        try item.put(memory, "medida", .{ .string = keyOf(&summary.condition_measures, graph.getParam(node, "medida").?) });
        try item.put(memory, "op", .{ .string = keyOf(&summary.condition_ops, graph.getParam(node, "op").?) });
        try item.put(memory, "valor", .{ .float = parsed(graph.getParam(node, "valor").?, 0) });
        try item.put(memory, "junção", .{ .string = keyOf(&summary.condition_joins, graph.getParam(node, "juncao").?) });
        try item.put(memory, "medida2", .{ .string = keyOf(&summary.condition_measures, graph.getParam(node, "medida2").?) });
        try item.put(memory, "op2", .{ .string = keyOf(&summary.condition_ops, graph.getParam(node, "op2").?) });
        try item.put(memory, "valor2", .{ .float = parsed(graph.getParam(node, "valor2").?, 0) });
        try conditions.append(.{ .object = item });
    };
    if (problem.params != .object) problem.params = .{ .object = .empty };
    try problem.params.object.put(memory, "fases", .{ .array = phases });
    try problem.params.object.put(memory, "condições", .{ .array = conditions });
    // as voltas ("Voltar para uma Busca")
    var loops: std.json.Array = .init(memory);
    for (0..graph.nodes.items.len) |index| if (std.mem.eql(u8, idOf(graph, @intCast(index)), "volta")) {
        const spec = loopOf(graph, branches, @intCast(index)).?; // `check` já conferiu
        var item: std.json.ObjectMap = .empty;
        try item.put(memory, "fase", .{ .integer = @intCast(spec.from) });
        try item.put(memory, "ramo", .{ .string = spec.ramo });
        try item.put(memory, "para", .{ .integer = @intCast(spec.to) });
        try item.put(memory, "vezes", .{ .integer = spec.times });
        try loops.append(.{ .object = item });
    };
    try problem.params.object.put(memory, "voltas", .{ .array = loops });

    // as partes otimizadas dentro de cada candidato, na ordem dos ramos
    var parts: std.json.Array = .init(memory);
    for (branches, 0..) |branch, k| for (branch.parts[0..branch.part_count], 0..) |part, index| {
        var item: std.json.ObjectMap = .empty;
        try item.put(memory, "fase", .{ .integer = @intCast(k) });
        try item.put(memory, "antes_do_voa", .{ .bool = branch.part_before_fly[index] });
        try item.put(memory, "método", .{ .string = keyOf(&part_methods, graph.getParam(part, "metodo").?) });
        try item.put(memory, "população", whole(graph.getParam(part, "populacao").?, 6));
        try item.put(memory, "gerações", whole(graph.getParam(part, "geracoes").?, 3));
        try item.put(memory, "semente", whole(graph.getParam(part, "semente").?, 1));
        const goal_fly = std.mem.eql(u8, graph.getParam(part, "pontuacao").?, part_scorings[0].label);
        try item.put(memory, "pontuação", .{ .string = if (goal_fly) part_scorings[0].key else try scoringOf(memory, graph, part, problem.scoring) });
        try item.put(memory, "penalidade", .{ .float = @max(parsed(graph.getParam(part, "penalidade").?, 10), 0) });
        try item.put(memory, "variáveis", try variablesOf(memory, graph, part));
        try parts.append(.{ .object = item });
    };
    try problem.params.object.put(memory, "partes", .{ .array = parts });

    // depois
    if (find(graph, "sensibilidade")) |node| {
        try put(memory, problem, "sensibilidade", "ligada", .{ .bool = true });
        try put(memory, problem, "sensibilidade", "método", .{ .string = keyOf(&summary.sensitivity_methods, graph.getParam(node, "metodo").?) });
        try put(memory, problem, "sensibilidade", "passo", .{ .float = std.math.clamp(parsed(graph.getParam(node, "passo").?, 10), 1, 50) / 100 });
        try put(memory, problem, "sensibilidade", "tolerância", .{ .float = std.math.clamp(parsed(graph.getParam(node, "tolerancia").?, 1), 0, 50) / 100 });
        try put(memory, problem, "sensibilidade", "trajetórias", whole(graph.getParam(node, "trajetorias").?, 6));
        const levels: i64 = @intFromFloat(@max(@round(parsed(graph.getParam(node, "niveis").?, 4)), 2));
        try put(memory, problem, "sensibilidade", "níveis", .{ .integer = levels + @mod(levels, 2) });
        try put(memory, problem, "sensibilidade", "semente", whole(graph.getParam(node, "semente").?, 1));
    } else try put(memory, problem, "sensibilidade", "ligada", .{ .bool = false });

    // o desenho, para abrir igual (cada bloco com o ramo em que está)
    var text: std.Io.Writer.Allocating = .init(memory);
    try graph.save(&text.writer);
    const drawing = try std.json.parseFromSliceLeaky(Value, memory, text.written(), .{});
    if (drawing.object.get("blocos")) |saved| for (saved.array.items, 0..) |*item, index| {
        try item.object.put(memory, "fase", .{ .integer = phaseOf(graph, branches, @intCast(index)) });
    };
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

/// a corrente de etapas de um ramo ("→ voa → superfícies → decolagem → restrições → nota")
fn writeChain(out: *std.Io.Writer, stages: ?std.json.ObjectMap, constraints: bool) !void {
    if (!std.mem.eql(u8, summary.text(stages, "voa", "buscar"), "desligada")) try out.writeAll(" → voa");
    if (!std.mem.eql(u8, summary.text(stages, "superfícies", "coordenadas"), "desligada")) try out.writeAll(" → superfícies");
    if (!std.mem.eql(u8, summary.text(stages, "decolagem", summary.takeoff_default), "desligada")) try out.writeAll(" → decolagem");
    if (constraints) try out.writeAll(" → restrições");
    try out.writeAll(" → nota");
}

/// as voltas que saem da Busca `phase`, como "; volta para a Busca 1 (até 3 vezes, pelo \"não\")"
fn writeLoops(out: *std.Io.Writer, problem: *const Problem, phase: usize) !void {
    const loops = problem.param("voltas") orelse return;
    if (loops != .array) return;
    for (loops.array.items) |item| {
        if (item != .object or summary.number(item.object, "fase", -1) != @as(f64, @floatFromInt(phase))) continue;
        const ramo = summary.text(item.object, "ramo", "sempre");
        try out.print("; volta para a Busca {d:.0} (até {d:.0} vezes", .{ summary.number(item.object, "para", 0) + 1, summary.number(item.object, "vezes", 1) });
        if (!std.mem.eql(u8, ramo, "sempre")) try out.print(", pelo \"{s}\"", .{ramo});
        try out.writeAll(")");
    }
}

/// o fluxo para o resumo ao lado do botão: a primeira Busca numa linha ("2 variáveis → CMA-ES → montar → voa →
/// nota") e, com o pipeline, uma linha por Busca, com de onde ela sai (direto ou pelo "sim"/"não" de um "Se …"), as
/// etapas dela e a condição que a faz parar
pub fn writeSummary(out: *std.Io.Writer, problem: *const Problem) !void {
    const stages = summary.section_of(problem, "etapas");
    const phases = problem.param("fases");
    const has_tree = if (phases) |value| value == .array and value.array.items.len > 0 else false;
    if (has_tree) try out.writeAll("Busca 1: ");
    try out.print("{d} variáveis → {s} → montar", .{ problem.freeCount(), summary.methodLabel(&summary.configuration_methods, summary.text(stages, "configurações", "gerações")) });
    try writeChain(out, stages, summary.boolean(stages, "restrições", true));
    try summary.writeCondition(out, problem, 0);
    try writeLoops(out, problem, 0);
    if (has_tree) for (phases.?.array.items, 1..) |item, k| {
        if (item != .object) continue;
        const parent = summary.number(item.object, "depois", @floatFromInt(k - 1));
        const ramo = summary.text(item.object, "ramo", "sempre");
        try out.print("\nBusca {d}", .{k + 1});
        if (std.mem.eql(u8, ramo, "sempre"))
            try out.print(" (depois da {d:.0})", .{parent + 1})
        else
            try out.print(" (\"{s}\" da {d:.0})", .{ ramo, parent + 1 });
        const listed = if (item.object.get("variáveis")) |entries| if (entries == .array) entries.array.items.len else 0 else 0;
        try out.print(": {d} variáveis → {s} → montar", .{ listed, summary.methodLabel(&summary.configuration_methods, summary.text(item.object, "método", "gerações")) });
        // sem as etapas próprias (os arquivos de antes), valem as da primeira
        try writeChain(out, summary.section_of_object(item.object, "etapas") orelse stages, summary.boolean(item.object, "restrições", true));
        try summary.writeCondition(out, problem, k);
        try writeLoops(out, problem, k);
    };
    if (problem.param("partes")) |parts| if (parts == .array and parts.array.items.len > 0) {
        try out.print("\n{d} {s} dentro de cada avião", .{ parts.array.items.len, if (parts.array.items.len == 1) "parte otimizada" else "partes otimizadas" });
    };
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
    // a busca recebe a partida e as duas livres (mais a entrada livre no fim); sem voa nem sensibilidade
    try std.testing.expectEqual(@as(usize, 4), graph.inputsOf(find(&graph, "busca").?).len);
    try std.testing.expect(find(&graph, "voa") == null and find(&graph, "sensibilidade") == null);
    try std.testing.expectEqualStrings("CMA-ES", graph.getParam(find(&graph, "busca").?, "metodo").?);

    // tirar a área e as restrições e trocar a nota: a área fica presa, as restrições desligam
    graph.disconnect(find(&graph, "busca").?, 2);
    const constraints = find(&graph, "restricoes").?;
    const before = graph.source(constraints, 0).?.from;
    const after = graph.links.items[
        for (graph.links.items, 0..) |link, k| {
            if (link.from == constraints) break k;
        } else unreachable
    ].to;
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
    try graph.connect(variable, 0, search, 255);
    try graph.connect(search, 0, build, 0);
    try graph.connect(build, 0, score, 0);
    try graph.connect(score, 0, penalty, 0);
    try graph.connect(build, 0, best, 0); // avião numa entrada de nota
    try std.testing.expectEqual(Fault{ .mismatch = best }, check(&graph).?);
    try graph.connect(penalty, 0, best, 0);
    try std.testing.expect(check(&graph) == null);
}

test "duas Buscas em sequência viram as fases da rodada e voltam iguais" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    var variables = [_]problem_mod.Variable{.{ .key = "wing.span", .lower = 1.8, .upper = 2.4, .free = true }};
    var problem: Problem = .{ .variables = &variables, .scoring = "MTOW" };
    var graph = try fromProblem(std.testing.allocator, &problem);
    defer graph.deinit();

    // a segunda Busca: parte da Maior nota da primeira e mexe só no afilamento, com a sua nota
    const first_best = find(&graph, "objetivo").?;
    const variable = try graph.add("variavel", 0, 900);
    try graph.setParam(variable, "entrada", "wing.taper");
    try graph.setParam(variable, "minimo", "0.5");
    try graph.setParam(variable, "maximo", "0.9");
    const second = try graph.add("busca", 240, 900);
    try graph.setParam(second, "metodo", "CMA-ES");
    try graph.connect(variable, 0, second, 255);
    const build = try graph.add("montar", 480, 900);
    const score = try graph.add("nota", 720, 900);
    const best = try graph.add("objetivo", 960, 900);
    try graph.connect(second, 0, build, 0);
    try graph.connect(build, 0, score, 0);
    try graph.connect(score, 0, best, 0);
    try std.testing.expectEqual(Fault.queue, check(&graph).?); // a partida solta: duas começam do projeto
    try graph.connect(first_best, 0, second, 0);
    // a sensibilidade estava na primeira: passa para o fim
    const sensitivity = find(&graph, "sensibilidade").?;
    graph.disconnect(sensitivity, 0);
    try graph.connect(best, 0, sensitivity, 0);
    try std.testing.expect(check(&graph) == null);

    try std.testing.expect((try toProblem(memory, &graph, &problem)) == null);
    const phases = problem.param("fases").?.array.items;
    try std.testing.expectEqual(@as(usize, 1), phases.len);
    try std.testing.expectEqualStrings("cma-es", summary.text(phases[0].object, "método", ""));
    try std.testing.expect(!summary.boolean(phases[0].object, "restrições", true));
    try std.testing.expectEqual(@as(f64, 0), summary.number(phases[0].object, "penalidade", 1));
    const listed = phases[0].object.get("variáveis").?.array.items;
    try std.testing.expectEqualStrings("wing.taper", summary.text(listed[0].object, "chave", ""));
    try std.testing.expectEqual(@as(f64, 0.5), summary.number(listed[0].object, "mínimo", 0));
    try std.testing.expectEqual(@as(usize, 1), problem.freeCount()); // o afilamento não fica livre na primeira

    // de novo do problema: as duas Buscas, ligadas, nos mesmos lugares
    var again = try fromProblem(std.testing.allocator, &problem);
    defer again.deinit();
    try std.testing.expect(check(&again) == null);
    var count: usize = 0;
    for (again.nodes.items, 0..) |node, index| if (std.mem.eql(u8, again.library.kinds[node.kind].id, "busca")) {
        count += 1;
        if (again.source(@intCast(index), 0) != null) try std.testing.expectEqual(@as(f32, 900), node.y);
    };
    try std.testing.expectEqual(@as(usize, 2), count);
}

test "Otimizar uma parte vai para params.partes e volta no mesmo ramo" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    var variables = [_]problem_mod.Variable{.{ .key = "wing.span", .lower = 1.8, .upper = 2.4, .free = true }};
    // o Voa só confere e sem Superfícies (senão as buscas delas viram partes também)
    const stages = try std.json.parseFromSliceLeaky(std.json.Value, memory, "{\"etapas\":{\"voa\":\"conferir\",\"superfícies\":\"desligada\"}}", .{});
    var problem: Problem = .{ .variables = &variables, .scoring = "MTOW", .params = stages };
    var graph = try fromProblem(std.testing.allocator, &problem);
    defer graph.deinit();

    // a parte entre montar e o que vem depois, otimizando o afilamento pela eficiência estrutural
    const build = find(&graph, "montar").?;
    const after = for (graph.links.items) |link| {
        if (link.from == build) break link.to;
    } else unreachable;
    graph.disconnect(after, 0);
    const part = try graph.add("parte", 480, 300);
    try graph.connect(build, 0, part, 0);
    try graph.connect(part, 0, after, 0);
    try std.testing.expectEqual(Fault{ .unconnected = part }, check(&graph).?); // sem variável
    const variable = try graph.add("variavel", 0, 300);
    try graph.setParam(variable, "entrada", "wing.taper");
    try graph.connect(variable, 0, part, 255);
    try graph.setParam(part, "pontuacao", "eficiência estrutural (EE)");
    try graph.setParam(part, "metodo", "evolução diferencial");
    try std.testing.expect(check(&graph) == null);

    try std.testing.expect((try toProblem(memory, &graph, &problem)) == null);
    const parts = problem.param("partes").?.array.items;
    try std.testing.expectEqual(@as(usize, 1), parts.len);
    try std.testing.expectEqualStrings("de", summary.text(parts[0].object, "método", ""));
    try std.testing.expectEqualStrings("EE", summary.text(parts[0].object, "pontuação", ""));
    try std.testing.expectEqualStrings("wing.taper", summary.text(parts[0].object.get("variáveis").?.array.items[0].object, "chave", ""));
    try std.testing.expectEqual(@as(usize, 1), problem.freeCount()); // o afilamento não é da Busca

    var again = try fromProblem(std.testing.allocator, &problem);
    defer again.deinit();
    try std.testing.expect(check(&again) == null);
    const rebuilt = find(&again, "parte").?;
    try std.testing.expectEqual(find(&again, "montar").?, again.source(rebuilt, 0).?.from);
    try std.testing.expectEqual(@as(f32, 300), again.nodes.items[rebuilt].y);
}

test "um \"Se …\" na Maior nota abre dois caminhos e volta igual do problema" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    var variables = [_]problem_mod.Variable{.{ .key = "wing.span", .lower = 1.8, .upper = 2.4, .free = true }};
    var problem: Problem = .{ .variables = &variables, .scoring = "MTOW" };
    var graph = try fromProblem(std.testing.allocator, &problem);
    defer graph.deinit();
    const first_best = find(&graph, "objetivo").?;
    const sensitivity = find(&graph, "sensibilidade").?;
    graph.remove(sensitivity);

    // se, depois de 32 aviões, nenhum fecha: uma Busca só com a cauda; senão, uma Busca no afilamento
    const condition = try graph.add("condicao", 1200, 0);
    try graph.connect(first_best, 0, condition, 0);
    try graph.setParam(condition, "medida", "aviões avaliados");
    try graph.setParam(condition, "op", "≥");
    try graph.setParam(condition, "valor", "32");
    try graph.setParam(condition, "juncao", "e");
    try graph.setParam(condition, "medida2", "aviões que fecham");
    try graph.setParam(condition, "op2", "=");
    try graph.setParam(condition, "valor2", "0");
    const Add = struct {
        fn search(target: *blocks.Graph, key: []const u8, top: f32, from: u32, port: u8) !void {
            const variable = try target.add("variavel", 0, top);
            try target.setParam(variable, "entrada", key);
            const node = try target.add("busca", 240, top);
            try target.connect(variable, 0, node, 255);
            const build = try target.add("montar", 480, top);
            const score = try target.add("nota", 720, top);
            const best = try target.add("objetivo", 960, top);
            try target.connect(node, 0, build, 0);
            try target.connect(build, 0, score, 0);
            try target.connect(score, 0, best, 0);
            try target.connect(from, port, node, 0);
        }
    };
    try Add.search(&graph, "tail.VH", 900, condition, 0);
    try Add.search(&graph, "wing.taper", 1200, condition, 1);
    try std.testing.expect(check(&graph) == null);

    try std.testing.expect((try toProblem(memory, &graph, &problem)) == null);
    const phases = problem.param("fases").?.array.items;
    try std.testing.expectEqual(@as(usize, 2), phases.len);
    try std.testing.expectEqualStrings("sim", summary.text(phases[0].object, "ramo", ""));
    try std.testing.expectEqualStrings("não", summary.text(phases[1].object, "ramo", ""));
    try std.testing.expectEqual(@as(f64, 0), summary.number(phases[1].object, "depois", -1));
    const conditions = problem.param("condições").?.array.items;
    try std.testing.expectEqual(@as(usize, 1), conditions.len);
    try std.testing.expectEqualStrings("avaliados", summary.text(conditions[0].object, "medida", ""));
    try std.testing.expectEqualStrings("e", summary.text(conditions[0].object, "junção", ""));
    try std.testing.expectEqual(@as(f64, 32), summary.number(conditions[0].object, "valor", 0));

    // de novo do problema: o "Se …" e as duas saídas ligadas
    var again = try fromProblem(std.testing.allocator, &problem);
    defer again.deinit();
    try std.testing.expect(check(&again) == null);
    var found: [max_searches]Branch = undefined;
    const branches = branchesOf(&again, &found).branches;
    try std.testing.expectEqual(@as(usize, 3), branches.len);
    try std.testing.expect(branches[0].condition != null);
    try std.testing.expectEqualStrings("sim", branches[1].ramo);
    try std.testing.expectEqualStrings("não", branches[2].ramo);

    // cada Busca com as etapas dela: a primeira tem o Voa, as dos ramos não (e voltam sem ele)
    try std.testing.expectEqualStrings("desligada", summary.text(summary.section_of_object(phases[0].object, "etapas"), "voa", ""));
    try std.testing.expect(!std.mem.eql(u8, summary.text(summary.section_of(&problem, "etapas"), "voa", "desligada"), "desligada"));
    try std.testing.expect(branches[0].fly != null and branches[1].fly == null and branches[2].fly == null);

    // o resumo mostra a árvore: uma linha por Busca, com de onde sai e a condição
    var buffer: [1024]u8 = undefined;
    var out: std.Io.Writer = .fixed(&buffer);
    try writeSummary(&out, &problem);
    try std.testing.expect(std.mem.indexOf(u8, out.buffered(), "(para se aviões avaliados ≥ 32 e aviões que fecham = 0)") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.buffered(), "\nBusca 2 (\"sim\" da 1): 1 variáveis → ") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.buffered(), "\nBusca 3 (\"não\" da 1)") != null);
}

test "Voltar para uma Busca: sai da Maior nota ou do \"Se …\", vai para params.voltas e volta igual" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    var variables = [_]problem_mod.Variable{.{ .key = "wing.span", .lower = 1.8, .upper = 2.4, .free = true }};
    var problem: Problem = .{ .variables = &variables, .scoring = "MTOW" };
    var graph = try fromProblem(std.testing.allocator, &problem);
    defer graph.deinit();
    graph.remove(find(&graph, "sensibilidade").?);
    const best = find(&graph, "objetivo").?;
    // enquanto nenhum fecha, volta para a primeira (até 4 vezes)
    const condition = try graph.add("condicao", 1200, 0);
    try graph.connect(best, 0, condition, 0);
    const loop = try graph.add("volta", 1440, 0);
    try graph.connect(condition, 1, loop, 0);
    try graph.setParam(loop, "busca", "1");
    try graph.setParam(loop, "vezes", "4");
    try std.testing.expect(check(&graph) == null);
    try std.testing.expect((try toProblem(memory, &graph, &problem)) == null);
    const loops = problem.param("voltas").?.array.items;
    try std.testing.expectEqual(@as(usize, 1), loops.len);
    try std.testing.expectEqualStrings("não", summary.text(loops[0].object, "ramo", ""));
    try std.testing.expectEqual(@as(f64, 0), summary.number(loops[0].object, "para", -1));
    try std.testing.expectEqual(@as(f64, 4), summary.number(loops[0].object, "vezes", 0));

    var again = try fromProblem(std.testing.allocator, &problem);
    defer again.deinit();
    try std.testing.expect(check(&again) == null);
    const back = find(&again, "volta").?;
    try std.testing.expectEqualStrings("4", again.getParam(back, "vezes").?);
    try std.testing.expectEqual(@as(u8, 1), again.source(back, 0).?.from_port);

    // para uma Busca que não existe: o fluxo avisa
    try graph.setParam(loop, "busca", "3");
    try std.testing.expect(check(&graph).? == .bad_loop);
}

test "o catálogo por fora de antes vira um Otimizar uma parte desenhado com as contínuas" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    var variables = [_]problem_mod.Variable{
        .{ .key = "wing.span", .lower = 1.8, .upper = 2.4, .free = true },
        .{ .key = "power.motor", .kind = .list, .free = true },
    };
    const params = try std.json.parseFromSliceLeaky(std.json.Value, memory,
        \\{"etapas":{"voa":"conferir","contínuas_por_dentro":"sim","por_dentro_população":4,"por_dentro_gerações":2}}
    , .{});
    var problem: Problem = .{ .variables = &variables, .scoring = "sae_br_2026_micro", .params = params };
    var graph = try fromProblem(std.testing.allocator, &problem);
    defer graph.deinit();
    try std.testing.expect(check(&graph) == null);
    const part = find(&graph, "parte").?;
    try std.testing.expectEqualStrings("4", graph.getParam(part, "populacao").?);
    try std.testing.expectEqualStrings("SAE Brasil 2026 Micro", graph.getParam(part, "pontuacao").?);

    try std.testing.expect((try toProblem(memory, &graph, &problem)) == null);
    const parts = problem.param("partes").?.array.items;
    try std.testing.expectEqual(@as(usize, 1), parts.len);
    try std.testing.expectEqualStrings("wing.span", summary.text(parts[0].object.get("variáveis").?.array.items[0].object, "chave", ""));
    try std.testing.expectEqual(@as(usize, 1), problem.freeCount()); // a Busca fica só com o motor
    try std.testing.expectEqualStrings("não", summary.text(summary.section_of(&problem, "etapas"), "contínuas_por_dentro", ""));
}

test "as buscas escondidas de antes (Voa que procurava, Superfícies) viram partes desenhadas" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    var variables = [_]problem_mod.Variable{
        .{ .key = "wing.span", .lower = 1.8, .upper = 2.4, .free = true },
        .{ .key = "power.motor", .kind = .list, .free = true },
    };
    const params = try std.json.parseFromSliceLeaky(std.json.Value, memory,
        \\{"etapas":{"voa":"cma-es","avaliações_voa":25,"superfícies":"de","avaliações":13}}
    , .{});
    var problem: Problem = .{ .variables = &variables, .scoring = "MTOW", .params = params };
    var graph = try fromProblem(std.testing.allocator, &problem);
    defer graph.deinit();
    try std.testing.expect(check(&graph) == null);
    try std.testing.expect((try toProblem(memory, &graph, &problem)) == null);
    const parts = problem.param("partes").?.array.items;
    try std.testing.expectEqual(@as(usize, 2), parts.len);
    // antes do Voa, a que faz voar; depois, a da nota (no lugar das Superfícies)
    try std.testing.expectEqualStrings("voar", summary.text(parts[0].object, "pontuação", ""));
    try std.testing.expect(summary.boolean(parts[0].object, "antes_do_voa", false));
    try std.testing.expectEqual(@as(f64, 4), summary.number(parts[0].object, "gerações", 0));
    try std.testing.expectEqualStrings("MTOW", summary.text(parts[1].object, "pontuação", ""));
    try std.testing.expectEqualStrings("de", summary.text(parts[1].object, "método", ""));
    try std.testing.expect(!summary.boolean(parts[1].object, "antes_do_voa", true));
    const stages = summary.section_of(&problem, "etapas");
    try std.testing.expectEqualStrings("conferir", summary.text(stages, "voa", ""));
    try std.testing.expectEqualStrings("desligada", summary.text(stages, "superfícies", ""));
    // abre de novo igual: as mesmas duas partes, na mesma ordem
    var again = try fromProblem(std.testing.allocator, &problem);
    defer again.deinit();
    try std.testing.expect(check(&again) == null);
    try std.testing.expect((try toProblem(memory, &again, &problem)) == null);
    try std.testing.expectEqual(@as(usize, 2), problem.param("partes").?.array.items.len);
}
