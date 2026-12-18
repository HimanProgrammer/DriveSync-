import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

/// Shrinks large JPEG photos to save Drive space: long side capped at
/// [maxSide] px and re-encoded at JPEG quality [quality]. Returns null when
/// the photo can't be decoded or wouldn't get meaningfully smaller, in which
/// case the original is used unchanged.
///
/// Videos are not compressed: that needs a native encoder (FFmpeg), which
/// would add ~30 MB to every build.
class PhotoCompressor {
  static const maxSide = 3000;
  static const quality = 85;

  /// Only JPEGs over this size are worth touching.
  static const minBytes = 1536 * 1024;

  /// Hard ceiling so decoding never blows up memory on a phone.
  static const maxInputBytes = 40 * 1024 * 1024;

  static bool isCandidate(String name, int bytes) {
    final n = name.toLowerCase();
    return (n.endsWith('.jpg') || n.endsWith('.jpeg')) &&
        bytes >= minBytes &&
        bytes <= maxInputBytes;
  }

  /// Runs off the UI thread (a background isolate on Android/Windows).
  static Future<Uint8List?> compress(Uint8List input) =>
      compute(_compressSync, input);
}

Uint8List? _compressSync(Uint8List input) {
  try {
    var image = img.decodeJpg(input);
    if (image == null) return null;
    // Bake the EXIF rotation in, so the shrunk copy isn't shown sideways.
    image = img.bakeOrientation(image);
    final longSide = image.width > image.height ? image.width : image.height;
    if (longSide > PhotoCompressor.maxSide) {
      image = image.width >= image.height
          ? img.copyResize(image, width: PhotoCompressor.maxSide)
          : img.copyResize(image, height: PhotoCompressor.maxSide);
    }
    final out = img.encodeJpg(image, quality: PhotoCompressor.quality);
    // Not worth it unless it saves at least 15%.
    if (out.length > input.length * 0.85) return null;
    return out;
  } catch (_) {
    return null;
  }
}
