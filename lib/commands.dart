/// 命令按鍵設定：要新增/修改按鍵，只要改這個清單即可。
/// label = 按鍵上顯示的文字, payload = 實際送出的字串 (含 \r\n)。
/// rebootAfter = true 代表送出後對方會重開機，APP 會等待並自動重連。
class NusCommand {
  final String label;
  final String payload;
  final bool rebootAfter;
  const NusCommand(this.label, this.payload, {this.rebootAfter = false});
}

const List<NusCommand> kCommands = [
  NusCommand('INFO', '\$INFO\r\n'),
  NusCommand('STARTX', '\$STARTX\r\n', rebootAfter: true),
  NusCommand('DHCP,1', '\$DHCP,1\r\n'),
  NusCommand('LAN,1', '\$LAN,1\r\n'),
  NusCommand('DHCP,0', '\$DHCP,0\r\n'),
  // 原需求第六個按鍵寫的是 $LAN,1，推測應為 $LAN,0；若不是請改回來。
  NusCommand('LAN,0', '\$LAN,0\r\n'),
];

/// 送出命令後，等多久才開始嘗試重連 (給對方開機時間)
const Duration kRebootInitialDelay = Duration(seconds: 3);

/// 重連最長嘗試時間，超過就放棄
const Duration kReconnectTotalTimeout = Duration(seconds: 60);
