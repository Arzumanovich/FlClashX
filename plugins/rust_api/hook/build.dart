import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:flutter_rust_bridge_hooks/flutter_rust_bridge_hooks.dart';

void main(List<String> args) async {
  await build(args, (input, output) async {
    if (input.userDefines['build_assets'] == false) {
      stdout.writeln('Skipping the Rust build: user-define build_assets=false');
      return;
    }
    await FlutterRustBridgeNativeAssetsBuilder(
      cratePath: 'rust',
      extraCargoEnvironmentVariables: _bindgenEnvironment(input),
    ).run(input: input, output: output);
  });
}

// rquickjs runs bindgen on Android, which must load the NDK's libclang; Linux
// NDKs before r26 keep it under lib64, later ones and every macOS NDK under lib.
Map<String, String> _bindgenEnvironment(BuildInput input) {
  if (!input.config.buildCodeAssets) {
    return const {};
  }
  if (input.config.code.targetOS == OS.iOS) {
    return _iosBindgenEnvironment(input);
  }
  if (input.config.code.targetOS != OS.android) {
    return const {};
  }
  final compiler = input.config.code.cCompiler?.compiler;
  if (compiler == null) {
    return const {};
  }
  final llvmRoot = File.fromUri(compiler).parent.parent;
  for (final name in const ['lib', 'lib64']) {
    final directory = Directory(
      '${llvmRoot.path}${Platform.pathSeparator}$name',
    );
    if (directory.existsSync() && directory.listSync().any(_isLibclang)) {
      return {'LIBCLANG_PATH': directory.path};
    }
  }
  throw StateError(
    'No libclang under ${llvmRoot.path} (lib or lib64); the NDK Flutter '
    'passed cannot run bindgen for rquickjs',
  );
}

// rquickjs runs bindgen on iOS too. clang-sys finds Xcode's libclang on its
// own, but bindgen parses QuickJS's headers against the host macOS SDK unless
// it is pointed at the iOS one. Without a deployment target the cc crate builds
// QuickJS for the SDK's own iOS version while rustc links the library for iOS
// 10, and the link fails (___chkstk_darwin and friends).
Map<String, String> _iosBindgenEnvironment(BuildInput input) {
  final simulator = input.config.code.iOS.targetSdk == IOSSdk.iPhoneSimulator;
  final sdk = simulator ? 'iphonesimulator' : 'iphoneos';
  final result = Process.runSync('xcrun', ['--sdk', sdk, '--show-sdk-path']);
  if (result.exitCode != 0) {
    throw StateError('xcrun found no $sdk SDK: ${result.stderr}');
  }
  final sysroot = (result.stdout as String).trim();
  final triple = simulator ? 'aarch64_apple_ios_sim' : 'aarch64_apple_ios';
  final targetVersion = input.config.code.iOS.targetVersion;
  return {
    'BINDGEN_EXTRA_CLANG_ARGS_$triple': '-isysroot $sysroot',
    'IPHONEOS_DEPLOYMENT_TARGET': '${targetVersion < 13 ? 13 : targetVersion}.0',
  };
}

bool _isLibclang(FileSystemEntity entity) {
  return entity.path.split(Platform.pathSeparator).last.startsWith('libclang.');
}
