import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/views/app_routing.dart';
import 'package:fl_clash/views/app_routing_detail.dart';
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
