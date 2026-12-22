import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:vsl_dictionary/services/download_service.dart';

/// Staged downloads: verify, then swap in over the old copy. Plain dart:io
/// against a temp directory, no plugins.
void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('vsl_staging_');
    Directory('${dir.path}/.staging').createSync();
  });
  tearDown(() => dir.deleteSync(recursive: true));

  File at(String name) => File('${dir.path}/$name');

  VideoEntry entryOf(String name, List<int> bytes) => VideoEntry(
      name: name, size: bytes.length, sha256: sha256.convert(bytes).toString());

  Map<String, VideoEntry> sweep(VideoEntry catalog) => sweepVideoDir(
      (dir.path, {catalog.name: catalog}, {catalog.name: catalog}));

  /// An installed copy with its sidecar.
  VideoEntry install(String name, List<int> bytes) {
    final e = entryOf(name, bytes);
    at('$name.mp4').writeAsBytesSync(bytes);
    at('$name.meta').writeAsStringSync(
        jsonEncode({'name': name, 'size': e.size, 'sha256': e.sha256}));
    return e;
  }

  test('staged names map to their attempt and back', () {
    expect(stagedFileName('D0001B.mp4#41'), 'D0001B~41.mp4');
    expect(parseStagedFileName('D0001B~41.mp4'), ('D0001B', 'D0001B.mp4#41'));
    // A task of an older app version names the final file.
    expect(parseStagedFileName('D0001B.mp4'), isNull);
    expect(parseStagedFileName('D0001B~x.mp4'), isNull);
  });

  test('verifyVideo: size, then sha256', () async {
    final f = at('.staging/W~1.mp4')..writeAsBytesSync([1, 2, 3]);
    final good = entryOf('W', [1, 2, 3]);
    expect((await verifyVideo(f, good))?.sha256, good.sha256);
    expect(await verifyVideo(f, entryOf('W', [1, 2])), isNull);
    expect(await verifyVideo(f, entryOf('W', [1, 2, 4])), isNull);
    // Nothing known: accepted as it is.
    final any = await verifyVideo(
        f, const VideoEntry(name: 'W', size: 0, sha256: ''));
    expect(any?.size, 3);
    expect(verifyVideo(at('missing.mp4'), good),
        throwsA(isA<FileSystemException>()));
  });

  test('swap replaces the old copy and its sidecar', () async {
    install('W', [1, 1, 1]);
    final staged = at('.staging/W~1.mp4')..writeAsBytesSync([2, 2]);
    final fresh = entryOf('W', [2, 2]);
    var swapped = false;
    expect(
        await swapInVideo(dir.path, staged, fresh,
            wanted: () => true, swapped: () => swapped = true),
        isTrue);
    expect(swapped, isTrue);
    expect(at('W.mp4').readAsBytesSync(), [2, 2]);
    expect(staged.existsSync(), isFalse);
    expect(at('W.meta.new').existsSync(), isFalse);
    expect(sweep(fresh)['W']?.sha256, fresh.sha256);
  });

  test('a file already in place only gets its sidecar', () async {
    // What a task of an older app version leaves.
    final f = at('W.mp4')..writeAsBytesSync([2, 2]);
    final e = entryOf('W', [2, 2]);
    expect(
        await swapInVideo(dir.path, f, e, wanted: () => true, swapped: () {}),
        isTrue);
    expect(f.readAsBytesSync(), [2, 2]);
    expect(at('W.meta').existsSync(), isTrue);
  });

  test('cancelled before the swap: the old copy is untouched', () async {
    final old = install('W', [1, 1, 1]);
    final staged = at('.staging/W~1.mp4')..writeAsBytesSync([2, 2]);
    final fresh = entryOf('W', [2, 2]);
    expect(
        await swapInVideo(dir.path, staged, fresh,
            wanted: () => false, swapped: () => fail('not swapped')),
        isFalse);
    expect(at('W.mp4').readAsBytesSync(), [1, 1, 1]);
    // The catalog already knows the new version; the old copy still counts.
    expect(sweep(fresh)['W']?.sha256, old.sha256);
  });

  test('a crash after the swap keeps the new copy', () {
    install('W', [1, 1, 1]);
    final fresh = entryOf('W', [2, 2]);
    at('W.mp4').writeAsBytesSync([2, 2]); // swapped, sidecar not yet
    at('W.meta.new').writeAsStringSync(
        jsonEncode({'name': 'W', 'size': 2, 'sha256': fresh.sha256}));
    // Even when the catalog has moved on to yet another version.
    expect(sweep(entryOf('W', [3, 3, 3, 3]))['W']?.sha256, fresh.sha256);
    expect(at('W.mp4').existsSync(), isTrue);
    expect(at('W.meta.new').existsSync(), isFalse);
    expect(jsonDecode(at('W.meta').readAsStringSync())['size'], 2);
  });

  test('a crash before the swap keeps the old copy', () {
    final old = install('W', [1, 1, 1]);
    final fresh = entryOf('W', [2, 2]);
    at('W.meta.new').writeAsStringSync(
        jsonEncode({'name': 'W', 'size': 2, 'sha256': fresh.sha256}));
    expect(sweep(fresh)['W']?.sha256, old.sha256);
    expect(at('W.mp4').readAsBytesSync(), [1, 1, 1]);
    expect(at('W.meta.new').existsSync(), isFalse);
  });

  test('the sweep leaves staged files alone', () {
    at('.staging/W~1.mp4').writeAsBytesSync([2]);
    sweep(entryOf('W', [2, 2]));
    expect(at('.staging/W~1.mp4').existsSync(), isTrue);
  });
}
