// ═══════════════════════════════════════════════════════════════════════════
// self_service_ui.dart — shared pieces of the Leave / Loan / Expense screens
// (Mobile API stage 2, D-87): state chips, summary strip, approval history,
// error messages, document picker and viewer.
// ═══════════════════════════════════════════════════════════════════════════
import '../../ui/app_date_fmt.dart';
import 'dart:async';
import 'dart:io';

import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:open_file/open_file.dart';
import 'package:path_provider/path_provider.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../ui/app_ui.dart';
import '../../ui/online_gate.dart';
import '../../ui/owned_dialog.dart';

import '../../ui/app_toast.dart';
/// App states from the server: pending, approved, rejected, withdrawn,
/// cancelled, paid (expenses), repaid (loans).
const Map<String, String> kStateLabel = {
  'pending': 'Pending',
  'approved': 'Approved',
  'rejected': 'Rejected',
  'withdrawn': 'Withdrawn',
  'cancelled': 'Cancelled',
  'paid': 'Paid',
  'repaid': 'Repaid',
};

ChipTone toneOfState(String s) => switch (s) {
      'approved' || 'paid' || 'repaid' => ChipTone.success,
      'pending' => ChipTone.warning,
      'rejected' => ChipTone.danger,
      _ => ChipTone.neutral,
    };

IconData iconOfState(String s) => switch (s) {
      'approved' || 'paid' || 'repaid' => Icons.check_circle_rounded,
      'pending' => Icons.hourglass_top_rounded,
      'rejected' => Icons.cancel_rounded,
      'withdrawn' => Icons.undo_rounded,
      _ => Icons.block_rounded,
    };

Widget stateChip(String state) =>
    StatusChip(label: kStateLabel[state] ?? state, tone: toneOfState(state), icon: iconOfState(state));

/// v10.5 (audit MEDIUM): the decimals of the currency (KWD, BHD, OMR 3; others 2).
int currencyDecimals(dynamic currency) => const {'KWD', 'BHD', 'OMR', 'JOD', 'TND', 'LYD', 'IQD'}.contains('${currency ?? ''}'.trim().toUpperCase()) ? 3 : 2;

/// Typing filter for an amount in [currency] (no more decimals than it has).
TextInputFormatter amountInput(dynamic currency) =>
    FilteringTextInputFormatter.allow(RegExp('^\\d{0,12}(\\.\\d{0,${currencyDecimals(currency)}})?'));

/// "PKR 12,500.00", "KWD 1,250.500"
String money(dynamic amount, [dynamic currency]) {
  final n = double.tryParse('${amount ?? ''}');
  if (n == null) return '–';
  final txt = NumberFormat('#,##0.${'0' * currencyDecimals(currency)}').format(n);
  final c = '${currency ?? ''}'.trim();
  return c.isEmpty ? txt : '$c $txt';
}

String niceDate(dynamic iso, {bool withTime = false}) {
  final d = DateTime.tryParse('${iso ?? ''}');
  if (d == null) return '${iso ?? ''}';
  final l = d.isUtc || '$iso'.contains('T') ? d.toLocal() : d;
  return withTime ? AppDateFmt.dateTime(l) : AppDateFmt.date(l);
}

String niceMonth(dynamic ym) {
  final d = DateTime.tryParse('${ym ?? ''}-01');
  return d == null ? '${ym ?? ''}' : DateFormat('MMM yyyy').format(d);
}

/// 16 Oct (server): 413 FILE_TOO_LARGE in plain words; the app's own size hint ("… 5 MB …") is kept.
String tooLargeText(String message) =>
    message.contains('MB') ? 'The file is too large. ${message.trim()}' : 'The file is too large';

String _days(dynamic v) {
  final n = double.tryParse('$v');
  if (n == null) return '$v';
  final t = n == n.roundToDouble() ? n.toInt().toString() : n.toString();
  return '$t ${n == 1 ? 'day' : 'days'}';
}

/// "available: X days (requested Y)" from a LEAVE_BALANCE / OVER_BALANCE body: balance as
/// {available, requested}, as a number, or a top-level available (also under data). Null when absent.
String? leaveBalanceNote(Map<String, dynamic>? d, [String message = '']) {
  if (d == null) return null;
  final inner = d['data'] is Map ? d['data'] as Map : const {};
  final raw = d['balance'] ?? inner['balance'];
  dynamic avail, req;
  if (raw is Map) {
    avail = raw['available'];
    req = raw['requested'];
  } else if (raw is num || (raw is String && double.tryParse(raw) != null)) {
    avail = raw;
  }
  avail ??= d['available'] ?? inner['available'];
  req ??= d['requested'] ?? inner['requested'];
  if (avail == null || avail is Map || avail is List || '$avail'.isEmpty) return null;
  // a message that already says the number (and no requested amount) is not repeated
  if (req == null && message.contains(_days(avail).split(' ').first)) return null;
  final r = req == null || req is Map || req is List || '$req'.isEmpty ? '' : ' (requested ${_days(req)})';
  return 'available: ${_days(avail)}$r';
}

/// A readable message for any failure (offline, refused, …).
/// Owner (17 Oct): a passing problem (no internet, timeout, server down / busy) — a screen that
/// views data shows its saved copy or [AppNoDataYet], never an error for these.
bool isPassingProblem(Object e) {
  if (e is WfApiError) return e.status >= 500 || e.status == 408 || e.status == 429;
  return e is SocketException || e is TimeoutException || e is http.ClientException || e is HandshakeException;
}

String errorText(Object e) {
  if (e is WfApiError) {
    // 16 Oct: a route the server does not have yet answers "Cannot GET /api/…" — never shown as is
    if (e.status == 404 && RegExp(r'^Cannot (GET|POST|PUT|PATCH|DELETE) ').hasMatch(e.message.trim())) {
      return 'Not available yet — try again later.';
    }
    if (e.status >= 500 && e.status < 600 && (e.message.trim().isEmpty || e.message.contains('<html'))) {
      return 'The server had a problem. Please try again shortly.';
    }
    // Contract (15 Oct): every refusal shows the server's message; a feature outside the plan says so
    if (e.code == 'FEATURE_NOT_ENTITLED') {
      return e.message.trim().isEmpty ? 'This is not in your company’s plan.' : '${e.message} (not in your plan)';
    }
    // Contract (15 Oct): the balance refusal carries the balance left — show it (audit: the server's
    // code is LEAVE_BALANCE; OVER_BALANCE kept for older servers)
    // 16 Oct (server): balance is now {available, requested}; a number / top-level available still read
    if (e.code == 'LEAVE_BALANCE' || e.code == 'OVER_BALANCE') {
      final note = leaveBalanceNote(e.data, e.message);
      final msg = e.message.trim().isEmpty ? 'Not enough leave balance for these dates.' : e.message.trim();
      return note == null ? msg : '$msg ($note)';
    }
    if (e.status == 413 || e.code == 'FILE_TOO_LARGE') return tooLargeText(e.message);
    return e.message;
  }
  if (e is SocketException) return 'Can\'t reach the server. Check your internet and try again.';   // run 2 (F23): also when only the server is down
  // Audit (core): timeouts and client errors are network trouble too; GPS errors in plain words
  if (e is TimeoutException || e is http.ClientException) return 'Can\'t reach the server. Check your internet and try again.';
  if (e is LocationServiceDisabledException) return 'Location not available — turn on GPS and try again.';
  if (e is PermissionDeniedException) return 'Location permission is off — allow location and try again.';
  return 'Something went wrong. Please try again.';
}

void showError(BuildContext context, Object e) {
  if (!context.mounted) return;
  AppToast.show(errorText(e), tone: ToastTone.error);
  }

void showDone(BuildContext context, String msg) {
  if (!context.mounted) return;
  AppToast.show(msg, tone: ToastTone.success);
  }

/// Summary tiles under the banner: Total · Approved · Rejected · Pending.
class RequestSummaryTiles extends StatelessWidget {
  final String total;
  final String approved;
  final String rejected;
  final String pending;
  final String approvedLabel;
  final String rejectedLabel;
  const RequestSummaryTiles({
    super.key,
    required this.total,
    required this.approved,
    required this.rejected,
    required this.pending,
    this.approvedLabel = 'Approved',
    this.rejectedLabel = 'Rejected',
  });

  @override
  Widget build(BuildContext context) => StatStrip(items: [
        StatItem(total, 'Total'),
        StatItem(approved, approvedLabel, color: AppColors.success),
        StatItem(rejected, rejectedLabel, color: AppColors.error),
        StatItem(pending, 'Pending', color: AppColors.warning),
      ]);
}

/// Filter chips over a list: All + the states.
const List<String?> kFilterStates = [null, 'pending', 'approved', 'rejected', 'withdrawn'];
List<String> filterLabels(List<String?> states) => [for (final s in states) s == null ? 'All' : kStateLabel[s] ?? s];

/// Approval history: submitted / approved / rejected / withdrawn / cancelled
/// events and, when the company uses multi-level approval, the steps.
class ApprovalHistory extends StatelessWidget {
  final Map<String, dynamic>? history;
  const ApprovalHistory({super.key, required this.history});

  @override
  Widget build(BuildContext context) {
    final events = (history?['events'] as List? ?? const []).cast<dynamic>();
    final steps = (history?['steps'] as List? ?? const []).cast<dynamic>();
    if (events.isEmpty && steps.isEmpty) {
      return Text('No history yet.', style: AppUi.caption);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (var i = 0; i < events.length; i++) _event(Map<String, dynamic>.from(events[i] as Map), last: i == events.length - 1 && steps.isEmpty),
      if (steps.isNotEmpty) ...[
        const SizedBox(height: 8),
        Text('APPROVAL STEPS', style: AppUi.overline),
        const SizedBox(height: 6),
        for (final s in steps) _step(Map<String, dynamic>.from(s as Map)),
      ],
    ]);
  }

  Widget _event(Map<String, dynamic> e, {required bool last}) {
    final action = '${e['action'] ?? ''}';
    final state = action == 'submitted' ? 'pending' : action;
    final label = switch (action) {
      'submitted' => 'Sent for approval',
      'approved' || 'running' => 'Approved',
      'rejected' => 'Rejected',
      'cancelled' => e['byEmployee'] == true ? 'Withdrawn' : 'Cancelled',
      'paid' => 'Paid',
      'closed' => 'Repaid',
      _ => action,
    };
    final tone = e['byEmployee'] == true && action == 'cancelled' ? ChipTone.neutral : toneOfState(state == 'running' ? 'approved' : state);
    final color = switch (tone) {
      ChipTone.success => AppColors.success,
      ChipTone.danger => AppColors.error,
      ChipTone.warning => AppColors.warning,
      _ => AppColors.textSecondary,
    };
    final note = '${e['note'] ?? ''}'.trim();
    return IntrinsicHeight(
      child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Column(children: [
          Container(width: 12, height: 12, margin: const EdgeInsets.only(top: 3), decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          if (!last) Expanded(child: Container(width: 2, color: AppColors.divider)),
        ]),
        const SizedBox(width: 10),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(label, style: AppUi.title.copyWith(fontSize: 13.5, color: color)),
              const SizedBox(height: 2),
              Text('${e['byEmployee'] == true ? 'You' : (e['by'] ?? '')} · ${niceDate(e['at'], withTime: true)}', style: AppUi.caption),
              if (note.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(action == 'rejected' ? 'Reason: $note' : note,
                    style: AppUi.body.copyWith(fontSize: 13, color: action == 'rejected' ? AppColors.error : AppColors.textPrimary)),
              ],
            ]),
          ),
        ),
      ]),
    );
  }

  Widget _step(Map<String, dynamic> s) {
    final st = '${s['status'] ?? ''}';
    final state = st == 'approved' ? 'approved' : st == 'rejected' ? 'rejected' : st == 'pending' ? 'pending' : 'cancelled';
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(children: [
        Text('${s['step']}. ', style: AppUi.caption),
        Expanded(child: Text('${s['label'] ?? ''}${s['by'] != null ? ' — ${s['by']}' : ''}', style: AppUi.body.copyWith(fontSize: 13))),
        StatusChip(label: st == 'waiting' ? 'Waiting' : kStateLabel[state] ?? st, tone: st == 'waiting' ? ChipTone.neutral : toneOfState(state)),
      ]),
    );
  }
}

/// Label / value row on detail screens.
class InfoRow extends StatelessWidget {
  final String label;
  final String value;
  final Color? color;
  const InfoRow(this.label, this.value, {super.key, this.color});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 130, child: Text(label, style: AppUi.caption)),
          Expanded(child: Text(value, style: AppUi.body.copyWith(fontSize: 13.5, fontWeight: FontWeight.w600, color: color))),
        ]),
      );
}

/// A picked file (receipt or leave document).
class PickedDoc {
  final Uint8List bytes;
  final String name;
  const PickedDoc(this.bytes, this.name);
  bool get isPdf => name.toLowerCase().endsWith('.pdf');
  String get sizeText => bytes.length > 1024 * 1024
      ? '${(bytes.length / (1024 * 1024)).toStringAsFixed(1)} MB'
      : '${(bytes.length / 1024).ceil()} KB';
}

/// Camera photo or a PDF / JPEG / PNG file up to 5 MB.
/// Phase 1 (17 Oct audit): one pick at a time, and the form under it is blocked while picking —
/// a 2nd tap fell through the closing sheet onto Send and sent the request without the file.
final _pickGuard = WfBusyGuard();
Future<PickedDoc?> pickDocument(BuildContext context) async {
  if (!_pickGuard.enter()) return null;
  OwnedDialog<void>? shield;
  try {
    final choice = await _askDocumentSource(context);
    if (choice == null || !context.mounted) return null;
    // Shown at once, while the sheet is still sliding away: taps land here, not on the form.
    shield = OwnedDialog.show<void>(context, barrierColor: Colors.black12,
        builder: (_) => const PopScope(canPop: false, child: Center(child: CircularProgressIndicator())));
    try {
      return await _pickDocumentFrom(context, choice);
    } on PlatformException catch (e) {
      if (e.code != 'already_active' && context.mounted) {
        showError(context, const WfApiError(400, 'FILE', 'Could not open the camera or the file picker. Try again.'));
      }
      return null;
    }
  } finally {
    shield?.close();
    _pickGuard.exit();
  }
}

Future<String?> _askDocumentSource(BuildContext context) => showModalBottomSheet<String>(
    context: context,
    builder: (c) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: const IconTile(icon: Icons.photo_camera_rounded, size: 40),
            title: const Text('Take a photo', style: TextStyle(fontWeight: FontWeight.w700)),
            onTap: () => closeOwnRoute(c, 'camera'),   // Phase 1 (17 Oct audit): never the route under it
          ),
          const SizedBox(height: 4),
          ListTile(
            leading: const IconTile(icon: Icons.upload_file_rounded, size: 40),
            title: const Text('Choose a file (PDF, JPG, PNG)', style: TextStyle(fontWeight: FontWeight.w700)),
            onTap: () => closeOwnRoute(c, 'file'),
          ),
        ]),
      ),
    ),
  );

Future<PickedDoc?> _pickDocumentFrom(BuildContext context, String choice) async {
  PickedDoc? doc;
  if (choice == 'camera') {
    final x = await ImagePicker().pickImage(source: ImageSource.camera, imageQuality: 70, maxWidth: 2000);
    if (x == null) return null;
    doc = PickedDoc(await x.readAsBytes(), 'photo.jpg');
  } else {
    final r = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: const ['pdf', 'jpg', 'jpeg', 'png'], withData: true);
    final f = r?.files.single;
    if (f == null || f.bytes == null) return null;
    doc = PickedDoc(f.bytes!, f.name);
  }
  if (doc.bytes.length > 5 * 1024 * 1024) {
    if (context.mounted) showError(context, const WfApiError(413, 'FILE_TOO_LARGE', 'The file must be 5 MB or smaller.'));
    return null;
  }
  return doc;
}

/// Shows an image in a dialog, or opens a PDF with the phone's viewer.
/// v10.12 (P1 feedback): one open at a time (duplicate tap), online only, "Downloading…" popup.
bool _openingDocument = false;
Future<void> openDocument(BuildContext context, Future<(Uint8List, String)> Function() load) async {
  if (_openingDocument) return;
  _openingDocument = true;
  try {
    if (!await OnlineGate.require(context)) return;
    if (!context.mounted) return;
    final (bytes, type) = await WfWait.run(context, load, what: WfWait.downloading);
    if (type.startsWith('image/')) {
      if (!context.mounted) return;
      await showDialog<void>(
        context: context,
        builder: (c) => Dialog(
          insetPadding: const EdgeInsets.all(12),
          clipBehavior: Clip.antiAlias,
          // v10.10 (run 1, R2): a visible close button (not only Back / a tap outside)
          child: Stack(children: [
            InteractiveViewer(child: Image.memory(bytes, fit: BoxFit.contain)),
            PositionedDirectional(
              top: 8,
              end: 8,
              child: Material(
                color: Colors.black.withValues(alpha: 0.55),
                shape: const CircleBorder(),
                child: IconButton(
                  tooltip: 'Close',
                  icon: const Icon(Icons.close_rounded, color: Colors.white),
                  onPressed: () => Navigator.pop(c),
                ),
              ),
            ),
          ]),
        ),
      );
      return;
    }
    final dir = await getTemporaryDirectory();
    final f = File('${dir.path}/wf_doc_${DateTime.now().millisecondsSinceEpoch}.pdf');
    await f.writeAsBytes(bytes);
    await OpenFile.open(f.path);
  } catch (e) {
    if (context.mounted) showError(context, e);
  } finally {
    _openingDocument = false;
  }
}

/// Asks before withdrawing a pending request; returns the reason (may be empty) or null.
Future<String?> confirmWithdraw(BuildContext context, String what) async {
  final ctrl = TextEditingController();
  final ok = await showDialog<bool>(
    context: context,
    // v10.10 (run 1, G4): the 2nd tap of a double tap must not close it (it has Keep it / Withdraw)
    barrierDismissible: false,
    builder: (c) => AlertDialog(
      title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        IconTile(icon: Icons.undo_rounded, color: AppColors.error, background: AppColors.errorBg, size: 56),
        const SizedBox(height: 12),
        Text('Withdraw $what?'),
      ]),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('HR will be told that you withdrew it. You can send a new request later.', style: AppUi.caption),
        const SizedBox(height: 10),
        TextField(controller: ctrl, maxLength: 300, decoration: const InputDecoration(labelText: 'Reason (optional)', border: OutlineInputBorder())),
      ]),
      actions: [
        Row(children: [
          Expanded(child: AppButton(label: 'Keep it', kind: AppButtonKind.secondary, height: 48, onPressed: () => Navigator.pop(c, false))),
          const SizedBox(width: 10),
          Expanded(child: AppButton(label: 'Withdraw', kind: AppButtonKind.danger, height: 48, onPressed: () => Navigator.pop(c, true))),
        ]),
      ],
    ),
  );
  final reason = ctrl.text.trim();
  ctrl.dispose();
  return ok == true ? reason : null;
}

/// Common input decoration for the request forms.
InputDecoration fieldDecoration(String label, {String? hint, String? helper, Widget? suffix}) => InputDecoration(
      labelText: label,
      hintText: hint,
      helperText: helper,
      helperMaxLines: 3,
      errorMaxLines: 3,   // v10.10 (run 1, G6): "e.g. 35202-1234567-1" is never cut with "…"
      suffixIcon: suffix,
      filled: true,
      fillColor: AppColors.inputFill,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(AppUi.rInput), borderSide: BorderSide(color: AppColors.border)),
      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(AppUi.rInput), borderSide: BorderSide(color: AppColors.border)),
    );

/// Banner used by every self-service screen.
AppBanner selfBanner(BuildContext context, {required String eyebrow, required String title, String? subtitle, Widget? action}) =>
    AppBanner(eyebrow: eyebrow, title: title, subtitle: subtitle, leading: const BannerBackButton(), action: action);
