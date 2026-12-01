import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fl_clash/common/app_routing_locale.dart';
import 'package:fl_clash/common/desktop_channel.dart';
import 'package:fl_clash/core/core.dart';
import 'package:path/path.dart' as p;
import 'package:win32_registry/win32_registry.dart';

import 'print.dart';

/// Dart's side of the Windows app routing tools (core/app_routing_tools.go)
/// and the bits of Windows the app itself reaches: launching a chosen app as
/// the user, reading a shortcut's target, the Explorer menu entry.

Future<Object?> _tool(
  String action, [
  Map<String, Object?> args = const {},
  Duration timeout = const Duration(seconds: 30),
]) => coreController.appRoutingTool(action, args: args, timeout: timeout);

/// The route the chosen app [app] takes now: the rule's target and the node.
Future<({String proxy, String node, bool direct})?> appRouteNow(
  String app,
) async {
  try {
    final data = await _tool('route', {'app': app});
    if (data is! Map) {
      return null;
    }
    return (
      proxy: '${data['proxy'] ?? ''}',
      node: '${data['node'] ?? ''}',
      direct: data['direct'] == true,
    );
  } catch (_) {
    return null;
  }
}

/// The address a STUN server sees over the app's UDP route; error when the
/// UDP does not get through.
Future<({String proxy, String ip, String error})> stunCheck(String app) async {
  try {
    final data = await _tool('stun', {'app': app}, const Duration(seconds: 20));
    final map = data is Map ? data : const {};
    return (
      proxy: '${map['proxy'] ?? ''}',
      ip: '${map['ip'] ?? ''}',
      error: '',
    );
  } catch (error) {
    return (proxy: '', ip: '', error: '$error');
  }
}

class RoutedProcess {
  const RoutedProcess({
    required this.app,
    required this.path,
    required this.pid,
    required this.reason,
  });

  final String app;
  final String path;
  final int pid;
  final String reason;
}

/// The processes that go the chosen apps' way now.
Future<List<RoutedProcess>> routedRunning() async {
  try {
    final data = await _tool('running');
    return [
      if (data is List)
        for (final item in data)
          if (item is Map)
            RoutedProcess(
              app: '${item['app'] ?? ''}',
              path: '${item['path'] ?? ''}',
              pid: item['pid'] is int ? item['pid'] as int : 0,
              reason: '${item['reason'] ?? ''}',
            ),
    ];
  } catch (_) {
    return const [];
  }
}

/// Ends every process of [paths]; answers the paths it ended.
Future<List<String>> killPrograms(List<String> paths) async {
  try {
    final data = await _tool('kill', {'paths': paths});
    return [
      if (data is List)
        for (final item in data)
          if (item is String) item,
    ];
  } catch (_) {
    return const [];
  }
}

/// Every executable the kill switch blocks for these chosen apps and
/// patterns; with [expand], their folders, children and Store packages too.
Future<List<String>> killSwitchPrograms({
  required List<String> programs,
  required List<String> folders,
  required List<String> publishers,
  required bool expand,
}) async {
  try {
    final data = await _tool('killSwitchPrograms', {
      'programs': programs,
      'folders': folders,
      'publishers': publishers,
      'expand': expand,
    }, const Duration(seconds: 60));
    return [
      if (data is List)
        for (final item in data)
          if (item is String) item,
    ];
  } catch (_) {
    return programs;
  }
}

Future<bool> coreElevated() async {
  try {
    return await _tool('elevated') == true;
  } catch (_) {
    return false;
  }
}

Future<String?> systemTimeZone() async {
  try {
    final data = await _tool('timeZone');
    return data is String && data.isNotEmpty ? data : null;
  } catch (_) {
    return null;
  }
}

/// Sets the system time zone; answers null when it took, otherwise why not.
Future<String?> setSystemTimeZone(String id) async {
  try {
    await _tool('setTimeZone', {'id': id});
    return null;
  } catch (error) {
    commonPrint.log('set time zone $id: $error');
    final text = '$error'.replaceFirst(RegExp(r'^\w*Exception:\s*'), '');
    return text.isEmpty ? 'tzutil' : text;
  }
}

/// Whether Windows sets the time zone by location, which takes back a zone
/// set by hand.
Future<bool> systemTimeZoneAuto() async {
  try {
    return await _tool('timeZoneAuto') == true;
  } catch (_) {
    return false;
  }
}

/// What a program says of itself in its version resource.
class ProgramInfo {
  const ProgramInfo({
    this.description = '',
    this.product = '',
    this.company = '',
  });

  final String description;
  final String product;
  final String company;
}

/// The version resources of [paths]; a path without one is left out.
Future<Map<String, ProgramInfo>> describePrograms(List<String> paths) async {
  try {
    final data = await _tool('describe', {'paths': paths});
    return {
      if (data is Map)
        for (final entry in data.entries)
          if (entry.value is Map)
            '${entry.key}': ProgramInfo(
              description: '${(entry.value as Map)['description'] ?? ''}',
              product: '${(entry.value as Map)['product'] ?? ''}',
              company: '${(entry.value as Map)['company'] ?? ''}',
            ),
    };
  } catch (_) {
    return const {};
  }
}

/// fake-ip, redir-host or normal; empty when no config runs.
Future<String> coreDnsMode() async {
  try {
    return '${await _tool('dnsMode') ?? ''}';
  } catch (_) {
    return '';
  }
}

// --- Launching ----------------------------------------------------------------

/// Whether [exe] is a Chromium or Electron app, which takes --lang.
bool isChromiumApp(String exe) {
  final dir = p.dirname(exe);
  return File(p.join(dir, 'resources', 'app.asar')).existsSync() ||
      File(p.join(dir, 'chrome_100_percent.pak')).existsSync() ||
      File(p.join(dir, 'resources.pak')).existsSync();
}

/// Starts [exe] as the user who runs FlClashX, detached; a Chromium app gets
/// the node country's language when [country] is given.
Future<bool> launchProgram(String exe, {String? country}) async {
  final args = <String>[];
  final environment = <String, String>{};
  final locale = country == null ? null : nodeLocaleOf(country);
  if (locale != null) {
    if (isChromiumApp(exe)) {
      args.add('--lang=${locale.language}');
    }
    environment['LANG'] = '${locale.language.replaceAll('-', '_')}.UTF-8';
  }
  try {
    await Process.start(
      exe,
      args,
      workingDirectory: p.dirname(exe),
      environment: environment,
      mode: ProcessStartMode.detached,
    );
    return true;
  } catch (error) {
    commonPrint.log('launch $exe: $error');
    // A Store app's executable may refuse a direct start; the shell starts
    // it by its package family (Name_PublisherId) and the usual app id.
    final family = RegExp(
      r'\\windowsapps\\([^_\\]+)_[^_\\]+_[^_\\]*_[^_\\]*_([a-z0-9]{13})\\',
      caseSensitive: false,
    ).firstMatch(exe);
    if (family == null) {
      return false;
    }
    try {
      await Process.start('explorer.exe', [
        'shell:AppsFolder\\${family[1]}_${family[2]}!App',
      ], mode: ProcessStartMode.detached);
      return true;
    } catch (_) {
      return false;
    }
  }
}

// --- Shortcuts ----------------------------------------------------------------

/// The program a .lnk shortcut starts, or null when it names none (a Store
/// app's shortcut points into the shell's AppsFolder instead).
String? shortcutTarget(String path) {
  try {
    return parseShortcut(File(path).readAsBytesSync());
  } catch (_) {
    return null;
  }
}

/// MS-SHLLINK: the LinkInfo's local base path, or the environment variable
/// block's target (installers write %LOCALAPPDATA%\... there).
String? parseShortcut(Uint8List bytes) {
  if (bytes.length < 0x4c) {
    return null;
  }
  final data = ByteData.sublistView(bytes);
  if (data.getUint32(0, Endian.little) != 0x4c) {
    return null;
  }
  final flags = data.getUint32(0x14, Endian.little);
  var offset = 0x4c;
  if (flags & 0x1 != 0) {
    offset += 2 + data.getUint16(offset, Endian.little);
  }
  String? target;
  if (flags & 0x2 != 0 && offset + 0x1c <= bytes.length) {
    final info = offset;
    final size = data.getUint32(info, Endian.little);
    final headerSize = data.getUint32(info + 4, Endian.little);
    final infoFlags = data.getUint32(info + 8, Endian.little);
    if (infoFlags & 0x1 != 0) {
      if (headerSize >= 0x24 && info + 0x24 <= bytes.length) {
        final base = data.getUint32(info + 0x1c, Endian.little);
        final suffix = data.getUint32(info + 0x20, Endian.little);
        target =
            _utf16At(bytes, info + base) +
            (suffix == 0 ? '' : _utf16At(bytes, info + suffix));
      } else {
        final base = data.getUint32(info + 0x10, Endian.little);
        final suffix = data.getUint32(info + 0x18, Endian.little);
        target = _ansiAt(bytes, info + base) + _ansiAt(bytes, info + suffix);
      }
    }
    offset += size;
  }
  if (target != null && target.toLowerCase().endsWith('.exe')) {
    return target;
  }
  // The extra data blocks follow the string data; the environment block is
  // found by its signature.
  for (var at = offset; at + 8 <= bytes.length; at++) {
    if (data.getUint32(at, Endian.little) == 0xA0000001 &&
        at >= 4 &&
        data.getUint32(at - 4, Endian.little) == 0x314) {
      final unicode = _utf16At(bytes, at + 4 + 260);
      final value = unicode.isNotEmpty ? unicode : _ansiAt(bytes, at + 4);
      final expanded = value.replaceAllMapped(
        RegExp(r'%([^%]+)%'),
        (match) => Platform.environment[match[1]!] ?? match[0]!,
      );
      return expanded.toLowerCase().endsWith('.exe') ? expanded : null;
    }
  }
  return target;
}

String _utf16At(Uint8List bytes, int start) {
  final units = <int>[];
  for (var at = start; at + 1 < bytes.length; at += 2) {
    final unit = bytes[at] | bytes[at + 1] << 8;
    if (unit == 0) {
      break;
    }
    units.add(unit);
  }
  return String.fromCharCodes(units);
}

String _ansiAt(Uint8List bytes, int start) {
  final end = bytes.indexOf(0, start);
  if (start >= bytes.length || end < 0) {
    return '';
  }
  return latin1.decode(bytes.sublist(start, end));
}

/// An .exe as is, a shortcut's target, or null.
String? programOf(String path) {
  final lower = path.toLowerCase();
  if (lower.endsWith('.exe')) {
    return path;
  }
  if (lower.endsWith('.lnk')) {
    return shortcutTarget(path);
  }
  return null;
}

// --- Explorer menu ------------------------------------------------------------

/// The link the Explorer entry opens FlClashX with.
const runViaVpnHost = 'run-via-vpn';

/// WMA's entry has a name of its own: Pre's uninstaller deletes its own by
/// name.
final _menuVerb = isWmaApp ? 'FlClashXWMARunViaVpn' : 'FlClashXRunViaVpn';
const _menuClasses = ['exefile', 'lnkfile'];

/// Adds or removes «Run through VPN» on .exe files and shortcuts, for this
/// user only (HKCU\Software\Classes).
void setExplorerMenu(bool on, {required String label}) {
  for (final cls in _menuClasses) {
    final path = 'Software\\Classes\\$cls\\shell\\$_menuVerb';
    try {
      if (!on) {
        CURRENT_USER.removeSubkey(path);
        continue;
      }
      final key = CURRENT_USER.create(path);
      try {
        key.setValue('', RegistryValue.string(label));
        key.setValue(
          'Icon',
          RegistryValue.string('"${Platform.resolvedExecutable}",0'),
        );
        final command = key.create('command');
        try {
          command.setValue(
            '',
            RegistryValue.string(
              '"${Platform.resolvedExecutable}" '
              '"flclashx://$runViaVpnHost?path=%1"',
            ),
          );
        } finally {
          command.close();
        }
      } finally {
        key.close();
      }
    } catch (error) {
      // Removing an entry that is not there fails too.
      if (on) {
        commonPrint.log('explorer menu: $error');
      }
    }
  }
}

/// The program a flclashx://run-via-vpn?path=... link names. The path is
/// taken whole: Explorer puts it in unescaped, & and + included.
String? runViaVpnPath(Uri uri) {
  if (uri.host != runViaVpnHost) {
    return null;
  }
  final query = uri.query;
  if (!query.startsWith('path=')) {
    return null;
  }
  try {
    final path = Uri.decodeComponent(query.substring(5)).trim();
    return path.isEmpty ? null : path.replaceAll('"', '');
  } catch (_) {
    return null;
  }
}
