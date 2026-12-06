//! Os testes sem janela da interface do aeroopt: a rodada, o problema (`.opt.json`), o catálogo das
//! entradas e os resumos da esquerda.
test {
    _ = @import("problem.zig");
    _ = @import("inputs.zig");
    _ = @import("summary.zig");
    _ = @import("project_link.zig");
    _ = @import("evaluate.zig");
    _ = @import("run.zig");
    _ = @import("scoring.zig");
    _ = @import("sensitivity.zig");
    _ = @import("outputs.zig");
    _ = @import("aircraft_values.zig");
    _ = @import("score_blocks.zig");
    _ = @import("flow_blocks.zig");
}
