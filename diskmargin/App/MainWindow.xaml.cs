using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using static DiskMargin.Display;

namespace DiskMargin;

internal record Disk(string Root, long? Free, long? Total)
{
    internal static Disk[] Read()
    {
        var disks = new List<Disk>();
        foreach (var drive in DriveInfo.GetDrives())
        {
            try
            {
                if (drive.DriveType != DriveType.Fixed) continue;
                disks.Add(new(drive.Name, drive.AvailableFreeSpace, drive.TotalSize));
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                disks.Add(new(drive.Name, null, null));
            }
        }
        return disks.ToArray();
    }
}

public partial class MainWindow : Window
{
    private readonly CancellationTokenSource lifetime = new();
    private MonitorState? state;
    private DateTimeOffset now;
    private double proportion;
    private bool updatingSeries;
    private record Metric(string Key, string Label);

    public MainWindow() : this(true) { }

    internal MainWindow(bool autoLoad)
    {
        var initialRead = autoLoad ? ReadAsync() : null;
        InitializeComponent();
        Tabs.SelectionChanged += OnTabSelected;
        Closed += (_, _) => lifetime.Cancel();
        if (initialRead != null) Loaded += LoadOnce;

        async void LoadOnce(object sender, RoutedEventArgs e)
        {
            Loaded -= LoadOnce;
            await RefreshAsync(initialRead!);
        }
    }

    private static Task<(Snapshot, Disk[])> ReadAsync()
    {
        var path = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "Gerenciador-Espaco-SSD", "Estado.json");
        return Task.Run(() => (Snapshot.Read(path), Disk.Read()));
    }

    private async void OnRefresh(object sender, RoutedEventArgs e) => await RefreshAsync(ReadAsync());

    private async Task RefreshAsync(Task<(Snapshot, Disk[])> read)
    {
        Busy(true);
        if (BuildTab.Content is BuildPane build) build.ResetPlan();
        if (DetailsTab.Content is DetailsPane details) details.ScanResult.Text = ScanHint;
        Footer.Text = "Lendo volumes e registro local…";
        try
        {
            var result = await read;
            if (!lifetime.IsCancellationRequested) ShowSnapshot(result.Item1, result.Item2, DateTimeOffset.Now);
        }
        catch (Exception ex) when (ex is UnauthorizedAccessException or IOException)
        {
            if (!lifetime.IsCancellationRequested)
                ShowSnapshot(new(null, "Falha ao consultar o armazenamento local."), [], DateTimeOffset.Now);
        }
        finally { if (!lifetime.IsCancellationRequested) Busy(false); }
    }

    internal void ShowSnapshot(Snapshot snapshot, Disk[] disks, DateTimeOffset timestamp)
    {
        state = snapshot.State;
        now = timestamp;
        Footer.Text = $"Painel atualizado em {Time(now)}  ·  Horários locais  ·  Atualização manual";
        var selected = (Volumes.SelectedItem as Disk)?.Root ?? state?.Volume ?? Path.GetPathRoot(Environment.SystemDirectory);
        Volumes.DisplayMemberPath = nameof(Disk.Root);
        Volumes.ItemsSource = disks;
        Volumes.SelectedItem = disks.FirstOrDefault(d => d.Root == selected) ?? disks.FirstOrDefault();
        ShowDrive();
        MonitorHeading.Text = state == null ? "Monitor de espaço" : $"Monitor de {state.Volume}";
        if (state?.HorarioUtc is { } recorded && recorded <= now && now - recorded <= TimeSpan.FromMinutes(10))
            MonitorHeading.Text += $"   ·   {Display.Name(state.Situacao)}";
        MonitorStamp.Text = snapshot.Error ?? $"Registro {Age(state?.HorarioUtc, now)}";
        Pressure.Text = state == null ? "" : $"Livres na medição  {Bytes(state.LivreBytes)}";
        LastDrop.Text = state == null ? "" : $"Queda em até 30 min  ·  {Size(state.QuedaEmAte30MinGiB)}";

        var previous = (Series.SelectedItem as Metric)?.Key;
        var options = (state?.Series ?? [MonitorState.Free]).Select(k => new Metric(k, Display.Name(k))).ToArray();
        // O WPF pode manter a métrica selecionada sem disparar SelectionChanged.
        updatingSeries = true;
        try
        {
            Series.ItemsSource = options;
            Series.SelectedItem = options.FirstOrDefault(s => s.Key == previous) ?? options[0];
            Series.IsEnabled = options.Length > 1;
        }
        finally { updatingSeries = false; }
        ShowHistory();

        AreaRows.Children.Clear();
        var areas = state?.Areas.OrderByDescending(a => a.BytesLogicos).ToArray() ?? [];
        AreaStamp.Text = areas.Length == 0 ? "Nenhuma medição de áreas disponível."
            : $"Tamanhos lógicos · registro {Age(state?.MedicaoAreas?.HorarioUtc, now, 15)} · alocação não medida";
        foreach (var area in areas)
            Row(AreaRows, Display.Name(area.Area), AreaValue(area), area.BytesLogicos is null or < 0);
        Coverage.Text = state?.FalhasBusca is { Length: > 0 } failures
            ? "Busca incompleta · " + string.Join(", ", failures) : "";
        ShowDetails();
    }

    private void ShowDrive()
    {
        var disk = Volumes.SelectedItem as Disk;
        Available.Text = Bytes(disk?.Free);
        Available.ToolTip = disk?.Free is long bytes ? $"{bytes:N0} bytes disponíveis" : null;
        proportion = disk is { Total: > 0, Free: >= 0 } ? Math.Clamp((double)disk.Free.Value / disk.Total.Value, 0, 1) : 0;
        Capacity.Text = disk is { Total: > 0, Free: >= 0 }
            ? $"{proportion:P1} livre  ·  {Bytes(disk.Total)} de capacidade"
            : "Volume fixo ausente ou sem acesso.";
        Fill.Width = Track.ActualWidth * proportion;
    }

    private void OnDrive(object sender, SelectionChangedEventArgs e) => ShowDrive();
    private void OnTrackSize(object sender, SizeChangedEventArgs e) => Fill.Width = e.NewSize.Width * proportion;

    private const string ScanHint = "A consulta só acontece ao clicar. Nenhum arquivo será removido.";

    private void OnTabSelected(object sender, SelectionChangedEventArgs e)
    {
        if (e.OriginalSource != Tabs || Tabs.SelectedItem is not TabItem { Content: null } tab) return;
        if (tab == BuildTab)
        {
            var build = new BuildPane();
            build.Inputs.IsEnabled = Refresh.IsEnabled;
            build.PlanButton.Click += OnPlan;
            tab.Content = build;
        }
        else if (tab == DetailsTab)
        {
            var details = new DetailsPane();
            details.ScanResult.Text = ScanHint;
            details.ScanButton.IsEnabled = Refresh.IsEnabled;
            details.ScanButton.Click += OnScan;
            details.InventoryButton.Click += OnVolume;
            details.ActivityButton.Click += OnVolume;
            details.StopButton.Click += (_, _) => volumeJob?.Cancel();
            tab.Content = details;
            ShowDetails();
        }
    }

    private void ShowDetails()
    {
        if (DetailsTab.Content is not DetailsPane details) return;
        details.Correlation.Text = DropReport(state, now);
        details.Cleanups.Text = CleanupReport(state, now);
        details.Candidates.Text = CandidateReport(state, now);
        details.Observed.Text = state?.UltimaLimpeza is { VariacaoLivreBytes: long delta } cleaned
            ? $"Saldo livre observado em {Time(cleaned.HorarioUtc)} · {Delta(delta)}. Pode incluir outras atividades. Ganho duradouro não verificado."
            : "Sem registro de variação do espaço livre após limpeza.";
        details.Trim.Text = TrimReport(state?.Otimizacao, now);
    }

    private void OnSeries(object sender, SelectionChangedEventArgs e)
    {
        if (!updatingSeries) ShowHistory();
    }

    private void ShowHistory()
    {
        if (Series.SelectedItem is not Metric metric) return;
        var week = state?.Week(metric.Key, now) ?? [];
        var valid = week.Where(p => p.Reading != null).ToArray();
        Chart.Children.Clear();
        if (valid.Length == 0)
        {
            ChartInfo.Text = "Sem leituras válidas nos últimos oito dias. O gráfico usa o histórico do monitor.";
            return;
        }
        var kind = metric.Key == MonitorState.Free ? $"Livre em {state?.Volume}" : "Tamanho lógico";
        var change = week[0].Reading?.Ultimo is long start && week[^1].Reading?.Ultimo is long end
            ? $"Variação em 7 dias {Delta(end - start)}" : "Sem comparação de 7 dias";
        ChartInfo.Text = $"{kind} em GiB · última leitura de cada dia · {valid.Length}/8 dias · {change}";
        var max = Math.Max(1, valid.Max(p => p.Reading!.Ultimo!.Value));
        foreach (var day in week)
        {
            var bytes = day.Reading?.Ultimo;
            var bar = new Border
            {
                Background = (Brush)FindResource("Accent"),
                CornerRadius = new(5, 5, 0, 0),
                Height = bytes is > 0 ? Math.Max(2, bytes.Value * 88d / max) : 0,
                Width = 36,
                VerticalAlignment = VerticalAlignment.Bottom
            };
            var column = new StackPanel { ToolTip = bytes == null ? "Sem leitura" : $"{Time(day.Reading?.HorarioUtc)} · {bytes:N0} bytes" };
            column.Children.Add(new TextBlock { Text = bytes == null ? "—" : $"{bytes / (decimal)DiskPlan.GiB:N2}", TextAlignment = TextAlignment.Center, FontWeight = FontWeights.SemiBold });
            column.Children.Add(new Border { Height = 97, Child = bar, BorderBrush = Brushes.LightSteelBlue, BorderThickness = new(0, 0, 0, 1) });
            column.Children.Add(new TextBlock { Text = day.Date.ToString("dd'/'MM"), TextAlignment = TextAlignment.Center, Margin = new(0, 6, 0, 0), Foreground = (Brush)FindResource("Muted") });
            Chart.Children.Add(column);
        }
    }

    private static void Row(Panel rows, string label, string value, bool warn)
    {
        var grid = new Grid { Margin = new(0, 6, 0, 6) };
        grid.ColumnDefinitions.Add(new() { Width = new(2, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new() { Width = new(3, GridUnitType.Star) });
        grid.Children.Add(new TextBlock { Text = label, TextWrapping = TextWrapping.Wrap, FontWeight = FontWeights.SemiBold });
        var text = new TextBlock { Text = value, TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Right };
        if (warn) text.Foreground = Brushes.SaddleBrown;
        Grid.SetColumn(text, 1);
        grid.Children.Add(text);
        rows.Children.Add(grid);
    }

    private async void OnPlan(object sender, RoutedEventArgs e)
    {
        if (BuildTab.Content is not BuildPane build) return;
        build.ResetPlan();
        if (build.Folders.Items.Count == 0) return;
        if (!int.TryParse(build.MarginInput.Text, out int margin) || !int.TryParse(build.PeakInput.Text, out int peak)
            || margin is < 1 or > 2048 || peak is < 1 or > 2048)
        {
            build.PlanSummary.Text = "Margem e pico devem estar entre 1 e 2048 GiB.";
            return;
        }
        var folders = build.Folders.Items.Cast<string>().ToArray();
        await Query(build.PlanSummary, () => DiagnosticsRunner.PlanAsync(folders, margin, peak, lifetime.Token), plans =>
        {
            build.PlanSummary.Text = $"{PlanResult(plans)} · {margin + peak} GiB por volume · {DateTime.Now:HH:mm:ss}";
            foreach (var p in plans.OrderBy(p => p.Balance))
                Row(build.Plans, $"{p.Volume}   {Bytes(p.LivreBytes)} livres", MarginResult(p.Balance), p.Balance < 0);
        });
    }

    private CancellationTokenSource? volumeJob;

    private async void OnVolume(object sender, RoutedEventArgs e)
    {
        if (DetailsTab.Content is not DetailsPane pane || volumeJob != null) return;
        var inventory = sender == pane.InventoryButton;
        using var cancel = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
        volumeJob = cancel;
        pane.InventoryButton.IsEnabled = pane.ActivityButton.IsEnabled = false;
        pane.StopButton.Visibility = Visibility.Visible;
        pane.VolumeStatus.Text = inventory ? "Lendo pastas…" : "Observando gravações…";
        var progress = new Progress<long>(n =>
        {
            if (volumeJob == cancel) pane.VolumeStatus.Text = inventory
                ? $"{n:N0} pastas lidas…" : $"Observando gravações · {n} s de 60";
        });
        try
        {
            var text = await Task.Run(() => DiagnoseVolume(inventory, progress, cancel.Token), cancel.Token);
            cancel.Token.ThrowIfCancellationRequested();
            (inventory ? pane.InventoryResult : pane.ActivityResult).Text = text;
            pane.VolumeStatus.Text = "Consulta concluída. Os resultados ficam nesta janela.";
        }
        catch (OperationCanceledException) { pane.VolumeStatus.Text = "Consulta cancelada. Leituras anteriores mantidas."; }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidOperationException
            or ArgumentException or System.ComponentModel.Win32Exception or NotSupportedException)
        {
            pane.VolumeStatus.Text = "Consulta indisponível. Confira o acesso ao volume NTFS. Leituras anteriores mantidas.";
        }
        finally
        {
            volumeJob = null;
            pane.InventoryButton.IsEnabled = pane.ActivityButton.IsEnabled = true;
            pane.StopButton.Visibility = Visibility.Collapsed;
        }
    }

    private static async Task<string> DiagnoseVolume(bool inventory, IProgress<long> progress, CancellationToken token)
    {
        string root = Path.GetPathRoot(Environment.SystemDirectory)!;
        var disk = new DriveInfo(root);
        if (inventory)
        {
            var data = VolumeInventory.Scan(root, DateTime.UtcNow.AddHours(-2), token, progress);
            return VolumeReport.Inventory(data, root, disk.AvailableFreeSpace, disk.TotalSize - disk.TotalFreeSpace, DateTimeOffset.Now);
        }
        var start = DateTimeOffset.Now;
        var before = disk.AvailableFreeSpace;
        var activity = new Activity(root);
        using (activity)
        {
            for (int elapsed = 5; elapsed <= 60; elapsed += 5)
            {
                await Task.Delay(TimeSpan.FromSeconds(5), token);
                activity.Sample();
                progress.Report(elapsed);
            }
        }
        return VolumeReport.Window(activity, disk.AvailableFreeSpace - before, start, DateTimeOffset.Now);
    }

    private async void OnScan(object sender, RoutedEventArgs e)
    {
        if (DetailsTab.Content is not DetailsPane details) return;
        await Query(details.ScanResult, () => DiagnosticsRunner.ScanAsync(lifetime.Token), scan =>
        {
            details.ScanResult.Text = $"{DateTime.Now:HH:mm:ss} · {ScanReport(scan)}";
        });
    }

    private void Busy(bool busy)
    {
        Refresh.IsEnabled = !busy;
        if (BuildTab.Content is BuildPane build) build.Inputs.IsEnabled = !busy;
        if (DetailsTab.Content is DetailsPane details) details.ScanButton.IsEnabled = !busy;
    }

    private async Task Query<T>(TextBlock status, Func<Task<T>> action, Action<T> render)
    {
        Busy(true);
        status.Text = "Consultando…";
        try
        {
            var value = await Task.Run(action, lifetime.Token);
            if (!lifetime.IsCancellationRequested) render(value);
        }
        catch (OperationCanceledException) { status.Text = "A consulta excedeu o limite de tempo."; }
        catch (InvalidDataException ex) { status.Text = ex.Message; }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.ComponentModel.Win32Exception
            or System.Text.Json.JsonException or ArgumentException or InvalidOperationException)
        {
            status.Text = "Consulta indisponível. Confira os scripts do pacote e o acesso às pastas.";
        }
        finally { Busy(false); }
    }
}
