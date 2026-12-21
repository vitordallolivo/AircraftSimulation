# Política de privacidade do AircraftSimulation

O AircraftSimulation é um programa de código aberto que roda no seu computador. Ele não tem servidor próprio, não tem
conta própria e não manda nada para quem faz o programa: tudo o que ele lê ou grava fica no seu computador ou nos
serviços em que você mesmo entra (o GitHub e o Google Agenda).

Quando você entra no Google pelo programa, ele pede acesso ao Google Agenda para quatro coisas, e só para elas: ler o
e-mail e o fuso da sua agenda principal, ver os horários ocupados de quem a equipe vai chamar (só ocupado ou livre,
sem o conteúdo dos eventos), criar, mudar e apagar as reuniões que você marca no programa, e criar a agenda da equipe
e compartilhá-la com os e-mails dos membros que você mesmo escreveu. O programa não lê os seus outros eventos, não
guarda o conteúdo da sua agenda e não usa esses dados para mais nada.

A permissão do Google (o token) fica guardada só no seu computador, no cofre de senhas do sistema ou num arquivo que só
o seu usuário lê. Os e-mails da equipe também ficam só no seu computador e nunca vão para o repositório. Os dados do
time que vão para o repositório git do projeto (histórias, cronograma, reuniões, a equipe e o id da agenda) vão
cifrados com uma chave que só os membros do grupo abrem.

O uso e a transferência, para qualquer outro aplicativo, de informações recebidas das APIs do Google seguem a
[Política de dados do usuário dos serviços de API do Google](https://developers.google.com/terms/api-services-user-data-policy),
incluindo os requisitos de uso limitado. Nada é vendido, compartilhado com terceiros ou usado para anúncios.

Para tirar o acesso, use "Sair do Google" no programa (apaga a permissão do seu computador) e remova o AircraftSimulation
em [myaccount.google.com/permissions](https://myaccount.google.com/permissions). Dúvidas e pedidos vão pelas
[issues do repositório](https://github.com/vitordallolivo/AircraftSimulation/issues).
