import 'package:flutter_test/flutter_test.dart';

import 'package:vsl_dictionary/services/format_bytes.dart';

void main() {
  test('KB below 1 MB, then whole MB, then GB', () {
    expect(formatBytes(0), '0 KB');
    expect(formatBytes(1), '1 KB');
    expect(formatBytes(123152), '120 KB');
    expect(formatBytes(1048575), '1 MB'); // never "1024 KB"
    expect(formatBytes(537 * 1048576), '537 MB');
    expect(formatBytes(1073741823), '1.0 GB');
    expect(formatBytes(1610612736), '1.5 GB');
  });
}
