import 'dart:async';
import 'dart:convert';

import 'package:fl_clash/common/common.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Where the chosen apps go directly although they are routed through the
/// VPN: for all of them, and for each one (by its lower-case path). Entries
/// are what a person types; the Core reads them (core/app_routing.go):
/// `.ru`, `vk.com`, `keyword:sber`, `geosite:…`, `geoip:RU`, `10.0.0.0/8`.
class AppRoutingRules {
  const AppRoutingRules({
    this.shared = const [],
    this.perApp = const {},
    this.folders = const [],
    this.publishers = const [],
    this.killSwitch = false,
    this.killSwitchApplied = const [],
  });

  final List<String> shared;
  final Map<String, List<String>> perApp;

  /// Every program under these folders goes through the VPN.
  final List<String> folders;

  /// Every program whose publisher contains one of these does.
  final List<String> publishers;

  /// Whether the chosen apps are blocked outside the VPN, and the executables
  /// the firewall rules were last written for.
  final bool killSwitch;
  final List<String> killSwitchApplied;

  List<String> of(String path) => perApp[path.toLowerCase()] ?? const [];

  AppRoutingRules copyWith({
    List<String>? shared,
    Map<String, List<String>>? perApp,
    List<String>? folders,
    List<String>? publishers,
    bool? killSwitch,
    List<String>? killSwitchApplied,
  }) => AppRoutingRules(
    shared: shared ?? this.shared,
    perApp: perApp ?? this.perApp,
    folders: folders ?? this.folders,
    publishers: publishers ?? this.publishers,
    killSwitch: killSwitch ?? this.killSwitch,
    killSwitchApplied: killSwitchApplied ?? this.killSwitchApplied,
  );

  AppRoutingRules withShared(List<String> values) => copyWith(shared: values);

  AppRoutingRules withApp(String path, List<String> values) => copyWith(
    perApp: {
      for (final entry in perApp.entries)
        if (entry.key != path.toLowerCase()) entry.key: entry.value,
      if (values.isNotEmpty) path.toLowerCase(): values,
    },
  );

  Map<String, Object?> toJson() => {
    'shared': shared,
    'perApp': perApp,
    'folders': folders,
    'publishers': publishers,
    'killSwitch': killSwitch,
    'killSwitchApplied': killSwitchApplied,
  };

  /// What the Core reads; the kill switch lives in the firewall instead.
  String get coreSignature => json.encode({
    'shared': shared,
    'perApp': perApp,
    'folders': folders,
    'publishers': publishers,
  });

  static AppRoutingRules fromJson(Map<String, Object?> json) {
    List<String> strings(Object? value) => [
      if (value is List)
        for (final item in value)
          if (item is String && item.trim().isNotEmpty) item.trim(),
    ];
    final perApp = json['perApp'];
    return AppRoutingRules(
      folders: strings(json['folders']),
      publishers: strings(json['publishers']),
      killSwitch: json['killSwitch'] == true,
      killSwitchApplied: strings(json['killSwitchApplied']),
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
  (ru: 'Российские сайты', en: 'Russian sites', values: ['.ru', '.рф', '.su']),
  (
    ru: 'Российские IP-адреса',
    en: 'Russian IP addresses',
    values: ['geoip:RU'],
  ),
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
