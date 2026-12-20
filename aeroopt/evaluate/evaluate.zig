//! Um candidato do aeroopt avaliado em Zig (o `SurfaceSizing.point` do Python, sem a geometria e a estabilidade
//! ainda): os valores vão para os rascunhos de uma cópia do projeto da sprint, a asa e o conjunto dos rascunhos são
//! guardados nessa cópia, e o ponto de projeto acoplado da etapa Motores (`study.designPoint`) dá o MTOW na pista,
//! o peso vazio e a bateria; `study.feasibility` diz o que não fecha. Cada candidato tem a própria memória, então a
//! função é pura: o mesmo candidato dá o mesmo resultado em qualquer máquina (o que a sala P2P vai precisar).
const std = @import("std");
const design = @import("design");
const catalog = @import("aircraft_model").catalog;
const inputs = @import("../problem/inputs.zig");
const aircraft_values = @import("aircraft_values.zig");
const geometry_check = @import("geometry_check.zig");
const core = @import("aerosim");
const aircraft_model = @import("aircraft_model");
const manager = @import("analysis");

const store = design.store;
const stages = design.stages;
const Value = std.json.Value;

/// um valor de uma variável do candidato
pub const Assignment = struct { key: []const u8, value: Value };

/// o resultado de um candidato
pub const Point = struct {
    mtow: f64 = std.math.nan(f64), // a massa máxima de decolagem na pista (kg)
    ok: bool = false, // fecha: converge, decola e cumpre as restrições
    why: []const u8 = "", // o que não fecha ("; " entre os motivos)
    empty: f64 = std.math.nan(f64), // o peso vazio (kg)
    battery: f64 = 0, // a massa das baterias (kg)
    span: f64 = std.math.nan(f64), // a envergadura (m)
    violation: f64 = 0, // 0 quando fecha; senão quanto viola (um por motivo)
    takeoff_run: f64 = std.math.nan(f64), // a corrida de decolagem com o MTOW (m)
    lapes: bool = false, // leva a carga LAPES
    liquid: bool = false, // leva a carga líquida
    surfaces: f64 = std.math.nan(f64), // as superfícies sustentadoras (asas, mais uma se há EH ou cauda em V)
};

pub const Error = error{ UnknownInput, NotProject, OutOfMemory };

/// escreve os valores do candidato nos rascunhos do projeto
pub fn assign(project: *store.Project, values: []const Assignment) Error!void {
    for (values) |item| {
        const input = inputs.find(item.key) orelse return error.UnknownInput;
        const dot = std.mem.indexOfScalar(u8, input.path, '.') orelse return error.UnknownInput;
        const section = project.section(input.path[0..dot]);
        const field = input.path[dot + 1 ..];
        const value: Value = switch (input.kind) {
            .continuous => .{ .float = numberOf(item.value) },
            .integer => .{ .integer = @intFromFloat(@round(numberOf(item.value))) },
            .list => if (input.source == .yes_no) .{ .bool = item.value == .bool and item.value.bool or item.value == .string and std.mem.eql(u8, item.value.string, "sim") } else .{ .string = try project.memory().dupe(u8, if (item.value == .string) item.value.string else "") },
        };
        try section.put(project.memory(), try project.memory().dupe(u8, field), value);
    }
    try applyCategory(project);
}

/// a categoria escolhida (`wing_draft.categoria`) vira a tabela de asas de Projetar: o monoplano é a asa do
/// rascunho sozinha, o biplano duas iguais uma acima da outra (o vão é uma fração da envergadura), o tandem duas
/// iguais uma atrás da outra e a asa voadora uma asa sem cauda. Sem categoria fica a tabela do projeto
pub fn applyCategory(project: *store.Project) Error!void {
    const wing = project.section("wing_draft");
    const category = store.text(wing, "categoria", "");
    if (category.len == 0) return;
    const memory = project.memory();
    if (store.text(wing, "name", "").len == 0) try wing.put(memory, "name", .{ .string = "asa 1" });
    const name = store.text(wing, "name", "asa 1");
    const span = store.number(wing, "span", 1.5);
    var rows = std.json.Array.init(memory);
    try rows.append(try layoutRow(memory, name, 0, 0));
    if (std.mem.eql(u8, category, "biplano")) try rows.append(try layoutRow(memory, name, 0, store.number(wing, "vao", 0.2) * span));
    if (std.mem.eql(u8, category, "tandem")) try rows.append(try layoutRow(memory, name, store.number(wing, "distancia_tandem", 0.6) * span, 0));
    try project.root.object.put(memory, "wing_layout", .{ .array = rows });
    const tail = project.section("tail_draft");
    try tail.put(memory, "config", .{ .string = "a tabela de Projetar" });
    if (std.mem.eql(u8, category, "asa voadora")) try tail.put(memory, "layout", .{ .string = "sem cauda" });
}

fn layoutRow(memory: std.mem.Allocator, name: []const u8, dx: f64, dz: f64) !Value {
    var row: std.json.ObjectMap = .empty;
    try row.put(memory, "wing", .{ .string = name });
    try row.put(memory, "dx", .{ .float = dx });
    try row.put(memory, "dy", .{ .float = 0 });
    try row.put(memory, "dz", .{ .float = dz });
    try row.put(memory, "di", .{ .float = 0 });
    try row.put(memory, "join", .{ .bool = false });
    return .{ .object = row };
}

fn numberOf(value: Value) f64 {
    return switch (value) {
        .float => |x| x,
        .integer => |x| @floatFromInt(x),
        .number_string => |digits| std.fmt.parseFloat(f64, digits) catch std.math.nan(f64),
        else => std.math.nan(f64),
    };
}

/// um candidato montado e guardado (para ver o avião: o 3D e as análises do melhor); `deinit` libera
pub const Designed = struct {
    project: store.Project,
    plane: ?*const design.power.Assembled = null, // nulo: o avião não se montou
    result: Point = .{},

    /// libera o projeto e o avião
    pub fn deinit(designed: *Designed) void {
        designed.project.deinit();
    }
};

/// monta um candidato sobre uma cópia de `base` e guarda o avião montado (a memória fica em `Designed`)
pub fn assemble(items: *const catalog.Catalog, gpa: std.mem.Allocator, io: std.Io, base: Value, values: []const Assignment) !Designed {
    var designed: Designed = .{ .project = try store.empty(gpa, "") };
    errdefer designed.project.deinit();
    designed.project.root = try stages.clone(designed.project.memory(), base);
    if (designed.project.root != .object) return error.NotProject;
    try designed.project.reserve();
    try assign(&designed.project, values);
    var context: stages.Context = .{ .project = designed.project, .io = io, .named = false, .catalog = items };
    const scratch = designed.project.memory();
    // a asa e o conjunto dos rascunhos viram os guardados que a montagem lê (o `candidate` do Python)
    _ = try stages.find("asa").?.apply(&context, scratch, .{ .do = "keep" });
    _ = try stages.find("empenagem").?.apply(&context, scratch, .{ .do = "keep" });
    const power = context.project.section("power_draft");
    const found = try design.study.designPoint(&context, scratch, power) orelse {
        designed.project = context.project;
        designed.result = .{ .why = "o avião não se monta", .violation = 1 };
        return designed;
    };
    const assembled = found.assembled;
    const set_params = design.power.chosenSet(&context.project, power) orelse {
        designed.project = context.project;
        designed.result = .{ .why = "sem conjunto", .violation = 1 };
        return designed;
    };
    const why = try design.study.feasibility(&context, scratch, assembled, found.converged, set_params);
    var battery: f64 = 0;
    for (assembled.plane.propulsion) |unit| battery += unit.battery.mass;
    var wings: f64 = 0;
    var tail: f64 = 0;
    for (assembled.plane.surfaces) |surface| {
        if (std.mem.eql(u8, surface.role, "wing")) wings += 1;
        if (std.mem.eql(u8, surface.role, "htail")) tail = 1;
    }
    var reasons: f64 = 0;
    if (why.len > 0) reasons = @floatFromInt(1 + std.mem.count(u8, why, "; "));
    designed.result = .{
        .mtow = assembled.runway_mtow,
        .ok = why.len == 0,
        .why = why,
        .empty = assembled.empty,
        .battery = battery,
        .span = assembled.built.wing.span,
        .violation = reasons,
        .takeoff_run = assembled.takeoff_run,
        .lapes = store.flag(power, "lapes", false),
        .liquid = store.flag(power, "liquid", false),
        .surfaces = wings + tail,
    };
    designed.project = context.project;
    designed.plane = assembled;
    return designed;
}

/// as conferências a mais de cada ponto (o menu Restrições e o fluxo): nulo/falso = não confere
pub const Checks = struct {
    stability_level: ?u8 = null, // o pior nível da MIL-F-8785C aceito em qualquer modo
    takeoff_6dof: bool = false, // o MTOW também tem de decolar no voo simulado (6GDL), com o profundor otimizado
    takeoff_steps: usize = 5, // passos da bisseção da massa quando o MTOW da pista não decola no 6GDL
    takeoff_simple: ?SimpleTakeoff = null, // a decolagem simplificada: o profundor num ponto fixo, uma simulação por massa
    geometry: ?geometry_check.Settings = null, // as peças cabem: hélice, carga, uma peça só, chão parado e girado
    limits: []const Limit = &.{}, // as restrições sobre qualquer número do avião (as do catálogo único)
};

/// uma restrição sobre um número do avião montado (um caminho do catálogo único): `value` com a comparação
pub const Limit = struct {
    path: []const u8,
    comparison: enum { at_most, at_least, equal } = .at_most,
    value: f64,
    tolerance: f64 = 0.02, // "=": a diferença relativa aceita
    label: []const u8 = "", // o nome para o motivo (vazio: o caminho)

    /// o quanto `found` passa do limite, relativo ao limite (0: cumpre)
    pub fn excess(limit: Limit, found: f64) f64 {
        if (std.math.isNan(found)) return 0; // o avião não tem esse número: não há o que conferir
        const scale = @max(@abs(limit.value), 1e-9);
        return switch (limit.comparison) {
            .at_most => @max(found - limit.value, 0) / scale,
            .at_least => @max(limit.value - found, 0) / scale,
            .equal => @max(@abs(found - limit.value) / scale - limit.tolerance, 0),
        };
    }

    /// o sinal para o motivo
    pub fn symbol(limit: Limit) []const u8 {
        return switch (limit.comparison) {
            .at_most => "≤",
            .at_least => "≥",
            .equal => "=",
        };
    }
};

/// avalia um candidato sobre uma cópia de `base` (a raiz do projeto, que não muda); `memory` guarda o resultado.
/// `path_values[k]` recebe o número do avião montado no caminho `paths[k]` (NaN se não montou ou não existe)
pub fn point(items: *const catalog.Catalog, gpa: std.mem.Allocator, io: std.Io, base: Value, values: []const Assignment, memory: std.mem.Allocator, paths: []const []const u8, path_values: []f64) !Point {
    return pointWith(items, gpa, io, base, values, memory, paths, path_values, .{});
}

/// `point` com as conferências de `checks` (só num avião que fecha no resto: é a parte cara)
pub fn pointWith(items: *const catalog.Catalog, gpa: std.mem.Allocator, io: std.Io, base: Value, values: []const Assignment, memory: std.mem.Allocator, paths: []const []const u8, path_values: []f64, checks: Checks) !Point {
    @memset(path_values, std.math.nan(f64));
    var designed = try assemble(items, gpa, io, base, values);
    defer designed.deinit();
    if (designed.plane) |plane| for (paths, path_values) |path, *out| {
        out.* = aircraft_values.lookup(plane, path) orelse std.math.nan(f64);
    };
    var result = designed.result;
    var why: std.ArrayList(u8) = .empty;
    try why.appendSlice(memory, result.why);
    if (designed.plane) |plane| if (result.ok) {
        if (checks.geometry) |settings| {
            const outcome = geometry_check.check(&plane.plane, settings);
            if (outcome.problems > 0) {
                result.ok = false;
                result.violation += @floatFromInt(outcome.problems);
                if (why.items.len > 0) try why.appendSlice(memory, "; ");
                try why.print(memory, "geometria: {s}", .{outcome.why()});
            }
        }
        // as restrições do catálogo: baratas, antes da estabilidade e do 6GDL
        for (checks.limits) |limit| {
            const found = aircraft_values.lookup(plane, limit.path) orelse continue;
            const over = limit.excess(found);
            if (over <= 0) continue;
            result.ok = false;
            result.violation += over;
            if (why.items.len > 0) try why.appendSlice(memory, "; ");
            try why.print(memory, "{s} {s} {d:.3} ({d:.3})", .{ if (limit.label.len > 0) limit.label else limit.path, limit.symbol(), limit.value, found });
        }
        if (checks.stability_level) |level| if (result.ok) {
            var terms: Terms = .{ .memory = memory, .why = &why };
            try stabilityTerms(&terms, &plane.plane, cruiseSpeed(&designed.project), level);
            if (terms.total > 0) {
                result.ok = false;
                result.violation += terms.total;
            }
        };
        if (checks.takeoff_6dof and result.ok) {
            // o MTOW passa a ser o que decola no 6GDL (no máximo o da pista)
            // o acionamento como variável do problema (fração da pista, como o AtivaProfundor do MDO da equipe)
            var chosen = checks.takeoff_simple;
            if (chosen) |*simple| {
                const fraction = store.number(designed.project.section("power_draft"), "acionamento", 0);
                if (fraction > 0) simple.trigger = fraction * plane.plane.airfield.x_warning;
                const degrees = store.number(designed.project.section("power_draft"), "deflexao_decolagem", 0);
                if (degrees > 0) simple.deflection = degrees;
            }
            const mass = if (chosen) |simple| simpleMtow(&plane.plane, result.empty, result.mtow, simple) else try sixDofMtow(&plane.plane, result.empty, result.mtow, checks.takeoff_steps);
            if (std.math.isNan(mass)) {
                result.ok = false;
                result.violation += 1;
                if (why.items.len > 0) try why.appendSlice(memory, "; ");
                try why.appendSlice(memory, "não decola no 6GDL");
            } else {
                result.mtow = mass;
                // o MTOW do 6GDL é a massa que passa a altura do obstáculo dentro do x_warning: essa é a corrida que
                // vale na nota (a corrida da conta da pista era de outro MTOW e reprovava avião que decola)
                result.takeoff_run = plane.plane.airfield.x_warning;
            }
        }
    };
    result.why = why.items;
    return result;
}

/// decola no 6GDL com a massa `mass`? O piloto é calibrado nessa massa e o acionamento do profundor é o primeiro
/// que passa na pista do avião (x_warning, z_warning), como a busca do MTOW da aba Missão
fn takesOff(plane: *const aircraft_model.aircraft.Aircraft, mass: f64) bool {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    var diagnosis: aircraft_model.aircraft.Diag = .{};
    const calibrated = memory.create(core.runner.Instance) catch return false;
    calibrated.* = .{};
    aircraft_model.params.fill(plane, &calibrated.p, &diagnosis) catch return false;
    setMass(&calibrated.p, mass);
    core.runner.configure(calibrated) catch return false;
    _ = aircraft_model.params.calibrate(plane, calibrated, &diagnosis) catch return false;
    const takeoff_opt = manager.takeoff_opt;
    var takeoffs = takeoff_opt.Takeoffs.init(memory, plane, calibrated.p.ap, plane.airfield.x_warning, plane.airfield.z_warning, 0.01, &diagnosis) catch return false;
    setMass(&takeoffs.instance.p, mass);
    core.runner.configure(takeoffs.instance) catch return false;
    takeoffs.takeoff = takeoffs.instance.p.takeoff;
    // a busca rápida (a mesma da bisseção do MTOW na Missão), sem a busca por coordenadas quando nada passa: dentro
    // de cada avião da otimização, cada decolagem simulada conta
    takeoffs.settings.coordinate_rounds = 0;
    const outcome = takeoff_opt.feasible(&takeoffs, .grid, 0) catch return false;
    return outcome.best.ok;
}

/// onde o profundor é acionado quando não se diz (fração do x_warning): na pista de 8 m da Micro, o avião de partida
/// decola com 1,85 kg acionando a 0,5 m, 1,67 kg a 2 m e não decola acionando a 3 m ou depois
const default_trigger_fraction = 0.1;

/// a decolagem simplificada: o profundor é acionado sempre no mesmo ponto da pista, com a deflexão máxima de cabrar
pub const SimpleTakeoff = struct {
    trigger: f64 = 0, // onde o profundor é acionado (m); 0 = a 10 % do x_warning
    iterations: usize = 20, // passos da bisseção da massa
    deflection: f64 = 10, // o profundor vai para esta deflexão cabrando (graus) no acionamento e fica lá
};

/// o MTOW pela decolagem simplificada: a maior massa cuja corrida até passar a altura do obstáculo (z_warning) cabe
/// no x_warning, por bisseção entre o peso vazio e o dobro do MTOW da pista. O piloto é calibrado uma vez, no MTOW da
/// pista, e cada massa é uma simulação só. Como no MDO da equipe: o profundor vai para `deflection` no acionamento
/// e a decolagem passa quando o avião cruza a altura do obstáculo dentro da pista, sem olhar o voo depois. NaN se
/// nem vazio decola
fn simpleMtow(plane: *const aircraft_model.aircraft.Aircraft, empty: f64, runway_mtow: f64, simple: SimpleTakeoff) f64 {
    if (!(runway_mtow > 0) or !(empty > 0)) return std.math.nan(f64);
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    var diagnosis: aircraft_model.aircraft.Diag = .{};
    const calibrated = memory.create(core.runner.Instance) catch return std.math.nan(f64);
    calibrated.* = .{};
    aircraft_model.params.fill(plane, &calibrated.p, &diagnosis) catch return std.math.nan(f64);
    setMass(&calibrated.p, runway_mtow);
    core.runner.configure(calibrated) catch return std.math.nan(f64);
    _ = aircraft_model.params.calibrate(plane, calibrated, &diagnosis) catch return std.math.nan(f64);
    const takeoff_opt = manager.takeoff_opt;
    var takeoffs = takeoff_opt.Takeoffs.init(memory, plane, calibrated.p.ap, plane.airfield.x_warning, plane.airfield.z_warning, 0.01, &diagnosis) catch return std.math.nan(f64);
    takeoffs.settings.flight_after = false;
    const deflection = -@min(@abs(simple.deflection), takeoffs.deflection_max);
    const trigger: ?f64 = if (takeoffs.control == null) null else if (simple.trigger > 0) simple.trigger else default_trigger_fraction * plane.airfield.x_warning;
    const base = takeoffs.instance.p;
    const Flyer = struct {
        fn passes(flyer: *takeoff_opt.Takeoffs, start: core.types.Params, at: ?f64, deflection_up: f64, mass: f64) bool {
            flyer.instance.p = start;
            setMass(&flyer.instance.p, mass);
            core.runner.configure(flyer.instance) catch return false;
            flyer.takeoff = flyer.instance.p.takeoff;
            const result = flyer.evaluate(at, deflection_up, null) catch return false;
            return result.ok;
        }
    };
    if (!Flyer.passes(&takeoffs, base, trigger, deflection, empty)) return std.math.nan(f64);
    var bisection: core.optim.scalar.Bisection = .{ .low = empty, .high = @max(2 * runway_mtow, empty + 1) };
    // o MTOW da pista é só um palpite: enquanto a ponta de cima ainda decola, ela sobe (antes a busca parava nela)
    while (bisection.high < mtow_ceiling and Flyer.passes(&takeoffs, base, trigger, deflection, bisection.high)) {
        bisection.low = bisection.high;
        bisection.high = @min(growth * bisection.high, mtow_ceiling);
    }
    for (0..simple.iterations) |_| {
        const middle = bisection.middle();
        bisection.move(middle, if (Flyer.passes(&takeoffs, base, trigger, deflection, middle)) .raise else .lower);
    }
    return bisection.low;
}

/// leva a massa do avião a `mass` pela massa seca, no mesmo CG (para mais ou para menos, ao contrário da carga da
/// aba Missão, que só soma)
fn setMass(params: *core.types.Params, mass: f64) void {
    const scratch = std.heap.page_allocator.create(core.runner.Instance) catch return;
    defer std.heap.page_allocator.destroy(scratch);
    scratch.* = .{ .p = params.* };
    const now = core.trim.Ctx.init(params, &scratch.r.f);
    params.m_dry = @max(params.m_dry + mass - now.m, 0.05);
}

/// a maior massa que a busca do MTOW no 6GDL tenta (kg) e quanto a ponta de cima cresce enquanto ainda decola
const mtow_ceiling: f64 = 60;
const growth: f64 = 1.5;

/// o MTOW no 6GDL: a ponta de cima parte do MTOW da pista e sobe enquanto decola; depois, a bisseção (`steps` passos); NaN se
/// nem vazio decola
fn sixDofMtow(plane: *const aircraft_model.aircraft.Aircraft, empty: f64, runway_mtow: f64, steps: usize) !f64 {
    if (!(runway_mtow > 0)) return std.math.nan(f64);
    if (!takesOff(plane, empty)) return std.math.nan(f64);
    var bisection: core.optim.scalar.Bisection = .{ .low = empty, .high = @max(runway_mtow, empty + 1) };
    // o MTOW da pista é só um palpite: enquanto a ponta de cima ainda decola, ela sobe (antes ele era o teto)
    while (bisection.high < mtow_ceiling and takesOff(plane, bisection.high)) {
        bisection.low = bisection.high;
        bisection.high = @min(growth * bisection.high, mtow_ceiling);
    }
    for (0..steps) |_| {
        const middle = bisection.middle();
        bisection.move(middle, if (takesOff(plane, middle)) .raise else .lower);
    }
    return bisection.low;
}

/// a velocidade de cruzeiro dos requisitos do projeto (m/s)
fn cruiseSpeed(project: *store.Project) f64 {
    return design.registry.fieldNumber(project.section("requirements"), &design.registry.requirement_fields, "V_cruise");
}

/// os termos de violação, somados em escalas parecidas (cada um vale 1 na fronteira de "bem fora"), com o motivo
const Terms = struct {
    memory: std.mem.Allocator,
    why: *std.ArrayList(u8),
    total: f64 = 0,

    fn add(terms: *Terms, value: f64, comptime format: []const u8, arguments: anytype) !void {
        terms.total += value;
        if (terms.why.items.len > 0) try terms.why.appendSlice(terms.memory, "; ");
        try terms.why.print(terms.memory, format, arguments);
    }
};

/// a estabilidade dinâmica: os modos do modelo linear do núcleo na velocidade `airspeed` contra a MIL-F-8785C
/// (classe I, categoria B), cada modo pior que `level` é um termo (os níveis que passou)
fn stabilityTerms(terms: *Terms, plane: *const aircraft_model.aircraft.Aircraft, airspeed: f64, level: u8) !void {
    const instance = try std.heap.page_allocator.create(core.runner.Instance);
    defer std.heap.page_allocator.destroy(instance);
    instance.* = .{};
    var diagnosis: aircraft_model.aircraft.Diag = .{};
    // como a aba Estabilidade (`modesAt`): os parâmetros e a configuração do núcleo, sem a calibração do piloto
    aircraft_model.params.fill(plane, &instance.p, &diagnosis) catch return terms.add(1, "estabilidade: o avião não entra no modelo de voo ({s})", .{diagnosis.text()});
    core.runner.configure(instance) catch return terms.add(1, "estabilidade: o núcleo recusou o avião", .{});
    const linear_model = core.linear.linearize(&instance.p, &instance.r.f, airspeed);
    if (linear_model.ok == 0) return terms.add(1, "estabilidade: o avião não trima a {d:.1} m/s", .{airspeed});
    const found = core.flight_modes.classify(&linear_model.A) orelse return terms.add(1, "estabilidade: os modos do modelo linear não fecham", .{});
    var rows: [5]core.flight_modes.Row = undefined;
    const criteria = core.flight_modes.mil8785c(.I, .B);
    for (core.flight_modes.evaluate(&found, &criteria, &rows)) |row| {
        const got = row.level orelse continue;
        if (got > level) try terms.add(@floatFromInt(got - level), "estabilidade: {s} no nível {d} (aceito até {d})", .{ modeName(row.check), got, level });
    }
}

fn modeName(check: core.flight_modes.Check) []const u8 {
    return switch (check) {
        .short_period => "período curto",
        .phugoid => "fugoide",
        .dutch_roll => "dutch roll",
        .roll_time_constant => "rolamento",
        .spiral => "espiral",
        .roll => "rolagem",
    };
}

/// o que a etapa Voa vê: o avião na massa de projeto (sem procurar o MTOW, mais barato que um ponto de projeto)
/// trima, roda na pista, equilibra sem lastro e tem a margem; `violation` 0 = voa
pub const Flight = struct {
    violation: f64 = 1,
    why: []const u8 = "",
};

/// a etapa Voa de um candidato: monta o avião na massa dos requisitos e soma o que ele viola para voar (as escalas
/// de `violation_terms` do Python antigo: rotação 1, trim de picar 1, EH no estol pela distância à faixa, lastro a
/// cada 50 g, margem a cada 5 %), mais a estabilidade com `checks.stability_level`
pub fn flight(items: *const catalog.Catalog, gpa: std.mem.Allocator, io: std.Io, base: Value, values: []const Assignment, memory: std.mem.Allocator, checks: Checks) !Flight {
    var project = try store.empty(gpa, "");
    errdefer project.deinit();
    project.root = try stages.clone(project.memory(), base);
    if (project.root != .object) return error.NotProject;
    try project.reserve();
    try assign(&project, values);
    var context: stages.Context = .{ .project = project, .io = io, .named = false, .catalog = items };
    defer context.project.deinit();
    const scratch = context.project.memory();
    _ = try stages.find("asa").?.apply(&context, scratch, .{ .do = "keep" });
    _ = try stages.find("empenagem").?.apply(&context, scratch, .{ .do = "keep" });
    const power = context.project.section("power_draft");
    var why: std.ArrayList(u8) = .empty;
    var terms: Terms = .{ .memory = memory, .why = &why };
    const assembled = try design.power.assemble(&context, scratch, power) orelse {
        try terms.add(1, "o avião não se monta", .{});
        return .{ .violation = terms.total, .why = why.items };
    };
    const set_params = design.power.chosenSet(&context.project, power) orelse {
        try terms.add(1, "sem conjunto", .{});
        return .{ .violation = terms.total, .why = why.items };
    };
    if (assembled.liftoff_speed > 0 and !std.math.isFinite(assembled.rotation_speed)) try terms.add(1, "o profundor não consegue rodar o avião", .{});
    if (!assembled.hold_ok) try terms.add(1, "trim de decolagem passa do curso de picar", .{});
    const result = assembled.built.result;
    if (result.statics != null) {
        const low = result.tail_lift_low;
        const high = result.tail_lift_high;
        const needed = result.tail_lift_needed;
        if (!(low <= needed and needed <= high)) try terms.add(@min(@abs(needed - low), @abs(needed - high)) / @max(high - low, 0.1), "EH estola no C_L,max", .{});
    }
    const margin_min = store.number(set_params, "sm_min", 5);
    if (assembled.margin < margin_min) try terms.add((margin_min - assembled.margin) / 5, "margem estática {d:.1} % < {d} %", .{ assembled.margin, margin_min });
    if (assembled.payload_moved and assembled.margin_empty < margin_min) try terms.add((margin_min - assembled.margin_empty) / 5, "sem a carga paga a margem estática cai para {d:.1} %", .{assembled.margin_empty});
    if (terms.total == 0) if (checks.stability_level) |level| try stabilityTerms(&terms, &assembled.plane, cruiseSpeed(&context.project), level);
    return .{ .violation = terms.total, .why = why.items };
}

test "um candidato do projeto de exemplo" {
    const io = std.testing.io;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var project = store.open(std.heap.page_allocator, io, "../data/sprint/projeto_s1223.json") catch return error.SkipZigTest;
    defer project.deinit();
    const values = [_]Assignment{ .{ .key = "wing.span", .value = .{ .float = 2.0 } }, .{ .key = "wing.area", .value = .{ .float = 0.6 } } };
    const result = try point(&catalog.builtin, std.heap.page_allocator, io, project.root, &values, arena.allocator(), &.{}, &.{});
    // o projeto de exemplo com b = 2 m e S = 0,6 m²: MTOW 7,4156 kg, vazio 3,4553 kg, duas baterias de 0,4 kg;
    // não fecha porque a restrição de estol do projeto (≤ 11 m/s) pede mais área
    try std.testing.expectApproxEqAbs(@as(f64, 7.4156), result.mtow, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f64, 3.4553), result.empty, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f64, 0.8), result.battery, 1e-9);
    try std.testing.expect(!result.ok and std.mem.indexOf(u8, result.why, "velocidade de estol") != null);
    try std.testing.expectApproxEqAbs(@as(f64, 2.0), result.span, 1e-9);
}

test "um projeto em branco também monta um avião (o regulamento acabou de sair, ainda sem avião de partida)" {
    const io = std.testing.io;
    var blank = try store.empty(std.heap.page_allocator, "");
    defer blank.deinit();
    var designed = try assemble(&catalog.builtin, std.heap.page_allocator, io, blank.root, &.{});
    defer designed.deinit();
    try std.testing.expect(designed.plane != null);
    try std.testing.expect(designed.result.mtow > 0);
}

test "a categoria monta o avião: biplano e tandem com duas asas, asa voadora sem cauda" {
    const io = std.testing.io;
    var project = store.open(std.heap.page_allocator, io, "../data/sprint/projeto_s1223.json") catch return error.SkipZigTest;
    defer project.deinit();
    const kinds = [_][]const u8{ "monoplano", "biplano", "tandem", "asa voadora" };
    const wings_expected = [_]usize{ 1, 2, 2, 1 };
    for (kinds, wings_expected) |kind, expected| {
        const values = [_]Assignment{ .{ .key = "wing.category", .value = .{ .string = kind } }, .{ .key = "wing.span", .value = .{ .float = 2.0 } }, .{ .key = "wing.area", .value = .{ .float = 0.6 } } };
        var designed = try assemble(&catalog.builtin, std.heap.page_allocator, io, project.root, &values);
        defer designed.deinit();
        const plane = designed.plane orelse return error.TestUnexpectedResult;
        var wings: usize = 0;
        var tails: usize = 0;
        for (plane.plane.surfaces) |surface| {
            if (std.mem.eql(u8, surface.role, "wing")) wings += 1 else tails += 1;
        }
        std.testing.expectEqual(expected, wings) catch |failure| {
            std.debug.print("{s}: {d} asas\n", .{ kind, wings });
            return failure;
        };
        if (std.mem.eql(u8, kind, "asa voadora")) try std.testing.expectEqual(@as(usize, 0), tails) else try std.testing.expect(tails > 0);
    }
}

test "a etapa Voa confere o avião na massa de projeto, com e sem a estabilidade" {
    const io = std.testing.io;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var project = store.open(std.heap.page_allocator, io, "../data/sprint/projeto_s1223.json") catch return error.SkipZigTest;
    defer project.deinit();
    const values = [_]Assignment{ .{ .key = "wing.span", .value = .{ .float = 2.0 } }, .{ .key = "wing.area", .value = .{ .float = 0.6 } } };
    const plain = try flight(&catalog.builtin, std.heap.page_allocator, io, project.root, &values, arena.allocator(), .{});
    const strict = try flight(&catalog.builtin, std.heap.page_allocator, io, project.root, &values, arena.allocator(), .{ .stability_level = 1 });
    // voa na massa de projeto; no nível 1 da MIL-F-8785C o rolamento fica no 3 e a espiral no 4: 2 + 3 níveis a mais
    try std.testing.expectEqual(@as(f64, 0), plain.violation);
    try std.testing.expectEqual(@as(f64, 5), strict.violation);
    try std.testing.expect(std.mem.indexOf(u8, strict.why, "espiral no nível 4") != null);
}

test "a decolagem no 6GDL do avião montado" {
    const io = std.testing.io;
    var project = store.open(std.heap.page_allocator, io, "../data/sprint/projeto_s1223.json") catch return error.SkipZigTest;
    defer project.deinit();
    const values = [_]Assignment{ .{ .key = "wing.span", .value = .{ .float = 2.2 } }, .{ .key = "wing.area", .value = .{ .float = 0.8 } } };
    var designed = try assemble(&catalog.builtin, std.heap.page_allocator, io, project.root, &values);
    defer designed.deinit();
    const plane = designed.plane.?;
    // vazio (3,78 kg) decola no voo simulado; com o MTOW da pista (8,61 kg) não (a conta é longa: fica fora do teste)
    try std.testing.expect(takesOff(&plane.plane, designed.result.empty));
}
