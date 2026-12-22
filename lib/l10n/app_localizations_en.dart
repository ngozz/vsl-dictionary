// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get appTitle => 'VSL Dictionary';

  @override
  String get appWindowTitle => 'Vietnamese Sign Language Dictionary';

  @override
  String get favoritesShow => 'Show favorites';

  @override
  String get favoritesHide => 'Show all';

  @override
  String get settingsTooltip => 'Settings';

  @override
  String get searchHint => 'Search for a word…';

  @override
  String searchNoResults(String query) {
    return 'No results for “$query”';
  }

  @override
  String get favoritesEmpty => 'No favorites yet';

  @override
  String loadError(String error) {
    return 'Could not load data:\n$error';
  }

  @override
  String get cdnUnavailable => 'Downloads are unavailable right now.';

  @override
  String get searchFavoritesHint => 'Search favorites…';

  @override
  String searchNoFavoriteResults(String query) {
    return 'No favorites match “$query”';
  }

  @override
  String get tabAll => 'All';

  @override
  String get tabWords => 'Words';

  @override
  String get tabNumbers => 'Numbers';

  @override
  String get tabAlphabet => 'Alphabet';

  @override
  String get settingsTitle => 'Settings';

  @override
  String get settingsRegion => 'Default sign region';

  @override
  String get regionNorth => 'North';

  @override
  String get regionCentral => 'Central';

  @override
  String get regionSouth => 'South';

  @override
  String get settingsTheme => 'Theme';

  @override
  String get themeDark => 'Dark';

  @override
  String get themeBlack => 'Black';

  @override
  String get themeLight => 'Light';

  @override
  String get settingsLanguage => 'Language';

  @override
  String get languageVietnamese => 'Tiếng Việt';

  @override
  String get languageEnglish => 'English';

  @override
  String get languageMixed => 'Mixed';

  @override
  String get settingsDownloads => 'Downloads & updates';

  @override
  String downloadedSummary(int done, int total, String size) {
    return 'Downloaded: $done/$total videos ($size)';
  }

  @override
  String get checkUpdates => 'Check for updates on launch';

  @override
  String get checkUpdatesOff => 'Off = fully offline once downloaded';

  @override
  String get downloadAll => 'Download the whole dictionary';

  @override
  String get checkNow => 'Check for updates';

  @override
  String get deleteDownloaded => 'Delete downloaded data';

  @override
  String get replayIntro => 'View the guide again';

  @override
  String wordCount(int count) {
    return 'Words: $count';
  }

  @override
  String get dataCredit => 'Data from the “NgonTay” project.';

  @override
  String get allDownloaded => 'Everything is already downloaded.';

  @override
  String get nothingDownloaded => 'Download not started.';

  @override
  String downloadStarted(int count) {
    return 'Started downloading $count videos…';
  }

  @override
  String deletedVideos(int count) {
    return 'Deleted $count videos.';
  }

  @override
  String updateCheckFailed(String error) {
    return 'Could not check: $error';
  }

  @override
  String get upToDate => 'Content is up to date.';

  @override
  String bannerDeleting(int done, int total) {
    return 'Deleting $done/$total videos…';
  }

  @override
  String get bannerCanceling => 'Cancelling…';

  @override
  String bannerDownloading(int done, int total) {
    return 'Downloading $done/$total videos…';
  }

  @override
  String get cancel => 'Cancel';

  @override
  String batchDone(int count) {
    return 'Downloaded $count videos.';
  }

  @override
  String batchFailed(int failed, int total) {
    return '$failed of $total videos failed to download.';
  }

  @override
  String get retry => 'Retry';

  @override
  String downloadAllInterrupted(int count) {
    return 'Download all was interrupted — $count videos left. Resume?';
  }

  @override
  String get resume => 'Resume';

  @override
  String get cancelBatchTitle => 'Stop downloading?';

  @override
  String cancelBatchBody(int count) {
    return '$count videos are still left. Videos already downloaded are kept.';
  }

  @override
  String get keepDownloading => 'Keep downloading';

  @override
  String get stopDownloading => 'Stop';

  @override
  String get deleteTitle => 'Delete downloaded data';

  @override
  String deleteBody(int count, String size) {
    return 'Delete $count downloaded videos (~$size)? Videos will stream from the CDN.';
  }

  @override
  String get deleteCancelsDownloads =>
      'Downloads in progress will also be cancelled.';

  @override
  String get delete => 'Delete';

  @override
  String get batchTitle => 'Download content';

  @override
  String batchBody(int count, String size) {
    return 'Will download $count videos (~$size).\nWi-Fi recommended. Continue?';
  }

  @override
  String get later => 'Later';

  @override
  String get download => 'Download';

  @override
  String get noWifiTitle => 'No Wi-Fi detected';

  @override
  String noWifiBody(String size) {
    return 'This device is on mobile data. Continue downloading (~$size)?';
  }

  @override
  String get continueLabel => 'Continue';

  @override
  String get updateTitle => 'Content update available';

  @override
  String updateBody(int count, String size) {
    return '$count videos have new versions (~$size). Update to get the latest.';
  }

  @override
  String get update => 'Update';

  @override
  String updateStarted(int count) {
    return 'Re-downloading $count updated videos…';
  }

  @override
  String get meaning => 'Meaning';

  @override
  String get replay => 'Replay';

  @override
  String get pause => 'Pause';

  @override
  String get play => 'Play';

  @override
  String get exitFullscreen => 'Exit fullscreen';

  @override
  String get fullscreen => 'Fullscreen';

  @override
  String get slowMotion => 'Slow motion';

  @override
  String get videoError =>
      'Could not load the video. Check your connection and try again.';

  @override
  String get videoMissing => 'No video for this word';

  @override
  String get variantMain => 'Main';

  @override
  String get variantNorth => 'Northern';

  @override
  String get variantCentral => 'Central';

  @override
  String get variantSouth => 'Southern';

  @override
  String get onboardingSkip => 'Skip';

  @override
  String get onboardingNext => 'Continue';

  @override
  String get onboardingStart => 'Get started';

  @override
  String get languageTitle => 'Choose your language';

  @override
  String get languageSubtitle => 'You can change this any time in Settings.';

  @override
  String get regionStepTitle => 'Choose your sign region';

  @override
  String get regionStepSubtitle =>
      'Videos show this region\'s signs first. You can change this in Settings.';

  @override
  String get introWelcomeTitle => 'Welcome to VSL Dictionary';

  @override
  String get introWelcomeBody =>
      'The Vietnamese Sign Language dictionary — look up over 4300 signs, grouped by region (North / Central / South).';

  @override
  String get introOfflineTitle => 'Fully offline';

  @override
  String get introOfflineBody =>
      'Open Settings → “Download the whole dictionary” (~513 MB) to save every video. Then turn off “Check for updates on launch” — the app needs no network after that.';

  @override
  String get introOfflineBodyFull =>
      'Every video is already in the app — no download and no network needed.';

  @override
  String get introWebTitle => 'Videos play online';

  @override
  String get introWebBody =>
      'The web version streams its videos, so it needs a network connection. To use the dictionary offline, install the Android or iOS app.';

  @override
  String get introSourceTitle => 'Data source';

  @override
  String get introSourceBody =>
      'Data from the “NgonTay” project — a digitisation of the Vietnamese Sign Language Dictionary (qipedc.moet.gov.vn, Vietnam Sign Language Centre / Ministry of Education and Training). This is a personal-use app, not the original work. Happy learning!';

  @override
  String get notifChannelName => 'Video downloads';

  @override
  String get notifRunningTitle => 'Downloading videos';

  @override
  String get notifCompleteTitle => 'Download complete';

  @override
  String notifCompleteBody(int count) {
    return '$count videos downloaded';
  }

  @override
  String get notifErrorTitle => 'Some videos failed to download';

  @override
  String notifErrorBody(int failed, int total) {
    return '$failed of $total videos failed';
  }

  @override
  String appVersion(String version, String build) {
    return 'Version $version ($build)';
  }

  @override
  String get backgroundStallHint =>
      'Downloads seem to stop while the app is in the background. If you use a firewall/VPN app (like Rethink DNS), allow this app to use the network in the background.';
}
