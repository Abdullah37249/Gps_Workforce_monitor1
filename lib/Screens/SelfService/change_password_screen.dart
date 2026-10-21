// ═══════════════════════════════════════════════════════════════════════════
// change_password_screen.dart — change the app password (v8.1)
//
//   POST /auth/password {current, next} (204). Opened from the side menu, and
//   automatically after sign-in when the server says mustChangePassword (a
//   password given by HR with "Share app access"). Rules (length, not the
//   employee code …) are checked by the server; its message is shown.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';
import '../../ui/secure_screen.dart';   // owner (19 Oct, MASVS): no screenshots here
import 'package:shared_preferences/shared_preferences.dart';

import '../../Services/wf_api.dart';
import '../../Services/wf_errors.dart';
import '../../AppColors.dart';
import '../../Services/wf_wipe.dart';
import '../../ui/app_ui.dart';
import '../../ui/online_gate.dart';
import 'self_service_ui.dart';

class ChangePasswordScreen extends StatefulWidget {
  /// true = required by the company: no back button until it is changed.
  final bool required;
  const ChangePasswordScreen({super.key, this.required = false});

  @override
  State<ChangePasswordScreen> createState() => _ChangePasswordScreenState();
}

class _ChangePasswordScreenState extends State<ChangePasswordScreen> with SecureScreenMixin<ChangePasswordScreen> {
  final _current = TextEditingController();
  final _next = TextEditingController();
  final _again = TextEditingController();

  // v10.10 (audit M15): release the controllers this State owns.
  @override
  void dispose() {
    _current.dispose();
    _next.dispose();
    _again.dispose();
    super.dispose();
  }
  bool _busy = false;
  bool _show = false;

  Future<void> _save() async {
    if (_current.text.isEmpty || _next.text.isEmpty) {
      return showError(context, const WfApiError(400, 'V', 'Enter the current and the new password.'));
    }
    if (_next.text != _again.text) {
      return showError(context, const WfApiError(400, 'V', 'The new passwords do not match.'));
    }
    // v10.12 (P1 feedback): busy guard before any await + online-only gate.
    if (!await OnlineGate.begin(context, _busy, (v) => setState(() => _busy = v))) return;
    try {
      if (!mounted) return;
      await WfWait.run(context, () => WfSelf.changePassword(current: _current.text, next: _next.text), what: WfWait.saving);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('wf_must_change_password', false);
      if (!mounted) return;
      showDone(context, 'Password changed');
      Navigator.pop(context, true);
    } catch (e) {
      // Owner (21 Oct, Pixel): a refused password showed "could not save" — show the server's reason
      // (its field message first: the top message is only "Some fields are invalid").
      if (mounted) showError(context, refusalReason(e) ?? e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _field(TextEditingController c, String label, {String? helper}) => TextField(
        controller: c,
        obscureText: !_show,
        // owner (19 Oct, MASVS): the keyboard must not learn or suggest the password
        enableSuggestions: false,
        autocorrect: false,
        keyboardType: TextInputType.visiblePassword,
        decoration: InputDecoration(
          labelText: label,
          helperText: helper,
          helperMaxLines: 2,
          suffixIcon: IconButton(icon: Icon(_show ? Icons.visibility_off_rounded : Icons.visibility_rounded), onPressed: () => setState(() => _show = !_show)),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !widget.required,
      child: BannerScaffold(
        banner: AppBanner(
          eyebrow: 'Security',
          title: 'Change password',
          subtitle: widget.required ? 'Your company asks you to choose your own password' : null,
          leading: widget.required ? null : const BannerBackButton(),
        ),
        bottomBar: AppBottomBar(child: AppButton(label: 'Change password', icon: Icons.lock_reset_rounded, loading: _busy, onPressed: _busy ? null : _save)),
        children: [
          if (widget.required)
            const AppInfoBanner(icon: Icons.info_outline_rounded, message: 'You signed in with a password from your HR. Choose your own password to continue.'),
          SectionCard(title: 'Passwords', children: [
            _field(_current, 'Current password'),
            // Work-Force (21 Oct): v1.9.0 rules (security.password_min_length = 8)
            _field(_next, 'New password', helper: 'At least 8 characters, with a letter and a digit; not your employee code.'),
            _field(_again, 'New password again'),
          ]),
          AppCard(
            color: AppColors.tealSurface.withOpacity(0.5),
            borderColor: Colors.transparent,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              for (final t in const [
                'Choose a password you don\'t use anywhere else.',
                'Mix letters and numbers to make it harder to guess.',
                'Your company\'s password rules are checked when you save.',
              ])
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Padding(padding: const EdgeInsets.only(top: 2), child: Icon(Icons.check_circle_outline_rounded, size: 15, color: AppColors.tealLight)),
                    const SizedBox(width: 8),
                    Expanded(child: Text(t, style: AppUi.caption)),
                  ]),
                ),
            ]),
          ),
          // v10.5 (audit MEDIUM): a way out of the required change — sign out (no clock-out is sent)
          if (widget.required)
            Center(
              child: TextButton.icon(
                onPressed: _busy ? null : () => WfWipe.signOutAndWipe(tellServer: true),
                icon: const Icon(Icons.logout_rounded),
                label: const Text('Sign out instead'),
              ),
            ),
        ],
      ),
    );
  }
}

/// Pure: the server's plain reason for a refused password (400 / 422), as an app error that shows
/// its text; null = let the normal error text speak.
WfApiError? refusalReason(Object e) {
  if (e is! WfApiError) return null;
  // Work-Force (21 Oct): 401 INVALID_CREDENTIALS = wrong current password; 400 PASSWORD_POLICY has
  // no fields in v1.9.0 ("Password must have at least 8 characters, …").
  if (e.status == 401 && e.code == 'INVALID_CREDENTIALS') {
    return WfApiError(401, 'V', WfErrors.safeText(e.message) ? e.message.trim() : 'The current password is not correct.');
  }
  if (e.status != 400 && e.status != 422) return null;
  final fields = e.data?['fields'];
  final first = fields is List && fields.isNotEmpty && fields.first is Map ? '${(fields.first as Map)['message'] ?? ''}'.trim() : '';
  final msg = first.isNotEmpty ? first : e.message.trim();
  if (msg.isEmpty || msg == 'Some fields are invalid' || !WfErrors.safeText(msg)) return null;
  return WfApiError(e.status, 'V', msg);
}
