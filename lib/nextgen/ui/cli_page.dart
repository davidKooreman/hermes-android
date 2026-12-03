import 'package:flutter/material.dart';

import '../../core/workspace/terminal_page.dart';
import '../../core/workspace/workspace_registry.dart';
import '../data/nextgen_gateway.dart';
import '../nextgen_l10n.dart';

/// The Hermes CLI: a terminal window for running the `hermes` command.
/// Deliberately separate from the parallel workspace — its own page, not a
/// pane — so it works with no chat picked. The gateway shell is session-less
/// and still needs the usual host confirmation before it starts.
class NgCliPage extends StatelessWidget {
  const NgCliPage({required this.gateway, super.key});

  final NextGenGateway gateway;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(ngL.ng_release_more_cli)),
    body: TerminalPage(
      target: WorkspaceTarget(
        gateway.connection,
        null,
        true,
        () => true,
        null,
        HostCliLaunch(gateway.workspace),
      ),
    ),
  );
}
