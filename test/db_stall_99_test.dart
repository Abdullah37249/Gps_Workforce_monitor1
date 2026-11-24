import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Database/wf_timed_database.dart';
import 'package:sqflite_sqlcipher/sqflite.dart';

// Build 99 (prod 23 Nov stall): a database call that never returns must not hang the app.
class _FakeDb implements Database {
  bool hang = false;
  Future<T> _r<T>(T v) => hang ? Completer<T>().future : Future.value(v);
  @override
  Future<List<Map<String, Object?>>> rawQuery(String sql, [List<Object?>? arguments]) => _r([{'n': 1}]);
  @override
  Future<int> insert(String table, Map<String, Object?> values,
          {String? nullColumnHack, ConflictAlgorithm? conflictAlgorithm}) => _r(7);
  @override
  Future<T> transaction<T>(Future<T> Function(Transaction txn) action, {bool? exclusive}) =>
      hang ? Completer<T>().future : action(_FakeTxn());
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _FakeTxn implements Transaction {
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  setUp(() {
    WfTimedDatabase.opLimit = const Duration(milliseconds: 50);
    WfTimedDatabase.txnLimit = const Duration(milliseconds: 80);
  });

  test('a normal call passes through unchanged', () async {
    final stuck = <String>[];
    final db = WfTimedDatabase(_FakeDb(), stuck.add);
    expect(await db.rawQuery('SELECT 1'), [{'n': 1}]);
    expect(await db.insert('t', {'a': 1}), 7);
    expect(await db.transaction((t) async => 'ok'), 'ok');
    expect(stuck, isEmpty);
  });

  test('a call that never returns fails after the limit and reports the stuck connection', () async {
    final stuck = <String>[];
    final fake = _FakeDb()..hang = true;
    final db = WfTimedDatabase(fake, stuck.add);
    await expectLater(db.rawQuery('SELECT COUNT(*) FROM attendance_in'), throwsA(isA<TimeoutException>()));
    await expectLater(db.insert('attendance_in', {'id': 'x'}), throwsA(isA<TimeoutException>()));
    expect(stuck, ['rawQuery', 'insert']);
  });

  test('a transaction that never ends fails after the transaction limit', () async {
    final stuck = <String>[];
    final db = WfTimedDatabase(_FakeDb()..hang = true, stuck.add);
    final sw = Stopwatch()..start();
    await expectLater(db.transaction((t) async => 1), throwsA(isA<TimeoutException>()));
    expect(sw.elapsedMilliseconds, greaterThanOrEqualTo(70));
    expect(stuck, ['transaction']);
  });

  test('the wrapper presents itself as the database (repositories pass it around)', () {
    final db = WfTimedDatabase(_FakeDb(), (_) {});
    expect(identical(db.database, db), isTrue);
  });
}
