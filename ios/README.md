# FlClashX для iOS

Порт на iOS использует тот же интерфейс на Flutter и то же Go-ядро (mihomo), что и Android.
Туннель поднимает Network Extension (`NEPacketTunnelProvider`).

## Как устроено

```
Flutter UI ──channels──▶ CorePlugin (Runner)
                           │  ядро приложения: парсинг, проверка конфигов, офлайн-вызовы
                           │  журнал состояния ──▶ App Group (journal.json, core/)
                           ▼
                 NETunnelProviderSession (сообщения)
                           ▼
                 PacketTunnelProvider (расширение)
                    ядро туннеля: quickSetup из журнала → utun fd → StartTun
```

- `CorePlugin.swift` отвечает на те же каналы `com.follow.clashx/service` и `/core`, что и Android `ServicePlugin`.
  Поэтому Dart-код почти не менялся: iOS идёт по пути `CoreLib`/`Service`.
- В приложении работает своё ядро, его домашняя папка лежит в песочнице приложения.
  Ядро расширения живёт в App Group (`core/`). Общих файлов и блокировок у них нет:
  iOS убивает приостановленное приложение, если оно держит блокировку файла в общем контейнере.
- Пока туннель подключён, вызовы времени выполнения (прокси, трафик, соединения, задержки) идут в расширение.
  `setupConfig`, `updateConfig`, `changeProxy` и переключатели логов уходят в оба ядра.
- Журнал (`journal.json`) позволяет расширению стартовать само: из Настроек iOS или через On Demand.
- События ядра расширение копит в очереди, приложение забирает их раз в 0,5 с.
- Ядру расширения задан лимит памяти 40 МБ: систему не устраивает расширение больше ~50 МБ.

## Функции iPhone

Страница «Инструменты → Функции iPhone», у каждой функции свой выключатель. Настройки лежат в App Group (`features.json`), их читают расширение туннеля и виджеты.

| Где | Что |
|---|---|
| `Shared/FlClashFeatures.swift` | настройки, статус туннеля (`status.json`), история выхода, сводка за день, уведомления |
| `PacketTunnel/TunnelMonitor.swift` | проверка пинга, запасная нода, автовыбор, проверка выхода, IPv6, сводка, уведомления |
| `core/device_guard.go` | правила ядра: блок DoH/DoT и телеметрии (`core/guard.json`, пишет приложение и расширение) |
| `Runner/IosFeatures.swift` | Face ID, Live Activity |
| `Widgets/` | виджет экрана блокировки, Live Activity, кнопки Пункта управления (iOS 18) |
| `lib/features/ios/` | страница настроек, блокировка Face ID, проверка при подключении |

Kill switch — `includeAllNetworks` в конфигурации VPN (локальная сеть исключена). Защита от утечек, kill switch и блок телеметрии применяются переподключением.

Виджеты — отдельное расширение `<bundle id>.Widgets`. Оно добавляется только с `FLCLASH_WIDGETS=1`: для подписанной сборки ему нужен свой App ID с той же App Group и свой профиль. `build-ios` (без подписи) собирает с виджетами.

## Сборка

Собирается на macOS с Xcode, Go и Flutter (версии как в `.github/workflows/build-ios.yaml`):

```sh
ios/scripts/build_core.sh                          # Go-ядро → ios/Frameworks/FlClashCore.xcframework
flutter pub get
flutter create --no-pub --platforms=ios --org com.follow --project-name fl_clash .
git checkout -- pubspec.lock .metadata && git clean -fq -- test/widget_test.dart
FLCLASH_BUNDLE_ID=com.example.flclashx ruby ios/scripts/configure_project.rb
flutter build ios --release --no-codesign
```

`flutter create` не трогает файлы, которые уже лежат в `ios/`.
`configure_project.rb` добавляет к сгенерированному проекту:

- таргет `PacketTunnel`,
- App Group,
- entitlements,
- регистрацию `CorePlugin`,
- URL-схемы.

Скрипт можно запускать повторно.

Без Мака используйте CI: workflow `build-ios` собирает неподписанный `.ipa`.
Он запускается на пуше в ветку `ios-port` или вручную; ручной запуск позволяет задать bundle id.

## Установка и подпись

| Аккаунт | Что работает |
|---|---|
| Бесплатный Apple ID (Sideloadly/AltStore) | Интерфейс, подписки, профили. **VPN не запустится:** бесплатная подпись не даёт entitlement Network Extension. Сборка живёт 7 дней. |
| Apple Developer ($99/год) | Всё, включая туннель. Нужны свои bundle id (`FLCLASH_BUNDLE_ID`) и App Group (`group.<bundle id>`) с включёнными Network Extensions и App Groups. |

## Отладка

Расширение пишет журнал в `tunnel.log` в App Group; файл обрезается после 256 КБ.
Ядро логирует как обычно: экран логов в приложении показывает логи ядра туннеля, пока тот подключён.

## Известные ограничения

- Нет раздельного туннелирования по приложениям: на iOS у VPN нет такого API.
- Профили, где rule-provider ссылается на локальный файл, работают в расширении, только если у провайдера есть URL.
  Расширение не видит файлы приложения и скачивает провайдеры само.
- Стек `gvisor` прожорлив по памяти; для расширения лучше `system` или `mixed`.
- Настройки VPN (маршруты, IPv6, DNS-перехват) применяются при следующем подключении.
- Выбранные прокси между запусками туннеля восстанавливаются из журнала, а не из `cache.db`.
