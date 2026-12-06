//! Otimizar qualquer coisa: o mesmo laço de busca para quem tem uma conta que dá uma nota a um ponto de [0, 1]^n e
//! quer o ponto de maior nota. Quem chama não escreve laço nenhum: passa a conta (qualquer valor com
//! `fn score(self, point: []const f64) f64`, maior é melhor, NaN é o pior), o ponto de partida e quantas
//! avaliações pode gastar, e recebe o melhor ponto. Serve para uma parte do avião dentro de cada candidato do aeroopt
//! (a cauda, a hélice), para um ajuste numa análise ou para qualquer outra conta.
//!
//! Os métodos são os do núcleo, sem cópia: a evolução estratégica com adaptação da covariância (CMA-ES, `cmaes.zig`)
//! e a evolução diferencial (`de.zig`). O ponto de partida é sempre avaliado, então a resposta nunca é pior que ele.
//! Sem alocação: o estado fica na pilha de quem chama (até `max_dims` variáveis e `max_population` por geração).
const std = @import("std");
const cmaes = @import("cmaes.zig");
const differential = @import("de.zig");

pub const max_dims = @min(cmaes.max_n, differential.max_n);
pub const max_population = @min(cmaes.max_lambda, differential.max_np);

/// o método da busca
pub const Method = enum {
    cma_es, // evolução estratégica com adaptação da covariância (boa para variáveis contínuas acopladas)
    differential, // evolução diferencial (mais robusta quando a nota tem degraus)
};

/// quanto a busca pode gastar e como ela sorteia
pub const Settings = struct {
    method: Method = .cma_es,
    population: usize = 6, // pontos por geração
    generations: usize = 3,
    seed: u64 = 1, // a mesma semente repete a busca
};

/// o que a busca achou
pub const Found = struct {
    score: f64, // a nota do melhor ponto (NaN: nenhum ponto deu nota)
    evaluations: usize, // quantas vezes a conta foi chamada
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

    var points: [max_population * max_dims]f64 = undefined;
    var scores: [max_population]f64 = undefined;
    const Keep = struct {
        /// avalia `count` pontos (cada um levado para dentro da caixa) e guarda o melhor
        fn batch(goal: anytype, at: []f64, count: usize, size: usize, out: []f64, best: []f64, so_far: *Found) void {
            for (0..count) |k| {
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
                cmaes.ask(&state, points[0 .. count * dims]);
                Keep.batch(objective, points[0 .. count * dims], count, dims, scores[0..count], best_point, &found);
                cmaes.tell(&state, points[0 .. count * dims], scores[0..count]);
            }
        },
        .differential => {
            var trials: [max_population * max_dims]f64 = undefined;
            var trial_scores: [max_population]f64 = undefined;
            if (!differential.initPop(dims, population, origin[0..dims], settings.seed, points[0 .. population * dims])) return found;
            // a primeira linha é a partida, que já tem nota
            scores[0] = found.score;
            Keep.batch(objective, points[dims .. population * dims], population - 1, dims, scores[1..population], best_point, &found);
            for (1..settings.generations) |generation| {
                if (!differential.trialsWith(dims, population, points[0 .. population * dims], scores[0..population], .{}, settings.seed, generation, trials[0 .. population * dims])) break;
                Keep.batch(objective, trials[0 .. population * dims], population, dims, trial_scores[0..population], best_point, &found);
                _ = differential.select(dims, population, points[0 .. population * dims], scores[0..population], trials[0 .. population * dims], trial_scores[0..population]);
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

test "os dois métodos chegam perto do máximo e nunca pioram a partida" {
    for ([_]Method{ .cma_es, .differential }) |method| {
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
