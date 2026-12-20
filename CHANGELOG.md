# Changelog

Versões da `main`. A regra de versão está em `docs/TRACKING.md` → Versões.

## v0.3.3 (na `0.3_dev`, em andamento)

- As análises de Aerodinâmica, Estabilidade, Desempenho (voo nivelado), Cargas (superfícies) e Estruturas (verificação) ganharam o botão "Entregar…": o resultado de agora vai junto do avião, com quem entregou, quando, uma mensagem e uma impressão do que a análise leu do avião. Quem abre o avião em outro PC vê embaixo do Rodar de quem é a entrega que a análise usa e se ela está em dia ou desatualizada (o avião mudou no que ela leu). A polar entregue pela Aerodinâmica passa a ser a tabela do modelo aerodinâmico "tabela", então o Desempenho e a Missão podem usar a polar entregue sem rodar a Aerodinâmica de novo. Antes, cada área tinha que rodar tudo de novo no próprio PC.
- A tela inicial ganhou "Projetos da equipe": a lista dos projetos da equipe (com quem é o dono, quantas variantes, a última entrega e se está em dia com o servidor) e, ao abrir um, o painel com a situação de cada área (definida, desatualizada ou faltando), os números entregues por cada uma, a planilha de massas com a divisão por área, o grafo das variantes no tempo (clique numa para ver o que mudou em relação à principal; botão direito para trocar, juntar, renomear, arquivar e, só para o dono, tornar principal e remover), a evolução da massa vazia, da margem, do C_L máximo e da pontuação ao longo das entregas, e a janela Juntar, que pergunta só os campos que mudaram dos dois lados. Dá para abrir um projeto de um endereço, importar um `.aero` como projeto novo ou como variante e exportar a variante aberta em `.aero`. Antes, só a linha de comando lidava com os projetos da equipe.
- Em "Projetos da equipe" dá para entrar com a conta do GitHub: aparecem os repositórios que são projetos (da conta e das organizações), um clique baixa o projeto, e "Enviar" num projeto sem servidor cria o repositório privado e manda tudo. A senha fica no cofre do sistema (Gerenciador de Credenciais no Windows, chaveiro no Linux) e nunca no endereço do projeto. Cada PC ganha sozinho uma chave que assina as entregas, cadastrada na conta para o GitHub mostrar "Verified"; o próprio programa assina e confere, sem precisar do ssh-keygen. Antes, era preciso configurar o git e as chaves à mão.
- "Hospedar na rede" em "Projetos da equipe": o PC vira o servidor dos projetos da equipe na rede local, sem GitHub e sem internet, e mostra o endereço, o QR code e a senha da equipe. Os outros PCs acham o servidor em "Procurar na rede local", entram com a senha e baixam o projeto com um clique. Antes, isso só existia pela linha de comando.
- Nova ferramenta de linha de comando para o projeto da equipe virar um repositório git (`teams_project/aircraftsim_repo.py`, só precisa do Python e do git). Ela cria o projeto já configurado, com a lista de membros e as entregas assinadas pela chave de cada PC, importa um `.aero` (cada variante vira um ramo) e exporta de volta, e hospeda os projetos na rede local: os outros PCs acham o servidor sozinhos, entram com a senha da equipe sem que ela passe aberta pela rede, e o servidor só aceita entregas assinadas por membros aprovados; apagar variantes, passar por cima e mudar os membros é só do dono.
- Correção: o site não montava, porque o aeroopt no navegador tentava abrir threads, que o navegador de hoje não tem. Agora o mesmo código usa threads no app instalado e roda em série no navegador.
- Correção: um pull request agora confere se o site, o Windows e o Linux compilam, sem montar os pacotes; antes o erro só aparecia na hora de publicar.
- A sala de cálculo do aeroopt agora também aceita quem está no navegador: o app que abre a sala serve a página do aeroopt na mesma porta, e quem abre o endereço mostrado na janela "Sala…" entra com a senha e ajuda a avaliar os aviões, sem instalar nada. A janela do mestre mostra também um QR code com esse endereço, para abrir pela câmera do celular.
- Segurança da sala: antes, o resumo da senha ia sempre igual e quem escutasse a rede podia repeti-lo para entrar; agora cada entrada responde a um desafio novo. Cada senha errada de um computador faz esperar o dobro antes da próxima tentativa e, depois de 10, ele fica bloqueado até a sala fechar. Uma conexão que não entra na sala em 10 segundos cai, e um computador não abre mais que 8 conexões, então conexões paradas não travam mais a sala. Uma página de outro site não consegue abrir a sala.
- No navegador do celular, o aerosim, o aeroopt e o AeroDrive ficavam borrados: a imagem era desenhada com os pixels da página (cerca de 412 de largura) e esticada pelo navegador até os pixels da tela (1080). Agora o desenho usa os pixels reais da tela, e as letras e o 3D saem nítidos. Os botões continuam do mesmo tamanho, e no computador nada muda.
- No aerosim do navegador, "Salvar" não fazia nada quando nenhum avião estava aberto, e com avião aberto gravava numa pasta da memória da página, que some ao fechar a aba. Agora ele pergunta onde gravar no computador (no Chrome e no Edge; nos outros navegadores o arquivo vai para os downloads) e grava um `.aero` com o avião e o projeto juntos, pronto para passar a outra pessoa da equipe, que abre com "Abrir…". Guardar uma asa no navegador não pede mais uma pasta: o projeto fica na página até o "Salvar".
- No aerosim do navegador, os botões "abrir do computador" e "início" da página ficavam por cima do "Modo escuro". Agora o "Abrir…" do próprio programa já abre o seletor do computador, e o "Início" fica no cabeçalho, ao lado do "Salvar".
- A sala do aerosim agora compartilha o avião inteiro: "Enviar avião" na janela "Sala…" manda o `.aero` (com o projeto, os perfis e as hélices) a todos, e quem é aceito na sala já recebe o avião aberto do mestre. Quem recebe escolhe se abre. O arquivo chega conferido pelo SHA-256; se vier diferente do que saiu, não é entregue. Antes, a sala só levava as mudanças campo a campo, e quem entrava precisava já ter o mesmo avião.
- O aerosim do navegador agora entra numa sala: o aerosim instalado que abre a sala serve a página do aerosim na mesma porta, e a janela "Sala…" mostra o endereço e um QR code. Quem abre o endereço entra com a senha, recebe o avião e pode mandar o dele de volta. Antes, o aerosim do navegador não tinha sala.
- O aeroopt agora pergunta, ao abrir, em que pasta gravar as rodadas, na janela de pasta do próprio sistema. Se a pessoa cancela, um aviso mostra a pasta padrão (`Documentos/AircraftSimulation/rodadas_aeroopt`). Antes, as rodadas iam para dentro da pasta da versão instalada: sumiam da vista ao trocar de versão, o desinstalador apagava, e no AppImage nada era gravado.
- O aeroopt agora grava todos os aviões tentados, não só o melhor de cada um. Cada avião da busca monta muitos outros dentro dele (nas etapas Voa e Superfícies e nas partes otimizadas) e fica com o melhor; esses outros vão para um arquivo novo, `tentativas_*.csv`, linha a linha enquanto a rodada anda. A planilha dos aviões da busca também é regravada a cada segundo durante a rodada, então uma rodada parada no meio não perde mais nada.
- No aerosim, "Salvar" de um avião aberto dos exemplos sugeria a pasta dos exemplos, que fica dentro da versão instalada e some ao trocar de versão ou desinstalar. Agora sugere `aerosim_aeronaves/avioes`, na pasta pessoal, junto dos projetos.
- Cargas deixou de ser uma página só e virou seis subabas. "Casos de carga" guarda a lista de casos do avião, a que as outras subabas mandam e a que se escreve à mão. "V-n" faz o diagrama de manobra e de rajada com os números da norma que a pessoa põe. "Voo dinâmico" voa no 6GDL as manobras da norma (profundor, rolamento, leme) e as rajadas, e manda os picos de n, de ângulo e de taxa como casos. "Superfícies" é a página de antes, agora com a escolha de um caso da lista e com cortante, fletor e carga por nervura. "Solo" dá a reação de cada roda nos casos de pouso e de rolagem, com o fator de pouso do impacto do trem. "Aeroelasticidade" dá a divergência, a reversão do aileron e o flutter de uma superfície. Ainda sem os testes contra a literatura.
- Nova área Estruturas, com quatro subabas: "Materiais" (os números de cada material, sempre da pessoa), "Componentes" (longarinas e tubos, com a seção, o material e o apoio), "Verificação" (a flecha, a tensão e a margem de cada componente com os casos ligados, pelo critério de falha escolhido) e "Trem de pouso" (os esforços e as margens de cada tubo do trem num caso de solo). Os materiais, os componentes e os casos valem enquanto o programa está aberto; ainda não vão para o arquivo do avião.
- A densidade do ar pela altitude era calculada em sete lugares, com dois expoentes diferentes (4,2559 e 4,25588), e a gravidade estava escrita em mais de vinte. Agora há uma conta só da atmosfera padrão e uma constante só para cada número físico, com a fonte. O Dimensionamento e as restrições, que usavam o expoente arredondado, passam a dar a mesma densidade que o resto do programa (a diferença fica na quinta casa).
- O refino dos solvers (iterações, tolerâncias e passos) era um valor só para o programa inteiro: com duas contas ao mesmo tempo, como as threads do aeroopt ou uma análise rodando enquanto outra começa, o refino de um avião podia valer no meio da conta de outro. Agora cada avião leva o seu refino para dentro da conta, e duas contas ao mesmo tempo não se misturam. As etapas do Dimensionamento usam o refino padrão, como já usavam na prática.
- O jeito de ler o avião e de passá-lo para a simulação morava dentro do AeroDrive, e o aerosim e o aeroopt dependiam do simulador para abrir um avião. Agora isso é uma parte própria do núcleo, que os três programas usam igual. Nada muda na tela.
- A corda média aerodinâmica era calculada em quatro lugares, e a Montagem usava uma conta diferente das outras, que ignorava a corda de referência escolhida e as asas desligadas. Agora há uma conta só, e a mensagem de "quanto falta para o CG de projeto" da Montagem usa a mesma corda que a Estabilidade.
- Correção: abrir um projeto ou mexer em qualquer etapa do Dimensionamento montava o avião de novo a partir do modelo padrão e gravava por cima do arquivo, e o que a pessoa tinha mudado na Montagem (trem, tanques, carga, percurso, piloto automático) se perdia. Agora abrir um projeto não regrava nada, e uma etapa só troca a parte dela do avião (os requisitos, as superfícies ou os motores e as massas) e as partes das etapas que vêm depois. O resto fica como a pessoa deixou.
- Correção: a Missão guardava a tabela de massas e os MTOW salvos pelo nome do avião e pelo percurso, então mexer na massa ou em qualquer outra coisa do avião mantinha os números do avião de antes. Agora qualquer mudança no avião refaz essas tabelas.
- Correção: a Decolagem da Missão testava os xCG da faixa de Empenagem e comandos do projeto aberto mesmo com outro avião rodando. Agora a faixa vai dentro do avião quando o Dimensionamento o monta, e cada avião testa a sua; um avião sem a faixa testa só o próprio xCG.
- Por dentro: a sala do aerosim e as do aeroopt (a de quem otimiza, a de quem ajuda e a de quem ajuda pelo navegador) passaram a pertencer à janela que as abre, e não mais a variáveis soltas do programa; a memória delas só é reservada quando a janela Sala… abre pela primeira vez. O aeroopt usa uma lista só das salas da rede, a da própria sala, em vez de uma segunda só da janela.
- Na tela Teclado e controle do AeroDrive dá para trocar tudo ali mesmo: clicar no que está escrito ao lado de uma peça do controle (inclusive "livre") abre a escolha do que ela faz, com os dois eixos de cada analógico e os quatro botões do direcional; clicar numa tecla da legenda espera a tecla nova, e cada função aceita duas teclas. Uma tecla ou um botão usado em duas funções fica em vermelho, piscando. O jeito escolhido pode ser guardado como um modo de controle ("Guardar como novo"), escolhido depois na mesma tela, regravado ou apagado; o Padrão continua lá.
- As salas do aerosim e do aeroopt anunciam o que oferecem (o estado do avião, no aerosim; a fila de contas, no aeroopt) e cada programa só lista as salas que sabe usar. Antes, o aerosim mostrava e deixava entrar numa sala de contas do aeroopt; agora ela nem aparece, e um pedido assim é recusado com o aviso "a sala é de outro programa". A lista também passou a avisar "código diferente" com o mesmo teste da entrada (os fontes do build), em vez de comparar só o número da versão, que dizia "mesma versão" para uma sala que depois recusava.
- Por dentro: a janela Sala… do aerosim e a do aeroopt desenham a parte comum (o seu nome, a senha, o nome da sala nova e a lista das salas da rede com o aviso "código diferente") com o mesmo código, em vez de cada programa ter a sua cópia.
- Cargas e Estruturas abrem com o que o avião já sabe: no V-n, a massa e a densidade vêm do avião (antes eram 0); no Voo dinâmico, o curso máximo do profundor, do aileron e do leme vem do curso das superfícies no arquivo. A norma (n máximo e mínimo, V_C, V_D, rajadas e fator de segurança) é digitada uma vez só: o número escrito no V-n aparece igual no Voo dinâmico, e o fator de segurança também no Solo. Componentes já abre com uma longarina por superfície do avião, e o botão "como no avião" refaz essa lista.
- Cargas pede só o que é de cargas. A massa, a densidade e a curva C_L do avião vêm da Montagem e da mesma conta da Estabilidade, e não são mais campos do V-n (a massa usada agora é a do avião inteiro, com a carga paga). No Voo dinâmico, V_A sai do estol e da norma, e o curso de cada comando vem do arquivo (ou do estol da superfície, como no AeroDrive). No Solo, as rodas, a mola e o amortecedor são os do trem da Montagem. Na Aeroelasticidade, a rigidez vem do componente de Estruturas (o caixão também, pela célula fechada), e a massa por metro, a corda do aileron e a densidade vêm do avião. O refino do VLM e o passo do pouso foram para o Refino dos Solvers. As abas que são tabelas (Casos de carga, Voo dinâmico, Solo, Materiais, Componentes e Trem de pouso) mostram as tabelas na área grande. A linha de explicação no alto foi para o "?" ao lado do Rodar, e o Rodar das abas só de tabelas não fica mais apagado.
- Os casos de carga, os materiais e os componentes de Estruturas agora vão junto com o avião no "Salvar" (dentro do .aero) e voltam ao abrir o arquivo. Antes, fechar o programa perdia tudo.
- Por dentro: a viga de Estruturas, o pórtico do trem de pouso e o flutter usam a mesma matriz de rigidez de viga, em vez de três contas separadas. A viga, os critérios de falha e as cargas no solo ganharam testes com o número da literatura.
- Estruturas não pede mais o que Cargas já calcula. A Verificação carrega cada longarina com a sustentação ao longo da superfície dela, do jeito que Cargas → Superfícies calculou, e não mais com uma forma escolhida (Schrenk, elíptica ou uniforme) e uma fração do peso digitada. O Trem de pouso põe em cada roda a reação que o Solo deu para ela, no lugar da fração do peso. Sem essas rodadas, a aba diz qual rodar antes.
- Em Opções do AeroDrive, "Controle" virou "Teclado e controle": a tela desenha o controle, com o que cada analógico, gatilho e botão faz no esquema em uso, e o teclado, com as teclas do voo destacadas e a legenda do que cada uma faz; o que está apertado acende na hora. A tela de antes, com o esquema, as curvas e a troca de botões, continua lá dentro, em "Avançado".
- Os menus do AeroDrive ficaram no padrão novo: cada tela é um cartão redondo sobre o fundo, branco no modo claro e quase preto no escuro. No menu inicial o cartão fica à esquerda, com a logo do modo em uso (a azul no claro, a laranja no escuro), o nome "AeroDrive" com o brilho que passa por ele, como o nome do avião no aerosim, e um botão no canto para trocar entre o modo claro e o escuro (que também está em Opções).
- O AeroDrive ganhou o modo escuro, o mesmo do aerosim e do aeroopt (fundo quase preto, texto claro e o destaque laranja), ligado em Opções → "Modo escuro" e lembrado entre uma abertura e outra. No Som, o rótulo "Vento de teste" não fica mais por baixo da barra.
- A pausa do AeroDrive ficou no painel escuro e redondo do voo, com menos itens e na ordem do que se usa mais: Continuar, Recomeçar, Gravar, Opções (controle, câmera, som, voos gravados e tela cheia, a mesma tela do menu inicial), Menu inicial e Sair do jogo. No navegador, "Sair" não aparece.
- No voo do AeroDrive, o painel de cima e os números (V, h, α, n e o estado) saíram. Embaixo, no meio da tela, fica um horizonte artificial que gira com a rolagem e sobe e desce com a arfagem. No canto de baixo, à esquerda, fica o painel dos comandos, com quem pilota no alto, e logo abaixo ficam as dicas dos botões, centradas. No celular (com toque) não há painel nenhum: a tela fica para o voo e os manches.
- O aeroopt agora exporta para o Excel do mesmo jeito que o aerosim: o botão direito de um gráfico ou tabela monta o `.xlsx` e mostra a prévia antes de gravar (antes saía só CSV), e as variáveis do problema também passam pela prévia ("Exportar Excel…"; o JSON ficou em "Exportar JSON…"). A janela da prévia é a mesma nos dois programas. Também foi corrigido o Salvar do aerosim no navegador, que não compilava.
- A identificação do código de cada programa (versão, tag e a soma dos fontes que a sala usa para saber se dois programas são do mesmo código) agora é feita num lugar só para os quatro programas, e o AeroDrive passou a ter também, mostrada no painel F3. Antes a mesma conta estava copiada em três lugares, e o AeroDrive não tinha nenhuma.
- A trimagem, a linearização e o piloto automático agora respeitam o curso de cada superfície escrito no arquivo do avião. Antes a trimagem procurava o profundor até ±20° e podia dar como equilibrado um ponto com o profundor além do curso real; agora, se o avião só equilibra fora do curso, o ponto aparece como "não trima". O piloto automático também nunca passa do curso, e o ângulo da roda direcionável dele segue o campo do trem. Sem curso no arquivo, tudo fica como antes.
- No AeroDrive, o manche agora vai até o curso de cada superfície escrito no arquivo do avião (ou, sem curso, até o limite de estol dela), e o 100 % do menu Controle é esse curso. Antes o padrão era 30° e o núcleo ainda cortava o piloto nos 20° a 25° do piloto automático, qualquer que fosse o avião. O ângulo máximo da roda direcionável virou campo do trem na Montagem (padrão 20°, como antes), e os dois números do limite de estol dos comandos foram para o refino.
- No Windows, o aerosim, o aeroopt e o AeroDrive abriam uma janela preta de terminal junto com o programa. Agora só a janela do programa aparece, como já era na tela inicial.
- No AeroDrive saiu a escolha de fps do menu Voar: a tela agora desenha o mais rápido que a máquina deixa (a física já não depende do fps). O painel de desempenho, que só abria com F3 e muitas vezes não abria no Windows nem no navegador, agora abre com F3 ou Ctrl+Shift+D, pega também um toque rápido, e no navegador o F3 não abre mais a busca da página. O painel passou a mostrar a memória e a CPU também no Windows, e a memória no navegador.
- Correção: o refino guardado no arquivo do avião entrava nas telas só na primeira vez que aquele arquivo abria. Agora entra de novo sempre que o arquivo aberto ou o refino gravado nele muda.
- As análises, as etapas do Dimensionamento, a leitura dos arquivos do avião e as pastas do usuário saíram de dentro do aerosim e passaram a fazer parte do núcleo. Antes, o aeroopt e a tela inicial pegavam esses pedaços de dentro do aerosim; agora os três programas usam as mesmas peças do núcleo, e nenhum depende do outro.
- O que cada análise guarda entre uma rodada e outra (os trechos e as massas da Missão, os MTOW salvos, os tanques, os casos de carga, os materiais, os componentes e as rodas) e o projeto aberto das etapas agora pertencem à janela que os abriu. Antes ficavam soltos no programa, e o aeroopt e o aerosim dividiam o mesmo estado sem saber. A tabela de tanques também deixou de olhar a contagem errada ao apagar uma linha.
- A janela "Planilha…", a biblioteca de motores, hélices e baterias do usuário e o catálogo que as contas consultam agora pertencem ao programa que os abriu. O aerosim e o aeroopt têm cada um a sua biblioteca, lida da mesma pasta, e o aeroopt passa a dele a cada candidato da otimização. Antes, tudo isso ficava num lugar só, compartilhado sem controle.
- Cada comando de superfície (aileron, profundor, leme, elevon, ruddervator) agora tem o curso para cima e para baixo, em graus, na Montagem e no arquivo do avião. Antes não dava para dizer que um profundor só vai a ±4°, e a simulação deixava qualquer superfície passar do curso real. Agora a simulação corta a deflexão de cada painel no curso dele. Sem valor fica como antes, sem limite, e os arquivos antigos abrem iguais.
- No PC, a física do AeroDrive agora roda numa thread própria, no ritmo do relógio, sem esperar a tela. A tela só pega o último estado pronto e desenha. Um quadro lento ou uma janela arrastada não seguram mais o voo. No navegador e nas fotos a física continua no laço da tela, com os mesmos tiques.
- No AeroDrive, a física agora anda em tiques fixos de 1/120 s, e o controle é lido uma vez por tique. Antes o manche era lido uma vez por quadro, então a resposta do avião mudava com o fps, e um quadro lento deixava o voo em câmera lenta. Agora o mesmo manche dá o mesmo voo em qualquer fps. O avião é desenhado entre os dois últimos tiques (posição, atitude e hélices), e quando a máquina não dá conta aparece o aviso "simulação atrasada". A taxa e o máximo de tiques por quadro são campos do refino.
- Duas conferências novas no check: uma acusa número de refino (iterações, tolerância, pontos) escrito dentro de uma conta do núcleo, outra acusa um programa ligado a outro no build. Os pontos da corda média nas dimensões do projeto viraram um campo do refino (padrão 201, o de antes).
- O gráfico dos voos gravados do AeroDrive agora é o mesmo gráfico do aerosim, com a mesma grade, a mesma legenda, os valores sob o mouse e o menu do botão direito para exportar. Antes ele tinha um desenho próprio, mais simples e sem exportação.
- O AeroDrive passou a usar as cores, a fonte e a ampliação de tela da pasta comum das telas. Antes ele tinha a própria fonte e a própria paleta, com tons um pouco diferentes dos do aerosim; agora o texto e as cores dos menus são os mesmos nos três programas, e só as cores do voo (céu, painéis sobre o 3D, barras de comando) continuam do jogo.
- O AeroDrive no navegador passou a usar a mesma camada de arquivos e relógio do aerosim e do aeroopt. Antes ele tinha uma cópia própria, menor; agora a peça é uma só, na pasta comum das telas.
- As peças de tela comuns (botões, campos, gráficos, popups, fontes e logos) saíram de dentro do aerosim e viraram uma pasta própria na raiz. Antes, o aeroopt e a tela inicial buscavam essas peças dentro do aerosim; agora os três usam a mesma pasta e nenhum depende do outro.
- Lançar uma versão agora é só dar merge na `main`: a tag e o Release, com os zips que a tela "Versões" baixa, os instaladores e o texto deste changelog, saem sozinhos. Antes era preciso criar a tag à mão, e um Release criado antes fazia a publicação falhar.

## v0.3.2 (na `0.3_dev`, fechada em 2026-12-07)

- O aerosim ganhou a janela "Sala…": dois computadores na mesma rede compartilham as variantes do avião ao vivo. Antes de transmitir, um aviso mostra cada campo com o valor de antes e o de depois; quem entra precisa ser aceito, e versões diferentes do programa são recusadas com um aviso.
- "Exportar…" na Aerodinâmica e na Estabilidade gera as planilhas no formato das planilhas da equipe, com prévia.
- Na prévia, dá para escolher quais superfícies vão para a planilha.
- As análises rodam o avião como está na Montagem, mesmo sem salvar, e com a variante escolhida.
- Abrir outro avião ou projeto fecha o que estava aberto, e a linha de cima mostra o avião e o projeto em uso.
- Botão "Novo"; o nome do avião aberto brilha no topo, ao lado do projeto.
- A primeira mudança num avião montado vira uma variante, e uma janela pede o nome dela.
- O `.aero` guarda também o projeto: abrir um avião traz o projeto dele (ou nenhum), e o programa reabre o último `.aero`.
- Num avião sem projeto, as etapas avisam que não mexem nele e oferecem começar ou abrir um projeto.
- As variantes ficam salvas dentro do `.aero`, e a Montagem tem a lista delas para ver cada uma e voltar ao avião montado.
- O instalador do Windows não pede mais administrador: instala na pasta do usuário, com os mesmos atalhos e o desinstalador.
- A tela inicial ganhou "Versões": dá para escolher o canal (oficial ou beta), baixar uma versão nova e voltar para uma anterior sem reinstalar. Ela avisa quando sai versão nova no canal escolhido.
- Toda versão baixada é conferida pelo SHA-256 antes de entrar em uso, e cada programa é conferido de novo antes de abrir: um arquivo corrompido ou alterado não abre, e a versão em uso não muda.
- A tela inicial mostra a versão em uso e de qual código ela foi compilada.
- Começo das salas: os programas na mesma rede passam a poder se achar e compartilhar mudanças entre si, com a lista do que muda (antes → depois), a ordem dada por quem abriu a sala e a recusa de quem está em outra versão. Ainda não aparece nas telas.
- O aeroopt monta a pontuação em blocos ligados, como num diagrama: as grandezas e qualquer valor do avião, as contas, as condições e um bloco de fórmula que aceita a conta escrita (cada nome vira uma entrada). Uma conta inteira pode virar um bloco de fórmula só, e os regulamentos da SAE Brasil 2026 vêm desenhados assim. A pontuação é um arquivo só (.toml): a conta e, no fim dele, o desenho dos blocos; se a conta for mudada à mão, os blocos são refeitos a partir dela.
- O aeroopt abre sem problema nem projeto: dá para montar a otimização logo que o regulamento sai, antes de existir o avião.
- O aeroopt mostra o fluxo da otimização em blocos ("Fluxo…"): as variáveis livres, a busca, as etapas, a nota e o que vem depois. Tirar um bloco desliga a etapa ou prende a variável, e "Padrão" volta ao fluxo de sempre.
- A busca do aeroopt pode ser o algoritmo genético, o CMA-ES ou a evolução diferencial.
- No editor de blocos, clicar numa fórmula abre uma janela que pinta cada parte do texto, sublinha onde está o erro e mostra como a conta é lida (com os parênteses de cada passo e o passo a passo) e o que está ligado em cada entrada. Os textos longos não saem mais das caixas: os títulos dos blocos terminam em "…" e os campos quebram a linha.
- O aeroopt é um arquivo só (problema e projeto juntos, em JSON ou TOML), vem com exemplos prontos da Micro e da Regular 2026, e cada avião aparece nos gráficos assim que termina.
- A configuração da asa (monoplano, biplano, tandem, asa voadora), a geometria, a posição do CG, o acionamento e a deflexão da decolagem, a altura do motor, a inclinação do tubo de cauda, a incidência da empenagem e a pista-alvo viram variáveis do otimizador; cada avião confere a geometria (hélice, carga, chão).
- A decolagem do aeroopt é a simplificada, como no MDO da equipe: o MTOW é a maior massa que passa o obstáculo no fim da pista, a rotação conta a inércia da aceleração e o lastro não reprova mais o avião.
- O fluxo da otimização ficou explícito: Buscas em sequência, cada uma com as próprias etapas, blocos "Se …" que trocam de Busca no meio da rodada, "Voltar para uma Busca" e "Otimizar uma parte" no lugar das buscas que antes ficavam escondidas dentro das etapas.
- O algoritmo genético ganhou as opções do AeroGA (diversidade, elite única, tabu, amostragem inicial) como padrão, ilhas com imigrantes, e as opções valem por Busca.
- A "Sala…" do aeroopt divide as avaliações entre os computadores da rede, e as ilhas do genético podem ficar uma em cada computador.
- Um catálogo único de grandezas, por componente e com nomes em português, serve à pontuação, às restrições e às grandezas criadas pelo usuário; um avião que não fecha nunca passa à frente de um que fecha.
- As pontuações da Micro e da Regular 2026 seguem o regulamento em blocos se/senão: a carga da Micro se divide em água (até 3 garrafas) e LAPES, e o N da Regular para em 3; as condições de voo válido aparecem ligadas na nota.
- O editor de blocos ganhou cores por grupo (no modo claro e no escuro), "Organizar" em colunas com poucas ligações cruzadas, "Reduzir" para juntar blocos repetidos, uma paleta enxuta e blocos de lógica (e, ou, não, entre, está na lista, escolha por caso e repetir).
- Na página do site, o aerosim e o aeroopt saem de "em teste" e ficam ao lado do AeroDrive, e "Carregar avião" aceita o `.aero`.

## v0.3.1 (na `0.3_dev`, fechada em 2026-11-20)

- O avião passa a ser um arquivo `.aero`, com as datas dentro; os botões viram "Abrir…" e "Salvar".
- Um avião só, do projeto à Montagem e às análises.
- "Planilha…" em cada área traz dados de planilhas `.xlsx` da equipe, vistas como no Excel.
- Os dados dos gráficos e o Desempenho exportam para `.xlsx`, com prévia.
- Modo escuro opcional.
- Jeito celular da tela: barra de áreas embaixo, um gráfico por vez e entradas numa folha que sobe.
- No AeroDrive, as preferências ficam em `.aerocfg` e cada voo gravado é só `dados.csv` e `video.mp4`.

## v0.3.0 (PR da `0.2_dev` de 2026-11-19)

A série 0.2 fecha aqui: o aerosim roda inteiro sem Python, com a tela nova.

- Toda a tela, as análises, as etapas de projeto, o instalável, o site e os checks funcionam sem Python. O Python fica
  só para os métodos de fora (lltdrek, AeroSandbox, AVL), opcionais.
- Montagem completa: editar peças, acrescentar e remover, vistas lateral, superior e frontal, arrastar no 3D, variantes,
  Restaurar, Acertar o CG e Ctrl+Z.
- Aerodinâmica: uma lista de métodos para rodar (com o VLM do núcleo), polares de perfil por Reynolds, estol por
  estação e efeito solo pelo VLM.
- Missão: o modo Decolagem acha o MTOW em cada xCG da faixa de CG, mais rápido e com a missão voada no fim.
- Todos os ajustes numéricos (iterações, tolerâncias, malhas) ficam na tela, no "Refino dos Solvers".
- Biblioteca de perfis, motores e hélices compartilhada entre os projetos.
- Gráficos com títulos curtos, matemática em fonte LaTeX, leitura de valor ao clicar e altura ajustável.
- Novas contas no núcleo, ainda sem tela: V-n, esforços na asa, flambagem, divergência, flutter e trem de pouso.
- Contas longas rodam numa thread à parte, sem travar a janela; o Parar corta na hora.
- O aerosim abre no navegador, e a documentação vira um livro no site, com o tracking.

### v0.2.4 (`main`, fechada em 2026-10-30)

- Começa a tela nova em Zig (raylib), igual à antiga em PyQt.
- O aerosim, o aeroopt e o AeroDrive abrem no navegador; o AeroDrive também no celular, com manches na tela.
- Instaladores AppImage e .exe com tela inicial para os três programas.
- Análise de conjunto de asas como no túnel (uma asa, biplano, tandem, canard).
- Cargas ganham a linha sustentadora não linear, que mostra onde o estol começa.

### v0.2.3 (`main`, PR #31)

- O aeroopt ganha a janela, várias buscas (genético, evolução diferencial, CMA-ES, com substituto) e a pontuação da
  Regular 2026.
- O aeroopt confere se o avião voa: estabilidade estática e dinâmica, comandos, decolagem sem estolar e folga ao chão.
- Asas ligadas (tandem, biplano), asa voadora com elevon e caudas em H e em V.
- A decolagem ganha proteção de α no limite de estol de cada avião.
- O voo pode usar outro modelo aerodinâmico (faixas, linha sustentadora ou tabela).
- O código do núcleo fica legível, com nomes claros e erros com nome, sem mudar o resultado.

## v0.2.2 — PR #27

- Entra o mapa do código.

## v0.2.1 — PR #26

- A Missão mostra o passeio do CG e a margem estática ao longo do voo.

## v0.2.0 — fundação fechada (PRs #24–#25)

- Entram os checks de regressão.

## v0.1.x — pilha de branches mesclada (PRs #21–#23)

- Projeto do zero (sprint) por asa, em pasta, e Montagem sem exigir decolagem.
- AVL, importação do XFLR5 e polares com cache.
- Efeito solo e esteira da hélice, ligáveis por avião.
- Carga ao longo da envergadura, com vista 3D.

## v0.1.0 — ponto de partida (`main` em `033bdc1`)

- Simulação 6GDL e GUI com Aerodinâmica, Desempenho, Estabilidade e Montagem.
- AeroDrive.
- Projeto do zero (sprint).
