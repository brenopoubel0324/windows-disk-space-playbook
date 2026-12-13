using System.Globalization;
using System.IO;
using System.Text.RegularExpressions;

namespace DiskMargin;

internal static class SampleData
{
    public static readonly DateTimeOffset Now = new(new DateTime(2026, 5, 8, 18, 0, 0, DateTimeKind.Local));

    public static Snapshot Read()
    {
        // Reproduzir os mesmos horários locais em cada fuso. O monitor grava
        // Dia no calendário local e converte cada instante para UTC separadamente.
        var json = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "sample.json"));
        var localSample = Regex.Replace(json, @"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z", match =>
            DateTime.ParseExact(match.Value, "yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture,
                DateTimeStyles.AssumeLocal | DateTimeStyles.AdjustToUniversal).ToString("O", CultureInfo.InvariantCulture));
        return Snapshot.Parse(localSample);
    }
}
