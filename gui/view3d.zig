//! Vista 3D dentro de um cartão, com as mesmas ideias da vista do aerosim em Python (`aerosim/gui/widgets/view3d.py`
//! e `load_view.py`): as superfícies na cor do tipo delas (asa azul, profundor verde, leme roxo...), sombreadas dos
//! dois lados por uma luz fixa, as arestas das faixas, os vetores de carga, o chão quadriculado e os eixos do corpo.
//! O 3D é desenhado numa textura do tamanho do cartão e colado na tela; arrastar com o mouse gira, a roda aproxima.
//!
//! As coordenadas que entram são as do corpo (x para a frente, y para a direita, z para baixo), em metros; a vista
//! converte para o raylib (y para cima).
const std = @import("std");
const rl = @import("raylib");
const theme = @import("theme.zig");
const widgets = @import("widgets.zig");

/// um ponto ou vetor no corpo (m)
pub const Body = [3]f64;

/// as cores de cada tipo de peça, as mesmas de `COLORS` em `aerosim/gui/widgets/view3d.py`
pub const Kind = enum { wing, htail, vtail, control, device, fuselage, boom, motor };

/// a cor de um tipo de peça
pub fn kindColor(kind: Kind) rl.Color {
    return switch (kind) {
        .wing => fraction(0.30, 0.55, 0.85),
        .htail => fraction(0.35, 0.70, 0.45),
        .vtail => fraction(0.55, 0.45, 0.80),
        .control => fraction(0.95, 0.65, 0.15),
        .device => fraction(0.20, 0.62, 0.62),
        .fuselage => fraction(0.75, 0.75, 0.78),
        .boom => fraction(0.40, 0.40, 0.42),
        .motor => fraction(0.85, 0.25, 0.25),
    };
}

/// a cor de uma peça pelo nome do tipo, a tabela `COLORS` inteira de `aerosim/gui/widgets/view3d.py` (com a
/// transparência do disco da hélice e do tanque); um tipo desconhecido sai cinza
pub fn colorByName(kind: []const u8) rl.Color {
    if (std.meta.stringToEnum(Kind, kind)) |known| return kindColor(known);
    const table = [_]struct { name: []const u8, rgba: [4]f32 }{
        .{ .name = "propdisk", .rgba = .{ 0.9, 0.3, 0.3, 0.25 } },
        .{ .name = "tank", .rgba = .{ 0.6, 0.85, 0.95, 0.25 } },
        .{ .name = "liquid", .rgba = .{ 0.15, 0.45, 0.95, 0.75 } },
        .{ .name = "payload", .rgba = .{ 0.55, 0.35, 0.15, 1 } },
        .{ .name = "ballast", .rgba = .{ 0.25, 0.25, 0.28, 1 } },
        .{ .name = "wheel", .rgba = .{ 0.1, 0.1, 0.1, 1 } },
        .{ .name = "strut", .rgba = .{ 0.3, 0.3, 0.3, 1 } },
    };
    for (table) |entry| if (std.mem.eql(u8, entry.name, kind)) {
        var color = fraction(entry.rgba[0], entry.rgba[1], entry.rgba[2]);
        color.a = @intFromFloat(entry.rgba[3] * 255);
        return color;
    };
    return fraction(0.7, 0.7, 0.7);
}

/// a cor de um valor `t` (0 a 1) num mapa de campo, como os da vista de cargas em Python (`load_view.py`): o "turbo"
/// do Google (Mikhailov, 2019) por um polinômio de quinto grau que circula com ele (a conferir contra a tabela do
/// turbo) ou, com sinal, um mapa divergente azul–cinza–vermelho no lugar do CET-D1 (a conferir contra a tabela do CET)
pub fn fieldColor(value: f64, signed: bool) rl.Color {
    const t = std.math.clamp(value, 0, 1);
    if (signed) {
        const blue = [3]f64{ 0.13, 0.40, 0.93 };
        const middle = [3]f64{ 0.86, 0.86, 0.86 };
        const red = [3]f64{ 0.90, 0.18, 0.15 };
        const from = if (t < 0.5) blue else middle;
        const to = if (t < 0.5) middle else red;
        const s = if (t < 0.5) t * 2 else (t - 0.5) * 2;
        return fraction(@floatCast(from[0] + (to[0] - from[0]) * s), @floatCast(from[1] + (to[1] - from[1]) * s), @floatCast(from[2] + (to[2] - from[2]) * s));
    }
    const red = 0.13572138 + t * (4.61539260 + t * (-42.66032258 + t * (132.13108234 + t * (-152.94239396 + t * 59.28637943))));
    const green = 0.09140261 + t * (2.19418839 + t * (4.84296658 + t * (-14.18503333 + t * (4.27729857 + t * 2.82956604))));
    const blue = 0.10667330 + t * (12.64194608 + t * (-60.58204836 + t * (110.36276771 + t * (-89.90310912 + t * 27.34824973))));
    return fraction(@floatCast(std.math.clamp(red, 0, 1)), @floatCast(std.math.clamp(green, 0, 1)), @floatCast(std.math.clamp(blue, 0, 1)));
}

/// cor a partir de frações de 0 a 1 (como no pyqtgraph)
pub fn fraction(red: f32, green: f32, blue: f32) rl.Color {
    return .{ .r = @intFromFloat(red * 255), .g = @intFromFloat(green * 255), .b = @intFromFloat(blue * 255), .a = 255 };
}

/// a cor da camada "sustentação" da vista de cargas (`aerosim/aero/span_loads.py`)
pub fn liftColor() rl.Color {
    return fraction(0.05, 0.45, 0.15);
}

/// corpo → raylib: x do raylib = y do corpo, y do raylib = −z (para cima), z do raylib = −x
pub fn toWorld(point: Body) rl.Vector3 {
    return .{ .x = @floatCast(point[1]), .y = @floatCast(-point[2]), .z = @floatCast(-point[0]) };
}

// a luz da vista em Python, (0.4, −0.5, 0.75) no OpenGL dela, que no corpo é (0.4, 0.5, −0.75)
const light: Body = .{ 0.4 / 0.98742, 0.5 / 0.98742, -0.75 / 0.98742 };

const max_labels = 8;

const Label = struct {
    position: rl.Vector3,
    text: [:0]const u8,
    color: rl.Color,
};

pub const View = struct {
    texture: ?rl.RenderTexture2D = null,
    azimuth: f32 = -130, // graus, como a câmera da vista em Python
    elevation: f32 = 22,
    zoom: f32 = 1,
    orthographic: bool = false, // vista de cima sem perspectiva (as distâncias em escala)
    dragging: bool = false,
    camera: rl.Camera3D = undefined,
    labels: [max_labels]Label = undefined,
    label_count: usize = 0,

    /// libera a textura
    pub fn deinit(view: *View) void {
        if (view.texture) |texture| rl.unloadRenderTexture(texture);
        view.texture = null;
    }

    /// arrastar dentro de `rect` gira, a roda aproxima (e não rola a página); chamar antes de quem usa a roda
    pub fn handleInput(view: *View, ui: *widgets.Ui, rect: rl.Rectangle) void {
        if (ui.clicked and !ui.click_taken and ui.hovering(rect)) view.dragging = true;
        if (!rl.isMouseButtonDown(.left)) view.dragging = false;
        if (view.dragging) {
            const delta = rl.getMouseDelta();
            view.azimuth -= delta.x * 0.4;
            view.elevation = std.math.clamp(view.elevation + delta.y * 0.4, -85, 85);
        }
        if (ui.hovering(rect) and ui.wheel != 0) {
            view.zoom = std.math.clamp(view.zoom * std.math.pow(f32, 0.9, ui.wheel), 0.2, 5);
            ui.wheel = 0;
        }
    }

    /// começa a desenhar o 3D na textura do tamanho de `rect`, com a câmera olhando para `center` a uma distância
    /// que mostra uma cena de tamanho `size` (m); devolve falso se o retângulo é pequeno demais
    pub fn begin(view: *View, rect: rl.Rectangle, center: Body, size: f64) bool {
        // a textura tem os pixels da tela (no celular, `display_scale` vezes o retângulo), para o 3D não sair borrado
        const width: i32 = @intFromFloat(@max(rect.width * theme.display_scale, 0));
        const height: i32 = @intFromFloat(@max(rect.height * theme.display_scale, 0));
        if (width < 8 or height < 8) return false;
        if (view.texture) |texture| {
            if (texture.texture.width != width or texture.texture.height != height) view.deinit();
        }
        if (view.texture == null) view.texture = rl.loadRenderTexture(width, height) catch return false;
        // a câmera na direção (azimute, elevação) do OpenGL da vista em Python, passada para o corpo
        const azimuth = std.math.degreesToRadians(view.azimuth);
        const elevation = std.math.degreesToRadians(view.elevation);
        const direction: Body = .{ @cos(elevation) * @cos(azimuth), -@cos(elevation) * @sin(azimuth), -@sin(elevation) };
        const distance = 1.25 * size * view.zoom;
        const target = toWorld(center);
        const offset = toWorld(.{ direction[0] * distance, direction[1] * distance, direction[2] * distance });
        view.camera = .{
            .position = .{ .x = target.x + offset.x, .y = target.y + offset.y, .z = target.z + offset.z },
            .target = target,
            .up = .{ .x = 0, .y = 1, .z = 0 },
            .fovy = if (view.orthographic) @floatCast(1.15 * size * view.zoom) else 35,
            .projection = if (view.orthographic) .orthographic else .perspective,
        };
        view.label_count = 0;
        rl.beginTextureMode(view.texture.?);
        rl.clearBackground(theme.colors.background); // o fundo do 3D da GUI e do AeroDrive
        rl.beginMode3D(view.camera);
        return true;
    }

    /// termina o 3D (depois de `begin`)
    pub fn end(view: *View) void {
        _ = view;
        rl.endMode3D();
        rl.endTextureMode();
        widgets.restoreDisplayScale();
    }

    /// guarda um texto preso a um ponto do 3D (escrito por cima em `blit`)
    pub fn label(view: *View, position: Body, text: [:0]const u8, color: rl.Color) void {
        if (view.label_count == max_labels) return;
        view.labels[view.label_count] = .{ .position = toWorld(position), .text = text, .color = color };
        view.label_count += 1;
    }

    /// onde o ponto `point` aparece na imagem colada em `rect` (pixels da tela); nulo se ele fica atrás da câmera
    pub fn project(view: *const View, point: Body, rect: rl.Rectangle) ?rl.Vector2 {
        const target = view.texture orelse return null;
        const world = toWorld(point);
        const eye = view.camera.position;
        const look = view.camera.target;
        const ahead = (world.x - eye.x) * (look.x - eye.x) + (world.y - eye.y) * (look.y - eye.y) + (world.z - eye.z) * (look.z - eye.z);
        if (!view.orthographic and ahead <= 0) return null;
        const at = rl.getWorldToScreenEx(world, view.camera, target.texture.width, target.texture.height);
        return .{ .x = rect.x + at.x / theme.display_scale, .y = rect.y + at.y / theme.display_scale };
    }

    /// o raio do olho pelo ponto `point` da tela (a imagem colada em `rect`), nos eixos do corpo: a origem e a direção
    /// (unitária). Serve para saber qual peça está embaixo do mouse
    pub fn ray(view: *const View, point: rl.Vector2, rect: rl.Rectangle) ?[2]Body {
        const target = view.texture orelse return null;
        const world = rl.getScreenToWorldRayEx(.{ .x = (point.x - rect.x) * theme.display_scale, .y = (point.y - rect.y) * theme.display_scale }, view.camera, target.texture.width, target.texture.height);
        return .{ toBody(world.position), toBody(world.direction) };
    }

    /// as direções da tela no corpo: para a direita e para cima (unitárias), para arrastar uma peça no plano da tela
    pub fn screenAxes(view: *const View) [2]Body {
        const eye = toBody(view.camera.position);
        const look = toBody(view.camera.target);
        const ahead = normalized(subtract(look, eye));
        const up_world: Body = .{ 0, 0, -1 }; // o "para cima" da câmera (y do raylib) é −z do corpo
        const right = normalized(cross(ahead, up_world));
        const up = cross(right, ahead);
        return .{ right, up };
    }

    /// quantos metros vale um pixel da tela a `depth` metros do olho (na vista em escala, o mesmo em toda parte)
    pub fn metersPerPixel(view: *const View, rect: rl.Rectangle, depth: f64) f64 {
        const height: f64 = @max(rect.height, 1);
        if (view.orthographic) return view.camera.fovy / height;
        return 2 * depth * @tan(std.math.degreesToRadians(@as(f64, view.camera.fovy)) / 2) / height;
    }

    /// a distância do olho até o ponto `point` do corpo
    pub fn depthOf(view: *const View, point: Body) f64 {
        const eye = toBody(view.camera.position);
        const offset = subtract(point, eye);
        return @sqrt(offset[0] * offset[0] + offset[1] * offset[1] + offset[2] * offset[2]);
    }

    /// cola a imagem em `rect` e escreve os textos
    pub fn blit(view: *const View, ui: *widgets.Ui, rect: rl.Rectangle) void {
        const target = view.texture orelse return;
        const texture = target.texture;
        const source: rl.Rectangle = .{ .x = 0, .y = 0, .width = @floatFromInt(texture.width), .height = @floatFromInt(-texture.height) };
        if (theme.display_scale == 1) {
            rl.drawTextureRec(texture, source, .{ .x = rect.x, .y = rect.y }, .white);
        } else {
            const scale = theme.display_scale;
            const shown: rl.Rectangle = .{ .x = rect.x, .y = rect.y, .width = source.width / scale, .height = -source.height / scale };
            rl.drawTexturePro(texture, source, shown, .{ .x = 0, .y = 0 }, 0, .white);
        }
        // os textos ficam dentro da vista: um ponto fora dela não escreve por cima do que está ao lado
        ui.pushClip(rect);
        defer ui.popClip();
        for (view.labels[0..view.label_count]) |item| {
            const at = rl.getWorldToScreenEx(item.position, view.camera, texture.width, texture.height);
            theme.text(ui.fonts.regular, item.text, rect.x + at.x / theme.display_scale, rect.y + at.y / theme.display_scale - 7, 13, item.color);
        }
    }
};

/// do raylib (y para cima) para o corpo: a volta de `toWorld`
pub fn toBody(point: rl.Vector3) Body {
    return .{ -@as(f64, point.z), @as(f64, point.x), -@as(f64, point.y) };
}

fn normalized(vector: Body) Body {
    const length = @sqrt(vector[0] * vector[0] + vector[1] * vector[1] + vector[2] * vector[2]);
    if (!(length > 0)) return vector;
    return .{ vector[0] / length, vector[1] / length, vector[2] / length };
}

fn subtract(a: Body, b: Body) Body {
    return .{ a[0] - b[0], a[1] - b[1], a[2] - b[2] };
}

fn cross(a: Body, b: Body) Body {
    return .{ a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] };
}

fn scaled(color: rl.Color, factor: f64) rl.Color {
    const f: f32 = @floatCast(@min(factor, 1));
    return .{ .r = @intFromFloat(@as(f32, @floatFromInt(color.r)) * f), .g = @intFromFloat(@as(f32, @floatFromInt(color.g)) * f), .b = @intFromFloat(@as(f32, @floatFromInt(color.b)) * f), .a = color.a };
}

/// a cor de um triângulo com a sombra da vista em Python: cor × (0,45 + 0,6 |n·luz|)
pub fn shaded(a: Body, b: Body, c: Body, color: rl.Color) rl.Color {
    const normal = cross(subtract(b, a), subtract(c, a));
    const length = @sqrt(normal[0] * normal[0] + normal[1] * normal[1] + normal[2] * normal[2]);
    const facing = if (length > 0) @abs(normal[0] * light[0] + normal[1] * light[1] + normal[2] * light[2]) / length else 1;
    return scaled(color, 0.45 + 0.6 * facing);
}

/// triângulo já sombreado, visto dos dois lados
pub fn triangle(a: Body, b: Body, c: Body, color: rl.Color) void {
    const wa = toWorld(a);
    const wb = toWorld(b);
    const wc = toWorld(c);
    rl.drawTriangle3D(wa, wb, wc, color);
    rl.drawTriangle3D(wa, wc, wb, color);
}

/// triângulo com uma cor por vértice (o raylib interpola entre elas), dos dois lados: o `smooth=True` com
/// `vertexColors` da vista de cargas em Python
pub fn gradientTriangle(a: Body, b: Body, c: Body, color_a: rl.Color, color_b: rl.Color, color_c: rl.Color) void {
    const corners = [3]rl.Vector3{ toWorld(a), toWorld(b), toWorld(c) };
    const colors = [3]rl.Color{ color_a, color_b, color_c };
    rl.gl.rlBegin(rl.gl.rl_triangles);
    for ([2][3]usize{ .{ 0, 1, 2 }, .{ 0, 2, 1 } }) |order| for (order) |k| {
        rl.gl.rlColor4ub(colors[k].r, colors[k].g, colors[k].b, colors[k].a);
        rl.gl.rlVertex3f(corners[k].x, corners[k].y, corners[k].z);
    };
    rl.gl.rlEnd();
}

/// `gradientTriangle` com a sombra de `shaded`: o volume das superfícies com espessura
pub fn litTriangle(a: Body, b: Body, c: Body, color_a: rl.Color, color_b: rl.Color, color_c: rl.Color) void {
    gradientTriangle(a, b, c, shaded(a, b, c, color_a), shaded(a, b, c, color_b), shaded(a, b, c, color_c));
}

/// quadrilátero plano `a b c d` sombreado dos dois lados como no shader `aero_twosided` da vista em Python:
/// cor × (0,45 + 0,6 |n·luz|)
pub fn quad(a: Body, b: Body, c: Body, d: Body, color: rl.Color) void {
    const normal = cross(subtract(c, a), subtract(d, b));
    const length = @sqrt(normal[0] * normal[0] + normal[1] * normal[1] + normal[2] * normal[2]);
    const facing = if (length > 0) @abs(normal[0] * light[0] + normal[1] * light[1] + normal[2] * light[2]) / length else 1;
    const shade = scaled(color, 0.45 + 0.6 * facing);
    const wa = toWorld(a);
    const wb = toWorld(b);
    const wc = toWorld(c);
    const wd = toWorld(d);
    // as duas faces (o raylib descarta a de trás)
    rl.drawTriangle3D(wa, wb, wc, shade);
    rl.drawTriangle3D(wa, wc, wd, shade);
    rl.drawTriangle3D(wa, wc, wb, shade);
    rl.drawTriangle3D(wa, wd, wc, shade);
}

/// segmento fino (aresta de faixa, grade)
pub fn segment(a: Body, b: Body, color: rl.Color) void {
    rl.drawLine3D(toWorld(a), toWorld(b), color);
}

/// vetor de `origin` a `origin + vector`, com haste e ponta em cone de comprimento `head` (m)
pub fn arrow(origin: Body, vector: Body, head: f64, color: rl.Color) void {
    const length = @sqrt(vector[0] * vector[0] + vector[1] * vector[1] + vector[2] * vector[2]);
    if (length < 1e-9) return;
    const tip: Body = .{ origin[0] + vector[0], origin[1] + vector[1], origin[2] + vector[2] };
    const cone = @min(head, length);
    const neck: Body = .{ tip[0] - vector[0] / length * cone, tip[1] - vector[1] / length * cone, tip[2] - vector[2] / length * cone };
    const radius: f32 = @floatCast(head * 0.12);
    rl.drawCylinderEx(toWorld(origin), toWorld(neck), radius, radius, 6, color);
    rl.drawCylinderEx(toWorld(neck), toWorld(tip), @floatCast(head * 0.35), 0, 10, color);
}

/// o chão quadriculado na altura `z` (corpo), de lado `size` e passo `step`, centrado em (x, y)
pub fn floor(center: Body, z: f64, size: f64, step: f64) void {
    const color = theme.withAlpha(theme.colors.ink, 0.16);
    const count: usize = @intFromFloat(@ceil(size / step));
    const half = @as(f64, @floatFromInt(count)) * step / 2;
    for (0..count + 1) |i| {
        const offset = -half + @as(f64, @floatFromInt(i)) * step;
        segment(.{ center[0] + offset, center[1] - half, z }, .{ center[0] + offset, center[1] + half, z }, color);
        segment(.{ center[0] - half, center[1] + offset, z }, .{ center[0] + half, center[1] + offset, z }, color);
    }
}

/// os eixos do corpo em `origin` (frente +x em vermelho, direita +y em verde, cima em azul), como na vista em Python
pub fn bodyAxes(view: *View, origin: Body, length: f64) void {
    const axes = [_]struct { direction: Body, name: [:0]const u8, color: rl.Color }{
        .{ .direction = .{ 1, 0, 0 }, .name = "frente (+x)", .color = fraction(0.80, 0.10, 0.10) },
        .{ .direction = .{ 0, 1, 0 }, .name = "direita (+y)", .color = fraction(0.10, 0.55, 0.10) },
        .{ .direction = .{ 0, 0, -1 }, .name = "cima", .color = fraction(0.10, 0.25, 0.85) },
    };
    for (axes) |axis| {
        const vector: Body = .{ axis.direction[0] * length, axis.direction[1] * length, axis.direction[2] * length };
        arrow(origin, vector, length * 0.22, axis.color);
        view.label(.{ origin[0] + 1.2 * vector[0], origin[1] + 1.2 * vector[1], origin[2] + 1.2 * vector[2] }, axis.name, axis.color);
    }
}
