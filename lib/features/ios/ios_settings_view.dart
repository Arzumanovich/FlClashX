import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/features/ios/ios_features.dart';
import 'package:fl_clash/providers/action.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

/// The iOS settings page: a switch for every iPhone feature.
class IosSettingsView extends ConsumerWidget {
  const IosSettingsView({super.key});

  static String title(BuildContext context) =>
      iosText(context, 'Функции iPhone', 'iPhone features');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    String t(String ru, String en) => iosText(context, ru, en);
    final features = ref.watch(iosFeaturesProvider);
    final notifier = ref.read(iosFeaturesProvider.notifier);

    Widget toggle(
      String key,
      String title,
      String subtitle, {
      String? blockedBy,
    }) {
      return ListItem.toggle(
        title: Text(title),
        subtitle: Text(blockedBy ?? subtitle),
        value: features[key],
        onChanged: (value) => unawaited(notifier.set(key, value)),
      );
    }

    final noPing = features.pingCheck
        ? null
        : t(
            'Не работает: выключена «Проверка пинга»',
            'Off: "Ping check" is off',
          );
    final noLiveActivities = ref.watch(iosLiveActivitiesProvider).value == false
        ? t(
            'Недоступно в этой сборке: нужен профиль для виджетов',
            'Not in this build: the widgets need their own profile',
          )
        : null;
    final noLogs = features.noLogs
        ? t(
            'Не сохраняется: включён режим «Без логов»',
            'Not kept: "No logs" is on',
          )
        : null;

    return CommonScaffold(
      title: title(context),
      body: AppBarClearance(
        child: ListView(
          padding: EdgeInsets.only(
            left: 16,
            right: 16,
            top: context.contentTopPadding,
            bottom: 32 + context.bottomInset,
          ),
          children: [
            const _StatusSection(),
            generateSection(
              title: t('Статус', 'Status'),
              items: [
                toggle(
                  'showVpnStatus',
                  t('IP и нода через VPN', 'IP and node through the VPN'),
                  t(
                    'Адрес выхода и активная нода в виджете и Dynamic Island',
                    'The exit address and active node in the widget and '
                        'the Dynamic Island',
                  ),
                ),
              ],
            ),
            generateSection(
              title: t('Защита', 'Protection'),
              footer: t(
                'Эти пункты применяются переподключением VPN.',
                'These apply by reconnecting the VPN.',
              ),
              items: [
                toggle(
                  'killSwitch',
                  'Kill switch',
                  t(
                    'Пока VPN включён или переподключается, трафик не идёт '
                        'мимо туннеля. Локальная сеть (AirDrop, принтер) '
                        'работает.',
                    'While the VPN is on or reconnecting, nothing goes '
                        'around the tunnel. The local network (AirDrop, '
                        'printers) still works.',
                  ),
                ),
                toggle(
                  'leakProtection',
                  t('Защита от утечек', 'Leak protection'),
                  t(
                    'Весь DNS через ядро, DNS-over-HTTPS и DoT мимо ядра '
                        'блокируются, UDP и IPv6 не уходят мимо туннеля.',
                    'All DNS through the core, DNS over HTTPS and DoT '
                        'around it refused, UDP and IPv6 never bypass the '
                        'tunnel.',
                  ),
                ),
                toggle(
                  'ipv6Auto',
                  t('Отключать IPv6', 'Turn IPv6 off'),
                  t(
                    'Если нода не поддерживает IPv6, приложения переходят на '
                        'IPv4.',
                    'When the node has no IPv6, apps fall back to IPv4.',
                  ),
                ),
                toggle(
                  'blockTrackers',
                  t('Блок телеметрии и рекламы', 'Block telemetry and ads'),
                  t(
                    'Аналитика, отчёты о сбоях и рекламные сети по доменам, '
                        'для всех приложений.',
                    'Analytics, crash reporting and ad networks by domain, '
                        'for every app.',
                  ),
                ),
              ],
            ),
            generateSection(
              title: t('Подключение', 'Connection'),
              items: [
                toggle(
                  'connectCheck',
                  t('Проверка при подключении', 'Check on connect'),
                  t(
                    'IP, DNS и страна сверяются с нодой.',
                    'The IP, DNS and country are checked against the node.',
                  ),
                ),
                toggle(
                  'failover',
                  t('Запасная нода', 'Backup node'),
                  t(
                    'Если нода перестала отвечать, VPN переходит на самую '
                        'быструю из работающих.',
                    'When the node stops answering, the VPN moves to the '
                        'fastest one that works.',
                  ),
                  blockedBy: noPing,
                ),
                toggle(
                  'autoSelect',
                  t('Автовыбор по пингу', 'Pick by ping'),
                  t(
                    'Раз в 10 минут выбирается заметно более быстрая нода '
                        'группы.',
                    'Every 10 minutes a clearly faster node of the group '
                        'is picked.',
                  ),
                  blockedBy: noPing,
                ),
                toggle(
                  'notifyDrop',
                  t('Уведомления', 'Notifications'),
                  t(
                    'Если туннель упал, IP выхода сменился или VPN перешёл '
                        'на запасную ноду.',
                    'When the tunnel drops, the exit IP changes or the VPN '
                        'moves to a backup node.',
                  ),
                ),
              ],
            ),
            generateSection(
              title: t('Фоновые задачи', 'Background work'),
              footer: t(
                'Работают, пока включён VPN. Выключите, чтобы беречь батарею.',
                'They run while the VPN is on. Turn them off to save '
                    'battery.',
              ),
              items: [
                toggle(
                  'pingCheck',
                  t('Проверка пинга', 'Ping check'),
                  t(
                    'Раз в минуту. Без неё не работают запасная нода и '
                        'автовыбор.',
                    'Every minute. Without it the backup node and pick by '
                        'ping stop.',
                  ),
                ),
                toggle(
                  'exitCheck',
                  t('Проверка выхода', 'Exit check'),
                  t(
                    'Раз в 30 минут IP и страна выхода записываются в '
                        'историю.',
                    'Every 30 minutes the exit IP and country go into the '
                        'history.',
                  ),
                  blockedBy: noLogs,
                ),
                toggle(
                  'dailySummary',
                  t('Сводка за день', 'Daily summary'),
                  t(
                    'Сколько раз за день открывался каждый домен. Хранится '
                        'неделю.',
                    'How often each domain was opened today. Kept a week.',
                  ),
                  blockedBy: noLogs,
                ),
                toggle(
                  'liveActivityPing',
                  t('Пинг в Dynamic Island', 'Ping in the Dynamic Island'),
                  t(
                    'Обновляется, пока приложение открыто.',
                    'Updates while the app is open.',
                  ),
                  blockedBy: noLiveActivities ?? noPing,
                ),
              ],
            ),
            generateSection(
              title: t('Экран', 'Screen'),
              footer: t(
                'Виджет экрана блокировки и кнопки Пункта управления '
                    'добавляются в настройках iOS: долгое нажатие на экран '
                    'блокировки или на Пункт управления.',
                'The lock screen widget and the Control Center buttons are '
                    'added in iOS itself: long-press the lock screen or the '
                    'Control Center.',
              ),
              items: [
                toggle(
                  'liveActivity',
                  'Dynamic Island',
                  t(
                    'Страна, время подключения, нода и пинг.',
                    'Country, time connected, node and ping.',
                  ),
                  blockedBy: noLiveActivities,
                ),
              ],
            ),
            generateSection(
              title: 'Face ID',
              items: [
                toggle(
                  'faceIdOnOpen',
                  t('При открытии', 'On open'),
                  t(
                    'Приложение открывается только после Face ID.',
                    'The app opens only after Face ID.',
                  ),
                ),
                toggle(
                  'faceIdOnChange',
                  t('Смена ноды и профиля', 'Node and profile changes'),
                  t(
                    'Сменить ноду или профиль можно только после Face ID.',
                    'A node or profile changes only after Face ID.',
                  ),
                ),
                toggle(
                  'hideSecrets',
                  t('Скрывать ссылки и ключи', 'Hide links and keys'),
                  t(
                    'Ссылки подписок и ключи скрыты, показать и скопировать '
                        'их можно после Face ID.',
                    'Subscription links and keys are hidden; showing or '
                        'copying them takes Face ID.',
                  ),
                ),
              ],
            ),
            generateSection(
              title: t('Приватность', 'Privacy'),
              items: [
                toggle(
                  'noLogs',
                  t('Без логов', 'No logs'),
                  t(
                    'Не хранить журнал туннеля, историю проверок и сводку. '
                        'Уже сохранённое удаляется.',
                    'Keep no tunnel log, check history or summary. What is '
                        'kept is deleted.',
                  ),
                ),
                ListItem.open(
                  leading: const GlyphIcon(AppGlyphs.clock),
                  title: Text(t('История выхода', 'Exit history')),
                  widget: const IosExitHistoryView(),
                ),
                ListItem.open(
                  leading: const GlyphIcon(AppGlyphs.dataUsage),
                  title: Text(t('Сводка за день', 'Daily summary')),
                  widget: const IosDailySummaryView(),
                ),
              ],
            ),
            generateSection(
              title: t('Диагностика', 'Diagnostics'),
              footer: t(
                'Лог лежит только на телефоне, пока его не выгрузить.',
                'The log stays on the phone until it is shared.',
              ),
              items: [
                toggle(
                  'verboseLog',
                  t('Подробный лог', 'Detailed log'),
                  t(
                    'Каждый шаг туннеля и приложения, лог ядра и его сбои.',
                    'Every step of the tunnel and the app, the core log '
                        'and its crashes.',
                  ),
                  blockedBy: noLogs,
                ),
                ListItem(
                  leading: const GlyphIcon(AppGlyphs.export),
                  title: Text(t('Выгрузить лог', 'Share the log')),
                  subtitle: Text(
                    t(
                      'Архив с логами и описанием устройства',
                      'An archive of the logs and a device report',
                    ),
                  ),
                  onTap: () => unawaited(IosNative.shareLogs()),
                ),
                ListItem(
                  leading: const GlyphIcon(AppGlyphs.reset),
                  title: Text(t('Сбросить кэш ядра', 'Reset core cache')),
                  subtitle: Text(
                    t(
                      'Кэш, конфиг и наборы правил туннеля скачаются заново. '
                          'Подписки, ноды и настройки остаются. VPN должен '
                          'быть выключен.',
                      'The tunnel\'s cache, config and rule sets are rebuilt. '
                          'Subscriptions, nodes and settings stay. The VPN '
                          'must be off.',
                    ),
                  ),
                  onTap: () => unawaited(_resetCoreCache(context, ref)),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> _resetCoreCache(BuildContext context, WidgetRef ref) async {
  String t(String ru, String en) => iosText(context, ru, en);
  final done = await IosNative.resetCoreCache();
  if (!context.mounted) {
    return;
  }
  if (!done) {
    context.showNotifier(
      t('Сначала выключите VPN', 'Turn the VPN off first'),
      level: MessageLevel.warning,
    );
    return;
  }
  await preferences.saveAppliedConfigMd5(null);
  await ref.read(setupActionProvider.notifier).applyProfile(force: true);
  if (context.mounted) {
    context.showNotifier(
      t('Кэш ядра сброшен', 'Core cache reset'),
      level: MessageLevel.success,
    );
  }
}

/// What the tunnel last reported: exit address, country, node and ping.
class _StatusSection extends StatefulWidget {
  const _StatusSection();

  @override
  State<_StatusSection> createState() => _StatusSectionState();
}

class _StatusSectionState extends State<_StatusSection> {
  Map<String, Object?> _status = const {};

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final status = await IosNative.status();
    if (mounted) {
      setState(() => _status = status);
    }
  }

  @override
  Widget build(BuildContext context) {
    String t(String ru, String en) => iosText(context, ru, en);
    if (_status['connected'] != true) {
      return const SizedBox.shrink();
    }
    final ping = _status['ping'];
    final parts = <String>[
      if ('${_status['ip'] ?? ''}'.isNotEmpty) '${_status['ip']}',
      if ('${_status['country'] ?? ''}'.isNotEmpty) '${_status['country']}',
      if (ping is int && ping > 0) t('$ping мс', '$ping ms'),
      if (ping is int && ping < 0) t('нода не отвечает', 'node not answering'),
      if (_status['ipv6Disabled'] == true) t('IPv6 выключен', 'IPv6 off'),
    ];
    return generateSection(
      items: [
        ListItem(
          leading: const GlyphIcon(AppGlyphs.vpn),
          title: Text('${_status['node'] ?? ''}'),
          subtitle: Text(parts.join(' · ')),
          onTap: _load,
        ),
      ],
    );
  }
}

class IosExitHistoryView extends StatefulWidget {
  const IosExitHistoryView({super.key});

  @override
  State<IosExitHistoryView> createState() => _IosExitHistoryViewState();
}

class _IosExitHistoryViewState extends State<IosExitHistoryView> {
  List<Map<String, Object?>>? _records;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final records = await IosNative.exitHistory();
    if (mounted) {
      setState(() => _records = records.reversed.toList());
    }
  }

  Future<void> _clear() async {
    await IosNative.clearHistory();
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    String t(String ru, String en) => iosText(context, ru, en);
    final records = _records;
    return CommonScaffold(
      title: t('История выхода', 'Exit history'),
      iconActions: [
        IconButtonData(
          glyph: AppGlyphs.delete,
          tooltip: t('Очистить', 'Clear'),
          onPressed: _clear,
        ),
      ],
      body: AppBarClearance(
        child: records == null
            ? const SizedBox.shrink()
            : records.isEmpty
            ? Center(
                child: Text(
                  t(
                    'Пусто. Включите «Проверку выхода».',
                    'Empty. Turn "Exit check" on.',
                  ),
                ),
              )
            : ListView(
                padding: EdgeInsets.only(
                  left: 16,
                  right: 16,
                  top: context.contentTopPadding,
                  bottom: 32 + context.bottomInset,
                ),
                children: [
                  generateSection(
                    items: [for (final record in records) _recordItem(record)],
                  ),
                ],
              ),
      ),
    );
  }

  Widget _recordItem(Map<String, Object?> record) {
    final time = record['time'];
    final date = time is num
        ? DateTime.fromMillisecondsSinceEpoch(time.toInt())
        : null;
    final when = date == null
        ? ''
        : '${date.day.toString().padLeft(2, '0')}.'
              '${date.month.toString().padLeft(2, '0')} '
              '${date.hour.toString().padLeft(2, '0')}:'
              '${date.minute.toString().padLeft(2, '0')}';
    return ListItem(
      title: Text('${record['ip'] ?? ''}  ${record['country'] ?? ''}'),
      subtitle: Text(
        [
          when,
          '${record['node'] ?? ''}',
        ].where((s) => s.isNotEmpty).join(' · '),
      ),
    );
  }
}

class IosDailySummaryView extends StatefulWidget {
  const IosDailySummaryView({super.key});

  @override
  State<IosDailySummaryView> createState() => _IosDailySummaryViewState();
}

class _IosDailySummaryViewState extends State<IosDailySummaryView> {
  List<Map<String, Object?>>? _days;
  int _index = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final days = await IosNative.dailySummary();
    if (mounted) {
      setState(() {
        _days = days;
        _index = 0;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    String t(String ru, String en) => iosText(context, ru, en);
    final days = _days;
    final day = days == null || days.isEmpty ? null : days[_index];
    final counts = day?['counts'] is Map
        ? (day!['counts'] as Map).map(
            (key, value) => MapEntry('$key', value is num ? value.toInt() : 0),
          )
        : const <String, int>{};
    final sorted = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final total = counts.values.fold<int>(0, (sum, value) => sum + value);
    return CommonScaffold(
      title: t('Сводка за день', 'Daily summary'),
      body: AppBarClearance(
        child: days == null
            ? const SizedBox.shrink()
            : days.isEmpty
            ? Center(
                child: Text(
                  t(
                    'Пусто. Включите «Сводку за день».',
                    'Empty. Turn "Daily summary" on.',
                  ),
                ),
              )
            : ListView(
                padding: EdgeInsets.only(
                  left: 16,
                  right: 16,
                  top: context.contentTopPadding,
                  bottom: 32 + context.bottomInset,
                ),
                children: [
                  Wrap(
                    spacing: 8,
                    children: [
                      for (var i = 0; i < days.length; i++)
                        ChoiceChip(
                          label: Text('${days[i]['day']}'),
                          selected: i == _index,
                          onSelected: (_) => setState(() => _index = i),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  generateSection(
                    title: t(
                      '${sorted.length} доменов, $total соединений',
                      '${sorted.length} domains, $total connections',
                    ),
                    items: [
                      for (final entry in sorted.take(200))
                        ListItem(
                          title: Text(entry.key),
                          trailing: Text('${entry.value}'),
                        ),
                    ],
                  ),
                ],
              ),
      ),
    );
  }
}
