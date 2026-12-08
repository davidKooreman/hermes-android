import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/session.dart';
import 'package:hermes_android/core/services/projects_gateway_client.dart';
import 'package:hermes_android/core/services/projects_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _filed = Session(
  id: 'cwd-filed',
  title: 'Filed chat',
  model: 'hermes-agent',
  source: 'cli',
  messageCount: 4,
  isActive: false,
  preview: 'Filed preview',
  startedAt: 1750000000,
);
const _loose = Session(
  id: 'unfiled',
  title: 'Loose chat',
  model: 'hermes-agent',
  source: 'cli',
  messageCount: 2,
  isActive: false,
  preview: 'Loose preview',
  startedAt: 1750000001,
);

Map<String, dynamic> _ok(Map<String, dynamic> result) => {
  'jsonrpc': '2.0',
  'id': 1,
  'result': result,
};
Map<String, dynamic> _unsupported(String method) => {
  'jsonrpc': '2.0',
  'id': 1,
  'error': {'code': -32601, 'message': 'Unknown method: $method'},
};
Map<String, dynamic> _tree({bool empty = false}) => _ok({
  'projects': [
    if (!empty) ...[
      {
        'id': 'project',
        'label': 'Cwd project',
        'path': '/srv/project',
        'sessionCount': 1,
        'sessionIds': [_filed.id],
        // Ownership must not depend on the preview window.
        'previewSessions': <Object>[],
      },
      {
        'id': '__no_project__',
        'label': 'Home',
        'isNoProject': true,
        'sessionIds': [_loose.id],
      },
    ],
  ],
  'scoped_session_ids': empty ? <String>[] : [_filed.id, _loose.id],
});

class _Gateway {
  final calls = <String>[];
  bool listUnsupported = false;
  Future<Map<String, dynamic>> Function() readTree = () async => _tree();

  int get treeCalls => calls.where((m) => m == 'projects.tree').length;

  Future<Map<String, dynamic>> call(
    String method,
    Map<String, dynamic> params,
  ) async {
    calls.add(method);
    switch (method) {
      case 'projects.list':
        if (listUnsupported) return _unsupported(method);
        return _ok({
          'projects': [
            {
              'id': 'project',
              'name': 'Cwd project',
              'slug': 'project',
              'primary_path': '/srv/project',
            },
          ],
        });
      case 'projects.tree':
        return readTree();
      default:
        throw StateError('Unexpected RPC $method');
    }
  }
}

void main() {
  late _Gateway gateway;
  late ProjectsRepository repository;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    gateway = _Gateway();
    repository = ProjectsRepository(
      client: ProjectsGatewayClient(gateway.call),
      preferences: await SharedPreferences.getInstance(),
      connectionId: 'project-metadata',
    );
  });
  tearDown(() async => repository.close());

  test(
    'a closed repository cannot serve an old empty cache as known',
    () async {
      gateway.readTree = () async => _tree(empty: true);
      await repository.overview();
      await repository.close();
      await expectLater(repository.overview(), throwsStateError);
      expect(gateway.treeCalls, 1);
    },
  );

  test(
    'an empty response arriving after close cannot confirm membership',
    () async {
      final held = Completer<Map<String, dynamic>>();
      gateway.readTree = () => held.future;
      final read = repository.overview();
      final rejected = expectLater(read, throwsStateError);
      await repository.close();
      held.complete(_tree(empty: true));
      await rejected;
      await expectLater(repository.overview(), throwsStateError);
      expect(gateway.treeCalls, 1);
    },
  );
}
