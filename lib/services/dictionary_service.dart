import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;

import '../models/word.dart';

/// A search result with highlight info.
///
/// `rank` is a match tier (lower = better). Vietnamese tiers:
///   1. whole entry equals the query        (do / đỏ / dò)
///   2. entry starts with query syllables   (do Thái for "do")
///   3. query syllables later in entry      (tự do, cá đỏ)
///   4. first syllable starts with query    (doanh trại, dọc)
///   5. later syllable starts with query    (mua doanh nghiệp)
///   6. mid-syllable substring              (bà dô)
/// English glosses (searched in the English interface) join the same scale:
///   1. gloss equals the query              (dog)
///   2. gloss starts with the query         (dogsled for "dog")
///   3. query at a word start in the gloss  (hot dog for "dog")
///   7. substring inside a gloss word       ("psychology" for "cho")
/// and last, in either language:
///   8. equal but for the spaces            (Cam-pu-chia for "campuchia")
/// so exact and prefix matches in either language rank above substrings.
///
/// Punctuation separates words like a space does, in the entries and in the
/// query: "cam pu chia" finds Cam-pu-chia, "mot trieu" 1 000 000 (một triệu).
class SearchResult {
  final Word word;
  final int rank;

  /// Match position in the matched string: the Vietnamese word, or the
  /// English gloss when [onEnglish] is set.
  final int matchStart;
  final int matchLength;

  /// True when the match (and therefore [matchStart]) refers to the English
  /// gloss instead of the Vietnamese headword.
  final bool onEnglish;

  const SearchResult(this.word, this.rank, this.matchStart, this.matchLength,
      {this.onEnglish = false});
}

class DictionaryService {
  List<Word> _words = const [];
  bool _loaded = false;
  late List<String> _lower; // normalized (see [_normalize]), accents kept
  late List<String> _folded; // same, ASCII-folded (same length)
  late List<List<String>> _syls; // folded syllables per entry
  late List<String> _enFolded; // folded English gloss ('' when missing)
  late List<int> _enSyls; // English gloss word count (0 when missing)
  late List<int> _alpha; // Vietnamese alphabetical rank per entry
  late List<Word> _byAlpha; // browse() order
  List<Word>? _byEnglish; // browse(english: true) order, built on first use

  // Tier 6 (mid-syllable substring) only for queries this long, so
  // one-letter queries don't flood the list.
  static const _minSubstringLen = 3;

  // Tier 8 (spaces ignored) only for queries this long: short ones would
  // join unrelated syllables ("anh" for "an hưởng").
  static const _minCompactLen = 5;

  int get count => _words.length;

  Future<void> load() async {
    if (_loaded) return;
    final raw = await rootBundle.loadString('data/vsl_data.json');
    if (raw.isEmpty) {
      // Publish an empty (initialized) index instead of leaving `late`
      // fields unset forever.
      _words = const [];
      _buildIndex();
      return;
    }
    // The English sidecar is optional: a missing asset keeps the
    // Vietnamese-only list (the app must never break because a translation
    // is missing).
    String? enRaw;
    try {
      enRaw = await rootBundle.loadString('data/i18n/en/vsl_data_en.json');
    } catch (_) {}
    // Both files are decoded (and merged) off the UI isolate.
    _words = await compute(_parseAll, (raw, enRaw));
    _buildIndex();
  }

  /// Words plus their English companion content, when the sidecar decodes.
  static List<Word> _parseAll((String, String?) args) {
    final (raw, enRaw) = args;
    final words = _parseWords(raw);
    if (enRaw == null) return words;
    try {
      final entries = (jsonDecode(enRaw) as Map<String, dynamic>)['entries'];
      if (entries is! Map) return words;
      return [for (final word in words) _withEnglish(word, entries)];
    } catch (_) {
      return words; // sidecar malformed: keep Vietnamese
    }
  }

  static Word _withEnglish(Word word, Map entries) {
    final value = entries[word.id];
    if (value is! Map) return word;
    return word.withEnglish(
      wordEn: (value['word'] as String?) ?? '',
      descriptionEn: (value['description'] as String?) ?? '',
    );
  }

  /// Test hooks: build state without the asset bundle.
  static List<Word> parseWordsForTest(String raw) => _parseWords(raw);
  void loadWordsForTest(List<Word> words) {
    _words = words;
    _buildIndex();
  }

  void _buildIndex() {
    // Lowercase BEFORE folding: _diacriticMap only has lowercase keys.
    _lower = [for (final w in _words) _normalize(w.word)];
    // foldAscii is 1:1 in length, so folded offsets == _lower offsets.
    _folded = [for (final l in _lower) foldAscii(l)];
    _syls = [for (final f in _folded) f.split(' ')];
    // Same normalization for the English glosses.
    _enFolded = [for (final w in _words) foldAscii(_normalize(w.wordEn))];
    _enSyls = [for (final f in _enFolded) f.isEmpty ? 0 : f.split(' ').length];
    // The browse order does see punctuation.
    final keys = [
      for (final w in _words)
        _collationKey(w.word.toLowerCase().trim().replaceAll(_ws, ' ')),
    ];
    final order = List<int>.generate(_words.length, (i) => i)
      ..sort((a, b) => keys[a].compareTo(keys[b]));
    _alpha = List<int>.filled(_words.length, 0);
    for (var r = 0; r < order.length; r++) {
      _alpha[order[r]] = r;
    }
    _byAlpha = [for (final i in order) _words[i]];
    _byEnglish = null;
    _loaded = true;
  }

  /// Runs in a background isolate (same isolate on web) so the ~1 MB JSON
  /// parse never blocks the first keystroke.
  static List<Word> _parseWords(String raw) {
    final data = jsonDecode(raw) as Map<String, dynamic>;
    final list = data['datas'] as List<dynamic>? ?? const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(Word.fromJson)
        .where((w) => w.id.isNotEmpty)
        .toList();
  }

  /// Accent-insensitive, syllable-tiered Vietnamese search.
  ///
  /// All query syllables but the last must match whole syllables; the last
  /// may be a prefix (still being typed). A trailing space marks the last
  /// syllable as finished ("do " finds "do Thái", not "doanh trại").
  ///
  /// [searchEnglish] also matches the English glosses and merges them into
  /// the same tiers (ties prefer the English gloss — the string the English
  /// UI displays first). [searchVietnamese] matches the Vietnamese headwords.
  /// Both enabled = "Mixed" mode; English-only mode keeps glossless entries
  /// findable by falling back to their Vietnamese headword. With both
  /// disabled the result is empty.
  List<SearchResult> search(String query,
      {String? typeFilter,
      int? limit,
      bool searchEnglish = false,
      bool searchVietnamese = true}) {
    if (!_loaded) return const [];
    // Some IMEs type decomposed text ("ba" + U+0300 for "bà"): compose it so
    // the precomposed tables below (fold, tone strip) see it.
    final qLower = composeVietnamese(_normalize(query));
    if (qLower.isEmpty) return const [];
    final q = foldAscii(qLower);
    final qs = q.split(' ');
    final lastComplete = _endsInSeparator.hasMatch(query);
    final compact = qs.join();
    final accented = qLower != q; // user typed a diacritic
    final queryHasTone = _stripTone(qLower) != qLower;

    final hits = <_Scored>[];
    for (var i = 0; i < _words.length; i++) {
      if (typeFilter != null && _words[i].type != typeFilter) continue;

      // Vietnamese match (the original matcher). Pure-English mode skips it
      // except for entries without an English gloss, so nothing becomes
      // unfindable just because it is untranslated.
      (int, int, int)? vn; // (tier, start, length) in the normalized string
      var miss = 0;
      final useVn =
          searchVietnamese || (searchEnglish && _enFolded[i].isEmpty);
      if (useVn) {
        final f = _folded[i];
        final pos = f.indexOf(q); // every tier but 8 implies a substring hit
        if (pos >= 0) {
          final h = _score(f, _syls[i], pos, q, qs, lastComplete);
          if (h != null) vn = (h.$1, h.$2, q.length);
        }
        vn ??= _compactMatch(f, compact, lastComplete || qs.length > 1);
        // Accent preference: exact-accent matches rank above folded ones, but
        // only when the user actually typed a diacritic.
        if (vn != null && accented) {
          var slice = _lower[i].substring(vn.$2, vn.$2 + vn.$3);
          var typed = qLower;
          if (vn.$1 == 8) {
            slice = slice.replaceAll(' ', '');
            typed = typed.replaceAll(' ', '');
          }
          final same =
              queryHasTone ? slice == typed : _stripTone(slice) == typed;
          if (!same) miss = 1;
        }
      }

      // English match (requested by the English and Mixed interfaces).
      (int, int, int)? en;
      if (searchEnglish) {
        final ef = _enFolded[i];
        if (ef.isNotEmpty) {
          final h = _enScore(ef, q, lastComplete);
          en = h != null
              ? (h.$1, h.$2, q.length)
              : _compactMatch(ef, compact, lastComplete || qs.length > 1);
        }
      }

      // Merge: best tier wins; on a tie the English gloss wins. A query with
      // diacritics is Vietnamese by intent: an English hit then counts as an
      // accent miss, so it never outranks an accent-exact Vietnamese one.
      int tier, start, length, syllables;
      bool onEnglish;
      if (vn == null && en == null) continue;
      final enMiss = accented ? 1 : 0;
      if (vn == null ||
          (en != null &&
              (enMiss < miss || (enMiss == miss && en.$1 <= vn.$1)))) {
        (tier, start, length) = en!;
        syllables = _enSyls[i];
        onEnglish = true;
      } else {
        (tier, start, length) = vn;
        syllables = _syls[i].length;
        onEnglish = false;
      }

      hits.add(_Scored(
          i, tier, start, length, onEnglish ? enMiss : miss, syllables,
          onEnglish));
    }

    hits.sort((a, b) {
      if (a.accentMiss != b.accentMiss) return a.accentMiss - b.accentMiss;
      if (a.tier != b.tier) return a.tier - b.tier;
      // Fewer syllables = more specific = better within a tier.
      if (a.syllables != b.syllables) return a.syllables - b.syllables;
      if (a.start != b.start) return a.start - b.start;
      return _alpha[a.index] - _alpha[b.index]; // total order, deterministic
    });

    final n = (limit != null && limit < hits.length) ? limit : hits.length;
    return [for (final h in hits.take(n)) _resultOf(h)];
  }

  /// [h] with its match as offsets into the string as displayed.
  SearchResult _resultOf(_Scored h) {
    final word = _words[h.index];
    final (raw, normalized) = h.onEnglish
        ? (word.wordEn, _enFolded[h.index])
        : (word.word, _folded[h.index]);
    final (start, end) = raw.length == normalized.length
        ? (h.start, h.start + h.length) // nothing trimmed or collapsed
        : rawRange(raw, h.start, h.length);
    return SearchResult(word, h.tier, start, end - start,
        onEnglish: h.onEnglish);
  }

  /// The (start, end) in [raw] of a range in its normalized form, which must
  /// start and end on a letter or digit.
  @visibleForTesting
  static (int, int) rawRange(String raw, int start, int length) {
    var at = -1; // index in the normalized form
    var gap = false;
    var from = 0;
    for (var i = 0; i < raw.length; i++) {
      if (_separators.hasMatch(raw[i])) {
        gap = at >= 0; // leading ones are trimmed
        continue;
      }
      if (gap) at++; // a run of separators is one space
      gap = false;
      at++;
      if (at == start) from = i;
      if (at == start + length - 1) return (from, i + 1);
    }
    return (from, raw.length);
  }

  /// Tier 8: [folded] matches [compact] (a query without its spaces) from the
  /// start of a word when its own spaces are skipped. [wholeWords]: the match
  /// must also end with a word, not just reach into one.
  static (int, int, int)? _compactMatch(
      String folded, String compact, bool wholeWords) {
    if (compact.length < _minCompactLen) return null;
    for (var s = 0; s >= 0 && s < folded.length;) {
      var i = s, k = 0;
      while (i < folded.length && k < compact.length) {
        final c = folded.codeUnitAt(i);
        if (c != 0x20) {
          if (c != compact.codeUnitAt(k)) break;
          k++;
        }
        i++;
      }
      if (k == compact.length &&
          (!wholeWords || i == folded.length || folded[i] == ' ')) {
        return (8, s, i - s);
      }
      final space = folded.indexOf(' ', s);
      s = space < 0 ? -1 : space + 1;
    }
    return null;
  }

  /// Returns (tier, matchStart) or null. All query syllables but the last
  /// must match whole syllables; the last may be a prefix (still typing).
  static (int, int)? _score(String folded, List<String> syls, int pos,
      String q, List<String> qs, bool lastComplete) {
    if (folded.length == q.length) return (1, 0); // contains + same length
    final last = qs.length - 1, ql = qs[last];
    var bestTier = 0, bestStart = 0, off = 0;
    for (var s = 0; s + qs.length <= syls.length; s++) {
      var ok = true;
      for (var k = 0; k < last; k++) {
        if (syls[s + k] != qs[k]) {
          ok = false;
          break;
        }
      }
      if (ok) {
        final e = syls[s + last];
        final tier = e == ql
            ? (s == 0 ? 2 : 3)
            : (!lastComplete && e.startsWith(ql))
                ? (s == 0 ? 4 : 5)
                : 0;
        if (tier != 0 && (bestTier == 0 || tier < bestTier)) {
          bestTier = tier;
          bestStart = off;
          if (tier <= 3) break; // can't be beaten
        }
      }
      off += syls[s].length + 1;
    }
    if (bestTier != 0) return (bestTier, bestStart);
    if (!lastComplete && q.length >= _minSubstringLen) return (6, pos);
    return null;
  }

  /// English gloss (tier, start) or null: 1 exact, 2 starts with the query,
  /// 3 query at a word start, 7 substring (below every Vietnamese tier).
  static (int, int)? _enScore(String folded, String q, bool lastComplete) {
    final first = folded.indexOf(q);
    if (first < 0) return null;
    if (folded.length == q.length) return (1, 0); // contains + same length
    if (first == 0) return (2, 0);
    final word = folded.indexOf(' $q');
    if (word >= 0) return (3, word + 1);
    if (!lastComplete && q.length >= _minSubstringLen) return (7, first);
    return null;
  }

  /// All words of a category (All / category browse): Vietnamese collation
  /// order, or with [english] ordered by the displayed English headword
  /// (ASCII-folded; ties keep Vietnamese order).
  List<Word> browse({String? typeFilter, bool english = false}) {
    if (!_loaded) return const [];
    final source = english ? _englishOrder() : _byAlpha;
    if (typeFilter == null) return List.unmodifiable(source);
    return source.where((w) => w.type == typeFilter).toList();
  }

  /// Sort key of the English browse order (and its section letters).
  static String _englishKey(Word w) =>
      foldAscii(w.displayWord(english: true).toLowerCase()).trim();

  List<Word> _englishOrder() {
    final cached = _byEnglish;
    if (cached != null) return cached;
    // Keys computed once; _byAlpha's index is the Vietnamese tie-break.
    final keyed = [
      for (var r = 0; r < _byAlpha.length; r++) (_englishKey(_byAlpha[r]), r),
    ]..sort((a, b) {
        final c = a.$1.compareTo(b.$1);
        return c != 0 ? c : a.$2 - b.$2;
      });
    return _byEnglish = [for (final (_, r) in keyed) _byAlpha[r]];
  }

  static final _ws = RegExp(r'\s+');

  /// Anything but letters, digits and combining marks.
  static final _separators = RegExp(r'[^\p{L}\p{N}\p{M}]+', unicode: true);
  static final _endsInSeparator =
      RegExp(r'[^\p{L}\p{N}\p{M}]$', unicode: true);

  /// Lowercase words separated by single spaces, without punctuation.
  static String _normalize(String s) =>
      s.toLowerCase().replaceAll(_separators, ' ').trim();

  /// Public ASCII fold (used for the alphabet grouping headers too).
  static String foldAscii(String s) => s
      .split('')
      .map((c) => _diacriticMap[c] ?? c)
      .join();

  static const _diacriticMap = {
    'á': 'a', 'à': 'a', 'ả': 'a', 'ã': 'a', 'ạ': 'a',
    'ă': 'a', 'ắ': 'a', 'ằ': 'a', 'ẳ': 'a', 'ẵ': 'a', 'ặ': 'a',
    'â': 'a', 'ấ': 'a', 'ầ': 'a', 'ẩ': 'a', 'ẫ': 'a', 'ậ': 'a',
    'é': 'e', 'è': 'e', 'ẻ': 'e', 'ẽ': 'e', 'ẹ': 'e',
    'ê': 'e', 'ế': 'e', 'ề': 'e', 'ể': 'e', 'ễ': 'e', 'ệ': 'e',
    'í': 'i', 'ì': 'i', 'ỉ': 'i', 'ĩ': 'i', 'ị': 'i',
    'ó': 'o', 'ò': 'o', 'ỏ': 'o', 'õ': 'o', 'ọ': 'o',
    'ô': 'o', 'ố': 'o', 'ồ': 'o', 'ổ': 'o', 'ỗ': 'o', 'ộ': 'o',
    'ơ': 'o', 'ớ': 'o', 'ờ': 'o', 'ở': 'o', 'ỡ': 'o', 'ợ': 'o',
    'ú': 'u', 'ù': 'u', 'ủ': 'u', 'ũ': 'u', 'ụ': 'u',
    'ư': 'u', 'ứ': 'u', 'ừ': 'u', 'ử': 'u', 'ữ': 'u', 'ự': 'u',
    'ý': 'y', 'ỳ': 'y', 'ỷ': 'y', 'ỹ': 'y', 'ỵ': 'y',
    'đ': 'd',
  };

  // ---- Vietnamese collation ----
  // Sort by base letter, then tone (huyền, hỏi, ngã, sắc, nặng), syllable by
  // syllable. Plain String.compareTo on these keys gives dictionary order.

  static const _letters = 'aăâbcdđeêfghijklmnoôơpqrstuưvwxyz';
  static final Map<String, int> _letterKey = {
    for (var i = 0; i < _letters.length; i++) _letters[i]: 0x100 + i,
  };

  // Each row: base letter, then huyền, hỏi, ngã, sắc, nặng.
  static const _toneRows = [
    'aàảãáạ', 'ăằẳẵắặ', 'âầẩẫấậ', 'eèẻẽéẹ', 'êềểễếệ', 'iìỉĩíị',
    'oòỏõóọ', 'ôồổỗốộ', 'ơờởỡớợ', 'uùủũúụ', 'ưừửữứự', 'yỳỷỹýỵ',
  ];
  static final Map<String, (String, int)> _split = {
    for (final row in _toneRows)
      for (var t = 0; t < row.length; t++) row[t]: (row[0], t),
  };

  // Combining marks → tone index in a _toneRows row (huyền, hỏi, ngã, sắc,
  // nặng), and the vowel-shape marks that turn a/e/o/u into ă â ê ô ơ ư.
  static const _toneMarks = {
    0x0300: 1, 0x0309: 2, 0x0303: 3, 0x0301: 4, 0x0323: 5,
  };
  static const _shapeMarks = {
    0x0306: {'a': 'ă'},
    0x0302: {'a': 'â', 'e': 'ê', 'o': 'ô'},
    0x031B: {'o': 'ơ', 'u': 'ư'},
  };
  static final Map<String, String> _toneRowOf = {
    for (final row in _toneRows) row[0]: row,
  };

  static bool _isCombining(int u) => u >= 0x0300 && u <= 0x036F;

  /// Composes lowercase Vietnamese base + combining-mark sequences into the
  /// precomposed letters ("a" U+0302 U+0301 → "ấ", "â" U+0300 → "ầ"). Marks
  /// may come in any order and on an already-toned letter; anything that
  /// does not compose to a Vietnamese letter is dropped, so stray combining
  /// marks never block a match.
  static String composeVietnamese(String s) {
    var any = false;
    for (var i = 0; i < s.length && !any; i++) {
      any = _isCombining(s.codeUnitAt(i));
    }
    if (!any) return s; // fast path: nothing decomposed
    final b = StringBuffer();
    var i = 0;
    while (i < s.length) {
      final ch = s[i++];
      if (_isCombining(ch.codeUnitAt(0))) continue; // mark without a base
      // Split an already-precomposed letter into its base and tone.
      final split = _split[ch];
      var base = split?.$1 ?? ch;
      var tone = split?.$2 ?? 0;
      var marked = false;
      while (i < s.length && _isCombining(s.codeUnitAt(i))) {
        final m = s.codeUnitAt(i++);
        final t = _toneMarks[m];
        if (t != null) {
          tone = t;
          marked = true;
        } else {
          final shaped = _shapeMarks[m]?[base];
          if (shaped != null) {
            base = shaped;
            marked = true;
          }
        }
      }
      final row = _toneRowOf[base];
      if (!marked) {
        b.write(ch);
      } else if (row != null) {
        b.write(row[tone]);
      } else {
        b.write(base); // e.g. a tone on a consonant: keep the letter
      }
    }
    return b.toString();
  }

  /// Strips tone marks but keeps ă â ê ô ơ ư đ.
  static String _stripTone(String s) {
    final b = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      b.write(_split[s[i]]?.$1 ?? s[i]);
    }
    return b.toString();
  }

  /// Plain String.compareTo on these keys gives Vietnamese order.
  static String _collationKey(String lower) {
    final b = StringBuffer();
    var tone = 0;
    for (var i = 0; i < lower.length; i++) {
      final ch = lower[i];
      if (ch == ' ') {
        b..writeCharCode(tone + 1)..write(' ');
        tone = 0;
        continue;
      }
      final sp = _split[ch];
      if (sp != null) {
        if (sp.$2 > 0) tone = sp.$2;
        b.writeCharCode(_letterKey[sp.$1]!);
      } else {
        b.writeCharCode(_letterKey[ch] ?? ch.codeUnitAt(0));
      }
    }
    b.writeCharCode(tone + 1);
    return b.toString();
  }
}

class _Scored {
  final int index; // index into _words/_folded
  final int tier;
  final int start; // start and length in the normalized string
  final int length;
  final int accentMiss;
  final int syllables;
  final bool onEnglish; // match landed on the English gloss

  _Scored(this.index, this.tier, this.start, this.length, this.accentMiss,
      this.syllables, this.onEnglish);
}

