# DiskMargin

Painel opcional em português para Windows x64. O DiskMargin mostra a capacidade dos volumes fixos e ajuda a decidir se há espaço para uma rodada. Funciona sob demanda, com a conta comum do usuário, sem telemetria, instalação de serviço ou nova tarefa agendada. Fechar a janela encerra o aplicativo. Os scripts do playbook continuam independentes.

## Analisar o SSD

Em **Diagnóstico**, use **Analisar volume** para percorrer o volume NTFS do Windows. O painel apresenta as maiores pastas sem sobreposição e exemplos de arquivos grandes. Conta a alocação de um arquivo com vários links físicos apenas uma vez, no primeiro caminho encontrado. Mostra lacunas de leitura e ignora pastas redirecionadas, arquivos offline e outros volumes. A varredura pelo volume não entra em WinSxS\Temp\InFlight do Windows em execução. O painel identifica a exclusão e mantém o espaço livre informado pelo volume. A soma pode diferir da ocupação do disco por restrições de acesso, metadados do NTFS e alterações durante a leitura.

Use **Observar por 60 s** durante uma queda. Compare o saldo livre, os contadores de saída dos processos, o crescimento lógico por pasta e os picos transitórios. Gravações podem substituir dados existentes ou usar outros dispositivos. O Windows pode omitir eventos, e um processo pode terminar antes da próxima amostra. A lista serve para investigar causas. Ela não autoriza descarte.

As duas consultas são independentes e podem ser canceladas. Os resultados ficam na janela, incluem caminhos locais e não são enviados pela ferramenta. Revise os dados antes de compartilhar uma captura.

## Abrir o painel

1. Confira se o **.NET Desktop Runtime 10 x64** está instalado. O comando `dotnet --list-runtimes` deve listar `Microsoft.WindowsDesktop.App 10.0.x`. [Download da Microsoft](https://dotnet.microsoft.com/pt-br/download/dotnet/10.0).
2. Extraia o ZIP inteiro em uma pasta local. Mantenha a pasta `scripts` junto do executável.
3. Abra `DiskMargin.exe` sem elevação. Use **Atualizar** para obter outra leitura. O horário no rodapé indica quando a tela foi atualizada.

A compilação de teste não possui assinatura digital. Respeite a política de execução do computador. Se o Windows bloquear os scripts, o painel ainda pode exibir o espaço e o histórico. Para conferir o código e gerar uma cópia local, veja as instruções de compilação abaixo.

## Interpretar os dados

Na versão em desenvolvimento, **Diagnóstico → Limpezas do monitor** mostra as opções ativas, a última verificação da fila Gradle e até cinco eventos recentes de Quick Boot, retomada e fim de build. A situação ao encerrar o build permanece no histórico mesmo após uma retomada. Compare datas, quantidade removida, tamanho lógico e saldo observado no volume. Um saldo negativo pode ocorrer durante uma limpeza. Registros antigos podem não ter esse histórico. A [retomada Gradle](../README.md#retomar-limpezas-gradle) depende do monitor atualizado e de ativação explícita.

Na candidata 0.1.6, o painel indica o início do lote quando o monitor precisou
de mais de uma rodada para medir temporários ou testes Gradle. Durante a leitura,
a área incompleta continua sem total atual. Confira a última medição válida
e aguarde o próximo disparo do monitor antes de atualizar. O painel não inicia
a varredura.

Desde a versão 0.1.5, **Diagnóstico** separa a queda recente da última comparação
por área. Confira os dois horários antes de investigar uma pasta. O monitor
compara crescimentos lógicos de pelo menos 128 MiB e exclui as bancadas Git
desse cálculo porque a leitura é feita em lotes. Falhas da medição mais recente
aparecem com sua própria data. Quando a origem for indeterminada, confira os
[bytes alocados](../README.md#medir-antes-e-depois-da-limpeza).

Uma estimativa de 0,00 GiB pode incluir arredondamento. Use **Consultar
laboratórios autorizados** para distinguir busca incompleta, nenhum emulador
localizado e nenhum candidato nos emuladores consultados. Uma busca adiada
ou vencida não comprova o espaço recuperável.

**Simular build** mostra primeiro o volume com menor folga após descontar margem
e pico. Margem exata significa que não sobra espaço além da reserva desejada.
Um déficit em qualquer volume impede a rodada, mesmo com sobra nos demais.

Desde a versão 0.1.4, o painel cria **Simular build** e **Diagnóstico** no primeiro acesso a cada aba. Voltar à simulação preserva as pastas e os valores digitados. O diagnóstico acompanha o registro mais recente, mesmo se você atualizar o painel em outra aba.

Desde a versão 0.1.3, o painel começa a ler os volumes e o registro enquanto prepara a janela. A renderização por software vale só para o DiskMargin. Na bancada Windows com Intel Iris Xe, ela reduziu o uso de memória, mas a janela demorou um pouco mais para responder. O resultado pode variar com a máquina e a carga.

**Atualizar** refaz o gráfico mesmo quando a série escolhida continua igual. Se o registro ficar indisponível, o painel remove as colunas antigas até obter uma nova leitura válida.

**Visão geral.** O seletor de volume altera a leitura direta do Windows. Passe o mouse sobre o valor para ver os bytes. Os dados do monitor e o histórico são do volume indicado no registro. O painel lê `%LOCALAPPDATA%\Gerenciador-Espaco-SSD\Estado.json`, esquema 2, sem modificá-lo. Sem registro, continuam disponíveis a capacidade do volume e a simulação.

- Selecione uma área acima do gráfico para acompanhar seu tamanho lógico. Cada coluna representa a última leitura válida daquela data local. Um traço indica falta de leitura válida. O gráfico descarta registros duplicados, futuros ou cujo horário convertido para a data local diverge do dia indicado pelo monitor. A variação de sete dias exige os dois extremos.
- O DiskMargin sinaliza a idade das informações na atualização do painel. O registro geral vence após dez minutos. Áreas e estimativas recebem aviso após quinze minutos. O lote de bancadas Git pode combinar leituras de até 35 minutos. Datas futuras ou ausentes não confirmam uma leitura atual.
- A queda em até 30 minutos vem da última medição. **Diagnóstico** mostra a última queda com comparação entre áreas, que pode ser mais antiga. Crescimento simultâneo não comprova a causa. Compare com builds, atualizações e processos ativos daquele período.

**Simular build.** Adicione todas as pastas locais existentes usadas na rodada, incluindo projeto, saídas, evidências, cache do Gradle, SDK, AVD e perfil Android, conforme o caso. Se uma saída ainda não existir, selecione a pasta mãe no mesmo volume. Uma pasta omitida em outro volume deixa esse volume fora da análise.

O DiskMargin inclui o volume do Windows e as pastas definidas em TEMP e TMP. Os executores do playbook usam TEMP. Se TMP estiver em outro disco, o painel também exige espaço nele. Cada volume entra uma única vez. Se nenhuma das variáveis estiver definida, o DiskMargin usa a pasta temporária padrão do sistema. Uma pasta inacessível impede a conclusão da simulação.

A margem desejada de 30 GiB e o pico estimado de 8 GiB exigem 38 GiB em **cada** volume envolvido. Ajuste a estimativa ao trabalho. Emulador descartável requer pico de pelo menos 8 GiB. O resultado vale para aquele instante. A simulação não adquire travas nem reserva espaço. Os executores verificam o espaço e a concorrência novamente, inclusive o ReTrim.

**Diagnóstico.** O botão de consulta procura candidatos Quick Boot apenas nos laboratórios autorizados em `monitor.local.psd1`. Busca parcial, ausência de AVDs e falta de análise têm significados diferentes. Confirme os bytes alocados no WizTree ou no Sysinternals DU antes e depois de uma intervenção. O saldo observado no volume inclui atividades concorrentes e não garante ganho duradouro.

**ReTrim.** O painel exibe a situação, a última confirmação, as falhas, os atrasos e os motivos registrados na consulta do monitor. Esses avisos também aparecem quando o Windows gerencia a tarefa. A consulta fica desatualizada ao vencer o prazo `ReverUtc` ou após 24 horas. O DiskMargin não solicita manutenção.

## Limites de execução

Abrir e atualizar o painel não inicia PowerShell nem percorre as pastas monitoradas. Apenas dois botões chamam o Windows PowerShell 5.1, sem carregar perfil e sem alterar a política de execução.

| Botão | Consulta |
| --- | --- |
| Simular espaço | `Verificar-Espaco.ps1` com pastas, margem e pico |
| Consultar laboratórios autorizados | `Gerenciar-Espaco-SSD.ps1 -Acao Simular` |

O DiskMargin compara os arquivos com cópias incorporadas na compilação, incluindo `Compartilhado.ps1` na simulação de espaço. Se os scripts forem alterados, gere o pacote novamente. Os scripts originais também contêm funções administrativas que a interface não chama. Não há botão de limpeza, instalação, configuração de tarefas ou execução de build.

## Compilar e validar

Os testes de calendário conferem a virada do dia em UTC, São Paulo, Tóquio, Kiritimati e Pago Pago sem alterar o fuso do computador. A verificação da janela cobre também a perda e a recuperação do registro durante uma atualização.

Com o SDK .NET 10, execute na raiz do repositório.

~~~powershell
dotnet build diskmargin/DiskMargin.slnx -c Release
dotnet test diskmargin/Tests -c Release --no-build
.\diskmargin\Test-Contracts.ps1
dotnet publish diskmargin/App -c Release -o diskmargin/artifacts/win-x64
~~~

Distribua o executável e a subpasta `scripts` gerados juntos. O arquivo de símbolos PDB é opcional. Os testes do núcleo usam dados sintéticos e comparam os limites da simulação e o histórico com as funções originais do PowerShell.

## Arquivo no tablet

Em **Diagnóstico**, consulte o tablet Android conectado por USB. A função é opcional e só usa ADB quando acionada. Para configurar, crie `%LOCALAPPDATA%\Gerenciador-Espaco-SSD\Tablet\device.txt` no Acer com três linhas locais. Informe o caminho absoluto do adb.exe confiável, o serial USB autorizado e o modelo retornado por `getprop ro.product.model`. Use o perfil principal 0. Não publique o arquivo.

**Enviar ou retomar** copia um arquivo por vez para `Download/DiskMargin` no armazenamento compartilhado. Criptografe dados privados antes do envio. Não há criptografia automática nem exclusão do original. O limite é 150 GiB para a pasta inteira, inclusive envios parciais. O aplicativo verifica a reserva de 120 GiB livres antes de gravar blocos e ao concluir. Outras gravações no tablet podem alterar a folga.

Em caso de queda, reconecte o cabo, autorize o ADB e escolha o mesmo arquivo. O aplicativo confere o SHA-256 e reutiliza os blocos válidos de até 64 MiB. Um bloco interrompido pode ser reenviado. Arquivos de conteúdo idêntico compartilham a cópia e o catálogo usa o último nome enviado.

**Restaurar cópia** recompõe o arquivo em um destino novo e verifica o SHA-256 completo. Uma restauração interrompida recomeça do início. Preserve os registros JSON da pasta Tablet no Acer com uma cópia independente. Sem o catálogo, a interface não lista os blocos. Uma cópia no tablet não substitui um backup. A transferência sozinha não libera espaço no computador.

### Pastas incrementais no Windows

Em **Diagnóstico**, escolha **Arquivar pasta incrementalmente** com a bancada parada. O primeiro envio lê a pasta inteira. Os seguintes também leem os arquivos para calcular SHA-256, mas transferem apenas blocos novos de até 8 MiB. Renomear, duplicar ou retirar um arquivo preserva as versões anteriores. Lotes compactados e protegidos pelo Windows ficam em `Download/DiskMargin/v2` dentro da mesma cota. Arquivos avulsos do modo anterior continuam disponíveis separadamente.

O DiskMargin confere o SHA-256 de cada lote novo no tablet. Ao repetir, ele reutiliza os lotes catalogados presentes pelo nome. A verificação completa ocorre na restauração. Se a conexão cair, selecione a mesma pasta para aproveitar os lotes confirmados. Uma parte interrompida pode ocupar espaço. Mantenha os lotes antigos, pois várias versões podem depender deles.

Use **Consultar tablet** para carregar o histórico, selecione a versão e escolha **Restaurar versão da pasta**. O aplicativo cria uma subpasta nova após conferir lotes, blocos e arquivos por SHA-256. Compare a restauração com a origem atual antes de qualquer remoção. O aplicativo preserva os originais. O formato cobre conteúdo, nomes, subpastas vazias e datas de modificação dos itens. Links e arquivos offline são recusados. ACLs, fluxos alternativos e relações entre hard links ficam fora do formato.

**Versão 0.1.7 na branch de desenvolvimento.** Cada lote novo usa AES-256-GCM com uma chave aleatória própria e uma etiqueta de autenticação de 16 bytes. A DPAPI protege a chave no perfil do usuário. O DiskMargin autentica o cabeçalho e o conteúdo antes de abrir o ZIP. O catálogo, os arquivos avulsos e o local dos lotes continuam os mesmos.

O leitor reconhece o novo identificador `DMPACK03` e continua abrindo os lotes anteriores protegidos integralmente pela DPAPI. Uma versão de pasta pode combinar os dois formatos. Atualize o leitor antes de arquivar novas pastas. Versões até 0.1.6 não conseguem restaurar uma pasta que dependa de um lote novo. Não é necessário converter nem reenviar arquivos antigos.

**Recuperação vinculada ao perfil.** O catálogo local em `Tablet\Versions` e a recuperação dos lotes dependem da DPAPI do usuário atual. A perda desse perfil ou do catálogo pode impedir a recuperação. Reserve este recurso para dados recriáveis ou com backup independente. O tablet sozinho não permite restaurar após reinstalar o Windows.

## Bancadas Android

Use [Nova-Bancada.ps1](../scripts/Nova-Bancada.ps1) antes do primeiro checkout. Por padrão os APKs de artifacts ficam no Git. Para trabalho que dispensa também os APKs de test-fixtures, acrescente `-SemApksDeTeste`. Mantenha o padrão para validar atualizações. Assets do aplicativo, relatórios e bancadas existentes ficam intactos. A seleção não intercepta comandos Git externos.

## Bancada Windows

Os comandos acima não abrem a interface. A [automação do GitHub Actions](../.github/workflows/diskmargin.yml) executa os mesmos checks e reserva os testes gráficos para uma máquina Windows x64 hospedada pelo GitHub. A execução direta de WindowsCheck sem o contexto esperado sai com código 2 antes de criar a janela. A proteção evita acidentes e não funciona como isolamento de segurança.

Um push com alterações relevantes em `codex/diskmargin` ou `main` dispara a bancada. A bancada também roda no pull request para `main`. Confira a revisão no resumo da execução. Não há publicação de executáveis, envio de capturas ou gravação de caches. As imagens usam dados fictícios e ficam apenas na máquina descartável.

O teste de abertura executa o pacote publicado três vezes em sequência. Ele mede o tempo até detectar uma janela que responde, o uso de memória e a CPU acumulada. O tempo inclui a sondagem e pode anteceder o preenchimento do gráfico. Compare revisões na mesma classe de máquina. Não use esses valores como previsão de desempenho no notebook.

O WindowsCheck abre o painel com dados sintéticos, verifica estados ausentes, grava três capturas em `diskmargin/WindowsCheck/bin/Release/net10.0-windows/win-x64` e mede cinco segundos de repouso. Os contadores de E/S do processo incluem operações atendidas por cache. Para medir acessos físicos, confira também o Monitor de Recursos do Windows. A verificação compara a simulação real com a leitura do Windows, usando uma pasta temporária vazia. Consulta os candidatos apenas se a pasta do monitor não existir.

### Comparar revisões

Além do pacote normal, a bancada compara duas cópias instrumentadas nos pushes e disparos manuais. O [preparo](Bench/Build-Pair.ps1) compila A (0.1.3) diretamente da revisão `ef9ba18ae193af6697d9aa3f4ac5462933a8bdbc`. B vem da revisão testada. As duas usam o histórico e a data local de 8 de maio de 2026 definidos em [SampleData](Tests/SampleData.cs), consultam os volumes virtuais e sinalizam quando o WPF chega a ApplicationIdle após montar as oito colunas. Esse sinal estima quando os dados estão prontos. A apresentação física do quadro não é medida.

O [coletor](Bench/Compare.ps1) descarta um aquecimento por versão e executa três sequências ABBA. A sondagem ocorre a cada 20 ms. WindowMs indica a primeira resposta da janela, ReadyMs indica o sinal do gráfico e StartCpuMs soma CPU até observar ambos. IdleCpuMs cobre os cinco segundos seguintes. A memória é medida ao fim desse intervalo. O resumo mostra medianas, variação relativa e hashes. Uma referência zero deixa a variação indefinida.

O alerta pede nova medição se o aumento superar 15% e atingir pelo menos 100 ms ou 5 MiB. São limites de triagem, sem reprovação automática por ruído. Falha de abertura, histórico ausente, travamento ou saída anormal interrompem o teste. Outra execução de B verifica 60 respostas em cinco minutos de repouso. Esse intervalo não cobre uso prolongado nem mudanças de carga.

Cada cópia instrumentada agenda o fechamento da própria janela dois segundos após o período de coleta. O coletor exige saída normal antes da próxima rodada. O executável comum não contém o temporizador e passa por um teste de fechamento externo separado.

Para reaproveitar a bancada, mantenha o [cálculo de medianas](Bench/Statistics.ps1) e seus [testes sem interface](Bench/Test-Statistics.ps1). Adapte a inicialização, o sinal de prontidão e o encerramento ao aplicativo. Para programas na bandeja, meça o primeiro uso do menu separadamente. Não exija uma janela principal nem extrapole medições de tela simulada para o monitor físico.

Para testes físicos, combine antes uma janela de uso. Verifique que nenhum processo do DiskMargin ficou aberto ao sair e que as tarefas do monitor e do ReTrim permanecem inalteradas. Compare a leitura no mesmo instante com `Verificar-Espaco.ps1`. Para validar a compatibilidade sem a interface, rode os testes do playbook descritos no README da raiz.
