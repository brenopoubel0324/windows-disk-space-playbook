#requires -Version 5.1
$ErrorActionPreference = 'Stop'
$scripts = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts'
. (Join-Path $scripts 'Compartilhado.ps1')
$identificador = 'ssd-fixture-' + [guid]::NewGuid().ToString('N')
$raiz = Get-CaminhoLocal (Join-Path ([IO.Path]::GetTempPath()) $identificador)
$base = Get-CaminhoLocal (Join-Path $env:USERPROFILE '.codex\worktrees')
$temp = Join-Path $base $identificador
$destino = Join-Path $temp 'repo'
if ((Test-Path -LiteralPath $raiz) -or (Test-Path -LiteralPath $temp)) { throw 'Colisão no teste.' }
try {
    [void][IO.Directory]::CreateDirectory((Join-Path $raiz 'artifacts\versao'))
    [void][IO.Directory]::CreateDirectory((Join-Path $raiz 'test-fixtures\upgrade'))
    & git.exe init -q $raiz
    if ($LASTEXITCODE) { throw 'git init' }
    foreach ($nome in 'codigo.txt', 'artifacts\antigo.apk', 'artifacts\versao\outro.apk',
            'artifacts\versao\relatorio.txt', 'teste.apk', 'test-fixtures\upgrade\base.APK', 'test-fixtures\upgrade\readme.txt') {
        [IO.File]::WriteAllText((Join-Path $raiz $nome), 'fixture')
    }
    & git.exe -C $raiz add -f -- .
    & git.exe -C $raiz -c user.name=Teste -c user.email=teste@example.invalid -c commit.gpgSign=false commit -qm 'test: preparar dados sintéticos'
    if ($LASTEXITCODE) { throw 'git commit' }
    [IO.File]::WriteAllText((Join-Path $raiz 'codigo.txt'), 'local')
    $nova = Join-Path $scripts 'Nova-Bancada.ps1'
    $r = & $nova -Projeto $raiz -Destino $destino -Branch "codex/$identificador"
    if ($r.ApksOmitidos -ne 2) { throw 'Contagem de APKs incorreta.' }
    foreach ($nome in 'artifacts\antigo.apk', 'artifacts\versao\outro.apk') {
        if ((Test-Path -LiteralPath (Join-Path $destino $nome)) -or
            ![IO.File]::Exists((Join-Path $raiz $nome))) { throw "APK incorreto em $nome" }
    }
    foreach ($nome in 'codigo.txt','artifacts\versao\relatorio.txt','teste.apk') {
        if (![IO.File]::Exists((Join-Path $destino $nome))) { throw "Ausente $nome" }
    }
    if ([IO.File]::ReadAllText((Join-Path $raiz 'codigo.txt')) -ne 'local') { throw 'Perda de mudança.' }
    $leve = Join-Path $temp 'leve'
    $r2 = & $nova -Projeto $raiz -Destino $leve -SemApksDeTeste
    if ($r2.ApksOmitidos -ne 3 -or
        !(Test-Path -LiteralPath "$destino\test-fixtures\upgrade\base.APK") -or
        (Test-Path -LiteralPath "$leve\test-fixtures\upgrade\base.APK") -or
        !(Test-Path -LiteralPath "$leve\test-fixtures\upgrade\readme.txt") -or
        !(Test-Path -LiteralPath "$leve\teste.apk")) { throw 'Seleção de APKs de teste incorreta.' }
    $recusou = $false
    try { & $nova -Projeto $raiz -Destino $destino } catch { $recusou = $_.Exception.Message -like '*destino novo*' }
    if (!$recusou) { throw 'Destino existente aceito.' }
    'Bancada seletiva, revisão, relatório, APK externo, destino existente e origem preservada verificados.'
} finally {
    foreach ($pasta in $temp,$raiz) {
        if (!(Test-Path -LiteralPath $pasta)) { continue }
        $resolvido = Get-CaminhoLocal $pasta
        if ([IO.Path]::GetFileName($resolvido) -ne $identificador -or
            [IO.Path]::GetDirectoryName($resolvido) -notin $base,([IO.Path]::GetTempPath().TrimEnd('\'))) {
            throw 'Raiz de teste inesperada.'
        }
        Remove-Item -LiteralPath $resolvido -Recurse -Force
    }
}
