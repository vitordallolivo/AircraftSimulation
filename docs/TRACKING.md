# Tracking do projeto

Lista única do que o projeto cobre e do que falta, separada pelos segmentos do repositório: **aerosim** (o programa de
projeto), **core** (o núcleo em Zig), **aerodrive** (o simulador de voo) e **aeroopt** (o otimizador). É um juízo de
valor, não uma análise: nada aqui foi calculado. Os relatórios de projeto de referência **não estão no git** e servem
só como lista do que um projeto cobre, nunca como fonte de números (em estruturas, eles têm valores inconsistentes).

**Regras para toda tarefa:**
- **Restrição, norma e método nunca são padrão.** Regulamento, norma (FAR, CS-VLA, MIL-F-8785C) e método da literatura
  só valem quando o usuário escolhe e preenche. Sem isso, a análise calcula e mostra, mas não aprova nem reprova.
- **Conta no núcleo**, em Zig, em `core/`.
- **Cargas é análise tardia:** só roda com um modelo pronto. Sem ele, a aba diz o que falta.

**Fluxo de projeto que o programa segue** (iterativo: qualquer etapa pode mandar voltar):
perfis → asas → E&C → superfícies móveis → conjuntos → Desempenho → decolagem e MTOW → envelopes → Cargas → Estruturas.

Como usar: olhe a aba **Próximos** da página do tracking, pegue no máximo 2 tarefas e, ao fechar uma, atualize os itens
que ela mexe e o progresso.

---

## Ordem de prioridade (2026-11-21; Projetos da equipe em 2026-12-20)

0. **Projetos da equipe (pedidos do dono em 2026-12-20):** as suspeitas T114 e T115; depois T109, T107, T106, T111,
   T110, T112, T113, T108 e T116.
1. **Suspeitas de erro primeiro:** o "Profundor de equilíbrio" de Empenagem e comandos numa asa sem cauda sai com δe na
   casa de −10¹⁰ ° (print do vitor, 2026-11-20: achar a divisão por quase zero; sem EH a curva não devia sair, ou usa o
   elevon); depois **T98 (VLM em alongamento baixo, prioridade do vitor em 2026-11-25)**, G31, G34, G35, T90 e T96.
2. **Planilhas da equipe:** G45, G46 e G47.
3. **Terminar o que está em andamento:** G28, G20, G30, G36, G06, G08, T55 e T66.
4. **Desempenho:** T43 a T46 (a subida simulada está errada), depois T37.
5. **Aerodinâmica:** a T54 (flape) primeiro; depois T10, T11, T08, T61, T62, T66, T73 e T74.
6. **Cargas e estruturas:** T16 a T18, T20 a T22, T24, T27 e T39.
7. **Navegador:** G25, G09 e a sala na rede local (O43 a O46); o PWA da W4. Três pendências soltas:
   - o Zig 0.16.0 não compila `std.Io.Threaded` para o emscripten; o AeroDrive contorna com
     `aerodrive/src/sys/browser_io.zig`. Conferir se o 0.16.1 ou o 0.17 corrige e, se corrigir, tirar o contorno;
   - o Decolar ainda leva ~0,5 s no navegador (`peakCL`; o `-Dopt=peak` resolve, mas muda os números: decisão do dono);
   - em Voos gravados, "Ver os dados" e "Apagar a gravação" só respondem ao mouse (as setas, o Enter e o controle não
     chegam aos botões).

## O castelo (mapa)

```
        [Torres]   fora da lista: CFD 3D, controle não linear, CAD, hardware-in-the-loop  
   ┌──────────────────────────────────────────────────────┐
 3 │ Andar 3: Estruturas · Aeroelasticidade                 │ ← o núcleo já tem peças; falta a aba
 2 │ Andar 2: Cargas (casos, esforços, dobradiça, solo)     │ ← apoia-se no Andar 1
 1 │ Andar 1: Aero · Desempenho · E&C · Integração          │ ← já está de pé
   ├──────────────────────────────────────────────────────┤
 0 │ Fundação: núcleo Zig, ABI, modelo universal, testes    │
   └──────────────────────────────────────────────────────┘
              [Portão] = GUI: só conta quando passa por ele
```

Uma tarefa nunca depende de um andar acima do dela.

---

## Versões

- A `main` está em `v0.3.0` (PR de 2026-11-19; antes, `v0.2.4` em 2026-10-30).
- A `0.3_dev` fechou a `0.3.1` em 2026-11-20, a `0.3.2` em 2026-12-07 e a `0.3.3` em 2026-12-20. A `0.3.4` não saiu (o PR 45 foi fechado sem merge) e continua aberta: o que vier agora entra nela.
- Lançar é dar merge do PR na `main`: o Actions lê a última versão fechada no `CHANGELOG.md` e, se a tag ainda não existe, cria a tag e o Release que a tela Versões lê.
- Cada tarefa mesclada sobe só o último número (`0.3.1`, `0.3.2`…). A lista inteira feita vira `0.4.0`. A `1.0` tem
  meta própria (abaixo), sem data: nada vira release sem o dono testar cada componente.
- **Uma branch de desenvolvimento só: `0.3_dev`.** Nada direto na `main`, que só recebe por PR. Ao fechar uma tarefa: a
  `main` é mesclada na `0.3_dev`, rodam os checks (`python -m ziglang build check -- --tudo`) e o PR `0.3_dev` → `main`
  espera o review. Cada PR atualiza este arquivo e o `CHANGELOG.md`.
- Tag `vX.Y.Z` só na `main`, depois do merge e com o ok do dono.

## Meta da 1.0: tudo no navegador, sem instalar nada

Abrir um endereço no navegador, do PC ou do celular, e ter o projeto inteiro ali: uma tela de seleção (com desenho
de planta) invoca o **aerosim** (projetar e analisar), o **aeroopt** (otimizar) e o **AeroDrive** (voar). As três leem e
gravam o mesmo avião, que fica guardado no navegador e sai pela pasta de downloads. Toda conta roda no aparelho, em
WebAssembly, e o mesmo código sai como executável para o PC. Os métodos de bibliotecas Python (lltdrek, ASB, AVL) ou
vão para o núcleo, ou ficam de fora da web com um aviso; na **1.1**, entram estáticos no WebAssembly (Pyodide, AVL em
wasm).

| Etapa | O que | Depende de |
|---|---|---|
| **W1** | AeroDrive na web (emscripten, toque). **Feito** | — |
| **W2** | Abrir e salvar o avião no navegador. **Feito** | W1 |
| **W3** | Tela de seleção que invoca as aplicações e passa o avião entre elas. **Feito** | W1 |
| **W4** | Publicar no GitHub Pages (feito); falta o PWA (instalar no celular e usar sem internet) | W3 |
| **W5** | As contas do aerosim no núcleo. **Feito** (G28) | — |
| **W6** | Métodos de fora: portar um VLM para o núcleo ou deixá-los opcionais (decisão do dono, G28) | W5 |
| **W7** | Telas em Zig (raylib + raygui). **Feito** (aerosim e aeroopt) | W5 |
| **W8** | Paralelismo na web (G25) | W7 |
| **W9** | As três aplicações na página e no executável único; o dono testa cada componente → `1.0` | W2, W4, W6, W7, W8 |
| **W10** | **1.1:** bibliotecas Python estáticas no WebAssembly | W9 |

## Níveis

Cada tarefa diz em que camada do projeto ela mexe. Uma de Fundação mexe em tudo; uma de Interface, só na tela.

| Nível | O que é |
|---|---|
| **Fundação** | Arquitetura e o que todo o resto usa: contratos entre as camadas, ABI, modelo universal, estrutura de pastas |
| **Cálculo** | Física ou método novo ou corrigido no núcleo (um modelo, um solver, uma correção de fórmula) |
| **Análise** | Uma análise ou aba que junta cálculos que já existem e mostra o resultado (gráficos, verificações) |
| **Interface** | Tela, menus, visual, navegador: nada muda nas contas |
| **Ferramenta** | Testes, checks, perfil, documentação, CI e git |

**Fora desta lista (menor prioridade):** controle não linear; CFD 3D (inclui a perda de tração por corpos atrás da
hélice); CAD (exportar STEP); hardware-in-the-loop no
AeroDrive; dividir o aerosim em programas separados; aeroelasticidade dinâmica; otimização estrutural e FEM; FMEA.

---

## Quadro

Uma tarefa tem três estados: **Não iniciado**, **Em andamento** e **Terminado**. Ela só começa quando as tarefas de que depende estão terminadas (a aba Próximos da página mostra essa ordem). Máximo de 2 em andamento. A **Prioridade** é alta, média ou baixa (— quando ainda não foi dada).

O quadro tem uma tabela por segmento; o segmento é onde fica o grosso do trabalho da tarefa (uma conta nova no núcleo
com uma aba que a mostra fica no **core**, e a aba vira outra tarefa no **aerosim**). As dependências cruzam os
segmentos. As tarefas do aeroopt usam o prefixo **O**, e as da GUI, o **G**. Cada tarefa diz em uma ou duas frases o
que falta; o que já foi feito está no `CHANGELOG.md` e no commit.

A página `tracking.html` do site sai destas tabelas (`zig build tracking`; o build do site roda sozinho): para acrescentar uma tarefa, basta uma linha nova na tabela do segmento. Uma tarefa resolvida fica `Terminado (commit abc1234)` (à mão ou com `zig build tracking -- --feito G26 abc1234`): a página risca o título, liga o commit no GitHub e a tira da aba Próximos (as terminadas saem do quadro quando a versão fecha; o que foi feito fica no `CHANGELOG.md`), que mostra as abertas em ondas, na ordem em que dá para fazê-las. Na página, "Confirmar terminado" (em cada tarefa) e "+ Nova tarefa" abrem uma issue já preenchida, e a Action `tracking.yml` grava a mudança aqui na `0.3_dev` sozinha.

### aerosim

O programa de projeto: abas, etapas do projeto, análises e validação.

| ID | Tarefa | Nível | Depende de | Prioridade | Estado |
|---|---|---|---|---|---|
| T86 | E&C: varrer a posição e o ângulo do tanque de líquido (distância ao CG, embaixo da asa) e mostrar os polos, as qualidades de voo e o passeio do CG de cada caso. Primeiro o plano com as fontes | Análise | G06 | — | Não iniciado |
| T43 | Desempenho → Decolagem: caixa "MTOW para o comprimento de pista", varrendo a massa total ou por componente (cada um ligável, com mín., máx., inicial e passo) | Análise | — | — | Não iniciado |
| T44 | Corrigir a subida simulada (o γ obtido não segue o pedido) e mostrá-la junto da analítica | Análise | — | — | Não iniciado |
| T45 | Desempenho → Curva: uma subaba só, analítica e simulada (hoje está na Missão "curvas") | Análise | — | — | Não iniciado |
| T46 | Desempenho: descida, planeio e pouso, analíticos e simulados | Análise | — | — | Não iniciado |
| T37 | Restrições e normas só como preset do usuário: tirar os limites padrão (MIL-F-8785C, FAR 23.233, RC > 0,5 m/s, φ 75°…); sem preset, a análise só mostra | Análise | — | — | Não iniciado |
| T11 | Arrasto por componente na aba Aerodinâmica (o núcleo já separa asa, EH, EV e fuselagem para o Exportar) | Análise | — | — | Não iniciado |
| T66 | Modelo aerodinâmico do voo na tela. Feito: o campo "modelo aerodinâmico" (faixas, linha sustentadora, tabela) nos Métodos de toda análise que voa e o aviso de asa curta. Falta: mostrar o custo esperado e refinar a malha sozinho na linha sustentadora | Interface | — | — | Em andamento |
| T68 | Aerodinâmica → "tabela de voo": montar a tabela de um método de fora (lltdrek, ASB, AVL), ver C_L, C_D, C_m e as derivadas e usá-la no voo | Interface | T66 | — | Não iniciado |
| T69 | Comparar modelos aerodinâmicos voando a mesma Missão ou Decolagem: curvas sobrepostas e o erro contra a referência | Interface | T66 | — | Não iniciado |
| T70 | Avisar quando a linha sustentadora de Phillips e Snyder roda numa superfície enflechada ou com β (ela não converge ali; Goates e Hunsaker 2021, §II.A). Hoje só o nome do método no avião completo diz isso; falta o aviso por cima da janela | Interface | — | — | Não iniciado |
| T71 | "Hélice tocou o chão" como opção na tela (hoje nada liga o `prop_strike` do núcleo). A folga da pá já está no gráfico de folgas da Missão | Interface | — | — | Não iniciado |
| T74 | Avisar quando o C_L0 sobrescrito numa superfície diverge do perfil (o `conventional` impõe 0,3; o NACA 2412 dá ~0,17) | Análise | — | — | Não iniciado |
| T33 | Aba de controle (piloto automático) | Interface | — | — | Não iniciado |
| T35 | Importar dados medidos (ensaio, voo) e comparar com a simulação | Análise | — | — | Não iniciado |
| T40 | V-n refinado com dados de voo | Análise | T35 | — | Não iniciado |
| T41 | Etapas desatualizadas: cada etapa guarda a assinatura do modelo e, se algo antes dela mudou, fica marcada | Análise | — | — | Não iniciado |
| T126 | Fuselagem genérica e caixa de transporte: corpos com estações (gaiola, fuselado, pods), compartimentos dentro de corpos ou asas, pescoço do motor; depois a caixa de transporte com as peças desmontadas (partições da asa, corpos, tubos do EH/EV e do trem, EH, EV, hélice) | Análise | — | alta | Em andamento (corpos, estações, compartimentos, motor preso a uma peça e trem com três rodas independentes feitos; caixa de transporte em `core/src/organizer` feita: cortes, uniões, corpo oco, pontos extremos + genético + reinserção, vista "Caixa" com cortes em x, y e z. O Micro 2024 cabe; no Micro 2023 sobra uma partição: a solução real tem 0,9 mm de folga, abaixo da grade de colunas. Falta: dar a caixa para a área Modelagem, rodar a arrumação fora da tela (leva 10 a 15 s), regra de apoio opcional) |
| T127 | Sem o patim de cauda, a cauda pode entrar no chão no triciclo e a batida de cauda não é mais vista na decolagem: medir a cauda contra o chão pela geometria (a ponta mais baixa da TDC, do EH e do EV) | Análise | T126 | média | A fazer |
| T128 | Avião a partir do CAD, na aba Projetos: depois de decididos o tipo de asa e a planta, a modelagem importa a montagem do SolidWorks ou do FreeCAD (STEP; STL como alternativa) e cada peça do CAD vira uma peça do avião (superfície, corpo, tubo, roda, motor) com o nome, a posição, a massa e o CG dela. Uma vista mostra o avião montado e as peças separadas, com a planta decidida por cima para ver o que mudou, e o mesmo avião vai para a simulação, para o voo e para a caixa de transporte. Primeiro o plano: o que o STEP traz, quem diz o papel de cada peça e o que fazer com as peças que o avião não representa | Interface | T126 | alta | Não iniciado |
| T129 | Trem de pouso com peças de verdade: o TDP como uma barra só atravessando a fuselagem, com uma roda em cada ponta, e o TDN com o garfo preso na frente dela, como tipos prontos na Montagem. Hoje cada roda tem só uma perna reta até a peça em que se prende | Interface | T126 | média | Não iniciado |
| T130 | CG explícito: régua com os limites no Avião montado e na Montagem, x_CG como razão da CMA e z_CG do chão, tabela do que muda em x e em z, e a Decolagem com o MTOW e os coeficientes em cada x_CG da faixa | Análise | — | alta | Terminado |
| T131 | Estabilidade dinâmica sem voo nivelado: rodar na descida, com o profundor além do curso ou na menor velocidade que voa, dizendo o que falta | Análise | — | alta | Terminado |
| T132 | Motores como lista, até 8, com função (cruzeiro, sustentação ou os dois), sentido de giro e massa própria; elétrica e corpo presos ao motor andam com ele e o CG atualiza | Análise | — | alta | Terminado |
| T133 | Fuselagem livre: blocos (carga, elétrica, motores, apoios, trem), volumes retos que os embrulham e ligações; o tipo é o resultado, não uma lista. Arrasto por volume, desligado por padrão | Análise | T132 | alta | Terminado (falta a Decolagem testar arranjos: T142) |
| T134 | O otimizador escolhe o arranjo da fuselagem, o número de motores e se decola correndo ou na vertical, e guarda o melhor de cada família | Cálculo | T133, T83 | alta | Não iniciado (plano pronto) |
| T142 | Decolagem testa o avião: uma tabela do que variar (incidência da asa, asas guardadas, posição do motor...) com a busca do MTOW em cópias na memória, a tabela dos melhores e "Salvar este" como variante; o editor de peças da Montagem numa janela | Cálculo | T133 | alta | Proposto (esperando o ok) |
| T143 | Contorno do volume da fuselagem livre desenhado numa grade 2D (vista de lado) e extrudado na largura do volume; a caixa reta de hoje é o contorno de 4 pontos, e os blocos precisam caber dentro dele | Interface | T133 | média | Ideia (sem ok) |
| T144 | Todos os tipos de fuselagem de um conjunto de blocos: as partições em volumes e, por par, de que lado um fica do outro (frente, atrás, em cima, embaixo, ao lado), sem sobreposição, nada solto, repetidos e espelhados tirados pela forma, em famílias; o motor sempre fora (frente ou atrás de um volume), a elétrica dentro ou fora mas sempre no volume do motor (cabos); desenho de lado e de cima de todos. Falta: pescoço, pela asa e encaixado no gerador | Cálculo | T133 | alta | Terminado (falta as ligações especiais no gerador) |
| T145 | Fuselagem por molde: a família desenhada numa grade sem medidas (casa = bloco e volume), medidas pelos blocos, regras explícitas (altura do motor, elétrica perto do motor, face livre da carga despachável, quem pode ficar fora) e o lugar (x e z) de Desempenho (motor ou CG). Na Montagem: "+ Casa" e "Molde: regras". Falta a grade desenhável (clicar nas casas) | Interface | T133 | alta | Em andamento (lista de casas pronta) |
| T135 | Ficha da decolagem: tudo o que entra numa rodada numa tela só, com símbolo, unidade, eixo, origem e de onde veio cada valor, e exportar em .xlsx | Análise | T130 | alta | Não iniciado |
| T136 | Desempenho em tabela: MTOW, vazio e carga por altitude, envelope por altitude e arrasto por parte em cada velocidade | Análise | T135 | média | Não iniciado |
| T137 | Limpar os menus: tirar as restrições de projeto, juntar o refino numa janela e pedir cada dado num lugar só | Interface | — | média | Não iniciado |
| T138 | Decolagem leve: uma simulação por massa, parada assim que o resultado está decidido, com o comando melhorado só na massa achada e um x_CG por núcleo | Cálculo | T130 | alta | Terminado |
| T139 | O MTOW em 6GDL do aeroopt com a busca direta da Decolagem (hoje usa a grade, que testa muito mais comandos por massa) | Cálculo | T138 | média | Não iniciado |
| T140 | MTOW em cada CG na tela: arrastar o x_CG e o z_CG e ver o MTOW e a decolagem mudarem na hora, com as outras curvas apagadas; janela para ajustar x_warning, z_warning e a mesa no desenho | Interface | T138 | alta | Terminado |
| T141 | Guardar os gráficos de cada análise no projeto da equipe sem inchar o repositório: menos pontos por curva, compactar antes de cifrar e um arquivo por análise; compactar também os CSVs das entregas | Dados | — | média | Não iniciado |

### GUI

A tela do aerosim. Regra (vitor, 2026-10-30): a GUI é genérica. Nenhum formulário compartilhado tem campo de uma configuração só (tandem, biplano, asa voadora); o que muda de uma configuração para outra ganha uma lista ou um menu por item.

| ID | Tarefa | Nível | Depende de | Prioridade | Estado |
|---|---|---|---|---|---|
| G01 | GUI genérica: tirar o que ainda é de uma configuração só: o campo "deriva na ponta" da Empenagem (vira dispositivo da G03), a regra do tandem em `design/stage_tail.zig` (duas asas sem cauda → profundor na asa 2) e a estática da etapa feita só com a asa 1 e a cauda (G05) | Interface | — | — | Não iniciado |
| G03 | Dispositivos de ponta com menu próprio em Projetar. Falta: "pontas ligadas" virar um dispositivo que liga a outra asa, e os tipos e as contas (Whitcomb, Prandtl) combinados com o dono | Interface | — | — | Em andamento |
| G06 | Estabilidade em duas subabas, estática e dinâmica. Hoje "Avião montado" junta a estática e os modos, e a "Estabilidade dinâmica" (rajada, LAPES, líquido) entra no fim da área: falta separar e dar os nomes | Interface | — | — | Em andamento |
| G08 | Escolher as opções de uma variável de lista numa lista com busca: o seletor já existe (`ListPicker` em `ui/stage.zig`), mas nada o usa; hoje as opções se digitam separadas por vírgula | Interface | — | — | Em andamento |
| G09 | Navegador: lltdrek, ASB e AVL como pacotes do Pyodide (hoje ele já só carrega quando um método de fora é pedido, mas só com o numpy). O "Parar" já existe | Interface | — | — | Não iniciado |
| G11 | Motores e montagem: tirar ou não o "lastro de equilíbrio" da etapa (o CG é só de projeto); espera a decisão do dono | Interface | — | — | Não iniciado |
| G20 | Estabilidade dinâmica: polos, LAPES, sloshing e rajada (feitos). Falta: tanques inclinados e a varredura da posição, da inclinação e de quantos tanques, com os polos, as qualidades de voo e a margem de Lyapunov numa rajada | Interface | — | — | Em andamento |
| G21 | Menu Arquivo: "Salvar como…" (o importar catálogo já está na Biblioteca) | Interface | — | — | Não iniciado |
| G22 | Instalável: o dono testar o `.exe` no Windows | Ferramenta | — | — | Em andamento |
| G24 | Contas longas numa thread, sem travar a janela. Falta: o raio automático das curvas em paralelo | Interface | — | — | Em andamento |
| G25 | Threads no navegador: o código já abre threads só pelo `core.parallel` (no navegador de hoje roda em série). Falta ligar as threads do WebAssembly no build web (`-pthread` no emcc, `atomics` e `bulk_memory`, sem `single_threaded`) e o `coi-serviceworker` no site (a página recarrega uma vez na primeira visita) | Interface | G24 | — | Não iniciado |
| G28 | O aerosim sem Python. Feito também: a polar de arquivo nas etapas e a coluna "calculado" das restrições. Falta: a polar do NeuralFoil nas etapas e a decisão do dono sobre os métodos de fora (um VLM no núcleo ou opcionais), e então tirar o Python do instalável | Interface | — | alta | Terminado (commit baf681f) |
| G30 | Usabilidade (Ctrl+Z, janela vazia, avisos). Falta: refazer (Ctrl+Y) e os outros avisos (T70) | Interface | — | — | Em andamento |
| G31 | Suspeita: a estática clássica da Empenagem não bate com o núcleo: dε/dα = 0,89 (o usual é 0,3 a 0,5), ponto neutro em 27 % da CMA contra 45 % no VLM, conferir a fórmula e o a usado (Etkin e Reid; Raymer) e usar o dε/dα do VLM quando ligado | Cálculo | — | alta | Não iniciado |
| G34 | Suspeita: o modificador de esteira não muda nada ligado com os ganhos padrão (começam em 0). Conferir na fonte o ganho padrão e criar o teste | Análise | — | alta | Não iniciado |
| G35 | Suspeita: no Analisar da asa em caixa, o Resumo dá C_Lmax 2,23 e C_Lα = −3,27/rad, mas a curva chega a 1,1. Conferir a escala por área em `compareSolvers` e o α das derivadas; criar o teste | Análise | — | alta | Não iniciado |
| G36 | Jeito celular da tela. Falta: o aeroopt no jeito celular, a tela nítida em alta densidade e as janelas por cima (refino, condições) | Interface | — | — | Em andamento |
| G45 | Planilha… de hélices: ler os coeficientes Q, T e P (falta saber se a variável é J ou a rotação) e converter C_T/C_P × J para o polinômio do MATLAB (ajuste por mínimos quadrados); avisar quando a hélice do motor não tem dados, em vez de tração zero | Cálculo | — | alta | Não iniciado |
| G46 | Exportar… do Desempenho: as altitudes viram campo na tela (hoje 0, 600 e 1000 m fixas) e gravar vários gráficos selecionados de uma vez também em `.xlsx` | Interface | — | média | Não iniciado |
| G47 | Planilha…: o que falta ler das planilhas da equipe: E&C da planilha de saídas, polares separadas por parte, as três altitudes de uma vez, a planilha de missão (células soltas), extras do motor (Kt, I0, indutância, inércia, amortecimento) e as combinações guardadas como curvas nos gráficos das análises | Interface | — | média | Não iniciado |

### core

O núcleo físico em Zig (`core/`): dinâmica, aerodinâmica, cargas, estruturas, modifiers e a ABI. Serve o aerosim, o AeroDrive e o aeroopt.

| ID | Tarefa | Nível | Depende de | Prioridade | Estado |
|---|---|---|---|---|---|
| T54 | Flape de verdade, por tipo (simples, ventral, fendido, Fowler): ΔC_l máx, ΔC_d, ΔC_m e comando na decolagem e no pouso, com o método escolhido pelo usuário (hoje é só uma deflexão somada à incidência). Primeiro o plano com as fontes | Cálculo | — | alta | Não iniciado |
| T55 | Linha sustentadora das cargas: enflechamento, versão não linear e pós-estol (feitos). Falta: a revisão do dono | Cálculo | — | — | Em andamento |
| T65 | Voar com outro modelo aerodinâmico (faixas, linha sustentadora ou tabela; feitos). Falta a fase C: efeito solo por imagens na linha sustentadora e nas tabelas (Katz e Plotkin, a conferir) | Cálculo | — | — | Em andamento |
| T73 | A malha da simulação põe a força da asa trapezoidal no meio da semienvergadura (na asa enflechada de 25°, o ponto neutro fica 10 % da CMA atrás). Propor a correção; muda os números, então só com o ok do dono | Cálculo | — | — | Não iniciado |
| T90 | Suspeita: no biplano, a linha sustentadora dá ao par 0,89 da asa sozinha e o VLM 0,77 (folga 0,3 m, corda 0,4 m, α 6°). Conferir contra Munk (NACA Report 151) e, se for limite do método, avisar quando a folga for pequena | Cálculo | — | — | Não iniciado |
| T98 | Suspeita: o VLM do núcleo dá C_Lα ≈ 2,19 /rad numa asa retangular de alongamento 1 (convergido na malha), contra ≈ 1,47 de Helmbold (Anderson, Fundamentals of Aerodynamics) e ≈ 1,5 de um VLM independente; em alongamento 6 fica ~2,5 % acima. Achar a causa (esteira, ponto de controle, normal ou área de referência) e validar contra Helmbold com o número no teste | Cálculo | — | alta | Não iniciado |
| T96 | Suspeita: a asa em caixa não ganha nada nos métodos de carga do núcleo (o C_Di fica igual), mas a teoria diz menos induzido (Prandtl, NACA TN 182; Kroo 2001: e ≈ 1,46 com h/b = 0,2). Conferir com o VLM do ASB e o AVL | Cálculo | G03 | — | Não iniciado |
| T97 | Passar as outras interpolações lineares do núcleo (polares, Reynolds, tabelas) para `core/src/math/interpolation.zig`, com a regressão bit a bit | Fundação | — | baixa | Em andamento |
| T57 | Esteira desviada pelo escoamento e com perfil radial (Duivenvoorden et al. 2026; Rethorst), validada contra Stuper (NACA TM 874) | Cálculo | — | — | Não iniciado |
| T62 | Núcleo: efeito diedro (C_lβ −0,139 contra −0,070 do voo no Navion) e C_Lq (4,8 contra 15,9). Achar a causa nas faixas e corrigir com fonte | Cálculo | — | — | Não iniciado |
| T61 | Contribuição da fuselagem (C_mα, C_nβ, C_Yβ) e interferência asa–fuselagem por método da literatura escolhido pelo usuário (hoje o usuário digita ou fica zero). Primeiro o plano com as fontes | Cálculo | — | — | Não iniciado |
| T10 | Reynolds no voo: as faixas da simulação usam a polar do Re de cada faixa (a leitura e a interpolação em Re já existem) | Cálculo | — | — | Não iniciado |
| T08 | Esteira: trimagem com a esteira e o tubo desviado | Cálculo | — | — | Não iniciado |
| T05 | E&C não linear: funções de Lyapunov e região de atração em mapa de calor, com sloshing e vento. Primeiro o plano com as fontes | Cálculo | — | — | Não iniciado |
| T38 | Arquitetura de cargas e aeroelasticidade: interfaces (casos de carga, viga EI/GJ, laço aeroelástico). Primeiro o plano | Fundação | — | — | Não iniciado |
| T16 | Manobras dinâmicas: o 6GDL monta os casos de carga | Cálculo | — | — | Não iniciado |
| T17 | Momento de dobradiça (distribuição na corda, método da literatura) | Cálculo | T38 | — | Não iniciado |
| T18 | Cargas no solo: faltam os casos além do impacto do pouso | Cálculo | T38 | — | Em andamento |
| T20 | Estruturas: arquitetura e banco de materiais (dados do usuário ou da literatura) | Fundação | — | — | Em andamento |
| T21 | Longarina: falta juntar a seção e a flambagem (já no núcleo) aos esforços | Fundação | T20 | — | Em andamento |
| T22 | Tubo de cauda | Fundação | T20 | — | Não iniciado |
| T39 | Redistribuir as cargas para a malha da estrutura | Cálculo | T20 | — | Não iniciado |
| T24 | Rigidez e centro elástico | Cálculo | T21 | — | Não iniciado |
| T27 | Diedro elástico em E&C | Cálculo | T21 | — | Não iniciado |
| T28 | Paralelismo no núcleo | Cálculo | — | — | Não iniciado |
| T29 | Monte Carlo e sensibilidade | Cálculo | T28 | — | Não iniciado |
| T30 | Turbulência Dryden | Cálculo | — | — | Não iniciado |
| T31 | Vento cruzado na decolagem | Cálculo | — | — | Não iniciado |
| T83 | VTOL, nesta ordem: quadplane, tilt-rotor, tailsitter (a Micro 2026 permite, seções 9.4 e 9.5). Primeiro o plano com as fontes | Cálculo | — | — | Não iniciado |

**Caminho das estruturas:** T20 → T21 → T24 → T27; T20 → T22 e T39.

### aerodrive

O simulador de voo em tempo real (Zig + raylib) que pilota o avião projetado. Usa o núcleo com o modelo de faixas e tem o próprio modelo de massas (`core/src/aircraft/params.zig`).

| ID | Tarefa | Nível | Depende de | Prioridade | Estado |
|---|---|---|---|---|---|
| T82 | Voar VTOL: transição e comandos de cada arranjo | Cálculo | T83 | — | Não iniciado |
| T92 | Suspeita: o AeroDrive desenha errado o perfil de quem só aponta o `.dat` (sem `coords`): o "S1223" vira NACA 1223. Ler o `.dat` como a Montagem já lê, com teste do contorno | Cálculo | — | — | Não iniciado |

### aeroopt

O otimizador genérico (MDO) que monta um problema a partir de peças trocáveis e avalia cada candidato no núcleo. Primeiro caso: SAE BRASIL AeroDesign 2026. O aeroopt é todo em Zig (problema e projeto num arquivo só, fluxo e pontuação em blocos, rodada em etapas por avião, sala de cálculo na rede); as buscas ficam no núcleo (`core/src/optim`).

| ID | Tarefa | Nível | Depende de | Prioridade | Estado |
|---|---|---|---|---|---|
| O06 | As duas cargas da Micro no avião: hoje a pontuação divide a carga em água e LAPES, mas o avião voa com uma carga só; falta cada uma com a própria posição de CG | Análise | — | — | Não iniciado |
| O07 | Orquestração das avaliações (vagas fixas no núcleo, cascata, filtro por fidelidade) e reparo antes de avaliar | Cálculo | O06, T28 | — | Não iniciado |
| O08 | Caixa, montagem e desmontagem como sub-problema | Cálculo | O07 | — | Não iniciado |
| O09 | Efeitos desligados na busca e o melhor reavaliado com todos ligados | Análise | O07 | — | Não iniciado |
| O10 | Busca local (Gould e Leyffer) e Lagrangiano aumentado no lugar da penalidade fixa | Cálculo | — | — | Não iniciado |
| O11 | SIMD e GPU no avaliador, só depois de medir | Análise | O07, T47 | — | Não iniciado |
| O14 | Do MDO antigo da equipe: regra 80/20 do trem, variáveis por razão nas partições da asa, inércia da fuselagem como caixa e arrasto das fixações do biplano | Cálculo | — | — | Não iniciado |
| O15 | Topologias: gramática e peças novas no montador (EV entre asas, elevon, motores fora da asa, fuselagem entre asas, conectores com massa, 3+ asas) | Cálculo | — | — | Não iniciado |
| O17 | Suspeita: no núcleo, o C_m da asa voadora não cresce com o elevon além de 20° (cai de 0,059 a −20° para 0,021 a −27,5°). Achar a causa: eficácia do flape, estol da faixa ou C_L limitado | Análise | — | — | Não iniciado |
| O18 | Suspeita: o C_m,ac da asa voadora na etapa não tem o termo da torção com enflechamento (Nickel e Wohlfahrt, a conferir no PDF). Comparar com o núcleo antes de acrescentar | Análise | — | — | Não iniciado |
| O19 | Tandem: a asa de trás tem de entrar como a cauda na estática (profundor na asa 2, decalagem e distância como comandos), com um exemplo de tandem | Análise | — | — | Não iniciado |
| O20 | Asa voadora na pista: falta a decolagem no 6GDL e o winglet como EV | Análise | — | — | Não iniciado |
| O21 | Suspeita: na asa enflechada, a ME da etapa não bate com a do núcleo (12 % vira 18,8 % com 30° de enflechamento e −6° de torção); no tandem, o ponto neutro do núcleo fica ~14 % da CMA atrás. Comparar com a literatura antes de corrigir | Análise | — | — | Não iniciado |
| O23 | Regular 2026: a penalidade de potência (acima de 600 W) pede a potência elétrica de pico em voo, que o avaliador não entrega; os expoentes da eq. 7.5 e o B ≤ 4,0 m estão a conferir no PDF | Análise | — | — | Não iniciado |
| O24 | Missão completa só no melhor de cada geração, fora da nota: diz se o avião cumpre o voo | Análise | — | — | Não iniciado |
| O30 | Busca da E&C guiada pela falha: o estol por superfície como termo, o diedro nos comandos e a escolha do método padrão | Análise | — | — | Não iniciado |
| O31 | Tandem com asas diferentes (área e perfil de trás como variáveis): nenhum voa ainda na Regular 2026, e o MTOW no 6GDL leva 730 s | Análise | — | — | Não iniciado |
| O35 | Tandem: a opção "profundor na frente, aileron atrás" (como no Quickie, a conferir no PDF) | Análise | O31 | — | Não iniciado |
| O36 | Otimizador padrão, sem o usuário escolher: o genético especializado já é o padrão; falta MAP-Elites por categoria e cauda (Mouret e Clune, 2015) e o "automático" (halving entre configurações, fase guiada pela falha, fase memética) | Análise | — | — | Não iniciado |
| O43 | Sala, 2: o aerosim compartilhando variantes ao vivo pela sala. Antes, uma regra de popups: uma peça só (`gui/popup.zig`) com título, gravidade (informação, aviso, pergunta), linhas de texto ou de antes → depois, botões e uma fila (um por vez, na ordem), igual no aerosim e no aeroopt; os seletores e perguntas já existentes em `dialogs.zig` passam a usá-la. Popups: a lista "a transmitir" (antes → depois, tirar linha, Transmitir), o histórico, quem pediu para entrar e o aviso de versão diferente (com o botão para a tela Versões). Feito na v1: janela "Sala…", popups, variantes por campo; faltam tirar linha da lista, apagar/renomear variante e coordenadas longas. Dívida: o `build_info` está copiado no `aerosim/build.zig` e no do launcher | Interface | — | — | Em andamento (v1 pronta, falta o dono testar) |
| O44 | Sala, 3: o navegador entra pela página servida pelo próprio mestre (`http://<ip>:<porta>`, com QR code) e fala com ele por WebSocket, no mesmo protocolo; o mestre é sempre o app instalado | Fundação | — | — | Em andamento (a página entra e ajuda; falta QR, endereço e robustez) |
| O48 | Suspeita: com o problema novo em branco (sem abrir arquivo), "Otimizar" fica rodando sem avaliar nenhum avião, com ou sem sala, e "Parar" não para. Com o Micro 2026 aberto, a mesma rodada avalia os 320. Achar onde a rodada espera | Interface | — | — | Não iniciado |
| O45 | Sala, 4: os tipos do aeroopt na sala: pontuação, regras, restrições, variáveis e a lista de cálculos (sempre como dado) | Interface | — | — | Não iniciado |
| O46 | Sala, 5: mandar arquivos (`.aero` e outros) pelo mesmo canal, em pedaços conferidos | Interface | — | — | Em andamento (o `.aero` vai e volta, conferido por SHA-256, também pelo navegador; falta o dono testar) |
| O38 | Tandem: conferir no Kryvokhatko (2025, pp. 201–211) a faixa de recuo de 3 a 5 cordas e passar a variável de metros para cordas | Análise | O31 | — | Não iniciado |
| T59 | Otimização de perfis (CST com o NeuralFoil ou o XFOIL), objetivo e restrições do usuário. Primeiro o plano com as fontes | Cálculo | — | — | Não iniciado |

### comum

Ferramentas, checks, documentação e git, que valem para os quatro segmentos.

| ID | Tarefa | Nível | Depende de | Prioridade | Estado |
|---|---|---|---|---|---|
| T47 | Perfil de tempo do núcleo: flame graph e tabela por função (Callgrind para o exato) | Ferramenta | — | — | Não iniciado |
| T48 | Snapshot do resultado de cada aba nos checks, com `--aceitar` para mudança intencional | Ferramenta | — | — | Não iniciado |
| T49 | Smoke test de todas as abas: abre sem tela, roda com os padrões e todo gráfico tem dado | Ferramenta | — | — | Não iniciado |
| T50 | `zig fmt --check` nos checks e hook de `pre-push` com os checks rápidos | Ferramenta | — | — | Não iniciado |
| T51 | Tempo como regressão: benchmarks contra a `main`, só aviso | Ferramenta | T47 | — | Não iniciado |
| T52 | Testes de propriedade (simetria, soma das cargas, monotonicidade…), cada lei com fonte | Ferramenta | — | — | Não iniciado |
| T53 | Avisos de documentação nos checks (README em pasta nova, fonte de fórmula no Zig, CHANGELOG no PR) | Ferramenta | — | — | Não iniciado |
| T99 | Projetos (fase 1): linha de comando `aircraftsim-repo` que cria o projeto da equipe como repositório git já configurado (marca, membros, assinatura), importa e exporta `.aero` (variantes viram branches) e serve os projetos na rede local | Ferramenta | — | alta | Terminado (commit baf681f) |
| T100 | Projetos (fase 2): o núcleo lê e grava a pasta do projeto (um arquivo por etapa, marca) e converte pasta ↔ `.aero` | Fundação | T99 | alta | Terminado (commit 2d8ec4f) |
| T101 | Projetos (fase 3): entregas por área com impressão SHA-256 e requisitos por análise; estado em dia/desatualizada nas subabas; a polar entregue pela Aerodinâmica vai para o modelo "tabela" | Fundação | T100 | alta | Terminado (commit 2165d93) |
| T102 | Projetos (fase 4–5): versionamento pelo git (Entregar, Variantes, Atualizar, Enviar, Histórico) e junção campo a campo com as permissões do dono | Fundação | T101 | média | Terminado (commit fe680ea) |
| T103 | Projetos (fase 6): aba Projetos no launcher (Lista, Visão, Áreas, Massas, Variantes em grafo, Evolução) | Interface | T102 | média | Terminado (commit 16145da) |
| T104 | Projetos (fases 7–10): conta GitHub e assinatura automática, servidor na rede pela tela, Cronograma, Otimização, Equipe, tela de início do aerosim e Continuar no navegador | Interface | T103 | baixa | Terminado (commit 7b58c12) |
| T105 | Projetos no navegador: ler e gravar o projeto da equipe direto no GitHub (sem instalar) e a página do anfitrião da rede local | Interface | T104 | baixa | Terminado (commit 4148f64) |
| T106 | Projetos, Google só no PC: cada pessoa entra com a própria conta do Google (que pode não ser a do GitHub), e a conta e os e-mails da equipe ficam só no PC dela, nunca no GitHub nem em repositório. Marcar reunião cria o evento com Meet e convidados e sugere horários livres; sem a conta, continua o link de hoje | Interface | T104 | alta | Terminado (commit 3acfce2; falta o dono registrar o aplicativo no Google e pôr o id em google_app.zon) |
| T107 | Projetos, campos de data humanos: dia, mês, ano e hora em campos separados no padrão brasileiro, com um calendário para escolher (Novo prazo, Marcar reunião e tarefas, estas com início e fim no calendário); a aba Equipe repensada (hoje a tabela de membros fica estranha) | Interface | T104 | alta | Terminado (commit f399b04) |
| T108 | Atualizações com aviso: popup quando há versão nova do programa (os Releases) e quando um projeto da equipe tem mudanças no servidor ou no GitHub, com o botão para atualizar | Interface | T104 | média | Terminado |
| T109 | Projetos no GitHub com controle do usuário: ao criar, perguntar onde (a conta ou uma organização), o nome e se é privado, e nunca publicar sem perguntar; listar os repositórios das organizações; um projeto apagado no GitHub sai da lista (ou vira "só no PC", à escolha) | Interface | T104 | alta | Terminado (commit 02b101f) |
| T110 | `.aero` ao salvar: perguntar se vira projeto da equipe ou continua no `.aero`, com a caixa "não perguntar de novo para este arquivo" | Interface | T109 | média | Terminado (a lista dos arquivos que não perguntam fica no PC, em aerosim_aeronaves/aero_sem_projeto.txt) |
| T111 | Ligar os Projetos ao aerosim e ao aeroopt: os dois abrem e gravam o projeto da equipe (a pasta ou a variante), não só o `.aero`. Primeiro pensar como, porque hoje o aerosim tem o `.aero` como base | Fundação | T104 | alta | Terminado (o aerosim e o aeroopt abrem a pasta do projeto por um .aero de trabalho fora do git; salvar volta para a pasta) |
| T112 | Visão do projeto com o avião em 3D e uma lista clicável dos componentes (asa, empenagem, motor…) que mostra o que já rodou em cada um | Interface | T103 | média | Terminado (Visão: 3D com as peças clicáveis, a lista, os números da peça e as entregas das áreas dela) |
| T113 | Aviões de exemplo completos: rodar todas as análises deles (só rodar, sem criar nada novo), gravar as entregas no `.aero` e criar variantes, para a visão dos Projetos ter o que mostrar. Ficam em `data/aircraft` mesmo (exceção à regra 7 dada pelo dono em 2026-12-20, por serem os exemplos) | Ferramenta | T112 | média | Terminado |
| T114 | Suspeita: no carimbo da tela inicial, o texto longo (a versão "0.3.4 em desenvolvimento (…)") passa por cima da coluna do lado; cortar o texto na largura da célula | Interface | — | alta | Terminado (commit 6b49ed6) |
| T115 | Suspeita: no Debian do dono, "Abrir no navegador" do login do GitHub não abre nada (nem o link). Conferir os abridores (`xdg-open`, `gio`) e o ambiente do processo | Interface | — | alta | Em andamento (o log e o aviso estão prontos; falta o navegador.log do PC do dono) |
| T116 | Projetos em duas partes com barra lateral: "Projeto" (Visão, Áreas, Massas, Variantes, Evolução, Otimização) continua na tela em Zig e "Time" (histórias no jeito do Jira, cronograma, equipe, reuniões) vira página HTML servida pelo programa. Primeiro desenhos para o dono escolher | Interface | T104 | média | Terminado |
| T117 | Configurações na tela inicial do programa instalado: entrar e sair do GitHub e do Google deste PC e escolher o arquivo do aplicativo do Google | Interface | T106 | média | Terminado |
| T118 | Sincronizar aerosim e Projetos: abrir um projeto sem avião cria o avião dele; tirar "Novo/Abrir projeto" das etapas (um projeto só, o da equipe); Salvar com histórico (commit com "o que mudou"); "Importar .aero…" num projeto abre numa variante nova | Fundação | T111 | alta | Terminado |
| T119 | Time dentro do programa em Zig (sem página HTML nem servidor local): Histórias em quadro de arrastar com sprints, Cronograma, Equipe e Reuniões; clicar num item abre para editar ou excluir | Interface | T116 | alta | Terminado |
| T120 | Dados da equipe no git cifrados (chave do grupo para cada membro, pela chave pública dele) e agenda da equipe no Google Calendar ao criar o grupo | Fundação | T119 | alta | Terminado |
| T121 | Lista dos Projetos com barra lateral e Excluir; cifrar o projeto inteiro (avião e variantes, como o git-crypt) e chave própria do navegador no site | Interface | T120 | alta | Em andamento (lista, Excluir, sprints, convite e cifra do projeto feitos; falta a chave do navegador) |
| T122 | Papéis no projeto da equipe: capitães, áreas e subáreas, revisores, pedidos para juntar na principal com aprovação assinada, e a conferência da principal em cada PC | Interface | T121 | alta | Terminado |
| T123 | Editar e excluir membro (com troca da chave da equipe) e commits sem o e-mail de ninguém | Fundação | T121 | alta | Terminado |
| T124 | Baixar e enviar por SSH com a chave do PC, para quem não tem conta no GitHub | Fundação | T121 | alta | Em andamento (feito no programa; falta conferir contra o GitHub num PC de verdade) |
| T125 | No site, o aeroopt trava a página durante a rodada (o Parar não responde): rodar a busca fora da tela, com os aviões aparecendo e o Parar funcionando | Interface | — | alta | Em andamento (a página não trava e o Parar responde; no problema novo, o primeiro avião ainda leva mais de 45 s: falta medir onde) |

---

## Itens por área (aerosim)

Cobertura do que o aerosim calcula e mostra. O núcleo, o AeroDrive e o aeroopt entram aqui pelo que aparece na GUI.
Onde cada coisa mora no código fica em `docs/AREAS.md`.

Legenda das colunas **Código** e **GUI**: ✅ coberto (na GUI: roda e mostra); 🟡 parcial; ❌ não existe.

### 1. Aerodinâmica

| ID | Tópico | Código | GUI | Tarefa | Observação |
|---|---|---|---|---|---|
| AE-01 | Biblioteca de perfis, polares 2D por Reynolds | ✅ | ✅ | — | Perfis |
| AE-02 | Asa finita: núcleo (VLM, linha sustentadora), lltdrek, ASB, AVL | ✅ | ✅ | T70 | a linha sustentadora de Phillips e Snyder não converge com enflechamento nem β; a de Goates e Hunsaker sim |
| AE-03 | Asa por partições, perfil por seção | ✅ | ✅ | — | Projetar |
| AE-04 | Polar do avião completo | ✅ | ✅ | — | Aerodinâmica → Analisar |
| AE-05 | Dispositivos de ponta de asa | ✅ | ✅ | G03 | Projetar → Dispositivos |
| AE-06 | Arrasto por componente | 🟡 | ❌ | T11 | o núcleo separa por grupo para o Exportar |
| AE-07 | Downwash na cauda | 🟡 | 🟡 | G31 | empírico na simulação; ferraduras nas cargas |
| AE-08 | Efeito solo (McCormick) | ✅ | ✅ | — | modifier `solo.mccormick` |
| AE-09 | Efeito solo por imagem (inclui a mesa) | 🟡 | ✅ | T65 | feito no VLM (modifier `solo.vlm_image`); falta a mesa e a imagem na linha sustentadora do voo |
| AE-10 | Esteira da hélice nas superfícies | 🟡 | 🟡 | T08 | `esteira.disco`; tubo reto, trimagem sem esteira |
| AE-11 | Reynolds no núcleo | 🟡 | 🟡 | T10 | polares por Re em Perfis; o voo ainda não usa |
| AE-12 | Distribuição ao longo da envergadura a um α | ✅ | ✅ | — | Analisar e Cargas → Distribuição |
| AE-13 | Comparação com ensaio | ❌ | ❌ | T35 | |
| AE-17 | Flape (ΔC_l, ΔC_l máx, ΔC_d, ΔC_m; comando na decolagem e no pouso) | 🟡 | ❌ | T54 | hoje só deflexão fixa na incidência da faixa |
| AE-18 | Otimização de perfis | ❌ | ❌ | T59 | futuro |
| AE-19 | Modelo aerodinâmico do voo selecionável (faixas, linha sustentadora, tabela) | ✅ | ❌ | T66 | `core/src/physics/aeromodel.zig`; o padrão e o AeroDrive não mudam |
| AE-20 | Linha sustentadora de Goates e Hunsaker (derrapagem, enflechamento) | ✅ | 🟡 | T70 | nas abas Cargas e Aerodinâmica; falta o aviso |
| AE-21 | Tabela de voo de qualquer método (lltdrek, ASB, AVL) | 🟡 | ❌ | T66 | `core/src/physics/aerotable.zig` |
| AE-22 | Comparar modelos aerodinâmicos voando a missão | ❌ | ❌ | T69 | |

### 2. Desempenho

| ID | Tópico | Código | GUI | Tarefa | Observação |
|---|---|---|---|---|---|
| DE-01 | Motor + hélice + bateria | ✅ | ✅ | — | Desempenho → Tração |
| DE-02 | Biblioteca de motores e hélices | 🟡 | 🟡 | G21 | Biblioteca |
| DE-03 | Comparação de conjuntos motopropulsores | 🟡 | 🟡 | — | etapa Motores |
| DE-05 | Ajuste de ensaio dinâmico de hélice | ❌ | ❌ | G45 | |
| DE-06 | Decolagem com pista limitada / mesa | ✅ | ✅ | — | |
| DE-07 | Decolagem com vento cruzado | ❌ | ❌ | T31 | |
| DE-08 | MTOW × altitude-densidade | ✅ | ✅ | — | |
| DE-09 | Subida, nivelado, envelope | ✅ | ✅ | T44 | a subida simulada está errada |
| DE-10 | Curvas com fator de carga | ✅ | ✅ | — | Missão → curvas |
| DE-11 | Planeio | ✅ | ✅ | — | |
| DE-12 | Pouso | ✅ | ✅ | — | etapa "pouso" da Missão |
| DE-13 | Consumo por fase de voo | ✅ | ✅ | — | Missão: consumo por etapa (com corrente de pico) |
| DE-15 | Monte Carlo e sensibilidade | ❌ | ❌ | T29 | |
| DE-16 | Turbulência contínua | ❌ | ❌ | T30 | |

DE-04 (perda de tração por corpos atrás da hélice) foi para as Torres, com o CFD 3D.

### 3. Estabilidade e Controle

| ID | Tópico | Código | GUI | Tarefa | Observação |
|---|---|---|---|---|---|
| EC-01 | Estática longitudinal (PN, ME) | ✅ | ✅ | G31 | |
| EC-02 | ME × xCG com ênfase | ✅ | ✅ | — | |
| EC-03 | Passeio do CG (LAPES, líquido) | ✅ | ✅ | — | Missão |
| EC-04 | Limite dianteiro do CG pela rotação | ✅ | ✅ | — | |
| EC-05 | Diagrama tesoura | ✅ | ✅ | — | |
| EC-06 | Trimagem | ✅ | ✅ | — | |
| EC-07 | Dimensionamento de EH/EV e comandos | ✅ | ✅ | — | |
| EC-08 | Vento de través no pouso | ✅ | ✅ | T37 | leme com 0,2 V_S de través (FAR 23.233) |
| EC-09 | Taxa de rolamento | ✅ | ✅ | — | aileron por φ em t (MIL-F-8785C) |
| EC-10 | Dinâmica: modos e respostas | ✅ | ✅ | — | |
| EC-11 | Qualidades de voo (MIL-F-8785C) | ✅ | ✅ | — | |
| EC-12 | Vento lateral/frontal nos polos | ❌ | ❌ | T05 | |
| EC-13 | Polos com sloshing | ✅ | ✅ | — | Estabilidade dinâmica |
| EC-14 | Diedro elástico | ❌ | ❌ | T27 | |
| EC-15 | Comparação com voo real | ❌ | ❌ | T35 | |
| EC-16 | Inverter a rotação de qualquer motor | ✅ | ✅ | — | |
| EC-17 | Posição e ângulo do tanque de líquido × modos | ❌ | ❌ | G20 | os tanques já vão em qualquer lugar; falta a inclinação e a varredura |
| EC-18 | Estabilidade em duas subabas, estática e dinâmica, da configuração inteira | ✅ | 🟡 | G06 | a estática do avião inteiro está no núcleo; falta separar as subabas |

### 4. Cargas

| ID | Tópico | Código | GUI | Tarefa | Observação |
|---|---|---|---|---|---|
| CA-01 | Distribuição por superfície (V, n, rpm, com/sem hélice) | ✅ | ✅ | — | aba Cargas |
| CA-02 | Vista 3D e gráficos | ✅ | ✅ | — | aba Cargas |
| CA-03 | Casos do V-n | ✅ | 🟡 | — | `core/src/loads/vn.zig` |
| CA-04 | Rajada (fórmula e norma escolhidas pelo usuário) | ✅ | ❌ | — | `core/src/loads/vn.zig` |
| CA-05 | Manobras dinâmicas | ❌ | ❌ | T16 | |
| CA-06 | Cortante, fletor, torsor | ✅ | ❌ | — | `core/src/loads/internal.zig` |
| CA-07 | Momentos de dobradiça | ❌ | ❌ | T17 | |
| CA-08 | Cargas no solo | 🟡 | ❌ | T18 | impacto do pouso em `core/src/structures/gear.zig` |
| CA-09 | Redistribuição das cargas para a estrutura | ❌ | ❌ | T39 | |
| CA-10 | V-n com dados de voo | ❌ | ❌ | T40 | |
| CA-11 | Cargas pelo VLM do AeroSandbox | ✅ | ✅ | — | aba Cargas → Método |

### 5. Aeroelasticidade

| ID | Tópico | Código | GUI | Tarefa |
|---|---|---|---|---|
| AL-01 | Rigidez e centro elástico | ❌ | ❌ | T24 |
| AL-02 | Divergência | ✅ | ❌ | — |
| AL-03 | Reversão de comando | ✅ | ❌ | — |
| AL-04 | Modos e flutter | ✅ | ❌ | — |

### 6. Estruturas

| ID | Tópico | Código | GUI | Tarefa | Observação |
|---|---|---|---|---|---|
| ES-01 | Massas e inércias | ✅ | ✅ | — | Montagem |
| ES-02 | Longarina | 🟡 | ❌ | T21 | seção e flambagem em `core/src/structures` |
| ES-03 | Tubo de cauda | ❌ | ❌ | T22 | |
| ES-04 | Materiais | 🟡 | ❌ | T20 | dados do usuário; nunca dos relatórios de referência |
| ES-05 | Trem | ✅ | ❌ | — | `core/src/structures/gear.zig` |

### 7. Elétrica — fora do escopo

Escolher bateria, servos e cabos é trabalho da área de elétrica. A Missão mostra só o que a simulação já calcula: a
corrente média e a de pico por etapa e o consumo.

### 8. Integração / Projeto

| ID | Tópico | Código | GUI | Tarefa | Observação |
|---|---|---|---|---|---|
| IN-01 | Mini-MDO (pontuação) | ✅ | ✅ | — | o aeroopt faz o problema inteiro |
| IN-02 | Projeto do zero em etapas | ✅ | ✅ | — | `aerosim/design` |
| IN-03 | Montagem sem exigir decolagem | ✅ | ✅ | — | |
| IN-04 | Tração e Missão dentro de Desempenho | ✅ | ✅ | — | |
| IN-05 | xCG em % CMA | ✅ | ✅ | — | |
| IN-06 | Checklist do avião | ✅ | ✅ | — | |
| IN-08 | Volume e arranjo da caixa | ❌ | ❌ | O08 | sub-problema do aeroopt |
| IN-09 | Tempo de montagem e desmontagem | ❌ | ❌ | O08 | |
| IN-11 | Etapas desatualizadas (assinatura do modelo) | ❌ | ❌ | T41 | |
| IN-12 | Restrições, normas e métodos só por preset do usuário | ❌ | ❌ | T37 | |
| IN-13 | Asas ligadas (tandem, biplano) | ✅ | ✅ | — | interferência no modifier `interferencia.asas` |
| IN-14 | Motores livres (nariz + asa + propulsora) | ✅ | ✅ | — | Desempenho → Tração |

### 9. Controle

| ID | Tópico | Código | GUI | Tarefa |
|---|---|---|---|---|
| CO-01 | Piloto automático genérico (autotune) | ✅ | ✅ | — |
| CO-02 | Aba de controle | ❌ | ❌ | T33 |

### Fora da lista

- **Opcionais** (dependem de dados de cada um): IN-07, banco histórico de pesos; IN-10, circuito real medido no mapa.
- **Ajuste de interface:** DE-14, massa total controlada na pista.
- **Torres:** AE-14, CFD 3D (inclui DE-04); AE-15, CAD; AL-05, aeroelasticidade dinâmica; ES-06 e ES-07, otimização
  estrutural e FEM; CO-03, SMC e NN-MPC; CO-05, helicóptero (o VTOL é a T83).
- **Infraestrutura:** hash da ABI ✅, modifiers ✅, colisão ✅, checks de regressão ✅; integrador adaptativo, números
  duais e SIMD em aberto; paralelismo (→ T28); testes de propriedade 🟡 (→ T52).

---

## Progresso da lista (0.4 quando chegar ao fim)

São os itens das seções 1 a 9 com ✅ na GUI. Recontado em 2026-11-21 na `0.3_dev`: o efeito solo por imagem (AE-09,
feito no VLM) e a distribuição a um α (AE-12, que a aba Cargas mostra) passaram a contar.

| Seção | ✅ na GUI / itens |
|---|---|
| 1. Aerodinâmica | 8 / 19 |
| 2. Desempenho | 8 / 14 |
| 3. Estabilidade e Controle | 13 / 18 |
| 4. Cargas | 3 / 11 |
| 5. Aeroelasticidade | 0 / 4 |
| 6. Estruturas | 1 / 5 |
| 8. Integração | 8 / 12 |
| 9. Controle | 1 / 2 |
| **Total** | **42 / 85 (49 %)** |
