import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:sheettick/core/attachments/attachment_utils.dart';
import 'package:sheettick/core/attachments/clipboard_bridge.dart';

/// A minimal 32-bit BI_RGB DIB (BITMAPINFOHEADER + bottom-up BGRA pixels), as Windows puts on the clipboard.
Uint8List _dib32(int width, int height, {required int alpha}) {
  final pixelBytes = width * height * 4;
  final out = ByteData(40 + pixelBytes);
  out.setUint32(0, 40, Endian.little);
  out.setInt32(4, width, Endian.little);
  out.setInt32(8, height, Endian.little);
  out.setUint16(12, 1, Endian.little);
  out.setUint16(14, 32, Endian.little);
  out.setUint32(16, 0, Endian.little);
  out.setUint32(20, pixelBytes, Endian.little);
  for (var i = 0; i < width * height; i++) {
    final off = 40 + i * 4;
    out.setUint8(off, 0x10);
    out.setUint8(off + 1, 0x20);
    out.setUint8(off + 2, 0x30);
    out.setUint8(off + 3, alpha);
  }
  return out.buffer.asUint8List();
}

void main() {
  group('normalizeClipboardImage', () {
    test('passes PNG bytes through unchanged with an image name', () {
      final png = img.encodePng(img.Image(width: 2, height: 2));
      final result = normalizeClipboardImage(png, null)!;
      expect(result.bytes, same(png));
      expect(result.name, 'pasted-image.png');
      expect(inferMimeType(result.name), 'image/png');
    });

    test('names a PNG whose raw name has no extension', () {
      final png = img.encodePng(img.Image(width: 1, height: 1));
      expect(normalizeClipboardImage(png, 'screenshot')!.name, 'screenshot.png');
      expect(normalizeClipboardImage(png, 'screenshot.png')!.name, 'screenshot.png');
    });

    test('re-encodes a Windows DIB with an alpha channel as PNG', () {
      final dib = _dib32(3, 2, alpha: 0xFF);
      final result = normalizeClipboardImage(dib, 'pasted-image.png')!;
      expect(result.bytes.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]);
      final decoded = img.decodePng(result.bytes)!;
      expect(decoded.width, 3);
      expect(decoded.height, 2);
      final p = decoded.getPixel(1, 1);
      expect([p.r, p.g, p.b], [0x30, 0x20, 0x10]);
    });

    test('decodes a 40-byte header DIB as opaque, as Windows screenshots are', () {
      final dib = _dib32(2, 1, alpha: 0x00);
      final decoded = img.decodePng(normalizeClipboardImage(dib, null)!.bytes)!;
      expect(decoded.getPixel(0, 0).a, 255);
      expect(decoded.getPixel(1, 0).a, 255);
    });

    test('returns null for data that is not an image', () {
      expect(normalizeClipboardImage(Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]), null), isNull);
      expect(normalizeClipboardImage(Uint8List.fromList([1, 2]), null), isNull);
    });
  });

  group('note attachment links', () {
    test('recognises attachment: links and extracts the id', () {
      expect(noteAttachmentId(Uri.parse('attachment:abc-123')), 'abc-123');
      expect(noteAttachmentId(Uri.parse('attachment:/abc-123')), 'abc-123');
      expect(noteAttachmentId(Uri.parse('https://example.com/a.png')), isNull);
      expect(noteAttachmentId(Uri.parse('attachment:')), isNull);
    });

    test('withMimeExtension adds the extension only when the name has none', () {
      expect(withMimeExtension('pasted-image', 'image/png'), 'pasted-image.png');
      expect(withMimeExtension('photo.JPG', 'image/jpeg'), 'photo.JPG');
      expect(withMimeExtension('notes', 'application/octet-stream'), 'notes');
    });
  });
}
