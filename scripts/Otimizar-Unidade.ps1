#requires -Version 5.1
<#
.SYNOPSIS
Instala ou remove a ação nativa de ReTrim do volume do Windows.
Apenas a instalação e a remoção exigem elevação na mesma conta do monitor.
#>
[CmdletBinding()]
param(
    [ValidateSet('Consultar','Verificar','Instalar','Remover')][string]$Acao = 'Consultar'
)
$ErrorActionPreference = 'Stop'
$nome = 'Playbook SSD - ReTrim'
$unidade = $env:SystemDrive
$binario = Join-Path ([Environment]::SystemDirectory) 'defrag.exe'
$descricao = 'Playbook SSD v1 - ReTrim do sistema sob demanda pelo monitor.'
if ($unidade -notmatch '^[A-Za-z]:$') { throw 'Volume do sistema inválido.' }

function Test-TarefaReTrim($Definicao) {
    $acaoUnica = @($Definicao.Actions)
    $conta = $Definicao.Principal.UserId
    if ($conta -ne 'S-1-5-18') {
        try {
            $conta = [Security.Principal.NTAccount]::new($conta).Translate([Security.Principal.SecurityIdentifier]).Value
        } catch { return $false }
    }
    return ($Definicao.Description -ceq $descricao -and
        $conta -eq 'S-1-5-18' -and $Definicao.Principal.LogonType -eq 'ServiceAccount' -and
        $acaoUnica.Count -eq 1 -and $acaoUnica[0].Execute -ieq $binario -and
        $acaoUnica[0].Arguments -ceq "$unidade /L" -and
        !$acaoUnica[0].WorkingDirectory -and !($Definicao.Triggers) -and
        $Definicao.Settings.AllowDemandStart -and $Definicao.Settings.DisallowStartIfOnBatteries -and
        $Definicao.Settings.StopIfGoingOnBatteries -and
        $Definicao.Settings.ExecutionTimeLimit -eq 'PT30M' -and
        $Definicao.Settings.MultipleInstances -eq 'IgnoreNew')
}


function Get-DataReTrim($Eventos, [string]$Volume, [datetime]$Agora) {
    $fim = '\(' + [regex]::Escape($Volume) + '\)\s*$'
    foreach ($evento in $Eventos) {
        if ($evento.Id -ne 258 -or $evento.Properties.Count -lt 2) { continue }
        $operacao = ([string]$evento.Properties[0].Value).Trim()
        if ($operacao -notin 'otimizar novamente','retrim','re-trim') { continue }
        if ([string]$evento.Properties[1].Value -notmatch $fim) { continue }
        $hora = $evento.TimeCreated.ToUniversalTime()
        if ($hora -le $Agora) { return $hora }
    }
}

function Get-PlanoReTrim([datetime]$Agora, $Sucesso, $Tentativa, [bool]$Nativa, [bool]$Disponivel) {
    if ($Nativa) { return 'GerenciadoPeloWindows' }
    if (!$Disponivel) { return 'AcaoIndisponivel' }
    if ($null -eq $Sucesso) { return 'SemHistorico' }
    if ($Sucesso -gt $Agora) { return 'DataInvalida' }
    if ($Sucesso -gt $Agora.AddDays(-7)) { return 'EmDia' }
    if ($Tentativa -and $Tentativa -gt $Agora.AddDays(-1)) { return 'AguardarConfirmacao' }
    if ($Sucesso -le $Agora.AddDays(-14)) { return 'Recuperar' }
    return 'Otimizar'
}

function Get-ImpedimentoReTrim {
    if (Get-Process -ErrorAction Stop | Where-Object {
        $_.ProcessName -match '^(emulator|qemu-system-.*|qemu-kvm|defrag|MSBuild|ninja|cmake|gradle|vstest.console|dotnet)$'
    } | Select-Object -First 1) { return 'Processo ativo' }
    # Um daemon Java pode estar ocioso. O cliente Gradle ou uma JVM sem identificação adia.
    foreach ($jvm in (Get-CimInstance Win32_Process -Filter "Name='java.exe' OR Name='javaw.exe'")) {
        if ($jvm.CommandLine -notmatch 'org\.gradle\.launcher\.daemon\.bootstrap\.GradleDaemon|org\.jetbrains\.kotlin\.daemon\.KotlinCompileDaemon') {
            return 'Build ou JVM não identificada'
        }
    }
    Add-Type -AssemblyName System.Windows.Forms
    if ([Windows.Forms.SystemInformation]::PowerStatus.PowerLineStatus -ne 'Online') { return 'Sem alimentação externa confirmada' }
    $letra = $unidade.Substring(0,1)
    $disco = @(Get-Partition -DriveLetter $letra | Get-Disk)
    $fisico = @(Get-PhysicalDisk | Where-Object { $_.DeviceId -eq [string]$disco[0].Number })
    if ($disco.Count -ne 1 -or $fisico.Count -ne 1 -or $fisico[0].MediaType -ne 'SSD' -or
        $fisico[0].HealthStatus -ne 'Healthy' -or $disco[0].BusType -notin 'NVMe','SATA','ATA' -or
        (Get-Volume -DriveLetter $letra).FileSystem -ne 'NTFS') { return 'SSD NTFS saudável não confirmado' }
    $politica = Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem'
    if ($null -eq $politica.DisableDeleteNotification -or $politica.DisableDeleteNotification -ne 0) {
        return 'TRIM não confirmado'
    }
}

function Get-VerificacaoReTrim([switch]$Solicitar) {
    $agora = [datetime]::UtcNow
    $r = [ordered]@{
        ConsultaUtc = $agora.ToString('o'); Volume = $unidade; Situacao = 'Indisponivel'
        Nativa = $null; Acao = $null; UltimoSucessoUtc = $null; UltimaTentativaUtc = $null
        ResultadoTarefa = $null; Falha = $null; Atrasada = $null; Motivo = $null
        ReverUtc = $agora.AddDays(1).ToString('o')
    }
    try {
        $nativa = Get-ScheduledTask -TaskPath '\Microsoft\Windows\Defrag\' -TaskName 'ScheduledDefrag'
        $r.Nativa = [string]$nativa.State
        $tarefa = Get-ScheduledTask -TaskPath '\' -TaskName $nome -ErrorAction SilentlyContinue
        $ok = $false
        if ($tarefa) {
            $r.Acao = [string]$tarefa.State
            $confere = Test-TarefaReTrim $tarefa
            if (!$confere) { $r.Motivo = 'A definição da ação foi alterada.' }
            $ok = $confere -and $tarefa.State -eq 'Ready'
        } else { $r.Acao = 'Ausente ou sem acesso' }
        $tentativa = $null
        if ($ok) {
            $info = Get-ScheduledTaskInfo -InputObject $tarefa
            if ($info.LastRunTime.Year -ge 2000) {
                $tentativa = $info.LastRunTime.ToUniversalTime()
                $r.UltimaTentativaUtc = $tentativa.ToString('o')
                $r.ResultadoTarefa = $info.LastTaskResult
            }
        }
        $eventos = @(Get-WinEvent -FilterHashtable @{
            LogName='Application'; ProviderName='Microsoft-Windows-Defrag'; Id=258
        } -MaxEvents 256)
        $sucesso = Get-DataReTrim $eventos $unidade $agora
        if ($sucesso) {
            $r.UltimoSucessoUtc = $sucesso.ToString('o')
            $r.Atrasada = $sucesso -le $agora.AddDays(-14)
        }
        $r.Situacao = Get-PlanoReTrim $agora $sucesso $tentativa ($nativa.State -ne 'Disabled') $ok
        if ($tentativa -and (!$sucesso -or $tentativa -gt $sucesso)) {
            if ($r.ResultadoTarefa -ne 0) {
                $r.Falha = "O Agendador devolveu código $($r.ResultadoTarefa) no último ReTrim."
            } elseif ($tentativa -le $agora.AddMinutes(-30)) {
                $r.Falha = 'Sem evento de confirmação do volume após o ReTrim.'
            }
            if ($r.Situacao -eq 'AguardarConfirmacao') {
                if ($r.Falha) {
                    $r.Situacao = 'Falha'
                    $r.ReverUtc = $tentativa.AddDays(1).ToString('o')
                } else { $r.ReverUtc = $tentativa.AddMinutes(30).ToString('o') }
            }
        }
        if ($r.Acao -in 'Running','Queued' -and $confere) {
            $r.Situacao = 'EmExecucao'
            $r.ReverUtc = $agora.AddMinutes(5).ToString('o')
        }
        if ($r.Situacao -eq 'EmDia') {
            $r.ReverUtc = ([datetime](@($agora.AddDays(1),$sucesso.AddDays(7)) | Sort-Object | Select-Object -First 1)).ToString('o')
        }
        if ($Solicitar -and $r.Situacao -in 'Otimizar','Recuperar') {
            $trava = [Threading.Mutex]::new($false, "Global\PlaybookEspacoWindows-$($unidade[0])")
            $adquirida = $false
            try {
                try { $adquirida = $trava.WaitOne(0) } catch [Threading.AbandonedMutexException] { $adquirida = $true }
                $impedimento = if (!$adquirida) { 'Rodada gerenciada' } else { Get-ImpedimentoReTrim }
                if ($impedimento) {
                    $r.Situacao = 'Adiada'
                    $r.Motivo = $impedimento
                    $r.ReverUtc = $agora.AddHours(2).ToString('o')
                } else {
                    Start-ScheduledTask -InputObject $tarefa
                    $r.Situacao = 'Solicitada'
                    $r.ReverUtc = $agora.AddMinutes(30).ToString('o')
                }
            } finally {
                if ($adquirida) { $trava.ReleaseMutex() }
                $trava.Dispose()
            }
        }
    } catch {
        $r.Situacao = 'Indisponivel'
        $r.Motivo = $_.Exception.Message
    }
    [pscustomobject]$r
}

if ($MyInvocation.InvocationName -eq '.') { return }
if ($Acao -in 'Consultar','Verificar') {
    Get-VerificacaoReTrim -Solicitar:($Acao -eq 'Verificar')
    return
}

$identidade = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = [Security.Principal.WindowsPrincipal]::new($identidade)
if (!$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Abra o PowerShell como administrador na conta do monitor.'
}
if ($Acao -eq 'Remover') {
    $tarefa = Get-ScheduledTask -TaskName $nome -TaskPath '\'
    if (!(Test-TarefaReTrim $tarefa) -or $tarefa.State -in 'Running','Queued') {
        throw 'Tarefa diferente ou em uso. Confira a definição.'
    }
    Unregister-ScheduledTask -TaskName $nome -TaskPath '\' -Confirm:$false
    return
}
if ((Get-AuthenticodeSignature -FilePath $binario).Status -ne 'Valid') {
    throw 'Assinatura do otimizador do Windows não confirmada.'
}
$servico = New-Object -ComObject Schedule.Service
$servico.Connect()
$raiz = $servico.GetFolder('\')
$def = $servico.NewTask(0)
$def.RegistrationInfo.Description = $descricao
$def.Principal.UserId = 'SYSTEM'
$def.Principal.LogonType = 5
$def.Settings.Enabled = $true
$def.Settings.AllowDemandStart = $true
$def.Settings.DisallowStartIfOnBatteries = $true
$def.Settings.StopIfGoingOnBatteries = $true
$def.Settings.ExecutionTimeLimit = 'PT30M'
$def.Settings.MultipleInstances = 2
$acaoNativa = $def.Actions.Create(0)
$acaoNativa.Path = $binario
$acaoNativa.Arguments = "$unidade /L"
# A conta do monitor pode ler e iniciar. Só administradores e SYSTEM podem editar.
# Nenhum script, arquivo do usuário ou parâmetro de chamada é executado com elevação.
$sid = $identidade.User.Value
$acl = "D:P(A;;FA;;;SY)(A;;FA;;;BA)(A;;GRGX;;;$sid)"
# TASK_CREATE recusa substituir tarefas existentes. Não há gatilho concorrente.
$null = $raiz.RegisterTaskDefinition($nome, $def, 2, 'SYSTEM', $null, 5, $acl)
$tarefa = Get-ScheduledTask -TaskPath '\' -TaskName $nome
if (!(Test-TarefaReTrim $tarefa)) { throw 'Confira a ação registrada antes de ativar o monitor.' }
$tarefa | Select-Object TaskName,State
