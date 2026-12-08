import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/session.dart';
import 'package:hermes_android/core/services/projects_gateway_client.dart';
import 'package:hermes_android/core/services/projects_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _filed = Session(
  id: 'stored-filed',
  title: 'Filed title',
  model: 'model',
  source: 'cli',
  messageCount: 42,
  isActive: false,
  preview: 'Preserved preview',
  startedAt: 1750000000,
  pinned: true,
);
const _loose = Session(
  id: 'stored-loose',
  title: 'Loose title',
  model: 'model',
  source: 'cli',
  messageCount: 9,
  isActive: false,
  preview: 'Loose preview',
  startedAt: 1750000000,
  pinned: true,
);

class _Gateway {
  final owners = <String, String>{_filed.id: 'a'};
  final calls = <({String method, Map<String, dynamic> params})>[];
  Completer<Map<String, dynamic>>? heldTree;
  Completer<Map<String, dynamic>>? heldProject;
  Completer<void>? heldMove;
  bool failMove = false;
  bool failTree = false;
  List<String> projectIds = ['a', 'b', 'archived', 'folderless'];
  List<Map<String, dynamic>> get projects => [
    for (final id in projectIds)
      {
        'id': id,
        'slug': id,
        'name': 'Project $id',
        'archived': id == 'archived',
        if (id != 'folderless') 'primary_path': '/srv/$id',
        'folders': <Object>[],
      },
  ];
  Map<String, dynamic> tree() => {
    'projects': [
      for (final project in projects)
        {
          'id': project['id'],
          'label': project['name'],
          'sessionIds': [
            for (final entry in owners.entries)
              if (entry.value == project['id']) entry.key,
          ],
          'sessionCount': owners.values
              .where((id) => id == project['id'])
              .length,
        },
    ],
  };
  Map<String, dynamic> ok(Map<String, dynamic> data) => {
    'jsonrpc': '2.0',
    'id': 1,
    'result': data,
  };
  Future<Map<String, dynamic>> call(
    String method,
    Map<String, dynamic> params,
  ) async {
    calls.add((method: method, params: Map.of(params)));
    switch (method) {
      case 'projects.list':
        return ok({'projects': projects});
      case 'projects.tree':
        final held = heldTree;
        heldTree = null;
        if (held != null) return held.future;
        if (failTree) throw StateError('metadata offline');
        return ok(tree());
      case 'session.workspace.move':
        await heldMove?.future;
        if (failMove) throw StateError('move offline');
        owners[params['session_key'] as String] = (params['cwd'] as String)
            .split('/')
            .last;
        return ok({'ok': true});
      case 'projects.project_sessions':
        final held = heldProject;
        heldProject = null;
        if (held != null) return held.future;
        final id = params['project_id'];
        return ok({
          'project': {
            'id': id,
            'label': 'Project $id',
            'previewSessions': [
              for (final chat in [_filed, _loose])
                if (owners[chat.id] == id)
                  {
                    'id': chat.id,
                    'title': chat.title,
                    'started_at': chat.startedAt,
                    'message_count': chat.messageCount,
                  },
            ],
          },
        });
      default:
        throw StateError('Unexpected RPC $method');
    }
  }
}

void main() {
  late _Gateway gateway;
  late ProjectsRepository repository;
  late SharedPreferences preferences;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    preferences = await SharedPreferences.getInstance();
    gateway = _Gateway();
    repository = ProjectsRepository(
      client: ProjectsGatewayClient(gateway.call),
      preferences: preferences,
      connectionId: 'moves',
    );
    await repository.refresh();
  });
  tearDown(() async => repository.close());

  for (final fails in [false, true]) {
    test(
      'pending Project read ${fails ? 'failure' : 'success'} cannot repopulate pre-move cache',
      () async {
        final held = Completer<Map<String, dynamic>>();
        gateway.heldProject = held;
        final oldRead = repository.projectSessions('a');
        await repository.moveSessionToProject(_filed.id, 'b');
        final fresh = await repository.projectSessions('a');
        expect(fresh.sessions, isEmpty);
        if (fails) {
          held.completeError(StateError('old offline response'));
        } else {
          held.complete(
            gateway.ok({
              'project': {
                'id': 'a',
                'label': 'Project a',
                'previewSessions': [
                  {
                    'id': _filed.id,
                    'title': _filed.title,
                    'started_at': _filed.startedAt,
                  },
                ],
              },
            }),
          );
        }
        expect((await oldRead).sessions, isEmpty);
        expect((await repository.projectSessions('a')).sessions, isEmpty);
        expect(
          (await repository.projectSessions('b')).sessions.single.id,
          _filed.id,
        );
      },
    );
  }
}
