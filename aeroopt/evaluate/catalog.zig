//! O catálogo das grandezas do avião, separado por componente (Asa, EH, EV, Fuselagem, Motor, Hélice, Bateria, Trem,
//! Massas, Desempenho, Decolagem, Estabilidade), com o nome em português e a unidade. É a mesma lista para todo lugar
//! que escolhe um número do avião: o bloco "Grandeza do avião" da pontuação e, depois, as Restrições e as partes.
//!
//! Cada grandeza é um caminho no avião montado (`aircraft_values.zig`) ou uma grandeza do avaliador (`mtow`, `pv`...).
//! As que têm nome aqui vêm primeiro; os outros números do avião entram depois, no componente que o caminho indica,
//! com o próprio caminho como nome (nada fica escondido).
const std = @import("std");
const aircraft_values = @import("aircraft_values.zig");
const scoring = @import("../scoring/scoring.zig");

/// a peça (ou a área) do avião a que a grandeza pertence, na ordem em que o catálogo mostra
pub const Component = enum {
    user,
    wing,
    htail,
    vtail,
    fuselage,
    motor,
    propeller,
    battery,
    gear,
    masses,
    performance,
    takeoff,
    stability,
    other,

    /// o nome do componente na tela
    pub fn label(component: Component) []const u8 {
        return switch (component) {
            .user => "Minhas grandezas",
            .wing => "Asa",
            .htail => "EH",
            .vtail => "EV",
            .fuselage => "Fuselagem",
            .motor => "Motor",
            .propeller => "Hélice",
            .battery => "Bateria",
            .gear => "Trem",
            .masses => "Massas",
            .performance => "Desempenho",
            .takeoff => "Decolagem",
            .stability => "Estabilidade",
            .other => "Outros",
        };
    }
};

/// uma grandeza do catálogo: a chave (o caminho ou o nome da grandeza do avaliador), o nome, a unidade e o componente
pub const Entry = struct {
    key: []const u8,
    label: []const u8,
    unit: []const u8 = "",
    component: Component,
};

/// as grandezas com nome, componente por componente
pub const named = [_]Entry{
    // Asa
    .{ .key = "b", .label = "envergadura (avaliador)", .unit = "m", .component = .wing },
    .{ .key = "built.wing.span", .label = "envergadura", .unit = "m", .component = .wing },
    .{ .key = "built.wing.area", .label = "área", .unit = "m²", .component = .wing },
    .{ .key = "built.wing.aspect_ratio", .label = "alongamento", .component = .wing },
    .{ .key = "built.wing.mean_chord", .label = "corda média aerodinâmica", .unit = "m", .component = .wing },
    .{ .key = "built.wing.root_chord", .label = "corda da raiz", .unit = "m", .component = .wing },
    .{ .key = "built.wing.tip_chord", .label = "corda da ponta", .unit = "m", .component = .wing },
    .{ .key = "built.wing.lift_max", .label = "C_L máximo", .component = .wing },
    .{ .key = "built.wing.lift_slope", .label = "inclinação da curva de sustentação", .unit = "1/rad", .component = .wing },
    .{ .key = "built.wing.lift_zero", .label = "C_L com ângulo zero", .component = .wing },
    .{ .key = "built.wing.lift_cruise", .label = "C_L de cruzeiro", .component = .wing },
    .{ .key = "built.wing.moment", .label = "C_m do centro aerodinâmico", .component = .wing },
    .{ .key = "built.wing.oswald", .label = "eficiência de Oswald", .component = .wing },
    .{ .key = "built.wing.ld_max", .label = "L/D máximo da asa", .component = .wing },
    .{ .key = "built.wing.ld_cruise", .label = "L/D da asa no cruzeiro", .component = .wing },
    .{ .key = "built.wing.drag_cruise", .label = "C_D da asa no cruzeiro", .component = .wing },
    .{ .key = "built.wing.incidence", .label = "incidência", .unit = "°", .component = .wing },
    .{ .key = "built.wing.reynolds", .label = "Reynolds", .component = .wing },
    .{ .key = "built.wing.wing_loading", .label = "carga alar", .unit = "kg/m²", .component = .wing },
    .{ .key = "built.wing.stall_fraction", .label = "onde o estol começa (fração da semienvergadura)", .component = .wing },
    .{ .key = "plane.surfaces.wing.x", .label = "posição x", .unit = "m", .component = .wing },
    .{ .key = "plane.surfaces.wing.z", .label = "posição z", .unit = "m", .component = .wing },
    .{ .key = "plane.surfaces.wing.dihedral", .label = "diedro", .unit = "°", .component = .wing },
    .{ .key = "n_sup", .label = "número de superfícies", .component = .wing },
    // EH
    .{ .key = "built.result.area_h", .label = "área", .unit = "m²", .component = .htail },
    .{ .key = "built.result.span_h", .label = "envergadura", .unit = "m", .component = .htail },
    .{ .key = "built.result.root_chord_h", .label = "corda da raiz", .unit = "m", .component = .htail },
    .{ .key = "built.result.volume_h", .label = "volume de cauda V_H", .component = .htail },
    .{ .key = "built.result.arm", .label = "braço da cauda", .unit = "m", .component = .htail },
    .{ .key = "built.result.incidence_h", .label = "incidência", .unit = "°", .component = .htail },
    .{ .key = "built.result.elevator_cruise", .label = "profundor no cruzeiro", .unit = "°", .component = .htail },
    .{ .key = "built.result.elevator_max_lift", .label = "profundor no C_L máximo", .unit = "°", .component = .htail },
    .{ .key = "built.result.tail_lift_needed", .label = "C_L pedido à EH", .component = .htail },
    .{ .key = "cruise_trim_drag", .label = "arrasto de trimagem no cruzeiro (C_D)", .component = .htail },
    // EV
    .{ .key = "built.result.area_v", .label = "área", .unit = "m²", .component = .vtail },
    .{ .key = "built.result.height_v", .label = "altura", .unit = "m", .component = .vtail },
    .{ .key = "built.result.root_chord_v", .label = "corda da raiz", .unit = "m", .component = .vtail },
    .{ .key = "built.result.volume_v", .label = "volume de cauda V_V", .component = .vtail },
    // Fuselagem
    .{ .key = "length", .label = "comprimento total do avião", .unit = "m", .component = .fuselage },
    .{ .key = "plane.fuselage.length", .label = "comprimento", .unit = "m", .component = .fuselage },
    .{ .key = "plane.fuselage.width", .label = "largura", .unit = "m", .component = .fuselage },
    .{ .key = "plane.fuselage.height", .label = "altura", .unit = "m", .component = .fuselage },
    .{ .key = "plane.fuselage.x_nose", .label = "posição do nariz", .unit = "m", .component = .fuselage },
    .{ .key = "plane.fuselage.CDS", .label = "área de arrasto C_D·S", .unit = "m²", .component = .fuselage },
    .{ .key = "built.result.boom_length", .label = "comprimento do tubo da cauda", .unit = "m", .component = .fuselage },
    // Motor (o primeiro)
    .{ .key = "plane.propulsion.0.motor.Kv", .label = "Kv", .unit = "rpm/V", .component = .motor },
    .{ .key = "plane.propulsion.0.motor.Rm", .label = "resistência", .unit = "Ω", .component = .motor },
    .{ .key = "plane.propulsion.0.motor.Imax", .label = "corrente máxima", .unit = "A", .component = .motor },
    .{ .key = "plane.propulsion.0.x", .label = "posição x", .unit = "m", .component = .motor },
    .{ .key = "plane.propulsion.0.tilt", .label = "inclinação do eixo", .unit = "°", .component = .motor },
    .{ .key = "static_thrust", .label = "tração estática", .unit = "N", .component = .motor },
    .{ .key = "cruise_thrust", .label = "tração no cruzeiro", .unit = "N", .component = .motor },
    .{ .key = "thrust_weight", .label = "tração / peso", .component = .motor },
    .{ .key = "plane.power_limit", .label = "limite de potência do avião", .unit = "W", .component = .motor },
    // Hélice
    .{ .key = "plane.propulsion.0.propeller.D", .label = "diâmetro", .unit = "m", .component = .propeller },
    .{ .key = "plane.propulsion.0.propeller.Ip", .label = "inércia", .unit = "kg·m²", .component = .propeller },
    // Bateria
    .{ .key = "m_bat", .label = "massa das baterias", .unit = "kg", .component = .battery },
    .{ .key = "plane.propulsion.0.battery.cells", .label = "células", .component = .battery },
    .{ .key = "plane.propulsion.0.battery.V_cell", .label = "tensão por célula", .unit = "V", .component = .battery },
    .{ .key = "plane.propulsion.0.battery.capacity_mAh", .label = "capacidade", .unit = "mAh", .component = .battery },
    .{ .key = "plane.propulsion.0.battery.Rint", .label = "resistência interna", .unit = "Ω", .component = .battery },
    .{ .key = "x_battery", .label = "posição pedida", .unit = "m", .component = .battery },
    .{ .key = "x_battery_used", .label = "posição usada", .unit = "m", .component = .battery },
    .{ .key = "battery_fits", .label = "cabe no lugar (1 = sim)", .component = .battery },
    // Trem
    .{ .key = "plane.gear.main_x", .label = "trem principal: x", .unit = "m", .component = .gear },
    .{ .key = "plane.gear.main_z", .label = "trem principal: altura", .unit = "m", .component = .gear },
    .{ .key = "plane.gear.main_track", .label = "bitola", .unit = "m", .component = .gear },
    .{ .key = "plane.gear.steer_x", .label = "bequilha: x", .unit = "m", .component = .gear },
    .{ .key = "plane.gear.mu_roll", .label = "atrito de rolagem", .component = .gear },
    .{ .key = "built.result.gear_x", .label = "trem principal pedido pela cauda: x", .unit = "m", .component = .gear },
    .{ .key = "nose_load", .label = "carga na bequilha", .unit = "N", .component = .gear },
    // Massas (uma linha por peça; os itens da massa entram com o nome deles em `list`)
    .{ .key = "mass", .label = "massa de projeto", .unit = "kg", .component = .masses },
    .{ .key = "pv", .label = "peso vazio (avaliador)", .unit = "kg", .component = .masses },
    .{ .key = "empty", .label = "peso vazio", .unit = "kg", .component = .masses },
    .{ .key = "cp", .label = "carga paga (avaliador)", .unit = "kg", .component = .masses },
    .{ .key = "payload", .label = "carga paga", .unit = "kg", .component = .masses },
    .{ .key = "ee", .label = "eficiência estrutural (carga paga / vazio)", .component = .masses },
    .{ .key = "c_lapes", .label = "carga LAPES", .unit = "kg", .component = .masses },
    .{ .key = "c_liq", .label = "carga líquida", .unit = "kg", .component = .masses },
    .{ .key = "ballast", .label = "lastro de equilíbrio", .unit = "kg", .component = .masses },
    .{ .key = "built.wing.wing_mass", .label = "asa", .unit = "kg", .component = .masses },
    .{ .key = "built.result.mass_tail", .label = "empenagem", .unit = "kg", .component = .masses },
    .{ .key = "built.result.mass_boom", .label = "tubo da cauda", .unit = "kg", .component = .masses },
    .{ .key = "plane.fuselage.mass", .label = "fuselagem", .unit = "kg", .component = .masses },
    .{ .key = "plane.propulsion.0.motor.mass", .label = "motor", .unit = "kg", .component = .masses },
    .{ .key = "plane.propulsion.0.propeller.mass", .label = "hélice", .unit = "kg", .component = .masses },
    .{ .key = "plane.propulsion.0.battery.mass", .label = "bateria", .unit = "kg", .component = .masses },
    .{ .key = "plane.payload.mass", .label = "carga lançada", .unit = "kg", .component = .masses },
    .{ .key = "x_payload", .label = "posição da carga paga", .unit = "m", .component = .masses },
    .{ .key = "plane.mass.Iyy", .label = "inércia de arfagem I_yy", .unit = "kg·m²", .component = .masses },
    // Desempenho
    .{ .key = "stall_speed", .label = "velocidade de estol", .unit = "m/s", .component = .performance },
    .{ .key = "max_speed", .label = "velocidade máxima", .unit = "m/s", .component = .performance },
    .{ .key = "climb_max", .label = "razão de subida máxima", .unit = "m/s", .component = .performance },
    .{ .key = "climb_speed", .label = "velocidade da subida máxima", .unit = "m/s", .component = .performance },
    .{ .key = "ld_max", .label = "L/D máximo", .component = .performance },
    .{ .key = "ld_speed", .label = "velocidade do L/D máximo", .unit = "m/s", .component = .performance },
    .{ .key = "zero_drag", .label = "C_D0 do avião", .component = .performance },
    // Decolagem
    .{ .key = "mtow", .label = "MTOW (avaliador)", .unit = "kg", .component = .takeoff },
    .{ .key = "runway_mtow", .label = "MTOW na pista", .unit = "kg", .component = .takeoff },
    .{ .key = "s_to", .label = "corrida de decolagem (avaliador)", .unit = "m", .component = .takeoff },
    .{ .key = "takeoff_run", .label = "corrida de decolagem", .unit = "m", .component = .takeoff },
    .{ .key = "rotation_speed", .label = "velocidade de rotação", .unit = "m/s", .component = .takeoff },
    .{ .key = "liftoff_speed", .label = "velocidade de saída do chão", .unit = "m/s", .component = .takeoff },
    .{ .key = "ground_lift", .label = "C_L no chão", .component = .takeoff },
    .{ .key = "hold", .label = "folga do profundor para rodar", .component = .takeoff },
    .{ .key = "incidence_change", .label = "mudança de incidência", .unit = "°", .component = .takeoff },
    .{ .key = "plane.airfield.x_warning", .label = "aviso da pista: x", .unit = "m", .component = .takeoff },
    .{ .key = "plane.airfield.z_warning", .label = "aviso da pista: altura", .unit = "m", .component = .takeoff },
    // Estabilidade
    .{ .key = "margin", .label = "margem estática", .component = .stability },
    .{ .key = "margin_empty", .label = "margem estática vazio", .component = .stability },
    .{ .key = "h_n", .label = "ponto neutro (fração da CMA)", .component = .stability },
    .{ .key = "x_target", .label = "CG de projeto", .unit = "m", .component = .stability },
    .{ .key = "built.result.x_np", .label = "ponto neutro", .unit = "m", .component = .stability },
    .{ .key = "built.result.x_cg", .label = "CG", .unit = "m", .component = .stability },
    .{ .key = "built.result.h_fwd", .label = "CG mais à frente (fração da CMA)", .component = .stability },
    .{ .key = "built.result.h_aft", .label = "CG mais atrás (fração da CMA)", .component = .stability },
    .{ .key = "built.result.downwash_slope", .label = "dε/dα", .component = .stability },
    .{ .key = "built.result.yaw_stability", .label = "estabilidade de guinada", .component = .stability },
    .{ .key = "built.result.roll_rate", .label = "razão de rolamento", .unit = "°/s", .component = .stability },
    .{ .key = "thrust_moment", .label = "momento da tração", .unit = "N·m", .component = .stability },
};

/// a grandeza com nome desta chave (nula: o catálogo não dá nome)
pub fn find(key: []const u8) ?*const Entry {
    for (&named) |*entry| if (std.mem.eql(u8, entry.key, key)) return entry;
    return null;
}

/// o componente de um caminho sem nome no catálogo, pelo começo dele
pub fn componentOf(path: []const u8) Component {
    const prefixes = [_]struct { []const u8, Component }{
        .{ "plane.surfaces.wing", .wing },   .{ "plane.surfaces.0.", .wing },          .{ "built.wing.", .wing },
        .{ "built.shape.", .wing },          .{ "built.wings.", .wing },               .{ "plane.surfaces.htail", .htail },
        .{ "plane.surfaces.vtail", .vtail }, .{ "plane.fuselage.", .fuselage },        .{ "plane.boom", .fuselage },
        .{ "built.booms.", .fuselage },      .{ "plane.propulsion.", .motor },         .{ "plane.gear.", .gear },
        .{ "plane.mass.", .masses },         .{ "plane.payload.", .masses },           .{ "plane.ballast.", .masses },
        .{ "plane.tanks.", .masses },        .{ "built.result.statics.", .stability }, .{ "built.result.", .stability },
        .{ "plane.takeoff.", .takeoff },     .{ "plane.airfield.", .takeoff },         .{ "plane.performance.", .performance },
        .{ "speeds", .performance },         .{ "thrust", .performance },              .{ "free_thrust", .performance },
        .{ "electric_power", .performance }, .{ "drag", .performance },                .{ "climb.", .performance },
        .{ "masses.", .takeoff },            .{ "runs.", .takeoff },
    };
    for (prefixes) |pair| if (std.mem.startsWith(u8, path, pair[0])) {
        if (pair[1] == .motor and std.mem.indexOf(u8, path, ".propeller.") != null) return .propeller;
        if (pair[1] == .motor and std.mem.indexOf(u8, path, ".battery.") != null) return .battery;
        return pair[1];
    };
    return .other;
}

/// uma linha da lista: a chave e o texto mostrado ("Asa · envergadura (m)")
pub const Listed = struct { key: []const u8, text: []const u8 };

/// o texto de uma grandeza na lista: "Componente · nome (unidade)"
pub fn textOf(memory: std.mem.Allocator, entry: Entry) ![]const u8 {
    if (entry.unit.len == 0) return std.fmt.allocPrint(memory, "{s} · {s}", .{ entry.component.label(), entry.label });
    return std.fmt.allocPrint(memory, "{s} · {s} ({s})", .{ entry.component.label(), entry.label, entry.unit });
}

/// a lista inteira, por componente: primeiro as criadas pelo usuário (`user`, nome e conta), depois as com nome (as do avaliador sempre; os caminhos só se o
/// avião tem), depois as massas dos itens com o nome de cada um e, por fim, os outros números do avião com o caminho
/// como nome. Sem avião (`plane` nulo), só as grandezas com nome
pub fn list(memory: std.mem.Allocator, plane: ?*const aircraft_values.Root, user: []const scoring.Extra) ![]Listed {
    var rows: std.ArrayList(struct { component: Component, order: usize, row: Listed }) = .empty;
    for (user, 0..) |extra, order| {
        try rows.append(memory, .{ .component = .user, .order = order, .row = .{ .key = extra.name, .text = try std.fmt.allocPrint(memory, "{s} · {s} = {s}", .{ Component.user.label(), extra.name, extra.text }) } });
    }
    for (named, 0..) |entry, order| {
        const is_quantity = scoring.Quantity.named(entry.key) != null;
        if (!is_quantity) if (plane) |found| if (aircraft_values.lookup(found, entry.key) == null) continue;
        try rows.append(memory, .{ .component = entry.component, .order = order, .row = .{ .key = entry.key, .text = try textOf(memory, entry) } });
    }
    if (plane) |found| {
        // uma linha por item de massa, com o nome que o projeto deu
        for (found.plane.mass.items, 0..) |item, k| {
            const key = try std.fmt.allocPrint(memory, "plane.mass.items.{d}.mass", .{k});
            const label = if (item.name.len > 0) item.name else key;
            try rows.append(memory, .{ .component = .masses, .order = named.len + k, .row = .{ .key = key, .text = try textOf(memory, .{ .key = key, .label = label, .unit = "kg", .component = .masses }) } });
        }
        const all = try aircraft_values.list(memory, found);
        for (all, 0..) |entry, k| {
            if (find(entry.path) != null) continue;
            if (std.mem.startsWith(u8, entry.path, "plane.mass.items.") and std.mem.endsWith(u8, entry.path, ".mass")) continue;
            const component = componentOf(entry.path);
            try rows.append(memory, .{ .component = component, .order = 2 * named.len + k, .row = .{ .key = entry.path, .text = try std.fmt.allocPrint(memory, "{s} · {s}", .{ component.label(), entry.path }) } });
        }
    }
    const Row = @TypeOf(rows.items[0]);
    std.mem.sort(Row, rows.items, {}, struct {
        fn before(_: void, a: Row, b: Row) bool {
            if (a.component != b.component) return @intFromEnum(a.component) < @intFromEnum(b.component);
            return a.order < b.order;
        }
    }.before);
    const out = try memory.alloc(Listed, rows.items.len);
    for (rows.items, out) |row, *slot| slot.* = row.row;
    return out;
}

/// as chaves e os textos da lista em duas fatias (o que o editor de blocos pede para a busca de caminhos)
pub fn keysAndTexts(memory: std.mem.Allocator, plane: ?*const aircraft_values.Root, user: []const scoring.Extra) !struct { keys: []const []const u8, texts: []const []const u8 } {
    const rows = try list(memory, plane, user);
    const keys = try memory.alloc([]const u8, rows.len);
    const texts = try memory.alloc([]const u8, rows.len);
    for (rows, keys, texts) |row, *key, *text| {
        key.* = row.key;
        text.* = row.text;
    }
    return .{ .keys = keys, .texts = texts };
}

test "cada grandeza com nome é uma do avaliador ou um caminho que pode existir" {
    for (named) |entry| {
        if (scoring.Quantity.named(entry.key) != null) continue;
        if (!aircraft_values.valid(entry.key)) {
            std.debug.print("caminho que não existe: {s}\n", .{entry.key});
            return error.TestUnexpectedResult;
        }
    }
    // sem avião, só as grandezas com nome, já em ordem de componente
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const rows = try list(arena.allocator(), null, &.{});
    try std.testing.expectEqual(named.len, rows.len);
    try std.testing.expectEqualStrings("Asa · envergadura (avaliador) (m)", rows[0].text);
    try std.testing.expectEqual(Component.propeller, componentOf("plane.propulsion.0.propeller.D"));
    try std.testing.expectEqual(Component.htail, componentOf("plane.surfaces.htail.x"));
}

test "a lista do avião de exemplo: as com nome primeiro, os itens de massa e o resto por componente" {
    const evaluate = @import("evaluate.zig");
    const design = @import("design");
    const io = std.testing.io;
    var project = design.store.open(std.heap.page_allocator, io, "../data/sprint/projeto_s1223.json") catch return error.SkipZigTest;
    defer project.deinit();
    var designed = try evaluate.assemble(&@import("aircraft_model").catalog.builtin, std.heap.page_allocator, io, project.root, &.{});
    defer designed.deinit();
    const plane = designed.plane orelse return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const rows = try list(arena.allocator(), plane, &.{.{ .name = "carga_por_area", .text = "mtow / built.wing.area" }});
    try std.testing.expectEqualStrings("carga_por_area", rows[0].key);
    try std.testing.expect(rows.len > named.len);
    // os componentes nunca voltam atrás na lista
    var last: usize = 0;
    for (rows) |row| {
        const component = for (std.enums.values(Component)) |candidate| {
            if (std.mem.startsWith(u8, row.text, candidate.label())) break @intFromEnum(candidate);
        } else unreachable;
        try std.testing.expect(component >= last);
        last = component;
    }
}
