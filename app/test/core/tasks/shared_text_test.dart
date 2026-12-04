import 'package:flutter_test/flutter_test.dart';
import 'package:sheettick/core/tasks/shared_text.dart';

void main() {
  test('extracts URL into notes and leaves surrounding quick-add text in titleText', () {
    final draft = parseSharedPayload(
      text: 'Read https://example.com/post?a=1 tomorrow #reading',
    );
    expect(draft, const SharedDraft(titleText: 'Read tomorrow #reading', notes: 'https://example.com/post?a=1'));
  });

  test('bare URL falls back to subject or host for titleText, with link in notes', () {
    expect(
      parseSharedPayload(text: 'https://dart.dev/guides', subject: 'Dart docs'),
      const SharedDraft(titleText: 'Dart docs', notes: 'https://dart.dev/guides'),
    );
    expect(
      parseSharedPayload(text: 'https://example.org/some/path'),
      const SharedDraft(titleText: 'example.org', notes: 'https://example.org/some/path'),
    );
  });

  test('plain text stays intact for the quick-add parser; extra lines move to notes', () {
    expect(
      parseSharedPayload(text: 'Call Sam friday 3pm #work !high'),
      const SharedDraft(titleText: 'Call Sam friday 3pm #work !high'),
    );
    expect(
      parseSharedPayload(text: 'Buy groceries\nOat milk\nCoffee'),
      const SharedDraft(titleText: 'Buy groceries', notes: 'Oat milk\nCoffee'),
    );
    expect(parseSharedPayload(text: '   '), isNull);
  });
}
