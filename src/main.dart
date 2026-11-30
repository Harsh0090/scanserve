import 'dart:developer';
import 'package:flutter/material.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:permission_handler/permission_handler.dart';
import 'app/layout.dart';
import 'utils/apiClient.dart';
import 'package:firebase_core/firebase_core.dart';
import 'services/firebase_messaging_service.dart';
import 'services/order_alarm_service.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Initialize Firebase with fallback
  bool isFirebaseInitialized = false;
  try {
    await Firebase.initializeApp();
    isFirebaseInitialized = true;
    print("✅ Firebase initialized successfully (Default)");
  } catch (e) {
    print("⚠️ Default Firebase init failed, trying manual fallback: $e");
    try {
      await Firebase.initializeApp(
        options: const FirebaseOptions(
          apiKey: "AIzaSyDYNmEZNBKdwu31kpZH8tKSbK7EALiqR7k",
          appId: "1:812659576966:android:d7ae53d8cf4ce90b478107",
          messagingSenderId: "812659576966",
          projectId: "scanserve-a86d5",
          storageBucket: "scanserve-a86d5.firebasestorage.app",
        ),
      );
      isFirebaseInitialized = true;
      print("✅ Firebase initialized successfully (Manual Fallback)");
    } catch (e2) {
      print(
        "🔥 FIREBASE CRITICAL ERROR: Both default and manual init failed: $e2",
      );
    }
  }

  if (isFirebaseInitialized) {
    try {
      log("🚀 main: Setting up Background Handler...");
      FirebaseMessagingService.setupBackgroundHandler();
    } catch (e) {
      print("⚠️ main: Error setting background handler: $e");
    }
  }

  await initCookies();

  // Initialize the Order Alarm foreground service options.
  // Must be called before any startAlarm() calls — without this the
  // persistent-ringing foreground service (and therefore background/
  // terminated notifications and auto-KOT) was never wired up in this
  // (src/) entry point even though lib/main.dart already had it.
  OrderAlarmService.init();

  // Open the communication port so the foreground-service isolate can send
  // action events (accept/decline) back to this main isolate.
  FlutterForegroundTask.initCommunicationPort();

  if (isFirebaseInitialized) {
    final messagingService = FirebaseMessagingService();
    log("🚀 main: Initializing Messaging Service...");
    messagingService
        .init()
        .then((_) {
          log("✅ main: Messaging Service initialized.");
        })
        .catchError((e) {
          print("❌ main: Error initializing messaging: $e");
        });
  }

  // Ask (once) to be exempted from Doze/App Standby battery optimization.
  // See lib/main.dart for why this matters.
  _requestBatteryOptimizationExemption();

  runApp(const ProviderScope(child: WithForegroundTask(child: RootLayout())));
}

Future<void> _requestBatteryOptimizationExemption() async {
  try {
    final status = await Permission.ignoreBatteryOptimizations.status;
    if (!status.isGranted) {
      await Permission.ignoreBatteryOptimizations.request();
    }
  } catch (e) {
    log("⚠️ Could not request battery optimization exemption: $e");
  }
}
