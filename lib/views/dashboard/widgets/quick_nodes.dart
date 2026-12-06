import 'dart:convert';

import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/views/proxies/card.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'card.dart';

/// The group whose nodes the card offers, found automatically: from the
/// panel's server group down through the groups picked in it (Зарубежные
/// сайты → PROXY) to the group whose pick is a node.
Group? quickNodesGroup(
  List<Group> groups,
  String? serverGroupHeader,
  Map<String, String> selectedMap,
) {
  var group = groups.panelServerGroup(serverGroupHeader);
  final seen = <String>{};
  while (group != null && seen.add(group.name)) {
    final picked = group.getCurrentSelectedName(selectedMap[group.name] ?? '');
    final inner = picked.isEmpty ? null : groups.getGroup(picked);
    // Nothing picked yet: a group made only of DIRECT and groups leads to
    // its first group, the way the core would start.
    final next =
        inner ??
        (picked.isEmpty && group.all.every(_isGroupOrBuiltin(groups))
            ? group.all
                  .map((proxy) => groups.getGroup(proxy.name))
                  .whereType<Group>()
                  .firstOrNull
            : null);
    if (next == null || next.all.isEmpty) {
      return group.all.isEmpty ? null : group;
    }
    group = next;
  }
  return group;
}

bool Function(Proxy) _isGroupOrBuiltin(List<Group> groups) =>
    (proxy) =>
        groups.getGroup(proxy.name) != null || isBuiltinOutbound(proxy.name);

/// One profile's choice for the card: the group (null: automatic) and the
/// nodes shown (null: all of them).
class QuickNodesChoice {
  const QuickNodesChoice({this.group, this.nodes});

  final String? group;
  final List<String>? nodes;

  Map<String, Object?> toJson() => {'group': group, 'nodes': nodes};

  factory QuickNodesChoice.fromJson(Map<String, Object?> json) =>
      QuickNodesChoice(
        group: json['group'] as String?,
        nodes: (json['nodes'] as List?)?.cast<String>(),
      );
}

/// The card's settings per profile id, kept in the app's preferences.
class QuickNodesSettings extends Notifier<Map<String, QuickNodesChoice>> {
  static const _key = 'quick_nodes_settings';

  @override
  Map<String, QuickNodesChoice> build() {
    _load();
    return const {};
  }

  Future<void> _load() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final text = preferences.getString(_key);
      if (text == null || text.isEmpty) {
        return;
      }
      final map = (jsonDecode(text) as Map).cast<String, Object?>();
      state = {
        for (final entry in map.entries)
          if (entry.value is Map)
            entry.key: QuickNodesChoice.fromJson(
              (entry.value as Map).cast<String, Object?>(),
            ),
      };
    } catch (_) {}
  }

  Future<void> set(String profileId, QuickNodesChoice choice) async {
    state = {...state, profileId: choice};
    try {
      final preferences = await SharedPreferences.getInstance();
      await preferences.setString(
        _key,
        jsonEncode({
          for (final entry in state.entries) entry.key: entry.value.toJson(),
        }),
      );
    } catch (_) {}
  }
}

final quickNodesSettingsProvider =
    NotifierProvider<QuickNodesSettings, Map<String, QuickNodesChoice>>(
      QuickNodesSettings.new,
    );

String _t(BuildContext context, String ru, String en) =>
    Localizations.localeOf(context).languageCode == 'ru' ? ru : en;

/// The group and nodes the card shows for the current profile.
({Group? group, List<Proxy> nodes, String? profileId}) _quickNodes(
  WidgetRef ref,
) {
  final groups = ref.watch(currentGroupsStateProvider).value;
  final profile = ref.watch(currentProfileProvider);
  final selectedMap = ref.watch(selectedMapProvider);
  final profileId = profile?.id.toString();
  final choice = profileId == null
      ? null
      : ref.watch(quickNodesSettingsProvider)[profileId];
  final chosen = choice?.group == null ? null : groups.getGroup(choice!.group!);
  final group =
      chosen ??
      quickNodesGroup(groups, profile?.headers.serverGroup, selectedMap);
  if (group == null) {
    return (group: null, nodes: const [], profileId: profileId);
  }
  final names = chosen == null ? null : choice?.nodes?.toSet();
  final nodes = names == null
      ? group.all
      : group.all.where((proxy) => names.contains(proxy.name)).toList();
  return (group: group, nodes: nodes, profileId: profileId);
}

/// Every node of the server group on the dashboard: one tap switches.
class QuickNodesCard extends ConsumerWidget {
  const QuickNodesCard({super.key});

  static String title(BuildContext context) =>
      _t(context, 'Быстрая смена ноды', 'Quick node switch');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final quick = _quickNodes(ref);
    final group = quick.group;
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
                Flexible(
                  child: Text(
                    group.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: context.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              if (quick.profileId != null)
                DashboardIconButton(
                  glyph: AppGlyphs.settings,
                  tooltip: _t(context, 'Настроить', 'Set up'),
                  onPressed: () => showSheet<void>(
                    context: context,
                    builder: (_) => const QuickNodesSettingsSheet(),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          if (group == null)
            Text(
              _t(
                context,
                'В профиле нет группы для выбора ноды',
                'No node group',
              ),
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: context.colorScheme.onSurfaceVariant,
              ),
            )
          else if (quick.nodes.isEmpty)
            Text(
              _t(context, 'Ни одна нода не отмечена', 'No node is ticked'),
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: context.colorScheme.onSurfaceVariant,
              ),
            )
          else
            _NodeChips(group: group, nodes: quick.nodes),
        ],
      ),
    );
  }
}

class _NodeChips extends ConsumerWidget {
  const _NodeChips({required this.group, required this.nodes});

  final Group group;
  final List<Proxy> nodes;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selected = ref.watch(selectedProxyNameProvider(group.name));
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final proxy in nodes)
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

/// The card's settings for the current profile: which group, which nodes.
class QuickNodesSettingsSheet extends ConsumerWidget {
  const QuickNodesSettingsSheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final groups = ref.watch(currentGroupsStateProvider).value;
    final profileId = ref.watch(
      currentProfileProvider.select((state) => state?.id.toString()),
    );
    final quick = _quickNodes(ref);
    final choice = profileId == null
        ? const QuickNodesChoice()
        : ref.watch(quickNodesSettingsProvider)[profileId] ??
              const QuickNodesChoice();
    final notifier = ref.read(quickNodesSettingsProvider.notifier);
    final group = quick.group;
    final ticked = quick.nodes.map((proxy) => proxy.name).toSet();
    final manual = choice.group != null;
    void save(QuickNodesChoice next) {
      if (profileId != null) {
        notifier.set(profileId, next);
      }
    }

    return CommonScaffold(
      title: _t(context, 'Быстрая смена ноды', 'Quick node switch'),
      body: ListView(
        padding: EdgeInsets.only(
          top: context.contentTopPadding,
          bottom: 20 + context.bottomInset,
        ),
        children: [
          ListTile(
            title: Text(_t(context, 'Группа', 'Group')),
            subtitle: Text(
              _t(
                context,
                'Авто: группа сервера и выбранная в ней подгруппа',
                'Auto: the server group and the group picked in it',
              ),
            ),
            trailing: DropdownButton<String?>(
              value:
                  choice.group != null && groups.getGroup(choice.group!) != null
                  ? choice.group
                  : null,
              onChanged: (value) => save(QuickNodesChoice(group: value)),
              items: [
                DropdownMenuItem<String?>(
                  child: Text(_t(context, 'Авто', 'Auto')),
                ),
                for (final item in groups)
                  DropdownMenuItem<String?>(
                    value: item.name,
                    child: Text(item.name, overflow: TextOverflow.ellipsis),
                  ),
              ],
            ),
          ),
          if (group != null) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Text(
                _t(
                  context,
                  'Ноды на карточке (${group.name})',
                  'Nodes on the card (${group.name})',
                ),
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            if (!manual)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(
                  _t(
                    context,
                    'Если снять галочку, эта группа закрепится вместо «Авто».',
                    'Unticking a node pins this group in place of Auto.',
                  ),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            for (final proxy in group.all)
              CheckboxListTile(
                value: ticked.contains(proxy.name),
                title: EmojiText(
                  proxy.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                onChanged: (value) {
                  final next = {...ticked};
                  if (value == true) {
                    next.add(proxy.name);
                  } else {
                    next.remove(proxy.name);
                  }
                  final all = next.length == group.all.length;
                  save(
                    QuickNodesChoice(
                      group: choice.group ?? group.name,
                      nodes: all
                          ? null
                          : [
                              for (final item in group.all)
                                if (next.contains(item.name)) item.name,
                            ],
                    ),
                  );
                },
              ),
          ],
        ],
      ),
    );
  }
}
