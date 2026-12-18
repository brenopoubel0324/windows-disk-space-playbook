#requires -Version 5.1
<#
.SYNOPSIS
Mede o espaço livre e identifica RAM descartável de emuladores de teste.
.DESCRIPTION
Simular e Status são de leitura. Instalar registra a tarefa para a conta atual.
A limpeza de emuladores exige -LimparQuickBoot e raízes locais autorizadas. Só alcança ram.img
com pelo menos uma hora, fora de uso e sem carga nem gravação de snapshots.
#>
[CmdletBinding()]
param(
    [ValidateSet('Simular', 'Instalar', 'Executar', 'Status', 'Desinstalar')]
    [string]$Acao = 'Simular',
    [switch]$LimparQuickBoot
)
$ErrorActionPreference = 'Stop'
$nomeTarefa = 'Gerenciar Espaco SSD'
$descricaoTarefa = 'Monitora o espaço livre e a RAM descartável dos laboratórios autorizados.'
$limiteLimpeza = 60GB
$limiteCritico = 30GB
$quedaRapida = 10GB
$idadeMinimaRam = [TimeSpan]::FromHours(1)
$volume = [IO.DriveInfo]::new($env:SystemDrive + '\')
$local = [Environment]::GetFolderPath('LocalApplicationData')
$ambienteRestrito = $local -match '\\AC\\#!sandbox\.'
if ($ambienteRestrito -and $Acao -in @('Simular', 'Status')) {
    $local = Join-Path $env:USERPROFILE 'AppData\Local'
}
if ($ambienteRestrito -and $Acao -in @('Instalar', 'Executar', 'Desinstalar')) {
    throw 'Use o PowerShell da sua conta do Windows para esta ação.'
}

$pastaInstalacao = Join-Path $local 'Gerenciador-Espaco-SSD'
$pastaScripts = $PSScriptRoot
$scriptInstalado = Join-Path $pastaInstalacao 'Gerenciar-Espaco-SSD.ps1'
$arquivoEstado = Join-Path $pastaInstalacao 'Estado.json'
$atributosIgnorados = [IO.FileAttributes]::ReparsePoint -bor [IO.FileAttributes]::Offline
$script:falhasBusca = @()
function ConvertTo-GiB([long]$Bytes) {
    [math]::Round($Bytes / 1GB, 2)
}

function Get-DirectorySemRedirecionamento([string]$Caminho) {
    $item = Get-Item -LiteralPath $Caminho -Force -ErrorAction SilentlyContinue
    if ($item -isnot [IO.DirectoryInfo]) { return }
    for ($pai = $item; $null -ne $pai; $pai = $pai.Parent) {
        if ($pai.Attributes -band $atributosIgnorados) { return }
    }
    $item
}

$config = @{}
$labNames = @()
$configPath = Join-Path $pastaInstalacao 'monitor.local.psd1'
if (Test-Path -LiteralPath $configPath) {
    if (-not (Get-DirectorySemRedirecionamento $pastaInstalacao) -or
        ((Get-Item -LiteralPath $configPath -Force).Attributes -band $atributosIgnorados)) {
        throw 'Configuração redirecionada.'
    }
    $config = Import-PowerShellDataFile -LiteralPath $configPath
    $labNames = @($config.Laboratorios | Sort-Object -Unique)
    foreach ($nome in $labNames) {
        if ($nome -isnot [string] -or $nome -notmatch '^[a-z0-9][a-z0-9_-]{0,63}$' -or
            $nome -in 'Packages','Temp','Gerenciador-Espaco-SSD','Microsoft','Android','Programs') {
            throw 'Use apenas nomes simples de laboratórios de teste em LocalAppData.'
        }
    }
}
if ($LimparQuickBoot -and !$labNames.Count) { throw 'Informe os laboratórios em monitor.local.psd1.' }

function Test-SemSnapshot([string[]]$Linhas, [string]$Nome) {
    # O emulador registra um argumento por linha após a contagem e o executável.
    if ($Linhas.Count -lt 7 -or $Linhas[2] -notmatch '^\d+$' -or
        [int]$Linhas[2] -ne ($Linhas.Count - 3) -or $Linhas[1] -ne $Linhas[3] -or
        [IO.Path]::GetFileName($Linhas[3]) -ine 'emulator.exe') { return $false }
    $opcoes = $Linhas[4..($Linhas.Count - 1)]
    $i = [array]::IndexOf($opcoes, '-avd')
    if ($i -lt 0 -or $opcoes[$i+1] -cne $Nome -or @($opcoes -ceq '-avd').Count -ne 1 -or
        ($opcoes -match '^-(snapshot|snapstorage|qemu|savevm|loadvm)')) { return $false }
    return ($opcoes -ccontains '-no-snapshot' -or
        ($opcoes -ccontains '-no-snapshot-load' -and $opcoes -ccontains '-no-snapshot-save'))
}

function Get-PendenciaAvd([string]$Caminho) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $id = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Caminho.ToUpperInvariant()))).Replace('-', '')
        Join-Path $pastaInstalacao "pendente-$id.txt"
    } finally { $sha.Dispose() }
}

function Get-RamQuickBoot([IO.DirectoryInfo]$Avd, [string]$Laboratorio, [datetime]$AntesDe) {
    if (Test-Path -LiteralPath (Get-PendenciaAvd $Avd.FullName)) { return }
    $boot = Get-DirectorySemRedirecionamento (Join-Path $Avd.FullName 'snapshots\default_boot')
    if ($null -eq $boot -or -not [IO.File]::Exists((Join-Path $Avd.FullName 'config.ini'))) { return }
    $arquivos = $boot.GetFileSystemInfos()
    if ($arquivos.Count -ne 1) { return }
    $ram = $arquivos[0]
    if ($ram -isnot [IO.FileInfo] -or $ram.Name -ne 'ram.img' -or
        ($ram.Attributes -band $atributosIgnorados) -or $ram.LastWriteTimeUtc -gt $AntesDe) { return }
    $params = Get-Item -LiteralPath (Join-Path $Avd.FullName 'emu-launch-params.txt') -Force -ErrorAction SilentlyContinue
    if ($params -isnot [IO.FileInfo] -or ($params.Attributes -band $atributosIgnorados) -or
        $params.Length -gt 64KB) { return }
    if (-not (Test-SemSnapshot ([IO.File]::ReadAllLines($params.FullName)) ([IO.Path]::GetFileNameWithoutExtension($Avd.Name)))) { return }
    [pscustomobject]@{
        Laboratorio = $Laboratorio
        Avd = $Avd.FullName
        Caminho = $ram.FullName
        AlteradoUtc = $ram.LastWriteTimeUtc
        Bytes = $ram.Length
    }
}

function Find-Avd {
    $pendentes = [Collections.Generic.Queue[object]]::new()
    $timer = [Diagnostics.Stopwatch]::StartNew()
    foreach ($nome in $labNames) {
        $raiz = Get-DirectorySemRedirecionamento (Join-Path $local $nome)
        if ($null -eq $raiz -or $raiz.Root.Name -ne $volume.Name) {
            $script:falhasBusca += "$nome (indisponível)"
            continue
        }
        $pendentes.Enqueue(@($raiz, $nome))
    }
    while ($pendentes.Count -gt 0) {
        if ($timer.Elapsed.TotalSeconds -gt 30) {
            $script:falhasBusca += 'Busca incompleta por limite de tempo'
            return
        }
        $pasta, $nome = $pendentes.Dequeue()
        if ($pasta.Attributes -band $atributosIgnorados) { continue }
        try {
            if ($pasta.Extension -eq '.avd') {
                [pscustomobject]@{
                    Laboratorio = $nome
                    Pasta = $pasta
                    Area = 'AVD\' + $pasta.FullName.Substring($local.Length+1)
                }
                continue
            }
            foreach ($filha in $pasta.GetDirectories()) {
                if ($filha.Name -notin @('.git', '.gradle', 'node_modules', 'build', 'gradle-home', 'toolchain')) {
                    $pendentes.Enqueue(@($filha, $nome))
                }
            }
        } catch {
            $script:falhasBusca += "$nome ($($_.Exception.GetType().Name))"
        }
    }
}

function Find-RamQuickBoot([datetime]$AntesDe, $Avds) {
    foreach ($alvo in $Avds) {
        try {
            Get-RamQuickBoot $alvo.Pasta $alvo.Laboratorio $AntesDe
        } catch {
            $script:falhasBusca += "$($alvo.Area) ($($_.Exception.GetType().Name))"
        }
    }
}

function Test-EmuladorAtivo {
    return [bool](Get-Process -ErrorAction Stop | Where-Object {
        $_.ProcessName -eq 'emulator' -or $_.ProcessName -like 'qemu-system-*' -or $_.ProcessName -eq 'qemu-kvm'
    } | Select-Object -First 1)
}

function Remove-RamQuickBoot($Candidato, [datetime]$AntesDe) {
    if ($Candidato.Laboratorio -notin $labNames) { return }
    $raiz = Get-DirectorySemRedirecionamento (Join-Path $local $Candidato.Laboratorio)
    $avd = Get-DirectorySemRedirecionamento $Candidato.Avd
    if ($null -eq $raiz -or $null -eq $avd -or $raiz.Root.Name -ne $volume.Name -or
        $avd.Extension -ne '.avd' -or
        -not $avd.FullName.StartsWith($raiz.FullName + '\', [StringComparison]::OrdinalIgnoreCase)) { return }

    $trava = Get-Item -LiteralPath (Join-Path $avd.FullName 'multiinstance.lock') -Force -ErrorAction SilentlyContinue
    if ($trava -isnot [IO.FileInfo] -or ($trava.Attributes -band $atributosIgnorados)) { return }
    $handle = $null
    try {
        # Mantenha a trava exclusiva durante a verificação e a remoção.
        $handle = [IO.File]::Open($trava.FullName, 'Open', 'ReadWrite', 'None')
        $atual = Get-RamQuickBoot $avd $Candidato.Laboratorio $AntesDe
        if ($null -eq $atual -or $atual.Caminho -ne $Candidato.Caminho -or
            $atual.AlteradoUtc -ne $Candidato.AlteradoUtc -or $atual.Bytes -ne $Candidato.Bytes) { return }

        if (Test-EmuladorAtivo) { return }
        # O caminho vem da árvore verificada acima. A exclusão é de um arquivo.
        Remove-Item -LiteralPath $atual.Caminho -Force
        [pscustomobject]@{
            Laboratorio = $atual.Laboratorio
            Avd = $avd.Name
            EstimativaGiB = ConvertTo-GiB $atual.Bytes
        }
    } catch [UnauthorizedAccessException] {
        Write-Warning ('Sem acesso ao arquivo de RAM de ' + $avd.Name)
    } catch [IO.IOException] {
        Write-Warning ('Arquivo em uso ou indisponível em ' + $avd.Name)
    } finally {
        if ($null -ne $handle) { $handle.Dispose() }
    }
}

function Read-Estado {
    if ([IO.File]::Exists($arquivoEstado)) {
        Get-Content -LiteralPath $arquivoEstado -Raw -Encoding UTF8 | ConvertFrom-Json
    }
}

function Save-Estado($Estado) {
    if ($null -eq (Get-DirectorySemRedirecionamento $pastaInstalacao)) {
        throw 'Pasta do monitor ausente ou redirecionada. Instale a tarefa novamente.'
    }
    $temporario = Join-Path $pastaInstalacao ('estado-' + [Guid]::NewGuid().ToString('N') + '.tmp')
    try {
        [IO.File]::WriteAllText($temporario, ($Estado | ConvertTo-Json -Depth 6))
        if ([IO.File]::Exists($arquivoEstado)) {
            [IO.File]::Replace($temporario, $arquivoEstado, [NullString]::Value)
        } else {
            [IO.File]::Move($temporario, $arquivoEstado)
        }
    } finally {
        if ([IO.File]::Exists($temporario)) { [IO.File]::Delete($temporario) }
    }
}

function Send-Aviso([string]$Mensagem) {
    try {
        $shell = New-Object -ComObject WScript.Shell
        $null = $shell.Popup($Mensagem, 15, 'Armazenamento do Windows', 48)
    } catch {
        Write-Warning $Mensagem
    }
}

function Update-Historico($Estado, [datetime]$Agora, [long]$Livre, $Areas) {
    # Até oito dias locais. Uma linha por área e dia, com extremos e horários.
    $dia = $Agora.ToLocalTime().Date
    $hoje = $dia.ToString('yyyy-MM-dd')
    $inicio = $dia.AddDays(-7).ToString('yyyy-MM-dd')
    $antigos = @{}
    $linhas = @{}
    foreach ($linha in $Estado.HistoricoDiario) {
        if (!$linha -or $linha.Dia -lt $inicio -or $linha.Dia -gt $hoje) { continue }
        if ($linha.Dia -eq $hoje) { $linhas[$linha.Area] = $linha }
        else { $antigos[$linha.Dia + '|' + $linha.Area] = $linha }
    }
    $dados = @{'LivreBytes' = $Livre}
    foreach ($area in $Areas) {
        if ($area -and $null -ne $area.BytesLogicos) { $dados[$area.Area] = $area.BytesLogicos }
    }
    foreach ($chave in $dados.Keys) {
        $valor = [long]$dados[$chave]
        $item = $linhas[$chave]
        if (!$item) {
            $item = [pscustomobject]@{
                Dia = $hoje; Area = $chave; Primeiro = $valor; Minimo = $valor; Pico = $valor
                Ultimo = $valor; HorarioUtc = $null; SaldoDia = 0; Variacao7Dias = $null
            }
            $linhas[$chave] = $item
        }
        $item.Minimo = [math]::Min([long]$item.Minimo, $valor)
        $item.Pico = [math]::Max([long]$item.Pico, $valor)
        $item.Ultimo = $valor
        $item.HorarioUtc = $Agora.ToString('o')
        $item.SaldoDia = $valor - [long]$item.Primeiro
        $base = $antigos["$inicio|$chave"]
        if ($base) { $item.Variacao7Dias = $valor - [long]$base.Ultimo }
    }
    @($antigos.Values) + @($linhas.Values) | Sort-Object Dia, Area
}

function Initialize-LeitorSSD {
    if ('DiskMargin.Leitura' -as [type]) { return }
    # Enumerar metadados no CLR evita o custo de um pipeline por entrada.
    # Não abrir conteúdo, hidratar arquivos offline ou seguir links.
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Collections.Generic;
using System.Diagnostics;
namespace DiskMargin {
    public sealed class Leitura {
        public long Bytes;
        public int Falhas;
        public bool Expirou;
        public readonly List<string> Partes = new List<string>();
        public bool Reutilizou;
        private readonly Dictionary<string,long> anteriores = new Dictionary<string,long>();
        private readonly Stopwatch tempo = Stopwatch.StartNew();
        private int limite;
        private System.Security.Cryptography.SHA256 hash;
        private string Chave(DirectoryInfo pasta) {
            var id = pasta.FullName + "|" + pasta.CreationTimeUtc.Ticks + "|" + pasta.LastWriteTimeUtc.Ticks;
            return BitConverter.ToString(hash.ComputeHash(System.Text.Encoding.UTF8.GetBytes(id))).Replace("-", "");
        }
        private void Visitar(DirectoryInfo pasta, int nivel) {
            if (tempo.ElapsedMilliseconds >= limite) { Expirou = true; return; }
            if (nivel > 128) { Falhas++; return; }
            long inicio = tempo.ElapsedMilliseconds, baseBytes = Bytes;
            int pos = Partes.Count, erros = Falhas;
            var ignorar = FileAttributes.ReparsePoint | FileAttributes.Offline;
            try {
                pasta.Refresh();
                if (!pasta.Exists || (pasta.Attributes & ignorar) != 0) { Falhas++; return; }
                string chave = null;
                if (nivel > 0 && nivel <= 6 && anteriores.Count != 0) {
                    chave = Chave(pasta);
                    long subtotal;
                    if (anteriores.TryGetValue(chave, out subtotal)) {
                        Bytes = checked(Bytes + subtotal);
                        if (Partes.Count < 2048) Partes.Add(chave + ":" + subtotal);
                        Reutilizou = true;
                        return;
                    }
                }
                var pastas = new List<DirectoryInfo>();
                foreach (var item in pasta.EnumerateFileSystemInfos()) {
                    if (tempo.ElapsedMilliseconds >= limite) { Expirou = true; return; }
                    if ((item.Attributes & ignorar) != 0) continue;
                    var sub = item as DirectoryInfo;
                    if (sub != null) pastas.Add(sub);
                    else Bytes = checked(Bytes + ((FileInfo)item).Length);
                }
                foreach (var sub in pastas) {
                    Visitar(sub, nivel + 1);
                    if (Expirou) return;
                }
                // Registrar só subárvores completas. Um pai substitui as partes filhas.
                if (nivel > 0 && nivel <= 6 && erros == Falhas && pos < 2048 &&
                    tempo.ElapsedMilliseconds - inicio >= (nivel == 1 ? 4 : 40)) {
                    Partes.RemoveRange(pos, Partes.Count - pos);
                    Partes.Add((chave ?? Chave(pasta)) + ":" + (Bytes - baseBytes));
                }
            } catch (UnauthorizedAccessException) { Falhas++; }
              catch (IOException) { Falhas++; }
        }
        public static Leitura Medir(string raiz, int limiteMs, string[] partes) {
            var resultado = new Leitura();
            resultado.limite = limiteMs;
            if (partes != null && partes.Length <= 2048) {
                foreach (string s in partes) {
                    long valor;
                    if (s != null && s.Length > 65 && s[64] == ':' &&
                        long.TryParse(s.Substring(65), out valor) && valor >= 0)
                        resultado.anteriores[s.Substring(0,64)] = valor;
                }
            }
            using (resultado.hash = System.Security.Cryptography.SHA256.Create())
                resultado.Visitar(new DirectoryInfo(raiz), 0);
            return resultado;
        }
    }
}
'@
}

function Measure-SSDTrackArea([string]$Caminho, [int]$LimiteMs = 6500, [string[]]$Partes) {
    $script:detalheLeitura = $null
    $script:falhaArea = 'Ausente ou redirecionada'
    $root = Get-DirectorySemRedirecionamento $Caminho
    if ($null -eq $root -or $root.Root.Name -ne $volume.Name) { return $null }

    try {
        Initialize-LeitorSSD
        $leitura = [DiskMargin.Leitura]::Medir($root.FullName, $LimiteMs, $Partes)
        $script:detalheLeitura = $leitura
        if ($leitura.Expirou -or $leitura.Falhas) {
            $motivo = if ($leitura.Expirou) { 'Tempo esgotado' } else { "Pastas sem leitura: $($leitura.Falhas)" }
            $script:falhaArea = "$motivo. Parcial: $(ConvertTo-GiB $leitura.Bytes) GiB"
            return $null
        }
    } catch {
        $script:falhaArea = "Leitor indisponível ($($_.Exception.GetType().Name))"
        return $null
    }
    $script:falhaArea = $null
    return $leitura.Bytes
}

function Measure-LoteGit([string]$Caminho, $Anterior, [datetime]$Agora) {
    $itens = @{}
    $ordem = @()
    $lote = [pscustomobject]@{
        Itens = @(); BytesLogicos = $null; Motivo = 'Leitura parcial'; InicioUtc = $null
    }
    try {
        $raiz = Get-DirectorySemRedirecionamento $Caminho
        if (!$raiz -or $raiz.Root.Name -ne $volume.Name) {
            $lote.Motivo = 'Ausente ou redirecionada'
            return $lote
        }
        $total = [long]0
        $pendentes = @{}
        foreach ($item in $raiz.EnumerateFileSystemInfos()) {
            if ($item.Attributes -band $atributosIgnorados) { continue }
            if ($item -is [IO.FileInfo]) { $total += $item.Length }
            else { $pendentes[$item.Name] = $item.FullName }
        }
        # O estado só define a ordem. Caminhos vêm da descoberta atual.
        foreach ($registro in $Anterior.Itens) {
            if ($registro -and $pendentes.ContainsKey($registro.Nome)) {
                $data = ([datetime]$registro.HorarioUtc).ToUniversalTime()
                if ($data -le $Agora) { $itens[$registro.Nome] = $registro }
            }
        }
        $ordem = @($pendentes.Keys | Sort-Object @{Expression={
            if ($itens[$_]) { ([datetime]$itens[$_].HorarioUtc).ToUniversalTime() }
            else { [datetime]::MinValue }
        }}, @{Expression={$_}})
        $timer = [Diagnostics.Stopwatch]::StartNew()
        # Após uma pausa longa, recuperar em até dois disparos se couber no orçamento.
        $vencidas = @($ordem | Where-Object { !$itens[$_] -or
            ([datetime]$itens[$_].HorarioUtc).ToUniversalTime() -lt $Agora.AddMinutes(-35) }).Count
        $limite = [math]::Max(6, [int][math]::Ceiling($ordem.Count / 5.0))
        if ($vencidas) { $limite = [math]::Max($limite, [int][math]::Ceiling($ordem.Count / 2.0)) }
        foreach ($nome in ($ordem | Select-Object -First $limite)) {
            $restante = 20000 - $timer.ElapsedMilliseconds
            if ($restante -lt 500) { break }
            $antigo = $itens[$nome]
            if ($antigo -and ([datetime]$antigo.HorarioUtc).ToUniversalTime() -gt $Agora.AddMinutes(-12)) { break }
            $bytes = Measure-SSDTrackArea $pendentes[$nome] ([math]::Min(15000, [int]$restante))
            $itens[$nome] = [pscustomobject]@{
                Nome = $nome; HorarioUtc = $Agora.ToString('o')
                BytesLogicos = $bytes; Motivo = $script:falhaArea
            }
        }
        $lote.Itens = @(foreach ($nome in $ordem) { if ($itens[$nome]) { $itens[$nome] } })
        $inicio = $Agora
        foreach ($nome in $ordem) {
            $linha = $itens[$nome]
            if (!$linha -or $null -eq $linha.BytesLogicos) {
                $lote.Motivo = if ($linha) { "$nome - $($linha.Motivo)" } else { 'Lote em andamento' }
                return $lote
            }
            $hora = ([datetime]$linha.HorarioUtc).ToUniversalTime()
            if ($hora -lt $Agora.AddMinutes(-35)) { $lote.Motivo = 'Lote desatualizado'; return $lote }
            if ($hora -lt $inicio) { $inicio = $hora }
            $total += [long]$linha.BytesLogicos
        }
        $lote.InicioUtc = $inicio.ToString('o')
        $lote.BytesLogicos = $total
        $lote.Motivo = $null
    } catch { $lote.Motivo = 'Falha de leitura das bancadas' }
    return $lote
}

function Get-SSDTrackState($Estado, [datetime]$Agora, [long]$Livre, [long]$Queda, [System.Collections.IDictionary]$Pastas, [switch]$Atualizar, $LoteGit) {
    $anterior = $Estado.MedicaoAreas
    $ocorrencia = $Estado.UltimaQuedaPorArea
    $novo = $null -eq $anterior
    $referencia = if ($novo) { $Agora } else { ([datetime]$anterior.HorarioUtc).ToUniversalTime() }
    $comparavel = -not $novo -and $referencia -le $Agora -and $referencia -ge $Agora.AddMinutes(-35)
    $registrar = $comparavel -and $Queda -ge 2GB -and
        ([long]$anterior.LivreBytes - $Livre) -ge 1GB -and
        ($null -eq $ocorrencia -or ([datetime]$ocorrencia.HorarioUtc).ToUniversalTime() -le $Agora.AddMinutes(-15))

    $medidas = @()
    $orcamento = [Diagnostics.Stopwatch]::StartNew()
    $retomarAreas = @($anterior.Areas | Where-Object { $_.Partes -or $_.Motivo -like 'Tempo esgotado*' }).Count -gt 0
    $gitAnterior = $anterior.Areas | Where-Object Area -eq 'BancadasGit' | Select-Object -First 1
    $gitRetomado = $gitAnterior -and $null -eq $gitAnterior.BytesLogicos -and $null -ne $LoteGit.BytesLogicos
    if ($Atualizar -or $gitRetomado -or $retomarAreas -or $novo -or $registrar -or $referencia -gt $Agora -or $referencia -le $Agora.AddMinutes(-15)) {
        $medidas = @(foreach ($nome in $Pastas.Keys) {
            $base = $anterior.Areas | Where-Object Area -eq $nome | Select-Object -First 1
            $restante = 75000 - $orcamento.ElapsedMilliseconds
            $inicioArea = $orcamento.ElapsedMilliseconds
            $inicioLote = $null
            $pendentes = $null
            $emLote = $false
            if ($restante -le 0) {
                $bytes = $null
                $script:falhaArea = 'Limite global da medição'
            } elseif ($nome -eq 'BancadasGit' -and $LoteGit) {
                $bytes = $LoteGit.BytesLogicos
                $inicioLote = $LoteGit.InicioUtc
                $emLote = $null -ne $inicioLote
                $script:falhaArea = $LoteGit.Motivo
            } else {
                $limite = switch ($nome) { 'TempUsuario' { 20000 } 'TestesGradle' { 42000 } default { 6500 } }
                $partes = $null
                $divisivel = $nome -in 'TempUsuario','TestesGradle'
                if ($divisivel -and !$Atualizar -and $base.Partes -and $base.InicioLoteUtc) {
                    try {
                        $data = ([datetime]$base.InicioLoteUtc).ToUniversalTime()
                        if ($data -le $Agora -and $data -ge $Agora.AddMinutes(-35)) {
                            $partes = $base.Partes
                            $inicioLote = $data.ToString('o')
                        }
                    } catch { $partes = $null }
                }
                $bytes = Measure-SSDTrackArea $Pastas[$nome] ([math]::Min($limite, [int]$restante)) $partes
                if ($divisivel -and $script:detalheLeitura.Expirou -and $script:detalheLeitura.Partes.Count) {
                    $pendentes = $script:detalheLeitura.Partes.ToArray()
                    if (!$inicioLote) { $inicioLote = $Agora.ToString('o') }
                    $script:falhaArea = "Lote em andamento. Partes concluídas: $($pendentes.Count)"
                }
                $emLote = [bool]$script:detalheLeitura.Reutilizou
            }
            $valido = if ($null -ne $bytes) { $bytes } else { $base.UltimoValido }
            $hora = if ($null -ne $bytes) { $Agora.ToString('o') } else { $base.UltimoValidoUtc }
            [pscustomobject]@{
                Area = $nome; BytesLogicos = $bytes; Motivo = $script:falhaArea
                DuracaoMs = $orcamento.ElapsedMilliseconds - $inicioArea
                Partes = $pendentes; InicioLoteUtc = $inicioLote; EmLote = $emLote
                UltimoValido = $valido; UltimoValidoUtc = $hora
            }
        })
        if ($registrar) {
            $ignoradas = @()
            $cresceram = @(foreach ($medida in $medidas) {
                $base = $anterior.Areas | Where-Object Area -eq $medida.Area | Select-Object -First 1
                if ($medida.Area -eq 'BancadasGit' -or $medida.EmLote -or $base.EmLote -or
                    $null -eq $base.BytesLogicos -or $null -eq $medida.BytesLogicos) {
                    $ignoradas += $medida.Area
                    continue
                }
                $aumento = [long]$medida.BytesLogicos - [long]$base.BytesLogicos
                if ($aumento -ge 128MB) {
                    [pscustomobject]@{ Area = $medida.Area; AumentoLogicoGiB = ConvertTo-GiB $aumento }
                }
            })
            $ocorrencia = [pscustomobject]@{
                HorarioUtc = $Agora.ToString('o')
                ReferenciaUtc = $referencia.ToString('o')
                QuedaLivreGiB = ConvertTo-GiB ([long]$anterior.LivreBytes - $Livre)
                Areas = @($cresceram | Sort-Object AumentoLogicoGiB -Descending)
                AreasSemComparacao = $ignoradas
            }
        }
        $anterior = [pscustomobject]@{
            HorarioUtc = $Agora.ToString('o')
            LivreBytes = $Livre
            Areas = $medidas
        }
    }
    [pscustomobject]@{ MedicaoAreas = $anterior; UltimaQuedaPorArea = $ocorrencia; Novas = $medidas }
}

function Get-AvisoReTrim($Leitura, $Ultimo, [datetime]$Agora) {
    if (!$Leitura) { return }
    $problema = if ($Leitura.Falha) { $Leitura.Falha }
        elseif ($Leitura.Situacao -in 'AcaoIndisponivel','SemHistorico','Indisponivel','DataInvalida') {
            "Verifique o histórico e a tarefa ($($Leitura.Situacao))."
        } elseif ($Leitura.Atrasada) { 'Há 14 dias ou mais sem otimização confirmada.' }
    if (!$problema) { return }
    $mensagem = "SSD $($Leitura.Volume) ReTrim. $problema"
    $repetido = $Ultimo.Mensagem -eq $mensagem -and
        ([datetime]$Ultimo.HorarioUtc).ToUniversalTime() -gt $Agora.AddDays(-1) -and
        ([datetime]$Ultimo.HorarioUtc).ToUniversalTime() -le $Agora
    if ($repetido) { return $Ultimo }
    [pscustomobject]@{ Mensagem = $mensagem; HorarioUtc = $Agora.ToString('o') }
}

function Get-EstadoOtimizacao($Anterior, [datetime]$Agora) {
    if ($config.OtimizarSSD -isnot [bool] -or !$config.OtimizarSSD) { return $null }
    try {
        if ($Anterior.ReverUtc -and ([datetime]$Anterior.ConsultaUtc).ToUniversalTime() -le $Agora -and
            ([datetime]$Anterior.ReverUtc).ToUniversalTime() -gt $Agora -and
            ([datetime]$Anterior.ReverUtc).ToUniversalTime() -le $Agora.AddDays(1)) { return $Anterior }
        $arquivo = Join-Path $pastaInstalacao 'Otimizar-Unidade.ps1'
        $helper = Get-Item -LiteralPath $arquivo -Force -ErrorAction Stop
        if ($helper -isnot [IO.FileInfo] -or ($helper.Attributes -band $atributosIgnorados) -or
            !(Get-DirectorySemRedirecionamento $pastaInstalacao)) { throw 'Roteiro de otimização redirecionado.' }
        & $arquivo -Acao Verificar
    } catch {
        [pscustomobject]@{
            ConsultaUtc = $Agora.ToString('o'); ReverUtc = $Agora.AddDays(1).ToString('o')
            Situacao = 'Indisponivel'; Motivo = $_.Exception.Message
        }
    }
}
function Read-LimpezasGradle([string]$Caminho) {
    $raiz = Get-DirectorySemRedirecionamento $Caminho
    if (!$raiz) { return }
    $recentes = $raiz.EnumerateDirectories() | Where-Object {
        $_.Name -match '^[a-f0-9]{32}$' -and !($_.Attributes -band $atributosIgnorados)
    } | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 5
    foreach ($pasta in $recentes) {
        try {
            $arquivo = [IO.FileInfo]::new((Join-Path $pasta.FullName 'Execucao.json'))
            if (!$arquivo.Exists -or $arquivo.Length -gt 1MB -or ($arquivo.Attributes -band $atributosIgnorados)) { throw 'Registro indisponível.' }
            $r = [IO.File]::ReadAllText($arquivo.FullName) | ConvertFrom-Json
            if ($r.Pasta -cne $pasta.FullName -or !$r.Fim) { throw 'Registro incompleto.' }
            $limpeza = $r.Limpeza
            $situacao = if ($limpeza.Falha) { 'Bloqueada: confira as evidências' }
                elseif ($limpeza.ItensPendentes) { 'Pendente ao encerrar' }
                elseif ($limpeza.ArquivosRemovidos -gt 0) { 'Limpeza realizada' }
                elseif ($null -ne $limpeza.ArquivosRemovidos -and $limpeza.ArquivosRemovidos -eq 0) { 'Nenhum arquivo elegível' }
                else { 'Registro incompleto' }
            [pscustomobject]@{ HorarioUtc = ([datetime]$r.Fim).ToUniversalTime().ToString('o'); Origem = 'Fim do build';
                Situacao = $situacao; ArquivosRemovidos = [Nullable[long]]$limpeza.ArquivosRemovidos;
                BytesLogicosRemovidos = [Nullable[long]]$limpeza.BytesLogicosRemovidos; VariacaoLivreBytes = [Nullable[long]]$limpeza.VariacaoLivreBytes }
        } catch {
            [pscustomobject]@{ HorarioUtc = $pasta.LastWriteTimeUtc.ToString('o'); Origem = 'Gradle'; Situacao = 'Leitura incompleta ou rodada em curso' }
        }
    }
}

function Invoke-Verificacao([switch]$Instalacao) {
    $duracao = [Diagnostics.Stopwatch]::StartNew()
    $agora = [datetime]::UtcNow
    $antes = $volume.AvailableFreeSpace
    try { $estado = Read-Estado } catch { $estado = $null }
    $migrar = $estado.Esquema -ne 2
    $amostras = @($estado.Amostras | Where-Object {
        $_ -and ([datetime]$_.HorarioUtc).ToUniversalTime() -ge $agora.AddMinutes(-30)
    })
    $pico = ($amostras | Measure-Object -Property BytesLivres -Maximum).Maximum
    $queda = [long]0
    if ($null -ne $pico -and [long]$pico -gt $antes) {
        $queda = [long]$pico - $antes
    }

    $avds = @()
    $pastas = [ordered]@{
        WindowsUpdate = Join-Path $env:SystemRoot 'SoftwareDistribution\Download'
        TempUsuario = Join-Path $local 'Temp'
        BancadasGit = Join-Path $env:USERPROFILE '.codex\worktrees'
        TestesGradle = Join-Path $pastaInstalacao 'Testes-Gradle'
        AvdsIsolados = Join-Path $pastaInstalacao 'Avds-Descartaveis'
    }
    $packages = Get-DirectorySemRedirecionamento (Join-Path $local 'Packages')
    if ($packages) {
        $codex = @($packages.GetDirectories('OpenAI.Codex_*'))
        if ($codex.Count -eq 1) { $pastas.CacheCodex = Join-Path $codex[0].FullName 'LocalCache' }
    }
    # Uma só descoberta para medir e avaliar. Evita varrer árvores grandes em todo disparo.
    $retomar = $LimparQuickBoot -and $estado.CandidatosGiB -gt 0 -and !(Test-EmuladorAtivo)
    $analise = $antes -lt $limiteLimpeza -and ($retomar -or $migrar -or $Instalacao -or !$estado.UltimaAnaliseUtc -or
        ([datetime]$estado.UltimaAnaliseUtc).ToUniversalTime() -le $agora.AddMinutes(-15))
    $pendente = @($estado.MedicaoAreas.Areas | Where-Object { $_.Partes -or $_.Motivo -like 'Tempo esgotado*' }).Count -gt 0
    if ($migrar -or $analise -or $pendente -or !$estado.MedicaoAreas -or $queda -ge 2GB -or
        ([datetime]$estado.MedicaoAreas.HorarioUtc).ToUniversalTime() -gt $agora -or
        ([datetime]$estado.MedicaoAreas.HorarioUtc).ToUniversalTime() -le $agora.AddMinutes(-15)) {
        $avds = @(Find-Avd)
        foreach ($alvo in $avds) { $pastas[$alvo.Area] = $alvo.Pasta.FullName }
    }
    if ($migrar -and $estado) { $estado.PSObject.Properties.Remove('MedicaoAreas') }
    $ultimaAnalise = $estado.UltimaAnaliseUtc
    $ultimaLimpeza = $estado.UltimaLimpeza
    $estimativa = $estado.CandidatosGiB
    $adiamento = $estado.Adiamento
    $remocoes = @()
    if ($analise) {
        $adiamento = $null
        $antesDe = $agora - $idadeMinimaRam
        $candidatos = @(Find-RamQuickBoot $antesDe $avds | Sort-Object AlteradoUtc)
        $estimativa = ConvertTo-GiB (($candidatos | Measure-Object -Property Bytes -Sum).Sum)
        $ultimaAnalise = $agora.ToString('o')
        if ($LimparQuickBoot) {
            # Um emulador aberto adia a limpeza, mesmo se usar outra bancada.
            $emuladorAberto = Test-EmuladorAtivo
            if ($emuladorAberto -and $candidatos.Count) { $adiamento = 'Emulador ativo' }
            if (-not $emuladorAberto) {
                $remocoes = @(foreach ($candidato in $candidatos) {
                    if ($volume.AvailableFreeSpace -ge $limiteLimpeza) { break }
                    Remove-RamQuickBoot $candidato $antesDe
                })
            }
        }
    }

    $livre = $volume.AvailableFreeSpace
    $historico = @($estado.HistoricoLimpezas | Where-Object { $_ })
    if ($remocoes.Count -gt 0) {
        $restantes = @(Find-RamQuickBoot $antesDe $avds)
        $estimativa = ConvertTo-GiB (($restantes | Measure-Object -Property Bytes -Sum).Sum)
        $ultimaLimpeza = [pscustomobject]@{
            VariacaoLivreBytes = $livre - $antes
            HorarioUtc = $agora.ToString('o')
            VariacaoLivreGiB = ConvertTo-GiB ($livre - $antes)
            Arquivos = $remocoes
        }
        $historico += [pscustomobject]@{ HorarioUtc = $agora.ToString('o'); Origem = 'Quick Boot';
            Situacao = 'Limpeza realizada'; ArquivosRemovidos = $remocoes.Count; VariacaoLivreBytes = $livre - $antes }
    }
    $gradleAtivo = $config.RetomarGradle -is [bool] -and $config.RetomarGradle
    $gradle = $estado.UltimaRetomadaGradle
    $mudouGradle = $false
    if ($gradleAtivo -and !$Instalacao -and $analise -and $livre -lt $limiteLimpeza) {
        try {
            if (!(Get-DirectorySemRedirecionamento $pastaScripts)) { throw 'Pasta redirecionada.' }
            foreach ($nome in 'Executar-TesteGradle.ps1','Compartilhado.ps1','Retomar-Gradle.ps1') {
                $helper = Get-Item -LiteralPath (Join-Path $pastaScripts $nome) -Force
                if ($helper -isnot [IO.FileInfo] -or ($helper.Attributes -band $atributosIgnorados)) { throw 'Executor inválido.' }
            }
            $gradle = & (Join-Path $pastaScripts 'Executar-TesteGradle.ps1') -RetomarGradle -Dados $pastaInstalacao
            if (!$gradle.Situacao) { throw 'Sem resultado.' }
        } catch {
            $gradle = [pscustomobject]@{ HorarioUtc = $agora.ToString('o'); Situacao = 'Bloqueada: executor indisponível' }
        }
        $gradle | Add-Member -NotePropertyName Origem -NotePropertyValue 'Gradle'
        $mudouGradle = $gradle.ArquivosRemovidos -gt 0
        if ($gradle.Situacao -ne 'Sem pedidos elegíveis') { $historico += $gradle }
        $livre = $volume.AvailableFreeSpace
    }

    # Após limpar, a referência deve refletir a nova folga e as pastas já reduzidas.
    $loteGit = Measure-LoteGit $pastas.BancadasGit $estado.LoteGit $agora
    $rastreamento = Get-SSDTrackState $estado $agora $livre $queda $pastas -Atualizar:($remocoes.Count -gt 0 -or $mudouGradle) -LoteGit $loteGit

    $avisosBusca = if ($migrar -or $analise -or $rastreamento.Novas.Count) {
        @($script:falhasBusca)
    } else { @($estado.FalhasBusca) }

    if ($analise -and $estimativa -gt 0 -and $LimparQuickBoot -and !$adiamento) {
        $adiamento = if ($livre -ge $limiteLimpeza) { 'Margem atingida' } else { 'Trava ou revalidação pendente' }
    }
    $alerta = if ($livre -lt $limiteCritico) { 'Critico' }
             elseif ($livre -lt $limiteLimpeza) { 'Baixo' }
             elseif ($queda -ge $quedaRapida) { 'Queda rapida' }
             else { 'Normal' }
    $horasEntreAvisos = if ($alerta -eq 'Critico') { 2 } else { 12 }
    $ultimoAviso = $estado.UltimoAvisoUtc
    $avisar = $alerta -ne 'Normal' -and -not $Instalacao -and
        ($alerta -ne $estado.Situacao -or -not $ultimoAviso -or
         ([datetime]$ultimoAviso).ToUniversalTime() -lt $agora.AddHours(-$horasEntreAvisos))
    if ($avisar) { $ultimoAviso = $agora.ToString('o') }

    $otimizacao = Get-EstadoOtimizacao $estado.Otimizacao $agora
    $avisoSSD = Get-AvisoReTrim $otimizacao $estado.AvisoReTrim $agora
    $recentes = $estado.LimpezasGradle
    if ($rastreamento.Novas.Count) {
        try { $recentes = @(Read-LimpezasGradle $pastas.TestesGradle) } catch { $recentes = $null }
    }
    $resultado = [pscustomobject]@{
        HorarioUtc = $agora.ToString('o')
        Volume = $volume.Name
        LivreBytes = $livre
        LivreGiB = ConvertTo-GiB $livre
        Esquema = 2
        Otimizacao = $otimizacao
        AvisoReTrim = $avisoSSD
        LoteGit = $loteGit
        DuracaoMs = $duracao.ElapsedMilliseconds
        FalhasBusca = @(@($avisosBusca) + $script:falhasBusca | Where-Object { $_ } | Select-Object -Unique)
        HistoricoDiario = @(Update-Historico $estado $agora $livre $rastreamento.Novas)
        QuedaEmAte30MinGiB = ConvertTo-GiB $queda
        Situacao = $alerta
        LimpezaAtiva = [bool]$LimparQuickBoot
        RetomarGradle = $gradleAtivo
        UltimaRetomadaGradle = $gradle
        HistoricoLimpezas = @($historico | Select-Object -Last 20)
        LimpezasGradle = $recentes
        Adiamento = $adiamento
        CandidatosGiB = $estimativa
        UltimaAnaliseUtc = $ultimaAnalise
        UltimaLimpeza = $ultimaLimpeza
        MedicaoAreas = $rastreamento.MedicaoAreas
        UltimaQuedaPorArea = $rastreamento.UltimaQuedaPorArea
        UltimoAvisoUtc = $ultimoAviso
        Amostras = @($amostras | Select-Object -Last 11) + @(
            [pscustomobject]@{ HorarioUtc = $agora.ToString('o'); BytesLivres = $livre }
        )
    }
    Save-Estado $resultado
    if ($avisoSSD -and $avisoSSD.HorarioUtc -ne $estado.AvisoReTrim.HorarioUtc) {
        Send-Aviso $avisoSSD.Mensagem
    }
    if ($avisar) {
        $rotulo = @{ Critico = 'Crítico'; Baixo = 'Baixo'; 'Queda rapida' = 'Queda rápida' }[$alerta]
        $msg = '{0} {1:N1} GiB livres no {2}. Queda recente de {3:N1} GiB.' -f
            $rotulo, $resultado.LivreGiB, $volume.Name, $resultado.QuedaEmAte30MinGiB
        Send-Aviso $msg
    }
    $resultado | Select-Object -Property * -ExcludeProperty Amostras
}

function Install-Tarefa([string]$Origem) {
    $existente = Get-ScheduledTask -TaskPath '\' -TaskName $nomeTarefa -ErrorAction SilentlyContinue
    if ($existente) {
        throw 'Já existe uma tarefa com esse nome. Preserve a configuração existente.'
    }
    if (-not (Test-Path -LiteralPath $pastaInstalacao)) {
        $null = New-Item -ItemType Directory -Path $pastaInstalacao
    }
    if ($null -eq (Get-DirectorySemRedirecionamento $pastaInstalacao)) {
        throw 'A pasta da tarefa está redirecionada.'
    }
    if ((Get-Item -LiteralPath $scriptInstalado -Force -ErrorAction SilentlyContinue).Attributes -band $atributosIgnorados) {
        throw 'O arquivo de destino da tarefa está redirecionado.'
    }
    if ($config.RetomarGradle -is [bool] -and $config.RetomarGradle -and $Origem -ne $scriptInstalado) {
        foreach ($nome in 'Compartilhado.ps1','Executar-TesteGradle.ps1','Retomar-Gradle.ps1','Saidas-Isoladas.gradle') {
            $destino = Join-Path $pastaInstalacao $nome
            if (Test-Path -LiteralPath $destino) { throw "Confira o arquivo já instalado: $nome" }
            Copy-Item -LiteralPath (Join-Path $PSScriptRoot $nome) -Destination $destino
        }
    }
    if ($config.OtimizarSSD -eq $true -and $Origem -ne $scriptInstalado) {
        $destino = Join-Path $pastaInstalacao 'Otimizar-Unidade.ps1'
        if (Test-Path -LiteralPath $destino) { throw 'Confira o roteiro de otimização já instalado.' }
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'Otimizar-Unidade.ps1') -Destination $destino
    }
    if ($Origem -ne $scriptInstalado) {
        if (Test-Path -LiteralPath $scriptInstalado) { throw 'Instalação existente. Faça backup antes de atualizar.' }
        Copy-Item -LiteralPath $Origem -Destination $scriptInstalado
    }

    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $inicio = (Get-Date).AddMinutes(5).ToString('yyyy-MM-ddTHH:mm:ss')
    $executavel = Join-Path $pastaInstalacao 'Iniciar-Gerenciador-Espaco-SSD.exe'
    if (Test-Path -LiteralPath $executavel) { throw 'Iniciador existente. Confira a instalação.' }
    $fonte = Join-Path $PSScriptRoot 'Iniciar-Gerenciador-Espaco-SSD.cs'
    $csc = Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
    & $csc /nologo /target:winexe /platform:x64 "/out:$executavel" $fonte
    if ($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath $executavel -PathType Leaf)) {
        throw 'Falha ao compilar o iniciador sem console.'
    }
    $argumentos = if ($LimparQuickBoot) { '-LimparQuickBoot' } else { '' }
    $xml = @"
<Task version="1.3" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo><Description>$descricaoTarefa</Description></RegistrationInfo>
  <Triggers>
    <TimeTrigger><Repetition><Interval>PT5M</Interval></Repetition><StartBoundary>$inicio</StartBoundary><Enabled>true</Enabled></TimeTrigger>
    <LogonTrigger><Enabled>true</Enabled><UserId>$sid</UserId></LogonTrigger>
  </Triggers>
  <Principals><Principal id="Conta"><UserId>$sid</UserId><LogonType>InteractiveToken</LogonType><RunLevel>LeastPrivilege</RunLevel></Principal></Principals>
  <Settings>
    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <StartWhenAvailable>true</StartWhenAvailable>
    <ExecutionTimeLimit>PT3M</ExecutionTimeLimit>
  </Settings>
  <Actions Context="Conta"><Exec>
    <Command>$([Security.SecurityElement]::Escape($executavel))</Command>
    <Arguments>$([Security.SecurityElement]::Escape($argumentos))</Arguments>
  </Exec></Actions>
</Task>
"@
    $tarefa = Register-ScheduledTask -TaskName $nomeTarefa -TaskPath '\' -Xml $xml
    $info = Get-ScheduledTaskInfo -InputObject $tarefa
    [pscustomobject]@{
        Tarefa = $tarefa.TaskName
        Estado = [string]$tarefa.State
        ProximaVerificacao = $info.NextRunTime
        Registro = $arquivoEstado
        PrimeiraVerificacao = Invoke-Verificacao -Instalacao
    } | ConvertTo-Json -Depth 7
}

# Uso interno pelo executor da bancada persistente, sem disparar a tarefa.
if ($MyInvocation.InvocationName -eq '.') { return }

switch ($Acao) {
    'Simular' {
        $avds = @(Find-Avd)
        $candidatos = @(Find-RamQuickBoot ([datetime]::UtcNow - $idadeMinimaRam) $avds)
        [pscustomobject]@{
            Volume = $volume.Name
            Avds = @($avds | ForEach-Object { $_.Area })
            FalhasBusca = $script:falhasBusca
            LivreGiB = ConvertTo-GiB $volume.AvailableFreeSpace
            CandidatosGiB = ConvertTo-GiB (($candidatos | Measure-Object -Property Bytes -Sum).Sum)
            Arquivos = @(foreach ($item in $candidatos) {
                [pscustomobject]@{
                    Laboratorio = $item.Laboratorio
                    Avd = [IO.Path]::GetFileName($item.Avd)
                    GiB = ConvertTo-GiB $item.Bytes
                    AlteradoUtc = $item.AlteradoUtc.ToString('o')
                }
            })
        } | ConvertTo-Json -Depth 5
    }
    'Instalar' { Install-Tarefa $PSCommandPath }
    'Executar' { Invoke-Verificacao | ConvertTo-Json -Depth 6 }
    'Status' {
        $estado = Read-Estado
        if ($null -eq $estado) { Write-Output 'Nenhuma verificação registrada.' }
        else {
            $agora = [datetime]::UtcNow
            $desatualizado = $true
            try {
                $medicao = ([datetime]$estado.HorarioUtc).ToUniversalTime()
                $desatualizado = $medicao -lt $agora.AddMinutes(-10) -or $medicao -gt $agora
            } catch {
                # Datas ausentes ou inválidas não servem como leitura atual.
            }
            $estado | Select-Object -Property *, @{n='RegistroDesatualizado';e={$desatualizado}} -ExcludeProperty Amostras |
                ConvertTo-Json -Depth 6
        }
    }
    'Desinstalar' {
        $tarefa = Get-ScheduledTask -TaskPath '\' -TaskName $nomeTarefa -ErrorAction SilentlyContinue
        if ($tarefa -and $tarefa.Actions.Count -eq 1 -and
            $tarefa.Actions[0].Execute -eq (Join-Path $pastaInstalacao 'Iniciar-Gerenciador-Espaco-SSD.exe')) {
            Unregister-ScheduledTask -InputObject $tarefa -Confirm:$false
        }
    }
}
