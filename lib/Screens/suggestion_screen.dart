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
import 'SelfService/self_service_ui.dart';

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

class SuggestionScreen extends StatefulWidget {
  const SuggestionScreen({super.key});
  @override
  State<SuggestionScreen> createState() => _SuggestionScreenState();
}

class _SuggestionScreenState extends State<SuggestionScreen> {
  final _text = TextEditingController();
  String _category = 'workplace';
  bool _anonymous = false;
  bool _busy = false;
  WfDraft _draft = WfDraft();   // v10.5: a new ref when the text / anonymous switch changed after a failure
  bool _loading = true;
  Object? _error;
  List<Map<String, dynamic>> _items = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; });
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
    setState(() => _busy = true);
    try {
      final r = await WfSelf.suggestionCreate(clientRef: _draft.refFor([_category, _text.text.trim(), _anonymous]), category: _category, text: _text.text.trim(), anonymous: _anonymous);
      if (!mounted) return;
      showDone(context, r['duplicate'] == true ? WfSelf.sentText(r, '') : _anonymous ? 'Sent anonymously — thank you' : 'Suggestion ${r['code']} sent — thank you');
      _text.clear();
      setState(() => _draft = WfDraft());
      _load();
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => BannerScaffold(
        banner: selfBanner(context, eyebrow: 'HR', title: 'Suggestion box', subtitle: 'Ideas to make work better'),
        onRefresh: _load,
        children: [
          AppCard(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              DropdownButtonFormField<String>(
                initialValue: _category,
                decoration: fieldDecoration('Category'),
                items: [for (final e in kSuggestionCategories.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
                onChanged: (v) => setState(() => _category = v ?? 'workplace'),
              ),
              const SizedBox(height: 12),
              TextField(controller: _text, maxLength: 3000, minLines: 3, maxLines: 8, decoration: fieldDecoration('Your suggestion')),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _anonymous,
                onChanged: (v) => setState(() => _anonymous = v),
                title: const Text('Send anonymously'),
                subtitle: const Text('HR will not see your name, and it will not appear in your list below.'),
              ),
              AppButton(label: 'Send suggestion', icon: Icons.send_rounded, loading: _busy, onPressed: _busy ? null : _send),
            ]),
          ),
          Padding(padding: const EdgeInsets.fromLTRB(4, 12, 4, 6), child: Text('My suggestions', style: AppUi.title)),
          if (_loading)
            const AppLoadingList(count: 2)
          else if (_error != null)
            AppEmptyState(icon: Icons.cloud_off_rounded, title: 'Could not load', message: errorText(_error!), actionLabel: 'Try again', onAction: _load)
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
        ],
      );
}
