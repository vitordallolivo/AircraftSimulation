//! A capacidade "aircraft": o avião como o usuário descreve e tudo o que sai dele sem desenhar nada.
//!
//! - `aircraft`: o formato do avião (leitura e escrita do `.json`/`.aero`) e as variáveis dele;
//! - `aero_file`: o arquivo `.aero` (avião e projeto juntos);
//! - `airfoil`: os perfis;
//! - `skeleton`: o esqueleto e as malhas de cada peça;
//! - `features`: o que o avião tem (estol de cada superfície, comandos);
//! - `params`, `mission`, `modifiers`, `methods`: o tradutor do avião para os `Params` do núcleo.
//!
//! O aerosim, o aeroopt e o AeroDrive leem o avião só por aqui (`@import("aircraft")`); nenhum programa importa o
//! outro para isso.
pub const aircraft = @import("aircraft.zig");
pub const aero_file = @import("aero_file.zig");
pub const airfoil = @import("airfoil.zig");
pub const skeleton = @import("skeleton.zig");
pub const features = @import("features.zig");
pub const vec3 = @import("vec3.zig");
pub const fuzz = @import("fuzz.zig");
pub const params = @import("params.zig");
pub const mission = @import("mission.zig");
pub const modifiers = @import("modifiers.zig");
pub const methods = @import("methods.zig");

test {
    _ = aircraft;
    _ = aero_file;
    _ = airfoil;
    _ = skeleton;
    _ = features;
    _ = vec3;
    _ = params;
    _ = mission;
    _ = modifiers;
    _ = methods;
}
