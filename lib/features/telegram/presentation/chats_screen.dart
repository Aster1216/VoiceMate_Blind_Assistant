
import 'package:flutter/material.dart';

import '../../../core/localization/app_language.dart';
import '../data/tdlib_service.dart';

class ChatsScreen extends StatefulWidget {
  const ChatsScreen({
    required this.chats,
    required this.language,
    required this.onChatSelected,
    required this.onVoiceSelect,
    required this.onRefresh,
    super.key,
  });

  final List<TelegramChat> chats;
  final AppLanguage language;
  final ValueChanged<TelegramChat> onChatSelected;
  final Future<void> Function() onVoiceSelect;
  final Future<void> Function() onRefresh;

  @override
  State<ChatsScreen> createState() => _ChatsScreenState();
}

class _ChatsScreenState extends State<ChatsScreen> {
  final TextEditingController _searchController =
      TextEditingController();

  String _searchQuery = '';

  bool get _am => widget.language == AppLanguage.amharic;

  List<TelegramChat> get _filteredChats {
    final query = _searchQuery.trim().toLowerCase();

    if (query.isEmpty) return widget.chats;

    return widget.chats.where((chat) {
      return chat.title.toLowerCase().contains(query) ||
          chat.lastMessageText.toLowerCase().contains(query);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final chats = _filteredChats;

    return Scaffold(
      appBar: AppBar(
        title: Text(_am ? 'ውይይቶች' : 'Chats'),
        actions: [
          IconButton(
            tooltip: _am ? 'በድምፅ ምረጥ' : 'Choose by voice',
            onPressed: () => widget.onVoiceSelect(),
            icon: const Icon(Icons.mic),
          ),
          IconButton(
            tooltip: _am ? 'አድስ' : 'Refresh',
            onPressed: () => widget.onRefresh(),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: TextField(
                controller: _searchController,
                onChanged: (value) {
                  setState(() {
                    _searchQuery = value;
                  });
                },
                decoration: InputDecoration(
                  hintText: _am
                      ? 'ውይይት ፈልግ...'
                      : 'Search conversations...',
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: _searchQuery.isEmpty
                      ? null
                      : IconButton(
                          onPressed: () {
                            _searchController.clear();
                            setState(() {
                              _searchQuery = '';
                            });
                          },
                          icon: const Icon(Icons.clear),
                        ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 8,
              ),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: () => widget.onVoiceSelect(),
                  icon: const Icon(Icons.mic),
                  label: Text(
                    _am
                        ? 'በድምፅ ውይይት ይምረጡ'
                        : 'Choose a chat by voice',
                  ),
                ),
              ),
            ),
            Expanded(
              child: chats.isEmpty
                  ? Center(
                      child: Text(
                        _searchQuery.isNotEmpty
                            ? (_am
                                ? 'ውይይት አልተገኘም።'
                                : 'No matching conversations.')
                            : (_am
                                ? 'ውይይቶች አልተገኙም።'
                                : 'No conversations found.'),
                      ),
                    )
                  : RefreshIndicator(
                      onRefresh: widget.onRefresh,
                      child: ListView.separated(
                        physics:
                            const AlwaysScrollableScrollPhysics(),
                        itemCount: chats.length,
                        separatorBuilder: (_, __) =>
                            const Divider(height: 1),
                        itemBuilder: (context, index) {
                          final chat = chats[index];

                          final type = chat.rawData['type'];
                          final isGroup = type is Map &&
                              type['@type'] == 'chatTypeGroup';

                          final subtitle =
                              chat.lastMessageText.isNotEmpty
                                  ? chat.lastMessageText
                                  : (_am
                                      ? 'የቅርብ ጊዜ መልዕክት የለም'
                                      : 'No recent message');

                          return ListTile(
                            contentPadding:
                                const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 6,
                            ),
                            leading: CircleAvatar(
                              backgroundColor: Theme.of(context)
                                  .colorScheme
                                  .primaryContainer,
                              child: Icon(
                                isGroup
                                    ? Icons.groups
                                    : Icons.person,
                                color: Theme.of(context)
                                    .colorScheme
                                    .onPrimaryContainer,
                              ),
                            ),
                            title: Text(
                              chat.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: Text(
                              subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing: chat.unreadCount > 0
                                ? CircleAvatar(
                                    radius: 13,
                                    child: Text(
                                      chat.unreadCount > 99
                                          ? '99+'
                                          : '${chat.unreadCount}',
                                      style: const TextStyle(
                                        fontSize: 10,
                                      ),
                                    ),
                                  )
                                : const Icon(
                                    Icons.chevron_right,
                                  ),
                            onTap: () =>
                                widget.onChatSelected(chat),
                          );
                        },
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }
}
