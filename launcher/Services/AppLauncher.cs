using System.Diagnostics;

namespace GtoolsLauncher.Services;

/// <summary>
/// Finds a tool's Start menu shortcut. msi and setup.exe installers create one, and install.ps1
/// creates one under "gtools" for portable apps, so this covers every way a GUI tool gets installed.
/// </summary>
public static class AppLauncher
{
    static IEnumerable<string> StartMenuRoots()
    {
        var user = Environment.GetEnvironmentVariable("APPDATA");
        if (user is not null) yield return Path.Combine(user, @"Microsoft\Windows\Start Menu\Programs");
        yield return Environment.GetFolderPath(Environment.SpecialFolder.CommonPrograms);
    }

    static string Squash(string s) => new(s.Where(char.IsLetterOrDigit).Select(char.ToLowerInvariant).ToArray());

    public static string? FindShortcut(string toolName, string toolId)
    {
        var wanted = new[] { Squash(toolName), Squash(toolId) };
        foreach (var root in StartMenuRoots())
        {
            if (!Directory.Exists(root)) continue;
            IEnumerable<string> links;
            try { links = Directory.EnumerateFiles(root, "*.lnk", SearchOption.AllDirectories); }
            catch (UnauthorizedAccessException) { continue; }

            // Exact name first ("GTerminal.lnk"), then a prefix match ("DogCam 1.0.lnk"), never uninstallers.
            var candidates = links
                .Select(p => (Path: p, Name: Squash(Path.GetFileNameWithoutExtension(p))))
                .Where(c => !c.Name.Contains("uninstall"))
                .ToList();
            var hit = candidates.FirstOrDefault(c => wanted.Contains(c.Name)).Path
                      ?? candidates.FirstOrDefault(c => wanted.Any(w => c.Name.StartsWith(w))).Path;
            if (hit is not null) return hit;
        }
        return null;
    }

    public static void Open(string shortcut) =>
        Process.Start(new ProcessStartInfo(shortcut) { UseShellExecute = true });

    public static void OpenUrl(string url) =>
        Process.Start(new ProcessStartInfo(url) { UseShellExecute = true });
}
