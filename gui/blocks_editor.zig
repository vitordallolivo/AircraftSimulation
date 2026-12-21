//! O editor de blocos, quase em tela cheia: a paleta de blocos à esquerda (em gavetas), a área de desenho no meio
//! (arrastar blocos, puxar uma ligação de uma saída até uma entrada, arrastar o fundo para andar, rodinha para
//! aproximar) e os parâmetros do bloco escolhido à direita. Serve para qualquer biblioteca de blocos do núcleo
//! (`core.blocks`): quem abre o editor diz quais blocos existem, a lista de caminhos para os parâmetros de caminho e,
//! se quiser, o valor de cada bloco para mostrar embaixo dele.
//!
//! Os botões de cima: Abrir, Salvar, Cancelar (volta ao que estava quando abriu e fecha) e Fechar (pergunta se há
//! mudança sem salvar). O editor não lê nem grava arquivo: ele devolve o pedido (`Action`) e quem usa faz.
const std = @import("std");
const rl = @import("raylib");
const rg = @import("raygui");
const core = @import("aerosim");
const theme = @import("theme.zig");
const widgets = @import("widgets.zig");
const dialogs = @import("dialogs.zig");
const scroll = @import("scroll.zig");
const undo = @import("undo.zig");

const blocks = core.blocks;
const reading_mod = core.formula_reading;

/// o que o editor pede para quem usa
pub const Action = enum { open, save, save_and_close, cancel, close };

/// o valor de um bloco para mostrar embaixo dele (vazio: nada)
pub const Preview = struct {
    context: *anyopaque,
    text: *const fn (context: *anyopaque, graph: *const blocks.Graph, node: u32, buffer: []u8) []const u8,
};

const node_width: f32 = 180;
const header_height: f32 = 26;
const port_height: f32 = 22;
const footer_height: f32 = 22;
const port_radius: f32 = 6;
/// os mesmos tamanhos, para o "Organizar" do núcleo
const layout: blocks.Layout = .{ .width = node_width, .header = header_height, .port = port_height, .footer = footer_height };
const palette_width: f32 = 230;
const inspector_width: f32 = 300;
const toolbar_height: f32 = 48;

pub const Editor = struct {
    gpa: std.mem.Allocator = std.heap.page_allocator,
    graph: ?blocks.Graph = null,
    title: [96:0]u8 = @splat(0),
    /// o diagrama como estava ao abrir (ou ao salvar), para Cancelar e para saber se mudou
    saved_text: []u8 = &.{},
    dirty: bool = false,
    asking_close: bool = false,
    message: [160:0]u8 = @splat(0),
    // a vista: o ponto do diagrama no canto de cima da área de desenho e a escala
    pan: rl.Vector2 = .{ .x = -40, .y = -40 },
    zoom: f32 = 1,
    panning: bool = false,
    fit_pending: bool = true, // enquadrar tudo no próximo quadro (ao abrir, ou "Ver tudo")
    selected: ?u32 = null,
    moving: ?u32 = null,
    move_offset: rl.Vector2 = .{ .x = 0, .y = 0 },
    wiring: ?struct { node: u32, port: u8 } = null,
    dropping: ?usize = null, // o tipo puxado da paleta
    closed_groups: [16]bool = @splat(false),
    palette_area: scroll.ScrollArea = .{},
    // o parâmetro em edição no quadro da direita (índice do parâmetro; `filter_field` é a busca de caminhos)
    editing: ?usize = null,
    edit_text: [256:0]u8 = @splat(0),
    edit_fresh: bool = false, // número recém-aberto: a primeira tecla troca o valor inteiro
    edit_start: usize = 0,
    filter: [96:0]u8 = @splat(0),
    filter_editing: bool = false,
    path_area: scroll.ScrollArea = .{},
    inspector_area: scroll.ScrollArea = .{}, // o quadro da direita rola quando o bloco tem muitos parâmetros
    inspector_node: ?u32 = null, // o bloco que o quadro mostrava (outro bloco: volta para o topo)
    /// os caminhos que um parâmetro de caminho pode ter (dados por quem usa)
    paths: []const []const u8 = &.{},
    /// o nome do primeiro botão de cima (a ação `open`): "Abrir…", ou outro que quem usa trata (ex.: "Padrão")
    open_caption: [:0]const u8 = "Abrir…",
    /// um nome legível por caminho, na mesma ordem (vazio: a lista mostra só os caminhos)
    path_labels: []const []const u8 = &.{},
    preview: ?Preview = null,
    /// o que existe fora do diagrama (ex.: o que o avião do projeto tem: "asa", "controle"); um requisito de bloco
    /// que nem isto nem um bloco antes dele entrega vira aviso
    context: []const []const u8 = &.{},
    /// a janela da fórmula aberta: o bloco e o parâmetro em edição (o texto fica em `formula_text` até Aplicar)
    formula: ?struct { node: u32, index: usize } = null,
    formula_text: [512:0]u8 = @splat(0),
    // Ctrl+Z / Ctrl+Shift+Z: o diagrama em texto antes de cada mudança, e o de agora
    undo_steps: undo.History = .{},
    redo_steps: undo.History = .{},
    snapshot: []u8 = &.{},
    moved: bool = false, // um bloco andou neste arraste (vira um passo só, ao soltar)

    /// verdadeiro enquanto o editor está aberto
    pub fn active(editor: *const Editor) bool {
        return editor.graph != null;
    }

    /// abre o editor com o diagrama gravado em `text` (vazio: um diagrama em branco)
    pub fn begin(editor: *Editor, gpa: std.mem.Allocator, library: *const blocks.Library, text: []const u8, title: []const u8) blocks.Error!void {
        editor.end();
        editor.gpa = gpa;
        editor.graph = if (std.mem.trim(u8, text, " \r\n\t").len == 0) blocks.Graph.init(gpa, library) else try blocks.Graph.load(gpa, library, text);
        const length = @min(title.len, editor.title.len);
        editor.title = @splat(0);
        @memcpy(editor.title[0..length], title[0..length]);
        editor.selected = null;
        editor.editing = null;
        editor.asking_close = false;
        editor.message[0] = 0;
        editor.fit_pending = true;
        editor.markSaved();
        editor.resetHistory();
    }

    /// troca o diagrama aberto por outro (o "Abrir" de quem usa); o novo conta como salvo
    pub fn replace(editor: *Editor, text: []const u8) blocks.Error!void {
        const graph = &(editor.graph orelse return);
        const library = graph.library;
        const fresh = try blocks.Graph.load(editor.gpa, library, text);
        graph.deinit();
        editor.graph = fresh;
        editor.selected = null;
        editor.editing = null;
        editor.fit_pending = true;
        editor.markSaved();
        editor.resetHistory();
    }

    /// fecha o editor e solta a memória
    pub fn end(editor: *Editor) void {
        if (editor.graph) |*graph| graph.deinit();
        editor.graph = null;
        if (editor.saved_text.len > 0) editor.gpa.free(editor.saved_text);
        editor.saved_text = &.{};
        editor.undo_steps.clear();
        editor.redo_steps.clear();
        if (editor.snapshot.len > 0) editor.gpa.free(editor.snapshot);
        editor.snapshot = &.{};
    }

    /// esquece o que dava para desfazer e guarda o diagrama de agora como o ponto de partida
    fn resetHistory(editor: *Editor) void {
        editor.undo_steps.clear();
        editor.redo_steps.clear();
        editor.takeSnapshot();
    }

    fn takeSnapshot(editor: *Editor) void {
        if (editor.snapshot.len > 0) editor.gpa.free(editor.snapshot);
        editor.snapshot = editor.toJson(editor.gpa) catch &.{};
    }

    /// volta o diagrama para `text` (desfazer, refazer); o de agora vai para a pilha `keep`
    fn travel(editor: *Editor, from: *undo.History, keep: *undo.History, name: []const u8) void {
        const graph = &(editor.graph orelse return);
        const text = from.pop() orelse {
            editor.say("Nada para {s}.", .{name});
            return;
        };
        defer from.release(text);
        const fresh = blocks.Graph.load(editor.gpa, graph.library, text) catch {
            editor.say("Não deu para {s}.", .{name});
            return;
        };
        if (editor.snapshot.len > 0) keep.push(editor.snapshot);
        graph.deinit();
        editor.graph = fresh;
        editor.selected = null;
        editor.editing = null;
        editor.takeSnapshot();
        editor.dirty = !std.mem.eql(u8, editor.snapshot, editor.saved_text);
        editor.message[0] = 0;
    }

    /// Ctrl+Z
    pub fn undoStep(editor: *Editor) void {
        editor.travel(&editor.undo_steps, &editor.redo_steps, "desfazer");
    }

    /// Ctrl+Shift+Z (ou Ctrl+Y)
    pub fn redoStep(editor: *Editor) void {
        editor.travel(&editor.redo_steps, &editor.undo_steps, "refazer");
    }

    /// Ctrl+C: o bloco escolhido vai para a área de transferência (como um diagrama de um bloco só, em texto)
    pub fn copySelected(editor: *Editor) bool {
        const graph = &(editor.graph orelse return false);
        const node = editor.selected orelse {
            editor.say("Escolha um bloco para copiar.", .{});
            return false;
        };
        var single = blocks.Graph.init(editor.gpa, graph.library);
        defer single.deinit();
        const kind = graph.kindOf(node);
        const item = graph.nodes.items[node];
        const copy = single.add(kind.id, item.x, item.y) catch return false;
        for (kind.params, item.params) |definition, value| single.setParam(copy, definition.name, value) catch {};
        var out: std.Io.Writer.Allocating = .init(editor.gpa);
        defer out.deinit();
        single.save(&out.writer) catch return false;
        const text = editor.gpa.dupeZ(u8, out.written()) catch return false;
        defer editor.gpa.free(text);
        rl.setClipboardText(text);
        editor.say("\"{s}\" copiado.", .{kind.label});
        return true;
    }

    /// Ctrl+V: os blocos da área de transferência entram no diagrama, um pouco ao lado, com as ligações entre eles
    pub fn paste(editor: *Editor) void {
        const graph = &(editor.graph orelse return);
        const text = widgets.clipboardText();
        var pasted = blocks.Graph.load(editor.gpa, graph.library, text) catch {
            editor.say("A área de transferência não tem um bloco deste editor.", .{});
            return;
        };
        defer pasted.deinit();
        if (pasted.nodes.items.len == 0) return;
        const first: u32 = @intCast(graph.nodes.items.len);
        for (pasted.nodes.items, 0..) |item, k| {
            const kind = pasted.kindOf(@intCast(k));
            const node = graph.add(kind.id, item.x + 40, item.y + 40) catch return;
            for (kind.params, item.params) |definition, value| graph.setParam(node, definition.name, value) catch {};
        }
        for (pasted.links.items) |link| graph.connect(first + link.from, link.from_port, first + link.to, link.to_port) catch {};
        editor.selected = first;
        editor.changed();
    }

    /// os atalhos do teclado (fora de um campo de texto): Ctrl+Z, Ctrl+Shift+Z / Ctrl+Y, Ctrl+X, Ctrl+C, Ctrl+V
    fn shortcuts(editor: *Editor) void {
        if (editor.editing_any()) return;
        const control = rl.isKeyDown(.left_control) or rl.isKeyDown(.right_control) or rl.isKeyDown(.left_super) or rl.isKeyDown(.right_super);
        if (!control) return;
        const shift = rl.isKeyDown(.left_shift) or rl.isKeyDown(.right_shift);
        if (rl.isKeyPressed(.z)) {
            if (shift) editor.redoStep() else editor.undoStep();
        } else if (rl.isKeyPressed(.y)) {
            editor.redoStep();
        } else if (rl.isKeyPressed(.c)) {
            _ = editor.copySelected();
        } else if (rl.isKeyPressed(.x)) {
            if (editor.copySelected()) {
                const graph = &editor.graph.?;
                graph.remove(editor.selected.?);
                editor.selected = null;
                editor.changed();
            }
        } else if (rl.isKeyPressed(.v)) {
            editor.paste();
        }
    }

    /// o diagrama em JSON (para gravar); a memória é de quem chama
    pub fn toJson(editor: *const Editor, memory: std.mem.Allocator) ![]u8 {
        const graph = &(editor.graph orelse return error.NotOpen);
        var out: std.Io.Writer.Allocating = .init(memory);
        try graph.save(&out.writer);
        return out.toOwnedSlice();
    }

    /// o que está aberto passa a ser o salvo (chamar depois de gravar)
    pub fn markSaved(editor: *Editor) void {
        if (editor.saved_text.len > 0) editor.gpa.free(editor.saved_text);
        editor.saved_text = editor.toJson(editor.gpa) catch &.{};
        editor.dirty = false;
    }

    /// "Organizar": os blocos em colunas, do que entra para o resultado, com o mínimo de ligações cruzadas
    pub fn organize(editor: *Editor) void {
        const graph = &(editor.graph orelse return);
        blocks.arrange(graph, editor.gpa, layout) catch {
            editor.say("Não deu para organizar.", .{});
            return;
        };
        editor.changed();
        editor.fit_pending = true;
    }

    /// a cor do grupo `group` da biblioteca: os grupos da paleta em ordem, depois os que só têm blocos escondidos
    /// (os de desenhos antigos)
    fn groupColor(library: *const blocks.Library, group: []const u8) rl.Color {
        var seen: [16][]const u8 = undefined;
        var count: usize = 0;
        for ([_]bool{ false, true }) |hidden_pass| for (library.kinds) |kind| {
            if (kind.hidden != hidden_pass) continue;
            const known = for (seen[0..count]) |name| {
                if (std.mem.eql(u8, name, kind.group)) break true;
            } else false;
            if (known or count == seen.len) continue;
            if (std.mem.eql(u8, kind.group, group)) return theme.colors.groups[count % theme.colors.groups.len];
            seen[count] = kind.group;
            count += 1;
        };
        return theme.colors.accent;
    }

    /// "Reduzir": os blocos repetidos viram um só (a conta não muda; cada pedaço é calculado uma vez no desenho)
    pub fn reduce(editor: *Editor) void {
        const graph = &(editor.graph orelse return);
        const removed = graph.reduce();
        if (removed == 0) {
            editor.say("Nenhum bloco repetido.", .{});
            return;
        }
        editor.selected = null;
        editor.organize();
        editor.say("{d} blocos repetidos juntados.", .{removed});
    }

    fn changed(editor: *Editor) void {
        editor.dirty = true;
        editor.message[0] = 0;
        // o diagrama de antes vai para o Ctrl+Z; uma mudança nova apaga o que dava para refazer
        if (editor.snapshot.len > 0) editor.undo_steps.push(editor.snapshot);
        editor.redo_steps.clear();
        editor.takeSnapshot();
    }

    fn say(editor: *Editor, comptime fmt: []const u8, args: anytype) void {
        _ = std.fmt.bufPrintZ(&editor.message, fmt, args) catch {};
    }

    // ------------------------------------------------------------------ geometria

    fn nodeHeight(graph: *const blocks.Graph, node: u32) f32 {
        return layout.height(graph, node);
    }

    fn toScreen(editor: *const Editor, canvas: rl.Rectangle, x: f32, y: f32) rl.Vector2 {
        return .{ .x = canvas.x + (x - editor.pan.x) * editor.zoom, .y = canvas.y + (y - editor.pan.y) * editor.zoom };
    }

    fn toWorld(editor: *const Editor, canvas: rl.Rectangle, point: rl.Vector2) rl.Vector2 {
        return .{ .x = (point.x - canvas.x) / editor.zoom + editor.pan.x, .y = (point.y - canvas.y) / editor.zoom + editor.pan.y };
    }

    fn nodeRect(editor: *const Editor, canvas: rl.Rectangle, node: u32) rl.Rectangle {
        const graph = &editor.graph.?;
        const item = graph.nodes.items[node];
        const corner = editor.toScreen(canvas, item.x, item.y);
        return .{ .x = corner.x, .y = corner.y, .width = node_width * editor.zoom, .height = nodeHeight(graph, node) * editor.zoom };
    }

    fn inputPoint(editor: *const Editor, canvas: rl.Rectangle, node: u32, port: usize) rl.Vector2 {
        const rect = editor.nodeRect(canvas, node);
        return .{ .x = rect.x, .y = rect.y + (header_height + (@as(f32, @floatFromInt(port)) + 0.5) * port_height) * editor.zoom };
    }

    fn outputPoint(editor: *const Editor, canvas: rl.Rectangle, node: u32, port: usize) rl.Vector2 {
        const rect = editor.nodeRect(canvas, node);
        return .{ .x = rect.x + rect.width, .y = rect.y + (header_height + (@as(f32, @floatFromInt(port)) + 0.5) * port_height) * editor.zoom };
    }

    fn near(a: rl.Vector2, b: rl.Vector2, distance: f32) bool {
        return (a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y) <= distance * distance;
    }

    // ------------------------------------------------------------------ desenho

    /// desenha o editor por cima de `screen` e trata o mouse; devolve o pedido do quadro, se houver
    pub fn draw(editor: *Editor, ui: *widgets.Ui, screen: rl.Rectangle) ?Action {
        if (editor.graph == null) return null;
        rl.drawRectangleRec(screen, .{ .r = 20, .g = 30, .b = 50, .a = 110 });
        const box: rl.Rectangle = .{ .x = screen.x + 16, .y = screen.y + 16, .width = screen.width - 32, .height = screen.height - 32 };
        widgets.rounded(box, 10, theme.colors.background);
        widgets.roundedLines(box, 10, theme.colors.line);

        // com a pergunta de fechar ou a janela da fórmula aberta, o resto é só desenho: o clique é da janela
        // (desenhada por último)
        const asking = editor.asking_close or editor.formula != null;
        const saved = .{ ui.clicked, ui.pressed, ui.held, ui.wheel };
        if (asking) {
            ui.clicked = false;
            ui.pressed = false;
            ui.held = false;
            ui.wheel = 0;
        }
        const action = editor.drawToolbar(ui, .{ .x = box.x, .y = box.y, .width = box.width, .height = toolbar_height });
        if (action) |chosen| return chosen;
        const body_top = box.y + toolbar_height;
        const body_height = box.height - toolbar_height - 30;
        const palette: rl.Rectangle = .{ .x = box.x + 8, .y = body_top, .width = palette_width, .height = body_height };
        const inspector: rl.Rectangle = .{ .x = box.x + box.width - inspector_width - 8, .y = body_top, .width = inspector_width, .height = body_height };
        const canvas: rl.Rectangle = .{ .x = palette.x + palette.width + 8, .y = body_top, .width = inspector.x - palette.x - palette.width - 16, .height = body_height };

        // a ordem do mouse: quadro da direita e paleta primeiro, a área de desenho com o que sobrar
        editor.drawInspector(ui, inspector);
        editor.drawPalette(ui, palette);
        editor.drawCanvas(ui, canvas);
        editor.drawStatus(ui, .{ .x = box.x + 12, .y = box.y + box.height - 26, .width = box.width - 24, .height = 22 });
        if (asking) {
            ui.clicked = saved[0];
            ui.pressed = saved[1];
            ui.held = saved[2];
            ui.wheel = saved[3];
            ui.click_taken = false;
            if (editor.formula != null) {
                editor.drawFormulaWindow(ui, box);
                return null;
            }
            return editor.drawCloseQuestion(ui, box);
        }
        if (!editor.editing_any() and rl.isKeyPressed(.escape)) {
            if (editor.dirty) editor.asking_close = true else return .close;
        }
        return null;
    }

    fn editing_any(editor: *const Editor) bool {
        return editor.editing != null or editor.filter_editing or editor.formula != null;
    }

    fn drawToolbar(editor: *Editor, ui: *widgets.Ui, bar: rl.Rectangle) ?Action {
        var buffer: [140]u8 = undefined;
        const title = std.mem.sliceTo(&editor.title, 0);
        theme.text(ui.fonts.bold, widgets.format(&buffer, "{s}{s}", .{ title, if (editor.dirty) " •" else "" }), bar.x + 18, bar.y + 14, 19, theme.colors.accent);
        if (dialogs.button(ui, .{ .x = bar.x + bar.width - 16 - 4 * 112 - 112, .y = bar.y + 9, .width = 104, .height = 32 }, "Ver tudo")) editor.fit_pending = true;
        if (dialogs.button(ui, .{ .x = bar.x + bar.width - 16 - 4 * 112 - 2 * 112, .y = bar.y + 9, .width = 104, .height = 32 }, "Organizar")) editor.organize();
        if (editor.graph != null and editor.graph.?.library.pure and dialogs.button(ui, .{ .x = bar.x + bar.width - 16 - 4 * 112 - 3 * 112, .y = bar.y + 9, .width = 104, .height = 32 }, "Reduzir")) editor.reduce();
        const captions = [_][:0]const u8{ editor.open_caption, "Salvar", "Cancelar", "Fechar" };
        const actions = [_]Action{ .open, .save, .cancel, .close };
        var x = bar.x + bar.width - 16;
        var k: usize = captions.len;
        while (k > 0) {
            k -= 1;
            const width: f32 = 104;
            x -= width + 8;
            const rect: rl.Rectangle = .{ .x = x, .y = bar.y + 9, .width = width, .height = 32 };
            const pressed = if (k == 1) widgets.primaryButton(ui, rect, captions[k], true) else dialogs.button(ui, rect, captions[k]);
            if (!pressed) continue;
            switch (actions[k]) {
                .cancel => return .cancel,
                .close => if (editor.dirty) {
                    editor.asking_close = true;
                } else return .close,
                else => return actions[k],
            }
        }
        return null;
    }

    fn drawCloseQuestion(editor: *Editor, ui: *widgets.Ui, box: rl.Rectangle) ?Action {
        const width: f32 = 460;
        const rect: rl.Rectangle = .{ .x = box.x + (box.width - width) / 2, .y = box.y + box.height / 2 - 70, .width = width, .height = 140 };
        widgets.glow(rect, 10);
        widgets.rounded(rect, 10, theme.colors.field);
        widgets.roundedLines(rect, 10, theme.colors.line);
        theme.text(ui.fonts.bold, "Há mudanças sem salvar", rect.x + 20, rect.y + 18, 18, theme.colors.ink);
        theme.text(ui.fonts.regular, "Salvar antes de fechar?", rect.x + 20, rect.y + 46, 15, theme.colors.muted);
        const y = rect.y + rect.height - 48;
        if (widgets.primaryButton(ui, .{ .x = rect.x + 20, .y = y, .width = 150, .height = 32 }, "Salvar e fechar", true)) {
            editor.asking_close = false;
            return .save_and_close;
        }
        if (dialogs.button(ui, .{ .x = rect.x + 180, .y = y, .width = 130, .height = 32 }, "Descartar")) {
            editor.asking_close = false;
            return .cancel;
        }
        if (dialogs.button(ui, .{ .x = rect.x + 320, .y = y, .width = 120, .height = 32 }, "Voltar") or rl.isKeyPressed(.escape)) editor.asking_close = false;
        return null;
    }

    fn drawStatus(editor: *Editor, ui: *widgets.Ui, rect: rl.Rectangle) void {
        var buffer: [200]u8 = undefined;
        const graph = &editor.graph.?;
        const own = std.mem.sliceTo(&editor.message, 0);
        const lacking = graph.firstMissing(editor.context);
        const shown: [:0]const u8 = if (own.len > 0) widgets.format(&buffer, "{s}", .{own}) else if (graph.check()) |problem| widgets.format(&buffer, "Falta ligar a entrada \"{s}\" do bloco \"{s}\"", .{
            graph.inputsOf(problem.node)[problem.port], graph.kindOf(problem.node).label,
        }) else if (lacking) |found| widgets.format(&buffer, "\"{s}\" não roda: precisa de {s} (clique no bloco para ver)", .{ graph.kindOf(found.node).label, found.need }) else widgets.format(&buffer, "{d} blocos, {d} ligações. Tudo ligado.", .{ graph.nodes.items.len, graph.links.items.len });
        const color = if (own.len > 0 or graph.check() != null or lacking != null) theme.colors.warning else theme.colors.muted;
        theme.text(ui.fonts.regular, shown, rect.x, rect.y + 3, 15, color);
        theme.text(ui.fonts.regular, "arrastar o fundo: andar · rodinha: aproximar · Delete: tirar · Ctrl+Z/Ctrl+Shift+Z · Ctrl+X/C/V", rect.x + rect.width - 690, rect.y + 3, 14, theme.colors.muted);
    }

    // ------------------------------------------------------------------ paleta

    fn drawPalette(editor: *Editor, ui: *widgets.Ui, rect: rl.Rectangle) void {
        const graph = &editor.graph.?;
        const library = graph.library;
        widgets.rounded(rect, 8, theme.colors.panel);
        const top = editor.palette_area.begin(ui, rect);
        var y = top + 8;
        var buffer: [96]u8 = undefined;
        var groups: [16][]const u8 = undefined;
        var group_count: usize = 0;
        for (library.kinds) |kind| {
            if (kind.hidden) continue;
            const known = for (groups[0..group_count]) |group| {
                if (std.mem.eql(u8, group, kind.group)) break true;
            } else false;
            if (!known and group_count < groups.len) {
                groups[group_count] = kind.group;
                group_count += 1;
            }
        }
        for (groups[0..group_count], 0..) |group, group_index| {
            const head: rl.Rectangle = .{ .x = rect.x + 6, .y = y, .width = rect.width - 24, .height = 26 };
            const open = !editor.closed_groups[group_index];
            const tint = groupColor(library, group);
            widgets.disclosure(head.x + 8, head.y + 13, 8, open, tint);
            theme.text(ui.fonts.bold, widgets.format(&buffer, "{s}", .{if (group.len > 0) group else "Blocos"}), head.x + 20, head.y + 5, 15, tint);
            if (ui.clickedIn(head)) editor.closed_groups[group_index] = open;
            y += 28;
            if (!open) continue;
            for (library.kinds, 0..) |kind, kind_index| {
                if (kind.hidden or !std.mem.eql(u8, kind.group, group)) continue;
                const item: rl.Rectangle = .{ .x = rect.x + 12, .y = y, .width = rect.width - 34, .height = 26 };
                const hover = ui.hovering(item);
                widgets.rounded(item, 5, if (hover) theme.colors.hover else theme.colors.field);
                widgets.roundedLines(item, 5, theme.colors.line);
                rl.drawRectangleRec(.{ .x = item.x, .y = item.y + 4, .width = 4, .height = item.height - 8 }, tint);
                theme.text(ui.fonts.regular, widgets.format(&buffer, "{s}", .{kind.label}), item.x + 10, item.y + 5, 14, theme.colors.ink);
                if (hover and ui.pressed and !ui.click_taken) {
                    editor.dropping = kind_index;
                    ui.click_taken = true;
                }
                y += 30;
            }
            y += 4;
        }
        editor.palette_area.end(ui, rect, y);
    }

    // ------------------------------------------------------------------ área de desenho

    fn drawCanvas(editor: *Editor, ui: *widgets.Ui, canvas: rl.Rectangle) void {
        var graph = &editor.graph.?;
        widgets.rounded(canvas, 8, theme.colors.field);
        widgets.roundedLines(canvas, 8, theme.colors.line);
        const inside = ui.hovering(canvas);
        const released = rl.isMouseButtonReleased(.left);

        // aproximar com a rodinha, em volta do mouse
        if (inside and ui.wheel != 0 and !editor.editing_any()) {
            const before = editor.toWorld(canvas, ui.mouse);
            editor.zoom = std.math.clamp(editor.zoom * (1 + 0.1 * ui.wheel), 0.2, 1.8);
            const after = editor.toWorld(canvas, ui.mouse);
            editor.pan.x += before.x - after.x;
            editor.pan.y += before.y - after.y;
            ui.wheel = 0;
        }

        if (editor.fit_pending) editor.fit(canvas);
        ui.pushClip(canvas);
        defer ui.popClip();
        editor.drawGrid(canvas);

        // ligações
        for (graph.links.items) |link| {
            const start = editor.outputPoint(canvas, link.from, link.from_port);
            const finish = editor.inputPoint(canvas, link.to, link.to_port);
            rl.drawLineBezier(start, finish, 2.2 * editor.zoom, groupColor(graph.library, graph.kindOf(link.from).group));
        }

        // blocos (o mouse do último para o primeiro: o de cima ganha)
        var hovered_node: ?u32 = null;
        var hovered_input: ?struct { node: u32, port: u8 } = null;
        var hovered_output: ?struct { node: u32, port: u8 } = null;
        var index = graph.nodes.items.len;
        while (index > 0) {
            index -= 1;
            const node: u32 = @intCast(index);
            const kind = graph.kindOf(node);
            for (0..graph.inputsOf(node).len) |port| if (hovered_input == null and near(ui.mouse, editor.inputPoint(canvas, node, port), 10)) {
                hovered_input = .{ .node = node, .port = @intCast(port) };
            };
            for (0..kind.outputs.len) |port| if (hovered_output == null and near(ui.mouse, editor.outputPoint(canvas, node, port), 10)) {
                hovered_output = .{ .node = node, .port = @intCast(port) };
            };
            if (hovered_node == null and rl.checkCollisionPointRec(ui.mouse, editor.nodeRect(canvas, node))) hovered_node = node;
        }
        const problem = graph.check();
        for (graph.nodes.items, 0..) |_, k| editor.drawNode(ui, canvas, @intCast(k), problem);

        // começar: puxar ligação, mover bloco, andar
        if (inside and ui.pressed and !ui.click_taken) {
            ui.click_taken = true;
            editor.editing = null;
            editor.filter_editing = false;
            if (hovered_output) |output| {
                editor.wiring = .{ .node = output.node, .port = output.port };
            } else if (hovered_input) |input| {
                // puxar de uma entrada já ligada solta a ligação e continua com ela na mão
                if (graph.source(input.node, input.port)) |link| {
                    graph.disconnect(input.node, input.port);
                    editor.wiring = .{ .node = link.from, .port = link.from_port };
                    editor.changed();
                }
            } else if (hovered_node) |node| {
                editor.selected = node;
                editor.moving = node;
                const world = editor.toWorld(canvas, ui.mouse);
                editor.move_offset = .{ .x = world.x - graph.nodes.items[node].x, .y = world.y - graph.nodes.items[node].y };
            } else {
                editor.selected = null;
                editor.panning = true;
            }
        }
        if (ui.held) {
            if (editor.moving) |node| {
                const world = editor.toWorld(canvas, ui.mouse);
                const item = &graph.nodes.items[node];
                const x = world.x - editor.move_offset.x;
                const y = world.y - editor.move_offset.y;
                if (x != item.x or y != item.y) {
                    item.x = @round(x / 10) * 10;
                    item.y = @round(y / 10) * 10;
                    editor.dirty = true;
                    editor.moved = true;
                }
            } else if (editor.panning) {
                const delta = rl.getMouseDelta();
                editor.pan.x -= delta.x / editor.zoom;
                editor.pan.y -= delta.y / editor.zoom;
            }
        }
        if (editor.wiring) |wire| {
            const start = editor.outputPoint(canvas, wire.node, wire.port);
            rl.drawLineBezier(start, ui.mouse, 2.2 * editor.zoom, theme.colors.warning);
        }
        if (editor.dropping) |kind_index| {
            var buffer: [96]u8 = undefined;
            const label = widgets.format(&buffer, "{s}", .{graph.library.kinds[kind_index].label});
            const ghost: rl.Rectangle = .{ .x = ui.mouse.x - 10, .y = ui.mouse.y - 10, .width = node_width * editor.zoom, .height = header_height * editor.zoom };
            widgets.rounded(ghost, 6, theme.withAlpha(theme.colors.accent, 0.5));
            theme.text(ui.fonts.regular, label, ghost.x + 8, ghost.y + 5, 14, theme.colors.on_accent);
        }

        // soltar
        if (released) {
            if (editor.wiring) |wire| if (hovered_input) |input| {
                if (graph.connect(wire.node, wire.port, input.node, input.port)) {
                    editor.changed();
                } else |failure| switch (failure) {
                    error.Cycle => editor.say("Essa ligação faria uma volta (o bloco dependeria dele mesmo).", .{}),
                    else => editor.say("Não deu para ligar ({s}).", .{@errorName(failure)}),
                }
            };
            // soltar na área de desenho põe o bloco ali; um clique simples na paleta põe no meio do que se vê
            if (editor.dropping) |kind_index| {
                const at: rl.Vector2 = if (inside) ui.mouse else .{ .x = canvas.x + canvas.width / 2 - 60, .y = canvas.y + canvas.height / 2 - 30 };
                const world = editor.toWorld(canvas, at);
                if (graph.add(graph.library.kinds[kind_index].id, @round(world.x / 10) * 10, @round(world.y / 10) * 10)) |node| {
                    editor.selected = node;
                    editor.changed();
                } else |_| {}
            }
            editor.wiring = null;
            editor.dropping = null;
            if (editor.moved) { // o arraste inteiro é um passo do Ctrl+Z
                editor.moved = false;
                editor.changed();
            }
            editor.moving = null;
            editor.panning = false;
        }

        if (editor.selected) |node| if (!editor.editing_any() and (rl.isKeyPressed(.delete) or rl.isKeyPressed(.backspace))) {
            graph.remove(node);
            editor.selected = null;
            editor.changed();
        };
        editor.shortcuts(); // por último: desfazer troca o diagrama inteiro
    }

    /// a escala e o lugar que mostram todos os blocos
    fn fit(editor: *Editor, canvas: rl.Rectangle) void {
        editor.fit_pending = false;
        const graph = &editor.graph.?;
        if (graph.nodes.items.len == 0) {
            editor.zoom = 1;
            editor.pan = .{ .x = -40, .y = -40 };
            return;
        }
        var left: f32 = std.math.floatMax(f32);
        var top: f32 = std.math.floatMax(f32);
        var right: f32 = -std.math.floatMax(f32);
        var bottom: f32 = -std.math.floatMax(f32);
        for (graph.nodes.items, 0..) |node, k| {
            left = @min(left, node.x);
            top = @min(top, node.y);
            right = @max(right, node.x + node_width);
            bottom = @max(bottom, node.y + nodeHeight(graph, @intCast(k)));
        }
        const margin: f32 = 30;
        editor.zoom = std.math.clamp(@min((canvas.width - 2 * margin) / (right - left), (canvas.height - 2 * margin) / (bottom - top)), 0.2, 1); // todos os blocos na tela; a rodinha aproxima para ler
        editor.pan = .{ .x = left - margin / editor.zoom, .y = top - margin / editor.zoom };
    }

    fn drawGrid(editor: *const Editor, canvas: rl.Rectangle) void {
        const step = 40 * editor.zoom;
        var x = canvas.x - @mod(editor.pan.x * editor.zoom, step);
        while (x < canvas.x + canvas.width) : (x += step) rl.drawLineV(.{ .x = x, .y = canvas.y }, .{ .x = x, .y = canvas.y + canvas.height }, theme.colors.grid);
        var y = canvas.y - @mod(editor.pan.y * editor.zoom, step);
        while (y < canvas.y + canvas.height) : (y += step) rl.drawLineV(.{ .x = canvas.x, .y = y }, .{ .x = canvas.x + canvas.width, .y = y }, theme.colors.grid);
    }

    fn drawNode(editor: *Editor, ui: *widgets.Ui, canvas: rl.Rectangle, node: u32, problem: ?blocks.Problem) void {
        const graph = &editor.graph.?;
        const kind = graph.kindOf(node);
        const rect = editor.nodeRect(canvas, node);
        const zoom = editor.zoom;
        const is_selected = editor.selected != null and editor.selected.? == node;
        var needs_buffer: [8][]const u8 = undefined;
        const needs = graph.missing(node, editor.context, &needs_buffer);
        const is_bad = (problem != null and problem.?.node == node) or needs.len > 0;
        if (is_selected) widgets.glow(rect, 8);
        widgets.rounded(rect, 8 * zoom, theme.colors.background);
        widgets.roundedLines(rect, 8 * zoom, if (is_bad) theme.colors.warning else if (is_selected) theme.colors.accent else theme.colors.line);
        const head: rl.Rectangle = .{ .x = rect.x, .y = rect.y, .width = rect.width, .height = header_height * zoom };
        const tint = groupColor(graph.library, kind.group);
        widgets.rounded(head, 8 * zoom, tint);
        var buffer: [256]u8 = undefined;
        var title_buffer: [160]u8 = undefined;
        const size = 14 * zoom;
        // o título cabe no bloco: o que passa vira "…" (o texto inteiro aparece no quadro da direita)
        theme.text(ui.fonts.bold, widgets.fitted(ui.fonts.bold, editor.headline(node, &title_buffer), size, head.width - 16 * zoom, &buffer), head.x + 8 * zoom, head.y + 5 * zoom, size, theme.colors.on_accent);
        for (graph.inputsOf(node), 0..) |name, port| {
            const point = editor.inputPoint(canvas, node, port);
            const linked = graph.source(node, @intCast(port)) != null;
            rl.drawCircleV(point, port_radius * zoom, if (linked) tint else theme.colors.field);
            rl.drawCircleLinesV(point, port_radius * zoom, tint);
            theme.text(ui.fonts.regular, widgets.fitted(ui.fonts.regular, name, 13 * zoom, rect.width / 2 - 14 * zoom, &buffer), point.x + 10 * zoom, point.y - 8 * zoom, 13 * zoom, theme.colors.label);
        }
        for (kind.outputs, 0..) |name, port| {
            const point = editor.outputPoint(canvas, node, port);
            rl.drawCircleV(point, port_radius * zoom, tint);
            const label = widgets.fitted(ui.fonts.regular, name, 13 * zoom, rect.width / 2 - 14 * zoom, &buffer);
            theme.text(ui.fonts.regular, label, point.x - 10 * zoom - theme.textWidth(ui.fonts.regular, label, 13 * zoom), point.y - 8 * zoom, 13 * zoom, theme.colors.label);
        }
        if (needs.len > 0) { // o que falta para rodar, no pé do bloco
            var list: std.Io.Writer = .fixed(buffer[0 .. buffer.len - 1]);
            list.writeAll("falta: ") catch {};
            for (needs, 0..) |need, k| list.print("{s}{s}", .{ if (k > 0) ", " else "", need }) catch {};
            var shown_buffer: [160]u8 = undefined;
            theme.text(ui.fonts.bold, widgets.fitted(ui.fonts.bold, list.buffered(), 12 * zoom, rect.width - 16 * zoom, &shown_buffer), rect.x + 8 * zoom, rect.y + rect.height - footer_height * zoom + 4 * zoom, 12 * zoom, theme.colors.warning);
        } else if (editor.preview) |preview| {
            var value_buffer: [64]u8 = undefined;
            const value = preview.text(preview.context, graph, node, &value_buffer);
            var shown: [80]u8 = undefined;
            if (value.len > 0) theme.text(ui.fonts.mono, widgets.fitted(ui.fonts.mono, widgets.format(&shown, "= {s}", .{value}), 13 * zoom, rect.width - 16 * zoom, &buffer), rect.x + 8 * zoom, rect.y + rect.height - footer_height * zoom + 3 * zoom, 13 * zoom, theme.colors.ok);
        }
    }

    /// o título do bloco: o nome do tipo e, se houver, o primeiro parâmetro (o caminho, a constante, o nome)
    fn headline(editor: *const Editor, node: u32, buffer: []u8) []const u8 {
        const graph = &editor.graph.?;
        const kind = graph.kindOf(node);
        const values = graph.nodes.items[node].params;
        if (values.len == 0 or values[0].len == 0) return kind.label;
        const first = if (kind.params[0].kind == .path) editor.pathLabel(values[0]) else values[0];
        const room = buffer.len -| kind.label.len -| 6;
        const shown = first[0..@min(first.len, room)];
        return std.fmt.bufPrint(buffer, "{s}: {s}{s}", .{ kind.label, shown, if (shown.len < first.len) "…" else "" }) catch kind.label;
    }

    /// o nome legível de um caminho (o próprio caminho quando quem usa não deu nomes)
    pub fn pathLabel(editor: *const Editor, path: []const u8) []const u8 {
        for (editor.paths, 0..) |candidate, index| {
            if (index < editor.path_labels.len and std.mem.eql(u8, candidate, path)) return editor.path_labels[index];
        }
        return path;
    }

    // ------------------------------------------------------------------ parâmetros

    fn drawInspector(editor: *Editor, ui: *widgets.Ui, rect: rl.Rectangle) void {
        widgets.rounded(rect, 8, theme.colors.panel);
        var buffer: [160]u8 = undefined;
        const graph = &editor.graph.?;
        const node = editor.selected orelse {
            _ = widgets.paragraph(ui.fonts.regular, "Puxe um bloco da lista da esquerda para a área do meio. Ligue a bolinha da direita (a saída) na da esquerda de outro bloco (a entrada). Clique num bloco para ver e mudar os parâmetros dele.", rect.x + 14, rect.y + 14, rect.width - 28, 15, theme.colors.muted);
            return;
        };
        if (node >= graph.nodes.items.len) {
            editor.selected = null;
            return;
        }
        const kind = graph.kindOf(node);
        const library = graph.library;
        const can_join = library.formula_kind.len > 0 and kind.formulas.len > 0 and graph.inputsOf(node).len > 0 and !std.mem.eql(u8, kind.id, library.formula_kind);
        // os botões ficam fixos embaixo; o resto rola
        const content: rl.Rectangle = .{ .x = rect.x, .y = rect.y, .width = rect.width, .height = rect.height - (if (can_join) @as(f32, 90) else 50) };
        if (editor.inspector_node != node) editor.inspector_area.offset = 0;
        editor.inspector_node = node;
        const top = editor.inspector_area.begin(ui, content);
        theme.text(ui.fonts.bold, widgets.format(&buffer, "{s}", .{kind.label}), rect.x + 14, top + 12, 17, theme.colors.accent);
        var y = top + 42;
        if (kind.help.len > 0) {
            var help: [400]u8 = undefined;
            y += widgets.paragraph(ui.fonts.regular, widgets.format(&help, "{s}", .{kind.help}), rect.x + 14, y, rect.width - 28, 14, theme.colors.muted) + 12;
        }
        if (kind.requires.len > 0) { // do que precisa, e o que falta
            var needs_buffer: [8][]const u8 = undefined;
            const needs = graph.missing(node, editor.context, &needs_buffer);
            var text: [400]u8 = undefined;
            var out: std.Io.Writer = .fixed(text[0 .. text.len - 1]);
            out.writeAll("Precisa de: ") catch {};
            for (kind.requires, 0..) |need, k| out.print("{s}{s}", .{ if (k > 0) ", " else "", need }) catch {};
            out.writeAll(".") catch {};
            if (needs.len > 0) {
                out.writeAll(" Falta ") catch {};
                for (needs, 0..) |need, k| out.print("{s}{s}", .{ if (k > 0) " e " else "", need }) catch {};
                out.writeAll(": nem o avião do projeto tem, nem um bloco antes deste entrega. Assim este bloco não roda.") catch {};
            }
            y += widgets.paragraph(if (needs.len > 0) ui.fonts.bold else ui.fonts.regular, out.buffered(), rect.x + 14, y, rect.width - 28, 13, if (needs.len > 0) theme.colors.warning else theme.colors.label) + 12;
        }
        for (kind.params, 0..) |definition, index| {
            if (definition.kind == .hidden) continue;
            y += widgets.paragraph(ui.fonts.regular, definition.label, rect.x + 14, y, rect.width - 28, 14, theme.colors.label) + 2;
            const field: rl.Rectangle = .{ .x = rect.x + 14, .y = y, .width = rect.width - 28, .height = 28 };
            const value = graph.nodes.items[node].params[index];
            switch (definition.kind) {
                .choice => {
                    var x = field.x;
                    var row_y = field.y;
                    for (definition.choices) |choice| {
                        const caption = widgets.fitted(ui.fonts.regular, choice, 14, field.width - 18, &buffer);
                        const width = @min(theme.textWidth(ui.fonts.regular, caption, 14) + 18, field.width);
                        if (x + width > field.x + field.width) {
                            x = field.x;
                            row_y += 32;
                        }
                        const button: rl.Rectangle = .{ .x = x, .y = row_y, .width = width, .height = 28 };
                        const on = std.mem.eql(u8, choice, value);
                        widgets.rounded(button, 6, if (on) theme.colors.accent else theme.colors.field);
                        widgets.roundedLines(button, 6, theme.colors.line);
                        theme.text(ui.fonts.regular, caption, button.x + 9, button.y + 6, 14, if (on) theme.colors.on_accent else theme.colors.ink);
                        if (!on and ui.clickedIn(button)) {
                            graph.setParam(node, definition.name, choice) catch {};
                            editor.changed();
                        }
                        x += width + 6;
                    }
                    y = row_y + 40;
                },
                .expression => {
                    const height = editor.drawFormulaField(ui, field, node, index, value);
                    y += height + 12;
                },
                .path => {
                    y += editor.textField(ui, field, node, index, value) + 8;
                    y = editor.drawPathPicker(ui, .{ .x = field.x, .y = y, .width = field.width, .height = @max(220, content.y + content.height - y - 10) }, node, definition.name);
                },
                else => {
                    y += editor.textField(ui, field, node, index, value) + 12;
                },
            }
        }
        if (graph.inputsOf(node).len > 0 or kind.outputs.len > 0) {
            y += 6;
            var writer = std.Io.Writer.fixed(buffer[0 .. buffer.len - 1]);
            if (kind.formulas.len > 0 and graph.check() == null) {
                graph.formula(&writer, node, 0) catch {};
                const formula = writer.buffered();
                buffer[formula.len] = 0;
                theme.text(ui.fonts.regular, "Conta deste bloco", rect.x + 14, y, 14, theme.colors.label);
                y += 20 + widgets.paragraph(ui.fonts.mono, buffer[0..formula.len], rect.x + 14, y + 20, rect.width - 28, 13, theme.colors.ink);
            }
        }
        editor.inspector_area.end(ui, content, y + 10);
        if (can_join and dialogs.button(ui, .{ .x = rect.x + 14, .y = rect.y + rect.height - 80, .width = rect.width - 28, .height = 30 }, "Juntar a conta numa fórmula")) {
            if (graph.check() != null) {
                editor.say("Ligue as entradas que faltam antes de juntar.", .{});
            } else if (graph.collapse(node, library.formula_kind, library.formula_param)) |joined| {
                editor.selected = joined;
                editor.changed();
            } else |failure| editor.say("Não deu para juntar ({s}).", .{@errorName(failure)});
            return;
        }
        if (dialogs.button(ui, .{ .x = rect.x + 14, .y = rect.y + rect.height - 40, .width = rect.width - 28, .height = 30 }, "Tirar este bloco")) {
            graph.remove(node);
            editor.selected = null;
            editor.changed();
        }
    }

    /// o campo de uma fórmula no quadro da direita: o texto pintado por partes, inteiro (quebra em linhas); clicar
    /// abre a janela da fórmula. Devolve a altura usada
    fn drawFormulaField(editor: *Editor, ui: *widgets.Ui, field: rl.Rectangle, node: u32, index: usize, value: []const u8) f32 {
        const kind = editor.graph.?.kindOf(node);
        const size: f32 = 14;
        const lines = paintedLines(ui.fonts.mono, value, kind.reserved, size, field.width - 12, null);
        const box: rl.Rectangle = .{ .x = field.x, .y = field.y, .width = field.width, .height = @max(28, lines * (size + 4) + 10) };
        widgets.rounded(box, 5, theme.colors.field);
        widgets.roundedLines(box, 5, if (ui.hovering(box)) theme.colors.accent else theme.colors.line);
        _ = paintFormula(ui.fonts.mono, value, kind.reserved, box.x + 6, box.y + 6, size, box.width - 12, null, true);
        if (ui.clickedIn(box)) {
            editor.openFormula(node, index, value);
            // o cursor do texto vai para o fim agora, no quadro do clique (o raygui só põe o cursor com um clique)
            widgets.caretToEnd(ui, &editor.formula_text);
        }
        theme.text(ui.fonts.regular, "clique para editar e ver como é lida", box.x, box.y + box.height + 2, 12, theme.colors.muted);
        return box.height + 14;
    }

    /// abre a janela da fórmula do primeiro parâmetro de fórmula do bloco `node` (os prints)
    pub fn openFormulaOf(editor: *Editor, node: u32) void {
        const graph = &(editor.graph orelse return);
        if (node >= graph.nodes.items.len) return;
        for (graph.kindOf(node).params, 0..) |definition, index| if (definition.kind == .expression) {
            editor.selected = node;
            return editor.openFormula(node, index, graph.nodes.items[node].params[index]);
        };
    }

    fn openFormula(editor: *Editor, node: u32, index: usize, value: []const u8) void {
        editor.formula = .{ .node = node, .index = index };
        editor.editing = null;
        editor.filter_editing = false;
        editor.formula_text = @splat(0);
        const length = @min(value.len, editor.formula_text.len - 1);
        @memcpy(editor.formula_text[0..length], value[0..length]);
    }

    /// a janela da fórmula: o texto em edição, pintado por partes, como a conta foi entendida (com todos os
    /// parênteses e em árvore), as entradas que o texto cria e o que está ligado em cada uma
    fn drawFormulaWindow(editor: *Editor, ui: *widgets.Ui, box: rl.Rectangle) void {
        const open = editor.formula orelse return;
        const graph = &editor.graph.?;
        if (open.node >= graph.nodes.items.len) {
            editor.formula = null;
            return;
        }
        const kind = graph.kindOf(open.node);
        const definition = kind.params[open.index];
        const width = @min(box.width - 80, 900);
        const height = @min(box.height - 60, 560);
        const window: rl.Rectangle = .{ .x = box.x + (box.width - width) / 2, .y = box.y + (box.height - height) / 2, .width = width, .height = height };
        widgets.glow(window, 10);
        widgets.rounded(window, 10, theme.colors.background);
        widgets.roundedLines(window, 10, theme.colors.line);
        var buffer: [600]u8 = undefined;
        const left = window.x + 20;
        const inner = window.width - 40;
        theme.text(ui.fonts.bold, widgets.fitted(ui.fonts.bold, kind.label, 18, inner, &buffer), left, window.y + 16, 18, theme.colors.accent);
        var y = window.y + 44;
        y += widgets.paragraph(ui.fonts.regular, definition.label, left, y, inner, 14, theme.colors.label) + 4;

        // o texto em edição (Enter aplica, Esc cancela)
        const input: rl.Rectangle = .{ .x = left, .y = y, .width = inner, .height = 34 };
        const typed_done = rg.textBox(input, &editor.formula_text, true);
        y += 44;
        const text = std.mem.sliceTo(&editor.formula_text, 0);
        const result = reading_mod.read(text, kind.reserved);

        // o texto pintado (o erro sublinhado)
        theme.text(ui.fonts.regular, "Como está escrita", left, y, 13, theme.colors.muted);
        y += 18;
        y += paintFormula(ui.fonts.mono, text, kind.reserved, left, y, 20, inner, if (result.fault) |fault| fault.at else null, true) + 8;

        // como foi entendida
        if (result.fault) |fault| {
            var at_buffer: [40]u8 = undefined;
            const where = if (fault.at < text.len) widgets.format(&at_buffer, " (no caractere {d})", .{fault.at + 1}) else "";
            y += widgets.paragraph(ui.fonts.bold, widgets.format(&buffer, "Não dá para ler: {s}{s}.", .{ fault.describe(), where }), left, y, inner, 15, theme.colors.failure) + 8;
        } else {
            theme.text(ui.fonts.regular, "Como é lida (cada parêntese é um passo da conta)", left, y, 13, theme.colors.muted);
            y += 18;
            var writer = std.Io.Writer.fixed(buffer[0 .. buffer.len - 1]);
            result.writeGrouped(&writer) catch {};
            y += widgets.paragraph(ui.fonts.mono, writer.buffered(), left, y, inner, 16, theme.colors.ink) + 10;
            // os passos, em duas colunas se forem muitos (o resultado de um passo entra no seguinte como [n])
            var steps_buffer: [1600]u8 = undefined;
            var steps = std.Io.Writer.fixed(&steps_buffer);
            const count = result.writeSteps(&steps) catch 0;
            if (count > 1) {
                theme.text(ui.fonts.regular, "Passo a passo ([n] é o resultado do passo n)", left, y, 13, theme.colors.muted);
                y += 18;
                const columns: usize = if (count > 6) 2 else 1;
                const column_width = inner / @as(f32, @floatFromInt(columns));
                const rows = (count + columns - 1) / columns;
                var lines = std.mem.splitScalar(u8, steps.buffered(), '\n');
                var k: usize = 0;
                var tallest: f32 = 0;
                var column_y = y;
                while (lines.next()) |line| : (k += 1) {
                    if (line.len == 0) continue;
                    if (k == rows) column_y = y;
                    const column_x = left + @as(f32, @floatFromInt(k / rows)) * column_width;
                    const used = widgets.paragraph(ui.fonts.mono, line, column_x, column_y, column_width - 12, 14, theme.colors.ink);
                    column_y += used;
                    tallest = @max(tallest, column_y - y);
                }
                y += tallest + 8;
            }
        }

        // as entradas que o texto cria e o que está ligado em cada uma
        var names_memory: [4096]u8 = undefined;
        var fixed = std.heap.FixedBufferAllocator.init(&names_memory);
        var names: std.ArrayList([]const u8) = .empty;
        blocks.freeNames(fixed.allocator(), text, kind.reserved, &names) catch {};
        if (kind.inputs_from_text) {
            theme.text(ui.fonts.regular, "Entradas do bloco (cada nome vira uma bolinha à esquerda)", left, y, 13, theme.colors.muted);
            y += 18;
            const current = graph.inputsOf(open.node);
            var line: std.Io.Writer = .fixed(buffer[0 .. buffer.len - 1]);
            for (names.items, 0..) |name, k| {
                if (k > 0) line.writeAll(";  ") catch {};
                const port: ?usize = for (current, 0..) |candidate, p| {
                    if (std.mem.eql(u8, candidate, name)) break p;
                } else null;
                const source = if (port) |p| graph.source(open.node, @intCast(p)) else null;
                var title: [96]u8 = undefined;
                if (source) |link| line.print("{s}: ligada em {s}", .{ name, editor.headline(link.from, &title) }) catch {} else line.print("{s} (nova, sem ligação)", .{name}) catch {};
            }
            if (names.items.len == 0) line.writeAll("nenhuma: a conta só tem números") catch {};
            y += widgets.paragraph(ui.fonts.regular, line.buffered(), left, y, inner, 14, theme.colors.ink) + 10;
        }

        // as funções que o bloco conhece
        var known: std.Io.Writer = .fixed(buffer[0 .. buffer.len - 1]);
        known.writeAll("Funções e nomes reservados: ") catch {};
        for (kind.reserved, 0..) |name, k| known.print("{s}{s}", .{ if (k > 0) ", " else "", name }) catch {};
        known.writeAll(". Operadores: + − * / ^ e as comparações < ≤ > ≥ == !=") catch {};
        const bottom = window.y + window.height - 56;
        if (y < bottom - 40) _ = widgets.paragraph(ui.fonts.regular, known.buffered(), left, @max(y, bottom - widgets.paragraphHeight(ui.fonts.regular, known.buffered(), inner, 12) - 8), inner, 12, theme.colors.muted);

        const apply_rect: rl.Rectangle = .{ .x = window.x + window.width - 20 - 130, .y = window.y + window.height - 46, .width = 130, .height = 32 };
        const cancel_rect: rl.Rectangle = .{ .x = apply_rect.x - 140, .y = apply_rect.y, .width = 130, .height = 32 };
        const apply = widgets.primaryButton(ui, apply_rect, "Aplicar", true) or (typed_done and rl.isKeyPressed(.enter));
        const cancel = dialogs.button(ui, cancel_rect, "Cancelar") or rl.isKeyPressed(.escape);
        if (apply) {
            graph.setParam(open.node, definition.name, text) catch {};
            editor.formula = null;
            editor.changed();
            if (result.fault != null) editor.say("A fórmula ficou com um erro: confira antes de salvar.", .{});
        } else if (cancel) editor.formula = null;
        ui.click_taken = true;
    }

    /// um campo de texto do quadro da direita; fora da edição, o texto inteiro aparece quebrado em linhas dentro da
    /// caixa. Devolve a altura usada
    fn textField(editor: *Editor, ui: *widgets.Ui, field: rl.Rectangle, node: u32, index: usize, value: []const u8) f32 {
        const graph = &editor.graph.?;
        if (editor.editing != null and editor.editing.? == index) {
            const done = rg.textBox(field, &editor.edit_text, true);
            if (graph.kindOf(node).params[index].kind == .number) widgets.replaceOnType(ui, field, &editor.edit_text, &editor.edit_fresh, editor.edit_start);
            if (done) {
                editor.editing = null;
                graph.setParam(node, graph.kindOf(node).params[index].name, std.mem.sliceTo(&editor.edit_text, 0)) catch {};
                editor.changed();
            }
            return field.height;
        }
        const shown = if (graph.kindOf(node).params[index].kind == .path) editor.pathLabel(value) else value;
        const lines_height = widgets.paragraphHeight(ui.fonts.mono, shown, field.width - 12, 14);
        const box: rl.Rectangle = .{ .x = field.x, .y = field.y, .width = field.width, .height = @max(field.height, lines_height + 10) };
        widgets.rounded(box, 5, theme.colors.field);
        widgets.roundedLines(box, 5, if (ui.hovering(box)) theme.colors.accent else theme.colors.line);
        _ = widgets.paragraph(ui.fonts.mono, shown, box.x + 6, box.y + 6, box.width - 12, 14, theme.colors.ink);
        if (ui.clickedIn(box)) {
            editor.editing = index;
            editor.filter_editing = false;
            editor.edit_text = @splat(0);
            const length = @min(value.len, editor.edit_text.len - 1);
            @memcpy(editor.edit_text[0..length], value[0..length]);
            widgets.caretToEnd(ui, &editor.edit_text);
            editor.edit_fresh = true;
            editor.edit_start = length;
        }
        return box.height;
    }

    /// a busca nos caminhos dados por quem usa: digitar filtra, clicar escolhe
    fn drawPathPicker(editor: *Editor, ui: *widgets.Ui, rect: rl.Rectangle, node: u32, name: []const u8) f32 {
        const graph = &editor.graph.?;
        if (editor.paths.len == 0) return rect.y;
        const search: rl.Rectangle = .{ .x = rect.x, .y = rect.y, .width = rect.width, .height = 28 };
        if (editor.filter_editing) {
            if (rg.textBox(search, &editor.filter, true)) editor.filter_editing = false;
        } else {
            widgets.rounded(search, 5, theme.colors.field);
            widgets.roundedLines(search, 5, theme.colors.line);
            const typed = std.mem.sliceTo(&editor.filter, 0);
            var buffer: [120]u8 = undefined;
            theme.text(ui.fonts.regular, if (typed.len > 0) widgets.format(&buffer, "{s}", .{typed}) else "buscar (ex.: wing span)", search.x + 6, search.y + 6, 14, if (typed.len > 0) theme.colors.ink else theme.colors.muted);
            if (ui.clickedIn(search)) {
                editor.filter_editing = true;
                editor.editing = null;
                widgets.caretToEnd(ui, &editor.filter);
            }
        }
        const list: rl.Rectangle = .{ .x = rect.x, .y = rect.y + 34, .width = rect.width, .height = @max(60, rect.height - 34 - 44) };
        widgets.rounded(list, 5, theme.colors.field);
        const top = editor.path_area.begin(ui, list);
        const words = std.mem.sliceTo(&editor.filter, 0);
        var y = top + 4;
        var shown: usize = 0;
        var buffer: [160]u8 = undefined;
        for (editor.paths, 0..) |path, index| {
            const label = if (index < editor.path_labels.len) editor.path_labels[index] else "";
            if (!matches(path, words) and !(label.len > 0 and matches(label, words))) continue;
            shown += 1;
            if (y > list.y + list.height) {
                y += 22;
                continue;
            }
            const row: rl.Rectangle = .{ .x = list.x + 2, .y = y, .width = list.width - 16, .height = 22 };
            if (row.y + row.height > list.y) {
                if (ui.hovering(row)) rl.drawRectangleRec(row, theme.colors.hover);
                if (label.len > 0)
                    theme.text(ui.fonts.regular, widgets.format(&buffer, "{s}", .{label}), row.x + 4, row.y + 4, 13, theme.colors.ink)
                else
                    theme.text(ui.fonts.mono, widgets.format(&buffer, "{s}", .{path}), row.x + 4, row.y + 4, 13, theme.colors.ink);
                if (ui.clickedIn(row)) {
                    graph.setParam(node, name, path) catch {};
                    editor.changed();
                }
            }
            y += 22;
        }
        editor.path_area.end(ui, list, y);
        if (shown == 0) theme.text(ui.fonts.regular, "nenhum caminho com essas palavras", list.x + 6, list.y + 6, 14, theme.colors.muted);
        return list.y + list.height + 8;
    }
};

/// a cor de cada parte de uma fórmula
fn tokenColor(kind: reading_mod.TokenKind) rl.Color {
    return switch (kind) {
        .number => theme.colors.ok,
        .name => theme.colors.accent,
        .function => .{ .r = 142, .g = 68, .b = 173, .a = 255 },
        .operator, .comma => theme.colors.ink,
        .open, .close => theme.colors.muted,
        .space => theme.colors.ink,
        .unknown => theme.colors.failure,
    };
}

/// quantas linhas a fórmula pintada ocupa em `width`
fn paintedLines(font: rl.Font, text: []const u8, functions: []const []const u8, size: f32, width: f32, fault_at: ?usize) f32 {
    const height = paintFormula(font, text, functions, 0, 0, size, width, fault_at, false);
    return height / (size + 4);
}

/// desenha a fórmula com uma cor por parte, quebrando a linha entre as partes (ou dentro de um nome longo demais);
/// `fault_at` sublinha o caractere do erro. Devolve a altura
fn paintFormula(font: rl.Font, text: []const u8, functions: []const []const u8, x: f32, y: f32, size: f32, width: f32, fault_at: ?usize, draw_it: bool) f32 {
    var tokens: [256]reading_mod.Token = undefined;
    const found = reading_mod.tokenize(text, functions, &tokens);
    const line_height = size + 4;
    var cursor_x: f32 = 0;
    var line: f32 = 0;
    var piece: [520]u8 = undefined;
    for (found) |token| {
        var part = text[token.start..token.end];
        var start = token.start;
        while (part.len > 0) {
            var shown = widgets.format(&piece, "{s}", .{part});
            var part_width = theme.textWidth(font, shown, size);
            if (cursor_x > 0 and cursor_x + part_width > width) { // a parte vai para a linha de baixo
                line += 1;
                cursor_x = 0;
                if (token.kind == .space) break;
            }
            var used = part.len;
            if (part_width > width) { // sozinha não cabe: corta no que cabe
                used = 1;
                while (used < part.len) {
                    const next = used + (std.unicode.utf8ByteSequenceLength(part[used]) catch 1);
                    if (theme.textWidth(font, widgets.format(&piece, "{s}", .{part[0..@min(next, part.len)]}), size) > width) break;
                    used = @min(next, part.len);
                }
                shown = widgets.format(&piece, "{s}", .{part[0..used]});
                part_width = theme.textWidth(font, shown, size);
            }
            if (draw_it) {
                theme.text(font, shown, x + cursor_x, y + line * line_height, size, tokenColor(token.kind));
                if (fault_at) |at| if (at >= start and at < start + used) {
                    rl.drawRectangleRec(.{ .x = x + cursor_x, .y = y + line * line_height + size + 1, .width = @max(part_width, 8), .height = 2 }, theme.colors.failure);
                };
            }
            cursor_x += part_width;
            start += used;
            part = part[used..];
            if (part.len > 0) {
                line += 1;
                cursor_x = 0;
            }
        }
    }
    // o erro no fim do texto (falta algo depois): um traço depois do último caractere
    if (draw_it) if (fault_at) |at| if (at >= text.len) {
        rl.drawRectangleRec(.{ .x = x + cursor_x + 2, .y = y + line * line_height + size + 1, .width = 10, .height = 2 }, theme.colors.failure);
    };
    return (line + 1) * line_height;
}

/// verdadeiro se todas as palavras de `words` aparecem em `path` (sem diferença de maiúsculas)
pub fn matches(path: []const u8, words: []const u8) bool {
    var parts = std.mem.tokenizeAny(u8, words, " .");
    while (parts.next()) |word| {
        if (std.ascii.indexOfIgnoreCase(path, word) == null) return false;
    }
    return true;
}

test "a busca de caminhos aceita palavras soltas" {
    try std.testing.expect(matches("plane.surfaces.wing.span", "wing span"));
    try std.testing.expect(matches("plane.surfaces.wing.span", "WING"));
    try std.testing.expect(!matches("plane.surfaces.wing.span", "htail"));
    try std.testing.expect(matches("qualquer", ""));
}
