//! "Fluxo da otimização…": abre o editor de blocos da interface comum com a biblioteca do fluxo (`flow_blocks.zig`)
//! montada a partir do problema aberto. Salvar escreve o fluxo de volta no problema (variáveis livres, busca,
//! etapas, nota); "Padrão" troca o diagrama pelo fluxo de sempre (todas as etapas, os valores padrão), com as
//! variáveis livres de agora.
const std = @import("std");
const equipment = @import("aircraft_model").catalog;
const rl = @import("raylib");
const ui_kit = @import("ui");
const widgets = ui_kit.widgets;
const flow_blocks = @import("../../flow/flow_blocks.zig");
const problem_mod = @import("../../problem/problem.zig");
const evaluate = @import("../../evaluate/evaluate.zig");

pub const FlowEditor = struct {
    /// o catálogo de motores, hélices e baterias do programa (a tela liga ao abrir)
    items: *const equipment.Catalog = &equipment.builtin,
    editor: ui_kit.blocks_editor.Editor = .{ .open_caption = "Padrão" },
    /// verdadeiro depois de um Salvar que mudou o problema (quem usa refaz os resumos)
    saved: bool = false,
    /// o que o avião de partida tem ("asa", "controle"...), para os avisos de requisito
    tags: [4][]const u8 = undefined,

    /// verdadeiro enquanto o editor está aberto
    pub fn active(flow_editor: *const FlowEditor) bool {
        return flow_editor.editor.active();
    }

    /// abre o editor com o fluxo do problema
    pub fn open(flow_editor: *FlowEditor, problem: *const problem_mod.Problem, base: ?std.json.Value) void {
        var graph = flow_blocks.fromProblem(std.heap.page_allocator, problem) catch return;
        flow_editor.editor.begin(std.heap.page_allocator, &flow_blocks.library, "", "Configuração: o fluxo da otimização") catch {
            graph.deinit();
            return;
        };
        flow_editor.editor.graph.?.deinit();
        flow_editor.editor.graph = graph;
        flow_editor.editor.markSaved();
        flow_editor.editor.paths = &flow_blocks.input_keys;
        flow_editor.editor.path_labels = &flow_blocks.input_labels;
        // o que o avião de partida tem: monta uma vez, guarda só os nomes
        flow_editor.editor.context = &.{};
        if (base) |root| if (evaluate.assemble(flow_editor.items, std.heap.page_allocator, ui_kit.system.io(), root, &.{})) |designed_const| {
            var designed = designed_const;
            defer designed.deinit();
            if (designed.plane) |plane| flow_editor.editor.context = flow_blocks.planeTags(plane.plane, &flow_editor.tags);
        } else |_| {};
    }

    /// fecha o editor
    pub fn close(flow_editor: *FlowEditor) void {
        flow_editor.editor.end();
    }

    /// escreve o fluxo no problema; falso (com a frase no editor) se o fluxo não fecha
    pub fn save(flow_editor: *FlowEditor, memory: std.mem.Allocator, problem: *problem_mod.Problem) bool {
        const graph = &(flow_editor.editor.graph orelse return false);
        const fault = flow_blocks.toProblem(memory, graph, problem) catch |failure| {
            _ = std.fmt.bufPrintZ(&flow_editor.editor.message, "Não deu para escrever o fluxo ({s}).", .{@errorName(failure)}) catch {};
            return false;
        };
        if (fault) |found| {
            var buffer: [200]u8 = undefined;
            switch (found) { // o bloco do problema fica marcado
                .unconnected, .mismatch, .unknown_input, .no_variable, .split => |node| flow_editor.editor.selected = node,
                .missing_in => |where| flow_editor.editor.selected = where.search,
                else => {},
            }
            _ = std.fmt.bufPrintZ(&flow_editor.editor.message, "{s}", .{found.describe(graph, &buffer)}) catch {};
            return false;
        }
        flow_editor.editor.markSaved();
        flow_editor.saved = true;
        _ = std.fmt.bufPrintZ(&flow_editor.editor.message, "O problema agora roda este fluxo (grave o problema para guardar no arquivo).", .{}) catch {};
        return true;
    }

    /// o fluxo de sempre no lugar do diagrama (as variáveis livres de agora; conta como mudança)
    fn restoreDefault(flow_editor: *FlowEditor, memory: std.mem.Allocator, problem: *const problem_mod.Problem) void {
        var plain = problem.*;
        plain.params = .null;
        plain.solver = .null;
        plain.scoring = problem.scoring;
        // as variáveis ligadas agora no diagrama (não as do problema gravado)
        if (flow_editor.editor.graph) |*graph| {
            const variables = memory.alloc(problem_mod.Variable, graph.nodes.items.len) catch return;
            var count: usize = 0;
            for (graph.nodes.items, 0..) |node, index| {
                if (!std.mem.eql(u8, graph.library.kinds[node.kind].id, "variavel")) continue;
                const key = graph.getParam(@intCast(index), "entrada") orelse continue;
                variables[count] = .{
                    .key = memory.dupe(u8, key) catch continue,
                    .lower = std.fmt.parseFloat(f64, graph.getParam(@intCast(index), "minimo") orelse "0") catch 0,
                    .upper = std.fmt.parseFloat(f64, graph.getParam(@intCast(index), "maximo") orelse "1") catch 1,
                    .free = true,
                };
                count += 1;
            }
            plain.variables = variables[0..count];
        }
        const fresh = flow_blocks.fromProblem(std.heap.page_allocator, &plain) catch return;
        if (flow_editor.editor.graph) |*graph| graph.deinit();
        flow_editor.editor.graph = fresh;
        flow_editor.editor.selected = null;
        flow_editor.editor.fit_pending = true;
        flow_editor.editor.dirty = true;
        _ = std.fmt.bufPrintZ(&flow_editor.editor.message, "O fluxo padrão: todas as etapas, com os valores de sempre. Salvar para usar.", .{}) catch {};
    }

    /// desenha o editor por cima de `whole`; `memory` é a do problema (Salvar escreve nele)
    pub fn draw(flow_editor: *FlowEditor, ui: *widgets.Ui, whole: rl.Rectangle, memory: std.mem.Allocator, problem: *problem_mod.Problem) void {
        if (!flow_editor.active()) return;
        const action = flow_editor.editor.draw(ui, whole) orelse return;
        switch (action) {
            .open => flow_editor.restoreDefault(memory, problem),
            .save => _ = flow_editor.save(memory, problem),
            .save_and_close => if (flow_editor.save(memory, problem)) flow_editor.close(),
            .cancel, .close => flow_editor.close(),
        }
        ui.click_taken = true;
        ui.wheel = 0;
    }
};
