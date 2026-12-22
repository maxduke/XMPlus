import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

/// Windows CNG owns the SHA-256 state; only a reusable 64 KiB buffer crosses FFI.
class WindowsSha256 {
  static final _library = DynamicLibrary.open('bcrypt.dll');
  static final _open = _library
      .lookupFunction<
        Int32 Function(
          Pointer<Pointer<Void>>,
          Pointer<Utf16>,
          Pointer<Utf16>,
          Uint32,
        ),
        int Function(
          Pointer<Pointer<Void>>,
          Pointer<Utf16>,
          Pointer<Utf16>,
          int,
        )
      >('BCryptOpenAlgorithmProvider');
  static final _create = _library
      .lookupFunction<
        Int32 Function(
          Pointer<Void>,
          Pointer<Pointer<Void>>,
          Pointer<Uint8>,
          Uint32,
          Pointer<Uint8>,
          Uint32,
          Uint32,
        ),
        int Function(
          Pointer<Void>,
          Pointer<Pointer<Void>>,
          Pointer<Uint8>,
          int,
          Pointer<Uint8>,
          int,
          int,
        )
      >('BCryptCreateHash');
  static final _update = _library
      .lookupFunction<
        Int32 Function(Pointer<Void>, Pointer<Uint8>, Uint32, Uint32),
        int Function(Pointer<Void>, Pointer<Uint8>, int, int)
      >('BCryptHashData');
  static final _finish = _library
      .lookupFunction<
        Int32 Function(Pointer<Void>, Pointer<Uint8>, Uint32, Uint32),
        int Function(Pointer<Void>, Pointer<Uint8>, int, int)
      >('BCryptFinishHash');
  static final _destroy = _library
      .lookupFunction<
        Int32 Function(Pointer<Void>),
        int Function(Pointer<Void>)
      >('BCryptDestroyHash');
  static final _close = _library
      .lookupFunction<
        Int32 Function(Pointer<Void>, Uint32),
        int Function(Pointer<Void>, int)
      >('BCryptCloseAlgorithmProvider');

  static void _check(int status) {
    if (status < 0) throw StateError('Windows SHA-256 failed: $status');
  }

  static Future<String> file(
    String path, {
    Future<void> Function()? checkpoint,
  }) => _run(path, null, checkpoint);

  static Future<String> bytes(Uint8List bytes) => _run(null, bytes, null);

  static Future<String> _run(
    String? path,
    Uint8List? bytes,
    Future<void> Function()? checkpoint,
  ) async {
    await checkpoint?.call();
    final replies = ReceivePort();
    final exited = ReceivePort();
    final messages = StreamIterator<Object?>(replies);
    SendPort? commands;
    try {
      await Isolate.spawn(_worker, (
        replies.sendPort,
        path,
        bytes,
      ), onExit: exited.sendPort);
      await messages.moveNext();
      commands = messages.current as SendPort;
      commands.send(true);
      while (await messages.moveNext()) {
        final message = messages.current;
        if (message is String) {
          await checkpoint?.call();
          return message;
        }
        if (message case (Object error, StackTrace stack)) {
          Error.throwWithStackTrace(error, stack);
        }
        await checkpoint?.call();
        commands.send(true);
      }
      throw StateError('Windows SHA-256 worker exited without a digest');
    } finally {
      // The worker yields after each MiB. Let it free its CNG handles and file
      // before the caller may remove source/cache files on cancellation.
      commands?.send(false);
      if (commands != null) await exited.first;
      await messages.cancel();
      replies.close();
      exited.close();
    }
  }

  static Future<void> _worker((SendPort, String?, Uint8List?) request) async {
    final (reply, path, bytes) = request;
    final commands = ReceivePort();
    reply.send(commands.sendPort);
    final algorithm = calloc<Pointer<Void>>();
    final hash = calloc<Pointer<Void>>();
    final name = 'SHA256'.toNativeUtf16();
    final buffer = calloc<Uint8>(64 * 1024);
    final digest = calloc<Uint8>(32);
    RandomAccessFile? file;
    try {
      _check(_open(algorithm, name, nullptr, 0));
      // Windows 7+ allocates/frees the hash object when pbHashObject is NULL.
      _check(_create(algorithm.value, hash, nullptr, 0, nullptr, 0, 0));
      file = path == null ? null : File(path).openSync();
      final view = buffer.asTypedList(64 * 1024);
      var offset = 0;
      await for (final proceed in commands) {
        if (proceed != true) break;
        var processed = 0;
        var finished = false;
        while (processed < 1024 * 1024) {
          final count = file != null
              ? file.readIntoSync(view)
              : (bytes!.length - offset).clamp(0, view.length);
          if (count == 0) {
            finished = true;
            break;
          }
          if (file == null) view.setRange(0, count, bytes!, offset);
          _check(_update(hash.value, buffer, count, 0));
          offset += count;
          processed += count;
        }
        if (finished) {
          _check(_finish(hash.value, digest, 32, 0));
          reply.send(
            digest
                .asTypedList(32)
                .map((v) => v.toRadixString(16).padLeft(2, '0'))
                .join(),
          );
          break;
        }
        reply.send(null);
      }
    } catch (error, stack) {
      reply.send((error, stack));
    } finally {
      try {
        file?.closeSync();
      } finally {
        if (hash.value != nullptr) _destroy(hash.value);
        if (algorithm.value != nullptr) _close(algorithm.value, 0);
        calloc.free(algorithm);
        calloc.free(hash);
        calloc.free(name);
        calloc.free(buffer);
        calloc.free(digest);
        commands.close();
      }
    }
  }
}
