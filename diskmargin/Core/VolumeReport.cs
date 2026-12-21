using System.Globalization;

namespace DiskMargin;

public static class VolumeReport
{
    private static readonly CultureInfo Pt = CultureInfo.GetCultureInfo("pt-BR");
    private static string Amount(long bytes) => bytes >= DiskPlan.GiB
        ? Display.Bytes(bytes) : (bytes / 1048576d).ToString("N1", Pt) + " MiB";

    public static IEnumerable<KeyValuePair<string, long>> Largest(IDictionary<string, long> values, string root)
    {
        // Desça pelos filhos dominantes sem somar duas vezes uma pasta e seus ancestrais.
        var rows = values.Where(x => x.Key.Length > root.Length && x.Value > 0)
            .OrderByDescending(x => x.Value).ToList();
        var selected = new List<string>();
        var parents = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var item in rows)
        {
            var parent = Path.GetDirectoryName(item.Key);
            if (parent != null && values.TryGetValue(parent, out long size) && item.Value >= size * .40)
                parents.Add(parent);
        }
        foreach (var row in rows)
        {
            if (parents.Contains(row.Key) || selected.Any(p => row.Key.StartsWith(p + "\\", StringComparison.OrdinalIgnoreCase))) continue;
            selected.Add(row.Key);
            yield return row;
        }
    }

    public static string Inventory(VolumeInventory scan, string root, long free, long used, DateTimeOffset now)
    {
        var lines = new List<string> {
            $"{Display.Time(now)} · {root} · {Display.Bytes(free)} livres",
            $"{Display.Bytes(scan.Allocated)} alocados identificados de {Display.Bytes(used)} usados · {scan.Files.ToString("N0",Pt)} arquivos",
            $"{scan.Errors} falhas de leitura · {scan.Skipped} itens redirecionados ou offline ignorados · {scan.Duplicates} links repetidos",
        };
        if (scan.ExcludedPath is { } excluded)
            lines.Add($"Leitura parcial · pasta de manutenção excluída da soma: {excluded}");
        lines.Add("Maiores pastas sem sobreposição");
        lines.AddRange(Largest(scan.Totals, root).Take(10).Select(x => $"{Amount(x.Value)}  {x.Key}"));
        lines.Add("Maiores arquivos encontrados");
        lines.AddRange(scan.Recent.OrderByDescending(x => x.Value).Take(5).Select(x => $"{Amount(x.Value)}  {x.Key}"));
        if (scan.Errors > 0) lines.Add("Exemplos de lacunas (código e caminho)\n" + string.Join("\n", scan.Gaps.Take(3)));
        lines.Add("A leitura não é instantânea. O tamanho ocupado não indica quanto pode ser apagado.");
        return string.Join("\n", lines);
    }

    public static string Window(Activity activity, long delta, DateTimeOffset start, DateTimeOffset end)
    {
        var lines = new List<string> {
            $"{start:dd/MM HH:mm:ss} – {end:HH:mm:ss} · saldo livre {Display.Delta(delta)}",
            "Gravações por processo · incluem outras operações de saída"
        };
        lines.AddRange(activity.Writes.Where(x => x.Value > 0).OrderByDescending(x => x.Value).Take(6)
            .Select(x => $"{Amount(x.Value)}  {x.Key}").DefaultIfEmpty("Sem gravação mensurável."));
        lines.Add("Crescimento observado por pasta · tamanho lógico dos arquivos");
        lines.AddRange(activity.Growth.GroupBy(x => Path.GetDirectoryName(x.Key), StringComparer.OrdinalIgnoreCase)
            .Select(g => (Path: g.Key, Bytes: g.Sum(x => x.Value))).OrderByDescending(x => x.Bytes).Take(8)
            .Select(x => $"+{Amount(x.Bytes)}  {x.Path}").DefaultIfEmpty("Sem crescimento detectado."));
        var apks = activity.Growth.Where(x =>
            x.Key.EndsWith(".apk", StringComparison.OrdinalIgnoreCase) &&
            (x.Key.Contains(@"\artifacts\", StringComparison.OrdinalIgnoreCase) ||
             x.Key.Contains(@"\test-fixtures\", StringComparison.OrdinalIgnoreCase))).ToList();
        if (apks.Count > 0)
            lines.Add($"APKs em artifacts ou test-fixtures · {apks.Count} arquivos (+{Amount(apks.Sum(x => x.Value))}). Para novas bancadas, use Nova-Bancada.ps1. Use -SemApksDeTeste só se os testes dispensarem esses APKs.");
        var transient = activity.Peaks.Where(x => x.Value >= 1048576 && !activity.Growth.ContainsKey(x.Key))
            .OrderByDescending(x => x.Value).Take(3).ToList();
        if (transient.Count > 0)
        {
            lines.Add("Picos sem crescimento ao final · inclui arquivos movidos ou removidos");
            lines.AddRange(transient.Select(x => $"{Amount(x.Value)}  {x.Key}"));
        }
        if (activity.Incomplete) lines.Add("Coleta parcial. Houve perda de eventos ou o limite de arquivos foi atingido.");
        lines.Add($"Consultas de processo indisponíveis: {activity.Denied}. Arquivos removidos ou renomeados e processos breves podem escapar. Coincidência de horário não comprova autoria.");
        return string.Join("\n", lines);
    }
}
