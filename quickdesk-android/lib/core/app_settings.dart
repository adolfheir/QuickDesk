/// app_settings.dart - 全局设置（信令服务器地址 / API Key / 最近设备）
///
/// 主控端连接页与被控端 HostController 共用同一份服务器配置。
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

const kDefaultSignalingUrl = 'wss://qdsignaling.quickcoder.cc';
const _kLegacyDefaultSignalingUrls = {
  'ws://qdsignaling.quickcoder.cc:8060',
  'wss://qd.quickcoder.cn',
};
const kBuildTimeApiKey = String.fromEnvironment('QUICKDESK_API_KEY');

class AppSettings {
  static final changes = ValueNotifier<int>(0);
  static const _kSignalingUrl = 'signaling_url';
  static const _kApiKey = 'api_key';
  static const _kLastDeviceId = 'last_device_id';
  static const _kServerSettings = 'server_settings';
  static const _kPreviousIosRecord = 'ios_self_hosted_connection';
  static const _secureStorage = FlutterSecureStorage();

  static bool get _usesIosKeychain =>
      defaultTargetPlatform == TargetPlatform.iOS;

  final String signalingUrl;
  final String apiKey;
  final String lastDeviceId;
  final bool configured;

  AppSettings({
    required this.signalingUrl,
    required this.apiKey,
    required this.lastDeviceId,
    this.configured = true,
  });

  /// API Key 为空时返回 null（API 客户端以 null 表示"未启用"）
  String? get apiKeyOrNull => apiKey.isEmpty ? null : apiKey;

  static Future<AppSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    var record = _parseServerSettings(
      _usesIosKeychain
          ? await _secureStorage.read(key: _kServerSettings)
          : prefs.getString(_kServerSettings),
    );
    if (record == null && _usesIosKeychain) {
      record = _parseServerSettings(
        await _secureStorage.read(key: _kPreviousIosRecord),
      );
    }
    var signalingUrl =
        record?.url ?? prefs.getString(_kSignalingUrl) ?? kDefaultSignalingUrl;
    if (_kLegacyDefaultSignalingUrls.contains(signalingUrl)) {
      signalingUrl = kDefaultSignalingUrl;
    }
    return AppSettings(
      signalingUrl: signalingUrl,
      apiKey: record?.key ?? prefs.getString(_kApiKey) ?? kBuildTimeApiKey,
      lastDeviceId: prefs.getString(_kLastDeviceId) ?? record?.device ?? '',
      configured: record != null || prefs.containsKey(_kSignalingUrl),
    );
  }

  static ({String url, String key, String? device})? _parseServerSettings(
    String? raw,
  ) {
    if (raw == null) return null;
    Object? data;
    try {
      data = jsonDecode(raw);
    } on FormatException {
      return null;
    }
    final record = data is List && data.isNotEmpty ? data.first : data;
    if (record is! Map || record['server'] is! String) return null;
    final url = normalizeSignalingUrl(record['server'] as String);
    if (url == null) return null;
    final key = record['key'];
    final device = record['device'];
    return (
      url: url,
      key: key is String ? key : '',
      device: device is String ? device : null,
    );
  }

  static Future<void> save({
    required String signalingUrl,
    required String apiKey,
    String? lastDeviceId,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final config = jsonEncode({
      'server': signalingUrl.trim(),
      'key': apiKey.trim(),
    });
    if (_usesIosKeychain) {
      await _secureStorage.write(key: _kServerSettings, value: config);
    } else if (!await prefs.setString(_kServerSettings, config)) {
      throw StateError('Could not save server settings');
    }
    if (lastDeviceId != null) {
      await prefs.setString(_kLastDeviceId, lastDeviceId.trim());
    }
    changes.value++;
  }

  static String? normalizeSignalingUrl(String value) {
    final uri = Uri.tryParse(value.trim());
    if (uri == null ||
        !const {'https', 'wss'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      return null;
    }
    return uri
        .replace(scheme: 'wss')
        .toString()
        .replaceFirst(RegExp(r'/+$'), '');
  }

  static bool isSecureSignalingUrl(String value) =>
      value.trim().startsWith('wss://') && normalizeSignalingUrl(value) != null;
}
