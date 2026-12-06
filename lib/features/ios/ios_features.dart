import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:app_links/app_links.dart';
import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/views/dashboard/widgets/current_outbound.dart'
    show serverFlagCode;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

/// The iPhone's own features (ios/Shared/FlClashFeatures.swift): every one has
/// its switch on the iOS settings page. The set lives in the App Group, where
/// the packet tunnel and the widgets read it; Flutter reads it from there at
/// start and writes the whole set back on each change.
@immutable
class IosFeatures {
  const IosFeatures({
    this.showVpnStatus = true,
    this.killSwitch = false,
    this.leakProtection = false,
    this.ipv6Auto = false,
    this.blockTrackers = false,
    this.connectCheck = false,
    this.failover = false,
    this.autoSelect = false,
    this.notifyDrop = false,
    this.pingCheck = true,
    this.exitCheck = false,
    this.dailySummary = false,
    this.liveActivity = false,
    this.liveActivityPing = true,
    this.faceIdOnOpen = false,
    this.faceIdOnChange = false,
    this.hideSecrets = false,
    this.noLogs = false,
    this.verboseLog = true,
    this.primaryGroup = '',
  });

  final bool showVpnStatus;
  final bool killSwitch;
  final bool leakProtection;
  final bool ipv6Auto;
  final bool blockTrackers;
  final bool connectCheck;
  final bool failover;
  final bool autoSelect;
  final bool notifyDrop;
  final bool pingCheck;
  final bool exitCheck;
  final bool dailySummary;
  final bool liveActivity;
  final bool liveActivityPing;
  final bool faceIdOnOpen;
  final bool faceIdOnChange;
  final bool hideSecrets;
  final bool noLogs;

  /// The test builds' detailed log, shared from the iOS page.
  final bool verboseLog;
  final String primaryGroup;

  factory IosFeatures.fromJson(Map<String, Object?> json) {
    const defaults = IosFeatures();
    bool flag(String key, bool fallback) {
      final value = json[key];
      return value is bool ? value : fallback;
    }

    return IosFeatures(
      showVpnStatus: flag('showVpnStatus', defaults.showVpnStatus),
      killSwitch: flag('killSwitch', defaults.killSwitch),
      leakProtection: flag('leakProtection', defaults.leakProtection),
      ipv6Auto: flag('ipv6Auto', defaults.ipv6Auto),
      blockTrackers: flag('blockTrackers', defaults.blockTrackers),
      connectCheck: flag('connectCheck', defaults.connectCheck),
      failover: flag('failover', defaults.failover),
      autoSelect: flag('autoSelect', defaults.autoSelect),
      notifyDrop: flag('notifyDrop', defaults.notifyDrop),
      pingCheck: flag('pingCheck', defaults.pingCheck),
      exitCheck: flag('exitCheck', defaults.exitCheck),
      dailySummary: flag('dailySummary', defaults.dailySummary),
      liveActivity: flag('liveActivity', defaults.liveActivity),
      liveActivityPing: flag('liveActivityPing', defaults.liveActivityPing),
      faceIdOnOpen: flag('faceIdOnOpen', defaults.faceIdOnOpen),
      faceIdOnChange: flag('faceIdOnChange', defaults.faceIdOnChange),
      hideSecrets: flag('hideSecrets', defaults.hideSecrets),
      noLogs: flag('noLogs', defaults.noLogs),
      verboseLog: flag('verboseLog', defaults.verboseLog),
      primaryGroup: json['primaryGroup'] is String
          ? json['primaryGroup'] as String
          : defaults.primaryGroup,
    );
  }

  Map<String, Object?> toJson() => {
    'showVpnStatus': showVpnStatus,
    'killSwitch': killSwitch,
    'leakProtection': leakProtection,
    'ipv6Auto': ipv6Auto,
    'blockTrackers': blockTrackers,
    'connectCheck': connectCheck,
    'failover': failover,
    'autoSelect': autoSelect,
    'notifyDrop': notifyDrop,
    'pingCheck': pingCheck,
    'exitCheck': exitCheck,
    'dailySummary': dailySummary,
    'liveActivity': liveActivity,
    'liveActivityPing': liveActivityPing,
    'faceIdOnOpen': faceIdOnOpen,
    'faceIdOnChange': faceIdOnChange,
    'hideSecrets': hideSecrets,
    'noLogs': noLogs,
    'verboseLog': verboseLog,
    'primaryGroup': primaryGroup,
  };

  /// Each switch by its JSON key, for the settings page.
  bool operator [](String key) => toJson()[key] == true;

  IosFeatures copyWithKey(String key, Object value) =>
      IosFeatures.fromJson({...toJson(), key: value});

  /// The switches the tunnel reads only when it starts.
  static const reconnectKeys = {
    'killSwitch',
    'leakProtection',
    'blockTrackers',
  };

  @override
  bool operator ==(Object other) =>
      other is IosFeatures &&
      jsonEncode(other.toJson()) == jsonEncode(toJson());

  @override
  int get hashCode => jsonEncode(toJson()).hashCode;
}

/// The calls ios/Runner/CorePlugin.swift answers on the service channel.
abstract final class IosNative {
  static const _channel = MethodChannel('$packageName/service');

  static Future<IosFeatures> load() async {
    final text = await _channel.invokeMethod<String>('getIosFeatures');
    if (text == null || text.isEmpty) {
      return const IosFeatures();
    }
    return IosFeatures.fromJson(
      (jsonDecode(text) as Map).cast<String, Object?>(),
    );
  }

  static Future<void> save(IosFeatures features) =>
      _channel.invokeMethod('setIosFeatures', jsonEncode(features.toJson()));

  /// Face ID, or the passcode where Face ID is off.
  static Future<bool> authenticate(String reason) async {
    try {
      return await _channel.invokeMethod<bool>('authenticate', reason) ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<Map<String, Object?>> status() async =>
      _decodeMap(await _channel.invokeMethod<String>('getIosStatus'));

  static Future<List<Map<String, Object?>>> exitHistory() async =>
      _decodeList(await _channel.invokeMethod<String>('getExitHistory'));

  static Future<List<Map<String, Object?>>> dailySummary() async =>
      _decodeList(await _channel.invokeMethod<String>('getDailySummary'));

  static Future<void> clearHistory() =>
      _channel.invokeMethod('clearIosHistory');

  /// A line for the detailed log; the native side drops it when that is off.
  static void log(String line) {
    unawaited(_channel.invokeMethod('iosLog', line).catchError((_) => null));
  }

  /// Zips the logs and opens the share sheet.
  static Future<bool> shareLogs() async =>
      await _channel.invokeMethod<bool>('shareIosLogs') ?? false;

  /// The share sheet for a file: "Save to Files", AirDrop, messengers.
  static Future<bool> shareFile(String path) async =>
      await _channel.invokeMethod<bool>('shareFile', path) ?? false;

  /// True once on a new build's first launch: the native side deleted the
  /// previous build's core files, so the next setup must be a full one.
  static Future<bool> takeFreshBuild() async {
    try {
      return await _channel.invokeMethod<bool>('takeFreshBuild') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Deletes the tunnel core's cache, config and rule sets. False while the
  /// VPN is on.
  static Future<bool> resetCoreCache() async =>
      await _channel.invokeMethod<bool>('resetCoreCache') ?? false;

  /// Live Activities need the widget extension in the build.
  static Future<bool> supportsLiveActivities() async {
    try {
      final map = _decodeMap(
        await _channel.invokeMethod<String>('getIosCapabilities'),
      );
      return map['liveActivities'] == true;
    } catch (_) {
      return false;
    }
  }

  static Map<String, Object?> _decodeMap(String? text) {
    if (text == null || text.isEmpty) {
      return const {};
    }
    final value = jsonDecode(text);
    return value is Map ? value.cast<String, Object?>() : const {};
  }

  static List<Map<String, Object?>> _decodeList(String? text) {
    if (text == null || text.isEmpty) {
      return const [];
    }
    final value = jsonDecode(text);
    return value is List
        ? [
            for (final item in value)
              if (item is Map) item.cast<String, Object?>(),
          ]
        : const [];
  }
}

/// The last set read or written, for code without a WidgetRef.
IosFeatures _current = const IosFeatures();

bool get iosSecretsHidden => Platform.isIOS && _current.hideSecrets;

/// Face ID before showing or copying a subscription link or key, when that
/// switch is on; true otherwise.
Future<bool> iosAuthorizeSecret() async {
  if (!iosSecretsHidden) {
    return true;
  }
  return IosNative.authenticate(
    _ru ? 'Показать ссылку подписки' : 'Show the subscription link',
  );
}

/// Face ID before a node or profile change, when that switch is on.
Future<bool> iosAuthorizeChange() async {
  if (!Platform.isIOS || !_current.faceIdOnChange) {
    return true;
  }
  return IosNative.authenticate(
    _ru ? 'Сменить ноду или профиль' : 'Change the node or profile',
  );
}

bool get _ru => Platform.localeName.startsWith('ru');

String iosText(BuildContext context, String ru, String en) =>
    Localizations.localeOf(context).languageCode == 'ru' ? ru : en;

class IosFeaturesNotifier extends Notifier<IosFeatures> {
  bool _loaded = false;

  @override
  IosFeatures build() {
    if (Platform.isIOS) {
      unawaited(_load());
    }
    return _current;
  }

  bool get loaded => _loaded;

  Future<void> _load() async {
    try {
      final loaded = await IosNative.load();
      _current = loaded;
      _loaded = true;
      state = loaded;
    } catch (e) {
      commonPrint.log('iOS features: ${e.toString()}');
    }
  }

  /// Writes a change through to the App Group and the running tunnel.
  Future<void> set(String key, Object value) async {
    final next = state.copyWithKey(key, value);
    if (next == state) {
      return;
    }
    _current = next;
    state = next;
    IosNative.log('switch $key → $value');
    await IosNative.save(next);
    if (key == 'noLogs' && value == true) {
      // The tunnel log and the app's log view hold the same lines.
      ref.read(logsProvider.notifier).value = FixedList(maxLogsLength);
    }
    if (IosFeatures.reconnectKeys.contains(key)) {
      await ref.read(setupActionProvider.notifier).restartVpn();
    }
  }

  /// The dashboard's server group, which failover and auto-select work on.
  Future<void> syncPrimaryGroup(String group) async {
    if (!_loaded || group == state.primaryGroup) {
      return;
    }
    final next = state.copyWithKey('primaryGroup', group);
    _current = next;
    state = next;
    await IosNative.save(next);
  }
}

/// Whether this build carries Live Activities (the widget extension).
final iosLiveActivitiesProvider = FutureProvider<bool>(
  (ref) => IosNative.supportsLiveActivities(),
);

final iosFeaturesProvider = NotifierProvider<IosFeaturesNotifier, IosFeatures>(
  IosFeaturesNotifier.new,
);

/// The app-side work of the iOS features: the Face ID lock, the check after
/// connecting, the Control Center's link to the node list, and keeping the
/// tunnel told which group is the main one.
class IosFeaturesManager extends ConsumerStatefulWidget {
  const IosFeaturesManager({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<IosFeaturesManager> createState() => _IosFeaturesManagerState();
}

class _IosFeaturesManagerState extends ConsumerState<IosFeaturesManager>
    with WidgetsBindingObserver {
  bool _locked = false;
  bool _authenticating = false;
  bool _lockChecked = false;
  bool _wentBackground = false;
  StreamSubscription<Uri>? _links;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ref.listenManual(iosFeaturesProvider, (previous, next) {
      if (!_lockChecked && ref.read(iosFeaturesProvider.notifier).loaded) {
        _lockChecked = true;
        if (next.faceIdOnOpen) {
          _lock();
        }
      }
    }, fireImmediately: true);
    ref.listenManual(isStartProvider, (previous, next) {
      if (previous == false && next) {
        unawaited(_checkAfterConnect());
      }
    });
    ref.listenManual(
      currentGroupsStateProvider.select(
        (state) => state.value.panelServerGroup(null)?.name,
      ),
      (_, next) {
        final header = ref.read(
          currentProfileProvider.select((state) => state?.headers.serverGroup),
        );
        final group = ref
            .read(currentGroupsStateProvider)
            .value
            .panelServerGroup(header)
            ?.name;
        if (group != null) {
          unawaited(
            ref.read(iosFeaturesProvider.notifier).syncPrimaryGroup(group),
          );
        }
      },
      fireImmediately: true,
    );
    _links = AppLinks().uriLinkStream.listen((uri) {
      if (uri.host == 'proxies') {
        ref.read(currentPageLabelProvider.notifier).value = PageLabel.proxies;
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_links?.cancel());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The Face ID sheet itself makes the app inactive, never paused.
    if (state == AppLifecycleState.paused) {
      _wentBackground = true;
    } else if (state == AppLifecycleState.resumed && _wentBackground) {
      _wentBackground = false;
      if (ref.read(iosFeaturesProvider).faceIdOnOpen) {
        _lock();
      }
    }
  }

  void _lock() {
    setState(() => _locked = true);
    unawaited(_unlock());
  }

  Future<void> _unlock() async {
    if (_authenticating) {
      return;
    }
    _authenticating = true;
    final ok = await IosNative.authenticate(
      _ru ? 'Открыть FlClashX' : 'Open FlClashX',
    );
    _authenticating = false;
    if (ok && mounted) {
      setState(() => _locked = false);
    }
  }

  /// Exit IP and country through the tunnel, the resolver that answered for
  /// a fresh name, and the node's flag, compared; a notice says what differs.
  Future<void> _checkAfterConnect() async {
    if (!ref.read(iosFeaturesProvider).connectCheck) {
      return;
    }
    await Future<void>.delayed(const Duration(seconds: 3));
    var result = await IosConnectCheck.run(nodeCountry: _nodeCountryCode());
    // Right after the start the tunnel may still be loading its rule sets:
    // one more try before a failure is shown.
    if (result.error != null && mounted && ref.read(isStartProvider)) {
      await Future<void>.delayed(const Duration(seconds: 5));
      result = await IosConnectCheck.run(nodeCountry: _nodeCountryCode());
    }
    if (!mounted || !ref.read(isStartProvider)) {
      return;
    }
    dialogs.showNotifier(
      result.message(_ru),
      level: result.ok ? MessageLevel.success : MessageLevel.warning,
    );
  }

  String? _nodeCountryCode() {
    final header = ref.read(
      currentProfileProvider.select((state) => state?.headers.serverGroup),
    );
    final group = ref
        .read(currentGroupsStateProvider)
        .value
        .panelServerGroup(header);
    if (group == null) {
      return null;
    }
    final selected = ref.read(selectedProxyNameProvider(group.name));
    if (selected == null || selected.isEmpty) {
      return null;
    }
    final leaf = ref.read(realSelectedProxyStateProvider(selected));
    return serverFlagCode(group, selected, leaf);
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        widget.child,
        if (_locked)
          Positioned.fill(
            child: Material(
              color: context.colorScheme.surface,
              child: SafeArea(
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      GlyphIcon(
                        AppGlyphs.lock,
                        size: 56,
                        color: context.colorScheme.primary,
                      ),
                      const SizedBox(height: 16),
                      Text(
                        iosText(
                          context,
                          'FlClashX заблокирован',
                          'FlClashX is locked',
                        ),
                        style: AppTextStyle.headline.of(context),
                      ),
                      const SizedBox(height: 16),
                      FilledButton(
                        onPressed: _unlock,
                        child: Text(
                          iosText(context, 'Разблокировать', 'Unlock'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// The check after connecting. Everything goes through the system's network,
/// which on iOS is the tunnel, so it sees what any app sees.
class IosConnectCheck {
  const IosConnectCheck._({
    required this.ip,
    required this.country,
    required this.countryCode,
    required this.dnsIp,
    required this.dnsGeo,
    required this.nodeCountry,
    required this.error,
  });

  final String ip;
  final String country;
  final String countryCode;
  final String dnsIp;
  final String dnsGeo;
  final String? nodeCountry;
  final String? error;

  bool get countryMatches =>
      nodeCountry == null ||
      countryCode.isEmpty ||
      nodeCountry!.toUpperCase() == countryCode.toUpperCase();

  /// ip-api names the resolver's country first: "Armenia - Ucom".
  bool get dnsMatches =>
      dnsGeo.isEmpty ||
      country.isEmpty ||
      dnsGeo.toLowerCase().startsWith(country.toLowerCase());

  bool get ok => error == null && countryMatches && dnsMatches;

  String message(bool ru) {
    if (error != null) {
      return ru
          ? 'Проверка после подключения не прошла: $error'
          : 'The check after connecting failed: $error';
    }
    final issues = <String>[
      if (!countryMatches)
        ru
            ? 'страна выхода $countryCode, а у ноды $nodeCountry'
            : 'exit country $countryCode, the node says $nodeCountry',
      if (!dnsMatches)
        ru
            ? 'DNS отвечает из другой страны: $dnsGeo ($dnsIp)'
            : 'DNS answers from elsewhere: $dnsGeo ($dnsIp)',
    ];
    if (issues.isEmpty) {
      return ru
          ? 'Проверка пройдена: $ip, $country, DNS там же'
          : 'Check passed: $ip, $country, DNS in the same place';
    }
    return (ru ? 'Проверка: ' : 'Check: ') + issues.join('; ');
  }

  static Future<IosConnectCheck> run({String? nodeCountry}) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final exit = await _getJson(
        client,
        Uri.parse(
          'http://ip-api.com/json/?fields=status,country,countryCode,query',
        ),
      );
      // A name nobody asked for before: whoever resolves it is the resolver
      // this device's queries end up at.
      final random = Random.secure();
      // ip-api answers only for a label of exactly 32 characters; any other
      // gets a plain "Not Found".
      final label = List.generate(
        32,
        (_) => 'abcdefghijklmnopqrstuvwxyz0123456789'[random.nextInt(36)],
      ).join();
      final dns = await _getJson(
        client,
        Uri.parse('http://$label.edns.ip-api.com/json'),
      );
      final dnsInfo = dns['dns'] is Map
          ? (dns['dns'] as Map).cast<String, Object?>()
          : const <String, Object?>{};
      return IosConnectCheck._(
        ip: '${exit['query'] ?? ''}',
        country: '${exit['country'] ?? ''}',
        countryCode: '${exit['countryCode'] ?? ''}',
        dnsIp: '${dnsInfo['ip'] ?? ''}',
        dnsGeo: '${dnsInfo['geo'] ?? ''}',
        nodeCountry: nodeCountry,
        error: null,
      );
    } catch (e) {
      return IosConnectCheck._(
        ip: '',
        country: '',
        countryCode: '',
        dnsIp: '',
        dnsGeo: '',
        nodeCountry: nodeCountry,
        error: switch (e) {
          TimeoutException() => 'timeout',
          HttpException(:final message) => message,
          SocketException(:final message, :final address) =>
            '${address?.host ?? 'ip-api.com'}: $message',
          _ => e.toString(),
        },
      );
    } finally {
      client.close(force: true);
    }
  }

  static Future<Map<String, Object?>> _getJson(
    HttpClient client,
    Uri uri,
  ) async {
    final request = await client.getUrl(uri);
    final response = await request.close().timeout(const Duration(seconds: 10));
    final body = await response
        .transform(utf8.decoder)
        .join()
        .timeout(const Duration(seconds: 10));
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('${uri.host}: HTTP ${response.statusCode}');
    }
    final Object? value;
    try {
      value = jsonDecode(body);
    } on FormatException {
      throw HttpException('${uri.host}: not a JSON answer');
    }
    return value is Map ? value.cast<String, Object?>() : const {};
  }
}
