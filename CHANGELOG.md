# Changelog

Versões da `main`. A regra de versão está em `docs/TRACKING.md` → Versões.

## v0.3.4 (na `0.3_dev`, em andamento)

- O projeto da equipe ganhou papéis. O capitão cria áreas e subáreas e diz quem participa e quem revisa em cada uma; uma pessoa pode estar em várias. Antes, qualquer um mudava a principal; agora, num projeto com papéis, quem não pode mudar uma área salva normalmente e a mudança vai para uma variante, sem perder nada.
- Juntar uma variante na principal virou um pedido, na nova aba "Pedidos": quem revisa vê o avião da principal e o do pedido sobrepostos, os gráficos que mudaram (a principal tracejada, o pedido cheio) e a lista de campos, e aprova, pede mudança ou recusa, e o pedido entra na principal quando todas as áreas mexidas aprovaram. Cada aprovação é assinada pela chave do PC. Se alguém mudar a principal por fora do programa, os outros PCs não aceitam a mudança e avisam quem foi e o que mudou.
- O projeto inteiro vai cifrado para o git: o avião, as variantes, as rodadas e o Time. Só quem é da equipe abre, e no PC de cada um a pasta continua aberta. O que foi enviado antes da cifra continua legível no histórico. Todos precisam atualizar o programa antes de mexer num projeto cifrado.
- Antes, o e-mail de quem salvava ia junto de cada mudança, e o GitHub recusava o envio de quem tem o e-mail privado; agora vai um endereço que não é de ninguém, e as mudanças ainda não enviadas são refeitas sem o e-mail.
- Convidar ficou de um clique: a pessoa copia o "código de entrada" nas Configurações, o dono cola no "Convidar…", e ela já entra com acesso. Quem não tem conta no GitHub baixa e envia o projeto por SSH, com a chave do próprio PC.
- Antes não dava para tirar ninguém da equipe; agora o cartão da pessoa edita e exclui, e quem sai perde o acesso ao que vier depois.
- O Time dos Projetos (Histórias, Cronograma, Equipe e Reuniões) fica dentro do programa, com sprints, um quadro de arrastar e janelas para criar, editar e excluir cada item.
- Cada pessoa entra com a própria conta do Google: as reuniões vão para a agenda com o Meet e os convites, a janela sugere horários livres, e a equipe pode ter uma agenda só do projeto. A conta do Google fica só no PC.
- O aerosim trabalha num projeto só, o da equipe, que já nasce com um avião. Salvar pergunta o que mudou e guarda no histórico, e "Importar .aero…" traz um avião para uma variante nova. O aeroopt abre o mesmo projeto e grava as rodadas dentro dele.
- O botão "Entregar…" saiu das análises: salvar com mudanças já entrega o resultado das áreas que rodaram.
- O aerosim abre sempre sem nada aberto e pergunta por onde começar. Antes ele reabria o último avião, e as etapas do Dimensionamento gravavam por cima dele sem a pessoa perceber.
- A Visão do projeto mostra o avião em 3D com a lista das peças; clicar numa peça mostra os números dela e as entregas das áreas que trabalham com ela. Os quatro aviões de exemplo vêm com as análises rodadas e duas variantes cada.
- A tela inicial ganhou o desenho de planta, com os projetos do PC à vista, e "Configurações" para entrar e sair do GitHub e do Google. Entrar no GitHub mostra um código e abre o navegador, sem criar token à mão, e enviar um projeto pergunta onde criar e se é privado.
- Avisos de atualização: a tela inicial avisa quando sai uma versão nova e quando um projeto da equipe tem mudanças no servidor, com o botão para trazê-las.
- No navegador, os Projetos da equipe abrem, criam projetos e importam `.aero` com a conta do GitHub, ou pelo endereço de quem hospeda na rede local. Projetos cifrados, pedidos, papéis e o Time ficam só no programa instalado, e a página avisa quando o projeto é cifrado. O aerosim guarda o trabalho na página e oferece continuar de onde parou.
- Correções: colar um código de entrada vazio fechava o programa; a lista de versões dava "SyntaxError"; as janelas de nome fechavam no mesmo clique que as abria; quem criava o projeto não conseguia convidar; no modo escuro, o texto dos avisos não aparecia.
- A fuselagem pode ter a forma de verdade. Antes, ela era sempre um charuto pelo comprimento, pela largura e pela altura; agora, na Montagem, ela ganha estações (como as seções da asa), cada uma com largura, altura, raio do canto e altura do centro, e a gaiola quase quadrada da Micro fica do jeito que é. O avião pode ter outros corpos além da fuselagem (pods, naceles), compartimentos de carga, eletrônica ou o que for dentro de um corpo ou de uma asa, e o motor se prende a uma peça escolhida (um corpo, a asa ou um tubo): o suporte sai da traseira do motor até ela, e um motor alto ganha um pescoço comprido. As massas pontuais dizem em qual compartimento estão. Aviões antigos abrem e voam iguais.
- Um corpo pode ser feito de chapas com janelas, para uma gaiola ou uma bandeja aberta. Antes, todo corpo era uma casca fechada, e nada cabia dentro dele na caixa de transporte; agora ele tem as chapas no lugar em que estão, com os recortes. O motor tem diâmetro e comprimento próprios, e a roda, a largura. Um tubo pode ficar atravessado ou em pé: antes, um tubo girado mais de 50° era recusado e o avião não abria.
- O trem de pouso tem as três rodas independentes. Antes, as duas rodas principais eram um par simétrico e a perna da roda da frente ia até uma altura fixa, às vezes solta no ar; agora cada roda tem posição, diâmetro, mola, amortecedor, massa e a peça onde a perna se prende, e a perna é desenhada até ela. O arranjo é triciclo (uma na frente, duas atrás) ou convencional (duas na frente, uma atrás). O patim de cauda do triciclo saiu: um triciclo antigo que o tinha ligado não o tem mais na simulação.
- A Montagem ganhou a vista "Caixa": o avião desmontado arrumado dentro da caixa de transporte. Antes, a caixa só existia como medida solta; agora cada peça entra com a forma de verdade (a partição da asa arqueada, a gaiola, a TDC, a EH, a EV, a hélice e cada roda), o programa procura a arrumação e, se não couber, diz qual peça ficou de fora ou qual é maior que a caixa. A asa e os corpos se cortam onde o avião diz, as peças podem ficar presas umas nas outras ou ser todas desmontáveis, um corpo pode ser oco (uma gaiola leva peças dentro), e a vista mostra a caixa de lado e em corte, com cada peça de uma cor e a escala em milímetros (arrastar a linha anda com o corte), ou em 3D. A arrumação roda sem travar a tela, começa pelas peças maiores, usa os vãos entre elas e embaixo delas, e quando algo fica de fora a vista diz o que não coube e o que fazer.
- No navegador, um projeto da equipe no GitHub abre direto no aerosim e no aeroopt, com a conta em que a pessoa já entrou nos Projetos. Antes, era preciso exportar o `.aero` e abrir o arquivo; agora, "Salvar" no aerosim pergunta o que mudou e guarda na variante aberta. Se outra pessoa salvou no meio tempo, ou se a principal só muda por pedido, a mudança vai para uma variante nova, e nada se perde.
- Projetos cifrados abrem no navegador só com a conta do GitHub. Quem já é da equipe entra na página, e o programa instalado do capitão reconhece a conta e libera aquele navegador sozinho, na próxima vez em que o projeto estiver aberto nele; a página abre o projeto assim que a liberação chega. Quem tem acesso no GitHub mas ainda não é da equipe aparece numa pergunta para o capitão. Antes, a página só avisava que o projeto era cifrado. O código de entrada continua para quem não usa o GitHub, e juntar variantes de um projeto cifrado continua no programa instalado.
- Convidar alguém para o projeto agora pede só o usuário do GitHub. Antes, a pessoa tinha que mandar um código de entrada, e sem ele o convite não dava acesso a nada; agora o programa convida pelo GitHub e mostra um link, com QR code, para mandar a ela. O código continua para quem não tem conta no GitHub.
- Quem foi convidado aceita dentro do programa ou no site, sem procurar o convite no e-mail, e entra sozinho quando o programa do capitão estiver com o projeto aberto. Enquanto espera, o projeto mostra "Aguardando permissão do capitão".
- A aba Equipe diz a situação de cada pessoa: convidado, falta entrar, na equipe, saiu do GitHub ou sem acesso. Antes, aparecia só "sem chave". Clicar em quem ainda não entrou manda o convite de novo.
- Num projeto de uma organização do GitHub, o convite mostra as pessoas e os times dela para escolher, em vez de digitar cada usuário. Convidar um time põe todos na equipe com a área dele, e quem entrar no time depois entra no projeto também; quem o capitão tirou não volta sozinho. Fora de uma organização, o programa busca o usuário no GitHub enquanto se digita.
- A lista de projetos do GitHub vem agrupada por dono: primeiro os da própria conta, depois os de cada organização. Antes, vinham misturados.
- Corrigido: ao convidar, editar ou excluir alguém da equipe, o programa podia fechar sozinho logo depois de gravar.
- Entrar no GitHub pela página mostra também os projetos de outras contas em que a pessoa colabora. Antes, só apareciam os da própria conta. Quem já tinha entrado precisa sair e entrar de novo.
- No navegador, a rodada do aeroopt não trava mais a página: os aviões são avaliados em segundo plano, um por núcleo do aparelho, e "Parar" responde na hora. Antes, a tela ficava parada até a rodada acabar. A sensibilidade também saiu da tela.
- No navegador, as chaves e os identificadores passam a sair do gerador de números aleatórios do próprio navegador; antes saíam sempre zerados. Apagar arquivos do projeto na página também passa a funcionar.
- Salvar um projeto da equipe depois de rodar uma área não apaga mais os resultados das outras. Antes, abrir o projeto no aerosim já perdia as entregas das outras áreas, e o "Salvar" as tirava do projeto; elas continuam no histórico, em cada versão anterior.
- No navegador, "Novo projeto" no aerosim volta a criar o projeto; antes dava erro.
- "+ Variante" na Montagem cria a variante no projeto da equipe, e ela aparece nos Projetos na hora. Antes, a variante ficava só dentro do arquivo do avião. A Montagem mostra a lista das variantes do projeto, e clicar numa delas a abre.
- A aba Evolução compara até quatro variantes, uma por cima da outra: as vistas do avião de cima, de lado e de frente, a massa, a margem e a pontuação a cada entrega, os gráficos das análises e os valores. Antes, mostrava só a linha da principal, e os gráficos sobrepostos só apareciam dentro de um pedido.
- A tela dos Projetos não para mais enquanto o git trabalha. Antes, abrir um projeto ou mudar algo na equipe travava a janela por alguns segundos; agora dá para continuar mexendo, e o topo mostra "trabalhando…". Abrir um projeto também ficou mais rápido.
- Os painéis dos Projetos aumentam e diminuem arrastando a divisa entre eles, e o tamanho fica guardado neste PC.
- Clicar num membro da equipe mostra o link e o QR code do convite dele a qualquer hora, e a janela tem o "Excluir". Antes, o convite só aparecia logo depois de enviado.
- Cada peça do avião pode ter a própria cor, escolhida na Montagem: as asas, as empenagens, os comandos, os corpos, os tubos, os motores, os tanques, os compartimentos e o trem. Antes, a cor vinha só do tipo da peça, e duas asas ficavam iguais; agora a cor escolhida aparece na Montagem, nos Projetos e no AeroDrive.
- Corrigido: no AeroDrive, as chapas, as rodas, o disco da hélice e a ponta da asa apareciam pela metade, com riscos, conforme o ângulo da câmera.
- No AeroDrive, "Abrir arquivo do computador…" abre a janela de arquivos do sistema. Antes, só mostrava um aviso para arrastar o arquivo.
- Os projetos da equipe aparecem na lista de aviões do AeroDrive, com o avião salvo na variante aberta. Antes, ele só via os exemplos e a pasta de aviões soltos.
- No Windows, escolher um arquivo numa pasta com acento no nome ("Área de Trabalho") podia não abrir; agora abre.
- As áreas do projeto ganharam Elétrica (com SW e HW), Modelagem e Marketing, também nos projetos que já existem, e as tarefas, as reuniões e as pessoas podem escolher qualquer área ou subárea do projeto. Antes, só as cinco das análises.
- O histórico do projeto não diz mais quem entrou na equipe nem o nome das tarefas, das reuniões e das pessoas: diz só "Equipe" ou "Cronograma". O que já foi enviado continua como está.
- Corrigido: nos Projetos, um botão escondido atrás da lista de variantes trocava para o modo escuro, e o texto das caixas sumia. Agora há um botão à vista, na tela inicial e no topo dos Projetos, e no modo escuro a tela inicial e os Projetos ficam escuros por inteiro, e as curvas dos gráficos têm as mesmas cores do modo claro.
- Corrigido: guardar de novo os papéis sem mudar nada dava erro.
- Corrigido: "Trocar para esta", nos Projetos, falhava quando o avião tinha sido aberto ou mexido no aerosim, e não dava para voltar para a principal. Agora o que estava por guardar fica guardado na variante aberta, e a troca acontece. No Windows, a troca também não para mais por causa dos fins de linha, de um git interrompido ou de um arquivo aberto em outro programa, e quando algo falha a tela mostra o motivo.
- Nas comparações, clicar na cor de uma variante, na legenda, esconde ou mostra essa variante nas vistas, nos gráficos e nos valores. A tabela de valores mostra só o que mudou; antes, vinha tudo.
- Os gráficos da comparação ficam separados por área (Aerodinâmica, Estabilidade, Desempenho, Cargas e Estruturas) e aparecem conforme são lidos. Antes, vinham todos numa lista só, depois de alguns segundos de espera.
- As listas, as tabelas e os gráficos dos Projetos ganharam barra de rolagem. Antes, só a roda do mouse andava, e a lista comprida de variantes ou de pedidos era cortada.
- O modo claro ou escuro virou uma chave "Claro | Escuro", com o modo atual marcado, igual em todos os programas. Antes, o botão dizia o modo para onde ia e parecia trocado; e mudar num programa aberto não mudava no outro.
- O topo dos Projetos só mostra a variante aberta; antes era um botão com uma lista. A troca fica na aba Variantes.
- O CG aparece por extenso. Antes, a faixa era uma linha no meio do resumo do Avião montado, em % da corda; agora uma régua mostra o limite da frente, o de trás, o ponto neutro e o CG vazio, com carga e sem líquido, lá e na Montagem, com a faixa permitida desenhada no avião. O x_CG é escrito como razão da corda (0,317), do bordo de ataque para trás, e o z_CG é medido do chão para cima.
- O Avião montado mostra numa tabela tudo o que muda quando o CG anda para a frente, para trás, para cima ou para baixo: distâncias até as rodas e até a tração, margem estática, coeficientes de arfagem, rolagem e guinada, profundor de equilíbrio e de rotação e C_L máximo equilibrado.
- A Decolagem testa a faixa do CG do avião. Antes, sem um conjunto criado em Empenagem e comandos, ela rodava só com o CG atual; agora usa a faixa do Avião montado, calculada na hora se ele ainda não rodou, e mostra uma tabela com o MTOW, a corrida, o acionamento e os coeficientes em cada x_CG. Quando o avião não decola num x_CG, a tela diz por quê. Dá para escolher só o CG do avião.
- O MTOW da Decolagem sai em segundos. Antes, cada massa testava dezenas de pontos de acionamento e de deflexões, mesmo quando o avião não ia sair do chão, e uma rodada passava de quatro minutos; agora cada massa é uma decolagem só, que para assim que a pista acaba, o comando é melhorado na massa achada e as posições do CG rodam ao mesmo tempo. A busca antiga continua como opção, e os ajustes foram para o refino.
- Dá para arrastar o CG e ver a decolagem mudar na hora. Antes, a Decolagem mostrava só uma tabela com alguns x_CG; agora ela calcula também um mapa, e duas réguas, uma do x_CG e outra do z_CG, trocam o MTOW, a corrida, o acionamento, a margem estática, a trajetória, a velocidade e a arfagem enquanto se arrasta, com as curvas dos outros CGs apagadas ao fundo. Onde o avião não decola, o gráfico fica vermelho.
- A pista da decolagem se ajusta num desenho. Antes, x_warning e z_warning eram só dois números no formulário, e a mesa vinha do avião; agora "Ajustar decolagem" abre uma janela em que se arrastam as duas linhas, escolhe se decola do chão ou de uma mesa e muda o comprimento e a altura dela.
- Corrigido: ao voar com uma massa ou um CG escolhidos (o MTOW salvo, a massa digitada), a missão esquecia o líquido dos tanques, e o avião saía mais pesado e com o CG fora do pedido. A opção "só o x_CG do avião" também usava o CG vazio; agora usa o do avião inteiro, o mesmo que aparece na tela.
- A Estabilidade dinâmica roda também quando o avião não segura o voo nivelado. Antes, ela parava sem dizer o motivo; agora voa na descida, com o profundor que faltar ou na menor velocidade em que a asa não estola, e diz em uma linha o que falta ("falta tração: desce 10°").
- O motor pode levar a própria massa. Antes, a massa do motor e da hélice ficava solta na massa vazia ou num item, e mover o motor na Montagem não mexia no CG; agora, com "massa no motor" ligado, ela fica no motor e o CG anda junto. O Dimensionamento já monta os motores assim. Se a mesma massa aparecer também num item, a Montagem avisa que ela está contada duas vezes.
- Massas, compartimentos e corpos podem andar com um motor ("anda com"). Mudar o motor de lugar, pelo campo ou arrastando no 3D, leva junto a elétrica, o corpo em que ela está e o que estiver dentro deles. Cada motor ganhou também a função: cruzeiro, sustentação (voo parado) ou os dois, e a Montagem mostra a tração dos motores de sustentação contra o peso. Aviões antigos abrem e voam iguais.
- Em Desempenho → Motores e montagem, os motores viraram uma tabela livre: quantos quiser, cada um em qualquer x, y e altura, com inclinação, giro, função e a opção de par espelhado. Antes, só dava para escolher entre nariz, pares na asa e atrás. Ao editar um motor, o 3D aproxima dele, e com motores de sustentação a etapa confere a tração contra o peso. Projetos antigos abrem com os motores que tinham, e a tabela nasce deles na primeira mudança. Cada motor da tabela tem o seu motor, a sua hélice e a sua bateria. Os botões "Ver na Montagem" e "Usar em Desempenho" saíram: o "Salvar" da etapa cria o avião do projeto ou, se ele já existe e ficou diferente, uma variante nova dele. As etapas mostram o 3D junto com as vistas de lado, de cima e de frente, todas aproximadas na peça que se edita. O campo do x_CG saiu de Motores e montagem: o CG de projeto vem da margem estática escolhida em Estabilidade.
- A Montagem ganhou a fuselagem livre: blocos (a carga, a elétrica num bloco só, um suporte...) que se põem num lugar ou encostados num lado de outro bloco, volumes que envolvem os blocos como caixas retas, e ligações entre volumes (encostados ou por um tubo). Não há lista de tipos de fuselagem: o formato sai dos blocos. A cada mudança o avião ganha um corpo por volume, com a massa da casca e o arrasto pela forma da caixa, um compartimento e uma massa por bloco e um tubo por ligação. Blocos que se cruzam, volumes que se cruzam ou que ficam soltos aparecem como aviso, e o avião não muda até o arranjo valer. Dois volumes também podem se ligar por um pescoço, pela asa (os dois presos na mesma superfície) ou encaixados (um entra no outro, como um sótão sobre a caixa de carga). O arrasto pela forma da caixa é uma escolha de cada volume, desligada no começo. Aviões sem blocos abrem e voam iguais.
- A fuselagem livre pode sair de um molde: as casas de uma grade sem medidas dizem o que vem na frente e o que fica em cima, e as medidas saem dos blocos, então o molde estica quando a carga cresce. Regras que se ligam uma a uma conferem a altura do motor, a distância da elétrica ao motor, a saída da carga despachável e quem pode ficar do lado de fora, e o lugar da fuselagem vem do motor ou do CG de projeto.
- A régua do CG ficou com uma barra só: verde onde o CG pode ficar, vermelho fora, uma faixa cinza por onde ele anda com o líquido e a carga, e um ponto no CG atual. A legenda mostra só as cores e os nomes.

## v0.3.3 (na `0.3_dev`, fechada em 2026-12-20)

- Cada análise ganhou "Entregar…": o resultado vai junto do avião, com quem entregou e quando, e quem abre em outro PC vê se a entrega está em dia ou desatualizada. O Desempenho e a Missão usam a polar entregue sem rodar a Aerodinâmica de novo.
- A tela inicial ganhou "Projetos da equipe": cada avião vira um repositório git, com a situação de cada área, as massas, o grafo das variantes, a evolução e o Juntar. Os projetos ficam só no PC, no GitHub ou num servidor da rede local que qualquer PC hospeda.
- As salas do aerosim e do aeroopt aceitam quem está no navegador (endereço e QR code), a do aerosim compartilha o avião inteiro, e a senha não pode mais ser repetida por quem escuta a rede.
- Cargas virou seis subabas e surgiu a área Estruturas. As duas pedem só o que é delas, pegam o resto do avião e vão salvas dentro do .aero.
- Cada comando de superfície tem o curso para cima e para baixo, e a trimagem, o piloto automático e o manche do AeroDrive respeitam esse curso.
- No AeroDrive, a física roda em passos fixos de 1/120 s, numa thread própria, e não depende mais do fps. O voo ganhou um horizonte artificial, os menus ficaram no padrão novo, com modo escuro, e a tela "Teclado e controle" troca tudo ali mesmo.
- O aeroopt pergunta em que pasta gravar as rodadas, grava todos os aviões tentados e exporta para o Excel com prévia.
- No navegador, a imagem não fica mais borrada no celular, o "Salvar" do aerosim pergunta onde gravar e o site voltou a montar. No Windows, os programas não abrem mais a janela preta do terminal.
- Correções: o Dimensionamento não apaga mais o que foi mudado na Montagem, a Missão refaz as contas quando o avião muda, e o refino gravado no avião sempre entra nas telas.
- Por dentro: a atmosfera, a gravidade e a corda média passaram a ter uma conta só, as partes comuns foram para o núcleo e para a pasta das telas, e lançar uma versão é só dar merge na `main`.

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
