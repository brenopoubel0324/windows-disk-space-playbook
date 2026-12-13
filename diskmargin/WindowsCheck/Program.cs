using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;

namespace DiskMargin;

internal static class Program
{
    [StructLayout(LayoutKind.Sequential)]
    private struct Counters
    {
        public ulong Reads, Writes, Other, ReadBytes, WriteBytes, OtherBytes;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetProcessIoCounters(IntPtr handle, out Counters counters);

    [STAThread]
    private static int Main(string[] args)
    {
        // Não inicializar WPF na sessão de trabalho por engano.
        if (args is not ["--hosted"] ||
            Environment.GetEnvironmentVariable("GITHUB_ACTIONS") != "true" ||
            Environment.GetEnvironmentVariable("RUNNER_ENVIRONMENT") != "github-hosted" ||
            Environment.GetEnvironmentVariable("RUNNER_OS") != "Windows")
        {
            Console.Error.WriteLine("Teste gráfico reservado ao Windows hospedado. Use diskmargin/Tests localmente.");
            return 2;
        }
        // Testar o mesmo XAML, usando somente o estado sintético nas capturas.
        var app = new App();
        app.InitializeComponent();
        var window = new MainWindow(false);
        var code = 1;
        window.ContentRendered += async (_, _) =>
        {
            try
            {
                await Check(window);
                code = 0;
            }
            catch (Exception e) { Console.Error.WriteLine(e); }
            finally { window.Close(); }
        };
        app.Run(window);
        return code;
    }

    private static async Task Check(MainWindow window)
    {
        var sample = SampleData.Read();
        var time = SampleData.Now;
        Disk[] disks = [new(@"C:\", sample.State!.LivreBytes, 256 * DiskPlan.GiB), new(@"D:\", null, null)];
        window.ShowSnapshot(new(null, "Sem registro"), disks, time);
        if (window.Chart.Children.Count != 0 || window.MonitorStamp.Text != "Sem registro")
            throw new InvalidDataException("Estado ausente.");
        window.ShowSnapshot(sample, disks, time);
        if (window.Chart.Children.Count != 8 || !window.ChartInfo.Text.Contains("7/8 dias") || window.AreaRows.Children.Count != 3 ||
            !window.Trim.Text.Contains("Aguardando confirmação") || !window.Available.Text.Contains("85,45"))
            throw new InvalidDataException($"Painel incompleto. Histórico {window.Chart.Children.Count} colunas, {window.ChartInfo.Text}. " +
                $"Áreas {window.AreaRows.Children.Count}. ReTrim {window.Trim.Text}. Livre {window.Available.Text}.");
        window.Volumes.SelectedIndex = 1;
        if (window.Available.Text != "indisponível") throw new InvalidDataException("Volume indisponível.");
        window.Volumes.SelectedIndex = 0;
        window.Series.SelectedIndex = 1;
        var selected = window.Series.Text;
        window.ShowSnapshot(sample, disks, time.AddMinutes(1));
        if (window.Series.SelectedIndex != 1 || window.Series.Text != selected)
            throw new InvalidDataException("Atualizar alterou a série selecionada.");
        window.Series.SelectedIndex = 0;
        window.ShowSnapshot(new(null, "Sem registro"), disks, time);
        if (window.Chart.Children.Count != 0 || !window.ChartInfo.Text.Contains("Sem leituras"))
            throw new InvalidDataException("O gráfico manteve dados do registro anterior.");
        window.ShowSnapshot(sample, disks, time);
        if (window.Chart.Children.Count != 8 || !window.ChartInfo.Text.Contains("7/8 dias"))
            throw new InvalidDataException("O gráfico não voltou após recuperar o registro.");
        if (window.Tabs.Items.Count != 3) throw new InvalidDataException("Esperadas três abas.");
        for (int i = 0; i < window.Tabs.Items.Count; i++)
        {
            window.Tabs.SelectedIndex = i;
            await window.Dispatcher.InvokeAsync(() => Capture(window, i), DispatcherPriority.ApplicationIdle);
        }
        window.Tabs.SelectedIndex = 0;
        await Task.Delay(1500);
        using var process = Process.GetCurrentProcess();
        var cpu = process.TotalProcessorTime;
        if (!GetProcessIoCounters(process.Handle, out var start)) throw new System.ComponentModel.Win32Exception();
        await Task.Delay(5000);
        if (!GetProcessIoCounters(process.Handle, out var end)) throw new System.ComponentModel.Win32Exception();
        process.Refresh();
        Console.WriteLine($"DiskMargin 5s | RAM {process.WorkingSet64 / 1048576d:F1} MiB | CPU {(process.TotalProcessorTime - cpu).TotalMilliseconds:F1} ms | I/O {end.ReadBytes - start.ReadBytes} B lidos / {end.WriteBytes - start.WriteBytes} B escritos");

        // Caminho com espaços e metacaracteres deve chegar ao PowerShell literalmente.
        var folder = Directory.CreateTempSubdirectory("DiskMargin ação ' & $ ");
        try
        {
            var plans = await Task.Run(() => DiagnosticsRunner.PlanAsync([folder.FullName], 30, 8, default));
            foreach (var variable in new[] { "TEMP", "TMP" })
            {
                var path = Environment.GetEnvironmentVariable(variable);
                if (!string.IsNullOrEmpty(path) && !plans.Any(p =>
                    string.Equals(p.Volume, Path.GetPathRoot(path), StringComparison.OrdinalIgnoreCase)))
                    throw new InvalidDataException($"Volume de {variable} ausente na simulação.");
            }
            foreach (var plan in plans)
            {
                var free = new DriveInfo(plan.Volume).AvailableFreeSpace;
                if (Math.Abs(plan.LivreBytes - free) > DiskPlan.GiB || plan.NecessarioBytes != 38 * DiskPlan.GiB)
                    throw new InvalidDataException("Divergência entre PowerShell e DriveInfo.");
            }
            var local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            var monitor = Path.Combine(local, "Gerenciador-Espaco-SSD");
            if (!Directory.Exists(monitor))
            {
                var scan = await Task.Run(() => DiagnosticsRunner.ScanAsync(default));
                if (scan.Arquivos.Length != 0 || Directory.Exists(monitor))
                    throw new InvalidDataException("Busca sem monitor criou dados ou retornou arquivos.");
            }
        }
        finally { folder.Delete(); }
    }

    private static void Capture(Window window, int index)
    {
        window.UpdateLayout();
        var surface = (FrameworkElement)window.Content;
        int width = (int)surface.ActualWidth + 60;
        int height = (int)surface.ActualHeight + 34;
        var visual = new DrawingVisual();
        using (var g = visual.RenderOpen())
        {
            g.DrawRectangle(window.Background, null, new Rect(0, 0, width, height));
            g.DrawRectangle(new VisualBrush(surface), null, new Rect(30, 20, surface.ActualWidth, surface.ActualHeight));
        }
        var bitmap = new RenderTargetBitmap(width, height, 96, 96, PixelFormats.Pbgra32);
        bitmap.Render(visual);
        var encoder = new PngBitmapEncoder();
        encoder.Frames.Add(BitmapFrame.Create(bitmap));
        using var output = File.Create(Path.Combine(AppContext.BaseDirectory, $"diskmargin-{index}.png"));
        encoder.Save(output);
    }
}
