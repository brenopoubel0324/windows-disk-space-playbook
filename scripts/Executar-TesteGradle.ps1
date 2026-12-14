#requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Projeto,
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string[]]$ArgumentosGradle,
    [string[]]$EvidenciasObrigatorias = @(),
    [string]$Dados = (Join-Path $env:LOCALAPPDATA 'Gerenciador-Espaco-SSD'),
    [ValidateRange(1, 2048)][int]$MargemGiB = 30,
    [ValidateRange(1, 2048)][int]$PicoGiB = 8
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Compartilhado.ps1')

function Test-IntermediarioGradle([string]$Relativo) {
    # Só as saídas específicas de compilação abaixo, dentro de uma rodada própria.
    if ($Relativo -match '^builds\\[^\\]+\\(?:intermediates|generated)\\.+\.(?:class|dex|o|obj)$') {
        return $true
    }
    if ($Relativo -match '^builds\\[^\\]+\\intermediates\\(?:compile|runtime)_app_classes_jar\\[\w-]+\\bundle[\w-]+ClassesTo(?:Compile|Runtime)Jar\\classes\.jar$') {
        return $true
    }
    return $Relativo -match '^cache-projeto\\(?:buildOutputCleanup|\d+(?:\.\d+)+(?:-[\w.-]+)?\\(?:checksums|executionHistory|fileChanges|fileHashes))\\[^\\]+\.(?:bin|properties)$'
}

function Test-RecursoRobolectric([string]$Relativo, [string]$Raiz) {
    # Somente a extração temporária marcada como obsoleta pelo próprio runtime.
    if ($Relativo -notmatch '^(builds\\[^\\]+\\test-tmp\\robolectric-nativeruntime[0-9]+)\\(?:fonts\\[\w.-]+\.(?:ttc|ttf)|hyphen-data\\hyph-[\w-]+\.hyb|icu\\icudt[0-9]+l\.dat|libandroid_runtime\.dll|robolectric-nativeruntime\.dll)$') {
        return $false
    }
    $marcador = Get-CaminhoLocal (Join-Path $Raiz ($Matches[1] + '\.obsolete'))
    $info = [IO.FileInfo]::new($marcador)
    return $info.Exists -and $info.Length -eq 0
}

function Remove-IntermediariosGradle([string]$Execucao) {
    $resultado = [ordered]@{ ArquivosRemovidos = 0; BytesLogicosRemovidos = [long]0; ItensPendentes = 0 }
    $pendencias = [Collections.Generic.Stack[string]]::new()
    foreach ($nome in 'builds', 'cache-projeto') {
        $pendencias.Push((Join-Path $Execucao $nome))
    }
    $prefixo = $Execucao + '\'
    $atributosInseguros = [IO.FileAttributes]::ReparsePoint -bor [IO.FileAttributes]::Offline
    while ($pendencias.Count) {
        try {
            $pasta = [IO.DirectoryInfo]::new((Get-CaminhoLocal ($pendencias.Pop())))
            if (-not $pasta.FullName.StartsWith($prefixo, [StringComparison]::OrdinalIgnoreCase)) {
                throw 'Pasta fora da execução.'
            }
            foreach ($item in $pasta.EnumerateFileSystemInfos()) {
                if ($item.Attributes -band $atributosInseguros) {
                    $resultado.ItensPendentes++
                } elseif ($item -is [IO.DirectoryInfo]) {
                    $pendencias.Push($item.FullName)
                } elseif ((Test-IntermediarioGradle ($item.FullName.Substring($prefixo.Length))) -or
                    (Test-RecursoRobolectric ($item.FullName.Substring($prefixo.Length)) $Execucao)) {
                    try {
                        $arquivo = Get-CaminhoLocal $item.FullName
                        $bytes = [IO.FileInfo]::new($arquivo).Length
                        [IO.File]::Delete($arquivo)
                        $resultado.ArquivosRemovidos++
                        $resultado.BytesLogicosRemovidos += $bytes
                    } catch {
                        $resultado.ItensPendentes++
                    }
                }
            }
        } catch {
            $resultado.ItensPendentes++
        }
    }
    return [pscustomobject]$resultado
}

$projetoLocal = Get-CaminhoLocal $Projeto
$wrapper = Get-CaminhoLocal (Join-Path $projetoLocal 'gradlew.bat')
$init = Get-CaminhoLocal (Join-Path $PSScriptRoot 'Saidas-Isoladas.gradle')
if (-not (Test-Path -LiteralPath $wrapper -PathType Leaf) -or -not (Test-Path -LiteralPath $init -PathType Leaf)) {
    throw 'O projeto precisa de gradlew.bat e o executor precisa de Saidas-Isoladas.gradle.'
}
foreach ($argGradle in $ArgumentosGradle) {
    if ($argGradle -cmatch '^(--project-dir|--project-cache-dir|--settings-file|--build-file|--daemon|--configuration-cache|--gradle-user-home|-Dgradle\.user\.home|-Djava\.io\.tmpdir)(=|$)|^-[pcbg]') {
        throw "Opção incompatível com o isolamento ou a reserva desta execução: $argGradle"
    }
}
$pastaExecucoes = Get-CaminhoLocal (Join-Path $Dados 'Testes-Gradle')
$execucao = Join-Path $pastaExecucoes ([guid]::NewGuid().ToString('N'))
$builds = Join-Path $execucao 'builds'
$cache = Join-Path $execucao 'cache-projeto'
$evidencias = Join-Path $execucao 'evidencias'
foreach ($nome in $EvidenciasObrigatorias) {
    [void](Get-CaminhoDeEvidencia $evidencias $nome)
}
$gradleUser = if ($env:GRADLE_USER_HOME) { $env:GRADLE_USER_HOME } else { Join-Path $env:USERPROFILE '.gradle' }
if (-not [IO.Path]::IsPathRooted($gradleUser)) {
    $gradleUser = Join-Path $projetoLocal $gradleUser
}
$volumes = Get-VolumeDasSaidas @($execucao, $projetoLocal, $gradleUser, $env:TEMP)
$reserva = Enter-ReservaDeEspaco $volumes $MargemGiB $PicoGiB
try {
    foreach ($path in $builds, $cache, $evidencias) {
        [void][IO.Directory]::CreateDirectory($path)
    }

    $registro = Join-Path $execucao 'Execucao.json'
    $log = Join-Path $execucao 'Gradle.log'
    $resultado = [ordered]@{
        Inicio = (Get-Date).ToString('o')
        Fim = $null
        Projeto = $projetoLocal
        Pasta = $execucao
        Gradle = $null
        PreVoo = $reserva.Volumes
        Evidencias = @()
        Limpeza = $null
    }
    Save-Registro $registro $resultado
    $buildAnterior = $env:BRENO_ANDROID_SAIDAS_GRADLE
    $evidenciaAnterior = $env:BRENO_ANDROID_EVIDENCIAS
    $escritor = $null
    $falhaNoLog = $true
    $localAlterado = $false
    try {
        $env:BRENO_ANDROID_SAIDAS_GRADLE = $builds
        $env:BRENO_ANDROID_EVIDENCIAS = $evidencias
        Push-Location -LiteralPath $projetoLocal
        $localAlterado = $true
        $escritor = [IO.StreamWriter]::new($log, $false, [Text.UTF8Encoding]::new($false))
        $escritor.AutoFlush = $true
        $falhaNoLog = $false
        $ErrorActionPreference = 'Continue'
        if (Test-Path Variable:PSNativeCommandUseErrorActionPreference) {
            $PSNativeCommandUseErrorActionPreference = $false
        }
        & $wrapper '--no-daemon' '--no-configuration-cache' '--project-cache-dir' $cache '--init-script' $init @ArgumentosGradle 2>&1 |
            ForEach-Object {
                $linha = $_.ToString()
                if (-not $falhaNoLog) {
                    try { $escritor.WriteLine($linha) } catch { $falhaNoLog = $true }
                }
                Write-Output $linha
            }
        $resultado.Gradle = $LASTEXITCODE
    } catch {
        $resultado.Gradle = 1
        $falhaNoLog = $true
        Write-Warning "A execução do Gradle foi interrompida: $($_.Exception.Message)"
    } finally {
        $ErrorActionPreference = 'Stop'
        if ($null -ne $escritor) {
            try { $escritor.Dispose() } catch { $falhaNoLog = $true }
        }
        if ($localAlterado) { Pop-Location }
        $env:BRENO_ANDROID_SAIDAS_GRADLE = $buildAnterior
        $env:BRENO_ANDROID_EVIDENCIAS = $evidenciaAnterior

        try {
            if ($falhaNoLog -or $null -eq $resultado.Gradle) {
                throw 'O término da execução e a integridade do log não foram confirmados.'
            }
            $resultado.Evidencias = @(
                Read-Evidencia $log 'Gradle.log' -PermitirVazio
                foreach ($nome in $EvidenciasObrigatorias) {
                    Read-Evidencia (Get-CaminhoDeEvidencia $evidencias $nome) (Join-Path 'evidencias' $nome)
                }
            )
            # Uma falha ao gravar o comprovante também impede o descarte.
            Save-Registro $registro $resultado
            $unidade = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($execucao))
            $antes = $unidade.AvailableFreeSpace
            $resultado.Limpeza = Remove-IntermediariosGradle $execucao
            $resultado.Limpeza | Add-Member -NotePropertyName VariacaoLivreBytes -NotePropertyValue ($unidade.AvailableFreeSpace - $antes)
        } catch {
            $resultado.Limpeza = [pscustomobject]@{ ItensPendentes = 1; Falha = $_.Exception.Message }
        }
        $resultado.Fim = (Get-Date).ToString('o')
        Save-Registro $registro $resultado
        Write-Host "Registro da execução: $registro"
        if ($resultado.Limpeza.ItensPendentes) { Write-Warning 'A limpeza ficou pendente. Confira o registro.' }
    }

    if ($null -eq $resultado.Gradle) { exit 1 }
    if ($resultado.Gradle -ne 0) { exit $resultado.Gradle }
    if ($resultado.Limpeza.ItensPendentes) { exit 2 }
    exit 0
} finally {
    Exit-ReservaDeEspaco $reserva.Travas
}
