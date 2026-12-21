using GtoolsLauncher.Services;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace GtoolsLauncher;

public sealed partial class MainWindow : Window
{
    List<ToolItem> _items = [];
    CatalogDocument? _catalog;
    bool _running;

    public MainWindow()
    {
        InitializeComponent();
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(AppTitleBar);
        AppWindow.SetIcon(Path.Combine(AppContext.BaseDirectory, "Assets", "AppIcon.ico"));
    }

    async void Root_Loaded(object sender, RoutedEventArgs e)
    {
        SizeToDisplay();
        await LoadAsync();
    }

    /// <summary>AppWindow sizes are physical pixels: scale the 1000x760 design by the display's DPI and fit the work area.</summary>
    void SizeToDisplay()
    {
        var scale = Root.XamlRoot?.RasterizationScale ?? 1.0;
        var area = Microsoft.UI.Windowing.DisplayArea.GetFromWindowId(AppWindow.Id, Microsoft.UI.Windowing.DisplayAreaFallback.Primary).WorkArea;
        var w = Math.Min((int)(1000 * scale), area.Width);
        var h = Math.Min((int)(760 * scale), area.Height);
        AppWindow.MoveAndResize(new Windows.Graphics.RectInt32(area.X + (area.Width - w) / 2, area.Y + (area.Height - h) / 2, w, h));
    }

    // --- loading -------------------------------------------------------------------------------

    async Task LoadAsync()
    {
        Loading.Visibility = Visibility.Visible;
        RefreshButton.IsEnabled = false;
        try
        {
            _catalog = await Catalog.LoadAsync();
            var categories = _catalog.Categories.ToDictionary(c => c.Id, c => c.Name);
            _items = _catalog.Tools
                .Select(t => new ToolItem(t, t.IsAvailable ? categories.GetValueOrDefault(t.Category, "Other") : "Coming soon"))
                .ToList();
            await RefreshLocalStateAsync();
            HideMessage();
        }
        catch (Exception ex)
        {
            Log.Text = ex.ToString();
            ShowMessage(InfoBarSeverity.Error, "Couldn't load the tool list",
                $"{ex.Message} Check your connection, then select Check for new versions.");
        }
        finally
        {
            Loading.Visibility = Visibility.Collapsed;
            RefreshButton.IsEnabled = !_running;
        }
    }

    /// <summary>Re-reads installed.json and the Start menu, which install.ps1 changes.</summary>
    async Task RefreshLocalStateAsync()
    {
        var (installed, shortcuts) = await Task.Run(() =>
        {
            var inst = Catalog.LoadInstalled();
            var links = _items.ToDictionary(i => i.Id, i => i.Tool.IsAvailable ? AppLauncher.FindShortcut(i.Name, i.Id) : null);
            return (inst, links);
        });
        foreach (var item in _items)
        {
            item.InstalledVersion = installed.TryGetValue(item.Id, out var e) ? e.Version : null;
            item.Shortcut = shortcuts[item.Id];
        }
        ApplyFilter();
    }

    void ApplyFilter()
    {
        var query = Search.Text.Trim();
        var selected = Filter.SelectedItem;
        var visible = _items.Where(i => i.Matches(query)).Where(i =>
            selected == FilterInstalled ? i.State is ToolState.Installed or ToolState.UpdateAvailable
            : selected == FilterUpdates ? i.State == ToolState.UpdateAvailable
            : true).ToList();

        // Keep the catalog's category order, with Coming soon last.
        var order = (_catalog?.Categories.Select(c => c.Name) ?? []).Append("Other").Append("Coming soon").ToList();
        GroupedTools.Source = new ToolGroupList(visible
            .GroupBy(i => i.CategoryName)
            .OrderBy(g => order.IndexOf(g.Key) is var n and >= 0 ? n : int.MaxValue)
            .Select(g => new ToolGroup(g.Key, g)));

        var updates = _items.Count(i => i.State == ToolState.UpdateAvailable);
        FilterUpdates.Text = updates > 0 ? $"Updates ({updates})" : "Updates";
        UpdateAllButton.Visibility = updates > 1 ? Visibility.Visible : Visibility.Collapsed;
        UpdateAllButton.Content = $"Update all ({updates})";

        EmptyState.Visibility = visible.Count == 0 && _items.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        EmptyText.Text =
            query.Length > 0 ? $"No tools match \"{query}\"."
            : selected == FilterUpdates ? "Everything you have is up to date."
            : selected == FilterInstalled ? "Nothing installed yet. Install a tool from All tools."
            : "";
    }

    void Filter_SelectionChanged(SelectorBar sender, SelectorBarSelectionChangedEventArgs args) => ApplyFilter();

    void Search_TextChanged(AutoSuggestBox sender, AutoSuggestBoxTextChangedEventArgs args) => ApplyFilter();

    async void Refresh_Click(object sender, RoutedEventArgs e) => await LoadAsync();

    // --- actions -------------------------------------------------------------------------------

    static ToolItem? ItemOf(object sender) => (sender as FrameworkElement)?.DataContext as ToolItem;

    async void Primary_Click(object sender, RoutedEventArgs e)
    {
        if (ItemOf(sender) is not { } item) return;
        if (item.State == ToolState.Installed) { Open(item); return; }
        await RunAsync([item], [item.Id], item.State == ToolState.UpdateAvailable ? "Updated" : "Installed");
    }

    void Open_Click(object sender, RoutedEventArgs e)
    {
        if (ItemOf(sender) is { } item) Open(item);
    }

    async void Remove_Click(object sender, RoutedEventArgs e)
    {
        if (ItemOf(sender) is not { } item) return;
        var confirm = new ContentDialog
        {
            XamlRoot = Root.XamlRoot,
            Title = $"Uninstall {item.Name}?",
            Content = "You can install it again from here at any time.",
            PrimaryButtonText = "Uninstall",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Close,
        };
        if (await confirm.ShowAsync() != ContentDialogResult.Primary) return;
        await RunAsync([item], ["remove", item.Id], "Uninstalled");
    }

    async void UpdateAll_Click(object sender, RoutedEventArgs e)
    {
        var items = _items.Where(i => i.State == ToolState.UpdateAvailable).ToList();
        await RunAsync(items, ["update"], "Updated");
    }

    void ReleaseNotes_Click(object sender, RoutedEventArgs e)
    {
        if (ItemOf(sender)?.Tool.ReleaseUrl is { } url) AppLauncher.OpenUrl(url);
    }

    void Source_Click(object sender, RoutedEventArgs e)
    {
        if (ItemOf(sender) is { } item) AppLauncher.OpenUrl(item.Tool.RepoUrl);
    }

    void Open(ToolItem item)
    {
        try
        {
            if (item.Shortcut is not null) AppLauncher.Open(item.Shortcut);
        }
        catch (Exception ex)
        {
            ShowMessage(InfoBarSeverity.Error, $"Couldn't open {item.Name}", ex.Message);
        }
    }

    /// <summary>Runs gtools.ps1, then checks installed.json to see whether it actually worked.</summary>
    async Task RunAsync(List<ToolItem> items, string[] args, string doneVerb)
    {
        if (_running || items.Count == 0) return;
        _running = true;
        HideMessage();
        RefreshButton.IsEnabled = false;
        UpdateAllButton.IsEnabled = false;
        foreach (var i in _items) i.AnyBusy = true;
        foreach (var i in items) i.IsBusy = true;

        Log.Text = "";
        ActivityExpander.IsExpanded = true;
        AppendLog($"> gtools {string.Join(' ', args)}");

        try
        {
            await ScriptRunner.RunAsync(args, line => DispatcherQueue.TryEnqueue(() => AppendLog(line)));
        }
        catch (Exception ex)
        {
            AppendLog(ex.Message);
        }
        finally
        {
            foreach (var i in items) i.IsBusy = false;
            foreach (var i in _items) i.AnyBusy = false;
            _running = false;
            RefreshButton.IsEnabled = true;
            UpdateAllButton.IsEnabled = true;
        }

        await RefreshLocalStateAsync();

        var removing = args[0] == "remove";
        var failed = items.Where(i => removing ? i.InstalledVersion is not null : i.State != ToolState.Installed).ToList();
        if (failed.Count == 0)
        {
            var names = string.Join(", ", items.Select(i => i.Name));
            ShowMessage(InfoBarSeverity.Success, $"{doneVerb} {names}", "");
        }
        else
        {
            ShowMessage(InfoBarSeverity.Error,
                $"{string.Join(", ", failed.Select(i => i.Name))} didn't finish",
                "The Activity log below says what went wrong.");
        }
    }

    void AppendLog(string line)
    {
        Log.Text = Log.Text.Length == 0 ? line : Log.Text + Environment.NewLine + line;
        LogScroller.UpdateLayout();
        LogScroller.ChangeView(null, LogScroller.ScrollableHeight, null, disableAnimation: true);
    }

    void ShowMessage(InfoBarSeverity severity, string title, string message)
    {
        Message.Severity = severity;
        Message.Title = title;
        Message.Message = message;
        Message.IsOpen = true;
    }

    void HideMessage() => Message.IsOpen = false;
}
