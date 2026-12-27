// Safe cleaning: finds files that programs recreate by themselves and deletes exactly what the preview showed.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using System.Windows.Forms;
using Microsoft.Win32.SafeHandles;

sealed class CleanGroup
{
    public string Name, Note = "", Process; // Process: must not run while its files are deleted
    public List<Node> Files = new List<Node>();
    public long Size;
    public int Count;
    public bool IsBin;

    public bool InUse { get { return Process != null && System.Diagnostics.Process.GetProcessesByName(Process).Length > 0; } }
}

static class Cleaner
{
    // The current user and Windows only: other accounts may be in use.
    public static List<CleanGroup> Find()
    {
        string local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), windows = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
        var groups = new List<CleanGroup>
        {
            // Not %TEMP%: that variable can point anywhere, even at a folder with real data.
            Group("Pliki tymczasowe", "Starsze niż 7 dni, bez otwartych archiwów", null, true, local + @"\Temp", windows + @"\Temp"),
            Group("Pobrane aktualizacje Windows", "Starsze niż 7 dni", null, true, windows + @"\SoftwareDistribution\Download"),
            Chromium("Chrome", "chrome", local + @"\Google\Chrome\User Data"),
            Chromium("Edge", "msedge", local + @"\Microsoft\Edge\User Data"),
            Chromium("Brave", "brave", local + @"\BraveSoftware\Brave-Browser\User Data"),
            Chromium("Vivaldi", "vivaldi", local + @"\Vivaldi\User Data"),
            Chromium("Opera", "opera", local + @"\Opera Software"),
            Group("Cache: Firefox", "", "firefox", false, Subfolders(local + @"\Mozilla\Firefox\Profiles").Select(p => p + @"\cache2").ToArray()),
        };
        var bin = new BinInfo { Size = Marshal.SizeOf(typeof(BinInfo)) };
        if (SHQueryRecycleBin(null, ref bin) == 0) groups.Add(new CleanGroup { Name = "Kosz", Note = "Na wszystkich dyskach", IsBin = true, Size = bin.Bytes, Count = (int)bin.Items });
        return groups.Where(g => g.Count > 0).ToList();
    }

    static CleanGroup Chromium(string name, string process, string data)
    {
        // Only caches. Cookies, history, passwords and site data stay.
        var caches = new[] { data }.Concat(Subfolders(data)).SelectMany(p => new[] { @"\Cache", @"\Code Cache", @"\GPUCache" }.Select(c => p + c));
        return Group("Cache: " + name, "", process, false, caches.ToArray());
    }

    static string[] Subfolders(string path)
    {
        try { return Directory.Exists(path) ? Directory.GetDirectories(path) : new string[0]; }
        catch (UnauthorizedAccessException) { return new string[0]; }
    }

    // 7-Zip, WinRAR and Explorer unpack opened archives to Temp. People edit documents there and have no other copy.
    static readonly Regex FromArchive = new Regex(@"^(7z|Rar\$|Temp\d+_)", RegexOptions.IgnoreCase);

    public static CleanGroup Group(string name, string note, string process, bool onlyOld, params string[] folders)
    {
        long limit = DateTime.Now.AddDays(-7).ToFileTime();
        var g = new CleanGroup { Name = name, Note = note, Process = process };
        foreach (string f in folders)
        {
            Node tree = new Scanner().Scan(f);
            tree.Children.RemoveAll(n => n.IsFolder && FromArchive.IsMatch(n.Name));
            g.Files.AddRange(Analysis.AllFiles(tree, false).Where(n => !onlyOld || n.Used < limit));
        }
        g.Size = g.Files.Sum(n => n.Size);
        g.Count = g.Files.Count;
        return g;
    }

    // Returns the freed bytes. Files in use are left alone and counted as skipped.
    public static long Clean(CleanGroup g, IntPtr owner, ref int skipped)
    {
        if (g.InUse) { skipped += g.Count; return 0; }
        if (g.IsBin)
        {
            if (SHEmptyRecycleBin(owner, null, 7) == 0) return g.Size; // no question, progress or sound
            skipped += g.Count;
            return 0;
        }
        long freed = 0;
        var emptied = new HashSet<Node>();
        foreach (Node n in g.Files)
            if (DeleteExact(n.FullPath)) { freed += n.Size; emptied.Add(n.Parent); } else skipped++;
        // Remove folders that we emptied, but never the starting folder. RemoveDirectory refuses when anything is left.
        foreach (Node start in emptied.OrderByDescending(x => x.FullPath.Length))
            for (Node n = start; n.Parent != null && RemoveDirectory(Native.LongPath(n.FullPath)); n = n.Parent) { }
        return freed;
    }

    // As administrator we delete from folders where anyone can write. Checking the opened file's real path
    // stops a folder swapped for a link from sending the deletion somewhere else.
    static bool DeleteExact(string path)
    {
        string full = Native.LongPath(path);
        using (SafeFileHandle h = CreateFile(full, 0x10000, 7, IntPtr.Zero, 3, 0x200000, IntPtr.Zero)) // DELETE, do not follow links
        {
            if (h.IsInvalid) return false;
            var real = new StringBuilder(33000);
            if (GetFinalPathNameByHandle(h, real, real.Capacity, 0) == 0 || !string.Equals(real.ToString(), full, StringComparison.OrdinalIgnoreCase)) return false;
            byte delete = 1;
            return SetFileInformationByHandle(h, 4, ref delete, 1);
        }
    }

    [StructLayout(LayoutKind.Sequential)]
    struct BinInfo { public int Size; public long Bytes, Items; }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] static extern int SHQueryRecycleBin(string root, ref BinInfo info);
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] static extern int SHEmptyRecycleBin(IntPtr owner, string root, int flags);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern bool RemoveDirectory(string path);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern SafeFileHandle CreateFile(string path, uint access, int share, IntPtr security, int mode, int flags, IntPtr template);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern int GetFinalPathNameByHandle(SafeFileHandle h, StringBuilder path, int size, int flags);
    [DllImport("kernel32.dll")] static extern bool SetFileInformationByHandle(SafeFileHandle h, int kind, ref byte info, int size);
}

sealed class CleanForm : Form
{
    const int PreviewCount = 500;
    readonly SmoothList groups = new SmoothList { Dock = DockStyle.Top, View = View.Details, CheckBoxes = true, FullRowSelect = true, HideSelection = false, MultiSelect = false, AccessibleName = "Co wyczyścić" };
    readonly SmoothList files = new SmoothList { Dock = DockStyle.Fill, View = View.Details, FullRowSelect = true, AccessibleName = "Podgląd plików" };
    readonly Label title = new Label { Dock = DockStyle.Top, TextAlign = ContentAlignment.MiddleLeft, UseMnemonic = false };
    readonly Button clean = new Button { Text = "Wyczyść zaznaczone", AutoSize = true }, close = new Button { Text = "Zamknij", AutoSize = true, DialogResult = DialogResult.Cancel };

    public CleanForm(Form owner, Func<int, int> s)
    {
        AutoScaleMode = AutoScaleMode.None;
        Font = owner.Font;
        Icon = owner.Icon;
        Text = "Bezpieczne czyszczenie";
        BackColor = Color.White;
        ClientSize = new Size(s(820), s(600));
        MinimumSize = new Size(s(600), s(420));
        StartPosition = FormStartPosition.CenterParent;
        ShowInTaskbar = MinimizeBox = false;
        groups.Height = s(230);
        groups.Columns.Add("Co", s(260));
        groups.Columns.Add("Rozmiar", s(100), HorizontalAlignment.Right);
        groups.Columns.Add("Pliki", s(90), HorizontalAlignment.Right);
        groups.Columns.Add("Uwagi", s(330));
        files.Columns.Add("Plik", s(560));
        files.Columns.Add("Rozmiar", s(90), HorizontalAlignment.Right);
        files.Columns.Add("Zmodyfikowano", s(130));
        title.Height = s(34);
        var bar = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = s(48), FlowDirection = FlowDirection.RightToLeft, Padding = new Padding(s(8)) };
        bar.Controls.Add(close);
        bar.Controls.Add(clean);
        Controls.Add(files);
        Controls.Add(title);
        Controls.Add(groups);
        Controls.Add(bar);
        CancelButton = close;
        groups.ItemChecked += (o, e) => UpdateButton();
        groups.SelectedIndexChanged += (o, e) => ShowFiles();
        clean.Click += (o, e) => Clean();
        Shown += (o, e) => LoadGroups();
    }

    async void LoadGroups()
    {
        groups.Enabled = clean.Enabled = false;
        title.Text = "Szukam plików…";
        groups.Items.Clear();
        files.Items.Clear();
        var found = await Task.Run(() => Cleaner.Find());
        if (IsDisposed) return;
        foreach (CleanGroup g in found)
            // The bin can hold something the customer still wants, so it is never preselected.
            groups.Items.Add(new ListViewItem(new[] { g.Name, Files.Format(g.Size), g.Count.ToString("N0"), g.InUse ? "Najpierw zamknij ten program" : g.Note }) { Tag = g, Checked = !g.IsBin && !g.InUse });
        groups.Enabled = true;
        if (groups.Items.Count > 0) groups.Items[0].Selected = true;
        ShowFiles();
        UpdateButton();
    }

    List<CleanGroup> Checked() { return groups.CheckedItems.Cast<ListViewItem>().Select(i => (CleanGroup)i.Tag).ToList(); }

    void UpdateButton()
    {
        var c = Checked();
        clean.Enabled = groups.Enabled && c.Count > 0;
        clean.Text = "Wyczyść zaznaczone (" + Files.Format(c.Sum(g => g.Size)) + ")";
    }

    void ShowFiles()
    {
        files.Items.Clear();
        if (groups.SelectedItems.Count == 0) { title.Text = groups.Items.Count == 0 ? "Nie ma nic do wyczyszczenia." : "Zaznacz pozycję, aby zobaczyć jej pliki."; return; }
        var g = (CleanGroup)groups.SelectedItems[0].Tag;
        title.Text = g.Name + (g.Count > PreviewCount ? ": " + PreviewCount + " największych z " + g.Count.ToString("N0") + " plików" : "");
        var rows = g.IsBin ? BinRows() : Analysis.Largest(g.Files, PreviewCount).Select(n => new ListViewItem(new[] { n.FullPath, Files.Format(n.Size), Files.Date(n.Modified) }));
        files.Items.AddRange(rows.ToArray());
    }

    static IEnumerable<ListViewItem> BinRows()
    {
        dynamic shell = Activator.CreateInstance(Type.GetTypeFromProgID("Shell.Application"));
        dynamic bin = shell.NameSpace(10), items = bin.Items();
        var rows = new List<ListViewItem>();
        for (int i = 0; i < Math.Min((int)items.Count, PreviewCount); i++)
        {
            dynamic item = items.Item(i);
            rows.Add(new ListViewItem(new[] { (string)bin.GetDetailsOf(item, 1) + "\\" + (string)item.Name, Files.Format((long)item.Size), ((DateTime)item.ModifyDate).ToString("g") }));
        }
        return rows;
    }

    async void Clean()
    {
        var chosen = Checked();
        if (MessageBox.Show(this, "Usunąć trwale " + Files.Format(chosen.Sum(g => g.Size)) + "?\n\n" + string.Join("\n", chosen.Select(g => g.Name)), Text, MessageBoxButtons.YesNo, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2) != DialogResult.Yes) return;
        groups.Enabled = clean.Enabled = close.Enabled = ControlBox = false;
        title.Text = "Usuwanie…";
        int skipped = 0;
        IntPtr owner = Handle;
        long freed = await Task.Run(() => { long sum = 0; foreach (CleanGroup g in chosen) sum += Cleaner.Clean(g, owner, ref skipped); return sum; });
        close.Enabled = ControlBox = true;
        MessageBox.Show(this, "Zwolniono " + Files.Format(freed) + "." + (skipped > 0 ? "\nPominięto pliki w użyciu lub bez dostępu: " + skipped.ToString("N0") + "." : ""), Text, MessageBoxButtons.OK, MessageBoxIcon.Information);
        LoadGroups();
    }
}
