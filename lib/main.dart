import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import 'data/chat_repository.dart';
import 'ui/app_theme.dart';
import 'ui/chat/chat_controller.dart';
import 'ui/chat/chat_screen.dart';
import 'ui/chat/chat_selection.dart';

void main() {
  ChatBinding();
  runApp(const ChatApp());
}

class ChatApp extends StatefulWidget {
  const ChatApp({super.key, this.load});

  final Future<ChatController> Function()? load;

  @override
  State<ChatApp> createState() => _ChatAppState();
}

class _ChatAppState extends State<ChatApp> {
  late Future<ChatController> _loading;
  ChatController? _chat;

  @override
  void initState() {
    super.initState();
    _loading = _load();
  }

  Future<ChatController> _load() async {
    final load = widget.load;
    final chat = load != null
        ? await load()
        : await ChatController.restore(
            ChatRepository(
              await getApplicationSupportDirectory(),
              const FlutterSecureStorage(
                iOptions: IOSOptions(
                  accessibility: KeychainAccessibility.unlocked_this_device,
                ),
              ),
            ),
          );
    if (mounted) {
      _chat = chat;
    } else {
      chat.dispose();
    }
    return chat;
  }

  @override
  void dispose() {
    _chat?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: '模型对话',
    theme: buildTheme(),
    debugShowCheckedModeBanner: false,
    locale: const Locale('zh', 'CN'),
    supportedLocales: const [Locale('zh', 'CN')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    home: FutureBuilder<ChatController>(
      future: _loading,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }
        if (snapshot.hasError) {
          return Scaffold(
            body: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('暂时无法读取本地数据。', textAlign: TextAlign.center),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: () => setState(() => _loading = _load()),
                      child: const Text('重试'),
                    ),
                  ],
                ),
              ),
            ),
          );
        }
        return ChatScreen(chat: snapshot.requireData);
      },
    ),
  );
}
