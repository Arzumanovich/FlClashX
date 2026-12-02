# Выпуск iOS-сборки в TestFlight

Сборку в TestFlight загружает GitHub Actions, workflow `testflight-ios`. Сборка идёт в аккаунт Романа (команда `326ZXBX5D9`, приложение FlClashX, bundle id `com.romanoganesyan.flclashx`). Ни Мак, ни Роман для этого не нужны.

## Как выпустить новую версию

1. Подними версию в `pubspec.yaml`, например `version: 0.6.0+1`. Номер сборки после `+` ставить не нужно: workflow сам подставит время в UTC (`202612011530`). Он каждый раз больше предыдущего, как и требует TestFlight.
2. Закоммить и запушь в ветку с iOS-кодом (сейчас это `ios-port`).
3. Поставь тег и запушь его:
   ```sh
   git tag ios-v0.6.0
   git push origin ios-v0.6.0
   ```
   Можно и без тега: Actions → `testflight-ios` → Run workflow, выбрать ветку и включить `upload`. Без `upload` сборка только подписывается и в TestFlight не уходит: так удобно проверить подпись.
4. Сборка с загрузкой идёт 30–60 минут. Потом Apple обрабатывает билд ещё 10–30 минут. После этого он сам появится в TestFlight у группы «Family», и всем её тестировщикам придёт уведомление.

Если версия в `pubspec.yaml` не менялась, TestFlight примет билд как новую сборку той же версии. Так тоже можно.

## Если что-то сломалось

| Ошибка | Что делать |
|---|---|
| `Secret … is not set` | В Settings → Secrets and variables → Actions не хватает секрета, см. список ниже. |
| `No profiles for …`, `doesn't include the … entitlement` | Профиль устарел или не тот: попроси Романа перевыпустить профили и обновить `IOS_PROFILE_*`. |
| `certificate has expired` | Сертификат живёт год. Нужен новый `.p12` в `IOS_DIST_CERT_P12`. |
| `Authentication failed` / 401 | API-ключ отозван или неверный: нужно обновить `ASC_*`. |
| Ошибка на шаге Build | Это код, а не подпись: смотри лог, как в `build-ios`. |

Расширение виджетов (`com.romanoganesyan.flclashx.Widgets`) в TestFlight пока не входит (`FLCLASH_WIDGETS: '0'`): для него нужен свой App ID с той же App Group и профиль. Когда Роман их сделает, профиль нужно добавить в секреты и в `testflight.sh`, а флаг поставить в `'1'`.

## Секреты и переменные

Секреты (Settings → Secrets and variables → Actions → Secrets):

- `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8` — ключ App Store Connect API, `.p8` в base64.
- `IOS_DIST_CERT_P12`, `IOS_DIST_CERT_PASSWORD` — сертификат Apple Distribution в `.p12` (base64) и пароль от него.
- `IOS_PROFILE_APP`, `IOS_PROFILE_TUNNEL` — App Store профили для `com.romanoganesyan.flclashx` и `com.romanoganesyan.flclashx.PacketTunnel` (base64).

Переменные (вкладка Variables, необязательны): `IOS_BUNDLE_ID` и `IOS_TEAM_ID`, если приложение когда-нибудь переедет в другой аккаунт.

Ключ и сертификат принадлежат аккаунту Романа. Не копируй их никуда за пределы этого репозитория.

## Как это устроено

Шаги сборки те же, что в `build-ios`: Go-ядро, Rust, `flutter build ios --no-codesign`. Потом `ios/scripts/testflight.sh` кладёт сертификат во временную связку ключей, ставит профили и собирает `.xcarchive`. Затем `xcodebuild -exportArchive` подписывает приложение и расширение и через API-ключ загружает их в App Store Connect.

Подписанную сборку без загрузки можно получить локально на Маке, если выставить переменные из списка выше и запустить:

```sh
UPLOAD=0 ios/scripts/testflight.sh build/ios/iphoneos/Runner.app
```
