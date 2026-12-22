import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart' show PackageInfo;

import '../l10n/l10n.dart';
import '../main.dart';
import '../models/browse_sections.dart';
import '../models/word.dart';
import '../config.dart' show CdnConfig;
import '../services/app_version.dart';
import '../services/dictionary_service.dart';
import '../services/download_service.dart' show BatchSummary, VideoEntry;
import '../services/format_bytes.dart';
import '../services/settings_service.dart' show AppLanguage, ThemeChoice;
import '../widgets/download_banner.dart';
import '../widgets/download_dialogs.dart';
import '../widgets/fast_scroller.dart';
import '../widgets/onboarding.dart';
import 'word_detail_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

enum HomeTab { all, words, numbers, alphabet }

class _HomeScreenState extends State<HomeScreen> {
  bool _ready = false;
  String? _error;
  final TextEditingController _searchController = TextEditingController();

  List<SearchResult> _results = const [];
  List<Word> _browseList = const [];
  bool _searchMode = false;
  bool _favoritesOnly = false;
  HomeTab _tab = HomeTab.all;
  StreamSubscription<BatchSummary>? _batchSub;
  StreamSubscription<void>? _stallSub;

  /// The background-stall hint is shown at most once per app session.
  static bool _stallHintShown = false;

  /// Language the browse list and search results were computed for: they
  /// are redone only when it changes, not on every settings notification
  /// (favorite toggles, theme…).
  AppLanguage? _listLanguage;

  String? get _typeFilter => switch (_tab) {
    HomeTab.words => '0',
    HomeTab.numbers => '1',
    HomeTab.alphabet => '2',
    _ => null,
  };

  @override
  void initState() {
    super.initState();
    _init();
    App.settings.addListener(_onSettingsChanged);
    _batchSub = App.downloads.batchEnded.listen(_onBatchEnded);
    _stallSub = App.downloads.backgroundStall.listen(_onBackgroundStall);
    unawaited(AppVersion.load()); // the settings footer shows it
  }

  @override
  void dispose() {
    _batchSub?.cancel();
    _stallSub?.cancel();
    App.settings.removeListener(_onSettingsChanged);
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    try {
      // Settings were loaded by main(); the list only needs the dictionary.
      await App.dictionary.load();
      _listLanguage = App.settings.language;
      _browseList = _browse();
      if (!mounted) return;
      setState(() => _ready = true);
      // First launch: show the onboarding once (re-openable in settings).
      if (!App.settings.introSeen) {
        WidgetsBinding.instance.addPostFrameCallback((_) async {
          if (!mounted) return;
          await Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => const OnboardingPage(), fullscreenDialog: true));
          App.settings.setIntroSeen();
        });
      }
      // Warm the media manifest after the first frame so the first tap on a
      // word isn't slow (it's only file names; media bytes stay lazy).
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        await App.media.load();
        if (mounted) setState(() {});
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = '$e';
          _ready = true;
        });
      }
      return;
    }
    // Not awaited: the list is already up. Everything that needs downloads
    // or the catalog awaits the same memoised initialize().
    unawaited(_initDownloads());
  }

  /// Downloader start-up (catalog, sweep, native queue), off the critical
  /// path of the first frame.
  Future<void> _initDownloads() async {
    await App.downloads.initialize();
    if (!mounted) return;
    // Surface a silent downloader failure instead of degrading quietly.
    if (CdnConfig.useCdn &&
        !kIsWeb &&
        (Platform.isAndroid || Platform.isIOS) &&
        !App.downloads.active) {
      _snack(context.l10n.cdnUnavailable);
    }
    // Auto-*check* at startup (cheap manifest fetch); applying is manual.
    // Runs even with nothing downloaded: the fetched manifest also becomes
    // the verification catalog, so re-encoded CDN files can still be
    // downloaded (mobile fetches a video before playing it).
    if (App.downloads.active && App.settings.checkUpdates) {
      unawaited(_startupUpdateCheck());
    }
  }

  /// In-app summary once a download batch ends: done, or how many failed
  /// with a retry for exactly those.
  void _onBatchEnded(BatchSummary summary) {
    if (!mounted) return;
    final l = context.l10n;
    final messenger = ScaffoldMessenger.of(context);
    if (summary.interrupted) {
      // A download-all of an earlier run was cut short (app killed).
      messenger.showSnackBar(SnackBar(
        content: Text(l.downloadAllInterrupted(summary.interruptedLeft)),
        duration: const Duration(seconds: 15),
        persist: false, // with an action, the default is to never time out
        action: SnackBarAction(
          label: l.resume,
          onPressed: () => _downloadAll(confirm: false),
        ),
      ));
      return;
    }
    if (summary.failed.isEmpty) {
      messenger.showSnackBar(
          SnackBar(content: Text(l.batchDone(summary.total))));
      return;
    }
    messenger.showSnackBar(SnackBar(
      content: Text(l.batchFailed(summary.failed.length, summary.total)),
      duration: const Duration(seconds: 10),
      persist: false,
      action: SnackBarAction(
        label: l.retry,
        onPressed: () => _retryFailed(summary.failed),
      ),
    ));
  }

  /// Android: the batch made no progress while the app was in the
  /// background (typically a firewall/VPN app blocking background network).
  void _onBackgroundStall(void _) {
    if (!mounted || _stallHintShown) return;
    _stallHintShown = true;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(context.l10n.backgroundStallHint),
      duration: const Duration(seconds: 10),
    ));
  }

  Future<void> _retryFailed(List<VideoEntry> failed) async {
    final dl = App.downloads;
    final bytes = failed.fold(0, (a, e) => a + e.size);
    if (!await DownloadDialogs.ensureNetworkOk(context, dl, bytes)) {
      if (mounted) _snack(context.l10n.nothingDownloaded);
      return;
    }
    if (!mounted) return;
    // replace: a failed content update still has its old copy.
    _snack(context.l10n.downloadStarted(
        dl.enqueueAll(failed, replace: true, continued: true)));
  }

  Future<void> _startupUpdateCheck() async {
    await App.updates.check();
    final changed = App.updates.changedEntriesFor(App.downloads);
    if (!mounted || changed.isEmpty || App.updates.dismissedThisSession) {
      return;
    }
    await DownloadDialogs.showUpdatePrompt(
      context,
      changed.length,
      changed.fold(0, (a, e) => a + e.size),
    );
  }

  /// The download-all button, and the resume of an interrupted one
  /// ([confirm] false: the user just asked for it).
  Future<void> _downloadAll({bool confirm = true}) async {
    final dl = App.downloads;
    if (!dl.active) return;
    final remaining = dl.remainingEntries();
    final bytes = remaining.fold(0, (a, e) => a + e.size);
    if (remaining.isEmpty) {
      _snack(context.l10n.allDownloaded);
      return;
    }
    if (confirm &&
        !await DownloadDialogs.confirmBatch(context, remaining.length, bytes)) {
      return;
    }
    if (!mounted) return;
    if (!await DownloadDialogs.ensureNetworkOk(context, dl, bytes)) {
      if (mounted) _snack(context.l10n.nothingDownloaded);
      return;
    }
    if (!mounted) return;
    final started =
        dl.enqueueAll(remaining, continued: true, downloadAll: true);
    _snack(context.l10n.downloadStarted(started));
  }

  Future<void> _deleteAllData() async {
    final dl = App.downloads;
    if (dl.downloadedCount == 0) return;
    if (!await DownloadDialogs.confirmDeleteAll(context, dl)) return;
    if (!mounted) return;
    final n = await dl.deleteAll();
    if (mounted) _snack(context.l10n.deletedVideos(n));
  }

  Future<void> _showIntro() async {
    await Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => const OnboardingPage(), fullscreenDialog: true));
    App.settings.setIntroSeen();
  }

  Future<void> _manualUpdateCheck() async {
    await App.updates.check();
    if (!mounted) return;
    if (App.updates.lastError != null) {
      _snack(context.l10n.updateCheckFailed('${App.updates.lastError}'));
      return;
    }
    final changed = App.updates.changedEntriesFor(App.downloads);
    if (changed.isEmpty) {
      _snack(context.l10n.upToDate);
      return;
    }
    await DownloadDialogs.showUpdatePrompt(
      context,
      changed.length,
      changed.fold(0, (a, e) => a + e.size),
    );
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  void _onSettingsChanged() {
    if (!mounted) return;
    setState(() {
      // Before _init has built the lists there is nothing to redo.
      if (_listLanguage == null || _listLanguage == App.settings.language) {
        return;
      }
      // Language flipped: the search results (and their highlight offsets)
      // belong to the old language, and so does the browse order when the
      // headword language changed (en ↔ mixed keep English headwords).
      final wasEnglish = _listLanguage != AppLanguage.vi;
      _listLanguage = App.settings.language;
      if (wasEnglish != App.settings.showsEnglish) _browseList = _browse();
      if (_searchMode) _results = _search(_searchController.text);
    });
  }

  /// Browse list of the selected tab, in the order of the displayed
  /// headword language.
  List<Word> _browse() => App.dictionary.browse(
        typeFilter: _typeFilter,
        english: App.settings.showsEnglish,
      );

  /// The one search call (text field, tab switch, language change).
  /// Untrimmed: a trailing space marks the last syllable complete
  /// ("do " matches "do Thái", not "doanh trại").
  List<SearchResult> _search(String query) {
    final lang = App.settings.language;
    return App.dictionary.search(
      query,
      typeFilter: _typeFilter,
      searchEnglish: lang != AppLanguage.vi,
      searchVietnamese: lang != AppLanguage.en,
    );
  }

  /// Searching keeps the favorites filter: with favorites-only on, the
  /// query searches within the favorites. Leaving search keeps the browse
  /// list as it is (and so its scroll position): [_setTab] already kept it
  /// in sync with the selected tab.
  void _onSearchChanged(String value) {
    final q = value.trim();
    setState(() {
      _searchMode = q.isNotEmpty;
      _results = _searchMode ? _search(value) : const [];
    });
  }

  void _setTab(HomeTab t) {
    setState(() {
      _tab = t;
      // Keep the browse list in sync even while a search is running: if the
      // user clears the query afterwards, the list must belong to this tab.
      _browseList = _browse();
      if (_searchMode) _results = _search(_searchController.text);
    });
  }

  void _openWord(Word w) {
    Navigator.of(context).push(
      PageRouteBuilder(
        pageBuilder: (_, _, _) => WordDetailScreen(word: w),
        transitionsBuilder: (_, anim, _, child) => FadeTransition(
          opacity: anim,
          child: SlideTransition(
            position: Tween(
              begin: const Offset(0, .02),
              end: Offset.zero,
            ).chain(CurveTween(curve: Curves.easeOutCubic)).animate(anim),
            child: child,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = context.l10n;
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        centerTitle: false,
        elevation: 0,
        title: Text(
          l.appTitle,
          style: const TextStyle(fontWeight: FontWeight.w700, height: 1.0),
        ),
        actions: [
          IconButton(
            tooltip: _favoritesOnly ? l.favoritesHide : l.favoritesShow,
            icon: Icon(
              _favoritesOnly ? Icons.favorite : Icons.favorite_border,
              color: _favoritesOnly ? theme.colorScheme.error : null,
            ),
            // The query stays: it then searches within (or beyond) the
            // favorites.
            onPressed: () => setState(() => _favoritesOnly = !_favoritesOnly),
          ),
          IconButton(
            tooltip: l.settingsTooltip,
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => _showSettings(context),
          ),
        ],
      ),
      body: !_ready
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(
              child: Text(
                l.loadError('$_error'),
                textAlign: TextAlign.center,
              ),
            )
          : SafeArea(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                        child: TextField(
                          controller: _searchController,
                          onChanged: _onSearchChanged,
                          textInputAction: TextInputAction.search,
                          decoration: InputDecoration(
                            hintText: _favoritesOnly
                                ? l.searchFavoritesHint
                                : l.searchHint,
                            prefixIcon: const Icon(Icons.search),
                            suffixIcon: _searchMode
                                ? IconButton(
                                    icon: const Icon(Icons.close),
                                    onPressed: () {
                                      _searchController.clear();
                                      _onSearchChanged('');
                                    },
                                  )
                                : null,
                            filled: true,
                            fillColor:
                                theme.colorScheme.surfaceContainerHighest,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(16),
                              borderSide: BorderSide.none,
                            ),
                            contentPadding: const EdgeInsets.symmetric(
                              vertical: 14,
                            ),
                          ),
                        ),
                      ),
                      const DownloadBanner(),
                      _CategoryTabs(selected: _tab, onSelected: _setTab),
                      Expanded(child: _buildList()),
                    ],
                  ),
                ),
              ),
            ),
    );
  }

  /// The browse list stays mounted (offstage) while search results or the
  /// favorites show, so coming back lands where the user left it. Each tab
  /// also keeps its own position in PageStorage across tab switches.
  Widget _buildList() {
    final browseHidden = _searchMode || _favoritesOnly;
    return Stack(
      fit: StackFit.expand,
      children: [
        Offstage(
          offstage: browseHidden,
          child: TickerMode(enabled: !browseHidden, child: _buildBrowse()),
        ),
        if (_searchMode)
          _buildSearchResults()
        else if (_favoritesOnly)
          _buildFavorites(),
      ],
    );
  }

  Widget _buildSearchResults() {
    final query = _searchController.text.trim();
    final results = _favoritesOnly
        ? _results.where((r) => App.settings.isFavorite(r.word)).toList()
        : _results;
    if (results.isEmpty) {
      return Center(
        child: Text(
          _favoritesOnly
              ? context.l10n.searchNoFavoriteResults(query)
              : context.l10n.searchNoResults(query),
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodyLarge,
        ),
      );
    }
    return ListView.builder(
      // A new query (or tab) starts at the top, with its best matches.
      key: ValueKey(
          'search.${_tab.name}.$_favoritesOnly.${_searchController.text}'),
      itemExtent: 64,
      itemCount: results.length,
      itemBuilder: (_, i) =>
          _WordTile(results[i], onTap: () => _openWord(results[i].word)),
    );
  }

  Widget _buildFavorites() {
    final favs = _browseList
        .where((w) => App.settings.isFavorite(w))
        .toList();
    if (favs.isEmpty) {
      return Center(
        child: Text(
          context.l10n.favoritesEmpty,
          style: Theme.of(context).textTheme.bodyLarge,
        ),
      );
    }
    return ListView.builder(
      key: ValueKey('favorites.${_tab.name}'),
      itemExtent: 64,
      itemCount: favs.length,
      itemBuilder: (_, i) => _WordTile(
        SearchResult(favs[i], -1, 0, 0),
        onTap: () => _openWord(favs[i]),
      ),
    );
  }

  Widget _buildBrowse() {
    if (_browseList.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    // Alphabet grouping for the big tabs; small curated tabs stay plain.
    bool group = _tab == HomeTab.all || _tab == HomeTab.words;
    final english = App.settings.showsEnglish;
    return _GroupedBrowseList(
      key: ValueKey(_tab), // new state + ScrollController per tab, never shared
      // Per tab and headword language: a language flip reorders the list,
      // so an old offset would land somewhere unrelated.
      storageKey: PageStorageKey<String>('browse.${_tab.name}.$english'),
      words: _browseList,
      group: group,
      numeric: _tab == HomeTab.numbers, // type '1'
      onOpen: _openWord,
    );
  }

  void _showSettings(BuildContext context) {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        return AnimatedBuilder(
          animation: Listenable.merge([
            App.settings,
            App.downloads,
            App.updates,
          ]),
          builder: (sheetContext, _) {
            final theme = Theme.of(sheetContext);
            final l = sheetContext.l10n;
            final dl = App.downloads;
            final optionTitle = theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w600,
            );
            final muted = theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            );
            return SafeArea(
              child: SingleChildScrollView(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(l.settingsTitle, style: theme.textTheme.titleLarge),
                      const SizedBox(height: 16),
                      Text(l.settingsRegion, style: optionTitle),
                      const SizedBox(height: 8),
                      SegmentedButton<Region>(
                        showSelectedIcon: false, // no width change on select
                        segments: [
                          ButtonSegment(
                            value: Region.north,
                            label: SizedBox(
                              width: 64,
                              child: Center(child: Text(l.regionNorth)),
                            ),
                          ),
                          ButtonSegment(
                            value: Region.central,
                            label: SizedBox(
                              width: 64,
                              child: Center(child: Text(l.regionCentral)),
                            ),
                          ),
                          ButtonSegment(
                            value: Region.south,
                            label: SizedBox(
                              width: 64,
                              child: Center(child: Text(l.regionSouth)),
                            ),
                          ),
                        ],
                        selected: {App.settings.defaultRegion},
                        onSelectionChanged: (sel) =>
                            App.settings.setDefaultRegion(sel.first),
                      ),
                      const SizedBox(height: 20),
                      Text(l.settingsLanguage, style: optionTitle),
                      const SizedBox(height: 8),
                      SegmentedButton<AppLanguage>(
                        showSelectedIcon: false, // no width change on select
                        segments: [
                          ButtonSegment(
                            value: AppLanguage.vi,
                            label: SizedBox(
                              width: 96,
                              child: Center(child: Text(l.languageVietnamese)),
                            ),
                          ),
                          ButtonSegment(
                            value: AppLanguage.mixed,
                            label: SizedBox(
                              width: 72,
                              child: Center(child: Text(l.languageMixed)),
                            ),
                          ),
                          ButtonSegment(
                            value: AppLanguage.en,
                            label: SizedBox(
                              width: 72,
                              child: Center(child: Text(l.languageEnglish)),
                            ),
                          ),
                        ],
                        selected: {App.settings.language},
                        onSelectionChanged: (sel) =>
                            App.settings.setLanguage(sel.first),
                      ),
                      const SizedBox(height: 20),
                      Text(l.settingsTheme, style: optionTitle),
                      const SizedBox(height: 8),
                      SegmentedButton<ThemeChoice>(
                        showSelectedIcon: false, // no width change on select
                        segments: [
                          ButtonSegment(
                            value: ThemeChoice.dark,
                            label: SizedBox(
                              width: 60,
                              child: Center(child: Text(l.themeDark)),
                            ),
                          ),
                          ButtonSegment(
                            value: ThemeChoice.black,
                            label: SizedBox(
                              width: 60,
                              child: Center(child: Text(l.themeBlack)),
                            ),
                          ),
                          ButtonSegment(
                            value: ThemeChoice.light,
                            label: SizedBox(
                              width: 60,
                              child: Center(child: Text(l.themeLight)),
                            ),
                          ),
                        ],
                        selected: {App.settings.theme},
                        onSelectionChanged: (sel) =>
                            App.settings.setTheme(sel.first),
                      ),
                      if (dl.active) ...[
                        const SizedBox(height: 20),
                        Text(l.settingsDownloads, style: optionTitle),
                        const SizedBox(height: 8),
                        Text(
                          l.downloadedSummary(
                            dl.downloadedCount,
                            dl.catalogCount,
                            formatBytes(dl.downloadedBytes),
                          ),
                          style: muted,
                        ),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          title: Text(l.checkUpdates, style: optionTitle),
                          subtitle: Text(l.checkUpdatesOff, style: muted),
                          value: App.settings.checkUpdates,
                          onChanged: (v) => App.settings.setCheckUpdates(v),
                        ),
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            OutlinedButton.icon(
                              icon: const Icon(
                                Icons.download_for_offline_outlined,
                                size: 18,
                              ),
                              label: Text(l.downloadAll),
                              onPressed: () {
                                Navigator.pop(sheetContext);
                                _downloadAll();
                              },
                            ),
                            OutlinedButton.icon(
                              icon: App.updates.checking
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.sync, size: 18),
                              label: Text(l.checkNow),
                              onPressed: App.updates.checking
                                  ? null
                                  : () {
                                      Navigator.pop(sheetContext);
                                      _manualUpdateCheck();
                                    },
                            ),
                            OutlinedButton.icon(
                              icon: const Icon(Icons.delete_outline, size: 18),
                              label: Text(l.deleteDownloaded),
                              onPressed: dl.downloadedCount == 0
                                  ? null
                                  : () {
                                      Navigator.pop(sheetContext);
                                      _deleteAllData();
                                    },
                            ),
                          ],
                        ),
                      ],
                      // Outside the downloads block: web and the full flavor
                      // have the intro too.
                      if (!dl.active) const SizedBox(height: 12),
                      TextButton.icon(
                        icon: const Icon(Icons.slideshow, size: 18),
                        label: Text(l.replayIntro),
                        onPressed: () {
                          Navigator.pop(sheetContext);
                          _showIntro();
                        },
                      ),
                      const SizedBox(height: 16),
                      Text(
                        '${l.wordCount(App.dictionary.count)}\n\n'
                        '${l.dataCredit}',
                        style: muted,
                      ),
                      FutureBuilder<PackageInfo?>(
                        future: AppVersion.load(),
                        initialData: AppVersion.info,
                        builder: (_, snap) {
                          final info = snap.data;
                          if (info == null) return const SizedBox.shrink();
                          return Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Text(
                              l.appVersion(info.version, info.buildNumber),
                              style: muted,
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class _CategoryTabs extends StatelessWidget {
  final HomeTab selected;
  final ValueChanged<HomeTab> onSelected;

  const _CategoryTabs({required this.selected, required this.onSelected});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    Widget chip(HomeTab t, String label) {
      final sel = t == selected;
      return Padding(
        padding: const EdgeInsets.only(right: 8),
        child: ChoiceChip(
          label: Text(label),
          selected: sel,
          showCheckmark: false,
          labelStyle: TextStyle(
            fontWeight: sel ? FontWeight.w700 : FontWeight.w500,
            color: sel
                ? theme.colorScheme.onPrimary
                : theme.colorScheme.onSurface,
          ),
          selectedColor: theme.colorScheme.primary,
          onSelected: (_) => onSelected(t),
        ),
      );
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          chip(HomeTab.all, context.l10n.tabAll),
          chip(HomeTab.words, context.l10n.tabWords),
          chip(HomeTab.numbers, context.l10n.tabNumbers),
          chip(HomeTab.alphabet, context.l10n.tabAlphabet),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Browse list: alphabet-grouped (optional), fixed-extent rows for exact
// offset math, scrubbed via the FastScroller gutter (contacts-style).
// ---------------------------------------------------------------------------

class _GroupedBrowseList extends StatefulWidget {
  /// Already in display order (DictionaryService.browse): Vietnamese
  /// collation, or the English order when English headwords are shown.
  final List<Word> words;
  final bool group;

  /// Numbers tab: natural numeric order ("2" before "10") instead.
  final bool numeric;
  final ValueChanged<Word> onOpen;

  /// Where the list keeps its scroll offset (PageStorage).
  final PageStorageKey<String> storageKey;

  const _GroupedBrowseList({
    super.key,
    required this.storageKey,
    required this.words,
    required this.group,
    this.numeric = false,
    required this.onOpen,
  });

  @override
  State<_GroupedBrowseList> createState() => _GroupedBrowseListState();
}

/// Section letter (null when not grouped) and its words.
typedef _Section = (String?, List<Word>);

class _GroupedBrowseListState extends State<_GroupedBrowseList> {
  // Must match the real rendered heights (check in Flutter Inspector).
  static const double _tileExtent = 64;
  static const double _headerExtent = 48;

  final ScrollController _scroll = ScrollController();
  List<_Section> _sections = const [];
  List<double> _sectionOffsets =
      const []; // scroll offset where each section starts

  @override
  void initState() {
    super.initState();
    _rebuildRows();
  }

  @override
  void didUpdateWidget(_GroupedBrowseList old) {
    super.didUpdateWidget(old);
    if (!identical(old.words, widget.words) ||
        old.group != widget.group ||
        old.numeric != widget.numeric ||
        _lastEnglish != _english) {
      _rebuildRows();
      if (_scroll.hasClients) _scroll.jumpTo(0);
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  bool get _english => App.settings.showsEnglish; // headword language
  bool _lastEnglish = false; // rebuild rows when the language flips

  void _rebuildRows() {
    _lastEnglish = _english;
    // No re-sort here: the words arrive in display order (see [words]).
    final words = widget.numeric
        ? BrowseSections.numericOrder(widget.words)
        : widget.words;

    final sections = <_Section>[];
    if (!widget.group) {
      if (words.isNotEmpty) sections.add((null, words));
    } else {
      for (final w in words) {
        // A–Z (plus Đ in Vietnamese, right after D) — see sectionOf.
        final s = BrowseSections.sectionOf(w, english: _english);
        if (sections.isEmpty || sections.last.$1 != s) sections.add((s, []));
        sections.last.$2.add(w);
      }
    }
    _sections = sections;
    _sectionOffsets = [];
    var offset = 0.0;
    for (final (_, words) in sections) {
      _sectionOffsets.add(offset);
      offset += _headerExtent + words.length * _tileExtent;
    }
  }

  /// Section letter at a content position (binary search over section starts).
  String _labelAt(double pos) {
    if (_sections.isEmpty) return '';
    var lo = 0, hi = _sectionOffsets.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (_sectionOffsets[mid] <= pos + 1) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return _sections[lo].$1 ?? '';
  }

  @override
  Widget build(BuildContext context) {
    if (_sections.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }

    // The framework auto-adds a scrollbar on web/desktop; switch it off so
    // it doesn't double up with our own thumb.
    final list = ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
      // One fixed-extent sliver per section: finding the visible rows is plain
      // division. A single list with two row heights (itemExtentBuilder) adds
      // up the heights from row 0 for every visible row on every frame.
      child: CustomScrollView(
        key: widget.storageKey,
        controller: _scroll,
        slivers: [
          for (final (letter, words) in _sections) ...[
            if (letter != null)
              SliverToBoxAdapter(child: _SectionHeader(label: letter)),
            SliverFixedExtentList.builder(
              itemExtent: _tileExtent,
              itemCount: words.length,
              itemBuilder: (_, i) => _WordTile(
                SearchResult(words[i], -1, 0, 0),
                onTap: () => widget.onOpen(words[i]),
              ),
            ),
          ],
        ],
      ),
    );

    // Small curated tabs (numbers / alphabet): plain scrollbar, no letters.
    if (!widget.group) {
      return Scrollbar(controller: _scroll, interactive: true, child: list);
    }
    return FastScroller(controller: _scroll, labelAt: _labelAt, child: list);
  }
}

class _SectionHeader extends StatelessWidget {
  final String label;
  const _SectionHeader({required this.label});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      height: _GroupedBrowseListState._headerExtent,
      alignment: Alignment.centerLeft,
      padding: const EdgeInsets.fromLTRB(24, 0, 16, 0),
      child: Text(
        label,
        style: theme.textTheme.titleMedium?.copyWith(
          fontWeight: FontWeight.w800,
          color: theme.colorScheme.primary,
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------

/// A lean list tile: no Card. With 3,300+ rows in the "Tất cả" tab, heavy
/// tiles make scrolling unusable. Definitions are not shown in lists
/// (available in the detail screen). Vietnamese mode shows the original
/// single-language row; English mode shows the English gloss as the headword
/// with the Vietnamese word beneath.
class _WordTile extends StatelessWidget {
  final SearchResult result;
  final VoidCallback onTap;

  const _WordTile(this.result, {required this.onTap});

  @override
  Widget build(BuildContext context) {
    final w = result.word;
    final theme = Theme.of(context);
    final english = App.settings.showsEnglish; // headword language
    final bilingual = App.settings.isMixed; // + Vietnamese companion line
    final primary = w.displayWord(english: english);
    final subtitle = w.subtitleWord(bilingual: bilingual);
    // The match can sit on either line: on the English gloss when the query
    // matched English, otherwise on the Vietnamese headword (also when the
    // gloss is missing and the primary line fell back to Vietnamese).
    final highlightPrimary = !bilingual || result.onEnglish || subtitle == null;
    final highlight = TextStyle(
      color: theme.colorScheme.error,
      fontWeight: FontWeight.w800,
    );

    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
        child: Material(
          color: theme.colorScheme.surface,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: onTap,
            child: SizedBox(
              height: 60,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _wordLine(
                            primary,
                            highlight: highlightPrimary,
                            style: theme.textTheme.bodyLarge?.copyWith(
                              fontWeight: FontWeight.w600,
                              color: theme.colorScheme.onSurface,
                            ),
                            highlightStyle: highlight,
                          ),
                          if (subtitle != null)
                            _wordLine(
                              subtitle,
                              highlight: !highlightPrimary,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                              highlightStyle: highlight,
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                    FavoriteIcon(
                      word: w,
                      padding: const EdgeInsets.only(right: 8),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// One tile line. With [highlight], the matched range (offsets into the
  /// text as displayed) is accent-colored.
  Widget _wordLine(
    String text, {
    required bool highlight,
    required TextStyle? style,
    required TextStyle? highlightStyle,
  }) {
    final m = result.matchStart;
    final len = result.matchLength;
    if (!highlight || m < 0 || len <= 0 || m + len > text.length) {
      return Text(text,
          maxLines: 1, overflow: TextOverflow.ellipsis, style: style);
    }
    return Text.rich(
      TextSpan(
        style: style,
        children: [
          TextSpan(text: text.substring(0, m)),
          TextSpan(text: text.substring(m, m + len), style: highlightStyle),
          TextSpan(text: text.substring(m + len)),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }
}

class FavoriteIcon extends StatefulWidget {
  final Word word;
  final EdgeInsetsGeometry? padding;
  const FavoriteIcon({super.key, required this.word, this.padding});

  @override
  State<FavoriteIcon> createState() => _FavoriteIconState();
}

class _FavoriteIconState extends State<FavoriteIcon> {
  @override
  Widget build(BuildContext context) {
    final isFav = App.settings.isFavorite(widget.word);
    return IconButton(
      padding: widget.padding ?? EdgeInsets.zero,
      visualDensity: VisualDensity.compact,
      icon: Icon(
        isFav ? Icons.favorite : Icons.favorite_border,
        size: 22,
        color: isFav ? Theme.of(context).colorScheme.error : null,
      ),
      onPressed: () async {
        await App.settings.toggleFavorite(widget.word);
        if (mounted) setState(() {});
      },
    );
  }
}
