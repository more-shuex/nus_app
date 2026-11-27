import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import 'commands.dart';

/// Nordic UART Service UUIDs
final Guid kNusService = Guid('6E400001-B5A3-F393-E0A9-E50E24DCCA9E');
final Guid kNusRx = Guid('6E400002-B5A3-F393-E0A9-E50E24DCCA9E'); // APP -> 裝置 (write)
final Guid kNusTx = Guid('6E400003-B5A3-F393-E0A9-E50E24DCCA9E'); // 裝置 -> APP (notify)

enum LinkState { idle, connecting, connected, waitingReboot, reconnecting }

/// 取得裝置名稱 (廣播名稱優先)
String deviceName(ScanResult r) {
  final adv = r.advertisementData.advName;
  return adv.isNotEmpty ? adv : r.device.platformName;
}

/// 名稱前綴過濾。filter 可為文字 (例如 "NUS_") 或 hex (例如 "4E 55 53")。
/// 比對的是名稱 UTF-8 編碼後的前 N 個 byte。
bool matchPrefix(String name, String filter, {required bool hex}) {
  final f = filter.trim();
  if (f.isEmpty) return true;
  List<int> want;
  if (hex) {
    final clean = f.replaceAll(RegExp(r'[^0-9a-fA-F]'), '');
    if (clean.isEmpty || clean.length.isOdd) return false;
    want = [
      for (var i = 0; i < clean.length; i += 2)
        int.parse(clean.substring(i, i + 2), radix: 16)
    ];
  } else {
    want = utf8.encode(f);
  }
  final have = utf8.encode(name);
  if (have.length < want.length) return false;
  for (var i = 0; i < want.length; i++) {
    if (have[i] != want[i]) return false;
  }
  return true;
}

class NusController extends ChangeNotifier {
  // ---- 掃描 ----
  String filterText = '';
  bool filterHex = false;
  List<ScanResult> _allResults = [];
  bool isScanning = false;
  StreamSubscription<List<ScanResult>>? _scanSub;
  StreamSubscription<bool>? _isScanningSub;

  List<ScanResult> get results => _allResults
      .where((r) => matchPrefix(deviceName(r), filterText, hex: filterHex))
      .toList()
    ..sort((a, b) => b.rssi.compareTo(a.rssi));

  // ---- 連線 ----
  BluetoothDevice? device;
  String? deviceLabel;
  LinkState state = LinkState.idle;
  bool autoReconnect = false; // 非預期斷線時也自動重連
  BluetoothCharacteristic? _rx;
  StreamSubscription<BluetoothConnectionState>? _connSub;
  StreamSubscription<List<int>>? _notifySub;
  bool _expectReboot = false;
  bool _userDisconnect = false;
  bool _reconnectRunning = false;

  // ---- 記錄 ----
  final List<String> log = [];
  String _rxLineBuf = '';

  NusController() {
    _isScanningSub = FlutterBluePlus.isScanning.listen((v) {
      isScanning = v;
      notifyListeners();
    });
    _scanSub = FlutterBluePlus.scanResults.listen((list) {
      _allResults = list;
      notifyListeners();
    });
  }

  void setFilter(String text, bool hex) {
    filterText = text;
    filterHex = hex;
    notifyListeners();
  }

  void _log(String s) {
    final t = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final ts =
        '${two(t.hour)}:${two(t.minute)}:${two(t.second)}.${t.millisecond.toString().padLeft(3, '0')}';
    log.add('[$ts] $s');
    if (log.length > 2000) log.removeRange(0, log.length - 2000);
    notifyListeners();
  }

  void clearLog() {
    log.clear();
    notifyListeners();
  }

  Future<void> startScan() async {
    if (FlutterBluePlus.adapterStateNow != BluetoothAdapterState.on) {
      _log('藍牙未開啟');
      return;
    }
    _allResults = [];
    notifyListeners();
    try {
      // 不在系統層用 withNames 過濾 (那是完整名稱比對)，改在 APP 端做前綴比對
      await FlutterBluePlus.startScan(timeout: const Duration(seconds: 10));
    } catch (e) {
      _log('掃描失敗: $e');
    }
  }

  Future<void> stopScan() => FlutterBluePlus.stopScan();

  Future<void> connect(BluetoothDevice d, String label) async {
    await stopScan();
    _userDisconnect = false;
    _expectReboot = false;
    device = d;
    deviceLabel = label;
    await _connectOnce(d);
  }

  /// 連線並設定 NUS，成功回傳 true
  Future<bool> _connectOnce(BluetoothDevice d) async {
    if (!_reconnectRunning) state = LinkState.connecting;
    notifyListeners();
    _log('連線中: ${deviceLabel ?? d.remoteId.str}');
    try {
      await _connSub?.cancel();
      await d.connect(timeout: const Duration(seconds: 10), autoConnect: false);
      _connSub = d.connectionState.listen(_onConnState);
      if (defaultTargetPlatform == TargetPlatform.android) {
        try {
          await d.requestMtu(247);
        } catch (_) {}
      }
      final services = await d.discoverServices();
      final nus = services.where((s) => s.uuid == kNusService).firstOrNull;
      if (nus == null) {
        _log('找不到 NUS 服務，斷線');
        await d.disconnect();
        state = LinkState.idle;
        notifyListeners();
        return false;
      }
      _rx = nus.characteristics.where((c) => c.uuid == kNusRx).firstOrNull;
      final tx = nus.characteristics.where((c) => c.uuid == kNusTx).firstOrNull;
      if (_rx == null || tx == null) {
        _log('NUS 特徵值不完整，斷線');
        await d.disconnect();
        state = LinkState.idle;
        notifyListeners();
        return false;
      }
      await _notifySub?.cancel();
      _notifySub = tx.onValueReceived.listen(_onData);
      d.cancelWhenDisconnected(_notifySub!);
      await tx.setNotifyValue(true);
      state = LinkState.connected;
      _log('已連線，MTU=${d.mtuNow}');
      notifyListeners();
      return true;
    } catch (e) {
      _log('連線失敗: $e');
      if (!_reconnectRunning) {
        state = LinkState.idle;
        notifyListeners();
      }
      return false;
    }
  }

  void _onConnState(BluetoothConnectionState s) {
    if (s != BluetoothConnectionState.disconnected) return;
    if (state == LinkState.connecting || _reconnectRunning) return;
    _rx = null;
    if (_userDisconnect) {
      _log('已斷線');
      state = LinkState.idle;
      notifyListeners();
      return;
    }
    if (_expectReboot) {
      _log('裝置重開機中，等待後重連...');
      state = LinkState.waitingReboot;
      notifyListeners();
      _reconnectLoop(kRebootInitialDelay);
    } else if (autoReconnect) {
      _log('連線中斷，自動重連...');
      _reconnectLoop(const Duration(seconds: 1));
    } else {
      _log('連線中斷');
      state = LinkState.idle;
      notifyListeners();
    }
  }

  /// 重連：先等 initialDelay，之後在總時限內反覆掃描找回同一台裝置並連線。
  /// 以 remoteId 比對，若裝置重開後位址改變 (random address) 則改用相同名稱比對。
  Future<void> _reconnectLoop(Duration initialDelay) async {
    if (_reconnectRunning || device == null) return;
    _reconnectRunning = true;
    final target = device!;
    final name = deviceLabel;
    final deadline = DateTime.now().add(kReconnectTotalTimeout);
    await Future.delayed(initialDelay);
    state = LinkState.reconnecting;
    notifyListeners();
    var attempt = 0;
    var ok = false;
    while (!_userDisconnect && DateTime.now().isBefore(deadline)) {
      attempt++;
      _log('重連嘗試 #$attempt');
      final found = await _scanFor(target, name, const Duration(seconds: 5));
      if (_userDisconnect) break;
      if (found != null) {
        device = found;
        ok = await _connectOnce(found);
        if (ok) break;
      }
      await Future.delayed(const Duration(seconds: 1));
    }
    _reconnectRunning = false;
    _expectReboot = false;
    if (!ok) {
      _log(_userDisconnect ? '已取消重連' : '重連失敗 (逾時)');
      state = LinkState.idle;
    } else {
      _log('重連成功');
      state = LinkState.connected;
    }
    notifyListeners();
  }

  Future<BluetoothDevice?> _scanFor(
      BluetoothDevice target, String? name, Duration timeout) async {
    final c = Completer<BluetoothDevice?>();
    final sub = FlutterBluePlus.onScanResults.listen((list) {
      for (final r in list) {
        final sameId = r.device.remoteId == target.remoteId;
        final sameName =
            name != null && name.isNotEmpty && deviceName(r) == name;
        if ((sameId || sameName) && !c.isCompleted) {
          c.complete(r.device);
        }
      }
    });
    try {
      await FlutterBluePlus.startScan(timeout: timeout);
      final res = await c.future.timeout(timeout, onTimeout: () => null);
      await FlutterBluePlus.stopScan();
      return res;
    } catch (_) {
      return null;
    } finally {
      await sub.cancel();
    }
  }

  void _onData(List<int> data) {
    _rxLineBuf += utf8.decode(data, allowMalformed: true);
    // 以 \n 切行顯示；尚未收到換行的部分留在緩衝
    while (true) {
      final i = _rxLineBuf.indexOf('\n');
      if (i < 0) break;
      final line = _rxLineBuf.substring(0, i).replaceAll('\r', '');
      _rxLineBuf = _rxLineBuf.substring(i + 1);
      _log('RX: $line');
    }
    // 避免沒有換行的資料一直不顯示
    if (_rxLineBuf.length > 200) {
      _log('RX: ${_rxLineBuf.replaceAll('\r', '')}');
      _rxLineBuf = '';
    }
  }

  /// 把緩衝中未換行的資料顯示出來
  void flushRx() {
    if (_rxLineBuf.isNotEmpty) {
      _log('RX: ${_rxLineBuf.replaceAll('\r', '')}');
      _rxLineBuf = '';
    }
  }

  Future<void> send(String payload, {bool rebootAfter = false}) async {
    final rx = _rx;
    final d = device;
    if (rx == null || d == null || state != LinkState.connected) {
      _log('尚未連線');
      return;
    }
    final bytes = utf8.encode(payload);
    final noResp = rx.properties.writeWithoutResponse && !rx.properties.write;
    final chunk = (d.mtuNow - 3).clamp(20, 512);
    try {
      if (rebootAfter) _expectReboot = true;
      for (var i = 0; i < bytes.length; i += chunk) {
        final end = (i + chunk < bytes.length) ? i + chunk : bytes.length;
        await rx.write(bytes.sublist(i, end), withoutResponse: noResp);
      }
      _log('TX: ${payload.replaceAll('\r', '\\r').replaceAll('\n', '\\n')}');
    } catch (e) {
      // 對方收到後立即重開機時，write 可能回報錯誤，屬正常
      if (rebootAfter) {
        _log('TX: ${payload.trim()} (送出後連線中斷，等待重開機)');
      } else {
        _log('傳送失敗: $e');
      }
    }
  }

  Future<void> disconnect() async {
    _userDisconnect = true;
    _expectReboot = false;
    await FlutterBluePlus.stopScan();
    await device?.disconnect();
    state = LinkState.idle;
    notifyListeners();
  }

  @override
  void dispose() {
    _scanSub?.cancel();
    _isScanningSub?.cancel();
    _connSub?.cancel();
    _notifySub?.cancel();
    super.dispose();
  }
}
