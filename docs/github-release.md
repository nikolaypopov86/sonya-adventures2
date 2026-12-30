# Краткая инструкция: как подготовить релиз на GitHub

Короткий чек-лист для выпуска версии через [`.github/workflows/release.yml`](../.github/workflows/release.yml).
Подробности по конвейеру, подписи и smoke-тестам — в [release-build.md](release-build.md).

## 1. Подготовить версию

1. Обновить `internal/buildinfo.AppVersion` (единственный источник версии).
2. Синхронизировать маркеры (project.godot, export_presets.cfg, build_info.json и
   встроенная копия):
   ```bash
   tools/release.sh --bump
   ```
3. Прогнать проверки локально:
   ```bash
   bash tools/test.sh          # ALL CHECKS PASSED
   ```
   При желании — пробную сборку установщиков (нужны Docker и export templates 4.8):
   ```bash
   tools/release.sh --targets all --draft
   ```
4. Обновить `CHANGELOG.md` (раздел новой версии) и, при необходимости, `README.md`
   (текущая версия и таблица версий).
5. Закоммитить изменения и отправить в GitHub:
   ```bash
   git add -A && git commit -m "Подготовить релиз <версия>"
   git push
   ```

## 2. (Один раз) Настроить секреты подписи

GitHub → репозиторий → **Settings → Secrets and variables → Actions**.
Без секретов релиз тоже соберётся — артефакты будут неподписанными
(`"signed": false` в манифесте).

| Секрет | Для чего |
|---|---|
| `MACOS_SIGN_IDENTITY`, `MACOS_INSTALLER_IDENTITY`, `MACOS_TEAM_ID` | Developer ID Application/Installer |
| `MACOS_NOTARY_KEY_ID`, `MACOS_NOTARY_ISSUER_ID`, `MACOS_NOTARY_KEY` | нотаризация (App Store Connect API key) |
| `MACOS_CERT_P12_BASE64`, `MACOS_CERT_P12_PASSWORD`, `MACOS_KEYCHAIN_PASSWORD` | импорт сертификата в CI-keychain |
| `WINDOWS_CERT_PFX_BASE64`, `WINDOWS_CERT_PASSWORD`, `WINDOWS_TIMESTAMP_URL` | Authenticode для exe/MSI |
| `LINUX_GPG_KEY` | опциональная GPG-подпись AppImage/`.deb` |

Учтите: подписанные сборки без настроенных секретов при `require_signing=true`
завершатся ошибкой — это защита от случайного выпуска неподписанного релиза.

## 3. Запуск сборки

### Вариант А — тег (создаёт GitHub Release автоматически)

Тег должен совпадать с версией в `buildinfo.go` (`v<версия>`):

```bash
git tag v0.9.0
git push origin v0.9.0
```

Workflow `Release` запустится сам: `linux` (AppImage/`.deb` в Docker), `windows`
(MSI на `windows-latest`), `macos` (`.pkg/.dmg/.app.zip`), затем `publish` сведёт
манифест и создаст/обновит GitHub Release с файлами из `dist/<версия>/`.

### Вариант Б — вручную (release не создаётся, файлы — в артефактах запуска)

Actions → **Release** → **Run workflow**:
- `targets`: `all` (все платформы + манифест) или `linux,windows` / `macos`;
- `sign`: подписывать, если есть секреты;
- `require_signing`: падать, если подпись недоступна.

После завершения скачайте артефакт `sonya-adventures-release-<версия>` на странице
запуска. Для ручного запуска с частичным `targets` job `publish` пропускается —
готовые артефакты лежат в артефактах соответствующих job'ов (`linux`, `windows`,
`macos`).

## 4. Проверить результат

На странице GitHub Release (или в артефактах) должны быть:

- `sonya-adventures-<v>-windows-x86_64.msi`
- `sonya-adventures-<v>-macos-universal.pkg`, `...dmg`, `...app.zip`
- `sonya-adventures-<v>-linux-x86_64.AppImage`, `...linux-amd64.deb`,
  `sonya-adventures-uninstall.sh`
- `SHA256SUMS`, `release-manifest.json` (+ `.asc` при GPG-подписи)

Быстрая проверка:

```bash
cd <скачанный каталог>
sha256sum -c SHA256SUMS            # macOS: shasum -a 256 -c SHA256SUMS
python3 -m json.tool release-manifest.json | head -40
```

В `release-manifest.json` смотрим `version`, `signing.all_signed`,
`unsigned_artifacts`, `notarized` у macOS-артефактов и `icon_source.sha256`
(должен совпадать с `paw.png`). Если подпись/нотаризация не выполнялась — это
явно указано в манифесте и тексте предупреждений в логе job'а.

## 5. Если что-то пошло не так

- **Упал `publish`: «signing is required but these artifacts are unsigned»** —
  не настроены секреты или подпись не удалась; уберите `require_signing` или
  добавьте секреты.
- **`version: ERROR: ... out of sync`** — запустите `tools/release.sh --bump` и
  закоммитьте изменения, затем повторите тег/запуск.
- **Windows job: WiX/rcedit не найден** — workflow сам ставит WiX 5.0.2
  (`dotnet tool`) и rcedit; проверьте лог шага установки и доступность сети.
- **macOS job: export templates** — workflow скачивает Godot 4.8 и шаблоны;
  проверьте лог шага «Install Godot and export templates».
- **Job `macos` не получает hosted-раннер** («The job was not acquired by Runner
  of type hosted…»): GitHub периодически не выделяет macOS-раннеры. Workflow по
  умолчанию использует **self-hosted** раннер репозитория (labels `self-hosted`,
  `macOS`, `ARM64`). Он должен быть запущен (`~/actions-runner/run.sh`), иначе job
  ждёт. Зарегистрировать: Settings → Actions → Runners → New self-hosted runner
  (macOS), `./config.sh --url https://github.com/<owner>/<repo> --token <T>`,
  `./run.sh`; на Mac нужны Go 1.27.5, Godot 4.8 с export templates, Xcode CLT и
  Python 3. Чтобы использовать GitHub-hosted, задайте переменную репозитория
  `MACOS_RUNNER=macos-15-intel` (или `macos-26`).
- **Тег уже указывает на старый коммит** — удалите тег (`git tag -d vX.Y.Z`,
  `git push origin :refs/tags/vX.Y.Z`) и создайте заново после исправления.

Полный troubleshooting — в [release-build.md](release-build.md) §15.
