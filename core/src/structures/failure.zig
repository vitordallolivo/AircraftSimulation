//! Critérios de falha num ponto em estado plano de tensão (σ1, σ2 ao longo da fibra e na transversal, τ12), com a
//! margem de segurança MS = R − 1, onde R é o fator que multiplica as tensões até a falha (a razão de resistência).
//! O fator de segurança já vem nas cargas (por quem chama). Isotrópicos (σx, σy, τxy):
//!
//!     von Mises:  σ_vm = √(σx² − σx σy + σy² + 3 τ²),          R = F/σ_vm
//!     Rankine:    σ_1,2 principais; R = min(F_t/σ_1, F_c/|σ_2|) (tensão principal máxima)
//!
//! Ortotrópicos (lâmina de compósito; X na fibra, Y na transversal, S no cisalhamento; t tração, c compressão):
//!
//!     Tsai-Hill:  (σ1/X)² − σ1 σ2/X² + (σ2/Y)² + (τ/S)² = 1/R²  (X e Y conforme o sinal)
//!     Tsai-Wu:    F1 σ1 + F2 σ2 + F11 σ1² + F22 σ2² + F66 τ² + 2 F12 σ1 σ2 = 1, com R da equação do 2º grau
//!                 F1 = 1/Xt − 1/Xc, F11 = 1/(Xt Xc), F66 = 1/S², F12 = f* √(F11 F22) (f* do usuário; −0,5 é o comum)
//!
//! Fontes: Jones, R. M., "Mechanics of Composite Materials", 2ª ed., seção 2.9 (Tsai-Hill e Tsai-Wu); Megson, "Aircraft
//! Structures for Engineering Students", critérios de escoamento (von Mises, Rankine). Números a conferir no PDF.
const std = @import("std");

/// a tensão plana (Pa): nos eixos do material para os ortotrópicos, em quaisquer eixos para os isotrópicos
pub const Stress = extern struct {
    normal_1: f64 = 0,
    normal_2: f64 = 0,
    shear: f64 = 0,
};

/// as resistências (Pa, todas positivas). Isotrópico: só `tension_1`, `compression_1` e `shear`
pub const Strength = extern struct {
    tension_1: f64 = 0, // Xt
    compression_1: f64 = 0, // Xc
    tension_2: f64 = 0, // Yt
    compression_2: f64 = 0, // Yc
    shear: f64 = 0, // S
    interaction: f64 = -0.5, // f* do F12 de Tsai-Wu
};

/// o critério
pub const Criterion = enum(i32) {
    von_mises,
    rankine,
    tsai_hill,
    tsai_wu,

    /// o nome na tela, com o tipo
    pub fn label(criterion: Criterion) []const u8 {
        return switch (criterion) {
            .von_mises => "von Mises (energia de distorção, isotrópico)",
            .rankine => "Rankine (tensão principal máxima, frágil)",
            .tsai_hill => "Tsai-Hill (interativo, lâmina de compósito)",
            .tsai_wu => "Tsai-Wu (interativo com tração ≠ compressão)",
        };
    }
};

/// a tensão de von Mises (Pa)
pub fn vonMises(stress: Stress) f64 {
    const x = stress.normal_1;
    const y = stress.normal_2;
    return @sqrt(x * x - x * y + y * y + 3 * stress.shear * stress.shear);
}

/// as tensões principais (maior, menor)
pub fn principal(stress: Stress) [2]f64 {
    const center = 0.5 * (stress.normal_1 + stress.normal_2);
    const half = 0.5 * (stress.normal_1 - stress.normal_2);
    const radius = @sqrt(half * half + stress.shear * stress.shear);
    return .{ center + radius, center - radius };
}

/// a razão de resistência R (as tensões × R chegam na falha); inf quando a tensão é zero
pub fn strengthRatio(criterion: Criterion, stress: Stress, strength: Strength) f64 {
    const inf = std.math.inf(f64);
    switch (criterion) {
        .von_mises => {
            const equivalent = vonMises(stress);
            return if (equivalent > 0) strength.tension_1 / equivalent else inf;
        },
        .rankine => {
            const both = principal(stress);
            var ratio = inf;
            for (both) |value| {
                if (value > 0) ratio = @min(ratio, strength.tension_1 / value);
                if (value < 0) ratio = @min(ratio, strength.compression_1 / -value);
            }
            return ratio;
        },
        .tsai_hill => {
            const x = if (stress.normal_1 >= 0) strength.tension_1 else strength.compression_1;
            const y = if (stress.normal_2 >= 0) strength.tension_2 else strength.compression_2;
            const s1 = stress.normal_1 / x;
            const s2 = stress.normal_2 / y;
            const s6 = stress.shear / strength.shear;
            const index = s1 * s1 - stress.normal_1 * stress.normal_2 / (x * x) + s2 * s2 + s6 * s6;
            return if (index > 0) 1 / @sqrt(index) else inf;
        },
        .tsai_wu => {
            const f1 = 1 / strength.tension_1 - 1 / strength.compression_1;
            const f2 = 1 / strength.tension_2 - 1 / strength.compression_2;
            const f11 = 1 / (strength.tension_1 * strength.compression_1);
            const f22 = 1 / (strength.tension_2 * strength.compression_2);
            const f66 = 1 / (strength.shear * strength.shear);
            const f12 = strength.interaction * @sqrt(f11 * f22);
            const s1 = stress.normal_1;
            const s2 = stress.normal_2;
            const s6 = stress.shear;
            // a R² + b R − 1 = 0
            const quadratic = f11 * s1 * s1 + f22 * s2 * s2 + f66 * s6 * s6 + 2 * f12 * s1 * s2;
            const linear = f1 * s1 + f2 * s2;
            if (quadratic == 0) return if (linear > 0) 1 / linear else inf;
            const discriminant = linear * linear + 4 * quadratic;
            if (discriminant < 0) return inf;
            const root = (-linear + @sqrt(discriminant)) / (2 * quadratic);
            return if (root > 0) root else inf;
        },
    }
}

/// a margem de segurança MS = R − 1
pub fn margin(criterion: Criterion, stress: Stress, strength: Strength) f64 {
    return strengthRatio(criterion, stress, strength) - 1;
}

test "von Mises: tração simples dá a própria tensão e cisalhamento puro dá √3 τ" {
    // a definição do critério da energia de distorção (Gere e Goodno, "Mechanics of Materials"; a conferir no PDF)
    try std.testing.expectApproxEqRel(@as(f64, 120e6), vonMises(.{ .normal_1 = 120e6 }), 1e-12);
    try std.testing.expectApproxEqRel(@sqrt(3.0) * 40e6, vonMises(.{ .shear = 40e6 }), 1e-12);
}
