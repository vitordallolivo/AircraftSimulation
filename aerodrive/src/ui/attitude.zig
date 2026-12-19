//! O horizonte artificial do HUD (o instrumento do ícone do AeroDrive): o horizonte gira com a rolagem e sobe ou desce
//! com a arfagem, atrás do avião fixo no centro. Há alguns desenhos (`Style`), do instrumento cheio ao só de linhas;
//! todos usam a mesma conta (`Horizon`). Só desenha; os ângulos vêm do quadro do voo.
const std = @import("std");
const rl = @import("raylib");

/// o desenho do instrumento
pub const Style = enum {
    /// o instrumento de painel: céu e chão cheios, escalas de arfagem e de inclinação, moldura quadrada
    classic,
    /// um disco de duas cores lisas, sem moldura nem escala de arfagem, com o contorno fino
    disc,
    /// só linhas, sem cor de fundo: o horizonte, a escala de arfagem e o contorno, como um HUD de avião de caça
    lines,
    /// o mínimo: o horizonte dentro do círculo e o arco da inclinação no alto
    arc,
    /// vidro escuro: um disco preto semitransparente, o lado do chão mais escuro, só a linha do horizonte
    glass,
    /// cores escuras semitransparentes (céu azul-noite, chão marrom-escuro), contorno e escala de arfagem finos
    tinted,
    /// o disco preto semitransparente com as linhas do HUD (horizonte, arfagem e inclinação)
    smoke,
    /// só um anel escuro com a escala de inclinação; o centro fica aberto, com o horizonte e o avião
    halo,
};

/// a arfagem que cabe do centro até a borda do mostrador (graus): a escala da faixa vertical
const visible_pitch_deg: f32 = 30;
/// as marcas da escala de inclinação, em graus a partir do alto (dos dois lados)
const bank_marks = [_]f32{ 10, 20, 30, 45, 60 };
/// as linhas da escala de arfagem (graus): as de 10 em 10 são longas, as de 5 curtas
const pitch_lines = [_]f32{ -20, -15, -10, -5, 5, 10, 15, 20 };
/// os pontos do contorno de um círculo (o chão é um polígono com eles)
const circle_points = 64;

const sky = rl.Color{ .r = 58, .g = 146, .b = 214, .a = 255 };
const ground = rl.Color{ .r = 138, .g = 92, .b = 50, .a = 255 };
const marking = rl.Color{ .r = 245, .g = 245, .b = 245, .a = 255 };
const symbol = rl.Color{ .r = 255, .g = 112, .b = 32, .a = 255 };
const bezel = rl.Color{ .r = 28, .g = 30, .b = 34, .a = 255 };
/// a sombra das linhas dos desenhos sem fundo, para ler sobre o céu e sobre o chão
const shade = rl.Color{ .r = 0, .g = 0, .b = 0, .a = 90 };
const faint = rl.Color{ .r = 255, .g = 255, .b = 255, .a = 150 };
/// os tons escuros semitransparentes
const smoked = rl.Color{ .r = 0, .g = 0, .b = 0, .a = 120 };
const smoked_ground = rl.Color{ .r = 0, .g = 0, .b = 0, .a = 80 };
const night_sky = rl.Color{ .r = 16, .g = 36, .b = 66, .a = 160 };
const dark_ground = rl.Color{ .r = 52, .g = 34, .b = 18, .a = 170 };
const thin = rl.Color{ .r = 255, .g = 255, .b = 255, .a = 70 };

/// a posição do horizonte no mostrador
const Horizon = struct {
    center: rl.Vector2,
    radius: f32,
    bank: f32,
    pitch_deg: f32,
    per_degree: f32,
    /// na tela (y para baixo): a direção do horizonte e a que aponta para o chão
    along: rl.Vector2,
    down: rl.Vector2,

    fn of(box: rl.Rectangle, roll: f64, pitch: f64) Horizon {
        const radius = @min(box.width, box.height) / 2 - 4;
        const bank: f32 = if (std.math.isFinite(roll)) @floatCast(roll) else 0;
        return .{
            .center = .{ .x = box.x + box.width / 2, .y = box.y + box.height / 2 },
            .radius = radius,
            .bank = bank,
            .pitch_deg = if (std.math.isFinite(pitch)) @floatCast(std.math.radiansToDegrees(pitch)) else 0,
            .per_degree = radius / visible_pitch_deg,
            .along = .{ .x = @cos(bank), .y = -@sin(bank) },
            .down = .{ .x = @sin(bank), .y = @cos(bank) },
        };
    }

    /// a distância do centro até a linha de arfagem `line` (graus), para o lado do chão
    fn offset(h: Horizon, line: f32) f32 {
        return std.math.clamp(h.pitch_deg - line, -80, 80) * h.per_degree;
    }

    /// a linha de arfagem `line` cortada no círculo de raio `limit` (null: fora dele)
    fn chord(h: Horizon, line: f32, limit: f32) ?[2]rl.Vector2 {
        const distance = h.offset(line);
        if (@abs(distance) >= limit) return null;
        const half = @sqrt(limit * limit - distance * distance);
        const middle = add(h.center, scale(h.down, distance));
        return .{ add(middle, scale(h.along, -half)), add(middle, scale(h.along, half)) };
    }
};

/// desenha o instrumento no quadrado `box` com a rolagem `roll` e a arfagem `pitch` (rad, como no quadro do voo:
/// rolagem positiva = asa direita para baixo, arfagem positiva = nariz para cima)
pub fn draw(box: rl.Rectangle, roll: f64, pitch: f64, style: Style) void {
    const h = Horizon.of(box, roll, pitch);
    switch (style) {
        .classic => classic(box, h),
        .disc => disc(h),
        .lines => lines(h),
        .arc => arcOnly(h),
        .glass => glass(h),
        .tinted => tinted(h),
        .smoke => smoke(h),
        .halo => halo(h),
    }
}

fn classic(box: rl.Rectangle, h: Horizon) void {
    rl.drawRectangleRounded(box, 0.12, 6, bezel);
    halves(h, sky, ground);
    if (h.chord(0, h.radius)) |line| rl.drawLineEx(line[0], line[1], 2, marking);
    pitchLadder(h, null);
    bankScale(h, null, 0.92);
    bankIndex(h, symbol);
    plane(h, 4);
}

fn disc(h: Horizon) void {
    halves(h, sky, ground);
    if (h.chord(0, h.radius)) |line| rl.drawLineEx(line[0], line[1], 2, marking);
    rl.drawRing(h.center, h.radius - 1, h.radius + 1, 0, 360, circle_points, marking);
    bankIndex(h, marking);
    plane(h, 4);
}

fn lines(h: Horizon) void {
    rl.drawRing(h.center, h.radius - 1, h.radius + 1, 0, 360, circle_points, faint);
    if (h.chord(0, h.radius - 4)) |line| shadowed(line[0], line[1], 3);
    pitchLadder(h, shade);
    bankScale(h, shade, 0.98);
    bankIndex(h, symbol);
    plane(h, 3);
}

fn arcOnly(h: Horizon) void {
    // o arco de ±60° no alto, girando com o céu (o raylib mede o ângulo a partir de +x, no sentido horário da tela)
    const top = std.math.radiansToDegrees(-h.bank) - 90;
    rl.drawRing(h.center, h.radius - 2, h.radius + 1, top - 60, top + 60, 32, marking);
    bankScale(h, null, 1.0);
    if (h.chord(0, h.radius * 0.85)) |line| shadowed(line[0], line[1], 3);
    bankIndex(h, symbol);
    plane(h, 3);
}

fn glass(h: Horizon) void {
    rl.drawCircleV(h.center, h.radius, smoked);
    groundSegment(h, smoked_ground);
    if (h.chord(0, h.radius)) |line| rl.drawLineEx(line[0], line[1], 2, marking);
    rl.drawRing(h.center, h.radius - 1, h.radius, 0, 360, circle_points, thin);
    bankIndex(h, marking);
    plane(h, 3);
}

fn tinted(h: Horizon) void {
    halves(h, night_sky, dark_ground);
    if (h.chord(0, h.radius)) |line| rl.drawLineEx(line[0], line[1], 2, marking);
    pitchLadder(h, null);
    rl.drawRing(h.center, h.radius - 1, h.radius, 0, 360, circle_points, thin);
    bankIndex(h, marking);
    plane(h, 3);
}

fn smoke(h: Horizon) void {
    rl.drawCircleV(h.center, h.radius, smoked);
    if (h.chord(0, h.radius - 4)) |line| rl.drawLineEx(line[0], line[1], 2, marking);
    pitchLadder(h, null);
    bankScale(h, null, 0.95);
    bankIndex(h, symbol);
    plane(h, 3);
}

fn halo(h: Horizon) void {
    rl.drawRing(h.center, h.radius * 0.8, h.radius, 0, 360, circle_points, smoked);
    bankScale(h, null, 0.97);
    if (h.chord(0, h.radius * 0.8)) |line| shadowed(line[0], line[1], 2);
    bankIndex(h, symbol);
    plane(h, 3);
}

/// uma linha branca com a sombra logo abaixo
fn shadowed(from: rl.Vector2, to: rl.Vector2, thickness: f32) void {
    rl.drawLineEx(.{ .x = from.x, .y = from.y + 1.5 }, .{ .x = to.x, .y = to.y + 1.5 }, thickness, shade);
    rl.drawLineEx(from, to, thickness, marking);
}

/// o céu e o chão dentro do círculo, nas cores dadas
fn halves(h: Horizon, sky_color: rl.Color, ground_color: rl.Color) void {
    const distance = h.offset(0);
    if (distance <= -h.radius) return rl.drawCircleV(h.center, h.radius, ground_color); // só chão
    // com cores semitransparentes, o céu não pode ficar por baixo do chão: o céu é o segmento de cima
    if (sky_color.a == 255) rl.drawCircleV(h.center, h.radius, sky_color) else segment(h, -1, sky_color);
    groundSegment(h, ground_color);
}

/// o chão: o segmento do círculo do lado de baixo do horizonte
fn groundSegment(h: Horizon, color: rl.Color) void {
    segment(h, 1, color);
}

/// o segmento do círculo de um lado do horizonte (`side` = 1: o do chão; −1: o do céu)
fn segment(h: Horizon, side: f32, color: rl.Color) void {
    const distance = side * h.offset(0);
    if (distance >= h.radius) return; // esse lado não aparece
    if (distance <= -h.radius) return rl.drawCircleV(h.center, h.radius, color); // o lado ocupa tudo
    var points: [circle_points + 1]rl.Vector2 = undefined;
    const span = std.math.acos(distance / h.radius); // meia abertura do arco, a partir da direção do lado
    const middle = std.math.atan2(side * h.down.y, side * h.down.x);
    for (&points, 0..) |*point, k| {
        const angle = middle - span + 2 * span * @as(f32, @floatFromInt(k)) / circle_points;
        point.* = .{ .x = h.center.x + h.radius * @cos(angle), .y = h.center.y + h.radius * @sin(angle) };
    }
    // um polígono convexo, em triângulos nas duas ordens (o raylib só pinta os de um sentido)
    for (1..points.len - 1) |k| {
        rl.drawTriangle(points[0], points[k], points[k + 1], color);
        rl.drawTriangle(points[0], points[k + 1], points[k], color);
    }
}

fn pitchLadder(h: Horizon, shadow: ?rl.Color) void {
    for (pitch_lines) |line| {
        const half: f32 = if (@mod(line, 10) == 0) h.radius * 0.32 else h.radius * 0.16;
        const distance = h.offset(line);
        if (@abs(distance) > h.radius * 0.8) continue;
        const middle = add(h.center, scale(h.down, distance));
        const from = add(middle, scale(h.along, -half));
        const to = add(middle, scale(h.along, half));
        if (shadow) |dark| rl.drawLineEx(.{ .x = from.x, .y = from.y + 1.5 }, .{ .x = to.x, .y = to.y + 1.5 }, 1.5, dark);
        rl.drawLineEx(from, to, 1.5, marking);
    }
}

/// as marcas da inclinação, girando com o céu, até `outer` do raio
fn bankScale(h: Horizon, shadow: ?rl.Color, outer: f32) void {
    for (bank_marks) |mark| for ([_]f32{ -1, 1 }) |side| {
        const angle = std.math.degreesToRadians(mark * side) - h.bank;
        const outward: rl.Vector2 = .{ .x = @sin(angle), .y = -@cos(angle) };
        const length: f32 = if (@mod(mark, 30) == 0) 0.16 else 0.09;
        const from = add(h.center, scale(outward, h.radius * (outer - length)));
        const to = add(h.center, scale(outward, h.radius * outer));
        if (shadow) |dark| rl.drawLineEx(.{ .x = from.x, .y = from.y + 1.5 }, .{ .x = to.x, .y = to.y + 1.5 }, 2, dark);
        rl.drawLineEx(from, to, 2, marking);
    };
}

/// o índice fixo da inclinação, no alto
fn bankIndex(h: Horizon, color: rl.Color) void {
    const tip: rl.Vector2 = .{ .x = h.center.x, .y = h.center.y - h.radius * 0.8 };
    const left: rl.Vector2 = .{ .x = tip.x - h.radius * 0.07, .y = tip.y + h.radius * 0.13 };
    const right: rl.Vector2 = .{ .x = tip.x + h.radius * 0.07, .y = tip.y + h.radius * 0.13 };
    rl.drawTriangle(tip, left, right, color);
    rl.drawTriangle(tip, right, left, color);
}

/// o avião fixo: as duas asas e o ponto do nariz
fn plane(h: Horizon, thickness: f32) void {
    const wing = h.radius * 0.42;
    const gap = h.radius * 0.1;
    const c = h.center;
    rl.drawLineEx(.{ .x = c.x - wing, .y = c.y }, .{ .x = c.x - gap, .y = c.y }, thickness, symbol);
    rl.drawLineEx(.{ .x = c.x + gap, .y = c.y }, .{ .x = c.x + wing, .y = c.y }, thickness, symbol);
    rl.drawCircleV(c, thickness, symbol);
}

fn add(a: rl.Vector2, b: rl.Vector2) rl.Vector2 {
    return .{ .x = a.x + b.x, .y = a.y + b.y };
}

fn scale(a: rl.Vector2, factor: f32) rl.Vector2 {
    return .{ .x = a.x * factor, .y = a.y * factor };
}
