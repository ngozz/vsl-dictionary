import '../services/dictionary_service.dart';
import 'word.dart';

/// Section letters and the numeric order of the home browse list. Pure
/// functions (no widgets), so they are unit-tested directly.
abstract final class BrowseSections {
  /// Section letter of the headword that is actually displayed: the English
  /// gloss in the English interface (so sections read A, B, C…), the
  /// Vietnamese word otherwise; '#' for anything that is not a letter.
  ///
  /// Diacritic letters join their base letter (ă/â → A, ê → E…), except Đ:
  /// in Vietnamese it is a letter of its own and gets its own section right
  /// after D. The list order already matches: Vietnamese collation keeps
  /// each section contiguous (ă/â follow a, đ follows every d word), and the
  /// English order sorts by the folded gloss itself. Only the first letter
  /// matters, so only that is folded.
  static String sectionOf(Word w, {required bool english}) {
    final s = w.displayWord(english: english).trim().toLowerCase();
    if (s.isEmpty) return '#';
    if (!english && s[0] == 'đ') return 'Đ';
    final c = DictionaryService.foldAscii(s[0]).toUpperCase();
    final u = c.codeUnitAt(0);
    return (u >= 65 && u <= 90) ? c : '#';
  }

  static final _leadingNumber = RegExp(r'^\d[\d ]*');

  /// "1 000 000 (một triệu)" → 1000000; null when there is no number.
  static int? numberOf(Word w) {
    final m = _leadingNumber.firstMatch(w.word.trim());
    return m == null ? null : int.tryParse(m[0]!.replaceAll(' ', ''));
  }

  /// Natural numeric order ("2" before "10"); entries without a number keep
  /// their place after the numbers, ties keep the given order (sort is not
  /// stable, so the index breaks ties).
  static List<Word> numericOrder(List<Word> words) {
    final keyed = [
      for (var i = 0; i < words.length; i++) (numberOf(words[i]), i),
    ]..sort((a, b) {
        final (x, y) = (a.$1, b.$1);
        if (x != null && y != null && x != y) return x.compareTo(y);
        if ((x == null) != (y == null)) return x == null ? 1 : -1;
        return a.$2 - b.$2;
      });
    return [for (final (_, i) in keyed) words[i]];
  }
}
