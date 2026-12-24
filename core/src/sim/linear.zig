//! Modelo linear em torno do voo nivelado equilibrado (estabilidade dinâmica).
//!
//! Corpo rígido com comandos congelados (sem piloto automático, trem, sloshing nem carga
//! solta); o líquido entra parado na massa e na inércia e cada motor fica na rotação de
//! equilíbrio do acelerador. Jacobianos por diferenças centrais da mesma física de `f(t,x)`:
//!   δẋ = A δx + B δu,   x = (u, v, w, p, q, r, φ, θ),   u = (δe, δa, δr, acelerador)
//! ψ e a posição não entram (não mudam as forças com ρ constante).
const std = @import("std");
const numerics = @import("../numerics.zig");
const limits = @import("../limits.zig");
const types = @import("../types.zig");
const state = @import("state.zig");
const fmath = @import("../math/fmath.zig");
const vec = @import("../math/vec.zig");
const aero = @import("../physics/aero.zig");
const aeromodel = @import("../physics/aeromodel.zig");
const mods = @import("../modifiers/mod.zig");
const prop = @import("../physics/propulsion.zig");
const mass = @import("../physics/mass.zig");
const trim = @import("trim.zig");
const V3 = vec.V3;

/// estados do modelo linear (u, v, w, p, q, r, φ, θ)
pub const nl = 8;
/// entradas do modelo linear (δe, δa, δr, acelerador)
pub const nu = 4;

/// o modelo linear δẋ = A δx + B δu no equilíbrio e o próprio equilíbrio (V, α, comandos, massa, inércia)
pub const LinModel = extern struct {
    ok: i32 = 0, // 1: a trimagem convergiu
    _pad: i32 = 0,
    V: f64 = 0,
    alpha: f64 = 0,
    de: f64 = 0,
    thr: f64 = 0,
    theta: f64 = 0,
    phi: f64 = 0,
    da: f64 = 0,
    dr: f64 = 0,
    m: f64 = 0,
    Ixx: f64 = 0,
    Iyy: f64 = 0,
    Izz: f64 = 0,
    Ixz: f64 = 0,
    cg: [3]f64 = .{ 0, 0, 0 },
    A: [nl * nl]f64 = [_]f64{0} ** (nl * nl), // por linhas
    B: [nl * nu]f64 = [_]f64{0} ** (nl * nu),

    /// o vetor de estado do equilíbrio (u, v, w, p, q, r, φ, θ)
    pub fn equilibriumState(model: *const LinModel) [nl]f64 {
        const sa = fmath.sincos(model.alpha);
        return .{ model.V * sa.c, 0, model.V * sa.s, 0, 0, 0, model.phi, model.theta };
    }
};

/// o avião como corpo rígido: o contexto da trimagem (massa, CG) e a inércia
const Body = struct {
    ctx: trim.Ctx,
    inertia: vec.M3,
};

/// ẋ do corpo rígido com comandos fixos
pub fn rigid(body: *const Body, lin_state: [nl]f64, controls: [nu]f64) [nl]f64 {
    const params = body.ctx.p;
    const VB = V3{ lin_state[0], lin_state[1], lin_state[2] };
    const body_rates = V3{ lin_state[3], lin_state[4], lin_state[5] };
    const ae = aeromodel.compute(params, VB, body_rates, body.ctx.rcg, 100.0, .{ controls[0], controls[1], controls[2] }, &mods.Env.none);
    var rps = [_]f64{1} ** limits.max_props;
    for (params.prop[0..@intCast(params.n_prop)], 0..) |*pu, i| rps[i] = prop.equilibriumRps(params, pu, VB, controls[3]);
    const pr = prop.compute(params, VB, body_rates, body.ctx.rcg, &rps, controls[3], controls[2], lin_state[7], 0.0); // h como na trimagem
    var force = ae.F + pr.F;
    const moment = ae.M + pr.M + pr.Mgyro;
    const roll = fmath.sincos(lin_state[6]);
    const pitch = fmath.sincos(lin_state[7]);
    force += V3{ -pitch.s, pitch.c * roll.s, pitch.c * roll.c } * vec.splat(body.ctx.m * limits.g0);
    const acc = force / vec.splat(body.ctx.m) - vec.cross(body_rates, VB);
    const wd = vec.solve3(body.inertia, moment - vec.cross(body_rates, vec.mul(body.inertia, body_rates)));
    const qs_rc = body_rates[1] * roll.s + body_rates[2] * roll.c;
    return .{ acc[0], acc[1], acc[2], wd[0], wd[1], wd[2], body_rates[0] + qs_rc * pitch.s / pitch.c, body_rates[1] * roll.c - body_rates[2] * roll.s };
}

/// o voo em que se lineariza: nivelado (a terceira incógnita é o acelerador) ou descendo com o acelerador `throttle`
/// fixo (a terceira incógnita é γ)
const Flight = struct {
    airspeed: f64,
    throttle: ?f64 = null,

    /// o vetor de estado do corpo rígido com α = unknowns[0] e φ = unknowns[3]; θ = α + γ
    fn stateVector(flight: Flight, unknowns: [6]f64) [nl]f64 {
        const sa = fmath.sincos(unknowns[0]);
        const path = if (flight.throttle != null) unknowns[2] else 0;
        return .{ flight.airspeed * sa.c, 0, flight.airspeed * sa.s, 0, 0, 0, unknowns[3], unknowns[0] + path };
    }

    /// os comandos (δe, δa, δr, acelerador)
    fn controls(flight: Flight, unknowns: [6]f64) [nu]f64 {
        return .{ unknowns[1], unknowns[4], unknowns[5], flight.throttle orelse unknowns[2] };
    }
};

const w_lon: f64 = 1e3;

/// as seis acelerações do corpo rígido (longitudinais com peso `w_lon`) para as incógnitas
fn res6(body: *const Body, flight: Flight, unknowns: [6]f64) [6]f64 {
    const rates = rigid(body, flight.stateVector(unknowns), flight.controls(unknowns));
    const inv_g = 1.0 / limits.g0;
    // longitudinal pesa mais: sem como zerar o látero-direcional (sem leme), ele não pode
    // estragar o equilíbrio longitudinal nos mínimos quadrados
    const weight = w_lon;
    return .{ rates[0] * inv_g * weight, rates[1] * inv_g, rates[2] * inv_g * weight, rates[3], rates[4] * weight, rates[5] };
}

/// Levenberg-Marquardt 6×6 (α, δe, acelerador, φ, δa, δr) zerando as acelerações do corpo rígido.
/// Mínimos quadrados: sem leme (asa voadora) ou com comando sem efeito o sistema fica singular,
/// e então o látero-direcional é equilibrado o melhor possível. Sucesso = longitudinal equilibrado.
fn full(body: *const Body, flight: Flight, unknowns: *[6]f64) bool {
    var res = res6(body, flight, unknowns.*);
    for (0..numerics.count(body.ctx.p.numerics.equilibrium_iterations)) |_| {
        var nr: f64 = 0;
        for (res) |value| nr += value * value;
        if (nr < 1e-22) break;
        var jacobian: [6][6]f64 = undefined;
        for (0..6) |j| {
            var zp = unknowns.*;
            zp[j] += 1e-6;
            const rp = res6(body, flight, zp);
            for (0..6) |i| jacobian[i][j] = (rp[i] - res[i]) / 1e-6;
        }
        var normal: [6][7]f64 = undefined; // (JᵀJ + μ diag) dz = −Jᵀ r
        for (0..6) |i| {
            for (0..6) |j| {
                var acc: f64 = 0;
                for (0..6) |k| acc += jacobian[k][i] * jacobian[k][j];
                normal[i][j] = acc;
            }
            var gradient: f64 = 0;
            for (0..6) |k| gradient += jacobian[k][i] * res[k];
            normal[i][6] = -gradient;
        }
        for (0..6) |i| normal[i][i] += 1e-10 + 1e-8 * normal[i][i];
        const dz = gauss6(&normal) orelse return false;
        var fraction: f64 = 1.0;
        var better = false;
        for (0..numerics.count(body.ctx.p.numerics.equilibrium_step_halvings)) |_| { // passo amortecido
            var zt = unknowns.*;
            for (0..6) |i| zt[i] += fraction * fmath.sat(dz[i], 0.1);
            const rt = res6(body, flight, zt);
            var nt: f64 = 0;
            for (rt) |value| nt += value * value;
            if (nt < nr) {
                unknowns.* = zt;
                res = rt;
                better = true;
                break;
            }
            fraction *= 0.5;
        }
        if (!better) break;
    }
    return (@abs(res[0]) + @abs(res[2]) + @abs(res[4])) / w_lon < 1e-5;
}

/// resolve o sistema 6 × 6 aumentado por Gauss com pivô parcial; null se singular
fn gauss6(augmented: *[6][7]f64) ?[6]f64 {
    for (0..6) |k| {
        var piv = k;
        for (k + 1..6) |i| if (@abs(augmented[i][k]) > @abs(augmented[piv][k])) {
            piv = i;
        };
        if (@abs(augmented[piv][k]) < 1e-300) return null;
        if (piv != k) std.mem.swap([7]f64, &augmented[piv], &augmented[k]);
        for (k + 1..6) |i| {
            const factor = augmented[i][k] / augmented[k][k];
            for (k..7) |j| augmented[i][j] -= factor * augmented[k][j];
        }
    }
    var solution: [6]f64 = undefined;
    var i: usize = 6;
    while (i > 0) {
        i -= 1;
        var sum = augmented[i][6];
        for (i + 1..6) |j| sum -= augmented[i][j] * solution[j];
        solution[i] = sum / augmented[i][i];
    }
    return solution;
}

/// trima nivelado na velocidade `airspeed` e deriva A e B
pub fn linearize(params: *const types.Params, flags: *const state.Flags, airspeed: f64) LinModel {
    const tp = trim.solve(trim.Ctx.init(params, flags), types.TrimKind.level, airspeed, 1, null);
    return linearizeAt(params, flags, airspeed, .{ .point = tp });
}

/// deriva A e B em volta de um equilíbrio já achado (`trim.equilibrium`), nivelado ou descendo
pub fn linearizeAt(params: *const types.Params, flags: *const state.Flags, airspeed: f64, at: trim.Equilibrium) LinModel {
    const xz = [_]f64{0} ** state.nx;
    const mass_props = mass.compute(.{ .p = params, .f = flags, .tR = -1, .h_ground = 0, .tg = -1 }, &xz);
    const body = Body{ .ctx = .{ .p = params, .m = mass_props.m, .rcg = mass_props.rcg }, .inertia = mass_props.I };
    const tp = at.point;
    const level = at.kind == .level;
    const flight: Flight = .{ .airspeed = airspeed, .throttle = if (level) null else tp.thr };
    var model = LinModel{
        .ok = tp.ok,
        .V = airspeed,
        .alpha = tp.alpha,
        .de = tp.de,
        .thr = tp.thr,
        .theta = tp.alpha,
        .m = mass_props.m,
        .Ixx = mass_props.I[0][0],
        .Iyy = mass_props.I[1][1],
        .Izz = mass_props.I[2][2],
        .Ixz = -mass_props.I[0][2],
        .cg = vec.arr(mass_props.rcg),
    };
    // equilíbrio completo: o torque e o giroscópico dos motores pedem δa, δr e um φ pequeno
    var unknowns = [6]f64{ tp.alpha, tp.de, if (level) tp.thr else tp.gamma, 0, 0, 0 };
    if (tp.ok != 0 and !full(&body, flight, &unknowns)) model.ok = 0;
    model.alpha = unknowns[0];
    model.de = unknowns[1];
    model.thr = flight.throttle orelse unknowns[2];
    model.theta = if (level) unknowns[0] else unknowns[0] + unknowns[2];
    model.phi = unknowns[3];
    model.da = unknowns[4];
    model.dr = unknowns[5];
    const x0 = flight.stateVector(unknowns);
    const uc = flight.controls(unknowns);
    for (0..nl) |j| {
        const step: f64 = if (j < 3) 1e-4 * @max(airspeed, 1.0) else 1e-5;
        var xp = x0;
        var xm = x0;
        xp[j] += step;
        xm[j] -= step;
        const fp = rigid(&body, xp, uc);
        const fn_ = rigid(&body, xm, uc);
        for (0..nl) |i| model.A[i * nl + j] = (fp[i] - fn_[i]) / (2 * step);
    }
    for (0..nu) |j| {
        const step: f64 = params.numerics.linear_step;
        var up = uc;
        var um = uc;
        up[j] += step;
        um[j] -= step;
        const fp = rigid(&body, x0, up);
        const fn_ = rigid(&body, x0, um);
        for (0..nl) |i| model.B[i * nu + j] = (fp[i] - fn_[i]) / (2 * step);
    }
    return model;
}

// ------------------------------------------------------------------ com o líquido oscilando

/// estados do modelo linear com o líquido: os 8 do corpo rígido e, por tanque com líquido que oscila, (ηx, ηy, η̇x, η̇y)
pub const nl_slosh = nl + 4 * limits.max_tanks;

/// o modelo linear com os pêndulos do líquido (`mass.slosh`, Abramson, NASA SP-106) acoplados ao corpo rígido:
/// δẋ = A δx sobre (u, v, w, p, q, r, φ, θ, ηx₀, ηy₀, η̇x₀, η̇y₀, ...); só os `n` primeiros estados valem
pub const LinSloshModel = extern struct {
    ok: i32 = 0, // 1: a trimagem convergiu
    n: i32 = 0, // estados usados: 8 + 4 × tanques com massa que oscila (m1 > 0)
    A: [nl_slosh * nl_slosh]f64 = [_]f64{0} ** (nl_slosh * nl_slosh), // por linhas, n × n no canto, passo nl_slosh
};

/// os tanques com massa que oscila (m1 > 0), na ordem dos estados do modelo
fn sloshingTanks(params: *const types.Params, list: *[limits.max_tanks]usize) usize {
    var count: usize = 0;
    for (params.tank[0..@intCast(params.n_tank)], 0..) |tank, i| {
        if (tank.m1 <= 0) continue;
        list[count] = i;
        count += 1;
    }
    return count;
}

/// ẋ do corpo rígido com os pêndulos do líquido, com comandos fixos: a mesma física de `dynamics.derivatives` sem
/// piloto, trem nem carga (massa, CG e inércia seguem os pêndulos; `mass.slosh` dá a força deles e a aceleração
/// angular de cada um). `params.slosh_on` tem de estar ligado
fn withLiquid(params: *const types.Params, flags: *const state.Flags, tanks: []const usize, lin_state: []const f64, controls: [nu]f64, rates: []f64) void {
    var state_vector = [_]f64{0} ** state.nx;
    for (tanks, 0..) |tank, k| {
        state_vector[state.sx(tank)] = lin_state[nl + 4 * k];
        state_vector[state.sy(tank)] = lin_state[nl + 4 * k + 1];
        state_vector[state.sxd(tank)] = lin_state[nl + 4 * k + 2];
        state_vector[state.syd(tank)] = lin_state[nl + 4 * k + 3];
    }
    const mass_props = mass.compute(.{ .p = params, .f = flags, .tR = -1, .h_ground = 0, .tg = -1 }, &state_vector);
    const VB = V3{ lin_state[0], lin_state[1], lin_state[2] };
    const body_rates = V3{ lin_state[3], lin_state[4], lin_state[5] };
    const ae = aeromodel.compute(params, VB, body_rates, mass_props.rcg, 100.0, .{ controls[0], controls[1], controls[2] }, &mods.Env.none);
    var rps = [_]f64{1} ** limits.max_props;
    for (params.prop[0..@intCast(params.n_prop)], 0..) |*pu, i| rps[i] = prop.equilibriumRps(params, pu, VB, controls[3]);
    const pr = prop.compute(params, VB, body_rates, mass_props.rcg, &rps, controls[3], controls[2], lin_state[7], 0.0);
    var force = ae.F + pr.F;
    var moment = ae.M + pr.M + pr.Mgyro;
    var slosh_rates = [_]f64{0} ** state.nx;
    const liquid = mass.slosh(params, &state_vector, force, body_rates, &mass_props, &slosh_rates);
    force += liquid.F;
    moment += liquid.M;
    const roll = fmath.sincos(lin_state[6]);
    const pitch = fmath.sincos(lin_state[7]);
    force += V3{ -pitch.s, pitch.c * roll.s, pitch.c * roll.c } * vec.splat(mass_props.m * limits.g0);
    const acc = force / vec.splat(mass_props.m) - vec.cross(body_rates, VB);
    const wd = vec.solve3(mass_props.I, moment - vec.cross(body_rates, vec.mul(mass_props.I, body_rates)));
    const qs_rc = body_rates[1] * roll.s + body_rates[2] * roll.c;
    const rigid_rates = [nl]f64{ acc[0], acc[1], acc[2], wd[0], wd[1], wd[2], body_rates[0] + qs_rc * pitch.s / pitch.c, body_rates[1] * roll.c - body_rates[2] * roll.s };
    @memcpy(rates[0..nl], &rigid_rates);
    for (tanks, 0..) |tank, k| {
        rates[nl + 4 * k] = slosh_rates[state.sx(tank)];
        rates[nl + 4 * k + 1] = slosh_rates[state.sy(tank)];
        rates[nl + 4 * k + 2] = slosh_rates[state.sxd(tank)];
        rates[nl + 4 * k + 3] = slosh_rates[state.syd(tank)];
    }
}

/// trima nivelado em `airspeed` como `linearize` (o líquido parado) e deriva A com os pêndulos do líquido soltos.
/// O equilíbrio de cada pêndulo é o da gravidade aparente no voo equilibrado (tan ηx = a_x / a_z, tan ηy = a_y / a_z,
/// da equação de `mass.slosh` com η̈ = η̇ = 0). Pede `params.slosh_on` ligado
pub fn linearizeSlosh(params: *const types.Params, flags: *const state.Flags, airspeed: f64) LinSloshModel {
    return linearizeSloshAt(params, flags, &linearize(params, flags, airspeed));
}

/// o mesmo em volta do equilíbrio de um modelo já linearizado (`linearize`, `linearizeAt`)
pub fn linearizeSloshAt(params: *const types.Params, flags: *const state.Flags, rigid_model: *const LinModel) LinSloshModel {
    var model = LinSloshModel{};
    const airspeed = rigid_model.V;
    model.ok = rigid_model.ok;
    var tanks: [limits.max_tanks]usize = undefined;
    const tank_count = sloshingTanks(params, &tanks);
    const count = nl + 4 * tank_count;
    model.n = @intCast(count);
    var x0 = [_]f64{0} ** nl_slosh;
    const rigid_state = rigid_model.equilibriumState();
    @memcpy(x0[0..nl], &rigid_state);
    const controls = [nu]f64{ rigid_model.de, rigid_model.da, rigid_model.dr, rigid_model.thr };
    // o pêndulo pendurado na gravidade aparente do equilíbrio: a força externa (sem o peso) é o que segura o avião
    const xz = [_]f64{0} ** state.nx;
    const mass_props = mass.compute(.{ .p = params, .f = flags, .tR = -1, .h_ground = 0, .tg = -1 }, &xz);
    const VB = V3{ x0[0], x0[1], x0[2] };
    const ae = aeromodel.compute(params, VB, vec.zero, mass_props.rcg, 100.0, .{ controls[0], controls[1], controls[2] }, &mods.Env.none);
    var rps = [_]f64{1} ** limits.max_props;
    for (params.prop[0..@intCast(params.n_prop)], 0..) |*pu, i| rps[i] = prop.equilibriumRps(params, pu, VB, controls[3]);
    const pr = prop.compute(params, VB, vec.zero, mass_props.rcg, &rps, controls[3], controls[2], x0[7], 0.0);
    const apparent = -(ae.F + pr.F) / vec.splat(mass_props.m);
    for (0..tank_count) |k| {
        x0[nl + 4 * k] = std.math.atan2(apparent[0], apparent[2]);
        x0[nl + 4 * k + 1] = std.math.atan2(apparent[1], apparent[2]);
    }
    var plus: [nl_slosh]f64 = undefined;
    var minus: [nl_slosh]f64 = undefined;
    for (0..count) |j| {
        const step: f64 = if (j < 3) 1e-4 * @max(airspeed, 1.0) else 1e-5;
        var xp = x0;
        var xm = x0;
        xp[j] += step;
        xm[j] -= step;
        withLiquid(params, flags, tanks[0..tank_count], &xp, controls, &plus);
        withLiquid(params, flags, tanks[0..tank_count], &xm, controls, &minus);
        for (0..count) |i| model.A[i * nl_slosh + j] = (plus[i] - minus[i]) / (2 * step);
    }
    return model;
}

/// resíduo |ẋ| no ponto de equilíbrio (para testes)
pub fn residual(params: *const types.Params, flags: *const state.Flags, lm: *const LinModel) f64 {
    const xz = [_]f64{0} ** state.nx;
    const mass_props = mass.compute(.{ .p = params, .f = flags, .tR = -1, .h_ground = 0, .tg = -1 }, &xz);
    const body = Body{ .ctx = .{ .p = params, .m = mass_props.m, .rcg = mass_props.rcg }, .inertia = mass_props.I };
    const rates = rigid(&body, lm.equilibriumState(), .{ lm.de, lm.da, lm.dr, lm.thr });
    var sum: f64 = 0;
    for (rates) |value| sum += @abs(value);
    return sum;
}
