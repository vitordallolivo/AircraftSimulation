//! O CG por extenso: onde ele está e até onde pode ir (a régua e a tabela das posições) e tudo o que muda quando ele
//! anda em x ou em z (distâncias, coeficientes, equilíbrio e rotação), uma coluna por posição.
//!
//! x_CG é uma razão da CMA, do bordo de ataque para trás, z_CG é do chão para cima
//! e as distâncias são em metros a partir do CG. A conta de cada coluna é a do núcleo
//! (`static_stability.centerEffects`). Os x_CG estudados ficam no `Store` do documento, e é deles que a Decolagem
//! (Desempenho) tira os que testa.
const std = @import("std");
const core = @import("aerosim");
const simulation = @import("contract");

const sizing = core.static_stability;
const Table = simulation.Table;
const deg = 180.0 / std.math.pi;

/// os x_CG que o Avião montado achou para o avião aberto (% da CMA, do limite da frente ao de trás)
pub const Store = struct {
    pub const max_centers = 12;
    pub const default_count = 5;
    source: u64 = 0, // a versão do avião (`derived.revision`): outro avião não herda a faixa deste
    count: usize = 0,
    percents: [max_centers]f64 = undefined,

    /// guarda a faixa do avião da versão `source`; uma lista vazia diz que ele não tem faixa
    pub fn put(store: *Store, source: u64, percents: []const f64) void {
        store.source = source;
        store.count = @min(percents.len, max_centers);
        @memcpy(store.percents[0..store.count], percents[0..store.count]);
    }

    /// a faixa deste avião; null se ele ainda não foi estudado
    pub fn of(store: *const Store, source: u64) ?[]const f64 {
        return if (store.source == source) store.percents[0..store.count] else null;
    }
};

/// uma posição do CG com nome ("agora", "limite de trás"...)
pub const Place = struct { name: []const u8, center: @Vector(3, f64) };

/// a linha de uma grandeza: o nome, a unidade, de onde e para onde se mede, e o valor já escrito
pub const Line = struct { item: []const u8, unit: []const u8, measured: []const u8, text: []const u8 };

/// a tabela das posições: x_CG, z_CG e quanto falta até cada limite (`front` e `aft` em % da CMA)
pub fn positions(memory: std.mem.Allocator, probe: *const sizing.Probe, places: []const Place, ground: f64, front: ?f64, aft: f64) !Table {
    const rows = try memory.alloc([]const []const u8, places.len);
    for (places, rows) |place, *row| {
        const percent = probe.fraction(place.center[0]);
        const height = ground - place.center[2];
        const cells = try memory.alloc([]const u8, 7);
        cells[0] = place.name;
        cells[1] = try number(memory, percent / 100, 3);
        cells[2] = try number(memory, percent / 100 * probe.chord, 4);
        cells[3] = try number(memory, height, 4);
        cells[4] = try number(memory, height / probe.chord, 3);
        cells[5] = if (front) |limit| try number(memory, (percent - limit) / 100 * probe.chord, 4) else "—";
        cells[6] = try number(memory, (aft - percent) / 100 * probe.chord, 4);
        row.* = cells;
    }
    return .{
        .title = "CG: x do bordo de ataque da CMA para trás, z do chão para cima",
        .headers = &.{ "posição", "x_CG (razão da CMA)", "x_CG (m)", "z_CG (m)", "z_CG (razão da CMA)", "até o limite da frente (m)", "até o limite de trás (m)" },
        .rows = rows,
    };
}

/// o que muda com o CG, uma coluna por posição de `places`; `only_changes` tira as linhas iguais em todas as colunas
pub fn effects(memory: std.mem.Allocator, title: []const u8, probe: *const sizing.Probe, places: []const Place, case: sizing.CenterCase, only_changes: bool) !Table {
    const names = try memory.alloc([]const u8, places.len);
    const columns = try memory.alloc([]const Line, places.len);
    for (places, names, columns) |place, *name, *column| {
        name.* = place.name;
        column.* = try lines(memory, probe, place.center, case);
    }
    return tableOf(memory, title, names, columns, only_changes);
}

/// a tabela de colunas já calculadas (as mesmas linhas em todas); as linhas sem valor em nenhuma coluna saem
pub fn tableOf(memory: std.mem.Allocator, title: []const u8, names: []const []const u8, columns: []const []const Line, only_changes: bool) !Table {
    const headers = try std.mem.concat(memory, []const u8, &.{ &.{ "grandeza", "unidade", "medida" }, names });
    var rows: std.ArrayList([]const []const u8) = .empty;
    if (columns.len > 0) for (columns[0], 0..) |line, k| {
        var changes = false;
        var known = false;
        const cells = try memory.alloc([]const u8, headers.len);
        cells[0] = line.item;
        cells[1] = line.unit;
        cells[2] = line.measured;
        for (columns, cells[3..]) |column, *cell| {
            cell.* = column[k].text;
            if (!std.mem.eql(u8, cell.*, line.text)) changes = true;
            if (!std.mem.eql(u8, cell.*, "—")) known = true;
        }
        if (known and (changes or !only_changes)) try rows.append(memory, cells);
    };
    return .{ .title = title, .headers = headers, .rows = rows.items };
}

/// as grandezas do avião com o CG em `center`, na ordem da tabela
pub fn lines(memory: std.mem.Allocator, probe: *const sizing.Probe, center: @Vector(3, f64), case: sizing.CenterCase) ![]const Line {
    const found = sizing.centerEffects(probe, center, case);
    const at_center = "no CG, em voo nivelado";
    const level = "em voo nivelado";
    const rotating = "na velocidade de rotação";
    const travel = try std.fmt.allocPrint(memory, "com |δe| até {d:.0}°", .{case.elevator_max * deg});
    const per_radian = "1/rad";
    return memory.dupe(Line, &.{
        .{ .item = "x_CG", .unit = "razão da CMA", .measured = "do bordo de ataque da CMA para trás", .text = try number(memory, found.percent / 100, 3) },
        .{ .item = "x_CG", .unit = "m", .measured = "do bordo de ataque da CMA para trás", .text = try number(memory, found.percent / 100 * probe.chord, 4) },
        .{ .item = "z_CG", .unit = "m", .measured = "do chão para cima", .text = try number(memory, found.height, 4) },
        .{ .item = "x_TDP", .unit = "m", .measured = "do CG ao trem principal, para trás", .text = try number(memory, found.main_gear, 4) },
        .{ .item = "x_TDN", .unit = "m", .measured = "do CG à roda direcionável, para a frente", .text = try number(memory, found.steered_gear, 4) },
        .{ .item = "x_p", .unit = "m", .measured = "do CG à tração, para a frente", .text = try number(memory, found.thrust_ahead, 4) },
        .{ .item = "z_p", .unit = "m", .measured = "do CG à tração, para cima", .text = try number(memory, found.thrust_above, 4) },
        .{ .item = "V", .unit = "m/s", .measured = "do voo nivelado", .text = try number(memory, case.airspeed, 1) },
        .{ .item = "V_R", .unit = "m/s", .measured = "de rotação", .text = if (case.rotation_speed > 0) try number(memory, case.rotation_speed, 1) else "—" },
        .{ .item = "margem estática", .unit = "% CMA", .measured = "do CG ao ponto neutro, para trás", .text = try number(memory, found.margin, 1) },
        .{ .item = "C_m0", .unit = "", .measured = "no CG, com C_L = 0", .text = try number(memory, found.moment_zero, 4) },
        .{ .item = "C_Lα", .unit = per_radian, .measured = level, .text = try number(memory, found.by_alpha.CL, 3) },
        .{ .item = "C_mα", .unit = per_radian, .measured = at_center, .text = try number(memory, found.by_alpha.Cm, 3) },
        .{ .item = "C_Lq", .unit = per_radian, .measured = at_center, .text = try number(memory, found.by_pitch.CL, 3) },
        .{ .item = "C_mq", .unit = per_radian, .measured = at_center, .text = try number(memory, found.by_pitch.Cm, 3) },
        .{ .item = "C_Lδe", .unit = per_radian, .measured = level, .text = try number(memory, found.by_elevator.CL, 3) },
        .{ .item = "C_mδe", .unit = per_radian, .measured = at_center, .text = try number(memory, found.by_elevator.Cm, 3) },
        .{ .item = "C_Yβ", .unit = per_radian, .measured = level, .text = try number(memory, found.by_beta.CY, 4) },
        .{ .item = "C_lβ", .unit = per_radian, .measured = at_center, .text = try number(memory, found.by_beta.Cl, 4) },
        .{ .item = "C_nβ", .unit = per_radian, .measured = at_center, .text = try number(memory, found.by_beta.Cn, 4) },
        .{ .item = "C_Yp", .unit = per_radian, .measured = at_center, .text = try number(memory, found.by_roll.CY, 4) },
        .{ .item = "C_lp", .unit = per_radian, .measured = at_center, .text = try number(memory, found.by_roll.Cl, 4) },
        .{ .item = "C_np", .unit = per_radian, .measured = at_center, .text = try number(memory, found.by_roll.Cn, 4) },
        .{ .item = "C_Yr", .unit = per_radian, .measured = at_center, .text = try number(memory, found.by_yaw.CY, 4) },
        .{ .item = "C_lr", .unit = per_radian, .measured = at_center, .text = try number(memory, found.by_yaw.Cl, 4) },
        .{ .item = "C_nr", .unit = per_radian, .measured = at_center, .text = try number(memory, found.by_yaw.Cn, 4) },
        .{ .item = "C_Yδa", .unit = per_radian, .measured = level, .text = try number(memory, found.by_aileron.CY, 4) },
        .{ .item = "C_lδa", .unit = per_radian, .measured = at_center, .text = try number(memory, found.by_aileron.Cl, 4) },
        .{ .item = "C_nδa", .unit = per_radian, .measured = at_center, .text = try number(memory, found.by_aileron.Cn, 4) },
        .{ .item = "C_Yδr", .unit = per_radian, .measured = level, .text = try number(memory, found.by_rudder.CY, 4) },
        .{ .item = "C_lδr", .unit = per_radian, .measured = at_center, .text = try number(memory, found.by_rudder.Cl, 4) },
        .{ .item = "C_nδr", .unit = per_radian, .measured = at_center, .text = try number(memory, found.by_rudder.Cn, 4) },
        .{ .item = "α de equilíbrio", .unit = "°", .measured = level, .text = try number(memory, found.alpha * deg, 1) },
        .{ .item = "δe de equilíbrio", .unit = "°", .measured = level, .text = try number(memory, found.elevator * deg, 1) },
        .{ .item = "δe para rodar", .unit = "°", .measured = rotating, .text = try number(memory, found.rotation_elevator * deg, 1) },
        .{ .item = "C_Lmax equilibrado", .unit = "", .measured = travel, .text = try number(memory, found.lift_max, 2) },
    });
}

/// o número com `decimals` casas, sem "-0"; "—" onde não há valor
pub fn number(memory: std.mem.Allocator, value: f64, decimals: usize) ![]const u8 {
    if (!std.math.isFinite(value)) return "—";
    const scale = std.math.pow(f64, 10, @floatFromInt(decimals));
    const rounded = @round(value * scale) / scale;
    return std.fmt.allocPrint(memory, "{[value]d:.[decimals]}", .{ .value = if (rounded == 0) 0 else rounded, .decimals = decimals });
}
