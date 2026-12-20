//! Leitura do controle e do teclado (raylib) → o que está apertado (`channels.Raw`) + botões de
//! ação do voo. Qual eixo faz o quê depende do esquema (`channels.Scheme`); as curvas ficam em
//! `channels.zig`. Os botões de ação vêm de `ch.Bindings` e as teclas de `ch.Keys`, os dois no perfil (trocados na
//! tela Teclado e controle). O padrão:
//!
//!   botão                       teclado    faz
//!   Start                       Esc / P    pausa
//!   Y                           M          manual ⇄ automático
//!   X                           L          solta o LAPES
//!   Back (View)                 G          grava / para
//!   B                           C          troca a câmera
//!   direcional ↑                R          recomeça
//!   —                           F3 ou Ctrl+Shift+D   painel de desempenho
//!
//! Teclado nos comandos: setas ↑↓ profundor, ← → aileron, A/D leme, W/S motor.
//! No navegador, depois do primeiro toque na tela, os manches e botões de `touch.zig` também valem
//! (só durante o voo: `touch_enabled`, que o App liga).
const std = @import("std");
const rl = @import("raylib");
const display = @import("../ui/display.zig");
const ch = @import("channels.zig");
const platform = @import("../sys/platform.zig");
const browser = @import("../sys/browser.zig");
const touch = @import("touch.zig");
const layout = @import("keyboard_layout.zig");

/// a combinação do painel de desempenho para o teclado de notebook em que o F3 é tecla de mídia (`devToggle`)
pub const dev_combo: [:0]const u8 = "Ctrl+Shift+D";

/// alguma tecla de `role` está apertada
pub fn keyDown(keys: ch.Keys, role: ch.KeyRole) bool {
    for (keys.get(role)) |code| if (code != 0 and rl.isKeyDown(layout.raylibKey(code))) return true;
    return false;
}

/// alguma tecla de `role` desceu neste quadro
pub fn keyPressed(keys: ch.Keys, role: ch.KeyRole) bool {
    for (keys.get(role)) |code| if (code != 0 and rl.isKeyPressed(layout.raylibKey(code))) return true;
    return false;
}

/// o que vai escrito na primeira tecla da ação (a dica das telas); vazio se a ação está sem tecla
pub fn actionKey(keys: ch.Keys, action: ch.Action) [:0]const u8 {
    for (keys.get(.ofAction(action))) |code| if (code != 0) return layout.name(code);
    return "";
}

/// o botão `pad` desceu neste quadro (falso sem botão ou sem controle)
pub fn padPressed(pad: ?ch.Pad) bool {
    const held = pad orelse return false;
    return rl.isGamepadAvailable(0) and rl.isGamepadButtonPressed(0, toRaylib(held));
}

/// a tecla do desenho que desceu neste quadro (para trocar a tecla de uma função), se houver
pub fn pressedKey() ?ch.KeyCode {
    for (layout.rows) |row| for (row) |key| {
        if (key.key != .null and rl.isKeyPressed(key.key)) return @intCast(@intFromEnum(key.key));
    };
    return null;
}

pub const Actions = struct {
    pause: bool = false,
    toggle_mode: bool = false,
    drop: bool = false,
    record: bool = false,
    camera: bool = false,
    restart: bool = false,
};

pub const Reader = struct {
    thr_key: ?f64 = null, // acelerador pelo teclado (W/S); null até a primeira tecla
    touch_enabled: bool = false, // o App liga só no voo (nos menus o toque é clique)
    touch_controls: touch.Controls = .{},
    touch_state: touch.State = .{},

    /// os controles por toque valem agora (navegador, já houve toque e estamos no voo)
    pub fn touchActive(r: *const Reader) bool {
        return platform.in_browser and r.touch_enabled and browser.touchSeen();
    }

    /// recomeça os manches por toque (acelerador em zero), no início de cada voo
    pub fn resetTouch(r: *Reader) void {
        r.touch_controls = .{};
        r.touch_state = .{};
    }

    /// lê os dedos na tela e põe os manches nos canais do teclado
    fn readTouch(r: *Reader, out: *ch.Raw) void {
        var fingers: [8]touch.Point = undefined;
        const count: usize = @intCast(std.math.clamp(rl.getTouchPointCount(), 0, fingers.len));
        for (fingers[0..count], 0..) |*finger, i| {
            const position = display.touchPosition(@intCast(i));
            finger.* = .{ .x = position.x, .y = position.y };
        }
        const area = touch.layout(@floatFromInt(display.width()), @floatFromInt(display.height()));
        r.touch_state = r.touch_controls.update(area, fingers[0..count]);
        out.key_elev = r.touch_state.elevator;
        out.key_ail = r.touch_state.aileron;
        out.key_rud = r.touch_state.rudder;
        out.key_thr = r.touch_state.throttle;
    }

    /// estado bruto (eixos do controle + teclado) neste quadro
    pub fn raw(r: *Reader, keys: ch.Keys, dt: f64) ch.Raw {
        var out: ch.Raw = .{};
        if (rl.isGamepadAvailable(0)) {
            out.lx = rl.getGamepadAxisMovement(0, .left_x);
            out.ly = rl.getGamepadAxisMovement(0, .left_y);
            out.rx = rl.getGamepadAxisMovement(0, .right_x);
            out.ry = rl.getGamepadAxisMovement(0, .right_y);
            if (platform.in_browser) { // o raylib web não traz os gatilhos como eixo: a página lê o valor
                out.rt = browser.gamepadTrigger(.right);
                out.lt = browser.gamepadTrigger(.left);
            } else {
                out.rt = 0.5 * (rl.getGamepadAxisMovement(0, .right_trigger) + 1);
                out.lt = 0.5 * (rl.getGamepadAxisMovement(0, .left_trigger) + 1);
            }
            out.lb = rl.isGamepadButtonDown(0, .left_trigger_1);
            out.rb = rl.isGamepadButtonDown(0, .right_trigger_1);
        }
        if (r.touchActive()) r.readTouch(&out);
        if (keyDown(keys, .pitch_up)) out.key_elev = 1;
        if (keyDown(keys, .pitch_down)) out.key_elev = -1;
        if (keyDown(keys, .roll_left)) out.key_ail = -1;
        if (keyDown(keys, .roll_right)) out.key_ail = 1;
        if (keyDown(keys, .yaw_left)) out.key_rud = -1;
        if (keyDown(keys, .yaw_right)) out.key_rud = 1;
        if (keyDown(keys, .throttle_up)) r.thr_key = @min(1, (r.thr_key orelse 0) + 0.6 * dt);
        if (keyDown(keys, .throttle_down)) r.thr_key = @max(0, (r.thr_key orelse 0) - 0.6 * dt);
        if (r.thr_key) |from_keys| out.key_thr = @max(from_keys, out.key_thr orelse 0);
        return out;
    }

    /// ações pelos botões configurados (menu Controle) e pelas teclas fixas
    pub fn actions(r: *const Reader, profile: ch.Profile) Actions {
        const touched = r.touchActive();
        const bind = profile.buttons;
        const keys = profile.keys;
        return .{
            .pause = keyPressed(keys, .pause) or padPressed(bind.pause) or (touched and r.touch_state.pressed(.pause)),
            .toggle_mode = keyPressed(keys, .mode) or padPressed(bind.mode) or (touched and r.touch_state.pressed(.mode)),
            .drop = keyPressed(keys, .drop) or padPressed(bind.drop) or (touched and r.touch_state.pressed(.drop)),
            .record = keyPressed(keys, .record) or padPressed(bind.record),
            .camera = keyPressed(keys, .camera) or padPressed(bind.camera) or (touched and r.touch_state.pressed(.camera)),
            .restart = keyPressed(keys, .restart) or padPressed(bind.restart),
        };
    }
};

/// atalho do painel de desempenho: F3, ou Ctrl+Shift+D para teclado de notebook em que o F3 é
/// tecla de mídia (sem Fn). Lê a fila de teclas do raylib, e não `isKeyPressed`, para não perder um
/// toque que desce e sobe entre dois quadros (no navegador isso acontece). É o único leitor da fila:
/// chamar uma vez por quadro.
pub fn devToggle(keys: ch.Keys) bool {
    const ctrl = rl.isKeyDown(.left_control) or rl.isKeyDown(.right_control);
    const shift = rl.isKeyDown(.left_shift) or rl.isKeyDown(.right_shift);
    var hit = false;
    while (true) {
        const key = rl.getKeyPressed();
        if (key == .null) break;
        if (keys.roleOf(@intCast(@intFromEnum(key))) == .dev_panel or (key == .d and ctrl and shift)) hit = true;
    }
    return hit;
}

pub fn toRaylib(p: ch.Pad) rl.GamepadButton {
    return switch (p) {
        .a => .right_face_down,
        .b => .right_face_right,
        .x => .right_face_left,
        .y => .right_face_up,
        .lb => .left_trigger_1,
        .rb => .right_trigger_1,
        .lt => .left_trigger_2,
        .rt => .right_trigger_2,
        .back => .middle_left,
        .start => .middle_right,
        .ls => .left_thumb,
        .rs => .right_thumb,
        .up => .left_face_up,
        .down => .left_face_down,
        .left => .left_face_left,
        .right => .left_face_right,
    };
}

/// o botão apertado neste quadro (para remapear), se houver
pub fn pressedButton() ?ch.Pad {
    if (!rl.isGamepadAvailable(0)) return null;
    inline for (@typeInfo(ch.Pad).@"enum".fields) |f| {
        const p: ch.Pad = @enumFromInt(f.value);
        if (rl.isGamepadButtonPressed(0, toRaylib(p))) return p;
    }
    return null;
}


// as teclas padrão do perfil (`channels.Keys`, sem raylib) são os códigos do raylib das teclas de sempre: conferido ao
// compilar o programa (os testes rodam sem o raylib)
comptime {
    const keys: ch.Keys = .{};
    const expected = [_]struct { role: ch.KeyRole, key: rl.KeyboardKey }{
        .{ .role = .pitch_down, .key = .up },          .{ .role = .pitch_up, .key = .down },
        .{ .role = .roll_left, .key = .left },         .{ .role = .roll_right, .key = .right },
        .{ .role = .yaw_left, .key = .a },             .{ .role = .yaw_right, .key = .d },
        .{ .role = .throttle_up, .key = .w },          .{ .role = .throttle_down, .key = .s },
        .{ .role = .pause, .key = .escape },           .{ .role = .mode, .key = .m },
        .{ .role = .drop, .key = .l },                 .{ .role = .record, .key = .g },
        .{ .role = .camera, .key = .c },               .{ .role = .restart, .key = .r },
        .{ .role = .dev_panel, .key = .f3 },           .{ .role = .fullscreen, .key = .f11 },
    };
    for (expected) |entry| {
        if (keys.get(entry.role)[0] != @intFromEnum(entry.key)) @compileError("tecla padrão errada: " ++ @tagName(entry.role));
    }
    if (keys.pause[1] != @intFromEnum(rl.KeyboardKey.p)) @compileError("a pausa também é o P");
}
