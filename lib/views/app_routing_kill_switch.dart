import 'dart:io';

import 'package:fl_clash/common/app_routing_tools.dart' as tools;
import 'package:fl_clash/common/desktop_channel.dart';
import 'package:fl_clash/core/core.dart';
import 'package:fl_clash/providers/app_routing_rules.dart';

/// The kill switch: Windows firewall rules that block the chosen apps from
/// reaching the network any way but through the VPN. They stay when FlClashX
/// is closed or crashes, which is the point; turning the switch off removes
/// them. Writing them needs administrator rights, so each change asks once
/// unless the Core already runs elevated.
///
/// The Core writes the rules with netsh (core/app_routing_scan_windows.go):
/// an elevated hidden PowerShell with an encoded command, as before, is what
/// antiviruses flag as a trojan.
/// WMA keeps rules of its own, so Pre's uninstaller, which deletes its rules
/// by name, leaves them.
final killSwitchRuleName = isWmaApp
    ? 'FlClashX WMA kill switch'
    : 'FlClashX kill switch';

/// Writes the rules for [programs] (full executable paths), replacing any
/// earlier ones; with none, only removes them. False when the prompt was
/// declined or netsh failed.
Future<bool> applyKillSwitch(List<String> programs) async {
  try {
    return await coreController.applyKillSwitch(name: killSwitchRuleName, [
      for (final program in programs)
        if (program.contains(r'\') && File(program).existsSync()) program,
    ]);
  } catch (_) {
    return false;
  }
}

Future<bool> clearKillSwitch() => applyKillSwitch(const []);

/// The programs the kill switch blocks for [apps]: the apps themselves, and
/// with [expand] everything in their folders (an update's new version folder
/// included), the folder and publisher patterns' programs, the processes the
/// apps started and their Store packages.
Future<List<String>> killSwitchProgramsFor({
  required List<String> apps,
  required AppRoutingRules rules,
  required bool expand,
}) => tools.killSwitchPrograms(
  programs: [
    for (final app in apps)
      if (app.contains(r'')) app,
  ],
  folders: expand ? rules.folders : const [],
  publishers: expand ? rules.publishers : const [],
  expand: expand,
);
