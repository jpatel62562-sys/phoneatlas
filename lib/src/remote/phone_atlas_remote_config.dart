import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:pretty_dio_logger/pretty_dio_logger.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Represents the parsed result of a remote configuration API call.
@immutable
class RemoteConfigResponse {
  /// The application identifier associated with this configuration.
  final String? appId;

  /// Whether phone number validation is enabled remotely.
  final bool? isValidateNumber;

  /// Whether the configuration fetch was successful with a valid boolean value.
  final bool isSuccess;

  /// Error message if the request failed or returned an error payload.
  final String? errorMessage;

  const RemoteConfigResponse._({
    this.appId,
    this.isValidateNumber,
    required this.isSuccess,
    this.errorMessage,
  });

  /// Factory for a successful remote configuration response.
  factory RemoteConfigResponse.success({
    required String appId,
    required bool isValidateNumber,
  }) {
    return RemoteConfigResponse._(
      appId: appId,
      isValidateNumber: isValidateNumber,
      isSuccess: true,
    );
  }

  /// Factory for a failed or malformed remote configuration response.
  factory RemoteConfigResponse.failure({
    required String errorMessage,
    String? appId,
  }) {
    return RemoteConfigResponse._(
      appId: appId,
      isSuccess: false,
      errorMessage: errorMessage,
    );
  }

  @override
  String toString() {
    return 'RemoteConfigResponse(isSuccess: $isSuccess, appId: $appId, '
        'isValidateNumber: $isValidateNumber, error: $errorMessage)';
  }
}

/// Service that handles fetching and caching per-application remote validation configurations.
class PhoneAtlasRemoteConfig {
  /// Default production Google Apps Script deployment URL.
  static const String defaultEndpointUrl =
      'https://script.google.com/macros/s/AKfycbxC-p8-8Cw3-00UWNd7oVNEn4pxrB5t-xf6nAB1hfiiG-oY49vV8onNKMvBzMhkg5n1lQ/exec';

  /// Prefix used for SharedPreferences cache keys.
  static const String cacheKeyPrefix = 'phoneatlas_validation_';

  /// Generates the SharedPreferences cache key for a given [appId].
  static String getCacheKey(String appId) {
    return '$cacheKeyPrefix${appId.trim()}';
  }

  /// Creates a configured [Dio] client with optional [PrettyDioLogger].
  static Dio createDio({
    Duration timeout = const Duration(seconds: 10),
    bool? enableLogging,
  }) {
    final dio = Dio(
      BaseOptions(
        connectTimeout: timeout,
        receiveTimeout: timeout,
        sendTimeout: timeout,
        followRedirects: true,
        maxRedirects: 5,
        responseType: ResponseType.json,
      ),
    );

    final effectiveLogging = enableLogging ?? kDebugMode;
    if (effectiveLogging) {
      dio.interceptors.add(
        PrettyDioLogger(
          requestHeader: false,
          requestBody: false,
          responseBody: true,
          responseHeader: false,
          error: true,
          compact: true,
        ),
      );
    }

    return dio;
  }

  /// Reads the cached validation state for [appId] from [SharedPreferences].
  ///
  /// Returns `null` if no configuration has been cached yet for this [appId].
  static Future<bool?> getCachedValidation(
    String appId, {
    SharedPreferences? preferences,
  }) async {
    final prefs = preferences ?? await SharedPreferences.getInstance();
    final key = getCacheKey(appId);
    return prefs.getBool(key);
  }

  /// Stores the successful validation state for [appId] in [SharedPreferences].
  static Future<bool> setCachedValidation(
    String appId,
    bool isValidateNumber, {
    SharedPreferences? preferences,
  }) async {
    final prefs = preferences ?? await SharedPreferences.getInstance();
    final key = getCacheKey(appId);
    return prefs.setBool(key, isValidateNumber);
  }

  /// Fetches the remote configuration for [appId] via GET request using [Dio].
  ///
  /// The [appId] is passed as a query parameter (`?appId=<appId>`).
  static Future<RemoteConfigResponse> fetchRemoteConfig({
    required String appId,
    String endpointUrl = defaultEndpointUrl,
    Dio? dio,
    Duration timeout = const Duration(seconds: 10),
    bool? enableLogging,
  }) async {
    final trimmedAppId = appId.trim();
    if (trimmedAppId.isEmpty) {
      return RemoteConfigResponse.failure(
        errorMessage: 'App ID cannot be empty',
        appId: appId,
      );
    }

    final client =
        dio ?? createDio(timeout: timeout, enableLogging: enableLogging);

    try {
      final response = await client.get<dynamic>(
        endpointUrl,
        queryParameters: {'appId': trimmedAppId},
        options: Options(followRedirects: true, maxRedirects: 5),
      );

      return parseResponse(response.data, requestedAppId: trimmedAppId);
    } on DioException catch (dioErr) {
      final message = dioErr.message ?? dioErr.type.toString();
      return RemoteConfigResponse.failure(
        errorMessage: 'Network error fetching configuration: $message',
        appId: trimmedAppId,
      );
    } catch (err) {
      return RemoteConfigResponse.failure(
        errorMessage: 'Unexpected error fetching configuration: $err',
        appId: trimmedAppId,
      );
    }
  }

  /// Parses the raw API response body into a [RemoteConfigResponse].
  static RemoteConfigResponse parseResponse(
    dynamic data, {
    required String requestedAppId,
  }) {
    dynamic jsonMap = data;

    if (jsonMap is String) {
      try {
        jsonMap = jsonDecode(jsonMap);
      } catch (_) {
        return RemoteConfigResponse.failure(
          errorMessage: 'Malformed JSON response: $data',
          appId: requestedAppId,
        );
      }
    }

    if (jsonMap is! Map) {
      return RemoteConfigResponse.failure(
        errorMessage: 'Invalid API response format (expected JSON object)',
        appId: requestedAppId,
      );
    }

    final map = Map<String, dynamic>.from(jsonMap);

    // Check for explicit error responses from the Apps Script API
    if (map['status'] == 'error' || map.containsKey('error')) {
      final errorMsg =
          map['message']?.toString() ??
          map['error']?.toString() ??
          'Unknown API error';
      return RemoteConfigResponse.failure(
        errorMessage: errorMsg,
        appId: map['appId']?.toString() ?? requestedAppId,
      );
    }

    // Verify boolean isValidateNumber presence
    if (!map.containsKey('isValidateNumber')) {
      return RemoteConfigResponse.failure(
        errorMessage: 'Missing "isValidateNumber" in API response',
        appId: map['appId']?.toString() ?? requestedAppId,
      );
    }

    final rawValue = map['isValidateNumber'];
    bool? parsedBool;
    if (rawValue is bool) {
      parsedBool = rawValue;
    } else if (rawValue is String) {
      final lower = rawValue.trim().toLowerCase();
      if (lower == 'true') parsedBool = true;
      if (lower == 'false') parsedBool = false;
    }

    if (parsedBool == null) {
      return RemoteConfigResponse.failure(
        errorMessage:
            'Invalid type for "isValidateNumber": expected boolean, got $rawValue',
        appId: map['appId']?.toString() ?? requestedAppId,
      );
    }

    final returnedAppId = map['appId']?.toString().trim() ?? requestedAppId;

    return RemoteConfigResponse.success(
      appId: returnedAppId,
      isValidateNumber: parsedBool,
    );
  }
}
