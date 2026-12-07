//! Gerações de aviões: o algoritmo genético que escolhe as configurações do aeroopt no lugar de varrer todas as
//! combinações. Cada indivíduo é uma lista de genes: um gene discreto é o índice de uma opção (a categoria, o perfil
//! da EH, a hélice...) e um gene real é um valor entre `lo` e `hi`. O Python avalia a geração (o processo em etapas)
//! e devolve a nota de cada um; daqui sai a geração seguinte.
//!
//! Os operadores são os clássicos (Goldberg, Genetic Algorithms in Search, Optimization and Machine Learning, 1989;
//! seleção por posição de Baker, 1985; capítulo e página a conferir no PDF), os mesmos que o MDO antigo da equipe usava
//! (AeroGA: posição, um ponto de corte, mutação gaussiana, elite):
//!   elite       os `elite` melhores passam iguais
//!   seleção     por posição: o i-ésimo melhor de n é sorteado com peso n − i (a escala da nota não importa)
//!   cruzamento  com probabilidade `p_cross`, um ponto de corte: os genes até o corte vêm de um pai, o resto do outro
//!   mutação     cada gene com probabilidade `p_mut`: o discreto vira outra opção qualquer; o real anda
//!               N(0, σ (hi − lo)) e fica dentro dos limites
//!
//! Sorteios por uma semente (`seed` e `generation`): a mesma entrada dá a mesma geração.
//!
//! `nextWith` e `initWith` trazem as opções (`Options`) que o AeroGA da equipe tinha a mais, desligadas no padrão (o
//! `next`/`init` de sempre, bit a bit):
//!   seleção     posição, torneio (o melhor de k sorteados) ou roleta (peso pela nota acima da pior)
//!   cruzamento  1 ponto, 2 pontos ou SBX (cruzamento binário simulado: o filho nasce perto de um dos pais, com o
//!               espalhamento β da distribuição de Deb e Agrawal, "Simulated binary crossover for continuous search
//!               space", Complex Systems 9, 1995; a conferir no PDF)
//!   mutação     gaussiana ou polinomial (Deb e Goyal, "A combined genetic adaptive search (GeneAS) for engineering
//!               design", Computer Science and Informatics 26, 1996; a conferir no PDF), mais a mutação de borda (o gene
//!               vai direto ao limite de baixo ou de cima: Michalewicz, Genetic Algorithms + Data Structures = Evolution
//!               Programs, 1996; a conferir no PDF), para quando o melhor avião está encostado num limite
//!   diversidade a distância média entre os indivíduos, dividida pela de uma população sorteada (1 = espalhada,
//!               0 = todos iguais). Com uma curva de diversidade esperada ao longo das gerações (como no AeroGA), a
//!               mutação cresce quando a população está mais junta que a curva e diminui quando está mais espalhada
//!   p_mut       pode cair ao longo das gerações (curva logarítmica do AeroGA, até `p_mut_end`)
//!   elite       sem repetidos (dois iguais ocupam uma vaga só)
//!   tabu        o filho igual a um avião que já falhou (ou a outro filho da mesma geração) é mutado de novo
//!   início      hipercubo latino (cada variável varrida de ponta a ponta) no lugar do sorteio puro
//!   ilhas       a população dividida em subpopulações com semente própria; a cada `migration_every` gerações o
//!               melhor de cada ilha vai para a seguinte (em anel)
//!   imigrantes  uma fração de cada geração nasce sorteada, sem pais (pode ser um avião nada parecido com os irmãos)
//!   recomeço    depois de `restart_after` gerações sem melhorar, só a elite fica e o resto é sorteado de novo
const std = @import("std");
const sampling = @import("sampling.zig");

pub const max_genes = 32;
pub const max_pop = 1024; // aviões por geração (somando as ilhas; numa sala, várias ilhas de 100+)

pub const GaCfg = extern struct {
    n_genes: i32 = 0,
    pop: i32 = 16,
    elite: i32 = 2,
    card: [max_genes]i32 = @splat(0), // > 0: gene discreto com tantas opções; 0: real em [lo, hi]
    lo: [max_genes]f64 = @splat(0),
    hi: [max_genes]f64 = @splat(1),
    p_cross: f64 = 0.9,
    p_mut: f64 = 0.15,
    sigma: f64 = 0.1,
    seed: i32 = 1,
    generation: i32 = 0,
};

fn rng(cfg: *const GaCfg) std.Random.DefaultPrng {
    const seed: u64 = @as(u64, @intCast(@max(cfg.seed, 0))) *% 1_000_003 +% @as(u64, @intCast(@max(cfg.generation, 0)));
    return std.Random.DefaultPrng.init(seed);
}

fn randomGene(cfg: *const GaCfg, random: std.Random, j: usize) f64 {
    const options = cfg.card[j];
    if (options > 0) return @floatFromInt(random.uintLessThan(u32, @intCast(options)));
    return cfg.lo[j] + random.float(f64) * (cfg.hi[j] - cfg.lo[j]);
}

/// como escolher os pais
pub const Selection = enum { rank, tournament, roulette };
/// como os pais se misturam
pub const Crossover = enum { one_point, two_point, sbx };
/// como um gene real muda
pub const Mutation = enum { gaussian, polynomial };
/// a diversidade esperada ao longo da rodada (t = geração / total, de 0 a 1); `off` = mutação fixa
pub const DiversityCurve = enum {
    off,
    inverse_sigmoid, // espalhada no começo, cai no meio e junta no fim (a padrão do AeroGA)
    sigmoid,
    linear,

    /// a diversidade esperada em t (de 1, sorteada, a 0, todos iguais)
    pub fn expected(curve: DiversityCurve, t: f64) f64 {
        const steepness = 10.0; // a inclinação do AeroGA (0,1 por geração) numa rodada de 100 gerações
        const clamped = std.math.clamp(t, 0, 1);
        return switch (curve) {
            .off => 1,
            .inverse_sigmoid => 1 - 1 / (1 + @exp(-steepness * (clamped - 0.5))),
            .sigmoid => 1 / (1 + @exp(-steepness * (clamped - 0.5))),
            .linear => 1 - clamped,
        };
    }
};

/// as opções a mais da geração (os padrões são o GA de sempre)
pub const Options = struct {
    selection: Selection = .rank,
    tournament_size: usize = 3,
    crossover: Crossover = .one_point,
    sbx_eta: f64 = 15, // espalhamento do SBX: maior = filho mais perto dos pais
    mutation: Mutation = .gaussian,
    polynomial_eta: f64 = 20, // espalhamento da polinomial: maior = passo menor
    edge_probability: f64 = 0, // chance de uma mutação real ir direto a um limite
    diversity_curve: DiversityCurve = .off,
    diversity_floor: f64 = 0.05, // a diversidade esperada nunca fica abaixo disto (a busca não para de vez)
    factor_min: f64 = 0.25, // o quanto a mutação pode encolher pela diversidade...
    factor_max: f64 = 4, // ...e crescer
    p_mut_end: ?f64 = null, // não nulo: p_mut cai até isto na última geração
    total_generations: usize = 0, // as gerações da rodada (para a curva e a queda de p_mut)
    unique_elite: bool = false,
    tabu: []const f64 = &.{}, // indivíduos que já falharam (linhas de n_genes)
    tabu_on: bool = false, // filho igual a um tabu ou a outro filho é mutado de novo
    tabu_tries: usize = 8, // tentativas de mutar de novo
    latin_start: bool = false, // a primeira geração por hipercubo latino
    islands: usize = 1, // subpopulações que evoluem separadas (modelo de ilhas); 1 = uma população só
    migration_every: usize = 5, // a cada tantas gerações o melhor de cada ilha vai para a seguinte (em anel)
    immigrants: f64 = 0, // fração de cada ilha que nasce sorteada, sem pais
    restart_after: usize = 0, // > 0: depois de tantas gerações sem melhorar, fica só a elite e o resto é sorteado
    stalled: usize = 0, // gerações sem melhorar até agora (quem chama conta)
};

/// a distância de dois indivíduos, gene a gene, em frações da faixa (lista: 1 se a opção é outra)
fn distance(cfg: *const GaCfg, first: []const f64, second: []const f64) f64 {
    var sum: f64 = 0;
    for (first, second, 0..) |a, b, j| {
        if (cfg.card[j] > 0) {
            sum += if (a == b) 0 else 1;
        } else {
            const span = cfg.hi[j] - cfg.lo[j];
            sum += if (span > 0) @abs(a - b) / span else 0;
        }
    }
    return sum;
}

/// a distância esperada entre dois indivíduos sorteados: 1/3 por gene real (uniforme), 1 − 1/k por gene de k opções
fn randomDistance(cfg: *const GaCfg, gene_count: usize) f64 {
    var sum: f64 = 0;
    for (0..gene_count) |j| {
        const options = cfg.card[j];
        sum += if (options > 0) 1 - 1 / @as(f64, @floatFromInt(@max(options, 1))) else 1.0 / 3.0;
    }
    return sum;
}

/// a diversidade da população: a distância média entre os pares dividida pela de uma população sorteada (≈ 1 logo
/// no começo, 0 quando todos são iguais)
pub fn diversity(cfg: *const GaCfg, genes: []const f64) f64 {
    const gene_count: usize = @intCast(cfg.n_genes);
    const pop_size: usize = @intCast(cfg.pop);
    if (pop_size < 2 or gene_count == 0) return 0;
    var sum: f64 = 0;
    for (0..pop_size) |a| for (a + 1..pop_size) |b| {
        sum += distance(cfg, genes[a * gene_count .. (a + 1) * gene_count], genes[b * gene_count .. (b + 1) * gene_count]);
    };
    const pairs: f64 = @floatFromInt(pop_size * (pop_size - 1) / 2);
    const reference = randomDistance(cfg, gene_count);
    return if (reference > 0) sum / pairs / reference else 0;
}

/// a primeira geração com as opções (hipercubo latino ou o sorteio de sempre)
pub fn initWith(cfg: *const GaCfg, options: Options, out: []f64) void {
    const gene_count: usize = @intCast(cfg.n_genes);
    const pop_size: usize = @intCast(cfg.pop);
    if (!options.latin_start or gene_count == 0) return init(cfg, out);
    const seed: u64 = @as(u64, @intCast(@max(cfg.seed, 0)));
    if (!sampling.lhs(gene_count, pop_size, 1, seed, out[0 .. pop_size * gene_count])) return init(cfg, out);
    for (0..pop_size) |i| for (0..gene_count) |j| {
        const unit = out[i * gene_count + j];
        const options_count = cfg.card[j];
        out[i * gene_count + j] = if (options_count > 0)
            @min(@floor(unit * @as(f64, @floatFromInt(options_count))), @as(f64, @floatFromInt(options_count - 1)))
        else
            cfg.lo[j] + unit * (cfg.hi[j] - cfg.lo[j]);
    };
}

/// a primeira geração, sorteada (`out`: pop × n_genes)
pub fn init(cfg: *const GaCfg, out: []f64) void {
    var prng = rng(cfg);
    const random = prng.random();
    const gene_count: usize = @intCast(cfg.n_genes);
    const pop_size: usize = @intCast(cfg.pop);
    for (0..pop_size) |i| {
        for (0..gene_count) |j| out[i * gene_count + j] = randomGene(cfg, random, j);
    }
}

fn better(fit: []const f64, first: usize, second: usize) bool {
    const fit_first = if (std.math.isNan(fit[first])) -std.math.inf(f64) else fit[first];
    const fit_second = if (std.math.isNan(fit[second])) -std.math.inf(f64) else fit[second];
    return fit_first > fit_second or (fit_first == fit_second and first < second); // empate: a ordem de antes, para ficar determinístico
}

/// a geração seguinte: `genes` (pop × n_genes) com a nota `fit` de cada um (NaN ou −inf: morreu) → `out`
pub fn next(cfg: *const GaCfg, genes: []const f64, fit: []const f64, out: []f64) void {
    nextWith(cfg, .{}, genes, fit, out);
}

/// o que a geração de agora usa de mutação (a diversidade mexe nos dois)
const Strength = struct { p_mut: f64, sigma: f64, eta: f64 };

fn strengthOf(cfg: *const GaCfg, options: Options, genes: []const f64) Strength {
    var strength: Strength = .{ .p_mut = cfg.p_mut, .sigma = cfg.sigma, .eta = options.polynomial_eta };
    const total: f64 = @floatFromInt(@max(options.total_generations, 1));
    const t = @as(f64, @floatFromInt(@max(cfg.generation, 0))) / total;
    if (options.p_mut_end) |last| {
        // a queda logarítmica do AeroGA: de p_mut em t = 0 até `last` em t = 1
        const fall = @log10(1 + 49 * std.math.clamp(t, 0, 1)) / @log10(50.0);
        strength.p_mut = cfg.p_mut + (last - cfg.p_mut) * fall;
    }
    if (options.diversity_curve != .off) {
        const expected = @max(options.diversity_curve.expected(t), options.diversity_floor);
        const measured = @max(diversity(cfg, genes), 1e-6);
        const factor = std.math.clamp(expected / measured, options.factor_min, options.factor_max);
        strength.sigma *= factor;
        strength.eta /= factor;
        strength.p_mut = @min(strength.p_mut * factor, 1);
    }
    return strength;
}

/// a geração seguinte com as opções (`Options{}` = `next`). Com ilhas, imigrantes ou recomeço, cada ilha faz a sua
/// geração sozinha (semente própria) e depois vêm a migração, os imigrantes e o recomeço (Whitley, Rana e Heckendorn,
/// "The island model genetic algorithm", 1999; Cobb e Grefenstette, "Genetic algorithms for tracking changing
/// environments", 1993, para os imigrantes; a conferir nos PDFs)
pub fn nextWith(cfg: *const GaCfg, options: Options, genes: []const f64, fit: []const f64, out: []f64) void {
    const pop_size: usize = @intCast(cfg.pop);
    const restarting = options.restart_after > 0 and options.stalled >= options.restart_after;
    const island_count = std.math.clamp(options.islands, 1, @max(pop_size / 4, 1));
    if (island_count == 1 and !(options.immigrants > 0) and !restarting) return nextIsland(cfg, options, genes, fit, out);
    const gene_count: usize = @intCast(cfg.n_genes);
    var prng = rng(cfg);
    const random = prng.random();
    const size = pop_size / island_count;
    var bests: [max_pop]usize = undefined;
    for (0..island_count) |k| {
        const first = k * size;
        const count = if (k + 1 == island_count) pop_size - first else size;
        var island = cfg.*;
        island.pop = @intCast(count);
        island.elite = @intCast(@min(@as(usize, @intCast(@max(cfg.elite, 0))), count -| 1));
        island.seed = cfg.seed +% @as(i32, @intCast(k)) *% 7919;
        nextIsland(&island, options, genes[first * gene_count .. (first + count) * gene_count], fit[first .. first + count], out[first * gene_count .. (first + count) * gene_count]);
        var best = first;
        for (first..first + count) |i| if (better(fit, i, best)) {
            best = i;
        };
        bests[k] = best;
        const elite: usize = @intCast(island.elite);
        // recomeço: só a elite fica, o resto é sorteado de novo
        // imigrantes: as últimas vagas da ilha nascem sorteadas
        const fresh = if (restarting) count - elite else @min(@as(usize, @intFromFloat(@round(options.immigrants * @as(f64, @floatFromInt(count))))), count - elite);
        for (first + count - fresh..first + count) |i| {
            for (0..gene_count) |j| out[i * gene_count + j] = randomGene(cfg, random, j);
        }
    }
    // migração em anel: o melhor da ilha k entra na última vaga da ilha k + 1
    const every = @max(options.migration_every, 1);
    if (island_count > 1 and @as(usize, @intCast(@max(cfg.generation, 0))) % every == 0) for (0..island_count) |k| {
        const target = (k + 1) % island_count;
        const last = if (target + 1 == island_count) pop_size - 1 else (target + 1) * size - 1;
        @memcpy(out[last * gene_count .. (last + 1) * gene_count], genes[bests[k] * gene_count .. (bests[k] + 1) * gene_count]);
    };
}

/// a geração seguinte de uma população só (uma ilha)
fn nextIsland(cfg: *const GaCfg, options: Options, genes: []const f64, fit: []const f64, out: []f64) void {
    var prng = rng(cfg);
    const random = prng.random();
    const gene_count: usize = @intCast(cfg.n_genes);
    const pop_size: usize = @intCast(cfg.pop);
    var order: [max_pop]usize = undefined;
    for (0..pop_size) |i| order[i] = i;
    for (1..pop_size) |i| { // inserção, do melhor para o pior
        var j = i;
        while (j > 0 and better(fit, order[j], order[j - 1])) : (j -= 1) std.mem.swap(usize, &order[j], &order[j - 1]);
    }
    const strength = strengthOf(cfg, options, genes);
    const elite_wanted: usize = @intCast(std.math.clamp(cfg.elite, 0, cfg.pop));
    var elite_count: usize = 0;
    for (0..pop_size) |rank| {
        if (elite_count == elite_wanted) break;
        const row = genes[order[rank] * gene_count .. (order[rank] + 1) * gene_count];
        if (options.unique_elite) {
            var repeated = false;
            for (0..elite_count) |k| repeated = repeated or distance(cfg, row, out[k * gene_count .. (k + 1) * gene_count]) == 0;
            if (repeated) continue;
        } else if (rank != elite_count) break;
        @memcpy(out[elite_count * gene_count .. (elite_count + 1) * gene_count], row);
        elite_count += 1;
    }
    const total: f64 = @floatFromInt(pop_size * (pop_size + 1) / 2);
    var i = elite_count;
    while (i < pop_size) : (i += 1) {
        const parent_a = order[pickParent(random, options, fit, &order, pop_size, total)];
        const parent_b = order[pickParent(random, options, fit, &order, pop_size, total)];
        const child = out[i * gene_count .. (i + 1) * gene_count];
        cross(cfg, options, random, genes[parent_a * gene_count .. (parent_a + 1) * gene_count], genes[parent_b * gene_count .. (parent_b + 1) * gene_count], child);
        for (child, 0..) |*gene, j| {
            if (random.float(f64) < strength.p_mut) gene.* = mutate(cfg, options, strength, random, j, gene.*);
        }
        if (options.tabu_on) {
            var tries: usize = 0;
            while (tries < options.tabu_tries and isTabu(cfg, options, out[0 .. i * gene_count], child)) : (tries += 1) {
                for (child, 0..) |*gene, j| {
                    if (random.float(f64) < @max(strength.p_mut, 1 / @as(f64, @floatFromInt(gene_count)))) gene.* = mutate(cfg, options, strength, random, j, gene.*);
                }
            }
        }
    }
}

/// o filho é igual a um que já falhou ou a um que já está na geração nova
fn isTabu(cfg: *const GaCfg, options: Options, made: []const f64, child: []const f64) bool {
    const gene_count = child.len;
    var row: usize = 0;
    while ((row + 1) * gene_count <= made.len) : (row += 1) if (distance(cfg, made[row * gene_count .. (row + 1) * gene_count], child) == 0) return true;
    row = 0;
    while ((row + 1) * gene_count <= options.tabu.len) : (row += 1) if (distance(cfg, options.tabu[row * gene_count .. (row + 1) * gene_count], child) == 0) return true;
    return false;
}

/// um pai pela seleção escolhida (devolve a posição na ordem, 0 = o melhor)
fn pickParent(random: std.Random, options: Options, fit: []const f64, order: []const usize, pop_size: usize, total: f64) usize {
    switch (options.selection) {
        .rank => return pick(random, pop_size, total),
        .tournament => {
            // o melhor de k sorteados: na ordem, o de menor posição
            var best = random.uintLessThan(usize, pop_size);
            for (1..@max(options.tournament_size, 1)) |_| best = @min(best, random.uintLessThan(usize, pop_size));
            return best;
        },
        .roulette => {
            // peso = nota menos a pior nota viva (quem morreu não entra)
            var worst = std.math.inf(f64);
            for (order[0..pop_size]) |k| if (std.math.isFinite(fit[k])) {
                worst = @min(worst, fit[k]);
            };
            var weights_sum: f64 = 0;
            for (order[0..pop_size]) |k| weights_sum += if (std.math.isFinite(fit[k])) fit[k] - worst + 1e-12 else 0;
            if (!(weights_sum > 0)) return pick(random, pop_size, total);
            var draw = random.float(f64) * weights_sum;
            for (order[0..pop_size], 0..) |k, position| {
                draw -= if (std.math.isFinite(fit[k])) fit[k] - worst + 1e-12 else 0;
                if (draw < 0) return position;
            }
            return pop_size - 1;
        },
    }
}

/// o filho de dois pais pelo cruzamento escolhido
fn cross(cfg: *const GaCfg, options: Options, random: std.Random, parent_a: []const f64, parent_b: []const f64, child: []f64) void {
    const gene_count = child.len;
    switch (options.crossover) {
        .one_point => {
            const cut = if (gene_count > 1 and random.float(f64) < cfg.p_cross) 1 + random.uintLessThan(usize, gene_count - 1) else gene_count;
            for (child, 0..) |*gene, j| gene.* = if (j < cut) parent_a[j] else parent_b[j];
        },
        .two_point => {
            var first = gene_count;
            var second = gene_count;
            if (gene_count > 1 and random.float(f64) < cfg.p_cross) {
                first = random.uintLessThan(usize, gene_count);
                second = random.uintLessThan(usize, gene_count);
                if (first > second) std.mem.swap(usize, &first, &second);
            }
            for (child, 0..) |*gene, j| gene.* = if (j >= first and j < second) parent_b[j] else parent_a[j];
        },
        .sbx => {
            const crossing = random.float(f64) < cfg.p_cross;
            for (child, 0..) |*gene, j| {
                if (!crossing or cfg.card[j] > 0) {
                    // lista: o gene vem de um dos pais
                    gene.* = if (crossing and random.boolean()) parent_b[j] else parent_a[j];
                    continue;
                }
                // β de Deb e Agrawal: u sorteado por gene, β = (2u)^(1/(η+1)) ou (1/(2(1−u)))^(1/(η+1))
                const u = random.float(f64);
                const exponent = 1 / (options.sbx_eta + 1);
                const beta = if (u <= 0.5) std.math.pow(f64, 2 * u, exponent) else std.math.pow(f64, 1 / (2 * (1 - u)), exponent);
                const mean = 0.5 * (parent_a[j] + parent_b[j]);
                const half = 0.5 * beta * (parent_a[j] - parent_b[j]);
                gene.* = std.math.clamp(if (random.boolean()) mean + half else mean - half, cfg.lo[j], cfg.hi[j]);
            }
        },
    }
}

/// um gene mutado: a lista vira outra opção; o real anda pela mutação escolhida (ou vai à borda)
fn mutate(cfg: *const GaCfg, options: Options, strength: Strength, random: std.Random, j: usize, gene: f64) f64 {
    const options_count = cfg.card[j];
    if (options_count > 1) {
        const now: u32 = @intFromFloat(gene);
        const other = random.uintLessThan(u32, @intCast(options_count - 1));
        return @floatFromInt(if (other >= now) other + 1 else other);
    }
    if (options_count != 0) return gene;
    const low = cfg.lo[j];
    const high = cfg.hi[j];
    if (options.edge_probability > 0 and random.float(f64) < options.edge_probability) return if (random.boolean()) low else high;
    switch (options.mutation) {
        .gaussian => return std.math.clamp(gene + random.floatNorm(f64) * strength.sigma * (high - low), low, high),
        .polynomial => {
            // Deb e Goyal: δ = (2u)^(1/(η+1)) − 1 para u < 0,5, senão 1 − (2(1−u))^(1/(η+1)); o passo é δ (hi − lo)
            const span = high - low;
            if (!(span > 0)) return gene;
            const u = random.float(f64);
            const exponent = 1 / (@max(strength.eta, 0) + 1);
            const delta = if (u < 0.5) std.math.pow(f64, 2 * u, exponent) - 1 else 1 - std.math.pow(f64, 2 * (1 - u), exponent);
            return std.math.clamp(gene + delta * span, low, high);
        },
    }
}

/// posição sorteada com peso pop_size − posição (0 = o melhor)
fn pick(random: std.Random, pop_size: usize, total: f64) usize {
    var draw = random.float(f64) * total;
    for (0..pop_size) |i| {
        draw -= @floatFromInt(pop_size - i);
        if (draw < 0) return i;
    }
    return pop_size - 1;
}

// ------------------------------------------------------------------ testes
test "a geração sai dentro das opções e dos limites, e a elite passa igual" {
    var cfg = GaCfg{ .n_genes = 3, .pop = 8, .elite = 2 };
    cfg.card[0] = 5;
    cfg.card[1] = 2;
    cfg.lo[2] = -1;
    cfg.hi[2] = 3;
    var genes: [24]f64 = undefined;
    init(&cfg, &genes);
    var fit: [8]f64 = undefined;
    for (0..8) |i| fit[i] = genes[i * 3] + genes[i * 3 + 2]; // a melhor é a de maior opção 0 e maior real
    fit[5] = std.math.nan(f64); // morreu
    var out: [24]f64 = undefined;
    next(&cfg, &genes, &fit, &out);
    var best: usize = 0;
    for (0..8) |i| if (i != 5 and fit[i] > fit[best]) {
        best = i;
    };
    try std.testing.expectEqualSlices(f64, genes[best * 3 .. best * 3 + 3], out[0..3]);
    for (0..8) |i| {
        try std.testing.expect(out[i * 3] >= 0 and out[i * 3] < 5 and @round(out[i * 3]) == out[i * 3]);
        try std.testing.expect(out[i * 3 + 1] == 0 or out[i * 3 + 1] == 1);
        try std.testing.expect(out[i * 3 + 2] >= -1 and out[i * 3 + 2] <= 3);
    }
    var again: [24]f64 = undefined; // determinística
    next(&cfg, &genes, &fit, &again);
    try std.testing.expectEqualSlices(f64, &out, &again);
}

test "as gerações acham o máximo de um problema discreto grande" {
    // 8 genes de 6 opções (1,7 milhão de combinações): a nota é quantos genes acertam o alvo
    const target = [8]f64{ 3, 1, 4, 1, 5, 2, 0, 5 };
    var cfg = GaCfg{ .n_genes = 8, .pop = 40, .elite = 2, .p_mut = 0.1 };
    for (0..8) |j| cfg.card[j] = 6;
    var genes: [320]f64 = undefined;
    var out: [320]f64 = undefined;
    var fit: [40]f64 = undefined;
    init(&cfg, &genes);
    var best: f64 = 0;
    for (0..60) |gen| {
        for (0..40) |i| {
            var hits: f64 = 0;
            for (0..8) |j| hits += if (genes[i * 8 + j] == target[j]) 1 else 0;
            fit[i] = hits;
            best = @max(best, hits);
        }
        cfg.generation = @intCast(gen + 1);
        next(&cfg, &genes, &fit, &out);
        genes = out;
    }
    try std.testing.expectEqual(@as(f64, 8), best); // 60 × 40 = 2400 avaliações, 0,14 % do espaço
}

// ------------------------------------------------------------------ comparação em funções de teste
/// os problemas de teste: o máximo de cada um é 0
const Benchmark = enum {
    rastrigin, // muitos mínimos locais (Rastrigin), o ótimo no meio da faixa
    edge, // o ótimo encostado nos limites (como envergadura no máximo do regulamento)
    mixed_dead, // 3 listas + 4 reais, metade do espaço "não fecha" (NaN), como os aviões que não decolam

    fn configure(benchmark: Benchmark, cfg: *GaCfg) void {
        cfg.n_genes = if (benchmark == .mixed_dead) 7 else 6;
        for (0..@intCast(cfg.n_genes)) |j| {
            cfg.card[j] = 0;
            cfg.lo[j] = -5.12;
            cfg.hi[j] = 5.12;
        }
        if (benchmark == .mixed_dead) for (0..3) |j| {
            cfg.card[j] = 5;
        };
    }

    fn score(benchmark: Benchmark, x: []const f64) f64 {
        switch (benchmark) {
            .rastrigin => {
                var sum: f64 = 0;
                for (x) |value| sum += value * value - 10 * @cos(2 * std.math.pi * value) + 10;
                return -sum;
            },
            .edge => {
                // cresce com x até o limite de cima, com ondulação: o melhor é tudo em 5,12
                var sum: f64 = 0;
                for (x) |value| sum += (5.12 - value) + 0.5 * (1 - @cos(3 * value));
                return -sum;
            },
            .mixed_dead => {
                var sum: f64 = 0;
                for (x[0..3]) |option| sum += @abs(option - 3); // a opção boa é a 3
                var reals: f64 = 0;
                for (x[3..]) |value| reals += value;
                if (reals < 0) return std.math.nan(f64); // metade do espaço morre
                for (x[3..]) |value| sum += (value - 2) * (value - 2);
                return -sum;
            },
        }
    }
};

/// a melhor nota depois de `generations` gerações de `pop`, com a semente `seed`
fn bestAfter(benchmark: Benchmark, options: Options, base: GaCfg, generations: usize, seed: i32) f64 {
    var cfg = base;
    cfg.seed = seed;
    benchmark.configure(&cfg);
    const gene_count: usize = @intCast(cfg.n_genes);
    const pop_size: usize = @intCast(cfg.pop);
    var genes: [max_pop * max_genes]f64 = undefined;
    var out: [max_pop * max_genes]f64 = undefined;
    var fit: [max_pop]f64 = undefined;
    var failed: [64 * 16 * max_genes]f64 = undefined;
    var failed_rows: usize = 0;
    initWith(&cfg, options, genes[0 .. pop_size * gene_count]);
    var best = -std.math.inf(f64);
    var stalled: usize = 0;
    for (0..generations) |generation| {
        const before = best;
        for (0..pop_size) |i| {
            const row = genes[i * gene_count .. (i + 1) * gene_count];
            fit[i] = benchmark.score(row);
            if (!std.math.isNan(fit[i])) best = @max(best, fit[i]) else if ((failed_rows + 1) * gene_count <= failed.len) {
                @memcpy(failed[failed_rows * gene_count .. (failed_rows + 1) * gene_count], row);
                failed_rows += 1;
            }
        }
        cfg.generation = @intCast(generation + 1);
        var with = options;
        with.total_generations = generations;
        if (options.tabu_on) with.tabu = failed[0 .. failed_rows * gene_count];
        stalled = if (best > before) 0 else stalled + 1;
        with.stalled = stalled;
        if (options.restart_after > 0 and stalled >= options.restart_after) stalled = 0;
        nextWith(&cfg, with, genes[0 .. pop_size * gene_count], fit[0..pop_size], out[0 .. pop_size * gene_count]);
        @memcpy(genes[0 .. pop_size * gene_count], out[0 .. pop_size * gene_count]);
    }
    return best;
}

/// a configuração especializada (a padrão do aeroopt, com p_mut = `specialized_p_mut`): torneio, SBX, polinomial com
/// borda, mutação guiada pela diversidade (curva reta), p_mut que cai, elite sem repetidos, tabu e hipercubo latino.
/// Escolhida no teste de comparação abaixo, entre as combinações das opções
pub const specialized_p_mut = 0.25;
pub const specialized: Options = .{
    .selection = .tournament,
    .crossover = .sbx,
    .mutation = .polynomial,
    .edge_probability = 0.1,
    .diversity_curve = .linear,
    .p_mut_end = 0.05,
    .unique_elite = true,
    .tabu_on = true,
    .latin_start = true,
};

test "comparação: a configuração especializada acha mais que o GA de sempre nas três funções de teste" {
    // 16 aviões × 20 gerações (a rodada típica do aeroopt), média da melhor nota em 60 sementes (o máximo é 0):
    //   rastrigin    sempre −16,16   especializada −10,85
    //   borda        sempre  −6,34   especializada  −5,18
    //   lista+morte  sempre  −0,71   especializada  −0,35
    // (as outras combinações testadas, cada opção sozinha, curva sigmoide e η = 10, ficaram entre as duas)
    const seeds = 60;
    const expected = [_][2]f64{ .{ -16.159, -10.853 }, .{ -6.344, -5.176 }, .{ -0.706, -0.345 } };
    for (std.enums.values(Benchmark), expected) |benchmark, numbers| {
        var usual: f64 = 0;
        var special: f64 = 0;
        for (0..seeds) |seed| {
            usual += bestAfter(benchmark, .{}, .{ .pop = 16, .elite = 2 }, 20, @intCast(seed + 1));
            special += bestAfter(benchmark, specialized, .{ .pop = 16, .elite = 2, .p_mut = specialized_p_mut }, 20, @intCast(seed + 1));
        }
        try std.testing.expectApproxEqAbs(numbers[0], usual / seeds, 1e-3);
        try std.testing.expectApproxEqAbs(numbers[1], special / seeds, 1e-3);
        try std.testing.expect(special > usual);
    }
}

test "a diversidade é 1 numa população sorteada e 0 com todos iguais" {
    var cfg = GaCfg{ .n_genes = 4, .pop = 200 };
    cfg.card[0] = 3;
    var genes: [800]f64 = undefined;
    init(&cfg, &genes);
    try std.testing.expectApproxEqAbs(@as(f64, 1), diversity(&cfg, &genes), 0.05);
    for (1..200) |i| @memcpy(genes[i * 4 .. i * 4 + 4], genes[0..4]);
    try std.testing.expectEqual(@as(f64, 0), diversity(&cfg, &genes));
}

test "sair do vale: ilhas, imigrantes e recomeço contra a especializada" {
    // 32 aviões × 80 gerações, média da melhor nota em 60 sementes na rastrigin (o máximo é 0). Nas funções de teste
    // a especializada já não fica presa (a mutação guiada pela diversidade faz esse papel), e dividir a população
    // custa avaliações: por isso as três ficam desligadas no padrão e são opções do bloco Busca.
    //   especializada −0,678   2 ilhas −0,998   10 % imigrantes −1,135   recomeço em 6 −0,802   as três −1,439
    const seeds = 60;
    var variants: [5]Options = @splat(specialized);
    variants[1].islands = 2;
    variants[2].immigrants = 0.1;
    variants[3].restart_after = 6;
    variants[4].islands = 2;
    variants[4].immigrants = 0.1;
    variants[4].restart_after = 6;
    const expected = [_]f64{ -0.678, -0.998, -1.135, -0.802, -1.439 };
    for (variants, expected) |options, number| {
        var sum: f64 = 0;
        for (0..seeds) |seed| sum += bestAfter(.rastrigin, options, .{ .pop = 32, .elite = 2, .p_mut = specialized_p_mut }, 80, @intCast(seed + 1));
        try std.testing.expectApproxEqAbs(number, sum / seeds, 1e-3);
    }
}
