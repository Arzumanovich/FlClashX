import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/views/proxies/card.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'card.dart';

/// The group whose nodes the card offers: the panel's server group, or the
/// selector it points at (Зарубежные сайты → PROXY → the nodes).
Group? quickNodesGroup(List<Group> groups, String? serverGroupHeader) {
  final server = groups.panelServerGroup(serverGroupHeader);
  if (server == null) {
    return null;
  }
  final picked = server.now;
  final inner = picked == null || picked.isEmpty
      ? null
      : groups.getGroup(picked);
  if (inner != null &&
      inner.type == GroupType.Selector &&
      inner.all.isNotEmpty) {
    return inner;
  }
  return server.type == GroupType.Selector ? server : null;
}

/// Every node of the server group on the dashboard: one tap switches.
class QuickNodesCard extends ConsumerWidget {
  const QuickNodesCard({super.key});

  static String title(BuildContext context) =>
      Localizations.localeOf(context).languageCode == 'ru'
      ? 'Быстрая смена ноды'
      : 'Quick node switch';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final groups = ref.watch(currentGroupsStateProvider).value;
    final header = ref.watch(
      currentProfileProvider.select((state) => state?.headers.serverGroup),
    );
    final group = quickNodesGroup(groups, header);
    final ru = Localizations.localeOf(context).languageCode == 'ru';
    return DashboardCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          DashboardCardHeader(
            glyph: AppGlyphs.swap,
            title: title(context),
            trailing: [
              if (group != null)
                Text(
                  group.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: context.colorScheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          if (group == null)
            Text(
              ru ? 'В профиле нет группы для выбора ноды' : 'No node group',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: context.colorScheme.onSurfaceVariant,
              ),
            )
          else
            _NodeChips(group: group),
        ],
      ),
    );
  }
}

class _NodeChips extends ConsumerWidget {
  const _NodeChips({required this.group});

  final Group group;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selected = ref.watch(selectedProxyNameProvider(group.name));
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final proxy in group.all)
          _NodeChip(
            group: group,
            proxy: proxy,
            selected: proxy.name == selected,
          ),
      ],
    );
  }
}

class _NodeChip extends ConsumerWidget {
  const _NodeChip({
    required this.group,
    required this.proxy,
    required this.selected,
  });

  final Group group;
  final Proxy proxy;
  final bool selected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final delay = ref.watch(
      delayProvider(proxyName: proxy.name, testUrl: group.testUrl),
    );
    final delayText = delay == null
        ? null
        : delay < 0
        ? '—'
        : '$delay ms';
    return ChoiceChip(
      selected: selected,
      showCheckmark: false,
      label: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          EmojiText(proxy.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          if (delayText != null)
            Text(delayText, style: Theme.of(context).textTheme.labelSmall),
        ],
      ),
      onSelected: selected
          ? null
          : (_) => selectGroupProxy(
              ref,
              groupName: group.name,
              groupType: group.type,
              proxyName: proxy.name,
            ),
    );
  }
}
