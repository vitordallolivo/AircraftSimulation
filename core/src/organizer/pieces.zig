//! As peças do avião desmontado, tiradas das malhas da Montagem (`skeleton`): cada superfície e cada corpo, inteiros
//! ou cortados onde o avião diz (`cuts`), os tubos, cada motor com o pescoço, cada hélice e cada roda com a perna.
//! A carga, os tanques e o lastro não entram (viajam à parte). A forma de uma peça para a arrumação é uma pilha de
//! caixas retas no referencial dela, que segue os eixos principais da peça (a envergadura de um painel, a corda e a
//! espessura), então o diedro e a incidência não engordam a caixa.
const std = @import("std");
const aerosim = @import("aerosim");
const aircraft_model = @import("aircraft_model");
const packing = @import("packing.zig");

const model = aircraft_model.aircraft;
const skeleton = aircraft_model.skeleton;
const linalg = aerosim.linalg;

pub const V3 = [3]f64;

/// um triângulo da malha, no referencial do avião, com a cor da peça de onde veio e o sólido fechado de que faz parte
/// (`part`: cada trecho de uma asa, cada pedaço de chapa); dois sólidos de uma peça deixam livre o vão entre eles
pub const Triangle = struct { points: [3]V3, color: skeleton.Color, tint: ?[3]f32 = null, part: u32 = 0 };

/// uma peça do transporte: o nome (que as uniões usam), os triângulos dela e a parede, quando é oca (m; 0: maciça).
/// Numa peça oca só a casca ocupa lugar, com a espessura da parede, e cabe outra peça dentro
pub const Piece = struct { name: []const u8, triangles: []const Triangle, wall: f64 = 0 };

/// o referencial de uma peça: a origem e os três eixos (de mão direita), do mais comprido ao mais curto
pub const Frame = struct {
    origin: V3,
    axes: [3]V3,

    /// o mesmo referencial girado de `angle` (rad) em volta do primeiro eixo
    pub fn leaned(frame: Frame, angle: f64) Frame {
        var turned = frame;
        const cosine = @cos(angle);
        const sine = @sin(angle);
        for (0..3) |i| {
            turned.axes[1][i] = cosine * frame.axes[1][i] + sine * frame.axes[2][i];
            turned.axes[2][i] = cosine * frame.axes[2][i] - sine * frame.axes[1][i];
        }
        return turned;
    }

    /// o ponto do avião no referencial
    pub fn toLocal(frame: Frame, point: V3) V3 {
        const offset: V3 = .{ point[0] - frame.origin[0], point[1] - frame.origin[1], point[2] - frame.origin[2] };
        return .{ dot(offset, frame.axes[0]), dot(offset, frame.axes[1]), dot(offset, frame.axes[2]) };
    }
};

fn dot(first: V3, second: V3) f64 {
    return first[0] * second[0] + first[1] * second[1] + first[2] * second[2];
}

/// o nome de cada pedaço cortado: o da peça e o número, da esquerda para a direita (ou do nariz para a cauda)
fn cutName(memory: std.mem.Allocator, name: []const u8, cuts: []const f64, index: usize) ![]const u8 {
    if (cuts.len == 0) return name;
    return std.fmt.allocPrint(memory, "{s} {d}", .{ name, index + 1 });
}

/// em que pedaço cai a coordenada `along`, pelos limites (em ordem crescente)
fn pieceIndex(bounds: []const f64, along: f64) usize {
    var index: usize = 0;
    for (bounds) |bound| {
        if (along > bound) index += 1;
    }
    return index;
}

/// os limites dos pedaços de uma superfície, ao longo da envergadura a partir da raiz (negativo: o lado esquerdo)
fn surfaceBounds(memory: std.mem.Allocator, surface: model.Surface) ![]f64 {
    var bounds: std.ArrayList(f64) = .empty;
    const mirrored = surface.symmetric and !surface.vertical;
    for (surface.cuts) |cut| {
        try bounds.append(memory, cut);
        if (mirrored and cut > 0) try bounds.append(memory, -cut);
    }
    std.mem.sort(f64, bounds.items, {}, std.sort.asc(f64));
    return bounds.items;
}

/// as peças do avião desmontado, na ordem em que aparecem na Montagem. Um triângulo que atravessa um corte é cortado
/// no plano do corte (cada pedaço fica com a parte dele)
pub fn collect(memory: std.mem.Allocator, ac: *const model.Aircraft, built: *const skeleton.Skeleton) ![]Piece {
    var names: std.ArrayList([]const u8) = .empty;
    var lists: std.ArrayList(std.ArrayList(Triangle)) = .empty;
    var walls: std.ArrayList(f64) = .empty;
    for (built.pieces, 0..) |mesh_piece, part| {
        const cutting = try cuttingOf(memory, ac, mesh_piece);
        const wall = wallOf(ac, mesh_piece);
        for (mesh_piece.mesh.f) |face| {
            const points: [3]V3 = .{ mesh_piece.mesh.v[face[0]], mesh_piece.mesh.v[face[1]], mesh_piece.mesh.v[face[2]] };
            const region_count = if (cutting) |plan| plan.bounds.len + 1 else 1;
            for (0..region_count) |region| {
                var polygon: Polygon = .{};
                for (points) |point| polygon.push(point);
                if (cutting) |plan| {
                    if (region > 0) polygon = polygon.keep(plan, plan.bounds[region - 1], true);
                    if (region < plan.bounds.len) polygon = polygon.keep(plan, plan.bounds[region], false);
                }
                if (polygon.count < 3) continue;
                var center: V3 = .{ 0, 0, 0 };
                for (polygon.points[0..polygon.count]) |point| for (0..3) |k| {
                    center[k] += point[k] / @as(f64, @floatFromInt(polygon.count));
                };
                const name = (try nameOf(memory, ac, mesh_piece, center)) orelse continue;
                const slot = for (names.items, 0..) |known, k| {
                    if (std.mem.eql(u8, known, name)) break k;
                } else blk: {
                    try names.append(memory, name);
                    try lists.append(memory, .empty);
                    try walls.append(memory, wall);
                    break :blk names.items.len - 1;
                };
                for (1..polygon.count - 1) |k| try lists.items[slot].append(memory, .{ .points = .{ polygon.points[0], polygon.points[k], polygon.points[k + 1] }, .color = mesh_piece.color, .tint = mesh_piece.tint, .part = @intCast(part) });
            }
        }
    }
    const pieces = try memory.alloc(Piece, names.items.len);
    for (pieces, names.items, lists.items, walls.items) |*piece, name, list, wall| piece.* = .{ .name = name, .triangles = list.items, .wall = wall };
    return pieces;
}

/// a parede de um corpo oco (`hollow_wall`); as outras peças e as chapas são maciças
fn wallOf(ac: *const model.Aircraft, mesh_piece: skeleton.Piece) f64 {
    const component = mesh_piece.component;
    if (std.mem.eql(u8, component, "fuselage")) return if (ac.fuselage.plates.len > 0) 0 else ac.fuselage.hollow_wall;
    if (std.mem.startsWith(u8, component, "body:")) {
        const index = std.fmt.parseInt(usize, component["body:".len..], 10) catch return 0;
        if (index < ac.bodies.len and ac.bodies[index].plates.len == 0) return ac.bodies[index].hollow_wall;
    }
    return 0;
}

/// onde uma peça da malha se corta: a coordenada ao longo da qual se mede (a envergadura de uma superfície, a distância
/// do nariz de um corpo) e os limites dos pedaços
const Cutting = struct {
    bounds: []const f64,
    origin: V3,
    direction: V3, // a coordenada de um ponto é (p − origin) · direction

    fn along(plan: Cutting, point: V3) f64 {
        return dot(.{ point[0] - plan.origin[0], point[1] - plan.origin[1], point[2] - plan.origin[2] }, plan.direction);
    }
};

fn cuttingOf(memory: std.mem.Allocator, ac: *const model.Aircraft, mesh_piece: skeleton.Piece) !?Cutting {
    const component = mesh_piece.component;
    if (std.mem.startsWith(u8, component, "surface:")) {
        const index = std.fmt.parseInt(usize, component["surface:".len..], 10) catch return null;
        const surface = ac.surfaces[index];
        if (surface.cuts.len == 0) return null;
        return .{ .bounds = try surfaceBounds(memory, surface), .origin = .{ surface.x, surface.y, surface.z }, .direction = if (surface.vertical) .{ 0, 0, -1 } else .{ 0, 1, 0 } };
    }
    if (std.mem.eql(u8, component, "fuselage") or std.mem.startsWith(u8, component, "body:")) {
        const body = if (std.mem.eql(u8, component, "fuselage")) ac.fuselage else ac.bodies[std.fmt.parseInt(usize, component["body:".len..], 10) catch return null];
        if (body.cuts.len == 0) return null;
        const bounds = try memory.dupe(f64, body.cuts);
        std.mem.sort(f64, bounds, {}, std.sort.asc(f64));
        return .{ .bounds = bounds, .origin = .{ body.x_nose, body.y, body.z }, .direction = .{ -1, 0, 0 } };
    }
    return null;
}

/// um polígono pequeno (um triângulo cortado por dois planos tem no máximo cinco lados)
const Polygon = struct {
    points: [8]V3 = undefined,
    count: usize = 0,

    fn push(polygon: *Polygon, point: V3) void {
        if (polygon.count < polygon.points.len) {
            polygon.points[polygon.count] = point;
            polygon.count += 1;
        }
    }

    /// o que fica de um lado do plano `along = bound` (acima dele com `above`), pelo recorte de Sutherland e Hodgman
    fn keep(polygon: Polygon, plan: Cutting, bound: f64, above: bool) Polygon {
        var result: Polygon = .{};
        for (0..polygon.count) |k| {
            const current = polygon.points[k];
            const next = polygon.points[(k + 1) % polygon.count];
            const current_side = plan.along(current) - bound;
            const next_side = plan.along(next) - bound;
            const current_in = if (above) current_side >= 0 else current_side <= 0;
            const next_in = if (above) next_side >= 0 else next_side <= 0;
            if (current_in) result.push(current);
            if (current_in != next_in) {
                const t = current_side / (current_side - next_side);
                result.push(.{ current[0] + t * (next[0] - current[0]), current[1] + t * (next[1] - current[1]), current[2] + t * (next[2] - current[2]) });
            }
        }
        return result;
    }
};

/// a peça do transporte a que um triângulo pertence, pelo componente da malha e pelo centro dele; null: não viaja
/// como peça (carga, tanque, lastro, o disco da hélice)
fn nameOf(memory: std.mem.Allocator, ac: *const model.Aircraft, mesh_piece: skeleton.Piece, center: V3) !?[]const u8 {
    const component = mesh_piece.component;
    if (std.mem.startsWith(u8, component, "surface:")) {
        const index = std.fmt.parseInt(usize, component["surface:".len..], 10) catch return null;
        const surface = ac.surfaces[index];
        if (surface.cuts.len == 0) return surface.name;
        const along = if (surface.vertical) surface.z - center[2] else center[1] - surface.y;
        const bounds = try surfaceBounds(memory, surface);
        return try cutName(memory, surface.name, bounds, pieceIndex(bounds, along));
    }
    if (std.mem.eql(u8, component, "fuselage") or std.mem.startsWith(u8, component, "body:")) {
        const body = if (std.mem.eql(u8, component, "fuselage")) ac.fuselage else ac.bodies[std.fmt.parseInt(usize, component["body:".len..], 10) catch return null];
        if (body.cuts.len == 0) return body.name;
        const bounds = try memory.dupe(f64, body.cuts);
        std.mem.sort(f64, bounds, {}, std.sort.asc(f64));
        return try cutName(memory, body.name, bounds, pieceIndex(bounds, body.x_nose - center[0]));
    }
    if (std.mem.eql(u8, component, "boom")) return mesh_piece.id;
    if (std.mem.startsWith(u8, component, "prop:")) {
        const index = std.fmt.parseInt(usize, component["prop:".len..], 10) catch return null;
        const unit = ac.propulsion[index];
        if (std.mem.endsWith(u8, mesh_piece.id, "/disco")) return null;
        if (std.mem.endsWith(u8, mesh_piece.id, "/pá")) return try std.fmt.allocPrint(memory, "{s}/hélice", .{unit.name});
        return unit.name;
    }
    if (std.mem.eql(u8, component, "gear")) {
        var parts = std.mem.splitScalar(u8, mesh_piece.id, '/');
        _ = parts.next();
        const wheel = std.fmt.parseInt(usize, parts.next() orelse return null, 10) catch return null;
        return try std.fmt.allocPrint(memory, "roda {d}", .{wheel + 1});
    }
    return null;
}

/// o referencial de um conjunto de peças: o dos eixos principais ou o das faces planas, o que der a menor caixa em volta
/// delas. Uma asa sai justa pelos eixos principais; um corpo de chapas, só pelas faces (um motor na ponta entorta os
/// eixos principais)
pub fn frameOf(pieces: []const Piece, members: []const usize) Frame {
    const principal = principalFrame(pieces, members);
    const flat = flatFrame(pieces, members, principal.origin) orelse return principal;
    return if (volumeIn(pieces, members, flat) < volumeIn(pieces, members, principal) * (1 - 1e-6)) flat else principal;
}

/// o referencial das faces planas: a normal com mais área, a de mais área perpendicular a ela e a terceira, do lado
/// mais comprido para o mais curto; null, sem duas faces perpendiculares
fn flatFrame(pieces: []const Piece, members: []const usize, origin: V3) ?Frame {
    var normals: [64]V3 = undefined;
    var areas: [64]f64 = undefined;
    var count: usize = 0;
    for (members) |member| for (pieces[member].triangles) |triangle| {
        const scaled = triangleNormal(triangle.points);
        const length = @sqrt(dot(scaled, scaled));
        if (length == 0) continue;
        const normal: V3 = .{ scaled[0] / length, scaled[1] / length, scaled[2] / length };
        for (normals[0..count], areas[0..count]) |known, *area| {
            if (@abs(dot(known, normal)) > 1 - 1e-9) {
                area.* += length;
                break;
            }
        } else if (count < normals.len) {
            normals[count] = normal;
            areas[count] = length;
            count += 1;
        }
    };
    if (count < 2) return null;
    const first = std.mem.indexOfMax(f64, areas[0..count]);
    var second: ?usize = null;
    for (normals[0..count], 0..) |normal, i| {
        if (@abs(dot(normal, normals[first])) > 1e-6) continue;
        if (second == null or areas[i] > areas[second.?]) second = i;
    }
    const along = normals[first];
    const across = normals[second orelse return null];
    const unordered: [3]V3 = .{ along, across, cross(along, across) };
    const extent = extentIn(pieces, members, .{ .origin = origin, .axes = unordered });
    var order: [3]usize = .{ 0, 1, 2 };
    std.mem.sort(usize, &order, extent, struct {
        fn longer(sizes: V3, one: usize, other: usize) bool {
            return sizes[one] > sizes[other];
        }
    }.longer);
    const longest = unordered[order[0]];
    const middle = unordered[order[1]];
    return .{ .origin = origin, .axes = .{ longest, middle, cross(longest, middle) } };
}

/// as medidas da caixa reta em volta das peças, nos eixos do referencial
fn extentIn(pieces: []const Piece, members: []const usize, frame: Frame) V3 {
    var low: V3 = @splat(std.math.inf(f64));
    var high: V3 = @splat(-std.math.inf(f64));
    for (members) |member| for (pieces[member].triangles) |triangle| for (triangle.points) |point| {
        const local = frame.toLocal(point);
        for (0..3) |i| {
            low[i] = @min(low[i], local[i]);
            high[i] = @max(high[i], local[i]);
        }
    };
    return .{ high[0] - low[0], high[1] - low[1], high[2] - low[2] };
}

fn volumeIn(pieces: []const Piece, members: []const usize, frame: Frame) f64 {
    const extent = extentIn(pieces, members, frame);
    return extent[0] * extent[1] * extent[2];
}

fn cross(first: V3, second: V3) V3 {
    return .{ first[1] * second[2] - first[2] * second[1], first[2] * second[0] - first[0] * second[2], first[0] * second[1] - first[1] * second[0] };
}

/// a normal de um triângulo, com o comprimento de duas vezes a área dele
fn triangleNormal(points: [3]V3) V3 {
    const edge_one: V3 = .{ points[1][0] - points[0][0], points[1][1] - points[0][1], points[1][2] - points[0][2] };
    const edge_two: V3 = .{ points[2][0] - points[0][0], points[2][1] - points[0][1], points[2][2] - points[0][2] };
    return cross(edge_one, edge_two);
}

/// o referencial dos eixos principais: a origem no centro da superfície e os eixos principais dela (a análise de
/// componentes principais da casca, cada triângulo pesando pela área: os autovetores da covariância, do maior autovalor
/// para o menor). Pesar pela área faz a malha mais fina num lugar não puxar os eixos para lá
fn principalFrame(pieces: []const Piece, members: []const usize) Frame {
    var area_total: f64 = 0;
    var first_moment: V3 = .{ 0, 0, 0 };
    var second_moment: [3][3]f64 = @splat(@splat(0));
    for (members) |member| for (pieces[member].triangles) |triangle| {
        const points = triangle.points;
        const edge_one: V3 = .{ points[1][0] - points[0][0], points[1][1] - points[0][1], points[1][2] - points[0][2] };
        const edge_two: V3 = .{ points[2][0] - points[0][0], points[2][1] - points[0][1], points[2][2] - points[0][2] };
        const normal: V3 = .{ edge_one[1] * edge_two[2] - edge_one[2] * edge_two[1], edge_one[2] * edge_two[0] - edge_one[0] * edge_two[2], edge_one[0] * edge_two[1] - edge_one[1] * edge_two[0] };
        const area = 0.5 * @sqrt(dot(normal, normal));
        if (area == 0) continue;
        const center: V3 = .{ (points[0][0] + points[1][0] + points[2][0]) / 3, (points[0][1] + points[1][1] + points[2][1]) / 3, (points[0][2] + points[1][2] + points[2][2]) / 3 };
        area_total += area;
        for (0..3) |i| first_moment[i] += area * center[i];
        // o segundo momento de um triângulo cheio: A/12 (Σ vᵢ vᵢᵀ + 9 g gᵀ), g o centro
        for (0..3) |i| for (0..3) |j| {
            var sum: f64 = 9 * center[i] * center[j];
            for (points) |point| sum += point[i] * point[j];
            second_moment[i][j] += area / 12 * sum;
        };
    };
    if (area_total == 0) return .{ .origin = .{ 0, 0, 0 }, .axes = .{ .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 } } };
    var mean: V3 = undefined;
    for (0..3) |i| mean[i] = first_moment[i] / area_total;
    var covariance: [3][3]f64 = undefined;
    for (0..3) |i| for (0..3) |j| {
        covariance[i][j] = second_moment[i][j] / area_total - mean[i] * mean[j];
    };
    var values: [3]f64 = undefined;
    var vectors: [3][3]f64 = undefined;
    linalg.symEigen(3, &covariance, 3, &values, &vectors);
    var order: [3]usize = .{ 0, 1, 2 };
    std.mem.sort(usize, &order, values, struct {
        fn larger(eigenvalues: [3]f64, first: usize, second: usize) bool {
            return eigenvalues[first] > eigenvalues[second];
        }
    }.larger);
    var axes: [3]V3 = undefined;
    for (0..2) |k| axes[k] = .{ vectors[0][order[k]], vectors[1][order[k]], vectors[2][order[k]] };
    axes[2] = .{
        axes[0][1] * axes[1][2] - axes[0][2] * axes[1][1],
        axes[0][2] * axes[1][0] - axes[0][0] * axes[1][2],
        axes[0][0] * axes[1][1] - axes[0][1] * axes[1][0],
    };
    // o giro que dá o menor retângulo em volta da peça, primeiro no plano dos dois eixos maiores (os eixos principais de
    // uma peça trapezoidal, como uma EV, ficam tortos em relação às bordas dela), depois no plano da largura e da
    // espessura (num perfil arqueado, a espessura fica normal à corda, e não inclinada pelo arqueamento); o lado comprido
    // fica sempre no primeiro dos dois
    // a primeira volta procura no meio giro inteiro; as outras só acertam o que um giro mudou no plano do outro
    for (0..3) |round| {
        axes = bestTurn(pieces, members, mean, axes, 0, 1, round == 0);
        axes = bestTurn(pieces, members, mean, axes, 0, 2, round == 0);
        axes = bestTurn(pieces, members, mean, axes, 1, 2, round == 0);
    }
    return .{ .origin = mean, .axes = axes };
}

/// os eixos girados no plano de `first` e `second` até o retângulo em volta da peça nesse plano ficar com a menor área,
/// com o lado de `first` o mais comprido: de meio em meio grau (com `whole`) e, em volta do melhor, pela seção áurea
fn bestTurn(pieces: []const Piece, members: []const usize, mean: V3, axes: [3]V3, first: usize, second: usize, whole: bool) [3]V3 {
    var best_turn: f64 = 0;
    var best_area = std.math.inf(f64);
    const steps = 360;
    const step_size = std.math.pi / @as(f64, steps);
    for (0..if (whole) steps else 1) |step| {
        const angle = step_size * @as(f64, @floatFromInt(step));
        const area = areaTurned(pieces, members, mean, axes, first, second, angle) orelse continue;
        if (area < best_area * (1 - 1e-6)) {
            best_area = area;
            best_turn = angle;
        }
    }
    var low = best_turn - step_size;
    var high = best_turn + step_size;
    const golden = 0.5 * (@sqrt(5.0) - 1);
    for (0..30) |_| {
        const left = high - golden * (high - low);
        const right = low + golden * (high - low);
        const left_area = areaTurned(pieces, members, mean, axes, first, second, left) orelse std.math.inf(f64);
        const right_area = areaTurned(pieces, members, mean, axes, first, second, right) orelse std.math.inf(f64);
        if (left_area < right_area) high = right else low = left;
    }
    const middle = 0.5 * (low + high);
    const refined = areaTurned(pieces, members, mean, axes, first, second, middle) orelse std.math.inf(f64);
    return turnAxes(axes, first, second, if (refined < best_area) middle else best_turn);
}

/// a área do retângulo em volta da peça no plano de dois eixos girados de `angle`; null: o lado de `first` não é o maior
fn areaTurned(pieces: []const Piece, members: []const usize, mean: V3, axes: [3]V3, first: usize, second: usize, angle: f64) ?f64 {
    const turned = turnAxes(axes, first, second, angle);
    var low: [2]f64 = @splat(std.math.inf(f64));
    var high: [2]f64 = @splat(-std.math.inf(f64));
    for (members) |member| for (pieces[member].triangles) |triangle| for (triangle.points) |point| {
        const offset: V3 = .{ point[0] - mean[0], point[1] - mean[1], point[2] - mean[2] };
        for ([2]usize{ first, second }, 0..) |axis, k| {
            const along = dot(offset, turned[axis]);
            low[k] = @min(low[k], along);
            high[k] = @max(high[k], along);
        }
    };
    const extent: [2]f64 = .{ high[0] - low[0], high[1] - low[1] };
    return if (extent[0] + 1e-9 < extent[1]) null else extent[0] * extent[1];
}

/// os eixos girados de `angle` no plano de `first` e `second` (`first` vai para `second`); o terceiro fica
fn turnAxes(axes: [3]V3, first: usize, second: usize, angle: f64) [3]V3 {
    const cosine = @cos(angle);
    const sine = @sin(angle);
    var turned = axes;
    for (0..3) |i| {
        turned[first][i] = cosine * axes[first][i] + sine * axes[second][i];
        turned[second][i] = -sine * axes[first][i] + cosine * axes[second][i];
    }
    return turned;
}

/// a forma de um conjunto de peças no referencial `frame`: colunas no plano dos dois eixos mais compridos, cada uma com
/// as faixas de altura que a peça ocupa ali. As linhas da grade passam pelos vértices da peça quando eles são poucos
/// (chapas: a forma sai exata), e na largura as colunas são mais estreitas onde a casca é mais inclinada (o bordo de
/// ataque de um perfil), até `rise` de subida em cada uma; com vértices demais, são iguais: `slices` ao longo do eixo
/// comprido e 6 `slices` na largura. Cada sólido fechado (`Triangle.part`) enche a coluna de onde
/// começa até onde acaba, e o vão entre dois sólidos fica livre; de um corpo oco só a casca ocupa lugar. Colunas
/// vizinhas quase iguais (até `join_tolerance` a mais) viram uma caixa só
pub fn boxesOf(memory: std.mem.Allocator, pieces: []const Piece, members: []const usize, frame: Frame, slices: u32) ![]packing.Box {
    const rows = try gridLines(memory, pieces, members, frame, 0, @max(slices, 1));
    const columns = try gridLines(memory, pieces, members, frame, 1, 6 * @max(slices, 1));
    if (rows.len < 2 or columns.len < 2) return &.{};
    const row_count = rows.len - 1;
    const column_count = columns.len - 1;
    const cells = row_count * column_count;
    const bands = try memory.alloc(std.ArrayList([2]f64), cells);
    @memset(bands, .empty);
    // de onde até onde vai o sólido da vez em cada coluna
    const bottom = try memory.alloc(f64, cells);
    const top = try memory.alloc(f64, cells);
    @memset(bottom, std.math.inf(f64));
    @memset(top, -std.math.inf(f64));
    var touched: std.ArrayList(usize) = .empty;
    for (members) |member| {
        const piece = pieces[member];
        for (piece.triangles, 0..) |triangle, index| {
            var corners: [3]V3 = undefined;
            for (triangle.points, &corners) |point, *corner| corner.* = frame.toLocal(point);
            // as tampas das pontas (normal ao longo do eixo comprido) ficam de fora: a casca dos lados já dá a seção ali,
            // e uma tampa de perfil arqueado triangulada em leque sai para fora do contorno e engorda a coluna inteira
            const normal = triangleNormal(corners);
            const normal_length = @sqrt(dot(normal, normal));
            if (piece.wall > 0 or normal_length == 0 or @abs(normal[0]) <= 0.95 * normal_length) {
                const row_range = linesTouched(rows, corners, 0);
                const column_range = linesTouched(columns, corners, 1);
                for (row_range[0]..row_range[1]) |row| for (column_range[0]..column_range[1]) |column| {
                    const height = heightOver(corners, .{ rows[row], rows[row + 1] }, .{ columns[column], columns[column + 1] }) orelse continue;
                    const cell = row * column_count + column;
                    if (piece.wall > 0) {
                        try bands[cell].append(memory, .{ height[0] - piece.wall, height[1] + piece.wall });
                        continue;
                    }
                    if (bottom[cell] > top[cell]) try touched.append(memory, cell);
                    bottom[cell] = @min(bottom[cell], height[0]);
                    top[cell] = @max(top[cell], height[1]);
                };
            }
            if (index + 1 < piece.triangles.len and piece.triangles[index + 1].part == triangle.part) continue;
            for (touched.items) |cell| { // o sólido acabou: as faixas dele entram nas colunas
                try bands[cell].append(memory, .{ bottom[cell], top[cell] });
                bottom[cell] = std.math.inf(f64);
                top[cell] = -std.math.inf(f64);
            }
            touched.clearRetainingCapacity();
        }
    }
    for (bands) |*band| joinBands(band);
    // as colunas, juntando ao longo do eixo mais comprido as faixas que têm a mesma espessura
    var boxes: std.ArrayList(packing.Box) = .empty;
    var open: std.ArrayList(struct { box: packing.Box, row: usize }) = .empty;
    for (0..column_count) |column| {
        open.clearRetainingCapacity();
        for (0..row_count) |row| {
            for (bands[row * column_count + column].items) |band| {
                const box: packing.Box = .{
                    .low = .{ rows[row], columns[column], band[0] },
                    .size = .{ rows[row + 1] - rows[row], columns[column + 1] - columns[column], band[1] - band[0] },
                };
                for (open.items) |*current| {
                    if (current.row + 1 != row) continue;
                    const joined = joinedThickness(current.box, box) orelse continue;
                    current.box.size[0] += box.size[0];
                    current.box.low[2] = joined[0];
                    current.box.size[2] = joined[1];
                    current.row = row;
                    break;
                } else try open.append(memory, .{ .box = box, .row = row });
            }
            // as que não continuaram nesta fatia estão prontas
            var kept: usize = 0;
            for (open.items) |entry| {
                if (entry.row == row) {
                    open.items[kept] = entry;
                    kept += 1;
                } else try boxes.append(memory, entry.box);
            }
            open.items.len = kept;
        }
        for (open.items) |entry| try boxes.append(memory, entry.box);
    }
    // as colunas vizinhas iguais (mesma faixa no eixo comprido e a mesma espessura) viram uma
    var merged: std.ArrayList(packing.Box) = .empty;
    for (boxes.items) |box| {
        for (merged.items) |*existing| {
            const neighbour = @abs(existing.low[0] - box.low[0]) < 1e-9 and @abs(existing.size[0] - box.size[0]) < 1e-9 and @abs(existing.low[1] + existing.size[1] - box.low[1]) < 1e-9;
            if (!neighbour) continue;
            if (joinedThickness(existing.*, box)) |joined| {
                existing.size[1] += box.size[1];
                existing.low[2] = joined[0];
                existing.size[2] = joined[1];
                break;
            }
        } else try merged.append(memory, box);
    }
    return merged.items;
}

/// até quantas linhas a grade segue os vértices da peça
const max_vertex_lines = 64;
/// quanto a casca pode subir dentro de uma coluna (m) e a coluna mais estreita que vale a pena (m)
const rise = 0.5e-3;
const narrowest = 0.5e-3;
/// o comprimento e a largura da menor parte numa peça curva (m)
const shortest = [2]f64{ 15.0e-3, 1.5e-3 };
/// dois vértices a menos disto (m) um do outro são o mesmo; um toque menor que isto na borda de uma coluna não conta
const touch = 2.0e-5;

/// as linhas da grade ao longo de um eixo: pelos vértices, com os vãos divididos até `uniform` partes do comprimento, ou
/// `uniform` partes iguais quando os vértices são muitos
fn gridLines(memory: std.mem.Allocator, pieces: []const Piece, members: []const usize, frame: Frame, axis: usize, uniform: usize) ![]f64 {
    var values: std.ArrayList(f64) = .empty;
    for (members) |member| for (pieces[member].triangles) |triangle| for (triangle.points) |point| try values.append(memory, frame.toLocal(point)[axis]);
    if (values.items.len == 0) return &.{};
    std.mem.sort(f64, values.items, {}, std.sort.asc(f64));
    var kept: usize = 1;
    for (values.items[1..]) |value| {
        if (value - values.items[kept - 1] < touch) continue;
        values.items[kept] = value;
        kept += 1;
    }
    const low = values.items[0];
    const high = @max(values.items[values.items.len - 1], low + touch);
    const largest = (high - low) / @as(f64, @floatFromInt(uniform));
    var lines: std.ArrayList(f64) = .empty;
    try lines.append(memory, low);
    if (kept < 2 or kept > max_vertex_lines) {
        // uma peça pequena não precisa de tantas partes quanto um painel
        const parts = @min(@as(f64, @floatFromInt(uniform)), @ceil((high - low) / shortest[axis]));
        try divide(memory, &lines, low, high, @intFromFloat(parts));
        return lines.items;
    }
    const vertices = values.items[0..kept];
    const slopes = try memory.alloc(f64, kept - 1); // a maior inclinação da casca em cada vão (altura por largura)
    @memset(slopes, 0);
    if (axis == 1) for (members) |member| for (pieces[member].triangles) |triangle| {
        var corners: [3]V3 = undefined;
        for (triangle.points, &corners) |point, *corner| corner.* = frame.toLocal(point);
        const normal = triangleNormal(corners);
        if (@abs(normal[2]) <= 1e-3 * @sqrt(dot(normal, normal))) continue; // uma parede em pé não tem altura a dividir
        const slope = @abs(normal[1] / normal[2]);
        const range = linesTouched(vertices, corners, axis);
        for (slopes[range[0]..range[1]]) |*steepest| steepest.* = @max(steepest.*, slope);
    };
    for (vertices[0 .. kept - 1], vertices[1..kept], slopes) |from, to, slope| {
        const width = to - from;
        const by_height = @min(width * slope / rise, width / narrowest);
        try divide(memory, &lines, from, to, @intFromFloat(@ceil(@max(width / largest, by_height) - 1e-9)));
    }
    return lines.items;
}

/// `parts` linhas igualmente espaçadas depois de `from`, a última em `to`
fn divide(memory: std.mem.Allocator, lines: *std.ArrayList(f64), from: f64, to: f64, parts: usize) !void {
    const count = @max(parts, 1);
    for (1..count + 1) |k| try lines.append(memory, from + (to - from) * @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(count)));
}

/// as faixas da grade (da primeira até antes da última) que um triângulo pode tocar
fn linesTouched(lines: []const f64, corners: [3]V3, axis: usize) [2]usize {
    const low = @min(corners[0][axis], corners[1][axis], corners[2][axis]);
    const high = @max(corners[0][axis], corners[1][axis], corners[2][axis]);
    var first: usize = 0;
    while (first + 2 < lines.len and lines[first + 1] < low) first += 1;
    var last = first + 1;
    while (last + 1 < lines.len and lines[last] < high) last += 1;
    return .{ first, last };
}

/// de que altura até que altura um triângulo passa sobre o retângulo da coluna: o triângulo cortado nos quatro lados
/// dele (Sutherland e Hodgman 1974); null: não passa
fn heightOver(corners: [3]V3, along: [2]f64, across: [2]f64) ?[2]f64 {
    var polygon: Polygon = .{};
    for (corners) |corner| polygon.push(corner);
    for ([2][2]f64{ along, across }, 0..) |range, axis| {
        const margin = @min(touch, 0.25 * (range[1] - range[0]));
        var direction: V3 = @splat(0);
        direction[axis] = 1;
        const plan: Cutting = .{ .bounds = &.{}, .origin = @splat(0), .direction = direction };
        polygon = polygon.keep(plan, range[0] + margin, true);
        polygon = polygon.keep(plan, range[1] - margin, false);
        if (polygon.count == 0) return null;
    }
    var height: [2]f64 = .{ std.math.inf(f64), -std.math.inf(f64) };
    for (polygon.points[0..polygon.count]) |point| height = .{ @min(height[0], point[2]), @max(height[1], point[2]) };
    return height;
}

/// junta as faixas de uma coluna que se tocam ou se cruzam
fn joinBands(band: *std.ArrayList([2]f64)) void {
    if (band.items.len < 2) return;
    std.mem.sort([2]f64, band.items, {}, struct {
        fn lower(_: void, one: [2]f64, other: [2]f64) bool {
            return one[0] < other[0];
        }
    }.lower);
    var kept: usize = 1;
    for (band.items[1..]) |next| {
        const last = &band.items[kept - 1];
        if (next[0] <= last[1] + 1e-4) {
            last[1] = @max(last[1], next[1]);
        } else {
            band.items[kept] = next;
            kept += 1;
        }
    }
    band.items.len = kept;
}

/// quanto uma caixa pode engordar para virar uma só com a vizinha (m): juntar só cresce a forma, nunca a corta
const join_tolerance = 0.3e-3;

/// a faixa (de baixo, espessura) de duas colunas juntas, se nenhuma das duas engorda mais que `join_tolerance`
fn joinedThickness(first: packing.Box, second: packing.Box) ?[2]f64 {
    const bottom = @min(first.low[2], second.low[2]);
    const thickness = @max(first.high()[2], second.high()[2]) - bottom;
    if (thickness - first.size[2] > join_tolerance or thickness - second.size[2] > join_tolerance) return null;
    return .{ bottom, thickness };
}

/// os grupos rígidos: as peças ligadas por uniões fixas (`model.Joint`, pelos nomes) viram um grupo só, pela
/// união-busca. Com `all_removable`, cada peça é um grupo. Devolve o grupo de cada peça (0, 1, 2... na ordem das peças)
pub fn groupsOf(memory: std.mem.Allocator, pieces: []const Piece, joints: []const model.Joint, all_removable: bool) ![]usize {
    const parent = try memory.alloc(usize, pieces.len);
    for (parent, 0..) |*slot, i| slot.* = i;
    if (!all_removable) for (joints) |joint| {
        if (joint.kind != .fixed) continue;
        const first = find(pieces, joint.first) orelse continue;
        const second = find(pieces, joint.second) orelse continue;
        const first_root = root(parent, first);
        const second_root = root(parent, second);
        if (first_root != second_root) parent[@max(first_root, second_root)] = @min(first_root, second_root);
    };
    const group = try memory.alloc(usize, pieces.len);
    var count: usize = 0;
    const numbering = try memory.alloc(?usize, pieces.len);
    @memset(numbering, null);
    for (0..pieces.len) |i| {
        const top = root(parent, i);
        if (numbering[top] == null) {
            numbering[top] = count;
            count += 1;
        }
        group[i] = numbering[top].?;
    }
    return group;
}

fn find(pieces: []const Piece, name: []const u8) ?usize {
    for (pieces, 0..) |piece, i| if (std.mem.eql(u8, piece.name, name)) return i;
    return null;
}

fn root(parent: []usize, start: usize) usize {
    var node = start;
    while (parent[node] != node) node = parent[node];
    return node;
}

test "uma união fixa junta duas peças; tudo desmontável separa de novo" {
    const pieces = [_]Piece{ .{ .name = "asa", .triangles = &.{} }, .{ .name = "EH", .triangles = &.{} }, .{ .name = "EV", .triangles = &.{} } };
    const joints = [_]model.Joint{.{ .first = "EV", .second = "EH" }};
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualSlices(usize, &.{ 0, 1, 1 }, try groupsOf(arena.allocator(), &pieces, &joints, false));
    try std.testing.expectEqualSlices(usize, &.{ 0, 1, 2 }, try groupsOf(arena.allocator(), &pieces, &joints, true));
}

test "uma placa inclinada vira uma caixa fina no referencial dela" {
    // um quadrado de 1 × 0,3 girado 10° em torno de x (como uma asa com diedro): no referencial, a espessura é zero
    const angle = std.math.degreesToRadians(10.0);
    const corner = struct {
        fn at(span: f64, chord: f64, turn: f64) V3 {
            return .{ -chord, span * @cos(turn), -span * @sin(turn) };
        }
    };
    const triangles = [_]Triangle{
        .{ .points = .{ corner.at(0, 0, angle), corner.at(1, 0, angle), corner.at(1, 0.3, angle) }, .color = .wing },
        .{ .points = .{ corner.at(0, 0, angle), corner.at(1, 0.3, angle), corner.at(0, 0.3, angle) }, .color = .wing },
    };
    const pieces = [_]Piece{.{ .name = "placa", .triangles = &triangles }};
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const frame = frameOf(&pieces, &.{0});
    const boxes = try boxesOf(arena.allocator(), &pieces, &.{0}, frame, 4);
    try std.testing.expectEqual(@as(usize, 1), boxes.len); // as quatro fatias iguais viram uma
    try std.testing.expectApproxEqAbs(@as(f64, 1), boxes[0].size[0], 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 0.3), boxes[0].size[1], 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 0), boxes[0].size[2], 1e-9);
}

test "uma peça oca deixa o vão livre: as colunas do meio viram duas, a de cima e a de baixo" {
    // uma caixa de 0,3 × 0,1 × 0,1 m com as seis faces, oca com parede de 5 mm
    var triangles: std.ArrayList(Triangle) = .empty;
    defer triangles.deinit(std.testing.allocator);
    const size: V3 = .{ 0.3, 0.1, 0.1 };
    for (0..3) |axis| for ([2]f64{ 0, 1 }) |side| {
        const first = (axis + 1) % 3;
        const second = (axis + 2) % 3;
        var corners: [4]V3 = undefined;
        for (&corners, 0..) |*corner, k| {
            corner.*[axis] = side * size[axis];
            corner.*[first] = if (k == 1 or k == 2) size[first] else 0;
            corner.*[second] = if (k >= 2) size[second] else 0;
        }
        try triangles.append(std.testing.allocator, .{ .points = .{ corners[0], corners[1], corners[2] }, .color = .fuselage });
        try triangles.append(std.testing.allocator, .{ .points = .{ corners[0], corners[2], corners[3] }, .color = .fuselage });
    };
    const pieces = [_]Piece{.{ .name = "gaiola", .triangles = triangles.items, .wall = 0.005 }};
    const frame = frameOf(&pieces, &.{0});
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const boxes = try boxesOf(arena.allocator(), &pieces, &.{0}, frame, 6);
    // o volume ocupado é só a casca: bem menos que a caixa cheia
    var volume: f64 = 0;
    for (boxes) |box| volume += box.volume();
    try std.testing.expect(volume < 0.5 * size[0] * size[1] * size[2]);
    // e uma peça de 0,25 × 0,07 × 0,07 cabe no vão
    const inner: packing.Item = .{ .boxes = &.{.{ .low = .{ 0, 0, 0 }, .size = .{ 0.25, 0.07, 0.07 } }} };
    const shell: packing.Item = .{ .boxes = boxes };
    var report: packing.Report = .{};
    _ = try packing.pack(arena.allocator(), &.{ shell, inner }, .{ .container = .{ 0.31, 0.11, 0.11 } }, &report);
}

