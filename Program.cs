// Simple Disk Usage: shows what takes up space on a disk. Build with build.ps1.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows.Forms;

static class Program
{
    [STAThread]
    static int Main(string[] args)
    {
        Native.RtlSetProcessPlaceholderCompatibilityMode(2); // show OneDrive files as they are, so cloud-only ones count as 0
        if (args.Length == 1 && args[0] == "--selftest")
        {
            try { SelfTest.Run(); return 0; }
            catch (Exception e) { Console.Error.WriteLine(e); return 1; }
        }
        Application.EnableVisualStyles();
        if (args.Length == 1 && args[0] == Monitor.Argument) { Monitor.Run(); return 0; }
        Native.EnableBackupPrivilege();
        Application.SetCompatibleTextRenderingDefault(false);
        Application.Run(new MainForm());
        return 0;
    }
}

enum FolderView { Folders, Growth, Largest, Old, Duplicates, Types, Map } // same order as the list in the window

sealed class MainForm : Form
{
    const int ListCount = 500;
    static readonly Color Paper = Color.FromArgb(241, 242, 244), Graphite = Color.FromArgb(30, 33, 38), Soft = Color.FromArgb(71, 76, 85), Mist = Color.FromArgb(214, 217, 222), Signal = Color.FromArgb(255, 67, 38), Selected = Color.FromArgb(255, 226, 220), Shade = Color.FromArgb(246, 247, 249);

    readonly float scale;
    readonly Font glyphs, bold;
    readonly ListBox drives = new ListBox { Dock = DockStyle.Fill, DrawMode = DrawMode.OwnerDrawFixed, BorderStyle = BorderStyle.None, BackColor = Paper, IntegralHeight = false, AccessibleName = "Dyski" };
    readonly SmoothList list = new SmoothList { Dock = DockStyle.Fill, View = View.Details, VirtualMode = true, OwnerDraw = true, FullRowSelect = true, HideSelection = false, BorderStyle = BorderStyle.None, HeaderStyle = ColumnHeaderStyle.Nonclickable, AccessibleName = "Zawartość folderu", Visible = false };
    readonly Label hint = new Label { Dock = DockStyle.Fill, TextAlign = ContentAlignment.MiddleCenter, ForeColor = Soft, Text = "Kliknij dysk po lewej, aby sprawdzić, co zajmuje miejsce." };
    readonly FlowLayoutPanel path = new FlowLayoutPanel { Anchor = AnchorStyles.Left | AnchorStyles.Right, AutoSize = true, AccessibleName = "Ścieżka" }; // wraps, so a long path stays visible
    readonly ToolTip tip = new ToolTip();
    readonly Label status = new Label { Dock = DockStyle.Fill, TextAlign = ContentAlignment.MiddleLeft, AutoEllipsis = true, UseMnemonic = false, ForeColor = Soft };
    readonly Button copy, update, up, rescan, pick, free, clean, health, service, what, show, delete;
    readonly ComboBox views = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, AccessibleName = "Widok" };
    readonly Treemap map;
    readonly Timer progress = new Timer { Interval = 200 }, hourly = new Timer { Interval = 60 * 60 * 1000 };
    Release available; // a newer version, or null

    Node folder; // the open folder, null before the first scan
    List<Node> rows = new List<Node>();
    Job job; // not null while something slow is running
    string jobText;
    bool busy;
    Scanner lastScan;
    Snapshot before; // an earlier scan of the same disk, or null
    string typeFilter; // the opened file type in the Types view
    List<List<Node>> duplicates;
    Node duplicatesFolder;
    readonly HashSet<Node> shaded = new HashSet<Node>(); // every second group of duplicates

    public MainForm()
    {
        using (Graphics g = CreateGraphics()) scale = g.DpiX / 96;
        AutoScaleMode = AutoScaleMode.None;
        Text = App.Name;
        Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);
        Font = new Font("Segoe UI", 9.75f);
        glyphs = new Font("Segoe Fluent Icons", 10.5f); // Windows 11
        if (glyphs.Name != "Segoe Fluent Icons") glyphs = new Font("Segoe MDL2 Assets", 10.5f); // Windows 10
        BackColor = Color.White;
        ForeColor = Graphite;
        ClientSize = new Size(S(1040), S(660));
        MinimumSize = new Size(S(760), S(420));
        StartPosition = FormStartPosition.CenterScreen;

        copy = MakeButton("\uE8C8", () => Copy(folder.FullPath));
        copy.Font = glyphs;
        copy.FlatAppearance.BorderSize = 0;
        copy.Padding = Padding.Empty;
        copy.Margin = new Padding(S(4), 0, 0, 0);
        copy.AutoSize = false;
        copy.Size = new Size(S(28), S(26));
        copy.AccessibleName = "Kopiuj ścieżkę";
        tip.SetToolTip(copy, copy.AccessibleName);
        up = MakeButton("W górę", GoUp);
        rescan = MakeButton("Skanuj ponownie", RescanOrStop);
        pick = MakeButton("Wybierz folder…", PickFolder);
        show = MakeButton("Pokaż w Eksploratorze", ShowInExplorer);
        delete = MakeButton("Usuń do Kosza", () => DeleteSelected(false));
        clean = MakeButton("Czyszczenie…", () => { using (var f = new CleanForm(this, S)) f.ShowDialog(this); LoadDrives(); });
        health = MakeButton("Stan dysków…", () => { using (var f = new HealthForm(this, S)) f.ShowDialog(this); });
        free = MakeButton("Zwolnij miejsce…", FreeUpSpace);
        what = MakeButton("Co to jest?", ExplainSelected);
        var serviceMenu = new ContextMenuStrip();
        service = MakeButton("Serwis  ▾", () => serviceMenu.Show(service, new Point(service.Width, 0)));
        serviceMenu.Items.Add("Przyjęcie komputera", null, (s, e) => StartVisit());
        serviceMenu.Items.Add("Wydanie komputera…", null, (s, e) => FinishVisit());
        serviceMenu.Items.Add(new ToolStripSeparator());
        serviceMenu.Items.Add("Raport o dysku…", null, (s, e) => MakeReport());
        serviceMenu.Items.Add("Kontrola przed wymianą dysku", null, (s, e) => CheckReplacement());
        serviceMenu.Opening += (s, e) =>
        {
            string started = Visit.Current.Started;
            serviceMenu.Items[0].Text = started == null ? "Przyjęcie komputera" : "Przyjęcie od nowa (obecne: " + started + ")";
            serviceMenu.Items[1].Enabled = started != null;
            serviceMenu.Items[3].Enabled = serviceMenu.Items[4].Enabled = Ready;
        };
        update = MakeButton("Sprawdź aktualizacje", UpdateClicked);
        hourly.Tick += (s, e) => CheckForUpdate(false);
        Shown += (s, e) => { hourly.Start(); CheckForUpdate(false); };
        views.Items.AddRange(new object[] { "Foldery", "Co urosło", "Największe pliki", "Stare duże pliki", "Duplikaty", "Rodzaje plików", "Mapa" });
        views.SelectedIndex = 0;
        views.Width = S(150);
        views.SelectedIndexChanged += (s, e) => { typeFilter = null; if (folder != null && !busy) Open(folder); };
        map = new Treemap(scale) { Dock = DockStyle.Fill, Visible = false, AccessibleName = "Mapa, te same dane pokazuje widok Foldery" };
        map.SelectionChanged += UpdateButtons;
        map.DoubleClick += (s, e) => OpenSelected();

        hint.Font = new Font(Font.FontFamily, 12);
        bold = new Font("Segoe UI Semibold", 9.75f);
        drives.ItemHeight = S(68);
        drives.DrawItem += DrawDrive;
        drives.MouseClick += (s, e) => { int i = drives.IndexFromPoint(e.Location); if (i >= 0) StartScan(((DriveInfo)drives.Items[i]).Name); };
        drives.KeyDown += (s, e) => { if (e.KeyCode == Keys.Enter && drives.SelectedItem != null) StartScan(((DriveInfo)drives.SelectedItem).Name); };

        foreach (string c in new[] { "Nazwa", "Rozmiar", "Udział", "Pliki", "Zmodyfikowano", "Zmiana" }) list.Columns.Add(c);
        list.Columns[1].TextAlign = list.Columns[3].TextAlign = list.Columns[5].TextAlign = HorizontalAlignment.Right;
        int[] widths = { 0, 90, 170, 80, 130, 0 };
        for (int i = 1; i < 6; i++) list.Columns[i].Width = S(widths[i]);
        list.SmallImageList = new ImageList { ImageSize = new Size(1, S(30)) }; // sets the row height
        list.Resize += (s, e) => FitColumns();
        list.RetrieveVirtualItem += (s, e) => e.Item = MakeRow(e.ItemIndex);
        list.DrawColumnHeader += (s, e) => e.DrawDefault = true;
        list.DrawSubItem += DrawCell;
        list.SelectedIndexChanged += (s, e) => UpdateButtons();
        list.VirtualItemsSelectionRangeChanged += (s, e) => UpdateButtons();
        list.DoubleClick += (s, e) => OpenSelected();
        list.KeyDown += ListKey;
        list.ContextMenuStrip = map.ContextMenuStrip = MakeMenu();

        var left = new Panel { Dock = DockStyle.Left, Width = S(250), BackColor = Paper, Padding = new Padding(S(10)) };
        var tools = new FlowLayoutPanel { Dock = DockStyle.Bottom, FlowDirection = FlowDirection.TopDown, WrapContents = false, AutoSize = true };
        foreach (Button b in new[] { pick, free, clean, health, service, update })
        {
            b.MinimumSize = new Size(S(222), 0);
            tools.Controls.Add(b);
        }
        left.Controls.Add(drives);
        left.Controls.Add(tools);

        Panel top = MakeBar(DockStyle.Top, path, new Control[] { up }, new Control[] { views, rescan });
        Panel bottom = MakeBar(DockStyle.Bottom, status, new Control[0], new Control[] { what, show, delete });
        // Docking runs from the last added control to the first.
        Controls.Add(list);
        Controls.Add(map);
        Controls.Add(hint);
        Controls.Add(top);
        Controls.Add(bottom);
        Controls.Add(left);

        progress.Tick += (s, e) => { if (job != null) hint.Text = jobText + "\n\n" + Files.Format(job.Bytes) + (job.Files == 0 ? "" : ", plików: " + job.Files.ToString("N0")); };
        LoadDrives();
        UpdateButtons();
    }

    int S(int v) { return (int)Math.Round(v * scale); }

    Button MakeButton(string text, Action click)
    {
        var b = new Button { Text = text, AutoSize = true };
        Style(b);
        b.Click += (s, e) => click();
        return b;
    }

    void Style(ButtonBase b)
    {
        b.FlatStyle = FlatStyle.Flat;
        b.FlatAppearance.BorderColor = Mist;
        b.BackColor = Color.White;
        b.Padding = new Padding(S(4), S(1), S(4), S(1));
        b.Margin = new Padding(S(3));
    }

    Panel MakeBar(DockStyle dock, Control text, Control[] before, Control[] after)
    {
        var bar = new TableLayoutPanel { Dock = dock, AutoSize = true, MinimumSize = new Size(0, S(50)), RowCount = 1, ColumnCount = before.Length + 1 + after.Length, Padding = new Padding(S(8), S(5), S(8), S(5)) };
        foreach (Control c in before.Concat(new Control[] { text }).Concat(after))
        {
            bar.ColumnStyles.Add(c == text ? new ColumnStyle(SizeType.Percent, 100) : new ColumnStyle(SizeType.AutoSize));
            if (c != text) c.Anchor = AnchorStyles.None;
            bar.Controls.Add(c);
        }
        return bar;
    }

    ContextMenuStrip MakeMenu()
    {
        var menu = new ContextMenuStrip();
        menu.Items.Add("Co to jest?", null, (s, e) => ExplainSelected());
        menu.Items.Add("Pokaż w Eksploratorze", null, (s, e) => ShowInExplorer());
        menu.Items.Add("Kopiuj ścieżkę", null, (s, e) => Copy(string.Join(Environment.NewLine, Selection().Select(n => n.FullPath))));
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add("Przenieś na inny dysk…", null, (s, e) => MoveSelected());
        menu.Items.Add("Usuń do Kosza", null, (s, e) => DeleteSelected(false));
        menu.Items.Add("Usuń trwale…", null, (s, e) => DeleteSelected(true));
        menu.Opening += (s, e) => e.Cancel = Selection().Count == 0;
        return menu;
    }

    // --- drives ---

    void LoadDrives()
    {
        // shortcut: no network drives, a disconnected one freezes the window; "Wybierz folder" opens them
        var ready = DriveInfo.GetDrives().Where(d => (d.DriveType == DriveType.Fixed || d.DriveType == DriveType.Removable) && d.IsReady).ToArray();
        var selected = drives.SelectedItem as DriveInfo;
        drives.Items.Clear();
        drives.Items.AddRange(ready);
        if (selected != null) drives.SelectedIndex = Array.FindIndex(ready, d => d.Name == selected.Name);
    }

    protected override void WndProc(ref Message m)
    {
        base.WndProc(ref m);
        // WM_DEVICECHANGE: a disk was connected (0x8000) or removed (0x8004)
        if (m.Msg == 0x219 && ((int)m.WParam == 0x8000 || (int)m.WParam == 0x8004)) BeginInvoke((Action)LoadDrives);
    }

    void DrawDrive(object sender, DrawItemEventArgs e)
    {
        if (e.Index < 0) return;
        var d = (DriveInfo)drives.Items[e.Index];
        string name = d.Name.TrimEnd('\\'), space = "";
        double used = 0;
        try
        {
            name += "  " + (d.VolumeLabel == "" ? "Dysk lokalny" : d.VolumeLabel);
            space = Files.Format(d.TotalFreeSpace) + " wolne z " + Files.Format(d.TotalSize);
            used = 1 - (double)d.TotalFreeSpace / d.TotalSize;
        }
        catch (IOException) { space = "Dysk niedostępny"; } // unplugged a moment ago
        catch (UnauthorizedAccessException) { space = "Brak dostępu"; }
        using (var back = new SolidBrush((e.State & DrawItemState.Selected) != 0 ? Color.White : Paper)) e.Graphics.FillRectangle(back, e.Bounds);
        Rectangle r = Rectangle.Inflate(e.Bounds, -S(10), -S(8));
        TextRenderer.DrawText(e.Graphics, name, bold, new Rectangle(r.X, r.Y, r.Width, S(20)), Graphite, TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix | TextFormatFlags.NoPadding);
        DrawBar(e.Graphics, new Rectangle(r.X, r.Y + S(24), r.Width, S(6)), used, used > 0.9 ? Signal : Graphite);
        TextRenderer.DrawText(e.Graphics, space, Font, new Rectangle(r.X, r.Y + S(33), r.Width, S(20)), Soft, TextFormatFlags.EndEllipsis | TextFormatFlags.NoPadding);
        e.DrawFocusRectangle();
    }

    static void DrawBar(Graphics g, Rectangle r, double part, Color color)
    {
        using (var back = new SolidBrush(Mist)) g.FillRectangle(back, r);
        r.Width = (int)Math.Round(r.Width * Math.Max(0, Math.Min(1, part)));
        using (var front = new SolidBrush(color)) g.FillRectangle(front, r);
    }

    // --- scanning ---

    // Runs the work in the background. Returns null when it was stopped or the window was closed.
    async Task<T> RunJob<T>(Job j, string text, Func<T> work) where T : class
    {
        job = j;
        jobText = hint.Text = text;
        SetBusy(true);
        progress.Start();
        try
        {
            T result = await Task.Run(work);
            return j.Cancel || IsDisposed ? null : result;
        }
        finally
        {
            progress.Stop();
            job = null;
            if (!IsDisposed)
            {
                hint.Text = "Zatrzymano. Kliknij dysk po lewej, aby zacząć od nowa.";
                SetBusy(false);
            }
        }
    }

    async void StartScan(string target)
    {
        if (busy) return;
        var s = new Scanner();
        Snapshot earlier = null;
        // A stopped scan has wrong totals, so the previous result stays.
        Node tree = await RunJob(s, "Skanowanie " + target, () =>
        {
            Node t = s.Scan(target);
            if (s.Cancel || target != Path.GetPathRoot(target)) return t; // only whole disks are compared
            try
            {
                earlier = Snapshot.LoadBefore(target, DateTime.Today);
                Snapshot.Save(t, DateTime.Today);
            }
            catch (IOException) { } // no space or no access: the scan itself is still good
            catch (UnauthorizedAccessException) { }
            return t;
        });
        if (IsDisposed) return;
        LoadDrives();
        if (tree == null) return;
        before = earlier;
        lastScan = s;
        duplicates = null;
        typeFilter = null;
        list.Columns[5].Width = before == null ? 0 : S(90);
        Open(tree);
    }

    void RescanOrStop()
    {
        if (job != null) { job.Cancel = true; return; }
        if (folder != null) StartScan(Root.Name);
    }

    Node Root { get { Node root = folder; while (root.Parent != null) root = root.Parent; return root; } }

    void PickFolder()
    {
        using (var d = new FolderBrowserDialog { Description = "Wybierz folder do sprawdzenia", ShowNewFolderButton = false })
            if (d.ShowDialog(this) == DialogResult.OK) { drives.ClearSelected(); StartScan(d.SelectedPath); }
    }

    bool Ready { get { return folder != null && !busy; } }
    FolderView Mode { get { return (FolderView)views.SelectedIndex; } }

    void SetBusy(bool value)
    {
        busy = value;
        list.Visible = Ready && Mode != FolderView.Map;
        map.Visible = Ready && Mode == FolderView.Map;
        hint.Visible = !Ready;
        path.Enabled = update.Enabled = service.Enabled = health.Enabled = drives.Enabled = pick.Enabled = clean.Enabled = views.Enabled = !busy;
        rescan.Text = job != null ? "Zatrzymaj" : "Skanuj ponownie";
        UpdateButtons();
    }

    // --- folder view ---

    void Open(Node target, Node select = null)
    {
        folder = target;
        if (Mode == FolderView.Duplicates && (duplicates == null || duplicatesFolder != target)) { FindDuplicates(); return; }
        rows = MakeRows();
        list.SelectedIndices.Clear();
        list.VirtualListSize = 0; // a shorter list would otherwise keep the old scroll position and fail
        list.VirtualListSize = rows.Count;
        list.Columns[4].Text = Mode == FolderView.Old ? "Ostatnio używany" : "Zmodyfikowano";
        ShowPath();
        map.ShowFolder(Mode == FolderView.Map ? target : null);
        SetBusy(false);
        FitColumns();
        int i = select == null ? -1 : rows.IndexOf(select);
        if (i < 0 && rows.Count > 0) i = 0;
        if (i >= 0) { list.EnsureVisible(i); list.FocusedItem = list.Items[i]; if (select != null) list.SelectedIndices.Add(i); }
        list.Invalidate();
        if (!views.Focused) list.Focus(); // someone may be stepping through the views with the arrow keys
        ShowTotals();
    }

    // Every part of the path is a link to that folder.
    void ShowPath()
    {
        path.SuspendLayout();
        foreach (Control c in path.Controls.Cast<Control>().Where(c => c != copy).ToList()) c.Dispose();
        path.Controls.Clear();
        // Above the scanned folder there is nothing to show yet, so those parts start a scan.
        string root = Root.Name, at = Path.GetPathRoot(root);
        if (at.Length < root.TrimEnd('\\').Length)
        {
            AddPart(at, at, null);
            string[] rest = root.Substring(at.Length).Split(new[] { '\\' }, StringSplitOptions.RemoveEmptyEntries);
            for (int i = 0; i < rest.Length - 1; i++) { at = Node.Join(at, rest[i]); AddPart(rest[i], at, null); }
            AddPart(rest[rest.Length - 1], root, Root);
        }
        else AddPart(root, root, Root);
        var below = new Stack<Node>();
        for (Node n = folder; n.Parent != null; n = n.Parent) below.Push(n);
        foreach (Node n in below) AddPart(n.Name, null, n);
        if (typeFilter != null) path.Controls.Add(new Label { Text = "›  " + typeFilter, AutoSize = true, Margin = new Padding(0, S(4), 0, 0) });
        path.Controls.Add(copy);
        path.ResumeLayout();
    }

    void AddPart(string name, string scan, Node node)
    {
        bool last = node == folder;
        var link = new LinkLabel { Text = name + (last || name.EndsWith("\\") ? "" : "\\"), AutoSize = true, UseMnemonic = false, Margin = new Padding(0, S(4), 0, 0), Padding = Padding.Empty, LinkBehavior = LinkBehavior.HoverUnderline, LinkColor = Graphite, ActiveLinkColor = Signal, AccessibleName = name };
        link.LinkArea = new LinkArea(0, name.Length);
        if (last) link.Font = bold;
        if (node == null) tip.SetToolTip(link, "Skanuj " + scan);
        // Later, because opening a folder replaces this very link.
        link.LinkClicked += (s, e) => BeginInvoke((Action)(() =>
        {
            if (!Ready) return;
            if (node == null) { drives.ClearSelected(); StartScan(scan); return; }
            typeFilter = null;
            Node from = folder;
            while (from != null && from.Parent != node) from = from.Parent;
            Open(node, from); // selects the folder we came from
        }));
        path.Controls.Add(link);
    }

    void Copy(string text)
    {
        try { Clipboard.SetText(text); status.Text = "Skopiowano: " + text; }
        catch (System.Runtime.InteropServices.ExternalException) { status.Text = "Schowek jest zajęty przez inny program. Spróbuj ponownie."; }
    }

    List<Node> MakeRows()
    {
        switch (Mode)
        {
            case FolderView.Growth:
                return before == null ? new List<Node>() : folder.Children.Where(n => n.IsFolder).OrderByDescending(Growth).ToList();
            case FolderView.Largest:
                return folder.LargestFiles(ListCount);
            case FolderView.Old:
                return Analysis.Old(folder, ListCount);
            case FolderView.Duplicates:
                shaded.Clear();
                // Files deleted since the search have no parent any more.
                duplicates = duplicates.Select(g => g.Where(n => n.Parent != null).ToList()).Where(g => g.Count > 1).ToList();
                for (int i = 1; i < duplicates.Count; i += 2) shaded.UnionWith(duplicates[i]);
                return duplicates.SelectMany(g => g).ToList();
            case FolderView.Types:
                var types = Analysis.ByType(folder);
                if (typeFilter != null && types.ContainsKey(typeFilter)) return Analysis.Largest(types[typeFilter], ListCount);
                typeFilter = null;
                return types.Select(t => new Node { Name = t.Key, Children = new List<Node>(), Files = t.Value.Count, Size = t.Value.Sum(n => n.Size) }).OrderByDescending(n => n.Size).ToList();
            case FolderView.Map:
                return new List<Node>();
            default:
                return folder.Children;
        }
    }

    async void FindDuplicates()
    {
        Node target = folder;
        var j = new Job();
        var found = await RunJob(j, "Porównywanie plików od 1 MB", () => Analysis.Duplicates(Analysis.AllFiles(target, true), j));
        if (IsDisposed) return;
        if (found == null) { views.SelectedIndex = 0; return; }
        duplicates = found;
        duplicatesFolder = target;
        Open(target);
    }

    long Growth(Node n) { return before.Growth(n, n.FullPath.Substring(Root.Name.Length)); }

    string GrowthText(Node n)
    {
        if (before == null || !n.IsFolder || Mode == FolderView.Types) return "";
        long g = Growth(n);
        return Math.Abs(g) < Analysis.MB ? "" : (g > 0 ? "+" : "−") + Files.Format(Math.Abs(g));
    }

    void ShowTotals()
    {
        string text = Files.Format(folder.Size) + ", plików: " + folder.Files.ToString("N0");
        if (folder.Denied > 0) text += ". Foldery bez dostępu, niewliczone: " + folder.Denied.ToString("N0");
        if (Mode == FolderView.Growth || Mode == FolderView.Folders && before != null)
            text = before == null ? "Brak wcześniejszego skanu tego dysku. Dzisiejszy jest zapisany, porównanie pojawi się przy skanie innego dnia."
                : text + ". Zmiana od " + before.Date.ToString("d MMMM yyyy") + (before.Admin != Snapshot.IsAdmin ? " (tamten skan miał inne uprawnienia, różnice mogą być pozorne)" : "");
        else if (Mode == FolderView.Duplicates) text = "Zbędne kopie: " + Files.Format(duplicates.Sum(g => g[0].Size * (g.Count - 1))) + ". Pominięto Windows i programy.";
        else if (Mode == FolderView.Old) text = "Pliki od 50 MB, nieużywane od roku: " + Files.Format(rows.Sum(n => n.Size)) + ". " + (Analysis.OpenDatesRecorded ? "Pominięto Windows i programy." : "Windows nie zapisuje tu dat otwarcia, liczy się data zmiany i utworzenia.");
        status.Text = text;
    }

    void FitColumns()
    {
        int rest = SystemInformation.VerticalScrollBarWidth; // always reserved, so a scroll bar that appears later changes nothing
        for (int i = 1; i < list.Columns.Count; i++) rest += list.Columns[i].Width;
        list.Columns[0].Width = Math.Max(S(160), list.Width - rest);
        list.Invalidate();
    }

    ListViewItem MakeRow(int index)
    {
        if (index >= rows.Count) return new ListViewItem(new string[6]);
        Node n = rows[index];
        string name = n.Name;
        if (n.Parent != null && n.Parent != folder) name = n.FullPath.Substring(folder.FullPath.Length).TrimStart('\\');
        double part = folder.Size == 0 ? 0 : (double)n.Size / folder.Size;
        long date = Mode == FolderView.Old ? n.Used : n.Modified;
        return new ListViewItem(new[] { name, Files.Format(n.Size), part.ToString("P1"), n.IsFolder ? n.Files.ToString("N0") : "", date == 0 ? "" : Files.Date(date), GrowthText(n) });
    }

    void DrawCell(object sender, DrawListViewSubItemEventArgs e)
    {
        if (e.ItemIndex >= rows.Count) return;
        Node n = rows[e.ItemIndex];
        bool selected = list.SelectedIndices.Contains(e.ItemIndex);
        using (var back = new SolidBrush(selected ? Selected : shaded.Contains(n) && Mode == FolderView.Duplicates ? Shade : Color.White)) e.Graphics.FillRectangle(back, e.Bounds);
        Rectangle r = Rectangle.Inflate(e.Bounds, -S(6), 0);
        var flags = TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine | TextFormatFlags.NoPadding;
        if (e.ColumnIndex == 0)
        {
            TextRenderer.DrawText(e.Graphics, n.IsFolder ? "\uE8B7" : "\uE8A5", glyphs, new Rectangle(r.X, r.Y, S(20), r.Height), Soft, flags);
            r = Rectangle.FromLTRB(r.X + S(26), r.Y, r.Right, r.Bottom);
            flags |= n.Parent != folder ? TextFormatFlags.PathEllipsis : TextFormatFlags.EndEllipsis;
        }
        else if (e.ColumnIndex == 2)
        {
            int text = S(56);
            DrawBar(e.Graphics, new Rectangle(r.X, r.Y + (r.Height - S(6)) / 2, r.Width - text, S(6)), folder.Size == 0 ? 0 : (double)n.Size / folder.Size, Signal);
            r = Rectangle.FromLTRB(r.Right - text, r.Y, r.Right, r.Bottom);
            flags |= TextFormatFlags.Right;
        }
        else if (e.ColumnIndex != 4) flags |= TextFormatFlags.Right;
        TextRenderer.DrawText(e.Graphics, e.SubItem.Text, Font, r, e.ColumnIndex == 0 ? Graphite : Soft, flags);
        if (e.ColumnIndex == 0 && (e.ItemState & ListViewItemStates.Focused) != 0 && list.Focused) ControlPaint.DrawFocusRectangle(e.Graphics, e.Bounds);
    }

    List<Node> Selection()
    {
        if (!Ready || Mode == FolderView.Types && typeFilter == null) return new List<Node>(); // file types are not files
        if (Mode == FolderView.Map) return map.Selected == null ? new List<Node>() : new List<Node> { map.Selected };
        return list.SelectedIndices.Cast<int>().Where(i => i < rows.Count).Select(i => rows[i]).ToList();
    }

    void UpdateButtons()
    {
        up.Enabled = Ready && (folder.Parent != null || typeFilter != null);
        rescan.Enabled = job != null || Ready;
        free.Enabled = Ready && Root.Name == Path.GetPathRoot(Root.Name);
        what.Enabled = Selection().Count == 1;
        show.Enabled = delete.Enabled = Selection().Count > 0;
    }

    void ListKey(object sender, KeyEventArgs e)
    {
        if (e.KeyCode == Keys.Enter) OpenSelected();
        else if (e.KeyCode == Keys.Back) GoUp();
        else if (e.KeyCode == Keys.Delete) DeleteSelected(e.Shift);
        else if (e.KeyCode == Keys.F1) ExplainSelected();
        else if (e.KeyCode == Keys.F5) RescanOrStop();
        else if (e.KeyCode == Keys.A && e.Control) for (int i = 0; i < rows.Count; i++) list.SelectedIndices.Add(i);
        else return;
        e.Handled = e.SuppressKeyPress = true;
    }

    void GoUp()
    {
        if (!Ready) return;
        if (typeFilter != null) { typeFilter = null; Open(folder); }
        else if (folder.Parent != null) Open(folder.Parent, folder);
    }

    void OpenSelected()
    {
        if (Ready && Mode == FolderView.Types && typeFilter == null)
        {
            if (list.SelectedIndices.Count == 1) { typeFilter = rows[list.SelectedIndices[0]].Name; Open(folder); }
            return;
        }
        var s = Selection();
        if (s.Count != 1) return;
        if (Mode == FolderView.Map)
        {
            // Go one level down, towards the clicked file.
            Node n = s[0];
            while (n.Parent != folder) n = n.Parent;
            if (n.IsFolder) Open(n);
        }
        // Files are only shown, never started: this program may run as administrator.
        else if (s[0].IsFolder) Open(s[0]); else ShowInExplorer();
    }

    async void MakeReport()
    {
        if (!Ready) return;
        Node root = Root;
        await SaveReport("Raport", (disks, advice) => Report.Build(root, before, disks, advice));
    }

    async Task<bool> SaveReport(string name, Func<List<Disk>, List<string>, string> build)
    {
        string file;
        using (var d = new SaveFileDialog { Filter = "Strona HTML|*.html", FileName = name + " " + Environment.MachineName + " " + DateTime.Now.ToString("yyyy-MM-dd") + ".html", InitialDirectory = Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory) })
        {
            if (d.ShowDialog(this) != DialogResult.OK) return false;
            file = d.FileName;
        }
        string done = null;
        try
        {
            done = await RunJob(new Job(), "Tworzenie raportu", () =>
            {
                var disks = Monitor.ReadDisks();
                File.WriteAllText(file, build(disks, Monitor.Advise(disks)));
                return file;
            });
        }
        catch (IOException e) { ShowProblem(e.Message); }
        catch (UnauthorizedAccessException e) { ShowProblem(e.Message); }
        if (done != null) Process.Start(Explorer, "\"" + file + "\""); // through Explorer, so the browser does not inherit administrator rights
        return done != null;
    }

    void ShowProblem(string text) { if (!IsDisposed) MessageBox.Show(this, text, App.Name, MessageBoxButtons.OK, MessageBoxIcon.Warning); }

    // --- service visit ---

    async void StartVisit()
    {
        if (busy) return;
        if (Visit.Current.Started != null && MessageBox.Show(this, "Zacząć przyjęcie od nowa? Dane obecnej wizyty przepadną.", App.Name, MessageBoxButtons.YesNo, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2) != DialogResult.Yes) return;
        try
        {
            var v = await RunJob(new Job(), "Zapisywanie stanu dysków", () => Visit.Start(Monitor.ReadDisks(), DateTime.Now));
            if (v != null) status.Text = "Przyjęto komputer. Zapisano wolne miejsce i stan dysków: " + v.Disks.Count + ".";
        }
        catch (IOException e) { ShowProblem(e.Message); }
        catch (UnauthorizedAccessException e) { ShowProblem(e.Message); }
    }

    async void FinishVisit()
    {
        Visit v = Visit.Current;
        if (busy || v.Started == null) return;
        bool saved = await SaveReport("Raport z serwisu", (disks, advice) => Report.BuildVisit(v, disks, SpaceHistory.RealDrives(disks).ToDictionary(d => d.Name, d => d.TotalFreeSpace), advice));
        if (!saved || IsDisposed || MessageBox.Show(this, "Raport jest zapisany. Zakończyć wizytę?", App.Name, MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
        try { v.Finish(); }
        catch (IOException e) { ShowProblem(e.Message); }
        catch (UnauthorizedAccessException e) { ShowProblem(e.Message); }
    }

    async void CheckReplacement()
    {
        if (!Ready) return;
        string root = Path.GetPathRoot(Root.Name), scanned = Root.Name;
        bool? locked = Advice.BitLocker(root);
        string text = await RunJob(new Job(), "Sprawdzanie dysku", () =>
        {
            Disk disk = Monitor.ReadDisks().FirstOrDefault(d => d.Letters.Split(' ').Contains(root.TrimEnd('\\')));
            if (disk == null) return "To nie jest dysk w tym komputerze, więc nie da się go sprawdzić.";
            long used = SpaceHistory.RealDrives(new List<Disk> { disk }).Sum(d => d.TotalSize - d.TotalFreeSpace);
            return Advice.Replacement(disk, used, disk.Letters, lastScan, scanned, locked);
        });
        if (text != null && !IsDisposed) MessageBox.Show(this, text + "\n\nCtrl+C kopiuje ten tekst.", "Kontrola przed wymianą dysku", MessageBoxButtons.OK, MessageBoxIcon.Information);
    }

    // --- advice ---

    void FreeUpSpace()
    {
        if (!Ready) return;
        bool changed;
        using (var f = new CleanForm(this, S, Root)) { f.ShowDialog(this); changed = f.Changed; }
        LoadDrives();
        if (changed) RescanOrStop();
    }

    async void ExplainSelected()
    {
        var s = Selection();
        if (s.Count != 1) return;
        Explanation x = Advice.Explain(s[0]);
        string title = "Co to jest? " + s[0].Name, text = s[0].FullPath + "\n" + Files.Format(s[0].Size) + "\n\n" + x.Text;
        if (x.Action == null) { MessageBox.Show(this, text, title, MessageBoxButtons.OK, MessageBoxIcon.Information); return; }
        if (MessageBox.Show(this, text + "\n\n" + x.Action.Name + "?\n" + x.Action.Effect, title, MessageBoxButtons.YesNo, MessageBoxIcon.Question, MessageBoxDefaultButton.Button2) != DialogResult.Yes) return;
        try
        {
            var j = new Job();
            Process p = x.Action.Start();
            string code = await RunJob(j, x.Action.Name + ". Zatrzymaj przestaje tylko czekać", () => { while (!j.Cancel && !p.WaitForExit(300)) { } return p.HasExited ? p.ExitCode.ToString() : ""; });
            if (code == null || IsDisposed) return;
            if (code == "0" || code == "3010") status.Text = "Gotowe: " + x.Action.Name + ". Kliknij Skanuj ponownie, aby zobaczyć zmianę."; // 3010: finishes after a restart
            else ShowProblem("Windows zgłosił błąd " + code + ".");
        }
        catch (System.ComponentModel.Win32Exception e) { if (e.NativeErrorCode != 1223) ShowProblem(e.Message); }
    }

    // --- moving ---

    async void MoveSelected()
    {
        var s = Selection();
        if (s.Count != 1 || !s[0].IsFolder) { ShowProblem("Zaznacz jeden folder."); return; }
        Node n = s[0], view = folder;
        string source = n.FullPath, refused = Mover.Refuse(source), target;
        if (refused != null) { ShowProblem(refused); return; }
        using (var d = new FolderBrowserDialog { Description = "Dokąd przenieść „" + n.Name + "”? Wybierz folder na innym dysku." })
        {
            if (d.ShowDialog(this) != DialogResult.OK) return;
            target = Node.Join(d.SelectedPath, n.Name);
        }
        if (Snapshot.VolumeKey(Path.GetPathRoot(source)) == Snapshot.VolumeKey(Path.GetPathRoot(target))) { ShowProblem("Wybierz folder na innym dysku. Przeniesienie w obrębie jednego dysku nie zwolni miejsca."); return; }
        try
        {
            if (!target.StartsWith("\\\\") && new DriveInfo(target).AvailableFreeSpace < n.Size + n.Size / 20) { ShowProblem("Na docelowym dysku jest za mało miejsca."); return; }
        }
        catch (IOException e) { ShowProblem(e.Message); return; }
        if (MessageBox.Show(this, "Przenieść " + Files.Format(n.Size) + "?\n\nZ: " + source + "\nDo: " + target + "\n\nProgram skopiuje pliki, porówna każdy z oryginałem i dopiero wtedy usunie oryginał. Skróty i programy, które używają starego miejsca, trzeba potem poprawić.", App.Name, MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
        string left = null;
        bool moved = false;
        try
        {
            var j = new Job();
            await RunJob(j, "Przenoszenie " + n.Name + ": kopiowanie i porównywanie", () => { left = Mover.Move(source, target, j); moved = true; return ""; });
        }
        catch (OperationCanceledException) { status.Text = "Przerwano. Oryginał jest nienaruszony."; return; }
        catch (IOException e) { ShowProblem(e.Message + "\n\nOryginał jest nienaruszony."); return; }
        catch (UnauthorizedAccessException e) { ShowProblem(e.Message + "\n\nOryginał jest nienaruszony."); return; }
        catch (System.ComponentModel.Win32Exception e) { ShowProblem(e.Message + "\n\nOryginał jest nienaruszony."); return; }
        if (!moved || IsDisposed) return;
        Visit.Log("Przeniesione na " + Path.GetPathRoot(target), n.Size);
        n.Parent.Replace(n, left == null ? null : new Scanner().Scan(source));
        LoadDrives();
        Open(view);
        if (left != null) ShowProblem(left); else status.Text = "Przeniesiono do " + target;
    }

    static string Explorer { get { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "explorer.exe"); } }

    void ShowInExplorer()
    {
        var s = Selection();
        if (s.Count > 0) Process.Start(Explorer, "/select,\"" + s[0].FullPath + "\"");
    }

    // --- updates ---

    async void CheckForUpdate(bool asked)
    {
        string answer;
        try
        {
            Release found = await Task.Run(() => Release.Check());
            if (IsDisposed) return;
            available = found;
            update.Text = found == null ? "Sprawdź aktualizacje" : "Nowa wersja " + found.Version + ": aktualizuj";
            update.BackColor = found == null ? Color.White : Signal;
            answer = found == null ? "Masz najnowszą wersję: " + App.Version + "." : "Dostępna jest wersja " + found.Version + ".";
        }
        // No connection, or an answer that is not a release. The hourly check stays quiet and tries again later.
        catch (Exception) { answer = "Nie udało się sprawdzić aktualizacji. Sprawdź połączenie z internetem."; }
        if (asked && !IsDisposed) status.Text = answer;
    }

    async void UpdateClicked()
    {
        if (busy) return;
        if (available == null) { status.Text = "Sprawdzanie aktualizacji…"; CheckForUpdate(true); return; }
        if (!Release.IsInstalled)
        {
            if (MessageBox.Show(this, "Ta kopia działa bez instalacji, więc nową trzeba pobrać ręcznie. Otworzyć stronę pobierania?", App.Name, MessageBoxButtons.YesNo, MessageBoxIcon.Question) == DialogResult.Yes) Process.Start(Explorer, Release.Page);
            return;
        }
        Release u = available;
        if (MessageBox.Show(this, "Zaktualizować z " + App.Version + " do " + u.Version + "? Program zamknie się i uruchomi ponownie.", App.Name, MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
        try
        {
            var j = new Job();
            string file = await RunJob(j, "Pobieranie wersji " + u.Version, () => u.Download(j));
            if (file == null) return;
            u.Run(file, f => Process.Start(f, "/update"));
            Close();
        }
        catch (Exception e)
        {
            var refused = e as System.ComponentModel.Win32Exception;
            if (!IsDisposed && (refused == null || refused.NativeErrorCode != 1223)) // 1223: the user said no to the administrator prompt
                MessageBox.Show(this, "Aktualizacja się nie udała: " + e.Message, App.Name, MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }
    }

    // --- deleting ---

    async void DeleteSelected(bool permanently)
    {
        var items = Selection();
        if (items.Count == 0) return;
        var blocked = items.Where(n => Files.IsProtected(n.FullPath)).ToList();
        if (blocked.Count > 0)
        {
            MessageBox.Show(this, "Tych elementów nie można tu usunąć, bo są częścią systemu albo mają nietypową nazwę:\n\n" + Names(blocked), App.Name, MessageBoxButtons.OK, MessageBoxIcon.Information);
            return;
        }
        long bytes = items.Sum(n => n.Size);
        string size = Files.Format(bytes);
        string question = permanently ? "Usunąć TRWALE (" + size + ")? Tego nie da się cofnąć." : "Przenieść do Kosza (" + size + ")?";
        if (Mode == FolderView.Duplicates && duplicates.Any(g => g.All(items.Contains))) question += "\n\nUWAGA: co najmniej jeden plik ma zaznaczone WSZYSTKIE kopie. Nie zostanie żadna.";
        if (MessageBox.Show(this, question + "\n\n" + Names(items), App.Name, MessageBoxButtons.YesNo, permanently ? MessageBoxIcon.Warning : MessageBoxIcon.Question, MessageBoxDefaultButton.Button2) != DialogResult.Yes) return;

        Node view = folder;
        SetBusy(true);
        rescan.Enabled = false;
        hint.Text = "Usuwanie…";
        string error = null;
        try
        {
            error = Files.Delete(Handle, items.Select(n => n.FullPath), permanently);
            foreach (Node n in items)
            {
                string full = n.FullPath;
                if (Files.IsGone(full)) n.Parent.Replace(n, null);
                else
                {
                    if (error == null) error = "Nie wszystko udało się usunąć.";
                    // The shell may have deleted a part of the folder, so count it again.
                    if (n.IsFolder) n.Parent.Replace(n, await Task.Run(() => new Scanner().Scan(full)));
                }
            }
        }
        finally { if (!IsDisposed) { LoadDrives(); Open(view); } }
        if (IsDisposed) return;
        if (error != null) MessageBox.Show(this, error + " Plik może być używany przez inny program.", App.Name, MessageBoxButtons.OK, MessageBoxIcon.Warning);
        else if (permanently) Visit.Log("Usunięte wybrane pliki i foldery", bytes);
        else status.Text = "Przeniesiono do Kosza: " + size + ". Miejsce zwolni się po opróżnieniu Kosza.";
    }

    static string Names(List<Node> items)
    {
        return string.Join("\n", items.Take(10).Select(n => n.FullPath)) + (items.Count > 10 ? "\n… i jeszcze " + (items.Count - 10) : "");
    }
}

sealed class SmoothList : ListView { public SmoothList() { DoubleBuffered = true; } }
