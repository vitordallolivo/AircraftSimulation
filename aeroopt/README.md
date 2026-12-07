# aeroopt

O aeroopt procura o avião de maior nota num regulamento (SAE AeroDesign Micro ou Regular, por exemplo). Ele parte do
projeto da sprint do aerosim, guardado no mesmo arquivo do problema (`.opt.json` ou `.opt.toml`). O problema diz o que
pode mudar: a configuração da asa, a envergadura, a área, os perfis, o motor, a hélice, o CG, a altura do motor e o
que mais estiver no catálogo, cada um com limites ou com a lista do que a busca pode escolher. A pontuação e o fluxo
da otimização são diagramas de blocos: a nota do regulamento, com se/senão, caso e laço, e as Buscas em sequência,
com condições, voltas e "Otimizar uma parte". Cada candidato passa pelas etapas que o aerosim usa para dimensionar e
pela decolagem simplificada, que dá o MTOW na pista. O programa é todo em Zig, com a mesma interface do aerosim, e as
avaliações podem ser divididas entre os computadores da rede ("Sala…").

```mermaid
flowchart LR
    projeto[projeto da sprint] --> problema[problema .opt.json / .opt.toml]
    problema --> fluxo[fluxo: Buscas, Se, voltas, partes]
    fluxo --> candidato
    candidato[candidato: valores das variáveis]
    candidato --> rascunhos[rascunhos da asa, do conjunto e dos motores]
    rascunhos --> ponto[ponto de projeto acoplado]
    ponto --> decolagem[decolagem simplificada: MTOW]
    decolagem --> resultado[MTOW, peso vazio, bateria, o que não fecha]
    resultado --> nota[nota do regulamento]
```

A tela tem o problema à esquerda: abrir e gravar o problema e um botão por parte (pontuação, variáveis com as
restrições e a biblioteca, fluxo e sala). À direita fica a rodada: o funil, a nota por avião, o mapa, as coordenadas
paralelas, a tabela, o avião selecionado em 3D com os gráficos dele e a sensibilidade. Os exemplos da Micro e da
Regular 2026 estão em `problemas/`. Os testes avaliam um candidato do projeto de exemplo:

```sh
cd aeroopt
python -m ziglang build test                                   # testes sem janela
python -m ziglang build run                                    # abre o aeroopt
xvfb-run -a python -m ziglang build shot -- tela.png projeto.json acao=variaveis
```

```
projeto_s1223 com b = 2 m e S = 0,6 m²: MTOW 7,4156 kg, vazio 3,4553 kg, baterias 0,8 kg
não fecha: velocidade de estol 13,1 m/s acima dos 11 m/s pedidos
```

As pontuações dos regulamentos estão em `pontuacao/`. O avaliador usa as etapas de `aerosim/design`, e as buscas vêm
do núcleo (`core/src/optim`).

O código fica separado pelo que cada parte faz:

| Pasta | O que tem |
|---|---|
| `problem/` | o problema (`.opt.json` ou `.opt.toml`), o catálogo das variáveis, os resumos, a planilha das variáveis e a ligação com o projeto da sprint |
| `evaluate/` | a avaliação de um candidato e os valores do avião que a pontuação lê |
| `run/` | a rodada (as buscas, as fases e as etapas), a sensibilidade e os CSV gravados |
| `scoring/` | a pontuação dos regulamentos e a biblioteca de blocos dela |
| `flow/` | a biblioteca de blocos do fluxo da otimização |
| `gui/` | a tela; `optimize/` (a aba Otimizar: o painel do problema e os gráficos), `sensitivity/` (a aba Sensibilidade), `viewer/` (o avião selecionado: vista 3D e gráficos das análises), `editors/` (os editores de blocos) |
