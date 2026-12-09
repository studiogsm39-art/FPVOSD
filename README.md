# FPV OSD

Нативное iOS-приложение с FPV OSD-интерфейсом для iPhone. Проект рассчитан на **iOS 15.0 и новее** и собирается через XcodeGen.

## Возможности

- Превью задней камеры в альбомной ориентации Landscape Right.
- HUD: искусственный горизонт, прицел, шкалы скорости и высоты.
- Телеметрия: GPS, гироскоп/акселерометр, барометр и батарея.
- Запись видео с камеры и сохранение в Фото (либо в «Файлы» при отсутствии доступа).
- Переключение цвета HUD и режим чистого экрана.

## Структура

```text
.
├── .github/
│   └── workflows/
│       └── build.yml
├── .gitignore
├── project.yml
├── README.md
└── Sources/
    ├── AppDelegate.swift
    ├── CameraManager.swift
    ├── FlightViewController.swift
    ├── HorizonView.swift
    ├── OSDView.swift
    ├── TapeView.swift
    └── TelemetryManager.swift
```

`Config/Info.plist` создаётся XcodeGen автоматически из `project.yml`. Каталог `Config/` поэтому не хранится в репозитории.

## Сборка локально

Требуется macOS с Xcode и установленный [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
brew install xcodegen
xcodegen generate
xcodebuild \
  -project FPVOSD.xcodeproj \
  -scheme FPVOSD \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO \
  build
```

Для установки на iPhone откройте сгенерированный `FPVOSD.xcodeproj` в Xcode и настройте Signing с вашей Apple ID/Team.

## Сборка через GitHub Actions

1. Создайте на GitHub пустой репозиторий.
2. Загрузите содержимое этой папки в корень репозитория и отправьте в ветку `main` (или `master`).
3. Откройте вкладку **Actions**. Workflow **Build unsigned IPA** запускается автоматически при push; его также можно запустить вручную через **Run workflow**.
4. Откройте завершённый запуск workflow и скачайте artifact **FPVOSD-ipa**.
5. Внутри архива artifact находится `FPVOSD.ipa`.

> GitHub Actions собирает неподписанный IPA. Для установки на устройство его нужно подписать вашей учётной записью Apple (например, через Xcode или совместимый sideload-инструмент). Сам по себе неподписанный IPA не устанавливается обычным способом.

## Примечания

- Запись через `AVCaptureMovieFileOutput` сохраняет чистое видео камеры без нарисованного HUD. Чтобы получить видео с OSD, используйте системную запись экрана.
- Высота отображается относительно точки старта; при доступности используется барометр, иначе GPS.
- Приложение работает в Landscape Right (кнопка Home справа).
- На устройстве необходимо выдать разрешения камере, микрофону, геолокации и медиатеке по запросу.

## Лицензия

Лицензия в исходных материалах не указана. Перед публичным распространением добавьте подходящий файл `LICENSE`.
