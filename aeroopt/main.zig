//! A interface do aeroopt em Zig (raylib e raygui), com as peças da interface do aerosim.
//!
//!   aeroopt [LxA]
//!   aeroopt --shot <saída.png> [LxA] [rolar=PIXELS]
//!   aeroopt --ajudar [senha]  sem janela: entra na primeira sala do aeroopt da rede e avalia aviões para ela (Ctrl+C sai)
//!
//! No modo --shot a tela é desenhada alguns quadros e salva numa imagem (para os prints sem interação).
const std = @import("std");
const ui = @import("ui");
const screen_mod = @import("gui/screen.zig");

// a `Io` padrão (a do `std.debug.print`): no navegador a de `ui/browser_io.zig`, porque a `Threaded` não compila
// para emscripten
pub const std_options_debug_io: std.Io = ui.system.io();
pub const std_options_debug_threaded_io: ?*std.Io.Threaded = if (ui.system.in_browser) null else std.Io.Threaded.global_single_threaded;

/// no navegador a memória do `std.heap.page_allocator` vem do `malloc` do emscripten: o alocador de wasm do Zig
/// cresce a memória sem avisar o JS, e o WebGL segue lendo a visão antiga dela (a tela sai em branco)
pub const os = if (ui.system.in_browser) struct {
    pub const heap = struct {
        pub const page_allocator = std.heap.c_allocator;
    };
} else struct {};

/// no navegador o `main` é outro: sem linha de comando, e o navegador chama cada quadro
pub const main = if (ui.system.in_browser) browserMain else nativeMain;

/// abre a janela do aeroopt
fn nativeMain(init: std.process.Init) !void {
    const argv = try init.minimal.args.toSlice(init.arena.allocator());
    for (argv[1..], 1..) |argument, index| if (std.mem.eql(u8, argument, "--ajudar")) return helpWithoutWindow(init.io, if (index + 1 < argv.len) argv[index + 1] else "");
    var screen: screen_mod.Screen = .{};
    try ui.app.run(init, "aeroopt", &screen);
}

var browser_screen: screen_mod.Screen = .{};

/// o aeroopt na página (o estado fica fora da pilha: o `main` volta antes do primeiro quadro)
fn browserMain() !void {
    try ui.app.runBrowser("aeroopt", &browser_screen);
}

/// `aeroopt --ajudar`: ajuda a sala de cálculo da rede sem abrir janela, até o Ctrl+C
fn helpWithoutWindow(io: std.Io, password: []const u8) void {
    const room_work = @import("gui/room_work.zig");
    const Print = struct {
        fn say(text: []const u8) void {
            std.debug.print("aeroopt: {s}\n", .{text});
        }
    };
    std.debug.print("aeroopt: procurando a sala de cálculo nesta rede\n", .{});
    const rooms = room_work.Rooms.create() catch return std.debug.print("aeroopt: sem memória para a sala\n", .{});
    rooms.assistant.choose(null, password, "");
    rooms.assistant.help(io, Print.say);
}
