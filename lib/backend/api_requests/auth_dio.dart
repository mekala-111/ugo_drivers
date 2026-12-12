import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:http/http.dart' as http;

import '/app_state.dart';
import '/services/local_diagnostic_log.dart';
import 'api_manager.dart';
import 'auth_session_guard.dart';

/// Shared Dio for screens that call the API directly (ride overlay, scan-to-book).
///
/// Previously each call did `Dio()` with a hand-built Bearer header: once the
/// access token expired those calls just failed with 401 (no refresh), so accept /
/// arrive / OTP / ride polling stopped working mid-shift. This instance applies the
/// same policy as ApiManager via AuthSessionGuard:
///  - always sends the CURRENT access token;
///  - 401 → one shared refresh → one retry; server-rejected session → forced logout;
///  - network errors / 5xx / permission 403 → error returned, session kept.
Dio authDio() => _instance ??= _build();
Dio? _instance;

Dio _build() {
  final dio = Dio();
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        // Dio's native header adapter requires scalar strings. A few call sites
        // assemble headers from decoded/config values, which can be Lists in
        // release builds and fail before an HTTP response exists.
        for (final entry in options.headers.entries.toList()) {
          final value = entry.value;
          if (value == null) {
            options.headers.remove(entry.key);
          } else if (value is Iterable) {
            options.headers[entry.key] =
                value.map((v) => v.toString()).join(', ');
          } else if (value is! String) {
            options.headers[entry.key] = value.toString();
          }
        }
        final hasAuth =
            options.headers.keys.any((k) => k.toLowerCase() == 'authorization');
        final token = FFAppState().accessToken;
        if (hasAuth && token.isNotEmpty) {
          options.headers
              .removeWhere((k, _) => k.toLowerCase() == 'authorization');
          options.headers['Authorization'] = 'Bearer $token';
        }
        if (_isRideAction(options)) {
          _logRideRequest('ride_action_request', options);
        }
        handler.next(options);
      },
      onError: (err, handler) async {
        if (_isRideAction(err.requestOptions)) {
          _logRideError(err);
        }
        final res = err.response;
        final status = res?.statusCode ?? 0;
        final authHeader = err.requestOptions.headers.entries
            .firstWhere((e) => e.key.toLowerCase() == 'authorization',
                orElse: () => const MapEntry('', null))
            .value
            ?.toString();
        final requestToken = (authHeader != null &&
                authHeader.toLowerCase().startsWith('bearer '))
            ? authHeader.substring(7).trim()
            : null;
        if (res == null ||
            requestToken == null ||
            requestToken.isEmpty ||
            (status != 401 && status != 403)) {
          return handler.next(err);
        }
        final alreadyRetried = err.requestOptions.extra['authRetried'] == true;
        final retryToken = await ApiManager.handleAuthFailure(
          status: status,
          body: res.data,
          requestToken: requestToken,
          alreadyRetried: alreadyRetried,
        );
        if (retryToken == null) return handler.next(err);
        try {
          final opts = err.requestOptions;
          opts.headers
              .removeWhere((k, _) => k.toLowerCase() == 'authorization');
          opts.headers['Authorization'] = 'Bearer $retryToken';
          opts.extra['authRetried'] = true;
          final retried = await dio.fetch(opts);
          return handler.resolve(retried);
        } on DioException catch (e) {
          return handler.next(e);
        }
      },
      onResponse: (response, handler) {
        if (_isRideAction(response.requestOptions)) {
          unawaited(LocalDiagnosticLog.instance.event(
            'ride_action_response',
            fields: {
              'method': response.requestOptions.method,
              'path': response.requestOptions.path,
              'http_status': response.statusCode,
              'response_type': response.data.runtimeType,
              'response_keys': _mapKeys(response.data),
              'content_type':
                  _headerTypes(response.headers.map)['content-type'],
            },
          ));
        }
        handler.next(response);
      },
    ),
  );
  return dio;
}

/// The ride status endpoint has failed in release builds with a dynamic
/// List-to-String TypeError before an HTTP response. Route its small JSON
/// state changes through package:http to bypass the failing Dio transport path.
Future<http.Response> authHttpPostJson(
  String url,
  Map<String, Object?> body, {
  String diagnosticName = 'ride_action',
}) =>
    _authHttpRequest('POST', url, body, diagnosticName: diagnosticName);

Future<http.Response> authHttpGet(
  String url, {
  String diagnosticName = 'ride_action',
}) =>
    _authHttpRequest('GET', url, null, diagnosticName: diagnosticName);

Future<http.Response> _authHttpRequest(
  String method,
  String url,
  Map<String, Object?>? body, {
  required String diagnosticName,
}) async {
  final uri = Uri.parse(url);
  final initialToken = FFAppState().accessToken;
  final response = await _sendHttpRequest(
    method,
    uri,
    body,
    initialToken,
    diagnosticName: diagnosticName,
  );

  if ((response.statusCode == 401 || response.statusCode == 403) &&
      initialToken.isNotEmpty) {
    final refreshedToken = await ApiManager.handleAuthFailure(
      status: response.statusCode,
      body: _decodeHttpBody(response.body),
      requestToken: initialToken,
      alreadyRetried: false,
    );
    if (refreshedToken != null && refreshedToken.isNotEmpty) {
      return _sendHttpRequest(
        method,
        uri,
        body,
        refreshedToken,
        diagnosticName: diagnosticName,
        retry: true,
      );
    }
  }
  return response;
}

Future<http.Response> _sendHttpRequest(
  String method,
  Uri uri,
  Map<String, Object?>? body,
  String token, {
  required String diagnosticName,
  bool retry = false,
}) async {
  final headers = <String, String>{
    'Accept': 'application/json',
    ...AuthSessionGuard.extraHeaders(),
  };
  if (body != null) headers['Content-Type'] = 'application/json';
  if (token.isNotEmpty) headers['Authorization'] = 'Bearer $token';

  await LocalDiagnosticLog.instance.event('${diagnosticName}_request', fields: {
    'method': method,
    'host': uri.host,
    'path': uri.path,
    'retry': retry,
    'has_auth_token': token.isNotEmpty,
    'header_types': {for (final entry in headers.entries) entry.key: 'String'},
    'request_keys': body?.keys.toList() ?? const <String>[],
    'request_value_types': body?.entries
            .map((entry) => '${entry.key}:${entry.value.runtimeType}')
            .toList() ??
        const <String>[],
  });

  try {
    final request = method == 'POST'
        ? http.post(uri, headers: headers, body: jsonEncode(body))
        : http.get(uri, headers: headers);
    final response = await request.timeout(const Duration(seconds: 20));
    await LocalDiagnosticLog.instance
        .event('${diagnosticName}_response', fields: {
      'method': method,
      'host': uri.host,
      'path': uri.path,
      'retry': retry,
      'http_status': response.statusCode,
      'response_type': _decodeHttpBody(response.body).runtimeType,
    });
    return response;
  } catch (error, stack) {
    await LocalDiagnosticLog.instance.error(
      '${diagnosticName}_transport_error',
      error: error,
      stack: stack,
      fields: {
        'method': method,
        'host': uri.host,
        'path': uri.path,
        'retry': retry,
        'has_auth_token': token.isNotEmpty,
        'header_types': {
          for (final entry in headers.entries) entry.key: 'String'
        },
      },
    );
    rethrow;
  }
}

dynamic _decodeHttpBody(String body) {
  try {
    return jsonDecode(body);
  } catch (_) {
    return body;
  }
}

bool _isRideAction(RequestOptions options) {
  final path = options.path.toLowerCase();
  return path.endsWith('/api/drivers/update-ride-status') ||
      path.endsWith('/api/rides/verify-otp');
}

void _logRideRequest(String eventName, RequestOptions options) {
  final uri = Uri.tryParse(options.uri.toString());
  unawaited(LocalDiagnosticLog.instance.event(eventName, fields: {
    'method': options.method,
    'host': uri?.host ?? 'unknown',
    'path': options.path,
    'content_type': options.contentType,
    'request_type': options.data.runtimeType,
    'request_keys': _mapKeys(options.data),
    'request_value_types': _mapValueTypes(options.data),
    'header_keys': options.headers.keys.toList(),
    'header_value_types': _headerTypes(options.headers),
  }));
}

void _logRideError(DioException error) {
  final options = error.requestOptions;
  final uri = Uri.tryParse(options.uri.toString());
  final response = error.response;
  unawaited(LocalDiagnosticLog.instance.error(
    'ride_action_dio_error',
    error: error,
    stack: error.stackTrace,
    fields: {
      'method': options.method,
      'host': uri?.host ?? 'unknown',
      'path': options.path,
      'dio_type': error.type.name,
      'dio_message': error.message,
      'cause_type': error.error?.runtimeType,
      'http_status': response?.statusCode ?? 'no_response',
      'response_type': response?.data.runtimeType,
      'response_keys': _mapKeys(response?.data),
      'response_value_types': _mapValueTypes(response?.data),
      'response_header_types': _headerTypes(response?.headers.map ?? const {}),
      'request_type': options.data.runtimeType,
      'request_keys': _mapKeys(options.data),
      'request_value_types': _mapValueTypes(options.data),
      'request_header_types': _headerTypes(options.headers),
    },
  ));
}

Object _mapKeys(Object? value) =>
    value is Map ? value.keys.map((key) => key.toString()).toList() : 'not_map';

Object _mapValueTypes(Object? value) => value is Map
    ? value.entries
        .map((entry) => '${entry.key}:${entry.value.runtimeType}')
        .toList()
    : 'not_map';

Map<String, Object?> _headerTypes(Map<String, dynamic> headers) => {
      for (final entry in headers.entries)
        entry.key.toLowerCase(): entry.value.runtimeType.toString(),
    };
