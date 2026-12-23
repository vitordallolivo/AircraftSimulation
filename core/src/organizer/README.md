# Arrumação de peças (organizer)

Esta pasta arruma peças dentro de uma caixa, ou diz por que não cabe. Ela foi feita para a caixa de transporte do
AeroDesign: o avião desmontado (as partições da asa, a gaiola, a TDC, a EH, a EV, a hélice e as rodas) tem que caber
numa caixa de medidas dadas. A arrumação não sabe o que é um avião: recebe uma lista de peças, cada uma feita de blocos
retos, e as medidas da caixa, então serve para qualquer carga (uma mudança numa van, peças numa caixa de envio).

```mermaid
flowchart LR
    A[avião montado] --> B[peças: malha cortada nos cortes de cada superfície e corpo]
    B --> C[grupos: uniões fixas juntam peças; tudo desmontável separa]
    C --> D[forma de cada grupo: referencial do menor retângulo + colunas com a espessura real]
    D --> E{provas: peça maior que a caixa? volume maior?}
    E -- sim --> F[erro com o nome da peça]
    E -- não --> G[pontos extremos + a altura livre mais baixa]
    G --> H[busca local: das três maiores peças até todas]
    H --> I[genético de chaves aleatórias, se sobrou peça]
    I --> J[arrumação ou as peças que sobraram]
```

A forma de uma peça é uma grade de colunas no referencial dela, cada coluna com as faixas de altura que a peça ocupa ali.
Um perfil arqueado encaixa no de baixo, uma partição virada faz uma lente com a outra, e um corpo oco (`hollow_wall`) ou
feito de chapas (`plates`) deixa o vão livre para outra peça. Um painel largo e
fino também entra um ou dois graus inclinado, o que fecha melhor a lente de duas asas. A colocação é a heurística de pontos extremos (Crainic, Perboli e Tadei, *INFORMS Journal on Computing*
20(3), 2008). Uma busca local sorteia mudanças de ordem e de postura, primeiro só com as peças maiores, que são as
difíceis, e depois com cada uma das outras; se ainda sobra peça, entra o genético de chaves aleatórias (Bean, *ORSA Journal on Computing*
6(2), 1994; Gonçalves e Resende, *Int. J. Production Economics* 145, 2013), o mesmo `optim.ga` do núcleo, com a
população avaliada em paralelo e ilhas que trocam os melhores (`islands`, `migration_every`). O que fica de fora vira uma
linha com o motivo e o que fazer (`arrange.findings`).

```zig
const placements = try organizer.packing.pack(memory, &items, .{ .container = .{ 1.20, 0.80, 0.60 }, .clearance = 0.005 }, &report);
```

O teste "uma mudança numa van" arruma 15 peças (tábuas, cadeiras em L, uma prateleira em U, caixas e tubos) numa van
de 1,20 × 0,80 × 0,60 m e confere que nenhuma sai da van nem bate em outra:

```
$ cd aerosim && python -m ziglang build test -Dfiltro="mudança numa van" --summary all
Build Summary: 23/23 steps succeeded; 149/149 tests passed
```

No aerosim, a vista "Caixa" da Montagem mostra a arrumação do avião aberto, de lado e em corte, com cada
peça de uma cor, ou em 3D, inteira ou cortada em x, y e z; as medidas da caixa e as uniões ficam no avião (`transport`, `joints`, `cuts`).
