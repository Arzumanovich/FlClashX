import 'dart:convert';
import 'dart:io';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' show basenameWithoutExtension, dirname;

/// Windows app routing: only the chosen applications, and every process they
/// start, go through the proxy; everything else connects directly. The list
/// lives in the access control settings Android uses (its accept list), and the
/// Core turns it into the config's first rule (core/app_routing.go).
class AppRoutingView extends ConsumerWidget {
  const AppRoutingView({super.key});

  static String text(BuildContext context, String ru, String en) =>
      Localizations.localeOf(context).languageCode == 'ru' ? ru : en;

  void _update(WidgetRef ref, AccessControlProps Function(AccessControlProps) change) {
    ref.read(vpnSettingProvider.notifier).update(
      (state) => state.copyWith(
        accessControlProps: change(
          state.accessControlProps.copyWith(
            mode: AccessControlMode.acceptSelected,
          ),
        ),
      ),
    );
  }

  void _add(WidgetRef ref, Iterable<String> paths) {
    _update(ref, (state) {
      final known = state.acceptList.map((item) => item.toLowerCase()).toSet();
      return state.copyWith(
        acceptList: [
          ...state.acceptList,
          for (final path in paths)
            if (known.add(path.toLowerCase())) path,
        ],
      );
    });
  }

  Future<void> _pickExecutable(BuildContext context, WidgetRef ref) async {
    final file = await picker.pickerFile();
    final path = file?.path;
    if (path == null) {
      return;
    }
    if (!path.toLowerCase().endsWith('.exe')) {
      if (context.mounted) {
        context.showNotifier(
          text(context, 'Выберите файл .exe', 'Choose an .exe file'),
          level: MessageLevel.error,
        );
      }
      return;
    }
    _add(ref, [path]);
  }

  Future<void> _pickRunning(BuildContext context, WidgetRef ref) async {
    final selected = ref.read(
      vpnSettingProvider.select((state) => state.accessControlProps.acceptList),
    );
    final picked = await showDialog<List<String>>(
      context: context,
      builder: (_) => _RunningAppsDialog(
        exclude: selected.map((item) => item.toLowerCase()).toSet(),
      ),
    );
    if (picked != null && picked.isNotEmpty) {
      _add(ref, picked);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final access = ref.watch(
      vpnSettingProvider.select((state) => state.accessControlProps),
    );
    final apps = access.acceptList;
    return CommonScaffold(
      title: text(context, 'Приложения через VPN', 'Apps through VPN'),
      iconActions: [
        IconButtonData(
          glyph: AppGlyphs.appsList,
          tooltip: text(context, 'Из запущенных', 'From running apps'),
          onPressed: () => _pickRunning(context, ref),
        ),
        IconButtonData(
          glyph: AppGlyphs.add,
          tooltip: text(context, 'Выбрать .exe', 'Choose an .exe'),
          onPressed: () => _pickExecutable(context, ref),
        ),
      ],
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
                ListItem.toggle(
                  title: Text(
                    text(
                      context,
                      'Только выбранные приложения',
                      'Only the chosen apps',
                    ),
                  ),
                  subtitle: Text(
                    text(
                      context,
                      'Остальные приложения подключаются напрямую. Лучше всего работает в режиме TUN.',
                      'Every other app connects directly. Works best in TUN mode.',
                    ),
                  ),
                  value: access.enable,
                  onChanged: (value) =>
                      _update(ref, (state) => state.copyWith(enable: value)),
                ),
              ],
            ),
            if (apps.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 48),
                child: NullStatus(
                  label: text(context, 'Нет приложений', 'No apps'),
                  description: text(
                    context,
                    'Добавьте приложение из запущенных или выберите его .exe. Его дочерние процессы и программы из его папки тоже пойдут через VPN.',
                    'Add a running app or choose its .exe. The processes it starts and the programs in its folder go through the VPN too.',
                  ),
                ),
              )
            else
              generateSection(
                title: text(context, 'Через VPN', 'Through VPN'),
                items: [
                  for (final path in apps)
                    ListItem(
                      leading: const GlyphIcon(AppGlyphs.appsList),
                      title: Text(
                        basenameWithoutExtension(path),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        path,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: IconButton(
                        tooltip: text(context, 'Убрать', 'Remove'),
                        icon: const GlyphIcon(AppGlyphs.remove),
                        onPressed: () => _update(
                          ref,
                          (state) => state.copyWith(
                            acceptList: [
                              for (final item in state.acceptList)
                                if (item != path) item,
                            ],
                          ),
                        ),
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

class _RunningAppsDialog extends StatefulWidget {
  final Set<String> exclude;

  const _RunningAppsDialog({required this.exclude});

  @override
  State<_RunningAppsDialog> createState() => _RunningAppsDialogState();
}

class _RunningAppsDialogState extends State<_RunningAppsDialog> {
  late final Future<List<String>> _running = _runningExecutables();
  final Set<String> _selected = {};

  /// Every running program's executable, minus Windows itself and this app.
  Future<List<String>> _runningExecutables() async {
    final result = await Process.run('powershell.exe', [
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      '[Console]::OutputEncoding = [Text.Encoding]::UTF8; '
          'Get-Process | Where-Object { \$_.Path } | '
          'Select-Object -ExpandProperty Path -Unique',
    ], stdoutEncoding: utf8);
    if (result.exitCode != 0) {
      return const [];
    }
    final systemRoot = (Platform.environment['SystemRoot'] ?? r'C:\Windows')
        .toLowerCase();
    final ownFolder = dirname(Platform.resolvedExecutable).toLowerCase();
    final seen = <String>{};
    final paths = <String>[
      for (final line in LineSplitter.split(result.stdout as String))
        if (line.trim() case final path when path.isNotEmpty)
          if (!path.toLowerCase().startsWith(systemRoot) &&
              !path.toLowerCase().startsWith(ownFolder) &&
              !widget.exclude.contains(path.toLowerCase()) &&
              seen.add(path.toLowerCase()))
            path,
    ];
    paths.sort(
      (a, b) => basenameWithoutExtension(
        a,
      ).toLowerCase().compareTo(basenameWithoutExtension(b).toLowerCase()),
    );
    return paths;
  }

  @override
  Widget build(BuildContext context) {
    String text(String ru, String en) => AppRoutingView.text(context, ru, en);
    return AlertDialog(
      title: Text(text('Запущенные приложения', 'Running apps')),
      content: SizedBox(
        width: 480,
        height: 420,
        child: FutureBuilder<List<String>>(
          future: _running,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            final paths = snapshot.data ?? const [];
            if (paths.isEmpty) {
              return Center(
                child: Text(text('Ничего не найдено', 'Nothing found')),
              );
            }
            return ListView.builder(
              itemCount: paths.length,
              itemBuilder: (context, index) {
                final path = paths[index];
                return ListItem.checkbox(
                  title: Text(
                    basenameWithoutExtension(path),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    path,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  value: _selected.contains(path),
                  onChanged: (value) => setState(() {
                    if (value == true) {
                      _selected.add(path);
                    } else {
                      _selected.remove(path);
                    }
                  }),
                );
              },
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(text('Отмена', 'Cancel')),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_selected.toList()),
          child: Text(text('Добавить', 'Add')),
        ),
      ],
    );
  }
}
