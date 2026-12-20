//! Viga de elementos finitos para longarinas e tubos (asa, cauda, tubos de ligação): flexão de Euler–Bernoulli e torção
//! de Saint-Venant em cada elemento, com 3 graus por nó (flecha w, inclinação θ e giro de torção φ). Diferente de
//! `loads/internal.zig`, que só serve para a viga engastada numa ponta, aqui os apoios são quaisquer (engaste, apoio
//! simples, mola nenhuma por enquanto) e a rigidez muda elemento a elemento. É a viga que Estruturas usa na
//! Verificação; a de `loads/flutter.zig` (com massa, para os modos) fica como está.
//!
//! Matriz de cada elemento de comprimento L (Przemieniecki, "Theory of Matrix Structural Analysis", viga plana e barra
//! de torção; a conferir no PDF):
//!
//!     K_flexão = EI/L³ [12 6L −12 6L; 6L 4L² −6L 2L²; −12 −6L 12 −6L; 6L 2L² −6L 4L²]
//!     K_torção = GJ/L [1 −1; −1 1]
//!
//! A matriz global é de banda (meia banda 5 com a numeração w, θ, φ por nó) e sai por Cholesky de banda: memória fixa
//! de `max_nodes` × 6, sem alocação. As cargas são nodais (força vertical, momento fletor e torsor em cada nó).
//! Saem os deslocamentos, as reações e, em cada elemento, o cortante, o fletor e o torsor das duas pontas.
const std = @import("std");

pub const max_elements = 64;
pub const max_nodes = max_elements + 1;
const dofs_per_node = 3;
const max_dofs = max_nodes * dofs_per_node;
const band = 6; // meia banda + 1

/// os graus presos de um nó (um enum por grau, somados como bits)
pub const Restraint = enum(u8) {
    deflection = 1,
    slope = 2,
    twist = 4,

    /// o grau está preso na máscara?
    pub fn in(restraint: Restraint, mask: u8) bool {
        return mask & @intFromEnum(restraint) != 0;
    }
};

/// engaste (tudo preso) e apoio simples (só a flecha e o giro de torção)
pub const clamped: u8 = 7;
pub const pinned: u8 = 5;

/// um nó: a posição ao longo da viga (m), as cargas (N, N·m) e os graus presos
pub const Node = extern struct {
    position: f64 = 0,
    force: f64 = 0, // + para cima
    moment: f64 = 0, // fletor, + na direção de θ
    torque: f64 = 0,
    restraint: u8 = 0,
    _pad: [7]u8 = [_]u8{0} ** 7,
};

/// a rigidez de um elemento (entre o nó i e o i + 1): EI e GJ (N·m²)
pub const Element = extern struct {
    bending_stiffness: f64 = 0,
    torsional_stiffness: f64 = 0,
};

/// o que sai em cada nó
pub const NodeResult = extern struct {
    deflection: f64 = 0,
    slope: f64 = 0,
    twist: f64 = 0,
    reaction_force: f64 = 0,
    reaction_moment: f64 = 0,
    reaction_torque: f64 = 0,
};

/// os esforços de um elemento nas duas pontas (convenção da resistência dos materiais: o lado de dentro do corte)
pub const ElementResult = extern struct {
    shear: [2]f64 = .{ 0, 0 },
    bending: [2]f64 = .{ 0, 0 },
    torsion: f64 = 0,
};

pub const Error = error{ TooManyElements, SizeMismatch, NotOrdered, NoStiffness, Unsupported };

const Band = [max_dofs][band]f64;

/// a rigidez à flexão de Euler–Bernoulli de um elemento de comprimento `length` com rigidez EI = `stiffness`, nos graus
/// (w1, θ1, w2, θ2), com θ = dw/dx. É a única matriz de viga do núcleo: `structures/gear.zig` (o pórtico do trem, nos
/// dois planos) e `loads/flutter.zig` (os modos) usam esta
pub fn bendingMatrix(stiffness: f64, length: f64) [4][4]f64 {
    const factor = stiffness / (length * length * length);
    const l = length;
    return .{
        .{ 12 * factor, 6 * l * factor, -12 * factor, 6 * l * factor },
        .{ 6 * l * factor, 4 * l * l * factor, -6 * l * factor, 2 * l * l * factor },
        .{ -12 * factor, -6 * l * factor, 12 * factor, -6 * l * factor },
        .{ 6 * l * factor, 2 * l * l * factor, -6 * l * factor, 4 * l * l * factor },
    };
}

/// a rigidez à torção de Saint-Venant de um elemento, GJ/L [1 −1; −1 1], nos graus (φ1, φ2)
pub fn torsionMatrix(stiffness: f64, length: f64) [2][2]f64 {
    const factor = stiffness / length;
    return .{ .{ factor, -factor }, .{ -factor, factor } };
}

fn addBand(matrix: *Band, row: usize, col: usize, value: f64) void {
    if (col < row) return; // só a parte de cima (simétrica)
    matrix[row][col - row] += value;
}

/// Cholesky de banda no lugar (L Lᵀ, guardando Lᵀ por linhas na banda); false se a matriz não é positiva definida
fn bandCholesky(matrix: *Band, size: usize) bool {
    for (0..size) |i| {
        var diagonal = matrix[i][0];
        const first = if (i >= band - 1) i - (band - 1) else 0;
        for (first..i) |k| {
            const value = matrix[k][i - k];
            diagonal -= value * value;
        }
        if (diagonal <= 0) return false;
        const root = @sqrt(diagonal);
        matrix[i][0] = root;
        for (1..band) |offset| {
            const j = i + offset;
            if (j >= size) break;
            var sum = matrix[i][offset];
            const start = if (j >= band - 1) j - (band - 1) else 0;
            for (@max(first, start)..i) |k| sum -= matrix[k][i - k] * matrix[k][j - k];
            matrix[i][offset] = sum / root;
        }
    }
    return true;
}

fn bandSolve(factor: *const Band, size: usize, rhs: []f64) void {
    // Lᵀ guardado: primeiro L y = b (com L = (Lᵀ)ᵀ), depois Lᵀ x = y
    for (0..size) |i| {
        var sum = rhs[i];
        const first = if (i >= band - 1) i - (band - 1) else 0;
        for (first..i) |k| sum -= factor[k][i - k] * rhs[k];
        rhs[i] = sum / factor[i][0];
    }
    var i = size;
    while (i > 0) {
        i -= 1;
        var sum = rhs[i];
        for (1..band) |offset| {
            if (i + offset >= size) break;
            sum -= factor[i][offset] * rhs[i + offset];
        }
        rhs[i] = sum / factor[i][0];
    }
}

/// resolve a viga: `nodes` (em ordem ao longo dela) e `elements` (nodes.len − 1); os resultados em `node_out` e
/// `element_out`
pub fn solve(nodes: []const Node, elements: []const Element, node_out: []NodeResult, element_out: []ElementResult) Error!void {
    if (nodes.len < 2 or elements.len + 1 != nodes.len) return error.SizeMismatch;
    if (elements.len > max_elements) return error.TooManyElements;
    if (node_out.len < nodes.len or element_out.len < elements.len) return error.SizeMismatch;
    for (1..nodes.len) |i| if (nodes[i].position <= nodes[i - 1].position) return error.NotOrdered;
    var restrained = false;
    for (nodes) |node| restrained = restrained or node.restraint != 0;
    if (!restrained) return error.Unsupported;

    const size = nodes.len * dofs_per_node;
    var matrix: Band = undefined;
    for (matrix[0..size]) |*row| row.* = [_]f64{0} ** band;
    var loads: [max_dofs]f64 = undefined;
    for (nodes, 0..) |node, i| {
        loads[3 * i] = node.force;
        loads[3 * i + 1] = node.moment;
        loads[3 * i + 2] = node.torque;
    }
    for (elements, 0..) |element, e| {
        if (element.bending_stiffness <= 0 or element.torsional_stiffness <= 0) return error.NoStiffness;
        const length = nodes[e + 1].position - nodes[e].position;
        const bending = bendingMatrix(element.bending_stiffness, length);
        const bending_dofs = [4]usize{ 3 * e, 3 * e + 1, 3 * e + 3, 3 * e + 4 };
        for (bending_dofs, 0..) |row, a| for (bending_dofs, 0..) |col, b| addBand(&matrix, row, col, bending[a][b]);
        const torsion = element.torsional_stiffness / length;
        addBand(&matrix, 3 * e + 2, 3 * e + 2, torsion);
        addBand(&matrix, 3 * e + 5, 3 * e + 5, torsion);
        addBand(&matrix, 3 * e + 2, 3 * e + 5, -torsion);
    }
    const full = matrix; // para as reações
    // apoios: zera a linha e a coluna do grau preso e põe 1 na diagonal (deslocamento zero)
    for (nodes, 0..) |node, i| {
        inline for (.{ Restraint.deflection, Restraint.slope, Restraint.twist }, 0..) |restraint, offset| {
            if (restraint.in(node.restraint)) {
                const dof = 3 * i + offset;
                matrix[dof] = [_]f64{0} ** band;
                matrix[dof][0] = 1;
                for (1..band) |back| if (dof >= back) {
                    matrix[dof - back][back] = 0;
                };
                loads[dof] = 0;
            }
        }
    }
    if (!bandCholesky(&matrix, size)) return error.Unsupported;
    var displacement = loads;
    bandSolve(&matrix, size, displacement[0..size]);

    // reações: K u − F nos graus presos
    for (nodes, 0..) |node, i| {
        var reaction = [3]f64{ 0, 0, 0 };
        for (0..3) |offset| {
            const dof = 3 * i + offset;
            var sum: f64 = 0;
            for (0..size) |col| {
                const value = if (col >= dof and col - dof < band) full[dof][col - dof] else if (dof > col and dof - col < band) full[col][dof - col] else 0;
                sum += value * displacement[col];
            }
            reaction[offset] = sum - (if (offset == 0) node.force else if (offset == 1) node.moment else node.torque);
        }
        node_out[i] = .{
            .deflection = displacement[3 * i],
            .slope = displacement[3 * i + 1],
            .twist = displacement[3 * i + 2],
            .reaction_force = reaction[0],
            .reaction_moment = reaction[1],
            .reaction_torque = reaction[2],
        };
    }
    // esforços de cada elemento: as forças nas pontas, f = K_e u_e
    for (elements, 0..) |element, e| {
        const length = nodes[e + 1].position - nodes[e].position;
        const bending = bendingMatrix(element.bending_stiffness, length);
        const local = [4]f64{ displacement[3 * e], displacement[3 * e + 1], displacement[3 * e + 3], displacement[3 * e + 4] };
        var end_forces = [4]f64{ 0, 0, 0, 0 };
        for (0..4) |a| for (0..4) |b| {
            end_forces[a] += bending[a][b] * local[b];
        };
        const twist = (displacement[3 * e + 5] - displacement[3 * e + 2]) * element.torsional_stiffness / length;
        element_out[e] = .{
            .shear = .{ end_forces[0], -end_forces[2] },
            .bending = .{ -end_forces[1], end_forces[3] },
            .torsion = twist,
        };
    }
}

test "viga engastada com força na ponta: flecha P·L³/(3EI) e fletor P·L na raiz" {
    // Gere e Goodno, "Mechanics of Materials", tabela das flechas de vigas engastadas (caso da força na ponta);
    // a conferir no PDF. Euler–Bernoulli com Hermite é exata nesse caso, com qualquer número de elementos
    const length = 1.2;
    const force = 50.0;
    const bending_stiffness = 300.0;
    const count = 6;
    var nodes: [count + 1]Node = undefined;
    for (&nodes, 0..) |*node, i| node.* = .{ .position = length * @as(f64, @floatFromInt(i)) / count };
    nodes[0].restraint = clamped;
    nodes[count].force = force;
    const elements = [_]Element{.{ .bending_stiffness = bending_stiffness, .torsional_stiffness = 100 }} ** count;
    var node_out: [count + 1]NodeResult = undefined;
    var element_out: [count]ElementResult = undefined;
    try solve(&nodes, &elements, &node_out, &element_out);
    const expected = force * length * length * length / (3 * bending_stiffness);
    try std.testing.expectApproxEqRel(expected, @abs(node_out[count].deflection), 1e-9);
    try std.testing.expectApproxEqRel(force * length, @abs(element_out[0].bending[0]), 1e-9);
}

test "a matriz de flexão é simétrica e a de torção soma zero" {
    const matrix = bendingMatrix(2, 0.5);
    for (0..4) |i| for (0..4) |j| try std.testing.expectEqual(matrix[i][j], matrix[j][i]);
    const torsion = torsionMatrix(3, 0.5);
    try std.testing.expectEqual(@as(f64, 0), torsion[0][0] + torsion[0][1]);
}
