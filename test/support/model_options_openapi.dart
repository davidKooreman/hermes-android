// `GET /api/model/options` operation schemas, as the dashboard's FastAPI app
// generates them in `/openapi.json`.
//
// [currentDashboardOpenApi] is the parameter list captured from the
// hermes-agent dashboard (`hermes_cli/web_server.py` `app.openapi()`), which
// honours `explicit_only`. [olderDashboardOpenApi] is the same operation
// before `explicit_only` existed: such a host ignores the query and still
// answers 200 with every discovered provider.
import 'dart:convert';

const _profile = {
  'name': 'profile',
  'in': 'query',
  'required': false,
  'schema': {
    'anyOf': [
      {'type': 'string'},
      {'type': 'null'},
    ],
    'title': 'Profile',
  },
};
const _refresh = {
  'name': 'refresh',
  'in': 'query',
  'required': false,
  'schema': {'type': 'boolean', 'default': false, 'title': 'Refresh'},
};
const _includeUnconfigured = {
  'name': 'include_unconfigured',
  'in': 'query',
  'required': false,
  'schema': {
    'type': 'boolean',
    'default': false,
    'title': 'Include Unconfigured',
  },
};
const _explicitOnly = {
  'name': 'explicit_only',
  'in': 'query',
  'required': false,
  'schema': {'type': 'boolean', 'default': false, 'title': 'Explicit Only'},
};

String _schema(List<Map<String, Object>> parameters) => jsonEncode({
  'openapi': '3.1.0',
  'info': {'title': 'Hermes Agent', 'version': '0'},
  'paths': {
    '/api/model/options': {
      'get': {'summary': 'Get Model Options', 'parameters': parameters},
    },
  },
});

final currentDashboardOpenApi = _schema([
  _profile,
  _refresh,
  _includeUnconfigured,
  _explicitOnly,
]);

final olderDashboardOpenApi = _schema([
  _profile,
  _refresh,
  _includeUnconfigured,
]);
