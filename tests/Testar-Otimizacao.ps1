#requires -Version 5.1
$ErrorActionPreference = 'Stop'
$scripts = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts'
. (Join-Path $scripts 'Otimizar-Unidade.ps1')
function Confirmar([bool]$Valido, [string]$Falha) { if (!$Valido) { throw $Falha } }
$agora = [datetime]::UtcNow
function Novo-Evento([string]$Tipo,[string]$Alvo,[int]$Dias) {
    [pscustomobject]@{
        Id = 258; TimeCreated = $agora.AddDays(-$Dias)
        Properties = @([pscustomobject]@{ Value=$Tipo },[pscustomobject]@{ Value=$Alvo })
    }
}
$lista = @(
    Novo-Evento 'reduzir' 'Computador (C:)' 1
    Novo-Evento 'retrim' 'Disco (D:)' 1
    Novo-Evento 'otimizar novamente' 'Computador (C:)' 7
)
Confirmar ((Get-DataReTrim $lista 'C:' $agora) -eq $agora.AddDays(-7)) 'Evento ou volume incorreto.'
Confirmar ((Get-PlanoReTrim $agora $null $null $false $true) -eq 'SemHistorico') 'Sem histórico.'
Confirmar ((Get-PlanoReTrim $agora $agora.AddDays(-6) $null $false $true) -eq 'EmDia') 'Repetição precoce.'
Confirmar ((Get-PlanoReTrim $agora $agora.AddDays(-7) $null $false $true) -eq 'Otimizar') 'Sete dias.'
Confirmar ((Get-PlanoReTrim $agora $agora.AddDays(-14) $null $false $true) -eq 'Recuperar') 'Quatorze dias.'
Confirmar ((Get-PlanoReTrim $agora $agora.AddDays(-15) $agora.AddHours(-2) $false $true) -eq 'AguardarConfirmacao') 'Limite de retentativas.'
Confirmar ((Get-PlanoReTrim $agora $agora.AddDays(-15) $null $true $true) -eq 'GerenciadoPeloWindows') 'Agendamento duplicado.'
Confirmar ((Get-PlanoReTrim $agora $agora.AddDays(-15) $null $false $false) -eq 'AcaoIndisponivel') 'Ação inválida.'

# Toda a interação com o Agendador e com os eventos é simulada.
$script:chamadas = 0
$script:ocupado = $true
$script:fake = [pscustomobject]@{
    State='Ready'; Description=$descricao; Triggers=@()
    Principal=[pscustomobject]@{ UserId='S-1-5-18'; LogonType='ServiceAccount' }
    Actions=@([pscustomobject]@{ Execute=$binario; Arguments="$unidade /L" })
    Settings=[pscustomobject]@{ AllowDemandStart=$true; DisallowStartIfOnBatteries=$true }
}
$script:fake.Principal.UserId = [Security.Principal.SecurityIdentifier]::new('S-1-5-18').Translate([Security.Principal.NTAccount]).Value
Confirmar (Test-TarefaReTrim $script:fake) 'Conta SYSTEM localizada.'
$script:fake.Principal.UserId = 'S-1-5-18'
function Get-ScheduledTask($TaskName, $TaskPath, $ErrorAction) {
    if ($TaskName -eq 'ScheduledDefrag') { return [pscustomobject]@{State='Disabled'} }
    return $script:fake
}
function Get-ScheduledTaskInfo($InputObject) { [pscustomobject]@{ LastRunTime=[datetime]'1999-11-30' } }
function Get-WinEvent($FilterHashtable,$MaxEvents) { Novo-Evento 'retrim' "SSD ($unidade)" 15 }
function Get-ImpedimentoReTrim { if ($script:ocupado) { 'Build ativo' } }
function Start-ScheduledTask($InputObject) { $script:chamadas++ }

# Não disputar a reserva de nenhum volume real.
$unidade = '_TESTE:'
$script:fake.Actions[0].Arguments = "$unidade /L"
$r = Get-VerificacaoReTrim
Confirmar ($r.Atrasada -and $r.Situacao -eq 'Recuperar' -and !$script:chamadas) 'Consulta com efeito externo.'
$r = Get-VerificacaoReTrim -Solicitar
Confirmar ($r.Situacao -eq 'Adiada' -and !$script:chamadas) 'Disputa com build.'
$script:ocupado = $false
$r = Get-VerificacaoReTrim -Solicitar
Confirmar ($r.Situacao -eq 'Solicitada' -and $script:chamadas -eq 1 -and $r.Atrasada) 'Pedido marcado como sucesso.'
$script:fake.Actions[0].Arguments = 'C: /D'
$r = Get-VerificacaoReTrim -Solicitar
Confirmar ($r.Situacao -eq 'AcaoIndisponivel' -and $script:chamadas -eq 1) 'Aceitou argumento diferente.'
'Eventos, janelas, adiamento, recuperação e ação fixa verificados sem otimizar o volume.'
