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
        if (a.BytesLogicos >= 0) return Bytes(a.BytesLogicos);
        var last = a.UltimoValido >= 0 ? $" · última válida {Bytes(a.UltimoValido)} em {Time(a.UltimoValidoUtc)}" : "";
        return $"Incompleta · {a.Motivo ?? "sem leitura"}{last}";
    }
}
