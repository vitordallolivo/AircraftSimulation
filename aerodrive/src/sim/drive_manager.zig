//! drive_manager: dono da simulação durante o voo. A cada quadro avança o núcleo até o tempo do
//! quadro e entrega o que as telas precisam: pose da aeronave, comandos das superfícies (δe, δa,
//! δr, acelerador), rotação das hélices, sloshing, carga LAPES e o estado do voo.
//!
//! Quem comanda as superfícies (`setMode`, troca a qualquer momento, sem tranco):
//!   manual      (padrão) os comandos de `setCommands` (controle, já com as curvas) vão direto ao núcleo
//!   autopilot   o piloto automático do núcleo segue o percurso do avião (decolagem, curvas,
//!               passagem LAPES e pouso — o mesmo percurso padrão da GUI), com a mesma calibração
//! `dropPayload` solta a carga LAPES agora (se houver).
//!
//! O tempo ("Fix Your Timestep", Glenn Fiedler, Gaffer on Games, 2004): `advance` recebe o tempo do quadro da tela,
//! junta num acumulador e avança a física em tiques fixos (`Numerics.drive_tick_rate`, 120 por segundo). Os comandos
//! são lidos uma vez por tique (`Pilot.command`), então o mesmo manche dá o mesmo voo em qualquer fps. Mais de
//! `drive_max_ticks` tiques num quadro: o resto é descartado e o voo fica marcado como atrasado (nunca acelera para
//! alcançar). A tela desenha um tique atrás, entre os dois últimos estados (`shown`): posição em linha reta, atitude
//! pelo slerp do quatérnio e hélices pelo rpm vezes o tempo.
const std = @import("std");
const core = @import("aerosim");
const model = @import("aircraft").aircraft;
const params = @import("aircraft").params;
const pose = @import("../gfx/pose.zig");
const v3 = @import("aircraft").vec3;
const fz = @import("aircraft").fuzz;
const session = @import("session.zig");

const types = core.types;
const limits = core.limits;

pub const Mode = session.Mode;

/// comandos de quem pilota (rad e 0..1)
pub const Commands = struct { de: f64 = 0, da: f64 = 0, dr: f64 = 0, thr: f64 = 0 };

/// quem pilota, tique a tique (a API do tempo real): `command` dá os comandos do tique (nulo: os de antes ficam) e
/// `ticked` recebe o estado logo depois dele (o rastro, a gravação)
pub const Pilot = struct {
    context: *anyopaque,
    command: *const fn (context: *anyopaque, tick_seconds: f64) ?Commands,
    ticked: *const fn (context: *anyopaque, frame: *const Frame, row: ?*const types.LogRow) void,
};

pub const Phase = enum { ground_run, flying, landed, crashed, timeout };

/// o que sai a cada quadro
pub const Frame = struct {
    t: f64 = 0,
    pos_ned: v3.V3 = .{ 0, 0, 0 }, // n, e, d
    phi: f64 = 0,
    theta: f64 = 0,
    psi: f64 = 0,
    Va: f64 = 0,
    thr: f64 = 0,
    seg: usize = 0,
    drive: pose.DriveState = .{}, // comandos das superfícies + hélices + líquido + carga
    payload_ned: ?v3.V3 = null, // carga solta (no mundo)
    phase: Phase = .ground_run,
    mode: Mode = .manual,
    rpm: f64 = 0, // do primeiro motor
    unit_rpm: [pose.max_units]f64 = @splat(0), // de cada motor (a hélice desenhada entre dois tiques)
    current: f64 = 0, // A (bateria)
    energy_wh: f64 = 0,
    alpha: f64 = 0,
    nz: f64 = 1,
    h_ground: f64 = 0, // altura do terreno embaixo (mesa/plataforma)
};

pub const DriveManager = struct {
    gpa: std.mem.Allocator,
    inst: *core.runner.Instance,
    info: params.Info,
    mode: Mode = .manual,
    reset_error: []const u8 = "", // por que o núcleo não pôs o avião na pista (vazio: pôs)
    t: f64 = 0,
    last: ?types.LogRow = null,
    frame: Frame = .{},
    status: core.runner.Status = .chunk,
    buf: [256]types.LogRow = undefined,
    prop_angle: [pose.max_units]f64 = @splat(0),
    n_seg: usize = 0,
    // o tempo real (`advance`)
    tick_seconds: f64 = 0, // 1 / Numerics.drive_tick_rate
    max_ticks: usize = 0, // Numerics.drive_max_ticks
    accumulator: f64 = 0, // tempo da tela ainda não simulado (s), sempre menor que um tique
    previous: Frame = .{}, // o estado do tique de antes (a tela desenha entre ele e `frame`)
    shown: Frame = .{}, // o que a tela desenha neste quadro
    behind_at: ?f64 = null, // o tempo da física em que um atraso foi descartado pela última vez

    /// monta e calibra a simulação do avião e põe na pista
    pub fn init(gpa: std.mem.Allocator, ac: *const model.Aircraft, diag: *model.Diag, mode: Mode) !DriveManager {
        const inst = try gpa.create(core.runner.Instance);
        errdefer gpa.destroy(inst);
        inst.* = .{};
        const info = try params.setup(ac, inst, diag);
        inst.p.dtlog = 0.005; // várias linhas por quadro (o último estado é o do fim do quadro)
        core.runner.configure(inst) catch return error.CoreConfig;
        const refinement = &ac.numerics;
        const rate = if (std.math.isFinite(refinement.drive_tick_rate) and refinement.drive_tick_rate > 0) refinement.drive_tick_rate else (core.numerics.Numerics{}).drive_tick_rate;
        var dm: DriveManager = .{
            .gpa = gpa,
            .inst = inst,
            .info = info,
            .n_seg = @intCast(inst.p.n_seg),
            .mode = mode,
            .tick_seconds = 1 / rate,
            .max_ticks = @max(1, core.numerics.count(refinement.drive_max_ticks)),
        };
        dm.restart() catch |e| {
            diag.set("{s}", .{dm.reset_error});
            return e;
        };
        return dm;
    }

    pub fn deinit(dm: *DriveManager) void {
        dm.gpa.destroy(dm.inst);
    }

    pub fn restart(dm: *DriveManager) !void {
        dm.inst.p.pilot = .{ .manual = @intFromBool(dm.mode == .manual) };
        core.runner.resetGround(dm.inst) catch |e| {
            dm.reset_error = core.runner.stateText(e);
            return error.CoreConfig;
        };
        dm.reset_error = "";
        dm.t = 0;
        dm.last = null;
        dm.status = .chunk;
        dm.prop_angle = @splat(0);
        dm.frame = .{};
        dm.accumulator = 0;
        dm.previous = .{};
        dm.shown = .{};
        dm.behind_at = null;
    }

    /// troca quem pilota; para o automático, o núcleo assume do estado atual sem tranco
    pub fn setMode(dm: *DriveManager, m: Mode) void {
        if (m == dm.mode) return;
        dm.mode = m;
        switch (m) {
            .autopilot => core.runner.handover(dm.inst),
            .manual => {
                const f = dm.frame;
                dm.inst.p.pilot.manual = 1;
                dm.setCommands(.{ .de = f.drive.de, .da = f.drive.da, .dr = f.drive.dr, .thr = f.thr });
            },
        }
    }

    pub fn toggleMode(dm: *DriveManager) void {
        dm.setMode(if (dm.mode == .manual) .autopilot else .manual);
    }

    /// comandos do controle (só valem no manual); não finitos viram 0, o núcleo satura
    pub fn setCommands(dm: *DriveManager, c: Commands) void {
        const ok = struct {
            fn f(v: f64) f64 {
                return if (std.math.isFinite(v)) v else 0;
            }
        }.f;
        const pl = &dm.inst.p.pilot;
        pl.de = ok(c.de);
        pl.da = ok(c.da);
        pl.dr = ok(c.dr);
        pl.thr = std.math.clamp(ok(c.thr), 0, 1);
    }

    pub fn hasPayload(dm: *const DriveManager) bool {
        return dm.inst.p.payload.enabled != 0;
    }

    /// solta a carga LAPES agora (nada se não tiver ou já soltou)
    pub fn dropPayload(dm: *DriveManager) void {
        if (dm.hasPayload()) dm.inst.p.pilot.drop = 1;
    }

    pub fn finished(dm: *const DriveManager) bool {
        return switch (dm.status) {
            .completed, .crashed, .timeout, .not_ready => true,
            else => false,
        };
    }

    /// avança `dt` segundos de simulação (o quadro); devolve o estado no fim dele
    pub fn step(dm: *DriveManager, dt_in: f64) *const Frame {
        const dt = if (std.math.isFinite(dt_in)) std.math.clamp(dt_in, 0, 0.25) else 0;
        if (dt > 0 and !dm.finished()) {
            const t_target = dm.t + dt;
            var guard: usize = 0;
            while (guard < 64) : (guard += 1) { // o registro pode encher antes do fim do quadro
                var n: usize = 0;
                dm.status = core.runner.run(dm.inst, t_target, &dm.buf, &n);
                if (n > 0) dm.last = dm.buf[n - 1];
                if (dm.status != .buffer_full) break;
            }
            dm.t = t_target;
            if (dm.last) |row| {
                for (0..@min(pose.max_units, limits.max_props)) |i| { // rpm -> ângulo da pá (rad)
                    dm.prop_angle[i] += row.rpm[i] * 2 * std.math.pi / 60.0 * dt;
                    dm.prop_angle[i] = @mod(dm.prop_angle[i], 2 * std.math.pi);
                }
            }
        }
        dm.updateFrame();
        dm.shown = dm.frame; // fora do `advance` (pista, fotos, testes) a tela mostra o estado do fim do passo
        return &dm.frame;
    }

    /// o tempo real: junta `frame_seconds` da tela, avança a física em tiques fixos (comandos de `pilot` em cada um)
    /// e devolve o estado a desenhar, um tique atrás, entre os dois últimos tiques
    pub fn advance(dm: *DriveManager, frame_seconds: f64, pilot: Pilot) *const Frame {
        if (dm.last == null) { // o primeiro quadro: o estado na pista, sem avançar
            _ = dm.step(0);
            dm.previous = dm.frame;
        }
        if (std.math.isFinite(frame_seconds) and frame_seconds > 0) dm.accumulator += frame_seconds;
        var ticks: usize = 0;
        while (dm.accumulator >= dm.tick_seconds and !dm.finished()) : (ticks += 1) {
            if (ticks == dm.max_ticks) { // a máquina não aguenta: o resto do atraso se perde
                dm.accumulator = 0;
                dm.behind_at = dm.t;
                break;
            }
            if (pilot.command(pilot.context, dm.tick_seconds)) |commands| dm.setCommands(commands);
            dm.previous = dm.frame;
            const after = dm.step(dm.tick_seconds);
            pilot.ticked(pilot.context, after, if (dm.last) |*row| row else null);
            dm.accumulator -= dm.tick_seconds;
        }
        if (dm.finished()) dm.accumulator = 0;
        dm.shown = blend(&dm.previous, &dm.frame, dm.accumulator / dm.tick_seconds, dm.tick_seconds);
        return &dm.shown;
    }

    fn updateFrame(dm: *DriveManager) void {
        const row = dm.last orelse return;
        const ev = &dm.inst.r.ev;
        var f: Frame = .{
            .t = row.t,
            .pos_ned = .{ row.n, row.e, -row.h },
            .phi = row.phi,
            .theta = row.theta,
            .psi = row.psi,
            .Va = row.Va,
            .thr = row.thr,
            .seg = @intFromFloat(std.math.clamp(row.seg, 0, 1e6)),
        };
        f.drive = .{ .de = row.de, .da = row.da, .dr = row.dr, .prop_angle = dm.prop_angle, .payload_released = ev.trel > 0 };
        for (0..@min(pose.max_tanks, limits.max_tanks)) |i| f.drive.slosh_tilt[i] = .{ row.slosh_y[i], -row.slosh_x[i] };
        if (ev.trel > 0) f.payload_ned = .{ row.pk_n, row.pk_e, -row.pk_h };
        f.mode = dm.mode;
        f.rpm = row.rpm[0];
        for (0..@min(pose.max_units, limits.max_props)) |i| f.unit_rpm[i] = row.rpm[i];
        f.current = row.Ibat;
        f.energy_wh = row.E;
        f.alpha = row.alpha;
        f.nz = row.nz;
        f.h_ground = row.hgnd;
        f.phase = switch (dm.status) {
            .crashed => .crashed,
            .timeout => .timeout,
            .completed => .landed,
            else => if (ev.tLO > 0) .flying else .ground_run,
        };
        dm.frame = f;
    }
};

/// o ponto a uma fração `fraction` do caminho reto de `start` a `end`
fn lerp(start: v3.V3, end: v3.V3, fraction: f64) v3.V3 {
    var point: v3.V3 = undefined;
    for (&point, start, end) |*component, from, to| component.* = from + (to - from) * fraction;
    return point;
}

/// o estado a uma fração `fraction` (0 a 1) do tique entre `before` e `after`: posição e carga em linha reta, atitude
/// pelo slerp (sem o salto de ±180° da média dos ângulos), hélices girando pelo rpm do tique; o resto é o de `after`
pub fn blend(before: *const Frame, after: *const Frame, fraction_in: f64, tick_seconds: f64) Frame {
    const fraction = std.math.clamp(fraction_in, 0, 1);
    var shown = after.*;
    shown.t = before.t + (after.t - before.t) * fraction;
    shown.pos_ned = lerp(before.pos_ned, after.pos_ned, fraction);
    const attitude = core.rotation.blendEuler(
        .{ .roll = before.phi, .pitch = before.theta, .yaw = before.psi },
        .{ .roll = after.phi, .pitch = after.theta, .yaw = after.psi },
        fraction,
    );
    shown.phi = attitude.roll;
    shown.theta = attitude.pitch;
    shown.psi = attitude.yaw;
    if (before.payload_ned) |start| if (after.payload_ned) |end| {
        shown.payload_ned = lerp(start, end, fraction);
    };
    // a hélice: o ângulo do tique de antes mais o que ela gira até aqui (o ângulo do tique de depois menos o de antes
    // pode ter dado mais de meia volta, e a média giraria para trás)
    for (&shown.drive.prop_angle, before.drive.prop_angle, after.unit_rpm) |*angle, start, rpm| {
        angle.* = @mod(start + rpm * 2 * std.math.pi / 60.0 * tick_seconds * fraction, 2 * std.math.pi);
    }
    return shown;
}

// ------------------------------------------------------------------ testes
const testing = std.testing;

test "piloto automático: o Convencional decola do chão, sobe e segue o percurso" {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, "../data/aircraft/Convencional_original.aero", testing.allocator, .limited(1 << 24));
    defer testing.allocator.free(bytes);
    var d: model.Diag = .{};
    var l = try model.parse(testing.allocator, bytes, &d);
    defer l.deinit();
    var dm = try DriveManager.init(testing.allocator, &l.ac, &d, .autopilot);
    defer dm.deinit();
    var max_h: f64 = 0;
    var moved_de = false;
    for (0..60 * 40) |_| { // 40 s a 60 quadros por segundo
        const f = dm.step(1.0 / 60.0);
        max_h = @max(max_h, -f.pos_ned[2]);
        if (@abs(f.drive.de) > 0.01) moved_de = true;
        if (dm.finished()) break;
    }
    try testing.expect(dm.frame.phase == .flying);
    try testing.expect(max_h > 10); // subiu para a altura do circuito (15 m)
    try testing.expect(dm.frame.seg >= 1); // passou da perna de decolagem
    try testing.expect(moved_de); // o piloto mexeu no profundor
    try testing.expectApproxEqAbs(@as(f64, 40), dm.t, 1e-6);
}

test "manual: acelerador cheio e profundor cabrando decola; trocar para o automático segue voando" {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, "../data/aircraft/Convencional_original.aero", testing.allocator, .limited(1 << 24));
    defer testing.allocator.free(bytes);
    var d: model.Diag = .{};
    var l = try model.parse(testing.allocator, bytes, &d);
    defer l.deinit();
    var dm = try DriveManager.init(testing.allocator, &l.ac, &d, .manual);
    defer dm.deinit();
    var t: f64 = 0;
    while (t < 12) : (t += 1.0 / 60.0) { // corrida a pleno, puxa o manche depois de 4 s e alivia no ar
        const pull: f64 = if (t < 4) 0 else if (dm.frame.phase == .flying and -dm.frame.pos_ned[2] > 0.5) -2 else -8;
        dm.setCommands(.{ .thr = 1, .de = std.math.degreesToRadians(pull) });
        _ = dm.step(1.0 / 60.0);
    }
    try testing.expect(dm.frame.phase == .flying and -dm.frame.pos_ned[2] > 2);
    try testing.expectApproxEqAbs(@as(f64, 1), dm.frame.thr, 1e-9);
    dm.setMode(.autopilot);
    while (t < 40) : (t += 1.0 / 60.0) _ = dm.step(1.0 / 60.0);
    try testing.expect(dm.frame.phase == .flying and -dm.frame.pos_ned[2] > 5);
    try testing.expect(dm.frame.mode == .autopilot);
}

var fuzz_ac: ?model.Loaded = null;

fn fuzzSteps(_: void, src: *fz.Src) anyerror!void {
    // sequência qualquer de passos (NaN, negativos, enormes, reinícios): estado sempre finito
    if (fuzz_ac == null) {
        const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, "../data/aircraft/Asa_voadora.aero", testing.allocator, .limited(1 << 24));
        defer testing.allocator.free(bytes);
        var d: model.Diag = .{};
        fuzz_ac = try model.parse(std.heap.page_allocator, bytes, &d);
    }
    var d: model.Diag = .{};
    var dm = try DriveManager.init(testing.allocator, &fuzz_ac.?.ac, &d, if (src.boolean()) .manual else .autopilot);
    defer dm.deinit();
    while (!src.chance(40)) {
        if (src.chance(30)) try dm.restart();
        if (src.chance(15)) dm.toggleMode();
        if (src.chance(20)) dm.dropPayload();
        dm.setCommands(.{ .de = src.any(), .da = src.mostly(-0.3, 0.3), .dr = src.any(), .thr = src.any() });
        const f = dm.step(if (src.chance(6)) src.any() else src.range(0, 0.05));
        try testing.expect(v3.finite(f.pos_ned) and std.math.isFinite(f.drive.de));
        try testing.expect(dm.t >= 0 and std.math.isFinite(dm.t));
    }
}

test "fuzz: passos do drive_manager" {
    try fz.checkScaled({}, fuzzSteps, .{}, 40); // cada caso calibra um avião
}

test "efeito solo pela imagem no VLM: a tabela sai na configuração e o Convencional decola" {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, "../data/aircraft/Convencional_original.aero", testing.allocator, .limited(1 << 24));
    defer testing.allocator.free(bytes);
    var d: model.Diag = .{};
    var l = try model.parse(testing.allocator, bytes, &d);
    defer l.deinit();
    const list = [_]model.Modifier{.{ .kind = "solo.vlm_imagem" }};
    l.ac.modifiers = &list;
    var dm = try DriveManager.init(testing.allocator, &l.ac, &d, .autopilot);
    defer dm.deinit();
    const table = &dm.inst.p.ground_table;
    try testing.expect(dm.inst.p.ground == .vlm_image and table.n_height > 0);
    // perto do chão: mais C_L, menos induzido e o nariz para baixo (a cauda sai do downwash); longe, quase nada
    const near = core.modifiers.ground.lookup(table, table.height[0], 4 * std.math.pi / 180.0);
    try testing.expect(near.lift > 0.05 and near.induced < 0.8 and near.moment < -0.03);
    const far = core.modifiers.ground.lookup(table, table.height[table.height.len - 1], 4 * std.math.pi / 180.0);
    try testing.expect(@abs(far.lift) < 1e-3 and @abs(far.induced - 1) < 1e-2);
    for (0..60 * 20) |_| _ = dm.step(1.0 / 60.0);
    try testing.expect(dm.frame.phase == .flying);
}

/// a distância (m) do Convencional na pista até sair do chão, com a lista de modifiers `modifiers`
fn liftoffDistance(modifiers: []const model.Modifier) !f64 {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, "../data/aircraft/Convencional_original.aero", testing.allocator, .limited(1 << 24));
    defer testing.allocator.free(bytes);
    var d: model.Diag = .{};
    var l = try model.parse(testing.allocator, bytes, &d);
    defer l.deinit();
    l.ac.modifiers = modifiers;
    var dm = try DriveManager.init(testing.allocator, &l.ac, &d, .autopilot);
    defer dm.deinit();
    for (0..60 * 30) |_| {
        const frame = dm.step(1.0 / 60.0);
        if (frame.phase == .flying) return @sqrt(frame.pos_ned[0] * frame.pos_ned[0] + frame.pos_ned[1] * frame.pos_ned[1]);
    }
    return error.NeverFlew;
}

test "efeito solo pela imagem no VLM: a cauda no chão atrasa a rotação, mas o profundor na tabela a recupera" {
    // o McCormick só corta o induzido; o VLM vê também a cauda perder o downwash e ganhar sustentação perto do chão
    // (ΔC_m de −0,04 a −0,2 no Convencional parado, da ordem de −V_h a_t Δε com Δε ~ ε/2). A rotação pede mais
    // profundor e a corrida cresce (51,6 m → 92,7 m em 2026-11-12; sem o termo do profundor na tabela eram ~125 m)
    const mccormick = try liftoffDistance(&.{});
    const imaged = try liftoffDistance(&.{.{ .kind = "solo.vlm_imagem" }});
    try testing.expect(imaged > mccormick);
    try testing.expect(imaged < 2 * mccormick);
}
