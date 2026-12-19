import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

const String kWorkerBaseUrl = 'https://nexi-token-server.sinethzmc123.workers.dev';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const NexiApp());
}

class NexiApp extends StatelessWidget {
  const NexiApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Nexi',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF000000),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF00E5FF),
          secondary: Color(0xFF7C4DFF),
          surface: Color(0xFF0D0D12),
        ),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFF000000),
          elevation: 0,
        ),
      ),
      home: const NexiHomeScreen(),
    );
  }
}

class ChatMessage {
  final String role; // 'user' or 'assistant'
  final String content;
  final String? imageDataUrl;
  final String? mode;

  ChatMessage({
    required this.role,
    required this.content,
    this.imageDataUrl,
    this.mode,
  });

  Map<String, dynamic> toJson() => {
        'role': role,
        'content': content,
        'imageDataUrl': imageDataUrl,
        'mode': mode,
      };

  factory ChatMessage.fromJson(Map<String, dynamic> json) => ChatMessage(
        role: json['role'] ?? 'user',
        content: json['content'] ?? '',
        imageDataUrl: json['imageDataUrl'],
        mode: json['mode'],
      );
}

class ChatSession {
  final String id;
  String title;
  List<ChatMessage> messages;

  ChatSession({
    required this.id,
    required this.title,
    required this.messages,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'messages': messages.map((m) => m.toJson()).toList(),
      };

  factory ChatSession.fromJson(Map<String, dynamic> json) => ChatSession(
        id: json['id'],
        title: json['title'] ?? 'New chat',
        messages: (json['messages'] as List<dynamic>? ?? [])
            .map((e) => ChatMessage.fromJson(e))
            .toList(),
      );
}

class NexiHomeScreen extends StatefulWidget {
  const NexiHomeScreen({super.key});

  @override
  State<NexiHomeScreen> createState() => _NexiHomeScreenState();
}

class _NexiHomeScreenState extends State<NexiHomeScreen> {
  final TextEditingController _inputController = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  List<ChatSession> _sessions = [];
  String? _activeSessionId;

  String _selectedTier = 'normal'; // 'fast', 'normal', 'pro'
  String _selectedMode = 'chat'; // 'chat', 'image', 'code', 'task'
  bool _isLoading = false;

  int _proUsesToday = 0;
  int _proResetTimestamp = 0;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    final prefs = await SharedPreferences.getInstance();
    final savedSessions = prefs.getString('nexi_sessions');
    final savedProUses = prefs.getInt('nexi_pro_uses') ?? 0;
    final savedProReset = prefs.getInt('nexi_pro_reset') ?? 0;

    final now = DateTime.now().millisecondsSinceEpoch;
    if (now > savedProReset) {
      _proUsesToday = 0;
      _proResetTimestamp = now + const Duration(hours: 24).inMilliseconds;
      await prefs.setInt('nexi_pro_uses', 0);
      await prefs.setInt('nexi_pro_reset', _proResetTimestamp);
    } else {
      _proUsesToday = savedProUses;
      _proResetTimestamp = savedProReset;
    }

    if (savedSessions != null) {
      final List<dynamic> decoded = jsonDecode(savedSessions);
      _sessions = decoded.map((e) => ChatSession.fromJson(e)).toList();
    }

    if (_sessions.isEmpty) {
      _createNewSession();
    } else {
      _activeSessionId = _sessions.first.id;
    }
    if (mounted) setState(() {});
  }

  Future<void> _saveData() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'nexi_sessions',
      jsonEncode(_sessions.map((s) => s.toJson()).toList()),
    );
    await prefs.setInt('nexi_pro_uses', _proUsesToday);
    await prefs.setInt('nexi_pro_reset', _proResetTimestamp);
  }

  ChatSession get _currentSession => _sessions.firstWhere(
        (s) => s.id == _activeSessionId,
        orElse: () => _sessions.first,
      );

  void _createNewSession() {
    final newSession = ChatSession(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      title: 'New chat',
      messages: [],
    );
    setState(() {
      _sessions.insert(0, newSession);
      _activeSessionId = newSession.id;
    });
    _saveData();
  }

  void _deleteSession(String id) {
    setState(() {
      _sessions.removeWhere((s) => s.id == id);
      if (_sessions.isEmpty) {
        _createNewSession();
      } else if (_activeSessionId == id) {
        _activeSessionId = _sessions.first.id;
      }
    });
    _saveData();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _sendMessage({String? overrideText}) async {
    final text = (overrideText ?? _inputController.text).trim();
    if (text.isEmpty || _isLoading) return;

    if (_selectedTier == 'pro' && _proUsesToday >= 20) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Nexi Pro daily limit (20/20) reached. Switched to Normal.'),
          ),
        );
      }
      setState(() => _selectedTier = 'normal');
    }

    if (overrideText == null) _inputController.clear();

    final session = _currentSession;
    setState(() {
      session.messages.add(ChatMessage(role: 'user', content: text, mode: _selectedMode));
      _isLoading = true;
    });
    _scrollToBottom();
    await _saveData();

    try {
      if (_selectedMode == 'image') {
        final res = await http.post(
          Uri.parse('$kWorkerBaseUrl/image'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({'prompt': text}),
        );
        if (res.statusCode == 200) {
          final data = jsonDecode(res.body);
          setState(() {
            session.messages.add(ChatMessage(
              role: 'assistant',
              content: 'Generated image for: "$text"',
              imageDataUrl: data['imageDataUrl']?.toString(),
              mode: 'image',
            ));
          });
        } else {
          _addError('Image failed (${res.statusCode}).');
        }
      } else {
        final wantTitle = session.messages.length == 1;
        final history = session.messages
            .map((m) => {'role': m.role, 'content': m.content})
            .toList();

        final res = await http.post(
          Uri.parse('$kWorkerBaseUrl/chat'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'messages': history,
            'tier': _selectedTier,
            'mode': _selectedMode,
            'customPrefs': <String, dynamic>{},
            'wantTitle': wantTitle,
          }),
        );

        if (res.statusCode == 200) {
          final data = jsonDecode(res.body);
          if (_selectedTier == 'pro') _proUsesToday++;
          if (wantTitle && data['suggestedTitle'] != null) {
            final t = data['suggestedTitle'].toString().trim();
            if (t.isNotEmpty) session.title = t;
          }
          setState(() {
            session.messages.add(ChatMessage(
              role: 'assistant',
              content: (data['reply'] ?? 'No response.').toString(),
              mode: _selectedMode,
            ));
          });
        } else {
          _addError('Backend error (${res.statusCode}).');
        }
      }
    } catch (e) {
      _addError('Network error: $e');
    } finally {
      if (mounted) setState(() => _isLoading = false);
      _scrollToBottom();
      await _saveData();
    }
  }

  void _addError(String msg) {
    setState(() {
      _currentSession.messages.add(ChatMessage(role: 'assistant', content: '⚠️ $msg'));
    });
  }

  void _regenerateLast() {
    final msgs = _currentSession.messages;
    if (msgs.isEmpty || _isLoading) return;
    if (msgs.last.role == 'assistant') setState(() => msgs.removeLast());
    if (msgs.isNotEmpty && msgs.last.role == 'user') {
      final lastUser = msgs.last.content;
      setState(() => msgs.removeLast());
      _sendMessage(overrideText: lastUser);
    }
  }

  String _tierLabel(String tier) {
    switch (tier) {
      case 'fast':
        return 'Nexi Fast';
      case 'pro':
        return 'Nexi Pro (${20 - _proUsesToday}/20)';
      default:
        return 'Nexi Normal';
    }
  }

  String _modeLabel(String mode) {
    switch (mode) {
      case 'image':
        return 'Generate image';
      case 'code':
        return 'Write code';
      case 'task':
        return 'Task';
      default:
        return 'Chat';
    }
  }

  Widget _buildImage(String dataUrl) {
    try {
      final raw = dataUrl.contains(',') ? dataUrl.split(',').last : dataUrl;
      return ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Image.memory(base64Decode(raw), fit: BoxFit.cover),
      );
    } catch (_) {
      return const Text('⚠️ Could not render image.');
    }
  }

  void _showModeMenu() {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF111118),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _modeTile(ctx, 'chat', Icons.chat_bubble_outline, 'Chat', 'Everyday help'),
            _modeTile(ctx, 'image', Icons.image_outlined, 'Generate image', 'Flux Schnell'),
            _modeTile(ctx, 'code', Icons.code, 'Write code', 'Code & debug'),
            _modeTile(ctx, 'task', Icons.task_alt, 'Task', 'Notes & schedule'),
          ],
        ),
      ),
    );
  }

  Widget _modeTile(BuildContext ctx, String mode, IconData icon, String title, String sub) {
    final active = _selectedMode == mode;
    return ListTile(
      leading: Icon(icon, color: active ? const Color(0xFF00E5FF) : Colors.white70),
      title: Text(title, style: TextStyle(color: active ? const Color(0xFF00E5FF) : Colors.white)),
      subtitle: Text(sub, style: const TextStyle(color: Colors.white54, fontSize: 12)),
      onTap: () {
        setState(() => _selectedMode = mode);
        Navigator.pop(ctx);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final session = _sessions.isEmpty ? null : _currentSession;

    return Scaffold(
      drawer: Drawer(
        backgroundColor: const Color(0xFF0A0A0F),
        child: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const ListTile(
                leading: Icon(Icons.auto_awesome, color: Color(0xFF00E5FF)),
                title: Text('Nexi', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
                subtitle: Text('AI Horizon', style: TextStyle(fontSize: 11)),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF1A1A26),
                    foregroundColor: Colors.white,
                  ),
                  onPressed: () {
                    _createNewSession();
                    Navigator.pop(context);
                  },
                  icon: const Icon(Icons.add),
                  label: const Text('New chat'),
                ),
              ),
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 16, 16, 6),
                child: Text('All chats', style: TextStyle(color: Colors.white54, fontSize: 12)),
              ),
              Expanded(
                child: ListView.builder(
                  itemCount: _sessions.length,
                  itemBuilder: (ctx, i) {
                    final s = _sessions[i];
                    final active = s.id == _activeSessionId;
                    return ListTile(
                      dense: true,
                      selected: active,
                      selectedTileColor: const Color(0xFF181824),
                      title: Text(
                        s.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: active ? const Color(0xFF00E5FF) : Colors.white),
                      ),
                      trailing: IconButton(
                        icon: const Icon(Icons.delete_outline, size: 18, color: Colors.white38),
                        onPressed: () => _deleteSession(s.id),
                      ),
                      onTap: () {
                        setState(() => _activeSessionId = s.id);
                        Navigator.pop(context);
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
      appBar: AppBar(
        title: DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            value: _selectedTier,
            dropdownColor: const Color(0xFF14141F),
            items: [
              const DropdownMenuItem(value: 'fast', child: Text('Nexi Fast')),
              const DropdownMenuItem(value: 'normal', child: Text('Nexi Normal')),
              DropdownMenuItem(
                value: 'pro',
                enabled: _proUsesToday < 20,
                child: Text('Nexi Pro (${20 - _proUsesToday}/20)'),
              ),
            ],
            onChanged: (v) {
              if (v != null) setState(() => _selectedTier = v);
            },
          ),
        ),
        actions: [
          if (_selectedMode != 'chat')
            Center(
              child: Padding(
                padding: const EdgeInsets.only(right: 12),
                child: Chip(
                  label: Text(_modeLabel(_selectedMode), style: const TextStyle(fontSize: 11)),
                  backgroundColor: const Color(0xFF1B1B2B),
                  deleteIcon: const Icon(Icons.close, size: 14),
                  onDeleted: () => setState(() => _selectedMode = 'chat'),
                ),
              ),
            ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: session == null || session.messages.isEmpty
                ? const Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.auto_awesome, size: 42, color: Color(0xFF00E5FF)),
                        SizedBox(height: 10),
                        Text('Hi, I am Nexi', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
                        SizedBox(height: 4),
                        Text('Sinhala · English · Tamil', style: TextStyle(color: Colors.white54)),
                      ],
                    ),
                  )
                : ListView.builder(
                    controller: _scrollController,
                    padding: const EdgeInsets.all(14),
                    itemCount: session.messages.length,
                    itemBuilder: (ctx, i) {
                      final m = session.messages[i];
                      final isUser = m.role == 'user';
                      return Align(
                        alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
                        child: Container(
                          margin: const EdgeInsets.only(bottom: 12),
                          padding: const EdgeInsets.all(12),
                          constraints: BoxConstraints(
                            maxWidth: MediaQuery.of(context).size.width * 0.85,
                          ),
                          decoration: BoxDecoration(
                            color: isUser ? const Color(0xFF1B2333) : const Color(0xFF0F0F16),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: isUser ? const Color(0xFF283750) : const Color(0xFF1D1D29),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (m.imageDataUrl != null) ...[
                                _buildImage(m.imageDataUrl!),
                                const SizedBox(height: 8),
                              ],
                              MarkdownBody(data: m.content, selectable: true),
                              if (!isUser) ...[
                                const SizedBox(height: 6),
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                      padding: EdgeInsets.zero,
                                      constraints: const BoxConstraints(),
                                      icon: const Icon(Icons.copy, size: 15, color: Colors.white54),
                                      onPressed: () {
                                        Clipboard.setData(ClipboardData(text: m.content));
                                        ScaffoldMessenger.of(context).showSnackBar(
                                          const SnackBar(
                                            content: Text('Copied'),
                                            duration: Duration(milliseconds: 800),
                                          ),
                                        );
                                      },
                                    ),
                                    if (i == session.messages.length - 1) ...[
                                      const SizedBox(width: 14),
                                      IconButton(
                                        padding: EdgeInsets.zero,
                                        constraints: const BoxConstraints(),
                                        icon: const Icon(Icons.refresh, size: 16, color: Colors.white54),
                                        onPressed: _regenerateLast,
                                      ),
                                    ],
                                  ],
                                ),
                              ],
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
          if (_isLoading)
            const LinearProgressIndicator(minHeight: 2, color: Color(0xFF00E5FF)),
          Container(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
            color: const Color(0xFF07070B),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.add_circle_outline, color: Color(0xFF00E5FF)),
                      onPressed: _showModeMenu,
                    ),
                    Expanded(
                      child: TextField(
                        controller: _inputController,
                        minLines: 1,
                        maxLines: 4,
                        decoration: InputDecoration(
                          hintText: 'Message ${_tierLabel(_selectedTier)}...',
                          filled: true,
                          fillColor: const Color(0xFF12121A),
                          contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(22),
                            borderSide: BorderSide.none,
                          ),
                        ),
                        onSubmitted: (_) => _sendMessage(),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.send_rounded, color: Color(0xFF00E5FF)),
                      onPressed: _sendMessage,
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                const Text(
                  'Nexi is AI and can make mistakes.',
                  style: TextStyle(color: Colors.white38, fontSize: 10.5),
                  textAlign: TextAlign.center,
                ),
                const Text(
                  'Created by J. A. Sineth Nimsara (Age 13, Grade 8) · AI Horizon',
                  style: TextStyle(color: Colors.white30, fontSize: 10),
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
