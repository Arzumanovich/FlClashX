import 'dart:io';

import 'package:path/path.dart' as p;

/// The name setup.dart gives a Windows or Linux pre-release's executable.
const preExecutableName = 'FlClashXPre';

/// The Windows pre-release of this fork is FlClashX WMA: its own name,
/// helper service, data and firewall rules, so it installs beside Pre.
const wmaExecutableName = 'FlClashXWMA';

String _executableName(String executable) {
  final context = executable.contains(r'\') ? p.windows : p.posix;
  return context.basenameWithoutExtension(executable);
}

bool isPreExecutable(String executable) => const {
  preExecutableName,
  wmaExecutableName,
}.contains(_executableName(executable));

bool isWmaExecutable(String executable) =>
    _executableName(executable) == wmaExecutableName;

final bool isPreDesktopApp =
    (Platform.isWindows || Platform.isLinux) &&
    isPreExecutable(Platform.resolvedExecutable);

final bool isWmaApp =
    Platform.isWindows && isWmaExecutable(Platform.resolvedExecutable);

String helperServiceFor({required bool pre, bool wma = false}) => wma
    ? 'FlClashXWMAHelperService'
    : pre
    ? 'FlClashXPreHelperService'
    : 'FlClashXHelperService';

String helperPortKeyFor(String service) =>
    'SYSTEM\\CurrentControlSet\\Services\\$service\\Runtime';

String helperSocketPathFor({required bool pre}) =>
    '/run/${pre ? 'flclashx-pre' : 'flclashx'}/helper.sock';

String helperUnitPathFor({required bool pre}) =>
    '/etc/systemd/system/${pre ? 'flclashx-pre-helper' : 'flclashx-helper'}.service';
