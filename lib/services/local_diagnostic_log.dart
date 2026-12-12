import 'dart:async';
import 'dart:io';

import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

/// Private rolling diagnostics for support sessions. Files older than seven
/// days are deleted; entries are deliberately limited to safe technical data.
class LocalDiagnosticLog {
  LocalDiagnosticLog._();

  static final LocalDiagnosticLog instance = LocalDiagnosticLog._();
  static const _retention = Duration(days: 7);
  static const _maxFileBytes = 1024 * 1024;
  Directory? _directory;
  Future<void> _writeQueue = Future<void>.value();

  Future<void> initialize() async {
    await _ensureDirectory();
    await _prune();
    try {
      final info = await PackageInfo.fromPlatform();
      await event('app_started', fields: {
        'package': info.packageName,
        'app_version': info.version,
        'build_number': info.buildNumber,
      });
    } catch (error, stack) {
      await this.error('app_version_unavailable', error: error, stack: stack);
      await event('app_started');
    }
  }

  Future<void> _ensureDirectory() async {
    if (_directory != null) return;
    final support = await getApplicationSupportDirectory();
    final dir = Directory('${support.path}/diagnostics');
    await dir.create(recursive: true);
    _directory = dir;
  }

  Future<void> event(String name, {Map<String, Object?> fields = const {}}) {
    final safeName = _clean(name);
    final safeFields = fields.entries
        .map((e) => '${_clean(e.key)}=${_cleanValue(e.key, e.value)}')
        .join(' ');
    return _append('${DateTime.now().toUtc().toIso8601String()} INFO $safeName'
        '${safeFields.isEmpty ? '' : ' $safeFields'}\n');
  }

  Future<void> error(
    String name, {
    Object? error,
    StackTrace? stack,
    Map<String, Object?> fields = const {},
  }) {
    final safeFields = fields.entries
        .map((e) => '${_clean(e.key)}=${_cleanValue(e.key, e.value)}')
        .join(' ');
    final message = error == null
        ? ''
        : ' error=${_clean(error.runtimeType.toString())}: ${_clean(error.toString())}';
    final frames = stack == null
        ? ''
        : '\n${stack.toString().split('\n').take(12).map(_clean).join('\n')}';
    return _append(
      '${DateTime.now().toUtc().toIso8601String()} ERROR ${_clean(name)}'
      '$message${safeFields.isEmpty ? '' : ' $safeFields'}$frames\n',
    );
  }

  Future<void> _append(String line) {
    _writeQueue = _writeQueue.then((_) async {
      await _ensureDirectory();
      final file = File('${_directory!.path}/${_fileName(DateTime.now())}');
      if (await file.exists() && await file.length() >= _maxFileBytes) return;
      await file.writeAsString(line, mode: FileMode.append, flush: true);
    }).catchError((_) {
      // Diagnostics must never interrupt ride handling or app startup.
    });
    return _writeQueue;
  }

  Future<void> _prune() async {
    final cutoff = DateTime.now().subtract(_retention);
    for (final entity in _directory!.listSync()) {
      if (entity is! File || !entity.path.endsWith('.log')) continue;
      final modified = await entity.lastModified();
      if (modified.isBefore(cutoff)) await entity.delete();
    }
  }

  Future<void> shareRecentLogs() async {
    await initialize();
    await _writeQueue;
    final files = _directory!
        .listSync()
        .whereType<File>()
        .where((file) => file.path.endsWith('.log'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    if (files.isEmpty) await event('diagnostic_log_export_requested');
    final current = File('${_directory!.path}/${_fileName(DateTime.now())}');
    if (!files.any((file) => file.path == current.path) &&
        await current.exists()) {
      files.add(current);
    }
    if (files.isEmpty) return;
    await SharePlus.instance.share(
      ShareParams(
        files: files.map((file) => XFile(file.path)).toList(),
        subject: 'UGO Driver diagnostic logs',
        text:
            'Recent on-device diagnostics (up to 7 days). Review before sharing.',
      ),
    );
  }

  String _fileName(DateTime date) =>
      'driver-${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}.log';

  String _cleanValue(String key, Object? value) {
    if (RegExp(r'token|otp|phone|mobile|email|authorization|password',
            caseSensitive: false)
        .hasMatch(key)) {
      return '[REDACTED]';
    }
    return _clean(value?.toString() ?? 'null');
  }

  String _clean(String value) {
    final cleaned = value
        .replaceAll(RegExp(r'Bearer\s+[^\s,;]+', caseSensitive: false),
            'Bearer [REDACTED]')
        .replaceAll(
            RegExp(
              r'(token|otp|phone|mobile|authorization|password)=([^&\s]+)',
              caseSensitive: false,
            ),
            r'$1=[REDACTED]')
        .replaceAll(RegExp(r'\b[\w.+-]+@[\w.-]+\.[A-Za-z]{2,}\b'), '[EMAIL]')
        .replaceAll(
            RegExp(r'(?<!\d)(?:\+?\d[\s().-]?){10,13}(?!\d)'), '[PHONE]')
        .replaceAll(RegExp(r'\b\d{4,8}\b'), '[CODE]')
        .replaceAll(RegExp(r'[\r\n\t]+'), ' ')
        .replaceAll(RegExp(r'\s{2,}'), ' ')
        .trim();
    return cleaned.substring(0, cleaned.length.clamp(0, 800).toInt());
  }
}
