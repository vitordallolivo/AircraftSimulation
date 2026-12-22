//! A regra dos popups: toda janela por cima da tela que avisa, mostra o que vai mudar ou faz uma pergunta usa esta peça,
//! e por isso todas têm o mesmo jeito. Um popup tem um título, uma gravidade (informação, aviso ou pergunta), linhas
//! (um texto ou uma diferença "campo: antes → depois") e de um a três botões, da esquerda para a direita, o último
//! sendo o principal. Os popups esperam numa fila e aparece um por vez, na ordem em que chegaram; quem pediu reconhece
//! a resposta pelo `tag` que mandou.
//!
//!     var popup = Popup.init(.question, "Transmitir mudanças", 7);
//!     popup.addChange("envergadura", "1,5 m", "1,62 m", false);
//!     popup.addButton("Voltar");
//!     popup.addButton("Transmitir");
//!     _ = show(popup);
//!     // a cada quadro, depois da tela: if (draw(ui, tela)) |resposta| { resposta.tag == 7; resposta.button == 1 }
//!
//! A fila e as respostas não dependem da janela (`show`, `choose`), então se testam sem ela; só `draw` desenha.
const std = @import("std");
const rl = @import("raylib");
const theme = @import("theme.zig");
const widgets = @import("widgets.zig");
const dialogs = @import("dialogs.zig");

/// quantas linhas um popup guarda (a lista rola quando passa do que cabe na tela)
pub const max_lines = 96;
/// quantos botões
pub const max_buttons = 3;
/// quantos popups esperam na fila
pub const queue_capacity = 8;
/// quantas linhas aparecem de uma vez antes de a lista rolar
const visible_lines = 12;
const line_height: f32 = 24;
/// o lado de um módulo do QR code, em pixels
const code_module: f32 = 4;

/// o tipo do popup: muda a cor da faixa e do título
pub const Severity = enum { info, warning, question };

/// o que uma linha mostra
pub const LineKind = enum {
    /// um texto corrido de uma linha
    text,
    /// uma diferença: o campo, o valor de antes e o de depois
    change,
    /// uma diferença em conflito (outra pessoa mudou o mesmo campo antes)
    conflict,
    /// uma caixa de marcar (a resposta leva `checked`)
    check,
};

const Line = struct {
    kind: LineKind = .text,
    label: [80:0]u8 = [_:0]u8{0} ** 80,
    before: [48:0]u8 = [_:0]u8{0} ** 48,
    after: [48:0]u8 = [_:0]u8{0} ** 48,
};

/// um popup: guarda o que mostrar, por valor (memória fixa)
pub const Popup = struct {
    severity: Severity,
    /// quem pediu, para reconhecer a resposta
    tag: u32 = 0,
    title: [96:0]u8 = [_:0]u8{0} ** 96,
    lines: [max_lines]Line = undefined,
    line_count: usize = 0,
    buttons: [max_buttons][40:0]u8 = [_][40:0]u8{[_:0]u8{0} ** 40} ** max_buttons,
    button_count: usize = 0,
    /// quantas linhas além das que cabem foram descartadas (a tela avisa)
    dropped: usize = 0,
    scroll: usize = 0,
    /// a caixa de marcar (`addCheck`), se houver
    checked: bool = false,
    /// o texto do QR code mostrado embaixo das linhas (`setCode`; vazio: sem QR code)
    code: [200:0]u8 = [_:0]u8{0} ** 200,

    /// um popup vazio
    pub fn init(severity: Severity, title: []const u8, tag: u32) Popup {
        var popup: Popup = .{ .severity = severity, .tag = tag };
        copy(&popup.title, title);
        return popup;
    }

    /// uma linha de texto
    pub fn addText(popup: *Popup, text: []const u8) void {
        const line = popup.nextLine() orelse return;
        line.* = .{ .kind = .text };
        copy(&line.label, text);
    }

    /// uma diferença: o `label` do campo, o valor de `before` e o de `after`; `conflict` marca a que outra pessoa
    /// já mudou
    pub fn addChange(popup: *Popup, label: []const u8, before: []const u8, after: []const u8, conflict: bool) void {
        const line = popup.nextLine() orelse return;
        line.* = .{ .kind = if (conflict) .conflict else .change };
        copy(&line.label, label);
        copy(&line.before, before);
        copy(&line.after, after);
    }

    /// uma caixa de marcar (ex.: "não perguntar de novo"); a resposta diz se ficou marcada
    pub fn addCheck(popup: *Popup, label: []const u8, checked: bool) void {
        const line = popup.nextLine() orelse return;
        line.* = .{ .kind = .check };
        copy(&line.label, label);
        popup.checked = checked;
    }

    /// um QR code de `text` (um endereço) embaixo das linhas, para a câmera do celular
    pub fn setCode(popup: *Popup, text: []const u8) void {
        copy(&popup.code, text);
    }

    /// um botão (o último que entra é o principal)
    pub fn addButton(popup: *Popup, caption: []const u8) void {
        if (popup.button_count == max_buttons) return;
        copy(&popup.buttons[popup.button_count], caption);
        popup.button_count += 1;
    }

    fn nextLine(popup: *Popup) ?*Line {
        if (popup.line_count == max_lines) {
            popup.dropped += 1;
            return null;
        }
        popup.line_count += 1;
        return &popup.lines[popup.line_count - 1];
    }

    /// verdadeiro se alguma linha é uma diferença
    pub fn hasChanges(popup: *const Popup) bool {
        for (popup.lines[0..popup.line_count]) |line| if (line.kind == .change or line.kind == .conflict) return true;
        return false;
    }
};

/// a resposta: de qual popup (`tag`), qual botão (da esquerda, a partir de 0) e a caixa de marcar
pub const Answer = struct {
    tag: u32,
    button: u8,
    checked: bool = false,
};

var queue: [queue_capacity]Popup = undefined;
var queued: usize = 0;

/// põe um popup na fila (ele aparece quando os de antes forem respondidos); falso se a fila está cheia. Um popup sem
/// botão ganha um "OK".
pub fn show(popup: Popup) bool {
    if (queued == queue_capacity) return false;
    queue[queued] = popup;
    if (queue[queued].button_count == 0) queue[queued].addButton("OK");
    queued += 1;
    return true;
}

/// o popup da vez, se há
pub fn current() ?*Popup {
    return if (queued > 0) &queue[0] else null;
}

/// quantos estão esperando (contando o da vez)
pub fn count() usize {
    return queued;
}

/// verdadeiro se há um popup aberto: a tela de baixo não recebe cliques nem teclas
pub fn active() bool {
    return queued > 0;
}

/// responde o popup da vez com o botão `button` e passa para o próximo
pub fn choose(button: u8) ?Answer {
    if (queued == 0) return null;
    const answer: Answer = .{ .tag = queue[0].tag, .button = @min(button, @as(u8, @intCast(queue[0].button_count - 1))), .checked = queue[0].checked };
    std.mem.copyForwards(Popup, queue[0 .. queued - 1], queue[1..queued]);
    queued -= 1;
    return answer;
}

/// tira da fila todos os popups de `tag` (a coisa que eles perguntavam já não vale, por exemplo a sala fechou)
pub fn dismiss(tag: u32) void {
    var kept: usize = 0;
    for (0..queued) |index| {
        if (queue[index].tag == tag) continue;
        if (kept != index) queue[kept] = queue[index];
        kept += 1;
    }
    queued = kept;
}

/// esvazia a fila
pub fn clear() void {
    queued = 0;
}

/// desenha o popup da vez por cima de `screen`; devolve a resposta uma vez, quando um botão é apertado (Enter vale o
/// principal e Esc o primeiro botão)
pub fn draw(ui: *widgets.Ui, screen: rl.Rectangle) ?Answer {
    const popup = current() orelse return null;
    rl.drawRectangleRec(screen, .{ .r = 20, .g = 30, .b = 50, .a = 90 });

    const accent = severityColor(popup.severity);
    const has_changes = popup.hasChanges();
    const width = @min(if (has_changes) @as(f32, 640) else 460, screen.width - 24);
    const shown = @min(popup.line_count, visible_lines);
    const header: f32 = if (has_changes) 30 else 0; // a linha "Campo | Antes | Depois"
    const dropped_note: f32 = if (popup.dropped > 0) 22 else 0;
    const body = @as(f32, @floatFromInt(shown)) * line_height + header + dropped_note;
    const code_text = std.mem.sliceTo(&popup.code, 0);
    const code_side = if (code_text.len > 0) widgets.qrSide(code_text, code_module) else 0;
    const height = 34 + 14 + body + (if (code_side > 0) code_side + 12 else 0) + 18 + 50;
    const box: rl.Rectangle = .{
        .x = screen.x + (screen.width - width) / 2,
        .y = screen.y + @max(24, (screen.height - height) / 3),
        .width = width,
        .height = height,
    };
    const inner = widgets.card(ui, box, std.mem.sliceTo(&popup.title, 0));
    rl.drawRectangleRec(.{ .x = box.x + 1, .y = box.y + 12, .width = 4, .height = 22 }, accent);

    // a roda rola a lista quando há mais linhas do que cabem
    if (popup.line_count > visible_lines and ui.hovering(box)) {
        if (ui.wheel < 0 and popup.scroll + visible_lines < popup.line_count) popup.scroll += 1;
        if (ui.wheel > 0 and popup.scroll > 0) popup.scroll -= 1;
    }
    var y = inner.y + 8;
    if (has_changes) {
        const columns = changeColumns(inner);
        theme.text(ui.fonts.bold, "Campo", columns.label, y, 13, theme.colors.muted);
        theme.text(ui.fonts.bold, "Antes", columns.before, y, 13, theme.colors.muted);
        theme.text(ui.fonts.bold, "Depois", columns.after, y, 13, theme.colors.muted);
        rl.drawRectangleRec(.{ .x = inner.x + 6, .y = y + 20, .width = inner.width - 12, .height = 1 }, theme.colors.line);
        y += header;
    }
    for (popup.lines[popup.scroll..][0..shown]) |*line| {
        if (line.kind == .check) {
            const row: rl.Rectangle = .{ .x = inner.x + 6, .y = y - 3, .width = inner.width - 12, .height = line_height };
            if (ui.clickedIn(row)) popup.checked = !popup.checked;
            widgets.checkBox(.{ .x = inner.x + 10, .y = y - 1, .width = 18, .height = 18 }, popup.checked);
        }
        drawLine(ui, line, inner, y);
        y += line_height;
    }
    if (popup.dropped > 0) {
        var note: [96]u8 = undefined;
        theme.text(ui.fonts.regular, widgets.format(&note, "… e mais {d} linhas que não couberam", .{popup.dropped}), inner.x + 10, y, 13, theme.colors.muted);
    }

    if (code_side > 0) _ = widgets.qrCode(code_text, box.x + (box.width - code_side) / 2, box.y + box.height - 62 - code_side, code_module);

    var answer: ?Answer = null;
    const button_y = box.y + box.height - 46;
    var index: usize = popup.button_count;
    var right = box.x + box.width - 20;
    while (index > 0) {
        index -= 1;
        const rect: rl.Rectangle = .{ .x = right - 120, .y = button_y, .width = 120, .height = 32 };
        right -= 130;
        const caption = std.mem.sliceTo(&popup.buttons[index], 0);
        const primary = index == popup.button_count - 1;
        const pressed = if (primary)
            widgets.primaryButton(ui, rect, popup.buttons[index][0..caption.len :0], true)
        else
            dialogs.button(ui, rect, popup.buttons[index][0..caption.len :0]);
        if (pressed) answer = choose(@intCast(index));
    }
    if (answer == null and rl.isKeyPressed(.escape)) answer = choose(0);
    if (answer == null and (rl.isKeyPressed(.enter) or rl.isKeyPressed(.kp_enter))) answer = choose(@intCast(popup.button_count - 1));

    ui.click_taken = true;
    ui.wheel = 0;
    return answer;
}

/// a cor da faixa e do marcador de cada gravidade
fn severityColor(severity: Severity) rl.Color {
    return switch (severity) {
        .info => theme.colors.accent,
        .warning => theme.colors.warning,
        .question => theme.colors.accent,
    };
}

const Columns = struct { label: f32, before: f32, after: f32, end: f32 };

/// onde começa cada coluna de uma diferença dentro de `inner`
fn changeColumns(inner: rl.Rectangle) Columns {
    const room = inner.width - 20;
    return .{
        .label = inner.x + 10,
        .before = inner.x + 10 + room * 0.42,
        .after = inner.x + 10 + room * 0.72,
        .end = inner.x + inner.width - 10,
    };
}

fn drawLine(ui: *widgets.Ui, line: *const Line, inner: rl.Rectangle, y: f32) void {
    const columns = changeColumns(inner);
    switch (line.kind) {
        .text, .check => {
            const text = std.mem.sliceTo(&line.label, 0);
            const left: f32 = if (line.kind == .check) 36 else 10;
            ui.pushClip(.{ .x = inner.x, .y = y - 2, .width = inner.width, .height = line_height });
            theme.text(ui.fonts.regular, line.label[0..text.len :0], inner.x + left, y, 14, theme.colors.ink);
            ui.popClip();
        },
        .change, .conflict => {
            const conflict = line.kind == .conflict;
            if (conflict) rl.drawRectangleRec(.{ .x = inner.x + 4, .y = y - 3, .width = inner.width - 8, .height = line_height - 2 }, withAlpha(theme.colors.warning, 36));
            clippedText(ui, &line.label, columns.label, columns.before - 8, y, theme.colors.ink);
            clippedText(ui, &line.before, columns.before, columns.after - 8, y, theme.colors.muted);
            clippedText(ui, &line.after, columns.after, columns.end - (if (conflict) @as(f32, 70) else 0), y, if (conflict) theme.colors.warning else theme.colors.accent);
            if (conflict) theme.text(ui.fonts.bold, "conflito", columns.end - 64, y + 1, 12, theme.colors.warning);
        },
    }
}

fn clippedText(ui: *widgets.Ui, text: [:0]const u8, left: f32, right: f32, y: f32, color: rl.Color) void {
    ui.pushClip(.{ .x = left, .y = y - 2, .width = right - left, .height = line_height });
    theme.text(ui.fonts.regular, text, left, y, 14, color);
    ui.popClip();
}

fn withAlpha(color: rl.Color, alpha: u8) rl.Color {
    return .{ .r = color.r, .g = color.g, .b = color.b, .a = alpha };
}

/// copia `source` para `destination` (terminada em zero), cortando no que cabe sem partir um caractere UTF-8
fn copy(destination: []u8, source: []const u8) void {
    var length = @min(source.len, destination.len - 1);
    while (length > 0 and length < source.len and (source[length] & 0xC0) == 0x80) length -= 1;
    @memcpy(destination[0..length], source[0..length]);
    destination[length] = 0;
}

test "a fila mostra um por vez, na ordem, e cada resposta traz o tag de quem pediu" {
    clear();
    defer clear();
    var first = Popup.init(.question, "Transmitir", 1);
    first.addChange("envergadura", "1,5", "1,62", false);
    first.addButton("Voltar");
    first.addButton("Transmitir");
    try std.testing.expect(show(first));
    try std.testing.expect(show(Popup.init(.warning, "Versão diferente", 2))); // sem botão: ganha "OK"
    try std.testing.expectEqual(@as(usize, 2), count());
    try std.testing.expect(active());
    try std.testing.expectEqual(@as(u32, 1), current().?.tag);
    try std.testing.expect(current().?.hasChanges());

    const answer = choose(1).?;
    try std.testing.expectEqual(Answer{ .tag = 1, .button = 1 }, answer);
    try std.testing.expectEqual(@as(u32, 2), current().?.tag);
    try std.testing.expectEqualStrings("OK", std.mem.sliceTo(&current().?.buttons[0], 0));
    // um botão que não existe vale o último
    try std.testing.expectEqual(Answer{ .tag = 2, .button = 0 }, choose(5).?);
    try std.testing.expect(!active());
    try std.testing.expect(choose(0) == null);
}

test "fila cheia recusa, e dismiss tira os popups de um tag mantendo a ordem dos outros" {
    clear();
    defer clear();
    for (0..queue_capacity) |index| try std.testing.expect(show(Popup.init(.info, "x", @intCast(index % 2))));
    try std.testing.expect(!show(Popup.init(.info, "x", 9)));
    dismiss(0);
    try std.testing.expectEqual(@as(usize, queue_capacity / 2), count());
    try std.testing.expectEqual(@as(u32, 1), current().?.tag);
    dismiss(1);
    try std.testing.expect(!active());
}

test "linhas e botões respeitam os limites, e o texto é cortado sem partir um caractere" {
    var popup = Popup.init(.info, "ç" ** 100, 0); // 200 bytes: não cabe em 95
    try std.testing.expect(std.unicode.utf8ValidateSlice(std.mem.sliceTo(&popup.title, 0)));
    for (0..max_lines + 5) |_| popup.addText("linha");
    try std.testing.expectEqual(@as(usize, max_lines), popup.line_count);
    try std.testing.expectEqual(@as(usize, 5), popup.dropped);
    for (0..max_buttons + 2) |_| popup.addButton("b");
    try std.testing.expectEqual(@as(usize, max_buttons), popup.button_count);
    try std.testing.expect(!popup.hasChanges());
    popup.addChange("campo", "a", "b", true);
    try std.testing.expect(popup.hasChanges() == false); // a linha não coube (a lista está cheia)
}
