using System.Diagnostics;
using System.Text;

namespace GtoolsLauncher.Services;

/// <summary>
/// Runs gtools.ps1 (the same script behind the website's install command and the `gtools` CLI),
/// so the launcher and the command line share one implementation and one installed.json.
/// </summary>
public static class ScriptRunner
{
    public static async Task<int> RunAsync(IEnumerable<string> args, Action<string> onLine, CancellationToken ct = default)
    {
        await Catalog.EnsureScriptAsync(ct);

        var psi = new ProcessStartInfo
        {
            FileName = "powershell.exe",
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8,
        };
        foreach (var a in new[] { "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", Catalog.ScriptPath })
            psi.ArgumentList.Add(a);
        foreach (var a in args) psi.ArgumentList.Add(a);
        // If the launcher was started from PowerShell 7, its PSModulePath points Windows PowerShell
        // at PowerShell 7's modules, which fail to load. Without it, powershell.exe uses its defaults.
        psi.Environment.Remove("PSModulePath");

        using var proc = new Process { StartInfo = psi, EnableRaisingEvents = true };
        proc.OutputDataReceived += (_, e) => { if (e.Data is not null) onLine(e.Data); };
        proc.ErrorDataReceived += (_, e) => { if (e.Data is not null) onLine(e.Data); };
        proc.Start();
        proc.BeginOutputReadLine();
        proc.BeginErrorReadLine();
        try
        {
            await proc.WaitForExitAsync(ct);
        }
        catch (OperationCanceledException)
        {
            try { proc.Kill(entireProcessTree: true); } catch { /* already gone */ }
            throw;
        }
        return proc.ExitCode;
    }
}
