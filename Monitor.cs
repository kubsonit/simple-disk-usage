// Disk health window and the background check that warns before a disk fails or fills up.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Security;
using System.Security.Principal;
using System.Threading.Tasks;
using System.Windows.Forms;

static class Monitor
{
    public const string Argument = "--check";

    // Every reading also goes to the history, so growth shows up at the next one.
    public static List<Disk> ReadDisks() { List<string> news; return ReadDisks(out news); }

    static List<Disk> ReadDisks(out List<string> news)
    {
        var disks = Disk.ReadAll();
        news = new List<string>();
        try { news = SmartHistory.Update(disks, DateTime.Today); }
        catch (IOException) { } // the reading itself is still good
        catch (UnauthorizedAccessException) { }
        return disks;
    }

    static Dictionary<string, List<SpacePoint>> UpdateSpace(List<DriveInfo> drives)
    {
        try { return SpaceHistory.Update(drives, DateTime.Today); }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
        return new Dictionary<string, List<SpacePoint>>();
    }

    public static List<string> Advise(List<Disk> disks)
    {
        var drives = SpaceHistory.RealDrives(disks).ToList();
        return Advice.Recommend(disks, drives, UpdateSpace(drives), DateTime.Today);
    }

    // --- background check, started by Windows Task Scheduler ---

    public static void Run()
    {
        List<string> news;
        var disks = ReadDisks(out news);
        var drives = SpaceHistory.RealDrives(disks).ToList();
        var warned = Store.Load<Dictionary<string, string>>("warned");
        var alerts = Alerts(disks, news, drives.ToDictionary(d => d.Name, d => Tuple.Create(Snapshot.VolumeKey(d.Name), d.TotalFreeSpace, d.TotalSize)), UpdateSpace(drives), warned, DateTime.Today);
        try { Store.Save("warned", warned); } catch (IOException) { } catch (UnauthorizedAccessException) { }
        if (alerts.Count == 0) return;
        using (var icon = new NotifyIcon { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath), Text = App.Name, Visible = true })
        using (var end = new Timer { Interval = 5 * 60 * 1000 })
        {
            string text = string.Join("\n", alerts);
            Action open = () => { Process.Start(Application.ExecutablePath); Application.Exit(); };
            icon.BalloonTipClicked += (s, e) => open();
            icon.MouseClick += (s, e) => open();
            end.Tick += (s, e) => Application.Exit();
            end.Start();
            icon.ShowBalloonTip(30000, "Sprawdź dyski", text.Length > 250 ? text.Substring(0, 250) : text, ToolTipIcon.Warning);
            Application.Run();
        }
    }

    // New errors are reported at once, lasting problems once a week.
    public static List<string> Alerts(List<Disk> disks, List<string> news, Dictionary<string, Tuple<string, long, long>> drives, Dictionary<string, List<SpacePoint>> space, Dictionary<string, string> warned, DateTime today)
    {
        var alerts = new List<string>(news);
        Action<string, string> weekly = (key, text) =>
        {
            string last;
            if (warned.TryGetValue(key, out last) && (today - Store.Day(last)).TotalDays < 7) return;
            warned[key] = Store.Day(today);
            alerts.Add(text);
        };
        foreach (Disk d in disks.Where(d => d.Health == Health.Bad)) weekly(d.Key, d.Model + ": zły stan. Zrób kopię danych.");
        foreach (var d in drives)
        {
            string key = d.Value.Item1;
            int? days = key != null && space.ContainsKey(key) ? SpaceHistory.DaysLeft(space[key], today) : null;
            if (days <= 30) weekly("space " + key, "Dysk " + d.Key + " zapełni się " + SpaceHistory.InWords(days.Value) + ".");
            else if (d.Value.Item2 < d.Value.Item3 / 20) weekly("space " + key, "Dysk " + d.Key + " jest prawie pełny: wolne " + Files.Format(d.Value.Item2) + ".");
        }
        return alerts;
    }

    // --- turning it on and off ---

    static int Tasks(string arguments)
    {
        using (var p = Process.Start(new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, "schtasks.exe"), arguments) { UseShellExecute = false, CreateNoWindow = true }))
        {
            p.WaitForExit();
            return p.ExitCode;
        }
    }

    public static bool Enabled { get { return Tasks("/Query /TN \"" + App.Name + "\"") == 0; } }

    public static bool Enable(bool on)
    {
        if (!on) return Tasks("/Delete /F /TN \"" + App.Name + "\"") == 0;
        string file = Path.Combine(Path.GetTempPath(), "SimpleDiskUsage-" + Guid.NewGuid().ToString("N") + ".xml");
        try
        {
            File.WriteAllText(file, TaskXml(WindowsIdentity.GetCurrent().Name, Application.ExecutablePath, Snapshot.IsAdmin), System.Text.Encoding.Unicode);
            return Tasks("/Create /F /TN \"" + App.Name + "\" /XML \"" + file + "\"") == 0;
        }
        finally { File.Delete(file); }
    }

    public static string TaskXml(string user, string exe, bool admin)
    {
        user = SecurityElement.Escape(user);
        return "<?xml version=\"1.0\" encoding=\"UTF-16\"?><Task version=\"1.2\" xmlns=\"http://schemas.microsoft.com/windows/2004/02/mit/task\"><Triggers>"
            + "<LogonTrigger><UserId>" + user + "</UserId><Delay>PT5M</Delay></LogonTrigger>"
            + "<CalendarTrigger><StartBoundary>2026-01-01T12:00:00</StartBoundary><ScheduleByDay><DaysInterval>1</DaysInterval></ScheduleByDay></CalendarTrigger></Triggers>"
            + "<Principals><Principal id=\"a\"><UserId>" + user + "</UserId><LogonType>InteractiveToken</LogonType><RunLevel>" + (admin ? "HighestAvailable" : "LeastPrivilege") + "</RunLevel></Principal></Principals>"
            + "<Settings><DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries><StopIfGoingOnBatteries>false</StopIfGoingOnBatteries><StartWhenAvailable>true</StartWhenAvailable><ExecutionTimeLimit>PT15M</ExecutionTimeLimit></Settings>"
            + "<Actions Context=\"a\"><Exec><Command>" + SecurityElement.Escape(exe) + "</Command><Arguments>" + Argument + "</Arguments></Exec></Actions></Task>";
    }
}

sealed class HealthForm : Form
{
    public HealthForm(Form owner, Func<int, int> s)
    {
        AutoScaleMode = AutoScaleMode.None;
        Font = owner.Font;
        Icon = owner.Icon;
        Text = "Stan dysków (SMART)";
        BackColor = Color.White;
        ClientSize = new Size(s(1080), s(500));
        StartPosition = FormStartPosition.CenterParent;
        ShowInTaskbar = MinimizeBox = false;
        var list = MakeList("Dyski", s, new[] { "Dysk", "Litery", "Typ", "Rozmiar", "Stan", "Temperatura", "Czas pracy", "Żywotność SSD", "Zapisano", "Uwagi" }, new[] { 240, 60, 80, 80, 80, 90, 90, 100, 80, 170 });
        var past = MakeList("Historia zaznaczonego dysku", s, new[] { "Data", "Temperatura", "Czas pracy", "Żywotność SSD", "Zapisano", "Błędy" }, new[] { 120, 100, 100, 110, 100, 520 });
        var title = new Label { Dock = DockStyle.Top, Height = s(34), Padding = new Padding(s(8), 0, 0, 0), TextAlign = ContentAlignment.MiddleLeft, Font = new Font("Segoe UI Semibold", 9.75f), Text = "Historia" };
        var note = new Label { Dock = DockStyle.Bottom, Height = s(44), Padding = new Padding(s(8), 0, s(8), 0), TextAlign = ContentAlignment.MiddleLeft, Text = "Odczytywanie…" };
        var watch = new CheckBox { Dock = DockStyle.Bottom, Height = s(34), Padding = new Padding(s(10), 0, 0, 0), Text = "Ostrzegaj w tle o błędach dysku i kończącym się miejscu (raz dziennie i po zalogowaniu)", Enabled = false };
        list.Dock = DockStyle.Top;
        list.Height = s(210);
        past.Dock = DockStyle.Fill;
        Controls.Add(past);
        Controls.Add(title);
        Controls.Add(list);
        Controls.Add(watch);
        Controls.Add(note);
        KeyPreview = true;
        KeyDown += (o, e) => { if (e.KeyCode == Keys.Escape) Close(); };
        list.SelectedIndexChanged += (o, e) =>
        {
            past.Items.Clear();
            if (list.SelectedItems.Count == 0) return;
            var d = (Disk)list.SelectedItems[0].Tag;
            title.Text = "Historia: " + d.Model;
            foreach (Reading r in Enumerable.Reverse(SmartHistory.Of(d)))
                past.Items.Add(new ListViewItem(new[] { Store.Day(r.Date).ToString("d MMM yyyy"), Unit(r.Temperature, " °C"), Unit(r.Hours, " h"), Unit(r.LifeLeft, "%"), r.Written == null ? "" : Files.Format(r.Written.Value), string.Join(", ", r.Errors.Where(x => x.Value > 0).Select(x => x.Key.ToLower() + ": " + x.Value)) }));
        };
        Shown += async (o, e) =>
        {
            bool enabled = false;
            var disks = await Task.Run(() => { enabled = Monitor.Enabled; return Monitor.ReadDisks(); }); // a sleeping disk needs seconds to spin up
            if (IsDisposed) return;
            foreach (Disk d in disks)
            {
                string notes = string.Join("; ", d.Notes);
                list.Items.Add(new ListViewItem(new[] { d.Model, d.Letters, d.Bus + (d.Ssd ? " SSD" : ""), Files.Format(d.Size), d.HealthText, Unit(d.Temperature, " °C"), Unit(d.Hours, " h"), Unit(d.LifeLeft, "%"), d.Written == null ? "" : Files.Format(d.Written.Value), notes })
                { Tag = d, ToolTipText = notes, BackColor = d.Health == Health.Bad ? Color.FromArgb(255, 226, 220) : d.Health == Health.Warning ? Color.FromArgb(255, 243, 205) : Color.White });
            }
            if (list.Items.Count > 0) list.Items[0].Selected = true;
            note.Text = "„Dobry” znaczy, że dysk nie zgłasza problemów. Nie wyklucza to nagłej awarii." + (Snapshot.IsAdmin ? "" : " Dyski w stacjach USB wymagają uruchomienia programu jako administrator.");
            watch.Checked = enabled;
            // A task needs a program that stays in place and that others cannot replace.
            watch.Enabled = enabled || Release.IsInstalled;
            if (!watch.Enabled) watch.Text += ": tylko w zainstalowanym programie";
            bool undo = false;
            watch.CheckedChanged += async (x, y) =>
            {
                if (undo) return;
                bool on = watch.Checked;
                watch.Enabled = false;
                bool ok = await Task.Run(() => Monitor.Enable(on));
                if (IsDisposed) return;
                watch.Enabled = true;
                if (ok) return;
                undo = true;
                watch.Checked = !on;
                undo = false;
                MessageBox.Show(this, "Nie udało się zmienić ustawienia. Uruchom program jako administrator.", App.Name, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            };
        };
    }

    static string Unit(long? value, string unit) { return value == null ? "" : value.Value.ToString("N0") + unit; }

    static ListView MakeList(string name, Func<int, int> s, string[] heads, int[] widths)
    {
        var list = new SmoothList { View = View.Details, FullRowSelect = true, HideSelection = false, MultiSelect = false, ShowItemToolTips = true, BorderStyle = BorderStyle.None, AccessibleName = name, SmallImageList = new ImageList { ImageSize = new Size(1, s(28)) } };
        for (int i = 0; i < heads.Length; i++) list.Columns.Add(heads[i], s(widths[i]));
        return list;
    }
}
