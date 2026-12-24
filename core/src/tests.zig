//! Todos os testes do núcleo, por grupo. `zig build test` roda tudo; `-Dgrupo=math` roda só um grupo e
//! `-Dfiltro=<texto>` só os testes cujo nome contém o texto (os dois juntos também valem).
const std = @import("std");
const test_options = @import("test_options");

/// verdadeiro se o grupo `name` foi pedido em `-Dgrupo` (ou se nenhum foi pedido)
fn wanted(comptime name: []const u8) bool {
    return comptime std.mem.eql(u8, test_options.test_group, "tudo") or std.mem.eql(u8, test_options.test_group, name);
}

// math: LUTs, polinômios e vetores
comptime {
    if (wanted("math")) {
        _ = @import("math/fmath_test.zig");
        _ = @import("math/vec.zig");
        _ = @import("math/rotation.zig");
        _ = @import("math/poly.zig");
        _ = @import("math/quadrature.zig");
        _ = @import("math/interpolation.zig");
    }
}

// physics: atmosfera, aerodinâmica, propulsão, trem, massas, terreno, modificadores, colisão, linha sustentadora, varredura das asas
comptime {
    if (wanted("physics")) {
        _ = @import("physics/atmosphere.zig");
        _ = @import("physics/aero.zig");
        _ = @import("physics/section.zig");
        _ = @import("physics/propulsion.zig");
        _ = @import("physics/gear.zig");
        _ = @import("physics/mass.zig");
        _ = @import("physics/terrain.zig");
        _ = @import("modifiers/mod.zig");
        _ = @import("methods.zig");
        _ = @import("numerics.zig");
        _ = @import("interface.zig");
        _ = @import("collision/collision.zig");
        _ = @import("loads/llt.zig");
        _ = @import("loads/sweep.zig");
        _ = @import("loads/trefftz.zig");
        _ = @import("loads/vlm.zig");
    }
}

// control: guiamento e ajuste dos ganhos do piloto automático
comptime {
    if (wanted("control")) {
        _ = @import("control/guidance.zig");
        _ = @import("control/autotune.zig");
    }
}

// sim: decolagem, checkpoint, trimagem, envelope, desempenho simples, esquema da ABI e benchmarks
comptime {
    if (wanted("sim")) {
        _ = @import("sim/tests.zig");
        _ = @import("sim/envelope.zig");
        _ = @import("sim/simple_perf.zig");
        _ = @import("sim/static.zig");
        _ = @import("sim/modes.zig");
        _ = @import("abi.zig");
        _ = @import("bench.zig");
    }
}

// sizing: estágios, tipos de aeronave, otimizadores, fuzzing das interfaces com tração mock
comptime {
    if (wanted("sizing")) {
        _ = @import("sizing/sizing.zig");
        _ = @import("sizing/constraints.zig");
        _ = @import("sizing/wing_line.zig");
    }
}

// optim: programa da pontuação do aeroopt, gerações, CMA-ES, evolução diferencial, modelo local, substituto RBF,
// métodos da sensibilidade, hipercubo latino, busca guiada pela falha e álgebra linear
comptime {
    if (wanted("optim")) {
        _ = @import("optim/expr.zig");
        _ = @import("optim/ga.zig");
        _ = @import("optim/cmaes.zig");
        _ = @import("optim/maximize.zig");
        _ = @import("optim/de.zig");
        _ = @import("optim/localfit.zig");
        _ = @import("optim/rbf.zig");
        _ = @import("optim/sensmethods.zig");
        _ = @import("optim/sampling.zig");
        _ = @import("optim/scalar.zig");
        _ = @import("optim/topology.zig");
        _ = @import("optim/guided.zig");
        _ = @import("math/linalg.zig");
    }
}

// structures: seção composta, flambagem e trem, e as cargas que dimensionam a estrutura (V-n, esforços,
// aeroelasticidade, flutter e estol por estação)
comptime {
    if (wanted("structures")) {
        _ = @import("structures/section.zig");
        _ = @import("util/plot.zig");
        _ = @import("util/xlsx.zig");
        _ = @import("util/xlsx_writer.zig");
        _ = @import("util/zip.zig");
        _ = @import("util/zon_json.zig");
        _ = @import("util/xflr5.zig");
        _ = @import("util/paths.zig");
        _ = @import("util/blocks.zig");
        _ = @import("util/parallel.zig");
        _ = @import("util/formula_reading.zig");
        _ = @import("structures/buckling.zig");
        _ = @import("structures/gear.zig");
        _ = @import("loads/vn.zig");
        _ = @import("loads/internal.zig");
        _ = @import("loads/aeroelastic.zig");
        _ = @import("loads/flutter.zig");
        _ = @import("loads/stall.zig");
        _ = @import("loads/cases.zig");
        _ = @import("loads/maneuver.zig");
        _ = @import("loads/ground.zig");
        _ = @import("structures/beam.zig");
        _ = @import("structures/failure.zig");
        _ = @import("structures/laminate.zig");
    }
}

// geometry: hélice × peças, massas fora, pedaços soltos, chão
comptime {
    if (wanted("geometry")) {
        _ = @import("geometry/geometry.zig");
    }
}

// room: a sala (pacote, mudanças, borda, sala com participantes na memória, rede local de verdade na máquina)
comptime {
    if (wanted("room")) {
        _ = @import("util/qr.zig");
        _ = @import("room/packet.zig");
        _ = @import("room/changes.zig");
        _ = @import("room/border.zig");
        _ = @import("room/memory.zig");
        _ = @import("room/lan.zig");
        _ = @import("room/session.zig");
        _ = @import("room/work.zig");
        _ = @import("room/web.zig");
        _ = @import("room/browser.zig");
    }
}

// fuselage: a fuselagem procedural, feita pelas distâncias do projeto
comptime {
    if (wanted("fuselage")) {
        _ = @import("fuselage/procedural.zig");
    }
}
