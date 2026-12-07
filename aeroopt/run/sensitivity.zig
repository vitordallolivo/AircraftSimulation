//! A sensibilidade de um avião da rodada: o quanto a nota muda quando uma variável contínua livre sai do lugar.
//!
//! O otimizador entrega um ponto, mas não diz se ele está no alto de um morro largo ou na beira de um precipício. Um
//! avião cuja nota cai pela metade com um centímetro a menos de envergadura é arriscado de construir, e uma variável
//! que quase não mexe na nota pode ser escolhida pelo que for mais fácil na oficina.
//!
//! A análise é de um avião só e fica dentro do problema: só as contínuas livres se mexem (as listas e as inteiras
//! ficam como estão), cada uma dentro dos limites e no passo do campo, e um ponto só conta se fecha do mesmo jeito que
//! o avião (voo válido ou não). Com as contínuas normalizadas uₖ = (xₖ − xₘᵢₙ)/(xₘₐₓ − xₘᵢₙ), há três métodos:
//!
//! - **modelo local** (o padrão): em cada eixo, um modelo N(uₖ) ≈ N₀ + gₖ(uₖ − u₀ₖ) + ½ cₖ (uₖ − u₀ₖ)² passa pelos
//!   pontos que só mexem nessa variável, com peso maior para os de perto (`core.optim.localfit`, raio 2h). Os aviões
//!   da rodada com as mesmas escolhas entram quando caem num eixo; o eixo que a rodada não abriu (dois pontos nele a
//!   até h) ganha pontos novos, em u₀ ± h e depois u₀ ± h/2 se um lado não fecha. O algoritmo genético mexe em todas
//!   as variáveis de uma vez, então um modelo com todas juntas misturaria os efeitos: por isso um eixo por vez.
//! - **um por vez**: o mesmo modelo só com os pontos novos nos eixos (u₀ ± h), sem a rodada; custa 2k pontos.
//! - **Morris**: os efeitos elementares em r trajetórias na caixa u₀ ± h (`core.optim.sensmethods`), que acusam
//!   curvatura e interação numa região; custa r(k + 1) pontos.
//!
//! Os três terminam igual: a inclinação e a curvatura dão a nota em x₀ ∓ h, a nota perdida com a tolerância de
//! fabricação e a dispersão da nota (`sensmethods.tolerance`), e a elasticidade (x/N)·∂N/∂x, que deixa comparar
//! variáveis de unidades diferentes.
const std = @import("std");
const core = @import("aerosim");
const inputs = @import("../problem/inputs.zig");
const problem_mod = @import("../problem/problem.zig");
const run_mod = @import("run.zig");

const localfit = core.optim.localfit;
const sensmethods = core.optim.sensmethods;
const Value = std.json.Value;

pub const max_variables = 16;
pub const curve_points = 21;
pub const max_axis_points = 8;
pub const why_length = 80;
// o raio do peso do modelo é 2h: mais longe que isso o ponto não conta. Os aviões da rodada mexem em todas as
// variáveis de uma vez (o algoritmo genético não anda por eixos), então só os de perto ajudam o modelo
const radius_steps = 2.0;
const same = 1e-4; // dois valores de u mais perto que isso são o mesmo

pub const Method = enum {
    local,
    eixos,
    morris,

    /// o nome que a tela mostra
    pub fn label(method: Method) []const u8 {
        return switch (method) {
            .local => "modelo local",
            .eixos => "um por vez",
            .morris => "Morris",
        };
    }
};

/// o que a sensibilidade roda (o menu Configuração; vai no .opt.json em params["sensibilidade"])
pub const Settings = struct {
    on: bool = true,
    method: Method = .local,
    step: f64 = 0.10, // h, em fração da faixa
    tolerance: f64 = 0.01, // a tolerância de fabricação, em fração do valor
    trajectories: usize = 6, // Morris: r
    levels: usize = 4, // Morris: níveis da grade (par)
    seed: u64 = 1,

    /// lê params["sensibilidade"] do problema (o que faltar fica no padrão)
    pub fn fromProblem(problem: *const problem_mod.Problem) Settings {
        var settings: Settings = .{};
        const section = problem.param("sensibilidade") orelse return settings;
        if (section != .object) return settings;
        if (section.object.get("ligada")) |value| if (value == .bool) {
            settings.on = value.bool;
        };
        if (section.object.get("método")) |value| if (value == .string) {
            settings.method = std.meta.stringToEnum(Method, value.string) orelse .local;
        };
        settings.step = std.math.clamp(number(section, "passo", settings.step), 0.01, 0.5);
        settings.tolerance = std.math.clamp(number(section, "tolerância", settings.tolerance), 0, 0.5);
        settings.trajectories = @intFromFloat(std.math.clamp(number(section, "trajetórias", 6), 1, sensmethods.max_r));
        const levels: usize = @intFromFloat(std.math.clamp(number(section, "níveis", 4), 2, 20));
        settings.levels = levels + levels % 2;
        settings.seed = @intFromFloat(std.math.clamp(number(section, "semente", 1), 0, 1e9));
        return settings;
    }
};

fn number(object: Value, name: []const u8, default: f64) f64 {
    const value = object.object.get(name) orelse return default;
    return switch (value) {
        .float => |x| x,
        .integer => |x| @floatFromInt(x),
        else => default,
    };
}

/// uma variável: o que o modelo diz dela
pub const Row = struct {
    gene: usize = 0, // o gene da rodada
    x0: f64 = 0,
    lower: f64 = 0,
    upper: f64 = 0,
    slope: f64 = std.math.nan(f64), // ∂N/∂x
    curvature: f64 = std.math.nan(f64), // ∂²N/∂x² (só com o modelo quadrático)
    mustar: f64 = std.math.nan(f64), // Morris: a média do módulo dos efeitos, por unidade de x
    sigma: f64 = std.math.nan(f64), // Morris: o desvio dos efeitos (curvatura ou interação)
    x_minus: f64 = 0,
    x_plus: f64 = 0,
    minus: f64 = std.math.nan(f64), // a nota prevista em x_minus
    plus: f64 = std.math.nan(f64),
    swing: f64 = std.math.nan(f64), // o quanto a nota mais muda nos lados que fecham
    tol_delta: f64 = 0,
    tol_minus: f64 = std.math.nan(f64), // a nota perdida com −tolerância
    tol_plus: f64 = std.math.nan(f64),
    elasticity: f64 = std.math.nan(f64), // (x/N)·∂N/∂x
    near: usize = 0, // pontos da rodada perto, nesta direção
    fresh: usize = 0, // pontos novos nesta direção
    curve_x: [curve_points]f64 = undefined, // o modelo, para o gráfico nota × variável
    curve_y: [curve_points]f64 = undefined,
    curve_len: usize = 0,
    axis_x: [max_axis_points]f64 = undefined, // os pontos avaliados no eixo (y NaN: não fecha)
    axis_y: [max_axis_points]f64 = undefined,
    axis_len: usize = 0,
    blocked: [2]bool = .{ false, false }, // um lado (−, +) em que o avião deixa de fechar
    blocked_at: [2]f64 = .{ 0, 0 },
    blocked_why: [why_length]u8 = undefined,
    blocked_why_len: usize = 0,

    /// o motivo do lado que não fecha
    pub fn why(row: *const Row) []const u8 {
        return row.blocked_why[0..row.blocked_why_len];
    }
};

pub const Result = struct {
    index: usize = 0, // a avaliação da rodada
    method: Method = .local,
    step: f64 = 0.10,
    tolerance: f64 = 0.01,
    base_nota: f64 = std.math.nan(f64),
    base_ok: bool = false,
    quadratic: bool = false, // o modelo pegou a curvatura
    rms: f64 = std.math.nan(f64),
    sigma: f64 = std.math.nan(f64), // a dispersão da nota com a tolerância
    rows: [max_variables]Row = undefined,
    row_count: usize = 0,
    history: usize = 0, // pontos da rodada com as mesmas escolhas
    used: usize = 0, // pontos que entraram no modelo
    fresh: usize = 0, // pontos novos avaliados
    failed: usize = 0, // pontos novos que não fecham
    message: [160]u8 = undefined, // vazio: tudo certo
    message_len: usize = 0,

    /// o aviso (por que não deu)
    pub fn note(result: *const Result) []const u8 {
        return result.message[0..result.message_len];
    }

    /// escreve o aviso
    pub fn warn(result: *Result, comptime fmt: []const u8, args: anytype) void {
        result.message_len = if (std.fmt.bufPrint(&result.message, fmt, args)) |text| text.len else |_| 0;
    }
};

/// um ponto de projeto em volta do avião
const Point = struct {
    x: [max_variables]f64,
    u: [max_variables]f64,
    nota: f64 = std.math.nan(f64),
    assembled: bool = false,
    ok: bool = false,
    fresh: bool = false,
    why: [why_length]u8 = undefined,
    why_len: usize = 0,
};

/// as variáveis que se mexem e os pontos em volta
const Points = struct {
    run: *const run_mod.Run,
    memory: std.mem.Allocator,
    genes: [max_variables]usize = undefined, // o gene de cada contínua livre
    steps: [max_variables]f64 = undefined, // o passo do campo
    count: usize = 0,
    base_values: [run_mod.max_genes]f64 = undefined,
    x0: [max_variables]f64 = undefined,
    u0: [max_variables]f64 = undefined,
    list: std.ArrayList(Point) = .empty,
    base_ok: bool = false,

    fn span(points: *const Points, k: usize) f64 {
        const gene = points.run.genes[points.genes[k]];
        return gene.upper - gene.lower;
    }

    fn lower(points: *const Points, k: usize) f64 {
        return points.run.genes[points.genes[k]].lower;
    }

    fn normalize(points: *const Points, x: []const f64, u: *[max_variables]f64) void {
        for (0..points.count) |k| u[k] = (x[k] - points.lower(k)) / points.span(k);
    }

    /// o valor no passo do campo e dentro dos limites
    fn snap(points: *const Points, k: usize, x: f64) f64 {
        const gene = points.run.genes[points.genes[k]];
        const inside = std.math.clamp(x, gene.lower, gene.upper);
        const step = points.steps[k];
        return if (step > 0) std.math.clamp(@round(inside / step) * step, gene.lower, gene.upper) else inside;
    }

    fn find(points: *const Points, u: []const f64) ?usize {
        for (points.list.items, 0..) |point, i| {
            var equal = true;
            for (0..points.count) |k| if (@abs(point.u[k] - u[k]) >= same) {
                equal = false;
                break;
            };
            if (equal) return i;
        }
        return null;
    }

    fn atBase(points: *const Points, point: *const Point) bool {
        for (0..points.count) |k| if (@abs(point.u[k] - points.u0[k]) >= same) return false;
        return true;
    }

    /// só a variável `k` saiu do lugar
    fn onAxis(points: *const Points, point: *const Point, k: usize) bool {
        for (0..points.count) |j| if (j != k and @abs(point.u[j] - points.u0[j]) >= same) return false;
        return true;
    }

    fn usable(points: *const Points, point: *const Point) bool {
        return point.assembled and point.ok == points.base_ok and std.math.isFinite(point.nota);
    }

    /// avalia os pontos `todo` que ainda não existem (em paralelo) e põe na lista
    fn evaluate(points: *Points, io: std.Io, todo: []const [max_variables]f64, stop: *const std.atomic.Value(bool)) !void {
        const first = points.list.items.len;
        for (todo) |x| {
            var point: Point = .{ .x = x, .u = undefined, .fresh = true };
            points.normalize(&x, &point.u);
            if (points.find(&point.u) != null) continue;
            try points.list.append(points.memory, point);
        }
        const pending = points.list.items[first..];
        if (pending.len == 0) return;
        var cursor = std.atomic.Value(usize).init(0);
        const Worker = struct {
            fn work(owner: *const Points, worker_io: std.Io, list: []Point, next: *std.atomic.Value(usize), halt: *const std.atomic.Value(bool)) void {
                while (!halt.load(.acquire)) {
                    const i = next.fetchAdd(1, .monotonic);
                    if (i >= list.len) return;
                    owner.evaluateOne(worker_io, &list[i]);
                }
            }
        };
        var threads: [16]?std.Thread = @splat(null);
        const extra = @min(points.run.workers, pending.len) -| 1;
        for (threads[0..extra]) |*thread| thread.* = core.parallel.spawn(Worker.work, .{ points, io, pending, &cursor, stop }); // sem threads (o navegador): esta faz tudo
        Worker.work(points, io, pending, &cursor, stop);
        for (threads[0..extra]) |thread| if (thread) |started| started.join();
    }

    fn evaluateOne(points: *const Points, io: std.Io, point: *Point) void {
        var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer scratch.deinit();
        var values = points.base_values;
        for (0..points.count) |k| values[points.genes[k]] = point.x[k];
        const graded = run_mod.grade(points.run, io, values[0..points.run.gene_count], scratch.allocator());
        point.nota = graded.nota;
        point.assembled = !std.math.isNan(graded.point.mtow);
        point.ok = graded.ok;
        point.why_len = @min(graded.why.len, why_length);
        @memcpy(point.why[0..point.why_len], graded.why[0..point.why_len]);
    }
};

/// a sensibilidade da avaliação `index` (das `count` já feitas) da rodada; `stop` para no meio
pub fn compute(run: *const run_mod.Run, io: std.Io, index: usize, count: usize, settings: Settings, stop: *const std.atomic.Value(bool), result: *Result) !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    result.* = .{ .index = index, .method = settings.method, .step = settings.step, .tolerance = settings.tolerance };
    var points: Points = .{ .run = run, .memory = arena.allocator() };
    for (run.genes[0..run.gene_count], 0..) |gene, j| {
        if (gene.kind != .continuous or !(gene.upper > gene.lower)) continue;
        if (points.count == max_variables) break;
        points.genes[points.count] = j;
        points.steps[points.count] = if (inputs.find(gene.key)) |item| item.step else 0;
        points.count += 1;
    }
    if (points.count == 0) return result.warn("nenhuma variável contínua livre: a sensibilidade só mexe nas contínuas", .{});
    @memcpy(points.base_values[0..run.gene_count], run.values[index][0..run.gene_count]);
    for (0..points.count) |k| points.x0[k] = run.values[index][points.genes[k]];
    points.normalize(&points.x0, &points.u0);
    if (std.math.isNan(run.mtow[index])) return result.warn("o avião nº {d} não se montou: não há nota para comparar", .{index + 1});
    points.base_ok = run.ok[index];
    result.base_ok = run.ok[index];
    result.base_nota = run.nota[index];

    // os aviões da rodada com as mesmas escolhas de lista e de inteiras (o modelo local usa todos; os outros só o próprio)
    for (0..count) |i| {
        const same_choices = for (run.genes[0..run.gene_count], 0..) |gene, j| {
            const moves = for (points.genes[0..points.count]) |g| {
                if (g == j) break true;
            } else false;
            if (!moves and run.values[i][j] != run.values[index][j]) break false;
            _ = gene;
        } else true;
        if (!same_choices) continue;
        var point: Point = .{ .x = undefined, .u = undefined, .nota = run.nota[i], .assembled = !std.math.isNan(run.mtow[i]), .ok = run.ok[i] };
        for (0..points.count) |k| point.x[k] = run.values[i][points.genes[k]];
        points.normalize(&point.x, &point.u);
        if (settings.method != .local and !points.atBase(&point)) continue;
        if (points.find(&point.u) != null) continue;
        result.history += 1;
        try points.list.append(points.memory, point);
    }

    switch (settings.method) {
        .local, .eixos => try modelRows(&points, io, settings, stop, result),
        .morris => try morrisRows(&points, io, settings, stop, result),
    }
    if (stop.load(.acquire)) return result.warn("parada", .{});

    // a tolerância e o quanto cada variável mexe
    var gradient: [max_variables]f64 = undefined;
    var curvature: [max_variables]f64 = undefined;
    var delta: [max_variables]f64 = undefined;
    var minus: [max_variables]f64 = undefined;
    var plus: [max_variables]f64 = undefined;
    var elasticity: [max_variables]f64 = undefined;
    const rows = result.rows[0..result.row_count];
    for (rows, 0..) |row, k| {
        gradient[k] = if (std.math.isFinite(row.slope)) row.slope else 0;
        curvature[k] = row.curvature;
        delta[k] = settings.tolerance * @abs(row.x0);
    }
    result.sigma = sensmethods.tolerance(rows.len, &gradient, &curvature, &points.x0, result.base_nota, &delta, &minus, &plus, &elasticity);
    for (rows, 0..) |*row, k| {
        row.tol_delta = delta[k];
        row.tol_minus = minus[k];
        row.tol_plus = plus[k];
        row.elasticity = elasticity[k];
        var swing: f64 = std.math.nan(f64);
        for ([_]f64{ row.minus, row.plus }, row.blocked) |side, blocked| if (std.math.isFinite(side) and !blocked) {
            swing = if (std.math.isNan(swing)) @abs(side - result.base_nota) else @max(swing, @abs(side - result.base_nota));
        };
        row.swing = swing;
    }
    std.mem.sort(Row, rows, {}, struct {
        fn more(_: void, a: Row, b: Row) bool {
            if (std.math.isNan(a.swing)) return false;
            if (std.math.isNan(b.swing)) return true;
            return a.swing > b.swing;
        }
    }.more);
    for (points.list.items) |point| {
        if (point.fresh) result.fresh += 1;
        if (point.fresh and !points.usable(&point)) result.failed += 1;
        if (points.usable(&point)) result.used += 1;
    }
}

/// a linha de uma variável a partir da inclinação e da curvatura em u
/// (`reach`: até onde, em u, cada lado vai; o lado que não fecha só vai até o último ponto que fecha)
fn rowFrom(points: *const Points, k: usize, reach: [2]f64, slope_u: f64, curvature_u: f64, quadratic: bool, n0: f64) Row {
    const span = points.span(k);
    const gene = points.run.genes[points.genes[k]];
    var row: Row = .{ .gene = points.genes[k], .x0 = points.x0[k], .lower = gene.lower, .upper = gene.upper };
    const t_low = @min(reach[0], points.u0[k]); // até onde dá para ir sem sair dos limites
    const t_high = @min(reach[1], 1 - points.u0[k]);
    row.x_minus = points.x0[k] - t_low * span;
    row.x_plus = points.x0[k] + t_high * span;
    if (!std.math.isFinite(slope_u)) return row;
    const Model = struct {
        fn at(base: f64, slope: f64, curv: f64, quad: bool, t: f64) f64 {
            return base + slope * t + if (quad) 0.5 * curv * t * t else 0;
        }
    };
    row.slope = slope_u / span;
    if (quadratic) row.curvature = curvature_u / (span * span);
    row.minus = Model.at(n0, slope_u, curvature_u, quadratic, -t_low);
    row.plus = Model.at(n0, slope_u, curvature_u, quadratic, t_high);
    for (0..curve_points) |i| {
        const t = -t_low + (t_low + t_high) * @as(f64, @floatFromInt(i)) / (curve_points - 1);
        row.curve_x[i] = points.x0[k] + t * span;
        row.curve_y[i] = Model.at(n0, slope_u, curvature_u, quadratic, t);
    }
    row.curve_len = curve_points;
    return row;
}

/// o modelo local (com a rodada) ou um por vez (sem ela): só os eixos que faltam ganham pontos
fn modelRows(points: *Points, io: std.Io, settings: Settings, stop: *const std.atomic.Value(bool), result: *Result) !void {
    const dims = points.count;
    const step = settings.step;
    for ([_]f64{ 1.0, 0.5 }) |fraction| {
        var todo: [2 * max_variables][max_variables]f64 = undefined;
        var todo_count: usize = 0;
        for (0..dims) |k| {
            if (support(points, k, step) >= 2) continue;
            for ([_]f64{ -1, 1 }) |sign| {
                var x = points.x0;
                x[k] = points.snap(k, points.x0[k] + sign * fraction * step * points.span(k));
                if (@abs(x[k] - points.x0[k]) <= same * points.span(k)) continue;
                todo[todo_count] = x;
                todo_count += 1;
            }
        }
        try points.evaluate(io, todo[0..todo_count], stop);
        if (stop.load(.acquire)) return;
    }
    // o ajuste de cada eixo com os pontos dele que valem (o avião e os que só mexem nesta variável, a até 2h)
    var used_total: usize = 0;
    var all_quadratic = true;
    var worst_rms: f64 = 0;
    for (0..dims) |k| {
        var xs: std.ArrayList(f64) = .empty;
        var ys: std.ArrayList(f64) = .empty;
        for (points.list.items) |*point| {
            if (!points.usable(point) or !points.onAxis(point, k)) continue;
            if (@abs(point.u[k] - points.u0[k]) > radius_steps * step + same) continue;
            try xs.append(points.memory, point.u[k]);
            try ys.append(points.memory, point.nota);
        }
        used_total += ys.items.len;
        var gradient: [1]f64 = .{std.math.nan(f64)};
        var curvature: [1]f64 = .{std.math.nan(f64)};
        var quadratic = false;
        var fitted: ?localfit.Fit = null;
        if (ys.items.len >= 3) {
            fitted = localfit.fit(1, ys.items.len, xs.items, ys.items, points.u0[k .. k + 1], radius_steps * step, true, &gradient, &curvature);
            quadratic = fitted != null;
        }
        if (fitted == null and ys.items.len >= 2) fitted = localfit.fit(1, ys.items.len, xs.items, ys.items, points.u0[k .. k + 1], radius_steps * step, false, &gradient, &curvature);
        if (fitted) |model| worst_rms = @max(worst_rms, model.rms) else gradient[0] = std.math.nan(f64);
        all_quadratic = all_quadratic and quadratic;
        var row = rowFrom(points, k, .{ step, step }, gradient[0], curvature[0], quadratic, result.base_nota);
        const span = points.span(k);
        // os pontos do eixo, a até h, e o lado mais perto que não fecha
        var nearest: [2]?usize = .{ null, null };
        for (points.list.items, 0..) |*point, i| {
            if (!points.onAxis(point, k) or points.atBase(point)) continue;
            const offset = point.u[k] - points.u0[k];
            if (@abs(offset) > step + points.steps[k] / span + same) continue;
            if (row.axis_len < max_axis_points) {
                row.axis_x[row.axis_len] = point.x[k];
                row.axis_y[row.axis_len] = if (points.usable(point)) point.nota else std.math.nan(f64);
                row.axis_len += 1;
            }
            if (point.fresh) row.fresh += 1;
            if (points.usable(point)) continue;
            const side: usize = if (offset < 0) 0 else 1;
            if (nearest[side] == null or @abs(offset) < @abs(points.list.items[nearest[side].?].u[k] - points.u0[k])) nearest[side] = i;
        }
        for (nearest, 0..) |found, side| if (found) |i| {
            const point = &points.list.items[i];
            row.blocked[side] = true;
            row.blocked_at[side] = point.x[k];
            if (row.blocked_why_len == 0) {
                const why: []const u8 = if (!point.assembled or point.why_len > 0) point.why[0..point.why_len] else if (points.base_ok) "voo inválido" else "voo válido";
                var short: [run_mod.reason_length]u8 = undefined;
                const length = run_mod.reasonName(why, &short);
                row.blocked_why_len = @min(length, why_length);
                @memcpy(row.blocked_why[0..row.blocked_why_len], short[0..row.blocked_why_len]);
            }
        };
        sortAxis(&row);
        if (row.blocked[0] or row.blocked[1]) {
            // o modelo do lado que não fecha só até o último ponto que fecha
            var reach: [2]f64 = .{ step, step };
            for (0..2) |side| if (row.blocked[side]) {
                reach[side] = 0;
                for (points.list.items) |*point| {
                    if (!points.usable(point) or !points.onAxis(point, k)) continue;
                    const offset = point.u[k] - points.u0[k];
                    if ((offset < 0) == (side == 0) and @abs(offset) <= step + same) reach[side] = @max(reach[side], @abs(offset));
                }
            };
            const shaped = rowFrom(points, k, reach, gradient[0], curvature[0], quadratic, result.base_nota);
            row.curve_x = shaped.curve_x;
            row.curve_y = shaped.curve_y;
            row.curve_len = shaped.curve_len;
        }
        for (points.list.items) |*point| {
            if (points.usable(point) and points.onAxis(point, k) and @abs(point.u[k] - points.u0[k]) <= radius_steps * step + same and @abs(point.u[k] - points.u0[k]) >= same) row.near += 1;
        }
        result.rows[k] = row;
    }
    result.row_count = dims;
    result.quadratic = all_quadratic;
    result.rms = worst_rms;
    if (used_total == 0) result.warn("nenhum ponto em volta fecha do mesmo jeito que o avião", .{});
}

/// quantos valores diferentes de uₖ fora de u₀ há nos pontos do eixo k, a até `reach`, que valem (basta saber se
/// são dois)
fn support(points: *const Points, k: usize, reach: f64) usize {
    var first: ?f64 = null;
    for (points.list.items) |*point| {
        if (!points.usable(point) or !points.onAxis(point, k) or @abs(point.u[k] - points.u0[k]) > reach + same) continue;
        const offset = point.u[k] - points.u0[k];
        if (@abs(offset) < same) continue;
        if (first) |seen| {
            if (@abs(seen - offset) >= same) return 2;
        } else first = offset;
    }
    return if (first == null) 0 else 1;
}

fn sortAxis(row: *Row) void {
    // poucos pontos: ordem por inserção
    var i: usize = 1;
    while (i < row.axis_len) : (i += 1) {
        var j = i;
        while (j > 0 and row.axis_x[j - 1] > row.axis_x[j]) : (j -= 1) {
            std.mem.swap(f64, &row.axis_x[j - 1], &row.axis_x[j]);
            std.mem.swap(f64, &row.axis_y[j - 1], &row.axis_y[j]);
        }
    }
}

/// os efeitos elementares de Morris nas r trajetórias da caixa u₀ ± h (cortada nos limites, no passo do campo)
fn morrisRows(points: *Points, io: std.Io, settings: Settings, stop: *const std.atomic.Value(bool), result: *Result) !void {
    const dims = points.count;
    const trajectories = settings.trajectories;
    const total = trajectories * (dims + 1);
    const design = try points.memory.alloc(f64, total * dims);
    if (!sensmethods.morrisDesign(dims, trajectories, settings.levels, settings.seed, design)) return result.warn("Morris: trajetórias ou níveis fora do que cabe", .{});
    const todo = try points.memory.alloc([max_variables]f64, total);
    for (0..total) |p| {
        for (0..dims) |k| {
            const span = points.span(k);
            const box_low = @max(points.lower(k), points.x0[k] - settings.step * span);
            const box_high = @min(points.lower(k) + span, points.x0[k] + settings.step * span);
            todo[p][k] = points.snap(k, box_low + design[p * dims + k] * (box_high - box_low));
        }
    }
    try points.evaluate(io, todo, stop);
    if (stop.load(.acquire)) return;
    // as respostas na ordem do desenho, com o u depois do passo do campo
    const responses = try points.memory.alloc(f64, total);
    const snapped = try points.memory.alloc(f64, total * dims);
    for (0..total) |p| {
        var u: [max_variables]f64 = undefined;
        points.normalize(&todo[p], &u);
        @memcpy(snapped[p * dims ..][0..dims], u[0..dims]);
        const found = points.find(&u);
        responses[p] = if (found) |i| (if (points.usable(&points.list.items[i])) points.list.items[i].nota else std.math.nan(f64)) else std.math.nan(f64);
    }
    var mu: [max_variables]f64 = undefined;
    var mustar: [max_variables]f64 = undefined;
    var sigma: [max_variables]f64 = undefined;
    var counted: [max_variables]usize = undefined;
    sensmethods.morrisEffects(dims, trajectories, snapped, responses, &mu, &mustar, &sigma, &counted);
    for (0..dims) |k| {
        var row = rowFrom(points, k, .{ settings.step, settings.step }, mu[k], std.math.nan(f64), false, result.base_nota);
        const span = points.span(k);
        row.mustar = mustar[k] / span;
        row.sigma = sigma[k] / span;
        row.near = counted[k];
        row.fresh = trajectories;
        result.rows[k] = row;
    }
    result.row_count = dims;
}

// ------------------------------------------------------------------ testes
test "as opções da sensibilidade saem do problema" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const problem = try problem_mod.parse(arena.allocator(),
        \\{"variables": [], "constraints": [], "scoring": "MTOW",
        \\ "params": {"sensibilidade": {"ligada": false, "método": "morris", "passo": 0.2, "níveis": 5}}}
    );
    const settings = Settings.fromProblem(&problem);
    try std.testing.expect(!settings.on);
    try std.testing.expectEqual(Method.morris, settings.method);
    try std.testing.expectApproxEqAbs(@as(f64, 0.2), settings.step, 1e-12);
    try std.testing.expectEqual(@as(usize, 6), settings.levels); // a grade de Morris pede um número par
}

test "o suporte de uma direção conta valores diferentes perto" {
    var run: run_mod.Run = undefined;
    run.gene_count = 1;
    run.genes[0] = .{ .key = "x", .label = "x", .unit = "", .kind = .continuous, .lower = 0, .upper = 1, .options = &.{} };
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var points: Points = .{ .run = &run, .memory = arena.allocator(), .count = 1, .base_ok = true };
    points.genes[0] = 0;
    points.x0[0] = 0.5;
    points.u0[0] = 0.5;
    try std.testing.expectEqual(@as(usize, 0), support(&points, 0, 0.1));
    for ([_]f64{ 0.5, 0.6, 0.6, 0.9, 0.4 }, 0..) |x, i| {
        try points.list.append(points.memory, .{ .x = @splat(x), .u = @splat(x), .nota = 1, .assembled = true, .ok = true });
        try std.testing.expectEqual(@as(usize, if (i == 0) 0 else if (i < 4) 1 else 2), support(&points, 0, 0.1)); // 0,9 fica longe
    }
}

test "um por vez em volta do melhor de uma rodada curta" {
    const design = @import("design");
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
        pub fn optionsOf(_: @This(), _: std.mem.Allocator, _: []const u8) ![]const []const u8 {
            return &.{};
        }
    };
    const run = try std.testing.allocator.create(run_mod.Run);
    defer std.testing.allocator.destroy(run);
    run.* = .{};
    defer run.arena.deinit();
    try run_mod.prepare(run, io, &problem, project.root, NoLists{});
    run.population = 4;
    run.generations = 2;
    run_mod.execute(run, io);
    const best = run.best(8) orelse return error.SkipZigTest;
    var stop = std.atomic.Value(bool).init(false);
    const result = try std.testing.allocator.create(Result);
    defer std.testing.allocator.destroy(result);
    try compute(run, io, best, 8, .{ .method = .eixos }, &stop, result);
    try std.testing.expectEqual(@as(usize, 2), result.row_count);
    try std.testing.expect(result.fresh <= 8); // dois por eixo, mais dois na metade do passo se um lado não fecha
    for (result.rows[0..2]) |row| {
        try std.testing.expect(row.x_minus <= row.x0 and row.x_plus >= row.x0);
        try std.testing.expect(row.x_minus >= row.lower - 1e-9 and row.x_plus <= row.upper + 1e-9);
    }
}
