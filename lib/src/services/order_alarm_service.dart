import 'dart:async';
import 'dart:developer';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart'
    show AndroidFlutterLocalNotificationsPlugin, FlutterLocalNotificationsPlugin;
import '../utils/apiClient.dart';
import 'alarm_pending_orders.dart';
import 'live_socket.dart';

// Entry point for the foreground-service Dart isolate.
@pragma('vm:entry-point')
void startOrderAlarmCallback() {
  FlutterForegroundTask.setTaskHandler(OrderAlarmTaskHandler());
}

class OrderAlarmService {
  OrderAlarmService._();

  static StreamSubscription<LiveEvent>? _remoteSub;

  static void init() {
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'order_alarm_service_v1',
        channelName: 'Order Alarm',
        channelDescription: 'Rings continuously for incoming orders until you respond.',
        channelImportance: NotificationChannelImportance.MAX,
        priority: NotificationPriority.MAX,
        visibility: NotificationVisibility.VISIBILITY_PUBLIC,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: true,
        playSound: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        autoRunOnBoot: false,
        allowWakeLock: true,
        allowWifiLock: false,
      ),
    );
    _listenForRemoteHandling();
  }

  /// While the app is open its live socket hears, instantly, when an order
  /// is accepted / declined / moved on from ANY device (other phones, the
  /// website). Pass that to the ringing service so it stops right away. When
  /// the app is backgrounded/killed the service's own polling covers it.
  static void _listenForRemoteHandling() {
    _remoteSub ??= LiveEvents.on({'order_status_changed', 'order_cancelled'})
        .listen((e) async {
      final data = e.data;
      if (data is! Map) return;
      final cancelled = e.name == 'order_cancelled';
      final id = '${(cancelled ? data['orderId'] : null) ?? data['_id'] ?? data['orderId'] ?? ''}';
      if (id.isEmpty) return;
      if (!await FlutterForegroundTask.isRunningService) return;
      FlutterForegroundTask.sendDataToTask({
        'order_event': true,
        'orderId': id,
        'status': data['status']?.toString(),
        'cancelled': cancelled || data['status'] == 'CANCELLED',
      });
    });
  }

  static Future<void> startAlarm({
    required String orderId,
    required String title,
    required String body,
    required String type,
    String? status,
  }) async {
    final Map<String, dynamic> taskData = {
      'orderId': orderId,
      'type': type,
      'title': title,
      'body': body,
      'status': status,
    };

    if (await FlutterForegroundTask.isRunningService) {
      await FlutterForegroundTask.updateService(
        notificationTitle: title,
        notificationText: body,
        notificationButtons: alarmButtonsFor(type),
        callback: startOrderAlarmCallback,
      );
      FlutterForegroundTask.sendDataToTask({...taskData, 'restart_audio': true});
    } else {
      await FlutterForegroundTask.startService(
        serviceId: 9001,
        notificationTitle: title,
        notificationText: body,
        notificationButtons: alarmButtonsFor(type),
        callback: startOrderAlarmCallback,
      );
      await Future<void>.delayed(const Duration(milliseconds: 400));
      FlutterForegroundTask.sendDataToTask(taskData);
    }
  }

  static Future<void> stop() async {
    if (await FlutterForegroundTask.isRunningService) {
      await FlutterForegroundTask.stopService();
    }
  }

  /// Silences the looping alarm sound immediately without stopping the
  /// foreground service or sending any Accept/Decline API calls.
  /// Call this whenever the user taps anywhere inside the app.
  static Future<void> muteSound() async {
    if (await FlutterForegroundTask.isRunningService) {
      FlutterForegroundTask.sendDataToTask({'mute_audio': true});
    }
  }

  static void addActionCallback(DataCallback callback) {
    FlutterForegroundTask.addTaskDataCallback(callback);
  }

  static void removeActionCallback(DataCallback callback) {
    FlutterForegroundTask.removeTaskDataCallback(callback);
  }
}

bool _isNewType(String type) =>
    type == 'NEW' || type == 'NEW_ORDER' || type.isEmpty;

List<NotificationButton> alarmButtonsFor(String type) => _isNewType(type)
    ? const [
        NotificationButton(id: 'accept_order', text: 'Accept'),
        NotificationButton(id: 'decline_order', text: 'Decline'),
      ]
    : const [NotificationButton(id: 'dismiss_notification', text: 'OK')];

class OrderAlarmTaskHandler extends TaskHandler {
  /// How often the service re-checks the live orders while ringing.
  static const Duration pollEvery = Duration(seconds: 3);

  AudioPlayer? _player;
  Timer? _autoStopTimer;
  Timer? _pollTimer;
  bool _polling = false;
  bool _isStopping = false;
  bool _muted = false;

  final AlarmPendingOrders _pending = AlarmPendingOrders();

  /// The order the notification (and its Accept/Decline buttons) is about.
  String? _shownId;

  String get _type => _pending[_shownId ?? '']?.type ?? 'NEW';

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    log('OrderAlarm: service started (starter=$starter)');
  }

  @override
  void onReceiveData(Object data) {
    if (data is! Map) return;
    final map = Map<String, dynamic>.from(data);

    // User tapped inside the app — silence the sound immediately.
    if (map['mute_audio'] == true) {
      log('OrderAlarm: muted by in-app interaction');
      _muted = true;
      _stopAudio();
      return;
    }

    // Main app's live socket: an order changed on some device.
    if (map['order_event'] == true) {
      final id = '${map['orderId'] ?? ''}';
      final handled = _pending.applyStatusEvent(id,
          status: map['status'] as String?,
          cancelled: map['cancelled'] == true);
      if (handled != null) {
        log('OrderAlarm: $id handled on another device (socket)');
        _clearSystemCopies([handled]);
        _afterHandled();
      }
      return;
    }

    final orderId = '${map['orderId'] ?? ''}';
    final type = map['type'] as String? ?? 'NEW';
    if (orderId.isNotEmpty) {
      _pending.track(PendingAlarmOrder(
        orderId: orderId,
        type: type,
        title: '${map['title'] ?? ''}',
        body: '${map['body'] ?? ''}',
        baseline: map['status'] as String?,
      ));
      _shownId = orderId;
    }
    _isStopping = false;
    _muted = false;

    if (map['restart_audio'] == true) {
      _restartAudio();
    } else {
      _startAudio();
      _scheduleAutoStop();
    }
    _startPolling();
  }

  @override
  void onRepeatEvent(DateTime timestamp) {}

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {
    log('OrderAlarm: service destroyed (isTimeout=$isTimeout)');
    _autoStopTimer?.cancel();
    _pollTimer?.cancel();
    await _stopAudio();
  }

  @override
  void onNotificationButtonPressed(String id) {
    log('OrderAlarm: button -> $id');
    _handleAction(id);
  }

  @override
  void onNotificationPressed() {
    FlutterForegroundTask.launchApp();
  }

  // ── Stop ringing when another device deals with the order ──────────────

  void _startPolling() {
    if (_pollTimer != null) return;
    _poll(); // check right away: the push may have arrived late
    _pollTimer = Timer.periodic(pollEvery, (_) => _poll());
  }

  Future<void> _poll() async {
    if (_polling || _pending.isEmpty) return;
    _polling = true;
    try {
      await initCookies();
      final res = await apiFetch('/api/admin/orders/live')
          .timeout(const Duration(seconds: 5));
      final live = liveOrdersFrom(res);
      if (live == null) return; // unknown shape → never guess
      final handled = _pending.applyLive(live);
      if (handled.isNotEmpty) {
        log('OrderAlarm: handled elsewhere -> ${handled.map((h) => h.orderId)}');
        await _clearSystemCopies(handled);
        _afterHandled();
      }
    } catch (e) {
      // Offline / timeout: keep ringing, try again next tick.
      log('OrderAlarm: status check failed -> $e');
    } finally {
      _polling = false;
    }
  }

  /// The live server's push still carries a `notification` block, so when
  /// the app is in the background Android also shows its own plain copy
  /// (tag "FCM-Notification:…") that nothing ever removes. Remove the copies
  /// of orders that are now dealt with.
  Future<void> _clearSystemCopies(List<PendingAlarmOrder> handled) async {
    if (handled.isEmpty) return;
    try {
      final android = FlutterLocalNotificationsPlugin()
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>();
      if (android == null) return;
      final active = await android.getActiveNotifications();
      for (final n in active) {
        final isCopy = handled.any((h) => _pending.isSystemCopyOf(
              tag: n.tag,
              title: n.title,
              body: n.body,
              handled: h,
            ));
        if (isCopy) await android.cancel(id: n.id ?? 0, tag: n.tag);
      }
    } catch (e) {
      log('OrderAlarm: clearing system notifications failed -> $e');
    }
  }

  /// Some orders were dealt with: stop if none are left, otherwise move the
  /// notification (and its buttons) to the newest order still pending.
  Future<void> _afterHandled() async {
    if (_pending.isEmpty) {
      await _stopEverything();
      return;
    }
    final next = _pending.newest!;
    if (next.orderId == _shownId) return;
    _shownId = next.orderId;
    try {
      await FlutterForegroundTask.updateService(
        notificationTitle: next.title.isNotEmpty ? next.title : 'New Order Received!',
        notificationText: next.body,
        notificationButtons: alarmButtonsFor(next.type),
      );
    } catch (e) {
      log('OrderAlarm: notification update failed -> $e');
    }
    if (!_muted) await _restartAudio();
  }

  Future<void> _stopEverything() async {
    if (_isStopping) return;
    _isStopping = true;
    _pollTimer?.cancel();
    _pollTimer = null;
    _autoStopTimer?.cancel();
    await _stopAudio();
    await FlutterForegroundTask.stopService();
  }

  // ── Audio ───────────────────────────────────────────────────────────────

  Future<void> _startAudio() async {
    try {
      await _stopAudio();
      _player = AudioPlayer();
      await _player!.setReleaseMode(ReleaseMode.loop);
      await _player!.play(AssetSource('sounds/${_soundFile()}'));
      log('OrderAlarm: playing ${_soundFile()} in loop');
    } catch (e) {
      log('OrderAlarm: audio error -> $e');
    }
  }

  Future<void> _restartAudio() async {
    await _stopAudio();
    await _startAudio();
    _scheduleAutoStop();
  }

  Future<void> _stopAudio() async {
    try {
      await _player?.stop();
      await _player?.dispose();
      _player = null;
    } catch (_) {}
  }

  String _soundFile() {
    switch (_type.toUpperCase()) {
      case 'READY':  return 'order_ready.mp3';
      case 'UPDATE': return 'reorder.mp3';
      default:       return 'ringing.mp3';
    }
  }

  void _scheduleAutoStop() {
    _autoStopTimer?.cancel();
    _autoStopTimer = Timer(const Duration(seconds: 90), () {
      log('OrderAlarm: auto-stopping after 90s');
      _stopEverything();
    });
  }

  // ── Accept / Decline / OK on this device ────────────────────────────────

  Future<void> _handleAction(String actionId) async {
    if (_isStopping) return;

    final String? orderId = _shownId;
    final PendingAlarmOrder? acted = orderId == null ? null : _pending[orderId];
    if (orderId != null) _pending.remove(orderId);
    if (acted != null) unawaited(_clearSystemCopies([acted]));

    FlutterForegroundTask.sendDataToMain({'action': actionId, 'orderId': orderId});

    // Other orders still waiting → keep ringing for them.
    final bool more = !_pending.isEmpty;
    if (more) {
      unawaited(_afterHandled());
    } else {
      _isStopping = true;
      await _stopAudio();
      _autoStopTimer?.cancel();
      _pollTimer?.cancel();
      _pollTimer = null;
    }

    if (orderId != null && orderId.isNotEmpty) {
      try {
        await initCookies();
        if (actionId == 'accept_order') {
          await apiFetch('/api/admin/orders/$orderId/status', method: 'PATCH', data: {'status': 'ACCEPTED'});
          log('OrderAlarm: order $orderId ACCEPTED');
        } else if (actionId == 'decline_order') {
          await apiFetch('/api/admin/orders/$orderId/cancel', method: 'PATCH');
          log('OrderAlarm: order $orderId CANCELLED');
        }
      } catch (e) {
        log('OrderAlarm: API call failed -> $e');
      }
    }

    if (!more) await FlutterForegroundTask.stopService();
  }
}
