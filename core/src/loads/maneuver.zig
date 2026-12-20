//! Manobras no voo 6GDL para os casos de carga: o avião sai equilibrado em voo reto, a entrada da manobra
//! (`cases.ManeuverKind`: degrau ou rampa de profundor, aileron ou leme, leme de volta ao neutro, rajada vertical ou
//! lateral 1 − cos) começa em `start` segundos, e o voo segue até `span`. O fator de carga, α, β e as taxas saem do log
//! do núcleo (`types.LogRow`), e os picos viram casos (`cases.peaks`, `cases.fromPeaks`).
//!
//! É o que o relatório de Cargas da Albatroz (Micro 2026) fez em MATLAB para montar o V-n final, com a dinâmica de
//! corpo rígido de Stevens, Lewis e Johnson (*Aircraft Control and Simulation*, 3ª ed., 2015). Aqui o voo é o do
//! núcleo: a partida e o líquido são os de `sim/gust.zig` (equilíbrio completo, pêndulos de Abramson parados); só os
//! comandos mudam no tempo, em passos de `control_step`.
const std = @import("std");
const types = @import("../types.zig");
const runner = @import("../sim/runner.zig");
const gust = @import("../sim/gust.zig");
const cases = @import("cases.zig");

pub const Error = gust.Error;

/// o passo em que os comandos são atualizados (s): a rampa mais rápida que se vê bem
pub const control_step = 0.01;

/// os comandos de equilíbrio com que o voo começou (rad), a base de toda entrada
pub const Trim = struct { elevator: f64 = 0, aileron: f64 = 0, rudder: f64 = 0 };

/// prepara o voo da manobra no avião de `inst` e devolve os comandos de equilíbrio
pub fn begin(inst: *runner.Instance, maneuver: cases.Maneuver) Error!Trim {
    const is_vertical = maneuver.kind == .gust_vertical;
    const is_lateral = maneuver.kind == .gust_lateral;
    try gust.begin(inst, .{
        .airspeed = maneuver.speed,
        .vertical = if (is_vertical) maneuver.amplitude else 0,
        .lateral = if (is_lateral) maneuver.amplitude else 0,
        .duration = maneuver.gust_length,
        .start = maneuver.start,
        .span = maneuver.span,
        .settle = false,
        .liquid_free = maneuver.liquid_free != 0,
    });
    const pilot = inst.p.pilot;
    return .{ .elevator = pilot.de, .aileron = pilot.da, .rudder = pilot.dr };
}

/// a fração da entrada no instante `time` (0 antes, sobe em `rise` segundos, fica `hold` segundos e volta a 0 em
/// `rise`); `rudder_return` é o contrário: fica cheia desde o começo e volta a 0 em `start + hold`
pub fn fraction(maneuver: cases.Maneuver, time: f64) f64 {
    const ramp = @max(maneuver.rise, 1e-9);
    if (maneuver.kind == .rudder_return) {
        const release = maneuver.start + maneuver.hold;
        if (time < release) return 1;
        return std.math.clamp(1 - (time - release) / ramp, 0, 1);
    }
    if (time < maneuver.start) return 0;
    const up = std.math.clamp((time - maneuver.start) / ramp, 0, 1);
    const end = maneuver.start + maneuver.rise + maneuver.hold;
    if (time < end) return up;
    return std.math.clamp(1 - (time - end) / ramp, 0, 1);
}

/// põe os comandos do instante `time` no piloto do avião
fn command(inst: *runner.Instance, maneuver: cases.Maneuver, trim: Trim, time: f64) void {
    const pilot = &inst.p.pilot;
    pilot.de = trim.elevator;
    pilot.da = trim.aileron;
    pilot.dr = trim.rudder;
    const offset = maneuver.amplitude * fraction(maneuver, time);
    switch (maneuver.kind) {
        .elevator_step => pilot.de = trim.elevator + offset,
        .aileron_step => pilot.da = trim.aileron + offset,
        .rudder_step, .rudder_return => pilot.dr = trim.rudder + offset,
        .gust_vertical, .gust_lateral => {},
    }
}

/// avança até `seconds` segundos de voo (uma fatia, para a tela não parar), somando as linhas em `log` a partir de
/// `rows`; verdadeiro quando a manobra acabou
pub fn advance(inst: *runner.Instance, maneuver: cases.Maneuver, trim: Trim, log: []types.LogRow, rows: *usize, seconds: f64) Error!bool {
    const until = @min(inst.r.t + seconds, maneuver.span);
    while (inst.r.t < until - 1e-9) {
        command(inst, maneuver, trim, inst.r.t);
        var count: usize = 0;
        const status = runner.run(inst, @min(inst.r.t + control_step, until) + 1e-9, log[rows.*..], &count);
        rows.* += count;
        switch (status) {
            .chunk => {},
            .buffer_full => return error.BufferFull,
            else => return true,
        }
    }
    return inst.r.t >= maneuver.span - 1e-9;
}

/// a manobra inteira de uma vez (quem já está numa thread); devolve quantas linhas escreveu
pub fn fly(inst: *runner.Instance, maneuver: cases.Maneuver, log: []types.LogRow) Error!usize {
    const trim = try begin(inst, maneuver);
    var rows: usize = 0;
    while (!try advance(inst, maneuver, trim, log, &rows, maneuver.span)) {}
    return rows;
}

/// as amostras que `cases.peaks` lê, tiradas do log (o fator de carga é o `nz` do log)
pub fn samples(log: []const types.LogRow, out: []cases.Sample) []cases.Sample {
    const count = @min(log.len, out.len);
    for (log[0..count], out[0..count]) |row, *sample| sample.* = .{
        .time = row.t,
        .load_factor = row.nz,
        .speed = row.Va,
        .alpha = row.alpha,
        .beta = row.beta,
        .roll_rate = row.p,
        .pitch_rate = row.q,
        .yaw_rate = row.r,
        .elevator = row.de,
        .aileron = row.da,
        .rudder = row.dr,
    };
    return out[0..count];
}

/// os casos de uma manobra voada: os picos depois do começo da entrada; no rolamento o n do caso é pelo menos o da
/// norma (⅔ n_max: o voo aqui parte do nivelado)
pub fn toCases(maneuver: cases.Maneuver, log: []const types.LogRow, scratch: []cases.Sample, mass: f64, density: f64, safety_factor: f64, out: []cases.Case) usize {
    const list = samples(log, scratch);
    const found = cases.peaks(list, if (maneuver.kind == .rudder_return) 0 else maneuver.start);
    const count = cases.fromPeaks(maneuver, found, mass, density, safety_factor, out);
    if (count > 0 and maneuver.load_factor > out[0].load_factor) {
        out[0].load_factor = maneuver.load_factor;
        out[0].ultimate = maneuver.load_factor * safety_factor;
    }
    return count;
}
