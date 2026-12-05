import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';

class LicenseOcr {
  static Future<String?> expiryDateFromImage(List<int> bytes) async =>
      expiryDate(await readText(bytes));

  static Future<String> readText(List<int> bytes) async {
    final dir = await getTemporaryDirectory();
    final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
    final prefix =
        '${dir.path}/license_back_${DateTime.now().microsecondsSinceEpoch}';
    try {
      final variants = await compute(
        _buildLicenseOcrVariants,
        Uint8List.fromList(bytes),
      );
      final images =
          variants.isEmpty ? <Uint8List>[Uint8List.fromList(bytes)] : variants;
      final texts = <String>[];
      for (var index = 0; index < images.length; index++) {
        final file = File('$prefix-$index.jpg');
        try {
          await file.writeAsBytes(images[index], flush: true);
          final recognized =
              await recognizer.processImage(InputImage.fromFile(file));
          // Keep ML Kit's own line order. Reattaching dates to the nearest
          // label by 2D distance can move a nearby first-issue date under the
          // Validity heading on rotated licence backs.
          final orderedText = recognized.text;
          texts.add(orderedText);
          final recognizedYears = RegExp(
            r'(?:\b\d{1,2}[./-]\d{1,2}[./-]|\b\d{4}[./-]\d{1,2}[./-])(\d{4})\b',
          ).allMatches(orderedText).map((match) => match.group(1)).toSet();
          debugPrint(
            'DL OCR pass image=$index '
            'validity=${_hasExpiryLabel(orderedText)} '
            'issue=${RegExp(r"DATE\s+OF\s+(?:\d+\s*(?:ST|ND|RD|TH)?\s*)?ISSUE|ISSUE\s+DATE|ISSUED\s+ON", caseSensitive: false).hasMatch(orderedText)} '
            'dob=${RegExp(r"DATE\s+OF\s+BIRTH|\bDOB\b", caseSensitive: false).hasMatch(orderedText)} '
            'dateYears=${recognizedYears.join(',')}',
          );
        } catch (_) {
          // Keep trying other crops and orientations if one OCR pass fails.
        } finally {
          if (await file.exists()) await file.delete();
        }
      }
      return texts.join('\n');
    } catch (_) {
      return '';
    } finally {
      await recognizer.close();
    }
  }

  static bool _hasExpiryLabel(String text) => RegExp(
        r'VALID\s*(?:TILL|UNTIL|UP\s*TO)|VALIDITY|EXPIRY|EXPIRATION|EXPIRES',
        caseSensitive: false,
      ).hasMatch(text);

  static bool looksLikeLicense(String text) => RegExp(
          r'LICEN[CS]E|TRANSPORT|DRIVING|VEHICLE CLASS|COV|DL\s*(?:NO|NUMBER)|LICENCE\s*NO|VALID\s*(?:TILL|UPTO)',
          caseSensitive: false)
      .hasMatch(text);

  static String? frontProblem(String text, String? number) {
    // Keep an accepted front photo even when OCR cannot read its number.
    // Number recognition is retried separately and must not discard the image.
    return null;
  }

  static String? backProblem(String text) {
    if (text.trim().length < 12) {
      return 'The back photo has too little readable text. Retake it in bright light, with the whole card in focus.';
    }
    final backDetails = RegExp(
        r'ADDRESS|DATE OF BIRTH|AUTHORIS|HOLDER|ISSUING|BLOOD GROUP|CLASS OF VEHICLE',
        caseSensitive: false);
    if (!looksLikeLicense(text) &&
        !backDetails.hasMatch(text) &&
        expiryDate(text) == null) {
      return 'The back photo has text, but no readable licence details or validity date. Upload the back of your driving licence.';
    }
    return null;
  }

  static String? expiryDate(String text) {
    final lines = text.toUpperCase().split(RegExp(r'\r?\n'));
    final label = RegExp(
        r'(VALID\s*(?:TILL|UNTIL|UP\s*TO)|EXPIRY|EXPIRATION|EXPIRES|VALIDITY(?:\s*(?:TO|TILL|UNTIL|UP\s*TO))?|(?:NT|TR)\s*VALIDITY)');
    // OCR commonly mistakes 0/1 for O/I on printed licence dates.
    const digit = r'[0-9OQIL]';
    // ML Kit may insert spaces inside a printed date (for example,
    // `18 / 10 / 2024` or `18/10/20 24`) on angled, low-contrast card photos.
    // Accept those OCR splits while still requiring all three date fields.
    final day = '($digit(?:\\s*$digit)?)';
    final month = '($digit(?:\\s*$digit)?)';
    final year = '($digit(?:\\s*$digit){3})';
    final separator = r'\s*(?:[./-]\s*|\s+)';
    final date = RegExp('\\b$day$separator$month$separator$year\\b');
    final isoDate = RegExp('\\b$year$separator$month$separator$day\\b');
    final namedDate = RegExp(
        r'\b(\d{1,2})[\s./-]+(JAN|FEB|MAR|APR|MAY|JUN|JUL|AUG|SEP|OCT|NOV|DEC)[A-Z]*[\s,./-]+(\d{4})\b');
    String? normalized(int year, int month, int day) {
      final parsed = DateTime(year, month, day);
      if (parsed.year != year ||
          parsed.month != month ||
          parsed.day != day ||
          year > DateTime.now().year + 30) {
        return null;
      }
      return '${year.toString().padLeft(4, '0')}-${month.toString().padLeft(2, '0')}-${day.toString().padLeft(2, '0')}';
    }

    int? parseDigits(String value) => int.tryParse(value
        .replaceAll(RegExp(r'\s+'), '')
        .replaceAll(RegExp(r'[OQ]'), '0')
        .replaceAll(RegExp(r'[IL]'), '1'));

    List<String> datesOnLine(String line) {
      final results = <String>[];
      for (final match in date.allMatches(line)) {
        final day = parseDigits(match.group(1)!);
        final month = parseDigits(match.group(2)!);
        final year = parseDigits(match.group(3)!);
        if (day == null || month == null || year == null) continue;
        final result = normalized(year, month, day);
        if (result != null) results.add(result);
      }
      for (final match in isoDate.allMatches(line)) {
        final year = parseDigits(match.group(1)!);
        final month = parseDigits(match.group(2)!);
        final day = parseDigits(match.group(3)!);
        if (day == null || month == null || year == null) continue;
        final result = normalized(year, month, day);
        if (result != null) results.add(result);
      }
      for (final match in namedDate.allMatches(line)) {
        final month = 'JAN FEB MAR APR MAY JUN JUL AUG SEP OCT NOV DEC'
                .split(' ')
                .indexOf(match.group(2)!) +
            1;
        final result = normalized(
            int.parse(match.group(3)!), month, int.parse(match.group(1)!));
        if (result != null) results.add(result);
      }
      return results;
    }

    final issueOrBirthLabel = RegExp(
      r'DATE\s+OF\s+(?:\d+\s*(?:ST|ND|RD|TH)?\s*)?ISSUE|ISSUE\s+DATE|ISSUED\s+ON|DATE\s+OF\s+BIRTH|\bDOB\b',
    );
    final excludedDateLines = <int>{};
    for (var i = 0; i < lines.length; i++) {
      if (issueOrBirthLabel.hasMatch(lines[i])) {
        excludedDateLines.addAll([i, i + 1]);
      }
    }

    // First associate the date with the validity heading. OCR can split the
    // label and value across adjacent lines on sideways licence backs.
    final labelledDates = <String>[];
    for (var i = 0; i < lines.length; i++) {
      final match = label.firstMatch(lines[i]);
      if (match == null) continue;
      for (final lineIndex in [i - 1, i, i + 1, i + 2]) {
        if (lineIndex < 0 ||
            lineIndex >= lines.length ||
            excludedDateLines.contains(lineIndex)) {
          continue;
        }
        final candidate = lineIndex == i
            ? lines[lineIndex].substring(match.end)
            : lines[lineIndex];
        labelledDates.addAll(datesOnLine(candidate));
      }
    }
    if (labelledDates.isNotEmpty) {
      final frequency = <String, int>{};
      for (final candidate in labelledDates) {
        frequency.update(candidate, (count) => count + 1, ifAbsent: () => 1);
      }
      final ranked = frequency.entries.toList()
        ..sort((a, b) {
          final byCount = a.value.compareTo(b.value);
          return byCount == 0 ? a.key.compareTo(b.key) : byCount;
        });
      return ranked.last.key;
    }

    // If OCR misses the validity heading, consider dates on licence-like
    // backs but exclude the issue and birth dates and their adjacent value lines.
    final remainingDates = <String>[];
    for (var i = 0; i < lines.length; i++) {
      if (excludedDateLines.contains(i)) continue;
      remainingDates.addAll(datesOnLine(lines[i]));
    }
    final licenseText = RegExp(
      r'DRIVING|TRANSPORT|CLASS\s+OF\s+VEHICLE|LICEN[CS]E|\bDL\b',
    ).hasMatch(text.toUpperCase());
    if (remainingDates.isNotEmpty && licenseText) {
      // On a back-side DL, the validity date follows the issue date. This
      // fallback also works when OCR drops the printed "Validity" heading.
      remainingDates.sort();
      return remainingDates.last;
    }

    return null;
  }
}

/// Decode, resize, crop and rotate off the UI isolate so large phone photos
/// don't freeze the upload form while OCR variants are prepared.
List<Uint8List> _buildLicenseOcrVariants(Uint8List bytes) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null) return const [];

  var upright = img.bakeOrientation(decoded);
  final longestSide =
      upright.width > upright.height ? upright.width : upright.height;
  if (longestSide > 1600) {
    final scale = 1600 / longestSide;
    upright = img.copyResize(
      upright,
      width: (upright.width * scale).round(),
      height: (upright.height * scale).round(),
      interpolation: img.Interpolation.cubic,
    );
  }

  final cropWidth = (upright.width * 0.86).round();
  final cropHeight = (upright.height * 0.86).round();
  final sources = [
    upright,
    img.copyCrop(
      upright,
      x: (upright.width - cropWidth) ~/ 2,
      y: (upright.height - cropHeight) ~/ 2,
      width: cropWidth,
      height: cropHeight,
    ),
  ];
  final variants = <Uint8List>[];
  for (final source in sources) {
    for (final angle in [0, 90, 270, 180]) {
      final rotated =
          angle == 0 ? source : img.copyRotate(source, angle: angle);
      final enlarged = rotated.width < 1400
          ? img.copyResize(
              rotated,
              width: 1400,
              interpolation: img.Interpolation.cubic,
            )
          : rotated;
      final enhanced = img.adjustColor(
        enlarged,
        saturation: 0,
        contrast: 1.35,
        gamma: 0.95,
      );
      variants.add(Uint8List.fromList(img.encodeJpg(enhanced, quality: 94)));
    }
  }
  return variants;
}
