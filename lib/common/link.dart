import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart';

import 'app_routing_tools.dart';
import 'print.dart';
import 'protocol.dart';
import 'string.dart';

String? profileUrlFromQrCodes(Iterable<String?> values) {
  for (final value in values) {
    final text = value?.trim();
    if (text == null || text.isEmpty) {
      continue;
    }
    if (text.isUrl || text.isShareLink) {
      return text;
    }
    final uri = Uri.tryParse(text);
    if (uri == null || !protocolSchemes.contains(uri.scheme)) {
      continue;
    }
    final url = _installConfigUrl(uri);
    if (url != null && url.isUrl) {
      return url;
    }
  }
  return null;
}

String? _installConfigUrl(Uri uri) {
  if (uri.host != 'install-config') {
    return null;
  }
  final url = uri.queryParameters['url']?.trim();
  return url == null || url.isEmpty ? null : url;
}

class LinkManager {
  static LinkManager? _instance;
  StreamSubscription? subscription;
  Uri? _pendingUri;

  /// Windows app routing's Explorer entry (flclashx://run-via-vpn?path=...);
  /// links that come before a handler is set wait for it.
  void Function(String path)? _runViaVpn;
  final List<String> _pendingRuns = [];

  set runViaVpnHandler(void Function(String path)? handler) {
    _runViaVpn = handler;
    if (handler != null) {
      final pending = [..._pendingRuns];
      _pendingRuns.clear();
      pending.forEach(handler);
    }
  }

  LinkManager._internal();

  @visibleForTesting
  Stream<Uri> Function() uriLinkStream = () => AppLinks().uriLinkStream;

  /// Linux argv: the gtk plugin hooks GApplication too late to see it.
  void seedInitialLink(List<String> args) {
    for (final arg in args) {
      final uri = Uri.tryParse(arg);
      if (uri != null && protocolSchemes.contains(uri.scheme)) {
        _pendingUri = uri;
        return;
      }
    }
  }

  Future<void> initAppLinksListen(
    Function(String url) installConfigCallBack,
  ) async {
    destroy();
    subscription = uriLinkStream().listen((uri) {
      _handle(uri, installConfigCallBack);
    });
    final pending = _pendingUri;
    _pendingUri = null;
    if (pending != null) {
      _handle(pending, installConfigCallBack);
    }
  }

  /// The nested url carries the subscription's credentials, so the log
  /// names only its host.
  void _handle(Uri uri, Function(String url) installConfigCallBack) {
    final run = runViaVpnPath(uri);
    if (run != null) {
      commonPrint.log('onAppLink: run via VPN');
      final handler = _runViaVpn;
      if (handler == null) {
        _pendingRuns.add(run);
      } else {
        handler(run);
      }
      return;
    }
    final url = _installConfigUrl(uri);
    final target = url?.webUri?.host;
    commonPrint.log(
      'onAppLink: ${uri.scheme}://${uri.host}'
      '${target == null ? '' : ' for $target'}',
    );
    if (url != null) {
      installConfigCallBack(url);
    }
  }

  void destroy() {
    if (subscription != null) {
      subscription?.cancel();
      subscription = null;
    }
  }

  factory LinkManager() {
    _instance ??= LinkManager._internal();
    return _instance!;
  }
}

final linkManager = LinkManager();
