import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/word.dart';

/// App settings (theme, language, default sign region, update checks,
/// favorites) stored in shared_preferences. Theme logic mirrors vsl-school.
enum ThemeChoice { dark, black, light }

/// Interface language. Vietnamese stays the default: the content itself is
/// Vietnamese, and existing installs keep what they already had.
///
///  - [vi]     purely Vietnamese (the original interface)
///  - [en]     purely English: English headwords, English-only search
///  - [mixed]  English headwords with Vietnamese kept as a companion
///             (subtitle, definition underneath, bilingual search)
enum AppLanguage {
  vi,
  en,
  mixed;

  /// Locale for the interface chrome. "Mixed" uses the English UI.
  Locale get locale => Locale(this == AppLanguage.mixed ? 'en' : name);
}

class SettingsService extends ChangeNotifier {
  static const _regionKey = 'vsl.default_region';
  static const _favoritesKey = 'vsl.favorites';
  static const _themeKey = 'vsl.theme';
  static const _languageKey = 'vsl.language';
  static const _checkUpdatesKey = 'vsl.check_updates';
  static const _introKey = 'vsl.intro_seen';

  /// Last selected language, readable from services that have no
  /// [BuildContext] (background download notifications). Kept in sync by
  /// [load] and [setLanguage] so it is never stale.
  static AppLanguage currentLanguage = AppLanguage.vi;

  Region _defaultRegion = Region.north;
  Set<String> _favorites = {};
  ThemeChoice _theme = ThemeChoice.dark;
  AppLanguage _language = AppLanguage.vi;
  bool _checkUpdates = true; // auto-check for content updates at startup
  bool _introSeen = false; // first-launch onboarding shown
  Future<void>? _loading; // load() is idempotent: one shared read

  Region get defaultRegion => _defaultRegion;
  Set<String> get favorites => _favorites;
  ThemeChoice get theme => _theme;
  AppLanguage get language => _language;

  /// True when the headword language is English (`en` and `mixed`).
  bool get showsEnglish => _language != AppLanguage.vi;

  /// True for [AppLanguage.mixed]: English leads but Vietnamese stays
  /// visible (subtitle line, definition underneath, bilingual search).
  bool get isMixed => _language == AppLanguage.mixed;
  bool get checkUpdates => _checkUpdates;
  bool get introSeen => _introSeen;

  /// Never throws: a failed read leaves the defaults in place, so the app
  /// still starts. The failure is not cached — a later call reads again.
  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _defaultRegion = Region.values.asNameMap()[prefs.getString(_regionKey)] ??
          Region.north;
      _favorites = (prefs.getStringList(_favoritesKey) ?? const []).toSet();
      _theme = ThemeChoice.values.asNameMap()[prefs.getString(_themeKey)] ??
          ThemeChoice.dark;
      _language =
          AppLanguage.values.asNameMap()[prefs.getString(_languageKey)] ??
              AppLanguage.vi;
      _checkUpdates = prefs.getBool(_checkUpdatesKey) ?? true;
      _introSeen = prefs.getBool(_introKey) ?? false;
    } catch (e) {
      debugPrint('[SETTINGS] load failed, using defaults: $e');
      // A read that failed halfway must not leave a mix of values.
      _defaultRegion = Region.north;
      _favorites = {};
      _theme = ThemeChoice.dark;
      _language = AppLanguage.vi;
      _checkUpdates = true;
      _introSeen = false;
      _loading = null; // retry on the next load()
    }
    currentLanguage = _language;
  }

  /// Marks the onboarding as seen (first-run intro and manual re-views).
  Future<void> setIntroSeen() async {
    if (_introSeen) return;
    _introSeen = true;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_introKey, true);
  }

  Future<void> setCheckUpdates(bool on) async {
    if (on == _checkUpdates) return;
    _checkUpdates = on;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_checkUpdatesKey, on);
  }

  Future<void> setTheme(ThemeChoice choice) async {
    if (choice == _theme) return;
    _theme = choice;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_themeKey, choice.name);
  }

  Future<void> setLanguage(AppLanguage language) async {
    if (language == _language) return;
    _language = language;
    currentLanguage = language;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_languageKey, language.name);
  }

  Future<void> setDefaultRegion(Region region) async {
    if (region == _defaultRegion) return;
    _defaultRegion = region;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_regionKey, region.name);
  }

  bool isFavorite(Word w) => _favorites.contains(w.id);

  Future<void> toggleFavorite(Word w) async {
    if (!_favorites.remove(w.id)) _favorites.add(w.id);
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_favoritesKey, _favorites.toList());
  }
}
