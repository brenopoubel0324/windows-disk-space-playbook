using System.Globalization;

namespace DiskMargin;

public static class Display
{
    private static readonly CultureInfo Br = CultureInfo.GetCultureInfo("pt-BR");
    public static string Size(decimal? gib) => gib is >= 0 ? gib.Value.ToString("N2", Br) + " GiB" : "indisponível";
    public static string Bytes(long? bytes) => Size(bytes / (decimal)DiskPlan.GiB);
    public static string Delta(long bytes) => (bytes / (decimal)DiskPlan.GiB).ToString("+#,##0.00;-#,##0.00;0.00", Br) + " GiB";
    public static string Time(DateTimeOffset? value) => value?.ToLocalTime().ToString("dd/MM/yyyy HH:mm", Br) ?? "sem horário válido";

    public static string Age(DateTimeOffset? value, DateTimeOffset now, int minutes = 10)
    {
        if (!value.HasValue) return "sem horário válido";
        if (value > now) return $"data futura · {Time(value)}";
        return (now - value > TimeSpan.FromMinutes(minutes) ? "desatualizado · " : "") + Time(value);
    }

    public static string TrimAge(TrimStatus trim, DateTimeOffset now)
    {
        if (trim.ConsultaUtc <= now && trim.ReverUtc <= now)
            return $"desatualizada · {Time(trim.ConsultaUtc)}";
        return Age(trim.ConsultaUtc, now, 1440);
    }

    public static string TrimReport(TrimStatus? trim, DateTimeOffset now)
    {
        if (trim is null) return "Sem consulta registrada pelo monitor.";
        var lines = new List<string> { $"{Name(trim.Situacao)} · consulta {TrimAge(trim, now)}" };
        if (!string.IsNullOrWhiteSpace(trim.Falha)) lines.Add($"Falha registrada · {trim.Falha}");
        if (trim.Atrasada == true) lines.Add("Manutenção atrasada · 14 dias ou mais sem confirmação na data da consulta.");
        if (!string.IsNullOrWhiteSpace(trim.Motivo)) lines.Add($"Motivo · {trim.Motivo}");
        lines.Add(trim.UltimoSucessoUtc is { } success && success <= now
            ? $"Última confirmação em {Time(success)}" : "Sem sucesso confirmado");
        return string.Join("\n", lines);
    }

    public static string Name(string? key) => key switch
    {
        MonitorState.Free => "Espaço livre",
        "TempUsuario" => "Temporários do usuário",
        "BancadasGit" => "Bancadas Git",
        "TestesGradle" => "Testes Gradle",
        "CacheCodex" => "Cache do Codex",
        "WindowsUpdate" => "Windows Update",
        "AvdsIsolados" => "AVDs isolados",
        "Critico" => "Crítico",
        "Queda rapida" => "Queda rápida",
        "Indisponivel" => "Indisponível",
        "EmDia" => "Em dia",
        "GerenciadoPeloWindows" => "Gerenciado pelo Windows",
        "AcaoIndisponivel" => "Ação indisponível",
        "DataInvalida" => "Data inválida",
        "SemHistorico" => "Sem histórico",
        "EmExecucao" => "Em execução",
        "AguardarConfirmacao" or "Solicitada" => "Aguardando confirmação",
        _ => key ?? "indisponível"
    };

    public static string AreaValue(AreaEntry a)
    {
        if (a.BytesLogicos >= 0)
            return Bytes(a.BytesLogicos) + (a.EmLote ? $" · lote iniciado em {Time(a.InicioLoteUtc)}" : "");
        var last = a.UltimoValido >= 0 ? $" · última válida {Bytes(a.UltimoValido)} em {Time(a.UltimoValidoUtc)}" : "";
        return $"Incompleta · {a.Motivo ?? "sem leitura"}{last}";
    }

    public static string MarginResult(long balance)
    {
        if (balance == 0) return "Margem exata, sem folga";
        var n = Math.Abs(balance);
        var amount = n == 1 ? "1 byte" : n < DiskPlan.GiB / 100 ? n.ToString("N0", Br) + " bytes" : Bytes(n);
        return (balance < 0 ? "Déficit de " : "Folga de ") + amount;
    }

    public static string PlanResult(DiskPlan[] plans)
    {
        var limit = plans.MinBy(p => p.Balance);
        if (limit == null) return "Sem medição disponível.";
        var status = limit.Balance < 0 ? "Espaço insuficiente" : "Espaço suficiente";
        return $"{status} · {limit.Volume} · {MarginResult(limit.Balance)}";
    }

    public static string DropReport(MonitorState? state, DateTimeOffset now)
    {
        if (state == null) return "Registro indisponível. Atualize a visão geral.";
        var lines = new List<string>
        {
            $"{state.Volume} · Queda em até 30 min · {Size(state.QuedaEmAte30MinGiB)} · {Age(state.HorarioUtc, now)}"
        };
        var d = state.UltimaQuedaPorArea;
        if (d == null)
            lines.Add("Sem comparação por área registrada.");
        else if (d.HorarioUtc is not { } end || end > now || end > state.HorarioUtc ||
                 d.ReferenciaUtc >= end || d.QuedaLivreGiB is not > 0)
            lines.Add("Comparação por área inválida. Atualize o registro.");
        else
        {
            var start = d.ReferenciaUtc.HasValue ? Time(d.ReferenciaUtc) : "início indisponível";
            lines.Add($"Última comparação · {start} → {Time(end)} · queda de {Size(d.QuedaLivreGiB)}");
            var skipped = (d.AreasSemComparacao ?? []).Where(s => !string.IsNullOrWhiteSpace(s)).ToHashSet();
            var growth = (d.Areas ?? []).OfType<Growth>()
                .Where(a => !string.IsNullOrWhiteSpace(a.Area) && a.AumentoLogicoGiB > 0 && !skipped.Contains(a.Area))
                .OrderByDescending(a => a.AumentoLogicoGiB)
                .Select(a => $"{Name(a.Area)} +{Size(a.AumentoLogicoGiB)}").ToArray();
            lines.Add(growth.Length == 0 ? "Origem indeterminada. Confira a alocação no WizTree."
                : "Crescimento lógico no intervalo, sem causa confirmada · " + string.Join(" / ", growth));
            if (skipped.Count > 0) lines.Add("Sem comparação · " + string.Join(", ", skipped.Select(Name)));
            if (skipped.Contains("BancadasGit")) lines.Add("As bancadas Git são medidas em lotes.");
            if (d.Areas == null || d.AreasSemComparacao == null) lines.Add("Cobertura incompleta.");
        }
        var gaps = state.Areas.Where(a => a.BytesLogicos is null or < 0)
            .Select(a => $"{Name(a.Area)} ({a.Motivo ?? "sem leitura"})").ToArray();
        if (gaps.Length > 0)
            lines.Add($"Falhas na medição de {Age(state.MedicaoAreas?.HorarioUtc, now, 15)} · " + string.Join(", ", gaps));
        return string.Join("\n", lines);
    }

    public static string CleanupReport(MonitorState? state, DateTimeOffset now)
    {
        if (state == null) return "Sem registro do monitor.";
        static string Mode(bool? active) => active switch { true => "ativa", false => "desativada", _ => "sem informação" };
        var lines = new List<string> { $"Registro {Age(state.HorarioUtc, now)} · Quick Boot: limpeza {Mode(state.LimpezaAtiva)} · Gradle: retomada {Mode(state.RetomarGradle)}" };
        if (state.UltimaRetomadaGradle is { } last && last.HorarioUtc <= now)
            lines.Add($"Última verificação Gradle em {Time(last.HorarioUtc)} · {last.Situacao ?? "sem resultado"}");
        var events = (state.HistoricoLimpezas ?? []).Concat(state.LimpezasGradle ?? []).OfType<CleanupEvent>()
            .Where(e => e.HorarioUtc <= now).OrderByDescending(e => e.HorarioUtc).Take(5).ToArray();
        foreach (var e in events)
        {
            var line = $"{Time(e.HorarioUtc)} · {e.Origem} · {e.Situacao ?? "sem resultado"}";
            if (e.ArquivosRemovidos is >= 0) line += $" · arquivos removidos: {e.ArquivosRemovidos}";
            if (e.BytesLogicosRemovidos is >= 0) line += $" · {Bytes(e.BytesLogicosRemovidos)} lógicos";
            if (e.VariacaoLivreBytes is long delta) line += $" · saldo livre {Delta(delta)}";
            lines.Add(line);
        }
        lines.Add(events.Length == 0 ? "Sem histórico de tentativas disponível." : "O saldo do volume inclui outras atividades. O tamanho lógico não mede o ganho duradouro.");
        return string.Join("\n", lines);
    }

    public static string CandidateReport(MonitorState? state, DateTimeOffset now)
    {
        if (state == null) return "Sem registro. Consulte os laboratórios para verificar.";
        var at = state.UltimaAnaliseUtc;
        var lines = new List<string> { $"Monitor de {state.Volume} · {Age(at, now, 15)}" };
        if (!string.IsNullOrWhiteSpace(state.Adiamento)) lines.Add("Adiamento · " + state.Adiamento);
        if (state.FalhasBusca == null) lines.Add("Cobertura desconhecida.");
        else if (state.FalhasBusca.Length > 0) lines.Add("Busca incompleta · " + string.Join(", ", state.FalhasBusca));
        if (at == null || at > now || now - at > TimeSpan.FromMinutes(15) ||
            state.HorarioUtc == null || state.HorarioUtc > now || at > state.HorarioUtc ||
            now - state.HorarioUtc > TimeSpan.FromMinutes(10) ||
            state.CandidatosGiB is not >= 0 || state.FalhasBusca is not { Length: 0 } ||
            !string.IsNullOrWhiteSpace(state.Adiamento))
            lines.Add("Estimativa atual inconclusiva. Consulte os laboratórios.");
        else if (state.CandidatosGiB == 0)
            lines.Add("0,00 GiB estimado na busca. Consulte os laboratórios para conferir a cobertura.");
        else lines.Add($"Estimativa lógica de Quick Boot · {Size(state.CandidatosGiB)}. Requer nova verificação.");
        return string.Join("\n", lines);
    }

    public static string ScanReport(Scan scan)
    {
        var lines = new List<string> { $"{scan.Volume} · {scan.Avds.Length} AVD(s) localizado(s)" };
        if (scan.FalhasBusca.Length > 0)
            lines.Add("Busca incompleta · " + string.Join(", ", scan.FalhasBusca));
        else if (scan.Avds.Length == 0) lines.Add("Confira os laboratórios configurados.");
        else if (scan.Arquivos.Length == 0) lines.Add("Nenhum candidato Quick Boot nos AVDs consultados.");
        if (scan.Arquivos.Length > 0)
        {
            lines.Add($"Estimativa lógica · {Size(scan.CandidatosGiB)}. Revalidar antes de qualquer descarte.");
            lines.AddRange(scan.Arquivos.OrderByDescending(a => a.GiB)
                .Select(a => $"{a.Laboratorio} / {a.Avd} · {Size(a.GiB)}"));
        }
        return string.Join("\n", lines);
    }
}
