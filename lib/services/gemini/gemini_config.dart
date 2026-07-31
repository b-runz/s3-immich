import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/store.service.dart';

/// Separate from GcvConfig: Google Cloud enforces that a Cloud Vision API
/// key's API restrictions can't be combined with Generative Language API's,
/// so semantic search needs its own key even though it's the "same Google
/// account" conceptually.
class GeminiConfig {
  final String apiKey;

  const GeminiConfig({required this.apiKey});

  Map<String, dynamic> toJson() => {'apiKey': apiKey};

  factory GeminiConfig.fromJson(Map<String, dynamic> json) =>
      GeminiConfig(apiKey: json['apiKey'] as String);

  @override
  bool operator ==(Object other) => other is GeminiConfig && other.apiKey == apiKey;

  @override
  int get hashCode => apiKey.hashCode;

  static const _storageKey = 'gemini_config_v1';

  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock_this_device),
  );

  static Future<GeminiConfig?> load() async {
    // 1. Primary: durable secure storage.
    try {
      final raw = await _storage.read(key: _storageKey);
      if (raw != null) {
        return GeminiConfig.fromJson(jsonDecode(raw) as Map<String, dynamic>);
      }
    } catch (_) {}

    // 2. Secondary: Drift DB copy (survives Keystore wipes; written on every save()).
    try {
      final json = StoreService.I.tryGet(StoreKey.geminiApiKeyJson);
      if (json != null) {
        final config = GeminiConfig.fromJson(jsonDecode(json) as Map<String, dynamic>);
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
      await StoreService.I.put(StoreKey.geminiApiKeyJson, json);
    } catch (_) {}
  }

  static Future<void> clear() async {
    try { await _storage.delete(key: _storageKey); } catch (_) {}
    try { await StoreService.I.delete(StoreKey.geminiApiKeyJson); } catch (_) {}
  }
}
