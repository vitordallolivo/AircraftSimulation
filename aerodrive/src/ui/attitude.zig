//! O horizonte artificial do HUD (o instrumento do ícone do AeroDrive): o céu e o chão giram com a rolagem e sobem ou
//! descem com a arfagem, atrás do avião fixo no centro. Em volta, a escala de inclinação gira junto com o céu e o
//! índice fixo no alto marca a inclinação lida. As cores são meio transparentes: o voo aparece atrás. Só desenha; os
//! ângulos vêm do quadro do voo.
const std = @import("std");
const rl = @import("raylib");

/// a arfagem que cabe do centro até a borda do mostrador (graus): a escala da faixa vertical
const visible_pitch_deg: f32 = 30;
/// as marcas da escala de inclinação, em graus a partir do alto (dos dois lados)
const bank_marks = [_]f32{ 10, 20, 30, 45, 60 };
/// as linhas da escala de arfagem (graus): as de 10 em 10 são longas, as de 5 curtas
const pitch_lines = [_]f32{ -20, -15, -10, -5, 5, 10, 15, 20 };

const sky = rl.Color{ .r = 58, .g = 146, .b = 214, .a = 120 };
const ground = rl.Color{ .r = 138, .g = 92, .b = 50, .a = 130 };
const marking = rl.Color{ .r = 255, .g = 255, .b = 255, .a = 220 };
const symbol = rl.Color{ .r = 255, .g = 112, .b = 32, .a = 255 };
const bezel = rl.Color{ .r = 28, .g = 30, .b = 34, .a = 70 };

/// desenha o instrumento no quadrado `box` com a rolagem `roll` e a arfagem `pitch` (rad, como no quadro do voo:
/// rolagem positiva = asa direita para baixo, arfagem positiva = nariz para cima)
pub fn draw(box: rl.Rectangle, roll: f64, pitch: f64) void {
    const radius = @min(box.width, box.height) / 2 - 4;
    const center: rl.Vector2 = .{ .x = box.x + box.width / 2, .y = box.y + box.height / 2 };
    const bank: f32 = if (std.math.isFinite(roll)) @floatCast(roll) else 0;
    const pitch_deg: f32 = if (std.math.isFinite(pitch)) @floatCast(std.math.radiansToDegrees(pitch)) else 0;
    const per_degree = radius / visible_pitch_deg;
    // na tela (y para baixo): a direção do horizonte e a que aponta para o chão
    const along: rl.Vector2 = .{ .x = @cos(bank), .y = -@sin(bank) };
    const down: rl.Vector2 = .{ .x = @sin(bank), .y = @cos(bank) };
    const reach = 4 * radius;

    rl.beginScissorMode(@intFromFloat(box.x), @intFromFloat(box.y), @intFromFloat(box.width), @intFromFloat(box.height));
    // o chão: o lado de baixo da linha do horizonte, que desce quando o nariz sobe
    const horizon = add(center, scale(down, std.math.clamp(pitch_deg, -80, 80) * per_degree));
    const left = add(horizon, scale(along, -reach));
    const right = add(horizon, scale(along, reach));
    const far_left = add(left, scale(down, reach));
    const far_right = add(right, scale(down, reach));
    quad(left, right, far_right, far_left, ground);
    // o céu: só o lado de cima, para as duas cores não se somarem (o mostrador é meio transparente)
    quad(left, right, add(right, scale(down, -reach)), add(left, scale(down, -reach)), sky);
    rl.drawLineEx(left, right, 2, marking);
    // a escala de arfagem
    for (pitch_lines) |line| {
        const half: f32 = if (@mod(line, 10) == 0) radius * 0.32 else radius * 0.16;
        const middle = add(center, scale(down, (pitch_deg - line) * per_degree));
        rl.drawLineEx(add(middle, scale(along, -half)), add(middle, scale(along, half)), 1.5, marking);
    }
    // a escala de inclinação, no céu, girando com ele
    for (bank_marks) |mark| for ([_]f32{ -1, 1 }) |side| {
        const angle = std.math.degreesToRadians(mark * side) - bank;
        const outward: rl.Vector2 = .{ .x = @sin(angle), .y = -@cos(angle) };
        const length: f32 = if (@mod(mark, 30) == 0) 0.16 else 0.09;
        rl.drawLineEx(add(center, scale(outward, radius * (0.92 - length))), add(center, scale(outward, radius * 0.92)), 2, marking);
    };
    // a moldura quadrada: tampa o que passa do círculo (cortada no quadrado)
    rl.drawRing(center, radius, radius * 1.5, 0, 360, 72, bezel);
    rl.endScissorMode();
    // o índice fixo da inclinação, no alto
    const tip: rl.Vector2 = .{ .x = center.x, .y = center.y - radius * 0.8 };
    rl.drawTriangle(tip, .{ .x = tip.x + radius * 0.07, .y = tip.y + radius * 0.13 }, .{ .x = tip.x - radius * 0.07, .y = tip.y + radius * 0.13 }, symbol);
    rl.drawTriangle(tip, .{ .x = tip.x - radius * 0.07, .y = tip.y + radius * 0.13 }, .{ .x = tip.x + radius * 0.07, .y = tip.y + radius * 0.13 }, symbol);
    // o avião fixo: as duas asas e o ponto do nariz
    const wing = radius * 0.42;
    const gap = radius * 0.1;
    rl.drawLineEx(.{ .x = center.x - wing, .y = center.y }, .{ .x = center.x - gap, .y = center.y }, 4, symbol);
    rl.drawLineEx(.{ .x = center.x + gap, .y = center.y }, .{ .x = center.x + wing, .y = center.y }, 4, symbol);
    rl.drawCircleV(center, 4, symbol);
}

fn add(a: rl.Vector2, b: rl.Vector2) rl.Vector2 {
    return .{ .x = a.x + b.x, .y = a.y + b.y };
}

fn scale(a: rl.Vector2, factor: f32) rl.Vector2 {
    return .{ .x = a.x * factor, .y = a.y * factor };
}

/// um quadrilátero cheio (dois triângulos, nas duas ordens: o raylib só pinta os de um sentido)
fn quad(a: rl.Vector2, b: rl.Vector2, c: rl.Vector2, d: rl.Vector2, color: rl.Color) void {
    rl.drawTriangle(a, b, c, color);
    rl.drawTriangle(a, c, b, color);
    rl.drawTriangle(a, c, d, color);
    rl.drawTriangle(a, d, c, color);
}
