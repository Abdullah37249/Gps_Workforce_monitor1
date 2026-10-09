import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Screens/FieldOps/fo_stock_widgets.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_fo_stock.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_saved_login.dart';

// v10.10: small fixes from the DCODE phone test (9 Oct).
void main() {
  test('count text uses the singular for one', () {
    expect(foCount(1, 'line'), '1 line');
    expect(foCount('3', 'line'), '3 lines');
    expect(foCount(0, 'photo'), '0 photos');
  });

  FoLine line(String id, double qty) => FoLine(productId: id, productName: id,
      unit: const FoUnit(null, 'Piece', 1), qty: qty);

  test('return lines above the last stock count are marked; a smaller qty clears it', () {
    final bal = {'roxie': 15.0, 'beleni': 20.0};
    expect(foReturnShortfall([line('roxie', 18)], bal), {'roxie': 15.0});
    expect(foReturnShortfall([line('roxie', 5)], bal), isEmpty);
    expect(foReturnShortfall([line('roxie', 5)], bal, refused: 'roxie'), {'roxie': 15.0});
  });

  test('a remembered sign-in is forgotten only when the company changes', () {
    expect(WfSavedLogin.shouldForget('NIGHT1', 'METAX1'), isTrue);
    expect(WfSavedLogin.shouldForget('METAX1', ' metax1 '), isFalse);
    expect(WfSavedLogin.shouldForget(null, 'METAX1'), isFalse);
  });
}
