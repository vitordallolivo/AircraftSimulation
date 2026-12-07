//! Otimizar qualquer coisa: o mesmo laço de busca para quem tem uma conta que dá uma nota a um ponto de [0, 1]^n e
//! quer o ponto de maior nota. Quem chama não escreve laço nenhum: passa a conta (qualquer valor com
//! `fn score(self, point: []const f64) f64`, maior é melhor, NaN é o pior), o ponto de partida e quantas
//! avaliações pode gastar, e recebe o melhor ponto. Serve para uma parte do avião dentro de cada candidato do aeroopt
//! (a cauda, a hélice), para um ajuste numa análise ou para qualquer outra conta.
//!
//! Os métodos são os do núcleo, sem cópia: a evolução estratégica com adaptação da covariância (CMA-ES, `cmaes.zig`),
//! a evolução diferencial (`de.zig`) e o algoritmo genético (`ga.zig`, com a partida como primeiro indivíduo); e a
//! busca por coordenadas, que anda um passo em cada eixo, nos dois sentidos, fica com o primeiro que melhora e, sem
//! melhora em nenhum, corta o passo à metade (Hooke e Jeeves, "Direct search solution of numerical and statistical
//! problems", J. ACM 8, 1961, a parte exploratória; a conferir no PDF). O ponto de partida é sempre avaliado, então a
//! resposta nunca é pior que ele. Com `good_enough`, a busca para no primeiro ponto que chega nessa nota (achar um
//! avião que voa, sem gastar o resto).
//! Sem alocação: o estado fica na pilha de quem chama (até `max_dims` variáveis e `max_population` por geração).
const std = @import("std");
const cmaes = @import("cmaes.zig");
const differential = @import("de.zig");
const genetic = @import("ga.zig");

pub const max_dims = @min(cmaes.max_n, differential.max_n);
pub const max_population = @min(cmaes.max_lambda, differential.max_np);

/// o método da busca
pub const Method = enum {
    cma_es, // evolução estratégica com adaptação da covariância (boa para variáveis contínuas acopladas)
    differential, // evolução diferencial (mais robusta quando a nota tem degraus)
    genetic, // algoritmo genético (posição, um ponto de corte, mutação gaussiana, elite)
    coordinates, // um eixo por vez, o passo cai à metade (barata, boa perto da partida)
};

/// quanto a busca pode gastar e como ela sorteia
pub const Settings = struct {
    method: Method = .cma_es,
    population: usize = 6, // pontos por geração
    generations: usize = 3,
    seed: u64 = 1, // a mesma semente repete a busca
    good_enough: ?f64 = null, // para no primeiro ponto com nota maior ou igual a esta
};

/// o que a busca achou
pub const Found = struct {
    score: f64, // a nota do melhor ponto (NaN: nenhum ponto deu nota)
    evaluations: usize, // quantas vezes a conta foi chamada

    fn done(found: Found, settings: Settings) bool {
        const target = settings.good_enough orelse return false;
        return !std.math.isNan(found.score) and found.score >= target;
    }
};

/// o melhor ponto de `objective` em [0, 1]^dims a partir de `start` (fica em `best_point`); gasta no máximo
/// 1 + `population` × `generations` avaliações
pub fn maximize(objective: anytype, start: []const f64, settings: Settings, best_point: []f64) Found {
    const dims = @min(start.len, max_dims);
    const population = std.math.clamp(settings.population, 4, max_population);
    var found: Found = .{ .score = std.math.nan(f64), .evaluations = 0 };
    var origin: [max_dims]f64 = undefined;
    for (start[0..dims], origin[0..dims]) |value, *clamped| clamped.* = std.math.clamp(value, 0, 1);
    @memcpy(best_point[0..dims], origin[0..dims]);
    if (dims == 0) return found;
    found.score = objective.score(origin[0..dims]);
    found.evaluations = 1;
    if (found.done(settings)) return found;
    const budget = 1 + population * settings.generations; // as avaliações que a busca pode gastar

    var points: [max_population * max_dims]f64 = undefined;
    var scores: [max_population]f64 = undefined;
    const Keep = struct {
        /// avalia `count` pontos (cada um levado para dentro da caixa) e guarda o melhor
        fn batch(goal: anytype, at: []f64, count: usize, size: usize, out: []f64, best: []f64, so_far: *Found, wanted: Settings) void {
            @memset(out[0..count], std.math.nan(f64));
            for (0..count) |k| {
                if (so_far.done(wanted)) return; // já achou o que procurava: o resto fica sem nota
                const point = at[k * size ..][0..size];
                for (point) |*value| value.* = std.math.clamp(value.*, 0, 1);
                out[k] = goal.score(point);
                so_far.evaluations += 1;
                const worse = std.math.isNan(out[k]) or (!std.math.isNan(so_far.score) and out[k] <= so_far.score);
                if (!worse) {
                    so_far.score = out[k];
                    @memcpy(best[0..size], point);
                }
            }
        }
    };
    switch (settings.method) {
        .cma_es => {
            var state: cmaes.CmaState = undefined;
            cmaes.init(&state, dims, origin[0..dims], 0.2, @intCast(population), @intCast(settings.seed % std.math.maxInt(i32)));
            const count: usize = @intCast(state.lambda);
            for (0..settings.generations) |_| {
                if (found.done(settings)) break;
                cmaes.ask(&state, points[0 .. count * dims]);
                Keep.batch(objective, points[0 .. count * dims], count, dims, scores[0..count], best_point, &found, settings);
                cmaes.tell(&state, points[0 .. count * dims], scores[0..count]);
            }
        },
        .differential => {
            var trials: [max_population * max_dims]f64 = undefined;
            var trial_scores: [max_population]f64 = undefined;
            if (!differential.initPop(dims, population, origin[0..dims], settings.seed, points[0 .. population * dims])) return found;
            // a primeira linha é a partida, que já tem nota
            scores[0] = found.score;
            Keep.batch(objective, points[dims .. population * dims], population - 1, dims, scores[1..population], best_point, &found, settings);
            for (1..settings.generations) |generation| {
                if (found.done(settings)) break;
                if (!differential.trialsWith(dims, population, points[0 .. population * dims], scores[0..population], .{}, settings.seed, generation, trials[0 .. population * dims])) break;
                Keep.batch(objective, trials[0 .. population * dims], population, dims, trial_scores[0..population], best_point, &found, settings);
                _ = differential.select(dims, population, points[0 .. population * dims], scores[0..population], trials[0 .. population * dims], trial_scores[0..population]);
            }
        },
        .genetic => {
            var config: genetic.GaCfg = .{ .n_genes = @intCast(dims), .pop = @intCast(population), .seed = @intCast(settings.seed % std.math.maxInt(i32)) };
            var children: [max_population * max_dims]f64 = undefined;
            genetic.init(&config, points[0 .. population * dims]);
            @memcpy(points[0..dims], origin[0..dims]); // o primeiro indivíduo é a partida (já tem nota)
            scores[0] = found.score;
            var first: usize = 1;
            for (0..settings.generations) |generation| {
                if (found.done(settings)) break;
                Keep.batch(objective, points[first * dims .. population * dims], population - first, dims, scores[first..population], best_point, &found, settings);
                first = 0;
                config.generation = @intCast(generation + 1);
                genetic.next(&config, points[0 .. population * dims], scores[0..population], children[0 .. population * dims]);
                @memcpy(points[0 .. population * dims], children[0 .. population * dims]);
            }
        },
        .coordinates => {
            var here: [max_dims]f64 = undefined;
            @memcpy(here[0..dims], origin[0..dims]);
            var step: f64 = 0.25;
            var trial: [max_dims]f64 = undefined;
            var trial_score: [1]f64 = undefined;
            while (found.evaluations < budget and step > 1e-3 and !found.done(settings)) {
                var moved = false;
                axes: for (0..dims) |axis| for ([_]f64{ 1, -1 }) |sign| {
                    if (found.evaluations >= budget) break :axes;
                    @memcpy(trial[0..dims], here[0..dims]);
                    trial[axis] = std.math.clamp(here[axis] + sign * step, 0, 1);
                    if (trial[axis] == here[axis]) continue;
                    const before = found.score;
                    Keep.batch(objective, trial[0..dims], 1, dims, &trial_score, best_point, &found, settings);
                    if (found.score != before and !std.math.isNan(found.score)) { // melhorou: anda para lá
                        @memcpy(here[0..dims], trial[0..dims]);
                        moved = true;
                        break :axes;
                    }
                };
                if (!moved) step *= 0.5;
            }
        },
    }
    return found;
}

// ------------------------------------------------------------------ testes

const Bowl = struct {
    calls: usize = 0,
    /// máximo 0 em (0,7; 0,3; 0,5)
    fn score(bowl: *Bowl, point: []const f64) f64 {
        bowl.calls += 1;
        const peak = [_]f64{ 0.7, 0.3, 0.5 };
        var total: f64 = 0;
        for (point, peak[0..point.len]) |value, top| total -= (value - top) * (value - top);
        return total;
    }
};

test "os métodos chegam perto do máximo e nunca pioram a partida" {
    for ([_]Method{ .cma_es, .differential, .genetic, .coordinates }) |method| {
        var bowl: Bowl = .{};
        var best: [3]f64 = undefined;
        const start = [_]f64{ 0.1, 0.9, 0.5 };
        const found = maximize(&bowl, &start, .{ .method = method, .population = 8, .generations = 25, .seed = 7 }, &best);
        try std.testing.expectEqual(bowl.calls, found.evaluations);
        try std.testing.expect(found.evaluations <= 1 + 8 * 25);
        try std.testing.expect(found.score > -0.01); // a partida dá −0,72
        try std.testing.expectApproxEqAbs(@as(f64, 0.7), best[0], 0.1);
    }
}

test "sem orçamento a resposta é a partida (levada para dentro da caixa)" {
    var bowl: Bowl = .{};
    var best: [3]f64 = undefined;
    const found = maximize(&bowl, &[_]f64{ 1.4, 0.3, 0.5 }, .{ .generations = 0 }, &best);
    try std.testing.expectEqual(@as(usize, 1), found.evaluations);
    try std.testing.expectEqual(@as(f64, 1), best[0]);
    try std.testing.expectApproxEqAbs(@as(f64, -0.09), found.score, 1e-12);
}

test "com good_enough a busca para no primeiro ponto bom" {
    var bowl: Bowl = .{};
    var best: [3]f64 = undefined;
    const found = maximize(&bowl, &[_]f64{ 0.1, 0.9, 0.5 }, .{ .method = .differential, .population = 8, .generations = 25, .good_enough = -0.2 }, &best);
    try std.testing.expect(found.score >= -0.2);
    try std.testing.expect(found.evaluations < 1 + 8 * 25);
    try std.testing.expectEqual(bowl.calls, found.evaluations);
}
