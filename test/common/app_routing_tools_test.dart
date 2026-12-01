import 'dart:typed_data';

import 'package:fl_clash/common/app_routing_locale.dart';
import 'package:fl_clash/common/app_routing_tools.dart';
import 'package:fl_clash/providers/app_routing_features.dart';
import 'package:fl_clash/providers/app_routing_names.dart';
import 'package:fl_clash/views/app_routing_history.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List _shortcutWithLocalPath(String path) {
  final unicode = <int>[
    for (final unit in path.codeUnits) ...[unit & 0xff, unit >> 8],
    0,
    0,
  ];
  const headerSize = 0x24;
  final info = BytesBuilder()
    ..add(_u32(headerSize + 1 + unicode.length))
    ..add(_u32(headerSize))
    ..add(_u32(1))
    ..add(_u32(0))
    ..add(_u32(headerSize))
    ..add(_u32(0))
    ..add(_u32(headerSize))
    ..add(_u32(headerSize + 1))
    ..add(_u32(0))
    ..addByte(0)
    ..add(unicode);
  final header = Uint8List(0x4c);
  ByteData.sublistView(header)
    ..setUint32(0, 0x4c, Endian.little)
    ..setUint32(0x14, 0x2, Endian.little);
  return (BytesBuilder()
        ..add(header)
        ..add(info.toBytes()))
      .toBytes();
}

List<int> _u32(int value) {
  final bytes = ByteData(4)..setUint32(0, value, Endian.little);
  return bytes.buffer.asUint8List();
}

void main() {
  test('a shortcut gives its target program', () {
    const target = r'C:\Program Files\Дискорд\Discord.exe';
    expect(parseShortcut(_shortcutWithLocalPath(target)), target);
  });

  test('the Explorer link keeps the whole path', () {
    final uri = Uri.parse(
      r'flclashx://run-via-vpn?path=C:\Games\A&B+C\game.exe',
    );
    expect(runViaVpnPath(uri), r'C:\Games\A&B+C\game.exe');
    expect(runViaVpnPath(Uri.parse('flclashx://install-config?url=x')), isNull);
  });

  test('features keep only what differs from the defaults', () {
    final features = const AppRoutingFeatures()
        .withFeature(AppRoutingFeature.timeZone, true)
        .withFeature(AppRoutingFeature.leakProtection, true);
    expect(features.enabled.keys, [AppRoutingFeature.timeZone]);
    final restored = AppRoutingFeatures.fromJson(features.toJson());
    expect(restored[AppRoutingFeature.timeZone], isTrue);
    expect(restored[AppRoutingFeature.restartOnNodeChange], isFalse);
  });

  test('the time zone check knows a country\'s zones', () {
    expect(timeZoneFits('US', 'Pacific Standard Time'), isTrue);
    expect(timeZoneFits('NL', 'Russian Standard Time'), isFalse);
    expect(timeZoneFits('XX', 'UTC'), isNull);
  });

  test('a chosen app shows a readable name with its exe after it', () {
    const runtime =
        r'C:\Program Files\WindowsApps\OpenAI.CodexPrimaryRuntime.v26_x64__3k8sg7r9htsxt\dist\node.exe';
    expect(appDisplayName(runtime, null), endsWith('(node)'));
    expect(appDisplayName(runtime, null), startsWith('Codex'));
    expect(appDisplayName(r'C:\x\Telegram.exe', null), 'Telegram');
    expect(
      appDisplayName(
        r'C:\x\tool.exe',
        const ProgramInfo(description: 'Some Tool'),
      ),
      'Some Tool (tool)',
    );
    expect(appDisplayName(r'C:\x\tool.exe', null), 'tool');
  });

  test('the same check again extends the last entry', () {
    final first = AppRoutingCheck(
      time: DateTime(2026, 12, 2, 1, 58),
      app: 'a',
      ip: '1.2.3.4',
      country: 'AM',
      problems: const ['x'],
    );
    final again = AppRoutingCheck(
      time: DateTime(2026, 12, 2, 1, 59),
      app: 'a',
      ip: '1.2.3.4',
      country: 'AM',
      problems: const ['x'],
    );
    expect(first.sameAs(again), isTrue);
    final merged = AppRoutingCheck.fromJson(
      first.repeatedAt(again.time).toJson(),
    )!;
    expect(merged.count, 2);
    expect(merged.until, again.time);
    expect(merged.time, first.time);
  });

  test('older checks show the node by its plain name', () {
    expect(
      appRoutingNodeName('"Infomir-WS " Vless infomir.online:443'),
      'Infomir-WS',
    );
    expect(appRoutingNodeName('Infomir-WS'), 'Infomir-WS');
  });

  test('the background tasks keep their pace', () {
    final features = AppRoutingFeatures.fromJson({
      'checkMinutes': 0,
      'pingMinutes': 15,
      'watchSeconds': 30,
      'summarySeconds': 7,
    });
    expect(features.checkMinutes, 0);
    expect(features.pingMinutes, 15);
    expect(features.watchSeconds, 30);
    expect(features.summarySeconds, 30);
    expect(const AppRoutingFeatures().checkMinutes, 15);
    final options = appRoutingCoreOptions(
      features.withFeature(AppRoutingFeature.watchProcesses, false),
      const AppRoutingRuntime(),
    );
    expect(options['related-processes'], isFalse);
    expect(options['track-seconds'], 30);
  });
}
