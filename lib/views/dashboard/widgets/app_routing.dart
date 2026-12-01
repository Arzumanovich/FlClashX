import 'package:fl_clash/providers/app_routing_features.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/views/app_routing.dart';
import 'package:fl_clash/views/app_routing_detail.dart';
import 'package:fl_clash/views/app_routing_history.dart';
import 'package:fl_clash/views/dashboard/style.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' show basenameWithoutExtension;

import 'card.dart';

/// The Windows app routing list on the dashboard: the switch, the chosen apps
/// to drop with a tap, and a way to add running ones; the card opens the full
/// page.
class AppRoutingCard extends ConsumerWidget {
  const AppRoutingCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final access = ref.watch(
      vpnSettingProvider.select((state) => state.accessControlProps),
    );
    final apps = access.acceptList;
    final title = appRoutingTitle(context);
    final label = DashboardText.label(context);
    final chips = apps.isEmpty
        ? Text(
            appRoutingText(
              context,
              'Нет приложений: добавьте из запущенных',
              'No apps yet: add running ones',
            ),
            style: label,
          )
        : Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final path in apps)
                Tooltip(
                  message: path,
                  waitDuration: const Duration(milliseconds: 600),
                  child: InputChip(
                    label: Text(
                      basenameWithoutExtension(path),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    deleteButtonTooltipMessage: appRoutingText(
                      context,
                      'Убрать',
                      'Remove',
                    ),
                    onPressed: () => BaseNavigator.push(
                      context,
                      AppRoutingAppView(path: path),
                    ),
                    onDeleted: () => removeRoutedApp(ref, path),
                  ),
                ),
            ],
          );
    Widget content({required bool bounded}) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: bounded ? MainAxisSize.max : MainAxisSize.min,
      children: [
        DashboardCardHeader(
          glyph: AppGlyphs.appsList,
          title: title,
          trailing: [
            DashboardIconButton(
              glyph: AppGlyphs.add,
              tooltip: appRoutingText(
                context,
                'Добавить из запущенных',
                'Add running apps',
              ),
              onPressed: () => pickRunningApps(context, ref),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: Text(
                access.enable
                    ? appRoutingText(
                        context,
                        'Через VPN: ${apps.length}, остальные напрямую',
                        'Through VPN: ${apps.length}, the rest direct',
                      )
                    : appRoutingText(
                        context,
                        'Выключено: всё по правилам профиля',
                        'Off: everything follows the profile',
                      ),
                style: label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            Switch(
              value: access.enable,
              onChanged: (value) => updateAppRouting(
                ref,
                (state) => state.copyWith(enable: value),
              ),
            ),
          ],
        ),
        if (access.enable) const _AppRoutingStatusLine(),
        const SizedBox(height: 4),
        // A wide dashboard gives the card a fixed height: the chips scroll
        // inside it rather than overflow.
        if (bounded)
          Flexible(child: SingleChildScrollView(child: chips))
        else
          chips,
      ],
    );
    return DashboardCard(
      semanticLabel: title,
      onTap: () => BaseNavigator.push(context, const AppRoutingView()),
      child: LayoutBuilder(
        builder: (context, constraints) =>
            content(bounded: constraints.hasBoundedHeight),
      ),
    );
  }
}

/// The node the chosen apps go through now and the last exit check; a tap
/// opens the history, the button checks again.
class _AppRoutingStatusLine extends ConsumerStatefulWidget {
  const _AppRoutingStatusLine();

  @override
  ConsumerState<_AppRoutingStatusLine> createState() =>
      _AppRoutingStatusLineState();
}

class _AppRoutingStatusLineState extends ConsumerState<_AppRoutingStatusLine> {
  var _checking = false;

  Future<void> _check() async {
    final runner = appRoutingCheckRunner;
    if (runner == null) {
      return;
    }
    setState(() => _checking = true);
    try {
      await runner();
    } finally {
      if (mounted) {
        setState(() => _checking = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    String t(String ru, String en) => appRoutingText(context, ru, en);
    final running = ref.watch(isStartProvider);
    final features = ref.watch(appRoutingFeaturesProvider);
    final runtime = ref.watch(appRoutingRuntimeProvider);
    final check = runtime.lastCheck;
    final showNode = features[AppRoutingFeature.activeNode];
    if (!running || (!showNode && check == null)) {
      return const SizedBox.shrink();
    }
    final label = DashboardText.label(context);
    final lines = <String>[
      if (showNode && (runtime.node ?? '').isNotEmpty)
        '${t('Нода', 'Node')}: ${runtime.node}',
      if (check != null)
        check.ok
            ? '✓ ${check.country} · ${check.ip}'
            : check.error.isNotEmpty
            ? '⚠ ${check.error}'
            : '⚠ ${t('Несовпадений', 'Mismatches')}: ${check.problems.length}',
    ];
    if (lines.isEmpty) {
      return const SizedBox.shrink();
    }
    return InkWell(
      onTap: () => BaseNavigator.push(context, const AppRoutingHistoryView()),
      child: Row(
        children: [
          Expanded(
            child: Text(
              lines.join('\n'),
              style: label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          _checking
              ? const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : DashboardIconButton(
                  glyph: AppGlyphs.refresh,
                  tooltip: t('Проверить VPN', 'Check the VPN'),
                  onPressed: _check,
                ),
        ],
      ),
    );
  }
}
