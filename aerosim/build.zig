//! Interface do aerosim em Zig (raylib e raygui), com o núcleo como módulo. O código Zig fica junto do Python, na
//! pasta da interface (`gui/`); as peças comuns das telas são a capacidade `gui` (na raiz do repositório), a mesma do aeroopt e da tela inicial. Da raiz do
//! repositório, `zig build aerosim` faz o mesmo que `zig build run` aqui.
//!
//!   zig build run                                abre o aerosim
//!   zig build run -- <avião.json>                abre um avião na Montagem
//!   zig build shot -- <saída.png> [LxA]          desenha a tela e salva uma imagem (sem interação)
//!   zig build test                               testes (sem janela); -Dlento inclui os lentos, -Dfiltro=<nome> e -Dmodulo=<nome> escolhem
//!   zig build -Dtarget=wasm32-emscripten         versão para o navegador em zig-out/web/ (aerosim.html, .js, .wasm, .data)
//!
//! O raylib vem pelo raylib-zig (build.zig.zon), compilado junto, como no AeroDrive.
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .ReleaseSafe });

    // ---- o núcleo de física (core/) como módulo Zig, sempre otimizado
    // `-Dlento` passa para o núcleo: os testes lentos das análises (o MTOW da Missão, minutos)
    const slow = b.option(bool, "lento", "roda também os testes lentos das análises") orelse false;
    // `-Dgraficos=<pasta>` passa para o núcleo: os testes do avião gravam os desenhos ali
    const plots = b.option([]const u8, "graficos", "pasta onde os testes do avião gravam os desenhos em SVG") orelse "";
    const core_package = b.dependency("aerosim", .{ .target = target, .release = true, .lento = slow, .graficos = plots });
    const core = core_package.module("aerosim");

    // ---- a capacidade "aircraft" do núcleo (o formato do avião, as malhas das peças e o tradutor)
    const aircraft_model = core_package.module("aircraft");

    // ---- as capacidades do núcleo que a tela liga (o programa não traz nenhuma conta própria):
    // o contrato das análises, as análises, os formatos de arquivo e as etapas do Dimensionamento
    const simulation = core_package.module("contract");
    const manager = core_package.module("analysis");
    const data_sources = core_package.module("document");
    const design = core_package.module("design");
    const organizer = core_package.module("organizer"); // a caixa de transporte (as peças arrumadas)
    const filter = b.option([]const u8, "filtro", "só os testes com este texto no nome");
    const filters: []const []const u8 = if (filter) |text| b.dupeStrings(&.{text}) else &.{};
    const data_tests = b.addRunArtifact(b.addTest(.{ .root_module = data_sources, .filters = filters }));
    data_tests.setCwd(b.path("."));

    // ---- o raylib e as peças comuns das telas (os testes também as usam, para os popups da sala)
    const display = b.option(enum { X11, Wayland, Both }, "display", "Linux: X11 (padrão), Wayland ou Both") orelse .X11;
    const rlz = if (target.result.os.tag == .emscripten)
        b.lazyDependency("raylib_zig", .{ .target = target, .optimize = .ReleaseFast, .opengl_version = .gles_3 }) // WebGL 2
    else
        b.lazyDependency("raylib_zig", .{ .target = target, .optimize = .ReleaseFast, .linux_display_backend = display });
    const raylib_zig = rlz orelse return;
    const raylib = raylib_zig.module("raylib");
    const raygui = raylib_zig.module("raygui");
    // a capacidade "gui": as peças comuns das telas (../gui/ui.zig), as mesmas do aeroopt e da tela inicial
    const ui = b.createModule(.{
        .root_source_file = b.path("../gui/ui.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "raylib", .module = raylib },
            .{ .name = "raygui", .module = raygui },
            .{ .name = "aerosim", .module = core },
            .{ .name = "design", .module = design }, // a planilha (importar e a prévia do Excel)
            .{ .name = "aircraft_model", .module = aircraft_model }, // as peças do avião no 3D
        },
    });
    // a versão e a impressão dos fontes deste programa (o que a sala confere ao entrar)
    const info = @import("aerosim").build_info.module(b); // a mesma conta nos quatro programas

    // ---- testes: só o que não abre janela (escalas dos gráficos, a asa de exemplo)
    const tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("gui/tests.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "aerosim", .module = core },
            .{ .name = "aircraft_model", .module = aircraft_model },
            .{ .name = "analysis", .module = manager },
            .{ .name = "design", .module = design },
            .{ .name = "document", .module = data_sources },
            .{ .name = "build_info", .module = info },
            .{ .name = "organizer", .module = organizer },
            .{ .name = "raylib", .module = raylib },
            .{ .name = "raygui", .module = raygui },
            .{ .name = "ui", .module = ui },
            .{ .name = "platform", .module = core_package.module("platform") },
        },
    }), .filters = filters });
    // cada módulo é um executável de testes: `-Dmodulo=design` roda só o dele. Os managers e o design rodam da pasta do
    // aerosim (os aviões em ../data)
    const test_step = b.step("test", "Testes (sem janela)");
    const chosen = b.option([]const u8, "modulo", "só os testes de um módulo: tela, pecas, managers, design, simulacao, caixa, aviao ou dados");
    const suites = [_]struct { name: []const u8, run: *std.Build.Step.Run }{
        .{ .name = "tela", .run = b.addRunArtifact(tests) },
        .{ .name = "pecas", .run = b.addRunArtifact(b.addTest(.{ .root_module = ui, .filters = filters })) },
        .{ .name = "managers", .run = b.addRunArtifact(b.addTest(.{ .root_module = manager, .filters = filters })) },
        .{ .name = "design", .run = b.addRunArtifact(b.addTest(.{ .root_module = design, .filters = filters })) },
        .{ .name = "simulacao", .run = b.addRunArtifact(b.addTest(.{ .root_module = simulation, .filters = filters })) },
        .{ .name = "caixa", .run = b.addRunArtifact(b.addTest(.{ .root_module = organizer, .filters = filters })) },
        .{ .name = "aviao", .run = b.addRunArtifact(b.addTest(.{ .root_module = aircraft_model, .filters = filters })) },
        .{ .name = "dados", .run = data_tests },
    };
    for (suites) |suite| {
        if (std.mem.eql(u8, suite.name, "managers") or std.mem.eql(u8, suite.name, "design")) suite.run.setCwd(b.path("."));
        if (chosen == null or std.mem.eql(u8, chosen.?, suite.name)) test_step.dependOn(&suite.run.step);
    }

    // ---- o retrato dos aviões de exemplo para a regressão bit a bit (`tools/retrato.zig`, chamado pelo `zig build check`)
    const portrait = b.addExecutable(.{ .name = "retrato", .root_module = b.createModule(.{
        .root_source_file = b.path("../tools/retrato.zig"),
        .target = target,
        .optimize = .ReleaseSafe,
        .imports = &.{
            .{ .name = "aircraft_model", .module = aircraft_model },
            .{ .name = "analysis", .module = manager },
            .{ .name = "contract", .module = simulation },
            .{ .name = "document", .module = data_sources },
        },
    }) });
    const portrait_run = b.addRunArtifact(portrait);
    portrait_run.setCwd(b.path("."));
    if (b.args) |args| portrait_run.addArgs(args);
    b.step("retrato", "Retrata os aviões de exemplo (regressão bit a bit)").dependOn(&portrait_run.step);

    // ---- o programa (gui/main.zig)
    const program = b.createModule(.{
        .root_source_file = b.path("gui/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
                .{ .name = "raylib", .module = raylib },
            .{ .name = "ui", .module = ui },
            .{ .name = "raygui", .module = raygui },
            .{ .name = "aerosim", .module = core },
            .{ .name = "aircraft_model", .module = aircraft_model },
            .{ .name = "analysis", .module = manager },
            .{ .name = "design", .module = design },
            .{ .name = "document", .module = data_sources },
            .{ .name = "build_info", .module = info },
            .{ .name = "organizer", .module = organizer },
            .{ .name = "platform", .module = core_package.module("platform") }, // achar a tela inicial (Projetos da equipe)
        },
    });
    if (target.result.os.tag == .emscripten) return buildWeb(b, raylib_zig, program);

    const exe = b.addExecutable(.{
        .name = "aerosim",
        .root_module = program,
        // o LLD acusa como erro as .so que o Zig 0.16 põe dentro do libraylib.a; o ligador do próprio Zig não
        // (é o que os exemplos do raylib fazem fora do Windows)
        .use_lld = target.result.os.tag == .windows,
    });
    // no Windows, sem a janela preta do console atrás do programa (como no launcher)
    if (target.result.os.tag == .windows) exe.subsystem = .windows;
    exe.root_module.linkLibrary(raylib_zig.artifact("raylib"));
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    if (b.args) |args| run.addArgs(args);
    b.step("run", "Abre o aerosim").dependOn(&run.step);

    const shot = b.addRunArtifact(exe);
    shot.addArg("--shot");
    if (b.args) |args| shot.addArgs(args);
    b.step("shot", "Desenha a tela e salva uma imagem").dependOn(&shot.step);
}

/// Navegador: o programa vira uma biblioteca estática em wasm e o emcc (do emsdk que vem com o raylib-zig) liga tudo
/// em zig-out/web/aerosim.{html,js,wasm,data}, com a página `gui/web/shell.html`. O .data leva as fontes
/// (/fonts) e os dados do repositório que a tela lê (aviões de exemplo e perfis), nas mesmas pastas, só lidos.
fn buildWeb(b: *std.Build, raylib_zig: *std.Build.Dependency, program: *std.Build.Module) void {
    const raylib_zig_build = b.lazyImport(@This(), "raylib_zig") orelse return;
    const emsdk = raylib_zig_build.emsdk;
    const wasm = b.addLibrary(.{ .name = "aerosim", .root_module = program });
    // ReleaseFast no emcc: o ReleaseSafe dele liga SAFE_HEAP e ASSERTIONS (lento demais); as verificações do Zig
    // seguem o `-Doptimize` do programa
    const flags = emsdk.emccDefaultFlags(b.allocator, .{ .optimize = .ReleaseFast, .asyncify = false });
    var settings = emsdk.emccDefaultSettings(b.allocator, .{ .optimize = .ReleaseFast, .es3 = true, .memory_growth = true });
    settings.put("EXPORTED_RUNTIME_METHODS", "['FS','HEAPU8','stringToNewUTF8','addRunDependency','removeRunDependency']") catch @panic("sem memória");
    settings.put("EXPORTED_FUNCTIONS", "['_main','_malloc','_free','_app_open_file','_aircraftsim_sign']") catch @panic("sem memória");
    settings.put("ENVIRONMENT", "web") catch @panic("sem memória");
    // a pilha do emscripten é de 64 KB; o programa nativo conta com os 8 MB do sistema (o núcleo guarda estruturas
    // grandes na pilha)
    settings.put("STACK_SIZE", "8388608") catch @panic("sem memória");
    const files = webFiles(b, EmccFilePath(emsdk));
    const install = emsdk.emccStep(raylib_zig.builder, raylib_zig.artifact("raylib"), wasm, .{
        .optimize = .ReleaseFast,
        .flags = flags,
        .settings = settings,
        .shell_file_path = b.path("../gui/web/shell.html"),
        .install_dir = .{ .custom = "web" },
        .preload_paths = files,
    });
    // o passo do zemscripten instala na pasta do builder do raylib-zig (dentro do cache): a saída do emcc é copiada
    // daqui para zig-out/web
    const emcc_output: *std.Build.Step.InstallDir = @fieldParentPtr("step", install);
    b.getInstallStep().dependOn(&b.addInstallDirectory(.{ .source_dir = emcc_output.options.source_dir, .install_dir = .{ .custom = "web" }, .install_subdir = "" }).step);
    b.getInstallStep().dependOn(&b.addInstallFile(b.path("../gui/web/github.js"), "web/github.js").step); // os Projetos, igual nas três páginas
    const emcc: *std.Build.Step.Run = @fieldParentPtr("step", install.dependencies.items[0]);
    for (files) |file| emcc.addFileInput(.{ .cwd_relative = file.src_path });
}

/// as fontes livres que vão no pacote (as mesmas que o nativo procura no sistema; `ui/theme.zig`)
const web_fonts = [_][]const u8{ "DejaVuSans.ttf", "DejaVuSans-Bold.ttf", "DejaVuSansMono.ttf" };
const web_font_folders = [_][]const u8{ "/usr/share/fonts/truetype/dejavu", "/usr/share/fonts/TTF", "/usr/share/fonts/dejavu" };

/// o que vai no .data: as fontes em /fonts e as pastas de `web_data_folders`, no mesmo caminho a partir da raiz (`/data/aircraft`...)
fn webFiles(b: *std.Build, comptime FilePath: type) []const FilePath {
    const io = b.graph.io;
    var files: std.ArrayList(FilePath) = .empty;
    for (web_fonts) |font| for (web_font_folders) |folder| {
        const path = b.fmt("{s}/{s}", .{ folder, font });
        std.Io.Dir.cwd().access(io, path, .{}) catch continue;
        files.append(b.allocator, .{ .src_path = path, .virtual_path = b.fmt("/fonts/{s}", .{font}) }) catch @panic("sem memória");
        break;
    };
    for (web_data_folders) |folder| {
        var dir = b.build_root.handle.openDir(io, b.fmt("../{s}", .{folder}), .{ .iterate = true }) catch continue;
        defer dir.close(io);
        var entries = dir.iterate();
        while (entries.next(io) catch null) |entry| {
            if (entry.kind != .file) continue;
            files.append(b.allocator, .{
                .src_path = b.pathFromRoot(b.fmt("../{s}/{s}", .{ folder, entry.name })),
                .virtual_path = b.fmt("/{s}/{s}", .{ folder, entry.name }),
            }) catch @panic("sem memória");
        }
    }
    return files.items;
}

/// o tipo de um arquivo do pacote no zemscripten (só alcançável pela assinatura do `emccStep`)
fn EmccFilePath(comptime emsdk: type) type {
    const Options = @typeInfo(@TypeOf(emsdk.emccStep)).@"fn".params[3].type.?;
    return @typeInfo(@typeInfo(@FieldType(Options, "preload_paths")).optional.child).pointer.child;
}

/// as pastas de `data/` que vão no pacote, em /data (só lidas; nada é gravado nelas)
const web_data_folders = [_][]const u8{ "data/aircraft", "data/airfoils" };

