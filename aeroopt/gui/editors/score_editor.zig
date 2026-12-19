//! "Criar ou editar em blocos" da Pontuação: abre o editor de blocos da interface comum com a biblioteca da nota
//! (`score_blocks.zig`), o avião de partida do projeto como amostra (o valor de cada bloco aparece embaixo dele) e
//! todos os caminhos de números do avião montado para o bloco "Valor do avião". Salvar grava um arquivo só, o .toml:
//! a conta e, no fim dele, o desenho dos blocos; a pontuação do problema passa a ser esse arquivo.
const std = @import("std");
const equipment = @import("aircraft_model").catalog;
const rl = @import("raylib");
const ui_kit = @import("ui");
const widgets = ui_kit.widgets;
const dialogs = ui_kit.dialogs;
const core = @import("aerosim");
const scoring = @import("../../scoring/scoring.zig");
const score_blocks = @import("../../scoring/score_blocks.zig");
const evaluate = @import("../../evaluate/evaluate.zig");
const run_mod = @import("../../run/run.zig");
const aircraft_values = @import("../../evaluate/aircraft_values.zig");
const catalog = @import("../../evaluate/catalog.zig");

const Value = std.json.Value;
const max_nodes = 256;

pub const ScoreEditor = struct {
    /// o catálogo de motores, hélices e baterias do programa (a tela liga ao abrir)
    items: *const equipment.Catalog = &equipment.builtin,
    editor: ui_kit.blocks_editor.Editor = .{},
    picker: dialogs.FilePicker = .{},
    pending: enum { none, open, save } = .none,
    close_after_save: bool = false,
    // a memória do que vive enquanto o editor está aberto (caminhos, amostra) e a das contas de cada quadro
    arena: std.heap.ArenaAllocator = std.heap.ArenaAllocator.init(std.heap.page_allocator),
    frame: std.heap.ArenaAllocator = std.heap.ArenaAllocator.init(std.heap.page_allocator),
    designed: ?evaluate.Designed = null,
    quantities: std.EnumArray(scoring.Quantity, f64) = std.EnumArray(scoring.Quantity, f64).initFill(std.math.nan(f64)),
    target: [std.fs.max_path_bytes]u8 = undefined,
    target_len: usize = 0,
    // o valor de cada bloco, refeito quando o diagrama muda
    cache_hash: u64 = 0,
    cache: [max_nodes]f64 = @splat(std.math.nan(f64)),
    /// as grandezas criadas pelo usuário no problema (a lista mostra e a conta aceita o nome delas); quem abre põe
    user: []const scoring.Extra = &.{},
    /// o arquivo gravado por último (quem usa troca a pontuação do problema por ele)
    saved_path: ?[]const u8 = null,

    /// verdadeiro enquanto o editor está aberto
    pub fn active(score_editor: *const ScoreEditor) bool {
        return score_editor.editor.active();
    }

    /// abre o editor com a pontuação `spec` (MTOW, EE, um dos regulamentos ou um arquivo) e o avião `base` como amostra
    pub fn open(score_editor: *ScoreEditor, spec: []const u8, base: ?Value) void {
        score_editor.close();
        const memory = score_editor.arena.allocator();
        const io = ui_kit.system.io();
        score_editor.target_len = 0;
        var title: []const u8 = spec;
        var toml_text: ?[]const u8 = null;
        if (std.ascii.eqlIgnoreCase(spec, "MTOW") or std.ascii.eqlIgnoreCase(spec, "EE")) {
            toml_text = std.fmt.allocPrint(memory, "entradas = [\"{s}\"]\n[nota]\nexpressao = \"{s}\"\n", .{ if (std.ascii.eqlIgnoreCase(spec, "EE")) "ee" else "mtow", if (std.ascii.eqlIgnoreCase(spec, "EE")) "ee" else "mtow" }) catch null;
            title = "nova pontuação";
        } else {
            const stem = if (std.mem.endsWith(u8, spec, ".toml")) spec[0 .. spec.len - 5] else spec;
            const candidates = [_][]const u8{ "{s}.toml", "pontuacao/{s}.toml", "aeroopt/pontuacao/{s}.toml" };
            inline for (candidates) |pattern| if (toml_text == null) {
                const path = std.fmt.allocPrint(memory, pattern, .{stem}) catch "";
                if (std.Io.Dir.cwd().readFileAlloc(io, path, memory, .limited(1 << 20))) |found| {
                    toml_text = found;
                    score_editor.setTarget(path);
                } else |_| {}
            };
            if (toml_text == null) for (scoring.bundled) |file| if (std.mem.eql(u8, file.name, std.fs.path.stem(stem))) {
                toml_text = file.text;
            };
            if (toml_text) |found| if (scoring.parseToml(memory, found)) |tree| {
                if (tree.object.get("nome")) |name| if (name == .string) {
                    title = name.string;
                };
            } else |_| {};
        }
        var header: [140]u8 = undefined;
        const caption = std.fmt.bufPrint(&header, "Pontuação em blocos: {s}", .{title}) catch "Pontuação em blocos";
        score_editor.editor.begin(std.heap.page_allocator, &score_blocks.library, "", caption) catch return;
        if (toml_text) |found| score_editor.loadToml(found);
        // a amostra: o avião de partida montado uma vez
        if (base) |root| {
            if (evaluate.assemble(score_editor.items, std.heap.page_allocator, io, root, &.{})) |designed| {
                score_editor.designed = designed;
                score_editor.quantities = run_mod.quantitiesOf(designed.result);
                // o catálogo único: as grandezas por componente, com o nome e a unidade
                if (catalog.keysAndTexts(memory, designed.plane, score_editor.user)) |listed| {
                    score_editor.editor.paths = listed.keys;
                    score_editor.editor.path_labels = listed.texts;
                } else |_| {}
            } else |_| {}
        }
        // sem avião de partida: só as grandezas com nome
        if (score_editor.editor.paths.len == 0) if (catalog.keysAndTexts(memory, null, score_editor.user)) |listed| {
            score_editor.editor.paths = listed.keys;
            score_editor.editor.path_labels = listed.texts;
        } else |_| {};
        score_editor.editor.preview = .{ .context = score_editor, .text = previewText };
        score_editor.cache_hash = 0;
    }

    /// troca o diagrama aberto pelo do texto de um .toml (o desenho do fim, ou os blocos feitos da conta)
    fn loadToml(score_editor: *ScoreEditor, text: []const u8) void {
        const opened = score_blocks.openToml(std.heap.page_allocator, score_editor.arena.allocator(), text) catch |failure| {
            _ = std.fmt.bufPrintZ(&score_editor.editor.message, "Não deu para abrir a pontuação ({s}).", .{@errorName(failure)}) catch {};
            return;
        };
        if (score_editor.editor.graph) |*graph| graph.deinit();
        score_editor.editor.graph = opened.graph;
        score_editor.editor.selected = null;
        score_editor.editor.fit_pending = true;
        score_editor.editor.markSaved();
        if (opened.drawing_stale) _ = std.fmt.bufPrintZ(&score_editor.editor.message, "A conta foi mudada fora do editor: os blocos foram refeitos a partir dela.", .{}) catch {};
    }

    fn setTarget(score_editor: *ScoreEditor, path: []const u8) void {
        const length = @min(path.len, score_editor.target.len);
        std.mem.copyForwards(u8, score_editor.target[0..length], path[0..length]); // `path` pode ser o próprio alvo (Salvar no mesmo arquivo)
        score_editor.target_len = length;
    }

    /// fecha o editor e solta a amostra
    pub fn close(score_editor: *ScoreEditor) void {
        score_editor.editor.end();
        if (score_editor.designed) |*designed| designed.deinit();
        score_editor.designed = null;
        _ = score_editor.arena.reset(.free_all);
        score_editor.editor.paths = &.{};
        score_editor.editor.path_labels = &.{};
        score_editor.editor.preview = null;
    }

    fn previewText(context: *anyopaque, graph: *const core.blocks.Graph, node: u32, buffer: []u8) []const u8 {
        const score_editor: *ScoreEditor = @ptrCast(@alignCast(context));
        _ = graph;
        if (node >= max_nodes) return "";
        const value = score_editor.cache[node];
        if (std.math.isNan(value)) return "";
        return ui_kit.numbers.fieldText(buffer, value);
    }

    const Lookup = struct {
        plane: ?*const aircraft_values.Root,
        pub fn value(lookup: Lookup, path: []const u8) f64 {
            const plane = lookup.plane orelse return std.math.nan(f64);
            return aircraft_values.lookup(plane, path) orelse std.math.nan(f64);
        }
    };

    fn refreshCache(score_editor: *ScoreEditor) void {
        const graph = &(score_editor.editor.graph orelse return);
        _ = score_editor.frame.reset(.retain_capacity);
        const memory = score_editor.frame.allocator();
        var text: std.Io.Writer.Allocating = .init(memory);
        graph.save(&text.writer) catch return;
        const hash = std.hash.Wyhash.hash(0, text.written());
        if (hash == score_editor.cache_hash) return;
        score_editor.cache_hash = hash;
        const plane: ?*const aircraft_values.Root = if (score_editor.designed) |designed| designed.plane else null;
        score_blocks.blockValues(memory, graph, score_editor.quantities, Lookup{ .plane = plane }, &score_editor.cache);
    }

    /// grava o .toml e o diagrama em `path`; devolve falso (com a mensagem no editor) se o diagrama não fecha
    fn saveTo(score_editor: *ScoreEditor, path_in: []const u8) bool {
        const graph = &(score_editor.editor.graph orelse return false);
        const memory = score_editor.arena.allocator();
        const path = if (std.mem.endsWith(u8, path_in, ".toml")) path_in else std.fmt.allocPrint(memory, "{s}.toml", .{path_in}) catch return false;
        const name = std.fs.path.stem(path);
        var toml = score_blocks.toTomlWithDrawing(memory, graph, name) catch |failure| {
            score_editor.sayFailure(failure);
            return false;
        };
        _ = scoring.compileWith(memory, toml, .{ .quantities = score_editor.user }) catch |failure| {
            _ = std.fmt.bufPrintZ(&score_editor.editor.message, "A conta não fecha ({s}); confira as fórmulas.", .{@errorName(failure)}) catch {};
            return false;
        };
        const io = ui_kit.system.io();
        // o cabeçalho de comentários do arquivo que já existe (as fontes, o que fica de fora da nota) continua em cima
        if (std.Io.Dir.cwd().readFileAlloc(io, path, memory, .limited(1 << 20))) |old| {
            var end: usize = 0;
            var lines = std.mem.splitScalar(u8, old, '\n');
            while (lines.next()) |line| {
                if (!std.mem.startsWith(u8, line, "#") or std.mem.startsWith(u8, line, "# feito no editor")) break;
                end += line.len + 1;
            }
            if (end > 0) toml = std.mem.concat(memory, u8, &.{ old[0..end], toml }) catch toml;
            // o que o regulamento muda nas etapas (`[[modulo]]`) não tem bloco: vai junto, antes do desenho
            const kept = scoring.modulesText(memory, old) catch "";
            if (kept.len > 0) if (std.mem.indexOf(u8, toml, "# ---- o desenho")) |at| {
                toml = std.mem.concat(memory, u8, &.{ toml[0..at], kept[1..], "\n", toml[at..] }) catch toml;
            };
        } else |_| {}
        std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = toml }) catch {
            _ = std.fmt.bufPrintZ(&score_editor.editor.message, "Não deu para gravar {s}.", .{path}) catch {};
            return false;
        };
        score_editor.setTarget(path);
        score_editor.editor.markSaved();
        score_editor.saved_path = score_editor.target[0..score_editor.target_len];
        _ = std.fmt.bufPrintZ(&score_editor.editor.message, "Gravado em {s} (a conta e o desenho dos blocos).", .{std.fs.path.basename(path)}) catch {};
        return true;
    }

    fn sayFailure(score_editor: *ScoreEditor, failure: score_blocks.Error) void {
        const text: []const u8 = switch (failure) {
            error.NoScore => "Falta o bloco Nota.",
            error.TwoScores => "Há mais de um bloco Nota.",
            error.BadName => "Um termo está sem nome, com nome repetido ou com nome de uma entrada (use letras, números e _).",
            error.BadTier => "As faixas precisam do mesmo número de limites e de valores.",
            error.Unconnected => "Há uma entrada sem ligação (o bloco fica marcado).",
            else => @errorName(failure),
        };
        _ = std.fmt.bufPrintZ(&score_editor.editor.message, "{s}", .{text}) catch {};
    }

    /// grava no arquivo de onde veio (ou pergunta onde)
    pub fn save(score_editor: *ScoreEditor) bool {
        if (score_editor.target_len > 0) return score_editor.saveTo(score_editor.target[0..score_editor.target_len]);
        score_editor.pending = .save;
        score_editor.picker.showSave("Gravar a pontuação (.toml)", "aeroopt/pontuacao", &.{".toml"}, "minha_pontuacao.toml");
        return false;
    }

    /// desenha o editor (e a janela de arquivo dele) por cima de `whole`
    pub fn draw(score_editor: *ScoreEditor, ui: *widgets.Ui, whole: rl.Rectangle) void {
        if (!score_editor.active()) return;
        score_editor.refreshCache();
        if (score_editor.picker.open) {
            _ = score_editor.editor.draw(ui, whole);
            if (score_editor.picker.draw(ui, whole)) |path| {
                const what = score_editor.pending;
                score_editor.pending = .none;
                switch (what) {
                    .save => if (score_editor.saveTo(path) and score_editor.close_after_save) score_editor.close(),
                    .open => score_editor.openFile(path),
                    .none => {},
                }
            }
            ui.click_taken = true;
            return;
        }
        const action = score_editor.editor.draw(ui, whole) orelse return;
        switch (action) {
            .open => {
                score_editor.pending = .open;
                score_editor.picker.show("Abrir pontuação (.toml)", "aeroopt/pontuacao", &.{".toml"});
            },
            .save => _ = score_editor.save(),
            .save_and_close => {
                score_editor.close_after_save = true;
                if (score_editor.save()) score_editor.close();
            },
            .cancel, .close => score_editor.close(),
        }
        ui.click_taken = true;
        ui.wheel = 0;
    }

    fn openFile(score_editor: *ScoreEditor, path: []const u8) void {
        const memory = score_editor.arena.allocator();
        const io = ui_kit.system.io();
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, memory, .limited(1 << 22)) catch {
            _ = std.fmt.bufPrintZ(&score_editor.editor.message, "Não deu para abrir {s}.", .{path}) catch {};
            return;
        };
        score_editor.loadToml(bytes);
        score_editor.setTarget(path);
    }
};
