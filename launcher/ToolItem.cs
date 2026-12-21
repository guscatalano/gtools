using System.ComponentModel;
using System.Runtime.CompilerServices;
using GtoolsLauncher.Services;
using Microsoft.UI.Xaml;

namespace GtoolsLauncher;

public enum ToolState { NotInstalled, Installed, UpdateAvailable, ComingSoon }

/// <summary>One row in the list: a catalog tool plus what's on this machine.</summary>
// partial: lets the CsWinRT generator emit the interop code XAML needs in the trimmed build.
public sealed partial class ToolItem : INotifyPropertyChanged
{
    public ToolItem(CatalogTool tool, string categoryName)
    {
        Tool = tool;
        CategoryName = categoryName;
    }

    public CatalogTool Tool { get; }
    public string CategoryName { get; }
    public string Id => Tool.Id;
    public string Name => Tool.Name;
    public string Summary => Tool.Summary;

    string? _installedVersion;
    string? _shortcut;
    bool _busy;
    bool _anyBusy;

    public string? InstalledVersion { get => _installedVersion; set { _installedVersion = value; Changed(); } }
    public string? Shortcut { get => _shortcut; set { _shortcut = value; Changed(); } }

    /// <summary>This row's install/update/remove is running.</summary>
    public bool IsBusy { get => _busy; set { _busy = value; Changed(); } }

    /// <summary>Any operation is running: install.ps1 shares one state file, so only one runs at a time.</summary>
    public bool AnyBusy { get => _anyBusy; set { _anyBusy = value; Changed(); } }

    public ToolState State =>
        !Tool.IsAvailable ? ToolState.ComingSoon
        : InstalledVersion is null ? ToolState.NotInstalled
        : InstalledVersion == Tool.Version ? ToolState.Installed
        : ToolState.UpdateAvailable;

    public string StatusText => State switch
    {
        ToolState.ComingSoon => "Coming soon",
        ToolState.NotInstalled => $"v{Tool.Version}",
        ToolState.Installed => $"v{InstalledVersion} installed",
        ToolState.UpdateAvailable => $"v{InstalledVersion} installed, v{Tool.Version} available",
        _ => "",
    };

    /// <summary>Command-line tools say how to run them, since there's nothing to open.</summary>
    public string CommandHint =>
        State is ToolState.Installed or ToolState.UpdateAvailable && Tool.X64 is { Bin.Count: > 0 } x64
            ? "Run from a terminal: " + string.Join(", ", x64.Bin.Select(Path.GetFileNameWithoutExtension))
            : "";

    public string PrimaryText => State switch
    {
        ToolState.NotInstalled => "Install",
        ToolState.UpdateAvailable => "Update",
        ToolState.Installed when Shortcut is not null => "Open",
        _ => "",
    };

    public Visibility PrimaryVisibility => PrimaryText.Length > 0 && !IsBusy ? Visibility.Visible : Visibility.Collapsed;
    public bool PrimaryEnabled => !AnyBusy || PrimaryText == "Open";
    public bool PrimaryIsAccent => State is ToolState.NotInstalled or ToolState.UpdateAvailable;
    public Visibility AccentVisibility => PrimaryVisibility == Visibility.Visible && PrimaryIsAccent ? Visibility.Visible : Visibility.Collapsed;
    public Visibility PlainVisibility => PrimaryVisibility == Visibility.Visible && !PrimaryIsAccent ? Visibility.Visible : Visibility.Collapsed;
    public Visibility OpenAlsoVisibility => State == ToolState.UpdateAvailable && Shortcut is not null && !IsBusy ? Visibility.Visible : Visibility.Collapsed;
    public Visibility BusyVisibility => IsBusy ? Visibility.Visible : Visibility.Collapsed;
    public Visibility UpdateBadgeVisibility => State == ToolState.UpdateAvailable ? Visibility.Visible : Visibility.Collapsed;
    public Visibility CommandHintVisibility => CommandHint.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
    public bool CanRemove => !AnyBusy && State is ToolState.Installed or ToolState.UpdateAvailable;
    public bool HasRelease => Tool.ReleaseUrl is not null;
    public double RowOpacity => State == ToolState.ComingSoon ? 0.6 : 1.0;

    public bool Matches(string query) =>
        query.Length == 0
        || Name.Contains(query, StringComparison.OrdinalIgnoreCase)
        || Summary.Contains(query, StringComparison.OrdinalIgnoreCase)
        || Id.Contains(query, StringComparison.OrdinalIgnoreCase);

    public event PropertyChangedEventHandler? PropertyChanged;

    // Every derived property depends on the few settable ones, so refresh them all together.
    void Changed([CallerMemberName] string? name = null) =>
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(string.Empty));
}

/// <summary>A category heading and its tools, for the grouped list.</summary>
public sealed partial class ToolGroup(string key, IEnumerable<ToolItem> items) : List<ToolItem>(items)
{
    public string Key { get; } = key;
}

/// <summary>The grouped list handed to CollectionViewSource (a concrete partial type for the same reason).</summary>
public sealed partial class ToolGroupList(IEnumerable<ToolGroup> groups) : List<ToolGroup>(groups);
