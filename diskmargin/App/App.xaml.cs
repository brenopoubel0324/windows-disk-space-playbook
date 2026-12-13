using System.Globalization;
using System.Windows;

namespace DiskMargin;

public partial class App : Application
{
    public App()
    {
        CultureInfo.DefaultThreadCurrentCulture = CultureInfo.GetCultureInfo("pt-BR");
        // The dashboard is static. Avoid a persistent graphics device for this process.
        System.Windows.Media.RenderOptions.ProcessRenderMode = System.Windows.Interop.RenderMode.SoftwareOnly;
    }

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        if (MainWindow is null) new DiskMargin.MainWindow().Show();
    }
}
