import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';

class PanOcr {
  static Future<String?> readNumber(Uint8List bytes) async {
    final images = await compute(_preparePanImages, bytes);
    if (images.isEmpty) return null;

    final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
    final directory = await getTemporaryDirectory();
    try {
      for (var index = 0; index < images.length; index++) {
        final file = File(
          '${directory.path}/pan_ocr_${DateTime.now().microsecondsSinceEpoch}_$index.jpg',
        );
        try {
          await file.writeAsBytes(images[index], flush: true);
          final result =
              await recognizer.processImage(InputImage.fromFile(file));
          final number = extractNumber(result.text);
          if (number != null) return number;
        } finally {
          if (await file.exists()) await file.delete();
        }
      }
    } finally {
      await recognizer.close();
    }
    return null;
  }

  @visibleForTesting
  static String? extractNumber(String text) {
    for (final line in text.toUpperCase().split(RegExp(r'[\r\n]+'))) {
      final compact = line.replaceAll(RegExp(r'[^A-Z0-9]'), '');
      for (var start = 0; start + 10 <= compact.length; start++) {
        final raw = compact.substring(start, start + 10);
        final chars = raw.split('');
        for (var i = 0; i < 5; i++) {
          chars[i] = _asLetter(chars[i]);
        }
        for (var i = 5; i < 9; i++) {
          chars[i] = _asDigit(chars[i]);
        }
        chars[9] = _asLetter(chars[9]);
        final candidate = chars.join();
        if (RegExp(r'^[A-Z]{5}[0-9]{4}[A-Z]$').hasMatch(candidate) &&
            const {'P', 'C', 'H', 'F', 'A', 'T', 'B', 'L', 'J', 'G'}
                .contains(candidate[3])) {
          return candidate;
        }
      }
    }
    return null;
  }

  static String _asLetter(String value) =>
      const {
        '0': 'O',
        '1': 'I',
        '2': 'Z',
        '5': 'S',
        '6': 'G',
        '8': 'B',
      }[value] ??
      value;

  static String _asDigit(String value) =>
      const {
        'O': '0',
        'Q': '0',
        'D': '0',
        'I': '1',
        'L': '1',
        'Z': '2',
        'S': '5',
        'G': '6',
        'B': '8',
      }[value] ??
      value;
}

List<Uint8List> _preparePanImages(Uint8List bytes) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null) return [];
  var upright = img.bakeOrientation(decoded);
  final longest =
      upright.width > upright.height ? upright.width : upright.height;
  if (longest > 1800) {
    final scale = 1800 / longest;
    upright = img.copyResize(upright,
        width: (upright.width * scale).round(),
        height: (upright.height * scale).round());
  }
  return [0, 90, 270, 180]
      .map((angle) => Uint8List.fromList(img.encodeJpg(
          angle == 0 ? upright : img.copyRotate(upright, angle: angle),
          quality: 94)))
      .toList();
}
