using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;

internal static class IniciarGerenciadorEspacoSSD
{
    private const string LimparQuickBoot = "-LimparQuickBoot";

    private static int Main(string[] args)
    {
        if (args.Length > 1 || (args.Length == 1 && args[0] != LimparQuickBoot))
            return 64;

        string roteiro = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "Gerenciar-Espaco-SSD.ps1");
        if (!File.Exists(roteiro))
            return 2;

        string powershell = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe");
        string argumentos = "-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy RemoteSigned -File \""
            + roteiro + "\" -Acao Executar";
        if (args.Length == 1)
            argumentos += " " + LimparQuickBoot;

        var inicio = new ProcessStartInfo
        {
            FileName = powershell,
            Arguments = argumentos,
            UseShellExecute = false,
            CreateNoWindow = true
        };

        try
        {
            using (Process processo = Process.Start(inicio))
            {
                if (processo == null)
                    return 1;

                processo.WaitForExit();
                return processo.ExitCode;
            }
        }
        catch (Win32Exception e)
        {
            return e.NativeErrorCode != 0 ? e.NativeErrorCode : 1;
        }
    }
}