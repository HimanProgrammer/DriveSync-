import 'dart:io';

import 'package:open_filex/open_filex.dart';

Future<void> openLocalFile(String path) async {
  if (Platform.isWindows) {
    // `start` hands the file to whatever app Windows has set for its type.
    await Process.run('cmd', ['/c', 'start', '', path], runInShell: false);
    return;
  }
  final result = await OpenFilex.open(path);
  if (result.type != ResultType.done) {
    throw Exception(result.message);
  }
}
