using System.IO;
using System.Windows;
using System.Windows.Controls;
using Microsoft.Win32;

namespace DiskMargin;

internal partial class DetailsPane : UserControl
{
    CancellationTokenSource? transfer;

    internal DetailsPane()
    {
        InitializeComponent();
        Dispatcher.ShutdownStarted += TabletCancel;
    }

    void TabletCancel(object? sender, EventArgs e) => transfer?.Cancel();

    async void TabletClick(object sender, RoutedEventArgs e)
    {
        if (transfer != null) return;
        var folder = TabletArchive.Home;
        if (!File.Exists(Path.Combine(folder, "device.txt")))
        {
            TabletStatus.Text = "Tablet não configurado. Consulte a seção Arquivo no tablet do README.";
            return;
        }
        string? source = null, destination = null;
        var selected = TabletFiles.SelectedItem as TabletItem;
        string? inputFolder = null, outputFolder = null;
        var version = TabletVersions.SelectedItem as FolderVersion;
        if (sender == FolderSend || sender == FolderRestore)
        {
            if (sender == FolderRestore && version == null) return;
            var pick = new OpenFolderDialog { Title = sender == FolderSend ?
                "Arquivar pasta no tablet" : "Criar uma pasta restaurada aqui" };
            if (pick.ShowDialog(Window.GetWindow(this)) != true) return;
            if (sender == FolderSend) inputFolder = pick.FolderName;
            else outputFolder = Path.Combine(pick.FolderName, $"DiskMargin-{version!.Id:N}");
        }
        if (sender == TabletSend)
        {
            var pick = new OpenFileDialog { Title = "Copiar para a pasta compartilhada do tablet" };
            if (pick.ShowDialog(Window.GetWindow(this)) != true) return;
            source = pick.FileName;
        }
        if (sender == TabletRestore)
        {
            if (selected == null) return;
            var save = new SaveFileDialog { FileName = selected.Name, Title = "Restaurar em um arquivo novo", OverwritePrompt = false };
            if (save.ShowDialog(Window.GetWindow(this)) != true) return;
            destination = save.FileName;
        }

        using var job = new CancellationTokenSource();
        transfer = job;
        FolderSend.IsEnabled = FolderRestore.IsEnabled = TabletVersions.IsEnabled = TabletCheck.IsEnabled = TabletSend.IsEnabled = TabletRestore.IsEnabled = TabletFiles.IsEnabled = false;
        TabletStop.Visibility = Visibility.Visible;
        TabletStatus.Text = "Conferindo o tablet configurado…";
        IProgress<string> progress = new Progress<string>(s => { if (transfer == job) TabletStatus.Text = s; });
        try
        {
            var result = await Task.Run(() =>
            {
                var tablet = new TabletArchive(folder, progress.Report, job.Token);
                if (inputFolder != null)
                {
                    var copy = tablet.SendFolder(inputFolder);
                    return $"Versão registrada · {copy.Sent / 1048576d:N2} MiB enviados em {copy.Packs} lotes. Restaure antes de remover originais.";
                }
                if (outputFolder != null)
                {
                    tablet.RestoreFolder(version!.Id, outputFolder);
                    return $"Arquivos conferidos por SHA-256 em {outputFolder}";
                }
                if (source != null)
                {
                    var item = tablet.Send(source);
                    return $"Cópia verificada em blocos · {item.Name}. Original preservado.";
                }
                if (destination != null)
                {
                    tablet.Restore(selected!, destination);
                    return "Arquivo restaurado. SHA-256 confirmado.";
                }
                return tablet.Status();
            });
            var versions = await Task.Run(() => new TabletArchive(folder, progress.Report, job.Token).History());
            TabletVersions.ItemsSource = versions;
            TabletVersions.Visibility = FolderRestore.Visibility = versions.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
            TabletVersions.SelectedIndex = versions.Count == 0 ? -1 : 0;
            var items = TabletArchive.Catalog(folder);
            TabletFiles.ItemsSource = items;
            TabletFiles.Visibility = TabletRestore.Visibility = items.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
            TabletFiles.SelectedIndex = items.Count == 0 ? -1 : 0;
            TabletStatus.Text = result;
        }
        catch (OperationCanceledException) { TabletStatus.Text = "Cancelado. Para retomar o envio, selecione o mesmo arquivo ou pasta."; }
        catch (Exception ex) { TabletStatus.Text = $"Operação não confirmada. {ex.Message}"; }
        finally
        {
            FolderSend.IsEnabled = FolderRestore.IsEnabled = TabletVersions.IsEnabled = TabletCheck.IsEnabled = TabletSend.IsEnabled = TabletRestore.IsEnabled = TabletFiles.IsEnabled = true;
            TabletStop.Visibility = Visibility.Collapsed;
            transfer = null;
        }
    }
}
