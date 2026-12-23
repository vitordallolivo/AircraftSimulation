//! Os pedaços comuns das telas, no desenho do AeroDrive: o contexto de desenho (fontes, logo, mouse), o cabeçalho
//! com a logo, a barra de abas, o botão, o cartão e a barra de progresso. Tudo é desenhado a cada quadro (modo
//! imediato, como o raygui).
const std = @import("std");
const rl = @import("raylib");
const rg = @import("raygui");
const theme = @import("theme.zig");
const tex = @import("tex.zig");
const system = @import("system.zig");
const pointer_mod = @import("pointer.zig");
const qr = @import("aerosim").qr;

/// Os cliques rápidos: o toque de um touchpad ou de uma tela (e o xdotool) desce e sobe o botão entre dois quadros.
/// O raylib só compara o estado de um quadro com o do anterior, então esse clique sumia (às vezes o botão funcionava,
/// às vezes não). Aqui o aviso do GLFW passa por nós antes do raylib: a subida que chega no mesmo quadro da descida é
/// entregue só no quadro seguinte, e o raylib (e o raygui) veem o clique inteiro: desceu num quadro, subiu no outro.
const quick_clicks = struct {
    const Callback = *const fn (window: ?*anyopaque, button: c_int, action: c_int, mods: c_int) callconv(.c) void;
    extern fn glfwGetCurrentContext() ?*anyopaque;
    extern fn glfwSetMouseButtonCallback(window: ?*anyopaque, callback: ?Callback) ?Callback;

    var hooked = false;
    var previous: ?Callback = null;
    var window: ?*anyopaque = null;
    var pressed_now = [_]bool{false} ** 3; // desceu desde o começo deste quadro
    var held_release = [_]?c_int{null} ** 3; // a subida guardada (os mods), para o próximo quadro
    var due_release = [_]?c_int{null} ** 3; // a subida que sai no começo deste quadro

    fn forward(button: c_int, action: c_int, mods: c_int) void {
        if (previous) |chained| chained(window, button, action, mods);
    }

    fn callback(from: ?*anyopaque, button: c_int, action: c_int, mods: c_int) callconv(.c) void {
        window = from;
        if (button >= 0 and button < 3) {
            const index: usize = @intCast(button);
            if (action == 1) pressed_now[index] = true;
            if (action == 0 and pressed_now[index]) {
                held_release[index] = mods;
                return;
            }
        }
        forward(button, action, mods);
    }

    /// no começo do quadro, antes de ler o mouse
    fn update() void {
        if (system.in_browser) return;
        if (!hooked) {
            hooked = true;
            window = glfwGetCurrentContext() orelse return;
            previous = glfwSetMouseButtonCallback(window, callback);
            return;
        }
        for (0..3) |index| {
            if (due_release[index]) |mods| forward(@intCast(index), 0, mods);
            due_release[index] = held_release[index];
            held_release[index] = null;
            pressed_now[index] = false;
        }
    }
};

/// o que todo widget precisa: fontes, logo e o estado do mouse neste quadro
pub const Ui = struct {
    fonts: theme.Fonts,
    /// quem recebe "Exportar → Dados em Excel" desta janela (o programa liga a prévia dele); sem ninguém, CSV
    exporter: ?@import("plot.zig").Exporter = null,
    logo: theme.Logo,
    mouse: rl.Vector2 = .{ .x = 0, .y = 0 },
    clicked: bool = false,
    held: bool = false, // o botão esquerdo apertado (arrastar)
    right_clicked: bool = false, // o botão direito (o menu dos gráficos)
    wheel: f32 = 0,
    // um clique já usado por um widget de cima (ex.: a lista aberta de uma escolha) não vale para os de baixo
    click_taken: bool = false,
    // os recortes abertos (uma área rolável dentro de outra): só o que está dentro do último se desenha e recebe
    // o mouse, então um campo que rolou para fora da barra lateral não pega o clique das abas
    clips: [8]rl.Rectangle = undefined,
    clip_count: usize = 0,
    // desenhando numa imagem (exportar um gráfico): o recorte da tela vira o da imagem, (p - origem) · escala
    clip_origin: rl.Vector2 = .{ .x = 0, .y = 0 },
    clip_scale: f32 = 1,
    // a dica do que está sob o mouse (o `setToolTip` do Qt): marcada durante o quadro, desenhada no fim dele
    tip: [:0]const u8 = "",
    tip_key: usize = 0, // o retângulo da dica, para saber há quanto tempo o mouse está nele
    tip_since: f64 = 0,
    // o mouse ou o dedo, do mesmo jeito (`pointer.zig`): no celular o toque vale ao soltar e o arraste rola
    pointer: pointer_mod.Pointer = .{},
    touch: bool = false, // o último gesto veio do dedo: os campos pedem o texto ao teclado do celular
    pressed: bool = false, // o botão (ou o dedo) desceu neste quadro
    press_point: rl.Vector2 = .{ .x = 0, .y = 0 }, // onde desceu
    drag_delta: rl.Vector2 = .{ .x = 0, .y = 0 }, // quanto o dedo andou neste quadro
    dragging: bool = false, // desde que desceu, o dedo andou mais que a folga do toque
    focused: bool = true, // a janela estava na frente no quadro passado
    drag_used: bool = false, // uma área já usou o arraste deste quadro (a de dentro primeiro)
    swipe: f32 = 0, // ao soltar um arraste mais de lado que de pé: quanto andou na horizontal

    /// abre fontes e logo e ajusta o estilo do raygui às cores do tema; precisa da janela aberta
    pub fn init(program: theme.Program) !Ui {
        const ui: Ui = .{ .fonts = theme.Fonts.load(), .logo = try theme.Logo.load(program) };
        styleRaygui(ui.fonts.mono);
        return ui;
    }

    /// troca o modo das cores (claro ou escuro) e refaz o estilo do raygui; `remember` grava a escolha para a próxima
    /// vez (`system.saveSetting`)
    pub fn setMode(ui: *Ui, chosen: theme.Mode, remember: bool) void {
        theme.setMode(chosen);
        styleRaygui(ui.fonts.mono);
        if (remember) system.saveSetting("tema", @tagName(chosen));
    }

    /// o modo gravado da última vez (o claro, se não houver)
    pub fn restoreMode(ui: *Ui) void {
        var buffer: [16]u8 = undefined;
        const saved = system.loadSetting("tema", &buffer) orelse return;
        const mode = std.meta.stringToEnum(theme.Mode, saved) orelse return;
        if (mode != theme.mode) ui.setMode(mode, false);
    }

    /// troca o fator de pixels da tela por pixel do desenho (`theme.display_scale`, o `devicePixelRatio` no
    /// navegador): o mouse e os recortes passam a contar nas medidas do desenho e o raygui pega a fonte no tamanho novo
    pub fn setDisplayScale(ui: *Ui, scale: f32) void {
        theme.display_scale = scale;
        ui.clip_scale = scale;
        rl.setMouseScale(1 / scale, 1 / scale);
        styleRaygui(ui.fonts.mono);
    }

    /// libera fontes e logo
    pub fn deinit(ui: *Ui) void {
        ui.logo.deinit();
        ui.fonts.deinit();
    }

    /// lê o mouse (ou o dedo) no começo do quadro
    pub fn beginFrame(ui: *Ui) void {
        quick_clicks.update();
        // o modo é um só para todos os programas: quem volta para a frente pega o que foi escolhido no outro
        const focused = system.in_browser or rl.isWindowFocused();
        if (focused and !ui.focused) ui.restoreMode();
        ui.focused = focused;
        const mouse = rl.getMousePosition();
        const finger: ?pointer_mod.Point = if (system.in_browser and rl.getTouchPointCount() > 0) point: {
            const touched = rl.getTouchPosition(0); // em pixels da tela; o mouse já vem nas medidas do desenho
            break :point .{ .x = touched.x / theme.display_scale, .y = touched.y / theme.display_scale };
        } else null;
        const now = ui.pointer.update(.{ .mouse = .{ .x = mouse.x, .y = mouse.y }, .mouse_pressed = rl.isMouseButtonPressed(.left), .mouse_down = rl.isMouseButtonDown(.left), .finger = finger });
        ui.mouse = .{ .x = now.at.x, .y = now.at.y };
        ui.clicked = now.clicked;
        ui.held = now.held;
        ui.pressed = now.pressed;
        ui.press_point = .{ .x = now.press_point.x, .y = now.press_point.y };
        ui.drag_delta = .{ .x = now.delta.x, .y = now.delta.y };
        ui.dragging = now.dragging;
        ui.swipe = now.swipe;
        ui.touch = now.touch;
        ui.drag_used = false;
        ui.right_clicked = rl.isMouseButtonPressed(.right);
        ui.wheel = rl.getMouseWheelMove();
        ui.click_taken = false;
        ui.tip = "";
    }

    /// verdadeiro enquanto o dedo arrasta e desceu dentro de `rect` (e nenhuma área de dentro usou o arraste)
    pub fn dragIn(ui: *const Ui, rect: rl.Rectangle) bool {
        return ui.touch and ui.held and ui.dragging and !ui.drag_used and rl.checkCollisionPointRec(ui.press_point, rect);
    }

    /// a dica `text` aparece se o mouse fica um instante em `rect` (desenhada por `drawTip`, no fim do quadro)
    pub fn tooltip(ui: *Ui, rect: rl.Rectangle, text: [:0]const u8) void {
        // com uma janela por cima (o clique da tela de baixo já foi tomado), a de baixo não dá dica
        if (text.len == 0 or ui.click_taken or !ui.hovering(rect)) return;
        const key = @as(usize, @intFromFloat(@max(0, rect.x))) *% 73856093 ^ @as(usize, @intFromFloat(@max(0, rect.y))) *% 19349663;
        if (key != ui.tip_key) {
            ui.tip_key = key;
            ui.tip_since = rl.getTime();
        }
        ui.tip = text;
    }

    /// desenha a dica marcada neste quadro, perto do mouse (depois de tudo, fora dos recortes)
    pub fn drawTip(ui: *Ui, screen_width: f32, screen_height: f32) void {
        if (ui.tip.len == 0 or rl.getTime() - ui.tip_since < 0.45) return;
        const width: f32 = @min(380, screen_width - 16);
        const height = paragraphHeight(ui.fonts.regular, ui.tip, width - 16, 13) + 12;
        const x = @min(ui.mouse.x + 14, screen_width - width - 8);
        const y = if (ui.mouse.y + 22 + height > screen_height) ui.mouse.y - height - 8 else ui.mouse.y + 22;
        const box: rl.Rectangle = .{ .x = x, .y = y, .width = width, .height = height };
        rounded(box, 5, theme.colors.note);
        roundedLines(box, 5, theme.colors.line);
        _ = paragraph(ui.fonts.regular, ui.tip, x + 8, y + 6, width - 16, 13, theme.colors.ink);
    }

    /// verdadeiro se o mouse está em `rect` (e dentro do recorte aberto)
    pub fn hovering(ui: *const Ui, rect: rl.Rectangle) bool {
        if (ui.clip_count > 0 and !rl.checkCollisionPointRec(ui.mouse, ui.clips[ui.clip_count - 1])) return false;
        return rl.checkCollisionPointRec(ui.mouse, rect);
    }

    /// abre um recorte: daqui até `popClip` só se desenha dentro de `rect` (e do recorte de fora, se houver)
    pub fn pushClip(ui: *Ui, rect: rl.Rectangle) void {
        const inside = if (ui.clip_count > 0) intersection(ui.clips[ui.clip_count - 1], rect) else rect;
        if (ui.clip_count < ui.clips.len) {
            ui.clips[ui.clip_count] = inside;
            ui.clip_count += 1;
        }
        ui.scissor(inside);
    }

    /// fecha o último recorte e volta ao de fora
    pub fn popClip(ui: *Ui) void {
        if (ui.clip_count == 0) return;
        ui.clip_count -= 1;
        if (ui.clip_count > 0) ui.scissor(ui.clips[ui.clip_count - 1]) else rl.endScissorMode();
    }

    /// guarda os recortes abertos e desliga o recorte (antes de desenhar numa textura); devolve quantos eram
    pub fn suspendClips(ui: *Ui) usize {
        const count = ui.clip_count;
        ui.clip_count = 0;
        rl.endScissorMode();
        return count;
    }

    /// volta aos recortes guardados por `suspendClips`
    pub fn resumeClips(ui: *Ui, count: usize) void {
        ui.clip_count = count;
        if (count > 0) ui.scissor(ui.clips[count - 1]);
    }

    fn scissor(ui: *const Ui, rect: rl.Rectangle) void {
        const scale = ui.clip_scale;
        const x = (rect.x - ui.clip_origin.x) * scale;
        const y = (rect.y - ui.clip_origin.y) * scale;
        rl.beginScissorMode(@intFromFloat(@floor(x)), @intFromFloat(@floor(y)), @intFromFloat(@ceil(rect.width * scale)), @intFromFloat(@ceil(rect.height * scale)));
    }

    /// verdadeiro se houve clique em `rect` neste quadro (e ninguém usou o clique antes)
    pub fn clickedIn(ui: *Ui, rect: rl.Rectangle) bool {
        if (!ui.clicked or ui.click_taken or !ui.hovering(rect)) return false;
        ui.click_taken = true;
        return true;
    }
};

/// volta a ampliar o desenho pelo `theme.display_scale`. O raylib zera a matriz do desenho no fim de uma textura
/// (`endTextureMode`) e de uma câmera (`endMode2D`, `endMode3D`); quem desenha numa textura chama isto logo depois
pub fn restoreDisplayScale() void {
    if (theme.display_scale == 1) return;
    rl.gl.rlScalef(theme.display_scale, theme.display_scale, 1);
}

fn intersection(a: rl.Rectangle, b: rl.Rectangle) rl.Rectangle {
    const left = @max(a.x, b.x);
    const top = @max(a.y, b.y);
    const right = @min(a.x + a.width, b.x + b.width);
    const bottom = @min(a.y + a.height, b.y + b.height);
    return .{ .x = left, .y = top, .width = @max(0, right - left), .height = @max(0, bottom - top) };
}

/// texto corrido quebrado em linhas de até `width` (nas palavras e no "\n"); devolve a altura usada
pub fn paragraph(font: rl.Font, content: []const u8, x: f32, y: f32, width: f32, size: f32, color: rl.Color) f32 {
    return wrapText(font, content, x, y, width, size, color, true);
}

/// a altura que `paragraph` usaria
pub fn paragraphHeight(font: rl.Font, content: []const u8, width: f32, size: f32) f32 {
    return wrapText(font, content, 0, 0, width, size, theme.colors.ink, false);
}

fn wrapText(font: rl.Font, content: []const u8, x: f32, y: f32, width: f32, size: f32, color: rl.Color, draw_it: bool) f32 {
    const line_height = size + 4;
    var line: [512:0]u8 = undefined;
    var line_len: usize = 0;
    var lines: f32 = 0;
    var paragraphs = std.mem.splitScalar(u8, content, '\n');
    while (paragraphs.next()) |part| {
        var words = std.mem.tokenizeScalar(u8, part, ' ');
        line_len = 0;
        while (words.next()) |whole_word| {
            var word = whole_word;
            while (word.len > 0) {
                const extra = word.len + @intFromBool(line_len > 0);
                if (line_len + extra >= line.len) break;
                var trial = line;
                var trial_len = line_len;
                if (trial_len > 0) {
                    trial[trial_len] = ' ';
                    trial_len += 1;
                }
                @memcpy(trial[trial_len..][0..word.len], word);
                trial_len += word.len;
                trial[trial_len] = 0;
                if (theme.textWidth(font, trial[0..trial_len :0], size) <= width) {
                    line = trial;
                    line_len = trial_len;
                    break;
                }
                if (line_len > 0) { // a palavra vai para a linha de baixo
                    line[line_len] = 0;
                    if (draw_it) theme.text(font, line[0..line_len :0], x, y + lines * line_height, size, color);
                    lines += 1;
                    line_len = 0;
                    continue;
                }
                // a palavra sozinha não cabe (uma fórmula sem espaços): quebra no último caractere que cabe
                const cut = fitPrefix(font, word, size, width);
                @memcpy(line[0..cut], word[0..cut]);
                line[cut] = 0;
                if (draw_it) theme.text(font, line[0..cut :0], x, y + lines * line_height, size, color);
                lines += 1;
                word = word[cut..];
            }
        }
        line[line_len] = 0;
        if (draw_it and line_len > 0) theme.text(font, line[0..line_len :0], x, y + lines * line_height, size, color);
        lines += 1;
    }
    return lines * line_height;
}

/// quantos bytes do começo de `content` cabem em `width` (pelo menos um caractere inteiro, sem cortar o UTF-8)
fn fitPrefix(font: rl.Font, content: []const u8, size: f32, width: f32) usize {
    var buffer: [512:0]u8 = undefined;
    var best: usize = 0;
    var index: usize = 0;
    while (index < content.len and index < buffer.len - 4) {
        const step = std.unicode.utf8ByteSequenceLength(content[index]) catch 1;
        const next = @min(index + step, content.len);
        @memcpy(buffer[0..next], content[0..next]);
        buffer[next] = 0;
        if (best > 0 and theme.textWidth(font, buffer[0..next :0], size) > width) break;
        best = next;
        index = next;
    }
    return @max(best, 1);
}

/// `content` cortado com "…" para caber em `width` (inteiro se couber)
pub fn fitted(font: rl.Font, content: []const u8, size: f32, width: f32, buffer: []u8) [:0]const u8 {
    const whole = format(buffer, "{s}", .{content});
    if (theme.textWidth(font, whole, size) <= width) return whole;
    const dots = "…";
    var room = width - theme.textWidth(font, dots, size);
    if (room < 0) room = 0;
    const cut = if (room > 0) fitPrefix(font, content, size, room) else 0;
    return format(buffer, "{s}{s}", .{ content[0..@min(cut, buffer.len -| dots.len + 1)], dots });
}

/// põe o cursor do texto do raygui no fim de `buffer` (ao começar a editar um campo, digitar acrescenta no fim):
/// o raygui só põe o cursor por um clique dentro do texto, então ele vê, num recorte vazio, uma caixa montada para o
/// mouse cair logo depois do texto
pub fn caretToEnd(ui: *Ui, buffer: [:0]u8) void {
    const length = std.mem.indexOfScalar(u8, buffer, 0) orelse buffer.len;
    const padding: f32 = @floatFromInt(rg.getStyle(.default, .text_padding));
    const width = rg.getTextWidth(buffer[0..length :0]);
    const fake: rl.Rectangle = .{ .x = ui.mouse.x - @as(f32, @floatFromInt(width)) - padding - 6, .y = ui.mouse.y - 10, .width = @as(f32, @floatFromInt(width)) + 2 * padding + 40, .height = 20 };
    ui.pushClip(.{ .x = 0, .y = 0, .width = 0, .height = 0 });
    _ = rg.textBox(fake, buffer, true);
    ui.popClip();
}

/// a divisa entre duas áreas lado a lado (o formulário e os resultados): arrastar muda a largura da da esquerda.
/// Chamar `update` antes de desenhar as áreas (o clique na divisa não chega nelas) e `draw` depois
pub const Splitter = struct {
    width: f32,
    dragging: bool = false,
    hovered: bool = false,

    const grip_half: f32 = 4;

    /// lê o mouse: arrastando a divisa em `left + width`, a largura segue o mouse entre `minimum` e `maximum`
    pub fn update(splitter: *Splitter, ui: *Ui, left: f32, top: f32, height: f32, minimum: f32, maximum: f32) void {
        const grip: rl.Rectangle = .{ .x = left + splitter.width - grip_half, .y = top, .width = 2 * grip_half, .height = height };
        splitter.hovered = !ui.click_taken and ui.hovering(grip);
        if (splitter.hovered and ui.clicked) {
            splitter.dragging = true;
            ui.click_taken = true;
        }
        if (splitter.dragging) {
            if (rl.isMouseButtonDown(.left)) {
                splitter.width = std.math.clamp(ui.mouse.x - left, minimum, @max(minimum, maximum));
            } else splitter.dragging = false;
        }
        rl.setMouseCursor(if (splitter.hovered or splitter.dragging) .resize_ew else .default);
    }

    /// a linha da divisa, marcada com o mouse em cima ou arrastando
    pub fn draw(splitter: *const Splitter, left: f32, top: f32, height: f32) void {
        const active = splitter.hovered or splitter.dragging;
        const thickness: f32 = if (active) 3 else 1;
        rl.drawRectangleRec(.{ .x = left + splitter.width - thickness / 2, .y = top, .width = thickness, .height = height }, if (active) theme.colors.accent else theme.colors.line);
    }
};

/// a borda de baixo de um cartão (a vista 3D, uma fileira de gráficos): arrastar muda a altura dele, como a divisa
/// da barra lateral muda a largura. `row` é quantas alturas iguais há acima da borda (a borda segue o mouse)
pub const HeightGrip = struct {
    height: f32,
    dragging: bool = false,
    start_mouse: f32 = 0,
    start_height: f32 = 0,
    rows: f32 = 1,

    const grip_half: f32 = 5;

    /// lê o mouse na borda (de `left` a `left + width`, em `edge`); verdadeiro com o mouse em cima ou arrastando
    pub fn update(grip: *HeightGrip, ui: *Ui, left: f32, width: f32, edge: f32, row: usize, minimum: f32, maximum: f32) bool {
        const area: rl.Rectangle = .{ .x = left, .y = edge - grip_half, .width = width, .height = 2 * grip_half };
        const hovered = !ui.click_taken and ui.hovering(area);
        if (hovered and ui.clicked and !grip.dragging) {
            grip.dragging = true;
            grip.start_mouse = ui.mouse.y;
            grip.start_height = grip.height;
            grip.rows = @floatFromInt(row + 1);
            ui.click_taken = true;
        }
        if (grip.dragging) {
            if (rl.isMouseButtonDown(.left)) {
                grip.height = std.math.clamp(grip.start_height + (ui.mouse.y - grip.start_mouse) / grip.rows, minimum, maximum);
            } else grip.dragging = false;
        }
        const active = hovered or grip.dragging;
        if (active) rl.setMouseCursor(.resize_ns);
        return active;
    }

    /// a marca da borda: três traços no meio, e a borda inteira em destaque com o mouse em cima
    pub fn draw(left: f32, width: f32, edge: f32, active: bool) void {
        if (active) {
            rl.drawRectangleRec(.{ .x = left + 6, .y = edge - 1.5, .width = width - 12, .height = 3 }, theme.colors.accent);
            return;
        }
        const middle = left + width / 2;
        for (0..3) |k| {
            const offset: f32 = @as(f32, @floatFromInt(k)) * 3 - 3;
            rl.drawLineEx(.{ .x = middle - 10, .y = edge - 4 + offset }, .{ .x = middle + 10, .y = edge - 4 + offset }, 1, theme.colors.line);
        }
    }
};

/// um campo que acabou de entrar em edição mostra o valor antigo todo marcado: a primeira tecla de texto troca o
/// valor inteiro pelo que se digita (como selecionar tudo), e apagar ou mover o cursor volta à edição normal.
/// Chamar logo depois do `rg.textBox` do campo, com o comprimento do texto quando a edição começou
pub fn replaceOnType(ui: *Ui, box: rl.Rectangle, buffer: [:0]u8, fresh: *bool, start_length: usize) void {
    if (!fresh.*) return;
    const length = std.mem.indexOfScalar(u8, buffer, 0) orelse buffer.len;
    if (length > start_length) {                 // digitou: fica só o que entrou depois do valor antigo
        const typed = length - start_length;
        std.mem.copyForwards(u8, buffer[0..typed], buffer[start_length..length]);
        @memset(buffer[typed..], 0);
        fresh.* = false;
        caretToEnd(ui, buffer);
        return;
    }
    if (length < start_length or rl.isKeyPressed(.left) or rl.isKeyPressed(.right) or rl.isKeyPressed(.home) or
        rl.isKeyPressed(.end))
    {
        fresh.* = false;
        return;
    }
    const padding: f32 = @floatFromInt(rg.getStyle(.default, .text_padding));
    const width: f32 = @floatFromInt(rg.getTextWidth(buffer[0..length :0]));
    var marked = theme.colors.accent;
    marked.a = 70;
    rl.drawRectangleRec(.{ .x = box.x + padding, .y = box.y + 3, .width = @min(width + 2, box.width - 2 * padding), .height = box.height - 6 }, marked);
}

/// o "?" de ajuda ao lado de um título: a dica `text` com o mouse em cima
pub fn helpMark(ui: *Ui, x: f32, y: f32, text: [:0]const u8) void {
    const center: rl.Vector2 = .{ .x = x + 8, .y = y + 8 };
    rl.drawCircleV(center, 8, theme.colors.selected);
    rl.drawCircleLinesV(center, 8, theme.colors.accent);
    theme.text(ui.fonts.regular, "?", x + 4.5, y + 0.5, 13, theme.colors.accent);
    ui.tooltip(.{ .x = x, .y = y, .width = 16, .height = 16 }, text);
}

/// a caixa de marcar: azul com o visto desenhado (duas linhas, sem depender de a fonte ter o "✓") ou branca
pub fn checkBox(box: rl.Rectangle, checked: bool) void {
    if (checked) glow(box, 4);
    rounded(box, 4, if (checked) theme.colors.accent else theme.colors.field);
    if (!checked) {
        roundedLines(box, 4, theme.colors.line);
        return;
    }
    const left: rl.Vector2 = .{ .x = box.x + box.width * 0.22, .y = box.y + box.height * 0.52 };
    const bottom: rl.Vector2 = .{ .x = box.x + box.width * 0.42, .y = box.y + box.height * 0.72 };
    const right: rl.Vector2 = .{ .x = box.x + box.width * 0.78, .y = box.y + box.height * 0.30 };
    rl.drawLineEx(left, bottom, 2.2, theme.colors.on_accent);
    rl.drawLineEx(bottom, right, 2.2, theme.colors.on_accent);
    rl.drawCircleV(bottom, 1.1, theme.colors.on_accent);
}

/// o triângulo de abrir e fechar: para baixo (aberto) ou para a direita (fechado), centrado em (x, y)
pub fn disclosure(x: f32, y: f32, size: f32, open: bool, color: rl.Color) void {
    const half = size / 2;
    if (open) {
        rl.drawTriangle(.{ .x = x - half, .y = y - half * 0.6 }, .{ .x = x, .y = y + half * 0.6 }, .{ .x = x + half, .y = y - half * 0.6 }, color);
    } else {
        rl.drawTriangle(.{ .x = x - half * 0.6, .y = y - half }, .{ .x = x - half * 0.6, .y = y + half }, .{ .x = x + half * 0.6, .y = y }, color);
    }
}

/// cor do raygui no formato dele (0xRRGGBBAA)
fn rgba(color: rl.Color) i32 {
    const value: u32 = (@as(u32, color.r) << 24) | (@as(u32, color.g) << 16) | (@as(u32, color.b) << 8) | color.a;
    return @bitCast(value);
}

/// o raygui (caixas de texto, listas, marcadores) no visual do tema
fn styleRaygui(font: rl.Font) void {
    // a cópia da fonte no tamanho do texto do raygui (já ampliado pelo `display_scale`); no fator 1, a fonte de sempre
    rg.setFont(if (theme.display_scale == 1) font else theme.exact(font, 15));
    rg.setStyle(.default, .text_size, 15);
    rg.setStyle(.default, .text_spacing, 1);
    rg.setStyle(.default, .background_color, rgba(theme.colors.field));
    rg.setStyle(.default, .line_color, rgba(theme.colors.line));
    rg.setStyle(.default, .border_width, 1);
    rg.setStyle(.default, .border_color_normal, rgba(theme.colors.line));
    rg.setStyle(.default, .base_color_normal, rgba(theme.colors.field));
    rg.setStyle(.default, .text_color_normal, rgba(theme.colors.ink));
    rg.setStyle(.default, .border_color_focused, rgba(theme.colors.accent));
    rg.setStyle(.default, .base_color_focused, rgba(theme.colors.hover));
    rg.setStyle(.default, .text_color_focused, rgba(theme.colors.ink));
    rg.setStyle(.default, .border_color_pressed, rgba(theme.colors.accent));
    rg.setStyle(.default, .base_color_pressed, rgba(theme.colors.accent));
    rg.setStyle(.default, .text_color_pressed, rgba(theme.colors.on_accent));
    rg.setStyle(.default, .background_color, rgba(theme.colors.field));
    rg.setStyle(.default, .text_padding, 6);
}

pub const header_height: f32 = 52;

/// raio dos cantos (fração do lado menor, como o `drawRectangleRounded` pede) para um canto de `radius` pixels
fn roundness(rect: rl.Rectangle, radius: f32) f32 {
    return std.math.clamp(2 * radius / @max(@min(rect.width, rect.height), 1), 0, 1);
}

/// o brilho em volta de `rect` (o que está escolhido): umas camadas da cor `glow` do tema, cada uma mais larga
pub fn glow(rect: rl.Rectangle, radius: f32) void {
    const color = theme.colors.glow;
    const layers = [_]f32{ 7, 5, 3, 1.5 };
    for (layers) |spread| {
        const halo: rl.Rectangle = .{ .x = rect.x - spread, .y = rect.y - spread, .width = rect.width + 2 * spread, .height = rect.height + 2 * spread };
        rounded(halo, radius + spread, .{ .r = color.r, .g = color.g, .b = color.b, .a = color.a / 3 });
    }
}

/// retângulo de cantos arredondados
pub fn rounded(rect: rl.Rectangle, radius: f32, color: rl.Color) void {
    rl.drawRectangleRounded(rect, roundness(rect, radius), 6, color);
}

/// contorno de cantos arredondados
pub fn roundedLines(rect: rl.Rectangle, radius: f32, color: rl.Color) void {
    rl.drawRectangleRoundedLinesEx(rect, roundness(rect, radius), 6, 1, color);
}

/// cabeçalho: a logo, o nome do programa em azul, os botões, o nome em destaque (o avião aberto, com um brilho que
/// passa por ele) e o texto ao lado; devolve o índice do botão clicado
pub fn header(ui: *Ui, width: f32, program_name: [:0]const u8, buttons: []const [:0]const u8, highlight: [:0]const u8, subtitle: [:0]const u8) ?usize {
    rl.drawRectangleRec(.{ .x = 0, .y = 0, .width = width, .height = header_height }, theme.colors.panel);
    const logo_width = ui.logo.draw(14, 8, header_height - 16);
    var x: f32 = programName(ui.fonts.bold, program_name, 24 + logo_width, 13, 24) + 28;
    var pressed: ?usize = null;
    for (buttons, 0..) |caption, i| {
        const w = theme.textWidth(ui.fonts.regular, caption, 15) + 28;
        const rect: rl.Rectangle = .{ .x = x, .y = 10, .width = w, .height = header_height - 20 };
        if (ui.hovering(rect)) rounded(rect, 7, theme.colors.hover);
        theme.text(ui.fonts.regular, caption, rect.x + 14, rect.y + 8, 15, theme.colors.ink);
        if (ui.clickedIn(rect)) pressed = i;
        x += w + 6;
    }
    var after = x + 16;
    if (highlight.len > 0) after = shimmer(ui.fonts.bold, highlight, after, 16, 17) + 14;
    theme.text(ui.fonts.regular, subtitle, after, 18, 14, theme.colors.muted);
    if (show_mode_button) modeButton(ui, width - 14, 11, header_height - 22);
    rl.drawRectangleRec(.{ .x = 0, .y = header_height - 1, .width = width, .height = 1 }, theme.colors.line);
    return pressed;
}

/// o nome do programa como na logo: "Aero" na cor de destaque e o resto ("Sim", "Opt") na cor do texto; devolve
/// onde o nome acaba
pub fn programName(font: rl.Font, name: [:0]const u8, x: f32, y: f32, size: f32) f32 {
    const prefix = "Aero";
    if (!std.mem.startsWith(u8, name, prefix)) {
        theme.text(font, name, x, y, size, theme.colors.accent);
        return x + theme.textWidth(font, name, size);
    }
    theme.text(font, prefix, x, y, size, theme.colors.accent);
    const rest_x = x + theme.textWidth(font, prefix, size);
    const rest: [:0]const u8 = name[prefix.len..];
    theme.text(font, rest, rest_x, y, size, theme.colors.ink);
    return rest_x + theme.textWidth(font, rest, size);
}

/// o relógio das animações (o brilho do nome do avião); o print pode prendê-lo num instante (`tempo=SEGUNDOS`)
pub var frozen_time: ?f64 = null;

/// os segundos desde que a janela abriu, ou o instante preso do print
pub fn clock() f64 {
    return frozen_time orelse rl.getTime();
}

/// escreve `content` na cor do destaque com um brilho claro que passa por ele, da esquerda para a direita, a cada
/// poucos segundos (o nome do avião aberto, que está "vivo"); devolve onde o texto acaba
pub fn shimmer(font: rl.Font, content: [:0]const u8, x: f32, y: f32, size: f32) f32 {
    const total = theme.textWidth(font, content, size);
    glow(.{ .x = x - 6, .y = y - 3, .width = total + 12, .height = size + 6 }, 6);
    shimmerSpan(font, content, x, y, size, theme.colors.accent, .{ .start = x, .width = total });
    return x + total;
}

/// o nome do programa como no `programName` ("Aero" no destaque, o resto na cor do texto), com o mesmo brilho do
/// `shimmer` passando pelo nome inteiro; devolve onde o nome acaba
pub fn shimmerName(font: rl.Font, name: [:0]const u8, x: f32, y: f32, size: f32) f32 {
    const total = theme.textWidth(font, name, size);
    glow(.{ .x = x - 6, .y = y - 3, .width = total + 12, .height = size + 6 }, 6);
    const sweep: Sweep = .{ .start = x, .width = total };
    const prefix = "Aero";
    if (!std.mem.startsWith(u8, name, prefix)) {
        shimmerSpan(font, name, x, y, size, theme.colors.accent, sweep);
        return x + total;
    }
    shimmerSpan(font, prefix, x, y, size, theme.colors.accent, sweep);
    shimmerSpan(font, name[prefix.len..], x + theme.textWidth(font, prefix, size), y, size, theme.colors.ink, sweep);
    return x + total;
}

/// por onde o brilho passa: do começo do texto inteiro até o fim dele
const Sweep = struct { start: f32, width: f32 };

/// escreve `content` em `color`, clareando as letras por onde o brilho de `sweep` está passando agora
fn shimmerSpan(font: rl.Font, content: [:0]const u8, x: f32, y: f32, size: f32, color: rl.Color, sweep: Sweep) void {
    const period: f64 = 3.2; // segundos entre uma passada e a outra
    const phase: f32 = @floatCast(@mod(clock(), period) / period);
    const band = 26.0; // largura do brilho (px)
    const center = sweep.start - 2 * band + phase * (sweep.width + 4 * band);
    var cursor = x;
    var buffer: [8:0]u8 = undefined;
    var letters = (std.unicode.Utf8View.init(content) catch return).iterator();
    while (letters.nextCodepointSlice()) |letter| {
        @memcpy(buffer[0..letter.len], letter);
        buffer[letter.len] = 0;
        const glyph: [:0]const u8 = buffer[0..letter.len :0];
        const advance = theme.textWidth(font, glyph, size) + theme.spacing(size);
        const distance = (cursor + advance / 2 - center) / band;
        const light: f32 = @exp(-distance * distance);
        theme.text(font, glyph, cursor, y, size, mixColor(color, theme.hex(0xffffff), light * (if (theme.mode == .dark) @as(f32, 0.85) else 0.6)));
        cursor += advance;
    }
}

fn mixColor(from: rl.Color, to: rl.Color, amount: f32) rl.Color {
    const part = std.math.clamp(amount, 0, 1);
    const channel = struct {
        fn of(a: u8, b: u8, t: f32) u8 {
            return @intFromFloat(@round(@as(f32, @floatFromInt(a)) * (1 - t) + @as(f32, @floatFromInt(b)) * t));
        }
    }.of;
    return .{ .r = channel(from.r, to.r, part), .g = channel(from.g, to.g, part), .b = channel(from.b, to.b, part), .a = from.a };
}

/// o interruptor (ligado: o destaque com brilho e a bolinha à direita)
pub fn switchMark(rect: rl.Rectangle, on: bool) void {
    if (on) glow(rect, rect.height / 2);
    rounded(rect, rect.height / 2, if (on) theme.colors.accent else theme.colors.line);
    const knob = rect.height / 2 - 3;
    rl.drawCircleV(.{ .x = if (on) rect.x + rect.width - knob - 3 else rect.x + knob + 3, .y = rect.y + rect.height / 2 }, knob, theme.hex(0xffffff));
}

/// o cabeçalho mostra o botão do modo das cores (a tela de planta dos Projetos, que tem cor própria, desliga)
pub var show_mode_button: bool = true;

/// o botão do modo das cores, encostado à direita de `right`: troca entre o claro e o escuro e grava a escolha
pub fn modeButton(ui: *Ui, right: f32, y: f32, height: f32) void {
    if (modeSwitch(ui, right, y, height)) |chosen| ui.setMode(chosen, true);
}

/// a largura do `modeSwitch`
pub const mode_switch_width: f32 = 132;

/// "Claro | Escuro", encostado à direita de `right`, com o modo de agora marcado; devolve o outro se foi clicado
pub fn modeSwitch(ui: *Ui, right: f32, y: f32, height: f32) ?theme.Mode {
    const half = mode_switch_width / 2;
    const rect: rl.Rectangle = .{ .x = right - mode_switch_width, .y = y, .width = mode_switch_width, .height = height };
    rounded(rect, 7, theme.colors.field);
    var chosen: ?theme.Mode = null;
    for ([_]theme.Mode{ .light, .dark }, [_][:0]const u8{ "Claro", "Escuro" }, 0..) |mode, caption, index| {
        const part: rl.Rectangle = .{ .x = rect.x + half * @as(f32, @floatFromInt(index)), .y = y, .width = half, .height = height };
        const active = theme.mode == mode;
        if (active) rounded(part, 7, theme.colors.accent) else if (ui.hovering(part)) rounded(part, 7, theme.colors.hover);
        const color = if (!active) theme.colors.ink else if (luminance(theme.colors.accent) > 0.55) theme.hex(0x10202e) else theme.hex(0xffffff);
        theme.text(ui.fonts.regular, caption, part.x + (half - theme.textWidth(ui.fonts.regular, caption, 14)) / 2, y + (height - 14) / 2, 14, color);
        if (!active and ui.clickedIn(part)) chosen = mode;
    }
    roundedLines(rect, 7, theme.colors.line);
    return chosen;
}

fn luminance(color: rl.Color) f32 {
    return (0.299 * @as(f32, @floatFromInt(color.r)) + 0.587 * @as(f32, @floatFromInt(color.g)) + 0.114 * @as(f32, @floatFromInt(color.b))) / 255;
}

/// barra de abas: a ativa fica no fundo azul claro, com o texto e um traço embaixo em azul; devolve verdadeiro se
/// mudou
pub fn tabBar(ui: *Ui, rect: rl.Rectangle, labels: []const [:0]const u8, active: *usize, size: f32) bool {
    rl.drawRectangleRec(rect, theme.colors.panel);
    // as abas cabem na largura: primeiro com folga, depois com menos folga, e por fim todas da mesma largura com o
    // texto cortado com "…"
    const space: f32 = 4;
    const usable = rect.width - 24;
    var padding: f32 = 32;
    var total: f32 = 0;
    for (labels) |caption| total += theme.textWidth(ui.fonts.regular, caption, size) + padding + space;
    if (total > usable) {
        padding = 14;
        total = 0;
        for (labels) |caption| total += theme.textWidth(ui.fonts.regular, caption, size) + padding + space;
    }
    const even: ?f32 = if (total > usable and labels.len > 0) (usable - space * @as(f32, @floatFromInt(labels.len - 1))) / @as(f32, @floatFromInt(labels.len)) else null;
    var x = rect.x + 12;
    var changed = false;
    var buffer: [128]u8 = undefined;
    for (labels, 0..) |caption, i| {
        const w = even orelse theme.textWidth(ui.fonts.regular, caption, size) + padding;
        const shown = if (even != null) fitted(ui.fonts.regular, caption, size, w - 10, &buffer) else caption;
        const tab: rl.Rectangle = .{ .x = x, .y = rect.y + 4, .width = w, .height = rect.height - 8 };
        const is_active = i == active.*;
        if (is_active) {
            rounded(tab, 7, theme.colors.selected);
            const underline: rl.Rectangle = .{ .x = tab.x + 10, .y = tab.y + tab.height - 3, .width = tab.width - 20, .height = 3 };
            glow(underline, 1.5);
            rl.drawRectangleRec(underline, theme.colors.accent);
        } else if (ui.hovering(tab)) rounded(tab, 7, theme.colors.hover);
        const text_width = theme.textWidth(ui.fonts.regular, shown, size);
        theme.text(ui.fonts.regular, shown, tab.x + (w - text_width) / 2, tab.y + (tab.height - size) / 2, size, if (is_active) theme.colors.accent else theme.colors.ink);
        if (ui.clickedIn(tab) and !is_active) {
            active.* = i;
            changed = true;
        }
        x += w + space;
    }
    rl.drawRectangleRec(.{ .x = rect.x, .y = rect.y + rect.height - 1, .width = rect.width, .height = 1 }, theme.colors.line);
    return changed;
}

/// botão principal (azul, texto branco); devolve verdadeiro no clique
pub fn primaryButton(ui: *Ui, rect: rl.Rectangle, caption: [:0]const u8, enabled: bool) bool {
    const hover = enabled and ui.hovering(rect);
    if (enabled) glow(rect, 8);
    rounded(rect, 8, if (!enabled) theme.colors.line else if (hover) theme.colors.accent_hover else theme.colors.accent);
    const size: f32 = 17;
    const w = theme.textWidth(ui.fonts.regular, caption, size);
    theme.text(ui.fonts.regular, caption, rect.x + (rect.width - w) / 2, rect.y + (rect.height - size) / 2, size, theme.colors.on_accent);
    return enabled and ui.clickedIn(rect);
}

/// barra de progresso (a fração `fill` de 0 a 1 em azul)
pub fn progressBar(rect: rl.Rectangle, fill: f32) void {
    rounded(rect, rect.height / 2, theme.colors.line);
    const width = rect.width * std.math.clamp(fill, 0, 1);
    if (width > 0) {
        const filled: rl.Rectangle = .{ .x = rect.x, .y = rect.y, .width = width, .height = rect.height };
        glow(filled, rect.height / 2);
        rounded(filled, rect.height / 2, theme.colors.accent);
    }
}

/// cartão: fundo branco de cantos arredondados, borda fina e o título em azul; devolve a área de dentro
pub fn card(ui: *Ui, rect: rl.Rectangle, title: [:0]const u8) rl.Rectangle {
    rounded(rect, 10, theme.colors.field);
    roundedLines(rect, 10, theme.colors.line);
    _ = tex.draw(ui.fonts.regular, title, rect.x + 16, rect.y + 11, 16, theme.colors.accent);
    return .{ .x = rect.x + 10, .y = rect.y + 34, .width = rect.width - 20, .height = rect.height - 44 };
}

/// cartão de tabela (diagnóstico, resumo): o mesmo cartão, com mais espaço abaixo do título
pub fn labeledCard(ui: *Ui, rect: rl.Rectangle, title: [:0]const u8) rl.Rectangle {
    const inner = card(ui, rect, title);
    return .{ .x = inner.x + 6, .y = inner.y + 8, .width = inner.width - 12, .height = inner.height - 8 };
}

/// a cor de um estado do diagnóstico
pub fn statusColor(status: Status) rl.Color {
    return switch (status) {
        .ok => theme.colors.ok,
        .atencao => theme.colors.warning,
        .falha => theme.colors.failure,
        .info => theme.colors.muted,
    };
}

/// os estados de um item do diagnóstico (os mesmos do aerosim em Python)
pub const Status = enum { ok, atencao, falha, info };

/// uma linha de tabela: colunas em x fixos, texto cortado na largura da coluna
pub fn tableRow(ui: *Ui, y: f32, columns: []const f32, cells: []const [:0]const u8, colors: []const rl.Color, size: f32) void {
    for (cells, 0..) |cell, i| {
        theme.text(ui.fonts.regular, cell, columns[i], y, size, colors[@min(i, colors.len - 1)]);
    }
}

/// texto formatado num buffer (para números nas telas)
/// o texto da área de transferência (vazio se ela não tem texto: o raylib devolve nulo e `rl.getClipboardText` cai)
pub fn clipboardText() [:0]const u8 {
    const pointer: ?[*:0]const u8 = @ptrCast(rl.cdef.GetClipboardText());
    return if (pointer) |text| std.mem.span(text) else "";
}

pub fn format(buffer: []u8, comptime fmt: []const u8, args: anytype) [:0]const u8 {
    return std.fmt.bufPrintZ(buffer, fmt, args) catch "…";
}

/// o último QR code desenhado (refeito só quando o texto muda)
var qr_cache: struct { text: [256]u8 = undefined, length: usize = 0, code: ?qr.Qr = null } = .{};

/// o QR code de `text` (o guardado, se é o mesmo texto); nulo se não cabe
fn qrOf(text: []const u8) ?*const qr.Qr {
    if (text.len > qr_cache.text.len) return null;
    if (qr_cache.length != text.len or !std.mem.eql(u8, qr_cache.text[0..qr_cache.length], text)) {
        @memcpy(qr_cache.text[0..text.len], text);
        qr_cache.length = text.len;
        qr_cache.code = qr.encode(text) catch null;
    }
    return if (qr_cache.code) |*code| code else null;
}

/// o lado, em pixels, do QR code de `text` com a margem clara (0 se não cabe)
pub fn qrSide(text: []const u8, module: f32) f32 {
    const code = qrOf(text) orelse return 0;
    return (@as(f32, @floatFromInt(code.size)) + 8) * module;
}

/// desenha o QR code de `text` com o canto de cima à esquerda em (`left`, `top`), `module` pixels por módulo e a
/// margem clara de 4 módulos que a norma pede; devolve o lado em pixels (0 se o texto não cabe num QR)
pub fn qrCode(text: []const u8, left: f32, top: f32, module: f32) f32 {
    const code = qrOf(text) orelse return 0;
    const side = qrSide(text, module);
    rl.drawRectangleRec(.{ .x = left, .y = top, .width = side, .height = side }, rl.Color.white);
    for (0..code.size) |row| for (0..code.size) |column| if (code.dark(column, row)) {
        rl.drawRectangleRec(.{
            .x = left + (@as(f32, @floatFromInt(column)) + 4) * module,
            .y = top + (@as(f32, @floatFromInt(row)) + 4) * module,
            .width = module,
            .height = module,
        }, rl.Color.black);
    };
    return side;
}
