import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:flutter/foundation.dart';

Future initializeFirebaseAppCheck() async {
  // The staging/debug driver app is not distributed through Google Play, so
  // Play Integrity cannot verify it. Use Firebase's debug provider for local
  // testing and register its generated token in Firebase Console > App Check.
  if (kDebugMode) {
    await FirebaseAppCheck.instance.activate(
      androidProvider: AndroidProvider.debug,
      appleProvider: AppleProvider.debug,
    );
    debugPrint('Firebase App Check uses the debug provider in debug builds.');
    return;
  }

  await FirebaseAppCheck.instance.activate(
    androidProvider: AndroidProvider.playIntegrity,
    appleProvider: AppleProvider.deviceCheck,
  );
}
