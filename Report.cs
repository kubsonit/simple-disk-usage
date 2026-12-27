// The customer report: one HTML file with everything inside. The browser prints it or saves it as PDF.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net;
using System.Reflection;
using System.Text;
using Microsoft.Win32;

static class Report
{
    // A file logo.svg, logo.png or logo.jpg next to the program replaces the built-in logo.
    static string Logo()
    {
        foreach (string name in new[] { "logo.svg", "logo.png", "logo.jpg" })
        {
            string file = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, name);
            if (File.Exists(file)) return "data:image/" + (name.EndsWith("svg") ? "svg+xml" : name.EndsWith("png") ? "png" : "jpeg") + ";base64," + Convert.ToBase64String(File.ReadAllBytes(file));
        }
        using (var m = new MemoryStream())
        using (Stream s = Assembly.GetExecutingAssembly().GetManifestResourceStream("logo")) { s.CopyTo(m); return "data:image/svg+xml;base64," + Convert.ToBase64String(m.ToArray()); }
    }

    static string E(string s) { return WebUtility.HtmlEncode(s); }

    static string WindowsName()
    {
        const string key = @"HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion";
        string name = Registry.GetValue(key, "ProductName", "Windows") as string ?? "Windows";
        int build;
        // Windows 11 still calls itself Windows 10 here.
        if (int.TryParse(Registry.GetValue(key, "CurrentBuild", "") as string, out build) && build >= 22000) name = name.Replace("Windows 10", "Windows 11");
        return name;
    }

    static string Bar(double part, bool alarm) { return "<div class=\"bar\"><i style=\"width:" + (int)Math.Round(100 * Math.Max(0, Math.Min(1, part))) + "%" + (alarm ? ";background:#d13438" : "") + "\"></i></div>"; }

    static void Table(StringBuilder h, string title, string[] heads, IEnumerable<string[]> rows)
    {
        var all = rows.ToList();
        if (all.Count == 0) return;
        h.Append("<h2>" + title + "</h2><table><thead><tr>" + string.Concat(heads.Select(x => "<th>" + x + "</th>")) + "</tr></thead><tbody>");
        foreach (var r in all) h.Append("<tr>" + string.Concat(r.Select(x => "<td>" + x + "</td>")) + "</tr>");
        h.Append("</tbody></table>");
    }

    static StringBuilder Start(string title)
    {
        var h = new StringBuilder();
        h.Append("<!DOCTYPE html><html lang=\"pl\"><head><meta charset=\"utf-8\"><title>" + title + " " + E(Environment.MachineName) + "</title><style>"
            + "body{font:15px/1.5 'Segoe UI',system-ui,sans-serif;color:#1e2126;max-width:900px;margin:40px auto;padding:0 24px}header{display:flex;justify-content:space-between;align-items:center;gap:24px}header img{height:40px;max-width:260px}"
            + "h1{font-size:26px;margin:28px 0 4px}h2{font-size:18px;margin:32px 0 8px;break-after:avoid}table{width:100%;border-collapse:collapse}th{text-align:left;font-weight:600;color:#474c55}th,td{padding:6px 12px 6px 0;border-bottom:1px solid #d6d9de;vertical-align:top}td:first-child,td:last-child{overflow-wrap:anywhere}th,td:nth-child(2),td:nth-child(3){white-space:nowrap}tr{break-inside:avoid}"
            + ".bar{background:#d6d9de;height:8px;width:160px;margin-top:8px}.bar i{display:block;height:8px;background:#1e2126}.edit{border:1px dashed #b9bec7;padding:4px 8px;min-width:240px;display:inline-block}.notes{display:block;min-height:80px}p{color:#474c55;margin:4px 0}.big{font-size:22px;font-weight:600;color:#1e2126;margin:20px 0 0}li{margin:4px 0}"
            + "@media print{body{margin:0;max-width:none}.edit{border-color:transparent}.tip{display:none}*{print-color-adjust:exact;-webkit-print-color-adjust:exact}}</style></head><body>");
        h.Append("<header><img alt=\"Logo serwisu\" src=\"" + Logo() + "\"><div>" + DateTime.Now.ToString("d MMMM yyyy, HH:mm") + "</div></header><h1>" + title + "</h1>");
        h.Append("<p>Komputer: " + E(Environment.MachineName) + ", " + E(WindowsName()) + "</p><p>Klient: <span class=\"edit\" contenteditable=\"true\" role=\"textbox\" aria-label=\"Klient\"></span></p>");
        h.Append("<p class=\"tip\">Pola w ramkach można wypełnić przed drukiem. PDF: Ctrl+P, a potem „Zapisz jako PDF”.</p>");
        return h;
    }

    static string End(StringBuilder h, List<string> advice)
    {
        h.Append("<h2>Zalecenia</h2><ul>" + string.Concat(advice.Select(a => "<li>" + E(a) + "</li>")) + "</ul>");
        h.Append("<h2>Uwagi serwisu</h2><div class=\"edit notes\" contenteditable=\"true\" role=\"textbox\" aria-multiline=\"true\" aria-label=\"Uwagi serwisu\"></div></body></html>");
        return h.ToString();
    }

    // The handover report: how the computer came in, what was done and how it leaves.
    public static string BuildVisit(Visit v, List<Disk> disks, Dictionary<string, long> freeNow, List<string> advice)
    {
        var h = Start("Raport z serwisu");
        h.Append("<p>Przyjęto: " + E(v.Started) + "</p>");
        long freed = v.Free.Where(d => freeNow.ContainsKey(d.Key)).Sum(d => freeNow[d.Key] - d.Value);
        if (freed >= Analysis.MB) h.Append("<p class=\"big\">Przybyło wolnego miejsca: " + Files.Format(freed) + "</p>");
        Table(h, "Wolne miejsce", new[] { "Dysk", "Przyjęcie", "Wydanie", "Zmiana" }, v.Free.Where(d => freeNow.ContainsKey(d.Key)).Select(d => {
            long change = freeNow[d.Key] - d.Value;
            return new[] { E(d.Key), Files.Format(d.Value), Files.Format(freeNow[d.Key]), (change < 0 ? "−" : "+") + Files.Format(Math.Abs(change)) }; }));
        Table(h, "Stan dysków", new[] { "Dysk", "Przyjęcie", "Wydanie", "Uwagi" }, disks.Select(d => new[] { E(d.Model), v.Disks.ContainsKey(d.Key) ? v.Disks[d.Key].Health : "nowy dysk", "<b>" + d.HealthText + "</b>", E(string.Join("; ", d.Notes)) })
            .Concat(v.Disks.Where(old => disks.All(d => d.Key != old.Key)).Select(old => new[] { E(old.Value.Model), old.Value.Health, "wyjęty", "" })));
        Table(h, "Wykonane prace", new[] { "Co", "Rozmiar" }, v.Work.Select(w => new[] { E(w.What), Files.Format(w.Bytes) }));
        return End(h, advice);
    }

    public static string Build(Node root, Snapshot before, List<Disk> disks, List<string> advice)
    {
        var h = Start("Raport o dyskach");
        Table(h, "Stan dysków", new[] { "Dysk", "Stan", "Temperatura", "Czas pracy", "Żywotność SSD", "Uwagi" }, disks.Select(d => new[] {
            E(d.Model) + "<br>" + d.Bus + (d.Ssd ? " SSD" : "") + ", " + Files.Format(d.Size) + (d.Letters == "" ? "" : ", " + d.Letters),
            "<b>" + d.HealthText + "</b>", d.Temperature == null ? "" : d.Temperature + " °C", d.Hours == null ? "" : d.Hours.Value.ToString("N0") + " h", d.LifeLeft == null ? "" : d.LifeLeft + "%", E(string.Join("; ", d.Notes)) }));

        Table(h, "Zajętość", new[] { "Dysk", "Zajęte", "", "Wolne" }, DriveInfo.GetDrives().Where(d => (d.DriveType == DriveType.Fixed || d.DriveType == DriveType.Removable) && d.IsReady && d.TotalSize > 0).Select(d => {
            double used = 1 - (double)d.TotalFreeSpace / d.TotalSize;
            return new[] { E(d.Name + " " + d.VolumeLabel), Files.Format(d.TotalSize - d.TotalFreeSpace) + " z " + Files.Format(d.TotalSize) + " (" + used.ToString("P0") + ")", Bar(used, used > 0.9), Files.Format(d.TotalFreeSpace) }; }));

        string where = " (" + E(root.Name) + ")";
        Func<long, string> bar = size => Bar(root.Size == 0 ? 0 : (double)size / root.Size, false);
        Table(h, "Największe foldery" + where, new[] { "Folder", "Rozmiar", "" }, Analysis.TopFolders(root, (n, p) => n.Size, 20).Select(x => new[] { E(x.Key.FullPath), Files.Format(x.Value), bar(x.Value) }));
        Table(h, "Rodzaje plików" + where, new[] { "Rodzaj", "Rozmiar", "" }, Analysis.ByType(root).Select(t => new { t.Key, Size = t.Value.Sum(n => n.Size) }).OrderByDescending(t => t.Size).Select(t => new[] { t.Key, Files.Format(t.Size), bar(t.Size) }));
        Table(h, "Największe pliki" + where, new[] { "Plik", "Rozmiar" }, root.LargestFiles(15).Select(n => new[] { E(n.FullPath), Files.Format(n.Size) }));
        if (before != null)
            Table(h, "Co urosło od " + before.Date.ToString("d MMMM yyyy") + where, new[] { "Folder", "Przyrost", "Teraz" }, Analysis.TopFolders(root, before.Growth, 10).Select(x => new[] { E(x.Key.FullPath), "+" + Files.Format(x.Value), Files.Format(x.Key.Size) }));
        if (root.Denied > 0) h.Append("<p>Foldery bez dostępu, niewliczone: " + root.Denied.ToString("N0") + "</p>");
        return End(h, advice);
    }
}
