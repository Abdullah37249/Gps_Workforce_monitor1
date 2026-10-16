// ═══════════════════════════════════════════════════════════════════════════
// requests_common.dart — v10.10 (test run 1, R3–R12): shared bits of the request screens
// (leave, half day, loan / advance, expense, complaint, suggestion).
//
//   • RequestCounts.of(items)  counts by state from the list rows, so every screen and the
//     Requests hub add up (Total = Pending + Approved + Rejected + Withdrawn) and loans /
//     expenses count in Approved / Rejected too (their server summaries give amounts only).
//   • isHalfDayLeave(row)       a leave row for part of one day (the Half Day "History").
//   • sentenceStart(text)        "half a day …" → "Half a day …".
//   • RequestFormList            the form's list, clipped under the curved banner (R12) and
//     with room at the end so closing the keyboard does not make the form jump (R10).
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';

import '../AppColors.dart';
import '../ui/app_ui.dart';

/// Counts of request rows by state.
class RequestCounts {
  final int pending;
  final int approved;
  final int rejected;
  /// Withdrawn by the employee or cancelled by HR.
  final int closed;
  const RequestCounts({this.pending = 0, this.approved = 0, this.rejected = 0, this.closed = 0});

  static const empty = RequestCounts();

  int get total => pending + approved + rejected + closed;

  /// Approved also counts the later states of an approved request (paid, repaid, running).
  static RequestCounts of(Iterable<Map<String, dynamic>> items) {
    var p = 0, a = 0, r = 0, c = 0;
    for (final i in items) {
      switch ('${i['state'] ?? i['status'] ?? ''}'.trim().toLowerCase()) {
        case 'pending' || 'submitted' || 'in_review':
          p++;
        case _ when isApprovedState(i['state'] ?? i['status']):
          a++;
        case 'rejected':
          r++;
        default:
          c++;
      }
    }
    return RequestCounts(pending: p, approved: a, rejected: r, closed: c);
  }

  RequestCounts operator +(RequestCounts o) =>
      RequestCounts(pending: pending + o.pending, approved: approved + o.approved, rejected: rejected + o.rejected, closed: closed + o.closed);
}

/// Audit (15 Oct): one rule for the Approved tile and the Approved filter chip — an approved
/// request and its later states (paid, repaid, running, closed).
bool isApprovedState(dynamic state) =>
    const {'approved', 'paid', 'repaid', 'running', 'closed'}.contains('${state ?? ''}'.trim().toLowerCase());

/// The rows of a list answer ({summary, items}) as maps.
List<Map<String, dynamic>> requestItems(Map<String, dynamic>? j) =>
    [for (final e in (j?['items'] as List? ?? const [])) if (e is Map) Map<String, dynamic>.from(e)];

/// A leave for part of one day (first or second half).
bool isHalfDayLeave(Map<String, dynamic> r) {
  final part = '${r['dayPart'] ?? 'full'}';
  if (part == 'first_half' || part == 'second_half') return true;
  return (double.tryParse('${r['days'] ?? ''}') ?? 0) == 0.5;
}

/// Days of leave in [items] that were approved (as the server's summary.approvedDays).
double approvedLeaveDays(Iterable<Map<String, dynamic>> items) {
  var n = 0.0;
  for (final r in items) {
    if ('${r['state']}' == 'approved') n += double.tryParse('${r['days'] ?? ''}') ?? 0;
  }
  return n;
}

/// First letter upper case ("half a day will be counted." → "Half a day will be counted.").
String sentenceStart(String s) {
  if (s.isEmpty) return s;
  return s[0].toUpperCase() + s.substring(1);
}

/// The scrolling body of a request form.
///
/// BannerScaffold used to lift its list [AppUi.overlap] px over the curved banner; scrolled form fields
/// then showed in the banner's rounded corners (R12). Here the list is clipped to a rounded
/// window the width of the cards, so content slides under it cleanly.
///
/// With [keepKeyboardRoom], once the keyboard has been open the list keeps that much empty
/// space after the last field. When the keyboard closes the list keeps its scroll offset instead
/// of jumping down under the finger (R10: the next tap landed in another field).
class RequestFormList extends StatefulWidget {
  final List<Widget> children;
  final Future<void> Function()? onRefresh;
  final bool keepKeyboardRoom;
  const RequestFormList({super.key, required this.children, this.onRefresh, this.keepKeyboardRoom = true});

  @override
  State<RequestFormList> createState() => _RequestFormListState();
}

class _RequestFormListState extends State<RequestFormList> {
  double _room = 0;
  double _tallest = 0;

  @override
  void didUpdateWidget(covariant RequestFormList old) {
    super.didUpdateWidget(old);
    // the form's bottom bar comes with the form: measure again from there
    if (old.keepKeyboardRoom != widget.keepKeyboardRoom) _room = _tallest = 0;
  }

  @override
  Widget build(BuildContext context) {
    final spaced = <Widget>[];
    for (var i = 0; i < widget.children.length; i++) {
      if (i > 0) spaced.add(const SizedBox(height: 12));
      spaced.add(widget.children[i]);
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: ClipRRect(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(AppUi.rCard)),
        // The Scaffold shrinks the body while the keyboard is open (and hides the inset from
        // it), so the keyboard's height is how much shorter than its tallest the list is now.
        child: LayoutBuilder(builder: (context, c) {
          if (c.maxHeight.isFinite && c.maxHeight > _tallest) _tallest = c.maxHeight;
          _room = keyboardRoom(_room, c.maxHeight.isFinite ? _tallest - c.maxHeight : 0, keep: widget.keepKeyboardRoom);
          final list = ListView(
            // 4 px each side inside the clip so the cards' shadows are not cut
            padding: EdgeInsets.fromLTRB(4, 0, 4, 24 + _room),
            physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
            children: spaced,
          );
          return widget.onRefresh == null
              ? list
              : RefreshIndicator(color: AppColors.tealLight, onRefresh: widget.onRefresh!, child: list);
        }),
      ),
    );
  }
}

/// The empty space kept after a form's last field: the tallest keyboard seen so far (pure).
double keyboardRoom(double kept, double keyboardNow, {bool keep = true}) {
  if (!keep) return 0;
  return keyboardNow > kept ? keyboardNow : kept;
}

/// A dropdown whose open menu is exactly as wide as the field (R9). Flutter's default menu is
/// 16 px wider on the left and 24 px on the right, so it stuck out of the card.
class FittedDropdown extends StatelessWidget {
  final Widget child;
  const FittedDropdown({super.key, required this.child});

  @override
  Widget build(BuildContext context) => ButtonTheme(alignedDropdown: true, child: child);
}

/// The line under the summary tiles that explains them:
/// "Total includes 1 withdrawn or cancelled · 3 days approved". Null when there is nothing to say.
String? requestTotalsNote(RequestCounts c, {String? extra}) {
  final parts = <String>[
    if (c.closed > 0) 'Total includes ${c.closed} withdrawn or cancelled',
    if (extra != null && extra.isNotEmpty) extra,
  ];
  return parts.isEmpty ? null : parts.join(' · ');
}

/// [requestTotalsNote] as a quiet caption (nothing when there is no note).
class RequestTotalsNote extends StatelessWidget {
  final String? note;
  const RequestTotalsNote(this.note, {super.key});

  @override
  Widget build(BuildContext context) => note == null
      ? const SizedBox.shrink()
      : Padding(padding: const EdgeInsets.symmetric(horizontal: 6), child: Text(note!, style: AppUi.caption));
}
