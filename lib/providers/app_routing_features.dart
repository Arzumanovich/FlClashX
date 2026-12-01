import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The optional parts of Windows app routing, each with its own switch on the
/// settings page (lib/views/app_routing_settings.dart). They live on this
/// machine, like the rules, not in a profile.
enum AppRoutingFeature {
  statusThroughVpn(2, true),
  activeNode(23, true),
  relatedProcesses(3, true),
  killSwitchExpand(4, true),
  killSwitchRestore(5, true),
  timeZone(6, false),
  language(7, false),
  leakProtection(8, true),
  ipv6(9, true),
  blockTelemetry(10, false),
  connectCheck(11, true),
  autoConnect(12, false),
  restartOnNodeChange(13, false),
  failover(14, false),
  autoSelectNode(15, false),
  explorerMenu(17, false),
  dragDrop(18, true),
  launchNotice(19, true),
  leakNotice(20, true),
  dailySummary(22, true),

  /// Measuring the nodes: the backup node and the automatic choice need it.
  nodePing(24, true),

  /// Watching the processes and connections: related processes, the
  /// launch and «outside the VPN» notices, connecting automatically.
  watchProcesses(25, true);

  const AppRoutingFeature(this.number, this.byDefault);

  /// Its number in the list it was asked for by.
  final int number;
  final bool byDefault;
}

/// The choices of the background tasks' frequency, the first the default
/// where nothing else is said.
const appRoutingCheckChoices = [0, 5, 15, 60];
const appRoutingPingChoices = [1, 5, 15, 30];
const appRoutingWatchChoices = [3, 10, 30];
const appRoutingSummaryChoices = [10, 30, 60];

int _choice(Object? value, List<int> choices, int fallback) =>
    value is int && choices.contains(value) ? value : fallback;

class AppRoutingFeatures {
  const AppRoutingFeatures({
    this.enabled = const {},
    this.checkMinutes = 15,
    this.pingMinutes = 5,
    this.watchSeconds = 10,
    this.summarySeconds = 30,
    this.serviceUrls = const [],
  });

  /// Only the switches that differ from their default are kept.
  final Map<AppRoutingFeature, bool> enabled;

  /// How often the exit check runs while the VPN is on; 0 is on connect and
  /// on a node change only.
  final int checkMinutes;

  /// How often the node of the chosen apps is measured (the backup node);
  /// the automatic choice measures every node at most every 30 minutes.
  final int pingMinutes;

  /// How often running processes and the node are looked at.
  final int watchSeconds;

  /// How often the connections are read for the daily summary.
  final int summarySeconds;

  /// What the automatic node choice measures; empty means the chosen apps'
  /// usual services (appRoutingServiceUrls).
  final List<String> serviceUrls;

  bool operator [](AppRoutingFeature feature) =>
      enabled[feature] ?? feature.byDefault;

  AppRoutingFeatures withFeature(AppRoutingFeature feature, bool value) =>
      AppRoutingFeatures(
        enabled: {
          for (final entry in enabled.entries)
            if (entry.key != feature) entry.key: entry.value,
          if (value != feature.byDefault) feature: value,
        },
        checkMinutes: checkMinutes,
        pingMinutes: pingMinutes,
        watchSeconds: watchSeconds,
        summarySeconds: summarySeconds,
        serviceUrls: serviceUrls,
      );

  AppRoutingFeatures copyWith({
    int? checkMinutes,
    int? pingMinutes,
    int? watchSeconds,
    int? summarySeconds,
    List<String>? serviceUrls,
  }) => AppRoutingFeatures(
    enabled: enabled,
    checkMinutes: checkMinutes ?? this.checkMinutes,
    pingMinutes: pingMinutes ?? this.pingMinutes,
    watchSeconds: watchSeconds ?? this.watchSeconds,
    summarySeconds: summarySeconds ?? this.summarySeconds,
    serviceUrls: serviceUrls ?? this.serviceUrls,
  );

  Map<String, Object?> toJson() => {
    'enabled': {
      for (final entry in enabled.entries) entry.key.name: entry.value,
    },
    'checkMinutes': checkMinutes,
    'pingMinutes': pingMinutes,
    'watchSeconds': watchSeconds,
    'summarySeconds': summarySeconds,
    'serviceUrls': serviceUrls,
  };

  static AppRoutingFeatures fromJson(Object? json) {
    if (json is! Map) {
      return const AppRoutingFeatures();
    }
    final enabled = json['enabled'];
    final urls = json['serviceUrls'];
    return AppRoutingFeatures(
      enabled: {
        if (enabled is Map)
          for (final feature in AppRoutingFeature.values)
            if (enabled[feature.name] case final bool value) feature: value,
      },
      checkMinutes: _choice(json['checkMinutes'], appRoutingCheckChoices, 15),
      pingMinutes: _choice(json['pingMinutes'], appRoutingPingChoices, 5),
      watchSeconds: _choice(json['watchSeconds'], appRoutingWatchChoices, 10),
      summarySeconds: _choice(
        json['summarySeconds'],
        appRoutingSummaryChoices,
        30,
      ),
      serviceUrls: [
        if (urls is List)
          for (final url in urls)
            if (url is String && url.trim().isNotEmpty) url.trim(),
      ],
    );
  }
}

const appRoutingFeaturesKey = 'app_routing_features';

class AppRoutingFeaturesNotifier extends Notifier<AppRoutingFeatures> {
  final _loaded = Completer<void>();

  Future<void> get loaded => _loaded.future;

  @override
  AppRoutingFeatures build() {
    unawaited(_load());
    return const AppRoutingFeatures();
  }

  Future<void> _load() async {
    try {
      final saved = await preferences.getJsonValue(appRoutingFeaturesKey);
      if (saved != null) {
        state = AppRoutingFeatures.fromJson(saved);
      }
    } finally {
      if (!_loaded.isCompleted) {
        _loaded.complete();
      }
    }
  }

  void update(AppRoutingFeatures Function(AppRoutingFeatures) change) {
    state = change(state);
    unawaited(preferences.saveJsonValue(appRoutingFeaturesKey, state.toJson()));
  }

  void set(AppRoutingFeature feature, bool value) =>
      update((state) => state.withFeature(feature, value));
}

final appRoutingFeaturesProvider =
    NotifierProvider<AppRoutingFeaturesNotifier, AppRoutingFeatures>(
      AppRoutingFeaturesNotifier.new,
    );

/// What app routing learned while it runs; the Core's rules depend on part
/// of it (the node's IPv6).
class AppRoutingRuntime {
  const AppRoutingRuntime({
    this.ipv6Unsupported = false,
    this.node,
    this.group,
    this.lastCheck,
  });

  /// The chosen apps' node answered no IPv6 address.
  final bool ipv6Unsupported;

  /// The node the chosen apps go out through, and the group that picks it.
  final String? node;
  final String? group;

  final AppRoutingCheck? lastCheck;

  AppRoutingRuntime copyWith({
    bool? ipv6Unsupported,
    String? node,
    String? group,
    AppRoutingCheck? lastCheck,
  }) => AppRoutingRuntime(
    ipv6Unsupported: ipv6Unsupported ?? this.ipv6Unsupported,
    node: node ?? this.node,
    group: group ?? this.group,
    lastCheck: lastCheck ?? this.lastCheck,
  );
}

class AppRoutingRuntimeNotifier extends Notifier<AppRoutingRuntime> {
  @override
  AppRoutingRuntime build() => const AppRoutingRuntime();

  void update(AppRoutingRuntime Function(AppRoutingRuntime) change) {
    state = change(state);
  }
}

final appRoutingRuntimeProvider =
    NotifierProvider<AppRoutingRuntimeNotifier, AppRoutingRuntime>(
      AppRoutingRuntimeNotifier.new,
    );

/// The Core's part of the features, as setAppRouting takes it.
Map<String, Object> appRoutingCoreOptions(
  AppRoutingFeatures features,
  AppRoutingRuntime runtime,
) => {
  'probe-through-vpn': features[AppRoutingFeature.statusThroughVpn],
  'leak-protection': features[AppRoutingFeature.leakProtection],
  'block-ipv6': features[AppRoutingFeature.ipv6] && runtime.ipv6Unsupported,
  'block-telemetry': features[AppRoutingFeature.blockTelemetry],
  'related-processes':
      features[AppRoutingFeature.relatedProcesses] &&
      features[AppRoutingFeature.watchProcesses],
  'track-seconds': features.watchSeconds,
};

/// One exit check: what the chosen apps' traffic looked like from outside.
class AppRoutingCheck {
  const AppRoutingCheck({
    required this.time,
    required this.app,
    this.node = '',
    this.ip = '',
    this.country = '',
    this.directIp = '',
    this.stunIp = '',
    this.problems = const [],
    this.error = '',
    this.until,
    this.count = 1,
  });

  final DateTime time;

  /// The same result repeated: the last time it was seen and how many
  /// checks gave it.
  final DateTime? until;
  final int count;
  final String app;
  final String node;
  final String ip;
  final String country;
  final String directIp;
  final String stunIp;

  /// What did not match the node's country; empty when all did.
  final List<String> problems;
  final String error;

  bool get ok => error.isEmpty && problems.isEmpty && ip.isNotEmpty;

  /// Whether [other] says the same as this one, its time aside.
  bool sameAs(AppRoutingCheck other) =>
      other.app == app &&
      other.node == node &&
      other.ip == ip &&
      other.country == country &&
      other.directIp == directIp &&
      other.stunIp == stunIp &&
      other.error == error &&
      other.problems.join('\n') == problems.join('\n');

  /// This entry extended by a repeat at [at].
  AppRoutingCheck repeatedAt(DateTime at) => AppRoutingCheck(
    time: time,
    app: app,
    node: node,
    ip: ip,
    country: country,
    directIp: directIp,
    stunIp: stunIp,
    problems: problems,
    error: error,
    until: at,
    count: count + 1,
  );

  Map<String, Object?> toJson() => {
    'time': time.millisecondsSinceEpoch,
    'app': app,
    'node': node,
    'ip': ip,
    'country': country,
    'directIp': directIp,
    'stunIp': stunIp,
    'problems': problems,
    'error': error,
    if (until != null) 'until': until!.millisecondsSinceEpoch,
    if (count > 1) 'count': count,
  };

  static AppRoutingCheck? fromJson(Object? json) {
    if (json is! Map) {
      return null;
    }
    final time = json['time'];
    if (time is! int) {
      return null;
    }
    String text(String key) => json[key] is String ? json[key] as String : '';
    final problems = json['problems'];
    return AppRoutingCheck(
      time: DateTime.fromMillisecondsSinceEpoch(time),
      app: text('app'),
      node: text('node'),
      ip: text('ip'),
      country: text('country'),
      directIp: text('directIp'),
      stunIp: text('stunIp'),
      problems: [
        if (problems is List)
          for (final item in problems)
            if (item is String) item,
      ],
      error: text('error'),
      until: json['until'] is int
          ? DateTime.fromMillisecondsSinceEpoch(json['until'] as int)
          : null,
      count: json['count'] is int ? json['count'] as int : 1,
    );
  }
}

/// The Core options as one comparable string, for listeners.
final appRoutingCoreOptionsProvider = Provider<String>((ref) {
  final options = appRoutingCoreOptions(
    ref.watch(appRoutingFeaturesProvider),
    ref.watch(appRoutingRuntimeProvider),
  );
  return (options.entries.map((e) => '${e.key}=${e.value}').toList()..sort())
      .join(',');
});

/// Runs the exit check now; set by the manager that owns the checks
/// (lib/manager/app_routing_manager.dart).
Future<void> Function()? appRoutingCheckRunner;
