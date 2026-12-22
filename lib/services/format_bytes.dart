/// "85 KB", "120 MB" or "1.2 GB" (whole KB and MB; at least 1 KB unless 0).
String formatBytes(int bytes) {
  if (bytes <= 0) return '0 KB';
  final kb = (bytes / 1024).round();
  if (kb < 1024) return '${kb < 1 ? 1 : kb} KB';
  final mb = (bytes / 1048576).round();
  if (mb < 1024) return '$mb MB';
  return '${(bytes / 1073741824).toStringAsFixed(1)} GB';
}
