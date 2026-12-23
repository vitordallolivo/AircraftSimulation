//! A capacidade "organizer": pega as peças do avião e as arruma. Fica fora do avião (`aircraft`), que só guarda o que
//! o usuário descreve (os cortes, as uniões e a caixa); a conta é daqui.
//!
//! - `packing`: a arrumação de caixas numa caixa (avulsa: não sabe nada do avião);
//! - `pieces`: as peças do avião desmontado e os grupos rígidos pelas uniões;
//! - `arrange`: o avião na caixa de transporte (peças → grupos → arrumação, com o genético por cima).

/// a arrumação de caixas numa caixa (pontos extremos), avulsa
pub const packing = @import("packing.zig");
/// as peças do avião desmontado, a forma de cada uma e os grupos pelas uniões
pub const pieces = @import("pieces.zig");
/// o avião na caixa de transporte
pub const arrange = @import("arrange.zig");

test {
    _ = packing;
    _ = pieces;
    _ = arrange;
}
