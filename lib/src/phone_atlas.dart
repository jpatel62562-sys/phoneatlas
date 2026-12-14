import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'remote/phone_atlas_remote_config.dart';

/// Entry point and configuration manager for the PhoneAtlas package.
///
/// Provides per-application remote configuration for phone number validation,
/// caching validation rules locally with [SharedPreferences], and managing
/// runtime validation states.
class PhoneAtlas {
  PhoneAtlas._();

  static String? _currentAppId;
  static bool _isValidationEnabled = true;
  static bool _isInitialized = false;

  static String _endpointUrl = PhoneAtlasRemoteConfig.defaultEndpointUrl;
  static Dio? _dio;
  static SharedPreferences? _preferences;
  static Duration _timeout = const Duration(seconds: 10);
  static bool? _enableLogging;

  // Track in-flight initialization to prevent duplicate concurrent network requests
  static Future<void>? _inFlightInit;
  static String? _inFlightAppId;

  /// Notifier that broadcasts changes to [isValidationEnabled] to reactive widgets.
  static final ValueNotifier<bool> validationNotifier = ValueNotifier<bool>(
    true,
  );

  /// Currently initialized application ID, or `null` if [initialize] has not been called.
  static String? get currentAppId => _currentAppId;

  /// Whether PhoneAtlas has completed initialization for at least one application ID.
  static bool get isInitialized => _isInitialized;

  /// Whether phone number validation is currently enabled for the active [currentAppId].
  ///
  /// Priority:
  /// 1. Remote configuration from the Google Apps Script API for the active [appId].
  /// 2. Cached configuration in local storage for this [appId].
  /// 3. Default `true` if no configuration is found or if uninitialized.
  static bool get isValidationEnabled => _isValidationEnabled;

  /// Initializes PhoneAtlas remote validation configuration for [appId].
  ///
  /// ```dart
  /// await PhoneAtlas.initialize(
  ///   appId: 'com.company.myapp',
  /// );
  /// ```
  ///
  /// If the API is unreachable or returns an error, PhoneAtlas falls back to the
  /// last successful cached configuration for this [appId]. If no cached
  /// configuration exists, validation defaults to `true`.
  ///
  /// Consecutive or concurrent calls with the same [appId] reuse the in-flight
  /// or completed initialization to prevent duplicate network requests.
  static Future<void> initialize({
    required String appId,
    String? endpointUrl,
    Dio? dio,
    SharedPreferences? preferences,
    bool? enableLogging,
    Duration timeout = const Duration(seconds: 10),
  }) {
    final trimmedAppId = appId.trim();
    if (trimmedAppId.isEmpty) {
      throw ArgumentError.value(appId, 'appId', 'App ID cannot be empty');
    }

    // Reuse existing initialization if already initialized with the exact same appId
    if (_isInitialized && _currentAppId == trimmedAppId) {
      return Future<void>.value();
    }

    // Reuse in-flight initialization if already running for the exact same appId
    if (_inFlightInit != null && _inFlightAppId == trimmedAppId) {
      return _inFlightInit!;
    }

    // Store custom configuration options
    if (endpointUrl != null) _endpointUrl = endpointUrl;
    if (dio != null) _dio = dio;
    if (preferences != null) _preferences = preferences;
    if (enableLogging != null) _enableLogging = enableLogging;
    _timeout = timeout;

    _inFlightAppId = trimmedAppId;
    _inFlightInit = _performInitialize(trimmedAppId);

    return _inFlightInit!;
  }

  static Future<void> _performInitialize(String appId) async {
    try {
      // 1. Check local cache first for this specific appId
      final cachedValue = await PhoneAtlasRemoteConfig.getCachedValidation(
        appId,
        preferences: _preferences,
      );

      // If cached value exists, activate it immediately
      if (cachedValue != null) {
        _isValidationEnabled = cachedValue;
        validationNotifier.value = _isValidationEnabled;
      } else {
        // Default to true when no cache exists yet
        _isValidationEnabled = true;
        validationNotifier.value = true;
      }

      // 2. Fetch remote configuration from the public Google Apps Script GET API
      final response = await PhoneAtlasRemoteConfig.fetchRemoteConfig(
        appId: appId,
        endpointUrl: _endpointUrl,
        dio: _dio,
        timeout: _timeout,
        enableLogging: _enableLogging,
      );

      // 3. Update cache and state only on a valid response
      if (response.isSuccess && response.isValidateNumber != null) {
        _isValidationEnabled = response.isValidateNumber!;
        validationNotifier.value = _isValidationEnabled;

        await PhoneAtlasRemoteConfig.setCachedValidation(
          appId,
          response.isValidateNumber!,
          preferences: _preferences,
        );
      } else {
        // If API fails or is unavailable, we retain the cached configuration
        // (or default true). We NEVER overwrite valid cached config with malformed responses.
        if (cachedValue == null) {
          _isValidationEnabled = true;
          validationNotifier.value = true;
        }
      }

      _currentAppId = appId;
      _isInitialized = true;
    } finally {
      _inFlightInit = null;
      _inFlightAppId = null;
    }
  }

  /// Manually refreshes the remote configuration for the currently initialized [currentAppId].
  ///
  /// ```dart
  /// await PhoneAtlas.refreshRemoteConfig();
  /// ```
  ///
  /// Updates local cache only if a valid response is received from the server.
  /// Throws [StateError] if called before [initialize].
  static Future<bool> refreshRemoteConfig() async {
    final appId = _currentAppId;
    if (!_isInitialized || appId == null) {
      throw StateError(
        'PhoneAtlas must be initialized before calling refreshRemoteConfig(). '
        'Call await PhoneAtlas.initialize(appId: ...) first.',
      );
    }

    final response = await PhoneAtlasRemoteConfig.fetchRemoteConfig(
      appId: appId,
      endpointUrl: _endpointUrl,
      dio: _dio,
      timeout: _timeout,
      enableLogging: _enableLogging,
    );

    if (response.isSuccess && response.isValidateNumber != null) {
      _isValidationEnabled = response.isValidateNumber!;
      validationNotifier.value = _isValidationEnabled;

      await PhoneAtlasRemoteConfig.setCachedValidation(
        appId,
        response.isValidateNumber!,
        preferences: _preferences,
      );
    }

    return _isValidationEnabled;
  }

  /// Resets the internal singleton state. Primarily intended for testing.
  @visibleForTesting
  static void reset({bool clearCache = false}) {
    _currentAppId = null;
    _isValidationEnabled = true;
    _isInitialized = false;
    _inFlightInit = null;
    _inFlightAppId = null;
    _dio = null;
    _preferences = null;
    _enableLogging = null;
    _endpointUrl = PhoneAtlasRemoteConfig.defaultEndpointUrl;
    _timeout = const Duration(seconds: 10);
    validationNotifier.value = true;
  }
}
