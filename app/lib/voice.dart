// On-device voice: sherpa-onnx (k2-fsa) Piper TTS + Whisper STT.
// Models download on first use (progress reported), then work offline:
//   Piper Arabic  vits-piper-ar_JO-kareem-low   ~67 MB tar.bz2
//   Piper English vits-piper-en_US-amy-low      ~67 MB tar.bz2
//   Whisper tiny multilingual int8 (ar+en)      ~103 MB total files
// Native Android TTS/STT are only a fallback: on the owner's phone
// Google voice search is unavailable for ar-EG and no Arabic TTS
// voice is installed, which is why this exists.
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

typedef Progress = void Function(String label, double fraction);

class VoiceModels {
  static bool _bindingsReady = false;

  static void _init() {
    if (!_bindingsReady) {
      sherpa.initBindings();
      _bindingsReady = true;
    }
  }

  static Future<Directory> _modelsDir() async {
    final base = await getApplicationSupportDirectory();
    final dir = Directory('${base.path}/models');
    await dir.create(recursive: true);
    return dir;
  }

  static Future<File> _download(
      String url, File dest, String label, Progress? onProgress) async {
    if (await dest.exists() && await dest.length() > 100000) return dest;
    final tmp = File('${dest.path}.part');
    final client = HttpClient();
    try {
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set('User-Agent', 'Ringme/1.3');
      final res = await req.close();
      if (res.statusCode != 200) {
        throw HttpException('download failed ${res.statusCode} for $label');
      }
      final total = res.contentLength;
      var received = 0;
      final sink = tmp.openWrite();
      await for (final chunk in res) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) onProgress?.call(label, received / total);
      }
      await sink.close();
      await tmp.rename(dest.path);
      return dest;
    } finally {
      client.close(force: true);
    }
  }

  /// Download + extract a sherpa tar.bz2 model archive if needed.
  /// Returns the extracted model directory.
  static Future<Directory> _ensureArchive(
      String name, String url, String label, Progress? onProgress) async {
    final models = await _modelsDir();
    final dir = Directory('${models.path}/$name');
    if (await dir.exists() &&
        await dir.list().any((e) => e.path.endsWith('.onnx'))) {
      return dir;
    }
    final archiveFile = File('${models.path}/$name.tar.bz2');
    await _download(url, archiveFile, label, onProgress);
    onProgress?.call('$label: بيفك الضغط…', 1);
    final bytes = await archiveFile.readAsBytes();
    final tar = BZip2Decoder().decodeBytes(bytes);
    final decoded = TarDecoder().decodeBytes(tar);
    for (final entry in decoded) {
      // Strip the top-level folder of the archive.
      final parts = entry.name.split('/');
      final rel = parts.length > 1 ? parts.sublist(1).join('/') : entry.name;
      if (rel.isEmpty) continue;
      final out = File('${dir.path}/$rel');
      if (entry.isFile) {
        await out.create(recursive: true);
        await out.writeAsBytes(entry.content as List<int>);
      }
    }
    await archiveFile.delete().catchError((_) => archiveFile);
    return dir;
  }

  static bool isArabic(String text) =>
      RegExp(r'[\u0600-\u06FF]').hasMatch(text);

  static const ttsArName = 'vits-piper-ar_JO-kareem-low';
  static const ttsEnName = 'vits-piper-en_US-amy-low';

  static Future<bool> _archiveReady(String name) async {
    final models = await _modelsDir();
    final dir = Directory('${models.path}/$name');
    return await dir.exists() &&
        await dir.list().any((e) => e.path.endsWith('.onnx'));
  }

  /// Which on-device models are already downloaded.
  static Future<Map<String, bool>> modelsStatus() async {
    final models = await _modelsDir();
    final whisper = Directory('${models.path}/whisper-tiny');
    Future<bool> big(String n) async {
      final f = File('${whisper.path}/$n');
      return await f.exists() && await f.length() > 100000;
    }
    return {
      'tts_ar': await _archiveReady(ttsArName),
      'tts_en': await _archiveReady(ttsEnName),
      'stt': await big('tiny-encoder.int8.onnx') &&
          await big('tiny-decoder.int8.onnx'),
    };
  }

  /// Download Piper TTS voices (Arabic + English) with progress.
  static Future<void> ensureTts({Progress? onProgress}) async {
    for (final (name, label) in [
      (ttsArName, 'تنزيل الصوت العربي'),
      (ttsEnName, 'تنزيل الصوت الإنجليزي'),
    ]) {
      await _ensureArchive(name,
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/$name.tar.bz2',
        label, onProgress);
    }
  }

  /// Download Whisper tiny STT model files with progress.
  static Future<void> ensureStt({Progress? onProgress}) async {
    final models = await _modelsDir();
    final dir = Directory('${models.path}/whisper-tiny');
    await dir.create(recursive: true);
    const base =
        'https://huggingface.co/csukuangfj/sherpa-onnx-whisper-tiny/resolve/main';
    for (final f in [
      'tiny-encoder.int8.onnx',
      'tiny-decoder.int8.onnx',
      'tiny-tokens.txt',
    ]) {
      await _download('$base/$f', File('${dir.path}/$f'),
          'تنزيل موديل الميكروفون', onProgress);
    }
  }

  /// Synthesize [text] to a wav file with Piper; returns the file.
  static Future<File> synthesize(String text, {Progress? onProgress}) async {
    _init();
    final arabic = isArabic(text);
    final name = arabic ? 'vits-piper-ar_JO-kareem-low' : 'vits-piper-en_US-amy-low';
    final label = arabic ? 'تنزيل الصوت العربي' : 'تنزيل الصوت الإنجليزي';
    final dir = await _ensureArchive(
      name,
      'https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/$name.tar.bz2',
      label,
      onProgress,
    );
    final onnx = await dir
        .list()
        .where((e) => e.path.endsWith('.onnx'))
        .cast<File>()
        .first;
    final config = sherpa.OfflineTtsConfig(
      model: sherpa.OfflineTtsModelConfig(
        vits: sherpa.OfflineTtsVitsModelConfig(
          model: onnx.path,
          tokens: '${dir.path}/tokens.txt',
          dataDir: '${dir.path}/espeak-ng-data',
        ),
        numThreads: 2,
        debug: false,
      ),
    );
    final tts = sherpa.OfflineTts(config);
    try {
      final audio = tts.generate(text: text, sid: 0, speed: 1.0);
      final models = await _modelsDir();
      final out = File('${models.path}/tts-out.wav');
      sherpa.writeWave(
        filename: out.path,
        samples: audio.samples,
        sampleRate: audio.sampleRate,
      );
      return out;
    } finally {
      tts.free();
    }
  }

  static sherpa.OfflineRecognizer? _recognizer;

  /// Transcribe a 16 kHz mono wav file with Whisper tiny (ar+en).
  static Future<String> transcribe(String wavPath,
      {Progress? onProgress}) async {
    _init();
    if (_recognizer == null) {
      final models = await _modelsDir();
      final dir = Directory('${models.path}/whisper-tiny');
      await dir.create(recursive: true);
      const base =
          'https://huggingface.co/csukuangfj/sherpa-onnx-whisper-tiny/resolve/main';
      final encoder = await _download('$base/tiny-encoder.int8.onnx',
          File('${dir.path}/tiny-encoder.int8.onnx'), 'تنزيل موديل التعرف على الصوت', onProgress);
      final decoder = await _download('$base/tiny-decoder.int8.onnx',
          File('${dir.path}/tiny-decoder.int8.onnx'), 'تنزيل موديل التعرف على الصوت', onProgress);
      final tokens = await _download('$base/tiny-tokens.txt',
          File('${dir.path}/tiny-tokens.txt'), 'تنزيل موديل التعرف على الصوت', onProgress);
      _recognizer = sherpa.OfflineRecognizer(
        sherpa.OfflineRecognizerConfig(
          model: sherpa.OfflineModelConfig(
            whisper: sherpa.OfflineWhisperModelConfig(
              encoder: encoder.path,
              decoder: decoder.path,
              language: '', // auto-detect Arabic / English
              task: 'transcribe',
            ),
            tokens: tokens.path,
            numThreads: 2,
            debug: false,
          ),
        ),
      );
    }
    final wave = sherpa.readWave(wavPath);
    final stream = _recognizer!.createStream();
    try {
      stream.acceptWaveform(samples: wave.samples, sampleRate: wave.sampleRate);
      _recognizer!.decode(stream);
      return _recognizer!.getResult(stream).text.trim();
    } finally {
      stream.free();
    }
  }
}
