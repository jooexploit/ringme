// Minimal FFI bindings for TinyASR (Telegram's on-device speech
// recognition, Apache-2.0: https://github.com/dkaraush/tinyasr,
// models https://huggingface.co/TelegramMessenger/TinyASR).
// Only the file-transcription + language-ID entry points Ringme needs.
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

final DynamicLibrary _lib = Platform.isAndroid
    ? DynamicLibrary.open('libtinyasr.so')
    : DynamicLibrary.process();

final class _Models extends Opaque {}

final class _File extends Opaque {}

final class _Lid extends Opaque {}

typedef _LoadFileNative = Pointer<_Models> Function(
    Pointer<Utf8>, Pointer<Utf8>, Pointer<Uint8>, Size);
typedef _LoadFileDart = Pointer<_Models> Function(
    Pointer<Utf8>, Pointer<Utf8>, Pointer<Uint8>, int);
typedef _FreeModelsNative = Void Function(Pointer<_Models>);
typedef _FreeModelsDart = void Function(Pointer<_Models>);
typedef _FileNewNative = Pointer<_File> Function(
    Pointer<_Models>, Pointer<Utf8>, Uint32, Pointer<Uint8>, Size);
typedef _FileNewDart = Pointer<_File> Function(
    Pointer<_Models>, Pointer<Utf8>, int, Pointer<Uint8>, int);
typedef _FilePushNative = Void Function(Pointer<_File>, Pointer<Float>, Size);
typedef _FilePushDart = void Function(Pointer<_File>, Pointer<Float>, int);
typedef _FileFinishNative = Void Function(Pointer<_File>);
typedef _FileFinishDart = void Function(Pointer<_File>);
typedef _FileNextNative = Pointer<Utf8> Function(Pointer<_File>);
typedef _FileNextDart = Pointer<Utf8> Function(Pointer<_File>);
typedef _FileFreeNative = Void Function(Pointer<_File>);
typedef _FileFreeDart = void Function(Pointer<_File>);

typedef _LidLoadNative = Pointer<_Lid> Function(Pointer<Uint8>, Size);
typedef _LidLoadDart = Pointer<_Lid> Function(Pointer<Uint8>, int);
typedef _LidSetVadNative = Int32 Function(Pointer<_Lid>, Pointer<Uint8>, Size);
typedef _LidSetVadDart = int Function(Pointer<_Lid>, Pointer<Uint8>, int);
typedef _LidDetectNative = Int32 Function(Pointer<_Lid>, Pointer<Float>, Size,
    Pointer<Utf8>, Pointer<Uint8>, Size, Pointer<Float>);
typedef _LidDetectDart = int Function(Pointer<_Lid>, Pointer<Float>, int,
    Pointer<Utf8>, Pointer<Uint8>, int, Pointer<Float>);
typedef _LidFreeNative = Void Function(Pointer<_Lid>);
typedef _LidFreeDart = void Function(Pointer<_Lid>);

final _loadFile = _lib.lookupFunction<_LoadFileNative, _LoadFileDart>(
    'tinyasr_load_file');
final _freeModels =
    _lib.lookupFunction<_FreeModelsNative, _FreeModelsDart>('tinyasr_free');
final _fileNew =
    _lib.lookupFunction<_FileNewNative, _FileNewDart>('tinyasr_file_new');
final _filePush =
    _lib.lookupFunction<_FilePushNative, _FilePushDart>('tinyasr_file_push');
final _fileFinish = _lib
    .lookupFunction<_FileFinishNative, _FileFinishDart>('tinyasr_file_finish');
final _fileNext =
    _lib.lookupFunction<_FileNextNative, _FileNextDart>('tinyasr_file_next');
final _fileFree =
    _lib.lookupFunction<_FileFreeNative, _FileFreeDart>('tinyasr_file_free');
final _lidLoad =
    _lib.lookupFunction<_LidLoadNative, _LidLoadDart>('tinylid_load');
final _lidSetVad = _lib
    .lookupFunction<_LidSetVadNative, _LidSetVadDart>('tinylid_set_vad');
final _lidDetect =
    _lib.lookupFunction<_LidDetectNative, _LidDetectDart>('tinylid_detect');
final _lidFree =
    _lib.lookupFunction<_LidFreeNative, _LidFreeDart>('tinylid_free');

String _errText(Pointer<Uint8> err) {
  final bytes = <int>[];
  for (var i = 0; i < 512 && err[i] != 0; i++) {
    bytes.add(err[i]);
  }
  return utf8.decode(bytes, allowMalformed: true);
}

Pointer<Float> _pcmPtr(Float32List pcm) {
  final ptr = calloc<Float>(pcm.length);
  ptr.asTypedList(pcm.length).setAll(0, pcm);
  return ptr;
}

/// Detect which of [candidates] (e.g. "ar-EG,en") is spoken in 16 kHz
/// mono float PCM. Returns the language code, or null on failure.
String? tinyAsrDetectLanguage({
  required Uint8List lidModel,
  required Uint8List vadModel,
  required Float32List pcm,
  required String candidates,
}) {
  final lidPtr = calloc<Uint8>(lidModel.length);
  final vadPtr = calloc<Uint8>(vadModel.length);
  final pcmPtr = _pcmPtr(pcm);
  final candPtr = candidates.toNativeUtf8();
  final outPtr = calloc<Uint8>(32);
  Pointer<_Lid> lid = nullptr;
  try {
    lidPtr.asTypedList(lidModel.length).setAll(0, lidModel);
    vadPtr.asTypedList(vadModel.length).setAll(0, vadModel);
    lid = _lidLoad(lidPtr, lidModel.length);
    if (lid == nullptr) return null;
    _lidSetVad(lid, vadPtr, vadModel.length);
    final rc =
        _lidDetect(lid, pcmPtr, pcm.length, candPtr, outPtr, 32, nullptr);
    if (rc != 0) return null;
    final lang = _errText(outPtr);
    return lang.isEmpty ? null : lang;
  } finally {
    if (lid != nullptr) _lidFree(lid);
    calloc.free(lidPtr);
    calloc.free(vadPtr);
    calloc.free(pcmPtr);
    calloc.free(candPtr);
    calloc.free(outPtr);
  }
}

/// Transcribe 16 kHz mono float PCM with the TinyASR pack at [asrPath]
/// (decompressed .tzf) + Silero VAD at [vadPath], in [language]
/// (e.g. "ar-EG" or "en"). Returns plain text (word timestamps dropped).
String tinyAsrTranscribe({
  required String asrPath,
  required String vadPath,
  required String language,
  required Float32List pcm,
}) {
  final asrPtr = asrPath.toNativeUtf8();
  final vadPtr = vadPath.toNativeUtf8();
  final langPtr = language.toNativeUtf8();
  final errPtr = calloc<Uint8>(512);
  final pcmPtr = _pcmPtr(pcm);
  Pointer<_Models> models = nullptr;
  Pointer<_File> file = nullptr;
  try {
    models = _loadFile(asrPtr, vadPtr, errPtr, 512);
    if (models == nullptr) {
      throw StateError('TinyASR load failed: ${_errText(errPtr)}');
    }
    file = _fileNew(models, langPtr, 4, errPtr, 512);
    if (file == nullptr) {
      throw StateError('TinyASR session failed: ${_errText(errPtr)}');
    }
    _filePush(file, pcmPtr, pcm.length);
    _fileFinish(file);
    final words = <String>[];
    while (true) {
      final chunk = _fileNext(file);
      if (chunk == nullptr) break;
      final text = chunk.toDartString();
      // Chunks are JSON arrays of {text,start,end}; plain text also ok.
      try {
        final decoded = jsonDecode(text);
        if (decoded is List) {
          for (final w in decoded) {
            if (w is Map && w['text'] is String) words.add(w['text'] as String);
          }
          continue;
        }
      } catch (_) {}
      if (text.trim().isNotEmpty) words.add(text.trim());
    }
    return words.join(' ').trim();
  } finally {
    if (file != nullptr) _fileFree(file);
    if (models != nullptr) _freeModels(models);
    calloc.free(asrPtr);
    calloc.free(vadPtr);
    calloc.free(langPtr);
    calloc.free(errPtr);
    calloc.free(pcmPtr);
  }
}
