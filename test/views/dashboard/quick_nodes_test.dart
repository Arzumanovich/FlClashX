import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/views/dashboard/widgets/quick_nodes.dart';
import 'package:flutter_test/flutter_test.dart';

Proxy _p(String name) => Proxy(name: name, type: 'Vless');

void main() {
  final server = Group(
    type: GroupType.Selector,
    name: 'Зарубежные сайты',
    all: [_p('DIRECT'), _p('PROXY')],
  );
  final proxy = Group(
    type: GroupType.Selector,
    name: 'PROXY',
    now: 'Infomir-WS',
    all: [_p('Infomir-WS'), _p('VLESS Армения'), _p('Hysteria²')],
  );
  final groups = [server, proxy];

  test('follows the pick down to the nodes', () {
    final group = quickNodesGroup(groups, 'Зарубежные сайты', {
      'Зарубежные сайты': 'PROXY',
    });
    expect(group?.name, 'PROXY');
  });

  test('with no pick yet it takes the first inner group', () {
    expect(quickNodesGroup(groups, 'Зарубежные сайты', {})?.name, 'PROXY');
  });

  test('DIRECT picked keeps the server group', () {
    final group = quickNodesGroup(groups, 'Зарубежные сайты', {
      'Зарубежные сайты': 'DIRECT',
    });
    expect(group?.name, 'Зарубежные сайты');
  });

  test('a group of nodes is its own answer', () {
    expect(quickNodesGroup([proxy], 'PROXY', {})?.name, 'PROXY');
  });
}
