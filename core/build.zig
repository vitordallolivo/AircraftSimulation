//! Núcleo de simulação (camada "Sim").
//!
//!   zig build --release=fast       -> zig-out/lib/libaerosim.so (C ABI, usada pelo Python)
//!   zig build test                 -> todos os testes (src/tests.zig)
//!   zig build test -Dgrupo=math    -> só um grupo: math, physics, control, sim, sizing, optim, geometry, structures, room
//!   zig build test -Dfiltro=trim   -> só os testes cujo nome contém o texto (junta com -Dgrupo)
//!   zig build test -Darquivo=loads/vn.zig      -> só os testes desse arquivo (compila só ele e o que ele importa)
//!   zig build test -Dgraficos=graficos         -> os testes que desenham gravam os SVG nessa pasta
//!   zig build test -Dfuzz=N -Dseed=S -> fuzzing mais longo das interfaces (padrão 2000 entradas por teste)
//!   zig build -Dfast_math=false    -> troca LUT/polinômios por std.math (referência)
//!   zig build -Dopt=peak,cse       -> otimizações em avaliação (ver core/OTIMIZACOES.md)
//!   zig build docs                 -> zig-out/docs: a documentação do Zig gerada dos `///` (abrir por um servidor)
const std = @import("std");

/// o `build_info` dos programas (versão, tag e `fontes_sha256`), a mesma conta para todos
pub const build_info = @import("build_info.zig");

/// as otimizações de `-Dopt`: o enum (nome = bit) fica em `src/opt.zig`, o mesmo que o código consulta
const Opt = @import("src/opt.zig").Opt;
/// "noinline, floatmode, ..." (os nomes do enum, para a ajuda e a mensagem de erro)
const opt_list = blk: {
    var s: []const u8 = "";
    for (@typeInfo(Opt).@"enum".fields, 0..) |f, i| s = s ++ (if (i == 0) "" else ", ") ++ f.name;
    break :blk s;
};

/// "peak,cse" -> 24; "24" -> 24; nome desconhecido para o build com a lista
fn optBits(text: []const u8) u8 {
    if (std.fmt.parseInt(u8, text, 10)) |n| return n else |_| {}
    var bits: u8 = 0;
    var it = std.mem.tokenizeAny(u8, text, ", +");
    while (it.next()) |name| {
        const o = std.meta.stringToEnum(Opt, name) orelse
            std.debug.panic("-Dopt: '{s}' não existe; use {s} (ou a soma dos bits)", .{ name, opt_list });
        bits |= o.bit();
    }
    return bits;
}

/// os grupos de `-Dgrupo` (cada um é um bloco `test` em src/tests.zig)
const test_groups = .{ "tudo", "math", "physics", "control", "sim", "sizing", "optim", "geometry", "structures", "room" };
const test_group_list = "tudo, math, physics, control, sim, sizing, optim, geometry, structures, room";

/// verdadeiro se `name` é um dos `test_groups`
fn isTestGroup(name: []const u8) bool {
    inline for (test_groups) |group| if (std.mem.eql(u8, name, group)) return true;
    return false;
}

pub fn build(b: *std.Build) void {
    // x86: padrão x86-64-v3 (AVX2 + FMA). Com AVX-512 (`-Dcpu=native` em Xeon) o LLVM gera
    // código mais lento para as LUTs (medido: 987 ns -> 1478 ns por avaliação da dinâmica).
    const host = b.graph.host.result;
    const target = b.standardTargetOptions(.{ .default_target = if (host.cpu.arch == .x86_64)
        .{ .cpu_model = .{ .explicit = &std.Target.x86.cpu.x86_64_v3 } }
    else
        .{} });
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .ReleaseFast });
    const fast_math = b.option(bool, "fast_math", "LUT e aproximações polinomiais (padrão: true)") orelse true;
    const strip = b.option(bool, "strip", "remove símbolos (padrão: sim fora do Debug)") orelse (optimize != .Debug);

    const opts = b.addOptions();
    opts.addOption(bool, "fast_math", fast_math);
    // otimizações em avaliação (0 = o núcleo de sempre). Por nome ou por número (a soma dos bits):
    //   -Dopt=peak,cse   ou   -Dopt=24          (tabela e resultados: core/OTIMIZACOES.md)
    opts.addOption(u8, "opt", optBits(b.option([]const u8, "opt", "otimizações em avaliação: nomes separados por " ++
        "vírgula (" ++ opt_list ++ ") ou a soma dos bits (padrão: nenhuma)") orelse "0"));
    opts.addOption(usize, "fuzz_iterations", b.option(usize, "fuzz", "entradas aleatórias por teste de fuzzing (padrão 2000)") orelse 2000);
    opts.addOption(u64, "fuzz_seed", b.option(u64, "seed", "semente do fuzzing (padrão 1)") orelse 1);

    const mod = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = false,
        .strip = strip,
    });
    mod.addOptions("build_options", opts);

    // no navegador (`-Dtarget=wasm32-emscripten`) sai uma biblioteca estática com código relocável, que o emcc pode
    // ligar como side module
    const in_browser = target.result.os.tag == .emscripten;
    if (in_browser) mod.pic = true;
    const lib = b.addLibrary(.{ .linkage = if (in_browser) .static else .dynamic, .name = "aerosim", .root_module = mod });

    // o mesmo núcleo como módulo Zig (`@import("aerosim")`): usado pelo aerodrive
    const zmod = b.addModule("aerosim", .{ .root_source_file = b.path("src/lib.zig"), .target = target, .optimize = optimize });
    const options_module = opts.createModule(); // um módulo só das opções, para o núcleo e as capacidades
    zmod.addImport("build_options", options_module);
    // a capacidade "aircraft" (`@import("aircraft")`): o formato do avião, o modelo derivado e o tradutor para os
    // `Params` do núcleo; aerosim, aeroopt e AeroDrive leem o avião só por ela
    const aircraft_mod = b.addModule("aircraft", .{
        .root_source_file = b.path("src/aircraft/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "aerosim", .module = zmod }},
    });
    aircraft_mod.addImport("build_options", options_module);
    // -Dgraficos=<pasta> também para os testes do avião (os desenhos dos arranjos da fuselagem)
    const plot_dir = b.option([]const u8, "graficos", "pasta onde os testes gravam os gráficos em SVG (padrão: nenhum gráfico)") orelse "";
    const aircraft_test_options = b.addOptions();
    aircraft_test_options.addOption([]const u8, "plot_dir", plot_dir);
    aircraft_mod.addOptions("test_options", aircraft_test_options);

    // ---- as capacidades acima do avião, que os programas só ligam (nenhum programa importa outro):
    //   contract  o contrato de uma análise (o que a tela pede e o que a análise recebe)
    //   analysis  o registro das análises e cada uma delas, mais a decolagem otimizada
    //   document  os formatos de arquivo do avião e do catálogo (.cfg, .xlsx, o mapa de células)
    //   design    o projeto da sprint e as etapas do Dimensionamento
    //   platform  as pastas do usuário
    const contract_mod = b.addModule("contract", .{
        .root_source_file = b.path("src/analysis/contract.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{ .{ .name = "aerosim", .module = zmod }, .{ .name = "aircraft_model", .module = aircraft_mod } },
    });
    // os testes lentos das análises (o MTOW da Missão, minutos) só rodam com -Dlento
    const analysis_test_options = b.addOptions();
    analysis_test_options.addOption(bool, "slow", b.option(bool, "lento", "roda também os testes lentos das análises") orelse false);
    const analysis_mod = b.addModule("analysis", .{
        .root_source_file = b.path("src/analysis/manager.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "aerosim", .module = zmod },
            .{ .name = "aircraft_model", .module = aircraft_mod },
            .{ .name = "contract", .module = contract_mod },
        },
    });
    analysis_mod.addOptions("test_options", analysis_test_options);
    const document_mod = b.addModule("document", .{
        .root_source_file = b.path("src/document/sources.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{ .{ .name = "aerosim", .module = zmod }, .{ .name = "aircraft_model", .module = aircraft_mod } },
    });
    const design_mod = b.addModule("design", .{
        .root_source_file = b.path("src/design/dims.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "aerosim", .module = zmod },
            .{ .name = "aircraft_model", .module = aircraft_mod },
            .{ .name = "analysis", .module = analysis_mod },
            .{ .name = "contract", .module = contract_mod },
            .{ .name = "document", .module = document_mod },
        },
    });
    _ = b.addModule("platform", .{ .root_source_file = b.path("src/platform/root.zig"), .target = target, .optimize = optimize });
    // a capacidade "organizer": as peças do avião arrumadas (a caixa de transporte)
    _ = b.addModule("organizer", .{
        .root_source_file = b.path("src/organizer/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{ .{ .name = "aerosim", .module = zmod }, .{ .name = "aircraft_model", .module = aircraft_mod } },
    });
    b.installArtifact(lib);

    // documentação (o autodoc do Zig): src/aerosim.zig reexporta todas as pastas (o autodoc toma como raiz o arquivo com o nome do módulo)
    const docs_mod = b.createModule(.{ .root_source_file = b.path("src/aerosim.zig"), .target = target, .optimize = .Debug });
    docs_mod.addOptions("build_options", opts);
    const docs_obj = b.addObject(.{ .name = "aerosim", .root_module = docs_mod });
    const install_docs = b.addInstallDirectory(.{ .source_dir = docs_obj.getEmittedDocs(), .install_dir = .prefix, .install_subdir = "docs" });
    b.step("docs", "Gera a documentação HTML em zig-out/docs (servir com `python -m http.server`)").dependOn(&install_docs.step);

    // bancada das técnicas de otimização: em release e com símbolos, para o objdump achar as funções
    const bench_module = b.createModule(.{
        .root_source_file = b.path("src/tecnicas.zig"),
        .target = target,
        .optimize = if (optimize == .Debug) .ReleaseFast else optimize, // medir em Debug não diz nada
        .strip = false,
    });
    bench_module.addOptions("build_options", opts);
    const bench_exe = b.addExecutable(.{ .name = "tecnicas", .root_module = bench_module });
    const bench_run = b.addRunArtifact(bench_exe);
    if (b.args) |args| bench_run.addArgs(args);
    const bench_step = b.step("tecnicas", "Mede uma técnica de otimização: zig build tecnicas -- <técnica> <variante> [rodadas]");
    bench_step.dependOn(&b.addInstallArtifact(bench_exe, .{}).step);
    bench_step.dependOn(&bench_run.step);

    // o exemplo do README de uma pasta (src/<pasta>/exemplo.zig), um programa curto que usa o núcleo como módulo
    if (b.option([]const u8, "exemplo", "a pasta do exemplo do README: math, physics, sim, loads, analysis, analysis/contrato, design, document...")) |folder| {
        const example = b.addExecutable(.{ .name = "exemplo", .root_module = b.createModule(.{
            .root_source_file = b.path(b.fmt("src/{s}/exemplo.zig", .{folder})),
            .target = target,
            .optimize = .ReleaseSafe,
            .imports = &.{
                .{ .name = "aerosim", .module = zmod },
                .{ .name = "aircraft_model", .module = aircraft_mod },
                .{ .name = "contract", .module = contract_mod },
                .{ .name = "analysis", .module = analysis_mod },
                .{ .name = "document", .module = document_mod },
                .{ .name = "design", .module = design_mod },
            },
        }) });
        const example_run = b.addRunArtifact(example);
        example_run.setCwd(b.path("."));
        if (b.args) |args| example_run.addArgs(args); // `-- mestre`, por exemplo
        b.step("exemplo", "Roda o exemplo do README de uma pasta (-Dexemplo=sim)").dependOn(&example_run.step);
    } else b.step("exemplo", "Roda o exemplo do README de uma pasta (-Dexemplo=sim)").dependOn(&b.addFail("falta -Dexemplo=<pasta> (math, physics, sim, loads...)").step);

    // testes: um binário só (src/tests.zig); o grupo e o filtro vêm do CLI
    const test_group = b.option([]const u8, "grupo", "grupo de testes: " ++ test_group_list ++ " (padrão: tudo)") orelse "tudo";
    if (!isTestGroup(test_group)) std.debug.panic("-Dgrupo: '{s}' não existe; use {s}", .{ test_group, test_group_list });
    const test_filter = b.option([]const u8, "filtro", "só os testes cujo nome contém este texto");
    const test_opts = b.addOptions();
    test_opts.addOption([]const u8, "test_group", test_group);
    // -Dgraficos=<pasta>: os testes que desenham (`util/plot.zig`, `fromTest`) gravam os SVG ali
    test_opts.addOption([]const u8, "plot_dir", plot_dir);
    // -Darquivo=loads/vn.zig: compila e roda só os testes desse arquivo. O Zig não deixa um módulo importar acima da
    // pasta dele, então a raiz é uma cópia de src/ com um arquivo que importa o pedido
    const test_file = b.option([]const u8, "arquivo", "só os testes deste arquivo, relativo a src/ (ex.: loads/vn.zig)");
    const test_root = if (test_file) |file| blk: {
        const files = b.addWriteFiles();
        _ = files.addCopyDirectory(b.path("src"), "src", .{});
        break :blk files.add("teste_arquivo.zig", b.fmt("test {{\n    _ = @import(\"src/{s}\");\n}}\n", .{file}));
    } else b.path("src/tests.zig");
    const test_module = b.createModule(.{
        .root_source_file = test_root,
        .target = target,
        .optimize = .Debug,
    });
    test_module.addOptions("build_options", opts);
    test_module.addOptions("test_options", test_opts);
    const tests = b.addTest(.{
        .root_module = test_module,
        .name = "test",
        .filters = if (test_filter) |text| b.dupeStrings(&.{text}) else &.{},
    });
    b.step("test", "Roda os testes do núcleo (-Dgrupo=..., -Dfiltro=...)").dependOn(&b.addRunArtifact(tests).step);
}
