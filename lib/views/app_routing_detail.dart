import 'dart:async';
import 'dart:io';

import 'package:fl_clash/core/core.dart';
import 'package:fl_clash/providers/app_routing_names.dart';
import 'package:fl_clash/providers/app_routing_rules.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/views/app_routing.dart';
import 'package:fl_clash/views/app_routing_extras.dart';
import 'package:fl_clash/views/app_routing_processes.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

/// Exceptions as chips, a field to type one, and the presets.
class AppRoutingExceptionsEditor extends StatefulWidget {
  const AppRoutingExceptionsEditor({
    super.key,
    required this.values,
    required this.onChanged,
  });

  final List<String> values;
  final ValueChanged<List<String>> onChanged;

  @override
  State<AppRoutingExceptionsEditor> createState() =>
      _AppRoutingExceptionsEditorState();
}

class _AppRoutingExceptionsEditorState
    extends State<AppRoutingExceptionsEditor> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _add(Iterable<String> values) {
    final known = widget.values.map((value) => value.toLowerCase()).toSet();
    final added = [
      for (final value in values.expand(
        (value) => value.split(RegExp(r'[\s,;]+')),
      ))
        if (value.trim() case final item when item.isNotEmpty)
          if (known.add(item.toLowerCase())) item,
    ];
    if (added.isNotEmpty) {
      widget.onChanged([...widget.values, ...added]);
    }
  }

  @override
  Widget build(BuildContext context) {
    String t(String ru, String en) => appRoutingText(context, ru, en);
    final colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.values.isNotEmpty) ...[
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final value in widget.values)
                  InputChip(
                    label: Text(value),
                    visualDensity: VisualDensity.compact,
                    onDeleted: () => widget.onChanged([
                      for (final item in widget.values)
                        if (item != value) item,
                    ]),
                  ),
              ],
            ),
            const SizedBox(height: 12),
          ],
          TextField(
            controller: _controller,
            decoration: InputDecoration(
              isDense: true,
              border: const OutlineInputBorder(),
              hintText: t(
                '.ru, vk.com, keyword:sber, geoip:RU, 10.0.0.0/8',
                '.ru, vk.com, keyword:sber, geoip:RU, 10.0.0.0/8',
              ),
              suffixIcon: IconButton(
                tooltip: t('Добавить', 'Add'),
                icon: const GlyphIcon(AppGlyphs.add),
                onPressed: () {
                  _add([_controller.text]);
                  _controller.clear();
                },
              ),
            ),
            onSubmitted: (value) {
              _add([value]);
              _controller.clear();
            },
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final preset in appRoutingPresets)
                ActionChip(
                  avatar: const GlyphIcon(AppGlyphs.add, size: 16),
                  label: Text(t(preset.ru, preset.en)),
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _add(preset.values),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            t(
              'Эти адреса открываются напрямую, мимо VPN. Домен включает '
                  'поддомены: vk.com — это и m.vk.com.',
              'These go directly, past the VPN. A domain covers its '
                  'subdomains: vk.com includes m.vk.com.',
            ),
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// The folder whose programs the Core counts as the app's own: as in
/// core/app_routing_windows.go (helperFolder), or null when it is shared.
String? appRoutingFolderOf(String path) {
  var dir = p.dirname(path);
  if (RegExp(
    r'^(app-)?v?\d+(\.\d+)+$',
    caseSensitive: false,
  ).hasMatch(p.basename(dir))) {
    dir = p.dirname(dir);
  }
  final lower = p.normalize(dir).toLowerCase();
  final env = Platform.environment;
  final home = env['USERPROFILE'] ?? '';
  final shared = [
    env['ProgramFiles'],
    env['ProgramFiles(x86)'],
    env['ProgramData'],
    env['LOCALAPPDATA'],
    env['APPDATA'],
    if (env['LOCALAPPDATA'] case final local?) ...[
      p.join(local, 'Programs'),
      p.join(local, 'Temp'),
    ],
    home,
    p.join(home, 'Desktop'),
    p.join(home, 'Downloads'),
    p.join(home, 'Documents'),
  ];
  final systemRoot = (env['SystemRoot'] ?? '').toLowerCase();
  final root = p.rootPrefix(lower);
  if (lower == root ||
      lower == root.replaceAll(RegExp(r'[\\/]$'), '') ||
      shared.any(
        (folder) =>
            folder != null &&
            folder.isNotEmpty &&
            p.normalize(folder).toLowerCase() == lower,
      ) ||
      (systemRoot.isNotEmpty &&
          (lower == systemRoot || lower.startsWith('$systemRoot\\')))) {
    return null;
  }
  return dir;
}

typedef _Match = ({String path, String reason, int connections});

/// One chosen app: its own exceptions, the processes the Core already sends
/// its way, and the ones that may belong to it but slip past.
class AppRoutingAppView extends ConsumerStatefulWidget {
  const AppRoutingAppView({super.key, required this.path});

  final String path;

  @override
  ConsumerState<AppRoutingAppView> createState() => _AppRoutingAppViewState();
}

class _AppRoutingAppViewState extends ConsumerState<AppRoutingAppView> {
  Timer? _timer;
  List<_Match> _matches = const [];
  List<String> _folderPrograms = const [];
  List<RunningExecutable>? _candidates;
  bool _searching = false;

  String get _name => p.basename(widget.path).toLowerCase();

  @override
  void initState() {
    super.initState();
    unawaited(_refreshMatches());
    _timer = Timer.periodic(
      const Duration(seconds: 3),
      (_) => unawaited(_refreshMatches()),
    );
    unawaited(_listFolder());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _refreshMatches() async {
    List<Map<String, Object?>> raw;
    try {
      raw = await coreController.getAppRoutingMatches();
    } catch (_) {
      return;
    }
    final matches = <_Match>[
      for (final item in raw)
        if ('${item['app']}'.toLowerCase() == _name)
          (
            path: '${item['path'] ?? ''}',
            reason: '${item['reason'] ?? ''}',
            connections: (item['connections'] as num?)?.toInt() ?? 0,
          ),
    ];
    if (mounted) {
      setState(() => _matches = matches);
    }
  }

  /// The programs the folder rule covers, whether running or not.
  Future<void> _listFolder() async {
    final folder = appRoutingFolderOf(widget.path);
    if (folder == null) {
      return;
    }
    final programs = <String>[];
    try {
      await for (final entity in Directory(
        folder,
      ).list(recursive: true, followLinks: false)) {
        if (entity is File && entity.path.toLowerCase().endsWith('.exe')) {
          programs.add(entity.path);
          if (programs.length >= 200) {
            break;
          }
        }
      }
    } catch (_) {
      // A folder that cannot be read leaves the list short.
    }
    programs.sort(
      (a, b) =>
          p.basename(a).toLowerCase().compareTo(p.basename(b).toLowerCase()),
    );
    if (mounted) {
      setState(() => _folderPrograms = programs);
    }
  }

  /// Running programs from the same publisher that neither run from the
  /// app's folder nor were started by it: services, updaters and agents
  /// that Windows starts on their own.
  Future<void> _findCandidates(Set<String> chosen) async {
    setState(() => _searching = true);
    try {
      final running = await loadRunningExecutables();
      final lowerPath = widget.path.toLowerCase();
      final app = running
          .where((item) => item.path.toLowerCase() == lowerPath)
          .firstOrNull;
      final company = app?.company.trim().toLowerCase() ?? '';
      final folder = appRoutingFolderOf(widget.path)?.toLowerCase();
      final matched = _matches.map((match) => match.path.toLowerCase()).toSet();
      final name = p.basenameWithoutExtension(widget.path).toLowerCase();
      bool related(RunningExecutable item) {
        final itemCompany = item.company.trim().toLowerCase();
        final sameCompany =
            company.isNotEmpty &&
            !_genericCompanies.contains(company) &&
            itemCompany == company;
        final namedAfter =
            name.length >= 4 &&
            (item.path.toLowerCase().contains(name) ||
                item.title.toLowerCase().contains(name));
        return sameCompany || namedAfter;
      }

      final candidates = [
        for (final item in running)
          if (item.path.toLowerCase() != lowerPath &&
              !chosen.contains(item.path.toLowerCase()) &&
              !matched.contains(item.path.toLowerCase()) &&
              (folder == null ||
                  !item.path.toLowerCase().startsWith('$folder\\')) &&
              related(item))
            item,
      ];
      if (mounted) {
        setState(() => _candidates = candidates);
      }
    } finally {
      if (mounted) {
        setState(() => _searching = false);
      }
    }
  }

  String _reasonText(String reason) => switch (reason) {
    'self' => appRoutingText(context, 'само приложение', 'the app itself'),
    'child' => appRoutingText(
      context,
      'запущен приложением',
      'started by the app',
    ),
    'folder' => appRoutingText(
      context,
      'из папки приложения',
      'from the app folder',
    ),
    _ => reason,
  };

  @override
  Widget build(BuildContext context) {
    String t(String ru, String en) => appRoutingText(context, ru, en);
    final rules = ref.watch(appRoutingRulesProvider);
    final chosen = ref
        .watch(
          vpnSettingProvider.select(
            (state) => state.accessControlProps.acceptList,
          ),
        )
        .map((item) => item.toLowerCase())
        .toSet();
    final folder = appRoutingFolderOf(widget.path);
    final candidates = _candidates;
    final infos = ref.watch(appProgramInfoProvider);
    ref.read(appProgramInfoProvider.notifier).request([
      widget.path,
      for (final match in _matches) match.path,
    ]);
    return CommonScaffold(
      title: appDisplayName(widget.path, infos[widget.path]),
      body: AppBarClearance(
        child: ListView(
          padding: EdgeInsets.only(
            left: 16,
            right: 16,
            top: context.contentTopPadding,
            bottom: 32 + context.bottomInset,
          ),
          children: [
            generateSection(
              items: [
                ListItem(
                  leading: const GlyphIcon(AppGlyphs.appsList),
                  title: Text(p.basename(widget.path)),
                  subtitle: Text(widget.path),
                ),
              ],
            ),
            AppExitCheck(path: widget.path),
            generateSection(
              title: t(
                'Исключения для этого приложения',
                'Exceptions for this app',
              ),
              items: [
                AppRoutingExceptionsEditor(
                  values: rules.of(widget.path),
                  onChanged: (values) => ref
                      .read(appRoutingRulesProvider.notifier)
                      .update((rules) => rules.withApp(widget.path, values)),
                ),
              ],
            ),
            generateSection(
              title: t('Уже идут через VPN', 'Already through the VPN'),
              items: [
                if (_matches.isEmpty)
                  ListItem(
                    title: Text(
                      t(
                        'Пока ничего: запустите приложение при включённом '
                            'режиме, и здесь появятся все его процессы',
                        'Nothing yet: start the app with routing on and '
                            'its processes show up here',
                      ),
                    ),
                  )
                else
                  for (final match in _matches)
                    ListItem(
                      title: Text(
                        appDisplayName(match.path, infos[match.path]),
                      ),
                      subtitle: Text(
                        '${_reasonText(match.reason)} · '
                        '${t('соединений', 'connections')}: '
                        '${match.connections}\n${match.path}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
              ],
            ),
            generateSection(
              title: t('Папка приложения', 'App folder'),
              items: [
                ListItem(
                  title: Text(
                    folder == null
                        ? t(
                            'Общая папка: по ней процессы не подбираются',
                            'A shared folder: it brings in no processes',
                          )
                        : t(
                            'Все программы отсюда идут через VPN '
                                '(${_folderPrograms.length})',
                            'Every program here goes through the VPN '
                                '(${_folderPrograms.length})',
                          ),
                  ),
                  subtitle: folder == null
                      ? null
                      : Text(
                          [
                            folder,
                            ..._folderPrograms
                                .take(12)
                                .map(
                                  (path) =>
                                      '• ${p.relative(path, from: folder)}',
                                ),
                            if (_folderPrograms.length > 12) '…',
                          ].join('\n'),
                        ),
                ),
              ],
            ),
            generateSection(
              title: t('Возможно связаны', 'May belong to it'),
              items: [
                ListItem(
                  title: Text(
                    t(
                      'Службы и агенты того же издателя, которые Windows '
                          'запускает отдельно: их стоит добавить',
                      'Services and agents from the same publisher that '
                          'Windows starts on their own: worth adding',
                    ),
                  ),
                  trailing: _searching
                      ? const SizedBox.square(
                          dimension: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : TextButton(
                          onPressed: () => _findCandidates(chosen),
                          child: Text(t('Найти', 'Find')),
                        ),
                ),
                if (candidates != null && candidates.isEmpty)
                  ListItem(
                    title: Text(t('Ничего не найдено', 'Nothing found')),
                  ),
                if (candidates != null)
                  for (final item in candidates)
                    ListItem(
                      title: Text(item.title),
                      subtitle: Text(
                        [
                          item.name,
                          if (item.company.isNotEmpty) item.company,
                          item.path,
                        ].join(' · '),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: chosen.contains(item.path.toLowerCase())
                          ? const GlyphIcon(AppGlyphs.check)
                          : IconButton(
                              tooltip: t('Добавить', 'Add'),
                              icon: const GlyphIcon(AppGlyphs.add),
                              onPressed: () => addRoutedApps(ref, [item.path]),
                            ),
                    ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Publishers too broad to tie two programs together.
const _genericCompanies = {
  'microsoft corporation',
  'microsoft',
  'google llc',
  'google inc.',
  'intel corporation',
  'nvidia corporation',
  'advanced micro devices, inc.',
};
