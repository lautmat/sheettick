import 'package:googleapis/drive/v3.dart' as drive;
import 'package:http/http.dart' as http;

import '../sheets/backoff.dart';
import '../sheets/google_sheets_backend.dart';

/// Google Drive folder created by SheetTick for task attachments (`docs/sheet-schema.md`).
const kAttachmentsFolderName = 'SheetTick Attachments';
const _folderMime = 'application/vnd.google-apps.folder';
const _folderKindKey = 'sheettickKind';
const _folderKindValue = 'attachmentsFolder';
const _attachmentIdKey = 'sheettickAttachmentId';

/// Uploads and downloads attachment binaries against Google Drive (or a test fake).
abstract interface class AttachmentDriveBackend {
  /// Uploads [openStream] to Drive inside the `SheetTick Attachments` folder and returns the Drive file id.
  ///
  /// Repeated calls with the same [attachmentId] must reuse an already-uploaded file instead of creating duplicates.
  Future<String> uploadAttachment({
    required String attachmentId,
    required String name,
    required String mimeType,
    required int length,
    required Stream<List<int>> Function() openStream,
  });

  /// Streams the contents of Drive file [driveFileId].
  Future<Stream<List<int>>> downloadAttachment(String driveFileId);
}

/// Real Google Drive v3 attachment backend under the `drive.file` scope.
class GoogleAttachmentDriveBackend implements AttachmentDriveBackend {
  GoogleAttachmentDriveBackend(http.Client client, {this.sleep}) : _drive = drive.DriveApi(client);

  final drive.DriveApi _drive;

  /// Replaces the real retry backoff wait (for unit tests).
  final Future<void> Function(Duration)? sleep;

  Future<String>? _folderIdFuture;

  Future<T> _call<T>(Future<T> Function() action) =>
      retryWithBackoff(action, isRetryable: isTransientApiError, sleep: sleep);

  String _escapeQueryValue(String v) => v.replaceAll(r'\', r'\\').replaceAll("'", r"\'");

  Future<String> _ensureFolderId() => _folderIdFuture ??= _findOrCreateFolder().catchError((Object e) {
    _folderIdFuture = null;
    throw e;
  });

  Future<String> _findOrCreateFolder() async {
    final existing = await _findFolderIds();
    if (existing.isNotEmpty) return existing.first;
    final created = await _call(
      () => _drive.files.create(
        drive.File(
          name: kAttachmentsFolderName,
          mimeType: _folderMime,
          appProperties: {_folderKindKey: _folderKindValue},
        ),
        $fields: 'id',
      ),
    );
    return created.id!;
  }

  Future<List<String>> _findFolderIds() async {
    final files = <drive.File>[];
    String? pageToken;
    do {
      final token = pageToken;
      final res = await _call(
        () => _drive.files.list(
          q:
              "mimeType='$_folderMime' and trashed=false and "
              "appProperties has { key='$_folderKindKey' and value='$_folderKindValue' }",
          spaces: 'drive',
          pageSize: 50,
          pageToken: token,
          $fields: 'nextPageToken,files(id,createdTime)',
        ),
      );
      files.addAll(res.files ?? const []);
      pageToken = res.nextPageToken;
    } while (pageToken != null);
    final epoch = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    files.sort((a, b) {
      final c = (a.createdTime ?? epoch).compareTo(b.createdTime ?? epoch);
      return c != 0 ? c : (a.id ?? '').compareTo(b.id ?? '');
    });
    return [for (final f in files) if (f.id != null) f.id!];
  }

  Future<String?> _findUploadedFile(String attachmentId) async {
    final escaped = _escapeQueryValue(attachmentId);
    final res = await _call(
      () => _drive.files.list(
        q: "trashed=false and appProperties has { key='$_attachmentIdKey' and value='$escaped' }",
        spaces: 'drive',
        pageSize: 5,
        $fields: 'files(id)',
      ),
    );
    final files = res.files;
    if (files == null || files.isEmpty) return null;
    return files.first.id;
  }

  @override
  Future<String> uploadAttachment({
    required String attachmentId,
    required String name,
    required String mimeType,
    required int length,
    required Stream<List<int>> Function() openStream,
  }) async {
    final existingId = await _findUploadedFile(attachmentId);
    if (existingId != null) return existingId;

    final folderId = await _ensureFolderId();
    final created = await _call(
      () => _drive.files.create(
        drive.File(
          name: name,
          mimeType: mimeType,
          parents: [folderId],
          appProperties: {_attachmentIdKey: attachmentId},
        ),
        uploadMedia: drive.Media(openStream(), length, contentType: mimeType),
        $fields: 'id',
      ),
    );
    return created.id!;
  }

  @override
  Future<Stream<List<int>>> downloadAttachment(String driveFileId) async {
    final media = await _call(
      () => _drive.files.get(driveFileId, downloadOptions: drive.DownloadOptions.fullMedia),
    );
    if (media is! drive.Media) {
      throw StateError('Drive download returned unexpected payload for $driveFileId');
    }
    return media.stream;
  }
}
