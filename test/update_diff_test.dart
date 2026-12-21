import 'package:flutter_test/flutter_test.dart';

import 'package:vsl_dictionary/services/download_service.dart';
import 'package:vsl_dictionary/services/update_service.dart';

/// Which downloaded copies count as stale against the CDN manifest.
void main() {
  VideoEntry e(int size, String sha) =>
      VideoEntry(name: 'W1', size: size, sha256: sha);

  test('sha256 decides when both sides know it', () {
    expect(UpdateService.isStale(e(10, 'aa'), e(10, 'bb')), isTrue);
    // Same hash: not stale, even if the sizes disagree.
    expect(UpdateService.isStale(e(10, 'aa'), e(12, 'aa')), isFalse);
  });

  test('size decides when either side has no sha256', () {
    expect(UpdateService.isStale(e(10, ''), e(10, 'bb')), isFalse);
    expect(UpdateService.isStale(e(10, 'aa'), e(11, '')), isTrue);
    expect(UpdateService.isStale(e(10, ''), e(10, '')), isFalse);
  });

  test('manifest parsing drops nameless entries', () {
    final m = Manifest.fromJson({
      'version': 'v2',
      'videos': [
        {'n': 'A1', 'size': 3, 'sha256': 'x'},
        {'n': '', 'size': 1},
        {'n': 'B1', 'size': 4},
      ],
    });
    expect(m.version, 'v2');
    expect(m.byName.keys, ['A1', 'B1']);
    expect(m.byName['B1']?.sha256, '');
  });
}
