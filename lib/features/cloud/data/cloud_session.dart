import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

class CloudSession {
  static const _tokenKey = 'cloud_token';
  static const _uuidKey = 'cloud_machine_uuid';
  static const _baseKey = 'cloud_api_base';
  static const _configKey = 'cloud_remote_config';
  static const _usernameKey = 'cloud_username';

  String? token;
  String? machineUuid;
  String? apiBaseUrl;
  String? username;
  Map<String, dynamic> remoteConfig = <String, dynamic>{};

  bool get isJoined => token != null && token!.isNotEmpty;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    token = prefs.getString(_tokenKey);
    machineUuid = prefs.getString(_uuidKey);
    apiBaseUrl = prefs.getString(_baseKey);
    username = prefs.getString(_usernameKey);
    final raw = prefs.getString(_configKey);
    if (raw != null && raw.isNotEmpty) {
      remoteConfig = jsonDecode(raw) as Map<String, dynamic>;
    }
  }

  Future<void> saveJoin({
    required String token,
    required String machineUuid,
    required String apiBaseUrl,
    required String username,
    Map<String, dynamic>? config,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    this.token = token;
    this.machineUuid = machineUuid;
    this.apiBaseUrl = apiBaseUrl;
    this.username = username;
    if (config != null) {
      remoteConfig = config;
    }
    await prefs.setString(_tokenKey, token);
    await prefs.setString(_uuidKey, machineUuid);
    await prefs.setString(_baseKey, apiBaseUrl);
    await prefs.setString(_usernameKey, username);
    await prefs.setString(_configKey, jsonEncode(remoteConfig));
  }

  Future<void> saveRemoteConfig(Map<String, dynamic> config) async {
    final prefs = await SharedPreferences.getInstance();
    remoteConfig = config;
    await prefs.setString(_configKey, jsonEncode(remoteConfig));
  }

  Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_tokenKey);
    await prefs.remove(_uuidKey);
    await prefs.remove(_baseKey);
    await prefs.remove(_configKey);
    await prefs.remove(_usernameKey);
    token = null;
    machineUuid = null;
    apiBaseUrl = null;
    username = null;
    remoteConfig = <String, dynamic>{};
  }
}
