//! A tela inicial do site (`index.html`): a mesma do programa instalado (`screen.zig`), com os programas abrindo nas
//! páginas deles e os Projetos da equipe lidos e gravados direto no GitHub pela página (`teams_project/web_github.zig`
//! e `teams_project/web/projetos.html`), sem git e sem instalar nada.
const std = @import("std");
const ui = @import("ui");
const screen_mod = @import("screen.zig");
const web_github = @import("teams_project").web_github;

pub const std_options_debug_io: std.Io = ui.system.io();
pub const std_options_debug_threaded_io: ?*std.Io.Threaded = null;

/// a memória do `std.heap.page_allocator` vem do `malloc` do emscripten (ver `aerosim/gui/main.zig`)
pub const os = struct {
    pub const heap = struct {
        pub const page_allocator = std.heap.c_allocator;
    };
};

/// a tela inicial na página, com o aviso da página (`projetos_pronto`) entregue aos Projetos
const Screen = struct {
    scroll: f32 = 0,
    inner: screen_mod.Screen = .{},

    pub fn start(screen: *Screen) void {
        screen.inner.start();
        web_github.request(.{ .op = "iniciar" }); // com o token guardado neste navegador, já entra e lista
    }

    pub fn draw(screen: *Screen, ui_state: *ui.widgets.Ui, width: f32, height: f32) void {
        if (ready) {
            ready = false;
            screen.inner.projects.webReady(ready_root[0..ready_root_len]);
        }
        screen.inner.draw(ui_state, width, height);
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
    try ui.app.runBrowser("AircraftSimulation", &browser_screen);
}
