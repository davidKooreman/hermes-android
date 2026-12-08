import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../models/connection.dart';

/// A fixed-code transport failure. Neither proxy credentials nor arbitrary
/// socket/server messages cross this boundary.
class TailnetTransportException implements Exception {
  final String code;

  const TailnetTransportException(this.code);

  @override
  String toString() => 'Embedded Tailscale transport failed ($code).';
}

/// Authenticated SOCKS5 loopback dialer for exactly one saved gateway origin.
///
/// This is not a general proxy. In particular, chat-provided URLs, redirects,
/// browser sign-in, WebRTC, radio, and external services cannot use it: every
/// call is checked against [allowedHost] and [allowedPort] before a loopback
/// socket is opened. HTTPS is wrapped *after* CONNECT using the original host,
/// retaining SNI, normal certificate verification, and the supplied mTLS
/// [SecurityContext].
final class TailnetDialer {
  TailnetDialer({
    required String proxyHost,
    required int proxyPort,
    required String proxyUsername,
    required String proxyPassword,
    required String allowedHost,
    required int allowedPort,
    Duration timeout = const Duration(seconds: 20),
  }) : _proxyHost = _validateLoopback(proxyHost),
       _proxyPort = _validatePort(proxyPort),
       _proxyUsername = _validateCredential(proxyUsername),
       _proxyPassword = _validateCredential(proxyPassword),
       _allowedHost = _validateHost(allowedHost),
       _allowedPort = _validatePort(allowedPort),
       _timeout = timeout {
    if (timeout <= Duration.zero) {
      throw ArgumentError.value(timeout, 'timeout', 'Must be positive');
    }
  }

  factory TailnetDialer.forConnection(
    SavedConnection connection, {
    required String proxyHost,
    required int proxyPort,
    required String proxyUsername,
    required String proxyPassword,
    Duration timeout = const Duration(seconds: 20),
  }) {
    return TailnetDialer(
      proxyHost: proxyHost,
      proxyPort: proxyPort,
      proxyUsername: proxyUsername,
      proxyPassword: proxyPassword,
      allowedHost: connection.host,
      allowedPort: connection.port,
      timeout: timeout,
    );
  }

  final String _proxyHost;
  final int _proxyPort;
  final String _proxyUsername;
  final String _proxyPassword;
  final String _allowedHost;
  final int _allowedPort;
  final Duration _timeout;

  static String _validateLoopback(String value) {
    final address = InternetAddress.tryParse(value.trim());
    if (address == null || !address.isLoopback) {
      throw ArgumentError.value(value, 'proxyHost', 'Must be numeric loopback');
    }
    return address.address;
  }

  static int _validatePort(int value) {
    if (value < 1 || value > 65535) {
      throw ArgumentError.value(value, 'port', 'Must be between 1 and 65535');
    }
    return value;
  }

  static String _validateCredential(String value) {
    final bytes = utf8.encode(value);
    if (bytes.isEmpty || bytes.length > 255 || bytes.contains(0)) {
      throw ArgumentError('SOCKS5 credentials must be 1–255 non-NUL bytes');
    }
    return value;
  }

  static String _validateHost(String value) {
    final host = value.trim().toLowerCase();
    final bytes = utf8.encode(host);
    if (host.isEmpty ||
        bytes.length > 255 ||
        bytes.contains(0) ||
        host.contains('/') ||
        host.contains('%')) {
      throw ArgumentError('Invalid saved gateway host');
    }
    return host;
  }

  bool allows(Uri uri) {
    if (uri.scheme != 'http' && uri.scheme != 'https') return false;
    if (uri.hasPort && uri.port != _allowedPort) return false;
    final port = uri.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80);
    try {
      return _validateHost(uri.host) == _allowedHost && port == _allowedPort;
    } on ArgumentError {
      return false;
    }
  }

  /// Installs this dialer on a client using the platform TLS context. Ares'
  /// [TlsClientFactory] normally uses [connectionFactoryWithContext] instead.
  HttpClient configureHttpClient(HttpClient client) {
    client.findProxy = (_) => 'DIRECT';
    client.connectionFactory = connectionFactory;
    return client;
  }

  Future<ConnectionTask<Socket>> connectionFactory(
    Uri uri,
    String? proxyHost,
    int? proxyPort,
  ) => _connect(SecurityContext.defaultContext, uri, proxyHost, proxyPort);

  /// `dart:io` connectionFactory contract. For HTTPS, the returned socket is
  /// already a [SecureSocket], as required by HttpClient's implementation.
  Future<ConnectionTask<Socket>> connectionFactoryWithContext(
    SecurityContext context,
    Uri uri,
    String? proxyHost,
    int? proxyPort,
  ) async {
    if (proxyHost != null || proxyPort != null || !allows(uri)) {
      throw const TailnetTransportException('destination_not_allowed');
    }
    return _connect(context, uri, proxyHost, proxyPort);
  }

  Future<ConnectionTask<Socket>> _connect(
    SecurityContext context,
    Uri uri,
    String? proxyHost,
    int? proxyPort,
  ) async {
    if (proxyHost != null || proxyPort != null || !allows(uri)) {
      throw const TailnetTransportException('destination_not_allowed');
    }
    final port = uri.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80);
    Socket? socket;
    try {
      socket = await Socket.connect(_proxyHost, _proxyPort, timeout: _timeout);
      socket.setOption(SocketOption.tcpNoDelay, true);
      final reader = await _socks5Connect(
        socket,
        uri.host,
        port,
      ).timeout(_timeout);
      // Never cancel this subscription: dart:io's Socket onCancel shuts down
      // the read side. TLS detaches the raw socket with this subscription
      // paused; plain HTTP transfers its events to the delegating socket below.
      reader.pause();
      if (uri.scheme == 'https') {
        socket = await SecureSocket.secure(
          socket,
          host: uri.host,
          context: context,
        ).timeout(_timeout);
      } else {
        socket = _PlainTailnetSocket(socket, reader);
      }
      final Socket connected = socket;
      return ConnectionTask.fromSocket(
        Future<Socket>.value(connected),
        connected.destroy,
      );
    } on TailnetTransportException {
      socket?.destroy();
      rethrow;
    } on TimeoutException {
      socket?.destroy();
      throw const TailnetTransportException('handshake_timeout');
    } catch (_) {
      socket?.destroy();
      throw const TailnetTransportException('connection_failed');
    }
  }

  Future<_SocketChunkReader> _socks5Connect(
    Socket socket,
    String host,
    int port,
  ) async {
    final reader = _SocketChunkReader(socket);
    final username = utf8.encode(_proxyUsername);
    final password = utf8.encode(_proxyPassword);
    final destination = utf8.encode(_validateHost(host));
    if (destination.length > 255) {
      throw const TailnetTransportException('destination_not_allowed');
    }

    socket.add(const <int>[5, 1, 2]); // SOCKS5, one method, username/password.
    await socket.flush();
    final greeting = await reader.readExactly(2);
    if (greeting[0] != 5 || greeting[1] != 2) {
      throw const TailnetTransportException('authentication_required');
    }
    socket.add(<int>[
      1,
      username.length,
      ...username,
      password.length,
      ...password,
    ]);
    await socket.flush();
    final auth = await reader.readExactly(2);
    if (auth[0] != 1 || auth[1] != 0) {
      throw const TailnetTransportException('authentication_failed');
    }

    // Domain form preserves MagicDNS and lets tsnet resolve the original saved
    // host. No resolver result can expand the destination allow-list.
    socket.add(<int>[
      5,
      1, // CONNECT only; BIND and UDP ASSOCIATE are never requested.
      0,
      3,
      destination.length,
      ...destination,
      port >> 8,
      port & 0xff,
    ]);
    await socket.flush();
    final header = await reader.readExactly(4);
    if (header[0] != 5 || header[2] != 0) {
      throw const TailnetTransportException('invalid_proxy_reply');
    }
    if (header[1] != 0) {
      throw const TailnetTransportException('proxy_connect_rejected');
    }
    switch (header[3]) {
      case 1:
        await reader.readExactly(4);
      case 4:
        await reader.readExactly(16);
      case 3:
        final length = await reader.readExactly(1);
        await reader.readExactly(length[0]);
      default:
        throw const TailnetTransportException('invalid_proxy_reply');
    }
    await reader.readExactly(2); // Bound port.
    // HTTP/TLS peers cannot legally send a response before the client request.
    // Fail closed rather than dropping bytes over-read by the SOCKS parser.
    if (reader.hasBufferedData) {
      throw const TailnetTransportException('unexpected_proxy_data');
    }
    return reader;
  }
}

/// Buffered reader which keeps the Socket's one real subscription alive.
final class _SocketChunkReader {
  _SocketChunkReader(Socket socket) {
    _subscription = socket.listen(_onData, onError: _onError, onDone: _onDone);
  }

  late final StreamSubscription<Uint8List> _subscription;
  final BytesBuilder _buffer = BytesBuilder(copy: false);
  StreamController<Uint8List>? _output;
  Completer<void>? _waiting;
  Object? _error;
  bool _closed = false;

  bool get hasBufferedData => _buffer.isNotEmpty;

  void _notify() {
    final waiting = _waiting;
    _waiting = null;
    if (waiting != null && !waiting.isCompleted) waiting.complete();
  }

  void _onData(Uint8List chunk) {
    if (chunk.isEmpty) return;
    final output = _output;
    if (output != null) {
      output.add(chunk);
    } else {
      _buffer.add(chunk);
      _notify();
    }
  }

  void _onError(Object error, StackTrace stackTrace) {
    final output = _output;
    if (output != null) {
      output.addError(error, stackTrace);
    } else {
      _error = error;
      _notify();
    }
  }

  void _onDone() {
    _closed = true;
    final output = _output;
    if (output != null) output.close();
    _notify();
  }

  void pause() => _subscription.pause();
  void resume() => _subscription.resume();

  Future<Uint8List> readExactly(int count) async {
    while (_buffer.length < count) {
      if (_error != null || _closed) {
        throw const TailnetTransportException('proxy_closed');
      }
      final waiting = _waiting ??= Completer<void>();
      await waiting.future;
    }
    final bytes = _buffer.takeBytes();
    if (bytes.length > count) _buffer.add(bytes.sublist(count));
    return Uint8List.fromList(bytes.sublist(0, count));
  }

  StreamController<Uint8List> attachOutput() {
    if (hasBufferedData || _output != null || _closed || _error != null) {
      throw const TailnetTransportException('invalid_socket_handoff');
    }
    return _output = StreamController<Uint8List>(
      sync: true,
      onListen: resume,
      onPause: pause,
      onResume: resume,
      onCancel: _subscription.cancel,
    );
  }
}

/// Plain HTTP cannot use SecureSocket's raw-detach path. Preserve the paused
/// Socket subscription and expose its events through a normal one-subscription
/// controller while delegating writes and socket metadata to the real socket.
final class _PlainTailnetSocket extends Stream<Uint8List> implements Socket {
  _PlainTailnetSocket(this._socket, _SocketChunkReader reader)
    : _output = reader.attachOutput();

  final Socket _socket;
  final StreamController<Uint8List> _output;

  @override
  StreamSubscription<Uint8List> listen(
    void Function(Uint8List event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _output.stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  Encoding get encoding => _socket.encoding;
  @override
  set encoding(Encoding value) => _socket.encoding = value;
  @override
  void write(Object? object) => _socket.write(object);
  @override
  void writeln([Object? object = '']) => _socket.writeln(object);
  @override
  void writeCharCode(int charCode) => _socket.writeCharCode(charCode);
  @override
  void writeAll(Iterable objects, [String separator = '']) =>
      _socket.writeAll(objects, separator);
  @override
  void add(List<int> data) => _socket.add(data);
  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      _socket.addError(error, stackTrace);
  @override
  Future addStream(Stream<List<int>> stream) => _socket.addStream(stream);
  @override
  Future flush() => _socket.flush();
  @override
  Future close() => _socket.close();
  @override
  Future get done => _socket.done;
  @override
  void destroy() => _socket.destroy();
  @override
  bool setOption(SocketOption option, bool enabled) =>
      _socket.setOption(option, enabled);
  @override
  Uint8List getRawOption(RawSocketOption option) =>
      _socket.getRawOption(option);
  @override
  void setRawOption(RawSocketOption option) => _socket.setRawOption(option);
  @override
  int get port => _socket.port;
  @override
  int get remotePort => _socket.remotePort;
  @override
  InternetAddress get address => _socket.address;
  @override
  InternetAddress get remoteAddress => _socket.remoteAddress;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
