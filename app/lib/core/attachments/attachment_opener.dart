import 'dart:io';

import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

const _filesChannel = MethodChannel('com.lmathieu.sheettick/files');

/// Error shown to the user when no viewer exists or the platform cannot open an attachment.
class AttachmentOpenException implements Exception {
  AttachmentOpenException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Opens a locally cached attachment file with the platform's default application.
Future<void> openAttachmentFile(String path, {required String mimeType}) async {
  if (Platform.isAndroid) {
    try {
      await _filesChannel.invokeMethod<void>('openFile', {'path': path, 'mimeType': mimeType});
      return;
    } on PlatformException catch (e) {
      throw AttachmentOpenException(e.message ?? 'Could not open this file.');
    }
  }
  if (Platform.isWindows) {
    final launched = await launchUrl(Uri.file(path));
    if (launched) return;
    final res = await Process.run('explorer.exe', [path]);
    if (res.exitCode == 0) return;
    throw AttachmentOpenException('Could not open file: ${File(path).uri.pathSegments.lastOrNull ?? path}');
  }
  final launched = await launchUrl(Uri.file(path));
  if (!launched) throw AttachmentOpenException('Opening local files is not supported on this platform.');
}
