//! O que os dois programas têm igual em volta da tela: a linha de comando, a janela e o laço de desenho, com o
//! print sem interação do `--shot`.
//!
//!   <programa> [LxA]
//!   <programa> --shot <saída.png> [arquivo] [LxA] [aba=N] [rolar=PIXELS] [acao=NOME] [clique=X,Y] [apos=SEGUNDOS] [tema=escuro] [tempo=SEGUNDOS]
//!
//! `arquivo` vai para o `openFile` da tela (.aero, .json, .dat ou uma polar); `acao=NOME` (ou `acao=A,B`) chama `command` da tela para cada nome,
//! se ela tiver (abre um diálogo para o print, por exemplo). `clique=X,Y` clica no pixel (X, Y) quando a tela para de
//! mudar e tira o print depois (a leitura de um gráfico, a escolha de um ponto).
const std = @import("std");
const rl = @import("raylib");
const widgets = @import("widgets.zig");
const plot = @import("plot.zig");
const toast = @import("toast.zig");
const theme = @import("theme.zig");

pub const Args = struct {
    shot: ?[:0]const u8 = null,
    width: i32 = 1500,
    height: i32 = 950,
    scroll: f32 = 0, // rolagem da área dos gráficos no print
    tab: ?usize = null, // aba aberta no começo (aba=N), se a tela tiver `selectTab`
    file: ?[:0]const u8 = null, // um arquivo para abrir, se a tela tiver `openFile`
    action: ?[:0]const u8 = null, // acao=NOME, se a tela tiver `command`
    clicks: [max_clicks]Click = undefined, // clique=X,Y (ou dX,Y: o botão direito; vários com ";"): um por vez, cada um
    click_count: usize = 0, // depois que a tela para de mudar
    after: ?f64 = null, // apos=SEGUNDOS: o print sai nesse tempo mesmo com a rodada no meio (o progresso, os parciais)
    time: ?f64 = null, // tempo=SEGUNDOS: o relógio das animações preso nesse instante (o brilho do nome do avião)
    dark: bool = false, // tema=escuro: o print no modo escuro (sem ele, o claro; o print não lê o modo gravado)
};

/// um clique do print: onde e se é o botão direito
pub const Click = struct { at: rl.Vector2, right: bool = false };
const max_clicks = 8;

/// o clique do print (`clique=X,Y`) que o próximo quadro recebe
var injected_click: ?Click = null;

/// lê a linha de comando (o primeiro item é o nome do programa)
pub fn parseArgs(argv: []const [:0]const u8) !Args {
    var args: Args = .{};
    var i: usize = 1;
    while (i < argv.len) : (i += 1) {
        const value = argv[i];
        if (std.mem.eql(u8, value, "--shot")) {
            i += 1;
            if (i >= argv.len) return error.BadArgs;
            args.shot = argv[i];
        } else if (std.mem.startsWith(u8, value, "acao=")) {
            args.action = value[5..];
        } else if (isFile(value)) {
            args.file = value;
        } else if (std.mem.startsWith(u8, value, "aba=")) {
            args.tab = std.fmt.parseInt(usize, value[4..], 10) catch return error.BadArgs;
        } else if (std.mem.startsWith(u8, value, "clique=")) {
            var list = std.mem.splitScalar(u8, value[7..], ';');
            while (list.next()) |item| {
                if (args.click_count >= max_clicks) return error.BadArgs;
                const right = std.mem.startsWith(u8, item, "d");
                const point = if (right) item[1..] else item;
                const cut = std.mem.indexOfScalar(u8, point, ',') orelse return error.BadArgs;
                args.clicks[args.click_count] = .{ .right = right, .at = .{ .x = std.fmt.parseFloat(f32, point[0..cut]) catch return error.BadArgs, .y = std.fmt.parseFloat(f32, point[cut + 1 ..]) catch return error.BadArgs } };
                args.click_count += 1;
            }
        } else if (std.mem.startsWith(u8, value, "tema=")) {
            args.dark = std.mem.eql(u8, value[5..], "escuro");
        } else if (std.mem.startsWith(u8, value, "tempo=")) {
            args.time = std.fmt.parseFloat(f64, value[6..]) catch return error.BadArgs;
        } else if (std.mem.startsWith(u8, value, "apos=")) {
            args.after = std.fmt.parseFloat(f64, value[5..]) catch return error.BadArgs;
        } else if (std.mem.startsWith(u8, value, "rolar=")) {
            args.scroll = std.fmt.parseFloat(f32, value[6..]) catch return error.BadArgs;
        } else if (std.mem.indexOfScalar(u8, value, 'x')) |cut| {
            args.width = std.fmt.parseInt(i32, value[0..cut], 10) catch return error.BadArgs;
            args.height = std.fmt.parseInt(i32, value[cut + 1 ..], 10) catch return error.BadArgs;
        } else return error.BadArgs;
    }
    return args;
}

/// a logo de cada programa, pelo título da janela (a tela inicial do pacote usa a do aerosim)
fn program(title: [:0]const u8) theme.Program {
    return std.meta.stringToEnum(theme.Program, title) orelse .aerosim;
}

/// o ícone da janela (na barra de tarefas e no alt-tab): a logo do programa, a do modo escuro
fn setIcon(title: [:0]const u8) void {
    const image = rl.loadImageFromMemory(".png", theme.Logo.png(program(title), .dark)) catch return;
    defer rl.unloadImage(image);
    rl.setWindowIcon(image);
}

fn isFile(value: []const u8) bool {
    for ([_][]const u8{ ".aero", ".json", ".toml", ".cfg", ".ini", ".xlsx", ".dat", ".txt", ".csv", ".pol", ".zon" }) |extension| if (std.ascii.endsWithIgnoreCase(value, extension)) return true;
    // um caminho com pasta (a pasta de um projeto da equipe, que a tela inicial passa) também é arquivo
    return std.mem.indexOfAny(u8, value, "/\\") != null;
}

/// o filtro da cifra para o git: lê a entrada inteira (menos no `texto`, que lê o arquivo) e escreve a resposta
fn answerCipher(memory: std.mem.Allocator, io: std.Io, arguments: []const [:0]const u8) !u8 {
    var plain: std.ArrayList([]const u8) = .empty;
    for (arguments) |argument| try plain.append(memory, argument);
    var input: []const u8 = "";
    if (plain.items.len == 0 or !std.mem.eql(u8, plain.items[0], "texto")) {
        var buffer: [4096]u8 = undefined;
        var reader = std.Io.File.stdin().reader(io, &buffer);
        input = try reader.interface.allocRemaining(memory, .limited(1 << 30));
    }
    const answer = try @import("aircraft_model").team_crypto.runFilter(memory, io, plain.items, input);
    const out = if (answer.code == 0) std.Io.File.stdout() else std.Io.File.stderr();
    try out.writeStreamingAll(io, answer.output);
    return answer.code;
}

/// abre a janela `title` e desenha `screen` até fechar (ou uma foto, com --shot); `screen` é um ponteiro para uma
/// tela com `start()` (chamado com a janela aberta), `draw(ui, largura, altura)` e o campo `scroll`
pub fn run(init: std.process.Init, title: [:0]const u8, screen: anytype) !void {
    const arena = init.arena.allocator();
    const argv = try init.minimal.args.toSlice(arena);
    // o git chama o programa como filtro da cifra do projeto (sem janela): `cifra limpa|abre|texto`
    if (argv.len > 1 and std.mem.eql(u8, argv[1], "cifra")) std.process.exit(answerCipher(arena, init.io, argv[2..]) catch 1);
    const args = parseArgs(argv) catch {
        std.debug.print("uso: {s} [LxA]\n     {s} --shot <saída.png> [arquivo] [LxA] [aba=N] [rolar=PIXELS] [acao=NOME]\n", .{ title, title });
        std.process.exit(2);
    };
    const shot = args.shot != null;
    if (shot) @import("jobs.zig").synchronous = true; // o print sai com as contas prontas
    rl.setTraceLogLevel(.err);
    rl.setConfigFlags(.{ .msaa_4x_hint = true, .window_resizable = true, .vsync_hint = !shot });
    rl.initWindow(args.width, args.height, title);
    rl.setExitKey(.null); // o Esc fecha as janelas de dentro (seletor, pergunta), não o programa
    defer rl.closeWindow();
    rl.setTargetFPS(60);

    setIcon(title);
    var ui = try widgets.Ui.init(program(title));
    defer ui.deinit();
    widgets.frozen_time = args.time;
    if (shot) {
        if (args.dark) ui.setMode(.dark, false);
    } else ui.restoreMode();
    // uma tela que abre outros programas (a tela inicial do pacote) recebe o Io do processo
    if (@hasField(@TypeOf(screen.*), "io")) screen.io = init.io;
    if (!shot) @import("system.zig").process_io = init.io; // a janela de arquivo do sistema (o print fica com a de dentro)
    screen.start();
    screen.scroll = args.scroll;
    if (args.file) |path| {
        if (@hasDecl(@TypeOf(screen.*), "openFile")) screen.openFile(path);
    }
    if (args.tab) |tab| {
        if (@hasDecl(@TypeOf(screen.*), "selectTab")) screen.selectTab(tab);
    }
    if (args.action) |actions| { // acao=a,b: um comando depois do outro
        var list = std.mem.splitScalar(u8, actions, ',');
        while (list.next()) |action| {
            if (@hasDecl(@TypeOf(screen.*), "command")) screen.command(action);
        }
    }

    var frames: usize = 0;
    var next_click: usize = 0;
    var quiet: usize = 0; // quadros seguidos sem rodada: as vistas 3D desenham na textura o tamanho do quadro anterior
    while (!rl.windowShouldClose()) : (frames += 1) {
        drawFrame(&ui, screen, shot);
        // o print sai no 3º quadro, ou depois, quando a tela para de mudar sozinha (`busy`: uma rodada pedida com
        // acao=rodar), até uns minutos de quadros, e mais três quadros para as vistas 3D do resultado
        const late = if (args.after) |seconds| rl.getTime() >= seconds else false;
        const settling = @hasDecl(@TypeOf(screen.*), "busy") and screen.busy() and frames < 200_000 and !late;
        quiet = if (settling) 0 else quiet + 1;
        if (shot and frames >= 3 and quiet >= 3 and next_click < args.click_count) {
            injected_click = args.clicks[next_click];
            next_click += 1;
            quiet = 0;
            continue;
        }
        if (shot and frames >= 3 and quiet >= 3) {
            const image = try rl.loadImageFromScreen();
            defer rl.unloadImage(image);
            if (!rl.exportImage(image, args.shot.?)) {
                std.debug.print("erro: não consegui gravar '{s}'\n", .{args.shot.?});
                std.process.exit(1);
            }
            return;
        }
    }
}

/// um quadro: a tela, os menus dos gráficos por cima e a dica do mouse
fn drawFrame(ui: *widgets.Ui, screen: anytype, shot: bool) void {
    // as medidas do desenho: os pixels da tela divididos pelo fator do celular (no PC, os próprios pixels)
    const width: f32 = @as(f32, @floatFromInt(rl.getScreenWidth())) / theme.display_scale;
    const height: f32 = @as(f32, @floatFromInt(rl.getScreenHeight())) / theme.display_scale;
    ui.beginFrame();
    if (shot) ui.wheel = 0; // o print não rola sozinho
    if (injected_click) |click| { // o clique=X,Y do print
        ui.mouse = click.at;
        if (click.right) ui.right_clicked = true else {
            ui.clicked = true;
            ui.held = true;
            ui.pressed = true;
            ui.press_point = click.at;
        }
        injected_click = null;
    }
    rl.beginDrawing();
    widgets.restoreDisplayScale();
    // com o menu de um gráfico ou o seletor de exportar aberto, a tela não recebe o clique nem a roda
    const busy = plot.overlayActive();
    const clicked = ui.clicked;
    const right_clicked = ui.right_clicked;
    if (busy) {
        ui.click_taken = true;
        ui.right_clicked = false;
        ui.wheel = 0;
    }
    toast.takeClick(ui);
    screen.draw(ui, width, height);
    if (busy) {
        ui.click_taken = false;
        ui.clicked = clicked;
        ui.right_clicked = right_clicked;
    }
    plot.overlay(ui, width, height);
    toast.draw(ui, width, height);
    ui.drawTip(width, height);
    rl.endDrawing();
}

/// no navegador (`wasm32-emscripten`): abre o canvas no tamanho da página e entrega cada quadro ao navegador
/// (`emscripten_set_main_loop`; um laço `while` travaria a página). Não há linha de comando: a página manda os
/// arquivos que a pessoa escolhe por `app_open_file`
pub fn runBrowser(title: [:0]const u8, screen: anytype) !void {
    const Screen = @TypeOf(screen.*);
    const Loop = struct {
        var ui: widgets.Ui = undefined;
        var current: *Screen = undefined;
        fn frame() callconv(.c) void {
            if (pending_file_length > 0) {
                const path = pending_file[0..pending_file_length];
                pending_file_length = 0;
                if (@hasDecl(Screen, "openFile")) current.openFile(path);
            }
            fitCanvas(&ui);
            drawFrame(&ui, current, false);
        }
    };
    rl.setTraceLogLevel(.err);
    rl.setConfigFlags(.{ .msaa_4x_hint = true, .window_resizable = true });
    rl.initWindow(1500, 950, title);
    rl.setExitKey(.null);
    Loop.ui = try widgets.Ui.init(program(title));
    Loop.ui.restoreMode();
    Loop.current = screen;
    screen.start();
    std.os.emscripten.emscripten_set_main_loop(Loop.frame, 0, 1);
}

/// o maior fator de pixels da tela por pixel da página: acima de 3 o desenho fica caro e a diferença não se vê
const max_display_scale = 3;

extern "c" fn emscripten_get_element_css_size(target: [*:0]const u8, width: *f64, height: *f64) c_int;

/// no navegador, a área de desenho no tamanho físico da tela. O raylib cria o canvas com os pixels da página (412 de
/// largura num celular de 1080), e o navegador estica a imagem 2,6 vezes: tudo sai borrado. Aqui o canvas ganha os
/// pixels de verdade (página × `devicePixelRatio`), o desenho continua nas medidas da página, ampliado pelo fator
/// (`theme.display_scale`), e as letras saem de fontes já no tamanho ampliado. Roda a cada quadro: girar o celular,
/// mudar o zoom da página ou trocar de monitor muda o fator, e o raylib volta o canvas ao tamanho da página quando a
/// janela muda de tamanho
fn fitCanvas(ui: *widgets.Ui) void {
    var page_width: f64 = 0;
    var page_height: f64 = 0;
    _ = emscripten_get_element_css_size("#canvas", &page_width, &page_height);
    if (page_width < 1 or page_height < 1) return;
    const ratio = std.math.clamp(std.os.emscripten.emscripten_get_device_pixel_ratio(), 1, max_display_scale);
    const scale: f32 = @floatCast(ratio);
    if (scale != theme.display_scale) ui.setDisplayScale(scale);
    const width: i32 = @intFromFloat(@round(page_width * ratio));
    const height: i32 = @intFromFloat(@round(page_height * ratio));
    if (rl.getScreenWidth() != width or rl.getScreenHeight() != height) rl.setWindowSize(width, height);
}

var pending_file: [std.fs.max_path_bytes]u8 = undefined;
var pending_file_length: usize = 0;

/// a página manda abrir um arquivo que ela pôs na memória (o seletor "Abrir do computador" de `web/shell.html`);
/// abre no próximo quadro, pelo `openFile` da tela
pub fn openFromPage(path: [*:0]const u8) callconv(.c) void {
    const text = std.mem.sliceTo(path, 0);
    if (text.len > pending_file.len) return;
    @memcpy(pending_file[0..text.len], text);
    pending_file_length = text.len;
}

comptime {
    if (@import("builtin").os.tag == .emscripten) @export(&openFromPage, .{ .name = "app_open_file" });
}
