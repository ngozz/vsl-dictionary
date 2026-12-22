import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import '../main.dart';
import '../services/download_service.dart';
import '../services/format_bytes.dart';

/// Shared confirmations for the download & update UX:
/// large-batch warning → Wi-Fi check → explicit mobile-data confirmation.
abstract final class DownloadDialogs {
  /// Wi-Fi fast-path; on mobile data shows the warning once per app session
  /// (the flag lives on [DownloadService] and resets on app start).
  static Future<bool> ensureNetworkOk(
      BuildContext context, DownloadService dl, int bytes) async {
    if (await dl.onWifi()) return true;
    if (dl.mobileDataConfirmedThisSession) return true;
    if (!context.mounted) return false;
    if (!(await confirmMobileData(context, bytes))) return false;
    dl.mobileDataConfirmedThisSession = true;
    return true;
  }

  /// "Xoá tất cả dữ liệu đã tải?" — the cleanup confirmation. Says so when
  /// it will also stop downloads that are still running.
  static Future<bool> confirmDeleteAll(
      BuildContext context, DownloadService dl) async {
    final l = context.l10n;
    final body =
        l.deleteBody(dl.downloadedCount, formatBytes(dl.downloadedBytes));
    final running = dl.busyBatchCount + dl.pendingBatchCount > 0;
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(l.deleteTitle),
            content: Text(
                running ? '$body\n\n${l.deleteCancelsDownloads}' : body),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(l.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(l.delete),
              ),
            ],
          ),
        ) ??
        false;
  }

  /// Asked before stopping a large batch ([remaining] videos still to go),
  /// so a stray tap on "Huỷ" cannot throw away a long download.
  static Future<bool> confirmCancelBatch(
      BuildContext context, int remaining) async {
    final l = context.l10n;
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(l.cancelBatchTitle),
            content: Text(l.cancelBatchBody(remaining)),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(l.keepDownloading),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(l.stopDownloading),
              ),
            ],
          ),
        ) ??
        false;
  }

  /// "Sẽ tải N video (~X MB)" — the big warning before download-all.
  static Future<bool> confirmBatch(
      BuildContext context, int fileCount, int bytes) async {
    final l = context.l10n;
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(l.batchTitle),
            content: Text(l.batchBody(fileCount, formatBytes(bytes))),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(l.later),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(l.download),
              ),
            ],
          ),
        ) ??
        false;
  }

  /// Second gate when no Wi-Fi is visible: keep bytes flowing consciously.
  static Future<bool> confirmMobileData(
      BuildContext context, int bytes) async {
    final l = context.l10n;
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(l.noWifiTitle),
            content: Text(l.noWifiBody(formatBytes(bytes))),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(l.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(l.continueLabel),
              ),
            ],
          ),
        ) ??
        false;
  }

  /// The dismissible startup prompt: changed-file counts, [Cập nhật] applies
  /// (after the mobile-data check).
  static Future<void> showUpdatePrompt(
      BuildContext context, int changedCount, int bytes) async {
    final l = context.l10n;
    final messenger = ScaffoldMessenger.of(context);
    final update = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        icon: const Icon(Icons.new_releases_outlined),
        title: Text(l.updateTitle),
        content: Text(
            l.updateBody(changedCount, formatBytes(bytes)),
            style: Theme.of(context).textTheme.bodyMedium),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l.later),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l.update),
          ),
        ],
      ),
    );
    if (update == null) return; // tapped outside: may be asked again
    App.updates.dismissedThisSession = true;
    if (!update || !context.mounted) return;
    if (!await ensureNetworkOk(context, App.downloads, bytes)) {
      messenger.showSnackBar(SnackBar(content: Text(l.nothingDownloaded)));
      return;
    }
    // replace: the stale copies count as downloaded, so they must not be
    // skipped. Each stays playable until its new version is verified.
    final n = App.downloads.enqueueAll(
        App.updates.changedEntriesFor(App.downloads),
        replace: true,
        continued: true);
    messenger.showSnackBar(SnackBar(content: Text(l.updateStarted(n))));
  }
}
