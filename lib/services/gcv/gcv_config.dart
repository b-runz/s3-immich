import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/store.service.dart';

class GcvConfig {
  final String apiKey;

  const GcvConfig({required this.apiKey});

  Map<String, dynamic> toJson() => {'apiKey': apiKey};

  factory GcvConfig.fromJson(Map<String, dynamic> json) =>
      GcvConfig(apiKey: json['apiKey'] as String);

  @override
  bool operator ==(Object other) => other is GcvConfig && other.apiKey == apiKey;

  @override
  int get hashCode => apiKey.hashCode;

  static const _storageKey = 'gcv_config_v1';

  // Same rationale as S3Config: encryptedSharedPreferences avoids per-entry
  // Keystore keys some Android OEMs silently invalidate after long
  // inactivity or a lock-screen change.
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock_this_device),
  );

  static Future<GcvConfig?> load() async {
    // 1. Primary: durable secure storage.
    try {
      final raw = await _storage.read(key: _storageKey);
      if (raw != null) {
        return GcvConfig.fromJson(jsonDecode(raw) as Map<String, dynamic>);
      }
    } catch (_) {}

    // 2. Secondary: Drift DB copy (survives Keystore wipes; written on every save()).
    try {
      final json = StoreService.I.tryGet(StoreKey.gcvApiKeyJson);
      if (json != null) {
        final config = GcvConfig.fromJson(jsonDecode(json) as Map<String, dynamic>);
        try { await _storage.write(key: _storageKey, value: json); } catch (_) {}
        return config;
      }
    } catch (_) {}

    return null;
  }

  Future<void> save() async {
    final json = jsonEncode(toJson());
    try {
      await _storage.write(key: _storageKey, value: json);
    } catch (_) {}
    try {
      await StoreService.I.put(StoreKey.gcvApiKeyJson, json);
    } catch (_) {}
  }

  static Future<void> clear() async {
    try { await _storage.delete(key: _storageKey); } catch (_) {}
    try { await StoreService.I.delete(StoreKey.gcvApiKeyJson); } catch (_) {}
  }
}
