// رنة (Ranna) — MVP
// The phone keeps an outbound WebSocket to the relay. When an AI agent
// calls POST /call on the relay, this app rings with a full-screen
// incoming-call UI; after answering it speaks the message (TTS) and
// offers quick-reply buttons whose choice is sent back to the agent.
//
// MVP limits (see ../README.md): the app must be running (foreground or
// recent) to ring. Production adds FCM wake-up + Android Telecom /
// iOS PushKit+CallKit so it rings like a real phone call even when killed,
// plus one token per agent with first-call approval in the app.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:material_ui/material_ui.dart' hide GlobalMaterialLocalizations;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'l10n.dart';
import 'voice.dart';

void main() {
  // Diagnostic hardening (1.1.2): a startup failure in any plugin must
  // never take the app down before the first frame is visible.
  WidgetsFlutterBinding.ensureInitialized();
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
  };
  runApp(const RannaApp());
}

class RannaApp extends StatelessWidget {
  const RannaApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String>(
      valueListenable: appLang,
      builder: (context, lang, _) => MaterialApp(
      title: 'Ringme',
      locale: Locale(lang),
      supportedLocales: const [Locale('ar'), Locale('en')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(useMaterial3: true).copyWith(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF1ED760),
          brightness: Brightness.dark,
        ),
        scaffoldBackgroundColor: const Color(0xFF121212),
      ),
      home: const HomePage(),
      ),
    );
  }
}

class IncomingCall {
  IncomingCall.fromJson(Map<String, dynamic> json)
      : callId = json['call_id'] as String,
        agentName = (json['agent_name'] ?? 'AI Agent') as String,
        reason = (json['reason'] ?? '') as String,
        message = (json['message'] ?? '') as String,
        urgency = (json['urgency'] ?? 'normal') as String,
        quickReplies = ((json['quick_replies'] as List?) ?? [tr('تمام')])
            .map((e) => e.toString())
            .toList();

  final String callId;
  final String agentName;
  final String reason;
  final String message;
  final String urgency;
  final List<String> quickReplies;
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  final _urlController =
      TextEditingController(text: '');
  final _tokenController = TextEditingController(text: '');
  AudioPlayer? _ringtone;
  FlutterTts? _tts;
  AudioPlayer get ringtone => _ringtone ??= AudioPlayer();
  FlutterTts get tts => _tts ??= FlutterTts();

  Timer? _statusTimer;
  bool _connected = false;
  static const _native = MethodChannel('ringme/native');
  String _lastEvent = tr('لسه مفيش مكالمات');
  IncomingCall? _call;
  bool _answered = false;
  final _replyController = TextEditingController();
  bool _listening = false;
  final _recorder = AudioRecorder();
  String _voiceStatus = '';
  bool _splash = true;
  bool _onboarding = false;
  Map<String, bool> _perms = const {};
  int _step = 0;
  bool _allowCalls = true;
  Map<String, bool> _models = const {};
  String _downloadStatus = '';
  double? _downloadFraction;
  bool _downloading = false;
  String _testStatus = '';
  bool _testing = false;
  bool _creatingToken = false;
  bool _managingToken = false;
  String _tokenStatus = '';
  List<Map<String, dynamic>> _agents = [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Future<void>.delayed(const Duration(milliseconds: 1400), () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final seen = prefs.getBool('seen_onboarding') ?? false;
        appLang.value = prefs.getString('lang') ?? 'en';
        if (mounted) {
          setState(() {
            _splash = false;
            _onboarding = !seen;
          });
        }
      } catch (_) {
        if (mounted) setState(() => _splash = false);
      }
    });
    // Let the UI draw first; only then touch native/plugins, one by one,
    // each isolated so a failure cannot exit the app on open.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await Future<void>.delayed(const Duration(seconds: 1));
      if (!mounted) return;
      await _initNative();
      if (!mounted) return;
      await _loadSettings();
    });
    // TTS setup must never block or crash startup.
    () async {
      try {
        await tts.setLanguage('ar-EG');
        await tts.setSpeechRate(0.5);
      } catch (_) {}
    }();
  }

  Future<void> _initNative() async {
    _native.setMethodCallHandler((call) async {
      if (!mounted) return null;
      switch (call.method) {
        case 'onIncomingCall':
          final raw = call.arguments as String?;
          if (raw != null) _onIncomingCall(raw);
        case 'onCallEnded':
          if (_call != null) _endCall(tr('المكالمة خلصت'));
        case 'onStatus':
          setState(() => _connected = call.arguments == true);
        case 'onSpeechResult':
          setState(() {
            _listening = false;
            _replyController.text = (call.arguments as String?) ?? '';
          });
          if (_replyController.text.trim().isNotEmpty) _confirmCustomReply();
        case 'onSpeechError':
          setState(() {
            _listening = false;
            _lastEvent = tr('التعرف على الصوت ما اشتغلش، اكتب ردك يدوي');
          });
      }
      return null;
    });
    try {
      await _native.invokeMethod('requestPermissions');
      final canFull = await _native.invokeMethod<bool>('canUseFullScreenIntent');
      if (canFull == false && mounted) {
        setState(() => _lastEvent =
            tr('فعّل صلاحية الإشعارات بملء الشاشة من إعدادات التطبيق عشان المكالمة تظهر فوق القفل'));
      }
    } catch (_) {}
  }

  Future<void> _loadSettings() async {
    try {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _urlController.text = prefs.getString('relay_url') ?? _urlController.text;
      _tokenController.text = prefs.getString('token') ?? _tokenController.text;
      _allowCalls = prefs.getBool('allow_calls') ?? true;
    });
    if (_allowCalls) await _startService();
    _refreshModels();
    _loadAgents();
    } catch (_) {
      try { if (_allowCalls) await _startService(); } catch (_) {}
    }
    // Pick up a call that rang while the UI was closed.
    try {
      final pending = await _native.invokeMethod<String>('getPendingCall');
      if (pending != null && mounted && _call == null) _onIncomingCall(pending);
    } catch (_) {}
    _refreshPerms();
    _statusTimer?.cancel();
    _statusTimer = Timer.periodic(const Duration(seconds: 3), (_) async {
      try {
        final ok = await _native.invokeMethod<bool>('getStatus');
        if (mounted && ok != null && ok != _connected) {
          setState(() => _connected = ok);
        }
      } catch (_) {}
    });
  }

  Future<void> _saveSettings() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('relay_url', _urlController.text.trim());
      await prefs.setString('token', _tokenController.text.trim());
    } catch (_) {}
  }

  Future<void> _startService({bool restart = false}) async {
    await _saveSettings();
    try {
      await _native.invokeMethod('startService', {
        'relay_url': _urlController.text.trim(),
        'token': _tokenController.text.trim(),
        'restart': restart,
      });
    } catch (_) {}
  }


  Future<void> _refreshModels() async {
    try {
      final m = await VoiceModels.modelsStatus();
      if (mounted) setState(() => _models = m);
    } catch (_) {}
  }

  Future<void> _setAllowCalls(bool value) async {
    setState(() => _allowCalls = value);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('allow_calls', value);
      await _saveSettings();
      await _native.invokeMethod('setAllowCalls', {
        'allow': value,
        'relay_url': _urlController.text.trim(),
        'token': _tokenController.text.trim(),
      });
      if (!value && mounted) setState(() => _connected = false);
    } catch (_) {}
  }

  static const _promptTemplate = '''
انت تقدر ترن على موبايل صاحبك عن طريق تطبيق «رنة» (Ringme) لما تحتاج قراره أو رده بسرعة.

ازاي ترن:
ابعت طلب POST على:
{{RELAY_URL}}/call

الهيدرز:
Authorization: Bearer {{TOKEN}}
Content-Type: application/json
User-Agent: <اسمك>/1.0   (لازم User-Agent مخصص، الافتراضي بيترفض)

الجسم JSON:
{
  "agent_name": "اسمك",
  "reason": "سبب المكالمة باختصار",
  "message": "الرسالة اللي هتتقال بصوت على الموبايل (عربي أو إنجليزي)",
  "urgency": "normal",
  "quick_replies": ["تمام كمّل", "استنى", "بعدين"]
}

- urgency ممكن تبقى "normal" أو "high" للحاجات المهمة بس.
- quick_replies: من 2 لـ 4 اختيارات قصيرة يقدر يرد بيها بضغطة، وهو يقدر كمان يرد بكتابة أو بصوته.
- الطلب بيستنى لحد ما يرد (لحد 60 ثانية)، والرد بيجيلك JSON فيه status:
  accepted (رد، ومعاه reply لو اختار أو كتب رد) / rejected (رفض) / snoozed (أجّل) / no_answer (ما ردش).
  لو الموبايل مش متصل أو الرنين موقوف هيرجع 503 no phone connected.

امتى ترن:
- لما تحتاج قرار أو موافقة ومش قادر تكمل من غيرها.
- لما تخلص شغل مهم أو يحصل خطأ محتاج تدخله.
- ما ترنش على حاجات تافهة أو متكررة، وما ترنش أكتر من مرة على نفس الموضوع من غير رد.

تحذير: التوكن اللي فوق ده مفتاح الرنين، ما تشاركهوش مع أي حد تاني.
''';

  static const _promptTemplateEn = """
You can ring your owner's phone through the Ringme app when you need their decision or a quick reply.

How to ring:
Send a POST request to:
{{RELAY_URL}}/call

Headers:
Authorization: Bearer {{TOKEN}}
Content-Type: application/json
User-Agent: <your-name>/1.0   (a custom User-Agent is required)

JSON body:
{
  "agent_name": "your name",
  "reason": "short reason for the call",
  "message": "message spoken aloud on the phone (Arabic or English)",
  "urgency": "normal",
  "quick_replies": ["OK, continue", "Wait", "Later"]
}

- urgency: "normal", or "high" for important things only.
- quick_replies: 2-4 short tap options; the owner can also reply by typing or speaking.
- The request waits for the reply (up to 60 seconds) and returns JSON with status: accepted (with reply) / rejected / snoozed / no_answer. If the phone is offline or ringing is off: 503 no phone connected.

When to ring:
- When you need a decision or approval and can't continue without it.
- When important work finishes, or an error needs the owner's input.
- Don't ring for trivial or repeated things, and don't ring more than once about the same topic without a reply.

Warning: the token above is the ring key. Never share it with anyone.
""";

  String _agentPrompt() {
    final token = _tokenController.text.trim();
    var relay = _urlController.text.trim();
    relay = relay.replaceFirst('wss://', 'https://').replaceFirst('ws://', 'http://');
    if (relay.endsWith('/')) relay = relay.substring(0, relay.length - 1);
    if (relay.isEmpty) relay = 'https://ringme-relay.<your-subdomain>.workers.dev';
    return (isAr ? _promptTemplate : _promptTemplateEn)
        .replaceAll('{{RELAY_URL}}', relay)
        .replaceAll('{{TOKEN}}', token.isEmpty ? '<TOKEN>' : token);
  }

  Future<void> _copyPrompt() async {
    await Clipboard.setData(ClipboardData(text: _agentPrompt()));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(tr('اتنسخ البرومبت ✅ الصقه لأي AI agent'))));
    }
  }

  Future<void> _sharePrompt() async {
    try {
      await _native.invokeMethod('shareText', {'text': _agentPrompt()});
    } catch (_) {
      await _copyPrompt();
    }
  }

  Future<void> _downloadModel(bool tts) async {
    if (_downloading) return;
    setState(() { _downloading = true; _downloadStatus = tr('بيبدأ التنزيل…'); _downloadFraction = null; });
    try {
      void prog(String label, double f) {
        if (mounted) {
          setState(() {
            _downloadStatus = '$label ${(f * 100).round()}%';
            _downloadFraction = f;
          });
        }
      }
      if (tts) {
        await VoiceModels.ensureTts(onProgress: prog);
      } else {
        await VoiceModels.ensureStt(onProgress: prog);
      }
      if (mounted) setState(() => _downloadStatus = tr('خلص ✅ بيشتغل من غير نت بعد كده'));
    } catch (e) {
      if (mounted) setState(() => _downloadStatus = tr('التنزيل فشل، جرّب تاني لما النت يتحسن'));
    } finally {
      if (mounted) setState(() { _downloading = false; _downloadFraction = null; });
      _refreshModels();
    }
  }

  Future<void> _createToken() async {
    if (_creatingToken) return;
    if (_urlController.text.trim().isEmpty) {
      setState(() => _testStatus = tr('حط عنوان الـ relay بتاعك الأول — انشره على Cloudflare بتاعك مجانًا (الخطوات في README المشروع) وبعدين الصق عنوانه هنا'));
      return;
    }
    setState(() { _creatingToken = true; _testStatus = tr('بنعملك توكن جديد…'); });
    try {
      var base = _urlController.text.trim();
      base = base.replaceFirst('wss://', 'https://').replaceFirst('ws://', 'http://');
      if (base.endsWith('/')) base = base.substring(0, base.length - 1);
      final client = HttpClient();
      final req = await client.postUrl(Uri.parse('$base/register'));
      req.headers.contentType = ContentType.json;
      req.headers.set('User-Agent', 'Ringme-App/1.5');
      req.write('{}');
      final res = await req.close();
      final body = await res.transform(utf8.decoder).join();
      client.close();
      final data = jsonDecode(body) as Map<String, dynamic>;
      final token = data['token'] as String?;
      if (res.statusCode != 201 || token == null || token.isEmpty) {
        throw Exception('register ${res.statusCode}');
      }
      _tokenController.text = token;
      await _saveSettings();
      if (mounted) {
        setState(() => _testStatus = tr('اتعمل توكنك ✅ ده مفتاح الرنين بتاعك، هيظهر في البرومبت اللي هتديه للـ AI'));
      }
      await _testConnection();
    } catch (_) {
      if (mounted) {
        setState(() => _testStatus = tr('ما قدرناش نعمل التوكن — اتأكد من عنوان الـ relay بتاعك ومن النت وجرّب تاني'));
      }
    } finally {
      if (mounted) setState(() => _creatingToken = false);
    }
  }

  String _relayBase() {
    var base = _urlController.text.trim();
    base = base.replaceFirst('wss://', 'https://').replaceFirst('ws://', 'http://');
    if (base.endsWith('/')) base = base.substring(0, base.length - 1);
    return base;
  }

  Future<(int, Map<String, dynamic>)> _postAuthed(String path) async {
    final client = HttpClient();
    try {
      final req = await client.postUrl(Uri.parse('${_relayBase()}$path'));
      req.headers.contentType = ContentType.json;
      req.headers.set('User-Agent', 'Ringme-App/1.7');
      req.headers.set('Authorization', 'Bearer ${_tokenController.text.trim()}');
      req.write('{}');
      final res = await req.close();
      final body = await res.transform(utf8.decoder).join();
      Map<String, dynamic> data = {};
      try { data = jsonDecode(body) as Map<String, dynamic>; } catch (_) {}
      return (res.statusCode, data);
    } finally {
      client.close();
    }
  }

  Future<bool> _confirm(String title, String body, String action) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('إلغاء'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true),
              child: Text(action)),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _rotateToken() async {
    if (_managingToken || _tokenController.text.trim().isEmpty) return;
    final ok = await _confirm(
      tr('تجديد التوكن؟'),
      tr('هيتعمل توكن جديد والقديم هيتلغي فورًا. أي agent معاه التوكن القديم مش هيقدر يرن عليك، فلازم تديله البرومبت الجديد.'),
      tr('جدّد التوكن'),
    );
    if (!ok) return;
    setState(() { _managingToken = true; _tokenStatus = tr('بنعملك توكن جديد…'); });
    try {
      final (code, data) = await _postAuthed('/rotate');
      final token = data['token'] as String?;
      if (code == 403) {
        setState(() => _tokenStatus = tr('التوكن ده قديم (legacy) ومش بيتلغي من التطبيق — غيّر سر RINGME_TOKEN في الـ relay بتاعك.'));
        return;
      }
      if (code != 200 || token == null || token.isEmpty) {
        throw Exception('rotate $code');
      }
      _tokenController.text = token;
      await _saveSettings();
      setState(() => _tokenStatus = tr('اتجدد التوكن ✅ القديم اتلغى، انسخ البرومبت الجديد واديه للـ agents بتوعك.'));
      await _startService(restart: true);
    } catch (_) {
      if (mounted) {
        setState(() => _tokenStatus = tr('ما قدرناش نجدد التوكن — اتأكد من عنوان الـ relay والنت وجرّب تاني. التوكن القديم لسه شغال.'));
      }
    } finally {
      if (mounted) setState(() => _managingToken = false);
    }
  }

  Future<void> _revokeToken() async {
    if (_managingToken || _tokenController.text.trim().isEmpty) return;
    final ok = await _confirm(
      tr('إلغاء التوكن؟'),
      tr('التوكن هيتلغي فورًا ومحدش هيقدر يرن عليك بيه. تقدر تعمل توكن جديد بعدين من خطوات الإعداد.'),
      tr('الغي التوكن'),
    );
    if (!ok) return;
    setState(() { _managingToken = true; _tokenStatus = tr('بنلغي التوكن…'); });
    try {
      final (code, _) = await _postAuthed('/revoke');
      if (code == 403) {
        setState(() => _tokenStatus = tr('التوكن ده قديم (legacy) ومش بيتلغي من التطبيق — غيّر سر RINGME_TOKEN في الـ relay بتاعك.'));
        return;
      }
      if (code != 200) throw Exception('revoke $code');
      _tokenController.text = '';
      await _saveSettings();
      try { await _native.invokeMethod('stopService'); } catch (_) {}
      setState(() {
        _connected = false;
        _tokenStatus = tr('اتلغى التوكن ✅ محدش يقدر يرن عليك دلوقتي. اعمل توكن جديد من خطوات الإعداد لما تحتاج.');
      });
    } catch (_) {
      if (mounted) {
        setState(() => _tokenStatus = tr('ما قدرناش نلغي التوكن — اتأكد من عنوان الـ relay والنت وجرّب تاني.'));
      }
    } finally {
      if (mounted) setState(() => _managingToken = false);
    }
  }


  Future<void> _testConnection() async {
    if (_tokenController.text.trim().isEmpty) {
      setState(() => _testStatus = tr('اعمل توكن الأول أو الصق توكن موجود'));
      return;
    }
    setState(() { _testing = true; _testStatus = tr('بيجرّب الاتصال…'); });
    await _setAllowCalls(true);
    await _startService(restart: true);
    var ok = false;
    for (var i = 0; i < 10 && !ok; i++) {
      await Future<void>.delayed(const Duration(seconds: 1));
      try { ok = await _native.invokeMethod<bool>('getStatus') ?? false; } catch (_) {}
    }
    if (mounted) {
      setState(() {
        _testing = false;
        _connected = ok;
        _testStatus = ok
            ? tr('متصل ✅ موبايلك جاهز يستقبل رنة')
            : tr('لسه مش متصل — اتأكد من التوكن والنت وجرّب تاني');
      });
    }
  }


  Future<void> _loadAgents() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('agents_history');
      if (raw != null && mounted) {
        setState(() => _agents = (jsonDecode(raw) as List)
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList());
      }
    } catch (_) {}
  }

  Future<void> _recordAgent(String name, String reason, String status) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final now = DateTime.now();
      final list = List<Map<String, dynamic>>.from(_agents);
      list.removeWhere((a) => a['name'] == name);
      list.insert(0, {
        'name': name,
        'reason': reason,
        'status': status,
        'time': now.toIso8601String(),
      });
      final trimmed = list.take(20).toList();
      await prefs.setString('agents_history', jsonEncode(trimmed));
      if (mounted) setState(() => _agents = trimmed);
    } catch (_) {}
  }

  String _agentTime(String? iso) {
    final t = DateTime.tryParse(iso ?? '');
    if (t == null) return '';
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return tr('دلوقتي');
    if (d.inMinutes < 60) return tr('من ${d.inMinutes} دقيقة');
    if (d.inHours < 24) return tr('من ${d.inHours} ساعة');
    return '${t.day}/${t.month} ${t.hour}:${t.minute.toString().padLeft(2, '0')}';
  }

  Widget _agentsCard() {
    return Card(
      margin: const EdgeInsets.only(top: 20),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.smart_toy_outlined, color: Color(0xFF1ED760)),
                SizedBox(width: 8),
                Expanded(
                  child: Text(tr('الـ agents اللي رنوا عليك'),
                      style: TextStyle(
                          fontSize: 17, fontWeight: FontWeight.bold)),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
                tr('دي قائمة اللي اتصلوا بيك فعلًا من التطبيق ده. كلهم بيستخدموا نفس التوكن دلوقتي؛ توكن خاص لكل agent جاي في خطوة الإنتاج.'),
                style: TextStyle(color: Colors.white70, height: 1.6)),
            const SizedBox(height: 10),
            if (_agents.isEmpty)
              Text(tr('لسه مفيش agent رن عليك — أول مكالمة هتظهر هنا.'),
                  style: TextStyle(color: Colors.white54))
            else
              for (final a in _agents)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: CircleAvatar(
                    backgroundColor: const Color(0xFF173D24),
                    child: Text(
                      (a['name'] as String? ?? '?').characters.first,
                      style: const TextStyle(color: Color(0xFF1ED760)),
                    ),
                  ),
                  title: Text(a['name'] as String? ?? 'AI Agent',
                      style: const TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: Text(
                      '${a['reason'] ?? ''}${(a['status'] as String?)?.isNotEmpty == true ? ' • ${a['status']}' : ''}',
                      style: const TextStyle(height: 1.5)),
                  trailing: Text(_agentTime(a['time'] as String?),
                      style: const TextStyle(color: Colors.white54)),
                ),
          ],
        ),
      ),
    );
  }

  void _onIncomingCall(String raw) {
    final msg = jsonDecode(raw) as Map<String, dynamic>;
    if (msg['type'] != 'incoming_call') return;
    final incoming = IncomingCall.fromJson(msg);
    _recordAgent(incoming.agentName, incoming.reason, tr('بيرن دلوقتي'));
    setState(() {
      _call = incoming;
      _answered = false;
      _connected = true;
    });
    // Ringtone/vibration/full-screen notification are handled natively
    // by RingService so they work with the UI closed too.
  }

  void _answer() {
    _ringtone?.stop();
    _native.invokeMethod('stopRinging').catchError((_) => null);
    setState(() => _answered = true);
    if (_call != null && _call!.message.isNotEmpty) {
      _speakMessage(_call!.message);
    }
  }

  Future<void> _speakMessage(String text) async {
    try {
      final file = await VoiceModels.synthesize(text,
          onProgress: (label, f) {
        if (mounted) {
          setState(() =>
              _voiceStatus = tr('$label ${(f * 100).round()}% — مرة واحدة بس'));
        }
      });
      if (mounted) setState(() => _voiceStatus = '');
      await ringtone.play(DeviceFileSource(file.path));
    } catch (e) {
      // Fallback: native TTS (may be silent if no voice installed).
      try {
        await tts.setLanguage(VoiceModels.isArabic(text) ? 'ar-EG' : 'en-US');
        await tts.speak(text);
      } catch (_) {}
      if (mounted) {
        setState(() => _voiceStatus = tr('الصوت المحلي ما اشتغلش: $e'));
      }
    }
  }

  Future<void> _startListening() async {
    if (_listening) {
      // Stop recording and transcribe on-device.
      setState(() => _listening = false);
      try {
        final path = await _recorder.stop();
        if (path == null) return;
        setState(() => _voiceStatus = tr('بيحوّل كلامك لنص…'));
        final text = await VoiceModels.transcribe(path,
            onProgress: (label, f) {
          if (mounted) {
            setState(() =>
                _voiceStatus = tr('$label ${(f * 100).round()}% — مرة واحدة بس'));
          }
        });
        if (!mounted) return;
        setState(() {
          _voiceStatus = '';
          _replyController.text = text;
        });
        if (text.isNotEmpty) {
          _confirmCustomReply();
        } else {
          setState(() => _lastEvent = tr('ما سمعتش كلام واضح، جرّب تاني أو اكتب'));
        }
      } catch (e) {
        if (mounted) {
          setState(() {
            _voiceStatus = '';
            _lastEvent = tr('التعرف على الصوت فشل، اكتب ردك يدوي');
          });
        }
      }
      return;
    }
    try {
      if (!await _recorder.hasPermission()) {
        await _native.invokeMethod('requestMicrophone');
        if (mounted) {
          setState(() => _lastEvent = tr('فعّل صلاحية الميكروفون من قائمة الصلاحيات'));
        }
        return;
      }
      final dir = await getApplicationSupportDirectory();
      await _recorder.start(
        const RecordConfig(
          encoder: AudioEncoder.wav,
          sampleRate: 16000,
          numChannels: 1,
        ),
        path: '${dir.path}/reply.wav',
      );
      if (mounted) setState(() => _listening = true);
    } catch (_) {
      if (mounted) {
        setState(() => _lastEvent = tr('الميكروفون مش متاح، اكتب ردك يدوي'));
      }
    }
  }

  void _confirmCustomReply() {
    final text = _replyController.text.trim();
    if (text.isEmpty || _call == null) return;
    showDialog<void>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
        child: AlertDialog(
          title: Text(tr('ابعت الرد ده؟')),
          content: Text(text, style: const TextStyle(fontSize: 17, height: 1.6)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(tr('عدّل')),
            ),
            FilledButton(
              onPressed: () {
                Navigator.pop(ctx);
                _replyController.clear();
                _respond('accepted', text);
              },
              child: Text(tr('ابعت')),
            ),
          ],
        ),
      ),
    );
  }

  void _respond(String status, [String? reply]) {
    final call = _call;
    if (call == null) return;
    _native.invokeMethod('respond', {
      'call_id': call.callId,
      'status': status,
      'reply': reply,
    }).catchError((_) => null);
    _recordAgent(call.agentName, call.reason, switch (status) {
      'accepted' => tr('رديت عليه'),
      'snoozed' => tr('أجلته'),
      _ => tr('رفضته'),
    });
    _endCall(switch (status) {
      'accepted' => '${tr('رديت على')} ${call.agentName}${reply != null ? ': $reply' : ''} ✅',
      'snoozed' => tr('أجلت مكالمة ${call.agentName} ⏰'),
      _ => tr('رفضت مكالمة ${call.agentName} ✖'),
    });
  }

  void _endCall(String event) {
    _ringtone?.stop();
    _native.invokeMethod('stopRinging').catchError((_) => null);
    _tts?.stop();
    setState(() {
      _call = null;
      _answered = false;
      _lastEvent = event;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshPerms();
  }

  Future<void> _refreshPerms() async {
    try {
      final raw = await _native.invokeMethod<Map>('getPermissionStatus');
      if (raw != null && mounted) {
        setState(() => _perms = raw.map(
            (k, v) => MapEntry(k.toString(), v == true)));
      }
    } catch (_) {}
  }

  Future<void> _finishOnboarding() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('seen_onboarding', true);
    } catch (_) {}
    if (mounted) setState(() { _onboarding = false; _step = 0; });
    _refreshPerms();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _refreshPerms();
    _statusTimer?.cancel();
    _ringtone?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
      child: _splash
          ? _buildSplash()
          : _onboarding
              ? _buildOnboarding()
              : _call == null
                  ? _buildHome()
                  : _buildCallScreen(_call!),
    );
  }

  Widget _buildSplash() {
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(36),
              child: Image.asset('assets/logo.png', width: 140, height: 140),
            ),
            const SizedBox(height: 24),
            Text(tr('رنة'),
                style: TextStyle(fontSize: 42, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            Text(tr('خلي الـ AI agent بتاعك يرن عليك'),
                style: TextStyle(color: Colors.white70, fontSize: 16)),
            const SizedBox(height: 32),
            const CircularProgressIndicator(color: Color(0xFF1ED760)),
          ],
        ),
      ),
    );
  }

  Widget _buildOnboarding() {
    final titles = [
      tr('أهلًا بيك في رنة 🌵'),
      tr('الصلاحيات'),
      tr('الصوت على موبايلك'),
      tr('ربط الـ agent بتاعك'),
      tr('انسخ البرومبت'),
    ];
    final corePerms = _perms['notifications'] == true &&
        _perms['fullScreen'] == true;
    final hasToken = _tokenController.text.trim().isNotEmpty;
    final canNext = switch (_step) {
      1 => corePerms,
      3 => hasToken && _connected,
      _ => true,
    };
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Image.asset('assets/logo.png', width: 44, height: 44),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(titles[_step],
                        style: const TextStyle(
                            fontSize: 24, fontWeight: FontWeight.bold)),
                  ),
                  Text('${_step + 1} / ${titles.length}',
                      style: const TextStyle(color: Colors.white54)),
                ],
              ),
              const SizedBox(height: 14),
              LinearProgressIndicator(
                value: (_step + 1) / titles.length,
                color: const Color(0xFF1ED760),
                backgroundColor: Colors.white12,
                minHeight: 6,
                borderRadius: BorderRadius.circular(3),
              ),
              const SizedBox(height: 18),
              Expanded(
                child: SingleChildScrollView(child: _wizardStep(corePerms)),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  if (_step > 0)
                    OutlinedButton(
                      onPressed: () => setState(() => _step--),
                      child: Text(tr('رجوع')),
                    ),
                  const Spacer(),
                  if (_step == 2)
                    TextButton(
                      onPressed: _downloading
                          ? null
                          : () => setState(() => _step++),
                      child: Text(tr('تخطي دلوقتي')),
                    ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: !canNext
                        ? null
                        : () {
                            if (_step < titles.length - 1) {
                              setState(() => _step++);
                              if (_step == 1) _refreshPerms();
                              if (_step == 2) _refreshModels();
                            } else {
                              _finishOnboarding();
                            }
                          },
                    style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 28, vertical: 14)),
                    child: Text(
                        _step == titles.length - 1 ? tr('ادخل التطبيق') : tr('التالي'),
                        style: const TextStyle(fontSize: 17)),
                  ),
                ],
              ),
              if (!canNext && _step == 1)
                Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text(
                      tr('فعّل الإشعارات والمكالمة بملء الشاشة عشان تقدر تكمل — دوس «فعّل» وهي هتطلبها أو توديك لمكانها.'),
                      style: TextStyle(color: Colors.amber, height: 1.6)),
                ),
              if (!canNext && _step == 3)
                Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text(
                      tr('دوس «اعملّي توكن» وهيتعمل ويتجرب الاتصال لوحده، ولما يبقى أخضر كمّل.'),
                      style: TextStyle(color: Colors.amber, height: 1.6)),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _wizardStep(bool corePerms) {
    switch (_step) {
      case 0:
        final items = [
          (Icons.phone_in_talk, tr('الـ agent يرن عليك'),
              tr('أي AI agent معاه التوكن يقدر يرن على موبايلك زي مكالمة حقيقية، حتى والتطبيق مقفول.')),
          (Icons.record_voice_over, tr('اسمع ورد بصوتك'),
              tr('الرسالة بتتقال بصوت عربي أو إنجليزي على موبايلك، وتقدر ترد بزرار سريع أو تكتب أو تتكلم ويتحول كلامك لنص تأكده قبل ما يتبعت.')),
          (Icons.toggle_on, tr('انت المتحكم'),
              tr('في زرار كبير في التطبيق: سامح للذكاء الاصطناعي يرن عليك أو امنعه في أي وقت.')),
          (Icons.lock, tr('التوكن هو المفتاح'),
              tr('ما تشاركش التوكن مع حد ما تثقش فيه؛ اللي معاه التوكن يقدر يرن عليك.')),
        ];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _langSwitcher(),
            const SizedBox(height: 16),
            Text(
                tr('رنة بتخلي الـ AI agent بتاعك يرن عليك لما يحتاجك، بدل ما يستناك تفتح الشات. هنظبط كل حاجة في خطوات بسيطة:'),
                style: TextStyle(fontSize: 16, height: 1.7, color: Colors.white70)),
            const SizedBox(height: 16),
            for (final (icon, title, body) in items)
              Card(
                margin: const EdgeInsets.only(bottom: 12),
                child: ListTile(
                  leading: CircleAvatar(
                    backgroundColor: const Color(0xFF173D24),
                    child: Icon(icon, color: const Color(0xFF1ED760)),
                  ),
                  title: Text(title,
                      style: const TextStyle(
                          fontWeight: FontWeight.bold, fontSize: 17)),
                  subtitle: Text(body, style: const TextStyle(height: 1.6)),
                ),
              ),
          ],
        );
      case 1:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
                tr('دوس «فعّل» على أي صلاحية ناقصة، وهي هتطلبها منك أو توديك لمكانها بالظبط في الإعدادات. لما ترجع هتلاقيها خضرا لوحدها.'),
                style: TextStyle(fontSize: 16, height: 1.7, color: Colors.white70)),
            _permissionChecklist(),
          ],
        );
      case 2:
        final ttsReady = _models['tts_ar'] == true && _models['tts_en'] == true;
        final sttReady = _models['stt'] == true;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
                tr('الصوت بيشتغل على موبايلك نفسه من غير نت بعد التنزيل. نزّل اللي تحتاجه دلوقتي، أو تخطى وهيتنزل أول مرة تستخدمه.'),
                style: TextStyle(fontSize: 16, height: 1.7, color: Colors.white70)),
            const SizedBox(height: 16),
            _modelCard(
              icon: Icons.volume_up,
              title: tr('صوت الرسالة (عربي + إنجليزي)'),
              body: tr('حوالي 134MB مرة واحدة — عشان تسمع رسالة الـ agent بصوت واضح.'),
              ready: ttsReady,
              onDownload: () => _downloadModel(true),
            ),
            _modelCard(
              icon: Icons.mic_none,
              title: tr('موديل الميكروفون'),
              body: tr('حوالي 103MB مرة واحدة — عشان ترد بصوتك ويتحول كلامك لنص عربي أو إنجليزي.'),
              ready: sttReady,
              onDownload: () => _downloadModel(false),
            ),
            if (_downloadStatus.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(_downloadStatus, style: const TextStyle(color: Colors.amber)),
              if (_downloadFraction != null) ...[
                const SizedBox(height: 8),
                LinearProgressIndicator(
                    value: _downloadFraction,
                    color: const Color(0xFF1ED760),
                    backgroundColor: Colors.white12),
              ],
            ],
          ],
        );
      case 3:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
                tr('رنة مفتوحة المصدر وبتشتغل على الـ relay بتاعك انت: انشره مجانًا على حساب Cloudflare بتاعك (خطوات بسيطة في README المشروع على GitHub)، والصق عنوانه هنا. بعدين دوس «اعملّي توكن» وهنعملك توكن خاص بيك ونسجّله عند الـ relay بتاعك، ونديك برومبت جاهز لأي AI agent.'),
                style: TextStyle(fontSize: 16, height: 1.7, color: Colors.white70)),
            const SizedBox(height: 16),
            TextField(
              controller: _urlController,
              decoration: InputDecoration(
                labelText: tr('عنوان الـ relay بتاعك'),
                hintText: 'wss://ringme-relay.<your-subdomain>.workers.dev',
                border: OutlineInputBorder(),
              ),
              textDirection: TextDirection.ltr,
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: _creatingToken ? null : _createToken,
              icon: const Icon(Icons.key),
              label: Text(_creatingToken
                  ? tr('بنعمل التوكن…')
                  : (_tokenController.text.trim().isEmpty
                      ? tr('اعملّي توكن')
                      : tr('اعمل توكن جديد'))),
              style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 16)),
            ),
            if (_tokenController.text.trim().isNotEmpty) ...[
              const SizedBox(height: 14),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(tr('التوكن بتاعك (سرّي)'),
                          style: TextStyle(fontWeight: FontWeight.bold)),
                      const SizedBox(height: 8),
                      SelectableText(_tokenController.text.trim(),
                          textDirection: TextDirection.ltr,
                          style: const TextStyle(fontFamily: 'monospace')),
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: () async {
                          await Clipboard.setData(ClipboardData(
                              text: _tokenController.text.trim()));
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                    content: Text(tr('اتنسخ التوكن ✅'))));
                          }
                        },
                        icon: const Icon(Icons.copy),
                        label: Text(tr('انسخ التوكن')),
                      ),
                    ],
                  ),
                ),
              ),
            ],
            const SizedBox(height: 8),
            ExpansionTile(
              title: Text(tr('عندي توكن أصلًا (متقدم)')),
              children: [
                TextField(
                  controller: _tokenController,
                  decoration: InputDecoration(
                    labelText: tr('التوكن'),
                    hintText: tr('الصق التوكن هنا'),
                    border: OutlineInputBorder(),
                  ),
                  textDirection: TextDirection.ltr,
                  onChanged: (_) => setState(() {}),
                ),
                const SizedBox(height: 12),
              ],
            ),
            const SizedBox(height: 14),
            FilledButton.tonalIcon(
              onPressed: _testing ? null : _testConnection,
              icon: Icon(_connected ? Icons.check_circle : Icons.wifi_tethering),
              label: Text(_testing ? tr('بيجرّب…') : tr('جرّب الاتصال')),
            ),
            if (_testStatus.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(_testStatus,
                  style: TextStyle(
                      color: _connected ? const Color(0xFF1ED760) : Colors.amber,
                      fontSize: 16)),
            ],
          ],
        );
      default:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
                tr('انسخ البرومبت ده واديه لأي AI agent، وهو هيفهم ازاي يرن عليك وامتى. البرومبت فيه التوكن بتاعك، فما تبعتهوش لحد ما تثقش فيه.'),
                style: TextStyle(fontSize: 16, height: 1.7, color: Colors.white70)),
            const SizedBox(height: 16),
            _promptCard(),
            const SizedBox(height: 16),
            _finalChecklist(corePerms),
          ],
        );
    }
  }

  Widget _modelCard({
    required IconData icon,
    required String title,
    required String body,
    required bool ready,
    required VoidCallback onDownload,
  }) {
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            CircleAvatar(
              backgroundColor: const Color(0xFF173D24),
              child: Icon(icon, color: const Color(0xFF1ED760)),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: const TextStyle(
                          fontWeight: FontWeight.bold, fontSize: 16)),
                  const SizedBox(height: 4),
                  Text(body, style: const TextStyle(color: Colors.white70, height: 1.5)),
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (ready)
              const Icon(Icons.check_circle, color: Color(0xFF1ED760))
            else
              FilledButton.tonal(
                onPressed: _downloading ? null : onDownload,
                child: Text(tr('نزّل')),
              ),
          ],
        ),
      ),
    );
  }

  Widget _promptCard() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.content_paste, color: Color(0xFF1ED760)),
                SizedBox(width: 8),
                Expanded(
                  child: Text(tr('برومبت للـ AI agent'),
                      style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
                tr('انسخه والصقه لأي AI agent عشان يعرف يرن عليك. فيه التوكن بتاعك، فخليه سر بينك وبين اللي تثق فيه.'),
                style: TextStyle(color: Colors.white70, height: 1.6)),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _copyPrompt,
                    icon: const Icon(Icons.copy),
                    label: Text(tr('انسخ البرومبت')),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton.tonalIcon(
                    onPressed: _sharePrompt,
                    icon: const Icon(Icons.share),
                    label: Text(tr('شارك')),
                  ),
                ),
              ],
            ),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: Text(tr('شوف البرومبت')),
              children: [
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1A1A1A),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: SelectableText(_agentPrompt(),
                      style: const TextStyle(fontSize: 13, height: 1.6)),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _finalChecklist(bool corePerms) {
    final rows = <(String, bool)>[
      (tr('الصلاحيات الأساسية مفعّلة'), corePerms),
      (tr('صوت الرسالة جاهز'), _models['tts_ar'] == true && _models['tts_en'] == true),
      (tr('موديل الميكروفون جاهز'), _models['stt'] == true),
      (tr('متصل بالـ relay'), _connected),
    ];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(tr('كل حاجة جاهزة؟'),
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            for (final (label, ok) in rows)
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                leading: Icon(ok ? Icons.check_circle : Icons.radio_button_unchecked,
                    color: ok ? const Color(0xFF1ED760) : Colors.white38),
                title: Text(label),
                subtitle: ok ? null : Text(tr('اختياري — تقدر تكمله بعدين من التطبيق')),
              ),
          ],
        ),
      ),
    );
  }


  Widget _permissionChecklist() {
    final defs = <(String, String, String, String)>[
      ('notifications', tr('الإشعارات'), tr('عشان تشوف إن في مكالمة واردة'),
          'openNotificationSettings'),
      ('fullScreen', tr('المكالمة بملء الشاشة'), tr('تظهر فوق شاشة القفل زي مكالمة حقيقية'),
          'openFullScreenSettings'),
      ('microphone', tr('الميكروفون'), tr('عشان ترد بصوتك على الـ agent'),
          'requestMicrophone'),
      ('battery', tr('التشغيل في الخلفية'), tr('تفضل متصلة على طول من غير ما النظام يوقفها'),
          'requestIgnoreBatteryOptimizations'),
    ];
    final allOk = defs.every((d) => _perms[d.$1] == true);
    return Card(
      margin: const EdgeInsets.only(top: 20),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(allOk ? Icons.verified : Icons.shield_outlined,
                    color: allOk ? const Color(0xFF1ED760) : Colors.amber),
                const SizedBox(width: 8),
                Text(
                  allOk ? tr('كل الصلاحيات تمام ✅') : tr('صلاحيات ناقصة'),
                  style: const TextStyle(
                      fontSize: 17, fontWeight: FontWeight.bold),
                ),
              ],
            ),
            if (!allOk) ...[
              const SizedBox(height: 6),
              Text(tr('دوس على أي واحدة وهي هتطلبها أو توديك لمكانها بالظبط.'),
                  style: TextStyle(color: Colors.white70)),
            ],
            const SizedBox(height: 10),
            for (final (key, title, body, method) in defs)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  _perms[key] == true
                      ? Icons.check_circle
                      : Icons.error_outline,
                  color: _perms[key] == true
                      ? const Color(0xFF1ED760)
                      : Colors.amber,
                ),
                title: Text(title),
                subtitle: Text(body),
                trailing: _perms[key] == true
                    ? null
                    : FilledButton.tonal(
                        onPressed: () async {
                          try {
                            await _native.invokeMethod(method);
                          } catch (_) {}
                          Future<void>.delayed(
                              const Duration(seconds: 1), _refreshPerms);
                        },
                        child: Text(tr('فعّل')),
                      ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _langSwitcher() {
    return SegmentedButton<String>(
      segments: const [
        ButtonSegment(value: 'ar', label: Text('العربية')),
        ButtonSegment(value: 'en', label: Text('English')),
      ],
      selected: {appLang.value},
      onSelectionChanged: (sel) async {
        appLang.value = sel.first;
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString('lang', sel.first);
        } catch (_) {}
        if (mounted) setState(() {});
      },
    );
  }

  Widget _buildHome() {
    return Scaffold(
      appBar: AppBar(title: Row(children: [ClipRRect(borderRadius: BorderRadius.circular(8), child: Image.asset('assets/logo.png', width: 34, height: 34)), const SizedBox(width: 10), Text(tr('رنة'))])),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.circle,
                    size: 14,
                    color: _connected && _allowCalls ? const Color(0xFF1ED760) : Colors.redAccent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(!_allowCalls
                      ? tr('الرنين موقوف من الزرار اللي تحت')
                      : _connected
                          ? tr('متصل على طول في الخلفية — تقدر تقفل التطبيق والـ agent يرن عليك')
                          : tr('غير متصل — بيحاول يوصل…')),
                ),
              ],
            ),

            const SizedBox(height: 16),
            _langSwitcher(),
            const SizedBox(height: 20),
            Card(
              color: _allowCalls ? const Color(0xFF173D24) : const Color(0xFF2A2A2A),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _allowCalls,
                  onChanged: _setAllowCalls,
                  activeThumbColor: const Color(0xFF1ED760),
                  title: Text(tr('سامح للذكاء الاصطناعي يرن عليا'),
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                  subtitle: Text(_allowCalls
                      ? tr('مفتوح — الـ agent يقدر يرن عليك في أي وقت')
                      : tr('مقفول — محدش هيقدر يرن عليك لحد ما تفتحه')),
                ),
              ),
            ),
            const SizedBox(height: 24),
            TextField(
              controller: _urlController,
              decoration: InputDecoration(
                labelText: tr('عنوان الـ relay'),
                hintText: 'wss://ringme-relay.<your-subdomain>.workers.dev',
                border: OutlineInputBorder(),
              ),
              textDirection: TextDirection.ltr,
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _tokenController,
              decoration: InputDecoration(
                labelText: tr('التوكن'),
                border: OutlineInputBorder(),
              ),
              textDirection: TextDirection.ltr,
            ),
            const SizedBox(height: 14),
            FilledButton(
              onPressed: () {
                setState(() => _connected = false);
                _startService(restart: true);
              },
              child: Text(tr('حفظ وإعادة الاتصال')),
            ),
            if (_tokenController.text.trim().isNotEmpty) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _managingToken ? null : _rotateToken,
                      icon: const Icon(Icons.refresh),
                      label: Text(tr('جدّد التوكن')),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _managingToken ? null : _revokeToken,
                      icon: const Icon(Icons.block),
                      label: Text(tr('الغي التوكن')),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                tr('لو التوكن اتسرب: جدّده فيتلغي القديم فورًا، أو الغيه خالص. بعد التجديد انسخ البرومبت الجديد للـ agents.'),
                style: const TextStyle(color: Colors.white54, height: 1.5),
              ),
            ],
            if (_tokenStatus.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(_tokenStatus,
                  style: const TextStyle(color: Colors.amber, height: 1.5)),
            ],
            const SizedBox(height: 28),
            Text('${tr('آخر حدث:')} $_lastEvent',
                style: const TextStyle(color: Colors.white70)),
            Card(
              margin: const EdgeInsets.only(top: 20),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(tr('تجربة الصوت المحلي'),
                        style: TextStyle(
                            fontSize: 17, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 6),
                    Text(
                        tr('أول مرة هينزّل موديل الصوت (حوالي 67MB) وبعدها بيشتغل من غير نت.'),
                        style: TextStyle(color: Colors.white70)),
                    if (_voiceStatus.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text(_voiceStatus,
                          style: const TextStyle(color: Colors.amber)),
                    ],
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: FilledButton.tonalIcon(
                            onPressed: () => _speakMessage(
                                tr('أهلًا! أنا شوكي، وده صوت رنة المحلي بالعربي.')),
                            icon: const Icon(Icons.volume_up),
                            label: Text(tr('اسمع الصوت')),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: FilledButton.tonalIcon(
                            onPressed: _startListening,
                            icon: Icon(
                                _listening ? Icons.stop : Icons.mic_none),
                            label: Text(_listening
                                ? tr('إيقاف وتحويل')
                                : tr('جرّب الميكروفون')),
                          ),
                        ),
                      ],
                    ),
                    if (_replyController.text.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Text(tr('سمعتك بتقول: ${_replyController.text}'),
                          style: const TextStyle(fontSize: 16)),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 20),
            _promptCard(),
            _agentsCard(),
            _permissionChecklist(),
            const SizedBox(height: 16),
            OutlinedButton.icon(
              onPressed: () {
                _refreshPerms();
                _refreshModels();
                setState(() { _step = 0; _onboarding = true; });
              },
              icon: const Icon(Icons.restart_alt),
              label: Text(tr('إعادة خطوات الإعداد')),
            ),
            const SizedBox(height: 20),
            Text(
              tr('تقدر تقفل التطبيق عادي — هتفضل متصلة في الخلفية والـ agent يقدر يرن عليك.'),
              style: TextStyle(color: Colors.white54, height: 1.6),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCallScreen(IncomingCall call) {
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            children: [
              const SizedBox(height: 40),
              ClipRRect(
                borderRadius: BorderRadius.circular(28),
                child: Image.asset('assets/logo.png', width: 112, height: 112),
              ),
              const SizedBox(height: 20),
              Text(call.agentName,
                  style: const TextStyle(
                      fontSize: 30, fontWeight: FontWeight.bold)),
              const SizedBox(height: 6),
              Text(
                _answered
                    ? tr('المكالمة شغالة')
                    : (call.reason.isEmpty ? tr('مكالمة واردة') : call.reason),
                style: const TextStyle(fontSize: 17, color: Colors.white70),
                textAlign: TextAlign.center,
              ),
              if (call.urgency == 'high')
                Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Chip(
                    label: Text(tr('مهم 🔴')),
                    backgroundColor: Color(0xFF5A1414),
                  ),
                ),
              const SizedBox(height: 28),
              if (_answered) ...[
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: const Color(0xFF242424),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Text(call.message,
                      style: const TextStyle(fontSize: 18, height: 1.7)),
                ),
                const SizedBox(height: 20),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  alignment: WrapAlignment.center,
                  children: [
                    for (final text in call.quickReplies)
                      OutlinedButton(
                        onPressed: () => _respond('accepted', text),
                        child: Text(text, style: const TextStyle(fontSize: 16)),
                      ),
                  ],
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _replyController,
                        decoration: InputDecoration(
                          labelText: tr('رد مخصص… اكتب أو اتكلم'),
                          border: OutlineInputBorder(),
                        ),
                        minLines: 1,
                        maxLines: 3,
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton.filled(
                      onPressed: _startListening,
                      icon: Icon(_listening ? Icons.stop : Icons.mic_none),
                      tooltip: tr('اتكلم'),
                    ),
                    const SizedBox(width: 4),
                    IconButton.filled(
                      onPressed: _confirmCustomReply,
                      icon: const Icon(Icons.send),
                      tooltip: tr('ابعت الرد'),
                    ),
                  ],
                ),
                if (_voiceStatus.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(_voiceStatus,
                        style: const TextStyle(color: Colors.amber)),
                  ),
                if (_listening)
                  Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: Text(tr('بيسجّل… اتكلم عربي أو إنجليزي ودوس إيقاف لما تخلص'),
                        style: TextStyle(color: Colors.white70)),
                  ),
              ],
              const Spacer(),
              if (!_answered)
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    _callButton(Icons.call_end, Colors.red, tr('رفض'),
                        () => _respond('rejected')),
                    _callButton(Icons.snooze, Colors.grey.shade700, tr('بعدين'),
                        () => _respond('snoozed')),
                    _callButton(Icons.call, const Color(0xFF1ED760), tr('رد'),
                        _answer),
                  ],
                )
              else
                _callButton(Icons.call_end, Colors.red, tr('إنهاء'),
                    () => _respond('accepted')),
              const SizedBox(height: 30),
            ],
          ),
        ),
      ),
    );
  }

  Widget _callButton(
      IconData icon, Color color, String label, VoidCallback onTap) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        FloatingActionButton.large(
          heroTag: label,
          backgroundColor: color,
          onPressed: onTap,
          child: Icon(icon, color: Colors.white, size: 32),
        ),
        const SizedBox(height: 8),
        Text(label),
      ],
    );
  }
}
