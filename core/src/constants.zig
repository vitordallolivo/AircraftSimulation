//! As constantes físicas do projeto num lugar só, cada uma com a fonte.
//!
//! Regra: nenhum número físico fica escrito dentro de uma conta. Quem precisa da gravidade, da densidade ao nível
//! do mar ou do expoente da atmosfera padrão lê daqui. Refino (iterações, tolerâncias) fica em `numerics.zig`;
//! valores do avião ficam no avião.

/// aceleração da gravidade padrão (m/s²): g₀ = 9,80665 (3ª CGPM, 1901; U.S. Standard Atmosphere 1976, tabela 2)
pub const gravity = 9.80665;

/// a atmosfera padrão, troposfera (U.S. Standard Atmosphere 1976, NOAA/NASA/USAF, tabelas 2 e 4; os mesmos
/// valores da ISA da ICAO, Doc 7488 — a conferir no PDF)
pub const isa = struct {
    /// densidade ao nível do mar (kg/m³)
    pub const sea_level_density = 1.225;
    /// temperatura ao nível do mar (K)
    pub const sea_level_temperature = 288.15;
    /// queda da temperatura com a altitude na troposfera, λ (K/m)
    pub const lapse_rate = 0.0065;
    /// constante do ar seco, R = R*/M₀ = 8314,32 / 28,9644 (J/(kg·K))
    pub const gas_constant = 287.053;
    /// λ/T₀ (1/m), já arredondado como nas tabelas: ρ = ρ₀ (1 − (λ/T₀) h)^(g₀/(λR) − 1)
    pub const lapse_ratio = 2.25577e-5;
    /// o expoente da densidade, g₀/(λR) − 1 = 4,25588
    pub const density_exponent = 4.25588;
    /// topo da troposfera (m): acima disso a lei com λ deixa de valer
    pub const tropopause = 11000.0;
    /// a altitude mais baixa aceita (m), a mesma faixa da conta da GUI desde a `atmosphere.py`
    pub const lowest = -2000.0;
};

/// a distância (m) abaixo da qual dois nós da malha de vórtices são o mesmo ponto: é a precisão da geometria, não um
/// refino (não muda o resultado de uma malha bem feita, só reconhece a junta entre duas faixas)
pub const node_match_distance = 1e-9;
