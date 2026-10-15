// ═══════════════════════════════════════════════════════════════════════════
// news_screen.dart — Company → News (v7, owner 2026-09-30)
//
// Loaded from OUR server: GET /mobile/announcements?kind=news (published by
// HR in the portal; only what is meant for the employee's branch /
// department, not expired). The old gpsnew/get on the Oracle server is gone.
// Opening an item (AnnouncementScreen) marks it read on the server.
// ═══════════════════════════════════════════════════════════════════════════

import '../Services/wf_api.dart';

class NewsItem {
  final String id;
  final String code;
  final String title;
  final String message;
  final String description;
  final String msgType;             // news | policy
  final DateTime? startDate;        // published at
  final DateTime? endDate;          // expires on
  final bool pinned;
  final bool requiresAck;
  final bool read;
  final bool acknowledged;
  final bool hasFile;

  const NewsItem({
    required this.id, required this.code, required this.title, required this.message, required this.description, required this.msgType,
    this.startDate, this.endDate, this.pinned = false, this.requiresAck = false, this.read = false, this.acknowledged = false, this.hasFile = false,
  });

  factory NewsItem.fromServer(Map<String, dynamic> j) => NewsItem(
        id: '${j['id']}',
        code: '${j['code'] ?? ''}',
        title: '${j['title'] ?? ''}',
        message: '${j['preview'] ?? j['body'] ?? ''}',
        description: '',
        msgType: '${j['kind'] ?? 'news'}',
        startDate: DateTime.tryParse('${j['publishedAt'] ?? ''}')?.toLocal(),
        endDate: DateTime.tryParse('${j['expiresOn'] ?? ''}'),
        pinned: j['pinned'] == true,
        requiresAck: j['requiresAck'] == true,
        read: j['readAt'] != null,
        acknowledged: j['acknowledgedAt'] != null,
        hasFile: j['hasFile'] == true,
      );

}

class NewsService {

  // Audit (15 Oct): also says whether this is the offline copy WfSelf kept ('_cached': true).
  static Future<({List<NewsItem> items, bool cached})> fetchKind(String kind) async {
    final j = await WfSelf.announcements(kind: kind);
    return (
      items: [for (final a in (j['items'] as List? ?? const [])) NewsItem.fromServer(Map<String, dynamic>.from(a as Map))],
      cached: j['_cached'] == true,
    );
  }

}
