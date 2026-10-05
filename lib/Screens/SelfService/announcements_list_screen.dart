// ═══════════════════════════════════════════════════════════════════════════
// announcements_list_screen.dart — company news and policies (v7)
//
// GET /mobile/announcements?kind=news|policy on OUR server. Opening one marks
// it read; a policy that needs it is acknowledged on its screen.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../ui/app_ui.dart';
import 'announcement_screen.dart';
import 'self_service_ui.dart';

class AnnouncementsListScreen extends StatefulWidget {
  final int initialTab;   // 0 news, 1 policies
  const AnnouncementsListScreen({super.key, this.initialTab = 0});
  @override
  State<AnnouncementsListScreen> createState() => _AnnouncementsListScreenState();
}

class _AnnouncementsListScreenState extends State<AnnouncementsListScreen> {
  late int _tab = widget.initialTab;
  bool _loading = true;
  Object? _error;
  Map<String, dynamic> _data = const {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; });
    try {
      final j = await WfSelf.announcements(kind: _tab == 0 ? 'news' : 'policy');
      if (!mounted) return;   // v10.5: the screen may be closed by now
      setState(() { _data = j; _loading = false; });
    } catch (e) {
      if (!mounted) return;   // v10.5: the screen may be closed by now
      setState(() { _error = e; _loading = false; });
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = [for (final i in (_data['items'] as List? ?? const [])) Map<String, dynamic>.from(i as Map)];
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'Company', title: 'News & policies',
          subtitle: _loading ? null : '${_data['unread'] ?? 0} unread · ${_data['toAcknowledge'] ?? 0} to acknowledge'),
      onRefresh: _load,
      children: [
        const SizedBox(height: AppUi.overlap),
        AppTabs(labels: const ['News', 'Policies'], index: _tab, onChanged: (i) { setState(() => _tab = i); _load(); }),
        if (_loading)
          const AppLoadingList()
        else if (_error != null)
          AppEmptyState(icon: Icons.cloud_off_rounded, title: 'Could not load', message: errorText(_error!), actionLabel: 'Try again', onAction: _load)
        else if (items.isEmpty)
          AppCard(child: AppEmptyState(icon: Icons.campaign_rounded, title: 'Nothing yet', message: _tab == 0 ? 'Company news shows here.' : 'Company policies show here.'))
        else
          for (final a in items)
            AppCard(
              onTap: () async {
                await Navigator.push(context, MaterialPageRoute(builder: (_) => AnnouncementScreen(id: '${a['id']}')));
                _load();
              },
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  if (a['readAt'] == null) Padding(padding: const EdgeInsets.only(right: 6), child: Icon(Icons.circle, size: 8, color: AppColors.tealLight)),
                  if (a['pinned'] == true) const Padding(padding: EdgeInsets.only(right: 4), child: Icon(Icons.push_pin_rounded, size: 14)),
                  Expanded(child: Text('${a['title']}', style: AppUi.title)),
                  if (a['requiresAck'] == true)
                    StatusChip(label: a['acknowledgedAt'] == null ? 'Please acknowledge' : 'Acknowledged',
                        tone: a['acknowledgedAt'] == null ? ChipTone.warning : ChipTone.success),
                ]),
                const SizedBox(height: 4),
                Text('${a['preview'] ?? ''}', style: AppUi.caption, maxLines: 2, overflow: TextOverflow.ellipsis),
                const SizedBox(height: 4),
                Text('${niceDate(a['publishedAt'])}${a['hasFile'] == true ? ' · attachment' : ''}', style: AppUi.caption),
              ]),
            ),
      ],
    );
  }
}
