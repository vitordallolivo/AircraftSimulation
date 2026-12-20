//! Casos de carga: a lista única que a aba Cargas monta e que Estruturas lê. Cada caso diz o ponto de voo (ou de
//! solo) que carrega o avião: velocidade, fator de carga, α, β, os comandos, a rajada, a massa e a densidade. De onde
//! ele veio (`Source`) separa o que cada subaba manda: o V-n, o voo dinâmico (6GDL), as manobras da norma, o solo e os
//! casos escritos à mão. Uma subaba que roda de novo troca só os casos dela (`replaceSource`).
//!
//! A lista tem tamanho fixo (`max_cases`, memória estática, sem alocação) e mora em quem chama: a tela guarda uma e
//! passa o ponteiro (o "buffer" da lista). Nada aqui conhece a tela.
//!
//! Também ficam aqui:
//! - os casos do V-n (`fromVn`), com o fator de alívio da rajada escolhido (`Alleviation`);
//! - as manobras com comando da norma escolhida pelo usuário (`normManeuvers`): rolamento (14 CFR 23.349(b) e
//!   23.455(a)(2): ⅔ do n de manobra; aileron máximo em V_A; em V_C a deflexão que dá a mesma taxa de rolamento; em V_D
//!   ⅓ dela), leme (14 CFR 23.441: leme máximo de repente; derrapagem de ultrapassagem = fator × a estática; volta ao
//!   neutro) e profundor (deflexão máxima ± em V_A, 14 CFR 23.423; a conferir no texto). Os números (n, ângulos,
//!   fatores) vêm sempre do usuário; a norma é só a forma dos casos;
//! - o caso crítico de cada grandeza (`critical`).
//!
//! Fontes conferidas por busca no texto antigo da 14 CFR Part 23 (anterior à reescrita de 2017); a conferir no eCFR.
const std = @import("std");
const vn = @import("vn.zig");

pub const max_cases = 64;
pub const name_length = 40;

/// de onde o caso veio
pub const Source = enum(i32) {
    manual,
    vn,
    dynamic,
    maneuver,
    ground,

    /// o nome na tela
    pub fn label(source: Source) []const u8 {
        return switch (source) {
            .manual => "manual",
            .vn => "V-n",
            .dynamic => "Voo dinâmico",
            .maneuver => "Manobra da norma",
            .ground => "Solo",
        };
    }
};

/// o fator de alívio da rajada: Pratt (14 CFR 23.341(c): K_g = 0,88 μ_g/(5,3 + μ_g), fator empírico de massa) ou o de
/// Rosa (*Introdução ao Projeto Aeronáutico*, 2006: K = 0,5 (m/S)^0,25; a conferir no livro, inclusive as unidades:
/// aqui m em kg e S em m²)
pub const Alleviation = enum(i32) {
    pratt,
    rosa,

    /// o nome na tela, com o tipo do método
    pub fn label(alleviation: Alleviation) []const u8 {
        return switch (alleviation) {
            .pratt => "Pratt, FAR 23.341 (fator de massa empírico)",
            .rosa => "Rosa 2006 (K = 0,5·(m/S)^0,25; a conferir)",
        };
    }
};

/// um caso de carga. Ângulos em rad, velocidades em m/s; `alpha` NaN = o α sai da trimagem no fator de carga pedido.
/// A rajada é para cima (`gust_up`) e para a direita (`gust_side`), já com o fator de alívio
pub const Case = extern struct {
    name: [name_length]u8 = [_]u8{0} ** name_length,
    source: Source = .manual,
    enabled: i32 = 1,
    speed: f64 = 0,
    load_factor: f64 = 1,
    ultimate: f64 = 1, // n × fator de segurança
    alpha: f64 = std.math.nan(f64),
    beta: f64 = 0,
    elevator: f64 = 0,
    aileron: f64 = 0,
    rudder: f64 = 0,
    roll_rate: f64 = 0, // rad/s (manobras de rolamento)
    yaw_rate: f64 = 0, // rad/s
    gust_up: f64 = 0,
    gust_side: f64 = 0,
    mass: f64 = 0, // kg (0: a do avião)
    density: f64 = 0, // kg/m³ (0: a do avião)
    load_factor_x: f64 = 0, // n ao longo de x do corpo (casos de solo: o arrasto das rodas sobre o peso)
    load_factor_y: f64 = 0, // n ao longo de y do corpo (casos de solo: a carga lateral sobre o peso)

    /// o nome como texto (até o primeiro zero)
    pub fn title(case: *const Case) []const u8 {
        return std.mem.sliceTo(&case.name, 0);
    }

    /// troca o nome (cortado no tamanho que cabe)
    pub fn rename(case: *Case, text: []const u8) void {
        @memset(&case.name, 0);
        const count = @min(text.len, name_length - 1);
        @memcpy(case.name[0..count], text[0..count]);
    }

    /// o α foi pedido (falso: sai da trimagem)
    pub fn imposedAlpha(case: *const Case) bool {
        return !std.math.isNan(case.alpha);
    }
};

pub const Error = error{ListFull};

/// a lista de casos, de quem chama
pub const List = struct {
    items: [max_cases]Case = [_]Case{.{}} ** max_cases,
    count: usize = 0,

    /// os casos de agora
    pub fn slice(list: *List) []Case {
        return list.items[0..list.count];
    }

    /// os casos de agora, só leitura
    pub fn view(list: *const List) []const Case {
        return list.items[0..list.count];
    }

    /// põe um caso no fim
    pub fn add(list: *List, case: Case) Error!*Case {
        if (list.count >= max_cases) return error.ListFull;
        list.items[list.count] = case;
        list.count += 1;
        return &list.items[list.count - 1];
    }

    /// tira o caso `index` (os de depois sobem)
    pub fn remove(list: *List, index: usize) void {
        if (index >= list.count) return;
        for (index..list.count - 1) |i| list.items[i] = list.items[i + 1];
        list.count -= 1;
    }

    /// copia o caso `index` logo depois dele
    pub fn duplicate(list: *List, index: usize) Error!void {
        if (index >= list.count) return;
        if (list.count >= max_cases) return error.ListFull;
        var i = list.count;
        while (i > index + 1) : (i -= 1) list.items[i] = list.items[i - 1];
        list.items[index + 1] = list.items[index];
        list.count += 1;
    }

    /// tira todos os casos de `source` (os outros ficam na ordem)
    pub fn clearSource(list: *List, source: Source) void {
        var kept: usize = 0;
        for (list.items[0..list.count]) |case| {
            if (case.source == source) continue;
            list.items[kept] = case;
            kept += 1;
        }
        list.count = kept;
    }

    /// troca os casos de `source` pelos `cases` (a subaba rodou de novo)
    pub fn replaceSource(list: *List, source: Source, cases: []const Case) Error!void {
        list.clearSource(source);
        for (cases) |case| {
            var copy = case;
            copy.source = source;
            _ = try list.add(copy);
        }
    }
};

/// μ_g e o fator de alívio pelo método escolhido. `mass` (kg) e `area` (m²) só entram no de Rosa
pub fn alleviationFactor(method: Alleviation, aircraft: vn.VnAircraft, mass: f64, area: f64) f64 {
    return switch (method) {
        .pratt => vn.gustAlleviation(aircraft).factor,
        .rosa => if (area > 0 and mass > 0) 0.5 * std.math.pow(f64, mass / area, 0.25) else 0,
    };
}

/// Δn da rajada `gust` (m/s) em `speed` com o fator de alívio `factor` já escolhido (a mesma conta de `vn.gustIncrement`)
pub fn gustIncrementWith(aircraft: vn.VnAircraft, factor: f64, gust: f64, speed: f64) f64 {
    return aircraft.density * factor * gust * speed * aircraft.lift_slope / (2 * aircraft.wing_loading);
}

/// os casos do V-n em `out` (no máximo `vn.max_cases`): manobra e rajada, com a massa e a densidade do diagrama. Com
/// Rosa, as rajadas são refeitas com o fator dele; a manobra é a mesma
pub fn fromVn(result: vn.VnResult, norm: vn.VnNorm, aircraft: vn.VnAircraft, method: Alleviation, mass: f64, area: f64, out: []Case) usize {
    const factor = alleviationFactor(method, aircraft, mass, area);
    var count: usize = 0;
    var gust_index: usize = 0;
    for (result.cases[0..@intCast(result.case_count)]) |found| {
        if (count >= out.len) break;
        var case: Case = .{ .source = .vn, .speed = found.speed, .load_factor = found.load_factor, .mass = mass, .density = aircraft.density };
        if (found.kind == .gust) {
            const design_gust = if (found.speed <= norm.cruise_speed) norm.cruise_gust else norm.dive_gust;
            const up = gust_index % 2 == 0;
            gust_index += 1;
            if (method == .rosa) {
                const increment = gustIncrementWith(aircraft, factor, design_gust, found.speed);
                case.load_factor = if (up) 1 + increment else 1 - increment;
            }
            case.gust_up = (if (up) design_gust else -design_gust) * factor;
            var buffer: [name_length]u8 = undefined;
            case.rename(std.fmt.bufPrint(&buffer, "Rajada {s} em {d:.1} m/s", .{ if (up) "+" else "−", found.speed }) catch "Rajada");
        } else {
            var buffer: [name_length]u8 = undefined;
            case.rename(std.fmt.bufPrint(&buffer, "Manobra n = {d:.2} em {d:.1} m/s", .{ found.load_factor, found.speed }) catch "Manobra");
        }
        case.ultimate = case.load_factor * norm.safety_factor;
        out[count] = case;
        count += 1;
    }
    return count;
}

/// o que a forma das manobras da norma pede ao usuário: velocidades (m/s), comandos máximos (rad), o n de manobra
/// positivo, a fração dele no rolamento, a derrapagem estática (rad) e o fator da ultrapassagem
pub const NormInputs = extern struct {
    maneuver_speed: f64 = 0, // V_A
    cruise_speed: f64 = 0, // V_C
    dive_speed: f64 = 0, // V_D
    n_max: f64 = 0,
    roll_fraction: f64 = 2.0 / 3.0, // 23.349(b): ⅔
    dive_roll_fraction: f64 = 1.0 / 3.0, // 23.455(a)(2)(iii): ⅓ da taxa de V_A
    aileron_max: f64 = 0,
    elevator_max: f64 = 0,
    rudder_max: f64 = 0,
    static_sideslip: f64 = 0, // 23.441(a)(3): 15° no texto antigo
    overswing_factor: f64 = 1.5, // 23.441(a)(2)
    safety_factor: f64 = 1,
};

/// o tipo de entrada de uma manobra no 6GDL (`maneuver.zig`)
pub const ManeuverKind = enum(i32) {
    elevator_step,
    aileron_step,
    rudder_step,
    rudder_return, // derrapagem mantida e leme de volta ao neutro
    gust_vertical,
    gust_lateral,

    /// o nome na tela
    pub fn label(kind: ManeuverKind) []const u8 {
        return switch (kind) {
            .elevator_step => "Degrau de profundor",
            .aileron_step => "Degrau de aileron",
            .rudder_step => "Degrau de leme",
            .rudder_return => "Leme de volta ao neutro",
            .gust_vertical => "Rajada vertical",
            .gust_lateral => "Rajada lateral",
        };
    }
};

/// uma manobra a voar no 6GDL: a entrada, a velocidade, a amplitude (rad nos comandos, m/s na rajada), quando começa,
/// quanto leva para chegar (rampa; 0 = degrau), quanto fica (s) e se volta ao neutro depois
pub const Maneuver = extern struct {
    name: [name_length]u8 = [_]u8{0} ** name_length,
    kind: ManeuverKind = .elevator_step,
    liquid_free: i32 = 1,
    speed: f64 = 0,
    amplitude: f64 = 0,
    start: f64 = 1,
    rise: f64 = 0,
    hold: f64 = 0.5,
    span: f64 = 5,
    gust_length: f64 = 1, // s, a duração da rajada 1 − cos
    load_factor: f64 = 1, // o n antes da manobra (rolamento: ⅔ n_max; o voo é uma curva coordenada nesse n)
    target_roll_rate: f64 = 0, // rad/s; > 0: a amplitude é ajustada para dar esta taxa (`scaledRollAmplitude`)

    /// o nome como texto
    pub fn title(maneuver: *const Maneuver) []const u8 {
        return std.mem.sliceTo(&maneuver.name, 0);
    }

    /// troca o nome
    pub fn rename(maneuver: *Maneuver, text: []const u8) void {
        @memset(&maneuver.name, 0);
        const count = @min(text.len, name_length - 1);
        @memcpy(maneuver.name[0..count], text[0..count]);
    }
};

/// as manobras com comando da norma, na forma da 14 CFR Part 23 (texto antigo): profundor ±, rolamento em V_A, V_C e
/// V_D, leme (degrau, ultrapassagem e volta). O rolamento em V_C e V_D sai com `target_roll_rate` a preencher depois
/// do caso em V_A (`scaledRollAmplitude`). Devolve quantas escreveu em `out`
pub fn normManeuvers(inputs: NormInputs, out: []Maneuver) usize {
    var count: usize = 0;
    const roll_factor = inputs.roll_fraction * inputs.n_max;
    const list = [_]struct { name: []const u8, item: Maneuver }{
        .{ .name = "Cabrada em V_A", .item = .{ .kind = .elevator_step, .speed = inputs.maneuver_speed, .amplitude = -inputs.elevator_max } },
        .{ .name = "Picada em V_A", .item = .{ .kind = .elevator_step, .speed = inputs.maneuver_speed, .amplitude = inputs.elevator_max } },
        .{ .name = "Rolamento em V_A", .item = .{ .kind = .aileron_step, .speed = inputs.maneuver_speed, .amplitude = inputs.aileron_max, .load_factor = roll_factor } },
        .{ .name = "Rolamento em V_C", .item = .{ .kind = .aileron_step, .speed = inputs.cruise_speed, .amplitude = inputs.aileron_max, .load_factor = roll_factor } },
        .{ .name = "Rolamento em V_D", .item = .{ .kind = .aileron_step, .speed = inputs.dive_speed, .amplitude = inputs.aileron_max, .load_factor = roll_factor } },
        .{ .name = "Leme máximo em V_A", .item = .{ .kind = .rudder_step, .speed = inputs.maneuver_speed, .amplitude = inputs.rudder_max, .hold = 3 } },
        .{ .name = "Leme de volta ao neutro", .item = .{ .kind = .rudder_return, .speed = inputs.maneuver_speed, .amplitude = inputs.rudder_max } },
    };
    for (list) |entry| {
        if (count >= out.len) break;
        if (!(entry.item.speed > 0)) continue;
        out[count] = entry.item;
        out[count].rename(entry.name);
        count += 1;
    }
    return count;
}

/// a deflexão de aileron que dá a taxa de rolamento `target` (rad/s), sabendo que `amplitude` deu `found` na mesma
/// velocidade. No rolamento estacionário p b/(2V) = −(C_lδa/C_lp) δa, linear em δa numa V fixa (Etkin e Reid,
/// *Dynamics of Flight*, 3ª ed., resposta ao aileron; a conferir no PDF); limitada à deflexão máxima
pub fn scaledRollAmplitude(target: f64, found: f64, amplitude: f64) f64 {
    if (found == 0) return amplitude;
    const scaled = amplitude * target / found;
    return std.math.clamp(scaled, -@abs(amplitude), @abs(amplitude));
}

/// os picos de um voo (o que vira caso de carga): o maior e o menor n e quando, e os maiores |α|, |β|, |p|, |q|, |r|
pub const Peaks = extern struct {
    n_max: f64 = -std.math.inf(f64),
    n_max_time: f64 = 0,
    n_min: f64 = std.math.inf(f64),
    n_min_time: f64 = 0,
    alpha_max: f64 = 0,
    beta_max: f64 = 0,
    roll_rate_max: f64 = 0,
    pitch_rate_max: f64 = 0,
    yaw_rate_max: f64 = 0,
    speed_at_n_max: f64 = 0,
    alpha_at_n_max: f64 = 0,
    elevator_at_n_max: f64 = 0,
    aileron_at_roll_max: f64 = 0,
    rudder_at_beta_max: f64 = 0,
};

/// uma amostra do voo que `peaks` lê (o log do núcleo tem mais colunas; quem chama copia estas)
pub const Sample = struct {
    time: f64,
    load_factor: f64,
    speed: f64,
    alpha: f64,
    beta: f64,
    roll_rate: f64,
    pitch_rate: f64,
    yaw_rate: f64,
    elevator: f64,
    aileron: f64,
    rudder: f64,
};

/// os picos de `samples`, só depois de `after` segundos (a manobra começa ali)
pub fn peaks(samples: []const Sample, after: f64) Peaks {
    var found: Peaks = .{};
    for (samples) |sample| {
        if (sample.time < after) continue;
        if (sample.load_factor > found.n_max) {
            found.n_max = sample.load_factor;
            found.n_max_time = sample.time;
            found.speed_at_n_max = sample.speed;
            found.alpha_at_n_max = sample.alpha;
            found.elevator_at_n_max = sample.elevator;
        }
        if (sample.load_factor < found.n_min) {
            found.n_min = sample.load_factor;
            found.n_min_time = sample.time;
        }
        found.alpha_max = @max(found.alpha_max, @abs(sample.alpha));
        if (@abs(sample.beta) > found.beta_max) {
            found.beta_max = @abs(sample.beta);
            found.rudder_at_beta_max = sample.rudder;
        }
        if (@abs(sample.roll_rate) > found.roll_rate_max) {
            found.roll_rate_max = @abs(sample.roll_rate);
            found.aileron_at_roll_max = sample.aileron;
        }
        found.pitch_rate_max = @max(found.pitch_rate_max, @abs(sample.pitch_rate));
        found.yaw_rate_max = @max(found.yaw_rate_max, @abs(sample.yaw_rate));
    }
    return found;
}

/// os casos de carga que saem dos picos de uma manobra: o maior n (com α, comandos e taxas no instante) e, se ficou
/// abaixo de 1, o menor. Devolve quantos escreveu
pub fn fromPeaks(maneuver: Maneuver, found: Peaks, mass: f64, density: f64, safety_factor: f64, out: []Case) usize {
    var count: usize = 0;
    if (out.len == 0 or !std.math.isFinite(found.n_max)) return 0;
    var buffer: [name_length]u8 = undefined;
    var top: Case = .{
        .source = .dynamic,
        .speed = found.speed_at_n_max,
        .load_factor = found.n_max,
        .ultimate = found.n_max * safety_factor,
        .alpha = found.alpha_at_n_max,
        .elevator = found.elevator_at_n_max,
        .aileron = found.aileron_at_roll_max,
        .rudder = found.rudder_at_beta_max,
        .beta = found.beta_max,
        .roll_rate = found.roll_rate_max,
        .yaw_rate = found.yaw_rate_max,
        .mass = mass,
        .density = density,
    };
    top.rename(std.fmt.bufPrint(&buffer, "{s} (pico)", .{maneuver.title()}) catch maneuver.title());
    out[0] = top;
    count = 1;
    if (out.len > 1 and found.n_min < 1 and std.math.isFinite(found.n_min)) {
        var bottom = top;
        bottom.load_factor = found.n_min;
        bottom.ultimate = found.n_min * safety_factor;
        bottom.alpha = std.math.nan(f64);
        bottom.rename(std.fmt.bufPrint(&buffer, "{s} (vale)", .{maneuver.title()}) catch maneuver.title());
        out[1] = bottom;
        count = 2;
    }
    return count;
}

/// a grandeza que escolhe o caso crítico de um componente
pub const Measure = enum(i32) { root_bending, root_shear, root_torsion, hinge_moment, ground_vertical };

/// o índice do caso ligado de maior |valor| em `values` (um por caso, na ordem da lista); nulo se nenhum ligado
pub fn critical(cases: []const Case, values: []const f64) ?usize {
    var best: ?usize = null;
    var largest: f64 = -1;
    for (cases, values[0..cases.len], 0..) |case, value, i| {
        if (case.enabled == 0 or !std.math.isFinite(value)) continue;
        if (@abs(value) > largest) {
            largest = @abs(value);
            best = i;
        }
    }
    return best;
}
