//! A etapa "Motores e montagem" em Zig (`PowerStage` de `stages.py`, contas de `aerosim/design/power.py`): onde
//! ficam os motores, e com isso a bateria (posta onde o CG cai na margem), a carga paga (no CG), a fuselagem e o
//! trem. Mostra o desempenho rápido do avião montado (tração do motor + hélice e corrida no chão, do núcleo) e a
//! massa máxima que a pista permite. O avião montado é o do projeto (`project_aircraft.zig`): "Ver na Montagem" só leva até ele.
const std = @import("std");
const core = @import("aerosim");
const aircraft_model = @import("aircraft_model");
const simulation = @import("contract");
const catalog = @import("aircraft_model").catalog;
const templates = @import("aircraft_model").templates;
const follow = @import("aircraft_model").follow;
const store = @import("store.zig");
const registry = @import("registry.zig");
const stages = @import("stages.zig");
const airfoils = @import("stage_airfoils.zig");
const tail_stage = @import("stage_tail.zig");
const project_aircraft = @import("project_aircraft.zig");

const Value = std.json.Value;
const ObjectMap = std.json.ObjectMap;
const model = aircraft_model.aircraft;
const ground = core.sizing.ground;
const motorprop = core.sizing.motorprop;

const gravity = core.constants.gravity;
const layouts = [_][]const u8{ "tratora no nariz", "dois motores na asa", "propulsora atrás da asa", "livre: nariz + asa + atrás" };
const gears = [_][]const u8{ "triciclo", "convencional" };

/// os campos do rascunho (`PowerParams`)
const power_fields = [_]registry.Field{
    .{ .key = "name", .label = "nome", .help = "nome do avião que vai para a Montagem", .default = .{ .text = "avião 1" } },
    .{ .key = "set", .label = "conjunto", .help = "um dos conjuntos guardados na etapa Empenagem", .default = .{ .text = "conjunto 1" } },
    .{ .key = "layout", .label = "motores", .help = "livre: soma os motores do nariz, da asa e de trás (ex.: trimotor = 1 + 2 + 0; puxa-empurra = 1 + 0 + 1)", .default = .{ .text = "tratora no nariz" }, .choices = &layouts },
    .{ .key = "motor", .label = "motor", .default = .{ .text = "Scorpion A-5025-310Kv" } },
    .{ .key = "propeller", .label = "hélice", .default = .{ .text = "APC 15x8E" } },
    .{ .key = "battery", .label = "bateria", .help = "uma por motor", .default = .{ .text = "LiPo 6S 5000" } },
    .{ .key = "tilt", .label = "inclinação do motor", .unit = "°", .help = "+ eixo apontando para cima: parte da tração sustenta na corrida", .default = .{ .number = 0 }, .minimum = -10, .maximum = 15 },
    .{ .key = "motor_z", .label = "altura do motor (pescoço)", .unit = "m", .help = "motores no nariz e atrás: o eixo acima do eixo da fuselagem; o trem baixa junto (a hélice mantém a folga ao chão)", .default = .{ .number = 0 }, .minimum = 0, .maximum = 0.5 },
    .{ .key = "motor_y", .label = "afastamento dos motores", .unit = "m", .help = "motores na asa: do centro ao eixo do primeiro par; 0 = o mínimo para a hélice livrar a fuselagem", .default = .{ .number = 0 }, .minimum = 0, .maximum = 1.5 },
    .{ .key = "wing_motors", .label = "motores na asa", .help = "arranjo na asa e livre: aos pares, espalhados na envergadura. No arranjo na asa, no mínimo 2", .default = .{ .number = 2 }, .minimum = 0, .maximum = 8, .integer = true },
    .{ .key = "nose_motors", .label = "motores no nariz", .help = "arranjo livre: tratora no nariz (0 ou 1)", .default = .{ .number = 1 }, .minimum = 0, .maximum = 1, .integer = true },
    .{ .key = "rear_motors", .label = "motores atrás", .help = "arranjo livre: propulsora atrás da asa (0 ou 1)", .default = .{ .number = 0 }, .minimum = 0, .maximum = 1, .integer = true },
    .{ .key = "lapes", .label = "tem LAPES", .help = "carga lançada pela baia, no CG. Só diz se tem: os kg se decidem na Montagem", .default = .{ .toggle = true } },
    .{ .key = "n_lapes", .label = "quantas cargas LAPES", .help = "na mesma baia; a massa se define na Montagem", .default = .{ .number = 1 }, .minimum = 1, .maximum = 6, .integer = true },
    .{ .key = "liquid", .label = "tem carga líquida", .help = "água em tanque(s) no CG — mexe na curva (sloshing). Os litros se decidem na Montagem", .default = .{ .toggle = true } },
    .{ .key = "n_tanks", .label = "quantos tanques", .help = "lado a lado no CG", .default = .{ .number = 1 }, .minimum = 1, .maximum = 4, .integer = true },
    .{ .key = "gear", .label = "trem", .help = "triciclo: bequilha no nariz; convencional: bequilha na cauda", .default = .{ .text = "triciclo" }, .choices = &gears },
    .{ .key = "x_cg", .label = "x_CG (razão da CMA)", .help = "o CG de projeto atrás do bordo de ataque da CMA (0,30 = 30 % da corda). 0 = o da margem estática desejada (Empenagem)", .default = .{ .number = 0 }, .minimum = 0, .maximum = 60 },
    .{ .key = "x_tdp", .label = "x_TDP: trem principal ao CG", .unit = "m", .help = "distância do CG de projeto ao trem principal: atrás dele no triciclo, à frente no convencional. 0 = a regra (triciclo) ou 10 cm (convencional)", .default = .{ .number = 0 }, .minimum = 0, .maximum = 0.6 },
    .{ .key = "x_payload", .label = "x da carga paga ao CG", .unit = "m", .help = "onde fica a carga paga, medida do CG de projeto (+ = à frente). 0 = no CG; fora dele a bateria equilibra junto", .default = .{ .number = 0 }, .minimum = -0.5, .maximum = 0.5 },
    .{ .key = "x_tdn", .label = "x_TDN: bequilha à frente do CG", .unit = "m", .help = "triciclo: distância do CG de projeto à bequilha. 0 = automático (10 cm atrás do nariz)", .default = .{ .number = 0 }, .minimum = 0, .maximum = 1.5 },
    .{ .key = "gear_h", .label = "altura do trem", .unit = "m", .help = "do eixo do corpo ao chão no trem principal. 0 = a mínima para a hélice livrar o chão parada", .default = .{ .number = 0 }, .minimum = 0, .maximum = 1 },
    .{ .key = "ground_pitch", .label = "atitude no chão", .unit = "°", .help = "triciclo: a bequilha mais comprida deixa o avião parado com o nariz para cima, e a asa corre nesse ângulo. 0 = nivelado", .default = .{ .number = 0 }, .minimum = 0, .maximum = 15 },
};

const plots = [_]simulation.Plot{
    .{ .key = "T", .title = "Tração e arrasto", .xlabel = "$V$ (m/s)", .ylabel = "força (N)" },
    .{ .key = "RC", .title = "Razão de subida", .xlabel = "$V$ (m/s)", .ylabel = "$RC$ (m/s)" },
    .{ .key = "to", .title = "Corrida de decolagem", .xlabel = "$m$ (kg)", .ylabel = "$s_{TO}$ (m)" },
};

fn draft(project: *store.Project) *ObjectMap {
    return project.section("power_draft");
}

fn field(params: *const ObjectMap, key: []const u8) f64 {
    return registry.fieldNumber(params, &power_fields, key);
}

fn rule(project: *store.Project, key: []const u8) f64 {
    return registry.fieldNumber(project.section("rules"), &registry.rule_fields, key);
}

fn requirement(project: *store.Project, key: []const u8) f64 {
    return registry.fieldNumber(project.section("requirements"), &registry.requirement_fields, key);
}

/// (motores no nariz, pares na asa, motores atrás) do arranjo; o livre sem nenhum motor fica com o do nariz
fn motorCounts(params: *const ObjectMap) [3]usize {
    const layout = store.text(params, "layout", layouts[0]);
    if (std.mem.eql(u8, layout, layouts[0])) return .{ 1, 0, 0 };
    if (std.mem.eql(u8, layout, layouts[1])) return .{ 0, @max(@as(usize, @intFromFloat(@max(field(params, "wing_motors"), 0))) / 2, 1), 0 };
    if (std.mem.eql(u8, layout, layouts[2])) return .{ 0, 0, 1 };
    const counts = [3]usize{ @intFromFloat(std.math.clamp(field(params, "nose_motors"), 0, 1)), @as(usize, @intFromFloat(@max(field(params, "wing_motors"), 0))) / 2, @intFromFloat(std.math.clamp(field(params, "rear_motors"), 0, 1)) };
    return if (counts[0] + counts[1] + counts[2] == 0) .{ 1, 0, 0 } else counts;
}

fn unitOf(items: *const catalog.Catalog, params: *const ObjectMap, name: []const u8, x: f64, y: f64, z: f64, sense: f64) model.Propulsion {
    // o motor leva a própria massa (a do motor e a da hélice): mover o motor na Montagem move o CG
    var unit: model.Propulsion = .{ .name = name, .x = x, .y = y, .z = z, .tilt = field(params, "tilt"), .sense = sense, .carries_mass = true };
    equip(items, &unit, partsOf(params, null));
    return unit;
}

/// o motor, a hélice e a bateria de um motor, pelos nomes do catálogo
const Parts = struct { motor: []const u8, propeller: []const u8, battery: []const u8 };

/// as peças da linha `row` da tabela dos motores; o que a linha não diz (ou sem linha) vem dos campos da etapa
fn partsOf(params: *const ObjectMap, row: ?*const ObjectMap) Parts {
    const motor = registry.fieldText(params, &power_fields, "motor");
    const propeller = registry.fieldText(params, &power_fields, "propeller");
    const battery = registry.fieldText(params, &power_fields, "battery");
    const own = row orelse return .{ .motor = motor, .propeller = propeller, .battery = battery };
    return .{ .motor = store.text(own, "motor", motor), .propeller = store.text(own, "propeller", propeller), .battery = store.text(own, "battery", battery) };
}

/// põe no motor `unit` os dados do catálogo das peças `parts` (a que não está no catálogo fica como estava)
fn equip(items: *const catalog.Catalog, unit: *model.Propulsion, parts: Parts) void {
    if (items.findMotor(parts.motor)) |motor| unit.motor = .{ .Kv = motor.Kv, .Rm = motor.Rm, .B = motor.B, .tauc = motor.tauc, .Imax = motor.Imax, .Jm = motor.Jm, .mass = motor.mass };
    if (items.findPropeller(parts.propeller)) |propeller| unit.propeller = .{ .D = propeller.D, .Ip = propeller.Ip, .mass = propeller.mass, .J = propeller.J, .CT = propeller.CT, .CP = propeller.CP };
    if (items.findBattery(parts.battery)) |battery| unit.battery = .{ .cells = battery.cells, .V_cell = battery.V_cell, .Rint = battery.Rint, .capacity_mAh = battery.capacity_mAh, .mass = battery.mass };
}

/// os campos do arranjo fixo de antes (nariz, asa, atrás): continuam no arquivo para os projetos antigos (a tabela
/// começa com os motores deles), mas a tela mostra só a tabela
fn isLayoutField(key: []const u8) bool {
    for ([_][]const u8{ "layout", "motor_z", "motor_y", "wing_motors", "nose_motors", "rear_motors", "tilt" }) |name| if (std.mem.eql(u8, key, name)) return true;
    return false;
}

/// as funções de um motor, para a coluna "função"
const duty_choices = blk: {
    const names = std.meta.fieldNames(model.MotorDuty);
    var out: [names.len][]const u8 = undefined;
    for (names, &out) |name, *slot| slot.* = name;
    break :blk out;
};

/// "sim" e "não" da coluna "par" da tabela dos motores
const pair_choices = [_][]const u8{ "não", "sim" };

/// os motores da tabela (`params.motors`): cada linha um motor, ou um par espelhado em y ("<nome> esq" e
/// "<nome> dir", de giro contrário). null quando o projeto ainda não tem a tabela (o arranjo fixo de antes)
fn listedUnits(memory: std.mem.Allocator, items: *const catalog.Catalog, params: *const ObjectMap) !?[]model.Propulsion {
    const rows = motorRows(params) orelse return null;
    var units: std.ArrayList(model.Propulsion) = .empty;
    for (rows) |row| {
        if (row != .object) continue;
        const object = &row.object;
        const name = store.text(object, "name", "motor");
        const sense: f64 = if (store.number(object, "sense", 1) < 0) -1 else 1;
        var unit = unitOf(items, params, name, store.number(object, "x", 0), store.number(object, "y", 0), -store.number(object, "height", 0), sense);
        unit.tilt = store.number(object, "tilt", 0);
        equip(items, &unit, partsOf(params, object));
        unit.duty = std.meta.stringToEnum(model.MotorDuty, store.text(object, "duty", "cruzeiro")) orelse .cruzeiro;
        if (std.mem.eql(u8, store.text(object, "pair", pair_choices[0]), pair_choices[1])) {
            const side = @abs(unit.y);
            var left = unit;
            left.name = try std.fmt.allocPrint(memory, "{s} esq", .{name});
            left.y = -side;
            var right = unit;
            right.name = try std.fmt.allocPrint(memory, "{s} dir", .{name});
            right.y = side;
            right.sense = -sense;
            try units.appendSlice(memory, &.{ left, right });
        } else try units.append(memory, unit);
    }
    return units.items;
}

/// as linhas da tabela dos motores no rascunho, ou null sem a tabela
fn motorRows(params: *const ObjectMap) ?[]const Value {
    const found = params.get("motors") orelse return null;
    if (found != .array) return null;
    return found.array.items;
}

/// os motores que empurram no voo (os só de sustentação ficam parados no cruzeiro)
fn cruiseUnits(memory: std.mem.Allocator, units: []const model.Propulsion) ![]const model.Propulsion {
    var out: std.ArrayList(model.Propulsion) = .empty;
    for (units) |unit| if (unit.duty != .@"sustentação") try out.append(memory, unit);
    return out.items;
}

/// o limite de potência de um motor (W): o do avião dividido igual entre os motores; 0 = sem limite
fn unitPowerLimit(plane: model.Aircraft) f64 {
    if (plane.power_limit <= 0 or plane.propulsion.len == 0) return 0;
    return plane.power_limit / @as(f64, @floatFromInt(plane.propulsion.len));
}

/// a tração de um motor (N) com acelerador cheio (o equilíbrio motor + hélice do núcleo)
fn unitThrust(unit: model.Propulsion, airspeed: f64, density: f64, power_limit: f64) f64 {
    return unitPoint(unit, airspeed, density, power_limit).thrust;
}

/// o ponto de operação de um motor com acelerador cheio: tração, potência e o que limitou
fn unitPoint(unit: model.Propulsion, airspeed: f64, density: f64, power_limit: f64) motorprop.Point {
    var spec: motorprop.MotorProp = .{ .Kv = unit.motor.Kv, .Rm = unit.motor.Rm, .B = unit.motor.B, .tauc = unit.motor.tauc, .Imax = unit.motor.Imax, .Voc = unit.battery.voc(), .Rint = unit.battery.Rint, .P_lim = power_limit, .D = unit.propeller.D };
    spec.D4 = std.math.pow(f64, spec.D, 4);
    spec.D5 = spec.D4 * spec.D;
    const count = @min(unit.propeller.J.len, motorprop.max_pts);
    spec.n = @intCast(count);
    @memcpy(spec.J[0..count], unit.propeller.J[0..count]);
    @memcpy(spec.CT[0..count], unit.propeller.CT[0..count]);
    @memcpy(spec.CP[0..count], unit.propeller.CP[0..count]);
    return motorprop.point(&spec, airspeed, density);
}

/// o momento de arfagem (+ cabra) da tração de cada motor em torno de (px, pz): eixo inclinado e fora do ponto
/// a inércia da aceleração na corrida: a força −m a no CG, `height` acima do apoio do trem principal, cabra o
/// avião com m a · height (Sadraey, "Aircraft Design: A Systems Engineering Approach", 2012, cap. 12, requisito de
/// rotação na decolagem; a conferir no PDF)
const Inertia = struct {
    height: f64,
    weight: f64,
    rho: f64,
    area: f64,
    lift: f64,
    drag: f64,
    mu: f64,

    /// m a · height na velocidade `speed` com a tração `thrust` (N·m, + cabra); 0 se o avião não acelera
    fn moment(inertia: Inertia, speed: f64, thrust: f64) f64 {
        const dynamic = 0.5 * inertia.rho * speed * speed * inertia.area;
        const push = thrust - dynamic * inertia.drag - inertia.mu * @max(inertia.weight - dynamic * inertia.lift, 0);
        return @max(push, 0) * inertia.height;
    }
};

fn thrustMoment(units: []const model.Propulsion, each: f64, px: f64, pz: f64) f64 {
    var moment: f64 = 0;
    for (units) |unit| {
        const tilt = std.math.degreesToRadians(unit.tilt);
        const along = each * @cos(tilt);
        const down = -each * @sin(tilt);
        moment += (unit.z - pz) * along - (unit.x - px) * down;
    }
    return moment;
}

pub fn surfaceArea(surface: model.Surface) f64 {
    var half: f64 = 0;
    for (1..surface.sections.len) |k| half += 0.5 * (surface.sections[k - 1].chord + surface.sections[k].chord) * @abs(surface.sections[k].y - surface.sections[k - 1].y);
    return if (surface.symmetric and !surface.vertical) 2 * half else half;
}

/// o avião montado e as contas da montagem e do desempenho
pub const Assembled = struct {
    plane: model.Aircraft,
    built: tail_stage.Built,
    x_target: f64, // CG de projeto (x para a frente)
    h_n: f64,
    margin: f64,
    mass: f64,
    empty: f64,
    payload: f64,
    x_battery: f64,
    x_battery_used: f64,
    battery_fits: bool,
    ballast: f64,
    x_payload: f64,
    payload_moved: bool,
    margin_empty: f64,
    length: f64,
    stall_speed: f64,
    boom_hits_prop: bool,
    mass_rows: []const [4][]const u8,
    // a tração e a corrida
    cruise_thrust: f64 = 0,
    thrust_moment: f64 = 0,
    incidence_change: f64 = 0,
    hold: f64 = 0,
    hold_ok: bool = true,
    rotation_speed: f64 = std.math.inf(f64),
    liftoff_speed: f64 = 0,
    nose_load: f64 = std.math.nan(f64),
    ground_lift: ?f64 = null,
    // desempenho
    speeds: []const f64 = &.{},
    thrust: []const f64 = &.{},
    free_thrust: []const f64 = &.{}, // a tração sem o limite de potência (igual à `thrust` sem limite)
    electric_power: []const f64 = &.{}, // a potência tirada da bateria por todos os motores (W)
    limited_by_power: []const bool = &.{}, // em que V o limite de potência cortou a tração
    drag: []const f64 = &.{},
    climb: []const f64 = &.{},
    max_speed: f64 = std.math.nan(f64),
    climb_max: f64 = 0,
    climb_speed: f64 = 0,
    zero_drag: f64 = 0,
    ld_max: f64 = 0,
    ld_speed: f64 = 0,
    static_thrust: f64 = 0,
    thrust_weight: f64 = 0,
    takeoff_run: f64 = std.math.inf(f64),
    runway_mtow: f64 = std.math.nan(f64),
    masses: []const f64 = &.{},
    runs: []const f64 = &.{},
    cruise_trim_drag: f64 = 0, // C_D,trim da EH no cruzeiro
};

/// o conjunto guardado com este nome (senão o último)
pub fn chosenSet(project: *store.Project, params: *const ObjectMap) ?*ObjectMap {
    const sets = project.list("sets").items;
    if (sets.len == 0) return null;
    const wanted = store.text(params, "set", "");
    for (sets) |*item| if (item.* == .object and std.mem.eql(u8, store.nameOf(item.*), wanted)) return store.child(&item.object, "params");
    return if (sets[sets.len - 1] == .object) store.child(&sets[sets.len - 1].object, "params") else null;
}

pub fn assemble(context: *stages.Context, memory: std.mem.Allocator, params: *const ObjectMap) !?*Assembled {
    const project = &context.project;
    const set_params = chosenSet(project, params) orelse return null;
    const built = try tail_stage.build(context, memory, set_params, false) orelse return null;
    const result = built.result;
    const wing = built.wing;
    const area = wing.area;
    const chord = wing.mean_chord;
    const span = wing.span;
    const root_chord = built.shape.planform.root_chord;
    const x_le_mac = -(wing.aero_center - 0.25 * chord); // x para a frente: o bordo de ataque da raiz em 0
    const wing_z = rule(project, "wing_z");
    const density = registry.rho(project);
    const tailless = tail_stage.layoutOf(set_params) == .tailless;
    const tandem = tailless and built.wings.len > 1;

    var plane = try std.json.parseFromSliceLeaky(model.Aircraft, memory, templates.all[0].json, .{ .ignore_unknown_fields = true });
    plane.name = store.text(params, "name", "avião 1");
    for (built.surfaces) |*surface| if (std.mem.eql(u8, surface.role, "wing")) {
        surface.z += wing_z;
    };
    plane.surfaces = built.surfaces;
    plane.booms = built.booms;
    plane.boom = .{};
    plane.Sref = null;
    plane.cref = null;
    plane.bref = null;
    plane.tanks = &.{};
    plane.payload.enabled = false;
    plane.environment.density_altitude = requirement(project, "density_altitude");
    plane.power_limit = rule(project, "power_limit");
    plane.environment.rho = density;
    plane.airfield.x_warning = firstConstraint(project, "s_to", plane.airfield.x_warning);
    // a pista alvo, quando pedida, só encurta a da restrição
    const takeoff_run = requirement(project, "takeoff_run");
    if (takeoff_run > 0) plane.airfield.x_warning = @min(plane.airfield.x_warning, takeoff_run);
    plane.airfield.z_warning = requirement(project, "obstacle_h");
    if (store.flag(set_params, "flap_moment", false)) plane.modifiers = try memory.dupe(model.Modifier, &.{ .{ .kind = "solo.mccormick" }, .{ .kind = "comando.momento_flape" } });

    // fuselagem (pod) e motores
    const width = rule(project, "fuselage_width");
    const height = rule(project, "fuselage_height");
    // os motores: os da tabela, ou (projeto sem a tabela) o arranjo fixo de antes, igual
    const listed = try listedUnits(memory, context.catalog, params);
    const counts = motorCounts(params);
    var x_nose = if (counts[0] > 0) rule(project, "nose_length") else 0.6 * rule(project, "nose_length");
    var neck = field(params, "motor_z"); // z cresce para baixo: o motor sobe `neck` acima do eixo
    // o que o resto da conta precisa saber dos motores: tem algum na asa, algum no eixo da fuselagem, algum atrás
    var wing_motors = counts[1] > 0;
    var axis_motors = counts[0] > 0 or counts[2] > 0;
    var rear_motor = counts[2] > 0;
    if (listed) |found| {
        x_nose = 0.6 * rule(project, "nose_length");
        neck = 0;
        wing_motors = false;
        axis_motors = false;
        rear_motor = false;
        for (found) |unit| {
            const on_axis = @abs(unit.y) < width / 2;
            wing_motors = wing_motors or !on_axis;
            axis_motors = axis_motors or on_axis;
            if (!on_axis) continue;
            if (unit.x > 0) x_nose = @max(x_nose, unit.x);
            if (unit.x < 0) rear_motor = true;
            neck = @max(neck, -unit.z);
        }
    }
    var length = x_nose + root_chord + 0.05;
    if (tandem) length = @max(length, (x_nose + result.x_cg) / 0.5);
    var units: std.ArrayList(model.Propulsion) = .empty;
    if (listed) |found| try units.appendSlice(memory, found) else if (counts[0] > 0) try units.append(memory, unitOf(context.catalog, params, "motor 1", x_nose, 0, -neck, 1));
    if (listed == null and counts[1] > 0) {
        const diameter = unitOf(context.catalog, params, "m", 0, 0, 0, 1).propeller.D;
        var offset = if (field(params, "motor_y") > 0) field(params, "motor_y") else @max(diameter / 2 + width / 2 + 0.05, 0.15);
        if (counts[0] > 0 and field(params, "motor_y") <= 0) offset = @max(offset, diameter + 0.05);
        for (0..counts[1]) |k| {
            const side = offset + @as(f64, @floatFromInt(k)) * (diameter + 0.05);
            const single = counts[1] == 1;
            try units.append(memory, unitOf(context.catalog, params, if (single) "motor esq" else try std.fmt.allocPrint(memory, "motor esq {d}", .{k + 1}), 0.17, -side, wing_z, 1));
            try units.append(memory, unitOf(context.catalog, params, if (single) "motor dir" else try std.fmt.allocPrint(memory, "motor dir {d}", .{k + 1}), 0.17, side, wing_z, -1));
        }
    }
    var second: ?model.Surface = null;
    if (tandem) for (built.surfaces[1..]) |surface| if (std.mem.eql(u8, surface.role, "wing")) {
        second = surface;
        break;
    };
    if (listed == null and counts[2] > 0) {
        const x_rear, const z_rear = if (second) |rear| .{ rear.x - rear.sections[0].chord - 0.06, rear.z } else .{ -root_chord - 0.06, 0.0 };
        try units.append(memory, unitOf(context.catalog, params, if (units.items.len > 0) "motor atrás" else "motor 1", x_rear, 0, z_rear - (if (second == null) neck else 0), if (counts[0] > 0) -1 else 1));
    }
    plane.propulsion = units.items;
    var diameter: f64 = 0;
    for (units.items) |unit| diameter = @max(diameter, unit.propeller.D);
    const volume = std.math.pi / 6.0 * width * height * length;
    const wetted = std.math.pi * 0.5 * (width + height) * length * 0.75;
    const munk = rule(project, "fuselage_munk");
    plane.fuselage = .{ .enabled = true, .x_nose = x_nose, .length = length, .width = width, .height = height, .z = 0, .CDS = rule(project, "fuselage_cd_wet") * wetted, .Cma = 2 * munk * volume / (area * chord), .Cnb = -2 * munk * volume / (area * span), .CYb = -0.15 };

    // o CG com a fuselagem (a margem continua a pedida)
    const h_n = result.h_n - plane.fuselage.Cma / wing.lift_slope;
    // o CG dado direto (razão da CMA; os projetos antigos guardam em %, sempre acima de 1); senão, o da margem pedida
    const typed = field(params, "x_cg");
    const h_target = if (typed > 1) typed / 100 else if (typed > 0) typed else h_n - store.number(set_params, "sm_target", 12) / 100;
    const x_target = x_le_mac - h_target * chord;

    // as massas da estrutura (nome, massa, x, z)
    const Part = struct { name: []const u8, mass: f64, x: f64, z: f64 };
    var parts: std.ArrayList(Part) = .empty;
    try parts.append(memory, .{ .name = "asa", .mass = area * rule(project, "wing_density"), .x = x_le_mac - 0.4 * chord, .z = wing_z });
    for (plane.surfaces[1..]) |surface| try parts.append(memory, .{ .name = surface.name, .mass = surfaceArea(surface) * rule(project, "tail_density"), .x = surface.x - 0.4 * surface.sections[0].chord, .z = surface.z });
    const boom: ?model.Boom = if (plane.booms.len > 0) plane.booms[0] else null;
    if (boom) |tube| {
        const middle = tube.middle();
        try parts.append(memory, .{ .name = "tubo de cauda", .mass = tube.length * rule(project, "boom_density"), .x = middle[0], .z = middle[2] });
    }
    try parts.append(memory, .{ .name = "fuselagem", .mass = length * rule(project, "fuselage_density"), .x = x_nose - 0.45 * length, .z = 0 });
    try parts.append(memory, .{ .name = "trem de pouso", .mass = rule(project, "gear_mass"), .x = x_target, .z = 0.1 });
    var structure: f64 = 0;
    var moment_x: f64 = 0;
    var moment_z: f64 = 0;
    for (parts.items) |part| {
        structure += part.mass;
        moment_x += part.mass * part.x;
        moment_z += part.mass * part.z;
    }
    const x_structure = moment_x / structure;
    const z_structure = moment_z / structure;
    var inertia = [3]f64{ 0, 0, 0 };
    for (parts.items) |part| {
        const dx = part.x - x_structure;
        const dz = part.z - z_structure;
        inertia[1] += part.mass * (dx * dx + dz * dz);
        inertia[0] += part.mass * dz * dz;
        inertia[2] += part.mass * dx * dx;
        if (std.mem.eql(u8, part.name, "asa")) {
            inertia[0] += part.mass * span * span / 12;
            inertia[2] += part.mass * (span * span + chord * chord) / 12;
            inertia[1] += part.mass * chord * chord / 12;
        } else if (std.mem.eql(u8, part.name, "tubo de cauda") or std.mem.eql(u8, part.name, "fuselagem")) {
            const long = if (std.mem.eql(u8, part.name, "fuselagem")) length else boom.?.length;
            inertia[1] += part.mass * long * long / 12;
            inertia[2] += part.mass * long * long / 12;
        }
    }
    var items: std.ArrayList(model.PointMass) = .empty;
    // a massa dos motores e das hélices fica em cada motor (`carries_mass`), não em itens soltos
    var motor_mass: f64 = 0;
    var motor_moment_x: f64 = 0;
    var motor_moment_z: f64 = 0;
    for (units.items) |unit| {
        const points = follow.motorMassPoints(unit);
        motor_mass += unit.motor.mass + unit.propeller.mass;
        motor_moment_x += unit.motor.mass * points.motor[0] + unit.propeller.mass * points.propeller[0];
        motor_moment_z += unit.motor.mass * points.motor[2] + unit.propeller.mass * points.propeller[2];
    }
    try items.append(memory, .{ .name = "sistemas", .mass = rule(project, "systems_mass"), .x = 0.5 * x_nose });
    var battery_mass: f64 = 0;
    for (units.items) |unit| battery_mass += unit.battery.mass;
    var empty = structure + battery_mass + motor_mass;
    for (items.items) |item| empty += item.mass;
    const payload = @max(requirement(project, "mass") - empty, 0);
    var mass = empty + payload;
    const low = x_nose - length + 0.08;
    const high = x_nose - 0.12;
    const x_payload = if (field(params, "x_payload") != 0) std.math.clamp(x_target + field(params, "x_payload"), low, high) else x_target;
    var moment = structure * x_structure + payload * x_payload + motor_moment_x;
    for (items.items) |item| moment += item.mass * item.x;
    const x_battery = if (battery_mass > 0) (mass * x_target - moment) / battery_mass else x_target;
    const x_battery_used = std.math.clamp(x_battery, low, high);
    try items.append(memory, .{ .name = "bateria", .mass = battery_mass, .x = x_battery_used, .z = 0.02 });
    moment += battery_mass * x_battery_used;
    const balanced = @abs(x_battery_used - x_battery) < 1e-6;
    var ballast: f64 = 0;
    if (!balanced) {
        const x_ballast = if (x_battery > x_battery_used) x_nose - 0.04 else if (boom) |tube| tube.xEnd() + 0.05 else low;
        const needed = (mass * x_target - moment) / (x_ballast - x_target);
        if (needed > 0) {
            try items.append(memory, .{ .name = "lastro de equilíbrio", .mass = needed, .x = x_ballast });
            ballast = needed;
            mass += needed;
            moment += needed * x_ballast;
        }
    }
    plane.ballast = .{ .enabled = false, .mass = 0, .x = x_target };
    if (store.flag(params, "liquid", true)) {
        const count: usize = @intFromFloat(@max(field(params, "n_tanks"), 1));
        const tanks = try memory.alloc(model.Tank, count);
        for (tanks, 0..) |*tank, k| {
            const y = (@as(f64, @floatFromInt(k)) - @as(f64, @floatFromInt(count - 1)) / 2) * 0.13;
            tank.* = .{ .name = if (count > 1) try std.fmt.allocPrint(memory, "tanque {d}", .{k + 1}) else "tanque", .x = x_payload, .y = y, .z = 0.03, .side = 0.12, .volume = 0, .height = 0.08 };
        }
        plane.tanks = tanks;
    }
    if (store.flag(params, "lapes", true)) plane.payload = .{ .enabled = true, .mass = 0, .x = x_payload, .z = 0.06 };
    plane.mass = .{ .base_mass = structure, .base_cg = .{ x_structure, 0, z_structure }, .Ixx = @max(inertia[0], 1e-4), .Iyy = @max(inertia[1], 1e-4), .Izz = @max(inertia[2], 1e-4), .Ixz = 0, .items = items.items, .include_propulsion = false, .include_structure = false };
    var item_mass: f64 = motor_mass;
    var item_z: f64 = motor_moment_z;
    for (items.items) |item| {
        item_mass += item.mass;
        item_z += item.mass * item.z;
    }
    const z_cg = (structure * z_structure + item_z) / @max(structure + item_mass, 1e-9);
    plane.design_cg = .{ x_target, 0, z_cg };

    // o trem
    const clearance = rule(project, "prop_clearance");
    var gear_z = if (!wing_motors) diameter / 2 + clearance - neck else @max(diameter / 2 + clearance + wing_z, 0.12);
    if (wing_motors and axis_motors) gear_z = @max(gear_z, diameter / 2 + clearance - neck);
    // com a tabela, cada hélice livra o chão no lugar em que está
    if (listed != null) {
        gear_z = 0;
        for (units.items) |unit| gear_z = @max(gear_z, unit.z + unit.propeller.D / 2 + clearance);
    }
    // com pescoço, o trem baixa até a fuselagem quase encostar no chão (2 cm de folga)
    if (neck > 0) gear_z = @max(gear_z, height / 2 + 0.02);
    const lift_gear = @max(field(params, "gear_h") - gear_z, 0);
    gear_z += lift_gear;
    const x_main_offset = if (field(params, "x_tdp") > 0) field(params, "x_tdp") else rule(project, "main_gear_aft");
    const roll = requirement(project, "mu_roll");
    const boom_end: ?[3]f64 = if (boom) |tube| tube.end() else null;
    if (std.mem.eql(u8, store.text(params, "gear", gears[0]), gears[0])) {
        const x_nose_wheel = if (field(params, "x_tdn") > 0) x_target + field(params, "x_tdn") else x_nose - 0.10;
        const pitch = field(params, "ground_pitch");
        const z_nose_wheel = if (pitch <= 0) gear_z else gear_z + (x_nose_wheel - (x_target - x_main_offset)) * @tan(std.math.degreesToRadians(pitch));
        plane.gear = .{ .layout = "tricycle", .main_x = x_target - x_main_offset, .main_track = rule(project, "track"), .main_z = gear_z, .steer_x = x_nose_wheel, .steer_z = z_nose_wheel, .tail_skid = false, .mu_roll = roll };
    } else {
        plane.gear = .{ .layout = "conventional", .main_x = x_target + (if (field(params, "x_tdp") > 0) field(params, "x_tdp") else 0.10), .main_track = rule(project, "track"), .main_z = gear_z, .steer_x = if (boom_end) |end| end[0] else x_target - 0.6, .steer_z = (if (boom_end) |end| end[2] else 0) + 0.05 + lift_gear, .steer_k = 1500, .steer_c = 40, .tail_skid = false, .mu_roll = roll };
    }
    const weight = mass * gravity;
    const stall_speed = @sqrt(2 * weight / (density * area * wing.lift_max));
    plane.takeoff.VR = @round(1.15 * stall_speed * 100) / 100;
    plane.takeoff.sR = 0;
    plane.autopilot.CL0 = wing.lift_zero + wing.lift_slope * std.math.degreesToRadians(wing.incidence);
    plane.autopilot.CLa = wing.lift_slope;

    // o comprimento total
    var front: f64 = x_nose;
    var back: f64 = x_nose;
    for (units.items) |unit| {
        front = @max(front, unit.x);
        back = @min(back, unit.x);
    }
    for (plane.surfaces) |surface| {
        front = @max(front, surface.x - surface.sections[0].chord);
        back = @min(back, surface.x - surface.sections[0].chord);
    }
    if (boom_end) |end| back = @min(back, end[0]);

    // a tabela de massas
    var rows: std.ArrayList([4][]const u8) = .empty;
    for (parts.items) |part| try rows.append(memory, .{ "PV", part.name, try std.fmt.allocPrint(memory, "{d:.3}", .{part.mass}), try std.fmt.allocPrint(memory, "{d:.3}", .{part.x}) });
    for (plane.propulsion) |unit| {
        const points = follow.motorMassPoints(unit);
        try rows.append(memory, .{ "PV", try std.fmt.allocPrint(memory, "{s}: motor", .{unit.name}), try std.fmt.allocPrint(memory, "{d:.3}", .{unit.motor.mass}), try std.fmt.allocPrint(memory, "{d:.3}", .{points.motor[0]}) });
        try rows.append(memory, .{ "PV", try std.fmt.allocPrint(memory, "{s}: hélice", .{unit.name}), try std.fmt.allocPrint(memory, "{d:.3}", .{unit.propeller.mass}), try std.fmt.allocPrint(memory, "{d:.3}", .{points.propeller[0]}) });
    }
    for (items.items) |item| try rows.append(memory, .{ "PV", item.name, try std.fmt.allocPrint(memory, "{d:.3}", .{item.mass}), try std.fmt.allocPrint(memory, "{d:.3}", .{item.x}) });
    if (payload > 0) try rows.append(memory, .{ "CP", "estimada = massa de projeto − PV (os kg na Montagem)", try std.fmt.allocPrint(memory, "{d:.3}", .{payload}), try std.fmt.allocPrint(memory, "{d:.3}", .{x_payload}) });
    const x_empty = (moment - payload * x_payload) / @max(mass - payload, 1e-9);

    const out = try memory.create(Assembled);
    out.* = .{
        .plane = plane,
        .built = built,
        .x_target = x_target,
        .h_n = h_n,
        .margin = 100 * (h_n - h_target),
        .mass = mass,
        .empty = mass - payload,
        .payload = payload,
        .x_battery = x_battery,
        .x_battery_used = x_battery_used,
        .battery_fits = balanced,
        .ballast = ballast,
        .x_payload = x_payload,
        .payload_moved = @abs(x_payload - x_target) > 1e-6,
        .margin_empty = 100 * (h_n - (x_le_mac - x_empty) / chord),
        .length = front - back,
        .stall_speed = stall_speed,
        .boom_hits_prop = rear_motor and boom != null and second == null,
        .mass_rows = rows.items,
    };
    try thrustTrim(context, memory, out, set_params, z_cg);
    try performance(context, memory, out);
    return out;
}

pub fn firstConstraint(project: *store.Project, key: []const u8, fallback: f64) f64 {
    for ((registry.constraintList(project) catch return fallback).items) |item| {
        const constraint = registry.readConstraint(item);
        if (constraint.active and std.mem.eql(u8, constraint.key, key)) return constraint.value;
    }
    return fallback;
}

/// o C_D0 do avião: as superfícies (C_d0 do perfil × área × η) mais a fuselagem e o tubo, na área da asa
fn zeroDrag(plane: model.Aircraft, area: f64) f64 {
    var total: f64 = 0;
    for (plane.surfaces) |surface| {
        const numbers = aircraft_model.params.props2d(surface.airfoil) catch [5]f64{ 0, 0, 0, surface.airfoil.cd0, 0 };
        total += numbers[3] * surfaceArea(surface) * surface.eta;
    }
    if (plane.fuselage.enabled) total += plane.fuselage.CDS;
    for (plane.booms) |tube| if (tube.enabled) {
        total += 0.006 * std.math.pi * tube.diameter * tube.length;
    };
    return total / area;
}

fn inducedFactor(assembled: *const Assembled) f64 {
    const wing = assembled.built.wing;
    return 1 / (std.math.pi * wing.aspect_ratio * std.math.clamp(wing.oswald, 0.5, 1.0));
}

/// a EH retrimada com o momento da tração (motor inclinado ou fora do CG) e o trim de decolagem (`thrust_trim`)
fn thrustTrim(context: *stages.Context, memory: std.mem.Allocator, assembled: *Assembled, set_params: *const ObjectMap, z_cg: f64) !void {
    const project = &context.project;
    const plane = &assembled.plane;
    const units = try cruiseUnits(memory, plane.propulsion);
    if (units.len == 0) return;
    const wing = assembled.built.wing;
    const result = assembled.built.result;
    const area = wing.area;
    const chord = wing.mean_chord;
    const density = registry.rho(project);
    const weight = assembled.mass * gravity;
    const count: f64 = @floatFromInt(units.len);
    const dynamic = 0.5 * density * std.math.pow(f64, requirement(project, "V_cruise"), 2);
    const factor = inducedFactor(assembled);
    const lift = weight / (dynamic * area);
    const cruise_thrust = dynamic * area * (zeroDrag(plane.*, area) + factor * lift * lift);
    const moment = thrustMoment(units, cruise_thrust / count, assembled.x_target, z_cg) / (dynamic * area * chord);
    var change: f64 = 0;
    if (result.statics) |statics| {
        change = moment / (statics.eta * result.volume_h * result.tail_slope);
        const surfaces = @constCast(plane.surfaces);
        for (surfaces) |*surface| if (std.mem.eql(u8, surface.role, "htail")) {
            surface.incidence += std.math.radiansToDegrees(change) * @cos(std.math.degreesToRadians(surface.dihedral));
        };
    }
    assembled.cruise_thrust = cruise_thrust;
    assembled.thrust_moment = moment;
    assembled.incidence_change = std.math.radiansToDegrees(change);
    if (!std.mem.eql(u8, plane.gear.layout, "tricycle")) return;
    _ = set_params;

    // a corrida: momentos no trem principal (+ cabra), com a tração do motor inclinado
    const gear_x = plane.gear.main_x;
    const gear_z = plane.gear.main_z;
    var ground_lift = result.ground_lift;
    const pitch = if (plane.gear.steer_x != gear_x) std.math.atan((plane.gear.steer_z - gear_z) / (plane.gear.steer_x - gear_x)) else 0;
    var weight_arm = assembled.x_target - gear_x;
    if (pitch > 0) {
        ground_lift += wing.lift_slope * pitch;
        weight_arm = weight_arm * @cos(pitch) - (gear_z - z_cg) * @sin(pitch);
    }
    const base = (plane.gear.steer_x - gear_x) * @cos(pitch);
    assembled.nose_load = if (base > 1e-6) weight_arm / base else 0;
    const liftoff = 1.1 * @sqrt(2 * weight / (density * area * wing.lift_max));
    const gear_aft = -gear_x; // m atrás do bordo de ataque da raiz
    const aero = struct {
        fn of(wing_result: anytype, tail_result: anytype, lift_ground: f64, deflection: f64, gear_at: f64, extra: f64) f64 {
            return wing_result.moment + lift_ground * (gear_at - wing_result.aero_center) / wing_result.mean_chord + tail_result.groundMoment(lift_ground, deflection, gear_at, extra);
        }
    }.of;
    const de_max = std.math.degreesToRadians(rule(project, "de_max"));
    const de_down = std.math.degreesToRadians(rule(project, "de_down"));
    const steps: usize = @intFromFloat(std.math.clamp(@round(rule(project, "ref_corrida_pontos")), 2, ground.max_grid));
    const last_step: f64 = @floatFromInt(steps - 1);
    var speed_buffer: [ground.max_grid]f64 = undefined;
    var thrust_buffer: [ground.max_grid]f64 = undefined;
    const early_speeds = speed_buffer[0..steps];
    const early_thrust = thrust_buffer[0..steps];
    for (0..steps) |i| {
        early_speeds[i] = 0.5 + (1.6 * liftoff - 0.5) * @as(f64, @floatFromInt(i)) / last_step;
        early_thrust[i] = unitThrust(units[0], early_speeds[i], density, unitPowerLimit(plane.*));
    }
    // a inércia da aceleração no CG (acima do apoio do trem) cabra o avião e compensa o momento picador da tração
    // (`ground.GroundRun.rot_h`): a = (T − D − μ (W − L)) / m, com o C_L e o C_D da corrida
    const inertia: Inertia = .{ .height = gear_z - z_cg, .weight = weight, .rho = density, .area = area, .lift = ground_lift, .drag = zeroDrag(plane.*, area) + inducedFactor(assembled) * ground_lift * ground_lift, .mu = requirement(project, "mu_roll") };
    const Lifts = struct {
        fn any(speeds: []const f64, thrusts: []const f64, limit: f64, rho: f64, s: f64, c: f64, cm: f64, list: []const model.Propulsion, gx: f64, gz: f64, w: f64, arm: f64, push: Inertia) bool {
            for (speeds, thrusts) |speed, thrust| {
                if (speed > limit) continue;
                if (0.5 * rho * speed * speed * s * c * cm + thrustMoment(list, thrust, gx, gz) - w * arm + push.moment(speed, thrust) > 0) return true;
            }
            return false;
        }
    };
    const neutral = aero(wing, result, ground_lift, 0, gear_aft, change);
    if (Lifts.any(early_speeds, early_thrust, 0.95 * liftoff, density, area, chord, neutral, units, gear_x, gear_z, weight, weight_arm, inertia)) {
        const low: f64 = 0;
        const high = de_down;
        if (Lifts.any(early_speeds, early_thrust, 0.95 * liftoff, density, area, chord, aero(wing, result, ground_lift, high, gear_aft, change), units, gear_x, gear_z, weight, weight_arm, inertia)) {
            assembled.hold = rule(project, "de_down");
            assembled.hold_ok = false;
        } else {
            var bisection: core.optim.scalar.Bisection = .{ .low = low, .high = high };
            for (0..@intFromFloat(@max(@round(rule(project, "ref_bissecoes")), 1))) |_| {
                const middle = bisection.middle();
                const lifts = Lifts.any(early_speeds, early_thrust, 0.95 * liftoff, density, area, chord, aero(wing, result, ground_lift, middle, gear_aft, change), units, gear_x, gear_z, weight, weight_arm, inertia);
                bisection.move(middle, if (lifts) .raise else .lower);
            }
            assembled.hold = std.math.radiansToDegrees(bisection.high);
        }
        plane.takeoff.de0 = @round(assembled.hold * 100) / 100;
    }
    const full = aero(wing, result, ground_lift, -de_max, gear_aft, change);
    for (early_speeds, early_thrust) |speed, thrust| {
        if (0.5 * density * speed * speed * area * chord * full + thrustMoment(units, thrust, gear_x, gear_z) - weight * weight_arm + inertia.moment(speed, thrust) > 0) {
            assembled.rotation_speed = speed;
            break;
        }
    }
    if (pitch > 0) {
        assembled.ground_lift = ground_lift;
        assembled.rotation_speed = @min(assembled.rotation_speed, if (ground_lift > 0) @sqrt(2 * weight / (density * area * ground_lift)) else std.math.inf(f64));
    }
    assembled.liftoff_speed = liftoff;
}

/// o desempenho rápido: tração × arrasto, subida, corrida e o MTOW pela pista (`performance`)
fn performance(context: *stages.Context, memory: std.mem.Allocator, assembled: *Assembled) !void {
    const project = &context.project;
    const plane = assembled.plane;
    const units = try cruiseUnits(memory, plane.propulsion);
    const wing = assembled.built.wing;
    const result = assembled.built.result;
    const area = wing.area;
    const chord = wing.mean_chord;
    const density = registry.rho(project);
    const weight = assembled.mass * gravity;
    const zero = zeroDrag(plane, area);
    const factor = inducedFactor(assembled);
    const cruise = requirement(project, "V_cruise");
    const stall = assembled.stall_speed;
    const count: usize = @intFromFloat(@max(@round(rule(project, "ref_curvas_pontos")), 2));
    const last_point: f64 = @floatFromInt(count - 1);
    const speeds = try memory.alloc(f64, count);
    const thrust = try memory.alloc(f64, count);
    const drag = try memory.alloc(f64, count);
    const climb = try memory.alloc(f64, count);
    const free_thrust = try memory.alloc(f64, count);
    const electric = try memory.alloc(f64, count);
    @memset(electric, 0);
    const limited_by_power = try memory.alloc(bool, count);
    @memset(limited_by_power, false);
    const first = @max(0.8 * stall, 2.0);
    const last = @max(3.0 * stall, cruise * 1.8);
    var tilt: f64 = 0;
    for (units) |unit| tilt += unit.tilt;
    tilt = if (units.len > 0) std.math.degreesToRadians(tilt / @as(f64, @floatFromInt(units.len))) else 0;
    // o arrasto de trimagem da EH (C_L,h que equilibra, com o momento da tração crescendo com o arrasto)
    const cruise_lift = wing.lift_cruise;
    const cruise_drag = zero + factor * cruise_lift * cruise_lift;
    var best: usize = 0;
    var nearest: usize = 0;
    const trims = try memory.alloc(f64, count);
    for (0..count) |i| {
        const speed = first + (last - first) * @as(f64, @floatFromInt(i)) / last_point;
        speeds[i] = speed;
        var total: f64 = 0;
        var free_total: f64 = 0;
        for (units) |unit| {
            const operating = unitPoint(unit, speed, density, unitPowerLimit(plane));
            total += operating.thrust;
            electric[i] += operating.power;
            if (operating.limit == .power) limited_by_power[i] = true;
            if (operating.limit == .power) free_total += unitThrust(unit, speed, density, 0) else free_total += operating.thrust;
        }
        free_thrust[i] = free_total;
        thrust[i] = total;
        const dynamic = 0.5 * density * speed * speed;
        const lift = weight / (dynamic * area);
        const untrimmed = zero + factor * lift * lift;
        var trim: f64 = 0;
        if (result.statics) |statics| {
            const thrust_moment = assembled.thrust_moment * untrimmed / @max(cruise_drag, 1e-6);
            const tail_lift = (wing.moment + lift * (result.h_cg - result.h_ac) + thrust_moment) / (statics.eta * result.volume_h);
            const tail_aspect = @max(result.span_h * result.span_h / @max(result.area_h + (if (result.gamma > 0) result.area_v else 0), 1e-9), 1.0);
            trim = result.tail_area_share * tail_lift * tail_lift / (std.math.pi * 0.8 * tail_aspect);
        }
        drag[i] = dynamic * area * (untrimmed + trim);
        if (@abs(speed - cruise) < @abs(speeds[nearest] - cruise)) nearest = i;
        trims[i] = trim;
        climb[i] = (total * @cos(tilt) - drag[i]) * speed / weight;
        if (total * @cos(tilt) >= drag[i]) assembled.max_speed = speed;
        if (climb[i] > climb[best]) best = i;
    }
    assembled.cruise_trim_drag = trims[nearest];
    assembled.speeds = speeds;
    assembled.thrust = thrust;
    assembled.free_thrust = free_thrust;
    assembled.electric_power = electric;
    assembled.limited_by_power = limited_by_power;
    assembled.drag = drag;
    assembled.climb = climb;
    assembled.climb_max = climb[best];
    assembled.climb_speed = speeds[best];
    assembled.zero_drag = zero;
    assembled.ld_max = 0.5 / @sqrt(factor * zero);
    assembled.ld_speed = @sqrt(2 * weight / (density * area) * @sqrt(factor / zero));
    var static_thrust: f64 = 0;
    for (units) |unit| static_thrust += unitThrust(unit, 0, density, unitPowerLimit(plane));
    assembled.static_thrust = static_thrust;
    assembled.thrust_weight = static_thrust / weight;

    // a corrida no chão é do núcleo
    var run: ground.GroundRun = .{ .rho = density, .S = area, .CLg = assembled.ground_lift orelse result.ground_lift, .CD0 = zero, .K = factor, .CLmax = wing.lift_max, .mu = requirement(project, "mu_roll"), .sin_tl = @sin(tilt), .cos_tl = @cos(tilt), .lift_off = @intFromBool(assembled.ground_lift != null) };
    const grid = @min(count + 1, ground.max_grid);
    run.V[0] = 0;
    run.T[0] = static_thrust;
    for (1..grid) |i| {
        run.V[i] = speeds[i - 1];
        run.T[i] = thrust[i - 1];
    }
    run.n = @intCast(grid);
    if (std.mem.eql(u8, plane.gear.layout, "tricycle") and units.len > 0) {
        // a rotação: o momento do profundor todo cabrando mais o da tração, sem o do peso
        const rotation_points: usize = @intFromFloat(std.math.clamp(@round(rule(project, "ref_rotacao_pontos")), 2, ground.max_grid));
        const last_rotation: f64 = @floatFromInt(rotation_points - 1);
        const gear_x = plane.gear.main_x;
        const gear_z = plane.gear.main_z;
        const full = wing.moment + run.CLg * (-gear_x - wing.aero_center) / chord + result.groundMoment(run.CLg, -std.math.degreesToRadians(rule(project, "de_max")), -gear_x, std.math.degreesToRadians(assembled.incidence_change));
        for (0..rotation_points) |i| {
            const speed = 0.5 + (40.0 - 0.5) * @as(f64, @floatFromInt(i)) / last_rotation;
            run.rot_V[i] = speed;
            run.rot_a[i] = 0.5 * density * speed * speed * area * chord * full + thrustMoment(units, unitThrust(units[0], speed, density, unitPowerLimit(plane)), gear_x, gear_z);
        }
        var pitch: f64 = 0;
        if (plane.gear.steer_x != gear_x) pitch = std.math.atan((plane.gear.steer_z - gear_z) / (plane.gear.steer_x - gear_x));
        var weight_arm = assembled.x_target - gear_x;
        if (pitch > 0) weight_arm = weight_arm * @cos(pitch) - (gear_z - plane.design_cg.?[2]) * @sin(pitch);
        run.rot_arm = weight_arm;
        run.rot_h = gear_z - plane.design_cg.?[2];
        run.n_rot = @intCast(rotation_points);
        run.rot_on = 1;
    }
    assembled.takeoff_run = ground.run(&run, assembled.mass, &core.numerics.defaults);
    const runway = firstConstraint(project, "s_to", 50);
    const low = @max(assembled.empty, 0.1);
    assembled.runway_mtow = ground.mtow(&run, low, @max(4 * assembled.mass, 1.0), runway, &core.numerics.defaults);
    const sweep: usize = @intFromFloat(@max(@round(rule(project, "ref_massa_pontos")), 2));
    const last_mass: f64 = @floatFromInt(sweep - 1);
    const masses = try memory.alloc(f64, sweep);
    const runs = try memory.alloc(f64, sweep);
    const heaviest = @max(2.2 * assembled.mass, if (std.math.isFinite(assembled.runway_mtow)) assembled.runway_mtow else 0) * 1.05;
    const lightest = @max(assembled.empty, 0.5);
    for (masses, runs, 0..) |*item, *distance, i| {
        item.* = lightest + (heaviest - lightest) * @as(f64, @floatFromInt(i)) / last_mass;
        const value = ground.run(&run, item.*, &core.numerics.defaults);
        distance.* = if (std.math.isFinite(value)) value else std.math.nan(f64);
    }
    assembled.masses = masses;
    assembled.runs = runs;
}

// ------------------------------------------------------------------ pedidos
/// muda o projeto conforme o pedido
pub fn apply(context: *stages.Context, memory: std.mem.Allocator, request: stages.Request) ![]const u8 {
    const project = &context.project;
    const params = draft(project);
    // a vista aproxima do motor só enquanto é ele que se edita ou que se clicou na tabela
    if (!std.mem.eql(u8, request.do, "show") and !std.mem.eql(u8, request.do, "grid")) context.focus_motor = null;
    if (context.takeSelection("motores")) |row| context.focus_motor = row;
    if (std.mem.eql(u8, request.do, "grid")) {
        if (!std.mem.eql(u8, request.grid, "motores")) return error.UnknownGrid;
        try editMotors(context, memory, request);
        _ = context.save();
        return "";
    }
    if (std.mem.eql(u8, request.do, "set")) {
        const values = request.values orelse return "";
        if (try stages.applyFields(project, params, &power_fields, "", values) > 0) _ = context.save();
        return "";
    }
    if (std.mem.eql(u8, request.do, "load")) {
        const list = project.list("aircraft");
        const index = stages.within(request.index, list.items.len) orelse return "";
        const kept = store.child(&list.items[index].object, "params") orelse return "";
        try project.root.object.put(project.memory(), "power_draft", try stages.clone(project.memory(), .{ .object = kept.* }));
        _ = context.save();
        return "";
    }
    if (std.mem.eql(u8, request.do, "delete")) {
        const list = project.list("aircraft");
        const index = stages.within(request.index, list.items.len) orelse return "";
        _ = list.orderedRemove(index);
        _ = context.save();
        return "";
    }
    if (std.mem.eql(u8, request.do, "keep")) return saveAircraft(context, memory);
    return "";
}

fn numberOf(value: Value) ?f64 {
    return switch (value) {
        .float => |x| x,
        .integer => |x| @floatFromInt(x),
        .number_string, .string => |x| std.fmt.parseFloat(f64, x) catch null,
        else => null,
    };
}

/// uma linha da tabela dos motores a partir de um motor montado
fn motorRow(owned: std.mem.Allocator, unit: model.Propulsion, parts: Parts) !Value {
    var row: ObjectMap = .empty;
    try row.put(owned, "motor", .{ .string = try owned.dupe(u8, parts.motor) });
    try row.put(owned, "propeller", .{ .string = try owned.dupe(u8, parts.propeller) });
    try row.put(owned, "battery", .{ .string = try owned.dupe(u8, parts.battery) });
    try row.put(owned, "name", .{ .string = try owned.dupe(u8, unit.name) });
    try row.put(owned, "x", .{ .float = unit.x });
    try row.put(owned, "y", .{ .float = unit.y });
    try row.put(owned, "height", .{ .float = -unit.z });
    try row.put(owned, "tilt", .{ .float = unit.tilt });
    try row.put(owned, "sense", .{ .float = unit.sense });
    try row.put(owned, "duty", .{ .string = @tagName(unit.duty) });
    try row.put(owned, "pair", .{ .string = pair_choices[0] });
    return .{ .object = row };
}

/// muda a tabela dos motores: na primeira mudança ela nasce com os motores que o arranjo de antes punha
fn editMotors(context: *stages.Context, memory: std.mem.Allocator, request: stages.Request) !void {
    const project = &context.project;
    const owned = project.memory();
    const params = draft(project);
    if (motorRows(params) == null) {
        var rows = std.json.Array.init(owned);
        if (try assemble(context, memory, params)) |assembled| for (assembled.plane.propulsion) |unit| try rows.append(try motorRow(owned, unit, partsOf(params, null)));
        try params.put(owned, "motors", .{ .array = rows });
    }
    const rows = &params.getPtr("motors").?.array;
    context.focus_motor = null;
    if (std.mem.eql(u8, request.edit, "add")) {
        var taken: std.ArrayList([]const u8) = .empty;
        for (rows.items) |row| if (row == .object) try taken.append(memory, store.text(&row.object, "name", ""));
        // o motor novo nasce ao lado do último (um diâmetro de hélice a mais em y), para não ficar em cima dele
        var unit = unitOf(context.catalog, params, try stages.nextName(owned, "motor 1", taken.items), 0.3, 0, 0, 1);
        unit.tilt = 0;
        if (rows.items.len > 0 and rows.items[rows.items.len - 1] == .object) {
            const last = &rows.items[rows.items.len - 1].object;
            unit.x = store.number(last, "x", unit.x);
            unit.y = store.number(last, "y", 0) + unit.propeller.D + 0.05;
            unit.z = -store.number(last, "height", 0);
        }
        // as peças do motor novo: as do último
        const parts = partsOf(params, if (rows.items.len > 0 and rows.items[rows.items.len - 1] == .object) &rows.items[rows.items.len - 1].object else null);
        equip(context.catalog, &unit, parts);
        try rows.append(try motorRow(owned, unit, parts));
        context.focus_motor = rows.items.len - 1;
        return;
    }
    if (rows.items.len == 0) return;
    const index: usize = stages.within(request.row, rows.items.len) orelse rows.items.len - 1;
    if (std.mem.eql(u8, request.edit, "delete")) {
        _ = rows.orderedRemove(index);
        return;
    }
    if (!std.mem.eql(u8, request.edit, "set")) return error.UnknownEdit;
    context.focus_motor = index;
    if (rows.items[index] != .object) return;
    const row = &rows.items[index].object;
    if (request.value == .string and numberOf(request.value) == null) return store.setText(project, row, request.key, request.value.string);
    const number = numberOf(request.value) orelse return;
    try store.setNumber(project, row, request.key, number);
}

/// a caixa do motor `index` da tabela (o disco da hélice e o corpo do motor), para a vista aproximar
fn motorFocus(units: []const model.Propulsion, rows: []const Value, index: usize) ?simulation.Focus {
    if (index >= rows.len or rows[index] != .object) return null;
    const name = store.text(&rows[index].object, "name", "");
    var low: [3]f64 = @splat(std.math.inf(f64));
    var high: [3]f64 = @splat(-std.math.inf(f64));
    for (units) |unit| {
        const own = std.mem.eql(u8, unit.name, name) or (std.mem.startsWith(u8, unit.name, name) and unit.name.len > name.len and unit.name[name.len] == ' ');
        if (!own) continue;
        const radius = @max(unit.propeller.D / 2, unit.motor.diameter);
        const back = aircraft_model.skeleton.motorBack(unit);
        const front = [3]f64{ unit.x, unit.y, unit.z };
        for ([_][3]f64{ front, back }) |point| for (0..3) |i| {
            const reach = if (i == 0) 0.05 else radius;
            low[i] = @min(low[i], point[i] - reach);
            high[i] = @max(high[i], point[i] + reach);
        };
    }
    if (!std.math.isFinite(low[0])) return null;
    return .{ .low = low, .high = high };
}

/// "Salvar": sem avião no projeto, cria o avião; com avião, o que mudou aqui vira uma variante nova dele (o avião
/// gravado fica como está); igual, nada muda
fn saveAircraft(context: *stages.Context, memory: std.mem.Allocator) ![]const u8 {
    const rebuilt = (try project_aircraft.build(context, memory)) orelse return "Guarde um conjunto primeiro.";
    const existing = (try project_aircraft.savedAircraft(context, memory)) orelse {
        const written = (try project_aircraft.sync(context, memory, .all)) orelse return "";
        const length = @min(written.len, context.sent_path.len);
        @memcpy(context.sent_path[0..length], written[0..length]);
        context.sent_len = length;
        return "avião criado";
    };
    var plane = existing;
    project_aircraft.contribute(&plane, &rebuilt, .power);
    const options: std.json.Stringify.Options = .{ .emit_null_optional_fields = false };
    const before = try std.json.Stringify.valueAlloc(memory, existing, options);
    const after = try std.json.Stringify.valueAlloc(memory, plane, options);
    if (std.mem.eql(u8, before, after)) return "sem mudanças";
    context.variant_json = after;
    return "";
}

// ------------------------------------------------------------------ a página
fn text(memory: std.mem.Allocator, comptime format: []const u8, args: anytype) ![]const u8 {
    return std.fmt.allocPrint(memory, format, args);
}

fn status(ok: bool, soft: bool) @FieldType(simulation.Check, "status") {
    return if (ok) .ok else if (soft) .atencao else .falha;
}

fn numberText(memory: std.mem.Allocator, value: f64) ![]const u8 {
    var buffer: [32]u8 = undefined;
    return memory.dupe(u8, registry.format(&buffer, value));
}

/// a página: o formulário, os aviões guardados, a conta, a tabela de massas e a vista 3D
pub fn page(context: *stages.Context, memory: std.mem.Allocator) !simulation.StagePage {
    const project = &context.project;
    const params = draft(project);
    var set_names: std.ArrayList([]const u8) = .empty;
    for (project.list("sets").items) |item| try set_names.append(memory, store.nameOf(item));
    const motors = try context.catalog.motorNames(memory);
    const propellers = try context.catalog.propellerNames(memory);
    var batteries: std.ArrayList([]const u8) = .empty;
    for (try context.catalog.batteryNames(memory)) |name| try batteries.append(memory, name);
    var form: std.ArrayList(simulation.Param) = .empty;
    for (power_fields) |item| {
        if (isLayoutField(item.key)) continue; // os motores vêm da tabela
        const per_motor = std.mem.eql(u8, item.key, "motor") or std.mem.eql(u8, item.key, "propeller") or std.mem.eql(u8, item.key, "battery");
        if (per_motor and motorRows(params) != null) continue; // com a tabela, cada motor diz as peças dele
        var param = try stages.fieldParam(params, item, "", "", memory);
        const choices: ?[]const []const u8 = if (std.mem.eql(u8, item.key, "set")) set_names.items else if (std.mem.eql(u8, item.key, "motor")) motors else if (std.mem.eql(u8, item.key, "propeller")) propellers else if (std.mem.eql(u8, item.key, "battery")) batteries.items else null;
        if (choices) |list| {
            param.kind = .choice;
            param.choices = list;
        }
        try form.append(memory, param);
    }
    var out: simulation.StagePage = .{
        .title = "Motores e montagem",
        .help = "Onde ficam os motores, e com isso a bateria, a carga paga, a fuselagem e o trem. Salvar cria o avião do projeto, ou uma variante dele quando já existe.",
        .keep_label = "Salvar",
        .params = form.items,
    };
    if (context.sent_len > 0) {
        out.reload = try memory.dupe(u8, context.sent_path[0..context.sent_len]);
        context.sent_len = 0;
    }
    if (context.variant_json.len > 0) {
        out.variant = context.variant_json;
        context.variant_json = "";
    }
    const assembled = try assemble(context, memory, params) orelse {
        out.message = "Guarde um conjunto primeiro (Estabilidade → Empenagem e comandos → Guardar conjunto).";
        return out;
    };
    const runway = firstConstraint(project, "s_to", std.math.nan(f64));
    const requested_mass = requirement(project, "mass");
    const cruise = requirement(project, "V_cruise");

    // os gráficos
    const figures = try simulation.Figures.init(memory, &plots);
    try figures.curve("T", .{ .name = "tração T", .x = assembled.speeds, .y = assembled.thrust, .color = "#1f77b4", .width = 2.4 });
    try figures.curve("T", .{ .name = "arrasto D", .x = assembled.speeds, .y = assembled.drag, .color = "#d62728", .width = 2.4 });
    if (assembled.plane.power_limit > 0) {
        // o limite de potência: a tração sem ele (tracejada) e os V em que ele cortou a tração
        try figures.curve("T", .{ .name = "T sem o limite", .x = assembled.speeds, .y = assembled.free_thrust, .color = "#1f77b4", .dashed = true });
        var limited_x: std.ArrayList(f64) = .empty;
        var limited_y: std.ArrayList(f64) = .empty;
        for (assembled.speeds, assembled.thrust, assembled.limited_by_power) |speed, value, limited| if (limited) {
            try limited_x.append(memory, speed);
            try limited_y.append(memory, value);
        };
        if (limited_x.items.len > 0) try figures.curve("T", .{ .name = "limitada pela potência", .x = limited_x.items, .y = limited_y.items, .color = "#ff7f0e", .marker = "o", .size = 4 });
    }
    try figures.guide("T", .{ .name = "estol", .value = assembled.stall_speed, .vertical = true, .color = "#7f7f7f" });
    try figures.guide("T", .{ .name = "cruzeiro", .value = cruise, .vertical = true, .color = "#2ca02c" });
    try figures.curve("RC", .{ .name = "razão de subida", .x = assembled.speeds, .y = assembled.climb, .color = "#1f77b4", .width = 2.4 });
    try figures.guide("RC", .{ .name = "0", .value = 0, .vertical = false, .color = "#7f7f7f", .dashed = true, .legend = false });
    try figures.curve("to", .{ .name = "corrida", .x = assembled.masses, .y = assembled.runs, .color = "#1f77b4", .width = 2.4 });
    if (std.math.isFinite(runway)) try figures.guide("to", .{ .name = "pista", .value = runway, .vertical = false, .color = "#d62728" });
    try figures.guide("to", .{ .name = "massa do avião", .value = assembled.mass, .vertical = true, .color = "#000000" });
    if (std.math.isFinite(assembled.runway_mtow)) try figures.guide("to", .{ .name = "MTOW pela pista", .value = assembled.runway_mtow, .vertical = true, .color = "#2ca02c" });

    // o resumo
    var summary: std.ArrayList([2][]const u8) = .empty;
    try summary.append(memory, .{ "PV (vazio), CP (carga paga), total (kg)", try text(memory, "{d:.3}, {d:.3}, {d:.3}", .{ assembled.empty, assembled.payload, assembled.mass }) });
    try summary.append(memory, .{ "fração de carga paga CP/total", try text(memory, "{d:.3}", .{assembled.payload / assembled.mass}) });
    if (assembled.ballast > 0) try summary.append(memory, .{ "lastro de equilíbrio (kg, entra no PV)", try text(memory, "{d:.3}", .{assembled.ballast}) });
    try summary.append(memory, .{ "CG (x m), margem estática com a fuselagem (% CMA)", try text(memory, "{d:.3}, {d:.1}", .{ assembled.x_target, assembled.margin }) });
    try summary.append(memory, .{ "comprimento total (m)", try text(memory, "{d:.3}", .{assembled.length}) });
    try summary.append(memory, .{ "V de estol, V máx. (m/s)", try text(memory, "{d:.2}, {d:.2}", .{ assembled.stall_speed, assembled.max_speed }) });
    try summary.append(memory, .{ "subida máx. (m/s) em V", try text(memory, "{d:.2} em {d:.1}", .{ assembled.climb_max, assembled.climb_speed }) });
    try summary.append(memory, .{ "C_D0, (L/D) máx., V de L/D máx.", try text(memory, "{d:.4}, {d:.2}, {d:.2}", .{ assembled.zero_drag, assembled.ld_max, assembled.ld_speed }) });
    if (assembled.plane.power_limit > 0) {
        var peak: f64 = 0;
        var first_limited: f64 = std.math.nan(f64);
        var last_limited: f64 = std.math.nan(f64);
        for (assembled.speeds, assembled.electric_power, assembled.limited_by_power) |speed, power, limited| {
            peak = @max(peak, power);
            if (!limited) continue;
            if (std.math.isNan(first_limited)) first_limited = speed;
            last_limited = speed;
        }
        try summary.append(memory, .{ "limite de potência (W), maior potência tirada da bateria (W)", try text(memory, "{d:.0}, {d:.0}", .{ assembled.plane.power_limit, peak }) });
        try summary.append(memory, .{ "o limite corta a tração de V a V (m/s)", if (std.math.isNan(first_limited)) "em nenhuma V" else try text(memory, "{d:.1} a {d:.1}", .{ first_limited, last_limited }) });
    }
    try summary.append(memory, .{ "tração estática (N), T/W", try text(memory, "{d:.2}, {d:.3}", .{ assembled.static_thrust, assembled.thrust_weight }) });
    try summary.append(memory, .{ "corrida de decolagem (m)", try text(memory, "{d:.2}", .{assembled.takeoff_run}) });
    try summary.append(memory, .{ "MTOW pela pista (kg); CP possível = MTOW − PV (kg)", try text(memory, "{d:.3}; {d:.3}", .{ assembled.runway_mtow, assembled.runway_mtow - assembled.empty }) });
    try summary.append(memory, .{ "tração no cruzeiro (N), C_m dela, Δi_h (°), profundor na corrida (°)", try text(memory, "{d:.2}, {d:.4}, {d:.2}, {d:.2}", .{ assembled.cruise_thrust, assembled.thrust_moment, assembled.incidence_change, assembled.hold }) });

    // o diagnóstico (`aircraft_stage` de results.py)
    var checks: std.ArrayList(simulation.Check) = .empty;
    const group = "montagem";
    if (assembled.battery_fits and assembled.payload_moved) {
        try checks.append(memory, .{ .status = .ok, .item = "CG no alvo pela bateria e pela carga paga", .value = try text(memory, "bateria em x = {d:.2} m, carga em x = {d:.2} m", .{ assembled.x_battery_used, assembled.x_payload }), .criterion = "dentro da fuselagem", .why = try text(memory, "a carga fora do CG; sem ela, margem estática de {d:.1} %", .{assembled.margin_empty}), .group = group });
    } else if (assembled.battery_fits) {
        try checks.append(memory, .{ .status = .ok, .item = "CG no alvo pela bateria", .value = try text(memory, "bateria em x = {d:.2} m", .{assembled.x_battery_used}), .criterion = "dentro da fuselagem", .group = group });
    } else try checks.append(memory, .{ .status = .atencao, .item = "CG no alvo pela bateria", .value = try text(memory, "precisa de {d:.2} kg de lastro de equilíbrio", .{assembled.ballast}), .criterion = "sem lastro", .why = try text(memory, "a bateria não alcança o ponto que põe o CG no alvo (ficaria em x = {d:.2} m)", .{assembled.x_battery}), .fix = "nariz mais longo/curto, motores noutro lugar ou outra margem", .group = group });
    if (@abs(assembled.incidence_change) > 0.05) try checks.append(memory, .{ .status = .info, .item = "EH trimada com a tração", .value = try text(memory, "Δi_h = {d:.2}° (C_m da tração {d:.3})", .{ assembled.incidence_change, assembled.thrust_moment }), .criterion = "—", .why = "o eixo do motor dá momento no cruzeiro; a incidência da EH já o compensa: voa com o profundor neutro", .group = group });
    if (assembled.hold > 0) try checks.append(memory, .{ .status = status(assembled.hold_ok, false), .item = "trim de decolagem (motor inclinado)", .value = try text(memory, "profundor {d:.1}° picando na corrida", .{assembled.hold}), .criterion = try text(memory, "≤ curso de picar {d}°", .{rule(project, "de_down")}), .why = "com o profundor neutro o nariz sobe e o avião sai do chão antes da velocidade de voo", .fix = if (assembled.hold_ok) "" else "menos inclinação, EH com menos momento cabrador ou curso de picar maior", .group = group, .source = "momentos no trem principal" });
    if (assembled.liftoff_speed > 0) {
        const speed = assembled.rotation_speed;
        const ok = speed <= assembled.liftoff_speed;
        try checks.append(memory, .{ .status = status(ok, speed <= 1.3 * assembled.liftoff_speed), .item = "rotação com a tração (trem principal)", .value = if (std.math.isFinite(speed)) try text(memory, "a partir de {d:.1} m/s", .{speed}) else "não roda", .criterion = try text(memory, "≤ V de sair do chão ({d:.1} m/s)", .{assembled.liftoff_speed}), .why = if (ok) "" else "a tração passa acima do apoio do trem e pica o nariz: a rotação fica para depois da velocidade de sair do chão", .fix = if (ok) "" else "EH invertida/maior, trem principal mais perto do CG, motor mais baixo ou inclinado", .group = group, .source = "momentos no trem principal" });
    }
    const close = @abs(assembled.mass - requested_mass) <= 0.1 * requested_mass;
    try checks.append(memory, .{ .status = status(close, true), .item = "massa montada × massa estimada", .value = try text(memory, "{d:.2} kg", .{assembled.mass}), .criterion = try text(memory, "{d} kg ± 10 %", .{requested_mass}), .why = if (close) "" else "a asa foi dimensionada para outra massa (o ponto de partida)", .fix = if (close) "" else "o Estudo e ponto de projeto acerta a massa sozinho; ou mude a massa estimada em Condições e restrições", .group = group });
    if (assembled.boom_hits_prop) try checks.append(memory, .{ .status = .falha, .item = "hélice propulsora × tubo de cauda", .value = "atravessa", .criterion = "livre", .why = "a hélice gira onde passa o tubo", .fix = "tratora, dois motores na asa, ou cauda sem tubo", .group = group });
    const values = [_]struct { key: []const u8, value: f64 }{
        .{ .key = "length", .value = assembled.length },                            .{ .key = "n_motor", .value = @floatFromInt(assembled.plane.propulsion.len) },
        .{ .key = "sm", .value = assembled.margin },                                .{ .key = "mass", .value = assembled.mass },
        .{ .key = "pv", .value = assembled.empty },                                 .{ .key = "cp", .value = assembled.payload },
        .{ .key = "ee", .value = assembled.payload / assembled.empty },             .{ .key = "S", .value = assembled.built.wing.area },
        .{ .key = "b", .value = assembled.built.wing.span },                        .{ .key = "AR", .value = assembled.built.wing.aspect_ratio },
        .{ .key = "V_S", .value = assembled.stall_speed },                          .{ .key = "s_to", .value = assembled.takeoff_run },
        .{ .key = "V_max", .value = assembled.max_speed },                          .{ .key = "RC", .value = assembled.climb_max },
        .{ .key = "TW", .value = assembled.thrust_weight },                         .{ .key = "mtow", .value = assembled.runway_mtow },
        .{ .key = "n_surf", .value = @floatFromInt(assembled.plane.surfaces.len) },
    };
    for (values) |pair| context.rememberValue(pair.key, pair.value);
    for ((try registry.constraintList(project)).items) |item| {
        const constraint = registry.readConstraint(item);
        if (!constraint.active) continue;
        const value = for (values) |pair| {
            if (std.mem.eql(u8, pair.key, constraint.key)) break pair.value;
        } else continue;
        const info = registry.quantity(constraint.key);
        const ok = constraint.holds(value);
        const fix = if (std.mem.eql(u8, constraint.key, "s_to")) (if (std.math.isFinite(assembled.runway_mtow)) try text(memory, "MTOW pela corrida restrita = {d:.2} kg", .{assembled.runway_mtow}) else "tração/área não bastam para essa massa") else info.fix;
        try checks.append(memory, .{ .status = if (ok) .ok else .falha, .item = try text(memory, "restrição: {s}", .{info.label}), .value = try text(memory, "{s} {s}", .{ try numberText(memory, value), info.unit }), .criterion = try text(memory, "{s} {s} {s}", .{ constraint.op, try numberText(memory, constraint.value), info.unit }), .why = if (ok) "" else "não cumpre a restrição ativa", .fix = if (ok) "" else fix, .group = "restrições", .source = "restrições (Condições e restrições…)" });
    }
    const spare = std.math.isFinite(assembled.max_speed) and assembled.max_speed >= 1.15 * cruise;
    try checks.append(memory, .{ .status = status(spare, true), .item = "folga de tração no cruzeiro", .value = try text(memory, "V máx. = {d:.1} m/s", .{assembled.max_speed}), .criterion = try text(memory, "≥ 1,15 × {d} m/s", .{cruise}), .why = if (spare) "" else "pouca tração sobrando em cruzeiro", .fix = if (spare) "" else "hélice/motor maior ou menos arrasto", .group = "desempenho" });
    const climbs = assembled.climb_max >= 1.0;
    try checks.append(memory, .{ .status = status(climbs, true), .item = "subida", .value = try text(memory, "{d:.2} m/s", .{assembled.climb_max}), .criterion = "≥ 1 m/s", .why = if (climbs) "" else "sobe devagar", .group = "desempenho" });
    try checks.append(memory, .{ .status = .info, .item = "método", .value = "pontos de desempenho", .criterion = "—", .why = "C_D0 das superfícies, fuselagem e tubo + C_Di da linha sustentadora; tração do equilíbrio motor + hélice com acelerador cheio; corrida até 1,1 V_S", .group = "desempenho" });

    // a tabela de massas
    var rows: std.ArrayList([]const []const u8) = .empty;
    for (assembled.mass_rows) |row| try rows.append(memory, try memory.dupe([]const u8, &.{ row[0], row[1], row[2], row[3], try text(memory, "{d:.1}", .{100 * (std.fmt.parseFloat(f64, row[2]) catch 0) / assembled.mass}) }));
    try rows.append(memory, try memory.dupe([]const u8, &.{ "PV", "peso vazio", try text(memory, "{d:.3}", .{assembled.empty}), "", try text(memory, "{d:.1}", .{100 * assembled.empty / assembled.mass}) }));
    try rows.append(memory, try memory.dupe([]const u8, &.{ "CP", "carga paga", try text(memory, "{d:.3}", .{assembled.payload}), "", try text(memory, "{d:.1}", .{100 * assembled.payload / assembled.mass}) }));
    try rows.append(memory, try memory.dupe([]const u8, &.{ "", "total", try text(memory, "{d:.3}", .{assembled.mass}), try text(memory, "{d:.3} (CG)", .{assembled.x_target}), "100" }));
    if (std.math.isFinite(assembled.runway_mtow)) try rows.append(memory, try memory.dupe([]const u8, &.{ "", "MTOW pela pista → CP possível = MTOW − PV", try text(memory, "{d:.3}", .{assembled.runway_mtow}), "", try text(memory, "CP {d:.2} kg", .{assembled.runway_mtow - assembled.empty}) }));
    const tables = try memory.dupe(simulation.Table, &.{.{ .title = "Distribuição de massa", .headers = &.{ "grupo", "item", "massa (kg)", "x (m)", "% do total" }, .rows = rows.items }});

    out.summary = summary.items;
    out.checks = checks.items;
    out.figures = figures;
    out.tables = tables;
    out.view = try viewOf(memory, assembled.plane);

    // a tabela dos motores (sem a tabela ainda: os motores do arranjo de antes, que viram a tabela na 1ª mudança)
    const listed_rows = motorRows(params);
    var motor_cells: std.ArrayList([]const simulation.Cell) = .empty;
    if (listed_rows) |found| {
        for (found) |row| if (row == .object) {
            const object = &row.object;
            try motor_cells.append(memory, try memory.dupe(simulation.Cell, &.{ .{ .text = store.text(object, "name", "motor") }, .{ .number = store.number(object, "x", 0) }, .{ .number = store.number(object, "y", 0) }, .{ .number = store.number(object, "height", 0) }, .{ .number = store.number(object, "tilt", 0) }, .{ .number = store.number(object, "sense", 1) }, .{ .text = store.text(object, "duty", "cruzeiro") }, .{ .text = store.text(object, "pair", pair_choices[0]) }, .{ .text = partsOf(params, object).motor }, .{ .text = partsOf(params, object).propeller }, .{ .text = partsOf(params, object).battery } }));
        };
    } else for (assembled.plane.propulsion) |unit| try motor_cells.append(memory, try memory.dupe(simulation.Cell, &.{ .{ .text = unit.name }, .{ .number = unit.x }, .{ .number = unit.y }, .{ .number = -unit.z }, .{ .number = unit.tilt }, .{ .number = unit.sense }, .{ .text = @tagName(unit.duty) }, .{ .text = pair_choices[0] }, .{ .text = partsOf(params, null).motor }, .{ .text = partsOf(params, null).propeller }, .{ .text = partsOf(params, null).battery } }));
    const motor_columns = try memory.dupe(simulation.Column, &.{
        .{ .key = "name", .label = "nome", .kind = .text },
        .{ .key = "x", .label = "x (m)", .help = "+ para a frente" },
        .{ .key = "y", .label = "y (m)", .help = "+ para a direita" },
        .{ .key = "height", .label = "altura (m)", .help = "+ para cima" },
        .{ .key = "tilt", .label = "inclinação (°)" },
        .{ .key = "sense", .label = "giro (±1)" },
        .{ .key = "duty", .label = "função", .kind = .choice, .choices = &duty_choices },
        .{ .key = "pair", .label = "par", .kind = .choice, .choices = &pair_choices, .help = "sim: um de cada lado (±y), girando ao contrário" },
        .{ .key = "motor", .label = "motor", .kind = .choice, .choices = motors },
        .{ .key = "propeller", .label = "hélice", .kind = .choice, .choices = propellers },
        .{ .key = "battery", .label = "bateria", .kind = .choice, .choices = batteries.items },
    });
    out.grids = try memory.dupe(simulation.Grid, &.{.{ .name = "motores", .title = "Motores", .columns = motor_columns, .rows = motor_cells.items, .buttons = &.{ .{ .operation = "add", .label = "+ motor" }, .{ .operation = "delete", .label = "− motor" } } }});
    if (out.view) |*scene| if (context.focus_motor) |index| {
        if (listed_rows) |found| scene.focus = motorFocus(assembled.plane.propulsion, found, index);
    };

    // voo parado: a tração estática dos motores de sustentação contra o peso
    var lift_thrust: f64 = 0;
    var lifting = false;
    const density = registry.rho(project);
    for (assembled.plane.propulsion) |unit| if (unit.duty != .cruzeiro) {
        lifting = true;
        lift_thrust += unitThrust(unit, 0, density, unitPowerLimit(assembled.plane));
    };
    if (lifting) {
        const weight = assembled.mass * gravity;
        const hovers = lift_thrust >= 1.2 * weight;
        try checks.append(memory, .{ .status = status(hovers, lift_thrust >= weight), .item = "voo parado", .value = try text(memory, "T/W = {d:.2}", .{lift_thrust / weight}), .criterion = "≥ 1,2", .group = "desempenho" });
        out.checks = checks.items;
    }
    return out;
}

fn viewOf(memory: std.mem.Allocator, plane: model.Aircraft) !?simulation.View {
    var diagnosis: model.Diag = .{};
    const pieces = aircraft_model.skeleton.build(memory, &plane, &diagnosis) catch return null;
    var meshes: std.ArrayList(simulation.Mesh) = .empty;
    for (pieces.pieces) |piece| try meshes.append(memory, .{ .kind = @tagName(piece.color), .vertices = piece.mesh.v, .faces = piece.mesh.f });
    return .{ .meshes = meshes.items, .cg = plane.design_cg };
}

test "motor sem a etapa aberta: o motor, a hélice e a bateria são os padrões da etapa, com a tabela da hélice" {
    // antes, sem a etapa Motores e montagem aberta, a hélice saía vazia (sem C_T e C_P) e a tração dava zero
    const empty: ObjectMap = .empty;
    const unit = unitOf(&catalog.builtin, &empty, "motor 1", 0, 0, 0, 1);
    try std.testing.expect(unit.propeller.J.len > 2);
    try std.testing.expectEqual(unit.propeller.J.len, unit.propeller.CT.len);
    try std.testing.expect(unitThrust(unit, 0, 1.225, 0) > 1);
}

test "tabela dos motores: um par vira dois motores espelhados de giro contrário, em qualquer lugar" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const parsed = try std.json.parseFromSliceLeaky(Value, memory,
        \\{"motors": [{"name": "frente", "x": 0.4, "y": 0, "height": 0.05, "tilt": 2, "sense": 1, "duty": "cruzeiro", "pair": "não"},
        \\            {"name": "vtol", "x": 0.1, "y": 0.5, "height": 0, "sense": 1, "duty": "sustentação", "pair": "sim"}]}
    , .{});
    const units = (try listedUnits(memory, &catalog.builtin, &parsed.object)).?;
    try std.testing.expectEqual(3, units.len);
    try std.testing.expectEqual(-0.05, units[0].z); // altura + para cima, z do avião para baixo
    try std.testing.expectEqual(2, units[0].tilt);
    try std.testing.expectEqualStrings("vtol esq", units[1].name);
    try std.testing.expectEqual(-0.5, units[1].y);
    try std.testing.expectEqual(0.5, units[2].y);
    try std.testing.expectEqual(-units[1].sense, units[2].sense);
    try std.testing.expectEqual(model.MotorDuty.@"sustentação", units[2].duty);
    try std.testing.expectEqual(1, (try cruiseUnits(memory, units)).len);
    // sem a tabela: o arranjo de antes, igual
    const empty: ObjectMap = .empty;
    try std.testing.expect((try listedUnits(memory, &catalog.builtin, &empty)) == null);
}
