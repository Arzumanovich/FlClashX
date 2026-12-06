import 'package:fl_clash/common/constant.dart';
import 'package:fl_clash/common/service_probe.dart';
import 'package:fl_clash/common/system.dart';
import 'package:fl_clash/models/models.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'core.dart';
import 'route_state.dart';
import 'routed_probe.dart';

part 'generated/outbound_ip.g.dart';

/// Keyed by the outbound a lookup pins: a node name, `DIRECT`, or
/// [routedOutbound] for whatever the rules pick right now.
@Riverpod(keepAlive: true)
class OutboundIpProbe extends _$OutboundIpProbe
    with RoutedProbe<String, IpInfo> {
  @override
  RoutedProbeState<String, IpInfo> build() => buildProbe();

  @override
  Future<Map<String, ProbeAnswer<IpInfo>>> probe(
    String target,
    RouteState route,
  ) async {
    final proxyName = target == routedOutbound && !route.proxied
        ? directOutbound
        : target;
    final core = ref.read(coreHandlerProvider);
    var result = await lookupOutboundIp(core, proxyName);
    var value = parseOutboundIp(result);
    if (value == null && system.isIOS) {
      // After sleep the node's first DNS can stall past the timeout while
      // its connection reopens; one longer try answers instead of an error.
      await Future<void>.delayed(const Duration(seconds: 1));
      result = await lookupOutboundIp(
        core,
        proxyName,
        timeout: outboundIpRetryTimeoutDuration,
      );
      value = parseOutboundIp(result);
    }
    final hits = result?.hits ?? const <RouteHit>[];
    final exit = result?.chains.firstOrNull;
    return {
      target: ProbeAnswer(
        value: value,
        coreEpoch: result?.coreEpoch,
        routeVersion: result?.routeVersion,
        hits: hits,
      ),
      // A node leaves through the same address whatever it is asked for.
      if (value != null && exit != null && exit != target)
        exit: ProbeAnswer(
          value: value,
          coreEpoch: result?.coreEpoch,
          routeVersion: result?.routeVersion,
          hits: result?.nodeHits ?? const [],
        ),
    };
  }
}
