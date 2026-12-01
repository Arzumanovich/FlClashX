import 'package:fl_clash/providers/app_routing_features.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/views/app_routing.dart';
import 'package:fl_clash/views/app_routing_history.dart';
import 'package:fl_clash/views/hotkey.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

/// Every optional part of Windows app routing with its own switch.
class AppRoutingSettingsView extends ConsumerWidget {
  const AppRoutingSettingsView({super.key});

  static String title(BuildContext context) =>
      appRoutingText(context, 'Дополнительные функции', 'More features');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    String t(String ru, String en) => appRoutingText(context, ru, en);
    final features = ref.watch(appRoutingFeaturesProvider);
    final notifier = ref.read(appRoutingFeaturesProvider.notifier);

    Widget toggle(AppRoutingFeature feature, String title, String subtitle) =>
        ListItem.toggle(
          title: Text(title),
          subtitle: Text(subtitle),
          value: features[feature],
          onChanged: (value) => notifier.set(feature, value),
        );

    return CommonScaffold(
      title: title(context),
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
              title: t('Статус и проверки', 'Status and checks'),
              items: [
                toggle(
                  AppRoutingFeature.statusThroughVpn,
                  t('IP в «Статусе» через VPN', 'Status shows the VPN IP'),
                  t(
                    'Когда VPN включён, панель «Статус» и проверки сервисов '
                        'идут тем же путём, что выбранные приложения, и '
                        'показывают IP ноды, а не ваш.',
                    'With the VPN on, the status panel and service checks go '
                        'the chosen apps\' way and show the node\'s IP, not '
                        'yours.',
                  ),
                ),
                toggle(
                  AppRoutingFeature.activeNode,
                  t('Активная нода на главной', 'Active node on the dashboard'),
                  t(
                    'Карточка «Проверка VPN» показывает, через какую ноду '
                        'сейчас идут выбранные приложения.',
                    'The VPN check card shows the node the chosen apps go '
                        'through now.',
                  ),
                ),
                toggle(
                  AppRoutingFeature.connectCheck,
                  t('Проверка при подключении', 'Check on connect'),
                  t(
                    'IP, DNS, часовой пояс, язык и ответ STUN сверяются со '
                        'страной ноды. Несовпадения приходят уведомлением.',
                    'The IP, DNS, time zone, language and a STUN answer are '
                        'compared with the node\'s country. Mismatches come '
                        'as a notification.',
                  ),
                ),
                toggle(
                  AppRoutingFeature.scheduledCheck,
                  t('Проверка выхода по расписанию', 'Scheduled exit check'),
                  t(
                    'Раз в ${features.scheduleMinutes} мин, пока VPN '
                        'включён. Результаты пишутся в историю.',
                    'Every ${features.scheduleMinutes} min while the VPN is '
                        'on. Results go to the history.',
                  ),
                ),
                if (features[AppRoutingFeature.scheduledCheck])
                  ListItem.options(
                    title: Text(t('Интервал', 'Interval')),
                    options: const [15, 30, 60, 120, 240],
                    value:
                        [
                          15,
                          30,
                          60,
                          120,
                          240,
                        ].contains(features.scheduleMinutes)
                        ? features.scheduleMinutes
                        : 30,
                    textBuilder: (value) => t('$value мин', '$value min'),
                    onChanged: (value) => notifier.update(
                      (state) => state.copyWith(scheduleMinutes: value),
                    ),
                  ),
                toggle(
                  AppRoutingFeature.dailySummary,
                  t('Сводка за день', 'Daily summary'),
                  t(
                    'Куда ходили выбранные приложения и были ли выходы мимо '
                        'VPN. Без подсчёта трафика, хранится 7 дней.',
                    'Where the chosen apps went and whether any went around '
                        'the VPN. No traffic counts; kept for 7 days.',
                  ),
                ),
                ListItem.open(
                  leading: const GlyphIcon(AppGlyphs.clock),
                  title: Text(t('История и сводка', 'History and summary')),
                  widget: const AppRoutingHistoryView(),
                ),
              ],
            ),
            generateSection(
              title: t('Защита от утечек', 'Leak protection'),
              items: [
                toggle(
                  AppRoutingFeature.leakProtection,
                  t(
                    'DNS и WebRTC только через туннель',
                    'DNS and WebRTC through the tunnel only',
                  ),
                  t(
                    'UDP выбранных приложений (звонки, STUN) не уходит '
                        'напрямую по исключениям; публичные DNS-over-HTTPS '
                        '(8.8.8.8:443, 1.1.1.1 и др.) блокируются, и '
                        'приложения спрашивают DNS у FlClashX.',
                    'The chosen apps\' UDP (calls, STUN) never takes an '
                        'exception\'s direct route; public DNS over HTTPS '
                        '(8.8.8.8:443, 1.1.1.1 and others) is blocked, so the '
                        'apps ask FlClashX for DNS.',
                  ),
                ),
                toggle(
                  AppRoutingFeature.ipv6,
                  t(
                    'Отключать IPv6, если нода его не умеет',
                    'Block IPv6 when the node lacks it',
                  ),
                  t(
                    'При проверке нода опрашивается по IPv6; если ответа нет, '
                        'IPv6 выбранных приложений блокируется, и они сразу '
                        'идут по IPv4.',
                    'The check asks the node over IPv6; without an answer the '
                        'chosen apps\' IPv6 is blocked and they use IPv4 at '
                        'once.',
                  ),
                ),
                toggle(
                  AppRoutingFeature.blockTelemetry,
                  t(
                    'Блокировать телеметрию и рекламу',
                    'Block telemetry and ads',
                  ),
                  t(
                    'Только для выбранных приложений: аналитика, сбор '
                        'ошибок и рекламные домены (Sentry, Segment, '
                        'Google Analytics и др.).',
                    'For the chosen apps only: analytics, crash reporting '
                        'and ad domains (Sentry, Segment, Google Analytics '
                        'and others).',
                  ),
                ),
                toggle(
                  AppRoutingFeature.leakNotice,
                  t(
                    'Уведомлять о выходе мимо VPN',
                    'Notify of traffic around the VPN',
                  ),
                  t(
                    'Если выбранное приложение пошло напрямую по правилу '
                        'профиля (не по вашему исключению), приходит '
                        'уведомление.',
                    'When a chosen app goes direct by a profile rule (not '
                        'one of your exceptions), a notification comes.',
                  ),
                ),
              ],
            ),
            generateSection(
              title: t('Процессы и kill switch', 'Processes and kill switch'),
              items: [
                toggle(
                  AppRoutingFeature.relatedProcesses,
                  t(
                    'Дочерние и связанные процессы',
                    'Child and related processes',
                  ),
                  t(
                    'Через VPN идут процессы, запущенные выбранным '
                        'приложением, даже если запустивший их уже закрылся '
                        'или они лежат в другой папке, а также программы из '
                        'пакетов того же издателя в Microsoft Store (node.exe '
                        'Codex у ChatGPT).',
                    'Processes a chosen app started go through the VPN, even '
                        'when their launcher exited or they live elsewhere, '
                        'and so do programs from the same publisher\'s Store '
                        'packages (Codex\'s node.exe for ChatGPT).',
                  ),
                ),
                toggle(
                  AppRoutingFeature.killSwitchExpand,
                  t(
                    'Kill switch по папке и издателю',
                    'Kill switch by folder and publisher',
                  ),
                  t(
                    'Блокировка покрывает все программы из папки '
                        'приложения (и новую папку после обновления, как у '
                        'Discord app-x.y), шаблоны «папка» и «издатель», '
                        'дочерние процессы и пакеты Store. TCP и UDP.',
                    'The block covers every program in the app\'s folder '
                        '(and the new one after an update, like Discord\'s '
                        'app-x.y), the folder and publisher patterns, child '
                        'processes and Store packages. TCP and UDP.',
                  ),
                ),
                toggle(
                  AppRoutingFeature.killSwitchRestore,
                  t('Восстанавливать kill switch', 'Restore the kill switch'),
                  t(
                    'При запуске FlClashX и подключении правила '
                        'брандмауэра сверяются с нужными и пишутся заново. '
                        'Без прав администратора запрос UAC бывает только при '
                        'запуске.',
                    'On start and on connect the firewall rules are compared '
                        'with what they should be and written again. Without '
                        'administrator rights UAC asks only on start.',
                  ),
                ),
              ],
            ),
            generateSection(
              title: t('Под страну ноды', 'To the node\'s country'),
              items: [
                toggle(
                  AppRoutingFeature.timeZone,
                  t('Часовой пояс системы', 'System time zone'),
                  t(
                    'В Windows часовой пояс один на всю систему: пока VPN '
                        'включён, ставится пояс страны ноды, при отключении '
                        'возвращается прежний.',
                    'Windows keeps one time zone for the whole system: while '
                        'the VPN is on it is the node country\'s, and the old '
                        'one comes back on disconnect.',
                  ),
                ),
                toggle(
                  AppRoutingFeature.language,
                  t('Язык приложений', 'App language'),
                  t(
                    'Приложения на Chromium и Electron (Claude, ChatGPT, '
                        'Codex), которые FlClashX запускает сам (перезапуск, '
                        '«Запустить через VPN»), получают язык страны ноды '
                        '(--lang). Telegram берёт язык из своих настроек.',
                    'Chromium and Electron apps (Claude, ChatGPT, Codex) '
                        'FlClashX starts itself (restart, Run through VPN) get '
                        'the node country\'s language (--lang). Telegram keeps '
                        'its own setting.',
                  ),
                ),
              ],
            ),
            generateSection(
              title: t('Автоматизация', 'Automation'),
              items: [
                toggle(
                  AppRoutingFeature.autoConnect,
                  t('Автовключение VPN', 'Connect automatically'),
                  t(
                    'VPN включается, когда запускается выбранное приложение, '
                        'и выключается, когда все выбранные закрыты (если '
                        'включился сам).',
                    'The VPN connects when a chosen app starts and '
                        'disconnects once every chosen app is closed (when it '
                        'connected on its own).',
                  ),
                ),
                toggle(
                  AppRoutingFeature.restartOnNodeChange,
                  t('Перезапуск при смене ноды', 'Restart on a node change'),
                  t(
                    'Запущенные выбранные приложения закрываются и '
                        'открываются заново, чтобы не держать соединения '
                        'старой ноды. Несохранённое в них пропадёт.',
                    'Running chosen apps are closed and opened again so they '
                        'keep no connections of the old node. Anything '
                        'unsaved in them is lost.',
                  ),
                ),
                toggle(
                  AppRoutingFeature.failover,
                  t('Запасная нода', 'Backup node'),
                  t(
                    'Если нода дважды подряд не отвечает, группа '
                        'переключается на самую быструю из отвечающих. '
                        'Kill switch держит блок, пока связи нет.',
                    'When the node fails twice in a row, its group switches '
                        'to the fastest node that answers. The kill switch '
                        'keeps the block meanwhile.',
                  ),
                ),
                toggle(
                  AppRoutingFeature.autoSelectNode,
                  t('Автовыбор ноды по пингу', 'Pick the node by ping'),
                  t(
                    'При подключении и раз в 30 мин ноды группы '
                        'измеряются до сервисов выбранных приложений '
                        '(chatgpt.com, claude.ai, …), выбирается самая '
                        'быстрая, если она заметно лучше текущей.',
                    'On connect and every 30 min the group\'s nodes are '
                        'measured to the chosen apps\' services (chatgpt.com, '
                        'claude.ai, …) and the fastest is picked when clearly '
                        'better.',
                  ),
                ),
              ],
            ),
            generateSection(
              title: t('Удобство', 'Convenience'),
              items: [
                toggle(
                  AppRoutingFeature.launchNotice,
                  t('Уведомление при запуске', 'Notice on launch'),
                  t(
                    'Когда запускается выбранное приложение, приходит '
                        'уведомление, идёт ли оно через VPN и через какую '
                        'ноду. Значок на чужой иконке Windows ставить не '
                        'позволяет.',
                    'When a chosen app starts, a notification says whether '
                        'it goes through the VPN and which node. Windows does '
                        'not allow a badge on another app\'s icon.',
                  ),
                ),
                toggle(
                  AppRoutingFeature.explorerMenu,
                  t(
                    '«Запустить через VPN» в проводнике',
                    'Run through VPN in Explorer',
                  ),
                  t(
                    'Пункт в контекстном меню .exe и ярлыков: добавляет '
                        'программу в список, включает VPN и запускает её.',
                    'An entry in the context menu of .exe files and '
                        'shortcuts: adds the program, connects and starts it.',
                  ),
                ),
                toggle(
                  AppRoutingFeature.dragDrop,
                  t('Добавление перетаскиванием', 'Add by drag and drop'),
                  t(
                    'Перетащите .exe или ярлык на страницу «Приложения через '
                        'VPN».',
                    'Drop an .exe or a shortcut on the Apps through VPN page.',
                  ),
                ),
                ListItem.open(
                  leading: const GlyphIcon(AppGlyphs.keyboard),
                  title: Text(t('Горячая клавиша VPN', 'VPN hotkey')),
                  subtitle: Text(
                    t(
                      'Действие «Старт/Стоп» включает и выключает VPN. '
                          'Без назначенной клавиши выключено.',
                      'The start/stop action turns the VPN on and off. Off '
                          'while no key is set.',
                    ),
                  ),
                  widget: const HotKeyView(),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
