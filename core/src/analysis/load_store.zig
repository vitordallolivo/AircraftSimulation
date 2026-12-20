//! O que as abas de Cargas e de Estruturas dividem enquanto a tela vive: a lista de casos de carga (o buffer fixo de
//! `core.load_cases.List`), os materiais, os componentes e as rodas. Cada aba lê e escreve aqui; o arquivo do avião
//! não muda (gravar no `.aero` é um passo à parte).
//!
//! Quem produz casos (V-n, Voo dinâmico, Solo) troca só os casos da própria origem (`publish`). Quem consome
//! (Superfícies, Verificação, Trem de pouso) lê a lista e escolhe pelo nome (`caseTitles`, `findCase`). Quem precisa
//! saber que algo mudou (um resultado guardado que deixou de valer) se inscreve com `subscribe` e recebe o `Event`.
//!
//! Tudo mora num `Store`, guardado no documento aberto (`simulation.Workspace.tables(Store)`), e não numa variável
//! global: trocar de documento é trocar de `Store`. É memória de tamanho fixo, como no núcleo: nada aqui aloca, a
//! não ser as listas de texto que a tela pede (na memória que ela passa).
const std = @import("std");
const aircraft_model = @import("aircraft_model");
const core = @import("aerosim");
const simulation = @import("contract");

const cases_mod = core.load_cases;
const ground = core.ground_loads;
const section = core.structures.section;
const laminate = core.structures.laminate;
const failure = core.structures.failure;

pub const Case = cases_mod.Case;
pub const Source = cases_mod.Source;

pub const name_length = 32;
pub const max_materials = 16;
pub const max_components = 16;
pub const max_listeners = 8;

// ------------------------------------------------------------------ avisos (callbacks)

/// o que mudou
pub const Event = enum { cases, materials, components, aircraft, span };

/// quantas superfícies e quantas estações cada uma guarda da última rodada das Superfícies
pub const max_span_loads = 16;
pub const max_span_stations = 128;

/// as reações de cada roda num caso de solo, da última rodada de Cargas → Solo: a posição da roda no corpo (m, z para
/// baixo) e a força (N, limite: o n do caso, sem o fator de segurança)
pub const WheelReactions = struct {
    case_name: [name_length]u8 = [_]u8{0} ** name_length,
    count: usize = 0,
    position: [ground.max_wheels][3]f64 = undefined,
    load: [ground.max_wheels]ground.WheelLoad = undefined,

    /// a roda mais perto de `point` no plano x-y (a perna do trem que chega nela)
    pub fn nearest(reactions: *const WheelReactions, point: [3]f64) ?ground.WheelLoad {
        var best: ?usize = null;
        var best_distance = std.math.inf(f64);
        for (reactions.position[0..reactions.count], 0..) |position, i| {
            const dx = position[0] - point[0];
            const dy = position[1] - point[1];
            const distance = dx * dx + dy * dy;
            if (distance < best_distance) {
                best_distance = distance;
                best = i;
            }
        }
        return if (best) |i| reactions.load[i] else null;
    }
};

/// a sustentação ao longo de uma superfície na última rodada de Cargas → Superfícies: as estações da raiz para a
/// ponta (m, só a metade direita ou a de cima) com a sustentação por metro (N/m), e a parte do n·W que ela leva
pub const SpanLoad = struct {
    surface: [name_length]u8 = [_]u8{0} ** name_length,
    count: usize = 0,
    position: [max_span_stations]f64 = undefined,
    lift: [max_span_stations]f64 = undefined,
    share: f64 = 0, // a sustentação da superfície inteira sobre n·W

    pub fn surfaceName(load: *const SpanLoad) []const u8 {
        return std.mem.sliceTo(&load.surface, 0);
    }

    /// a sustentação por metro na estação `position` (m da raiz), por interpolação linear (fora: a da ponta)
    pub fn liftAt(load: *const SpanLoad, position: f64) f64 {
        if (load.count == 0) return 0;
        const stations = load.position[0..load.count];
        if (position <= stations[0]) return load.lift[0];
        for (1..load.count) |i| if (position <= stations[i]) {
            const span = stations[i] - stations[i - 1];
            const fraction = if (span > 0) (position - stations[i - 1]) / span else 0;
            return load.lift[i - 1] + fraction * (load.lift[i] - load.lift[i - 1]);
        };
        return load.lift[load.count - 1];
    }
};

/// quem quer saber: recebe o evento e o ponteiro que passou ao se inscrever
pub const Listener = struct {
    context: ?*anyopaque = null,
    call: *const fn (context: ?*anyopaque, event: Event) void,
};

/// o que Cargas e Estruturas dividem no documento aberto: os casos, os materiais, os componentes e quem quer saber
/// quando algo muda
pub const Store = struct {
    listeners: [max_listeners]Listener = undefined,
    listener_count: usize = 0,
    /// de qual avião é o que está guardado (o nome): trocar de avião limpa tudo
    owner: u64 = 0,
    case_list: cases_mod.List = .{},
    materials: Materials = .{},
    components: Components = .{},
    /// a sustentação ao longo de cada superfície, da última rodada das Superfícies (resultado: não vai para o .aero)
    span_loads: [max_span_loads]SpanLoad = undefined,
    span_count: usize = 0,
    /// as reações das rodas de cada caso de solo, da última rodada do Solo (resultado: não vai para o .aero)
    wheel_reactions: [16]WheelReactions = undefined,
    reaction_count: usize = 0,

    /// troca as reações guardadas pelas desta rodada do Solo
    pub fn clearReactions(store: *Store) void {
        store.reaction_count = 0;
    }

    /// guarda as reações das rodas do caso `case_name` (posições no corpo); some se a lista está cheia
    pub fn publishReactions(store: *Store, case_name: []const u8, positions: []const [3]f64, loads: []const ground.WheelLoad) void {
        if (store.reaction_count == store.wheel_reactions.len) return;
        const slot = &store.wheel_reactions[store.reaction_count];
        slot.* = .{};
        copyName(&slot.case_name, case_name);
        slot.count = @min(positions.len, ground.max_wheels);
        @memcpy(slot.position[0..slot.count], positions[0..slot.count]);
        @memcpy(slot.load[0..slot.count], loads[0..slot.count]);
        store.reaction_count += 1;
    }

    /// as reações das rodas no caso de solo `case_name`, se o Solo já rodou
    pub fn findReactions(store: *const Store, case_name: []const u8) ?*const WheelReactions {
        for (store.wheel_reactions[0..store.reaction_count]) |*reactions| if (std.mem.eql(u8, std.mem.sliceTo(&reactions.case_name, 0), case_name)) return reactions;
        return null;
    }

    /// guarda a sustentação ao longo da superfície `surface` (troca a que havia); avisa quem quer saber
    pub fn publishSpan(store: *Store, surface: []const u8, position: []const f64, lift: []const f64, share: f64) void {
        var slot: ?*SpanLoad = null;
        for (store.span_loads[0..store.span_count]) |*load| if (std.mem.eql(u8, load.surfaceName(), surface)) {
            slot = load;
        };
        const load = slot orelse blk: {
            if (store.span_count == max_span_loads) return;
            store.span_count += 1;
            break :blk &store.span_loads[store.span_count - 1];
        };
        load.* = .{ .share = share };
        copyName(&load.surface, surface);
        load.count = @min(position.len, max_span_stations);
        @memcpy(load.position[0..load.count], position[0..load.count]);
        @memcpy(load.lift[0..load.count], lift[0..load.count]);
        store.notify(.span);
    }

    /// a sustentação ao longo da superfície `surface`, se as Superfícies já rodaram
    pub fn findSpan(store: *const Store, surface: []const u8) ?*const SpanLoad {
        for (store.span_loads[0..store.span_count]) |*load| if (std.mem.eql(u8, load.surfaceName(), surface)) return load;
        return null;
    }

    /// inscreve `listener` (uma vez; repetir a mesma função não duplica). Falso se a lista está cheia
    pub fn subscribe(store: *Store, listener: Listener) bool {
        for (store.listeners[0..store.listener_count]) |existing| if (existing.call == listener.call and existing.context == listener.context) return true;
        if (store.listener_count >= max_listeners) return false;
        store.listeners[store.listener_count] = listener;
        store.listener_count += 1;
        return true;
    }

    fn notify(store: *Store, event: Event) void {
        for (store.listeners[0..store.listener_count]) |listener| listener.call(listener.context, event);
    }

    /// confere se o avião é o mesmo da memória; se mudou, esvazia tudo e avisa
    pub fn sync(store: *Store, aircraft: ?*const simulation.Aircraft) void {
        const plane = aircraft orelse return;
        const now = fingerprint(plane);
        if (now == store.owner) return;
        store.owner = now;
        store.case_list = .{};
        store.materials = .{};
        store.components = .{};
        store.span_count = 0;
        store.reaction_count = 0;
        store.components.fromAircraft(plane);
        store.notify(.aircraft);
    }

    /// a lista inteira (só leitura)
    pub fn cases(store: *const Store) []const Case {
        return store.case_list.view();
    }

    /// a lista para editar (a aba Casos de carga); quem muda chama `touched` no fim
    pub fn editableCases(store: *Store) *cases_mod.List {
        return &store.case_list;
    }

    /// avisa que os casos mudaram (depois de editar pela `editableCases`)
    pub fn touched(store: *Store) void {
        store.notify(.cases);
    }

    /// troca os casos da origem `source` pelos de `fresh` (os outros ficam)
    pub fn publish(store: *Store, source: Source, fresh: []const Case) cases_mod.Error!void {
        try store.case_list.replaceSource(source, fresh);
        store.notify(.cases);
    }

    /// os nomes dos casos ligados, para um campo de escolha (com `first` na frente, se não for vazio)
    pub fn caseTitles(store: *const Store, memory: std.mem.Allocator, first: []const u8) ![]const []const u8 {
        var list: std.ArrayList([]const u8) = .empty;
        if (first.len > 0) try list.append(memory, first);
        for (store.case_list.view()) |*case| if (case.enabled != 0) try list.append(memory, try memory.dupe(u8, case.title()));
        return list.items;
    }

    /// o caso com este nome (o primeiro), ou nulo
    pub fn findCase(store: *const Store, title: []const u8) ?Case {
        for (store.case_list.view()) |*case| if (std.mem.eql(u8, case.title(), title)) return case.*;
        return null;
    }

    /// os nomes dos materiais, para um campo de escolha
    pub fn materialTitles(store: *const Store, memory: std.mem.Allocator) ![]const []const u8 {
        const out = try memory.alloc([]const u8, store.materials.count);
        for (store.materials.view(), out) |*material, *title| title.* = try memory.dupe(u8, material.title());
        return out;
    }

    /// avisa que os materiais mudaram
    pub fn materialsTouched(store: *Store) void {
        store.notify(.materials);
    }

    /// os nomes dos componentes, para um campo de escolha
    pub fn componentTitles(store: *const Store, memory: std.mem.Allocator) ![]const []const u8 {
        const out = try memory.alloc([]const u8, store.components.count);
        for (store.components.view(), out) |*component, *title| title.* = try memory.dupe(u8, component.title());
        return out;
    }

    /// avisa que os componentes mudaram
    pub fn componentsTouched(store: *Store) void {
        store.notify(.components);
    }
};

/// a parte do `.aero` com o que Cargas e Estruturas dividem (os casos, os materiais e os componentes)
pub const part_name = "cargas.zon";

/// o que vai para a parte `cargas.zon`: só as linhas que existem
const Saved = struct {
    cases: []const Case = &.{},
    materials: []const Material = &.{},
    components: []const Component = &.{},
};

/// o texto ZON da parte `cargas.zon`, na memória `memory`
pub fn save(store: *const Store, memory: std.mem.Allocator) ![]const u8 {
    @setEvalBranchQuota(100_000);
    var out: std.Io.Writer.Allocating = .init(memory);
    const saved: Saved = .{ .cases = store.case_list.view(), .materials = store.materials.view(), .components = store.components.view() };
    try std.zon.stringify.serialize(saved, .{}, &out.writer);
    return out.written();
}

/// põe no `store` o que estava na parte `cargas.zon` do avião `aircraft` (ao abrir o arquivo); o que não cabe fica
/// de fora. Um texto que não abre deixa tudo como está
pub fn restore(store: *Store, aircraft: *const simulation.Aircraft, text: []const u8) void {
    @setEvalBranchQuota(100_000);
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const source = memory.dupeZ(u8, text) catch return;
    const saved = std.zon.parse.fromSliceAlloc(Saved, memory, source, null, .{ .ignore_unknown_fields = true }) catch return;
    store.owner = fingerprint(aircraft);
    store.case_list = .{};
    for (saved.cases[0..@min(saved.cases.len, cases_mod.max_cases)], 0..) |case, i| store.case_list.items[i] = case;
    store.case_list.count = @min(saved.cases.len, cases_mod.max_cases);
    store.materials.count = @min(saved.materials.len, max_materials);
    @memcpy(store.materials.items[0..store.materials.count], saved.materials[0..store.materials.count]);
    store.components.count = @min(saved.components.len, max_components);
    @memcpy(store.components.items[0..store.components.count], saved.components[0..store.components.count]);
    store.notify(.aircraft);
}

/// o que identifica o avião aberto (o nome)
fn fingerprint(aircraft: *const simulation.Aircraft) u64 {
    return std.hash.Wyhash.hash(0, aircraft.name);
}

// ------------------------------------------------------------------ os materiais

/// como o material se comporta: isotrópico (metal, madeira na direção da fibra) ou uma lâmina de compósito
pub const MaterialKind = enum(u8) {
    isotropic,
    ply,

    pub fn label(kind: MaterialKind) []const u8 {
        return switch (kind) {
            .isotropic => "isotrópico",
            .ply => "lâmina (compósito)",
        };
    }
};

/// um material do usuário: o nome, o tipo e os números (nunca um padrão do programa)
pub const Material = struct {
    name: [name_length]u8 = [_]u8{0} ** name_length,
    kind: MaterialKind = .isotropic,
    isotropic: section.Material = .{},
    ply: laminate.Ply = .{},

    pub fn title(material: *const Material) []const u8 {
        return std.mem.sliceTo(&material.name, 0);
    }

    pub fn rename(material: *Material, text: []const u8) void {
        @memset(&material.name, 0);
        const count = @min(text.len, name_length - 1);
        @memcpy(material.name[0..count], text[0..count]);
    }

    /// a resistência para os critérios de falha
    pub fn strength(material: *const Material) failure.Strength {
        return switch (material.kind) {
            .ply => material.ply.strength,
            .isotropic => .{ .tension_1 = material.isotropic.tension, .compression_1 = material.isotropic.compression, .tension_2 = material.isotropic.tension, .compression_2 = material.isotropic.compression, .shear = material.isotropic.shear },
        };
    }
};

pub const Materials = struct {
    items: [max_materials]Material = undefined,
    count: usize = 0,

    pub fn slice(list: *Materials) []Material {
        return list.items[0..list.count];
    }

    pub fn view(list: *const Materials) []const Material {
        return list.items[0..list.count];
    }

    /// põe um material novo no fim (copia o da linha `after`, se houver); falso se cheia
    pub fn add(list: *Materials, after: ?usize) bool {
        if (list.count >= max_materials) return false;
        var fresh: Material = if (after) |row| (if (row < list.count) list.items[row] else .{}) else .{};
        if (after == null) fresh.rename("material novo");
        list.items[list.count] = fresh;
        list.count += 1;
        return true;
    }

    pub fn remove(list: *Materials, row: usize) void {
        if (row >= list.count) return;
        std.mem.copyForwards(Material, list.items[row .. list.count - 1], list.items[row + 1 .. list.count]);
        list.count -= 1;
    }

    /// o índice do material com este nome
    pub fn find(list: *const Materials, title: []const u8) ?usize {
        for (list.view(), 0..) |*material, i| if (std.mem.eql(u8, material.title(), title)) return i;
        return null;
    }

    /// os materiais isotrópicos no formato do núcleo (as lâminas entram com o módulo da fibra), em `out`
    pub fn sectionMaterials(list: *const Materials, out: []section.Material) []section.Material {
        const count = @min(list.count, out.len);
        for (list.items[0..count], out[0..count]) |*material, *item| item.* = switch (material.kind) {
            .isotropic => material.isotropic,
            .ply => .{ .modulus = material.ply.modulus_1, .shear_modulus = material.ply.shear_modulus, .poisson = material.ply.poisson, .density = material.ply.density, .tension = material.ply.strength.tension_1, .compression = material.ply.strength.compression_1, .shear = material.ply.strength.shear },
        };
        return out[0..count];
    }
};

// ------------------------------------------------------------------ os componentes

/// a forma da seção de um componente
pub const Shape = enum(u8) {
    tube,
    box,
    rod,

    pub fn label(shape: Shape) []const u8 {
        return switch (shape) {
            .tube => "tubo",
            .box => "caixão (alma + mesas)",
            .rod => "barra maciça",
        };
    }
};

/// como o componente está preso
pub const Support = enum(u8) {
    clamped_root,
    pinned_both,
    clamped_both,

    pub fn label(support: Support) []const u8 {
        return switch (support) {
            .clamped_root => "engastado na raiz",
            .pinned_both => "apoiado nas duas pontas",
            .clamped_both => "engastado nas duas pontas",
        };
    }
};

/// um componente estrutural (longarina, tubo de cauda, tubo de ligação): a superfície que carrega (o nome dela no
/// avião), a seção, o material e como está preso. Medidas em m
pub const Component = struct {
    name: [name_length]u8 = [_]u8{0} ** name_length,
    surface: [name_length]u8 = [_]u8{0} ** name_length, // de qual superfície vem a carga (vazio: carga do usuário)
    shape: Shape = .tube,
    material: usize = 0,
    support: Support = .clamped_root,
    length: f64 = 0,
    outer: f64 = 0, // tubo e barra: diâmetro externo; caixão: altura
    inner: f64 = 0, // tubo: diâmetro interno; caixão: espessura da alma
    width: f64 = 0, // caixão: largura das mesas
    flange: f64 = 0, // caixão: espessura das mesas
    elements: usize = 20,

    pub fn title(component: *const Component) []const u8 {
        return std.mem.sliceTo(&component.name, 0);
    }

    pub fn surfaceName(component: *const Component) []const u8 {
        return std.mem.sliceTo(&component.surface, 0);
    }

    pub fn rename(component: *Component, text: []const u8) void {
        copyName(&component.name, text);
    }

    pub fn setSurface(component: *Component, text: []const u8) void {
        copyName(&component.surface, text);
    }

    /// as partes da seção para `core.structures.section`
    pub fn parts(component: *const Component, out: []section.SectionPart) []section.SectionPart {
        const material: i32 = @intCast(component.material);
        switch (component.shape) {
            .tube => {
                out[0] = section.SectionPart.tube(material, component.outer, component.inner, 0);
                return out[0..1];
            },
            .rod => {
                out[0] = section.SectionPart.tube(material, component.outer, 0, 0);
                return out[0..1];
            },
            .box => {
                const half = 0.5 * component.outer;
                out[0] = section.SectionPart.rectangle(material, component.inner, component.outer, 0);
                out[1] = section.SectionPart.rectangle(material, component.width, component.flange, half - 0.5 * component.flange);
                out[2] = section.SectionPart.rectangle(material, component.width, component.flange, -half + 0.5 * component.flange);
                return out[0..3];
            },
        }
    }
};

fn copyName(target: *[name_length]u8, text: []const u8) void {
    @memset(target, 0);
    const count = @min(text.len, name_length - 1);
    @memcpy(target[0..count], text[0..count]);
}

pub const Components = struct {
    items: [max_components]Component = undefined,
    count: usize = 0,

    pub fn slice(list: *Components) []Component {
        return list.items[0..list.count];
    }

    pub fn view(list: *const Components) []const Component {
        return list.items[0..list.count];
    }

    pub fn add(list: *Components, after: ?usize) bool {
        if (list.count >= max_components) return false;
        var fresh: Component = if (after) |row| (if (row < list.count) list.items[row] else .{}) else .{};
        if (after == null) fresh.rename("componente novo");
        list.items[list.count] = fresh;
        list.count += 1;
        return true;
    }

    /// um componente por superfície ligada do avião (a longarina dela, engastada na raiz, do tamanho da semienvergadura),
    /// no lugar dos que existem; a seção e o material ficam para o usuário (o avião não diz)
    pub fn fromAircraft(list: *Components, aircraft: *const simulation.Aircraft) void {
        list.count = 0;
        for (aircraft.surfaces) |*surface| {
            if (!surface.enabled or list.count >= max_components) continue;
            var fresh: Component = .{ .length = aircraft_model.aircraft.semispan(surface) };
            fresh.rename(surface.name);
            fresh.setSurface(surface.name);
            list.items[list.count] = fresh;
            list.count += 1;
        }
    }

    pub fn remove(list: *Components, row: usize) void {
        if (row >= list.count) return;
        std.mem.copyForwards(Component, list.items[row .. list.count - 1], list.items[row + 1 .. list.count]);
        list.count -= 1;
    }
};

// ------------------------------------------------------------------ ajudas para as tabelas

/// o número de uma célula editada, ou nulo
pub fn cellNumber(change: simulation.GridEdit) ?f64 {
    return change.number();
}

/// o enum cujo rótulo é `text`
pub fn fromLabel(comptime E: type, text: []const u8) ?E {
    for (std.enums.values(E)) |value| if (std.mem.eql(u8, value.label(), text)) return value;
    return null;
}

/// os rótulos de um enum, para uma coluna de escolha
pub fn labels(comptime E: type) [std.enums.values(E).len][]const u8 {
    var out: [std.enums.values(E).len][]const u8 = undefined;
    for (std.enums.values(E), 0..) |value, i| out[i] = value.label();
    return out;
}
