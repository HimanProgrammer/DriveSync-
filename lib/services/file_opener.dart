import 'file_opener_web.dart'
    if (dart.library.io) 'file_opener_io.dart'
    as impl;

/// Opens a local file in the device's default app for its type.
Future<void> openLocalFile(String path) => impl.openLocalFile(path);
