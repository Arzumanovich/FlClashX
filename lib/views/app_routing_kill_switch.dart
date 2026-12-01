import 'dart:io';

import 'package:fl_clash/core/core.dart';

/// The kill switch: Windows firewall rules that block the chosen apps from
/// reaching the network any way but through the VPN. They stay when FlClashX
/// is closed or crashes, which is the point; turning the switch off removes
/// them. Writing them needs administrator rights, so each change asks once
/// unless the Core already runs elevated.
///
/// The Core writes the rules with netsh (core/app_routing_scan_windows.go):
/// an elevated hidden PowerShell with an encoded command, as before, is what
/// antiviruses flag as a trojan.
const killSwitchRuleName = 'FlClashX kill switch';

/// Writes the rules for [programs] (full executable paths), replacing any
/// earlier ones; with none, only removes them. False when the prompt was
/// declined or netsh failed.
Future<bool> applyKillSwitch(List<String> programs) async {
  try {
    return await coreController.applyKillSwitch([
      for (final program in programs)
        if (program.contains(r'\') && File(program).existsSync()) program,
    ]);
  } catch (_) {
    return false;
  }
}

Future<bool> clearKillSwitch() => applyKillSwitch(const []);
