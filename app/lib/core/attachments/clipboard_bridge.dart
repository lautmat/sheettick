import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;

import 'attachment_input.dart';
import 'attachment_utils.dart';

/// Namespace in a note link that points at an attachment by its id: `![alt](attachment:<id>)`.
///
/// Notes stay plain Markdown in the Sheet; the picture itself is an ordinary attachment (cached on the device and
/// uploaded to Drive), so every device that syncs the task shows it.
const kNoteAttachmentScheme = 'attachment';

/// The attachment id a note link points at, or null when [uri] is not an attachment link.
String? noteAttachmentId(Uri uri) {
  if (uri.scheme != kNoteAttachmentScheme) return null;
  final id = (uri.path.isNotEmpty ? uri.path : uri.host).replaceFirst(RegExp(r'^/+'), '');
  return id.isEmpty ? null : id;
}

/// What the system clipboard holds: copied files (paths on Windows, cached copies of content URIs on Android), a
/// literal text (not a URI), and/or an image (Windows DIB/PNG, or a copied image file on either platform).
class ClipboardContent {
  const ClipboardContent({this.files = const [], this.text = '', this.image});

  final List<PickedAttachment> files;
  final String text;
  final PickedAttachment? image;

  bool get isEmpty => files.isEmpty && image == null && text.isEmpty;
}

/// Reads files, text and images from the system clipboard. Overridable in tests.
abstract class ClipboardReader {
  Future<ClipboardContent> read();
}

class NoopClipboardReader implements ClipboardReader {
  const NoopClipboardReader();

  @override
  Future<ClipboardContent> read() async => const ClipboardContent();
}

/// Talks to `MainActivity` (Android) and `FlutterWindow` (Windows) over `com.lmathieu.sheettick/clipboard`.
class MethodChannelClipboardReader implements ClipboardReader {
  MethodChannelClipboardReader({bool? enabled})
    : _enabled = enabled ?? (!kIsWeb && (Platform.isAndroid || Platform.isWindows));

  final bool _enabled;

  static const _channel = MethodChannel('com.lmathieu.sheettick/clipboard');

  @override
  Future<ClipboardContent> read() async {
    if (!_enabled) return const ClipboardContent();
    final Object? raw;
    try {
      raw = await _channel.invokeMethod<Object?>('readClipboard');
    } on MissingPluginException {
      return const ClipboardContent();
    } on PlatformException catch (e) {
      debugPrint('Could not read the clipboard: ${e.message}');
      return const ClipboardContent();
    }
    if (raw is! Map) return const ClipboardContent();

    final files = <PickedAttachment>[];
    final rawFiles = raw['files'];
    if (rawFiles is List) {
      for (final entry in rawFiles) {
        if (entry is! Map) continue;
        final name = (entry['name'] as String?) ?? '';
        final path = entry['path'] as String?;
        final bytes = entry['bytes'];
        final mime = entry['mime'] as String?;
        if (name.isEmpty && path == null && bytes == null) continue;
        final cleanName = sanitizeAttachmentName(withMimeExtension(name.isEmpty ? 'file' : name, mime));
        if (path != null && path.isNotEmpty) {
          final file = File(path);
          if (await file.exists()) {
            files.add((name: cleanName, path: path, bytes: null, openStream: null, size: await file.length()));
          }
        } else if (bytes is Uint8List && bytes.isNotEmpty) {
          files.add((name: cleanName, path: null, bytes: bytes, openStream: null, size: bytes.length));
        }
      }
    }

    PickedAttachment? image;
    final imageName = raw['imageName'] as String?;
    final imageBytes = raw['imageBytes'];
    if (imageBytes is Uint8List && imageBytes.isNotEmpty) {
      final normalized = normalizeClipboardImage(imageBytes, imageName);
      if (normalized != null) {
        image = (
          name: sanitizeAttachmentName(normalized.name),
          path: null,
          bytes: normalized.bytes,
          openStream: null,
          size: normalized.bytes.length,
        );
      }
    }
    final text = (raw['text'] as String?) ?? '';
    return ClipboardContent(files: files, text: text, image: image);
  }
}

/// Turns raw clipboard image data into a PNG that Flutter can preview. Windows hands over either PNG bytes (its
/// registered `PNG` clipboard format) or a DIB (`BITMAPINFOHEADER` without a `BM` file header), which is wrapped and
/// re-encoded; anything that already is a PNG/JPEG/GIF/WebP/BMP is passed through.
({String name, Uint8List bytes})? normalizeClipboardImage(Uint8List bytes, String? rawName) {
  if (bytes.length < 4) return null;
  if (bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47) {
    return (name: _imageName(rawName, '.png'), bytes: bytes);
  }
  if (bytes[0] == 0x42 && bytes[1] == 0x4D) return (name: _imageName(rawName, '.bmp'), bytes: bytes);
  if (bytes[0] == 0xFF && bytes[1] == 0xD8) return (name: _imageName(rawName, '.jpg'), bytes: bytes);
  if (bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46) return (name: _imageName(rawName, '.gif'), bytes: bytes);
  if (bytes.length > 11 &&
      bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46 &&
      bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50) {
    return (name: _imageName(rawName, '.webp'), bytes: bytes);
  }
  // A DIB: starts with a BITMAPINFOHEADER/BITMAPV4/V5 header (`biSize` 40, 52, 56, 108 or 124).
  final headerSize = ByteData.sublistView(bytes, 0, 4).getUint32(0, Endian.little);
  if (headerSize == 40 || headerSize == 52 || headerSize == 56 || headerSize == 108 || headerSize == 124) {
    final png = dibToPng(bytes);
    if (png != null) return (name: _imageName(rawName, '.png'), bytes: png);
  }
  return null;
}

String _imageName(String? rawName, String ext) {
  final base = (rawName ?? '').trim();
  final name = base.isEmpty ? 'pasted-image' : base;
  return withMimeExtension(name, _mimeForExt(ext));
}

String _mimeForExt(String ext) => switch (ext) {
  '.png' => 'image/png',
  '.jpg' => 'image/jpeg',
  '.gif' => 'image/gif',
  '.webp' => 'image/webp',
  '.bmp' => 'image/bmp',
  _ => 'image/png',
};

/// Wraps a clipboard DIB in a 14-byte `BITMAPFILEHEADER` and re-encodes it as PNG, or returns null when the format
/// cannot be decoded (e.g. RLE).
Uint8List? dibToPng(Uint8List dib) {
  if (dib.length < 40) return null;
  final view = ByteData.sublistView(dib);
  final headerSize = view.getUint32(0, Endian.little);
  if (headerSize < 40 || headerSize > dib.length) return null;
  final bitCount = view.getUint16(14, Endian.little);
  final compression = view.getUint32(16, Endian.little);
  final clrUsed = view.getUint32(32, Endian.little);
  if (bitCount != 1 && bitCount != 4 && bitCount != 8 && bitCount != 16 && bitCount != 24 && bitCount != 32) return null;
  // BI_RGB (0) and BI_BITFIELDS (3) / BI_ALPHABITFIELDS (6); RLE and embedded JPEG/PNG are not handled.
  if (compression != 0 && compression != 3 && compression != 6) return null;
  final paletteBytes = bitCount <= 8 ? (clrUsed == 0 ? (1 << bitCount) : clrUsed) * 4 : 0;
  // A 40-byte header with bit fields keeps its channel masks right after the header.
  var maskBytes = 0;
  if (headerSize == 40 && compression == 3) maskBytes = 12;
  if (headerSize == 40 && compression == 6) maskBytes = 16;
  final headerAndPalette = headerSize + maskBytes + paletteBytes;
  if (headerAndPalette > dib.length) return null;
  final pixelOffset = 14 + headerAndPalette;
  final out = Uint8List(14 + dib.length);
  final outView = ByteData.sublistView(out);
  out[0] = 0x42;
  out[1] = 0x4D;
  outView.setUint32(2, out.length, Endian.little);
  outView.setUint32(10, pixelOffset, Endian.little);
  out.setRange(14, pixelOffset, dib, 0);
  out.setRange(pixelOffset, out.length, dib, headerAndPalette);
  final decoded = img.decodeBmp(out);
  if (decoded == null) return null;
  return img.encodePng(_opaqueUnlessTransparent(decoded));
}

/// Some 32-bit DIBs (e.g. Windows screenshots) have every alpha byte at 0. Taken as transparent the image would be
/// blank, so when nothing is opaque every pixel is made opaque instead.
img.Image _opaqueUnlessTransparent(img.Image image) {
  if (!image.hasAlpha) return image;
  var anyAlpha = false;
  for (final p in image) {
    if (p.a != 0) {
      anyAlpha = true;
      break;
    }
  }
  if (anyAlpha) return image;
  for (final p in image) {
    p.a = 255;
  }
  return image;
}
