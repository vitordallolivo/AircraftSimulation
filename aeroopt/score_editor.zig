//! "Criar ou editar em blocos" da Pontuação: abre o editor de blocos da interface comum com a biblioteca da nota
//! (`score_blocks.zig`), o avião de partida do projeto como amostra (o valor de cada bloco aparece embaixo dele) e
//! todos os caminhos de números do avião montado para o bloco "Valor do avião". Salvar grava o .toml e o diagrama
//! ao lado (`<nome>.blocos.json`); a pontuação do problema passa a ser esse arquivo.
const std = @import("std");
const rl = @import("raylib");
const ui_kit = @import("ui");
const widgets = ui_kit.widgets;
const dialogs = ui_kit.dialogs;
const core = @import("aerosim");
const scoring = @import("scoring.zig");
const score_blocks = @import("score_blocks.zig");
const evaluate = @import("evaluate.zig");
const run_mod = @import("run.zig");
const aircraft_values = @import("aircraft_values.zig");

const Value = std.json.Value;
const max_nodes = 256;

pub const ScoreEditor = struct {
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
        var graph_text: []const u8 = "";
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
                    const json_path = std.fmt.allocPrint(memory, "{s}.blocos.json", .{path[0 .. path.len - 5]}) catch "";
                    graph_text = std.Io.Dir.cwd().readFileAlloc(io, json_path, memory, .limited(1 << 22)) catch "";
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
        if (graph_text.len > 0) {
            score_editor.editor.begin(std.heap.page_allocator, &score_blocks.library, graph_text, caption) catch {
                graph_text = "";
            };
        }
        if (graph_text.len == 0) {
            score_editor.editor.begin(std.heap.page_allocator, &score_blocks.library, "", caption) catch return;
            if (toml_text) |found| if (score_blocks.fromToml(std.heap.page_allocator, memory, found)) |graph| {
                score_editor.editor.graph.?.deinit();
                score_editor.editor.graph = graph;
                score_editor.editor.markSaved();
            } else |_| {};
        }
        // a amostra: o avião de partida montado uma vez
        if (base) |root| {
            if (evaluate.assemble(std.heap.page_allocator, io, root, &.{})) |designed| {
                score_editor.designed = designed;
                score_editor.quantities = run_mod.quantitiesOf(designed.result);
                if (designed.plane) |plane| if (aircraft_values.list(memory, plane)) |entries| {
                    const paths: [][]const u8 = memory.alloc([]const u8, entries.len) catch &.{};
                    for (entries, paths) |entry, *path| path.* = entry.path;
                    score_editor.editor.paths = paths;
                } else |_| {};
            } else |_| {}
        }
        score_editor.editor.preview = .{ .context = score_editor, .text = previewText };
        score_editor.cache_hash = 0;
    }

    fn setTarget(score_editor: *ScoreEditor, path: []const u8) void {
        const length = @min(path.len, score_editor.target.len);
        @memcpy(score_editor.target[0..length], path[0..length]);
        score_editor.target_len = length;
    }

    /// fecha o editor e solta a amostra
    pub fn close(score_editor: *ScoreEditor) void {
        score_editor.editor.end();
        if (score_editor.designed) |*designed| designed.deinit();
        score_editor.designed = null;
        _ = score_editor.arena.reset(.free_all);
        score_editor.editor.paths = &.{};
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
        var toml = score_blocks.toToml(memory, graph, name) catch |failure| {
            score_editor.sayFailure(failure);
            return false;
        };
        _ = scoring.compile(memory, toml) catch |failure| {
            _ = std.fmt.bufPrintZ(&score_editor.editor.message, "A conta não fecha ({s}); confira as fórmulas.", .{@errorName(failure)}) catch {};
            return false;
        };
        const json = score_editor.editor.toJson(memory) catch return false;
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
        } else |_| {}
        const json_path = std.fmt.allocPrint(memory, "{s}.blocos.json", .{path[0 .. path.len - 5]}) catch return false;
        std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = toml }) catch {
            _ = std.fmt.bufPrintZ(&score_editor.editor.message, "Não deu para gravar {s}.", .{path}) catch {};
            return false;
        };
        std.Io.Dir.cwd().writeFile(io, .{ .sub_path = json_path, .data = json }) catch {};
        score_editor.setTarget(path);
        score_editor.editor.markSaved();
        score_editor.saved_path = score_editor.target[0..score_editor.target_len];
        _ = std.fmt.bufPrintZ(&score_editor.editor.message, "Gravado em {s} (e o diagrama em {s}).", .{ std.fs.path.basename(path), std.fs.path.basename(json_path) }) catch {};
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
                score_editor.picker.show("Abrir pontuação (.toml ou .blocos.json)", "aeroopt/pontuacao", &.{ ".toml", ".json" });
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
        if (std.mem.endsWith(u8, path, ".json")) {
            score_editor.editor.replace(bytes) catch {
                _ = std.fmt.bufPrintZ(&score_editor.editor.message, "{s} não é um diagrama de pontuação.", .{std.fs.path.basename(path)}) catch {};
                return;
            };
            if (std.mem.endsWith(u8, path, ".blocos.json")) score_editor.setTarget(std.fmt.allocPrint(memory, "{s}.toml", .{path[0 .. path.len - ".blocos.json".len]}) catch "");
            return;
        }
        const graph = score_blocks.fromToml(std.heap.page_allocator, memory, bytes) catch {
            _ = std.fmt.bufPrintZ(&score_editor.editor.message, "{s} não é uma pontuação que eu leia.", .{std.fs.path.basename(path)}) catch {};
            return;
        };
        score_editor.editor.graph.?.deinit();
        score_editor.editor.graph = graph;
        score_editor.editor.selected = null;
        score_editor.editor.markSaved();
        score_editor.setTarget(path);
    }
};
