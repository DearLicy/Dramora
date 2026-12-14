import 'dart:io';
import 'dart:typed_data';

Future<Uint8List?> readLocalCoverBytes(String path) async {
  final uri = Uri.tryParse(path);
  if (uri == null || (uri.hasScheme && !uri.isScheme('file'))) return null;
  final file = uri.isScheme('file') ? File.fromUri(uri) : File(path);
  if (!await file.exists()) return null;
  final bytes = await file.readAsBytes();
  return bytes.isEmpty ? null : bytes;
}
