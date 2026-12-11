# Playbook de espaço em disco no Windows

Inventário, reserva de espaço e descarte ao fim de rodadas Gradle e Android. O fluxo prioriza manter a máquina utilizável durante os testes e guardar o material necessário para repetir um resultado.

O [roteiro para agentes](AGENTS.md) orienta a decisão sobre o que medir, o que executar localmente, quando usar a nuvem e quais evidências permitem descartar uma saída.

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

### Evitar a piscada do Terminal no monitor agendado

No Windows 11, uma tarefa que chama `powershell.exe -WindowStyle Hidden` pode exibir brevemente o Windows Terminal. Para iniciar o monitor sem criar um console, use um iniciador do subsistema gráfico do Windows (`winexe`) que execute o PowerShell com `UseShellExecute = false` e `CreateNoWindow = true`. O iniciador deve passar os argumentos do monitor, aguardar sua conclusão e devolver seu código de saída. [Ocorrência no Windows Terminal](https://github.com/microsoft/terminal/issues/12464) · [Inicialização sem console no .NET](https://learn.microsoft.com/en-us/dotnet/api/system.diagnostics.processstartinfo.createnowindow?view=netframework-4.8.1)

Atualize a ação com `Set-ScheduledTask -Action`, preservando a conta, os gatilhos e as configurações da tarefa. Configure o mesmo iniciador no procedimento de instalação do monitor. Em um disparo agendado, confira o código de saída, o horário da nova medição e se alguma janela do Terminal apareceu. [Atualizar uma tarefa agendada](https://learn.microsoft.com/en-us/powershell/module/scheduledtasks/set-scheduledtask)

## Rodar Gradle

O exemplo usa um projeto confiável que contém `gradlew.bat`.

~~~powershell
.\scripts\Executar-TesteGradle.ps1 -Projeto 'C:\Projetos\MeuApp' -ArgumentosGradle @(':app:testDebugUnitTest')
~~~

A variável `BRENO_ANDROID_EVIDENCIAS` fornece um destino separado para saídas próprias do roteiro Gradle. Passe `-EvidenciasObrigatorias @('relatorio.json')` quando a rodada produzir esse arquivo. O executor reabre as evidências declaradas, confere o SHA-256 e grava o comprovante antes de descartar. As evidências padrão do Gradle e do Android permanecem em `builds` na pasta da rodada.

A lista de descarte cobre bytecode, DEX e objetos sob diretórios de compilação gerada, e certos arquivos do cache de projeto criado com `--project-cache-dir`. Saídas desconhecidas permanecem na rodada, inclusive JSON, XML, CSV, APKs e relatórios em caminhos fora do padrão. O isolamento do Gradle organiza as saídas conhecidas. Use-o com scripts de build confiáveis.

## Rodar em um Android Emulator descartável

Instale JDK 17, Python 3.11 ou mais recente, Android Emulator com aceleração, Platform Tools, Command-line Tools e a imagem do perfil. Use `-Sdk`, `-JavaHome` e `-Python`, as variáveis habituais, ou uma cópia local de `scripts/config.exemplo.psd1` chamada `config.local.psd1`.

~~~powershell
.\scripts\Executar-TesteEmulador.ps1 -Bancada Android36 -Executavel powershell.exe -Argumentos @(
    '-NoProfile', '-File', 'C:\Projetos\MeuApp\testar.ps1'
) -EvidenciasObrigatorias @('relatorio.json', 'app-debug.apk')
~~~

Use `$env:ANDROID_SERIAL` e o ADB de `$env:ANDROID_LAB_ADB` com `-s` para atuar somente no alvo iniciado. Grave os arquivos declarados em `$env:ANDROID_LAB_EVIDENCE`, que é a pasta `artefatos` da rodada. `-SomenteLogs` serve para uma rodada que só produz logs. Os perfis são `Android36` (Pixel 6, imagem default), `Android37` (Pixel 7, Google APIs) e os aliases `Atlas`, `Talos` e `WatchReserve-Companion`.

O executor grava os hashes em `evidencias-verificadas.json` antes do descarte e os confere de novo na retomada. Quando uma evidência esperada falta, ele mantém os dados do AVD e registra a pendência. Inclua o relatório ou APK esperado também nas saídas de falha, quando o teste chegou a executar.

Os registros locais ficam em `%LOCALAPPDATA%\Gerenciador-Espaco-SSD` por padrão. Passe `-Dados` para usar outro destino local. Consulte `Execucao.json` para distinguir teste e limpeza. O código não zero do teste é preservado. Uma rodada com teste bem-sucedido e limpeza pendente retorna `2`, e o registro confirma o motivo.

## Validar e ampliar a adoção

~~~powershell
powershell.exe -NoProfile -File .\tests\Testar-Playbook.ps1
python -B -m unittest discover -s tests -p test_disposable_avd.py
~~~

Os testes sintéticos cobrem preservação quando falta uma evidência, falha com código do teste preservado, recuperação do AVD após interrupção, concorrência no mesmo volume e recusa por espaço insuficiente. O fechamento do Gradle cobre o término normal e seus erros. Uma interrupção forçada do PowerShell deixa as saídas para inspeção. O pré-voo e o descarte de AVDs são para Windows. Valide as dependências e um cenário real representativo numa segunda instalação antes da adoção mais ampla.

Na validação inicial em Windows 11, as provas de PowerShell passaram nas versões 5.1 e 7, e os seis testes Python passaram. Uma rodada real na API 36 abriu um APK de teste, propagou a falha controlada com código `17` e removeu o AVD após confirmar o APK e o relatório por SHA-256.

Referências da rotina. [Medição com Sysinternals DU](https://learn.microsoft.com/en-us/sysinternals/downloads/du) · [Retenção do Gradle](https://docs.gradle.org/current/userguide/directory_layout.html) · [Android Emulator](https://developer.android.com/studio/run/emulator-commandline) · [Componentes do Windows](https://learn.microsoft.com/en-us/windows-hardware/manufacture/desktop/clean-up-the-winsxs-folder) · [Franquia do GitHub](https://docs.github.com/en/billing/reference/product-usage-included)
