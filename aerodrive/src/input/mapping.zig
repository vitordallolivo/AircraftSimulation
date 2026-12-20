//! O que cada peça do controle faz, peça por peça (a tela Teclado e controle troca por aqui): um analógico tem dois
//! eixos, o direcional tem quatro botões, e cada eixo ou botão é uma posição (`Slot`) que faz uma função
//! (`Function`): um comando (profundor, aileron, leme, motor), uma ação do voo, o leme em rampa no LB/RB, ou nada.
//! Sem raylib: só lê e muda o `channels.Profile`.
const std = @import("std");
const ch = @import("channels.zig");

/// as peças do desenho do controle
pub const Part = enum {
    lt,
    lb,
    back,
    ls,
    dpad,
    rt,
    rb,
    y,
    x,
    b,
    a,
    start,
    rs,

    /// o nome da peça (o título da janela de troca)
    pub fn label(part: Part) [:0]const u8 {
        return switch (part) {
            .lt => "Gatilho LT",
            .rt => "Gatilho RT",
            .lb => "LB",
            .rb => "RB",
            .back => "BACK",
            .start => "START",
            .ls => "Analógico esquerdo",
            .rs => "Analógico direito",
            .dpad => "Direcional",
            .y => "Y",
            .x => "X",
            .b => "B",
            .a => "A",
        };
    }

    /// as posições da peça, na ordem em que a janela mostra
    pub fn slots(part: Part) []const Slot {
        return switch (part) {
            .ls => &.{ .{ .axis = .lx }, .{ .axis = .ly } },
            .rs => &.{ .{ .axis = .rx }, .{ .axis = .ry } },
            .lt => &.{.{ .trigger = .lt }},
            .rt => &.{.{ .trigger = .rt }},
            .lb => &.{.{ .shoulder = .lb }},
            .rb => &.{.{ .shoulder = .rb }},
            .dpad => &.{ .{ .button = .up }, .{ .button = .down }, .{ .button = .left }, .{ .button = .right } },
            inline .back, .start, .y, .x, .b, .a => |tag| &.{.{ .button = @field(ch.Pad, @tagName(tag)) }},
        };
    }
};

/// uma posição do controle: um eixo de analógico, um gatilho (eixo e botão), um ombro (LB/RB) ou um botão
pub const Slot = union(enum) {
    axis: ch.Source,
    trigger: ch.Pad,
    shoulder: ch.Pad,
    button: ch.Pad,

    /// o nome curto da posição dentro da peça ("← →", "↑") ; vazio quando a peça só tem uma
    pub fn label(slot: Slot) [:0]const u8 {
        return switch (slot) {
            .axis => |source| if (source == .lx or source == .rx) "← →" else "↑↓",
            .button => |button| switch (button) {
                .up => "↑",
                .down => "↓",
                .left => "←",
                .right => "→",
                else => "",
            },
            else => "",
        };
    }

    fn pad(slot: Slot) ?ch.Pad {
        return switch (slot) {
            .axis => null,
            .trigger, .shoulder, .button => |held| held,
        };
    }
};

/// os quatro comandos, na ordem das fontes do perfil
pub const Command = enum {
    elevator,
    aileron,
    rudder,
    throttle,

    pub fn label(command: Command) [:0]const u8 {
        return switch (command) {
            .elevator => "Profundor",
            .aileron => "Aileron",
            .rudder => "Leme",
            .throttle => "Motor",
        };
    }

    fn source(command: Command, profile: *ch.Profile) *ch.Source {
        return switch (command) {
            .elevator => &profile.src_elev,
            .aileron => &profile.src_ail,
            .rudder => &profile.src_rud,
            .throttle => &profile.src_thr,
        };
    }
};

/// o que uma posição faz
pub const Function = union(enum) {
    none,
    command: Command,
    action: ch.Action,
    /// o leme anda em rampa com LB (←) e RB (→): os dois ombros juntos
    rudder_ramp,

    /// o nome da função (o texto do rótulo e da escolha)
    pub fn label(function: Function) [:0]const u8 {
        return switch (function) {
            .none => "livre",
            .command => |command| command.label(),
            .action => |action| action.label(),
            .rudder_ramp => "Leme em rampa (LB ← · RB →)",
        };
    }

    fn eql(a: Function, b: Function) bool {
        return std.meta.eql(a, b);
    }
};

const commands = std.enums.values(Command);

/// as funções que cabem em `slot`, na ordem da escolha (a primeira é "livre")
pub fn options(slot: Slot) []const Function {
    return switch (slot) {
        .axis => &axis_options,
        .trigger => &trigger_options,
        .shoulder => &shoulder_options,
        .button => &button_options,
    };
}

const axis_options = [_]Function{ .none, .{ .command = .elevator }, .{ .command = .aileron }, .{ .command = .rudder }, .{ .command = .throttle } };
const action_options = blk: {
    var list: [ch.Action.all.len]Function = undefined;
    for (ch.Action.all, 0..) |action, i| list[i] = .{ .action = action };
    break :blk list;
};
const button_options = [_]Function{.none} ++ action_options;
const trigger_options = axis_options ++ action_options;
const shoulder_options = [_]Function{ .none, .rudder_ramp } ++ action_options;

/// a fonte do perfil que `slot` lê como eixo (nenhuma num botão comum)
fn sourceOf(slot: Slot) ?ch.Source {
    return switch (slot) {
        .axis => |source| source,
        .trigger => |held| if (held == .lt) .lt else .rt,
        .shoulder => .buttons,
        .button => null,
    };
}

/// o que `slot` faz agora (o primeiro achado, se tiver mais de um: `conflict` avisa)
pub fn current(profile: ch.Profile, slot: Slot) Function {
    var copy = profile;
    if (sourceOf(slot)) |source| for (commands) |command| {
        if (command.source(&copy).* != source) continue;
        return if (slot == .shoulder) .rudder_ramp else .{ .command = command };
    };
    if (slot.pad()) |held| for (ch.Action.all) |action| {
        if (ch.samePad(profile.buttons.get(action), held)) return .{ .action = action };
    };
    return .none;
}

/// `slot` faz mais de uma coisa (dois comandos no mesmo eixo, uma ação e um comando no mesmo gatilho, o mesmo botão
/// em duas ações)
pub fn conflict(profile: ch.Profile, slot: Slot) bool {
    var copy = profile;
    var count: usize = 0;
    if (sourceOf(slot)) |source| for (commands) |command| {
        if (command.source(&copy).* == source) count += 1;
    };
    if (slot == .shoulder and count > 1) count = 1; // o leme em rampa é um comando só nos dois ombros
    if (slot.pad()) |held| count += profile.buttons.users(held);
    return count > 1;
}

/// põe `function` em `slot`: o que estava ali sai (o comando fica sem fonte, a ação fica sem botão), e a função sai
/// da posição de antes. Mexer muda o esquema para "Personalizado"
pub fn assign(profile: *ch.Profile, slot: Slot, function: Function) void {
    clear(profile, slot);
    switch (function) {
        .none => {},
        .command => |command| {
            const source = sourceOf(slot) orelse return;
            command.source(profile).* = source;
        },
        .rudder_ramp => profile.src_rud = .buttons,
        .action => |action| profile.buttons.bind(action, slot.pad()),
    }
    profile.scheme = .custom;
}

fn clear(profile: *ch.Profile, slot: Slot) void {
    if (sourceOf(slot)) |source| for (commands) |command| {
        if (command.source(profile).* == source) command.source(profile).* = .none;
    };
    if (slot.pad()) |held| for (ch.Action.all) |action| {
        if (ch.samePad(profile.buttons.get(action), held)) profile.buttons.bind(action, null);
    };
}

/// o índice de `function` nas opções de `slot` (0, "livre", se não estiver)
pub fn optionIndex(slot: Slot, function: Function) usize {
    for (options(slot), 0..) |option, index| if (option.eql(function)) return index;
    return 0;
}

/// o texto do rótulo de uma peça: a função de cada posição ("Aileron ← → · Profundor ↑↓"); "livre" se nada
pub fn describe(profile: ch.Profile, part: Part, buffer: []u8) [:0]const u8 {
    var writer: std.Io.Writer = .fixed(buffer[0 .. buffer.len - 1]);
    var any = false;
    for (part.slots()) |slot| {
        const function = current(profile, slot);
        if (function == .none) continue;
        if (any) writer.writeAll(" · ") catch {};
        const name: []const u8 = if (function == .rudder_ramp) (if (slot.shoulder == .lb) "Leme ←" else "Leme →") else function.label();
        if (slot == .button and slot.label().len > 0) {
            writer.print("{s} {s}", .{ slot.label(), name }) catch {};
        } else if (slot.label().len > 0) {
            writer.print("{s} {s}", .{ name, slot.label() }) catch {};
        } else writer.writeAll(name) catch {};
        any = true;
    }
    if (!any) writer.writeAll("livre") catch {};
    buffer[writer.end] = 0;
    return buffer[0..writer.end :0];
}

/// alguma posição da peça tem conflito
pub fn partConflict(profile: ch.Profile, part: Part) bool {
    for (part.slots()) |slot| if (conflict(profile, slot)) return true;
    return false;
}

const testing = std.testing;

test "trocar a função de um botão: a de antes sai dele, e a nova sai do botão de antes" {
    var profile: ch.Profile = .{};
    try testing.expect(current(profile, .{ .button = .y }).eql(.{ .action = .mode }));
    assign(&profile, .{ .button = .a }, .{ .action = .mode });
    try testing.expect(current(profile, .{ .button = .a }).eql(.{ .action = .mode }));
    try testing.expect(current(profile, .{ .button = .y }) == .none);
    try testing.expectEqual(ch.Scheme.custom, profile.scheme);
    assign(&profile, .{ .button = .a }, .none);
    try testing.expectEqual(@as(?ch.Pad, null), profile.buttons.mode);
}

test "analógico: cada eixo um comando; o comando sai do eixo de antes" {
    var profile: ch.Profile = .{}; // Xbox: esquerdo ↑↓ profundor, ← → aileron
    assign(&profile, .{ .axis = .rx }, .{ .command = .aileron });
    try testing.expectEqual(ch.Source.rx, profile.src_ail);
    try testing.expect(current(profile, .{ .axis = .lx }) == .none);
    var buffer: [80]u8 = undefined;
    try testing.expectEqualStrings("Profundor ↑↓", describe(profile, .ls, &buffer));
    try testing.expectEqualStrings("Aileron ← →", describe(profile, .rs, &buffer));
}

test "conflito: o leme em rampa e uma ação no mesmo ombro" {
    var profile: ch.Profile = .{};
    try testing.expect(!conflict(profile, .{ .shoulder = .lb }));
    profile.buttons.bind(.camera, .lb);
    try testing.expect(conflict(profile, .{ .shoulder = .lb }));
    profile.buttons.bind(.camera, .y); // Y também é o modo
    try testing.expect(conflict(profile, .{ .button = .y }));
    try testing.expect(partConflict(profile, .y));
}
