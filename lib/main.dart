import 'dart:async';
import 'dart:ui' show PlatformDispatcher;
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show debugPrint, kDebugMode, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_web_plugins/url_strategy.dart';
import 'auth/firebase_auth/firebase_user_provider.dart';
import 'auth/firebase_auth/auth_util.dart';
import 'backend/firebase/firebase_config.dart';
import '/flutter_flow/flutter_flow_theme.dart';
import 'providers/ride_provider.dart';
import 'flutter_flow/flutter_flow_util.dart';
import 'flutter_flow/internationalization.dart';
import '/services/voice_service.dart';
import 'flutter_flow/firebase_app_check_util.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
// ✅ IMPORT API MANAGER & LOGIN
import '/backend/api_requests/api_manager.dart';
import '/notifications/ride_chat_in_app_banner.dart';
import '/services/ride_notification_service.dart';
import '/services/firebase_remote_config_service.dart';
import '/services/install_referrer_service.dart';
import '/services/ride_alert_audio_service.dart';
import '/services/floating_bubble_service.dart';
import '/services/driver_realtime_socket_service.dart';
import '/services/session_teardown.dart';
import '/services/local_diagnostic_log.dart';
import '/login/login_widget.dart';

/// Hot restart / engine detach tears down native audioplayers before the Dart
/// [AudioPlayer.dispose] cancels its EventChannel — benign, very noisy in logs.
bool _isIgnorableAudioplayersMissingPlugin(Object error) {
  if (error is! MissingPluginException) return false;
  final m = '${error.message}';
  return m.contains('xyz.luan/audioplayers') && m.contains('events');
}

void main() {
  runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();
    try {
      await LocalDiagnosticLog.instance.initialize();
    } catch (e) {
      debugPrint('UGO_DIAGNOSTICS: local logging unavailable: $e');
    }
    GoRouter.optionURLReflectsImperativeAPIs = true;
    usePathUrlStrategy();

    // ✅ Initialize AppState immediately so it is guaranteed to exist for runApp
    final appState = FFAppState();

    // ✅ Wrap all pre-flight async calls in a try-catch.
    // This guarantees that if a background service or plugin crashes,
    // it won't skip runApp() and cause a permanent white screen.
    try {
      debugPrint('UGO_STARTUP: Stopping lingering audio...');
      await RideAlertAudioService.stopLingeringAlertAudio();

      debugPrint('UGO_STARTUP: Initializing Firebase...');
      await initFirebase();

      debugPrint('UGO_STARTUP: Initializing Remote Config...');
      // Initialize Firebase Remote Config (for secure Razorpay keys) with a timeout
      if (!kIsWeb) {
        await FirebaseRemoteConfigService().initialize().timeout(
              const Duration(seconds: 5),
              onTimeout: () => debugPrint('UGO_STARTUP: Remote Config Timeout'),
            );
      }

      // Before FCM / notifications touch FFAppState.fcmToken (writes prefs).
      debugPrint('UGO_STARTUP: Loading App State...');
      await appState.initializePersistedState();

      debugPrint('UGO_STARTUP: Initializing Notifications...');
      if (!kIsWeb) {
        await RideNotificationService().initialize().timeout(
              const Duration(seconds: 5),
              onTimeout: () => debugPrint('UGO_STARTUP: Notifications Timeout'),
            );

        await RideNotificationService().cancelRideNotification();
      }

      debugPrint('UGO_STARTUP: Initializing Voice Service...');
      if (!kIsWeb) {
        await VoiceService().initFromStorage();
        await VoiceService().stop();
      }

      debugPrint('UGO_STARTUP: Initializing Theme...');
      await FlutterFlowTheme.initialize();

      debugPrint(
          'UGO_STARTUP: Sync driver bubble / FGS with persisted online state...');
      try {
        if (!kIsWeb && Platform.isAndroid) {
          if (appState.isonline) {
            final ok = await FloatingBubbleService.checkOverlayPermission();
            if (ok) {
              await FloatingBubbleService.startFloatingBubble(
                overlaySuppressedInitially: true,
              );
              await FloatingBubbleService.setBubbleOverlaySuppressed(true);
            }
          } else {
            await FloatingBubbleService.stopFloatingBubble();
          }
        }
      } catch (e) {
        debugPrint('UGO_STARTUP: bubble sync skipped: $e');
      }

      debugPrint('UGO_STARTUP: Finalizing localizations...');
      await InstallReferrerService.captureReferralCodeIfAvailable();
      await FFLocalizations.initialize();
      await initializeFirebaseAppCheck();
    } catch (e, stack) {
      debugPrint('UGO_STARTUP_ERROR: Initialization failed before runApp: $e');
      unawaited(LocalDiagnosticLog.instance.error(
        'startup_initialization_failed',
        error: e,
        stack: stack,
      ));
      if (!kIsWeb) {
        FirebaseCrashlytics.instance.recordError(e, stack, fatal: true);
      }
    }

    // Error handling: present + report to Crashlytics
    FlutterError.onError = (details) {
      if (_isIgnorableAudioplayersMissingPlugin(details.exception)) {
        return;
      }
      FlutterError.presentError(details);
      unawaited(LocalDiagnosticLog.instance.error(
        'flutter_framework_error',
        error: details.exception,
        stack: details.stack,
        fields: {'silent': details.silent},
      ));
      if (!kIsWeb) {
        final isOverflow =
            details.exceptionAsString().contains('RenderFlex overflowed');
        if (details.silent || isOverflow) {
          FirebaseCrashlytics.instance.recordFlutterError(details);
        } else {
          FirebaseCrashlytics.instance.recordFlutterFatalError(details);
        }
      }
    };
    if (!kIsWeb) {
      PlatformDispatcher.instance.onError = (error, stack) {
        if (_isIgnorableAudioplayersMissingPlugin(error)) {
          return true;
        }
        unawaited(LocalDiagnosticLog.instance.error(
          'uncaught_platform_error',
          error: error,
          stack: stack,
        ));
        FirebaseCrashlytics.instance.recordError(error, stack, fatal: true);
        return true;
      };
    }

    // ✅ runApp is now 100% guaranteed to fire, preventing the white screen of death.
    runApp(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: appState),
        ChangeNotifierProvider(create: (_) => RideState()),
      ],
      child: const MyApp(),
    ));
  }, (Object error, StackTrace stack) {
    if (_isIgnorableAudioplayersMissingPlugin(error)) {
      return;
    }
    unawaited(LocalDiagnosticLog.instance.error(
      'uncaught_async_error',
      error: error,
      stack: stack,
    ));
    if (!kIsWeb) {
      FirebaseCrashlytics.instance.recordError(error, stack, fatal: false);
    }
    if (kDebugMode) {
      debugPrint('Uncaught error: $error\n$stack');
    }
  });
}

class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();

  static _MyAppState of(BuildContext context) =>
      context.findAncestorStateOfType<_MyAppState>()!;
}

class _MyAppState extends State<MyApp> with WidgetsBindingObserver {
  Locale? _locale;

  late AppStateNotifier _appStateNotifier;
  late GoRouter _router;

  String getRoute([RouteMatch? routeMatch]) {
    final RouteMatch lastMatch =
        routeMatch ?? _router.routerDelegate.currentConfiguration.last;
    final RouteMatchList matchList = lastMatch is ImperativeRouteMatch
        ? lastMatch.matches
        : _router.routerDelegate.currentConfiguration;
    return matchList.uri.toString();
  }

  List<String> getRouteStack() =>
      _router.routerDelegate.currentConfiguration.matches
          .map((e) => getRoute(e))
          .toList();
  late Stream<BaseAuthUser> userStream;

  Future<void> _showForcedLogoutDialog(
      {required bool anotherDevice, bool blocked = false}) async {
    final ctx = appNavigatorKey.currentContext;
    if (ctx == null || !ctx.mounted) return;
    await showDialog<void>(
      context: ctx,
      barrierDismissible: false,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Session Ended'),
          content: Text(
            blocked
                ? 'Your account has been blocked. Please contact support.'
                : anotherDevice
                    ? 'Your account was logged in on another device. Please login again.'
                    : 'Your session expired. Please login again.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('OK'),
            ),
          ],
        );
      },
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    // ✅ Safe place to enable Wakelock (Activity is fully attached to the view)
    WakelockPlus.enable().catchError((e) => debugPrint('Wakelock error: $e'));

    _appStateNotifier = AppStateNotifier.instance;
    _router = createRouter(_appStateNotifier);

    debugPrint('UGO_STARTUP: Checking stored locale...');
    _loadStoredLocale();

    debugPrint('UGO_STARTUP: Starting User Stream...');
    userStream = ugoDriverFirebaseUserStream()
      ..listen((user) {
        debugPrint(
            'UGO_STARTUP: User state changed: ${user.uid != null ? "Logged In" : "Logged Out"}');
        _appStateNotifier.update(user);
      });
    // Dismiss splash after 200ms; re-check at 1.5s as a hard safety net
    // in case the first notify didn't trigger a GoRouter rebuild.
    Future.delayed(const Duration(milliseconds: 200), () {
      if (_appStateNotifier.showSplashImage) {
        debugPrint('UGO_STARTUP: Safety stop of Splash Image (200ms)');
        _appStateNotifier.stopShowingSplashImage();
      }
    });
    Future.delayed(const Duration(milliseconds: 1500), () {
      if (_appStateNotifier.showSplashImage) {
        debugPrint('UGO_STARTUP: Hard safety stop of Splash Image (1.5s)');
        _appStateNotifier.stopShowingSplashImage();
      }
    });

    ApiManager.onAccessTokenRefreshed = () {
      syncDriverRideChatFcmRegistration();
      // New JWT (session) — recycle Socket.IO so handshake auth matches REST.
      DriverRealtimeSocketService.instance.reconnectWithLatestToken();
    };

    // ✅ REGISTER GLOBAL LOGOUT LISTENER
    // Called by AuthSessionGuard only when the SERVER ended the session (expired /
    // revoked refresh, another device, blocked, account gone) — never for network
    // errors or permission 403s — and at most once per burst of 401s.
    ApiManager.onUnauthenticated = (reason) {
      final r = reason ?? '';
      final hadSession =
          FFAppState().isLoggedIn || FFAppState().accessToken.isNotEmpty;
      debugPrint('[auth] forced logout ($r)');
      final isAnotherDevice =
          r == 'SESSION_REPLACED' || r.contains('another_device');
      final isBlocked = r == 'ACCOUNT_BLOCKED';
      unawaited(() async {
        await tearDownDriverSession(appNavigatorKey.currentContext);
        if (!hadSession) return;
        _router.goNamed(LoginWidget.routeName);
        await Future<void>.delayed(const Duration(milliseconds: 120));
        await _showForcedLogoutDialog(
            anotherDevice: isAnotherDevice, blocked: isBlocked);
      }());
    };
  }

  void setLocale(String language) {
    safeSetState(() => _locale = createLocale(language));
    VoiceService().setLanguage(language);
  }

  void _loadStoredLocale() {
    final stored = FFLocalizations.getStoredLocale();
    if (stored != null) {
      safeSetState(() => _locale = stored);
      VoiceService().setLanguage(stored.languageCode);
    }
  }

  void setThemeMode(ThemeMode mode) {
    safeSetState(() {
      FlutterFlowTheme.saveThemeMode(mode);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    unawaited(LocalDiagnosticLog.instance.event(
      'app_lifecycle',
      fields: {'state': state.name},
    ));
    if (state == AppLifecycleState.resumed) {
      WakelockPlus.enable();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      WakelockPlus.disable();
    } else if (state == AppLifecycleState.detached) {
      WakelockPlus.disable();
      // Native foreground service + bubble are tied to OFFLINE / logout — not app detach.
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp.router(
      scaffoldMessengerKey: appScaffoldMessengerKey,
      debugShowCheckedModeBanner: false,
      title: 'ugo_driver',
      localizationsDelegates: const [
        FFLocalizationsDelegate(),
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        FallbackMaterialLocalizationDelegate(),
        FallbackCupertinoLocalizationDelegate(),
      ],
      locale: _locale,
      supportedLocales: const [
        Locale('en'),
        Locale('te'),
        Locale('hi'),
      ],
      theme: ThemeData(
        brightness: Brightness.light,
        useMaterial3: false,
      ),
      // darkTheme: ThemeData(
      //   brightness: Brightness.dark,
      //   useMaterial3: false,
      // ),
      themeMode: FlutterFlowTheme.themeMode,
      routerConfig: _router,
    );
  }
}
