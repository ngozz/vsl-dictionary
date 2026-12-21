import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../config.dart';
import 'download_service.dart';

/// Checks the CDN media manifest for changed/removed content.
///
/// Knowledge is automatic (startup), changes are applied explicitly: nothing
/// is ever downloaded, replaced or deleted without a user action. Detection
/// compares the manifest against the local sidecar basics (sha256 when both
/// sides know it, size otherwise) — cheap; hashing files is reserved for
/// verifying fresh downloads (see DownloadService).
///
/// Every fetched manifest is handed to [DownloadService], which persists it
/// (with its ETag) and verifies downloads of changed files against it. The
/// next check sends `If-None-Match`; a 304 reuses the persisted copy instead
/// of downloading the ~450 KB manifest again.
class UpdateService extends ChangeNotifier {
  final DownloadService _downloads;
  Manifest? _remote;
  String? lastError;
  bool checking = false;
  bool dismissedThisSession = false;
  Future<bool>? _inFlight;

  UpdateService(this._downloads);

  /// Fetches the CDN manifest. Returns true if the manifest content changed
  /// relative to the last successful check. Silent failure (offline etc.):
  /// check `lastError`.
  ///
  /// Concurrent callers share one request instead of silently getting false.
  Future<bool> check() {
    if (!CdnConfig.useCdn) return Future.value(false);
    return _inFlight ??=
        _runCheck().whenComplete(() => _inFlight = null);
  }

  Future<bool> _runCheck() async {
    checking = true;
    lastError = null;
    notifyListeners();
    try {
      // The persisted manifest (and so its ETag) is known once the download
      // service has initialised; the merged catalog lives there too.
      await _downloads.initialize();
      final etag = await _downloads.persistedManifestEtag();
      var res = await _fetchManifest(etag);
      if (res.body == null) {
        // 304: the persisted copy is current.
        if (_remote != null) return false; // already loaded this session
        final raw = await _downloads.readPersistedManifest();
        if (raw != null) {
          try {
            final manifest = await compute(_parseManifest, raw);
            _remote = manifest;
            _downloads.useRemoteEntries(manifest.byName);
            return true; // first check this session
          } catch (e) {
            debugPrint('[UPDATE] persisted manifest unusable: $e');
          }
        }
        // Gone or unreadable since the ETag was read: fetch in full.
        res = await _fetchManifest(null);
      }
      final body = res.body!;
      final manifest = await compute(_parseManifest, body);
      final changed = _remote == null || _remote!.version != manifest.version;
      _remote = manifest;
      await _downloads.applyRemoteManifest(body, manifest.byName,
          etag: res.etag);
      return changed;
    } catch (e) {
      lastError = e.toString();
      return false;
    } finally {
      checking = false;
      notifyListeners();
    }
  }

  /// GETs the manifest. With [etag] the request is conditional: a 304
  /// answer comes back with a null body.
  Future<({String? body, String? etag})> _fetchManifest(String? etag) async {
    final client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client
          .getUrl(Uri.parse('${CdnConfig.baseUrl}/json/videos.json'))
          .timeout(const Duration(seconds: 30));
      if (etag != null) req.headers.set(HttpHeaders.ifNoneMatchHeader, etag);
      final res = await req.close().timeout(const Duration(seconds: 60));
      if (etag != null && res.statusCode == HttpStatus.notModified) {
        await res.drain<void>();
        return (body: null, etag: etag);
      }
      if (res.statusCode != 200) {
        throw HttpException('manifest HTTP ${res.statusCode}');
      }
      var body = await utf8.decoder.bind(res).join();
      if (body.startsWith('\ufeff')) body = body.substring(1); // PS5 BOM guard
      return (body: body, etag: res.headers.value(HttpHeaders.etagHeader));
    } finally {
      client.close();
    }
  }

  /// Videos whose CDN copy differs from the locally downloaded one
  /// (re-encodes etc.). Only downloaded files can become stale. sha256 decides
  /// when both sides have one; otherwise the size does.
  List<VideoEntry> changedEntriesFor(DownloadService dl) {
    final remote = _remote;
    if (remote == null) return const [];
    final out = <VideoEntry>[];
    for (final name in dl.downloadedNames) {
      final r = remote.byName[name];
      final local = dl.downloadedEntry(name);
      if (r == null || local == null) continue;
      if (isStale(r, local)) out.add(r);
    }
    return out;
  }

  /// Whether a downloaded copy ([local]) differs from the CDN's ([remote]):
  /// sha256 decides when both sides know it, the size otherwise.
  static bool isStale(VideoEntry remote, VideoEntry local) =>
      remote.sha256.isNotEmpty && local.sha256.isNotEmpty
          ? remote.sha256 != local.sha256
          : remote.size != local.size;
}

/// Top-level so [compute] can decode the manifest off the UI isolate.
Manifest _parseManifest(String body) =>
    Manifest.fromJson(jsonDecode(body) as Map<String, dynamic>);

/// Parses the CDN manifest (flat video list, same layout as the bundled
/// data/json/videos.json).
class Manifest {
  final String version;
  final Map<String, VideoEntry> byName;

  const Manifest(this.version, this.byName);

  static Manifest fromJson(Map<String, dynamic> j) => Manifest(
      (j['version'] as String?) ?? '', VideoEntry.mapFromManifest(j));
}
