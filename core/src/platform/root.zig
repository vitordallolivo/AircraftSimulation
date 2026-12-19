//! A capacidade "platform": o que depende do sistema e não do avião. Por enquanto, as pastas do usuário
//! (`places`: Documentos, a pasta dos dados do programa), usadas pelo launcher e pelo aeroopt.
pub const places = @import("places.zig");

test {
    _ = places;
}
