import 'package:GPS_Workforce_Monitor/Screens/Visit%20List/settings_view_model.dart';
import 'package:GPS_Workforce_Monitor/Screens/Visit%20List/visit_constants.dart';
import 'package:GPS_Workforce_Monitor/Screens/Visit%20List/visit_model.dart';
import 'package:GPS_Workforce_Monitor/Screens/Visit%20List/visit_view_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import '../../AppColors.dart';

class VisitOutcomeScreen extends StatefulWidget {
  final VisitModel visit;

  const VisitOutcomeScreen({super.key, required this.visit});

  @override
  State<VisitOutcomeScreen> createState() => _VisitOutcomeScreenState();
}

class _VisitOutcomeScreenState extends State<VisitOutcomeScreen> {
  final VisitViewModel vm =
  Get.isRegistered<VisitViewModel>() ? Get.find<VisitViewModel>() : Get.put(VisitViewModel());

  final SettingsViewModel settingsVm =
  Get.isRegistered<SettingsViewModel>() ? Get.find<SettingsViewModel>() : Get.put(SettingsViewModel());

  // Controllers
  final _outcome = TextEditingController();
  final _remarks = TextEditingController();

  // Dropdown values
  String response = '';
  String interest = '';
  String nextAction = '';

  // Follow-up date/time
  DateTime? _fuDate;
  TimeOfDay? _fuTime;

  // Photo
  String? photoBase64;
  String? photoFileName;
  bool isUpdating = false;

  final Map<String, String?> _errors = {};

  // ✅ Check if outcome is already set
  bool get _isOutcomeAlreadySet {
    return widget.visit.outcome.isNotEmpty ||
        widget.visit.response.isNotEmpty ||
        widget.visit.interest.isNotEmpty ||
        widget.visit.nextAction.isNotEmpty;
  }

  @override
  void initState() {
    super.initState();
    _hydrate();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (settingsVm.companyCode.value.isNotEmpty) {
        settingsVm.fetchSettings();
      }
    });
  }

  void _hydrate() {
    _outcome.text = widget.visit.outcome;
    _remarks.text = widget.visit.remarks;
    response = widget.visit.response;
    interest = widget.visit.interest;
    nextAction = widget.visit.nextAction;
    photoBase64 = widget.visit.photoBase64;
    photoFileName = widget.visit.photoFileName;

    if (widget.visit.fuDate.isNotEmpty) {
      _fuDate = DateTime.tryParse(widget.visit.fuDate);
    }
    if (widget.visit.fuTime.isNotEmpty && widget.visit.fuTime.contains(':')) {
      final parts = widget.visit.fuTime.split(':');
      _fuTime = TimeOfDay(hour: int.tryParse(parts[0]) ?? 11, minute: int.tryParse(parts[1]) ?? 0);
    }
  }

  @override
  void dispose() {
    _outcome.dispose();
    _remarks.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
    ));

    return Scaffold(
      backgroundColor: AppColors.surface,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded, color: AppColors.textPrimary),
          onPressed: () => Navigator.pop(context),
        ),
        title: const Text(
          'Visit Outcome',
          style: TextStyle(
            color: AppColors.textPrimary,
            fontSize: 18,
            fontWeight: FontWeight.w800,
          ),
        ),
        actions: [
          // ✅ Show Update button only if outcome is NOT already set
          if (!_isOutcomeAlreadySet)
            TextButton(
              onPressed: isUpdating ? null : _update,
              child: const Text(
                'Update',
                style: TextStyle(
                  color: AppColors.tealLight,
                  fontWeight: FontWeight.w700,
                  fontSize: 15,
                ),
              ),
            ),
        ],
      ),
      body: SafeArea(
        child: Obx(() {
          final responses = settingsVm.responses.isNotEmpty
              ? settingsVm.responses
              : VisitConstants.responses;

          final interestLevels = settingsVm.interestLevels.isNotEmpty
              ? settingsVm.interestLevels
              : VisitConstants.interestLevels;

          final nextActions = settingsVm.nextActions.isNotEmpty
              ? settingsVm.nextActions
              : VisitConstants.nextActions;

          return SingleChildScrollView(
            physics: const BouncingScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 40),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // ── Visit Reference Card ──────────────────────────────────
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: AppColors.cardBg,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppColors.divider),
                    boxShadow: AppColors.cardShadow,
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: AppColors.iconBgTeal,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          widget.visit.customer.isNotEmpty ? widget.visit.customer[0].toUpperCase() : '?',
                          style: const TextStyle(
                            fontWeight: FontWeight.w800,
                            color: AppColors.tealDark,
                            fontSize: 16,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              widget.visit.customer,
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 14,
                                color: AppColors.textPrimary,
                              ),
                            ),
                            Text(
                              '${widget.visit.visitNo} · ${_fmtDT(widget.visit.date, widget.visit.time)}',
                              style: TextStyle(
                                fontSize: 11,
                                color: AppColors.textSecondary.withOpacity(0.85),
                              ),
                            ),
                          ],
                        ),
                      ),
                      _statusBadge(widget.visit.status),
                    ],
                  ),
                ),

                const SizedBox(height: 24),

                // ✅ Show message if outcome already set
                if (_isOutcomeAlreadySet) ...[
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: AppColors.warning.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: AppColors.warning.withOpacity(0.3),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.info_outline_rounded,
                          color: AppColors.warning,
                          size: 24,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: const [
                              Text(
                                'Outcome Already Recorded',
                                style: TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 14,
                                  color: AppColors.textPrimary,
                                ),
                              ),
                              SizedBox(height: 4),
                              Text(
                                'This visit outcome has already been recorded. You can view the details below but cannot modify them.',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: AppColors.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                ],

                // ── Visit Outcome Section ──────────────────────────────────
                _sectionHeader('Visit Outcome', Icons.flag_circle_rounded, AppColors.error),
                const SizedBox(height: 10),
                _card([
                  _twoCol(
                    _dropdownField(
                      'RESPONSE',
                      response.isEmpty ? 'Select' : response,
                      Icons.chat_bubble_rounded,
                      AppColors.error,
                      responses,
                      onSelect: (v) => setState(() => response = v),
                      compact: true,
                      enabled: !_isOutcomeAlreadySet, // ✅ Disable if already set
                    ),
                    _dropdownField(
                      'INTEREST *',
                      interest.isEmpty ? 'Select' : interest,
                      Icons.local_fire_department_rounded,
                      AppColors.error,
                      interestLevels,
                      onSelect: (v) => setState(() => interest = v),
                      compact: true,
                      enabled: !_isOutcomeAlreadySet, // ✅ Disable if already set
                    ),
                  ),
                  _cardDivider(),
                  _dropdownField(
                    'NEXT ACTION',
                    nextAction.isEmpty ? 'Select action' : nextAction,
                    Icons.arrow_forward_rounded,
                    AppColors.error,
                    nextActions,
                    onSelect: (v) => setState(() => nextAction = v),
                    enabled: !_isOutcomeAlreadySet, // ✅ Disable if already set
                  ),
                  _cardDivider(),
                  _textField(
                    'VISIT OUTCOME',
                    _outcome,
                    Icons.summarize_rounded,
                    hint: 'Brief summary of how the visit went',
                    enabled: !_isOutcomeAlreadySet, // ✅ Disable if already set
                  ),
                  _cardDivider(),
                  _twoCol(
                    _dateField(
                      'NEXT FOLLOW-UP DATE',
                      _fuDate,
                      Icons.event_rounded,
                      AppColors.error,
                          () => _pickFuDate(),
                      compact: true,
                      enabled: !_isOutcomeAlreadySet, // ✅ Disable if already set
                    ),
                    _timeField(
                      'NEXT FOLLOW-UP TIME',
                      _fuTime,
                      Icons.access_time_rounded,
                      AppColors.error,
                          () => _pickFuTime(),
                      compact: true,
                      enabled: !_isOutcomeAlreadySet, // ✅ Disable if already set
                    ),
                  ),
                  _cardDivider(),
                  _textField(
                    'REMARKS',
                    _remarks,
                    Icons.notes_rounded,
                    hint: 'Any notes, objections or preferences shared',
                    maxLines: 3,
                    enabled: !_isOutcomeAlreadySet, // ✅ Disable if already set
                  ),
                ]),

                const SizedBox(height: 24),

                // ── Attachment ──────────────────────────────────────────────
                _sectionHeader('Attachment (Optional)', Icons.attach_file_rounded, AppColors.tealDark),
                const SizedBox(height: 10),
                _photoPicker(),

                const SizedBox(height: 32),

                // ── UPDATE BUTTON ───────────────────────────────────────────
                // ✅ Show Update button only if outcome is NOT already set
                if (!_isOutcomeAlreadySet)
                  _buildUpdateButton()
                else
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: AppColors.surface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: AppColors.divider),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.lock_outline_rounded,
                          color: AppColors.textSecondary.withOpacity(0.6),
                          size: 18,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          'Outcome is locked for this visit',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: AppColors.textSecondary.withOpacity(0.8),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          );
        }),
      ),
    );
  }

  // ── Section / Card Helpers ──────────────────────────────────────────
  Widget _sectionHeader(String title, IconData icon, Color color) {
    return Row(children: [
      Icon(icon, size: 16, color: color),
      const SizedBox(width: 8),
      Text(title, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: AppColors.textPrimary)),
    ]);
  }

  Widget _card(List<Widget> children) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.cardBg,
        borderRadius: BorderRadius.circular(16),
        boxShadow: AppColors.cardShadow,
      ),
      child: Column(children: children),
    );
  }

  Widget _cardDivider() => Divider(height: 1, thickness: 1, color: AppColors.divider.withOpacity(0.5));

  Widget _twoCol(Widget a, Widget b) {
    return Row(children: [Expanded(child: a), Expanded(child: b)]);
  }

  Widget _textField(
      String label,
      TextEditingController controller,
      IconData icon, {
        String? hint,
        TextInputType keyboard = TextInputType.text,
        int maxLines = 1,
        bool compact = false,
        String? error,
        bool enabled = true, // ✅ New parameter
      }) {
    return Padding(
      padding: EdgeInsets.fromLTRB(14, 12, 14, compact ? 8 : 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(icon, size: 14, color: AppColors.textSecondary.withOpacity(0.7)),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: AppColors.textSecondary.withOpacity(0.7),
                letterSpacing: 0.3,
              ),
            ),
          ]),
          const SizedBox(height: 6),
          TextField(
            controller: controller,
            keyboardType: keyboard,
            maxLines: maxLines,
            enabled: enabled, // ✅ Apply enabled
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: enabled ? AppColors.textPrimary : AppColors.textSecondary.withOpacity(0.6),
            ),
            decoration: InputDecoration(
              isDense: true,
              hintText: hint,
              hintStyle: TextStyle(color: AppColors.textSecondary.withOpacity(0.5), fontSize: 13),
              contentPadding: const EdgeInsets.symmetric(vertical: 8),
              border: const UnderlineInputBorder(borderSide: BorderSide.none),
              enabledBorder: const UnderlineInputBorder(borderSide: BorderSide.none),
              focusedBorder: const UnderlineInputBorder(borderSide: BorderSide.none),
              disabledBorder: const UnderlineInputBorder(borderSide: BorderSide.none),
            ),
          ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(children: [
                const Icon(Icons.error_outline_rounded, size: 12, color: AppColors.error),
                const SizedBox(width: 4),
                Text(error, style: const TextStyle(fontSize: 10.5, color: AppColors.error, fontWeight: FontWeight.w600)),
              ]),
            ),
        ],
      ),
    );
  }

  Widget _dropdownField(
      String label,
      String value,
      IconData icon,
      Color color,
      List<String> options, {
        ValueChanged<String>? onSelect,
        bool enabled = true,
        bool compact = false,
      }) {
    return InkWell(
      onTap: (!enabled || options.isEmpty) ? null : () => _showPicker(label, options, value, onSelect!),
      child: Padding(
        padding: EdgeInsets.fromLTRB(14, 12, 14, compact ? 8 : 12),
        child: Row(children: [
          Icon(
            icon,
            size: 18,
            color: enabled ? color : AppColors.textSecondary.withOpacity(0.4),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: enabled
                        ? AppColors.textSecondary.withOpacity(0.7)
                        : AppColors.textSecondary.withOpacity(0.4),
                    letterSpacing: 0.3,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: enabled ? AppColors.textPrimary : AppColors.textSecondary.withOpacity(0.6),
                  ),
                ),
              ],
            ),
          ),
          if (enabled && options.isNotEmpty)
            Icon(
              Icons.keyboard_arrow_down_rounded,
              color: AppColors.textSecondary,
            ),
        ]),
      ),
    );
  }

  Widget _dateField(
      String label,
      DateTime? date,
      IconData icon,
      Color color,
      VoidCallback onTap, {
        bool compact = false,
        bool enabled = true,
      }) {
    final text = date == null ? 'Select date' : DateFormat('dd MMM, yyyy').format(date);
    return InkWell(
      onTap: enabled ? onTap : null,
      child: Padding(
        padding: EdgeInsets.fromLTRB(14, 12, 14, compact ? 8 : 12),
        child: Row(children: [
          Icon(
            icon,
            size: 18,
            color: enabled ? color : AppColors.textSecondary.withOpacity(0.4),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: enabled
                        ? AppColors.textSecondary.withOpacity(0.7)
                        : AppColors.textSecondary.withOpacity(0.4),
                    letterSpacing: 0.3,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  text,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: enabled ? AppColors.textPrimary : AppColors.textSecondary.withOpacity(0.6),
                  ),
                ),
              ],
            ),
          ),
        ]),
      ),
    );
  }

  Widget _timeField(
      String label,
      TimeOfDay? time,
      IconData icon,
      Color color,
      VoidCallback onTap, {
        bool compact = false,
        bool enabled = true,
      }) {
    final text = time == null ? 'Select time' : time.format(context);
    return InkWell(
      onTap: enabled ? onTap : null,
      child: Padding(
        padding: EdgeInsets.fromLTRB(14, 12, 14, compact ? 8 : 12),
        child: Row(children: [
          Icon(
            icon,
            size: 18,
            color: enabled ? color : AppColors.textSecondary.withOpacity(0.4),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: enabled
                        ? AppColors.textSecondary.withOpacity(0.7)
                        : AppColors.textSecondary.withOpacity(0.4),
                    letterSpacing: 0.3,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  text,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: enabled ? AppColors.textPrimary : AppColors.textSecondary.withOpacity(0.6),
                  ),
                ),
              ],
            ),
          ),
        ]),
      ),
    );
  }

  void _showPicker(String title, List<String> options, String current, ValueChanged<String> onSelect) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => Container(
        decoration: const BoxDecoration(
          color: AppColors.cardBg,
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 10),
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(color: AppColors.divider, borderRadius: BorderRadius.circular(4)),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: options.map((o) {
                  final selected = o == current;
                  return ListTile(
                    title: Text(
                      o,
                      style: TextStyle(
                        fontWeight: selected ? FontWeight.w800 : FontWeight.w500,
                        color: selected ? AppColors.tealDark : AppColors.textPrimary,
                      ),
                    ),
                    trailing: selected ? const Icon(Icons.check_rounded, color: AppColors.tealDark) : null,
                    onTap: () {
                      onSelect(o);
                      Navigator.pop(context);
                    },
                  );
                }).toList(),
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  // ── Photo Picker ──────────────────────────────────────────────────────
  Widget _photoPicker() {
    if (photoBase64 != null) {
      return Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppColors.greenDotLt,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.greenDotDk.withOpacity(0.3)),
        ),
        child: Row(children: [
          const Icon(Icons.check_circle_rounded, color: AppColors.greenDotDk),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              photoFileName ?? 'Photo attached',
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: AppColors.textPrimary),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.close_rounded, size: 18, color: AppColors.textSecondary),
            onPressed: _isOutcomeAlreadySet ? null : () => setState(() {
              photoBase64 = null;
              photoFileName = null;
            }),
          ),
        ]),
      );
    }
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: _isOutcomeAlreadySet ? null : () async {
        final result = await vm.pickPhoto(ImageSource.camera);
        if (result != null) {
          setState(() {
            photoBase64 = result['base64'];
            photoFileName = result['name'];
          });
        }
      },
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 22),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: AppColors.cardBg,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: _isOutcomeAlreadySet
                ? AppColors.divider
                : AppColors.divider,
            style: BorderStyle.solid,
          ),
        ),
        child: Column(children: [
          Icon(
            Icons.camera_alt_rounded,
            color: _isOutcomeAlreadySet
                ? AppColors.textSecondary.withOpacity(0.3)
                : AppColors.textSecondary.withOpacity(0.6),
            size: 26,
          ),
          const SizedBox(height: 8),
          Text(
            _isOutcomeAlreadySet
                ? 'Photo already attached'
                : 'Tap to attach site / customer photo',
            style: TextStyle(
              fontSize: 12.5,
              color: _isOutcomeAlreadySet
                  ? AppColors.textSecondary.withOpacity(0.4)
                  : AppColors.textSecondary.withOpacity(0.8),
              fontWeight: FontWeight.w600,
            ),
          ),
        ]),
      ),
    );
  }

  // ── Date / Time Pickers ──────────────────────────────────────────────
  Future<void> _pickFuDate() async {
    if (_isOutcomeAlreadySet) return;
    final d = await showDatePicker(
      context: context,
      initialDate: _fuDate ?? DateTime.now().add(const Duration(days: 1)),
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
    );
    if (d != null) setState(() => _fuDate = d);
  }

  Future<void> _pickFuTime() async {
    if (_isOutcomeAlreadySet) return;
    final t = await showTimePicker(
      context: context,
      initialTime: _fuTime ?? const TimeOfDay(hour: 11, minute: 0),
    );
    if (t != null) setState(() => _fuTime = t);
  }

  // ── Update Button ────────────────────────────────────────────────────
  Widget _buildUpdateButton() {
    return SizedBox(
      width: double.infinity,
      child: ElevatedButton(
        onPressed: isUpdating ? null : _update,
        style: ElevatedButton.styleFrom(
          backgroundColor: AppColors.tealLight,
          foregroundColor: Colors.white,
          padding: const EdgeInsets.symmetric(vertical: 16),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          elevation: 4,
        ),
        child: isUpdating
            ? const SizedBox(
          width: 20,
          height: 20,
          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
        )
            : Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: const [
            Icon(Icons.update_rounded, size: 18, color: Colors.white),
            SizedBox(width: 8),
            Text('Update Visit', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
          ],
        ),
      ),
    );
  }

  // ── Update Logic ──────────────────────────────────────────────────────
  Future<void> _update() async {
    // ✅ Prevent update if outcome already set
    if (_isOutcomeAlreadySet) {
      Get.snackbar(
        'Locked',
        'Outcome already recorded for this visit. Cannot update.',
        snackPosition: SnackPosition.TOP,
        backgroundColor: AppColors.warning,
        colorText: Colors.white,
      );
      return;
    }

    // Validate
    if (interest.isEmpty) {
      Get.snackbar(
        'Required',
        'Please select Interest level.',
        snackPosition: SnackPosition.TOP,
        backgroundColor: AppColors.error,
        colorText: Colors.white,
      );
      return;
    }

    setState(() => isUpdating = true);

    final DateFormat isoDateFormat = DateFormat('yyyy-MM-dd');

    // Update the visit model with outcome data
    widget.visit
      ..response = response
      ..interest = interest
      ..nextAction = nextAction
      ..outcome = _outcome.text.trim()
      ..remarks = _remarks.text.trim()
      ..fuDate = _fuDate != null ? isoDateFormat.format(_fuDate!) : ''
      ..fuTime = _fuTime != null
          ? '${_fuTime!.hour.toString().padLeft(2, '0')}:${_fuTime!.minute.toString().padLeft(2, '0')}'
          : ''
      ..photoBase64 = photoBase64
      ..photoFileName = photoFileName
      ..hasSignature = widget.visit.hasSignature;

    final success = await vm.updateVisit(widget.visit);

    if (success) {
      widget.visit.posted = true;
      final idx = vm.visits.indexWhere((v) => v.id == widget.visit.id);
      if (idx != -1) {
        vm.visits[idx] = widget.visit;
        await vm.persist();
      }

      Get.snackbar(
        '✅ Updated',
        'Visit ${widget.visit.visitNo} updated successfully!',
        snackPosition: SnackPosition.TOP,
        backgroundColor: AppColors.greenDotDk,
        colorText: Colors.white,
        duration: const Duration(seconds: 3),
      );

      if (mounted) Navigator.pop(context);
    } else {
      final idx = vm.visits.indexWhere((v) => v.id == widget.visit.id);
      if (idx != -1) {
        vm.visits[idx] = widget.visit;
        await vm.persist();
      }

      Get.snackbar(
        '⚠️ Warning',
        'Updated locally but not synced to server.',
        snackPosition: SnackPosition.TOP,
        backgroundColor: AppColors.warning,
        colorText: Colors.white,
        duration: const Duration(seconds: 3),
      );
    }

    setState(() => isUpdating = false);
  }

  // ── Helpers ──────────────────────────────────────────────────────────
  Widget _statusBadge(String status) {
    final map = {
      'Planned': [AppColors.info, AppColors.tealSurface],
      'Completed': [AppColors.greenDotDk, AppColors.greenDotLt],
      'Cancelled': [AppColors.error, const Color(0xFFFDECEC)],
      'Missed': [AppColors.error, const Color(0xFFFDECEC)],
      'In Progress': [AppColors.warning, const Color(0xFFFFF3E0)],
    };
    final colors = map[status] ?? [AppColors.textSecondary, AppColors.surface];
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(color: colors[1] as Color, borderRadius: BorderRadius.circular(20)),
      child: Text(
        status,
        style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: colors[0] as Color),
      ),
    );
  }

  String _fmtDT(String date, String time) {
    if (date.isEmpty) return '—';
    try {
      final d = DateTime.parse(date);
      const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
      final s = '${d.day.toString().padLeft(2, '0')} ${months[d.month - 1]} ${d.year}';
      return time.isEmpty ? s : '$s · $time';
    } catch (_) {
      return date;
    }
  }
}