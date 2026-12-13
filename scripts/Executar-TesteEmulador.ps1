#requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Atlas', 'Talos', 'WatchReserve-Companion', 'Android36', 'Android37')]
    [string]$Bancada,
    [Parameter(Mandatory)][string]$Executavel,
    [string[]]$Argumentos = @(),
    [string]$Projeto = (Get-Location).ProviderPath,
    [ValidateRange(5554, 5682)][int]$Porta = 5574,
    [switch]$PrepararInterface,
    [string[]]$EvidenciasObrigatorias = @(),
    [switch]$SomenteLogs,
    [string]$Dados = (Join-Path $env:LOCALAPPDATA 'Gerenciador-Espaco-SSD'),
    [ValidateRange(1, 2048)][int]$MargemGiB = 30,
    [ValidateRange(8, 2048)][int]$PicoGiB = 8,
    [string]$Sdk,
    [string]$JavaHome,
    [string]$Python,
    [string[]]$EvidenciasDeSucesso = @(),
    [string[]]$EvidenciasDeFalha = @()
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Compartilhado.ps1')
if ($Porta % 2 -ne 0) { throw 'Use uma porta par para o emulador.' }
if (-not $SomenteLogs -and -not $EvidenciasObrigatorias.Count -and -not $EvidenciasDeSucesso.Count) {
    throw 'Declare os APKs e relatórios esperados com -EvidenciasObrigatorias, indique as saídas exclusivas com -EvidenciasDeSucesso ou use -SomenteLogs.'
}

$arquivoConfig = Join-Path $PSScriptRoot 'config.local.psd1'
$config = if (Test-Path -LiteralPath $arquivoConfig -PathType Leaf) {
    Import-PowerShellDataFile -LiteralPath (Get-CaminhoLocal $arquivoConfig)
} else { @{} }
if (-not $Sdk) { $Sdk = $config.Sdk }
if (-not $Sdk) { $Sdk = if ($env:ANDROID_HOME) { $env:ANDROID_HOME } else { $env:ANDROID_SDK_ROOT } }
if (-not $JavaHome) { $JavaHome = $config.JavaHome }
if (-not $JavaHome) { $JavaHome = $env:JAVA_HOME }
if (-not $Python) { $Python = $config.Python }
if (-not $Python) { $Python = 'python.exe' }
if (-not $Sdk -or -not $JavaHome) { throw 'Informe os caminhos do SDK Android e do JDK 17.' }

$sdkLocal = Get-CaminhoLocal $Sdk
$javaLocal = Get-CaminhoLocal $JavaHome
$pythonLocal = (Get-Command -Name $Python -CommandType Application | Select-Object -First 1).Source
if ($pythonLocal -like '*\Microsoft\WindowsApps\*') { throw 'Informe um Python local 3.11 ou mais recente.' }
$projetoLocal = Get-CaminhoLocal $Projeto
if (-not (Test-Path -LiteralPath $projetoLocal -PathType Container)) { throw 'Pasta de projeto ausente.' }
$runtime = Join-Path $PSScriptRoot 'Runtime-Emulador\executor_avd.py'
$imagem = 'system-images;android-36;default;x86_64'
$perfil = 'pixel_6'
$video = 'swiftshader_indirect'
$memoria = 2048
if ($Bancada -in 'WatchReserve-Companion', 'Android37') {
    $imagem = 'system-images;android-37.0;google_apis;x86_64'
    $perfil = 'pixel_7'
    $video = 'software'
    $memoria = 1536
}

$pacote = Join-Path $sdkLocal ($imagem.Replace(';', '\'))
$propriedades = Join-Path $pacote 'source.properties'
foreach ($arquivo in @($runtime, (Join-Path $javaLocal 'bin\java.exe'), $propriedades,
        (Join-Path $sdkLocal 'platform-tools\adb.exe'), (Join-Path $sdkLocal 'emulator\emulator.exe'))) {
    if (-not (Test-Path -LiteralPath $arquivo -PathType Leaf)) { throw "Dependência local ausente: $arquivo" }
}
$revisoes = @(Select-String -LiteralPath $propriedades -Pattern '^Pkg\.Revision\s*=\s*(\S+)\s*$')
if ($revisoes.Count -ne 1) { throw 'A revisão instalada da imagem não pôde ser confirmada.' }
$revisao = $revisoes[0].Matches[0].Groups[1].Value
$avds = Get-CaminhoLocal (Join-Path $Dados 'Avds-Descartaveis')
$identificador = (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0, 12)
$evidencias = Get-CaminhoLocal (Join-Path (Join-Path (Join-Path $Dados 'Testes-Emulador') $Bancada) $identificador)
foreach ($nome in ($EvidenciasObrigatorias + $EvidenciasDeSucesso + $EvidenciasDeFalha)) {
    [void](Get-CaminhoDeEvidencia (Join-Path $evidencias 'artefatos') $nome)
}
$volumes = Get-VolumeDasSaidas @($avds, $evidencias, $projetoLocal, $sdkLocal, $env:ANDROID_USER_HOME, $env:TEMP)
$reserva = Enter-ReservaDeEspaco $volumes $MargemGiB $PicoGiB
try {
    Push-Location -LiteralPath $projetoLocal
    try {
        $programa = Get-Command -Name $Executavel -CommandType Application | Select-Object -First 1
        if ([IO.Path]::GetExtension($programa.Source) -ine '.exe') {
            throw 'Passe um executável .exe. Para um .ps1, chame powershell.exe ou pwsh.exe com -File.'
        }
        [void][IO.Directory]::CreateDirectory($evidencias)
        $job = Join-Path $evidencias 'comando.json'
        Save-Registro $job @{
            profile = $Bancada
            port = $Porta
            sdk = $sdkLocal
            javaHome = $javaLocal
            image = $imagem
            imageRevision = $revisao
            device = $perfil
            gpu = $video
            memoryMiB = $memoria
            prepareInterface = [bool]$PrepararInterface
            avdBase = $avds
            evidence = $evidencias
            requiredEvidence = @($EvidenciasObrigatorias)
            successEvidence = @($EvidenciasDeSucesso)
            failureEvidence = @($EvidenciasDeFalha)
            marginBytes = $MargemGiB * 1GB
            requiredBytes = ($MargemGiB + $PicoGiB) * 1GB
            command = @($programa.Source) + $Argumentos
        }
        Save-Registro (Join-Path $evidencias 'pre-voo.json') $reserva.Volumes

        Write-Host "Evidências em $evidencias"
        $ErrorActionPreference = 'Continue'
        if (Test-Path Variable:PSNativeCommandUseErrorActionPreference) {
            $PSNativeCommandUseErrorActionPreference = $false
        }
        & $pythonLocal -B $runtime $job
        $codigo = $LASTEXITCODE
        $ErrorActionPreference = 'Stop'

        $teste = $null
        $testeArquivo = Join-Path $evidencias 'session-result.json'
        if (Test-Path -LiteralPath $testeArquivo -PathType Leaf) {
            $teste = Get-Content -LiteralPath $testeArquivo -Raw -Encoding UTF8 | ConvertFrom-Json
        }
        $limpeza = $null
        $limpezaArquivo = Join-Path $evidencias 'avd-cleanup.json'
        if (Test-Path -LiteralPath $limpezaArquivo -PathType Leaf) {
            $limpeza = Get-Content -LiteralPath $limpezaArquivo -Raw -Encoding UTF8 | ConvertFrom-Json
        }
        Save-Registro (Join-Path $evidencias 'Execucao.json') @{
            Bancada = $Bancada; CodigoSaida = $codigo; Teste = $teste; Limpeza = $limpeza
        }
        if (-not $limpeza -or $limpeza.status -ne 'removed') {
            Write-Warning "Confira a limpeza no registro em $evidencias."
            if ($codigo -eq 0) { exit 2 }
        }
        exit $codigo
    } finally { Pop-Location }
} finally {
    Exit-ReservaDeEspaco $reserva.Travas
}
