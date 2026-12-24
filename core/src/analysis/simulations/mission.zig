//! Missão em Zig (o par de `mission.py`): o voo simulado (6GDL) por etapa, a corrida no chão, cada perna do percurso
//! e a rolagem. São quatro modos. "missão": a decolagem otimizada para a pista (x_warning e z_warning) e depois o
//! resto, etapa por etapa; uma curva sem raio procura o menor que o avião faz, e cada etapa salva um checkpoint no
//! começo dela, para parar no fim de qualquer etapa, mudar o percurso dali para frente e continuar. "decolagem": para
//! cada x_CG da faixa do avião (do limite da frente ao de trás, a do Avião montado), a bisseção na massa acha a maior
//! que decola com x_warning e z_warning (o MTOW daquele x_CG), com os coeficientes em cada x_CG (a tabela e o VLM); o maior MTOW fica guardado para os outros modos e a decolagem dele é mostrada de perto. "curvas: raio
//! mínimo": para cada V, o menor raio em curva nivelada.
const std = @import("std");
const core = @import("aerosim");
const aircraft_model = @import("aircraft_model");
const simulation = @import("contract");
const runner = @import("../runner.zig");
const takeoff_opt = @import("../takeoff_opt.zig");
const analysis = @import("../analysis.zig");
const flightplots = @import("../flightplots.zig");
const center_tables = @import("center_tables.zig");
const stability = @import("stability.zig");

const types = core.types;
const params_mod = aircraft_model.params;
const model = aircraft_model.aircraft;
const Aircraft = model.Aircraft;
const Leg = model.Leg;
const deg = 180.0 / std.math.pi;
const rad = std.math.pi / 180.0;
const g0 = core.constants.gravity;

/// a análise, com a interface de `simulation.check`
pub const Mission = struct {
    pub const name: []const u8 = "mission";
    pub const title: [:0]const u8 = "Missão";
    pub const area: []const u8 = "Desempenho";
    pub const description: []const u8 = "Voo simulado (6GDL) por etapa. A decolagem é otimizada para a pista (x_warning: " ++
        "comprimento, z_warning: altura que conta como decolado) e o resto do voo continua dali, etapa por etapa.";
    pub const State = RunState;
    pub const specs = writeFields;
    pub const edit = editGrid;
    pub const start = startRun;
    pub const advance = advanceRun;
    pub const result = writeResult;
};

/// o que a aba faz
const Mode = enum {
    mission,
    takeoff,
    turns,
    study,

    fn label(mode: Mode) []const u8 {
        return switch (mode) {
            .mission => "missão",
            .takeoff => "decolagem: MTOW em cada xCG",
            .turns => "curvas: raio mínimo",
            .study => "estudo e ponto de projeto: MTOW × uma variável",
        };
    }

    fn named(text: []const u8) Mode {
        for (std.enums.values(Mode)) |mode| if (std.mem.eql(u8, mode.label(), text)) return mode;
        return .mission;
    }
};
const mode_labels = [_][]const u8{ Mode.mission.label(), Mode.takeoff.label(), Mode.turns.label(), Mode.study.label() };

/// o que o estudo varia no avião, um valor por vez, achando o MTOW da pista em cada um
const StudyVariable = enum {
    tilt,
    incidence,

    fn label(variable: StudyVariable) []const u8 {
        return switch (variable) {
            .tilt => "inclinação dos motores (°)",
            .incidence => "incidência da asa (°)",
        };
    }

    fn named(text: []const u8) StudyVariable {
        for (std.enums.values(StudyVariable)) |variable| if (std.mem.eql(u8, variable.label(), text)) return variable;
        return .tilt;
    }

    /// o valor de agora no avião (o do primeiro motor, o da primeira asa)
    fn current(variable: StudyVariable, aircraft: *const Aircraft) f64 {
        return switch (variable) {
            .tilt => if (aircraft.propulsion.len > 0) aircraft.propulsion[0].tilt else 0,
            .incidence => if (params_mod.firstSurface(aircraft, "wing")) |wing| wing.incidence else 0,
        };
    }

    /// o avião com este valor (todos os motores; as asas principais)
    fn applied(variable: StudyVariable, memory: std.mem.Allocator, aircraft: Aircraft, value: f64) !Aircraft {
        var out = aircraft;
        switch (variable) {
            .tilt => {
                const units = try memory.dupe(model.Propulsion, aircraft.propulsion);
                for (units) |*unit| unit.tilt = value;
                out.propulsion = units;
            },
            .incidence => {
                const surfaces = try memory.dupe(model.Surface, aircraft.surfaces);
                for (surfaces) |*surface| if (std.mem.eql(u8, surface.role, "wing")) {
                    surface.incidence = value;
                };
                out.surfaces = surfaces;
            },
        }
        return out;
    }
};
const study_labels = [_][]const u8{ StudyVariable.tilt.label(), StudyVariable.incidence.label() };
const group_study = "Estudo";

/// com que massa o voo sai
const MassSource = enum { plane, saved, hand };
const mass_labels = [_][]const u8{ "a do avião", "MTOW salvo desta pista", "na mão" };
const trigger_labels = [_][]const u8{ "otimizado", "na mão" };
/// o que limita o MTOW: a decolagem até o obstáculo (o regulamento) ou, além dela, a missão inteira (pousar e parar)
const mtow_labels = [_][]const u8{ "a decolagem até o obstáculo", "a decolagem e a missão inteira" };
const end_label = "fim da missão (parada na pista)";
const leg_kinds = [_][]const u8{ "decolagem", "reta", "curva", "pouso" };
const group_mass = "Massa e acionamento";
const group_gust = "Rajada";
const group_runway = "Pista";
const glyph_step = 10.0; // o avião desenhado no 3D a cada 10 m
const default_auto_fractions = [_]f64{ 1.0, 0.85, 0.7, 0.55, 0.42, 0.32 }; // raio automático: frações do φ máx. do piloto
const default_turn_banks = [_]f64{ 70, 65, 55, 45, 37, 30, 24, 18, 14 }; // as inclinações testadas nas curvas
const group_refine = simulation.refine_group ++ ": missão";

/// o refino do voo e das buscas da missão, tudo campo da tela (os padrões são os de sempre)
const Refinement = struct {
    drop_bisections: usize = 8, // bisseções do ponto de soltura da carga
    drop_low: f64 = 0.05, // a busca da soltura vai desta fração da perna...
    drop_high: f64 = 0.95, // ...até esta
    neutral_step: f64 = 0.5, // passo de α das derivadas do ponto neutro (graus)
    neutral_alpha: f64 = 2, // α em que o ponto neutro é medido (graus)
    simulation_limit: usize = 10_000, // máximo de simulações da busca do MTOW
    turn_height: f64 = 30, // altura do estudo das curvas (m)
    turn_angle: f64 = 240, // quanto a curva do estudo gira (graus)
    turn_lead: f64 = 150, // reta antes da curva do estudo (m)
    turn_exit: f64 = 300, // reta depois (m)
    turn_banks: [16]f64 = default_turn_banks ++ [_]f64{0} ** (16 - default_turn_banks.len),
    turn_bank_count: usize = default_turn_banks.len,
    auto_fractions: [16]f64 = default_auto_fractions ++ [_]f64{0} ** (16 - default_auto_fractions.len),
    auto_fraction_count: usize = default_auto_fractions.len,
    criteria: analysis.TurnCriteria = .{},
    peukert: f64 = 1.05,
    rated_hours: f64 = 1.0,
    margin_min: f64 = 5.0,
    margin_max: f64 = 15.0,

    fn of(values: simulation.Values) Refinement {
        var refinement: Refinement = .{};
        refinement.drop_bisections = @intFromFloat(@max(@round(values.number("soltura_bissecoes", 8)), 1));
        refinement.drop_low = values.number("soltura_de", 5) / 100;
        refinement.drop_high = values.number("soltura_ate", 95) / 100;
        refinement.neutral_step = @max(values.number("pn_passo", 0.5), 1e-4);
        refinement.neutral_alpha = values.number("pn_alpha", 2);
        refinement.simulation_limit = @intFromFloat(@max(@round(values.number("mtow_simulacoes", 10_000)), 1));
        refinement.turn_height = values.number("curva_altura", 30);
        refinement.turn_angle = values.number("curva_angulo", 240);
        refinement.turn_lead = values.number("curva_reta_antes", 150);
        refinement.turn_exit = values.number("curva_reta_depois", 300);
        var buffer: [16]f64 = undefined;
        const banks = values.numbers("curva_inclinacoes", &buffer, &default_turn_banks);
        if (banks.len > 0) {
            @memcpy(refinement.turn_banks[0..banks.len], banks);
            refinement.turn_bank_count = banks.len;
        }
        const fractions = values.numbers("raio_fracoes", &buffer, &default_auto_fractions);
        if (fractions.len > 0) {
            @memcpy(refinement.auto_fractions[0..fractions.len], fractions);
            refinement.auto_fraction_count = fractions.len;
        }
        refinement.criteria = .{
            .bank_limit_deg = values.number("curva_phi_max", 75),
            .bank_slack_deg = values.number("curva_phi_folga", 15),
            .radius_tolerance = values.number("curva_erro_m", 3),
            .radius_fraction = values.number("curva_erro_raio", 15) / 100,
            .stall_time = values.number("curva_estol_tempo", 0.3),
            .height_loss = values.number("curva_perda_altura", 3),
            .sink = values.number("curva_descida", 0.5),
            .lowest_height = values.number("curva_altura_min", 0.5),
            .speed_fraction = values.number("curva_V_min", 90) / 100,
        };
        refinement.peukert = values.number("bat_peukert", 1.05);
        refinement.rated_hours = values.number("bat_horas", 1);
        refinement.margin_min = values.number("me_min", 5);
        refinement.margin_max = values.number("me_max", 15);
        return refinement;
    }
};

/// as listas da busca da decolagem que vêm da tela (em % da deflexão máxima): as deflexões de cabrar testadas e o
/// profundor picando na corrida; mais o alcance da grade, os passos do refino e o C_L/C_Lmax que reprova
fn applyTakeoffLists(settings: *takeoff_opt.Settings, values: simulation.Values) void {
    var level_buffer: [takeoff_opt.Settings.max_levels]f64 = undefined;
    const levels = values.numbers("deflexoes", &level_buffer, &.{ 100, 75, 50, 30, 15 });
    if (levels.len > 0) {
        for (levels, 0..) |percent, k| settings.levels[k] = percent / 100;
        settings.level_count = levels.len;
    }
    var hold_buffer: [takeoff_opt.Settings.max_holds]f64 = undefined;
    const holds = values.numbers("corrida_picar", &hold_buffer, &.{ 25, 50 });
    for (holds, 0..) |percent, k| settings.holds[k] = percent / 100;
    settings.hold_count = holds.len;
    settings.grid_reach = values.number("grade_alcance", 95) / 100;
    settings.refine_steps = @intFromFloat(@max(@round(values.number("refino_passos", 5)), 0));
    settings.stall_ratio = values.number("estol_reprova", 1.0);
    settings.check_interval = values.number("conferencia", 0.25);
}

/// o refino do modo Missão: a soltura da carga, o raio automático das curvas, o ponto neutro e a bateria
const mission_refine_fields = [_]simulation.Param{
    .{ .key = "raio_fracoes", .label = "raio automático: frações do φ máx. testadas", .kind = .floats, .default = .{ .text = "1, 0.85, 0.7, 0.55, 0.42, 0.32" }, .group = group_refine, .help = "numa perna de curva com raio automático, o voo tenta o raio de cada inclinação (fração do φ máximo do piloto), da mais fechada para a mais aberta, e fica com o menor que passa" },
    .{ .key = "soltura_bissecoes", .label = "soltura da carga: bisseções", .default = .{ .number = 8 }, .minimum = 1, .maximum = 40, .group = group_refine, .help = "o ponto de soltura que acerta o alvo sai de uma busca por metades ao longo da perna; cada passo é um voo" },
    .{ .key = "soltura_de", .label = "soltura da carga: procurar de", .default = .{ .number = 5 }, .minimum = 0, .maximum = 100, .unit = "% da perna", .group = group_refine },
    .{ .key = "soltura_ate", .label = "soltura da carga: até", .default = .{ .number = 95 }, .minimum = 0, .maximum = 100, .unit = "% da perna", .group = group_refine },
    .{ .key = "pn_alpha", .label = "ponto neutro: α", .default = .{ .number = 2 }, .minimum = -10, .maximum = 15, .unit = "°", .group = group_refine, .help = "o ponto neutro do gráfico do CG sai das derivadas de C_L e C_m neste α" },
    .{ .key = "pn_passo", .label = "ponto neutro: passo de α", .default = .{ .number = 0.5 }, .minimum = 0.0001, .maximum = 5, .unit = "°", .group = group_refine },
    .{ .key = "me_min", .label = "margem estática recomendada: mínima", .default = .{ .number = 5 }, .minimum = -20, .maximum = 50, .unit = "% CMA", .group = group_refine },
    .{ .key = "me_max", .label = "margem estática recomendada: máxima", .default = .{ .number = 15 }, .minimum = -20, .maximum = 80, .unit = "% CMA", .group = group_refine },
    .{ .key = "bat_peukert", .label = "bateria: expoente de Peukert", .default = .{ .number = 1.05 }, .minimum = 1, .maximum = 1.6, .group = group_refine },
    .{ .key = "bat_horas", .label = "bateria: horas da capacidade nominal", .default = .{ .number = 1 }, .minimum = 0.05, .maximum = 20, .unit = "h", .group = group_refine },
};

/// o mapa do MTOW da Decolagem
const map_fields = [_]simulation.Param{
    .{ .key = "mapa", .label = "Mapa do MTOW", .kind = .bool, .default = .{ .toggle = true }, .group = group_refine, .help = "o MTOW e a decolagem em cada x_CG e z_CG, para trocar de CG na hora" },
    .{ .key = "mapa_x", .label = "Mapa: posições do x_CG", .kind = .int, .default = .{ .number = 13 }, .minimum = 2, .maximum = 41, .group = group_refine },
    .{ .key = "mapa_z", .label = "Mapa: alturas do CG", .kind = .int, .default = .{ .number = 3 }, .minimum = 1, .maximum = 9, .group = group_refine, .help = "a do avião no meio, e as outras acima e abaixo dela" },
    .{ .key = "mapa_z_passo", .label = "Mapa: entre uma altura e outra", .default = .{ .number = 20 }, .minimum = 0, .maximum = 500, .unit = "mm", .group = group_refine },
};

/// o estudo de curvas: que curva é voada e que raios são testados
const turn_study_fields = [_]simulation.Param{
    .{ .key = "curva_inclinacoes", .label = "inclinações que dão os raios testados", .kind = .floats, .default = .{ .text = "70, 65, 55, 45, 37, 30, 24, 18, 14" }, .unit = "°", .group = group_refine, .help = "cada inclinação φ vira um raio R = V²/(g tan φ) em cada velocidade (até 16)" },
    .{ .key = "curva_altura", .label = "altura da curva", .default = .{ .number = 30 }, .minimum = 5, .maximum = 500, .unit = "m", .group = group_refine },
    .{ .key = "curva_angulo", .label = "quanto a curva gira", .default = .{ .number = 240 }, .minimum = 30, .maximum = 720, .unit = "°", .group = group_refine },
    .{ .key = "curva_reta_antes", .label = "reta antes da curva", .default = .{ .number = 150 }, .minimum = 10, .maximum = 2000, .unit = "m", .group = group_refine },
    .{ .key = "curva_reta_depois", .label = "reta depois da curva", .default = .{ .number = 300 }, .minimum = 10, .maximum = 2000, .unit = "m", .group = group_refine },
};

/// os critérios de "curva bem feita", campos dos modos que voam curvas
const turn_criteria_fields = [_]simulation.Param{
    .{ .key = "curva_phi_max", .label = "curva aprovada: inclinação máxima", .default = .{ .number = 75 }, .minimum = 10, .maximum = 89, .unit = "°", .group = group_refine },
    .{ .key = "curva_phi_folga", .label = "curva aprovada: folga da inclinação no pico", .default = .{ .number = 15 }, .minimum = 0, .maximum = 45, .unit = "°", .group = group_refine },
    .{ .key = "curva_erro_m", .label = "curva aprovada: erro de raio aceito", .default = .{ .number = 3 }, .minimum = 0.1, .maximum = 50, .unit = "m", .group = group_refine, .help = "vale o maior entre este erro e a fração do raio abaixo" },
    .{ .key = "curva_erro_raio", .label = "curva aprovada: erro aceito em % do raio", .default = .{ .number = 15 }, .minimum = 0, .maximum = 100, .unit = "%", .group = group_refine },
    .{ .key = "curva_estol_tempo", .label = "curva aprovada: tempo em estol que reprova", .default = .{ .number = 0.3 }, .minimum = 0, .maximum = 10, .unit = "s", .group = group_refine },
    .{ .key = "curva_perda_altura", .label = "curva aprovada: perda de altura aceita", .default = .{ .number = 3 }, .minimum = 0, .maximum = 50, .unit = "m", .group = group_refine },
    .{ .key = "curva_descida", .label = "curva aprovada: descida média aceita", .default = .{ .number = 0.5 }, .minimum = 0, .maximum = 10, .unit = "m/s", .group = group_refine },
    .{ .key = "curva_altura_min", .label = "curva aprovada: menor altura", .default = .{ .number = 0.5 }, .minimum = 0, .maximum = 50, .unit = "m", .group = group_refine },
    .{ .key = "curva_V_min", .label = "curva aprovada: menor V", .default = .{ .number = 90 }, .minimum = 50, .maximum = 150, .unit = "% V_estol", .group = group_refine },
};

// ------------------------------------------------------------------ a tabela da trajetória (guardada na aba)

const name_size = 48;

/// as pernas da tabela: começam com as do arquivo e guardam o que se mudou até abrir outro avião
const LegTable = struct {
    legs: [core.limits.max_segments]Leg = undefined,
    gusts: [core.limits.max_segments]?f64 = undefined,
    names: [core.limits.max_segments][name_size]u8 = undefined,
    name_lengths: [core.limits.max_segments]usize = undefined,
    count: usize = 0,
    source: u64 = 0,
    ready: bool = false,

    fn slice(table: *LegTable) []const Leg {
        return table.legs[0..table.count];
    }

    fn reset(table: *LegTable, aircraft: *const Aircraft) void {
        table.count = @min(aircraft.mission.legs.len, table.legs.len);
        for (aircraft.mission.legs[0..table.count], 0..) |leg, i| {
            table.legs[i] = leg;
            table.legs[i].kind = if (std.mem.eql(u8, leg.kind, "turn")) "turn" else "straight";
            table.gusts[i] = null;
            table.rename(i, leg.name);
        }
        for (aircraft.mission.events) |event| {
            if (!std.mem.eql(u8, event.kind, "gust") or event.leg < 0 or event.leg >= table.count) continue;
            table.gusts[@intCast(event.leg)] = event.s;
        }
        table.source = fingerprint(aircraft);
        table.ready = true;
    }

    fn sync(table: *LegTable, aircraft: *const Aircraft) void {
        if (!table.ready or table.source != fingerprint(aircraft)) table.reset(aircraft);
    }

    fn rename(table: *LegTable, i: usize, text: []const u8) void {
        const length = @min(text.len, name_size);
        @memcpy(table.names[i][0..length], text[0..length]);
        table.name_lengths[i] = length;
        table.legs[i].name = table.names[i][0..length];
    }

    fn move(table: *LegTable, from: usize, to: usize) void {
        table.legs[to] = table.legs[from];
        table.gusts[to] = table.gusts[from];
        table.names[to] = table.names[from];
        table.name_lengths[to] = table.name_lengths[from];
        table.legs[to].name = table.names[to][0..table.name_lengths[to]];
    }

    fn add(table: *LegTable, after: ?usize) void {
        if (table.count >= table.legs.len) return;
        const at = if (after) |row| @min(row + 1, table.count) else table.count;
        var k = table.count;
        while (k > at) : (k -= 1) table.move(k - 1, k);
        table.legs[at] = if (at > 0) table.legs[at - 1] else .{};
        table.legs[at].takeoff = false;
        table.gusts[at] = null;
        table.count += 1;
        var buffer: [name_size]u8 = undefined;
        table.rename(at, std.fmt.bufPrint(&buffer, "etapa {d}", .{at}) catch "etapa");
    }

    fn delete(table: *LegTable, row: usize) void {
        if (row >= table.count) return;
        for (row + 1..table.count) |k| table.move(k, k - 1);
        table.count -= 1;
    }

    /// o tipo da perna como a tabela mostra
    fn kindOf(leg: Leg) []const u8 {
        if (std.mem.eql(u8, leg.kind, "turn")) return "curva";
        if (leg.takeoff) return "decolagem";
        if (leg.landing) return "pouso";
        return "reta";
    }

    /// muda uma célula (`rows_to_legs` do Python)
    fn set(table: *LegTable, row: usize, key: []const u8, change: simulation.GridEdit) void {
        if (row >= table.count) return;
        const leg = &table.legs[row];
        const column = std.meta.stringToEnum(enum { name, kind, length, turn, radius, h, V, gust }, key) orelse return;
        const number = change.number();
        switch (column) {
            .name => table.rename(row, change.text()),
            .kind => {
                const text = change.text();
                const was_turn = std.mem.eql(u8, leg.kind, "turn");
                const turn = std.mem.eql(u8, text, "curva");
                if (turn and !was_turn) leg.angle = 90;
                leg.kind = if (turn) "turn" else "straight";
                const landing = std.mem.eql(u8, text, "pouso");
                if (landing and !leg.landing) leg.clearance = 50;
                leg.takeoff = std.mem.eql(u8, text, "decolagem");
                leg.landing = landing;
            },
            .length => if (number) |value| {
                leg.length = value;
            },
            .turn => if (number) |value| {
                leg.angle = @abs(value);
                leg.side = if (value >= 0) 1 else -1;
            },
            .radius => leg.radius = number orelse 0,
            .h => leg.h = number,
            .V => leg.V = number,
            .gust => table.gusts[row] = number,
        }
    }
};

/// o que a Missão guarda no documento aberto (`simulation.Workspace`): as tabelas que a tela edita, os
/// checkpoints das pernas e os MTOW salvos
pub const Tables = struct {
    legs: LegTable = .{},
    masses: MassTable = .{},
    checkpoints: Checkpoints = .{},
    saved_mtows: [max_saved_mtows]?SavedMtow = [_]?SavedMtow{null} ** max_saved_mtows,
};

/// quantos MTOW (um por pista) ficam guardados
pub const max_saved_mtows = 8;

/// o que identifica o avião aberto: a revisão do avião inteiro (`aircraft.derived.revision`). Antes eram só o nome e
/// o percurso, e a massa e os MTOW salvos de um avião continuavam valendo depois de mexer na massa ou trocar de avião
fn fingerprint(aircraft: *const Aircraft) u64 {
    return aircraft_model.derived.revision(aircraft);
}

const leg_columns = [_]simulation.Column{
    .{ .key = "name", .label = "etapa", .kind = .text },
    .{ .key = "kind", .label = "tipo", .kind = .choice, .choices = &leg_kinds },
    .{ .key = "length", .label = "distância (m)", .help = "comprimento da reta (decolagem, reta, pouso)" },
    .{ .key = "turn", .label = "virar (°)", .help = "quanto a aeronave gira na curva: + direita, − esquerda. A próxima etapa segue na direção nova" },
    .{ .key = "radius", .label = "raio (m)", .help = "raio da curva; vazio = automático (procura o menor que a aeronave faz)" },
    .{ .key = "h", .label = "altura (m)", .help = "altura ao fim da etapa; vazio = mantém a anterior" },
    .{ .key = "V", .label = "velocidade (m/s)", .help = "velocidade ao fim da etapa; vazio = mantém a anterior" },
    .{ .key = "gust", .label = "rajada em (m)", .help = "distância dentro da etapa em que a rajada chega; vazio = sem rajada (o tamanho e a duração ficam no grupo Rajada)" },
};

fn optionalCell(value: ?f64) simulation.Cell {
    return if (value) |number| .{ .number = number } else .{ .text = "" };
}

fn legGrid(tables: *Tables, memory: std.mem.Allocator) !simulation.Grid {
    const rows = try memory.alloc([]const simulation.Cell, tables.legs.count);
    for (tables.legs.slice(), 0..) |leg, i| {
        const turn = std.mem.eql(u8, leg.kind, "turn");
        const cells = try memory.alloc(simulation.Cell, leg_columns.len);
        cells[0] = .{ .text = leg.name };
        cells[1] = .{ .text = LegTable.kindOf(leg) };
        cells[2] = if (turn) .{ .text = "" } else .{ .number = leg.length };
        cells[3] = if (turn) .{ .number = (if (leg.side != 0) leg.side else 1) * leg.angle } else .{ .text = "" };
        cells[4] = if (turn and leg.radius > 0) .{ .number = leg.radius } else .{ .text = "" };
        cells[5] = optionalCell(leg.h);
        cells[6] = optionalCell(leg.V);
        cells[7] = optionalCell(tables.legs.gusts[i]);
        rows[i] = cells;
    }
    return .{
        .name = "legs",
        .title = "Trajetória",
        .help = "uma linha por etapa; passe o mouse no cabeçalho para ver cada coluna",
        .note = "As mudanças valem nesta aba; o arquivo do avião não muda.",
        .columns = &leg_columns,
        .rows = rows,
        .buttons = &.{
            .{ .operation = "add", .label = "+ etapa", .help = "copia a selecionada logo abaixo dela" },
            .{ .operation = "delete", .label = "− etapa", .help = "apaga a selecionada" },
            .{ .operation = "reset", .label = "como no avião", .help = "volta ao percurso do arquivo" },
        },
    };
}

// ------------------------------------------------------------------ a tabela das massas do MTOW

/// mínimo, nominal e máximo da massa total (kg); o x_CG vem da faixa do CG do avião
const MassTable = struct {
    total: [3]f64 = .{ 0, 0, 0 },
    source: u64 = 0,
    ready: bool = false,

    fn reset(table: *MassTable, aircraft: *const Aircraft) void {
        table.source = fingerprint(aircraft);
        table.ready = true;
        const loaded = baseline(aircraft) orelse return;
        const mass = round(loaded.mass, 1e3);
        table.total = .{ mass, mass, round(mass + 6, 1e3) };
    }

    fn sync(table: *MassTable, aircraft: *const Aircraft) void {
        if (!table.ready or table.source != fingerprint(aircraft)) table.reset(aircraft);
    }
};

fn round(value: f64, scale: f64) f64 {
    return @round(value * scale) / scale;
}

const mass_columns = [_]simulation.Column{
    .{ .key = "item", .label = "", .kind = .label },
    .{ .key = "min", .label = "mínimo" },
    .{ .key = "nom", .label = "nominal" },
    .{ .key = "max", .label = "máximo" },
};

fn massGrid(tables: *Tables, memory: std.mem.Allocator, centers_note: []const u8) !simulation.Grid {
    const rows = try memory.alloc([]const simulation.Cell, 1);
    const cells = try memory.alloc(simulation.Cell, 4);
    cells[0] = .{ .text = "Massa total (kg)" };
    for (0..3) |k| cells[k + 1] = .{ .number = tables.masses.total[k] };
    rows[0] = cells;
    return .{
        .name = "masses",
        .title = "Massas",
        .help = "a massa total vai do mínimo ao máximo (o que passa da montada entra no CG); em cada x_CG a bisseção acha a maior que decola",
        .note = centers_note,
        .columns = &mass_columns,
        .rows = rows,
        .buttons = &.{.{ .operation = "reset", .label = "como no avião", .help = "volta à massa do avião" }},
    };
}

// ------------------------------------------------------------------ os x_CG da decolagem

/// de onde vêm os x_CG testados
const CenterSource = enum { assembled, tail_stage, aircraft };

/// quais x_CG a Decolagem testa
const center_choices = [_][]const u8{ "a faixa do CG", "só o do avião" };

/// os x_CG (% da CMA) da Decolagem, do limite da frente ao de trás: os que o Avião montado guardou para este avião; sem
/// eles, os de Empenagem e comandos; senão a faixa é calculada com os valores padrão do Avião montado, e fica guardada.
/// Sem faixa possível, só o x_CG do avião. A faixa é do avião, e não do projeto aberto: outro avião não herda a de antes
fn centerPercents(memory: std.mem.Allocator, workspace: *simulation.Workspace, aircraft: ?*const Aircraft, only_now: bool) !struct { values: []const f64, source: CenterSource } {
    const plane = aircraft orelse return .{ .values = &.{}, .source = .aircraft };
    if (!only_now) {
        const store = try workspace.tables(center_tables.Store);
        const source = aircraft_model.derived.revision(plane);
        const known = store.of(source);
        if (known == null and plane.design_cg_percents.len > 0) return .{ .values = try memory.dupe(f64, plane.design_cg_percents), .source = .tail_stage };
        if (known == null) store.put(source, stability.centerRange(memory, plane, center_tables.Store.default_count) catch &.{});
        const stored = store.of(source).?;
        if (stored.len > 0) return .{ .values = try memory.dupe(f64, stored), .source = .assembled };
    }
    const loaded = baseline(plane) orelse return .{ .values = &.{}, .source = .aircraft };
    return .{ .values = try memory.dupe(f64, &.{round(loaded.center_percent, 1e2)}), .source = .aircraft };
}

/// a Decolagem testa só o x_CG do avião, sem a faixa
fn onlyNow(values: simulation.Values) bool {
    return std.mem.eql(u8, values.text("x_cg_testados", center_choices[0]), center_choices[1]);
}

/// o texto embaixo da tabela de massas: os x_CG que serão testados e de onde vêm
fn centersNote(memory: std.mem.Allocator, workspace: *simulation.Workspace, aircraft: ?*const Aircraft, only_now: bool) ![]const u8 {
    const found = try centerPercents(memory, workspace, aircraft, only_now);
    var text: std.Io.Writer.Allocating = .init(memory);
    try text.writer.writeAll(switch (found.source) {
        .assembled => "x_CG da faixa do Avião montado: ",
        .tail_stage => "x_CG de Empenagem e comandos: ",
        .aircraft => "x_CG do avião: ",
    });
    for (found.values, 0..) |percent, k| try text.writer.print("{s}{d:.3}", .{ if (k > 0) "; " else "", percent / 100 });
    return text.written();
}

/// o VLM do avião com os momentos em cada x do CG (corpo), na malha `vlm_grid`; vazio se passa de `vlm_max_panels`
fn vlmAtCenters(memory: std.mem.Allocator, aircraft: *const Aircraft, centers: []const f64, vlm_grid: core.vlm.Grid, vlm_max_panels: usize) ![]const core.vlm.Derivatives {
    const params = try memory.create(types.Params);
    params.* = .{};
    var diagnosis: model.Diag = .{};
    try params_mod.fill(aircraft, params, &diagnosis);
    core.aero.init(params);
    const count = core.vlm.panelCount(params, vlm_grid);
    if (count == 0 or count > vlm_max_panels) return &.{};
    const buffers: core.vlm.Buffers = .{ .panels = try memory.alloc(core.vlm.Panel, count), .matrix = try memory.alloc(f64, count * count), .pivots = try memory.alloc(usize, count), .gamma = try memory.alloc(f64, count) };
    const out = try memory.alloc(core.vlm.Derivatives, centers.len);
    for (centers, out) |x, *item| item.* = try core.vlm.derivatives(params, vlm_grid, 0, .{ x, 0, 0 }, buffers);
    return out;
}

fn editGrid(workspace: *simulation.Workspace, aircraft: ?*const simulation.Aircraft, change: simulation.GridEdit) simulation.Error!void {
    const tables = try workspace.tables(Tables);
    const operation = std.meta.stringToEnum(enum { set, add, delete, reset }, change.operation) orelse return;
    if (std.mem.eql(u8, change.grid, "legs")) {
        if (aircraft) |plane| tables.legs.sync(plane);
        switch (operation) {
            .add => tables.legs.add(change.row),
            .delete => if (change.row) |row| tables.legs.delete(row),
            .reset => if (aircraft) |plane| tables.legs.reset(plane),
            .set => if (change.row) |row| tables.legs.set(row, change.key, change),
        }
    } else if (std.mem.eql(u8, change.grid, "masses")) {
        if (aircraft) |plane| tables.masses.sync(plane);
        switch (operation) {
            .reset => if (aircraft) |plane| tables.masses.reset(plane),
            .set => {
                if (change.row != 0) return;
                const column = std.meta.stringToEnum(enum { min, nom, max }, change.key) orelse return;
                const value = change.number() orelse return;
                tables.masses.total[@intFromEnum(column)] = value;
            },
            else => {},
        }
    }
}

// ------------------------------------------------------------------ os checkpoints e o MTOW salvo (enquanto a aba vive)

const Snapshot = @TypeOf(@as(core.runner.Instance, undefined).r);

/// um checkpoint no começo de cada etapa da missão, do avião aberto
const Checkpoints = struct {
    saved: [core.limits.max_segments + 1]?*Snapshot = [_]?*Snapshot{null} ** (core.limits.max_segments + 1),
    source: u64 = 0,

    fn sync(store: *Checkpoints, aircraft: *const Aircraft) void {
        const source = fingerprint(aircraft);
        if (store.source == source) return;
        store.clear();
        store.source = source;
    }

    fn clear(store: *Checkpoints) void {
        for (&store.saved) |*slot| if (slot.*) |snapshot| {
            std.heap.page_allocator.destroy(snapshot);
            slot.* = null;
        };
    }

    fn put(store: *Checkpoints, k: usize, instance: *const core.runner.Instance) void {
        if (k >= store.saved.len) return;
        if (store.saved[k] == null) store.saved[k] = std.heap.page_allocator.create(Snapshot) catch return;
        store.saved[k].?.* = instance.r;
    }

    fn get(store: *const Checkpoints, k: usize) ?*const Snapshot {
        return if (k < store.saved.len) store.saved[k] else null;
    }
};

/// a massa e o CG com que o avião voa: o que passa da massa montada entra no CG seco, e o CG pode ser levado a um x
pub const Loading = struct {
    mass: ?f64 = null, // a massa total (kg)
    center_x: ?f64 = null, // o x do CG do avião inteiro (m, corpo)
    center_z: ?f64 = null, // o z do CG do avião inteiro (m, corpo, para baixo)

    /// muda os parâmetros já preenchidos (`fill`), antes do configure
    pub fn apply(loading: Loading, params: *types.Params) void {
        // o líquido dos tanques entra na conta: o fill só dá o volume dele, a massa é o configure que faz
        core.mass.initTanks(params);
        // a massa e o CG com o estado de partida (os mesmos sinais de uma instância nova), sem montar uma instância
        const start_flags: core.state.Flags = .{};
        const now = core.trim.Ctx.init(params, &start_flags);
        if (loading.mass) |wanted| if (wanted > now.m) {
            params.m_dry += wanted - now.m;
        };
        if (loading.center_x) |target| {
            const after = core.trim.Ctx.init(params, &start_flags);
            params.r_dry[0] += (target - after.rcg[0]) * after.m / params.m_dry;
        }
        if (loading.center_z) |target| {
            const after = core.trim.Ctx.init(params, &start_flags);
            params.r_dry[2] += (target - after.rcg[2]) * after.m / params.m_dry;
        }
    }
};

/// o MTOW que o modo MTOW achou para uma pista (o avião, x_warning e z_warning)
pub const SavedMtow = struct { source: u64, x_warning: f64, z_warning: f64, loading: Loading, mass: f64 };

fn savedFor(tables: *const Tables, aircraft: *const Aircraft, x_warning: f64, z_warning: f64) ?SavedMtow {
    const source = fingerprint(aircraft);
    for (tables.saved_mtows) |entry| if (entry) |saved| {
        if (saved.source == source and @abs(saved.x_warning - x_warning) < 1e-3 and @abs(saved.z_warning - z_warning) < 1e-3) return saved;
    };
    return null;
}

/// os MTOW salvos deste avião, na ordem da pista (x_warning, depois z_warning), como `saved_mtows` do Python
pub fn savedMtows(tables: *const Tables, aircraft: *const Aircraft, out: *[max_saved_mtows]SavedMtow) []SavedMtow {
    const source = fingerprint(aircraft);
    var count: usize = 0;
    for (tables.saved_mtows) |entry| if (entry) |saved| if (saved.source == source) {
        out[count] = saved;
        count += 1;
    };
    std.mem.sort(SavedMtow, out[0..count], {}, struct {
        fn before(_: void, a: SavedMtow, b: SavedMtow) bool {
            return if (a.x_warning != b.x_warning) a.x_warning < b.x_warning else a.z_warning < b.z_warning;
        }
    }.before);
    return out[0..count];
}

fn saveMtow(tables: *Tables, entry: SavedMtow) void {
    for (&tables.saved_mtows) |*slot| if (slot.*) |saved| {
        if (saved.source == entry.source and @abs(saved.x_warning - entry.x_warning) < 1e-3 and @abs(saved.z_warning - entry.z_warning) < 1e-3) {
            slot.* = entry;
            return;
        }
    };
    for (&tables.saved_mtows) |*slot| if (slot.* == null) {
        slot.* = entry;
        return;
    };
    tables.saved_mtows[0] = entry;
}

// ------------------------------------------------------------------ o formulário

/// de onde o avião decola
const departure_labels = [_][]const u8{ "chão", "mesa" };
/// os primeiros campos da pista (x_warning, z_warning e a partida), que todos os modos têm
const runway_place = 5;

/// os campos da pista que a busca escolhida usa (os das outras buscas não aparecem)
fn appendRunway(memory: std.mem.Allocator, params: *std.ArrayList(simulation.Param), fields: []const simulation.Param, search: takeoff_opt.Search, from_table: bool) !void {
    const Only = struct { key: []const u8, search: takeoff_opt.Search };
    const only = [_]Only{
        .{ .key = "tolerancia", .search = .bisection },
        .{ .key = "coordenadas_voltas", .search = .grid },
        .{ .key = "angulo_tolerancia", .search = .grid },
        .{ .key = "comando_voltas", .search = .direct },
        .{ .key = "busca_passo", .search = .direct },
        .{ .key = "conferencia", .search = .direct },
    };
    fields: for (fields) |field| {
        for (only) |rule| if (std.mem.eql(u8, rule.key, field.key) and rule.search != search) continue :fields;
        if (!from_table and std.mem.startsWith(u8, field.key, "mesa_")) continue;
        if (search == .bisection and (std.mem.startsWith(u8, field.key, "grade_") or std.mem.eql(u8, field.key, "refino_passos"))) continue;
        try params.append(memory, field);
    }
}

fn writeFields(workspace: *simulation.Workspace, out: *simulation.Writer, aircraft: ?*const simulation.Aircraft, values: simulation.Values) simulation.Error!void {
    const tables = try workspace.tables(Tables);
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const mode = Mode.named(values.text("mode", Mode.mission.label()));
    if (aircraft) |plane| {
        tables.legs.sync(plane);
        tables.masses.sync(plane);
    }
    var params: std.ArrayList(simulation.Param) = .empty;
    try params.append(memory, .{ .key = "mode", .label = "Análise", .kind = .choice, .default = .{ .text = Mode.mission.label() }, .choices = &mode_labels, .rebuild = true });
    const field = if (aircraft) |plane| plane.airfield else model.Airfield{};
    const from_table = std.mem.eql(u8, values.text("partida", if (std.mem.eql(u8, field.takeoff_from, "mesa")) departure_labels[1] else departure_labels[0]), departure_labels[1]);
    const runway = [_]simulation.Param{
        .{ .key = "x_warning", .label = "x_warning (pista)", .default = .{ .number = field.x_warning }, .minimum = 1, .maximum = 2000, .unit = "m", .group = group_runway, .help = "comprimento de pista: tem de 'decolar' (passar do z_warning) antes desta distância" },
        .{ .key = "z_warning", .label = "z_warning (altura)", .default = .{ .number = field.z_warning }, .minimum = -20, .maximum = 50, .unit = "m", .group = group_runway, .help = "altura sobre a superfície de partida que conta como decolado; ≤ 0 na mesa: quanto pode afundar abaixo dela" },
        .{ .key = "partida", .label = "Decola de", .kind = .choice, .default = .{ .text = departure_labels[@intFromBool(std.mem.eql(u8, field.takeoff_from, "mesa"))] }, .choices = &departure_labels, .rebuild = true, .group = group_runway },
        .{ .key = "mesa_comprimento", .label = "Mesa: comprimento", .default = .{ .number = field.table_length }, .minimum = 0.1, .maximum = 500, .unit = "m", .group = group_runway, .help = "da partida até a borda" },
        .{ .key = "mesa_altura", .label = "Mesa: altura", .default = .{ .number = field.table_height }, .minimum = 0.01, .maximum = 100, .unit = "m", .group = group_runway, .help = "da mesa ao chão" },
        .{ .key = "busca", .label = "Busca do acionamento", .kind = .choice, .default = .{ .text = takeoff_opt.search_labels[0] }, .choices = &takeoff_opt.search_labels, .rebuild = true, .group = group_runway, .help = "direta: uma decolagem por massa, com o comando da última que passou, e o comando melhorado na massa achada (a rápida). grade: procura o acionamento e a deflexão em cada massa (demora). bisseção: em cada massa, divide a pista até achar o acionamento" },
        .{ .key = "tolerancia", .label = "Tolerância da bisseção", .default = .{ .number = 0 }, .minimum = 0, .maximum = 20, .unit = "% x_warning", .group = group_refine, .help = "só na bisseção: aceita errar o acionamento até isto do x_warning e desiste cedo da massa que nem com o comando todo cabrando sai do chão a tempo. 0 = a busca de sempre" },
        .{ .key = "x_erro", .label = "Erro aceito no x_warning", .default = .{ .number = 0 }, .minimum = 0, .maximum = 100, .unit = "m", .group = group_runway, .help = "quanto o ponto de decolagem pode passar do x_warning e ainda contar como decolou. 0 = o requisito exato" },
        .{ .key = "z_erro", .label = "Erro aceito no z_warning", .default = .{ .number = 0 }, .minimum = 0, .maximum = 10, .unit = "m", .group = group_runway, .help = "quanto pode faltar de altura (ou afundar a mais na mesa) e ainda contar como decolou. 0 = o requisito exato" },
        .{ .key = "grade_pontos", .label = "Pontos da grade (varredura do acionamento)", .default = .{ .number = 8 }, .minimum = 3, .maximum = 64, .group = group_refine, .help = "quantos pontos de acionamento do profundor a grade testa, de 0 a 95 % do x_warning, em cada deflexão" },
        .{ .key = "janela_tolerancia", .label = "Tolerância do acionamento (bisseção e seção áurea)", .default = .{ .number = 0.25 }, .minimum = 0.01, .maximum = 10, .unit = "m", .group = group_refine, .help = "quando nenhum ponto da grade passa, a faixa de acionamento em volta do melhor é dividida (bisseção: busca por metades; seção áurea: busca do mínimo que reaproveita pontos) até ficar menor que isto; abaixo disso, a massa conta como não decola" },
        .{ .key = "coordenadas_voltas", .label = "Voltas da busca por coordenadas (varia um comando por vez)", .default = .{ .number = 2 }, .minimum = 0, .maximum = 10, .group = group_refine, .help = "quando nem a grade nem a seção áurea acham uma decolagem que passa, varia o acionamento, a deflexão de cabrar (0 ao máximo) e o profundor na corrida (0 a metade do máximo, picando), um de cada vez, por seção áurea. 0 = só as deflexões fixas da lista" },
        .{ .key = "angulo_tolerancia", .label = "Tolerância dos ângulos (seção áurea)", .default = .{ .number = 0.25 }, .minimum = 0.01, .maximum = 5, .unit = "°", .group = group_refine, .help = "a seção áurea na deflexão e no profundor da corrida para quando a faixa fica menor que isto" },
        .{ .key = "vlm_corda", .label = "VLM em cada x_CG: painéis na corda", .default = .{ .number = 4 }, .minimum = 1, .maximum = 40, .group = group_refine, .help = "a malha do VLM que dá as derivadas do avião em cada x_CG da lista (os momentos mudam com o CG): painéis ao longo da corda de cada faixa" },
        .{ .key = "vlm_envergadura", .label = "VLM em cada x_CG: painéis na envergadura", .default = .{ .number = 2 }, .minimum = 1, .maximum = 40, .group = group_refine, .help = "painéis na envergadura de cada faixa da asa, na mesma malha" },
        .{ .key = "vlm_paineis", .label = "VLM em cada x_CG: máximo de painéis", .default = .{ .number = 1200 }, .minimum = 10, .maximum = 20000, .group = group_refine, .help = "acima disto o VLM não roda (a matriz cresce com o quadrado dos painéis) e o MTOW usa as derivadas das faixas" },
        .{ .key = "deflexoes", .label = "Deflexões de cabrar testadas", .kind = .floats, .default = .{ .text = "100, 75, 50, 30, 15" }, .unit = "% do máximo", .group = group_refine, .help = "a busca testa cada deflexão do profundor, da maior para a menor, e para na primeira que passa (até 12)" },
        .{ .key = "corrida_picar", .label = "Profundor picando na corrida", .kind = .floats, .default = .{ .text = "25, 50" }, .unit = "% do máximo", .group = group_refine, .help = "além do profundor do avião, a busca tenta correr com o profundor picado nestas frações (segura o nariz no chão até o acionamento); até 6" },
        .{ .key = "grade_alcance", .label = "Grade de acionamento até", .default = .{ .number = 95 }, .minimum = 10, .maximum = 100, .unit = "% x_warning", .group = group_refine },
        .{ .key = "refino_passos", .label = "Passos do refino do acionamento (seção áurea)", .default = .{ .number = 5 }, .minimum = 0, .maximum = 50, .group = group_refine, .help = "depois de achar um acionamento que passa, a busca procura em volta dele o de maior folga, com estes passos" },
        .{ .key = "estol_reprova", .label = "C_L/C_Lmax que reprova a decolagem", .default = .{ .number = 1 }, .minimum = 0.5, .maximum = 1.5, .group = group_runway, .help = "a decolagem conta como estol quando a superfície mais carregada passa disto ao sair do chão" },
        .{ .key = "mtow_simulacoes", .label = "Máximo de simulações da busca do MTOW", .default = .{ .number = 10000 }, .minimum = 10, .maximum = 1000000, .group = group_refine, .help = "ao bater neste número a busca para com o que achou e avisa" },
        .{ .key = "massa_passos", .label = "Passos da bisseção da massa (busca do MTOW)", .default = .{ .number = 9 }, .minimum = 1, .maximum = 30, .group = group_refine, .help = "quantas vezes a faixa de massa da tabela é dividida ao meio; a precisão do MTOW é (máximo − mínimo) / 2^passos" },
        .{ .key = "comando_voltas", .label = "Voltas do comando e da massa (busca do MTOW)", .default = .{ .number = 3 }, .minimum = 1, .maximum = 10, .group = group_refine, .help = "em cada volta o acionamento e a deflexão são melhorados na massa achada, e a massa sobe de novo com eles; para antes se uma volta não ganha nada" },
        .{ .key = "busca_passo", .label = "Passo da simulação na busca", .default = .{ .number = 4 }, .minimum = 0.1, .maximum = 10, .unit = "ms", .group = group_refine, .help = "as decolagens da busca usam este passo (ou o do avião, se for maior); a decolagem mostrada usa o do avião" },
        .{ .key = "conferencia", .label = "Conferir a decolagem a cada", .default = .{ .number = 0.25 }, .minimum = 0.01, .maximum = 60, .unit = "s", .group = group_refine, .help = "de quanto em quanto tempo de voo se olha se a pista acabou, se afundou ou se estolou; aí a simulação para" },
    };
    var hand: std.ArrayList(simulation.Param) = .empty;
    if (mode == .mission or mode == .turns) {
        try hand.append(memory, .{ .key = "mass_source", .label = "Massa", .kind = .choice, .default = .{ .text = mass_labels[0] }, .choices = &mass_labels, .rebuild = true, .group = group_mass, .help = "a do avião; o MTOW que o modo MTOW achou para esta pista (x_warning e z_warning), guardado enquanto o programa está aberto; ou a digitada" });
        if (std.mem.eql(u8, values.text("mass_source", ""), mass_labels[2])) {
            const total = if (aircraft) |plane| if (baseline(plane)) |known| round(known.mass, 1e3) else 5.0 else 5.0;
            try hand.append(memory, .{ .key = "mass_hand", .label = "Massa total", .default = .{ .number = total }, .minimum = 0.1, .maximum = 500, .unit = "kg", .group = group_mass, .help = "o que passa da massa do avião entra como massa no CG" });
        }
    }
    if (mode == .takeoff or mode == .study) {
        try hand.append(memory, .{ .key = "mtow_por", .label = "O MTOW é limitado por", .kind = .choice, .default = .{ .text = mtow_labels[0] }, .choices = &mtow_labels, .group = group_mass, .help = "a decolagem: a maior massa cuja corrida até passar a altura do obstáculo (z_warning) cabe no x_warning; com a missão, essa massa ainda tem de voar a missão inteira e pousar" });
    }
    if (mode == .mission or mode == .takeoff or mode == .study) {
        try hand.append(memory, .{ .key = "trigger", .label = "Acionamento do profundor", .kind = .choice, .default = .{ .text = trigger_labels[0] }, .choices = &trigger_labels, .rebuild = true, .group = group_mass, .help = "otimizado para a pista ou o que se digita: na mão é a decolagem simplificada, uma simulação por massa, sem procurar o acionamento" });
        if (std.mem.eql(u8, values.text("trigger", ""), trigger_labels[1])) {
            const takeoff = if (aircraft) |plane| plane.takeoff else model.Takeoff{};
            try hand.append(memory, .{ .key = "s_hand", .label = "Acionamento em", .default = .{ .number = if (takeoff.sR < 1e6) takeoff.sR else 10 }, .minimum = 0, .maximum = 2000, .unit = "m", .group = group_mass, .help = "distância da corrida em que o profundor é acionado" });
            try hand.append(memory, .{ .key = "de_hand", .label = "Deflexão", .default = .{ .number = takeoff.de1 }, .minimum = -45, .maximum = 45, .unit = "°", .group = group_mass, .help = "deflexão do profundor (− cabra)" });
        }
    }
    var grids: std.ArrayList(simulation.Grid) = .empty;
    switch (mode) {
        .mission => {
            try grids.append(memory, try legGrid(tables, memory));
            var starts: std.ArrayList([]const u8) = .empty;
            var stops: std.ArrayList([]const u8) = .empty;
            try starts.append(memory, "chão");
            try stops.append(memory, end_label);
            const legs = tables.legs.slice();
            for (legs, 0..) |leg, k| {
                if (k > 0) try starts.append(memory, try std.fmt.allocPrint(memory, "início: {s}", .{leg.name}));
                if (k + 1 < legs.len) try stops.append(memory, try std.fmt.allocPrint(memory, "fim: {s}", .{leg.name}));
            }
            try params.append(memory, .{ .key = "start", .label = "Começar de", .kind = .choice, .default = .{ .text = "chão" }, .choices = starts.items, .help = "do checkpoint salvo no início da etapa; se ainda não houver, voa até lá e salva" });
            try params.append(memory, .{ .key = "until", .label = "Parar em", .kind = .choice, .default = .{ .text = end_label }, .choices = stops.items, .help = "para no fim da etapa (salva o checkpoint para continuar dali)" });
            try appendRunway(memory, &params, runway[0..runway_place], .direct, from_table);
            try params.appendSlice(memory, hand.items);
            try params.appendSlice(memory, &mission_refine_fields);
            try params.appendSlice(memory, &turn_criteria_fields);
            const environment = if (aircraft) |plane| plane.environment else model.Environment{};
            const gust = gustVector(environment);
            try params.appendSlice(memory, &.{
                .{ .key = "gust_on", .label = "rajada ligada", .kind = .bool, .default = .{ .toggle = environment.gust }, .group = group_gust, .help = "liga as rajadas das etapas (coluna \"rajada em\" da Trajetória)" },
                .{ .key = "gust_up", .label = "vertical", .default = .{ .number = -gust[2] }, .minimum = -20, .maximum = 20, .unit = "m/s", .group = group_gust, .help = "para cima é positivo" },
                .{ .key = "gust_side", .label = "lateral", .default = .{ .number = gust[1] }, .minimum = -20, .maximum = 20, .unit = "m/s", .group = group_gust, .help = "para leste é positivo" },
                .{ .key = "gust_T", .label = "duração", .default = .{ .number = environment.gust_T }, .minimum = 0.05, .maximum = 20, .unit = "s", .group = group_gust, .help = "a rajada 1 − cos sobe e desce neste tempo" },
            });
        },
        .takeoff => {
            try params.appendSlice(memory, &map_fields);
            try params.append(memory, .{ .key = "x_cg_testados", .label = "x_CG testados", .kind = .choice, .default = .{ .text = center_choices[0] }, .choices = &center_choices, .rebuild = true, .group = group_runway });
            try appendRunway(memory, &params, &runway, takeoff_opt.Search.named(values.text("busca", "")), from_table);
            try grids.append(memory, try massGrid(tables, memory, try centersNote(memory, workspace, aircraft, onlyNow(values))));
        },
        .turns => {
            try appendRunway(memory, &params, runway[0..runway_place], .direct, from_table);
            try params.appendSlice(memory, hand.items);
            try params.appendSlice(memory, &turn_study_fields);
            try params.appendSlice(memory, &turn_criteria_fields);
            try params.append(memory, .{ .key = "V_list", .label = "Velocidades", .kind = .floats, .default = .{ .text = "13, 15, 17" }, .unit = "m/s", .help = "para cada V testa raios de inclinação 70° a 14° (R = V²/(g tan φ)) e acha o menor que a aeronave faz sem estolar, sem perder mais de 3 m e seguindo o raio" });
        },
        .study => {
            const variable = StudyVariable.named(values.text("study_variable", study_labels[0]));
            const now = if (aircraft) |plane| variable.current(plane) else 0;
            try params.appendSlice(memory, &.{
                .{ .key = "study_variable", .label = "variar", .kind = .choice, .default = .{ .text = study_labels[0] }, .choices = &study_labels, .rebuild = true, .group = group_study, .help = "para cada valor, o MTOW desta pista (a mesma busca da Decolagem, no x_CG do avião); o melhor é o ponto de projeto" },
                .{ .key = "study_from", .label = "de", .default = .{ .number = now - 4 }, .minimum = -45, .maximum = 45, .unit = "°", .group = group_study },
                .{ .key = "study_to", .label = "até", .default = .{ .number = now + 4 }, .minimum = -45, .maximum = 45, .unit = "°", .group = group_study },
                .{ .key = "study_steps", .label = "valores", .kind = .int, .default = .{ .number = 5 }, .minimum = 2, .maximum = 21, .group = group_study, .help = "cada valor é um MTOW inteiro (uns segundos cada)" },
            });
            try appendRunway(memory, &params, &runway, takeoff_opt.Search.named(values.text("busca", "")), from_table);
            try grids.append(memory, try massGrid(tables, memory, "o estudo usa o x_CG do avião"));
        },
    }
    try simulation.writeSpecs(out, params.items, try plotsFor(memory, mode, aircraft), Mission.description, .{ .grids = grids.items, .solvers = &.{ .trim, .stall_guard, .propulsion }, .aircraft = aircraft });
}

fn gustVector(environment: model.Environment) [3]f64 {
    var vector = [3]f64{ 0, 0, -2 };
    for (environment.gust_U[0..@min(environment.gust_U.len, 3)], 0..) |item, k| vector[k] = item;
    return vector;
}

// ------------------------------------------------------------------ os gráficos de cada modo

fn plot(key: []const u8, title: []const u8, xlabel: []const u8, ylabel: []const u8) simulation.Plot {
    return .{ .key = key, .title = title, .xlabel = xlabel, .ylabel = ylabel };
}

const trajectory_plots = [_]simulation.Plot{
    .{ .key = "t3", .title = "Trajetória 3D", .xlabel = "e (m) — leste", .ylabel = "n (m) — eixo da pista", .kind = .track },
    plot("xz", "Plano XZ", "x (m)", "z (m)"),
    plot("xy", "Plano XY", "x (m)", "y (m)"),
    plot("zy", "Plano ZY", "y (m)", "z (m)"),
};
const takeoff_plots = [_]simulation.Plot{
    plot("dt", "Decolagem: ângulo da aeronave e da asa", "t (s)", "ângulo (°)"),
    plot("dh", "Decolagem: altura", "x (m)", "h (m)"),
    plot("dv", "Decolagem: velocidades", "x (m)", "V (m/s)"),
    plot("da", "Decolagem: θ, α, γ", "x (m)", "ângulo (°)"),
    plot("dc", "Decolagem: comandos", "x (m)", "°"),
    plot("dr", "Decolagem: reações no trem", "x (m)", "N"),
    plot("dm", "Decolagem: momentos do trem", "x (m)", "N·m"),
};
const optimization_plot = plot("op", "Acionamento do profundor × n_dec (★ escolhido)", "s (m)", "n_dec (m)");
const first_plots = [_]simulation.Plot{
    trajectory_plots[1],                           takeoff_plots[0],                              takeoff_plots[5],
    plot("tcl", "Decolagem: C_L", "t (s)", "C_L"), plot("tcd", "Decolagem: C_D", "t (s)", "C_D"),
    plot("tld", "Decolagem: sustentação e arrasto", "t (s)", "N"),
    plot("tmL", "Decolagem: rolamento L e δ_a", "t (s)", "N·m / °"),
    plot("tmM", "Decolagem: arfagem M e δ_e", "t (s)", "N·m / °"),
    plot("tmN", "Decolagem: guinada N e δ_r", "t (s)", "N·m / °"),
};
const rest_plots = [_]simulation.Plot{ takeoff_plots[1], takeoff_plots[2], takeoff_plots[3], takeoff_plots[4], takeoff_plots[6], trajectory_plots[0] };
/// os gráficos da Decolagem que se atualizam a cada x_CG terminado
const center_plots = [_]simulation.Plot{
    plot("xm", "MTOW × x_CG", "x_CG (razão da CMA)", "MTOW (kg)"),
    plot("mt", "n_dec × massa", "m (kg)", "n_dec (m)"),
    plot("xn", "n_dec no MTOW × x_CG", "x_CG (razão da CMA)", "n_dec (m)"),
    plot("xv", "C_mα (VLM) × x_CG", "x_CG (razão da CMA)", "C_mα (1/rad)"),
    plot("ma", "Acionamento e δe no MTOW × x_CG", "x_CG (razão da CMA)", "m / °"),
};
const study_plots = [_]simulation.Plot{
    plot("sm", "Estudo: MTOW × variável (★ ponto de projeto)", "variável", "MTOW (kg)"),
    plot("sd", "Estudo: corrida até decolar no MTOW", "variável", "n_dec (m)"),
};
const turn_plots = [_]simulation.Plot{
    plot("cv", "Curvas: trajetórias", "e (m)", "n (m)"),
    plot("cr", "C_L/C_Lmax × raio", "R (m)", "—"),
    plot("cp", "Inclinação × raio", "R (m)", "|φ| (°)"),
    plot("cn", "Fator de carga × raio (em regime)", "R (m)", "n"),
    plot("ct", "Curvas: fator de carga no tempo (— n_z, ··· n no estol)", "t desde o início da curva (s)", "n"),
    plot("ch", "Altura perdida × raio", "R (m)", "m"),
    plot("rmin", "Raio mínimo", "V (m/s)", "R mínimo (m)"),
};
const time_plots = [_]simulation.Plot{
    plot("vel", "Velocidades", "t (s)", "V (m/s)"),           plot("alt", "Altura", "t (s)", "h (m)"),
    plot("ang", "Ângulos", "t (s)", "ângulo (°)"),
    plot("rumo", "Proa e curso", "t (s)", "ângulo (°)"),
    plot("momL", "Rolamento L", "t (s)", "N·m"),
    plot("momM", "Arfagem M", "t (s)", "N·m"),
    plot("momN", "Guinada N", "t (s)", "N·m"),
    plot("cmd", "Comandos", "t (s)", "δ (°)"),
    plot("thr", "Acelerador", "t (s)", "0–1"),
    plot("cl", "C_L", "t (s)", "C_L"),                        plot("cd", "C_D", "t (s)", "C_D"),
    plot("roc", "Razão de subida", "t (s)", "dh/dt (m/s)"),
    plot("nz", "Fator de carga", "t (s)", "n_z"),             plot("motor", "Motor", "t (s)", "rpm/100, A, N"),
    plot("ene", "Energia", "t (s)", "Wh"),                    plot("bat", "Consumo de bateria", "t (s)", "mAh"),
    plot("batp", "Bateria: SOC", "t (s)", "SOC (%) / I (A)"),
    plot("cgp", "Passeio do CG", "t (s)", "x_CG (razão da CMA)"),
    plot("mem", "Margem estática ao longo do voo", "t (s)", "ME (% CMA)"),
};
const landing_plots = [_]simulation.Plot{
    plot("pr", "Pouso: reações no trem", "x (m)", "N"),
    plot("pm", "Pouso: momentos do trem", "x (m)", "N·m"),
    plot("fg", "Folga da pá e da cauda sobre o chão", "t (s)", "folga (m)"),
};
const lapes_plots = [_]simulation.Plot{
    plot("lx", "LAPES: plano XZ", "n (m)", "h (m)"),
    plot("lc", "LAPES: CG e carga", "t − t_soltura (s)", "cm"),
    plot("lm", "LAPES: massa", "t − t_soltura (s)", "kg"),
    plot("lp", "LAPES: arfagem", "t − t_soltura (s)", "° , °/s , N·m"),
    plot("ls", "LAPES: soltura × impacto", "s de soltura na perna (m)", "impacto n (m)"),
};

/// os gráficos do modo (`plots_for` do Python)
fn plotsFor(memory: std.mem.Allocator, mode: Mode, aircraft: ?*const Aircraft) ![]const simulation.Plot {
    var list: std.ArrayList(simulation.Plot) = .empty;
    switch (mode) {
        .takeoff => {
            try list.appendSlice(memory, &center_plots);
            try list.appendSlice(memory, &first_plots);
            try list.append(memory, optimization_plot);
            try list.appendSlice(memory, &rest_plots);
        },
        .study => try list.appendSlice(memory, &study_plots),
        .turns => try list.appendSlice(memory, &turn_plots),
        .mission => {
            try list.appendSlice(memory, &trajectory_plots);
            try list.appendSlice(memory, &time_plots);
            if (aircraft == null or aircraft.?.tanks.len > 0) try list.append(memory, plot("slosh", "Sloshing", "t (s)", "ângulo (°)"));
            try list.append(memory, optimization_plot);
            try list.appendSlice(memory, &takeoff_plots);
            try list.appendSlice(memory, &landing_plots);
            if (aircraft == null or aircraft.?.payload.enabled) try list.appendSlice(memory, &lapes_plots);
        },
    }
    return list.items;
}

// ------------------------------------------------------------------ a rodada

/// a massa e o CG do avião do arquivo
const Baseline = struct { mass: f64, center_percent: f64 };

fn baseline(aircraft: *const Aircraft) ?Baseline {
    const instance = std.heap.page_allocator.create(core.runner.Instance) catch return null;
    defer std.heap.page_allocator.destroy(instance);
    instance.* = .{};
    var diagnosis: model.Diag = .{};
    params_mod.fill(aircraft, &instance.p, &diagnosis) catch return null;
    core.runner.configure(instance) catch return null;
    const now = core.trim.Ctx.init(&instance.p, &instance.r.f);
    const chord = params_mod.references(aircraft)[1];
    return .{ .mass = now.m, .center_percent = 100 * (params_mod.macLeadingEdge(aircraft) - now.rcg[0]) / chord };
}

/// uma etapa da rodada
const Phase = enum { search, fly, finish, done };

/// uma massa testada no MTOW
const MtowCase = struct {
    fraction: f64,
    mass: f64,
    best: takeoff_opt.Result,
    center_x: f64,
    tried: []takeoff_opt.Result,
};

/// um x_CG terminado: o MTOW dele (nulo: não decola nem com a menor massa), o caso do MTOW, as massas testadas e o VLM
const CenterResult = struct {
    percent: f64,
    center_x: f64,
    mtow: ?f64,
    best: MtowCase,
    cases: []const MtowCase,
    vlm: ?core.vlm.Derivatives,
    simulations: usize,
};

/// uma curva testada
const TurnCase = struct { speed: f64, turn: analysis.Turn, rows: []const types.LogRow };

const RunState = struct {
    /// as tabelas do documento aberto (`Tables`), lidas no começo da rodada
    tables: *Tables = undefined,
    memory: std.mem.Allocator = undefined,
    mode: Mode = .mission,
    aircraft: Aircraft = .{}, // o avião da rodada (o percurso da tabela, a rajada do formulário)
    loading: Loading = .{},
    calibrated: *core.runner.Instance = undefined,
    info: params_mod.Info = .{},
    refs: flightplots.Refs = .{},
    x_warning: f64 = 60,
    z_warning: f64 = 1,
    search: takeoff_opt.Search = .direct,
    // a busca direta: a decolagem que passou na maior massa até agora (o comando que a próxima massa repete), as voltas
    // que melhoram o comando e sobem a massa, e a volta de agora
    known: ?struct { result: takeoff_opt.Result, mass: f64 } = null,
    command_rounds: usize = 3,
    search_step: f64 = 0.004, // passo da simulação na busca (s); a decolagem mostrada usa o passo do avião
    tolerance: f64 = 0,
    takeoff_settings: takeoff_opt.Settings = .{},
    mass_steps: usize = 9, // bisseções na massa, entre o mínimo e o máximo da tabela
    vlm_grid: core.vlm.Grid = .{ .chordwise = 4, .spanwise = 2 }, // malha do VLM em cada x_CG
    vlm_max_panels: usize = 1200,
    refinement: Refinement = .{},
    hand_trigger: ?[2]f64 = null, // (s, δe) digitados
    phase: Phase = .search,
    notes: std.ArrayList([]const u8) = .empty,
    checks: std.ArrayList(simulation.Check) = .empty,
    summary: std.ArrayList([2][]const u8) = .empty,
    figures: simulation.Figures = undefined,
    // decolagem
    best: ?takeoff_opt.Result = null,
    tried: []takeoff_opt.Result = &.{},
    // missão
    flight: *core.runner.Instance = undefined,
    legs: []Leg = &.{},
    events: []model.MissionEvent = &.{},
    leg_names: []const []const u8 = &.{},
    first: usize = 0,
    stop_at: usize = 0,
    current: usize = 0,
    log: std.ArrayList(types.LogRow) = .empty,
    status: ?core.runner.Status = null,
    radii: std.ArrayList(struct { []const u8, f64 }) = .empty,
    drop_leg: ?usize = null,
    aim: bool = false,
    // curvas
    speeds: []const f64 = &.{},
    turns: std.ArrayList(TurnCase) = .empty,
    turn_index: usize = 0,
    // decolagem: os x_CG (x do corpo e % CMA), o de agora, os terminados e o VLM em cada um
    centers: []const f64 = &.{},
    center_percents: []const f64 = &.{},
    center_source: CenterSource = .aircraft,
    center_index: usize = 0,
    center_results: std.ArrayList(CenterResult) = .empty,
    center_vlm: []const core.vlm.Derivatives = &.{},
    center_searches: []CenterSearch = &.{},
    center_z: ?f64 = null, // o z do CG da busca (corpo); null: o do avião
    map: ?simulation.TakeoffMap = null,
    map_settings: MapSettings = .{},
    map_started: bool = false,
    total_simulations: usize = 0,
    finished: bool = false,
    cases: std.ArrayList(MtowCase) = .empty,
    bisection: struct { interval: core.optim.scalar.Bisection = .{ .low = 0, .high = 1 }, round: usize = 0, round_start: f64 = -1, best: ?usize = null, mtow_fraction: ?f64 = null, stage: enum { low, high, bisect, refine, mission, done } = .low } = .{},
    // a busca do MTOW em duas fases: só a decolagem até achar a massa; depois a missão inteira nela. Se a missão
    // não completa, a bisseção volta com "decola e completa a missão" como critério
    with_mission: bool = false,
    mtow_by_mission: bool = false, // a missão inteira também limita o MTOW (senão só a decolagem até o obstáculo)
    simulations: usize = 0, // decolagens e missões voadas na busca do x_CG de agora (o limite é `simulation_limit`)
    // estudo: os valores da variável e o MTOW de cada um (NaN: não decola nem com a menor massa)
    study: struct {
        variable: StudyVariable = .tilt,
        base: Aircraft = .{},
        values: []const f64 = &.{},
        index: usize = 0,
        mtow: std.ArrayList(f64) = .empty,
        run_length: std.ArrayList(f64) = .empty,
    } = .{},
};

fn startRun(run: *simulation.Run, state: *RunState, values: simulation.Values) simulation.Error!void {
    const memory = run.memory();
    state.tables = try run.workspace.tables(Tables);
    state.memory = memory;
    state.mode = Mode.named(values.text("mode", Mode.mission.label()));
    state.x_warning = values.number("x_warning", run.aircraft.airfield.x_warning);
    state.z_warning = values.number("z_warning", run.aircraft.airfield.z_warning);
    state.search = takeoff_opt.Search.named(values.text("busca", takeoff_opt.search_labels[0]));
    state.tolerance = values.number("tolerancia", 0) / 100;
    state.takeoff_settings = .{
        .grid_points = @intFromFloat(@round(values.number("grade_pontos", 8))),
        .position_tolerance = values.number("janela_tolerancia", 0.25),
        .x_error = values.number("x_erro", 0),
        .z_error = values.number("z_erro", 0),
        .coordinate_rounds = @intFromFloat(@round(values.number("coordenadas_voltas", 2))),
        .angle_tolerance = values.number("angulo_tolerancia", 0.25),
    };
    state.mass_steps = @intFromFloat(@round(values.number("massa_passos", 9)));
    state.map_settings = .of(values);
    state.search_step = values.number("busca_passo", 4) / 1000;
    state.command_rounds = @intFromFloat(@round(values.number("comando_voltas", 3)));
    state.mtow_by_mission = std.mem.eql(u8, values.text("mtow_por", mtow_labels[0]), mtow_labels[1]);
    state.refinement = .of(values);
    applyTakeoffLists(&state.takeoff_settings, values);
    state.vlm_grid = .{ .chordwise = @intFromFloat(@round(values.number("vlm_corda", 4))), .spanwise = @intFromFloat(@round(values.number("vlm_envergadura", 2))) };
    state.vlm_max_panels = @intFromFloat(@round(values.number("vlm_paineis", 1200)));
    if (std.mem.eql(u8, values.text("trigger", ""), trigger_labels[1]))
        state.hand_trigger = .{ values.number("s_hand", run.aircraft.takeoff.sR), values.number("de_hand", run.aircraft.takeoff.de1) };
    state.aircraft = run.aircraft.*;
    const airfield = &state.aircraft.airfield;
    airfield.takeoff_from = if (std.mem.eql(u8, values.text("partida", airfield.takeoff_from), departure_labels[1])) "mesa" else "chão";
    airfield.table_length = values.number("mesa_comprimento", airfield.table_length);
    airfield.table_height = values.number("mesa_altura", airfield.table_height);
    if (state.mode == .mission) try applyTable(state.tables, memory, &state.aircraft, values);
    // a massa do voo: a do avião, o MTOW salvo desta pista ou a digitada
    if (state.mode != .takeoff and state.mode != .study) {
        const source = values.text("mass_source", mass_labels[0]);
        if (std.mem.eql(u8, source, mass_labels[1])) {
            const saved = savedFor(state.tables, run.aircraft, state.x_warning, state.z_warning) orelse {
                run.fail("ainda não há MTOW salvo para x_warning = {d} m e z_warning = {d} m: rode antes a Decolagem com esta pista", .{ state.x_warning, state.z_warning });
                return error.Failed;
            };
            state.loading = saved.loading;
        } else if (std.mem.eql(u8, source, mass_labels[2])) state.loading = .{ .mass = values.number("mass_hand", 0) };
    }
    state.calibrated = try memory.create(core.runner.Instance);
    state.calibrated.* = .{};
    var diagnosis: model.Diag = .{};
    state.info = calibrateWith(&state.aircraft, state.calibrated, state.loading, &diagnosis) catch |err| {
        run.fail("o avião não montou no núcleo: {s} ({s})", .{ diagnosis.text(), @errorName(err) });
        return err;
    };
    state.refs = refsOf(&state.aircraft, state.info, state.x_warning, state.z_warning);
    state.figures = try simulation.Figures.init(memory, try plotsFor(memory, state.mode, &state.aircraft));
    switch (state.mode) {
        .mission => try startMission(run, state, values),
        .turns => {
            var buffer: [16]f64 = undefined;
            state.speeds = try memory.dupe(f64, values.numbers("V_list", &buffer, &.{ 13, 15, 17 }));
        },
        .takeoff, .study => {
            state.tables.masses.sync(run.aircraft);
            // a Decolagem testa a faixa do CG; o estudo, só o x_CG do avião
            var percents: []const f64 = &.{};
            if (state.mode == .takeoff) {
                const found = try centerPercents(memory, run.workspace, run.aircraft, onlyNow(values));
                percents = found.values;
                state.center_source = found.source;
            }
            if (percents.len == 0) percents = try memory.dupe(f64, &.{if (baseline(&state.aircraft)) |known| known.center_percent else 25});
            state.center_percents = percents;
            const leading = params_mod.macLeadingEdge(&state.aircraft);
            const chord = params_mod.references(&state.aircraft)[1];
            const centers = try memory.alloc(f64, percents.len);
            for (percents, centers) |percent, *x| x.* = leading - percent / 100 * chord;
            state.centers = centers;
            if (state.mode == .takeoff) state.center_vlm = vlmAtCenters(memory, &state.aircraft, centers, state.vlm_grid, state.vlm_max_panels) catch &.{};
            if (state.mode == .study) try startStudy(run, state, values);
        },
    }
    if (state.loading.mass != null and state.mode != .takeoff and state.mode != .study)
        try state.checks.append(memory, .{ .status = .info, .item = "massa do voo", .value = try printed(memory, "{d:.2} kg", .{state.info.mass}), .criterion = values.text("mass_source", ""), .group = "Massa" });
}

/// fill, a massa do voo, configure e a calibração do piloto (`calibrate` do Python, com a massa da variante)
fn calibrateWith(aircraft: *const Aircraft, instance: *core.runner.Instance, loading: Loading, diagnosis: *model.Diag) !params_mod.Info {
    try params_mod.fill(aircraft, &instance.p, diagnosis);
    loading.apply(&instance.p);
    try core.runner.configure(instance);
    return params_mod.calibrate(aircraft, instance, diagnosis);
}

/// configura `instance` para voar `aircraft` com o piloto já calibrado e a massa do voo
fn configureFlight(aircraft: *const Aircraft, instance: *core.runner.Instance, autopilot: types.Autopilot, loading: Loading) !void {
    var diagnosis: model.Diag = .{};
    try params_mod.fill(aircraft, &instance.p, &diagnosis);
    loading.apply(&instance.p);
    instance.p.ap = autopilot;
    try core.runner.configure(instance);
}

fn refsOf(aircraft: *const Aircraft, info: params_mod.Info, x_warning: f64, z_warning: f64) flightplots.Refs {
    var refs: flightplots.Refs = .{
        .stall_speed = info.Vs,
        .alpha_stall_deg = info.alpha_stall_deg,
        .lift_limit = aircraft.autopilot.kCL,
        .handover_height = aircraft.takeoff.ht,
        .x_warning = x_warning,
        .z_warning = z_warning,
        .landing_max = aircraft.airfield.landing_max,
        .load_limit = aircraft.performance.load_factor,
    };
    // θ em que a cauda toca o chão: a reta das rodas principais até o patim
    var wheels: [model.limits.gear_legs]model.PlacedWheel = undefined;
    var main: ?[2]f64 = null;
    var skid: ?[2]f64 = null;
    for (wheels[0..aircraft.gear.placed(&wheels)]) |placed| {
        if (main == null and placed.kind == .main) main = .{ placed.wheel.x, placed.wheel.z };
        if (skid == null and placed.kind == .skid) skid = .{ placed.wheel.x, placed.wheel.z };
    }
    if (main != null and skid != null and main.?[0] > skid.?[0]) refs.tail_angle_deg = std.math.atan2(main.?[1] - skid.?[1], main.?[0] - skid.?[0]) * deg;
    return refs;
}

/// o percurso da tabela e a rajada do formulário no avião da rodada
fn applyTable(tables: *Tables, memory: std.mem.Allocator, aircraft: *Aircraft, values: simulation.Values) !void {
    tables.legs.sync(aircraft);
    const legs = try memory.dupe(Leg, tables.legs.slice());
    var events: std.ArrayList(model.MissionEvent) = .empty;
    for (aircraft.mission.events) |event| if (!std.mem.eql(u8, event.kind, "gust") and event.leg < legs.len) try events.append(memory, event);
    for (tables.legs.gusts[0..tables.legs.count], 0..) |gust, k| if (gust) |at| try events.append(memory, .{ .kind = "gust", .leg = @intCast(k), .s = at });
    aircraft.mission.legs = legs;
    aircraft.mission.events = events.items;
    const environment = &aircraft.environment;
    const before = gustVector(environment.*);
    environment.gust = values.toggle("gust_on", environment.gust);
    environment.gust_U = try memory.dupe(f64, &.{ before[0], values.number("gust_side", before[1]), -values.number("gust_up", -before[2]) });
    environment.gust_T = values.number("gust_T", environment.gust_T);
}

fn printed(memory: std.mem.Allocator, comptime format: []const u8, args: anytype) ![]const u8 {
    return std.fmt.allocPrint(memory, format, args);
}

fn advanceRun(run: *simulation.Run, state: *RunState) simulation.Error!bool {
    switch (state.mode) {
        .takeoff => return advanceCenters(run, state),
        .mission => return advanceMission(run, state),
        .turns => return advanceTurns(run, state),
        .study => return advanceStudy(run, state),
    }
}

// ------------------------------------------------------------------ decolagem

/// a decolagem com o acionamento otimizado para a pista ou o digitado (avaliado uma vez)
fn chooseTakeoff(state: *RunState, aircraft: *const Aircraft, loading: Loading) !takeoff_opt.Outcome {
    return searchTakeoff(state, aircraft, loading, true);
}

/// a decolagem numa massa: `refine` falso só procura um acionamento que passa (a bisseção do MTOW), verdadeiro
/// procura o melhor
fn searchTakeoff(state: *RunState, aircraft: *const Aircraft, loading: Loading, refine: bool) !takeoff_opt.Outcome {
    var diagnosis: model.Diag = .{};
    // as decolagens voam numa memória só desta massa, solta no fim; ficam só as testadas
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer scratch.deinit();
    var takeoffs = try takeoff_opt.Takeoffs.init(scratch.allocator(), aircraft, state.calibrated.p.ap, state.x_warning, state.z_warning, 0.01, &diagnosis);
    takeoffs.settings = state.takeoff_settings;
    loading.apply(&takeoffs.instance.p);
    try core.runner.configure(takeoffs.instance);
    takeoffs.takeoff = takeoffs.instance.p.takeoff;
    if (state.hand_trigger) |chosen| {
        const result = try takeoffs.evaluate(if (takeoffs.control != null) chosen[0] else null, chosen[1], null);
        const tried = try state.memory.dupe(takeoff_opt.Result, &.{result});
        return .{ .best = result, .tried = tried };
    }
    if (state.search == .direct) {
        takeoffs.settings.stop_when_decided = true;
        takeoffs.instance.p.dt = @max(state.search_step, takeoffs.instance.p.dt);
        const mass = loading.mass orelse state.info.mass;
        var outcome: ?takeoff_opt.Outcome = null;
        if (state.known) |known| {
            const again = try takeoff_opt.repeat(&takeoffs, known.result, mass / known.mass);
            // na bisseção, uma decolagem por massa; só a menor massa procura o comando de novo
            if (again.best.ok or (state.bisection.stage != .low and !refine)) outcome = again;
        }
        if (outcome == null) outcome = try takeoff_opt.feasible(&takeoffs, .direct, 0);
        if (refine) outcome = try takeoff_opt.improve(&takeoffs, outcome.?);
        if (outcome.?.best.ok) state.known = .{ .result = outcome.?.best, .mass = mass };
        return .{ .best = outcome.?.best, .tried = try state.memory.dupe(takeoff_opt.Result, outcome.?.tried) };
    }
    const outcome = if (refine) try takeoff_opt.optimize(&takeoffs, state.search, state.tolerance) else try takeoff_opt.feasible(&takeoffs, state.search, state.tolerance);
    return .{ .best = outcome.best, .tried = try state.memory.dupe(takeoff_opt.Result, outcome.tried) };
}

/// a decolagem escolhida voada de novo com o registro fino (0,005 s), para os gráficos
fn loggedTakeoff(state: *RunState, aircraft: *const Aircraft, loading: Loading, best: takeoff_opt.Result) !struct { result: takeoff_opt.Result, rows: []const types.LogRow } {
    var diagnosis: model.Diag = .{};
    var takeoffs = try takeoff_opt.Takeoffs.init(state.memory, aircraft, state.calibrated.p.ap, state.x_warning, state.z_warning, 0.005, &diagnosis);
    takeoffs.settings = state.takeoff_settings;
    loading.apply(&takeoffs.instance.p);
    try core.runner.configure(takeoffs.instance);
    takeoffs.takeoff = takeoffs.instance.p.takeoff;
    const position: ?f64 = if (takeoffs.control != null) best.position else null;
    const hold: ?f64 = if (std.math.isFinite(best.hold)) best.hold else null;
    const result = try takeoffs.evaluate(position, best.deflection, hold);
    return .{ .result = result, .rows = try state.memory.dupe(types.LogRow, takeoffs.log.items) };
}

/// as decolagens testadas: uma linha por deflexão, ○ as que passam e × as que não, a estrela na escolhida
fn optimizationSeries(state: *RunState, tried: []const takeoff_opt.Result, best: takeoff_opt.Result) !void {
    const memory = state.memory;
    const figures = state.figures;
    const colors = [_][]const u8{ "#1f77b4", "#2ca02c", "#ff7f0e", "#9467bd", "#8c564b", "#17becf" };
    var levels: std.ArrayList(f64) = .empty;
    for (tried) |result| {
        for (levels.items) |known| {
            if (known == result.deflection) break;
        } else try levels.append(memory, result.deflection);
    }
    std.mem.sort(f64, levels.items, {}, std.sort.asc(f64));
    var finite_max = state.x_warning;
    for (tried) |result| if (std.math.isFinite(result.takeoff_point)) {
        finite_max = @max(finite_max, result.takeoff_point);
    };
    const ceiling = 1.15 * finite_max; // "não decolou": desenhado no alto do gráfico
    for (levels.items, 0..) |level, i| {
        var chosen: std.ArrayList(takeoff_opt.Result) = .empty;
        for (tried) |result| if (result.deflection == level and std.math.isFinite(result.position)) try chosen.append(memory, result);
        if (chosen.items.len == 0) continue;
        std.mem.sort(takeoff_opt.Result, chosen.items, {}, struct {
            fn less(_: void, left: takeoff_opt.Result, right: takeoff_opt.Result) bool {
                return left.position < right.position;
            }
        }.less);
        const color = colors[i % colors.len];
        var xs: std.ArrayList(f64) = .empty;
        var ys: std.ArrayList(f64) = .empty;
        var pass_x: std.ArrayList(f64) = .empty;
        var pass_y: std.ArrayList(f64) = .empty;
        var fail_x: std.ArrayList(f64) = .empty;
        var fail_y: std.ArrayList(f64) = .empty;
        var any_ok = false;
        for (chosen.items) |result| {
            const y = if (std.math.isFinite(result.takeoff_point)) result.takeoff_point else ceiling;
            try xs.append(memory, result.position);
            try ys.append(memory, y);
            if (result.ok) {
                any_ok = true;
                try pass_x.append(memory, result.position);
                try pass_y.append(memory, y);
            } else {
                try fail_x.append(memory, result.position);
                try fail_y.append(memory, y);
            }
        }
        const label = try printed(memory, "δe = {d}°{s}", .{ level, if (any_ok) "" else " (nenhum ponto passa; no alto: não decolou)" });
        try figures.curve("op", .{ .name = label, .x = xs.items, .y = ys.items, .color = color, .width = 1 });
        try figures.curve("op", .{ .name = "passa", .x = pass_x.items, .y = pass_y.items, .color = color, .marker = "o", .size = 9, .legend = false });
        try figures.curve("op", .{ .name = "não passa", .x = fail_x.items, .y = fail_y.items, .color = color, .marker = "x", .size = 11, .legend = false });
    }
    try figures.guide("op", .{ .name = try printed(memory, "x_warning ({d} m)", .{state.x_warning}), .value = state.x_warning, .vertical = false, .color = "#d62728", .width = 3 });
    if (std.math.isFinite(best.position) and std.math.isFinite(best.takeoff_point))
        try figures.curve("op", .{ .name = try printed(memory, "★ escolhido: {d:.1} m, δe = {d}°", .{ best.position, best.deflection }), .x = try memory.dupe(f64, &.{best.position}), .y = try memory.dupe(f64, &.{best.takeoff_point}), .color = "#ffcc00", .marker = "star", .size = 24 });
}

/// os gráficos da decolagem: a janela na pista, os ângulos, os coeficientes no tempo e a trajetória
fn takeoffSeries(state: *RunState, rows: []const types.LogRow, events: types.Events) !void {
    const memory = state.memory;
    const aircraft = &state.aircraft;
    const flight = try flightplots.Flight.init(memory, rows, events, &.{ "decolagem", "cruzeiro" });
    try flightplots.takeoffWindow(state.figures, flight, state.refs, tableEdge(aircraft));
    try flightplots.takeoffAngles(state.figures, flight, wingIncidence(aircraft), state.refs.alpha_stall_deg + wingIncidence(aircraft));
    try flightplots.takeoffTime(state.figures, flight, aircraft.environment.rho, params_mod.references(aircraft)[0]);
    try flightplots.trajectory(state.figures, flight, null);
}

fn tableEdge(aircraft: *const Aircraft) ?f64 {
    return if (std.mem.eql(u8, aircraft.airfield.takeoff_from, "mesa")) aircraft.airfield.table_length else null;
}

fn wingIncidence(aircraft: *const Aircraft) f64 {
    const wing = params_mod.firstSurface(aircraft, "wing") orelse return 0;
    return wing.incidence;
}

fn takeoffChecks(state: *RunState, aircraft: *const Aircraft, best: takeoff_opt.Result) !void {
    const memory = state.memory;
    const group = "Pista";
    const inside = best.x_excess == 0;
    try state.checks.append(memory, .{
        .status = if (inside) .ok else .falha,
        .item = "x_warning: decolou dentro da pista",
        .value = if (!std.math.isFinite(best.takeoff_point)) "não decolou" else try printed(memory, "n_dec = {d:.1} m", .{best.takeoff_point}),
        .criterion = try printed(memory, "≤ {d} m", .{state.x_warning}),
        .why = if (inside) "" else try printed(memory, "passou {d:.1} m do comprimento de pista", .{best.x_excess}),
        .fix = if (inside) "" else "menos massa, mais tração, mais C_Lmax ou mais área de asa",
        .group = group,
    });
    const high_enough = best.z_short == 0;
    try state.checks.append(memory, .{
        .status = if (high_enough) .ok else .falha,
        .item = "z_warning: altura que conta como decolado",
        .value = try printed(memory, "menor altura depois de sair do chão: {d:.2} m", .{best.lowest}),
        .criterion = try printed(memory, "z_warning = {d} m", .{state.z_warning}),
        .why = if (high_enough) "" else try printed(memory, "faltaram {d:.2} m", .{best.z_short}),
        .fix = if (high_enough) "" else "aciona o profundor antes ou com mais deflexão; mesa mais longa",
        .group = group,
    });
    if (takeoff_opt.pitchControl(aircraft)) |control| {
        try state.checks.append(memory, .{
            .status = .info,
            .item = try printed(memory, "acionamento do {s}", .{control}),
            .value = try printed(memory, "em {d:.1} m, deflexão {d}°", .{ best.position, best.deflection }),
            .criterion = try printed(memory, "máx. {d}°", .{aircraft.autopilot.de_max}),
            .why = if (best.ok) "a maior deflexão que funciona; ponto com a maior folga até o x_warning" else "nenhum ponto passou: este é o menos ruim",
            .fix = if (best.ok) "copie para Configuração → Decolagem (sR, de1)" else "",
            .group = group,
        });
        if (std.math.isFinite(best.hold)) try state.checks.append(memory, .{
            .status = .info,
            .item = "profundor segurado na corrida",
            .value = try printed(memory, "{d}° (pica) até o acionamento", .{best.hold}),
            .criterion = "—",
            .why = "com o profundor neutro o avião saía do chão antes de ter velocidade de voo (motor inclinado ou EH que cabra muito)",
            .fix = "Configuração → Decolagem (de0)",
            .group = group,
        });
    } else try state.checks.append(memory, .{ .status = .info, .item = "sem comando de arfagem", .value = "decola sozinha", .criterion = "—", .why = "a aeronave não tem profundor/elevon: não há acionamento a otimizar", .group = group });
}

// ------------------------------------------------------------------ missão

fn startMission(run: *simulation.Run, state: *RunState, values: simulation.Values) !void {
    const memory = state.memory;
    const aircraft = &state.aircraft;
    state.tables.checkpoints.sync(run.aircraft);
    state.legs = try memory.dupe(Leg, aircraft.mission.legs);
    state.events = try memory.dupe(model.MissionEvent, aircraft.mission.events);
    const names = try memory.alloc([]const u8, state.legs.len);
    for (state.legs, names) |leg, *leg_name| leg_name.* = leg.name;
    state.leg_names = names;
    const count = state.legs.len;
    const start = values.text("start", "chão");
    const until = values.text("until", end_label);
    state.first = 0;
    if (std.mem.startsWith(u8, start, "início: ")) {
        for (names, 0..) |leg_name, k| if (std.mem.eql(u8, leg_name, start["início: ".len..])) {
            state.first = k;
        };
    }
    state.stop_at = count;
    if (std.mem.startsWith(u8, until, "fim: ")) {
        for (names, 0..) |leg_name, k| if (std.mem.eql(u8, leg_name, until["fim: ".len..])) {
            state.stop_at = k + 1;
        };
    }
    if (state.stop_at <= state.first) state.stop_at = count;
    for (state.events) |event| if (std.mem.eql(u8, event.kind, "drop") and aircraft.payload.enabled and event.leg >= 0) {
        state.drop_leg = @intCast(event.leg);
    };
    state.aim = aircraft.payload.aim and state.drop_leg != null;
    if (state.first > 0 and state.tables.checkpoints.get(state.first) != null) state.phase = .fly;
}

/// o avião da rodada com o percurso e os eventos de agora
fn currentPlane(state: *RunState) Aircraft {
    var plane = state.aircraft;
    plane.mission.legs = state.legs;
    plane.mission.events = state.events;
    return plane;
}

/// o percurso mudou (raio automático, ponto de soltura): configura de novo e volta ao checkpoint
fn reconfigure(state: *RunState, back_to: *const Snapshot) !void {
    const plane = currentPlane(state);
    try configureFlight(&plane, state.flight, state.calibrated.p.ap, state.loading);
    state.flight.r = back_to.*;
}

fn advanceMission(run: *simulation.Run, state: *RunState) simulation.Error!bool {
    const memory = state.memory;
    const count = state.legs.len;
    switch (state.phase) {
        .search => {
            run.say("otimizando o acionamento do profundor", .{});
            const outcome = try chooseTakeoff(state, &state.aircraft, state.loading);
            state.best = outcome.best;
            state.tried = outcome.tried;
            try optimizationSeries(state, outcome.tried, outcome.best);
            if (takeoff_opt.pitchControl(&state.aircraft) != null and std.math.isFinite(outcome.best.position)) {
                state.aircraft.takeoff.sR = outcome.best.position;
                state.aircraft.takeoff.de1 = outcome.best.deflection;
                if (std.math.isFinite(outcome.best.hold)) state.aircraft.takeoff.de0 = outcome.best.hold;
            }
            try takeoffChecks(state, &state.aircraft, outcome.best);
            state.phase = .fly;
            return false;
        },
        .fly => {
            if (state.current == 0 and state.status == null) try beginFlight(run, state);
            const k = state.current;
            if (k + 1 <= @min(state.stop_at, count - 1)) {
                run.say("etapa: {s}", .{state.leg_names[k]});
                run.progress = @floatCast(@as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(@max(count, 1))));
                try prepareLeg(state, k);
                const outcome = try runner.fly(state.flight, .{ .segment = @intCast(k + 1) }, memory, &state.log);
                state.status = outcome.status;
                if (outcome.status != .stopped) {
                    state.phase = .finish;
                    return false;
                }
                state.tables.checkpoints.put(k + 1, state.flight);
                state.current += 1;
                return false;
            }
            if (state.stop_at == count and (state.status == null or state.status.? == .stopped)) {
                try prepareLeg(state, k);
                run.say("etapa: {s}", .{state.leg_names[count - 1]});
                const outcome = try runner.fly(state.flight, .{}, memory, &state.log);
                state.status = outcome.status;
            }
            state.phase = .finish;
            return false;
        },
        .finish => {
            try finishMission(state);
            state.phase = .done;
            run.progress = 1;
            return true;
        },
        .done => return true,
    }
}

/// o começo do voo: do checkpoint da etapa pedida ou do chão (voando até ela sem registro, se preciso)
fn beginFlight(run: *simulation.Run, state: *RunState) !void {
    state.flight = try state.memory.create(core.runner.Instance);
    state.flight.* = .{};
    const plane = currentPlane(state);
    try configureFlight(&plane, state.flight, state.calibrated.p.ap, state.loading);
    const first = state.first;
    if (first > 0) if (state.tables.checkpoints.get(first)) |snapshot| {
        state.flight.r = snapshot.*;
        state.current = first;
        state.status = .stopped;
        return;
    };
    try core.runner.resetGround(state.flight);
    state.tables.checkpoints.put(0, state.flight);
    if (first > 0) {
        try state.notes.append(state.memory, try printed(state.memory, "não havia checkpoint no início de '{s}': voou do chão até lá e salvou", .{state.leg_names[first]}));
        for (0..first) |k| {
            run.say("chegando em '{s}': {s}", .{ state.leg_names[first], state.leg_names[k] });
            const outcome = try runner.fly(state.flight, .{ .segment = @intCast(k + 1) }, state.memory, null);
            if (outcome.status != .stopped) {
                run.fail("o voo terminou ({s}) em '{s}', antes de chegar em '{s}'", .{ runner.statusName(outcome.status), state.leg_names[k], state.leg_names[first] });
                return error.Failed;
            }
            state.tables.checkpoints.put(k + 1, state.flight);
        }
    }
    state.current = first;
    state.status = .stopped;
}

/// antes da etapa k: o raio automático da curva e o ponto de soltura da LAPES (do checkpoint)
fn prepareLeg(state: *RunState, k: usize) !void {
    const snapshot = state.tables.checkpoints.get(k) orelse return;
    const memory = state.memory;
    const leg = state.legs[k];
    if (std.mem.eql(u8, leg.kind, "turn") and leg.radius <= 0) {
        const chosen = try autoTurn(state, k, snapshot);
        state.legs[k].radius = chosen.radius;
        const ok = chosen.verdict == .ok;
        try state.checks.append(memory, .{
            .status = if (ok) .info else .atencao,
            .item = try printed(memory, "raio automático — {s}", .{leg.name}),
            .value = try printed(memory, "R = {d:.1} m", .{chosen.radius}),
            .criterion = "menor raio que a aeronave faz",
            .why = if (ok) "" else try printed(memory, "nenhum raio testado passou ({s}); usou o maior", .{chosen.verdict.text()}),
            .fix = if (ok) "" else "mais velocidade nessa curva",
            .group = "Curvas",
        });
        try state.radii.append(memory, .{ leg.name, chosen.radius });
        try reconfigure(state, snapshot);
    }
    if (state.aim and state.drop_leg.? == k) {
        try aimDrop(state, k, snapshot);
        try reconfigure(state, snapshot);
        state.aim = false;
    }
}

/// o raio da curva k automático: do checkpoint, testa raios do φ máx. do piloto para baixo e fica com o menor que passa
fn autoTurn(state: *RunState, k: usize, snapshot: *const Snapshot) !struct { radius: f64, verdict: analysis.TurnVerdict } {
    const memory = state.memory;
    const segment = state.flight.p.seg[k];
    const speed = @max(segment.V0, segment.V1);
    const climbs = @abs(segment.h1 - segment.h0) > 0.5;
    var best: ?f64 = null;
    var largest: f64 = 0;
    var last_verdict: analysis.TurnVerdict = .never_reached;
    const instance = try memory.create(core.runner.Instance);
    var rows: std.ArrayList(types.LogRow) = .empty;
    for (state.refinement.auto_fractions[0..state.refinement.auto_fraction_count]) |fraction| {
        const radius = @round(autoRadius(speed, state.aircraft.autopilot.phimax * fraction) * 10) / 10;
        largest = @max(largest, radius);
        var plane = currentPlane(state);
        const legs = try memory.dupe(Leg, state.legs);
        legs[k].radius = radius;
        plane.mission.legs = legs;
        instance.* = .{};
        try configureFlight(&plane, instance, state.calibrated.p.ap, state.loading);
        instance.r = snapshot.*;
        rows.clearRetainingCapacity();
        const length = instance.p.seg[k].L;
        _ = try runner.fly(instance, .{ .segment = @intCast(k + 1), .time = snapshot.t + 20 + 3 * length / @max(speed, 1) }, memory, &rows);
        var turn = try analysis.evaluateTurn(memory, rows.items, instance.p.seg[k], k, radius, state.info.Vs, state.aircraft.autopilot.kCL, state.refinement.criteria);
        if (climbs and turn.verdict == .loses_height) { // curva que sobe ou desce: a altura não conta
            turn.ok = true;
            turn.verdict = .ok;
        }
        last_verdict = turn.verdict;
        if (turn.ok and (best == null or radius < best.?)) best = radius;
    }
    return if (best) |radius| .{ .radius = radius, .verdict = .ok } else .{ .radius = largest, .verdict = last_verdict };
}

/// o raio de uma curva nivelada a V com inclinação φ: R = V²/(g tan φ) (`auto_radius` do Python), pelo menos 3 m
fn autoRadius(speed: f64, bank_deg: f64) f64 {
    return @max(speed * speed / (g0 * @tan(bank_deg * rad)), 3.0);
}

/// a bisseção no ponto de soltura s (perna k) para a carga cair no alvo (n)
fn aimDrop(state: *RunState, k: usize, snapshot: *const Snapshot) !void {
    const memory = state.memory;
    const target = state.aircraft.payload.target_n;
    const length = state.flight.p.seg[k].L;
    // a soltura fica no mesmo lugar da lista: o checkpoint marca os eventos já feitos pela posição (`ev_done`)
    const drop_index = for (state.events, 0..) |event, index| {
        if (std.mem.eql(u8, event.kind, "drop")) break index;
    } else state.events.len;
    var history: std.ArrayList([2]f64) = .empty;
    const instance = try memory.create(core.runner.Instance);
    const Impact = struct {
        fn at(state_: *RunState, k_: usize, snapshot_: *const Snapshot, drop_index_: usize, instance_: *core.runner.Instance, position: f64, history_: *std.ArrayList([2]f64), target_: f64) !f64 {
            var plane = currentPlane(state_);
            plane.mission.events = try withDrop(state_.memory, state_.events, drop_index_, k_, position);
            instance_.* = .{};
            try configureFlight(&plane, instance_, state_.calibrated.p.ap, state_.loading);
            instance_.p.tmax = snapshot_.t + 300;
            instance_.r = snapshot_.*;
            var outcome = try runner.fly(instance_, .{ .segment = @intCast(k_ + 1) }, state_.memory, null);
            if (outcome.events.trel > 0 and outcome.events.pk_t <= 0) outcome = try runner.fly(instance_, .{ .time = instance_.r.t + 30 }, state_.memory, null); // a carga ainda no ar
            try history_.append(state_.memory, .{ position, outcome.events.pk_n });
            return outcome.events.pk_n - target_;
        }
    };
    const low = state.refinement.drop_low * length;
    const high = state.refinement.drop_high * length;
    const at_low = try Impact.at(state, k, snapshot, drop_index, instance, low, &history, target);
    const at_high = try Impact.at(state, k, snapshot, drop_index, instance, high, &history, target);
    var chosen: f64 = undefined;
    if (core.optim.scalar.SignBisection.init(low, high, at_low, at_high)) |found| {
        var search = found;
        for (0..state.refinement.drop_bisections) |_| {
            const middle = search.middle();
            search.update(middle, try Impact.at(state, k, snapshot, drop_index, instance, middle, &history, target));
        }
        chosen = search.middle();
    } else chosen = if (@abs(at_low) < @abs(at_high)) low else high;
    std.mem.sort([2]f64, history.items, {}, struct {
        fn less(_: void, left: [2]f64, right: [2]f64) bool {
            return left[0] < right[0];
        }
    }.less);
    const xs = try memory.alloc(f64, history.items.len);
    const ys = try memory.alloc(f64, history.items.len);
    for (history.items, xs, ys) |entry, *x, *y| {
        x.* = entry[0];
        y.* = entry[1];
    }
    try state.figures.curve("ls", .{ .name = "impacto da carga", .x = xs, .y = ys, .color = flightplots.payload_color, .marker = "o", .line = true, .size = 9 });
    try state.figures.guide("ls", .{ .name = "alvo", .value = target, .vertical = false, .color = "#000000", .dashed = true });
    try state.figures.curve("ls", .{ .name = "★ soltura escolhida", .x = try memory.dupe(f64, &.{chosen}), .y = try memory.dupe(f64, &.{interpolate(xs, ys, chosen)}), .color = "#ffcc00", .marker = "star" });
    state.events = try withDrop(memory, state.events, drop_index, k, chosen);
}

/// os eventos com a soltura na perna k, em s: no lugar da que havia (índice `drop_index`) ou no fim
fn withDrop(memory: std.mem.Allocator, events: []const model.MissionEvent, drop_index: usize, k: usize, position: f64) ![]model.MissionEvent {
    const count = if (drop_index < events.len) events.len else events.len + 1;
    const copy = try memory.alloc(model.MissionEvent, count);
    @memcpy(copy[0..events.len], events);
    copy[drop_index] = .{ .kind = "drop", .leg = @intCast(k), .s = position };
    return copy;
}

fn interpolate(xs: []const f64, ys: []const f64, at: f64) f64 {
    if (xs.len == 0) return std.math.nan(f64);
    if (at <= xs[0]) return ys[0];
    for (xs[1..], 1..) |x, k| if (x >= at) {
        const span = x - xs[k - 1];
        return if (span > 0) ys[k - 1] + (ys[k] - ys[k - 1]) * (at - xs[k - 1]) / span else ys[k];
    };
    return ys[ys.len - 1];
}

/// o ponto neutro de manche fixo na velocidade de cruzeiro: x_PN = c C_mα/C_Lα com os momentos em (0, 0, z_CG)
/// (`Probe.neutral_point`), em % da CMA a partir do bordo de ataque
fn neutralPercent(state: *RunState) f64 {
    const instance = state.calibrated;
    const params = &instance.p;
    var speed: f64 = 0;
    for (params.seg[0..@intCast(params.n_seg)]) |segment| if (segment.takeoff == 0 and segment.landing == 0) {
        speed = @max(speed, segment.V1);
    };
    if (speed <= 0) speed = 15;
    const now = core.trim.Ctx.init(params, &instance.r.f);
    const reference = core.vec.v3(.{ 0, 0, now.rcg[2] });
    const step = state.refinement.neutral_step * rad;
    const alpha = state.refinement.neutral_alpha * rad;
    const up = core.aero.coeffsEx(params, speed, alpha + step, 0, core.vec.v3(.{ 0, 0, 0 }), reference, core.vec.v3(.{ 0, 0, 0 }));
    const down = core.aero.coeffsEx(params, speed, alpha - step, 0, core.vec.v3(.{ 0, 0, 0 }), reference, core.vec.v3(.{ 0, 0, 0 }));
    const references = params_mod.references(&state.aircraft);
    const chord = references[1];
    const neutral = chord * (up.Cm - down.Cm) / (up.CL - down.CL);
    return 100 * (params_mod.macLeadingEdge(&state.aircraft) - neutral) / chord;
}

fn finishMission(state: *RunState) !void {
    const memory = state.memory;
    const aircraft = &state.aircraft;
    const rows = state.log.items;
    const events = if (state.status != null) state.flight.r.ev else types.Events{};
    const figures = state.figures;
    var target: ?[2]f64 = null;
    if (state.drop_leg != null) target = .{ aircraft.payload.target_n, aircraft.payload.target_e };
    var table: []analysis.StageRow = &.{};
    var battery: []flightplots.BatteryRow = &.{};
    if (rows.len > 0) {
        const flight = try flightplots.Flight.init(memory, rows, events, state.leg_names);
        try flightplots.trajectory(figures, flight, target);
        try flightplots.timeSeries(figures, flight, state.refs, aircraft.tanks.len);
        var north_low = std.math.inf(f64);
        var north_high = -std.math.inf(f64);
        var east_low = std.math.inf(f64);
        var east_high = -std.math.inf(f64);
        for (rows) |row| {
            north_low = @min(north_low, row.n);
            north_high = @max(north_high, row.n);
            east_low = @min(east_low, row.e);
            east_high = @max(east_high, row.e);
        }
        const extent = @max(@max(north_high - north_low, east_high - east_low), 10);
        try flightplots.aircraftGlyphs(figures, flight, glyph_step, @max(params_mod.references(aircraft)[2], extent / 35));
        var capacity: f64 = 0;
        for (aircraft.propulsion) |unit| if (unit.enabled) {
            capacity += unit.battery.capacity_mAh;
        };
        if (aircraft.shared_battery and aircraft.propulsion.len > 0) capacity = aircraft.propulsion[0].battery.capacity_mAh;
        battery = try flightplots.batteryByStage(figures, flight, capacity, state.refinement.peukert, state.refinement.rated_hours);
        try flightplots.cgSeries(figures, flight, params_mod.macLeadingEdge(aircraft), params_mod.references(aircraft)[1], neutralPercent(state), state.refinement.margin_min, state.refinement.margin_max);
        if (state.first == 0) {
            try flightplots.takeoffWindow(figures, flight, state.refs, tableEdge(aircraft));
            try flightplots.takeoffAngles(figures, flight, wingIncidence(aircraft), state.refs.alpha_stall_deg + wingIncidence(aircraft));
            if (state.best == null) { // a decolagem da configuração: julga pelo registro
                const verdict = takeoff_opt.judge(rows, events, state.x_warning, state.z_warning);
                try takeoffChecks(state, aircraft, .{ .position = aircraft.takeoff.sR, .deflection = aircraft.takeoff.de1, .takeoff_point = verdict.takeoff_point, .lowest = verdict.lowest, .x_excess = verdict.x_excess, .z_short = verdict.z_short, .ok = verdict.ok, .status = .completed, .events = events, .margin = 0 });
            }
        }
        try flightplots.landingWindow(figures, flight, state.refs, platformEdges(state));
        try flightplots.groundClearance(figures, flight);
        try flightplots.lapesWindow(figures, flight, if (target) |aim| aim[0] else null);
        table = try analysis.stageTable(memory, rows, events, state.leg_names, state.info.Vs);
    }
    const status_text = if (state.status) |status| runner.statusName(status) else "—";
    try missionChecks(state, events, table, state.status, state.stop_at == state.legs.len, target);
    const summary = &state.summary;
    const number = struct {
        fn of(memory_: std.mem.Allocator, value: f64) ![]const u8 {
            return std.fmt.allocPrint(memory_, "{d:.4}", .{value});
        }
    }.of;
    try summary.appendSlice(memory, &.{
        .{ "status", status_text },
        .{ "t_fim", try number(memory, events.tend) },
        .{ "energia_Wh", try number(memory, events.E) },
        .{ "n_saiu_do_chao", try number(memory, events.nLO) },
        .{ "n_toque", try number(memory, events.nTD) },
        .{ "n_parada", try number(memory, events.nStop) },
        .{ "impacto_carga_n", try number(memory, events.pk_n) },
        .{ "impacto_carga_e", try number(memory, events.pk_e) },
        .{ "CL_CLmax_max", try number(memory, events.ratio_mission) },
        .{ "I_pico", try number(memory, events.Ipeak) },
    });
    var saved: std.ArrayList(u8) = .empty;
    for (state.leg_names, 0..) |leg_name, k| if (state.tables.checkpoints.get(k) != null) {
        if (saved.items.len > 0) try saved.appendSlice(memory, ", ");
        try saved.print(memory, "missão: início de {s}", .{leg_name});
    };
    try summary.append(memory, .{ "checkpoints", saved.items });
    if (state.best) |best| {
        try summary.append(memory, .{ "acionamento_profundor_m", try number(memory, best.position) });
        try summary.append(memory, .{ "deflexao_graus", try number(memory, best.deflection) });
        try summary.append(memory, .{ "n_dec", try number(memory, best.takeoff_point) });
    }
    if (battery.len > 0) {
        for (battery) |line| try summary.append(memory, .{ try printed(memory, "consumo — {s}", .{line.name}), try printed(memory, "{d:.1} s, {d:.1} A, {d:.1} mAh, SOC no fim {d:.0} %", .{ line.duration, line.current_mean, line.charge_mAh, line.soc_end_percent }) });
        const total = battery[battery.len - 1];
        const enough = total.soc_end_percent > 20;
        try state.checks.append(memory, .{
            .status = if (enough) .ok else .falha,
            .item = "bateria ao fim do trecho",
            .value = try printed(memory, "SOC = {d:.0} % ({d:.0} mAh)", .{ total.soc_end_percent, total.charge_mAh }),
            .criterion = "> 20 % (Peukert)",
            .why = if (enough) "" else "a missão gasta quase toda a bateria",
            .fix = if (enough) "" else "bateria maior, menos tempo de voo ou menos corrente",
            .group = "Bateria",
        });
    }
    for (state.radii.items) |entry| try summary.append(memory, .{ try printed(memory, "raio automático — {s}", .{entry[0]}), try number(memory, entry[1]) });
    if (state.notes.items.len > 0) try summary.append(memory, .{ "observação", try std.mem.join(memory, "; ", state.notes.items) });
}

/// o começo e o fim (em n) da plataforma de pouso, quando o pouso é nela
fn platformEdges(state: *RunState) ?[2]f64 {
    if (!std.mem.eql(u8, state.aircraft.airfield.landing_on, "plataforma")) return null;
    const params = &state.flight.p;
    if (params.n_pad == 0) return null;
    const pad = params.pads[@intCast(params.n_pad - 1)];
    const end = pad.n0 + pad.L * @cos(pad.chi);
    return .{ @min(pad.n0, end), @max(pad.n0, end) };
}

fn missionChecks(state: *RunState, events: types.Events, table: []const analysis.StageRow, status: ?core.runner.Status, full: bool, target: ?[2]f64) !void {
    const memory = state.memory;
    const aircraft = &state.aircraft;
    const checks = &state.checks;
    const lift_limit = aircraft.autopilot.kCL;
    if (status == .crashed and events.tprop >= 0) {
        var diameter: f64 = 0;
        for (aircraft.propulsion) |unit| if (unit.enabled) {
            diameter = @max(diameter, unit.propeller.D);
        };
        try checks.append(memory, .{ .status = .falha, .item = "a hélice tocou o chão", .value = try printed(memory, "t = {d:.2} s, folga {d:.1} cm", .{ events.tprop, events.hpmin * 100 }), .criterion = "folga da ponta da pá > 0", .why = try printed(memory, "a ponta da pá (hélice de {d:.0}\") encostou no terreno", .{diameter / 0.0254}), .fix = "suba o motor, alongue o trem ou use uma hélice menor; veja a folga da pá no gráfico", .group = "Voo" });
    } else if (status == .crashed) {
        try checks.append(memory, .{ .status = .falha, .item = "a aeronave caiu ou divergiu", .value = try printed(memory, "t = {d:.1} s", .{events.tend}), .criterion = "terminar o voo", .why = "a simulação parou abaixo do terreno, capotada ou com estado não finito", .fix = "veja a etapa em que o voo terminou nos gráficos (fundo colorido) e o C_L/C_Lmax dela", .group = "Voo" });
    }
    for (table) |line| {
        if (line.lift_ratio_max > lift_limit) try checks.append(memory, .{ .status = .falha, .item = try printed(memory, "margem de estol — {s}", .{line.name}), .value = try printed(memory, "C_L/C_Lmax = {d:.2}", .{line.lift_ratio_max}), .criterion = try printed(memory, "≤ {d:.2}", .{lift_limit}), .why = "a meia asa mais carregada passou do limite de sustentação nessa etapa", .fix = "aumente a velocidade da etapa, o raio da curva ou a área de asa", .group = "Etapas" });
        const ground = std.mem.eql(u8, line.name, "corrida no chão") or std.mem.eql(u8, line.name, "rolagem");
        if (!ground and line.speed_min_stall < 1.1) try checks.append(memory, .{ .status = .atencao, .item = try printed(memory, "velocidade mínima — {s}", .{line.name}), .value = try printed(memory, "V/V_s = {d:.2}", .{line.speed_min_stall}), .criterion = "≥ 1,1", .why = "a velocidade chegou perto da de estol", .fix = "peça mais velocidade nessa perna", .group = "Etapas" });
    }
    const field = aircraft.airfield;
    if (full and std.mem.eql(u8, field.landing_on, "plataforma") and events.tTD > 0) {
        const on_top = field.platform_height - events.hgnd_td <= 1e-6;
        try checks.append(memory, .{ .status = if (on_top) .ok else .falha, .item = "pouso em cima da plataforma", .value = try printed(memory, "terreno no toque: {d:.2} m", .{events.hgnd_td}), .criterion = try printed(memory, "= {d} m", .{field.platform_height}), .why = if (on_top) "" else "tocou fora da plataforma", .fix = if (on_top) "" else "mude o início/comprimento da plataforma ou a folga do pouso", .group = "Pouso" });
    }
    if (target) |aim| if (events.pk_t > 0) {
        const miss = std.math.hypot(events.pk_n - aim[0], events.pk_e - aim[1]);
        try checks.append(memory, .{ .status = if (miss <= 5) .ok else .atencao, .item = "carga LAPES no alvo", .value = try printed(memory, "erro = {d:.1} m", .{miss}), .criterion = "≤ 5 m", .why = "distância entre o impacto da carga e o alvo configurado", .fix = "ligue 'procurar onde soltar' ou ajuste o evento de soltura", .group = "LAPES" });
    };
    if (full and events.tTD > 0 and events.completed != 0 and field.landing_max > 0) {
        const distance = events.nStop - events.nTD;
        try checks.append(memory, .{ .status = if (distance <= field.landing_max) .ok else .falha, .item = "distância de pouso (toque até parar)", .value = try printed(memory, "{d:.1} m", .{distance}), .criterion = try printed(memory, "≤ {d} m", .{field.landing_max}), .why = "rolagem depois do toque", .fix = "aproxime mais devagar ou aumente o atrito de frenagem", .group = "Pouso" });
    }
    try checks.append(memory, .{ .status = .info, .item = "energia gasta", .value = try printed(memory, "{d:.2} Wh", .{events.E}), .criterion = "—", .group = "Voo" });
}

// ------------------------------------------------------------------ curvas

fn advanceTurns(run: *simulation.Run, state: *RunState) simulation.Error!bool {
    const memory = state.memory;
    if (state.turn_index >= state.speeds.len) {
        try finishTurns(state);
        run.progress = 1;
        return true;
    }
    const speed = state.speeds[state.turn_index];
    run.say("V = {d} m/s: raios", .{speed});
    run.progress = @floatCast(@as(f64, @floatFromInt(state.turn_index)) / @as(f64, @floatFromInt(state.speeds.len)));
    const angle = state.refinement.turn_angle;
    var radii: std.ArrayList(f64) = .empty;
    for (state.refinement.turn_banks[0..state.refinement.turn_bank_count]) |bank| {
        const radius = @round(autoRadius(speed, bank) * 10) / 10;
        for (radii.items) |known| {
            if (known == radius) break;
        } else try radii.append(memory, radius);
    }
    std.mem.sort(f64, radii.items, {}, std.sort.asc(f64));
    // a curva nivelada: uma reta para estabilizar, a curva e uma reta de saída (`level_turn`)
    const turnPlane = struct {
        fn of(memory_: std.mem.Allocator, base: *const Aircraft, speed_: f64, radius: f64, refinement: *const Refinement) !Aircraft {
            const height = refinement.turn_height;
            var plane = base.*;
            plane.mission = .{ .name = "curva", .legs = try memory_.dupe(Leg, &.{
                .{ .kind = "straight", .length = refinement.turn_lead, .h = height, .V = speed_, .name = "estabiliza" },
                .{ .kind = "turn", .radius = radius, .angle = refinement.turn_angle, .side = 1, .h = height, .V = speed_, .name = "curva" },
                .{ .kind = "straight", .length = refinement.turn_exit, .h = height, .V = speed_, .name = "saída" },
            }), .h0 = height, .V0 = speed_ };
            plane.sim.tmax = 1e6;
            return plane;
        }
    }.of;
    var autopilot = state.calibrated.p.ap;
    autopilot.phimax = state.refinement.criteria.bank_limit_deg * rad;
    const instance = try memory.create(core.runner.Instance);
    instance.* = .{};
    const first_plane = try turnPlane(memory, &state.aircraft, speed, radii.items[radii.items.len - 1], &state.refinement);
    try configureFlight(&first_plane, instance, autopilot, state.loading);
    try core.runner.resetAir(instance, 0);
    _ = try runner.fly(instance, .{ .segment = 1 }, memory, null);
    const snapshot = try memory.create(Snapshot);
    snapshot.* = instance.r;
    for (radii.items) |radius| {
        const plane = try turnPlane(memory, &state.aircraft, speed, radius, &state.refinement);
        instance.* = .{};
        try configureFlight(&plane, instance, autopilot, state.loading);
        instance.r = snapshot.*;
        var rows: std.ArrayList(types.LogRow) = .empty;
        _ = try runner.fly(instance, .{ .segment = 2, .time = snapshot.t + 30 + 3 * radius * angle * rad / speed }, memory, &rows);
        var turn = try analysis.evaluateTurn(memory, rows.items, instance.p.seg[1], 1, radius, state.info.Vs, state.aircraft.autopilot.kCL, state.refinement.criteria);
        if (turn.height_loss > state.refinement.criteria.height_loss and turn.ok) {
            turn.ok = false;
            turn.verdict = .loses_height;
        }
        try state.turns.append(memory, .{ .speed = speed, .turn = turn, .rows = rows.items });
    }
    state.turn_index += 1;
    return false;
}

fn finishTurns(state: *RunState) !void {
    const memory = state.memory;
    const figures = state.figures;
    const styles = [_]struct { []const u8, []const u8 }{ .{ "#2ca02c", "o" }, .{ "#d62728", "s" }, .{ "#9467bd", "t" }, .{ "#1f77b4", "d" }, .{ "#ff7f0e", "o" } };
    const load_limit = state.aircraft.performance.load_factor;
    var minimum_speeds: std.ArrayList(f64) = .empty;
    var minimum_radii: std.ArrayList(f64) = .empty;
    var minimum_loads: std.ArrayList(f64) = .empty;
    for (state.speeds, 0..) |speed, index| {
        var cases: std.ArrayList(TurnCase) = .empty;
        for (state.turns.items) |item| if (item.speed == speed) try cases.append(memory, item);
        const style = styles[index % styles.len];
        const turns = try memory.alloc(analysis.Turn, cases.items.len);
        for (cases.items, turns) |item, *turn| turn.* = item.turn;
        const smallest = try analysis.minRadius(memory, turns);
        if (index == state.speeds.len / 2) for (cases.items, 0..) |item, i| {
            if (item.rows.len == 0) continue;
            const color = flightplots.stageColor(1 + (i % 9));
            const label = try printed(memory, "R = {d} m — {s}", .{ item.turn.radius, item.turn.verdict.text() });
            try figures.curve("cv", .{ .name = try printed(memory, "V = {d} m/s, {s}", .{ speed, label }), .x = try flightplots.column(memory, item.rows, "e"), .y = try flightplots.column(memory, item.rows, "n"), .color = color, .width = if (item.turn.ok) 1.8 else 1.0, .dashed = !item.turn.ok });
            // n_z e o n em que a asa estola na V do momento (n_z/ratioCL), na perna da curva
            var times: std.ArrayList(f64) = .empty;
            var loads: std.ArrayList(f64) = .empty;
            var stall_loads: std.ArrayList(f64) = .empty;
            for (item.rows) |row| if (row.seg == 1) {
                try times.append(memory, row.t);
                try loads.append(memory, row.nz);
                try stall_loads.append(memory, if (row.ratioCL > 0.05) row.nz / @max(row.ratioCL, 1e-9) else std.math.nan(f64));
            };
            if (times.items.len > 5) {
                const start = times.items[0];
                for (times.items) |*time| time.* -= start;
                try figures.curve("ct", .{ .name = label, .x = times.items, .y = loads.items, .color = color, .width = 1.6 });
                try figures.curve("ct", .{ .name = try printed(memory, "{s} (estol)", .{label}), .x = times.items, .y = stall_loads.items, .color = color, .dashed = true, .width = 1, .legend = false });
            }
        };
        const radii = try memory.alloc(f64, turns.len);
        const stall_load = try memory.alloc(f64, turns.len);
        for (turns, radii, stall_load) |turn, *radius, *load| {
            radius.* = turn.radius;
            load.* = turn.stall_load_steady;
        }
        try figures.curve("cn", .{ .name = try printed(memory, "V = {d} m/s — n no estol", .{speed}), .x = radii, .y = stall_load, .color = style[0], .dashed = true, .width = 1.2 });
        const metrics = [_]struct { []const u8, enum { lift, bank, load, height } }{ .{ "cr", .lift }, .{ "cp", .bank }, .{ "cn", .load }, .{ "ch", .height } };
        for (metrics) |metric| {
            const values = try memory.alloc(f64, turns.len);
            var pass_x: std.ArrayList(f64) = .empty;
            var pass_y: std.ArrayList(f64) = .empty;
            var fail_x: std.ArrayList(f64) = .empty;
            var fail_y: std.ArrayList(f64) = .empty;
            for (turns, values) |turn, *item| {
                item.* = switch (metric[1]) {
                    .lift => turn.lift_ratio_max,
                    .bank => @min(turn.bank_steady_deg, 89),
                    .load => turn.load_steady,
                    .height => turn.height_loss,
                };
                if (turn.ok) {
                    try pass_x.append(memory, turn.radius);
                    try pass_y.append(memory, item.*);
                } else {
                    try fail_x.append(memory, turn.radius);
                    try fail_y.append(memory, item.*);
                }
            }
            try figures.curve(metric[0], .{ .name = try printed(memory, "V = {d} m/s — passa", .{speed}), .x = pass_x.items, .y = pass_y.items, .color = style[0], .marker = style[1], .size = 10 });
            try figures.curve(metric[0], .{ .name = try printed(memory, "V = {d} m/s — falha", .{speed}), .x = fail_x.items, .y = fail_y.items, .color = style[0], .marker = "x", .size = 12 });
            try figures.curve(metric[0], .{ .name = try printed(memory, "V = {d} m/s", .{speed}), .x = radii, .y = values, .color = style[0], .width = 0.8, .legend = false });
        }
        var load_at_minimum = std.math.nan(f64);
        for (turns) |turn| if (turn.ok and turn.radius == smallest) {
            load_at_minimum = turn.load_steady;
            break;
        };
        try minimum_speeds.append(memory, speed);
        try minimum_radii.append(memory, smallest);
        try minimum_loads.append(memory, load_at_minimum);
        if (std.math.isFinite(load_at_minimum)) {
            const within = load_at_minimum <= load_limit;
            try state.checks.append(memory, .{ .status = if (within) .ok else .atencao, .item = try printed(memory, "fator de carga no raio mínimo a {d} m/s", .{speed}), .value = try printed(memory, "n = {d:.2}", .{load_at_minimum}), .criterion = try printed(memory, "≤ {d} (n de projeto)", .{load_limit}), .why = if (within) "" else "a curva mais fechada passa do fator de carga de projeto da estrutura", .fix = if (within) "" else "abra a curva ou suba o n de projeto (Montagem → desempenho)", .group = "Curvas" });
        }
        // o raio que falha logo abaixo do mínimo diz por quê
        var reason: []const u8 = "";
        var reason_radius = -std.math.inf(f64);
        for (turns) |turn| if (!turn.ok and (!std.math.isFinite(smallest) or turn.radius < smallest) and turn.radius > reason_radius) {
            reason_radius = turn.radius;
            reason = turn.verdict.text();
        };
        const found = std.math.isFinite(smallest);
        try state.checks.append(memory, .{ .status = if (found) .info else .falha, .item = try printed(memory, "raio mínimo a {d} m/s", .{speed}), .value = if (found) try printed(memory, "{d:.1} m", .{smallest}) else "nenhum raio passa", .criterion = "menor R que passa", .why = if (reason.len > 0) try printed(memory, "o raio menor seguinte falha por: {s}", .{reason}) else "", .fix = if (reason.len > 0) "mais velocidade, mais área de asa ou mais tração" else "", .group = "Curvas" });
    }
    try figures.guide("cr", .{ .name = "limite C_L/C_Lmax", .value = state.aircraft.autopilot.kCL, .vertical = false, .color = "#d62728", .dashed = true });
    try figures.guide("ch", .{ .name = "limite", .value = state.refinement.criteria.height_loss, .vertical = false, .color = "#d62728", .dashed = true });
    const design = try printed(memory, "n de projeto = {d}", .{load_limit});
    try figures.guide("cn", .{ .name = design, .value = load_limit, .vertical = false, .color = "#d62728", .dashed = true });
    try figures.guide("ct", .{ .name = design, .value = load_limit, .vertical = false, .color = "#d62728", .dashed = true });
    try figures.curve("rmin", .{ .name = "R mínimo simulado", .x = minimum_speeds.items, .y = minimum_radii.items, .color = "#1f77b4", .marker = "o", .line = true });
    var best: ?usize = null;
    for (minimum_radii.items, 0..) |radius, k| if (std.math.isFinite(radius) and (best == null or radius < minimum_radii.items[best.?])) {
        best = k;
    };
    if (best) |k| try figures.curve("rmin", .{ .name = "★ menor raio", .x = minimum_speeds.items[k .. k + 1], .y = minimum_radii.items[k .. k + 1], .color = "#ffcc00", .marker = "star" });
    for (minimum_speeds.items, minimum_radii.items) |speed, radius| try state.summary.append(memory, .{ try printed(memory, "R_min @ {d} m/s", .{speed}), try printed(memory, "{d:.4}", .{radius}) });
    for (minimum_speeds.items, minimum_loads.items) |speed, load| try state.summary.append(memory, .{ try printed(memory, "n no R_min @ {d} m/s", .{speed}), try printed(memory, "{d:.4}", .{load}) });
    try state.summary.append(memory, .{ "Vs", try printed(memory, "{d:.4}", .{state.info.Vs}) });
}

// ------------------------------------------------------------------ MTOW

/// o máximo de simulações (decolagens e missões) da busca do MTOW: ao bater nele a busca para com o que achou
/// a massa total da fração t entre o mínimo e o máximo da tabela
fn massAt(tables: *const Tables, fraction: f64) f64 {
    return tables.masses.total[0] + fraction * (tables.masses.total[2] - tables.masses.total[0]);
}

/// a decolagem numa massa (fração t entre o mínimo e o máximo) no x_CG de agora. `refine` falso é a busca rápida da
/// bisseção (o primeiro acionamento que passa basta); verdadeiro, o melhor acionamento
fn mtowCase(state: *RunState, fraction: f64, refine: bool) !MtowCase {
    const total = massAt(state.tables, fraction);
    const center = state.centers[state.center_index];
    const outcome = try searchTakeoff(state, &state.aircraft, .{ .mass = total, .center_x = center, .center_z = state.center_z }, refine);
    state.simulations += outcome.tried.len;
    return .{ .fraction = fraction, .mass = total, .best = outcome.best, .center_x = center, .tried = outcome.tried };
}

/// guarda o caso na lista (os gráficos) e devolve o índice
fn keepCase(state: *RunState, case: MtowCase) !usize {
    try state.cases.append(state.memory, case);
    return state.cases.items.len - 1;
}

/// voa a missão inteira na massa e no x_CG do caso, com o acionamento do profundor achado: completa quando pousa e
/// para, sem bater no chão nem estourar o tempo. As curvas de raio automático usam o raio do φ máx. do piloto
fn missionCompletes(state: *RunState, case: MtowCase) !bool {
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer scratch.deinit();
    const memory = scratch.allocator();
    var plane = state.aircraft;
    if (takeoff_opt.pitchControl(&plane) != null and std.math.isFinite(case.best.position)) {
        plane.takeoff.sR = case.best.position;
        plane.takeoff.de1 = case.best.deflection;
        if (std.math.isFinite(case.best.hold)) plane.takeoff.de0 = case.best.hold;
    }
    const loading: Loading = .{ .mass = case.mass, .center_x = case.center_x };
    const instance = try memory.create(core.runner.Instance);
    instance.* = .{};
    try configureFlight(&plane, instance, state.calibrated.p.ap, loading);
    const legs = try memory.dupe(Leg, plane.mission.legs);
    var automatic = false;
    for (legs, 0..) |*leg, k| if (std.mem.eql(u8, leg.kind, "turn") and leg.radius <= 0) {
        const segment = instance.p.seg[k];
        leg.radius = @round(autoRadius(@max(segment.V0, segment.V1), plane.autopilot.phimax) * 10) / 10;
        automatic = true;
    };
    if (automatic) {
        plane.mission.legs = legs;
        instance.* = .{};
        try configureFlight(&plane, instance, state.calibrated.p.ap, loading);
    }
    try core.runner.resetGround(instance);
    const flown = try runner.fly(instance, .{}, memory, null);
    state.simulations += 1;
    return flown.status == .completed;
}

/// a rodada bateu no limite de simulações: avisa e termina com o que achou
fn stopAtLimit(state: *RunState) !void {
    const bisection = &state.bisection;
    try state.checks.append(state.memory, .{ .status = .atencao, .item = "limite de simulações da busca do MTOW", .value = try printed(state.memory, "{d} simulações", .{state.simulations}), .criterion = try printed(state.memory, "≤ {d}", .{state.refinement.simulation_limit}), .why = "a busca não fechou dentro do limite: possivelmente não existe massa que decola e completa a missão com estes x_warning e z_warning", .fix = "confira a pista, a tração e a missão; o MTOW mostrado é o melhor achado até o limite", .group = "MTOW" });
    bisection.mtow_fraction = null;
    if (bisection.best) |k| if (state.cases.items[k].best.ok) {
        bisection.mtow_fraction = state.cases.items[k].fraction;
    };
    bisection.stage = .done;
}

/// a ordem das decolagens: passa antes de não passar, depois a folga (ou o quanto faltou)
fn rank(result: takeoff_opt.Result) f64 {
    return if (result.ok) 1e6 + result.margin else -(result.x_excess + result.z_short);
}

/// passa no critério da fase: decola e, na segunda fase, completa a missão também
fn passes(state: *RunState, case: MtowCase) !bool {
    if (!case.best.ok) return false;
    if (!state.with_mission) return true;
    return missionCompletes(state, case);
}

/// a busca do MTOW: (1) bisseção só com a decolagem (rápida: o primeiro acionamento que passa); (2) na massa achada,
/// o profundor otimizado e a missão inteira; (3) se a missão não completa, a bisseção de novo, de baixo até essa
/// massa, com "decola e completa a missão" como critério. Tudo até `simulation_limit` simulações
fn advanceMtow(run: *simulation.Run, state: *RunState) simulation.Error!bool {
    const bisection = &state.bisection;
    const same = state.tables.masses.total[0] == state.tables.masses.total[2];
    if (bisection.stage != .done and state.simulations >= state.refinement.simulation_limit) try stopAtLimit(state);
    const phase_name = if (state.with_mission) "decolagem e missão" else "só a decolagem";
    switch (bisection.stage) {
        .low => {
            run.say("{s}: a menor massa, {d:.2} kg", .{ phase_name, massAt(state.tables, 0) });
            const case = try mtowCase(state, 0, false);
            const ok = try passes(state, case);
            const k = try keepCase(state, case);
            bisection.best = k;
            if (!ok) {
                bisection.mtow_fraction = null;
                if (state.with_mission) try state.checks.append(state.memory, .{ .status = .falha, .item = "a missão não completa nem com a menor massa", .value = try printed(state.memory, "{d:.2} kg", .{case.mass}), .criterion = "pousar e parar", .fix = "veja a missão desta massa no modo Missão", .group = "MTOW" });
                bisection.stage = .done;
            } else if (same) {
                bisection.mtow_fraction = 0;
                bisection.stage = .refine;
            } else bisection.stage = if (state.with_mission) .bisect else .high; // a de cima já não completou
            return false;
        },
        .high => {
            run.say("{s}: a maior massa, {d:.2} kg", .{ phase_name, massAt(state.tables, 1) });
            const case = try mtowCase(state, 1, false);
            const ok = try passes(state, case);
            const k = try keepCase(state, case);
            if (ok) {
                bisection.best = k;
                bisection.mtow_fraction = 1;
                try state.checks.append(state.memory, .{ .status = .atencao, .item = "MTOW acima da tabela", .value = "decola com tudo no máximo", .criterion = "dentro", .fix = "aumente os máximos", .group = "MTOW" });
                bisection.stage = .refine;
            } else bisection.stage = .bisect;
            return false;
        },
        .bisect => {
            // a busca direta para pela largura da faixa: as voltas seguintes começam perto do fim dela
            const narrow = state.search == .direct and bisection.interval.width() <= std.math.pow(f64, 0.5, @floatFromInt(state.mass_steps)) * (1 + 1e-9);
            if (bisection.interval.step >= state.mass_steps or narrow) {
                bisection.mtow_fraction = bisection.interval.low;
                bisection.stage = .refine;
                return false;
            }
            const middle = bisection.interval.middle();
            run.say("{s}: bisseção {d}/{d}, {d:.2} kg", .{ phase_name, bisection.interval.step + 1, state.mass_steps, massAt(state.tables, middle) });
            const case = try mtowCase(state, middle, false);
            const ok = try passes(state, case);
            const k = try keepCase(state, case);
            if (ok) bisection.best = k;
            bisection.interval.move(middle, if (ok) .raise else .lower);
            return false;
        },
        .refine => {
            // o profundor otimizado na massa achada (a mesma conta do modo Decolagem); a busca rápida só garantiu
            // que alguma decolagem passa
            run.say("otimizando o profundor em {d:.2} kg", .{massAt(state.tables, bisection.mtow_fraction.?)});
            const fraction = bisection.mtow_fraction.?;
            const refined = try mtowCase(state, fraction, true);
            const k = bisection.best.?;
            const quick = state.cases.items[k];
            if (refined.best.ok) state.cases.items[k] = refined;
            // a busca direta: com o comando melhorado, a massa sobe de novo, até uma volta não ganhar nada
            if (state.search == .direct and !state.with_mission and fraction < 1 and refined.best.ok and state.hand_trigger == null and
                bisection.round + 1 < state.command_rounds and fraction > bisection.round_start)
            {
                bisection.round += 1;
                bisection.round_start = fraction;
                // o comando melhorado ganha pouco: a faixa nova começa curta, e a volta seguinte continua se ela passar toda
                bisection.interval = .{ .low = fraction, .high = @min(1, fraction + 16 * std.math.pow(f64, 0.5, @floatFromInt(state.mass_steps))) };
                bisection.stage = .bisect;
                return false;
            }
            if (!state.with_mission) {
                bisection.stage = if (state.mtow_by_mission) .mission else .done;
                return false;
            }
            // o refinado decola de outro jeito: se ele não completa a missão, fica o da bisseção, que completou
            if (refined.best.ok and !try missionCompletes(state, refined)) state.cases.items[k] = quick;
            try state.checks.append(state.memory, .{ .status = .ok, .item = "missão inteira no MTOW", .value = try printed(state.memory, "{d:.2} kg", .{state.cases.items[k].mass}), .criterion = "pousar e parar", .group = "MTOW" });
            bisection.stage = .done;
            return false;
        },
        .mission => {
            const case = state.cases.items[bisection.best.?];
            run.say("a missão inteira com {d:.2} kg", .{case.mass});
            if (try missionCompletes(state, case)) {
                try state.checks.append(state.memory, .{ .status = .ok, .item = "missão inteira no MTOW", .value = try printed(state.memory, "{d:.2} kg", .{case.mass}), .criterion = "pousar e parar", .group = "MTOW" });
                bisection.stage = .done;
                return false;
            }
            // a missão não completa na massa só de decolagem: volta à bisseção, de baixo até ela, com a missão junto
            try state.notes.append(state.memory, try printed(state.memory, "com {d:.2} kg decola mas não completa a missão: a busca voltou com a missão no critério", .{case.mass}));
            state.with_mission = true;
            bisection.* = .{ .interval = .{ .low = 0, .high = bisection.mtow_fraction.? } };
            return false;
        },
        .done => return true,
    }
}

/// quanto da busca do x_CG de agora já foi (0 a 1), pela etapa da bisseção
fn searchFraction(state: *const RunState) f64 {
    const bisection = &state.bisection;
    const steps: f64 = @floatFromInt(bisection.interval.step);
    const inside: f64 = switch (bisection.stage) {
        .low => 0,
        .high => 0.05,
        .bisect => 0.1 + 0.8 * steps / @as(f64, @floatFromInt(@max(state.mass_steps, 1))),
        .refine, .mission => 0.92,
        .done => 1,
    };
    // a segunda fase (com a missão) fica com a metade de cima
    return if (state.with_mission) 0.5 + 0.5 * inside else inside;
}

/// a busca de um x_CG: a cópia do estado da rodada em que ela anda, sem mexer nas outras
const CenterSearch = struct {
    state: RunState,
    run: simulation.Run, // só o texto do progresso desta busca
    failure: ?simulation.Error = null,

    fn finished(search: *const CenterSearch) bool {
        return search.state.bisection.stage == .done;
    }

    /// uns passos da busca (o que cabe numa volta da tela); outra thread anda a de outro x_CG
    fn walk(searches: []CenterSearch, index: usize) void {
        const search = &searches[index];
        for (0..steps_per_turn) |_| {
            if (search.finished() or search.failure != null or search.run.cancelled()) return;
            _ = advanceMtow(&search.run, &search.state) catch |err| {
                search.failure = err;
                return;
            };
        }
    }

    const steps_per_turn = 4;
};

/// a Decolagem: a busca do MTOW em cada x_CG da lista, todas ao mesmo tempo, uma por núcleo; quando uma termina, o
/// resultado parcial vai para a tela (os gráficos de MTOW × x_CG crescem enquanto a rodada segue)
fn advanceCenters(run: *simulation.Run, state: *RunState) simulation.Error!bool {
    const count = state.centers.len;
    if (state.center_searches.len == 0) {
        state.center_searches = try state.memory.alloc(CenterSearch, count);
        for (state.center_searches, 0..) |*search, index| {
            search.* = .{ .state = state.*, .run = run.* };
            search.state.center_index = index;
        }
    }
    const searches = state.center_searches;
    core.parallel.forEach(count, core.parallel.workers(count), searches, CenterSearch.walk);
    const before = state.center_results.items.len;
    state.center_results.clearRetainingCapacity();
    state.total_simulations = 0;
    var progress: f64 = 0;
    for (searches, 0..) |*search, index| {
        if (search.failure) |err| return err;
        state.total_simulations += search.state.simulations;
        progress += searchFraction(&search.state);
        if (!search.finished()) continue;
        const best = search.state.cases.items[search.state.bisection.best.?];
        try state.center_results.append(state.memory, .{
            .percent = state.center_percents[index],
            .center_x = state.centers[index],
            .mtow = if (search.state.bisection.mtow_fraction != null) best.mass else null,
            .best = best,
            .cases = search.state.cases.items,
            .vlm = if (index < state.center_vlm.len) state.center_vlm[index] else null,
            .simulations = search.state.simulations,
        });
    }
    const done = state.center_results.items.len;
    run.partial = done > before;
    run.progress = @floatCast(progress / @as(f64, @floatFromInt(count)));
    run.say("x_CG prontos: {d} de {d} · {d} simulações", .{ done, count, state.total_simulations });
    if (done < count) return false;
    // o mapa vem na volta seguinte: a tela já mostra os x_CG enquanto isso
    if (state.map_settings.enabled and !state.map_started) {
        state.map_started = true;
        run.partial = true;
        run.say("o mapa do MTOW por x_CG e z_CG", .{});
        return false;
    }
    if (state.map_settings.enabled) state.map = try takeoffMap(run, state);
    for (searches) |*search| {
        try state.notes.appendSlice(state.memory, search.state.notes.items);
        try state.checks.appendSlice(state.memory, search.state.checks.items);
    }
    try finishTakeoff(run, state);
    state.finished = true;
    run.progress = 1;
    return true;
}

// ------------------------------------------------------------------ o mapa do MTOW

/// que CGs o mapa cobre (campos da tela)
const MapSettings = struct {
    enabled: bool = true,
    across: usize = 13, // posições em x, do primeiro ao último x_CG testado
    levels: usize = 3, // alturas do CG, com a do avião no meio
    height_step: f64 = 0.02, // entre uma altura e a seguinte (m)

    fn of(values: simulation.Values) MapSettings {
        return .{
            .enabled = values.toggle("mapa", true),
            .across = @intFromFloat(@round(values.number("mapa_x", 13))),
            .levels = @intFromFloat(@round(values.number("mapa_z", 3))),
            .height_step = values.number("mapa_z_passo", 20) / 1000,
        };
    }
};

/// uma parte do mapa, na cópia do estado em que ela anda: achar o MTOW de um CG perto de outro já achado, ou só voar
/// a decolagem de um CG entre dois achados
const MapTask = struct {
    state: RunState,
    guess: MtowCase, // de onde a busca parte: um x_CG vizinho que decola
    search: bool, // falso: voa `guess` como está
    found: ?MtowCase = null,
    point: ?simulation.TakeoffMap.Point = null,
    failure: ?anyerror = null,

    fn walk(tasks: []MapTask, index: usize) void {
        const task = &tasks[index];
        task.solve() catch |err| {
            task.failure = err;
        };
    }

    fn solve(task: *MapTask) !void {
        task.found = if (task.search) try mtowNear(&task.state, task.guess) else task.guess;
        if (task.found) |case| task.point = try mapPoint(&task.state, case);
    }
};

/// o MTOW de um CG a partir do MTOW de um vizinho: a massa sobe ou desce em passos que dobram até trocar de resposta,
/// e a faixa que sobra é dividida ao meio. Cada massa é uma decolagem só. null: não decola nem com a menor massa
fn mtowNear(state: *RunState, guess: MtowCase) !?MtowCase {
    const finest = std.math.pow(f64, 0.5, @floatFromInt(state.mass_steps));
    var step = 32 * finest;
    var best: ?MtowCase = null;
    var high: f64 = 1;
    var at = guess.fraction;
    state.known = .{ .result = guess.best, .mass = guess.mass };
    state.bisection.stage = .bisect;
    while (true) {
        const case = try mtowCase(state, at, false);
        if (case.best.ok) {
            best = case;
            if (at >= high) return best;
            if (high < 1) break;
            at = @min(1, at + step);
        } else {
            high = at;
            if (best != null) break;
            if (at <= 0) return null;
            at = @max(0, at - step);
        }
        step *= 2;
    }
    while (high - best.?.fraction > finest * (1 + 1e-9)) {
        const case = try mtowCase(state, 0.5 * (high + best.?.fraction), false);
        if (case.best.ok) best = case else high = case.fraction;
    }
    return best;
}

/// a decolagem de um CG no MTOW dele, em `samples` instantes, com a margem estática e o C_mα
fn mapPoint(state: *RunState, case: MtowCase) !simulation.TakeoffMap.Point {
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer scratch.deinit();
    const loading: Loading = .{ .mass = case.mass, .center_x = case.center_x, .center_z = state.center_z };
    var diagnosis: model.Diag = .{};
    var takeoffs = try takeoff_opt.Takeoffs.init(scratch.allocator(), &state.aircraft, state.calibrated.p.ap, state.x_warning, state.z_warning, 0.02, &diagnosis);
    takeoffs.settings = state.takeoff_settings;
    takeoffs.settings.flight_after = false;
    takeoffs.instance.p.dt = @max(state.search_step, takeoffs.instance.p.dt);
    loading.apply(&takeoffs.instance.p);
    try core.runner.configure(takeoffs.instance);
    takeoffs.takeoff = takeoffs.instance.p.takeoff;
    const probe = core.static_stability.Probe.init(takeoffs.instance, params_mod.macLeadingEdge(&state.aircraft));
    const effects = core.static_stability.centerEffects(&probe, probe.cg, .{ .airspeed = state.aircraft.mission.V0, .elevator_max = state.aircraft.autopilot.de_max * rad });
    const best = case.best;
    const result = try takeoffs.evaluate(if (takeoffs.control != null) best.position else null, best.deflection, if (std.math.isFinite(best.hold)) best.hold else null);
    const rows = takeoffs.log.items;
    const samples = simulation.TakeoffMap.samples;
    const columns = try state.memory.alloc(f64, 4 * samples);
    for (0..samples) |k| {
        const row = rows[k * (rows.len - 1) / (samples - 1)];
        columns[k] = row.n;
        columns[samples + k] = row.h - rows[0].h;
        columns[2 * samples + k] = row.Va;
        columns[3 * samples + k] = row.theta * deg;
    }
    return .{
        .mtow = case.mass,
        .run = result.takeoff_point,
        .trigger = best.position,
        .deflection = best.deflection,
        .speed = if (result.events.VLO > 0) result.events.VLO else std.math.nan(f64),
        .margin = effects.margin,
        .slope = effects.by_alpha.Cm,
        .curves = .{ .distance = columns[0..samples], .height = columns[samples .. 2 * samples], .speed = columns[2 * samples .. 3 * samples], .pitch = columns[3 * samples ..] },
    };
}

/// o MTOW nos x_CG e nos z_CG do mapa. Nos x_CG testados, a altura do avião já está pronta e as outras partem dela;
/// entre dois testados que decolam, a massa e o comando são os do meio do caminho; ao lado de um que não decola, busca
fn takeoffMap(run: *const simulation.Run, state: *RunState) !?simulation.TakeoffMap {
    const memory = state.memory;
    const settings = state.map_settings;
    const tested = state.center_results.items;
    const known = baselineCenter(&state.aircraft) orelse return null;
    const levels = if (settings.height_step > 0) @max(settings.levels, 1) else 1;
    const across = if (tested.len > 1) @max(settings.across, 2) else 1;
    const middle = levels / 2;
    const first = tested[0].percent;
    const last = tested[tested.len - 1].percent;
    if (tested.len > 1 and !(last > first)) return null;

    const ratios = try memory.alloc(f64, across);
    for (ratios, 0..) |*ratio, k| ratio.* = (first + (last - first) * @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(@max(across - 1, 1)))) / 100;
    const heights = try memory.alloc(f64, levels);
    const depths = try memory.alloc(?f64, levels); // z do corpo; null: o do avião
    for (heights, depths, 0..) |*height, *depth, k| {
        const up = settings.height_step * (@as(f64, @floatFromInt(k)) - @as(f64, @floatFromInt(middle)));
        height.* = known.height + up;
        depth.* = if (k == middle) null else known.z - up;
    }

    // primeiro, o MTOW nos x_CG testados em cada altura
    const anchors = try memory.alloc(?MtowCase, levels * tested.len);
    var tasks: std.ArrayList(MapTask) = .empty;
    for (depths, 0..) |depth, level| for (tested, 0..) |result, k| {
        if (level == middle) {
            anchors[level * tested.len + k] = if (result.mtow != null) result.best else null;
            continue;
        }
        var own = state.*;
        own.center_index = k;
        own.center_z = depth;
        // parte do x_CG testado mais perto que decola (ele mesmo, se decola)
        var near: usize = nobody;
        for (tested, 0..) |other, i| if (other.mtow != null and (near == nobody or placesApart(i, k) < placesApart(near, k))) {
            near = i;
        };
        if (near == nobody) return null;
        try tasks.append(memory, .{ .state = own, .guess = tested[near].best, .search = true });
    };
    try runTasks(tasks.items);
    var next: usize = 0;
    for (0..levels) |level| for (0..tested.len) |k| {
        if (level == middle) continue;
        anchors[level * tested.len + k] = tasks.items[next].found;
        next += 1;
    };
    if (run.cancelled()) return null;

    // depois, cada ponto do mapa
    const points = try memory.alloc(?simulation.TakeoffMap.Point, levels * across);
    @memset(points, null);
    tasks.clearRetainingCapacity();
    var places: std.ArrayList(usize) = .empty;
    const leading = params_mod.macLeadingEdge(&state.aircraft);
    const chord = params_mod.references(&state.aircraft)[1];
    for (depths, 0..) |depth, level| for (ratios, 0..) |ratio, k| {
        // os dois testados em volta e a que fração do caminho o ponto está
        const share: f64 = if (across > 1) @as(f64, @floatFromInt(k * (tested.len - 1))) / @as(f64, @floatFromInt(across - 1)) else 0;
        const left: usize = @min(@as(usize, @intFromFloat(@floor(share + 1e-9))), tested.len - 1);
        const right = @min(left + 1, tested.len - 1);
        const between = std.math.clamp(share - @as(f64, @floatFromInt(left)), 0, 1);
        const one = anchors[level * tested.len + left];
        const other = anchors[level * tested.len + right];
        var own = state.*;
        own.centers = try memory.dupe(f64, &.{leading - ratio * chord});
        own.center_index = 0;
        own.center_z = depth;
        var guess: MtowCase = undefined;
        var search = false;
        if (between < 1e-6) {
            guess = one orelse continue;
        } else if (one != null and other != null) {
            guess = blend(one.?, other.?, between);
        } else {
            guess = one orelse other orelse continue;
            search = true;
        }
        guess.center_x = own.centers[0];
        try tasks.append(memory, .{ .state = own, .guess = guess, .search = search });
        try places.append(memory, level * across + k);
    };
    try runTasks(tasks.items);
    for (tasks.items, places.items) |task, place| {
        points[place] = task.point;
        state.total_simulations += task.state.simulations;
    }
    return .{
        .ratios = ratios,
        .heights = heights,
        .chord = chord,
        .now = .{ (leading - known.x) / chord, known.height },
        .x_warning = state.x_warning,
        .z_warning = state.z_warning,
        .table = if (tableEdge(&state.aircraft)) |edge| .{ edge, state.aircraft.airfield.table_height } else null,
        .points = points,
    };
}

const nobody = std.math.maxInt(usize);

fn placesApart(one: usize, other: usize) usize {
    return @max(one, other) - @min(one, other);
}

fn runTasks(tasks: []MapTask) !void {
    core.parallel.forEach(tasks.len, core.parallel.workers(tasks.len), tasks, MapTask.walk);
    for (tasks) |task| if (task.failure) |err| return @as(simulation.Error, @errorCast(err));
}

/// a massa e o comando a `share` do caminho entre dois x_CG vizinhos; a deflexão é a do mais perto
fn blend(one: MtowCase, other: MtowCase, share: f64) MtowCase {
    var between = if (share < 0.5) one else other;
    between.mass = one.mass + share * (other.mass - one.mass);
    between.fraction = one.fraction + share * (other.fraction - one.fraction);
    if (one.best.deflection == other.best.deflection) between.best.position = one.best.position + share * (other.best.position - one.best.position);
    return between;
}

/// o CG do avião montado (corpo) e a altura dele sobre o chão, com o avião parado
fn baselineCenter(aircraft: *const Aircraft) ?struct { x: f64, z: f64, height: f64 } {
    const instance = std.heap.page_allocator.create(core.runner.Instance) catch return null;
    defer std.heap.page_allocator.destroy(instance);
    instance.* = .{};
    var diagnosis: model.Diag = .{};
    params_mod.fill(aircraft, &instance.p, &diagnosis) catch return null;
    core.runner.configure(instance) catch return null;
    const now = core.trim.Ctx.init(&instance.p, &instance.r.f);
    var ground = -std.math.inf(f64);
    for (instance.p.gear[0..@intCast(instance.p.n_gear)]) |leg| ground = @max(ground, leg.r[2]);
    if (!std.math.isFinite(ground)) ground = now.rcg[2];
    return .{ .x = now.rcg[0], .z = now.rcg[2], .height = ground - now.rcg[2] };
}

// ------------------------------------------------------------------ estudo e ponto de projeto

/// os valores da variável (de, até, quantos) e o avião do primeiro
fn startStudy(run: *simulation.Run, state: *RunState, values: simulation.Values) !void {
    const memory = state.memory;
    const study = &state.study;
    study.variable = StudyVariable.named(values.text("study_variable", study_labels[0]));
    study.base = state.aircraft;
    const now = study.variable.current(&state.aircraft);
    const from = values.number("study_from", now - 4);
    const to = values.number("study_to", now + 4);
    const count: usize = @intFromFloat(@max(2, @min(21, @round(values.number("study_steps", 5)))));
    const list = try memory.alloc(f64, count);
    for (list, 0..) |*value, i| value.* = from + (to - from) * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(count - 1));
    study.values = list;
    try useStudyValue(run, state);
}

/// o avião do valor de agora, calibrado de novo, e a busca do MTOW do começo
fn useStudyValue(run: *simulation.Run, state: *RunState) !void {
    const study = &state.study;
    state.aircraft = try study.variable.applied(state.memory, study.base, study.values[study.index]);
    var diagnosis: model.Diag = .{};
    state.calibrated.* = .{};
    state.info = calibrateWith(&state.aircraft, state.calibrated, .{}, &diagnosis) catch |err| {
        run.fail("com {s} = {d}, o avião não montou no núcleo: {s} ({s})", .{ study.variable.label(), study.values[study.index], diagnosis.text(), @errorName(err) });
        return err;
    };
    state.cases.clearRetainingCapacity();
    state.bisection = .{};
    state.with_mission = false;
    state.simulations = 0;
}

/// um passo da busca do MTOW do valor de agora; ao fim dela, guarda o MTOW e passa ao próximo valor
fn advanceStudy(run: *simulation.Run, state: *RunState) simulation.Error!bool {
    const study = &state.study;
    if (study.index >= study.values.len) {
        try finishStudy(state);
        run.progress = 1;
        return true;
    }
    if (state.bisection.stage != .done) {
        _ = try advanceMtow(run, state);
        const total: f64 = @floatFromInt(study.values.len);
        run.progress = @floatCast((@as(f64, @floatFromInt(study.index)) + @as(f64, @floatFromInt(state.bisection.interval.step)) / 10) / total);
        var step_text: [160]u8 = undefined;
        const step = std.mem.sliceTo(&run.message, 0);
        @memcpy(step_text[0..step.len], step);
        run.say("estudo: {s} = {d:.2} ({d}/{d}), {s}", .{ study.variable.label(), study.values[study.index], study.index + 1, study.values.len, step_text[0..step.len] });
        return false;
    }
    const decolou = state.bisection.mtow_fraction != null;
    const best = state.cases.items[state.bisection.best.?];
    try study.mtow.append(state.memory, if (decolou) best.mass else std.math.nan(f64));
    try study.run_length.append(state.memory, if (decolou) best.best.takeoff_point else std.math.nan(f64));
    study.index += 1;
    if (study.index < study.values.len) try useStudyValue(run, state);
    return false;
}

/// os gráficos do estudo e o ponto de projeto (o maior MTOW)
fn finishStudy(state: *RunState) !void {
    const memory = state.memory;
    const study = &state.study;
    const figures = state.figures;
    const label = study.variable.label();
    var best: ?usize = null;
    for (study.mtow.items, 0..) |mtow, i| {
        if (!std.math.isFinite(mtow)) continue;
        if (best == null or mtow > study.mtow.items[best.?]) best = i;
    }
    try figures.curve("sm", .{ .name = "MTOW", .x = study.values, .y = study.mtow.items, .color = "#2ca02c", .marker = "o", .size = 9, .line = true });
    try figures.curve("sd", .{ .name = "n_dec no MTOW", .x = study.values, .y = study.run_length.items, .color = "#1f77b4", .marker = "o", .size = 9, .line = true });
    try figures.guide("sd", .{ .name = try printed(memory, "x_warning = {d} m", .{state.x_warning}), .value = state.x_warning, .vertical = false, .color = "#d62728", .width = 2 });
    for (study.values, study.mtow.items) |value, mtow| try state.summary.append(memory, .{ try printed(memory, "MTOW (kg), {s} = {d:.2}", .{ label, value }), if (std.math.isFinite(mtow)) try printed(memory, "{d:.4}", .{mtow}) else "não decola" });
    const chosen = best orelse {
        try state.checks.append(memory, .{ .status = .falha, .item = "nenhum valor decola", .value = label, .criterion = try printed(memory, "x ≤ {d} m, z = {d} m", .{ state.x_warning, state.z_warning }), .fix = "abra a faixa, baixe os mínimos da tabela de massas ou aumente a pista", .group = "Estudo" });
        return;
    };
    const value = study.values[chosen];
    const mtow = study.mtow.items[chosen];
    try figures.curve("sm", .{ .name = "★ ponto de projeto", .x = try memory.dupe(f64, &.{value}), .y = try memory.dupe(f64, &.{mtow}), .color = "#ffcc00", .marker = "star", .size = 24 });
    try state.summary.append(memory, .{ "ponto de projeto", try printed(memory, "{s} = {d:.2}, MTOW = {d:.3} kg", .{ label, value, mtow }) });
    const edge = chosen == 0 or chosen + 1 == study.values.len;
    try state.checks.append(memory, .{
        .status = if (edge) .atencao else .info,
        .item = "ponto de projeto",
        .value = try printed(memory, "{s} = {d:.2}", .{ label, value }),
        .criterion = try printed(memory, "maior MTOW: {d:.2} kg", .{mtow}),
        .why = if (edge) "o melhor está na ponta da faixa: o máximo pode estar fora dela" else "",
        .fix = if (edge) "abra a faixa para esse lado" else "leve o valor para o avião (Montagem ou Motores e montagem)",
        .group = "Estudo",
    });
}

/// a posição em % CMA de um x do corpo (do bordo de ataque da CMA para trás)
fn percentOf(aircraft: *const Aircraft, x: f64) f64 {
    return 100 * (params_mod.macLeadingEdge(aircraft) - x) / params_mod.references(aircraft)[1];
}

/// a margem estática do VLM num x_CG (% CMA): do CG ao ponto neutro
fn vlmMargin(aircraft: *const Aircraft, result: CenterResult) ?f64 {
    const found = result.vlm orelse return null;
    return percentOf(aircraft, found.neutral_x) - result.percent;
}

/// os gráficos dos x_CG terminados (MTOW, n_dec, C_mα e o acionamento × x_CG; n_dec × massa de cada x_CG) e o resumo
/// de cada um; os mesmos no meio da rodada e no fim
fn centerSeries(state: *RunState, figures: simulation.Figures, summary: *std.ArrayList([2][]const u8)) !void {
    const memory = state.memory;
    const results = state.center_results.items;
    const colors = [_][]const u8{ "#1f77b4", "#ff7f0e", "#2ca02c", "#d62728", "#9467bd", "#8c564b", "#e377c2", "#17becf" };
    const ratios = try memory.alloc(f64, results.len);
    const mtows = try memory.alloc(f64, results.len);
    const run_lengths = try memory.alloc(f64, results.len);
    const slopes = try memory.alloc(f64, results.len);
    const positions = try memory.alloc(f64, results.len);
    const deflections = try memory.alloc(f64, results.len);
    var best: ?usize = null;
    for (results, 0..) |result, i| {
        const nan = std.math.nan(f64);
        ratios[i] = result.percent / 100;
        mtows[i] = result.mtow orelse nan;
        run_lengths[i] = if (result.mtow != null) result.best.best.takeoff_point else nan;
        slopes[i] = if (result.vlm) |found| found.Cma else nan;
        positions[i] = if (result.mtow != null) result.best.best.position else nan;
        deflections[i] = if (result.mtow != null) result.best.best.deflection else nan;
        if (result.mtow) |mass| if (best == null or mass > results[best.?].mtow.?) {
            best = i;
        };
        // n_dec × massa: as massas que a bisseção testou neste x_CG (○ decola, × não)
        const color = colors[i % colors.len];
        var pass_mass: std.ArrayList(f64) = .empty;
        var pass_point: std.ArrayList(f64) = .empty;
        var fail_mass: std.ArrayList(f64) = .empty;
        var fail_point: std.ArrayList(f64) = .empty;
        const cases = try memory.dupe(MtowCase, result.cases);
        std.mem.sort(MtowCase, cases, {}, struct {
            fn less(_: void, left: MtowCase, right: MtowCase) bool {
                return left.mass < right.mass;
            }
        }.less);
        for (cases) |item| {
            const point = if (std.math.isFinite(item.best.takeoff_point)) item.best.takeoff_point else nan;
            if (item.best.ok) {
                try pass_mass.append(memory, item.mass);
                try pass_point.append(memory, point);
            } else {
                try fail_mass.append(memory, item.mass);
                try fail_point.append(memory, point);
            }
        }
        const label = try printed(memory, "x_CG {d:.3}", .{result.percent / 100});
        try figures.curve("mt", .{ .name = label, .x = pass_mass.items, .y = pass_point.items, .color = color, .marker = "o", .size = 9, .line = true });
        try figures.curve("mt", .{ .name = try printed(memory, "{s}: não decola", .{label}), .x = fail_mass.items, .y = fail_point.items, .color = color, .marker = "x", .size = 11, .legend = false });
        // o resumo de cada x_CG
        const margin = vlmMargin(&state.aircraft, result);
        try summary.append(memory, .{
            try printed(memory, "x_CG {d:.3}: MTOW (kg), n_dec (m), C_mα (1/rad), ME (% CMA)", .{result.percent / 100}),
            if (result.mtow) |mass| try printed(memory, "{d:.3}, {d:.2}, {d:.3}, {d:.1}", .{ mass, result.best.best.takeoff_point, if (result.vlm) |found| found.Cma else std.math.nan(f64), margin orelse std.math.nan(f64) }) else "não decola",
        });
    }
    try figures.curve("xm", .{ .name = "MTOW", .x = ratios, .y = mtows, .color = "#2ca02c", .marker = "o", .size = 9, .line = true });
    try figures.curve("xn", .{ .name = "n_dec no MTOW", .x = ratios, .y = run_lengths, .color = "#1f77b4", .marker = "o", .size = 9, .line = true });
    try figures.curve("xv", .{ .name = "C_mα", .x = ratios, .y = slopes, .color = "#d62728", .marker = "o", .size = 9, .line = true });
    try figures.curve("ma", .{ .name = "acionamento (m)", .x = ratios, .y = positions, .color = "#2ca02c", .marker = "o", .line = true });
    try figures.curve("ma", .{ .name = "δe (°)", .x = ratios, .y = deflections, .color = "#1f77b4", .marker = "s", .line = true });
    const runway = try printed(memory, "x_warning = {d} m", .{state.x_warning});
    try figures.guide("xn", .{ .name = runway, .value = state.x_warning, .vertical = false, .color = "#d62728", .width = 2 });
    try figures.guide("mt", .{ .name = runway, .value = state.x_warning, .vertical = false, .color = "#d62728", .width = 2 });
    try figures.guide("xv", .{ .name = "C_mα = 0", .value = 0, .vertical = false, .color = "#7f7f7f", .dashed = true });
    if (best) |k| {
        try figures.curve("xm", .{ .name = "★ maior MTOW", .x = try memory.dupe(f64, &.{ratios[k]}), .y = try memory.dupe(f64, &.{mtows[k]}), .color = "#ffcc00", .marker = "star", .size = 24 });
        try figures.guide("mt", .{ .name = try printed(memory, "MTOW = {d:.2} kg", .{mtows[k]}), .value = mtows[k], .vertical = true, .color = "#ffcc00", .width = 3 });
    }
}

/// a tabela da Decolagem: uma coluna por x_CG terminado, com o MTOW, a corrida e tudo o que o CG muda no avião com
/// aquela massa: os coeficientes na velocidade da missão, a mesma em todas as colunas, e a rotação na velocidade em
/// que ele sai do chão
fn centerTable(state: *RunState) !simulation.Table {
    const memory = state.memory;
    const results = state.center_results.items;
    const names = try memory.alloc([]const u8, results.len);
    const columns = try memory.alloc([]const center_tables.Line, results.len);
    const instance = try memory.create(core.runner.Instance);
    for (results, names, columns, 0..) |result, *name, *column, k| {
        const best = result.best.best;
        const takes_off = result.mtow != null;
        name.* = try printed(memory, "x_CG {d}", .{k + 1});
        instance.* = .{};
        try configureFlight(&state.aircraft, instance, state.calibrated.p.ap, .{ .mass = result.best.mass, .center_x = result.center_x });
        const probe = core.static_stability.Probe.init(instance, params_mod.macLeadingEdge(&state.aircraft));
        const rotation_speed = if (best.events.VLO > 0) best.events.VLO else 1.1 * probe.stallSpeed(probe.liftMax(15, 0));
        const nan = std.math.nan(f64);
        const own = [_]center_tables.Line{
            .{ .item = "MTOW", .unit = "kg", .measured = "a maior massa que decola", .text = if (takes_off) try center_tables.number(memory, result.mtow.?, 3) else "não decola" },
            .{ .item = "n_dec", .unit = "m", .measured = "do início da pista", .text = try center_tables.number(memory, if (takes_off) best.takeoff_point else nan, 2) },
            .{ .item = "acionamento", .unit = "m", .measured = "do início da pista", .text = try center_tables.number(memory, if (takes_off) best.position else nan, 2) },
            .{ .item = "δe na rotação", .unit = "°", .measured = "− cabra", .text = try center_tables.number(memory, if (takes_off) best.deflection else nan, 1) },
        };
        const effects = try center_tables.lines(memory, &probe, probe.cg, .{ .airspeed = state.aircraft.mission.V0, .rotation_speed = rotation_speed, .elevator_max = state.aircraft.autopilot.de_max * rad });
        column.* = try std.mem.concat(memory, center_tables.Line, &.{ &own, effects });
    }
    return center_tables.tableOf(memory, "Decolagem em cada x_CG, com o MTOW dele", names, columns, false);
}

/// o melhor x_CG terminado (o maior MTOW)
fn bestCenter(state: *const RunState) ?usize {
    var best: ?usize = null;
    for (state.center_results.items, 0..) |result, i| if (result.mtow) |mass| if (best == null or mass > state.center_results.items[best.?].mtow.?) {
        best = i;
    };
    return best;
}

/// por que um x_CG não decola nem com a menor massa: o CG atrás das rodas principais, o avião que não sai do chão ou
/// a altura que não chega dentro da pista
fn whyGrounded(state: *const RunState, result: CenterResult) !simulation.Check {
    const memory = state.memory;
    const events = result.best.best.events;
    var check: simulation.Check = .{
        .status = .falha,
        .item = try printed(memory, "não decola no x_CG {d:.3}", .{result.percent / 100}),
        .value = try printed(memory, "com {d:.2} kg, a menor massa", .{result.best.mass}),
        .criterion = try printed(memory, "{d} m de altura em {d} m", .{ state.z_warning, state.x_warning }),
        .group = "MTOW",
    };
    var wheels: [model.limits.gear_legs]model.PlacedWheel = undefined;
    for (wheels[0..state.aircraft.gear.placed(&wheels)]) |placed| {
        if (placed.kind != .main) continue;
        const leading = params_mod.macLeadingEdge(&state.aircraft);
        const chord = params_mod.references(&state.aircraft)[1];
        if (result.center_x >= placed.wheel.x) break;
        check.why = try printed(memory, "o CG fica atrás das rodas principais, que estão em x_CG {d:.3}: o avião senta na cauda", .{(leading - placed.wheel.x) / chord});
        check.fix = "rodas principais mais para trás ou CG mais para a frente";
        return check;
    }
    if (events.tLO <= 0) {
        check.why = "não sai do chão até o fim da pista";
        check.fix = "mais comando de profundor, mais sustentação ou menos massa";
    } else {
        check.why = try printed(memory, "sai do chão em {d:.1} m, mas não sobe até a altura pedida dentro da pista", .{events.nLO});
        check.fix = "menos massa, mais tração ou CG mais para trás";
    }
    return check;
}

/// o fim da Decolagem: os gráficos de todos os x_CG, o maior MTOW salvo para os outros modos e a decolagem dele de perto
fn finishTakeoff(run: *simulation.Run, state: *RunState) !void {
    const memory = state.memory;
    const figures = state.figures;
    try state.summary.appendSlice(memory, &.{
        .{ "massa_atual", try printed(memory, "{d:.4}", .{state.info.mass}) },
        .{ "x_warning", try printed(memory, "{d}", .{state.x_warning}) },
        .{ "z_warning", try printed(memory, "{d}", .{state.z_warning}) },
    });
    try centerSeries(state, figures, &state.summary);
    try state.summary.append(memory, .{ "simulações da busca", try printed(memory, "{d}", .{state.total_simulations}) });
    try state.checks.append(memory, .{
        .status = .info,
        .item = "x_CG testados",
        .value = try printed(memory, "{d}, de {d:.3} a {d:.3} da CMA", .{ state.center_percents.len, state.center_percents[0] / 100, state.center_percents[state.center_percents.len - 1] / 100 }),
        .criterion = switch (state.center_source) {
            .assembled => "a faixa do CG do Avião montado",
            .tail_stage => "a faixa do CG de Empenagem e comandos",
            .aircraft => "—",
        },
        .why = if (state.center_source != .aircraft) "do limite da frente ao de trás, com os coeficientes em cada um" else "só o x_CG do avião",
        .fix = if (state.center_source != .aircraft) "" else "x_CG testados → a faixa do CG",
        .group = "MTOW",
    });
    for (state.center_results.items) |result| if (result.vlm) |found| if (found.Cma >= 0) {
        try state.checks.append(memory, .{ .status = .falha, .item = try printed(memory, "instável em arfagem no x_CG {d:.3}", .{result.percent / 100}), .value = try printed(memory, "C_mα = {d:.3} /rad (VLM)", .{found.Cma}), .criterion = "C_mα < 0", .why = "o CG está atrás do ponto neutro do VLM", .fix = "aumente a margem estática mínima", .group = "MTOW" });
    };
    for (state.center_results.items) |result| if (result.mtow == null) try state.checks.append(memory, try whyGrounded(state, result));
    const k = bestCenter(state) orelse {
        try state.checks.append(memory, .{ .status = .falha, .item = "não decola nem com a menor massa em nenhum x_CG", .value = "x_warning ou z_warning", .criterion = try printed(memory, "x ≤ {d} m, z = {d} m", .{ state.x_warning, state.z_warning }), .fix = "baixe o mínimo da massa, aumente a tração, a área de asa ou a pista", .group = "MTOW" });
        return;
    };
    const chosen = state.center_results.items[k];
    const mtow = chosen.mtow.?;
    const best = chosen.best;
    saveMtow(state.tables, .{ .source = fingerprint(run.aircraft), .x_warning = state.x_warning, .z_warning = state.z_warning, .loading = .{ .mass = mtow, .center_x = chosen.center_x }, .mass = mtow });
    try state.summary.appendSlice(memory, &.{
        .{ "MTOW (kg)", try printed(memory, "{d:.4}", .{mtow}) },
        .{ "MTOW: x_CG (m)", try printed(memory, "{d:.4}", .{chosen.percent / 100 * params_mod.references(&state.aircraft)[1]}) },
        .{ "MTOW: x_CG (razão da CMA)", try printed(memory, "{d:.4}", .{chosen.percent / 100}) },
        .{ "acionamento (m)", try printed(memory, "{d:.4}", .{best.best.position}) },
        .{ "δe (°)", try printed(memory, "{d}", .{best.best.deflection}) },
        .{ "n_dec (m)", try printed(memory, "{d:.4}", .{best.best.takeoff_point}) },
    });
    if (state.center_results.items.len > 1 and (k == 0 or k + 1 == state.center_results.items.len))
        try state.checks.append(memory, .{ .status = .info, .item = "o maior MTOW está numa ponta da faixa de CG", .value = try printed(memory, "x_CG = {d:.3}", .{chosen.percent / 100}), .criterion = "—", .why = "o limite da faixa segura o MTOW", .fix = "a faixa de CG muda com a empenagem e a margem mínima", .group = "MTOW" });
    try state.checks.append(memory, .{ .status = .info, .item = "MTOW", .value = try printed(memory, "{d:.2} kg", .{mtow}), .criterion = "x e z atendidos", .why = try printed(memory, "x_CG = {d:.3} ({d:.3} m); acionamento em {d:.1} m, δe = {d}°", .{ chosen.percent / 100, chosen.percent / 100 * params_mod.references(&state.aircraft)[1], best.best.position, best.best.deflection }), .fix = "salvo: na missão e nas curvas, Massa → 'MTOW salvo desta pista'", .group = "MTOW" });
    try optimizationSeries(state, best.tried, best.best);
    const loading: Loading = .{ .mass = mtow, .center_x = chosen.center_x };
    const flown = try loggedTakeoff(state, &state.aircraft, loading, best.best);
    if (flown.rows.len > 0) try takeoffSeries(state, flown.rows, flown.result.events);
    try takeoffChecks(state, &state.aircraft, best.best);
}

// ------------------------------------------------------------------ o resultado

fn writeResult(run: *simulation.Run, state: *RunState, out: *simulation.Writer) simulation.Error!void {
    _ = run;
    if (state.mode == .takeoff and !state.finished) {
        // no meio da Decolagem: só os gráficos dos x_CG terminados, montados de novo a cada vez
        const figures = try simulation.Figures.init(state.memory, &center_plots);
        var summary: std.ArrayList([2][]const u8) = .empty;
        try centerSeries(state, figures, &summary);
        try simulation.beginResult(out, summary.items, &.{});
        try figures.write(out, true);
        const tables = [_]simulation.Table{try centerTable(state)};
        try simulation.endResultWith(out, if (state.center_results.items.len > 0) &tables else &.{}, &.{});
        return;
    }
    try simulation.beginResult(out, state.summary.items, state.checks.items);
    try state.figures.write(out, true);
    const tables: []const simulation.Table = if (state.mode == .takeoff and state.center_results.items.len > 0) try state.memory.dupe(simulation.Table, &.{try centerTable(state)}) else &.{};
    try simulation.endResultMap(out, tables, &.{}, state.map);
}

const testing = std.testing;

test "Missão: a decolagem otimizada e a missão inteira no Convencional_original" {
    const gpa = testing.allocator;
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, "../data/aircraft/Convencional_original.aero", gpa, .limited(1 << 24));
    defer gpa.free(bytes);
    var diagnosis: model.Diag = .{};
    var loaded = try model.parse(gpa, bytes, &diagnosis);
    defer loaded.deinit();
    const registered = simulation.register(Mission);
    {
        var workspace = simulation.Workspace.init(gpa);
        defer workspace.deinit();
        var run = simulation.Run{ .arena = .init(gpa), .aircraft = &loaded.ac, .workspace = &workspace };
        defer run.arena.deinit();
        try registered.start(&run, simulation.Values.fromRequest(run.memory(), "\"values\": {\"mode\": \"missão\", \"busca\": \"grade\"}"));
        while (!try registered.advance(&run)) {}
        const state: *RunState = @ptrCast(@alignCast(run.state.?));
        // o acionamento que a busca acha (`takeoff_opt.optimize`, grade); os números do Python foram refeitos sem o patim
        // de cauda (o triciclo ficou só com as três rodas em 2026-12-23)
        try testing.expectApproxEqAbs(@as(f64, 33.0252144471497), state.best.?.position, 1e-6);
        try testing.expect(state.log.items.len > 100);
        // os números da Missão do Python no mesmo avião (`SimulationManager.run("mission", ...)`): o fim do voo e
        // o impacto da carga LAPES depois da busca do ponto de soltura
        const events = state.flight.r.ev;
        try testing.expectApproxEqAbs(@as(f64, 163.84000000041826), events.tend, 1e-6);
        try testing.expectApproxEqAbs(@as(f64, -0.33691277807263614), events.pk_n, 1e-6);
        try testing.expectApproxEqAbs(@as(f64, 16.419148442396295), events.nStop, 1e-6);
        var written: std.Io.Writer.Allocating = .init(gpa);
        defer written.deinit();
        try registered.result(&run, &written.writer);
        const outcome = try std.json.parseFromSlice(std.json.Value, gpa, written.written(), .{});
        defer outcome.deinit();
        try testing.expect(outcome.value.object.get("summary").?.object.get("status") != null);
        try testing.expect(outcome.value.object.get("plots").?.array.items.len > 10);
    }
}

/// roda um modo da Missão no avião e devolve o resumo (`summary`) do JSON do resultado
fn summaryOf(gpa: std.mem.Allocator, aircraft: *const Aircraft, request: []const u8) !std.json.Parsed(std.json.Value) {
    const registered = simulation.register(Mission);
    var workspace = simulation.Workspace.init(gpa);
    defer workspace.deinit();
    var run = simulation.Run{ .arena = .init(gpa), .aircraft = aircraft, .workspace = &workspace };
    defer run.arena.deinit();
    try registered.start(&run, simulation.Values.fromRequest(run.memory(), request));
    while (!try registered.advance(&run)) {}
    var written: std.Io.Writer.Allocating = .init(gpa);
    defer written.deinit();
    try registered.result(&run, &written.writer);
    return std.json.parseFromSlice(std.json.Value, gpa, written.written(), .{});
}

fn summaryNumber(parsed: std.json.Parsed(std.json.Value), key: []const u8) !f64 {
    const value = parsed.value.object.get("summary").?.object.get(key) orelse return error.TestUnexpectedResult;
    return switch (value) {
        .float => |number| number,
        .integer => |number| @floatFromInt(number),
        .string => |text| try std.fmt.parseFloat(f64, text),
        else => error.TestUnexpectedResult,
    };
}

test "Missão: raio mínimo de curva igual ao do Python" {
    const gpa = testing.allocator;
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, "../data/aircraft/Convencional_original.aero", gpa, .limited(1 << 24));
    defer gpa.free(bytes);
    var diagnosis: model.Diag = .{};
    var loaded = try model.parse(gpa, bytes, &diagnosis);
    defer loaded.deinit();
    const parsed = try summaryOf(gpa, &loaded.ac, "\"values\": {\"mode\": \"curvas: raio mínimo\"}");
    defer parsed.deinit();
    // `SimulationManager.run("mission", ac, {"mode": "curvas: raio mínimo"})` no Convencional_original
    try testing.expectApproxEqAbs(@as(f64, 53.0), try summaryNumber(parsed, "R_min @ 13 m/s"), 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 39.7), try summaryNumber(parsed, "R_min @ 15 m/s"), 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 29.5), try summaryNumber(parsed, "R_min @ 17 m/s"), 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 1.0749520553674288), try summaryNumber(parsed, "n no R_min @ 13 m/s"), 1e-3); // o resumo sai com 4 casas
}

test "Missão: Decolagem no x_CG do avião, o MTOW no limite da pista" {
    const gpa = testing.allocator;
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, "../data/aircraft/Convencional_original.aero", gpa, .limited(1 << 24));
    defer gpa.free(bytes);
    var diagnosis: model.Diag = .{};
    var loaded = try model.parse(gpa, bytes, &diagnosis);
    defer loaded.deinit();
    var request: [160]u8 = undefined;
    const parsed = try summaryOf(gpa, &loaded.ac, try std.fmt.bufPrint(&request, "\"values\": {{\"mode\": \"{s}\", \"x_cg_testados\": \"{s}\"}}", .{ Mode.takeoff.label(), center_choices[1] }));
    defer parsed.deinit();
    // o x_CG é o do avião inteiro, com a carga e os tanques (0,317 da CMA), o mesmo que a tela mostra
    try testing.expectApproxEqAbs(@as(f64, 0.3173), try summaryNumber(parsed, "MTOW: x_CG (razão da CMA)"), 1e-4);
    try testing.expectApproxEqAbs(@as(f64, 12.9708), try summaryNumber(parsed, "MTOW (kg)"), 2e-2);
    try testing.expect(try summaryNumber(parsed, "n_dec (m)") <= 60);
    // a busca direta voa dezenas de decolagens, não milhares
    try testing.expect(try summaryNumber(parsed, "simulações da busca") < 150);
}

test "Missão: a massa e o CG pedidos são os do avião inteiro, com os tanques" {
    const gpa = testing.allocator;
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, "../data/aircraft/Convencional_original.aero", gpa, .limited(1 << 24));
    defer gpa.free(bytes);
    var diagnosis: model.Diag = .{};
    var loaded = try model.parse(gpa, bytes, &diagnosis);
    defer loaded.deinit();
    const instance = try gpa.create(core.runner.Instance);
    defer gpa.destroy(instance);
    instance.* = .{};
    try configureFlight(&loaded.ac, instance, .{}, .{ .mass = 15, .center_x = -0.05 });
    const now = core.trim.Ctx.init(&instance.p, &instance.r.f);
    try testing.expectApproxEqAbs(@as(f64, 15), now.m, 1e-9);
    try testing.expectApproxEqAbs(@as(f64, -0.05), now.rcg[0], 1e-9);
}

test "Missão: o estudo no valor de agora dá o MTOW do modo MTOW" {
    const gpa = testing.allocator;
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, "../data/aircraft/Convencional_original.aero", gpa, .limited(1 << 24));
    defer gpa.free(bytes);
    var diagnosis: model.Diag = .{};
    var loaded = try model.parse(gpa, bytes, &diagnosis);
    defer loaded.deinit();
    const tilt = StudyVariable.tilt.current(&loaded.ac);
    var request: [256]u8 = undefined;
    const text = try std.fmt.bufPrint(&request, "\"values\": {{\"mode\": \"{s}\", \"study_from\": {d}, \"study_to\": {d}, \"study_steps\": 2}}", .{ Mode.study.label(), tilt, tilt + 4 });
    const parsed = try summaryOf(gpa, &loaded.ac, text);
    defer parsed.deinit();
    var key: [128]u8 = undefined;
    // o mesmo avião do modo MTOW: o mesmo MTOW (12,9708 kg, o do teste do MTOW)
    try testing.expectApproxEqAbs(@as(f64, 12.9708), try summaryNumber(parsed, try std.fmt.bufPrint(&key, "MTOW (kg), {s} = {d:.2}", .{ StudyVariable.tilt.label(), tilt })), 2e-2);
}

test "Missão: a Decolagem testa a faixa do CG guardada para o avião, e outro avião não herda a dela" {
    const gpa = testing.allocator;
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, "../data/aircraft/Convencional_original.aero", gpa, .limited(1 << 24));
    defer gpa.free(bytes);
    var diagnosis: model.Diag = .{};
    var loaded = try model.parse(gpa, bytes, &diagnosis);
    defer loaded.deinit();
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const memory = arena.allocator();
    var workspace = simulation.Workspace.init(gpa);
    defer workspace.deinit();
    // sem rodar o Avião montado: a faixa dele com os valores padrão (22,4 a 43,4 % da CMA, os limites da aba)
    loaded.ac.design_cg_percents = &.{};
    const found = try centerPercents(memory, &workspace, &loaded.ac, false);
    try testing.expectEqual(CenterSource.assembled, found.source);
    try testing.expectEqual(center_tables.Store.default_count, found.values.len);
    try testing.expectApproxEqAbs(@as(f64, 22.385), found.values[0], 1e-2);
    try testing.expectApproxEqAbs(@as(f64, 43.368), found.values[found.values.len - 1], 1e-2);
    // a que o Avião montado guardou vale no lugar dela
    const store = try workspace.tables(center_tables.Store);
    store.put(aircraft_model.derived.revision(&loaded.ac), &.{ 25, 30, 35 });
    try testing.expectEqualSlices(f64, &.{ 25, 30, 35 }, (try centerPercents(memory, &workspace, &loaded.ac, false)).values);
    // o avião mudou: a faixa guardada não é mais dele; e "só o do avião" dá um x_CG
    loaded.ac.mass.base_mass += 0.5;
    try testing.expect((try centerPercents(memory, &workspace, &loaded.ac, false)).values.len != 3);
    try testing.expectEqual(CenterSource.aircraft, (try centerPercents(memory, &workspace, &loaded.ac, true)).source);
}

/// roda a Missão com os campos de `values` até o fim e devolve o que ficou
fn finishedRun(run: *simulation.Run, values: []const u8) !*RunState {
    const registered = simulation.register(Mission);
    try registered.start(run, simulation.Values.fromRequest(run.memory(), values));
    while (!try registered.advance(run)) {}
    return @ptrCast(@alignCast(run.state.?));
}

test "Missão: o mapa do MTOW repete a busca nos mesmos x_CG e diz onde não decola" {
    const gpa = testing.allocator;
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, "../data/aircraft/Convencional_original.aero", gpa, .limited(1 << 24));
    defer gpa.free(bytes);
    var diagnosis: model.Diag = .{};
    var loaded = try model.parse(gpa, bytes, &diagnosis);
    defer loaded.deinit();
    var workspace = simulation.Workspace.init(gpa);
    defer workspace.deinit();
    var run = simulation.Run{ .arena = .init(gpa), .aircraft = &loaded.ac, .workspace = &workspace };
    defer run.arena.deinit();
    var request: [160]u8 = undefined;
    const state = try finishedRun(&run, try std.fmt.bufPrint(&request, "\"values\": {{\"mode\": \"{s}\", \"mapa_x\": 5, \"mapa_z\": 3}}", .{Mode.takeoff.label()}));
    const map = state.map.?;
    try testing.expectEqual(@as(usize, 5), map.ratios.len);
    try testing.expectEqual(@as(usize, 3), map.heights.len);
    // na altura do CG do avião, os x_CG do mapa são os da busca: o CG de trás (0,381) leva 13,37 kg e as pontas não decolam
    const own = map.points[map.ratios.len..][0..map.ratios.len];
    try testing.expectApproxEqAbs(@as(f64, 0.3812), map.ratios[3], 1e-3);
    try testing.expectApproxEqAbs(@as(f64, 13.37), own[3].?.mtow, 5e-2);
    try testing.expect(own[0] == null and own[4] == null);
    for (map.points) |found| if (found) |point| {
        try testing.expect(point.run <= map.x_warning + 0.2);
        try testing.expectEqual(simulation.TakeoffMap.samples, point.curves.height.len);
        // a curva passa mesmo do z_warning
        try testing.expect(std.mem.max(f64, point.curves.height) >= map.z_warning - 1e-2);
    };
    // com o CG mais alto o motor cabra mais e, à frente, o MTOW cresce
    try testing.expect(map.points[2 * map.ratios.len + 2].?.mtow > map.points[2].?.mtow);
    // o que a tela lê
    var written: std.Io.Writer.Allocating = .init(gpa);
    defer written.deinit();
    try simulation.register(Mission).result(&run, &written.writer);
    const parsed = try std.json.parseFromSlice(std.json.Value, gpa, written.written(), .{});
    defer parsed.deinit();
    try testing.expectEqual(@as(usize, 15), parsed.value.object.get("takeoff_map").?.object.get("points").?.array.items.len);
}

test "Missão: decolar do chão ou da mesa vale para a análise, sem mudar o avião" {
    const gpa = testing.allocator;
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, "../data/aircraft/Convencional_original.aero", gpa, .limited(1 << 24));
    defer gpa.free(bytes);
    var diagnosis: model.Diag = .{};
    var loaded = try model.parse(gpa, bytes, &diagnosis);
    defer loaded.deinit();
    var workspace = simulation.Workspace.init(gpa);
    defer workspace.deinit();
    var run = simulation.Run{ .arena = .init(gpa), .aircraft = &loaded.ac, .workspace = &workspace };
    defer run.arena.deinit();
    var request: [240]u8 = undefined;
    const values = try std.fmt.bufPrint(&request, "\"values\": {{\"mode\": \"{s}\", \"partida\": \"{s}\", \"mesa_comprimento\": 12, \"mesa_altura\": 0.8, \"z_warning\": -0.4}}", .{ Mode.takeoff.label(), departure_labels[1] });
    try simulation.register(Mission).start(&run, simulation.Values.fromRequest(run.memory(), values));
    const state: *RunState = @ptrCast(@alignCast(run.state.?));
    try testing.expectEqualStrings("mesa", state.aircraft.airfield.takeoff_from);
    try testing.expectEqual(@as(f64, 12), state.aircraft.airfield.table_length);
    try testing.expectEqual(@as(f64, 0.8), state.aircraft.airfield.table_height);
    try testing.expectEqualStrings("chão", loaded.ac.airfield.takeoff_from);
}
