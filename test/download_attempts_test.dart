import 'package:flutter_test/flutter_test.dart';

import 'package:vsl_dictionary/services/download_service.dart';

/// Per-attempt task ids (DownloadAttempts): pure bookkeeping, no plugins.
void main() {
  test('ids are per attempt and keep the file name as their prefix', () {
    final a = DownloadAttempts(41);
    final first = a.nextId('W_01');
    final second = a.nextId('W_01');
    expect(first, 'W_01.mp4#41');
    expect(second, 'W_01.mp4#42');
    expect(a.nextId('W_02'), 'W_02.mp4#43');
  });

  test('a late ack of a cancelled attempt never ends the re-download', () {
    final a = DownloadAttempts(1);
    final old = a.nextId('W');
    a.track(old, 'W');
    expect(a.release('W'), old); // cancel
    final fresh = a.nextId('W');
    a.track(fresh, 'W'); // quick re-download
    expect(a.claim(old, 'W'), isFalse); // late `canceled` ack: stale
    expect(a.claim(fresh, 'W'), isTrue);
    expect(a.currentOf('W'), fresh);
  });

  test('a cancelled attempt is not adopted back while nothing is current',
      () {
    final a = DownloadAttempts(1);
    final old = a.nextId('W');
    a.track(old, 'W');
    a.release('W');
    expect(a.claim(old, 'W'), isFalse);
    expect(a.currentOf('W'), isNull);
  });

  test('a task from a previous run becomes current only when free', () {
    final a = DownloadAttempts(1);
    // Nothing current: adopted (also an old-style id without a sequence).
    expect(a.claim('W.mp4', 'W'), isTrue);
    expect(a.currentOf('W'), 'W.mp4');
    expect(a.knows('W.mp4'), isTrue);
    // This run has its own attempt for V: the leftover stays out.
    final mine = a.nextId('V');
    a.track(mine, 'V');
    expect(a.claim('V.mp4#7', 'V'), isFalse);
    expect(a.currentOf('V'), mine);
  });

  test('wouldAdopt tells a fresh leftover from a known attempt', () {
    final a = DownloadAttempts(1);
    expect(a.wouldAdopt('W.mp4#7', 'W'), isTrue);
    // Once a cancel released W, its own attempt stays stale, but a leftover
    // the reschedule brings back would be adopted (the service refuses
    // that after a cancel emptied the group).
    final x = a.nextId('W');
    a.track(x, 'W');
    expect(a.wouldAdopt(x, 'W'), isFalse);
    expect(a.wouldAdopt('W.mp4#7', 'W'), isFalse); // W has an attempt
    a.release('W');
    expect(a.wouldAdopt(x, 'W'), isFalse);
    expect(a.wouldAdopt('W.mp4#7', 'W'), isTrue);
    expect(a.claim('W.mp4#7', 'W'), isTrue);
    expect(a.wouldAdopt('W.mp4#7', 'W'), isFalse); // now current
  });

  test('track replaces and reports the previous attempt', () {
    final a = DownloadAttempts(1);
    final x = a.nextId('W');
    expect(a.track(x, 'W'), isNull);
    expect(a.track(x, 'W'), isNull); // same attempt again: nothing replaced
    final y = a.nextId('W');
    expect(a.track(y, 'W'), x);
    expect(a.isCurrent('W', y), isTrue);
    expect(a.claim(x, 'W'), isFalse);
    expect(a.nameOf(x), 'W'); // still known after it ended
  });

  test('retire makes a task stale and frees its name only if current', () {
    final a = DownloadAttempts(1);
    final x = a.nextId('W');
    a.track(x, 'W');
    a.retire('W.mp4#99', 'W'); // a stale native task: current untouched
    expect(a.currentOf('W'), x);
    expect(a.claim('W.mp4#99', 'W'), isFalse);
    a.retire(x, 'W');
    expect(a.currentOf('W'), isNull);
    expect(a.claim(x, 'W'), isFalse);
  });
}
