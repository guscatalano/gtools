using System.Net.Http;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace GtoolsLauncher.Services;

// Mirrors the catalog.json that scripts/Build-Catalog.ps1 publishes. Only the fields the launcher uses.

public sealed class CatalogDocument
{
    [JsonPropertyName("generated")] public DateTimeOffset Generated { get; set; }
    [JsonPropertyName("siteUrl")] public string SiteUrl { get; set; } = "";
    [JsonPropertyName("categories")] public List<CatalogCategory> Categories { get; set; } = [];
    [JsonPropertyName("tools")] public List<CatalogTool> Tools { get; set; } = [];
}

public sealed class CatalogCategory
{
    [JsonPropertyName("id")] public string Id { get; set; } = "";
    [JsonPropertyName("name")] public string Name { get; set; } = "";
}

public sealed class CatalogTool
{
    [JsonPropertyName("id")] public string Id { get; set; } = "";
    [JsonPropertyName("name")] public string Name { get; set; } = "";
    [JsonPropertyName("repoUrl")] public string RepoUrl { get; set; } = "";
    [JsonPropertyName("category")] public string Category { get; set; } = "";
    [JsonPropertyName("summary")] public string Summary { get; set; } = "";
    [JsonPropertyName("status")] public string Status { get; set; } = "available";
    [JsonPropertyName("version")] public string? Version { get; set; }
    [JsonPropertyName("published")] public DateTimeOffset? Published { get; set; }
    [JsonPropertyName("releaseUrl")] public string? ReleaseUrl { get; set; }
    [JsonPropertyName("windows")] public Dictionary<string, CatalogArch>? Windows { get; set; }

    public bool IsAvailable => Status == "available" && Version is not null && Windows is { Count: > 0 };
    public CatalogArch? X64 => Windows is not null && Windows.TryGetValue("x64", out var a) ? a : null;
}

public sealed class CatalogArch
{
    [JsonPropertyName("kind")] public string Kind { get; set; } = "";
    [JsonPropertyName("bin")] public List<string> Bin { get; set; } = [];
    [JsonPropertyName("gui")] public string? Gui { get; set; }
}

/// <summary>One entry of %LOCALAPPDATA%\Programs\gtools\installed.json, written by install.ps1.</summary>
public sealed class InstalledEntry
{
    [JsonPropertyName("id")] public string Id { get; set; } = "";
    [JsonPropertyName("version")] public string Version { get; set; } = "";
    [JsonPropertyName("kind")] public string Kind { get; set; } = "";
}

/// <summary>Source-generated JSON metadata, so the trimmed release build needs no reflection.</summary>
[JsonSerializable(typeof(CatalogDocument))]
[JsonSerializable(typeof(List<InstalledEntry>))]
[JsonSerializable(typeof(InstalledEntry))]
internal sealed partial class CatalogJson : JsonSerializerContext;

public static class Catalog
{
    public const string DefaultCatalogUrl = "https://guscatalano.github.io/gtools/catalog.json";

    static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(30) };

    static Catalog() => Http.DefaultRequestHeaders.UserAgent.ParseAdd("gtools-launcher");

    /// <summary>Same override as install.ps1, so both can be pointed at a test catalog.</summary>
    public static string CatalogUrl =>
        Environment.GetEnvironmentVariable("GTOOLS_CATALOG") is { Length: > 0 } url ? url : DefaultCatalogUrl;

    public static string BaseUrl => CatalogUrl[..CatalogUrl.LastIndexOf('/')];

    // Read LOCALAPPDATA from the environment (not the known-folder API) to match install.ps1 exactly.
    public static string Root =>
        Path.Combine(Environment.GetEnvironmentVariable("LOCALAPPDATA")
                     ?? Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                     "Programs", "gtools");

    public static string ScriptPath => Path.Combine(Root, "gtools.ps1");

    public static async Task<CatalogDocument> LoadAsync(CancellationToken ct = default)
    {
        await using var stream = await Http.GetStreamAsync(CatalogUrl, ct);
        return await JsonSerializer.DeserializeAsync(stream, CatalogJson.Default.CatalogDocument, ct)
               ?? throw new InvalidDataException("The catalog was empty.");
    }

    public static Dictionary<string, InstalledEntry> LoadInstalled()
    {
        var path = Path.Combine(Root, "installed.json");
        if (!File.Exists(path)) return [];
        try
        {
            var text = File.ReadAllText(path).Trim();
            if (text.Length == 0) return [];
            // install.ps1 always writes an array, but a lone object is valid JSON too.
            var entries = text.StartsWith('[')
                ? JsonSerializer.Deserialize(text, CatalogJson.Default.ListInstalledEntry) ?? []
                : [JsonSerializer.Deserialize(text, CatalogJson.Default.InstalledEntry)!];
            return entries.Where(e => e is not null && e.Id.Length > 0)
                          .GroupBy(e => e.Id).ToDictionary(g => g.Key, g => g.Last());
        }
        catch (JsonException)
        {
            return [];
        }
    }

    /// <summary>Downloads the current install.ps1 to gtools.ps1, the same copy the `gtools` command runs.</summary>
    public static async Task EnsureScriptAsync(CancellationToken ct = default)
    {
        Directory.CreateDirectory(Root);
        var script = await Http.GetStringAsync($"{BaseUrl}/install.ps1", ct);
        await File.WriteAllTextAsync(ScriptPath, script, ct);
    }
}
