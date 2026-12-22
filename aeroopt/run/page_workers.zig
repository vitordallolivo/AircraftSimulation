//! Os trabalhadores da página: no navegador não há threads e uma conta longa prende a tela, então os aviões são
//! avaliados em Web Workers. Cada um é outra cópia do programa (o mesmo aeroopt.wasm, sem janela), criada pelo
//! JavaScript da página (`Module.oficina*`, em `gui/web/shell.html`).
//!
//! O caminho é o mesmo da sala de cálculo: cada trabalhador recebe o contexto da rodada (`context.write`), monta a
//! própria `Run` e responde a pedidos (`run.encodeJob` → `run.evaluateJob`). A página só manda e recolhe bytes a cada
//! quadro, pela interface `run.Remote`; a busca anda em `run.Paced`.
const std = @import("std");
const builtin = @import("builtin");
const run_mod = @import("run.zig");
const context = @import("context.zig");
const sensitivity = @import("sensitivity.zig");

/// verdadeiro na página; fora dela nada daqui é usado
pub const in_page = builtin.os.tag == .emscripten;

const script_length = 160;

/// os trabalhadores vistos pela página
pub const Workers = struct {
    /// cria os trabalhadores (um por núcleo, menos o da tela) e manda o contexto da rodada para cada um
    pub fn start(_: *Workers, bytes: []const u8) void {
        _ = call("Module.oficinaStart({d},{d})", .{ @intFromPtr(bytes.ptr), bytes.len });
    }

    /// acaba com os trabalhadores na hora, mesmo no meio de uma conta
    pub fn stop(_: *Workers) void {
        _ = call("Module.oficinaStop()", .{});
    }

    /// a interface que a rodada usa para mandar e receber aviões
    pub fn remote(workers: *Workers) run_mod.Remote {
        return .{ .context = workers, .vtable = &.{ .helping = helping, .send = send, .receive = receive, .lost = lost, .machines = machines } };
    }

    /// pede a sensibilidade a um trabalhador à parte (o pedido vem de `encodeSensitivity`)
    pub fn startSensitivity(_: *Workers, context_bytes: []const u8, request: []const u8) void {
        _ = call("Module.oficinaSensitivity({d},{d},{d},{d})", .{ @intFromPtr(context_bytes.ptr), context_bytes.len, @intFromPtr(request.ptr), request.len });
    }

    /// em que pé está a sensibilidade pedida; pronta, o resultado é copiado em `result`
    pub fn takeSensitivity(_: *Workers, result: *sensitivity.Result) enum { waiting, ready, failed } {
        const size = call("Module.oficinaTakeSensitivity({d},{d})", .{ @intFromPtr(result), @sizeOf(sensitivity.Result) });
        return if (size == @sizeOf(sensitivity.Result)) .ready else if (size == 0) .waiting else .failed;
    }

    /// desiste da sensibilidade pedida
    pub fn stopSensitivity(_: *Workers) void {
        _ = call("Module.oficinaStopSensitivity()", .{});
    }

    fn helping(_: *anyopaque) bool {
        return call("Module.oficinaCount()", .{}) > 0;
    }

    fn send(_: *anyopaque, job: u32, bytes: []const u8) bool {
        return call("Module.oficinaSend({d},{d},{d})", .{ job, @intFromPtr(bytes.ptr), bytes.len }) == 1;
    }

    fn receive(_: *anyopaque, job: *u32, bytes: []u8, length: *usize) bool {
        const size = call("Module.oficinaTake({d},{d},{d})", .{ @intFromPtr(job), @intFromPtr(bytes.ptr), bytes.len });
        if (size < 0) return false;
        length.* = @intCast(size);
        return true;
    }

    fn lost(_: *anyopaque, job: *u32) bool {
        const number = call("Module.oficinaLost()", .{});
        if (number < 0) return false;
        job.* = @intCast(number);
        return true;
    }

    fn machines(_: *anyopaque) usize {
        return 0; // as ilhas na rede são da sala, não daqui
    }
};

/// chama uma função da página que devolve um inteiro
fn call(comptime format: []const u8, args: anytype) i32 {
    if (comptime !in_page) return 0;
    var buffer: [script_length]u8 = undefined;
    const script = std.fmt.bufPrintZ(&buffer, format, args) catch return 0;
    return std.os.emscripten.emscripten_run_script_int(script.ptr);
}

/// o pedido de sensibilidade: os números, e de cada avião da rodada o que ela lê (os valores, a nota, o MTOW e se fecha)
const SensitivityHead = extern struct { index: u32, count: u32, genes: u32, phase: u32, settings: [@sizeOf(sensitivity.Settings)]u8 };
const Evaluated = extern struct { values: [run_mod.max_genes]f64, nota: f64, mtow: f64, ok: bool };

/// o pedido da sensibilidade do avião `index` (o que a rodada já avaliou vai junto: o modelo local usa os vizinhos)
pub fn encodeSensitivity(memory: std.mem.Allocator, run: *const run_mod.Run, index: usize, count: usize, settings: sensitivity.Settings) error{OutOfMemory}![]u8 {
    const bytes = try memory.alloc(u8, @sizeOf(SensitivityHead) + count * @sizeOf(Evaluated));
    const head: SensitivityHead = .{ .index = @intCast(index), .count = @intCast(count), .genes = @intCast(run.gene_count), .phase = run.current_phase, .settings = @bitCast(std.mem.toBytes(settings)) };
    @memcpy(bytes[0..@sizeOf(SensitivityHead)], std.mem.asBytes(&head));
    for (0..count) |i| {
        const row: Evaluated = .{ .values = run.values[i], .nota = run.nota[i], .mtow = run.mtow[i], .ok = run.ok[i] };
        @memcpy(bytes[@sizeOf(SensitivityHead) + i * @sizeOf(Evaluated) ..][0..@sizeOf(Evaluated)], std.mem.asBytes(&row));
    }
    return bytes;
}

/// o lado do trabalhador: a `Run` dele, montada com o contexto que a página mandou. O JavaScript do trabalhador põe os
/// bytes na memória do wasm e chama as três funções exportadas
const Worker = struct {
    var run: ?*run_mod.Run = null;
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    var out: [run_mod.max_message]u8 = undefined;
    var stop: std.atomic.Value(bool) = .init(false);
    var result: sensitivity.Result = .{};
    var io: std.Io = undefined;

    /// monta a rodada; 1 se deu
    fn prepare(pointer: [*]const u8, length: usize) callconv(.c) i32 {
        io = @import("ui").system.io();
        const fresh = std.heap.page_allocator.create(run_mod.Run) catch return 0;
        fresh.* = .{};
        const bytes = arena.allocator().dupe(u8, pointer[0..length]) catch return 0;
        context.prepareHelper(fresh, io, arena.allocator(), bytes) catch return 0;
        run = fresh;
        return 1;
    }

    /// avalia um avião; devolve quantos bytes o resultado tem (em `aeroopt_worker_out`), ou 0
    fn evaluate(pointer: [*]const u8, length: usize) callconv(.c) i32 {
        const prepared = run orelse return 0;
        const job = pointer[0..length];
        if (run_mod.phaseOfJob(job)) |phase| if (phase != prepared.current_phase and phase < prepared.phase_count) run_mod.usePhase(prepared, phase);
        const answer = run_mod.evaluateJob(prepared, io, 0, job, &out) orelse return 0;
        return @intCast(answer.len);
    }

    /// roda a sensibilidade; devolve onde está o resultado (`sensitivity.Result`), ou nulo
    fn sensitivityOf(pointer: [*]const u8, length: usize) callconv(.c) ?*sensitivity.Result {
        const prepared = run orelse return null;
        const bytes = pointer[0..length];
        if (bytes.len < @sizeOf(SensitivityHead)) return null;
        const head = std.mem.bytesToValue(SensitivityHead, bytes[0..@sizeOf(SensitivityHead)]);
        if (head.count > run_mod.max_evaluations or head.genes != prepared.gene_count or head.phase >= prepared.phase_count) return null;
        if (bytes.len != @sizeOf(SensitivityHead) + head.count * @sizeOf(Evaluated)) return null;
        run_mod.usePhase(prepared, head.phase);
        for (0..head.count) |i| {
            const row = std.mem.bytesToValue(Evaluated, bytes[@sizeOf(SensitivityHead) + i * @sizeOf(Evaluated) ..][0..@sizeOf(Evaluated)]);
            prepared.values[i] = row.values;
            prepared.nota[i] = row.nota;
            prepared.mtow[i] = row.mtow;
            prepared.ok[i] = row.ok;
        }
        prepared.evaluated.store(head.count, .release);
        result = .{};
        sensitivity.compute(prepared, io, head.index, head.count, std.mem.bytesToValue(sensitivity.Settings, &head.settings), &stop, &result) catch return null;
        return &result;
    }

    fn outPointer() callconv(.c) [*]u8 {
        return &out;
    }
};

comptime {
    if (in_page) {
        @export(&Worker.prepare, .{ .name = "aeroopt_worker_prepare" });
        @export(&Worker.evaluate, .{ .name = "aeroopt_worker_evaluate" });
        @export(&Worker.sensitivityOf, .{ .name = "aeroopt_worker_sensitivity" });
        @export(&Worker.outPointer, .{ .name = "aeroopt_worker_out" });
    }
}
