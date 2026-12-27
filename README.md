# Windows Disk Space Playbook

[Português do Brasil](README.pt-BR.md)

Can this machine run one more Gradle build or Android emulator without running out of disk space? The toolkit compares the expected peak with the free space you want to keep after the run.

## Start with a read-only check

From the repository root, run this in Windows PowerShell 5.1 or PowerShell 7.

~~~powershell
.\scripts\Verificar-Espaco.ps1 -Caminhos @((Get-Location).Path, $env:TEMP) -MargemGiB 30 -PicoGiB 8
~~~

The example needs **38 GiB free** on each affected fixed volume, including the Windows volume. It allows for an 8 GiB peak and a 30 GiB margin. Adjust the peak to match your workload. External applications can still consume space.

## Choose the next step

- For a [Gradle run](scripts/Executar-TesteGradle.ps1), select the smallest task that answers the question.
- For an isolated Android test, use the [disposable emulator runner](scripts/Executar-TesteEmulador.ps1). Choose the [persistent runner](scripts/Executar-TestePersistente.ps1) when state must survive between runs.
- Before cleanup, preserve evidence needed to reproduce the result and verify who owns each output. Measure free space on the same volume again after cleanup.

The [operator guide](README.pt-BR.md) covers reservations, monitoring, recovery and maintenance. The [agent guide](AGENTS.md) explains when to defer local work.

## Operator references

- <a id="evitar-a-piscada-do-terminal-no-monitor-agendado"></a>[evitar a piscada do terminal no monitor agendado](README.pt-BR.md#evitar-a-piscada-do-terminal-no-monitor-agendado)
- <a id="ler-o-histórico"></a>[ler o histórico](README.pt-BR.md#ler-o-histórico)
- <a id="medir-antes-e-depois-da-limpeza"></a>[medir antes e depois da limpeza](README.pt-BR.md#medir-antes-e-depois-da-limpeza)
- <a id="otimização-semanal-do-ssd"></a>[otimização semanal do ssd](README.pt-BR.md#otimização-semanal-do-ssd)
- <a id="rodar-em-um-android-emulator-descartável"></a>[rodar em um android emulator descartável](README.pt-BR.md#rodar-em-um-android-emulator-descartável)
