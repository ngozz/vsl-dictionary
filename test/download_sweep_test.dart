import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:vsl_dictionary/services/download_service.dart';

/// The startup sweep (sweepVideoDir) against a real temp directory: no
/// plugins involved, it is plain dart:io.
void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('vsl_sweep_'));
  tearDown(() => dir.deleteSync(recursive: true));

  VideoEntry e(String name, int size, [String sha = '']) =>
      VideoEntry(name: name, size: size, sha256: sha);

  void mp4(String name, int length) =>
      File('${dir.path}/$name.mp4').writeAsBytesSync(List.filled(length, 7));

  void meta(String name, Object json) => File('${dir.path}/$name.meta')
      .writeAsStringSync(json is String ? json : jsonEncode(json));

  Set<String> files() => {
        for (final f in dir.listSync().whereType<File>())
          f.uri.pathSegments.last,
      };

  Map<String, VideoEntry> sweep(
          Map<String, VideoEntry> merged, Map<String, VideoEntry> bundled) =>
      sweepVideoDir((dir.path, merged, bundled));

  test('a size-matching sidecar wins over the catalog', () {
    mp4('A1', 10);
    meta('A1', {'name': 'A1', 'size': 10, 'sha256': 'old'});
    // The catalog already knows a newer (different) copy.
    final out = sweep({'A1': e('A1', 20, 'new')}, {'A1': e('A1', 20, 'new')});
    expect(out['A1']?.size, 10);
    expect(out['A1']?.sha256, 'old'); // stays playable until updated
    expect(files(), {'A1.mp4', 'A1.meta'});
  });

  test('no sidecar: an exact catalog size match is promoted', () {
    mp4('B1', 5);
    mp4('C1', 6);
    final out = sweep(
      {'B1': e('B1', 5, 'b'), 'C1': e('C1', 9)}, // merged: C1 changed
      {'B1': e('B1', 5, 'b'), 'C1': e('C1', 6, 'c')}, // bundled still fits
    );
    expect(out.keys, unorderedEquals(['B1', 'C1']));
    expect(out['B1']?.sha256, 'b');
    expect(out['C1']?.sha256, 'c'); // matched the bundled entry
    // The sidecars are (re)written for next time.
    final m = jsonDecode(File('${dir.path}/B1.meta').readAsStringSync());
    expect(m, {'name': 'B1', 'size': 5, 'sha256': 'b'});
    expect(files(), {'B1.mp4', 'B1.meta', 'C1.mp4', 'C1.meta'});
  });

  test('an unparseable sidecar falls back to the size match', () {
    mp4('D1', 4);
    meta('D1', '{not json');
    final out = sweep({'D1': e('D1', 4, 'd')}, const {});
    expect(out['D1']?.sha256, 'd');
    expect(jsonDecode(File('${dir.path}/D1.meta').readAsStringSync())['size'],
        4);
  });

  test('broken copies, strays, orphaned sidecars and junk are removed', () {
    mp4('E1', 3); // sidecar and catalog disagree with the length
    meta('E1', {'name': 'E1', 'size': 9, 'sha256': ''});
    mp4('F1', 8); // unknown to both catalogs
    meta('G1', {'name': 'G1', 'size': 1, 'sha256': ''}); // no video
    File('${dir.path}/H1.mp4.part').writeAsStringSync('x'); // junk
    mp4('K1', 2); // healthy, stays
    final out = sweep(
        {'E1': e('E1', 4), 'G1': e('G1', 1), 'K1': e('K1', 2)}, const {});
    expect(out.keys, ['K1']);
    expect(files(), {'K1.mp4', 'K1.meta'});
  });

  test('unknown sizes never match', () {
    mp4('L1', 0);
    final out = sweep({'L1': e('L1', 0)}, const {});
    expect(out, isEmpty);
    expect(files(), isEmpty);
  });
}
