part of 'connection_manager.dart';

const genUiBoardResponseLimit = 2 * 1024 * 1024;
final _genUiBoardId = RegExp(r'^[0-9a-f]{8}$');

extension GenUiDashboardTransport on DashboardClient {
  /// Reads one current plugin board. The caller owns this client and must
  /// fence connection changes/disposal through [check]. Returned data is
  /// untrusted and must be validated before rendering or taking any action.
  ///
  /// No redirects or authentication replay are performed. HTTP errors expose
  /// only their status; invalid IDs, oversized and malformed replies throw
  /// [FormatException].
  Future<Map<String, dynamic>> readGenUiBoard(
    String id, {
    required void Function() check,
  }) async {
    final decoded = await _readGenUiJson(id, check: check, markdown: false);
    if (decoded['blocks'] is! List) {
      throw const FormatException('Invalid GenUI board response');
    }
    return decoded;
  }

  /// Reads the plugin's whole-board text on explicit request. A missing board
  /// or an unavailable endpoint remains an HTTP error, including 404.
  Future<String> readGenUiBoardMarkdown(
    String id, {
    required void Function() check,
  }) async {
    final decoded = await _readGenUiJson(id, check: check, markdown: true);
    final text = decoded['markdown'];
    if (text is! String) {
      throw const FormatException('Invalid GenUI board response');
    }
    return text;
  }

  Future<Map<String, dynamic>> _readGenUiJson(
    String id, {
    required void Function() check,
    required bool markdown,
  }) async {
    if (id.length != 8 || !_genUiBoardId.hasMatch(id)) {
      throw const FormatException('Invalid GenUI board ID');
    }
    check();
    final base = Uri.parse(_baseUrl);
    final uri = base.replace(
      pathSegments: [
        ...base.pathSegments.where((segment) => segment.isNotEmpty),
        'api',
        'plugins',
        'hermes-genui',
        'blocks',
        id,
        if (markdown) 'markdown',
      ],
      queryParameters: gatewayProfile == null
          ? null
          : {'profile': gatewayProfile!},
    );
    final request = http.Request('GET', uri)..followRedirects = false;
    final authGeneration = _authGeneration;
    request.headers.addAll(await _authHeaders());
    check();
    final response = await _http.send(request).timeout(ApiClient.requestTimeout);
    final stream = StreamIterator<List<int>>(response.stream);
    final bytes = BytesBuilder(copy: false);
    final elapsed = Stopwatch()..start();
    try {
      check();
      if (response.statusCode != 200) {
        if (response.statusCode == 401 && _deploymentToken == null) {
          _resetAuth(ifGeneration: authGeneration);
        }
        throw DashboardHttpException(response.statusCode);
      }
      if ((response.contentLength ?? 0) > genUiBoardResponseLimit) {
        throw const FormatException('GenUI board response too large');
      }
      while (true) {
        final remaining = ApiClient.requestTimeout - elapsed.elapsed;
        if (remaining <= Duration.zero) {
          throw TimeoutException('GenUI board read timed out');
        }
        if (!await stream.moveNext().timeout(remaining)) break;
        check();
        final chunk = stream.current;
        if (bytes.length + chunk.length > genUiBoardResponseLimit) {
          throw const FormatException('GenUI board response too large');
        }
        bytes.add(chunk);
      }
      check();
      final Object? decoded;
      try {
        decoded = jsonDecode(utf8.decode(bytes.takeBytes()));
      } on FormatException {
        throw const FormatException('Invalid GenUI board response');
      }
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Invalid GenUI board response');
      }
      return decoded;
    } finally {
      await stream.cancel();
    }
  }
}
