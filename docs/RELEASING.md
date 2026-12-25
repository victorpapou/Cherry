# Выпуск и автообновление (Sparkle 2)

Приложение обновляется через Sparkle 2. Сервер — GitHub Releases репозитория
`victorpapou/Cherry`:

- лента: `https://github.com/victorpapou/Cherry/releases/latest/download/appcast.xml`
- архив обновления: `Yatt-<версия>.zip` в том же релизе;
- первый установочный образ: `Yatt-<версия>.dmg`.

Developer ID нет: `.app` подписывается ad-hoc (`codesign --sign -`). Sparkle 2
это допускает — целостность архива подтверждает подпись EdDSA, а ad-hoc
подпись считается «code signed» на уровне `SecStaticCodeCheckValidity`.
В логе Sparkle при обновлении будет строка

```
Code signature of the new version doesn't match the old version: cdhash ...
```

Это **ожидаемо** для ad-hoc: designated requirement привязан к cdhash, который
меняется от сборки к сборке. Доверие держится на `SUPublicEDKey` в Info.plist и
EdDSA-подписи архива, а не на сертификате Apple.

## Что уже встроено

- `swift/Package.swift` — зависимость `sparkle-project/Sparkle` (от 2.6,
  зафиксирована в `swift/Package.resolved`), продукт `Sparkle` у `CherryApp`,
  rpath `@executable_path/../Frameworks`.
- `scripts/make_app.sh` — кладёт `Sparkle.framework` в
  `Yatt.app/Contents/Frameworks`, пишет в Info.plist:
  - `SUFeedURL` — лента выше;
  - `SUPublicEDKey` — публичный ключ EdDSA;
  - `SUEnableAutomaticChecks = YES`, `SUScheduledCheckInterval = 86400`;
  - `CFBundleShortVersionString` и растущий `CFBundleVersion`;
  - подписывает XPC-сервисы, `Autoupdate`, `Updater.app`, фреймворк и
    приложение (ad-hoc).
- `AppDelegate` — `SPUUpdater` с собственным драйвером `UpdateDriver` и пункт
  меню «Проверить обновления…» (`checkForUpdatesAction:`).
- Окно обновления — своё (`UpdatePanel.swift`), в форме шита справки: затемнение
  окна, матовое стекло, иконка по центру с заголовком под ней, капсулы внизу.
  Системный алерт Sparkle не используется. Те же состояния — проверка, новая версия,
  скачивание, распаковка, готово к установке, установка, «последняя версия»,
  ошибка.
- Настройки → «Общие» → «Приложение»: текущая версия (`0.2.2 (202)`) и кнопка
  «Проверить обновления…».
- `scripts/release.sh`, `scripts/make_dmg.sh`,
  `scripts/fetch_sparkle_tools.sh`.

## Один раз на машине разработчика

```bash
./scripts/fetch_sparkle_tools.sh       # tools/sparkle/bin (не в git)
./tools/sparkle/bin/generate_keys      # ключ уже создан; повторный запуск печатает публичный
```

Публичный ключ уже записан в `scripts/make_app.sh` как
`SPARKLE_PUBLIC_KEY`. Приватный ключ лежит в login Keychain и в git не попадает.

**Сделайте резервную копию приватного ключа.** Без Developer ID ротация ключа
для уже выпущенных версий невозможна: потеря ключа = невозможность выпускать
обновления, которые примут старые версии.

```bash
./tools/sparkle/bin/generate_keys -x ~/Documents/yatt-sparkle-private-key
# хранить вне репозитория; восстановление: generate_keys -f <файл>
```

`gh` должен быть авторизован (`gh auth login` или `GH_TOKEN`).

## Версии

`scripts/release.sh <версия>` передаёт в сборку:

- `CFBundleShortVersionString` — версия для людей (`0.2.2`);
- `CFBundleVersion` — целое `major*10000 + minor*100 + patch`
  (`0.2.2` → `202`). Оно обязано расти с каждым релизом: Sparkle сравнивает
  именно его.

## Выпуск

```bash
./scripts/release.sh 0.2.2
```

Скрипт:

1. собирает `dist/Yatt.app` версии `0.2.2` и `dist/Yatt-0.2.2.dmg`;
2. пакует `dist/Yatt-0.2.2.zip` (`ditto -c -k --keepParent`);
3. генерирует `dist/appcast.xml` с EdDSA-подписью и ссылкой
   `.../releases/download/v0.2.2/Yatt-0.2.2.zip`;
4. проверяет подпись архива через `sign_update --verify`;
5. делает GitHub Release `v0.2.2` с zip, dmg и appcast.xml.

После публикации `releases/latest/download/appcast.xml` начинает отдавать
новую ленту. Старые версии видят обновление при следующей проверке.

## Локальная приёмка (0.2.1 → 0.2.2)

```bash
# 0.2.1 в /Applications
YATT_VERSION=0.2.1 ./scripts/make_app.sh --install

# 0.2.2 + архив + локальная лента
YATT_VERSION=0.2.2 ./scripts/make_app.sh
ditto -c -k --sequesterRsrc --keepParent dist/Yatt.app dist/Yatt-0.2.2.zip
rm -rf dist/updates && mkdir -p dist/updates
cp dist/Yatt-0.2.2.zip dist/updates/
./tools/sparkle/bin/generate_appcast \
  --download-url-prefix "http://localhost:8000/" dist/updates
python3 -m http.server 8000 -d dist/updates

# временно направить 0.2.1 на локальную ленту
defaults write com.viktor.yatt SUFeedURL "http://localhost:8000/appcast.xml"
defaults delete com.viktor.yatt SULastCheckTime
```

Проверка окна: запустить 0.2.1 и выбрать «Проверить обновления…» (в настройках
или в меню приложения), либо
`YATT_CHECK_UPDATES_ON_LAUNCH=1 /Applications/Yatt.app/Contents/MacOS/Yatt`.
Должна появиться панель «Доступно обновление — Yatt 0.2.2 — у вас 0.2.1» с
кнопками «Позже» и «Установить».

Тихий путь без кликов (QA-хук): та же проверка плюс
`YATT_UPDATE_AUTO_INSTALL=1` — драйвер сам отвечает «Установить», как по
кнопке.

```bash
YATT_CHECK_UPDATES_ON_LAUNCH=1 YATT_UPDATE_AUTO_INSTALL=1 \
  /Applications/Yatt.app/Contents/MacOS/Yatt
```

Чтобы на скриншоте было состояние скачивания и готового к установке без
клика:

```bash
YATT_CHECK_UPDATES_ON_LAUNCH=1 YATT_UPDATE_SKIP_TO_DOWNLOADING=1 \
  /Applications/Yatt.app/Contents/MacOS/Yatt
YATT_CHECK_UPDATES_ON_LAUNCH=1 YATT_UPDATE_SKIP_TO_READY=1 \
  /Applications/Yatt.app/Contents/MacOS/Yatt
```

Тихая установка (тот же установщик, что и по кнопке):

```bash
defaults write com.viktor.yatt SUAutomaticallyUpdate -bool YES
defaults delete com.viktor.yatt SULastCheckTime
open /Applications/Yatt.app          # скачает и подготовит 0.2.2
osascript -e 'tell application "Yatt" to quit'   # установит при выходе
```

После запуска `/Applications/Yatt.app` должен быть `0.2.2`, задачи на месте.

Негативная проверка подписи: испортить байт, не ломая zip (например, время в
local header), и повторить тихую установку:

```bash
cp dist/Yatt-0.2.2.zip /tmp/Yatt-0.2.2.good.zip
printf 'X' | dd of=dist/Yatt-0.2.2.zip bs=1 seek=10 conv=notrunc
```

В логе — `EdDSA signature does not match`, версия остаётся 0.2.1. Вернуть файл:

```bash
cp /tmp/Yatt-0.2.2.good.zip dist/Yatt-0.2.2.zip
```

Повторная проверка на 0.2.2 (лента та же): выставить
`SULastCheckTime` на сейчас, запустить с `YATT_CHECK_UPDATES_ON_LAUNCH=1` —
должна быть панель «У вас последняя версия — Yatt 0.2.2 — самая новая версия»
с кнопкой «Понятно».

После тестов убрать локальные override:

```bash
defaults delete com.viktor.yatt SUFeedURL
defaults delete com.viktor.yatt SUAutomaticallyUpdate
defaults delete com.viktor.yatt SULastCheckTime
defaults delete com.viktor.yatt SUUpdateGroupIdentifier
rm -rf ~/Library/Caches/com.viktor.yatt/org.sparkle-project.Sparkle
```

## Логи

```bash
log show --last 10m --info --debug --style compact \
  --predicate 'subsystem == "org.sparkle-project.Sparkle"'
```

## Первая установка и Gatekeeper

`.dmg` без Developer ID не нотаризован. Первый запуск — правый клик по
`Yatt.app` → «Открыть», либо «Системные настройки → Конфиденциальность и
безопасность → Всё равно открыть». Дальше Sparkle ставит обновления сам;
если macOS 26+ всё же заблокирует замену приложения, это надо записать и
разбираться, а не отключать проверку подписи.

## Правила

- Приватный ключ — только Keychain (и офлайн-копия), никогда в git.
- `SUPublicEDKey` менять нельзя без плана ротации.
- Не отключать EdDSA-проверку и не публиковать неподписанные архивы.
- `CFBundleVersion` только растёт.
