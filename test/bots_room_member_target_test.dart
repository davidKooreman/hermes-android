import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/remote_workspace.dart';

// Regression for #483: `groups.list` serves each member target as an object.
void main() {
  Map<String, dynamic> memberRow(Object? target) => {
    'member_id': 'coder',
    'profile': 'coder',
    'handle': 'coder',
    'target': ?target,
  };

  Map<String, dynamic> roomRow(List<Map<String, dynamic>> members) => {
    'room_id': 'room-ops',
    'name': 'Ops Room',
    'members': members,
    'revision': 2,
  };

  test('reads the local target the gateway stores as an object', () {
    final room = RoomSummary.fromJson(
      roomRow([
        memberRow({'kind': 'local', 'profile': 'coder'}),
      ]),
    );

    expect(room.members, hasLength(1));
    expect(room.members.single.profile, 'coder');
    expect(room.members.single.target, {'kind': 'local', 'profile': 'coder'});
  });

  test('reads a peer target and keeps every field the gateway sent', () {
    final room = RoomSummary.fromJson(
      roomRow([
        memberRow({
          'kind': 'peer',
          'peer_id': 'peer-1',
          'installation_id': 'install-2',
          'profile': 'coder',
          'capability_digest': 'a' * 64,
        }),
      ]),
    );

    expect(room.members.single.target, {
      'kind': 'peer',
      'peer_id': 'peer-1',
      'installation_id': 'install-2',
      'profile': 'coder',
      'capability_digest': 'a' * 64,
    });
  });

  test('a room created before member targets keeps target null', () {
    final room = RoomSummary.fromJson(roomRow([memberRow(null)]));

    expect(room.members.single.target, isNull);
  });

  test('a target written as a bare profile name is the local target', () {
    final room = RoomSummary.fromJson(roomRow([memberRow('coder')]));

    expect(room.members.single.target, {'kind': 'local', 'profile': 'coder'});
  });

  test('the whole list survives a room whose members carry targets', () {
    final rooms = [
      roomRow([
        memberRow({'kind': 'local', 'profile': 'coder'}),
      ]),
      roomRow([
        memberRow({'kind': 'local', 'profile': 'reviewer'}),
      ]),
    ].map(RoomSummary.fromJson).toList();

    expect(rooms.map((r) => r.roomId), ['room-ops', 'room-ops']);
  });
}
