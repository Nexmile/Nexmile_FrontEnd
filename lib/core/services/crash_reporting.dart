import 'dart:async' show unawaited;

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:flutter/foundation.dart';

/// Sends crashes and errors to Firebase Crashlytics, so a fault on a
/// customer's phone shows up in the Firebase console instead of going unseen.
///
/// Release builds only: in debug the errors stay in the console where the
/// developer is already looking, and nothing is sent. Needs Firebase started
/// first (push starts it), so a build without `google-services.json` simply
/// skips it.
///
/// Nothing personal is attached: no name, phone number or user id. The Play
/// Store data safety form still has to declare crash logs and diagnostics.
abstract final class CrashReporting {
  static Future<void> start() async {
    if (Firebase.apps.isEmpty) return;
    try {
      final FirebaseCrashlytics crashlytics = FirebaseCrashlytics.instance;
      await crashlytics.setCrashlyticsCollectionEnabled(kReleaseMode);
      if (!kReleaseMode) return;

      // A widget that fails to build, lay out or paint leaves a broken screen
      // in front of the customer, so these count as crashes.
      FlutterError.onError = crashlytics.recordFlutterFatalError;

      // An uncaught error in async code that the app carries on after:
      // recorded, but not counted as a crash.
      PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
        unawaited(crashlytics.recordError(error, stack));
        return true;
      };
    } catch (_) {
      // Crash reporting must never be the thing that stops the app starting.
    }
  }
}
