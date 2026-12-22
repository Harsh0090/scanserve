import 'dart:async';
import 'dart:developer';
import 'dart:typed_data';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import '../utils/apiClient.dart';
import 'auto_kot_print_service.dart';
import 'bluetooth_printer_service.dart';
import 'kds_notification_filter.dart';
import 'kot_print_service.dart';
import 'alarm_pending_orders.dart';
import 'order_alarm_service.dart';
import 'print_dedupe.dart';

/// Top-level background message handler.
///
/// Android only hands this isolate a chance to run at all when the FCM
/// message is DATA-ONLY (see `sendPush.js` on the backend). A message that
/// also carries a top-level `notification` payload is intercepted by the OS,
/// which shows its own bare system notification and skips this handler
/// entirely once the app is backgrounded/terminated — that silent skip is
/// what used to make notifications and auto-KOT "stop working after a
/// while". Keep the backend data-only and this stays reliable.
@pragma('vm:entry-point')
Future<void> _firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  try {
    await Firebase.initializeApp();
    log("FCM: Handling background message: ${message.messageId}");
    log("FCM: Background Data: ${message.data}");

    // Initialize the foreground-task service options in this background isolate.
    OrderAlarmService.init();
    await FirebaseMessagingService().showNotificationInternal(message);
  } catch (e, stack) {
    // Never let the isolate die silently — fall back to a bare local
    // notification so the user at least sees *something* arrived, instead
    // of the push disappearing with no visible trace.
    log("❌ FCM: Background handler failed: $e");
    log("❌ FCM: Stacktrace: $stack");
    try {
      await FirebaseMessagingService()._showFallbackNotification(message);
    } catch (_) {}
  }
}

class FirebaseMessagingService {
  static final FirebaseMessagingService _instance =
      FirebaseMessagingService._internal();
  factory FirebaseMessagingService() => _instance;
  FirebaseMessagingService._internal();

  FirebaseMessaging get _messaging {
    if (Firebase.apps.isEmpty) {
      throw StateError("Firebase not initialized");
    }
    return FirebaseMessaging.instance;
  }

  final FlutterLocalNotificationsPlugin _localNotifications =
      FlutterLocalNotificationsPlugin();

  /// Initialize Firebase Messaging and Local Notifications.
  Future<void> init() async {
    try {
      if (Firebase.apps.isEmpty) {
        log("Firebase not initialized. Skipping messaging init.");
        return;
      }

      // 1. Request Permissions
      NotificationSettings settings = await _messaging.requestPermission(
        alert: true,
        announcement: false,
        badge: true,
        carPlay: false,
        criticalAlert: false,
        provisional: false,
        sound: true,
      );

      if (settings.authorizationStatus == AuthorizationStatus.authorized) {
        log('User granted permission');
      } else {
        log('User declined or has not accepted permission');
      }

      // 2. Setup Local Notifications for Foreground
      const AndroidInitializationSettings initializationSettingsAndroid =
          AndroidInitializationSettings('@mipmap/ic_launcher');
      const DarwinInitializationSettings initializationSettingsDarwin =
          DarwinInitializationSettings();
      const InitializationSettings initializationSettings =
          InitializationSettings(
            android: initializationSettingsAndroid,
            iOS: initializationSettingsDarwin,
          );

      await _localNotifications.initialize(
        settings: initializationSettings,
        onDidReceiveNotificationResponse: handleNotificationResponse,
      );

      // 3. Create Notification Channels
      const AndroidNotificationChannel defaultChannel =
          AndroidNotificationChannel(
            'default_notification_channel',
            'Default Notifications',
            description: 'This channel is used for all general notifications.',
            importance: Importance.max,
            playSound: true,
          );

      final AndroidNotificationChannel orderChannel =
          AndroidNotificationChannel(
            'order_ringing_channel_v8',
            'Order Notifications',
            description: 'Used for new order alerts with persistent ringing.',
            importance: Importance.max,
            playSound: true,
            sound: RawResourceAndroidNotificationSound('ringing'),
            // Keep vibrating until dismissed
            vibrationPattern: Int64List.fromList([0, 800, 400, 800, 400, 800]),
            enableVibration: true,
          );

      final AndroidNotificationChannel readyChannel =
          AndroidNotificationChannel(
            'order_ready_channel_v2',
            'Order Ready',
            description: 'Used for alerts when an order is ready for pickup.',
            importance: Importance.max,
            playSound: true,
            sound: RawResourceAndroidNotificationSound('order_ready'),
            vibrationPattern: Int64List.fromList([0, 600, 300, 600]),
            enableVibration: true,
          );

      final AndroidNotificationChannel reorderChannel =
          AndroidNotificationChannel(
            'reorder_channel_v2',
            'Reorder Alerts',
            description: 'Used for reorder alerts.',
            importance: Importance.max,
            playSound: true,
            sound: RawResourceAndroidNotificationSound('reorder'),
            vibrationPattern: Int64List.fromList([0, 600, 300, 600]),
            enableVibration: true,
          );

      log("🚀 FCM: Creating Notification Channels...");
      final flutterLocalNotificationsPlugin = _localNotifications
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();

      if (flutterLocalNotificationsPlugin == null) {
        log("❌ FCM: Android plugin implementation not found!");
      } else {
        await flutterLocalNotificationsPlugin.createNotificationChannel(
          defaultChannel,
        );
        await flutterLocalNotificationsPlugin.createNotificationChannel(
          orderChannel,
        );
        await flutterLocalNotificationsPlugin.createNotificationChannel(
          readyChannel,
        );
        await flutterLocalNotificationsPlugin.createNotificationChannel(
          reorderChannel,
        );
        log("✅ FCM: All Notification Channels created successfully.");
      }

      // 4. Handle Foreground Messages
      FirebaseMessaging.onMessage.listen((RemoteMessage message) {
        log(
          "🎁 Foreground Message: ${message.notification?.title} | Data: ${message.data}",
        );
        showNotificationInternal(message);
      });

      // 5. Handle Background/Terminated state when app is opened from notification
      FirebaseMessaging.onMessageOpenedApp.listen((RemoteMessage message) {
        log("App opened from notification: ${message.notification?.title}");
      });

      // 6. Check if app was opened from a terminated state via notification
      RemoteMessage? initialMessage = await _messaging.getInitialMessage();
      if (initialMessage != null) {
        log(
          "App started from terminated state via notification: ${initialMessage.notification?.title}",
        );
      }

      // 7. Get FCM Token
      String? token = await _messaging.getToken();
      log("🎁 FCM: TOKEN GENERATED: $token");

      _messaging.onTokenRefresh.listen((newToken) {
        log("🔄 FCM: Token Refreshed: $newToken");
      });

      log("✅ FCM: FirebaseMessagingService initialized successfully.");
    } catch (e, stack) {
      log("❌ FCM: Error during messaging init: $e");
      log("❌ FCM: Stacktrace: $stack");
    }
  }

  /// Shows a notification with support for persistent ringing for orders.
  Future<void> showNotificationInternal(RemoteMessage message) async {
    RemoteNotification? notification = message.notification;
    Map<String, dynamic> data = message.data;
    log("🎁 FCM: Received Data Payload: $data");
    log("🎁 FCM: Notification Body: ${notification?.body}");

    // The backend now sends data-only (see sendPush.js), with title/body
    // carried as plain strings in `data` instead of the top-level
    // `notification` field — prefer those, but still fall back to
    // `notification` in case an older server build or a stray console test
    // message includes one.
    final String? pushTitle = (data['title'] as String?) ?? notification?.title;
    final String? pushBody = (data['body'] as String?) ?? notification?.body;

    // Robust type detection using both 'type' and 'status' fields
    String type = (data['type'] ?? data['status'] ?? '').toString().trim().toUpperCase();
    log("🎁 FCM: Resolved Type: $type");

    bool isOrder =
        type == 'NEW' ||
        type == 'NEW_ORDER' ||
        (type == '' && data['orderId'] != null);
    bool isReady = type == 'READY';
    bool isUpdate = type == 'UPDATE';

    final String orderId = (data['orderId'] ?? '').toString();

    // Fetch the live order ONCE and reuse it for both the KDS ring-decision
    // and the auto-KOT print decision below, instead of hitting the API
    // twice for the same push.
    Map? order;
    if ((isOrder || isReady || isUpdate) && orderId.isNotEmpty) {
      order = await KdsNotificationFilter.fetchLiveOrder(orderId);
    }

    // Auto-KOT: this is the ONLY durable print path once the app is
    // backgrounded/terminated. The dashboard's live socket
    // (AutoKotPrintManager) only works while the app is open — Android
    // tears its connection down shortly after backgrounding, which is why
    // Bluetooth KOT auto-print used to stop after "a small time". Riding
    // this on the same push that drives notifications keeps it alive for
    // as long as FCM delivery itself works.
    if ((isOrder || isUpdate) && order != null) {
      unawaited(_maybeAutoPrintKOT(order, isOrder ? 'NEW' : 'UPDATE'));
    }

    // Already accepted/declined on another device (push arrived late, or
    // the owner was faster on the website) → don't start ringing at all.
    if (isOrder && newOrderAlreadyHandled(order)) {
      log('🔕 FCM: Skipping ring — order $orderId already ${order?['status']}');
      return;
    }

    // KDS off for every (newly added) item → no notification, like the website.
    if ((isOrder || isReady || isUpdate) &&
        !KdsNotificationFilter.shouldNotify(order, isOrder ? 'NEW' : type)) {
      log('🔕 FCM: Skipping notification — no KDS items (orderId=$orderId)');
      return;
    }

    String channelId = 'default_notification_channel';
    String soundResource = '';
    List<AndroidNotificationAction>? actions;

    if (isReady) {
      channelId = 'order_ready_channel_v2';
      soundResource = 'order_ready';
      actions = [
        const AndroidNotificationAction(
          'dismiss_notification',
          'OK',
          cancelNotification: true,
          showsUserInterface: true,
        ),
      ];
    } else if (isUpdate) {
      channelId = 'reorder_channel_v2';
      soundResource = 'reorder';
      actions = [
        const AndroidNotificationAction(
          'dismiss_notification',
          'OK',
          cancelNotification: true,
          showsUserInterface: true,
        ),
      ];
    } else if (isOrder) {
      channelId = 'order_ringing_channel_v8';
      soundResource = 'ringing';
      actions = [
        const AndroidNotificationAction(
          'accept_order',
          'Accept',
          showsUserInterface: true,
          cancelNotification: true,
        ),
        const AndroidNotificationAction(
          'decline_order',
          'Decline',
          showsUserInterface: true,
          cancelNotification: true,
        ),
      ];
    }

    // For order/ready/update notifications: persistent (cannot be swiped away),
    // with looping vibration, so the user MUST tap a button to dismiss.
    final bool isActionable = isOrder || isReady || isUpdate;

    AndroidNotificationDetails androidDetails = AndroidNotificationDetails(
      channelId,
      isOrder
          ? 'Order Notifications'
          : (isReady
                ? 'Order Ready'
                : (isUpdate ? 'Order Updated' : 'Default Notifications')),
      channelDescription: isActionable
          ? 'Used for new order alerts with persistent ringing.'
          : 'General alerts.',
      icon: '@mipmap/ic_launcher',
      importance: Importance.max,
      priority: Priority.high,
      ticker: 'ticker',
      fullScreenIntent: isActionable,
      category: isActionable ? AndroidNotificationCategory.alarm : null,
      // Keep re-alerting on every update
      onlyAlertOnce: false,
      sound: soundResource.isNotEmpty
          ? RawResourceAndroidNotificationSound(soundResource)
          : null,
      audioAttributesUsage: isActionable
          ? AudioAttributesUsage.alarm
          : AudioAttributesUsage.notification,
      actions: actions,
      // --- Persistent until user taps a button ---
      // Cannot be dismissed by swiping; must interact with an action button.
      ongoing: isActionable,
      autoCancel: !isActionable,
      // Looping vibration pattern: [delay, vibrate, pause, vibrate, ...] ms
      vibrationPattern: isActionable
          ? Int64List.fromList([0, 800, 500, 800, 500, 800, 500, 800])
          : null,
      enableVibration: isActionable,
    );

    NotificationDetails platformDetails = NotificationDetails(
      android: androidDetails,
    );

    // For actionable notifications (new order, ready, update) — start the
    // foreground alarm service which loops audio until the owner responds.
    // For non-actionable notifications — use the standard local notification.
    if (isActionable) {
      final String resolvedType = isOrder
          ? type.isEmpty ? 'NEW' : type
          : isReady ? 'READY' : 'UPDATE';

      await OrderAlarmService.startAlarm(
        orderId: data['orderId'] ?? '',
        title: pushTitle ??
            (isOrder ? 'New Order Received!' : 'Order Update'),
        body: pushBody ??
            (isOrder ? 'Tap Accept or Decline to respond.' : ''),
        type: resolvedType,
        // Ringing stops when this status changes on any device.
        status: order?['status']?.toString(),
      );

      log('✅ FCM: OrderAlarmService started for type=$resolvedType, orderId=${data['orderId']}');
    } else {
      log('🔔 FCM: Showing local notification | Channel: $channelId | Type: $type');
      log('🔔 FCM: Payload orderId: ${data['orderId']}');

      int notificationId =
          (DateTime.now().millisecondsSinceEpoch % 100000) +
          ((data['orderId'] ?? '').hashCode.abs() % 100000);

      await _localNotifications.show(
        id: notificationId,
        title: pushTitle ?? 'Notification',
        body: pushBody ?? '',
        notificationDetails: platformDetails,
        payload: data['orderId'] ?? '',
      );
      log('✅ FCM: Notification displayed with ID: $notificationId');
    }
  }

  /// Decides whether to silently print a Bluetooth KOT for this push,
  /// mirroring the website/live-socket rules in [AutoKotPrintManager] —
  /// but fed from the push payload instead of a socket, so it keeps working
  /// after Android has torn down the dashboard's socket connection.
  ///
  /// Dedupes against [AutoKotPrintManager]'s live-socket path via
  /// [KotPrintDedupe] so a ticket is never printed twice just because the
  /// app happened to be in the foreground (socket connected) when the push
  /// also arrived.
  Future<void> _maybeAutoPrintKOT(Map order, String type) async {
    try {
      final orderId = order['_id']?.toString() ?? '';
      if (orderId.isEmpty) return;

      final status = order['status'];
      if (status == 'SERVED' || status == 'CANCELLED') return;
      if (type == 'UPDATE' && order['silent'] == true) return;

      final List items;
      if (type == 'UPDATE') {
        final newItems = order['newItems'];
        items = newItems is List
            ? newItems
            : KdsNotificationFilter.latestBatch(
                order['items'] is List ? order['items'] as List : const [],
              );
      } else {
        items = order['items'] is List ? order['items'] as List : const [];
      }
      if (items.isEmpty || !KdsNotificationFilter.hasKitchenItems(items)) return;

      // User's printer settings aren't in the push payload — fetch them the
      // same way the rest of the app does.
      Map userData = const {};
      try {
        await initCookies();
        final res = await apiFetch('/api/auth/me').timeout(const Duration(seconds: 5));
        final user = res is Map ? res : null;
        userData = (user != null && user['data'] is Map) ? user['data'] as Map : (user ?? const {});
      } catch (e) {
        log('🖨️ AutoKOT(push): user settings lookup failed, skipping -> $e');
        return;
      }

      final autoOk = AutoKotPrintManager.shouldAutoPrint(order, userData);
      final localCopy = !autoOk && AutoKotPrintManager.needsLocalCopy(order, userData);
      if (!autoOk && !localCopy) return;

      final btService = BluetoothPrinterService();
      if (!await btService.hasConfiguredPrinter()) return;

      final printKey = type == 'UPDATE'
          ? AutoKotPrintManager.addOnPrintKey(orderId, items.length, order['updatedAt'])
          : AutoKotPrintManager.newOrderPrintKey(orderId);
      if (!await KotPrintDedupe.claim(printKey, const Duration(seconds: 25))) {
        log('🖨️ AutoKOT(push): $orderId already claimed elsewhere, skipping.');
        return;
      }

      final tableNumber = (order['tableNumber'] ?? order['tableName'])?.toString();
      final customerName = order['customerName']?.toString();

      await KotPrintService().printKOT(
        orderId: orderId,
        items: items,
        isAddOn: type == 'UPDATE',
        tableNumber: tableNumber,
        customerName: customerName,
        bluetoothOnly: localCopy,
      );
      log('🖨️ AutoKOT(push): printed KOT for $orderId (type=$type, bluetoothOnly=$localCopy)');
    } catch (e) {
      log('🖨️ AutoKOT(push): error -> $e');
    }
  }

  /// Last-resort notification shown when the main handling path throws
  /// before it could build a proper one — see the catch block around
  /// [_firebaseMessagingBackgroundHandler].
  Future<void> _showFallbackNotification(RemoteMessage message) async {
    final data = message.data;
    const AndroidNotificationDetails androidDetails = AndroidNotificationDetails(
      'default_notification_channel',
      'Default Notifications',
      channelDescription: 'This channel is used for all general notifications.',
      importance: Importance.max,
      priority: Priority.high,
    );
    await _localNotifications.show(
      id: DateTime.now().millisecondsSinceEpoch % 100000,
      title: (data['title'] as String?) ?? message.notification?.title ?? 'New Order',
      body: (data['body'] as String?) ?? message.notification?.body ?? 'Open the app for details.',
      notificationDetails: const NotificationDetails(android: androidDetails),
      payload: data['orderId'] ?? '',
    );
  }

  /// Registers the FCM token with the backend.
  Future<void> registerToken() async {
    try {
      if (Firebase.apps.isEmpty) {
        log("⚠️ Firebase not initialized. Cannot register token.");
        return;
      }
      String? token = await _messaging.getToken();
      if (token != null) {
        log("🔗 Registering FCM token with backend: $token");
        final res = await apiFetch(
          '/api/users/save-token',
          method: 'POST',
          data: {'token': token},
        );
        log("✅ FCM Token Registration Result: $res");
      }
    } catch (e) {
      log("❌ Error registering FCM token: $e");
    }
  }

  /// Sets up the background message handler.
  static void setupBackgroundHandler() {
    try {
      FirebaseMessaging.onBackgroundMessage(
        _firebaseMessagingBackgroundHandler,
      );
    } catch (e) {
      log("Error setting background handler: $e");
    }
  }

  /// Handles notification response (button clicks or tap).
  @pragma('vm:entry-point')
  static void handleNotificationResponse(NotificationResponse response) {
    String? orderId = response.payload;
    String? actionId = response.actionId;

    log("🔔 Notification Response: Action=$actionId, OrderID=$orderId");

    if (orderId == null || orderId.isEmpty) return;

    if (actionId == 'accept_order') {
      _updateOrderStatus(orderId, 'ACCEPTED');
    } else if (actionId == 'decline_order') {
      _cancelOrder(orderId);
    } else if (actionId == 'dismiss_notification') {
      log("🔔 Notification Dismissed by User");
    } else {
      log("Notification tapped without action button");
    }
  }

  static Future<void> _cancelOrder(String orderId) async {
    try {
      log("🚀 FCM: Cancelling Order $orderId...");
      await apiFetch('/api/admin/orders/$orderId/cancel', method: 'PATCH');
      log("✅ FCM: Order $orderId cancelled successfully");
    } catch (e) {
      log("❌ FCM: Failed to cancel order ($orderId): $e");
    }
  }

  static Future<void> _updateOrderStatus(String orderId, String status) async {
    try {
      log("🚀 FCM: Updating Order $orderId to $status...");
      final startTime = DateTime.now();
      await apiFetch(
        '/api/admin/orders/$orderId/status',
        method: 'PATCH',
        data: {'status': status},
      );
      final duration = DateTime.now().difference(startTime).inMilliseconds;
      log("✅ FCM: Order $orderId status updated to $status in ${duration}ms");
    } catch (e) {
      log("❌ FCM: Failed to update order status ($orderId -> $status): $e");
    }
  }
}
