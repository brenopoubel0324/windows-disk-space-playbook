#requires -Version 5.1
# Chamado pelo executor com as mesmas regras de classificação e reserva.
param([Parameter(Mandatory)][string]$Dados)
$ErrorActionPreference = 'Stop'
$raiz = Get-CaminhoLocal $Dados
$unidade = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($raiz))
$fila = Get-CaminhoLocal (Join-Path $raiz 'Retomadas-Gradle')
$agora = [datetime]::UtcNow
$pedido = $arquivo = $comprovante = $resultado = $null
$evento = [ordered]@{ HorarioUtc = $agora.ToString('o'); Situacao = 'Sem pedidos elegíveis' }
try {
    $reservaGradle = Enter-ReservaDeEspaco (Get-VolumeDasSaidas @($raiz)) 0 0
} catch {
    $evento.Situacao = 'Adiada: reserva indisponível'
    return [pscustomobject]$evento
}
try {
    if (!(Test-Path -LiteralPath $fila)) { return [pscustomobject]$evento }
    # O horário de gravação do pedido muda a cada tentativa. Evita que uma
    # rodada bloqueada impeça as demais de avançar.
    $pedido = [IO.DirectoryInfo]::new($fila).EnumerateFiles('*.json') |
        Where-Object { $_.Name -match '^[a-f0-9]{32}\.json$' -and $_.LastWriteTimeUtc -le $agora.AddHours(-1) } |
        Sort-Object LastWriteTimeUtc,Name | Select-Object -First 1
    if (!$pedido) { return [pscustomobject]$evento }
    $evento.Situacao = 'Bloqueada: pedido inválido'
    $arquivo = Get-CaminhoLocal $pedido.FullName
    $id = [IO.Path]::GetFileNameWithoutExtension($arquivo)
    $comprovante = [IO.File]::ReadAllText($arquivo) | ConvertFrom-Json
    if ($comprovante.Sha256 -isnot [string] -or $comprovante.Sha256 -notmatch '^[a-f0-9]{64}$') { throw 'Pedido inválido.' }
    $evento.Situacao = 'Bloqueada: registro incompleto ou alterado'
    $execucao = Get-CaminhoLocal (Join-Path $raiz "Testes-Gradle\$id")
    $registro = Get-CaminhoLocal (Join-Path $execucao 'Execucao.json')
    $travaRegistro = [IO.File]::Open($registro, 'Open', 'Read', 'Read')
    try {
        $atual = Read-Evidencia $registro 'Execucao.json'
        if ($atual.Sha256 -ne $comprovante.Sha256) { throw 'Registro alterado.' }
        $r = [IO.File]::ReadAllText($registro) | ConvertFrom-Json
        if ($r.Pasta -cne $execucao -or !$r.Fim -or !$r.Inicio -or $null -eq $r.Gradle -or
            $r.Limpeza.Falha -or $null -eq $r.Limpeza.ArquivosRemovidos -or
            $r.Evidencias -isnot [array] -or $r.Evidencias[0].Arquivo -cne 'Gradle.log') { throw 'Registro incompleto.' }
        $fim = ([datetime]$r.Fim).ToUniversalTime()
        if ($fim -gt $agora.AddHours(-1) -or $fim -lt ([datetime]$r.Inicio).ToUniversalTime()) { throw 'Data inválida.' }
        $evento.Situacao = 'Bloqueada: evidência ausente ou alterada'
        foreach ($item in $r.Evidencias) {
            $nome = $item.Arquivo
            if ($nome -cne 'Gradle.log' -and $nome -notmatch '^evidencias\\') { throw 'Caminho inválido.' }
            $prova = Read-Evidencia (Get-CaminhoDeEvidencia $execucao $nome) $nome -PermitirVazio:($nome -ceq 'Gradle.log')
            if ($prova.Sha256 -ne $item.Sha256 -or $prova.Bytes -ne $item.Bytes) { throw 'Evidência alterada.' }
        }
        $evento.Situacao = 'Bloqueada: estrutura da rodada inválida'
        foreach ($nome in 'builds','cache-projeto','evidencias') {
            if (![IO.Directory]::Exists((Get-CaminhoLocal (Join-Path $execucao $nome)))) { throw 'Pasta ausente.' }
        }
        $antes = $unidade.AvailableFreeSpace
        $resultado = Remove-IntermediariosGradle $execucao $fim
        $evento.VariacaoLivreBytes = $unidade.AvailableFreeSpace - $antes
        $evento.ArquivosRemovidos = $resultado.ArquivosRemovidos
        $evento.BytesLogicosRemovidos = $resultado.BytesLogicosRemovidos
        $evento.Situacao = if ($resultado.ItensPendentes) { 'Pendente: arquivo ocupado ou não confirmado' }
            elseif ($resultado.ArquivosRemovidos) { 'Limpeza realizada' } else { 'Nenhum arquivo elegível' }
    } finally { $travaRegistro.Dispose() }
} catch {
    if (!$pedido) { $evento.Situacao = 'Leitura da fila incompleta' }
} finally {
    try {
        if ($arquivo -and $comprovante.Sha256 -is [string] -and $comprovante.Sha256 -match '^[a-f0-9]{64}$') {
            Save-Registro $arquivo @{ Sha256 = $comprovante.Sha256; UltimaTentativa = $evento }
            if ($null -ne $resultado -and !$resultado.ItensPendentes) {
                [IO.File]::Move($arquivo, "$arquivo.concluido")
            }
        } elseif ($arquivo) { [IO.File]::Move($arquivo, "$arquivo.invalido") }
    } catch { $evento.Situacao = 'Pendente: falha ao atualizar o pedido' }
    finally { Exit-ReservaDeEspaco $reservaGradle.Travas }
}
[pscustomobject]$evento
