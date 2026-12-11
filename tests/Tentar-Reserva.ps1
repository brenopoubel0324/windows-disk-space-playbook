param([string]$Destino, [string]$Compartilhado)
$ErrorActionPreference = 'Stop'
. $Compartilhado
try {
    $reserva = Enter-ReservaDeEspaco (Get-VolumeDasSaidas @($Destino)) 1 1
    Exit-ReservaDeEspaco $reserva.Travas
    exit 0
} catch {
    if ($_.Exception.Message -like 'Outra rodada gerenciada*') { exit 8 }
    throw
}
