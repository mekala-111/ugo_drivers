import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:ugo_driver/SplashWidget/splashwidget.dart';

import '/auth/base_auth_user_provider.dart';

import '/flutter_flow/flutter_flow_util.dart';

import '/index.dart';
import '/widgets/error_boundary.dart';

export 'package:go_router/go_router.dart';
export 'serialization_util.dart';
// import '/aadhaar/aadhaar_update.dart';

const kTransitionInfoKey = '__transition_info__';

GlobalKey<NavigatorState> appNavigatorKey = GlobalKey<NavigatorState>();

/// Global SnackBars (e.g. ride-chat banner while not on chat route).
GlobalKey<ScaffoldMessengerState> appScaffoldMessengerKey =
    GlobalKey<ScaffoldMessengerState>();

class AppStateNotifier extends ChangeNotifier {
  AppStateNotifier._();

  static AppStateNotifier? _instance;
  static AppStateNotifier get instance => _instance ??= AppStateNotifier._();

  BaseAuthUser? initialUser;
  BaseAuthUser? user;
  bool showSplashImage = true;
  String? _redirectLocation;

  /// Determines whether the app will refresh and build again when a sign
  /// in or sign out happens. This is useful when the app is launched or
  /// on an unexpected logout. However, this must be turned off when we
  /// intend to sign in/out and then navigate or perform any actions after.
  /// Otherwise, this will trigger a refresh and interrupt the action(s).
  bool notifyOnAuthChange = true;

  // Keep splash visibility independent from Firebase transient null states.
  bool get loading => showSplashImage;
  // App uses persisted FFAppState login in addition to Firebase auth.
  bool get loggedIn => (user?.loggedIn ?? false) || FFAppState().isLoggedIn;
  bool get initiallyLoggedIn => initialUser?.loggedIn ?? false;
  bool get shouldRedirect => loggedIn && _redirectLocation != null;

  String getRedirectLocation() => _redirectLocation!;
  bool hasRedirect() => _redirectLocation != null;
  void setRedirectLocationIfUnset(String loc) => _redirectLocation ??= loc;
  void clearRedirectLocation() => _redirectLocation = null;

  /// Mark as not needing to notify on a sign in / out when we intend
  /// to perform subsequent actions (such as navigation) afterwards.
  void updateNotifyOnAuthChange(bool notify) => notifyOnAuthChange = notify;

  void update(BaseAuthUser newUser) {
    final shouldUpdate =
        user?.uid == null || newUser.uid == null || user?.uid != newUser.uid;
    initialUser ??= newUser;
    user = newUser;

    // ✅ Optimization: Dismiss splash screen immediately as soon as we have a user
    if (newUser.uid != null && showSplashImage) {
      showSplashImage = false;
    }

    // Refresh the app on auth change unless explicitly marked otherwise.
    // No need to update unless the user has changed.
    if (notifyOnAuthChange && shouldUpdate) {
      notifyListeners();
    }
    // Once again mark the notifier as needing to update on auth change
    // (in order to catch sign in / out events).
    updateNotifyOnAuthChange(true);
  }

  void stopShowingSplashImage() {
    showSplashImage = false;
    notifyListeners();
  }
}

GoRouter createRouter(AppStateNotifier appStateNotifier) => GoRouter(
      initialLocation: '/',
      debugLogDiagnostics: true,
      extraCodec: const TransitionInfoCodec(),
      refreshListenable: appStateNotifier,
      navigatorKey: appNavigatorKey,
      errorBuilder: (context, state) => appStateNotifier.loggedIn
          ? const ErrorBoundary(child: HomeWidget())
          : const LoginWidget(),
      routes: [
        FFRoute(
          name: '_initialize',
          path: '/',
          builder: (context, _) {
            // ✅ Smart Routing optimization:
            // 1. Not Logged In -> Go to Login
            if (!appStateNotifier.loggedIn) {
              return const LoginWidget();
            }
            // 2. Logged In & Fully Registered -> Go directly to Home
            if (FFAppState().isRegistered) {
              return const ErrorBoundary(child: HomeWidget());
            }
            // 3. Logged In but NOT Registered -> Go to Splash to handle branching logic
            //    (This handles partially completed registration steps).
            return const SplashWidget();
          },
        ),
        FFRoute(
          name: LoginWidget.routeName,
          path: LoginWidget.routePath,
          builder: (context, params) => LoginWidget(
            referalcode: params.getParam(
              'referalcode',
              ParamType.String,
            ),
          ),
        ),
        FFRoute(
          name: LanguageSelectWidget.routeName,
          path: LanguageSelectWidget.routePath,
          builder: (context, params) => const LanguageSelectWidget(),
        ),
        FFRoute(
          name: OtpverificationWidget.routeName,
          path: OtpverificationWidget.routePath,
          builder: (context, params) => OtpverificationWidget(
            mobile: params.getParam(
              'mobile',
              ParamType.int,
            ),
            referalcode: params.getParam(
              'referalcode',
              ParamType.String,
            ),
          ),
        ),
        FFRoute(
          name: PrivacypolicyWidget.routeName,
          path: PrivacypolicyWidget.routePath,
          builder: (context, params) => const PrivacypolicyWidget(),
        ),
        FFRoute(
          name: TermsConditionsWidget.routeName,
          path: TermsConditionsWidget.routePath,
          builder: (context, params) => const TermsConditionsWidget(),
        ),
        FFRoute(
          name: PrivacyPolicyPageWidget.routeName,
          path: PrivacyPolicyPageWidget.routePath,
          builder: (context, params) => const PrivacyPolicyPageWidget(),
        ),
        FFRoute(
          name: BackgroundLocationNoticeWidget.routeName,
          path: BackgroundLocationNoticeWidget.routePath,
          builder: (context, params) => const BackgroundLocationNoticeWidget(),
        ),
        FFRoute(
          name: ServiceoptionsWidget.routeName,
          path: ServiceoptionsWidget.routePath,
          builder: (context, params) => const ServiceoptionsWidget(),
        ),
        FFRoute(
          name: SplashWidget.routeName,
          path: SplashWidget.routePath,
          builder: (context, params) => const SplashWidget(),
        ),

        FFRoute(
          name: HomeWidget.routeName,
          path: HomeWidget.routePath,
          builder: (context, params) =>
              const ErrorBoundary(child: HomeWidget()),
        ),
        FFRoute(
          name: AccountManagementWidget.routeName,
          path: AccountManagementWidget.routePath,
          builder: (context, params) => const AccountManagementWidget(),
        ),
        FFRoute(
          name: SupportWidget.routeName,
          path: SupportWidget.routePath,
          builder: (context, params) => const SupportWidget(),
        ),
        FFRoute(
          name: WalletWidget.routeName,
          path: WalletWidget.routePath,
          builder: (context, params) =>
              const ErrorBoundary(child: WalletWidget()),
        ),
        FFRoute(
          name: DriverPackagesWidget.routeName,
          path: DriverPackagesWidget.routePath,
          builder: (context, params) => const ErrorBoundary(child: DriverPackagesWidget()),
        ),
        FFRoute(
          name: DriverTransactionsWidget.routeName,
          path: DriverTransactionsWidget.routePath,
          builder: (context, params) {
            final driverId = params.getParam(
                  'driverId',
                  ParamType.int,
                ) ??
                0;
            final token = params.getParam(
                  'token',
                  ParamType.String,
                ) ??
                '';
            return ErrorBoundary(
              child: DriverTransactionsWidget(
                driverId: driverId,
                token: token,
              ),
            );
          },
        ),
        FFRoute(
          name: AddMoneyWidget.routeName,
          path: AddMoneyWidget.routePath,
          builder: (context, params) => const AddMoneyWidget(),
        ),
        FFRoute(
          name: AddBankAccountWidget.routeName,
          path: AddBankAccountWidget.routePath,
          builder: (context, params) => const AddBankAccountWidget(),
        ),
        FFRoute(
          name: WithdrawWidget.routeName,
          path: WithdrawWidget.routePath,
          builder: (context, params) => WithdrawWidget(
            bankAccountNumber: params.getParam(
              'bankAccountNumber',
              ParamType.String,
            ),
            ifscCode: params.getParam(
              'ifscCode',
              ParamType.String,
            ),
            accountHolderName: params.getParam(
              'accountHolderName',
              ParamType.String,
            ),
            fundAccountId: params.getParam(
              'fundAccountId',
              ParamType.String,
            ),
            walletAmount: params.getParam(
              'walletAmount',
              ParamType.String,
            ),
          ),
        ),
        FFRoute(
          name: PaymentsPageWidget.routeName,
          path: PaymentsPageWidget.routePath,
          builder: (context, params) => const PaymentsPageWidget(),
        ),
        FFRoute(
          name: ScanToBookWidget.routeName,
          path: ScanToBookWidget.routePath,
          builder: (context, params) => const ScanToBookWidget(),
        ),
        FFRoute(
          name: RideChatWidget.routeName,
          path: RideChatWidget.routePath,
          builder: (context, params) => RideChatWidget(
            rideId: params.getParam('rideId', ParamType.int)!,
            partnerName:
                params.getParam('partnerName', ParamType.String) ?? 'Passenger',
          ),
        ),
        FFRoute(
          name: HistoryWidget.routeName,
          path: HistoryWidget.routePath,
          builder: (context, params) =>
              const ErrorBoundary(child: HistoryWidget()),
        ),
        FFRoute(
          name: LastOrderWidget.routeName,
          path: LastOrderWidget.routePath,
          builder: (context, params) =>
              const ErrorBoundary(child: LastOrderWidget()),
        ),
        FFRoute(
          name: AllOrdersScreen.routeName,
          path: AllOrdersScreen.routePath,
          builder: (context, params) =>
              const ErrorBoundary(child: AllOrdersScreen()),
        ),
        FFRoute(
          name: ProfileSettingWidget.routeName,
          path: ProfileSettingWidget.routePath,
          builder: (context, params) => const ProfileSettingWidget(),
        ),

        FFRoute(
          name: SavedAddWidget.routeName,
          path: SavedAddWidget.routePath,
          builder: (context, params) => const SavedAddWidget(),
        ),
        // FFRoute(
        //   name: AccessibilitySettingsWidget.routeName,
        //   path: AccessibilitySettingsWidget.routePath,
        //   builder: (context, params) => AccessibilitySettingsWidget(),
        // ),

        FFRoute(
          name: PushnotificationsWidget.routeName,
          path: PushnotificationsWidget.routePath,
          builder: (context, params) => const PushnotificationsWidget(),
        ),

        FFRoute(
          name: TrustedcontactsWidget.routeName,
          path: TrustedcontactsWidget.routePath,
          builder: (context, params) => const TrustedcontactsWidget(),
        ),
        FFRoute(
          name: RidecheckWidget.routeName,
          path: RidecheckWidget.routePath,
          builder: (context, params) => const RidecheckWidget(),
        ),
        FFRoute(
          name: TipautomaticallyWidget.routeName,
          path: TipautomaticallyWidget.routePath,
          builder: (context, params) => const TipautomaticallyWidget(),
        ),
        FFRoute(
          name: ReservematchingWidget.routeName,
          path: ReservematchingWidget.routePath,
          builder: (context, params) => const ReservematchingWidget(),
        ),

        FFRoute(
          name: VoucherWidget.routeName,
          path: VoucherWidget.routePath,
          builder: (context, params) => const VoucherWidget(),
        ),
        FFRoute(
          name: WalletPasswordWidget.routeName,
          path: WalletPasswordWidget.routePath,
          builder: (context, params) => const WalletPasswordWidget(),
        ),

        FFRoute(
          name: MessagesWidget.routeName,
          path: MessagesWidget.routePath,
          builder: (context, params) => const MessagesWidget(),
        ),
        FFRoute(
          name: AccountSupportWidget.routeName,
          path: AccountSupportWidget.routePath,
          builder: (context, params) => const AccountSupportWidget(),
        ),
        FFRoute(
          name: ProReferralMyWidget.routeName,
          path: ProReferralMyWidget.routePath,
          builder: (context, params) => const ProReferralMyWidget(),
        ),
        FFRoute(
          name: SupportRideWidget.routeName,
          path: SupportRideWidget.routePath,
          builder: (context, params) => const SupportRideWidget(),
        ),
        FFRoute(
          name: RideOverviewWidget.routeName,
          path: RideOverviewWidget.routePath,
          builder: (context, params) => RideOverviewWidget(
            rideId: params.getParam(
              'rideId',
              ParamType.int,
            ),
            hideRiderContact: params.getParam(
                  'hideRiderContact',
                  ParamType.bool,
                ) ??
                false,
          ),
        ),
        FFRoute(
          name: ReportIssuesWidget.routeName,
          path: ReportIssuesWidget.routePath,
          builder: (context, params) => const ReportIssuesWidget(),
        ),
        FFRoute(
          name: CustomerSupportWidget.routeName,
          path: CustomerSupportWidget.routePath,
          builder: (context, params) => const CustomerSupportWidget(),
        ),

        FFRoute(
          name: ChooseVehicleWidget.routeName,
          path: ChooseVehicleWidget.routePath,
          builder: (context, params) => ChooseVehicleWidget(
            mobile: params.getParam(
              'mobile',
              ParamType.int,
            ),
            firstname: params.getParam(
              'firstname',
              ParamType.String,
            ),
            lastname: params.getParam(
              'lastname',
              ParamType.String,
            ),
            email: params.getParam(
              'email',
              ParamType.String,
            ),
            referalcode: params.getParam(
              'referalcode',
              ParamType.String,
            ),
          ),
        ),
        FFRoute(
          name: PreferredCityWidget.routeName,
          path: PreferredCityWidget.routePath,
          builder: (context, params) => PreferredCityWidget(
            isRegistrationFlow: params.getParam(
                  'isRegistrationFlow',
                  ParamType.bool,
                ) ??
                false,
          ),
        ),
        FFRoute(
          name: PreferredEarningModeWidget.routeName,
          path: PreferredEarningModeWidget.routePath,
          builder: (context, params) => const PreferredEarningModeWidget(),
        ),
        FFRoute(
          name: OnBoardingWidget.routeName,
          path: OnBoardingWidget.routePath,
          builder: (context, params) => OnBoardingWidget(
            mobile: params.getParam(
                  'mobile',
                  ParamType.int,
                ) ??
                FFAppState().mobileNo,
            firstname: params.getParam(
              'firstname',
              ParamType.String,
            ),
            lastname: params.getParam(
              'lastname',
              ParamType.String,
            ),
            email: params.getParam(
              'email',
              ParamType.String,
            ),
            referalcode: params.getParam(
              'referalcode',
              ParamType.String,
            ),
            vehicletype: params.getParam(
              'vehicletype',
              ParamType.String,
            ),
          ),
        ),
        FFRoute(
          name: DrivingDlWidget.routeName,
          path: DrivingDlWidget.routePath,
          builder: (context, params) => const DrivingDlWidget(),
        ),
        FFRoute(
          name: FaceVerifyWidget.routeName,
          path: FaceVerifyWidget.routePath,
          builder: (context, params) => const FaceVerifyWidget(),
        ),
        FFRoute(
          name: AdharUploadWidget.routeName,
          path: AdharUploadWidget.routePath,
          builder: (context, params) => const AdharUploadWidget(),
        ),
        FFRoute(
          name: VehicleImageUpdateWidget.routeName,
          path: VehicleImageUpdateWidget.routePath,
          builder: (context, params) => const VehicleImageUpdateWidget(),
        ),

        FFRoute(
          name: DrivingDlUpdateWidget.routeName,
          path: DrivingDlUpdateWidget.routePath,
          builder: (context, params) => const DrivingDlUpdateWidget(),
        ),
        FFRoute(
          name: AdharUploadUpdateWidget.routeName,
          path: AdharUploadUpdateWidget.routePath,
          builder: (context, params) => const AdharUploadUpdateWidget(),
        ),
        FFRoute(
          name: RegistrationUpdateWidget.routeName,
          path: RegistrationUpdateWidget.routePath,
          builder: (context, params) => const RegistrationUpdateWidget(),
        ),
        FFRoute(
          name: FaceVerifyUpdateWidget.routeName,
          path: FaceVerifyUpdateWidget.routePath,
          builder: (context, params) => const FaceVerifyUpdateWidget(),
        ),

        FFRoute(
          name: InboxPageWidget.routeName,
          path: InboxPageWidget.routePath,
          builder: (context, params) => const InboxPageWidget(),
        ),
        FFRoute(
          name: IncentivePageWidget.routeName,
          path: IncentivePageWidget.routePath,
          builder: (context, params) => const IncentivePageWidget(),
        ),

        FFRoute(
          name: TeampageWidget.routeName,
          path: TeampageWidget.routePath,
          builder: (context, params) => const TeampageWidget(),
        ),
        FFRoute(
          name: TeamridesWidget.routeName,
          path: TeamridesWidget.routePath,
          builder: (context, params) => const TeamridesWidget(),
        ),
        FFRoute(
          name: TeamEarningsWidget.routeName,
          path: TeamEarningsWidget.routePath,
          builder: (context, params) => const TeamEarningsWidget(),
        ),
        FFRoute(
          name: FirstdetailsWidget.routeName,
          path: FirstdetailsWidget.routePath,
          builder: (context, params) => FirstdetailsWidget(
            mobile: params.getParam(
              'mobile',
              ParamType.int,
            ),
            referalcode: params.getParam(
              'referalcode',
              ParamType.String,
            ),
          ),
        ),
        FFRoute(
          name: PanuploadScreenWidget.routeName,
          path: PanuploadScreenWidget.routePath,
          builder: (context, params) => const PanuploadScreenWidget(),
        ),
        FFRoute(
          name: PanuploadScreenUpdateWidget.routeName,
          path: PanuploadScreenUpdateWidget.routePath,
          builder: (context, params) => const PanuploadScreenUpdateWidget(),
        ),
        FFRoute(
          name: VehicleImageWidget.routeName,
          path: VehicleImageWidget.routePath,
          builder: (context, params) => const VehicleImageWidget(),
        ),
        FFRoute(
          name: RegistrationImageWidget.routeName,
          path: RegistrationImageWidget.routePath,
          builder: (context, params) => const RegistrationImageWidget(),
        )
      ].map((r) => r.toRoute(appStateNotifier)).toList(),
    );

extension NavParamExtensions on Map<String, String?> {
  Map<String, String> get withoutNulls => Map.fromEntries(
        entries
            .where((e) => e.value != null)
            .map((e) => MapEntry(e.key, e.value!)),
      );
}

extension NavigationExtensions on BuildContext {
  void goNamedAuth(
    String name,
    bool mounted, {
    Map<String, String> pathParameters = const <String, String>{},
    Map<String, String> queryParameters = const <String, String>{},
    Object? extra,
    bool ignoreRedirect = false,
  }) =>
      !mounted || GoRouter.of(this).shouldRedirect(ignoreRedirect)
          ? null
          : goNamed(
              name,
              pathParameters: pathParameters,
              queryParameters: queryParameters,
              extra: extra,
            );

  void pushNamedAuth(
    String name,
    bool mounted, {
    Map<String, String> pathParameters = const <String, String>{},
    Map<String, String> queryParameters = const <String, String>{},
    Object? extra,
    bool ignoreRedirect = false,
  }) =>
      !mounted || GoRouter.of(this).shouldRedirect(ignoreRedirect)
          ? null
          : pushNamed(
              name,
              pathParameters: pathParameters,
              queryParameters: queryParameters,
              extra: extra,
            );

  void pushNamedAndRemoveUntil(
    String name,
    bool Function(Route<dynamic>) predicate, {
    Map<String, String> pathParameters = const <String, String>{},
    Map<String, String> queryParameters = const <String, String>{},
    Object? extra,
    bool ignoreRedirect = false,
  }) =>
      GoRouter.of(this).shouldRedirect(ignoreRedirect)
          ? null
          : goNamed(
              name,
              pathParameters: pathParameters,
              queryParameters: queryParameters,
              extra: extra,
            );

  void safePop() {
    // If there is only one route on the stack, navigate to the initial
    // page instead of popping.
    if (canPop()) {
      pop();
    } else {
      go('/');
    }
  }
}

extension GoRouterExtensions on GoRouter {
  AppStateNotifier get appState => AppStateNotifier.instance;
  void prepareAuthEvent([bool ignoreRedirect = false]) =>
      appState.hasRedirect() && !ignoreRedirect
          ? null
          : appState.updateNotifyOnAuthChange(false);
  bool shouldRedirect(bool ignoreRedirect) =>
      !ignoreRedirect && appState.hasRedirect();
  void clearRedirectLocation() => appState.clearRedirectLocation();
  void setRedirectLocationIfUnset(String location) =>
      appState.updateNotifyOnAuthChange(false);
}

extension _GoRouterStateExtensions on GoRouterState {
  Map<String, dynamic> get extraMap {
    if (extra is TransitionInfo) {
      return {kTransitionInfoKey: extra};
    }
    return extra is Map<String, dynamic> ? extra as Map<String, dynamic> : {};
  }

  Map<String, dynamic> get allParams => <String, dynamic>{}
    ..addAll(pathParameters)
    ..addAll(uri.queryParameters)
    ..addAll(extraMap);
  TransitionInfo get transitionInfo => extraMap.containsKey(kTransitionInfoKey)
      ? extraMap[kTransitionInfoKey] as TransitionInfo
      : TransitionInfo.appDefault();
}

class FFParameters {
  FFParameters(this.state, [this.asyncParams = const {}]);

  final GoRouterState state;
  final Map<String, Future<dynamic> Function(String)> asyncParams;

  Map<String, dynamic> futureParamValues = {};

  // Parameters are empty if the params map is empty or if the only parameter
  // present is the special extra parameter reserved for the transition info.
  bool get isEmpty =>
      state.allParams.isEmpty ||
      (state.allParams.length == 1 &&
          state.extraMap.containsKey(kTransitionInfoKey));
  bool isAsyncParam(MapEntry<String, dynamic> param) =>
      asyncParams.containsKey(param.key) && param.value is String;
  bool get hasFutures => state.allParams.entries.any(isAsyncParam);
  Future<bool> completeFutures() => Future.wait(
        state.allParams.entries.where(isAsyncParam).map(
          (param) async {
            final doc = await asyncParams[param.key]!(param.value)
                .onError((_, __) => null);
            if (doc != null) {
              futureParamValues[param.key] = doc;
              return true;
            }
            return false;
          },
        ),
      ).onError((_, __) => [false]).then((v) => v.every((e) => e));

  dynamic getParam<T>(
    String paramName,
    ParamType type, {
    bool isList = false,
  }) {
    if (futureParamValues.containsKey(paramName)) {
      return futureParamValues[paramName];
    }
    if (!state.allParams.containsKey(paramName)) {
      return null;
    }
    final param = state.allParams[paramName];
    // Got parameter from `extras`, so just directly return it.
    if (param is! String) {
      return param;
    }
    // Return serialized value.
    return deserializeParam<T>(
      param,
      type,
      isList,
    );
  }
}

class FFRoute {
  const FFRoute({
    required this.name,
    required this.path,
    required this.builder,
    this.requireAuth = false,
    this.asyncParams = const {},
    this.routes = const [],
  });

  final String name;
  final String path;
  final bool requireAuth;
  final Map<String, Future<dynamic> Function(String)> asyncParams;
  final Widget Function(BuildContext, FFParameters) builder;
  final List<GoRoute> routes;

  GoRoute toRoute(AppStateNotifier appStateNotifier) => GoRoute(
        name: name,
        path: path,
        redirect: (context, state) {
          if (appStateNotifier.shouldRedirect) {
            final redirectLocation = appStateNotifier.getRedirectLocation();
            appStateNotifier.clearRedirectLocation();
            return redirectLocation;
          }

          if (requireAuth && !appStateNotifier.loggedIn) {
            appStateNotifier.setRedirectLocationIfUnset(state.uri.toString());
            return '/login';
          }
          return null;
        },
        pageBuilder: (context, state) {
          fixStatusBarOniOS16AndBelow(context);
          final ffParams = FFParameters(state, asyncParams);
          final page = ffParams.hasFutures
              ? FutureBuilder(
                  future: ffParams.completeFutures(),
                  builder: (context, _) => builder(context, ffParams),
                )
              : builder(context, ffParams);
          final child = appStateNotifier.loading
              ? Container(
                  color: AppColors.primary,
                  child: Center(
                    child: Image.asset(
                      'assets/images/logo--_1.png',
                      width: 200,
                      height: 120,
                      fit: BoxFit.contain,
                    ),
                  ),
                )
              : page;

          final transitionInfo = state.transitionInfo;
          return transitionInfo.hasTransition
              ? CustomTransitionPage(
                  key: state.pageKey,
                  child: child,
                  transitionDuration: transitionInfo.duration,
                  transitionsBuilder:
                      (context, animation, secondaryAnimation, child) =>
                          PageTransition(
                    type: transitionInfo.transitionType,
                    duration: transitionInfo.duration,
                    reverseDuration: transitionInfo.duration,
                    alignment: transitionInfo.alignment,
                    child: child,
                  ).buildTransitions(
                    context,
                    animation,
                    secondaryAnimation,
                    child,
                  ),
                )
              : MaterialPage(key: state.pageKey, child: child);
        },
        routes: routes,
      );
}

class TransitionInfo {
  const TransitionInfo({
    required this.hasTransition,
    this.transitionType = PageTransitionType.fade,
    this.duration = const Duration(milliseconds: 300),
    this.alignment,
  });

  final bool hasTransition;
  final PageTransitionType transitionType;
  final Duration duration;
  final Alignment? alignment;

  static TransitionInfo appDefault() =>
      const TransitionInfo(hasTransition: false);
}

class TransitionInfoCodec extends Codec<Object?, Object?> {
  const TransitionInfoCodec();

  @override
  Converter<Object?, Object?> get decoder => const _TransitionInfoDecoder();

  @override
  Converter<Object?, Object?> get encoder => const _TransitionInfoEncoder();
}

class _TransitionInfoEncoder extends Converter<Object?, Object?> {
  const _TransitionInfoEncoder();

  @override
  Object? convert(Object? input) {
    if (input is TransitionInfo) {
      return {
        '_type': 'TransitionInfo',
        'hasTransition': input.hasTransition,
        'transitionType': input.transitionType.index,
        'durationMs': input.duration.inMilliseconds,
        'alignmentX': input.alignment?.x,
        'alignmentY': input.alignment?.y,
      };
    }
    return input;
  }
}

class _TransitionInfoDecoder extends Converter<Object?, Object?> {
  const _TransitionInfoDecoder();

  @override
  Object? convert(Object? input) {
    if (input is Map && input['_type'] == 'TransitionInfo') {
      final typeIndex = input['transitionType'] as int? ?? 0;
      final alignmentX = input['alignmentX'] as double?;
      final alignmentY = input['alignmentY'] as double?;
      return TransitionInfo(
        hasTransition: input['hasTransition'] == true,
        transitionType: PageTransitionType.values[typeIndex],
        duration: Duration(milliseconds: input['durationMs'] as int? ?? 300),
        alignment: (alignmentX != null && alignmentY != null)
            ? Alignment(alignmentX, alignmentY)
            : null,
      );
    }
    return input;
  }
}

class RootPageContext {
  const RootPageContext(this.isRootPage, [this.errorRoute]);
  final bool isRootPage;
  final String? errorRoute;

  static bool isInactiveRootPage(BuildContext context) {
    final rootPageContext = context.read<RootPageContext?>();
    final isRootPage = rootPageContext?.isRootPage ?? false;
    final location = GoRouterState.of(context).uri.toString();
    return isRootPage &&
        location != '/' &&
        location != rootPageContext?.errorRoute;
  }

  static Widget wrap(Widget child, {String? errorRoute}) => Provider.value(
        value: RootPageContext(true, errorRoute),
        child: child,
      );
}

extension GoRouterLocationExtension on GoRouter {
  String getCurrentLocation() {
    final RouteMatch lastMatch = routerDelegate.currentConfiguration.last;
    final RouteMatchList matchList = lastMatch is ImperativeRouteMatch
        ? lastMatch.matches
        : routerDelegate.currentConfiguration;
    return matchList.uri.toString();
  }
}
