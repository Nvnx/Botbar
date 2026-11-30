// BotBar.exe: a small launcher, installed by BotBar-Setup.exe as the program the
// Start Menu entry opens. It carries BotBar.ps1, BotBar.vbs and CodexHook.ps1 inside it, writes them to
// %LOCALAPPDATA%\Programs\BotBar (refreshing them on every launch, so a newer
// exe updates the script; your BotBar.settings.json there is left alone) and
// starts the script with no console window, exactly like BotBar.vbs does.
// "Start with Windows" keeps working because BotBar.vbs sits next to it.
//
// Built with PORTABLE defined it becomes BotBar-Portable.exe, which installs
// nothing: the scripts and settings go in a BotBar-data folder next to the exe,
// so the whole thing can live on a USB stick or in any folder you like.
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
// AssemblyVersion comes from build-exe.ps1, which reads $version out of BotBar.ps1.

static class Launcher
{
    [STAThread]
    static int Main()
    {
        try
        {
#if PORTABLE
            string exe = Assembly.GetExecutingAssembly().Location;
            string dir = Path.Combine(Path.GetDirectoryName(exe), "BotBar-data");
#else
            string dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs", "BotBar");
#endif
            Directory.CreateDirectory(dir);
            string script = Path.Combine(dir, "BotBar.ps1");
            // BotBar may have updated itself past this exe (an old download run again):
            // keep the newer scripts rather than going back.
            Version installed = File.Exists(script) ? ScriptVersion(File.ReadAllText(script)) : null;
            Version mine = ScriptVersion(new StreamReader(Assembly.GetExecutingAssembly().GetManifestResourceStream("BotBar.ps1")).ReadToEnd());
            if (installed == null || mine == null || mine >= installed)
            {
                Extract("BotBar.ps1", script);
                Extract("BotBar.vbs", Path.Combine(dir, "BotBar.vbs"));
                Extract("CodexHook.ps1", Path.Combine(dir, "CodexHook.ps1"));
            }

            var psi = new ProcessStartInfo
            {
                FileName = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"),
                Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \"" + script + "\"",
                WorkingDirectory = dir,
                UseShellExecute = false,
                CreateNoWindow = true,
            };
#if PORTABLE
            // Tells BotBar it is portable and which exe to replace when it updates itself.
            psi.EnvironmentVariables["BOTBAR_PORTABLE_EXE"] = exe;
#endif
            Process.Start(psi);
            return 0;
        }
        catch (Exception e)
        {
            MessageBox.Show("BotBar couldn't start:\n\n" + e.Message, "BotBar", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }

    // The $version = '1.2.3' line near the top of BotBar.ps1, or null if there isn't one.
    static Version ScriptVersion(string text)
    {
        var m = System.Text.RegularExpressions.Regex.Match(text, @"(?m)^\$version\s*=\s*'(\d+(?:\.\d+){1,3})'");
        Version v;
        return m.Success && Version.TryParse(m.Groups[1].Value, out v) ? v : null;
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
