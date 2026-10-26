// ═══════════════════════════════════════════════════════════════════════════
// surveys_screen.dart — Surveys (§31): open surveys I am invited to, and answering one.
// Online only (no queue). Logic in Services/wf_surveys.dart.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:get/get.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_menu_entitlement.dart';
import '../../Services/wf_refresh.dart';
import '../../Services/wf_surveys.dart';
import '../../ui/app_ui.dart';
import '../../ui/online_gate.dart';
import '../../ui/owned_dialog.dart';
import 'self_service_ui.dart';
import '../../Services/wf_errors.dart';

/// Owner (17 Oct): a load that fails with nothing on screen is never an error — a passing problem
/// (offline, timeout, server down) shows [AppNoDataYet]; a refusal (not in the plan, not found) is said neutrally.
Widget _loadProblem(Object e, String what, VoidCallback retry) => e is WfApiError && !isPassingProblem(e)
    ? AppEmptyState(icon: Icons.info_outline_rounded, title: 'Not available', message: errorText(e), actionLabel: 'Refresh', actionIcon: Icons.refresh_rounded, onAction: retry)
    : AppNoDataYet(what: what, onRefresh: retry);

const _offline = 'Connect to the internet to answer';

void _toast(BuildContext c, String m) => ScaffoldMessenger.of(c).showSnackBar(SnackBar(content: Text(m)));

class SurveysScreen extends StatefulWidget {
  /// Opens this survey at once (from a notice).
  final String? openId;
  const SurveysScreen({super.key, this.openId});
  @override
  State<SurveysScreen> createState() => _SurveysScreenState();
}

class _SurveysScreenState extends State<SurveysScreen> with WfRefreshOnChange {
  bool _loading = true;
  Object? _error;
  List<Map<String, dynamic>> _items = [];
  bool _openedFromNotice = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  // 26 Oct (stale-data audit): a survey opened / closed by HR → the open list follows
  @override
  Set<String> get refreshTopics => const {'surveys'};

  @override
  void onServerChange() => _load();

  Future<void> _load() async {
    setState(() {
      _loading = _items.isEmpty;   // 26 Oct (stale-data audit): a reload keeps the rows on screen
      _error = null;
    });
    try {
      final items = await WfSurveys.list();
      unawaited(WfMenuEntitlement.note(WfMenuEntitlement.surveys, refused: false));   // prod test (19 Oct)
      if (!mounted) return;
      setState(() {
        _items = items;
        _loading = false;
      });
      // Surveys (16 Oct): a "survey_open" notice lands here and opens its survey once
      final id = widget.openId;
      if (id != null && !_openedFromNotice) {
        _openedFromNotice = true;
        final s = items.where((e) => '${e['id']}' == id).firstOrNull;
        if (s != null) {
          _open(s);
        } else {
          _toast(context, 'This survey is closed or not for you');
        }
      }
    } catch (e) {
      // prod test (19 Oct): remembered so the side menu hides the entry
      if (e is WfApiError && e.code == WfSurveys.notEntitled) unawaited(WfMenuEntitlement.note(WfMenuEntitlement.surveys, refused: true));
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  Future<void> _open(Map<String, dynamic> s) async {
    final changed = await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => SurveyAnswerScreen(survey: s)));
    if (changed == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    final err = _error;
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'Company', title: 'Surveys', subtitle: 'Share your views'),
      onRefresh: _load,
      children: [
        if (_loading)
          const AppLoadingList()
        else if (err is WfApiError && err.code == WfSurveys.notEntitled)
          const AppEmptyState(icon: Icons.info_outline_rounded, title: 'Not available', message: 'Not available for your company')
        // Owner (17 Oct): never an error — saved copy or AppNoDataYet; rows on screen stay on a failed refresh
        else if (err != null && _items.isEmpty)
          _loadProblem(err, 'your surveys', _load)
        else if (_items.isEmpty)
          const AppEmptyState(icon: Icons.poll_outlined, title: 'No surveys', message: 'Open surveys for you will show here.')
        else
          for (final s in _items) Padding(padding: const EdgeInsets.only(bottom: 10), child: _tile(s)),
      ],
    );
  }

  Widget _tile(Map<String, dynamic> s) {
    final done = WfSurveys.isAnswered(s);
    final closes = s['closesOn'];
    return AppCard(
      onTap: () => _open(s),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${s['title'] ?? 'Survey'}', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
            if (closes != null) ...[const SizedBox(height: 4), Text('Closes ${niceDate(closes)}', style: const TextStyle(fontSize: 13))],
          ]),
        ),
        if (done) const StatusChip(label: 'Answered', tone: ChipTone.success, icon: Icons.check_rounded),
      ]),
    );
  }
}

class SurveyAnswerScreen extends StatefulWidget {
  final Map<String, dynamic> survey;
  const SurveyAnswerScreen({super.key, required this.survey});
  @override
  State<SurveyAnswerScreen> createState() => _SurveyAnswerScreenState();
}

class _SurveyAnswerScreenState extends State<SurveyAnswerScreen> {
  final Map<String, dynamic> _answers = {};
  final Map<String, TextEditingController> _texts = {};
  Map<String, String> _errors = {};
  bool _sending = false;

  late final List<Map<String, dynamic>> _qs = WfSurveys.questionsOf(widget.survey);
  // Surveys (16 Oct): Arabic text the same way the consent notice decides (Get.locale)
  bool get _ar => Get.locale?.languageCode == 'ar';

  @override
  void dispose() {
    for (final c in _texts.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _set(String id, dynamic v) => setState(() {
        _answers[id] = v;
        _errors.remove(id);
      });

  Future<void> _send() async {
    final errs = WfSurveys.validate(_qs, _answers);
    if (errs.isNotEmpty) {
      setState(() => _errors = errs);
      _toast(context, 'Please answer the marked questions');
      return;
    }
    // Phase 1 (17 Oct audit): busy is set BEFORE the online check and the confirm — 2 taps
    // opened 2 confirms, and the first send's pop answered the other one.
    if (!await OnlineGate.begin(context, _sending, (v) => setState(() => _sending = v))) return;
    try {
      if (!mounted) return;
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Send your answers?'),
          content: const Text("You can't change them after sending."),
          actions: [
            // Phase 1 (17 Oct audit): each button closes THIS dialog, never the route on top
            TextButton(onPressed: () => closeOwnRoute(c, false), child: const Text('Cancel')),
            TextButton(onPressed: () => closeOwnRoute(c, true), child: const Text('Send')),
          ],
        ),
      );
      if (ok != true || !mounted) return;
      await WfSurveys.answer('${widget.survey['id']}', WfSurveys.buildBody(_qs, _answers));
      if (!mounted) return;
      _toast(context, 'Thanks, your answers were sent');
      closeOwnRoute(context, true);   // Phase 1 (17 Oct audit): this screen, not whatever is on top
    } catch (e) {
      if (!mounted) return;
      if (e is WfApiError && e.status == 400 && e.field != null && _qs.any((q) => '${q['id']}' == e.field)) {
        setState(() => _errors = {e.field!: WfErrors.fieldText(e)});   // shown under that question
      } else if (e is WfApiError && WfSurveys.reloadAfter(e.code)) {
        _toast(context, errorText(e));
        closeOwnRoute(context, true);   // the list reloads — Phase 1 (17 Oct audit): this screen only
      } else {
        // Audit (selfservice): mapped text (no raw 5xx/HTML); offline in plain words
        _toast(context, (e is SocketException || e is TimeoutException || e is http.ClientException) ? _offline : errorText(e));
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.survey;
    final done = WfSurveys.isAnswered(s);
    final intro = '${s['intro'] ?? ''}'.trim();
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'Survey', title: '${s['title'] ?? 'Survey'}',
          subtitle: s['closesOn'] != null ? 'Closes ${niceDate(s['closesOn'])}' : null),
      bottomBar: done || _qs.isEmpty
          ? null
          : AppBottomBar(child: AppButton(label: 'Send answers', icon: Icons.send_rounded, loading: _sending, onPressed: _sending ? null : _send)),
      children: [
        if (s['anonymous'] == true)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: AppCard(
              color: AppColors.tealSurface,
              child: const Row(children: [
                Icon(Icons.visibility_off_rounded, size: 18),
                SizedBox(width: 8),
                Expanded(child: Text('Your answers are anonymous', style: TextStyle(fontWeight: FontWeight.w600))),
              ]),
            ),
          ),
        if (intro.isNotEmpty) Padding(padding: const EdgeInsets.only(bottom: 10), child: AppCard(child: Text(intro))),
        if (done)
          const AppEmptyState(icon: Icons.check_circle_outline_rounded, title: 'Answered', message: 'Thanks, your answers were sent')
        else
          for (var i = 0; i < _qs.length; i++) Padding(padding: const EdgeInsets.only(bottom: 10), child: _question(i + 1, _qs[i])),
      ],
    );
  }

  Widget _question(int n, Map<String, dynamic> q) {
    final id = '${q['id']}';
    final v = _answers[id];
    final err = _errors[id];
    Widget input;
    switch ('${q['type']}') {
      case 'rating':
        input = _chips([for (var i = 1; i <= 5; i++) i], v, (i) => _set(id, i));
      case 'nps':
        input = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _chips([for (var i = 0; i <= 10; i++) i], v, (i) => _set(id, i)),
          const SizedBox(height: 4),
          const Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Text('Not likely', style: TextStyle(fontSize: 12)),
            Text('Very likely', style: TextStyle(fontSize: 12)),
          ]),
        ]);
      case 'choice':
        input = RadioGroup<String>(
          groupValue: v is String ? v : null,
          onChanged: (o) => _set(id, o),
          child: Column(children: [
            for (final o in WfSurveys.optionsOf(q))
              RadioListTile<String>(value: o, title: Text(o), dense: true, contentPadding: EdgeInsets.zero),
          ]),
        );
      default:
        final c = _texts.putIfAbsent(id, () => TextEditingController());
        input = TextField(
          controller: c,
          maxLines: 5,
          minLines: 2,
          maxLength: WfSurveys.textMax,
          onChanged: (t) => _set(id, t),
          decoration: const InputDecoration(hintText: 'Your answer', isDense: true),
        );
    }
    return AppCard(
      borderColor: err != null ? Colors.red : null,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('$n. ${WfSurveys.questionText(q, arabic: _ar)}${WfSurveys.isRequired(q) ? ' *' : ''}',
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
        const SizedBox(height: 10),
        input,
        if (err != null) ...[const SizedBox(height: 6), Text(err, style: const TextStyle(color: Colors.red, fontSize: 13))],
      ]),
    );
  }

  Widget _chips(List<int> values, dynamic sel, ValueChanged<int> pick) => Wrap(spacing: 6, runSpacing: 6, children: [
        for (final i in values)
          ChoiceChip(label: Text('$i'), selected: sel == i, selectedColor: AppColors.tealTint, onSelected: (_) => pick(i)),
      ]);
}
