import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'gemini.dart';
import 'live.dart';

ThemeData look(Brightness b) => ThemeData(
    colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xFF3D3BCB), brightness: b));

void main() => runApp(MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: look(Brightness.light),
      darkTheme: look(Brightness.dark),
      builder: (c, w) =>
          Directionality(textDirection: TextDirection.rtl, child: w!),
      home: const Chat(),
    ));

/// اتجاه النص حسب أول حرف
TextDirection dirOf(String t) =>
    RegExp(r'^[^A-Za-z\u0600-\u06FF]*[A-Za-z]').hasMatch(t)
        ? TextDirection.ltr
        : TextDirection.rtl;

class Chat extends StatefulWidget {
  const Chat({super.key});
  @override
  State<Chat> createState() => _ChatState();
}

class _ChatState extends State<Chat> {
  final ai = Gemini();
  final store = const FlutterSecureStorage();
  final input = TextEditingController();
  List<Map<String, dynamic>> msgs = [];
  List<Map> files = [];
  List<String> names = [];
  bool busy = false, imageMode = false;
  String status = '', partial = '';

  @override
  void initState() {
    super.initState();
    load();
  }

  String chatId = '${DateTime.now().millisecondsSinceEpoch}';
  List<File> chats = [];

  Future<Directory> get folder async =>
      Directory('${(await getApplicationDocumentsDirectory()).path}/chats')
          .create();

  Future<List<String>> lines(String key) async =>
      (await store.read(key: key) ?? '')
          .split('\n')
          .where((e) => e.isNotEmpty)
          .toList();

  Future<void> load() async {
    ai.keys = await lines('keys');
    ai.memory = await lines('memory');
    ai.log = await lines('log');
    await refreshChats();
    if (chats.isNotEmpty) await open(chats.first);
    if (mounted) setState(() {});
  }

  Future<void> refreshChats() async {
    chats = (await folder).listSync().whereType<File>().toList()
      ..sort((a, b) => b.path.compareTo(a.path));
  }

  Future<void> open(File f) async {
    final data = List<Map<String, dynamic>>.from(
        jsonDecode(await f.readAsString()));
    setState(() {
      msgs = data;
      chatId = f.uri.pathSegments.last.replaceAll('.json', '');
    });
  }

  Future<void> save() async {
    await File('${(await folder).path}/$chatId.json')
        .writeAsString(jsonEncode(msgs));
    await refreshChats();
  }

  String title(File f) {
    try {
      return (jsonDecode(f.readAsStringSync())[0]['parts'] as List).last['text'];
    } catch (_) {
      return 'محادثة';
    }
  }

  void showList(String name, List<String> items, String key) {
    showModalBottomSheet(
        context: context,
        showDragHandle: true,
        builder: (c) => StatefulBuilder(
            builder: (c, refresh) => ListView(children: [
                  ListTile(
                      title: Text(name),
                      trailing: TextButton(
                          onPressed: () async {
                            items.clear();
                            await store.delete(key: key);
                            refresh(() {});
                          },
                          child: const Text('مسح الكل'))),
                  for (var i = items.length - 1; i >= 0; i--)
                    ListTile(
                        title: Text(items[i]),
                        trailing: IconButton(
                            icon: const Icon(Icons.close),
                            onPressed: () async {
                              items.removeAt(i);
                              await store.write(
                                  key: key, value: items.join('\n'));
                              refresh(() {});
                            })),
                ])));
  }

  Widget drawer() => Drawer(
          child: SafeArea(
              child: ListView(children: [
        ListTile(
            leading: const Icon(Icons.psychology),
            title: const Text('الذاكرة'),
            onTap: () => showList('الذاكرة', ai.memory, 'memory')),
        ListTile(
            leading: const Icon(Icons.history),
            title: const Text('سجل الأفعال'),
            onTap: () => showList('سجل الأفعال', ai.log, 'log')),
        const Divider(),
        for (final f in chats)
          ListTile(
              title:
                  Text(title(f), maxLines: 1, overflow: TextOverflow.ellipsis),
              onTap: busy
                  ? null
                  : () {
                      Navigator.pop(context);
                      open(f);
                    },
              trailing: IconButton(
                  tooltip: 'حذف المحادثة',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: busy
                      ? null
                      : () async {
                          if (f.path.endsWith('/$chatId.json')) newChat();
                          await f.delete();
                          await refreshChats();
                          if (mounted) setState(() {});
                        })),
      ])));

  Future<void> pick() async {
    final r = await FilePicker.pickFiles(allowMultiple: true, withData: true);
    if (r == null) return;
    const types = {
      'png': 'image/png', 'jpg': 'image/jpeg', 'jpeg': 'image/jpeg',
      'webp': 'image/webp', 'pdf': 'application/pdf',
      'mp3': 'audio/mp3', 'mp4': 'video/mp4'
    };
    setState(() {
      for (final f in r.files) {
        names.add(f.name);
        files.add({
          'inlineData': {
            'mimeType': types[f.extension?.toLowerCase()] ?? 'text/plain',
            'data': base64Encode(f.bytes!)
          }
        });
      }
    });
  }

  Future<void> send() async {
    final text = input.text.trim();
    if (busy || (text.isEmpty && files.isEmpty)) return;
    final msg = <String, dynamic>{
      'role': 'user',
      'names': [...names],
      'parts': [...files, {'text': text.isEmpty ? 'حلل المرفقات' : text}]
    };
    setState(() {
      msgs.add(msg);
      busy = true;
      status = 'بفكر…';
      input.clear();
      files = [];
      names = [];
    });
    try {
      final history = <Map>[
        for (final x in msgs) {'role': x['role'], 'parts': x['parts']}
      ];
      var out = '';
      var images = <String>[];
      var made = <String>[];
      if (imageMode) {
        for (final p in await ai.send(history, image: true)) {
          if (p['text'] != null && p['thought'] != true) out += p['text'];
          if (p['inlineData'] != null) images.add(p['inlineData']['data']);
        }
      } else {
        final root = await getApplicationDocumentsDirectory();
        final dir = await Directory('${root.path}/agent').create();
        ai.onText = (t) {
          if (mounted) setState(() => partial = t);
        };
        final r = await ai.agent(history, dir, (t) {
          if (mounted) {
            setState(() {
              status = t;
              partial = '';
            });
          }
        });
        (out, images, made) = (r.text, r.images, r.files);
      }
      msgs.add({
        'role': 'model',
        'parts': [{'text': out.isEmpty ? 'تم' : out}],
        'images': images,
        'files': made
      });
      await save();
    } catch (e) {
      msgs.remove(msg);
      input.text = text;
      names = List<String>.from(msg['names']);
      files = List<Map>.from((msg['parts'] as List).where((p) => p['inlineData'] != null));
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$e')));
      }
    }
    await store.write(key: 'memory', value: ai.memory.join('\n'));
    await store.write(key: 'log', value: ai.log.join('\n'));
    if (mounted) {
      setState(() {
        busy = false;
        partial = '';
      });
    }
  }

  Future<void> share(String name, List<int> bytes) async {
    final safe = name.split(RegExp(r'[/\\]')).last;
    final f = File('${(await getTemporaryDirectory()).path}/$safe');
    await f.writeAsBytes(bytes);
    await SharePlus.instance.share(ShareParams(files: [XFile(f.path)]));
  }

  void settings() {
    final key = TextEditingController();
    showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (c) => StatefulBuilder(builder: (c, refresh) {
              Future<void> update(void Function() change) async {
                change();
                ai.current = 0;
                await store.write(key: 'keys', value: ai.keys.join('\n'));
                if (c.mounted) refresh(() {});
                if (mounted) setState(() {});
              }

              return Padding(
                padding: EdgeInsets.fromLTRB(
                    16, 0, 16, MediaQuery.viewInsetsOf(c).bottom + 16),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text('مفاتيح Gemini وOpenRouter (${ai.keys.length})',
                      style: Theme.of(c).textTheme.titleLarge),
                  Flexible(
                      child: ListView(shrinkWrap: true, children: [
                    for (final k in ai.keys)
                      ListTile(
                        leading: const Icon(Icons.key),
                        title: Text(
                            '••••${k.length > 4 ? k.substring(k.length - 4) : k}',
                            textDirection: TextDirection.ltr),
                        trailing: IconButton(
                            tooltip: 'حذف المفتاح',
                            icon: const Icon(Icons.delete_outline),
                            onPressed: () => update(() => ai.keys.remove(k))),
                      ),
                  ])),
                  TextField(
                    controller: key,
                    obscureText: true,
                    textDirection: TextDirection.ltr,
                    decoration: InputDecoration(
                        labelText: 'الصق مفتاح جديد',
                        border: const OutlineInputBorder(),
                        suffixIcon: IconButton(
                            tooltip: 'إضافة',
                            icon: const Icon(Icons.add),
                            onPressed: () {
                              final v = key.text.trim();
                              if (v.isEmpty || ai.keys.contains(v)) return;
                              update(() => ai.keys.add(v));
                              key.clear();
                            })),
                  ),
                ]),
              );
            }));
  }

  void newChat() => setState(() {
        msgs = [];
        chatId = '${DateTime.now().millisecondsSinceEpoch}';
      });

  Widget bubble(Map m) {
    final me = m['role'] == 'user';
    final text = (m['parts'] as List).last['text'] as String;
    final made = RegExp(r'```file:(.+?)\n([\s\S]*?)```').allMatches(text);
    final colors = Theme.of(context).colorScheme;
    final body = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (final n in (m['names'] ?? []) as List)
        Chip(avatar: const Icon(Icons.attach_file), label: Text(n)),
      Directionality(
          textDirection: dirOf(text),
          child: MarkdownBody(data: text, selectable: true)),
      for (final b in (m['images'] ?? []) as List) ...[
        const SizedBox(height: 8),
        ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Image.memory(base64Decode(b), gaplessPlayback: true)),
        TextButton.icon(
            onPressed: () => share('image.png', base64Decode(b)),
            icon: const Icon(Icons.share),
            label: const Text('مشاركة الصورة')),
      ],
      for (final String path in (m['files'] ?? []) as List)
        Card(
            child: ListTile(
                leading: const Icon(Icons.description_outlined),
                title: Text(path.split('/').last),
                trailing: const Icon(Icons.share),
                onTap: () async => share(
                    path.split('/').last, await File(path).readAsBytes()))),
      for (final f in made)
        Card(
            child: ListTile(
                leading: const Icon(Icons.description_outlined),
                title: Text(f[1]!.trim()),
                trailing: const Icon(Icons.share),
                onTap: () => share(f[1]!.trim(), utf8.encode(f[2]!)))),
      if (!me)
        IconButton(
            tooltip: 'نسخ الرد',
            iconSize: 18,
            icon: const Icon(Icons.copy),
            onPressed: () => Clipboard.setData(ClipboardData(text: text))),
    ]);
    // رسايلك في فقاعة، وردود المساعد بعرض الشاشة عشان تتقري براحة
    if (!me) return Padding(padding: const EdgeInsets.all(16), child: body);
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Container(
          constraints:
              BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .82),
          margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
              color: colors.primaryContainer,
              borderRadius: BorderRadius.circular(18)),
          child: body),
    );
  }

  Widget empty() {
    const ideas = {
      'لخّصلي ملف': Icons.summarize_outlined,
      'اكتبلي كود': Icons.code,
      'ارسملي صورة': Icons.brush_outlined,
      'اعملي ملخص يومي من الأخبار': Icons.today,
      'ابعت رسالة إني هتأخر لـ': Icons.send,
    };
    return Center(
        child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(children: [
        Text('تحب نبدأ بإيه؟',
            style: Theme.of(context).textTheme.headlineMedium),
        const SizedBox(height: 16),
        if (ai.keys.isEmpty)
          FilledButton.icon(
              onPressed: settings,
              icon: const Icon(Icons.key),
              label: const Text('ضيف أول مفتاح'))
        else
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final e in ideas.entries)
              ActionChip(
                  avatar: Icon(e.value),
                  label: Text(e.key),
                  onPressed: () => setState(() {
                        imageMode = e.value == Icons.brush_outlined;
                        input.text = '${e.key} ';
                      })),
          ]),
      ]),
    ));
  }

  Widget composer() => Padding(
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
        child: Material(
          color: Theme.of(context).colorScheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(28),
          child: Column(children: [
            if (names.isNotEmpty)
              Wrap(spacing: 6, children: [
                for (var i = 0; i < names.length; i++)
                  InputChip(
                      label: Text(names[i]),
                      onDeleted: () => setState(() {
                            names.removeAt(i);
                            files.removeAt(i);
                          })),
              ]),
            TextField(
                controller: input,
                minLines: 1,
                maxLines: 6,
                decoration: InputDecoration(
                    border: InputBorder.none,
                    contentPadding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
                    hintText:
                        imageMode ? 'اوصف الصورة' : 'اكتب رسالتك')),
            Row(children: [
              IconButton(
                  tooltip: 'إرفاق ملف',
                  onPressed: pick,
                  icon: const Icon(Icons.add)),
              FilterChip(
                  label: const Text('صورة'),
                  selected: imageMode,
                  onSelected: (v) => setState(() => imageMode = v)),
              const Spacer(),
              IconButton.filled(
                  tooltip: busy ? 'إيقاف' : 'إرسال',
                  onPressed: busy
                      ? () {
                          ai.stop = true;
                          setState(() => status = 'بوقف بعد الخطوة دي…');
                        }
                      : send,
                  icon: Icon(busy ? Icons.stop : Icons.arrow_upward)),
              const SizedBox(width: 4),
            ]),
          ]),
        ),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        drawer: drawer(),
        appBar: AppBar(title: const Text('Hams AI'), actions: [
          IconButton(
              tooltip: 'صوت لايف',
              icon: const Icon(Icons.mic),
              onPressed: () {
                final key =
                    ai.keys.where((k) => !k.startsWith('sk-or-')).firstOrNull;
                if (key == null) return settings();
                Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => LiveScreen(
                            apiKey: key, memory: ai.memory.join('\n'))));
              }),
          IconButton(
              tooltip: 'محادثة جديدة',
              onPressed: busy || msgs.isEmpty ? null : newChat,
              icon: const Icon(Icons.edit_square)),
          IconButton(
              tooltip: 'المفاتيح',
              onPressed: settings,
              icon: const Icon(Icons.key)),
        ]),
        body: SafeArea(
          child: Column(children: [
            Expanded(
                child: msgs.isEmpty
                    ? empty()
                    : ListView.builder(
                        reverse: true,
                        itemCount: msgs.length,
                        itemBuilder: (_, i) =>
                            bubble(msgs[msgs.length - 1 - i]))),
            if (busy)
              Padding(
                  padding: const EdgeInsets.all(8),
                  child: partial.isEmpty
                      ? Text(status)
                      : ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 250),
                          child: SingleChildScrollView(
                              reverse: true, child: Text(partial)))),
            composer(),
          ]),
        ),
      );
}
