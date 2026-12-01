import '/flutter_flow/flutter_flow_util.dart';
import '/index.dart';
import '/backend/api_requests/api_calls.dart';
import '/notifications/ride_chat_in_app_banner.dart';
import '/auth/login_timestamp.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

class SplashWidget extends StatefulWidget {
  const SplashWidget({super.key});

  static String routeName = 'Splash';
  static String routePath = '/splash';

  @override
  State<SplashWidget> createState() => _SplashWidgetState();
}

class _SplashWidgetState extends State<SplashWidget> {
  bool _isResolving = false;
  String? _routeError;

  @override
  void initState() {
    super.initState();

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _resolveStartupRoute();
    });
  }

  Future<void> _resolveStartupRoute() async {
    if (_isResolving) return;
    _isResolving = true;
    if (mounted) setState(() => _routeError = null);
    try {
      debugPrint('UGO_SPLASH: Starting navigation check...');
      // 1. Check if user is Logged In (OTP Verified)
      if (FFAppState().isLoggedIn) {
        debugPrint('UGO_SPLASH: User is Logged In. Checking registration...');
        // 2. Check if Registration is Complete
        if (FFAppState().isRegistered) {
          debugPrint('UGO_SPLASH: User is Registered. Going to Home.');
          // ✅ Logged In & Registered -> Go Home
          context.goNamed(HomeWidget.routeName);
        } else {
          // A persisted onboarding flag can be stale (for example, an older
          // app build may have sent an incompatible signup payload). Before
          // resuming registration, ask the TEST/LIVE API whether this verified
          // phone already belongs to a driver. Existing drivers go straight
          // to Home; only an explicit 404 resumes new-driver onboarding.
          final mobile = FFAppState().mobileNo;
          if (mobile > 0 && FirebaseAuth.instance.currentUser != null) {
            final loginResult = await LoginCall.call(
              mobile: mobile,
              fcmToken: FFAppState().fcmToken,
            );
            if (!mounted) return;

            if (loginResult.succeeded) {
              final body = loginResult.jsonBody;
              final rawId = getJsonField(body, r'$.data.id');
              final driverId = rawId is num
                  ? rawId.toInt()
                  : int.tryParse(rawId?.toString() ?? '') ?? 0;
              final accessToken = LoginCall.accessToken(body) ?? '';
              final refreshToken = LoginCall.refreshToken(body) ?? '';

              if (driverId > 0 && accessToken.isNotEmpty) {
                FFAppState().update(() {
                  FFAppState().isLoggedIn = true;
                  FFAppState().isRegistered = true;
                  FFAppState().registrationStep = 4;
                  FFAppState().driverid = driverId;
                  FFAppState().accessToken = accessToken;
                  FFAppState().refreshToken = refreshToken;
                });
                lastLoginTime = DateTime.now();
                syncDriverRideChatFcmRegistration();
                debugPrint(
                    'UGO_SPLASH: Existing driver $driverId restored. Going to Home.');
                context.goNamed(HomeWidget.routeName);
                return;
              }

              setState(() {
                _routeError =
                    'The driver account was found, but the login response was incomplete. Please retry.';
              });
              return;
            }

            // A 404 is the only response that means this is a new driver.
            // Keep the driver on a retry screen for network/auth/server errors
            // instead of incorrectly sending an existing account to signup.
            if (loginResult.statusCode != 404) {
              final message =
                  getJsonField(loginResult.jsonBody, r'$.message')?.toString();
              setState(() {
                _routeError =
                    'We could not confirm your driver account (HTTP ${loginResult.statusCode}). '
                    '${message == null || message == 'null' ? 'Please retry.' : message}';
              });
              return;
            }
          }

          // ⚠️ Logged In BUT Not Registered -> Resume from where user stopped
          final registrationStep = FFAppState().registrationStep;
          debugPrint(
              'UGO_SPLASH: User is NOT Registered. Step: $registrationStep');

          // Route based on current registration step
          if (registrationStep >= 4) {
            debugPrint('UGO_SPLASH: Going to Home (Step 4+).');
            context.goNamed(HomeWidget.routeName);
          } else if (registrationStep >= 2) {
            debugPrint('UGO_SPLASH: Going to ChooseVehicle (Step 2 or 3).');
            // Step 2: ChooseVehicle
            context.goNamed(ChooseVehicleWidget.routeName);
          } else {
            debugPrint('UGO_SPLASH: Going to FirstDetails (Step 0 or 1).');
            // Step 0, 1, or unset: Start from FirstDetails
            context.goNamed(
              FirstdetailsWidget.routeName,
              queryParameters: {
                'mobile': serializeParam(
                  FFAppState().mobileNo,
                  ParamType.int,
                ),
              }.withoutNulls,
            );
          }
        }
      } else {
        // ❌ Not Logged In -> Go to Language Select if needed
        final storedLocale = FFLocalizations.getStoredLocale();
        if (storedLocale == null) {
          context.goNamed(LanguageSelectWidget.routeName);
        } else {
          context.goNamed(LoginWidget.routeName);
        }
      }
    } finally {
      _isResolving = false;
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final routeError = _routeError;
    if (routeError != null) {
      return Scaffold(
        backgroundColor: Colors.white,
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.cloud_off, color: AppColors.primary, size: 42),
                  const SizedBox(height: 16),
                  Text(routeError, textAlign: TextAlign.center),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: _isResolving ? null : _resolveStartupRoute,
                    child: const Text('Retry'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return const Scaffold(
      backgroundColor:
          Colors.white, // Ensure background isn't black during load
      body: Center(
        child: CircularProgressIndicator(
          color: AppColors.primary, // Match your brand color
        ),
      ),
    );
  }
}
