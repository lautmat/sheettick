/// Draft task extracted from an Android share or `PROCESS_TEXT` payload before the quick-add parser runs on it.
class SharedDraft {
  const SharedDraft({required this.titleText, this.notes = ''});

  /// Text to prefill into the quick-add input bar (so date/tag/priority tokens are parsed on it).
  final String titleText;

  /// Link(s) or extra lines attached to the task's `content` notes field.
  final String notes;

  @override
  bool operator ==(Object other) => other is SharedDraft && other.titleText == titleText && other.notes == notes;

  @override
  int get hashCode => Object.hash(titleText, notes);
}

final _urlPattern = RegExp(r'https?://[^\s<>"]+', caseSensitive: false);

/// Turns shared Android [text] and optional [subject] into a [SharedDraft]:
/// - URLs in [text] move to [SharedDraft.notes]; remaining text becomes [SharedDraft.titleText], falling back to
///   [subject] or the URL's host.
/// - Plain multi-line text with no URL puts its first line in [SharedDraft.titleText] and the rest in [SharedDraft.notes].
/// - Single-line text stays intact in [SharedDraft.titleText] so the quick-add parser sees all tokens.
SharedDraft? parseSharedPayload({required String text, String subject = ''}) {
  final rawText = text.trim();
  final rawSubject = subject.trim();
  if (rawText.isEmpty && rawSubject.isEmpty) return null;

  final urls = <String>[];
  for (final m in _urlPattern.allMatches(rawText)) {
    final u = m.group(0)!;
    if (!urls.contains(u)) urls.add(u);
  }

  if (urls.isNotEmpty) {
    final remainder = rawText
        .replaceAll(_urlPattern, ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final title = remainder.isNotEmpty
        ? remainder
        : (rawSubject.isNotEmpty ? rawSubject : _hostOrUrl(urls.first));
    return SharedDraft(titleText: title, notes: urls.join('\n'));
  }

  final lines = [
    for (final line in rawText.split(RegExp(r'\r?\n')))
      if (line.trim().isNotEmpty) line.trim(),
  ];
  if (lines.isEmpty) {
    return SharedDraft(titleText: rawSubject);
  }
  if (lines.length == 1) {
    final single = lines.single;
    if (rawSubject.isNotEmpty && rawSubject.toLowerCase() != single.toLowerCase()) {
      return SharedDraft(titleText: single, notes: rawSubject);
    }
    return SharedDraft(titleText: single);
  }
  return SharedDraft(titleText: lines.first, notes: lines.skip(1).join('\n'));
}

String _hostOrUrl(String url) {
  final host = Uri.tryParse(url)?.host ?? '';
  return host.isNotEmpty ? host : url;
}
