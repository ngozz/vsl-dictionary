import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:background_downloader/background_downloader.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config.dart';
import 'batch_progress.dart';

/// How the player plays a given video file.
enum MediaSource { asset, localFile, network }

/// One video file as described by the manifest (data/json/videos.json).
@immutable
class VideoEntry {
  final String name; // file name without extension
  final int size;
  final String sha256;

  const VideoEntry({
    required this.name,
    required this.size,
    required this.sha256,
  });

  bool get sizeKnown => size > 0;

  factory VideoEntry.fromJson(Map<String, dynamic> j) => VideoEntry(
        name: j['n'] as String,
        size: (j['size'] as num).toInt(),
        sha256: (j['sha256'] as String?) ?? '',
      );

  /// name → entry for a manifest map (`{"videos": [...]}`); nameless entries
  /// are dropped.
  static Map<String, VideoEntry> mapFromManifest(Map<String, dynamic> map) {
    final videos = (map['videos'] as List?) ?? const [];
    return {
      for (final j in videos.cast<Map<String, dynamic>>())
        if (((j['n'] as String?) ?? '').isNotEmpty)
          j['n'] as String: VideoEntry.fromJson(j),
    };
  }
}

/// Outcome of a finished batch (download-all or content update), reported
/// once through [DownloadService.batchEnded]. Cancelled batches report
/// nothing.
///
/// [BatchSummary.interrupted]: a "download all" of an earlier run was cut
/// short (the app was killed while videos still waited in its queue) and
/// [interruptedLeft] videos are still missing; it replaces the summary.
@immutable
class BatchSummary {
  final int total;
  final List<VideoEntry> failed;
  final int interruptedLeft;

  const BatchSummary(this.total, this.failed) : interruptedLeft = 0;

  const BatchSummary.interrupted(this.interruptedLeft)
      : total = 0,
        failed = const [];

  bool get interrupted => interruptedLeft > 0;

  int get succeeded => (total - failed.length).clamp(0, total);
}

/// Version and name → entry for a raw manifest JSON. Top-level so [compute]
/// can decode the ~450 KB catalog off the UI isolate.
(String, Map<String, VideoEntry>) _decodeManifest(String raw) {
  final map = jsonDecode(raw) as Map<String, dynamic>;
  return ((map['version'] as String?) ?? '', VideoEntry.mapFromManifest(map));
}

/// Whether a persisted CDN manifest is older than the bundled one, i.e. left
/// over from before an app update. Versions are ISO timestamps; one that
/// can't be read never counts as older.
@visibleForTesting
bool isOlderManifest(String persisted, String bundled) {
  final p = DateTime.tryParse(persisted);
  final b = DateTime.tryParse(bundled);
  return p != null && b != null && p.isBefore(b);
}

/// Whether a downloaded copy ([local]) is not the version [wanted]: sha256
/// decides when both sides know it, the size otherwise.
bool isStaleCopy(VideoEntry wanted, VideoEntry local) =>
    wanted.sha256.isNotEmpty && local.sha256.isNotEmpty
        ? wanted.sha256 != local.sha256
        : wanted.size != local.size;

/// Staged file name of a download attempt: `W.mp4#41` → `W~41.mp4`. One file
/// per attempt, so a late write of a cancelled one never touches another's.
@visibleForTesting
String stagedFileName(String taskId) {
  final i = taskId.lastIndexOf('.mp4#');
  return '${taskId.substring(0, i)}~${taskId.substring(i + 5)}.mp4';
}

final _stagedPattern = RegExp(r'^(.+)~(\d+)\.mp4$');

/// (video name, task id) of a staged file, or null for any other name.
@visibleForTesting
(String, String)? parseStagedFileName(String fileName) {
  final m = _stagedPattern.firstMatch(fileName);
  return m == null ? null : (m[1]!, '${m[1]}.mp4#${m[2]}');
}

/// File name of a path, for either separator (tests run on Windows too).
String _fileNameOf(String path) => path.split(RegExp(r'[/\\]')).last;

/// SHA-256 of a file, hex. Top-level so [compute] can run it off the UI
/// isolate (on web, where there is no isolate, it runs inline).
Future<String> _sha256OfFile(String path) async =>
    (await crypto.sha256.bind(File(path).openRead()).single).toString();

/// Startup sweep over the videos directory, run off the UI isolate (a full
/// download is thousands of files). Returns name → verified entry and deletes
/// everything else:
///
///  1. a `<name>.meta` sidecar whose size equals the file length wins, so an
///     older downloaded copy stays playable until its update has arrived;
///     likewise a `<name>.meta.new`, left by a crash between the swap of an
///     update and that of its sidecar;
///  2. otherwise an exact size match against the merged catalog, then the
///     bundled one (heals copies completed while the app was closed, before
///     their sidecar was written) — the sidecar is (re)written;
///  3. anything else is broken or stray and is removed, as are orphaned
///     sidecars and unknown junk.
///
/// Only files of one listing are touched: a download of an older app version
/// may still land here meanwhile. The staging directory is left alone (see
/// [DownloadService]).
@visibleForTesting
Map<String, VideoEntry> sweepVideoDir(
    (String, Map<String, VideoEntry>, Map<String, VideoEntry>) args) {
  final (root, merged, bundled) = args;
  final promoted = <String, VideoEntry>{};
  final files = Directory(root).listSync().whereType<File>().toList();
  for (final f in files) {
    final p = _fileNameOf(f.path);
    if (!p.toLowerCase().endsWith('.mp4')) continue;
    final name = p.substring(0, p.length - 4);
    try {
      if (!merged.containsKey(name) && !bundled.containsKey(name)) {
        f.deleteSync(); // stray/junk file
        continue;
      }
      final length = f.lengthSync();
      final meta = File('$root/$name.meta');
      final own = _readSidecar(meta, name);
      if (own != null && own.size == length) {
        promoted[name] = own;
        continue;
      }
      VideoEntry? match;
      for (final e in [
        _readSidecar(File('${meta.path}.new'), name),
        merged[name],
        bundled[name],
      ]) {
        if (e != null && e.sizeKnown && e.size == length) {
          match = e;
          break;
        }
      }
      if (match == null) {
        f.deleteSync();
        continue;
      }
      promoted[name] = match;
      meta.writeAsStringSync(_sidecarJson(match));
    } catch (e) {
      debugPrint('[DOWNLOAD] sweep $name: $e');
    }
  }
  // Anything still without a valid sidecar is broken: clean it up.
  for (final f in files) {
    final p = _fileNameOf(f.path);
    final lower = p.toLowerCase();
    try {
      if (!f.existsSync()) continue; // removed above
      if (lower.endsWith('.mp4')) {
        if (!promoted.containsKey(p.substring(0, p.length - 4))) {
          f.deleteSync();
        }
      } else if (lower.endsWith('.meta')) {
        if (!promoted.containsKey(p.substring(0, p.length - 5))) {
          f.deleteSync(); // orphaned sidecar
        }
      } else {
        f.deleteSync(); // unknown junk
      }
    } catch (e) {
      debugPrint('[DOWNLOAD] sweep $p: $e');
    }
  }
  return promoted;
}

String _sidecarJson(VideoEntry e) =>
    jsonEncode({'name': e.name, 'size': e.size, 'sha256': e.sha256});

/// The entry a sidecar records, or null when it is missing or unreadable.
VideoEntry? _readSidecar(File file, String name) {
  if (!file.existsSync()) return null;
  try {
    final j = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    return VideoEntry(
        name: name,
        size: (j['size'] as num).toInt(),
        sha256: (j['sha256'] as String?) ?? '');
  } catch (_) {
    return null;
  }
}

/// The entry [file] really is, or null when it is not [expected]. Throws when
/// the file is missing.
@visibleForTesting
Future<VideoEntry?> verifyVideo(File file, VideoEntry expected) async {
  final size = await file.length();
  if (expected.sizeKnown && size != expected.size) return null;
  if (expected.sha256.isEmpty) {
    return VideoEntry(name: expected.name, size: size, sha256: '');
  }
  final sha = await compute(_sha256OfFile, file.path);
  return sha == expected.sha256
      ? VideoEntry(name: expected.name, size: size, sha256: sha)
      : null;
}

/// Makes the verified [file] the local copy of [e] in [root], replacing an
/// older one, and writes its sidecar. False (nothing changed) unless [wanted]
/// still holds right before the swap. There is no await from there to
/// [swapped], so nobody sees a new file with an old entry.
///
/// The new sidecar is on disk (`.meta.new`) before the swap, so a crash right
/// after it is healed by [sweepVideoDir].
@visibleForTesting
Future<bool> swapInVideo(String root, File file, VideoEntry e,
    {required bool Function() wanted, required void Function() swapped}) async {
  final meta = '$root/${e.name}.meta';
  final next = File('$meta.new');
  final json = _sidecarJson(e);
  try {
    await next.writeAsString(json, flush: true);
  } catch (err) {
    debugPrint('[DOWNLOAD] sidecar ${e.name}: $err');
  }
  if (!wanted()) {
    _deleteQuietly(next);
    return false;
  }
  final target = '$root/${e.name}.mp4';
  if (file.path != target) file.renameSync(target);
  swapped();
  try {
    next.renameSync(meta);
  } catch (_) {
    try {
      File(meta).writeAsStringSync(json);
    } catch (err) {
      debugPrint('[DOWNLOAD] sidecar ${e.name}: $err');
    }
  }
  return true;
}

void _deleteQuietly(File file) {
  try {
    if (file.existsSync()) file.deleteSync();
  } catch (e) {
    debugPrint('[DOWNLOAD] delete ${file.path}: $e');
  }
}

/// The batch total after an enqueue into the batch group.
///
/// [current] is the running batch's total (0 when idle), [outstanding] the
/// batch files in flight or queued right after the enqueue, [added] how many
/// of those this enqueue added. A fresh batch counts what is outstanding; a
/// running one grows by exactly [added] (its finished files stay counted),
/// never below what is outstanding.
@visibleForTesting
int nextBatchTotal(int current,
    {required int outstanding, required int added}) {
  if (current <= 0) return outstanding;
  final grown = current + added;
  return grown > outstanding ? grown : outstanding;
}

/// Whether a batch seems to have stalled while the app was in the
/// background: it is still [running] (not canceling) and is the batch that
/// ran at the pause ([sameBatch]: not a new one started after it ended), the
/// app was away for at least [minAway], nothing moved meanwhile (not one more
/// file finished, not one more byte fetched: a slow network still moves
/// bytes), and the device is [online]. The usual cause is a firewall/VPN app
/// that blocks background network access (Android); the app then shows a
/// hint.
@visibleForTesting
bool backgroundStallSuspected({
  required bool running,
  required bool sameBatch,
  required Duration away,
  required int finishedBefore,
  required int finishedAfter,
  required int bytesBefore,
  required int bytesAfter,
  required bool online,
  Duration minAway = const Duration(seconds: 45),
}) =>
    running &&
    sameBatch &&
    online &&
    away >= minAway &&
    finishedAfter <= finishedBefore &&
    bytesAfter <= bytesBefore;

/// Which download attempt is current for each video.
///
/// Every attempt gets its own task id (`<name>.mp4#<seq>`) and staged file
/// (see [stagedFileName]). A cancelled task keeps sending acks for a while, so
/// with one id per name a late `canceled` from a cancelled attempt would end
/// a quick re-download of the same file. Updates for anything but the current
/// attempt of a name are stale and must be ignored.
///
/// Pure bookkeeping (no plugin calls), so it is unit-testable.
@visibleForTesting
class DownloadAttempts {
  /// [seed] starts the attempt counter; it defaults to the clock, so ids also
  /// stay unique across runs (tasks adopted from a previous run keep theirs).
  DownloadAttempts([int? seed])
      : _seq = seed ?? DateTime.now().microsecondsSinceEpoch;

  int _seq;

  /// taskId → video name for every attempt this run created or adopted.
  /// Kept after an attempt ends, so its late acks are still recognised as
  /// stale instead of being adopted as a leftover from a previous run.
  final Map<String, String> _names = {};

  /// video name → taskId of its current attempt.
  final Map<String, String> _current = {};

  /// A fresh task id for an attempt at [name] (not tracked yet).
  String nextId(String name) => '$name.mp4#${_seq++}';

  /// The current attempt's task id for [name], if it has one.
  String? currentOf(String name) => _current[name];

  bool isCurrent(String name, String taskId) => _current[name] == taskId;

  /// Whether this run created, adopted or retired [taskId].
  bool knows(String taskId) => _names.containsKey(taskId);

  /// The video an attempt this run knows belongs to.
  String? nameOf(String taskId) => _names[taskId];

  /// Makes [taskId] the current attempt for [name]. Returns the id of the
  /// attempt it replaces, if any (that one will not be verified any more).
  String? track(String taskId, String name) {
    final previous = _current[name];
    _names[taskId] = name;
    _current[name] = taskId;
    return previous == taskId ? null : previous;
  }

  /// Whether [taskId] is the current attempt for [name]. A task this run
  /// does not know (one from a previous run, replayed by the plugin or still
  /// running natively) becomes the current one when [name] has none; an
  /// attempt that was cancelled or replaced never comes back.
  bool claim(String taskId, String name) {
    final current = _current[name];
    if (current == taskId) return true;
    if (current != null || _names.containsKey(taskId)) return false;
    track(taskId, name);
    return true;
  }

  /// Whether [claim] would adopt [taskId] as a leftover this run never saw
  /// (rather than confirm an attempt it already has).
  bool wouldAdopt(String taskId, String name) =>
      !_current.containsKey(name) && !_names.containsKey(taskId);

  /// Ends [name]'s current attempt: its later updates are stale. Returns its
  /// task id, if it had one.
  String? release(String name) => _current.remove(name);

  /// Marks [taskId] as stale, releasing it if it is [name]'s current attempt.
  void retire(String taskId, String name) {
    _names[taskId] = name;
    if (_current[name] == taskId) _current.remove(name);
  }
}

/// Downloads sign videos from the CDN and keeps verified local copies.
///
/// Every download lands in a staging directory, is verified there (size, then
/// sha256 when known) and only then swapped in as `<name>.mp4`, with a sidecar
/// `<name>.meta` that makes it "promoted". So a content update leaves the old
/// copy playable until the new one is complete, whatever happens to the
/// download. Startup sweeps remove anything that lacks a valid sidecar;
/// staged files no task owns any more go once the native tasks are adopted.
///
/// A word opened without a local copy is fetched directly (see
/// [ensureDownloaded]), not through the queue described below.
///
/// The catalog (flat, no lesson grouping) also powers `canStream`, so the
/// word-detail screen knows a video exists even when its asset is not
/// bundled — including on web, where the manifest ships inside the app.
/// The app itself is the download queue: at most [_maxConcurrent] tasks are
/// native (WorkManager / URLSession) at a time, refilled from an app-side
/// pending list. Every native registration and every cancel schedules a
/// notification worker, so keeping the registered set small is what keeps the
/// notification (and cancels) quiet — concurrency alone is already bounded by
/// the plugin's native holding queue.
///
/// When the app is backgrounded the whole pending list is handed to the
/// native queue. Task updates do reach Dart while the process lives, but the
/// OS may freeze or kill a backgrounded process at any time, and then nothing
/// on the Dart side would refill a partial window; the native holding queue
/// drips the tasks at [_maxConcurrent] on its own, without Dart. The plugin
/// posts no notifications, so a large native queue no longer schedules
/// notification jobs per task.
class DownloadService extends ChangeNotifier with WidgetsBindingObserver {
  static const _dirName = 'videos';
  static const _stagingDir = '$_dirName/.staging'; // inside: same volume
  static const _taskGroup = 'vsl_downloads';

  /// Single-word tasks of app versions before the direct fetch: only ever
  /// adopted or cancelled.
  static const _playGroup = 'vsl_play';
  static const _maxConcurrent = 10;

  /// The longest a single-word fetch may take (see [ensureDownloaded]).
  static const _fetchTimeout = Duration(seconds: 20);

  /// Visual minimum for the "Đang huỷ…" state, so a fast cancel still reads
  /// as feedback instead of a flicker.
  static const _cancelVisualMin = Duration(milliseconds: 550);

  DownloadService._();
  static DownloadService? _instance;
  factory DownloadService() => _instance ??= DownloadService._();

  final FileDownloader _dl = FileDownloader();

  /// taskId → expected manifest entry for tasks currently in flight.
  final Map<String, VideoEntry> _expect = {};

  /// The current attempt (task id) of each video; see [DownloadAttempts].
  final DownloadAttempts _attempts = DownloadAttempts();

  /// video name → verified local entry (only validated copies live here).
  final Map<String, VideoEntry> _downloaded = {};

  final Map<String, TaskStatus> _status = {}; // name → TaskStatus
  final Map<String, String> _taskGroups = {}; // name → task group

  /// App-side batch queue: name → entry, in insertion order.
  final LinkedHashMap<String, VideoEntry> _pending = LinkedHashMap();

  /// Single-word fetches in flight, shared by concurrent callers.
  final Map<String, Future<bool>> _fetching = {};
  final Set<String> _canceled = <String>{}; // names the user just cancelled

  /// name → task id of the completed attempt whose file [_finish] is still
  /// checking: busy until promoted (or dropped), so nothing downloads it
  /// again meanwhile.
  final Map<String, String> _verifying = {};

  /// Done once the plugin has started (or could not). An enqueue before that
  /// would leave no database record, so nothing could reschedule it.
  final Completer<void> _started = Completer<void>();
  late Future<void> _enqueueChain = _started.future; // serialises enqueues

  /// The plugin's re-enqueue of tasks a killed process lost (see
  /// [_rescheduleKilledTasks]); done once all of them are registered.
  Future<void> _rescheduling = Future<void>.value();

  /// False until every task the reschedule brought back has been adopted:
  /// before that, an adopted batch that settles is not the whole rest of an
  /// earlier download-all, so the interrupted check waits.
  bool _adopted = false;

  /// Groups a full cancel (or delete-all) emptied before [_adopted]: what
  /// the reschedule brings back of them belonged to what was cancelled. It
  /// is neither claimed (see [_claim]) nor adopted, and the sweeps stop it.
  final Set<String> _droppedLeftoverGroups = <String>{};

  bool _canceling = false;

  /// Bumped whenever a batch ends: it settles, or is cancelled or deleted.
  int _batchGeneration = 0;
  int _batchTotal = 0; // baked total of the current batch (notification/UI)
  int _batchBytes = 0; // baked byte total of the current batch (notification)
  int _deleteDone = 0;
  int _deleteTotal = 0;
  bool _deleting = false; // deleteAll running (set before its first await)
  int _deleteGeneration = 0; // bumped by deleteAll: older fetches are dropped

  /// Failures of the running batch (name → entry, for a retry), and whether
  /// a batch is open and should report through [batchEnded] when it ends.
  final Map<String, VideoEntry> _batchFailed = {};
  bool _batchOpen = false;

  /// Batch videos already downloaded a second time after a failed check.
  final Set<String> _mismatchRetried = <String>{};

  /// Ids of ended tasks whose plugin database record can go.
  final Set<String> _settledRecords = <String>{};
  Timer? _recordCleanup;
  final StreamController<BatchSummary> _batchEnded =
      StreamController<BatchSummary>.broadcast();

  /// Merged catalog: the bundled manifest overlaid by the last CDN manifest
  /// fetched by UpdateService (persisted as [_remoteFile]). Expected sizes /
  /// sha256 for downloads and verification come from here.
  final Map<String, VideoEntry> _catalogByName = {};
  final Map<String, VideoEntry> _bundledByName = {};
  final Map<String, VideoEntry> _remoteByName = {};

  /// Set while a user-started "download all" runs. The app-side queue lives
  /// in memory only: a killed process leaves just the native tasks (and
  /// those the plugin reschedules), so on the next launch this tells an
  /// interrupted download-all apart from a finished batch (see
  /// [_reportInterrupted]).
  static const _downloadAllKey = 'vsl.download_all_incomplete';
  bool _downloadAllMarked = false; // the persisted marker is set
  bool _downloadAllOwned = false; // ...by a download-all of this process
  Future<void> _markerWrite = Future<void>.value(); // serialises the writes

  /// Fetches the CDN manifest into the catalog (UpdateService.check, set by
  /// main). Used when a download does not match the catalog: the CDN may
  /// have newer media than this app knows of.
  Future<void> Function()? refreshManifest;
  static const _refreshWindow = Duration(minutes: 10);
  Future<void>? _refresh;
  DateTime? _refreshedAt;

  static const _remoteFile = 'remote_videos.json';
  static const _remoteEtagFile = 'remote_videos.etag'; // ETag of _remoteFile

  String _root = '';
  String _supportDir = '';
  Future<void>? _initializing;
  final Completer<void> _ready = Completer<void>();
  final DateTime _createdAt = DateTime.now();
  bool _active = false;
  bool _storageReady = false; // local copies can be read and written

  /// The batch's notification (Android) / Live Activity (iOS 26+).
  final BatchProgress _batchProgress = BatchProgress.instance;

  /// Background-stall detection (Android): where the batch stood when the
  /// app was paused (finished files, done bytes, which batch, when), and the
  /// check pending after a resume.
  static const _stallSettle = Duration(seconds: 5);
  static final bool _stallHints = !kIsWeb && Platform.isAndroid;
  ({int finished, int bytes, int generation, DateTime at})? _pausedBatch;
  Timer? _stallCheck;
  final StreamController<void> _backgroundStall =
      StreamController<void>.broadcast();

  /// False in the full flavor, on web and on unsupported platforms.
  bool get active => _active;
  int get downloadedCount => _downloaded.length;
  int get downloadedBytes => _downloaded.values.fold(0, (a, e) => a + e.size);
  Set<String> get downloadedNames => _downloaded.keys.toSet();
  int get catalogCount => _catalogByName.length;

  /// True once the user confirmed a download on mobile data this session;
  /// the warning is skipped for the rest of the session and resets on app
  /// start (plain field).
  bool mobileDataConfirmedThisSession = false;

  bool isBusy(String name) {
    if (_verifying.containsKey(name)) return true;
    final s = _status[name];
    return s != null && _isBusy(s);
  }

  /// One event per batch that ran to its end (not for cancelled ones).
  Stream<BatchSummary> get batchEnded => _batchEnded.stream;

  /// Android only: after a resume, the running batch made no progress while
  /// the app was in the background although the device is online (see
  /// [backgroundStallSuspected]). Home shows a firewall/VPN hint.
  Stream<void> get backgroundStall => _backgroundStall.stream;

  VideoEntry? downloadedEntry(String name) => _downloaded[name];

  /// Expected entry (merged catalog) for a video name, or null if unknown.
  VideoEntry? catalogEntry(String name) => _catalogByName[_baseName(name)];

  /// Whether the app knows this video exists at all (bundled asset handled
  /// separately by MediaService). Backs variant lists in the lite flavor and
  /// on web, where the asset manifest has no videos.
  bool canStream(String name) => _catalogByName.containsKey(name);

  File fileFor(String name) => File('$_root/${_baseName(name)}.mp4');

  String _metaPath(String name) => '$_root/${_baseName(name)}.meta';

  /// Strips a stray '.mp4' so callers can pass either form; every internal
  /// map (sidecars, downloads, catalog) is keyed by extension-less names.
  static String _baseName(String name) {
    if (name.toLowerCase().endsWith('.mp4')) {
      return name.substring(0, name.length - 4);
    }
    return name;
  }

  /// Whether a verified, size-matching local copy exists right now.
  bool hasPlayableLocal(String name) {
    final n = _baseName(name);
    final meta = _downloaded[n];
    if (meta == null) return false;
    try {
      final f = fileFor(n);
      return f.existsSync() && f.lengthSync() == meta.size;
    } catch (_) {
      return false;
    }
  }

  /// Whether [name] is downloading or waiting to.
  bool isQueued(String name) => isBusy(name) || _pending.containsKey(name);

  /// Makes sure [name] has a verified local copy, fetching it if needed.
  /// True when ready to play; false when that failed or took too long.
  ///
  /// A direct foreground request, not a queued task: it neither waits behind
  /// a running batch nor for the network to come back. Concurrent calls for
  /// one video share it. Works as soon as [ready] is done, with or without
  /// the plugin's queue.
  Future<bool> ensureDownloaded(String name) async {
    await ready;
    if (!_storageReady) return false;
    final n = _baseName(name);
    if (hasPlayableLocal(n)) return true;
    // A verified entry whose file is gone or broken.
    if (_downloaded.containsKey(n)) _discardLocal(n);
    // Block body: returning the removed future would wait for itself.
    return _fetching[n] ??= _fetch(n).whenComplete(() {
      _fetching.remove(n);
    });
  }

  Future<bool> _fetch(String name) async {
    final generation = _deleteGeneration;
    var expired = false;
    final file = File(
        '$_supportDir/$_stagingDir/${stagedFileName(_attempts.nextId(name))}');

    Future<bool> run() async {
      try {
        // Twice at most: once more when the first copy fails its check.
        for (var i = 0; i < 2 && !expired; i++) {
          final expected = _catalogByName[name];
          if (expected == null) return false;
          final res = await _dl.request(Request(url: _urlOf(name), retries: 1));
          if (expired) return false;
          if (res.statusCode != 200) {
            debugPrint('[DOWNLOAD] fetch $name: ${res.statusCode} '
                '${res.reasonPhrase}');
            return false;
          }
          await file.writeAsBytes(res.bodyBytes, flush: true);
          final verified = await _check(name, file, expected);
          if (verified == null) continue;
          return await _swapIn(file, verified,
              () => !expired && generation == _deleteGeneration);
        }
      } catch (e) {
        debugPrint('[DOWNLOAD] fetch $name: $e');
      } finally {
        _deleteQuietly(file);
      }
      return false;
    }

    final ok = await run().timeout(_fetchTimeout, onTimeout: () {
      expired = true;
      return false;
    });
    if (ok) _settleFetched(name);
    // The batch may have finished it meanwhile.
    return ok || hasPlayableLocal(name);
  }

  /// [name] was just fetched directly: a batch that also wanted it counts it
  /// as finished, and its native task (if any) is cancelled.
  void _settleFetched(String name) {
    _pending.remove(name);
    _batchFailed.remove(name);
    if (isBusy(name)) {
      // Released: whatever that attempt still reports is stale.
      final id = _attempts.release(name);
      if (id != null) {
        _expect.remove(id);
        // Once registered: a cancel of an unknown task does nothing.
        unawaited(_enqueueChain
            .then((_) => _dl.cancelTasksWithIds([id]))
            .then<void>((_) {}, onError: (Object e) {
          debugPrint('[DOWNLOAD] cancel $name: $e');
        }));
      }
    }
    _taskGroups.remove(name);
    _status[name] = TaskStatus.complete;
    _settleBatch();
    _refillQueue();
    notifyListeners();
  }

  /// Resolves how a video filename plays.
  ///
  /// Downloaded copies are trusted only together with a matching size (the
  /// play-time validity check); broken/missing copies fall back to streaming.
  /// Web always streams: the web build bundles no videos.
  MediaSource resolve(String rawName) {
    final name = _baseName(rawName);
    if (!kIsWeb && !CdnConfig.useCdn) return MediaSource.asset;
    final meta = _downloaded[name];
    if (meta != null) {
      try {
        final f = fileFor(name);
        if (f.existsSync() && f.lengthSync() == meta.size) {
          return MediaSource.localFile;
        }
      } catch (_) {}
      // Invalid copy (corrupt / missing) — falls through; the sweep
      // deletes it at next startup.
    }
    return MediaSource.network;
  }

  // ── Init ─────────────────────────────────────────────────────────────────

  /// Memoised: every caller (home, word screen, update check) awaits the one
  /// shared run, and a second call can never double-listen. Never throws.
  Future<void> initialize() => _initializing ??= _initialize();

  /// Done once the catalog and the local copies are known: all that playing
  /// a word needs. The plugin's start-up, which [initialize] also waits for,
  /// can take many seconds after a killed batch. Never fails.
  Future<void> get ready {
    unawaited(initialize());
    return _ready.future;
  }

  Future<void> _initialize() async {
    WidgetsBinding.instance.addObserver(this);
    try {
      _active = !kIsWeb &&
          CdnConfig.useCdn &&
          (Platform.isAndroid || Platform.isIOS);
      // The directory first: updates replayed by start() finish into it.
      if (_active) {
        final base = await getApplicationSupportDirectory();
        _supportDir = base.path;
        _root = '${base.path}/$_dirName';
        await Directory('$_supportDir/$_stagingDir').create(recursive: true);
      }
      // The catalog loads on every platform: it powers canStream/hasVideo
      // even on web and in the full flavor (cheap rootBundle read).
      await _loadCatalog();
      if (_active) {
        await _sweepAndLoad();
        _storageReady = true;
        _ready.complete();
        notifyListeners();
        await _loadDownloadAllMarker();
        // Every repaint of the banner also moves the system progress.
        addListener(_syncProgress);
        _batchProgress.onCancel = () => unawaited(cancelBatch());
        // The plugin wants the listener registered before start(): start()
        // replays what happened while the app was closed.
        _dl.updates.listen(_onUpdate, onError: (Object e) {
          debugPrint('[DOWNLOAD] update stream error: $e');
        });
        // Sign videos are tiny — run up to _maxConcurrent at once so the
        // whole catalog downloads quickly.
        await _dl.configure(
            globalConfig: (Config.holdingQueue, (_maxConcurrent, null, null)));
        // No plugin notifications: the batch progress is app-owned (see
        // BatchProgress) and single-word downloads stay silent. The plugin's
        // own reschedule would run on a timer, after the adoption below:
        // it runs here, before it (see _rescheduleKilledTasks).
        await _dl.start(doRescheduleKilledTasks: false);
        _started.complete();
        // Not autoCleanDatabase: its cap of 500 records also drops those of
        // waiting tasks, which the reschedule needs. Records go as their
        // tasks end (see _forgetRecord); this only bounds what is missed.
        _dl.database.cleanUp(
            maxRecordCount: 10000,
            maxAge: const Duration(days: 30),
            autoClean: false);
        final rescheduled = await _rescheduleKilledTasks();
        await _adoptNativeTasks();
        _adopted = rescheduled;
        if (rescheduled) unawaited(_clearStaging(_beforeThisRun));
        // Launched by the Cancel action of a notification the previous
        // process left behind. Always consumed: that also removes the
        // leftover notification. Only a batch still running natively (now
        // adopted, or still being rescheduled) has anything to cancel;
        // either way nothing is resumed.
        if (await _batchProgress.consumeLaunchCancel()) {
          if (_batchTotal > 0 || !rescheduled) {
            unawaited(cancelBatch());
          } else {
            _setDownloadAllMarker(false);
          }
        } else if (rescheduled) {
          _checkInterrupted();
        }
        // The reschedule outlasted the wait: the rest is adopted (and the
        // interrupted check made) once it is done.
        if (!rescheduled) unawaited(_rescheduling.then((_) => _adoptLate()));
      }
    } catch (e) {
      debugPrint('[DOWNLOAD] init failed: $e');
      _active = false;
    }
    // Web, full flavor, or a failure.
    if (!_ready.isCompleted) _ready.complete();
    if (!_started.isCompleted) _started.complete();
    notifyListeners();
  }

  /// Loads the bundled media manifest (sizes + sha256 for verification) and
  /// overlays the persisted CDN manifest, when there is one. One older than
  /// the bundled manifest (kept across an app update) is dropped, with its
  /// ETag: it would fail the check of every video changed since.
  Future<void> _loadCatalog() async {
    var bundledVersion = '';
    try {
      final raw = await rootBundle.loadString('data/json/videos.json');
      if (raw.startsWith('\ufeff')) throw const FormatException('BOM');
      final (version, entries) = await compute(_decodeManifest, raw);
      bundledVersion = version;
      _bundledByName
        ..clear()
        ..addAll(entries);
    } catch (e) {
      debugPrint('[DOWNLOAD] manifest unavailable: $e');
    }
    if (_supportDir.isNotEmpty) {
      try {
        final f = File('$_supportDir/$_remoteFile');
        if (f.existsSync()) {
          var raw = await f.readAsString();
          if (raw.startsWith('\ufeff')) raw = raw.substring(1);
          final (version, entries) = await compute(_decodeManifest, raw);
          if (isOlderManifest(version, bundledVersion)) {
            _deleteQuietly(File('$_supportDir/$_remoteEtagFile'));
            _deleteQuietly(f);
          } else {
            _remoteByName
              ..clear()
              ..addAll(entries);
          }
        }
      } catch (e) {
        debugPrint('[DOWNLOAD] persisted manifest unreadable: $e');
      }
    }
    _mergeCatalog();
  }

  /// Bundled entries overlaid by the CDN ones. Only names the app ships are
  /// overlaid: the word data (and so every video it can show) is bundled.
  void _mergeCatalog() {
    _catalogByName
      ..clear()
      ..addAll(_bundledByName);
    _remoteByName.forEach((name, e) {
      if (_catalogByName.containsKey(name)) _catalogByName[name] = e;
    });
  }

  /// Takes the CDN manifest UpdateService just fetched: persists the raw JSON
  /// and its [etag] (so verification and the startup sweep know changed
  /// files next launch, and the next check can ask for a 304) and folds the
  /// entries into the merged catalog.
  Future<void> applyRemoteManifest(String raw, Map<String, VideoEntry> byName,
      {String? etag}) async {
    useRemoteEntries(byName);
    if (_supportDir.isEmpty) return;
    final etagFile = File('$_supportDir/$_remoteEtagFile');
    try {
      // The ETag goes first and comes back last: a crash in between leaves
      // no ETag, never one that belongs to another manifest.
      if (etagFile.existsSync()) await etagFile.delete();
      final tmp = File('$_supportDir/$_remoteFile.tmp');
      await tmp.writeAsString(raw, flush: true);
      await tmp.rename('$_supportDir/$_remoteFile');
      if (etag != null && etag.isNotEmpty) {
        await etagFile.writeAsString(etag, flush: true);
      }
    } catch (e) {
      debugPrint('[DOWNLOAD] persist manifest: $e');
    }
  }

  /// Folds CDN manifest entries into the merged catalog without persisting
  /// them (a 304 answer: the persisted copy is already this manifest).
  void useRemoteEntries(Map<String, VideoEntry> byName) {
    _remoteByName
      ..clear()
      ..addAll(byName);
    _mergeCatalog();
    // In-flight downloads fetch the current CDN copy: verify against it.
    _expect.updateAll((taskId, e) => _catalogByName[e.name] ?? e);
  }

  /// ETag of the persisted CDN manifest, or null unless both the manifest
  /// and its ETag are on disk (the update check then fetches in full).
  Future<String?> persistedManifestEtag() async {
    if (_supportDir.isEmpty) return null;
    try {
      final etagFile = File('$_supportDir/$_remoteEtagFile');
      if (!File('$_supportDir/$_remoteFile').existsSync() ||
          !etagFile.existsSync()) {
        return null;
      }
      final etag = (await etagFile.readAsString()).trim();
      return etag.isEmpty ? null : etag;
    } catch (_) {
      return null;
    }
  }

  /// The persisted CDN manifest JSON (BOM stripped), or null when missing or
  /// unreadable.
  Future<String?> readPersistedManifest() async {
    if (_supportDir.isEmpty) return null;
    try {
      final f = File('$_supportDir/$_remoteFile');
      if (!f.existsSync()) return null;
      final raw = await f.readAsString();
      return raw.startsWith('\ufeff') ? raw.substring(1) : raw;
    } catch (_) {
      return null;
    }
  }

  /// Loads sidecar-verified downloads; removes incomplete/corrupt leftovers.
  /// See [sweepVideoDir] for the rules; it runs off the UI isolate.
  Future<void> _sweepAndLoad() async {
    try {
      final promoted = await compute(sweepVideoDir, (
        _root,
        Map<String, VideoEntry>.of(_catalogByName),
        Map<String, VideoEntry>.of(_bundledByName),
      ));
      _downloaded.addAll(promoted);
    } catch (e) {
      debugPrint('[DOWNLOAD] sweep: $e');
    }
  }

  /// How long start-up waits for [_rescheduleKilledTasks] before it goes on
  /// without it (the screens wait for start-up).
  static const _rescheduleWait = Duration(seconds: 10);

  /// Re-enqueues the tasks the plugin's database still records as queued or
  /// running but the native side no longer has: its holding queue lives in
  /// memory only, so a killed process loses a whole background flush.
  ///
  /// Runs before the adoption, so the rescheduled tasks are native by then:
  /// adopted into the batch (banner, notification, cancel) and counted as
  /// busy before the interrupted check. Never throws; false when it is still
  /// running after [_rescheduleWait] (its rest is adopted by [_adoptLate]).
  Future<bool> _rescheduleKilledTasks() async {
    final done = _dl.rescheduleKilledTasks().then<void>((r) {
      final (ok, failed) = r;
      if (ok.isNotEmpty || failed.isNotEmpty) {
        debugPrint('[DOWNLOAD] rescheduled ${ok.length} killed tasks '
            '(${failed.length} failed)');
      }
    }, onError: (Object e) {
      debugPrint('[DOWNLOAD] reschedule: $e');
    });
    _rescheduling = done;
    var settled = true;
    await done.timeout(_rescheduleWait, onTimeout: () {
      settled = false;
    });
    return settled;
  }

  /// The reschedule outlasted start-up and is done now: adopts what it
  /// re-enqueued since, stops duplicates of attempts made meanwhile, and
  /// makes the interrupted check start-up deferred.
  Future<void> _adoptLate() async {
    await _adoptNativeTasks();
    for (final group in const [_taskGroup, _playGroup]) {
      await _cancelUntracked(group)
          .timeout(const Duration(seconds: 10))
          .catchError((Object err) {
        debugPrint('[DOWNLOAD] late sweep $group: $err');
      });
    }
    _adopted = true;
    unawaited(_clearStaging(_beforeThisRun));
    _checkInterrupted();
    notifyListeners();
  }

  /// An interrupted download-all of an earlier run with nothing of it left
  /// running: say so now (one still running reports when it settles).
  void _checkInterrupted() {
    if (_downloadAllMarked && !_downloadAllOwned && !_batchOpen) {
      _reportInterrupted();
    }
  }

  /// Re-attaches tasks that survived from the previous app run (native
  /// queue, background URLSession, or rescheduled), so the banner counts
  /// them and cancel / delete-all can stop them. Each gets its expected
  /// size/sha256 from the merged catalog.
  Future<void> _adoptNativeTasks() async {
    var added = 0;
    var addedBytes = 0;
    for (final group in const [_taskGroup, _playGroup]) {
      // Emptied by a cancel during a late reschedule: its leftovers (even
      // those an update claimed before the cancel) go to the sweep instead.
      if (_droppedLeftoverGroups.contains(group)) continue;
      try {
        for (final task in await _dl.allTasks(group: group)) {
          final name = _nameOf(task);
          final s = _status[name];
          if (s != null && !_isBusy(s)) continue; // finished meanwhile
          // Same rule as updates: a task a replayed update already made
          // current is completed here (it has no group yet); one whose name
          // has another attempt stays out.
          if (!_claim(task, name)) continue;
          _status[name] = s ?? TaskStatus.enqueued;
          final e = _catalogByName[name];
          if (group == _taskGroup && _taskGroups[name] != group) {
            added++;
            addedBytes += e?.size ?? 0;
          }
          _taskGroups[name] = group;
          if (e != null) _expect[task.taskId] = e;
        }
      } catch (e) {
        debugPrint('[DOWNLOAD] adopt $group: $e');
      }
    }
    // Like an enqueue: an idle batch takes what is outstanding, a running
    // one (a late adoption) grows by what joined it.
    final outstanding = busyBatchCount + pendingBatchCount;
    _batchTotal =
        nextBatchTotal(_batchTotal, outstanding: outstanding, added: added);
    final remaining = _remainingBatchBytes();
    final grown = _batchBytes > 0 ? _batchBytes + addedBytes : 0;
    _batchBytes = grown > remaining ? grown : remaining;
    // A batch from the previous run still reports when it ends.
    if (outstanding > 0) _batchOpen = true;
  }

  static String _urlOf(String name) => '${CdnConfig.baseUrl}/videos/$name.mp4';

  /// Where [task] puts its file: staged, or the final path for a task of an
  /// app version before the staging directory.
  File _fileOfTask(Task task) => _isStaged(task)
      ? File('$_supportDir/$_stagingDir/${task.filename}')
      : fileFor(_nameOf(task));

  static bool _isStaged(Task task) => task.directory == _stagingDir;

  /// [verifyVideo], and when that fails, once more against a newer catalog
  /// entry: the CDN may already serve a re-encoded video. Asks the CDN for
  /// its manifest if this run knows of no newer entry.
  Future<VideoEntry?> _check(
      String name, File file, VideoEntry expected) async {
    final verified = await verifyVideo(file, expected);
    if (verified != null) return verified;
    bool newer(VideoEntry? e) => e != null && isStaleCopy(e, expected);
    if (!newer(_catalogByName[name])) await _refreshCatalog();
    final now = _catalogByName[name];
    return newer(now) ? verifyVideo(file, now!) : null;
  }

  /// At most one manifest fetch per [_refreshWindow], shared by every failed
  /// check in it. Never fails.
  Future<void> _refreshCatalog() {
    final at = _refreshedAt;
    final running = _refresh;
    if (running != null &&
        at != null &&
        DateTime.now().difference(at) < _refreshWindow) {
      return running;
    }
    Future<void> run() async {
      try {
        await refreshManifest?.call();
      } catch (e) {
        debugPrint('[DOWNLOAD] manifest refresh: $e');
      }
    }

    _refreshedAt = DateTime.now();
    return _refresh =
        run().timeout(const Duration(seconds: 30), onTimeout: () {});
  }

  /// [swapInVideo] for this service's folder, keeping [_downloaded] in step.
  Future<bool> _swapIn(File file, VideoEntry e, bool Function() wanted) =>
      swapInVideo(_root, file, e,
          wanted: wanted, swapped: () => _downloaded[e.name] = e);

  /// Staged files older than this can't belong to a download that finished
  /// in this run (with a margin: a move keeps the time of the last write).
  DateTime get _beforeThisRun =>
      _createdAt.subtract(const Duration(minutes: 2));

  /// Deletes staged files last written before [before] that no current
  /// attempt owns. At start-up only after the adoption: until then a file
  /// may belong to a task this run does not know yet.
  Future<void> _clearStaging(DateTime before) async {
    try {
      final dir = Directory('$_supportDir/$_stagingDir');
      for (final f in (await dir.list().toList()).whereType<File>()) {
        final written = await f.lastModified();
        if (!written.isBefore(before)) continue;
        final staged = parseStagedFileName(_fileNameOf(f.path));
        if (staged != null &&
            isBusy(staged.$1) &&
            _attempts.isCurrent(staged.$1, staged.$2)) {
          continue;
        }
        _deleteQuietly(f);
      }
    } catch (e) {
      debugPrint('[DOWNLOAD] staging: $e');
    }
  }

  /// Removes the plugin's database record of an ended task, so its database
  /// only holds tasks a killed process may have to reschedule. Done a little
  /// later, in bulk: the plugin stores the final status after reporting it.
  /// (Should it come later still, a record with a final status stays behind,
  /// which nothing reschedules.)
  void _forgetRecord(String taskId) {
    _settledRecords.add(taskId);
    _recordCleanup ??= Timer(const Duration(seconds: 5), () async {
      try {
        while (_settledRecords.isNotEmpty) {
          final ids = _settledRecords.take(100).toList();
          _settledRecords.removeAll(ids);
          await _dl.database.deleteRecordsWithIds(ids);
        }
      } catch (e) {
        debugPrint('[DOWNLOAD] record cleanup: $e');
      } finally {
        _recordCleanup = null;
      }
    });
  }

  /// Drops a local copy: file, sidecar and the verified entry.
  void _discardLocal(String name) {
    _deleteQuietly(fileFor(name));
    _deleteQuietly(File(_metaPath(name)));
    _downloaded.remove(name);
  }

  Future<void> _loadDownloadAllMarker() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _downloadAllMarked = prefs.getBool(_downloadAllKey) ?? false;
    } catch (e) {
      debugPrint('[DOWNLOAD] marker read: $e');
    }
  }

  /// Sets (a download-all of this process starts) or clears the persisted
  /// download-all marker.
  void _setDownloadAllMarker(bool on) {
    _downloadAllOwned = on;
    if (_downloadAllMarked == on) return;
    _downloadAllMarked = on;
    _markerWrite = _markerWrite.then((_) async {
      try {
        final prefs = await SharedPreferences.getInstance();
        if (on) {
          await prefs.setBool(_downloadAllKey, true);
        } else {
          await prefs.remove(_downloadAllKey);
        }
      } catch (e) {
        debugPrint('[DOWNLOAD] marker write: $e');
      }
    });
  }

  /// A download-all of an earlier run is over as far as this run can tell
  /// (whatever it adopted has settled). If videos are still missing, offers
  /// a resume through [batchEnded] and returns true. The marker goes either
  /// way: the prompt is shown once, a resume sets it again.
  bool _reportInterrupted() {
    final left = remainingEntries().length;
    _setDownloadAllMarker(false);
    if (left == 0) return false;
    _batchEnded.add(BatchSummary.interrupted(left));
    return true;
  }

  // ── App-side queue ───────────────────────────────────────────────────────

  /// A fresh batch attempt for [e], registered as its current one (expected
  /// entry included: the catalog's, which may be newer than a queued [e]).
  /// Every attempt gets its own task id and staged file.
  DownloadTask _newTask(VideoEntry e) {
    final taskId = _attempts.nextId(e.name);
    final task = DownloadTask(
      taskId: taskId,
      group: _taskGroup,
      url: _urlOf(e.name),
      filename: stagedFileName(taskId),
      baseDirectory: BaseDirectory.applicationSupport,
      directory: _stagingDir,
      allowPause: true, // resumes across Android's 9-min Worker cycles
      retries: 2,
    );
    _track(task);
    _expect[taskId] = _catalogByName[e.name] ?? e;
    _taskGroups[e.name] = _taskGroup;
    _status[e.name] = TaskStatus.enqueued;
    // Late acks of a cancelled attempt can no longer touch this one: they
    // carry the old task id (see _onUpdate).
    _canceled.remove(e.name);
    return task;
  }

  /// Makes [task] the current attempt for its video. A replaced attempt
  /// will not be verified any more.
  void _track(Task task) {
    final previous = _attempts.track(task.taskId, _nameOf(task));
    if (previous != null) _expect.remove(previous);
  }

  /// Whether [task] is the current attempt for [name]; a task from a
  /// previous run becomes it when [name] has none (see
  /// [DownloadAttempts.claim]). Nothing is replaced, so no expectation goes.
  /// Not in a group a cancel emptied while the reschedule still ran (see
  /// [_droppedLeftoverGroups]): such a leftover lands only to be stopped.
  bool _claim(Task task, String name) {
    if (_droppedLeftoverGroups.contains(task.group) &&
        _attempts.wouldAdopt(task.taskId, name)) {
      return false;
    }
    return _attempts.claim(task.taskId, name);
  }

  /// Natively enqueues one task. An old copy stays until its replacement has
  /// been verified (see [_finish]).
  ///
  /// Enqueues are serialised: a cancel can then wait for the chain and know
  /// every announced task is registered natively (otherwise it would race the
  /// plugin and cancel an id it does not know yet).
  void _enqueueNow(VideoEntry e) {
    final task = _newTask(e);
    _enqueueChain = _enqueueChain.then<void>((_) async {
      var ok = false;
      try {
        ok = await _dl.enqueue(task);
      } catch (err) {
        debugPrint('[DOWNLOAD] enqueue failed: $err');
      }
      if (!ok) _onEnqueueFailed(e.name, task.taskId);
    });
  }

  /// The plugin refused (or threw on) a task: fail it so its slot frees up
  /// instead of staying "busy" forever, and let the queue move on.
  void _onEnqueueFailed(String name, String taskId) {
    // Cancelled or replaced meanwhile (handled there), or already reporting
    // (so it did register).
    if (!_attempts.isCurrent(name, taskId) ||
        _canceled.contains(name) ||
        _status[name] != TaskStatus.enqueued) {
      return;
    }
    debugPrint('[DOWNLOAD] not enqueued: $name');
    if (_taskGroups[name] == _taskGroup) _noteBatchFailure(name);
    _status[name] = TaskStatus.failed;
    _expect.remove(taskId);
    _taskGroups.remove(name);
    _settleBatch();
    _refillQueue();
    notifyListeners();
  }

  /// Tops the native queue back up to [_maxConcurrent] from [_pending]
  /// (the queue drains in order).
  void _refillQueue() {
    if (_pending.isEmpty) return;
    for (var busy = busyBatchCount;
        busy < _maxConcurrent && _pending.isNotEmpty;
        busy++) {
      _enqueueNow(_pending.remove(_pending.keys.first)!);
    }
  }

  /// Called when the app is backgrounded: hand the pending list to the native
  /// queue so downloads continue after the Dart isolate is suspended.
  ///
  /// Everything is flushed, on Android too. Task updates do reach Dart while
  /// the process lives, but a backgrounded process can be frozen or killed
  /// at any time, and then nothing would refill a partial window (downloads
  /// stalled until the app was reopened). The native holding queue keeps
  /// going without Dart, at [_maxConcurrent]. It lives in memory only: if the
  /// process dies, the plugin's database still records the tasks as queued,
  /// and [_rescheduleKilledTasks] re-enqueues them on the next start.
  void _flushPendingToNative() {
    if (_pending.isEmpty) return;
    final tasks = [for (final e in _pending.values) _newTask(e)];
    _pending.clear();
    _enqueueChain = _enqueueChain.then<void>((_) async {
      List<bool> ok;
      try {
        ok = await _dl.enqueueAll(tasks);
      } catch (err) {
        debugPrint('[DOWNLOAD] flush failed: $err');
        ok = const [];
      }
      for (var i = 0; i < tasks.length; i++) {
        if (i >= ok.length || !ok[i]) {
          _onEnqueueFailed(_nameOf(tasks[i]), tasks[i].taskId);
        }
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _flushPendingToNative();
      _notePause();
    } else if (state == AppLifecycleState.resumed) {
      // Slots freed while we were away: top the native queue back up and let
      // the banner re-settle (e.g. after a batch finished in the background).
      _refillQueue();
      _settleBatch();
      notifyListeners();
      _checkStallAfterResume();
    }
  }

  /// A batch is running and not being cancelled (or deleted).
  bool get _batchRunning => _batchTotal > 0 && !_canceling && !_deleting;

  /// Remembers where the running batch stood when the app was paused.
  void _notePause() {
    _stallCheck?.cancel();
    _stallCheck = null;
    if (!_stallHints || !_batchRunning) {
      _pausedBatch = null;
      return;
    }
    final s = _batchState();
    _pausedBatch = (
      finished: s.finished,
      // Per finished file: tasks report status only (no progress ticks),
      // and a sign video is small.
      bytes: s.doneBytes,
      generation: _batchGeneration,
      at: DateTime.now(),
    );
  }

  /// Once the updates held back while in the background had [_stallSettle]
  /// to arrive: reports through [backgroundStall] if the batch stalled.
  void _checkStallAfterResume() {
    final paused = _pausedBatch;
    _pausedBatch = null;
    if (paused == null) return;
    final away = DateTime.now().difference(paused.at);
    _stallCheck?.cancel();
    _stallCheck = Timer(_stallSettle, () async {
      _stallCheck = null;
      final running = _batchRunning;
      final now = running ? _batchState() : null;
      final stalled = backgroundStallSuspected(
        running: running,
        sameBatch: paused.generation == _batchGeneration,
        away: away,
        finishedBefore: paused.finished,
        finishedAfter: now?.finished ?? paused.finished,
        bytesBefore: paused.bytes,
        bytesAfter: now?.doneBytes ?? paused.bytes,
        online: await online(),
      );
      // Still in front (a pause during the connectivity check drops it).
      if (stalled &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        _backgroundStall.add(null);
      }
    });
  }

  // ── Events ───────────────────────────────────────────────────────────────

  void _onUpdate(TaskUpdate update) {
    // Progress ticks don't change anything the UI shows (the banner counts
    // statuses, not percentages), so they don't repaint the screen.
    if (update is! TaskStatusUpdate) return;
    final task = update.task;
    final name = _attempts.nameOf(task.taskId) ?? _nameOf(task);
    final complete = update.status == TaskStatus.complete;
    if (update.status.isFinalState) _forgetRecord(task.taskId);
    // An attempt this run already cancelled or replaced (its acks trickle in
    // late), or a leftover from a previous run while this run has an attempt
    // of its own for the file: neither may touch the current state. A task
    // from a previous run (replayed by start(), or rescheduled by the plugin)
    // becomes the current attempt for its video when there is none.
    // A cancelled task keeps emitting acks (and its notification worker keeps
    // running) for a while; none of that may move the in-app banner again.
    if (!_claim(task, name) || _canceled.contains(name)) {
      if (complete && _isStaged(task)) _deleteQuietly(_fileOfTask(task));
      return;
    }
    // Already being verified, or done (start() can report a completion both
    // from its database and from the native side): a repeated `complete`
    // must not look for the staged file again.
    if (_verifying[name] == task.taskId) return;
    if (complete && _status[name] == TaskStatus.complete) {
      if (_isStaged(task)) _deleteQuietly(_fileOfTask(task));
      return;
    }
    _status[name] = update.status;
    if (complete) {
      unawaited(_finish(name, task));
    } else {
      if (!_isBusy(update.status)) {
        _expect.remove(task.taskId); // terminal: no verification is coming
      }
      if (update.status == TaskStatus.canceled) {
        // Cancel is not a failure: no error notification.
        _taskGroups.remove(name);
        _settleBatch();
      } else if (isFailure(update.status)) {
        if (task.group == _taskGroup) _noteBatchFailure(name);
        _taskGroups.remove(name);
        _settleBatch();
      }
    }
    // Top the native queue back up as slots free up.
    _refillQueue();
    notifyListeners();
  }

  static bool _isBusy(TaskStatus s) =>
      s == TaskStatus.enqueued ||
      s == TaskStatus.running ||
      s == TaskStatus.waitingToRetry ||
      s == TaskStatus.paused;

  /// `true` for statuses meaning the task will not complete unaided.
  static bool isFailure(TaskStatus s) =>
      s == TaskStatus.failed ||
      s == TaskStatus.canceled ||
      s == TaskStatus.notFound;

  /// Verifies the staged file of a completed task and swaps it in as the
  /// local copy. Whatever goes wrong, only the staged file is dropped.
  Future<void> _finish(String name, Task task) async {
    // A cancel (or, rarely, another attempt adopted for the same file) can
    // land while this one is being verified.
    bool wanted() =>
        _attempts.isCurrent(name, task.taskId) &&
        !_canceled.contains(name) &&
        !_deleting;
    _verifying[name] = task.taskId; // before the first await: busy from here
    // Tasks adopted from a previous run (or replayed by start()) have no
    // registered expectation: the merged catalog still verifies them.
    final expected = _expect.remove(task.taskId) ??
        catalogEntry(name) ??
        VideoEntry(name: name, size: 0, sha256: '');
    final file = _fileOfTask(task);
    final staged = _isStaged(task);
    var ok = false;
    var mismatch = false;
    try {
      if (!staged && hasPlayableLocal(name)) {
        // A task of an older app version wrote (or once meant to write) the
        // copy itself, and the sweep or a later download vouches for it.
        ok = true;
      } else {
        final verified = await _check(name, file, expected);
        mismatch = verified == null;
        ok = verified != null && await _swapIn(file, verified, wanted);
      }
    } catch (e) {
      debugPrint('[DOWNLOAD] verify $name: $e');
    }
    if (staged) {
      _deleteQuietly(file); // already gone after the swap
    } else if (!ok && !hasPlayableLocal(name)) {
      _discardLocal(name);
    }
    if (_verifying[name] == task.taskId) _verifying.remove(name);
    final batch = task.group == _taskGroup;
    // Damaged on the way: one more download before it counts as failed.
    if (mismatch && batch && wanted() && _mismatchRetried.add(name)) {
      debugPrint('[DOWNLOAD] $name does not match the catalog, retrying');
      _enqueueNow(expected);
      notifyListeners();
      return;
    }
    // A cancel already settled the name, a newer attempt settles it itself.
    if (_attempts.isCurrent(name, task.taskId)) {
      if (!ok && !_canceled.contains(name)) {
        // Anything else must not stay "complete".
        _status[name] = TaskStatus.failed;
        if (batch) _noteBatchFailure(name);
      }
      _taskGroups.remove(name);
    }
    _settleBatch();
    // The slot counted as busy while verifying: top the queue back up.
    _refillQueue();
    notifyListeners();
  }

  static String _nameOf(Task task) {
    final n = task.filename;
    return parseStagedFileName(n)?.$1 ?? _baseName(n);
  }

  // ── Enqueueing ───────────────────────────────────────────────────────────

  /// Downloads [entries] as (part of) the batch, skipping busy/queued ones
  /// and downloaded ones; with [replace] (content updates) only those that
  /// already are the wanted version. A replaced copy stays playable until the
  /// new one is verified. Returns how many files were added: started now plus
  /// queued app-side. Downloads continue after app close (WorkManager on
  /// Android, background URLSession on iOS), shown by the app-owned
  /// notification (BatchProgress).
  ///
  /// [continued]: the user started this batch (download-all, update, retry)
  /// from the foreground, so on iOS 26+ the system may keep the app running
  /// with a Live Activity while it downloads (batches of 20+ videos only).
  ///
  /// [downloadAll]: this is the user's "download all"; it is remembered
  /// across a killed process until the batch settles (see
  /// [BatchSummary.interrupted]).
  int enqueueAll(List<VideoEntry> entries,
      {bool replace = false,
      bool continued = false,
      bool downloadAll = false}) {
    if (!_active || entries.isEmpty) return 0;
    _batchProgress.askPermission();
    final outstanding = busyBatchCount;
    final slots = (_maxConcurrent - outstanding).clamp(0, _maxConcurrent);
    var created = 0;
    var queued = 0;
    var addedBytes = 0;
    for (final e in entries) {
      if (isQueued(e.name)) continue;
      final local = _downloaded[e.name];
      if (local != null &&
          !(replace && isStaleCopy(_catalogByName[e.name] ?? e, local))) {
        continue;
      }
      if (created >= slots) {
        _pending[e.name] = e;
        _canceled.remove(e.name);
        queued++;
      } else {
        _enqueueNow(e);
        created++;
      }
      addedBytes += e.size;
    }
    final fresh = _batchTotal == 0;
    final added = created + queued;
    // The in-app banner uses (total − busy − pending). A fresh batch takes
    // what is outstanding now; a running one grows by exactly what was
    // added (its finished files stay counted, so 60/100 + 30 → 60/130).
    _batchTotal = nextBatchTotal(_batchTotal,
        outstanding: outstanding + created + pendingBatchCount, added: added);
    _canceling = false; // a fresh batch wins over a lingering cancel state
    if (added > 0) {
      _batchOpen = true;
      if (downloadAll) _setDownloadAllMarker(true);
      // Bytes follow the same rule: a growing batch adds what was added.
      final remaining = _remainingBatchBytes();
      final grown = fresh ? 0 : _batchBytes + addedBytes;
      _batchBytes = grown > remaining ? grown : remaining;
    }
    notifyListeners();
    if (continued && added > 0) _batchProgress.startContinued();
    return added;
  }

  /// Catalog entries not already downloaded, in flight or queued.
  List<VideoEntry> remainingEntries() {
    if (!_active) return const [];
    return [
      for (final e in _catalogByName.values)
        if (!_downloaded.containsKey(e.name) && !isQueued(e.name)) e,
    ];
  }

  /// Cancels the current batch: in-flight tasks are canceled, app-side
  /// pending entries are dropped; downloaded copies are kept.
  Future<void> cancelBatch() => _cancelGroups(const [_taskGroup]);

  /// Ends the batch and cancels everything in [groups] (the batch's is always
  /// one of them), for the cancel button and delete-all.
  ///
  /// 1. Empties the app-side queue and marks the names cancelled
  ///    synchronously, then repaints — with [visual] the banner switches to
  ///    "Đang huỷ…" immediately.
  /// 2. Only then waits for the enqueue chain and asks the plugin to cancel
  ///    the native ids, with a timeout so the banner can never stick.
  /// 3. Also cancels native tasks of [groups] the app does not track (e.g.
  ///    flushed in the background, then orphaned).
  /// 4. If the wait in 2 gave up (a large flush, or the reschedule of killed
  ///    tasks, still registering), does 2 and 3 again once that has landed:
  ///    see [_cancelLate].
  Future<void> _cancelGroups(List<String> groups, {bool visual = true}) async {
    final started = DateTime.now();
    final ids = <String>[];
    final targets = {
      ..._pending.keys,
      for (final e in _taskGroups.entries)
        if (groups.contains(e.value)) e.key,
    };
    _pending.clear();
    for (final n in targets) {
      // The attempt stops being current: its late acks are ignored (see
      // _onUpdate), and a re-download gets a fresh id.
      final id = _attempts.release(n);
      // Read before the status is overwritten below.
      if (isBusy(n) && id != null) ids.add(id);
      _canceled.add(n); // ignore the plugin's acks for this task
      _taskGroups.remove(n);
      _status[n] = TaskStatus.canceled;
      if (id != null) _expect.remove(id); // no verification once cancelled
    }
    // A cancel clears the total outright and reports no summary.
    _batchTotal = 0;
    _batchBytes = 0;
    _batchOpen = false;
    _batchFailed.clear();
    _mismatchRetried.clear();
    _batchGeneration++;
    _setDownloadAllMarker(false); // cancelled or deleted: nothing to resume
    // What the reschedule still brings back belonged to what was just
    // cancelled: it must not come back (see _claim, _adoptNativeTasks).
    if (!_adopted) _droppedLeftoverGroups.addAll(groups);
    _canceling = visual;
    notifyListeners();

    try {
      // Let announced enqueues register first, but never wait on a large
      // flush for long (nor fail on one): the banner must not stick.
      var registered = true;
      await _registrations
          .timeout(const Duration(seconds: 10), onTimeout: () {
        registered = false;
      }).catchError((Object err) {
        debugPrint('[DOWNLOAD] enqueue chain: $err');
      });
      if (!registered) {
        // Whatever of it registers after this pass would download unseen.
        unawaited(_registrations.then((_) => _cancelLate(ids, groups)));
      }
      if (ids.isNotEmpty) {
        await _dl
            .cancelTasksWithIds(ids)
            .timeout(const Duration(seconds: 10), onTimeout: () => false)
            .catchError((Object err) {
          debugPrint('[DOWNLOAD] cancel failed: $err');
          return false;
        });
      }
      for (final group in groups) {
        await _cancelUntracked(group)
            .timeout(const Duration(seconds: 10))
            .catchError((Object err) {
          debugPrint('[DOWNLOAD] cancel $group failed: $err');
        });
      }
      if (visual) {
        final elapsed = DateTime.now().difference(started);
        if (elapsed < _cancelVisualMin) {
          await Future<void>.delayed(_cancelVisualMin - elapsed);
        }
      }
    } finally {
      _canceling = false;
      _settleBatch();
      notifyListeners();
    }
  }

  /// Every native registration announced so far: the enqueue chain and the
  /// reschedule of killed tasks. Never fails.
  Future<void> get _registrations =>
      Future.wait([_enqueueChain, _rescheduling]).then<void>((_) {},
          onError: (Object err) {
        debugPrint('[DOWNLOAD] registrations: $err');
      });

  /// The second pass of a cancel whose wait for [_registrations] gave up,
  /// run once they have landed: cancels the released [ids] again (a cancel
  /// of a task not registered yet does nothing) and sweeps [groups] (see
  /// [_cancelUntracked]). A released id is never current again, and the
  /// sweep spares the current attempt of a tracked name, so a download
  /// started after the cancel survives.
  Future<void> _cancelLate(List<String> ids, List<String> groups) async {
    try {
      if (ids.isNotEmpty) await _dl.cancelTasksWithIds(ids);
      for (final group in groups) {
        await _cancelUntracked(group);
      }
    } catch (err) {
      debugPrint('[DOWNLOAD] late cancel: $err');
    }
    notifyListeners();
  }

  /// Cancels the native tasks of [group] the app no longer tracks: those of
  /// untracked names, and stale attempts (not current) of any name. The
  /// current attempt of a tracked name is left alone: it may belong to a
  /// batch started meanwhile.
  Future<void> _cancelUntracked(String group) async {
    final orphans = [
      for (final t in await _dl.allTasks(group: group))
        if (!_taskGroups.containsKey(_nameOf(t)) ||
            !_attempts.isCurrent(_nameOf(t), t.taskId))
          t,
    ];
    if (orphans.isEmpty) return;
    for (final t in orphans) {
      final name = _nameOf(t);
      final wasCurrent = _attempts.isCurrent(name, t.taskId);
      // Its acks are stale from now on, like any cancelled attempt's.
      _attempts.retire(t.taskId, name);
      _expect.remove(t.taskId);
      // An untracked name has no attempt of its own to protect (a stale
      // attempt of a tracked one must not silence the current one).
      if (_taskGroups.containsKey(name)) continue;
      _canceled.add(name);
      if (wasCurrent) {
        // Adopted from an update but never grouped: end it like a cancel,
        // so it does not stay busy (or "complete" while _finish drops it).
        final s = _status[name];
        if (s != null &&
            !isFailure(s) &&
            (_isBusy(s) || !_downloaded.containsKey(name))) {
          _status[name] = TaskStatus.canceled;
        }
      }
    }
    await _dl.cancelAll(tasks: orphans);
  }

  /// Clears the baked batch total once nothing is running or queued, and
  /// reports how the batch went (unless it was cancelled).
  void _settleBatch() {
    if (busyBatchCount != 0 || pendingBatchCount != 0) return;
    if (_batchOpen && _batchTotal > 0) {
      // The adopted rest of an earlier run's download-all: when videos are
      // still missing, a resume offer replaces the summary (which would
      // read as complete), and _syncProgress clears the notification.
      // Before the adoption is complete, the decision waits for it.
      final interrupted = _downloadAllMarked &&
          !_downloadAllOwned &&
          (!_adopted || _reportInterrupted());
      if (!interrupted) {
        final summary =
            BatchSummary(_batchTotal, _batchFailed.values.toList());
        _batchEnded.add(summary);
        // Before the repaint that follows: the summary replaces the
        // progress (a batch that ends without one is cleared by
        // _syncProgress).
        _batchProgress.finish(
            done: summary.succeeded, failed: summary.failed.length);
      }
    }
    // A download-all of this process ran to its end (failures included:
    // the summary offers their retry).
    if (_downloadAllOwned) _setDownloadAllMarker(false);
    if (_batchTotal > 0) _batchGeneration++;
    _batchOpen = false;
    _batchFailed.clear();
    _mismatchRetried.clear();
    _batchTotal = 0;
    _batchBytes = 0;
  }

  /// Mirrors the batch into its notification / Live Activity on every
  /// repaint (BatchProgress throttles; the state is read only when posted).
  void _syncProgress() {
    if (_canceling) {
      _batchProgress.canceling();
    } else if (_batchTotal > 0) {
      _batchProgress.update(_batchState);
    } else {
      _batchProgress.clear(); // cancelled or deleted: no summary
    }
  }

  /// The banner's numbers, plus bytes.
  BatchState _batchState() {
    final total = _batchTotal;
    final left = busyBatchCount + pendingBatchCount;
    final remaining = _remainingBatchBytes();
    final totalBytes = remaining > _batchBytes ? remaining : _batchBytes;
    return BatchState(
      finished: (total - left).clamp(0, total),
      total: total,
      doneBytes: totalBytes - remaining,
      totalBytes: totalBytes,
    );
  }

  /// Bytes of the batch videos still in flight or queued.
  int _remainingBatchBytes() {
    var bytes = 0;
    _taskGroups.forEach((n, g) {
      if (g == _taskGroup && isBusy(n)) bytes += _catalogByName[n]?.size ?? 0;
    });
    for (final e in _pending.values) {
      bytes += e.size;
    }
    return bytes;
  }

  /// Remembers a failed batch video so the summary can offer a retry.
  void _noteBatchFailure(String name) {
    if (!_batchOpen) return;
    _batchFailed[name] =
        _catalogByName[name] ?? VideoEntry(name: name, size: 0, sha256: '');
  }

  /// In-flight batch downloads (the notification group).
  int get busyBatchCount => _taskGroups.entries
      .where((e) => e.value == _taskGroup && isBusy(e.key))
      .length;

  /// Batch videos waiting in the app-side queue.
  int get pendingBatchCount => _pending.length;

  /// The baked total of the current batch (0 when idle).
  int get batchTotal => _batchTotal;

  /// True while a cancel is being settled (banner shows an indeterminate bar).
  bool get canceling => _canceling;

  /// Deletion progress for the in-app banner (0/0 when idle).
  int get deleteDone => _deleteDone;
  int get deleteTotal => _deleteTotal;

  /// Deletes every downloaded copy, canceling in-flight tasks first.
  /// Reports progress via [deleteDone]/[deleteTotal] for the in-app banner.
  Future<int> deleteAll() async {
    if (_deleting) return 0; // already deleting (double tap)
    _deleting = true;
    _deleteGeneration++;
    try {
      await _cancelGroups(const [_taskGroup, _playGroup], visual: false);
      await _clearStaging(DateTime.now());
      final names = _downloaded.keys.toList();
      if (names.isEmpty) return 0;
      _deleteTotal = names.length;
      _deleteDone = 0;
      notifyListeners();
      var removed = 0;
      for (final name in names) {
        if (_removeOne(name)) removed++;
        _deleteDone++;
        notifyListeners();
        // Yield so the banner can repaint between files.
        await Future<void>.delayed(Duration.zero);
      }
      return removed;
    } finally {
      _deleting = false;
      _deleteDone = 0;
      _deleteTotal = 0;
      notifyListeners();
    }
  }

  bool _removeOne(String name) {
    if (!_downloaded.containsKey(name)) return false;
    try {
      final f = fileFor(name);
      if (f.existsSync()) f.deleteSync();
      final m = File(_metaPath(name));
      if (m.existsSync()) m.deleteSync();
    } catch (e) {
      debugPrint('[DOWNLOAD] remove $name: $e');
      return false;
    }
    _downloaded.remove(name);
    return true;
  }

  // ── Network detection (Wi-Fi / mobile-data UX) ──────────────────────────

  Future<bool> onWifi() async {
    final r = await Connectivity().checkConnectivity();
    return r.contains(ConnectivityResult.wifi) ||
        r.contains(ConnectivityResult.ethernet);
  }

  /// Whether any network is connected (false if that can't be told).
  Future<bool> online() async {
    try {
      final r = await Connectivity().checkConnectivity();
      return r.any((c) => c != ConnectivityResult.none);
    } catch (e) {
      debugPrint('[DOWNLOAD] connectivity: $e');
      return false;
    }
  }
}
