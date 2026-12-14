import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Local diagnostic-file logging has been retired. Remove logs created by
/// earlier app versions and keep existing call sites harmless during rollout.
class LocalDiagnosticLog {
  LocalDiagnosticLog._();

  static final LocalDiagnosticLog instance = LocalDiagnosticLog._();

  Future<void> initialize() async {
    try {
      final support = await getApplicationSupportDirectory();
      final directory = Directory('${support.path}/diagnostics');
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    } catch (_) {
      // Log cleanup must never block app startup.
    }
  }

  Future<void> event(String name, {Map<String, Object?> fields = const {}}) async {}

  Future<void> error(
    String name, {
    Object? error,
    StackTrace? stack,
    Map<String, Object?> fields = const {},
  }) async {}

  Future<void> shareRecentLogs() async {}
}
