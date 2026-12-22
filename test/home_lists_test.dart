import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:vsl_dictionary/main.dart';
import 'package:vsl_dictionary/services/dictionary_service.dart';

/// Home with the real bundled dictionary: the section list and the scroll
/// position of search results.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  ScrollPosition positionOf(WidgetTester tester, Finder list) => tester
      .state<ScrollableState>(
          find.descendant(of: list, matching: find.byType(Scrollable)).first)
      .position;

  test('every headword is found without its punctuation', () async {
    await App.dictionary.load();
    final punctuation = RegExp(r'[^\p{L}\p{N}\p{M}]+', unicode: true);
    final words = App.dictionary.browse();
    for (var i = 0; i < words.length; i += 7) {
      final w = words[i].word;
      final q = w.replaceAll(punctuation, ' ').trim();
      final hits = App.dictionary.search(q);
      expect(hits.map((r) => r.word.word), contains(w), reason: q);
      for (final r in hits) {
        // The highlight is what was typed, on the text as displayed.
        final s = r.onEnglish ? r.word.wordEn : r.word.word;
        final marked = s.substring(r.matchStart, r.matchStart + r.matchLength);
        String key(String s) => DictionaryService.foldAscii(s.toLowerCase())
            .replaceAll(punctuation, r.rank == 8 ? '' : ' ');
        expect(key(marked), key(q), reason: '$q in $s');
      }
    }
  });

  testWidgets('sections and search scroll', (tester) async {
    SharedPreferences.setMockInitialValues({'vsl.intro_seen': true});
    await tester.runAsync(() async {
      await App.settings.load();
      await App.dictionary.load();
    });
    await tester.pumpWidget(const VslDictionaryApp());
    await tester.pump();
    await tester.pump();

    // The list is exactly its tiles plus its headers, and reaches the end.
    final browse = find.byType(CustomScrollView);
    final pos = positionOf(tester, browse);
    final height = pos.maxScrollExtent + pos.viewportDimension;
    final headers = (height - App.dictionary.count * 64) / 48;
    expect(headers, headers.roundToDouble());
    expect(headers, inInclusiveRange(20, 28));
    expect(find.text('#'), findsWidgets); // the numbers come first
    pos.jumpTo(pos.maxScrollExtent);
    await tester.pump();
    expect(find.text(App.dictionary.browse().last.word), findsOneWidget);

    final field = find.byType(TextField);
    await tester.enterText(field, 'c');
    await tester.pump();
    final results = find.byType(ListView);
    positionOf(tester, results).jumpTo(2000);
    await tester.pump();
    await tester.enterText(field, 'ch');
    await tester.pump();
    expect(positionOf(tester, results).pixels, 0);

    // Leaving search returns to where the browse list was.
    await tester.enterText(field, '');
    await tester.pump();
    expect(positionOf(tester, browse).pixels, pos.maxScrollExtent);
    await tester.pump(const Duration(seconds: 3)); // FastScroller's timer
  });
}
