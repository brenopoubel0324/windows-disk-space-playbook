#requires -Version 5.1
[CmdletBinding(DefaultParameterSetName='Executar')]
param(
    [Parameter(Mandatory,ParameterSetName='Retomar')][switch]$RetomarGradle,
    [Parameter(Mandatory,ParameterSetName='Registrar')][ValidatePattern('^[a-f0-9]{32}$')][string]$RodadaRevisada,
    [Parameter(Mandatory,ParameterSetName='Registrar')][ValidatePattern('^[a-f0-9]{64}$')][string]$Sha256Registro,
    [Parameter(Mandatory,ParameterSetName='Executar')][string]$Projeto,
    [Parameter(Mandatory,ParameterSetName='Executar')][ValidateNotNullOrEmpty()][string[]]$ArgumentosGradle,
    [string[]]$EvidenciasObrigatorias = @(),
    [string]$Dados = (Join-Path $env:LOCALAPPDATA 'Gerenciador-Espaco-SSD'),
    [ValidateRange(1, 2048)][int]$MargemGiB = 30,
    [ValidateRange(1, 2048)][int]$PicoGiB = 8
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Compartilhado.ps1')

function Get-CacheRobolectric([string]$RaizProjeto) {
    $politica = Get-PoliticaDaBancada
    if ($politica.CacheRobolectric -isnot [bool] -or !$politica.CacheRobolectric) { return }
    $manifesto = Get-CaminhoLocal (Join-Path $RaizProjeto 'tools\robolectric-runtimes.json')
    if (![IO.File]::Exists($manifesto)) { return }
    $pasta = Get-CaminhoLocal (Join-Path $PSScriptRoot 'Robolectric')
    $lock = [IO.File]::ReadAllText($manifesto) | ConvertFrom-Json -ErrorAction Stop
    if ($lock -isnot [pscustomobject] -or !@($lock.PSObject.Properties).Count) {
        throw 'Manifesto Robolectric vazio ou inválido.'
    }
    foreach ($api in $lock.PSObject.Properties) {
        $v = $api.Value.version
        $hash = $api.Value.sha512
        if ($api.Name -notmatch '^[0-9]+$' -or $v -isnot [string] -or $v -cnotmatch '^[0-9.]+-robolectric-[0-9]+-i[0-9]+$' -or
            $hash -isnot [string] -or $hash -notmatch '^[0-9a-f]{128}$') { throw 'Entrada Robolectric inválida.' }
        $jar = Get-CaminhoLocal (Join-Path $pasta "android-all-instrumented-$v.jar")
        if (![IO.File]::Exists($jar) -or (Get-FileHash -LiteralPath $jar -Algorithm SHA512 -ErrorAction Stop).Hash -ne $hash) {
            throw "Cache Robolectric ausente ou divergente para API $($api.Name). Confira o manifesto e prepare os JARs antes do teste."
        }
    }
    return $pasta
}

function Test-IntermediarioGradle([string]$Relativo) {
    # Só as saídas específicas de compilação abaixo, dentro de uma rodada própria.
    if ($Relativo -match '^builds\\[^\\]+\\(?:intermediates|generated)\\.+\.(?:class|dex|o|obj)$') {
        return $true
    }
    if ($Relativo -match '^builds\\[^\\]+\\intermediates\\(?:compile|runtime)_app_classes_jar\\[\w-]+\\bundle[\w-]+ClassesTo(?:Compile|Runtime)Jar\\classes\.jar$') {
        return $true
    }
    # Caches e recursos restritos às tarefas da rodada. Preserve símbolos e saídas finais.
    if ($Relativo -match '^builds\\[^\\]+\\kotlin\\compile[\w-]+Kotlin\\(?:classpath-snapshot\\shrunk-classpath-snapshot\.bin|cacheable\\caches-jvm\\(?:lookups|inputs|jvm\\kotlin)\\[\w.-]+\.tab(?:_i|\.keystream)?)$') {
        return $true
    }
    if ($Relativo -match '^builds\\[^\\]+\\intermediates\\(?:incremental\\[\w-]+\\(?:merge|package)[\w-]+Resources\\merger\.xml|merged_res\\[\w-]+\\merge[\w-]+Resources\\[\w.-]+\.flat|linked_resources_binary_format\\[\w-]+\\process[\w-]+Resources\\linked-resources-binary-format(?:-[\w-]+)?\.ap_)$') {
        return $true
    }
    return $Relativo -match '^cache-projeto\\(?:buildOutputCleanup|\d+(?:\.\d+)+(?:-[\w.-]+)?\\(?:checksums|executionHistory|fileChanges|fileHashes))\\[^\\]+\.(?:bin|properties)$'
}

function Test-CopiaNativa([string]$Relativo, [string]$Raiz) {
    if ($Relativo -notmatch '^(builds\\[^\\]+\\intermediates)\\merged_native_libs\\([\w-]+)\\merge[\w-]+NativeLibs\\out\\lib\\([\w-]+\\lib[\w.-]+\.so)$') {
        return $false
    }
    $origem = Get-CaminhoLocal (Join-Path $Raiz ($Matches[1] + '\cxx\' + $Matches[2]))
    $sufixo = 'obj\' + $Matches[3]
    if (-not [IO.Directory]::Exists($origem)) { return $false }
    $copia = Get-CaminhoLocal (Join-Path $Raiz $Relativo)
    foreach ($pasta in [IO.Directory]::EnumerateDirectories($origem)) {
        if ([IO.Path]::GetFileName($pasta) -notmatch '^[a-z0-9]+$') { continue }
        $fonte = Get-CaminhoLocal (Join-Path $pasta $sufixo)
        if ([IO.File]::Exists($fonte) -and
            [IO.FileInfo]::new($fonte).Length -eq [IO.FileInfo]::new($copia).Length -and
            (Read-Evidencia $fonte 'origem').Sha256 -eq
            (Read-Evidencia $copia 'copia').Sha256) {
            return $true
        }
    }
    return $false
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

function Remove-IntermediariosGradle([string]$Execucao, [datetime]$FimUtc = [datetime]::MaxValue) {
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
                    (Test-CopiaNativa ($item.FullName.Substring($prefixo.Length)) $Execucao) -or
                    (Test-RecursoRobolectric ($item.FullName.Substring($prefixo.Length)) $Execucao)) {
                    try {
                        $arquivo = Get-CaminhoLocal $item.FullName
                        if ($FimUtc -ne [datetime]::MaxValue) {
                            $atual = [IO.FileInfo]::new($arquivo)
                            if ($atual.LastWriteTimeUtc -gt $FimUtc -or $atual.CreationTimeUtc -gt $FimUtc) {
                                throw 'Arquivo posterior ao encerramento.'
                            }
                            $teste = [IO.File]::Open($arquivo, 'Open', 'Read', 'None')
                            $teste.Dispose()
                        }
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

function Save-PedidoGradle([string]$Base, [string]$Id, [string]$Hash) {
    $fila = Get-CaminhoLocal (Join-Path $Base 'Retomadas-Gradle')
    [void][IO.Directory]::CreateDirectory($fila)
    $pedido = Get-CaminhoLocal (Join-Path $fila "$Id.json")
    foreach ($nome in $pedido,"$pedido.concluido","$pedido.invalido") {
        if (Test-Path -LiteralPath $nome) { throw 'Pedido já existente. Confira o resultado.' }
    }
    Save-Registro $pedido @{ Sha256 = $Hash }
}

if ($PSCmdlet.ParameterSetName -eq 'Registrar') {
    # A revisão individual só cria um pedido. A retomada confere tudo novamente.
    $reserva = Enter-ReservaDeEspaco (Get-VolumeDasSaidas @($Dados)) 0 0
    try {
        $registro = Get-CaminhoLocal (Join-Path $Dados "Testes-Gradle\$RodadaRevisada\Execucao.json")
        if ((Read-Evidencia $registro 'Execucao.json').Sha256 -ne $Sha256Registro) { throw 'Registro divergente.' }
        Save-PedidoGradle $Dados $RodadaRevisada $Sha256Registro
    } finally { Exit-ReservaDeEspaco $reserva.Travas }
    return
}
if ($PSCmdlet.ParameterSetName -eq 'Retomar') {
    if (!$RetomarGradle) { throw 'Retomada não solicitada.' }
    & (Join-Path $PSScriptRoot 'Retomar-Gradle.ps1') -Dados $Dados
    return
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
    $runtimeAnterior = $env:TALOS_ROBOLECTRIC_RUNTIME_DIR
    $runtime = $null
    if (!$runtimeAnterior) { $runtime = Get-CacheRobolectric $projetoLocal }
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
        CacheRobolectricVerificado = [bool]$runtime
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
        if ($runtime) { $env:TALOS_ROBOLECTRIC_RUNTIME_DIR = $runtime }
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
        if ($runtime) { $env:TALOS_ROBOLECTRIC_RUNTIME_DIR = $runtimeAnterior }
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
        # Só enfileirar após confirmar todas as evidências e o registro final.
        if ($resultado.Limpeza.ItensPendentes -and !$resultado.Limpeza.Falha) {
            try {
                Save-PedidoGradle $Dados (Split-Path $execucao -Leaf) (Read-Evidencia $registro 'Execucao.json').Sha256
            } catch { Write-Warning 'Não foi possível registrar a retomada. Preserve a rodada.' }
        }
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
