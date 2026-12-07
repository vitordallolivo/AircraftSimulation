//! Os testes sem janela da interface do aeroopt: a rodada, o problema (`.opt.json`), o catálogo das
//! entradas e os resumos da esquerda.
test {
    _ = @import("problem/problem.zig");
    _ = @import("problem/toml.zig");
    _ = @import("problem/inputs.zig");
    _ = @import("problem/summary.zig");
    _ = @import("problem/project_link.zig");
    _ = @import("evaluate/evaluate.zig");
    _ = @import("run/run.zig");
    _ = @import("run/context.zig");
    _ = @import("gui/room_work.zig");
    _ = @import("scoring/scoring.zig");
    _ = @import("run/sensitivity.zig");
    _ = @import("run/outputs.zig");
    _ = @import("evaluate/aircraft_values.zig");
    _ = @import("evaluate/catalog.zig");
    _ = @import("scoring/score_blocks.zig");
    _ = @import("flow/flow_blocks.zig");
    _ = @import("problem/variables_io.zig");
    _ = @import("evaluate/geometry_check.zig");
}
