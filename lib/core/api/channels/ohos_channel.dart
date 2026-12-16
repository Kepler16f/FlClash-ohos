import 'dart:async';
import 'dart:typed_data';

import 'package:fl_clash/core/api/frame_channel.dart';

/// Bridges JSON-RPC session frames across the OHOS MethodChannel to VpnExtAbility.
final class OhosRpcFrameChannel implements SessionFrameChannel {
  OhosRpcFrameChannel({
    required Future<int> Function() openSession,
    required Future<bool> Function(int session, Uint8List frame) sendFrame,
    required Future<void> Function(int session) closeSession,
  }) : _openSession = openSession,
       _sendFrame = sendFrame,
       _closeSession = closeSession;

  final Future<int> Function() _openSession;
  final Future<bool> Function(int session, Uint8List frame) _sendFrame;
  final Future<void> Function(int session) _closeSession;

  final StreamController<Uint8List> _frames =
      StreamController<Uint8List>.broadcast();
  final StreamController<ChannelEvent> _events =
      StreamController<ChannelEvent>.broadcast();

  int _session = 0;
  int _generation = 0;
  bool _connecting = false;
  bool _closed = false;

  @override
  Stream<Uint8List> get frames => _frames.stream;

  @override
  Stream<ChannelEvent> get events => _events.stream;

  @override
  int? get generation => _session == 0 ? null : _generation;

  @override
  void connect() {
    if (_closed || _session != 0 || _connecting) {
      return;
    }
    _connecting = true;
    unawaited(_connect());
  }

  Future<void> _connect() async {
    try {
      final session = await _openSession();
      if (_closed || !_connecting) {
        if (session != 0) {
          unawaited(_closeSession(session));
        }
        return;
      }
      _connecting = false;
      if (session == 0) {
        _events.add(
          ChannelDisconnected(
            _generation,
            error: StateError('The Core did not open a session'),
          ),
        );
        return;
      }
      _session = session;
      _events.add(ChannelConnected(++_generation));
    } catch (error) {
      _connecting = false;
      if (!_closed) {
        _events.add(ChannelDisconnected(_generation, error: error));
      }
    }
  }

  void receiveFrame(int session, Uint8List frame) {
    if (_closed || session != _session || _session == 0) {
      return;
    }
    _frames.add(frame);
  }

  @override
  void disconnect([Object? error]) {
    _connecting = false;
    final session = _session;
    if (session == 0) {
      if (error != null && !_closed) {
        _events.add(ChannelDisconnected(_generation, error: error));
      }
      return;
    }
    _session = 0;
    unawaited(_closeSession(session));
    _events.add(ChannelDisconnected(_generation, error: error));
  }

  @override
  Future<int> waitUntilConnected(Duration timeout) {
    final live = generation;
    if (live != null) {
      return Future.value(live);
    }
    return events
        .firstWhere((event) => event is ChannelConnected)
        .then((event) => (event as ChannelConnected).generation)
        .timeout(timeout);
  }

  @override
  void send(List<int> frame) {
    final session = _session;
    if (session == 0) {
      throw StateError('The Core session is closed');
    }
    final data = frame is Uint8List ? frame : Uint8List.fromList(frame);
    unawaited(
      _sendFrame(session, data).then(
        (ok) {
          if (!ok && _session == session) {
            disconnect(StateError('The Core session send failed'));
          }
        },
        onError: (Object error) {
          if (_session == session) {
            disconnect(error);
          }
        },
      ),
    );
  }

  @override
  Future<void> close() async {
    _closed = true;
    disconnect();
    await _frames.close();
    await _events.close();
  }
}
