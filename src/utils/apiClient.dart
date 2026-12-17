import 'dart:async';
import 'package:dio/dio.dart';
import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio_cookie_manager/dio_cookie_manager.dart';
import 'package:path_provider/path_provider.dart';
import 'apiConfig.dart';
// Event bus equivalent for window.dispatchEvent
class TrialExpiredEvent {
  final Map<String, dynamic> data;
  TrialExpiredEvent(this.data);
}
final StreamController<TrialExpiredEvent> trialEventController = StreamController<TrialExpiredEvent>.broadcast();

final Dio dioClient = Dio(
  BaseOptions(
    baseUrl: ApiConfig.baseUrl,
    // Equivalent to credentials: "include" for cookies
    extra: {'withCredentials': true},
    headers: {
      'X-Requested-With': 'XMLHttpRequest',
    },
  ),
)..interceptors.add(
  InterceptorsWrapper(
    onResponse: (response, handler) {
      final data = response.data;
      if (data != null && data is Map<String, dynamic>) {
        if (data['subscriptionStatus'] == 'EXPIRED' || data['code'] == 'TRIAL_EXPIRED') {
          trialEventController.add(TrialExpiredEvent(data));
          return handler.reject(
            DioException(
              requestOptions: response.requestOptions,
              response: response,
              error: 'TRIAL_EXPIRED',
            ),
          );
        }
      }
      return handler.next(response);
    },
    onError: (DioException e, handler) {
      if (e.response?.statusCode == 402 && e.response?.data?['code'] == 'TRIAL_EXPIRED') {
         trialEventController.add(TrialExpiredEvent(e.response?.data ?? {}));
      }
      return handler.next(e);
    },
  ),
);

late PersistCookieJar cookieJar;
bool _cookiesReady = false;

// Idempotent: also called from background isolates (FCM, alarm service).
Future<void> initCookies() async {
  if (_cookiesReady) return;
  _cookiesReady = true;
  final appDocDir = await getApplicationDocumentsDirectory();
  cookieJar = PersistCookieJar(storage: FileStorage("${appDocDir.path}/.cookies/"));
  dioClient.interceptors.add(CookieManager(cookieJar));
  // Keep the socket's copy of the login cookie fresh (login / token renewal).
  // Runs after CookieManager has saved the response's cookies.
  dioClient.interceptors.add(InterceptorsWrapper(
    onResponse: (response, handler) {
      if (response.headers['set-cookie'] != null) refreshSocketCookieHeader();
      handler.next(response);
    },
  ));
  await refreshSocketCookieHeader();
}

/// The login cookie ("token=…") as a `Cookie` header for Socket.IO
/// handshakes. Since the website's security patch the backend only puts a
/// socket in its restaurant room when the handshake carries the login cookie
/// (middleware/ownership.js canSocketJoinRestaurant); without it the socket
/// connects but gets `socket_auth_error` and no live orders.
String? socketCookieHeader;

Future<String?> refreshSocketCookieHeader() async {
  if (!_cookiesReady) return socketCookieHeader;
  try {
    final cookies = await cookieJar.loadForRequest(Uri.parse(ApiConfig.baseUrl));
    socketCookieHeader = cookies.isEmpty
        ? null
        : cookies.map((c) => '${c.name}=${c.value}').join('; ');
  } catch (_) {
    // keep the last known header
  }
  return socketCookieHeader;
}

/// Error thrown by [apiFetch]. Same text as the plain `Exception` it replaces
/// (`'$e'` still prints `Exception: message`), plus the server's machine
/// readable [code] (e.g. "TABLE_BUSY", "EDIT_PASSWORD_WRONG") and the HTTP
/// [status] — the website's utils/api.js keeps both since 2026-12-08.
class ApiException implements Exception {
  final String message;
  final String? code;
  final int? status;
  final dynamic data;

  /// True when the request never got an answer (no internet / timeout / DNS).
  final bool isNetworkFailure;

  ApiException(
    this.message, {
    this.code,
    this.status,
    this.data,
    this.isNetworkFailure = false,
  });

  @override
  String toString() => 'Exception: $message';
}

// Helper function to mimic `apiFetch`
Future<dynamic> apiFetch(String url, {String method = 'GET', dynamic data}) async {
  try {
    final response = await dioClient.request(
        url,
        data: data,
        options: Options(method: method)
    );
    return response.data;
  } on DioException catch (e) {
    final status = e.response?.statusCode;
    if (e.response?.data != null) {
      final errorData = e.response?.data;
      if (errorData is Map) {
         throw ApiException(
           '${errorData['message'] ?? errorData['error'] ?? 'Request failed'}',
           code: errorData['code']?.toString(),
           status: status,
           data: errorData,
         );
      }
      throw ApiException('Request failed with status $status: $errorData', status: status, data: errorData);
    }
    final noAnswer = e.response == null &&
        (e.type == DioExceptionType.connectionError ||
            e.type == DioExceptionType.connectionTimeout ||
            e.type == DioExceptionType.receiveTimeout ||
            e.type == DioExceptionType.sendTimeout ||
            e.type == DioExceptionType.unknown);
    throw ApiException('API ERROR: ${e.message}', status: status, isNetworkFailure: noAnswer);
  }
}
