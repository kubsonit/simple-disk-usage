// Looks for a newer release on GitHub and downloads its installer. No UI here.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net;
using System.Security.Cryptography;
using System.Web.Script.Serialization;
using Microsoft.Win32;

sealed class Release
{
    const string Repo = "kubsonit/simple-disk-usage", Setup = "SimpleDiskUsage-Setup.exe";
    public const string Page = "https://github.com/" + Repo + "/releases/latest";

    public string Version, Url, Sha256;

    // Null when this is the newest version. Throws WebException without a connection.
    public static Release Check()
    {
        using (WebResponse r = Request("https://api.github.com/repos/" + Repo + "/releases/latest").GetResponse())
        using (var text = new StreamReader(r.GetResponseStream())) return Parse(text.ReadToEnd(), App.Version);
    }

    public static Release Parse(string json, string current)
    {
        var release = (Dictionary<string, object>)new JavaScriptSerializer().DeserializeObject(json);
        Version version;
        if (!System.Version.TryParse(((string)release["tag_name"]).TrimStart('v'), out version) || version <= new Version(current)) return null;
        var asset = ((object[])release["assets"]).Cast<Dictionary<string, object>>().FirstOrDefault(a => (string)a["name"] == Setup);
        if (asset == null) return null; // the installer is still being uploaded
        string url = (string)asset["browser_download_url"], digest = asset.ContainsKey("digest") ? asset["digest"] as string : null;
        if (!url.StartsWith("https://github.com/" + Repo + "/releases/download/") || digest == null || !digest.StartsWith("sha256:")) return null;
        return new Release { Version = version.ToString(), Url = url, Sha256 = digest.Substring(7) };
    }

    static WebRequest Request(string url)
    {
        ServicePointManager.SecurityProtocol = SecurityProtocolType.Tls12; // the old default is refused by GitHub
        WebRequest r = WebRequest.Create(url);
        var http = r as HttpWebRequest;
        if (http != null) http.UserAgent = "SimpleDiskUsage";
        r.Timeout = 20000;
        return r;
    }

    // Returns the path of the downloaded installer, or null when stopped.
    public string Download(Job job)
    {
        string folder = Path.Combine(Path.GetTempPath(), "SimpleDiskUsage-" + Guid.NewGuid().ToString("N")), file = Path.Combine(folder, Setup);
        Directory.CreateDirectory(folder);
        using (WebResponse r = Request(Url).GetResponse())
        using (Stream from = r.GetResponseStream())
        using (Stream to = File.Create(file))
        {
            var buffer = new byte[65536];
            for (int got; (got = from.Read(buffer, 0, buffer.Length)) > 0; job.Bytes += got)
            {
                if (job.Cancel) return null;
                to.Write(buffer, 0, got);
            }
        }
        return file;
    }

    // The file stays locked between the check and the start, so nothing can replace it in between.
    public void Run(string file, Action<string> start)
    {
        using (var locked = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.Read))
        using (var sha = new SHA256Cng())
        {
            if (!string.Equals(BitConverter.ToString(sha.ComputeHash(locked)).Replace("-", ""), Sha256, StringComparison.OrdinalIgnoreCase)) throw new InvalidDataException("Pobrany plik jest uszkodzony. Spróbuj ponownie.");
            start(file);
        }
    }

    // False for a copy started from a USB stick: there the installer would not replace the running program.
    public static bool IsInstalled
    {
        get
        {
            var folder = Registry.GetValue(@"HKEY_LOCAL_MACHINE\Software\Microsoft\Windows\CurrentVersion\Uninstall\SimpleDiskUsage", "InstallLocation", null) as string;
            return folder != null && string.Equals(folder.TrimEnd('\\'), AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase);
        }
    }
}
