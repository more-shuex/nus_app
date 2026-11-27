# NUS Terminal (Flutter, Android + iOS)

Nordic UART Service (6E400001-B5A3-F393-E0A9-E50E24DCCA9E) 通訊 APP。

## 功能
- 掃描 BLE 裝置，可用「名稱前綴」過濾 (比對名稱 UTF-8 的前 N 個 byte)，可切換 HEX 輸入 (例如 `4E 55 53`)
- 點選裝置連線，自動訂閱 TX (6E400003) notify，資料寫入 RX (6E400002)
- 黑底欄位顯示對方輸出 (綠色 RX、藍色 TX)，附時間戳，可清除
- 命令按鍵：`$INFO`、`$STARTX`、`$DHCP,1`、`$LAN,1`、`$DHCP,0`、`$LAN,0` (皆自動帶 `\r\n`)
- 自訂命令輸入框 (可勾選是否附加 `\r\n`)
- `$STARTX` 送出後：偵測斷線 → 等 3 秒 → 在 60 秒內反覆掃描同一台裝置 (位址或相同名稱) 並重連
- 「斷線自動重連」開關：非預期斷線也自動重連

## 修改按鍵
編輯 `lib/commands.dart` 的 `kCommands` 清單即可；`rebootAfter: true` 代表送出後要等待重開機重連。
重開機等待時間 `kRebootInitialDelay`、重連總時限 `kReconnectTotalTimeout` 也在同一檔。

## 建置
需要 Flutter 3.22 以上 (已用 Flutter 3.27.1 `flutter analyze` 驗證無錯誤)。
```
flutter pub get
flutter run            # 接上手機
flutter build apk      # Android
flutter build ios      # iOS (需 macOS + Xcode，並在 Xcode 設定簽章)
```
權限已設定：Android `BLUETOOTH_SCAN` / `BLUETOOTH_CONNECT` (Android 11 以下用定位權限)，iOS `NSBluetoothAlwaysUsageDescription`。

## 產生 APK
- 本機：`flutter build apk --release`，輸出在 `build/app/outputs/flutter-apk/app-release.apk`
  (目前使用 debug key 簽章，可直接安裝；上架 Google Play 前需換成自己的 keystore)
- GitHub：把專案推到 GitHub，`.github/workflows/build-apk.yml` 會自動建置，
  在 Actions 頁面的該次執行下方 Artifacts 下載 `nus_app-apk`
