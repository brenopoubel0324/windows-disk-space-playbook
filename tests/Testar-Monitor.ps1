#requires -Version 5.1
$ErrorActionPreference = 'Stop'
$scripts = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts'
. (Join-Path $scripts 'Compartilhado.ps1')
function Confirmar([bool]$Ok,[string]$Motivo) { if (!$Ok) { throw $Motivo } }

# Carregue só as funções do monitor, sem executar nenhuma ação na instalação real.
$erros = $null
$ast = [Management.Automation.Language.Parser]::ParseFile(
    (Join-Path $scripts 'Gerenciar-Espaco-SSD.ps1'), [ref]$null, [ref]$erros)
if ($erros.Count) { throw $erros[0] }
foreach ($fn in $ast.FindAll({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst]}, $false)) {
    . ([scriptblock]::Create($fn.Extent.Text))
}
$base = (Get-CaminhoLocal ([IO.Path]::GetTempPath())).TrimEnd('\')
$local = Join-Path $base ('ssd-monitor-' + [guid]::NewGuid().ToString('N'))
$pastaInstalacao = $local
$atributosIgnorados = [IO.FileAttributes]::ReparsePoint -bor [IO.FileAttributes]::Offline
$volume = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($local))
$labNames = @('Lab')
$script:falhasBusca = @()
$avd = Join-Path $local 'Lab\licenca\avd\com_estado.avd'
$boot = Join-Path $avd 'snapshots\default_boot'
$ram = Join-Path $boot 'ram.img'
$trava = Join-Path $avd 'multiinstance.lock'
$dados = Join-Path $avd 'userdata-qemu.img.qcow2'
$arquivo = Join-Path $avd 'emu-launch-params.txt'
$agora = [datetime]::UtcNow
$antes = $agora.AddHours(-1)
try {
    [void][IO.Directory]::CreateDirectory($boot)
    foreach ($f in $ram,$trava,$dados,(Join-Path $avd 'config.ini')) { [IO.File]::WriteAllText($f,'teste') }
    $inicio = @('pasta','emulator.exe','5','emulator.exe','-avd','com_estado')
    $par = $inicio + @('-no-snapshot-load','-no-snapshot-save')
    [IO.File]::WriteAllLines($arquivo,[string[]]$par)
    $lista = @(Find-Avd)
    Confirmar ($lista.Count -eq 1 -and $lista[0].Pasta.FullName -eq $avd) 'AVD aninhado ausente.'
    Confirmar (@(Find-RamQuickBoot $antes $lista).Count -eq 0) 'RAM recente.'
    [IO.File]::SetLastWriteTimeUtc($ram,$agora.AddHours(-2))
    foreach ($opcao in '-no-snapshot-load','-no-snapshot-save','-no-snapshot-x','-snapshot') {
        [IO.File]::WriteAllLines($arquivo,[string[]]($inicio + @('-read-only',$opcao)))
        Confirmar (@(Find-RamQuickBoot $antes $lista).Count -eq 0) "Aceitou $opcao"
    }
    Confirmar (!(Test-SemSnapshot $par 'outro')) 'Nome divergente.'
    Confirmar (Test-SemSnapshot ($inicio + @('-no-snapshot','-read-only')) 'com_estado') 'Opção simples.'
    [IO.File]::WriteAllLines($arquivo,[string[]]$par)
    $extra = Join-Path $boot 'snapshot.pb'
    [IO.File]::WriteAllText($extra,'estado')
    Confirmar (@(Find-RamQuickBoot $antes $lista).Count -eq 0) 'Há um snapshot real.'
    [IO.File]::Delete($extra)
    $marcador = Get-PendenciaAvd $avd
    [IO.File]::WriteAllText($marcador,'pendente')
    Confirmar (@(Find-RamQuickBoot $antes $lista).Count -eq 0) 'Rodada sem evidência.'
    [IO.File]::Delete($marcador)
    $candidatos = @(Find-RamQuickBoot $antes $lista)
    Confirmar ($candidatos.Count -eq 1) 'Dupla válida ignorada.'
    $alvo = $candidatos[0]
    function Test-EmuladorAtivo { return 'emulador de teste' }
    $null = Remove-RamQuickBoot $alvo $antes
    Confirmar ([IO.File]::Exists($ram)) 'Emulador aberto.'
    function Test-EmuladorAtivo { return $null }
    $h = [IO.File]::Open($trava,'Open','ReadWrite','None')
    try {
        $null = Remove-RamQuickBoot $alvo $antes
        Confirmar ([IO.File]::Exists($ram)) 'Trava ocupada.'
    } finally { $h.Dispose() }
    [IO.File]::AppendAllText($ram,'alterado')
    $null = Remove-RamQuickBoot $alvo $antes
    Confirmar ([IO.File]::Exists($ram)) 'RAM alterada.'
    [IO.File]::SetLastWriteTimeUtc($ram,$agora.AddHours(-2))
    $novo = @(Find-RamQuickBoot $antes $lista)
    $null = Remove-RamQuickBoot $novo[0] $antes
    Confirmar (![IO.File]::Exists($ram) -and [IO.File]::Exists($dados)) 'Descarte incorreto.'
    $teste = [ordered]@{ Rodada = $avd }
    $vazia = [IO.Directory]::CreateDirectory((Join-Path $local 'vazia'))
    $total = Measure-SSDTrackArea $vazia.FullName
    Confirmar ($null -ne $total -and $total -eq 0 -and !$script:falhaArea) 'Pasta vazia não é leitura parcial.'
    $interrompido = Measure-SSDTrackArea $avd 0
    Confirmar ($null -eq $interrompido -and $script:falhaArea -like 'Tempo esgotado*') 'Tempo esgotado não deve produzir um total.'
    $inicial = Get-SSDTrackState $null $agora 50GB 0 $teste
    Confirmar ($inicial.MedicaoAreas.Areas[0].BytesLogicos -gt 0 -and
        $null -ne $inicial.MedicaoAreas.Areas[0].DuracaoMs) 'Leitura retomada sem total ou duração.'
    $apos = Get-SSDTrackState $inicial $agora.AddMinutes(5) 53GB 0 $teste -Atualizar
    Confirmar ($apos.MedicaoAreas.LivreBytes -eq 53GB) 'Base anterior ao descarte.'
    $queda = Get-SSDTrackState $apos $agora.AddMinutes(10) 50GB 3GB $teste
    Confirmar ($queda.UltimaQuedaPorArea.QuedaLivreGiB -eq 3) 'Queda mascarada pela limpeza.'
    $ref = $inicial.MedicaoAreas.Areas[0].BytesLogicos
    $teste.Rodada = Join-Path $local 'nao-existe'
    $parcial = Get-SSDTrackState $inicial $agora.AddMinutes(16) 47GB 3GB $teste
    $item = $parcial.MedicaoAreas.Areas[0]
    Confirmar ($null -eq $item.BytesLogicos -and $item.Motivo -and $item.UltimoValido -eq $ref -and
        $parcial.UltimaQuedaPorArea.AreasSemComparacao -contains 'Rodada') 'Medição parcial.'
    # Simular uma parte concluída sem depender da velocidade do disco do runner.
    $raizLote = [IO.Directory]::CreateDirectory((Join-Path $local 'lote'))
    $sub = $raizLote.CreateSubdirectory('parte')
    [IO.File]::WriteAllBytes((Join-Path $sub.FullName 'entrada'), [byte[]]@(1,2,3))
    [IO.File]::WriteAllBytes((Join-Path $raizLote.FullName 'outra'), [byte[]]@(4,5))
    $sub.Refresh()
    $id = "$($sub.FullName)|$($sub.CreationTimeUtc.Ticks)|$($sub.LastWriteTimeUtc.Ticks)"
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $key = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($id))).Replace('-','') }
    finally { $sha.Dispose() }
    $pastasTeste = [ordered]@{ TestesGradle = $raizLote.FullName }
    $a = Get-SSDTrackState $null $agora 51GB 0 $pastasTeste
    $linha = $a.MedicaoAreas.Areas[0]
    $linha.BytesLogicos = $null
    $linha.Partes = @($key + ':3')
    $linha.InicioLoteUtc = $agora.ToUniversalTime().ToString('o')
    $anterior = $a | ConvertTo-Json -Depth 6 | ConvertFrom-Json
    $b = Get-SSDTrackState $anterior $agora.AddMinutes(5) 51GB 0 $pastasTeste
    $resumo = $b.MedicaoAreas.Areas[0]
    Confirmar ($resumo.EmLote -and $resumo.BytesLogicos -eq 5 -and !$resumo.Partes) 'Lote não retomado ou duplicado.'
    $c = Get-SSDTrackState $b $agora.AddMinutes(10) 47GB 4GB $pastasTeste
    Confirmar ($c.UltimaQuedaPorArea.AreasSemComparacao -contains 'TestesGradle') 'Lote usado para explicar queda.'
    $d = Get-SSDTrackState $anterior $agora.AddMinutes(36) 50GB 0 $pastasTeste
    Confirmar (!$d.MedicaoAreas.Areas[0].EmLote -and $d.MedicaoAreas.Areas[0].BytesLogicos -eq 5) 'Lote vencido reutilizado.'
    [IO.Directory]::SetLastWriteTimeUtc($sub.FullName,$agora.AddDays(-2).ToUniversalTime())
    $e = Get-SSDTrackState $anterior $agora.AddMinutes(6) 50GB 0 $pastasTeste
    Confirmar (!$e.MedicaoAreas.Areas[0].EmLote -and $e.MedicaoAreas.Areas[0].BytesLogicos -eq 5) 'Metadados alterados ignorados.'
    $git = Join-Path $local 'Git'
    foreach ($n in 1..8) {
        $pasta = [IO.Directory]::CreateDirectory((Join-Path $git "repo-$n"))
        [IO.File]::WriteAllBytes((Join-Path $pasta.FullName 'arquivo'),[byte[]]@(1,2))
    }
    $lote = Measure-LoteGit $git $null $agora
    Confirmar ($lote.Itens.Count -eq 6 -and $null -eq $lote.BytesLogicos) 'Total prematuro.'
    $lote = Measure-LoteGit $git ($lote | ConvertTo-Json -Depth 6 | ConvertFrom-Json) $agora.AddMinutes(5)
    Confirmar ($lote.Itens.Count -eq 8 -and $lote.BytesLogicos -eq 16) 'Lote incompleto.'
    $lote = Measure-LoteGit $git $lote $agora.AddHours(1)
    Confirmar ($null -eq $lote.BytesLogicos -and $lote.Motivo) 'Medição velha tratada como válida.'
    foreach ($n in 9..25) { [void][IO.Directory]::CreateDirectory((Join-Path $git "repo-$n")) }
    $lote = Measure-LoteGit $git $lote $agora.AddHours(2)
    Confirmar ($null -eq $lote.BytesLogicos) 'Total antes de renovar as 25 bancadas.'
    $lote = Measure-LoteGit $git $lote $agora.AddMinutes(125)
    Confirmar ($lote.Itens.Count -eq 25 -and $lote.BytesLogicos -eq 16) 'Recuperação de 25 bancadas após pausa.'
    $leitura = [pscustomobject]@{ Atrasada=$true; Volume='C:' }
    $aviso = Get-AvisoReTrim $leitura $null $agora
    $igual = Get-AvisoReTrim $leitura $aviso $agora.AddHours(1)
    $novoAviso = Get-AvisoReTrim $leitura $aviso $agora.AddDays(1)
    Confirmar ($aviso.Mensagem -and $igual.HorarioUtc -eq $aviso.HorarioUtc -and
        $novoAviso.HorarioUtc -ne $aviso.HorarioUtc) 'Frequência do alerta.'
    $leitura.Atrasada = $false
    Confirmar ($null -eq (Get-AvisoReTrim $leitura $aviso $agora)) 'Alerta antigo.'
    $estado = $null
    foreach ($dia in 0..9) {
        $hist = @(Update-Historico $estado $agora.AddDays($dia) (50GB - $dia) $inicial.Novas)
        $estado = [pscustomobject]@{ HistoricoDiario = $hist }
    }
    Confirmar ($hist.Count -eq 16 -and @($hist | Where-Object Variacao7Dias -eq -7).Count -gt 0) 'Retenção e semana.'
    $hist = @(Update-Historico $estado $agora.AddDays(9) 52GB $parcial.Novas)
    Confirmar (@($hist | Where-Object Pico -eq 52GB).Count -eq 1) 'Pico diário.'
    $rodadas = Join-Path $local 'Testes-Gradle'
    $rodada = [IO.Directory]::CreateDirectory((Join-Path $rodadas ([guid]::NewGuid().ToString('N'))))
    $registro = Join-Path $rodada.FullName 'Execucao.json'
    $fixture = @{ Pasta=$rodada.FullName; Fim=$agora.ToString('o'); Limpeza=@{ ArquivosRemovidos=3; VariacaoLivreBytes=-12 } }
    Save-Registro $registro $fixture
    $evento = Read-LimpezasGradle $rodadas
    Confirmar ($evento.ArquivosRemovidos -eq 3 -and $evento.VariacaoLivreBytes -eq -12 -and $null -eq $evento.BytesLogicosRemovidos) 'Resumo Gradle incorreto.'
    $fixture.Limpeza = @{ Falha='dado privado'; ItensPendentes=1 }
    Save-Registro $registro $fixture
    $evento = Read-LimpezasGradle $rodadas
    Confirmar ($evento.Situacao -like 'Bloqueada*' -and ($evento | ConvertTo-Json) -notmatch 'privado') 'Falha Gradle omitida ou exposta.'
    # Integração do monitor e do executor numa rodada antiga sintética.
    $antigo = $agora.AddHours(-3)
    $pastaScripts = $scripts
    $arquivoEstado = Join-Path $local 'Estado.json'
    $limiteLimpeza = [long]::MaxValue
    $limiteCritico = 30GB
    $idadeMinimaRam = [timespan]::FromHours(1)
    $LimparQuickBoot = $false
    function Send-Aviso { }
    function Find-Avd { }
    function Measure-LoteGit { }
    function Get-SSDTrackState { [pscustomobject]@{ Novas=@(); MedicaoAreas=$null } }
    foreach ($nome in 'cache-projeto','builds\app\intermediates','evidencias') { [void]$rodada.CreateSubdirectory($nome) }
    $alvo = Join-Path $rodada.FullName 'builds\app\intermediates\demo.class'
    [IO.File]::WriteAllText($alvo,'teste')
    [IO.File]::SetCreationTimeUtc($alvo,$antigo)
    [IO.File]::SetLastWriteTimeUtc($alvo,$antigo)
    $log = Join-Path $rodada.FullName 'Gradle.log'
    [IO.File]::WriteAllText($log,'teste')
    Save-Registro $registro @{ Pasta=$rodada.FullName; Inicio=$antigo.ToString('o'); Fim=$antigo.AddMinutes(1).ToString('o');
        Gradle=0; Limpeza=@{ ArquivosRemovidos=0; ItensPendentes=0 }; Evidencias=@((Read-Evidencia $log 'Gradle.log')) }
    $executor = Join-Path $scripts 'Executar-TesteGradle.ps1'
    $negado = $false
    try { & $executor -Dados $local -RodadaRevisada $rodada.Name -Sha256Registro ('0'*64) } catch { $negado = $true }
    Confirmar $negado 'Hash não aprovado aceito.'
    & $executor -Dados $local -RodadaRevisada $rodada.Name -Sha256Registro (Read-Evidencia $registro 'Execucao.json').Sha256
    $pedido = Join-Path $local ("Retomadas-Gradle\" + $rodada.Name + '.json')
    [IO.File]::SetLastWriteTimeUtc($pedido,$antigo)
    $config = @{ RetomarGradle='false' }
    $inativo = Invoke-Verificacao
    Confirmar (!$inativo.RetomarGradle -and [IO.File]::Exists($alvo)) 'Configuração ambígua habilitou a limpeza.'
    $config.RetomarGradle = $true
    $inativo.UltimaAnaliseUtc = $antigo.ToString('o')
    Save-Estado $inativo
    $ativo = Invoke-Verificacao
    Confirmar ($ativo.UltimaRetomadaGradle.ArquivosRemovidos -eq 1 -and ![IO.File]::Exists($alvo)) "Retomada não executada: $($ativo.UltimaRetomadaGradle.Situacao)"
    Confirmar ((Read-Estado).HistoricoLimpezas.Count -eq 1 -and [IO.File]::Exists($log)) 'Histórico de retomada ou log perdido.'
    'Descoberta, opções, idade, processos, trava, estado, leitura parcial e tendência verificados.'
} finally {
    $resolvido = Get-CaminhoLocal $local
    if ([IO.Path]::GetDirectoryName($resolvido) -eq $base -and
        [IO.Path]::GetFileName($resolvido) -match '^ssd-monitor-[a-f0-9]{32}$' -and
        (Test-Path -LiteralPath $resolvido)) {
        Remove-Item -LiteralPath $resolvido -Recurse -Force
    }
}
