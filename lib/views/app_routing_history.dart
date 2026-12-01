import 'package:fl_clash/manager/app_routing_manager.dart';
import 'package:fl_clash/providers/app_routing_features.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/views/app_routing.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' show basenameWithoutExtension;

/// The exit checks (on connect, on a node change, on the schedule) and the
/// daily summary of where the chosen apps went.
class AppRoutingHistoryView extends ConsumerStatefulWidget {
  const AppRoutingHistoryView({super.key});

  @override
  ConsumerState<AppRoutingHistoryView> createState() =>
      _AppRoutingHistoryViewState();
}

class _AppRoutingHistoryViewState extends ConsumerState<AppRoutingHistoryView> {
  late Future<(List<AppRoutingCheck>, Map<String, Object?>)> _data = _load();
  var _checking = false;

  Future<(List<AppRoutingCheck>, Map<String, Object?>)> _load() async =>
      (await loadAppRoutingHistory(), await loadAppRoutingSummary());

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

  @override
  Widget build(BuildContext context) {
    String t(String ru, String en) => appRoutingText(context, ru, en);
    final time = DateFormat('dd.MM HH:mm');
    return CommonScaffold(
      title: t('История и сводка', 'History and summary'),
      iconActions: [
        IconButtonData(
          glyph: AppGlyphs.refresh,
          tooltip: t('Проверить сейчас', 'Check now'),
          onPressed: _checking ? null : _checkNow,
        ),
      ],
      body: AppBarClearance(
        child: FutureBuilder<(List<AppRoutingCheck>, Map<String, Object?>)>(
          future: _data,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            final (history, summary) =
                snapshot.data ?? (const <AppRoutingCheck>[], const {});
            final days = summary.keys.toList()..sort((a, b) => b.compareTo(a));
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
                  _summarySection(context, day, summary[day]),
                generateSection(
                  title: t('Проверки выхода', 'Exit checks'),
                  items: [
                    if (history.isEmpty)
                      ListItem(
                        title: Text(
                          t(
                            'Пока не было: проверка идёт при подключении и '
                                'по расписанию',
                            'None yet: checks run on connect and on the '
                                'schedule',
                          ),
                        ),
                      ),
                    for (final check in history.reversed.take(100))
                      ListItem(
                        leading: GlyphIcon(
                          check.ok ? AppGlyphs.checkCircle : AppGlyphs.warning,
                        ),
                        title: Text(
                          [
                            time.format(check.time),
                            if (check.country.isNotEmpty) check.country,
                            if (check.ip.isNotEmpty) check.ip,
                            if (check.node.isNotEmpty) check.node,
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
        '${basenameWithoutExtension(app)} · '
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
