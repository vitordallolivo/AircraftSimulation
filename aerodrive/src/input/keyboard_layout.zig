//! O desenho do teclado (ABNT, sem o numérico): as fileiras, a largura de cada tecla e o que vai escrito nela.
//! A tela Teclado e controle desenha a partir daqui, e o nome de uma tecla nas dicas (`name`) sai daqui também.
const rl = @import("raylib");
const ch = @import("channels.zig");

/// uma tecla do desenho: o que vai escrito, a tecla do raylib e a largura (em teclas)
pub const Key = struct { cap: [:0]const u8, key: rl.KeyboardKey, width: f32 = 1 };
/// um vão no desenho (entre o Esc e as F, por exemplo)
fn gap(width: f32) Key {
    return .{ .cap = "", .key = .null, .width = width };
}

const row_function = [_]Key{ .{ .cap = "Esc", .key = .escape }, gap(1), .{ .cap = "F1", .key = .f1 }, .{ .cap = "F2", .key = .f2 }, .{ .cap = "F3", .key = .f3 }, .{ .cap = "F4", .key = .f4 }, gap(0.5), .{ .cap = "F5", .key = .f5 }, .{ .cap = "F6", .key = .f6 }, .{ .cap = "F7", .key = .f7 }, .{ .cap = "F8", .key = .f8 }, gap(0.5), .{ .cap = "F9", .key = .f9 }, .{ .cap = "F10", .key = .f10 }, .{ .cap = "F11", .key = .f11 }, .{ .cap = "F12", .key = .f12 } };
const row_numbers = [_]Key{ .{ .cap = "'", .key = .grave }, .{ .cap = "1", .key = .one }, .{ .cap = "2", .key = .two }, .{ .cap = "3", .key = .three }, .{ .cap = "4", .key = .four }, .{ .cap = "5", .key = .five }, .{ .cap = "6", .key = .six }, .{ .cap = "7", .key = .seven }, .{ .cap = "8", .key = .eight }, .{ .cap = "9", .key = .nine }, .{ .cap = "0", .key = .zero }, .{ .cap = "-", .key = .minus }, .{ .cap = "=", .key = .equal }, .{ .cap = "Apagar", .key = .backspace, .width = 2 } };
const row_top = [_]Key{ .{ .cap = "Tab", .key = .tab, .width = 1.5 }, .{ .cap = "Q", .key = .q }, .{ .cap = "W", .key = .w }, .{ .cap = "E", .key = .e }, .{ .cap = "R", .key = .r }, .{ .cap = "T", .key = .t }, .{ .cap = "Y", .key = .y }, .{ .cap = "U", .key = .u }, .{ .cap = "I", .key = .i }, .{ .cap = "O", .key = .o }, .{ .cap = "P", .key = .p }, .{ .cap = "[", .key = .left_bracket }, .{ .cap = "]", .key = .right_bracket }, .{ .cap = "\\", .key = .backslash, .width = 1.5 } };
const row_home = [_]Key{ .{ .cap = "Caps", .key = .caps_lock, .width = 1.75 }, .{ .cap = "A", .key = .a }, .{ .cap = "S", .key = .s }, .{ .cap = "D", .key = .d }, .{ .cap = "F", .key = .f }, .{ .cap = "G", .key = .g }, .{ .cap = "H", .key = .h }, .{ .cap = "J", .key = .j }, .{ .cap = "K", .key = .k }, .{ .cap = "L", .key = .l }, .{ .cap = "Ç", .key = .semicolon }, .{ .cap = "~", .key = .apostrophe }, .{ .cap = "Enter", .key = .enter, .width = 2.25 } };
const row_bottom = [_]Key{ .{ .cap = "Shift", .key = .left_shift, .width = 2.25 }, .{ .cap = "Z", .key = .z }, .{ .cap = "X", .key = .x }, .{ .cap = "C", .key = .c }, .{ .cap = "V", .key = .v }, .{ .cap = "B", .key = .b }, .{ .cap = "N", .key = .n }, .{ .cap = "M", .key = .m }, .{ .cap = ",", .key = .comma }, .{ .cap = ".", .key = .period }, .{ .cap = ";", .key = .slash }, .{ .cap = "Shift", .key = .right_shift, .width = 2.75 }, gap(1.5), .{ .cap = "↑", .key = .up } };
const row_space = [_]Key{ .{ .cap = "Ctrl", .key = .left_control, .width = 1.5 }, .{ .cap = "Alt", .key = .left_alt, .width = 1.5 }, .{ .cap = "", .key = .space, .width = 7 }, .{ .cap = "Alt", .key = .right_alt, .width = 1.5 }, .{ .cap = "Ctrl", .key = .right_control, .width = 3.5 }, gap(0.5), .{ .cap = "←", .key = .left }, .{ .cap = "↓", .key = .down }, .{ .cap = "→", .key = .right } };
pub const rows = [_][]const Key{ &row_function, &row_numbers, &row_top, &row_home, &row_bottom, &row_space };
/// a largura do teclado inteiro, em teclas (a fileira de baixo, com as setas)
pub const keyboard_units: f32 = 18.5;
/// o espaço entre as teclas, em fração da tecla
pub const key_spacing: f32 = 0.12;

/// o que vai escrito na tecla de código `code` (vazio se ela não está no desenho)
pub fn name(code: ch.KeyCode) [:0]const u8 {
    if (code == 0) return "";
    for (rows) |row| for (row) |key| {
        if (key.key != .null and @intFromEnum(key.key) == code) return if (key.key == .space) "Espaço" else key.cap;
    };
    return "?";
}

/// a tecla do raylib de `code`
pub fn raylibKey(code: ch.KeyCode) rl.KeyboardKey {
    return @enumFromInt(code);
}
