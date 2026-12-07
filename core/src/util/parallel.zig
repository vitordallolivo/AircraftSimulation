//! Trabalho em paralelo nos alvos que têm threads, e o mesmo código em série onde não há (o navegador de hoje).
//!
//! Todo programa abre threads por aqui, nunca direto pelo `std.Thread.spawn`: onde o alvo é compilado sem threads
//! (`builtin.single_threaded`, como o build web atual), `spawn` devolve null sem nem compilar a thread, e quem chamou
//! faz a parte dela na thread de agora. As contas saem iguais; só não andam ao mesmo tempo.
//!
//! O navegador passa a ter threads quando o build web ligar as threads do WebAssembly (pthreads do emscripten:
//! `-pthread` no emcc, os recursos `atomics` e `bulk_memory` no alvo e sem `single_threaded`) e a página vier
//! isolada (cabeçalhos COOP e COEP, ou o `coi-serviceworker` no GitHub Pages). Nada muda em quem usa este arquivo.
const std = @import("std");
const builtin = @import("builtin");

/// o alvo tem threads (no app sim; no navegador, só com as threads do WebAssembly ligadas)
pub const available = !builtin.single_threaded;

/// abre uma thread com `function(args...)`; null onde não há threads ou o sistema recusou (quem chamou faz o trabalho)
pub fn spawn(comptime function: anytype, args: anytype) ?std.Thread {
    if (comptime !available) return null;
    return std.Thread.spawn(.{}, function, args) catch null;
}

/// quantas threads usar para `wanted` partes: 1 onde não há threads
pub fn workers(wanted: usize) usize {
    if (comptime !available) return 1;
    const cores = std.Thread.getCpuCount() catch 1;
    return @max(1, @min(wanted, cores));
}

/// Roda `work(context, i)` para i de 0 a `count` − 1, repartido entre até `threads` threads (cada uma pega o
/// próximo i livre). A thread de agora também trabalha; sem threads, faz tudo, na ordem.
pub fn forEach(count: usize, threads: usize, context: anytype, comptime work: fn (@TypeOf(context), usize) void) void {
    var next = std.atomic.Value(usize).init(0);
    const Worker = struct {
        fn run(owner: @TypeOf(context), cursor: *std.atomic.Value(usize), total: usize) void {
            while (true) {
                const index = cursor.fetchAdd(1, .monotonic);
                if (index >= total) return;
                work(owner, index);
            }
        }
    };
    var pool: [64]?std.Thread = @splat(null);
    const extra = @min(threads, pool.len, count) -| 1;
    for (pool[0..extra]) |*thread| thread.* = spawn(Worker.run, .{ context, &next, count });
    Worker.run(context, &next, count);
    for (pool[0..extra]) |thread| if (thread) |started| started.join();
}

test "forEach faz cada parte uma vez, com ou sem threads" {
    var done: [100]std.atomic.Value(u32) = undefined;
    for (&done) |*flag| flag.* = .init(0);
    const Context = struct {
        flags: *[100]std.atomic.Value(u32),
        fn mark(context: @This(), index: usize) void {
            _ = context.flags[index].fetchAdd(1, .monotonic);
        }
    };
    forEach(done.len, 4, Context{ .flags = &done }, Context.mark);
    for (done) |flag| try std.testing.expectEqual(@as(u32, 1), flag.load(.monotonic));
    try std.testing.expect(workers(8) >= 1);
}
