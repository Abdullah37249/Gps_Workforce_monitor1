// ═══════════════════════════════════════════════════════════════════════════
// announcement_screen.dart — one company news item or policy (v7)
//
//   • GET /mobile/announcements/:id  (opening it marks it read on the server)
//   • GET /mobile/announcements/:id/file  (attached PDF / image)
//   • POST /mobile/announcements/:id/acknowledge  (policies that need it)
// ═══════════════════════════════════════════════════════════════════════════
import '../../Services/wf_refresh.dart';
import 'package:flutter/material.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../ui/app_ui.dart';
import '../../ui/online_gate.dart';
import 'self_service_ui.dart';

/// Owner (17 Oct): a load that fails with nothing on screen is never an error — a passing problem
/// (offline, timeout, server down) shows [AppNoDataYet]; a refusal (not in the plan, not found) is said neutrally.
Widget _loadProblem(Object e, String what, VoidCallback retry) => e is WfApiError && !isPassingProblem(e)
    ? AppEmptyState(icon: Icons.info_outline_rounded, title: 'Not available', message: errorText(e), actionLabel: 'Refresh', actionIcon: Icons.refresh_rounded, onAction: retry)
    : AppNoDataYet(what: what, onRefresh: retry);

class AnnouncementScreen extends StatefulWidget {
  final String id;
  const AnnouncementScreen({super.key, required this.id});

  @override
  State<AnnouncementScreen> createState() => _AnnouncementScreenState();
}

class _AnnouncementScreenState extends State<AnnouncementScreen> with WfRefreshOnChange<AnnouncementScreen> {
  // Owner (17 Oct): reloads by itself when HR changes this (push / heartbeat / refresh)
  @override
  Set<String> get refreshTopics => const {'news'};
  @override
  void onServerChange() => _load();

  Map<String, dynamic>? _a;
  Object? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final a = await WfSelf.announcement(widget.id);
      if (mounted) setState(() { _a = a; _error = null; });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _ack() async {
    // v10.12 (P1 feedback): busy guard before any await + online-only gate.
    if (!await OnlineGate.begin(context, _busy, (v) => setState(() => _busy = v))) return;
    try {
      await WfSelf.announcementAck(widget.id);
      if (mounted) showDone(context, 'Thank you — acknowledged');
      await _load();
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final a = _a;
    final policy = a?['kind'] == 'policy';
    final needsAck = a != null && a['requiresAck'] == true && a['acknowledgedAt'] == null;
    return BannerScaffold(
      banner: AppBanner(
        eyebrow: policy ? 'Company policy' : 'Company news',
        title: a == null ? (policy ? 'Policy' : 'News') : '${a['title']}',
        subtitle: a == null ? null : '${a['code']} · ${niceDate(a['publishedAt'])}',
        leading: const BannerBackButton(),
      ),
      bottomBar: needsAck
          ? AppBottomBar(child: AppButton(label: 'I have read and understood', icon: Icons.verified_rounded, loading: _busy, onPressed: _busy ? null : _ack))
          : null,
      onRefresh: _load,
      // Owner (17 Oct): never an error — saved copy or AppNoDataYet; a shown item stays on a failed refresh
      children: _error != null && a == null
          ? [_loadProblem(_error!, policy ? 'this policy' : 'this news item', _load)]
          : a == null
              ? const [AppLoadingList(count: 2)]
              : [
                  // v10.10 (run 1, C5): the white card comes first (it sits on the banner's curved edge);
                  // the green "You acknowledged…" strip follows it instead of overlapping the header
                  AppCard(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      SelectableText('${a['body'] ?? ''}', style: AppUi.body.copyWith(height: 1.45)),
                      if ('${a['bodyAr'] ?? ''}'.isNotEmpty) ...[
                        const Divider(height: 24),
                        Directionality(textDirection: TextDirection.rtl,
                            child: SelectableText('${a['bodyAr']}', style: AppUi.body.copyWith(height: 1.6))),
                      ],
                    ]),
                  ),
                  if (a['acknowledgedAt'] != null)
                    AppInfoBanner(icon: Icons.verified_rounded, message: 'You acknowledged this on ${niceDate(a['acknowledgedAt'], withTime: true)}.', tone: InfoTone.success),
                  if (a['hasFile'] == true)
                    AppCard(
                      onTap: () => openDocument(context, () => WfSelf.announcementFile(widget.id)),
                      child: Row(children: [
                        Icon(Icons.attach_file_rounded, color: AppColors.tealLight),
                        const SizedBox(width: 10),
                        Expanded(child: Text('${a['fileName'] ?? 'Attachment'}', style: AppUi.title)),
                        const Icon(Icons.open_in_new_rounded, size: 18),
                      ]),
                    ),
                ],
    );
  }
}
