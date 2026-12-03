import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quickdesk_android/controller/private_directory_page.dart';
import 'package:quickdesk_android/core/app_settings.dart';
import 'package:quickdesk_android/l10n/app_strings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'server without the private directory keeps settings and shows a Chinese prompt',
    (tester) async {
      L10n.locale = AppLocale.zh;
      SharedPreferences.setMockInitialValues({
        'signaling_url': 'wss://private.example',
        'api_key': 'test-key',
      });
      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            const MaterialApp(home: PrivateDirectoryPage()),
          );
          await tester.pumpAndSettle();
          expect(find.text(L10n.t('directory.disabled')), findsOneWidget);
          expect(find.byType(TextField), findsNothing);
          expect(
              find.byTooltip(L10n.t('connect.serverSettings')), findsOneWidget);
          await tester.pumpWidget(const SizedBox());
        },
        () => MockClient((request) async {
          expect(request.url.path, '/v1/private/devices');
          return http.Response('404 page not found', 404);
        }),
      );
    },
  );

  testWidgets(
      'private device cards use the shared ID and connect without a prompt',
      (tester) async {
    L10n.locale = AppLocale.zh;
    SharedPreferences.setMockInitialValues({
      'signaling_url': 'wss://private.example',
      'api_key': 'test-key',
    });
    final paths = <String>[];
    await http.runWithClient(() async {
      await tester.pumpWidget(
        const MaterialApp(home: PrivateDirectoryPage()),
      );
      await tester.pumpAndSettle();
      expect(find.text('Office Mac'), findsOneWidget);
      expect(find.text('#100000001 · 在线'), findsOneWidget);
      expect(find.text('#100000002 · 离线'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);

      await tester.tap(find.text('#100000002 · 离线'));
      await tester.pumpAndSettle();
      expect(paths, ['/v1/private/devices']);

      await tester.tap(find.text('Office Mac'));
      await tester.pumpAndSettle();
      expect(paths, contains('/v1/private/devices/100000001/connect'));
      expect(paths.any((path) => path.endsWith('access-code:verify')), isFalse);
      expect(find.byType(SnackBar), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
        () => MockClient((request) async {
              expect(request.headers['X-API-Key'], 'test-key');
              expect(request.followRedirects, isFalse);
              final path = request.url.path;
              paths.add(path);
              switch (path) {
                case '/v1/private/devices':
                  return http.Response(
                    '{"devices":['
                    '{"device_id":"100000001","display_name":"Office Mac","os":"macOS","online":true},'
                    '{"device_id":"100000002","display_name":"Studio","os":"macOS","online":false}'
                    ']}',
                    200,
                  );
                case '/v1/private/devices/100000001/connect':
                  expect(request.method, 'POST');
                  expect(request.body, isEmpty);
                  return http.Response('{"code":"HOST_OFFLINE"}', 409);
                case '/v1/ice-config':
                  return http.Response('{"ice_servers":[]}', 200);
                default:
                  throw StateError('Unexpected request: ${request.url}');
              }
            }));
  });

  test(
      'iOS reads its last server setting from Keychain and stores replacements there',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({
      'ios_self_hosted_connection': '[{"server":"wss://private.example",'
          '"key":"test-key","accessCode":"private-code","device":"100000001"}]',
    });

    final settings = await AppSettings.load();
    expect(settings.signalingUrl, 'wss://private.example');
    expect(settings.apiKey, 'test-key');
    expect(settings.lastDeviceId, '100000001');
    await AppSettings.save(
        signalingUrl: 'wss://new.example', apiKey: 'new-key');
    final updated = await AppSettings.load();
    expect(updated.signalingUrl, 'wss://new.example');
    expect(updated.apiKey, 'new-key');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getKeys(), isEmpty);
  });
}
