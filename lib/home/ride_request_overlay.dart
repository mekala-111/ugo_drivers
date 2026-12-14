import 'package:flutter/foundation.dart' show debugPrint, kDebugMode;
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import '/services/local_diagnostic_log.dart';
import 'package:flutter/material.dart';
import 'package:dio/dio.dart';
import '/backend/api_requests/auth_dio.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:geolocator/geolocator.dart';
import 'package:ugo_driver/backend/api_requests/api_calls.dart';
import 'package:ugo_driver/services/voice_service.dart';
import 'package:ugo_driver/services/ride_notification_service.dart';
import 'package:ugo_driver/services/floating_bubble_service.dart';
import 'package:ugo_driver/services/ride_alert_audio_service.dart';
import 'package:ugo_driver/services/route_distance_service.dart';
import 'package:ugo_driver/home/ride_request_model.dart';
import 'package:ugo_driver/ride_chat/ride_chat_widget.dart';
import '../models/ride_status.dart';
import '../models/payment_mode.dart';
import 'dart:async';

// Import your components
import '../components/active_ride_card.dart';
import '../components/new_request_card.dart';
import '../components/start_ride_card.dart';
import '../components/otp_screen.dart';
import '../components/complete_ride_overlay.dart';
import '../components/review_screen.dart';
import '../components/cancel_ride_sheet.dart';
import '../components/cash_payment_screen.dart';

import '/flutter_flow/flutter_flow_util.dart';
import '/config.dart';
import 'package:provider/provider.dart';
import '../providers/ride_provider.dart';

class RideRequestOverlay extends StatefulWidget {
  final LatLng? driverLocation;
  // ✅ ADDED: Callback to notify HomeWidget when ride is fully finished
  final VoidCallback? onRideComplete;

  /// True while cash collection / rating UI is covering the map — hide home chrome (e.g. incentives).
  /// Valid on startup: if active_ride_id exists but fetch fails (404), unlock the UI.
  final VoidCallback? onGhostRideCleared;

  /// Callback to notify HomeWidget whether to suppress the incentive tracker (e.g. during cash collection).
  final ValueChanged<bool>? onPostRideIncentiveSuppress;
  final Future<void> Function()? onRecenter;

  const RideRequestOverlay({
    super.key,
    this.driverLocation,
    this.onRideComplete,
    this.onGhostRideCleared,
    this.onPostRideIncentiveSuppress,
    this.onRecenter,
  });

  @override
  RideRequestOverlayState createState() => RideRequestOverlayState();
}

class _RideStatusHttpException implements Exception {
  const _RideStatusHttpException(this.statusCode, this.body);

  final int statusCode;
  final dynamic body;
}

class RideRequestOverlayState extends State<RideRequestOverlay>
    with WidgetsBindingObserver {
  final List<RideRequest> _activeRequests = [];
  final Map<int, int> _waitTimers = {};
  final Set<int> _showOtpOverlay = {};
  final Set<int> _verifyingOtpRides = {};
  final Set<int> _paymentPendingRides = {};
  int? _cashCollectedForRideId;
  final Map<int, List<TextEditingController>> _otpControllers = {};
  final PageController _requestPageController =
      PageController(viewportFraction: 0.94);

  /// Current page when multiple SEARCHING rides are shown (0-based).
  int _multiRequestPageIndex = 0;

  bool _matchesDriverVehicle(RideRequest ride) {
    // Prefer admin vehicle id match when available.
    final driverVehicleId = FFAppState().adminVehicleId;
    if (driverVehicleId > 0 && ride.vehicleTypeId != null) {
      return driverVehicleId == ride.vehicleTypeId;
    }

    // Fallback to string-based vehicle type match.
    final driverType = (FFAppState().selectvehicle.isNotEmpty
            ? FFAppState().selectvehicle
            : FFAppState().vehicleType)
        .toString()
        .trim()
        .toLowerCase();
    final rideType = (ride.vehicleType ?? '').toString().trim().toLowerCase();
    if (driverType.isEmpty || rideType.isEmpty) {
      return true; // don't block if missing
    }
    return driverType == rideType;
  }

  /// Returns false if ride is in a different zone (city) than driver's preferred city.
  /// When zone changes, driver should not receive ride requests outside their zone.
  bool _matchesDriverZone(RideRequest ride) {
    final preferredCityId = FFAppState().preferredCityId;
    if (preferredCityId <= 0) return true; // no preferred city set, allow all
    final ridePickupCityId = ride.pickupCityId;
    if (ridePickupCityId == null) {
      return true; // backend didn't send city, allow
    }
    return ridePickupCityId == preferredCityId;
  }

  AudioPlayer? _audioPlayer;
  bool _isAlerting = false;
  int _alertSessionId = 0;
  bool _isDisposed = false;
  Timer? _tickTimer;
  Timer?
      _searchingPollTimer; // Rapido-style: poll to remove when another driver accepts
  bool _isAcceptingRide = false;
  bool _isCompletingRide = false;
  bool _isCancellingRide = false;
  bool _isAppInForeground = true;
  bool _lastPostRideIncentiveSuppress = false;

  /// Locally rejected ride IDs (this driver pressed decline/ignore).
  /// Used so a single decline — either from the overlay or in-app —
  /// is enough to suppress further prompts for the same ride.
  final Set<int> _locallyRejectedRideIds = {};

  void _notifyPostRideIncentiveSuppress(bool suppress) {
    if (_lastPostRideIncentiveSuppress == suppress) return;
    _lastPostRideIncentiveSuppress = suppress;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_isDisposed || !mounted) return;
      widget.onPostRideIncentiveSuppress?.call(suppress);
    });
  }

  bool get _driverHasActiveRideLock {
    final lockedStatuses = {
      RideStatus.accepted,
      RideStatus.arrived,
      RideStatus.started,
      RideStatus.onTrip,
    };
    // Lock only from live in-memory ride states, not from a stale persisted ID.
    return _activeRequests.any((ride) => lockedStatuses.contains(ride.status));
  }

  Future<bool> _hasConfirmedServerActiveRideLock() async {
    const lockedStatuses = {'ACCEPTED', 'ARRIVED', 'STARTED', 'ONTRIP'};
    try {
      final res = await DriverIdfetchCall.call(
        id: FFAppState().driverid,
        token: FFAppState().accessToken,
      );
      if (res.succeeded != true) return _driverHasActiveRideLock;

      final activeRideIdRaw =
          getJsonField(res.jsonBody, r'$.data.active_ride_id') ??
              getJsonField(res.jsonBody, r'$.data.current_ride_id') ??
              getJsonField(res.jsonBody, r'$.data.ride_id');
      final activeRideStatusRaw =
          getJsonField(res.jsonBody, r'$.data.active_ride_status') ??
              getJsonField(res.jsonBody, r'$.data.current_ride_status') ??
              getJsonField(res.jsonBody, r'$.data.ride_status');

      final activeRideId = int.tryParse('${activeRideIdRaw ?? ''}') ?? 0;
      final activeRideStatus = '${activeRideStatusRaw ?? ''}'.toUpperCase();
      final hasLock =
          activeRideId > 0 || lockedStatuses.contains(activeRideStatus);

      if (!hasLock) {
        FFAppState().activeRideId = 0;
        FFAppState().activeRideStatus = '';
      } else {
        if (activeRideId > 0) FFAppState().activeRideId = activeRideId;
        if (activeRideStatus.isNotEmpty) {
          FFAppState().activeRideStatus = activeRideStatus;
        }
      }
      return hasLock || _driverHasActiveRideLock;
    } catch (_) {
      return _driverHasActiveRideLock;
    }
  }

  // ✅ Track completed incentives to detect newly completed ones
  final Set<int> _completedIncentiveIds = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _startTickTimer();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _isAppInForeground = state == AppLifecycleState.resumed;
  }

  @override
  void dispose() {
    _isDisposed = true;
    final cb = widget.onPostRideIncentiveSuppress;
    if (cb != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => cb(false));
    }
    WidgetsBinding.instance.removeObserver(this);
    _tickTimer?.cancel();
    _searchingPollTimer?.cancel();
    _stopAlert();
    unawaited(_disposeAlertAudio());
    _requestPageController.dispose();
    for (var list in _otpControllers.values) {
      for (var c in list) {
        c.dispose();
      }
    }
    super.dispose();
  }

  Future<void> handleNewRide(Map<String, dynamic> rawData) async {
    try {
      final updatedRide = RideRequest.fromJson(rawData);
      if (kDebugMode) {
        debugPrint(
            'UGO_RIDE: handleNewRide id=${updatedRide.id} status=${updatedRide.status.value} (raw=${rawData['ride_status']})');
      }
      if (!mounted) return;
      bool shouldShowFloatingRide = false;

      final RideStatus status = updatedRide.status;
      final activeRideId = FFAppState().activeRideId;

      // Fast-fail: ignore unknown statuses to prevent UI state corruption
      if (status == RideStatus.unknown) {
        if (_activeRequests.isEmpty) widget.onGhostRideCleared?.call();
        return;
      }

      // If this driver already declined/ignored this ride locally, do not
      // surface it again as a SEARCHING request (overlay or in-app).
      if (status == RideStatus.searching &&
          (_locallyRejectedRideIds.contains(updatedRide.id) ||
              FFAppState().isSessionDeclinedRide(updatedRide.id))) {
        if (_activeRequests.isEmpty) widget.onGhostRideCleared?.call();
        return;
      }

      final int myDriverId = FFAppState().driverid;
      final int? rideDriverId = updatedRide.driverId;

      // Remove if cancelled, rejected, expired (superseded by retry), or completed by another driver
      if (status == RideStatus.cancelled ||
          status == RideStatus.rejected ||
          status == RideStatus.expired) {
        final isCurrentlyVisible =
            _activeRequests.any((r) => r.id == updatedRide.id);

        if (updatedRide.id == activeRideId) {
          // ✅ Full refresh: re-fetch profile and clear map if our main ride was cancelled/completed
          widget.onRideComplete?.call();
        }

        // ✅ Rapido-smooth feedback: notify driver if a ride they were looking at vanished
        if (isCurrentlyVisible && mounted) {
          final isExternalAction =
              !_locallyRejectedRideIds.contains(updatedRide.id);
          if (isExternalAction) {
            String message = 'Ride no longer available';
            if (status == RideStatus.cancelled) message = 'Ride was cancelled';

            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text(message),
              duration: const Duration(seconds: 2),
              backgroundColor: status == RideStatus.cancelled
                  ? Colors.redAccent
                  : Colors.orange,
            ));
          }
        }

        removeRideById(updatedRide.id);
        return;
      }

      // Rapido-style: Remove if another driver accepted or is already servicing this ride
      final takenByOther = rideDriverId != null &&
          rideDriverId != 0 &&
          rideDriverId != myDriverId &&
          status != RideStatus.searching &&
          status != RideStatus.unknown;

      if (takenByOther) {
        removeRideById(updatedRide.id);
        return;
      }

      final index = _activeRequests.indexWhere((r) => r.id == updatedRide.id);

      if (index != -1) {
        if (!mounted) return;
        setState(() {
          _activeRequests[index] = updatedRide;
          if (status == RideStatus.completed) {
            _paymentPendingRides.add(updatedRide.id);
          }
          if (status == RideStatus.arrived &&
              !_waitTimers.containsKey(updatedRide.id)) {
            _waitTimers[updatedRide.id] = 0;
          }
        });
      } else {
        // Active ride lock: never allow additional SEARCHING rides while one is ongoing.
        if (status == RideStatus.searching && _driverHasActiveRideLock) {
          if (_activeRequests.isEmpty) widget.onGhostRideCleared?.call();
          return;
        }

        // Uber-style exclusive ringing: never allow a new SEARCHING ride if one is already ringing.
        if (status == RideStatus.searching &&
            _activeRequests.any((r) => r.status == RideStatus.searching)) {
          // No cleanup call here because we already have an active searching ride
          return;
        }

        if (activeRideId != 0 &&
            updatedRide.id != activeRideId &&
            status != RideStatus.completed &&
            status != RideStatus.cancelled &&
            status != RideStatus.rejected) {
          if (_activeRequests.isEmpty) widget.onGhostRideCleared?.call();
          return;
        }

        // Vehicle type filter: only show rides matching driver's vehicle
        if (status == RideStatus.searching &&
            !_matchesDriverVehicle(updatedRide)) {
          if (_activeRequests.isEmpty) widget.onGhostRideCleared?.call();
          return;
        }

        // Zone filter: only show rides in driver's preferred city (when zone changes, don't get ride requests)
        if (status == RideStatus.searching &&
            !_matchesDriverZone(updatedRide)) {
          if (_activeRequests.isEmpty) widget.onGhostRideCleared?.call();
          return;
        }

        // Distance filter: only show rides if driver is within 3km of pickup
        if (status == RideStatus.searching && widget.driverLocation != null) {
          final distanceMeters = Geolocator.distanceBetween(
            widget.driverLocation!.latitude,
            widget.driverLocation!.longitude,
            updatedRide.pickupLat,
            updatedRide.pickupLng,
          );
          if (distanceMeters > 3000) {
            if (kDebugMode) {
              debugPrint(
                  'UGO_FILTER: Ride ${updatedRide.id} ignored (too far: ${(distanceMeters / 1000).toStringAsFixed(1)}km)');
            }
            // ✅ Fix: If we ignore a ride and have nothing else, clear the "SEARCHING" ghost status
            if (_activeRequests.isEmpty) {
              widget.onGhostRideCleared?.call();
            }
            return;
          }
        }

        if (!mounted) return;
        setState(() {
          final validStatuses = [
            RideStatus.searching,
            RideStatus.accepted,
            RideStatus.arrived,
            RideStatus.started,
            RideStatus.onTrip,
            RideStatus.pickedUp,
            RideStatus.inProgress,
            RideStatus.driverAssigned,
            RideStatus.qrScanned,
            RideStatus.fetching,
            RideStatus.completed,
          ];
          if (validStatuses.contains(status)) {
            _activeRequests.add(updatedRide);
            if (status == RideStatus.searching) {
              _startAlert(ride: updatedRide);
              _startSearchingPoll(); // Rapido-style: poll to detect when another driver accepts
              RideNotificationService().onNewRideFromSocket(
                rideId: updatedRide.id,
                isAppInForeground: _isAppInForeground,
                estimatedFare: updatedRide.estimatedFare,
                distance: updatedRide.distance,
              );
              shouldShowFloatingRide = !_isAppInForeground;
            }
            if (status != RideStatus.searching) {
              FFAppState().activeRideId = updatedRide.id;
            }
          }
        });
        if (shouldShowFloatingRide) {
          final fare = updatedRide.estimatedFare != null
              ? '₹${updatedRide.estimatedFare!.toStringAsFixed(0)}'
              : 'New Ride';
          final pickupDistanceText =
              await _formatRoadPickupDistance(updatedRide);
          final dropDistanceText = await _formatRoadDropDistance(updatedRide);
          await FloatingBubbleService.showRideRequest(
            rideId: updatedRide.id,
            fareText: fare,
            pickupDistanceText: pickupDistanceText,
            dropDistanceText: dropDistanceText,
            pickupText: updatedRide.pickupAddress,
            dropText: updatedRide.dropAddress,
            paymentMethod: updatedRide.rawPaymentMode,
            isPro: updatedRide.bookingMode.toLowerCase() == 'pro',
          );
        }
      }
    } catch (e) {
      if (kDebugMode) debugPrint('Error parsing ride: $e');
    }
  }

  Future<void> _rejectRide(int rideId, {String? reason}) async {
    if (reason == 'request_timeout') {
      _stopAlert();
    }
    final token = FFAppState().accessToken;
    final driverId = FFAppState().driverid;
    if (token.isNotEmpty && driverId > 0) {
      try {
        await RejectRideCall.call(
          token: token,
          rideId: rideId,
          driverId: driverId,
          reason: reason,
        );
      } catch (_) {
        if (kDebugMode) debugPrint('Reject ride API error');
      }
    }
    // Remember that this driver has declined this ride so future SEARCHING
    // updates for the same id are ignored (no second decline prompt).
    _locallyRejectedRideIds.add(rideId);
    FFAppState().rememberSessionDeclinedRide(rideId);
    if (mounted) {
      removeRideById(rideId);
    }
  }

  void removeRideById(int id) {
    if (!mounted) return;

    // ✅ If the ride being removed is the current "locked" ride in state, clear it.
    // This ensures the OnlineDashboard/Bottom panels reappear immediately.
    if (FFAppState().activeRideId == id) {
      FFAppState().activeRideId = 0;
      FFAppState().activeRideStatus = '';
    }

    setState(() {
      _activeRequests.removeWhere((r) => r.id == id);
      _waitTimers.remove(id);
      _showOtpOverlay.remove(id);
      if (_cashCollectedForRideId == id) _cashCollectedForRideId = null;
      if (_otpControllers.containsKey(id)) {
        for (var c in _otpControllers[id]!) {
          c.dispose();
        }
        _otpControllers.remove(id);
      }
    });

    if (_activeRequests.isEmpty) {
      _stopAlert();
      // ✅ Notify HomeWidget that all ride UI is gone so it can clear markers/refresh.
      widget.onGhostRideCleared?.call();
    }

    if (!_isAppInForeground) {
      FloatingBubbleService.hideRideRequest();
    }
  }

  /// Driver → pickup driving distance (Directions/Matrix), like Rapido.
  Future<String> _formatRoadPickupDistance(RideRequest ride) async {
    final driverLoc = widget.driverLocation;
    if (driverLoc == null || ride.pickupLat == 0 || ride.pickupLng == 0) {
      return '--';
    }
    final km = await RouteDistanceService().getDrivingDistanceKm(
      originLat: driverLoc.latitude,
      originLng: driverLoc.longitude,
      destLat: ride.pickupLat,
      destLng: ride.pickupLng,
    );
    if (km != null && km > 0) {
      return '${km.toStringAsFixed(1)} km';
    }
    final meters = Geolocator.distanceBetween(
      driverLoc.latitude,
      driverLoc.longitude,
      ride.pickupLat,
      ride.pickupLng,
    );
    return '${(meters / 1000).toStringAsFixed(1)} km';
  }

  /// Trip leg pickup → drop (matches request card; not driver → drop).
  Future<String> _formatRoadDropDistance(RideRequest ride) async {
    // The backend's route quote is the canonical booked distance shared by
    // rider and driver. Recalculating here could pick a traffic-dependent
    // alternate route and show a different trip length in the driver UI.
    final bookedKm = ride.distance;
    if (bookedKm != null && bookedKm > 0) {
      return '${bookedKm.toStringAsFixed(1)} km';
    }

    if (ride.pickupLat == 0 ||
        ride.pickupLng == 0 ||
        ride.dropLat == 0 ||
        ride.dropLng == 0) {
      return '--';
    }
    final km = await RouteDistanceService().getDrivingDistanceKm(
      originLat: ride.pickupLat,
      originLng: ride.pickupLng,
      destLat: ride.dropLat,
      destLng: ride.dropLng,
    );
    if (km != null && km > 0) {
      return '${km.toStringAsFixed(1)} km';
    }
    final meters = Geolocator.distanceBetween(
      ride.pickupLat,
      ride.pickupLng,
      ride.dropLat,
      ride.dropLng,
    );
    return '${(meters / 1000).toStringAsFixed(1)} km';
  }

  void _startTickTimer() {
    _tickTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) return;
      setState(() {
        _waitTimers.forEach((id, val) {
          _waitTimers[id] = val + 1;
        });
      });
    });
  }

  bool _isAlertSessionActive(int sessionId, {AudioPlayer? audioPlayer}) {
    return _isAlerting &&
        _alertSessionId == sessionId &&
        !_isDisposed &&
        (audioPlayer == null || identical(_audioPlayer, audioPlayer));
  }

  Future<AudioPlayer?> _replaceAlertAudio() async {
    final previousPlayer = _audioPlayer;
    _audioPlayer = null;
    await RideAlertAudioService.safeDisposePlayer(previousPlayer);

    await RideAlertAudioService.stopLingeringAlertAudio();
    if (_isDisposed) return null;

    final audioPlayer = RideAlertAudioService.createPlayer();
    if (_isDisposed) {
      await RideAlertAudioService.safeDisposePlayer(audioPlayer);
      return null;
    }

    _audioPlayer = audioPlayer;
    try {
      await audioPlayer.stop();
    } catch (_) {}
    try {
      await audioPlayer.release();
    } catch (_) {}
    return audioPlayer;
  }

  Future<void> _disposeAlertAudio() async {
    final audioPlayer = _audioPlayer;
    _audioPlayer = null;
    await RideAlertAudioService.safeDisposePlayer(audioPlayer);
    await RideAlertAudioService.stopLingeringAlertAudio();
  }

  void _startAlert({RideRequest? ride}) async {
    final sessionId = ++_alertSessionId;
    _isAlerting = true;
    try {
      await VoiceService().stop();
      await RideNotificationService().cancelRideNotification();
      final audioPlayer = await _replaceAlertAudio();
      if (!_isAlertSessionActive(sessionId, audioPlayer: audioPlayer) ||
          audioPlayer == null) {
        _isAlerting = false;
        return;
      }
      if (ride != null &&
          _isAlertSessionActive(sessionId, audioPlayer: audioPlayer)) {
        for (var i = 0; i < 3; i++) {
          if (!_isAlertSessionActive(sessionId, audioPlayer: audioPlayer)) {
            return;
          }
          await _playAlertOnce(sessionId, audioPlayer);
          if (!_isAlertSessionActive(sessionId, audioPlayer: audioPlayer)) {
            return;
          }
          await VoiceService().speakNewRideAddress(
            pickupLat: ride.pickupLat,
            pickupLng: ride.pickupLng,
            pickupAddress: ride.pickupAddress,
            dropLat: ride.dropLat,
            dropLng: ride.dropLng,
            dropAddress: ride.dropAddress,
            estimatedFare: ride.estimatedFare,
            repeatCount: 1,
          );
          if (!_isAlertSessionActive(sessionId, audioPlayer: audioPlayer)) {
            return;
          }
        }
      }
      if (!_isAlertSessionActive(sessionId, audioPlayer: audioPlayer)) return;
      await audioPlayer.setReleaseMode(ReleaseMode.loop);
      if (!_isAlertSessionActive(sessionId, audioPlayer: audioPlayer)) return;
      await audioPlayer.play(AssetSource('audios/ride_request.mp3'));
    } catch (_) {}
  }

  Future<void> _playAlertOnce(int sessionId, AudioPlayer audioPlayer) async {
    if (!_isAlertSessionActive(sessionId, audioPlayer: audioPlayer)) return;
    try {
      await audioPlayer.stop();
      await audioPlayer.setReleaseMode(ReleaseMode.stop);
      if (!_isAlertSessionActive(sessionId, audioPlayer: audioPlayer)) return;
      await audioPlayer.play(AssetSource('audios/ride_request.mp3'));
      // Use take(1)+listen to avoid "Bad state: No element" when stream
      // completes without emitting (e.g. if player is stopped early)
      await audioPlayer.onPlayerComplete
          .take(1)
          .listen((_) {})
          .asFuture()
          .timeout(const Duration(seconds: 6), onTimeout: () {});
    } catch (_) {}
  }

  void _stopAlert() {
    _isAlerting = false;
    _alertSessionId++;
    unawaited(_stopAlertAudio());
  }

  Future<void> _stopAlertAudio() async {
    try {
      await _disposeAlertAudio();
    } catch (_) {}
    try {
      await RideNotificationService().cancelRideNotification();
    } catch (_) {}
    try {
      await VoiceService().stop();
    } catch (_) {}
  }

  /// Uber flow: exclusive dispatch, do not poll aggressively.
  void _startSearchingPoll() {
    // Disabled to stop "fastest finger first" ripping UI aggressively.
  }

  void _stopSearchingPoll() {
    // Disabled to stop "fastest finger first" ripping UI aggressively.
  }

  Future<void> _pollSearchingRides() async {
    // Disabled to stop "fastest finger first" ripping UI aggressively.
    if (!mounted) return;
    final searchingIds = _activeRequests
        .where((r) => r.status == RideStatus.searching)
        .map((r) => r.id)
        .toList();
    if (searchingIds.isEmpty) {
      _stopSearchingPoll();
      return;
    }
    for (final rideId in searchingIds) {
      try {
        final response = await authDio().get(
          '${Config.baseUrl}/api/rides/$rideId',
          options: Options(
              headers: {'Authorization': 'Bearer ${FFAppState().accessToken}'}),
        );
        if (!mounted) return;
        final data = response.data;
        final rideData = data is Map && data['data'] != null
            ? (data['data'] as Map<String, dynamic>)
            : (data is Map<String, dynamic> ? data : null);
        if (rideData != null) {
          // Keep local state such as bookingMode if the API doesn't return it
          final existing = _activeRequests.firstWhere(
            (r) => r.id == rideId,
            orElse: () => RideRequest.fromJson(rideData),
          );

          final updatedRide = RideRequest.fromJson(rideData).copyWith(
            bookingMode: rideData.containsKey('booking_mode')
                ? rideData['booking_mode']?.toString().toLowerCase() ??
                    existing.bookingMode
                : existing
                    .bookingMode, // Preserve the booking mode from initial socket push if API doesn't return it
          );

          handleNewRide(
              rideData..addAll({'booking_mode': updatedRide.bookingMode}));
        }
      } catch (_) {}
    }
  }

  /// Public: Fetch ride by ID (e.g. when user taps notification from background).
  Future<void> fetchRideById(int rideId) async {
    await _fetchRideFromBackend(rideId);
  }

  Future<void> acceptRideFromBubble(int rideId) async {
    await _acceptRide(rideId);
  }

  Future<void> declineRideFromBubble(int rideId) async {
    await _rejectRide(rideId);
  }

  Future<void> _fetchRideFromBackend(int rideId) async {
    try {
      final response = await authDio().get(
        '${Config.baseUrl}/api/rides/$rideId',
        options: Options(
            headers: {'Authorization': 'Bearer ${FFAppState().accessToken}'}),
      );
      if (response.data['data'] != null) {
        if (kDebugMode) {
          debugPrint('UGO_RIDE: fetched ride data: ${response.data['data']}');
        }
        handleNewRide(response.data['data']);
      }
    } catch (e) {
      if (e is DioException && e.response?.statusCode == 404) {
        FFAppState().activeRideId = 0;
        if (mounted) {
          Provider.of<RideState>(context, listen: false).clearRide();
          widget.onGhostRideCleared?.call();
        }
      }
    }
  }

  /// POST /drivers/accept-ride with a 15 s limit and ONE retry on network errors,
  /// timeouts or 502–504. Safe to repeat: the server answers a repeat accept by the
  /// same driver with "already accepted by this driver" (200), never a second booking.
  /// This also covers the case where the first request succeeded but its reply was lost.
  Future<ApiCallResponse> _callAcceptWithRetry({
    required int rideId,
    required int driverId,
  }) async {
    Future<ApiCallResponse> attempt() => AcceptRideCall.call(
          token: FFAppState().accessToken,
          rideId: rideId,
          driverId: driverId,
        ).timeout(
          const Duration(seconds: 15),
          onTimeout: () => const ApiCallResponse(null, {}, -1),
        );
    bool retryable(ApiCallResponse r) =>
        r.statusCode == -1 || (r.statusCode >= 502 && r.statusCode <= 504);

    var res = await attempt();
    if (retryable(res) && mounted) {
      if (kDebugMode) {
        debugPrint('Accept ride: retrying after HTTP ${res.statusCode}');
      }
      await Future<void>.delayed(const Duration(milliseconds: 800));
      if (mounted) res = await attempt();
    }
    return res;
  }

  Future<void> _acceptRide(int rideId) async {
    _stopAlert();
    if (_isAcceptingRide) return;
    if (!mounted) return;
    if (_driverHasActiveRideLock && FFAppState().activeRideId != rideId) {
      final hasServerLock = await _hasConfirmedServerActiveRideLock();
      if (!hasServerLock) {
        // Stale local lock cleared from server confirmation; continue accept flow.
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Complete your current ride first.'),
            backgroundColor: Colors.red,
          ),
        );
        return;
      }
    }
    setState(() => _isAcceptingRide = true);
    try {
      // Best-effort pre-check: only used to fail fast when the ride is clearly gone.
      // It must never block the accept itself — POST /drivers/accept-ride is atomic
      // on the server and answers "already accepted by another driver" on its own.
      // Previously a dropped connection / proxy 502 on this GET threw and aborted the
      // accept with "Failed to accept ride. Please check your connection."
      Map<String, dynamic>? rideData;
      try {
        final rideCheckRes = await authDio()
            .get(
              '${Config.baseUrl}/api/rides/$rideId',
              options: Options(headers: {
                'Authorization': 'Bearer ${FFAppState().accessToken}'
              }),
            )
            .timeout(const Duration(seconds: 5));
        final raw = rideCheckRes.data;
        if (raw is Map) {
          final inner = raw['data'];
          if (inner is Map) {
            rideData = Map<String, dynamic>.from(inner);
          } else if (inner == null && raw['ride_status'] != null) {
            // Flat ride payload (no `data` wrapper)
            rideData = Map<String, dynamic>.from(raw);
          }
        }
      } catch (e) {
        if (kDebugMode) debugPrint('Accept pre-check skipped: $e');
        rideData = null; // let the accept API decide
      }
      if (!mounted) return;
      final serverStatus =
          (rideData?['ride_status'] ?? '').toString().trim().toUpperCase();
      final assignedDriverId =
          int.tryParse('${rideData?['driver_id'] ?? 0}') ?? 0;
      final myId = FFAppState().driverid;
      if (myId <= 0) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Driver session invalid. Please log in again.'),
              backgroundColor: Colors.red,
            ),
          );
        }
        return;
      }
      final bookedByAnother = assignedDriverId != 0 &&
          assignedDriverId != myId &&
          serverStatus != 'COMPLETED' &&
          serverStatus != 'CANCELLED' &&
          serverStatus != 'REJECTED';
      // Empty status means we could not read the ride payload; let the accept API decide.
      if (bookedByAnother ||
          (serverStatus.isNotEmpty && serverStatus != 'SEARCHING')) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('This ride is already booked.'),
              backgroundColor: Colors.red,
            ),
          );
        }
        return;
      }

      final acceptRes =
          await _callAcceptWithRetry(rideId: rideId, driverId: myId);
      if (!mounted) return;
      final accepted = acceptRes.succeeded &&
          (AcceptRideCall.success(acceptRes.jsonBody) ?? true);
      if (accepted) {
        _updateRideStatus(rideId, RideStatus.accepted);
        FFAppState().activeRideId = rideId;
        VoiceService().rideAccepted();

        // Grab the ride from local state to get pickup coordinates
        double? pickupLat;
        double? pickupLng;
        try {
          final acceptedRide =
              _activeRequests.firstWhere((r) => r.id == rideId);
          pickupLat = acceptedRide.pickupLat;
          pickupLng = acceptedRide.pickupLng;
        } catch (_) {}

        // ✅ Uber-style: once one ride is accepted, stop and clear other requests
        setState(() {
          _activeRequests.removeWhere(
              (r) => r.id != rideId && r.status == RideStatus.searching);
        });
        _stopAlert();

        // ✅ Uber-style: Auto-launch navigation seamlessly when accepted
        if (pickupLat != null &&
            pickupLng != null &&
            pickupLat != 0 &&
            pickupLng != 0) {
          final uri =
              Uri.parse('google.navigation:q=$pickupLat,$pickupLng&mode=d');
          canLaunchUrl(uri).then((canLaunch) {
            if (canLaunch) {
              launchUrl(uri, mode: LaunchMode.externalApplication);
            } else {
              // Fallback to standard intent URL
              launchUrl(
                  Uri.parse(
                      'https://www.google.com/maps/dir/?api=1&destination=$pickupLat,$pickupLng&travelmode=driving'),
                  mode: LaunchMode.externalApplication);
            }
          });
        }
      } else {
        if (mounted) {
          var apiMsg = AcceptRideCall.message(acceptRes.jsonBody)?.trim();
          if (apiMsg == null || apiMsg.isEmpty) {
            if (acceptRes.statusCode == -1) {
              apiMsg =
                  'No connection to the server. Check your internet and try again.';
            } else if (acceptRes.statusCode >= 500) {
              apiMsg =
                  'Server busy (HTTP ${acceptRes.statusCode}). Please try again.';
            } else if (acceptRes.statusCode > 0) {
              apiMsg =
                  'Could not accept ride (HTTP ${acceptRes.statusCode}). Try again.';
            } else {
              apiMsg = 'Could not accept ride. Try again.';
            }
          }
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(apiMsg),
            backgroundColor: Colors.red,
          ));
        }
      }
    } catch (e) {
      if (mounted) {
        final fallback = FFLocalizations.of(context).getText('ride0001');
        var msg = fallback.isNotEmpty
            ? fallback
            : 'Failed to accept ride. Please check your connection.';
        if (e is DioException) {
          final d = e.response?.data;
          final code = e.response?.statusCode;
          if (d is Map && d['message'] != null) {
            final m = d['message'].toString().trim();
            if (m.isNotEmpty) msg = m;
          } else if (code != null && code >= 500) {
            msg = 'Server busy (HTTP $code). Please try again.';
          } else if (e.response == null) {
            msg =
                'No connection to the server. Check your internet and try again.';
          }
          if (kDebugMode) {
            debugPrint(
                'Accept ride error: ${e.response?.statusCode} ${e.response?.data}');
          }
        }
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(msg),
          backgroundColor: Colors.red,
        ));
      }
    } finally {
      if (mounted) setState(() => _isAcceptingRide = false);
    }
  }

  Future<void> _updateRideStatus(int rideId, RideStatus status) async {
    final payload = status.value.toLowerCase();
    try {
      final response = await authHttpPostJson(
        '${Config.baseUrl}/api/drivers/update-ride-status',
        {
          'ride_id': rideId,
          'status': payload,
          'driver_id': FFAppState().driverid,
        },
        diagnosticName: 'ride_status_update',
      );
      final responseBody = _decodeRideHttpBody(response.body);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw _RideStatusHttpException(response.statusCode, responseBody);
      }
      _updateLocalRideStatus(rideId, status);
      unawaited(LocalDiagnosticLog.instance.event(
        'ride_status_update_succeeded',
        fields: {
          'status': status.value,
          'http_status': response.statusCode,
          'response_type': responseBody.runtimeType,
          'response_keys':
              responseBody is Map ? responseBody.keys.toList() : 'not_map',
        },
      ));
    } catch (e, stack) {
      var message = 'Could not update the ride status. Please try again.';
      if (e is _RideStatusHttpException) {
        final responseData = e.body;
        if (responseData is Map && responseData['message'] is String) {
          message = responseData['message'] as String;
        } else {
          message = 'Could not update ride (HTTP ${e.statusCode}). Try again.';
        }
      } else if (e is DioException && e.response?.data is Map) {
        final responseData = e.response!.data as Map;
        if (responseData['message'] is String) {
          message = responseData['message'] as String;
        }
      } else if (e is DioException && e.response == null) {
        message =
            'Could not reach the server. Check your connection and try again.';
      }
      final reconciledStatus = await _reconcileRideStatus(rideId, status);
      final reconciled = reconciledStatus != null;
      if (reconciled) {
        unawaited(LocalDiagnosticLog.instance.event(
          'ride_status_reconciled_after_error',
          fields: {
            'requested_status': status.value,
            'server_status': reconciledStatus.value,
          },
        ));
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content:
              Text(reconciled ? 'Ride status confirmed by server.' : message),
          backgroundColor: reconciled ? Colors.green : Colors.red,
          duration: const Duration(seconds: 5),
        ));
      }
      try {
        unawaited(LocalDiagnosticLog.instance.error(
          'ride_status_update_failed',
          error: e,
          stack: stack,
          fields: {
            'status': status.value,
            'ride_id': rideId,
            'base_host': Uri.tryParse(Config.baseUrl)?.host ?? 'unknown',
            'error_type': e.runtimeType,
            'dio_type': e is DioException ? e.type.name : 'not_dio',
            'dio_message': e is DioException ? e.message : null,
            'cause_type': e is DioException ? e.error?.runtimeType : null,
            'http_status': e is _RideStatusHttpException
                ? e.statusCode
                : e is DioException
                    ? e.response?.statusCode ?? 'network'
                    : 'transport_error',
            'reconciled_from_server': reconciled,
          },
        ));
        final crashlytics = FirebaseCrashlytics.instance;
        await crashlytics.log(
          'Driver API failed: POST /api/drivers/update-ride-status; status=$payload',
        );
        await crashlytics.recordError(
          StateError('POST /api/drivers/update-ride-status failed'),
          stack,
          reason: 'Driver ride status update request failed',
          information: <Object>[
            'ride_status=$payload',
            'http_status=${e is _RideStatusHttpException ? e.statusCode : e is DioException ? e.response?.statusCode ?? 'network' : 'transport_error'}',
          ],
          fatal: false,
        );
      } catch (_) {
        // Crash reporting must not prevent the driver from seeing the API error.
      }
      if (kDebugMode) debugPrint('Status Update Error: $e');
    }
  }

  Future<RideStatus?> _reconcileRideStatus(
      int rideId, RideStatus requestedStatus) async {
    try {
      final response = await authHttpGet(
        '${Config.baseUrl}/api/rides/$rideId',
        diagnosticName: 'ride_status_reconcile',
      ).timeout(const Duration(seconds: 8));
      final body = _decodeRideHttpBody(response.body);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw _RideStatusHttpException(response.statusCode, body);
      }
      final rawRide = body is Map && body['data'] is Map ? body['data'] : body;
      if (rawRide is! Map) {
        unawaited(LocalDiagnosticLog.instance.event(
          'ride_status_reconcile_unusable_response',
          fields: {
            'http_status': response.statusCode,
            'response_type': body.runtimeType,
          },
        ));
        return null;
      }
      final rideData = Map<String, dynamic>.from(rawRide);
      final serverStatus =
          RideStatusX.fromString(rideData['ride_status']?.toString());
      unawaited(LocalDiagnosticLog.instance.event(
        'ride_status_reconcile_result',
        fields: {
          'http_status': response.statusCode,
          'requested_status': requestedStatus.value,
          'server_status': serverStatus.value,
          'response_keys': rideData.keys.toList(),
        },
      ));
      if (_isStatusAtOrBeyond(serverStatus, requestedStatus)) {
        _updateLocalRideStatus(rideId, serverStatus);
        return serverStatus;
      }
      return null;
    } catch (error, stack) {
      unawaited(LocalDiagnosticLog.instance.error(
        'ride_status_reconcile_failed',
        error: error,
        stack: stack,
        fields: {
          'requested_status': requestedStatus.value,
          'http_status': error is _RideStatusHttpException
              ? error.statusCode
              : error is DioException
                  ? error.response?.statusCode ?? 'network'
                  : 'transport_error',
          'dio_type': error is DioException ? error.type.name : 'not_dio',
          'cause_type': error is DioException ? error.error?.runtimeType : null,
        },
      ));
      return null;
    }
  }

  dynamic _decodeRideHttpBody(String body) {
    try {
      return jsonDecode(body);
    } catch (_) {
      return body;
    }
  }

  bool _isStatusAtOrBeyond(RideStatus actual, RideStatus requested) {
    const order = <RideStatus, int>{
      RideStatus.searching: 0,
      RideStatus.driverAssigned: 1,
      RideStatus.accepted: 2,
      RideStatus.arrived: 3,
      RideStatus.qrScanned: 4,
      RideStatus.started: 5,
      RideStatus.onTrip: 6,
      RideStatus.inProgress: 6,
      RideStatus.pickedUp: 6,
      RideStatus.completed: 7,
    };
    final actualOrder = order[actual];
    final requestedOrder = order[requested];
    return actualOrder != null &&
        requestedOrder != null &&
        actualOrder >= requestedOrder;
  }

  Future<void> _verifyOtp(int rideId) async {
    if (_verifyingOtpRides.contains(rideId)) return;
    final controllers = _otpControllers[rideId];
    if (controllers == null) return;
    final otp = controllers.map((c) => c.text).join();
    if (otp.length != 4) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter the complete 4-digit OTP.')),
      );
      return;
    }

    setState(() => _verifyingOtpRides.add(rideId));
    unawaited(LocalDiagnosticLog.instance.event(
      'ride_otp_verify_started',
      fields: {'ride_id': rideId, 'otp_length': otp.length},
    ));

    try {
      final response = await authHttpPostJson(
        '${Config.baseUrl}/api/rides/verify-otp',
        {'otp': otp, 'ride_id': rideId},
        diagnosticName: 'ride_otp_verify',
      );
      final body = _decodeRideHttpBody(response.body);
      final success = response.statusCode >= 200 &&
          response.statusCode < 300 &&
          body is Map &&
          body['success'] == true;

      if (success && mounted) {
        setState(() => _showOtpOverlay.remove(rideId));
        _updateLocalRideStatus(rideId, RideStatus.started);
        VoiceService().rideStarted();
      } else {
        final message = body is Map && body['message'] is String
            ? (body['message'] as String).trim()
            : 'OTP verification failed (HTTP ${response.statusCode}).';
        final errorCode = body is Map ? body['code'] : null;
        final remaining = body is Map
            ? body['remaining_attempts'] ??
                (body['error'] is Map
                    ? (body['error'] as Map)['remaining_attempts']
                    : null)
            : null;
        unawaited(LocalDiagnosticLog.instance.event(
          'ride_otp_verify_rejected',
          fields: {
            'ride_id': rideId,
            'http_status': response.statusCode,
            'error_code': errorCode,
            'remaining_attempts': remaining,
            'message': message,
          },
        ));
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(message)));
        }
        if (errorCode == 'INVALID_OTP') {
          for (var c in controllers) {
            c.clear();
          }
        }
      }
    } catch (e, stack) {
      unawaited(LocalDiagnosticLog.instance.error(
        'ride_otp_verification_failed',
        error: e,
        stack: stack,
        fields: {
          'http_status': e is DioException
              ? e.response?.statusCode ?? 'network'
              : 'unknown',
        },
      ));
      try {
        final crashlytics = FirebaseCrashlytics.instance;
        await crashlytics.log('Driver API failed: POST /api/rides/verify-otp');
        await crashlytics.recordError(
          StateError('POST /api/rides/verify-otp failed'),
          stack,
          reason: 'Driver OTP verification request failed',
          fatal: false,
        );
      } catch (_) {
        // Crash reporting must not interfere with the OTP error feedback.
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(FFLocalizations.of(context).getText('ride0003'))));
      }
    } finally {
      if (mounted) setState(() => _verifyingOtpRides.remove(rideId));
    }
  }

  void _dismissOtpOverlay(int rideId) {
    FocusManager.instance.primaryFocus?.unfocus();
    if (!mounted) return;
    setState(() => _showOtpOverlay.remove(rideId));
  }

  void _updateLocalRideStatus(int rideId, RideStatus status,
      {double? finalFare, PaymentMode? paymentMode}) {
    if (!mounted) return;
    setState(() {
      final idx = _activeRequests.indexWhere((r) => r.id == rideId);
      if (idx != -1) {
        var updated = _activeRequests[idx].copyWith(status: status);
        if (finalFare != null) updated = updated.copyWith(finalFare: finalFare);
        if (paymentMode != null) {
          updated = updated.copyWith(paymentMode: paymentMode);
        }
        _activeRequests[idx] = updated;
        if (status == RideStatus.arrived) _waitTimers[rideId] = 0;
        if (status == RideStatus.completed) _paymentPendingRides.add(rideId);
      }
    });
  }

  String _formatWaitTime(int rideId) {
    final s = _waitTimers[rideId] ?? 0;
    return "${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}";
  }

  void _openRideChat(RideRequest ride) {
    if (!mounted) return;
    final loc = FFLocalizations.of(context);
    final name = ride.fullName.trim().isNotEmpty
        ? ride.fullName
        : loc.getText('drv_passenger');
    context.pushNamed(
      RideChatWidget.routeName,
      queryParameters: {
        'rideId': ride.id.toString(),
        'partnerName': name,
      },
    );
  }

  Future<void> _cancelRide(int rideId) async {
    if (_isCancellingRide || !mounted) return;
    // Rapido-style: show reason picker bottom sheet first
    final reason = await showCancelRideReasonSheet(context);
    if (reason == null || reason.isEmpty || !mounted) return;
    setState(() => _isCancellingRide = true);
    try {
      final res = await CancelRideCall.call(
        rideId: rideId,
        cancellationReason: reason,
        token: FFAppState().accessToken,
        cancelledBy: 'driver',
      );
      if (!mounted) return;
      if (res.succeeded && (CancelRideCall.success(res.jsonBody) == true)) {
        Provider.of<RideState>(context, listen: false).clearRide();
        removeRideById(rideId);
        FFAppState().activeRideId = 0;
        if (widget.onRideComplete != null) widget.onRideComplete!();
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
            CancelRideCall.message(res.jsonBody) ??
                FFLocalizations.of(context).getText('drv_ride_cancelled'),
          ),
        ));
      } else {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(CancelRideCall.message(res.jsonBody) ??
              'Failed to cancel ride. Please try again.'),
          backgroundColor: Colors.red,
        ));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(FFLocalizations.of(context).getText('ride0004')),
          backgroundColor: Colors.red,
        ));
      }
    } finally {
      if (mounted) setState(() => _isCancellingRide = false);
    }
  }

  /// Fetch incentives after ride completion and add wallet reward for completed incentives
  Future<void> _fetchIncentivesAfterRideCompletion() async {
    try {
      debugPrint('🎯 Fetching incentives after ride completion...');
      final res = await DriverIncentivesCall.call(
        token: FFAppState().accessToken,
        driverId: FFAppState().driverid,
      );

      if (res.succeeded) {
        final incentives = DriverIncentivesCall.incentiveList(res.jsonBody);
        debugPrint(
            '✅ Incentives fetched successfully: ${incentives.length} incentives found');

        // Extract ride count from incentives
        if (incentives.isNotEmpty) {
          int totalCompletedRides = 0;
          double newlyCompletedRewards = 0.0;
          List<String> completedIncentiveNames = [];

          for (var incentive in incentives) {
            final incentiveId = incentive['id'] ?? 0;
            final completedRides =
                DriverIncentivesCall.itemCompletedRides(incentive);
            final status = DriverIncentivesCall.itemProgressStatus(incentive);
            final name = DriverIncentivesCall.itemIncentiveName(incentive);
            final reward = DriverIncentivesCall.itemRewardAmount(incentive);

            totalCompletedRides += completedRides;
            debugPrint('📊 Incentive: $name - '
                'Completed rides: $completedRides/${DriverIncentivesCall.itemTargetRides(incentive)} - '
                'Status: $status - Reward: ₹$reward');

            // ✅ Check if incentive just completed
            if (status == 'completed' &&
                !_completedIncentiveIds.contains(incentiveId)) {
              debugPrint(
                  '🎉 Incentive "$name" is now COMPLETED! Reward: ₹$reward');
              _completedIncentiveIds.add(incentiveId);
              newlyCompletedRewards += reward;
              completedIncentiveNames.add(name);
            }
          }

          debugPrint(
              '🎉 Total completed rides across incentives: $totalCompletedRides');

          // ✅ Add completed incentive rewards to wallet
          if (newlyCompletedRewards > 0 && mounted) {
            debugPrint(
                '💰 Adding ₹$newlyCompletedRewards to wallet for completed incentives...');
            _addIncentiveRewardToWallet(
                newlyCompletedRewards, completedIncentiveNames);
          }
        }
      } else {
        debugPrint(
            '⚠️ Failed to fetch incentives after ride completion: ${res.statusCode}');
      }
    } catch (e) {
      debugPrint('❌ Error fetching incentives after ride completion: $e');
    }
  }

  /// Add completed incentive reward to wallet
  Future<void> _addIncentiveRewardToWallet(
      double amount, List<String> incentiveNames) async {
    try {
      final res = await AddMoneyToWalletCall.call(
        driverId: FFAppState().driverid,
        amount: amount,
        currency: 'INR',
        token: FFAppState().accessToken,
      );

      if (res.succeeded) {
        debugPrint('✅ Incentive reward ₹$amount added to wallet successfully!');

        if (mounted) {
          // Show success notification
          final incentiveList = incentiveNames.join(', ');
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                '🎉 Incentive Complete!\n'
                '$incentiveList\n'
                '✅ ₹${amount.toStringAsFixed(2)} added to wallet',
              ),
              backgroundColor: Colors.green,
              duration: const Duration(seconds: 5),
            ),
          );
        }
      } else {
        debugPrint(
            '⚠️ Failed to add incentive reward to wallet: ${res.statusCode}');
      }
    } catch (e) {
      debugPrint('❌ Error adding incentive reward to wallet: $e');
    }
  }

  Future<void> _completeRide(
      {required int rideId,
      required int userId,
      required RideRequest ride}) async {
    if (_isCompletingRide) return;
    if (!mounted) return;

    setState(() => _isCompletingRide = true);
    try {
      final res = await CompleteRideCall.call(
        rideId: rideId,
        driverId: FFAppState().driverid,
        userId: userId,
        token: FFAppState().accessToken,
        finalFare: ride.finalFare ?? ride.estimatedFare,
      );
      if (!mounted) return;
      if (res.succeeded) {
        final fare = CompleteRideCall.finalFare(res.jsonBody);
        final pmStr = CompleteRideCall.paymentMode(res.jsonBody);
        final parsedResponsePm =
            pmStr != null ? parsePaymentMode(pmStr) : PaymentMode.unknown;

        // Preserve cash mode reliably even if completion API omits/changes payment field.
        final pm = parsedResponsePm == PaymentMode.unknown
            ? (ride.paymentMode != PaymentMode.unknown
                ? ride.paymentMode
                : parsePaymentMode(ride.rawPaymentMode))
            : parsedResponsePm;
        _updateLocalRideStatus(rideId, RideStatus.completed,
            finalFare: fare, paymentMode: pm);
        VoiceService().rideCompleted();

        // ✅ Fetch incentives immediately after ride completion
        // This ensures the incentive ride count is updated in real-time
        debugPrint(
            '🏁 Ride $rideId completed successfully. Fetching updated incentives...');
        _fetchIncentivesAfterRideCompletion();
      } else {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(FFLocalizations.of(context).getText('ride0005')),
            backgroundColor: Colors.red,
          ));
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(FFLocalizations.of(context).getText('ride0004')),
          backgroundColor: Colors.red,
        ));
      }
    } finally {
      if (mounted) setState(() => _isCompletingRide = false);
    }
  }

  /// Shown above the pager when more than one SEARCHING ride is visible.
  Widget _multiRequestCountBadge(BuildContext context, int total) {
    if (total <= 1) return const SizedBox.shrink();
    final safeIdx = _multiRequestPageIndex.clamp(0, total - 1);
    final current = safeIdx + 1;
    final template = FFLocalizations.of(context).getText('drv_request_pager');
    final label = template.isEmpty
        ? '$current of $total'
        : template
            .replaceAll('{current}', '$current')
            .replaceAll('{total}', '$total');
    return Material(
      color: Colors.black.withValues(alpha: 0.78),
      borderRadius: BorderRadius.circular(20),
      elevation: 4,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        child: Text(
          label,
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w600,
            fontSize: 13,
            letterSpacing: 0.2,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Guard against a race where the list becomes empty during build.
    if (_activeRequests.isEmpty) {
      _notifyPostRideIncentiveSuppress(false);
      return const SizedBox.shrink();
    }

    final searchingRides =
        _activeRequests.where((r) => r.status == RideStatus.searching).toList();
    final activeRide = _activeRequests.firstWhere(
      (r) =>
          r.status == RideStatus.accepted ||
          r.status == RideStatus.arrived ||
          r.status == RideStatus.started ||
          r.status == RideStatus.onTrip ||
          r.status == RideStatus.completed ||
          r.status == RideStatus.pickedUp ||
          r.status == RideStatus.inProgress ||
          r.status == RideStatus.driverAssigned ||
          r.status == RideStatus.qrScanned ||
          r.status == RideStatus.fetching,
      orElse: () => searchingRides.isNotEmpty
          ? searchingRides.last
          : _activeRequests.last,
    );
    final RideRequest ride = activeRide;
    final RideStatus status = ride.status;

    _notifyPostRideIncentiveSuppress(
      _paymentPendingRides.contains(ride.id) || status == RideStatus.completed,
    );

    if (_showOtpOverlay.contains(ride.id)) {
      if (!_otpControllers.containsKey(ride.id)) {
        _otpControllers[ride.id] =
            List.generate(4, (_) => TextEditingController());
      }
      return Positioned.fill(
        child: SafeArea(
          child: Align(
            alignment: Alignment.bottomCenter,
            child: OtpVerificationSheet(
              otpControllers: _otpControllers[ride.id]!,
              onVerify: () => _verifyOtp(ride.id),
              isVerifying: _verifyingOtpRides.contains(ride.id),
              onDismiss: () => _dismissOtpOverlay(ride.id),
              onRecenter: () => widget.onRecenter?.call(),
            ),
          ),
        ),
      );
    }

    if (_paymentPendingRides.contains(ride.id) ||
        status == RideStatus.completed) {
      void onDone() {
        if (!mounted) return;
        Provider.of<RideState>(context, listen: false).clearRide();
        setState(() {
          _paymentPendingRides.remove(ride.id);
          _activeRequests.removeWhere((r) => r.id == ride.id);
          FFAppState().activeRideId = 0;
          _cashCollectedForRideId = null;
        });
        if (widget.onRideComplete != null) widget.onRideComplete!();
      }

      // Cash flow: 1) Collect cash screen → 2) Rating screen after CASH COLLECTED tap
      if (ride.paymentMode.isCash) {
        if (_cashCollectedForRideId == ride.id) {
          // Cash collected → navigate to Review screen
          return Positioned.fill(
            child: SafeArea(
              child: Container(
                color: Colors.white,
                child: ReviewScreen(
                  ride: ride,
                  isCashPayment: true,
                  onSubmit: onDone,
                  onClose: () {},
                ),
              ),
            ),
          );
        }
        // Cash not yet collected → show collect screen
        return Positioned.fill(
          child: SafeArea(
            child: Container(
              color: Colors.white,
              child: CashPaymentScreen(
                ride: ride,
                onCollectConfirmed: () {
                  if (!mounted) return;
                  setState(() => _cashCollectedForRideId = ride.id);
                },
              ),
            ),
          ),
        );
      }
      // Online / wallet: amount added to wallet by backend → show rating screen directly
      return Positioned.fill(
        child: SafeArea(
          child: Container(
            color: Colors.white,
            child: ReviewScreen(
              ride: ride,
              isCashPayment: false,
              onSubmit: onDone,
              onClose: () {},
            ),
          ),
        ),
      );
    }

    switch (status) {
      case RideStatus.searching:
        if (searchingRides.isEmpty) {
          return const SizedBox.shrink();
        }
        if (searchingRides.length == 1) {
          return Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              top: false,
              child: NewRequestCard(
                ride: searchingRides.first,
                onAccept: _isAcceptingRide
                    ? null
                    : () => _acceptRide(searchingRides.first.id),
                onDecline: _isAcceptingRide
                    ? null
                    : () => _rejectRide(searchingRides.first.id),
                driverLocation: widget.driverLocation,
                isLoading: _isAcceptingRide,
              ),
            ),
          );
        }
        final pageHeight =
            (MediaQuery.sizeOf(context).height * 0.55).clamp(380.0, 560.0);
        final totalVisible = searchingRides.length;
        if (totalVisible > 0 && _multiRequestPageIndex >= totalVisible) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            final newIdx = totalVisible - 1;
            setState(() => _multiRequestPageIndex = newIdx);
            if (!_requestPageController.hasClients) return;
            try {
              _requestPageController.jumpToPage(newIdx);
            } catch (_) {
              // PageView may be unmounted or page out of range during list changes.
            }
          });
        }
        return Positioned(
          bottom: 0,
          left: 0,
          right: 0,
          child: SafeArea(
            top: false,
            child: SizedBox(
              height: pageHeight,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  PageView.builder(
                    controller: _requestPageController,
                    itemCount: totalVisible,
                    onPageChanged: (i) {
                      setState(() => _multiRequestPageIndex = i);
                    },
                    itemBuilder: (context, index) {
                      final r = searchingRides[index];
                      final h = MediaQuery.sizeOf(context).height;
                      return Padding(
                        padding: EdgeInsets.only(bottom: h * 0.01),
                        child: NewRequestCard(
                          ride: r,
                          onAccept:
                              _isAcceptingRide ? null : () => _acceptRide(r.id),
                          onDecline:
                              _isAcceptingRide ? null : () => _rejectRide(r.id),
                          driverLocation: widget.driverLocation,
                          isLoading: _isAcceptingRide,
                        ),
                      );
                    },
                  ),
                  Positioned(
                    top: 8,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: _multiRequestCountBadge(
                        context,
                        totalVisible,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      case RideStatus.accepted:
      case RideStatus.driverAssigned:
        return Positioned.fill(
          child: RidePickupOverlay(
            ride: ride,
            onSwipe: () {
              _updateRideStatus(ride.id, RideStatus.arrived);
              VoiceService().arrivedAtPickup();
            },
            formattedWaitTime: '',
            onCancel: _isCancellingRide ? null : () => _cancelRide(ride.id),
            onChat: () => _openRideChat(ride),
          ),
        );
      case RideStatus.arrived:
      case RideStatus.qrScanned:
        return Positioned.fill(
          child: RideBottomOverlay(
            ride: ride,
            currentDriverLocation: widget.driverLocation,
            formattedWaitTime: _formatWaitTime(ride.id),
            onSwipe: () {
              setState(() => _showOtpOverlay.add(ride.id));
              VoiceService().pleaseStartRide();
            },
            onCancel: _isCancellingRide ? () {} : () => _cancelRide(ride.id),
            onCall: () =>
                launchUrl(Uri.parse('tel:${ride.mobileNumber ?? ''}')),
            onChat: () => _openRideChat(ride),
          ),
        );
      case RideStatus.started:
      case RideStatus.onTrip:
      case RideStatus.pickedUp:
      case RideStatus.inProgress:
        return Positioned.fill(
          child: RideCompleteOverlay(
            ride: ride,
            currentDriverLocation: widget.driverLocation,
            onSwipe: _isCompletingRide
                ? null
                : () => _completeRide(
                      rideId: ride.id,
                      userId: ride.userId,
                      ride: ride,
                    ),
            isLoading: _isCompletingRide,
            onChat: () => _openRideChat(ride),
          ),
        );
      case RideStatus.fetching:
        return const Center(
          child: CircularProgressIndicator(),
        );
      default:
        return const SizedBox.shrink();
    }
  }
}
