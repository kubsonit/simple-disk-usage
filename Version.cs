// Shared by the program and the installer.
using System.Reflection;

[assembly: AssemblyTitle(App.Name)]
[assembly: AssemblyProduct(App.Name)]
[assembly: AssemblyCompany(App.Publisher)]
[assembly: AssemblyVersion(App.Version)]
[assembly: AssemblyFileVersion(App.Version)]

static class App
{
    public const string Name = "Simple Disk Usage", Publisher = "kubson.dev", Version = "1.1.0";
}
