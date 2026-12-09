import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'core/di/injection.dart';
import 'core/network/dio_client.dart';
import 'core/notifications/push_notification_service.dart';
import 'core/routes/app_router.dart';
import 'core/storage/storage_service.dart';
import 'core/theme/app_theme.dart';
import 'features/auth/bloc/auth_bloc.dart';
import 'features/auth/bloc/auth_event.dart';
import 'features/auth/bloc/auth_state.dart';
import 'features/jobs/bloc/job_bloc.dart';
import 'features/tenant/bloc/tenant_bloc.dart';
import 'features/tenant/bloc/tenant_event.dart';
import 'features/tenant/bloc/tenant_state.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  try {
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp();
    }
    FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
  } catch (e) {
    debugPrint('Firebase early init skipped: $e');
  }

  // Khởi tạo các dịch vụ nền tảng (Storage, Network, Repositories)
  await initDependencies();

  runApp(const SmartHireApp());
}

class SmartHireApp extends StatefulWidget {
  const SmartHireApp({super.key});

  @override
  State<SmartHireApp> createState() => _SmartHireAppState();
}

class _SmartHireAppState extends State<SmartHireApp> {
  late final GoRouter _router;
  late final AuthBloc _authBloc;
  late final DioClient _dioClient;
  late final PushNotificationService _pushService;

  @override
  void initState() {
    super.initState();
    final storageService = getIt<StorageService>();
    _router = createAppRouter(storageService);
    _authBloc = getIt<AuthBloc>()..add(CheckAuthStatusEvent());
    _dioClient = getIt<DioClient>();
    _pushService = getIt<PushNotificationService>();
    _dioClient.onSessionExpired = () {
      if (!_authBloc.isClosed) {
        _authBloc.add(SessionExpiredEvent());
      }
    };
    _initPushNotifications();
  }

  Future<void> _initPushNotifications() async {
    await _pushService.initialize(router: _router);
    if (_authBloc.state is Authenticated) {
      await _pushService.syncDeviceToken();
    }
  }

  @override
  void dispose() {
    _dioClient.onSessionExpired = null;
    _authBloc.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MultiBlocProvider(
      providers: [
        BlocProvider<TenantBloc>(
          create: (_) => getIt<TenantBloc>()..add(LoadCachedTenantEvent()),
        ),
        BlocProvider<AuthBloc>.value(value: _authBloc),
        BlocProvider<JobBloc>(
          create: (_) => getIt<JobBloc>(),
        ),
      ],
      child: MultiBlocListener(
        listeners: [
          BlocListener<AuthBloc, AuthState>(
            listener: (context, authState) {
              if (authState is Authenticated) {
                _pushService.syncDeviceToken();
              } else if (authState is Unauthenticated) {
                _pushService.clearSyncedToken();
              }
            },
          ),
          BlocListener<TenantBloc, TenantState>(
            listener: (context, tenantState) {
              if (tenantState is TenantSelected &&
                  _authBloc.state is Authenticated) {
                _pushService.syncDeviceToken(force: true);
              }
            },
          ),
        ],
        child: BlocBuilder<TenantBloc, TenantState>(
        builder: (context, tenantState) {
          // Dynamic theme theo màu thương hiệu của công ty (nếu có cấu hình)
          Color? brandColor;
          if (tenantState is TenantSelected) {
            brandColor = AppTheme.parseHexColor(tenantState.tenant.primaryColor);
          }

          return MaterialApp.router(
            title: 'SmarthireAI',
            debugShowCheckedModeBanner: false,
            theme: AppTheme.getTheme(dynamicPrimary: brandColor),
            routerConfig: _router,
          );
        },
        ),
      ),
    );
  }
}
