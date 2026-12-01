import 'dart:async';
import 'dart:io';

import 'package:fl_clash/common/app_routing_locale.dart';
import 'package:fl_clash/common/app_routing_tools.dart';
import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/core/core.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/app_routing_features.dart';
import 'package:fl_clash/providers/app_routing_names.dart';
import 'package:fl_clash/providers/app_routing_rules.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/views/app_routing_kill_switch.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;

/// Runs the optional parts of Windows app routing while FlClashX is open:
/// the checks, the automation and the notices. Each part has its switch in
/// AppRoutingFeatures and does nothing while it is off.
class AppRoutingManager extends ConsumerStatefulWidget {
  const AppRoutingManager({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<AppRoutingManager> createState() => _AppRoutingManagerState();
}

String _t(String ru, String en) =>
    (Intl.defaultLocale ?? Platform.localeName).startsWith('ru') ? ru : en;

const appRoutingHistoryKey = 'app_routing_history';
const appRoutingSummaryKey = 'app_routing_summary';
const appRoutingNoticesKey = 'app_routing_notices';
const _maxNotices = 300;
const _originalTimeZoneKey = 'app_routing_original_time_zone';
const _maxHistory = 300;
const _summaryDays = 7;
const _maxHostsPerApp = 300;

Future<List<AppRoutingCheck>> loadAppRoutingHistory() async {
  final raw = await preferences.getJsonValue(appRoutingHistoryKey);
  return [
    if (raw is List)
      for (final item in raw) ?AppRoutingCheck.fromJson(item),
  ];
}

/// The notices shown, oldest first: {time, title, body}.
Future<List<Map<String, Object?>>> loadAppRoutingNotices() async {
  final raw = await preferences.getJsonValue(appRoutingNoticesKey);
  return [
    if (raw is List)
      for (final item in raw)
        if (item is Map) item.cast<String, Object?>(),
  ];
}

/// Day (yyyy-MM-dd) → app → {hosts: {host: connections}, leaks: n}.
Future<Map<String, Object?>> loadAppRoutingSummary() async {
  final raw = await preferences.getJsonValue(appRoutingSummaryKey);
  return raw is Map ? raw.cast<String, Object?>() : {};
}

/// The usual services of the apps people route, for the automatic node
/// choice; any other app is measured on a neutral address.
const _knownServices = <String, List<String>>{
  'chatgpt': ['https://chatgpt.com', 'https://api.openai.com'],
  'codex': ['https://chatgpt.com', 'https://api.openai.com'],
  'claude': ['https://claude.ai', 'https://api.anthropic.com'],
  'telegram': ['https://web.telegram.org'],
  'discord': ['https://discord.com', 'https://gateway.discord.gg'],
  'spotify': ['https://open.spotify.com'],
  'chrome': ['https://www.google.com'],
  'msedge': ['https://www.bing.com'],
  'firefox': ['https://www.mozilla.org'],
};

List<String> appRoutingServiceUrls(
  List<String> apps,
  AppRoutingFeatures features,
) {
  if (features.serviceUrls.isNotEmpty) {
    return features.serviceUrls;
  }
  final urls = <String>{};
  for (final app in apps) {
    final name = p.basenameWithoutExtension(app).toLowerCase();
    for (final entry in _knownServices.entries) {
      if (name.contains(entry.key)) {
        urls.addAll(entry.value);
      }
    }
  }
  return urls.isEmpty
      ? const ['https://www.gstatic.com/generate_204']
      : urls.toList();
}

class _AppRoutingManagerState extends ConsumerState<AppRoutingManager> {
  Timer? _tick;
  Timer? _slowTick;
  var _busy = false;

  Set<String> _runningApps = {};
  var _autoStarted = false;

  /// The VPN was turned off by hand while a chosen app ran: automatic
  /// connecting waits until every chosen app has closed, or the VPN is turned
  /// on by hand again. A manual off is final.
  var _stoppedByHand = false;

  /// Set around the starts and stops this manager makes itself, so the
  /// listener can tell them from the user's.
  var _ownRunChange = false;
  DateTime? _lastSeenRunning;
  String? _lastNode;

  /// A new node seen once; it counts as a change when the next look agrees.
  String? _nodeCandidate;
  DateTime? _lastWatch;
  DateTime? _lastScan;
  DateTime? _lastSummaryScan;
  DateTime? _lastPing;
  DateTime? _lastCheck;

  /// A node change came while a check had run moments ago; it runs once the
  /// pause is over.
  var _checkPending = false;
  var _slowBusy = false;
  var _failures = 0;
  DateTime? _lastAutoSelect;
  final _seenConnections = <String>{};
  final _noticedLeaks = <String>{};
  Map<String, Object?>? _summary;
  DateTime? _lastSummarySave;
  var _summaryDirty = false;
  var _checking = false;

  AppRoutingFeatures get _features => ref.read(appRoutingFeaturesProvider);

  bool _on(AppRoutingFeature feature) => _features[feature];

  AccessControlProps get _access =>
      ref.read(vpnSettingProvider).accessControlProps;

  bool get _routing {
    final access = _access;
    final rules = ref.read(appRoutingRulesProvider);
    return access.enable &&
        (access.acceptList.isNotEmpty ||
            rules.folders.isNotEmpty ||
            rules.publishers.isNotEmpty);
  }

  bool get _running => ref.read(isStartProvider);

  /// The app the checks follow: the first chosen one.
  String? get _probeApp {
    final apps = _access.acceptList;
    if (apps.isNotEmpty) {
      return apps.first;
    }
    final rules = ref.read(appRoutingRulesProvider);
    if (rules.folders.isNotEmpty) {
      return '@folder-0';
    }
    if (rules.publishers.isNotEmpty) {
      return '@publisher-0';
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    linkManager.runViaVpnHandler = (path) => unawaited(_runViaVpn(path));
    appRoutingCheckRunner = () => runAppRoutingCheck();
    ref.listenManual(isStartProvider, (prev, next) {
      if (prev != next && prev != null && !_ownRunChange) {
        // Off by hand: no automatic start until the apps close. On by hand:
        // the next automatic stop is the user's choice to make, not ours.
        _stoppedByHand = !next;
        _autoStarted = false;
      }
      if (prev == false && next) {
        unawaited(_onConnected());
      } else if (prev == true && !next) {
        unawaited(_onDisconnected());
      }
    });
    ref.listenManual(
      appRoutingFeaturesProvider.select(
        (features) => features[AppRoutingFeature.explorerMenu],
      ),
      (prev, next) {
        if (prev != next) {
          _syncExplorerMenu(next);
        }
      },
    );
    ref.listenManual(
      appRoutingFeaturesProvider.select(
        (features) => features[AppRoutingFeature.timeZone],
      ),
      (prev, next) {
        if (prev == true && !next) {
          unawaited(_restoreTimeZone());
        }
      },
    );
    ref.listenManual(
      appRoutingFeaturesProvider.select(
        (features) => features[AppRoutingFeature.timeZone],
      ),
      (prev, next) {
        // Turned on while connected: follow the node now, not at the next
        // check.
        if (prev == false && next && _running && _routing) {
          unawaited(runAppRoutingCheck());
        }
      },
    );
    // Each task keeps its own pace (AppRoutingFeatures); the ticks only look
    // whether one is due.
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => _onTick());
    _slowTick = Timer.periodic(
      const Duration(seconds: 15),
      (_) => unawaited(_onSlowTick()),
    );
    unawaited(_startup());
  }

  @override
  void dispose() {
    _tick?.cancel();
    _slowTick?.cancel();
    linkManager.runViaVpnHandler = null;
    appRoutingCheckRunner = null;
    unawaited(_saveSummary());
    super.dispose();
  }

  Future<void> _notify(String title, String body) async {
    try {
      final notices = await loadAppRoutingNotices();
      notices.add({
        'time': DateTime.now().millisecondsSinceEpoch,
        'title': title,
        'body': body,
      });
      await preferences.saveJsonValue(
        appRoutingNoticesKey,
        notices.sublist(
          (notices.length - _maxNotices).clamp(0, notices.length),
        ),
      );
    } catch (_) {}
    try {
      await notificationPort?.show(
        title: title,
        body: body,
        channelName: _t('Приложения через VPN', 'Apps through VPN'),
      );
    } catch (_) {}
  }

  /// The readable name of a chosen app, for the notices.
  Future<String> _name(String path) async {
    if (path.isEmpty) {
      return path;
    }
    final infos = await ref.read(appProgramInfoProvider.notifier).ensure([
      path,
    ]);
    return appDisplayName(path, infos[path]);
  }

  bool _due(DateTime? last, Duration every) =>
      last == null || DateTime.now().difference(last) >= every;

  // --- Startup and the connection ---------------------------------------------

  Future<void> _startup() async {
    await ref.read(appRoutingFeaturesProvider.notifier).loaded;
    await ref.read(appRoutingRulesProvider.notifier).loaded;
    if (!mounted) {
      return;
    }
    _syncExplorerMenu(_on(AppRoutingFeature.explorerMenu));
    // A time zone left changed by a crash goes back.
    if (!_running) {
      await _restoreTimeZone();
    }
    if (_on(AppRoutingFeature.killSwitchRestore)) {
      // Give the Core time to start.
      await Future<void>.delayed(const Duration(seconds: 5));
      if (mounted) {
        await _refreshKillSwitch(prompt: true);
      }
    }
  }

  Future<void> _onConnected() async {
    _lastNode = null;
    _nodeCandidate = null;
    _failures = 0;
    // Let the config land and the TUN come up.
    await Future<void>.delayed(const Duration(seconds: 4));
    if (!mounted || !_running || !_routing) {
      return;
    }
    if (_on(AppRoutingFeature.killSwitchRestore)) {
      unawaited(_refreshKillSwitch(prompt: false));
    }
    if (_on(AppRoutingFeature.autoSelectNode) &&
        _on(AppRoutingFeature.nodePing)) {
      await _autoSelect();
    }
    if (_on(AppRoutingFeature.connectCheck) ||
        _on(AppRoutingFeature.timeZone) ||
        _on(AppRoutingFeature.ipv6)) {
      await runAppRoutingCheck(notifyProblems: true);
    }
  }

  Future<void> _onDisconnected() async {
    _lastNode = null;
    ref
        .read(appRoutingRuntimeProvider.notifier)
        .update(
          (state) => AppRoutingRuntime(
            ipv6Unsupported: state.ipv6Unsupported,
            lastCheck: state.lastCheck,
          ),
        );
    await _restoreTimeZone();
    await _saveSummary();
  }

  // --- The fast tick: running apps, the node, connections -----------------------

  Future<void> _onTick() async {
    if (_busy || !mounted) {
      return;
    }
    _busy = true;
    try {
      if (!_routing) {
        return;
      }
      final features = _features;
      final watch = features[AppRoutingFeature.watchProcesses];
      final watchEvery = Duration(seconds: features.watchSeconds);
      if (watch && _due(_lastWatch, watchEvery)) {
        _lastWatch = DateTime.now();
        if (_on(AppRoutingFeature.autoConnect) ||
            _on(AppRoutingFeature.launchNotice)) {
          await _watchRunning();
        }
        if (_running &&
            (_on(AppRoutingFeature.activeNode) ||
                _on(AppRoutingFeature.restartOnNodeChange) ||
                _on(AppRoutingFeature.failover) ||
                _on(AppRoutingFeature.timeZone))) {
          await _watchNode();
        }
      }
      final leaks =
          watch &&
          _on(AppRoutingFeature.leakNotice) &&
          _due(_lastScan, watchEvery * 2);
      final summary =
          _on(AppRoutingFeature.dailySummary) &&
          _due(_lastSummaryScan, Duration(seconds: features.summarySeconds));
      if (_running && (leaks || summary)) {
        final now = DateTime.now();
        _lastScan = now;
        if (summary) {
          _lastSummaryScan = now;
        }
        await _scanConnections();
      }
    } catch (error) {
      commonPrint.log('app routing tick: $error', logLevel: LogLevel.warning);
    } finally {
      _busy = false;
    }
  }

  Future<void> _watchRunning() async {
    final processes = await routedRunning();
    final apps = {
      for (final process in processes)
        if (process.reason == 'self' && !process.app.startsWith('@'))
          process.app,
    };
    if (_on(AppRoutingFeature.launchNotice)) {
      for (final app in apps.difference(_runningApps)) {
        final name = await _name(app);
        final node = ref.read(appRoutingRuntimeProvider).node;
        await _notify(
          name,
          _running
              ? _t(
                  'Запущено: идёт через VPN${node == null ? '' : ' ($node)'}',
                  'Started: goes through the VPN${node == null ? '' : ' ($node)'}',
                )
              : _t('Запущено, но VPN выключен', 'Started, but the VPN is off'),
        );
      }
    }
    _runningApps = apps;
    if (apps.isNotEmpty) {
      _lastSeenRunning = DateTime.now();
    } else {
      _stoppedByHand = false;
    }
    if (!_on(AppRoutingFeature.autoConnect)) {
      _autoStarted = false;
      return;
    }
    final setup = ref.read(setupActionProvider.notifier);
    if (apps.isNotEmpty &&
        !_running &&
        !_stoppedByHand &&
        !setup.isChangingRun) {
      _autoStarted = true;
      await _ownRun(
        () => setup.setRunning(true, initialize: !ref.read(initProvider)),
      );
    } else if (apps.isEmpty &&
        _autoStarted &&
        _running &&
        !setup.isChangingRun &&
        DateTime.now().difference(_lastSeenRunning ?? DateTime(0)) >
            const Duration(seconds: 15)) {
      _autoStarted = false;
      await _ownRun(() => setup.setRunning(false));
    }
  }

  Future<void> _ownRun(Future<bool> Function() change) async {
    _ownRunChange = true;
    try {
      await globalState.safeRun(change);
    } finally {
      // The provider settles right after the call; give its listener the
      // flag first.
      await Future<void>.delayed(const Duration(milliseconds: 200));
      _ownRunChange = false;
    }
  }

  Future<void> _watchNode() async {
    final app = _probeApp;
    if (app == null) {
      return;
    }
    final route = await appRouteNow(app);
    if (route == null || !mounted) {
      return;
    }
    ref
        .read(appRoutingRuntimeProvider.notifier)
        .update(
          (state) => state.copyWith(node: route.node, group: route.proxy),
        );
    final previous = _lastNode;
    if (previous == null) {
      _lastNode = route.node;
      return;
    }
    if (previous == route.node) {
      _nodeCandidate = null;
      return;
    }
    // One look may catch a group mid-switch or a test connection; the change
    // counts when the next look agrees.
    if (_nodeCandidate != route.node) {
      _nodeCandidate = route.node;
      return;
    }
    _nodeCandidate = null;
    _lastNode = route.node;
    await _onNodeChanged(previous, route.node);
  }

  Future<void> _onNodeChanged(String from, String to) async {
    _failures = 0;
    if (_on(AppRoutingFeature.restartOnNodeChange)) {
      await _restartChosenApps(to);
    }
    if (_on(AppRoutingFeature.connectCheck) ||
        _on(AppRoutingFeature.timeZone) ||
        _on(AppRoutingFeature.ipv6)) {
      if (!_due(_lastCheck, _minCheckPause)) {
        _checkPending = true;
        return;
      }
      await Future<void>.delayed(const Duration(seconds: 2));
      await runAppRoutingCheck(notifyProblems: true);
    }
  }

  /// The shortest pause between two automatic checks.
  static const _minCheckPause = Duration(minutes: 2);

  Future<void> _restartChosenApps(String node) async {
    final processes = await routedRunning();
    final paths = {
      for (final process in processes)
        if (process.reason == 'self' && process.path.isNotEmpty) process.path,
    }.toList();
    if (paths.isEmpty) {
      return;
    }
    final killed = await killPrograms(paths);
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    final country = _on(AppRoutingFeature.language)
        ? ref.read(appRoutingRuntimeProvider).lastCheck?.country
        : null;
    for (final path in killed) {
      await launchProgram(path, country: country);
    }
    if (killed.isNotEmpty) {
      final names = [for (final path in killed) await _name(path)].join(', ');
      await _notify(
        _t('Нода сменилась: $node', 'The node changed: $node'),
        _t('Перезапущено: $names', 'Restarted: $names'),
      );
    }
  }

  /// Exceptions are deliberate DIRECT routes; these fragments of their rule
  /// payloads tell them from a profile rule that sends a chosen app direct.
  Set<String> _exceptionFragments() {
    final rules = ref.read(appRoutingRulesProvider);
    return {
      for (final value in [
        ...rules.shared,
        for (final values in rules.perApp.values) ...values,
      ])
        value
            .toLowerCase()
            .replaceFirst(RegExp(r'^(geoip|geosite|keyword):'), '')
            .replaceFirst(RegExp(r'^\*?\.'), ''),
    }..removeWhere((value) => value.isEmpty);
  }

  bool _isChosenConnection(TrackerInfo info, Set<String> names) {
    final process = info.metadata.process.toLowerCase();
    return process.startsWith('@') || names.contains(process);
  }

  Future<void> _scanConnections() async {
    final connections = await coreController.getConnections();
    final names = {
      for (final app in _access.acceptList) p.basename(app).toLowerCase(),
    };
    final fragments = _exceptionFragments();
    final day = DateFormat('yyyy-MM-dd').format(DateTime.now());
    _summary ??= await loadAppRoutingSummary();
    final summary = _summary!;
    final today = (summary[day] is Map
        ? (summary[day] as Map).cast<String, Object?>()
        : <String, Object?>{});
    summary[day] = today;
    final live = <String>{};
    for (final info in connections) {
      live.add(info.id);
      if (!_isChosenConnection(info, names)) {
        continue;
      }
      // FlClashX's own exit checks carry the gate's name and no program.
      final path = info.metadata.processPath;
      if (info.metadata.process.startsWith('@') && path.isEmpty) {
        continue;
      }
      final app = path.isNotEmpty ? path : info.metadata.process;
      final host = info.metadata.host.isNotEmpty
          ? info.metadata.host
          : info.metadata.destinationIP;
      final direct = info.chains.length == 1 && info.chains.first == 'DIRECT';
      final payload = info.rulePayload.toLowerCase();
      final deliberate = fragments.any(payload.contains);
      final leak = direct && !deliberate;
      if (_seenConnections.add(info.id) &&
          _on(AppRoutingFeature.dailySummary)) {
        final entry = (today[app] is Map
            ? (today[app] as Map).cast<String, Object?>()
            : <String, Object?>{});
        today[app] = entry;
        final hosts = (entry['hosts'] is Map
            ? (entry['hosts'] as Map).cast<String, Object?>()
            : <String, Object?>{});
        entry['hosts'] = hosts;
        if (hosts.length < _maxHostsPerApp || hosts.containsKey(host)) {
          final count = hosts[host];
          hosts[host] = (count is int ? count : 0) + 1;
        }
        if (leak) {
          final leaks = entry['leaks'];
          entry['leaks'] = (leaks is int ? leaks : 0) + 1;
          final leakHosts = (entry['leakHosts'] is List
              ? (entry['leakHosts'] as List).cast<Object?>()
              : <Object?>[]);
          if (!leakHosts.contains(host) && leakHosts.length < 50) {
            leakHosts.add(host);
          }
          entry['leakHosts'] = leakHosts;
        }
        _summaryDirty = true;
      }
      if (leak &&
          _on(AppRoutingFeature.leakNotice) &&
          _noticedLeaks.add('$app|$host')) {
        final name = await _name(app);
        await _notify(
          _t('$name: мимо VPN', '$name: outside the VPN'),
          _t(
            '$host идёт напрямую по правилу ${info.rule} ${info.rulePayload}',
            '$host goes direct by the rule ${info.rule} ${info.rulePayload}',
          ),
        );
      }
    }
    // Forget connections that closed; the set would grow without end.
    _seenConnections.retainAll(live);
    if (_summaryDirty && _due(_lastSummarySave, const Duration(minutes: 1))) {
      _lastSummarySave = DateTime.now();
      await _saveSummary();
    }
  }

  Future<void> _saveSummary() async {
    final summary = _summary;
    if (summary == null || !_summaryDirty) {
      return;
    }
    _summaryDirty = false;
    final days = summary.keys.toList()..sort();
    for (final day in days.take(
      (days.length - _summaryDays).clamp(0, days.length),
    )) {
      summary.remove(day);
    }
    await preferences.saveJsonValue(appRoutingSummaryKey, summary);
  }

  // --- The slow tick: failover, node choice, the schedule -----------------------

  Future<void> _onSlowTick() async {
    if (_slowBusy || !mounted || !_running || !_routing) {
      return;
    }
    _slowBusy = true;
    try {
      final features = _features;
      final ping = features[AppRoutingFeature.nodePing];
      final pingEvery = Duration(minutes: features.pingMinutes);
      if (ping &&
          _on(AppRoutingFeature.failover) &&
          _due(_lastPing, pingEvery)) {
        _lastPing = DateTime.now();
        await _checkFailover();
      }
      final selectEvery = pingEvery < const Duration(minutes: 30)
          ? const Duration(minutes: 30)
          : pingEvery;
      if (ping &&
          _on(AppRoutingFeature.autoSelectNode) &&
          _due(_lastAutoSelect, selectEvery)) {
        await _autoSelect();
      }
      final check = _on(AppRoutingFeature.connectCheck);
      if (check &&
          features.checkMinutes > 0 &&
          _due(_lastCheck, Duration(minutes: features.checkMinutes))) {
        _checkPending = false;
        await runAppRoutingCheck(notifyProblems: true);
      } else if (_checkPending && _due(_lastCheck, _minCheckPause)) {
        _checkPending = false;
        await runAppRoutingCheck(notifyProblems: true);
      }
    } catch (error) {
      commonPrint.log('app routing: $error', logLevel: LogLevel.warning);
    } finally {
      _slowBusy = false;
    }
  }

  /// The selector group the chosen apps go through, and its other members.
  ({String group, List<String> candidates})? _choice() {
    final runtime = ref.read(appRoutingRuntimeProvider);
    final groupName = runtime.group;
    if (groupName == null || groupName.isEmpty) {
      return null;
    }
    final groups = ref.read(groupsProvider);
    Group? group;
    for (final item in groups) {
      if (item.name == groupName) {
        group = item;
      }
    }
    if (group == null || group.type != GroupType.Selector) {
      return null;
    }
    return (
      group: group.name,
      candidates: [
        for (final proxy in group.all)
          if (proxy.name != 'DIRECT' &&
              proxy.name != 'REJECT' &&
              proxy.name != 'REJECT-DROP' &&
              proxy.name != 'PASS')
            proxy.name,
      ],
    );
  }

  Future<int?> _delay(String url, String proxy) async {
    try {
      final delay = await coreController.getDelay(
        url,
        proxy,
        const Duration(seconds: 5),
      );
      final value = delay?.value;
      return value != null && value > 0 ? value : null;
    } catch (_) {
      return null;
    }
  }

  /// The members ranked by their mean delay to [urls]; unreachable ones left
  /// out.
  Future<List<(String, int)>> _rank(
    List<String> names,
    List<String> urls,
  ) async {
    final ranked = <(String, int)>[];
    for (var start = 0; start < names.length && start < 40; start += 6) {
      final batch = names.skip(start).take(6).toList();
      final results = await Future.wait([
        for (final name in batch)
          Future.wait([for (final url in urls) _delay(url, name)]).then((
            values,
          ) {
            final ok = values.whereType<int>().toList();
            return ok.length == values.length
                ? (name, ok.reduce((a, b) => a + b) ~/ ok.length)
                : null;
          }),
      ]);
      ranked.addAll(results.whereType<(String, int)>());
    }
    ranked.sort((a, b) => a.$2.compareTo(b.$2));
    return ranked;
  }

  Future<void> _checkFailover() async {
    final node = ref.read(appRoutingRuntimeProvider).node;
    if (node == null || node.isEmpty || node == 'DIRECT') {
      return;
    }
    final urls = appRoutingServiceUrls(_access.acceptList, _features);
    final delay = await _delay(urls.first, node);
    if (delay != null) {
      _failures = 0;
      return;
    }
    _failures++;
    if (_failures < 2) {
      return;
    }
    _failures = 0;
    final choice = _choice();
    if (choice == null) {
      return;
    }
    final ranked = await _rank(
      choice.candidates.where((name) => name != node).toList(),
      [urls.first],
    );
    if (ranked.isEmpty || !mounted) {
      await _notify(
        _t('Нода $node не отвечает', 'The node $node does not answer'),
        _t('Запасной ноды, которая отвечает, нет', 'No backup node answers'),
      );
      return;
    }
    final best = ranked.first.$1;
    await ref
        .read(proxiesActionProvider.notifier)
        .changeProxy(groupName: choice.group, proxyName: best);
    await _notify(
      _t('Нода $node не отвечает', 'The node $node does not answer'),
      _t('Переключено на $best', 'Switched to $best'),
    );
  }

  Future<void> _autoSelect() async {
    _lastAutoSelect = DateTime.now();
    final choice = _choice();
    if (choice == null || choice.candidates.length < 2) {
      return;
    }
    final urls = appRoutingServiceUrls(_access.acceptList, _features);
    final ranked = await _rank(choice.candidates, urls);
    if (ranked.isEmpty || !mounted) {
      return;
    }
    final node = ref.read(appRoutingRuntimeProvider).node;
    final best = ranked.first;
    int? current;
    for (final entry in ranked) {
      if (entry.$1 == node) {
        current = entry.$2;
      }
    }
    // A small gain is not worth breaking the apps' connections.
    if (best.$1 == node || (current != null && best.$2 > current * 0.8)) {
      return;
    }
    await ref
        .read(proxiesActionProvider.notifier)
        .changeProxy(groupName: choice.group, proxyName: best.$1);
  }

  // --- The check --------------------------------------------------------------

  Future<void> runAppRoutingCheck({bool notifyProblems = false}) async {
    if (_checking) {
      return;
    }
    final app = _probeApp;
    if (app == null) {
      return;
    }
    _checking = true;
    _lastCheck = DateTime.now();
    try {
      final check = await _check(app);
      if (!mounted) {
        return;
      }
      ref
          .read(appRoutingRuntimeProvider.notifier)
          .update((state) => state.copyWith(lastCheck: check));
      final history = await loadAppRoutingHistory();
      // The same result again extends the last entry: «с … по …, N раз».
      if (history.isNotEmpty && history.last.sameAs(check)) {
        history.last = history.last.repeatedAt(check.time);
      } else {
        history.add(check);
      }
      await preferences.saveJsonValue(appRoutingHistoryKey, [
        for (final item in history.skip(
          (history.length - _maxHistory).clamp(0, history.length),
        ))
          item.toJson(),
      ]);
      if (notifyProblems &&
          _on(AppRoutingFeature.connectCheck) &&
          (!check.ok)) {
        await _notify(
          _t('Проверка VPN: есть несовпадения', 'VPN check: mismatches'),
          check.error.isNotEmpty ? check.error : check.problems.join('\n'),
        );
      }
    } finally {
      _checking = false;
    }
  }

  Future<AppRoutingCheck> _check(String app) async {
    final now = DateTime.now();
    final node = ref.read(appRoutingRuntimeProvider).node ?? '';
    Map<String, Object?> exit;
    try {
      exit = await coreController.checkAppExit(app);
    } catch (error) {
      return AppRoutingCheck(time: now, app: app, node: node, error: '$error');
    }
    String field(String key) => '${exit[key] ?? ''}';
    final ip = field('ip');
    final country = field('country');
    final directIp = field('direct-ip');
    if (ip.isEmpty) {
      return AppRoutingCheck(
        time: now,
        app: app,
        node: node,
        directIp: directIp,
        error: field('error').isEmpty
            ? _t('Нет ответа через VPN', 'No answer through the VPN')
            : field('error'),
      );
    }
    final problems = <String>[];
    if (directIp.isNotEmpty && ip == directIp) {
      problems.add(
        _t(
          'IP совпадает с вашим: VPN не используется',
          'The IP is your own: the VPN is not used',
        ),
      );
    }
    final locale = nodeLocaleOf(country);
    // The time zone first follows the node, then is checked.
    String? zoneFailure;
    if (_on(AppRoutingFeature.timeZone) && locale != null) {
      zoneFailure = await _followTimeZone(locale.timeZone);
      if (zoneFailure != null) {
        problems.add(
          _t(
            'Часовой пояс не сменился на «${locale.timeZone}»: $zoneFailure',
            'The time zone did not change to "${locale.timeZone}": '
                '$zoneFailure',
          ),
        );
      }
    }
    if (_on(AppRoutingFeature.connectCheck) && zoneFailure == null) {
      final zone = await systemTimeZone();
      if (zone != null && timeZoneFits(country, zone) == false) {
        problems.add(
          _on(AppRoutingFeature.timeZone)
              ? _t(
                  'Часовой пояс «$zone» не страны ноды ($country)',
                  'The time zone "$zone" is not the node country\'s '
                      '($country)',
                )
              : _t(
                  'Часовой пояс «$zone» не страны ноды ($country); '
                      'подмена пояса выключена',
                  'The time zone "$zone" is not the node country\'s '
                      '($country); following it is off',
                ),
        );
      }
    }
    // The language is not compared with the system's: sites see the app's
    // own language, which --lang sets for the apps FlClashX starts.
    var stunIp = '';
    if (_on(AppRoutingFeature.connectCheck) ||
        _on(AppRoutingFeature.leakProtection)) {
      final stun = await stunCheck(app);
      stunIp = stun.ip;
      if (stun.error.isNotEmpty) {
        problems.add(
          _t(
            'UDP (звонки, WebRTC) не проходит через ноду: ${stun.error}',
            'UDP (calls, WebRTC) does not get through the node: ${stun.error}',
          ),
        );
      } else if (stunIp == directIp) {
        problems.add(
          _t('WebRTC видит ваш собственный IP', 'WebRTC sees your own IP'),
        );
      } else if (stunIp.isNotEmpty && stunIp != ip) {
        problems.add(
          _t(
            'WebRTC видит другой IP ($stunIp), чем сайты ($ip)',
            'WebRTC sees another IP ($stunIp) than sites ($ip)',
          ),
        );
      }
      final dns = await coreDnsMode();
      if (dns.isNotEmpty && dns != 'fake-ip') {
        problems.add(
          _t(
            'DNS в режиме $dns: имена разрешаются на этом компьютере, '
                'лучше fake-ip',
            'DNS runs $dns: names are resolved on this computer; fake-ip '
                'is better',
          ),
        );
      }
    }
    if (_on(AppRoutingFeature.ipv6) && node.isNotEmpty && node != 'DIRECT') {
      await _probeIpv6(node);
    }
    return AppRoutingCheck(
      time: now,
      app: app,
      node: node.isNotEmpty ? node : field('proxy'),
      ip: ip,
      country: country,
      directIp: directIp,
      stunIp: stunIp,
      problems: problems,
    );
  }

  Future<void> _probeIpv6(String node) async {
    bool unsupported;
    try {
      final result = await coreController.outboundIp(
        OutboundIpParams(
          proxyName: node,
          urls: const ['https://api6.ipify.org', 'https://ipv6.icanhazip.com'],
          timeout: 8000,
        ),
      );
      unsupported =
          result == null ||
          (result.error ?? '').isNotEmpty ||
          !result.body.contains(':');
    } catch (_) {
      unsupported = true;
    }
    if (!mounted) {
      return;
    }
    final runtime = ref.read(appRoutingRuntimeProvider);
    if (runtime.ipv6Unsupported != unsupported) {
      ref
          .read(appRoutingRuntimeProvider.notifier)
          .update((state) => state.copyWith(ipv6Unsupported: unsupported));
    }
  }

  // --- Time zone -----------------------------------------------------------------

  /// Sets the node's zone; answers why it did not take, or null.
  Future<String?> _followTimeZone(String zone) async {
    final current = await systemTimeZone();
    if (current == null) {
      return _t(
        'не удалось прочитать пояс (tzutil)',
        'cannot read it (tzutil)',
      );
    }
    if (current.replaceFirst('_dstoff', '').toLowerCase() ==
        zone.toLowerCase()) {
      return null;
    }
    final saved = await preferences.getJsonValue(_originalTimeZoneKey);
    if (saved is! String || saved.isEmpty) {
      await preferences.saveJsonValue(_originalTimeZoneKey, current);
    }
    final failure = await setSystemTimeZone(zone);
    if (failure == null) {
      return null;
    }
    if (await systemTimeZoneAuto()) {
      return _t(
        'в Windows включено «Автоматически устанавливать часовой пояс», '
            'оно возвращает пояс. Выключите его: Параметры → Время и язык',
        'Windows sets the time zone automatically and puts it back. Turn '
            'it off: Settings → Time & language',
      );
    }
    return failure;
  }

  Future<void> _restoreTimeZone() async {
    final saved = await preferences.getJsonValue(_originalTimeZoneKey);
    if (saved is! String || saved.isEmpty) {
      return;
    }
    if (await setSystemTimeZone(saved) == null) {
      await preferences.saveJsonValue(_originalTimeZoneKey, '');
    }
  }

  // --- Kill switch -----------------------------------------------------------------

  /// Writes the kill switch again when what it should cover changed: an
  /// update moved an app, a pattern found new programs. Without
  /// administrator rights it asks only when [prompt] (once at startup).
  Future<void> _refreshKillSwitch({required bool prompt}) async {
    final rules = ref.read(appRoutingRulesProvider);
    if (!rules.killSwitch) {
      return;
    }
    final programs = await killSwitchProgramsFor(
      apps: _access.acceptList,
      rules: rules,
      expand: _on(AppRoutingFeature.killSwitchExpand),
    );
    String key(List<String> list) =>
        (list.map((item) => item.toLowerCase()).toList()..sort()).join('\n');
    if (key(programs) == key(rules.killSwitchApplied)) {
      return;
    }
    if (!prompt && !await coreElevated()) {
      return;
    }
    if (await applyKillSwitch(programs) && mounted) {
      ref
          .read(appRoutingRulesProvider.notifier)
          .update((rules) => rules.copyWith(killSwitchApplied: programs));
    }
  }

  // --- Explorer menu and «Run through VPN» -----------------------------------------

  void _syncExplorerMenu(bool on) {
    setExplorerMenu(
      on,
      label: _t('Запустить через VPN (FlClashX)', 'Run through VPN (FlClashX)'),
    );
  }

  Future<void> _runViaVpn(String path) async {
    final exe = programOf(path);
    if (exe == null || !File(exe).existsSync()) {
      await _notify(
        'FlClashX',
        _t(
          'Ярлык не указывает на программу .exe: $path',
          'The shortcut does not point to an .exe: $path',
        ),
      );
      return;
    }
    final access = _access;
    final known = access.acceptList.any(
      (item) => item.toLowerCase() == exe.toLowerCase(),
    );
    if (!known || !access.enable) {
      ref
          .read(vpnSettingProvider.notifier)
          .update(
            (state) => state.copyWith(
              accessControlProps: state.accessControlProps.copyWith(
                mode: AccessControlMode.acceptSelected,
                enable: true,
                acceptList: [
                  ...state.accessControlProps.acceptList,
                  if (!known) exe,
                ],
              ),
            ),
          );
    }
    final setup = ref.read(setupActionProvider.notifier);
    if (!_running) {
      await globalState.safeRun(
        () => setup.setRunning(true, initialize: !ref.read(initProvider)),
      );
    }
    // The changed list applies after its debounce.
    for (
      var waited = 0;
      waited < 20 && (!_running || setup.isChangingRun);
      waited++
    ) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    if (!known || !access.enable) {
      await Future<void>.delayed(const Duration(seconds: 4));
    }
    final country = _on(AppRoutingFeature.language)
        ? ref.read(appRoutingRuntimeProvider).lastCheck?.country
        : null;
    if (await launchProgram(exe, country: country)) {
      await _notify(
        await _name(exe),
        _t('Запущено через VPN', 'Started through the VPN'),
      );
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
