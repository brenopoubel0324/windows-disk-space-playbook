#requires -Version 5.1
$ErrorActionPreference = 'Stop'
$scripts = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts'
. (Join-Path $scripts 'Compartilhado.ps1')
$base = (Get-CaminhoLocal ([IO.Path]::GetTempPath())).TrimEnd('\')
$raiz = Join-Path $base ('ssd-persistente-' + [guid]::NewGuid().ToString('N'))
$dados = Join-Path $raiz 'Gerenciador-Espaco-SSD'
$utf8 = [Text.UTF8Encoding]::new($true)
try {
    [void][IO.Directory]::CreateDirectory($dados)
    foreach ($nome in 'Executar-TestePersistente.ps1','Compartilhado.ps1') {
        Copy-Item -LiteralPath (Join-Path $scripts $nome) -Destination $raiz
    }
    # O teste não acessa a instalação real nem depende dos processos do usuário.
    $src = [IO.File]::ReadAllText((Join-Path $scripts 'Gerenciar-Espaco-SSD.ps1'))
    $src = $src.Replace('$local = [Environment]::GetFolderPath(''LocalApplicationData'')','$local = $PSScriptRoot')
    if (!$src.Contains('$local = $PSScriptRoot')) { throw 'Isolamento indisponível.' }
    $src = $src.Replace('function Test-EmuladorAtivo {','function Test-EmuladorAtivo { return $false }' + [Environment]::NewLine + 'function Ignorar-Processos {')
    [IO.File]::WriteAllText((Join-Path $raiz 'Gerenciar-Espaco-SSD.ps1'),$src,$utf8)
    [IO.File]::WriteAllText((Join-Path $dados 'monitor.local.psd1'),"@{ Laboratorios = @('Lab') }",$utf8)
    $teste = Join-Path $raiz 'rodada.ps1'
    $fixture = @'
$avd = $env:ANDROID_LAB_AVD_PATH
$nome = [IO.Path]::GetFileNameWithoutExtension($avd)
[IO.File]::WriteAllLines((Join-Path $avd 'emu-launch-params.txt'),
    [string[]]@('tmp','emulator.exe','5','emulator.exe','-avd',$nome,'-read-only','-no-snapshot'))
$ram = Join-Path $avd 'snapshots\default_boot\ram.img'
if (!(Test-Path -LiteralPath $ram)) { [IO.File]::WriteAllText($ram,'temporario') }
[IO.File]::WriteAllText((Join-Path $env:ANDROID_LAB_EVIDENCE 'teste.apk'),'apk')
if ($nome -ne 'incompleto') { [IO.File]::WriteAllText((Join-Path $env:ANDROID_LAB_EVIDENCE 'relatorio.xml'),'<ok/>') }
if ($nome -eq 'falha') { exit 17 }
exit 0
'@
    [IO.File]::WriteAllText($teste,$fixture,$utf8)
    $executor = Join-Path $raiz 'Executar-TestePersistente.ps1'
    foreach ($caso in 'sucesso','falha','preexistente','incompleto') {
        $avd = Join-Path $raiz "Lab\sub\$caso.avd"
        $boot = Join-Path $avd 'snapshots\default_boot'
        [void][IO.Directory]::CreateDirectory($boot)
        foreach ($f in 'config.ini','multiinstance.lock','userdata.img') { [IO.File]::WriteAllText((Join-Path $avd $f),'preservar') }
        $ram = Join-Path $boot 'ram.img'
        if ($caso -eq 'preexistente') { [IO.File]::WriteAllText($ram,'anterior') }
        & $executor -Avd $avd -Roteiro $teste -EvidenciasObrigatorias @('teste.apk','relatorio.xml') -MargemGiB 1 -PicoGiB 1
        $rc = $LASTEXITCODE
        $esperado = switch ($caso) { 'falha' { 17 } 'incompleto' { 2 } default { 0 } }
        $r = Get-ChildItem -LiteralPath $dados -Recurse -Filter Execucao.json |
            ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw -Encoding UTF8 | ConvertFrom-Json } |
            Where-Object Avd -eq $avd
        if ($rc -ne $esperado -or !$r -or ($caso -ne 'incompleto' -and $r.Evidencias.Count -ne 4) -or
            [IO.File]::Exists($ram) -ne ($caso -in 'preexistente','incompleto') -or
            [IO.File]::ReadAllText((Join-Path $avd 'userdata.img')) -ne 'preservar') {
            throw "Resultado inesperado em $caso ($rc). $($r | ConvertTo-Json -Compress -Depth 3)"
        }
    }
    if (@(Get-ChildItem -LiteralPath $dados -Filter 'pendente-*.txt').Count -ne 1) { throw 'Proteção de pendência.' }
    'Bancada persistente sintética validada em quatro cenários.'
} finally {
    $resolvido = Get-CaminhoLocal $raiz
    if ([IO.Path]::GetDirectoryName($resolvido) -eq $base -and
        [IO.Path]::GetFileName($resolvido) -match '^ssd-persistente-[0-9a-f]{32}$') {
        Remove-Item -LiteralPath $resolvido -Force -Recurse
    }
}
