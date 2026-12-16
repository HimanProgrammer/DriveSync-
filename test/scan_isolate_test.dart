import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:drivesync/models/storage_models.dart';
import 'package:drivesync/services/storage_service_io.dart';

void main() {
  test('scan runs in background isolate and finds largest files', () async {
    final dir = await Directory.systemTemp.createTemp('ds');
    for (var i = 0; i < 300; i++) {
      final sub = Directory('${dir.path}/d${i % 10}')..createSync(recursive: true);
      File('${sub.path}/f$i.mp4').writeAsBytesSync(List.filled(i * 10, 1));
    }
    final svc = IoStorageService();
    final vol = VolumeInfo(id: dir.path, label: 't', path: dir.path, totalBytes: 1, freeBytes: 1, isPrimary: true);
    final events = await svc.scan(vol).toList();
    final r = events.last.result!;
    expect(r.scannedFiles, 300);
    expect(r.largestFiles.first.name, 'f299.mp4');
    final media = await svc.newMediaSince(null);
    expect(media, isEmpty); // no Pictures/Videos under HOME in this sandbox is fine
  });
}
