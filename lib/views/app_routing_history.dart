import 'dart:convert';
import 'dart:typed_data';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/manager/app_routing_manager.dart';
import 'package:fl_clash/providers/app_routing_features.dart';
import 'package:fl_clash/providers/app_routing_names.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/views/app_routing.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

/// The exit checks (on connect, on a node change, on the schedule), the
/// notices and the daily summary of where the chosen apps went.
class AppRoutingHistoryView extends ConsumerStatefulWidget {
  const AppRoutingHistoryView({super.key});

  @override
  ConsumerState<AppRoutingHistoryView> createState() =>
      _AppRoutingHistoryViewState();
}

typedef _HistoryData = ({
  List<AppRoutingCheck> checks,
  List<Map<String, Object?>> notices,
  Map<String, Object?> summary,
});

/// A node's plain name: older checks kept the Core's description of it,
/// «"Infomir-WS " Vless infomir.online:443».
String appRoutingNodeName(String node) {
  final quoted = RegExp(r'^"([^"]*)"').firstMatch(node.trim());
  final name = quoted?[1]?.trim();
  return name != null && name.isNotEmpty ? name : node.trim();
}

class _AppRoutingHistoryViewState extends ConsumerState<AppRoutingHistoryView> {
  late Future<_HistoryData> _data = _load();
  var _checking = false;

  Future<_HistoryData> _load() async => (
    checks: await loadAppRoutingHistory(),
    notices: await loadAppRoutingNotices(),
    summary: await loadAppRoutingSummary(),
  );

  Future<void> _checkNow() async {
    final runner = appRoutingCheckRunner;
    if (runner == null) {
      return;
    }
    setState(() => _checking = true);
    try {
      await runner();
    } finally {
      if (mounted) {
        setState(() {
          _checking = false;
          _data = _load();
        });
      }
    }
  }

  String _appName(String app) =>
      appDisplayName(app, ref.read(appProgramInfoProvider)[app]);

  Iterable<String> _summaryApps(Map<String, Object?> summary) sync* {
    for (final day in summary.values) {
      if (day is Map) {
        for (final key in day.keys) {
          yield '$key';
        }
      }
    }
  }

  Future<void> _export() async {
    String t(String ru, String en) => appRoutingText(context, ru, en);
    final data = await _data;
    await ref
        .read(appProgramInfoProvider.notifier)
        .ensure(_summaryApps(data.summary));
    if (!mounted) {
      return;
    }
    final time = DateFormat('yyyy-MM-dd HH:mm:ss');
    String field(Object? value) => '"${'$value'.replaceAll('"', '""')}"';
    String row(List<Object?> values) => values.map(field).join(';');
    final rows = [
      row([
        t('Раздел', 'Section'),
        t('Время', 'Time'),
        t('По', 'Until'),
        t('Раз', 'Times'),
        t('Приложение', 'App'),
        t('Нода', 'Node'),
        t('Страна', 'Country'),
        'IP',
        t('Подробности', 'Details'),
      ]),
      for (final check in data.checks)
        row([
          t('Проверка', 'Check'),
          time.format(check.time),
          check.until == null ? '' : time.format(check.until!),
          check.count,
          _appName(check.app),
          appRoutingNodeName(check.node),
          check.country,
          check.ip,
          check.error.isNotEmpty
              ? check.error
              : check.problems.isEmpty
              ? t('всё совпадает', 'all matches')
              : check.problems.join('\n'),
        ]),
      for (final notice in data.notices)
        row([
          t('Уведомление', 'Notice'),
          notice['time'] is int
              ? time.format(
                  DateTime.fromMillisecondsSinceEpoch(notice['time'] as int),
                )
              : '',
          '',
          '',
          '',
          '',
          '',
          '',
          '${notice['title'] ?? ''}: ${notice['body'] ?? ''}',
        ]),
      for (final day in data.summary.keys.toList()..sort())
        if (data.summary[day] case final Map apps)
          for (final entry in apps.entries)
            if (entry.value case final Map app)
              for (final host
                  in (app['hosts'] is Map ? app['hosts'] as Map : const {})
                      .entries)
                row([
                  t('Сводка', 'Summary'),
                  day,
                  '',
                  host.value,
                  _appName('${entry.key}'),
                  '',
                  '',
                  '',
                  [
                    host.key,
                    if (app['leakHosts'] is List &&
                        (app['leakHosts'] as List).contains(host.key))
                      t('мимо VPN', 'outside the VPN'),
                  ].join(' · '),
                ]),
    ];
    final now = DateTime.now();
    final name =
        'flclashx-history-${DateFormat('yyyyMMdd-HHmm').format(now)}.csv';
    final saved = await picker.saveFile(
      name,
      Uint8List.fromList(utf8.encode('﻿${rows.join('\r\n')}\r\n')),
    );
    if (saved != null && mounted) {
      context.showNotifier(t('Выгрузка сохранена', 'Export saved'));
    }
  }

  @override
  Widget build(BuildContext context) {
    String t(String ru, String en) => appRoutingText(context, ru, en);
    final time = DateFormat('dd.MM HH:mm');
    final clock = DateFormat('HH:mm');
    ref.watch(appProgramInfoProvider);
    return CommonScaffold(
      title: t('История и сводка', 'History and summary'),
      iconActions: [
        IconButtonData(
          glyph: AppGlyphs.export,
          tooltip: t(
            'Выгрузить в CSV: проверки, уведомления, сводку',
            'Export to CSV: checks, notices, summary',
          ),
          onPressed: _export,
        ),
        IconButtonData(
          glyph: AppGlyphs.refresh,
          tooltip: t('Проверить сейчас', 'Check now'),
          onPressed: _checking ? null : _checkNow,
        ),
      ],
      body: AppBarClearance(
        child: FutureBuilder<_HistoryData>(
          future: _data,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            final data =
                snapshot.data ??
                (
                  checks: const <AppRoutingCheck>[],
                  notices: const <Map<String, Object?>>[],
                  summary: const <String, Object?>{},
                );
            ref
                .read(appProgramInfoProvider.notifier)
                .request(_summaryApps(data.summary));
            final days = data.summary.keys.toList()
              ..sort((a, b) => b.compareTo(a));
            return ListView(
              padding: EdgeInsets.only(
                left: 16,
                right: 16,
                top: context.contentTopPadding,
                bottom: 32 + context.bottomInset,
              ),
              children: [
                if (_checking) const LinearProgressIndicator(),
                for (final day in days.take(7))
                  _summarySection(context, day, data.summary[day]),
                generateSection(
                  title: t('Проверки выхода', 'Exit checks'),
                  items: [
                    if (data.checks.isEmpty)
                      ListItem(
                        title: Text(
                          t(
                            'Пока не было: проверка идёт при подключении и '
                                'с выбранной частотой',
                            'None yet: checks run on connect and as often as '
                                'chosen',
                          ),
                        ),
                      ),
                    for (final check in data.checks.reversed.take(100))
                      ListItem(
                        leading: GlyphIcon(
                          check.ok ? AppGlyphs.checkCircle : AppGlyphs.warning,
                        ),
                        title: Text(
                          [
                            check.until == null
                                ? time.format(check.time)
                                : '${time.format(check.time)}–'
                                      '${check.until!.day == check.time.day ? clock.format(check.until!) : time.format(check.until!)}'
                                      ' (×${check.count})',
                            if (check.country.isNotEmpty) check.country,
                            if (check.ip.isNotEmpty) check.ip,
                            if (check.node.isNotEmpty)
                              appRoutingNodeName(check.node),
                          ].join(' · '),
                        ),
                        subtitle: check.ok
                            ? null
                            : Text(
                                check.error.isNotEmpty
                                    ? check.error
                                    : check.problems.join('\n'),
                              ),
                      ),
                  ],
                ),
                if (data.notices.isNotEmpty)
                  generateSection(
                    title: t('Уведомления', 'Notices'),
                    items: [
                      for (final notice in data.notices.reversed.take(50))
                        ListItem(
                          title: Text(
                            [
                              if (notice['time'] is int)
                                time.format(
                                  DateTime.fromMillisecondsSinceEpoch(
                                    notice['time'] as int,
                                  ),
                                ),
                              '${notice['title'] ?? ''}',
                            ].join(' · '),
                          ),
                          subtitle: Text('${notice['body'] ?? ''}'),
                        ),
                    ],
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _summarySection(BuildContext context, String day, Object? value) {
    String t(String ru, String en) => appRoutingText(context, ru, en);
    final apps = value is Map ? value : const {};
    return generateSection(
      title: '${t('Сводка', 'Summary')} $day',
      items: [
        for (final entry in apps.entries)
          // An empty name was FlClashX's own exit check in older summaries.
          if ('${entry.key}'.isNotEmpty)
            if (entry.value case final Map data)
              _appSummary(context, '${entry.key}', data),
      ],
    );
  }

  Widget _appSummary(BuildContext context, String app, Map data) {
    String t(String ru, String en) => appRoutingText(context, ru, en);
    final hosts = data['hosts'] is Map ? data['hosts'] as Map : const {};
    final sorted = hosts.entries.toList()
      ..sort(
        (a, b) => ((b.value as num?) ?? 0).compareTo((a.value as num?) ?? 0),
      );
    final leaks = data['leaks'] is int ? data['leaks'] as int : 0;
    final leakHosts = data['leakHosts'] is List
        ? data['leakHosts'] as List
        : const [];
    return ListItem(
      leading: GlyphIcon(leaks > 0 ? AppGlyphs.warning : AppGlyphs.appsList),
      title: Text(
        '${_appName(app)} · '
        '${t('адресов', 'hosts')}: ${hosts.length}',
      ),
      subtitle: Text(
        [
          sorted
              .take(8)
              .map((entry) => '${entry.key} (${entry.value})')
              .join(', '),
          if (leaks > 0)
            t(
              'Мимо VPN: $leaks (${leakHosts.join(', ')})',
              'Around the VPN: $leaks (${leakHosts.join(', ')})',
            )
          else
            t('Мимо VPN не ходило', 'Nothing went around the VPN'),
        ].join('\n'),
      ),
    );
  }
}
