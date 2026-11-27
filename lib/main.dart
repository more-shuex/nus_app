import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import 'commands.dart';
import 'nus_controller.dart';

void main() {
  runApp(const NusApp());
}

class NusApp extends StatelessWidget {
  const NusApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'NUS Terminal',
      theme: ThemeData(colorSchemeSeed: Colors.indigo, useMaterial3: true),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final ctrl = NusController();
  final filterCtl = TextEditingController();
  final customCtl = TextEditingController();
  final logScroll = ScrollController();
  bool appendCrLf = true;

  @override
  void initState() {
    super.initState();
    ctrl.addListener(_onChange);
  }

  void _onChange() {
    if (!mounted) return;
    setState(() {});
    // 自動捲到最底
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (logScroll.hasClients) {
        logScroll.jumpTo(logScroll.position.maxScrollExtent);
      }
    });
  }

  @override
  void dispose() {
    ctrl.removeListener(_onChange);
    ctrl.dispose();
    filterCtl.dispose();
    customCtl.dispose();
    logScroll.dispose();
    super.dispose();
  }

  String get _stateText => switch (ctrl.state) {
        LinkState.idle => '未連線',
        LinkState.connecting => '連線中...',
        LinkState.connected => '已連線',
        LinkState.waitingReboot => '等待裝置重開機...',
        LinkState.reconnecting => '重連中...',
      };

  @override
  Widget build(BuildContext context) {
    final linked = ctrl.state != LinkState.idle;
    return Scaffold(
      appBar: AppBar(
        title: const Text('NUS Terminal'),
        actions: [
          if (linked)
            TextButton.icon(
              onPressed: ctrl.disconnect,
              icon: const Icon(Icons.link_off),
              label: const Text('斷線'),
            ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            StreamBuilder<BluetoothAdapterState>(
              stream: FlutterBluePlus.adapterState,
              initialData: FlutterBluePlus.adapterStateNow,
              builder: (_, snap) => snap.data == BluetoothAdapterState.on
                  ? const SizedBox.shrink()
                  : Container(
                      width: double.infinity,
                      color: Colors.red.shade100,
                      padding: const EdgeInsets.all(8),
                      child: Text('藍牙狀態: ${snap.data?.name ?? "unknown"}'),
                    ),
            ),
            if (!linked) Expanded(flex: 2, child: _scanPanel()),
            if (linked) _statusBar(),
            if (linked) _commandPanel(),
            Expanded(flex: 3, child: _logPanel()),
          ],
        ),
      ),
    );
  }

  Widget _scanPanel() {
    final results = ctrl.results;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: filterCtl,
                  decoration: InputDecoration(
                    isDense: true,
                    border: const OutlineInputBorder(),
                    labelText: ctrl.filterHex
                        ? '名稱前綴 (HEX，例如 4E 55 53)'
                        : '名稱前綴過濾 (例如 NUS_)',
                  ),
                  onChanged: (v) => ctrl.setFilter(v, ctrl.filterHex),
                ),
              ),
              const SizedBox(width: 4),
              FilterChip(
                label: const Text('HEX'),
                selected: ctrl.filterHex,
                onSelected: (v) => ctrl.setFilter(filterCtl.text, v),
              ),
              const SizedBox(width: 4),
              ctrl.isScanning
                  ? FilledButton.tonal(
                      onPressed: ctrl.stopScan, child: const Text('停止'))
                  : FilledButton(
                      onPressed: ctrl.startScan, child: const Text('掃描')),
            ],
          ),
        ),
        if (ctrl.isScanning) const LinearProgressIndicator(),
        Expanded(
          child: results.isEmpty
              ? Center(
                  child: Text(ctrl.isScanning ? '掃描中...' : '按「掃描」搜尋裝置'))
              : ListView.builder(
                  itemCount: results.length,
                  itemBuilder: (_, i) {
                    final r = results[i];
                    final name = deviceName(r);
                    return ListTile(
                      dense: true,
                      leading: const Icon(Icons.bluetooth),
                      title: Text(name.isEmpty ? '(無名稱)' : name),
                      subtitle: Text(r.device.remoteId.str),
                      trailing: Text('${r.rssi} dBm'),
                      onTap: () => ctrl.connect(r.device, name),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _statusBar() {
    final busy = ctrl.state != LinkState.connected;
    return Container(
      width: double.infinity,
      color: busy ? Colors.amber.shade100 : Colors.green.shade100,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        children: [
          if (busy)
            const Padding(
              padding: EdgeInsets.only(right: 8),
              child: SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2)),
            ),
          Expanded(
            child: Text('${ctrl.deviceLabel ?? ""}  $_stateText',
                overflow: TextOverflow.ellipsis),
          ),
          const Text('斷線自動重連'),
          Switch(
            value: ctrl.autoReconnect,
            onChanged: (v) => setState(() => ctrl.autoReconnect = v),
          ),
        ],
      ),
    );
  }

  Widget _commandPanel() {
    final enabled = ctrl.state == LinkState.connected;
    return Padding(
      padding: const EdgeInsets.all(8),
      child: Column(
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final c in kCommands)
                ElevatedButton(
                  onPressed: enabled
                      ? () => ctrl.send(c.payload, rebootAfter: c.rebootAfter)
                      : null,
                  child: Text('\$${c.label}'),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: customCtl,
                  enabled: enabled,
                  decoration: const InputDecoration(
                    isDense: true,
                    border: OutlineInputBorder(),
                    labelText: '自訂命令',
                  ),
                  onSubmitted: (_) => _sendCustom(),
                ),
              ),
              const SizedBox(width: 4),
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('\\r\\n', style: TextStyle(fontSize: 11)),
                  Checkbox(
                    value: appendCrLf,
                    onChanged: (v) => setState(() => appendCrLf = v ?? true),
                  ),
                ],
              ),
              FilledButton(
                  onPressed: enabled ? _sendCustom : null,
                  child: const Text('送出')),
            ],
          ),
        ],
      ),
    );
  }

  void _sendCustom() {
    final t = customCtl.text;
    if (t.isEmpty) return;
    final payload = appendCrLf ? '$t\r\n' : t;
    final reboot = kCommands.any((c) => c.rebootAfter && c.payload == payload);
    ctrl.send(payload, rebootAfter: reboot);
  }

  Widget _logPanel() {
    return Container(
      margin: const EdgeInsets.fromLTRB(8, 0, 8, 8),
      decoration: BoxDecoration(
        color: Colors.black,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(
        children: [
          Row(
            children: [
              const Padding(
                padding: EdgeInsets.only(left: 8),
                child: Text('對方輸出訊息',
                    style: TextStyle(color: Colors.white70, fontSize: 12)),
              ),
              const Spacer(),
              IconButton(
                tooltip: '顯示未換行資料',
                icon: const Icon(Icons.vertical_align_bottom,
                    color: Colors.white70, size: 18),
                onPressed: ctrl.flushRx,
              ),
              IconButton(
                tooltip: '清除',
                icon: const Icon(Icons.delete_outline,
                    color: Colors.white70, size: 18),
                onPressed: ctrl.clearLog,
              ),
            ],
          ),
          Expanded(
            child: ListView.builder(
              controller: logScroll,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              itemCount: ctrl.log.length,
              itemBuilder: (_, i) {
                final s = ctrl.log[i];
                final color = s.contains('] RX:')
                    ? Colors.greenAccent
                    : s.contains('] TX:')
                        ? Colors.lightBlueAccent
                        : Colors.white70;
                return SelectableText(s,
                    style: TextStyle(
                        color: color, fontFamily: 'monospace', fontSize: 12));
              },
            ),
          ),
        ],
      ),
    );
  }
}
