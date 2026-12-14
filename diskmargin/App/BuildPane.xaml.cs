using System.Windows;
using System.Windows.Controls;
using Microsoft.Win32;

namespace DiskMargin;

internal partial class BuildPane : UserControl
{
    internal BuildPane()
    {
        InitializeComponent();
        ResetPlan();
    }

    private void AddFolders(object sender, RoutedEventArgs e)
    {
        var picker = new OpenFolderDialog { Multiselect = true, Title = "Pastas usadas na rodada" };
        if (picker.ShowDialog(Window.GetWindow(this)) != true) return;
        foreach (var path in picker.FolderNames)
            if (!Folders.Items.Cast<string>().Contains(path, StringComparer.OrdinalIgnoreCase)) Folders.Items.Add(path);
        ResetPlan();
    }

    private void RemoveFolders(object sender, RoutedEventArgs e)
    {
        foreach (var path in Folders.SelectedItems.Cast<string>().ToArray()) Folders.Items.Remove(path);
        ResetPlan();
    }

    private void OnEstimateChanged(object sender, TextChangedEventArgs e)
    {
        if (PlanSummary is not null) ResetPlan();
    }

    internal void ResetPlan()
    {
        Plans.Children.Clear();
        PlanSummary.Text = Folders.Items.Count == 0 ? "Adicione as pastas para simular" : "Pronto para simular";
    }
}
