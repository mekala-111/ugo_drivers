import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';

class AadhaarOcr {
  static Future<String?> readNumber(
    Uint8List bytes,
    bool Function(String) isValid,
  ) async {
    final variants = await compute(_orientations, bytes);
    if (variants.isEmpty) return null;
    final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
    final directory = await getTemporaryDirectory();
    try {
      for (var index = 0; index < variants.length; index++) {
        final file = File(
            '${directory.path}/aadhaar_ocr_${DateTime.now().microsecondsSinceEpoch}_$index.jpg');
        try {
          await file.writeAsBytes(variants[index]);
          final result =
              await recognizer.processImage(InputImage.fromFile(file));
          for (final candidate in _candidates(result.text)) {
            if (isValid(candidate)) return candidate;
          }
        } finally {
          if (await file.exists()) await file.delete();
        }
      }
    } finally {
      await recognizer.close();
    }
    return null;
  }

  static Iterable<String> _candidates(String text) sync* {
    final pattern = RegExp(r'(?<!\d)([2-9]\d{3}[\s-]*\d{4}[\s-]*\d{4})(?!\d)');
    for (final match in pattern.allMatches(text)) {
      yield match.group(1)!.replaceAll(RegExp(r'\D'), '');
    }
  }
}

List<Uint8List> _orientations(Uint8List bytes) {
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
