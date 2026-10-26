// ═══════════════════════════════════════════════════════════════════════════
// my_reviews_screen.dart — "My reviews": performance self-review
//
// List of my reviews (cycle, period, reviewer, status) and a review screen where,
// while the review is in 'self_review', the employee scores each goal and
// competency, fills the actuals, adds a comment, saves a draft or submits it to
// the manager. Otherwise the review is read-only and shows manager scores once
// they exist. Logic lives in Services/wf_reviews.dart.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';

import 'package:flutter/material.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_menu_entitlement.dart';
import '../../Services/wf_refresh.dart';
import '../../Services/wf_reviews.dart';
import '../../ui/app_ui.dart';
import '../SelfService/self_service_ui.dart';

ChipTone _tone(String? status) => switch (WfReviews.statusTone(status)) {
      'success' => ChipTone.success,
      'warning' => ChipTone.warning,
      'danger' => ChipTone.danger,
      'info' => ChipTone.info,
      _ => ChipTone.neutral,
    };

String _period(Map<String, dynamic> r) {
  final f = r['period_from'], t = r['period_to'];
  if (f == null && t == null) return '';
  return '${niceDate(f)} – ${niceDate(t)}';
}

/// Self-review (16 Oct): 403 FEATURE_NOT_ENTITLED gets a plain "not available" state instead of
/// hiding the menu entry (the owner preferred: the entry shows, the screen explains).
/// Owner (17 Oct): never an error — a passing problem shows [AppNoDataYet]; a refusal is said neutrally.
Widget _errorState(Object e, String what, VoidCallback retry) {
  if (e is WfApiError && e.code == WfReviews.notEntitled) {
    return const AppEmptyState(
      icon: Icons.info_outline_rounded,
      title: 'Not available',
      message: 'Not available for your company.',
    );
  }
  if (e is WfApiError && !isPassingProblem(e)) {
    return AppEmptyState(icon: Icons.info_outline_rounded, title: 'Not available', message: errorText(e), actionLabel: 'Refresh', actionIcon: Icons.refresh_rounded, onAction: retry);
  }
  return AppNoDataYet(what: what, onRefresh: retry);
}

class MyReviewsScreen extends StatefulWidget {
  const MyReviewsScreen({super.key});
  @override
  State<MyReviewsScreen> createState() => _MyReviewsScreenState();
}

class _MyReviewsScreenState extends State<MyReviewsScreen> with WfRefreshOnChange {
  bool _loading = true;
  Object? _error;
  List<Map<String, dynamic>> _items = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  // 26 Oct (stale-data audit): a cycle opened / a manager's review published → the list follows
  @override
  Set<String> get refreshTopics => const {'performance'};

  @override
  void onServerChange() => _load();

  Future<void> _load() async {
    setState(() {
      _loading = _items.isEmpty;   // 26 Oct (stale-data audit): a reload keeps the rows on screen
      _error = null;
    });
    try {
      final items = await WfReviews.list();
      unawaited(WfMenuEntitlement.note(WfMenuEntitlement.reviews, refused: false));   // prod test (19 Oct)
      if (!mounted) return;
      setState(() {
        _items = items;
        _loading = false;
      });
    } catch (e) {
      // prod test (19 Oct): remembered so the side menu hides the entry
      if (e is WfApiError && e.code == WfReviews.notEntitled) unawaited(WfMenuEntitlement.note(WfMenuEntitlement.reviews, refused: true));
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  Future<void> _open(Map<String, dynamic> r) async {
    final changed = await Navigator.push<bool>(
        context, MaterialPageRoute(builder: (_) => ReviewDetailScreen(id: '${r['id']}', summary: r)));
    if (changed == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'Performance', title: 'My reviews', subtitle: 'Review cycles and your self-review'),
      onRefresh: _load,
      children: [
        if (_loading)
          const AppLoadingList()
        // Owner (17 Oct): rows on screen stay on a failed refresh
        else if (_error != null && _items.isEmpty)
          _errorState(_error!, 'your reviews', _load)
        else if (_items.isEmpty)
          const AppEmptyState(icon: Icons.rate_review_outlined, title: 'No reviews yet', message: 'Your performance reviews will show here.')
        else
          for (final r in _items) Padding(padding: const EdgeInsets.only(bottom: 10), child: _tile(r)),
      ],
    );
  }

  Widget _tile(Map<String, dynamic> r) {
    final open = r['self_review_open'] == true;
    final period = _period(r);
    final reviewer = '${r['reviewer_name'] ?? ''}'.trim();
    return AppCard(
      onTap: () => _open(r),
      // Self-review (16 Oct): an open self-review stands out so it is not missed
      borderColor: open ? AppColors.tealLight : null,
      color: open ? AppColors.tealSurface : null,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
            child: Text('${r['cycle_name'] ?? r['cycle_code'] ?? 'Review'}',
                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
          ),
          StatusChip(label: WfReviews.statusWord('${r['status'] ?? ''}'), tone: _tone('${r['status'] ?? ''}')),
        ]),
        if (period.isNotEmpty) ...[const SizedBox(height: 6), Text(period, style: const TextStyle(fontSize: 13))],
        if (reviewer.isNotEmpty) ...[const SizedBox(height: 2), Text('Reviewer: $reviewer', style: const TextStyle(fontSize: 13))],
        if (open) ...[
          const SizedBox(height: 8),
          const StatusChip(label: 'Self-review open', tone: ChipTone.warning, icon: Icons.edit_note_rounded),
        ],
      ]),
    );
  }
}

class ReviewDetailScreen extends StatefulWidget {
  final String id;
  final Map<String, dynamic> summary;
  /// Server batch: the push / inbox notice ({title, body}) shown when the review cannot be loaded
  /// by id (a published review may be missing from the list).
  final Map<String, dynamic>? notice;
  const ReviewDetailScreen({super.key, required this.id, this.summary = const {}, this.notice});
  /// Pure: the notice's title and body as one text, or null when both are empty.
  static String? noticeText(Map<String, dynamic>? n) {
    final parts = [for (final k in const ['title', 'body']) '${n?[k] ?? ''}'.trim()]
      ..removeWhere((t) => t.isEmpty || t == 'null');
    return parts.isEmpty ? null : parts.join('\n\n');
  }

  @override
  State<ReviewDetailScreen> createState() => _ReviewDetailScreenState();
}

class _ReviewDetailScreenState extends State<ReviewDetailScreen> with WfRefreshOnChange {
  bool _loading = true;
  bool _saving = false;
  bool _changed = false;
  Object? _error;
  Map<String, dynamic> _review = {};
  List<Map<String, dynamic>> _goals = [];
  List<Map<String, dynamic>> _comps = [];
  int _scale = 5;
  final Map<int, int?> _goalScores = {};
  final Map<int, TextEditingController> _actuals = {};
  final Map<String, int?> _compScores = {};
  final _comment = TextEditingController();
  // 26 Oct (stale-data audit): the list row this screen was opened with; replaced by a fresh row
  // after a server change (it is older than the change)
  late Map<String, dynamic> _summary = widget.summary;
  bool _summaryStale = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  // 26 Oct (stale-data audit): the manager / HR changed the review → the open one follows
  @override
  Set<String> get refreshTopics => const {'performance'};

  @override
  void onServerChange() => unawaited(_reloadAfterChange());

  Future<void> _reloadAfterChange() async {
    try {
      final row = WfReviews.rowOf(await WfReviews.list(), widget.id);
      if (row != null) {
        _summary = row;
        _summaryStale = false;
      } else {
        _summaryStale = true;
      }
    } catch (_) {
      _summaryStale = true;   // offline: the old row's status is not trusted any more
    }
    if (mounted && !_saving) await _load(keepTyped: true);
  }

  @override
  void dispose() {
    for (final c in _actuals.values) {
      c.dispose();
    }
    _comment.dispose();
    super.dispose();
  }

  /// [keepTyped] (26 Oct, stale-data audit): a reload after a server change keeps what the
  /// employee already typed while the review is still theirs to edit.
  Future<void> _load({bool keepTyped = false}) async {
    setState(() {
      _loading = _review.isEmpty;   // 26 Oct (stale-data audit): a reload keeps the review on screen
      _error = null;
    });
    try {
      final d = await WfReviews.detail(widget.id);
      if (!mounted) return;
      // Self-review (16 Oct): list fields fill in what the detail reply leaves out (e.g. status);
      // 26 Oct (stale-data audit): the detail's own status always wins over the list row
      final review = WfReviews.mergeDetail(_summary, d, stale: _summaryStale);
      final goals = WfReviews.goalsOf(d);
      final comps = WfReviews.competenciesOf(d);
      final keep = keepTyped && WfReviews.editable(review);
      final oldScores = Map<int, int?>.of(_goalScores), oldComp = Map<String, int?>.of(_compScores);
      final oldActuals = {for (final e in _actuals.entries) e.key: e.value.text};
      for (final c in _actuals.values) {
        c.dispose();
      }
      _actuals.clear();
      _goalScores.clear();
      _compScores.clear();
      for (final g in goals) {
        final no = WfReviews.goalKey(g['goal_no']);   // Audit 23 Oct (F4-05): same key as the check
        _goalScores[no] = keep && oldScores.containsKey(no) ? oldScores[no] : WfReviews.scoreOf(g['self_score']);
        _actuals[no] = TextEditingController(
            text: keep && oldActuals.containsKey(no) ? oldActuals[no] : (g['actual'] == null ? '' : '${g['actual']}'));
      }
      for (final c in comps) {
        final k = '${c['competency_id']}';
        _compScores[k] = keep && oldComp.containsKey(k) ? oldComp[k] : WfReviews.scoreOf(c['self_score']);
      }
      final cm = review['self_comment'] ?? review['comment'];
      if (cm != null && !(keep && _comment.text.trim().isNotEmpty)) _comment.text = '$cm';
      setState(() {
        _review = review;
        _goals = goals;
        _comps = comps;
        _scale = WfReviews.scaleOf(review);
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  void _toast(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  Future<void> _save({required bool submit}) async {
    if (submit) {
      final missing = WfReviews.missingScores(
          goals: _goals, competencies: _comps, goalScores: _goalScores, competencyScores: _compScores, scale: _scale);
      if (missing.isNotEmpty) {
        _toast('Please give a score for: ${missing.join(', ')}');
        return;
      }
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Submit to manager?'),
          content: const Text("After you submit, you can't change it."),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Submit')),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    final body = WfReviews.buildBody(
      goalScores: _goalScores,
      actuals: {for (final e in _actuals.entries) e.key: e.value.text},
      competencyScores: _compScores,
      scale: _scale,
      comment: _comment.text,
      submit: submit,
    );
    setState(() => _saving = true);
    try {
      await WfReviews.saveSelf(widget.id, body);
      if (!mounted) return;
      _changed = true;
      _toast(submit ? 'Sent to your manager.' : 'Draft saved.');
      if (submit) {
        Navigator.pop(context, true);
        return;
      }
    } catch (e) {
      if (!mounted) return;
      _toast(errorText(e));
      // Self-review (16 Oct): 409 INVALID_STATUS — the window closed; reload to show it read-only
      if (e is WfApiError && e.status == 409) _load();
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = '${_review['cycle_name'] ?? _summary['cycle_name'] ?? 'Review'}';
    final edit = !_loading && _error == null && WfReviews.editable(_review);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.pop(context, _changed);
      },
      child: BannerScaffold(
        banner: selfBanner(context, eyebrow: 'My review', title: title, subtitle: _period(_review.isEmpty ? _summary : _review)),
        onRefresh: _load,
        bottomBar: edit
            ? AppBottomBar(
                child: Row(children: [
                  Expanded(
                    child: AppButton(
                        label: 'Save draft', kind: AppButtonKind.secondary, onPressed: _saving ? null : () => _save(submit: false)),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: AppButton(label: 'Submit to manager', loading: _saving, onPressed: _saving ? null : () => _save(submit: true)),
                  ),
                ]),
              )
            : null,
        children: [
          if (_loading)
            const AppLoadingList()
          // Owner (17 Oct): a review on screen stays on a failed refresh (read only until a reload works)
          else if (_error != null && _review.isEmpty && ReviewDetailScreen.noticeText(widget.notice) != null)
            AppCard(child: Text(ReviewDetailScreen.noticeText(widget.notice)!, style: const TextStyle(fontSize: 14)))
          else if (_error != null && _review.isEmpty)
            _errorState(_error!, 'this review', _load)
          else ...[
            _header(edit),
            if (_goals.isNotEmpty) _sectionTitle('Goals'),
            for (final g in _goals) Padding(padding: const EdgeInsets.only(bottom: 10), child: _goalCard(g, edit)),
            if (_comps.isNotEmpty) _sectionTitle('Competencies'),
            for (final c in _comps) Padding(padding: const EdgeInsets.only(bottom: 10), child: _compCard(c, edit)),
            if (_goals.isEmpty && _comps.isEmpty)
              const AppEmptyState(icon: Icons.flag_outlined, title: 'Nothing to score yet', message: 'Goals and competencies will show here.'),
            _sectionTitle('Comment'),
            AppCard(
              child: edit
                  ? TextField(
                      controller: _comment,
                      maxLines: 4,
                      minLines: 2,
                      decoration: const InputDecoration(hintText: 'Anything your manager should know (optional)', border: InputBorder.none),
                    )
                  : Text(_comment.text.trim().isEmpty ? 'No comment.' : _comment.text, style: const TextStyle(fontSize: 14)),
            ),
          ],
        ],
      ),
    );
  }

  Widget _header(bool edit) {
    final status = '${_review['status'] ?? ''}';
    final reviewer = '${_review['reviewer_name'] ?? ''}'.trim();
    return AppCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text(reviewer.isEmpty ? 'Reviewer not set' : 'Reviewer: $reviewer', style: const TextStyle(fontSize: 14))),
          StatusChip(label: WfReviews.statusWord(status), tone: _tone(status)),
        ]),
        const SizedBox(height: 6),
        Text(
          edit
              ? 'Score each item from 1 to $_scale. Save a draft any time; submit when you are done.'
              : 'This review is read-only now.',
          style: const TextStyle(fontSize: 13),
        ),
      ]),
    );
  }

  Widget _sectionTitle(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 14, 4, 8),
        child: Text(t, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
      );

  Widget _goalCard(Map<String, dynamic> g, bool edit) {
    final no = WfReviews.goalKey(g['goal_no']);   // Audit 23 Oct (F4-05): same key as the check
    final desc = '${g['description'] ?? ''}'.trim();
    final weight = g['weight'];
    final target = g['target'];
    final unit = '${g['unit'] ?? ''}'.trim();
    final krs = g['key_results'];
    final krList = krs is List
        ? [for (final k in krs) k is Map ? '${k['title'] ?? k['name'] ?? k['text'] ?? ''}' : '$k'].where((s) => s.trim().isNotEmpty).toList()
        : ('${krs ?? ''}'.trim().isEmpty ? <String>[] : ['$krs']);
    final mgr = WfReviews.scoreOf(g['manager_score']);
    return AppCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text('${g['title'] ?? 'Goal $no'}', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700))),
          if (weight != null) StatusChip(label: '$weight%', tone: ChipTone.info),
        ]),
        if (desc.isNotEmpty) ...[const SizedBox(height: 4), Text(desc, style: const TextStyle(fontSize: 13))],
        if (target != null) ...[const SizedBox(height: 6), Text('Target: $target${unit.isEmpty ? '' : ' $unit'}', style: const TextStyle(fontSize: 13))],
        if (krList.isNotEmpty) ...[
          const SizedBox(height: 6),
          const Text('Key results', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          for (final k in krList) Text('• $k', style: const TextStyle(fontSize: 13)),
        ],
        const SizedBox(height: 10),
        if (edit)
          TextField(
            controller: _actuals[no],
            decoration: InputDecoration(labelText: 'Actual', suffixText: unit.isEmpty ? null : unit, isDense: true),
          )
        else
          Text('Actual: ${(_actuals[no]?.text ?? '').trim().isEmpty ? '—' : _actuals[no]!.text}${unit.isEmpty ? '' : ' $unit'}',
              style: const TextStyle(fontSize: 13)),
        const SizedBox(height: 10),
        _scoreRow('Your score', _goalScores[no], edit ? (v) => setState(() => _goalScores[no] = v) : null),
        if (mgr != null) ...[const SizedBox(height: 6), _scoreRow('Manager score', mgr, null)],
      ]),
    );
  }

  Widget _compCard(Map<String, dynamic> c, bool edit) {
    final id = '${c['competency_id']}';
    final mgr = WfReviews.scoreOf(c['manager_score']);
    return AppCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('${c['name'] ?? c['code'] ?? 'Competency'}', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
        const SizedBox(height: 10),
        _scoreRow('Your score', _compScores[id], edit ? (v) => setState(() => _compScores[id] = v) : null),
        if (mgr != null) ...[const SizedBox(height: 6), _scoreRow('Manager score', mgr, null)],
      ]),
    );
  }

  /// 1..scale picker; read-only when [onPick] is null.
  Widget _scoreRow(String label, int? value, ValueChanged<int>? onPick) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(onPick == null ? '$label: ${value == null ? '—' : '$value / $_scale'}' : label,
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
      if (onPick != null) ...[
        const SizedBox(height: 6),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (var i = 1; i <= _scale; i++)
            ChoiceChip(
              label: Text('$i'),
              selected: value == i,
              selectedColor: AppColors.tealTint,
              onSelected: (_) => onPick(i),
            ),
        ]),
      ],
    ]);
  }
}
