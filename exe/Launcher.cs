// BotBar.exe: a small launcher so BotBar can be downloaded and started as one
// file. It carries BotBar.ps1 and BotBar.vbs inside it, writes them to
// %LOCALAPPDATA%\Programs\BotBar (refreshing them on every launch, so a newer
// exe updates the script; your BotBar.settings.json there is left alone) and
// starts the script with no console window, exactly like BotBar.vbs does.
// "Start with Windows" keeps working because BotBar.vbs sits next to it.
//
// Built by build-exe.ps1 with the C# compiler that ships with Windows.
using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Windows.Forms;

[assembly: AssemblyTitle("BotBar")]
[assembly: AssemblyProduct("BotBar")]
[assembly: AssemblyDescription("Every Claude Code session in one notch at the top of the screen")]
[assembly: AssemblyVersion("1.0.0.0")]
[assembly: AssemblyFileVersion("1.0.0.0")]

static class Launcher
{
    [STAThread]
    static int Main()
    {
        try
        {
            string dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs", "BotBar");
            Directory.CreateDirectory(dir);
            string script = Path.Combine(dir, "BotBar.ps1");
            Extract("BotBar.ps1", script);
            Extract("BotBar.vbs", Path.Combine(dir, "BotBar.vbs"));

            var psi = new ProcessStartInfo
            {
                FileName = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"),
                Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \"" + script + "\"",
                WorkingDirectory = dir,
                UseShellExecute = false,
                CreateNoWindow = true,
            };
            Process.Start(psi);
            return 0;
        }
        catch (Exception e)
        {
            MessageBox.Show("BotBar couldn't start:\n\n" + e.Message, "BotBar", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }

    static void Extract(string name, string path)
    {
        using (Stream s = Assembly.GetExecutingAssembly().GetManifestResourceStream(name))
        {
            if (s == null) throw new InvalidOperationException(name + " is missing from the exe");
            var buf = new byte[s.Length];
            int read = 0;
            while (read < buf.Length) read += s.Read(buf, read, buf.Length - read);
            // BotBar may be running from this file right now; only rewrite when it changed
            if (File.Exists(path))
            {
                byte[] old = File.ReadAllBytes(path);
                if (old.Length == buf.Length && Equal(old, buf)) return;
            }
            File.WriteAllBytes(path, buf);
        }
    }

    static bool Equal(byte[] a, byte[] b)
    {
        for (int i = 0; i < a.Length; i++) if (a[i] != b[i]) return false;
        return true;
    }
}
