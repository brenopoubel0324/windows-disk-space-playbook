#requires -Version 5.1
$ErrorActionPreference = 'Stop'
$scripts = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts'
. (Join-Path $scripts 'Compartilhado.ps1')
function Confirmar([bool]$Ok, [string]$Mensagem) {
    if (-not $Ok) { throw $Mensagem }
}

$baseTemp = (Get-CaminhoLocal ([IO.Path]::GetTempPath())).TrimEnd('\')
$raiz = Join-Path $baseTemp ("ssd-playbook-teste-" + [guid]::NewGuid().ToString('N'))
$projeto = Join-Path $raiz 'projeto com espaço'
$modoAnterior = $env:SSD_PLAYBOOK_FIXTURE_MODO
$marcadorAnterior = $env:SSD_PLAYBOOK_FIXTURE_MARCADOR
try {
    [void][IO.Directory]::CreateDirectory($projeto)
    $wrapper = @'
@echo off
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -File "%~dp0fixtures.ps1"
exit /b %ERRORLEVEL%
'@
    $fixtures = @'
$ErrorActionPreference = 'Stop'
$builds = $env:BRENO_ANDROID_SAIDAS_GRADLE
$evidencias = $env:BRENO_ANDROID_EVIDENCIAS
$registros = @{
    'app-a\qa\resumo.json' = '{"suite":"exemplo"}'
    'app-a\intermediates\metricas.csv' = 'tempo,1'
    'app-a\generated\matrix.xml' = '<suite/>'
    'app-a\intermediates\debug.apk' = 'APK sintetico'
    'app-a\intermediates\Demo.class' = 'bytecode sintetico'
    'app-a\intermediates\compile_app_classes_jar\debug\bundleDebugClassesToCompileJar\classes.jar' = 'compilado'
    'app-a\test-tmp\robolectric-nativeruntime123\.obsolete' = ''
    'app-a\test-tmp\robolectric-nativeruntime123\fonts\Demo.ttc' = 'fonte temporaria'
    'app-a\test-tmp\robolectric-nativeruntime123\resultado.xml' = 'relatorio'
    'app-a\test-tmp\robolectric-nativeruntime456\fonts\Demo.ttc' = 'ainda em uso'
    'app-a\qa\captura.bin' = 'saida desconhecida'
}
foreach ($entrada in $registros.GetEnumerator()) {
    $arquivo = Join-Path $builds $entrada.Key
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $arquivo))
    [IO.File]::WriteAllText($arquivo, $entrada.Value)
}
[IO.File]::WriteAllText($env:SSD_PLAYBOOK_FIXTURE_MARCADOR, 'executou')
if ($env:SSD_PLAYBOOK_FIXTURE_MODO -ne 'sem-evidencia') {
    [IO.File]::WriteAllText((Join-Path $evidencias 'relatorio.json'), '{"fixture":true}')
}
Write-Output 'Resultado sintetico'
if ($env:SSD_PLAYBOOK_FIXTURE_MODO -eq 'falha') { exit 17 }
exit 0
'@
    [IO.File]::WriteAllText((Join-Path $projeto 'gradlew.bat'), $wrapper)
    [IO.File]::WriteAllText((Join-Path $projeto 'fixtures.ps1'), $fixtures, [Text.UTF8Encoding]::new($true))

    $m = Get-MedicaoDeReserva 'C:\' (8GB) (30GB) (8GB)
    Confirmar (-not $m.Liberado -and $m.NecessarioBytes -eq 38GB) '8 GiB não podem liberar uma rodada de 38 GiB.'
    $m = Get-MedicaoDeReserva 'C:\' (38GB) (30GB) (8GB)
    Confirmar $m.Liberado 'O limite exato foi recusado.'
    $m = Get-MedicaoDeReserva 'C:\' (38GB - 1) (30GB) (8GB)
    Confirmar (-not $m.Liberado) 'Um byte abaixo da reserva foi liberado.'

    $volumes = Get-VolumeDasSaidas @($raiz)
    & {
        function Test-ReTrimEmCurso { return $true }
        $bloqueado = $false
        try {
            $indevida = Enter-ReservaDeEspaco $volumes 1 1
            Exit-ReservaDeEspaco $indevida.Travas
        } catch {
            if ($_.Exception.Message -notlike 'Otimização da unidade*') { throw }
            $bloqueado = $true
        }
        Confirmar $bloqueado 'Bancada entrou durante o ReTrim.'
    }
    $trava = Enter-ReservaDeEspaco $volumes 1 1
    try {
        $shell = (Get-Process -Id $PID).Path
        $inicioConcorrente = [Diagnostics.ProcessStartInfo]::new(
            $shell, ('-NoProfile -NonInteractive -File "{0}" -Destino "{1}" -Compartilhado "{2}"' -f
                (Join-Path $PSScriptRoot 'Tentar-Reserva.ps1'), $raiz, (Join-Path $scripts 'Compartilhado.ps1'))
        )
        $inicioConcorrente.UseShellExecute = $false
        $inicioConcorrente.CreateNoWindow = $true
        $concorrente = [Diagnostics.Process]::Start($inicioConcorrente)
        try {
            Confirmar ($concorrente.WaitForExit(15000)) 'A segunda rodada demorou a responder.'
            Confirmar ($concorrente.ExitCode -eq 8) 'Outra rodada conseguiu reservar o mesmo volume.'
        } finally { $concorrente.Dispose() }
    } finally {
        Exit-ReservaDeEspaco $trava.Travas
    }

    $executor = Join-Path $scripts 'Executar-TesteGradle.ps1'
    foreach ($caso in @(
        @{ Modo = 'sucesso'; Codigo = 0; Mantem = $false },
        @{ Modo = 'falha'; Codigo = 17; Mantem = $false },
        @{ Modo = 'sem-evidencia'; Codigo = 2; Mantem = $true }
    )) {
        $env:SSD_PLAYBOOK_FIXTURE_MODO = $caso.Modo
        $env:SSD_PLAYBOOK_FIXTURE_MARCADOR = Join-Path $raiz $caso.Modo
        $dados = Join-Path $raiz "dados-$($caso.Modo)"
        $opcoes = @{
            Projeto = $projeto; ArgumentosGradle = @(':check'); Dados = $dados
            MargemGiB = 1; PicoGiB = 1; EvidenciasObrigatorias = @('relatorio.json')
        }
        & $executor @opcoes
        $rc = $LASTEXITCODE
        Confirmar ($rc -eq $caso.Codigo) "Código divergente no caso $($caso.Modo): $rc."
        $execucao = @(Get-ChildItem -LiteralPath (Join-Path $dados 'Testes-Gradle') -Directory)[0].FullName
        $r = Get-Content -LiteralPath (Join-Path $execucao 'Execucao.json') -Raw | ConvertFrom-Json
        foreach ($preservado in 'qa\resumo.json', 'intermediates\metricas.csv', 'generated\matrix.xml',
                'intermediates\debug.apk', 'qa\captura.bin', 'test-tmp\robolectric-nativeruntime123\resultado.xml',
                'test-tmp\robolectric-nativeruntime456\fonts\Demo.ttc') {
            Confirmar (Test-Path -LiteralPath (Join-Path $execucao "builds\app-a\$preservado")) "Perdeu $preservado."
        }
        $bytecode = Join-Path $execucao 'builds\app-a\intermediates\Demo.class'
        foreach ($relativo in 'test-tmp\robolectric-nativeruntime123\fonts\Demo.ttc',
                'intermediates\compile_app_classes_jar\debug\bundleDebugClassesToCompileJar\classes.jar') {
            $arquivo = Join-Path $execucao "builds\app-a\$relativo"
            Confirmar ((Test-Path -LiteralPath $arquivo) -eq $caso.Mantem) "Retenção incorreta de $relativo."
        }
        Confirmar ((Test-Path -LiteralPath $bytecode) -eq $caso.Mantem) "Descarte incorreto no caso $($caso.Modo)."
        if ($caso.Mantem) {
            Confirmar ($r.Gradle -eq 0 -and $r.Limpeza.ItensPendentes -eq 1) 'A pendência deve ficar separada da saída Gradle.'
        } else {
            $prova = @($r.Evidencias | Where-Object Arquivo -eq 'evidencias\relatorio.json')
            Confirmar ($prova.Count -eq 1) 'Relatório sem comprovante de leitura.'
            Confirmar ($prova[0].Sha256 -eq (Get-FileHash -LiteralPath (Join-Path $execucao 'evidencias\relatorio.json')).Hash) 'SHA-256 do relatório divergente.'
        }
    }

    $sistema = [IO.DriveInfo]::new("$($env:SystemDrive)\")
    if ($sistema.AvailableFreeSpace -lt (2049 * 1GB)) {
        $env:SSD_PLAYBOOK_FIXTURE_MARCADOR = Join-Path $raiz 'negado'
        $dados = Join-Path $raiz 'dados-negados'
        $negado = $false
        try {
            & $executor -Projeto $projeto -ArgumentosGradle @(':check') -Dados $dados -MargemGiB 2048 -PicoGiB 1
        } catch {
            if ($_.Exception.Message -notmatch 'Espaço insuficiente') { throw }
            $negado = $true
        }
        Confirmar ($negado -and -not (Test-Path -LiteralPath $dados) -and
            -not (Test-Path -LiteralPath $env:SSD_PLAYBOOK_FIXTURE_MARCADOR)) 'O pré-voo não impediu o início da rodada.'
    }
    Write-Output 'Sucesso, falha, evidência ausente, limites de espaço e concorrência verificados.'
} finally {
    $env:SSD_PLAYBOOK_FIXTURE_MODO = $modoAnterior
    $env:SSD_PLAYBOOK_FIXTURE_MARCADOR = $marcadorAnterior
    if (Test-Path -LiteralPath $raiz) {
        $resolvido = Get-CaminhoLocal $raiz
        if ([IO.Path]::GetDirectoryName($resolvido) -ieq $baseTemp -and
            [IO.Path]::GetFileName($resolvido) -match '^ssd-playbook-teste-[0-9a-f]{32}$') {
            [IO.Directory]::Delete($resolvido, $true)
        }
    }
}
