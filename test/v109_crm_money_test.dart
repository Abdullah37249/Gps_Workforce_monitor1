// v10.9 (CRM 2, D-104): pure rules of products, quotations, commissions and targets
// (run: flutter test test/v109_crm_money_test.dart)
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Screens/SelfService/self_service_ui.dart' show money;
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_crm.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_outbox.dart';

void main() {
  group('feature gating (/config.features)', () {
    test('each CRM 2 part follows its own flag; missing = hidden', () {
      final p = CrmParts.of({'crmProducts': true, 'crmQuotations': false, 'crmCommissions': true});
      expect([p.products, p.quotations, p.commissions, p.targets, p.affiliates], [true, false, true, false, false]);
      expect(p.any, isTrue);
      expect(CrmParts.of(const {}).any, isFalse);
      expect(CrmParts.of({'crmTargets': 'yes'}).targets, isFalse);   // only a real true counts
    });
    test('a 403 (FEATURE_NOT_ENTITLED / MODULE_DISABLED) hides the part; other errors do not', () {
      expect(WfCrm.notEntitled(const WfApiError(403, 'FEATURE_NOT_ENTITLED', 'x')), isTrue);
      expect(WfCrm.notEntitled(const WfApiError(409, 'INVALID_STATUS', 'x')), isFalse);
      expect(WfCrm.notEntitled(const WfApiError(403, 'NOT_YOURS', 'x')), isFalse);   // 28 Oct: a coded refusal keeps the part
      expect(WfCrm.notEntitled(Exception('offline')), isFalse);
    });
  });

  group('money', () {
    test('server amounts ("3000.000") show in the currency decimals', () {
      expect(money('3000.000', 'PKR'), 'PKR 3,000.00');
      expect(money('1250.5', 'KWD'), 'KWD 1,250.500');
      expect(money(null, 'PKR'), '–');
      expect(WfCrm.num0('17.000'), 17);
      expect(WfCrm.num0(null), 0);
    });
    test('a quotation line caption: qty × price, discount and tax only when set', () {
      String fmt(dynamic v) => money(v, 'PKR');
      expect(WfCrm.quoteLineCaption({'qty': '2.000', 'unit': 'pcs', 'unitPrice': '1500.000', 'discountPct': '5', 'taxPct': '17'}, fmt),
          '2 pcs × PKR 1,500.00 · −5% · tax 17%');
      expect(WfCrm.quoteLineCaption({'qty': 1.5, 'unitPrice': 100, 'discountPct': 0, 'taxPct': null}, fmt), '1.5 × PKR 100.00');
    });
  });

  group('statuses in words', () {
    test('quotations', () {
      expect(WfCrm.quoteStatusLabel('sent'), 'Sent');
      expect(WfCrm.quoteStatusLabel('expired'), 'Expired');
      expect(WfCrm.quoteStatusLabel('accepted'), 'Accepted');
    });
    test('commissions, including a reversed deal still to recover', () {
      expect(WfCrm.commissionStatusLabel('on_hold'), 'On hold');
      expect(WfCrm.commissionStatusLabel('pending'), 'Waiting for approval');
      expect(WfCrm.commissionStatusLabel('in_payout'), 'In payout');
      expect(WfCrm.commissionStatusLabel('pending_recovery'), 'To recover');
      expect(WfCrm.commissionStatusLabel('new_one'), 'new_one');
    });
  });

  group('my target', () {
    test('progress = actual ÷ target, capped at 1; no target → no bar', () {
      expect(WfCrm.progressOf(10, 5), 0.5);
      expect(WfCrm.progressOf('200000.000', '250000.000'), 1.0);
      expect(WfCrm.progressOf(null, 3), isNull);
      expect(WfCrm.progressOf(0, 3), isNull);
      expect(WfCrm.progressOf(4, null), 0.0);
    });
    test('six metrics in a fixed order; only won value is money', () {
      expect(WfCrm.targetMetrics.map((m) => m.$1).toList(),
          ['new_leads', 'activities_done', 'visits_done', 'deals_won_count', 'won_value', 'conversion_pct']);
      expect(WfCrm.targetMetrics.where((m) => m.$3).map((m) => m.$1).toList(), ['won_value']);
    });
  });

  group('offline quotation', () {
    test('a draft made offline carries recordedAt and is captured at a sign-out; send is not', () {
      final b = WfCrm.withRecordedAt({'clientRef': 'r1', 'dealId': 'd1'}, DateTime.utc(2026, 10, 5, 8));
      expect(b['recordedAt'], '2026-10-05T08:00:00.000Z');
      expect(WfOutbox.isCaptured('/crm/quotations'), isTrue);
      expect(WfOutbox.isCaptured('/crm/quotations/0f8fad5b-d9cb-469f-a165-70867728950e/send'), isFalse);
    });
  });
}
