import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint, kDebugMode;
import 'package:socket_io_client/socket_io_client.dart' as io;

import '/config.dart';
import '/backend/api_requests/api_manager.dart';
import '/services/local_diagnostic_log.dart';

/// Singleton Socket.IO client for driver home: dispatch rooms, ride updates, chat banners.
///
/// Survives the same lifecycle as the logged-in session. [dispose] when HomeController
/// disposes (logout / leave home). On access-token refresh, call [reconnectWithLatestToken]
/// so the handshake uses the new JWT (session id / expiry).
class DriverRealtimeSocketService {
  DriverRealtimeSocketService._();
  static final DriverRealtimeSocketService instance =
      DriverRealtimeSocketService._();

  io.Socket? _socket;
  DriverSocketCallbacks? _callbacks;
  String _authToken = '';
  Timer? _deferredWatchTimer;

  /// True once this socket instance has connected; a later connect is a *re*connect
  /// (network back after a drop) and triggers [DriverSocketCallbacks.onReconnected].
  bool _hasConnectedOnce = false;

  io.Socket? get rawSocket => _socket;
  bool get isConnected => _socket?.connected ?? false;

  void _log(String msg) {
    if (kDebugMode) debugPrint('[DriverSocket] $msg');
  }

  static String _stripBearer(String t) {
    var s = t.trim();
    if (s.toLowerCase().startsWith('bearer ')) {
      s = s.substring(7).trim();
    }
    return s;
  }

  /// Connect with current JWT, attach listeners once per socket instance, join driver room.
  void connect(DriverSocketCallbacks callbacks) {
    _callbacks = callbacks;
    final token = _stripBearer(callbacks.accessTokenProvider());
    if (token.isEmpty) {
      _log('connect skipped: empty token');
      return;
    }
    _authToken = token;

    _disposeSocketInternal(clearCallbacks: false);
    _hasConnectedOnce = false;

    _socket = io.io(
      Config.socketUrl,
      io.OptionBuilder()
          .setPath(Config.socketPath)
          .setTransports(['websocket', 'polling'])
          .setTimeout(20000)
          .enableReconnection()
          // Never give up: a 10-attempt cap left drivers deaf to ride requests after
          // ~1.5 min without network until the app was reopened. Backoff stays 1–10 s,
          // so a reconnect lands within ~10 s of the network coming back.
          .setReconnectionAttempts(double.infinity)
          .setReconnectionDelay(1000)
          .setReconnectionDelayMax(10000)
          .disableAutoConnect()
          .enableForceNew()
          .setAuth({'token': _authToken})
          .build(),
    );
    // Read the token on every (re)connect so automatic reconnects after a refresh
    // never present an expired token.
    _socket!.auth = (cb) {
      final provided = _callbacks?.accessTokenProvider();
      final t = provided != null ? _stripBearer(provided) : '';
      cb({'token': t.isNotEmpty ? t : _authToken});
    };

    _attachCoreListeners();
    _attachRideListeners();

    _socket!.connect();
    _log('connect() issued');
  }

  void _attachCoreListeners() {
    final s = _socket!;

    s.onConnect((_) {
      _log('CONNECTED id=${s.id}');
      unawaited(LocalDiagnosticLog.instance.event('socket_connected'));
      _emitWatchEntityWithRetry(reason: 'onConnect');
      // Fires for automatic reconnects too (socket_io_client emits connect on each).
      // After a drop, events sent while we were away are lost: let the controller
      // re-sync ride/online state and push a fresh location.
      if (_hasConnectedOnce) {
        final cb = _callbacks;
        if (cb != null && !cb.isDisposed()) {
          try {
            cb.onReconnected?.call();
          } catch (e) {
            _log('onReconnected error: $e');
          }
        }
      }
      _hasConnectedOnce = true;
    });

    s.onReconnect((_) {
      _log('RECONNECTED id=${s.id}');
      unawaited(LocalDiagnosticLog.instance.event('socket_reconnected'));
      _emitWatchEntityWithRetry(reason: 'onReconnect');
    });

    s.io.on('reconnect_attempt', (data) {
      _log('reconnect_attempt $data');
    });
    s.io.on('reconnect', (data) {
      _log('io.reconnect $data');
    });
    s.io.on('reconnect_error', (data) {
      _log('reconnect_error $data');
    });

    s.onConnectError((dynamic e) {
      _log('connect_error $e');
      unawaited(LocalDiagnosticLog.instance.error(
        'socket_connect_failed',
        error: e is Object ? e : null,
      ));
      _handleHandshakeRejection(e);
    });

    s.onDisconnect((dynamic reason) {
      _log('DISCONNECT reason=$reason');
      unawaited(LocalDiagnosticLog.instance.event(
        'socket_disconnected',
        fields: {'reason': reason?.toString() ?? 'unknown'},
      ));
    });

    s.on('connect_timeout', (dynamic d) {
      _log('connect_timeout $d');
    });
  }

  void _emitWatchEntityWithRetry({required String reason}) {
    _deferredWatchTimer?.cancel();
    _emitWatchEntityOnce(reason: reason);
    // Same pattern as ride chat: server sometimes misses the first join right after connect.
    _deferredWatchTimer = Timer(const Duration(milliseconds: 450), () {
      if (_socket?.connected == true) {
        _emitWatchEntityOnce(reason: '$reason+delayed');
      }
    });
  }

  void _emitWatchEntityOnce({required String reason}) {
    final cb = _callbacks;
    if (cb == null || cb.isDisposed()) return;
    final s = _socket;
    if (s == null || !s.connected) {
      _log('watch_entity skip (not connected) $reason');
      return;
    }
    var token = _stripBearer(cb.accessTokenProvider());
    if (token.isEmpty) {
      _log('watch_entity skip (no token) $reason');
      return;
    }
    final driverId = cb.driverIdProvider();
    if (driverId <= 0) {
      _log('watch_entity skip (driverId=$driverId) $reason');
      return;
    }
    try {
      s.emit('watch_entity', {'type': 'driver', 'id': driverId});
      s.emit('driver_socket_ready', {
        'driver_id': driverId,
        'driverId': driverId,
        'reason': reason,
      });
      _log('watch_entity + driver_socket_ready driver=$driverId ($reason)');
    } catch (e) {
      _log('watch_entity error: $e');
    }
  }

  /// Re-register with server (app resume, token refresh, manual).
  void emitWatchEntity({String reason = 'manual'}) {
    _emitWatchEntityWithRetry(reason: reason);
  }

  void _attachRideListeners() {
    final s = _socket!;
    final cb = _callbacks!;

    void Function(dynamic) guard(void Function(dynamic) fn) {
      return (dynamic data) {
        if (cb.isDisposed()) return;
        fn(data);
      };
    }

    s.off('driver_rides');
    s.off('ride_updated');
    s.off('ride_expired');
    s.off('ride_location_updated');
    s.off('ride_taken');
    s.off('ride_assigned');
    s.off('driver_updated');
    s.off('driver_profile_updated');
    s.off('kyc_status_updated');
    s.off('receive_ride_message');
    s.off('chat_message');
    s.off('watch_entity_ack');
    s.off('driver_auto_offline');

    s.on('driver_rides', guard((data) {
      unawaited(
          LocalDiagnosticLog.instance.event('socket_driver_rides_received'));
      cb.onSocketRideData(data);
    }));
    s.on(
      'ride_updated',
      guard((data) {
        if (kDebugMode) debugPrint('🔔 Socket ride_updated event: $data');
        unawaited(
            LocalDiagnosticLog.instance.event('socket_ride_updated_received'));
        cb.onSocketRideData(data);
      }),
    );

    s.on('ride_expired', guard((data) {
      if (kDebugMode) debugPrint('🔔 Socket ride_expired event: $data');
      unawaited(
          LocalDiagnosticLog.instance.event('socket_ride_expired_received'));
      if (data is! Map) return;
      final d = Map<String, dynamic>.from(Map.from(data));
      final rideId = d['ride_id'] ?? d['rideId'];
      if (rideId != null) {
        cb.onSocketRideData({
          'id': rideId,
          'ride_status': 'EXPIRED',
          'replaced_by_ride_id': d['replaced_by_ride_id'],
        });
      }
    }));

    s.on('ride_location_updated', guard(_wrapRideLocationUpdated(cb)));

    s.on('ride_taken', guard(_wrapRideTaken(cb)));
    s.on('ride_assigned', guard(_wrapRideTaken(cb)));

    s.on('driver_updated', guard(_wrapDriverUpdate(cb)));
    s.on('driver_profile_updated', guard(_wrapDriverUpdate(cb)));
    s.on('kyc_status_updated', guard(_wrapDriverUpdate(cb)));

    s.on('receive_ride_message', guard(cb.onRideChatMessage));
    s.on('chat_message', guard(cb.onRideChatMessage));

    s.on('watch_entity_ack', guard((dynamic d) => _log('watch_entity_ack $d')));

    // Backend stale-driver sweep took this captain offline (no location for N minutes).
    // Deliberately separate from driver_updated, which drives KYC routing.
    s.on('driver_auto_offline', guard((dynamic d) {
      _log('driver_auto_offline $d');
      final m = d is Map
          ? Map<String, dynamic>.from(Map.from(d))
          : <String, dynamic>{};
      cb.onServerAutoOffline?.call(m);
    }));
  }

  void Function(dynamic) _wrapRideLocationUpdated(DriverSocketCallbacks cb) {
    return (dynamic data) {
      if (data is! Map) return;
      cb.onRideLocationUpdated(Map<String, dynamic>.from(Map.from(data)));
    };
  }

  void Function(dynamic) _wrapRideTaken(DriverSocketCallbacks cb) {
    return (dynamic data) {
      if (data is! Map) return;
      final d = Map<String, dynamic>.from(Map.from(data));
      final rideId = d['ride_id'] ?? d['rideId'];
      final otherDriverId = d['driver_id'];
      final myId = cb.driverIdProvider();
      if (rideId != null && otherDriverId != null && otherDriverId != myId) {
        cb.onSocketRideData({
          'id': rideId,
          'driver_id': otherDriverId,
          'ride_status': 'ACCEPTED',
        });
      }
    };
  }

  void Function(dynamic) _wrapDriverUpdate(DriverSocketCallbacks cb) {
    return (dynamic data) {
      if (data is! Map) return;
      cb.onDriverProfileSocketUpdate(Map<String, dynamic>.from(Map.from(data)));
    };
  }

  /// Live GPS during active ride (same payload as HomeController).
  void emitDriverLocation(Map<String, dynamic> payload) {
    try {
      if (_socket != null && _socket!.connected) {
        _socket!.emit('driver_location', payload);
      }
    } catch (e) {
      _log('emitDriverLocation error: $e');
    }
  }

  void emitSubscribeRideChat(int rideId) {
    try {
      if (_socket != null && _socket!.connected) {
        _socket!.emit('subscribe_ride_chat', {
          'rideId': rideId,
          'ride_id': rideId,
        });
      }
    } catch (e) {
      _log('subscribe_ride_chat error: $e');
    }
  }

  void emitUnsubscribeRideChat(int rideId) {
    try {
      if (_socket != null && _socket!.connected) {
        _socket!.emit('unsubscribe_ride_chat', {
          'rideId': rideId,
          'ride_id': rideId,
        });
      }
    } catch (e) {
      _log('unsubscribe_ride_chat error: $e');
    }
  }

  /// Server auth middleware rejections stop socket.io's auto-reconnect, so act on
  /// the code (backend utils/authErrors): TOKEN_EXPIRED/INVALID → shared refresh
  /// (onAccessTokenRefreshed then calls [reconnectWithLatestToken]); session-ending
  /// codes → app-wide forced logout; inactive KYC / transient → nothing.
  void _handleHandshakeRejection(dynamic e) {
    String? code;
    if (e is Map) {
      final data = e['data'];
      if (data is Map && data['code'] != null) code = data['code'].toString();
    }
    if (code == null) return;
    final token = _stripBearer(_callbacks?.accessTokenProvider() ?? _authToken);
    if (token.isEmpty) return;
    _log('handshake rejected: $code');
    unawaited(ApiManager.handleAuthFailure(
      status:
          code == 'ACCOUNT_BLOCKED' || code == 'ACCOUNT_INACTIVE' ? 403 : 401,
      body: {'code': code},
      requestToken: token,
      alreadyRetried: false,
    )); // any successful refresh fires onAccessTokenRefreshed → reconnectWithLatestToken
  }

  /// After silent JWT refresh — old handshake auth is stale for the next reconnect.
  void reconnectWithLatestToken() {
    final cb = _callbacks;
    if (cb == null || cb.isDisposed()) return;
    final t = _stripBearer(cb.accessTokenProvider());
    if (t.isEmpty) return;
    _authToken = t;
    _log('reconnectWithLatestToken: recycling socket');
    connect(cb);
  }

  void reconnectIfDisconnected() {
    final s = _socket;
    if (s == null) return;
    if (!s.connected) {
      _log('reconnectIfDisconnected: calling connect()');
      s.connect();
    } else {
      emitWatchEntity(reason: 'reconnectIfDisconnected');
    }
  }

  void _disposeSocketInternal({required bool clearCallbacks}) {
    _deferredWatchTimer?.cancel();
    _deferredWatchTimer = null;
    try {
      _socket?.dispose();
    } catch (_) {}
    _socket = null;
    if (clearCallbacks) _callbacks = null;
  }

  /// Home disposed or logout.
  void dispose() {
    _disposeSocketInternal(clearCallbacks: true);
    _log('dispose()');
  }
}

/// Callback bundle from [HomeController] (must stay in sync with token / driver id).
class DriverSocketCallbacks {
  DriverSocketCallbacks({
    required this.accessTokenProvider,
    required this.driverIdProvider,
    required this.isDisposed,
    required this.onSocketRideData,
    required this.onRideLocationUpdated,
    required this.onRideChatMessage,
    required this.onDriverProfileSocketUpdate,
    this.onReconnected,
    this.onServerAutoOffline,
  });

  final String Function() accessTokenProvider;
  final int Function() driverIdProvider;
  final bool Function() isDisposed;
  final void Function(dynamic data) onSocketRideData;
  final void Function(Map<String, dynamic> data) onRideLocationUpdated;
  final void Function(dynamic raw) onRideChatMessage;
  final void Function(Map<String, dynamic> data) onDriverProfileSocketUpdate;

  /// Socket came back after a disconnect (network restored / server restart).
  final void Function()? onReconnected;

  /// Server marked the driver offline (`driver_auto_offline`).
  final void Function(Map<String, dynamic> data)? onServerAutoOffline;
}
