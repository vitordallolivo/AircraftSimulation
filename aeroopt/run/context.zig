//! O contexto de uma rodada para quem ajuda numa sala: tudo o que outro computador precisa para avaliar os mesmos
//! aviões que esta máquina avaliaria, sem depender dos arquivos dele. Vai uma vez, quando ele entra ou quando a
//! rodada começa:
//!
//!   o problema (o texto do .opt.json)  ·  o projeto de partida (o JSON)  ·  as opções de cada gene de lista (a mesma
//!   ordem: o gene é o índice)  ·  os textos das pontuações que a rodada usa
//!
//! Quem ajuda monta a própria `Run` com isso (`prepareHelper`) e avalia cada pedido com `run.evaluateJob`.
const std = @import("std");
const run_mod = @import("run.zig");
const problem_mod = @import("../problem/problem.zig");
const scoring_mod = @import("../scoring/scoring.zig");

const Value = std.json.Value;

/// as opções de um gene de lista
pub const List = struct { key: []const u8, options: []const []const u8 };

/// o contexto já lido
pub const Context = struct {
    problem: []const u8,
    project: []const u8,
    lists: []const List,
    scorings: []const scoring_mod.Provided,
};

pub const ReadError = error{ Truncated, OutOfMemory };

/// monta o contexto da rodada preparada `run` (o problema e o projeto como texto)
pub fn write(memory: std.mem.Allocator, io: std.Io, run: *const run_mod.Run, problem: *const problem_mod.Problem, project_root: Value) error{OutOfMemory}![]u8 {
    var out: std.ArrayList(u8) = .empty;
    const problem_text = try problem_mod.write(memory, problem);
    const project_text = try std.json.Stringify.valueAlloc(memory, project_root, .{});
    try text32(memory, &out, problem_text);
    try text32(memory, &out, project_text);
    var list_count: u16 = 0;
    for (run.genes[0..run.gene_count]) |gene| list_count += @intFromBool(gene.kind == .list);
    try int(memory, &out, u16, list_count);
    for (run.genes[0..run.gene_count]) |gene| if (gene.kind == .list) {
        try text32(memory, &out, gene.key);
        try int(memory, &out, u16, @intCast(gene.options.len));
        for (gene.options) |option| try text32(memory, &out, option);
    };
    // as pontuações: a do problema, a de cada busca do pipeline e a de cada parte
    var specs: std.ArrayList([]const u8) = .empty;
    try specs.append(memory, problem.scoring);
    for ([_][]const u8{ "fases", "partes" }) |name| if (problem.param(name)) |listed| if (listed == .array) for (listed.array.items) |item| {
        if (item != .object) continue;
        const spec = item.object.get("pontuação") orelse continue;
        if (spec == .string) try specs.append(memory, spec.string);
    };
    var found: std.ArrayList(scoring_mod.Provided) = .empty;
    for (specs.items) |spec| {
        const text = try scoring_mod.sourceText(memory, io, spec) orelse continue;
        try found.append(memory, .{ .name = spec, .text = text });
    }
    try int(memory, &out, u16, @intCast(found.items.len));
    for (found.items) |item| {
        try text32(memory, &out, item.name);
        try text32(memory, &out, item.text);
    }
    return out.toOwnedSlice(memory);
}

/// lê o contexto (os textos apontam para `bytes`, que tem de durar)
pub fn read(memory: std.mem.Allocator, bytes: []const u8) ReadError!Context {
    var reader: Reader = .{ .bytes = bytes };
    const problem = try reader.text();
    const project = try reader.text();
    const lists = try memory.alloc(List, try reader.int(u16));
    for (lists) |*list| {
        list.key = try reader.text();
        const options = try memory.alloc([]const u8, try reader.int(u16));
        for (options) |*option| option.* = try reader.text();
        list.options = options;
    }
    const scorings = try memory.alloc(scoring_mod.Provided, try reader.int(u16));
    for (scorings) |*item| item.* = .{ .name = try reader.text(), .text = try reader.text() };
    return .{ .problem = problem, .project = project, .lists = lists, .scorings = scorings };
}

pub const PrepareError = run_mod.PrepareError || ReadError || error{BadContext};

/// (quem ajuda) prepara `run` com o contexto que chegou; `memory` guarda o problema e o projeto lidos (tem de durar
/// enquanto a rodada for usada)
pub fn prepareHelper(run: *run_mod.Run, io: std.Io, memory: std.mem.Allocator, bytes: []const u8) PrepareError!void {
    const context = try read(memory, bytes);
    scoring_mod.provided = context.scorings;
    const problem = problem_mod.parse(memory, context.problem) catch return error.BadContext;
    const project = std.json.parseFromSliceLeaky(Value, memory, context.project, .{}) catch return error.BadContext;
    const Lists = struct {
        lists: []const List,
        pub fn optionsOf(lists: @This(), _: std.mem.Allocator, key: []const u8) ![]const []const u8 {
            for (lists.lists) |list| if (std.mem.eql(u8, list.key, key)) return list.options;
            return &.{};
        }
    };
    try run_mod.prepare(run, io, &problem, project, Lists{ .lists = context.lists });
    // a primeira busca como o mestre começa (`execute` faz o mesmo)
    run.phases[0].scoring = run.scoring;
    run.phases[0].penalty = run.penalty;
    run_mod.usePhase(run, 0);
}

fn int(memory: std.mem.Allocator, out: *std.ArrayList(u8), comptime T: type, value: T) error{OutOfMemory}!void {
    var buffer: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, &buffer, value, .little);
    try out.appendSlice(memory, &buffer);
}

fn text32(memory: std.mem.Allocator, out: *std.ArrayList(u8), data: []const u8) error{OutOfMemory}!void {
    try int(memory, out, u32, @intCast(data.len));
    try out.appendSlice(memory, data);
}

const Reader = struct {
    bytes: []const u8,
    position: usize = 0,

    fn int(reader: *Reader, comptime T: type) error{Truncated}!T {
        const size = @sizeOf(T);
        if (reader.position + size > reader.bytes.len) return error.Truncated;
        const value = std.mem.readInt(T, reader.bytes[reader.position..][0..size], .little);
        reader.position += size;
        return value;
    }

    fn text(reader: *Reader) error{Truncated}![]const u8 {
        const length = try reader.int(u32);
        if (reader.position + length > reader.bytes.len) return error.Truncated;
        const data = reader.bytes[reader.position..][0..length];
        reader.position += length;
        return data;
    }
};

test "quem ajuda, com o contexto, dá o mesmo resultado que a máquina do mestre" {
    const io = std.testing.io;
    const design = @import("design");
    var project = design.store.open(std.heap.page_allocator, io, "../data/sprint/projeto_s1223.json") catch return error.SkipZigTest;
    defer project.deinit();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    var variables = [_]problem_mod.Variable{
        .{ .key = "wing.span", .lower = 1.8, .upper = 2.4, .free = true },
        .{ .key = "wing.taper", .lower = 0.5, .upper = 0.9, .free = true },
    };
    const params = try std.json.parseFromSliceLeaky(Value, memory,
        \\{"etapas":{"voa":"desligada","superfícies":"desligada","decolagem":"pista"}}
    , .{});
    const problem: problem_mod.Problem = .{ .variables = &variables, .params = params, .scoring = "sae_br_2026_micro" };
    const NoLists = struct {
        pub fn optionsOf(_: @This(), _: std.mem.Allocator, _: []const u8) ![]const []const u8 {
            return &.{};
        }
    };
    const host = try std.testing.allocator.create(run_mod.Run);
    defer std.testing.allocator.destroy(host);
    host.* = .{};
    defer host.arena.deinit();
    try run_mod.prepare(host, io, &problem, project.root, NoLists{});
    host.phases[0].scoring = host.scoring;
    host.phases[0].penalty = host.penalty;
    run_mod.usePhase(host, 0);
    host.values[0][0] = 2.1;
    host.values[0][1] = 0.7;
    host.phase_of[0] = 0;
    var job_buffer: [run_mod.max_message]u8 = undefined;
    const job = run_mod.encodeJob(host, 0, &job_buffer);
    run_mod.evaluateFresh(host, io, 0);

    const bytes = try write(memory, io, host, &problem, project.root);
    const helper = try std.testing.allocator.create(run_mod.Run);
    defer std.testing.allocator.destroy(helper);
    helper.* = .{};
    defer helper.arena.deinit();
    defer scoring_mod.provided = &.{};
    try prepareHelper(helper, io, memory, bytes);
    var result_buffer: [run_mod.max_message]u8 = undefined;
    _ = run_mod.evaluateJob(helper, io, 0, job, &result_buffer) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(host.mtow[0], helper.mtow[0]);
    try std.testing.expectEqual(host.nota[0], helper.nota[0]);
    try std.testing.expectEqual(host.ok[0], helper.ok[0]);
    try std.testing.expectEqualStrings(host.why[0][0..host.why_len[0]], helper.why[0][0..helper.why_len[0]]);
}
