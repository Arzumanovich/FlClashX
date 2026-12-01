import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/core/core.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/providers/app_routing_features.dart';
import 'package:fl_clash/providers/app_routing_rules.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/views/app_routing.dart';
import 'package:fl_clash/views/app_routing_kill_switch.dart';
import 'package:fl_clash/views/app_routing_processes.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

void _updateRules(
  WidgetRef ref,
  AppRoutingRules Function(AppRoutingRules) change,
) => ref.read(appRoutingRulesProvider.notifier).update(change);

/// Folders and publishers whose every program goes through the VPN, so new
/// games or a vendor's whole suite need no picking one by one.
Widget appRoutingPatternsSection(BuildContext context, WidgetRef ref) {
  String t(String ru, String en) => appRoutingText(context, ru, en);
  final rules = ref.watch(appRoutingRulesProvider);
  Future<void> addFolder() async {
    final folder = await FilePicker.getDirectoryPath();
    if (folder != null && folder.isNotEmpty) {
      _updateRules(
        ref,
        (rules) => rules.copyWith(
          folders: [
            ...rules.folders.where(
              (item) => item.toLowerCase() != folder.toLowerCase(),
            ),
            folder,
          ],
        ),
      );
    }
  }

  Future<void> addPublisher() async {
    final publisher = await showDialog<String>(
      context: context,
      builder: (_) => const _PublisherDialog(),
    );
    if (publisher != null && publisher.trim().isNotEmpty) {
      _updateRules(
        ref,
        (rules) => rules.copyWith(
          publishers: [
            ...rules.publishers.where(
              (item) => item.toLowerCase() != publisher.trim().toLowerCase(),
            ),
            publisher.trim(),
          ],
        ),
      );
    }
  }

  return generateSection(
    title: t('Шаблоны', 'Patterns'),
    items: [
      for (final folder in rules.folders)
        ListItem(
          leading: const GlyphIcon(AppGlyphs.appsList),
          title: Text(t('Всё из папки', 'Everything in a folder')),
          subtitle: Text(folder, maxLines: 1, overflow: TextOverflow.ellipsis),
          trailing: IconButton(
            tooltip: t('Убрать', 'Remove'),
            icon: const GlyphIcon(AppGlyphs.remove),
            onPressed: () => _updateRules(
              ref,
              (rules) => rules.copyWith(
                folders: [
                  for (final item in rules.folders)
                    if (item != folder) item,
                ],
              ),
            ),
          ),
        ),
      for (final publisher in rules.publishers)
        ListItem(
          leading: const GlyphIcon(AppGlyphs.verified),
          title: Text(t('Всё от издателя', 'Everything from a publisher')),
          subtitle: Text(publisher),
          trailing: IconButton(
            tooltip: t('Убрать', 'Remove'),
            icon: const GlyphIcon(AppGlyphs.remove),
            onPressed: () => _updateRules(
              ref,
              (rules) => rules.copyWith(
                publishers: [
                  for (final item in rules.publishers)
                    if (item != publisher) item,
                ],
              ),
            ),
          ),
        ),
      ListItem(
        title: Text(
          t(
            'Программы из папки (например, C:\\Games) или от издателя '
                '(например, Valve) идут через VPN, даже новые',
            'Programs in a folder (say, C:\\Games) or from a publisher '
                '(say, Valve) go through the VPN, new ones too',
          ),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextButton(onPressed: addFolder, child: Text(t('Папка', 'Folder'))),
            TextButton(
              onPressed: addPublisher,
              child: Text(t('Издатель', 'Publisher')),
            ),
          ],
        ),
      ),
    ],
  );
}

/// The publisher to type, with the ones of running programs to pick from.
class _PublisherDialog extends StatefulWidget {
  const _PublisherDialog();

  @override
  State<_PublisherDialog> createState() => _PublisherDialogState();
}

class _PublisherDialogState extends State<_PublisherDialog> {
  final _controller = TextEditingController();
  late final Future<List<String>> _companies = loadRunningExecutables().then((
    items,
  ) {
    final seen = <String>{};
    return [
      for (final item in items)
        if (item.company.trim() case final company
            when company.isNotEmpty && seen.add(company.toLowerCase()))
          company,
    ]..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  });

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    String t(String ru, String en) => appRoutingText(context, ru, en);
    return AlertDialog(
      title: Text(t('Издатель', 'Publisher')),
      content: SizedBox(
        width: 480,
        height: 360,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _controller,
              autofocus: true,
              decoration: InputDecoration(
                isDense: true,
                border: const OutlineInputBorder(),
                hintText: t(
                  'Часть названия компании, например Valve',
                  'Part of the company name, say Valve',
                ),
              ),
              onSubmitted: (value) => Navigator.of(context).pop(value),
            ),
            const SizedBox(height: 12),
            Text(
              t(
                'Издатели запущенных программ',
                'Running programs\' publishers',
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: FutureBuilder<List<String>>(
                future: _companies,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  return SingleChildScrollView(
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final company in snapshot.data ?? const <String>[])
                          ActionChip(
                            label: Text(company),
                            visualDensity: VisualDensity.compact,
                            onPressed: () => _controller.text = company,
                          ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(t('Отмена', 'Cancel')),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: Text(t('Добавить', 'Add')),
        ),
      ],
    );
  }
}

/// The kill switch: its switch, whether the firewall still matches the
/// list, and the button that brings it up to date.
class AppRoutingKillSwitchSection extends ConsumerStatefulWidget {
  const AppRoutingKillSwitchSection({super.key});

  @override
  ConsumerState<AppRoutingKillSwitchSection> createState() =>
      _AppRoutingKillSwitchSectionState();
}

class _AppRoutingKillSwitchSectionState
    extends ConsumerState<AppRoutingKillSwitchSection> {
  bool _busy = false;

  Future<void> _set(bool enable, List<String> apps) async {
    setState(() => _busy = true);
    try {
      final programs = enable
          ? await killSwitchProgramsFor(
              apps: apps,
              rules: ref.read(appRoutingRulesProvider),
              expand: ref.read(
                appRoutingFeaturesProvider,
              )[AppRoutingFeature.killSwitchExpand],
            )
          : const <String>[];
      final done = enable
          ? await applyKillSwitch(programs)
          : await clearKillSwitch();
      if (!mounted) {
        return;
      }
      if (!done) {
        context.showNotifier(
          appRoutingText(
            context,
            'Не удалось изменить правила брандмауэра: нужен доступ '
                'администратора',
            'The firewall rules were not changed: administrator access '
                'is needed',
          ),
          level: MessageLevel.error,
        );
        return;
      }
      _updateRules(
        ref,
        (rules) =>
            rules.copyWith(killSwitch: enable, killSwitchApplied: programs),
      );
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    String t(String ru, String en) => appRoutingText(context, ru, en);
    final rules = ref.watch(appRoutingRulesProvider);
    final apps = ref.watch(
      vpnSettingProvider.select((state) => state.accessControlProps.acceptList),
    );
    // The written rules cover more than the list when they expand to the
    // apps' folders; stale is a chosen app they miss.
    final applied = {
      for (final item in rules.killSwitchApplied) item.toLowerCase(),
    };
    final stale =
        rules.killSwitch &&
        apps.any(
          (app) => app.contains(r'\') && !applied.contains(app.toLowerCase()),
        );
    return generateSection(
      title: 'Kill switch',
      items: [
        ListItem.toggle(
          title: Text(
            t(
              'Блокировать выбранные приложения без VPN',
              'Block the chosen apps without the VPN',
            ),
          ),
          subtitle: Text(
            t(
              'Если FlClashX выключен, упал или TUN не работает, у выбранных '
                  'приложений нет интернета, а не прямой выход с вашего IP. '
                  'Локальная сеть остаётся доступна. Правила брандмауэра '
                  'Windows, нужен доступ администратора.',
              'When FlClashX is off, crashed or TUN is down, the chosen apps '
                  'get no internet instead of going out from your IP. The '
                  'local network stays reachable. Windows firewall rules; '
                  'administrator access is needed.',
            ),
          ),
          value: rules.killSwitch,
          onChanged: _busy ? null : (value) => _set(value, apps),
        ),
        if (stale)
          ListItem(
            leading: const GlyphIcon(AppGlyphs.info),
            title: Text(
              t(
                'Список приложений изменился: блокировка его ещё не знает',
                'The app list changed: the block does not cover it yet',
              ),
            ),
            trailing: _busy
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : TextButton(
                    onPressed: () => _set(true, apps),
                    child: Text(t('Обновить', 'Update')),
                  ),
          ),
      ],
    );
  }
}

/// Where the app really comes out, against the machine's own address.
class AppExitCheck extends StatefulWidget {
  const AppExitCheck({super.key, required this.path});

  final String path;

  @override
  State<AppExitCheck> createState() => _AppExitCheckState();
}

class _AppExitCheckState extends State<AppExitCheck> {
  Map<String, Object?>? _result;
  bool _checking = false;

  Future<void> _check() async {
    setState(() => _checking = true);
    Map<String, Object?> result;
    try {
      result = await coreController.checkAppExit(widget.path);
    } catch (error) {
      result = {'error': '$error'};
    }
    if (mounted) {
      setState(() {
        _result = result;
        _checking = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    String t(String ru, String en) => appRoutingText(context, ru, en);
    final result = _result;
    String field(String key) => '${result?[key] ?? ''}';
    final ip = field('ip');
    final directIp = field('direct-ip');
    final error = field('error');
    final leaks = ip.isNotEmpty && directIp.isNotEmpty && ip == directIp;
    final chains = result?['chains'];
    final route = chains is List && chains.isNotEmpty
        ? chains.reversed.join(' → ')
        : field('proxy');
    return generateSection(
      title: t('Проверка выхода', 'Exit check'),
      items: [
        ListItem(
          title: Text(
            t(
              'С какого IP и из какой страны приложение выходит в интернет',
              'The IP and country the app reaches the internet from',
            ),
          ),
          trailing: _checking
              ? const SizedBox.square(
                  dimension: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : TextButton(
                  onPressed: _check,
                  child: Text(t('Проверить', 'Check')),
                ),
        ),
        if (result != null && ip.isEmpty)
          ListItem(
            leading: const GlyphIcon(AppGlyphs.error),
            title: Text(t('Не удалось проверить', 'The check failed')),
            subtitle: Text(
              [route, error].where((s) => s.isNotEmpty).join('\n'),
            ),
          ),
        if (ip.isNotEmpty)
          ListItem(
            leading: GlyphIcon(leaks ? AppGlyphs.error : AppGlyphs.checkCircle),
            title: Text(
              leaks
                  ? t(
                      'Выходит с вашего собственного IP: VPN не используется',
                      'It comes out from your own IP: the VPN is not used',
                    )
                  : t(
                      'Выходит через VPN: ${field('country')} · $ip',
                      'Through the VPN: ${field('country')} · $ip',
                    ),
            ),
            subtitle: Text(
              [
                if (route.isNotEmpty) '${t('Маршрут', 'Route')}: $route',
                if (field('org').isNotEmpty) field('org'),
                if (field('city').isNotEmpty) field('city'),
                if (directIp.isNotEmpty)
                  '${t('Ваш IP без VPN', 'Your IP without the VPN')}: '
                      '${field('direct-country')} · $directIp',
              ].join('\n'),
            ),
          ),
      ],
    );
  }
}

// --- Import and export -------------------------------------------------------

const _transferFormat = 'flclashx-app-routing';

/// Everything about app routing but the kill switch's state, which is this
/// machine's firewall: the switch, the apps, the patterns and exceptions.
Future<void> exportAppRouting(BuildContext context, WidgetRef ref) async {
  final access = ref.read(vpnSettingProvider).accessControlProps;
  final rules = ref.read(appRoutingRulesProvider);
  final data = {
    'format': _transferFormat,
    'version': 1,
    'home': Platform.environment['USERPROFILE'] ?? '',
    'enable': access.enable,
    'apps': access.acceptList,
    'shared': rules.shared,
    'perApp': rules.perApp,
    'folders': rules.folders,
    'publishers': rules.publishers,
  };
  final saved = await picker.saveFile(
    'flclashx-apps.json',
    Uint8List.fromList(
      utf8.encode(const JsonEncoder.withIndent('  ').convert(data)),
    ),
  );
  if (saved != null && context.mounted) {
    context.showNotifier(
      appRoutingText(context, 'Список сохранён', 'The list was saved'),
    );
  }
}

/// A path from another machine, moved to this user's profile when it lived
/// in the exporter's; a program not found either way is kept by its file
/// name, which the Core matches on its own.
String _rehomed(String path, String home) {
  final ownHome = Platform.environment['USERPROFILE'] ?? '';
  if (home.isNotEmpty &&
      ownHome.isNotEmpty &&
      path.toLowerCase().startsWith('${home.toLowerCase()}\\')) {
    return ownHome + path.substring(home.length);
  }
  return path;
}

String _localPath(String path, String home) {
  final local = _rehomed(path, home);
  if (!local.contains(r'\') || File(local).existsSync()) {
    return local;
  }
  return File(path).existsSync() ? path : local.split(r'\').last;
}

Future<void> importAppRouting(BuildContext context, WidgetRef ref) async {
  String t(String ru, String en) => appRoutingText(context, ru, en);
  final file = await picker.pickerFile();
  final path = file?.path;
  if (path == null || !context.mounted) {
    return;
  }
  Map<String, Object?> data;
  try {
    final decoded = json.decode(await File(path).readAsString());
    if (decoded is! Map || decoded['format'] != _transferFormat) {
      throw const FormatException();
    }
    data = decoded.cast<String, Object?>();
  } catch (_) {
    if (context.mounted) {
      context.showNotifier(
        t('Это не файл списка FlClashX', 'Not a FlClashX app list'),
        level: MessageLevel.error,
      );
    }
    return;
  }
  if (!context.mounted) {
    return;
  }
  final replace = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(t('Импорт списка', 'Import the list')),
      content: Text(
        t(
          'Текущие приложения, шаблоны и исключения заменятся содержимым '
              'файла.',
          'The current apps, patterns and exceptions are replaced with the '
              "file's.",
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: Text(t('Отмена', 'Cancel')),
        ),
        FilledButton(
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: Text(t('Заменить', 'Replace')),
        ),
      ],
    ),
  );
  if (replace != true || !context.mounted) {
    return;
  }
  final home = '${data['home'] ?? ''}';
  final imported = AppRoutingRules.fromJson(data);
  final apps = [
    for (final item in (data['apps'] is List ? data['apps'] as List : const []))
      if (item is String && item.trim().isNotEmpty)
        _localPath(item.trim(), home),
  ];
  updateAppRouting(
    ref,
    (state) => state.copyWith(
      enable: data['enable'] == true,
      acceptList: apps.toSet().toList(),
    ),
  );
  _updateRules(
    ref,
    (rules) => rules.copyWith(
      shared: imported.shared,
      perApp: {
        for (final entry in imported.perApp.entries)
          _localPath(entry.key, home).toLowerCase(): entry.value,
      },
      folders: [for (final folder in imported.folders) _rehomed(folder, home)],
      publishers: imported.publishers,
    ),
  );
  final killSwitch = ref.read(appRoutingRulesProvider).killSwitch;
  context.showNotifier(
    killSwitch
        ? t(
            'Список импортирован. Обновите kill switch под новый список.',
            'The list was imported. Update the kill switch for it.',
          )
        : t('Список импортирован', 'The list was imported'),
  );
}
