// ═══════════════════════════════════════════════════════════════════════════
// suggestion_screen.dart — the suggestion box (v7, owner 2026-09-30)
//
// On OUR server (replaces gpssuggestion/post on the Oracle server):
//   • POST /mobile/suggestions {clientRef, category, text, anonymous}
//       category: workplace | process | safety | wellbeing | customer | other
//       anonymous: the server never keeps who sent it (and it is not listed below)
//   • GET /mobile/suggestions — the employee's own named suggestions with HR's response
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';

import '../AppColors.dart';
import '../Services/wf_api.dart';
import '../ui/app_ui.dart';
import '../ui/nav_guard.dart';
import '../ui/online_gate.dart';
import '../ui/unsaved_guard.dart';
import 'SelfService/self_service_ui.dart';
import 'requests_common.dart';

/// Owner (17 Oct): a load that fails with nothing on screen is never an error — a passing problem
/// (offline, timeout, server down) shows [AppNoDataYet]; a refusal (not in the plan, not found) is said neutrally.
Widget _loadProblem(Object e, String what, VoidCallback retry) => e is WfApiError && !isPassingProblem(e)
    ? AppEmptyState(icon: Icons.info_outline_rounded, title: 'Not available', message: errorText(e), actionLabel: 'Refresh', actionIcon: Icons.refresh_rounded, onAction: retry)
    : AppNoDataYet(what: what, onRefresh: retry);

const Map<String, String> kSuggestionCategories = {
  'workplace': 'Workplace', 'process': 'Process', 'safety': 'Safety', 'wellbeing': 'Wellbeing', 'customer': 'Customers', 'other': 'Other',
};
const Map<String, String> _status = {
  'new': 'New', 'reviewing': 'Being reviewed', 'accepted': 'Accepted', 'declined': 'Declined', 'implemented': 'Implemented',
};
ChipTone _tone(String s) => switch (s) {
      'accepted' || 'implemented' => ChipTone.success,
      'reviewing' => ChipTone.info,
      'declined' => ChipTone.danger,
      _ => ChipTone.neutral,
    };

/// v10.10 (run 1, R7): "New Request" and "History" opened the same combined screen.
/// [history] false: the form only (it closes once sent). [history] true: my suggestions with
/// HR's answers, and a "New suggestion" button.
class SuggestionScreen extends StatefulWidget {
  final bool history;
  const SuggestionScreen({super.key, this.history = false});
  @override
  State<SuggestionScreen> createState() => _SuggestionScreenState();
}

class _SuggestionScreenState extends State<SuggestionScreen> with WidgetsBindingObserver {
  final _text = TextEditingController();
  String _category = 'workplace';
  bool _anonymous = false;
  bool _busy = false;
  WfDraft _draft = WfDraft();   // v10.5: a new ref when the text / anonymous switch changed after a failure
  // Audit (15 Oct): list state is used by the history view only (the form never loads)
  late bool _loading = widget.history;
  Object? _error;
  List<Map<String, dynamic>> _items = [];

  @override
  void initState() {
    super.initState();
    if (widget.history) _load();
    WidgetsBinding.instance.addObserver(this);   // 26 Oct (stale-data audit)
  }

  // 26 Oct (stale-data audit): no push topic for suggestions — HR's answer shows when the app
  // comes back to the screen (the history view only; the form keeps what is typed)
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && widget.history && mounted) _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _text.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    // 26 Oct (stale-data audit): a reload keeps the rows on screen (the first load shows the skeleton)
    setState(() { _loading = _items.isEmpty; _error = null; });
    try {
      final j = await WfSelf.suggestions();
      if (!mounted) return;   // v10.5: the screen may be closed by now
      setState(() {
        _items = [for (final i in (j['items'] as List? ?? const [])) Map<String, dynamic>.from(i as Map)];
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;   // v10.5: the screen may be closed by now
      setState(() { _error = e; _loading = false; });
    }
  }

  Future<void> _send() async {
    if (_text.text.trim().length < 5) return showError(context, const WfApiError(422, 'VALIDATION', 'Write your suggestion (at least 5 characters).'));
    // v10.12 (P1 feedback): busy guard before any await + online-only gate.
    if (!await OnlineGate.begin(context, _busy, (v) => setState(() => _busy = v))) return;
    try {
      if (!mounted) return;
      final r = await WfWait.run(context, () => WfSelf.suggestionCreate(clientRef: _draft.refFor([_category, _text.text.trim(), _anonymous]), category: _category, text: _text.text.trim(), anonymous: _anonymous), what: WfWait.sending);
      if (!mounted) return;
      showDone(context, r['duplicate'] == true ? WfSelf.sentText(r, '') : _anonymous ? 'Sent anonymously — thank you' : 'Suggestion ${r['code']} sent — thank you');
      _text.clear();
      setState(() => _draft = WfDraft());
      if (!widget.history) {
        Navigator.pop(context, true);
        return;
      }
      _load();
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _new() async {
    // Phase 1 (17 Oct audit): NavGuard — a double tap opened two forms
    // (own key: the history list is a SuggestionScreen too)
    final sent = await NavGuard.push<bool>(context, (_) => const SuggestionScreen(), key: 'NewSuggestion');
    if (sent == true) _load();
  }

  @override
  Widget build(BuildContext context) => widget.history ? _historyView() : _formView();

  // Audit (15 Oct): Back with typed text asks first, like the other request forms.
  Widget _formView() => UnsavedGuard(
        isDirty: () => !_busy && _text.text.trim().isNotEmpty,
        child: BannerScaffold(
        banner: selfBanner(context, eyebrow: 'HR', title: 'Suggestion box', subtitle: 'Ideas to make work better'),
        children: [
          AppCard(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              FittedDropdown(
                child: DropdownButtonFormField<String>(
                  initialValue: _category,
                  isExpanded: true,
                  decoration: fieldDecoration('Category'),
                  items: [for (final e in kSuggestionCategories.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
                  onChanged: (v) => setState(() => _category = v ?? 'workplace'),
                ),
              ),
              const SizedBox(height: 12),
              TextField(controller: _text, maxLength: 3000, minLines: 3, maxLines: 8, decoration: fieldDecoration('Your suggestion')),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _anonymous,
                onChanged: (v) => setState(() => _anonymous = v),
                title: const Text('Send anonymously'),
                subtitle: const Text('HR will not see your name, and it will not appear in My suggestions.'),
              ),
              AppButton(label: 'Send suggestion', icon: Icons.send_rounded, loading: _busy, onPressed: _busy ? null : _send),
            ]),
          ),
        ],
        ),
      );

  Widget _historyView() => BannerScaffold(
        banner: selfBanner(context, eyebrow: 'HR', title: 'My suggestions', subtitle: 'Your ideas and HR\'s answers'),
        floatingActionButton: FloatingActionButton.extended(
          backgroundColor: AppColors.tealLight, foregroundColor: Colors.white, onPressed: _new,
          icon: const Icon(Icons.add_rounded), label: const Text('New suggestion'),
        ),
        onRefresh: _load,
        children: [
          if (_loading)
            const AppLoadingList(count: 2)
          // Owner (17 Oct): never an error — saved copy or AppNoDataYet; rows on screen stay on a failed refresh
          else if (_error != null && _items.isEmpty)
            _loadProblem(_error!, 'your suggestions', _load)
          else if (_items.isEmpty)
            const AppEmptyState(icon: Icons.lightbulb_outline_rounded, title: 'None yet', message: 'Suggestions you send with your name show here with HR\'s answer.')
          else
            for (final s in _items)
              AppCard(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Expanded(child: Text('${s['code']} · ${kSuggestionCategories['${s['category']}'] ?? s['category']}', style: AppUi.caption)),
                    StatusChip(label: _status['${s['status']}'] ?? '${s['status']}', tone: _tone('${s['status']}')),
                  ]),
                  const SizedBox(height: 6),
                  Text('${s['text']}', style: AppUi.body),
                  if ('${s['response'] ?? ''}'.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text('HR: ${s['response']}', style: AppUi.caption.copyWith(color: AppColors.tealLight)),
                  ],
                  const SizedBox(height: 4),
                  Text('Sent ${niceDate(s['submittedAt'])}', style: AppUi.caption),
                ]),
              ),
          const SizedBox(height: 72),   // keeps the last card clear of the floating button
        ],
      );
}
