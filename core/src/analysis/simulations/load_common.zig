//! O que as subabas de Cargas e de Estruturas tiram do avião aberto, uma vez por rodada: a instância do núcleo montada,
//! a massa, as referências (S, c̄, b), a densidade e a curva C_L × α do avião inteiro. Nada disso é campo de Cargas:
//! vem da Montagem e dos métodos que já existem (a sonda da Estabilidade, `core.static_stability.Probe`).
const std = @import("std");
const core = @import("aerosim");
const aircraft_model = @import("aircraft_model");
const simulation = @import("contract");

const params_mod = aircraft_model.params;
pub const gravity = core.constants.gravity;

/// o avião no núcleo e o que as cargas pedem dele
pub const Plane = struct {
    instance: *core.runner.Instance,
    mass: f64,
    area: f64,
    chord: f64,
    span: f64,
    density: f64,
    center: core.vec.V3, // o CG no corpo

    /// W/S (N/m²)
    pub fn wingLoading(plane: Plane) f64 {
        return plane.mass * gravity / plane.area;
    }
};

/// uma instância nova do núcleo com o avião da rodada (cada voo começa de uma); falha com a mensagem na tela
pub fn freshInstance(run: *simulation.Run) !*core.runner.Instance {
    const instance = try run.memory().create(core.runner.Instance);
    instance.* = .{};
    var diagnosis: aircraft_model.aircraft.Diag = .{};
    params_mod.fill(run.aircraft, &instance.p, &diagnosis) catch |err| {
        run.fail("o avião não montou no núcleo: {s} ({s})", .{ diagnosis.text(), @errorName(err) });
        return err;
    };
    core.runner.configure(instance) catch |err| {
        run.fail("o núcleo recusou a configuração ({s})", .{@errorName(err)});
        return err;
    };
    return instance;
}

/// monta o avião da rodada no núcleo; falha com a mensagem na tela
pub fn build(run: *simulation.Run) !Plane {
    const aircraft = run.aircraft;
    const instance = try freshInstance(run);
    const context = core.trim.Ctx.init(&instance.p, &instance.r.f);
    const references = params_mod.references(aircraft);
    return .{
        .instance = instance,
        .mass = context.m,
        .area = references[0],
        .chord = references[1],
        .span = references[2],
        .density = aircraft.environment.rho,
        .center = context.rcg,
    };
}

/// a curva C_L × α do avião inteiro sem trimar: o máximo, o mínimo e a inclinação (/rad)
pub const LiftCurve = struct { max: f64, min: f64, slope: f64 };

/// a curva C_L do avião a V, pela sonda da Estabilidade (`Probe.liftMax`, `liftMin`, `liftSlope`), com o profundor
/// em zero
pub fn liftCurve(run: *const simulation.Run, plane: Plane, airspeed: f64) LiftCurve {
    const wing = aircraft_model.derived.Model.derive(run.aircraft).wing;
    const probe = core.static_stability.Probe.init(plane.instance, if (wing) |mean| mean.x_leading else 0);
    return .{ .max = probe.liftMax(airspeed, 0), .min = probe.liftMin(airspeed, 0), .slope = probe.liftSlope(airspeed) };
}

/// o texto de um número na memória da rodada
pub fn text(memory: std.mem.Allocator, comptime format: []const u8, args: anytype) ![]const u8 {
    return std.fmt.allocPrint(memory, format, args);
}
