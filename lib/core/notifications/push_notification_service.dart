import 'dart:convert';
import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../features/mobile/repositories/mobile_repository.dart';
import '../storage/storage_service.dart';

const String _kHighChannelId = 'smarthire_high_importance_v2';
const String _kHighChannelName = 'Thông báo tuyển dụng';
const String _kHighChannelDesc =
    'Thông báo kết quả hồ sơ, lịch phỏng vấn và bài đánh giá';

const String _kSilentChannelId = 'smarthire_silent_channel';
const String _kSilentChannelName = 'Thông báo tuyển dụng (Im lặng)';
const String _kSilentChannelDesc = 'Thông báo không kèm âm thanh và rung';

@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  try {
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp();
    }

    // Nếu payload đã có `notification`, Android/iOS sẽ tự hiển thị trên khay hệ thống.
    // Chỉ hiển thị local notification khi backend gửi data-only message.
    if (message.notification != null) return;

    final title = message.data['title'] as String? ?? 'SmarthireAI';
    final body = message.data['body'] as String?;
    if (body == null || body.trim().isEmpty) return;

    final prefs = await SharedPreferences.getInstance();
    final pushEnabled = prefs.getBool('push_notifications_master') ?? true;
    if (!pushEnabled) return;
    final soundVibrate = prefs.getBool('push_sound_vibrate') ?? true;

    final localNotifications = FlutterLocalNotificationsPlugin();
    const androidSettings = AndroidInitializationSettings('@mipmap/ic_launcher');
    const darwinSettings = DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
    );
    await localNotifications.initialize(
      settings: const InitializationSettings(
        android: androidSettings,
        iOS: darwinSettings,
      ),
    );

    final channelId = soundVibrate ? _kHighChannelId : _kSilentChannelId;
    final channelName = soundVibrate ? _kHighChannelName : _kSilentChannelName;
    final channelDesc = soundVibrate ? _kHighChannelDesc : _kSilentChannelDesc;

    if (Platform.isAndroid) {
      final androidPlugin = localNotifications
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>();
      await androidPlugin?.createNotificationChannel(
        AndroidNotificationChannel(
          channelId,
          channelName,
          description: channelDesc,
          importance: soundVibrate ? Importance.max : Importance.high,
          playSound: soundVibrate,
          enableVibration: soundVibrate,
        ),
      );
    }

    await localNotifications.show(
      id: message.hashCode,
      title: title,
      body: body,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          channelId,
          channelName,
          channelDescription: channelDesc,
          importance: soundVibrate ? Importance.max : Importance.high,
          priority: soundVibrate ? Priority.max : Priority.high,
          playSound: soundVibrate,
          enableVibration: soundVibrate,
          icon: '@mipmap/ic_launcher',
        ),
        iOS: DarwinNotificationDetails(
          presentAlert: true,
          presentBadge: true,
          presentSound: soundVibrate,
        ),
      ),
      payload: jsonEncode(message.data),
    );
  } catch (e) {
    debugPrint('FCM background handler error: $e');
  }
}

class PushNotificationService {
  static const String _highChannelId = _kHighChannelId;
  static const String _highChannelName = _kHighChannelName;
  static const String _highChannelDesc = _kHighChannelDesc;

  static const String _silentChannelId = _kSilentChannelId;
  static const String _silentChannelName = _kSilentChannelName;
  static const String _silentChannelDesc = _kSilentChannelDesc;

  final StorageService _storageService;
  final MobileRepository _mobileRepository;
  final FlutterLocalNotificationsPlugin _localNotifications =
      FlutterLocalNotificationsPlugin();

  GoRouter? _router;
  bool _initialized = false;
  bool _localInitialized = false;
  bool _firebaseAvailable = false;
  String? _currentToken;
  String? _lastSyncedToken;
  String? _lastSyncError;

  bool get isFirebaseAvailable => _firebaseAvailable;
  String? get currentToken => _currentToken;
  String? get lastSyncError => _lastSyncError;

  PushNotificationService(this._storageService, this._mobileRepository);

  Future<void> initialize({required GoRouter router}) async {
    _router = router;
    if (_initialized) return;
    _initialized = true;

    await _initLocalNotifications();
    await requestSystemPermission();
    await _initFirebaseMessaging();
  }

  Future<void> _initLocalNotifications() async {
    if (_localInitialized) return;
    _localInitialized = true;
    const androidSettings = AndroidInitializationSettings('@mipmap/ic_launcher');
    const darwinSettings = DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
    );

    await _localNotifications.initialize(
      settings: const InitializationSettings(
        android: androidSettings,
        iOS: darwinSettings,
      ),
      onDidReceiveNotificationResponse: (response) {
        _navigateFromPayload(response.payload);
      },
    );

    if (Platform.isAndroid) {
      final androidPlugin = _localNotifications
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>();
      await androidPlugin?.createNotificationChannel(
        const AndroidNotificationChannel(
          _highChannelId,
          _highChannelName,
          description: _highChannelDesc,
          importance: Importance.max,
          playSound: true,
          enableVibration: true,
        ),
      );
      await androidPlugin?.createNotificationChannel(
        const AndroidNotificationChannel(
          _silentChannelId,
          _silentChannelName,
          description: _silentChannelDesc,
          importance: Importance.high,
          playSound: false,
          enableVibration: false,
        ),
      );
    }
  }

  Future<void> requestSystemPermission() async {
    if (Platform.isAndroid) {
      final androidPlugin = _localNotifications
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>();
      await androidPlugin?.requestNotificationsPermission();
    }
    if (_firebaseAvailable) {
      await FirebaseMessaging.instance.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      );
    }
  }

  Future<bool?> areAndroidNotificationsEnabled() async {
    if (!Platform.isAndroid) return true;
    final androidPlugin = _localNotifications
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();
    return androidPlugin?.areNotificationsEnabled();
  }

  Future<void> _initFirebaseMessaging() async {
    try {
      if (Firebase.apps.isEmpty) {
        await Firebase.initializeApp();
      }
      _firebaseAvailable = true;
    } catch (e) {
      // Cho phép app chạy bình thường nếu chưa thêm google-services.json
      debugPrint(
        'Firebase chưa được cấu hình (thiếu google-services.json / GoogleService-Info.plist): $e',
      );
      return;
    }

    FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);

    await FirebaseMessaging.instance.setForegroundNotificationPresentationOptions(
      alert: true,
      badge: true,
      sound: true,
    );

    await FirebaseMessaging.instance.requestPermission(
      alert: true,
      badge: true,
      sound: true,
    );

    FirebaseMessaging.onMessage.listen(_onForegroundMessage);
    FirebaseMessaging.onMessageOpenedApp.listen(_handleRemoteMessageTap);

    final initialMessage = await FirebaseMessaging.instance.getInitialMessage();
    if (initialMessage != null) {
      Future.microtask(() => _handleRemoteMessageTap(initialMessage));
    }

    // ignore: deprecated_member_use
    FirebaseMessaging.instance.onTokenRefresh.listen((newToken) {
      _currentToken = newToken;
      syncDeviceToken(force: true, overrideToken: newToken);
    });

    try {
      // ignore: deprecated_member_use
      final token = await FirebaseMessaging.instance.getToken();
      if (token != null && token.trim().isNotEmpty) {
        _currentToken = token;
        await syncDeviceToken(force: true, overrideToken: token);
      }
    } catch (e) {
      debugPrint('Không thể lấy FCM token: $e');
    }
  }

  Future<void> _onForegroundMessage(RemoteMessage message) async {
    final notification = message.notification;
    final title = notification?.title ??
        message.data['title'] as String? ??
        'SmarthireAI';
    final body = notification?.body ?? message.data['body'] as String?;

    if (body == null && notification == null) return;

    await showLocalNotification(
      id: message.hashCode,
      title: title,
      body: body ?? '',
      data: message.data,
    );
  }

  /// Hiển thị local notification trên màn hình (tôn trọng cài đặt bật/tắt
  /// thông báo và âm thanh/rung của người dùng).
  Future<void> showLocalNotification({
    int? id,
    required String title,
    required String body,
    Map<String, dynamic>? data,
  }) async {
    if (!_storageService.isPushNotificationsEnabled()) return;
    if (!_localInitialized) {
      await _initLocalNotifications();
    }

    final soundVibrate = _storageService.isSoundVibrateEnabled();
    final channelId = soundVibrate ? _highChannelId : _silentChannelId;
    final channelName = soundVibrate ? _highChannelName : _silentChannelName;
    final channelDesc = soundVibrate ? _highChannelDesc : _silentChannelDesc;

    await _localNotifications.show(
      id: id ?? DateTime.now().millisecondsSinceEpoch.remainder(100000),
      title: title,
      body: body,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          channelId,
          channelName,
          channelDescription: channelDesc,
          importance: soundVibrate ? Importance.max : Importance.high,
          priority: soundVibrate ? Priority.max : Priority.high,
          playSound: soundVibrate,
          enableVibration: soundVibrate,
          icon: '@mipmap/ic_launcher',
        ),
        iOS: DarwinNotificationDetails(
          presentAlert: true,
          presentBadge: true,
          presentSound: soundVibrate,
        ),
      ),
      payload: data != null ? jsonEncode(data) : null,
    );
  }

  Future<void> syncDeviceToken({
    bool force = false,
    String? overrideToken,
  }) async {
    if (!_firebaseAvailable) return;
    if (!_storageService.isPushNotificationsEnabled()) return;

    final accessToken = await _storageService.getAccessToken();
    final tenantCode = _storageService.getTenantCode();
    if (accessToken == null || tenantCode == null) return;

    try {
      var fcmToken = overrideToken ?? _currentToken;
      if (fcmToken == null || fcmToken.trim().isEmpty) {
        // ignore: deprecated_member_use
        fcmToken = await FirebaseMessaging.instance.getToken();
        if (fcmToken != null && fcmToken.trim().isNotEmpty) {
          _currentToken = fcmToken;
        }
      }
      if (fcmToken == null || fcmToken.trim().isEmpty) return;
      if (!force && fcmToken == _lastSyncedToken) return;

      await _mobileRepository.registerDeviceToken(
        fcmToken: fcmToken,
        platform: Platform.isIOS ? 'IOS' : 'ANDROID',
      );
      _lastSyncedToken = fcmToken;
      _lastSyncError = null;
    } catch (e) {
      _lastSyncError = e.toString().replaceAll('Exception: ', '');
      debugPrint('Không thể đồng bộ FCM token: $e');
    }
  }

  void clearSyncedToken() {
    _lastSyncedToken = null;
  }

  void _handleRemoteMessageTap(RemoteMessage message) {
    _navigateFromData(message.data);
  }

  void _navigateFromPayload(String? payload) {
    if (payload == null || payload.trim().isEmpty) {
      _navigateToPath(null);
      return;
    }
    try {
      final decoded = jsonDecode(payload);
      if (decoded is Map<String, dynamic>) {
        _navigateFromData(decoded);
        return;
      }
    } catch (_) {}
    _navigateToPath(null);
  }

  void _navigateFromData(Map<String, dynamic> data) {
    String? path = data['path'] as String?;
    if (path == null || path.trim().isEmpty) {
      final rawPayloadJson = data['payloadJson'] as String?;
      if (rawPayloadJson != null && rawPayloadJson.trim().isNotEmpty) {
        try {
          final decoded = jsonDecode(rawPayloadJson);
          if (decoded is Map<String, dynamic>) {
            path = decoded['path'] as String?;
          }
        } catch (_) {}
      }
    }
    _navigateToPath(path);
  }

  void _navigateToPath(String? rawPath) {
    final router = _router;
    if (router == null) return;

    final normalized =
        rawPath?.trim().replaceFirst(RegExp(r'^/candidate(?=/)'), '');
    if (normalized == null || normalized.isEmpty) {
      router.push('/profile/notifications?tab=inbox');
      return;
    }

    final appMatch = RegExp(r'^/applications/(\d+)$').firstMatch(normalized);
    if (appMatch != null) {
      router.push('/applications/${appMatch.group(1)}');
      return;
    }

    final interviewMatch =
        RegExp(r'^/(?:profile/)?interviews/(\d+)$').firstMatch(normalized);
    if (interviewMatch != null) {
      router.push('/profile/interviews/${interviewMatch.group(1)}');
      return;
    }

    if (normalized.startsWith('/interview-schedules') ||
        normalized.startsWith('/schedules') ||
        normalized == '/profile/interviews') {
      router.push('/profile/interviews');
      return;
    }

    final jobMatch = RegExp(r'^/jobs/(\d+)$').firstMatch(normalized);
    if (jobMatch != null) {
      router.push('/jobs/${jobMatch.group(1)}');
      return;
    }

    if (normalized.startsWith('/assessments')) {
      router.go('/assessments');
      return;
    }

    router.push('/profile/notifications?tab=inbox');
  }
}

