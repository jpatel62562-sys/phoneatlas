import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phoneatlas/phoneatlas.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Helper mock adapter for Dio to simulate HTTP responses in tests.
class MockHttpClientAdapter implements HttpClientAdapter {
  final ResponseBody Function(RequestOptions options) handler;

  MockHttpClientAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody jsonResponseBody(
  Map<String, dynamic> body, {
  int statusCode = 200,
}) {
  final jsonString = jsonEncode(body);
  return ResponseBody.fromString(
    jsonString,
    statusCode,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PhoneAtlas.reset();
  });

  tearDown(() {
    PhoneAtlas.reset();
  });

  group('PhoneAtlas Remote Configuration System', () {
    test(
      '1. Two different App IDs with different validation settings',
      () async {
        final dioApp1 = Dio();
        dioApp1.httpClientAdapter = MockHttpClientAdapter((options) {
          final appId = options.queryParameters['appId'];
          if (appId == 'com.company.app1') {
            return jsonResponseBody({
              'appId': 'com.company.app1',
              'isValidateNumber': true,
            });
          }
          return jsonResponseBody({
            'status': 'error',
            'message': 'Not found',
          }, statusCode: 404);
        });

        // Initialize App 1 (validation TRUE)
        await PhoneAtlas.initialize(appId: 'com.company.app1', dio: dioApp1);

        expect(PhoneAtlas.currentAppId, equals('com.company.app1'));
        expect(PhoneAtlas.isValidationEnabled, isTrue);

        // Verify cached value for App 1
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getBool('phoneatlas_validation_com.company.app1'), isTrue);

        PhoneAtlas.reset();

        final dioApp2 = Dio();
        dioApp2.httpClientAdapter = MockHttpClientAdapter((options) {
          final appId = options.queryParameters['appId'];
          if (appId == 'com.company.app2') {
            return jsonResponseBody({
              'appId': 'com.company.app2',
              'isValidateNumber': false,
            });
          }
          return jsonResponseBody({
            'status': 'error',
            'message': 'Not found',
          }, statusCode: 404);
        });

        // Initialize App 2 (validation FALSE)
        await PhoneAtlas.initialize(appId: 'com.company.app2', dio: dioApp2);

        expect(PhoneAtlas.currentAppId, equals('com.company.app2'));
        expect(PhoneAtlas.isValidationEnabled, isFalse);
        expect(
          prefs.getBool('phoneatlas_validation_com.company.app2'),
          isFalse,
        );

        // Verify App 1 cache was NOT changed or shared
        expect(prefs.getBool('phoneatlas_validation_com.company.app1'), isTrue);
      },
    );

    test('2. Unknown App ID returns predictable error and does not overwrite cache', () async {
      final prefs = await SharedPreferences.getInstance();
      // Pre-populate a valid cache
      await prefs.setBool('phoneatlas_validation_com.company.unknown', false);

      final dio = Dio();
      dio.httpClientAdapter = MockHttpClientAdapter((options) {
        return jsonResponseBody({
          'status': 'error',
          'message': 'Configuration not found for appId',
          'appId': options.queryParameters['appId'],
        });
      });

      await PhoneAtlas.initialize(appId: 'com.company.unknown', dio: dio);

      // Retains existing cached configuration
      expect(PhoneAtlas.isValidationEnabled, isFalse);
      // Valid cache was NOT overwritten by error response
      expect(
        prefs.getBool('phoneatlas_validation_com.company.unknown'),
        isFalse,
      );
    });

    test('2b. Unknown App ID with no cache defaults to TRUE', () async {
      final dio = Dio();
      dio.httpClientAdapter = MockHttpClientAdapter((options) {
        return jsonResponseBody({
          'status': 'error',
          'message': 'Configuration not found for appId',
          'appId': options.queryParameters['appId'],
        });
      });

      await PhoneAtlas.initialize(appId: 'com.company.newunknown', dio: dio);

      // Defaults to TRUE
      expect(PhoneAtlas.isValidationEnabled, isTrue);
    });

    test('3. Missing or empty App ID', () async {
      expect(() => PhoneAtlas.initialize(appId: ''), throwsArgumentError);

      expect(() => PhoneAtlas.initialize(appId: '   '), throwsArgumentError);
    });

    test('4. API unavailable (network error / timeout) falls back to cache or default TRUE', () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('phoneatlas_validation_com.company.offline', false);

      final failingDio = Dio();
      failingDio.httpClientAdapter = MockHttpClientAdapter((options) {
        throw DioException(
          requestOptions: options,
          error: 'Connection timed out',
          type: DioExceptionType.connectionTimeout,
        );
      });

      // When cache exists: uses last successful configuration
      await PhoneAtlas.initialize(
        appId: 'com.company.offline',
        dio: failingDio,
      );

      expect(PhoneAtlas.isValidationEnabled, isFalse);
      expect(
        prefs.getBool('phoneatlas_validation_com.company.offline'),
        isFalse,
      );

      PhoneAtlas.reset();

      // When NO cache exists: defaults to TRUE
      await PhoneAtlas.initialize(
        appId: 'com.company.nocache_offline',
        dio: failingDio,
      );

      expect(PhoneAtlas.isValidationEnabled, isTrue);
    });

    test(
      '5. Configuration caching is completely isolated per App ID',
      () async {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('phoneatlas_validation_com.app.alpha', true);
        await prefs.setBool('phoneatlas_validation_com.app.beta', false);

        final dio = Dio();
        dio.httpClientAdapter = MockHttpClientAdapter((options) {
          // Server error so we rely purely on cache
          throw DioException(
            requestOptions: options,
            error: '500 Server Error',
            type: DioExceptionType.badResponse,
          );
        });

        await PhoneAtlas.initialize(appId: 'com.app.alpha', dio: dio);
        expect(PhoneAtlas.isValidationEnabled, isTrue);

        PhoneAtlas.reset();

        await PhoneAtlas.initialize(appId: 'com.app.beta', dio: dio);
        expect(PhoneAtlas.isValidationEnabled, isFalse);

        // Verify unconfigured app gamma does not inherit alpha or beta
        PhoneAtlas.reset();
        await PhoneAtlas.initialize(appId: 'com.app.gamma', dio: dio);
        expect(PhoneAtlas.isValidationEnabled, isTrue); // default TRUE
      },
    );

    test('6. Explicit local validation override takes priority over remote and cached config', () {
      // Remote / cached is disabled (false)
      PhoneAtlas.reset();

      // Widget with explicit isValidate: true
      final fieldExplicitTrue = PhoneAtlasField(isValidate: true);
      expect(fieldExplicitTrue.isValidate, isTrue);
      expect(fieldExplicitTrue.effectiveIsValidate, isTrue);

      // Widget with explicit isValidate: false
      final fieldExplicitFalse = PhoneAtlasField(isValidate: false);
      expect(fieldExplicitFalse.isValidate, isFalse);
      expect(fieldExplicitFalse.effectiveIsValidate, isFalse);
    });

    testWidgets('6b. Widget respects validation priority in Flutter Form', (
      tester,
    ) async {
      // Step A: Set remote configuration to FALSE
      final dio = Dio();
      dio.httpClientAdapter = MockHttpClientAdapter((options) {
        return jsonResponseBody({
          'appId': 'com.company.testapp',
          'isValidateNumber': false,
        });
      });

      await tester.runAsync(() async {
        await PhoneAtlas.initialize(appId: 'com.company.testapp', dio: dio);
      });
      expect(PhoneAtlas.isValidationEnabled, isFalse);

      final formKey = GlobalKey<FormState>();

      // 1. PhoneAtlasField with NO explicit isValidate: adopts remote config (false)
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Form(
              key: formKey,
              child: PhoneAtlasField(initialCountry: Country.india),
            ),
          ),
        ),
      );

      await tester.enterText(find.byType(TextField), '123');
      await tester.pumpAndSettle();

      // Validate form: should pass because validation is remotely disabled
      expect(formKey.currentState!.validate(), isTrue);

      // 2. PhoneAtlasField with explicit isValidate: true overrides remote config!
      final overrideFormKey = GlobalKey<FormState>();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Form(
              key: overrideFormKey,
              child: PhoneAtlasField(
                isValidate: true, // explicit override
                initialCountry: Country.india,
              ),
            ),
          ),
        ),
      );

      await tester.enterText(find.byType(TextField), '123');
      await tester.pumpAndSettle();

      // Validate form: should fail because developer explicitly requested validation
      expect(overrideFormKey.currentState!.validate(), isFalse);
    });

    test(
      '7. Duplicate initialization avoids redundant network calls',
      () async {
        int requestCount = 0;
        final dio = Dio();
        dio.httpClientAdapter = MockHttpClientAdapter((options) {
          requestCount++;
          return jsonResponseBody({
            'appId': 'com.company.dedup',
            'isValidateNumber': false,
          });
        });

        // Launch multiple concurrent initialization calls
        await Future.wait([
          PhoneAtlas.initialize(appId: 'com.company.dedup', dio: dio),
          PhoneAtlas.initialize(appId: 'com.company.dedup', dio: dio),
          PhoneAtlas.initialize(appId: 'com.company.dedup', dio: dio),
        ]);

        expect(requestCount, equals(1));

        // Sequential initialization call with same appId
        await PhoneAtlas.initialize(appId: 'com.company.dedup', dio: dio);
        expect(requestCount, equals(1)); // still only 1 request made!
      },
    );

    test(
      '8. Manual refresh updates currently initialized App ID and cache',
      () async {
        int fetchCount = 0;
        bool serverValue = false;

        final dio = Dio();
        dio.httpClientAdapter = MockHttpClientAdapter((options) {
          fetchCount++;
          return jsonResponseBody({
            'appId': 'com.company.refreshable',
            'isValidateNumber': serverValue,
          });
        });

        // Initial state: server returns false
        await PhoneAtlas.initialize(appId: 'com.company.refreshable', dio: dio);

        expect(fetchCount, equals(1));
        expect(PhoneAtlas.isValidationEnabled, isFalse);

        final prefs = await SharedPreferences.getInstance();
        expect(
          prefs.getBool('phoneatlas_validation_com.company.refreshable'),
          isFalse,
        );

        // Now server configuration is toggled to true
        serverValue = true;

        // Call refresh
        final refreshResult = await PhoneAtlas.refreshRemoteConfig();
        expect(fetchCount, equals(2));
        expect(refreshResult, isTrue);
        expect(PhoneAtlas.isValidationEnabled, isTrue);
        expect(
          prefs.getBool('phoneatlas_validation_com.company.refreshable'),
          isTrue,
        );
      },
    );

    test('8b. Manual refresh before initialize throws StateError', () async {
      expect(() => PhoneAtlas.refreshRemoteConfig(), throwsStateError);
    });
  });
}
