import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';

import 'package:vsl_dictionary/models/word.dart';
import 'package:vsl_dictionary/services/dictionary_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    // Minimal stub manifest so AssetManifest isn't needed here.
    const channel = MethodChannel('flutter/assets');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'assetManifest.json') return '{}';
      return null;
    });
  });

  DictionaryService makeService(List<Map<String, dynamic>> entries) {
    final s = DictionaryService();
    // Inject words directly via the public API path: parse + load manually
    // by calling the static parser and assigning through search precompute.
    // We exercise load() via a fake asset instead of private fields.
    final raw = '{"datas": ${_toJson(entries)}}';
    final words = DictionaryService.parseWordsForTest(raw);
    s.loadWordsForTest(words);
    return s;
  }

  List<String> wordsOf(List<SearchResult> rs) =>
      [for (final r in rs) r.word.word];

  test('tier 1: exact match beats prefix of longer compound', () {
    final s = makeService([
      {'_id': '1', 'word': 'do Thái', '_word': 'do thai'},
      {'_id': '2', 'word': 'đỏ', '_word': 'do'},
      {'_id': '3', 'word': 'dò', '_word': 'do'},
      {'_id': '4', 'word': 'tự do', '_word': 'tu do'},
      {'_id': '5', 'word': 'doanh trại', '_word': 'doanh trai'},
      {'_id': '6', 'word': 'dọc', '_word': 'doc'},
    ]);
    final rs = s.search('do');
    // Tier 1 ties are Vietnamese collation: huyền (dò) before hỏi (đỏ).
    expect(wordsOf(rs).take(3), ['dò', 'đỏ', 'do Thái']);
    // Tier 3 later: tự do; tier 4 partial: doanh trại, dọc
    expect(wordsOf(rs).contains('tự do'), isTrue);
    expect(rs.first.rank, 1);
  });

  test('tier 2: prefix whole-syllable before tier 3 later-position', () {
    final s = makeService([
      {'_id': '1', 'word': 'cá đỏ', '_word': 'ca do'},
      {'_id': '2', 'word': 'đỏ au', '_word': 'do au'},
    ]);
    final rs = s.search('do');
    expect(wordsOf(rs).first, 'đỏ au');
  });

  test('multi-word in order: do thai matches do Thái', () {
    final s = makeService([
      {'_id': '1', 'word': 'Thái do', '_word': 'thai do'},
      {'_id': '2', 'word': 'do Thái', '_word': 'do thai'},
    ]);
    final rs = s.search('do thai');
    expect(wordsOf(rs), ['do Thái']);
  });

  test('non-diacritic query finds diacritic word', () {
    final s = makeService([
      {'_id': '1', 'word': 'đỏ', '_word': 'do'},
    ]);
    expect(s.search('do'), isNotEmpty);
    expect(s.search('đỏ'), isNotEmpty);
  });

  test('tier 4 partial prefix before tier 5 later partial', () {
    final s = makeService([
      {'_id': '1', 'word': 'mua doanh nghiệp', '_word': 'mua doanh nghiep'},
      {'_id': '2', 'word': 'dong', '_word': 'dong'},
    ]);
    final rs = s.search('don');
    expect(wordsOf(rs).first, 'dong');
  });

  test('diacritic query folds: "tự do" found by "tu do"', () {
    final s = makeService([
      {'_id': '1', 'word': 'tự do', '_word': 'tu do'},
    ]);
    expect(s.search('tu do'), isNotEmpty);
    expect(s.search('tự do'), isNotEmpty);
  });

  test('partial last syllable: "do tha" finds "do Thái"', () {
    final s = makeService([
      {'_id': '1', 'word': 'do Thái', '_word': 'do thai'},
    ]);
    expect(wordsOf(s.search('do tha')), ['do Thái']);
  });

  test('trailing space finishes the syllable', () {
    final s = makeService([
      {'_id': '1', 'word': 'do Thái', '_word': 'do thai'},
      {'_id': '2', 'word': 'doanh trại', '_word': 'doanh trai'},
    ]);
    expect(wordsOf(s.search('do ')), ['do Thái']);
  });

  test('"da nang" finds "Đà Nẵng" (lowercase before fold)', () {
    final s = makeService([
      {'_id': '1', 'word': 'Đà Nẵng', '_word': 'da nang'},
    ]);
    expect(wordsOf(s.search('da nang')), ['Đà Nẵng']);
  });

  test('typed diacritic ranks exact accent first', () {
    final s = makeService([
      {'_id': '1', 'word': 'do', '_word': 'do'},
      {'_id': '2', 'word': 'đỏ', '_word': 'do'},
    ]);
    expect(wordsOf(s.search('đỏ')).first, 'đỏ');
  });

  test('"doanh do" matches later syllables (tier 3, not tier 4)', () {
    final s = makeService([
      {'_id': '1', 'word': 'mua doanh do', '_word': 'mua doanh do'},
    ]);
    final rs = s.search('doanh do');
    expect(rs, isNotEmpty);
    expect(rs.first.rank, 3);
  });

  test('single letter query still returns', () {
    final s = makeService([
      {'_id': '1', 'word': 'dọc', '_word': 'doc'},
    ]);
    expect(s.search('d'), isNotEmpty);
    expect(s.search('a'), isEmpty); // tier 6 needs 3+ chars
  });

  // Decomposed (NFD) input, as some IMEs type it: base letter + combining
  // marks. Composed before matching, so it behaves like precomposed text.
  group('decomposed input', () {
    test('"ba" + U+0300 finds and accent-ranks "bà"', () {
      final s = makeService([
        {'_id': '1', 'word': 'ba', '_word': 'ba'},
        {'_id': '2', 'word': 'bà', '_word': 'ba'},
        {'_id': '3', 'word': 'bá', '_word': 'ba'},
      ]);
      final rs = s.search('ba\u0300');
      expect(rs, isNotEmpty);
      expect(wordsOf(rs).first, 'bà'); // exact accent first, as typed
      expect(wordsOf(rs), wordsOf(s.search('bà')));
    });

    test('fully decomposed shapes and tones, in any mark order', () {
      final s = makeService([
        {'_id': '1', 'word': 'Việt Nam', '_word': 'viet nam'},
        {'_id': '2', 'word': 'người', '_word': 'nguoi'},
      ]);
      // ệ = e + U+0323 + U+0302 (canonical order: dot below first).
      expect(wordsOf(s.search('Vie\u0323\u0302t')), ['Việt Nam']);
      // ườ = u + U+031B, o + U+031B + U+0300.
      expect(wordsOf(s.search('ngu\u031Bo\u031B\u0300i')), ['người']);
    });

    test('composeVietnamese', () {
      String c(String x) => DictionaryService.composeVietnamese(x);
      expect(c('ba\u0300'), 'bà');
      expect(c('a\u0302\u0301'), 'ấ');
      expect(c('a\u0323\u0302'), 'ậ');
      expect(c('â\u0300'), 'ầ'); // partly composed (Windows IME style)
      expect(c('ạ\u0302'), 'ậ'); // tone first, shape after
      expect(c('o\u031B\u0303'), 'ỡ');
      expect(c('d\u0301'), 'd'); // no such letter: the mark is dropped
      expect(c('xin chào'), 'xin chào'); // already composed: untouched
    });
  });

  // English interface modes: `searchEnglish` pulls the glosses into the
  // Vietnamese tiers; `searchVietnamese: false` is the pure-English mode.
  // Defaults (`searchEnglish: false, searchVietnamese: true`) stay the
  // original Vietnamese-only search.
  group('english / mixed modes', () {
    Word w(String id, String word, String en) => Word(
        id: id, word: word, description: '', wordEn: en, type: '0');

    DictionaryService service(List<Word> words) {
      final s = DictionaryService();
      s.loadWordsForTest(words);
      return s;
    }

    test('mixed: gloss exact match is found, flagged, highlighted at 0', () {
      final s = service([
        w('1', 'con chó', 'dog'),
        w('2', 'chó', 'dog'),
      ]);
      final rs = s.search('dog', searchEnglish: true);
      expect(wordsOf(rs).first, 'chó'); // Vietnamese collation within tier 1
      expect(rs.first.onEnglish, isTrue);
      expect(rs.first.matchStart, 0);
    });

    test('vietnamese-only mode ignores glosses entirely', () {
      final s = service([w('1', 'con chó', 'dog')]);
      expect(s.search('dog'), isEmpty);
      expect(s.search('cho'), isNotEmpty); // Vietnamese still searchable
    });

    test('mixed: vietnamese exact beats english prefix', () {
      final s = service([
        w('1', 'chó', 'dog'),
        w('2', 'đũa', 'chopsticks'),
      ]);
      final rs = s.search('cho', searchEnglish: true);
      expect(wordsOf(rs).first, 'chó');
      expect(rs.first.onEnglish, isFalse);
    });

    test('english substring is tier 7 and vietnamese-only mode misses it',
        () {
      final s = service([w('1', 'đũa', 'chopsticks')]);
      final rs = s.search('ick', searchEnglish: true);
      expect(rs, isNotEmpty);
      expect(rs.single.rank, 7);
      expect(rs.single.onEnglish, isTrue);
      expect(s.search('ick'), isEmpty);
    });

    test('mixed: entries without a gloss still match by headword', () {
      final s = service([w('1', 'mười hai', '')]);
      final rs = s.search('muoi', searchEnglish: true);
      expect(wordsOf(rs), ['mười hai']);
      expect(rs.single.onEnglish, isFalse);
    });

    test('pure english: glosses match, vietnamese headwords do not', () {
      final s = service([
        w('1', 'con chó', 'dog'),
        w('2', 'một', ''),
      ]);
      expect(s.search('dog', searchEnglish: true, searchVietnamese: false),
          isNotEmpty);
      // Diacritic-less Vietnamese no longer matches a translated entry.
      expect(s.search('cho', searchEnglish: true, searchVietnamese: false),
          isEmpty);
      // …but untranslated entries stay findable via their headword.
      final rs = s.search('mot', searchEnglish: true, searchVietnamese: false);
      expect(wordsOf(rs), ['một']);
      expect(rs.single.onEnglish, isFalse);
    });

    test('mixed: accented query keeps accent-exact vietnamese above english',
        () {
      final s = service([
        w('1', 'đũa', 'chopsticks'), // English prefix (tier 2)
        w('2', 'con chó', 'dog'), // accent-exact Vietnamese (tier 3)
        w('3', 'cho', 'give'), // Vietnamese exact, but an accent miss
      ]);
      final rs = s.search('chó', searchEnglish: true);
      expect(wordsOf(rs).first, 'con chó');
      expect(rs.first.onEnglish, isFalse);
      // English hits still show up, after the accent-exact ones.
      expect(wordsOf(rs), contains('đũa'));
      // Unaccented, tiers alone decide (as before): the English prefix
      // outranks the later-syllable Vietnamese match.
      expect(wordsOf(s.search('cho', searchEnglish: true)),
          ['cho', 'đũa', 'con chó']);
    });

    test('mixed: accent-exact headword beats an equal english gloss', () {
      final s = service([
        w('1', 'chó', 'Cho'), // same tier on both lines; the accent decides
        w('2', 'đũa', 'chopsticks'),
      ]);
      final rs = s.search('chó', searchEnglish: true);
      expect(wordsOf(rs).first, 'chó');
      expect(rs.first.onEnglish, isFalse);
      expect(rs.first.rank, 1);
    });

    test('browse: vietnamese collation, or english headword order', () {
      final s = service([
        w('1', 'đỏ', 'red'),
        w('2', 'dê', 'goat'),
        w('3', 'ăn', 'eat'),
        w('4', 'an', ''), // no gloss: sorts by its Vietnamese headword
      ]);
      expect(wordsOf([for (final x in s.browse()) SearchResult(x, -1, 0, 0)]),
          ['an', 'ăn', 'dê', 'đỏ']);
      expect(
          [for (final x in s.browse(english: true)) x.displayWord(english: true)],
          ['an', 'eat', 'goat', 'red']);
    });

    test('both flags disabled finds nothing', () {
      final s = service([w('1', 'chó', 'dog')]);
      expect(
        s.search('cho', searchEnglish: false, searchVietnamese: false),
        isEmpty,
      );
    });
  });

  // Punctuation separates words like a space, in entries and queries.
  group('punctuation and spacing', () {
    Word w(String word, [String en = '']) =>
        Word(id: word, word: word, description: '', wordEn: en, type: '0');

    final s = DictionaryService()
      ..loadWordsForTest([
        w('Cam-pu-chia', 'cambodia'),
        w('Bà Rịa - Vũng Tàu', 'ba ria - vung tau'),
        w('1 000 000 (một triệu)', '1 000 000 (one million)'),
        w('Chiên/rán (1)(2)', 'fry'),
        w('anh hai, anh cả', 'eldest brother'),
        w('anh rể', 'brother-in-law'),
        w('áo thun', 't-shirt'),
        w('các bạn (2 người) ', 'you two'),
        w('cháu ngoại', 'granddaughter from daughter'),
        w('bán cầu', 'northern hemisphere'),
        w('an hưởng', 'enjoy'),
      ]);

    /// The part of the displayed headword a result highlights.
    String marked(SearchResult r) => (r.onEnglish ? r.word.wordEn : r.word.word)
        .substring(r.matchStart, r.matchStart + r.matchLength);

    (String, String) first(String q, {bool english = false}) {
      final rs = s.search(q, searchEnglish: english, searchVietnamese: !english);
      expect(rs, isNotEmpty, reason: q);
      return (rs.first.word.word, marked(rs.first));
    }

    test('vietnamese', () {
      expect(first('cam pu chia'), ('Cam-pu-chia', 'Cam-pu-chia'));
      expect(first('Cam-pu-chia'), ('Cam-pu-chia', 'Cam-pu-chia'));
      expect(first('cam pu'), ('Cam-pu-chia', 'Cam-pu'));
      expect(first('ba ria vung tau'),
          ('Bà Rịa - Vũng Tàu', 'Bà Rịa - Vũng Tàu'));
      expect(first('vũng tàu'), ('Bà Rịa - Vũng Tàu', 'Vũng Tàu'));
      expect(first('mot trieu'), ('1 000 000 (một triệu)', 'một triệu'));
      expect(first('mot trieu '), ('1 000 000 (một triệu)', 'một triệu'));
      expect(first('(một triệu)'), ('1 000 000 (một triệu)', 'một triệu'));
      expect(first('rán'), ('Chiên/rán (1)(2)', 'rán'));
      expect(first('anh hai anh ca'), ('anh hai, anh cả', 'anh hai, anh cả'));
      expect(first('2  người '), ('các bạn (2 người) ', '2 người'));
      expect(s.search(' - ('), isEmpty);
    });

    test('without spaces: found last, whole match highlighted', () {
      expect(first('campuchia'), ('Cam-pu-chia', 'Cam-pu-chia'));
      expect(s.search('campuchia').single.rank, 8);
      expect(first('campuc'), ('Cam-pu-chia', 'Cam-pu-c')); // still typing
      expect(s.search('campuc '), isEmpty); // finished: whole words only
      expect(first('vungtau'), ('Bà Rịa - Vũng Tàu', 'Vũng Tàu'));
      // Too short to join syllables: not "an hưởng".
      expect([for (final r in s.search('anh')) r.word.word],
          isNot(contains('an hưởng')));
    });

    test('accents still decide in a match without spaces', () {
      final s = DictionaryService()
        ..loadWordsForTest([w('ha noi'), w('Hà Nội')]);
      expect(s.search('hànội').first.word.word, 'Hà Nội');
    });

    test('english', () {
      expect(first('brother in law', english: true),
          ('anh rể', 'brother-in-law'));
      expect(first('t shirt', english: true), ('áo thun', 't-shirt'));
      expect(first('tshirt', english: true), ('áo thun', 't-shirt'));
      expect(first('one million ', english: true),
          ('1 000 000 (một triệu)', 'one million'));
      // Every word start counts, not just the first occurrence.
      final d = s.search('daughter', searchEnglish: true).single;
      expect((d.rank, d.matchStart), (3, 19));
      expect(first('he', english: true), ('bán cầu', 'he'));
    });

    test('punctuation does not change the browse order', () {
      final s = DictionaryService()
        ..loadWordsForTest([w('báo (con báo)'), w('báo'), w('bao')]);
      expect([for (final x in s.browse()) x.word],
          ['bao', 'báo', 'báo (con báo)']);
    });
  });
}

String _toJson(List<Map<String, dynamic>> entries) {
  final buf = StringBuffer('[');
  for (var i = 0; i < entries.length; i++) {
    if (i > 0) buf.write(',');
    buf.write(_encode(entries[i]));
  }
  buf.write(']');
  return buf.toString();
}

String _encode(Map<String, dynamic> e) {
  String esc(String s) => s.replaceAll('"', '\\"');
  return '{"_id":"${esc(e['_id'])}","word":"${esc(e['word'])}",'
      '"_word":"${esc(e['_word'])}","description":"","c":1,"type":"0"}';
}
