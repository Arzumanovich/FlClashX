import 'dart:async';
import 'dart:convert';

import 'package:fl_clash/common/common.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Where the chosen apps go directly although they are routed through the
/// VPN: for all of them, and for each one (by its lower-case path). Entries
/// are what a person types; the Core reads them (core/app_routing.go):
/// `.ru`, `vk.com`, `keyword:sber`, `geosite:…`, `geoip:RU`, `10.0.0.0/8`.
class AppRoutingRules {
  const AppRoutingRules({this.shared = const [], this.perApp = const {}});

  final List<String> shared;
  final Map<String, List<String>> perApp;

  List<String> of(String path) => perApp[path.toLowerCase()] ?? const [];

  AppRoutingRules withShared(List<String> values) =>
      AppRoutingRules(shared: values, perApp: perApp);

  AppRoutingRules withApp(String path, List<String> values) =>
      AppRoutingRules(
        shared: shared,
        perApp: {
          for (final entry in perApp.entries)
            if (entry.key != path.toLowerCase()) entry.key: entry.value,
          if (values.isNotEmpty) path.toLowerCase(): values,
        },
      );

  Map<String, Object?> toJson() => {'shared': shared, 'perApp': perApp};

  static AppRoutingRules fromJson(Map<String, Object?> json) {
    List<String> strings(Object? value) => [
      if (value is List)
        for (final item in value)
          if (item is String && item.trim().isNotEmpty) item.trim(),
    ];
    final perApp = json['perApp'];
    return AppRoutingRules(
      shared: strings(json['shared']),
      perApp: {
        if (perApp is Map)
          for (final entry in perApp.entries)
            if (strings(entry.value) case final values when values.isNotEmpty)
              '${entry.key}'.toLowerCase(): values,
      },
    );
  }

  /// Equal rules give equal signatures; the listener that applies the
  /// profile again compares these.
  String get signature => json.encode(toJson());
}

/// Ready-made exceptions a person adds with one tap.
const appRoutingPresets = <({String ru, String en, List<String> values})>[
  (
    ru: 'Российские сайты',
    en: 'Russian sites',
    values: ['.ru', '.рф', '.su'],
  ),
  (ru: 'Российские IP-адреса', en: 'Russian IP addresses', values: ['geoip:RU']),
  (
    ru: 'Локальная сеть',
    en: 'Local network',
    values: ['10.0.0.0/8', '172.16.0.0/12', '192.168.0.0/16'],
  ),
];

class AppRoutingRulesNotifier extends Notifier<AppRoutingRules> {
  final _loaded = Completer<void>();

  /// Done once the saved rules are read: setup waits for it, so the first
  /// config of a session already carries them.
  Future<void> get loaded => _loaded.future;

  @override
  AppRoutingRules build() {
    unawaited(_load());
    return const AppRoutingRules();
  }

  Future<void> _load() async {
    try {
      final saved = await preferences.getAppRoutingRules();
      if (saved != null) {
        state = AppRoutingRules.fromJson(saved);
      }
    } finally {
      if (!_loaded.isCompleted) {
        _loaded.complete();
      }
    }
  }

  void update(AppRoutingRules Function(AppRoutingRules) change) {
    state = change(state);
    unawaited(preferences.saveAppRoutingRules(state.toJson()));
  }
}

final appRoutingRulesProvider =
    NotifierProvider<AppRoutingRulesNotifier, AppRoutingRules>(
      AppRoutingRulesNotifier.new,
    );
