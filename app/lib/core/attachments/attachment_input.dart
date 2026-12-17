import 'dart:typed_data';

/// A file chosen from the file picker or read from the clipboard before it is saved into `AttachmentCache`.
typedef PickedAttachment = ({
  String name,
  String? path,
  Uint8List? bytes,
  Stream<List<int>> Function()? openStream,
  int size,
});
