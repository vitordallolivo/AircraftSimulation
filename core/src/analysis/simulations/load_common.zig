//! O que as subabas de Cargas e de Estruturas tiram do avião aberto, uma vez por rodada: a instância do núcleo montada,
//! a massa, as referências (S, c̄, b), a densidade e a curva C_L × α do avião inteiro sem trimar (a inclinação, o
//! máximo e o mínimo de uma varredura de α cujos limites e passo são campos da aba).
const std = @import("std");
const core = @import("aerosim");
const aircraft_model = @import("aircraft_model");
const simulation = @import("contract");

const params_mod = aircraft_model.params;
const rad = std.math.pi / 180.0;
pub const gravity = core.constants.gravity;

/// a varredura de α da curva C_L do avião (campos "cl_*" de cada aba)
pub const Sweep = struct {
    first: f64 = -10, // °
    last: f64 = 20,
    step: f64 = 0.5,
    speed: f64 = 15, // m/s
    slope_first: f64 = -2, // a reta de C_Lα vai de `slope_first` a `slope_last`
    slope_last: f64 = 6,
};

/// os campos da varredura, no grupo `group`
pub fn sweepParams(comptime group: []const u8) [6]simulation.Param {
    return .{
        .{ .key = "cl_first", .label = "α inicial", .default = .{ .number = -10 }, .minimum = -30, .maximum = 0, .unit = "°", .group = group },
        .{ .key = "cl_last", .label = "α final", .default = .{ .number = 20 }, .minimum = 0, .maximum = 40, .unit = "°", .group = group },
        .{ .key = "cl_step", .label = "passo de α", .default = .{ .number = 0.5 }, .minimum = 0.05, .maximum = 5, .unit = "°", .group = group },
        .{ .key = "cl_speed", .label = "V da varredura", .default = .{ .number = 15 }, .minimum = 2, .maximum = 100, .unit = "m/s", .group = group },
        .{ .key = "cl_slope_first", .label = "C_Lα de", .default = .{ .number = -2 }, .minimum = -20, .maximum = 20, .unit = "°", .group = group },
        .{ .key = "cl_slope_last", .label = "C_Lα até", .default = .{ .number = 6 }, .minimum = -20, .maximum = 20, .unit = "°", .group = group },
    };
}

/// a varredura lida dos campos
pub fn sweepFrom(values: simulation.Values) Sweep {
    return .{
        .first = values.number("cl_first", -10),
        .last = values.number("cl_last", 20),
        .step = @max(values.number("cl_step", 0.5), 0.01),
        .speed = values.number("cl_speed", 15),
        .slope_first = values.number("cl_slope_first", -2),
        .slope_last = values.number("cl_slope_last", 6),
    };
}

/// o que o avião aberto já diz, sem montar o núcleo: os valores iniciais dos campos (o usuário pode trocar)
pub const Known = struct {
    mass: f64 = 0, // kg, a soma dos itens de massa (`derived.Model`)
    density: f64 = 0, // kg/m³, a do ambiente do avião
    /// o curso de cada comando (graus), do arquivo; 0 sem curso
    elevator_travel: f64 = 0,
    aileron_travel: f64 = 0,
    rudder_travel: f64 = 0,

    /// do avião `aircraft` (zeros sem avião)
    pub fn of(aircraft: ?*const simulation.Aircraft) Known {
        const plane = aircraft orelse return .{};
        const derived = aircraft_model.derived;
        return .{
            .mass = derived.Model.derive(plane).mass,
            .density = plane.environment.rho,
            .elevator_travel = derived.commandTravel(plane, .pitch) orelse 0,
            .aileron_travel = derived.commandTravel(plane, .roll) orelse 0,
            .rudder_travel = derived.commandTravel(plane, .yaw) orelse 0,
        };
    }
};

/// o avião no núcleo e o que as cargas pedem dele
pub const Plane = struct {
    instance: *core.runner.Instance,
    mass: f64,
    area: f64,
    chord: f64,
    span: f64,
    density: f64,
    center: core.vec.V3, // o CG no corpo
    lift_slope: f64 = 0, // /rad
    lift_max: f64 = 0,
    lift_min: f64 = 0,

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

/// monta o avião da rodada no núcleo e varre C_L × α; falha com a mensagem na tela
pub fn build(run: *simulation.Run, sweep: Sweep) !Plane {
    const aircraft = run.aircraft;
    const instance = try freshInstance(run);
    const context = core.trim.Ctx.init(&instance.p, &instance.r.f);
    const references = params_mod.references(aircraft);
    var plane: Plane = .{
        .instance = instance,
        .mass = context.m,
        .area = references[0],
        .chord = references[1],
        .span = references[2],
        .density = aircraft.environment.rho,
        .center = context.rcg,
    };
    // C_L × α: o máximo e o mínimo da varredura e a reta de mínimos quadrados entre slope_first e slope_last
    var lift_max = -std.math.inf(f64);
    var lift_min = std.math.inf(f64);
    var sx: f64 = 0;
    var sy: f64 = 0;
    var sxx: f64 = 0;
    var sxy: f64 = 0;
    var count: f64 = 0;
    var alpha = sweep.first;
    while (alpha <= sweep.last + 1e-9) : (alpha += sweep.step) {
        const coefficients = core.aero.coeffs(&instance.p, sweep.speed, alpha * rad, 0, context.rcg, .{ 0, 0, 0 });
        lift_max = @max(lift_max, coefficients.CL);
        lift_min = @min(lift_min, coefficients.CL);
        if (alpha < sweep.slope_first - 1e-9 or alpha > sweep.slope_last + 1e-9) continue;
        const x = alpha * rad;
        sx += x;
        sy += coefficients.CL;
        sxx += x * x;
        sxy += x * coefficients.CL;
        count += 1;
    }
    plane.lift_max = lift_max;
    plane.lift_min = lift_min;
    if (count >= 2) plane.lift_slope = (count * sxy - sx * sy) / (count * sxx - sx * sx);
    return plane;
}

/// o texto de um número na memória da rodada
pub fn text(memory: std.mem.Allocator, comptime format: []const u8, args: anytype) ![]const u8 {
    return std.fmt.allocPrint(memory, format, args);
}
