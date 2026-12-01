import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/app_routing_rules.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/views/app_routing_detail.dart';
import 'package:fl_clash/views/app_routing_extras.dart';
import 'package:fl_clash/views/app_routing_processes.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' show basenameWithoutExtension;

/// Windows app routing: only the chosen applications, and every process they
/// start, go through the proxy; everything else connects directly. The list
/// lives in the access control settings Android uses (its accept list), and the
/// Core turns it into the config's first rule (core/app_routing.go).

String appRoutingText(BuildContext context, String ru, String en) =>
    Localizations.localeOf(context).languageCode == 'ru' ? ru : en;

String appRoutingTitle(BuildContext context) =>
    appRoutingText(context, 'Приложения через VPN', 'Apps through VPN');

void updateAppRouting(
  WidgetRef ref,
  AccessControlProps Function(AccessControlProps) change,
) {
  ref
      .read(vpnSettingProvider.notifier)
      .update(
        (state) => state.copyWith(
          accessControlProps: change(
            state.accessControlProps.copyWith(
              mode: AccessControlMode.acceptSelected,
            ),
          ),
        ),
      );
}

void addRoutedApps(WidgetRef ref, Iterable<String> paths) {
  updateAppRouting(ref, (state) {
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

void removeRoutedApp(WidgetRef ref, String path) {
  updateAppRouting(
    ref,
    (state) => state.copyWith(
      acceptList: [
        for (final item in state.acceptList)
          if (item != path) item,
      ],
    ),
  );
}

Future<void> pickRoutedExecutable(BuildContext context, WidgetRef ref) async {
  final file = await picker.pickerFile();
  final path = file?.path;
  if (path == null) {
    return;
  }
  if (!path.toLowerCase().endsWith('.exe')) {
    if (context.mounted) {
      context.showNotifier(
        appRoutingText(context, 'Выберите файл .exe', 'Choose an .exe file'),
        level: MessageLevel.error,
      );
    }
    return;
  }
  addRoutedApps(ref, [path]);
}

Future<void> pickRunningApps(BuildContext context, WidgetRef ref) async {
  final selected = ref.read(
    vpnSettingProvider.select((state) => state.accessControlProps.acceptList),
  );
  final picked = await showDialog<List<String>>(
    context: context,
    builder: (_) => RunningAppsDialog(
      selected: selected.map((item) => item.toLowerCase()).toSet(),
    ),
  );
  if (picked != null && picked.isNotEmpty) {
    addRoutedApps(ref, picked);
  }
}

class AppRoutingView extends ConsumerWidget {
  const AppRoutingView({super.key});

  static String text(BuildContext context, String ru, String en) =>
      appRoutingText(context, ru, en);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final access = ref.watch(
      vpnSettingProvider.select((state) => state.accessControlProps),
    );
    final apps = access.acceptList;
    final rules = ref.watch(appRoutingRulesProvider);
    return CommonScaffold(
      title: appRoutingTitle(context),
      iconActions: [
        IconButtonData(
          glyph: AppGlyphs.appsList,
          tooltip: text(context, 'Из запущенных', 'From running apps'),
          onPressed: () => pickRunningApps(context, ref),
        ),
        IconButtonData(
          glyph: AppGlyphs.add,
          tooltip: text(context, 'Выбрать .exe', 'Choose an .exe'),
          onPressed: () => pickRoutedExecutable(context, ref),
        ),
        IconButtonData(
          glyph: AppGlyphs.importFile,
          tooltip: text(context, 'Импорт списка', 'Import the list'),
          onPressed: () => importAppRouting(context, ref),
        ),
        IconButtonData(
          glyph: AppGlyphs.export,
          tooltip: text(context, 'Экспорт списка', 'Export the list'),
          onPressed: () => exportAppRouting(context, ref),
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
                      'Остальные приложения подключаются напрямую. '
                          'Лучше всего работает в режиме TUN.',
                      'Every other app connects directly. '
                          'Works best in TUN mode.',
                    ),
                  ),
                  value: access.enable,
                  onChanged: (value) => updateAppRouting(
                    ref,
                    (state) => state.copyWith(enable: value),
                  ),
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
                    'Добавьте приложение из запущенных или выберите его .exe. '
                        'Его дочерние процессы и программы из его папки '
                        'тоже пойдут через VPN.',
                    'Add a running app or choose its .exe. The processes it '
                        'starts and the programs in its folder go through '
                        'the VPN too.',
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
                      onTap: () => BaseNavigator.push(
                        context,
                        AppRoutingAppView(path: path),
                      ),
                      title: Text(
                        basenameWithoutExtension(path),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        rules.of(path).isEmpty
                            ? path
                            : '${text(context, 'Напрямую', 'Direct')}: '
                                  '${rules.of(path).join(', ')}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: IconButton(
                        tooltip: text(context, 'Убрать', 'Remove'),
                        icon: const GlyphIcon(AppGlyphs.remove),
                        onPressed: () => removeRoutedApp(ref, path),
                      ),
                    ),
                ],
              ),
            appRoutingPatternsSection(context, ref),
            const AppRoutingKillSwitchSection(),
            generateSection(
              title: text(
                context,
                'Исключения для всех приложений',
                'Exceptions for every app',
              ),
              items: [
                AppRoutingExceptionsEditor(
                  values: rules.shared,
                  onChanged: (values) => ref
                      .read(appRoutingRulesProvider.notifier)
                      .update((rules) => rules.withShared(values)),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
