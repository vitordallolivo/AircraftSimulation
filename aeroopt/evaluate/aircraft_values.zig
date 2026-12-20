//! Qualquer número do avião montado, pelo caminho (`stall_speed`, `plane.surfaces.wing.span`...). A busca é a do
//! núcleo (`core.paths`), que anda pelos structs na compilação; aqui só se diz qual é a raiz.
const std = @import("std");
const design = @import("design");
const core = @import("aerosim");

/// o avião montado: a raiz dos caminhos
pub const Root = design.power.Assembled;
const catalog = core.paths.Catalog(Root);

/// um número do avião, com o caminho
pub const Entry = core.paths.Entry;
/// o número no caminho `path` dentro do avião montado (null: o caminho não existe neste avião)
pub const lookup = catalog.lookup;
/// verdadeiro se o caminho pode existir
pub const valid = catalog.valid;
/// todos os números do avião montado
pub const list = catalog.list;

test "os caminhos do avião de exemplo: campos, listas pelo papel e pelo índice, vetores" {
    const evaluate = @import("evaluate.zig");
    const io = std.testing.io;
    var project = design.store.open(std.heap.page_allocator, io, "../data/sprint/projeto_s1223.json") catch return error.SkipZigTest;
    defer project.deinit();
    const values = [_]evaluate.Assignment{ .{ .key = "wing.span", .value = .{ .float = 2.0 } }, .{ .key = "wing.area", .value = .{ .float = 0.6 } } };
    var designed = try evaluate.assemble(&@import("aircraft_model").catalog.builtin, std.heap.page_allocator, io, project.root, &values);
    defer designed.deinit();
    const plane = designed.plane orelse return error.SkipZigTest;
    try std.testing.expectEqual(plane.stall_speed, lookup(plane, "stall_speed").?);
    try std.testing.expectEqual(plane.runway_mtow, lookup(plane, "runway_mtow").?);
    // a asa pelo papel e pelo índice dá a mesma coisa
    const by_role = lookup(plane, "plane.surfaces.wing.x").?;
    try std.testing.expectEqual(plane.plane.surfaces[0].x, lookup(plane, "plane.surfaces.0.x").?);
    try std.testing.expectEqual(by_role, plane.plane.surfaces[0].x);
    try std.testing.expectApproxEqAbs(@as(f64, 2.0), lookup(plane, "built.wing.span") orelse lookup(plane, "built.shape.span").?, 1e-6);
    try std.testing.expect(lookup(plane, "plane.fuselage.nada") == null);
    try std.testing.expect(valid("plane.surfaces.qualquer.x"));
    try std.testing.expect(!valid("plane.surfaces.qualquer.nada"));
    try std.testing.expect(!valid("plane.name"));
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const all = try list(arena.allocator(), plane);
    try std.testing.expect(all.len > 200);
    // cada caminho listado volta o mesmo número
    for (all) |entry| {
        const back = lookup(plane, entry.path) orelse return error.TestUnexpectedResult;
        try std.testing.expect(back == entry.value or (std.math.isNan(back) and std.math.isNan(entry.value)));
    }
}
