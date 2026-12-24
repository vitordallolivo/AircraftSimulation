//! O núcleo como módulo Zig (para programas em Zig, como o aerodrive): os mesmos tipos e funções
//! que a ABI C de `root.zig` usa, sem passar pela ABI.
pub const types = @import("types.zig");
pub const limits = @import("limits.zig");
/// as constantes físicas com fonte (gravidade, atmosfera padrão)
pub const constants = @import("constants.zig");
/// a atmosfera padrão (densidade, altitude-densidade, temperatura) e o vento
pub const atmosphere = @import("physics/atmosphere.zig");
pub const methods = @import("methods.zig");
/// o refino numérico dos solvers (iterações, tolerâncias, passos): vai em `Params.numerics` ou como argumento
pub const numerics = @import("numerics.zig");
pub const interface = @import("interface.zig");
pub const runner = @import("sim/runner.zig");
pub const trim = @import("sim/trim.zig");
pub const envelope = @import("sim/envelope.zig");
pub const simple_perf = @import("sim/simple_perf.zig");
pub const gust = @import("sim/gust.zig");
pub const aero = @import("physics/aero.zig");
pub const section = @import("physics/section.zig");
pub const propulsion = @import("physics/propulsion.zig");
pub const wing_line = @import("sizing/wing_line.zig");
pub const tail = @import("sizing/tail.zig");
pub const constraints = @import("sizing/constraints.zig");
/// o dimensionamento inicial (mini-MDO): avaliar um vetor de projeto e otimizar
pub const sizing = @import("sizing/sizing.zig");
pub const modifiers = @import("modifiers/mod.zig");
/// a sala: compartilhar elementos (variantes, regras...) entre programas na rede local
pub const room = @import("room/mod.zig");
pub const collision = @import("collision/collision.zig");
pub const geometry = @import("geometry/geometry.zig");
pub const llt = @import("loads/llt.zig");
pub const sweep = @import("loads/sweep.zig");
pub const trefftz = @import("loads/trefftz.zig");
/// o VLM do avião (ferraduras em malha corda × envergadura): coeficientes e derivadas do escoamento potencial
pub const vlm = @import("loads/vlm.zig");
/// V-n e rajada, esforços ao longo da envergadura, divergência e reversão, e flutter
pub const vn = @import("loads/vn.zig");
pub const internal_loads = @import("loads/internal.zig");
pub const aeroelastic = @import("loads/aeroelastic.zig");
pub const flutter = @import("loads/flutter.zig");
/// casos de carga (lista fixa), manobras da norma e picos do voo 6GDL
pub const load_cases = @import("loads/cases.zig");
pub const maneuver = @import("loads/maneuver.zig");
/// cargas no solo: as reações de cada roda nos casos de pouso e rolagem
pub const ground_loads = @import("loads/ground.zig");
/// estol por estação: o VLM com a polar 2D de cada estação no seu Reynolds (correção de α)
pub const stall = @import("loads/stall.zig");
pub const vec = @import("math/vec.zig");
/// atitude em quatérnio: Euler ↔ quatérnio e a interpolação esférica (slerp)
pub const rotation = @import("math/rotation.zig");
/// álgebra linear de tamanho fixo (LU, Cholesky, autovalores)
pub const linalg = @import("math/linalg.zig");
/// integral numérica por Gauss-Legendre (pontos e pesos calculados pelo compilador)
pub const quadrature = @import("math/quadrature.zig");
/// funções de forma: linear e Hermite cúbica
pub const interpolation = @import("math/interpolation.zig");
/// leitura de planilhas .xlsx (zip + XML), sem dependência de fora
pub const xlsx = @import("util/xlsx.zig");
/// gravação de planilhas .xlsx com cores, mesclas e gráficos
pub const xlsx_writer = @import("util/xlsx_writer.zig");
/// o zip (ler e gravar), a caixa do .xlsx e do .aero
pub const zip = @import("util/zip.zig");
/// a ponte entre a árvore JSON e o texto ZON (os textos dentro do .aero)
pub const zon_json = @import("util/zon_json.zig");
/// a polar de avião exportada pelo XFLR5
pub const xflr5 = @import("util/xflr5.zig");
/// qualquer número dentro de um struct pelo caminho (`plane.surfaces.wing.span`), achado na compilação
pub const paths = @import("util/paths.zig");
/// diagrama de blocos ligados (qualquer biblioteca de blocos): ligar, ordem de cálculo, fórmula, gravar e abrir
pub const blocks = @import("util/blocks.zig");
/// QR code de um texto curto (o endereço da sala para o celular abrir)
pub const qr = @import("util/qr.zig");
/// trabalho em paralelo onde o alvo tem threads, em série onde não tem (o navegador)
pub const parallel = @import("util/parallel.zig");
/// como uma fórmula escrita é lida (as partes para pintar e a árvore da conta), sem calcular
pub const formula_reading = @import("util/formula_reading.zig");
pub const autotune = @import("control/autotune.zig");
pub const linear = @import("sim/linear.zig");
pub const static_stability = @import("sim/static.zig");
pub const flight_modes = @import("sim/modes.zig");
pub const mass = @import("physics/mass.zig");
pub const state = @import("sim/state.zig");
/// o monomotor convencional dos testes (preenche um `types.Params`), para os exemplos dos READMEs
pub const test_aircraft = @import("sim/tests.zig").aircraft;
/// estruturas: seção composta (EI, tensões e margens)
/// a fuselagem procedural: carga, sótão, cauda, pescoço e trem pelas distâncias do projeto
pub const fuselage = @import("fuselage/procedural.zig");
pub const structures = struct {
    pub const section = @import("structures/section.zig");
    pub const buckling = @import("structures/buckling.zig");
    pub const gear = @import("structures/gear.zig");
    /// viga de elementos finitos (flexão e torção) com apoios quaisquer
    pub const beam = @import("structures/beam.zig");
    /// critérios de falha (von Mises, Rankine, Tsai-Hill, Tsai-Wu) e a margem
    pub const failure = @import("structures/failure.zig");
    /// laminado de compósito (A, B, D e a tensão de cada camada)
    pub const laminate = @import("structures/laminate.zig");
};
/// as buscas do núcleo: as do aeroopt e as de uma variável que os managers usam (bisseção, seção áurea, secante)
pub const optim = struct {
    pub const scalar = @import("optim/scalar.zig");
    pub const topology = @import("optim/topology.zig");
    pub const guided = @import("optim/guided.zig");
    pub const de = @import("optim/de.zig");
    pub const ga = @import("optim/ga.zig");
    pub const cmaes = @import("optim/cmaes.zig");
    pub const maximize = @import("optim/maximize.zig");
    pub const expr = @import("optim/expr.zig");
    pub const types = @import("optim/types.zig");
    pub const localfit = @import("optim/localfit.zig");
    pub const sensmethods = @import("optim/sensmethods.zig");
};
