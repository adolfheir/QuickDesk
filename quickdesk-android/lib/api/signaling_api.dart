/// signaling_api.dart - 信令服务器 REST 客户端（主控端所需的最小集合）
///
/// 对照 SignalingServer/docs/user-api-docs.md 与 WebClient 的调用方式：
///   POST /v1/devices/:device_id/access-code:verify → signal_token
///   GET  /v1/ice-config                            → STUN/TURN 列表
library;

import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'signaling_http.dart';

export 'signaling_http.dart' show IceServerEntry, SignalingApiException;

class PrivateDevice {
  final String id;
  final String name;
  final String os;
  final bool online;
  final String? thumbnailUpdatedAt;

  PrivateDevice.fromJson(Map<String, dynamic> json)
      : id = json['device_id'] as String,
        name = (json['display_name'] as String? ?? '').trim(),
        os = (json['os'] as String? ?? '').trim(),
        online = json['online'] == true,
        thumbnailUpdatedAt = json['thumbnail_updated_at'] as String?;
}

class PrivateSession {
  final String signalToken;
  final String accessCode;

  PrivateSession({required this.signalToken, required this.accessCode});
}

class SignalingApi extends SignalingHttpBase {
  SignalingApi(super.signalingWsUrl, {super.apiKey});

  /// 校验访问码并换取一次性 signal_token
  Future<String> verifyAccessCode(String deviceId, String accessCode) async {
    final json = await requestJson(
      'POST',
      '/v1/devices/$deviceId/access-code:verify',
      body: {'code': accessCode},
    );
    final token = json['signal_token'] as String?;
    if (token == null || token.isEmpty) {
      throw SignalingApiException(200, 'NO_TOKEN', 'missing signal_token');
    }
    return token;
  }

  /// 获取 ICE 配置（STUN/TURN），失败返回空列表
  Future<List<IceServerEntry>> getIceServers() => fetchIceServers(
        followRedirects: false,
      );

  Future<List<PrivateDevice>> getPrivateDevices() async {
    final json = await requestJson(
      'GET',
      '/v1/private/devices',
      followRedirects: false,
    );
    final devices = json['devices'] as List<dynamic>;
    return devices
        .cast<Map<String, dynamic>>()
        .map(PrivateDevice.fromJson)
        .toList();
  }

  Future<PrivateSession> openPrivateSession(String deviceId) async {
    final json = await requestJson(
      'POST',
      '${_privateDevicePath(deviceId)}/connect',
      followRedirects: false,
    );
    final token = json['signal_token'] as String?;
    final code = json['access_code'] as String?;
    if (token == null || token.isEmpty || code == null || code.isEmpty) {
      throw SignalingApiException(
          200, 'NO_TOKEN', 'missing session credentials');
    }
    return PrivateSession(signalToken: token, accessCode: code);
  }

  Future<Uint8List?> getPrivateThumbnail(String deviceId) async {
    final client = http.Client();
    try {
      return await _fetchThumbnail(client, deviceId).timeout(
        const Duration(seconds: 6),
      );
    } finally {
      client.close();
    }
  }

  Future<Uint8List?> _fetchThumbnail(
      http.Client client, String deviceId) async {
    const maximumBytes = 128 * 1024;
    final uri = Uri.parse('$httpBase${_privateDevicePath(deviceId)}/thumbnail');
    final request = http.Request('GET', uri)
      ..followRedirects = false
      ..headers.addAll(headers());
    final response = await client.send(request);
    final type = response.headers['content-type']?.split(';').first.trim();
    if (response.statusCode != 200 ||
        type != 'image/jpeg' ||
        (response.contentLength ?? 0) > maximumBytes) {
      return null;
    }
    final chunks = BytesBuilder(copy: false);
    await for (final chunk in response.stream) {
      if (chunks.length + chunk.length > maximumBytes) return null;
      chunks.add(chunk);
    }
    return chunks.takeBytes();
  }

  String _privateDevicePath(String deviceId) =>
      '/v1/private/devices/${Uri.encodeComponent(deviceId)}';
}
