//! Os Projetos da equipe no navegador (`projetos.html` do site): a mesma tela do braço Projetos, com o projeto lido
//! e gravado direto no GitHub pela página (`web_github.zig` e `web/projetos.js`), sem git e sem instalar nada.
const std = @import("std");
const ui = @import("ui");
const projects_screen = @import("projects_screen.zig");
const web_github = @import("web_github.zig");

pub const std_options_debug_io: std.Io = ui.system.io();
pub const std_options_debug_threaded_io: ?*std.Io.Threaded = null;

/// a memória do `std.heap.page_allocator` vem do `malloc` do emscripten (ver `aerosim/gui/main.zig`)
pub const os = struct {
    pub const heap = struct {
        pub const page_allocator = std.heap.c_allocator;
    };
};

/// a tela dos Projetos na página
const Screen = struct {
    scroll: f32 = 0,
    view: projects_screen.View = .{},

    pub fn start(screen: *Screen) void {
        screen.view.start(ui.system.io(), null, ".", null);
        web_github.request(.{ .op = "iniciar" }); // com o token guardado neste navegador, já entra e lista
    }

    pub fn draw(screen: *Screen, ui_state: *ui.widgets.Ui, width: f32, height: f32) void {
        if (ready) {
            ready = false;
            screen.view.webReady(ready_root[0..ready_root_len]);
        }
        if (screen.view.draw(ui_state, width, height)) ui.system.goHome();
    }
};

var browser_screen: Screen = .{};

var ready = false;
var ready_root: [300]u8 = undefined;
var ready_root_len: usize = 0;

/// a página terminou um pedido: relê o que ela escreveu em /web e abre (ou relê) o projeto em `root` (vazio: só a
/// conta e a lista); vale no próximo quadro
export fn projetos_pronto(root: [*:0]const u8) void {
    const text = std.mem.sliceTo(root, 0);
    ready_root_len = @min(text.len, ready_root.len);
    @memcpy(ready_root[0..ready_root_len], text[0..ready_root_len]);
    ready = true;
}

pub fn main() !void {
    try ui.app.runBrowser("Projetos", &browser_screen);
}
