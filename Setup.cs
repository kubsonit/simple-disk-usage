// Installer and uninstaller in one file. The program is embedded as the resource "app".
// /S installs without questions, /update does the same after the running program closes and then starts it again, "/uninstall" removes the program (add /S to skip the question).
using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Windows.Forms;
using Microsoft.Win32;

static class Setup
{
    const string Key = @"Software\Microsoft\Windows\CurrentVersion\Uninstall\SimpleDiskUsage", Exe = "SimpleDiskUsage.exe", Uninstaller = "Uninstall.exe";
    static readonly string Self = Assembly.GetExecutingAssembly().Location;
    static readonly string[] Shortcuts = new[] { Environment.SpecialFolder.CommonPrograms, Environment.SpecialFolder.CommonDesktopDirectory }.Select(f => Path.Combine(Environment.GetFolderPath(f), App.Name + ".lnk")).ToArray();

    [STAThread]
    static int Main(string[] args)
    {
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        bool silent = args.Contains("/S");
        try
        {
            if (args.Contains("/uninstall"))
            {
                if (!silent && MessageBox.Show("Odinstalować " + App.Name + "?", App.Name, MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return 1;
                Uninstall();
                if (!silent) MessageBox.Show("Program został odinstalowany.", App.Name);
            }
            else if (args.Contains("/update")) Process.Start(Update());
            else if (silent) Install(DefaultFolder(), false);
            else Application.Run(new SetupForm());
            return 0;
        }
        catch (Exception e)
        {
            if (!silent) ShowError(e);
            return 1;
        }
    }

    public static void ShowError(Exception e)
    {
        MessageBox.Show(e.Message + "\n\nJeśli " + App.Name + " jest uruchomiony, zamknij go i spróbuj ponownie.", App.Name, MessageBoxButtons.OK, MessageBoxIcon.Error);
    }

    // An update goes where the program already is.
    public static string DefaultFolder()
    {
        using (RegistryKey k = Registry.LocalMachine.OpenSubKey(Key))
            return (k == null ? null : k.GetValue("InstallLocation") as string) ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), App.Name);
    }

    public static string Install(string folder, bool desktop)
    {
        folder = Path.GetFullPath(folder);
        string exe = Path.Combine(folder, Exe), uninstaller = Path.Combine(folder, Uninstaller);
        Directory.CreateDirectory(folder);
        using (Stream from = Assembly.GetExecutingAssembly().GetManifestResourceStream("app"))
        using (Stream to = File.Create(exe)) from.CopyTo(to);
        if (!string.Equals(Self, uninstaller, StringComparison.OrdinalIgnoreCase)) File.Copy(Self, uninstaller, true);
        using (RegistryKey k = Registry.LocalMachine.CreateSubKey(Key))
        {
            k.SetValue("DisplayName", App.Name);
            k.SetValue("DisplayVersion", App.Version);
            k.SetValue("Publisher", App.Publisher);
            k.SetValue("DisplayIcon", exe);
            k.SetValue("InstallLocation", folder);
            k.SetValue("UninstallString", "\"" + uninstaller + "\" /uninstall");
            k.SetValue("QuietUninstallString", "\"" + uninstaller + "\" /uninstall /S");
            k.SetValue("EstimatedSize", (int)((new FileInfo(exe).Length + new FileInfo(uninstaller).Length) / 1024));
            k.SetValue("NoModify", 1);
            k.SetValue("NoRepair", 1);
        }
        dynamic shell = Activator.CreateInstance(Type.GetTypeFromProgID("WScript.Shell"));
        foreach (string file in Shortcuts.Take(desktop ? 2 : 1))
        {
            dynamic link = shell.CreateShortcut(file);
            link.TargetPath = exe;
            link.WorkingDirectory = folder;
            link.Save();
        }
        return exe;
    }

    static string Update()
    {
        string folder = DefaultFolder(), exe = Path.Combine(folder, Exe);
        for (int i = 0; File.Exists(exe); i++) // the old program needs a moment to close
            try { File.Open(exe, FileMode.Open, FileAccess.ReadWrite, FileShare.None).Close(); break; }
            catch (IOException) { if (i == 40) throw; System.Threading.Thread.Sleep(250); }
        return Install(folder, false); // an existing desktop shortcut stays
    }

    static void Uninstall()
    {
        string folder = DefaultFolder(), uninstaller = Path.Combine(folder, Uninstaller);
        File.Delete(Path.Combine(folder, Exe)); // first, because it fails when the program is running
        foreach (string file in Shortcuts) File.Delete(file);
        // The background check, when it was turned on. An error only means that there was none.
        using (var p = Process.Start(new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, "schtasks.exe"), "/Delete /F /TN \"" + App.Name + "\"") { UseShellExecute = false, CreateNoWindow = true })) p.WaitForExit();
        Registry.LocalMachine.DeleteSubKey(Key, false);
        // A running file cannot delete itself. rmdir without /s leaves a folder that holds anything else.
        string system = Environment.SystemDirectory;
        Process.Start(new ProcessStartInfo(Path.Combine(system, "cmd.exe"), "/d /c \"\"" + Path.Combine(system, "ping.exe") + "\" -n 4 127.0.0.1 >nul & del \"" + uninstaller + "\" & rmdir \"" + folder + "\"\"")
        { UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = system });
    }
}

sealed class SetupForm : Form
{
    public SetupForm()
    {
        float scale;
        using (Graphics g = CreateGraphics()) scale = g.DpiX / 96;
        Func<int, int> s = v => (int)Math.Round(v * scale);
        AutoScaleMode = AutoScaleMode.None;
        Text = "Instalator " + App.Name + " " + App.Version;
        Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);
        Font = new Font("Segoe UI", 9.75f);
        BackColor = Color.White;
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = MinimizeBox = false;
        StartPosition = FormStartPosition.CenterScreen;
        ClientSize = new Size(s(500), s(250));

        var title = new Label { Text = App.Name, Font = new Font("Segoe UI Semibold", 16), AutoSize = true, Location = new Point(s(20), s(16)) };
        var label = new Label { Text = "Folder instalacji:", AutoSize = true, Location = new Point(s(22), s(68)) };
        var folder = new TextBox { Text = Setup.DefaultFolder(), Location = new Point(s(24), s(92)), Width = s(350), AccessibleName = "Folder instalacji" };
        var browse = new Button { Text = "Zmień…", Location = new Point(s(384), s(90)), Size = new Size(s(92), s(30)) };
        var desktop = new CheckBox { Text = "Utwórz skrót na pulpicie", Checked = true, AutoSize = true, Location = new Point(s(24), s(134)) };
        var install = new Button { Text = "Zainstaluj", Location = new Point(s(266), s(200)), Size = new Size(s(110), s(32)) };
        var cancel = new Button { Text = "Anuluj", Location = new Point(s(384), s(200)), Size = new Size(s(92), s(32)) };
        Controls.AddRange(new Control[] { title, label, folder, browse, desktop, install, cancel });
        AcceptButton = install;
        CancelButton = cancel;
        cancel.Click += (o, e) => Close();
        browse.Click += (o, e) =>
        {
            using (var d = new FolderBrowserDialog())
                if (d.ShowDialog(this) == DialogResult.OK) folder.Text = Path.Combine(d.SelectedPath, App.Name);
        };
        install.Click += (o, e) =>
        {
            try
            {
                string exe = Setup.Install(folder.Text, desktop.Checked);
                if (MessageBox.Show(this, "Instalacja zakończona. Uruchomić program?", Text, MessageBoxButtons.YesNo, MessageBoxIcon.Information) == DialogResult.Yes) Process.Start(exe);
                Close();
            }
            catch (Exception x) { Setup.ShowError(x); }
        };
    }
}
