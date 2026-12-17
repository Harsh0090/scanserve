// LIVE ORDERS FIX — port of the website's src/app/lib/socket.js (socketfix,
// 2026-12-08: "orders stopped coming until the page was refreshed") plus the
// app-wide event bus the website gets from window events.
//
// The backend half (sockets/index.js) answers `room_check`, re-joins the
// restaurant room if a join was lost, and emits `restaurant_joined` /
// `socket_auth_error`. This file is the client half, attachable to any socket.
import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:socket_io_client/socket_io_client.dart' as IO;

import '../utils/apiClient.dart' show socketCookieHeader, refreshSocketCookieHeader;

/// One live event from the restaurant room (or a local signal).
class LiveEvent {
  final String name;
  final dynamic data;
  const LiveEvent(this.name, [this.data]);

  @override
  String toString() => 'LiveEvent($name)';
}

/// App-wide equivalent of the website's `window.dispatchEvent(...)` /
/// `addEventListener(...)` pairs. Screens listen here instead of opening
/// their own sockets.
class LiveEvents {
  LiveEvents._();
  static final StreamController<LiveEvent> _ctrl =
      StreamController<LiveEvent>.broadcast();

  static Stream<LiveEvent> get stream => _ctrl.stream;

  /// Only events with one of [names].
  static Stream<LiveEvent> on(Set<String> names) =>
      _ctrl.stream.where((e) => names.contains(e.name));

  static void emit(String name, [dynamic data]) {
    if (!_ctrl.isClosed) _ctrl.add(LiveEvent(name, data));
  }

  /// "load the orders again" — after a reconnect, a re-joined room, the app
  /// coming back to the foreground, an offline sync, …
  static const String ordersRefetch = 'orders_refetch';
  static DateTime? _lastRefetch;

  /// Coalesced: several sockets asking at the same moment (e.g. app resume)
  /// trigger one reload.
  static void requestOrdersRefetch() {
    final now = DateTime.now();
    if (_lastRefetch != null &&
        now.difference(_lastRefetch!) < const Duration(seconds: 1)) {
      return;
    }
    _lastRefetch = now;
    emit(ordersRefetch);
  }
}

/// Connection options matching the website socket (websocket with polling
/// fallback, infinite reconnection 1 s → 5 s, 20 s connect timeout).
Map<String, dynamic> liveSocketOptions(
  String restaurantId, {
  bool forceNew = false,
}) =>
    <String, dynamic>{
      'transports': ['websocket', 'polling'],
      'autoConnect': true,
      'forceNew': forceNew,
      'path': '/socket.io',
      'auth': {'restaurantId': restaurantId},
      'reconnection': true,
      'reconnectionAttempts': 1 << 30, // "Infinity"
      'reconnectionDelay': 1000,
      'reconnectionDelayMax': 5000,
      'timeout': 20000,
      // login cookie: the backend only joins logged-in sockets to the room
      if (socketCookieHeader != null)
        'extraHeaders': <String, String>{'Cookie': socketCookieHeader!},
    };

/// Puts the current login cookie on [socket]'s next handshake.
Future<void> applySocketCookie(IO.Socket socket) async {
  final header = await refreshSocketCookieHeader();
  final opts = socket.io.options;
  if (header == null || opts == null) return;
  opts['extraHeaders'] = <String, String>{'Cookie': header};
}

/// Keeps one socket in its restaurant room. Attach right after creating the
/// socket, [dispose] before disposing it.
class SocketKeepAlive with WidgetsBindingObserver {
  final IO.Socket socket;
  final String label;

  /// Room-check period / answer timeout (website: 30 s / 8 s).
  final Duration roomCheckEvery;
  final Duration roomCheckTimeout;

  bool _disposed = false;
  bool _hasConnectedBefore = false;
  Timer? _reconnectTimer;
  Timer? _roomCheckTimer;
  Timer? _authRetryTimer;
  int _authRetries = 0;
  bool _serverKnowsRoomCheck = false; // older backend does not answer "room_check"
  int _roomCheckMisses = 0;
  bool _roomCheckPending = false;

  SocketKeepAlive(
    this.socket, {
    this.label = 'socket',
    this.roomCheckEvery = const Duration(seconds: 30),
    this.roomCheckTimeout = const Duration(seconds: 8),
    bool watchAppLifecycle = true,
  }) {
    socket.on('connect', _onConnect);
    socket.on('disconnect', _onDisconnect);
    socket.on('socket_auth_error', _onAuthError);
    socket.on('restaurant_joined', _onJoined);
    _roomCheckTimer = Timer.periodic(roomCheckEvery, (_) => checkRoom());
    // created before the cookie was known (e.g. right after login)?
    if (socket.io.options?['extraHeaders'] == null) applySocketCookie(socket);
    if (watchAppLifecycle) WidgetsBinding.instance.addObserver(this);
  }

  void _onConnect(dynamic _) {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    // connected again: load the orders that were missed meanwhile
    if (_hasConnectedBefore) LiveEvents.requestOrdersRefetch();
    _hasConnectedBefore = true;
  }

  void _onDisconnect(dynamic reason) {
    if (_disposed) return;
    if ('$reason' != 'io client disconnect' && _reconnectTimer == null) {
      _reconnectTimer = Timer.periodic(const Duration(seconds: 5), (_) {
        if (_disposed) {
          _reconnectTimer?.cancel();
          _reconnectTimer = null;
        } else if (!socket.connected) {
          socket.connect();
        }
      });
    }
  }

  // 1) Server could not put us in the restaurant room → retry with a fresh
  //    connection: 5 s, 10 s, … max 1 min.
  void _onAuthError(dynamic _) {
    if (_disposed) return;
    _authRetries += 1;
    final wait = Duration(milliseconds: (5000 * _authRetries).clamp(0, 60000));
    debugPrint('⚠️ [$label] socket_auth_error → retry in ${wait.inSeconds}s');
    _authRetryTimer?.cancel();
    _authRetryTimer = Timer(wait, () async {
      if (_disposed) return;
      await applySocketCookie(socket); // maybe logged in again meanwhile
      _reconnectNow();
    });
  }

  void _onJoined(dynamic _) {
    _authRetries = 0;
    debugPrint('📡 [$label] restaurant room joined');
  }

  void _reconnectNow() {
    if (_disposed) return;
    socket.disconnect();
    socket.connect();
  }

  // 2) Every 30 s ask the server "am I still in my room?" (it re-joins if not).
  void checkRoom() {
    if (_disposed || !socket.connected || _roomCheckPending) return;
    _roomCheckPending = true;
    var answered = false;
    final timeout = Timer(roomCheckTimeout, () {
      if (answered || _disposed) return;
      answered = true;
      _roomCheckPending = false;
      // no answer: if this server normally answers, the connection is probably dead
      _roomCheckMisses += 1;
      if (_serverKnowsRoomCheck && _roomCheckMisses >= 2) {
        _roomCheckMisses = 0;
        debugPrint('⚠️ [$label] room_check unanswered twice → reconnecting');
        _reconnectNow();
      }
    });
    try {
      socket.emitWithAck('room_check', null, ack: ([dynamic res]) {
        if (answered || _disposed) return;
        answered = true;
        timeout.cancel();
        _roomCheckPending = false;
        _serverKnowsRoomCheck = true;
        _roomCheckMisses = 0;
        if (res is Map && res['rejoined'] == true) {
          debugPrint('📡 [$label] re-joined restaurant room → refetching orders');
          LiveEvents.requestOrdersRefetch();
        }
      });
    } catch (e) {
      timeout.cancel();
      _roomCheckPending = false;
    }
  }

  // 3) App back in the foreground → check at once and load orders that came
  //    meanwhile (website: visibilitychange).
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || _disposed) return;
    if (!socket.connected) {
      socket.connect();
    } else {
      checkRoom();
    }
    LiveEvents.requestOrdersRefetch();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _reconnectTimer?.cancel();
    _roomCheckTimer?.cancel();
    _authRetryTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    socket.off('connect', _onConnect);
    socket.off('disconnect', _onDisconnect);
    socket.off('socket_auth_error', _onAuthError);
    socket.off('restaurant_joined', _onJoined);
  }
}
