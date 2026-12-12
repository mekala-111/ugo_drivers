import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint, kDebugMode;
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:ugo_driver/config.dart';
import 'package:ugo_driver/services/driver_realtime_socket_service.dart';
import 'package:ugo_driver/home/incentive_model.dart';
import 'package:ugo_driver/notifications/ride_chat_in_app_banner.dart';
import 'package:ugo_driver/repositories/driver_repository.dart';
import 'package:ugo_driver/models/driver_dashboard_summary.dart';
import 'package:ugo_driver/backend/api_requests/api_calls.dart'
    show
        DriverIdfetchCall,
        DriverAppDashboardCall,
        GetDriverIncentivesCall,
        GetAllDriversCall,
        NotificationHistoryCall,
        AddMoneyToWalletCall,
        GetWalletCall;

import '../flutter_flow/flutter_flow_util.dart';

/// Minimum movement before a stream fix is sent to the server: idle vs on a trip
/// (15 m on a trip so the rider's map moves smoothly instead of jumping every 50 m).
const double _locationUpdateThresholdIdle = 50.0;
const double _locationUpdateThresholdOnRide = 15.0;
const int _distanceFilterIdle = 50;
const int _distanceFilterOnRide = 15;

/// Timed heartbeat while online, so a captain parked at a stand still counts as
/// fresh (backend: nearby map hides fixes older than 2 min, stale sweep goes offline).
const Duration _heartbeatInterval = Duration(seconds: 25);
const double _notifyDistanceThreshold = 100.0;
const Duration _notifyTimeThreshold = Duration(seconds: 2);
const Duration _locationHeartbeatInterval = Duration(minutes: 5);

/// Ride phases where the driver must not go offline (normalized: upper, no underscores).
const _kRideStatusesBlockingOffline = <String>{
  'ACCEPTED',
  'ARRIVED',
  'STARTED',
  'ONTRIP',
  'PICKEDUP',
  'INPROGRESS',
  'DRIVERASSIGNED',
  'QRSCANNED',
  'FETCHING',
};

bool _normalizedRideStatusBlocksOffline(String raw) {
  final n = raw.trim().toUpperCase().replaceAll('_', '');
  return _kRideStatusesBlockingOffline.contains(n);
}

/// Holds all Home screen logic: fetch, socket, location, earnings.
/// HomeWidget listens and delegates UI via callbacks.
class HomeController extends ChangeNotifier {
  HomeController({
    required this.onShowKycDialog,
    required this.onDocumentsIncompleteNavigate,
    required this.onShowLocationDisclosure,
    required this.onShowPermissionDialog,
    required this.onShowBackgroundLocationNotice,
    required this.onShowGoOnlinePermissions,
    required this.onShowSnackBar,
    required this.onSocketRideData,
    required this.onFetchRideById,
  }) {
    // ✅ Synchronous Initialization: Ensures UI sees correct state on first frame
    isOnline = FFAppState().isonline;
    driverName = '${FFAppState().firstName} ${FFAppState().lastName}';
  }

  final Future<void> Function(String status, String? rejectionReason)
      onShowKycDialog;

  /// When API says required documents are missing — route user to upload flow.
  final Future<void> Function() onDocumentsIncompleteNavigate;
  final Future<bool> Function() onShowLocationDisclosure;
  final Future<void> Function() onShowPermissionDialog;
  final Future<bool> Function() onShowBackgroundLocationNotice;
  final Future<bool> Function() onShowGoOnlinePermissions;
  final void Function(String messageKey, {bool isError}) onShowSnackBar;
  final void Function(dynamic data) onSocketRideData;
  final void Function(int rideId) onFetchRideById;

  StreamSubscription<Position>? _locationSub;
  Position? _lastSavedPosition;
  DateTime? _lastNotifyTime;
  Position? _lastNotifyPosition;
  bool _isTrackingLocation = false;
  Timer? _availableDriversTimer;
  Timer? _locationHeartbeatTimer;
  bool _locationHeartbeatRunning = false;
  bool _driverSocketStarted = false;
  bool _disposed = false;
  int _currentDistanceFilter = _distanceFilterIdle;
  Timer? _heartbeatTimer;
  Position? _latestPosition;
  DateTime? _lastServerSendAt;
  DateTime? _lastWentOnlineAt;
  DateTime? _lastReconnectSyncAt;
  bool _sendingLocation = false;

  /// Set when the backend has no POST /api/drivers/location yet (404): fall back to
  /// the legacy PUT /api/drivers/:id for the rest of the session.
  bool _heartbeatEndpointUnavailable = false;
  int _subscribedRideChatRideId = 0;
  int? _lastChatBannerMessageId;
  DateTime? _lastResumeSyncAt;

  /// Session-level guard: true once the GoOnline permissions screen has been
  /// shown in this app session (battery + background location). Prevents
  /// showing it again on every toggleOnlineStatus() call.
  bool _hasShownGoOnlinePermissionsThisSession = false;

  /// Session-level guard: true once the location disclosure dialog has been
  /// accepted this session. Prevents re-showing it if the driver toggles
  /// online/offline multiple times.
  bool _hasShownLocationDisclosureThisSession = false;

  /// Exposed so HomeWidget can read it to gate the overlay permission dialog.
  bool hasPromptedOverlayThisSession = false;

  // ── State ───────────────────────────────────────────────────────────────────

  LatLng? currentUserLocation;
  double driverHeading = 0.0;
  bool isDataLoaded = false;
  String driverName = '';
  String profileImageUrl = '';
  bool isOnline = false;

  /// From API `data.is_active`. When false, admin has deactivated the driver — no go-online.
  bool _accountActive = true;
  bool get isAccountActive => _accountActive;

  /// True while assigned to a trip the rider still depends on (Rapido-style: no offline mid-ride).
  bool get isActiveRideBlockingOffline =>
      _normalizedRideStatusBlocksOffline(currentRideStatus);
  String currentRideStatus = 'IDLE';
  String verificationStatus = '';
  String verificationRejectionReason = '';

  int currentRides = 0;
  double totalIncentiveEarned = 0.0;

  /// Sum of reward_amount for all ongoing quests (Rapido-style “bonus up to” header).
  double incentivePotentialBonus = 0.0;
  List<IncentiveTier> incentiveTiers = [];
  bool isLoadingIncentives = true;

  // ✅ Track completed incentives to detect newly completed ones
  final Set<int> _completedIncentiveIds = {};

  double todayTotal = 0.0;
  int todayRideCount = 0;
  double todayWallet = 0.0;
  double lastRideAmount = 0.0;
  bool isLoadingEarnings = true;

  /// Captain dashboard from GET /api/drivers/app/dashboard (wallet, today, week, rates).
  DriverDashboardSummary? captainDashboardSummary;
  bool isLoadingCaptainDashboard = false;

  int availableDriversCount = 0;
  int notificationUnreadCount = 0;

  String get _normalizedVerificationStatus => verificationStatus
      .trim()
      .toLowerCase()
      .replaceAll('-', '_')
      .replaceAll(' ', '_');

  bool get isVerificationApproved =>
      _normalizedVerificationStatus == 'approved' ||
      _normalizedVerificationStatus == 'verified';

  bool get isVerificationRejected =>
      _normalizedVerificationStatus == 'rejected' ||
      _normalizedVerificationStatus == 'declined';

  bool get isVerificationPending =>
      _normalizedVerificationStatus == 'pending' ||
      _normalizedVerificationStatus ==
          'awaiting_kyc' || // ✅ Strict check for your payload
      _normalizedVerificationStatus == 'in_review' ||
      _normalizedVerificationStatus == 'under_review' ||
      _normalizedVerificationStatus == 'pending_verification' ||
      _normalizedVerificationStatus == 'submitted';

  /// Set when API includes `data.kyc_doc_status` (signup-with-vehicle / driver fetch).
  bool _kycDocStatusFromApi = false;
  bool get kycDocStatusFromApi => _kycDocStatusFromApi;
  bool _allDocumentsUploaded = true;
  bool get allDocumentsUploaded => _allDocumentsUploaded;
  bool _hasAnyDocumentsUploaded = false;
  bool get hasAnyDocumentsUploaded => _hasAnyDocumentsUploaded;
  List<String> _missingRequiredDocuments = [];
  List<String> get missingRequiredDocuments =>
      List.unmodifiable(_missingRequiredDocuments);

  /// Strict Sequential Check for Going Online
  bool get canGoOnline {
    // 1. Ask driver for KYC documentation
    if (_kycDocStatusFromApi && !_allDocumentsUploaded) {
      return false;
    }
    // 2. Wait for verification (Pending/Awaiting KYC or Rejected)
    if (!isVerificationApproved) {
      return false;
    }
    // 3. Driver is Inactive (Approved but admin disabled them)
    if (!_accountActive) {
      return false;
    }
    // 4. Driver can start earning
    return true;
  }

  Future<void> promptKycStatusDialog() async {
    final status =
        verificationStatus.trim().isEmpty ? 'pending' : verificationStatus;
    final reason = verificationRejectionReason.trim().isEmpty
        ? null
        : verificationRejectionReason;
    await onShowKycDialog(status, reason);
  }

  // ── Init ───────────────────────────────────────────────────────────────────

  Future<void> init() async {
    // ✅ Re-assert side effects for persisted Online state
    if (isOnline) {
      _startLocationTracking();
    }
    _fetchInitialRideStatus();
    await Future.wait([
      _fetchDriverProfile(),
      _fetchIncentiveData(),
      _fetchTodayEarnings(),
      _fetchCaptainDashboard(),
    ]);
    // The dashboard is the server source of truth for an in-progress ride;
    // local app state may be lost when Android kills the Play Store build.
    final activeRideId = FFAppState().activeRideId;
    if (activeRideId > 0) {
      currentRideStatus = 'FETCHING';
      onFetchRideById(activeRideId);
    }
    isDataLoaded = true;
    _notify();
    _startDriverSocket();
    FFAppState().addListener(_onFfAppStateForRideChat);
    _fetchNotificationCount();
  }

  void _onFfAppStateForRideChat() {
    if (_disposed) return;
    _syncRideChatSocketSubscription();
  }

  /// Call this after the user opens the notifications screen.
  Future<void> refreshNotificationCount() async {
    await _fetchNotificationCount();
  }

  void resetNotificationCount() {
    notificationUnreadCount = 0;
    _notify();
  }

  Future<void> _fetchNotificationCount() async {
    if (_disposed) return;
    final token = FFAppState().accessToken;
    if (token.isEmpty) return;
    try {
      final res = await NotificationHistoryCall.call(token: token);
      if (_disposed || !res.succeeded) return;
      final serverUnread = NotificationHistoryCall.unreadCount(res.jsonBody);
      int count;
      if (serverUnread != null) {
        count = serverUnread;
      } else {
        final list = NotificationHistoryCall.notifications(res.jsonBody);
        if (list == null) return;
        count = 0;
        for (final n in list) {
          final isRead = getJsonField(n, r'$.is_read');
          if (isRead != true) count++;
        }
      }
      if (_disposed) return;
      notificationUnreadCount = count;
      // ✅ Keep FFAppState in sync too
      FFAppState().update(() {
        FFAppState().notificationUnreadCount = count;
      });
      _notify();
    } catch (_) {}
  }

  void handlePendingRideFromNotification(int rideId) {
    if (rideId <= 0) return;
    onFetchRideById(rideId);
  }

  /// Refetch driver profile (e.g. after document upload) so verification status matches the server.
  Future<void> refreshDriverProfile() async {
    await _fetchDriverProfile();
    await Future.wait([_fetchTodayEarnings(), _fetchCaptainDashboard()]);
  }

  Future<void> _fetchDriverProfile() async {
    final userDetails = await DriverRepository.instance.fetchDriverProfile(
      token: FFAppState().accessToken,
      driverId: FFAppState().driverid,
    );
    final postQR = await DriverRepository.instance.fetchPostQR(
      token: FFAppState().accessToken,
      driverId: FFAppState().driverid,
    );

    if (_disposed) return;

    if (kDebugMode) {
      debugPrint('🔍 === Driver Profile Response ===');
      debugPrint('Response Succeeded: ${userDetails.succeeded}');
      debugPrint('Response JSON: ${userDetails.jsonBody}');
    }

    if (userDetails.jsonBody != null) {
      final fetchedFirstName = getJsonField(
        userDetails.jsonBody,
        r'''$.data.first_name''',
      ).toString();
      final fetchedLastName = getJsonField(
        userDetails.jsonBody,
        r'''$.data.last_name''',
      ).toString();

      final hasFirst =
          fetchedFirstName != 'null' && fetchedFirstName.trim().isNotEmpty;
      final hasLast =
          fetchedLastName != 'null' && fetchedLastName.trim().isNotEmpty;

      // Update displayed driver name only when we have enough data.
      if (hasFirst || hasLast) {
        final fullName = '${hasFirst ? fetchedFirstName.trim() : ''} '
                '${hasLast ? fetchedLastName.trim() : ''}'
            .trim();
        if (fullName.isNotEmpty) driverName = fullName;

        // Keep app state consistent for any other flows using these values.
        if (hasFirst) FFAppState().firstName = fetchedFirstName.trim();
        if (hasLast) FFAppState().lastName = fetchedLastName.trim();
      }

      final img = DriverIdfetchCall.profileImage(userDetails.jsonBody);

      if (kDebugMode) {
        debugPrint('🖼️ Raw img value from API: $img');
        debugPrint('🖼️ img is null: ${img == null}');
        debugPrint('🖼️ img is empty: ${img?.isEmpty ?? true}');
      }

      if (img != null && img.isNotEmpty) {
        profileImageUrl =
            img.startsWith('http') ? img : '${Config.baseUrl}/$img';
        // Pre-cache or validate URL if needed, but the main.dart change
        // already prevents the 404 from being a "Fatal Crash".
        if (kDebugMode) {
          debugPrint('✅ Final profileImageUrl: $profileImageUrl');
        }
      } else {
        if (kDebugMode) {
          debugPrint('❌ No profile image found in response');
        }
      }
    }

    // Preferred city: support multiple API shapes (preferred_city_id, preferred_city.id, city_id)
    final body = userDetails.jsonBody;
    int? parsedCityId;
    String? parsedCityName;
    if (body != null) {
      final preferredCityIdRaw =
          getJsonField(body, r'''$.data.preferred_city_id''');
      if (preferredCityIdRaw != null) {
        parsedCityId = int.tryParse(preferredCityIdRaw.toString());
      }
      if (parsedCityId == null || parsedCityId <= 0) {
        final preferredCityObj =
            getJsonField(body, r'''$.data.preferred_city''');
        if (preferredCityObj != null && preferredCityObj is Map) {
          final id = preferredCityObj['id'];
          if (id != null) parsedCityId = int.tryParse(id.toString());
          final name = preferredCityObj['name']?.toString();
          if (name != null && name.isNotEmpty) parsedCityName = name;
        }
      }
      if (parsedCityId == null || parsedCityId <= 0) {
        final cityIdRaw = getJsonField(body, r'''$.data.city_id''');
        if (cityIdRaw != null) {
          parsedCityId = int.tryParse(cityIdRaw.toString());
        }
      }
    }
    if (parsedCityId != null && parsedCityId > 0) {
      FFAppState().preferredCityId = parsedCityId;
      if (parsedCityName != null && parsedCityName.isNotEmpty) {
        FFAppState().preferredCityName = parsedCityName;
      }
    }
    // If API did not return a preferred city, keep existing app state (e.g. set during registration)

    final activeFlag = DriverIdfetchCall.isActive(userDetails.jsonBody);
    _accountActive = activeFlag != false;

    _updateVerificationStateFromDriverData(
      getJsonField((userDetails.jsonBody ?? ''), r'''$.data'''),
    );
    FFAppState().qrImage = getJsonField(
      (postQR.jsonBody ?? ''),
      r'''$.data.qr_code_image''',
    ).toString();

    final isOnlineFromApi = DriverIdfetchCall.isonline(userDetails.jsonBody);

    // ✅ SYNC LOGIC:
    // If the driver is NOT locally online, but the API says they ARE online,
    // it means a previous session was left hanging. Sync it.
    if (!isOnline && isOnlineFromApi == true && canGoOnline) {
      if (kDebugMode)
        debugPrint(
            '♻️ Syncing Online status from API (Previously hanging session)');
      isOnline = true;
      FFAppState().isonline = true;
      _lastWentOnlineAt = DateTime.now();
      _startLocationTracking();
    }
    // If the driver IS locally online, but the API says they are NOT,
    // we already re-asserted in init() if it was silent, but we'll double-check here.
    else if (isOnline && isOnlineFromApi != true && _accountActive) {
      if (kDebugMode)
        debugPrint('♻️ Re-asserting Online status (Server mismatch)');
      await goOnline(silent: true);
    } else {
      // If API and local state are consistent, ensure FFAppState is updated
      isOnline = isOnlineFromApi == true;
      FFAppState().isonline = isOnline; // Sync local intent with API
    }

    if (!canGoOnline && isOnline && !isActiveRideBlockingOffline) {
      await goOffline();
      FFAppState().isonline = false;
      isOnline = false;
    }

    if (!_accountActive && isOnline && !isActiveRideBlockingOffline) {
      await goOffline();
      FFAppState().isonline = false;
      isOnline = false;
      _stopLocationTracking();
    }

    if (isOnline) {
      _fetchAvailableDrivers();
      _availableDriversTimer?.cancel();
      _availableDriversTimer = Timer.periodic(
        const Duration(seconds: 45),
        (_) => _fetchAvailableDrivers(),
      );
    }
    if (_driverSocketStarted && !_disposed) {
      DriverRealtimeSocketService.instance
          .emitWatchEntity(reason: 'profile_refreshed');
    }
    _notify();
  }

  void _fetchInitialRideStatus() {
    if (FFAppState().activeRideId != 0) {
      currentRideStatus = 'FETCHING';
      _notify();
    }
  }

  Future<void> _fetchAvailableDrivers() async {
    if (!isOnline || _disposed) return;
    try {
      // Never keep showing the previous count while the latest request is in flight.
      availableDriversCount = 0;
      _notify();
      final res = await DriverRepository.instance.getAllDrivers(
        token: FFAppState().accessToken,
      );
      if (_disposed) return;
      if (res.succeeded && res.jsonBody != null) {
        availableDriversCount =
            GetAllDriversCall.availableDrivers(res.jsonBody).length;
        _notify();
      }
    } catch (_) {
      if (!_disposed) {
        availableDriversCount = 0;
        _notify();
      }
    }
  }

  // ── Online/Offline ─────────────────────────────────────────────────────────

  Future<void> goOnline({bool silent = false}) async {
    if (_kycDocStatusFromApi && !_allDocumentsUploaded) {
      isOnline = false;
      _notify();
      if (!silent) {
        final missing = _missingRequiredDocuments;
        onShowSnackBar(
          missing.isEmpty
              ? 'Required documents are missing. Please upload them to go online.'
              : 'Missing required documents: ${missing.join(', ')}. Please upload them to go online.',
          isError: true,
        );
        await onDocumentsIncompleteNavigate();
      }
      return;
    }
    if (!isVerificationApproved) {
      isOnline = false;
      _notify();
      if (!silent) {
        await onShowKycDialog(
            _normalizedVerificationStatus, verificationRejectionReason);
      }
      return;
    }
    if (!_accountActive) {
      isOnline = false;
      _notify();
      if (!silent) {
        onShowSnackBar('drv_account_inactive', isError: true);
      }
      return;
    }

    if (FFAppState().preferredCityId <= 0) {
      isOnline = false;
      _notify();
      if (!silent) onShowSnackBar('drv_select_preferred_city', isError: true);
      return;
    }

    // First time going online (or first time this session): show "Give all permissions"
    // (Battery + Background Location screen). This covers the location disclosure too,
    // so we mark _hasShownLocationDisclosureThisSession to skip the separate one below.
    if (!FFAppState().hasSeenGoOnlinePermissions ||
        !_hasShownGoOnlinePermissionsThisSession) {
      if (!FFAppState().hasSeenGoOnlinePermissions) {
        if (silent) {
          isOnline = false;
          _notify();
          return;
        }
        final completed = await onShowGoOnlinePermissions();
        if (!completed) {
          isOnline = false;
          _notify();
          return;
        }
        // The permissions screen covered location disclosure — mark it done.
        _hasShownLocationDisclosureThisSession = true;
      }
      _hasShownGoOnlinePermissionsThisSession = true;
    }

    // Only check permission status — don't show location disclosure again if
    // the GoOnline permissions screen already handled it, or if the driver
    // already agreed this session.
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.deniedForever) {
      if (!silent) await onShowPermissionDialog();
      isOnline = false;
      _notify();
      return;
    }

    // Show location disclosure ONLY if permission is denied AND we haven't
    // already shown it this session (prevents repeated nags on toggle).
    if (permission == LocationPermission.denied) {
      if (silent) {
        isOnline = false;
        _notify();
        return;
      }
      if (!_hasShownLocationDisclosureThisSession) {
        _hasShownLocationDisclosureThisSession = true;
        final agreed = await onShowLocationDisclosure();
        if (!agreed) {
          isOnline = false;
          _notify();
          return;
        }
      }
      // Request permission after user agrees to disclosure
      permission = await Geolocator.requestPermission();
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        await onShowPermissionDialog();
        isOnline = false;
        _notify();
        return;
      }
    }

    Position? position;
    try {
      position = await Geolocator.getCurrentPosition(
        locationSettings:
            const LocationSettings(accuracy: LocationAccuracy.high),
      );
    } catch (e) {
      if (kDebugMode) debugPrint('Geolocator error: $e');
    }

    if (position == null) {
      isOnline = false;
      FFAppState().isonline = false;
      if (!silent) {
        onShowSnackBar(
          'Could not get your current location. Check location access and try again.',
          isError: true,
        );
      }
      _notify();
      return;
    }

    final locationSync = await DriverRepository.instance.updateDriver(
      id: FFAppState().driverid,
      token: FFAppState().accessToken,
      isonline: null,
      latitude: position.latitude,
      longitude: position.longitude,
      fcmToken: FFAppState().fcmToken.isNotEmpty ? FFAppState().fcmToken : null,
    );
    if (!locationSync.succeeded) {
      isOnline = false;
      FFAppState().isonline = false;
      final message =
          getJsonField(locationSync.jsonBody ?? {}, r'$.message')?.toString();
      if (!silent) {
        onShowSnackBar(
          message != null && message.isNotEmpty
              ? 'Could not sync your location: $message'
              : 'Could not sync your location. Check your connection and try again.',
          isError: true,
        );
      }
      _notify();
      return;
    }

    final res = await DriverRepository.instance.setOnlineStatus(
      token: FFAppState().accessToken,
      isOnline: true,
    );

    if (_disposed) return;
    if (res.succeeded) {
      isOnline = true;
      _lastWentOnlineAt = DateTime.now();
      _startLocationTracking(
          skipDisclosure: true); // Already shown in goOnline()
      _fetchAvailableDrivers();
      _availableDriversTimer?.cancel();
      _availableDriversTimer = Timer.periodic(
        const Duration(seconds: 45),
        (_) => _fetchAvailableDrivers(),
      );
      _emitWatchEntity();
      if (!silent) onShowSnackBar('drv_you_online', isError: false);
    } else {
      isOnline = false;
      if (!silent) {
        final msg = getJsonField(res.jsonBody ?? {}, r'$.message')?.toString();
        if (msg != null && msg.isNotEmpty) {
          onShowSnackBar(msg, isError: true);
        } else {
          onShowSnackBar('drv_go_online_failed', isError: true);
        }
      }
    }
    _notify();
  }

  Future<void> goOffline() async {
    if (isActiveRideBlockingOffline) {
      onShowSnackBar('drv_cannot_offline', isError: true);
      return;
    }
    _stopLocationTracking();
    final res = await DriverRepository.instance.setOnlineStatus(
      token: FFAppState().accessToken,
      isOnline: false,
    );

    if (!res.succeeded) {
      isOnline = true;
      final msg = getJsonField(res.jsonBody ?? {}, r'$.message')?.toString();
      if (msg != null && msg.isNotEmpty) {
        onShowSnackBar(msg, isError: true);
      } else {
        onShowSnackBar('drv_failed_offline', isError: true);
      }
    } else {
      await DriverRepository.instance.updateDriver(
        id: FFAppState().driverid,
        token: FFAppState().accessToken,
        isonline: false,
        latitude: null,
        longitude: null,
      );
    }
    if (_disposed) return;
    _notify();
  }

  Future<void> toggleOnlineStatus() async {
    final intendedValue = !isOnline;

    // If driver tries to go online but doesn't meet the requirements
    if (intendedValue && !canGoOnline) {
      // Rule 1: "all_uploaded": false -> Ask driver for KYC documentation
      if (_kycDocStatusFromApi && !_allDocumentsUploaded) {
        final missing = _missingRequiredDocuments;
        onShowSnackBar(
          missing.isEmpty
              ? 'Required documents are missing. Please upload them to go online.'
              : 'Missing required documents: ${missing.join(', ')}. Please upload them to go online.',
          isError: true,
        );
        await onDocumentsIncompleteNavigate(); // Routes to Document Upload UI
        return;
      }

      // Rule 2: "all_uploaded": true but NOT approved yet
      if (!isVerificationApproved) {
        if (isVerificationPending) {
          onShowSnackBar(
              'Your documents are awaiting verification (Awaiting KYC).',
              isError: true);
        } else if (isVerificationRejected) {
          final reason = verificationRejectionReason.trim();
          final msg = reason.isEmpty
              ? 'Documents rejected. Please re-upload to continue.'
              : 'Documents rejected: $reason';
          onShowSnackBar(msg, isError: true);
        } else {
          onShowSnackBar('Complete documents to start earning.', isError: true);
        }
        return;
      }

      // Rule 3: Approved but "is_active": false -> Driver is inactive
      if (!_accountActive) {
        onShowSnackBar('Your account is inactive. Please contact support.',
            isError: true);
        return;
      }

      return;
    }

    // Rule 4: Driver can start earning (Go Online like Uber)
    if (!intendedValue && isActiveRideBlockingOffline) {
      onShowSnackBar('drv_cannot_offline', isError: true);
      return;
    }

    isOnline = intendedValue;
    // ✅ Optimistic; aligned again after API below
    FFAppState().isonline = intendedValue;
    _notify();

    if (intendedValue) {
      await goOnline();
    } else {
      await goOffline();
    }

    if (!_disposed) {
      FFAppState().isonline = isOnline;
    }
  }

  Future<void> onAppResumed() async {
    // If the driver intended to stay online, silently ping backend.
    // Guard against rapid lifecycle bounce (focus/overlay changes).
    final now = DateTime.now();
    if (_lastResumeSyncAt != null &&
        now.difference(_lastResumeSyncAt!) < const Duration(seconds: 10)) {
      return;
    }
    _lastResumeSyncAt = now;

    // Incentive plans and progress can be changed server-side while the app is
    // backgrounded. Refresh the driver's full incentive list on return.
    unawaited(_fetchIncentiveData());
    await _fetchDriverProfile();
    await _fetchCaptainDashboard();
    final activeRideId = FFAppState().activeRideId;
    if (activeRideId > 0) {
      currentRideStatus = 'FETCHING';
      onFetchRideById(activeRideId);
    }
    if (_driverSocketStarted && !_disposed) {
      try {
        DriverRealtimeSocketService.instance.reconnectIfDisconnected();
        DriverRealtimeSocketService.instance
            .emitWatchEntity(reason: 'app_resumed');
      } catch (e) {
        if (kDebugMode) debugPrint('Socket resume error: $e');
      }
    }
    if (FFAppState().isonline && isOnline && canGoOnline && _accountActive) {
      if (kDebugMode)
        debugPrint(
            '♻️ App Resumed: Re-asserting Online status to ensure background drop did not happen');
      await DriverRepository.instance.setOnlineStatus(
        token: FFAppState().accessToken,
        isOnline: true,
      );
    }
  }

  // ── Location ───────────────────────────────────────────────────────────────

  Future<void> _startLocationTracking({bool skipDisclosure = false}) async {
    if (_isTrackingLocation) return;
    _isTrackingLocation = true;

    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      _isTrackingLocation = false;
      return;
    }

    var permission = await Geolocator.checkPermission();

    // Only show location disclosure if:
    // – skipDisclosure is NOT set, AND
    // – we have NOT already shown it this session (prevents nag on toggle), AND
    // – permission is actually denied (not just whileInUse)
    if (!skipDisclosure &&
        !_hasShownLocationDisclosureThisSession &&
        permission == LocationPermission.denied) {
      _hasShownLocationDisclosureThisSession = true;
      final agreed = await onShowLocationDisclosure();
      if (!agreed) {
        _isTrackingLocation = false;
        return;
      }
    }

    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
      if (permission == LocationPermission.denied) {
        _isTrackingLocation = false;
        await onShowPermissionDialog();
        return;
      }
    }

    if (permission == LocationPermission.deniedForever) {
      _isTrackingLocation = false;
      await onShowPermissionDialog();
      return;
    }

    // Rapido/Uber-style: require background location for ride matching when app is backgrounded.
    // Only ask if not already asked this session AND not asked in a previous session.
    if (Platform.isAndroid &&
        permission == LocationPermission.whileInUse &&
        !FFAppState().hasAskedBackgroundLocation &&
        !_hasShownLocationDisclosureThisSession) {
      _hasShownLocationDisclosureThisSession = true;
      FFAppState().hasAskedBackgroundLocation = true;
      final agreed = await onShowBackgroundLocationNotice();
      if (!agreed) {
        _isTrackingLocation = false;
        return;
      }
      final upgraded = await Geolocator.requestPermission();
      if (upgraded == LocationPermission.denied ||
          upgraded == LocationPermission.deniedForever ||
          upgraded == LocationPermission.whileInUse) {
        _isTrackingLocation = false;
        await onShowPermissionDialog();
        return;
      }
    }

    try {
      final initialPosition = await Geolocator.getCurrentPosition(
        locationSettings:
            const LocationSettings(accuracy: LocationAccuracy.high),
      );
      if (await _updateLocationToServer(initialPosition)) {
        _lastSavedPosition = initialPosition;
      }
      if (_disposed) return;
      currentUserLocation =
          LatLng(initialPosition.latitude, initialPosition.longitude);
      driverHeading = initialPosition.heading;
      _notify();
    } catch (e) {
      if (kDebugMode) debugPrint('Error getting position: $e');
    }

    _locationSub = Geolocator.getPositionStream(
      locationSettings: _buildLocationSettings(_currentDistanceFilter),
    ).listen(_handleLocationUpdate);
    _startLocationHeartbeat();
  }

  void _adjustLocationFilter(String status) {
    int newFilter = _distanceFilterIdle;
    if (_normalizedRideStatusBlocksOffline(status)) {
      newFilter = _distanceFilterOnRide;
    }

    if (_currentDistanceFilter != newFilter && _isTrackingLocation) {
      _currentDistanceFilter = newFilter;
      _locationSub?.cancel();
      _locationSub = Geolocator.getPositionStream(
        locationSettings: _buildLocationSettings(_currentDistanceFilter),
      ).listen(_handleLocationUpdate);
      if (kDebugMode) {
        debugPrint(
            'Location tracking distance filter updated to: $_currentDistanceFilter meters');
      }
    }
  }

  Future<void> _handleLocationUpdate(Position newPosition) async {
    final hasActiveRide = _normalizedRideStatusBlocksOffline(currentRideStatus);
    _latestPosition = newPosition;

    if (_lastSavedPosition == null) {
      if (await _updateLocationToServer(newPosition)) {
        _lastSavedPosition = newPosition;
      }
      if (_disposed) return;
      currentUserLocation = LatLng(newPosition.latitude, newPosition.longitude);
      driverHeading = newPosition.heading;
      _lastNotifyTime = DateTime.now();
      _lastNotifyPosition = newPosition;
      _notify();
      return;
    }

    final distanceInMeters = Geolocator.distanceBetween(
      _lastSavedPosition!.latitude,
      _lastSavedPosition!.longitude,
      newPosition.latitude,
      newPosition.longitude,
    );

    if (distanceInMeters >= _locationUpdateThreshold) {
      if (await _updateLocationToServer(newPosition)) {
        _lastSavedPosition = newPosition;
      }
    }

    if (_disposed) return;
    currentUserLocation = LatLng(newPosition.latitude, newPosition.longitude);
    driverHeading = newPosition.heading;

    if (hasActiveRide) {
      _notify();
    } else {
      final shouldNotify = _lastNotifyTime == null ||
          _lastNotifyPosition == null ||
          DateTime.now().difference(_lastNotifyTime!) >= _notifyTimeThreshold ||
          Geolocator.distanceBetween(
                _lastNotifyPosition!.latitude,
                _lastNotifyPosition!.longitude,
                newPosition.latitude,
                newPosition.longitude,
              ) >=
              _notifyDistanceThreshold;
      if (shouldNotify) {
        _lastNotifyTime = DateTime.now();
        _lastNotifyPosition = newPosition;
        _notify();
      }
    }
  }

  LocationSettings _buildLocationSettings(int distanceFilter) =>
      LocationSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: distanceFilter,
      );

  double get _locationUpdateThreshold =>
      _normalizedRideStatusBlocksOffline(currentRideStatus)
          ? _locationUpdateThresholdOnRide
          : _locationUpdateThresholdIdle;

  Future<bool> _updateLocationToServer(Position position) async {
    try {
      final response = await DriverRepository.instance.updateDriver(
        id: FFAppState().driverid,
        token: FFAppState().accessToken,
        isonline: true,
        latitude: position.latitude,
        longitude: position.longitude,
      );
      if (!response.succeeded) {
        if (kDebugMode) {
          debugPrint('Location sync failed with HTTP ${response.statusCode}');
        }
        return false;
      }
      _emitSocketLiveLocation(position);
      return true;
    } catch (e) {
      if (kDebugMode) debugPrint('Error updating location: $e');
      return false;
    }
  }

  void _startLocationHeartbeat() {
    _locationHeartbeatTimer?.cancel();
    _locationHeartbeatTimer = Timer.periodic(_locationHeartbeatInterval, (_) {
      if (_disposed ||
          !_isTrackingLocation ||
          !isOnline ||
          _locationHeartbeatRunning) {
        return;
      }
      _locationHeartbeatRunning = true;
      () async {
        try {
          final position = await Geolocator.getCurrentPosition(
            locationSettings:
                const LocationSettings(accuracy: LocationAccuracy.high),
          ).timeout(const Duration(seconds: 20));
          if (_disposed || !_isTrackingLocation || !isOnline) return;
          if (await _updateLocationToServer(position)) {
            _lastSavedPosition = position;
          }
        } catch (e) {
          if (kDebugMode) debugPrint('Location heartbeat failed: $e');
        } finally {
          _locationHeartbeatRunning = false;
        }
      }();
    });
  }

  /// Re-subscribe driver room on the socket using **current** JWT + driver id.
  /// Must not capture stale values from login/session boundaries.
  void _emitWatchEntity() {
    if (!_driverSocketStarted || _disposed) return;
    DriverRealtimeSocketService.instance
        .emitWatchEntity(reason: 'home_controller');
    _syncRideChatSocketSubscription();
  }

  void _syncRideChatSocketSubscription() {
    final svc = DriverRealtimeSocketService.instance;
    if (!_driverSocketStarted || _disposed || !svc.isConnected) return;
    final active = FFAppState().activeRideId;
    if (active <= 0) {
      if (_subscribedRideChatRideId > 0) {
        final rid = _subscribedRideChatRideId;
        svc.emitUnsubscribeRideChat(rid);
        _subscribedRideChatRideId = 0;
        _lastChatBannerMessageId = null;
      }
      return;
    }
    if (_subscribedRideChatRideId == active) return;
    if (_subscribedRideChatRideId > 0) {
      final old = _subscribedRideChatRideId;
      svc.emitUnsubscribeRideChat(old);
    }
    _subscribedRideChatRideId = active;
    _lastChatBannerMessageId = null;
    try {
      svc.emitSubscribeRideChat(active);
      if (kDebugMode) {
        debugPrint('📡 subscribe_ride_chat for ride $active');
      }
    } catch (e) {
      if (kDebugMode) debugPrint('subscribe_ride_chat error: $e');
    }
  }

  void _onRideChatSocketMessageForBanner(dynamic raw) {
    if (_disposed || raw is! Map) return;
    final ctx = appNavigatorKey.currentContext;
    if (ctx == null || !ctx.mounted) return;
    final m = Map<String, dynamic>.from(raw);
    final rid = m['ride_id'] ?? m['rideId'];
    final id = rid is int ? rid : int.tryParse(rid?.toString() ?? '');
    if (id == null || id <= 0) return;
    if (id != FFAppState().activeRideId) return;
    final sidRaw = m['sender_id'] ?? m['senderId'];
    final senderId =
        sidRaw is int ? sidRaw : int.tryParse(sidRaw?.toString() ?? '') ?? 0;
    if (senderId == FFAppState().driverid) return;
    final st =
        (m['sender_type'] ?? m['senderType'])?.toString().toLowerCase() ?? '';
    if (st == 'driver') return;
    final text = (m['message_text'] ?? m['message'])?.toString().trim() ?? '';
    if (text.isEmpty) return;
    final senderName =
        (m['sender_name'] ?? m['senderName'])?.toString().trim() ?? '';
    final msgId = m['id'];
    final mid = msgId is int ? msgId : int.tryParse(msgId?.toString() ?? '');
    if (mid != null && mid == _lastChatBannerMessageId) return;
    if (mid != null) _lastChatBannerMessageId = mid;

    final router = GoRouter.of(ctx);
    final preview = text.length > 120 ? '${text.substring(0, 120)}…' : text;
    showRideChatInAppSnackBar(
      router,
      rideId: id,
      title: senderName.isNotEmpty ? senderName : 'Passenger message',
      preview: preview,
      onOpen: () => openRideChatForRide(router, id),
    );
  }

  /// WebSocket path for lower-latency rider map updates (backend also broadcasts from REST).
  void _emitSocketLiveLocation(Position position) {
    if (!_driverSocketStarted || _disposed) return;
    final rideId = FFAppState().activeRideId;
    if (rideId <= 0) return;
    if (!_normalizedRideStatusBlocksOffline(currentRideStatus)) return;
    try {
      DriverRealtimeSocketService.instance.emitDriverLocation({
        'latitude': position.latitude,
        'longitude': position.longitude,
        'accuracy': position.accuracy,
        'heading': position.heading,
        'speed': position.speed,
        'rideId': rideId,
      });
    } catch (e) {
      if (kDebugMode) debugPrint('Socket live location emit: $e');
    }
  }

  void _stopLocationTracking() {
    _locationHeartbeatTimer?.cancel();
    _locationHeartbeatTimer = null;
    _locationHeartbeatRunning = false;
    _locationSub?.cancel();
    _locationSub = null;
    _stopHeartbeatTimer();
    _isTrackingLocation = false;
    _lastSavedPosition = null;
    _lastNotifyTime = null;
    _lastNotifyPosition = null;
    _availableDriversTimer?.cancel();
    _availableDriversTimer = null;
  }

  void _stopHeartbeatTimer() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
  }

  void setUserLocation(LatLng? loc) {
    currentUserLocation = loc;
    _notify();
  }

  /// Gets a fresh device fix for the map recenter action. Tracking normally
  /// keeps this value current, but it can be null after startup or a GPS pause.
  Future<LatLng?> refreshCurrentLocationForMap() async {
    if (_disposed) return null;

    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        onShowSnackBar(
          'Turn on Location in your phone settings, then try again.',
          isError: true,
        );
        return null;
      }

      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        if (!_hasShownLocationDisclosureThisSession) {
          _hasShownLocationDisclosureThisSession = true;
          final agreed = await onShowLocationDisclosure();
          if (!agreed || _disposed) return null;
        }
        permission = await Geolocator.requestPermission();
      }

      if (permission == LocationPermission.deniedForever) {
        await onShowPermissionDialog();
        return null;
      }
      if (permission == LocationPermission.denied) {
        onShowSnackBar(
          'Allow location access to use your current location.',
          isError: true,
        );
        return null;
      }

      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
        ),
      ).timeout(const Duration(seconds: 15));
      if (_disposed) return null;

      final location = LatLng(position.latitude, position.longitude);
      currentUserLocation = location;
      driverHeading = position.heading;
      _notify();

      // Keep the backend's online-driver marker fresh when the user recenters.
      if (isOnline) {
        unawaited(_updateLocationToServer(position).then<void>((_) {}));
      }
      return location;
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Current-location button could not get a GPS fix: $e');
      }
      onShowSnackBar(
        'Could not get your current location. Check GPS and try again.',
        isError: true,
      );
      return null;
    }
  }

  // ── Socket (singleton service: reconnect + token refresh safe) ─────────────
  void _startDriverSocket() {
    if (_driverSocketStarted) return;
    _driverSocketStarted = true;

    final cb = DriverSocketCallbacks(
      accessTokenProvider: () => FFAppState().accessToken,
      driverIdProvider: () => FFAppState().driverid,
      isDisposed: () => _disposed,
      onSocketRideData: onSocketRideData,
      onRideLocationUpdated: (m) {
        if (_disposed) return;
        final did = m['driver_id'];
        if (did == null) return;
        final myId = FFAppState().driverid;
        if (myId <= 0 || int.tryParse(did.toString()) != myId) return;
        final rideIdRaw = m['ride_id'] ?? m['rideId'];
        final rideId = rideIdRaw is int
            ? rideIdRaw
            : int.tryParse(rideIdRaw?.toString() ?? '');
        if (rideId == null || rideId <= 0) return;
        if (kDebugMode) {
          debugPrint('📍 ride_location_updated → refetch ride $rideId');
        }
        onFetchRideById(rideId);
      },
      onRideChatMessage: _onRideChatSocketMessageForBanner,
      onDriverProfileSocketUpdate: (data) {
        if (_disposed) return;
        _updateVerificationStateFromDriverData(data);
      },
      onReconnected: () {
        if (_disposed) return;
        unawaited(_onSocketReconnected());
      },
      onServerAutoOffline: (_) => _applyServerOffline(reason: 'stale_sweep'),
    );
    DriverRealtimeSocketService.instance.connect(cb);
  }

  Future<void> _onSocketReconnected() async {
    if (_disposed) return;
    final now = DateTime.now();
    final lastSync = _lastReconnectSyncAt;
    if (lastSync != null &&
        now.difference(lastSync) < const Duration(seconds: 3)) {
      return;
    }
    _lastReconnectSyncAt = now;
    _emitWatchEntity();

    final activeRideId = FFAppState().activeRideId;
    if (activeRideId > 0) onFetchRideById(activeRideId);
    if (isOnline && _latestPosition != null) {
      await _updateLocationToServer(_latestPosition!);
    }
    if (isOnline) await _fetchAvailableDrivers();
  }

  void _applyServerOffline({required String reason}) {
    if (_disposed || isActiveRideBlockingOffline) return;
    if (kDebugMode) debugPrint('Driver marked offline by server: $reason');
    isOnline = false;
    FFAppState().isonline = false;
    _stopLocationTracking();
    _notify();
  }

  // ── Incentives & Earnings ──────────────────────────────────────────────────

  /// Fetches driver's active incentives from API and filters to show ONLY currently running ones.
  /// Running incentives have progress_status == 'ongoing'.
  /// The ride count is incremented automatically when rides are completed.
  /// This is called:
  /// 1. On app initialization
  /// 2. After each ride completion via onRideComplete()
  Future<void> _fetchIncentiveData() async {
    try {
      isLoadingIncentives = true;
      _notify();

      final response = await GetDriverIncentivesCall.call(
        token: FFAppState().accessToken,
        driverId: FFAppState().driverid,
      );

      if (_disposed) return;
      if (response.succeeded) {
        final incentivesArray =
            getJsonField(response.jsonBody, r'''$.data''', true);

        if (incentivesArray is List) {
          // 🎯 Filter to show ONLY currently running incentives
          // Completed or locked incentives are hidden from the main panel
          final runningIncentives = incentivesArray
              .where(
                  (item) => (item['progress_status'] ?? 'ongoing') == 'ongoing')
              .toList();

          if (kDebugMode) {
            debugPrint(
                '📊 Incentives fetched: Total=${incentivesArray.length}, Running=${runningIncentives.length}');
            for (var i in runningIncentives) {
              final completed = i['completed_rides'] ?? 0;
              final target = i['target_rides'] ?? 0;
              debugPrint(
                  '  🎯 ${i['incentive']?['name']} - Progress: $completed/$target rides - Status: ${i['progress_status']}');
            }
          }

          // ✅ Check for newly completed incentives
          double newlyCompletedRewards = 0.0;
          List<String> completedIncentiveNames = [];
          for (var item in incentivesArray) {
            final incentiveId = item['id'] ?? 0;
            final status = item['progress_status'] ?? '';
            if (status == 'completed' &&
                !_completedIncentiveIds.contains(incentiveId)) {
              _completedIncentiveIds.add(incentiveId);
              final name = item['incentive']?['name'] ?? 'Incentive';
              final reward =
                  double.tryParse((item['reward_amount'] ?? '0').toString()) ??
                      0.0;
              newlyCompletedRewards += reward;
              completedIncentiveNames.add(name);
              debugPrint(
                  '🎉 Newly completed incentive detected: $name - Reward: ₹$reward');
            }
          }

          // ✅ Trigger wallet update for newly completed incentives
          if (newlyCompletedRewards > 0) {
            debugPrint(
                '💰 Adding ₹$newlyCompletedRewards to wallet for completed incentives');
            await _addIncentiveRewardToWallet(
                newlyCompletedRewards, completedIncentiveNames);
          }

          // Max completed rides among active quests (legacy / debug; UI uses per-tier counts).
          currentRides = 0;
          for (final item in runningIncentives) {
            final completed = item['completed_rides'] ?? 0;
            if (completed > currentRides) currentRides = completed;
          }

          if (kDebugMode) {
            debugPrint('✅ Updated ride count: $currentRides rides completed');
          }

          totalIncentiveEarned = 0.0;
          for (final item in incentivesArray) {
            if (item['progress_status'] == 'completed') {
              final rewardStr = item['reward_amount'] ?? '0';
              totalIncentiveEarned +=
                  double.tryParse(rewardStr.toString()) ?? 0.0;
            }
          }

          incentivePotentialBonus = 0.0;
          for (final item in runningIncentives) {
            incentivePotentialBonus +=
                double.tryParse((item['reward_amount'] ?? '0').toString()) ??
                    0.0;
          }

          // Convert to IncentiveTier objects for UI display (per-quest progress).
          incentiveTiers = runningIncentives.map<IncentiveTier>((item) {
            final inc = item['incentive'];
            return IncentiveTier(
              id: item['id'] ?? 0,
              targetRides: item['target_rides'] ?? 0,
              completedRides: item['completed_rides'] ?? 0,
              rewardAmount: double.tryParse(
                    (item['reward_amount'] ?? '0').toString(),
                  ) ??
                  0.0,
              isLocked: false,
              description: inc?['name'],
              startTime: inc?['start_time']?.toString(),
              endTime: inc?['end_time']?.toString(),
              recurrenceType: inc?['recurrence_type']?.toString(),
            );
          }).toList()
            ..sort((a, b) => a.targetRides.compareTo(b.targetRides));
        } else {
          if (kDebugMode) {
            debugPrint(
                '⚠️ Incentives response had no data list; keeping last successful values.');
          }
        }
      } else {
        if (kDebugMode) {
          debugPrint(
              '⚠️ Incentives request failed (HTTP ${response.statusCode}); keeping last successful values.');
        }
      }
    } catch (e) {
      if (kDebugMode) debugPrint('Error fetching incentive data: $e');
    } finally {
      if (!_disposed) {
        isLoadingIncentives = false;
        _notify();
      }
    }
  }

  /// Add completed incentive reward to wallet
  Future<void> _addIncentiveRewardToWallet(
      double amount, List<String> incentiveNames) async {
    try {
      if (kDebugMode) {
        debugPrint(
            '💰 Processing wallet update for ₹$amount (${incentiveNames.length} incentives)');
      }

      final res = await AddMoneyToWalletCall.call(
        driverId: FFAppState().driverid,
        amount: amount,
        currency: 'INR',
        token: FFAppState().accessToken,
      );

      if (res.succeeded) {
        if (kDebugMode) {
          debugPrint(
              '✅ Incentive reward ₹$amount added to wallet successfully!');
        }
        onShowSnackBar('incentive_reward_added', isError: false);
      } else {
        if (kDebugMode) {
          debugPrint(
              '⚠️ Failed to add incentive reward to wallet: ${res.statusCode}');
        }
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ Error adding incentive reward to wallet: $e');
      }
    }
  }

  Future<void> _fetchTodayEarnings() async {
    try {
      isLoadingEarnings = true;
      _notify();

      final response = await DriverRepository.instance.getTodayEarnings(
        driverId: FFAppState().driverid,
        token: FFAppState().accessToken,
        period: 'daily',
      );

      if (_disposed) return;
      if (response.succeeded) {
        final data = response.jsonBody['data'];
        todayTotal = _asDouble(data['totalEarnings']);
        todayRideCount = data['totalRides'] ?? 0;
        // NOTE:
        // `walletEarnings` in this endpoint means earnings from wallet-paid rides,
        // not the driver's actual wallet balance shown on Home.
        final walletRes = await GetWalletCall.call(
          driverId: FFAppState().driverid,
          token: FFAppState().accessToken,
        );
        if (walletRes.succeeded) {
          todayWallet =
              _asDouble(GetWalletCall.walletBalance(walletRes.jsonBody));
        } else {
          // Keep previously loaded wallet value if wallet API fails.
          // `walletEarnings` is not wallet balance; it is only wallet-paid ride sum.
          if (kDebugMode) {
            debugPrint(
                'Wallet API failed, keeping previous todayWallet value.');
          }
        }
        final rides = data['rides'] as List? ?? [];
        if (rides.isNotEmpty) {
          lastRideAmount = _asDouble(rides.first['amount']);
        }
      }
    } catch (e) {
      if (kDebugMode) debugPrint('Earnings error: $e');
    } finally {
      if (!_disposed) {
        isLoadingEarnings = false;
        _notify();
      }
    }
  }

  Future<void> fetchTodayEarnings() => _fetchTodayEarnings();
  Future<void> fetchIncentiveData() => _fetchIncentiveData();

  Future<void> _fetchCaptainDashboard() async {
    final token = FFAppState().accessToken;
    if (token.isEmpty || FFAppState().driverid <= 0) return;
    try {
      isLoadingCaptainDashboard = true;
      _notify();
      final res =
          await DriverRepository.instance.fetchAppDashboard(token: token);
      if (_disposed) return;
      if (res.succeeded) {
        final d = DriverAppDashboardCall.data(res.jsonBody);
        captainDashboardSummary =
            d != null ? DriverDashboardSummary.fromJson(d) : null;
        if (d != null && d.containsKey('current_active_ride')) {
          final activeRide = d['current_active_ride'];
          final activeRideId = activeRide is Map
              ? int.tryParse(
                      '${activeRide['ride_id'] ?? activeRide['id'] ?? ''}') ??
                  0
              : 0;
          if (activeRideId > 0) {
            FFAppState().activeRideId = activeRideId;
            final status = activeRide['ride_status']?.toString() ?? '';
            if (status.isNotEmpty) FFAppState().activeRideStatus = status;
          } else {
            FFAppState().activeRideId = 0;
            FFAppState().activeRideStatus = '';
          }
        }
      } else {
        captainDashboardSummary = null;
      }
    } catch (e) {
      if (kDebugMode) debugPrint('Captain dashboard: $e');
      captainDashboardSummary = null;
    } finally {
      if (!_disposed) {
        isLoadingCaptainDashboard = false;
        _notify();
      }
    }
  }

  Future<void> refreshCaptainDashboard() => _fetchCaptainDashboard();

  void setRideStatus(String status) {
    currentRideStatus = status;
    _adjustLocationFilter(status);
    _notify();
  }

  void onRideComplete() {
    if (_disposed) return;
    currentRideStatus = 'IDLE';
    _notify();
    debugPrint('🔄 Ride completed. Refreshing earnings and incentives...');
    _fetchTodayEarnings();
    _fetchCaptainDashboard();
    _fetchIncentiveData(); // ✅ Explicitly refresh incentives to update ride count
  }

  // ── Lifecycle ──────────────────────────────────────────────────────────────

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _updateVerificationStateFromDriverData(dynamic rawData) {
    if (rawData == null) return;
    final data = rawData is Map ? Map<String, dynamic>.from(rawData) : null;
    if (data == null) return;
    final source = data['data'] is Map
        ? Map<String, dynamic>.from(data['data'] as Map)
        : data;

    // Doc completion: only trust explicit `all_uploaded` (avoid `{}` → false).
    if (source.containsKey('kyc_doc_status')) {
      final doc = source['kyc_doc_status'];
      if (doc is Map && doc.containsKey('all_uploaded')) {
        _kycDocStatusFromApi = true;
        final rawDocuments = doc['documents'];
        if (rawDocuments is Map) {
          _hasAnyDocumentsUploaded =
              rawDocuments.values.any((value) => value == true);
          const labels = <String, String>{
            'profile_image': 'Profile photo',
            'license_front': 'Driving licence front',
            'license_back': 'Driving licence back',
            'license_number': 'Driving licence number',
            'aadhaar_front': 'Aadhaar front',
            'pan_image': 'PAN card',
            'vehicle_image': 'Vehicle photo',
            'rc_front': 'Vehicle RC front',
            'rc_back': 'Vehicle RC back',
          };
          // Aadhaar backside is an optional field retained by older API
          // versions for compatibility; only these documents are required.
          _missingRequiredDocuments = labels.entries
              .where((entry) => rawDocuments[entry.key] != true)
              .map((entry) => entry.value)
              .toList(growable: false);
          _allDocumentsUploaded =
              doc['all_uploaded'] == true || _missingRequiredDocuments.isEmpty;
        } else {
          _allDocumentsUploaded = doc['all_uploaded'] == true;
        }
      } else if (doc is Map && doc['documents'] is Map) {
        _hasAnyDocumentsUploaded =
            (doc['documents'] as Map).values.any((value) => value == true);
      }
    }

    // Partial payloads (e.g. socket location) must not clear KYC fields.
    final hasExplicitKyc = source.containsKey('kyc_status') ||
        source.containsKey('document_status') ||
        source.containsKey('verification_status');
    if (!hasExplicitKyc) {
      _notify();
      return;
    }

    final dynamicStatus = source['kyc_status'] ??
        source['document_status'] ??
        source['verification_status'];
    final nextStatus = (dynamicStatus ?? '').toString().trim();

    // Do not wipe a known approval when API sends empty/null status on partial updates.
    if (nextStatus.isEmpty && verificationStatus.isNotEmpty) {
      _notify();
      return;
    }

    final hasExplicitReason = source.containsKey('kyc_rejection_reason') ||
        source.containsKey('document_rejection_reason') ||
        source.containsKey('rejection_reason') ||
        source.containsKey('reject_reason') ||
        source.containsKey('reason');
    final dynamicReason = hasExplicitReason
        ? (source['kyc_rejection_reason'] ??
            source['document_rejection_reason'] ??
            source['rejection_reason'] ??
            source['reject_reason'] ??
            source['reason'])
        : verificationRejectionReason;
    final nextReason = (dynamicReason ?? '').toString().trim();

    if (nextStatus == verificationStatus &&
        nextReason == verificationRejectionReason) {
      _notify();
      return;
    }

    verificationStatus = nextStatus;
    verificationRejectionReason = nextReason;
    if (nextStatus.isNotEmpty) {
      FFAppState().kycStatus = nextStatus;
    }

    _notify();
  }

  double _asDouble(dynamic value) {
    if (value is num) return value.toDouble();
    return double.tryParse(value?.toString() ?? '0') ?? 0.0;
  }

  @override
  void dispose() {
    _disposed = true;
    FFAppState().removeListener(_onFfAppStateForRideChat);
    _stopLocationTracking();
    try {
      if (_subscribedRideChatRideId > 0) {
        DriverRealtimeSocketService.instance
            .emitUnsubscribeRideChat(_subscribedRideChatRideId);
      }
    } catch (_) {}
    DriverRealtimeSocketService.instance.dispose();
    super.dispose();
  }
}
