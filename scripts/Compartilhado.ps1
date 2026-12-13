#requires -Version 5.1

function Get-CaminhoLocal([string]$Caminho) {
    if (-not [IO.Path]::IsPathRooted($Caminho)) {
        $Caminho = Join-Path (Get-Location).ProviderPath $Caminho
    }
    $path = [IO.Path]::GetFullPath($Caminho)
    if ([IO.Path]::GetPathRoot($path) -notmatch '^[A-Za-z]:\\$') {
        throw "Use um volume local com letra de unidade. Caminho: $Caminho"
    }

    $redirecionado = [IO.FileAttributes]::ReparsePoint -bor [IO.FileAttributes]::Offline
    for ($atual = $path; $atual; $atual = [IO.Path]::GetDirectoryName($atual)) {
        try {
            if ([IO.File]::GetAttributes($atual) -band $redirecionado) {
                throw "Caminho redirecionado ou offline: $atual"
            }
        } catch [IO.FileNotFoundException] {
            continue
        } catch [IO.DirectoryNotFoundException] {
            continue
        }
    }
    return $path
}

function Get-VolumeDasSaidas([string[]]$Caminhos) {
    @($Caminhos + "$($env:SystemDrive)\" |
        Where-Object { $_ } |
        ForEach-Object { [IO.Path]::GetPathRoot((Get-CaminhoLocal $_)).ToUpperInvariant() } |
        Sort-Object -Unique)
}

function Get-MedicaoDeReserva([string]$Volume, [long]$LivreBytes, [long]$MargemBytes, [long]$PicoBytes) {
    $necessario = $MargemBytes + $PicoBytes
    [pscustomobject]@{
        Volume = $Volume
        LivreBytes = $LivreBytes
        MargemBytes = $MargemBytes
        PicoBytes = $PicoBytes
        NecessarioBytes = $necessario
        Liberado = $LivreBytes -ge $necessario
    }
}

function Get-PlanoDeEspaco([string[]]$Volumes, [int]$MargemGiB, [int]$PicoGiB) {
    foreach ($volume in $Volumes) {
        $unidade = [IO.DriveInfo]::new($volume)
        if (-not $unidade.IsReady -or $unidade.DriveType -ne [IO.DriveType]::Fixed) {
            throw "O volume precisa ser local, fixo e estar disponível: $volume"
        }
        Get-MedicaoDeReserva $volume $unidade.AvailableFreeSpace ($MargemGiB * 1GB) ($PicoGiB * 1GB)
    }
}

function Exit-ReservaDeEspaco($Travas) {
    foreach ($trava in $Travas) {
        try { $trava.ReleaseMutex() } finally { $trava.Dispose() }
    }
}

function Test-ReTrimEmCurso {
    # A reserva do monitor cobre o pedido. Os executores conferem a fila e o
    # processo depois de obter a mesma trava, inclusive após reinício do monitor.
    if (Get-Process -Name defrag -ErrorAction SilentlyContinue) { return $true }
    $servico = New-Object -ComObject Schedule.Service
    $servico.Connect()
    $raiz = $servico.GetFolder('\')
    try { $tarefa = $raiz.GetTask('Playbook SSD - ReTrim') }
    catch [IO.FileNotFoundException] { return $false }
    # TASK_STATE_QUEUED e TASK_STATE_RUNNING.
    return $tarefa.State -in 2,4
}

function Enter-ReservaDeEspaco([string[]]$Volumes, [int]$MargemGiB, [int]$PicoGiB) {
    $travas = [Collections.Generic.List[Threading.Mutex]]::new()
    try {
        foreach ($volume in $Volumes) {
            $trava = [Threading.Mutex]::new($false, "Global\PlaybookEspacoWindows-$($volume[0])")
            try {
                $adquirida = $trava.WaitOne(0)
            } catch [Threading.AbandonedMutexException] {
                $adquirida = $true
            } catch {
                $trava.Dispose()
                throw
            }
            if (-not $adquirida) {
                $trava.Dispose()
                throw "Outra rodada gerenciada já usa o volume $volume."
            }
            $travas.Add($trava)
            if ($volume[0] -eq $env:SystemDrive[0] -and (Test-ReTrimEmCurso)) {
                throw "Otimização da unidade em andamento. Aguarde a conclusão antes de iniciar a rodada."
            }
        }
        $medicoes = @(Get-PlanoDeEspaco $Volumes $MargemGiB $PicoGiB)
        foreach ($m in $medicoes) {
            if (-not $m.Liberado) {
                $livre = [math]::Round($m.LivreBytes / 1GB, 2)
                throw "Espaço insuficiente em $($m.Volume). Livres $livre GiB. Necessários $($MargemGiB + $PicoGiB) GiB ($MargemGiB de margem e $PicoGiB para a rodada)."
            }
        }
        return [pscustomobject]@{ Travas = $travas; Volumes = $medicoes }
    } catch {
        Exit-ReservaDeEspaco $travas
        throw
    }
}

function Get-CaminhoDeEvidencia([string]$Raiz, [string]$Relativo) {
    if (-not $Relativo -or $Relativo -match '[:*?]' -or [IO.Path]::IsPathRooted($Relativo) -or
        ($Relativo -split '[/\\]' | Where-Object { $_ -in '..', '.', '' })) {
        throw "Use um caminho literal relativo à pasta de evidências: $Relativo"
    }
    $path = Get-CaminhoLocal (Join-Path $Raiz $Relativo)
    if (-not $path.StartsWith($Raiz + '\', [StringComparison]::OrdinalIgnoreCase)) {
        throw "Evidência fora da pasta da execução: $Relativo"
    }
    return $path
}

function Read-Evidencia([string]$Arquivo, [string]$Nome, [switch]$PermitirVazio) {
    $path = Get-CaminhoLocal $Arquivo
    if ((Get-Item -LiteralPath $path) -isnot [IO.FileInfo]) {
        throw "Evidência precisa ser um arquivo: $Nome"
    }
    $file = [IO.File]::Open($path, 'Open', 'Read', 'Read')
    try {
        if ($file.Length -eq 0 -and -not $PermitirVazio) {
            throw "Arquivo de evidência vazio: $Nome"
        }
        $sha = [Security.Cryptography.SHA256]::Create()
        try {
            [pscustomobject]@{
                Arquivo = $Nome
                Bytes = $file.Length
                Sha256 = [BitConverter]::ToString($sha.ComputeHash($file)).Replace('-', '')
            }
        } finally { $sha.Dispose() }
    } finally { $file.Dispose() }
}

function Save-Registro([string]$Arquivo, $Dados) {
    $temporario = "$Arquivo.$([guid]::NewGuid().ToString('N')).tmp"
    [IO.File]::WriteAllText($temporario, ($Dados | ConvertTo-Json -Depth 12), [Text.UTF8Encoding]::new($false))
    if ([IO.File]::Exists($Arquivo)) {
        [IO.File]::Replace($temporario, $Arquivo, [NullString]::Value)
    } else {
        [IO.File]::Move($temporario, $Arquivo)
    }
}
