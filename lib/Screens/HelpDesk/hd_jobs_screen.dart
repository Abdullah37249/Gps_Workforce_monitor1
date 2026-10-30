// ═══════════════════════════════════════════════════════════════════════════
// hd_jobs_screen.dart — Help Desk field jobs of the technician (v10.10, HD 3, MOBILE_API §26.8)
//
// Open | Done | Not done tabs, a day range (today by default) and a map of the jobs
// (OpenStreetMap through our server's tile proxy, like the Field Operations map). A saved copy
// shows offline, with the steps saved on this phone.
// ═══════════════════════════════════════════════════════════════════════════

import 'package:GPS_Workforce_Monitor/ui/app_date_fmt.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:get/get.dart';
import 'package:latlong2/latlong.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_field_ops.dart';
import '../../Services/wf_helpdesk.dart';
import '../../Services/wf_refresh.dart';
import '../../ui/app_ui.dart';
import '../FieldOps/fo_widgets.dart' show FoNoData, foDay, foToday;
import '../SelfService/self_service_ui.dart';
import 'hd_job_screen.dart';
import 'hd_tickets_screen.dart' show hdJoin;

/// The job's status as a chip.
Widget hdJobStatusChip(Map j) {
  final s = '${j['status'] ?? ''}';
  final tone = switch (s) {
    'done' => ChipTone.success,
    'not_done' || 'cancelled' => ChipTone.danger,
    'on_the_way' || 'checked_in' => ChipTone.info,
    _ => ChipTone.neutral,
  };
  return StatusChip(label: WfHelpDesk.jobStatusLabel(s), tone: tone);
}

class HdJobsScreen extends StatefulWidget {
  const HdJobsScreen({super.key});
  @override
  State<HdJobsScreen> createState() => _HdJobsScreenState();
}

class _HdJobsScreenState extends State<HdJobsScreen> with WfRefreshOnChange<HdJobsScreen> {
  // 26 Oct (stale-data audit): a job HR assigned / changed shows up without leaving the screen
  @override
  Set<String> get refreshTopics => const {'helpdesk'};
  @override
  void onServerChange() => _load();

  static const _tabs = ['open', 'done', 'not_done'];
  int _tab = 0;
  /// null = the tab's default: Open = every open job up to today (overdue ones too), Done / Not
  /// done = today. A picked range only narrows the list.
  DateTimeRange? _range;
  bool _map = false;
  Map<String, dynamic>? _data;
  Object? _error;
  WfMapSession? _session;

  @override
  void initState() {
    super.initState();
    _load();
  }

  String _d(DateTime d) => WfFieldOps.day(d);

  Future<void> _load() async {
    await WfFieldOps.syncQueue();
    final tab = _tab;
    try {
      final r = hdJobsRange(_tabs[tab], _range, foToday());
      // v10.10 (run 1, H5): Done / Not done go by the day the job was finished — the server's range
      // is on the planned date, so a wider range is asked for and the finish day decides here
      final q = hdJobsQueryRange(_tabs[tab], r);
      var j = await WfHelpDesk.jobs(from: _d(q.start), to: _d(q.end), status: _tabs[tab]);
      if (_tabs[tab] != 'open') j = {...j, 'items': WfHelpDesk.finishedIn(WfHelpDesk.items(j), r.start, r.end)};
      if (mounted && tab == _tab) setState(() { _data = j; _error = null; });
    } catch (e) {
      if (mounted && tab == _tab) setState(() => _error = e);
    }
  }

  Future<void> _open(Map j) async {
    await Get.to(() => HdJobScreen(id: '${j['id']}'), preventDuplicates: false);
    _load();
  }

  Future<void> _pickRange() async {
    final today = foToday();
    final r = await showDateRangePicker(
      context: context,
      firstDate: DateTime(today.year - 1),
      lastDate: today.add(const Duration(days: 60)),   // planned jobs may be ahead
      initialDateRange: _range ?? DateTimeRange(start: today, end: today),
    );
    if (r == null) return;
    setState(() { _range = r; _data = null; });
    _load();
  }

  void _toggleMap() {
    setState(() => _map = !_map);
    if (_map && _session == null) WfMaps.open().then((m) { if (mounted) setState(() => _session = m); });
  }

  @override
  Widget build(BuildContext context) {
    final rows = WfHelpDesk.items(_data ?? const {});
    final today = foToday();
    final r = _range;
    final range = r == null
        ? (_tab == 0 ? 'All open, up to today' : 'Today')
        : r.start == r.end ? (r.start == today ? 'Today' : foDay(r.start)) : '${foDay(r.start)} – ${foDay(r.end)}';
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'HELP DESK', title: 'Field jobs', subtitle: 'Visits at customers · works offline',
          action: IconButton(
            tooltip: _map ? 'List' : 'Map',
            icon: Icon(_map ? Icons.view_list_rounded : Icons.map_rounded, color: Colors.white),
            onPressed: _toggleMap,
          )),
      onRefresh: _load,
      children: [
        AppTabs(
          labels: const ['Open', 'Done', 'Not done'],
          index: _tab,
          onChanged: (i) { setState(() { _tab = i; _data = null; _error = null; }); _load(); },
        ),
        const SizedBox(height: 10),
        AppCard(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          onTap: _pickRange,
          child: Row(children: [
            Icon(Icons.calendar_today_rounded, size: 16, color: AppColors.tealLight),
            const SizedBox(width: 8),
            Expanded(child: Text(range, style: AppUi.title.copyWith(fontSize: 13.5))),
            if (_range != null)
              TextButton(onPressed: () { setState(() { _range = null; _data = null; }); _load(); }, child: const Text('Clear')),
            const Icon(Icons.expand_more_rounded),
          ]),
        ),
        const SizedBox(height: 10),
        if (_data?['_cached'] == true)
          const AppInfoBanner(icon: Icons.cloud_off_rounded, tone: InfoTone.warning,
              message: 'Saved copy — you are offline. Steps you save now are sent when you are online.'),
        ValueListenableBuilder<int>(
          valueListenable: WfFieldOps.queued,
          builder: (_, n, __) => n == 0
              ? const SizedBox.shrink()
              : AppInfoBanner(icon: Icons.schedule_send_rounded, tone: InfoTone.info,
                  message: n == 1 ? '1 item is waiting to be sent.' : '$n items are waiting to be sent.', actionLabel: 'Send now', onAction: _load),
        ),
        // Owner (17 Oct): never an error — jobs on screen stay; saved copy or AppNoDataYet
        if (_error != null && _data == null)
          FoNoData(error: _error, what: 'your jobs', onRefresh: _load)
        else if (_data == null)
          const AppLoadingList(count: 3)
        else if (rows.isEmpty)
          AppEmptyState(icon: Icons.home_repair_service_rounded, title: 'No jobs here',
              message: _tab == 0 ? 'Jobs planned for you show here.' : 'No job was finished in this range.')
        else if (_map)
          _mapView(rows)
        else
          for (final j in rows) Padding(padding: const EdgeInsets.only(bottom: 10), child: _tile(j, today)),
      ],
    );
  }

  Widget _tile(Map<String, dynamic> j, DateTime today) {
    final flags = [for (final f in (j['flags'] as List? ?? const [])) '$f'];
    return AppCard(
      onTap: () => _open(j),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        // owner (17 Oct): code + Late wrap and the status chip shrinks — never clipped
        Row(children: [
          Expanded(
            child: Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Text('${j['code'] ?? ''}', style: AppUi.caption.copyWith(fontWeight: FontWeight.w800, color: AppColors.tealLight)),
              if (j['is_late'] == true) const StatusChip(label: 'Late', tone: ChipTone.danger, icon: Icons.alarm_rounded),
            ]),
          ),
          const SizedBox(width: 6),
          Flexible(child: Align(alignment: Alignment.centerRight, child: FittedBox(fit: BoxFit.scaleDown, child: hdJobStatusChip(j)))),
        ]),
        const SizedBox(height: 4),
        Text('${j['customer_name'] ?? ''}', maxLines: 1, overflow: TextOverflow.ellipsis,
            style: AppUi.title.copyWith(fontSize: 14.5)),
        if ('${j['ticket_subject'] ?? ''}'.isNotEmpty)
          Text(hdJoin([j['ticket_code'], j['ticket_subject'], j['customer_phone']]), maxLines: 2, overflow: TextOverflow.ellipsis, style: AppUi.caption),
        const SizedBox(height: 4),
        Row(children: [
          Icon(Icons.schedule_rounded, size: 14, color: AppColors.textMuted),
          const SizedBox(width: 4),
          Expanded(child: Text(hdJoin([WfHelpDesk.jobWindow(j, today), j['address']]), maxLines: 1, overflow: TextOverflow.ellipsis, style: AppUi.caption)),
        ]),
        if (flags.isNotEmpty) ...[
          const SizedBox(height: 6),
          Wrap(spacing: 6, runSpacing: 4, children: [
            for (final f in flags)
              StatusChip(label: WfHelpDesk.flagLabel(f), tone: WfHelpDesk.flagIsWarning(f) ? ChipTone.warning : ChipTone.neutral, icon: Icons.flag_rounded),
          ]),
        ],
      ]),
    );
  }

  Widget _mapView(List<Map<String, dynamic>> rows) {
    final placed = [for (final j in rows) if (j['lat'] is num && j['lng'] is num) j];
    final unplaced = rows.length - placed.length;
    final s = _session;
    if (s == null) return const SizedBox(height: 360, child: Center(child: CircularProgressIndicator()));
    final center = placed.isNotEmpty
        ? LatLng((placed.first['lat'] as num).toDouble(), (placed.first['lng'] as num).toDouble())
        : LatLng(s.homeLat ?? 31.5204, s.homeLng ?? 74.3587);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: SizedBox(
          height: 420,
          child: FlutterMap(
            options: MapOptions(
              initialCenter: center, initialZoom: 13,
              initialCameraFit: placed.length > 1
                  ? CameraFit.coordinates(coordinates: [
                      for (final j in placed) LatLng((j['lat'] as num).toDouble(), (j['lng'] as num).toDouble())
                    ], padding: const EdgeInsets.all(48))
                  : null,
            ),
            children: [
              TileLayer(
                urlTemplate: s.tileUrl,
                tileProvider: NetworkTileProvider(headers: s.headers, silenceExceptions: true),
                userAgentPackageName: 'com.metaxperts.gps_workforce',
                maxZoom: 19,
              ),
              CircleLayer(circles: [
                for (final j in placed)
                  if (j['radius_m'] is num)
                    CircleMarker(
                      point: LatLng((j['lat'] as num).toDouble(), (j['lng'] as num).toDouble()),
                      radius: (j['radius_m'] as num).toDouble(), useRadiusInMeter: true,
                      color: AppColors.tealLight.withValues(alpha: 0.10),
                      borderColor: AppColors.tealLight.withValues(alpha: 0.8), borderStrokeWidth: 1.5,
                    ),
              ]),
              MarkerLayer(markers: [
                for (final j in placed)
                  Marker(
                    point: LatLng((j['lat'] as num).toDouble(), (j['lng'] as num).toDouble()),
                    width: 150, height: 58, alignment: Alignment.topCenter,
                    child: GestureDetector(
                      onTap: () => _open(j),
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(color: j['is_late'] == true ? AppColors.error : AppColors.tealLight,
                              borderRadius: BorderRadius.circular(6), border: Border.all(color: Colors.white, width: 1.5)),
                          child: Text(hdJoin([j['code'], j['window_start'] == null ? null : AppDateFmt.clock(j['window_start'])]), maxLines: 1, overflow: TextOverflow.ellipsis,
                              style: const TextStyle(color: Colors.white, fontSize: 10.5, fontWeight: FontWeight.w800)),
                        ),
                        Icon(Icons.location_on_rounded, color: j['is_late'] == true ? AppColors.error : AppColors.tealLight, size: 30),
                      ]),
                    ),
                  ),
              ]),
              if (s.note != null)
                Align(alignment: Alignment.bottomLeft, child: Container(
                  margin: const EdgeInsets.all(8), padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.92), borderRadius: BorderRadius.circular(6)),
                  child: Text(s.note!, style: const TextStyle(fontSize: 11, color: Colors.black87)),
                )),
            ],
          ),
        ),
      ),
      if (unplaced > 0)
        Padding(padding: const EdgeInsets.only(top: 8),
            child: Text(unplaced == 1 ? '1 job has no location on the map.' : '$unplaced jobs have no location on the map.',
                style: AppUi.caption, textAlign: TextAlign.center)),
    ]);
  }
}

/// Pure (v10.10 run 1, H5): the planned-date range asked from the server for [shown] — Done / Not
/// done also take jobs planned up to 60 days before (or 30 after) that were finished in [shown].
DateTimeRange hdJobsQueryRange(String status, DateTimeRange shown) {
  if (status == 'open') return shown;
  return DateTimeRange(start: shown.start.subtract(const Duration(days: 60)), end: shown.end.add(const Duration(days: 30)));
}

/// Pure: the date range shown for [status] when [picked] is null — Open shows every open job up to
/// [today] (90 days back, so an overdue job is never hidden); the other tabs show today.
DateTimeRange hdJobsRange(String status, DateTimeRange? picked, DateTime today) {
  if (picked != null) return picked;
  if (status == 'open') return DateTimeRange(start: today.subtract(const Duration(days: 90)), end: today);
  return DateTimeRange(start: today, end: today);
}
