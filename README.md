# Playbook de espaço em disco no Windows

Inventário, reserva de espaço e descarte ao fim de rodadas Gradle e Android. O fluxo prioriza manter a máquina utilizável durante os testes e guardar o material necessário para repetir um resultado.

O [roteiro para agentes](AGENTS.md) orienta a decisão sobre o que medir, o que executar localmente, quando usar a nuvem e quais evidências permitem descartar uma saída.

O [DiskMargin](diskmargin/README.md) é uma interface opcional de diagnóstico para Windows x64. Consulte o espaço livre e o histórico, simule uma rodada por volume e confira candidatos Quick Boot e o estado registrado do ReTrim. As rotinas abaixo funcionam sem instalar o painel.

O [plano de ação do DiskMargin](docs/plano-diskmargin.md) descreve as próximas etapas e os critérios para validar cada mudança.

## Comece pela verificação

Execute o diagnóstico na raiz do repositório com Windows PowerShell 5.1 ou PowerShell 7.

~~~powershell
.\scripts\Verificar-Espaco.ps1 -Caminhos @((Get-Location).Path, $env:TEMP) -MargemGiB 30 -PicoGiB 8
~~~

Esse comando é de leitura. As entradas gerenciadas usam a mesma conta. No exemplo são necessários **38 GiB livres** antes da rodada para reservar 30 GiB após o pico previsto de 8 GiB. Ajuste o pico pelo tipo de build. Cada volume fixo envolvido inclui a reserva completa, inclusive o volume do Windows. Uma rodada concorrente do playbook no mesmo volume é recusada. Programas externos continuam capazes de consumir espaço.

## Medir antes e depois da limpeza

Faça uma varredura com o WizTree antes da limpeza e outra ao terminar. Use o mesmo volume, os mesmos filtros, a mesma unidade e o mesmo nível de acesso nas duas leituras. Em NTFS, o modo administrador permite a leitura direta da tabela de arquivos (MFT). Registre as áreas que ficaram fora da leitura. [Guia do WizTree](https://www.diskanalyzer.com/guide)

1. **Antes da limpeza.** Na coluna **Alocado** (**Allocated**), registre a ocupação dos caminhos candidatos. Anote o horário e os bytes livres do volume.
2. **Depois da limpeza.** Atualize a varredura e registre os mesmos caminhos e o espaço livre. Se uma pasta sumir da lista, confirme a remoção antes de registrar zero.
3. **Compare.** Subtraia o espaço livre inicial do final para calcular o saldo observado no volume. Por caminho, subtraia o espaço alocado final do inicial para medir a redução. Some apenas caminhos sem sobreposição. Com hard links, o WizTree pode atribuir os mesmos bytes a outro caminho entre as leituras. Use a variação de `LivreBytes` para conferir o ganho no volume. Registre atividades concorrentes que afetem a leitura, como builds e atualizações.

Para registrar o horário e o campo `LivreBytes`, execute os comandos nas duas medições. Ajuste `C:\` para o caminho em análise e compare a entrada do mesmo volume.

~~~powershell
Get-Date -Format o
.\scripts\Verificar-Espaco.ps1 -Caminhos @('C:\')
~~~

Guarde o resumo localmente, fora dos diretórios em limpeza. Se precisar de CSV, exporte apenas os caminhos necessários e salve o arquivo em outro volume, fora do Git. Se o volume medido for o único disponível, guarde só o resumo.

## Criar uma bancada sem duplicar APKs

Para uma revisão ou teste que dispensa APKs históricos, crie um diretório novo a partir de um commit. No Codex, use a pasta reservada às worktrees, uma branch com prefixo `codex/` e vincule a bancada ao chat depois da criação.

~~~powershell
$destino = Join-Path $env:USERPROFILE '.codex\worktrees\rodada-01\MeuApp'
.\scripts\Nova-Bancada.ps1 -Projeto 'C:\Projetos\MeuApp' -Destino $destino -Revisao HEAD -Branch codex/rodada-01
~~~

O comando usa [git worktree add --no-checkout](https://git-scm.com/docs/git-worktree) e configura o [checkout seletivo](https://git-scm.com/docs/git-sparse-checkout) antes de materializar os arquivos. Omite apenas os APKs rastreados sob `artifacts/` na raiz, inclusive em subpastas. O Git pode ativar a extensão de configuração por worktree. A seleção vale só para a nova bancada. O script recusa destinos existentes, deixa alterações locais na origem e informa o SHA e a quantidade omitida. Sem `-Branch`, usa HEAD destacado.

A regra vale para novas bancadas criadas por essa entrada. Use um checkout completo se a tarefa precisar de todo o histórico. Para recuperar uma versão específica na bancada, use `git restore --ignore-skip-worktree-bits --source=HEAD --worktree -- artifacts/versao.apk` somente se o destino estiver ausente. Para voltar à seleção completa, confira a folga e use `git sparse-checkout disable` na bancada. Nunca deduplique APKs já existentes pelo nome ou pelo tamanho.

## Monitor de espaço livre

O monitor do Windows x64 pode ser usado sem Android. A instalação usa o compilador C# do .NET Framework 4.x e o Agendador de Tarefas. Execute na conta que usará o monitor. A simulação e a consulta de estado são de leitura.

~~~powershell
$base = Join-Path $env:LOCALAPPDATA 'Gerenciador-Espaco-SSD'
.\scripts\Gerenciar-Espaco-SSD.ps1 -Acao Simular
.\scripts\Gerenciar-Espaco-SSD.ps1 -Acao Instalar
.\scripts\Gerenciar-Espaco-SSD.ps1 -Acao Status
~~~

Para ativar a limpeza automática em uma **instalação nova**, crie antes a pasta `$base`, copie [monitor.exemplo.psd1](scripts/monitor.exemplo.psd1) para `$base\monitor.local.psd1` e ajuste `Laboratorios`. Use apenas nomes de pastas exclusivas de teste diretamente em `%LOCALAPPDATA%`. Confira `-Acao Simular` e use `-Acao Instalar -LimparQuickBoot` no lugar da instalação acima. A instalação faz uma primeira verificação. Sem a opção, a tarefa só monitora. A configuração privada fica fora do Git.

A tarefa verifica o volume do Windows no logon e a cada cinco minutos. Abaixo de 60 GiB, avalia candidatos a cada 15 minutos e retoma pendências após o fechamento dos emuladores. Abaixo de 30 GiB, o nível é crítico. A janela de queda recente é de 30 minutos. As medições por área ocorrem a cada 15 minutos ou ao investigar uma queda comparável. A descoberta em largura percorre as raízes autorizadas e ignora redirecionamentos, itens offline e árvores de ferramentas e build. SDKs, discos de dados e snapshots com arquivos adicionais ficam preservados.

A tarefa exige `ram.img` como único arquivo em `snapshots/default_boot`, idade mínima de uma hora, AVD identificado no registro de lançamento, ausência de emulador, trava exclusiva e nova conferência do arquivo. Aceita `-no-snapshot` ou as duas opções `-no-snapshot-load` e `-no-snapshot-save` juntas. [Opções do Android Emulator](https://developer.android.com/studio/run/emulator-commandline)

### Otimização semanal do SSD

O [controle de ReTrim](scripts/Otimizar-Unidade.ps1) é opcional. Consulte primeiro a configuração. Se a tarefa de otimização do Windows estiver habilitada, deixe o Windows cuidar dela. Este controle atende máquinas em que a tarefa nativa está desligada e a manutenção global precisa permanecer como está. Ele não altera políticas do computador nem o Sensor de Armazenamento.

~~~powershell
.\scripts\Otimizar-Unidade.ps1 -Acao Consultar
~~~

1. Para usar a alternativa, confira o código e execute `.\scripts\Otimizar-Unidade.ps1 -Acao Instalar` uma vez como administrador na mesma conta do monitor. O registro recusa substituir uma tarefa existente.
2. Ative `OtimizarSSD = $true` na tabela de `monitor.local.psd1`, preservando as demais opções. O instalador do monitor copia o auxiliar quando a opção está ativa. Numa instalação existente, salve uma cópia dos arquivos anteriores e atualize os dois scripts na pasta instalada antes de ligar a opção.
3. Confira `Otimizacao` em `Estado.json` após um disparo. Para consultar a situação atual sem solicitar manutenção, repita a consulta acima. Para desfazer, desligue a opção e execute `.\scripts\Otimizar-Unidade.ps1 -Acao Remover` como administrador.

O monitor decide **quando** solicitar a operação enquanto a conta está conectada. A ação `Playbook SSD - ReTrim` fica sem gatilho próprio. Ela executa como SYSTEM apenas o [defrag.exe com /L](https://learn.microsoft.com/windows-server/administration/windows-commands/defrag) do Windows no volume do sistema. O Agendador concede à conta indicada leitura e execução da ação. O monitor e os scripts de usuário continuam sem elevação. A opção é para SSD local NTFS de conexão NVMe, SATA ou ATA. [ReTrim](https://learn.microsoft.com/powershell/module/storage/optimize-volume) informa ao SSD quais blocos estão livres. Não conte essa operação como espaço recuperado.

O monitor consulta a tarefa nativa e o último sucesso do volume no máximo a cada 24 horas em condições normais. A partir de sete dias sem sucesso, verifica alimentação externa, tipo e saúde do disco, TRIM, processos de teste e reserva do volume. Se houver impedimento, adia por duas horas. A verificação é pontual e outros aplicativos podem começar depois. Ao completar 14 dias sem sucesso confirmado, registra `Atrasada` e tenta recuperar a manutenção nas mesmas condições, com intervalo mínimo de 24 horas entre inícios. Se a tarefa nativa voltar a ser habilitada, a alternativa cede a ela.

`Solicitada` indica pedido ao Agendador. Após 30 minutos, o monitor busca a confirmação. Só um evento 258 de ReTrim para o volume correto conta como sucesso. O reconhecimento cobre os nomes da operação em português do Brasil e inglês nos 256 eventos de ID 258 mais recentes do provedor. Sem histórico reconhecido, confira o log e faça a primeira otimização pelo Windows antes de depender da rotina. Ação alterada, acesso indisponível ou monitor desligado exigem revisão. Para evitar duplicidade, não configure outro gatilho no Agendador.

O monitor avisa sobre falhas do Agendador, falta de confirmação após 30 minutos, tarefa indisponível ou atraso de 14 dias. Verifique `Otimizacao` e `AvisoReTrim` em `Estado.json`. O mesmo aviso reaparece no máximo uma vez por dia enquanto persistir. O controle confere também o limite de 30 minutos, a interrupção na bateria e a política de ignorar instâncias simultâneas. Atualize `Compartilhado.ps1` junto com os executores. Sob a mesma reserva, eles verificam se a ação está na fila ou em execução e se há um processo de otimização ativo antes de começar a rodada. Isso não impede aplicativos externos de iniciar.

### Ler o histórico

~~~powershell
$estado = Get-Content -LiteralPath "$base\Estado.json" -Raw -Encoding UTF8 | ConvertFrom-Json
$estado | Select-Object HorarioUtc,LivreGiB,DuracaoMs,Adiamento,FalhasBusca
$estado.MedicaoAreas.Areas | Format-Table Area,BytesLogicos,Motivo,UltimoValidoUtc
$estado.HistoricoDiario | Format-Table Dia,Area,Minimo,Pico,SaldoDia,Variacao7Dias
~~~

O histórico local mantém até oito datas. Cada linha guarda o primeiro e o último valor válidos do dia, mínimo, pico e variação desde a primeira leitura. A comparação semanal usa a última leitura da mesma área sete dias antes e fica vazia sem referência. A linha `LivreBytes` mede a folga do volume. Outras linhas medem bytes lógicos, sujeitos a arquivos esparsos e hard links. Não some as áreas para estimar espaço recuperado. Após remover RAM, o monitor atualiza a referência de espaço e das pastas para detectar uma nova queda no intervalo seguinte. Consulte `UltimaLimpeza.VariacaoLivreBytes` e compare o volume também após outra rodada.

O monitor prioriza bancadas Git ainda sem leitura e as mais antigas. Com leituras vencidas ou ausentes, tenta medir metade das bancadas por disparo. Em condições normais, tenta um quinto. O limite por quantidade é de pelo menos seis pastas e o orçamento continua em 20 segundos. Veja `LoteGit.Itens` para conferir horários e falhas. O total lógico de `BancadasGit` exige todas as leituras válidas dentro de 35 minutos. Por reunir horários diferentes, fica fora da atribuição de quedas instantâneas.

O leitor de metadados usa `Add-Type` quando precisa medir as pastas. O lote Git tem até 20 segundos, com até 15 por pasta. A rodada das demais áreas tem orçamento de 75 segundos, com até 20 para temporários, 42 para testes Gradle e 6,5 para cada outra área. Os limites são verificados entre entradas. Uma chamada lenta do sistema pode ultrapassá-los. Confira `MedicaoAreas.Areas[].DuracaoMs` e `Motivo`. Uma leitura interrompida, incompleta ou impedida pela política do sistema preserva o último total válido e fica fora da comparação. O tamanho parcial serve apenas para diagnóstico.

Se faltar tempo em `TempUsuario` ou `TestesGradle`, o próximo disparo reaproveita até 2.048 subtotais completos por área por até 35 minutos. O monitor redescobre as pastas e confere identificadores calculados com o caminho e as datas de criação e modificação do diretório. Não abre caminhos fornecidos pelo registro. Alterações internas podem não mudar a data da pasta. Por isso, `EmLote` identifica uma estimativa de horários diferentes, excluída das comparações de queda e de qualquer decisão de descarte. Após completar a leitura, o monitor descarta os subtotais. Nenhuma parte pendente vale como espaço recuperável.

`FalhasBusca` indica descoberta incompleta. Um valor nulo com `Motivo` significa medição indisponível. Consulte `UltimoValido` e seu horário. A tarefa limita o tempo de busca e medição e salva o estado por substituição atômica. O registro de queda mostra correlação temporal, sem atribuir a um processo toda a variação do disco.

### Atualização e reversão

A instalação recusa substituir uma tarefa existente. Antes de atualizar, salve a definição XML da tarefa e uma cópia dos arquivos instalados. Confira a conta, a configuração e a compatibilidade do iniciador. Com a tarefa ociosa, substitua o script instalado pela revisão validada e verifique o próximo disparo. Para reverter, restaure a cópia anterior e confira a próxima leitura. Para remover o agendamento próprio, use `-Acao Desinstalar`. Os arquivos locais e o histórico permanecem para inspeção. A instalação espera um destino sem executável ou script anterior.

### Evitar a piscada do Terminal no monitor agendado

No Windows 11, uma tarefa que chama `powershell.exe -WindowStyle Hidden` pode exibir brevemente o Windows Terminal. Para iniciar o monitor sem criar um console, use um iniciador do subsistema gráfico do Windows (`winexe`) que execute o PowerShell com `UseShellExecute = false` e `CreateNoWindow = true`. O iniciador deve passar os argumentos do monitor, aguardar sua conclusão e devolver seu código de saída. [Ocorrência no Windows Terminal](https://github.com/microsoft/terminal/issues/12464) · [Inicialização sem console no .NET](https://learn.microsoft.com/en-us/dotnet/api/system.diagnostics.processstartinfo.createnowindow?view=netframework-4.8.1)

Atualize a ação com `Set-ScheduledTask -Action`, preservando a conta, os gatilhos e as configurações da tarefa. Configure o mesmo iniciador no procedimento de instalação do monitor. Em um disparo agendado, confira o código de saída, o horário da nova medição e se alguma janela do Terminal apareceu. [Atualizar uma tarefa agendada](https://learn.microsoft.com/en-us/powershell/module/scheduledtasks/set-scheduledtask)

### Proteger a margem e reutilizar o Robolectric

Para manter 30 GiB livres após o pico estimado, defina `MargemMinimaGiB = 30` no `monitor.local.psd1` ao lado de `Compartilhado.ps1`. O pré-voo dos executores Gradle, emulador e perfil persistente recusa margens menores, inclusive com outro destino de dados. O pico se soma à margem. A manutenção com reserva 0/0 continua disponível. Sem a chave, valem os parâmetros de cada rodada. A reserva é uma condição de entrada e não limita gravações externas.

Para projetos que usam `TALOS_ROBOLECTRIC_RUNTIME_DIR` e `tools/robolectric-runtimes.json`, prepare os JARs na subpasta `Robolectric` junto ao executor Gradle. Use o preparador do projeto confiável, verifique os SHA-512 e só então defina `CacheRobolectric = $true`. O executor confere cada versão do manifesto antes do build e interrompe a rodada se houver divergência. Mantém uma variável já definida pelo chamador sob responsabilidade dele. Sem manifesto, o projeto segue o fluxo habitual. Desative a opção para retornar ao comportamento anterior.

O executor já registra `Gradle.log` na raiz. Liste em `-EvidenciasObrigatorias` somente arquivos produzidos sob `evidencias`. Uma prova ausente suspende o descarte.

## Rodar Gradle

O exemplo usa um projeto confiável que contém `gradlew.bat`.

~~~powershell
.\scripts\Executar-TesteGradle.ps1 -Projeto 'C:\Projetos\MeuApp' -ArgumentosGradle @(':app:testDebugUnitTest')
~~~

A variável `BRENO_ANDROID_EVIDENCIAS` fornece um destino separado para saídas próprias do roteiro Gradle. Passe `-EvidenciasObrigatorias @('relatorio.json')` quando a rodada produzir esse arquivo. O executor reabre as evidências declaradas, confere o SHA-256 e grava o comprovante antes de descartar. As evidências padrão do Gradle e do Android permanecem em `builds` na pasta da rodada.

A lista de descarte cobre bytecode, DEX e objetos sob diretórios de compilação gerada, e certos arquivos do cache de projeto criado com `--project-cache-dir`. Saídas desconhecidas permanecem na rodada, inclusive JSON, XML, CSV, APKs e relatórios em caminhos fora do padrão. O isolamento do Gradle organiza as saídas conhecidas. Use-o com scripts de build confiáveis.

O executor também reconhece o `classes.jar` gerado pelas tarefas de empacotamento das classes do aplicativo e recursos extraídos pelo Robolectric em `test-tmp/robolectric-nativeruntime<dígitos>`. A limpeza desses recursos exige um arquivo `.obsolete` vazio no próprio diretório. Só entram fontes TTF/TTC, tabelas de hifenização, dados ICU e as bibliotecas de execução previstas na lista do [executor](scripts/Executar-TesteGradle.ps1). O código de saída do teste é preservado. Se faltar uma evidência obrigatória, a limpeza da rodada é suspensa.

### Retomar limpezas Gradle

Quando o descarte fica pendente **depois** da preservação, o executor grava o SHA-256 do registro final em `Retomadas-Gradle`, fora da rodada. Se faltar log ou evidência, confira `Execucao.json` e recupere a prova: nesses casos não há autorização de retomada. Rodadas anteriores à atualização ficam preservadas até revisão individual. Não gere pedidos em massa a partir do conteúdo das pastas.

Para uma rodada antiga, confirme propriedade, encerramento, fonte, revisão, insumos, reprodução e evidências. Somente após aprovação individual, use `Executar-TesteGradle.ps1 -RodadaRevisada $id -Sha256Registro $hash` com o nome da pasta (32 dígitos hexadecimais) e o SHA-256 de `Execucao.json` conferido na revisão. Isso apenas registra o pedido e recusa hashes divergentes e pedidos já existentes.

Para ativar, valide primeiro em Windows limpo com os testes do playbook. Em instalação existente, preserve uma cópia da versão anterior e atualize juntos `Gerenciar-Espaco-SSD.ps1`, `Compartilhado.ps1`, `Executar-TesteGradle.ps1`, `Retomar-Gradle.ps1` e `Saidas-Isoladas.gradle` na pasta do monitor. Defina `RetomarGradle = $true` em `monitor.local.psd1`. A opção é independente de `-LimparQuickBoot`. Para suspender, volte a `$false`. Preserve a tarefa e os comprovantes.

Abaixo de 60 GiB, cada análise processa no máximo um pedido com pelo menos uma hora. A [retomada](scripts/Retomar-Gradle.ps1) usa a reserva do volume, revalida o registro e os hashes do log e das evidências, e aplica a lista do executor. Preserva arquivos posteriores ao término. O resultado fica separado do registro original. Pedidos concluídos recebem o sufixo `.concluido`. Confira `UltimaRetomadaGradle`, `HistoricoLimpezas` (até 20 eventos) e `LimpezasGradle` (até cinco rodadas recentes) em `Estado.json`. Simulação, consulta e instalação não executam a retomada.

O descarte também cobre o índice incremental do Kotlin, o snapshot do classpath e recursos Android gerados pelas tarefas de mesclagem, empacotamento e vinculação. A regra para XML se restringe a `merger.xml` nas tarefas previstas. Para remover uma biblioteca de `merged_native_libs`, o executor exige o mesmo módulo, variante, ABI, nome e SHA-256 no diretório `cxx`. A biblioteca original fica disponível para depuração.

## Rodar em um Android Emulator descartável

Instale JDK 17, Python 3.11 ou mais recente, Android Emulator com aceleração, Platform Tools, Command-line Tools e a imagem do perfil. Use `-Sdk`, `-JavaHome` e `-Python`, as variáveis habituais, ou uma cópia local de `scripts/config.exemplo.psd1` chamada `config.local.psd1`.

~~~powershell
.\scripts\Executar-TesteEmulador.ps1 -Bancada Android36 -Executavel powershell.exe -Argumentos @(
    '-NoProfile', '-File', 'C:\Projetos\MeuApp\testar.ps1'
) -EvidenciasObrigatorias @('relatorio.json', 'app-debug.apk')
~~~

Use `$env:ANDROID_SERIAL` e o ADB de `$env:ANDROID_LAB_ADB` com `-s` para atuar somente no alvo iniciado. Grave os arquivos declarados em `$env:ANDROID_LAB_EVIDENCE`, que é a pasta `artefatos` da rodada. `-SomenteLogs` serve para uma rodada que só produz logs. Os perfis são `Android36` (Pixel 6, imagem default), `Android37` (Pixel 7, Google APIs) e os aliases `Atlas`, `Talos` e `WatchReserve-Companion`.

O executor calcula SHA-256 dos logs e de todos os arquivos em `artefatos`, inclusive saídas parciais, antes de descartar o AVD. Confira o comprovante em `evidencias-verificadas.json`. Declare cada arquivo de acordo com o momento em que ele deve existir.

| Opção | Quando o arquivo é obrigatório |
| --- | --- |
| `-EvidenciasObrigatorias` | Sempre que o teste iniciar, inclusive na falha. Mantenha aqui os APKs e relatórios que precisam sobreviver em ambos os casos. |
| `-EvidenciasDeSucesso` | Ao terminar com código zero. Use para capturas ou marcadores que só existem após concluir uma etapa. |
| `-EvidenciasDeFalha` | Ao terminar com código diferente de zero. Use para diagnósticos que o roteiro garante na falha. |

Por exemplo, ao chamar o executor, use `-EvidenciasDeSucesso @('fim.txt','tela.png') -EvidenciasDeFalha @('erro.txt')` se o roteiro gera arquivos distintos em cada caso. Se o único diagnóstico de falha for o log, omita a segunda lista e garanta que o erro esteja registrado. Com saídas exclusivas de sucesso e sem exigências para falha, o descarte após falha requer alguma saída de diagnóstico não vazia.

Se faltar uma evidência exigida, a leitura falhar ou um hash mudar, preserve a pasta. A próxima rodada retoma descartes que já tenham comprovante válido. Uma rodada antiga sem comprovante precisa de revisão individual. Confira a fase da falha, o roteiro, os arquivos produzidos e o estado do emulador. Uma repetição bem-sucedida não substitui os registros da falha. Não altere o comprovante anterior para forçar o descarte.

Os registros locais ficam em `%LOCALAPPDATA%\Gerenciador-Espaco-SSD` por padrão. Passe `-Dados` para usar outro destino local. Consulte `Execucao.json` para distinguir teste e limpeza. O código não zero do teste é preservado. Uma rodada com teste bem-sucedido e limpeza pendente retorna `2`, e o registro confirma o motivo.

## Testar em uma bancada persistente

Para cenários que dependam de estado existente, reserve um AVD de teste autorizado no monitor e use um roteiro PowerShell confiável que inicie e encerre **seu próprio** emulador. Use `-read-only` e desative a leitura e a gravação de snapshots. O roteiro recebe `ANDROID_LAB_AVD_PATH` e deve gravar as evidências em `ANDROID_LAB_EVIDENCE`. O executor não encerra processos alheios.

~~~powershell
.\scripts\Executar-TestePersistente.ps1 -Avd "$env:LOCALAPPDATA\LaboratorioAndroid\avd\exemplo.avd" -Roteiro 'C:\Projetos\MeuApp\teste.ps1' -EvidenciasObrigatorias @('relatorio.xml')
~~~

O executor reserva espaço, mantém os logs e valida as evidências por SHA-256, inclusive na falha. Só tenta remover imediatamente uma RAM nova da rodada após confirmar o lançamento e o encerramento. Uma RAM anterior não é descartada pelo executor. A rotina periódica continua com o limite de uma hora e as próprias verificações. Consulte `Testes-Persistentes\<id>\Execucao.json`. A falha do teste mantém seu código. Sucesso com pendência devolve 2.

Se faltar evidência ou a execução for interrompida, o marcador `pendente-<hash>.txt` aponta para o registro e impede o monitor de descartar a RAM do perfil. Confira esse registro, recupere as evidências, verifique o estado do AVD e encerre os processos da rodada antes de retirar apenas o marcador correspondente. O teste não substitui o executor de AVD descartável para cenários sem estado.

## Validar e ampliar a adoção

~~~powershell
powershell.exe -NoProfile -File .\tests\Testar-Otimizacao.ps1
powershell.exe -NoProfile -File .\tests\Testar-Monitor.ps1
powershell.exe -NoProfile -File .\tests\Testar-Bancada.ps1
powershell.exe -NoProfile -File .\tests\Testar-Persistente.ps1
powershell.exe -NoProfile -File .\tests\Testar-Playbook.ps1
python -B -m unittest discover -s tests -p test_disposable_avd.py
~~~

Os testes do monitor usam perfis sintéticos, verificam a trava, a descoberta aninhada, o histórico e leituras parciais. O teste Git usa um repositório temporário e verifica os APKs omitidos, a preservação de relatórios e as mudanças da origem. Os testes sintéticos também cobrem preservação quando falta uma evidência, falha com código do teste preservado, recuperação do AVD após interrupção, concorrência no mesmo volume e recusa por espaço insuficiente. O fechamento do Gradle cobre o término normal e seus erros. Uma interrupção forçada do PowerShell deixa as saídas para inspeção. O pré-voo e o descarte de AVDs são para Windows. Valide as dependências e um cenário real representativo numa segunda instalação antes da adoção mais ampla.

Na validação inicial em Windows 11, as provas de PowerShell passaram nas versões 5.1 e 7, e os seis testes Python passaram. Uma rodada real na API 36 abriu um APK de teste, propagou a falha controlada com código `17` e removeu o AVD após confirmar o APK e o relatório por SHA-256.

Referências da rotina. [Medição com Sysinternals DU](https://learn.microsoft.com/en-us/sysinternals/downloads/du) · [Retenção do Gradle](https://docs.gradle.org/current/userguide/directory_layout.html) · [Android Emulator](https://developer.android.com/studio/run/emulator-commandline) · [Componentes do Windows](https://learn.microsoft.com/en-us/windows-hardware/manufacture/desktop/clean-up-the-winsxs-folder) · [Franquia do GitHub](https://docs.github.com/en/billing/reference/product-usage-included)
