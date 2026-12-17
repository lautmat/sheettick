import 'package:path/path.dart' as p;

const kDefaultAttachmentMime = 'application/octet-stream';

const _mimeByExtension = <String, String>{
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.gif': 'image/gif',
  '.webp': 'image/webp',
  '.bmp': 'image/bmp',
  '.heic': 'image/heic',
  '.heif': 'image/heif',
  '.svg': 'image/svg+xml',
  '.pdf': 'application/pdf',
  '.txt': 'text/plain',
  '.md': 'text/markdown',
  '.csv': 'text/csv',
  '.json': 'application/json',
  '.xml': 'application/xml',
  '.zip': 'application/zip',
  '.tar': 'application/x-tar',
  '.gz': 'application/gzip',
  '.doc': 'application/msword',
  '.docx': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  '.xls': 'application/vnd.ms-excel',
  '.xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  '.ppt': 'application/vnd.ms-powerpoint',
  '.pptx': 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  '.mp3': 'audio/mpeg',
  '.wav': 'audio/wav',
  '.m4a': 'audio/mp4',
  '.mp4': 'video/mp4',
  '.mov': 'video/quicktime',
};

/// Guesses a MIME type from [filename]'s extension, falling back to `application/octet-stream`.
String inferMimeType(String filename) {
  final ext = p.extension(filename).toLowerCase();
  return _mimeByExtension[ext] ?? kDefaultAttachmentMime;
}

const _extensionByMime = <String, String>{
  'image/png': '.png',
  'image/jpeg': '.jpg',
  'image/jpg': '.jpg',
  'image/gif': '.gif',
  'image/webp': '.webp',
  'image/bmp': '.bmp',
  'image/heic': '.heic',
  'image/heif': '.heif',
  'image/svg+xml': '.svg',
  'application/pdf': '.pdf',
};

/// Gives [name] an extension for [mime] when it has none, so `inferMimeType` recognizes the file later.
String withMimeExtension(String name, String? mime) {
  final ext = _extensionByMime[(mime ?? '').toLowerCase()];
  if (ext == null) return name;
  return p.extension(name).isEmpty ? '$name$ext' : name;
}

/// Cleans a user-supplied filename so it can be written safely inside an attachment directory.
String sanitizeAttachmentName(String rawName) {
  final base = rawName.split(RegExp(r'[/\\]')).last.trim();
  final cleaned = base.replaceAll(RegExp(r'[<>:"|?*\x00-\x1F]'), '_').replaceAll(RegExp(r'^\.+'), '');
  return cleaned.isEmpty ? 'attachment' : cleaned;
}

/// True when [mime] or [name] looks like an image that Flutter can preview directly.
bool isImageAttachment(String mime, String name) {
  final m = mime.toLowerCase();
  if (m.startsWith('image/') && m != 'image/svg+xml') return true;
  final ext = p.extension(name).toLowerCase();
  return const {'.png', '.jpg', '.jpeg', '.gif', '.webp', '.bmp'}.contains(ext);
}

/// True when [mime] or [name] represents a PDF document.
bool isPdfAttachment(String mime, String name) =>
    mime.toLowerCase() == 'application/pdf' || p.extension(name).toLowerCase() == '.pdf';

/// Human-readable file size (`840 B`, `14 KB`, `2.3 MB`).
String formatAttachmentSize(int bytes) {
  if (bytes < 0) return '0 B';
  if (bytes < 1024) return '$bytes B';
  final kb = bytes / 1024;
  if (kb < 1024) return '${kb.round()} KB';
  final mb = kb / 1024;
  if (mb < 1024) return '${mb.toStringAsFixed(mb < 10 ? 1 : 0)} MB';
  final gb = mb / 1024;
  return '${gb.toStringAsFixed(1)} GB';
}
