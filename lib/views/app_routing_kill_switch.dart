import 'dart:convert';
import 'dart:io';

/// The kill switch: Windows firewall rules that block the chosen apps from
/// reaching the network any way but through the VPN. They stay when FlClashX
/// is closed or crashes, which is the point; turning the switch off removes
/// them. Writing them needs administrator rights, so each change asks once.
///
/// A rule blocks an app's outbound traffic unless it comes from the TUN
/// address (mihomo's default 198.18.0.1/30 and fdfe:dcba:9876::1/126) or
/// goes to loopback or the local network: through TUN or the local proxy port
/// the app still works, straight out of the network card it does not.
const killSwitchRuleName = 'FlClashX kill switch';

const _localOutsideTun =
    '0.0.0.0-198.17.255.255,198.18.0.4-255.255.255.255,'
    '::2-fdfe:dcba:9875:ffff:ffff:ffff:ffff:ffff,'
    'fdfe:dcba:9876::4-ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff';

/// Everything but loopback (127/8, ::1) and private networks (10/8,
/// 172.16/12, 192.168/16, fc00::/7, fe80::/10).
const _remoteOutsideLan =
    '0.0.0.0-9.255.255.255,11.0.0.0-126.255.255.255,'
    '128.0.0.0-172.15.255.255,172.32.0.0-192.167.255.255,'
    '192.169.0.0-255.255.255.255,'
    '::2-fbff:ffff:ffff:ffff:ffff:ffff:ffff:ffff,'
    'fe00::-fe7f:ffff:ffff:ffff:ffff:ffff:ffff:ffff,'
    'fec0::-ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff';

String _quoted(String value) => "'${value.replaceAll("'", "''")}'";

String _script(List<String> programs) {
  final lines = [
    r"$ErrorActionPreference = 'Stop'",
    'netsh advfirewall firewall delete rule name=${_quoted(killSwitchRuleName)} | Out-Null',
    for (final program in programs)
      'netsh advfirewall firewall add rule '
          'name=${_quoted(killSwitchRuleName)} dir=out action=block '
          'enable=yes profile=any program=${_quoted(program)} '
          'localip=$_localOutsideTun remoteip=$_remoteOutsideLan | Out-Null',
    'exit 0',
  ];
  return lines.join('\n');
}

/// Runs [script] in an elevated PowerShell after the UAC prompt; false when
/// the prompt was declined or the script failed.
Future<bool> _runElevated(String script) async {
  final encoded = base64.encode(
    script.codeUnits.expand((unit) => [unit & 0xff, unit >> 8]).toList(),
  );
  final launcher =
      r"$p = Start-Process powershell.exe -Verb RunAs -WindowStyle Hidden "
      r"-Wait -PassThru -ArgumentList '-NoProfile','-NonInteractive',"
      "'-EncodedCommand','$encoded'; exit \$p.ExitCode";
  try {
    final result = await Process.run('powershell.exe', [
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      launcher,
    ]);
    return result.exitCode == 0;
  } catch (_) {
    return false;
  }
}

/// Writes the rules for [programs] (full executable paths), replacing any
/// earlier ones; with none, only removes them.
Future<bool> applyKillSwitch(List<String> programs) => _runElevated(
  _script([
    for (final program in programs)
      if (program.contains(r'\') && File(program).existsSync()) program,
  ]),
);

Future<bool> clearKillSwitch() => _runElevated(_script(const []));
