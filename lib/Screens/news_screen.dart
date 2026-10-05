// ═══════════════════════════════════════════════════════════════════════════
// news_screen.dart — Company → News (v7, owner 2026-09-30)
//
// Loaded from OUR server: GET /mobile/announcements?kind=news (published by
// HR in the portal; only what is meant for the employee's branch /
// department, not expired). The old gpsnew/get on the Oracle server is gone.
// Opening an item (AnnouncementScreen) marks it read on the server.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:shared_preferences/shared_preferences.dart';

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

  bool isVisibleToday() => true;   // the server sends only live ones
}

class NewsService {
  /// Company → News from our server. `companyCode` is kept for the old callers; the
  /// server knows the company from the sign-in token.
  static Future<List<NewsItem>> fetchNews(String companyCode) => fetchKind('news');

  static Future<List<NewsItem>> fetchKind(String kind) async {
    final j = await WfSelf.announcements(kind: kind);
    return [for (final a in (j['items'] as List? ?? const [])) NewsItem.fromServer(Map<String, dynamic>.from(a as Map))];
  }

  static Future<String?> getStoredCompanyCode() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString('company_code') ?? prefs.getString('companyCode') ?? 'app';
  }
}
