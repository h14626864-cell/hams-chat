import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_pcm_sound/flutter_pcm_sound.dart';
import 'package:record/record.dart';

const liveModel = 'gemini-live-1';

class LiveScreen extends StatefulWidget {
  final String apiKey, memory;
  const LiveScreen({super.key, required this.apiKey, required this.memory});
  @override
  State<LiveScreen> createState() => _LiveState();
}

class _LiveState extends State<LiveScreen> {
  final mic = AudioRecorder();
  WebSocket? socket;
  StreamSubscription? audio;
  String status = 'بوصّل…';
  bool closed = false;
  bool generating = false, skip = false;
  DateTime playUntil = DateTime(0);

  /// المايك مقفول طول ما الصوت شغال (وشوية بعده عشان الصدى)
  bool get speaking => DateTime.now()
      .isBefore(playUntil.add(const Duration(milliseconds: 400)));

  Future<void> interrupt() async {
    skip = generating;
    await FlutterPcmSound.release();
    await player();
    playUntil = DateTime(0);
  }

  @override
  void initState() {
    super.initState();
    start();
  }

  void say(String s) {
    if (mounted) setState(() => status = s);
  }

  Future<void> player() => FlutterPcmSound.setup(sampleRate: 24000, channelCount: 1);

  Future<void> start() async {
    try {
      if (!await mic.hasPermission()) return say('اسمح للتطبيق يستخدم المايك');
      await player();
      final s = await WebSocket.connect(
          'wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent?key=${widget.apiKey}');
      if (closed) return s.close();
      socket = s;
      s.listen(receive,
          onDone: () => say('الاتصال اتقفل ${s.closeReason ?? ''}'),
          onError: (_) => say('مشكلة في الاتصال'));
      s.add(jsonEncode({
        'setup': {
          'model': 'models/$liveModel',
          'generationConfig': {'responseModalities': ['AUDIO']},
          'systemInstruction': {
            'parts': [{'text': 'رد بلهجة المستخدم وباختصار. ${widget.memory}'}]
          }
        }
      }));
    } catch (_) {
      say('مقدرتش أبدأ الصوت، جرّب مفتاح تاني');
    }
  }

  Future<void> receive(dynamic raw) async {
    final data = jsonDecode(raw is String ? raw : utf8.decode(raw));
    if (data['setupComplete'] != null && audio == null) {
      final stream = await mic.startStream(const RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: 16000,
          numChannels: 1,
          echoCancel: true));
      audio = stream.listen((chunk) => socket?.add(jsonEncode({
            'realtimeInput': {
              'audio': {
                'data': base64Encode(speaking ? List.filled(chunk.length, 0) : chunk),
                'mimeType': 'audio/pcm;rate=16000'
              }
            }
          })));
      say('اتكلم، أنا سامعك');
    }
    final content = data['serverContent'];
    if (content?['interrupted'] == true) await interrupt();
    if (content?['turnComplete'] == true ||
        content?['interrupted'] == true) {
      generating = skip = false;
    }
    for (final p in content?['modelTurn']?['parts'] ?? []) {
      final d = p['inlineData']?['data'];
      if (d == null || closed) continue;
      generating = true;
      if (skip) continue;
      final bytes = base64Decode(d);
      // 24000 عينة × 2 بايت = 48 بايت في كل ملي ثانية
      final now = DateTime.now();
      playUntil = (playUntil.isAfter(now) ? playUntil : now)
          .add(Duration(milliseconds: bytes.length ~/ 48));
      FlutterPcmSound.feed(
          PcmArrayInt16(bytes: bytes.buffer.asByteData()));
    }
  }

  @override
  void dispose() {
    closed = true;
    audio?.cancel();
    mic.dispose();
    socket?.close();
    FlutterPcmSound.release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Hams لايف')),
        body: Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.graphic_eq, size: 96),
          Padding(padding: const EdgeInsets.all(24), child: Text(status)),
          TextButton.icon(
              onPressed: interrupt,
              icon: const Icon(Icons.front_hand),
              label: const Text('قاطعه')),
          FilledButton.icon(
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.call_end),
              label: const Text('إنهاء')),
        ])),
      );
}
